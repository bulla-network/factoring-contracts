// SPDX-License-Identifier: BUSL-1.1
// GENERATED FILE. DO NOT EDIT.
//
//   source      contracts/libraries/WaterfallMath.sol
//   generator   test/lemmas/generate-model.ts
//   regenerate  make lemmas_model
//
// `make test`, which runs on every pull request, fails when this file is not exactly what the generator
// writes from the source.
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {WaterfallMath} from "contracts/libraries/WaterfallMath.sol";

/// @title The integer model of WaterfallMath computes what the library computes
/// @notice The z3 lemmas of test/lemmas/ are proved on test/lemmas/model.generated.smt2, which
///         test/lemmas/generate-model.ts writes from the Solidity source. Every expected value below was
///         computed by evaluating that model, on inputs drawn from a fixed seed. A function of the library
///         that returned anything else would show that the generator mistranslated it.
contract WaterfallMathModelGenerated is Test {
    function test_model_splitLoss() public pure {
        {
            WaterfallMath.LossSplit memory r = WaterfallMath.splitLoss(15580824470378782397, 10000);
            assertEq(r.junior, 10000, "splitLoss.junior, vector 1");
            assertEq(r.senior, 15580824470378772397, "splitLoss.senior, vector 1");
        }
        {
            WaterfallMath.LossSplit memory r = WaterfallMath.splitLoss(16243792296282856614, 17135530325467271473);
            assertEq(r.junior, 16243792296282856614, "splitLoss.junior, vector 2");
            assertEq(r.senior, 0, "splitLoss.senior, vector 2");
        }
        {
            WaterfallMath.LossSplit memory r = WaterfallMath.splitLoss(0, 0);
            assertEq(r.junior, 0, "splitLoss.junior, vector 3");
            assertEq(r.senior, 0, "splitLoss.senior, vector 3");
        }
    }

    function test_model_splitRecovery() public pure {
        {
            WaterfallMath.RecoverySplit memory r = WaterfallMath.splitRecovery(2791126925676909180, 12523, 12523, 16066, 2479, 0);
            assertEq(r.senior, 16066, "splitRecovery.senior, vector 1");
            assertEq(r.junior, 2479, "splitRecovery.junior, vector 1");
            assertEq(r.surplus, 2791126925676890635, "splitRecovery.surplus, vector 1");
            assertEq(r.surplusSplit.senior, 1830550519102030840, "splitRecovery.surplusSplit.senior, vector 1");
            assertEq(r.surplusSplit.junior, 960576406574859795, "splitRecovery.surplusSplit.junior, vector 1");
            assertEq(r.surplusSplit.redirected, 0, "splitRecovery.surplusSplit.redirected, vector 1");
            assertEq(r.surplusSplit.restored, 0, "splitRecovery.surplusSplit.restored, vector 1");
        }
        {
            WaterfallMath.RecoverySplit memory r = WaterfallMath.splitRecovery(10000, 10000, 10000, 188764542290839650388506876766876820372, 113424667094839107632312711021, 4);
            assertEq(r.senior, 10000, "splitRecovery.senior, vector 2");
            assertEq(r.junior, 0, "splitRecovery.junior, vector 2");
            assertEq(r.surplus, 0, "splitRecovery.surplus, vector 2");
            assertEq(r.surplusSplit.senior, 0, "splitRecovery.surplusSplit.senior, vector 2");
            assertEq(r.surplusSplit.junior, 0, "splitRecovery.surplusSplit.junior, vector 2");
            assertEq(r.surplusSplit.redirected, 0, "splitRecovery.surplusSplit.redirected, vector 2");
            assertEq(r.surplusSplit.restored, 0, "splitRecovery.surplusSplit.restored, vector 2");
        }
        {
            WaterfallMath.RecoverySplit memory r = WaterfallMath.splitRecovery(0, 0, 1, 0, 0, 0);
            assertEq(r.senior, 0, "splitRecovery.senior, vector 3");
            assertEq(r.junior, 0, "splitRecovery.junior, vector 3");
            assertEq(r.surplus, 0, "splitRecovery.surplus, vector 3");
            assertEq(r.surplusSplit.senior, 0, "splitRecovery.surplusSplit.senior, vector 3");
            assertEq(r.surplusSplit.junior, 0, "splitRecovery.surplusSplit.junior, vector 3");
            assertEq(r.surplusSplit.redirected, 0, "splitRecovery.surplusSplit.redirected, vector 3");
            assertEq(r.surplusSplit.restored, 0, "splitRecovery.surplusSplit.restored, vector 3");
        }
        {
            WaterfallMath.RecoverySplit memory r = WaterfallMath.splitRecovery(16216, 4, 16216, 11, 0, 16216);
            assertEq(r.senior, 11, "splitRecovery.senior, vector 4");
            assertEq(r.junior, 0, "splitRecovery.junior, vector 4");
            assertEq(r.surplus, 16205, "splitRecovery.surplus, vector 4");
            assertEq(r.surplusSplit.senior, 0, "splitRecovery.surplusSplit.senior, vector 4");
            assertEq(r.surplusSplit.junior, 16205, "splitRecovery.surplusSplit.junior, vector 4");
            assertEq(r.surplusSplit.redirected, 0, "splitRecovery.surplusSplit.redirected, vector 4");
            assertEq(r.surplusSplit.restored, 0, "splitRecovery.surplusSplit.restored, vector 4");
        }
        {
            WaterfallMath.RecoverySplit memory r = WaterfallMath.splitRecovery(71520278964282295933592480930806420258, 0, 0, 0, 10000, 1);
            assertEq(r.senior, 0, "splitRecovery.senior, vector 5");
            assertEq(r.junior, 10000, "splitRecovery.junior, vector 5");
            assertEq(r.surplus, 71520278964282295933592480930806410258, "splitRecovery.surplus, vector 5");
            assertEq(r.surplusSplit.senior, 0, "splitRecovery.surplusSplit.senior, vector 5");
            assertEq(r.surplusSplit.junior, 71520278964282295933592480930806410258, "splitRecovery.surplusSplit.junior, vector 5");
            assertEq(r.surplusSplit.redirected, 0, "splitRecovery.surplusSplit.redirected, vector 5");
            assertEq(r.surplusSplit.restored, 0, "splitRecovery.surplusSplit.restored, vector 5");
        }
        {
            WaterfallMath.RecoverySplit memory r = WaterfallMath.splitRecovery(1223512002461975740820949598806, 469157096907926351221272085680, 10, 10000, 673603617899212270523019111256, 10000);
            assertEq(r.senior, 10000, "splitRecovery.senior, vector 6");
            assertEq(r.junior, 673603617899212270523019111256, "splitRecovery.junior, vector 6");
            assertEq(r.surplus, 549908384562763470297930477550, "splitRecovery.surplus, vector 6");
            assertEq(r.surplusSplit.senior, 0, "splitRecovery.surplusSplit.senior, vector 6");
            assertEq(r.surplusSplit.junior, 549908384562763470297930477550, "splitRecovery.surplusSplit.junior, vector 6");
            assertEq(r.surplusSplit.redirected, 0, "splitRecovery.surplusSplit.redirected, vector 6");
            assertEq(r.surplusSplit.restored, 0, "splitRecovery.surplusSplit.restored, vector 6");
        }
    }

    function test_model_splitInterest() public pure {
        {
            (uint256 senior, uint256 junior) = WaterfallMath.splitInterest(13, 13, 9, 13);
            assertEq(senior, 6, "splitInterest.senior, vector 1");
            assertEq(junior, 7, "splitInterest.junior, vector 1");
        }
        {
            (uint256 senior, uint256 junior) = WaterfallMath.splitInterest(0, 144012967407182670110497640160, 253433823169387594347733471387, 393603522909979467078547033689);
            assertEq(senior, 0, "splitInterest.senior, vector 2");
            assertEq(junior, 0, "splitInterest.junior, vector 2");
        }
        {
            (uint256 senior, uint256 junior) = WaterfallMath.splitInterest(10000, 0, 226337, 271508);
            assertEq(senior, 0, "splitInterest.senior, vector 3");
            assertEq(junior, 10000, "splitInterest.junior, vector 3");
        }
        {
            (uint256 senior, uint256 junior) = WaterfallMath.splitInterest(17688745465886378654, 8589511151447320950, 8693440009874733357, 10000);
            assertEq(senior, 0, "splitInterest.senior, vector 4");
            assertEq(junior, 17688745465886378654, "splitInterest.junior, vector 4");
        }
    }

    function test_model_routeInterest() public pure {
        {
            WaterfallMath.InterestSplit memory r = WaterfallMath.routeInterest(10000, 908175103880, 10000, 15, 12, true);
            assertEq(r.senior, 9984, "routeInterest.senior, vector 1");
            assertEq(r.junior, 4, "routeInterest.junior, vector 1");
            assertEq(r.redirected, 12, "routeInterest.redirected, vector 1");
            assertEq(r.restored, 12, "routeInterest.restored, vector 1");
        }
        {
            WaterfallMath.InterestSplit memory r = WaterfallMath.routeInterest(10000, 15436498928080362765, 13688, 521638210125112697, 586482237801107978, true);
            assertEq(r.senior, 0, "routeInterest.senior, vector 2");
            assertEq(r.junior, 0, "routeInterest.junior, vector 2");
            assertEq(r.redirected, 10000, "routeInterest.redirected, vector 2");
            assertEq(r.restored, 10000, "routeInterest.restored, vector 2");
        }
        {
            WaterfallMath.InterestSplit memory r = WaterfallMath.routeInterest(10000, 0, 0, 167725774447072898515520546944, 0, false);
            assertEq(r.senior, 0, "routeInterest.senior, vector 3");
            assertEq(r.junior, 10000, "routeInterest.junior, vector 3");
            assertEq(r.redirected, 0, "routeInterest.redirected, vector 3");
            assertEq(r.restored, 0, "routeInterest.restored, vector 3");
        }
        {
            WaterfallMath.InterestSplit memory r = WaterfallMath.routeInterest(7, 3, 10, 10000, 10000, false);
            assertEq(r.senior, 0, "routeInterest.senior, vector 4");
            assertEq(r.junior, 0, "routeInterest.junior, vector 4");
            assertEq(r.redirected, 7, "routeInterest.redirected, vector 4");
            assertEq(r.restored, 0, "routeInterest.restored, vector 4");
        }
        {
            WaterfallMath.InterestSplit memory r = WaterfallMath.routeInterest(10000, 964291527228, 0, 1, 1, true);
            assertEq(r.senior, 9999, "routeInterest.senior, vector 5");
            assertEq(r.junior, 0, "routeInterest.junior, vector 5");
            assertEq(r.redirected, 1, "routeInterest.redirected, vector 5");
            assertEq(r.restored, 1, "routeInterest.restored, vector 5");
        }
    }

    function test_model_returnCapital() public pure {
        {
            WaterfallMath.ReturnResult memory r = WaterfallMath.returnCapital(WaterfallMath.ReturnInput({drawnClosed: 502166901477, principalReturned: 4189, realizedInterest: 15, seniorCapital: 502166901477, juniorCapital: 10000, seniorLoss: 15888, riskTransferBps: 5324, interestInAsset: true}));
            assertEq(r.loss, 502166897288, "returnCapital.loss, vector 1");
            assertEq(r.lossSplit.junior, 10000, "returnCapital.lossSplit.junior, vector 1");
            assertEq(r.lossSplit.senior, 502166887288, "returnCapital.lossSplit.senior, vector 1");
            assertEq(r.interest.senior, 7, "returnCapital.interest.senior, vector 1");
            assertEq(r.interest.junior, 0, "returnCapital.interest.junior, vector 1");
            assertEq(r.interest.redirected, 8, "returnCapital.interest.redirected, vector 1");
            assertEq(r.interest.restored, 8, "returnCapital.interest.restored, vector 1");
        }
        {
            WaterfallMath.ReturnResult memory r = WaterfallMath.returnCapital(WaterfallMath.ReturnInput({drawnClosed: 10000, principalReturned: 10000, realizedInterest: 8624, seniorCapital: 0, juniorCapital: 4397, seniorLoss: 4406, riskTransferBps: 13044, interestInAsset: true}));
            assertEq(r.loss, 0, "returnCapital.loss, vector 2");
            assertEq(r.lossSplit.junior, 0, "returnCapital.lossSplit.junior, vector 2");
            assertEq(r.lossSplit.senior, 0, "returnCapital.lossSplit.senior, vector 2");
            assertEq(r.interest.senior, 0, "returnCapital.interest.senior, vector 2");
            assertEq(r.interest.junior, 4218, "returnCapital.interest.junior, vector 2");
            assertEq(r.interest.redirected, 4406, "returnCapital.interest.redirected, vector 2");
            assertEq(r.interest.restored, 4406, "returnCapital.interest.restored, vector 2");
        }
        {
            WaterfallMath.ReturnResult memory r = WaterfallMath.returnCapital(WaterfallMath.ReturnInput({drawnClosed: 8525197880286614957, principalReturned: 15077466839950671354, realizedInterest: 3089612959084402132, seniorCapital: 7501281280958691134, juniorCapital: 0, seniorLoss: 0, riskTransferBps: 12590782282883289874, interestInAsset: false}));
            assertEq(r.loss, 0, "returnCapital.loss, vector 3");
            assertEq(r.lossSplit.junior, 0, "returnCapital.lossSplit.junior, vector 3");
            assertEq(r.lossSplit.senior, 0, "returnCapital.lossSplit.senior, vector 3");
            assertEq(r.interest.senior, 0, "returnCapital.interest.senior, vector 3");
            assertEq(r.interest.junior, 3089612959084402132, "returnCapital.interest.junior, vector 3");
            assertEq(r.interest.redirected, 0, "returnCapital.interest.redirected, vector 3");
            assertEq(r.interest.restored, 0, "returnCapital.interest.restored, vector 3");
        }
        {
            WaterfallMath.ReturnResult memory r = WaterfallMath.returnCapital(WaterfallMath.ReturnInput({drawnClosed: 276210052996216844890379060199163412391, principalReturned: 257005681850333179878054683754241312342, realizedInterest: 0, seniorCapital: 6927, juniorCapital: 164563552318, seniorLoss: 10000, riskTransferBps: 47745555873429863946639430252376324339, interestInAsset: false}));
            assertEq(r.loss, 19204371145883665012324376444922100049, "returnCapital.loss, vector 4");
            assertEq(r.lossSplit.junior, 164563552318, "returnCapital.lossSplit.junior, vector 4");
            assertEq(r.lossSplit.senior, 19204371145883665012324376280358547731, "returnCapital.lossSplit.senior, vector 4");
            assertEq(r.interest.senior, 0, "returnCapital.interest.senior, vector 4");
            assertEq(r.interest.junior, 0, "returnCapital.interest.junior, vector 4");
            assertEq(r.interest.redirected, 0, "returnCapital.interest.redirected, vector 4");
            assertEq(r.interest.restored, 0, "returnCapital.interest.restored, vector 4");
        }
        {
            WaterfallMath.ReturnResult memory r = WaterfallMath.returnCapital(WaterfallMath.ReturnInput({drawnClosed: 0, principalReturned: 2849, realizedInterest: 7304, seniorCapital: 2763, juniorCapital: 11856, seniorLoss: 7304, riskTransferBps: 10000, interestInAsset: true}));
            assertEq(r.loss, 0, "returnCapital.loss, vector 5");
            assertEq(r.lossSplit.junior, 0, "returnCapital.lossSplit.junior, vector 5");
            assertEq(r.lossSplit.senior, 0, "returnCapital.lossSplit.senior, vector 5");
            assertEq(r.interest.senior, 0, "returnCapital.interest.senior, vector 5");
            assertEq(r.interest.junior, 0, "returnCapital.interest.junior, vector 5");
            assertEq(r.interest.redirected, 7304, "returnCapital.interest.redirected, vector 5");
            assertEq(r.interest.restored, 7304, "returnCapital.interest.restored, vector 5");
        }
    }

    function test_model_expectedRecoveryOfLoss() public pure {
        {
            uint256 r = WaterfallMath.expectedRecoveryOfLoss(308772737076909060117685606110, 1);
            assertEq(r, 30877273707690906011768560, "expectedRecoveryOfLoss, vector 1");
        }
        {
            uint256 r = WaterfallMath.expectedRecoveryOfLoss(126079989633193260461178573240387723560, 6805830649202638629094874868);
            assertEq(r, 126079989633193260461178573240387723560, "expectedRecoveryOfLoss, vector 2");
        }
        {
            uint256 r = WaterfallMath.expectedRecoveryOfLoss(10000, 10000);
            assertEq(r, 10000, "expectedRecoveryOfLoss, vector 3");
        }
    }

    function test_model_expectedRecoveryAfter() public pure {
        {
            uint256 r = WaterfallMath.expectedRecoveryAfter(2738772692940442484, 16327203581058020448, 11838692143781563899);
            assertEq(r, 7227284130216899033, "expectedRecoveryAfter, vector 1");
        }
        {
            uint256 r = WaterfallMath.expectedRecoveryAfter(0, 0, 0);
            assertEq(r, 0, "expectedRecoveryAfter, vector 2");
        }
        {
            uint256 r = WaterfallMath.expectedRecoveryAfter(10000, 0, 643198);
            assertEq(r, 0, "expectedRecoveryAfter, vector 3");
        }
    }

    function test_model_fadeExpectedRecovery() public pure {
        {
            uint256 r = WaterfallMath.fadeExpectedRecovery(10000, 14, 556993349824508902754818315372, 0, 539671851162346441974484793835);
            assertEq(r, 4919, "fadeExpectedRecovery, vector 1");
        }
        {
            uint256 r = WaterfallMath.fadeExpectedRecovery(0, 54623729369, 54623729369, 14765219931186541638, 331606251060705484068616776273343570406);
            assertEq(r, 0, "fadeExpectedRecovery, vector 2");
        }
        {
            uint256 r = WaterfallMath.fadeExpectedRecovery(10000, 0, 1, 869892, 10000);
            assertEq(r, 10000, "fadeExpectedRecovery, vector 3");
        }
        {
            uint256 r = WaterfallMath.fadeExpectedRecovery(0, 10000, 10, 505928940137916147176019318527, 0);
            assertEq(r, 0, "fadeExpectedRecovery, vector 4");
        }
        {
            uint256 r = WaterfallMath.fadeExpectedRecovery(675227, 675227, 520549, 772353, 1040456);
            assertEq(r, 675227, "fadeExpectedRecovery, vector 5");
        }
        {
            uint256 r = WaterfallMath.fadeExpectedRecovery(50051027180055091953933068274, 286032, 877079, 286032, 527325);
            assertEq(r, 23513470943667393049697524049, "fadeExpectedRecovery, vector 6");
        }
        {
            uint256 r = WaterfallMath.fadeExpectedRecovery(10000, 0, 10000, 10000, 14023875606377228798);
            assertEq(r, 10000, "fadeExpectedRecovery, vector 7");
        }
        {
            uint256 r = WaterfallMath.fadeExpectedRecovery(0, 1, 1880093192144278374, 8474, 7863863856395710515);
            assertEq(r, 0, "fadeExpectedRecovery, vector 8");
        }
    }

    function test_model_realizedValue() public pure {
        {
            uint256 r = WaterfallMath.realizedValue(5609, 653, 5609);
            assertEq(r, 48178, "realizedValue, vector 1");
        }
        {
            uint256 r = WaterfallMath.realizedValue(9, 0, 1);
            assertEq(r, 0, "realizedValue, vector 2");
        }
        {
            uint256 r = WaterfallMath.realizedValue(8146, 10000, 1473);
            assertEq(r, 1199, "realizedValue, vector 3");
        }
    }

    function test_model_sharesForRealizedValue() public pure {
        {
            uint256 r = WaterfallMath.sharesForRealizedValue(54221683224740421325827306662936606127, 81178073078910704355493238884857708635, 884200562073491483581125057837);
            assertEq(r, 4978069401989001266119404270660458800281134923, "sharesForRealizedValue, vector 1");
        }
        {
            uint256 r = WaterfallMath.sharesForRealizedValue(176286328889487095129033948853173015066, 176286328889487095129033948853173015066, 0);
            assertEq(r, 0, "sharesForRealizedValue, vector 2");
        }
        {
            uint256 r = WaterfallMath.sharesForRealizedValue(1, 0, 1084662427995644192242142583153);
            assertEq(r, 1, "sharesForRealizedValue, vector 3");
        }
    }

    function test_model_depositPriceNumerator() public pure {
        {
            uint256 r = WaterfallMath.depositPriceNumerator(233246, 233246, 233246);
            assertEq(r, 699738, "depositPriceNumerator, vector 1");
        }
        {
            uint256 r = WaterfallMath.depositPriceNumerator(7317427852542918602, 10000, 11611456501437322234);
            assertEq(r, 18928884353980250836, "depositPriceNumerator, vector 2");
        }
        {
            uint256 r = WaterfallMath.depositPriceNumerator(11, 11, 11);
            assertEq(r, 33, "depositPriceNumerator, vector 3");
        }
    }

    function test_model_sharesForValue() public pure {
        {
            (uint256 shares, bool priced) = WaterfallMath.sharesForValue(460751390584924523382179155994, 610633890606866779017126047003, 10000);
            assertEq(shares, 28135041423539654940119093613644131610966789608412011318, "sharesForValue.shares, vector 1");
            assertEq(priced, true, "sharesForValue.priced, vector 1");
        }
        {
            (uint256 shares, bool priced) = WaterfallMath.sharesForValue(51361172191456395549056888029966330129, 15431089874108738383150984279749335822, 0);
            assertEq(shares, 0, "sharesForValue.shares, vector 2");
            assertEq(priced, false, "sharesForValue.priced, vector 2");
        }
        {
            (uint256 shares, bool priced) = WaterfallMath.sharesForValue(2, 0, 0);
            assertEq(shares, 2, "sharesForValue.shares, vector 3");
            assertEq(priced, true, "sharesForValue.priced, vector 3");
        }
    }

    function test_model_valueForShares() public pure {
        {
            (uint256 value, bool priced) = WaterfallMath.valueForShares(17127195768019802821, 15723668523677031386, 1177897940242686644009043214329);
            assertEq(value, 1283039551928051494077787895061, "valueForShares.value, vector 1");
            assertEq(priced, true, "valueForShares.priced, vector 1");
        }
        {
            (uint256 value, bool priced) = WaterfallMath.valueForShares(10000, 1, 0);
            assertEq(value, 0, "valueForShares.value, vector 2");
            assertEq(priced, false, "valueForShares.priced, vector 2");
        }
        {
            (uint256 value, bool priced) = WaterfallMath.valueForShares(5902, 0, 12679);
            assertEq(value, 5902, "valueForShares.value, vector 3");
            assertEq(priced, true, "valueForShares.priced, vector 3");
        }
        {
            (uint256 value, bool priced) = WaterfallMath.valueForShares(692267579365361448677497990227, 9, 692267579365361448677497990227);
            assertEq(value, 53248266826708556911699728791482433197539629350402687501281, "valueForShares.value, vector 4");
            assertEq(priced, true, "valueForShares.priced, vector 4");
        }
    }

    function test_model_switchTranche() public pure {
        {
            WaterfallMath.SwitchResult memory r = WaterfallMath.switchTranche(WaterfallMath.SwitchInput({toJunior: false, sharesBurned: 815194125776, sourceSupply: 918600516681, destinationSupply: 486893440657296357612840531199, seniorCapital: 0, juniorCapital: 1043745186000, accruedInterest: 599458862205, riskTransferBps: 6397, destinationExpectedRecovery: 615023538380}));
            assertEq(r.capitalMoved, 926251323598, "switchTranche.capitalMoved, vector 1");
            assertEq(r.accruedMoved, 191671703777, "switchTranche.accruedMoved, vector 1");
            assertEq(r.sharesMinted, 885022044233250593372366326131, "switchTranche.sharesMinted, vector 1");
            assertEq(r.priced, true, "switchTranche.priced, vector 1");
        }
        {
            WaterfallMath.SwitchResult memory r = WaterfallMath.switchTranche(WaterfallMath.SwitchInput({toJunior: true, sharesBurned: 6651, sourceSupply: 0, destinationSupply: 0, seniorCapital: 1744, juniorCapital: 6370, accruedInterest: 193796986514879103359359813550180207731, riskTransferBps: 193796986514879103359359813550180207731, destinationExpectedRecovery: 0}));
            assertEq(r.capitalMoved, 0, "switchTranche.capitalMoved, vector 2");
            assertEq(r.accruedMoved, 0, "switchTranche.accruedMoved, vector 2");
            assertEq(r.sharesMinted, 0, "switchTranche.sharesMinted, vector 2");
            assertEq(r.priced, true, "switchTranche.priced, vector 2");
        }
        {
            WaterfallMath.SwitchResult memory r = WaterfallMath.switchTranche(WaterfallMath.SwitchInput({toJunior: false, sharesBurned: 1, sourceSupply: 1, destinationSupply: 1, seniorCapital: 0, juniorCapital: 8796516868084175855950222676362064306, accruedInterest: 1, riskTransferBps: 1063974154392, destinationExpectedRecovery: 0}));
            assertEq(r.capitalMoved, 8796516868084175855950222676362064306, "switchTranche.capitalMoved, vector 3");
            assertEq(r.accruedMoved, 0, "switchTranche.accruedMoved, vector 3");
            assertEq(r.sharesMinted, 0, "switchTranche.sharesMinted, vector 3");
            assertEq(r.priced, false, "switchTranche.priced, vector 3");
        }
        {
            WaterfallMath.SwitchResult memory r = WaterfallMath.switchTranche(WaterfallMath.SwitchInput({toJunior: true, sharesBurned: 164990238420431220537887907459227761660, sourceSupply: 335300124457047296169819515548233487702, destinationSupply: 22241755725127089121077576643, seniorCapital: 321378823268843768429497725447968488044, juniorCapital: 158266, accruedInterest: 308522886804524650888881942989381030961, riskTransferBps: 0, destinationExpectedRecovery: 209394924602191424070155136480565590288}));
            assertEq(r.capitalMoved, 158140020855246368211365917976418382743, "switchTranche.capitalMoved, vector 4");
            assertEq(r.accruedMoved, 151814034469763695986838337735730915766, "switchTranche.accruedMoved, vector 4");
            assertEq(r.sharesMinted, 32923063429777384040116580028, "switchTranche.sharesMinted, vector 4");
            assertEq(r.priced, true, "switchTranche.priced, vector 4");
        }
        {
            WaterfallMath.SwitchResult memory r = WaterfallMath.switchTranche(WaterfallMath.SwitchInput({toJunior: false, sharesBurned: 10000, sourceSupply: 14916, destinationSupply: 14642, seniorCapital: 14642, juniorCapital: 270801603516703202007103116962831368901, accruedInterest: 255244, riskTransferBps: 10000, destinationExpectedRecovery: 8203}));
            assertEq(r.capitalMoved, 181551088439731296599023274981785578506, "switchTranche.capitalMoved, vector 5");
            assertEq(r.accruedMoved, 0, "switchTranche.accruedMoved, vector 5");
            assertEq(r.sharesMinted, 116361174739966979417942604170860338826, "switchTranche.sharesMinted, vector 5");
            assertEq(r.priced, true, "switchTranche.priced, vector 5");
        }
    }

    function test_model_juniorMinimumMet() public pure {
        {
            bool r = WaterfallMath.juniorMinimumMet(441617392803605672400422235338, 0, 741995898768017576277204187155);
            assertEq(r, true, "juniorMinimumMet, vector 1");
        }
        {
            bool r = WaterfallMath.juniorMinimumMet(931054806037, 834933512379, 931054806037);
            assertEq(r, false, "juniorMinimumMet, vector 2");
        }
        {
            bool r = WaterfallMath.juniorMinimumMet(1024395, 10000, 1024395);
            assertEq(r, true, "juniorMinimumMet, vector 3");
        }
    }

    function test_model_juniorRatioBps() public pure {
        {
            uint256 r = WaterfallMath.juniorRatioBps(951899, 0);
            assertEq(r, 115792089237316195423570985008687907853269984665640564039457584007913129639935, "juniorRatioBps, vector 1");
        }
        {
            uint256 r = WaterfallMath.juniorRatioBps(13133489769989834927041198238410151816, 1);
            assertEq(r, 131334897699898349270411982384101518160000, "juniorRatioBps, vector 2");
        }
        {
            uint256 r = WaterfallMath.juniorRatioBps(5265, 61);
            assertEq(r, 863114, "juniorRatioBps, vector 3");
        }
    }

    function test_model_juniorCoverHeadroom() public pure {
        {
            uint256 r = WaterfallMath.juniorCoverHeadroom(207558747169938134460497343834, 15, 126907971890);
            assertEq(r, 16355059818452050629512, "juniorCoverHeadroom, vector 1");
        }
        {
            uint256 r = WaterfallMath.juniorCoverHeadroom(8, 5, 0);
            assertEq(r, 115792089237316195423570985008687907853269984665640564039457584007913129639935, "juniorCoverHeadroom, vector 2");
        }
        {
            uint256 r = WaterfallMath.juniorCoverHeadroom(0, 69524073710840784187178346815281745430, 244222431141148339065750483211381685574);
            assertEq(r, 0, "juniorCoverHeadroom, vector 3");
        }
        {
            uint256 r = WaterfallMath.juniorCoverHeadroom(0, 0, 10000);
            assertEq(r, 0, "juniorCoverHeadroom, vector 4");
        }
    }

    function test_model_juniorReleasable() public pure {
        {
            uint256 r = WaterfallMath.juniorReleasable(10000, 6817, 1);
            assertEq(r, 9999, "juniorReleasable, vector 1");
        }
        {
            uint256 r = WaterfallMath.juniorReleasable(0, 0, 12953856344261756494);
            assertEq(r, 0, "juniorReleasable, vector 2");
        }
        {
            uint256 r = WaterfallMath.juniorReleasable(377556, 10000, 796279);
            assertEq(r, 0, "juniorReleasable, vector 3");
        }
    }
}
