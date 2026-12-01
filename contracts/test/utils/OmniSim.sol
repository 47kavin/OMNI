// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { CommonBase } from "forge-std/Base.sol";
import { Vm } from "forge-std/Vm.sol";
import { IReactive } from "@reactive/interfaces/IReactive.sol";
import { ISystemContract } from "@reactive/interfaces/ISystemContract.sol";
import { IPayable } from "@reactive/interfaces/IPayable.sol";

/**
 * @title OmniMockSystem
 * @notice Minimal mock Reactive Omni system contract etched at `0x8888...8888`.
 * @dev Emits only `Subscribe`, `Unsubscribe`, and `CallbackRequest` logs for `OmniSim` to consume.
 */
contract OmniMockSystem is ISystemContract {
    event Subscribe(
        address indexed subscriber,
        uint256 chainId,
        address contract_,
        uint256 topic0,
        uint256 topic1,
        uint256 topic2,
        uint256 topic3
    );

    event Unsubscribe(
        address indexed subscriber,
        uint256 chainId,
        address contract_,
        uint256 topic0,
        uint256 topic1,
        uint256 topic2,
        uint256 topic3
    );

    event CallbackRequest(
        address indexed caller, uint256 chainId, address recipient, uint64 gasLimit, bytes payload
    );

    receive() external payable {}

    function debt(address) external pure override returns (uint256) {
        return 0;
    }

    function subscribe(
        uint256 chainId_,
        address contract_,
        uint256 topic0_,
        uint256 topic1_,
        uint256 topic2_,
        uint256 topic3_
    ) external override {
        emit Subscribe(msg.sender, chainId_, contract_, topic0_, topic1_, topic2_, topic3_);
    }

    function unsubscribe(
        uint256 chainId_,
        address contract_,
        uint256 topic0_,
        uint256 topic1_,
        uint256 topic2_,
        uint256 topic3_
    ) external override {
        emit Unsubscribe(msg.sender, chainId_, contract_, topic0_, topic1_, topic2_, topic3_);
    }

    function requestCallback(CallbackVersion version_, bytes memory config_) external override {
        if (version_ == CallbackVersion.V_1_0) {
            CallbackConfiguration_V_1_0 memory cfg = abi.decode(config_, (CallbackConfiguration_V_1_0));
            emit CallbackRequest(msg.sender, cfg.chainId, cfg.recipient, cfg.gasLimit, cfg.payload);
        }
    }

    function requestCallbackV_1_0(CallbackConfiguration_V_1_0 memory config_) external override {
        emit CallbackRequest(msg.sender, config_.chainId, config_.recipient, config_.gasLimit, config_.payload);
    }
}

/**
 * @title OmniCallbackProxy
 * @notice Mock destination Callback Proxy that overwrites the first ABI argument (`bytes[4..36]`)
 *         with the authenticated reactive contract address before calling the destination contract.
 */
contract OmniCallbackProxy is IPayable {
    error CallbackDeliveryFailed(bytes reason);

    receive() external payable {}

    function debt(address) external pure override returns (uint256) {
        return 0;
    }

    /**
     * @notice Injects `reactiveSender` into the first 32-byte argument slot of `payload` and invokes `recipient`.
     */
    function deliverCallback(address reactiveSender, address recipient, uint64 gasLimit, bytes memory payload)
        external
    {
        require(payload.length >= 36, "Payload missing sender slot");
        assembly {
            mstore(add(payload, 36), reactiveSender)
        }
        uint256 callGas = gasLimit == 0 ? gasleft() : uint256(gasLimit);
        (bool ok, bytes memory ret) = recipient.call{ gas: callGas }(payload);
        if (!ok) {
            revert CallbackDeliveryFailed(ret);
        }
    }
}

/**
 * @title OmniSim
 * @notice End-to-end Reactive Omni simulator for Foundry tests.
 * @dev Etches `OmniMockSystem` at `0x8888...8888`, listens to emitted logs via `vm.getRecordedLogs()`,
 *      tracks `Subscribe`/`Unsubscribe`, delivers matching logs to `react()`, and forwards `CallbackRequest`
 *      through `OmniCallbackProxy` until the system goes quiet.
 */
contract OmniSim is CommonBase {
    address public constant SYSTEM_ADDR = 0x8888888888888888888888888888888888888888;
    uint256 public constant REACTIVE_IGNORE = 0xa65f96fc951c35ead38878e0f0b7a3c744a6f5ccc1476b313353ce31712313ad;

    struct Subscription {
        address subscriber;
        uint256 chainId;
        address contract_;
        uint256 topic0;
        uint256 topic1;
        uint256 topic2;
        uint256 topic3;
        bool active;
    }

    struct PendingCallback {
        address caller;
        uint256 chainId;
        address recipient;
        uint64 gasLimit;
        bytes payload;
    }

    uint256 public immutable ORIGIN_CHAIN_ID;
    OmniCallbackProxy public immutable CALLBACK_PROXY;

    Subscription[] public subscriptions;
    uint256 public txCounter = 1;
    uint256 public totalCallbacksDelivered;
    uint256 public totalReactInvocations;

    error RelayDidNotSettle();

    constructor(uint256 originChainId_) {
        ORIGIN_CHAIN_ID = originChainId_;

        OmniMockSystem impl = new OmniMockSystem();
        vm.etch(SYSTEM_ADDR, address(impl).code);

        CALLBACK_PROXY = new OmniCallbackProxy();
        vm.recordLogs();
    }

    /**
     * @notice Drains recorded logs, updates subscriptions, invokes `react()` on matching subscribers,
     *         and executes emitted `CallbackRequest`s via `CALLBACK_PROXY` until no new logs are produced.
     */
    function relayUntilQuiet() external {
        uint256 maxPasses = 32;
        for (uint256 pass = 0; pass < maxPasses; ++pass) {
            Vm.Log[] memory logs = vm.getRecordedLogs();
            vm.recordLogs();

            if (logs.length == 0) {
                return;
            }

            PendingCallback[] memory pending = new PendingCallback[](logs.length);
            uint256 pendingCount = 0;

            uint256 batchTxHash = txCounter++;
            for (uint256 i = 0; i < logs.length; ++i) {
                Vm.Log memory entry = logs[i];
                if (entry.emitter == SYSTEM_ADDR) {
                    bytes32 sig = entry.topics[0];
                    if (sig == OmniMockSystem.Subscribe.selector) {
                        _applySubscribe(entry);
                    } else if (sig == OmniMockSystem.Unsubscribe.selector) {
                        _applyUnsubscribe(entry);
                    } else if (sig == OmniMockSystem.CallbackRequest.selector) {
                        pending[pendingCount++] = _decodeCallbackRequest(entry);
                    }
                    continue;
                }

                _deliverToMatchingSubscribers(entry, batchTxHash, i);
            }

            for (uint256 j = 0; j < pendingCount; ++j) {
                PendingCallback memory cb = pending[j];
                ++totalCallbacksDelivered;
                CALLBACK_PROXY.deliverCallback(cb.caller, cb.recipient, cb.gasLimit, cb.payload);
            }
        }

        revert RelayDidNotSettle();
    }

    /**
     * @notice Returns the number of currently active subscriptions recorded from `Subscribe` / `Unsubscribe` logs.
     */
    function activeSubscriptionCount() external view returns (uint256 count) {
        for (uint256 i = 0; i < subscriptions.length; ++i) {
            if (subscriptions[i].active) ++count;
        }
    }

    function _applySubscribe(Vm.Log memory entry) internal {
        // forge-lint: disable-next-line(unsafe-typecast)
        address subscriber = address(uint160(uint256(entry.topics[1])));
        (uint256 chainId_, address contract_, uint256 t0, uint256 t1, uint256 t2, uint256 t3) =
            abi.decode(entry.data, (uint256, address, uint256, uint256, uint256, uint256));

        subscriptions.push(
            Subscription({
                subscriber: subscriber,
                chainId: chainId_,
                contract_: contract_,
                topic0: t0,
                topic1: t1,
                topic2: t2,
                topic3: t3,
                active: true
            })
        );
    }

    function _applyUnsubscribe(Vm.Log memory entry) internal {
        // forge-lint: disable-next-line(unsafe-typecast)
        address subscriber = address(uint160(uint256(entry.topics[1])));
        (uint256 chainId_, address contract_, uint256 t0, uint256 t1, uint256 t2, uint256 t3) =
            abi.decode(entry.data, (uint256, address, uint256, uint256, uint256, uint256));

        for (uint256 i = 0; i < subscriptions.length; ++i) {
            Subscription storage s = subscriptions[i];
            if (
                s.active && s.subscriber == subscriber && s.chainId == chainId_ && s.contract_ == contract_
                    && s.topic0 == t0 && s.topic1 == t1 && s.topic2 == t2 && s.topic3 == t3
            ) {
                s.active = false;
            }
        }
    }

    function _decodeCallbackRequest(Vm.Log memory entry) internal pure returns (PendingCallback memory cb) {
        // forge-lint: disable-next-line(unsafe-typecast)
        cb.caller = address(uint160(uint256(entry.topics[1])));
        (cb.chainId, cb.recipient, cb.gasLimit, cb.payload) =
            abi.decode(entry.data, (uint256, address, uint64, bytes));
    }

    function _deliverToMatchingSubscribers(Vm.Log memory entry, uint256 txHash, uint256 logIndex) internal {
        uint256 t0 = entry.topics.length > 0 ? uint256(entry.topics[0]) : 0;
        uint256 t1 = entry.topics.length > 1 ? uint256(entry.topics[1]) : 0;
        uint256 t2 = entry.topics.length > 2 ? uint256(entry.topics[2]) : 0;
        uint256 t3 = entry.topics.length > 3 ? uint256(entry.topics[3]) : 0;

        IReactive.LogRecord memory rec = IReactive.LogRecord({
            chainId: ORIGIN_CHAIN_ID,
            contractAddress: entry.emitter,
            topic0: t0,
            topic1: t1,
            topic2: t2,
            topic3: t3,
            data: entry.data,
            blockNumber: block.number,
            opCode: 0,
            blockHash: 0,
            txHash: txHash,
            logIndex: logIndex
        });

        uint256 subLen = subscriptions.length;
        for (uint256 i = 0; i < subLen; ++i) {
            Subscription memory s = subscriptions[i];
            if (!s.active) continue;
            if (s.chainId != 0 && s.chainId != ORIGIN_CHAIN_ID) continue;
            if (s.contract_ != address(0) && s.contract_ != entry.emitter) continue;
            if (s.topic0 != REACTIVE_IGNORE && s.topic0 != t0) continue;
            if (s.topic1 != REACTIVE_IGNORE && s.topic1 != t1) continue;
            if (s.topic2 != REACTIVE_IGNORE && s.topic2 != t2) continue;
            if (s.topic3 != REACTIVE_IGNORE && s.topic3 != t3) continue;

            ++totalReactInvocations;
            vm.prank(SYSTEM_ADDR);
            IReactive(payable(s.subscriber)).react(rec);
        }
    }
}
