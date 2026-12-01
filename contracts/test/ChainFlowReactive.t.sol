// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test, Vm } from "forge-std/Test.sol";
import { FlowRegistry } from "../src/FlowRegistry.sol";
import { FlowVault } from "../src/FlowVault.sol";
import { ChainFlowReactive } from "../src/ChainFlowReactive.sol";
import { AbstractPayer } from "@reactive/base/AbstractPayer.sol";
import { IReactive } from "@reactive/interfaces/IReactive.sol";
import { ISystemContract } from "@reactive/interfaces/ISystemContract.sol";
import { IPayable } from "@reactive/interfaces/IPayable.sol";
import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract ReactiveTestERC20 is ERC20 {
    constructor() ERC20("Test USDC", "tUSDC") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract MockCallbackProxyE2E is IPayable {
    receive() external payable {}

    function debt(address) external pure override returns (uint256) {
        return 0;
    }

    function deliver(address recipient, bytes calldata payload) external returns (bool ok, bytes memory ret) {
        (ok, ret) = recipient.call(payload);
    }
}

contract MockOmniSystem is ISystemContract {
    struct Sub {
        address subscriber;
        uint256 chainId;
        address contract_;
        uint256 topic0;
        uint256 topic1;
        uint256 topic2;
        uint256 topic3;
        bool active;
    }

    Sub[] public subscriptions;
    CallbackConfiguration_V_1_0[] public callbacks;
    mapping(address => uint256) public debts;
    uint256 public nextCallbackIndex;

    receive() external payable {}

    function debt(address contract_) external view override returns (uint256) {
        return debts[contract_];
    }

    function setDebt(address contract_, uint256 amount) external {
        debts[contract_] = amount;
    }

    function subscribe(
        uint256 chainId_,
        address contract_,
        uint256 topic0_,
        uint256 topic1_,
        uint256 topic2_,
        uint256 topic3_
    ) external override {
        subscriptions.push(
            Sub({
                subscriber: msg.sender,
                chainId: chainId_,
                contract_: contract_,
                topic0: topic0_,
                topic1: topic1_,
                topic2: topic2_,
                topic3: topic3_,
                active: true
            })
        );
    }

    function unsubscribe(
        uint256 chainId_,
        address contract_,
        uint256 topic0_,
        uint256 topic1_,
        uint256 topic2_,
        uint256 topic3_
    ) external override {
        for (uint256 i = 0; i < subscriptions.length; ++i) {
            Sub storage s = subscriptions[i];
            if (
                s.active && s.subscriber == msg.sender && s.chainId == chainId_ && s.contract_ == contract_
                    && s.topic0 == topic0_ && s.topic1 == topic1_ && s.topic2 == topic2_ && s.topic3 == topic3_
            ) {
                s.active = false;
            }
        }
    }

    function requestCallback(CallbackVersion, bytes memory) external pure override {
        revert("Use requestCallbackV_1_0");
    }

    function requestCallbackV_1_0(CallbackConfiguration_V_1_0 memory config_) external override {
        callbacks.push(config_);
    }

    function dispatchReact(IReactive target, IReactive.LogRecord memory log_) external {
        target.react(log_);
    }

    function activeSubscriptionCount() external view returns (uint256 count) {
        for (uint256 i = 0; i < subscriptions.length; ++i) {
            if (subscriptions[i].active) ++count;
        }
    }

    function getSubscription(uint256 idx) external view returns (Sub memory) {
        return subscriptions[idx];
    }

    function callbackCount() external view returns (uint256) {
        return callbacks.length;
    }

    function getCallback(uint256 idx) external view returns (CallbackConfiguration_V_1_0 memory) {
        return callbacks[idx];
    }

    function relayPendingCallbacks(MockCallbackProxyE2E proxy, address reactiveSender) external {
        while (nextCallbackIndex < callbacks.length) {
            CallbackConfiguration_V_1_0 memory cfg = callbacks[nextCallbackIndex];
            ++nextCallbackIndex;

            bytes memory injected = cfg.payload;
            assembly {
                mstore(add(injected, 36), reactiveSender)
            }
            (bool ok, bytes memory ret) = proxy.deliver(cfg.recipient, injected);
            if (!ok) {
                assembly {
                    revert(add(ret, 32), mload(ret))
                }
            }
        }
    }
}

contract ChainFlowReactiveTest is Test {
    address internal constant SYSTEM_ADDR = 0x8888888888888888888888888888888888888888;
    address internal constant LEGACY_SYSTEM = 0x0000000000000000000000000000000000fffFfF;
    uint256 internal constant BASE_SEPOLIA = 84532;
    uint256 internal constant REACTIVE_IGNORE = 0xa65f96fc951c35ead38878e0f0b7a3c744a6f5ccc1476b313353ce31712313ad;

    MockOmniSystem internal system;
    MockCallbackProxyE2E internal proxy;
    FlowRegistry internal registry;
    ChainFlowReactive internal reactive;
    FlowVault internal vault;
    ReactiveTestERC20 internal usdc;
    ReactiveTestERC20 internal secondToken;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal bucketA = makeAddr("bucketA");
    address internal bucketB = makeAddr("bucketB");
    address internal goalWallet = makeAddr("goalWallet");
    address internal overflowWallet = makeAddr("overflowWallet");
    address internal safeWallet = makeAddr("safeWallet");
    address internal newSafeWallet = makeAddr("newSafeWallet");
    address internal attacker = makeAddr("attacker");

    uint256 internal txCounter = 1;

    function setUp() public {
        MockOmniSystem impl = new MockOmniSystem();
        vm.etch(SYSTEM_ADDR, address(impl).code);
        system = MockOmniSystem(payable(SYSTEM_ADDR));

        proxy = new MockCallbackProxyE2E();
        registry = new FlowRegistry();
        reactive = new ChainFlowReactive(BASE_SEPOLIA, address(registry), address(0));
        vault = new FlowVault(IPayable(payable(address(proxy))), address(reactive), registry);

        registry.setVault(address(vault));
        reactive.setFlowVault(address(vault));

        usdc = new ReactiveTestERC20();
        secondToken = new ReactiveTestERC20();
        vm.prank(alice);
        usdc.approve(address(vault), type(uint256).max);
    }

    function test_StaticRegistrySubscriptionsAndAuth() public {
        assertEq(system.activeSubscriptionCount(), 4);
        assertEq(system.getSubscription(0).topic0, uint256(FlowRegistry.FlowCreated.selector));
        assertEq(system.getSubscription(1).topic0, uint256(FlowRegistry.FlowUpdated.selector));
        assertEq(system.getSubscription(2).topic0, uint256(FlowRegistry.FlowDeleted.selector));
        assertEq(system.getSubscription(3).topic0, uint256(FlowRegistry.SafeAddressChanged.selector));

        vm.expectRevert(ChainFlowReactive.VaultAlreadyConfigured.selector);
        reactive.setFlowVault(address(vault));

        IReactive.LogRecord memory emptyLog;
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, attacker, SYSTEM_ADDR));
        reactive.react(emptyLog);
    }

    function test_Routing_SplitAndGoalIncomingTransfers() public {
        FlowRegistry.Bucket[] memory splitBuckets = new FlowRegistry.Bucket[](2);
        splitBuckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 3000, target: 0 });
        splitBuckets[1] = FlowRegistry.Bucket({ recipient: alice, bps: 7000, target: 0 });

        FlowRegistry.Bucket[] memory goalBuckets = new FlowRegistry.Bucket[](2);
        goalBuckets[0] = FlowRegistry.Bucket({ recipient: goalWallet, bps: 5000, target: 300e6 });
        goalBuckets[1] = FlowRegistry.Bucket({ recipient: alice, bps: 5000, target: 0 });

        vm.recordLogs();
        vm.startPrank(alice);
        registry.createFlow(
            FlowRegistry.FlowType.Split, address(usdc), address(0), address(0), splitBuckets, 0, 0, new address[](0)
        );
        registry.createFlow(
            FlowRegistry.FlowType.Goal, address(usdc), address(0), overflowWallet, goalBuckets, 0, 0, new address[](0)
        );
        vm.stopPrank();
        _forwardLogs();

        usdc.mint(bob, 1_000e6);
        vm.recordLogs();
        vm.prank(bob);
        require(usdc.transfer(alice, 1_000e6));
        _forwardLogs();

        assertEq(system.callbackCount(), 2);
        system.relayPendingCallbacks(proxy, address(reactive));

        assertEq(usdc.balanceOf(bucketA), 300e6);
        assertEq(usdc.balanceOf(goalWallet), 300e6);
        assertEq(usdc.balanceOf(overflowWallet), 200e6);
        assertEq(usdc.balanceOf(alice), 200e6);
    }

    function test_Guard_ThresholdHitTriggersLockdownAcrossAllFlows() public {
        FlowRegistry.Bucket[] memory splitBuckets = new FlowRegistry.Bucket[](2);
        splitBuckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 3000, target: 0 });
        splitBuckets[1] = FlowRegistry.Bucket({ recipient: alice, bps: 7000, target: 0 });

        vm.recordLogs();
        vm.startPrank(alice);
        uint256 splitId = registry.createFlow(
            FlowRegistry.FlowType.Split, address(usdc), address(0), address(0), splitBuckets, 0, 0, new address[](0)
        );
        uint256 secondTokenFlow = registry.createFlow(
            FlowRegistry.FlowType.Split,
            address(secondToken),
            address(0),
            address(0),
            splitBuckets,
            0,
            0,
            new address[](0)
        );
        uint256 guardId = registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(usdc),
            safeWallet,
            address(0),
            new FlowRegistry.Bucket[](0),
            500e6,
            400e6,
            new address[](0)
        );
        vm.stopPrank();
        _forwardLogs();

        usdc.mint(alice, 1_500e6);
        // Outgoing transfer == guardThreshold (500e6) to non-whitelisted address triggers lockdown
        vm.recordLogs();
        vm.prank(alice);
        require(usdc.transfer(attacker, 500e6));
        _forwardLogs();

        assertEq(system.callbackCount(), 1);
        assertEq(bytes4(system.getCallback(0).payload), FlowVault.lockdown.selector);

        vm.recordLogs();
        system.relayPendingCallbacks(proxy, address(reactive));
        _forwardLogs();

        // All Alice flows (even on secondToken) are paused; remaining 1_000e6 capped by protectedCap 400e6
        assertTrue(registry.getFlow(splitId).paused);
        assertTrue(registry.getFlow(secondTokenFlow).paused);
        assertTrue(registry.getFlow(guardId).paused);
        assertEq(usdc.balanceOf(safeWallet), 400e6);
        assertEq(usdc.balanceOf(alice), 600e6);
    }

    function test_Guard_BlocklistHitBelowThresholdTriggersLockdown() public {
        address[] memory blocklist = new address[](1);
        blocklist[0] = attacker;

        vm.recordLogs();
        vm.prank(alice);
        uint256 guardId = registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(usdc),
            safeWallet,
            address(0),
            new FlowRegistry.Bucket[](0),
            10_000e6,
            type(uint256).max,
            blocklist
        );
        _forwardLogs();

        usdc.mint(alice, 1_000e6);
        // Even 1e6 (< 10_000e6 threshold) to blocklisted attacker triggers lockdown!
        vm.recordLogs();
        vm.prank(alice);
        require(usdc.transfer(attacker, 1e6));
        _forwardLogs();

        assertEq(system.callbackCount(), 1);
        assertEq(bytes4(system.getCallback(0).payload), FlowVault.lockdown.selector);

        system.relayPendingCallbacks(proxy, address(reactive));
        assertTrue(registry.getFlow(guardId).paused);
        assertEq(usdc.balanceOf(safeWallet), 999e6);
        assertEq(usdc.balanceOf(alice), 0);
    }

    function test_Guard_WhitelistedRecipientIgnored() public {
        FlowRegistry.Bucket[] memory aliceBuckets = new FlowRegistry.Bucket[](2);
        aliceBuckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 6000, target: 300e6 });
        aliceBuckets[1] = FlowRegistry.Bucket({ recipient: bucketB, bps: 4000, target: 0 });

        vm.recordLogs();
        vm.startPrank(alice);
        registry.createFlow(
            FlowRegistry.FlowType.Goal, address(usdc), safeWallet, overflowWallet, aliceBuckets, 0, 0, new address[](0)
        );
        uint256 guardId = registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(usdc),
            safeWallet,
            address(0),
            new FlowRegistry.Bucket[](0),
            100e6,
            type(uint256).max,
            new address[](0)
        );
        vm.stopPrank();
        _forwardLogs();

        usdc.mint(alice, 2_000e6);

        // Transfers >= guardThreshold (100e6) to bucketA, bucketB, overflowWallet, and safeWallet are ALL ignored!
        vm.recordLogs();
        vm.startPrank(alice);
        require(usdc.transfer(bucketA, 200e6));
        require(usdc.transfer(bucketB, 200e6));
        require(usdc.transfer(overflowWallet, 200e6));
        require(usdc.transfer(safeWallet, 200e6));
        vm.stopPrank();
        _forwardLogs();

        assertEq(system.callbackCount(), 0);
        assertFalse(registry.getFlow(guardId).paused);
    }

    function test_Guard_SafeAddressChangeDelayAndReactiveSync() public {
        vm.recordLogs();
        vm.prank(alice);
        uint256 guardId = registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(usdc),
            safeWallet,
            address(0),
            new FlowRegistry.Bucket[](0),
            100e6,
            type(uint256).max,
            new address[](0)
        );
        _forwardLogs();

        vm.startPrank(alice);
        registry.requestSafeAddressChange(guardId, newSafeWallet);

        // Cannot execute before 5-minute timelock elapses
        vm.warp(block.timestamp + 4 minutes);
        vm.expectRevert();
        registry.executeSafeAddressChange(guardId);

        // Execute after 5 minutes and forward SafeAddressChanged to ChainFlowReactive
        vm.warp(block.timestamp + 1 minutes);
        vm.recordLogs();
        registry.executeSafeAddressChange(guardId);
        vm.stopPrank();
        _forwardLogs();

        assertEq(reactive.getFlow(guardId).safeAddress, newSafeWallet);

        // Transfer to newSafeWallet is ignored; transfer to attacker sweeps to newSafeWallet
        usdc.mint(alice, 1_000e6);
        vm.recordLogs();
        vm.prank(alice);
        require(usdc.transfer(newSafeWallet, 200e6));
        _forwardLogs();
        assertEq(system.callbackCount(), 0);

        vm.recordLogs();
        vm.prank(alice);
        require(usdc.transfer(attacker, 200e6));
        _forwardLogs();
        assertEq(system.callbackCount(), 1);

        system.relayPendingCallbacks(proxy, address(reactive));
        assertEq(usdc.balanceOf(newSafeWallet), 800e6);
        assertEq(usdc.balanceOf(safeWallet), 0);
    }

    function test_FlowDeletedUnsubscribesWhenCountHitsZero() public {
        FlowRegistry.Bucket[] memory splitBuckets = new FlowRegistry.Bucket[](1);
        splitBuckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 10000, target: 0 });

        FlowRegistry.Bucket[] memory goalBuckets = new FlowRegistry.Bucket[](1);
        goalBuckets[0] = FlowRegistry.Bucket({ recipient: goalWallet, bps: 10000, target: 500e6 });

        vm.recordLogs();
        vm.startPrank(alice);
        uint256 splitId = registry.createFlow(
            FlowRegistry.FlowType.Split, address(usdc), address(0), address(0), splitBuckets, 0, 0, new address[](0)
        );
        uint256 goalId = registry.createFlow(
            FlowRegistry.FlowType.Goal, address(usdc), address(0), overflowWallet, goalBuckets, 0, 0, new address[](0)
        );
        uint256 guardId = registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(usdc),
            safeWallet,
            address(0),
            new FlowRegistry.Bucket[](0),
            100e6,
            type(uint256).max,
            new address[](0)
        );
        vm.stopPrank();
        _forwardLogs();
        assertEq(system.activeSubscriptionCount(), 6);

        vm.recordLogs();
        vm.prank(alice);
        registry.deleteFlow(splitId);
        _forwardLogs();
        assertEq(reactive.incomingSubCount(alice, address(usdc)), 1);
        assertEq(system.activeSubscriptionCount(), 6);

        vm.recordLogs();
        vm.startPrank(alice);
        registry.deleteFlow(goalId);
        registry.deleteFlow(guardId);
        vm.stopPrank();
        _forwardLogs();

        assertEq(reactive.incomingSubCount(alice, address(usdc)), 0);
        assertEq(reactive.guardSubCount(alice, address(usdc)), 0);
        assertEq(system.activeSubscriptionCount(), 4);
    }

    function test_CronHeartbeatAndCoverDebt() public {
        uint256 cron1000 = reactive.CRON_1000_TOPIC();
        reactive.enableCron(cron1000);
        assertEq(system.activeSubscriptionCount(), 5);

        vm.deal(address(reactive), 1 ether);
        system.setDebt(address(reactive), 0.1 ether);

        IReactive.LogRecord memory cronLog = IReactive.LogRecord({
            chainId: block.chainid,
            contractAddress: LEGACY_SYSTEM,
            topic0: cron1000,
            topic1: 0,
            topic2: 0,
            topic3: 0,
            data: abi.encode(uint256(1000)),
            blockNumber: block.number,
            opCode: 0,
            blockHash: 0,
            txHash: 12345,
            logIndex: 0
        });

        system.dispatchReact(reactive, cronLog);
        assertEq(address(system).balance, 0.1 ether);
        assertEq(address(reactive).balance, 0.9 ether);

        reactive.disableCron();
        assertEq(system.activeSubscriptionCount(), 4);
    }

    function _forwardLogs() internal {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 currentTx = txCounter++;
        for (uint256 i = 0; i < logs.length; ++i) {
            IReactive.LogRecord memory rec = IReactive.LogRecord({
                chainId: BASE_SEPOLIA,
                contractAddress: logs[i].emitter,
                topic0: logs[i].topics.length > 0 ? uint256(logs[i].topics[0]) : 0,
                topic1: logs[i].topics.length > 1 ? uint256(logs[i].topics[1]) : 0,
                topic2: logs[i].topics.length > 2 ? uint256(logs[i].topics[2]) : 0,
                topic3: logs[i].topics.length > 3 ? uint256(logs[i].topics[3]) : 0,
                data: logs[i].data,
                blockNumber: block.number,
                opCode: 0,
                blockHash: 0,
                txHash: currentTx,
                logIndex: i
            });
            system.dispatchReact(reactive, rec);
        }
    }
}
