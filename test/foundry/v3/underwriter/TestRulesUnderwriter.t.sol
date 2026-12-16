// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {UnderwriterLimitsSuite} from "./UnderwriterLimitsSuite.sol";
import {RulesSetup} from "./UnderwriterLimitsTestBase.sol";
import {RulesUnderwriter} from "contracts/underwriters/RulesUnderwriter.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";

/// @notice `RulesUnderwriter`: the limits suite, and the owner-set advance rate.
contract TestRulesUnderwriter is RulesSetup, UnderwriterLimitsSuite {
    event AdvanceRateChanged(uint16 advanceRateBps);

    function test_constructor_zeroCreditModule() public override {
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new RulesUnderwriter(address(0), address(permissions), ADVANCE, SPREAD);
    }

    function test_constructor_setsTerms() public view {
        assertEq(rules.advanceRateBps(), ADVANCE);
        assertEq(rules.defaultSpreadBps(), SPREAD);
    }

    function test_constructor_advanceRateOutOfBounds() public {
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("advanceRateBps"), 0, 1, 10_000)
        );
        new RulesUnderwriter(address(credit), address(permissions), 0, SPREAD);
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("advanceRateBps"), 10_001, 1, 10_000)
        );
        new RulesUnderwriter(address(credit), address(permissions), 10_001, SPREAD);
    }

    function test_constructor_noPermissions() public {
        RulesUnderwriter m = new RulesUnderwriter(address(credit), address(0), ADVANCE, 0);
        assertEq(address(m.factoringPermissions()), address(0));
    }

    function test_setAdvanceRate() public {
        vm.expectEmit(address(rules));
        emit AdvanceRateChanged(9500);
        _asOwner();
        rules.setAdvanceRate(9500);
        _assertAccepted(_bobRequest(), 9500, SPREAD);

        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("advanceRateBps"), 0, 1, 10_000)
        );
        _asOwner();
        rules.setAdvanceRate(0);
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("advanceRateBps"), 10_001, 1, 10_000)
        );
        _asOwner();
        rules.setAdvanceRate(10_001);

        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, charlie, PoolRoles.OWNER));
        vm.prank(charlie);
        rules.setAdvanceRate(5000);
    }

    /// @dev `data` is not read, and nothing is used up: the credit module funds an invoice once.
    function test_dataIgnored_nothingUsedUp() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        IUnderwriterModule.Terms memory a = credit.underwrite(r, "");
        IUnderwriterModule.Terms memory b = credit.underwrite(r, hex"deadbeef");
        assertEq(keccak256(abi.encode(a)), keccak256(abi.encode(b)));
        assertEq(a.upfrontBps, ADVANCE);
        assertEq(a.spreadBps, SPREAD);
        assertEq(a.initialInvoiceValueOverride, 0);
    }

    /// @dev The preview answers for an invoice not created yet (id 0) as for one that exists.
    function test_preview_invoiceNotCreatedYet() public view {
        IUnderwriterModule.Request memory r = _bobRequest();
        r.invoiceId = 0;
        (bool allowed, IUnderwriterModule.Terms memory t,) = rules.previewUnderwrite(r, "");
        assertTrue(allowed);
        assertEq(t.upfrontBps, ADVANCE);
    }

    /// @dev INV-29 by fuzz over the advance rate and the invoice's details too.
    function testFuzz_INV_29_rules_terms(uint16 advance, uint16 maxAdvance, uint256 amount, uint256 dueDate, bytes calldata data)
        public
    {
        advance = uint16(bound(advance, 1, 10_000));
        _asOwner();
        rules.setAdvanceRate(advance);
        _asOwner();
        rules.setMaxAdvanceRate(uint16(bound(maxAdvance, 0, 10_000)));
        IUnderwriterModule.Request memory r = _bobRequest();
        r.invoice.principalAmount = amount;
        r.invoice.dueDate = dueDate;
        _assertPreviewIsUnderwrite(r, data);
    }
}
