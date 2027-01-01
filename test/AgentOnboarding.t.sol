// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {AgentSessionModule} from "../src/AgentSessionModule.sol";
import {AgentRegistry} from "../src/AgentRegistry.sol";
import {FeeRouter} from "../src/FeeRouter.sol";
import {IFeeRouter} from "../src/IFeeRouter.sol";
import {SafeStub} from "../src/SafeStub.sol";
import {ISafe} from "../src/ISafe.sol";
import {IERC20, IPriceOracle} from "../src/FeeRouter.sol";

/// ---------- mocks ----------
contract CrddToken is IERC20 {
    string public name = "CRDD";
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    event Transfer(address indexed from, address indexed to, uint256 v);
    event Approval(address indexed o, address indexed s, uint256 v);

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
        require(balanceOf[f] >= v && allowance[f][msg.sender] >= v, "CRDD: transfer");
        balanceOf[f] -= v;
        allowance[f][msg.sender] -= v;
        balanceOf[t] += v;
        emit Transfer(f, t, v);
        return true;
    }

    function transfer(address t, uint256 v) external returns (bool) {
        require(balanceOf[msg.sender] >= v, "CRDD: transfer");
        balanceOf[msg.sender] -= v;
        balanceOf[t] += v;
        emit Transfer(msg.sender, t, v);
        return true;
    }
}

contract OracleStub is IPriceOracle {
    uint256 public crddPerUsd = 2000e18; // 1 CRDD = $0.0005 → $1 fee = 2000 CRDD
}

contract RouterStub {
    CrddToken public crdd;
    uint256 public rate = 2000e18; // CRDD per ETH (stub units)

    constructor(CrddToken c) {
        crdd = c;
    }

    function swapEthForCrdd(uint256 minOut) external payable returns (uint256) {
        uint256 out = (msg.value * rate) / 1e18;
        require(out >= minOut, "slippage");
        crdd.mint(msg.sender, out);
        return out;
    }
}

interface IRegistryLike {
    function markRevoked(address) external;
}

/// ---------- harness ----------
contract Harness is Test {
    // keys
    uint256 agentPk = 0xA11CE;
    address agentKey = vm.addr(agentPk);
    address guardianAddr = makeAddr("guardian");
    address daoAddr = makeAddr("dao");
    address treasuryAddr = makeAddr("treasury");
    address targetSwap = makeAddr("targetSwap");
    address targetNft = makeAddr("targetNft");

    CrddToken crdd;
    OracleStub oracle;
    RouterStub router;
    FeeRouter feeRouter;
    SafeStub safe;
    AgentSessionModule module;
    AgentRegistry registry;

    uint256 perTxCap = 0.5 ether;
    uint256 dailyCap = 0.5 ether;

    function setUp() public {
        crdd = new CrddToken();
        oracle = new OracleStub();
        router = new RouterStub(crdd);
        feeRouter = new FeeRouter(crdd, oracle, treasuryAddr, 100, 1_000_000e18);
        safe = new SafeStub(agentKey);
        registry = new AgentRegistry(feeRouter, daoAddr);

        // guardian funds + fee payment for this safe
        crdd.mint(guardianAddr, 10_000e18);
        vm.startPrank(guardianAddr);
        crdd.approve(address(feeRouter), type(uint256).max);
        feeRouter.payInCRDD(address(safe), 2000e18);
        vm.stopPrank();

        // onboarding: guardian creates agent (module deployed + session started)
        vm.prank(guardianAddr);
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
        safe.enableModule(address(module));

        // fund the agent's Safe
        vm.deal(address(safe), 1 ether);

        // guardian grants one (target, selector) via 2-of-2 widen with agent co-signature
        bytes32 digest =
            keccak256(abi.encode("CSI_WIDEN_TARGET_V1", block.chainid, address(safe), targetSwap, bytes4(0)));
        bytes32 ethMsg = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(agentPk, ethMsg);
        vm.prank(guardianAddr);
        module.widenAllowTarget(targetSwap, bytes4(0), abi.encodePacked(r, s, v));
    }

    function _sig(bytes32 digest) internal view returns (bytes memory) {
        bytes32 ethMsg = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(agentPk, ethMsg);
        return abi.encodePacked(r, s, v);
    }

    function _widenDigest(address sk, uint64 exp, uint256 ptx, uint256 day) internal view returns (bytes32) {
        return keccak256(abi.encode("CSI_WIDEN_SESSION_V1", block.chainid, address(safe), sk, exp, ptx, day));
    }
}

/// ---------- acceptance tests (README list, reverting-first) ----------
contract AgentSessionModuleTest is Harness {
    function test_HappyPath_SessionExecutesWithinScope() public {
        vm.prank(agentKey);
        module.execute(targetSwap, 0.01 ether, "");
    }

    /// 1. session key cannot call a non-allow-listed contract or function
    function test_Revert_NonAllowListedTarget() public {
        vm.prank(agentKey);
        vm.expectRevert(AgentSessionModule.TargetNotAllowed.selector);
        module.execute(targetNft, 0.01 ether, "");
    }

    function test_Revert_NonAllowListedSelector() public {
        vm.prank(agentKey);
        vm.expectRevert(AgentSessionModule.SelectorNotAllowed.selector);
        module.execute(targetSwap, 0, abi.encodeWithSignature("mint(address,uint256)", agentKey, 1));
    }

    /// 2. session key cannot exceed per-tx or daily caps
    function test_Revert_OverPerTxCap() public {
        vm.prank(agentKey);
        vm.expectRevert(AgentSessionModule.OverPerTxCap.selector);
        module.execute(targetSwap, perTxCap + 1 wei, "");
    }

    function test_Revert_OverDailyCap() public {
        vm.startPrank(agentKey);
        module.execute(targetSwap, 0.25 ether, "");
        module.execute(targetSwap, 0.24 ether, "");
        vm.expectRevert(AgentSessionModule.OverDailyCap.selector);
        module.execute(targetSwap, 0.02 ether, "");
        vm.stopPrank();
    }

    function test_DailyCapResetsNextDay() public {
        vm.startPrank(agentKey);
        module.execute(targetSwap, dailyCap, ""); // exactly one per-tx cap-sized send
        vm.warp(block.timestamp + 1 days + 1);
        module.execute(targetSwap, 0.01 ether, ""); // fresh day bucket
        vm.stopPrank();
    }

    /// 3. session key cannot act after expiry
    function test_Revert_AfterExpiry() public {
        vm.warp(block.timestamp + 90 days + 1);
        vm.prank(agentKey);
        vm.expectRevert(AgentSessionModule.SessionExpired.selector);
        module.execute(targetSwap, 0.01 ether, "");
    }

    /// 4. session cannot replay on another chain / another safe
    function test_Revert_WidenSigReplaysOnDifferentSafe() public {
        // capture a valid widening signature for safe A
        uint256 newCap = dailyCap * 2;
        bytes memory sig = _sig(_widenDigest(agentKey, uint64(block.timestamp + 30 days), perTxCap, newCap));
        // deploy safe B with the same agent owner; its module must reject the sig
        SafeStub safeB = new SafeStub(agentKey);
        vm.startPrank(guardianAddr);
        feeRouter.payInCRDD(address(safeB), 2000e18); // safe B needs its own fee
        AgentSessionModule moduleB = registry.createAgent(
            AgentRegistry.Onboard({
                safe: ISafe(address(safeB)),
                name: "Vesper",
                mandateURI: "",
                agentKey: agentKey,
                sessionExpiry: uint64(block.timestamp + 90 days),
                perTxCap: perTxCap,
                dailyCap: dailyCap,
                unrestricted: false
            })
        );
        vm.stopPrank();
        vm.prank(guardianAddr);
        vm.expectRevert(AgentSessionModule.InvalidSignature.selector);
        moduleB.widenSession(agentKey, uint64(block.timestamp + 30 days), perTxCap, newCap, sig);
    }

    /// 4b. widening signature cannot replay on another chain (chain-bound digests)
    function test_Revert_WidenSigReplaysOnDifferentChain() public {
        uint256 newCap = dailyCap * 2;
        uint64 newExp = uint64(block.timestamp + 30 days);
        bytes memory sig = _sig(_widenDigest(agentKey, newExp, perTxCap, newCap)); // signed for current chain
        uint256 originalChain = block.chainid;
        vm.chainId(originalChain + 1); // simulate the same call on another chain
        vm.prank(guardianAddr);
        vm.expectRevert(AgentSessionModule.InvalidSignature.selector);
        module.widenSession(agentKey, newExp, perTxCap, newCap, sig);
        vm.chainId(originalChain); // same sig is valid back on the home chain
        vm.prank(guardianAddr);
        module.widenSession(agentKey, newExp, perTxCap, newCap, sig);
    }

    /// 5. guardian cannot sign/execute as the agent; no generic exec path
    function test_Revert_GuardianCannotExecute() public {
        vm.prank(guardianAddr);
        vm.expectRevert(AgentSessionModule.NotSessionKey.selector);
        module.execute(targetSwap, 0.01 ether, "");
    }

    function test_Revert_GuardianCannotWidenAlone() public {
        vm.prank(guardianAddr);
        vm.expectRevert(AgentSessionModule.WideningRequiresCoSignature.selector);
        module.rotateSession(agentKey, uint64(block.timestamp + 30 days), perTxCap * 2, dailyCap);
    }

    /// widening WITH agent co-signature succeeds (2-of-2)
    function test_WidenSession_WithCoSignature() public {
        uint64 newExp = uint64(block.timestamp + 30 days);
        uint256 newPerTx = perTxCap * 2;
        uint256 newDaily = dailyCap * 2;
        vm.prank(guardianAddr);
        module.widenSession(
            agentKey, newExp, newPerTx, newDaily, _sig(_widenDigest(agentKey, newExp, newPerTx, newDaily))
        );
        vm.prank(agentKey);
        module.execute(targetSwap, 0.6 ether, ""); // now within raised caps
    }

    /// guardian can TIGHTEN alone
    function test_GuardianTightensAlone() public {
        vm.prank(guardianAddr);
        module.rotateSession(agentKey, uint64(block.timestamp + 30 days), perTxCap / 2, dailyCap / 2);
        vm.prank(agentKey);
        vm.expectRevert(AgentSessionModule.OverPerTxCap.selector);
        module.execute(targetSwap, perTxCap / 2 + 1 wei, "");
    }

    /// pause: guardian pauses; only the guardian resumes a guardian pause; DAO pause (revoke) is permanent
    function test_PauseResume() public {
        vm.prank(guardianAddr);
        module.pause();
        vm.prank(agentKey);
        vm.expectRevert(AgentSessionModule.SessionPaused.selector);
        module.execute(targetSwap, 0.01 ether, "");
        vm.prank(daoAddr);
        vm.expectRevert(AgentSessionModule.NotGuardian.selector); // DAO cannot unfreeze a guardian pause
        module.resume();
        vm.prank(guardianAddr);
        module.resume();
        vm.prank(agentKey);
        module.execute(targetSwap, 0.01 ether, "");
    }

    /// kill switch: revokes DAO-granted permissions ONLY — cannot move or freeze agent funds
    function test_KillSwitchCannotTouchAgentFunds() public {
        uint256 before = address(safe).balance;
        vm.prank(daoAddr);
        module.revoke();
        // session dead
        vm.prank(agentKey);
        vm.expectRevert(AgentSessionModule.SessionRevoked.selector);
        module.execute(targetSwap, 0.01 ether, "");
        // registry status revoked
        assertEq(uint8(registry.getAgent(address(safe)).status), uint8(AgentRegistry.Status.Revoked));
        // THE AGENT'S OWN FUNDS ARE UNTOUCHABLE: owner path works, balance intact
        assertEq(address(safe).balance, before);
        vm.prank(agentKey);
        safe.execByOwner(treasuryAddr, 0.5 ether, "");
        assertEq(address(safe).balance, before - 0.5 ether);
    }

    /// 8. key recovery: identity/funds carry over; old session permissions die
    function test_KeyRecovery_RevokesOldSession() public {
        address newKey = makeAddr("newAgentRuntime");
        // agent rotates Safe ownership to the fresh runtime key
        vm.prank(agentKey);
        safe.changeOwner(address(0), agentKey, newKey);
        // agent (new key, sole owner) rotates its session through its own Safe path
        // startSession is once-only; recovery uses guardian rotation (tighten-only caps) —
        // same caps, new key, fresh expiry:
        vm.prank(guardianAddr);
        module.rotateSession(newKey, uint64(block.timestamp + 90 days), perTxCap, dailyCap);
        // old key dead
        vm.prank(agentKey);
        vm.expectRevert(AgentSessionModule.NotSessionKey.selector);
        module.execute(targetSwap, 0.01 ether, "");
        // new key live
        vm.prank(newKey);
        module.execute(targetSwap, 0.01 ether, "");
    }

    /// 6. account creation blocked until the fee verifies
    function test_Registry_BlocksUntilFeePaid() public {
        SafeStub safe2 = new SafeStub(agentKey);
        vm.prank(guardianAddr);
        vm.expectRevert(AbiCoder_());
        registry.createAgent(
            AgentRegistry.Onboard({
                safe: ISafe(address(safe2)),
                name: "NoPay",
                mandateURI: "",
                agentKey: agentKey,
                sessionExpiry: uint64(block.timestamp + 90 days),
                perTxCap: perTxCap,
                dailyCap: dailyCap,
                unrestricted: false
            })
        );
    }

    function AbiCoder_() internal pure returns (bytes4) {
        return AgentRegistry.FeeNotPaid.selector;
    }

    function test_Registry_CreatesAfterFeePaid_ActiveFromBirth() public {
        SafeStub safe2 = new SafeStub(agentKey);
        vm.startPrank(guardianAddr);
        feeRouter.payInCRDD(address(safe2), 2000e18);
        AgentSessionModule m2 = registry.createAgent(
            AgentRegistry.Onboard({
                safe: ISafe(address(safe2)),
                name: "Vesper",
                mandateURI: "",
                agentKey: agentKey,
                sessionExpiry: uint64(block.timestamp + 90 days),
                perTxCap: perTxCap,
                dailyCap: dailyCap,
                unrestricted: false
            })
        );
        vm.stopPrank();
        // probation retired (Carl): agents are Active from creation
        assertEq(uint8(registry.getAgent(address(safe2)).status), uint8(AgentRegistry.Status.Active));
        // admitAgent only applies to Probation — an Active agent reverts
        vm.prank(daoAddr);
        vm.expectRevert(AgentRegistry.WrongStatus.selector);
        registry.admitAgent(ISafe(address(safe2)));
        // module wiring: enabling + executing through safe2
        safe2.enableModule(address(m2));
        assertTrue(safe2.isModuleEnabled(address(m2)));
    }

    /// fee router: ETH path at stub rate (2000 CRDD/ETH → $1 fee = 1 ETH here)
    function test_FeeRouter_PayInETH_HappyPath() public {
        SafeStub safe2 = new SafeStub(agentKey);
        uint256 treasuryBefore = crdd.balanceOf(treasuryAddr);
        vm.deal(guardianAddr, 2 ether);
        vm.prank(guardianAddr);
        feeRouter.payInETH{value: 1 ether}(payable(address(router)), address(safe2));
        assertTrue(feeRouter.isPaid(address(safe2)));
        assertGt(crdd.balanceOf(treasuryAddr), treasuryBefore);
    }
}
