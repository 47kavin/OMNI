// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { AbstractReactive } from "@reactive/base/AbstractReactive.sol";
import { ISystemContract } from "@reactive/interfaces/ISystemContract.sol";
import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";
import { FlowRegistry } from "./FlowRegistry.sol";
import { FlowVault } from "./FlowVault.sol";

/**
 * @title ChainFlowReactive
 * @notice Reactive Lasna (5318007) autopilot brain for ChainFlow using the Reactive Omni model.
 * @dev Statically subscribes to `FlowRegistry` events, dynamically subscribes to token `Transfer` logs
 *      (`to=owner` for Split/Goal, `from=owner` for Guard), prevents payout loops, and routes callbacks to `FlowVault`.
 */
contract ChainFlowReactive is AbstractReactive, Ownable {
    /// @notice Basis points denominator (100% = 10_000).
    uint16 public constant MAX_BPS = 10_000;

    /// @notice ERC-20 `Transfer(address,address,uint256)` topic0.
    uint256 public constant TRANSFER_TOPIC = 0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef;

    /// @notice Legacy system contract solely used as emitter of Omni Cron events.
    address public constant LEGACY_SYSTEM = 0x0000000000000000000000000000000000fffFfF;

    /// @notice Protocol Cron event topic0 values emitted by `LEGACY_SYSTEM`.
    uint256 public constant CRON_100_TOPIC = 0xb49937fb8970e19fd46d48f7e3fb00d659deac0347f79cd7cb542f0fc1503c70;
    uint256 public constant CRON_1000_TOPIC = 0xe20b31294d84c3661ddc8f423abb9c70310d0cf172aa2714ead78029b325e3f4;
    uint256 public constant CRON_10000_TOPIC = 0xd214e1d84db704ed42d37f538ea9bf71e44ba28bc1cc088b2f5deca654677a56;

    /// @notice Callback gas limits (>= 100_000 required by Reactive Omni).
    uint64 public constant BASE_CALLBACK_GAS_LIMIT = 250_000;
    uint64 public constant PER_BUCKET_GAS_LIMIT = 60_000;
    uint64 public constant GUARD_CALLBACK_GAS_LIMIT = 300_000;

    /// @notice Origin and destination EVM chain ID (Base Sepolia: 84532).
    uint256 public immutable ORIGIN_CHAIN_ID;

    /// @notice Static `FlowRegistry` address on `ORIGIN_CHAIN_ID`.
    address public immutable FLOW_REGISTRY;

    /// @notice Destination `FlowVault` address on `ORIGIN_CHAIN_ID`.
    address public flowVault;

    /// @notice Active protocol Cron topic if enabled (0 when disabled).
    uint256 public activeCronTopic;

    struct MirroredFlow {
        uint256 id;
        address owner;
        address token;
        FlowRegistry.FlowType flowType;
        address safeAddress;
        address overflowRecipient;
        uint256 guardThreshold;
        bool paused;
        bool deleted;
        FlowRegistry.Bucket[] buckets;
        address[] blocklist;
    }

    /// @notice Emitted once when `flowVault` is bound.
    event FlowVaultConfigured(address indexed flowVault);

    /// @notice Emitted when a Split/Goal callback is requested on `FlowVault`.
    event SplitCallbackRequested(
        uint256 indexed flowId, address indexed owner, address indexed token, uint256 totalAmount, uint256 srcTxHash
    );

    /// @notice Emitted when a Guard callback is requested on `FlowVault`.
    event GuardCallbackRequested(
        uint256 indexed flowId,
        address indexed owner,
        address indexed token,
        address recipient,
        uint256 amount,
        uint256 srcTxHash
    );

    /// @notice Emitted when loop prevention ignores a transfer whose recipient is a bucket or safe address.
    event LoopTransferIgnored(uint256 indexed flowId, address indexed token, address indexed recipient);

    /// @notice Emitted when an enabled Omni Cron event arrives from `LEGACY_SYSTEM`.
    event CronHeartbeat(uint256 reactiveBlockNumber, uint256 cronBlockNumber);

    /// @notice Emitted when protocol Cron monitoring is enabled or disabled.
    event CronSubscriptionUpdated(uint256 indexed cronTopic, bool enabled);

    error ZeroAddress();
    error ZeroChainId();
    error VaultAlreadyConfigured();
    error InvalidCronTopic();

    mapping(uint256 flowId => MirroredFlow) private _flows;
    mapping(address owner => uint256[]) private _ownerFlowIds;
    mapping(address owner => mapping(address token => uint256[])) private _incomingFlowIds;
    mapping(address owner => mapping(address token => uint256[])) private _guardFlowIds;

    /// @notice Reference counts of active dynamic `Transfer` subscriptions per `(owner, token)`.
    mapping(address owner => mapping(address token => uint256)) public incomingSubCount;
    mapping(address owner => mapping(address token => uint256)) public guardSubCount;

    /// @notice Deduplicates log records if multiple subscriptions match the same origin event.
    mapping(uint256 chainId => mapping(uint256 txHash => mapping(uint256 logIndex => bool))) public processedLogs;

    /**
     * @notice Statically subscribes to `FlowRegistry` events (`FlowCreated`, `FlowUpdated`, `FlowDeleted`).
     * @param originChainId_ Origin and destination chain ID (84532 for Base Sepolia).
     * @param flowRegistry_ Deployed `FlowRegistry` address on `originChainId_`.
     * @param flowVault_ Optional `FlowVault` address (or `address(0)` to set via `setFlowVault`).
     */
    constructor(uint256 originChainId_, address flowRegistry_, address flowVault_) payable Ownable(msg.sender) {
        if (originChainId_ == 0) revert ZeroChainId();
        if (flowRegistry_ == address(0)) revert ZeroAddress();

        ORIGIN_CHAIN_ID = originChainId_;
        FLOW_REGISTRY = flowRegistry_;

        if (flowVault_ != address(0)) {
            flowVault = flowVault_;
            emit FlowVaultConfigured(flowVault_);
        }

        SYSTEM.subscribe(
            originChainId_,
            flowRegistry_,
            uint256(FlowRegistry.FlowCreated.selector),
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
        SYSTEM.subscribe(
            originChainId_,
            flowRegistry_,
            uint256(FlowRegistry.FlowUpdated.selector),
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
        SYSTEM.subscribe(
            originChainId_,
            flowRegistry_,
            uint256(FlowRegistry.FlowDeleted.selector),
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
        SYSTEM.subscribe(
            originChainId_,
            flowRegistry_,
            uint256(FlowRegistry.SafeAddressChanged.selector),
            REACTIVE_IGNORE,
            REACTIVE_IGNORE,
            REACTIVE_IGNORE
        );
    }

    /**
     * @notice Sets the destination `FlowVault` address once after deployment on Base Sepolia.
     * @param flowVault_ Deployed `FlowVault` address.
     */
    function setFlowVault(address flowVault_) external onlyOwner {
        if (flowVault_ == address(0)) revert ZeroAddress();
        if (flowVault != address(0)) revert VaultAlreadyConfigured();
        flowVault = flowVault_;
        emit FlowVaultConfigured(flowVault_);
    }

    /**
     * @notice Enables or switches the protocol Cron heartbeat subscription on `LEGACY_SYSTEM`.
     * @param cronTopic One of `CRON_100_TOPIC`, `CRON_1000_TOPIC`, or `CRON_10000_TOPIC`.
     */
    function enableCron(uint256 cronTopic) external onlyOwner {
        if (cronTopic != CRON_100_TOPIC && cronTopic != CRON_1000_TOPIC && cronTopic != CRON_10000_TOPIC) {
            revert InvalidCronTopic();
        }
        uint256 previous = activeCronTopic;
        activeCronTopic = cronTopic;

        if (previous != 0) {
            emit CronSubscriptionUpdated(previous, false);
            SYSTEM.unsubscribe(block.chainid, LEGACY_SYSTEM, previous, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        }
        emit CronSubscriptionUpdated(cronTopic, true);
        SYSTEM.subscribe(block.chainid, LEGACY_SYSTEM, cronTopic, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    /**
     * @notice Disables the active protocol Cron subscription if enabled.
     */
    function disableCron() external onlyOwner {
        uint256 current = activeCronTopic;
        if (current != 0) {
            activeCronTopic = 0;
            emit CronSubscriptionUpdated(current, false);
            SYSTEM.unsubscribe(block.chainid, LEGACY_SYSTEM, current, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        }
    }

    /**
     * @notice Covers any outstanding system-contract debt from this contract's lREACT balance.
     */
    function coverDebt() external {
        _coverDebt();
    }

    /**
     * @notice Entry point invoked by the Omni system contract for registry, transfer, or cron logs.
     * @param log_ Intercepted EVM log record.
     */
    function react(LogRecord calldata log_) external override onlySystem {
        if (log_.contractAddress == LEGACY_SYSTEM && log_.chainId == block.chainid) {
            _handleCron(log_);
            return;
        }

        if (log_.chainId != ORIGIN_CHAIN_ID) return;
        if (processedLogs[log_.chainId][log_.txHash][log_.logIndex]) return;
        processedLogs[log_.chainId][log_.txHash][log_.logIndex] = true;

        if (log_.contractAddress == FLOW_REGISTRY) {
            _handleRegistryEvent(log_);
            return;
        }

        if (log_.topic0 == TRANSFER_TOPIC && flowVault != address(0)) {
            _handleTransfer(log_);
        }
    }

    /**
     * @notice Returns the mirrored flow state for `flowId`.
     * @param flowId Flow identifier.
     * @return MirroredFlow struct.
     */
    function getFlow(uint256 flowId) external view returns (MirroredFlow memory) {
        return _flows[flowId];
    }

    function _handleCron(LogRecord calldata log_) internal {
        uint256 cronNumber = log_.data.length >= 32 ? abi.decode(log_.data, (uint256)) : log_.blockNumber;
        emit CronHeartbeat(block.number, cronNumber);
        uint256 debtAmount = SYSTEM.debt(address(this));
        if (debtAmount > 0 && address(this).balance >= debtAmount) {
            _coverDebt();
        }
    }

    function _handleRegistryEvent(LogRecord calldata log_) internal {
        uint256 t0 = log_.topic0;
        uint256 flowId = log_.topic1;

        if (t0 == uint256(FlowRegistry.FlowCreated.selector)) {
            // forge-lint: disable-next-line(unsafe-typecast)
            address owner_ = address(uint160(log_.topic2));
            // forge-lint: disable-next-line(unsafe-typecast)
            address token = address(uint160(log_.topic3));

            (
                FlowRegistry.FlowType flowType,
                address safeAddress,
                address overflowRecipient,
                FlowRegistry.Bucket[] memory buckets,
                uint256 guardThreshold,
                address[] memory blocklist
            ) = abi.decode(
                log_.data, (FlowRegistry.FlowType, address, address, FlowRegistry.Bucket[], uint256, address[])
            );

            _storeCreatedFlow(
                flowId, owner_, token, flowType, safeAddress, overflowRecipient, buckets, guardThreshold, blocklist
            );
        } else if (t0 == uint256(FlowRegistry.FlowUpdated.selector)) {
            bool isPaused = abi.decode(log_.data, (bool));
            if (_flows[flowId].id != 0 && !_flows[flowId].deleted) {
                _flows[flowId].paused = isPaused;
            }
        } else if (t0 == uint256(FlowRegistry.FlowDeleted.selector)) {
            _deleteMirroredFlow(flowId);
        } else if (t0 == uint256(FlowRegistry.SafeAddressChanged.selector)) {
            // forge-lint: disable-next-line(unsafe-typecast)
            address newSafe = address(uint160(log_.topic3));
            if (_flows[flowId].id != 0 && !_flows[flowId].deleted) {
                _flows[flowId].safeAddress = newSafe;
            }
        }
    }

    function _storeCreatedFlow(
        uint256 flowId,
        address owner_,
        address token,
        FlowRegistry.FlowType flowType,
        address safeAddress,
        address overflowRecipient,
        FlowRegistry.Bucket[] memory buckets,
        uint256 guardThreshold,
        address[] memory blocklist
    ) internal {
        MirroredFlow storage f = _flows[flowId];
        f.id = flowId;
        f.owner = owner_;
        f.token = token;
        f.flowType = flowType;
        f.safeAddress = safeAddress;
        f.overflowRecipient = overflowRecipient;
        f.guardThreshold = guardThreshold;
        f.paused = false;
        f.deleted = false;

        delete f.buckets;
        delete f.blocklist;

        for (uint256 i = 0; i < buckets.length; ++i) {
            f.buckets.push(buckets[i]);
        }
        for (uint256 i = 0; i < blocklist.length; ++i) {
            f.blocklist.push(blocklist[i]);
        }

        _ownerFlowIds[owner_].push(flowId);

        if (flowType == FlowRegistry.FlowType.Guard) {
            _guardFlowIds[owner_][token].push(flowId);
            if (guardSubCount[owner_][token]++ == 0) {
                SYSTEM.subscribe(
                    ORIGIN_CHAIN_ID, token, TRANSFER_TOPIC, uint256(uint160(owner_)), REACTIVE_IGNORE, REACTIVE_IGNORE
                );
            }
        } else {
            _incomingFlowIds[owner_][token].push(flowId);
            if (incomingSubCount[owner_][token]++ == 0) {
                SYSTEM.subscribe(
                    ORIGIN_CHAIN_ID, token, TRANSFER_TOPIC, REACTIVE_IGNORE, uint256(uint160(owner_)), REACTIVE_IGNORE
                );
            }
        }
    }

    function _deleteMirroredFlow(uint256 flowId) internal {
        MirroredFlow storage f = _flows[flowId];
        if (f.id == 0 || f.deleted) return;

        f.deleted = true;
        f.paused = true;

        address owner_ = f.owner;
        address token = f.token;

        if (f.flowType == FlowRegistry.FlowType.Guard) {
            _removeFlowId(_guardFlowIds[owner_][token], flowId);
            uint256 remaining = --guardSubCount[owner_][token];
            if (remaining == 0) {
                SYSTEM.unsubscribe(
                    ORIGIN_CHAIN_ID, token, TRANSFER_TOPIC, uint256(uint160(owner_)), REACTIVE_IGNORE, REACTIVE_IGNORE
                );
            }
        } else {
            _removeFlowId(_incomingFlowIds[owner_][token], flowId);
            uint256 remaining = --incomingSubCount[owner_][token];
            if (remaining == 0) {
                SYSTEM.unsubscribe(
                    ORIGIN_CHAIN_ID, token, TRANSFER_TOPIC, REACTIVE_IGNORE, uint256(uint160(owner_)), REACTIVE_IGNORE
                );
            }
        }
    }

    function _handleTransfer(LogRecord calldata log_) internal {
        if (log_.data.length < 32) return;

        address token = log_.contractAddress;
        // forge-lint: disable-next-line(unsafe-typecast)
        address from = address(uint160(log_.topic1));
        // forge-lint: disable-next-line(unsafe-typecast)
        address to = address(uint160(log_.topic2));
        if (from == to) return;

        uint256 value = abi.decode(log_.data, (uint256));
        if (value == 0) return;

        _routeGuardFlows(log_, token, from, to, value);
        _routeIncomingFlows(log_, token, from, to, value);
    }

    /**
     * @notice Evaluates Guard rules for outgoing transfers and requests `FlowVault.lockdown` on threshold or blocklist hits.
     * @dev Guard protects the remaining funds the vault can reach and cannot reverse the first malicious transfer.
     */
    function _routeGuardFlows(LogRecord calldata log_, address token, address from, address to, uint256 value) internal {
        uint256[] storage ids = _guardFlowIds[from][token];
        for (uint256 i = 0; i < ids.length; ++i) {
            MirroredFlow storage f = _flows[ids[i]];
            if (f.deleted || f.paused) continue;

            if (_isFlowBucketOrSafe(f, to) || _isOwnerPayoutRecipient(from, token, to)) {
                emit LoopTransferIgnored(f.id, token, to);
                continue;
            }

            if (value >= f.guardThreshold || _isInList(f.blocklist, to)) {
                _pauseAllOwnerMirrors(from);
                emit GuardCallbackRequested(f.id, from, token, to, value, log_.txHash);

                bytes memory payload = abi.encodeWithSelector(
                    FlowVault.lockdown.selector, address(0), f.id, log_.txHash, log_.logIndex
                );

                SYSTEM.requestCallbackV_1_0(
                    ISystemContract.CallbackConfiguration_V_1_0({
                        chainId: ORIGIN_CHAIN_ID,
                        recipient: flowVault,
                        gasLimit: GUARD_CALLBACK_GAS_LIMIT,
                        payload: payload
                    })
                );
                break;
            }
        }
    }

    function _routeIncomingFlows(LogRecord calldata log_, address token, address from, address to, uint256 value)
        internal
    {
        uint256[] storage ids = _incomingFlowIds[to][token];
        for (uint256 i = 0; i < ids.length; ++i) {
            MirroredFlow storage f = _flows[ids[i]];
            if (f.deleted || f.paused) continue;

            if (_isFlowBucketOrSafe(f, to) || _isOwnerPayoutRecipient(from, token, to)) {
                emit LoopTransferIgnored(f.id, token, to);
                continue;
            }

            if (_isInList(f.blocklist, from)) continue;

            if (f.flowType == FlowRegistry.FlowType.Split || f.flowType == FlowRegistry.FlowType.Goal) {
                _dispatchSplit(log_, f, token, to, value);
            }
        }
    }

    function _dispatchSplit(
        LogRecord calldata log_,
        MirroredFlow storage f,
        address token,
        address owner_,
        uint256 value
    ) internal {
        uint256 len = f.buckets.length;
        if (len == 0 || value == 0) return;

        emit SplitCallbackRequested(f.id, owner_, token, value, log_.txHash);

        bytes memory payload = abi.encodeWithSelector(
            FlowVault.executeSplit.selector, address(0), f.id, value, log_.txHash, log_.logIndex
        );

        // forge-lint: disable-next-line(unsafe-typecast)
        uint64 gasLimit = uint64(BASE_CALLBACK_GAS_LIMIT + len * PER_BUCKET_GAS_LIMIT);
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: ORIGIN_CHAIN_ID,
                recipient: flowVault,
                gasLimit: gasLimit,
                payload: payload
            })
        );
    }

    function _pauseAllOwnerMirrors(address owner_) internal {
        uint256[] storage ids = _ownerFlowIds[owner_];
        for (uint256 i = 0; i < ids.length; ++i) {
            MirroredFlow storage f = _flows[ids[i]];
            if (!f.deleted) {
                f.paused = true;
            }
        }
    }

    function _isOwnerPayoutRecipient(address owner_, address token, address recipient) internal view returns (bool) {
        uint256[] storage inc = _incomingFlowIds[owner_][token];
        for (uint256 i = 0; i < inc.length; ++i) {
            MirroredFlow storage f = _flows[inc[i]];
            if (!f.deleted && _isFlowBucketOrSafe(f, recipient)) return true;
        }
        uint256[] storage grd = _guardFlowIds[owner_][token];
        for (uint256 i = 0; i < grd.length; ++i) {
            MirroredFlow storage f = _flows[grd[i]];
            if (!f.deleted && _isFlowBucketOrSafe(f, recipient)) return true;
        }
        return false;
    }

    function _isFlowBucketOrSafe(MirroredFlow storage f, address recipient) internal view returns (bool) {
        if (f.safeAddress != address(0) && recipient == f.safeAddress) return true;
        if (f.overflowRecipient != address(0) && recipient == f.overflowRecipient && recipient != f.owner) {
            return true;
        }
        for (uint256 i = 0; i < f.buckets.length; ++i) {
            address bRec = f.buckets[i].recipient;
            if (bRec == recipient && bRec != f.owner) return true;
        }
        return false;
    }

    function _isInList(address[] storage list, address addr) internal view returns (bool) {
        for (uint256 i = 0; i < list.length; ++i) {
            if (list[i] == addr) return true;
        }
        return false;
    }

    function _removeFlowId(uint256[] storage list, uint256 flowId) internal {
        for (uint256 i = 0; i < list.length; ++i) {
            if (list[i] == flowId) {
                list[i] = list[list.length - 1];
                list.pop();
                return;
            }
        }
    }
}
