// WTF-21: the expected recovery. What a loss adds, and the fade
//   fadeExpectedRecovery(figure, fixedAt, at, creation, H)
//     = floor(figure * (2H - toEnd mod H) / (2H - fromStart mod H)) >> (toEnd div H - fromStart div H)
// with fromStart and toEnd the two times on the pool's clock, which starts at `creation`.
// Where a rule has intermediate assertions, they are the steps of the proof: each is proved on
// its own, with the ones before it taken as known. The facts about a shift that a rule takes
// as known with `require` are proved in ShiftFacts.spec.
import "Common.spec";

/// WTF-21: a loss adds at most itself to the expected recovery, rounded down, and nothing when
/// recoveryStartBps is 0.
rule WTF21_lossAddsAtMostItself(uint256 loss, uint256 bps) {
    require loss < AMOUNT() && bps < BPS_ARGUMENT();
    uint256 added = expectedRecoveryOfLoss(loss, bps);
    assert added <= loss;
    assert to_mathint(bps) <= BPS() => to_mathint(added) == loss * bps / BPS();
    assert to_mathint(bps) >= BPS() => added == loss;
    assert bps == 0 => added == 0;
}

/// WTF-21: no half-life gives 0 (the figure is switched off), and a time at or before the time
/// the figure was fixed gives the figure back.
rule WTF21_fadeTrivialCases(uint256 figure, uint256 fixedAt, uint256 atTime, uint256 creation, uint256 h) {
    require figure < AMOUNT() && fixedAt < TIME() && atTime < TIME() && creation < TIME() && h < TIME();
    uint256 faded = fade(figure, fixedAt, atTime, creation, h);
    assert h == 0 => faded == 0;
    assert h > 0 && atTime <= fixedAt => faded == figure;
}

/// WTF-21: after any H seconds on the pool's clock the figure is exactly floor(figure / 2).
rule WTF21_fadeHalvesOverAHalfLife(uint256 figure, uint256 fixedAt, uint256 creation, uint256 h) {
    require figure < AMOUNT() && fixedAt < TIME() && creation <= fixedAt && h > 0 && h < TIME();
    assert to_mathint(fade(figure, fixedAt, assert_uint256(fixedAt + h), creation, h)) == figure / 2;
}

/// WTF-21: the fade never rises with time and never returns more than the figure.
rule WTF21_fadeNeverRises(uint256 figure, uint256 fixedAt, uint256 t1, uint256 t2, uint256 creation, uint256 h) {
    require figure < AMOUNT() && creation < TIME() && fixedAt <= t1 && t1 <= t2 && t2 < TIME() && h > 0 && h < TIME();
    uint256 at1 = fade(figure, fixedAt, t1, creation, h);
    uint256 at2 = fade(figure, fixedAt, t2, creation, h);

    // the three times on the pool's clock, in whole periods and a rest
    mathint a = fixedAt > creation ? fixedAt - creation : 0;
    mathint e1 = t1 > creation ? t1 - creation : 0;
    mathint e2 = t2 > creation ? t2 - creation : 0;
    mathint qa = a / h;   mathint ra = a % h;
    mathint q1 = e1 / h;  mathint r1 = e1 % h;
    mathint q2 = e2 / h;  mathint r2 = e2 % h;
    mathint den = 2 * h - ra;
    mathint n1 = 2 * h - r1;
    mathint n2 = 2 * h - r2;
    mathint f1 = figure * n1 / den;
    mathint f2 = figure * n2 / den;

    assert a <= e1 && e1 <= e2, "the times are in order on the pool's clock";
    assert qa <= q1 && q1 <= q2, "the periods are in order";
    assert (q1 == qa => ra <= r1) && (q1 == q2 => r1 <= r2), "in the same period the rest does not fall";
    assert den > h && n1 > h && n2 > h && n1 <= 2 * h && n2 <= 2 * h, "the factors are between H and 2H";
    assert q1 == q2 => f2 <= f1, "in the same period the later figure is not larger before the shift";
    assert q2 > q1 => f2 / 2 <= f1, "one period later, half the later figure is not larger";
    assert f1 < 2^130 && f2 < 2^130, "the figures before the shift fit";

    uint256 F1 = assert_uint256(f1);
    uint256 F2 = assert_uint256(f2);
    uint256 P1 = assert_uint256(q1 - qa);
    uint256 P2 = assert_uint256(q2 - qa);
    assert at1 == F1 >> P1, "the library's fade at the first time";
    assert at2 == F2 >> P2, "the library's fade at the later time";
    assert q2 > q1 => (F2 >> 1) <= F1, "one period later, half the later figure is not larger (as a shift)";
    require shiftKeepsOrder(F2, F1, P1) && shiftKeepsOrder(F2 >> 1, F1, P1) && shiftFurtherHalves(F2, P1, P2);
    assert at2 <= at1, "the fade never rises";

    // and it never returns more than the figure
    assert q1 == qa => f1 <= figure, "within one period the figure does not rise before the shift";
    assert f1 <= 2 * figure, "in any case it is at most doubled before the shift";
    require shiftFurtherHalves(F1, 0, P1);
    assert at1 <= figure, "the fade never returns more than the figure";
}
