// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IDemandBook} from "contracts/interfaces/IDemandBook.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {IRedemptionQueue} from "contracts/interfaces/IRedemptionQueue.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolTestSetup} from "./PoolTestSetup.sol";
import {PoolSameTransaction} from "./mocks/PoolSameTransaction.sol";

/// @notice Draws and what limits them: the liquidity a draw can commit, the cash reserved for
///         matured requests and settled claims, and the Junior cover, in a pool whose minimum
///         Junior ratio is 80%.
contract PoolDrawTest is PoolTestSetup {
    function _minJuniorRatioBps() internal pure override returns (uint16) {
        return 8_000;
    }

    function _assertHeadroom(uint256 liquidity, uint256 juniorCover) internal view {
        (uint256 l, uint256 j) = core.drawHeadroom();
        assertEq(l, liquidity, "liquidity");
        assertEq(j, juniorCover, "juniorCover");
    }

    // ------------------------------------------------------------------
    // drawCapital
    // ------------------------------------------------------------------

    // Junior cover is J * 10,000 / 8,000 - D: 1,250 before the draw, 250 after.
    function test_draw_ofAllTheLiquidity() public {
        _deposit(alice, 1_000e6);
        _assertHeadroom(1_000e6, 1_250e6);

        module.draw(1_000e6);

        assertEq(core.drawnCapital(), 1_000e6);
        assertEq(core.drawnCapitalOf(address(module)), 1_000e6);
        assertEq(usdc.balanceOf(address(module)), 1_000e6);
        _assertHeadroom(0, 250e6);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 1e6, 0, 0));
        module.draw(1e6);
    }

    function test_drawHeadroom_afterAPartialDraw() public {
        _deposit(alice, 1_000e6);
        module.draw(400e6);
        _assertHeadroom(600e6, 850e6);
    }

    function test_draw_addsToTheModulesDrawnCapital() public {
        _deposit(alice, 1_000e6);
        module.draw(12);
        module.draw(10);
        assertEq(core.drawnCapital(), 22);
        assertEq(core.drawnCapitalOf(address(module)), 22);
    }

    function test_draw_tellsTheDemandBookTheModuleAndThePrincipal() public {
        _deposit(alice, 1_000e6);
        vm.expectCall(address(book), abi.encodeCall(IDemandBook.onDraw, (address(module), 123e6)));
        module.draw(123e6);
    }

    function test_draw_releasesTheLock() public {
        _deposit(alice, 1_000e6);
        new PoolSameTransaction().drawThenSettle(module, core, 100e6);
        assertEq(core.drawnCapital(), 100e6);
    }

    function test_draw_withEnoughCashPullsNothingFromTheIdleVault() public {
        _deposit(alice, 1_000e6);
        vm.expectCall(address(idleVault), abi.encodeWithSelector(IERC4626.withdraw.selector), 0);
        module.draw(1_000e6);
    }

    // ------------------------------------------------------------------
    // Cash reserved for matured requests and settled claims
    // ------------------------------------------------------------------

    function test_draw_leavesTheValueOfMaturedRequests() public {
        vm.warp(10 days);
        _deposit(alice, 1_000e6);
        queue.setFailSettlement(true);
        _request(alice, 400e6);
        _assertHeadroom(600e6, 1_250e6);

        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 601e6, 600e6, 10));
        module.draw(601e6);
        module.draw(600e6);

        assertEq(core.drawnCapital(), 600e6);
        _assertHeadroom(0, 650e6);
    }

    function test_draw_whenMaturedRequestsExceedTheLiquidity() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        vm.warp(10 days);
        queue.setFailSettlement(true);
        _request(alice, 400e6);

        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 1e6, 0, 10));
        module.draw(1e6);
        _assertHeadroom(0, 250e6);
    }

    function test_drawHeadroom_ofATrancheWithoutCapital() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        _repay(1_000e6, 0, 0);
        _request(alice, 100e6);

        _assertHeadroom(0, 0);
    }

    // A timestamp above 2^32.
    function test_drawHeadroom_farInTheFuture() public {
        vm.warp(10_000_000_000);
        _deposit(alice, 1_000e6);
        queue.setFailSettlement(true);
        _request(alice, 400e6);

        _assertHeadroom(600e6, 1_250e6);
    }

    // A request to switch needs no cash: of 400 matured shares, 100 are switches.
    function test_draw_reservesNothingForRequestsToSwitch() public {
        _deposit(alice, 1_000e6);
        vm.mockCall(
            address(queue), abi.encodeWithSelector(IRedemptionQueue.pendingSharesMaturingBy.selector), abi.encode(400e6)
        );
        vm.mockCall(
            address(queue),
            abi.encodeWithSelector(IRedemptionQueue.pendingSwitchSharesMaturingBy.selector),
            abi.encode(100e6)
        );
        _assertHeadroom(700e6, 1_250e6);

        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 701e6, 700e6, 0));
        module.draw(701e6);
        module.draw(700e6);
        assertEq(core.drawnCapital(), 700e6);
    }

    function test_draw_leavesTheCashOfSettledClaims() public {
        _deposit(alice, 1_000e6);
        uint256 id = _request(alice, 300e6);
        assertEq(core.pendingClaims(id), 300e6);
        _assertHeadroom(700e6, 875e6);

        module.draw(700e6);

        assertEq(usdc.balanceOf(address(core)), 300e6);
        assertEq(core.totalPendingClaims(), 300e6);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 1e6, 0, 0));
        module.draw(1e6);
    }

    // Yield the idle vault has not paid out yet is not lent: 1,500 parked, worth 1,800.
    function test_draw_isLimitedToTheUndrawnCapital() public {
        _deposit(alice, 2_000e6);
        module.draw(500e6);
        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsIn, 1_500e6);
        assertEq(assetsOut, 0);
        usdc.mint(address(idleVault), 300e6);
        assertEq(core.availableLiquidity(), 1_799_999_999);
        _assertHeadroom(1_500e6, 2_000e6);

        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 1_501e6, 1_500e6, 0));
        module.draw(1_501e6);
        module.draw(1_500e6);

        assertEq(core.drawnCapital(), 2_000e6);
        assertEq(core.idleAssetsBooked(), 0);
        assertEq(usdc.balanceOf(address(idleVault)), 300e6);
    }
}
