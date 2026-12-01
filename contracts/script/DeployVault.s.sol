// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console2 } from "forge-std/Script.sol";
import { FlowRegistry } from "../src/FlowRegistry.sol";
import { FlowVault } from "../src/FlowVault.sol";
import { IPayable } from "@reactive/interfaces/IPayable.sol";

/**
 * @title DeployVault
 * @notice Step 3: Deploys FlowVault on Base Sepolia (84532) and binds it on FlowRegistry.
 */
contract DeployVault is Script {
    address public constant DEFAULT_BASE_SEPOLIA_CALLBACK_PROXY = 0xa6eA49Ed671B8a4dfCDd34E36b7a75Ac79B8A5a6;

    function run() external returns (FlowVault vault) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address reactiveAddr = vm.envAddress("REACTIVE_CONTRACT");
        address registryAddr = vm.envAddress("FLOW_REGISTRY");
        address callbackProxy = vm.envOr("CALLBACK_PROXY", DEFAULT_BASE_SEPOLIA_CALLBACK_PROXY);
        uint256 vaultFundWei = vm.envOr("VAULT_FUND_WEI", uint256(0.01 ether));

        vm.startBroadcast(deployerKey);
        FlowRegistry registry = FlowRegistry(registryAddr);
        vault = new FlowVault(IPayable(payable(callbackProxy)), reactiveAddr, registry);
        registry.setVault(address(vault));
        if (vaultFundWei > 0) {
            (bool ok,) = payable(address(vault)).call{ value: vaultFundWei }("");
            require(ok, "Fund failed");
        }
        vm.stopBroadcast();

        console2.log("VAULT_CONTRACT=", address(vault));
    }
}
