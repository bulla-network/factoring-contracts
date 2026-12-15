// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ProtocolRegistry} from "contracts/ProtocolRegistry.sol";
import {IProtocolRegistry, ProtocolLimits} from "contracts/interfaces/IProtocolRegistry.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {SmallMockPoolSettings} from "./mocks/SmallMocks.sol";

contract SmallProtocolRegistryTest is Test {
    address dao = makeAddr("dao");
    address recipient = makeAddr("recipient");
    address stranger = makeAddr("stranger");
    ProtocolRegistry registry;

    function setUp() public {
        registry = new ProtocolRegistry(dao, recipient, 730, 2_500, 5_000);
    }

    function test_constructor_setsEveryValue() public view {
        assertEq(registry.bullaDao(), dao);
        assertEq(registry.protocolFeeRecipient(), recipient);
        assertEq(registry.protocolFeeAprBps(), 730);
        assertEq(registry.protocolTrancheFeeShareBps(), 2_500);
        assertEq(registry.protocolPerformanceFeeShareBps(), 5_000);
        assertFalse(registry.isCreditModuleImplementationAllowed(address(1)));
        assertFalse(registry.isIdleVaultImplementationAllowed(address(1)));
    }

    function test_constructor_rejectsAZeroDaoAndValuesAboveTheLimits() public {
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new ProtocolRegistry(address(0), recipient, 0, 0, 0);

        uint16 aprCap = ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS;
        uint16 shareCap = ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS;
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("protocolFeeAprBps"), aprCap + 1, 0, aprCap)
        );
        new ProtocolRegistry(dao, recipient, aprCap + 1, 0, 0);
        vm.expectRevert(
            abi.encodeWithSelector(
                IV3Errors.ParameterOutOfBounds.selector, bytes32("protocolTrancheFeeShareBps"), shareCap + 1, 0, shareCap
            )
        );
        new ProtocolRegistry(dao, recipient, 0, shareCap + 1, 0);
        vm.expectRevert(
            abi.encodeWithSelector(
                IV3Errors.ParameterOutOfBounds.selector, bytes32("protocolPerformanceFeeShareBps"), shareCap + 1, 0, shareCap
            )
        );
        new ProtocolRegistry(dao, recipient, 0, 0, shareCap + 1);

        // A zero recipient is allowed, and the limits themselves are.
        ProtocolRegistry r = new ProtocolRegistry(dao, address(0), aprCap, shareCap, shareCap);
        assertEq(r.protocolFeeRecipient(), address(0));
    }

    function test_setters_areBullaDaoOnly() public {
        bytes memory unauthorized = abi.encodeWithSelector(IV3Errors.Unauthorized.selector, stranger, PoolRoles.BULLA_DAO);
        vm.startPrank(stranger);
        vm.expectRevert(unauthorized);
        registry.setProtocolFeeRecipient(stranger);
        vm.expectRevert(unauthorized);
        registry.setProtocolFeeAprBps(1);
        vm.expectRevert(unauthorized);
        registry.setProtocolFeeShares(1, 1);
        vm.expectRevert(unauthorized);
        registry.setCreditModuleImplementationAllowed(address(1), true);
        vm.expectRevert(unauthorized);
        registry.setIdleVaultImplementationAllowed(address(1), true);
        vm.stopPrank();
    }

    function test_setters_changeTheValuesWithinTheLimits() public {
        vm.startPrank(dao);
        registry.setProtocolFeeRecipient(address(0));
        assertEq(registry.protocolFeeRecipient(), address(0));
        registry.setProtocolFeeAprBps(ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS);
        assertEq(registry.protocolFeeAprBps(), ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS);
        registry.setProtocolFeeShares(0, ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS);
        assertEq(registry.protocolTrancheFeeShareBps(), 0);
        assertEq(registry.protocolPerformanceFeeShareBps(), ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS);

        registry.setCreditModuleImplementationAllowed(address(7), true);
        assertTrue(registry.isCreditModuleImplementationAllowed(address(7)));
        registry.setCreditModuleImplementationAllowed(address(7), false);
        assertFalse(registry.isCreditModuleImplementationAllowed(address(7)));
        registry.setIdleVaultImplementationAllowed(address(8), true);
        assertTrue(registry.isIdleVaultImplementationAllowed(address(8)));
        registry.setIdleVaultImplementationAllowed(address(8), false);
        assertFalse(registry.isIdleVaultImplementationAllowed(address(8)));

        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        registry.setCreditModuleImplementationAllowed(address(0), true);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        registry.setIdleVaultImplementationAllowed(address(0), true);
        vm.expectRevert();
        registry.setProtocolFeeAprBps(ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS + 1);
        vm.expectRevert();
        registry.setProtocolFeeShares(ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS + 1, 0);
        vm.expectRevert();
        registry.setProtocolFeeShares(0, ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS + 1);
        vm.stopPrank();
    }

    /// ACL-22: a pool reads every protocol-wide value from the registry in the call that uses
    /// it, so a change here applies to every pool at once; the views never revert.
    function test_ACL_22_aRegistryChangeAppliesToEveryPoolFromItsNextCall() public {
        SmallMockPoolSettings poolA = new SmallMockPoolSettings(registry);
        SmallMockPoolSettings poolB = new SmallMockPoolSettings(registry);
        assertEq(poolA.payeeOf(Payees.PROTOCOL_FEE), recipient);
        assertEq(poolB.payeeOf(Payees.PROTOCOL_FEE), recipient);
        assertEq(poolA.effectiveProtocolFeeAprBps(), 730);

        address next = makeAddr("next");
        vm.startPrank(dao);
        registry.setProtocolFeeRecipient(next);
        registry.setProtocolFeeAprBps(100);
        vm.stopPrank();

        assertEq(poolA.payeeOf(Payees.PROTOCOL_FEE), next);
        assertEq(poolB.payeeOf(Payees.PROTOCOL_FEE), next);
        assertEq(poolA.effectiveProtocolFeeAprBps(), 100);
        assertEq(poolB.effectiveProtocolFeeAprBps(), 100);
    }

    /// ACL-22: the views are plain reads and never revert, for any argument, as any caller.
    function testFuzz_ACL_22_viewsNeverRevert(address caller, address query) public {
        vm.startPrank(caller);
        IProtocolRegistry r = IProtocolRegistry(address(registry));
        r.bullaDao();
        r.protocolFeeRecipient();
        r.protocolFeeAprBps();
        r.protocolTrancheFeeShareBps();
        r.protocolPerformanceFeeShareBps();
        r.isCreditModuleImplementationAllowed(query);
        r.isIdleVaultImplementationAllowed(query);
        vm.stopPrank();
    }

    /// The values the registry holds never exceed the hard caps a pool applies.
    function testFuzz_valuesStayWithinProtocolLimits(uint16 apr, uint16 tranche, uint16 perf) public {
        vm.startPrank(dao);
        try registry.setProtocolFeeAprBps(apr) {} catch {}
        try registry.setProtocolFeeShares(tranche, perf) {} catch {}
        vm.stopPrank();
        assertLe(registry.protocolFeeAprBps(), ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS);
        assertLe(registry.protocolTrancheFeeShareBps(), ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS);
        assertLe(registry.protocolPerformanceFeeShareBps(), ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS);
    }
}
