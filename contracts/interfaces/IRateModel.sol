// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IRateModel
/// @notice Borrow-rate quote read by credit modules. V3.0 ships `FixedSpreadRateModel`
///         (`min(r_aave + spreadBps, R_cap)`); V3.1 swaps in `AdaptiveSpreadRateModel` with no
///         PoolCore change. Plan sections 3 and 7C.
/// @dev A rate model is stateless with respect to the pool: it reads what it needs from `pool`
///      (`IPoolCore`: tranche capital, drawn capital, `minJuniorRatioBps`, the queue's
///      `pendingSharesMaturingBy`, and `openDemand`, which is what borrowers are waiting for
///      beyond what the pool can lend: utilization alone stops at 100%). The credit module
///      clamps the result to its own immutable `[minRateBps, maxRateBps]` before use (plan
///      section 10), so a faulty model cannot price outside that range.
///
///      How a quote binds a loan is the credit module's rule. For invoices
///      (`IInvoiceFactoringModule`, "Pricing"): the quote, clamped, read when the invoice is
///      funded, is its interest rate; the underwriter module does not set it and can only add
///      the spread on top. Every pool has a rate model (`IPoolSettings.rateModel()` is never
///      zero). The V2-equivalence configuration uses a test model that returns the rate the
///      V2.2 underwriter passes.
interface IRateModel {
    /// @notice Annualized borrow rate for a draw, in basis points.
    /// @param pool The PoolCore the draw is against.
    /// @param drawAmount Principal of the draw, in assets.
    /// @param tenorSeconds Expected time to repayment.
    /// @return Annualized rate in bps.
    function getBorrowRateBps(address pool, uint256 drawAmount, uint256 tenorSeconds)
        external
        view
        returns (uint16);
}
