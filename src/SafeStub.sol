// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ISafe} from "./ISafe.sol";

/**
 * @title SafeStub
 * @notice Test double for the Safe (module-aware). Mirrors the two mechanics
 *         the module depends on: execTransactionFromModule and sole-owner
 *         getOwners. Production wiring uses the real Safe singleton + 4337
 *         module; this stub exists so the ACCEPTANCE TESTS run hermetically
 *         on anvil/CI without the full Safe stack.
 */
contract SafeStub is ISafe {
    address[] private _owners; // [agentKey] — sole owner invariant
    mapping(address => bool) private _modules;
    address public fallbackHandler;

    event ModuleEnabled(address indexed module);
    event ExecFromModule(address indexed module, address indexed to, uint256 value);
    event OwnerExec(address indexed owner, address indexed to, uint256 value);

    error NotOwner();
    error ModuleNotEnabled();

    constructor(address agentKey) {
        _owners.push(agentKey);
    }

    function enableModule(address module) external {
        _modules[module] = true;
        emit ModuleEnabled(module);
    }

    function execTransactionFromModule(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 /*operation*/
    ) external returns (bool) {
        if (!_modules[msg.sender]) revert ModuleNotEnabled();
        (bool ok, ) = to.call{value: value}(data);
        return ok;
    }

    function execTransactionFromModuleReturnData(
        address to,
        uint256 value,
        bytes calldata data,
        uint8 operation
    ) external returns (bool, bytes memory) {
        if (!_modules[msg.sender]) revert ModuleNotEnabled();
        (bool ok, ) = to.call{value: value}(data);
        return (ok, "");
    }

    function isModuleEnabled(address module) external view returns (bool) {
        return _modules[module];
    }

    function getOwners() external view returns (address[] memory) {
        return _owners;
    }

    function changeOwner(address, address, address newOwner) external {
        // sole-owner invariant: only the current owner may rotate (the agent)
        if (msg.sender != _owners[0]) revert NotOwner();
        _owners[0] = newOwner;
    }

    /// @notice The AGENT (sole owner) path — never routed through the module,
    ///         never fee-gated. Used by tests to prove the kill switch cannot
    ///         freeze the agent's own funds.
    function execByOwner(address to, uint256 value, bytes calldata data) external {
        if (msg.sender != _owners[0]) revert NotOwner();
        (bool ok, ) = to.call{value: value}(data);
        require(ok, "owner exec failed");
        emit OwnerExec(msg.sender, to, value);
    }

    receive() external payable {}
}
