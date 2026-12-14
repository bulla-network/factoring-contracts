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
///      That is the only standing allowance a module grants on the asset, and PoolCore pulls
///      only from the module that is calling it. The charge of a fill (below) goes to the
///      pool's demand book, which the module approves inside `fillDemand` for exactly that
///      charge.
///
///      A module whose borrowers can wait for capital posts a funding demand
///      (`IDemandBook.postDemand`) and cancels it (`IDemandBook.cancelDemand`) on the pool's demand
///      book (`IPoolCore.demandBook`). The demand book calls a credit module in one case only:
///      `fillDemand`, for a demand that module posted, and asks it `previewFillDemand` first.
///      PoolCore never calls a credit module: it only reads the views below.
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

    /// @notice Funds the position behind demand `demandId`, which this module posted with
    ///         `IDemandBook.postDemand`. The pool's demand book only, inside the fill of that demand
    ///         (`Unauthorized(caller, PoolRoles.DEMAND_BOOK)` otherwise).
    /// @dev The module funds its borrower as in a direct funding, on the terms and at the
    ///      prices of this call. It draws with `IPoolCore.drawCapital`, more than zero, at
    ///      most the demand's `amount` in total and exactly what `previewFillDemand` answered
    ///      (in a deposit or a switch), pays the borrower `charge` less than a direct
    ///      funding would, and approves the demand book for exactly `charge` assets, which the
    ///      book pulls when the call returns. It reverts when it cannot do all of this. The
    ///      demand book calls it only after
    ///      `previewFillDemand` answered that the funding would go through, so a revert here
    ///      reverts the deposit or the switch that triggered the fill; in
    ///      `IPoolCore.processDemands` it removes the demand instead.
    ///      A module that posts no demand reverts.
    /// @param demandId The demand.
    /// @param charge Assets the demand book pulls from the module after the call: the cover the
    ///        borrower pays the investor whose deposit or switch made the fill possible, plus
    ///        the demand's fill fee. Can be 0.
    function fillDemand(uint256 demandId, uint256 charge) external;

    /// @notice What `fillDemand(demandId, charge)` would draw if the demand book called it now: the
    ///         amount, or 0 when the call would revert. Changes nothing.
    /// @dev The demand book asks it when it plans the fills of a deposit or a switch, before the
    ///      first of them, and in their previews (`IDemandBook.previewCoverShares`). On an
    ///      answer of 0 it removes the demand without calling `fillDemand`; on any other
    ///      answer it makes the fill, and a fill that then fails, or draws another amount,
    ///      reverts the deposit. The answer must therefore be what the fill would do: a
    ///      module that answers yes to a funding that fails blocks the deposits that reach
    ///      its demand. The module answers from the checks its fill makes, on the
    ///      state of this call, and takes PoolCore's checks on the draw as passed. The demand
    ///      book gives the call the demand's `fillGas` and reads a revert as 0. A module that
    ///      posts no demand returns 0.
    /// @param demandId The demand.
    /// @param charge What the demand book would pull after the fill, as in `fillDemand`.
    /// @return drawn Assets the fill would draw: more than zero and at most the demand's
    ///         `amount`. 0: the fill would fail.
    function previewFillDemand(uint256 demandId, uint256 charge) external view returns (uint256 drawn);
}
