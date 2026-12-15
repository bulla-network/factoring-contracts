// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {CreditModuleBase} from "./CreditModuleBase.sol";

/// @notice The lens's previews are what the module then does: both compute with `InvoiceMath` and
///         `FeeCalculations`, so a preview and the call it previews cannot disagree.
contract TestInvoiceLens is CreditModuleBase {
    function testFuzz_previewUnfactor_isWhatUnfactoringMoves(uint256 amount, uint16 upfrontBps, uint256 waitDays, uint256 paidBps)
        public
    {
        amount = bound(amount, 1_000e6, 100_000e6);
        upfrontBps = uint16(bound(upfrontBps, 1_000, 10_000));
        waitDays = bound(waitDays, 0, 120);
        paidBps = bound(paidBps, 0, 9_999);
        uint256 id = _createApproveFund(amount, 30, upfrontBps);
        if (paidBps != 0) {
            vm.prank(debtor);
            provider.pay(id, amount * paidBps / 10_000);
        }
        vm.warp(block.timestamp + waitDays * 1 days);

        int256 owed = lens.previewUnfactor(address(module), id);
        uint256 before = asset.balanceOf(factorer);
        vm.prank(factorer);
        module.unfactorInvoice(id);
        assertEq(int256(before) - int256(asset.balanceOf(factorer)), owed, "the creditor pays, or is refunded, the preview");
    }

    function testFuzz_previewImpair_isWhatImpairingPulls(uint256 amount, uint16 upfrontBps, uint256 paidBps) public {
        amount = bound(amount, 1_000e6, 100_000e6);
        upfrontBps = uint16(bound(upfrontBps, 1_000, 10_000));
        paidBps = bound(paidBps, 0, 9_999);
        uint256 id = _createApproveFund(amount, 30, upfrontBps);
        uint256 paid = amount * paidBps / 10_000;
        if (paid != 0) {
            vm.prank(debtor);
            provider.pay(id, paid);
        }
        vm.warp(block.timestamp + 30 days + GRACE + 1);

        (uint256 outstanding, uint256 payout,, uint256 outOfPocket, uint256 currentPaid,) = lens.previewImpair(address(module), id);
        assertEq(outstanding, amount - paid);
        assertEq(currentPaid, paid);
        assertEq(outOfPocket, payout, "the whole payout comes from the insurer's wallet");
        uint256 before = asset.balanceOf(insurer);
        vm.prank(insurer);
        module.impairInvoice(id);
        assertEq(before - asset.balanceOf(insurer), payout, "the insurer pays the preview");
        (, uint256 purchasePrice, uint256 paidAtImpairment,) = module.impairmentInfo(id);
        assertEq(purchasePrice, payout);
        assertEq(paidAtImpairment, currentPaid);
    }

    function test_viewPoolStatus_pages() public {
        (uint256[] memory impaired, bool hasMore) = lens.viewPoolStatus(address(module), 0, 10);
        assertEq(impaired.length, 0, "no active invoice");
        assertFalse(hasMore);

        uint256 a = _createApproveFund(10_000e6, 30, 8_000);
        _createApproveFund(10_000e6, 90, 8_000); // not past its date below
        uint256 c = _createApproveFund(10_000e6, 30, 8_000);
        vm.warp(block.timestamp + 30 days + GRACE + 1);

        (impaired, hasMore) = lens.viewPoolStatus(address(module), 0, 2);
        assertEq(impaired.length, 1);
        assertEq(impaired[0], a);
        assertTrue(hasMore);
        (impaired, hasMore) = lens.viewPoolStatus(address(module), 2, 2);
        assertEq(impaired.length, 1);
        assertEq(impaired[0], c);
        assertFalse(hasMore);
        (impaired, hasMore) = lens.viewPoolStatus(address(module), 5, 2);
        assertEq(impaired.length, 0, "an offset past the end: an empty page");
        assertFalse(hasMore);
        (impaired, hasMore) = lens.viewPoolStatus(address(module), 0, type(uint256).max);
        assertEq(impaired.length, 2, "the limit is capped, not overflowed");
    }

    function test_previewUnfactor_paidInvoice_revertsAsUnfactoringDoes() public {
        uint256 id = _createInvoice(10_000e6, 30);
        _approve(id, 8_000);
        _fund(id, 8_000);
        // paid with no callback run: the invoice is still ACTIVE in the module
        vm.mockCall(address(module), abi.encodeWithSelector(module.reconcileSingleInvoice.selector), "");
        _payInFull(id);
        vm.clearMockedCalls();
        vm.expectRevert(IInvoiceFactoringModule.InvoiceAlreadyPaid.selector);
        lens.previewUnfactor(address(module), id);
        vm.prank(factorer);
        vm.expectRevert(IInvoiceFactoringModule.InvoiceAlreadyPaid.selector);
        module.unfactorInvoice(id);
    }
}
