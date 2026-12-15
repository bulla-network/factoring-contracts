// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";
import {IRedemptionQueueV3} from "./interfaces/IRedemptionQueueV3.sol";
import {IPoolCore} from "./interfaces/IPoolCore.sol";
import {IPoolSettings} from "./interfaces/IPoolSettings.sol";
import {PoolRoles} from "./interfaces/IV3Errors.sol";
import {Tranche} from "./interfaces/V3Types.sol";

/// @title NoticeFifoQueue
/// @notice Redemption queue #1 of a V3 pool: a notice period, daily maturity buckets, FIFO within
///         a day, Senior before Junior. One per pool, an EIP-1167 clone initialized once.
/// @dev Data layout, per tranche:
///      - a bitmap of days, bit `d` set exactly when the bucket of day `d` holds a request with
///        unsettled shares, with `firstDay` (the lowest set bit) and `lastDay` (an upper bound of
///        the highest set bit) while the tranche has unsettled shares;
///      - per day, a doubly linked FIFO list of the requests with unsettled shares, in id order
///        (requests are appended and ids grow), and its unsettled share total;
///      - for the Junior tranche, a second list per day holding the requests to switch only, so a
///        settlement pass without cash reaches the switches without visiting the redemptions.
///      Per controller, a doubly linked list of its active requests, oldest first; per owner, an
///      unordered array of its active requests. Claimable shares and assets are kept as totals
///      per tranche and controller, so the two claim views are O(1).
///
///      Gas: no state-changing path loops over all requests or all days, except `settleMatured`,
///      which visits at most `maxRequests` requests. Moving from one day to the next scans the
///      bitmap a word (256 days) at a time between `firstDay` and `lastDay`. `claimShares` and
///      `claimAssets` walk the controller's own active requests, oldest first, and stop when the
///      amount is reached.
contract NoticeFifoQueue is IRedemptionQueueV3, Initializable, ReentrancyGuard {
    using SafeCast for uint256;

    // ------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------

    bytes32 private constant NOTICE_PERIOD = "noticePeriod";

    // ------------------------------------------------------------------
    // Storage
    // ------------------------------------------------------------------

    /// @dev A request as stored. `claim` mirrors `IPoolCore.pendingClaims(requestId)`.
    struct Request {
        address owner;
        uint64 submittedAt;
        Tranche tranche;
        bool isSwitch;
        address controller;
        uint64 matureAt;
        uint256 pendingShares;
        uint256 settledShares;
        uint256 claim;
    }

    /// @dev One day bucket of one tranche: a FIFO list of the requests with unsettled shares.
    struct Bucket {
        uint256 head;
        uint256 tail;
        uint256 shares;
    }

    /// @dev The requests to switch of one Junior day bucket, in the same order as in the bucket.
    struct SwitchBucket {
        uint256 head;
        uint256 tail;
        uint256 shares;
    }

    /// @dev Unsettled requests of one tranche.
    struct Book {
        uint256 totalPending;
        uint256 firstDay;
        uint256 lastDay;
        mapping(uint256 => uint256) bitmap;
        mapping(uint256 => Bucket) buckets;
    }

    /// @dev Links of a request in its day bucket, its switch list and its controller's list.
    struct Links {
        uint256 prevInDay;
        uint256 nextInDay;
        uint256 prevSwitch;
        uint256 nextSwitch;
        uint256 prevControlled;
        uint256 nextControlled;
    }

    /// @dev State of one `settleMatured` pass.
    struct Pass {
        uint256 remaining;
        uint256 visits;
        uint256 assetsSettled;
        uint256 sharesBurned;
        uint256 today;
    }

    address private _poolCore;
    uint64 private _noticePeriod;
    uint64 private _maxNoticePeriod;
    uint64 private _maxUnlockHorizon;
    uint64 private _pendingNoticePeriod;
    uint64 private _pendingApplicableAt;
    uint256 private _lastRequestId;

    mapping(uint256 => Request) private _requests;
    mapping(uint256 => Links) private _links;
    Book[2] private _books;
    mapping(uint256 => SwitchBucket) private _switchBuckets;
    uint256 private _totalSwitchPending;

    mapping(address => uint256) private _controlledHead;
    mapping(address => uint256) private _controlledTail;
    mapping(address => uint256) private _controlledCount;

    mapping(address => uint256[]) private _ownerIds;
    /// @dev Position + 1 of a request in its owner's `_ownerIds`; 0 when not active.
    mapping(uint256 => uint256) private _ownerSlot;

    mapping(address => uint256)[2] private _claimableShares;
    mapping(address => uint256)[2] private _claimableAssets;

    // ------------------------------------------------------------------
    // Construction
    // ------------------------------------------------------------------

    constructor() {
        _disableInitializers();
    }

    /// @notice Wires the queue to its pool. Once, on a clone.
    /// @param poolCore_ The pool's PoolCore. Never zero.
    /// @param maxNoticePeriod_ Upper bound of the notice period: the pool's
    ///        `IPoolCore.immutableBounds().maxNoticePeriod`.
    /// @param maxUnlockHorizon_ Longest `minDelay` a request may ask for.
    /// @param noticePeriod_ Initial notice period, at most `maxNoticePeriod_`.
    function initialize(address poolCore_, uint64 maxNoticePeriod_, uint64 maxUnlockHorizon_, uint64 noticePeriod_)
        external
        initializer
    {
        if (poolCore_ == address(0)) revert ZeroAddress();
        if (noticePeriod_ > maxNoticePeriod_) {
            revert ParameterOutOfBounds(NOTICE_PERIOD, noticePeriod_, 0, maxNoticePeriod_);
        }
        _poolCore = poolCore_;
        _maxNoticePeriod = maxNoticePeriod_;
        _maxUnlockHorizon = maxUnlockHorizon_;
        _noticePeriod = noticePeriod_;
    }

    // ------------------------------------------------------------------
    // Access
    // ------------------------------------------------------------------

    /// @dev The tranche of the calling vault; reverts unless the caller is one of the pool's vaults.
    function _callerTranche() private view returns (Tranche) {
        IPoolCore core = IPoolCore(_poolCore);
        if (msg.sender == core.trancheVault(Tranche.JUNIOR)) return Tranche.JUNIOR;
        address senior = core.trancheVault(Tranche.SENIOR);
        if (senior != address(0) && msg.sender == senior) return Tranche.SENIOR;
        revert Unauthorized(msg.sender, PoolRoles.TRANCHE_VAULT);
    }

    /// @dev The request `requestId`, which must exist and belong to the calling vault's tranche.
    function _callerRequest(uint256 requestId) private view returns (Request storage r) {
        Tranche tranche = _callerTranche();
        r = _requests[requestId];
        if (requestId == 0 || requestId > _lastRequestId || r.tranche != tranche) {
            revert RequestNotFound(requestId);
        }
    }

    function _onlyPoolCore() private view {
        if (msg.sender != _poolCore) revert Unauthorized(msg.sender, PoolRoles.POOL_CORE);
    }

    function _onlyOwner() private view {
        address owner_ = IPoolSettings(IPoolCore(_poolCore).settings()).owner();
        if (msg.sender != owner_) revert Unauthorized(msg.sender, PoolRoles.OWNER);
    }

    // ------------------------------------------------------------------
    // TrancheVault calls
    // ------------------------------------------------------------------

    /// @inheritdoc IRedemptionQueueV3
    function requestRedeem(address owner, address controller, uint256 shares, uint64 minDelay)
        external
        nonReentrant
        returns (uint256 requestId, uint64 matureAt)
    {
        return _record(_callerTranche(), owner, controller, shares, minDelay, false);
    }

    /// @inheritdoc IRedemptionQueueV3
    function requestSwitch(address owner, address controller, uint256 shares, uint64 minDelay)
        external
        nonReentrant
        returns (uint256 requestId, uint64 matureAt)
    {
        if (msg.sender != IPoolCore(_poolCore).trancheVault(Tranche.JUNIOR)) {
            revert Unauthorized(msg.sender, PoolRoles.TRANCHE_VAULT);
        }
        return _record(Tranche.JUNIOR, owner, controller, shares, minDelay, true);
    }

    /// @inheritdoc IRedemptionQueueV3
    function cancelRedeemRequest(uint256 requestId)
        external
        nonReentrant
        returns (address owner, uint256 sharesReturned)
    {
        Request storage r = _callerRequest(requestId);
        if (r.pendingShares == 0) revert NothingToCancel(requestId);
        return (r.owner, _cancel(requestId, r));
    }

    /// @inheritdoc IRedemptionQueueV3
    function claim(uint256 requestId, address receiver) external nonReentrant returns (uint256 shares, uint256 assets) {
        Request storage r = _callerRequest(requestId);
        if (receiver == address(0)) revert ZeroAddress();
        shares = r.settledShares;
        if (shares == 0) {
            if (block.timestamp < r.matureAt) revert NoticeNotMatured(requestId, r.matureAt, uint64(block.timestamp));
            revert NothingToClaim(requestId);
        }
        assets = r.claim;
        _take(requestId, r, shares, assets);
        if (assets != 0) IPoolCore(_poolCore).payClaim(requestId, receiver, assets);
    }

    /// @inheritdoc IRedemptionQueueV3
    function claimShares(address controller, address receiver, uint256 shares)
        external
        nonReentrant
        returns (uint256 assets)
    {
        Tranche tranche = _callerTranche();
        uint256 available = _claimableShares[uint8(tranche)][controller];
        if (shares > available) revert ParameterOutOfBounds("shares", shares, 0, available);
        if (shares != 0 && receiver == address(0)) revert ZeroAddress();
        uint256 left = shares;
        uint256 id = _controlledHead[controller];
        while (left != 0 && id != 0) {
            uint256 next = _links[id].nextControlled;
            Request storage r = _requests[id];
            uint256 settled = r.settledShares;
            if (r.tranche == tranche && settled != 0) {
                uint256 take = Math.min(left, settled);
                uint256 pay = take == settled ? r.claim : Math.mulDiv(r.claim, take, settled);
                _take(id, r, take, pay);
                left -= take;
                assets += pay;
                if (pay != 0) IPoolCore(_poolCore).payClaim(id, receiver, pay);
            }
            id = next;
        }
    }

    /// @inheritdoc IRedemptionQueueV3
    function claimAssets(address controller, address receiver, uint256 assets)
        external
        nonReentrant
        returns (uint256 shares)
    {
        Tranche tranche = _callerTranche();
        uint256 available = _claimableAssets[uint8(tranche)][controller];
        if (assets > available) revert ParameterOutOfBounds("assets", assets, 0, available);
        if (assets != 0 && receiver == address(0)) revert ZeroAddress();
        uint256 left = assets;
        uint256 id = _controlledHead[controller];
        while (left != 0 && id != 0) {
            uint256 next = _links[id].nextControlled;
            Request storage r = _requests[id];
            uint256 c = r.claim;
            if (r.tranche == tranche && c != 0) {
                uint256 pay = Math.min(left, c);
                uint256 settled = r.settledShares;
                uint256 used;
                if (pay == c) {
                    used = settled;
                } else {
                    // Rounded up, but one settled share stays with the claim that is left.
                    used = Math.min(Math.mulDiv(settled, pay, c, Math.Rounding.Ceil), settled - 1);
                }
                _take(id, r, used, pay);
                left -= pay;
                shares += used;
                IPoolCore(_poolCore).payClaim(id, receiver, pay);
            }
            id = next;
        }
    }

    // ------------------------------------------------------------------
    // PoolCore calls
    // ------------------------------------------------------------------

    /// @inheritdoc IRedemptionQueueV3
    function settleMatured(uint256 maxAssetsAvailable, uint256 maxRequests)
        external
        nonReentrant
        returns (uint256 assetsSettled, uint256 sharesBurned)
    {
        _onlyPoolCore();
        Pass memory p = Pass({
            remaining: maxAssetsAvailable,
            visits: maxRequests,
            assetsSettled: 0,
            sharesBurned: 0,
            today: block.timestamp / 1 days
        });
        // Senior first: a redemption needs cash, and Senior has no switch requests.
        if (p.remaining != 0) _settleTranche(Tranche.SENIOR, p);
        _settleTranche(Tranche.JUNIOR, p);
        return (p.assetsSettled, p.sharesBurned);
    }

    function _settleTranche(Tranche tranche, Pass memory p) private {
        Book storage book = _books[uint8(tranche)];
        if (book.totalPending == 0) return;
        uint256 day = book.firstDay;
        while (p.visits != 0 && day <= p.today) {
            if (tranche == Tranche.SENIOR) {
                if (p.remaining == 0) return;
                _settleDayAll(Tranche.SENIOR, day, p);
            } else if (p.remaining != 0) {
                uint256 stoppedAt = _settleDayAll(Tranche.JUNIOR, day, p);
                // Cash ran out inside this day: the switches behind need none.
                if (stoppedAt != 0) _settleDaySwitches(day, stoppedAt, p);
            } else {
                _settleDaySwitches(day, 0, p);
            }
            if (book.totalPending == 0) return;
            (bool found, uint256 nextDay) = _nextSetDay(book, day + 1, book.lastDay);
            if (!found) return;
            day = nextDay;
        }
    }

    /// @dev Visits the requests of one day bucket in FIFO order until the visits run out or, for
    ///      Junior, the cash does. Returns the id at which cash ran out, or 0.
    function _settleDayAll(Tranche tranche, uint256 day, Pass memory p) private returns (uint256 stoppedAt) {
        uint256 id = _books[uint8(tranche)].buckets[day].head;
        while (id != 0 && p.visits != 0) {
            uint256 next = _links[id].nextInDay;
            --p.visits;
            _settleOne(id, p);
            if (p.remaining == 0) {
                // Senior stops here; Junior continues with the switches of the day.
                return tranche == Tranche.JUNIOR ? id : 0;
            }
            id = next;
        }
    }

    /// @dev Visits the switch requests of one Junior day bucket with an id above `afterId`.
    function _settleDaySwitches(uint256 day, uint256 afterId, Pass memory p) private {
        uint256 id = _switchBuckets[day].head;
        while (id != 0 && p.visits != 0) {
            uint256 next = _links[id].nextSwitch;
            --p.visits;
            if (id > afterId) _settleOne(id, p);
            id = next;
        }
    }

    function _settleOne(uint256 id, Pass memory p) private {
        Request storage r = _requests[id];
        uint256 shares = r.pendingShares;
        if (r.isSwitch) {
            (uint256 settled,, bool cancelled) = IPoolCore(_poolCore).settleSwitch(id, r.owner, r.controller, shares);
            if (cancelled) {
                _cancel(id, r);
            } else if (settled != 0) {
                _reducePending(id, r, settled);
                _closeIfDone(id, r);
            }
        } else {
            if (p.remaining == 0) return;
            (uint256 settled, uint256 assets) = IPoolCore(_poolCore).settleRequest(id, r.tranche, r.owner, shares);
            if (settled == 0) return;
            _reducePending(id, r, settled);
            r.settledShares += settled;
            r.claim += assets;
            uint8 t = uint8(r.tranche);
            _claimableShares[t][r.controller] += settled;
            _claimableAssets[t][r.controller] += assets;
            p.sharesBurned += settled;
            p.assetsSettled += assets;
            p.remaining = assets >= p.remaining ? 0 : p.remaining - assets;
        }
    }

    // ------------------------------------------------------------------
    // Configuration
    // ------------------------------------------------------------------

    /// @inheritdoc IRedemptionQueueV3
    function proposeNoticePeriod(uint64 newNoticePeriod) external {
        _onlyOwner();
        if (newNoticePeriod > _maxNoticePeriod) {
            revert ParameterOutOfBounds(NOTICE_PERIOD, newNoticePeriod, 0, _maxNoticePeriod);
        }
        uint64 applicableAt;
        if (newNoticePeriod != _noticePeriod) {
            // The pool's one delay for every delayed change, read where it is kept.
            uint64 changeDelay = IPoolCore(_poolCore).immutableBounds().changeDelay;
            applicableAt = uint64(block.timestamp) + changeDelay + _noticePeriod;
        }
        _pendingNoticePeriod = applicableAt == 0 ? 0 : newNoticePeriod;
        _pendingApplicableAt = applicableAt;
        emit NoticePeriodChangeProposed(newNoticePeriod, applicableAt);
    }

    /// @inheritdoc IRedemptionQueueV3
    function applyNoticePeriod() external {
        uint64 applicableAt = _pendingApplicableAt;
        if (applicableAt == 0) revert NoPendingChange(NOTICE_PERIOD);
        if (block.timestamp < applicableAt) {
            revert ChangeTimelocked(NOTICE_PERIOD, applicableAt, uint64(block.timestamp));
        }
        uint64 old = _noticePeriod;
        uint64 next = _pendingNoticePeriod;
        _noticePeriod = next;
        _pendingNoticePeriod = 0;
        _pendingApplicableAt = 0;
        emit NoticePeriodChanged(old, next);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IRedemptionQueueV3
    function poolCore() external view returns (address) {
        return _poolCore;
    }

    /// @inheritdoc IRedemptionQueueV3
    function noticePeriod() external view returns (uint64) {
        return _noticePeriod;
    }

    /// @inheritdoc IRedemptionQueueV3
    function noticeHorizon() external view returns (uint64) {
        uint64 nowTs = uint64(block.timestamp);
        uint64 horizon = nowTs + _noticePeriod;
        uint64 applicableAt = _pendingApplicableAt;
        if (applicableAt != 0) {
            uint64 underPending = (applicableAt > nowTs ? applicableAt : nowTs) + _pendingNoticePeriod;
            if (underPending < horizon) horizon = underPending;
        }
        return horizon;
    }

    /// @inheritdoc IRedemptionQueueV3
    function pendingNoticePeriod() external view returns (uint64 newNoticePeriod, uint64 applicableAt) {
        return (_pendingNoticePeriod, _pendingApplicableAt);
    }

    /// @inheritdoc IRedemptionQueueV3
    function maxNoticePeriod() external view returns (uint64) {
        return _maxNoticePeriod;
    }

    /// @inheritdoc IRedemptionQueueV3
    function maxUnlockHorizon() external view returns (uint64) {
        return _maxUnlockHorizon;
    }

    /// @inheritdoc IRedemptionQueueV3
    function getRequest(uint256 requestId) external view returns (RedeemRequestInfo memory info) {
        if (requestId == 0 || requestId > _lastRequestId) revert RequestNotFound(requestId);
        Request storage r = _requests[requestId];
        info = RedeemRequestInfo({
            owner: r.owner,
            controller: r.controller,
            tranche: r.tranche,
            isSwitch: r.isSwitch,
            submittedAt: r.submittedAt,
            matureAt: r.matureAt,
            pendingShares: r.pendingShares,
            settledShares: r.settledShares
        });
    }

    /// @inheritdoc IRedemptionQueueV3
    function activeRequestCount(address owner) external view returns (uint256) {
        return _ownerIds[owner].length;
    }

    /// @inheritdoc IRedemptionQueueV3
    function controlledRequestCount(address controller) external view returns (uint256) {
        return _controlledCount[controller];
    }

    /// @inheritdoc IRedemptionQueueV3
    /// @dev Walks the controller's list: O(offset + limit).
    function controlledRequestIds(address controller, uint256 offset, uint256 limit)
        external
        view
        returns (uint256[] memory requestIds)
    {
        uint256 count = _controlledCount[controller];
        if (offset >= count) return new uint256[](0);
        uint256 n = Math.min(limit, count - offset);
        requestIds = new uint256[](n);
        uint256 id = _controlledHead[controller];
        for (uint256 i; i < offset; ++i) {
            id = _links[id].nextControlled;
        }
        for (uint256 i; i < n; ++i) {
            requestIds[i] = id;
            id = _links[id].nextControlled;
        }
    }

    /// @inheritdoc IRedemptionQueueV3
    function claimableShares(Tranche tranche, address controller) external view returns (uint256 shares) {
        return _claimableShares[uint8(tranche)][controller];
    }

    /// @inheritdoc IRedemptionQueueV3
    function claimableAssets(Tranche tranche, address controller) external view returns (uint256 assets) {
        return _claimableAssets[uint8(tranche)][controller];
    }

    /// @inheritdoc IRedemptionQueueV3
    /// @dev O(limit).
    function activeRequestIds(address owner, uint256 offset, uint256 limit)
        external
        view
        returns (uint256[] memory requestIds)
    {
        uint256[] storage ids = _ownerIds[owner];
        uint256 count = ids.length;
        if (offset >= count) return new uint256[](0);
        uint256 n = Math.min(limit, count - offset);
        requestIds = new uint256[](n);
        for (uint256 i; i < n; ++i) {
            requestIds[i] = ids[offset + i];
        }
    }

    /// @inheritdoc IRedemptionQueueV3
    /// @dev Counts whole day buckets: a bucket of a day up to the day of `targetTimestamp`
    ///      counts in full. Exact for every `targetTimestamp` at or after `block.timestamp`;
    ///      for an earlier one, a request with no wait submitted later on the same day also
    ///      counts. Scans the bitmap from `firstDay` to the target day, a word (256 days) at a
    ///      time, and reads one bucket per day that holds a request.
    function pendingSharesMaturingBy(Tranche tranche, uint64 targetTimestamp) external view returns (uint256 shares) {
        Book storage book = _books[uint8(tranche)];
        if (book.totalPending == 0) return 0;
        uint256 endDay = targetTimestamp / 1 days;
        if (endDay < book.firstDay) return 0;
        if (endDay >= book.lastDay) return book.totalPending;
        return _sumDays(book, endDay, false);
    }

    /// @inheritdoc IRedemptionQueueV3
    /// @dev Bounded as `pendingSharesMaturingBy`.
    function pendingSwitchSharesMaturingBy(uint64 targetTimestamp) external view returns (uint256 shares) {
        if (_totalSwitchPending == 0) return 0;
        Book storage book = _books[uint8(Tranche.JUNIOR)];
        uint256 endDay = targetTimestamp / 1 days;
        if (endDay < book.firstDay) return 0;
        if (endDay >= book.lastDay) return _totalSwitchPending;
        return _sumDays(book, endDay, true);
    }

    /// @inheritdoc IRedemptionQueueV3
    function scheduledSharesByDay(Tranche tranche, uint256 day) external view returns (uint256 shares) {
        return _books[uint8(tranche)].buckets[day].shares;
    }

    /// @inheritdoc IRedemptionQueueV3
    function totalPendingShares(Tranche tranche) external view returns (uint256 shares) {
        return _books[uint8(tranche)].totalPending;
    }

    /// @inheritdoc IRedemptionQueueV3
    function nextMaturityDay() external view returns (uint256 day) {
        Book storage senior = _books[uint8(Tranche.SENIOR)];
        Book storage junior = _books[uint8(Tranche.JUNIOR)];
        bool hasSenior = senior.totalPending != 0;
        bool hasJunior = junior.totalPending != 0;
        if (hasSenior && hasJunior) return Math.min(senior.firstDay, junior.firstDay);
        if (hasSenior) return senior.firstDay;
        if (hasJunior) return junior.firstDay;
        return 0;
    }

    // ------------------------------------------------------------------
    // Internal: requests
    // ------------------------------------------------------------------

    function _record(Tranche tranche, address owner, address controller, uint256 shares, uint64 minDelay, bool isSwitch)
        private
        returns (uint256 requestId, uint64 matureAt)
    {
        if (owner == address(0) || controller == address(0)) revert ZeroAddress();
        if (shares == 0) revert ZeroAmount();
        if (minDelay > _maxUnlockHorizon) revert UnlockHorizonExceeded(minDelay, _maxUnlockHorizon);

        uint256 wait = Math.max(_noticePeriod, minDelay);
        matureAt = wait == 0
            ? uint64(block.timestamp)
            : (Math.ceilDiv(block.timestamp + wait, 1 days) * 1 days).toUint64();

        requestId = ++_lastRequestId;
        _requests[requestId] = Request({
            owner: owner,
            submittedAt: uint64(block.timestamp),
            tranche: tranche,
            isSwitch: isSwitch,
            controller: controller,
            matureAt: matureAt,
            pendingShares: shares,
            settledShares: 0,
            claim: 0
        });

        uint256 day = matureAt / 1 days;
        _addToDay(tranche, day, requestId, shares);
        if (isSwitch) {
            _appendSwitch(day, requestId, shares);
        }

        uint256[] storage ownerIds = _ownerIds[owner];
        ownerIds.push(requestId);
        _ownerSlot[requestId] = ownerIds.length;
        _appendControlled(controller, requestId);

        emit RedeemRequestQueued(
            requestId, tranche, owner, controller, shares, uint64(block.timestamp), matureAt, isSwitch
        );
    }

    /// @dev Cancels the unsettled part of a request; returns the shares cancelled.
    function _cancel(uint256 id, Request storage r) private returns (uint256 shares) {
        shares = r.pendingShares;
        _reducePending(id, r, shares);
        emit RedeemRequestCancelled(id, shares);
        _closeIfDone(id, r);
    }

    /// @dev Takes `shares` settled shares and `assets` of the claim out of a request, before the
    ///      payment, and closes it if nothing is left.
    function _take(uint256 id, Request storage r, uint256 shares, uint256 assets) private {
        r.settledShares -= shares;
        r.claim -= assets;
        uint8 t = uint8(r.tranche);
        _claimableShares[t][r.controller] -= shares;
        _claimableAssets[t][r.controller] -= assets;
        _closeIfDone(id, r);
    }

    function _closeIfDone(uint256 id, Request storage r) private {
        if (r.pendingShares != 0 || r.settledShares != 0 || r.claim != 0) return;
        _removeOwned(r.owner, id);
        _removeControlled(r.controller, id);
        emit RedeemRequestClosed(id);
    }

    /// @dev Lowers a request's unsettled shares, and takes it out of its day bucket at zero.
    function _reducePending(uint256 id, Request storage r, uint256 shares) private {
        r.pendingShares -= shares;
        uint256 day = r.matureAt / 1 days;
        Book storage book = _books[uint8(r.tranche)];
        book.buckets[day].shares -= shares;
        book.totalPending -= shares;
        if (r.isSwitch) {
            _switchBuckets[day].shares -= shares;
            _totalSwitchPending -= shares;
        }
        if (r.pendingShares == 0) {
            if (r.isSwitch) _removeSwitch(day, id);
            _removeFromDay(book, day, id);
        }
    }

    // ------------------------------------------------------------------
    // Internal: day buckets and bitmap
    // ------------------------------------------------------------------

    function _addToDay(Tranche tranche, uint256 day, uint256 id, uint256 shares) private {
        Book storage book = _books[uint8(tranche)];
        if (book.totalPending == 0) {
            book.firstDay = day;
            book.lastDay = day;
        } else {
            if (day < book.firstDay) book.firstDay = day;
            if (day > book.lastDay) book.lastDay = day;
        }
        book.totalPending += shares;

        Bucket storage bucket = book.buckets[day];
        uint256 tail = bucket.tail;
        if (tail == 0) {
            bucket.head = id;
            book.bitmap[day >> 8] |= uint256(1) << (day & 0xff);
        } else {
            _links[tail].nextInDay = id;
            _links[id].prevInDay = tail;
        }
        bucket.tail = id;
        bucket.shares += shares;
    }

    function _removeFromDay(Book storage book, uint256 day, uint256 id) private {
        Bucket storage bucket = book.buckets[day];
        Links storage l = _links[id];
        uint256 prev = l.prevInDay;
        uint256 next = l.nextInDay;
        if (prev == 0) bucket.head = next;
        else _links[prev].nextInDay = next;
        if (next == 0) bucket.tail = prev;
        else _links[next].prevInDay = prev;
        l.prevInDay = 0;
        l.nextInDay = 0;
        if (bucket.head == 0) {
            book.bitmap[day >> 8] &= ~(uint256(1) << (day & 0xff));
            if (book.totalPending != 0 && day == book.firstDay) {
                (, book.firstDay) = _nextSetDay(book, day + 1, book.lastDay);
            }
        }
    }

    function _appendSwitch(uint256 day, uint256 id, uint256 shares) private {
        SwitchBucket storage sb = _switchBuckets[day];
        uint256 tail = sb.tail;
        if (tail == 0) {
            sb.head = id;
        } else {
            _links[tail].nextSwitch = id;
            _links[id].prevSwitch = tail;
        }
        sb.tail = id;
        sb.shares += shares;
        _totalSwitchPending += shares;
    }

    function _removeSwitch(uint256 day, uint256 id) private {
        SwitchBucket storage sb = _switchBuckets[day];
        Links storage l = _links[id];
        uint256 prev = l.prevSwitch;
        uint256 next = l.nextSwitch;
        if (prev == 0) sb.head = next;
        else _links[prev].nextSwitch = next;
        if (next == 0) sb.tail = prev;
        else _links[next].prevSwitch = prev;
        l.prevSwitch = 0;
        l.nextSwitch = 0;
    }

    /// @dev Lowest set day in `[from, to]`.
    function _nextSetDay(Book storage book, uint256 from, uint256 to) private view returns (bool found, uint256 day) {
        if (from > to) return (false, 0);
        uint256 w = from >> 8;
        uint256 wEnd = to >> 8;
        uint256 word = book.bitmap[w] & (type(uint256).max << (from & 0xff));
        while (true) {
            if (word != 0) {
                day = (w << 8) | _lowestBit(word);
                return day <= to ? (true, day) : (false, 0);
            }
            if (w == wEnd) return (false, 0);
            word = book.bitmap[++w];
        }
    }

    /// @dev Sum of the unsettled shares (or switch shares) of the days `firstDay..endDay`.
    function _sumDays(Book storage book, uint256 endDay, bool switchesOnly) private view returns (uint256 sum) {
        uint256 w = book.firstDay >> 8;
        uint256 wEnd = endDay >> 8;
        for (; w <= wEnd; ++w) {
            uint256 word = book.bitmap[w];
            if (w == wEnd && (endDay & 0xff) != 0xff) {
                word &= (uint256(1) << ((endDay & 0xff) + 1)) - 1;
            }
            while (word != 0) {
                uint256 day = (w << 8) | _lowestBit(word);
                sum += switchesOnly ? _switchBuckets[day].shares : book.buckets[day].shares;
                word &= word - 1;
            }
        }
    }

    function _lowestBit(uint256 x) private pure returns (uint256 r) {
        if (x & type(uint128).max == 0) { r += 128; x >>= 128; }
        if (x & type(uint64).max == 0) { r += 64; x >>= 64; }
        if (x & type(uint32).max == 0) { r += 32; x >>= 32; }
        if (x & type(uint16).max == 0) { r += 16; x >>= 16; }
        if (x & type(uint8).max == 0) { r += 8; x >>= 8; }
        if (x & 0xf == 0) { r += 4; x >>= 4; }
        if (x & 0x3 == 0) { r += 2; x >>= 2; }
        if (x & 0x1 == 0) { r += 1; }
    }

    // ------------------------------------------------------------------
    // Internal: active sets
    // ------------------------------------------------------------------

    function _appendControlled(address controller, uint256 id) private {
        uint256 tail = _controlledTail[controller];
        if (tail == 0) {
            _controlledHead[controller] = id;
        } else {
            _links[tail].nextControlled = id;
            _links[id].prevControlled = tail;
        }
        _controlledTail[controller] = id;
        ++_controlledCount[controller];
    }

    function _removeControlled(address controller, uint256 id) private {
        Links storage l = _links[id];
        uint256 prev = l.prevControlled;
        uint256 next = l.nextControlled;
        if (prev == 0) _controlledHead[controller] = next;
        else _links[prev].nextControlled = next;
        if (next == 0) _controlledTail[controller] = prev;
        else _links[next].prevControlled = prev;
        l.prevControlled = 0;
        l.nextControlled = 0;
        --_controlledCount[controller];
    }

    function _removeOwned(address owner, uint256 id) private {
        uint256[] storage ids = _ownerIds[owner];
        uint256 slot = _ownerSlot[id];
        uint256 lastId = ids[ids.length - 1];
        if (lastId != id) {
            ids[slot - 1] = lastId;
            _ownerSlot[lastId] = slot;
        }
        ids.pop();
        delete _ownerSlot[id];
    }
}
