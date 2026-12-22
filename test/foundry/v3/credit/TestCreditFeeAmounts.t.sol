// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {InvoiceFactoringModule} from "contracts/InvoiceFactoringModule.sol";
import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {IRateModel} from "contracts/interfaces/IRateModel.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {CreditFeeOracle} from "./CreditFeeOracle.sol";
import {CreditMockUnderwriter} from "./mocks/CreditMocks.sol";
import {TestRateModel} from "../helpers/TestRateModel.sol";

/// @notice Exact fee amounts at funding/payment/unfactor/impairment,
///         fundedAmountNet, partial payments, protocol fee/tenor, fee formula edge cases.
contract TestCreditFeeAmounts is CreditFeeOracle {
    function _warpCheckpoint(uint256 t) internal {
        vm.warp(t);
        vm.store(address(module), bytes32(uint256(10)), bytes32(uint256(t)));
    }

    function _newModuleWithMinRate(uint16 minRate) internal returns (InvoiceFactoringModule m, CreditMockUnderwriter u) {
        m = InvoiceFactoringModule(Clones.clone(address(implementation)));
        u = new CreditMockUnderwriter(address(m));
        m.initialize(
            address(pool),
            IInvoiceProviderAdapterV3(address(provider)),
            address(u),
            minRate,
            MAX_RATE_BPS,
            0,
            INSURANCE_FEE_BPS,
            GROSS_GAIN_BPS,
            RECOVERY_RATIO_BPS
        );
        pool.setModule(address(m));
        vm.prank(factorer);
        provider.setApprovalForAll(address(m), true);
        vm.prank(factorer);
        asset.approve(address(m), type(uint256).max);
        vm.prank(insurer);
        asset.approve(address(m), type(uint256).max);
    }

    function _approvalOn(InvoiceFactoringModule m, uint256 id)
        internal
        view
        returns (IInvoiceFactoringModule.InvoiceApproval memory a)
    {
        (
            a.approved, a.creditor, a.validUntil, a.invoiceDueDate, a.impairmentDate, a.fundedTimestamp,
            a.fundedAmountGross, a.fundedAmountNet, a.initialInvoiceValue, a.initialPaidAmount,
            a.protocolFeeAndInsurancePremium, a.receiverAddress, a.feeParams, a.perSecondInterestRateRay
        ) = m.approvedInvoices(id);
    }

    function _protocolFeeOn(InvoiceFactoringModule m, uint256 id) internal view returns (uint256) {
        return _approvalOn(m, id).protocolFeeAndInsurancePremium & type(uint128).max;
    }

    function _premiumOn(InvoiceFactoringModule m, uint256 id) internal view returns (uint256) {
        return _approvalOn(m, id).protocolFeeAndInsurancePremium >> 128;
    }

    // fundedAmountNet is gross minus admin, interest, spread, protocol fee and premium.
    function test_fundSingle_fundedAmountNetExact() public {
        uint256 amount = 100_000e6;
        uint256 id = _createInvoice(amount, 60);
        _approve(id, 8_000);
        uint256 before = asset.balanceOf(factorer);
        uint256 net = _fund(id, 8_000);

        uint256 gross = amount * 8_000 / 10_000;
        uint256 pf = Math.mulDiv(amount, uint256(PROTOCOL_FEE_APR_BPS) * 60 days, 10_000 * 365 days);
        uint256 premium = amount * INSURANCE_FEE_BPS / 10_000;
        uint256 fees = Math.mulDiv(amount, _totalFeeRate(RATE_BPS, SPREAD_BPS, ADMIN_FEE_BPS, 60 days), 10_000_000);
        uint256 expectedNet = gross - fees - pf - premium;

        assertEq(_approval(id).fundedAmountGross, gross);
        assertEq(_approval(id).fundedAmountNet, expectedNet);
        assertEq(net, expectedNet);
        assertEq(asset.balanceOf(factorer) - before, expectedNet);
    }

    // payment 30 days after funding at small timestamp: exact pro-rated fees and kickback.
    function test_payment_earlyMidTenor_feesExact() public {
        _warpCheckpoint(1000);
        uint256 amount = 100_000e6;
        uint256 id = _createApproveFund(amount, 60, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        vm.warp(1000 + 30 days);
        FeeResults memory r = _computeFees(_ctx(a, 30 days, amount, a.initialPaidAmount));
        assertEq(r.interest, 821_370_000);
        assertEq(r.spread, 164_270_000);
        assertEq(r.admin, 41_060_000);
        assertEq(r.kickback, 21_026_710_000);

        uint256 adminEscrowBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);
        uint256 poolBefore = asset.balanceOf(address(pool));
        vm.expectEmit(true, true, false, true, address(module));
        emit IInvoiceFactoringModule.InvoicePaid(id, r.interest, r.spread, r.admin, a.fundedAmountNet, r.kickback, factorer);
        _payInFull(id);

        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE) - adminEscrowBefore, r.admin + r.spread);
        assertEq(pool.lastPrincipalReturned(), a.fundedAmountGross);
        assertEq(pool.lastRealizedInterest(), r.interest);
        assertEq(asset.balanceOf(address(pool)) - poolBefore, a.fundedAmountGross + r.interest);
        assertEq(module.kickbackBalance(factorer), r.kickback);
        assertEq(module.totalKickbacksOwed(), r.kickback);
        assertEq(pool.totalLossBooked(), 0);
    }

    // unfactor 30 days after funding at small timestamp: exact pro-rated fees and refund.
    function test_unfactor_earlyMidTenor_feesExact() public {
        _warpCheckpoint(1000);
        uint256 amount = 100_000e6;
        uint256 id = _createApproveFund(amount, 60, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        vm.warp(1000 + 30 days);
        FeeResults memory r = _computeFees(_ctx(a, 30 days, amount, a.initialPaidAmount));
        uint256 expectedOwed = a.fundedAmountNet + r.interest + r.spread + r.admin + _protocolFeeOf(id) + _premiumOf(id);
        uint256 adminEscrowBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);
        uint256 factorerBefore = asset.balanceOf(factorer);

        vm.prank(factorer);
        module.unfactorInvoice(id);

        assertEq(factorerBefore - asset.balanceOf(factorer), expectedOwed);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE) - adminEscrowBefore, r.admin + r.spread);
        assertEq(pool.lastPrincipalReturned(), a.fundedAmountGross);
        assertEq(pool.lastRealizedInterest(), r.interest);
        assertEq(pool.totalLossBooked(), 0);
    }

    // impair 30 days after funding at small timestamp: exact fees charged and principal loss.
    function test_impair_earlyMidTenor_feesExact() public {
        _warpCheckpoint(1000);
        uint256 amount = 100_000e6;
        uint256 id = _createApproveFund(amount, 60, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        vm.warp(1000 + 30 days);
        FeeResults memory r = _computeFees(_ctx(a, 30 days, amount, a.initialPaidAmount));
        uint256 withheld = a.fundedAmountGross - a.fundedAmountNet - _protocolFeeOf(id) - _premiumOf(id);
        uint256 purchase = amount * GROSS_GAIN_BPS / 10_000;
        uint256 credit = purchase + withheld;
        uint256 adminCharged = Math.min(r.admin, credit);
        uint256 feesCharged = adminCharged + Math.min(r.spread, credit - adminCharged);
        uint256 credited = credit - feesCharged;
        uint256 loss = a.fundedAmountGross > credited ? a.fundedAmountGross - credited : 0;
        assertEq(feesCharged, 205_330_000);
        assertEq(loss, 0);
        assertEq(r.interest, 821_370_000);
        assertEq(r.admin, 41_060_000);
        assertEq(r.spread, 164_270_000);

        uint256 adminEscrowBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.InvoiceImpaired(id, amount, purchase, feesCharged, loss);
        vm.prank(insurer);
        module.impairInvoice(id);

        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE) - adminEscrowBefore, feesCharged);
        (, uint256 purchasePrice, uint256 paidAtImpairment, uint256 principalLoss) = module.impairmentInfo(id);
        assertEq(purchasePrice, purchase);
        assertEq(paidAtImpairment, 0);
        assertEq(principalLoss, loss);
    }

    // impairment with a low payout gives a non-zero principal loss; partial pre-funding payment counts.
    function test_impair_principalLossAndPreFundingPayment() public {
        vm.prank(owner);
        module.setInsuranceParams(INSURANCE_FEE_BPS, 5_000, RECOVERY_RATIO_BPS);
        uint256 amount = 10_000e6;
        uint256 paidBefore = 2_000e6;
        uint256 id = _createInvoice(amount, 30);
        _approve(id, 8_000);
        vm.prank(debtor);
        provider.pay(id, paidBefore);
        _fund(id, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        assertEq(a.initialInvoiceValue, amount - paidBefore);
        assertEq(a.initialPaidAmount, paidBefore);

        uint256 gross = (amount - paidBefore) * 8_000 / 10_000;
        uint256 pf = Math.mulDiv(amount - paidBefore, uint256(PROTOCOL_FEE_APR_BPS) * 30 days, 10_000 * 365 days);
        uint256 premium = (amount - paidBefore) * INSURANCE_FEE_BPS / 10_000;
        uint256 feesFunding =
            Math.mulDiv(amount - paidBefore, _totalFeeRate(RATE_BPS, SPREAD_BPS, ADMIN_FEE_BPS, 30 days), 10_000_000);
        uint256 net = gross - feesFunding - pf - premium;
        uint256 withheld = gross - net - pf - premium;
        uint256 purchase = (amount - paidBefore) * 5_000 / 10_000;
        uint256 credited = purchase + withheld;
        uint256 expectedLoss = gross > credited ? gross - credited : 0;
        assertGt(expectedLoss, 0);

        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.InvoiceImpaired(id, amount - paidBefore, purchase, 0, expectedLoss);
        vm.prank(insurer);
        module.impairInvoice(id);

        (, uint256 p, uint256 paidAt, uint256 loss) = module.impairmentInfo(id);
        assertEq(p, purchase);
        assertEq(paidAt, paidBefore);
        assertEq(loss, expectedLoss);
    }

    // MIA-true seconds guards cannot underflow when previewed before funding time.
    function test_lensPreview_backwardTime_zeroFeesAndAmounts() public {
        uint256 amount = 10_000e6;
        uint256 id = _createApproveFund(amount, 30, 8_000);
        uint256 fundedAt = block.timestamp;
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        vm.warp(fundedAt - 1);

        uint256 pf = _protocolFeeOf(id);
        uint256 prem = _premiumOf(id);
        uint256 expectedOwed = a.fundedAmountNet + pf + prem;
        assertEq(lens.previewUnfactor(address(module), id), int256(expectedOwed), "no fees when time before funding");

        (uint256 outstanding, uint256 payout,,,,) = lens.previewImpair(address(module), id);
        assertEq(outstanding, amount);
        assertEq(payout, amount * GROSS_GAIN_BPS / 10_000);

        (uint256 kickback, uint256 interest, uint256 spread, uint256 admin) = lens.calculateKickbackAmount(address(module), id);
        uint256 available = amount - pf - prem;
        assertEq(kickback, available - a.fundedAmountNet, "no fees: the whole available minus net is kickback");
        assertEq(interest, 0);
        assertEq(spread, 0);
        assertEq(admin, 0);
    }

    // override below invoice value exercises the minimum fee, including all fee rates zero.
    function test_overrideLow_minimumFeeAndAllRatesZero() public {
        (InvoiceFactoringModule m, CreditMockUnderwriter u) = _newModuleWithMinRate(0);
        TestRateModel model = new TestRateModel(0);
        settings.setRateModel(address(model));
        uint256 amount = 10_000e6;
        uint256 overrideValue = 5_000e6;
        uint256 id = _createInvoice(amount, 60);
        u.approve(id, 8_000, 0, overrideValue);
        vm.prank(factorer);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = _params(id, 8_000, 0);
        address[] memory r = new address[](1);
        m.fundInvoices(p, r);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approvalOn(m, id);
        assertEq(a.feeParams.targetYieldBps, 0);
        assertEq(a.feeParams.spreadBps, 0);
        assertEq(a.feeParams.adminFeeBps, 0);
        assertEq(a.fundedAmountNet, 0, "minimum fee exceeds gross, net funded is zero");
        uint256 pf = Math.mulDiv(overrideValue, uint256(PROTOCOL_FEE_APR_BPS) * 60 days, 10_000 * 365 days);
        uint256 prem = overrideValue * INSURANCE_FEE_BPS / 10_000;
        assertEq(_protocolFeeOn(m, id), pf);
        assertEq(_premiumOn(m, id), prem);
        assertEq(m.withheldFees(), 4_000e6 - pf - prem);

        vm.warp(block.timestamp + 30 days);
        uint256 adminEscrowBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);
        vm.expectEmit(true, true, false, true, address(m));
        emit IInvoiceFactoringModule.InvoicePaid(id, 0, 5_000e6, 0, 0, 4_890e6, factorer);
        _payInFull(id);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE) - adminEscrowBefore, 5_000e6, "minimum fees go to admin fee role");
        assertEq(m.kickbackBalance(factorer), 4_890e6);
    }

    // override above invoice value: funding succeeds; payment has no fees and zero kickback.
    function test_overrideHigh_fundingAndPaymentBounds() public {
        uint256 amount = 10_000e6;
        uint256 overrideValue = 20_000e6;
        uint256 id = _createInvoice(amount, 60);
        underwriter.approve(id, 10_000, SPREAD_BPS, overrideValue);
        _fund(id, 10_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        uint256 gross = 20_000e6;
        uint256 pf = Math.mulDiv(overrideValue, uint256(PROTOCOL_FEE_APR_BPS) * 60 days, 10_000 * 365 days);
        uint256 prem = overrideValue * INSURANCE_FEE_BPS / 10_000;
        uint256 fees = Math.mulDiv(overrideValue, _totalFeeRate(RATE_BPS, SPREAD_BPS, ADMIN_FEE_BPS, 60 days), 10_000_000);
        uint256 net = gross - fees - pf - prem;
        assertEq(a.fundedAmountGross, gross);
        assertEq(a.fundedAmountNet, net);

        vm.warp(block.timestamp + 30 days);
        uint256 adminEscrowBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);
        vm.expectEmit(true, true, false, true, address(module));
        emit IInvoiceFactoringModule.InvoicePaid(id, 0, 0, 0, net, 0, factorer);
        _payInFull(id);
        uint256 reconcileAvailable = amount + (gross - net - pf - prem);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), adminEscrowBefore);
        assertEq(module.kickbackBalance(factorer), 0);
        assertEq(pool.lastPrincipalReturned(), reconcileAvailable, "principal capped at gross funded");
        assertEq(pool.lastRealizedInterest(), 0);
        assertEq(pool.totalLossBooked(), gross - reconcileAvailable);
    }

    // payment when invoice was partially paid before funding (available uses paid minus initial paid).
    function test_payment_preFundingPartialPayment_availableExact() public {
        uint256 amount = 10_000e6;
        uint256 paidBefore = 2_000e6;
        uint256 id = _createInvoice(amount, 30);
        _approve(id, 8_000);
        vm.prank(debtor);
        provider.pay(id, paidBefore);
        _fund(id, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        assertEq(a.initialInvoiceValue, amount - paidBefore);
        assertEq(a.initialPaidAmount, paidBefore);
        vm.warp(block.timestamp + 15 days);
        FeeResults memory r = _computeFees(_ctx(a, 15 days, amount, paidBefore));
        uint256 withheld = a.fundedAmountGross - a.fundedAmountNet - _protocolFeeOf(id) - _premiumOf(id);
        uint256 reconcileAvailable = amount - paidBefore + withheld;
        uint256 paidOut = r.spread + r.admin + r.kickback;
        uint256 forPool = reconcileAvailable - paidOut;
        uint256 expectedRealizedInterest = forPool > a.fundedAmountGross ? forPool - a.fundedAmountGross : 0;
        uint256 adminEscrowBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);
        vm.expectEmit(true, true, false, true, address(module));
        emit IInvoiceFactoringModule.InvoicePaid(id, r.interest, r.spread, r.admin, a.fundedAmountNet, r.kickback, factorer);
        _payInFull(id);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE) - adminEscrowBefore, r.admin + r.spread);
        assertEq(pool.lastPrincipalReturned(), a.fundedAmountGross);
        assertEq(pool.lastRealizedInterest(), expectedRealizedInterest);
        assertEq(module.kickbackBalance(factorer), r.kickback);
    }

    // unfactor of an invoice partially paid before funding subtracts initial paid once.
    function test_unfactor_preFundingPartialPayment_amountExact() public {
        uint256 amount = 10_000e6;
        uint256 paidBefore = 2_000e6;
        uint256 id = _createInvoice(amount, 30);
        _approve(id, 8_000);
        vm.prank(debtor);
        provider.pay(id, paidBefore);
        _fund(id, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        assertEq(a.initialInvoiceValue, amount - paidBefore);
        assertEq(a.initialPaidAmount, paidBefore);
        uint256 gross = (amount - paidBefore) * 8_000 / 10_000;
        uint256 pf = Math.mulDiv(amount - paidBefore, uint256(PROTOCOL_FEE_APR_BPS) * 30 days, 10_000 * 365 days);
        uint256 premium = (amount - paidBefore) * INSURANCE_FEE_BPS / 10_000;
        uint256 feesFunding =
            Math.mulDiv(amount - paidBefore, _totalFeeRate(RATE_BPS, SPREAD_BPS, ADMIN_FEE_BPS, 30 days), 10_000_000);
        uint256 net = gross - feesFunding - pf - premium;
        uint256 expectedOwed = net + pf + premium; // no time elapsed: zero interest/spread/admin, no payment since funding
        uint256 factorerBefore = asset.balanceOf(factorer);
        vm.prank(factorer);
        module.unfactorInvoice(id);
        assertEq(factorerBefore - asset.balanceOf(factorer), expectedOwed);
    }

    // protocol fee is annual rate over tenor, and the rate model receives that tenor.
    function test_protocolFeeAndRateModelTenor_exact() public {
        _warpCheckpoint(1000);
        uint256 amount = 10_000e6;
        uint256 gross = amount * 8_000 / 10_000;
        TestRateModel model = new TestRateModel(1_000);
        model.setRateFor(gross, 60 days, 2_000);
        settings.setRateModel(address(model));
        uint256 id = _createInvoice(amount, 60);
        _approve(id, 8_000);
        vm.expectCall(
            address(model),
            abi.encodeCall(IRateModel.getBorrowRateBps, (address(pool), gross, 60 days))
        );
        _fund(id, 8_000);
        assertEq(_approval(id).feeParams.targetYieldBps, 2_000, "rate model receives the tenor and its rate is used");
        uint256 expectedPf = Math.mulDiv(amount, uint256(PROTOCOL_FEE_APR_BPS) * 60 days, 10_000 * 365 days);
        assertEq(_protocolFeeOf(id), expectedPf);
        assertEq(expectedPf, 120e6);
    }

    // a past-due invoice still quotes the rate model with tenor 0 before target fees revert.
    function test_fundingPastDue_callsRateModelWithZeroTenor() public {
        uint256 amount = 10_000e6;
        uint256 gross = amount * 8_000 / 10_000;
        uint256 id = provider.createInvoice(factorer, debtor, address(asset), amount, block.timestamp - 1, GRACE);
        _approve(id, 8_000);
        vm.expectCall(address(rateModel), abi.encodeCall(IRateModel.getBorrowRateBps, (address(pool), gross, 0)));
        vm.expectRevert();
        _fund(id, 8_000);
    }

    // unreconciledBalance is zero when the module balance is below withheld fees + kickbacks owed.
    function test_unreconciledBalance_balanceBelowHeld_returnsZero() public {
        _createApproveFund(10_000e6, 30, 8_000);
        uint256 held = module.withheldFees() + module.totalKickbacksOwed();
        assertGt(held, 0);
        uint256 balance = asset.balanceOf(address(module));
        vm.prank(address(module));
        asset.transfer(stranger, balance - 1);
        assertEq(asset.balanceOf(address(module)), 1);
        assertEq(module.unreconciledBalance(), 0);
    }
}
