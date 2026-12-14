// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title Generic V3 errors
/// @notice The few errors that are not specific to any module. Every other error is declared on the
///         interface of the module that raises it. An error raised by PoolCore or the queue during a
///         vault call reaches the caller unchanged, so a client decodes reverts with the ABIs of the
///         pool's modules together.
/// @dev Plan section 11.4: errors carry the bounds a client needs to correct its call. An error is
///      parameterless only where there is nothing to report.
interface IV3Errors {
    /// @notice `caller` does not hold `role`.
    /// @param role A role id: a short ASCII name, left-aligned in a `bytes32`. The set is open. Each
    ///        module declares the ids it checks in a library next to its interface (`PoolRoles`
    ///        below, `VaultRoles`, `InvoiceRoles`).
    error Unauthorized(address caller, bytes32 role);

    /// @notice An address argument or configured address was zero where zero is not allowed.
    error ZeroAddress();

    /// @notice An amount argument was zero where zero is not allowed.
    error ZeroAmount();

    /// @notice A configuration value is outside its allowed range.
    /// @param parameter Short ASCII name of the parameter, left-aligned (for example "noticePeriod").
    /// @param value The rejected value.
    /// @param min Lowest allowed value.
    /// @param max Highest allowed value.
    error ParameterOutOfBounds(bytes32 parameter, uint256 value, uint256 min, uint256 max);

    /// @notice A delayed change of `parameter` cannot be applied before `applicableAt`.
    /// @param parameter Short ASCII name of the parameter, as in `ParameterOutOfBounds`.
    error ChangeTimelocked(bytes32 parameter, uint64 applicableAt, uint64 nowTs);

    /// @notice There is no pending change of `parameter` to apply.
    error NoPendingChange(bytes32 parameter);

    /// @notice A caller acting for `principal` named a `receiver` that is neither `principal` nor
    ///         one of the payout sinks `principal` listed. An operator can only pay the account
    ///         it acts for or an address that account chose (plan section 11.1).
    error ReceiverNotAllowed(address caller, address principal, address receiver);
}

/// @notice Role ids of the pool's own wiring, used in `IV3Errors.Unauthorized`.
library PoolRoles {
    /// @dev The pool owner: `IPoolSettings.owner()` of the pool's settings contract.
    bytes32 internal constant OWNER = "OWNER";
    /// @dev The Bulla DAO multisig: `IProtocolRegistry.bullaDao()`, read from the pool's registry.
    bytes32 internal constant BULLA_DAO = "BULLA_DAO";
    /// @dev The pool's PoolCore.
    bytes32 internal constant POOL_CORE = "POOL_CORE";
    /// @dev One of the pool's TrancheVaults.
    bytes32 internal constant TRANCHE_VAULT = "TRANCHE_VAULT";
    /// @dev The pool's redemption queue.
    bytes32 internal constant REDEMPTION_QUEUE = "REDEMPTION_QUEUE";
    /// @dev A credit module registered on the PoolCore.
    bytes32 internal constant CREDIT_MODULE = "CREDIT_MODULE";
    /// @dev The pool's demand book.
    bytes32 internal constant DEMAND_BOOK = "DEMAND_BOOK";
}
