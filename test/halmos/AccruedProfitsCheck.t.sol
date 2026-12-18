// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import "forge-std/Test.sol";

/// @title Symbolic proof of the INV-3 rounding bound (Halmos)
/// @notice The invoice module keeps the V2.2 checkpoint of accrued interest, in RAY: the aggregate rises by the sum
///         of the per-second rates of the active invoices every second, and `accruedProfits()` is the aggregate over
///         RAY, rounded down. The bound stated in `WaterfallMath` and INV-3: with `n >= 1` active invoices, it exceeds
///         the sum of the interest each invoice has accrued (`FeeCalculations.calculateAccruedInterest`) by at most
///         `n - 1` wei, and is never below it; the checkpoint never underflows when an invoice is removed.
///         This proof covers the part that needs no division: the checkpoint is the exact sum of rate * elapsed, so
///         removing an invoice never underflows. The floor bound itself divides by RAY, which the solvers do not
///         decide in a CI budget: test/certora/specs/AccruedProfits.spec proves it, for any number of invoices
///         (by induction), and test/foundry/v3/math/TestWaterfallMath.t.sol fuzzes it (testFuzz_INV3_...).
///         Bounds: per-second rates below 2**176 (a principal of 1e30 at 655% is about 2**167), times below 2**40.
contract AccruedProfitsCheck is Test {
    /// The checkpoint of two invoices funded at t1 <= t2 and checkpointed at t3, read at `now_`: the aggregate is the
    /// exact sum of rate * elapsed, so removing either invoice never underflows.
    function check_INV3_twoInvoices(uint176 r1, uint176 r2, uint40 t1, uint40 t2, uint40 t3, uint40 now_)
        public
        pure
    {
        vm.assume(t1 <= t2 && t2 <= t3 && t3 <= now_);
        // V2.2: fund 1 at t1 (checkpoint, add rate), fund 2 at t2, checkpoint at t3, read at now_
        uint256 checkpoint;
        uint256 total;
        uint256 last = t1;
        total += r1;
        checkpoint += total * (uint256(t2) - last);
        last = t2;
        total += r2;
        checkpoint += total * (uint256(t3) - last);
        last = t3;
        checkpoint += total * (uint256(now_) - last);
        uint256 x1 = uint256(r1) * (uint256(now_) - t1);
        uint256 x2 = uint256(r2) * (uint256(now_) - t2);
        assert(checkpoint == x1 + x2);
        assert(checkpoint >= x1 && checkpoint >= x2);
    }
}
