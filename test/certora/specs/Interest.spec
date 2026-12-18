// WTF-9, WTF-1, WTF-10: the interest split. Senior's part is its pro-rata share when k == 0, at
// most that share for any k, never more than the interest, and it does not rise with k.
import "Common.spec";

/// WTF-9: the split loses nothing.
rule WTF9_splitLosesNothing(uint256 interest, uint256 s, uint256 j, uint256 k) {
    require interest < AMOUNT() && s < AMOUNT() && j < AMOUNT() && k < BPS_ARGUMENT();
    uint256 senior; uint256 junior;
    senior, junior = splitInterest(interest, s, j, k);
    assert senior + junior == interest;
}

/// WTF-9: with no risk transfer Senior's part is exactly its pro-rata share, rounded down.
rule WTF9_proRataWithNoRiskTransfer(uint256 interest, uint256 s, uint256 j) {
    require interest < AMOUNT() && s < AMOUNT() && j < AMOUNT() && s > 0;
    uint256 senior; uint256 junior;
    senior, junior = splitInterest(interest, s, j, 0);
    assert to_mathint(senior) == interest * s / (s + j);
}

/// WTF-9: for any k Senior's part is at most its pro-rata share.
rule WTF9_seniorAtMostProRata(uint256 interest, uint256 s, uint256 j, uint256 k) {
    require interest < AMOUNT() && s < AMOUNT() && j < AMOUNT() && k < BPS_ARGUMENT() && s > 0;
    uint256 senior; uint256 junior;
    senior, junior = splitInterest(interest, s, j, k);
    assert to_mathint(senior) <= interest * s / (s + j);
    assert senior * (s + j) <= interest * s;
}

/// WTF-9: Senior's part does not rise with k, and a k of 10_000 or more leaves it nothing.
rule WTF9_seniorDoesNotRiseWithRiskTransfer(uint256 interest, uint256 s, uint256 j, uint256 k, uint256 k2) {
    require interest < AMOUNT() && s < AMOUNT() && j < AMOUNT() && k <= k2 && k2 < BPS_ARGUMENT();
    uint256 senior; uint256 junior;
    senior, junior = splitInterest(interest, s, j, k);
    uint256 senior2; uint256 junior2;
    senior2, junior2 = splitInterest(interest, s, j, k2);
    assert senior2 <= senior;
    assert to_mathint(k2) >= BPS() => senior2 == 0;
}

/// WTF-10: with no Senior capital Junior receives all of it, whatever k.
rule WTF10_noSeniorCapitalGivesJuniorAll(uint256 interest, uint256 j, uint256 k) {
    require interest < AMOUNT() && j < AMOUNT() && k < BPS_ARGUMENT();
    uint256 senior; uint256 junior;
    senior, junior = splitInterest(interest, 0, j, k);
    assert senior == 0 && junior == interest;
}
