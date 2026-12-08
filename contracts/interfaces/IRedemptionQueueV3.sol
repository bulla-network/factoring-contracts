// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IV3Errors} from "./IV3Errors.sol";
import {Tranche} from "./V3Types.sol";

/// @title IRedemptionQueueV3
/// @notice Redemption queue of a V3 pool: records requests, decides when and in what order they
///         settle, and tracks which are claimable. Implementation #1 is `NoticeFifoQueue` (notice
///         period, daily maturity buckets, FIFO within a day); `EpochQueue` is planned for V3.1.
///         Plan section 4. Invariants: docs/v3/invariants.md.
/// @dev Named `IRedemptionQueueV3` because the V2.2 `IRedemptionQueue` in `IRedemptionQueue.sol`
///      still compiles on `main` until the carve (DEV-3250) removes the V2.2 queue. The carve then
///      renames this file and type to `IRedemptionQueue`, the name the plan uses.
///
///      One queue per pool, shared by both tranches; request ids are unique per pool. The queue
///      holds no shares and no assets: shares stay locked in the owner's balance on the TrancheVault,
///      and settled proceeds are ring-fenced on PoolCore as `pendingClaims[requestId]`. Its mutating
///      functions are called only by the pool's TrancheVaults and PoolCore; investors go through
///      the vault. PROVISIONAL(G10): the plan sketches `claim` and `cancelRedeemRequest` on the
///      queue without saying who calls them; routing them through the vault keeps operator
///      approvals and compliance checks in one place.
interface IRedemptionQueueV3 is IV3Errors {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice One redemption request.
    /// @param owner Account whose shares are locked.
    /// @param controller Account that may cancel and claim.
    /// @param tranche Tranche of the vault the request came from.
    /// @param submittedAt Block timestamp of the request.
    /// @param matureAt Earliest timestamp at which the request may settle: a day boundary,
    ///        unless the request had no wait. Never changes.
    /// @param pendingShares Shares still locked and unsettled.
    /// @param settledShares Shares settled whose proceeds have not been claimed.
    struct RedeemRequestInfo {
        address owner;
        address controller;
        Tranche tranche;
        uint64 submittedAt;
        uint64 matureAt;
        uint256 pendingShares;
        uint256 settledShares;
    }

    /// @notice Why a redemption request was cancelled; carried by `RedeemRequestCancelled`.
    enum CancelReason {
        BY_CONTROLLER, // the controller or its operator called `cancelRedeemRequest`
        REDEEM_PERMISSION_REVOKED // the owner failed `redeemPermissions` when the request came up for settlement
    }

    // ------------------------------------------------------------------
    // Errors (generic errors: IV3Errors)
    // ------------------------------------------------------------------

    /// @notice The redemption request does not exist, or belongs to the other vault.
    error RequestNotFound(uint256 requestId);

    /// @notice Nothing is claimable on this request although it has matured: it is not settled yet,
    ///         or its proceeds were already claimed.
    error NothingToClaim(uint256 requestId);

    /// @notice Nothing is claimable on this request because it has not matured.
    error NoticeNotMatured(uint256 requestId, uint64 matureAt, uint64 nowTs);

    /// @notice `minDelay` is longer than `maxUnlockHorizon`.
    /// @dev The queue rejects the request rather than silently shortening a lockup the caller
    ///      asked for.
    error UnlockHorizonExceeded(uint64 minDelay, uint64 maxUnlockHorizon);

    /// @notice The request has no unsettled shares left to cancel.
    error NothingToCancel(uint256 requestId);

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice A request was recorded. Pairs with the vault's ERC-7540 `RedeemRequest`.
    event RedeemRequestQueued(
        uint256 indexed requestId,
        Tranche indexed tranche,
        address indexed owner,
        address controller,
        uint256 shares,
        uint64 submittedAt,
        uint64 matureAt
    );

    /// @notice The unsettled part of a request was cancelled and its shares unlocked.
    event RedeemRequestCancelled(uint256 indexed requestId, CancelReason indexed reason, uint256 sharesUnlocked);

    /// @notice A request has no unsettled shares and no unclaimed proceeds left; it is no longer in
    ///         its owner's active set.
    event RedeemRequestClosed(uint256 indexed requestId);

    /// @notice The notice period for new requests changed. Existing requests keep their `matureAt`.
    event NoticePeriodChanged(uint64 oldNoticePeriod, uint64 newNoticePeriod);

    /// @notice The owner proposed `newNoticePeriod`, applicable from `applicableAt`.
    ///         `applicableAt == 0` means the pending change was dropped.
    event NoticePeriodChangeProposed(uint64 newNoticePeriod, uint64 applicableAt);

    // ------------------------------------------------------------------
    // TrancheVault calls
    // ------------------------------------------------------------------

    /// @notice Records a redemption request. TrancheVault only; the tranche is the caller's.
    /// @dev The vault has already authorized the caller and locked `shares` in `owner`'s balance.
    ///      Reverts `UnlockHorizonExceeded` when `minDelay > maxUnlockHorizon()`.
    ///
    ///      Maturity. The request waits `max(noticePeriod(), minDelay)` seconds.
    ///      - A zero wait gives `matureAt = block.timestamp`: the request can settle at once.
    ///      - Otherwise `matureAt` is `block.timestamp` plus the wait, rounded UP to the next
    ///        day boundary (a multiple of `1 days`; unchanged when it already is one). A request
    ///        therefore never settles before its whole wait has elapsed, and it can settle up
    ///        to one day later than that. With a 30-day notice period, a request made on day 0
    ///        at 12:00 matures on day 31 at 00:00, not on day 30 at 00:00.
    ///      Adds the request to `owner`'s active set and to the bucket of day `matureAt / 1 days`,
    ///      so every request of a bucket that had a wait matures at the same instant.
    /// @return requestId New request id; unique per pool, never zero.
    /// @return matureAt The request's maturity.
    function requestRedeem(address owner, address controller, uint256 shares, uint64 minDelay)
        external
        returns (uint256 requestId, uint64 matureAt);

    /// @notice Cancels the unsettled part of a request. Only the TrancheVault the request came from.
    /// @dev The vault has already checked that its caller is the controller or the controller's
    ///      operator, and unlocks the returned shares. Reverts `RequestNotFound` for an unknown id
    ///      or a request of the other vault, and `NothingToCancel` when no shares are unsettled.
    /// @return owner The request's owner.
    /// @return sharesUnlocked Shares the vault must release from `lockedShares[owner]`.
    function cancelRedeemRequest(uint256 requestId) external returns (address owner, uint256 sharesUnlocked);

    /// @notice Claims a request's settled proceeds to `receiver`. Only the TrancheVault the request
    ///         came from.
    /// @dev The vault has already checked the caller, the receiver rule and redeem permissions.
    ///      Calls `IPoolCore.payClaim(requestId, receiver)`, zeroes `settledShares`, and closes the
    ///      request if nothing is left pending. When nothing is settled, reverts `NoticeNotMatured`
    ///      before maturity and `NothingToClaim` after.
    /// @return assets Assets PoolCore transferred to `receiver`.
    function claim(uint256 requestId, address receiver) external returns (uint256 assets);

    // ------------------------------------------------------------------
    // PoolCore calls
    // ------------------------------------------------------------------

    /// @notice Settles matured requests in the queue's order. PoolCore only.
    /// @dev For each request it selects, the queue calls `IPoolCore.settleRequest`, which burns the
    ///      shares and credits the pull claim. The queue never settles a request before its
    ///      `matureAt`, never commits more than `maxAssetsAvailable` in total, and visits at most
    ///      `maxRequests` requests. A request PoolCore settles only in part stays queued with the
    ///      remainder and keeps its place, as V2.2; a request whose owner PoolCore reports as
    ///      blocked is cancelled with reason `REDEEM_PERMISSION_REVOKED`. Returns (0, 0)
    ///      when nothing is due (plan section 11.5).
    ///
    ///      Order is the implementation's. `NoticeFifoQueue`: matured day buckets oldest first,
    ///      FIFO within a day, Senior requests before Junior requests. Requests settle by day:
    ///      `matureAt` is the start of the request's day (see `requestRedeem`), so the day bucket
    ///      and the maturity agree.
    /// @param maxAssetsAvailable Liquidity PoolCore can commit to this pass.
    /// @param maxRequests Most requests to visit.
    /// @return assetsSettled Assets moved into pull claims.
    /// @return sharesBurned Shares taken out of requests and burned.
    function settleMatured(uint256 maxAssetsAvailable, uint256 maxRequests)
        external
        returns (uint256 assetsSettled, uint256 sharesBurned);

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice The pool's PoolCore. Immutable.
    function poolCore() external view returns (address);

    /// @notice Notice period applied to new requests, in seconds.
    function noticePeriod() external view returns (uint64);

    /// @notice The notice horizon: no request submitted in this block or later can mature before
    ///         this timestamp. Capital that has not asked to leave stays in the pool at least
    ///         until then.
    /// @dev `block.timestamp + noticePeriod()`. While a change of the notice period is pending,
    ///      the smaller of that and `max(applicableAt, block.timestamp) + newNoticePeriod`, the
    ///      earliest maturity a request could have under the pending value. A pending change
    ///      is applicable only after the horizon as it stood at the proposal, so proposing or
    ///      applying one never moves the horizon backwards (invariant NTC-25).
    function noticeHorizon() external view returns (uint64);

    /// @notice A change of the notice period that is waiting for its delay. `applicableAt == 0`
    ///         when there is none.
    function pendingNoticePeriod() external view returns (uint64 newNoticePeriod, uint64 applicableAt);

    /// @notice Upper bound of `noticePeriod`. Immutable; equals PoolCore's `maxNoticePeriod`.
    function maxNoticePeriod() external view returns (uint64);

    /// @notice Longest `minDelay` a caller may ask for, in seconds. Immutable.
    function maxUnlockHorizon() external view returns (uint64);

    /// @notice A request by id. Reverts `RequestNotFound` for an id never issued; a closed request
    ///         returns its last state with zero `pendingShares` and `settledShares`.
    function getRequest(uint256 requestId) external view returns (RedeemRequestInfo memory);

    /// @notice Number of active requests of `owner`: those with unsettled shares or unclaimed proceeds.
    function activeRequestCount(address owner) external view returns (uint256);

    /// @notice A page of `owner`'s active request ids (plan section 11.2). Order is not stable
    ///         across calls that add or remove requests.
    function activeRequestIds(address owner, uint256 offset, uint256 limit)
        external
        view
        returns (uint256[] memory requestIds);

    /// @notice Unsettled shares of `tranche` maturing on or before `targetTimestamp`, including
    ///         matured requests not yet settled.
    function pendingSharesMaturingBy(Tranche tranche, uint64 targetTimestamp) external view returns (uint256 shares);

    /// @notice Unsettled shares of `tranche` in the bucket of `day` (unix timestamp / 1 days).
    function scheduledSharesByDay(Tranche tranche, uint256 day) external view returns (uint256 shares);

    /// @notice All unsettled shares of `tranche`. Equals the vault's `totalLockedShares`.
    function totalPendingShares(Tranche tranche) external view returns (uint256 shares);

    /// @notice Earliest day holding an unsettled request of either tranche, or 0 when the queue is empty.
    function nextMaturityDay() external view returns (uint256 day);

    // ------------------------------------------------------------------
    // Configuration
    // ------------------------------------------------------------------

    /// @notice Proposes a notice period for new requests. Pool owner only. Bounded by
    ///         `maxNoticePeriod` (`ParameterOutOfBounds`). Never changes an existing request.
    /// @dev A change never applies at once, in either direction: a longer notice period locks
    ///      investors in for longer, and a shorter one lets capital leave sooner than borrowers
    ///      were told (invariants NTC-24, NTC-25). It can be applied with `applyNoticePeriod`
    ///      once 3 days plus the current `noticePeriod` have elapsed. A new proposal replaces the
    ///      pending one and starts the delay again; proposing the current value drops the pending
    ///      change.
    ///
    ///      One exception: in a closed pool (`IPoolCore.closed`) a value below the current one
    ///      applies in this call. Nothing can be drawn from a closed pool, so no borrower is
    ///      relying on the notice period, and its investors should be able to leave.
    function proposeNoticePeriod(uint64 newNoticePeriod) external;

    /// @notice Applies the pending notice period. Callable by anyone once its delay has elapsed
    ///         (`ChangeTimelocked` before, `NoPendingChange` if there is none).
    function applyNoticePeriod() external;
}
