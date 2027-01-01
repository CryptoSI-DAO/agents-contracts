// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {Safe} from "safe-smart-account/contracts/Safe.sol";
import {SafeProxyFactory} from "safe-smart-account/contracts/proxies/SafeProxyFactory.sol";
import {Enum} from "safe-smart-account/contracts/libraries/Enum.sol";
import {FeeRouter, IERC20, IPriceOracle} from "../src/FeeRouter.sol";
import {AgentRegistry} from "../src/AgentRegistry.sol";
import {AgentSessionModule} from "../src/AgentSessionModule.sol";
import {ISafe} from "../src/ISafe.sol";

/// @notice Testnet deployment + first agent onboarding (chain picked by --rpc-url).
/// ONE funded key (DEPLOYER = dao + guardian + broadcaster); the AGENT key
/// only signs (never pays gas). Uses the CANONICAL SafeProxyFactory already
/// on 421614 and deploys our audited-shape Safe v1.5.0 singleton through it.
/// Keys come from .env (git-ignored, chmod 600, TESTNET ONLY).
contract DeployTestnet is Script {
    // results
    Safe public safe;
    AgentSessionModule public module;
    AgentRegistry public registry;
    FeeRouter public feeRouter;
    Safe public singleton;

    function run() external {
        uint256 deployerPk = vm.envUint("DEPLOYER_PK");
        uint256 agentPk = vm.envUint("AGENT_PK");
        address agentKey = vm.addr(agentPk);
        address daoGuardian = vm.addr(deployerPk);
        address factory = vm.envAddress("SAFE_FACTORY_CANONICAL");

        require(factory.code.length > 0, "canonical SafeProxyFactory missing on this chain");
        console.log(string.concat("=== AGENTS-CONTRACTS :: TESTNET chain ", vm.toString(block.chainid), " ==="));
        console.log("deployer/dao/guardian:", daoGuardian);
        console.log("agent key:            ", agentKey);
        console.log("canonical factory:    ", factory);

        // ---- 1. infra: singleton, testCRDD, oracle stub, FeeRouter, Registry ----
        TestCrdd crdd;
        {
            vm.startBroadcast(deployerPk);
            singleton = new Safe();
            crdd = new TestCrdd();
            OracleStub oracle = new OracleStub();
            feeRouter = new FeeRouter(crdd, oracle, daoGuardian, 100, 1_000_000e18);
            registry = new AgentRegistry(feeRouter, daoGuardian);
            crdd.mint(daoGuardian, 10_000e18); // guardian fee budget (testCRDD stand-in)
            vm.stopBroadcast();
        }

        // ---- 2. agent Safe: canonical factory + our v1.5.0 singleton, agent sole owner ----
        {
            address[] memory owners = new address[](1);
            owners[0] = agentKey;
            bytes memory setup =
                abi.encodeCall(Safe.setup, (owners, 1, address(0), "", address(0), address(0), 0, payable(address(0))));
            vm.startBroadcast(deployerPk);
            safe = Safe(payable(SafeProxyFactory(factory).createProxyWithNonce(address(singleton), setup, uint256(1))));
            vm.stopBroadcast();
        }

        // ---- 3. guardian: pay fee -> createAgent (registry enforces isPaid) ----
        {
            vm.startBroadcast(deployerPk);
            crdd.approve(address(feeRouter), type(uint256).max);
            feeRouter.payInCRDD(address(safe), 2000e18);
            module = registry.createAgent(
                AgentRegistry.Onboard({
                    safe: ISafe(address(safe)),
                    name: "Libra",
                    mandateURI: "ipfs://arbsepolia-mandate",
                    agentKey: agentKey,
                    sessionExpiry: uint64(block.timestamp + 90 days),
                    perTxCap: 0.5 ether,
                    dailyCap: 0.5 ether,
                    unrestricted: false
                })
            );
            vm.stopBroadcast();
        }

        // ---- 4. agent-signed enableModule (2-of-2 setup: agent's switch) ----
        {
            bytes memory data = abi.encodeWithSignature("enableModule(address)", address(module));
            bytes32 txHash = safe.getTransactionHash(
                address(safe), 0, data, Enum.Operation.Call, 0, 0, 0, address(0), payable(address(0)), safe.nonce()
            );
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(agentPk, txHash);
            vm.startBroadcast(deployerPk); // caller need not be the signer
            safe.execTransaction(
                address(safe),
                0,
                data,
                Enum.Operation.Call,
                0,
                0,
                0,
                address(0),
                payable(address(0)),
                abi.encodePacked(r, s, v)
            );
            vm.stopBroadcast();
        }

        // ---- 5. verify + report ----
        require(safe.isModuleEnabled(address(module)), "module NOT enabled");
        (address sk,,,,, bool active) = module.getSession();
        require(active && sk == agentKey, "session not active for agent key");
        require(registry.roster().length == 1, "roster wrong");

        console.log("agent Safe:           ", address(safe));
        console.log("session module:       ", address(module));
        console.log("registry:             ", address(registry));
        console.log("fee router:           ", address(feeRouter));
        console.log("safe singleton:       ", address(singleton));
        console.log("testCRDD:             ", address(crdd));
        console.log("--- paste into agents-app env (Vercel) to switch MODE=onchain ---");
        console.log("NEXT_PUBLIC_AGENTS_MODE=onchain");
        console.log(string.concat("NEXT_PUBLIC_CHAIN_ID=", vm.toString(block.chainid)));
        console.log(string.concat("NEXT_PUBLIC_CHAIN_NAME=", vm.envOr("CHAIN_NAME", string("Testnet"))));
        console.log(string.concat("NEXT_PUBLIC_RPC_URL=", vm.envOr("PUBLIC_RPC_URL", string("set-me"))));
        console.log(string.concat("NEXT_PUBLIC_FEE_ROUTER=", vm.toString(address(feeRouter))));
        console.log(string.concat("NEXT_PUBLIC_REGISTRY=", vm.toString(address(registry))));
        console.log(string.concat("NEXT_PUBLIC_SAFE_SINGLETON=", vm.toString(address(singleton))));
        console.log(string.concat("NEXT_PUBLIC_SAFE_FACTORY=", vm.toString(factory)));
        console.log(string.concat("NEXT_PUBLIC_AGENT_SAFE=", vm.toString(address(safe))));
        console.log("=== DEPLOYMENT VERIFIED ON-CHAIN: module enabled, session live, roster=1 ===");
    }
}

/// @dev Testnet stand-in for CRDD. Mainnet swap-in: the real CRDD token.
contract TestCrdd is IERC20 {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    event Transfer(address indexed, address indexed, uint256);
    event Approval(address indexed, address indexed, uint256);

    function mint(address to, uint256 v) external {
        balanceOf[to] += v;
        emit Transfer(address(0), to, v);
    }

    function approve(address s, uint256 v) external returns (bool) {
        allowance[msg.sender][s] = v;
        emit Approval(msg.sender, s, v);
        return true;
    }

    function transferFrom(address f, address t, uint256 v) external returns (bool) {
        require(balanceOf[f] >= v && allowance[f][msg.sender] >= v, "CRDD");
        balanceOf[f] -= v;
        allowance[f][msg.sender] -= v;
        balanceOf[t] += v;
        emit Transfer(f, t, v);
        return true;
    }

    function transfer(address t, uint256 v) external returns (bool) {
        require(balanceOf[msg.sender] >= v, "CRDD");
        balanceOf[msg.sender] -= v;
        balanceOf[t] += v;
        emit Transfer(msg.sender, t, v);
        return true;
    }
}

contract OracleStub is IPriceOracle {
    uint256 public crddPerUsd = 2000e18; // 1 CRDD = $0.0005 (stub; TWAP oracle = production)
}
