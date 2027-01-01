// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/**
 * @title AppFlowE2E
 * @notice Replicates the EXACT tx sequence the agents-app pay page emits in
 *         onchain mode, against the LIVE Sepolia deployment:
 *           1. SafeProxyFactory.createProxyWithNonce(singleton, setup[derivedAgentAddr], salt)
 *              - sole owner = address DERIVED from the agent public key
 *                (publicKeyToAddress) — the app no longer sends the raw pubkey
 *           2. crdd.approve(feeRouter, feeCrddAmount)
 *           3. FeeRouter.payInCRDD(safe, amount)
 *           4. AgentRegistry.createAgent(safe, name, mandate, agentKey=derived, ...)
 *         Proves the guardian-side half of the onboarding wizard end-to-end.
 * Keys come from env (GUARDIAN_PK via GPG runner, AGENT_PK ephemeral test key).
 */
import {Script, console2} from "forge-std/Script.sol";
import {Safe} from "safe-smart-account/contracts/Safe.sol";
import {SafeProxyFactory} from "safe-smart-account/contracts/proxies/SafeProxyFactory.sol";
import {ISafe} from "../src/ISafe.sol";
import {AgentRegistry} from "../src/AgentRegistry.sol";
import {AgentSessionModule} from "../src/AgentSessionModule.sol";

interface IFeeRouterFull {
    function crdd() external view returns (address);
    function feeCrddAmount() external view returns (uint256);
    function payInCRDD(address safe, uint256 amount) external;
    function isPaid(address safe) external view returns (bool);
}

interface IERC20Mint {
    function approve(address s, uint256 v) external returns (bool);
}

contract AppFlowE2E is Script {
    address constant SINGLETON = 0xD25590D61dc52CD99Ca9B46e6FbCe722F5Efd1E8;
    address constant FACTORY = 0x4e1DCf7AD4e460CfD30791CCC4F9c8a4f820ec67;
    address constant FEE_ROUTER = 0xd51754A7237696c5AEb5DD8C2B34a5e5a293F175;
    address constant REGISTRY = 0x9C74a4b64D8Efe76db78A35a62217102176C71dA;

    function run() external {
        uint256 guardianPk = vm.envUint("GUARDIAN_PK");
        uint256 agentPk = vm.envUint("AGENT_PK");
        address agentAddr = vm.addr(agentPk); // DERIVED address — what the app binds
        address guardian = vm.addr(guardianPk);

        IFeeRouterFull router = IFeeRouterFull(FEE_ROUTER);
        IERC20Mint crdd = IERC20Mint(router.crdd());
        uint256 amount = router.feeCrddAmount();

        console2.log("=== AppFlowE2E: wizard tx sequence against live deployment ===");
        console2.log("guardian      :", guardian);
        console2.log("agent addr    :", agentAddr);
        console2.log("fee           :", amount);

        // ---- step 1 (app: onchainDeploySafeTx) ----
        vm.startBroadcast(guardianPk);
        address[] memory owners = new address[](1);
        owners[0] = agentAddr;
        bytes memory setup =
            abi.encodeCall(Safe.setup, (owners, 1, address(0), "", address(0), address(0), 0, payable(address(0))));
        SafeProxyFactory factory = SafeProxyFactory(FACTORY);
        address safe = address(factory.createProxyWithNonce(SINGLETON, setup, block.timestamp));
        console2.log("safe deployed :", safe);

        // ---- step 2 (app: approve + payInCRDD) ----
        crdd.approve(FEE_ROUTER, amount);
        router.payInCRDD(safe, amount);
        require(router.isPaid(safe), "isPaid false");
        console2.log("fee paid      : isPaid(safe) == true");
        vm.stopBroadcast();

        // ---- step 3 (app: createAgent) ----
        vm.startBroadcast(guardianPk);
        AgentRegistry registry = AgentRegistry(REGISTRY);
        AgentSessionModule module = registry.createAgent(
            AgentRegistry.Onboard({
                safe: ISafe(safe),
                name: "E2E-Spock",
                mandateURI: "ipfs://pending",
                agentKey: agentAddr,
                sessionExpiry: uint64(block.timestamp + 90 days),
                perTxCap: 0.5 ether,
                dailyCap: 0.5 ether,
                unrestricted: false
            })
        );
        vm.stopBroadcast();

        // ---- final asserts (what the app's Manage page will read) ----
        AgentRegistry.Agent memory a = registry.getAgent(safe);
        require(a.agentKey == agentAddr, "agentKey mismatch");
        require(uint8(a.status) == 1, "not Probation");
        require(address(a.module) == address(module), "module mismatch");
        (address sk,,,,, bool active) = module.getSession();
        require(sk == agentAddr && active, "session mismatch");
        console2.log("module        :", address(module));
        console2.log("status        : Probation(1)");
        console2.log("session       : key==agentAddr, active");
        console2.log("=== E2E PASS ===");
    }
}
