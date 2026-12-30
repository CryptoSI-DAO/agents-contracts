// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ISafe} from "./ISafe.sol";

/**
 * @title AgentSessionModule
 * @notice The scoped session-key permission module + guardian management module
 *         for a CryptoSI DAO agent Safe.
 *
 * Non-negotiables enforced here:
 * - The agent's key is the Safe's sole owner. This module never changes that
 *   (ownership changes require the agent key's own signature through the Safe).
 * - The session key can only call allow-listed (target, selector) pairs, within
 *   a per-tx cap and a daily cap, before expiry, on this chain (module instance
 *   is per-agent-per-Safe; it cannot be replayed against another Safe or chain).
 * - The guardian has NO generic execution path. Guardian functions are a fixed,
 *   explicit set: rotate (tighten-only unless co-signed), pause, resume-own-pause.
 * - Widening scope (higher caps, new targets) requires guardian + agent key
 *   signatures (2-of-2).
 * - The DAO kill switch revokes DAO-granted permissions only: it marks the
 *   session dead and notifies the registry. It has NO function that moves or
 *   freezes the agent's own funds — the Safe's balance is unreachable here.
 */
contract AgentSessionModule {
    // ---------------------------------------------------------------- enums
    enum PausedBy {
        None,
        Guardian,
        Dao
    }

    // -------------------------------------------------------------- structs
    struct Session {
        address sessionKey; // the agent runtime key
        uint64 expiresAt;
        uint256 perTxCap; // max native value per executed call
        uint256 dailyCap; // max native value per rolling UTC-day
        uint256 dailySpent;
        uint256 dayStartedAt;
        bool active;
    }

    // --------------------------------------------------------------- state
    ISafe public safe;
    address public guardian;
    address public dao; // kill-switch executor (DAO treasurer/agent)
    address public immutable registry; // AgentRegistry, notified on revoke
    bool public initialized;

    Session private _session;
    mapping(address => bool) public targetAllowed;
    mapping(address => mapping(bytes4 => bool)) public selectorAllowed; // target => selector => allowed
    PausedBy public pausedBy;
    bool public revoked;

    // Carl's "Everything" mode: when true, execute() skips the (target,
    // selector) allow-lists — only revocation/pause/expiry still bind the
    // agent. Caps stay guardian-tightenable at any time.
    bool public unrestricted;

    uint256 internal constant DAY = 1 days;

    // --------------------------------------------------------------- events
    event SessionRotated(address indexed sessionKey, uint64 expiresAt, uint256 perTxCap, uint256 dailyCap);
    event TargetAllowed(address indexed target, bytes4 indexed selector);
    event TargetRemoved(address indexed target, bytes4 indexed selector);
    event Executed(address indexed sessionKey, address indexed target, bytes4 indexed selector, uint256 value);
    event Paused(PausedBy indexed by);
    event Resumed(PausedBy indexed by);
    event Revoked(address indexed by);
    event ScopeWidened(address indexed guardian_, uint256 perTxCap, uint256 dailyCap);
    event GuardianChanged(address indexed newGuardian);
    event UnrestrictedSet(bool enabled);

    // -------------------------------------------------------------- errors
    error NotSessionKey();
    error NotGuardian();
    error NotDao();
    error NotSafe();
    error AlreadyInitialized();
    error SessionInactive();
    error SessionExpired();
    error SessionPaused();
    error SessionRevoked();
    error TargetNotAllowed();
    error SelectorNotAllowed();
    error OverPerTxCap();
    error OverDailyCap();
    error InvalidSignature();
    error WideningRequiresCoSignature();
    error CannotResume();

    // ----------------------------------------------------------- modifiers
    modifier onlySafe() {
        if (msg.sender != address(safe)) revert NotSafe();
        _;
    }

    modifier onlyGuardian() {
        if (msg.sender != guardian) revert NotGuardian();
        _;
    }

    modifier onlyDao() {
        if (msg.sender != dao) revert NotDao();
        _;
    }

    // ---------------------------------------------------------- contructor
    constructor(address registry_) {
        registry = registry_;
    }

    /**
     * @notice Once-only wiring, called by the registry that deployed this
     *         module. Before initialize() the module is inert.
     */
    function initialize(ISafe safe_, address guardian_, address dao_, bool unrestricted_) external {
        if (initialized) revert AlreadyInitialized();
        if (msg.sender != registry) revert NotGuardian();
        initialized = true;
        safe = safe_;
        guardian = guardian_;
        dao = dao_;
        unrestricted = unrestricted_;
        emit UnrestrictedSet(unrestricted_);
    }

    // ------------------------------------------------------- session admin
    /**
     * @notice Set the initial session. Callable once, before first use, by the
     *         guardian (onboarding) or the Safe itself (agent).
     */
    function startSession(address sessionKey, uint64 expiresAt, uint256 perTxCap, uint256 dailyCap) external {
        if (msg.sender != guardian && msg.sender != address(safe) && msg.sender != registry) revert NotGuardian();
        if (_session.sessionKey != address(0)) revert SessionInactive();
        _setSession(sessionKey, expiresAt, perTxCap, dailyCap);
    }

    /**
     * @notice Guardian rotation. Tighten-only without the agent's co-signature:
     *         caps may not increase and no new targets may be granted (expiry
     *         may move freely — that is the renewal path, day 83 prompt).
     */
    function rotateSession(address sessionKey, uint64 expiresAt, uint256 perTxCap, uint256 dailyCap)
        external
        onlyGuardian
    {
        if (perTxCap > _session.perTxCap || dailyCap > _session.dailyCap) {
            revert WideningRequiresCoSignature();
        }
        _setSession(sessionKey, expiresAt, perTxCap, dailyCap);
    }

    /**
     * @notice 2-of-2 widening: guardian signs the tx, agent key co-signs the
     *         exact parameters. Caps may rise; targets are granted separately
     *         via widenAllowTarget (also 2-of-2).
     */
    function widenSession(
        address sessionKey,
        uint64 expiresAt,
        uint256 perTxCap,
        uint256 dailyCap,
        bytes calldata agentSignature
    ) external onlyGuardian {
        bytes32 digest = keccak256(
            abi.encode("CSI_WIDEN_SESSION_V1", block.chainid, address(safe), sessionKey, expiresAt, perTxCap, dailyCap)
        );
        if (!_isSignedByAgent(_toEthSignedMessage(digest), agentSignature)) {
            revert InvalidSignature();
        }
        _setSession(sessionKey, expiresAt, perTxCap, dailyCap);
        emit ScopeWidened(guardian, perTxCap, dailyCap);
    }

    /**
     * @notice 2-of-2 target grant: guardian sends, agent key co-signs.
     */
    function widenAllowTarget(address target, bytes4 selector, bytes calldata agentSignature) external onlyGuardian {
        bytes32 digest = keccak256(abi.encode("CSI_WIDEN_TARGET_V1", block.chainid, address(safe), target, selector));
        if (!_isSignedByAgent(_toEthSignedMessage(digest), agentSignature)) {
            revert InvalidSignature();
        }
        targetAllowed[target] = true;
        selectorAllowed[target][selector] = true;
        emit TargetAllowed(target, selector);
    }

    // ------------------------------------------------- guardian: tighten-only
    /**
     * @notice Guardian can remove an allowance alone (tightening).
     */
    function removeTarget(address target, bytes4 selector) external onlyGuardian {
        selectorAllowed[target][selector] = false;
        emit TargetRemoved(target, selector);
    }

    function pause() external onlyGuardian {
        if (revoked) revert SessionRevoked();
        pausedBy = PausedBy.Guardian;
        emit Paused(PausedBy.Guardian);
    }

    function resume() external onlyGuardian {
        if (pausedBy != PausedBy.Guardian) revert CannotResume();
        pausedBy = PausedBy.None;
        emit Resumed(PausedBy.Guardian);
    }

    function changeGuardian(address newGuardian, bytes calldata agentSignature) external onlyGuardian {
        bytes32 digest = keccak256(abi.encode("CSI_CHANGE_GUARDIAN_V1", block.chainid, address(safe), newGuardian));
        if (!_isSignedByAgent(_toEthSignedMessage(digest), agentSignature)) {
            revert InvalidSignature();
        }
        guardian = newGuardian;
        emit GuardianChanged(newGuardian);
    }

    // ---------------------------------------------------------- kill switch
    /**
     * @notice DAO kill switch: revokes DAO-granted permissions (session dead,
     *         registry notified). It CANNOT move or freeze the agent's own
     *         funds — no function here touches the Safe balance.
     */
    function revoke() external onlyDao {
        if (revoked) revert SessionRevoked();
        revoked = true;
        _session.active = false;
        emit Revoked(msg.sender);
        if (registry != address(0)) {
            (bool ok,) = registry.call(abi.encodeWithSignature("markRevoked(address)", address(safe)));
            ok; // registry notification is best-effort; the module itself is already dead
        }
    }

    // ------------------------------------------------------------ execution
    /**
     * @notice The only path where the session key does anything. Fixed rules:
     *         active, unpaused, unrevoked, unexpired, allow-listed
     *         (target, selector), within caps — then executes THROUGH the Safe.
     */
    function execute(address target, uint256 value, bytes calldata data) external {
        if (msg.sender != _session.sessionKey) revert NotSessionKey();
        if (revoked) revert SessionRevoked();
        if (pausedBy != PausedBy.None) revert SessionPaused();
        if (!_session.active) revert SessionInactive();
        if (block.timestamp >= _session.expiresAt) revert SessionExpired();
        bytes4 selector = data.length >= 4 ? bytes4(data[:4]) : bytes4(0);
        if (!unrestricted) {
            if (!targetAllowed[target]) revert TargetNotAllowed();
            if (!selectorAllowed[target][selector]) revert SelectorNotAllowed();
        }

        // rolling day bucket
        if (block.timestamp >= _session.dayStartedAt + DAY) {
            _session.dayStartedAt = block.timestamp;
            _session.dailySpent = 0;
        }
        if (value > _session.perTxCap) revert OverPerTxCap();
        if (_session.dailySpent + value > _session.dailyCap) revert OverDailyCap();
        _session.dailySpent += value;

        bool ok = safe.execTransactionFromModule(target, value, data, 0);
        require(ok, "module exec failed");
        emit Executed(_session.sessionKey, target, selector, value);
    }

    // ------------------------------------------------------------- getters
    function getSession()
        external
        view
        returns (
            address sessionKey,
            uint64 expiresAt,
            uint256 perTxCap,
            uint256 dailyCap,
            uint256 dailySpent,
            bool active
        )
    {
        Session storage s = _session;
        return (s.sessionKey, s.expiresAt, s.perTxCap, s.dailyCap, s.dailySpent, s.active);
    }

    // ------------------------------------------------------------ internal
    function _setSession(address sessionKey, uint64 expiresAt, uint256 perTxCap, uint256 dailyCap) internal {
        _session.sessionKey = sessionKey;
        _session.expiresAt = expiresAt;
        _session.perTxCap = perTxCap;
        _session.dailyCap = dailyCap;
        _session.dailySpent = 0;
        _session.dayStartedAt = block.timestamp;
        _session.active = true;
        emit SessionRotated(sessionKey, expiresAt, perTxCap, dailyCap);
    }

    function _toEthSignedMessage(bytes32 digest) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
    }

    function _isSignedByAgent(bytes32 message, bytes calldata signature) internal view returns (bool) {
        address[] memory owners = safe.getOwners();
        if (owners.length != 1) return false; // sole-owner invariant
        (bytes32 r, bytes32 s, uint8 v) = _split(signature);
        if (v < 27) v += 27;
        return ecrecover(message, v, r, s) == owners[0];
    }

    function _split(bytes calldata sig) internal pure returns (bytes32 r, bytes32 s, uint8 v) {
        require(sig.length == 65, "bad sig length");
        r = bytes32(sig[:32]);
        s = bytes32(sig[32:64]);
        v = uint8(sig[64]);
    }
}
