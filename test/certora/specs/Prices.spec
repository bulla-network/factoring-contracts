// WTF-19, WTF-7, INV-7: the two prices. The deposit price of a tranche is its numerator
// (capital + accrued interest + expected recovery) over its supply; the realized share price is
// its capital over its supply. Minting rounds down, previewMint rounds up, an exit rounds down.
import "Common.spec";

/// WTF-19: the numerator of the deposit price is the sum of its three parts, so the deposit
/// price is never below the realized share price.
rule WTF19_depositPriceNotBelowRealizedPrice(uint256 capital, uint256 accrued, uint256 expected) {
    require capital < AMOUNT() && accrued < AMOUNT() && expected < AMOUNT();
    uint256 numerator = depositPriceNumerator(capital, accrued, expected);
    assert to_mathint(numerator) == capital + accrued + expected;
    assert numerator >= capital;
}

/// WTF-19: a tranche with no shares mints one share per unit; a tranche with shares and a
/// deposit price of zero is not priced; any other tranche is priced.
rule WTF19_emptyAndWorthlessTranches(uint256 amount, uint256 supply, uint256 numerator) {
    require amount < AMOUNT() && supply < AMOUNT() && numerator < AMOUNT();
    uint256 shares; bool priced;
    shares, priced = sharesForValue(amount, supply, numerator);
    uint256 cost; bool costPriced;
    cost, costPriced = valueForShares(amount, supply, numerator);
    assert supply == 0 => shares == amount && priced && cost == amount && costPriced;
    assert supply > 0 && numerator == 0 => shares == 0 && !priced && cost == 0 && !costPriced;
    assert supply > 0 && numerator > 0 => priced && costPriced;
}

/// INV-7: minting rounds down and loses less than one share.
rule INV7_mintRoundsDown(uint256 value, uint256 supply, uint256 numerator) {
    require value < AMOUNT() && supply < AMOUNT() && numerator < AMOUNT() && supply > 0 && numerator > 0;
    uint256 shares; bool priced;
    shares, priced = sharesForValue(value, supply, numerator);
    assert shares * numerator <= value * supply;
    assert (shares + 1) * numerator > value * supply;
}

/// WTF-19: a deposit does not lower the deposit price nor the realized share price of the tranche.
rule WTF19_depositKeepsBothPrices(uint256 value, uint256 supply, uint256 capital, uint256 accrued, uint256 expected) {
    require value < AMOUNT() && supply < AMOUNT() && supply > 0;
    require capital + accrued + expected < AMOUNT();
    uint256 numerator = depositPriceNumerator(capital, accrued, expected);
    require numerator > 0;
    uint256 shares; bool priced;
    shares, priced = sharesForValue(value, supply, numerator);
    assert shares * numerator <= value * supply, "minting rounds down";
    assert (numerator + value) * supply >= numerator * (supply + shares), "the deposit price does not fall";
    assert shares * capital <= shares * numerator, "the capital is at most the numerator";
    assert (capital + value) * supply >= capital * (supply + shares), "the realized share price does not fall";
}

/// INV-7: previewMint rounds up and costs less than one unit too much.
rule INV7_previewMintRoundsUp(uint256 n, uint256 supply, uint256 numerator) {
    require n < AMOUNT() && supply < AMOUNT() && numerator < AMOUNT() && supply > 0 && numerator > 0;
    uint256 cost; bool priced;
    cost, priced = valueForShares(n, supply, numerator);
    assert cost * supply >= n * numerator;
    assert cost * supply < n * numerator + supply;
}

/// INV-7: paying the previewMint price mints at least the shares asked for.
rule INV7_previewMintPriceMintsTheShares(uint256 n, uint256 supply, uint256 numerator) {
    require n < AMOUNT() && supply < AMOUNT() && numerator < AMOUNT() && supply > 0 && numerator > 0;
    uint256 cost; bool priced;
    cost, priced = valueForShares(n, supply, numerator);
    assert cost * supply >= n * numerator, "previewMint rounds up";
    uint256 shares; bool sharesPriced;
    shares, sharesPriced = sharesForValue@withrevert(cost, supply, numerator);
    assert !lastReverted, "the second call does not revert, even for a cost above the bound";
    assert shares >= n;
}

/// INV-7: previewMint of the shares a value mints costs at most that value, and of one share
/// more costs more than it.
rule INV7_previewMintOfTheSharesMinted(uint256 value, uint256 supply, uint256 numerator) {
    require value < AMOUNT() && supply < AMOUNT() && numerator < AMOUNT() && supply > 0 && numerator > 0;
    uint256 shares; bool priced;
    shares, priced = sharesForValue(value, supply, numerator);
    assert shares * numerator <= value * supply && (shares + 1) * numerator > value * supply, "minting rounds down";
    uint256 cost; bool costPriced;
    cost, costPriced = valueForShares(shares, supply, numerator);
    assert cost <= value;
    uint256 costOfOneMore; bool oneMorePriced;
    costOfOneMore, oneMorePriced = valueForShares@withrevert(assert_uint256(shares + 1), supply, numerator);
    assert !lastReverted, "the second call does not revert, even for a number of shares above the bound";
    assert costOfOneMore > value;
}

/// INV-7: an exit rounds down, and an exit of at most the supply pays at most the capital.
rule INV7_exitRoundsDown(uint256 n, uint256 supply, uint256 capital) {
    require n < AMOUNT() && supply < AMOUNT() && capital < AMOUNT() && supply > 0;
    uint256 paid = realizedValue(n, supply, capital);
    assert paid * supply <= n * capital;
    assert n * capital < (paid + 1) * supply;
    assert n <= supply => paid <= capital;
    assert n == supply => paid == capital;
}

/// INV-7: a tranche with no shares has no realized value to pay.
rule INV7_noSharesNoRealizedValue(uint256 n, uint256 capital) {
    require n < AMOUNT() && capital < AMOUNT();
    assert realizedValue(n, 0, capital) == 0;
}

/// INV-7: a deposit redeemed at once returns at most what was put in. The tranche after the
/// deposit is within the bounds of the library.
rule INV7_depositRedeemedAtOnce(uint256 value, uint256 supply, uint256 capital, uint256 accrued, uint256 expected) {
    require value < AMOUNT() && supply < AMOUNT() && supply > 0;
    require capital + accrued + expected < AMOUNT();
    uint256 numerator = depositPriceNumerator(capital, accrued, expected);
    require numerator > 0;
    uint256 shares; bool priced;
    shares, priced = sharesForValue(value, supply, numerator);
    require supply + shares < AMOUNT() && capital + value < AMOUNT();
    uint256 paid = realizedValue(shares, assert_uint256(supply + shares), assert_uint256(capital + value));
    assert shares * numerator <= value * supply, "minting rounds down";
    assert shares * capital <= shares * numerator, "the capital is at most the numerator";
    assert paid * (supply + shares) <= shares * (capital + value), "the exit rounds down";
    assert shares * (capital + value) <= value * (supply + shares), "the shares are worth at most the value";
    assert paid <= value;
}

/// WTF-7: the shares a settlement may burn for a room of capital are worth at most that room,
/// and so is any smaller number of shares. `convertToShares` reports the same figure.
rule WTF7_sharesForRealizedValueWorthAtMostTheRoom(uint256 room, uint256 supply, uint256 capital, uint256 fewer) {
    require room < AMOUNT() && supply < AMOUNT() && capital < AMOUNT() && supply > 0 && capital > 0;
    uint256 n = sharesForRealizedValue(room, supply, capital);
    assert n * capital <= room * supply, "the shares round down";
    assert realizedValue(n, supply, capital) <= room;
    assert fewer <= n => fewer * capital <= n * capital;
    assert fewer <= n => realizedValue(fewer, supply, capital) <= room;
}

/// WTF-7: a room of the whole capital covers the whole supply; a tranche with no shares gives
/// one share per unit, and one with shares and no capital gives none.
rule WTF7_sharesForRealizedValueEdges(uint256 room, uint256 supply, uint256 capital) {
    require room < AMOUNT() && supply < AMOUNT() && capital < AMOUNT();
    assert supply > 0 && capital > 0 => sharesForRealizedValue(capital, supply, capital) == supply;
    assert sharesForRealizedValue(room, 0, capital) == room;
    assert supply > 0 => sharesForRealizedValue(room, supply, 0) == 0;
}
