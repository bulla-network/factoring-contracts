// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IFactoringLens
/// @notice Read-only views over a V3 pool that no contract of the pool needs: figures computed
///         from the public views of PoolCore, the settings, the queue and the vaults, for
///         borrowers, front ends and the subgraph. One lens serves every pool: each view takes
///         the pool's PoolCore address.
/// @dev The lens holds no state and no asset and is called by no contract of a pool, so
///      replacing it changes no pool. A view is here, and not on PoolCore, when PoolCore never
///      reads it in a state-changing call; that keeps PoolCore under the contract size limit.
///      `drawnCapital()` below is `IPoolCore.drawnCapital()` of `pool`.
///
///      This interface states the two projections the notice guarantee is written against
///      (invariants NTC-24 and NTC-25). The lens's other views are convenience reads with no
///      invariant of their own and are specified with the lens.
interface IFactoringLens {
    /// @notice Lower bound on tranche capital that will still be in pool `pool` at `targetTimestamp`:
    ///         total tranche capital minus the current value of every redemption request maturing on
    ///         or before `targetTimestamp` (plan section 4.3). A request to switch tranche is not
    ///         counted: it takes no capital out of the pool.
    /// @dev A request submitted from now on cannot mature before the queue's `noticeHorizon()`,
    ///      so for `targetTimestamp < noticeHorizon()` the figure can only be raised by later calls
    ///      (cancellations), never lowered by new requests. The comparison is strict: a request
    ///      made now may mature exactly at the horizon. Losses can still lower it.
    function projectedAvailableCapital(address pool, uint64 targetTimestamp) external view returns (uint256);

    /// @notice Lower bound on what the credit modules of pool `pool` together can still draw and
    ///         have outstanding at `targetTimestamp`, in assets. It is the smaller of two figures,
    ///         floored at zero:
    ///         - capital: `projectedAvailableCapital(pool, targetTimestamp) - drawnCapital()`;
    ///         - Junior cover: `juniorCapitalAt * 10_000 / minJuniorRatioAt - drawnCapital()`,
    ///           where `juniorCapitalAt` is Junior capital minus the current value of every
    ///           Junior request, to redeem or to switch to Senior, maturing on or before
    ///           `targetTimestamp`, and
    ///           `minJuniorRatioAt` is `IPoolSettings.minJuniorRatioBps`, or the pending raise when it is
    ///           applicable on or before `targetTimestamp`. No limit when `minJuniorRatioAt` is 0.
    /// @dev What a borrower can rely on (invariant NTC-24): for a `targetTimestamp` before the
    ///      queue's `noticeHorizon()`, nothing lowers this figure except a draw and a loss. An
    ///      investor who wants out, a transfer of shares, a switch of tranche and every change
    ///      the owner can make take effect at the horizon or later. A borrower who reads the
    ///      figure today for a date inside the horizon knows what the pool can still lend it by
    ///      then, short of a loss.
    ///
    ///      Two limits. It is a figure about capital, not about cash: it says the capital stays
    ///      in the pool, not that the idle vault will let PoolCore withdraw it on that day
    ///      (`IPoolCore.availableLiquidity`). And a draw is still subject to the liquidity check of
    ///      `IPoolCore.drawCapital`, which holds cash back for the requests that have already matured.
    function projectedDrawCapacity(address pool, uint64 targetTimestamp) external view returns (uint256);
}
