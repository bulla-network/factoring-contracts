// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {VmSafe} from "forge-std/Vm.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {InvoiceFactoringModule} from "contracts/InvoiceFactoringModule.sol";
import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IV3Errors} from "contracts/interfaces/IV3Errors.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {CreditModuleBase} from "./CreditModuleBase.sol";
import {CreditMockUnderwriter} from "./mocks/CreditMocks.sol";

/// @notice Closing one of several invoices, recovery, kickbacks, accrual, bounds, external calls.
contract TestCreditClose is CreditModuleBase {
    uint256 internal constant SECONDS_PER_YEAR = 31_556_952;
    uint256 internal constant RAY = 1e27;

    // paying one of two invoices leaves the other's aggregate figures untouched.
    function test_closeOneOfTwoInvoices_keepsTheOtherFigures() public {
        uint256 amount = 100_000e6;
        uint256 idA = _createApproveFund(amount, 30, 8_000);
        uint256 idB = _createApproveFund(2 * amount, 60, 8_000);

        vm.warp(block.timestamp + 10 days);

        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(idA);
        IInvoiceFactoringModule.InvoiceApproval memory b = _approval(idB);
        uint256 drawnBefore = module.drawnCapital();
        uint256 withheldBefore = module.withheldFees();
        uint256 deployedBefore = module.deployedCapital();
        uint256 accruedBefore = module.accruedProfits();

        _payInFull(idA);

        assertEq(module.drawnCapital(), drawnBefore - a.fundedAmountGross);
        assertEq(module.withheldFees(), withheldBefore - _withheldOfApproval(a));
        assertEq(module.deployedCapital(), deployedBefore - a.fundedAmountNet);
        assertEq(module.drawnCapital(), b.fundedAmountGross, "only B remains drawn");
        assertEq(module.deployedCapital(), b.fundedAmountNet, "only B remains deployed");
        assertEq(module.getActiveInvoicesCount(), 1);
        assertEq(module.getActiveInvoiceAt(0), idB);
        // Accrued profits: only B's rate over 10 days (A's removed).
        uint256 expectedAccrued = b.perSecondInterestRateRay * 10 days / RAY;
        assertEq(module.accruedProfits(), expectedAccrued);
        assertGt(accruedBefore, expectedAccrued);
    }

    function _withheldOfApproval(IInvoiceFactoringModule.InvoiceApproval memory a) internal pure returns (uint256) {
        return a.fundedAmountGross - a.fundedAmountNet - (a.protocolFeeAndInsurancePremium & type(uint128).max)
            - (a.protocolFeeAndInsurancePremium >> 128);
    }

    // reconciling one impaired invoice removes only it from impairedInvoices (mixed id order).
    function test_reconcileImpaired_removesOnlyThatInvoiceFromList() public {
        uint256 a = _createApproveFund(10_000e6, 30, 8_000);
        uint256 b = _createApproveFund(10_000e6, 30, 8_000);
        uint256 c = _createApproveFund(10_000e6, 30, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        vm.startPrank(insurer);
        module.impairInvoice(a);
        module.impairInvoice(c);
        module.impairInvoice(b); // list order [a, c, b] with ids 1, 3, 2
        vm.stopPrank();
        assertEq(module.impairedInvoices(0), a);
        assertEq(module.impairedInvoices(1), c);
        assertEq(module.impairedInvoices(2), b);
        vm.warp(block.timestamp + 1);
        _payInFull(b);

        assertEq(uint8(module.invoiceStatus(b)), uint8(IInvoiceFactoringModule.InvoiceStatus.PAID));
        // list must be [a, c]
        uint256 len = _impairedCount();
        assertEq(len, 2, "b removed, a and c remain");
        assertEq(module.impairedInvoices(0), a);
        assertEq(module.impairedInvoices(1), c);
    }

    function _impairedCount() internal view returns (uint256 n) {
        while (true) {
            try module.impairedInvoices(n) returns (uint256) {
                n++;
            } catch {
                break;
            }
        }
    }

    // reconcile of a first impaired invoice (array of 2, target index 0).
    function test_reconcileImpaired_removesFirstOfTwo() public {
        uint256 a = _createApproveFund(10_000e6, 30, 8_000);
        uint256 b = _createApproveFund(10_000e6, 30, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        vm.startPrank(insurer);
        module.impairInvoice(a);
        module.impairInvoice(b);
        vm.stopPrank();
        vm.warp(block.timestamp + 1);
        _payInFull(a);
        assertEq(_impairedCount(), 1);
        assertEq(module.impairedInvoices(0), b);
    }

    // reconcile with target at index 0 when list has one entry kills loop bounds.
    function test_reconcileImpaired_singleEntryRemoved() public {
        uint256 a = _createApproveFund(10_000e6, 30, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        vm.prank(insurer);
        module.impairInvoice(a);
        vm.warp(block.timestamp + 1);
        _payInFull(a);
        assertEq(_impairedCount(), 0);
    }

    // an IMPAIRED invoice absent from impairedInvoices reconciles without touching the list.
    function test_reconcileImpaired_listEmpty_noRevert() public {
        uint256 a = _createApproveFund(10_000e6, 30, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        vm.prank(insurer);
        module.impairInvoice(a);
        vm.store(address(module), bytes32(uint256(16)), bytes32(0));
        vm.warp(block.timestamp + 1);
        _payInFull(a);
        assertEq(uint8(module.invoiceStatus(a)), uint8(IInvoiceFactoringModule.InvoiceStatus.PAID));
    }

    // accrued profits across a batch of two and one single funding, then after paying one.
    function test_accruedProfits_twoFundingTimes_sumThenPayOne() public {
        vm.warp(1000);
        // Align the accrual checkpoint with the new block time (it was initialized in setUp at 1.7e9).
        vm.store(address(module), bytes32(uint256(10)), bytes32(uint256(1000)));

        uint256 a = _createInvoice(100_000e6, 90);
        uint256 b = _createInvoice(200_000e6, 90);
        _approve(a, 8_000);
        _approve(b, 8_000);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](2);
        p[0] = _params(a, 8_000, 0);
        p[1] = _params(b, 8_000, 0);
        address[] memory r = new address[](1);
        vm.prank(factorer);
        module.fundInvoices(p, r);
        uint256 ra = _approval(a).perSecondInterestRateRay;
        uint256 rb = _approval(b).perSecondInterestRateRay;

        vm.warp(1000 + 10 days);
        uint256 c = _createApproveFund(50_000e6, 90, 8_000);
        uint256 rc = _approval(c).perSecondInterestRateRay;
        assertGt(ra, 0);
        assertGt(rb, 0);
        assertGt(rc, 0);

        vm.warp(1000 + 10 days + 20 days);
        uint256 expected = (ra * 30 days + rb * 30 days + rc * 20 days) / RAY;
        assertEq(module.accruedProfits(), expected, "each invoice's rate times its own elapsed time");

        _payInFull(a);
        assertEq(module.accruedProfits(), (rb * 30 days + rc * 20 days) / RAY);
        vm.warp(1000 + 10 days + 20 days + 5 days);
        assertEq(module.accruedProfits(), (rb * 35 days + rc * 25 days) / RAY);
    }

    // two zero-address receiver slots add both nets to the factorer; latest maturity is the max.
    function test_fundBatch_twoZeroReceiverSlotsAndDescendingDueDates() public {
        uint256 a = _createInvoice(100_000e6, 60);
        uint256 b = _createInvoice(50_000e6, 30);
        _approve(a, 8_000);
        _approve(b, 8_000);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](2);
        p[0] = _params(a, 8_000, 0);
        p[1] = _params(b, 8_000, 1);
        address[] memory r = new address[](2);
        uint256 before = asset.balanceOf(factorer);
        vm.prank(factorer);
        uint256[] memory nets = module.fundInvoices(p, r);
        uint256 expectedNetA = _expectedNet(a, 100_000e6, 60, 8_000);
        uint256 expectedNetB = _expectedNet(b, 50_000e6, 30, 8_000);
        assertEq(nets[0], expectedNetA);
        assertEq(nets[1], expectedNetB);
        assertEq(asset.balanceOf(factorer) - before, expectedNetA + expectedNetB, "two zero slots pay the factorer once with the sum");
        assertEq(pool.lastDrawMaturity(), block.timestamp + 60 days, "maturity is the later of the two due dates");
        assertEq(module.drawnCapital(), _approval(a).fundedAmountGross + _approval(b).fundedAmountGross);
    }

    function _expectedNet(uint256, uint256 amount, uint256 daysDue, uint16 upfront)
        internal
        pure
        returns (uint256 net)
    {
        uint256 gross = amount * upfront / 10000;
        uint256 pf = Math.mulDiv(amount, uint256(PROTOCOL_FEE_APR_BPS) * daysDue * 1 days, 10000 * 365 days);
        uint256 premium = amount * INSURANCE_FEE_BPS / 10000;
        uint256 secs = daysDue * 1 days;
        uint256 y = Math.mulDiv(uint256(RATE_BPS) * 1000, secs, SECONDS_PER_YEAR);
        uint256 s = Math.mulDiv(uint256(SPREAD_BPS) * 1000, secs, SECONDS_PER_YEAR);
        uint256 ad = Math.mulDiv(uint256(ADMIN_FEE_BPS) * 1000, secs, SECONDS_PER_YEAR);
        uint256 totalRate = y + s + ad;
        uint256 fees = Math.mulDiv(amount, totalRate, 10_000_000);
        uint256 totalFees = fees + pf + premium;
        net = gross > totalFees ? gross - totalFees : 0;
    }

    // recovery after a previously applied amount, recovered < applied: nothing new is paid.
    function test_recovery_secondStepLowerRecovered_doesNothing() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        vm.prank(insurer);
        module.impairInvoice(id);
        (,, uint256 paidAtImpair,) = module.impairmentInfo(id);
        uint256 recoverable = 10_000e6 - paidAtImpair;
        // Simulate a prior recovery applied larger than the recovered amount now.
        _setRecoveryApplied(id, recoverable + 1_000e6);
        uint256 insurerBefore = escrow.poolRoleBalance(Payees.INSURER);
        uint256 adminBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);
        uint256 recoveredBefore = pool.totalRecovered();
        _payInFull(id);
        assertEq(escrow.poolRoleBalance(Payees.INSURER), insurerBefore, "no second insurer credit");
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), adminBefore, "no second admin credit");
        assertEq(pool.totalRecovered(), recoveredBefore, "no second investor recovery");
        assertEq(module.recoveryApplied(id), recoverable + 1_000e6, "applied amount unchanged");
    }

    // recovered == applied: early return, no RecoveryApplied event and no transfers.
    function test_recovery_secondStepEqualRecovered_doesNothing() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        vm.prank(insurer);
        module.impairInvoice(id);
        uint256 recoverable = 10_000e6;
        _setRecoveryApplied(id, recoverable);
        vm.recordLogs();
        _payInFull(id);
        uint256 recoveryEvents = 0;
        bytes32 topic = keccak256("RecoveryApplied(uint256,uint256,uint256,uint256,uint256,uint256)");
        VmSafe.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length > 0 && logs[i].topics[0] == topic) recoveryEvents++;
        }
        assertEq(recoveryEvents, 0, "no RecoveryApplied event when recovered == applied");
    }

    // second step applies only the difference, pays down adminFeeShortfall, emits RecoveryApplied.
    function test_recovery_secondStep_appliesDifferenceAndPaysShortfall() public {
        vm.startPrank(owner);
        module.setAdminFeeBps(5_000);
        module.setInsuranceParams(INSURANCE_FEE_BPS, 1, RECOVERY_RATIO_BPS);
        vm.stopPrank();
        uint256 amount = 10_000e6;
        uint256 id = _createApproveFund(amount, 30, 5_000);
        // Pay part before impairment, so the post-impairment recovery is a fraction of the shortfall.
        vm.prank(debtor);
        provider.pay(id, 9_000e6);
        vm.warp(block.timestamp + 400 days);
        vm.prank(insurer);
        module.impairInvoice(id);
        (, uint256 purchasePrice,,) = module.impairmentInfo(id);
        uint256 shortfall = module.adminFeeShortfall(id);
        assertGt(shortfall, 0);

        // Prior applied: purchase price + a quarter of shortfall, so a quarter has been paid already.
        uint256 quarter = shortfall / 4;
        uint256 applied = purchasePrice + quarter;
        _setRecoveryApplied(id, applied);
        _setAdminFeeShortfall(id, shortfall - quarter);

        uint256 recovered = amount - 9_000e6; // the rest of the invoice paid after impairment
        uint256 delta = recovered - applied;
        (uint256 insurerNow, uint256 adminNow, uint256 investorNow) =
            _split(purchasePrice, shortfall, recovered, RECOVERY_RATIO_BPS);
        (uint256 insurerBefore, uint256 adminBefore, uint256 investorBefore) =
            _split(purchasePrice, shortfall, applied, RECOVERY_RATIO_BPS);
        uint256 adminAmount = adminNow - adminBefore;
        uint256 investorAmount = investorNow - investorBefore;
        uint256 insurerAmount = insurerNow - insurerBefore;
        uint256 remaining = (shortfall - quarter) - adminAmount;
        assertGt(remaining, 0);
        uint256 insurerEscrowBefore = escrow.poolRoleBalance(Payees.INSURER);

        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.AdminFeeShortfallPaid(id, adminAmount, remaining);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.RecoveryApplied(id, delta, insurerAmount, adminAmount, investorAmount, recovered);
        _payInFull(id);

        assertEq(module.adminFeeShortfall(id), remaining);
        assertEq(module.recoveryApplied(id), recovered);
        assertEq(escrow.poolRoleBalance(Payees.INSURER) - insurerEscrowBefore, insurerAmount);
    }

    // second step with investor share (applied beyond purchase + shortfall).
    function test_recovery_secondStep_investorDifference() public {
        vm.startPrank(owner);
        module.setAdminFeeBps(5_000);
        module.setInsuranceParams(INSURANCE_FEE_BPS, 1, RECOVERY_RATIO_BPS);
        vm.stopPrank();
        uint256 amount = 10_000e6;
        uint256 id = _createApproveFund(amount, 30, 5_000);
        vm.warp(block.timestamp + 400 days);
        vm.prank(insurer);
        module.impairInvoice(id);
        (, uint256 purchasePrice,,) = module.impairmentInfo(id);
        uint256 shortfall = module.adminFeeShortfall(id);
        uint256 applied = purchasePrice + shortfall + 1_000e6;
        _setRecoveryApplied(id, applied);
        _setAdminFeeShortfall(id, 0);

        uint256 recovered = amount;
        (uint256 insurerNow, uint256 adminNow, uint256 investorNow) =
            _split(purchasePrice, shortfall, recovered, RECOVERY_RATIO_BPS);
        (uint256 insurerBefore, uint256 adminBefore, uint256 investorBefore) =
            _split(purchasePrice, shortfall, applied, RECOVERY_RATIO_BPS);
        uint256 investorAmount = investorNow - investorBefore;
        uint256 insurerAmount = insurerNow - insurerBefore;
        assertEq(adminNow, adminBefore, "shortfall fully paid by the first step");
        uint256 recoveredBefore = pool.totalRecovered();

        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.RecoveryApplied(id, recovered - applied, insurerAmount, 0, investorAmount, recovered);
        _payInFull(id);

        assertEq(pool.totalRecovered() - recoveredBefore, investorAmount, "only the investor difference is recovered");
        assertEq(module.recoveryApplied(id), recovered);
    }

    function _split(uint256 purchasePrice, uint256 shortfall, uint256 recovered, uint16 ratio)
        internal
        pure
        returns (uint256 insurerPart, uint256 adminPart, uint256 investorPart)
    {
        uint256 repaid = recovered < purchasePrice ? recovered : purchasePrice;
        uint256 rest = recovered - repaid;
        adminPart = rest < shortfall ? rest : shortfall;
        uint256 excess = rest - adminPart;
        investorPart = Math.mulDiv(excess, ratio, 10000);
        insurerPart = repaid + excess - investorPart;
    }

    function _setRecoveryApplied(uint256 id, uint256 value) internal {
        bytes32 slot = keccak256(abi.encode(id, uint256(26)));
        vm.store(address(module), slot, bytes32(value));
        assertEq(module.recoveryApplied(id), value);
    }

    function _setAdminFeeShortfall(uint256 id, uint256 value) internal {
        bytes32 slot = keccak256(abi.encode(id, uint256(25)));
        vm.store(address(module), slot, bytes32(value));
        assertEq(module.adminFeeShortfall(id), value);
    }

    // parameter boundaries.
    function test_initialize_bounds_minEqualsMax_and_adminFeeAtLimit() public {
        // min == max accepted
        InvoiceFactoringModule m1 = InvoiceFactoringModule(Clones.clone(address(implementation)));
        CreditMockUnderwriter u1 = new CreditMockUnderwriter(address(m1));
        m1.initialize(address(pool), IInvoiceProviderAdapterV3(address(provider)), address(u1), 500, 500, 10000, 10000, 10000, 10000);
        (uint16 min, uint16 max) = m1.rateBounds();
        assertEq(min, 500);
        assertEq(max, 500);
        assertEq(m1.adminFeeBps(), 10000);
        assertEq(m1.insuranceFeeBps(), 10000);
        assertEq(m1.impairmentGrossGainBps(), 10000);
        assertEq(m1.recoveryProfitRatioBps(), 10000);

        // adminFee 10001 rejected
        InvoiceFactoringModule m2 = InvoiceFactoringModule(Clones.clone(address(implementation)));
        CreditMockUnderwriter u2 = new CreditMockUnderwriter(address(m2));
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        m2.initialize(address(pool), IInvoiceProviderAdapterV3(address(provider)), address(u2), 500, 500, 10001, 0, 0, 0);

        // min > max rejected
        InvoiceFactoringModule m3 = InvoiceFactoringModule(Clones.clone(address(implementation)));
        CreditMockUnderwriter u3 = new CreditMockUnderwriter(address(m3));
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("minRateBps"), 501, 0, 500)
        );
        m3.initialize(address(pool), IInvoiceProviderAdapterV3(address(provider)), address(u3), 501, 500, 0, 0, 0, 0);
    }

    function test_setters_acceptAndRejectBoundaries() public {
        vm.startPrank(owner);
        module.setAdminFeeBps(10000);
        assertEq(module.adminFeeBps(), 10000);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        module.setAdminFeeBps(10001);
        module.setInsuranceParams(10000, 10000, 10000);
        assertEq(module.insuranceFeeBps(), 10000);
        assertEq(module.impairmentGrossGainBps(), 10000);
        assertEq(module.recoveryProfitRatioBps(), 10000);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        module.setInsuranceParams(10001, 10000, 10000);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        module.setInsuranceParams(10000, 10001, 10000);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        module.setInsuranceParams(10000, 10000, 10001);
        vm.stopPrank();
    }

    function test_feesEqualGross_revertsFeesExceedFundedAmount() public {
        // upfront 10000, insurance fee 10000 bps, protocol fee 0 (due now): protocol+premium == gross.
        registry.setProtocolFeeAprBps(0);
        vm.prank(owner);
        module.setInsuranceParams(10000, GROSS_GAIN_BPS, RECOVERY_RATIO_BPS);
        uint256 id = provider.createInvoice(factorer, debtor, address(asset), 10_000e6, block.timestamp, GRACE);
        _approve(id, 10000);
        vm.expectRevert(IInvoiceFactoringModule.FeesExceedFundedAmount.selector);
        _fund(id, 10000);
    }

    // callback failure at funding, impair failure, receiver index > length, preview receiver.
    function test_fund_revertsWhenCallbackTargetCallFails() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        vm.mockCallRevert(
            address(provider),
            abi.encodeWithSelector(provider.setPaidClaimCallback.selector),
            "CALLBACK_FAIL"
        );
        vm.expectRevert(IInvoiceFactoringModule.InvoiceSetPaidCallbackFailed.selector);
        _fund(id, 8_000);
    }

    function test_impair_revertsWhenImpairTargetCallFails() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        vm.mockCallRevert(address(provider), abi.encodeWithSelector(provider.impairClaim.selector), "IMPAIR_FAIL");
        vm.prank(insurer);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceImpairFailed.selector);
        module.impairInvoice(id);
    }

    function test_fund_revertsReceiverIndexAboveLength() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = _params(id, 8_000, 2);
        address[] memory r = new address[](1);
        vm.prank(factorer);
        vm.expectRevert(IInvoiceFactoringModule.InvalidReceiverAddressIndex.selector);
        module.fundInvoices(p, r);
    }

    function test_preview_passesNonZeroReceiverToUnderwriter() public {
        uint256 id = _createInvoice(10_000e6, 30);
        provider.initializeInvoice(id);
        _approve(id, 8_000);
        IUnderwriterModule.Request memory req = IUnderwriterModule.Request({
            invoiceId: id,
            factorer: factorer,
            receiver: receiver,
            factorerUpfrontBps: 8_000,
            invoice: provider.getInvoiceDetails(id)
        });
        vm.expectCall(address(underwriter), abi.encodeCall(IUnderwriterModule.previewUnderwrite, (req, "")));
        (bool allowed,,) = module.previewUnderwriteById(id, factorer, receiver, 8_000, "");
        assertTrue(allowed);
    }
}
