// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test, console} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {AaveIdleVault} from "contracts/AaveIdleVault.sol";
import {IAaveV3Pool, IAaveV3AToken} from "contracts/interfaces/external/IAaveV3.sol";

/// @dev Aave's `onlyPoolConfigurator` setter, used to pause, freeze or cap the reserve. The
///      struct is part of the function selector, so it is declared as Aave declares it.
interface IAavePoolConfigurable {
    struct ReserveConfigurationMap {
        uint256 data;
    }

    function setConfiguration(address asset, ReserveConfigurationMap calldata configuration) external;
}

// ============ Fork Tests: AaveIdleVault on Aave V3 USDC (Ethereum mainnet) ============
// Run with: make test_fork ETH_RPC_URL=<your-mainnet-rpc-url>
// Addresses: @bgd-labs/aave-address-book 4.44.22, AaveV3Ethereum (POOL, POOL_CONFIGURATOR,
// ASSETS.USDC.UNDERLYING and A_TOKEN).

contract TestAaveIdleVaultFork is Test {
    IAaveV3Pool constant POOL = IAaveV3Pool(0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2);
    address constant POOL_CONFIGURATOR = 0x64b761D848206f447Fe2dd461b0c635Ec39EbB27;
    IERC20 constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    address constant A_USDC = 0x98C23E9d8f34FEFb1B7BD6a91B7FF122F4e16F5c;

    uint256 constant FROZEN_BIT = 1 << 57;
    uint256 constant PAUSED_BIT = 1 << 60;
    uint256 constant SUPPLY_CAP_MASK = ((1 << 36) - 1) << 116;

    address poolCore = makeAddr("poolCore");
    AaveIdleVault implementation;
    AaveIdleVault idle;

    function setUp() public {
        console.log("fork block", block.number);
        implementation = new AaveIdleVault(USDC, POOL);
        idle = AaveIdleVault(Clones.clone(address(implementation)));
        idle.initialize(poolCore);
        vm.prank(poolCore);
        USDC.approve(address(idle), type(uint256).max);
    }

    function _park(uint256 amount) internal {
        deal(address(USDC), poolCore, amount);
        vm.prank(poolCore);
        idle.deposit(amount, poolCore);
    }

    function _setConfig(uint256 config) internal {
        vm.prank(POOL_CONFIGURATOR);
        IAavePoolConfigurable(address(POOL))
            .setConfiguration(address(USDC), IAavePoolConfigurable.ReserveConfigurationMap(config));
    }

    function _value() internal view returns (uint256) {
        return idle.convertToAssets(idle.balanceOf(poolCore));
    }

    function test_fork_readsTheATokenOfUsdc() public view {
        assertEq(address(idle.A_TOKEN()), A_USDC);
        assertEq(idle.asset(), address(USDC));
        assertEq(idle.decimals(), 6);
    }

    /// Park, earn a month of Aave interest, exit in full: every share burnt.
    function test_fork_depositYieldAndFullExit() public {
        uint256 amount = 1_000_000e6;
        // Room under the cap may be smaller than the amount on some blocks.
        uint256 room = idle.maxDeposit(poolCore);
        if (room < amount) amount = room;
        assertGt(amount, 1e6, "no room under the USDC supply cap at this block");
        _park(amount);
        assertApproxEqAbs(idle.totalAssets(), amount, 2);
        assertEq(USDC.balanceOf(address(idle)), 0);

        vm.warp(block.timestamp + 30 days);
        uint256 value = _value();
        assertGt(value, amount);
        console.log("30-day yield on 1M USDC", value - amount);

        uint256 all = idle.maxWithdraw(poolCore);
        assertEq(all, value);
        vm.prank(poolCore);
        idle.withdraw(all, poolCore, poolCore);
        assertEq(idle.balanceOf(poolCore), 0);
        assertEq(USDC.balanceOf(poolCore), all);
    }

    /// Rounding on real Aave: a partial withdrawal leaves no more value than before minus what was
    /// paid (what `harvestIdleYield` relies on).
    function testFuzz_fork_partialWithdrawRounding(uint256 amount, uint256 out, uint256 dt) public {
        amount = bound(amount, 1e6, 10_000_000e6);
        if (amount > idle.maxDeposit(poolCore)) return;
        _park(amount);
        vm.warp(block.timestamp + bound(dt, 1, 365 days));
        uint256 before = _value();
        out = bound(out, 1, idle.maxWithdraw(poolCore));
        vm.prank(poolCore);
        idle.withdraw(out, poolCore, poolCore);
        assertLe(_value() + out, before);
    }

    /// maxWithdraw never exceeds what Aave holds for the reserve.
    function test_fork_maxWithdrawIsBoundedByAaveLiquidity() public {
        _park(1_000e6);
        uint256 liquidity = POOL.getVirtualUnderlyingBalance(address(USDC));
        assertLe(idle.maxWithdraw(poolCore), liquidity);
        assertLe(idle.maxWithdraw(poolCore), USDC.balanceOf(A_USDC));
    }

    /// The supply-cap room is what Aave accepts: depositing it works, and what is left afterwards
    /// is rounding, so anyone supplying a few units more is refused by Aave itself. The room is
    /// below the 1,000 USDC that Aave's stored figures show: a supply first accrues to the
    /// treasury its part of the debt interest since the reserve's last update, and the room
    /// leaves that out.
    function test_fork_maxDepositIsExactlyTheRoomUnderTheSupplyCap() public {
        uint256 config = POOL.getConfiguration(address(USDC));
        uint256 supplied =
            IAaveV3AToken(A_USDC).scaledTotalSupply() + POOL.getReserveData(address(USDC)).accruedToTreasury;
        supplied = supplied * POOL.getReserveNormalizedIncome(address(USDC)) / 1e27;
        // A cap 1,000 USDC above what is supplied now.
        uint256 cap = supplied / 1e6 + 1_000;
        _setConfig((config & ~SUPPLY_CAP_MASK) | (cap << 116));

        uint256 room = idle.maxDeposit(poolCore);
        console.log("room under a cap 1,000 USDC above the stored supply", room);
        assertGt(room, 900e6);
        assertLe(room, 1_000e6);
        _park(room);
        uint256 left = idle.maxDeposit(poolCore);
        assertLe(left, 8);

        address other = makeAddr("other");
        deal(address(USDC), other, left + 8);
        vm.startPrank(other);
        USDC.approve(address(POOL), left + 8);
        vm.expectRevert();
        POOL.supply(address(USDC), left + 8, other, 0);
        vm.stopPrank();
    }

    function test_fork_pausedReserve_nothingInNothingOut() public {
        _park(1_000e6);
        uint256 config = POOL.getConfiguration(address(USDC));
        _setConfig(config | PAUSED_BIT);
        assertEq(idle.maxDeposit(poolCore), 0);
        assertEq(idle.maxWithdraw(poolCore), 0);
        assertEq(idle.maxRedeem(poolCore), 0);
        assertApproxEqAbs(_value(), 1_000e6, 2); // still readable
        // Aave itself refuses: the limit is not stricter than needed.
        vm.prank(address(idle));
        vm.expectRevert();
        POOL.withdraw(address(USDC), 1, address(idle));
    }

    function test_fork_frozenReserve_noDepositButExit() public {
        _park(1_000e6);
        uint256 config = POOL.getConfiguration(address(USDC));
        _setConfig(config | FROZEN_BIT);
        assertEq(idle.maxDeposit(poolCore), 0);
        uint256 all = idle.maxWithdraw(poolCore);
        assertGt(all, 0);
        vm.prank(poolCore);
        idle.withdraw(all, poolCore, poolCore);
        assertEq(idle.balanceOf(poolCore), 0);
    }
}
