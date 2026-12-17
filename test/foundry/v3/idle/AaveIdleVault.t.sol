// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {AaveIdleVault} from "contracts/AaveIdleVault.sol";
import {IAaveV3Pool} from "contracts/interfaces/external/IAaveV3.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {MockUSDC} from "contracts/mocks/MockUSDC.sol";
import {MockAavePool, MockAToken} from "./mocks/MockAave.sol";

/// @notice AaveIdleVault against a mock Aave V3 Pool with Aave V3.6 rounding and checks.
contract AaveIdleVaultTest is Test {
    uint256 internal constant RAY = 1e27;

    address poolCore = makeAddr("poolCore");
    address stranger = makeAddr("stranger");
    address borrower = makeAddr("borrower");
    MockUSDC usdc;
    MockAavePool aave;
    MockAToken aToken;
    AaveIdleVault implementation;
    AaveIdleVault idle;

    function setUp() public {
        usdc = new MockUSDC();
        aave = new MockAavePool(IERC20(address(usdc)), 6);
        aToken = aave.A_TOKEN();
        implementation = new AaveIdleVault(IERC20(address(usdc)), IAaveV3Pool(address(aave)));
        idle = _cloneFor(poolCore);
        vm.prank(poolCore);
        usdc.approve(address(idle), type(uint256).max);
    }

    function _cloneFor(address core) internal returns (AaveIdleVault v) {
        v = AaveIdleVault(Clones.clone(address(implementation)));
        v.initialize(core);
    }

    function _park(uint256 amount) internal returns (uint256 shares) {
        usdc.mint(poolCore, amount);
        vm.prank(poolCore);
        shares = idle.deposit(amount, poolCore);
    }

    /// @dev Raises the index by `bps` and funds the yield, as borrowers' interest would.
    function _accrue(uint256 bps) internal {
        uint256 before = aToken.balanceOf(address(idle));
        aave.setIndex(aave.index() * (10_000 + bps) / 10_000);
        uint256 gain = aToken.balanceOf(address(idle)) - before;
        usdc.mint(address(this), gain + 1);
        usdc.approve(address(aave), gain + 1);
        aave.fundYield(gain + 1);
    }

    function _value() internal view returns (uint256) {
        return idle.convertToAssets(idle.balanceOf(poolCore));
    }

    // ------------------------------------------------------------------
    // Deployment
    // ------------------------------------------------------------------

    function test_constructor_rejectsZeroAndUnlistedAssets() public {
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new AaveIdleVault(IERC20(address(0)), IAaveV3Pool(address(aave)));
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new AaveIdleVault(IERC20(address(usdc)), IAaveV3Pool(address(0)));
        // An asset the Aave Pool does not list has no aToken. The token is deployed before the expectation:
        // its creation is a call too, and the expectation is about the vault's.
        IERC20 unlisted = IERC20(address(new MockUSDC()));
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new AaveIdleVault(unlisted, IAaveV3Pool(address(aave)));
    }

    function test_constructor_readsTheATokenFromTheAavePool() public view {
        assertEq(address(implementation.AAVE_POOL()), address(aave));
        assertEq(address(implementation.A_TOKEN()), address(aToken));
        assertEq(address(idle.A_TOKEN()), address(aToken)); // immutables reach the clone
        assertEq(idle.asset(), address(usdc));
        assertEq(idle.decimals(), 6);
        assertEq(idle.name(), "Bulla Aave idle vault");
        assertEq(idle.symbol(), "bAAVE");
    }

    function test_initialize_bindsACloneOnce_andNotTheImplementation() public {
        assertEq(idle.poolCore(), poolCore);
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        idle.initialize(stranger);
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        implementation.initialize(poolCore);
        assertEq(implementation.poolCore(), address(0));
        AaveIdleVault fresh = AaveIdleVault(Clones.clone(address(implementation)));
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        fresh.initialize(address(0));
    }

    // ------------------------------------------------------------------
    // Deposit and withdraw
    // ------------------------------------------------------------------

    function test_deposit_suppliesEverythingToAave() public {
        uint256 shares = _park(1_000e6);
        assertEq(shares, 1_000e6); // one to one into an empty vault
        assertEq(idle.balanceOf(poolCore), 1_000e6);
        assertEq(aToken.balanceOf(address(idle)), 1_000e6);
        assertEq(idle.totalAssets(), 1_000e6);
        assertEq(usdc.balanceOf(address(idle)), 0);
        assertEq(usdc.balanceOf(address(aToken)), 1_000e6);
        assertEq(usdc.allowance(address(idle), address(aave)), 0);
        assertEq(_value(), 1_000e6);
    }

    function test_withdraw_takesTheAssetsBackFromAave() public {
        _park(1_000e6);
        address receiver = makeAddr("receiver");
        vm.prank(poolCore);
        uint256 burnt = idle.withdraw(400e6, receiver, poolCore);
        assertEq(burnt, 400e6);
        assertEq(usdc.balanceOf(receiver), 400e6);
        assertEq(idle.totalAssets(), 600e6);
        assertEq(usdc.balanceOf(address(idle)), 0);

        vm.prank(poolCore);
        assertEq(idle.redeem(600e6, poolCore, poolCore), 600e6);
        assertEq(idle.totalSupply(), 0);
        assertEq(usdc.balanceOf(poolCore), 600e6);
    }

    /// A wei Aave would refuse (it rounds to no aToken) is kept, not supplied, so the deposit
    /// does not revert; its value is not counted.
    function test_aDepositTooSmallForAaveStaysInTheVault() public {
        _park(1_000e6);
        aave.setIndex(RAY * 11 / 10);
        uint256 aBefore = aToken.balanceOf(address(idle));
        _park(1);
        assertEq(aToken.balanceOf(address(idle)), aBefore);
        assertEq(usdc.balanceOf(address(idle)), 1);
        assertEq(idle.totalAssets(), aBefore + 1); // counted
        assertEq(usdc.allowance(address(idle), address(aave)), 0);
        _park(2); // two wei make one scaled unit at this index
        assertGt(aToken.balanceOf(address(idle)), aBefore);
    }

    /// A one-wei first deposit is worth one wei and can be taken out again: the share it got is
    /// burnt, so the vault can be replaced (SOL-9).
    function test_aOneWeiFirstDepositCanBeWithdrawn() public {
        aave.setIndex(RAY * 11 / 10);
        _park(1);
        assertEq(_value(), 1);
        assertEq(idle.maxWithdraw(poolCore), 1);
        vm.prank(poolCore);
        idle.withdraw(1, poolCore, poolCore);
        assertEq(idle.balanceOf(poolCore), 0);
        assertEq(usdc.balanceOf(poolCore), 1);
    }

    /// The vault's own cash is paid out first; Aave is asked only for the rest.
    function test_withdrawPaysTheVaultsCashFirst() public {
        _park(1_000e6);
        usdc.mint(address(idle), 10e6); // a transfer to the vault: counted, as yield
        assertEq(idle.totalAssets(), 1_010e6);
        aave.borrow(borrower, 1_000e6); // Aave can pay nothing now
        assertEq(idle.maxWithdraw(poolCore), 10e6);
        vm.prank(poolCore);
        idle.withdraw(10e6, poolCore, poolCore);
        assertEq(usdc.balanceOf(poolCore), 10e6);
        assertEq(aToken.balanceOf(address(idle)), 1_000e6);
    }

    function test_zeroAmountsDoNotCallAave() public {
        vm.prank(poolCore);
        assertEq(idle.deposit(0, poolCore), 0);
        _park(10e6);
        vm.prank(poolCore);
        assertEq(idle.withdraw(0, poolCore, poolCore), 0);
    }

    // ------------------------------------------------------------------
    // Access (ACL-15)
    // ------------------------------------------------------------------

    function test_ACL15_onlyThePoolCoreDeposits_andOnlyForItself() public {
        assertEq(idle.maxDeposit(stranger), 0);
        assertEq(idle.maxMint(stranger), 0);
        assertEq(idle.maxDeposit(poolCore), type(uint256).max);
        assertEq(idle.maxMint(poolCore), type(uint256).max);

        usdc.mint(stranger, 10e6);
        vm.startPrank(stranger);
        usdc.approve(address(idle), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxDeposit.selector, stranger, 1, 0));
        idle.deposit(1, stranger);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxMint.selector, stranger, 1, 0));
        idle.mint(1, stranger);
        // For the PoolCore, but from someone else.
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, stranger, PoolRoles.POOL_CORE));
        idle.deposit(1, poolCore);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, stranger, PoolRoles.POOL_CORE));
        idle.mint(1, poolCore);
        vm.stopPrank();

        // The PoolCore for someone else.
        usdc.mint(poolCore, 1);
        vm.prank(poolCore);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxDeposit.selector, stranger, 1, 0));
        idle.deposit(1, stranger);
    }

    function test_ACL15_noOneElseWithdrawsThePoolCoresShares() public {
        _park(100e6);
        vm.prank(stranger);
        vm.expectRevert(); // no allowance
        idle.withdraw(1, stranger, poolCore);
        assertEq(idle.maxWithdraw(stranger), 0);
        assertEq(idle.maxRedeem(stranger), 0);
    }

    // ------------------------------------------------------------------
    // Yield and loss
    // ------------------------------------------------------------------

    function test_yieldAccruesToThePoolCoresShares() public {
        _park(1_000e6);
        _accrue(500); // +5%
        assertEq(idle.totalAssets(), 1_050e6);
        // One virtual share keeps a sliver of the yield.
        assertApproxEqAbs(_value(), 1_050e6, 1);
        assertLe(_value(), 1_050e6);

        uint256 all = idle.maxWithdraw(poolCore);
        vm.prank(poolCore);
        idle.withdraw(all, poolCore, poolCore);
        assertEq(idle.balanceOf(poolCore), 0); // every share burnt (SOL-9 needs it)
        assertEq(usdc.balanceOf(poolCore), all);
    }

    function test_aLossLowersTheValueOfTheShares() public {
        _park(1_000e6);
        aave.setIndex(RAY * 9 / 10);
        assertEq(idle.totalAssets(), 900e6);
        assertApproxEqAbs(_value(), 900e6, 1);
        assertEq(idle.maxWithdraw(poolCore), _value());
    }

    /// Rounding: a withdrawal burns shares rounded up, so what the shares left are worth plus
    /// what was paid is never more than what they were worth before (`harvestIdleYield` relies
    /// on it).
    function testFuzz_withdrawRoundsInTheVaultsFavour(uint256 amount, uint256 indexBps, uint256 out) public {
        amount = bound(amount, 1e6, 1e15);
        _park(amount);
        aave.setIndex(RAY * bound(indexBps, 10_000, 30_000) / 10_000 + 7);
        usdc.mint(address(this), amount * 3);
        usdc.approve(address(aave), amount * 3);
        aave.fundYield(amount * 3);

        uint256 before = _value();
        out = bound(out, 1, idle.maxWithdraw(poolCore));
        uint256 sharesBurnt = idle.previewWithdraw(out);
        vm.prank(poolCore);
        assertEq(idle.withdraw(out, poolCore, poolCore), sharesBurnt);
        assertLe(_value() + out, before);
        assertEq(usdc.balanceOf(poolCore), out);
    }

    /// A full exit: `maxWithdraw` burns every share as long as a share is worth a unit.
    function testFuzz_fullExitBurnsEveryShare(uint256 amount, uint256 indexBps) public {
        amount = bound(amount, 10, 1e15);
        aave.setIndex(RAY * bound(indexBps, 10_000, 20_000) / 10_000 + 3);
        _park(amount);
        vm.warp(block.timestamp + 1);
        _accrue(1);
        uint256 all = idle.maxWithdraw(poolCore);
        vm.prank(poolCore);
        idle.withdraw(all, poolCore, poolCore);
        assertEq(idle.balanceOf(poolCore), 0);
    }

    /// aTokens donated to an empty vault do not round the next deposit's shares down: they go to
    /// what those shares are worth.
    function test_aDonationToAnEmptyVaultIsTheNextDepositsYield() public {
        usdc.mint(stranger, 5_000e6);
        vm.startPrank(stranger);
        usdc.approve(address(aave), type(uint256).max);
        aave.supply(address(usdc), 5_000e6, stranger, 0);
        aToken.transfer(address(idle), 5_000e6);
        vm.stopPrank();

        assertEq(_park(1_000e6), 1_000e6);
        assertGe(_value(), 1_000e6);
        assertApproxEqAbs(_value(), 6_000e6, 6);
    }

    // ------------------------------------------------------------------
    // Aave limits: liquidity, pause, freeze, supply cap (SOL-9, SOL-14)
    // ------------------------------------------------------------------

    function test_SOL14_maxWithdrawIsWhatAaveCanPayNow() public {
        _park(1_000e6);
        aave.borrow(borrower, 700e6);
        assertEq(idle.maxWithdraw(poolCore), 300e6);
        assertEq(idle.maxRedeem(poolCore), idle.convertToShares(300e6));

        vm.prank(poolCore);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxWithdraw.selector, poolCore, 300e6 + 1, 300e6));
        idle.withdraw(300e6 + 1, poolCore, poolCore);
        vm.prank(poolCore);
        idle.withdraw(300e6, poolCore, poolCore);
        assertEq(idle.maxWithdraw(poolCore), 0);
        assertEq(_value(), 700e6);
    }

    /// The aToken's own balance bounds it too (cash taken out without passing Aave's accounting).
    function test_SOL14_maxWithdrawIsBoundedByTheATokensCash() public {
        _park(1_000e6);
        vm.prank(address(aave));
        aToken.lend(borrower, 600e6);
        assertEq(idle.maxWithdraw(poolCore), 400e6);
    }

    function test_aaveThatPaysLessThanAskedReverts() public {
        _park(1_000e6);
        aave.setShortPay(1);
        vm.prank(poolCore);
        vm.expectRevert(abi.encodeWithSelector(AaveIdleVault.AaveWithdrawalMismatch.selector, 100e6, 100e6 - 1));
        idle.withdraw(100e6, poolCore, poolCore);
    }

    function test_SOL9_SOL14_pausedReserve_noDepositNoWithdrawal() public {
        _park(1_000e6);
        aave.setFlags(true, false, true);
        assertEq(idle.maxDeposit(poolCore), 0);
        assertEq(idle.maxMint(poolCore), 0);
        assertEq(idle.maxWithdraw(poolCore), 0);
        assertEq(idle.maxRedeem(poolCore), 0);
        assertEq(_value(), 1_000e6); // the value is still read

        usdc.mint(poolCore, 1);
        vm.prank(poolCore);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxDeposit.selector, poolCore, 1, 0));
        idle.deposit(1, poolCore);
    }

    function test_SOL9_frozenReserve_noDepositButWithdrawals() public {
        _park(1_000e6);
        aave.setFlags(true, true, false);
        assertEq(idle.maxDeposit(poolCore), 0);
        assertEq(idle.maxWithdraw(poolCore), 1_000e6);
        vm.prank(poolCore);
        idle.withdraw(1_000e6, poolCore, poolCore);
        assertEq(idle.balanceOf(poolCore), 0);
    }

    function test_SOL9_SOL14_inactiveReserve_nothing() public {
        _park(1_000e6);
        aave.setFlags(false, false, false);
        assertEq(idle.maxDeposit(poolCore), 0);
        assertEq(idle.maxWithdraw(poolCore), 0);
    }

    function test_SOL9_maxDepositIsTheRoomUnderTheSupplyCap() public {
        aave.setSupplyCap(10_000); // 10,000 USDC
        _park(4_000e6);
        aave.setAccruedToTreasury(500e6); // scaled, index 1
        assertEq(idle.maxDeposit(poolCore), 5_500e6);
        assertEq(idle.maxMint(poolCore), idle.convertToShares(5_500e6));

        usdc.mint(poolCore, 5_500e6 + 1);
        vm.prank(poolCore);
        vm.expectRevert(
            abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxDeposit.selector, poolCore, 5_500e6 + 1, 5_500e6)
        );
        idle.deposit(5_500e6 + 1, poolCore);
        vm.prank(poolCore);
        idle.deposit(5_500e6, poolCore); // exactly up to the cap: Aave accepts it
        assertEq(idle.maxDeposit(poolCore), 0);
    }

    /// A supply brings the reserve up to date first: the treasury's part of the debt interest
    /// since the last update counts against the cap, so the room leaves it out.
    function test_SOL9_maxDepositCountsTheTreasuryInterestNotYetAccrued() public {
        aave.setSupplyCap(10_000);
        _park(4_000e6);
        // 3,000 USDC of debt, 1% of interest since the last update, 10% of it to the treasury: 3 USDC.
        aave.setDebt(3_000e6, RAY, RAY * 101 / 100, 1_000);
        assertEq(idle.maxDeposit(poolCore), 6_000e6 - 3e6);

        usdc.mint(poolCore, 5_997e6);
        vm.prank(poolCore);
        idle.deposit(5_997e6, poolCore);
        assertEq(aave.accruedToTreasury(), 3e6);
        assertEq(idle.maxDeposit(poolCore), 0);
    }

    /// The room never exceeds what Aave accepts, whatever the index and the interest the reserve
    /// has not yet accrued to its treasury, and is at most a few wei below it.
    function testFuzz_SOL9_maxDepositIsAlwaysAccepted(
        uint256 capTokens,
        uint256 indexBps,
        uint256 already,
        uint256 debt,
        uint256 debtGrowth,
        uint256 factorBps
    ) public {
        capTokens = bound(capTokens, 1, 1e9);
        aave.setIndex(RAY * bound(indexBps, 10_000, 30_000) / 10_000 + 13);
        aave.setSupplyCap(capTokens);
        already = bound(already, 0, capTokens * 1e6 / 2);
        if (already > 1) _park(already);
        uint256 debtIndex = RAY * 12 / 10 + 7;
        aave.setDebt(
            bound(debt, 0, capTokens * 1e6),
            debtIndex,
            debtIndex + bound(debtGrowth, 0, RAY / 10),
            bound(factorBps, 0, 10_000)
        );
        uint256 room = idle.maxDeposit(poolCore);
        if (room < 2) return;
        usdc.mint(poolCore, room);
        vm.prank(poolCore);
        idle.deposit(room, poolCore);
        // Not stricter than needed: what is left is rounding, a few scaled units at most.
        assertLe(idle.maxDeposit(poolCore), 4 * (aave.index() / RAY + 1));
    }

    function test_SOL9_capAlreadyReached() public {
        aave.setSupplyCap(1_000);
        _park(1_000e6);
        assertEq(idle.maxDeposit(poolCore), 0);
        _accrue(100); // interest takes the reserve over its cap
        assertEq(idle.maxDeposit(poolCore), 0);
    }
}
