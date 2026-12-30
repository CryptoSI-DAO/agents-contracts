// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {FeeRouter, IERC20, IPriceOracle} from "../src/FeeRouter.sol";
import {AgentRegistry} from "../src/AgentRegistry.sol";
import {TestCrdd} from "./DeployTestnet.s.sol";

/// @notice Repoints the onboarding fee to the TRUE market rate.
/// Carl's 2026-12-29 call: fee = $1.00. The original OracleStub hardcoded
/// 2000e18 CRDD/USD (≈$0.12 at the real pool), so the $1-denominated
/// FeeRouter was reading a fantasy rate. This deploys:
///   1. CrddUsdOracle — pinned to the live CRDD/WETH pool rate (16,739e18),
///      treasury-updatable so the DAO can track the market without redeploying.
///   2. FeeRouter — same $1 design (feeUsdCents = 100), new oracle.
///   3. AgentRegistry — immutable-coupled to the new FeeRouter.
/// plus mints the guardian a fresh TestCrdd budget sized for the real rate.
/// Existing agent Safes/sessions are untouched; only NEW registrations use these.
contract RepointRateOracle is Script {
    // Sepolia, from broadcast/DeployTestnet.s.sol/11155111/run-latest.json
    address constant TEST_CRDD = 0x19b93b82c6aF5901181a2392F794B4039aaD36EC;

    // Live CRDD/WETH 1% pool slot0 (Arbitrum 0xc8E10A6F61352C8E8B6C8c61ea2b350147Aa4982),
    // measured 2026-12-29: 1 ETH = 26,344,551 CRDD @ ETH $1,574 → 16,739 CRDD per USD.
    uint256 constant CRDD_PER_USD = 16_739e18;

    function run() external {
        uint256 deployerPk = vm.envUint("DEPLOYER_PK");
        address guardian = vm.addr(deployerPk);

        TestCrdd crdd = TestCrdd(TEST_CRDD);

        vm.startBroadcast(deployerPk);
        CrddUsdOracle oracle = new CrddUsdOracle(CRDD_PER_USD);
        FeeRouter feeRouter = new FeeRouter(IERC20(TEST_CRDD), oracle, guardian, 100, 1_000_000e18);
        AgentRegistry registry = new AgentRegistry(feeRouter, guardian);
        crdd.mint(guardian, 1_000_000e18); // ~59 fees at the true rate
        vm.stopBroadcast();

        console.log("=== REPONIED FEE INFRA (rate-aligned) ===");
        console.log("oracle:    ", address(oracle));
        console.log("feeRouter: ", address(feeRouter));
        console.log("registry:  ", address(registry));
        console.log("guardian:  ", guardian);
        console.log("fee now:   ", feeRouter.feeCrddAmount());
    }
}

/// Treasury-updatable CRDD/USD oracle. 18 decimals. Starts pinned to the
/// measured pool rate; only the deployer (treasury) can update.
contract CrddUsdOracle is IPriceOracle {
    address public immutable treasury;
    uint256 public crddPerUsd;

    constructor(uint256 initial_) {
        treasury = msg.sender;
        crddPerUsd = initial_;
    }

    function setCrddPerUsd(uint256 newRate) external {
        require(msg.sender == treasury, "only treasury");
        require(newRate > 0, "zero rate");
        crddPerUsd = newRate;
    }
}
