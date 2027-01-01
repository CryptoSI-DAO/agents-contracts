// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Safe} from "safe-smart-account/contracts/Safe.sol";
import {SafeProxyFactory} from "safe-smart-account/contracts/proxies/SafeProxyFactory.sol";
import {Enum} from "safe-smart-account/contracts/libraries/Enum.sol";
import {AgentSessionModule} from "../src/AgentSessionModule.sol";
import {AgentRegistry} from "../src/AgentRegistry.sol";
import {FeeRouter} from "../src/FeeRouter.sol";
import {IERC20, IPriceOracle} from "../src/FeeRouter.sol";
import {ISafe} from "../src/ISafe.sol";

contract CrddToken is IERC20 {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 v) external {
        balanceOf[to] += v;
    }

    function approve(address s, uint256 v) external returns (bool) {
        allowance[msg.sender][s] = v;
        return true;
    }

    function transferFrom(address f, address t, uint256 v) external returns (bool) {
        require(balanceOf[f] >= v && allowance[f][msg.sender] >= v, "CRDD");
        balanceOf[f] -= v;
        allowance[f][msg.sender] -= v;
        balanceOf[t] += v;
        return true;
    }

    function transfer(address t, uint256 v) external returns (bool) {
        require(balanceOf[msg.sender] >= v, "CRDD");
        balanceOf[msg.sender] -= v;
        balanceOf[t] += v;
        return true;
    }
}

contract OracleStub is IPriceOracle {
    uint256 public crddPerUsd = 2000e18;
}

/**
 * @title RealSafeIntegration
 * @notice Spike 2 acceptance against the REAL Safe v1.5.0 singleton + proxy.
 *         Order: deploy Safe (agent sole owner) → guardian pays fee →
 *         createAgent (registry deploys+initializes module, starts session) →
 *         AGENT-SIGNED enableModule through the Safe → scoped execution.
 */
contract RealSafeIntegration is Test {
    uint256 agentPk = 0xA11CE;
    address agentKey = vm.addr(agentPk);
    uint256 guardianPk = 0x6EA2;
    address guardianAddr = vm.addr(guardianPk);
    address daoAddr = makeAddr("dao");
    address treasuryAddr = makeAddr("treasury");
    address targetSwap = makeAddr("targetSwap");

    Safe singleton;
    SafeProxyFactory factory;
    CrddToken crdd;
    FeeRouter feeRouter;
    AgentRegistry registry;
    Safe safe;
    AgentSessionModule module;

    uint256 perTxCap = 0.5 ether;
    uint256 dailyCap = 0.5 ether;

    function setUp() public {
        singleton = new Safe();
        factory = new SafeProxyFactory();
        crdd = new CrddToken();
        feeRouter = new FeeRouter(crdd, new OracleStub(), treasuryAddr, 100, 1_000_000e18);
        registry = new AgentRegistry(feeRouter, daoAddr);
        crdd.mint(guardianAddr, 10_000e18);
        vm.deal(guardianAddr, 10 ether);
    }

    function _deployRealSafe() internal returns (Safe) {
        address[] memory owners = new address[](1);
        owners[0] = agentKey; // SOLE OWNER invariant — the guardian is NOT an owner
        bytes memory setup =
            abi.encodeCall(Safe.setup, (owners, 1, address(0), "", address(0), address(0), 0, payable(address(0))));
        return Safe(payable(address(factory.createProxyWithNonce(address(singleton), setup, uint256(0)))));
    }

    function _enableData() internal view returns (bytes memory) {
        return abi.encodeWithSignature("enableModule2(address,address)", guardianAddr, daoAddr);
    }

    /// @notice Build (data, sigs) for the agent's enableModule Safe tx.
    ///         Kept free of external calls at exec time so expectRevert can
    ///         attach to the execTransaction itself.
    function _buildEnable(address from, uint256 signerPk) internal view returns (bytes memory data, bytes memory sigs) {
        data = abi.encodeWithSignature("enableModule(address)", address(module));
        bytes32 txHash = Safe(payable(address(safe)))
            .getTransactionHash(
                address(safe),
                0,
                data,
                Enum.Operation.Call,
                0,
                0,
                0,
                address(0),
                payable(address(0)),
                Safe(payable(address(safe))).nonce()
            );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, txHash);
        sigs = abi.encodePacked(r, s, v);
    }

    function _execEnable(bytes memory data, bytes memory sigs, address from) internal {
        vm.prank(from);
        safe.execTransaction(
            address(safe), 0, data, Enum.Operation.Call, 0, 0, 0, address(0), payable(address(0)), sigs
        );
    }

    function _onboard() internal {
        safe = _deployRealSafe();
        vm.deal(address(safe), 1 ether);

        // guardian pays the fee for THIS safe's real address
        vm.startPrank(guardianAddr);
        crdd.approve(address(feeRouter), type(uint256).max);
        feeRouter.payInCRDD(address(safe), 2000e18);
        module = registry.createAgent(
            AgentRegistry.Onboard({
                safe: ISafe(address(safe)),
                name: "Libra",
                mandateURI: "ipfs://mandate",
                agentKey: agentKey,
                sessionExpiry: uint64(block.timestamp + 90 days),
                perTxCap: perTxCap,
                dailyCap: dailyCap,
                unrestricted: false
            })
        );
        vm.stopPrank();

        // AGENT-SIGNED module enable — the agent side of the 2-of-2 setup
        // (registry bound the parameters, the agent flips the switch).
        (bytes memory d, bytes memory sg) = _buildEnable(agentKey, agentPk);
        _execEnable(d, sg, agentKey);
    }

    function _widenTargetSig(address target, bytes4 sel) internal view returns (bytes memory) {
        bytes32 digest = keccak256(abi.encode("CSI_WIDEN_TARGET_V1", block.chainid, address(safe), target, sel));
        bytes32 ethMsg = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(agentPk, ethMsg);
        return abi.encodePacked(r, s, v);
    }

    function test_RealSafe_SoleOwner() public {
        _onboard();
        address[] memory owners = safe.getOwners();
        assertEq(owners.length, 1);
        assertEq(owners[0], agentKey); // guardian NOT an owner
        assertEq(safe.getThreshold(), 1);
    }

    function test_RealSafe_ModuleEnabledViaAgentSignature() public {
        _onboard();
        assertTrue(safe.isModuleEnabled(address(module)));
        (address sk,,,,, bool active) = module.getSession();
        assertEq(sk, agentKey);
        assertTrue(active);
    }

    function test_RealSafe_EnableModuleRequiresAgentSignature() public {
        safe = _deployRealSafe();
        vm.startPrank(guardianAddr);
        crdd.approve(address(feeRouter), type(uint256).max);
        feeRouter.payInCRDD(address(safe), 2000e18);
        module = registry.createAgent(
            AgentRegistry.Onboard({
                safe: ISafe(address(safe)),
                name: "X",
                mandateURI: "",
                agentKey: agentKey,
                sessionExpiry: uint64(block.timestamp + 90 days),
                perTxCap: perTxCap,
                dailyCap: dailyCap,
                unrestricted: false
            })
        );
        vm.stopPrank();
        // non-owner signer (guardian) → GS026: the Safe rejects the signature
        (bytes memory d2, bytes memory sg2) = _buildEnable(guardianAddr, guardianPk);
        vm.expectRevert(bytes("GS026"));
        _execEnable(d2, sg2, guardianAddr);
        assertFalse(safe.isModuleEnabled(address(module)));
    }

    function test_RealSafe_ScopedExecutionThroughRealSafe() public {
        _onboard();
        vm.prank(guardianAddr);
        module.widenAllowTarget(targetSwap, bytes4(0), _widenTargetSig(targetSwap, bytes4(0)));
        uint256 before = targetSwap.balance;
        vm.prank(agentKey);
        module.execute(targetSwap, 0.01 ether, "");
        assertEq(targetSwap.balance, before + 0.01 ether);
    }

    function test_RealSafe_CapsEnforcedThroughRealSafe() public {
        _onboard();
        vm.prank(guardianAddr);
        module.widenAllowTarget(targetSwap, bytes4(0), _widenTargetSig(targetSwap, bytes4(0)));
        vm.prank(agentKey);
        vm.expectRevert(AgentSessionModule.OverPerTxCap.selector);
        module.execute(targetSwap, perTxCap + 1 wei, "");
    }

    function test_RealSafe_PauseBlocksThroughRealSafe() public {
        _onboard();
        vm.prank(guardianAddr);
        module.widenAllowTarget(targetSwap, bytes4(0), _widenTargetSig(targetSwap, bytes4(0)));
        vm.prank(guardianAddr);
        module.pause();
        vm.prank(agentKey);
        vm.expectRevert(AgentSessionModule.SessionPaused.selector);
        module.execute(targetSwap, 0.01 ether, "");
    }

    function test_RealSafe_EnableModuleTwiceIsIdempotent() public {
        _onboard();
        // a second agent-signed enable reverts: the module is already in the
        // Safe's enabled-list (GS102) — the agent signs exactly one enable.
        (bytes memory d2, bytes memory sg2) = _buildEnable(agentKey, agentPk);
        vm.expectRevert(bytes("GS102"));
        _execEnable(d2, sg2, agentKey);
        assertTrue(safe.isModuleEnabled(address(module)));
    }

    receive() external payable {}
}
