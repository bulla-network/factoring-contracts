// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {Vm} from "forge-std/Vm.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolTestSetup} from "./PoolTestSetup.sol";
import {PoolMockIdleVault} from "./mocks/PoolMockIdleVault.sol";

/// @notice PoolCore's idle position against a mock idle vault that really holds the parked cash:
///         parking and pulling (`rebalanceIdle`), the pull of `_ensureCash` under a draw or a
///         settlement, `availableLiquidity`, the harvest of a yield or a loss, and the change of
///         idle vault. Each test is named after the invariant of docs/v3/invariants.md it checks.
contract PoolIdleTest is PoolTestSetup {
    uint256 internal constant BPS = 10_000;

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _setBuffer(uint256 target) internal {
        vm.prank(owner);
        settings.setCashBufferTarget(target);
    }

    function _setFee(uint16 bps) internal {
        vm.prank(owner);
        settings.setIdlePerformanceFeeBps(bps);
    }

    function _cash() internal view returns (uint256) {
        return usdc.balanceOf(address(core));
    }

    /// @dev What PoolCore's idle shares are worth now.
    function _idleValue() internal view returns (uint256) {
        return idleVault.convertToAssets(idleVault.balanceOf(address(core)));
    }

    function _juniorCapital() internal view returns (uint256) {
        return core.trancheCapital(Tranche.JUNIOR);
    }

    /// @dev SOL-14, as an equality for this PoolCore: `cash - C + idleVault.maxWithdraw(PoolCore)`.
    function _assertSOL14() internal view {
        assertEq(core.availableLiquidity(), _cash() - core.totalPendingClaims() + idleVault.maxWithdraw(address(core)));
    }

    /// @dev SOL-16: no allowance left to the idle vault or the fee escrow.
    function _assertNoAllowance() internal view {
        assertEq(usdc.allowance(address(core), address(idleVault)), 0);
        assertEq(usdc.allowance(address(core), address(escrow)), 0);
    }

    function _idleClone(PoolMockIdleVault impl, address forCore) internal returns (PoolMockIdleVault v) {
        v = PoolMockIdleVault(Clones.clone(address(impl)));
        v.initialize(forCore);
    }

    /// @dev Deposits `assets` for alice and parks all of it (buffer 0).
    function _depositAndPark(uint256 assets) internal {
        _deposit(alice, assets);
        core.rebalanceIdle();
        assertEq(core.idleAssetsBooked(), assets);
        assertEq(_cash(), 0);
    }

    // ------------------------------------------------------------------
    // rebalanceIdle: parking
    // ------------------------------------------------------------------

    /// SOL-9, SOL-16: parks exactly the cash above the buffer and leaves no allowance.
    function test_SOL9_rebalanceParksTheCashAboveTheBuffer() public {
        _deposit(alice, 1_000e6);
        _setBuffer(100e6);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(900e6, 0, 900e6);
        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsIn, 900e6);
        assertEq(assetsOut, 0);
        assertEq(_cash(), 100e6);
        assertEq(core.idleAssetsBooked(), 900e6);
        assertEq(usdc.balanceOf(address(idleVault)), 900e6);
        assertEq(_idleValue(), 900e6);
        assertEq(_juniorCapital(), 1_000e6);
        assertEq(_surplus(), 0);
        _assertNoAllowance();
        _assertSOL14();
        assertEq(core.availableLiquidity(), 1_000e6);
    }

    /// SOL-3: the cash set aside for settled claims is never parked; the buffer is counted net of it.
    function test_SOL3_rebalanceParksNetOfPendingClaims() public {
        _deposit(alice, 1_000e6);
        uint256 id = _request(alice, 300e6); // settles at once: C = 300
        assertEq(core.totalPendingClaims(), 300e6);
        _setBuffer(100e6);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(600e6, 0, 600e6);
        (uint256 assetsIn,) = core.rebalanceIdle();
        assertEq(assetsIn, 600e6);
        assertEq(_cash(), 400e6);
        assertGe(_cash(), core.totalPendingClaims());
        assertEq(_surplus(), 0);
        _assertNoAllowance();

        // The claim is paid from cash, with nothing pulled.
        vm.recordLogs();
        vm.prank(alice);
        assertEq(vault.claimRedeem(id, alice), 300e6);
        _assertNoIdleRebalanced(vm.getRecordedLogs());
        assertEq(core.idleAssetsBooked(), 600e6);
        assertEq(_cash(), 100e6);
    }

    /// SOL-3 with a buffer of 0: cash falls to exactly C, and a claim is still paid in full.
    function test_SOL3_claimIsPaidWhenEverythingElseIsParked() public {
        _deposit(alice, 1_000e6);
        uint256 id = _request(alice, 250e6);
        core.rebalanceIdle();
        assertEq(_cash(), 250e6);
        assertEq(_cash(), core.totalPendingClaims());
        assertEq(core.idleAssetsBooked(), 750e6);
        vm.prank(alice);
        assertEq(vault.claimRedeem(id, alice), 250e6);
        assertEq(usdc.balanceOf(alice), 250e6);
        assertEq(_cash(), 0);
        assertEq(core.idleAssetsBooked(), 750e6);
        assertEq(_surplus(), 0);
    }

    /// SOL-9: never more than `idleVault.maxDeposit(PoolCore)`.
    function test_SOL9_rebalanceParksNoMoreThanMaxDeposit() public {
        _deposit(alice, 1_000e6);
        idleVault.setDepositCap(250e6);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(250e6, 0, 250e6);
        (uint256 assetsIn,) = core.rebalanceIdle();
        assertEq(assetsIn, 250e6);
        assertEq(core.idleAssetsBooked(), 250e6);
        assertEq(_cash(), 750e6);
        _assertNoAllowance();
    }

    /// SOL-9 / NTC-17: while the idle vault accepts nothing, `idle` stays 0 and rebalance is a no-op.
    function test_SOL9_NTC17_nothingParkedWhileTheVaultAcceptsNothing() public {
        _deposit(alice, 1_000e6);
        idleVault.setDepositCap(0);
        vm.recordLogs();
        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(assetsIn, 0);
        assertEq(assetsOut, 0);
        assertEq(core.idleAssetsBooked(), 0);
        assertEq(_cash(), 1_000e6);
    }

    function testFuzz_SOL9_rebalanceParks(uint256 deposit, uint256 claimShares, uint256 target, uint256 cap)
        public
    {
        deposit = bound(deposit, 1, 1e15);
        claimShares = bound(claimShares, 0, deposit);
        target = bound(target, 0, 2e15);
        cap = bound(cap, 0, 2e15);
        _deposit(alice, deposit);
        if (claimShares != 0) _request(alice, claimShares);
        uint256 c = core.totalPendingClaims();
        _setBuffer(target);
        idleVault.setDepositCap(cap);

        uint256 free = _cash() - c;
        uint256 expected = free > target ? free - target : 0;
        if (expected > cap) expected = cap;

        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsIn, expected);
        assertEq(assetsOut, 0);
        assertEq(core.idleAssetsBooked(), expected);
        assertLe(core.idleAssetsBooked(), cap);
        assertGe(_cash(), c); // SOL-3
        assertEq(_surplus(), 0); // SOL-2
        _assertNoAllowance(); // SOL-16
        _assertSOL14();
    }

    // ------------------------------------------------------------------
    // rebalanceIdle: pulling
    // ------------------------------------------------------------------

    function test_SOL8_rebalancePullsToRestoreTheBuffer() public {
        _depositAndPark(1_000e6);
        _setBuffer(300e6);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(0, 300e6, 700e6);
        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsIn, 0);
        assertEq(assetsOut, 300e6);
        assertEq(_cash(), 300e6);
        assertEq(core.idleAssetsBooked(), 700e6);
        assertEq(_idleValue(), 700e6);
        assertEq(_surplus(), 0);
        _assertNoAllowance();
    }

    function test_SOL14_rebalancePullIsLimitedByMaxWithdraw() public {
        _depositAndPark(1_000e6);
        idleVault.setWithdrawCap(120e6);
        _assertSOL14();
        assertEq(core.availableLiquidity(), 120e6);
        _setBuffer(300e6);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(0, 120e6, 880e6);
        (, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsOut, 120e6);
        assertEq(_cash(), 120e6);
        assertEq(core.idleAssetsBooked(), 880e6);
    }

    /// SOL-8: a pull never takes more than `idle`, so a yield not harvested yet stays in the vault.
    function test_SOL8_rebalancePullIsLimitedByIdleAssetsBooked() public {
        _depositAndPark(1_000e6);
        usdc.mint(address(idleVault), 500e6); // yield, not harvested
        _setBuffer(1_400e6);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(0, 1_000e6, 0);
        (, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsOut, 1_000e6);
        assertEq(core.idleAssetsBooked(), 0);
        assertEq(_cash(), 1_000e6);
        assertApproxEqAbs(_idleValue(), 500e6, 1);
        assertEq(_juniorCapital(), 1_000e6);
        assertEq(_surplus(), 0);

        // NTC-17: nothing booked, nothing to pull.
        vm.recordLogs();
        (uint256 a, uint256 b) = core.rebalanceIdle();
        assertEq(a + b, 0);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    /// NTC-17: each way rebalanceIdle has nothing to do returns (0, 0), without an event.
    /// A pool with no idle strategy sets the buffer to the maximum: nothing is ever parked.
    function test_SOL9_maxBufferParksNothing() public {
        _deposit(alice, 1_000e6);
        _setBuffer(type(uint256).max);
        _assertRebalanceNoOp();
        assertEq(core.idleAssetsBooked(), 0);
        assertEq(idleVault.balanceOf(address(core)), 0);
        assertEq(core.availableLiquidity(), 1_000e6);
    }

    function test_NTC17_rebalanceNoOps() public {
        _deposit(alice, 1_000e6);

        // free == target
        _setBuffer(1_000e6);
        _assertRebalanceNoOp();

        // free < target, nothing booked
        _setBuffer(2_000e6);
        _assertRebalanceNoOp();

        // free < target, vault lets nothing out
        _setBuffer(0);
        core.rebalanceIdle();
        idleVault.setWithdrawCap(0);
        _setBuffer(500e6);
        _assertRebalanceNoOp();
        assertEq(core.idleAssetsBooked(), 1_000e6);

        // free > target, vault accepts nothing
        idleVault.setWithdrawCap(type(uint256).max);
        _setBuffer(500e6);
        core.rebalanceIdle();
        _setBuffer(0);
        idleVault.setDepositCap(0);
        _assertRebalanceNoOp();
        assertEq(_cash(), 500e6);

        // harvest with no change in value
        vm.recordLogs();
        assertEq(core.harvestIdleYield(), 0);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function _assertNoIdleRebalanced(Vm.Log[] memory logs) internal pure {
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != IPoolCore.IdleRebalanced.selector, "nothing pulled");
        }
    }

    function _assertRebalanceNoOp() internal {
        uint256 cash = _cash();
        uint256 booked = core.idleAssetsBooked();
        vm.recordLogs();
        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(vm.getRecordedLogs().length, 0);
        assertEq(assetsIn, 0);
        assertEq(assetsOut, 0);
        assertEq(_cash(), cash);
        assertEq(core.idleAssetsBooked(), booked);
    }

    function testFuzz_SOL8_rebalancePulls(uint256 deposit, uint256 target, uint256 wcap) public {
        deposit = bound(deposit, 1, 1e15);
        target = bound(target, 0, 2e15);
        wcap = bound(wcap, 0, 2e15);
        _depositAndPark(deposit);
        _setBuffer(target);
        idleVault.setWithdrawCap(wcap);
        uint256 expected = target;
        if (expected > wcap) expected = wcap;
        if (expected > deposit) expected = deposit;
        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsIn, 0);
        assertEq(assetsOut, expected);
        assertEq(core.idleAssetsBooked(), deposit - expected);
        assertEq(_idleValue(), deposit - expected); // no yield: one for one
        assertEq(_surplus(), 0);
        _assertSOL14();
    }

    // ------------------------------------------------------------------
    // _ensureCash: draws and settlements with the cash in the idle vault
    // ------------------------------------------------------------------

    function test_SOL14_drawPullsTheShortfallFromTheIdleVault() public {
        _deposit(alice, 1_000e6);
        _setBuffer(200e6);
        core.rebalanceIdle(); // cash 200, idle 800
        _assertSOL14();
        assertEq(core.availableLiquidity(), 1_000e6);

        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(0, 300e6, 500e6);
        vm.expectEmit(address(core));
        emit IPoolCore.CapitalDrawn(address(module), 500e6, block.timestamp + 30 days);
        module.draw(500e6);
        assertEq(_cash(), 0);
        assertEq(core.idleAssetsBooked(), 500e6);
        assertEq(_idleValue(), 500e6);
        assertEq(usdc.balanceOf(address(module)), 500e6);
        assertEq(core.drawnCapital(), 500e6);
        assertEq(_surplus(), 0);
        _assertSOL14();
        assertEq(core.availableLiquidity(), 500e6);

        // The rest can still be drawn, all of it from the idle vault.
        module.draw(500e6);
        assertEq(core.idleAssetsBooked(), 0);
        assertEq(_surplus(), 0);
    }

    /// SOL-14 with an illiquid idle vault: a draw above `availableLiquidity` reverts
    /// `InsufficientLiquidity(principal, available, nextMaturityDay)`.
    function test_SOL14_drawBeyondWhatTheIdleVaultLetsOutReverts() public {
        _depositAndPark(1_000e6);
        idleVault.setWithdrawCap(300e6);
        _assertSOL14();
        assertEq(core.availableLiquidity(), 300e6);
        (uint256 liquidity,) = core.drawHeadroom();
        assertEq(liquidity, 300e6);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 300e6 + 1, 300e6, 0));
        module.draw(300e6 + 1);
        module.draw(300e6);
        assertEq(core.idleAssetsBooked(), 700e6);
        assertEq(_surplus(), 0);
    }

    function test_SOL3_settlementPullsTheClaimFromTheIdleVault() public {
        _depositAndPark(1_000e6);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(0, 400e6, 600e6);
        uint256 id = _request(alice, 400e6); // settles at once
        assertEq(core.pendingClaims(id), 400e6);
        assertEq(_cash(), 400e6);
        assertEq(core.idleAssetsBooked(), 600e6);
        assertGe(_cash(), core.totalPendingClaims());
        assertEq(_surplus(), 0);
        _assertSOL14();

        vm.prank(alice);
        assertEq(vault.claimRedeem(id, alice), 400e6);
        assertEq(usdc.balanceOf(alice), 400e6);
        assertEq(_surplus(), 0);
    }

    /// The pull covers the exit fee as well as the claim.
    function test_SOL17_settlementPullsTheExitFeeToo() public {
        vm.prank(owner);
        vault.setFees(0, 50); // 0.5%
        _depositAndPark(1_000e6);
        uint256 id = _request(alice, 200e6);
        assertEq(core.pendingClaims(id), 199e6);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), 1e6);
        assertEq(core.idleAssetsBooked(), 800e6);
        assertEq(_cash(), 199e6);
        assertEq(_surplus(), 0);
        _assertNoAllowance();
    }

    /// An illiquid idle vault settles only what it lets out; the rest of the request stays queued.
    function test_SOL14_settlementIsLimitedByMaxWithdraw() public {
        _depositAndPark(1_000e6);
        idleVault.setWithdrawCap(150e6);
        uint256 id = _request(alice, 400e6);
        assertEq(core.pendingClaims(id), 150e6);
        assertEq(vault.pendingRedeemRequest(id, alice), 250e6);
        assertEq(core.idleAssetsBooked(), 850e6);
        assertEq(_cash(), 150e6);
        assertEq(_surplus(), 0);
        _assertSOL14();
    }

    function testFuzz_SOL14_drawAgainstAPartlyLiquidIdleVault(
        uint256 deposit,
        uint256 target,
        uint256 wcap,
        uint256 amount
    ) public {
        deposit = bound(deposit, 1, 1e15);
        target = bound(target, 0, deposit);
        wcap = bound(wcap, 0, 2e15);
        _deposit(alice, deposit);
        _setBuffer(target);
        core.rebalanceIdle();
        idleVault.setWithdrawCap(wcap);
        _assertSOL14();

        uint256 available = core.availableLiquidity();
        uint256 cashBefore = _cash();
        uint256 bookedBefore = core.idleAssetsBooked();
        amount = bound(amount, 1, available + 1);
        if (amount > available) {
            vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, amount, available, 0));
            module.draw(amount);
            return;
        }
        module.draw(amount);
        uint256 pulled = amount > cashBefore ? amount - cashBefore : 0;
        assertEq(core.idleAssetsBooked(), bookedBefore - pulled);
        assertEq(_cash(), cashBefore + pulled - amount);
        assertEq(_surplus(), 0);
        _assertSOL14();
    }

    // ------------------------------------------------------------------
    // harvestIdleYield
    // ------------------------------------------------------------------

    /// SOL-8, SOL-17, INV-7: the fee is rounded up, split by the registry's share (rounded down)
    /// and credited to the escrow in the same call; the net raises Junior capital.
    /// @dev The mock vault is an OpenZeppelin ERC4626, whose virtual share keeps a sliver of any
    ///      yield, so the gross yield is read from the vault, not taken as the amount minted.
    function test_SOL8_SOL17_harvestGainTakesTheFeeAndRaisesJunior() public {
        _setFee(1_000); // 10%
        registry.setShares(0, 3_000); // 30% of a performance fee to the protocol
        _deposit(alice, 1_000e6);
        _setBuffer(100e6);
        core.rebalanceIdle(); // cash 100, idle 900
        usdc.mint(address(idleVault), 102);
        uint256 gross = _idleValue() - 900e6;
        assertEq(gross, 101); // one wei to the virtual share
        uint256 fee = 11; // ceil(101 * 10%) = ceil(10.1)
        uint256 protocolPart = 3; // floor(11 * 30%) = floor(3.3)

        vm.expectEmit(address(core));
        emit IPoolCore.TrancheCapitalChanged(
            Tranche.JUNIOR, IPoolCore.CapitalChangeReason.IDLE_YIELD, int256(gross - fee), 1_000e6 + gross - fee
        );
        vm.expectEmit(address(core));
        emit IPoolCore.IdleYieldHarvested(int256(gross), fee, protocolPart, 900e6 + gross);
        assertEq(core.harvestIdleYield(), int256(gross));

        assertEq(core.idleAssetsBooked(), _idleValue()); // SOL-8
        assertEq(core.idleAssetsBooked(), 900e6 + gross);
        assertEq(escrow.poolRoleBalance(Payees.PROTOCOL_FEE), protocolPart);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), fee - protocolPart);
        assertEq(usdc.balanceOf(address(escrow)), fee);
        assertEq(_cash(), 100e6 - fee); // the fee was paid from cash
        assertEq(_juniorCapital(), 1_000e6 + gross - fee);
        assertEq(_surplus(), 0);
        _assertNoAllowance();
    }

    /// SOL-8 when the fee itself has to come out of the idle vault (no cash on PoolCore).
    function test_SOL8_harvestGainPullsTheFeeWhenCashIsShort() public {
        _setFee(1_000);
        registry.setShares(0, 5_000);
        _depositAndPark(1_000e6);
        usdc.mint(address(idleVault), 100e6);
        uint256 gross = _idleValue() - 1_000e6;
        uint256 fee = (gross * 1_000 + BPS - 1) / BPS;

        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(0, fee, 1_000e6 + gross - fee);
        assertEq(core.harvestIdleYield(), int256(gross));
        assertEq(escrow.poolRoleBalance(Payees.PROTOCOL_FEE), fee / 2);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), fee - fee / 2);
        assertEq(_cash(), 0);
        assertEq(core.idleAssetsBooked(), 1_000e6 + gross - fee);
        assertEq(_juniorCapital(), 1_000e6 + gross - fee);
        assertEq(_surplus(), 0);
        // SOL-8: immediately after the harvest, idle equals what the shares are worth.
        assertEq(core.idleAssetsBooked(), _idleValue());
        _assertNoAllowance();
    }

    function test_SOL8_harvestGainWithZeroFee() public {
        registry.setShares(0, 3_000);
        _depositAndPark(1_000e6);
        usdc.mint(address(idleVault), 77e6);
        uint256 gross = _idleValue() - 1_000e6;
        vm.recordLogs();
        assertEq(core.harvestIdleYield(), int256(gross));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].emitter != address(escrow), "no escrow credit for a zero fee");
        }
        assertEq(usdc.balanceOf(address(escrow)), 0);
        assertEq(core.idleAssetsBooked(), 1_000e6 + gross);
        assertEq(core.idleAssetsBooked(), _idleValue());
        assertEq(_juniorCapital(), 1_000e6 + gross);
        assertEq(vault.convertToAssets(1_000e6), 1_000e6 + gross);
        assertEq(_surplus(), 0);
    }

    function testFuzz_SOL8_SOL17_harvestGain(
        uint256 deposit,
        uint256 target,
        uint256 gain,
        uint16 feeBps,
        uint16 shareBps
    ) public {
        deposit = bound(deposit, 1e6, 1e15);
        target = bound(target, 0, deposit - 1); // something is parked
        gain = bound(gain, 1, 1e15);
        feeBps = uint16(bound(feeBps, 0, _bounds().maxFeeBps));
        shareBps = uint16(bound(shareBps, 0, BPS));
        _setFee(feeBps);
        registry.setShares(0, shareBps);
        _deposit(alice, deposit);
        _setBuffer(target);
        core.rebalanceIdle();
        uint256 valueBefore = _idleValue();
        uint256 bookedBefore = core.idleAssetsBooked();
        uint256 jBefore = _juniorCapital();
        usdc.mint(address(idleVault), gain);
        uint256 gross = _idleValue() - bookedBefore;
        assertLe(gross, gain + valueBefore - bookedBefore);

        uint256 fee = (gross * feeBps + BPS - 1) / BPS; // INV-7: charged amounts round up
        uint256 protocolPart = fee * shareBps / BPS;
        bool feePulled = fee > _cash();
        uint256 shareWorth = 1 + _idleValue() / idleVault.balanceOf(address(core)) + 1;

        int256 harvested = core.harvestIdleYield();
        if (feePulled) {
            // The harvest pulled its own fee from the idle vault. That withdrawal burns shares
            // rounded up, so the yield booked is the one measured before, less at most one
            // share's worth, and the fee is charged on the yield booked.
            assertGt(harvested, 0);
            assertLe(uint256(harvested), gross);
            assertLe(gross - uint256(harvested), shareWorth, "the pull's rounding is within a share");
            gross = uint256(harvested);
            fee = (gross * feeBps + BPS - 1) / BPS;
            protocolPart = fee * shareBps / BPS;
        } else {
            assertEq(harvested, int256(gross));
        }
        assertEq(core.idleAssetsBooked(), _idleValue(), "SOL-8");
        assertEq(escrow.poolRoleBalance(Payees.PROTOCOL_FEE), protocolPart);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), fee - protocolPart);
        assertEq(_juniorCapital(), jBefore + gross - fee);
        assertEq(_surplus(), 0, "SOL-2");
        _assertNoAllowance();
    }

    /// SOL-8 when the harvest pulls its own performance fee from the idle vault (cash short): the
    /// vault's `withdraw` rounds the shares it burns up, so the shares left are worth a wei less
    /// than the value before minus the fee. The harvest measures after the pull.
    /// Numbers: 1e6 deposited, buffer 1 wei (999_999 parked), fee 1 bp, 652_129_241_957_060 minted
    /// to the vault as yield.
    function test_SOL8_harvestThatPullsItsFeeLeavesIdleEqualToTheShareValue() public {
        _setFee(1);
        _deposit(alice, 1e6);
        _setBuffer(1);
        core.rebalanceIdle();
        usdc.mint(address(idleVault), 652_129_241_957_060);
        core.harvestIdleYield();
        assertEq(_cash(), 0, "the fee was pulled from the idle vault");
        assertEq(_surplus(), 0, "SOL-2");
        assertEq(core.idleAssetsBooked(), _idleValue(), "SOL-8");
    }

    /// WTF-5, WTF-13: a loss of the idle vault is taken from Junior and recorded as unrecovered;
    /// it adds nothing to `expectedRecovery`.
    function test_WTF13_harvestLossIsTakenFromJunior() public {
        _depositAndPark(1_000e6);
        idleVault.lose(100e6);
        assertEq(_juniorCapital(), 1_000e6); // nothing booked before the harvest

        vm.expectEmit(address(core));
        emit IPoolCore.TrancheCapitalChanged(Tranche.JUNIOR, IPoolCore.CapitalChangeReason.LOSS, -100e6, 900e6);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleYieldHarvested(-100e6, 0, 0, 900e6);
        assertEq(core.harvestIdleYield(), -100e6);

        assertEq(_juniorCapital(), 900e6);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 100e6);
        assertEq(core.unrecoveredLoss(Tranche.SENIOR), 0);
        assertEq(core.expectedRecovery(Tranche.JUNIOR), 0);
        assertEq(core.idleAssetsBooked(), 900e6);
        assertEq(core.idleAssetsBooked(), _idleValue());
        assertEq(vault.convertToAssets(1_000e6), 900e6); // price 0.9
        assertEq(vault.totalAssets(), 900e6);
        assertEq(escrow.totalOwed(), 0);
        assertEq(_surplus(), 0); // SOL-1 with equality, SOL-2
    }

    function testFuzz_WTF13_harvestLoss(uint256 deposit, uint256 target, uint256 loss, uint16 feeBps) public {
        deposit = bound(deposit, 1e6, 1e15);
        target = bound(target, 0, deposit - 1);
        _setFee(uint16(bound(feeBps, 0, _bounds().maxFeeBps)));
        _deposit(alice, deposit);
        _setBuffer(target);
        core.rebalanceIdle();
        uint256 booked = core.idleAssetsBooked();
        loss = bound(loss, 1, booked);
        idleVault.lose(loss);

        assertEq(core.harvestIdleYield(), -int256(loss));
        assertEq(_juniorCapital(), deposit - loss);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), loss);
        assertEq(core.expectedRecovery(Tranche.JUNIOR), 0);
        assertEq(core.idleAssetsBooked(), booked - loss);
        assertEq(core.idleAssetsBooked(), _idleValue());
        assertEq(escrow.totalOwed(), 0); // no fee on a loss
        assertEq(_surplus(), 0);
        assertEq(vault.convertToAssets(deposit), deposit - loss);
    }

    // ------------------------------------------------------------------
    // SOL-4: a direct transfer to the idle vault
    // ------------------------------------------------------------------

    /// SOL-4: a transfer to the idle vault changes no capital figure, no price, no preview; it may
    /// raise `availableLiquidity()`. SOL-8: the next harvest books it, as yield.
    function test_SOL4_directTransferToTheIdleVaultMovesNothingUntilHarvested() public {
        _deposit(alice, 1_000e6);
        module.draw(200e6);
        uint256 id = _request(alice, 100e6);
        core.rebalanceIdle(); // cash = C = 100, idle 700
        uint256 j = _juniorCapital();
        uint256 d = core.drawnCapital();
        uint256 c = core.totalPendingClaims();
        uint256 idle = core.idleAssetsBooked();
        uint256 available = core.availableLiquidity();
        uint256 price = vault.convertToAssets(1e6);
        uint256 previewDeposit = vault.previewDeposit(1e6);
        uint256 previewMint = vault.previewMint(1e6);
        uint256 total = vault.totalAssets();

        usdc.mint(address(idleVault), 50e6);

        assertEq(_juniorCapital(), j);
        assertEq(core.trancheCapital(Tranche.SENIOR), 0);
        assertEq(core.drawnCapital(), d);
        assertEq(core.totalPendingClaims(), c);
        assertEq(core.pendingClaims(id), c);
        assertEq(core.idleAssetsBooked(), idle);
        assertEq(vault.convertToAssets(1e6), price);
        assertEq(vault.previewDeposit(1e6), previewDeposit);
        assertEq(vault.previewMint(1e6), previewMint);
        assertEq(vault.totalAssets(), total);
        assertGe(core.availableLiquidity(), available);
        assertApproxEqAbs(core.availableLiquidity(), available + 50e6, 1);
        _assertSOL14();

        assertApproxEqAbs(uint256(core.harvestIdleYield()), 50e6, 1);
        assertEq(core.idleAssetsBooked(), _idleValue());
        assertApproxEqAbs(_juniorCapital(), j + 50e6, 1);
        assertEq(_surplus(), 0);
    }

    // ------------------------------------------------------------------
    // Cash sent directly to PoolCore, parked, then lost by the idle vault
    // ------------------------------------------------------------------

    /// SOL-4, SOL-10: cash sent directly to PoolCore is never parked, so the idle vault holds
    /// tranche capital only and a loss there cannot push `S + J` below `D`. (Before this rule
    /// the 100e6 below were parked and their loss was taken from Junior: J = 900e6 < D = 1_000e6.)
    function test_SOL4_SOL10_cashSentDirectlyIsNotParked() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        usdc.mint(address(core), 100e6); // a direct transfer
        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsIn + assetsOut, 0, "nothing to park: all tranche capital is drawn");
        assertEq(core.idleAssetsBooked(), 0);
        assertEq(core.availableLiquidity(), 0);
        assertEq(_cash(), 100e6);
        assertEq(_surplus(), 100e6, "SOL-2");
        assertLe(core.drawnCapital(), core.trancheCapital(Tranche.SENIOR) + _juniorCapital(), "SOL-10");
    }

    /// SOL-4: with tranche capital and a direct transfer on PoolCore, only the tranche capital
    /// is parked, and a loss of the idle vault is then covered by Junior in full.
    function test_SOL4_SOL10_onlyTrancheCapitalIsParkedAndBearsTheIdleLoss() public {
        _deposit(alice, 1_000e6);
        module.draw(600e6);
        usdc.mint(address(core), 100e6); // a direct transfer
        (uint256 assetsIn,) = core.rebalanceIdle();
        assertEq(assetsIn, 400e6);
        assertEq(_cash(), 100e6, "the direct transfer stays as cash");
        idleVault.lose(400e6);
        core.harvestIdleYield();
        assertEq(_juniorCapital(), 600e6);
        assertEq(core.drawnCapital(), 600e6, "SOL-10: D <= S + J still");
        assertEq(_surplus(), 100e6, "SOL-2");
        assertEq(core.availableLiquidity(), 0);
    }

    /// SOL-4: a draw that needs more than the free cash pulls from the idle vault and leaves the
    /// direct transfer on PoolCore, whatever the cash balance says.
    function test_SOL4_drawLeavesCashSentDirectlyOnPoolCore() public {
        _depositAndPark(1_000e6);
        usdc.mint(address(core), 300e6); // a direct transfer; cash is 300e6, none of it free
        assertEq(core.availableLiquidity(), 1_000e6);
        module.draw(250e6);
        assertEq(_cash(), 300e6, "the draw came from the idle vault");
        assertEq(core.idleAssetsBooked(), 750e6);
        assertEq(_surplus(), 300e6, "SOL-2");
        assertLe(core.idleAssetsBooked(), _juniorCapital() - core.drawnCapital(), "SOL-4: idle <= S + J - D");
    }

    /// SOL-2, SOL-4: with no tranche capital a direct transfer is not parked, so no harvest can
    /// book a loss that nobody bears.
    function test_SOL2_SOL4_noTrancheCapitalNothingParked() public {
        usdc.mint(address(core), 100e6); // a direct transfer
        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsIn + assetsOut, 0);
        assertEq(core.idleAssetsBooked(), 0);
        assertEq(core.harvestIdleYield(), 0);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 0);
        assertEq(core.availableLiquidity(), 0);
        assertEq(_surplus(), 100e6, "SOL-2");
    }

    // ------------------------------------------------------------------
    // setIdleVault
    // ------------------------------------------------------------------

    function test_SOL9_setIdleVaultNeedsTheCurrentPositionFullyPulled() public {
        _depositAndPark(1_000e6);
        PoolMockIdleVault next = _idleClone(idleVaultImpl, address(core));
        uint256 shares = idleVault.balanceOf(address(core));
        assertEq(shares, 1_000e6);

        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.IdleVaultNotEmpty.selector, address(idleVault), shares));
        core.setIdleVault(address(next));

        // Pull all but a wei: still refused.
        _setBuffer(1_000e6 - 1);
        core.rebalanceIdle();
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.IdleVaultNotEmpty.selector, address(idleVault), 1));
        core.setIdleVault(address(next));

        _setBuffer(type(uint256).max);
        core.rebalanceIdle();
        assertEq(idleVault.balanceOf(address(core)), 0);
        assertEq(core.idleAssetsBooked(), 0);
        vm.prank(owner);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleVaultChanged(address(idleVault), address(next));
        core.setIdleVault(address(next));
        assertEq(core.getTopology().idleVault, address(next));

        // The new vault takes the cash at the next rebalance.
        _setBuffer(0);
        core.rebalanceIdle();
        assertEq(next.balanceOf(address(core)), 1_000e6);
        assertEq(core.idleAssetsBooked(), 1_000e6);
        assertEq(_surplus(), 0);
    }

    /// SOL-9 checks shares only. A loss not harvested yet stays in `idle` when the position is
    /// pulled and the vault replaced, and the first harvest on the new vault books it.
    function test_SOL9_anUnharvestedLossFollowsTheBookToTheNextVault() public {
        _depositAndPark(1_000e6);
        idleVault.lose(100e6);
        _setBuffer(type(uint256).max);
        core.rebalanceIdle(); // pulls what the vault lets out: 900
        assertEq(idleVault.balanceOf(address(core)), 0);
        assertEq(core.idleAssetsBooked(), 100e6);
        assertEq(_surplus(), 0);

        PoolMockIdleVault next = _idleClone(idleVaultImpl, address(core));
        vm.prank(owner);
        core.setIdleVault(address(next));
        assertEq(core.idleAssetsBooked(), 100e6);
        assertEq(core.harvestIdleYield(), -100e6);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 100e6);
        assertEq(_juniorCapital(), 900e6);
        assertEq(core.idleAssetsBooked(), 0);
        assertEq(_surplus(), 0);
    }

    /// SOL-9 after a yield: harvest, then pull everything, and the vault can be replaced.
    function testFuzz_SOL9_setIdleVaultAfterAYieldIsHarvestedAndPulled(uint256 deposit, uint256 gain) public {
        deposit = bound(deposit, 1, 1e15);
        gain = bound(gain, 1, 1e15);
        _depositAndPark(deposit);
        usdc.mint(address(idleVault), gain);
        core.harvestIdleYield();
        _setBuffer(type(uint256).max);
        core.rebalanceIdle();
        assertEq(_surplus(), 0);

        assertEq(idleVault.balanceOf(address(core)), 0);
        PoolMockIdleVault next = _idleClone(idleVaultImpl, address(core));
        vm.prank(owner);
        core.setIdleVault(address(next));
        assertEq(core.getTopology().idleVault, address(next));
    }
}
