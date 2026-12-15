// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {FeeCalculations} from "contracts/libraries/FeeCalculations.sol";
import {CreditModuleBase} from "./CreditModuleBase.sol";

/// @notice The paid callback (reconcileSingleInvoice), kickback balances and the accrual checkpoint.
contract TestCreditPayment is CreditModuleBase {
    function test_paidCallback_closesInvoiceCreditsFeesBooksKickback() public {
        uint256 id = _createApproveFund(100_000e6, 60, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        uint256 escrowAdminBefore = escrow.poolRoleBalance(Payees.ADMIN_FEE);
        vm.warp(block.timestamp + 30 days);
        (uint256 kickback, uint256 interest, uint256 spread, uint256 adminFee) = lens.calculateKickbackAmount(address(module), id);
        assertGt(kickback, 0, "paid early: a kickback is owed");
        uint256 poolBefore = asset.balanceOf(address(pool));

        vm.expectEmit(true, true, false, true, address(module));
        emit IInvoiceFactoringModule.KickbackBooked(id, factorer, kickback);
        _payInFull(id); // the provider calls reconcileSingleInvoice

        assertEq(uint8(module.invoiceStatus(id)), uint8(IInvoiceFactoringModule.InvoiceStatus.PAID));
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE) - escrowAdminBefore, adminFee + spread);
        assertEq(module.kickbackBalance(factorer), kickback);
        assertEq(module.totalKickbacksOwed(), kickback);
        assertEq(pool.lastDrawnClosed(), a.fundedAmountGross, "INV-5: the closing call closes fundedAmountGross");
        assertEq(pool.lastPrincipalReturned(), a.fundedAmountGross);
        assertEq(pool.lastRealizedInterest(), interest);
        assertEq(pool.totalLossBooked(), 0);
        assertEq(asset.balanceOf(address(pool)) - poolBefore, a.fundedAmountGross + interest);
        assertEq(module.getActiveInvoicesCount(), 0);
        assertEq(module.accruedProfits(), 0);
        _assertBooks();
    }

    function test_paidCallback_late_feesCappedNoLoss() public {
        uint256 id = _createApproveFund(100_000e6, 30, 8_000);
        vm.warp(block.timestamp + 2_000 days);
        (uint256 kickback, uint256 interest, uint256 spread, uint256 adminFee) = lens.calculateKickbackAmount(address(module), id);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        // V2.2 caps: fees plus kickback use up exactly the payment less the fees taken at funding.
        assertEq(
            kickback + interest + spread + adminFee + a.fundedAmountNet + _protocolFeeOf(id) + _premiumOf(id),
            100_000e6
        );
        _payInFull(id);
        assertEq(module.totalKickbacksOwed(), kickback);
        assertEq(pool.lastRealizedInterest(), interest);
        assertEq(pool.totalLossBooked(), 0);
        _assertBooks();
    }

    function test_reconcile_noEffectWhenNothingToApply() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        _payInFull(id);
        uint256 returns_ = pool.returnCalls();
        module.reconcileSingleInvoice(id); // PAID: nothing to apply
        module.reconcileSingleInvoice(424242); // never funded
        assertEq(pool.returnCalls(), returns_);
    }

    function test_reconcile_unpaidReverts() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        vm.prank(debtor);
        provider.pay(id, 1_000e6);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceNotPaid.selector);
        module.reconcileSingleInvoice(id);
    }

    function test_partialPaymentThenFullPayment_appliedAtClose() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        uint256 gross = _approval(id).fundedAmountGross;
        vm.prank(debtor);
        provider.pay(id, 4_000e6);
        assertEq(module.unreconciledBalance(), 4_000e6, "a payment waits on the module");
        vm.warp(block.timestamp + 10 days);
        _payInFull(id);
        assertEq(pool.lastPrincipalReturned(), gross);
        assertEq(module.returnedPrincipal(id), 0);
        _assertBooks();
    }

    function test_kickback_paidWithNextFundingToSameReceiver() public {
        uint256 id = _createApproveFund(100_000e6, 60, 8_000);
        vm.warp(block.timestamp + 10 days);
        _payInFull(id);
        uint256 kickback = module.kickbackBalance(factorer);
        assertGt(kickback, 0);

        uint256 next = _createInvoice(10_000e6, 30);
        _approve(next, 8_000);
        uint256 before = asset.balanceOf(factorer);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.KickbacksPaid(factorer, kickback, true);
        uint256 net = _fund(next, 8_000);
        assertEq(asset.balanceOf(factorer) - before, net + kickback, "INV-22: one transfer of net plus kickbacks");
        assertEq(module.kickbackBalance(factorer), 0);
        assertEq(module.totalKickbacksOwed(), 0);
        _assertBooks();
    }

    function test_withdrawKickbacks_anyonePaysTheAccount() public {
        uint256 id = _createApproveFund(100_000e6, 60, 8_000);
        vm.warp(block.timestamp + 10 days);
        _payInFull(id);
        uint256 kickback = module.kickbackBalance(factorer);
        uint256 before = asset.balanceOf(factorer);

        vm.prank(stranger);
        assertEq(module.withdrawKickbacks(factorer), kickback);
        assertEq(asset.balanceOf(factorer) - before, kickback);
        assertEq(asset.balanceOf(stranger), 0);
        assertEq(module.kickbackBalance(factorer), 0);
        assertEq(module.withdrawKickbacks(factorer), 0, "zero balance: returns 0");
        _assertBooks();
    }

    function test_kickbackBookedForTheReceiver() public {
        uint256 id = _createInvoice(100_000e6, 60);
        _approve(id, 8_000);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = _params(id, 8_000, 0);
        address[] memory r = new address[](1);
        r[0] = receiver;
        vm.prank(factorer);
        module.fundInvoices(p, r);
        vm.warp(block.timestamp + 10 days);
        _payInFull(id);
        assertGt(module.kickbackBalance(receiver), 0);
        assertEq(module.kickbackBalance(factorer), 0);
    }

    function test_paidCallback_receiverThatCannotTakeTheToken_doesNotBlockPayment() public {
        uint256 id = _createInvoice(100_000e6, 60);
        _approve(id, 8_000);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = _params(id, 8_000, 0);
        address[] memory r = new address[](1);
        r[0] = receiver;
        vm.prank(factorer);
        module.fundInvoices(p, r);
        // From now on any transfer to the receiver fails: the payment must still go through.
        vm.mockCallRevert(address(asset), abi.encodeWithSelector(asset.transfer.selector, receiver), "BLOCKED");
        vm.warp(block.timestamp + 10 days);
        _payInFull(id);
        assertEq(uint8(module.invoiceStatus(id)), uint8(IInvoiceFactoringModule.InvoiceStatus.PAID));
    }

    // ---- accrual checkpoint (INV-3) ----

    function test_accruedProfits_sumOfActiveInvoices_andRemovalDoesNotUnderflow() public {
        uint256 a = _createApproveFund(100_000e6, 90, 8_000);
        vm.warp(block.timestamp + 7 days);
        uint256 b = _createApproveFund(50_000e6, 90, 8_000);
        vm.warp(block.timestamp + 13 days);

        uint256 ra = _approval(a).perSecondInterestRateRay;
        uint256 rb = _approval(b).perSecondInterestRateRay;
        uint256 expected = (ra * 20 days + rb * 13 days) / FeeCalculations.RAY;
        assertApproxEqAbs(module.accruedProfits(), expected, 1);

        _payInFull(a);
        assertApproxEqAbs(module.accruedProfits(), (rb * 13 days) / FeeCalculations.RAY, 1);
        vm.warp(block.timestamp + 5 days);
        assertApproxEqAbs(module.accruedProfits(), (rb * 18 days) / FeeCalculations.RAY, 1);
        _payInFull(b);
        assertEq(module.accruedProfits(), 0);
    }

    function test_activeInvoiceSet_versionBumps() public {
        uint256 v0 = module.activeInvoicesVersion();
        uint256 a = _createApproveFund(10_000e6, 30, 8_000);
        uint256 b = _createApproveFund(10_000e6, 30, 8_000);
        assertEq(module.activeInvoicesVersion(), v0 + 2);
        assertEq(module.getActiveInvoiceAt(0), a);
        assertEq(module.getActiveInvoiceAt(1), b);
        _payInFull(a);
        assertEq(module.activeInvoicesVersion(), v0 + 3);
        uint256[] memory active = module.getActiveInvoices();
        assertEq(active.length, 1);
        assertEq(active[0], b);
    }

    function test_viewPoolStatus_listsInvoicesPastImpairmentDate() public {
        uint256 a = _createApproveFund(10_000e6, 30, 8_000);
        _createApproveFund(10_000e6, 90, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        (uint256[] memory impaired, bool hasMore) = lens.viewPoolStatus(address(module), 0, 10);
        assertEq(impaired.length, 1);
        assertEq(impaired[0], a);
        assertFalse(hasMore);
    }

    function test_unreconciledBalance_directTransferIsNotApplied() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        asset.mint(address(module), 777);
        assertEq(module.unreconciledBalance(), 777);
        uint256 gross = _approval(id).fundedAmountGross;
        _payInFull(id);
        assertEq(pool.lastPrincipalReturned(), gross, "INV-27: a direct transfer is not returned as principal");
        assertEq(module.unreconciledBalance(), 777);
    }
}
