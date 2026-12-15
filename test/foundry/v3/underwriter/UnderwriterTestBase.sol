// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {StoredApprovalsUnderwriter} from "contracts/underwriters/StoredApprovalsUnderwriter.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {
    UnderwriterMockSettings,
    UnderwriterMockPoolCore,
    UnderwriterMockPermissions,
    UnderwriterMockAdapter,
    UnderwriterMockCreditModule
} from "./mocks/UnderwriterMocks.sol";

/// @notice Shared setup of the StoredApprovalsUnderwriter tests, against mocks of the invoice
///         module, its pool and its adapter.
abstract contract UnderwriterTestBase is Test {
    StoredApprovalsUnderwriter internal module;
    UnderwriterMockSettings internal settings;
    UnderwriterMockPoolCore internal pool;
    UnderwriterMockPermissions internal permissions;
    UnderwriterMockAdapter internal adapter;
    UnderwriterMockCreditModule internal credit;

    address internal poolOwner = makeAddr("poolOwner");
    address internal underwriter = makeAddr("underwriter");
    address internal bob = makeAddr("bob"); // factorer, creditor, allowed
    address internal alice = makeAddr("alice"); // debtor
    address internal charlie = makeAddr("charlie"); // not allowed
    address internal dave = makeAddr("dave"); // allowed receiver
    address internal asset = makeAddr("asset");

    uint16 internal upfrontBps = 8000;
    uint16 internal spreadBps = 1000;
    uint256 internal constant INVOICE_AMOUNT = 100_000;
    uint256 internal dueBy;

    /// @dev The invoices set at the adapter, kept here so a request is built without an outside call.
    mapping(uint256 => IInvoiceProviderAdapterV3.Invoice) internal _invoices;

    event InvoiceApproved(
        uint256 indexed invoiceId, uint256 validUntil, uint16 upfrontBps, uint16 spreadBps, uint256 initialInvoiceValue
    );
    event ApprovalDurationChanged(uint256 newDuration);
    event FactoringPermissionsChanged(address newAddress);
    event UnderwriterChanged(address indexed oldUnderwriter, address indexed newUnderwriter);

    function setUp() public virtual {
        vm.warp(1_700_000_000);
        dueBy = block.timestamp + 30 days;
        settings = new UnderwriterMockSettings(poolOwner);
        pool = new UnderwriterMockPoolCore(asset, address(settings));
        permissions = new UnderwriterMockPermissions();
        adapter = new UnderwriterMockAdapter();
        credit = new UnderwriterMockCreditModule(address(pool), address(adapter));
        module = new StoredApprovalsUnderwriter(address(credit), underwriter, address(permissions));
        credit.setUnderwriterModule(address(module));

        permissions.allow(bob);
        permissions.allow(dave);
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _invoice(address creditor, uint256 amount) internal view returns (IInvoiceProviderAdapterV3.Invoice memory inv) {
        inv.principalToken = asset;
        inv.principalAmount = amount;
        inv.interestToken = asset;
        inv.dueDate = dueBy;
        inv.impairmentGracePeriod = 60 days;
        inv.creditor = creditor;
        inv.debtor = alice;
    }

    /// @dev Creates invoice `invoiceId` at the adapter, as bob's, for INVOICE_AMOUNT.
    function _createInvoice(uint256 invoiceId) internal returns (IInvoiceProviderAdapterV3.Invoice memory inv) {
        inv = _invoice(bob, INVOICE_AMOUNT);
        _setInvoice(invoiceId, inv);
    }

    /// @dev Sets invoice `invoiceId` at the adapter, as the invoice protocol would report it.
    function _setInvoice(uint256 invoiceId, IInvoiceProviderAdapterV3.Invoice memory inv) internal {
        _invoices[invoiceId] = inv;
        adapter.setInvoice(invoiceId, inv);
    }

    function _params(uint256 invoiceId, uint16 spread, uint16 upfront, uint256 valueOverride)
        internal
        pure
        returns (StoredApprovalsUnderwriter.ApproveInvoiceParams[] memory params)
    {
        params = new StoredApprovalsUnderwriter.ApproveInvoiceParams[](1);
        params[0] = StoredApprovalsUnderwriter.ApproveInvoiceParams({
            invoiceId: invoiceId,
            spreadBps: spread,
            upfrontBps: upfront,
            initialInvoiceValueOverride: valueOverride
        });
    }

    /// @dev The V2.2 test helper `_approveInvoice`, less the rate. Call under a prank.
    function _approveInvoice(uint256 invoiceId, uint16 spread, uint16 upfront, uint256 valueOverride) internal {
        module.approveInvoices(_params(invoiceId, spread, upfront, valueOverride));
    }

    function _approveAsUnderwriter(uint256 invoiceId) internal {
        vm.prank(underwriter);
        _approveInvoice(invoiceId, spreadBps, upfrontBps, 0);
    }

    function _request(uint256 invoiceId, address factorer, address receiver, uint16 factorerUpfrontBps)
        internal
        view
        returns (IUnderwriterModule.Request memory request)
    {
        request.invoiceId = invoiceId;
        request.factorer = factorer;
        request.receiver = receiver;
        request.factorerUpfrontBps = factorerUpfrontBps;
        request.invoice = _invoices[invoiceId];
    }

    /// @dev The request `fundInvoices` builds for bob funding `invoiceId` to himself at `upfrontBps`.
    function _bobRequest(uint256 invoiceId) internal view returns (IUnderwriterModule.Request memory) {
        return _request(invoiceId, bob, bob, upfrontBps);
    }

    function _underwrite(IUnderwriterModule.Request memory request) internal returns (IUnderwriterModule.Terms memory) {
        return credit.underwrite(request, "");
    }

    function _err(string memory sig) internal pure returns (bytes memory) {
        return abi.encodeWithSignature(sig);
    }

    function _assertTerms(IUnderwriterModule.Terms memory t, uint16 upfront, uint16 spread, uint256 value) internal pure {
        assertEq(t.upfrontBps, upfront, "upfrontBps");
        assertEq(t.spreadBps, spread, "spreadBps");
        assertEq(t.initialInvoiceValueOverride, value, "initialInvoiceValueOverride");
    }
}
