// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {WaterfallMath} from "contracts/libraries/WaterfallMath.sol";

/// @title Symbolic proofs of WaterfallMath (Halmos)
/// @notice `make halmos` runs every `check_` function; `forge test` ignores them. Every amount is a `uint128`
///         argument, so Halmos explores all of them; a bound beyond the type is stated on the function.
///
///         What these proofs cover, and what they leave to test/certora/. The solvers Halmos can use (yices, z3,
///         bitwuzla) work on 256-bit words and do not decide a 256-bit division, by a symbolic divisor or by a
///         constant such as 10_000, in any useful time: measured on DEV-3249, `(a * b / c) * c <= a * b` does not
///         finish in two minutes even with 16-bit inputs, because the operations stay 256 bits wide. Halmos first
///         treats a division as an unknown function, and proves a property at once when it holds whatever the
///         division returns; otherwise it needs the real division and does not finish. So the checks below are the
///         properties that hold for any result of the library's divisions: conservation, the loss and recovery
///         orders, the redirection of Junior's interest and the bookkeeping of the expected recovery. A path that
///         reverts is not a counterexample: a call that reverts distributes nothing. The properties that rest on
///         the value of a division (the fade's halving, monotonicity and two-step bound, Senior's part at most pro
///         rata, the rounding of the prices, the Junior minimum, no overflow) are proved by the Certora Prover in
///         test/certora/ (`make certora`) and fuzzed on the Solidity in test/foundry/v3/math/TestWaterfallMath.t.sol.
contract WaterfallMathCheck is Test {
    // ------------------------------------------------------------------
    // Conservation (WTF-1, WTF-2, WTF-4) and the loss order (WTF-3)
    // ------------------------------------------------------------------

    /// What returnCapital distributes equals what came in: the loss to the wei, the interest to the wei; Senior takes
    /// no principal loss while Junior has capital; Junior receives interest only once Senior's loss is back to zero.
    function check_returnCapital_conserves(
        uint128 drawnClosed,
        uint128 principalReturned,
        uint128 interest,
        uint128 s,
        uint128 j,
        uint128 seniorLoss,
        uint16 k,
        bool inAsset
    ) public pure {
        vm.assume(principalReturned <= drawnClosed);
        WaterfallMath.ReturnResult memory r = WaterfallMath.returnCapital(
            WaterfallMath.ReturnInput({
                drawnClosed: drawnClosed,
                principalReturned: principalReturned,
                realizedInterest: interest,
                seniorCapital: s,
                juniorCapital: j,
                seniorLoss: seniorLoss,
                riskTransferBps: k,
                interestInAsset: inAsset
            })
        );
        assert(r.loss == uint256(drawnClosed) - principalReturned);
        assert(r.lossSplit.junior + r.lossSplit.senior == r.loss);
        assert(r.lossSplit.junior <= j);
        if (r.lossSplit.senior > 0) assert(r.lossSplit.junior == j);
        assert(r.interest.senior + r.interest.junior + r.interest.redirected == interest);
        uint256 lossAfter = uint256(seniorLoss) + r.lossSplit.senior - r.interest.restored;
        if (r.interest.junior > 0) assert(lossAfter == 0);
        if (inAsset) assert(r.interest.restored == r.interest.redirected);
        else assert(r.interest.restored == 0);
    }

    /// What recoverLoss distributes equals what came in; Senior is restored before Junior; a surplus only once both
    /// losses are back to zero, and it is split without loss.
    function check_recoverLoss_conservesAndRestoresSeniorFirst(
        uint128 recovered,
        uint128 s,
        uint128 j,
        uint128 seniorLoss,
        uint128 juniorLoss,
        uint16 k
    ) public pure {
        WaterfallMath.RecoverySplit memory r = WaterfallMath.splitRecovery(recovered, s, j, seniorLoss, juniorLoss, k);
        assert(r.senior + r.junior + r.surplus == recovered);
        assert(r.senior <= seniorLoss && r.junior <= juniorLoss);
        if (r.junior > 0) assert(r.senior == seniorLoss);
        if (r.surplus > 0) assert(r.senior == seniorLoss && r.junior == juniorLoss);
        assert(r.surplusSplit.senior + r.surplusSplit.junior == r.surplus);
        assert(r.surplusSplit.redirected == 0);
    }

    // ------------------------------------------------------------------
    // Expected recovery (WTF-21)
    // ------------------------------------------------------------------

    /// Never above unrecoveredLoss: with the figure at most the loss before the call, a booked loss that adds at most
    /// itself (`expectedRecoveryOfLoss`, proved by Certora) and money back that comes off the figure first leave it at most the
    /// loss after the call (WTF-21).
    function check_expectedRecovery_neverAboveLoss(
        uint128 expected,
        uint128 loss,
        uint128 lossAdded,
        uint128 added,
        uint128 restored
    ) public pure {
        vm.assume(expected <= loss && added <= lossAdded);
        vm.assume(restored <= uint256(loss) + lossAdded);
        uint256 after_ = WaterfallMath.expectedRecoveryAfter(expected, added, restored);
        uint256 lossAfter = uint256(loss) + lossAdded - restored;
        assert(after_ <= lossAfter);
        // money back comes off the figure first
        uint256 grown = uint256(expected) + added;
        assert(after_ == (restored < grown ? grown - restored : 0));
    }

    /// Recovery switched off: with recoveryStartBps == 0 a loss adds nothing.
    function check_expectedRecovery_switchedOff(uint128 loss) public pure {
        assert(WaterfallMath.expectedRecoveryOfLoss(loss, 0) == 0);
    }

    /// The fade never revives a figure of zero, and leaves the figure alone before its time.
    function check_fade_trivialCases(uint128 figure, uint40 fixedAt, uint40 at, uint40 creation, uint64 halfLife)
        public
        pure
    {
        if (figure == 0) assert(WaterfallMath.fadeExpectedRecovery(0, fixedAt, at, creation, halfLife) == 0);
        if (at <= fixedAt && halfLife > 0) {
            assert(WaterfallMath.fadeExpectedRecovery(figure, fixedAt, at, creation, halfLife) == figure);
        }
        if (halfLife == 0) assert(WaterfallMath.fadeExpectedRecovery(figure, fixedAt, at, creation, 0) == 0);
    }

    /// Junior's interest pays Senior's loss first, for idle yield as for interest (WTF-13, WTF-20).
    function check_routeInterest_redirect(uint128 interest, uint128 s, uint128 j, uint16 k, uint128 seniorLoss, bool inAsset)
        public
        pure
    {
        WaterfallMath.InterestSplit memory r = WaterfallMath.routeInterest(interest, s, j, k, seniorLoss, inAsset);
        assert(r.senior + r.junior + r.redirected == interest);
        if (seniorLoss == 0) assert(r.redirected == 0 && r.restored == 0);
        if (inAsset) {
            assert(r.restored == r.redirected && r.restored <= seniorLoss);
            if (r.junior > 0) assert(r.restored == seniorLoss);
        } else {
            assert(r.restored == 0);
            if (seniorLoss > 0) assert(r.junior == 0);
        }
        if (s == 0) assert(r.senior == 0);
    }

    /// A single-tranche pool (S == 0, so no Senior loss): Junior bears the whole loss and receives all the interest,
    /// whatever k (WTF-10, WTF-22).
    function check_singleTranche(uint128 drawnClosed, uint128 principalReturned, uint128 interest, uint128 j, uint16 k)
        public
        pure
    {
        vm.assume(principalReturned <= drawnClosed && drawnClosed - principalReturned <= j); // SOL-10: D <= J
        WaterfallMath.ReturnResult memory r = WaterfallMath.returnCapital(
            WaterfallMath.ReturnInput({
                drawnClosed: drawnClosed,
                principalReturned: principalReturned,
                realizedInterest: interest,
                seniorCapital: 0,
                juniorCapital: j,
                seniorLoss: 0,
                riskTransferBps: k,
                interestInAsset: true
            })
        );
        assert(r.lossSplit.senior == 0 && r.lossSplit.junior == r.loss);
        assert(r.interest.senior == 0 && r.interest.redirected == 0 && r.interest.junior == interest);
    }
}
