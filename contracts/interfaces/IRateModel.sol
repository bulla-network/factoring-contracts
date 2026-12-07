// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IRateModel
/// @notice Borrow-rate quote read by credit modules. V3.0 ships `FixedSpreadRateModel`
///         (`min(r_aave + spreadBps, R_cap)`); V3.1 swaps in `AdaptiveSpreadRateModel` with no
///         PoolCore change. Plan sections 3 and 7C.
/// @dev A rate model is stateless with respect to the pool: it reads what it needs from `pool`
///      (`IPoolCore`: tranche capital, deployed principal, `minJuniorRatioBps`, and the queue's
///      `pendingSharesMaturingBy`). The credit module clamps the result to its own immutable
///      `[minRateBps, maxRateBps]` before use (plan section 10), so a faulty model cannot price
///      outside that range.
///
///      PROVISIONAL(G13): the plan does not say how the quote binds an invoice approval; until
///      DEV-3256 settles it, `IPoolCore.rateModel == address(0)` means the underwriter sets the rate
///      as in V2.2 (required by the V2-equivalence configuration).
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
