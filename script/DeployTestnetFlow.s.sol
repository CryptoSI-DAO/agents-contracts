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

/// @notice FULL production-shaped flow against REAL Safe contracts:
///   deploy infra → agent deploys its Safe (sole owner) → guardian pays →
///   guardian createAgent → AGENT-SIGNED enableModule → verify on-chain.
/// Anvil keys (well-known, NEVER for mainnet):
///   agent = account 0, guardian = account 1, dao = account 2.
contract DeployTestnetFlow is Script {
    uint256 constant AGENT_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    uint256 constant GUARDIAN_PK = 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d;
    uint256 constant DAO_PK = 0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a;

    // results (state, keeps the stack shallow)
    Safe public safe;
    AgentSessionModule public module;
    AgentRegistry public registry;
    FeeRouter public feeRouter;

    function run() external {
        address agentKey = vm.addr(AGENT_PK);
        address guardian = vm.addr(GUARDIAN_PK);
        address dao = vm.addr(DAO_PK);

        // ---- 1. infra (dao broadcasts) ----
        Safe singleton;
        SafeProxyFactory factory;
        Crdd crdd;
        {
            vm.startBroadcast(DAO_PK);
            singleton = new Safe();
            factory = new SafeProxyFactory();
            crdd = new Crdd();
            OracleStub oracle = new OracleStub();
            feeRouter = new FeeRouter(crdd, oracle, dao, 100, 1_000_000e18);
            registry = new AgentRegistry(feeRouter, dao);
            crdd.mint(guardian, 10_000e18);
            vm.stopBroadcast();
        }

        // ---- 2. agent deploys its Safe: sole owner, threshold 1 ----
        {
            address[] memory owners = new address[](1);
            owners[0] = agentKey;
            bytes memory setup =
                abi.encodeCall(Safe.setup, (owners, 1, address(0), "", address(0), address(0), 0, payable(address(0))));
            vm.startBroadcast(AGENT_PK);
            safe = Safe(payable(address(factory.createProxyWithNonce(address(singleton), setup, 0))));
            vm.stopBroadcast();
        }

        // ---- 3. guardian pays the fee + registers the agent ----
        {
            vm.startBroadcast(GUARDIAN_PK);
            crdd.approve(address(feeRouter), type(uint256).max);
            feeRouter.payInCRDD(address(safe), 2000e18);
            module = registry.createAgent(
                AgentRegistry.Onboard({
                    safe: ISafe(address(safe)),
                    name: "Libra",
                    mandateURI: "ipfs://mandate",
                    agentKey: agentKey,
                    sessionExpiry: uint64(block.timestamp + 90 days),
                    perTxCap: 0.5 ether,
                    dailyCap: 0.5 ether,
                    unrestricted: false
                })
            );
            vm.stopBroadcast();
        }

        // ---- 4. AGENT-SIGNED enableModule (the agent's half of 2-of-2 setup) ----
        {
            bytes memory data = abi.encodeWithSignature("enableModule(address)", address(module));
            bytes32 txHash = safe.getTransactionHash(
                address(safe), 0, data, Enum.Operation.Call, 0, 0, 0, address(0), payable(address(0)), safe.nonce()
            );
            (uint8 v, bytes32 r, bytes32 s) = vm.sign(AGENT_PK, txHash);
            vm.startBroadcast(AGENT_PK);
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
        bool enabled = safe.isModuleEnabled(address(module));
        (address sk,,,,, bool active) = module.getSession();
        console.log("=== SPIKE 2 DEPLOY: REAL SAFE, FULL FLOW ===");
        console.log("Safe:           ", address(safe));
        console.log("Module:         ", address(module));
        console.log("Registry:       ", address(registry));
        console.log("FeeRouter:      ", address(feeRouter));
        console.log("module enabled: ", enabled);
        console.log("session key:    ", sk);
        console.log("session active: ", active);
        console.log("roster size:    ", registry.roster().length);
        require(enabled, "module not enabled");
        require(sk == agentKey, "wrong session key");
        require(registry.roster().length == 1, "roster wrong");
    }
}

contract Crdd is IERC20 {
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
    uint256 public crddPerUsd = 2000e18;
}
