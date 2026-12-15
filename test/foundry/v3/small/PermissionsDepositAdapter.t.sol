// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {PermissionsDepositAdapter} from "contracts/PermissionsDepositAdapter.sol";
import {ComplianceReasons} from "contracts/interfaces/IDepositPermissions.sol";
import {IV3Errors} from "contracts/interfaces/IV3Errors.sol";
import {Permissions} from "contracts/Permissions.sol";
import {MockPermissions} from "contracts/mocks/MockPermissions.sol";
import {DepositPermissions} from "contracts/DepositPermissions.sol";
import {SmallMockRevertingPermissions, SmallMockMalformedPermissions} from "./mocks/SmallMocks.sol";

contract SmallPermissionsDepositAdapterTest is Test {
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address vault = makeAddr("vault");

    MockPermissions mock;
    PermissionsDepositAdapter adapter;

    function setUp() public {
        mock = new MockPermissions();
        adapter = new PermissionsDepositAdapter(mock);
    }

    function _assertDeposit(PermissionsDepositAdapter a, address caller, address receiver, bool expected) internal {
        vm.prank(vault);
        (bool allowed, uint8 reason) = a.checkDeposit(caller, receiver, 1e6);
        assertEq(allowed, expected);
        assertEq(reason, expected ? ComplianceReasons.NONE : ComplianceReasons.UNSPECIFIED);
    }

    function _assertHolder(PermissionsDepositAdapter a, address account, bool expected) internal {
        vm.prank(vault);
        (bool allowed, uint8 reason) = a.checkHolder(account);
        assertEq(allowed, expected);
        assertEq(reason, expected ? ComplianceReasons.NONE : ComplianceReasons.UNSPECIFIED);
    }

    function test_constructor_wrapsTheV22Contract() public {
        assertEq(address(adapter.permissions()), address(mock));
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new PermissionsDepositAdapter(Permissions(address(0)));
    }

    function test_checkHolder_allowedAndRefused() public {
        mock.allow(alice);
        _assertHolder(adapter, alice, true);
        _assertHolder(adapter, bob, false);
        mock.disallow(alice);
        _assertHolder(adapter, alice, false);
    }

    function test_checkDeposit_requiresBothCallerAndReceiver() public {
        _assertDeposit(adapter, alice, bob, false);
        mock.allow(alice);
        _assertDeposit(adapter, alice, bob, false); // receiver refused
        _assertDeposit(adapter, bob, alice, false); // caller refused
        _assertDeposit(adapter, alice, alice, true);
        mock.allow(bob);
        _assertDeposit(adapter, alice, bob, true);
    }

    function testFuzz_checkDeposit_isTheAndOfIsAllowedWhateverTheAmount(
        address caller,
        address receiver,
        bool callerOk,
        bool receiverOk,
        uint256 assets
    ) public {
        if (callerOk) mock.allow(caller);
        if (receiverOk) mock.allow(receiver);
        if (caller == receiver) receiverOk = callerOk = callerOk || receiverOk;
        (bool allowed, uint8 reason) = adapter.checkDeposit(caller, receiver, assets);
        assertEq(allowed, callerOk && receiverOk);
        assertEq(reason, allowed ? ComplianceReasons.NONE : ComplianceReasons.UNSPECIFIED);
        (allowed, reason) = adapter.checkHolder(caller);
        assertEq(allowed, mock.isAllowed(caller));
    }

    function test_realV22DepositPermissions_allowedAndRefused() public {
        DepositPermissions real = new DepositPermissions();
        PermissionsDepositAdapter a = new PermissionsDepositAdapter(real);
        real.allow(alice);
        _assertHolder(a, alice, true);
        _assertHolder(a, bob, false);
        _assertDeposit(a, alice, alice, true);
        _assertDeposit(a, alice, bob, false);
    }

    function test_aRevertingV22ContractIsARefusalNotARevert() public {
        PermissionsDepositAdapter a = new PermissionsDepositAdapter(new SmallMockRevertingPermissions());
        _assertHolder(a, alice, false);
        _assertDeposit(a, alice, alice, false);
    }

    function test_aMalformedAnswerIsARefusal() public {
        SmallMockMalformedPermissions bad = new SmallMockMalformedPermissions();
        PermissionsDepositAdapter a = new PermissionsDepositAdapter(Permissions(address(bad)));
        _assertHolder(a, alice, false); // returns the word 2
        bad.setEmpty(true);
        _assertHolder(a, alice, false); // returns nothing
        _assertDeposit(a, alice, alice, false);

        PermissionsDepositAdapter noCode = new PermissionsDepositAdapter(Permissions(makeAddr("eoa")));
        _assertHolder(noCode, alice, false);
    }
}
