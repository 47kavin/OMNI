// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { AbstractCallback } from "@reactive/base/AbstractCallback.sol";
import { IPayable } from "@reactive/interfaces/IPayable.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { FlowRegistry } from "./FlowRegistry.sol";

/**
 * @title FlowVault
 * @notice Non-custodial Base Sepolia execution vault for Split, Goal, and Guard reactive callbacks.
 * @dev Never custodies user funds; users approve this vault and callbacks pull via `SafeERC20.safeTransferFrom`.
 *      Goal buckets (`target > 0`) share the `executeSplit` path, tracking cumulative `saved[flowId][bucketId]`
 *      and redirecting any overshoot or post-goal share to `flow.overflowRecipient`.
 */
contract FlowVault is AbstractCallback, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice Base Sepolia FlowRegistry contract.
    FlowRegistry public immutable REGISTRY;

    /// @notice Idempotency registry keyed by origin `(chainId, txHash, logIndex, flowId)`.
    mapping(uint256 chainId => mapping(uint256 txHash => mapping(uint256 logIndex => mapping(uint256 flowId => bool))))
        public processed;

    /// @notice Cumulative goal savings recorded per `(flowId, bucketId)`.
    mapping(uint256 flowId => mapping(uint256 bucketId => uint256)) public saved;

    /// @notice Emitted when a Split (or Goal) callback executes token transfers.
    event SplitExecuted(uint256 indexed flowId, uint256 amount, uint256[] perBucketAmounts, uint256 txHash);

    /// @notice Emitted when a Split (or Goal) callback cannot execute (paused, low balance, or low allowance).
    event SplitSkipped(uint256 indexed flowId, string reason);

    /// @notice Emitted when a goal bucket (`target > 0`) receives new savings during a split.
    event GoalProgress(uint256 indexed flowId, uint256 indexed bucketId, uint256 saved, uint256 target);

    /// @notice Emitted when a goal bucket reaches its target amount.
    event GoalReached(uint256 indexed flowId, uint256 indexed bucketId);

    /// @notice Emitted when Guard lockdown pauses all owner flows and sweeps remaining protected funds.
    event LockdownTriggered(uint256 indexed flowId, uint256 offendingTx, uint256 swept, uint256 timestamp);

    /// @notice Emitted when a Guard callback is skipped cleanly.
    event FlowExecutionSkipped(uint256 indexed flowId, address indexed owner, address indexed token, string reason);

    error ZeroAddress();
    error AlreadyProcessed(uint256 chainId, uint256 txHash, uint256 logIndex);

    struct SplitPlan {
        uint256[] perBucketAmounts;
        uint256[] newSaved;
        bool[] goalProgressed;
        bool[] goalReached;
        uint256 overflowAmount;
        uint256 externalPull;
    }

    /**
     * @notice Initializes the vault with Base Sepolia Callback Proxy, authorized `ChainFlowReactive`, and `FlowRegistry`.
     * @param callbackProxy_ Base Sepolia Reactive Callback Proxy address.
     * @param callbackSender_ Deployed `ChainFlowReactive` address on Reactive Lasna.
     * @param registry_ Deployed `FlowRegistry` address on Base Sepolia.
     */
    constructor(IPayable callbackProxy_, address callbackSender_, FlowRegistry registry_)
        AbstractCallback(callbackProxy_, callbackSender_)
    {
        if (address(callbackProxy_) == address(0) || callbackSender_ == address(0) || address(registry_) == address(0)) {
            revert ZeroAddress();
        }
        REGISTRY = registry_;
    }

    /**
     * @notice Executes a Split or Goal flow payout for an incoming transfer `amount` on Base Sepolia.
     * @dev Shared path for Split and Goal flows. Buckets with `target > 0` are capped at `target - saved[flowId][i]`,
     *      with excess/post-goal amounts redirected to `flow.overflowRecipient` (or retained by `flow.owner` if zero).
     *      Never reverts for paused flows, low balance, or low allowance; emits `SplitSkipped` instead.
     * @param rvmSender Injected reactive contract address verified by `onlyCallbackSender`.
     * @param flowId Flow identifier in `FlowRegistry`.
     * @param amount Incoming token transfer amount to split across buckets.
     * @param txHash Origin transaction hash of the intercepted Transfer log.
     * @param logIndex Origin log index of the intercepted Transfer log.
     */
    function executeSplit(address rvmSender, uint256 flowId, uint256 amount, uint256 txHash, uint256 logIndex)
        external
        nonReentrant
        onlyServiceProvider
        onlyCallbackSender(rvmSender)
    {
        uint256 chainId = block.chainid;
        if (processed[chainId][txHash][logIndex][flowId]) {
            revert AlreadyProcessed(chainId, txHash, logIndex);
        }

        // Effects: record idempotency immediately.
        processed[chainId][txHash][logIndex][flowId] = true;

        FlowRegistry.Flow memory flow = REGISTRY.getFlow(flowId);
        if (
            flow.id == 0 || flow.deleted
                || (flow.flowType != FlowRegistry.FlowType.Split && flow.flowType != FlowRegistry.FlowType.Goal)
        ) {
            emit SplitSkipped(flowId, "inactive_or_deleted");
            return;
        }
        if (flow.paused) {
            emit SplitSkipped(flowId, "paused");
            return;
        }
        if (amount == 0) {
            emit SplitSkipped(flowId, "zero_amount");
            return;
        }

        FlowRegistry.Bucket[] memory buckets = REGISTRY.getBuckets(flowId);
        if (buckets.length == 0) {
            emit SplitSkipped(flowId, "no_buckets");
            return;
        }

        SplitPlan memory plan = _planSplit(flowId, flow, buckets, amount);

        IERC20 erc20 = IERC20(flow.token);
        if (erc20.balanceOf(flow.owner) < plan.externalPull) {
            emit SplitSkipped(flowId, "insufficient_balance");
            return;
        }
        if (erc20.allowance(flow.owner, address(this)) < plan.externalPull) {
            emit SplitSkipped(flowId, "insufficient_allowance");
            return;
        }

        // Effects: persist goal progress and emit events before any token transferFrom.
        for (uint256 i = 0; i < buckets.length; ++i) {
            if (plan.goalProgressed[i]) {
                saved[flowId][i] = plan.newSaved[i];
                emit GoalProgress(flowId, i, plan.newSaved[i], buckets[i].target);
                if (plan.goalReached[i]) {
                    emit GoalReached(flowId, i);
                }
            }
        }
        emit SplitExecuted(flowId, amount, plan.perBucketAmounts, txHash);

        // Interactions: pull directly from owner to buckets and overflow recipient.
        _executePulls(erc20, flow, buckets, plan);
    }

    /**
     * @notice Pauses every flow for the owner and sweeps `min(balance, allowance, protectedCap)` to `safeAddress`.
     * @dev Guard protects the remaining funds the vault can reach and cannot reverse the first malicious transfer.
     * @param rvmSender Injected reactive contract address verified by `onlyCallbackSender`.
     * @param flowId Guard flow identifier in `FlowRegistry`.
     * @param txHash Origin transaction hash of the offending Transfer log.
     * @param logIndex Origin log index of the offending Transfer log.
     */
    function lockdown(address rvmSender, uint256 flowId, uint256 txHash, uint256 logIndex)
        external
        nonReentrant
        onlyServiceProvider
        onlyCallbackSender(rvmSender)
    {
        uint256 chainId = block.chainid;
        if (processed[chainId][txHash][logIndex][flowId]) {
            revert AlreadyProcessed(chainId, txHash, logIndex);
        }

        processed[chainId][txHash][logIndex][flowId] = true;

        FlowRegistry.Flow memory flow = REGISTRY.getFlow(flowId);
        if (
            flow.id == 0 || flow.deleted || flow.paused || flow.flowType != FlowRegistry.FlowType.Guard
                || flow.safeAddress == address(0)
        ) {
            emit FlowExecutionSkipped(flowId, flow.owner, flow.token, "inactive_or_paused");
            return;
        }

        // Guard protects the remaining funds the vault can reach and cannot reverse the first malicious transfer.
        uint256 available = _availablePull(flow.token, flow.owner);
        uint256 swept = available < flow.protectedCap ? available : flow.protectedCap;

        emit LockdownTriggered(flowId, txHash, swept, block.timestamp);

        REGISTRY.pauseAllFlows(flow.owner);
        if (swept > 0) {
            // forge-lint: disable-next-line(arbitrary-send-erc20)
            IERC20(flow.token).safeTransferFrom(flow.owner, flow.safeAddress, swept);
        }
    }

    /**
     * @notice Pays any outstanding callback-proxy debt using ETH held by this contract.
     */
    function coverDebt() external {
        _coverDebt();
    }

    function _planSplit(
        uint256 flowId,
        FlowRegistry.Flow memory flow,
        FlowRegistry.Bucket[] memory buckets,
        uint256 amount
    ) internal view returns (SplitPlan memory plan) {
        uint256 len = buckets.length;
        plan.perBucketAmounts = new uint256[](len);
        plan.newSaved = new uint256[](len);
        plan.goalProgressed = new bool[](len);
        plan.goalReached = new bool[](len);

        uint256 maxBps = REGISTRY.MAX_BPS();
        uint256 allocated = 0;

        for (uint256 i = 0; i < len; ++i) {
            uint256 rawShare = (i == len - 1) ? (amount - allocated) : (amount * buckets[i].bps) / maxBps;
            if (i < len - 1) allocated += rawShare;

            uint256 target = buckets[i].target;
            uint256 bucketShare = rawShare;

            if (target > 0) {
                uint256 currentSaved = saved[flowId][i];
                if (currentSaved >= target) {
                    // Goal already reached: skip goal bucket and redirect entire share to overflow.
                    bucketShare = 0;
                    plan.overflowAmount += rawShare;
                } else {
                    uint256 remaining = target - currentSaved;
                    if (rawShare > remaining) {
                        bucketShare = remaining;
                        plan.overflowAmount += (rawShare - remaining);
                    }
                    if (bucketShare > 0) {
                        uint256 updated = currentSaved + bucketShare;
                        plan.newSaved[i] = updated;
                        plan.goalProgressed[i] = true;
                        plan.goalReached[i] = (updated >= target);
                    }
                }
            }

            plan.perBucketAmounts[i] = bucketShare;
            if (bucketShare > 0 && buckets[i].recipient != flow.owner) {
                plan.externalPull += bucketShare;
            }
        }

        if (plan.overflowAmount > 0 && flow.overflowRecipient != address(0) && flow.overflowRecipient != flow.owner) {
            plan.externalPull += plan.overflowAmount;
        }
    }

    function _executePulls(
        IERC20 erc20,
        FlowRegistry.Flow memory flow,
        FlowRegistry.Bucket[] memory buckets,
        SplitPlan memory plan
    ) internal {
        for (uint256 i = 0; i < buckets.length; ++i) {
            uint256 share = plan.perBucketAmounts[i];
            address recipient = buckets[i].recipient;
            if (share > 0 && recipient != flow.owner) {
                // forge-lint: disable-next-line(arbitrary-send-erc20)
                erc20.safeTransferFrom(flow.owner, recipient, share);
            }
        }

        if (plan.overflowAmount > 0 && flow.overflowRecipient != address(0) && flow.overflowRecipient != flow.owner) {
            // forge-lint: disable-next-line(arbitrary-send-erc20)
            erc20.safeTransferFrom(flow.owner, flow.overflowRecipient, plan.overflowAmount);
        }
    }

    function _availablePull(address token, address owner) internal view returns (uint256) {
        IERC20 erc20 = IERC20(token);
        uint256 bal = erc20.balanceOf(owner);
        uint256 allow = erc20.allowance(owner, address(this));
        return bal < allow ? bal : allow;
    }
}
