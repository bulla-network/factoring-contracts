// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Vm} from "forge-std/Vm.sol";
import {QueueTestBase} from "./QueueTestBase.sol";
import {IRedemptionQueueV3} from "contracts/interfaces/IRedemptionQueueV3.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";

/// @notice One test per invariant of docs/v3/invariants.md group 3 (and ACL-8) that the queue
///         can show on its own, named after the invariant, plus a fuzz test over random request,
///         cancel, settle, claim and time-warp sequences that checks the queue's totals against
///         the open requests after every step.
contract NoticeFifoQueueNTCTest is QueueTestBase {
    // ------------------------------------------------------------------
    // One test per invariant
    // ------------------------------------------------------------------

    /// NTC-1: the vault holds exactly the shares of the unsettled requests of its tranche.
    function test_NTC_1_vaultBalanceEqualsTotalPending() public {
        _fund(SHARES);
        uint256 a = _redeem(Tranche.SENIOR, alice, SHARES);
        _redeem(Tranche.SENIOR, bob, 2 * SHARES);
        _switch(carol, 3 * SHARES);
        _redeem(Tranche.JUNIOR, carol, 4 * SHARES);
        _assertCustody();
        _warpToMaturity(a);
        core.processRedemptions(10);
        _assertCustody();
        senior.cancelRedeemRequest(2);
        _assertCustody();
    }

    /// NTC-3: no share of a request settles before its `matureAt`.
    function test_NTC_3_nothingSettlesBeforeMaturity() public {
        _fund(100 * SHARES);
        uint256 id = _redeem(Tranche.SENIOR, alice, SHARES);
        _switch(bob, SHARES);
        uint64 m = _req(id).matureAt;
        vm.warp(m - 1);
        (uint256 assets, uint256 burned) = core.processRedemptions(100);
        assertEq(assets + burned, 0);
        assertEq(core.settleRequestCalls() + core.settleSwitchCalls(), 0);
        vm.warp(m);
        core.processRedemptions(100);
        assertEq(_req(id).pendingShares, 0);
        assertEq(core.prematureSettlements(), 0);
    }

    /// NTC-4: maturity is the wait rounded up to a day boundary, or the submission with no wait.
    function testFuzz_NTC_4_maturity(uint32 offset, uint64 minDelay, uint64 notice) public {
        notice = uint64(bound(notice, 0, MAX_NOTICE));
        minDelay = uint64(bound(minDelay, 0, MAX_HORIZON));
        queue = _newQueue(notice);
        vm.warp(START + offset);
        (, uint64 matureAt) = senior.requestRedeem(alice, alice, 1, minDelay);
        uint256 wait = notice > minDelay ? notice : minDelay;
        if (wait == 0) {
            assertEq(matureAt, block.timestamp);
        } else {
            assertEq(matureAt % 1 days, 0);
            assertGe(matureAt, block.timestamp + wait);
            assertLt(matureAt, block.timestamp + wait + 1 days);
        }
    }

    /// NTC-6: the day buckets add up to the tranche total, and `nextMaturityDay` is the earliest
    /// day holding an unsettled request.
    function test_NTC_6_bucketsSumToTotal() public {
        _redeem(Tranche.JUNIOR, alice, 1);
        _redeemDelay(Tranche.JUNIOR, alice, 2, 30 days);
        _redeemDelay(Tranche.JUNIOR, bob, 4, 30 days);
        _redeemDelay(Tranche.JUNIOR, bob, 8, 300 days);
        uint256 sum = queue.scheduledSharesByDay(Tranche.JUNIOR, 20_008)
            + queue.scheduledSharesByDay(Tranche.JUNIOR, 20_031) + queue.scheduledSharesByDay(Tranche.JUNIOR, 20_301);
        assertEq(sum, 15);
        assertEq(queue.totalPendingShares(Tranche.JUNIOR), 15);
        assertEq(queue.nextMaturityDay(), 20_008);
        junior.cancelRedeemRequest(1);
        assertEq(queue.nextMaturityDay(), 20_031);
        junior.cancelRedeemRequest(2);
        junior.cancelRedeemRequest(3);
        assertEq(queue.nextMaturityDay(), 20_301);
        assertEq(queue.scheduledSharesByDay(Tranche.JUNIOR, 20_031), 0);
    }

    /// NTC-7: the notice period stays within its bound, changes only by `applyNoticePeriod` after
    /// the delay, and changes no existing request.
    function test_NTC_7_noticePeriodChangesOnlyByApplyAfterDelay() public {
        uint256 id = _redeem(Tranche.SENIOR, alice, SHARES);
        IRedemptionQueueV3.RedeemRequestInfo memory before = _req(id);
        vm.prank(poolOwner);
        queue.proposeNoticePeriod(MAX_NOTICE);
        assertEq(queue.noticePeriod(), NOTICE, "a proposal changes nothing");
        vm.warp(block.timestamp + CHANGE_DELAY + NOTICE - 1);
        vm.expectRevert();
        queue.applyNoticePeriod();
        vm.warp(block.timestamp + 1);
        queue.applyNoticePeriod();
        assertEq(queue.noticePeriod(), MAX_NOTICE);
        assertLe(queue.noticePeriod(), queue.maxNoticePeriod());
        assertEq(_req(id).matureAt, before.matureAt);
        assertEq(_req(id).pendingShares, before.pendingShares);
    }

    /// NTC-8 (queue side): a cancellation returns exactly the request's pending shares to its
    /// owner and never raises what the queue reports as maturing by any date.
    function test_NTC_8_cancellationReturnsPendingToOwnerOnly() public {
        _fund(SHARES / 2);
        uint256 id;
        (id,) = junior.requestRedeem(alice, bob, SHARES, 0);
        _warpToMaturity(id);
        core.processRedemptions(10);
        uint256 pending = _req(id).pendingShares;
        uint256 claimBefore = core.pendingClaims(id);
        uint256 maturingBefore = queue.pendingSharesMaturingBy(Tranche.JUNIOR, uint64(block.timestamp));
        uint256 aliceBefore = junior.balanceOf(alice);
        uint256 supplyBefore = junior.totalSupply();
        uint256 returned = junior.cancelRedeemRequest(id);
        assertEq(returned, pending);
        assertEq(junior.balanceOf(alice) - aliceBefore, pending);
        assertEq(junior.totalSupply(), supplyBefore);
        assertEq(core.pendingClaims(id), claimBefore, "no claim changed");
        assertLe(queue.pendingSharesMaturingBy(Tranche.JUNIOR, uint64(block.timestamp)), maturingBefore);
    }

    /// NTC-9: a receiver the asset cannot be paid to fails its own claim only.
    function test_NTC_9_blockedReceiverDoesNotBlockOthers() public {
        _fund(10 * SHARES);
        uint256 a = _redeem(Tranche.SENIOR, alice, SHARES);
        uint256 b = _redeem(Tranche.SENIOR, bob, SHARES);
        uint256 c = _redeem(Tranche.SENIOR, carol, SHARES);
        asset.setBlocked(alice, true);
        _warpToMaturity(a);
        core.processRedemptions(10); // settlement goes on regardless
        assertEq(_req(a).settledShares, SHARES);
        vm.expectRevert();
        senior.claim(a, alice);
        assertEq(core.pendingClaims(a), SHARES, "the failed claim changed nothing");
        assertEq(_req(a).settledShares, SHARES);
        senior.claim(b, bob);
        senior.claimShares(carol, carol, SHARES);
        assertEq(asset.balanceOf(bob), SHARES);
        assertEq(asset.balanceOf(carol), SHARES);
        assertEq(core.pendingClaims(c), 0);
        // Alice can still claim to another receiver.
        senior.claim(a, carol);
        assertEq(asset.balanceOf(carol), 2 * SHARES);
    }

    /// NTC-11: ids are non-zero, unique across both tranches and never reused; a request's
    /// identity fields never change.
    function test_NTC_11_idsUniqueAndIdentityFixed() public {
        uint256 a = _redeem(Tranche.SENIOR, alice, SHARES);
        uint256 b = _redeem(Tranche.JUNIOR, alice, SHARES);
        uint256 c = _switch(alice, SHARES);
        assertEq(a, 1);
        assertEq(b, 2);
        assertEq(c, 3);
        IRedemptionQueueV3.RedeemRequestInfo memory before = _req(a);
        senior.cancelRedeemRequest(a);
        uint256 d = _redeem(Tranche.SENIOR, alice, SHARES);
        assertEq(d, 4, "a closed id is not reused");
        IRedemptionQueueV3.RedeemRequestInfo memory afterwards = _req(a);
        assertEq(afterwards.owner, before.owner);
        assertEq(afterwards.controller, before.controller);
        assertEq(uint8(afterwards.tranche), uint8(before.tranche));
        assertEq(afterwards.submittedAt, before.submittedAt);
        assertEq(afterwards.matureAt, before.matureAt);
    }

    /// NTC-12: requested == pending + settled + cancelled; a switch never has anything to claim.
    function test_NTC_12_shareConservationPerRequest() public {
        _fund(SHARES / 4);
        uint256 id = _redeem(Tranche.JUNIOR, alice, SHARES);
        uint256 sw = _switch(bob, SHARES);
        core.setSettleRoom(Tranche.JUNIOR, SHARES / 2 + SHARES / 4);
        _warpToMaturity(id);
        core.processRedemptions(10);
        uint256 cancelled = junior.cancelRedeemRequest(id);
        IRedemptionQueueV3.RedeemRequestInfo memory r = _req(id);
        assertEq(SHARES, r.pendingShares + core.settledOf(id) + cancelled);
        assertEq(core.settledOf(id), r.settledShares);
        junior.claimShares(alice, alice, r.settledShares / 2);
        r = _req(id);
        assertEq(core.settledOf(id), r.settledShares + r.settledShares, "half claimed");
        IRedemptionQueueV3.RedeemRequestInfo memory s = _req(sw);
        assertEq(SHARES, s.pendingShares + core.settledOf(sw));
        assertEq(s.settledShares, 0);
        assertEq(core.pendingClaims(sw), 0);
    }

    /// NTC-14: a matured request is not left unsettled while liquidity is available because
    /// another is unmatured, cancelled, held back or of a zero-capital tranche; a switch is not
    /// held back by a redemption waiting for cash.
    function test_NTC_14_maturedRequestNotHeldBackByOthers() public {
        _fund(SHARES);
        uint256 unmatured = _redeemDelay(Tranche.SENIOR, alice, SHARES, 60 days);
        uint256 zeroCapital = _redeem(Tranche.SENIOR, bob, SHARES);
        uint256 cancelled = _redeem(Tranche.JUNIOR, carol, SHARES);
        uint256 matured = _redeem(Tranche.JUNIOR, alice, SHARES);
        core.setZeroCapital(Tranche.SENIOR, true);
        junior.cancelRedeemRequest(cancelled);
        _warpToMaturity(matured);
        core.processRedemptions(10);
        assertEq(_req(matured).pendingShares, 0);
        assertEq(_req(unmatured).pendingShares, SHARES);
        assertEq(_req(zeroCapital).pendingShares, SHARES);
        // No cash left: a switch matured behind a waiting redemption still settles.
        uint256 waiting = _redeem(Tranche.JUNIOR, bob, SHARES);
        uint256 sw = _switch(carol, SHARES);
        _warpToMaturity(sw);
        core.processRedemptions(1);
        assertEq(_req(sw).pendingShares, 0);
        assertEq(_req(waiting).pendingShares, SHARES);
    }

    /// NTC-15: earlier day first, FIFO within a day, Senior before Junior, a switch in its place
    /// among the Junior requests, a partly settled request keeps its place.
    function test_NTC_15_settlementOrder() public {
        // Room above the Junior minimum for two Junior requests: the redemption and the switch
        // ahead of the last redemption take it, in queue order.
        _fund(10 * SHARES);
        core.setSettleRoom(Tranche.JUNIOR, 2 * SHARES);
        uint256 j1 = _redeem(Tranche.JUNIOR, alice, SHARES);
        uint256 sw = _switch(bob, SHARES);
        uint256 j2 = _redeem(Tranche.JUNIOR, carol, SHARES);
        uint256 s1 = _redeemDelay(Tranche.SENIOR, alice, SHARES, 8 days); // a day later, but Senior
        vm.warp(_req(s1).matureAt);
        core.processRedemptions(10);
        assertEq(_req(s1).pendingShares, 0);
        assertEq(_req(j1).pendingShares, 0);
        assertEq(_req(sw).pendingShares, 0);
        assertEq(_req(j2).pendingShares, SHARES);
    }

    /// NTC-16: a new request never raises `pendingSharesMaturingBy(t, T)` for `T < noticeHorizon()`.
    function testFuzz_NTC_16_newRequestBeyondHorizon(uint64 minDelay, uint32 offset, uint64 target) public {
        vm.warp(START + offset);
        minDelay = uint64(bound(minDelay, 0, MAX_HORIZON));
        uint64 horizon = queue.noticeHorizon();
        target = uint64(bound(target, block.timestamp, horizon - 1));
        uint256 before = queue.pendingSharesMaturingBy(Tranche.SENIOR, target);
        senior.requestRedeem(alice, alice, SHARES, minDelay);
        assertEq(queue.pendingSharesMaturingBy(Tranche.SENIOR, target), before);
    }

    /// NTC-17 (queue side): `settleMatured` with nothing due returns zero and changes no state.
    function test_NTC_17_settleWithNothingDueChangesNoState() public {
        _redeem(Tranche.SENIOR, alice, SHARES);
        _switch(bob, SHARES);
        vm.record();
        (uint256 assets, uint256 burned) = core.processRedemptions(100);
        (, bytes32[] memory writes) = vm.accesses(address(queue));
        assertEq(assets + burned, 0);
        // The only slot written is the reentrancy guard (slot 0), back to its value.
        for (uint256 i; i < writes.length; ++i) {
            assertEq(writes[i], bytes32(0));
        }
        assertEq(uint256(vm.load(address(queue), bytes32(0))), 1);
        // An empty queue too.
        NoticeFifoQueueNTCTest(address(this)).emptyQueueNoop();
    }

    function emptyQueueNoop() external {
        queue = _newQueue(NOTICE);
        (uint256 assets, uint256 burned) = core.settleWith(0, 0);
        assertEq(assets + burned, 0);
        (assets, burned) = core.processRedemptions(10);
        assertEq(assets + burned, 0);
    }

    /// NTC-25: `noticeHorizon()` never decreases, through proposals in both directions, replaced
    /// and dropped proposals and their application; no request matures before it.
    function test_NTC_25_horizonNeverDecreases() public {
        uint64 last = queue.noticeHorizon();
        uint64[6] memory proposals = [uint64(0), 30 days, 1 days, NOTICE, 60 days, 0];
        uint256 t = START;
        for (uint256 i; i < proposals.length; ++i) {
            vm.prank(poolOwner);
            queue.proposeNoticePeriod(proposals[i]);
            last = _checkHorizon(last);
            for (uint256 d; d < 70; ++d) {
                t += 1 days;
                vm.warp(t);
                last = _checkHorizon(last);
                (, uint64 at) = queue.pendingNoticePeriod();
                if (at != 0 && block.timestamp >= at) {
                    queue.applyNoticePeriod();
                    last = _checkHorizon(last);
                }
                if (d % 9 == 0) {
                    (, uint64 matureAt) = senior.requestRedeem(alice, alice, 1, 0);
                    assertGe(matureAt, last, "no request matures before the horizon of its block");
                }
            }
        }
    }

    function _checkHorizon(uint64 last) private view returns (uint64 h) {
        h = queue.noticeHorizon();
        assertGe(h, last, "horizon moved backwards");
    }

    /// NTC-27: claimable shares and assets are the sums over the controller's requests of the
    /// vault's tranche; `claim` by id touches no other request.
    function test_NTC_27_claimableSumsAndClaimById() public {
        _fund(100 * SHARES);
        core.setPrice(Tranche.JUNIOR, 2e18);
        uint256 a;
        uint256 b;
        (a,) = junior.requestRedeem(alice, carol, SHARES, 0);
        (b,) = junior.requestRedeem(bob, carol, 3 * SHARES, 0);
        _redeem(Tranche.SENIOR, carol, SHARES);
        _warpToMaturity(b);
        core.processRedemptions(10);
        assertEq(queue.claimableShares(Tranche.JUNIOR, carol), _req(a).settledShares + _req(b).settledShares);
        assertEq(queue.claimableAssets(Tranche.JUNIOR, carol), core.pendingClaims(a) + core.pendingClaims(b));
        assertEq(queue.claimableShares(Tranche.SENIOR, carol), SHARES);
        junior.claim(b, carol);
        assertEq(core.pendingClaims(a), 2 * SHARES, "claim by id touches no other request");
        assertEq(queue.claimableAssets(Tranche.JUNIOR, carol), 2 * SHARES);
    }

    /// ACL-8: the vault calls only from the pool's vaults, each for its own tranche, switches
    /// only from Junior, `settleMatured` only from PoolCore.
    function test_ACL_8_callers() public {
        uint256 id = _redeem(Tranche.JUNIOR, alice, SHARES);
        vm.startPrank(attacker);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, attacker, PoolRoles.TRANCHE_VAULT));
        queue.cancelRedeemRequest(id);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, attacker, PoolRoles.TRANCHE_VAULT));
        queue.claim(id, attacker);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, attacker, PoolRoles.POOL_CORE));
        queue.settleMatured(0, 1);
        vm.stopPrank();
        vm.expectRevert(abi.encodeWithSelector(IRedemptionQueueV3.RequestNotFound.selector, id));
        senior.cancelRedeemRequest(id);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, address(senior), PoolRoles.TRANCHE_VAULT));
        senior.requestSwitch(alice, alice, 1, 0);
        // A pool without a Senior vault: the zero address is never a vault.
        core.wire(address(queue), address(0), address(junior));
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, address(senior), PoolRoles.TRANCHE_VAULT));
        senior.requestRedeem(alice, alice, 1, 0);
    }

    // ------------------------------------------------------------------
    // Fuzz over random sequences
    // ------------------------------------------------------------------

    address[3] internal actors;
    mapping(uint256 => uint256) internal ghostRequested;
    mapping(uint256 => uint256) internal ghostCancelled;
    uint256 internal lastId;

    function testFuzz_sequences_bucketTotalsMatchOpenRequests(uint256[24] calldata ops) public {
        actors = [alice, bob, carol];
        _fund(50 * SHARES);
        core.setPrice(Tranche.JUNIOR, 1.3e18);
        core.setExitFeeBps(25);
        for (uint256 i; i < ops.length; ++i) {
            _step(ops[i]);
            _checkAll();
        }
    }

    function _step(uint256 op) private {
        uint256 kind = op % 9;
        uint256 arg = op >> 8;
        address who = actors[arg % 3];
        uint256 amount = 1 + (arg >> 4) % (3 * SHARES);
        uint64 delay = uint64((arg >> 80) % 40) * 1 days + uint64((arg >> 96) % 1 days);
        if (kind == 0 || kind == 1) {
            Tranche t = kind == 0 ? Tranche.SENIOR : Tranche.JUNIOR;
            (uint256 id,) = _vault(t).requestRedeem(who, actors[(arg >> 2) % 3], amount, delay);
            _recordRequest(id, amount);
        } else if (kind == 2) {
            (uint256 id,) = junior.requestSwitch(who, actors[(arg >> 2) % 3], amount, delay);
            _recordRequest(id, amount);
            if ((arg >> 120) % 4 == 0) core.setSeniorRefuses(actors[(arg >> 2) % 3], true);
        } else if (kind == 3) {
            if (lastId == 0) return;
            uint256 id = 1 + (arg % lastId);
            IRedemptionQueueV3.RedeemRequestInfo memory r = _req(id);
            if (r.pendingShares == 0) return;
            ghostCancelled[id] += _vault(r.tranche).cancelRedeemRequest(id);
        } else if (kind == 4) {
            core.settleWith(core.availableLiquidity() * ((arg % 4) + 1) / 4, 1 + arg % 7);
        } else if (kind == 5) {
            vm.warp(block.timestamp + (arg % 12 days));
        } else if (kind == 6) {
            Tranche t = arg % 2 == 0 ? Tranche.SENIOR : Tranche.JUNIOR;
            uint256 max = queue.claimableShares(t, who);
            if (max != 0) _vault(t).claimShares(who, who, 1 + (arg >> 8) % max);
        } else if (kind == 7) {
            Tranche t = arg % 2 == 0 ? Tranche.SENIOR : Tranche.JUNIOR;
            uint256 max = queue.claimableAssets(t, who);
            if (max != 0) _vault(t).claimAssets(who, who, 1 + (arg >> 8) % max);
        } else {
            _fund(amount);
            core.setSettleRoom(Tranche.JUNIOR, arg % 3 == 0 ? amount : type(uint256).max);
        }
    }

    function _recordRequest(uint256 id, uint256 amount) private {
        ghostRequested[id] = amount;
        lastId = id;
    }

    function _checkAll() private view {
        uint256 openDayMin = type(uint256).max;
        uint256[2] memory pendingSum;
        uint256 switchSum;
        uint256 nowTs = block.timestamp;
        uint256[2] memory dueSum; // maturing by now + 10 days
        for (uint256 id = 1; id <= lastId; ++id) {
            IRedemptionQueueV3.RedeemRequestInfo memory r = _req(id);
            uint8 t = uint8(r.tranche);
            // NTC-12
            assertEq(ghostRequested[id], r.pendingShares + core.settledOf(id) + ghostCancelled[id] + core.cancelledOf(id));
            assertLe(r.settledShares, core.settledOf(id));
            if (r.isSwitch) {
                assertEq(r.settledShares, 0);
                assertEq(core.pendingClaims(id), 0);
            }
            if (r.pendingShares != 0) {
                pendingSum[t] += r.pendingShares;
                if (r.isSwitch) switchSum += r.pendingShares;
                uint256 day = r.matureAt / 1 days;
                if (day < openDayMin) openDayMin = day;
                if (r.matureAt <= nowTs + 10 days) dueSum[t] += r.pendingShares;
            }
        }
        for (uint8 t; t < 2; ++t) {
            Tranche tr = Tranche(t);
            assertEq(queue.totalPendingShares(tr), pendingSum[t], "total == sum of open requests");
            assertEq(_vault(tr).balanceOf(address(_vault(tr))), pendingSum[t], "NTC-1");
            assertEq(queue.pendingSharesMaturingBy(tr, type(uint64).max), pendingSum[t]);
            assertEq(queue.pendingSharesMaturingBy(tr, uint64(nowTs + 10 days)), dueSum[t]);
            assertEq(_bucketSum(tr), pendingSum[t], "NTC-6: buckets sum to total");
        }
        assertEq(queue.pendingSwitchSharesMaturingBy(type(uint64).max), switchSum);
        assertEq(queue.nextMaturityDay(), openDayMin == type(uint256).max ? 0 : openDayMin);
        // NTC-27 and the active sets, per actor.
        for (uint256 a; a < 3; ++a) {
            _checkActor(actors[a]);
        }
        assertEq(core.prematureSettlements(), 0, "NTC-3");
    }

    function _bucketSum(Tranche t) private view returns (uint256 sum) {
        // Each distinct day of an open request, once.
        uint256[] memory seen = new uint256[](lastId);
        uint256 n;
        for (uint256 id = 1; id <= lastId; ++id) {
            IRedemptionQueueV3.RedeemRequestInfo memory r = _req(id);
            if (r.tranche != t || r.pendingShares == 0) continue;
            uint256 day = r.matureAt / 1 days;
            bool dup;
            for (uint256 k; k < n; ++k) {
                if (seen[k] == day) dup = true;
            }
            if (!dup) {
                seen[n++] = day;
                sum += queue.scheduledSharesByDay(t, day);
            }
        }
    }

    function _checkActor(address who) private view {
        uint256[2] memory shares;
        uint256[2] memory assets;
        uint256 owned;
        uint256 controlled;
        for (uint256 id = 1; id <= lastId; ++id) {
            IRedemptionQueueV3.RedeemRequestInfo memory r = _req(id);
            bool active = r.pendingShares != 0 || r.settledShares != 0 || core.pendingClaims(id) != 0;
            if (r.controller == who) {
                shares[uint8(r.tranche)] += r.settledShares;
                assets[uint8(r.tranche)] += core.pendingClaims(id);
                if (active) ++controlled;
            }
            if (r.owner == who && active) ++owned;
        }
        for (uint8 t; t < 2; ++t) {
            assertEq(queue.claimableShares(Tranche(t), who), shares[t], "NTC-27 shares");
            assertEq(queue.claimableAssets(Tranche(t), who), assets[t], "NTC-27 assets");
        }
        assertEq(queue.activeRequestCount(who), owned);
        assertEq(queue.controlledRequestCount(who), controlled);
        uint256[] memory ids = queue.controlledRequestIds(who, 0, type(uint256).max);
        for (uint256 k = 1; k < ids.length; ++k) {
            assertGt(ids[k], ids[k - 1], "controlled ids oldest first");
        }
    }

    function _assertCustody() private view {
        assertEq(senior.balanceOf(address(senior)), queue.totalPendingShares(Tranche.SENIOR));
        assertEq(junior.balanceOf(address(junior)), queue.totalPendingShares(Tranche.JUNIOR));
    }
}
