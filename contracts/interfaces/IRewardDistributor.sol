// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IRewardHook} from "./IRewardHook.sol";
import {IV3Errors} from "./IV3Errors.sol";

/// @title IRewardDistributor
/// @notice Optional module of a pool that pays interest out: receives realized interest from PoolCore and
///         streams it to the holders of each tranche's shares, claimable at any time with no notice.
///         Plan section 5. Invariants: docs/v3/invariants.md.
/// @dev At most one distributor per pool, serving both TrancheVaults as their `rewardHook`.
///      Accounting is a Synthetix-style accumulator per vault in RAY (1e27) precision: a notified
///      amount is released linearly over `streamDuration`. Rewards accrue to share owners by
///      `balanceOf`, which includes shares locked for redemption.
///
///      The Senior / Junior split is computed by PoolCore with WaterfallMath and passed in;
///      the distributor does not compute it. PROVISIONAL(G12): the plan's module map has the
///      distributor doing the split, plan section 5 has PoolCore doing it; PoolCore does it.
///
///      PROVISIONAL(G23): the plan's optional deposit warmup has no interface here; if DEV-3254
///      builds it, it adds its setter and event through an interface PR.
interface IRewardDistributor is IRewardHook, IV3Errors {
    // ------------------------------------------------------------------
    // Errors (generic errors: IV3Errors)
    // ------------------------------------------------------------------

    /// @notice `claimFor` was called while the pool owner has auto-compounding switched off.
    error AutoCompoundDisabled();

    /// @notice The address is not one of the pool's TrancheVaults.
    error UnknownVault(address vault);

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice PoolCore handed over realized interest for streaming.
    /// @param periodFinish When the stream that now includes these amounts ends.
    event RewardNotified(uint256 seniorAmount, uint256 juniorAmount, uint64 periodFinish);

    /// @notice Rewards were paid out. One event per claim is one dividend ledger entry (plan section 5).
    /// @param user Account whose rewards were claimed.
    /// @param token The interest token.
    /// @param amount Amount paid.
    /// @param timestamp Block timestamp of the claim.
    /// @param receiver Address the amount was sent to.
    event RewardClaimed(
        address indexed user, address indexed token, uint256 amount, uint256 timestamp, address indexed receiver
    );

    event StreamDurationChanged(uint64 oldDuration, uint64 newDuration);
    event AutoCompoundAllowedChanged(bool allowed);
    event CompounderSet(address indexed compounder, bool allowed);

    // ------------------------------------------------------------------
    // PoolCore calls
    // ------------------------------------------------------------------

    /// @notice Starts or extends the reward streams. PoolCore only.
    /// @dev PoolCore transfers `seniorAmount + juniorAmount` of `interestToken()` to this contract
    ///      before calling. Each amount joins the unstreamed remainder of its vault's stream and the
    ///      total is released linearly over `streamDuration()` from now.
    function notifyReward(uint256 seniorAmount, uint256 juniorAmount) external;

    // ------------------------------------------------------------------
    // Claims
    // ------------------------------------------------------------------

    /// @notice Pays everything the caller has earned on both vaults to `receiver`.
    /// @dev The caller is the share owner, so `receiver` is unrestricted. Returns 0 without
    ///      reverting when nothing is earned. A feeder vault calls `claim(address(this))` and reads
    ///      the return value as its reward delta (plan section 6A).
    /// @return amount Interest tokens paid.
    function claim(address receiver) external returns (uint256 amount);

    /// @notice Pays what `account` has earned on `vault` to `receiver`, on `account`'s behalf.
    /// @dev Reverts `AutoCompoundDisabled` unless `autoCompoundAllowed()`. The caller must be a
    ///      compounder the pool owner allowlisted (`Unauthorized(caller, RewardRoles.COMPOUNDER)`) and an
    ///      operator of `account` on `vault` (`Unauthorized(caller, VaultRoles.CONTROLLER_OR_OPERATOR)`).
    ///      `receiver` must be `account` or one of `account`'s payout sinks on `vault`
    ///      (`ReceiverNotAllowed`), so a compounder can never send an account's rewards elsewhere
    ///      (plan section 11.1).
    /// @return amount Interest tokens paid.
    function claimFor(address vault, address account, address receiver) external returns (uint256 amount);

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice The pool's PoolCore. Immutable.
    function poolCore() external view returns (address);

    /// @notice Token rewards are paid in. Immutable.
    function interestToken() external view returns (address);

    /// @notice Rewards `account` could claim now from its shares of `vault`.
    function earned(address vault, address account) external view returns (uint256);

    /// @notice Accumulated reward per share of `vault`, in RAY, up to now.
    function rewardPerShare(address vault) external view returns (uint256);

    /// @notice Interest tokens released per second to holders of `vault`, in RAY.
    function rewardRate(address vault) external view returns (uint256);

    /// @notice When `vault`'s current stream ends.
    function periodFinish(address vault) external view returns (uint64);

    /// @notice Interest tokens already released to holders and not yet claimed, over both vaults.
    function totalAccruedUnclaimed() external view returns (uint256);

    /// @notice Interest tokens notified and not yet released, over both vaults.
    function totalUnstreamed() external view returns (uint256);

    /// @notice Length of a reward stream, in seconds.
    function streamDuration() external view returns (uint64);

    /// @notice Immutable bounds of `streamDuration`.
    function streamDurationBounds() external view returns (uint64 minStreamDuration, uint64 maxStreamDuration);

    /// @notice Whether `claimFor` is enabled.
    function autoCompoundAllowed() external view returns (bool);

    /// @notice Whether the pool owner allowlisted `compounder` to call `claimFor`.
    function isCompounder(address compounder) external view returns (bool);

    // ------------------------------------------------------------------
    // Configuration (pool owner)
    // ------------------------------------------------------------------

    /// @notice Sets the stream length for later notifications. Bounded by `streamDurationBounds`
    ///         (`ParameterOutOfBounds`).
    function setStreamDuration(uint64 newDuration) external;

    /// @notice Switches `claimFor` on or off.
    function setAutoCompoundAllowed(bool allowed) external;

    /// @notice Allowlists or removes a compounder.
    function setCompounder(address compounder, bool allowed) external;
}

/// @notice Role ids the distributor names in `IV3Errors.Unauthorized`.
library RewardRoles {
    /// @dev An auto-compounder the pool owner allowlisted on the distributor.
    bytes32 internal constant COMPOUNDER = "COMPOUNDER";
}
