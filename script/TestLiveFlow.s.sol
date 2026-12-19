// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {AgentSessionModule} from "../src/AgentSessionModule.sol";

/// @notice LIVE money-path test on the deployed module:
///   1. agent spends 0.001 ETH through the module -> Safe pays treasury
///   2. over-cap spend (0.6 ETH > 0.5 cap) reverts (simulated, caught)
///   3. guardian pause -> agent spend reverts -> guardian resume -> spend works
///   Env: MODULE, WIDEN_TARGET, AGENT_PK, GUARDIAN_PK
contract TestLiveFlow is Script {
    function run() external {
        uint256 agentPk = vm.envUint("AGENT_PK");
        uint256 guardianPk = vm.envUint("GUARDIAN_PK");
        address payable target = payable(vm.envAddress("WIDEN_TARGET"));
        AgentSessionModule module = AgentSessionModule(vm.envAddress("MODULE"));
        ISafeLike safe = ISafeLike(address(module.safe()));

        // ---- 1. agent spends 0.001 ETH through the module (real money movement)
        vm.startBroadcast(agentPk);
        module.execute(target, 0.001 ether, "");
        vm.stopBroadcast();
        console.log("[1] agent spend 0.001 ETH: OK | safe bal:", address(safe).balance);

        // ---- 2. over-cap spend reverts (simulated eth_call, no broadcast)
        try module.execute(target, 0.6 ether, "") {
            console.log("[2] FAIL: over-cap spend went through!");
        } catch {
            console.log("[2] over-cap (0.6 > 0.5 cap) correctly reverted | dailySpent:", _spent(module));
        }

        // ---- 3. guardian pause -> blocked -> resume -> works
        vm.startBroadcast(guardianPk);
        module.pause();
        vm.stopBroadcast();
        console.log("[3a] guardian paused | pausedBy:", uint256(module.pausedBy()));
        try module.execute(target, 0.001 ether, "") {
            console.log("[3b] FAIL: spend succeeded while paused!");
        } catch {
            console.log("[3b] spend while paused correctly reverted");
        }
        vm.startBroadcast(guardianPk);
        module.resume();
        vm.stopBroadcast();
        console.log("[3c] guardian resumed | pausedBy:", uint256(module.pausedBy()));
        vm.startBroadcast(agentPk);
        module.execute(target, 0.001 ether, "");
        vm.stopBroadcast();
        console.log("[3d] post-resume spend 0.001 ETH: OK | safe bal:", address(safe).balance);

        // ---- final state
        (address sk, uint64 exp, uint256 ptx, uint256 day, uint256 spent, bool active) = module.getSession();
        console.log("=== FINAL STATE ===");
        console.log("session key :", sk);
        console.log("session exp :", exp);
        console.log("session act :", active);
        console.log("perTxCap     :", ptx);
        console.log("dailyCap     :", day);
        console.log("dailySpent  :", spent);
        console.log("safe balance:", address(safe).balance);
        console.log("target bal  :", target.balance);
        console.log("revoked     :", module.revoked());
    }

    function _spent(AgentSessionModule m) internal view returns (uint256) {
        (,,,, uint256 spent,) = m.getSession();
        return spent;
    }
}

interface ISafeLike {
    function getOwners() external view returns (address[] memory);
}
