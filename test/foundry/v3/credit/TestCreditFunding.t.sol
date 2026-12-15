// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IRateModel} from "contracts/interfaces/IRateModel.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {CreditModuleBase} from "./CreditModuleBase.sol";
import {CreditMockUnderwriter} from "./mocks/CreditMocks.sol";

/// @notice fundInvoices: the underwriter call, the rate, the fees at funding, the draw and the payouts.
contract TestCreditFunding is CreditModuleBase {
    function test_fundSingle_drawsGrossPaysNetCreditsFeesToEscrow() public {
        uint256 amount = 100_000e6;
        uint256 id = _createInvoice(amount, 30);
        _approve(id, 8_000);
        uint256 factorerBefore = asset.balanceOf(factorer);

        uint256 net = _fund(id, 8_000);

        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        uint256 gross = amount * 8_000 / 10_000;
        uint256 pf = Math.mulDiv(amount, uint256(PROTOCOL_FEE_APR_BPS) * 30 days, 10_000 * 365 days);
        uint256 ip = amount * INSURANCE_FEE_BPS / 10_000;
        assertEq(a.fundedAmountGross, gross);
        assertEq(a.fundedAmountNet, net);
        assertEq(_protocolFeeOf(id), pf);
        assertEq(_premiumOf(id), ip);
        assertEq(pf, amount * 60 / 10_000, "730 bps a year over 30 days is 60 bps flat");

        assertEq(pool.drawCalls(), 1);
        assertEq(pool.lastDrawPrincipal(), gross, "INV-13: one draw of the batch's fundedAmountGross");
        assertEq(pool.lastDrawMaturity(), a.invoiceDueDate);
        assertEq(asset.balanceOf(factorer) - factorerBefore, net);
        assertEq(escrow.poolRoleBalance(Payees.PROTOCOL_FEE), pf, "protocol fee credited at funding");
        assertEq(escrow.poolRoleBalance(Payees.INSURER), ip, "premium credited at funding");
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), 0);
        assertEq(module.withheldFees(), gross - net - pf - ip);
        assertGt(module.withheldFees(), 0);

        assertEq(uint8(module.invoiceStatus(id)), uint8(IInvoiceFactoringModule.InvoiceStatus.ACTIVE));
        assertEq(provider.ownerOf(id), address(module));
        assertEq(module.originalCreditors(id), factorer);
        assertEq(module.getActiveInvoicesCount(), 1);
        assertEq(a.validUntil, block.timestamp, "validUntil is the funding time");
        assertEq(a.fundedTimestamp, block.timestamp);
        assertEq(a.feeParams.upfrontBps, 8_000);
        assertEq(a.feeParams.targetYieldBps, RATE_BPS);
        assertEq(a.feeParams.spreadBps, SPREAD_BPS);
        assertEq(a.feeParams.adminFeeBps, ADMIN_FEE_BPS);
        assertEq(a.feeParams.impairmentGrossGainBps, GROSS_GAIN_BPS);
        assertEq(a.feeParams.recoveryProfitRatioBps, RECOVERY_RATIO_BPS);
        assertEq(a.receiverAddress, factorer);
        _assertBooks();
    }

    function test_fundSingle_callsUnderwriterOnceWithTheAdapterInvoice() public {
        uint256 id = _createInvoice(50_000e6, 45);
        _approve(id, 9_000);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = _params(id, 7_000, 0);
        p[0].underwriterData = hex"c0ffee";
        address[] memory r = new address[](1);
        r[0] = receiver;
        vm.prank(factorer);
        module.fundInvoices(p, r);

        assertEq(underwriter.underwriteCalls(), 1);
        IUnderwriterModule.Request memory req = underwriter.lastRequest();
        assertEq(req.invoiceId, id);
        assertEq(req.factorer, factorer);
        assertEq(req.receiver, receiver);
        assertEq(req.factorerUpfrontBps, 7_000);
        assertEq(req.invoice.principalAmount, 50_000e6);
        assertEq(req.invoice.creditor, factorer);
        assertEq(req.invoice.principalToken, address(asset));
        assertEq(underwriter.lastData(), hex"c0ffee");
        assertFalse(underwriter.approved(id), "the stored approval was used up");
        assertEq(_approval(id).feeParams.upfrontBps, 7_000);
    }

    function test_fundSingle_emitsInvoiceUnderwrittenThenInvoiceFunded() public {
        uint256 amount = 10_000e6;
        uint256 id = _createInvoice(amount, 30);
        _approve(id, 8_000);
        vm.expectEmit(true, true, false, true, address(module));
        emit IInvoiceFactoringModule.InvoiceUnderwritten(id, address(underwriter), RATE_BPS, SPREAD_BPS, 8_000, amount);
        _fund(id, 8_000);
    }

    function test_rateIsTheModelQuoteForTheGrossAndTenor() public {
        uint256 amount = 10_000e6;
        uint256 id = _createInvoice(amount, 30);
        _approve(id, 8_000);
        vm.expectCall(
            address(rateModel),
            abi.encodeCall(IRateModel.getBorrowRateBps, (address(pool), amount * 8_000 / 10_000, 30 days))
        );
        _fund(id, 8_000);
    }

    function test_rateIsClampedToRateBounds() public {
        (uint16 minRate, uint16 maxRate) = module.rateBounds();
        assertEq(minRate, MIN_RATE_BPS);
        assertEq(maxRate, MAX_RATE_BPS);

        rateModel.setRateBps(1);
        uint256 low = _createApproveFund(10_000e6, 30, 8_000);
        assertEq(_approval(low).feeParams.targetYieldBps, MIN_RATE_BPS);

        rateModel.setRateBps(9_999);
        uint256 high = _createApproveFund(10_000e6, 30, 8_000);
        assertEq(_approval(high).feeParams.targetYieldBps, MAX_RATE_BPS);

        // A later change of model changes no invoice already funded (INV-24).
        rateModel.setRateBps(500);
        assertEq(_approval(high).feeParams.targetYieldBps, MAX_RATE_BPS);
    }

    function test_initialInvoiceValueOverride() public {
        uint256 id = _createInvoice(10_000e6, 30);
        underwriter.approve(id, 8_000, SPREAD_BPS, 5_000e6);
        _fund(id, 8_000);
        assertEq(_approval(id).initialInvoiceValue, 5_000e6);
        assertEq(_approval(id).fundedAmountGross, 4_000e6);
    }

    function test_fundBatch_oneDrawPaysEachReceiverOnce() public {
        uint256 a = _createInvoice(10_000e6, 30);
        uint256 b = _createInvoice(20_000e6, 60);
        uint256 c = _createInvoice(30_000e6, 90);
        _approve(a, 8_000);
        _approve(b, 8_000);
        _approve(c, 8_000);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](3);
        p[0] = _params(a, 8_000, 0);
        p[1] = _params(b, 7_000, 1);
        p[2] = _params(c, 6_000, 0);
        address[] memory r = new address[](2);
        r[1] = receiver;
        uint256 factorerBefore = asset.balanceOf(factorer);

        vm.prank(factorer);
        uint256[] memory nets = module.fundInvoices(p, r);

        uint256 gross = _approval(a).fundedAmountGross + _approval(b).fundedAmountGross + _approval(c).fundedAmountGross;
        assertEq(pool.drawCalls(), 1);
        assertEq(pool.lastDrawPrincipal(), gross);
        assertEq(pool.lastDrawMaturity(), _approval(c).invoiceDueDate, "expected maturity is the latest due date");
        assertEq(asset.balanceOf(factorer) - factorerBefore, nets[0] + nets[2]);
        assertEq(asset.balanceOf(receiver), nets[1]);
        assertEq(_approval(b).receiverAddress, receiver);
        assertEq(escrow.creditCalls(), 1, "one credit call for the batch");
        assertEq(
            escrow.poolRoleBalance(Payees.PROTOCOL_FEE),
            _protocolFeeOf(a) + _protocolFeeOf(b) + _protocolFeeOf(c)
        );
        assertEq(module.getActiveInvoicesCount(), 3);
        _assertBooks();
    }

    function test_noInsurer_noPremium() public {
        settings.setInsurer(address(0));
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        assertEq(_premiumOf(id), 0, "INV-16: no premium without an insurer");
        assertEq(escrow.poolRoleBalance(Payees.INSURER), 0);
        _assertBooks();
    }

    function test_protocolFee_cappedAndZeroPastDue() public {
        registry.setProtocolFeeAprBps(5_000);
        uint256 capped = _createApproveFund(10_000e6, 365, 8_000);
        assertEq(_protocolFeeOf(capped), 10_000e6 * 1_000 / 10_000, "capped at 10% a year");
        assertEq(_approval(capped).feeParams.protocolFeeBps, 1_000);

        registry.setProtocolFeeAprBps(730);
        // Due now: no time to the due date, no protocol fee. (An invoice already past due cannot be
        // funded: the carried FeeCalculations.calculateTargetFees underflows on it, as in V2.2.)
        uint256 id = provider.createInvoice(factorer, debtor, address(asset), 10_000e6, block.timestamp, GRACE);
        _approve(id, 8_000);
        _fund(id, 8_000);
        assertEq(_protocolFeeOf(id), 0, "no protocol fee when the due date is not after the funding");

        uint256 late = provider.createInvoice(factorer, debtor, address(asset), 10_000e6, block.timestamp - 1, GRACE);
        _approve(late, 8_000);
        vm.expectRevert();
        _fund(late, 8_000);
    }

    // ---- reverts ----

    function test_revert_underwriterRefuses() public {
        uint256 id = _createInvoice(10_000e6, 30);
        vm.expectRevert(abi.encodeWithSelector(CreditMockUnderwriter.NotApproved.selector, id));
        _fund(id, 8_000);
    }

    function test_revert_factorerUpfrontAboveTerms() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        _fund(id, 8_001);
    }

    function test_revert_zeroFactorerUpfront() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        _fund(id, 0);
    }

    function test_revert_termsOutOfRange() public {
        uint256 id = _createInvoice(10_000e6, 30);
        underwriter.approve(id, 0, SPREAD_BPS, 0);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        _fund(id, 1);
        underwriter.approve(id, 10_001, SPREAD_BPS, 0);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        _fund(id, 1);
    }

    function test_revert_alreadyFunded() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        _approve(id, 8_000);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceAlreadyFunded.selector);
        _fund(id, 8_000);
    }

    function test_revert_canceled() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        provider.setCanceled(id);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceCanceled.selector);
        _fund(id, 8_000);
    }

    function test_revert_paid() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        _payInFull(id);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceAlreadyPaid.selector);
        _fund(id, 8_000);
    }

    function test_revert_tokenMismatch() public {
        uint256 id = provider.createInvoice(factorer, debtor, makeAddr("otherToken"), 10_000e6, block.timestamp + 30 days, GRACE);
        _approve(id, 8_000);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceTokenMismatch.selector);
        _fund(id, 8_000);
    }

    function test_revert_invalidReceiverIndex() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = _params(id, 8_000, 1);
        address[] memory r = new address[](1);
        vm.prank(factorer);
        vm.expectRevert(IInvoiceFactoringModule.InvalidReceiverAddressIndex.selector);
        module.fundInvoices(p, r);
    }

    function test_revert_feesExceedFundedAmount() public {
        vm.prank(owner);
        module.setInsuranceParams(10_000, GROSS_GAIN_BPS, RECOVERY_RATIO_BPS);
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        vm.expectRevert(IInvoiceFactoringModule.FeesExceedFundedAmount.selector);
        _fund(id, 8_000);
    }

    function test_revert_callerNotCreditor() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = _params(id, 8_000, 0);
        address[] memory r = new address[](1);
        vm.prank(stranger);
        vm.expectRevert();
        module.fundInvoices(p, r);
    }

    function test_revert_reentryFromUnderwriter() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        underwriter.setReenterWith(abi.encodeCall(IInvoiceFactoringModule.reconcileSingleInvoice, (id)));
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        _fund(id, 8_000);
    }

    function test_revert_poolRefusesDraw_nothingFunded() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        vm.mockCallRevert(address(pool), abi.encodeWithSelector(pool.drawCapital.selector), "NO_LIQUIDITY");
        vm.expectRevert(bytes("NO_LIQUIDITY"));
        _fund(id, 8_000);
        assertEq(uint8(module.invoiceStatus(id)), 0);
        assertTrue(underwriter.approved(id), "the underwriter's effects revert with the funding");
    }
}
