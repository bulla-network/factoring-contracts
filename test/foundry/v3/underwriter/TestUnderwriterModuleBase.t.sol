// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {UnderwriterModuleBaseSuite} from "./UnderwriterModuleBaseSuite.sol";
import {BaseSetup} from "./UnderwriterModuleBaseTestBase.sol";
import {UnderwriterModuleBase} from "contracts/underwriters/UnderwriterModuleBase.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IV3Errors} from "contracts/interfaces/IV3Errors.sol";

/// @notice `UnderwriterModuleBase` used as it is: the suite, and its construction and terms.
contract TestUnderwriterModuleBase is BaseSetup, UnderwriterModuleBaseSuite {
    function test_constructor_zeroCreditModule() public override {
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new UnderwriterModuleBase(address(0), address(permissions), ADVANCE);
    }

    function test_constructor_maxUpfrontOutOfBounds() public {
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("maxUpfrontBps"), 0, 1, 10_000)
        );
        new UnderwriterModuleBase(address(credit), address(permissions), 0);
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("maxUpfrontBps"), 10_001, 1, 10_000)
        );
        new UnderwriterModuleBase(address(credit), address(permissions), 10_001);
    }

    function test_constructor_noPermissions() public {
        UnderwriterModuleBase m = new UnderwriterModuleBase(address(credit), address(0), ADVANCE);
        assertEq(address(m.factoringPermissions()), address(0));
        assertEq(m.maxUpfrontBps(), ADVANCE);
    }

    /// @dev The terms are `maxUpfrontBps` and the factorer's spread; `data` is not read and
    ///      nothing is used up.
    function test_terms_dataIgnored_nothingUsedUp() public {
        _asOwner();
        lim.setFactorerSpread(bob, SPREAD);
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
        (bool allowed, IUnderwriterModule.Terms memory t,) = lim.previewUnderwrite(r, "");
        assertTrue(allowed);
        assertEq(t.upfrontBps, ADVANCE);
    }

    /// @dev INV-29 by fuzz over the upfront and the invoice's details.
    function testFuzz_INV_29_base_terms(uint16 maxUpfront, uint256 amount, uint256 dueDate, bytes calldata data)
        public
    {
        _asOwner();
        lim.setMaxUpfrontBps(uint16(bound(maxUpfront, 1, 10_000)));
        IUnderwriterModule.Request memory r = _bobRequest();
        r.invoice.principalAmount = amount;
        r.invoice.dueDate = dueDate;
        _assertPreviewIsUnderwrite(r, data);
    }
}
