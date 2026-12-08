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
///      At most one distributor per pool, fixed at creation, serving both TrancheVaults as their
///      `rewardHook`. The Senior / Junior split is computed by PoolCore with WaterfallMath and
///      passed in; the distributor does not compute it.
interface IRewardDistributor is IRewardHook {
    /// @notice Tells the distributor that PoolCore has just handed over realized interest.
    ///         PoolCore only.
    /// @dev PoolCore transfers `seniorAmount + juniorAmount` of `interestToken()` to this contract
    ///      before calling, in the same call. It pushes the tokens: PoolCore never grants the
    ///      distributor an allowance. `juniorAmount` is zero in a single-tranche pool.
    /// @param seniorAmount Interest for the holders of Senior shares.
    /// @param juniorAmount Interest for the holders of Junior shares.
    function notifyReward(uint256 seniorAmount, uint256 juniorAmount) external;

    /// @notice The pool's PoolCore. Immutable.
    function poolCore() external view returns (address);

    /// @notice Token rewards are paid in. Immutable. It is the pool's `IPoolCore.interestToken()`.
    function interestToken() external view returns (address);
}
