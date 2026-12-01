// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console2 } from "forge-std/Script.sol";
import { ChainFlowReactive } from "../src/ChainFlowReactive.sol";

/**
 * @title BindVault
 * @notice Step 4: Binds the Base Sepolia FlowVault on ChainFlowReactive (Reactive Lasna).
 */
contract BindVault is Script {
    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address reactiveAddr = vm.envAddress("REACTIVE_CONTRACT");
        address vaultAddr = vm.envAddress("VAULT_CONTRACT");

        vm.startBroadcast(deployerKey);
        ChainFlowReactive(payable(reactiveAddr)).setFlowVault(vaultAddr);
        vm.stopBroadcast();

        console2.log("Bound FlowVault", vaultAddr, "on ChainFlowReactive", reactiveAddr);
    }
}
