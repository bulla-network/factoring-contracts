// The functions of test/certora/harness/MathHarness.sol and the input bounds of WaterfallMath:
// every amount is below 2^128, a bps argument below 2^16, a half-life and a timestamp below 2^64.
// Every rule states the bounds it assumes with `require`.

methods {
    function splitLoss(uint256, uint256) external returns (uint256, uint256) envfree;
    function splitRecovery(uint256, uint256, uint256, uint256, uint256, uint256) external returns (uint256, uint256, uint256, uint256, uint256) envfree;
    function splitInterest(uint256, uint256, uint256, uint256) external returns (uint256, uint256) envfree;
    function routeInterest(uint256, uint256, uint256, uint256, uint256, bool) external returns (uint256, uint256, uint256, uint256) envfree;
    function returnCapital(uint256, uint256, uint256, uint256, uint256, uint256, uint256, bool) external returns (uint256, uint256, uint256, uint256, uint256, uint256, uint256) envfree;
    function expectedRecoveryOfLoss(uint256, uint256) external returns (uint256) envfree;
    function expectedRecoveryAfter(uint256, uint256, uint256) external returns (uint256) envfree;
    function fade(uint256, uint256, uint256, uint256, uint256) external returns (uint256) envfree;
    function realizedValue(uint256, uint256, uint256) external returns (uint256) envfree;
    function sharesForRealizedValue(uint256, uint256, uint256) external returns (uint256) envfree;
    function depositPriceNumerator(uint256, uint256, uint256) external returns (uint256) envfree;
    function sharesForValue(uint256, uint256, uint256) external returns (uint256, bool) envfree;
    function valueForShares(uint256, uint256, uint256) external returns (uint256, bool) envfree;
    function switchTranche(bool, uint256, uint256, uint256, uint256, uint256, uint256, uint256, uint256) external returns (uint256, uint256, uint256, bool) envfree;
    function juniorMinimumMet(uint256, uint256, uint256) external returns (bool) envfree;
    function juniorRatioBps(uint256, uint256) external returns (uint256) envfree;
    function juniorCoverHeadroom(uint256, uint256, uint256) external returns (uint256) envfree;
    function juniorReleasable(uint256, uint256, uint256) external returns (uint256) envfree;
    function accruedInterest(uint256, uint256) external returns (uint256) envfree;
}

definition AMOUNT() returns mathint = 2^128;
definition BPS_ARGUMENT() returns mathint = 2^16;
definition TIME() returns mathint = 2^64;
definition BPS() returns mathint = 10000;

// Facts about a shift to the right, proved for all values by ShiftFacts.spec. The fade rules
// (ExpectedRecovery.spec, FadeTwoSteps.spec) take them as known, with `require`, for the values
// at hand: the solvers do not find them inside the larger proof. Both places use these
// definitions, so what is assumed is exactly what is proved.
definition shiftKeepsOrder(uint256 x, uint256 y, uint256 p) returns bool = x <= y => (x >> p) <= (y >> p);
definition shiftFurtherHalves(uint256 x, uint256 p, uint256 q) returns bool = q > p => (x >> q) <= ((x >> 1) >> p);
definition shiftBySumDivides(uint256 x, uint256 p, uint256 q, uint256 both) returns bool =
    (p <= 128 && q <= 128 && to_mathint(both) == p + q) => to_mathint(x >> both) == x / (2^p * 2^q);
