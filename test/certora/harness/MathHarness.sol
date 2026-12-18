// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {WaterfallMath} from "contracts/libraries/WaterfallMath.sol";
import {FeeCalculations} from "contracts/libraries/FeeCalculations.sol";

/// @notice External entry points to `WaterfallMath` (and to the one function of `FeeCalculations` that
///         INV-3 is about), with flat arguments and results, so that the Certora rules of
///         test/certora/specs/ can call the compiled library. Each function passes its arguments on
///         and returns what the library returns: nothing is computed here.
contract MathHarness {
    // ---- loss, recovery, interest

    function splitLoss(uint256 loss, uint256 juniorCapital) external pure returns (uint256 junior, uint256 senior) {
        WaterfallMath.LossSplit memory split = WaterfallMath.splitLoss(loss, juniorCapital);
        return (split.junior, split.senior);
    }

    function splitRecovery(
        uint256 recovered,
        uint256 seniorCapital,
        uint256 juniorCapital,
        uint256 seniorLoss,
        uint256 juniorLoss,
        uint256 riskTransferBps
    )
        external
        pure
        returns (uint256 senior, uint256 junior, uint256 surplus, uint256 surplusSenior, uint256 surplusJunior)
    {
        WaterfallMath.RecoverySplit memory split = WaterfallMath.splitRecovery(
            recovered, seniorCapital, juniorCapital, seniorLoss, juniorLoss, riskTransferBps
        );
        return (split.senior, split.junior, split.surplus, split.surplusSplit.senior, split.surplusSplit.junior);
    }

    function splitInterest(uint256 interest, uint256 seniorCapital, uint256 juniorCapital, uint256 riskTransferBps)
        external
        pure
        returns (uint256 senior, uint256 junior)
    {
        return WaterfallMath.splitInterest(interest, seniorCapital, juniorCapital, riskTransferBps);
    }

    function routeInterest(
        uint256 interest,
        uint256 seniorCapital,
        uint256 juniorCapital,
        uint256 riskTransferBps,
        uint256 seniorLoss,
        bool inAsset
    ) external pure returns (uint256 senior, uint256 junior, uint256 redirected, uint256 restored) {
        WaterfallMath.InterestSplit memory split = WaterfallMath.routeInterest(
            interest, seniorCapital, juniorCapital, riskTransferBps, seniorLoss, inAsset
        );
        return (split.senior, split.junior, split.redirected, split.restored);
    }

    function returnCapital(
        uint256 drawnClosed,
        uint256 principalReturned,
        uint256 realizedInterest,
        uint256 seniorCapital,
        uint256 juniorCapital,
        uint256 seniorLoss,
        uint256 riskTransferBps,
        bool interestInAsset
    )
        external
        pure
        returns (
            uint256 loss,
            uint256 lossJunior,
            uint256 lossSenior,
            uint256 interestSenior,
            uint256 interestJunior,
            uint256 redirected,
            uint256 restored
        )
    {
        WaterfallMath.ReturnResult memory result = WaterfallMath.returnCapital(
            WaterfallMath.ReturnInput({
                drawnClosed: drawnClosed,
                principalReturned: principalReturned,
                realizedInterest: realizedInterest,
                seniorCapital: seniorCapital,
                juniorCapital: juniorCapital,
                seniorLoss: seniorLoss,
                riskTransferBps: riskTransferBps,
                interestInAsset: interestInAsset
            })
        );
        return (
            result.loss,
            result.lossSplit.junior,
            result.lossSplit.senior,
            result.interest.senior,
            result.interest.junior,
            result.interest.redirected,
            result.interest.restored
        );
    }

    // ---- expected recovery

    function expectedRecoveryOfLoss(uint256 loss, uint256 recoveryStartBps) external pure returns (uint256) {
        return WaterfallMath.expectedRecoveryOfLoss(loss, recoveryStartBps);
    }

    function expectedRecoveryAfter(uint256 expectedNow, uint256 added, uint256 restored)
        external
        pure
        returns (uint256)
    {
        return WaterfallMath.expectedRecoveryAfter(expectedNow, added, restored);
    }

    function fade(uint256 figure, uint256 fixedAt, uint256 at, uint256 creation, uint256 halfLife)
        external
        pure
        returns (uint256)
    {
        return WaterfallMath.fadeExpectedRecovery(figure, fixedAt, at, creation, halfLife);
    }

    // ---- the two prices

    function realizedValue(uint256 shares, uint256 supply, uint256 capital) external pure returns (uint256) {
        return WaterfallMath.realizedValue(shares, supply, capital);
    }

    function sharesForRealizedValue(uint256 value, uint256 supply, uint256 capital) external pure returns (uint256) {
        return WaterfallMath.sharesForRealizedValue(value, supply, capital);
    }

    function depositPriceNumerator(uint256 capital, uint256 accruedProfits, uint256 expectedRecovery)
        external
        pure
        returns (uint256)
    {
        return WaterfallMath.depositPriceNumerator(capital, accruedProfits, expectedRecovery);
    }

    function sharesForValue(uint256 value, uint256 supply, uint256 numerator)
        external
        pure
        returns (uint256 shares, bool priced)
    {
        return WaterfallMath.sharesForValue(value, supply, numerator);
    }

    function valueForShares(uint256 shares, uint256 supply, uint256 numerator)
        external
        pure
        returns (uint256 value, bool priced)
    {
        return WaterfallMath.valueForShares(shares, supply, numerator);
    }

    // ---- the switch of tranche

    function switchTranche(
        bool toJunior,
        uint256 sharesBurned,
        uint256 sourceSupply,
        uint256 destinationSupply,
        uint256 seniorCapital,
        uint256 juniorCapital,
        uint256 accruedInterest,
        uint256 riskTransferBps,
        uint256 destinationExpectedRecovery
    ) external pure returns (uint256 capitalMoved, uint256 accruedMoved, uint256 sharesMinted, bool priced) {
        WaterfallMath.SwitchResult memory result = WaterfallMath.switchTranche(
            WaterfallMath.SwitchInput({
                toJunior: toJunior,
                sharesBurned: sharesBurned,
                sourceSupply: sourceSupply,
                destinationSupply: destinationSupply,
                seniorCapital: seniorCapital,
                juniorCapital: juniorCapital,
                accruedInterest: accruedInterest,
                riskTransferBps: riskTransferBps,
                destinationExpectedRecovery: destinationExpectedRecovery
            })
        );
        return (result.capitalMoved, result.accruedMoved, result.sharesMinted, result.priced);
    }

    // ---- the Junior minimum

    function juniorMinimumMet(uint256 juniorCapital, uint256 drawnCapital, uint256 minJuniorRatioBps)
        external
        pure
        returns (bool)
    {
        return WaterfallMath.juniorMinimumMet(juniorCapital, drawnCapital, minJuniorRatioBps);
    }

    function juniorRatioBps(uint256 juniorCapital, uint256 drawnCapital) external pure returns (uint256) {
        return WaterfallMath.juniorRatioBps(juniorCapital, drawnCapital);
    }

    function juniorCoverHeadroom(uint256 juniorCapital, uint256 drawnCapital, uint256 minJuniorRatioBps)
        external
        pure
        returns (uint256)
    {
        return WaterfallMath.juniorCoverHeadroom(juniorCapital, drawnCapital, minJuniorRatioBps);
    }

    function juniorReleasable(uint256 juniorCapital, uint256 drawnCapital, uint256 minJuniorRatioBps)
        external
        pure
        returns (uint256)
    {
        return WaterfallMath.juniorReleasable(juniorCapital, drawnCapital, minJuniorRatioBps);
    }

    // ---- FeeCalculations: the interest one invoice has accrued (INV-3)

    function accruedInterest(uint256 perSecondInterestRateRay, uint256 secondsElapsed) external pure returns (uint256) {
        return FeeCalculations.calculateAccruedInterest(perSecondInterestRateRay, secondsElapsed);
    }
}
