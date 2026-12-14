// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IRewardHook} from "./IRewardHook.sol";

/// @title IRewardDistributor
/// @notice What PoolCore and the TrancheVaults need from a reward distributor: the optional module
///         of a pool that pays realized interest out to share holders instead of adding it to
///         tranche capital. Plan section 5. Invariants: docs/v3/invariants.md, group 4.
/// @dev This is the boundary only. The pool touches a distributor in two places: a TrancheVault
///      calls `IRewardHook.onShareBalanceChanged` before every share balance change, and PoolCore
///      transfers realized interest to it and calls `notifyReward`. How a distributor releases
///      rewards over time, how holders claim them and what its owner can configure are not part
///      of the V3.0 spec; DEV-3254 defines them with the implementation.
///
///      One rule on what a distributor pays is part of the V3.0 spec (invariant RWD-12),
///      because the pool's deposit price relies on it. With a distributor, the deposit price
///      leaves accrued interest out, so a deposit made the day before an invoice is paid would
///      otherwise collect interest that accrued over the invoice's whole life. The
///      distributor must hold a new holder's rewards back by its share of the interest that
///      had accrued on its tranche when its shares were minted
///      (`IPoolCore.trancheAccruedInterest`, read in the hook call that precedes the mint), in
///      proportion to the shares. Each holder is then paid, in rewards, what the same deposit
///      would have gained in a pool without a distributor, where the deposit price charges
///      for that interest. DEV-3254 designs how, and must cover two cases:
///      - accrued interest that is never realized, as on an impaired invoice, is not held
///        against the holder;
///      - a holder arriving by a tranche switch is credited the accrued interest it leaves
///        behind in the tranche it came from. The distributor may need more from PoolCore
///        for this than the boundary gives it today.
///
///      At most one distributor per pool, fixed at creation, serving both TrancheVaults as their
///      `rewardHook`. The Senior / Junior split is computed by PoolCore with WaterfallMath and
///      passed in; the distributor does not compute it.
interface IRewardDistributor is IRewardHook {
    /// @notice Tells the distributor that PoolCore has just handed over realized interest.
    ///         PoolCore only.
    /// @dev PoolCore transfers `seniorAmount + juniorAmount` of `interestToken()` to this contract
    ///      before calling, in the same call. It pushes the tokens: PoolCore never grants the
    ///      distributor an allowance. `seniorAmount` is zero in a single-tranche pool.
    /// @param seniorAmount Interest for the holders of Senior shares. While Senior has an
    ///        unrecovered loss it includes what Junior would have received
    ///        (`IPoolCore.returnCapital`, "Senior's loss before Junior's interest").
    /// @param juniorAmount Interest for the holders of Junior shares.
    function notifyReward(uint256 seniorAmount, uint256 juniorAmount) external;

    /// @notice The pool's PoolCore. Immutable.
    function poolCore() external view returns (address);

    /// @notice Token rewards are paid in. Immutable. It is the pool's `IPoolCore.interestToken()`.
    function interestToken() external view returns (address);
}
