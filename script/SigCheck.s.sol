// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";

/// @notice Offline verification: rebuild the widenAllowTarget digest EXACTLY
///         as AgentSessionModule does, recover the signer from the captured
///         signature via the ecrecover precompile, print both sides.
///         Env: WIDEN_SAFE, WIDEN_TARGET, WIDEN_SIG (0x…, 65 bytes)
contract SigCheck is Script {
    function run() external view {
        address safeAddr = vm.envAddress("WIDEN_SAFE");
        address target = vm.envAddress("WIDEN_TARGET");
        bytes memory sig = vm.envBytes("WIDEN_SIG");

        console.log("sig length:", sig.length);
        bytes32 digest = keccak256(
            abi.encode("CSI_WIDEN_TARGET_V1", block.chainid, safeAddr, target, bytes4(0))
        );
        bytes32 message = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));

        require(sig.length == 65, "bad sig length");
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := mload(add(sig, 32))
            s := mload(add(sig, 64))
            v := byte(0, mload(add(sig, 96)))
        }
        if (v < 27) v += 27;
        address recovered = ecrecover(message, v, r, s);

        console.log("chainid  :", block.chainid);
        console.log("digest   :", vm.toString(digest));
        console.log("recovered:", recovered);
        console.log("expected : 0x4710820a393F48B76179513C7d1e83aa1cC7630C");
    }
}
