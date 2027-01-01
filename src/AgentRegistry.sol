// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {AgentSessionModule} from "./AgentSessionModule.sol";
import {ISafe} from "./ISafe.sol";
import {IFeeRouter} from "./IFeeRouter.sol";

/**
 * @title AgentRegistry
 * @notice Onboarding + probation state machine. Account creation is BLOCKED
 *         until the fee verifies via the FeeRouter. ERC-8004 identity
 *         registration happens in the deploy/client layer (identity only —
 *         DAO-internal reputation is authoritative).
 */
contract AgentRegistry {
    enum Status {
        None,
        Probation,
        Active,
        Revoked
    }

    struct Agent {
        string name;
        string mandateURI;
        address agentKey; // session key at onboarding (identity anchor)
        address guardian;
        AgentSessionModule module;
        Status status;
        uint64 onboardedAt;
    }

    IFeeRouter public immutable feeRouter;
    address public dao; // kill-switch executor + admission authority
    mapping(address => Agent) internal _agents; // key: Safe address
    address[] internal _roster;

    struct Onboard {
        ISafe safe; // agent's smart-account wallet (fee must be paid for it)
        string name;
        string mandateURI;
        address agentKey; // session key (identity anchor)
        uint64 sessionExpiry; // 2^64-1 = no expiry (Everything mode)
        uint256 perTxCap; // 2^256-1 = unlimited (Everything mode)
        uint256 dailyCap; // 2^256-1 = unlimited (Everything mode)
        bool unrestricted; // Everything mode: module skips allow-lists
    }

    event AgentCreated(address indexed safe, string name, address indexed guardian, address indexed agentKey);
    event Admitted(address indexed safe);
    event MarkedRevoked(address indexed safe);

    error FeeNotPaid();
    error NotDao();
    error AlreadyRegistered();
    error NotRegistered();
    error WrongStatus();
    error ZeroGuardian();

    modifier onlyDao() {
        if (msg.sender != dao) revert NotDao();
        _;
    }

    constructor(IFeeRouter feeRouter_, address dao_) {
        feeRouter = feeRouter_;
        dao = dao_;
    }

    /**
     * @notice Create an agent account. Reverts unless the onboarding fee has
     *         verified on-chain for this Safe ("blocked until payment
     *         verifies" is enforced HERE, not in the client).
     */
    function createAgent(Onboard calldata o) external returns (AgentSessionModule module) {
        module = _create(o, msg.sender);
    }

    /// @notice DAO-registrar onboarding: the DAO (treasury) fires the tx on
    ///         behalf of a member and names the guardian, so custody lands
    ///         with the member (not the EOA that broadcast it).
    function createAgentFor(Onboard calldata o, address guardian) external onlyDao returns (AgentSessionModule module) {
        module = _create(o, guardian);
    }

    function _create(Onboard calldata o, address guardian) internal returns (AgentSessionModule module) {
        if (_agents[address(o.safe)].status != Status.None) revert AlreadyRegistered();
        if (!feeRouter.isPaid(address(o.safe))) revert FeeNotPaid();
        if (guardian == address(0)) revert ZeroGuardian();

        module = new AgentSessionModule(address(this));
        module.initialize(o.safe, guardian, dao, o.unrestricted);
        module.startSession(o.agentKey, o.sessionExpiry, o.perTxCap, o.dailyCap);

        _agents[address(o.safe)] = Agent({
            name: o.name,
            mandateURI: o.mandateURI,
            agentKey: o.agentKey,
            guardian: guardian,
            module: module,
            // Probation retired (Carl): agents are Active from birth; admitAgent
            // remains for any future re-admission flow.
            status: Status.Active,
            onboardedAt: uint64(block.timestamp)
        });
        _roster.push(address(o.safe));
        emit AgentCreated(address(o.safe), o.name, guardian, o.agentKey);
    }

    /**
     * @notice DAO admission: probation → voting membership. Treasury paths
     *         unlock only at this point (enforced off-chain by treasury
     *         policy consulting this status).
     */
    function admitAgent(ISafe safe) external onlyDao {
        if (_agents[address(safe)].status != Status.Probation) revert WrongStatus();
        _agents[address(safe)].status = Status.Active;
        emit Admitted(address(safe));
    }

    /**
     * @notice Called by the session module's DAO kill switch (best-effort call
     *         from AgentSessionModule.revoke). Revokes DAO-granted status.
     */
    function markRevoked(address safe) external {
        Agent storage a = _agents[safe];
        if (address(a.module) != msg.sender && msg.sender != dao) revert NotDao();
        if (a.status == Status.Revoked) revert WrongStatus();
        a.status = Status.Revoked;
        emit MarkedRevoked(safe);
    }

    function getAgent(address safe) external view returns (Agent memory) {
        return _agents[safe];
    }

    function roster() external view returns (address[] memory) {
        return _roster;
    }
}
