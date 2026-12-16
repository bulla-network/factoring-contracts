// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {IPoolSettings} from "contracts/interfaces/IPoolSettings.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolCoreBase} from "contracts/pool/PoolCoreBase.sol";
import {PoolCore} from "contracts/pool/PoolCore.sol";
import {MockUSDC} from "contracts/mocks/MockUSDC.sol";
import {PoolTestSetup} from "./PoolTestSetup.sol";
import {PoolMockIdleVault} from "./mocks/PoolMockIdleVault.sol";

/// @notice The access rules of the ACL group that name PoolCore, the settings contract and the
///         vault, and the settings of this version.
contract PoolAccessTest is PoolTestSetup {
    function _unauthorized(address caller, bytes32 role) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(IV3Errors.Unauthorized.selector, caller, role);
    }

    // ---- ACL-4: recordDeposit only by the pool's vaults; switchTranche only by the Senior vault ----

    function test_ACL4_recordDepositOnlyByTheVault() public {
        vm.prank(alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.TRANCHE_VAULT));
        core.recordDeposit(1, 0, alice, alice);
    }

    function test_ACL4_switchTrancheHasNoCallerWithoutASeniorVault() public {
        vm.prank(address(vault));
        vm.expectRevert(_unauthorized(address(vault), PoolRoles.TRANCHE_VAULT));
        core.switchTranche(alice, alice, 1, 1);
    }

    // ---- ACL-5: settleRequest, settleSwitch, payClaim only by the queue ----

    function test_ACL5_settlementAndClaimsOnlyByTheQueue() public {
        vm.startPrank(alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.REDEMPTION_QUEUE));
        core.settleRequest(1, Tranche.JUNIOR, alice, 1);
        vm.expectRevert(_unauthorized(alice, PoolRoles.REDEMPTION_QUEUE));
        core.settleSwitch(1, alice, alice, 1);
        vm.expectRevert(_unauthorized(alice, PoolRoles.REDEMPTION_QUEUE));
        core.payClaim(1, alice, 1);
        vm.stopPrank();
    }

    function test_ACL5_queueSettlesOnlyInsideAPassOfPoolCore() public {
        _deposit(alice, 100e6);
        vm.prank(address(queue));
        vm.expectRevert(PoolCoreBase.ReentrancyGuardReentrantCall.selector);
        core.settleRequest(1, Tranche.JUNIOR, alice, 1);
    }

    // ---- ACL-6: draw only by an ACTIVE module; return and recover also by PAUSED and RETIRED ----

    function test_ACL6_pendingModuleCannotDrawOrReturn() public {
        address second = _newModule();
        vm.prank(owner);
        core.proposeCreditModule(second);
        vm.prank(second);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.CreditModuleNotActive.selector, second, IPoolCore.CreditModuleStatus.PENDING));
        core.drawCapital(1, 0);
        vm.prank(second);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.CreditModuleNotActive.selector, second, IPoolCore.CreditModuleStatus.PENDING));
        core.recoverLoss(0);
    }

    function test_ACL6_retiredModuleCanStillRecover() public {
        vm.startPrank(owner);
        core.setCreditModulePaused(address(module), true);
        core.retireCreditModule(address(module));
        vm.stopPrank();
        usdc.mint(address(module), 5e6);
        module.recover(5e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 5e6);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.CreditModuleNotActive.selector, address(module), IPoolCore.CreditModuleStatus.RETIRED));
        module.draw(1);
    }

    // ---- ACL-7: the vault's PoolCore calls ----

    function test_ACL7_vaultPoolCoreCallsOnlyByPoolCore() public {
        vm.startPrank(alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.POOL_CORE));
        vault.burnForSettlement(alice, 1);
        vm.expectRevert(_unauthorized(alice, PoolRoles.POOL_CORE));
        vault.mintForSwitch(alice, alice, 1, 1);
        vm.expectRevert(_unauthorized(alice, PoolRoles.POOL_CORE));
        vault.mintForCover(alice, 1);
        vm.expectRevert(_unauthorized(alice, PoolRoles.POOL_CORE));
        vault.returnCancelledShares(alice, 1);
        vm.stopPrank();
    }

    // ---- ACL-10: setters by the role their NatSpec names ----

    function test_ACL10_poolCoreOwnerSetters() public {
        vm.startPrank(alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        core.proposeCreditModule(address(1));
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        core.activateCreditModule(address(module));
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        core.setCreditModulePaused(address(module), true);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        core.retireCreditModule(address(module));
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        core.setIdleVault(address(idleVault));
        vm.stopPrank();
    }

    function test_ACL10_daoCanPauseButNotPropose() public {
        vm.prank(dao);
        core.setCreditModulePaused(address(module), true);
        vm.prank(dao);
        core.setCreditModulePaused(address(module), false);
        vm.prank(dao);
        vm.expectRevert(_unauthorized(dao, PoolRoles.OWNER));
        core.proposeCreditModule(address(1));
    }

    function test_ACL10_theOwnerIsReadFromTheSettingsAtTheCall() public {
        vm.prank(owner);
        settings.transferOwnership(bob);
        vm.prank(owner);
        vm.expectRevert(_unauthorized(owner, PoolRoles.OWNER));
        vault.setFees(1, 1);
        vm.prank(bob);
        vault.setFees(1, 1);
    }

    function test_ACL10_vaultOwnerSetters() public {
        vm.startPrank(alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        vault.setFees(0, 0);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        vault.setDepositPermissions(address(permissions));
        vm.stopPrank();
        vm.startPrank(owner);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("entryFeeBps"), 1_001, 0, 1_000));
        vault.setFees(1_001, 0);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        vault.setDepositPermissions(address(0));
        vm.stopPrank();
    }

    function test_ACL10_settingsOwnerSetters() public {
        vm.startPrank(alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        settings.setRateModel(address(1));
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        settings.setCashBufferTarget(1);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        settings.setAdminFeeRecipient(alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        settings.setInsurer(alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        settings.setIdlePerformanceFeeBps(1);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        settings.setMinJuniorRatioBps(0);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        settings.proposeRiskTransferBps(0);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        settings.proposeSeniorOpening();
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        settings.cancelSeniorOpening();
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        settings.transferOwnership(alice);
        vm.stopPrank();
    }

    // ---- ACL-12: initialized once; ACL-15: idle vault ----

    function _idleClone(PoolMockIdleVault impl, address forCore) internal returns (PoolMockIdleVault v) {
        v = PoolMockIdleVault(Clones.clone(address(impl)));
        v.initialize(forCore);
    }

    function test_ACL15_idleVaultIsACloneOfAllowedCodeBoundToThisPoolAndOfThePoolAsset() public {
        vm.startPrank(owner);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        core.setIdleVault(address(0));

        // Not a clone: the allowed implementation itself, and a contract deployed directly.
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.NotAllowlisted.selector, address(idleVaultImpl)));
        core.setIdleVault(address(idleVaultImpl));
        PoolMockIdleVault direct = new PoolMockIdleVault(usdc);
        direct.initialize(address(core));
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.NotAllowlisted.selector, address(direct)));
        core.setIdleVault(address(direct));

        // A clone of code the DAO has not allowed.
        PoolMockIdleVault otherImpl = new PoolMockIdleVault(usdc);
        PoolMockIdleVault ofOtherCode = _idleClone(otherImpl, address(core));
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.NotAllowlisted.selector, address(ofOtherCode)));
        core.setIdleVault(address(ofOtherCode));

        // A clone of allowed code that serves another pool.
        PoolMockIdleVault ofOtherPool = _idleClone(idleVaultImpl, makeAddr("otherPoolCore"));
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.NotAllowlisted.selector, address(ofOtherPool)));
        core.setIdleVault(address(ofOtherPool));

        // A clone of allowed code, for this pool, of another asset.
        MockUSDC otherAsset = new MockUSDC();
        PoolMockIdleVault otherAssetImpl = new PoolMockIdleVault(otherAsset);
        vm.stopPrank();
        registry.allowIdleVaultImplementation(address(otherAssetImpl), true);
        PoolMockIdleVault ofOtherAsset = _idleClone(otherAssetImpl, address(core));
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(
                IPoolCore.IdleVaultAssetMismatch.selector, address(ofOtherAsset), address(usdc), address(otherAsset)
            )
        );
        core.setIdleVault(address(ofOtherAsset));

        // A clone of allowed code, for this pool, of the pool asset.
        PoolMockIdleVault next = _idleClone(idleVaultImpl, address(core));
        vm.prank(owner);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleVaultChanged(address(idleVault), address(next));
        core.setIdleVault(address(next));
        assertEq(core.getTopology().idleVault, address(next));

        // Code the DAO stops allowing cannot be named again, and the vault in place stays.
        registry.allowIdleVaultImplementation(address(idleVaultImpl), false);
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.NotAllowlisted.selector, address(idleVault)));
        core.setIdleVault(address(idleVault));
        assertEq(core.getTopology().idleVault, address(next));
    }

    function test_ACL15_aPoolIsNotInitializedWithAnotherPoolsIdleVault() public {
        PoolCore other = PoolCore(Clones.clone(address(poolCoreImpl)));
        PoolCore.InitParams memory p = _coreParams();
        // `idleVault` is bound to `core`, not to `other`.
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.NotAllowlisted.selector, address(idleVault)));
        other.initialize(p);
    }

    // ---- ACL-23: a pool with no Senior vault stays single-tranche ----

    function test_ACL23_seniorCannotBeOpened() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.TrancheNotConfigured.selector, Tranche.SENIOR));
        settings.proposeSeniorOpening();
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.NoPendingChange.selector, bytes32("seniorOpening")));
        settings.applySeniorOpening();
        assertFalse(settings.seniorOpen());
        assertEq(core.trancheVault(Tranche.JUNIOR), address(vault));
    }

    // ---- ACL-24: demand book PoolCore calls; bookCover only inside a fill ----

    function test_ACL24_demandBookCalls() public {
        vm.startPrank(alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.POOL_CORE));
        book.onDraw(alice, 1);
        vm.expectRevert(_unauthorized(alice, PoolRoles.POOL_CORE));
        book.fillForDeposit(Tranche.JUNIOR, 1, 0, alice, alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.POOL_CORE));
        book.fillForSwitch(1, alice, alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.POOL_CORE));
        book.process(1, alice);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        book.removeDemand(1);
        vm.expectRevert(_unauthorized(alice, PoolRoles.OWNER));
        book.setDemandFillFee(0);
        vm.expectRevert(_unauthorized(alice, PoolRoles.DEMAND_BOOK));
        core.bookCover(Tranche.JUNIOR, alice, 1);
        vm.stopPrank();
        vm.prank(address(book));
        vm.expectRevert(_unauthorized(address(book), PoolRoles.DEMAND_BOOK));
        core.bookCover(Tranche.JUNIOR, alice, 1);
    }

    // ---- ACL-25 and the settings of this version ----

    function test_settings_payees() public view {
        assertEq(settings.payeeOf(Payees.PROTOCOL_FEE), protocolFeeRecipient);
        assertEq(settings.payeeOf(Payees.ADMIN_FEE), adminFeeRecipient);
        assertEq(settings.payeeOf(Payees.INSURER), insurer);
        assertEq(settings.payeeOf("OTHER"), address(0));
        assertEq(settings.poolCore(), address(core));
        assertEq(settings.rateModel(), address(rateModel));
    }

    function test_settings_immediateSetters() public {
        vm.startPrank(owner);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        settings.setRateModel(address(0));
        settings.setRateModel(address(7));
        assertEq(settings.rateModel(), address(7));
        vm.expectEmit(address(settings));
        emit IPoolSettings.InsurerChanged(insurer, address(0));
        settings.setInsurer(address(0));
        assertEq(settings.payeeOf(Payees.INSURER), address(0));
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        settings.setAdminFeeRecipient(address(0));
        settings.setAdminFeeRecipient(bob);
        assertEq(settings.adminFeeRecipient(), bob);
        settings.setCashBufferTarget(5e6);
        assertEq(settings.cashBufferTarget(), 5e6);
        settings.setIdlePerformanceFeeBps(1_000);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("idlePerformanceFeeBps"), 1_001, 0, 1_000));
        settings.setIdlePerformanceFeeBps(1_001);
        vm.stopPrank();
        registry.setProtocolFeeRecipient(alice);
        assertEq(settings.payeeOf(Payees.PROTOCOL_FEE), alice);
    }

    function test_settings_delayedSettingsAreNotBuilt() public {
        vm.startPrank(owner);
        // Lowering (or keeping) the minimum applies at once; a raise is refused.
        settings.setMinJuniorRatioBps(0);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("minJuniorRatioBps"), 1, 0, 0));
        settings.setMinJuniorRatioBps(1);
        settings.proposeRiskTransferBps(0);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("riskTransferBps"), 1, 0, 0));
        settings.proposeRiskTransferBps(1);
        vm.stopPrank();
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.NoPendingChange.selector, bytes32("minJuniorRatioBps")));
        settings.applyMinJuniorRatioBps();
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.NoPendingChange.selector, bytes32("riskTransferBps")));
        settings.applyRiskTransferBps();
    }

    function test_settings_ownableSemantics() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        settings.transferOwnership(address(0));
        vm.prank(owner);
        settings.renounceOwnership();
        assertEq(settings.owner(), address(0));
        assertEq(settingsImpl.owner(), address(0));
    }

    function _newModule() internal returns (address m) {
        m = Clones.clone(address(moduleImpl));
        PoolAccessModuleLike(m).initialize(address(core), address(usdc));
    }
}

interface PoolAccessModuleLike {
    function initialize(address poolCore_, address asset_) external;
}
