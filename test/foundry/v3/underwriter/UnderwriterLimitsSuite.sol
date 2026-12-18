// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {UnderwriterLimitsTestBase} from "./UnderwriterLimitsTestBase.sol";
import {UnderwriterLimits} from "contracts/underwriters/UnderwriterLimits.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";

/// @notice The limits of `UnderwriterLimits`, each on and off, its access rules and INV-29, run
///         against each module built on it (`TestRulesUnderwriter`, `TestSignedApprovalsUnderwriter`).
abstract contract UnderwriterLimitsSuite is UnderwriterLimitsTestBase {
    event FactoringPermissionsChanged(address newAddress);
    event MaxAdvanceRateChanged(uint16 maxAdvanceRateBps);
    event MaxTimeToDueDateChanged(uint256 maxTimeToDueDate);
    event RequireDebtorAcceptanceChanged(bool required);
    event RequireTitleAssetEscrowChanged(bool required);
    event DefaultSpreadChanged(uint16 spreadBps);
    event FactorerSpreadChanged(address indexed factorer, bool isSet, uint16 spreadBps);

    function _floor() internal view returns (uint16) {
        return _expectedSpread(lim.spreadOf(bob));
    }

    // ---- with every limit off, the module's own terms ----

    function test_limits_defaults() public view {
        assertEq(lim.creditModule(), address(credit));
        assertEq(lim.owner(), poolOwner);
        assertEq(address(lim.factoringPermissions()), address(permissions));
        assertEq(lim.maxAdvanceRateBps(), 0);
        assertEq(lim.maxTimeToDueDate(), 0);
        assertFalse(lim.requireDebtorAcceptance());
        assertFalse(lim.requireTitleAssetEscrow());
    }

    function test_limits_acceptsAGoodRequest() public {
        _assertAccepted(_bobRequest(), ADVANCE, _floor());
    }

    // ---- factoring permissions ----

    function test_permissions_on_refusesFactorer() public {
        permissions.revoke(bob);
        _assertRefused(_bobRequest(), abi.encodeWithSelector(UnderwriterLimits.UnauthorizedFactoring.selector, bob));
        _assertRefused(
            _request(charlie, charlie), abi.encodeWithSelector(UnderwriterLimits.UnauthorizedFactoring.selector, charlie)
        );
    }

    function test_permissions_on_refusesReceiver() public {
        _assertRefused(
            _request(bob, charlie),
            abi.encodeWithSelector(UnderwriterLimits.UnauthorizedReceiverAddress.selector, charlie)
        );
        _assertAccepted(_request(bob, dave), ADVANCE, _floor());
    }

    function test_permissions_off() public {
        vm.expectEmit(address(lim));
        emit FactoringPermissionsChanged(address(0));
        _asOwner();
        lim.setFactoringPermissions(address(0));
        _assertAccepted(_request(charlie, charlie), ADVANCE, _expectedSpread(lim.spreadOf(charlie)));
        _assertAccepted(_request(bob, charlie), ADVANCE, _floor());
    }

    // ---- maximum advance rate ----

    function test_maxAdvanceRate_on_capsTheTerms() public {
        vm.expectEmit(address(lim));
        emit MaxAdvanceRateChanged(6000);
        _asOwner();
        lim.setMaxAdvanceRate(6000);
        IUnderwriterModule.Request memory r = _bobRequest();
        r.factorerUpfrontBps = 6000;
        _assertAccepted(r, 6000, _floor());
    }

    function test_maxAdvanceRate_aboveTheTerms_noEffect() public {
        _asOwner();
        lim.setMaxAdvanceRate(9000);
        _assertAccepted(_bobRequest(), ADVANCE, _floor());
    }

    function test_maxAdvanceRate_off() public {
        _asOwner();
        lim.setMaxAdvanceRate(6000);
        _asOwner();
        lim.setMaxAdvanceRate(0);
        _assertAccepted(_bobRequest(), ADVANCE, _floor());
    }

    function test_maxAdvanceRate_outOfBounds() public {
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("maxAdvanceRateBps"), 10_001, 0, 10_000)
        );
        _asOwner();
        lim.setMaxAdvanceRate(10_001);
    }

    // ---- maximum time to the due date ----

    function test_maxTimeToDueDate_on() public {
        vm.expectEmit(address(lim));
        emit MaxTimeToDueDateChanged(10 days);
        _asOwner();
        lim.setMaxTimeToDueDate(10 days);
        _assertRefused(
            _bobRequest(),
            abi.encodeWithSelector(UnderwriterLimits.DueDateTooFar.selector, dueBy, block.timestamp + 10 days)
        );
        // the bound is inclusive
        _asOwner();
        lim.setMaxTimeToDueDate(30 days);
        _assertAccepted(_bobRequest(), ADVANCE, _floor());
        // it counts from the funding: later, the same invoice is closer to its due date
        _asOwner();
        lim.setMaxTimeToDueDate(10 days);
        vm.warp(dueBy - 10 days);
        _assertAccepted(_bobRequest(), ADVANCE, _floor());
    }

    function test_maxTimeToDueDate_off() public {
        _asOwner();
        lim.setMaxTimeToDueDate(1);
        _asOwner();
        lim.setMaxTimeToDueDate(0);
        IUnderwriterModule.Request memory r = _bobRequest();
        r.invoice.dueDate = block.timestamp + 3650 days;
        _assertAccepted(r, ADVANCE, _floor());
    }

    // ---- debtor acceptance ----

    function test_debtorAcceptance_on() public {
        vm.expectEmit(address(lim));
        emit RequireDebtorAcceptanceChanged(true);
        _asOwner();
        lim.setRequireDebtorAcceptance(true);
        IUnderwriterModule.Request memory r = _bobRequest();
        _assertRefused(r, abi.encodeWithSelector(UnderwriterLimits.InvoiceNotAccepted.selector));
        r.invoice.isBinding = true;
        _assertAccepted(r, ADVANCE, _floor());
    }

    function test_debtorAcceptance_off() public {
        _asOwner();
        lim.setRequireDebtorAcceptance(true);
        _asOwner();
        lim.setRequireDebtorAcceptance(false);
        _assertAccepted(_bobRequest(), ADVANCE, _floor());
    }

    // ---- title asset in escrow ----

    function test_titleEscrow_on() public {
        vm.expectEmit(address(lim));
        emit RequireTitleAssetEscrowChanged(true);
        _asOwner();
        lim.setRequireTitleAssetEscrow(true);
        // no title asset: passes
        _assertAccepted(_bobRequest(), ADVANCE, _floor());
        IUnderwriterModule.Request memory r = _bobRequest();
        r.invoice.titleAsset.token = makeAddr("nft");
        r.invoice.titleAsset.tokenId = 7;
        _assertRefused(r, abi.encodeWithSelector(UnderwriterLimits.TitleAssetNotEscrowed.selector));
        r.invoice.titleAsset.isEscrowed = true;
        _assertAccepted(r, ADVANCE, _floor());
    }

    function test_titleEscrow_off() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        r.invoice.titleAsset.token = makeAddr("nft");
        _assertAccepted(r, ADVANCE, _floor());
    }

    // ---- spread per factorer, default spread ----

    function test_spread_perFactorer() public {
        vm.expectEmit(address(lim));
        emit FactorerSpreadChanged(bob, true, 777);
        _asOwner();
        lim.setFactorerSpread(bob, 777);
        assertEq(lim.spreadOf(bob), 777);
        (bool isSet, uint16 s) = lim.factorerSpread(bob);
        assertTrue(isSet);
        assertEq(s, 777);
        _assertAccepted(_bobRequest(), ADVANCE, _expectedSpread(777));
        // another factorer keeps the default
        _assertAccepted(_request(dave, dave), ADVANCE, _expectedSpread(lim.defaultSpreadBps()));
    }

    function test_spread_perFactorerZero_overridesDefault() public {
        _asOwner();
        lim.setDefaultSpread(900);
        _asOwner();
        lim.setFactorerSpread(bob, 0);
        assertEq(lim.spreadOf(bob), 0);
        _assertAccepted(_bobRequest(), ADVANCE, _expectedSpread(0));
    }

    function test_spread_default_andClear() public {
        vm.expectEmit(address(lim));
        emit DefaultSpreadChanged(900);
        _asOwner();
        lim.setDefaultSpread(900);
        _assertAccepted(_bobRequest(), ADVANCE, _expectedSpread(900));
        _asOwner();
        lim.setFactorerSpread(bob, 1200);
        vm.expectEmit(address(lim));
        emit FactorerSpreadChanged(bob, false, 0);
        _asOwner();
        lim.clearFactorerSpread(bob);
        assertEq(lim.spreadOf(bob), 900);
        _assertAccepted(_bobRequest(), ADVANCE, _expectedSpread(900));
    }

    function test_spread_off() public {
        _asOwner();
        lim.setDefaultSpread(0);
        _assertAccepted(_bobRequest(), ADVANCE, _expectedSpread(0));
    }

    // ---- order of the limits ----

    function test_limits_order() public {
        _asOwner();
        lim.setMaxTimeToDueDate(1 days);
        _asOwner();
        lim.setRequireDebtorAcceptance(true);
        _asOwner();
        lim.setRequireTitleAssetEscrow(true);
        IUnderwriterModule.Request memory r = _request(bob, charlie);
        r.invoice.titleAsset.token = makeAddr("nft");
        permissions.revoke(bob);
        _assertRefused(r, abi.encodeWithSelector(UnderwriterLimits.UnauthorizedFactoring.selector, bob));
        permissions.allow(bob);
        _assertRefused(r, abi.encodeWithSelector(UnderwriterLimits.UnauthorizedReceiverAddress.selector, charlie));
        r.receiver = bob;
        _assertRefused(
            r, abi.encodeWithSelector(UnderwriterLimits.DueDateTooFar.selector, dueBy, block.timestamp + 1 days)
        );
        r.invoice.dueDate = block.timestamp + 1 days;
        _assertRefused(r, abi.encodeWithSelector(UnderwriterLimits.InvoiceNotAccepted.selector));
        r.invoice.isBinding = true;
        _assertRefused(r, abi.encodeWithSelector(UnderwriterLimits.TitleAssetNotEscrowed.selector));
        r.invoice.titleAsset.isEscrowed = true;
        _assertAccepted(r, ADVANCE, _floor());
    }

    // ---- access ----

    function test_underwrite_onlyCreditModule() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        bytes memory data = _data(r);
        address[3] memory callers = [charlie, poolOwner, bob];
        for (uint256 i = 0; i < callers.length; i++) {
            vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, callers[i], PoolRoles.CREDIT_MODULE));
            vm.prank(callers[i]);
            lim.underwrite(r, data);
        }
        // the credit module may
        credit.underwrite(r, data);
    }

    function test_setters_onlyOwner() public {
        bytes[] memory calls = new bytes[](7);
        calls[0] = abi.encodeCall(lim.setFactoringPermissions, (address(0)));
        calls[1] = abi.encodeCall(lim.setMaxAdvanceRate, (5000));
        calls[2] = abi.encodeCall(lim.setMaxTimeToDueDate, (1 days));
        calls[3] = abi.encodeCall(lim.setRequireDebtorAcceptance, (true));
        calls[4] = abi.encodeCall(lim.setRequireTitleAssetEscrow, (true));
        calls[5] = abi.encodeCall(lim.setDefaultSpread, (1));
        calls[6] = abi.encodeCall(lim.setFactorerSpread, (bob, 1));
        for (uint256 i = 0; i < calls.length; i++) {
            vm.prank(charlie);
            (bool ok, bytes memory ret) = address(lim).call(calls[i]);
            assertFalse(ok);
            assertEq(ret, abi.encodeWithSelector(IV3Errors.Unauthorized.selector, charlie, PoolRoles.OWNER));
        }
        vm.prank(charlie);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, charlie, PoolRoles.OWNER));
        lim.clearFactorerSpread(bob);
    }

    /// @dev The owner is read from the pool at each call: a new pool owner takes over at once.
    function test_owner_followsThePool() public {
        settings.setOwner(charlie);
        vm.prank(poolOwner);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, poolOwner, PoolRoles.OWNER));
        lim.setMaxAdvanceRate(5000);
        vm.prank(charlie);
        lim.setMaxAdvanceRate(5000);
        assertEq(lim.maxAdvanceRateBps(), 5000);
    }

    function test_constructor_zeroCreditModule() public virtual;

    // ---- INV-29: the preview is underwrite ----

    function testFuzz_INV_29_previewIsUnderwrite(
        bool permissionsOn,
        bool factorerAllowed,
        bool receiverIsFactorer,
        bool receiverAllowed,
        uint16 maxAdvance,
        uint32 maxTime,
        uint32 timeToDue,
        bool requireBinding,
        bool isBinding,
        bool requireEscrow,
        bool hasTitle,
        bool escrowed,
        uint16 factorerSpread,
        bool setFactorerSpread
    ) public {
        _asOwner();
        lim.setFactoringPermissions(permissionsOn ? address(permissions) : address(0));
        _asOwner();
        lim.setMaxAdvanceRate(uint16(bound(maxAdvance, 0, 10_000)));
        _asOwner();
        lim.setMaxTimeToDueDate(maxTime);
        _asOwner();
        lim.setRequireDebtorAcceptance(requireBinding);
        _asOwner();
        lim.setRequireTitleAssetEscrow(requireEscrow);
        if (setFactorerSpread) {
            _asOwner();
            lim.setFactorerSpread(bob, factorerSpread);
        }
        if (!factorerAllowed) permissions.revoke(bob);
        address receiver = receiverIsFactorer ? bob : (receiverAllowed ? dave : charlie);

        IUnderwriterModule.Request memory r = _request(bob, receiver);
        r.invoice.dueDate = block.timestamp + timeToDue;
        r.invoice.isBinding = isBinding;
        if (hasTitle) r.invoice.titleAsset.token = makeAddr("nft");
        r.invoice.titleAsset.isEscrowed = escrowed;

        _assertPreviewIsUnderwrite(r, _data(r));
    }
}
