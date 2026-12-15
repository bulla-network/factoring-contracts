// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {CreditModuleBase} from "./CreditModuleBase.sol";

/// @notice unfactorInvoice, impairInvoice and the recovery order.
contract TestCreditUnfactorImpair is CreditModuleBase {
    // ---- unfactoring ----

    function test_unfactor_byCreditor_paysThePool() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        vm.warp(block.timestamp + 10 days);
        int256 owed = lens.previewUnfactor(address(module), id);
        assertGt(owed, 0);
        uint256 before = asset.balanceOf(factorer);
        uint256 adminBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);

        vm.prank(factorer);
        module.unfactorInvoice(id);

        assertEq(before - asset.balanceOf(factorer), uint256(owed));
        assertEq(provider.ownerOf(id), factorer);
        assertEq(uint8(module.invoiceStatus(id)), uint8(IInvoiceFactoringModule.InvoiceStatus.UNFACTORED));
        assertEq(pool.lastDrawnClosed(), a.fundedAmountGross);
        assertEq(pool.lastPrincipalReturned(), a.fundedAmountGross);
        assertGt(pool.lastRealizedInterest(), 0);
        assertGt(escrow.poolRoleBalance(Payees.ADMIN_FEE), adminBefore);
        assertEq(module.originalCreditors(id), address(0));
        _assertBooks();
    }

    function test_unfactor_byCreditor_refundIsTransferred() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        vm.prank(debtor);
        provider.pay(id, 9_000e6);
        vm.warp(block.timestamp + 5 days);
        int256 owed = lens.previewUnfactor(address(module), id);
        assertLt(owed, 0);
        uint256 before = asset.balanceOf(factorer);
        vm.prank(factorer);
        module.unfactorInvoice(id);
        assertEq(asset.balanceOf(factorer) - before, uint256(-owed));
        assertEq(module.kickbackBalance(factorer), 0);
        assertEq(pool.totalLossBooked(), 0);
        _assertBooks();
    }

    function test_unfactor_byOwnerOfCanceledInvoice_refundIsBooked() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        vm.prank(debtor);
        provider.pay(id, 9_000e6);
        provider.setCanceled(id);
        vm.warp(block.timestamp + 5 days);
        int256 owed = lens.previewUnfactor(address(module), id);
        assertLt(owed, 0);
        uint256 creditorBefore = asset.balanceOf(factorer);

        vm.expectEmit(true, true, false, true, address(module));
        emit IInvoiceFactoringModule.KickbackBooked(id, factorer, uint256(-owed));
        vm.prank(owner);
        module.unfactorInvoice(id);

        assertEq(asset.balanceOf(factorer), creditorBefore, "nothing sent to a third party in the owner's call");
        assertEq(module.kickbackBalance(factorer), uint256(-owed));
        assertEq(provider.ownerOf(id), owner);
        _assertBooks();
    }

    function test_unfactor_byOwner_pastImpairmentDate() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        vm.prank(owner);
        module.unfactorInvoice(id);
        assertEq(uint8(module.invoiceStatus(id)), uint8(IInvoiceFactoringModule.InvoiceStatus.UNFACTORED));
        _assertBooks();
    }

    function test_unfactor_reverts() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        vm.prank(owner);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceNotImpaired.selector);
        module.unfactorInvoice(id);
        vm.prank(stranger);
        vm.expectRevert(IInvoiceFactoringModule.CallerNotOriginalCreditor.selector);
        module.unfactorInvoice(id);
        _payInFull(id);
        vm.prank(factorer);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceAlreadyPaid.selector);
        module.unfactorInvoice(id);
    }

    // ---- impairment by the insurer ----

    function test_impair_pullsPayoutBooksLossChargesFees() public {
        uint256 amount = 10_000e6;
        uint256 id = _createApproveFund(amount, 30, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        vm.prank(debtor);
        provider.pay(id, 1_000e6);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        (uint256 outstanding, uint256 payout, uint256 adminOwed, uint256 outOfPocket,, uint256 spreadOwed) =
            lens.previewImpair(address(module), id);
        assertEq(outstanding, amount - 1_000e6);
        assertEq(payout, Math.mulDiv(outstanding, GROSS_GAIN_BPS, 10_000));
        assertEq(outOfPocket, payout, "the whole payout comes from the insurer's wallet");
        uint256 insurerBefore = asset.balanceOf(insurer);
        uint256 adminBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);
        uint256 withheld = module.withheldFees();

        vm.prank(insurer);
        module.impairInvoice(id);

        assertEq(insurerBefore - asset.balanceOf(insurer), payout);
        assertEq(uint8(module.invoiceStatus(id)), uint8(IInvoiceFactoringModule.InvoiceStatus.IMPAIRED));
        (,,,,,,, bool claimImpaired,,,) = provider.claims(id);
        assertTrue(claimImpaired, "the claim is marked impaired through the adapter's impair target");
        uint256 fees = adminOwed + spreadOwed; // covered: payout is large
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE) - adminBefore, fees);
        uint256 credited = payout + withheld - fees + 1_000e6;
        uint256 loss = a.fundedAmountGross > credited ? a.fundedAmountGross - credited : 0;
        assertEq(pool.lastDrawnClosed(), a.fundedAmountGross);
        assertEq(pool.totalLossBooked(), loss, "INV-15");
        assertEq(module.adminFeeShortfall(id), 0);
        (, uint256 purchasePrice, uint256 paidAtImpairment, uint256 principalLoss) = module.impairmentInfo(id);
        assertEq(purchasePrice, payout);
        assertEq(paidAtImpairment, 1_000e6);
        assertEq(principalLoss, loss);
        assertEq(module.impairedInvoices(0), id);
        _assertBooks();
    }

    function test_impair_reverts() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        vm.prank(stranger);
        vm.expectRevert(IInvoiceFactoringModule.CallerNotInsurer.selector);
        module.impairInvoice(id);

        vm.prank(insurer);
        module.impairInvoice(id);
        vm.prank(insurer);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceAlreadyImpaired.selector);
        module.impairInvoice(id);

        uint256 other = _createApproveFund(10_000e6, 30, 8_000);
        _payInFull(other);
        vm.prank(insurer);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceNotActive.selector);
        module.impairInvoice(other);
    }

    function test_impair_noInsurer_cannotSucceed() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        settings.setInsurer(address(0));
        vm.prank(insurer);
        vm.expectRevert(IInvoiceFactoringModule.CallerNotInsurer.selector);
        module.impairInvoice(id);
        vm.prank(address(0));
        vm.expectRevert(IInvoiceFactoringModule.CallerNotInsurer.selector);
        module.impairInvoice(id);
    }

    function test_impairedThenPaid_recoveryOrder() public {
        uint256 amount = 10_000e6;
        uint256 id = _createApproveFund(amount, 30, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        vm.prank(insurer);
        module.impairInvoice(id);
        (, uint256 purchasePrice,,) = module.impairmentInfo(id);
        uint256 insurerBefore = escrow.poolRoleBalance(Payees.INSURER);

        _payInFull(id); // recovery of the whole amount

        uint256 excess = amount - purchasePrice;
        uint256 investor = Math.mulDiv(excess, RECOVERY_RATIO_BPS, 10_000);
        assertEq(escrow.poolRoleBalance(Payees.INSURER) - insurerBefore, amount - investor);
        assertEq(pool.totalRecovered(), investor, "investors' share paid into recoverLoss");
        assertEq(module.recoveryApplied(id), amount);
        assertEq(uint8(module.invoiceStatus(id)), uint8(IInvoiceFactoringModule.InvoiceStatus.PAID));
        (bool isImpaired,,,) = module.impairmentInfo(id);
        assertFalse(isImpaired);
        _assertBooks();
    }

    function test_impair_adminFeeShortfall_recordedAndPaidFromRecovery() public {
        vm.startPrank(owner);
        module.setAdminFeeBps(5_000);
        module.setInsuranceParams(INSURANCE_FEE_BPS, 1, RECOVERY_RATIO_BPS);
        vm.stopPrank();
        uint256 amount = 10_000e6;
        uint256 id = _createApproveFund(amount, 30, 5_000);
        vm.warp(block.timestamp + 400 days);
        (, uint256 payout, uint256 adminOwed,,,) = lens.previewImpair(address(module), id);
        uint256 credit = payout + module.withheldFees();
        assertGt(adminOwed, credit, "set-up: the admin fee is not covered");

        vm.prank(insurer);
        module.impairInvoice(id);
        uint256 shortfall = adminOwed - credit;
        assertEq(module.adminFeeShortfall(id), shortfall, "INV-21");
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), credit, "admin fee charged first, no spread left");

        uint256 adminBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);
        uint256 insurerBefore = escrow.poolRoleBalance(Payees.INSURER);
        _payInFull(id);
        // (1) purchase price to the insurer, (2) the shortfall to the admin fee, (3) the rest split.
        uint256 excess = amount - payout - shortfall;
        uint256 investor = Math.mulDiv(excess, RECOVERY_RATIO_BPS, 10_000);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE) - adminBefore, shortfall);
        assertEq(module.adminFeeShortfall(id), 0);
        assertEq(escrow.poolRoleBalance(Payees.INSURER) - insurerBefore, payout + excess - investor);
        assertEq(pool.totalRecovered(), investor);
        _assertBooks();
    }

    function test_setInsuranceParams_zeroGainOnlyWithoutInsurer() public {
        vm.prank(owner);
        vm.expectRevert(IInvoiceFactoringModule.ImpairmentGrossGainBpsMustBePositive.selector);
        module.setInsuranceParams(0, 0, 0);
        settings.setInsurer(address(0));
        vm.prank(owner);
        module.setInsuranceParams(0, 0, 0);
        assertEq(module.impairmentGrossGainBps(), 0);
    }
}
