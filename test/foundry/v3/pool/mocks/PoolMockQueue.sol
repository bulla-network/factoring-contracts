// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IRedemptionQueue} from "contracts/interfaces/IRedemptionQueue.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";

/// @notice Stand-in for the redemption queue (DEV-3253) at `noticePeriod == 0`: Junior requests
///         only, FIFO, a request with no `minDelay` matures at once and settles in the pass that
///         ends the request. Claims follow the rules of `IRedemptionQueue` (oldest request first,
///         pro rata within a request).
contract PoolMockQueue is IRedemptionQueue {
    address public poolCore;
    address public vault;
    uint256 public nextId = 1;
    uint256 public head;
    uint256[] public order;
    mapping(uint256 => RedeemRequestInfo) internal _requests;
    mapping(address => uint256[]) internal _controlled;
    /// @dev When set, `settleMatured` reverts: tests that a failed pass does not revert its caller.
    bool public failSettlement;

    function initialize(address poolCore_, address vault_) external {
        require(poolCore == address(0), "initialized");
        poolCore = poolCore_;
        vault = vault_;
    }

    /// @dev Makes a queued request one of `tranche`, as the queue would hold it for that tranche.
    function setTranche(uint256 requestId, Tranche tranche) external {
        _requests[requestId].tranche = tranche;
    }

    /// @dev Calls `settleRequest` on its own, not from a settlement pass PoolCore started.
    function callSettleRequest(uint256 requestId, address owner, uint256 shares) external {
        IPoolCore(poolCore).settleRequest(requestId, Tranche.JUNIOR, owner, shares);
    }

    function setFailSettlement(bool f) external {
        failSettlement = f;
    }

    modifier onlyVault() {
        if (msg.sender != vault) revert Unauthorized(msg.sender, PoolRoles.TRANCHE_VAULT);
        _;
    }

    // ---- vault calls ----

    function requestRedeem(address owner, address controller, uint256 shares, uint64 minDelay)
        external
        onlyVault
        returns (uint256 requestId, uint64 matureAt)
    {
        if (minDelay > maxUnlockHorizon()) revert UnlockHorizonExceeded(minDelay, maxUnlockHorizon());
        matureAt = uint64(block.timestamp);
        if (minDelay != 0) {
            uint256 m = block.timestamp + minDelay;
            matureAt = uint64((m + 1 days - 1) / 1 days * 1 days);
        }
        requestId = nextId++;
        _requests[requestId] = RedeemRequestInfo(
            owner, controller, Tranche.JUNIOR, false, uint64(block.timestamp), matureAt, shares, 0
        );
        order.push(requestId);
        _controlled[controller].push(requestId);
        emit RedeemRequestQueued(requestId, Tranche.JUNIOR, owner, controller, shares, uint64(block.timestamp), matureAt, false);
    }

    function requestSwitch(address, address, uint256, uint64) external pure returns (uint256, uint64) {
        revert("no switch");
    }

    function cancelRedeemRequest(uint256 requestId) external onlyVault returns (address owner, uint256 sharesReturned) {
        RedeemRequestInfo storage r = _get(requestId);
        sharesReturned = r.pendingShares;
        if (sharesReturned == 0) revert NothingToCancel(requestId);
        r.pendingShares = 0;
        owner = r.owner;
        emit RedeemRequestCancelled(requestId, sharesReturned);
    }

    function claim(uint256 requestId, address receiver) external onlyVault returns (uint256 shares, uint256 assets) {
        RedeemRequestInfo storage r = _get(requestId);
        shares = r.settledShares;
        if (shares == 0) {
            if (block.timestamp < r.matureAt) revert NoticeNotMatured(requestId, r.matureAt, uint64(block.timestamp));
            revert NothingToClaim(requestId);
        }
        assets = IPoolCore(poolCore).pendingClaims(requestId);
        r.settledShares = 0;
        if (assets != 0) IPoolCore(poolCore).payClaim(requestId, receiver, assets);
    }

    function claimShares(address controller, address receiver, uint256 shares) external onlyVault returns (uint256 assets) {
        uint256[] storage ids = _controlled[controller];
        uint256 remaining = shares;
        for (uint256 i; i < ids.length && remaining != 0; ++i) {
            RedeemRequestInfo storage r = _requests[ids[i]];
            uint256 settled = r.settledShares;
            if (settled == 0) continue;
            uint256 c = IPoolCore(poolCore).pendingClaims(ids[i]);
            uint256 take = remaining < settled ? remaining : settled;
            uint256 pay = take == settled ? c : c * take / settled;
            r.settledShares = settled - take;
            remaining -= take;
            if (pay != 0) IPoolCore(poolCore).payClaim(ids[i], receiver, pay);
            assets += pay;
        }
        require(remaining == 0, "exceeds claimable");
    }

    function claimAssets(address controller, address receiver, uint256 assets) external onlyVault returns (uint256 shares) {
        uint256[] storage ids = _controlled[controller];
        uint256 remaining = assets;
        for (uint256 i; i < ids.length && remaining != 0; ++i) {
            RedeemRequestInfo storage r = _requests[ids[i]];
            uint256 settled = r.settledShares;
            if (settled == 0) continue;
            uint256 c = IPoolCore(poolCore).pendingClaims(ids[i]);
            uint256 a = remaining < c ? remaining : c;
            uint256 s = a == c ? settled : (settled * a + c - 1) / c;
            r.settledShares = settled - s;
            remaining -= a;
            if (a != 0) IPoolCore(poolCore).payClaim(ids[i], receiver, a);
            shares += s;
        }
        require(remaining == 0, "exceeds claimable");
    }

    // ---- PoolCore calls ----

    function settleMatured(uint256 maxAssetsAvailable, uint256 maxRequests)
        external
        returns (uint256 assetsSettled, uint256 sharesBurned)
    {
        if (msg.sender != poolCore) revert Unauthorized(msg.sender, PoolRoles.POOL_CORE);
        require(!failSettlement, "settlement failed");
        uint256 visited;
        for (uint256 i = head; i < order.length && visited < maxRequests; ++i) {
            RedeemRequestInfo storage r = _requests[order[i]];
            if (r.pendingShares == 0) {
                if (i == head) head++;
                continue;
            }
            if (block.timestamp < r.matureAt) continue;
            if (assetsSettled >= maxAssetsAvailable) break;
            visited++;
            (uint256 s, uint256 a) = IPoolCore(poolCore).settleRequest(order[i], r.tranche, r.owner, r.pendingShares);
            r.pendingShares -= s;
            r.settledShares += s;
            assetsSettled += a;
            sharesBurned += s;
            if (r.pendingShares != 0) break; // settled in part: keeps its place
            if (i == head) head++;
        }
    }

    // ---- views ----

    function noticePeriod() external pure returns (uint64) {
        return 0;
    }

    function noticeHorizon() external view returns (uint64) {
        return uint64(block.timestamp);
    }

    function pendingNoticePeriod() external pure returns (uint64, uint64) {
        return (0, 0);
    }

    function maxNoticePeriod() external pure returns (uint64) {
        return 0;
    }

    function maxUnlockHorizon() public pure returns (uint64) {
        return 365 days;
    }

    function getRequest(uint256 requestId) external view returns (RedeemRequestInfo memory) {
        return _get(requestId);
    }

    function activeRequestCount(address) external pure returns (uint256) {
        return 0;
    }

    function controlledRequestCount(address controller) external view returns (uint256) {
        return _controlled[controller].length;
    }

    function controlledRequestIds(address controller, uint256, uint256) external view returns (uint256[] memory) {
        return _controlled[controller];
    }

    function claimableShares(Tranche, address controller) external view returns (uint256 shares) {
        uint256[] storage ids = _controlled[controller];
        for (uint256 i; i < ids.length; ++i) {
            shares += _requests[ids[i]].settledShares;
        }
    }

    function claimableAssets(Tranche, address controller) external view returns (uint256 assets) {
        uint256[] storage ids = _controlled[controller];
        for (uint256 i; i < ids.length; ++i) {
            assets += IPoolCore(poolCore).pendingClaims(ids[i]);
        }
    }

    function activeRequestIds(address, uint256, uint256) external pure returns (uint256[] memory ids) {
        return ids;
    }

    function pendingSharesMaturingBy(Tranche, uint64 targetTimestamp) external view returns (uint256 shares) {
        for (uint256 i = head; i < order.length; ++i) {
            RedeemRequestInfo storage r = _requests[order[i]];
            if (r.matureAt <= targetTimestamp) shares += r.pendingShares;
        }
    }

    function pendingSwitchSharesMaturingBy(uint64) external pure returns (uint256) {
        return 0;
    }

    function scheduledSharesByDay(Tranche, uint256) external pure returns (uint256) {
        return 0;
    }

    function totalPendingShares(Tranche) external view returns (uint256 shares) {
        for (uint256 i = head; i < order.length; ++i) {
            shares += _requests[order[i]].pendingShares;
        }
    }

    function nextMaturityDay() external view returns (uint256) {
        for (uint256 i = head; i < order.length; ++i) {
            RedeemRequestInfo storage r = _requests[order[i]];
            if (r.pendingShares != 0) return r.matureAt / 1 days;
        }
        return 0;
    }

    function proposeNoticePeriod(uint64) external pure {
        revert("not supported");
    }

    function applyNoticePeriod() external pure {
        revert NoPendingChange("noticePeriod");
    }

    function _get(uint256 requestId) internal view returns (RedeemRequestInfo storage r) {
        if (requestId == 0 || requestId >= nextId) revert RequestNotFound(requestId);
        return _requests[requestId];
    }
}
