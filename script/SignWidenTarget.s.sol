// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";

/// @notice Offline co-signer for 2-of-2 widening: replicates the module's
///         EIP-191, chain-bound digest EXACTLY and prints the 65-byte sig.
///         Signs with AGENT_PK. NO BROADCAST — pure signing.
///         Env: AGENT_PK, WIDEN_SAFE, WIDEN_TARGET, WIDEN_SELECTOR (optional, 0x00000000)
///         Run with --rpc-url of the TARGET chain (chainid is part of the digest).
contract SignWidenTarget is Script {
    function run() external view {
        uint256 agentPk = vm.envUint("AGENT_PK");
        address safeAddr = vm.envAddress("WIDEN_SAFE");
        address target = vm.envAddress("WIDEN_TARGET");
        bytes4 selector = bytes4(vm.envOr("WIDEN_SELECTOR", bytes32(0)));

        bytes32 digest = keccak256(
            abi.encode("CSI_WIDEN_TARGET_V1", block.chainid, safeAddr, target, selector)
        );
        bytes32 ethMsg = keccak256(
            abi.encodePacked("\x19Ethereum Signed Message:\n32", digest)
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(agentPk, ethMsg);
        console.log("chainid :", block.chainid);
        console.log("safe    :", safeAddr);
        console.log("target  :", target);
        console.log("selector:", vm.toString(selector));
        console.log("SIG     :", vm.toString(abi.encodePacked(r, s, v)));
    }
}
