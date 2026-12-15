// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IProtocolRegistry
/// @notice The one contract that holds what is the same for every V3 pool: who the Bulla DAO is,
///         where the protocol's fees are paid, the protocol's fee on invoices and its share of
///         pool fees, and the DAO's allowlists. Invariants: docs/v3/invariants.md (SOL-17,
///         INV-23, ACL-10, ACL-13, ACL-22).
/// @dev A pool stores the registry's address once, on PoolCore (`IPoolCore.registry()`, immutable),
///      and stores none of these values itself. A pool contract reads a value in the call that
///      uses it, so a change made here applies to every pool from its next call, with no step
///      per pool. V2.2 copied the DAO address and the protocol fee into every pool.
///
///      Limits. A pool does not rely on the registry for the size of a fee: the caps are
///      constants compiled into the pool contracts (`ProtocolLimits`), and a pool applies the
///      lower of the registry's value and the cap. The registry can therefore never make a pool
///      charge more than the cap, whatever it returns.
///
///      This is the read side, which is what the pool contracts depend on. The setters (Bulla DAO
///      only), their events and the factory's use of the registry are defined with its
///      implementation (DEV-3257). The views must not revert: a pool call that reads one would
///      revert with it.
interface IProtocolRegistry {
    /// @notice The Bulla DAO multisig. Every V3 contract authorizes a "DAO" call against this
    ///         address, read at the moment of the call.
    function bullaDao() external view returns (address);

    /// @notice Where the protocol's fees are paid: the payee of the pool role
    ///         `Payees.PROTOCOL_FEE` in every pool's fee escrow. A new recipient also receives
    ///         what the previous one had not claimed. While it is zero, the balances stay in the
    ///         escrows.
    function protocolFeeRecipient() external view returns (address);

    /// @notice The protocol's fee on a funded invoice, as an annual rate in bps of the invoice's
    ///         value. A credit module reads it in the funding call and charges it for the time
    ///         from funding to the due date (`IInvoiceFactoringModule`, "Protocol fee"). A pool
    ///         applies at most `ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS`.
    function protocolFeeAprBps() external view returns (uint16);

    /// @notice The protocol's share of every tranche entry and exit fee, in bps of the fee. A
    ///         pool applies at most `ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS`.
    function protocolTrancheFeeShareBps() external view returns (uint16);

    /// @notice The protocol's share of every idle performance fee, in bps of the fee. A pool
    ///         applies at most `ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS`.
    function protocolPerformanceFeeShareBps() external view returns (uint16);

    /// @notice Whether the DAO allows clones of `implementation` as credit modules. Checked by
    ///         `IPoolCore.proposeCreditModule`.
    function isCreditModuleImplementationAllowed(address implementation) external view returns (bool);

    /// @notice Whether the DAO allows clones of `implementation` as idle vaults. Checked by
    ///         `IPoolCore.setIdleVault` and when a pool is initialized.
    /// @dev The DAO allows the code of an idle vault, not a vault: every pool has its own idle
    ///      vault, a clone of an allowed implementation bound to that pool (`IIdleVault`). For
    ///      each asset that pools use, the DAO therefore allows a cash idle vault
    ///      implementation, for the pools with no idle strategy (`IPoolCore.setIdleVault`).
    function isIdleVaultImplementationAllowed(address implementation) external view returns (bool);
}

/// @notice Hard limits of the pool contracts. Constants: neither the registry nor the creator
///         or owner of a pool can move them.
library ProtocolLimits {
    /// @dev Cap of the protocol fee rate on invoices: 10% a year.
    uint16 internal constant MAX_PROTOCOL_FEE_APR_BPS = 1_000;
    /// @dev Cap of the protocol's share of a tranche fee or of an idle performance fee: the
    ///      whole fee.
    uint16 internal constant MAX_PROTOCOL_FEE_SHARE_BPS = 10_000;
    /// @dev Floor of a pool's `IPoolCore.ImmutableBounds.changeDelay`: no pool gives its
    ///      investors less than 3 days to see a proposed change.
    uint64 internal constant MIN_CHANGE_DELAY = 3 days;
}
