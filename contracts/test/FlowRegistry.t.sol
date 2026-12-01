// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { FlowRegistry } from "../src/FlowRegistry.sol";
import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract DummyToken is ERC20 {
    constructor() ERC20("Dummy", "DUM") {}
}

contract FlowRegistryTest is Test {
    FlowRegistry internal registry;
    DummyToken internal token;
    DummyToken internal token2;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal bucketA = makeAddr("bucketA");
    address internal bucketB = makeAddr("bucketB");
    address internal safeWallet = makeAddr("safeWallet");
    address internal newSafeWallet = makeAddr("newSafeWallet");
    address internal vault = makeAddr("vault");

    function setUp() public {
        registry = new FlowRegistry();
        token = new DummyToken();
        token2 = new DummyToken();
        registry.setVault(vault);
    }

    function test_CreateSplitGoalGuardAndLifecycle() public {
        FlowRegistry.Bucket[] memory splitBuckets = new FlowRegistry.Bucket[](2);
        splitBuckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 7000, target: 0 });
        splitBuckets[1] = FlowRegistry.Bucket({ recipient: bucketB, bps: 3000, target: 0 });
        address[] memory emptyBlocklist = new address[](0);

        vm.startPrank(alice);
        uint256 splitId = registry.createFlow(
            FlowRegistry.FlowType.Split, address(token), address(0), address(0), splitBuckets, 0, 0, emptyBlocklist
        );

        FlowRegistry.Bucket[] memory goalBuckets = new FlowRegistry.Bucket[](1);
        goalBuckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 10000, target: 500e6 });
        uint256 goalId = registry.createFlow(
            FlowRegistry.FlowType.Goal, address(token), address(0), bucketB, goalBuckets, 0, 0, emptyBlocklist
        );

        FlowRegistry.Bucket[] memory emptyBuckets = new FlowRegistry.Bucket[](0);
        uint256 guardId = registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(token),
            safeWallet,
            address(0),
            emptyBuckets,
            100e6,
            1_000e6,
            emptyBlocklist
        );

        assertEq(splitId, 1);
        assertEq(goalId, 2);
        assertEq(guardId, 3);
        assertFalse(registry.getFlow(splitId).paused);

        registry.pauseFlow(splitId);
        assertTrue(registry.getFlow(splitId).paused);

        registry.resumeFlow(splitId);
        assertFalse(registry.getFlow(splitId).paused);

        registry.deleteFlow(splitId);
        assertTrue(registry.getFlow(splitId).deleted);
        vm.stopPrank();
    }

    function test_ValidationReverts() public {
        address[] memory emptyBlocklist = new address[](0);

        FlowRegistry.Bucket[] memory badSum = new FlowRegistry.Bucket[](1);
        badSum[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 9000, target: 0 });
        vm.prank(alice);
        vm.expectRevert(FlowRegistry.InvalidBpsSum.selector);
        registry.createFlow(
            FlowRegistry.FlowType.Split, address(token), address(0), address(0), badSum, 0, 0, emptyBlocklist
        );

        FlowRegistry.Bucket[] memory tooMany = new FlowRegistry.Bucket[](6);
        for (uint256 i = 0; i < 6; ++i) {
            tooMany[i] = FlowRegistry.Bucket({ recipient: bucketA, bps: 1000, target: 0 });
        }
        vm.prank(alice);
        vm.expectRevert(FlowRegistry.InvalidBucketsLength.selector);
        registry.createFlow(
            FlowRegistry.FlowType.Split, address(token), address(0), address(0), tooMany, 0, 0, emptyBlocklist
        );

        FlowRegistry.Bucket[] memory noTarget = new FlowRegistry.Bucket[](1);
        noTarget[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 10000, target: 0 });
        vm.prank(alice);
        vm.expectRevert(FlowRegistry.InvalidGoalTarget.selector);
        registry.createFlow(
            FlowRegistry.FlowType.Goal, address(token), address(0), bucketB, noTarget, 0, 0, emptyBlocklist
        );

        FlowRegistry.Bucket[] memory emptyBuckets = new FlowRegistry.Bucket[](0);
        vm.prank(alice);
        vm.expectRevert(FlowRegistry.InvalidGuardConfig.selector);
        registry.createFlow(
            FlowRegistry.FlowType.Guard, address(token), safeWallet, address(0), emptyBuckets, 100, 0, emptyBlocklist
        );
    }

    function test_OnlyOwnerCanResumeAndVaultPausesAllFlows() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](1);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 10000, target: 0 });
        address[] memory emptyBlocklist = new address[](0);

        vm.startPrank(alice);
        uint256 flow1 = registry.createFlow(
            FlowRegistry.FlowType.Split, address(token), address(0), address(0), buckets, 0, 0, emptyBlocklist
        );
        uint256 flow2 = registry.createFlow(
            FlowRegistry.FlowType.Split, address(token2), address(0), address(0), buckets, 0, 0, emptyBlocklist
        );
        vm.stopPrank();

        vm.prank(bob);
        vm.expectRevert(FlowRegistry.OnlyVault.selector);
        registry.pauseAllFlows(alice);

        vm.prank(vault);
        registry.pauseAllFlows(alice);
        assertTrue(registry.getFlow(flow1).paused);
        assertTrue(registry.getFlow(flow2).paused);

        // Vault and non-owners cannot resume
        vm.prank(vault);
        vm.expectRevert(FlowRegistry.NotFlowOwner.selector);
        registry.resumeFlow(flow1);

        vm.prank(bob);
        vm.expectRevert(FlowRegistry.NotFlowOwner.selector);
        registry.resumeFlow(flow1);

        // Only owner can resume
        vm.prank(alice);
        registry.resumeFlow(flow1);
        assertFalse(registry.getFlow(flow1).paused);
    }

    function test_SafeAddressChangeDelay5Minutes() public {
        vm.prank(alice);
        uint256 guardId = registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(token),
            safeWallet,
            address(0),
            new FlowRegistry.Bucket[](0),
            100e6,
            1_000e6,
            new address[](0)
        );

        vm.startPrank(alice);
        registry.requestSafeAddressChange(guardId, newSafeWallet);

        uint256 expectedReady = block.timestamp + 5 minutes;
        vm.warp(block.timestamp + 4 minutes + 59 seconds);
        vm.expectRevert(abi.encodeWithSelector(FlowRegistry.SafeAddressTimelockActive.selector, expectedReady));
        registry.executeSafeAddressChange(guardId);
        assertEq(registry.getFlow(guardId).safeAddress, safeWallet);

        vm.warp(expectedReady);
        vm.expectEmit(true, true, true, true, address(registry));
        emit FlowRegistry.SafeAddressChanged(guardId, alice, newSafeWallet);
        registry.executeSafeAddressChange(guardId);
        assertEq(registry.getFlow(guardId).safeAddress, newSafeWallet);
        vm.stopPrank();
    }
}
