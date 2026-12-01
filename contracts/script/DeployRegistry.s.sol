// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console2 } from "forge-std/Script.sol";
import { FlowRegistry } from "../src/FlowRegistry.sol";
import { ChainFlowToken } from "../src/ChainFlowToken.sol";

/**
 * @title DeployRegistry
 * @notice Step 1: Deploys FlowRegistry (and optional ChainFlowToken faucet) on Base Sepolia (84532).
 */
contract DeployRegistry is Script {
    function run() external returns (FlowRegistry registry, ChainFlowToken token) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");

        vm.startBroadcast(deployerKey);
        registry = new FlowRegistry();
        token = new ChainFlowToken();
        vm.stopBroadcast();

        console2.log("FLOW_REGISTRY=", address(registry));
        console2.log("TOKEN_CONTRACT=", address(token));
    }
}
