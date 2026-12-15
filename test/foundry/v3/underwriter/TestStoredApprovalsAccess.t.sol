// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {UnderwriterTestBase} from "./UnderwriterTestBase.sol";
import {StoredApprovalsUnderwriter, UnderwriterRoles} from "contracts/underwriters/StoredApprovalsUnderwriter.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {UnderwriterMockPermissions, UnderwriterMockCreditModule} from "./mocks/UnderwriterMocks.sol";

/// @notice Construction, owner settings and the write-off request.
contract TestStoredApprovalsAccess is UnderwriterTestBase {
    // ------------------------------------------------------------------
    // Construction
    // ------------------------------------------------------------------

    function test_constructor_setsWiring() public view {
        assertEq(module.creditModule(), address(credit));
        assertEq(module.underwriter(), underwriter);
        assertEq(address(module.factoringPermissions()), address(permissions));
        assertEq(module.owner(), poolOwner);
    }

    function test_constructor_zeroAddresses_revert() public {
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new StoredApprovalsUnderwriter(address(0), underwriter, address(permissions));
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new StoredApprovalsUnderwriter(address(credit), address(0), address(permissions));
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new StoredApprovalsUnderwriter(address(credit), underwriter, address(0));
    }

    /// @dev The credit module may be deployed after this module: nothing is read from it at construction.
    function test_constructor_readsNothingFromCreditModule() public {
        address notYetDeployed = makeAddr("futureCreditModule");
        StoredApprovalsUnderwriter m = new StoredApprovalsUnderwriter(notYetDeployed, underwriter, address(permissions));
        assertEq(m.creditModule(), notYetDeployed);
    }

    // ------------------------------------------------------------------
    // Owner settings
    // ------------------------------------------------------------------

    function _expectNotOwner(address caller) internal {
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, caller, PoolRoles.OWNER));
    }

    /// @dev V2.2 testSetApprovalDurationOnlyCalledByOwner, with the other owner-only setters.
    function test_ownerSetters_refuseEveryoneElse() public {
        address[5] memory others = [underwriter, bob, address(credit), address(pool), address(settings)];
        for (uint256 i; i < others.length; i++) {
            _expectNotOwner(others[i]);
            module.setApprovalDuration(10);
            _expectNotOwner(others[i]);
            module.setFactoringPermissions(address(permissions));
            _expectNotOwner(others[i]);
            module.setUnderwriter(bob);
        }
    }

    function testFuzz_ownerSetters_refuseNonOwner(address caller) public {
        vm.assume(caller != poolOwner);
        _expectNotOwner(caller);
        module.setApprovalDuration(10);
        _expectNotOwner(caller);
        module.setFactoringPermissions(address(permissions));
        _expectNotOwner(caller);
        module.setUnderwriter(bob);
    }

    function test_setApprovalDuration_ownerSetsAndEmits() public {
        vm.expectEmit(false, false, false, true, address(module));
        emit ApprovalDurationChanged(2 days);
        vm.prank(poolOwner);
        module.setApprovalDuration(2 days);
        assertEq(module.approvalDuration(), 2 days);
    }

    function test_setFactoringPermissions_ownerSetsAndEmits() public {
        UnderwriterMockPermissions other = new UnderwriterMockPermissions();
        vm.expectEmit(false, false, false, true, address(module));
        emit FactoringPermissionsChanged(address(other));
        vm.prank(poolOwner);
        module.setFactoringPermissions(address(other));
        assertEq(address(module.factoringPermissions()), address(other));

        // bob is not on the new list: his approved invoice is refused
        _createInvoice(1);
        _approveAsUnderwriter(1);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedFactoring(address)", bob));
        _underwrite(_bobRequest(1));
    }

    function test_setFactoringPermissions_zero_reverts() public {
        vm.prank(poolOwner);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        module.setFactoringPermissions(address(0));
    }

    function test_setUnderwriter_ownerSetsAndEmits() public {
        address next = makeAddr("nextUnderwriter");
        vm.expectEmit(true, true, false, true, address(module));
        emit UnderwriterChanged(underwriter, next);
        vm.prank(poolOwner);
        module.setUnderwriter(next);
        assertEq(module.underwriter(), next);

        _createInvoice(1);
        vm.prank(underwriter);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, underwriter, UnderwriterRoles.UNDERWRITER));
        _approveInvoice(1, spreadBps, upfrontBps, 0);
        vm.prank(next);
        _approveInvoice(1, spreadBps, upfrontBps, 0);
    }

    function test_setUnderwriter_keepsStoredApprovals() public {
        _createInvoice(1);
        _approveAsUnderwriter(1);
        vm.prank(poolOwner);
        module.setUnderwriter(makeAddr("nextUnderwriter"));
        _underwrite(_bobRequest(1));
    }

    function test_setUnderwriter_zero_reverts() public {
        vm.prank(poolOwner);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        module.setUnderwriter(address(0));
    }

    /// @dev The owner is the pool owner, read from the pool's settings at each call.
    function test_owner_followsPoolSettings() public {
        address newOwner = makeAddr("newOwner");
        settings.setOwner(newOwner);
        assertEq(module.owner(), newOwner);
        _expectNotOwner(poolOwner);
        module.setApprovalDuration(1);
        vm.prank(newOwner);
        module.setApprovalDuration(1);
    }

    // ------------------------------------------------------------------
    // Write-off
    // ------------------------------------------------------------------

    function test_writeOff_underwriterForwardsToCreditModule() public {
        vm.prank(underwriter);
        module.writeOffInvoice(7);
        assertEq(credit.writeOffCount(), 1);
        assertEq(credit.lastWrittenOff(), 7);
        assertEq(credit.lastWriteOffCaller(), address(module), "the credit module sees the underwriter module");
    }

    function test_writeOff_refusesEveryoneElse() public {
        address[4] memory others = [poolOwner, bob, address(credit), address(this)];
        for (uint256 i; i < others.length; i++) {
            vm.prank(others[i]);
            vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, others[i], UnderwriterRoles.UNDERWRITER));
            module.writeOffInvoice(7);
        }
        assertEq(credit.writeOffCount(), 0);
    }

    function test_writeOff_creditModuleRevertReachesCaller() public {
        credit.setRevertWriteOff(true);
        vm.prank(underwriter);
        vm.expectRevert(abi.encodeWithSelector(UnderwriterMockCreditModule.MockWriteOffRefused.selector, 7));
        module.writeOffInvoice(7);
    }
}
