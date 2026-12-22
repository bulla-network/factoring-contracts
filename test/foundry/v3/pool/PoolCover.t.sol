// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {ITrancheVault} from "contracts/interfaces/ITrancheVault.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolCoreBase} from "contracts/pool/PoolCoreBase.sol";
import {PoolTestSetup} from "./PoolTestSetup.sol";
import {PoolMockCreditModule} from "./mocks/PoolMockCreditModule.sol";
import {PoolMockDemandBook} from "./mocks/PoolMockDemandBook.sol";
import {PoolMockRewardHook} from "./mocks/PoolMockRewardHook.sol";

/// @notice `bookCover`, the fills that reach it and the calls PoolCore refuses while a cover or a
///         settlement is booked, against a demand book and a reward hook stand-in.
contract PoolCoverTest is PoolTestSetup {
    PoolMockDemandBook internal mockBook;
    PoolMockRewardHook internal hook;

    function setUp() public override {
        mockBook = new PoolMockDemandBook();
        hook = new PoolMockRewardHook();
        super.setUp();
    }

    function _demandBook() internal view override returns (address) {
        return address(mockBook);
    }

    function _rewardHook() internal view override returns (address) {
        return address(hook);
    }

    function _queueCover(Tranche tranche, uint256 assets) internal {
        mockBook.queueCover(tranche, assets);
        usdc.mint(address(mockBook), assets);
    }

    // Cover shares are priced like a deposit made after the depositor's own, and added to the
    // shares the deposit reports.
    function test_deposit_coverIsPricedAfterTheDepositAndAddedToItsShares() public {
        _deposit(alice, 1_000e6);
        module.setAccruedProfits(250e6);
        _queueCover(Tranche.JUNIOR, 100e6);

        usdc.mint(bob, 500e6);
        vm.startPrank(bob);
        usdc.approve(address(vault), 500e6);
        vm.expectEmit(address(core));
        emit IPoolCore.TrancheCapitalChanged(
            Tranche.JUNIOR, IPoolCore.CapitalChangeReason.DEMAND_COVER, 100e6, 1_600e6
        );
        // Own shares: 500 * 1,000 / 1,250 = 400. Cover: 100 * 1,400 / 1,750 = 80.
        uint256 shares = vault.deposit(500e6, bob);
        vm.stopPrank();

        assertEq(shares, 480e6);
        assertEq(vault.balanceOf(bob), 480e6);
        assertEq(vault.totalSupply(), 1_480e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_600e6);
        assertEq(usdc.balanceOf(address(mockBook)), 0);
        assertEq(usdc.balanceOf(address(core)), 1_600e6);
    }

    function test_deposit_twoCoversInOneFill() public {
        _queueCover(Tranche.JUNIOR, 100e6);
        _queueCover(Tranche.JUNIOR, 50e6);

        assertEq(_deposit(alice, 1_000e6), 1_150e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_150e6);
        assertEq(usdc.balanceOf(address(core)), 1_150e6);
    }

    function test_bookCover_ofZeroMintsNothing() public {
        _queueCover(Tranche.JUNIOR, 0);

        vm.expectCall(address(vault), abi.encodeWithSelector(ITrancheVault.mintForCover.selector), 0);
        assertEq(_deposit(alice, 1_000e6), 1_000e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_000e6);
    }

    function test_bookCover_revertsForATrancheWithoutVault() public {
        _queueCover(Tranche.SENIOR, 100e6);
        usdc.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdc.approve(address(vault), 1_000e6);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.TrancheNotConfigured.selector, Tranche.SENIOR));
        vault.deposit(1_000e6, alice);
        vm.stopPrank();
    }

    function test_processDemands_booksTheCoverForTheCaller() public {
        _deposit(alice, 1_000e6);
        _queueCover(Tranche.JUNIOR, 100e6);

        vm.prank(bob);
        (uint256 coverShares,) = core.processDemands(1);

        assertEq(coverShares, 100e6);
        assertEq(vault.balanceOf(bob), 100e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_100e6);
    }

    // A cover into a tranche that lost all its capital would be a gift to its holders.
    function test_processDemands_revertsWhenTheTrancheHasNoValue() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        _repay(1_000e6, 0, 0);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 0);
        _queueCover(Tranche.JUNIOR, 100e6);

        vm.expectRevert(abi.encodeWithSelector(IPoolCore.TrancheHasNoValue.selector, Tranche.JUNIOR));
        core.processDemands(1);
    }

    // The one call into PoolCore a fill allows is a draw, and the fill goes on after it.
    function test_fill_allowsADrawAndGoesOn() public {
        _deposit(alice, 1_000e6);
        mockBook.callOnFill(address(module), abi.encodeCall(PoolMockCreditModule.draw, (300e6)));
        _queueCover(Tranche.JUNIOR, 100e6);

        vm.prank(bob);
        (uint256 coverShares,) = core.processDemands(1);

        assertEq(core.drawnCapital(), 300e6);
        assertEq(usdc.balanceOf(address(module)), 300e6);
        assertEq(coverShares, 100e6);
    }

    function test_fill_refusesTheSettlementOfARequest() public {
        _deposit(alice, 1_000e6);
        queue.setFailSettlement(true);
        uint256 id = _request(alice, 100e6);
        queue.setFailSettlement(false);
        mockBook.callOnFill(address(queue), abi.encodeCall(queue.callSettleRequest, (id, alice, 100e6)));

        vm.expectRevert(PoolCoreBase.ReentrancyGuardReentrantCall.selector);
        core.processDemands(1);
    }

    function test_bookCover_refusesADrawDuringTheMintOfCoverShares() public {
        _deposit(alice, 1_000e6);
        _queueCover(Tranche.JUNIOR, 100e6);
        hook.callOn(address(module), abi.encodeCall(PoolMockCreditModule.draw, (1)), address(0), bob);

        vm.prank(bob);
        vm.expectRevert(PoolCoreBase.ReentrancyGuardReentrantCall.selector);
        core.processDemands(1);
    }

    function test_settlement_refusesADrawDuringTheShareBurn() public {
        _deposit(alice, 1_000e6);
        queue.setFailSettlement(true);
        _request(alice, 400e6);
        queue.setFailSettlement(false);
        hook.callOn(address(module), abi.encodeCall(PoolMockCreditModule.draw, (1)), alice, address(0));

        vm.expectRevert(PoolCoreBase.ReentrancyGuardReentrantCall.selector);
        core.processRedemptions(1);
    }
}
