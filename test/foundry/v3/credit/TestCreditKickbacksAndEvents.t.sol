// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {CreditFeeOracle} from "./CreditFeeOracle.sol";

/// @notice Kickback accumulation and withdrawal, and all module event arguments.
contract TestCreditKickbacksAndEvents is CreditFeeOracle {
    function _fundBatch(address[] memory receivers, uint256[] memory amounts, uint256[] memory daysDue)
        internal
        returns (uint256[] memory ids)
    {
        ids = new uint256[](amounts.length);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p =
            new IInvoiceFactoringModule.FundInvoiceParams[](amounts.length);
        for (uint256 i = 0; i < amounts.length; i++) {
            ids[i] = _createInvoice(amounts[i], daysDue[i]);
            _approve(ids[i], 8_000);
            p[i] = _params(ids[i], 8_000, uint8(i < receivers.length ? i : receivers.length - 1));
        }
        vm.prank(factorer);
        module.fundInvoices(p, receivers);
    }

    // two kickbacks booked to the same account add up.
    function test_kickbacks_twoToSameAccount_adds() public {
        uint256 amountA = 10_000e6;
        uint256 amountB = 20_000e6;
        address account = makeAddr("sameKickAccount");
        address[] memory receivers = new address[](1);
        receivers[0] = account;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = amountA;
        amounts[1] = amountB;
        uint256[] memory daysDue = new uint256[](2);
        daysDue[0] = 60;
        daysDue[1] = 60;
        uint256[] memory ids = _fundBatch(receivers, amounts, daysDue);
        vm.warp(block.timestamp + 10 days);
        FeeResults memory rA = _computeFees(_ctx(_approval(ids[0]), 10 days, amountA, 0));
        FeeResults memory rB = _computeFees(_ctx(_approval(ids[1]), 10 days, amountB, 0));
        _payInFull(ids[0]);
        _payInFull(ids[1]);
        assertEq(module.kickbackBalance(account), rA.kickback + rB.kickback);
        assertEq(module.kickbackBalance(account), 6_513_357_000);
        assertEq(module.totalKickbacksOwed(), rA.kickback + rB.kickback);
    }

    // two accounts' kickbacks; then funding to one pays its balance out while the other stays owed.
    function test_kickbacks_twoToSameAccount_thenFundingPaysWhileOtherOutstanding() public {
        uint256 amountA = 10_000e6;
        uint256 amountB = 20_000e6;
        address account1 = makeAddr("kickAccount1");
        address account2 = makeAddr("kickAccount2");
        address[] memory receivers = new address[](2);
        receivers[0] = account1;
        receivers[1] = account2;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = amountA;
        amounts[1] = amountB;
        uint256[] memory daysDue = new uint256[](2);
        daysDue[0] = 60;
        daysDue[1] = 60;
        uint256[] memory ids = _fundBatch(receivers, amounts, daysDue);

        vm.warp(block.timestamp + 10 days);
        FeeResults memory rA = _computeFees(_ctx(_approval(ids[0]), 10 days, amountA, 0));
        FeeResults memory rB = _computeFees(_ctx(_approval(ids[1]), 10 days, amountB, 0));
        assertGt(rA.kickback, 0);
        assertGt(rB.kickback, 0);
        assertEq(rA.kickback + rB.kickback, 6_513_357_000);
        assertEq(rB.kickback, 2 * rA.kickback);

        _payInFull(ids[0]);
        _payInFull(ids[1]);
        assertEq(module.kickbackBalance(account1), rA.kickback);
        assertEq(module.kickbackBalance(account2), rB.kickback);
        assertEq(module.totalKickbacksOwed(), rA.kickback + rB.kickback);

        // Funding a third invoice to account1 pays its kickback while account2's stays owed.
        uint256 amountC = 5_000e6;
        uint256 idC = _createInvoice(amountC, 60);
        _approve(idC, 8_000);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = _params(idC, 8_000, 0);
        address[] memory oneReceiver = new address[](1);
        oneReceiver[0] = account1;
        uint256 account1Before = asset.balanceOf(account1);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.KickbacksPaid(account1, rA.kickback, true);
        vm.prank(factorer);
        uint256[] memory nets = module.fundInvoices(p, oneReceiver);

        assertEq(asset.balanceOf(account1) - account1Before, nets[0] + rA.kickback);
        assertEq(module.kickbackBalance(account1), 0);
        assertEq(module.kickbackBalance(account2), rB.kickback);
        assertEq(module.totalKickbacksOwed(), rB.kickback, "only account2's kickback remains owed");
    }

    // two accounts' kickbacks withdraw one at a time, each reducing the total by its own amount.
    function test_kickbacks_twoAccounts_thenWithdraw() public {
        uint256 amountA = 10_000e6;
        uint256 amountB = 20_000e6;
        address account1 = makeAddr("kickAccount1");
        address account2 = makeAddr("kickAccount2");
        address[] memory receivers = new address[](2);
        receivers[0] = account1;
        receivers[1] = account2;
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = amountA;
        amounts[1] = amountB;
        uint256[] memory daysDue = new uint256[](2);
        daysDue[0] = 60;
        daysDue[1] = 60;
        uint256[] memory ids = _fundBatch(receivers, amounts, daysDue);
        vm.warp(block.timestamp + 10 days);
        FeeResults memory rA = _computeFees(_ctx(_approval(ids[0]), 10 days, amountA, 0));
        FeeResults memory rB = _computeFees(_ctx(_approval(ids[1]), 10 days, amountB, 0));
        _payInFull(ids[0]);
        _payInFull(ids[1]);
        assertEq(module.totalKickbacksOwed(), rA.kickback + rB.kickback);

        uint256 account1Before = asset.balanceOf(account1);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.KickbacksPaid(account1, rA.kickback, false);
        assertEq(module.withdrawKickbacks(account1), rA.kickback);
        assertEq(asset.balanceOf(account1) - account1Before, rA.kickback);
        assertEq(module.kickbackBalance(account1), 0);
        assertEq(module.kickbackBalance(account2), rB.kickback);
        assertEq(module.totalKickbacksOwed(), rB.kickback, "withdrawing one leaves the other owed");

        uint256 account2Before = asset.balanceOf(account2);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.KickbacksPaid(account2, rB.kickback, false);
        assertEq(module.withdrawKickbacks(account2), rB.kickback);
        assertEq(asset.balanceOf(account2) - account2Before, rB.kickback);
        assertEq(module.totalKickbacksOwed(), 0);
    }

    // fund emits InvoiceFunded with the caller as original creditor (not tx.origin).
    function test_fundInvoices_emitsInvoiceFundedExact() public {
        uint256 amount = 100_000e6;
        uint256 id = _createInvoice(amount, 60);
        _approve(id, 8_000);
        uint256 gross = amount * 8_000 / 10_000;
        uint256 pf = Math.mulDiv(amount, uint256(PROTOCOL_FEE_APR_BPS) * 60 days, 10_000 * 365 days);
        uint256 premium = amount * INSURANCE_FEE_BPS / 10_000;
        uint256 fees = Math.mulDiv(amount, _totalFeeRate(RATE_BPS, SPREAD_BPS, ADMIN_FEE_BPS, 60 days), 10_000_000);
        uint256 net = gross - fees - pf - premium;
        uint256 dueDate = block.timestamp + 60 days;
        vm.expectEmit(true, true, false, true, address(module));
        emit IInvoiceFactoringModule.InvoiceFunded(id, net, factorer, dueDate, 8_000, pf, factorer);
        _fund(id, 8_000);
    }

    // setAdminFeeBps emits the previous value (not a zero default).
    function test_setAdminFeeBps_emitsOldAndNew() public {
        vm.expectEmit(true, true, false, false, address(module));
        emit IInvoiceFactoringModule.AdminFeeBpsChanged(ADMIN_FEE_BPS, 77);
        vm.prank(owner);
        module.setAdminFeeBps(77);
        assertEq(module.adminFeeBps(), 77);

        vm.expectEmit(true, true, false, false, address(module));
        emit IInvoiceFactoringModule.AdminFeeBpsChanged(77, 10_000);
        vm.prank(owner);
        module.setAdminFeeBps(10_000);
    }

    // setInsuranceParams emits all three new values.
    function test_setInsuranceParams_emitsParams() public {
        vm.expectEmit(false, false, false, true, address(module));
        emit IInvoiceFactoringModule.InsuranceParamsChanged(200, 8_000, 6_000);
        vm.prank(owner);
        module.setInsuranceParams(200, 8_000, 6_000);
        assertEq(module.insuranceFeeBps(), 200);
        assertEq(module.impairmentGrossGainBps(), 8_000);
        assertEq(module.recoveryProfitRatioBps(), 6_000);
    }

    // unfactor emits InvoiceUnfactored with exact amounts and owner flag.
    function test_unfactor_emitsInvoiceUnfactoredExact() public {
        uint256 amount = 10_000e6;
        uint256 id = _createApproveFund(amount, 30, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        vm.warp(block.timestamp + 10 days);
        FeeResults memory r = _computeFees(_ctx(a, 10 days, amount, 0));
        uint256 owed = a.fundedAmountNet + r.interest + r.spread + r.admin
            + (a.protocolFeeAndInsurancePremium & type(uint128).max) + (a.protocolFeeAndInsurancePremium >> 128);
        assertEq(r.interest, 27_379_000);
        assertEq(r.spread, 5_475_000);
        assertEq(r.admin, 1_368_000);
        assertEq(owed, 7_931_552_000);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.InvoiceUnfactored(id, factorer, int256(owed), r.interest, r.spread, r.admin, false);
        vm.prank(factorer);
        module.unfactorInvoice(id);
    }

    // impair records the admin fee shortfall and emits AdminFeeShortfallRecorded then InvoiceImpaired.
    function test_impair_emitsAdminFeeShortfallRecordedAndInvoiceImpaired() public {
        vm.startPrank(owner);
        module.setAdminFeeBps(5_000);
        module.setInsuranceParams(INSURANCE_FEE_BPS, 1, RECOVERY_RATIO_BPS);
        vm.stopPrank();
        uint256 amount = 10_000e6;
        uint256 id = _createInvoice(amount, 30);
        _approve(id, 5_000);
        _fund(id, 5_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        uint256 gross = 5_000e6;
        uint256 pf = Math.mulDiv(amount, uint256(PROTOCOL_FEE_APR_BPS) * 30 days, 10_000 * 365 days);
        uint256 premium = amount * INSURANCE_FEE_BPS / 10_000;
        uint256 feesFunding = Math.mulDiv(amount, _totalFeeRate(RATE_BPS, SPREAD_BPS, 5_000, 30 days), 10_000_000);
        uint256 net = gross - feesFunding - pf - premium;
        assertEq(a.fundedAmountNet, net);
        uint256 withheld = gross - net - pf - premium;
        vm.warp(block.timestamp + 400 days);
        FeeResults memory r = _computeFees(_ctx(a, 400 days, amount, 0));
        uint256 purchase = amount * 1 / 10_000;
        uint256 credit = purchase + withheld;
        uint256 adminCharged = Math.min(r.admin, credit);
        uint256 feesCharged = adminCharged + Math.min(r.spread, credit - adminCharged);
        uint256 shortfall = r.admin - adminCharged;
        uint256 loss = gross > credit - feesCharged ? gross - (credit - feesCharged) : 0;
        assertEq(shortfall, 3_932_694_438);
        assertEq(feesCharged, 510_250_000);
        assertEq(loss, 5_000_000_000);

        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.AdminFeeShortfallRecorded(id, shortfall);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.InvoiceImpaired(id, amount, purchase, feesCharged, loss);
        vm.prank(insurer);
        module.impairInvoice(id);
        assertEq(module.adminFeeShortfall(id), shortfall);
    }

    // impaired reconcile emits RecoveryApplied, InsuranceRecovered and ImpairedInvoiceReconciled.
    function test_reconcileImpaired_emitsRecoveryEvents() public {
        uint256 amount = 10_000e6;
        uint256 id = _createApproveFund(amount, 30, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);
        vm.prank(insurer);
        module.impairInvoice(id);
        (, uint256 purchasePrice,,) = module.impairmentInfo(id);
        uint256 investorShare = Math.mulDiv(amount - purchasePrice, RECOVERY_RATIO_BPS, 10_000);
        uint256 insuranceShare = amount - investorShare;

        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.RecoveryApplied(id, amount, insuranceShare, 0, investorShare, amount);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.InsuranceRecovered(id, insuranceShare);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.ImpairedInvoiceReconciled(id, amount, insuranceShare, investorShare);
        _payInFull(id);
    }

    // withdrawKickbacks emits KickbacksPaid with withFunding false.
    function test_withdrawKickbacks_emitsKickbacksPaidFalse() public {
        uint256 amount = 100_000e6;
        uint256 id = _createApproveFund(amount, 60, 8_000);
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        vm.warp(block.timestamp + 10 days);
        FeeResults memory r = _computeFees(_ctx(a, 10 days, amount, 0));
        assertGt(r.kickback, 0);
        _payInFull(id);
        assertEq(module.kickbackBalance(factorer), r.kickback);

        uint256 before = asset.balanceOf(factorer);
        vm.expectEmit(true, false, false, true, address(module));
        emit IInvoiceFactoringModule.KickbacksPaid(factorer, r.kickback, false);
        assertEq(module.withdrawKickbacks(factorer), r.kickback);
        assertEq(asset.balanceOf(factorer) - before, r.kickback);
        assertEq(module.totalKickbacksOwed(), 0);
    }
}
