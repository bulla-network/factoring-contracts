// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title ICreditModule
/// @notice What PoolCore requires of a module that lends pool capital. V3.0 ships
///         `InvoiceFactoringModule`; `TapCreditModule` follows in V3.1. Plan section 3.
/// @dev A credit module moves capital only through three PoolCore calls, each of which PoolCore
///      authorizes against its module registry:
///
///        poolCore.drawCapital(principal, expectedMaturity)
///        poolCore.returnCapital(drawnClosed, principalReturned, interestToken, realizedInterest)
///        poolCore.recoverLoss(recoveredAssets)
///
///      A loss is not a call: it is the part of `drawnClosed` that `returnCapital` does not
///      return, computed by PoolCore.
///
///      The module approves PoolCore to pull the tokens for `returnCapital` and `recoverLoss`:
///      PoolCore books exactly what it pulls and does not rely on what a module says it sent.
///      That is the only standing allowance a module grants on the asset, and PoolCore pulls only
///      from the module that is calling it.
///      PoolCore never calls a credit module to move tokens; it only reads the two views below.
///      A module owns its own borrower-side state, fees, underwriter and compliance checks.
interface ICreditModule {
    /// @notice The PoolCore this module lends from. Immutable. `IPoolCore.proposeCreditModule`
    ///         requires it to be the calling PoolCore.
    function poolCore() external view returns (address);

    /// @notice Interest accrued on the module's active positions and not yet realized, in units of
    ///         the pool asset. PoolCore adds it to the deposit price only when the pool has no reward
    ///         distributor.
    /// @dev Must be O(1): `previewDeposit` reads it on every deposit.
    function accruedProfits() external view returns (uint256);

    /// @notice Assets this module has drawn from PoolCore and not yet returned or written off.
    /// @dev Must equal `IPoolCore.drawnCapitalOf(address(this))` at all times (invariants INV-1,
    ///      V31-6). What part of it is with borrowers and what part the module holds back is the
    ///      module's own business; `IInvoiceFactoringModule` reports it as `deployedCapital` and
    ///      `withheldFees`.
    function drawnCapital() external view returns (uint256);
}
