// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Ownable } from "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title FlowRegistry
 * @notice Base Sepolia registry for ChainFlow Split, Goal, and Guard autopilot flows.
 * @dev Emits full configuration payloads in `FlowCreated`, `FlowUpdated`, `FlowDeleted`, and `SafeAddressChanged`
 *      so `ChainFlowReactive` on Lasna can mirror all state without origin-chain reads.
 */
contract FlowRegistry is Ownable {
    /// @notice Basis points denominator (100% = 10_000).
    uint16 public constant MAX_BPS = 10_000;

    /// @notice Maximum number of buckets allowed per flow.
    uint256 public constant MAX_BUCKETS = 5;

    /// @notice Maximum number of blocklisted addresses allowed per flow.
    uint256 public constant MAX_BLOCKLIST = 20;

    /// @notice Timelock delay before a requested Guard safe-address change takes effect.
    uint256 public constant SAFE_ADDRESS_DELAY = 5 minutes;

    enum FlowType {
        Split,
        Goal,
        Guard
    }

    struct Bucket {
        address recipient;
        uint16 bps;
        uint256 target;
    }

    struct Flow {
        uint256 id;
        address owner;
        FlowType flowType;
        address token;
        address safeAddress;
        address overflowRecipient;
        uint256 guardThreshold;
        uint256 protectedCap;
        bool paused;
        bool deleted;
    }

    struct PendingSafeChange {
        address newSafeAddress;
        uint256 executeAfter;
    }

    /// @notice Emitted when a user creates a flow, carrying all fields required by `ChainFlowReactive`.
    event FlowCreated(
        uint256 indexed flowId,
        address indexed owner,
        address indexed token,
        FlowType flowType,
        address safeAddress,
        address overflowRecipient,
        Bucket[] buckets,
        uint256 guardThreshold,
        address[] blocklist
    );

    /// @notice Emitted when a flow is paused or resumed.
    event FlowUpdated(uint256 indexed flowId, address indexed owner, bool paused);

    /// @notice Emitted when a flow is permanently deleted.
    event FlowDeleted(uint256 indexed flowId, address indexed owner, address indexed token, FlowType flowType);

    /// @notice Emitted when a Guard safe-address change is queued under the 5-minute timelock.
    event SafeAddressChangeRequested(
        uint256 indexed flowId, address indexed owner, address indexed newSafeAddress, uint256 executeAfter
    );

    /// @notice Emitted when a queued Guard safe-address change is executed after the timelock elapses.
    event SafeAddressChanged(uint256 indexed flowId, address indexed owner, address indexed newSafeAddress);

    /// @notice Emitted when a queued Guard safe-address change is cancelled by the owner.
    event SafeAddressChangeCancelled(uint256 indexed flowId, address indexed owner);

    /// @notice Emitted when the authorized `FlowVault` address is configured.
    event VaultSet(address indexed vault);

    error ZeroAddress();
    error InvalidBucketsLength();
    error InvalidBps();
    error InvalidBpsSum();
    error InvalidGoalTarget();
    error InvalidGuardConfig();
    error BlocklistTooLong();
    error FlowNotFound();
    error NotFlowOwner();
    error FlowAlreadyDeleted();
    error InvalidPauseState();
    error OnlyVault();
    error NotGuardFlow();
    error NoPendingSafeChange();
    error SafeAddressTimelockActive(uint256 executeAfter);

    /// @notice Next flow ID to assign (starts at 1).
    uint256 public nextFlowId = 1;

    /// @notice Authorized `FlowVault` contract permitted to pause flows on Guard lockdown.
    address public vault;

    mapping(uint256 flowId => Flow) private _flows;
    mapping(uint256 flowId => Bucket[]) private _flowBuckets;
    mapping(uint256 flowId => address[]) private _flowBlocklists;
    mapping(uint256 flowId => PendingSafeChange) public pendingSafeChanges;
    mapping(address owner => uint256[]) private _ownerFlowIds;

    constructor() Ownable(msg.sender) {}

    /**
     * @notice Sets the authorized `FlowVault` address allowed to pause flows when Guard triggers lockdown.
     * @param vault_ Deployed `FlowVault` address on Base Sepolia.
     */
    function setVault(address vault_) external onlyOwner {
        if (vault_ == address(0)) revert ZeroAddress();
        vault = vault_;
        emit VaultSet(vault_);
    }

    /**
     * @notice Creates a new Split, Goal, or Guard flow for `msg.sender`.
     * @param flowType Flow mode (`Split`, `Goal`, or `Guard`).
     * @param token ERC-20 token address monitored by the flow.
     * @param safeAddress Safe destination address (required for `Guard`, optional otherwise).
     * @param overflowRecipient Destination receiving overflow once any goal bucket reaches `target` (defaults to owner if zero).
     * @param buckets Allocation buckets (`1..5`, `bps` summing to `10_000`; optional for `Guard`).
     * @param guardThreshold Minimum outgoing transfer amount triggering `Guard`.
     * @param protectedCap Maximum token amount `FlowVault.lockdown` may sweep (required > 0 for `Guard`).
     * @param blocklist Addresses ignored as senders (`Split`/`Goal`) or flagged as destinations (`Guard`).
     * @return flowId Newly assigned flow identifier.
     */
    function createFlow(
        FlowType flowType,
        address token,
        address safeAddress,
        address overflowRecipient,
        Bucket[] calldata buckets,
        uint256 guardThreshold,
        uint256 protectedCap,
        address[] calldata blocklist
    ) external returns (uint256 flowId) {
        if (token == address(0)) revert ZeroAddress();
        if (blocklist.length > MAX_BLOCKLIST) revert BlocklistTooLong();

        for (uint256 i = 0; i < blocklist.length; ++i) {
            if (blocklist[i] == address(0)) revert ZeroAddress(); // forge-lint: disable-line(require-revert-in-loop)
        }

        _validateFlowParams(flowType, msg.sender, safeAddress, buckets, guardThreshold, protectedCap);

        flowId = nextFlowId++;
        _flows[flowId] = Flow({
            id: flowId,
            owner: msg.sender,
            flowType: flowType,
            token: token,
            safeAddress: safeAddress,
            overflowRecipient: overflowRecipient,
            guardThreshold: guardThreshold,
            protectedCap: protectedCap,
            paused: false,
            deleted: false
        });

        for (uint256 i = 0; i < buckets.length; ++i) {
            _flowBuckets[flowId].push(buckets[i]);
        }
        for (uint256 i = 0; i < blocklist.length; ++i) {
            _flowBlocklists[flowId].push(blocklist[i]);
        }

        _ownerFlowIds[msg.sender].push(flowId);

        emit FlowCreated(
            flowId,
            msg.sender,
            token,
            flowType,
            safeAddress,
            overflowRecipient,
            buckets,
            guardThreshold,
            blocklist
        );
    }

    /**
     * @notice Requests a Guard safe-address change subject to the `SAFE_ADDRESS_DELAY` (5-minute) timelock.
     * @param flowId Guard flow identifier.
     * @param newSafeAddress Proposed new safe destination address.
     */
    function requestSafeAddressChange(uint256 flowId, address newSafeAddress) external {
        Flow storage flow = _requireOwnedActiveFlow(flowId, msg.sender);
        if (flow.flowType != FlowType.Guard) revert NotGuardFlow();
        if (newSafeAddress == address(0) || newSafeAddress == msg.sender) revert InvalidGuardConfig();

        uint256 executeAfter = block.timestamp + SAFE_ADDRESS_DELAY;
        pendingSafeChanges[flowId] = PendingSafeChange({ newSafeAddress: newSafeAddress, executeAfter: executeAfter });

        emit SafeAddressChangeRequested(flowId, msg.sender, newSafeAddress, executeAfter);
    }

    /**
     * @notice Applies a previously requested Guard safe-address change after the 5-minute timelock elapses.
     * @param flowId Guard flow identifier.
     */
    function executeSafeAddressChange(uint256 flowId) external {
        Flow storage flow = _requireOwnedActiveFlow(flowId, msg.sender);
        if (flow.flowType != FlowType.Guard) revert NotGuardFlow();

        PendingSafeChange memory pending = pendingSafeChanges[flowId];
        if (pending.newSafeAddress == address(0)) revert NoPendingSafeChange();
        if (block.timestamp < pending.executeAfter) {
            revert SafeAddressTimelockActive(pending.executeAfter);
        }

        delete pendingSafeChanges[flowId];
        flow.safeAddress = pending.newSafeAddress;

        emit SafeAddressChanged(flowId, msg.sender, pending.newSafeAddress);
    }

    /**
     * @notice Cancels a pending Guard safe-address change.
     * @param flowId Guard flow identifier.
     */
    function cancelSafeAddressChange(uint256 flowId) external {
        _requireOwnedActiveFlow(flowId, msg.sender);
        if (pendingSafeChanges[flowId].newSafeAddress == address(0)) revert NoPendingSafeChange();
        delete pendingSafeChanges[flowId];
        emit SafeAddressChangeCancelled(flowId, msg.sender);
    }

    /**
     * @notice Pauses an active flow owned by `msg.sender`.
     * @param flowId Flow identifier.
     */
    function pauseFlow(uint256 flowId) external {
        Flow storage flow = _requireOwnedActiveFlow(flowId, msg.sender);
        if (flow.paused) revert InvalidPauseState();
        flow.paused = true;
        emit FlowUpdated(flowId, msg.sender, true);
    }

    /**
     * @notice Resumes a paused flow. Only the flow owner can resume.
     * @param flowId Flow identifier.
     */
    function resumeFlow(uint256 flowId) external {
        Flow storage flow = _requireOwnedActiveFlow(flowId, msg.sender);
        if (!flow.paused) revert InvalidPauseState();
        flow.paused = false;
        emit FlowUpdated(flowId, msg.sender, false);
    }

    /**
     * @notice Permanently deletes a flow owned by `msg.sender` and triggers reactive unsubscription.
     * @param flowId Flow identifier.
     */
    function deleteFlow(uint256 flowId) external {
        Flow storage flow = _requireOwnedActiveFlow(flowId, msg.sender);
        flow.deleted = true;
        flow.paused = true;
        delete pendingSafeChanges[flowId];
        emit FlowDeleted(flowId, msg.sender, flow.token, flow.flowType);
    }

    /**
     * @notice Pauses every non-deleted flow for `owner_` when `FlowVault.lockdown` executes.
     * @param owner_ Protected flow owner wallet.
     */
    function pauseAllFlows(address owner_) external {
        if (msg.sender != vault) revert OnlyVault();
        uint256[] storage ids = _ownerFlowIds[owner_];
        for (uint256 i = 0; i < ids.length; ++i) {
            Flow storage flow = _flows[ids[i]];
            if (!flow.deleted && !flow.paused) {
                flow.paused = true;
                emit FlowUpdated(flow.id, owner_, true);
            }
        }
    }

    /**
     * @notice Returns flow metadata for `flowId`.
     * @param flowId Flow identifier.
     * @return Flow struct.
     */
    function getFlow(uint256 flowId) external view returns (Flow memory) {
        return _flows[flowId];
    }

    /**
     * @notice Returns buckets configured for `flowId`.
     * @param flowId Flow identifier.
     * @return Array of Bucket structs.
     */
    function getBuckets(uint256 flowId) external view returns (Bucket[] memory) {
        return _flowBuckets[flowId];
    }

    /**
     * @notice Returns blocklist addresses configured for `flowId`.
     * @param flowId Flow identifier.
     * @return Array of blocklisted addresses.
     */
    function getBlocklist(uint256 flowId) external view returns (address[] memory) {
        return _flowBlocklists[flowId];
    }

    /**
     * @notice Returns all flow IDs created by `owner_`.
     * @param owner_ Owner wallet address.
     * @return Array of flow IDs.
     */
    function getOwnerFlows(address owner_) external view returns (uint256[] memory) {
        return _ownerFlowIds[owner_];
    }

    function _validateFlowParams(
        FlowType flowType,
        address owner_,
        address safeAddress,
        Bucket[] calldata buckets,
        uint256 guardThreshold,
        uint256 protectedCap
    ) internal pure {
        if (flowType == FlowType.Guard) {
            if (safeAddress == address(0) || safeAddress == owner_ || guardThreshold == 0 || protectedCap == 0) {
                revert InvalidGuardConfig();
            }
            if (buckets.length == 0) return;
        }

        if (buckets.length == 0 || buckets.length > MAX_BUCKETS) {
            revert InvalidBucketsLength();
        }

        uint256 bpsSum = 0;
        bool hasGoalTarget = false;
        for (uint256 i = 0; i < buckets.length; ++i) {
            if (buckets[i].recipient == address(0)) revert ZeroAddress(); // forge-lint: disable-line(require-revert-in-loop)
            if (buckets[i].bps == 0) revert InvalidBps(); // forge-lint: disable-line(require-revert-in-loop)
            if (buckets[i].target > 0) hasGoalTarget = true;
            bpsSum += buckets[i].bps;
        }

        if (bpsSum != MAX_BPS) revert InvalidBpsSum();
        if (flowType == FlowType.Goal && !hasGoalTarget) revert InvalidGoalTarget();
    }

    function _requireOwnedActiveFlow(uint256 flowId, address caller) internal view returns (Flow storage flow) {
        flow = _flows[flowId];
        if (flow.id == 0) revert FlowNotFound();
        if (flow.owner != caller) revert NotFlowOwner();
        if (flow.deleted) revert FlowAlreadyDeleted();
    }
}
