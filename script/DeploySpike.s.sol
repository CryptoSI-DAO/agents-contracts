// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {FeeRouter} from "../src/FeeRouter.sol";
import {AgentRegistry} from "../src/AgentRegistry.sol";
import {IERC20, IPriceOracle} from "../src/FeeRouter.sol";

interface IERC20Like {
    // kept for the local mock wiring below
    function transferFrom(address, address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

/// @notice Spike-2 deployment. On a real chain, pass:
///   CRDD token address, a TWAP-backed oracle, treasury, and the DAO executor.
/// On a local anvil, ALSO deploy the mocks via DeploySpikeLocal.s.sol.
contract DeploySpike is Script {
    function run() external {
        vm.startBroadcast();
        FeeRouter feeRouter = new FeeRouter(
            IERC20(vm.envAddress("CRDD_TOKEN")),
            IPriceOracle(vm.envAddress("PRICE_ORACLE")),
            vm.envAddress("TREASURY"),
            100, // $1.00 fee
            1_000_000e18 // hard rate ceiling
        );
        new AgentRegistry(feeRouter, vm.envAddress("DAO_EXECUTOR"));
        vm.stopBroadcast();
    }
}

/// @notice Local anvil variant with mocks — proves the whole deploy path.
contract DeploySpikeLocal is Script {
    function run() external {
        vm.startBroadcast();
        FeeRouter feeRouter = new FeeRouter(
            IERC20(address(new CrddMock())),
            IPriceOracle(address(new OracleMock())),
            vm.envAddress("TREASURY"),
            100,
            1_000_000e18
        );
        new AgentRegistry(feeRouter, vm.envAddress("DAO_EXECUTOR"));
        vm.stopBroadcast();
    }
}

contract CrddMock {
    mapping(address => uint256) public balanceOf;

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return true;
    }

    function transfer(address, uint256) external pure returns (bool) {
        return true;
    }

    function mint(address to, uint256 v) external {
        balanceOf[to] += v;
    }
}

contract OracleMock {
    function crddPerUsd() external pure returns (uint256) {
        return 2000e18;
    }
}
