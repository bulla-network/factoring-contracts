// WTF-6, WTF-7, WTF-10: the Junior minimum `J * 10_000 >= m * D`, the most that can still be
// drawn under it and the most Junior capital that can leave under it.
import "Common.spec";

/// WTF-10: the minimum always holds when the drawn capital is within the Junior capital and the
/// minimum is at most 100 %, so it always holds in a single-tranche pool.
rule WTF10_minimumHoldsWhenDrawnWithinJunior(uint256 j, uint256 d, uint256 m) {
    require j < AMOUNT() && d < AMOUNT() && to_mathint(m) <= BPS();
    assert d <= j => juniorMinimumMet(j, d, m);
}

/// WTF-6: juniorCoverHeadroom is exactly the most that can still be drawn.
rule WTF6_headroomIsExact(uint256 j, uint256 d, uint256 m, uint256 p) {
    require j < AMOUNT() && d < AMOUNT() && p < AMOUNT() && m > 0 && m < BPS_ARGUMENT();
    uint256 h = juniorCoverHeadroom(j, d, m);
    assert !juniorMinimumMet(j, d, m) => h == 0, "no headroom when the minimum already fails";
    assert juniorMinimumMet(j, d, m) => juniorMinimumMet(j, assert_uint256(d + h), m), "drawing the headroom keeps the minimum";
    assert !juniorMinimumMet(j, assert_uint256(d + h + 1), m), "drawing one unit more breaks it";
    assert juniorMinimumMet(j, assert_uint256(d + p), m) => p <= h, "any draw that keeps the minimum is at most the headroom";
}

/// WTF-6: a minimum of 0 puts no limit on what is drawn.
rule WTF6_noMinimumNoLimit(uint256 j, uint256 d) {
    require j < AMOUNT() && d < AMOUNT();
    assert juniorCoverHeadroom(j, d, 0) == max_uint256;
    assert juniorMinimumMet(j, d, 0);
}

/// WTF-6: the ratio `SubordinationBreached` reports is the Junior capital in bps of the drawn
/// capital, rounded down, and the largest figure when nothing is drawn. It is below the minimum
/// exactly when the minimum fails.
rule WTF6_ratioIsExact(uint256 j, uint256 d, uint256 m) {
    require j < AMOUNT() && d < AMOUNT() && m < BPS_ARGUMENT();
    uint256 ratio = juniorRatioBps(j, d);
    assert d == 0 => ratio == max_uint256, "the largest figure when nothing is drawn";
    assert d > 0 => ratio * d <= j * BPS() && (ratio + 1) * d > j * BPS(), "rounded down";
    assert d > 0 => (ratio >= m <=> juniorMinimumMet(j, d, m)), "below the minimum exactly when the minimum fails";
}

/// WTF-7: juniorReleasable is exactly the most Junior capital that can leave.
rule WTF7_releasableIsExact(uint256 j, uint256 d, uint256 m) {
    require j < AMOUNT() && d < AMOUNT() && m < BPS_ARGUMENT();
    uint256 r = juniorReleasable(j, d, m);
    assert r <= j, "at most the Junior capital";
    assert !juniorMinimumMet(j, d, m) => r == 0, "nothing can leave while the minimum fails";
    assert juniorMinimumMet(j, d, m) => juniorMinimumMet(assert_uint256(j - r), d, m), "releasing it keeps the minimum";
    assert juniorMinimumMet(j, d, m) && r < j => !juniorMinimumMet(assert_uint256(j - r - 1), d, m), "releasing one unit more breaks it";
}
