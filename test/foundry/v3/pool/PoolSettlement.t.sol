// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {IPoolSettings} from "contracts/interfaces/IPoolSettings.sol";
import {IV3Errors} from "contracts/interfaces/IV3Errors.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolCoreBase} from "contracts/pool/PoolCoreBase.sol";
import {PoolTestSetup} from "./PoolTestSetup.sol";
import {PoolMockRewardHook} from "./mocks/PoolMockRewardHook.sol";

/// @notice Settlement of redemption requests, the claims it books and the settlement pass.
contract PoolSettlementTest is PoolTestSetup {
    PoolMockRewardHook internal hook;

    function setUp() public override {
        hook = new PoolMockRewardHook();
        super.setUp();
    }

    function _rewardHook() internal view override returns (address) {
        return address(hook);
    }

    /// @dev A request of `shares` by alice that waits in the queue, not settled yet.
    function _queuedRequest(uint256 shares) internal returns (uint256 id) {
        queue.setFailSettlement(true);
        id = _request(alice, shares);
        queue.setFailSettlement(false);
    }

    function _assertClaims(uint256 id, uint256 pending, uint256 total) internal view {
        assertEq(core.pendingClaims(id), pending, "pendingClaims");
        assertEq(core.totalPendingClaims(), total, "totalPendingClaims");
    }

    // ------------------------------------------------------------------
    // settleRequest
    // ------------------------------------------------------------------

    function test_settleRequest_revertsForATrancheWithoutVault() public {
        _deposit(alice, 1_000e6);
        queue.setTranche(_queuedRequest(100e6), Tranche.SENIOR);

        vm.expectRevert(abi.encodeWithSelector(IPoolCore.TrancheNotConfigured.selector, Tranche.SENIOR));
        core.processRedemptions(10);
    }

    // In a Junior-only pool the liquidity always binds before the Junior minimum, so the minimum is
    // set to 120% here, which the settings refuse: of 1,000 capital with 500 drawn, Junior keeps
    // 500 * 120% = 600 and 400 settles, though the cash would pay 500.
    function test_settleRequest_isCappedByTheJuniorMinimum() public {
        _deposit(alice, 1_000e6);
        module.draw(500e6);
        uint256 id = _queuedRequest(500e6);
        vm.mockCall(
            address(settings), abi.encodeWithSelector(IPoolSettings.minJuniorRatioBps.selector), abi.encode(12_000)
        );

        (uint256 assets, uint256 shares) = core.processRedemptions(10);

        assertEq(assets, 400e6);
        assertEq(shares, 400e6);
        assertEq(vault.pendingRedeemRequest(id, alice), 100e6);
        assertEq(vault.claimableRedeemRequest(id, alice), 400e6);
        _assertClaims(id, 400e6, 400e6);
        assertEq(vault.totalSupply(), 600e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 600e6);
    }

    // 201 shares at 1 asset each, 0.5% exit fee: ceil(201 * 50 / 10,000) = 2, leaving 199.
    function test_settleRequest_exitFeeRoundsUp() public {
        vm.prank(owner);
        vault.setFees(0, 50);
        _deposit(alice, 1_000e6);
        uint256 id = _request(alice, 201);

        assertEq(core.pendingClaims(id), 199);
        assertEq(core.totalPendingClaims(), 199);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), 2);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 999_999_799);
        assertEq(vault.totalSupply(), 999_999_799);
    }

    function test_settleRequest_emitsRedemptionSettled() public {
        _deposit(alice, 1_000e6);
        vm.expectEmit(address(core));
        emit IPoolCore.RedemptionSettled(1, Tranche.JUNIOR, alice, 100e6, 100e6, 0);
        _request(alice, 100e6);
    }

    // A partial request worth zero settles nothing and emits no event.
    function test_settleRequest_zeroSettlementEmitsNothing() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        uint256 id = _queuedRequest(100e6);

        vm.recordLogs();
        (uint256 assets, uint256 shares) = core.processRedemptions(10);
        assertEq(assets, 0);
        assertEq(shares, 0);
        assertEq(vault.pendingRedeemRequest(id, alice), 100e6);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    // WTF-15: a share worth 0 is not settled, and a direct pass does not revert.
    function test_settleRequest_partialWorthZeroIsNotSettled() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        _repay(400e6, 0, 0);
        uint256 id = _request(alice, 100e6);
        _repay(1, 1, 0);

        vm.recordLogs();
        (uint256 assets, uint256 shares) = core.processRedemptions(10);
        assertEq(assets, 0);
        assertEq(shares, 0);
        assertEq(vault.pendingRedeemRequest(id, alice), 100e6);
        assertEq(vault.totalSupply(), 1_000e6);
        _assertClaims(id, 0, 0);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    // ------------------------------------------------------------------
    // Settlement passes
    // ------------------------------------------------------------------

    function test_processRedemptions_settlesTwoRequestsInOnePass() public {
        _deposit(alice, 1_000e6);
        uint256 id1 = _queuedRequest(100e6);
        uint256 id2 = _queuedRequest(200e6);

        (uint256 assets, uint256 shares) = core.processRedemptions(10);
        assertEq(assets, 300e6);
        assertEq(shares, 300e6);
        assertEq(vault.pendingRedeemRequest(id1, alice), 0);
        assertEq(vault.pendingRedeemRequest(id2, alice), 0);
        assertEq(core.pendingClaims(id1), 100e6);
        assertEq(core.pendingClaims(id2), 200e6);
        _assertClaims(id2, 200e6, 300e6);
        assertEq(vault.totalSupply(), 700e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 700e6);
    }

    function test_processRedemptions_isLimitedByMaxRequests() public {
        _deposit(alice, 1_000e6);
        uint256 id1 = _queuedRequest(100e6);
        uint256 id2 = _queuedRequest(200e6);

        (uint256 assets, uint256 shares) = core.processRedemptions(1);
        assertEq(assets, 100e6);
        assertEq(shares, 100e6);
        assertEq(vault.pendingRedeemRequest(id1, alice), 0);
        assertEq(vault.pendingRedeemRequest(id2, alice), 200e6);
        _assertClaims(id1, 100e6, 100e6);

        (assets, shares) = core.processRedemptions(1);
        assertEq(assets, 200e6);
        assertEq(shares, 200e6);
        assertEq(vault.pendingRedeemRequest(id2, alice), 0);
        _assertClaims(id2, 200e6, 300e6);
    }

    function test_processRedemptions_letsAFailedQueueRevertThrough() public {
        _deposit(alice, 1_000e6);
        queue.setFailSettlement(true);

        vm.expectRevert(bytes("settlement failed"));
        core.processRedemptions(10);
    }

    function test_deposit_swallowsAFailedSettlementPass() public {
        queue.setFailSettlement(true);
        uint256 shares = _deposit(alice, 1_000e6);
        assertEq(shares, 1_000e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_000e6);
    }

    function test_repayment_swallowsAFailedSettlementPass() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        queue.setFailSettlement(true);
        _repay(1_000e6, 1_000e6, 0);
        assertEq(core.drawnCapital(), 0);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_000e6);
    }

    // ------------------------------------------------------------------
    // payClaim
    // ------------------------------------------------------------------

    function test_payClaim_partThenRest() public {
        _deposit(alice, 1_000e6);
        uint256 id = _request(alice, 100e6);
        vm.startPrank(address(queue));
        vm.expectEmit(address(core));
        emit IPoolCore.ClaimPaid(id, alice, 40e6);
        core.payClaim(id, alice, 40e6);
        vm.stopPrank();

        assertEq(usdc.balanceOf(alice), 40e6);
        assertEq(usdc.balanceOf(address(core)), 960e6);
        _assertClaims(id, 60e6, 60e6);

        vm.startPrank(address(queue));
        vm.expectEmit(address(core));
        emit IPoolCore.ClaimPaid(id, alice, 60e6);
        core.payClaim(id, alice, 60e6);
        vm.stopPrank();

        assertEq(usdc.balanceOf(alice), 100e6);
        assertEq(usdc.balanceOf(address(core)), 900e6);
        _assertClaims(id, 0, 0);
    }

    function test_payClaim_revertsOnZeroOrAboveClaim() public {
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
    // Reentrancy
    // ------------------------------------------------------------------

    function test_settleRequest_outsideAPassReverts() public {
        vm.prank(address(queue));
        vm.expectRevert(PoolCoreBase.ReentrancyGuardReentrantCall.selector);
        core.settleRequest(1, Tranche.JUNIOR, alice, 100e6);
    }

    // The queue cannot start the settlement of a second request while one is being booked.
    function test_settleRequest_insideAnotherSettlementReverts() public {
        _deposit(alice, 1_000e6);
        uint256 id = _queuedRequest(100e6);
        hook.callOn(address(queue), abi.encodeCall(queue.callSettleRequest, (id, alice, 100e6)), alice, address(0));

        vm.expectRevert(PoolCoreBase.ReentrancyGuardReentrantCall.selector);
        core.processRedemptions(10);
    }
}
