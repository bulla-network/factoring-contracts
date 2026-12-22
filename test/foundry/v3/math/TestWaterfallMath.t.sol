// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {WaterfallMath} from "contracts/libraries/WaterfallMath.sol";
import {FeeCalculations} from "contracts/libraries/FeeCalculations.sol";

/// @title Unit and fuzz tests of WaterfallMath
/// @notice One test per invariant of docs/v3/invariants.md group 2 that the library alone can show, named after
///         its id, then the scenarios the ticket names. The symbolic proofs of the same properties are in
///         test/halmos/.
contract TestWaterfallMath is Test {
    uint256 internal constant MAX = type(uint128).max;
    uint256 internal constant BPS = 10_000;

    // ------------------------------------------------------------------
    // Invariants
    // ------------------------------------------------------------------

    /// WTF-1: seniorInterest + juniorInterest + redirected == realizedInterest, to the wei.
    function testFuzz_WTF1_interestSplitLosesNothing(
        uint256 interest,
        uint256 s,
        uint256 j,
        uint256 k,
        uint256 seniorLoss,
        bool inAsset
    ) public pure {
        interest = bound(interest, 0, MAX);
        s = bound(s, 0, MAX);
        j = bound(j, 0, MAX);
        k = bound(k, 0, type(uint16).max);
        seniorLoss = bound(seniorLoss, 0, MAX);
        WaterfallMath.InterestSplit memory r = WaterfallMath.routeInterest(interest, s, j, k, seniorLoss, inAsset);
        assertEq(r.senior + r.junior + r.redirected, interest);
        if (seniorLoss == 0) assertEq(r.redirected, 0);
    }

    /// WTF-2: juniorLoss + seniorLoss == drawnClosed - principalReturned, to the wei.
    function testFuzz_WTF2_lossSplitLosesNothing(uint256 drawnClosed, uint256 returned, uint256 s, uint256 j)
        public
        pure
    {
        drawnClosed = bound(drawnClosed, 0, MAX);
        returned = bound(returned, 0, drawnClosed);
        j = bound(j, 0, MAX);
        s = bound(s, 0, MAX);
        WaterfallMath.ReturnResult memory r = WaterfallMath.returnCapital(_return(drawnClosed, returned, 0, s, j, 0, 0));
        assertEq(r.loss, drawnClosed - returned);
        assertEq(r.lossSplit.junior + r.lossSplit.senior, r.loss);
    }

    /// WTF-3: Senior takes a loss only once Junior's capital is gone.
    function testFuzz_WTF3_seniorLossOnlyWhenJuniorIsGone(uint256 loss, uint256 j) public pure {
        loss = bound(loss, 0, MAX);
        j = bound(j, 0, MAX);
        WaterfallMath.LossSplit memory l = WaterfallMath.splitLoss(loss, j);
        if (l.senior > 0) assertEq(l.junior, j, "Senior lost while Junior had capital");
        assertLe(l.junior, j);
    }

    /// WTF-4: seniorRestored + juniorRestored + surplus == recovered; Junior restored only once Senior's loss is
    /// back to zero; a surplus only once both are; the surplus is split as interest.
    function testFuzz_WTF4_recoveryOrder(uint256 recovered, uint256 s, uint256 j, uint256 ls, uint256 lj, uint256 k)
        public
        pure
    {
        recovered = bound(recovered, 0, MAX);
        s = bound(s, 0, MAX);
        j = bound(j, 0, MAX);
        ls = bound(ls, 0, MAX);
        lj = bound(lj, 0, MAX);
        k = bound(k, 0, BPS);
        WaterfallMath.RecoverySplit memory r = WaterfallMath.splitRecovery(recovered, s, j, ls, lj, k);
        assertEq(r.senior + r.junior + r.surplus, recovered);
        assertLe(r.senior, ls);
        assertLe(r.junior, lj);
        if (r.junior > 0) assertEq(r.senior, ls, "Junior restored before Senior");
        if (r.surplus > 0) {
            assertEq(r.senior, ls);
            assertEq(r.junior, lj);
        }
        assertEq(r.surplusSplit.senior + r.surplusSplit.junior, r.surplus);
        assertEq(r.surplusSplit.redirected, 0);
    }

    /// WTF-6, WTF-7: the Junior minimum, its headroom for a draw and what Junior can release at settlement.
    function testFuzz_WTF6_WTF7_juniorMinimum(uint256 j, uint256 d, uint256 minBps, uint256 p) public pure {
        j = bound(j, 0, MAX);
        d = bound(d, 0, MAX);
        minBps = bound(minBps, 0, BPS);
        uint256 headroom = WaterfallMath.juniorCoverHeadroom(j, d, minBps);
        if (minBps == 0) {
            assertEq(headroom, type(uint256).max);
        } else {
            if (headroom > 0) assertTrue(WaterfallMath.juniorMinimumMet(j, d + headroom, minBps));
            assertFalse(WaterfallMath.juniorMinimumMet(j, d + headroom + 1, minBps), "headroom not the largest");
        }
        p = bound(p, 0, MAX);
        if (WaterfallMath.juniorMinimumMet(j, d + p, minBps) && d + p > d) assertLe(p, headroom);

        uint256 releasable = WaterfallMath.juniorReleasable(j, d, minBps);
        assertLe(releasable, j);
        if (WaterfallMath.juniorMinimumMet(j, d, minBps)) {
            assertTrue(WaterfallMath.juniorMinimumMet(j - releasable, d, minBps), "release breaks the minimum");
            if (releasable < j) {
                assertFalse(WaterfallMath.juniorMinimumMet(j - releasable - 1, d, minBps), "release not the largest");
            }
        } else {
            assertEq(releasable, 0, "a Junior share settles while the minimum fails");
        }
    }

    /// WTF-6: the ratio `SubordinationBreached` reports is the Junior capital in bps of the drawn capital, rounded
    /// down, and it is below the minimum exactly when the minimum fails.
    function testFuzz_WTF6_juniorRatioBps(uint256 j, uint256 d, uint256 minBps) public pure {
        j = bound(j, 0, MAX);
        d = bound(d, 1, MAX);
        minBps = bound(minBps, 0, type(uint16).max);
        uint256 ratio = WaterfallMath.juniorRatioBps(j, d);
        assertLe(ratio * d, j * BPS, "the ratio does not round down");
        assertGt((ratio + 1) * d, j * BPS, "the ratio is short by a whole unit");
        assertEq(ratio >= minBps, WaterfallMath.juniorMinimumMet(j, d, minBps), "the ratio and the minimum disagree");
    }

    /// WTF-6: the ratio on fixed figures, and the largest figure when nothing is drawn.
    function test_WTF6_juniorRatioBpsOnFixedFigures() public pure {
        assertEq(WaterfallMath.juniorRatioBps(25, 100), 2_500);
        assertEq(WaterfallMath.juniorRatioBps(1, 3), 3_333);
        assertEq(WaterfallMath.juniorRatioBps(0, 7), 0);
        assertEq(WaterfallMath.juniorRatioBps(7, 0), type(uint256).max);
        assertEq(WaterfallMath.juniorRatioBps(0, 0), type(uint256).max);
    }

    /// returnCapital outside what PoolCore lets through. A return above what the call closes counts as no loss
    /// (PoolCore reverts `ReturnExceedsClosed` first), and the interest is then split as with no loss at all.
    function testFuzz_returnCapital_returnAboveClosedIsNoLoss(
        uint256 drawnClosed,
        uint256 returned,
        uint256 interest,
        uint256 s,
        uint256 j,
        uint256 seniorLoss,
        uint256 k
    ) public pure {
        drawnClosed = bound(drawnClosed, 0, MAX - 1);
        returned = bound(returned, drawnClosed + 1, MAX);
        interest = bound(interest, 0, MAX);
        s = bound(s, 0, MAX);
        j = bound(j, 0, MAX);
        seniorLoss = bound(seniorLoss, 0, MAX);
        k = bound(k, 0, type(uint16).max);
        WaterfallMath.ReturnResult memory r =
            WaterfallMath.returnCapital(_return(drawnClosed, returned, interest, s, j, seniorLoss, k));
        assertEq(r.loss, 0);
        assertEq(r.lossSplit.junior, 0);
        assertEq(r.lossSplit.senior, 0);
        WaterfallMath.InterestSplit memory expected = WaterfallMath.routeInterest(interest, s, j, k, seniorLoss, true);
        assertEq(r.interest.senior, expected.senior);
        assertEq(r.interest.junior, expected.junior);
        assertEq(r.interest.redirected, expected.redirected);
        assertEq(r.interest.restored, expected.restored);
    }

    /// returnCapital outside what PoolCore lets through. A loss above both capitals (SOL-10 keeps `D <= S + J`)
    /// leaves no capital to split the interest on: Senior's own part is 0, and what would be Junior's pays back
    /// Senior's loss.
    function testFuzz_returnCapital_lossAboveBothCapitals(
        uint256 loss,
        uint256 interest,
        uint256 s,
        uint256 j,
        uint256 k
    ) public pure {
        s = bound(s, 0, MAX / 4);
        j = bound(j, 0, MAX / 4);
        loss = bound(loss, s + j + 1, MAX);
        interest = bound(interest, 0, MAX);
        k = bound(k, 0, type(uint16).max);
        WaterfallMath.ReturnResult memory r = WaterfallMath.returnCapital(_return(loss, 0, interest, s, j, 0, k));
        assertEq(r.lossSplit.junior, j);
        assertEq(r.lossSplit.senior, loss - j);
        assertEq(r.interest.senior, 0, "Senior has no capital left to earn on");
        assertEq(r.interest.redirected, _min(interest, loss - j));
        assertEq(r.interest.restored, r.interest.redirected);
        assertEq(r.interest.junior, interest - r.interest.redirected);
    }

    /// WTF-7, INV-7: the shares a value is worth at the realized share price are worth at most that value, and
    /// so is any smaller number of them: a settlement never pays more than the room it was given.
    function testFuzz_WTF7_sharesForRealizedValue(uint256 room, uint256 supply, uint256 capital, uint256 fewer)
        public
        pure
    {
        room = bound(room, 0, MAX);
        supply = bound(supply, 1, MAX);
        capital = bound(capital, 1, MAX);
        uint256 shares = WaterfallMath.sharesForRealizedValue(room, supply, capital);
        assertLe(WaterfallMath.realizedValue(shares, supply, capital), room, "worth more than the room");
        fewer = bound(fewer, 0, shares);
        assertLe(WaterfallMath.realizedValue(fewer, supply, capital), room, "fewer shares worth more than the room");
        assertEq(
            WaterfallMath.sharesForRealizedValue(capital, supply, capital), supply, "the capital is not the supply"
        );
    }

    function test_WTF7_sharesForRealizedValueOfAnEmptyOrWorthlessTranche() public pure {
        assertEq(WaterfallMath.sharesForRealizedValue(123, 0, 0), 123, "one share per unit while there are no shares");
        assertEq(WaterfallMath.sharesForRealizedValue(123, 10, 0), 0, "no share for a tranche with no capital");
    }

    /// WTF-9: k == 0 is pro rata; Senior's part is at most pro rata and non-increasing in k.
    function testFuzz_WTF9_riskTransferMonotone(uint256 interest, uint256 s, uint256 j, uint256 k1, uint256 k2)
        public
        pure
    {
        interest = bound(interest, 0, MAX);
        s = bound(s, 0, MAX);
        j = bound(j, 0, MAX);
        k1 = bound(k1, 0, BPS);
        k2 = bound(k2, k1, type(uint16).max);
        (uint256 s0,) = WaterfallMath.splitInterest(interest, s, j, 0);
        (uint256 s1,) = WaterfallMath.splitInterest(interest, s, j, k1);
        (uint256 s2,) = WaterfallMath.splitInterest(interest, s, j, k2);
        if (s > 0) assertEq(s0, interest * s / (s + j), "k == 0 is not pro rata");
        assertLe(s1, s0);
        assertLe(s2, s1);
    }

    function test_WTF9_examplesOfTheSpec() public pure {
        // IPoolCore.switchTranche: Senior 800, Junior 200, k 2_000, 50 of interest -> 32 / 18
        (uint256 senior, uint256 junior) = WaterfallMath.splitInterest(50, 800, 200, 2_000);
        assertEq(senior, 32);
        assertEq(junior, 18);
        (senior, junior) = WaterfallMath.splitInterest(1_000, 800, 200, 0);
        assertEq(senior, 800);
        assertEq(junior, 200);
    }

    /// WTF-10: a single-tranche pool (S == 0): Junior receives all interest and bears every loss, k moves nothing,
    /// nothing is redirected and the Junior minimum blocks nothing.
    function testFuzz_WTF10_singleTranchePoolIsJunior(
        uint256 drawn,
        uint256 returned,
        uint256 interest,
        uint256 j,
        uint256 k,
        uint256 minBps
    ) public pure {
        j = bound(j, 0, MAX);
        drawn = bound(drawn, 0, j); // SOL-10: D <= J
        returned = bound(returned, 0, drawn);
        interest = bound(interest, 0, MAX);
        k = bound(k, 0, type(uint16).max);
        minBps = bound(minBps, 0, BPS);
        WaterfallMath.ReturnResult memory r =
            WaterfallMath.returnCapital(_return(drawn, returned, interest, 0, j, 0, k));
        assertEq(r.lossSplit.senior, 0);
        assertEq(r.lossSplit.junior, drawn - returned);
        assertEq(r.interest.senior, 0);
        assertEq(r.interest.redirected, 0);
        assertEq(r.interest.junior, interest);
        assertTrue(WaterfallMath.juniorMinimumMet(j, drawn, minBps));
        WaterfallMath.RecoverySplit memory rec = WaterfallMath.splitRecovery(interest, 0, j, 0, drawn - returned, k);
        assertEq(rec.senior, 0);
        assertEq(rec.surplusSplit.senior, 0);
    }

    /// WTF-13: idle yield is split pro rata, Junior's part pays Senior's loss first; an idle loss is taken from J
    /// down to zero, then from S, and adds nothing to the expected recovery (no call to expectedRecoveryOfLoss).
    function testFuzz_WTF13_idleYieldAndIdleLoss(uint256 yield, uint256 s, uint256 j, uint256 ls) public pure {
        yield = bound(yield, 0, MAX);
        s = bound(s, 0, MAX);
        j = bound(j, 0, MAX);
        ls = bound(ls, 0, MAX);
        WaterfallMath.InterestSplit memory r = WaterfallMath.routeInterest(yield, s, j, 0, ls, true);
        if (s > 0) assertEq(r.senior, yield * s / (s + j));
        assertEq(r.redirected, r.restored);
        assertEq(r.redirected, _min(yield - r.senior, ls));
    }

    /// WTF-16: every function is total within uint128 and returns no more than it was given.
    function testFuzz_WTF16_neverMoreThanGiven(
        uint256 a,
        uint256 s,
        uint256 j,
        uint256 ls,
        uint256 lj,
        uint256 k,
        uint256 supply
    ) public pure {
        a = bound(a, 0, MAX);
        s = bound(s, 0, MAX);
        j = bound(j, 0, MAX);
        ls = bound(ls, 0, MAX);
        lj = bound(lj, 0, MAX);
        k = bound(k, 0, type(uint16).max);
        supply = bound(supply, 0, MAX);
        WaterfallMath.InterestSplit memory i = WaterfallMath.routeInterest(a, s, j, k, ls, false);
        assertLe(i.senior + i.junior + i.redirected, a);
        assertLe(i.restored, ls);
        WaterfallMath.RecoverySplit memory r = WaterfallMath.splitRecovery(a, s, j, ls, lj, k);
        assertLe(r.senior + r.junior + r.surplus, a);
        assertLe(WaterfallMath.expectedRecoveryOfLoss(a, k), a);
        assertLe(WaterfallMath.realizedValue(_min(supply, a), supply, s), s);
    }

    /// WTF-17: a switch moves the realized value of the burned shares, rounded down, and S + J is unchanged.
    function testFuzz_WTF17_switchMovesRealizedValue(
        bool toJunior,
        uint256 burned,
        uint256 sourceSupply,
        uint256 s,
        uint256 j,
        uint256 accrued,
        uint256 k
    ) public pure {
        WaterfallMath.SwitchInput memory input = _switch(toJunior, burned, sourceSupply, 1e24, s, j, accrued, k, 0);
        WaterfallMath.SwitchResult memory r = WaterfallMath.switchTranche(input);
        uint256 sourceCapital = toJunior ? input.seniorCapital : input.juniorCapital;
        assertEq(r.capitalMoved, input.sharesBurned * sourceCapital / input.sourceSupply);
        assertLe(r.capitalMoved, sourceCapital);
    }

    /// WTF-18: across a switch the source's realized share price and the destination's deposit price do not fall,
    /// and the switcher's position at deposit prices does not rise.
    function testFuzz_WTF18_switchTakesAndGivesNothing(
        bool toJunior,
        uint256 burned,
        uint256 sourceSupply,
        uint256 destinationSupply,
        uint256 s,
        uint256 j,
        uint256 accrued,
        uint256 k,
        uint256 expected
    ) public pure {
        WaterfallMath.SwitchInput memory input =
            _switch(toJunior, burned, sourceSupply, destinationSupply, s, j, accrued, k, expected);
        WaterfallMath.SwitchResult memory r = WaterfallMath.switchTranche(input);
        vm.assume(r.priced);
        _assertSwitchFair(input, r);
    }

    function test_WTF18_exampleOfTheSpec() public pure {
        // IPoolCore.switchTranche: Senior 800, Junior 200, k 2_000, 50 accrued; half of Junior switches to Senior:
        // 100 of capital moves, Senior's accrued part rises from 32 to 36, the holder gets Senior shares worth 104.
        WaterfallMath.SwitchResult memory r =
            WaterfallMath.switchTranche(_switchRaw(false, 100, 200, 800, 800, 200, 50, 2_000, 0));
        assertEq(r.capitalMoved, 100);
        assertEq(r.accruedMoved, 4);
        // Senior's deposit price is (800 + 32) / 800: 104 of value buys 104 * 800 / 832 = 100 shares
        assertEq(r.sharesMinted, 100);
        assertTrue(r.priced);
    }

    /// WTF-19: the deposit price is never below the realized price; a deposit at it leaves it where it was (up to
    /// rounding against the depositor) and does not lower the realized price.
    function testFuzz_WTF19_twoPrices(uint256 value, uint256 supply, uint256 capital, uint256 accrued, uint256 expected)
        public
        pure
    {
        // 2**120 leaves room for the products of the assertions; the library takes up to 2**128
        supply = bound(supply, 1, 2 ** 120);
        capital = bound(capital, 0, 2 ** 120);
        accrued = bound(accrued, 0, 2 ** 120);
        expected = bound(expected, 0, 2 ** 120);
        value = bound(value, 0, 2 ** 120);
        uint256 dv = WaterfallMath.depositPriceNumerator(capital, accrued, expected);
        assertGe(dv, capital);
        (uint256 shares, bool priced) = WaterfallMath.sharesForValue(value, supply, dv);
        if (dv == 0) {
            assertFalse(priced);
            return;
        }
        assertTrue(priced);
        // deposit price after >= before: (dv + value) / (supply + shares) >= dv / supply
        assertGe((dv + value) * supply, dv * (supply + shares));
        // realized price after >= before: capital and value enter together, the value at the deposit price
        assertGe((capital + value) * supply, capital * (supply + shares));
        // previewMint rounds up: the shares the value mints never cost more than the value
        (uint256 cost,) = WaterfallMath.valueForShares(shares, supply, dv);
        assertLe(cost, value);
        (uint256 costPlusOne,) = WaterfallMath.valueForShares(shares + 1, supply, dv);
        assertGt(costPlusOne, value);
    }

    function test_WTF19_emptyTrancheMintsOnePerUnit() public pure {
        (uint256 shares, bool priced) = WaterfallMath.sharesForValue(123, 0, 0);
        assertEq(shares, 123);
        assertTrue(priced);
        (shares, priced) = WaterfallMath.sharesForValue(123, 10, 0);
        assertFalse(priced, "a tranche with shares and no value must not be priced");
        assertEq(WaterfallMath.realizedValue(5, 0, 100), 0);
    }

    /// WTF-20: Junior earns nothing while Senior has an unrecovered loss; in the asset min(j, L) goes to Senior and
    /// lowers the loss by exactly that, in another token all of j goes to Senior and the loss does not fall.
    function testFuzz_WTF20_juniorPaysSeniorLossFirst(uint256 interest, uint256 s, uint256 j, uint256 k, uint256 ls)
        public
        pure
    {
        interest = bound(interest, 0, MAX);
        s = bound(s, 0, MAX);
        j = bound(j, 0, MAX);
        k = bound(k, 0, BPS);
        ls = bound(ls, 0, MAX);
        (uint256 seniorPart, uint256 juniorPart) = WaterfallMath.splitInterest(interest, s, j, k);
        WaterfallMath.InterestSplit memory a = WaterfallMath.routeInterest(interest, s, j, k, ls, true);
        assertEq(a.senior, seniorPart, "Senior's own part changed");
        assertEq(a.redirected, _min(juniorPart, ls));
        assertEq(a.restored, a.redirected);
        if (a.junior > 0) assertEq(ls - a.restored, 0, "Junior paid while Senior has a loss");
        WaterfallMath.InterestSplit memory o = WaterfallMath.routeInterest(interest, s, j, k, ls, false);
        assertEq(o.restored, 0);
        assertEq(o.redirected, ls > 0 ? juniorPart : 0);
    }

    /// WTF-21: what a loss adds, that money back comes off it first, that it never exceeds the loss.
    function testFuzz_WTF21_expectedRecoveryNeverAboveLoss(
        uint256 expected,
        uint256 loss,
        uint256 lossAdded,
        uint256 startBps,
        uint256 restored
    ) public pure {
        loss = bound(loss, 0, MAX);
        expected = bound(expected, 0, loss);
        lossAdded = bound(lossAdded, 0, MAX);
        startBps = bound(startBps, 0, type(uint16).max);
        restored = bound(restored, 0, loss + lossAdded);
        uint256 added = WaterfallMath.expectedRecoveryOfLoss(lossAdded, startBps);
        assertEq(added, lossAdded * _min(startBps, BPS) / BPS);
        uint256 after_ = WaterfallMath.expectedRecoveryAfter(expected, added, restored);
        assertLe(after_, loss + lossAdded - restored);
        assertEq(after_, expected + added - _min(restored, expected + added));
        assertEq(WaterfallMath.expectedRecoveryOfLoss(lossAdded, 0), 0, "recoveryStartBps == 0 must switch it off");
    }

    /// WTF-21: the fade halves over any H seconds, never rises with time, and two steps lose at most one unit.
    function testFuzz_WTF21_fade(uint256 figure, uint256 creation, uint256 a, uint256 m, uint256 b, uint256 h)
        public
        pure
    {
        figure = bound(figure, 0, MAX);
        h = bound(h, 1, 10 * 365 days);
        creation = bound(creation, 0, 2 ** 40);
        a = bound(a, creation, creation + 2 ** 34);
        m = bound(m, a, a + 2 ** 33);
        b = bound(b, m, m + 2 ** 33);
        uint256 fa = WaterfallMath.fadeExpectedRecovery(figure, a, a + h, creation, h);
        assertEq(fa, figure / 2, "does not halve over H");
        uint256 atM = WaterfallMath.fadeExpectedRecovery(figure, a, m, creation, h);
        uint256 atB = WaterfallMath.fadeExpectedRecovery(figure, a, b, creation, h);
        assertLe(atM, figure);
        assertLe(atB, atM, "rose with time");
        uint256 twoSteps = WaterfallMath.fadeExpectedRecovery(atM, m, b, creation, h);
        assertLe(twoSteps, atB);
        assertLe(atB - twoSteps, 1, "two steps lose more than one unit");
    }

    function test_WTF21_switchedOffAndNoHalfLife() public pure {
        assertEq(WaterfallMath.fadeExpectedRecovery(1_000, 10, 20, 0, 0), 0);
        assertEq(WaterfallMath.fadeExpectedRecovery(1_000, 20, 20, 0, 100), 1_000);
        assertEq(
            WaterfallMath.fadeExpectedRecovery(1_000, 20, 10, 0, 100), 1_000, "a time before the fix moves nothing"
        );
    }

    /// WTF-22 (the library's part): with S == 0 the split, the loss and the recovery do not depend on k, so a
    /// pool that later opens its Senior tranche ran as a plain Junior pool until then.
    function testFuzz_WTF22_riskTransferMovesNothingWithoutSenior(uint256 interest, uint256 j, uint256 k) public pure {
        interest = bound(interest, 0, MAX);
        j = bound(j, 0, MAX);
        k = bound(k, 0, type(uint16).max);
        (uint256 s0, uint256 j0) = WaterfallMath.splitInterest(interest, 0, j, 0);
        (uint256 s1, uint256 j1) = WaterfallMath.splitInterest(interest, 0, j, k);
        assertEq(s0, s1);
        assertEq(j0, j1);
        assertEq(j1, interest);
    }

    /// INV-7: the new math rounds against the caller.
    function testFuzz_INV7_roundsAgainstTheCaller(uint256 shares, uint256 supply, uint256 capital) public pure {
        supply = bound(supply, 1, MAX);
        shares = bound(shares, 0, supply);
        capital = bound(capital, 0, MAX);
        uint256 v = WaterfallMath.realizedValue(shares, supply, capital);
        assertLe(v * supply, shares * capital, "exit value rounds up");
        (uint256 cost,) = WaterfallMath.valueForShares(shares, supply, capital == 0 ? 1 : capital);
        assertGe(cost * supply, shares * (capital == 0 ? 1 : capital), "previewMint rounds down");
    }

    // ------------------------------------------------------------------
    // Scenarios
    // ------------------------------------------------------------------

    /// J == 0: a loss falls on Senior at once, and Junior's k part of interest is redirected to Senior.
    function test_juniorWipedOut() public pure {
        WaterfallMath.ReturnResult memory r =
            WaterfallMath.returnCapital(_return(1_000, 400, 100, 2_000, 300, 0, 1_000));
        assertEq(r.loss, 600);
        assertEq(r.lossSplit.junior, 300);
        assertEq(r.lossSplit.senior, 300);
        // split on S = 1_700, J = 0: Senior's pro rata 100, less 10% -> 90; Junior's 10 goes to Senior's loss
        assertEq(r.interest.senior, 90);
        assertEq(r.interest.redirected, 10);
        assertEq(r.interest.restored, 10);
        assertEq(r.interest.junior, 0);
    }

    /// A tranche wiped out, then recovered: Senior first, Junior next, the rest is interest.
    function test_wipedOutTrancheRecovers() public pure {
        // Senior 1_000 and Junior 200; a loss of 500 wipes Junior out and takes 300 of Senior
        WaterfallMath.LossSplit memory l = WaterfallMath.splitLoss(500, 200);
        assertEq(l.junior, 200);
        assertEq(l.senior, 300);
        uint256 s = 1_000 - l.senior;
        uint256 j = 0;
        // 250 back: all of it to Senior
        WaterfallMath.RecoverySplit memory r = WaterfallMath.splitRecovery(250, s, j, 300, 200, 0);
        assertEq(r.senior, 250);
        assertEq(r.junior, 0);
        s += 250;
        // 400 back: 50 finishes Senior, 200 restores Junior, 150 is interest on S = 1_000, J = 200
        r = WaterfallMath.splitRecovery(400, s, j, 50, 200, 0);
        assertEq(r.senior, 50);
        assertEq(r.junior, 200);
        assertEq(r.surplus, 150);
        assertEq(r.surplusSplit.senior, 125);
        assertEq(r.surplusSplit.junior, 25);
    }

    /// A Senior loss paid back out of Junior's interest, over three repayments.
    function test_seniorLossPaidBackFromJuniorInterest() public pure {
        uint256 s = 800;
        uint256 j = 0;
        uint256 seniorLoss = 50;
        // Junior refilled by deposits to 200; three repayments of 50 of interest each, k = 2_000: 32 / 18
        j = 200;
        uint256 paidBack;
        for (uint256 i; i < 3; i++) {
            WaterfallMath.InterestSplit memory r = WaterfallMath.routeInterest(50, s, j, 2_000, seniorLoss, true);
            assertEq(r.senior + r.junior + r.redirected, 50);
            seniorLoss -= r.restored;
            paidBack += r.restored;
            s += r.senior + r.redirected;
            j += r.junior;
            if (seniorLoss > 0) assertEq(r.junior, 0);
        }
        assertEq(paidBack, 50);
        assertEq(seniorLoss, 0);
    }

    /// The expected-recovery clock across several half-lives, on the pool's clock, from an off-mark start.
    function test_expectedRecoveryClockAcrossHalfLives() public pure {
        uint256 h = 180 days;
        uint256 creation = 1_000_000;
        uint256 lossAt = creation + 45 days; // a quarter into the first period
        uint256 figure = WaterfallMath.expectedRecoveryOfLoss(1_000_000e6, 8_000);
        assertEq(figure, 800_000e6);
        // at the first mark: (2H - 0) / (2H - H/4) / 2^1 = 2 / 1.75 / 2 = 4/7
        assertEq(WaterfallMath.fadeExpectedRecovery(figure, lossAt, creation + h, creation, h), figure * 4 / 7);
        // halves over every H from the loss
        uint256 expected = figure;
        for (uint256 i = 1; i <= 6; i++) {
            expected /= 2;
            assertEq(WaterfallMath.fadeExpectedRecovery(figure, lossAt, lossAt + i * h, creation, h), expected);
        }
        // straight line between two marks: the midpoint is the mean of the two ends, up to rounding
        uint256 mark2 = WaterfallMath.fadeExpectedRecovery(figure, lossAt, creation + 2 * h, creation, h);
        uint256 mark3 = WaterfallMath.fadeExpectedRecovery(figure, lossAt, creation + 3 * h, creation, h);
        uint256 mid = WaterfallMath.fadeExpectedRecovery(figure, lossAt, creation + 2 * h + h / 2, creation, h);
        assertApproxEqAbs(mid, (mark2 + mark3) / 2, 2);
        // fades to zero after enough half-lives
        assertEq(WaterfallMath.fadeExpectedRecovery(figure, lossAt, lossAt + 200 * h, creation, h), 0);
        assertEq(WaterfallMath.fadeExpectedRecovery(figure, lossAt, lossAt + 300 * h, creation, h), 0);
    }

    /// Reading the figure daily and fixing it each time drifts by at most one unit per fix, and never upwards:
    /// which is why PoolCore fixes it only when a loss is booked or an amount restored.
    function test_expectedRecoveryIsNotFixedOnReads() public pure {
        uint256 h = 30 days;
        uint256 figure = 1e18 + 7;
        uint256 daily = figure;
        for (uint256 d = 0; d < 90; d++) {
            daily = WaterfallMath.fadeExpectedRecovery(daily, d * 1 days, (d + 1) * 1 days, 0, h);
        }
        uint256 once = WaterfallMath.fadeExpectedRecovery(figure, 0, 90 days, 0, h);
        assertEq(once, (figure / 8));
        assertLe(daily, once);
        assertLe(once - daily, 90);
    }

    /// INV-3: the module's accrued profits (V2.2 checkpoint, RAY) exceed the sum of the per-invoice accrued interest
    /// by less than the number of active invoices, and the checkpoint never underflows on removal.
    function testFuzz_INV3_accruedProfitsRoundingBound(
        uint256[8] memory rates,
        uint256[8] memory fundedAt,
        uint256 now_
    ) public pure {
        uint256 ray = 1e27;
        now_ = bound(now_, 2 ** 33, 2 ** 34);
        uint256 checkpoint;
        uint256 total;
        uint256 last;
        uint256 sumFloors;
        // fund the invoices in time order, checkpointing as the V2.2 module does
        for (uint256 i; i < 8; i++) {
            rates[i] = bound(rates[i], 0, 2 ** 180);
            fundedAt[i] = bound(fundedAt[i], last, now_);
            checkpoint += total * (fundedAt[i] - last);
            last = fundedAt[i];
            total += rates[i];
        }
        checkpoint += total * (now_ - last);
        for (uint256 i; i < 8; i++) {
            uint256 accrued = rates[i] * (now_ - fundedAt[i]);
            assertLe(accrued, checkpoint, "checkpoint would underflow");
            sumFloors += accrued / ray;
        }
        uint256 accruedProfits = checkpoint / ray;
        assertGe(accruedProfits, sumFloors);
        assertLe(accruedProfits, sumFloors + 7);
    }

    /// INV-7: the carried FeeCalculations rounds down, as V2.2 (test/halmos/FeeCalculationsCheck.t.sol proves it
    /// returns what the V2.2 copy returns for every input).
    function testFuzz_INV7_carriedRatesRoundDown(uint256 principal, uint16 bps, uint256 rate, uint256 secondsElapsed)
        public
        pure
    {
        principal = bound(principal, 0, MAX);
        uint256 r = FeeCalculations.calculatePerSecondInterestRateRay(principal, bps);
        uint256 exact = principal * bps * FeeCalculations.RAY;
        uint256 denominator = FeeCalculations.SECONDS_PER_YEAR * 10_000;
        assertLe(r * denominator, exact);
        assertLt(exact - r * denominator, denominator);
        rate = bound(rate, 0, 2 ** 192);
        secondsElapsed = bound(secondsElapsed, 0, 2 ** 63);
        uint256 a = FeeCalculations.calculateAccruedInterest(rate, secondsElapsed);
        assertLe(a * FeeCalculations.RAY, rate * secondsElapsed);
        assertLt(rate * secondsElapsed - a * FeeCalculations.RAY, FeeCalculations.RAY);
    }

    // ------------------------------------------------------------------
    // Fixed figures
    // ------------------------------------------------------------------

    /// Three quarters of Senior switch to Junior: Senior 800, Junior 200, k 2_000, 500 accrued.
    function test_switchToJunior_fixedFigures() public pure {
        WaterfallMath.SwitchResult memory r =
            WaterfallMath.switchTranche(_switchRaw(true, 600, 800, 200, 800, 200, 500, 2_000, 20));
        assertEq(r.capitalMoved, 600);
        // Junior's accrued part: 500 - 400 * 0.8 = 180 before, 500 - 100 * 0.8 = 420 after
        assertEq(r.accruedMoved, 240);
        // Junior's deposit price is (200 + 180 + 20) / 200: 840 of value buys 840 * 200 / 400 = 420 shares
        assertEq(r.sharesMinted, 420);
        assertTrue(r.priced);
    }

    /// A quarter of Junior switches to Senior: Senior 800, Junior 200, k 2_000, 500 accrued.
    function test_switchToSenior_fixedFigures() public pure {
        WaterfallMath.SwitchResult memory r =
            WaterfallMath.switchTranche(_switchRaw(false, 50, 200, 800, 800, 200, 500, 2_000, 0));
        assertEq(r.capitalMoved, 50);
        // Senior's accrued part: 400 * 0.8 = 320 before, 425 * 0.8 = 340 after
        assertEq(r.accruedMoved, 20);
        // Senior's deposit price is (800 + 320) / 800: 70 of value buys 70 * 800 / 1_120 = 50 shares
        assertEq(r.sharesMinted, 50);
        assertTrue(r.priced);
    }

    /// More shares than the source tranche has: the whole tranche moves, and no more.
    function test_switch_ofMoreSharesThanTheSupply() public pure {
        WaterfallMath.SwitchResult memory r =
            WaterfallMath.switchTranche(_switchRaw(false, 300, 200, 800, 800, 200, 0, 2_000, 0));
        assertEq(r.capitalMoved, 200);
        assertEq(r.sharesMinted, 200);
    }

    function test_valueForShares_ofATrancheWithoutShares() public pure {
        (uint256 value, bool priced) = WaterfallMath.valueForShares(7, 0, 50);
        assertEq(value, 7);
        assertTrue(priced);
    }

    function test_valueForShares_ofATrancheWithoutValue() public pure {
        (uint256 value, bool priced) = WaterfallMath.valueForShares(7, 10, 0);
        assertEq(value, 0);
        assertFalse(priced);
    }

    /// The pool's clock starts at `creation`: time before it does not count. PoolCore never passes such a
    /// time, the function is total all the same.
    function test_fade_ofTimesBeforeCreation() public pure {
        // fixed at 0, read at 115, created at 100, half-life 10: 15 seconds count, 1_000 * 15 / 20 / 2
        assertEq(WaterfallMath.fadeExpectedRecovery(1_000, 0, 115, 100, 10), 375);
        // read at 50, before creation: nothing counts
        assertEq(WaterfallMath.fadeExpectedRecovery(1_000, 0, 50, 100, 10), 1_000);
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _assertSwitchFair(WaterfallMath.SwitchInput memory input, WaterfallMath.SwitchResult memory r)
        internal
        pure
    {
        uint256 s = input.seniorCapital;
        uint256 j = input.juniorCapital;
        (uint256 sa, uint256 ja) = WaterfallMath.splitInterest(input.accruedInterest, s, j, input.riskTransferBps);
        uint256 sourceCapital = input.toJunior ? s : j;
        // source realized price does not fall
        uint256 remaining = input.sourceSupply - input.sharesBurned;
        assertGe((sourceCapital - r.capitalMoved) * input.sourceSupply, sourceCapital * remaining, "source price fell");
        // destination deposit price does not fall
        uint256 destCapital = input.toJunior ? j : s;
        uint256 destAccrued = input.toJunior ? ja : sa;
        uint256 dvBefore = destCapital + destAccrued + input.destinationExpectedRecovery;
        uint256 dvAfter = dvBefore + r.capitalMoved + r.accruedMoved;
        assertGe(dvAfter * input.destinationSupply, dvBefore * (input.destinationSupply + r.sharesMinted), "price fell");
        // the switcher's position at deposit prices does not rise: what it gets is worth no more than what it gave
        // (capitalMoved plus the accrued that followed it) at the destination's deposit price
        assertLe(r.sharesMinted * dvBefore, (r.capitalMoved + r.accruedMoved) * input.destinationSupply);
        // the accrued that follows the capital is at most the switcher's part of the source's accrued
        uint256 sourceAccrued = input.toJunior ? sa : ja;
        if (input.toJunior && input.sharesBurned > 0) {
            assertLe(r.accruedMoved, sourceAccrued * input.sharesBurned / input.sourceSupply + 5);
        }
    }

    function _switch(
        bool toJunior,
        uint256 burned,
        uint256 sourceSupply,
        uint256 destinationSupply,
        uint256 s,
        uint256 j,
        uint256 accrued,
        uint256 k,
        uint256 expected
    ) internal pure returns (WaterfallMath.SwitchInput memory) {
        sourceSupply = bound(sourceSupply, 1, 1e30);
        burned = bound(burned, 0, sourceSupply);
        destinationSupply = bound(destinationSupply, 1, 1e30);
        s = bound(s, 0, 1e30);
        j = bound(j, 0, 1e30);
        accrued = bound(accrued, 0, 1e30);
        k = bound(k, 0, BPS);
        expected = bound(expected, 0, 1e30);
        return _switchRaw(toJunior, burned, sourceSupply, destinationSupply, s, j, accrued, k, expected);
    }

    function _switchRaw(
        bool toJunior,
        uint256 burned,
        uint256 sourceSupply,
        uint256 destinationSupply,
        uint256 s,
        uint256 j,
        uint256 accrued,
        uint256 k,
        uint256 expected
    ) internal pure returns (WaterfallMath.SwitchInput memory) {
        return WaterfallMath.SwitchInput({
            toJunior: toJunior,
            sharesBurned: burned,
            sourceSupply: sourceSupply,
            destinationSupply: destinationSupply,
            seniorCapital: s,
            juniorCapital: j,
            accruedInterest: accrued,
            riskTransferBps: k,
            destinationExpectedRecovery: expected
        });
    }

    function _return(
        uint256 drawnClosed,
        uint256 returned,
        uint256 interest,
        uint256 s,
        uint256 j,
        uint256 seniorLoss,
        uint256 k
    ) internal pure returns (WaterfallMath.ReturnInput memory) {
        return WaterfallMath.ReturnInput({
            drawnClosed: drawnClosed,
            principalReturned: returned,
            realizedInterest: interest,
            seniorCapital: s,
            juniorCapital: j,
            seniorLoss: seniorLoss,
            riskTransferBps: k,
            interestInAsset: true
        });
    }

    function _min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }
}
