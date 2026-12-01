// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test, Vm } from "forge-std/Test.sol";
import { FlowRegistry } from "../src/FlowRegistry.sol";
import { FlowVault } from "../src/FlowVault.sol";
import { AbstractCallback } from "@reactive/base/AbstractCallback.sol";
import { AbstractPayer } from "@reactive/base/AbstractPayer.sol";
import { IPayable } from "@reactive/interfaces/IPayable.sol";
import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

contract VaultTestERC20 is ERC20 {
    constructor() ERC20("Test USDC", "tUSDC") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract ReentrantToken is ERC20 {
    FlowVault public vault;
    address public reactiveSender;
    uint256 public flowId;
    bool public armed;

    constructor() ERC20("Reentrant", "REENT") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function arm(FlowVault vault_, address reactiveSender_, uint256 flowId_) external {
        vault = vault_;
        reactiveSender = reactiveSender_;
        flowId = flowId_;
        armed = true;
    }

    function transferFrom(address from, address to, uint256 value) public override returns (bool) {
        bool ok = super.transferFrom(from, to, value);
        if (armed) {
            armed = false;
            vault.lockdown(reactiveSender, flowId, 999, 0);
        }
        return ok;
    }
}

contract MockCallbackProxy is IPayable {
    mapping(address => uint256) public debts;

    receive() external payable {}

    function setDebt(address payer, uint256 amount) external {
        debts[payer] = amount;
    }

    function debt(address contract_) external view override returns (uint256) {
        return debts[contract_];
    }

    function callVault(address target, bytes calldata payload) external returns (bool ok, bytes memory ret) {
        (ok, ret) = target.call(payload);
    }
}

contract FlowVaultTest is Test {
    FlowRegistry internal registry;
    FlowVault internal vault;
    MockCallbackProxy internal proxy;
    VaultTestERC20 internal usdc;
    VaultTestERC20 internal otherToken;

    address internal reactiveContract = makeAddr("reactiveContract");
    address internal alice = makeAddr("alice");
    address internal bucketA = makeAddr("bucketA");
    address internal bucketB = makeAddr("bucketB");
    address internal bucketC = makeAddr("bucketC");
    address internal overflowWallet = makeAddr("overflowWallet");
    address internal safeWallet = makeAddr("safeWallet");
    address internal attacker = makeAddr("attacker");

    function setUp() public {
        proxy = new MockCallbackProxy();
        registry = new FlowRegistry();
        vault = new FlowVault(IPayable(payable(address(proxy))), reactiveContract, registry);
        registry.setVault(address(vault));

        usdc = new VaultTestERC20();
        otherToken = new VaultTestERC20();
        usdc.mint(alice, 10_000e6);
        vm.prank(alice);
        usdc.approve(address(vault), type(uint256).max);
    }

    function test_ExecuteSplit_RoundingAndIncomingAmountOnly() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](3);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 3333, target: 0 });
        buckets[1] = FlowRegistry.Bucket({ recipient: bucketB, bps: 3333, target: 0 });
        buckets[2] = FlowRegistry.Bucket({ recipient: bucketC, bps: 3334, target: 0 });

        vm.prank(alice);
        uint256 flowId = registry.createFlow(
            FlowRegistry.FlowType.Split, address(usdc), address(0), address(0), buckets, 0, 0, new address[](0)
        );

        uint256[] memory expectedAmounts = new uint256[](3);
        expectedAmounts[0] = 33;
        expectedAmounts[1] = 33;
        expectedAmounts[2] = 35;

        vm.expectEmit(true, false, false, true, address(vault));
        emit FlowVault.SplitExecuted(flowId, 101, expectedAmounts, 101);

        bytes memory payload =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 101, 101, 0);
        (bool ok,) = proxy.callVault(address(vault), payload);
        assertTrue(ok);

        assertEq(usdc.balanceOf(bucketA), 33);
        assertEq(usdc.balanceOf(bucketB), 33);
        assertEq(usdc.balanceOf(bucketC), 35);
        assertEq(usdc.balanceOf(alice), 10_000e6 - 101);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    function test_ExecuteSplit_SkipsSelfRetentionBucket() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](3);
        buckets[0] = FlowRegistry.Bucket({ recipient: alice, bps: 7000, target: 0 });
        buckets[1] = FlowRegistry.Bucket({ recipient: bucketA, bps: 2000, target: 0 });
        buckets[2] = FlowRegistry.Bucket({ recipient: bucketB, bps: 1000, target: 0 });

        vm.prank(alice);
        uint256 flowId = registry.createFlow(
            FlowRegistry.FlowType.Split, address(usdc), address(0), address(0), buckets, 0, 0, new address[](0)
        );

        bytes memory payload =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 1_000e6, 102, 0);
        (bool ok,) = proxy.callVault(address(vault), payload);
        assertTrue(ok);

        assertEq(usdc.balanceOf(bucketA), 200e6);
        assertEq(usdc.balanceOf(bucketB), 100e6);
        assertEq(usdc.balanceOf(alice), 9_700e6);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    function test_ExecuteSplit_ReplayedEventReverts() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](1);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 10000, target: 0 });

        vm.prank(alice);
        uint256 flowId = registry.createFlow(
            FlowRegistry.FlowType.Split, address(usdc), address(0), address(0), buckets, 0, 0, new address[](0)
        );

        bytes memory payload =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 100e6, 777, 3);
        (bool ok,) = proxy.callVault(address(vault), payload);
        assertTrue(ok);
        assertTrue(vault.processed(block.chainid, 777, 3, flowId));

        (bool ok2, bytes memory ret2) = proxy.callVault(address(vault), payload);
        assertFalse(ok2);
        assertEq(ret2, abi.encodeWithSelector(FlowVault.AlreadyProcessed.selector, block.chainid, 777, 3));
    }

    function test_ExecuteSplit_PausedFlowEmitsSkippedWithoutReverting() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](1);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 10000, target: 0 });

        vm.startPrank(alice);
        uint256 flowId = registry.createFlow(
            FlowRegistry.FlowType.Split, address(usdc), address(0), address(0), buckets, 0, 0, new address[](0)
        );
        registry.pauseFlow(flowId);
        vm.stopPrank();

        vm.expectEmit(true, false, false, true, address(vault));
        emit FlowVault.SplitSkipped(flowId, "paused");

        bytes memory payload =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 500e6, 801, 0);
        (bool ok,) = proxy.callVault(address(vault), payload);
        assertTrue(ok);
        assertEq(usdc.balanceOf(bucketA), 0);
    }

    function test_ExecuteSplit_LowAllowanceAndLowBalanceEmitSkipped() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](1);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 10000, target: 0 });

        vm.startPrank(alice);
        uint256 flowId = registry.createFlow(
            FlowRegistry.FlowType.Split, address(usdc), address(0), address(0), buckets, 0, 0, new address[](0)
        );
        usdc.approve(address(vault), 50e6);
        vm.stopPrank();

        vm.expectEmit(true, false, false, true, address(vault));
        emit FlowVault.SplitSkipped(flowId, "insufficient_allowance");

        bytes memory lowAllowPayload =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 200e6, 901, 0);
        (bool ok1,) = proxy.callVault(address(vault), lowAllowPayload);
        assertTrue(ok1);
        assertEq(usdc.balanceOf(bucketA), 0);

        vm.prank(alice);
        usdc.approve(address(vault), type(uint256).max);

        vm.expectEmit(true, false, false, true, address(vault));
        emit FlowVault.SplitSkipped(flowId, "insufficient_balance");

        bytes memory lowBalPayload =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 20_000e6, 902, 0);
        (bool ok2,) = proxy.callVault(address(vault), lowBalPayload);
        assertTrue(ok2);
        assertEq(usdc.balanceOf(bucketA), 0);
    }

    function test_ExecuteSplit_BadCallbackSenderAndBadProxy() public {
        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(AbstractPayer.NotAuthorized.selector, attacker, address(proxy)));
        vault.executeSplit(reactiveContract, 1, 100e6, 1, 0);

        bytes memory badSender =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, attacker, 1, 100e6, 1, 0);
        (bool ok, bytes memory ret) = proxy.callVault(address(vault), badSender);
        assertFalse(ok);
        assertEq(
            ret,
            abi.encodeWithSelector(AbstractCallback.CallbackNotAuthorized.selector, attacker, reactiveContract)
        );
    }

    function test_Goal_ExactHit() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](2);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 5000, target: 500e6 });
        buckets[1] = FlowRegistry.Bucket({ recipient: alice, bps: 5000, target: 0 });

        vm.prank(alice);
        uint256 flowId = registry.createFlow(
            FlowRegistry.FlowType.Goal, address(usdc), address(0), overflowWallet, buckets, 0, 0, new address[](0)
        );

        vm.expectEmit(true, true, false, true, address(vault));
        emit FlowVault.GoalProgress(flowId, 0, 500e6, 500e6);
        vm.expectEmit(true, true, false, true, address(vault));
        emit FlowVault.GoalReached(flowId, 0);

        bytes memory p1 =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 1_000e6, 201, 0);
        (bool ok,) = proxy.callVault(address(vault), p1);
        assertTrue(ok);

        assertEq(vault.saved(flowId, 0), 500e6);
        assertEq(usdc.balanceOf(bucketA), 500e6);
        assertEq(usdc.balanceOf(overflowWallet), 0);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    function test_Goal_OvershootRedirectsToOverflowRecipient() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](2);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 5000, target: 300e6 });
        buckets[1] = FlowRegistry.Bucket({ recipient: bucketB, bps: 5000, target: 0 });

        vm.prank(alice);
        uint256 flowId = registry.createFlow(
            FlowRegistry.FlowType.Goal, address(usdc), address(0), overflowWallet, buckets, 0, 0, new address[](0)
        );

        bytes memory p1 =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 400e6, 211, 0);
        (bool ok1,) = proxy.callVault(address(vault), p1);
        assertTrue(ok1);
        assertEq(vault.saved(flowId, 0), 200e6);
        assertEq(usdc.balanceOf(overflowWallet), 0);

        vm.expectEmit(true, true, false, true, address(vault));
        emit FlowVault.GoalProgress(flowId, 0, 300e6, 300e6);
        vm.expectEmit(true, true, false, true, address(vault));
        emit FlowVault.GoalReached(flowId, 0);

        bytes memory p2 =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 400e6, 212, 0);
        (bool ok2,) = proxy.callVault(address(vault), p2);
        assertTrue(ok2);

        assertEq(vault.saved(flowId, 0), 300e6);
        assertEq(usdc.balanceOf(bucketA), 300e6);
        assertEq(usdc.balanceOf(bucketB), 400e6);
        assertEq(usdc.balanceOf(overflowWallet), 100e6);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    function test_Goal_MultipleGoalsInOneFlow() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](3);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 4000, target: 100e6 });
        buckets[1] = FlowRegistry.Bucket({ recipient: bucketB, bps: 4000, target: 300e6 });
        buckets[2] = FlowRegistry.Bucket({ recipient: bucketC, bps: 2000, target: 0 });

        vm.prank(alice);
        uint256 flowId = registry.createFlow(
            FlowRegistry.FlowType.Goal, address(usdc), address(0), overflowWallet, buckets, 0, 0, new address[](0)
        );

        bytes memory p1 =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 500e6, 221, 0);
        (bool ok1,) = proxy.callVault(address(vault), p1);
        assertTrue(ok1);

        assertEq(vault.saved(flowId, 0), 100e6);
        assertEq(vault.saved(flowId, 1), 200e6);
        assertEq(usdc.balanceOf(bucketA), 100e6);
        assertEq(usdc.balanceOf(bucketB), 200e6);
        assertEq(usdc.balanceOf(bucketC), 100e6);
        assertEq(usdc.balanceOf(overflowWallet), 100e6);

        bytes memory p2 =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 500e6, 222, 0);
        (bool ok2,) = proxy.callVault(address(vault), p2);
        assertTrue(ok2);

        assertEq(vault.saved(flowId, 0), 100e6);
        assertEq(vault.saved(flowId, 1), 300e6);
        assertEq(usdc.balanceOf(bucketA), 100e6);
        assertEq(usdc.balanceOf(bucketB), 300e6);
        assertEq(usdc.balanceOf(bucketC), 200e6);
        assertEq(usdc.balanceOf(overflowWallet), 400e6);
    }

    function test_Goal_ReachedThenLaterSplitsOverflow() public {
        FlowRegistry.Bucket[] memory buckets = new FlowRegistry.Bucket[](2);
        buckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 6000, target: 300e6 });
        buckets[1] = FlowRegistry.Bucket({ recipient: bucketB, bps: 4000, target: 0 });

        vm.prank(alice);
        uint256 flowId = registry.createFlow(
            FlowRegistry.FlowType.Goal, address(usdc), address(0), overflowWallet, buckets, 0, 0, new address[](0)
        );

        bytes memory p1 =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 500e6, 231, 0);
        (bool ok1,) = proxy.callVault(address(vault), p1);
        assertTrue(ok1);
        assertEq(vault.saved(flowId, 0), 300e6);

        vm.recordLogs();
        bytes memory p2 =
            abi.encodeWithSelector(FlowVault.executeSplit.selector, reactiveContract, flowId, 1_000e6, 232, 0);
        (bool ok2,) = proxy.callVault(address(vault), p2);
        assertTrue(ok2);

        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != FlowVault.GoalProgress.selector);
            assertTrue(logs[i].topics[0] != FlowVault.GoalReached.selector);
        }

        assertEq(usdc.balanceOf(bucketA), 300e6);
        assertEq(usdc.balanceOf(bucketB), 600e6);
        assertEq(usdc.balanceOf(overflowWallet), 600e6);
    }

    function test_Lockdown_PausesAllOwnerFlowsAndSweepsMinCap() public {
        FlowRegistry.Bucket[] memory splitBuckets = new FlowRegistry.Bucket[](1);
        splitBuckets[0] = FlowRegistry.Bucket({ recipient: bucketA, bps: 10000, target: 0 });

        vm.startPrank(alice);
        uint256 splitId1 = registry.createFlow(
            FlowRegistry.FlowType.Split, address(usdc), address(0), address(0), splitBuckets, 0, 0, new address[](0)
        );
        uint256 splitId2 = registry.createFlow(
            FlowRegistry.FlowType.Split, address(otherToken), address(0), address(0), splitBuckets, 0, 0, new address[](0)
        );
        uint256 guardId = registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(usdc),
            safeWallet,
            address(0),
            new FlowRegistry.Bucket[](0),
            500e6,
            4_000e6, // protectedCap < balance(10_000e6) and allowance(max)
            new address[](0)
        );
        vm.stopPrank();

        vm.expectEmit(true, false, false, true, address(vault));
        emit FlowVault.LockdownTriggered(guardId, 301, 4_000e6, block.timestamp);

        bytes memory payload =
            abi.encodeWithSelector(FlowVault.lockdown.selector, reactiveContract, guardId, 301, 0);
        (bool ok,) = proxy.callVault(address(vault), payload);
        assertTrue(ok);

        // Every flow owned by Alice across all tokens is paused
        assertTrue(registry.getFlow(splitId1).paused);
        assertTrue(registry.getFlow(splitId2).paused);
        assertTrue(registry.getFlow(guardId).paused);

        assertEq(usdc.balanceOf(safeWallet), 4_000e6);
        assertEq(usdc.balanceOf(alice), 6_000e6);
        assertEq(usdc.balanceOf(address(vault)), 0);
    }

    function test_ReentrancyGuardBlocksReentrantLockdownCallback() public {
        ReentrantToken evil = new ReentrantToken();
        evil.mint(alice, 1_000e6);

        vm.startPrank(alice);
        evil.approve(address(vault), type(uint256).max);
        uint256 guardId = registry.createFlow(
            FlowRegistry.FlowType.Guard,
            address(evil),
            safeWallet,
            address(0),
            new FlowRegistry.Bucket[](0),
            100e6,
            1_000e6,
            new address[](0)
        );
        vm.stopPrank();

        evil.arm(vault, reactiveContract, guardId);

        bytes memory payload =
            abi.encodeWithSelector(FlowVault.lockdown.selector, reactiveContract, guardId, 555, 0);
        (bool ok,) = proxy.callVault(address(vault), payload);
        assertFalse(ok);
    }

    function test_CoverDebt() public {
        vm.deal(address(vault), 1 ether);
        proxy.setDebt(address(vault), 0.25 ether);
        vault.coverDebt();
        assertEq(address(proxy).balance, 0.25 ether);
    }
}
