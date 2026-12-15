// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {QueueTestBase} from "./QueueTestBase.sol";
import {IRedemptionQueueV3} from "contracts/interfaces/IRedemptionQueueV3.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";

/// @notice The bugs the V2.2 queue tests guard against, restated for the V3 queue. Each test
///         names the V2.2 file it replaces; the V2.2 files keep running against the reference copy.
contract NoticeFifoQueueRegressionsTest is QueueTestBase {
    // ------------------------------------------------------------------
    // TestRedemptionQueueStealing: nobody can queue, cancel or claim another account's shares.
    // ------------------------------------------------------------------

    function test_regression_stealing_onlyVaultsRecordRequests() public {
        vm.startPrank(attacker);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, attacker, PoolRoles.TRANCHE_VAULT));
        queue.requestRedeem(alice, attacker, SHARES, 0);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, attacker, PoolRoles.TRANCHE_VAULT));
        queue.requestSwitch(alice, attacker, SHARES, 0);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, attacker, PoolRoles.TRANCHE_VAULT));
        queue.claimShares(alice, attacker, 1);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, attacker, PoolRoles.TRANCHE_VAULT));
        queue.claimAssets(alice, attacker, 1);
        vm.stopPrank();
    }

    function test_regression_stealing_claimsTakeOnlyTheControllersRequests() public {
        _fund(10 * SHARES);
        uint256 victim = _redeem(Tranche.SENIOR, alice, SHARES);
        uint256 own = _redeem(Tranche.SENIOR, attacker, 1);
        _warpToMaturity(victim);
        core.processRedemptions(10);
        // The attacker can claim its own one share, and nothing of alice's.
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("shares"), 2, 0, 1));
        senior.claimShares(attacker, attacker, 2);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("assets"), 2, 0, 1));
        senior.claimAssets(attacker, attacker, 2);
        senior.claimShares(attacker, attacker, 1);
        assertEq(_req(own).settledShares, 0);
        assertEq(_req(victim).settledShares, SHARES);
        assertEq(core.pendingClaims(victim), SHARES);
    }

    function test_regression_stealing_cancelReturnsSharesToOwnerNotController() public {
        // The attacker controls a request on alice's shares (alice named it): cancelling sends
        // the shares back to alice, never to the attacker.
        uint256 id;
        (id,) = junior.requestRedeem(alice, attacker, SHARES, 0);
        uint256 before = junior.balanceOf(attacker);
        junior.cancelRedeemRequest(id);
        assertEq(junior.balanceOf(attacker), before);
        assertEq(junior.balanceOf(alice), 100 * SHARES);
    }

    // ------------------------------------------------------------------
    // TestRedemptionQueueOverwrite: cancelling first, middle or last never overwrites another
    // request, and FIFO order survives.
    // ------------------------------------------------------------------

    function test_regression_overwrite_cancelFirstMiddleLastKeepsOthersAndOrder() public {
        uint256[5] memory ids;
        address[5] memory owners = [alice, bob, carol, alice, bob];
        for (uint256 i; i < 5; ++i) {
            ids[i] = _redeem(Tranche.SENIOR, owners[i], (i + 1) * SHARES);
        }
        senior.cancelRedeemRequest(ids[0]);
        senior.cancelRedeemRequest(ids[2]);
        senior.cancelRedeemRequest(ids[4]);
        // A new request gets a new id and overwrites nothing.
        uint256 fresh = _redeem(Tranche.SENIOR, carol, 7 * SHARES);
        assertEq(fresh, 6);
        assertEq(_req(ids[1]).owner, bob);
        assertEq(_req(ids[1]).pendingShares, 2 * SHARES);
        assertEq(_req(ids[3]).owner, alice);
        assertEq(_req(ids[3]).pendingShares, 4 * SHARES);
        assertEq(_req(ids[0]).owner, alice, "a closed request keeps its last state");
        assertEq(_req(ids[0]).pendingShares, 0);
        assertEq(queue.totalPendingShares(Tranche.SENIOR), 13 * SHARES);
        // Cash for exactly the first remaining request: FIFO picks ids[1].
        _fund(2 * SHARES);
        _warpToMaturity(fresh);
        core.processRedemptions(10);
        assertEq(_req(ids[1]).pendingShares, 0);
        assertEq(_req(ids[3]).pendingShares, 4 * SHARES);
        assertEq(_req(fresh).pendingShares, 7 * SHARES);
    }

    // ------------------------------------------------------------------
    // TestRedemptionQueueOversizedRequest: nothing settles beyond what the request holds.
    // ------------------------------------------------------------------

    function test_regression_oversized_settlementNeverExceedsRequest() public {
        _fund(1_000 * SHARES);
        uint256 id = _redeem(Tranche.JUNIOR, alice, SHARES);
        _warpToMaturity(id);
        uint256 supplyBefore = junior.totalSupply();
        (uint256 assets, uint256 burned) = core.processRedemptions(10);
        assertEq(burned, SHARES);
        assertEq(assets, SHARES);
        assertEq(supplyBefore - junior.totalSupply(), SHARES);
        // A second pass finds nothing.
        (assets, burned) = core.processRedemptions(10);
        assertEq(burned, 0);
        // Claims are bounded by what settled.
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("shares"), SHARES + 1, 0, SHARES)
        );
        junior.claimShares(alice, alice, SHARES + 1);
    }

    function test_regression_oversized_vaultCannotQueueMoreThanOwned() public {
        // The vault takes the shares before the queue records anything.
        vm.expectRevert();
        senior.requestRedeem(alice, alice, 101 * SHARES, 0);
        assertEq(queue.totalPendingShares(Tranche.SENIOR), 0);
    }

    // ------------------------------------------------------------------
    // TestQueueRoundingUnderflow: rounding a claim up in shares never underflows.
    // ------------------------------------------------------------------

    function test_regression_roundingUnderflow_claimAssetsOffPeg() public {
        _fund(1_000 * SHARES);
        core.setPrice(Tranche.SENIOR, 1e18 + 7); // price just off 1:1
        uint256 a = _redeem(Tranche.SENIOR, alice, 3);
        uint256 b = _redeem(Tranche.SENIOR, alice, SHARES + 1);
        _warpToMaturity(b);
        core.processRedemptions(10);
        uint256 total = queue.claimableAssets(Tranche.SENIOR, alice);
        // Small claims that each round the shares up, then the rest in one go.
        senior.claimAssets(alice, alice, 1);
        senior.claimAssets(alice, alice, 1);
        senior.claimAssets(alice, alice, 2);
        senior.claimAssets(alice, alice, queue.claimableAssets(Tranche.SENIOR, alice));
        assertEq(asset.balanceOf(alice), total);
        assertEq(queue.claimableShares(Tranche.SENIOR, alice), 0);
        assertEq(core.pendingClaims(a) + core.pendingClaims(b), 0);
        assertEq(queue.activeRequestCount(alice), 0);
    }

    function testFuzz_regression_roundingUnderflow_mixedClaims(uint96 shares, uint64 priceWad, uint96 firstCut) public {
        shares = uint96(bound(shares, 2, 1e30));
        priceWad = uint64(bound(priceWad, 1e15, 1e19));
        _fund(uint256(shares) * 20);
        core.setPrice(Tranche.JUNIOR, priceWad);
        junior.mint(alice, shares);
        uint256 id = _redeem(Tranche.JUNIOR, alice, shares);
        _warpToMaturity(id);
        core.processRedemptions(1);
        uint256 claimTotal = core.pendingClaims(id);
        vm.assume(claimTotal > 1);
        uint256 cut = bound(firstCut, 1, claimTotal - 1);
        uint256 used = junior.claimAssets(alice, alice, cut);
        assertLt(used, shares, "a settled share stays with the claim that is left");
        assertEq(queue.claimableAssets(Tranche.JUNIOR, alice), claimTotal - cut);
        junior.claimShares(alice, alice, queue.claimableShares(Tranche.JUNIOR, alice));
        assertEq(asset.balanceOf(alice), claimTotal);
        assertEq(core.pendingClaims(id), 0);
        assertEq(queue.claimableAssets(Tranche.JUNIOR, alice), 0);
    }

    // ------------------------------------------------------------------
    // TestQueueIndexBug: cancelling the head after a partial pass removes the right request.
    // ------------------------------------------------------------------

    function test_regression_indexBug_cancelHeadAfterPartialPass() public {
        _fund(SHARES);
        uint256 first = _redeem(Tranche.JUNIOR, alice, SHARES);
        uint256 second = _redeem(Tranche.JUNIOR, bob, SHARES);
        uint256 third = _redeem(Tranche.JUNIOR, carol, SHARES);
        _warpToMaturity(first);
        core.processRedemptions(10); // first settles, second waits: second is now the head
        junior.cancelRedeemRequest(second);
        assertEq(_req(second).pendingShares, 0);
        assertEq(_req(third).pendingShares, SHARES, "the cancellation hit the right request");
        _fund(SHARES);
        core.processRedemptions(10);
        assertEq(_req(third).pendingShares, 0, "processing continues past the cancelled head");
        assertEq(_req(first).settledShares, SHARES);
    }

    // ------------------------------------------------------------------
    // TestRedemptionQueueInsufficientFunds: a request that cannot settle does not stop the
    // ones behind it, and an owner cannot move queued shares away.
    // ------------------------------------------------------------------

    function test_regression_insufficientFunds_ownerCannotMoveQueuedShares() public {
        _fund(10 * SHARES);
        uint256 id = _redeem(Tranche.SENIOR, alice, SHARES);
        // Alice transfers everything she still holds; the queued shares are the vault's.
        vm.startPrank(alice);
        senior.transfer(bob, senior.balanceOf(alice));
        vm.stopPrank();
        assertEq(senior.balanceOf(address(senior)), SHARES);
        _warpToMaturity(id);
        core.processRedemptions(10);
        assertEq(_req(id).settledShares, SHARES);
    }

    function test_regression_insufficientFunds_unsettleableRequestDoesNotBlockOthers() public {
        _fund(10 * SHARES);
        uint256 s = _redeem(Tranche.SENIOR, alice, SHARES);
        uint256 j1 = _redeem(Tranche.JUNIOR, bob, SHARES);
        uint256 j2 = _redeem(Tranche.JUNIOR, carol, SHARES);
        core.setZeroCapital(Tranche.SENIOR, true); // Senior cannot settle
        core.setSettleRoom(Tranche.JUNIOR, SHARES / 2); // Junior minimum caps Junior
        _warpToMaturity(j2);
        core.processRedemptions(10);
        assertEq(_req(s).pendingShares, SHARES);
        assertEq(_req(j1).pendingShares, SHARES / 2);
        assertEq(_req(j2).pendingShares, SHARES, "cap reached: nothing left for j2, but j2 was visited");
        core.setSettleRoom(Tranche.JUNIOR, type(uint256).max);
        core.processRedemptions(10);
        assertEq(_req(j1).pendingShares, 0);
        assertEq(_req(j2).pendingShares, 0);
    }

    // ------------------------------------------------------------------
    // TestRedemptionQueueLimit: V3 has no queue cap; each pass is bounded by maxRequests.
    // ------------------------------------------------------------------

    function test_regression_limit_noCapAndBoundedPasses() public {
        uint256 n = 600; // above the V2.2 default cap of 500
        for (uint256 i; i < n; ++i) {
            _redeem(Tranche.JUNIOR, alice, 1);
        }
        assertEq(queue.activeRequestCount(alice), n);
        assertEq(queue.totalPendingShares(Tranche.JUNIOR), n);
        _fund(n);
        _warpToMaturity(n);
        uint256 gasBefore = gasleft();
        (, uint256 burned) = core.processRedemptions(50);
        uint256 gasUsed = gasBefore - gasleft();
        assertEq(burned, 50);
        assertLt(gasUsed / 50, 150_000, "one bounded pass: gas per visited request, mock PoolCore included");
        uint256 passes = 1;
        while (queue.totalPendingShares(Tranche.JUNIOR) != 0) {
            core.processRedemptions(50);
            ++passes;
        }
        assertEq(passes, 12);
        assertEq(queue.nextMaturityDay(), 0);
    }
}
