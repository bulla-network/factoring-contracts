// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {UnderwriterTestBase} from "./UnderwriterTestBase.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";

/// @notice `underwrite` and `previewUnderwrite`: the V2.2 funding-time approval checks, ported,
///         and the agreement of the preview with the call.
contract TestStoredApprovalsUnderwrite is UnderwriterTestBase {
    // ------------------------------------------------------------------
    // Accepted
    // ------------------------------------------------------------------

    function test_underwrite_returnsStoredTermsAndUsesApprovalUp() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        IUnderwriterModule.Request memory req = _bobRequest(1);

        IUnderwriterModule.Terms memory t = _underwrite(req);
        _assertTerms(t, upfrontBps, spreadBps, INVOICE_AMOUNT);
        assertFalse(module.approvals(1).approved, "approval used up");

        vm.expectRevert(_err("InvoiceNotApproved()"));
        _underwrite(req);
    }

    /// @dev Invoice id 0 is the first a new BullaClaim issues: funded like any other, as in V2.2.
    function test_underwrite_invoiceIdZero_isFundedLikeAnyOther() public {
        _createInvoice(0);
        _approveAsUnderwriter(0);
        IUnderwriterModule.Request memory req = _bobRequest(0);

        (bool allowed,,) = module.previewUnderwrite(req, "");
        assertTrue(allowed);
        IUnderwriterModule.Terms memory t = _underwrite(req);
        _assertTerms(t, upfrontBps, spreadBps, INVOICE_AMOUNT);
        assertFalse(module.approvals(0).approved, "approval used up");
    }

    function test_underwrite_lowerAdvanceThanApproved_returnsApprovedUpfront() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        IUnderwriterModule.Terms memory t = _underwrite(_request(1, bob, bob, 1));
        assertEq(t.upfrontBps, upfrontBps);
    }

    /// @dev The approval fixes the value, as V2.2: interest accrued after approval does not change it.
    function test_underwrite_interestAccruedAfterApproval_keepsApprovedValue() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        _approveAsUnderwriter(1);
        inv.accruedInterest = 5_000;
        _setInvoice(1, inv);
        IUnderwriterModule.Terms memory t = _underwrite(_bobRequest(1));
        assertEq(t.initialInvoiceValueOverride, INVOICE_AMOUNT);
    }

    function test_underwrite_atValidUntil_isAccepted() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        vm.warp(block.timestamp + 1 hours);
        _underwrite(_bobRequest(1));
    }

    function test_underwrite_receiverAllowed_isAccepted() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        _underwrite(_request(1, bob, dave, upfrontBps));
    }

    /// @dev V2.2 checks a receiver only when one is named in place of the caller.
    function test_underwrite_receiverIsFactorer_needsNoSecondCheck() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        IUnderwriterModule.Request memory req = _bobRequest(1);
        vm.expectCall(address(permissions), abi.encodeCall(permissions.isAllowed, (bob)), 1);
        _underwrite(req);
    }

    // ------------------------------------------------------------------
    // Refused: the V2.2 cases
    // ------------------------------------------------------------------

    /// @dev V2.2 testFundInvoiceWithoutUnderwriterApproval.
    function test_underwrite_notApproved_reverts() public {
        _createInvoice(1);
        vm.expectRevert(_err("InvoiceNotApproved()"));
        _underwrite(_bobRequest(1));
    }

    /// @dev V2.2 testFundInvoiceExpiredApproval.
    function test_underwrite_expiredApproval_reverts() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        vm.warp(block.timestamp + 2 hours);
        vm.expectRevert(_err("ApprovalExpired()"));
        _underwrite(_bobRequest(1));
    }

    /// @dev V2.2 testSetApprovalDuration: a zero duration lasts the approval's block only.
    function test_underwrite_zeroApprovalDuration_expiresAfterTheBlock() public {
        _createInvoice(1);
        _createInvoice(2);
        vm.prank(poolOwner);
        module.setApprovalDuration(0);
        _approveAsUnderwriter(1);
        _approveAsUnderwriter(2);
        _underwrite(_bobRequest(2));
        vm.warp(block.timestamp + 10 minutes);
        vm.expectRevert(_err("ApprovalExpired()"));
        _underwrite(_bobRequest(1));
    }

    /// @dev V2.2 testInvoiceCancelled and testInvoicePaid: the checks are the invoice module's,
    ///      made before it calls `underwrite` (INV-14, tested in TestCreditChecks). The
    ///      underwriter module does not repeat them.
    function test_underwrite_canceledOrPaidInvoice_leftToCreditModule() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        _approveAsUnderwriter(1);
        inv.isCanceled = true;
        _setInvoice(1, inv);
        (bool allowed,,) = module.previewUnderwrite(_bobRequest(1), "");
        assertTrue(allowed);
        _assertTerms(_underwrite(_bobRequest(1)), upfrontBps, spreadBps, INVOICE_AMOUNT);

        inv = _createInvoice(2);
        _approveAsUnderwriter(2);
        inv.isPaid = true;
        _setInvoice(2, inv);
        _assertTerms(_underwrite(_bobRequest(2)), upfrontBps, spreadBps, INVOICE_AMOUNT);
    }

    /// @dev V2.2 testCreditorChanged: the claim was transferred after approval.
    function test_underwrite_creditorChanged_reverts() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        _approveAsUnderwriter(1);
        inv.creditor = alice;
        _setInvoice(1, inv);
        vm.expectRevert(_err("InvoiceCreditorChanged()"));
        _underwrite(_bobRequest(1));
    }

    /// @dev A partial payment of principal after approval.
    function test_underwrite_paidPrincipalChanged_reverts() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        _approveAsUnderwriter(1);
        inv.paidPrincipal = 1;
        _setInvoice(1, inv);
        vm.expectRevert(_err("InvoicePaidAmountChanged()"));
        _underwrite(_bobRequest(1));
    }

    /// @dev A payment of interest after approval changes the V2.2 paid amount too.
    function test_underwrite_paidInterestChanged_reverts() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        _approveAsUnderwriter(1);
        inv.paidInterest = 1;
        _setInvoice(1, inv);
        vm.expectRevert(_err("InvoicePaidAmountChanged()"));
        _underwrite(_bobRequest(1));
    }

    /// @dev V2.2 `_fundInvoice`: a zero advance, or one above the approved upfront. The check of
    ///      the advance against the terms is the invoice module's, made on what `underwrite`
    ///      returns (INV-14, tested in TestCreditChecks).
    function test_underwrite_advanceZeroOrAboveApproved_leftToCreditModule() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        _assertTerms(_underwrite(_request(1, bob, bob, 0)), upfrontBps, spreadBps, INVOICE_AMOUNT);
        _createInvoice(2);
        _approveAsUnderwriter(2);
        _assertTerms(_underwrite(_request(2, bob, bob, upfrontBps + 1)), upfrontBps, spreadBps, INVOICE_AMOUNT);
    }

    /// @dev V2.2 TestPermissionsAndAccessControl: a factorer outside factoringPermissions.
    function test_underwrite_factorerNotAllowed_reverts() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _invoice(charlie, INVOICE_AMOUNT);
        _setInvoice(1, inv);
        _approveAsUnderwriter(1);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedFactoring(address)", charlie));
        _underwrite(_request(1, charlie, charlie, upfrontBps));
    }

    /// @dev V2.2 testReceiverAddressNotInFactoringPermissionsReverts.
    function test_underwrite_receiverNotAllowed_reverts() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedReceiverAddress(address)", charlie));
        _underwrite(_request(1, bob, charlie, upfrontBps));
    }

    /// @dev A factorer whose permission is revoked after approval is refused.
    function test_underwrite_permissionRevokedAfterApproval_reverts() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        permissions.revoke(bob);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedFactoring(address)", bob));
        _underwrite(_bobRequest(1));
    }

    /// @dev V2.2 order: the factorer permission first, then the approval.
    function test_underwrite_checkOrder_factorerBeforeApproval() public {
        _createInvoice(1);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedFactoring(address)", charlie));
        _underwrite(_request(1, charlie, charlie, upfrontBps));
    }

    /// @dev V2.2 order: an expired approval is reported before a changed invoice.
    function test_underwrite_checkOrder_expiryBeforeInvoice() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _createInvoice(1);
        _approveAsUnderwriter(1);
        inv.creditor = alice;
        inv.isCanceled = true;
        _setInvoice(1, inv);
        vm.warp(block.timestamp + 2 hours);
        vm.expectRevert(_err("ApprovalExpired()"));
        _underwrite(_bobRequest(1));
    }

    function test_underwrite_refusal_keepsApproval() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedReceiverAddress(address)", charlie));
        _underwrite(_request(1, bob, charlie, upfrontBps));
        assertTrue(module.approvals(1).approved);
        _underwrite(_bobRequest(1));
    }

    // ------------------------------------------------------------------
    // Caller
    // ------------------------------------------------------------------

    function test_underwrite_onlyCreditModule() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        IUnderwriterModule.Request memory req = _bobRequest(1);
        address[5] memory others = [bob, underwriter, poolOwner, address(pool), address(this)];
        for (uint256 i; i < others.length; i++) {
            vm.prank(others[i]);
            vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, others[i], PoolRoles.CREDIT_MODULE));
            module.underwrite(req, "");
        }
        assertTrue(module.approvals(1).approved, "nobody used it up");
    }

    function testFuzz_underwrite_anyoneButCreditModule_reverts(address caller) public {
        vm.assume(caller != address(credit));
        _createInvoice(1);
        _approveAsUnderwriter(1);
        IUnderwriterModule.Request memory req = _bobRequest(1);
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, caller, PoolRoles.CREDIT_MODULE));
        module.underwrite(req, "");
    }

    // ------------------------------------------------------------------
    // Preview
    // ------------------------------------------------------------------

    function test_preview_approved_allowedWithTermsAndChangesNothing() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        (bool allowed, IUnderwriterModule.Terms memory t, bytes memory refusal) =
            module.previewUnderwrite(_bobRequest(1), "");
        assertTrue(allowed);
        assertEq(refusal.length, 0);
        _assertTerms(t, upfrontBps, spreadBps, INVOICE_AMOUNT);
        assertTrue(module.approvals(1).approved, "preview uses nothing up");
    }

    function test_preview_refusal_returnsErrorDataAndZeroTerms() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        vm.warp(block.timestamp + 2 hours);
        (bool allowed, IUnderwriterModule.Terms memory t, bytes memory refusal) =
            module.previewUnderwrite(_bobRequest(1), "");
        assertFalse(allowed);
        assertEq(refusal, _err("ApprovalExpired()"));
        _assertTerms(t, 0, 0, 0);
    }

    /// @dev Invoice id 0 with no approval stored for it, which is also how an invoice not created
    ///      yet is previewed: the answer is no, and the preview does not revert though the
    ///      adapter has no such invoice.
    function test_preview_invoiceNotCreatedYet_notAllowed() public view {
        IUnderwriterModule.Request memory req;
        req.factorer = bob;
        req.receiver = bob;
        req.factorerUpfrontBps = upfrontBps;
        req.invoice = _invoice(bob, INVOICE_AMOUNT);
        (bool allowed,, bytes memory refusal) = module.previewUnderwrite(req, "");
        assertFalse(allowed);
        assertEq(refusal, _err("InvoiceNotApproved()"));
    }

    /// @dev Callable by anyone.
    function test_preview_anyCaller() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        vm.prank(charlie);
        (bool allowed,,) = module.previewUnderwrite(_bobRequest(1), "");
        assertTrue(allowed);
    }

    /// @dev `previewUnderwrite` agrees with `underwrite` over approved, expired, changed, unknown,
    ///      cancelled, paid and unpermitted cases (INV-29). Cancelled, paid and an advance out of
    ///      range are not this module's to refuse (INV-14): both accept them.
    function testFuzz_preview_agreesWithUnderwrite(
        uint8 scenario,
        uint16 approvedUpfront,
        uint16 askedUpfront,
        uint16 spread,
        uint32 elapsed,
        uint32 duration,
        uint96 valueOverride,
        uint256 invoiceId
    ) public {
        invoiceId = bound(invoiceId, 0, 3);
        approvedUpfront = uint16(bound(approvedUpfront, 1, 10_000));
        askedUpfront = uint16(bound(askedUpfront, 0, 10_001));
        elapsed = uint32(bound(elapsed, 0, 2 hours));
        duration = uint32(bound(duration, 0, 2 hours));
        vm.prank(poolOwner);
        module.setApprovalDuration(duration);

        IInvoiceProviderAdapterV3.Invoice memory inv = _invoice(bob, INVOICE_AMOUNT);
        address factorer = bob;
        address receiver = bob;
        bool approve = invoiceId != 0 && invoiceId != 3; // 0: not created yet; 3: never approved

        if (invoiceId != 0) _setInvoice(invoiceId, inv);
        if (approve) {
            vm.prank(underwriter);
            _approveInvoice(invoiceId, spread, approvedUpfront, valueOverride);
        }
        vm.warp(block.timestamp + elapsed);

        scenario = uint8(bound(scenario, 0, 8));
        if (scenario == 1) inv.creditor = alice;
        else if (scenario == 2) inv.paidPrincipal = 1;
        else if (scenario == 3) inv.paidInterest = 2;
        else if (scenario == 4) inv.isCanceled = true;
        else if (scenario == 5) inv.isPaid = true;
        else if (scenario == 6) factorer = charlie;
        else if (scenario == 7) receiver = charlie;
        else if (scenario == 8) receiver = dave;

        IUnderwriterModule.Request memory req;
        req.invoiceId = invoiceId;
        req.factorer = factorer;
        req.receiver = receiver;
        req.factorerUpfrontBps = askedUpfront;
        req.invoice = inv;

        (bool allowed, IUnderwriterModule.Terms memory pt, bytes memory refusal) = module.previewUnderwrite(req, "");

        try credit.underwrite(req, "") returns (IUnderwriterModule.Terms memory t) {
            assertTrue(allowed, "underwrite accepted what the preview refused");
            assertEq(refusal.length, 0);
            _assertTerms(t, pt.upfrontBps, pt.spreadBps, pt.initialInvoiceValueOverride);
        } catch (bytes memory reason) {
            assertFalse(allowed, "underwrite refused what the preview allowed");
            assertEq(reason, refusal, "refusal data");
            _assertTerms(pt, 0, 0, 0);
        }
    }
}
