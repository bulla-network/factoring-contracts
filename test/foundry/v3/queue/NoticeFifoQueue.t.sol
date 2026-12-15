// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {QueueTestBase} from "./QueueTestBase.sol";
import {NoticeFifoQueue} from "contracts/NoticeFifoQueue.sol";
import {IRedemptionQueueV3} from "contracts/interfaces/IRedemptionQueueV3.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";

/// @notice Behaviour of NoticeFifoQueue: requests, maturity, settlement order, switches, claims,
///         cancellation, the notice period and the views.
contract NoticeFifoQueueTest is QueueTestBase {
    // ------------------------------------------------------------------
    // Initialization
    // ------------------------------------------------------------------

    function test_initialize_implementationIsLocked() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        implementation.initialize(address(core), MAX_NOTICE, MAX_HORIZON, NOTICE);
    }

    function test_initialize_onlyOnce() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        queue.initialize(address(core), MAX_NOTICE, MAX_HORIZON, NOTICE);
    }

    function test_initialize_rejectsNoticeAboveMaxAndZeroCore() public {
        NoticeFifoQueue q = NoticeFifoQueue(Clones.clone(address(implementation)));
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("noticePeriod"), MAX_NOTICE + 1, 0, MAX_NOTICE)
        );
        q.initialize(address(core), MAX_NOTICE, MAX_HORIZON, MAX_NOTICE + 1);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        q.initialize(address(0), MAX_NOTICE, MAX_HORIZON, NOTICE);
    }

    function test_initialize_values() public view {
        assertEq(queue.poolCore(), address(core));
        assertEq(queue.noticePeriod(), NOTICE);
        assertEq(queue.maxNoticePeriod(), MAX_NOTICE);
        assertEq(queue.maxUnlockHorizon(), MAX_HORIZON);
        (uint64 p, uint64 at) = queue.pendingNoticePeriod();
        assertEq(p, 0);
        assertEq(at, 0);
        assertEq(queue.nextMaturityDay(), 0);
    }

    // ------------------------------------------------------------------
    // Requests and maturity
    // ------------------------------------------------------------------

    function test_requestRedeem_maturityRoundsUpToNextDay() public {
        // 12:00 on day 20_000, 7-day notice: day 20_008 at 00:00, not day 20_007.
        (uint256 id, uint64 matureAt) = senior.requestRedeem(alice, alice, SHARES, 0);
        assertEq(id, 1);
        assertEq(matureAt, 20_008 days);
        IRedemptionQueueV3.RedeemRequestInfo memory r = _req(id);
        assertEq(r.owner, alice);
        assertEq(r.controller, alice);
        assertEq(uint8(r.tranche), uint8(Tranche.SENIOR));
        assertFalse(r.isSwitch);
        assertEq(r.submittedAt, START);
        assertEq(r.matureAt, 20_008 days);
        assertEq(r.pendingShares, SHARES);
        assertEq(r.settledShares, 0);
        assertEq(queue.scheduledSharesByDay(Tranche.SENIOR, 20_008), SHARES);
        assertEq(queue.nextMaturityDay(), 20_008);
    }

    function test_requestRedeem_dayBoundaryIsNotRoundedFurther() public {
        vm.warp(20_001 days);
        (, uint64 matureAt) = senior.requestRedeem(alice, alice, SHARES, 0);
        assertEq(matureAt, 20_008 days);
    }

    function test_requestRedeem_thirtyDayExampleOfTheSpec() public {
        // "A request made on day 0 at 12:00 matures on day 31 at 00:00."
        queue = _newQueue(30 days);
        vm.warp(20_000 days + 12 hours);
        (, uint64 matureAt) = senior.requestRedeem(alice, alice, SHARES, 0);
        assertEq(matureAt, 20_031 days);
    }

    function test_requestRedeem_minDelayLongerThanNotice() public {
        (, uint64 matureAt) = senior.requestRedeem(alice, alice, SHARES, 30 days);
        assertEq(matureAt, 20_031 days);
        // A shorter minDelay than the notice period changes nothing.
        (, matureAt) = senior.requestRedeem(alice, alice, SHARES, 1 days);
        assertEq(matureAt, 20_008 days);
    }

    function test_requestRedeem_unlockHorizonExceeded() public {
        vm.expectRevert(
            abi.encodeWithSelector(IRedemptionQueueV3.UnlockHorizonExceeded.selector, MAX_HORIZON + 1, MAX_HORIZON)
        );
        senior.requestRedeem(alice, alice, SHARES, MAX_HORIZON + 1);
        // The horizon itself is allowed.
        (, uint64 matureAt) = senior.requestRedeem(alice, alice, SHARES, MAX_HORIZON);
        assertEq(matureAt, (20_000 + 365 + 1) * 1 days);
    }

    function test_requestRedeem_rejectsZeroSharesAndZeroAddresses() public {
        vm.startPrank(address(senior));
        vm.expectRevert(IV3Errors.ZeroAmount.selector);
        queue.requestRedeem(alice, alice, 0, 0);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        queue.requestRedeem(address(0), alice, 1, 0);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        queue.requestRedeem(alice, address(0), 1, 0);
        vm.stopPrank();
    }

    function test_requestSwitch_recordsJuniorSwitch() public {
        (uint256 id, uint64 matureAt) = junior.requestSwitch(alice, bob, SHARES, 0);
        IRedemptionQueueV3.RedeemRequestInfo memory r = _req(id);
        assertTrue(r.isSwitch);
        assertEq(uint8(r.tranche), uint8(Tranche.JUNIOR));
        assertEq(r.controller, bob);
        assertEq(matureAt, 20_008 days);
        assertEq(queue.pendingSwitchSharesMaturingBy(matureAt), SHARES);
        assertEq(queue.pendingSharesMaturingBy(Tranche.JUNIOR, matureAt), SHARES);
        assertEq(queue.pendingSwitchSharesMaturingBy(matureAt - 1), 0);
    }

    function test_requestRedeem_emitsQueued() public {
        vm.expectEmit(address(queue));
        emit IRedemptionQueueV3.RedeemRequestQueued(1, Tranche.JUNIOR, alice, bob, SHARES, uint64(START), 20_008 days, false);
        junior.requestRedeem(alice, bob, SHARES, 0);
    }

    // ------------------------------------------------------------------
    // Settlement
    // ------------------------------------------------------------------

    function test_settle_noticeZeroSettlesAtOnce() public {
        queue = _newQueue(0);
        _fund(10_000e18);
        (uint256 id, uint64 matureAt) = senior.requestRedeem(alice, alice, SHARES, 0);
        assertEq(matureAt, block.timestamp);
        (uint256 assets, uint256 burned) = core.processRedemptions(10);
        assertEq(burned, SHARES);
        assertEq(assets, SHARES);
        assertEq(queue.claimableShares(Tranche.SENIOR, alice), SHARES);
        assertEq(core.pendingClaims(id), SHARES);
        assertEq(queue.totalPendingShares(Tranche.SENIOR), 0);
        senior.claim(id, alice);
        assertEq(asset.balanceOf(alice), SHARES);
    }

    function test_settle_noticeZeroWaitsBehindQueuedRequests() public {
        // Something queued ahead takes the cash first.
        queue = _newQueue(0);
        _fund(SHARES);
        uint256 first = _redeem(Tranche.JUNIOR, bob, SHARES);
        uint256 second = _redeem(Tranche.JUNIOR, alice, SHARES);
        core.processRedemptions(10);
        assertEq(_req(first).pendingShares, 0);
        assertEq(_req(second).pendingShares, SHARES);
    }

    function test_settle_longMinDelayDoesNotBlockEarlierMaturities() public {
        _fund(10_000e18);
        uint256 longOne = _redeemDelay(Tranche.SENIOR, alice, SHARES, 300 days);
        uint256 shortOne = _redeem(Tranche.SENIOR, bob, SHARES);
        _warpToMaturity(shortOne);
        core.processRedemptions(10);
        assertEq(_req(shortOne).pendingShares, 0, "earlier maturity settled");
        assertEq(_req(longOne).pendingShares, SHARES, "later maturity still waits");
        assertEq(queue.nextMaturityDay(), _day(_req(longOne).matureAt));
    }

    function test_settle_partialKeepsPlace() public {
        _fund(SHARES / 2);
        uint256 first = _redeem(Tranche.SENIOR, alice, SHARES);
        uint256 second = _redeem(Tranche.SENIOR, bob, SHARES);
        _warpToMaturity(first);
        core.processRedemptions(10);
        assertEq(_req(first).pendingShares, SHARES / 2);
        assertEq(_req(first).settledShares, SHARES / 2);
        assertEq(_req(second).pendingShares, SHARES);
        // More cash: the remainder of the first request goes before the second.
        _fund(SHARES);
        core.processRedemptions(10);
        assertEq(_req(first).pendingShares, 0);
        assertEq(_req(second).pendingShares, SHARES / 2);
    }

    function test_settle_seniorBeforeJunior() public {
        _fund(SHARES);
        uint256 j = _redeem(Tranche.JUNIOR, alice, SHARES);
        vm.warp(block.timestamp + 1 days);
        uint256 s = _redeem(Tranche.SENIOR, bob, SHARES);
        _warpToMaturity(s);
        core.processRedemptions(10);
        assertEq(_req(s).pendingShares, 0, "senior settled although junior matured a day earlier");
        assertEq(_req(j).pendingShares, SHARES);
    }

    function test_settle_earlierDayFirstAndFifoWithinDay() public {
        _fund(2 * SHARES);
        uint256 dayLater = _redeemDelay(Tranche.JUNIOR, alice, SHARES, 8 days);
        uint256 firstInDay = _redeem(Tranche.JUNIOR, bob, SHARES);
        uint256 secondInDay = _redeem(Tranche.JUNIOR, carol, SHARES);
        vm.warp(_req(dayLater).matureAt);
        core.processRedemptions(10);
        assertEq(_req(firstInDay).pendingShares, 0);
        assertEq(_req(secondInDay).pendingShares, 0);
        assertEq(_req(dayLater).pendingShares, SHARES);
    }

    function test_settle_boundedByMaxRequests() public {
        _fund(10 * SHARES);
        for (uint256 i; i < 5; ++i) {
            _redeem(Tranche.SENIOR, alice, SHARES);
        }
        _warpToMaturity(1);
        (, uint256 burned) = core.processRedemptions(2);
        assertEq(burned, 2 * SHARES);
        assertEq(core.settleRequestCalls(), 2);
        (, burned) = core.processRedemptions(0);
        assertEq(burned, 0);
        (, burned) = core.processRedemptions(10);
        assertEq(burned, 3 * SHARES);
    }

    function test_settle_onlyPoolCore() public {
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, attacker, PoolRoles.POOL_CORE));
        vm.prank(attacker);
        queue.settleMatured(1, 1);
    }

    function test_settle_zeroCapitalTrancheDoesNotBlockTheOther() public {
        _fund(2 * SHARES);
        uint256 s = _redeem(Tranche.SENIOR, alice, SHARES);
        uint256 j = _redeem(Tranche.JUNIOR, bob, SHARES);
        core.setZeroCapital(Tranche.SENIOR, true);
        _warpToMaturity(s);
        core.processRedemptions(10);
        assertEq(_req(s).pendingShares, SHARES);
        assertEq(_req(j).pendingShares, 0);
    }

    function test_settle_exitFeeLeavesClaimNetOfFee() public {
        _fund(10 * SHARES);
        core.setExitFeeBps(100);
        uint256 id = _redeem(Tranche.SENIOR, alice, SHARES);
        _warpToMaturity(id);
        (uint256 assets,) = core.processRedemptions(10);
        assertEq(assets, SHARES * 99 / 100);
        assertEq(queue.claimableAssets(Tranche.SENIOR, alice), assets);
        assertEq(core.pendingClaims(id), assets);
    }

    // ------------------------------------------------------------------
    // Switches
    // ------------------------------------------------------------------

    function test_switch_settlesWithoutCash() public {
        uint256 id = _switch(alice, SHARES);
        _warpToMaturity(id);
        uint256 seniorBefore = senior.balanceOf(alice);
        (uint256 assets, uint256 burned) = core.processRedemptions(10);
        assertEq(assets, 0);
        assertEq(burned, 0, "a switch is not counted in the return values");
        assertEq(senior.balanceOf(alice) - seniorBefore, SHARES);
        assertEq(_req(id).pendingShares, 0);
        assertEq(_req(id).settledShares, 0);
        assertEq(queue.activeRequestCount(alice), 0, "closed");
        assertEq(queue.totalPendingShares(Tranche.JUNIOR), 0);
        assertEq(junior.balanceOf(address(junior)), 0);
    }

    function test_switch_cancelledWhenSeniorPermissionsRefuseController() public {
        uint256 id;
        (id,) = junior.requestSwitch(alice, bob, SHARES, 0);
        core.setSeniorRefuses(bob, true);
        _warpToMaturity(id);
        uint256 aliceBefore = junior.balanceOf(alice);
        vm.expectEmit(address(queue));
        emit IRedemptionQueueV3.RedeemRequestCancelled(id, SHARES);
        vm.expectEmit(address(queue));
        emit IRedemptionQueueV3.RedeemRequestClosed(id);
        core.processRedemptions(10);
        assertEq(junior.balanceOf(alice) - aliceBefore, SHARES, "shares back to the owner, not the controller");
        assertEq(_req(id).pendingShares, 0);
        assertEq(queue.totalPendingShares(Tranche.JUNIOR), 0);
        assertEq(queue.activeRequestCount(alice), 0);
        assertEq(queue.controlledRequestCount(bob), 0);
        assertEq(junior.balanceOf(address(junior)), 0);
    }

    function test_switch_notHeldBackByRedemptionsWaitingForCash() public {
        // Three redemptions waiting for cash ahead of the switch; one visit is enough for the switch.
        for (uint256 i; i < 3; ++i) {
            _redeem(Tranche.JUNIOR, bob, SHARES);
        }
        uint256 sw = _switch(alice, SHARES);
        _warpToMaturity(sw);
        core.processRedemptions(1);
        assertEq(_req(sw).pendingShares, 0);
        assertEq(core.settleRequestCalls(), 0, "no redemption visited without cash");
    }

    function test_switch_settlesWhenCashRunsOutInsideTheDay() public {
        _fund(SHARES);
        uint256 r1 = _redeem(Tranche.JUNIOR, bob, SHARES);
        uint256 r2 = _redeem(Tranche.JUNIOR, carol, SHARES);
        uint256 sw = _switch(alice, SHARES);
        _warpToMaturity(sw);
        core.processRedemptions(10);
        assertEq(_req(r1).pendingShares, 0);
        assertEq(_req(r2).pendingShares, SHARES);
        assertEq(_req(sw).pendingShares, 0);
    }

    function test_switch_heldByJuniorMinimumStaysQueuedInPlace() public {
        core.setSettleRoom(Tranche.JUNIOR, SHARES / 4);
        uint256 sw = _switch(alice, SHARES);
        _warpToMaturity(sw);
        core.processRedemptions(10);
        assertEq(_req(sw).pendingShares, SHARES * 3 / 4);
        assertEq(queue.activeRequestCount(alice), 1);
        core.setSettleRoom(Tranche.JUNIOR, type(uint256).max);
        core.processRedemptions(10);
        assertEq(_req(sw).pendingShares, 0);
    }

    function test_requestSwitch_onlyJuniorVault() public {
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, address(senior), PoolRoles.TRANCHE_VAULT));
        senior.requestSwitch(alice, alice, SHARES, 0);
    }

    // ------------------------------------------------------------------
    // Claims
    // ------------------------------------------------------------------

    function test_claim_revertsBeforeMaturityAndWhenNothingSettled() public {
        uint256 id = _redeem(Tranche.SENIOR, alice, SHARES);
        uint64 m = _req(id).matureAt;
        vm.expectRevert(
            abi.encodeWithSelector(IRedemptionQueueV3.NoticeNotMatured.selector, id, m, uint64(block.timestamp))
        );
        senior.claim(id, alice);
        vm.warp(m);
        vm.expectRevert(abi.encodeWithSelector(IRedemptionQueueV3.NothingToClaim.selector, id));
        senior.claim(id, alice);
    }

    function test_claim_paysAllAndCloses() public {
        _fund(SHARES);
        uint256 id = _redeem(Tranche.SENIOR, alice, SHARES);
        _warpToMaturity(id);
        core.processRedemptions(10);
        vm.expectEmit(address(queue));
        emit IRedemptionQueueV3.RedeemRequestClosed(id);
        (uint256 shares, uint256 assets) = senior.claim(id, carol);
        assertEq(shares, SHARES);
        assertEq(assets, SHARES);
        assertEq(asset.balanceOf(carol), SHARES);
        assertEq(core.pendingClaims(id), 0);
        assertEq(queue.activeRequestCount(alice), 0);
        vm.expectRevert(abi.encodeWithSelector(IRedemptionQueueV3.NothingToClaim.selector, id));
        senior.claim(id, alice);
    }

    function test_claim_otherVaultSeesRequestNotFound() public {
        uint256 id = _redeem(Tranche.SENIOR, alice, SHARES);
        vm.expectRevert(abi.encodeWithSelector(IRedemptionQueueV3.RequestNotFound.selector, id));
        junior.claim(id, alice);
        vm.expectRevert(abi.encodeWithSelector(IRedemptionQueueV3.RequestNotFound.selector, id));
        junior.cancelRedeemRequest(id);
        vm.expectRevert(abi.encodeWithSelector(IRedemptionQueueV3.RequestNotFound.selector, 99));
        senior.claim(99, alice);
    }

    function test_claimShares_oldestFirstProRata() public {
        _fund(10 * SHARES);
        core.setPrice(Tranche.SENIOR, 1.5e18);
        uint256 a = _redeem(Tranche.SENIOR, alice, SHARES);
        uint256 b = _redeem(Tranche.SENIOR, alice, SHARES);
        _warpToMaturity(b);
        core.processRedemptions(10);
        assertEq(queue.claimableShares(Tranche.SENIOR, alice), 2 * SHARES);
        assertEq(queue.claimableAssets(Tranche.SENIOR, alice), 3 * SHARES);
        // 1.5 requests' worth: all of the oldest, half of the next.
        uint256 assets = senior.claimShares(alice, alice, SHARES * 3 / 2);
        assertEq(assets, SHARES * 3 / 2 + SHARES * 3 / 4);
        assertEq(_req(a).settledShares, 0);
        assertEq(_req(b).settledShares, SHARES / 2);
        assertEq(core.pendingClaims(b), SHARES * 3 / 4);
        assertEq(queue.activeRequestCount(alice), 1);
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("shares"), SHARES, 0, SHARES / 2)
        );
        senior.claimShares(alice, alice, SHARES);
    }

    function test_claimAssets_takesSharesRoundedUp() public {
        _fund(10 * SHARES);
        core.setPrice(Tranche.SENIOR, 3e18);
        uint256 id = _redeem(Tranche.SENIOR, alice, 10);
        _warpToMaturity(id);
        core.processRedemptions(10);
        assertEq(core.pendingClaims(id), 30);
        uint256 used = senior.claimAssets(alice, alice, 4);
        assertEq(used, 2, "ceil(10 * 4 / 30)");
        assertEq(_req(id).settledShares, 8);
        assertEq(core.pendingClaims(id), 26);
        used = senior.claimAssets(alice, alice, 26);
        assertEq(used, 8);
        assertEq(asset.balanceOf(alice), 30);
        assertEq(queue.activeRequestCount(alice), 0);
    }

    function test_claimShares_onlyFromCallersTranche() public {
        _fund(10 * SHARES);
        uint256 s = _redeem(Tranche.SENIOR, alice, SHARES);
        uint256 j = _redeem(Tranche.JUNIOR, alice, SHARES);
        _warpToMaturity(j);
        core.processRedemptions(10);
        junior.claimShares(alice, alice, SHARES);
        assertEq(_req(s).settledShares, SHARES, "senior request untouched");
        assertEq(_req(j).settledShares, 0);
    }

    // ------------------------------------------------------------------
    // Cancellation
    // ------------------------------------------------------------------

    function test_cancel_returnsSharesToOwner() public {
        uint256 id;
        (id,) = senior.requestRedeem(alice, bob, SHARES, 0);
        uint256 before = senior.balanceOf(alice);
        vm.expectEmit(address(queue));
        emit IRedemptionQueueV3.RedeemRequestCancelled(id, SHARES);
        uint256 returned = senior.cancelRedeemRequest(id);
        assertEq(returned, SHARES);
        assertEq(senior.balanceOf(alice) - before, SHARES);
        assertEq(senior.balanceOf(bob), 100 * SHARES, "controller gets nothing");
        assertEq(queue.totalPendingShares(Tranche.SENIOR), 0);
        assertEq(queue.nextMaturityDay(), 0);
        vm.expectRevert(abi.encodeWithSelector(IRedemptionQueueV3.NothingToCancel.selector, id));
        senior.cancelRedeemRequest(id);
    }

    function test_cancel_afterPartialSettlementKeepsClaim() public {
        _fund(SHARES / 4);
        uint256 id = _redeem(Tranche.SENIOR, alice, SHARES);
        _warpToMaturity(id);
        core.processRedemptions(10);
        senior.cancelRedeemRequest(id);
        assertEq(_req(id).pendingShares, 0);
        assertEq(_req(id).settledShares, SHARES / 4);
        assertEq(queue.activeRequestCount(alice), 1, "still active: unclaimed proceeds");
        senior.claim(id, alice);
        assertEq(queue.activeRequestCount(alice), 0);
    }

    function test_cancel_onlyLowersPendingMaturingBy() public {
        _redeem(Tranche.SENIOR, alice, SHARES);
        uint256 later = _redeemDelay(Tranche.SENIOR, bob, 2 * SHARES, 20 days);
        _redeem(Tranche.SENIOR, carol, 3 * SHARES);
        uint64[4] memory dates =
            [uint64(block.timestamp), uint64(20_008 days), uint64(20_021 days), type(uint64).max];
        uint256[4] memory before;
        for (uint256 i; i < 4; ++i) {
            before[i] = queue.pendingSharesMaturingBy(Tranche.SENIOR, dates[i]);
        }
        senior.cancelRedeemRequest(later);
        for (uint256 i; i < 4; ++i) {
            assertLe(queue.pendingSharesMaturingBy(Tranche.SENIOR, dates[i]), before[i]);
        }
        assertEq(queue.pendingSharesMaturingBy(Tranche.SENIOR, 20_021 days), 4 * SHARES);
    }

    function test_cancel_middleOfDayKeepsFifo() public {
        _fund(SHARES);
        uint256 a = _redeem(Tranche.SENIOR, alice, SHARES);
        uint256 b = _redeem(Tranche.SENIOR, bob, SHARES);
        uint256 c = _redeem(Tranche.SENIOR, carol, SHARES);
        senior.cancelRedeemRequest(a);
        _warpToMaturity(b);
        core.processRedemptions(10);
        assertEq(_req(b).pendingShares, 0);
        assertEq(_req(c).pendingShares, SHARES);
    }

    // ------------------------------------------------------------------
    // Notice period
    // ------------------------------------------------------------------

    function test_notice_proposeOnlyOwnerAndBounded() public {
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, attacker, PoolRoles.OWNER));
        vm.prank(attacker);
        queue.proposeNoticePeriod(1 days);
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("noticePeriod"), MAX_NOTICE + 1, 0, MAX_NOTICE)
        );
        vm.prank(poolOwner);
        queue.proposeNoticePeriod(MAX_NOTICE + 1);
    }

    function test_notice_applyAfterChangeDelayPlusNotice() public {
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.NoPendingChange.selector, bytes32("noticePeriod")));
        queue.applyNoticePeriod();
        uint64 applicableAt = uint64(block.timestamp) + CHANGE_DELAY + NOTICE;
        vm.expectEmit(address(queue));
        emit IRedemptionQueueV3.NoticePeriodChangeProposed(14 days, applicableAt);
        vm.prank(poolOwner);
        queue.proposeNoticePeriod(14 days);
        (uint64 p, uint64 at) = queue.pendingNoticePeriod();
        assertEq(p, 14 days);
        assertEq(at, applicableAt);
        vm.warp(applicableAt - 1);
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ChangeTimelocked.selector, bytes32("noticePeriod"), applicableAt, applicableAt - 1)
        );
        queue.applyNoticePeriod();
        vm.warp(applicableAt);
        vm.expectEmit(address(queue));
        emit IRedemptionQueueV3.NoticePeriodChanged(NOTICE, 14 days);
        vm.prank(attacker); // anyone may apply
        queue.applyNoticePeriod();
        assertEq(queue.noticePeriod(), 14 days);
        (, at) = queue.pendingNoticePeriod();
        assertEq(at, 0);
    }

    function test_notice_proposingCurrentValueDropsPending() public {
        vm.startPrank(poolOwner);
        queue.proposeNoticePeriod(1 days);
        vm.expectEmit(address(queue));
        emit IRedemptionQueueV3.NoticePeriodChangeProposed(NOTICE, 0);
        queue.proposeNoticePeriod(NOTICE);
        vm.stopPrank();
        (, uint64 at) = queue.pendingNoticePeriod();
        assertEq(at, 0);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.NoPendingChange.selector, bytes32("noticePeriod")));
        queue.applyNoticePeriod();
    }

    function test_notice_newProposalRestartsDelay() public {
        vm.prank(poolOwner);
        queue.proposeNoticePeriod(1 days);
        vm.warp(block.timestamp + 5 days);
        vm.prank(poolOwner);
        queue.proposeNoticePeriod(2 days);
        (, uint64 at) = queue.pendingNoticePeriod();
        assertEq(at, block.timestamp + CHANGE_DELAY + NOTICE);
    }

    /// NTC-7: the delay is the pool's `changeDelay`, read from PoolCore at the proposal.
    function test_notice_delayIsThePoolsChangeDelay() public {
        core.setChangeDelay(30 days);
        vm.prank(poolOwner);
        queue.proposeNoticePeriod(1 days);
        (, uint64 at) = queue.pendingNoticePeriod();
        assertEq(at, block.timestamp + 30 days + NOTICE);
        // The delay of a pending proposal is the one read when it was made.
        core.setChangeDelay(CHANGE_DELAY);
        vm.warp(at - 1);
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ChangeTimelocked.selector, bytes32("noticePeriod"), at, uint64(at - 1))
        );
        queue.applyNoticePeriod();
        vm.warp(at);
        queue.applyNoticePeriod();
        assertEq(queue.noticePeriod(), 1 days);
    }

    function test_notice_changeCannotShortenPromisedWait() public {
        // A borrower reads the horizon; the owner then shortens the notice period to zero.
        uint64 promised = queue.noticeHorizon();
        assertEq(promised, block.timestamp + NOTICE);
        vm.prank(poolOwner);
        queue.proposeNoticePeriod(0);
        assertGe(queue.noticeHorizon(), promised);
        // Every request from now on, before and after the change applies, matures at or after it.
        for (uint256 step; step < 14; ++step) {
            vm.warp(START + (step + 1) * 1 days);
            if (step == 12) queue.applyNoticePeriod();
            (, uint64 matureAt) = senior.requestRedeem(alice, alice, 1, 0);
            assertGe(matureAt, promised);
        }
        assertEq(queue.noticePeriod(), 0);
    }

    function test_notice_changeKeepsExistingRequests() public {
        uint256 id = _redeem(Tranche.SENIOR, alice, SHARES);
        uint64 m = _req(id).matureAt;
        vm.prank(poolOwner);
        queue.proposeNoticePeriod(60 days);
        vm.warp(block.timestamp + CHANGE_DELAY + NOTICE);
        queue.applyNoticePeriod();
        assertEq(_req(id).matureAt, m);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    function test_views_activeAndControlledIds() public {
        uint256 a;
        uint256 b;
        uint256 c;
        (a,) = senior.requestRedeem(alice, carol, SHARES, 0);
        (b,) = junior.requestRedeem(bob, carol, SHARES, 0);
        (c,) = senior.requestRedeem(alice, alice, SHARES, 0);
        assertEq(queue.activeRequestCount(alice), 2);
        assertEq(queue.controlledRequestCount(carol), 2);
        uint256[] memory ids = queue.controlledRequestIds(carol, 0, 10);
        assertEq(ids.length, 2);
        assertEq(ids[0], a);
        assertEq(ids[1], b);
        ids = queue.controlledRequestIds(carol, 1, 10);
        assertEq(ids.length, 1);
        assertEq(ids[0], b);
        assertEq(queue.controlledRequestIds(carol, 2, 10).length, 0);
        ids = queue.activeRequestIds(alice, 0, 1);
        assertEq(ids.length, 1);
        senior.cancelRedeemRequest(a);
        ids = queue.activeRequestIds(alice, 0, 10);
        assertEq(ids.length, 1);
        assertEq(ids[0], c);
        assertEq(queue.controlledRequestCount(carol), 1);
        assertEq(queue.activeRequestIds(alice, 5, 10).length, 0);
    }

    function test_views_getRequestUnknownReverts() public {
        vm.expectRevert(abi.encodeWithSelector(IRedemptionQueueV3.RequestNotFound.selector, 0));
        queue.getRequest(0);
        vm.expectRevert(abi.encodeWithSelector(IRedemptionQueueV3.RequestNotFound.selector, 1));
        queue.getRequest(1);
    }

    function test_views_nextMaturityDayAcrossTranches() public {
        _redeemDelay(Tranche.SENIOR, alice, SHARES, 20 days);
        uint256 j = _redeem(Tranche.JUNIOR, bob, SHARES);
        assertEq(queue.nextMaturityDay(), 20_008);
        junior.cancelRedeemRequest(j);
        assertEq(queue.nextMaturityDay(), 20_021);
    }

    function test_views_pendingMaturingByAcrossBitmapWords() public {
        // Buckets far apart, across several 256-day bitmap words.
        _redeem(Tranche.SENIOR, alice, 1);
        _redeemDelay(Tranche.SENIOR, alice, 2, 300 days);
        _redeemDelay(Tranche.SENIOR, alice, 4, 365 days);
        assertEq(queue.pendingSharesMaturingBy(Tranche.SENIOR, 20_007 days), 0);
        assertEq(queue.pendingSharesMaturingBy(Tranche.SENIOR, 20_008 days), 1);
        assertEq(queue.pendingSharesMaturingBy(Tranche.SENIOR, 20_301 days), 3);
        assertEq(queue.pendingSharesMaturingBy(Tranche.SENIOR, 20_366 days - 1), 3);
        assertEq(queue.pendingSharesMaturingBy(Tranche.SENIOR, 20_366 days), 7);
        assertEq(queue.pendingSharesMaturingBy(Tranche.JUNIOR, type(uint64).max), 0);
    }

    function test_queueHoldsNoAssetsAndNoShares() public {
        _fund(10 * SHARES);
        uint256 id = _redeem(Tranche.SENIOR, alice, SHARES);
        _switch(bob, SHARES);
        _warpToMaturity(id);
        core.processRedemptions(10);
        assertEq(asset.balanceOf(address(queue)), 0);
        assertEq(senior.balanceOf(address(queue)), 0);
        assertEq(junior.balanceOf(address(queue)), 0);
    }
}
