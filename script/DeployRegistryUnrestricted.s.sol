// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {AgentRegistry, IFeeRouter} from "../src/AgentRegistry.sol";

/// Deploy the unrestricted-capable Registry (8-arg createAgent, Active-from-birth).
/// Constructor: (feeRouter, dao) — both known live addresses on Sepolia 11155111.
contract DeployRegistryUnrestricted is Script {
    function run() external {
        address FEE_ROUTER = 0xD4DB4C1F68869865af1483F9F7AE9FB8Ff143333;
        address DAO = 0x525aCf49bb68EF5e76D2B40917da0Dc335D14cd0;

        vm.startBroadcast();
        AgentRegistry registry = new AgentRegistry(IFeeRouter(FEE_ROUTER), DAO);
        vm.stopBroadcast();

        console.log("AgentRegistry deployed:", address(registry));
        console.log("feeRouter:", address(registry.feeRouter()));
        console.log("dao:", registry.dao());
    }
}
