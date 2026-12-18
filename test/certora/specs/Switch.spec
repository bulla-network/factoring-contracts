// WTF-17, WTF-18: a switch of tranche. On the source side a switch pays the realized value of
// the shares burned. On the destination side it is a deposit of `capitalMoved + accruedMoved`
// at the deposit price, so Prices.spec covers it: the destination's deposit price does not
// fall, and the shares minted are worth at most the value moved. The last rule proves that
// switchTranche is exactly that.
import "Common.spec";

/// WTF-17: the capital moved is at most the source's capital, the source's realized share price
/// does not fall, and burning the whole supply moves the whole capital.
rule WTF17_sourceSide(uint256 burned, uint256 supply, uint256 capital) {
    require supply < AMOUNT() && capital < AMOUNT() && supply > 0 && burned <= supply;
    uint256 moved = realizedValue(burned, supply, capital);
    assert moved * supply <= burned * capital, "the capital moved rounds down";
    assert burned * capital <= supply * capital;
    assert moved <= capital, "at most the source's capital";
    assert (capital - moved) * supply >= capital * (supply - burned), "the source's realized share price does not fall";
    assert burned == supply => moved == capital, "the whole supply moves the whole capital";
}

/// WTF-17, WTF-18: switchTranche, in either direction and for any number of shares asked for,
/// moves the realized value of the shares burned (capped at the supply), counts the rise of the
/// destination's accrued interest that the move causes, and mints what a deposit of the two
/// mints at the destination's deposit price before the move.
rule WTF17_switchIsRealizedValueThenDeposit(
    bool toJunior, uint256 asked, uint256 supply, uint256 destinationSupply,
    uint256 s, uint256 j, uint256 accrued, uint256 k, uint256 expected
) {
    require asked < AMOUNT() && supply < AMOUNT() && destinationSupply < AMOUNT() && k < BPS_ARGUMENT();
    require s + j + accrued + expected < AMOUNT();
    uint256 capitalMoved; uint256 accruedMoved; uint256 sharesMinted; bool priced;
    capitalMoved, accruedMoved, sharesMinted, priced =
        switchTranche(toJunior, asked, supply, destinationSupply, s, j, accrued, k, expected);

    uint256 burned = asked < supply ? asked : supply;
    uint256 sourceCapital = toJunior ? s : j;
    assert capitalMoved == realizedValue(burned, supply, sourceCapital), "the realized value of the shares burned";
    assert capitalMoved <= sourceCapital, "at most the capital of the source tranche";

    uint256 seniorAccrued; uint256 juniorAccrued;
    seniorAccrued, juniorAccrued = splitInterest(accrued, s, j, k);
    uint256 seniorAfter = toJunior ? assert_uint256(s - capitalMoved) : assert_uint256(s + capitalMoved);
    uint256 juniorAfter = toJunior ? assert_uint256(j + capitalMoved) : assert_uint256(j - capitalMoved);
    uint256 seniorAccruedAfter; uint256 juniorAccruedAfter;
    seniorAccruedAfter, juniorAccruedAfter = splitInterest(accrued, seniorAfter, juniorAfter, k);
    mathint rise = toJunior ? juniorAccruedAfter - juniorAccrued : seniorAccruedAfter - seniorAccrued;
    assert to_mathint(accruedMoved) == (rise > 0 ? rise : 0), "the rise of the destination's accrued interest";
    assert accruedMoved <= accrued;

    uint256 numerator = depositPriceNumerator(toJunior ? j : s, toJunior ? juniorAccrued : seniorAccrued, expected);
    uint256 depositShares; bool depositPriced;
    depositShares, depositPriced = sharesForValue(assert_uint256(capitalMoved + accruedMoved), destinationSupply, numerator);
    assert sharesMinted == depositShares && priced == depositPriced, "a deposit at the destination's deposit price before the move";
}
