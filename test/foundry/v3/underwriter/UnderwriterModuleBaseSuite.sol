// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {UnderwriterModuleBaseTestBase} from "./UnderwriterModuleBaseTestBase.sol";
import {UnderwriterModuleBase} from "contracts/underwriters/UnderwriterModuleBase.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";

/// @notice The settings of `UnderwriterModuleBase`, its access rules and INV-29, run against the
///         base itself and against the module built on it.
abstract contract UnderwriterModuleBaseSuite is UnderwriterModuleBaseTestBase {
    event FactoringPermissionsChanged(address newAddress);
    event MaxUpfrontBpsChanged(uint16 maxUpfrontBps);
    event MaxTimeToDueDateChanged(uint256 maxTimeToDueDate);
    event RequireDebtorAcceptanceChanged(bool required);
    event FactorerSpreadChanged(address indexed factorer, uint16 spreadBps);

    function _floor() internal view returns (uint16) {
        return _expectedSpread(lim.spreadOf(bob));
    }

    // ---- as deployed ----

    function test_limits_defaults() public view {
        assertEq(lim.creditModule(), address(credit));
        assertEq(lim.owner(), poolOwner);
        assertEq(address(lim.factoringPermissions()), address(permissions));
        assertEq(lim.maxUpfrontBps(), _deployedMaxUpfront());
        assertEq(lim.maxTimeToDueDate(), 0);
        assertFalse(lim.requireDebtorAcceptance());
        assertEq(lim.spreadOf(bob), 0);
    }

    function test_limits_acceptsAGoodRequest() public {
        _assertAccepted(_bobRequest(), ADVANCE, _floor());
    }

    // ---- factoring permissions ----

    function test_permissions_on_refusesFactorer() public {
        permissions.revoke(bob);
        _assertRefused(_bobRequest(), abi.encodeWithSelector(UnderwriterModuleBase.UnauthorizedFactoring.selector, bob));
        _assertRefused(
            _request(charlie, charlie), abi.encodeWithSelector(UnderwriterModuleBase.UnauthorizedFactoring.selector, charlie)
        );
    }

    function test_permissions_on_refusesReceiver() public {
        _assertRefused(
            _request(bob, charlie),
            abi.encodeWithSelector(UnderwriterModuleBase.UnauthorizedReceiverAddress.selector, charlie)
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

    // ---- maximum upfront ----

    function test_maxUpfront_capsTheTerms() public {
        vm.expectEmit(address(lim));
        emit MaxUpfrontBpsChanged(6000);
        _asOwner();
        lim.setMaxUpfrontBps(6000);
        IUnderwriterModule.Request memory r = _bobRequest();
        r.factorerUpfrontBps = 6000;
        _assertAccepted(r, 6000, _floor());
    }

    function test_maxUpfront_raised() public {
        _asOwner();
        lim.setMaxUpfrontBps(9000);
        _assertAccepted(_bobRequest(), _expectedUpfront(9000), _floor());
    }

    function test_maxUpfront_outOfBounds() public {
        uint16[2] memory bad = [uint16(0), 10_001];
        for (uint256 i = 0; i < bad.length; i++) {
            vm.expectRevert(
                abi.encodeWithSelector(
                    IV3Errors.ParameterOutOfBounds.selector, bytes32("maxUpfrontBps"), bad[i], 1, 10_000
                )
            );
            _asOwner();
            lim.setMaxUpfrontBps(bad[i]);
        }
        _asOwner();
        lim.setMaxUpfrontBps(10_000);
        assertEq(lim.maxUpfrontBps(), 10_000);
    }

    // ---- maximum time to the due date ----

    function test_maxTimeToDueDate_on() public {
        vm.expectEmit(address(lim));
        emit MaxTimeToDueDateChanged(10 days);
        _asOwner();
        lim.setMaxTimeToDueDate(10 days);
        _assertRefused(
            _bobRequest(),
            abi.encodeWithSelector(UnderwriterModuleBase.DueDateTooFar.selector, dueBy, block.timestamp + 10 days)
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
        // and strictly inside the limit
        vm.warp(dueBy - 5 days);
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
        _assertRefused(r, abi.encodeWithSelector(UnderwriterModuleBase.InvoiceNotAccepted.selector));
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

    // ---- spread per factorer ----

    function test_spread_perFactorer() public {
        vm.expectEmit(address(lim));
        emit FactorerSpreadChanged(bob, 777);
        _asOwner();
        lim.setFactorerSpread(bob, 777);
        assertEq(lim.spreadOf(bob), 777);
        _assertAccepted(_bobRequest(), ADVANCE, _expectedSpread(777));
        // another factorer has none
        assertEq(lim.spreadOf(dave), 0);
        _assertAccepted(_request(dave, dave), ADVANCE, _expectedSpread(0));
    }

    function test_spread_setBackToZero() public {
        _asOwner();
        lim.setFactorerSpread(bob, 900);
        _asOwner();
        lim.setFactorerSpread(bob, 0);
        assertEq(lim.spreadOf(bob), 0);
        _assertAccepted(_bobRequest(), ADVANCE, _expectedSpread(0));
    }

    // ---- order of the checks ----

    function test_limits_order() public {
        _asOwner();
        lim.setMaxTimeToDueDate(1 days);
        _asOwner();
        lim.setRequireDebtorAcceptance(true);
        IUnderwriterModule.Request memory r = _request(bob, charlie);
        permissions.revoke(bob);
        _assertRefused(r, abi.encodeWithSelector(UnderwriterModuleBase.UnauthorizedFactoring.selector, bob));
        permissions.allow(bob);
        _assertRefused(r, abi.encodeWithSelector(UnderwriterModuleBase.UnauthorizedReceiverAddress.selector, charlie));
        r.receiver = bob;
        _assertRefused(
            r, abi.encodeWithSelector(UnderwriterModuleBase.DueDateTooFar.selector, dueBy, block.timestamp + 1 days)
        );
        r.invoice.dueDate = block.timestamp + 1 days;
        _assertRefused(r, abi.encodeWithSelector(UnderwriterModuleBase.InvoiceNotAccepted.selector));
        r.invoice.isBinding = true;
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
        bytes[] memory calls = new bytes[](5);
        calls[0] = abi.encodeCall(lim.setFactoringPermissions, (address(0)));
        calls[1] = abi.encodeCall(lim.setMaxUpfrontBps, (5000));
        calls[2] = abi.encodeCall(lim.setMaxTimeToDueDate, (1 days));
        calls[3] = abi.encodeCall(lim.setRequireDebtorAcceptance, (true));
        calls[4] = abi.encodeCall(lim.setFactorerSpread, (bob, 1));
        for (uint256 i = 0; i < calls.length; i++) {
            vm.prank(charlie);
            (bool ok, bytes memory ret) = address(lim).call(calls[i]);
            assertFalse(ok);
            assertEq(ret, abi.encodeWithSelector(IV3Errors.Unauthorized.selector, charlie, PoolRoles.OWNER));
        }
    }

    /// @dev The owner is read from the pool at each call: a new pool owner takes over at once.
    function test_owner_followsThePool() public {
        settings.setOwner(charlie);
        vm.prank(poolOwner);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, poolOwner, PoolRoles.OWNER));
        lim.setMaxUpfrontBps(5000);
        vm.prank(charlie);
        lim.setMaxUpfrontBps(5000);
        assertEq(lim.maxUpfrontBps(), 5000);
    }

    function test_constructor_zeroCreditModule() public virtual;

    // ---- INV-29: the preview is underwrite ----

    function testFuzz_INV_29_previewIsUnderwrite(
        bool permissionsOn,
        bool factorerAllowed,
        bool receiverIsFactorer,
        bool receiverAllowed,
        uint16 maxUpfront,
        uint32 maxTime,
        uint32 timeToDue,
        bool requireBinding,
        bool isBinding,
        uint16 factorerSpread
    ) public {
        _asOwner();
        lim.setFactoringPermissions(permissionsOn ? address(permissions) : address(0));
        _asOwner();
        lim.setMaxUpfrontBps(uint16(bound(maxUpfront, 1, 10_000)));
        _asOwner();
        lim.setMaxTimeToDueDate(maxTime);
        _asOwner();
        lim.setRequireDebtorAcceptance(requireBinding);
        _asOwner();
        lim.setFactorerSpread(bob, factorerSpread);
        if (!factorerAllowed) permissions.revoke(bob);
        address receiver = receiverIsFactorer ? bob : (receiverAllowed ? dave : charlie);

        IUnderwriterModule.Request memory r = _request(bob, receiver);
        r.invoice.dueDate = block.timestamp + timeToDue;
        r.invoice.isBinding = isBinding;

        _assertPreviewIsUnderwrite(r, _data(r));
    }
}
