// WTF-21: fading in two steps. PoolCore fixes the faded figure whenever a loss is booked or an
// amount restored. Fading to a time between, fixing the rounded figure there and fading it on
// gives at most one unit less than fading in one step, and never more: so fixing the figure on
// the way never raises it and costs at most one unit each time.
// The intermediate assertions are the steps of the proof: each is proved on its own, with the
// ones before it taken as known. The facts about a shift that a rule takes as known with
// `require` are proved in ShiftFacts.spec.
import "Common.spec";

// The two rules below split the cases on this condition: one assumes it, the other assumes
// its negation.
definition fewPeriods(mathint first, mathint second) returns bool = first <= 128 && second <= 128;

/// WTF-21: two steps against one, with at most 128 periods in each step. Together with
/// `WTF21_fadeTwoSteps_manyPeriods` this covers every case.
rule WTF21_fadeTwoSteps_fewPeriods(uint256 figure, uint256 tA, uint256 tM, uint256 tB, uint256 creation, uint256 h) {
    require figure < AMOUNT() && creation < TIME() && tA <= tM && tM <= tB && tB < TIME() && h > 0 && h < TIME();
    uint256 oneStep = fade(figure, tA, tB, creation, h);
    uint256 middle = fade(figure, tA, tM, creation, h);
    uint256 twoSteps = fade(middle, tM, tB, creation, h);

    mathint a = tA > creation ? tA - creation : 0;
    mathint m = tM > creation ? tM - creation : 0;
    mathint b = tB > creation ? tB - creation : 0;
    mathint qa = a / h;  mathint ra = a % h;
    mathint qm = m / h;  mathint rm = m % h;
    mathint qb = b / h;  mathint rb = b % h;
    mathint da = 2 * h - ra;
    mathint nm = 2 * h - rm;
    mathint nb = 2 * h - rb;
    mathint pam = qm - qa;
    mathint pmb = qb - qm;
    require fewPeriods(pam, pmb);

    assert a <= m && m <= b, "the times are in order on the pool's clock";
    assert qa <= qm && qm <= qb, "the periods are in order";
    assert (qm == qa => rm >= ra) && (qb == qm => rb >= rm), "in the same period the rest does not fall";
    assert da > h && nm > h && nb > h && nb <= 2 * h && nm <= 2 * h, "the factors are between H and 2H";

    uint256 pamU = assert_uint256(pam);
    uint256 pmbU = assert_uint256(pmb);
    mathint Pam = 2^pamU;
    mathint Pmb = 2^pmbU;
    mathint Pab = Pam * Pmb;
    assert Pam >= 1 && Pmb >= 1 && (pmb > 0 => Pmb >= 2), "powers of two";

    mathint fm = figure * nm / da;
    mathint f1 = figure * nb / da;
    mathint f2 = middle * nb / nm;
    assert fm < 2^129 && f1 < 2^129, "the figures before the shift fit";
    assert to_mathint(middle) == fm / Pam, "the fade to the time between";
    assert f2 < 2^130, "the fixed figure before its shift fits";
    assert to_mathint(twoSteps) == f2 / Pmb, "the fade of the fixed figure";
    assert to_mathint(oneStep) == assert_uint256(f1) >> assert_uint256(pam + pmb), "the fade in one step, as a shift";
    require shiftBySumDivides(assert_uint256(f1), pamU, pmbU, assert_uint256(pam + pmb));
    assert to_mathint(oneStep) == f1 / Pab, "the fade in one step";

    mathint mid = middle;
    mathint r1 = oneStep;
    mathint r2 = twoSteps;

    // the six divisions
    assert fm * da <= figure * nm && figure * nm < (fm + 1) * da;
    assert mid * Pam <= fm && fm < (mid + 1) * Pam;
    assert f2 * nm <= mid * nb && mid * nb < (f2 + 1) * nm;
    assert r2 * Pmb <= f2 && f2 < (r2 + 1) * Pmb;
    assert f1 * da <= figure * nb && figure * nb < (f1 + 1) * da;
    assert r1 * Pab <= f1 && f1 < (r1 + 1) * Pab;

    // two steps never give more
    assert mid * Pam * da <= fm * da;
    assert r2 * Pmb * nm <= f2 * nm;
    assert (r2 * Pmb * nm) * (Pam * da) <= (mid * nb) * (Pam * da);
    assert (mid * Pam * da) * nb <= (figure * nm) * nb;
    assert (r2 * Pab * da) * nm <= (figure * nb) * nm;
    assert r2 * Pab * da <= figure * nb;
    assert r2 * Pab <= f1;
    assert twoSteps <= oneStep, "two steps never give more than one step";

    // two steps lose at most one unit
    assert (fm + 1) * da <= (mid + 1) * Pam * da;
    assert figure * nm < (mid + 1) * Pam * da;
    assert (f2 + 1) * nm <= (r2 + 1) * Pmb * nm;
    assert nb <= Pmb * nm;
    assert (mid + 1) * nb < (r2 + 2) * Pmb * nm;
    assert (figure * nm) * nb < ((mid + 1) * Pam * da) * nb;
    assert ((mid + 1) * nb) * (Pam * da) <= ((r2 + 2) * Pmb * nm) * (Pam * da);
    assert (figure * nb) * nm < ((r2 + 2) * Pab * da) * nm;
    assert figure * nb < (r2 + 2) * Pab * da;
    assert f1 < (r2 + 2) * Pab;
    assert oneStep - twoSteps <= 1, "two steps lose at most one unit";
}

/// WTF-21: two steps against one, with more than 128 periods in one of the steps: both give 0.
rule WTF21_fadeTwoSteps_manyPeriods(uint256 figure, uint256 tA, uint256 tM, uint256 tB, uint256 creation, uint256 h) {
    require figure < AMOUNT() && creation < TIME() && tA <= tM && tM <= tB && tB < TIME() && h > 0 && h < TIME();
    uint256 oneStep = fade(figure, tA, tB, creation, h);
    uint256 middle = fade(figure, tA, tM, creation, h);
    uint256 twoSteps = fade(middle, tM, tB, creation, h);

    mathint a = tA > creation ? tA - creation : 0;
    mathint m = tM > creation ? tM - creation : 0;
    mathint b = tB > creation ? tB - creation : 0;
    mathint qa = a / h;  mathint ra = a % h;
    mathint qm = m / h;  mathint rm = m % h;
    mathint qb = b / h;  mathint rb = b % h;
    mathint da = 2 * h - ra;
    mathint nm = 2 * h - rm;
    mathint nb = 2 * h - rb;
    mathint pam = qm - qa;
    mathint pmb = qb - qm;
    require !fewPeriods(pam, pmb);

    assert a <= m && m <= b, "the times are in order on the pool's clock";
    assert qa <= qm && qm <= qb, "the periods are in order";
    assert da > h && nm > h && nb > h && nb <= 2 * h && nm <= 2 * h, "the factors are between H and 2H";
    mathint fm = figure * nm / da;
    mathint f1 = figure * nb / da;
    assert fm < 2^129 && f1 < 2^129, "the figures before the shift fit";
    assert middle == assert_uint256(fm) >> assert_uint256(pam), "the fade to the time between";
    assert oneStep == assert_uint256(f1) >> assert_uint256(pam + pmb), "the fade in one step";
    assert oneStep == 0, "129 periods or more leave nothing";
    assert qm == qa => rm >= ra, "in the same period the rest does not fall";
    assert pam == 0 => fm <= figure, "within one period the figure does not rise";
    assert fm <= 2 * figure, "in any case it is at most doubled before the shift";
    require shiftFurtherHalves(assert_uint256(fm), 0, assert_uint256(pam));
    assert middle <= figure, "the fade never returns more than the figure";
    mathint f2 = middle * nb / nm;
    assert f2 < 2^129, "the fixed figure before its shift fits";
    assert twoSteps == assert_uint256(f2) >> assert_uint256(pmb), "the fade of the fixed figure";
    assert pam > 128 => middle == 0;
    assert twoSteps == 0, "129 periods or more in either step leave nothing";
}
