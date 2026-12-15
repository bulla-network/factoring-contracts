// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {UnderwriterTestBase} from "./UnderwriterTestBase.sol";
import {StoredApprovalsUnderwriter, UnderwriterRoles} from "contracts/underwriters/StoredApprovalsUnderwriter.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {IV3Errors} from "contracts/interfaces/IV3Errors.sol";

/// @notice `approveInvoices`: the V2.2 approval cases, ported.
contract TestStoredApprovalsApprove is UnderwriterTestBase {
    function test_approve_storesApprovalAndEmits() public {
        _createInvoice(1);
        uint256 validUntil = block.timestamp + 1 hours;

        vm.expectEmit(true, false, false, true, address(module));
        emit InvoiceApproved(1, validUntil, upfrontBps, spreadBps, INVOICE_AMOUNT);
        _approveAsUnderwriter(1);

        StoredApprovalsUnderwriter.StoredApproval memory a = module.approvals(1);
        assertTrue(a.approved);
        assertEq(a.creditor, bob);
        assertEq(a.upfrontBps, upfrontBps);
        assertEq(a.spreadBps, spreadBps);
        assertEq(a.validUntil, validUntil);
        assertEq(a.initialPaidAmount, 0);
        assertEq(a.initialInvoiceValue, INVOICE_AMOUNT);
        assertTrue(adapter.initialized(1), "approval initializes the invoice at the adapter");
    }

    function test_approve_defaultApprovalDurationIsOneHour() public view {
        assertEq(module.approvalDuration(), 1 hours);
    }

    /// @dev V2.2 testUpfrontBpsFailsIf0or1000.
    function test_approve_upfrontBpsZeroOrAbove10000_reverts() public {
        _createInvoice(1);
        vm.startPrank(underwriter);
        vm.expectRevert(_err("InvalidPercentage()"));
        _approveInvoice(1, spreadBps, 0, 0);
        vm.expectRevert(_err("InvalidPercentage()"));
        _approveInvoice(1, spreadBps, 10001, 0);
        _approveInvoice(1, spreadBps, 10000, 0);
        _approveInvoice(1, spreadBps, 1, 0);
        vm.stopPrank();
    }

    /// @dev V2.2 testOnlyUnderwriterCanApprove and the batch case of TestBatchOperations.
    function test_approve_onlyUnderwriter() public {
        _createInvoice(1);
        address[4] memory others = [alice, bob, poolOwner, address(credit)];
        for (uint256 i; i < others.length; i++) {
            vm.prank(others[i]);
            vm.expectRevert(
                abi.encodeWithSelector(IV3Errors.Unauthorized.selector, others[i], UnderwriterRoles.UNDERWRITER)
            );
            _approveInvoice(1, spreadBps, upfrontBps, 0);
        }
    }

    /// @dev V2.2 testApproveInvoiceWithIncorrectInvoiceId (the claim contract's NotMinted is the
    ///      adapter's InvoiceNotFound here).
    function test_approve_unknownInvoice_reverts() public {
        vm.prank(underwriter);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceProviderAdapterV3.InvoiceNotFound.selector, 42));
        _approveInvoice(42, spreadBps, upfrontBps, 0);
    }

    /// @dev V2.2 approval of a paid invoice (TestInvoiceFundingAndPayment, TestMarkClaimAsPaid).
    function test_approve_paidInvoice_reverts() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        inv.isPaid = true;
        inv.paidPrincipal = INVOICE_AMOUNT;
        _setInvoice(1, inv);
        vm.prank(underwriter);
        vm.expectRevert(_err("InvoiceAlreadyPaid()"));
        _approveInvoice(1, spreadBps, upfrontBps, 0);
    }

    /// @dev Marked paid with nothing paid (TestMarkClaimAsPaid): still refused.
    function test_approve_markedPaidWithNothingPaid_reverts() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        inv.isPaid = true;
        _setInvoice(1, inv);
        vm.prank(underwriter);
        vm.expectRevert(_err("InvoiceAlreadyPaid()"));
        _approveInvoice(1, spreadBps, upfrontBps, 0);
    }

    function test_approve_nothingOwed_reverts() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        inv.paidPrincipal = INVOICE_AMOUNT;
        _setInvoice(1, inv);
        vm.prank(underwriter);
        vm.expectRevert(_err("InvoiceCannotBePaid()"));
        _approveInvoice(1, spreadBps, upfrontBps, 0);
    }

    /// @dev V2.2 testBullaInvoiceRevertOnAlreadyFunded and the re-approval case of
    ///      TestPermissionsAndAccessControl: the credit module holds the claim.
    function test_approve_alreadyFunded_reverts() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        inv.creditor = address(credit);
        _setInvoice(1, inv);
        vm.prank(underwriter);
        vm.expectRevert(_err("InvoiceAlreadyFunded()"));
        _approveInvoice(1, spreadBps, upfrontBps, 0);
    }

    /// @dev V2.2 testBullaInvoiceRevertOnTokenMismatch.
    function test_approve_tokenMismatch_reverts() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        inv.principalToken = makeAddr("otherToken");
        _setInvoice(1, inv);
        vm.prank(underwriter);
        vm.expectRevert(_err("InvoiceTokenMismatch()"));
        _approveInvoice(1, spreadBps, upfrontBps, 0);
    }

    /// @dev V2.2 order: the percentage is checked before the invoice is read.
    function test_approve_checkOrder_percentageBeforeInvoice() public {
        vm.prank(underwriter);
        vm.expectRevert(_err("InvalidPercentage()"));
        _approveInvoice(42, spreadBps, 0, 0);
    }

    function test_approve_valueOverride_isStoredAndReturned() public {
        _createInvoice(1);
        vm.prank(underwriter);
        _approveInvoice(1, spreadBps, upfrontBps, 55_555);
        assertEq(module.approvals(1).initialInvoiceValue, 55_555);
        IUnderwriterModule.Terms memory t = _underwrite(_bobRequest(1));
        _assertTerms(t, upfrontBps, spreadBps, 55_555);
    }

    /// @dev Without an override the value is what the invoice owes at approval, in the V2.2
    ///      terms of the adapter: principal + accrued interest + paid interest - paid.
    function test_approve_noOverride_valueIsOwedAtApproval() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        inv.paidPrincipal = 10_000;
        inv.accruedInterest = 700;
        inv.paidInterest = 300;
        _setInvoice(1, inv);
        _approveAsUnderwriter(1);
        StoredApprovalsUnderwriter.StoredApproval memory a = module.approvals(1);
        // invoiceAmount = 100_000 + 700 + 300; paidAmount = 10_000 + 300
        assertEq(a.initialInvoiceValue, 101_000 - 10_300);
        assertEq(a.initialPaidAmount, 10_300);
    }

    function test_approve_batch_approvesEach() public {
        _createInvoice(1);
        _createInvoice(2);
        StoredApprovalsUnderwriter.ApproveInvoiceParams[] memory params =
            new StoredApprovalsUnderwriter.ApproveInvoiceParams[](2);
        params[0] = StoredApprovalsUnderwriter.ApproveInvoiceParams(1, 100, 5000, 0);
        params[1] = StoredApprovalsUnderwriter.ApproveInvoiceParams(2, 200, 9000, 7);
        vm.prank(underwriter);
        module.approveInvoices(params);
        assertEq(module.approvals(1).upfrontBps, 5000);
        assertEq(module.approvals(2).spreadBps, 200);
        assertEq(module.approvals(2).initialInvoiceValue, 7);
    }

    function test_approve_batch_oneBadRevertsAll() public {
        _createInvoice(1);
        StoredApprovalsUnderwriter.ApproveInvoiceParams[] memory params =
            new StoredApprovalsUnderwriter.ApproveInvoiceParams[](2);
        params[0] = StoredApprovalsUnderwriter.ApproveInvoiceParams(1, 100, 5000, 0);
        params[1] = StoredApprovalsUnderwriter.ApproveInvoiceParams(1, 100, 0, 0);
        vm.prank(underwriter);
        vm.expectRevert(_err("InvalidPercentage()"));
        module.approveInvoices(params);
        assertFalse(module.approvals(1).approved);
    }

    function test_approve_reapproval_overwritesAndRenews() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        vm.warp(block.timestamp + 30 minutes);
        vm.prank(underwriter);
        _approveInvoice(1, 42, 6000, 0);
        StoredApprovalsUnderwriter.StoredApproval memory a = module.approvals(1);
        assertEq(a.spreadBps, 42);
        assertEq(a.upfrontBps, 6000);
        assertEq(a.validUntil, block.timestamp + 1 hours);
    }

    /// @dev V2.2 testSetApprovalDuration: a new duration applies to later approvals only.
    function test_approve_usesCurrentApprovalDuration() public {
        _createInvoice(1);
        _createInvoice(2);
        _approveAsUnderwriter(1);
        vm.prank(poolOwner);
        module.setApprovalDuration(5 days);
        _approveAsUnderwriter(2);
        assertEq(module.approvals(1).validUntil, block.timestamp + 1 hours);
        assertEq(module.approvals(2).validUntil, block.timestamp + 5 days);
    }
}
