// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import 'forge-std/Test.sol';
import { PermissionsWithAragon } from 'contracts/PermissionsWithAragon.sol';
import { PermissionsWithSafe } from 'contracts/PermissionsWithSafe.sol';
import { BullaClaimV2InvoiceProviderAdapterV2 } from 'contracts/BullaClaimV2InvoiceProviderAdapterV2.sol';
import { MockUSDC } from 'contracts/mocks/MockUSDC.sol';
import { MockPermissions } from 'contracts/mocks/MockPermissions.sol';
import { DAOMock } from 'contracts/mocks/DAOMock.sol';
import { TestSafe } from 'contracts/mocks/gnosisSafe.sol';
import "@bulla-network/contracts/contracts/interfaces/IBullaClaim.sol";
import "../../contracts/interfaces/IInvoiceProviderAdapter.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import "contracts/interfaces/IBullaFactoring.sol";

import { CommonSetup } from './CommonSetup.t.sol';
import {PoolTypes} from "./helpers/PoolTypes.sol";

contract TestErrorHandlingAndEdgeCases is CommonSetup {
    event GracePeriodDaysChanged(uint256 newGracePeriodDays);
    event ApprovalDurationChanged(uint256 newApprovalDuration);
    event UnderwriterChanged(address indexed oldUnderwriter, address indexed newUnderwriter);
    event RedeemPermissionsChanged(address newRedeemPermissionsAddress);

    function testSetUnderwriterOnlyCalledByOwner() public {
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        _setUnderwriter(alice);
        vm.stopPrank();
    }

    function testSetApprovalDurationOnlyCalledByOwner() public {
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        _setApprovalDuration(10);
        vm.stopPrank();
    }

    function testSetGracePeriodDaysOnlyCalledByOwner() public {
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        _setGracePeriodDays(10);
        vm.stopPrank();
    }

    function testWithdrawAdminFeesOnlyCalledByOwner() public {
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        _withdrawAdminFeesAndSpreadGains();
        vm.stopPrank();
    }

    function testSetBullaDaoAddressOnlyCalledByOwner() public {
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(PoolTypes.CallerNotBullaDao.selector));
        _setBullaDaoAddress(bob);
        vm.stopPrank();
    }

    function testSetProtocolFeeBpsOnlyCalledByOwner() public {
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(PoolTypes.CallerNotBullaDao.selector));
        _setProtocolFeeBps(0);
        vm.stopPrank();
    }

    function testSetAdminFeeBpsOnlyCalledByOwner() public {
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        _setAdminFeeBps(0);
        vm.stopPrank();
    }

    function testSetDepositPermissionsOnlyCalledByOwner() public {
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        _setDepositPermissions(bob);
        vm.stopPrank();
    }

    function testSetFactoringPermissionsOnlyCalledByOwner() public {
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        _setFactoringPermissions(bob);
        vm.stopPrank();
    }

    function testSetTargetYieldOnlyCalledByOwner() public {
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, bob));
        _setTargetYield(0);
        vm.stopPrank();
    }

    function testSetUnderwriterEmitsEvent() public {
        address oldUnderwriter = _poolUnderwriter();
        address newUnderwriter = alice;
        
        vm.expectEmit(true, true, true, true);
        emit UnderwriterChanged(oldUnderwriter, newUnderwriter);
        _setUnderwriter(newUnderwriter);
        
        assertEq(_poolUnderwriter(), newUnderwriter, "Underwriter should be updated");
    }

    function testSetGracePeriodDaysEmitsEvent() public {
        uint256 newGracePeriodDays = 90;
        
        vm.expectEmit(true, true, true, true);
        emit GracePeriodDaysChanged(newGracePeriodDays);
        _setGracePeriodDays(newGracePeriodDays);
        
        assertEq(_gracePeriodDays(), newGracePeriodDays, "Grace period days should be updated");
    }

    function testSetApprovalDurationEmitsEvent() public {
        uint256 newApprovalDuration = 7200; // 2 hours
        
        vm.expectEmit(true, true, true, true);
        emit ApprovalDurationChanged(newApprovalDuration);
        _setApprovalDuration(newApprovalDuration);
        
        assertEq(_approvalDuration(), newApprovalDuration, "Approval duration should be updated");
    }

    function testSetRedeemPermissionsEmitsEvent() public {
        address newRedeemPermissions = alice;
        
        vm.expectEmit(true, true, true, true);
        emit RedeemPermissionsChanged(newRedeemPermissions);
        _setRedeemPermissions(newRedeemPermissions);
        
        assertEq(address(_redeemPermissions()), newRedeemPermissions, "Redeem permissions should be updated");
    }
}
