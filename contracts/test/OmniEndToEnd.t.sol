// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { FlowRegistry } from "../src/FlowRegistry.sol";
import { FlowVault } from "../src/FlowVault.sol";
import { ChainFlowReactive } from "../src/ChainFlowReactive.sol";
import { ChainFlowToken } from "../src/ChainFlowToken.sol";
import { OmniSim } from "./utils/OmniSim.sol";
import { IPayable } from "@reactive/interfaces/IPayable.sol";

contract OmniEndToEndTest is Test {
    uint256 internal constant BASE_SEPOLIA = 84532;

    OmniSim internal sim;
    FlowRegistry internal registry;
    ChainFlowReactive internal reactive;
    FlowVault internal vault;
    ChainFlowToken internal token;

    address internal alice = makeAddr("alice");
    address internal employer = makeAddr("employer");
    address internal bucketA = makeAddr("bucketA");
    address internal bucketB = makeAddr("bucketB");
    address internal goalWallet = makeAddr("goalWallet");
    address internal overflowWallet = makeAddr("overflowWallet");
    address internal safeWallet = makeAddr("safeWallet");
    address internal attacker = makeAddr("attacker");

    function setUp() public {
        sim = new OmniSim(BASE_SEPOLIA);
        registry = new FlowRegistry();
        reactive = new ChainFlowReactive(BASE_SEPOLIA, address(registry), address(0));
        vault = new FlowVault(IPayable(payable(address(sim.CALLBACK_PROXY()))), address(reactive), registry);

        registry.setVault(address(vault));
        reactive.setFlowVault(address(vault));

        token = new ChainFlowToken();
        vm.prank(alice);
        token.approve(address(vault), type(uint256).max);

        // Drain constructor Subscribe logs so static registry subscriptions are active.
        sim.relayUntilQuiet();
    }

    function test_E2E_CreateFlow_IncomeArrives_SplitExecutes() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](3);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 5000, target: 0 });
        buckets[1] = FlowRegistry.Bucket({ recipient: bucketB, bps: 3000, target: 0 });
        buckets[2] = FlowRegistry.Bucket({ recipient: alice, bps: 2000, target: 0 });

        vm.prank(alice);
        registry.createFlow(
            FlowRegistry.FlowType.Split, address(token), address(0), address(0), buckets, 0, 0, new address[](0)
        );
        sim.relayUntilQuiet();

        // Static (4) + incoming Transfer (1) = 5 active subscriptions
        assertEq(sim.activeSubscriptionCount(), 5);

        token.faucet(employer, 1_000e6);
        vm.prank(employer);
        require(token.transfer(alice, 1_000e6));
        sim.relayUntilQuiet();

        assertEq(sim.totalCallbacksDelivered(), 1);
        assertEq(token.balanceOf(bucketA), 500e6);
        assertEq(token.balanceOf(bucketB), 300e6);
        assertEq(token.balanceOf(alice), 200e6);
        assertEq(token.balanceOf(address(vault)), 0);
    }

    function test_E2E_GoalFills_ThenOverflow() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](2);
        buckets[0] = FlowRegistry.Bucket({ recipient: goalWallet, bps: 5000, target: 300e6 });
        buckets[1] = FlowRegistry.Bucket({ recipient: bucketB, bps: 5000, target: 0 });

        vm.prank(alice);
        uint256 goalId = registry.createFlow(
            FlowRegistry.FlowType.Goal, address(token), address(0), overflowWallet, buckets, 0, 0, new address[](0)
        );
        sim.relayUntilQuiet();

        token.faucet(employer, 1_200e6);

        // Deposit 1: 400e6 -> 200e6 goal (saved 200/300), 200e6 bucketB
        vm.prank(employer);
        require(token.transfer(alice, 400e6));
        sim.relayUntilQuiet();
        assertEq(vault.saved(goalId, 0), 200e6);
        assertEq(token.balanceOf(goalWallet), 200e6);
        assertEq(token.balanceOf(overflowWallet), 0);

        // Deposit 2: 400e6 -> 100e6 fills goal (300/300) + 100e6 overflow, 200e6 bucketB
        vm.prank(employer);
        require(token.transfer(alice, 400e6));
        sim.relayUntilQuiet();
        assertEq(vault.saved(goalId, 0), 300e6);
        assertEq(token.balanceOf(goalWallet), 300e6);
        assertEq(token.balanceOf(overflowWallet), 100e6);

        // Deposit 3: 400e6 -> goal already reached, full 200e6 goes to overflowWallet
        vm.prank(employer);
        require(token.transfer(alice, 400e6));
        sim.relayUntilQuiet();
        assertEq(token.balanceOf(goalWallet), 300e6);
        assertEq(token.balanceOf(bucketB), 600e6);
        assertEq(token.balanceOf(overflowWallet), 300e6);
    }

    function test_E2E_DrainAttemptTriggersLockdown() public {
        FlowRegistry.Bucket[] memory splitBuckets = new FlowRegistry.Bucket[](2);
        splitBuckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 3000, target: 0 });
        splitBuckets[1] = FlowRegistry.Bucket({ recipient: alice, bps: 7000, target: 0 });

        FlowRegistry.Bucket[] memory goalBuckets = new FlowRegistry.Bucket[](2);
        goalBuckets[0] = FlowRegistry.Bucket({ recipient: goalWallet, bps: 2000, target: 300e6 });
        goalBuckets[1] = FlowRegistry.Bucket({ recipient: alice, bps: 8000, target: 0 });

        vm.startPrank(alice);
        uint256 splitId = registry.createFlow(
            FlowRegistry.FlowType.Split, address(token), address(0), address(0), splitBuckets, 0, 0, new address[](0)
        );
        uint256 goalId = registry.createFlow(
            FlowRegistry.FlowType.Goal, address(token), address(0), overflowWallet, goalBuckets, 0, 0, new address[](0)
        );
        uint256 guardId = registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(token),
            safeWallet,
            address(0),
            new FlowRegistry.Bucket[](0),
            400e6,
            500e6,
            new address[](0)
        );
        vm.stopPrank();
        sim.relayUntilQuiet();

        // Income arrives: 1,000e6 -> Split pulls 300e6 to bucketA, Goal pulls 200e6 to goalWallet, Alice keeps 500e6
        token.faucet(employer, 3_000e6);
        vm.prank(employer);
        require(token.transfer(alice, 1_000e6));
        sim.relayUntilQuiet();

        // Second income: 1,000e6 -> Split pulls 300e6, Goal fills remaining 100e6 + 100e6 overflow, Alice holds 1,000e6
        vm.prank(employer);
        require(token.transfer(alice, 1_000e6));
        sim.relayUntilQuiet();
        assertEq(token.balanceOf(alice), 1_000e6);

        // Drain attempt: 450e6 (>= 400e6 threshold) leaves Alice -> Guard triggers lockdown!
        // Remaining balance is 550e6, capped at protectedCap 500e6 -> 500e6 swept to safeWallet, 50e6 left on Alice.
        vm.prank(alice);
        require(token.transfer(attacker, 450e6));
        sim.relayUntilQuiet();

        assertTrue(registry.getFlow(splitId).paused);
        assertTrue(registry.getFlow(goalId).paused);
        assertTrue(registry.getFlow(guardId).paused);
        assertEq(token.balanceOf(safeWallet), 500e6);
        assertEq(token.balanceOf(alice), 50e6);

        // New income arrives while paused -> no split callbacks run
        uint256 callbacksAtLockdown = sim.totalCallbacksDelivered();
        vm.prank(employer);
        require(token.transfer(alice, 500e6));
        sim.relayUntilQuiet();
        assertEq(sim.totalCallbacksDelivered(), callbacksAtLockdown);

        // Owner resumes Split -> subsequent income splits cleanly
        vm.prank(alice);
        registry.resumeFlow(splitId);
        sim.relayUntilQuiet();

        vm.prank(employer);
        require(token.transfer(alice, 500e6));
        sim.relayUntilQuiet();
        assertEq(sim.totalCallbacksDelivered(), callbacksAtLockdown + 1);
        assertEq(token.balanceOf(bucketA), 750e6); // 300 + 300 + 150
    }

    function test_E2E_LoopPreventionWithDownstreamBucketOwner() public {
        FlowRegistry.Bucket[] memory aliceBuckets = new FlowRegistry.Bucket[](2);
        aliceBuckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 6000, target: 0 });
        aliceBuckets[1] = FlowRegistry.Bucket({ recipient: bucketB, bps: 4000, target: 0 });

        FlowRegistry.Bucket[] memory bucketABuckets = new FlowRegistry.Bucket[](1);
        bucketABuckets[0] = FlowRegistry.Bucket({ recipient: goalWallet, bps: 10000, target: 0 });

        vm.startPrank(alice);
        registry.createFlow(
            FlowRegistry.FlowType.Split, address(token), safeWallet, address(0), aliceBuckets, 0, 0, new address[](0)
        );
        registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(token),
            safeWallet,
            address(0),
            new FlowRegistry.Bucket[](0),
            100e6,
            type(uint256).max,
            new address[](0)
        );
        vm.stopPrank();

        vm.prank(bucketA);
        registry.createFlow(
            FlowRegistry.FlowType.Split, address(token), address(0), address(0), bucketABuckets, 0, 0, new address[](0)
        );
        vm.prank(bucketA);
        token.approve(address(vault), type(uint256).max);
        sim.relayUntilQuiet();

        token.faucet(employer, 1_000e6);
        vm.prank(employer);
        require(token.transfer(alice, 1_000e6));
        sim.relayUntilQuiet();

        // Only 1 callback (Alice's Split); vault payouts to bucketA/bucketB do not trigger Guard or bucketA's Split
        assertEq(sim.totalCallbacksDelivered(), 1);
        assertEq(token.balanceOf(bucketA), 600e6);
        assertEq(token.balanceOf(bucketB), 400e6);
        assertEq(token.balanceOf(goalWallet), 0);
        assertEq(token.balanceOf(safeWallet), 0);
    }

    function test_E2E_DeleteFlowUnsubscribesQuietly() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](1);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 10000, target: 0 });

        vm.prank(alice);
        uint256 flowId = registry.createFlow(
            FlowRegistry.FlowType.Split, address(token), address(0), address(0), buckets, 0, 0, new address[](0)
        );
        sim.relayUntilQuiet();
        assertEq(sim.activeSubscriptionCount(), 5);

        vm.prank(alice);
        registry.deleteFlow(flowId);
        sim.relayUntilQuiet();
        assertEq(sim.activeSubscriptionCount(), 4);

        token.faucet(employer, 500e6);
        vm.prank(employer);
        require(token.transfer(alice, 500e6));
        sim.relayUntilQuiet();
        assertEq(sim.totalCallbacksDelivered(), 0);
        assertEq(token.balanceOf(alice), 500e6);
    }
}
