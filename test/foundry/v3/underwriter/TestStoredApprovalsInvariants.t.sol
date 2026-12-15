// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {UnderwriterTestBase} from "./UnderwriterTestBase.sol";
import {StoredApprovalsUnderwriter} from "contracts/underwriters/StoredApprovalsUnderwriter.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";

/// @notice One test per invariant of docs/v3/invariants.md this module answers for, named after its id.
contract TestStoredApprovalsInvariants is UnderwriterTestBase {
    /// @notice INV-14: approvals are stored by the underwriter module, ahead of funding, and the
    ///         rules on who the factorer and the receiver are (the V2.2 `factoringPermissions`)
    ///         are its rules: it holds them and applies them in `underwrite`.
    function test_INV_14_approvalsAndFactoringPermissionsAreTheUnderwriterModules() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        assertTrue(module.approvals(1).approved, "the approval is stored here");
        assertEq(address(module.factoringPermissions()), address(permissions));

        // the same approved invoice is refused or accepted by this module's permission rules alone
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedReceiverAddress(address)", charlie));
        _underwrite(_request(1, bob, charlie, upfrontBps));
        permissions.revoke(bob);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedFactoring(address)", bob));
        _underwrite(_bobRequest(1));
        permissions.allow(bob);
        IUnderwriterModule.Terms memory t = _underwrite(_request(1, bob, dave, upfrontBps));
        _assertTerms(t, upfrontBps, spreadBps, INVOICE_AMOUNT);
    }

    /// @notice INV-24: no call takes a rate. An approval carries the advance rate, the spread and
    ///         the value only, and the terms returned carry no interest rate.
    function test_INV_24_approvalCarriesNoRate() public {
        // approveInvoices((invoiceId, spreadBps, upfrontBps, initialInvoiceValueOverride)[]): no targetYieldBps
        assertEq(
            StoredApprovalsUnderwriter.approveInvoices.selector,
            bytes4(keccak256("approveInvoices((uint256,uint16,uint16,uint256)[])"))
        );
        assertTrue(
            StoredApprovalsUnderwriter.approveInvoices.selector
                != bytes4(keccak256("approveInvoices((uint256,uint16,uint16,uint16,uint256)[])")),
            "not the V2.2 signature with the rate"
        );

        _createInvoice(1);
        vm.prank(underwriter);
        _approveInvoice(1, 321, 7000, 0);
        IUnderwriterModule.Terms memory t = _underwrite(_request(1, bob, bob, 7000));
        // Terms is (upfrontBps, spreadBps, initialInvoiceValueOverride): the spread is the only
        // pricing term the module returns, on top of the rate model's quote.
        assertEq(abi.encode(t).length, 3 * 32);
        _assertTerms(t, 7000, 321, INVOICE_AMOUNT);
    }

    /// @notice INV-28: the terms come from `underwrite`, called once per funding with the invoice
    ///         as given; a refusal reverts; an approval funds one invoice once.
    function test_INV_28_underwriteDecidesOnTheInvoiceAsGivenAndOnce() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        IUnderwriterModule.Request memory req = _bobRequest(1);

        // the module judges `request.invoice`, not the adapter: a request whose invoice shows a
        // different creditor is refused even though the adapter still shows bob
        IUnderwriterModule.Request memory changed = _copy(req);
        changed.invoice.creditor = alice;
        vm.expectRevert(abi.encodeWithSignature("InvoiceCreditorChanged()"));
        _underwrite(changed);

        // and the adapter is not called by `underwrite`
        vm.expectCall(address(adapter), bytes(""), 0);
        IUnderwriterModule.Terms memory t = _underwrite(req);
        _assertTerms(t, upfrontBps, spreadBps, INVOICE_AMOUNT);

        // used up: a second funding of the same approval is refused
        vm.expectRevert(abi.encodeWithSignature("InvoiceNotApproved()"));
        _underwrite(req);
    }

    /// @notice INV-29: the module serves one credit module, accepts `underwrite` only from it,
    ///         and its preview returns `allowed` with given terms exactly when `underwrite` would,
    ///         judging the invoice as given (so also for an invoice that does not exist yet). Both
    ///         cover its own rules only: the checks of INV-14 are the invoice module's.
    function test_INV_29_servesOneCreditModuleAndPreviewMatchesUnderwrite() public {
        assertEq(module.creditModule(), address(credit));

        _createInvoice(1);
        _approveAsUnderwriter(1);
        IUnderwriterModule.Request memory req = _bobRequest(1);

        vm.prank(poolOwner);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, poolOwner, PoolRoles.CREDIT_MODULE));
        module.underwrite(req, "");

        // refused: preview and call agree on the error data
        IUnderwriterModule.Request memory bad = _copy(req);
        bad.receiver = charlie;
        (bool allowed,, bytes memory refusal) = module.previewUnderwrite(bad, "");
        assertFalse(allowed);
        vm.expectRevert(refusal);
        _underwrite(bad);

        // allowed: preview and call agree on the terms
        IUnderwriterModule.Terms memory pt;
        (allowed, pt,) = module.previewUnderwrite(req, "");
        assertTrue(allowed);
        IUnderwriterModule.Terms memory t = _underwrite(req);
        assertEq(abi.encode(t), abi.encode(pt));

        // an invoice that does not exist at the adapter: answered without reverting
        IUnderwriterModule.Request memory unknown = _copy(req);
        unknown.invoiceId = 999;
        (allowed,, refusal) = module.previewUnderwrite(unknown, "");
        assertFalse(allowed);
        assertEq(refusal, abi.encodeWithSignature("InvoiceNotApproved()"));
    }

    /// @notice ACL-11: the module belongs to one credit module, holds no asset and no allowance
    ///         of the pool, and has no role elsewhere. Its code makes no ERC-20 transfer or
    ///         approval, and its only state-changing outside call is the write-off it forwards to
    ///         its own credit module.
    function test_ACL_11_belongsToOneCreditModuleAndMovesNoAsset() public {
        assertEq(module.creditModule(), address(credit));

        bytes memory code = address(module).code;
        assertFalse(_containsPush4(code, 0xa9059cbb), "no transfer(address,uint256)");
        assertFalse(_containsPush4(code, 0x23b872dd), "no transferFrom(address,address,uint256)");
        assertFalse(_containsPush4(code, 0x095ea7b3), "no approve(address,uint256)");

        // the write-off goes to the credit module it serves, and nowhere else
        vm.prank(underwriter);
        module.writeOffInvoice(3);
        assertEq(credit.lastWrittenOff(), 3);
        assertEq(credit.lastWriteOffCaller(), address(module));
    }

    function _copy(IUnderwriterModule.Request memory req) internal pure returns (IUnderwriterModule.Request memory) {
        return abi.decode(abi.encode(req), (IUnderwriterModule.Request));
    }

    /// @dev True when `code` holds `PUSH4 selector`.
    function _containsPush4(bytes memory code, bytes4 selector) internal pure returns (bool) {
        for (uint256 i; i + 4 < code.length; i++) {
            if (
                code[i] == 0x63 && code[i + 1] == selector[0] && code[i + 2] == selector[1]
                    && code[i + 3] == selector[2] && code[i + 4] == selector[3]
            ) return true;
        }
        return false;
    }
}
