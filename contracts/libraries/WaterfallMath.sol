// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

/// @title Waterfall math of a V3 pool
/// @notice The stateless arithmetic of the Senior / Junior waterfall: how a loss, a recovery and
///         interest are shared between the two tranches, how the Junior part of interest pays
///         back Senior's loss, how the expected recovery fades, the two prices, the switch of
///         tranche and the Junior minimum. PoolCore reads its state, calls these functions and
///         books what they return. Nothing here reads storage, the clock or another contract.
///
///         Invariants (docs/v3/invariants.md): WTF-1, WTF-2, WTF-3, WTF-4, WTF-9, WTF-10, WTF-13,
///         WTF-16 to WTF-21, INV-7.
///
/// @dev Input bounds. Every function is total on these bounds: it never reverts and never
///      overflows (WTF-16).
///      - amounts (capital, losses, interest, shares, supplies, expected recovery) `< 2**128`, and
///        so is the numerator of a deposit price: the capital, accrued interest and expected
///        recovery of the pool together stay below `2**128` (3.4e20 tokens of 18 decimals);
///      - `halfLife < 2**64` and every timestamp `< 2**64`;
///      - bps arguments `< 2**16` (they are `uint16` settings): `riskTransferBps` and
///        `recoveryStartBps` are read as at most 10_000, and `minJuniorRatioBps` is used as given.
///      A count of shares burned above the supply is read as the whole supply.
///      A function that adds two or three amounts returns up to `3 * 2**128`, still far from
///      overflow. Above the bounds a function may revert on overflow; it never returns a wrong
///      figure silently.
///
///      How each property is checked.
///      - `test/halmos/` proves on the compiled bytecode the properties that hold whatever
///        the divisions return: conservation, the loss and recovery orders, the redirection,
///        the bookkeeping of the expected recovery.
///      - `test/lemmas/` proves with z3, over the integers and with no bound on the inputs,
///        the properties that rest on the value of a division: the rounding of the interest
///        split and of the two prices, a deposit redeemed at once, the switch, the Junior
///        minimum, the fade's halving, monotonicity and two-step bound, the INV-3 bound and
///        the absence of overflow within the bounds above. It works on the formulas of this
///        file written as integer formulas, not on the bytecode. That file,
///        `test/lemmas/model.generated.smt2`, is generated from this one by
///        `test/lemmas/generate-model.ts` (`make lemmas_model`) and committed; `make test`
///        fails when it is stale, and `WaterfallMathModel.generated.t.sol` checks on the
///        compiled library the values the generated formulas compute.
///      - `test/foundry/v3/math/` fuzzes all of them on the Solidity, at the bounds. One
///        property is fuzzed only: `FeeCalculations.calculateTargetFees` equals its V2.2
///        copy.
///
///      Rounding (INV-7). Nothing here is carried from V2.2: `FeeCalculations` keeps the V2.2
///      formulas and their rounding (`Math.mulDiv`, down). The math of this library rounds
///      against whoever the result pays or credits, and its splits lose nothing:
///      - the interest split rounds Senior's part down and gives Junior the rest; a loss, a
///        recovery and a redirection are split exactly;
///      - the realized value of shares (an exit, `capitalMoved`) and the shares minted for a
///        value (a deposit, a switch, a cover) round down; the value a given number of shares
///        costs at the deposit price (`previewMint`) rounds up;
///      - the expected recovery rounds down when a loss adds to it and when it fades, so the
///        deposit price never counts more than the pool's own rule;
///      - the Junior minimum rounds against the Junior holder who exits and the borrower who
///        draws: `juniorReleasable` rounds the capital Junior must keep up, `juniorCoverHeadroom`
///        rounds what may be drawn down.
///
///      INV-3 rounding bound (fixed by DEV-3249). The invoice module keeps the V2.2 checkpoint
///      of accrued interest: every invoice `i` adds `perSecondInterestRateRay_i` per second to an
///      aggregate kept in RAY (1e27), and `accruedProfits()` is that aggregate divided by RAY,
///      rounded down. The aggregate is exact (integer products and sums, no division), so it
///      equals `sum_i rate_i * e_i` with `e_i` the seconds since invoice `i` was funded. With `n`
///      active invoices and `a_i = FeeCalculations.calculateAccruedInterest(rate_i, e_i)` the
///      interest invoice `i` has accrued:
///          sum_i a_i  <=  accruedProfits()  <=  sum_i a_i + (n - 1)      (n >= 1; 0 when n == 0)
///      in wei of the asset: a floor of a sum exceeds the sum of the floors by less than the
///      number of terms. The checkpoint never underflows when invoice `i` is removed: at that
///      moment it holds exactly `sum_j rate_j * e_j >= rate_i * e_i`. Against the exact
///      interest `principal * targetYieldBps * e / (SECONDS_PER_YEAR * 10_000)` the module is
///      lower by at most one wei in total while `sum_i e_i < 1e27`, because each per-second
///      rate is rounded down by less than one RAY unit. `test/halmos/AccruedProfitsCheck.t.sol`
///      proves the checkpoint exact for two invoices; `test/lemmas/accrued-profits.smt2`
///      proves the step of the induction on `n` that gives the bound for any number of
///      invoices; `test/foundry/v3/math/` fuzzes the bound for eight.
library WaterfallMath {
    /// @notice Denominator of every bps figure.
    uint256 internal constant BPS = 10_000;

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice A loss shared between the tranches: Junior first, then Senior (WTF-2, WTF-3).
    struct LossSplit {
        uint256 junior;
        uint256 senior;
    }

    /// @notice Interest (or net idle yield) shared between the tranches (WTF-1, WTF-9, WTF-20).
    /// @param senior Senior's own part by the split: `seniorInterest`.
    /// @param junior What Junior receives: its part by the split less `redirected`:
    ///        `juniorInterest`.
    /// @param redirected Junior's part that goes to Senior because Senior has an unrecovered
    ///        loss. Routed as `senior` is.
    /// @param restored Part of `redirected` that lowers `unrecoveredLoss(SENIOR)`: all of it when
    ///        the interest is paid in the asset, zero otherwise.
    struct InterestSplit {
        uint256 senior;
        uint256 junior;
        uint256 redirected;
        uint256 restored;
    }

    /// @notice A recovery shared between the tranches: Senior's loss first, then Junior's, and the
    ///         rest is interest (WTF-4).
    /// @param senior Restored to Senior.
    /// @param junior Restored to Junior.
    /// @param surplus Beyond both losses: realized interest, split in `surplusSplit`.
    /// @param surplusSplit The surplus by the interest split, on the capitals after the
    ///        restorations. Nothing is redirected: both losses are zero when there is a surplus.
    struct RecoverySplit {
        uint256 senior;
        uint256 junior;
        uint256 surplus;
        InterestSplit surplusSplit;
    }

    /// @notice What `returnCapital` reads of the pool.
    /// @param drawnClosed Drawn capital the call closes.
    /// @param principalReturned Part of it that came back; PoolCore has checked it is at most
    ///        `drawnClosed` (`ReturnExceedsClosed`).
    /// @param realizedInterest Interest paid in, in the interest token.
    /// @param seniorCapital `trancheCapital(SENIOR)` before the call.
    /// @param juniorCapital `trancheCapital(JUNIOR)` before the call.
    /// @param seniorLoss `unrecoveredLoss(SENIOR)` before the call.
    /// @param riskTransferBps `IPoolSettings.riskTransferBps`, the plan's `k`.
    /// @param interestInAsset Whether the interest token is the pool asset.
    struct ReturnInput {
        uint256 drawnClosed;
        uint256 principalReturned;
        uint256 realizedInterest;
        uint256 seniorCapital;
        uint256 juniorCapital;
        uint256 seniorLoss;
        uint256 riskTransferBps;
        bool interestInAsset;
    }

    /// @notice What `returnCapital` books.
    /// @param loss `drawnClosed - principalReturned`.
    /// @param lossSplit The loss by tranche. Both capitals fall by their part, and both
    ///        `unrecoveredLoss` figures rise by it.
    /// @param interest The interest split, made on the capitals and the Senior loss after the
    ///        loss is booked.
    struct ReturnResult {
        uint256 loss;
        LossSplit lossSplit;
        InterestSplit interest;
    }

    /// @notice What a switch of tranche reads of the pool (WTF-17, WTF-18).
    /// @param toJunior True for Senior to Junior (`switchTranche`), false for Junior to Senior
    ///        (`settleSwitch`).
    /// @param sharesBurned Shares of the source tranche burned.
    /// @param sourceSupply `totalSupply()` of the source vault before the burn.
    /// @param destinationSupply `totalSupply()` of the destination vault before the mint.
    /// @param seniorCapital `trancheCapital(SENIOR)` before the move.
    /// @param juniorCapital `trancheCapital(JUNIOR)` before the move.
    /// @param accruedInterest The pool's total accrued, unrealized interest, the figure
    ///        `trancheAccruedProfits` splits. Zero in a pool with a reward distributor.
    /// @param riskTransferBps `IPoolSettings.riskTransferBps`.
    /// @param destinationExpectedRecovery `expectedRecovery(destination)` now.
    struct SwitchInput {
        bool toJunior;
        uint256 sharesBurned;
        uint256 sourceSupply;
        uint256 destinationSupply;
        uint256 seniorCapital;
        uint256 juniorCapital;
        uint256 accruedInterest;
        uint256 riskTransferBps;
        uint256 destinationExpectedRecovery;
    }

    /// @notice What a switch of tranche books.
    /// @param capitalMoved Realized value of the burned shares, rounded down: the source's
    ///        capital falls by it and the destination's rises by it.
    /// @param accruedMoved The rise of `trancheAccruedProfits(destination)` the move causes.
    /// @param sharesMinted Destination shares worth `capitalMoved + accruedMoved` at the
    ///        destination's deposit price before the move, rounded down.
    /// @param priced False when the destination has shares and a deposit price of zero:
    ///        PoolCore reverts `TrancheHasNoValue(destination)`, and `sharesMinted` is 0.
    struct SwitchResult {
        uint256 capitalMoved;
        uint256 accruedMoved;
        uint256 sharesMinted;
        bool priced;
    }

    // ------------------------------------------------------------------
    // Loss, recovery, interest
    // ------------------------------------------------------------------

    /// @notice Shares a loss: Junior's capital first, down to zero, then Senior (WTF-2, WTF-3,
    ///         WTF-13 for an idle loss).
    /// @dev `junior + senior == loss` exactly, and `senior > 0` only if `junior ==
    ///      juniorCapital`. PoolCore's SOL-10 (`D <= S + J`) keeps `senior <= seniorCapital`; this
    ///      function does not need it. In a single-tranche pool `S == 0` and `loss <= J`, so
    ///      `senior == 0` (WTF-10).
    function splitLoss(uint256 loss, uint256 juniorCapital) internal pure returns (LossSplit memory split) {
        split.junior = loss < juniorCapital ? loss : juniorCapital;
        split.senior = loss - split.junior;
    }

    /// @notice Shares recovery proceeds: Senior's unrecovered loss first, then Junior's, and the
    ///         rest is realized interest split by the waterfall (WTF-4, `IPoolCore.recoverLoss`).
    /// @param recovered Recovery proceeds.
    /// @param seniorCapital `trancheCapital(SENIOR)` before the call.
    /// @param juniorCapital `trancheCapital(JUNIOR)` before the call.
    /// @param seniorLoss `unrecoveredLoss(SENIOR)` before the call.
    /// @param juniorLoss `unrecoveredLoss(JUNIOR)` before the call.
    /// @param riskTransferBps `IPoolSettings.riskTransferBps`.
    function splitRecovery(
        uint256 recovered,
        uint256 seniorCapital,
        uint256 juniorCapital,
        uint256 seniorLoss,
        uint256 juniorLoss,
        uint256 riskTransferBps
    ) internal pure returns (RecoverySplit memory split) {
        split.senior = recovered < seniorLoss ? recovered : seniorLoss;
        uint256 rest = recovered - split.senior;
        split.junior = rest < juniorLoss ? rest : juniorLoss;
        split.surplus = rest - split.junior;
        if (split.surplus > 0) {
            (split.surplusSplit.senior, split.surplusSplit.junior) = splitInterest(
                split.surplus, seniorCapital + split.senior, juniorCapital + split.junior, riskTransferBps
            );
        }
    }

    /// @notice The waterfall split of interest, alone (WTF-9): Senior receives its pro-rata
    ///         share less `riskTransferBps` of that share, and Junior the rest. This is also the
    ///         split `trancheAccruedProfits` and `trancheAccruedInterest` apply.
    /// @dev `senior = floor(floor(interest * S / (S + J)) * (10_000 - k) / 10_000)`, `junior =
    ///      interest - senior`. With `k == 0` Senior's part is its pro-rata share rounded down;
    ///      for any `k` it is at most that and does not rise with `k`. With `S == 0` (a
    ///      single-tranche pool, or a Senior tranche with no capital) Junior receives all of
    ///      it, whatever `k` (WTF-10). With `S > 0` and `J == 0` Junior still receives the `k`
    ///      part: it is the premium for the first loss its shares carry.
    function splitInterest(uint256 interest, uint256 seniorCapital, uint256 juniorCapital, uint256 riskTransferBps)
        internal
        pure
        returns (uint256 senior, uint256 junior)
    {
        if (seniorCapital > 0) {
            uint256 k = riskTransferBps < BPS ? riskTransferBps : BPS;
            uint256 proRata = interest * seniorCapital / (seniorCapital + juniorCapital);
            // Two roundings down, so that no product exceeds 256 bits within the input bounds.
            senior = proRata * (BPS - k) / BPS;
        }
        junior = interest - senior;
    }

    /// @notice The split of interest with Senior's loss paid back first (WTF-1, WTF-20).
    /// @param interest Interest to share.
    /// @param seniorCapital `trancheCapital(SENIOR)` at the split (after the call's loss).
    /// @param juniorCapital `trancheCapital(JUNIOR)` at the split (after the call's loss).
    /// @param riskTransferBps `k`; 0 for idle yield, which is split pro rata (WTF-13).
    /// @param seniorLoss `unrecoveredLoss(SENIOR)` once the call has booked its own loss.
    /// @param inAsset Whether `interest` is paid in the pool asset.
    /// @dev `senior + junior + redirected == interest`. In the asset `redirected == min(j, L)`
    ///      and `restored == redirected`; in another token `redirected == j` while `L > 0` and
    ///      `restored == 0`. `junior > 0` only if `L - restored == 0`.
    function routeInterest(
        uint256 interest,
        uint256 seniorCapital,
        uint256 juniorCapital,
        uint256 riskTransferBps,
        uint256 seniorLoss,
        bool inAsset
    ) internal pure returns (InterestSplit memory split) {
        uint256 juniorPart;
        (split.senior, juniorPart) = splitInterest(interest, seniorCapital, juniorCapital, riskTransferBps);
        if (seniorLoss > 0) {
            if (inAsset) {
                split.redirected = juniorPart < seniorLoss ? juniorPart : seniorLoss;
                split.restored = split.redirected;
            } else {
                split.redirected = juniorPart;
            }
        }
        split.junior = juniorPart - split.redirected;
    }

    /// @notice The waterfall of one `returnCapital` (WTF-1, WTF-2, WTF-3, WTF-20): the loss
    ///         `drawnClosed - principalReturned` is booked first, Junior then Senior, and the
    ///         interest is split on the capitals and the Senior loss that leaves.
    /// @dev A `principalReturned` above `drawnClosed` counts as no loss; PoolCore reverts
    ///      `ReturnExceedsClosed` before it calls this.
    function returnCapital(ReturnInput memory input) internal pure returns (ReturnResult memory result) {
        result.loss =
            input.drawnClosed > input.principalReturned ? input.drawnClosed - input.principalReturned : 0;
        result.lossSplit = splitLoss(result.loss, input.juniorCapital);
        uint256 seniorAfterLoss =
            input.seniorCapital > result.lossSplit.senior ? input.seniorCapital - result.lossSplit.senior : 0;
        result.interest = routeInterest(
            input.realizedInterest,
            seniorAfterLoss,
            input.juniorCapital - result.lossSplit.junior,
            input.riskTransferBps,
            input.seniorLoss + result.lossSplit.senior,
            input.interestInAsset
        );
    }

    // ------------------------------------------------------------------
    // Expected recovery (WTF-21)
    // ------------------------------------------------------------------

    /// @notice What a credit loss `loss` adds to the expected recovery of the tranche that bears
    ///         it: `loss * recoveryStartBps / 10_000`, rounded down. An idle-vault loss adds
    ///         nothing; PoolCore does not call this for one.
    function expectedRecoveryOfLoss(uint256 loss, uint256 recoveryStartBps) internal pure returns (uint256) {
        uint256 bps = recoveryStartBps < BPS ? recoveryStartBps : BPS;
        return loss * bps / BPS;
    }

    /// @notice The expected recovery after a call that adds `added` (a credit loss,
    ///         `expectedRecoveryOfLoss`) and then lowers `unrecoveredLoss` by `restored`: the
    ///         money back comes off the figure first, down to zero.
    /// @param expectedNow The figure at the call's time (`fadeExpectedRecovery` to now).
    /// @dev If `expectedNow <= L` before the call, the result is at most `L + loss - restored`
    ///      after it, for any `added <= loss` and `restored <= L + loss`: the figure never
    ///      exceeds `unrecoveredLoss`.
    function expectedRecoveryAfter(uint256 expectedNow, uint256 added, uint256 restored)
        internal
        pure
        returns (uint256)
    {
        uint256 grown = expectedNow + added;
        return grown > restored ? grown - restored : 0;
    }

    /// @notice The expected recovery `figure`, fixed at time `fixedAt`, as it stands at time `at`
    ///         with nothing booked between: `figure * (2H - r(at)) / ((2H - r(fixedAt)) *
    ///         2^(n(at) - n(fixedAt)))`, rounded down, on the pool's clock that starts at
    ///         `creation` (`IPoolCore.expectedRecovery`, WTF-21).
    /// @dev Exactly `floor(figure / 2)` after any `H` seconds on the pool's clock, that is for
    ///      `fixedAt >= creation` (PoolCore never fixes a figure before the pool exists);
    ///      non-increasing in `at`; never above `figure`; linear between two period marks. Fading in two steps (fixing the rounded figure at a time
    ///      between) gives at most one unit less than one step, and never more: so PoolCore
    ///      fixes the figure only when a loss is booked or an amount restored, never on a
    ///      read, and the figure then depends only on the losses, the restorations and their
    ///      times. Returns `figure` when `at <= fixedAt`, and 0 when `halfLife == 0` (possible
    ///      only with `recoveryStartBps == 0`, where every figure is 0).
    function fadeExpectedRecovery(uint256 figure, uint256 fixedAt, uint256 at, uint256 creation, uint256 halfLife)
        internal
        pure
        returns (uint256)
    {
        if (halfLife == 0) return 0;
        if (at <= fixedAt || figure == 0) return figure;
        uint256 fromStart = fixedAt > creation ? fixedAt - creation : 0;
        uint256 toEnd = at > creation ? at - creation : 0;
        uint256 periods = toEnd / halfLife - fromStart / halfLife;
        uint256 faded = figure * (2 * halfLife - toEnd % halfLife) / (2 * halfLife - fromStart % halfLife);
        // A shift by 256 or more yields 0 in the EVM, as it should.
        return faded >> periods;
    }

    // ------------------------------------------------------------------
    // The two prices (WTF-19)
    // ------------------------------------------------------------------

    /// @notice Realized value of `shares` of a tranche, the value of a holding at the realized
    ///         share price: `shares * capital / supply`, rounded down. What an exit pays
    ///         (`settleRequest`, `capitalMoved`). 0 when `supply == 0`.
    function realizedValue(uint256 shares, uint256 supply, uint256 capital) internal pure returns (uint256) {
        if (supply == 0) return 0;
        return shares * capital / supply;
    }

    /// @notice Shares that `value` is worth at the realized share price: `value * supply /
    ///         capital`, rounded down, so that their realized value is at most `value`. What
    ///         `convertToShares` reports, and the shares a settlement can burn for the capital
    ///         it may pay out. One share per unit of value when the tranche has no shares; 0
    ///         when it has shares and no capital.
    function sharesForRealizedValue(uint256 value, uint256 supply, uint256 capital) internal pure returns (uint256) {
        if (supply == 0) return value;
        if (capital == 0) return 0;
        return value * supply / capital;
    }

    /// @notice The numerator of a tranche's deposit price, a total of the whole tranche and not
    ///         the value of a holding: `trancheCapital + trancheAccruedProfits + expectedRecovery`.
    ///         The deposit price is this figure over the supply, as the realized share price is
    ///         `capital` over the supply. Never below `capital`, so the deposit price is never
    ///         below the realized share price. `sharesForValue` and `valueForShares` take it.
    function depositPriceNumerator(uint256 capital, uint256 accruedProfits, uint256 expectedRecovery)
        internal
        pure
        returns (uint256)
    {
        return capital + accruedProfits + expectedRecovery;
    }

    /// @notice Shares a deposit, a switch or a cover of `value` mints at the deposit price:
    ///         `value * supply / depositPriceNumerator_`, rounded down; one share per unit of
    ///         value when the tranche has no shares.
    /// @param depositPriceNumerator_ `depositPriceNumerator` of the tranche, before the mint.
    /// @return shares Shares to mint.
    /// @return priced False when the tranche has shares and a deposit price of zero: PoolCore
    ///         reverts `TrancheHasNoValue`, and `shares` is 0.
    function sharesForValue(uint256 value, uint256 supply, uint256 depositPriceNumerator_)
        internal
        pure
        returns (uint256 shares, bool priced)
    {
        if (supply == 0) return (value, true);
        if (depositPriceNumerator_ == 0) return (0, false);
        return (value * supply / depositPriceNumerator_, true);
    }

    /// @notice Value `shares` cost at the deposit price (`previewMint`):
    ///         `shares * depositPriceNumerator_ / supply`, rounded up; one unit of value per share
    ///         when the tranche has no shares.
    /// @param depositPriceNumerator_ `depositPriceNumerator` of the tranche, before the mint.
    /// @return value Assets, before any entry fee.
    /// @return priced As in `sharesForValue`.
    function valueForShares(uint256 shares, uint256 supply, uint256 depositPriceNumerator_)
        internal
        pure
        returns (uint256 value, bool priced)
    {
        if (supply == 0) return (shares, true);
        if (depositPriceNumerator_ == 0) return (0, false);
        uint256 product = shares * depositPriceNumerator_;
        return (product / supply + (product % supply == 0 ? 0 : 1), true);
    }

    // ------------------------------------------------------------------
    // Tranche switch (WTF-17, WTF-18)
    // ------------------------------------------------------------------

    /// @notice Prices a switch of tranche by the rule of `IPoolCore.switchTranche`: the realized
    ///         value of the burned shares moves from source to destination capital, the accrued
    ///         interest that follows it is counted, and the destination shares are minted at the
    ///         destination's deposit price before the move.
    /// @dev The source's realized share price does not fall (`capitalMoved` rounds down). The
    ///      destination's deposit price does not fall, and the switcher's position at deposit
    ///      prices does not rise; up to the rounding of the two accrued splits, the
    ///      destination's realized share price does not fall either. PoolCore applies the
    ///      `ZeroAmount` rule for `capitalMoved == 0` and the `TrancheHasNoValue` rule for
    ///      `priced == false`.
    function switchTranche(SwitchInput memory input) internal pure returns (SwitchResult memory result) {
        uint256 sourceCapital = input.toJunior ? input.seniorCapital : input.juniorCapital;
        uint256 burned = input.sharesBurned < input.sourceSupply ? input.sharesBurned : input.sourceSupply;
        result.capitalMoved = realizedValue(burned, input.sourceSupply, sourceCapital);

        (uint256 seniorAccrued, uint256 juniorAccrued) =
            splitInterest(input.accruedInterest, input.seniorCapital, input.juniorCapital, input.riskTransferBps);
        uint256 seniorAfter = input.seniorCapital;
        uint256 juniorAfter = input.juniorCapital;
        if (input.toJunior) {
            seniorAfter -= result.capitalMoved;
            juniorAfter += result.capitalMoved;
        } else {
            seniorAfter += result.capitalMoved;
            juniorAfter -= result.capitalMoved;
        }
        (uint256 seniorAccruedAfter, uint256 juniorAccruedAfter) =
            splitInterest(input.accruedInterest, seniorAfter, juniorAfter, input.riskTransferBps);

        uint256 destinationCapital;
        uint256 destinationAccrued;
        if (input.toJunior) {
            destinationCapital = input.juniorCapital;
            destinationAccrued = juniorAccrued;
            result.accruedMoved = juniorAccruedAfter > juniorAccrued ? juniorAccruedAfter - juniorAccrued : 0;
        } else {
            destinationCapital = input.seniorCapital;
            destinationAccrued = seniorAccrued;
            result.accruedMoved = seniorAccruedAfter > seniorAccrued ? seniorAccruedAfter - seniorAccrued : 0;
        }
        (result.sharesMinted, result.priced) = sharesForValue(
            result.capitalMoved + result.accruedMoved,
            input.destinationSupply,
            depositPriceNumerator(destinationCapital, destinationAccrued, input.destinationExpectedRecovery)
        );
    }

    // ------------------------------------------------------------------
    // Junior minimum (WTF-6, WTF-7, WTF-10)
    // ------------------------------------------------------------------

    /// @notice Whether `juniorCapital * 10_000 >= minJuniorRatioBps * drawnCapital`.
    /// @dev Always true when `drawnCapital <= juniorCapital` and `minJuniorRatioBps <= 10_000`,
    ///      so always true in a single-tranche pool (WTF-10).
    function juniorMinimumMet(uint256 juniorCapital, uint256 drawnCapital, uint256 minJuniorRatioBps)
        internal
        pure
        returns (bool)
    {
        return juniorCapital * BPS >= minJuniorRatioBps * drawnCapital;
    }

    /// @notice Junior capital in bps of drawn capital, rounded down, for
    ///         `SubordinationBreached(currentBps, minBps)`. `type(uint256).max` when nothing is
    ///         drawn.
    function juniorRatioBps(uint256 juniorCapital, uint256 drawnCapital) internal pure returns (uint256) {
        if (drawnCapital == 0) return type(uint256).max;
        return juniorCapital * BPS / drawnCapital;
    }

    /// @notice The most that can still be drawn by the Junior minimum: the largest `p` with
    ///         `juniorCapital * 10_000 >= minJuniorRatioBps * (drawnCapital + p)`
    ///         (`IPoolCore.drawHeadroom`'s `juniorCover`). `type(uint256).max` when the minimum
    ///         is 0; 0 when the minimum already fails.
    function juniorCoverHeadroom(uint256 juniorCapital, uint256 drawnCapital, uint256 minJuniorRatioBps)
        internal
        pure
        returns (uint256)
    {
        if (minJuniorRatioBps == 0) return type(uint256).max;
        uint256 coverable = juniorCapital * BPS / minJuniorRatioBps;
        return coverable > drawnCapital ? coverable - drawnCapital : 0;
    }

    /// @notice The most Junior capital that can leave, by a settlement or a switch to Senior,
    ///         and keep `juniorCapital * 10_000 >= minJuniorRatioBps * drawnCapital`: Junior
    ///         keeps `ceil(minJuniorRatioBps * drawnCapital / 10_000)`. 0 when the minimum
    ///         already fails, so no Junior share settles then (WTF-7).
    function juniorReleasable(uint256 juniorCapital, uint256 drawnCapital, uint256 minJuniorRatioBps)
        internal
        pure
        returns (uint256)
    {
        uint256 product = minJuniorRatioBps * drawnCapital;
        uint256 kept = product / BPS + (product % BPS == 0 ? 0 : 1);
        return juniorCapital > kept ? juniorCapital - kept : 0;
    }
}
