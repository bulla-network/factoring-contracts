// WTF-16: within the input bounds of the library no call reverts: no overflow, no underflow and
// no division by zero. The bounds, as stated in WaterfallMath.sol: every amount is below 2^128;
// a bps argument is below 2^16; a half-life and a timestamp are below 2^64; and where a sum of
// amounts is then multiplied (a switch, a deposit price), the bound is on the sum: the capital,
// accrued interest and expected recovery of the pool together are below 2^128.
import "Common.spec";

/// WTF-16: the loss, the interest split, the redirection and returnCapital.
rule WTF16_noRevert_lossAndInterest(
    uint256 a, uint256 b, uint256 c, uint256 d, uint256 e, uint256 f, uint256 k, bool inAsset
) {
    require a < AMOUNT() && b < AMOUNT() && c < AMOUNT() && d < AMOUNT() && e < AMOUNT() && f < AMOUNT();
    require k < BPS_ARGUMENT();
    splitLoss@withrevert(a, b);
    assert !lastReverted, "splitLoss";
    splitInterest@withrevert(a, b, c, k);
    assert !lastReverted, "splitInterest";
    routeInterest@withrevert(a, b, c, k, d, inAsset);
    assert !lastReverted, "routeInterest";
    returnCapital@withrevert(a, b, c, d, e, f, k, inAsset);
    assert !lastReverted, "returnCapital";
}

/// WTF-16: splitRecovery. The surplus is split on a capital the call has just restored.
rule WTF16_noRevert_recovery(uint256 recovered, uint256 s, uint256 j, uint256 seniorLoss, uint256 juniorLoss, uint256 k) {
    require recovered < AMOUNT() && s < AMOUNT() && j < AMOUNT() && seniorLoss < AMOUNT() && juniorLoss < AMOUNT();
    require k < BPS_ARGUMENT();
    splitRecovery@withrevert(recovered, s, j, seniorLoss, juniorLoss, k);
    assert !lastReverted, "splitRecovery";
}

/// WTF-16: the expected recovery and its fade.
rule WTF16_noRevert_expectedRecovery(
    uint256 a, uint256 b, uint256 c, uint256 bps, uint256 fixedAt, uint256 atTime, uint256 creation, uint256 h
) {
    require a < AMOUNT() && b < AMOUNT() && c < AMOUNT() && bps < BPS_ARGUMENT();
    require fixedAt < TIME() && atTime < TIME() && creation < TIME() && h < TIME();
    expectedRecoveryOfLoss@withrevert(a, bps);
    assert !lastReverted, "expectedRecoveryOfLoss";
    expectedRecoveryAfter@withrevert(a, b, c);
    assert !lastReverted, "expectedRecoveryAfter";
    fade@withrevert(a, fixedAt, atTime, creation, h);
    assert !lastReverted, "fadeExpectedRecovery";
}

/// WTF-16: the two prices.
rule WTF16_noRevert_prices(uint256 a, uint256 b, uint256 c) {
    require a < AMOUNT() && b < AMOUNT() && c < AMOUNT();
    realizedValue@withrevert(a, b, c);
    assert !lastReverted, "realizedValue";
    sharesForRealizedValue@withrevert(a, b, c);
    assert !lastReverted, "sharesForRealizedValue";
    depositPriceNumerator@withrevert(a, b, c);
    assert !lastReverted, "depositPriceNumerator";
    sharesForValue@withrevert(a, b, c);
    assert !lastReverted, "sharesForValue";
    valueForShares@withrevert(a, b, c);
    assert !lastReverted, "valueForShares";
}

/// WTF-16: the switch of tranche. The capitals, the accrued interest and the destination's
/// expected recovery together are below 2^128.
rule WTF16_noRevert_switch(
    bool toJunior, uint256 asked, uint256 supply, uint256 destinationSupply,
    uint256 s, uint256 j, uint256 accrued, uint256 k, uint256 expected
) {
    require asked < AMOUNT() && supply < AMOUNT() && destinationSupply < AMOUNT() && k < BPS_ARGUMENT();
    require s + j + accrued + expected < AMOUNT();
    switchTranche@withrevert(toJunior, asked, supply, destinationSupply, s, j, accrued, k, expected);
    assert !lastReverted, "switchTranche";
}

/// WTF-16: the Junior minimum.
rule WTF16_noRevert_juniorMinimum(uint256 j, uint256 d, uint256 m) {
    require j < AMOUNT() && d < AMOUNT() && m < BPS_ARGUMENT();
    juniorMinimumMet@withrevert(j, d, m);
    assert !lastReverted, "juniorMinimumMet";
    juniorRatioBps@withrevert(j, d);
    assert !lastReverted, "juniorRatioBps";
    juniorCoverHeadroom@withrevert(j, d, m);
    assert !lastReverted, "juniorCoverHeadroom";
    juniorReleasable@withrevert(j, d, m);
    assert !lastReverted, "juniorReleasable";
}
