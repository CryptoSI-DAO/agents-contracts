// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {AgentSessionModule} from "../src/AgentSessionModule.sol";

/// @notice 2-of-2 target widening via typed calls (no CLI encoding games):
///         agent key signs the module's chain-bound digest (same format as
///         the test suite), guardian broadcasts. Env: MODULE, WIDEN_TARGET,
///         AGENT_PK, GUARDIAN_PK.
contract SignAndWiden is Script {
    function run() external {
        uint256 agentPk = vm.envUint("AGENT_PK");
        uint256 guardianPk = vm.envUint("GUARDIAN_PK");
        address target = vm.envAddress("WIDEN_TARGET");
        AgentSessionModule module = AgentSessionModule(vm.envAddress("MODULE"));
        ISafeLike safe = ISafeLike(address(module.safe()));

        // sign EXACTLY as the test suite does
        bytes32 digest = keccak256(
            abi.encode("CSI_WIDEN_TARGET_V1", block.chainid, address(safe), target, bytes4(0))
        );
        bytes32 message = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(agentPk, message);
        bytes memory sig = abi.encodePacked(r, s, v);

        vm.startBroadcast(guardianPk);
        module.widenAllowTarget(target, bytes4(0), sig);
        vm.stopBroadcast();

        console.log("=== widened ===");
        console.log("targetAllowed[target]:", module.targetAllowed(target));
        console.log("guardian             :", module.guardian());
    }
}

interface ISafeLike {
    function getOwners() external view returns (address[] memory);
}
