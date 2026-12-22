// INV-3: the rounding bound of accruedProfits(). The invoice module keeps an exact aggregate
// X = sum_i x_i in RAY, with x_i = rate_i * elapsed_i (test/halmos/AccruedProfitsCheck.t.sol
// proves the aggregate exact), and reports floor(X / RAY). Invoice i alone has accrued
// a_i = FeeCalculations.calculateAccruedInterest(rate_i, elapsed_i). With n >= 1 active invoices:
//     sum_i a_i  <=  floor(X / RAY)  <=  sum_i a_i + (n - 1)
// Proof by induction on n. The base case, n == 1, is the first rule; the step is the second.
// A rate is a uint176 and a time a uint40, as the module stores them.
import "Common.spec";

definition RAY() returns mathint = 10^27;

/// INV-3, base case: what one invoice has accrued is its own aggregate over RAY, rounded down,
/// and the call does not revert within the bounds.
rule INV3_oneInvoice(uint256 rate, uint256 elapsed) {
    require rate < 2^176 && elapsed < 2^40;
    uint256 accrued = accruedInterest@withrevert(rate, elapsed);
    assert !lastReverted, "no revert within the bounds";
    assert to_mathint(accrued) == rate * elapsed / RAY();
}

/// INV-3, induction step: if the bound holds for n invoices with aggregate `x` and sum of
/// accrued interest `sumA`, it holds for n + 1 once an invoice with `rate` and `elapsed` is added.
rule INV3_oneInvoiceMore(mathint x, mathint sumA, mathint n, uint256 rate, uint256 elapsed) {
    require rate < 2^176 && elapsed < 2^40;
    require x >= 0 && n >= 1;
    require sumA <= x / RAY() && x / RAY() <= sumA + (n - 1);
    mathint y = rate * elapsed;
    mathint added = accruedInterest(rate, elapsed);
    assert added == y / RAY(), "what the invoice has accrued";
    assert x / RAY() + y / RAY() <= (x + y) / RAY() && (x + y) / RAY() <= x / RAY() + y / RAY() + 1,
        "a floor of a sum is the sum of the floors, or one more";
    assert sumA + added <= (x + y) / RAY();
    assert (x + y) / RAY() <= sumA + added + ((n + 1) - 1);
}
