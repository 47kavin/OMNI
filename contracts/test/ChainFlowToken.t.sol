// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { ChainFlowToken } from "../src/ChainFlowToken.sol";

contract ChainFlowTokenTest is Test {
    ChainFlowToken internal token;
    address internal alice = makeAddr("alice");

    function setUp() public {
        token = new ChainFlowToken();
    }

    function test_FaucetMintsUpToCap() public {
        assertEq(token.decimals(), 6);
        token.faucet(alice, 1_000e6);
        assertEq(token.balanceOf(alice), 1_000e6);

        vm.expectRevert(ChainFlowToken.FaucetAmountTooLarge.selector);
        token.faucet(alice, 0);

        vm.expectRevert(ChainFlowToken.FaucetAmountTooLarge.selector);
        token.faucet(alice, 100_001e6);
    }
}
