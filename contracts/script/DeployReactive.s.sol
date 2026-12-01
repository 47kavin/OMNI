// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console2 } from "forge-std/Script.sol";
import { ChainFlowReactive } from "../src/ChainFlowReactive.sol";

/**
 * @title DeployReactive
 * @notice Step 2: Deploys ChainFlowReactive on Reactive Lasna (5318007), statically subscribed to FlowRegistry.
 */
contract DeployReactive is Script {
    uint256 public constant BASE_SEPOLIA_CHAIN_ID = 84532;

    function run() external returns (ChainFlowReactive reactive) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address flowRegistry = vm.envAddress("FLOW_REGISTRY");
        uint256 fundWei = vm.envOr("REACTIVE_FUND_WEI", uint256(0.1 ether));

        vm.startBroadcast(deployerKey);
        reactive = new ChainFlowReactive{ value: fundWei }(BASE_SEPOLIA_CHAIN_ID, flowRegistry, address(0));
        vm.stopBroadcast();

        console2.log("REACTIVE_CONTRACT=", address(reactive));
    }
}
