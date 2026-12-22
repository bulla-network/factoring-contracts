// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {CreditModuleBase} from "../credit/CreditModuleBase.sol";
import {CreditMockInvoiceProvider} from "../credit/mocks/CreditMocks.sol";
import {UnderwriterMockPermissions} from "./mocks/UnderwriterMocks.sol";
import {SignedApprovalsUnderwriter} from "contracts/underwriters/SignedApprovalsUnderwriter.sol";
import {UnderwriterModuleBase} from "contracts/underwriters/UnderwriterModuleBase.sol";
import {InvoiceFactoringModule} from "contracts/InvoiceFactoringModule.sol";
import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";

/// @notice A factorer that is a contract (a smart wallet): creates an invoice to itself and has
///         it funded in one transaction.
contract OneTransactionFactorer {
    function createAndFund(
        CreditMockInvoiceProvider provider,
        InvoiceFactoringModule module,
        address debtor,
        address token,
        uint256 amount,
        uint256 dueDate,
        uint16 factorerUpfrontBps,
        bytes calldata underwriterData
    ) external returns (uint256 id, uint256 net) {
        id = provider.createInvoice(address(this), debtor, token, amount, dueDate, 30 days);
        provider.setApprovalForAll(address(module), true);
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = IInvoiceFactoringModule.FundInvoiceParams({
            invoiceId: id,
            factorerUpfrontBps: factorerUpfrontBps,
            receiverAddressIndex: 0,
            underwriterData: underwriterData
        });
        net = module.fundInvoices(p, new address[](1))[0];
    }
}

/// @notice The two modules paired with the real `InvoiceFactoringModule`: an invoice is created
///         and funded with no transaction from anyone but the factorer.
contract TestUnderwriterModulesWithCredit is CreditModuleBase {
    uint16 internal constant ADVANCE = 8_000;
    uint256 internal constant AMOUNT = 10_000e6;

    UnderwriterMockPermissions internal permissions;
    UnderwriterModuleBase internal base;
    SignedApprovalsUnderwriter internal signed;
    uint256 internal signerPk = 0x5167E2;

    function setUp() public override {
        super.setUp();
        permissions = new UnderwriterMockPermissions();
        permissions.allow(factorer);
        base = new UnderwriterModuleBase(address(module), address(permissions), ADVANCE);
        vm.prank(owner);
        base.setFactorerSpread(factorer, SPREAD_BPS);
        signed = new SignedApprovalsUnderwriter(address(module), address(permissions), 10_000, vm.addr(signerPk));
    }

    function _use(address underwriterModule) internal {
        vm.prank(owner);
        module.setUnderwriterModule(underwriterModule);
    }

    function _fundWith(uint256 id, bytes memory data) internal returns (uint256) {
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = IInvoiceFactoringModule.FundInvoiceParams({
            invoiceId: id, factorerUpfrontBps: ADVANCE, receiverAddressIndex: 0, underwriterData: data
        });
        uint256[] memory nets = module.fundInvoices(p, new address[](1));
        return nets.length > 0 ? nets[0] : 0; // empty under vm.expectRevert
    }

    function _assertFunded(uint256 id, uint16 spread) internal view {
        assertEq(provider.ownerOf(id), address(module), "the module holds the claim");
        IInvoiceFactoringModule.InvoiceApproval memory a = _approval(id);
        assertTrue(a.approved, "funded");
        assertEq(a.feeParams.upfrontBps, ADVANCE, "upfrontBps from the underwriter module");
        assertEq(a.feeParams.spreadBps, spread, "spreadBps from the underwriter module");
        assertEq(a.feeParams.targetYieldBps, RATE_BPS, "INV-24: the rate is the rate model's");
    }

    // ---- the base module ----

    function test_base_createAndFund_onlyTheFactorerActs() public {
        _use(address(base));
        vm.startPrank(factorer);
        uint256 id = provider.createInvoice(factorer, debtor, address(asset), AMOUNT, block.timestamp + 30 days, GRACE);
        uint256 net = _fundWith(id, "");
        vm.stopPrank();
        assertGt(net, 0);
        _assertFunded(id, SPREAD_BPS);
    }

    function test_base_oneTransaction_contractFactorer() public {
        _use(address(base));
        OneTransactionFactorer wallet = new OneTransactionFactorer();
        permissions.allow(address(wallet));
        (uint256 id, uint256 net) = wallet.createAndFund(
            provider, module, debtor, address(asset), AMOUNT, block.timestamp + 30 days, ADVANCE, ""
        );
        assertGt(net, 0);
        assertEq(asset.balanceOf(address(wallet)), net, "the advance reached the factorer");
        assertEq(provider.ownerOf(id), address(module));
    }

    function test_base_limitRefusesTheFunding() public {
        _use(address(base));
        vm.prank(owner);
        base.setMaxTimeToDueDate(10 days);
        uint256 id = _createInvoice(AMOUNT, 30);
        provider.initializeInvoice(id);
        (bool allowed,, bytes memory refusal) = module.previewUnderwriteById(id, factorer, address(0), ADVANCE, "");
        assertFalse(allowed);
        bytes memory err = abi.encodeWithSelector(
            UnderwriterModuleBase.DueDateTooFar.selector, block.timestamp + 30 days, block.timestamp + 10 days
        );
        assertEq(refusal, err);
        vm.expectRevert(err);
        vm.prank(factorer);
        _fundWith(id, "");
    }

    function test_base_previewByIdAgreesWithFunding() public {
        _use(address(base));
        uint256 id = _createInvoice(AMOUNT, 30);
        provider.initializeInvoice(id);
        (bool allowed, IUnderwriterModule.Terms memory t,) =
            module.previewUnderwriteById(id, factorer, address(0), ADVANCE, "");
        assertTrue(allowed);
        assertEq(t.upfrontBps, ADVANCE);
        assertEq(t.spreadBps, SPREAD_BPS);
        vm.prank(factorer);
        _fundWith(id, "");
        _assertFunded(id, SPREAD_BPS);
    }

    // ---- signed approvals ----

    function _signedApproval(address creditor, uint256 dueDate, uint256 nonce)
        internal
        view
        returns (SignedApprovalsUnderwriter.Approval memory a)
    {
        a.creditor = creditor;
        a.debtor = debtor;
        a.token = address(asset);
        a.amount = AMOUNT;
        a.dueDate = dueDate;
        a.impairmentGracePeriod = GRACE;
        a.maxAdvanceBps = ADVANCE;
        a.spreadBps = 450;
        a.expiry = block.timestamp + 1 hours;
        a.nonce = nonce;
    }

    function _signed(SignedApprovalsUnderwriter.Approval memory a) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(signerPk, signed.approvalDigest(a));
        return abi.encode(a, abi.encodePacked(r, s, v));
    }

    function test_signed_signBeforeTheInvoiceExists_thenCreateAndFund() public {
        _use(address(signed));
        uint256 dueDate = block.timestamp + 30 days;
        bytes memory data = _signed(_signedApproval(factorer, dueDate, 1));

        // the preview answers for the invoice before it exists (id 0)
        IUnderwriterModule.Request memory r;
        r.factorer = factorer;
        r.receiver = factorer;
        r.factorerUpfrontBps = ADVANCE;
        r.invoice.principalToken = address(asset);
        r.invoice.interestToken = address(asset);
        r.invoice.principalAmount = AMOUNT;
        r.invoice.dueDate = dueDate;
        r.invoice.impairmentGracePeriod = GRACE;
        r.invoice.creditor = factorer;
        r.invoice.debtor = debtor;
        (bool allowed, IUnderwriterModule.Terms memory t,) = signed.previewUnderwrite(r, data);
        assertTrue(allowed);
        assertEq(t.spreadBps, 450);
        assertEq(module.invoiceRefusal(r.invoice).length, 0);

        vm.startPrank(factorer);
        uint256 id = provider.createInvoice(factorer, debtor, address(asset), AMOUNT, dueDate, GRACE);
        uint256 net = _fundWith(id, data);
        vm.stopPrank();
        assertGt(net, 0);
        _assertFunded(id, 450);

        // used once: a second identical invoice needs another approval
        vm.startPrank(factorer);
        uint256 id2 = provider.createInvoice(factorer, debtor, address(asset), AMOUNT, dueDate, GRACE);
        vm.expectRevert(
            abi.encodeWithSelector(
                SignedApprovalsUnderwriter.ApprovalAlreadyUsed.selector,
                signed.approvalDigest(_signedApproval(factorer, dueDate, 1))
            )
        );
        _fundWith(id2, data);
        _fundWith(id2, _signed(_signedApproval(factorer, dueDate, 2)));
        vm.stopPrank();
        _assertFunded(id2, 450);
    }

    function test_signed_oneTransaction_contractFactorer() public {
        _use(address(signed));
        OneTransactionFactorer wallet = new OneTransactionFactorer();
        permissions.allow(address(wallet));
        uint256 dueDate = block.timestamp + 30 days;
        bytes memory data = _signed(_signedApproval(address(wallet), dueDate, 7));
        (uint256 id, uint256 net) =
            wallet.createAndFund(provider, module, debtor, address(asset), AMOUNT, dueDate, ADVANCE, data);
        assertGt(net, 0);
        assertEq(provider.ownerOf(id), address(module));
    }

    /// @dev A failure after `underwrite` reverts the mark: the approval stays usable.
    function test_signed_failedFundingDoesNotUseTheApproval() public {
        _use(address(signed));
        uint256 dueDate = block.timestamp + 30 days;
        SignedApprovalsUnderwriter.Approval memory a = _signedApproval(factorer, dueDate, 3);
        bytes memory data = _signed(a);
        vm.prank(factorer);
        uint256 id = provider.createInvoice(factorer, debtor, address(asset), AMOUNT, dueDate, GRACE);
        // the factorer has not let the module take the claim
        vm.prank(factorer);
        provider.setApprovalForAll(address(module), false);
        vm.prank(factorer);
        vm.expectRevert();
        _fundWith(id, data);
        assertFalse(signed.approvalUsed(signed.approvalDigest(a)));
        vm.prank(factorer);
        provider.setApprovalForAll(address(module), true);
        vm.prank(factorer);
        _fundWith(id, data);
        assertTrue(signed.approvalUsed(signed.approvalDigest(a)));
    }

    function test_signed_mismatchRefusesTheFunding() public {
        _use(address(signed));
        uint256 dueDate = block.timestamp + 30 days;
        bytes memory data = _signed(_signedApproval(factorer, dueDate, 1));
        vm.startPrank(factorer);
        uint256 id = provider.createInvoice(factorer, debtor, address(asset), AMOUNT + 1, dueDate, GRACE);
        vm.expectRevert(SignedApprovalsUnderwriter.ApprovalMismatch.selector);
        _fundWith(id, data);
        vm.stopPrank();
    }

    /// The creditor sets the impairment grace period when creating the invoice. An approval signed
    /// before the invoice exists covers it, so the creditor cannot create the invoice approved
    /// with a longer one, which would keep the insurer from impairing it.
    function test_signed_anotherGracePeriodRefusesTheFunding() public {
        _use(address(signed));
        uint256 dueDate = block.timestamp + 30 days;
        bytes memory data = _signed(_signedApproval(factorer, dueDate, 1));
        vm.startPrank(factorer);
        uint256 id = provider.createInvoice(factorer, debtor, address(asset), AMOUNT, dueDate, 3650 days);
        vm.expectRevert(SignedApprovalsUnderwriter.ApprovalMismatch.selector);
        _fundWith(id, data);
        vm.stopPrank();
    }
}
