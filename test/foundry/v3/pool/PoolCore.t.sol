// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {ITrancheVault, VaultComplianceGate} from "contracts/interfaces/ITrancheVault.sol";
import {IV3Errors} from "contracts/interfaces/IV3Errors.sol";
import {IFeeEscrow, Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {ComplianceReasons} from "contracts/interfaces/IDepositPermissions.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolCore} from "contracts/pool/PoolCore.sol";
import {TrancheVault} from "contracts/pool/TrancheVault.sol";
import {PoolTestSetup} from "./PoolTestSetup.sol";
import {PoolMockIdleVault} from "./mocks/PoolMockIdleVault.sol";
import {PoolMockCreditModule} from "./mocks/PoolMockCreditModule.sol";

/// @notice Unit tests of the pool side of the walking skeleton against the mock credit module.
contract PoolCoreTest is PoolTestSetup {
    // ------------------------------------------------------------------
    // Initialization and wiring
    // ------------------------------------------------------------------

    function test_initialize_wiresTheTopology() public view {
        IPoolCore.Topology memory t = core.getTopology();
        assertEq(t.asset, address(usdc));
        assertEq(t.seniorVault, address(0));
        assertEq(t.juniorVault, address(vault));
        assertEq(t.queue, address(queue));
        assertEq(t.rewardDistributor, address(0));
        assertEq(t.idleVault, address(idleVault));
        assertEq(t.feeEscrow, address(escrow));
        assertEq(t.creditModules.length, 1);
        assertEq(t.creditModules[0], address(module));
        assertEq(t.rateModel, address(rateModel));
        assertEq(t.settings, address(settings));
        assertEq(t.demandBook, address(book));
        assertEq(core.interestToken(), address(usdc));
        assertEq(core.trancheVault(Tranche.JUNIOR), address(vault));
        assertEq(core.trancheVault(Tranche.SENIOR), address(0));
        assertEq(core.registry(), address(registry));
        assertEq(settings.poolName(), "V3 Pool");
        assertEq(core.creationTimestamp(), block.timestamp);
        (IPoolCore.CreditModuleStatus status,) = core.creditModuleStatus(address(module));
        assertEq(uint8(status), uint8(IPoolCore.CreditModuleStatus.ACTIVE));
        assertEq(settings.owner(), owner);
        assertFalse(settings.seniorOpen());
        assertEq(vault.asset(), address(usdc));
        assertEq(vault.decimals(), 6);
        assertEq(vault.share(), address(vault));
    }

    function test_initialize_onlyOnce() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        core.initialize(_coreParams());
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        poolCoreImpl.initialize(_coreParams());
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        book.initialize(address(core));
    }

    function test_initialize_refusesWhatThisVersionDoesNotBuild() public {
        PoolCore.InitParams memory p = _coreParams();
        PoolCore c = PoolCore(Clones.clone(address(poolCoreImpl)));
        p.bounds.recoveryStartBps = 8_000;
        vm.expectRevert(
            abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("recoveryStartBps"), 8_000, 0, 0)
        );
        c.initialize(p);
    }

    /// ACL-13: no pool gives less than 3 days to see a proposed change.
    function test_initialize_changeDelayIsAtLeastThreeDays() public {
        PoolCore.InitParams memory p = _coreParams();
        p.bounds.changeDelay = 3 days - 1;
        PoolCore c = PoolCore(Clones.clone(address(poolCoreImpl)));
        vm.expectRevert(
            abi.encodeWithSelector(
                IV3Errors.ParameterOutOfBounds.selector, bytes32("changeDelay"), 3 days - 1, 3 days, type(uint64).max
            )
        );
        c.initialize(p);
        assertEq(core.immutableBounds().changeDelay, 5 days);
    }

    function test_initialize_moduleMustBeAnAllowedClone() public {
        PoolCore c = PoolCore(Clones.clone(address(poolCoreImpl)));
        PoolMockIdleVault idleOfC = PoolMockIdleVault(Clones.clone(address(idleVaultImpl)));
        idleOfC.initialize(address(c));

        PoolCore.InitParams memory p = _coreParams();
        p.idleVault = address(idleOfC);
        p.creditModule = address(moduleImpl); // not a clone
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.NotAllowlisted.selector, address(moduleImpl)));
        c.initialize(p);

        PoolMockCreditModule otherImpl = new PoolMockCreditModule();
        address ofOtherCode = Clones.clone(address(otherImpl)); // a clone of an implementation not allowed
        p.creditModule = ofOtherCode;
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.NotAllowlisted.selector, ofOtherCode));
        c.initialize(p);
    }

    /// @dev PoolCore is initialized before its first module, so the module's `poolCore()` is not
    ///      read: a clone not initialized yet is accepted, and is initialized right after.
    function test_initialize_firstModuleIsInitializedAfterPoolCore() public {
        PoolCore c = PoolCore(Clones.clone(address(poolCoreImpl)));
        PoolMockIdleVault idleOfC = PoolMockIdleVault(Clones.clone(address(idleVaultImpl)));
        idleOfC.initialize(address(c));
        PoolMockCreditModule fresh = PoolMockCreditModule(Clones.clone(address(moduleImpl)));

        PoolCore.InitParams memory p = _coreParams();
        p.idleVault = address(idleOfC);
        p.creditModule = address(fresh);
        c.initialize(p);
        fresh.initialize(address(c), address(usdc));

        (IPoolCore.CreditModuleStatus status,) = c.creditModuleStatus(address(fresh));
        assertEq(uint8(status), uint8(IPoolCore.CreditModuleStatus.ACTIVE));
        assertEq(fresh.poolCore(), address(c));
    }

    // ------------------------------------------------------------------
    // Deposits
    // ------------------------------------------------------------------

    function test_deposit_firstDepositMintsOneSharePerAsset() public {
        usdc.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdc.approve(address(vault), 1_000e6);
        vm.expectEmit(address(core));
        emit IPoolCore.TrancheCapitalChanged(Tranche.JUNIOR, IPoolCore.CapitalChangeReason.DEPOSIT, 1_000e6, 1_000e6);
        uint256 shares = vault.deposit(1_000e6, alice);
        vm.stopPrank();
        assertEq(shares, 1_000e6);
        assertEq(vault.balanceOf(alice), 1_000e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_000e6);
        assertEq(usdc.balanceOf(address(core)), 1_000e6);
        assertEq(vault.totalAssets(), 1_000e6);
        assertEq(core.availableLiquidity(), 1_000e6);
        assertEq(_surplus(), 0);
    }

    function test_deposit_pricesAgainstCapitalPlusAccruedProfits() public {
        _deposit(alice, 1_000e6);
        module.setAccruedProfits(250e6);
        assertEq(core.trancheAccruedProfits(Tranche.JUNIOR), 250e6);
        uint256 preview = vault.previewDeposit(500e6);
        assertEq(preview, 400e6); // 500 * 1000 / 1250
        assertEq(_deposit(bob, 500e6), preview);
        // Realized price unchanged by the deposit: convertToAssets uses capital only.
        assertEq(vault.convertToAssets(400e6), uint256(400e6) * 1_500e6 / 1_400e6);
        assertEq(vault.previewMint(400e6), 500e6);
    }

    function test_deposit_refusedByPermissionsCarriesTheReason() public {
        permissions.deny(bob, ComplianceReasons.SANCTIONED);
        permissions.setDocumentVersion(3);
        usdc.mint(alice, 100e6);
        vm.startPrank(alice);
        usdc.approve(address(vault), 100e6);
        vm.expectRevert(
            abi.encodeWithSelector(
                ITrancheVault.ComplianceRejected.selector,
                bob,
                VaultComplianceGate.DEPOSIT,
                ComplianceReasons.SANCTIONED,
                3
            )
        );
        vault.deposit(100e6, bob);
        vm.stopPrank();
        assertEq(vault.maxDeposit(bob), 0);
        assertEq(vault.maxDeposit(alice), type(uint256).max);
    }

    function test_deposit_entryFeeGoesToTheEscrowSplit() public {
        vm.prank(owner);
        vault.setFees(100, 0); // 1%
        registry.setShares(2_000, 0); // protocol takes 20% of tranche fees
        uint256 shares = _deposit(alice, 1_000e6);
        assertEq(shares, 990e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 990e6);
        assertEq(escrow.poolRoleBalance(Payees.PROTOCOL_FEE), 2e6);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), 8e6);
        assertEq(usdc.allowance(address(core), address(escrow)), 0);
        assertEq(_surplus(), 0);
    }

    function test_deposit_boundedChecksSlippageAndDeadline() public {
        usdc.mint(alice, 100e6);
        vm.startPrank(alice);
        usdc.approve(address(vault), 100e6);
        vm.expectRevert(abi.encodeWithSelector(ITrancheVault.SlippageExceeded.selector, 100e6, 101e6));
        vault.deposit(100e6, alice, 101e6, block.timestamp);
        vm.expectRevert(
            abi.encodeWithSelector(ITrancheVault.DeadlineExpired.selector, block.timestamp - 1, block.timestamp)
        );
        vault.deposit(100e6, alice, 0, block.timestamp - 1);
        assertEq(vault.deposit(100e6, alice, 100e6, block.timestamp), 100e6);
        vm.stopPrank();
    }

    function test_vault_disabledFunctions() public {
        vm.expectRevert(abi.encodeWithSelector(ITrancheVault.FunctionNotSupported.selector, vault.mint.selector));
        vault.mint(1, alice);
        vm.expectRevert(
            abi.encodeWithSelector(ITrancheVault.FunctionNotSupported.selector, vault.previewRedeem.selector)
        );
        vault.previewRedeem(1);
        vm.expectRevert(
            abi.encodeWithSelector(ITrancheVault.FunctionNotSupported.selector, vault.previewWithdraw.selector)
        );
        vault.previewWithdraw(1);
        assertEq(vault.maxMint(alice), 0);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.TrancheNotConfigured.selector, Tranche.SENIOR));
        vault.requestSwitchToSenior(1, alice, alice, 0, bytes32(0));
        vm.expectRevert(
            abi.encodeWithSelector(ITrancheVault.FunctionNotSupported.selector, vault.switchToJunior.selector)
        );
        vault.switchToJunior(1, alice, 0);
        assertTrue(vault.supportsInterface(0x620ee8e4));
        assertTrue(vault.supportsInterface(0xe3bc4e65));
        assertTrue(vault.supportsInterface(0x2f0a18c5));
        assertTrue(vault.supportsInterface(0x01ffc9a7));
        assertFalse(vault.supportsInterface(0xffffffff));
    }

    // ------------------------------------------------------------------
    // Draws, returns, losses, recoveries
    // ------------------------------------------------------------------

    function test_draw_movesCashToTheModule() public {
        _deposit(alice, 1_000e6);
        vm.expectEmit(address(core));
        emit IPoolCore.CapitalDrawn(address(module), 600e6, block.timestamp + 30 days);
        module.draw(600e6);
        assertEq(core.drawnCapital(), 600e6);
        assertEq(core.drawnCapitalOf(address(module)), 600e6);
        assertEq(usdc.balanceOf(address(module)), 600e6);
        assertEq(core.availableLiquidity(), 400e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_000e6);
        (uint256 liquidity, uint256 juniorCover) = core.drawHeadroom();
        assertEq(liquidity, 400e6);
        assertEq(juniorCover, type(uint256).max);
        assertEq(_surplus(), 0);
    }

    function test_draw_revertsBeyondLiquidity() public {
        _deposit(alice, 1_000e6);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 1_001e6, 1_000e6, 0));
        module.draw(1_001e6);
    }

    function test_draw_cannotTakeCashSentDirectly() public {
        _deposit(alice, 1_000e6);
        usdc.mint(address(core), 500e6); // a direct transfer: not pool capital
        assertEq(core.availableLiquidity(), 1_000e6); // SOL-4: it does not raise availableLiquidity
        assertEq(vault.totalAssets(), 1_000e6); // and moves no capital figure
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 1_000e6 + 1, 1_000e6, 0));
        module.draw(1_000e6 + 1);
        module.draw(1_000e6);
        assertEq(_surplus(), 500e6);
    }

    function test_draw_doesNotTakeCashAMaturedRequestWaitsFor() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        uint256 id = _request(alice, 400e6); // matured, unsettled: no cash
        assertEq(vault.pendingRedeemRequest(id, alice), 400e6);
        usdc.mint(address(core), 0);
        _repay(500e6, 500e6, 0); // settles 400 at once in returnCapital
        assertEq(vault.pendingRedeemRequest(id, alice), 0);
        assertEq(vault.claimableRedeemRequest(id, alice), 400e6);
        assertEq(core.availableLiquidity(), 100e6);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 101e6, 100e6, 0));
        module.draw(101e6);
    }

    function test_draw_onlyByAnActiveModule() public {
        _deposit(alice, 1_000e6);
        vm.expectRevert(
            abi.encodeWithSelector(IPoolCore.CreditModuleNotActive.selector, alice, IPoolCore.CreditModuleStatus.NONE)
        );
        vm.prank(alice);
        core.drawCapital(1, 0);

        vm.prank(dao);
        core.setCreditModulePaused(address(module), true);
        vm.expectRevert(
            abi.encodeWithSelector(
                IPoolCore.CreditModuleNotActive.selector, address(module), IPoolCore.CreditModuleStatus.PAUSED
            )
        );
        module.draw(1);
    }

    function test_returnCapital_interestRaisesJuniorCapital() public {
        _deposit(alice, 1_000e6);
        module.draw(600e6);
        usdc.mint(address(module), 30e6);
        vm.expectEmit(address(core));
        emit IPoolCore.CapitalReturned(address(module), 600e6, 600e6, address(usdc), 30e6, 0, 30e6);
        module.repay(600e6, 600e6, 30e6);
        assertEq(core.drawnCapital(), 0);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_030e6);
        assertEq(vault.convertToAssets(1_000e6), 1_030e6);
        assertEq(usdc.balanceOf(address(core)), 1_030e6);
        assertEq(_surplus(), 0);
    }

    function test_returnCapital_shortfallIsTheLoss() public {
        _deposit(alice, 1_000e6);
        module.draw(600e6);
        vm.expectEmit(address(core));
        emit IPoolCore.LossRealized(address(module), 200e6, 200e6, 0);
        _repay(600e6, 400e6, 10e6);
        assertEq(core.drawnCapital(), 0);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 810e6);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 200e6);
        assertEq(core.unrecoveredLoss(Tranche.SENIOR), 0);
        assertEq(core.expectedRecovery(Tranche.JUNIOR), 0);
        assertEq(_surplus(), 0);
    }

    function test_returnCapital_lossCanEmptyTheTrancheWithoutClosingIt() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        _repay(1_000e6, 0, 0);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 0);
        assertEq(vault.totalSupply(), 1_000e6);
        assertEq(vault.convertToShares(1e6), 0);
        assertEq(vault.maxDeposit(bob), 0);
        usdc.mint(bob, 1e6);
        vm.startPrank(bob);
        usdc.approve(address(vault), 1e6);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.TrancheHasNoValue.selector, Tranche.JUNIOR));
        vault.deposit(1e6, bob);
        vm.stopPrank();
        // A request from a tranche with no capital stays queued.
        uint256 id = _request(alice, 100e6);
        assertEq(vault.pendingRedeemRequest(id, alice), 100e6);
        // A recovery restores the capital, and the request settles.
        usdc.mint(address(module), 500e6);
        module.recover(500e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 450e6);
        assertEq(vault.claimableRedeemRequest(id, alice), 100e6);
        assertEq(core.pendingClaims(id), 50e6);
    }

    /// WTF-15: at a price below one, a unit of liquidity is worth less than the share it would
    /// buy. That part of a request is not settled: no share is burned for zero assets.
    function test_WTF15_aPartOfARequestWorthNothingIsNotSettled() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        _repay(400e6, 0, 0); // a loss of 400: price 0.6, nothing liquid
        uint256 id = _request(alice, 100e6);
        assertEq(vault.pendingRedeemRequest(id, alice), 100e6);

        _repay(1, 1, 0); // 1 wei comes back: it buys 1 share, worth 0
        assertEq(vault.pendingRedeemRequest(id, alice), 100e6, "nothing settled");
        assertEq(vault.totalSupply(), 1_000e6, "no share burned");
        assertEq(core.pendingClaims(id), 0);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 600e6);

        _repay(1, 1, 0); // 2 wei buy 3 shares, worth 1
        assertEq(vault.pendingRedeemRequest(id, alice), 100e6 - 3);
        assertEq(core.pendingClaims(id), 1);
        assertEq(_surplus(), 0);
    }

    /// A whole request worth nothing is settled, for zero assets, so that it does not hold up
    /// the requests behind it.
    function test_WTF15_aWholeRequestWorthNothingDoesNotHoldUpTheQueue() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        _repay(400e6, 0, 0); // price 0.6, nothing liquid
        uint256 dust = _request(alice, 1);
        uint256 id = _request(alice, 100e6);

        _repay(300e6, 300e6, 0);
        assertEq(vault.claimableRedeemRequest(dust, alice), 1, "the dust request is settled");
        assertEq(core.pendingClaims(dust), 0, "for nothing");
        assertEq(vault.claimableRedeemRequest(id, alice), 100e6, "and the request behind it is paid");
        assertEq(core.pendingClaims(id), 60e6);
        assertEq(_surplus(), 0);
    }

    function test_returnCapital_checks() public {
        _deposit(alice, 1_000e6);
        module.draw(100e6);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InterestTokenMismatch.selector, address(usdc), address(1)));
        module.repayInToken(address(1), 100e6, 100e6, 0);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.ExceedsDrawnCapital.selector, address(module), 101e6, 100e6));
        module.repay(101e6, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.ReturnExceedsClosed.selector, 60e6, 50e6));
        module.repay(50e6, 60e6, 0);
        vm.expectRevert(
            abi.encodeWithSelector(IPoolCore.CreditModuleNotActive.selector, alice, IPoolCore.CreditModuleStatus.NONE)
        );
        vm.prank(alice);
        core.returnCapital(0, 0, address(usdc), 0);
    }

    function test_returnCapital_worksForAPausedModule() public {
        _deposit(alice, 1_000e6);
        module.draw(100e6);
        vm.prank(owner);
        core.setCreditModulePaused(address(module), true);
        _repay(100e6, 100e6, 5e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_005e6);
    }

    function test_recoverLoss_restoresThenCountsTheRestAsInterest() public {
        _deposit(alice, 1_000e6);
        module.draw(600e6);
        _repay(600e6, 400e6, 0); // loss 200
        usdc.mint(address(module), 250e6);
        vm.expectEmit(address(core));
        emit IPoolCore.LossRecovered(address(module), 250e6, 0, 200e6, 50e6);
        module.recover(250e6);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 0);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_050e6);
        assertEq(_surplus(), 0);
    }

    function test_settlementFailureDoesNotRevertARepayment() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        uint256 id = _request(alice, 500e6);
        queue.setFailSettlement(true);
        _repay(1_000e6, 1_000e6, 0);
        assertEq(core.drawnCapital(), 0);
        assertEq(vault.pendingRedeemRequest(id, alice), 500e6);
        queue.setFailSettlement(false);
        core.processRedemptions(10);
        assertEq(vault.claimableRedeemRequest(id, alice), 500e6);
    }

    // ------------------------------------------------------------------
    // Requests, settlement, claims
    // ------------------------------------------------------------------

    function test_request_withLiquiditySettlesAtOnceAndIsClaimable() public {
        _deposit(alice, 1_000e6);
        uint256 id = _request(alice, 300e6);
        assertEq(vault.balanceOf(alice), 700e6);
        assertEq(vault.balanceOf(address(vault)), 0);
        assertEq(vault.escrowedShares(alice), 0);
        assertEq(vault.totalSupply(), 700e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 700e6);
        assertEq(core.pendingClaims(id), 300e6);
        assertEq(core.totalPendingClaims(), 300e6);
        assertEq(core.availableLiquidity(), 700e6);
        assertEq(vault.maxRedeem(alice), 300e6);
        assertEq(vault.maxWithdraw(alice), 300e6);
        assertEq(_surplus(), 0);

        vm.prank(alice);
        uint256 assets = vault.redeem(300e6, alice, alice);
        assertEq(assets, 300e6);
        assertEq(usdc.balanceOf(alice), 300e6);
        assertEq(core.totalPendingClaims(), 0);
        assertEq(vault.maxRedeem(alice), 0);
        assertEq(_surplus(), 0);
    }

    function test_request_settlesInPartsAsLiquidityArrives() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        uint256 id = _request(alice, 600e6);
        assertEq(vault.escrowedShares(alice), 600e6);
        assertEq(vault.balanceOf(address(vault)), 600e6);
        assertEq(queue.totalPendingShares(Tranche.JUNIOR), 600e6);

        _repay(250e6, 250e6, 0); // 250 settles
        assertEq(vault.pendingRedeemRequest(id, alice), 350e6);
        assertEq(vault.claimableRedeemRequest(id, alice), 250e6);
        assertEq(vault.escrowedShares(alice), 350e6);
        assertEq(core.pendingClaims(id), 250e6);

        // Claim part of what is settled, by shares, then by assets.
        vm.startPrank(alice);
        assertEq(vault.redeem(100e6, alice, alice), 100e6);
        assertEq(vault.withdraw(50e6, alice, alice), 50e6);
        vm.stopPrank();
        assertEq(core.pendingClaims(id), 100e6);

        _repay(750e6, 750e6, 0); // the rest settles
        assertEq(vault.pendingRedeemRequest(id, alice), 0);
        assertEq(vault.escrowedShares(alice), 0);
        assertEq(core.pendingClaims(id), 450e6);
        vm.prank(alice);
        assertEq(vault.claimRedeem(id, alice), 450e6);
        assertEq(usdc.balanceOf(alice), 600e6);
        assertEq(_surplus(), 0);
    }

    function test_request_exitFeeIsTakenFromTheClaim() public {
        vm.prank(owner);
        vault.setFees(0, 50); // 0.5%
        _deposit(alice, 1_000e6);
        assertEq(vault.quoteRedeem(200e6), 199e6);
        uint256 id = _request(alice, 200e6);
        assertEq(core.pendingClaims(id), 199e6);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), 1e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 800e6);
        assertEq(_surplus(), 0);
    }

    function test_request_cancelReturnsTheShares() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        uint256 id = _request(alice, 400e6);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, bob, bytes32("CONTROLLER_OR_OPERATOR")));
        vault.cancelRedeemRequest(id);
        vm.prank(alice);
        assertEq(vault.cancelRedeemRequest(id), 400e6);
        assertEq(vault.balanceOf(alice), 1_000e6);
        assertEq(vault.escrowedShares(alice), 0);
        assertEq(vault.balanceOf(address(vault)), 0);
    }

    function test_request_idempotencyKeyIsUsedOnce() public {
        _deposit(alice, 1_000e6);
        vm.startPrank(alice);
        uint256 id = vault.requestRedeem(10e6, alice, alice, 0, "key");
        assertEq(vault.requestIdByKey(alice, "key"), id);
        vm.expectRevert(abi.encodeWithSelector(ITrancheVault.DuplicateRequest.selector, alice, bytes32("key"), id));
        vault.requestRedeem(10e6, alice, alice, 0, "key");
        vm.stopPrank();
    }

    function test_request_authorization() public {
        _deposit(alice, 1_000e6);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, bob, bytes32("OWNER_OR_OPERATOR")));
        vault.requestRedeem(10e6, alice, alice);

        // An allowance lets a spender request for the owner, controller must be the owner.
        vm.prank(alice);
        vault.approve(bob, 10e6);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(ITrancheVault.ControllerMustBeOwner.selector, bob, alice, bob));
        vault.requestRedeem(10e6, bob, alice);
        vm.prank(bob);
        vault.requestRedeem(10e6, alice, alice);
        assertEq(vault.allowance(alice, bob), 0);
        assertEq(vault.maxRedeem(alice), 10e6);
    }

    function test_claim_operatorPaysOnlyTheControllerOrASink() public {
        _deposit(alice, 1_000e6);
        uint256 id = _request(alice, 100e6);
        vm.prank(alice);
        vault.setOperator(bob, true);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.ReceiverNotAllowed.selector, bob, alice, bob));
        vault.claimRedeem(id, bob);

        address sink = makeAddr("sink");
        vm.prank(alice);
        vault.setPayoutSink(sink, true);
        vm.prank(bob);
        assertEq(vault.redeem(50e6, sink, alice), 50e6);
        vm.prank(bob);
        assertEq(vault.claimRedeem(id, alice), 50e6);
        assertEq(usdc.balanceOf(sink), 50e6);
        assertEq(usdc.balanceOf(alice), 50e6);
    }

    function test_claim_revertsAboveWhatIsClaimable() public {
        _deposit(alice, 1_000e6);
        _request(alice, 100e6);
        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSelector(TrancheVault.ERC4626ExceededMaxRedeem.selector, alice, 101e6, 100e6));
        vault.redeem(101e6, alice, alice);
        vm.expectRevert(abi.encodeWithSelector(TrancheVault.ERC4626ExceededMaxWithdraw.selector, alice, 101e6, 100e6));
        vault.withdraw(101e6, alice, alice);
        vm.stopPrank();
    }

    function test_payClaim_checks() public {
        _deposit(alice, 1_000e6);
        uint256 id = _request(alice, 100e6);
        vm.startPrank(address(queue));
        vm.expectRevert(IV3Errors.ZeroAmount.selector);
        core.payClaim(id, alice, 0);
        vm.expectRevert(IV3Errors.ZeroAmount.selector);
        core.payClaim(id, alice, 100e6 + 1);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // Share transfers
    // ------------------------------------------------------------------

    function test_transfer_checksBothHolders() public {
        _deposit(alice, 1_000e6);
        permissions.deny(bob, ComplianceReasons.NOT_VERIFIED);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                ITrancheVault.ComplianceRejected.selector,
                bob,
                VaultComplianceGate.TRANSFER_TO,
                ComplianceReasons.NOT_VERIFIED,
                0
            )
        );
        vault.transfer(bob, 1);
        permissions.allow(bob);
        vm.prank(alice);
        vault.transfer(bob, 1);
        assertEq(vault.balanceOf(bob), 1);
    }

    function test_transfer_cannotReachTheVaultsOwnBalance() public {
        _deposit(alice, 1_000e6);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(vault)));
        vault.transfer(address(vault), 1);
    }

    // ------------------------------------------------------------------
    // Permit
    // ------------------------------------------------------------------

    function test_permit_bySignature() public {
        (address signer, uint256 key) = makeAddrAndKey("signer");
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                signer,
                bob,
                5e6,
                0,
                block.timestamp
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", vault.DOMAIN_SEPARATOR(), structHash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        vault.permit(signer, bob, 5e6, block.timestamp, abi.encodePacked(r, s, v));
        assertEq(vault.allowance(signer, bob), 5e6);
        assertEq(vault.nonces(signer), 1);
        // Replay fails: the nonce is used.
        vm.expectRevert(abi.encodeWithSelector(ITrancheVault.InvalidSignature.selector, signer));
        vault.permit(signer, bob, 5e6, block.timestamp, v, r, s);
    }

    // ------------------------------------------------------------------
    // Idle position, demand book
    // ------------------------------------------------------------------

    /// NTC-17: with nothing to park and nothing to pull, the keeper calls return zero.
    function test_NTC17_idleCallsAreNoOpsWhenNothingMoves() public {
        _deposit(alice, 1_000e6);
        vm.prank(owner);
        settings.setCashBufferTarget(1_000e6);
        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsIn, 0);
        assertEq(assetsOut, 0);
        assertEq(core.harvestIdleYield(), 0);
        assertEq(core.idleAssetsBooked(), 0);
        (uint256 filled, uint256 removed) = core.processDemands(10);
        assertEq(filled + removed, 0);
        (uint256 a, uint256 s) = core.processRedemptions(10);
        assertEq(a + s, 0);
    }

    function test_demandBook_isEmpty() public {
        vm.prank(address(module));
        vm.expectRevert(
            abi.encodeWithSelector(
                IV3Errors.ParameterOutOfBounds.selector,
                bytes32("expiry"),
                block.timestamp + 1,
                block.timestamp + 1,
                block.timestamp
            )
        );
        book.postDemand(100e6, 0, 0, uint64(block.timestamp + 1), 100_000);
        (uint256 count, uint256 amount) = book.openDemand();
        assertEq(count + amount, 0);
        assertEq(book.previewCoverShares(Tranche.JUNIOR, 100e6, 0), 0);
        assertEq(book.oldestDemand(), 0);
    }

    // ------------------------------------------------------------------
    // Credit module registry
    // ------------------------------------------------------------------

    function test_modules_proposeActivatePauseRetire() public {
        address second = _newModule();
        vm.prank(owner);
        core.proposeCreditModule(second);
        (IPoolCore.CreditModuleStatus status, uint64 activatableAt) = core.creditModuleStatus(second);
        assertEq(uint8(status), uint8(IPoolCore.CreditModuleStatus.PENDING));
        assertEq(
            activatableAt, block.timestamp + _bounds().changeDelay, "ACL-14: changeDelay plus a notice period of 0"
        );
        assertEq(core.getTopology().creditModules.length, 2);

        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(
                IPoolCore.CreditModuleTimelocked.selector, second, activatableAt, uint64(block.timestamp)
            )
        );
        core.activateCreditModule(second);
        vm.warp(activatableAt);
        vm.prank(owner);
        core.activateCreditModule(second);

        vm.prank(owner);
        core.setCreditModulePaused(second, true);
        vm.prank(dao);
        core.retireCreditModule(second);
        (status,) = core.creditModuleStatus(second);
        assertEq(uint8(status), uint8(IPoolCore.CreditModuleStatus.RETIRED));
        assertEq(core.getTopology().creditModules.length, 1);

        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(
                IPoolCore.CreditModuleNotActive.selector, second, IPoolCore.CreditModuleStatus.RETIRED
            )
        );
        core.proposeCreditModule(second);
    }

    function test_modules_retireNeedsNoDrawnCapital() public {
        _deposit(alice, 1_000e6);
        module.draw(10e6);
        vm.startPrank(owner);
        core.setCreditModulePaused(address(module), true);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.ExceedsDrawnCapital.selector, address(module), 0, 10e6));
        core.retireCreditModule(address(module));
        vm.stopPrank();
    }

    function _newModule() internal returns (address m) {
        m = Clones.clone(address(moduleImpl));
        PoolMockCreditModuleLike(m).initialize(address(core), address(usdc));
    }
}

interface PoolMockCreditModuleLike {
    function initialize(address poolCore_, address asset_) external;
}
