// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {StoredApprovalsUnderwriter} from "contracts/underwriters/StoredApprovalsUnderwriter.sol";
import {UnderwriterMockPermissions} from "../underwriter/mocks/UnderwriterMocks.sol";
import {CreditMockUnderwriter} from "./mocks/CreditMocks.sol";
import {CreditModuleBase} from "./CreditModuleBase.sol";

/// @notice The module's own checks at funding (INV-14) are written once, in the module:
///         `invoiceRefusal` answers them, `previewUnderwriteById` and `fundInvoices` make them with
///         the same code, and an underwriter module asks the module and does not repeat them.
contract TestCreditChecks is CreditModuleBase {
    bytes internal constant NONE = "";

    function _err(bytes4 selector) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(selector);
    }

    /// @dev An invoice the module does not refuse: in the pool's asset, owing 100.
    function _good() internal view returns (IInvoiceProviderAdapterV3.Invoice memory inv) {
        inv.principalToken = address(asset);
        inv.interestToken = address(asset);
        inv.principalAmount = 100;
        inv.creditor = factorer;
        inv.debtor = debtor;
        inv.dueDate = block.timestamp + 30 days;
    }

    // ---- invoiceRefusal ----

    function test_invoiceRefusal_eachCheck() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _good();
        assertEq(module.invoiceRefusal(inv), NONE, "a good invoice is not refused");

        inv.principalToken = makeAddr("otherToken");
        assertEq(module.invoiceRefusal(inv), _err(IInvoiceFactoringModule.InvoiceTokenMismatch.selector));
        inv = _good();
        inv.interestToken = makeAddr("otherToken");
        assertEq(
            module.invoiceRefusal(inv),
            _err(IInvoiceFactoringModule.InvoiceTokenMismatch.selector),
            "the interest token must be the principal token"
        );

        inv = _good();
        inv.isCanceled = true;
        assertEq(module.invoiceRefusal(inv), _err(IInvoiceFactoringModule.InvoiceCanceled.selector));

        inv = _good();
        inv.isPaid = true;
        assertEq(module.invoiceRefusal(inv), _err(IInvoiceFactoringModule.InvoiceAlreadyPaid.selector));

        inv = _good();
        inv.paidPrincipal = 100;
        assertEq(module.invoiceRefusal(inv), _err(IInvoiceFactoringModule.InvoiceCannotBePaid.selector));
        inv.accruedInterest = 1;
        assertEq(module.invoiceRefusal(inv), NONE, "interest still owed: not refused");
        inv.paidInterest = 7;
        assertEq(module.invoiceRefusal(inv), NONE, "interest already paid does not count as owed or as paid principal");
    }

    function test_invoiceRefusal_order() public {
        IInvoiceProviderAdapterV3.Invoice memory inv = _good();
        inv.paidPrincipal = 100;
        inv.isPaid = true;
        assertEq(module.invoiceRefusal(inv), _err(IInvoiceFactoringModule.InvoiceAlreadyPaid.selector));
        inv.isCanceled = true;
        assertEq(module.invoiceRefusal(inv), _err(IInvoiceFactoringModule.InvoiceCanceled.selector));
        inv.principalToken = makeAddr("otherToken");
        assertEq(module.invoiceRefusal(inv), _err(IInvoiceFactoringModule.InvoiceTokenMismatch.selector));
    }

    /// @dev It judges the details as given, for an invoice that does not exist, and never reverts.
    function testFuzz_invoiceRefusal_neverReverts(
        uint256 principalAmount,
        uint256 paidPrincipal,
        uint256 accruedInterest,
        uint256 paidInterest,
        bool isCanceled,
        bool isPaid
    ) public view {
        IInvoiceProviderAdapterV3.Invoice memory inv = _good();
        inv.principalAmount = principalAmount;
        inv.paidPrincipal = paidPrincipal;
        inv.accruedInterest = accruedInterest;
        inv.paidInterest = paidInterest;
        inv.isCanceled = isCanceled;
        inv.isPaid = isPaid;
        bytes memory refusal = module.invoiceRefusal(inv);
        if (isCanceled) {
            assertEq(refusal, _err(IInvoiceFactoringModule.InvoiceCanceled.selector));
        } else if (isPaid) {
            assertEq(refusal, _err(IInvoiceFactoringModule.InvoiceAlreadyPaid.selector));
        } else if (principalAmount <= type(uint128).max && accruedInterest <= type(uint128).max) {
            bool owesNothing = principalAmount + accruedInterest <= paidPrincipal;
            assertEq(refusal, owesNothing ? _err(IInvoiceFactoringModule.InvoiceCannotBePaid.selector) : NONE);
        }
    }

    // ---- previewUnderwriteById ----

    function test_previewById_alreadyFunded_underwriterNotAsked() public {
        uint256 id = _createApproveFund(10_000e6, 30, 8_000);
        _approve(id, 8_000);
        vm.expectCall(address(underwriter), abi.encodeWithSelector(IUnderwriterModule.previewUnderwrite.selector), 0);
        (bool allowed,, bytes memory refusal) = module.previewUnderwriteById(id, factorer, address(0), 8_000, "");
        assertFalse(allowed);
        assertEq(refusal, _err(IInvoiceFactoringModule.InvoiceAlreadyFunded.selector));
    }

    function test_previewById_moduleRefusesTheInvoice_underwriterNotAsked() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        provider.setCanceled(id);
        provider.initializeInvoice(id);
        vm.expectCall(address(underwriter), abi.encodeWithSelector(IUnderwriterModule.previewUnderwrite.selector), 0);
        (bool allowed,, bytes memory refusal) = module.previewUnderwriteById(id, factorer, address(0), 8_000, "");
        assertFalse(allowed);
        assertEq(refusal, _err(IInvoiceFactoringModule.InvoiceCanceled.selector));
        assertEq(refusal, module.invoiceRefusal(provider.getInvoiceDetails(id)), "the answer of invoiceRefusal");
    }

    function test_previewById_termsOrAdvanceOutOfRange() public {
        uint256 id = _createInvoice(10_000e6, 30);
        provider.initializeInvoice(id);
        _approve(id, 8_000);
        (bool allowed,, bytes memory refusal) = module.previewUnderwriteById(id, factorer, address(0), 8_001, "");
        assertFalse(allowed);
        assertEq(refusal, _err(IInvoiceFactoringModule.InvalidPercentage.selector));
        (allowed,, refusal) = module.previewUnderwriteById(id, factorer, address(0), 0, "");
        assertFalse(allowed);
        assertEq(refusal, _err(IInvoiceFactoringModule.InvalidPercentage.selector));
        underwriter.approve(id, 10_001, SPREAD_BPS, 0);
        (allowed,, refusal) = module.previewUnderwriteById(id, factorer, address(0), 1, "");
        assertFalse(allowed);
        assertEq(refusal, _err(IInvoiceFactoringModule.InvalidPercentage.selector));
        (allowed,, refusal) = module.previewUnderwriteById(id, factorer, address(0), 8_000, "");
        assertFalse(allowed);
    }

    /// @dev INV-29: the preview answers as the funding does. `allowed` exactly when `fundInvoices`
    ///      gets past the status check, the checks on the invoice, `underwrite` and the check of
    ///      the terms; when it is not, `refusal` is what `fundInvoices` reverts with. The one check
    ///      the preview leaves out is the one on fees.
    function testFuzz_previewById_answersAsFundingDoes(
        uint256 amount,
        uint256 paidBps,
        bool canceled,
        bool otherToken,
        bool approved,
        uint16 termsUpfront,
        uint16 asked
    ) public {
        amount = bound(amount, 1e6, 100_000e6);
        paidBps = bound(paidBps, 0, 15_000);
        if (paidBps > 10_000) paidBps = 10_000; // a third of the runs: paid in full
        termsUpfront = uint16(bound(termsUpfront, 0, 10_500));
        asked = uint16(bound(asked, 0, 10_500));

        address token = otherToken ? makeAddr("otherToken") : address(asset);
        uint256 id = provider.createInvoice(factorer, debtor, token, amount, block.timestamp + 30 days, GRACE);
        provider.initializeInvoice(id);
        if (!otherToken && paidBps != 0) {
            vm.prank(debtor);
            provider.pay(id, amount * paidBps / 10_000);
        }
        if (canceled) provider.setCanceled(id);
        if (approved) underwriter.approve(id, termsUpfront, SPREAD_BPS, 0);

        (bool allowed,, bytes memory refusal) = module.previewUnderwriteById(id, factorer, address(0), asked, "");

        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = _params(id, asked, 0);
        address[] memory r = new address[](1);
        vm.prank(factorer);
        try module.fundInvoices(p, r) {
            assertTrue(allowed, "funded: the preview allowed it");
            _assertBooks();
        } catch (bytes memory err) {
            if (allowed) {
                assertEq(err, _err(IInvoiceFactoringModule.FeesExceedFundedAmount.selector), "allowed, refused on fees only");
            } else {
                assertEq(err, refusal, "the preview's refusal is the funding's revert");
            }
        }
    }

    // ---- with the stored-approvals underwriter module ----

    function _storedApprovals() internal returns (StoredApprovalsUnderwriter stored) {
        UnderwriterMockPermissions permissions = new UnderwriterMockPermissions();
        permissions.allow(factorer);
        stored = new StoredApprovalsUnderwriter(address(module), address(this), address(permissions));
        vm.prank(owner);
        module.setUnderwriterModule(address(stored));
    }

    function _approveStored(StoredApprovalsUnderwriter stored, uint256 id, uint16 upfrontBps) internal {
        StoredApprovalsUnderwriter.ApproveInvoiceParams[] memory params =
            new StoredApprovalsUnderwriter.ApproveInvoiceParams[](1);
        params[0] = StoredApprovalsUnderwriter.ApproveInvoiceParams(id, SPREAD_BPS, upfrontBps, 0);
        stored.approveInvoices(params);
    }

    function test_storedApprovals_approvalRefusesWhatTheModuleRefuses() public {
        StoredApprovalsUnderwriter stored = _storedApprovals();

        uint256 canceledId = _createInvoice(10_000e6, 30);
        provider.setCanceled(canceledId);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceCanceled.selector);
        _approveStored(stored, canceledId, 8_000);

        uint256 paidId = _createInvoice(10_000e6, 30);
        _payInFull(paidId);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceAlreadyPaid.selector);
        _approveStored(stored, paidId, 8_000);

        uint256 otherId =
            provider.createInvoice(factorer, debtor, makeAddr("otherToken"), 10_000e6, block.timestamp + 30 days, GRACE);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceTokenMismatch.selector);
        _approveStored(stored, otherId, 8_000);

        uint256 id = _createInvoice(10_000e6, 30);
        _approveStored(stored, id, 8_000);
        assertTrue(stored.approvals(id).approved);
    }

    /// @dev An invoice cancelled after its approval: the module refuses it, at funding and in its
    ///      preview. The underwriter module's own preview covers its own rules only.
    function test_storedApprovals_canceledAfterApproval_moduleRefuses() public {
        StoredApprovalsUnderwriter stored = _storedApprovals();
        uint256 id = _createInvoice(10_000e6, 30);
        _approveStored(stored, id, 8_000);
        (bool allowed,,) = module.previewUnderwriteById(id, factorer, address(0), 8_000, "");
        assertTrue(allowed);

        provider.setCanceled(id);
        bytes memory refusal;
        (allowed,, refusal) = module.previewUnderwriteById(id, factorer, address(0), 8_000, "");
        assertFalse(allowed);
        assertEq(refusal, _err(IInvoiceFactoringModule.InvoiceCanceled.selector));

        (allowed,,) = stored.previewUnderwrite(
            IUnderwriterModule.Request({
                invoiceId: id,
                factorer: factorer,
                receiver: factorer,
                factorerUpfrontBps: 8_000,
                invoice: provider.getInvoiceDetails(id)
            }),
            ""
        );
        assertTrue(allowed, "the underwriter module answers for its own rules only");

        vm.expectRevert(IInvoiceFactoringModule.InvoiceCanceled.selector);
        _fund(id, 8_000);
        assertTrue(stored.approvals(id).approved, "the approval is not used up");
    }

    /// @dev The advance against the approved terms is the module's check, made on what
    ///      `underwrite` returns: a refusal there leaves the approval in place.
    function test_storedApprovals_advanceAboveApproved_moduleRefuses() public {
        StoredApprovalsUnderwriter stored = _storedApprovals();
        uint256 id = _createInvoice(10_000e6, 30);
        _approveStored(stored, id, 8_000);

        (bool allowed,, bytes memory refusal) = module.previewUnderwriteById(id, factorer, address(0), 8_001, "");
        assertFalse(allowed);
        assertEq(refusal, _err(IInvoiceFactoringModule.InvalidPercentage.selector));
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        _fund(id, 8_001);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        _fund(id, 0);
        assertTrue(stored.approvals(id).approved, "the approval is not used up");

        _fund(id, 8_000);
        assertFalse(stored.approvals(id).approved);
        assertEq(uint8(module.invoiceStatus(id)), uint8(IInvoiceFactoringModule.InvoiceStatus.ACTIVE));
        _assertBooks();
    }
}
