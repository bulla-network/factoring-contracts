// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {WaterfallMath} from "contracts/libraries/WaterfallMath.sol";

/// @title Properties of WaterfallMath, each stated once
/// @notice Every function here states properties of the library that an invariant of
///         docs/v3/invariants.md rests on, and is named after the invariant: `testFuzz_<ID>_<what>`.
///         It is checked twice from this one text.
///
///         - Forge runs it as a fuzz test, on the compiled library, on inputs up to `FUZZ_MAX`.
///         - `test/lemmas/generate-model.ts` turns it into a z3 lemma over the integers, in
///           `test/lemmas/properties.generated.smt2`, which `make lemmas` proves for every input, with no
///           upper bound.
///
///         How a function is read as a lemma:
///         - a parameter is any integer that is not negative (a `bool` is either value);
///         - `x = bound(x, low, high)` is the hypothesis `low <= x <= high`;
///         - `vm.assume(condition)` is the hypothesis `condition`;
///         - a bound or an assumption that names a `FUZZ_` constant is for the fuzz run only: it keeps the
///           arithmetic of the assertions within 256 bits, and the lemma is proved without it;
///         - a local variable is its value, and the lemma first proves it is not negative, so no subtraction
///           that computes it underflows;
///         - an `assert...(..., "label")` is a claim: proved from the hypotheses and from everything proved
///           above it, then used below. The label is required;
///         - a comment `// step: <expression>` is a step of the proof for z3: proved like a claim, then used
///           below. Forge does not evaluate it, so it may hold products that do not fit in 256 bits.
///
///         The generator refuses any other statement. Run `make lemmas_model` after a change here.
contract WaterfallMathProperties is Test {
    /// @dev The largest input a fuzz run draws. With it every product of two inputs fits in 256 bits.
    uint256 internal constant FUZZ_MAX = 2 ** 120;

    /// WTF-19, INV-7: a deposit of `value` into a tranche that has shares and a deposit price above zero.
    function testFuzz_WTF19_INV7_deposit(uint256 value, uint256 supply, uint256 capital, uint256 accrued, uint256 expected)
        public
        pure
    {
        value = bound(value, 0, FUZZ_MAX);
        supply = bound(supply, 1, FUZZ_MAX);
        capital = bound(capital, 0, FUZZ_MAX);
        accrued = bound(accrued, 0, FUZZ_MAX);
        expected = bound(expected, 0, FUZZ_MAX);
        uint256 numerator = WaterfallMath.depositPriceNumerator(capital, accrued, expected);
        vm.assume(numerator > 0);
        assertGe(numerator, capital, "the deposit price is never below the realized share price");

        (uint256 shares, bool priced) = WaterfallMath.sharesForValue(value, supply, numerator);
        assertTrue(priced, "a tranche with shares and a deposit price above zero is priced");
        assertLe(shares * numerator, value * supply, "minting rounds down");
        assertGt((shares + 1) * numerator, value * supply, "minting loses less than one share");
        assertGe(
            (numerator + value) * supply, numerator * (supply + shares), "a deposit does not lower the deposit price"
        );
        // step: shares * capital <= shares * numerator
        assertGe(
            (capital + value) * supply, capital * (supply + shares), "a deposit does not lower the realized share price"
        );

        (uint256 cost,) = WaterfallMath.valueForShares(shares, supply, numerator);
        assertLe(cost, value, "previewMint of the shares minted costs at most the value");
        (uint256 costOfOneMore,) = WaterfallMath.valueForShares(shares + 1, supply, numerator);
        assertGt(costOfOneMore, value, "previewMint of one share more costs more than the value");

        // A tranche worth almost nothing mints more shares than the library takes back in one call.
        vm.assume(shares <= FUZZ_MAX);
        uint256 exit = WaterfallMath.realizedValue(shares, supply + shares, capital + value);
        // step: exit * (supply + shares) <= shares * (capital + value)
        // step: shares * (capital + value) <= value * (supply + shares)
        assertLe(exit, value, "a deposit redeemed at once returns at most what was put in");
    }

    /// WTF-19, INV-7: the price of `wanted` shares (`previewMint`).
    function testFuzz_WTF19_INV7_previewMint(uint256 wanted, uint256 supply, uint256 numerator) public pure {
        wanted = bound(wanted, 0, FUZZ_MAX);
        supply = bound(supply, 1, FUZZ_MAX);
        numerator = bound(numerator, 1, FUZZ_MAX);
        (uint256 cost,) = WaterfallMath.valueForShares(wanted, supply, numerator);
        assertGe(cost * supply, wanted * numerator, "previewMint rounds up");
        assertLt(cost * supply, wanted * numerator + supply, "previewMint costs less than one unit too much");
        (uint256 minted,) = WaterfallMath.sharesForValue(cost, supply, numerator);
        assertGe(minted, wanted, "paying the previewMint price mints at least the shares asked for");
    }

    /// WTF-19, INV-7: an exit of `shares` at the realized share price.
    function testFuzz_WTF19_INV7_exit(uint256 shares, uint256 supply, uint256 capital) public pure {
        shares = bound(shares, 0, FUZZ_MAX);
        supply = bound(supply, 1, FUZZ_MAX);
        capital = bound(capital, 0, FUZZ_MAX);
        uint256 paid = WaterfallMath.realizedValue(shares, supply, capital);
        assertLe(paid * supply, shares * capital, "an exit rounds down");
        vm.assume(shares <= supply);
        // step: shares * capital <= supply * capital
        assertLe(paid, capital, "an exit of at most the supply pays at most the capital");
    }
}
