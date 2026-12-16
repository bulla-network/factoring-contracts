// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {AaveIdleVault} from "contracts/AaveIdleVault.sol";
import {CashIdleVault} from "contracts/CashIdleVault.sol";
import {IAaveV3Pool} from "contracts/interfaces/external/IAaveV3.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolTestSetup} from "../pool/PoolTestSetup.sol";
import {MockAavePool, MockAToken} from "./mocks/MockAave.sol";

/// @notice PoolCore with the real AaveIdleVault over a mock Aave V3 Pool: parking, the pull of a
///         draw or a settlement, Aave's limits reaching `availableLiquidity`, the harvest of a
///         yield (with the performance fee) or a loss, and the change between the cash vault and
///         the Aave vault. Named after the invariants of docs/v3/invariants.md they check.
contract PoolAaveIdleTest is PoolTestSetup {
    uint256 internal constant BPS = 10_000;
    uint256 internal constant RAY = 1e27;

    MockAavePool internal aave;
    MockAToken internal aToken;
    AaveIdleVault internal aaveImpl;
    AaveIdleVault internal aaveIdle;
    CashIdleVault internal cashImpl;
    CashIdleVault internal cashIdle;

    function setUp() public override {
        super.setUp();
        aave = new MockAavePool(IERC20(address(usdc)), 6);
        aToken = aave.A_TOKEN();
        aaveImpl = new AaveIdleVault(IERC20(address(usdc)), IAaveV3Pool(address(aave)));
        cashImpl = new CashIdleVault(IERC20(address(usdc)));
        registry.allowIdleVaultImplementation(address(aaveImpl), true);
        registry.allowIdleVaultImplementation(address(cashImpl), true);
        aaveIdle = AaveIdleVault(Clones.clone(address(aaveImpl)));
        aaveIdle.initialize(address(core));
        cashIdle = CashIdleVault(Clones.clone(address(cashImpl)));
        cashIdle.initialize(address(core));
        vm.label(address(aaveIdle), "AaveIdleVault");
        vm.label(address(aave), "AavePool");

        vm.prank(owner);
        core.setIdleVault(address(aaveIdle));
    }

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

    function _idleValue() internal view returns (uint256) {
        return aaveIdle.convertToAssets(aaveIdle.balanceOf(address(core)));
    }

    function _juniorCapital() internal view returns (uint256) {
        return core.trancheCapital(Tranche.JUNIOR);
    }

    /// @dev SOL-14 as an equality for this PoolCore.
    function _assertSOL14() internal view {
        assertEq(core.availableLiquidity(), _cash() - core.totalPendingClaims() + aaveIdle.maxWithdraw(address(core)));
    }

    /// @dev Raises Aave's index by `bps` and funds it, as borrowers' interest would.
    function _accrue(uint256 bps) internal {
        aave.setIndex(aave.index() * (BPS + bps) / BPS);
        uint256 backing = aToken.balanceOf(address(aaveIdle)) + 1;
        usdc.mint(address(this), backing);
        usdc.approve(address(aave), backing);
        aave.fundYield(backing);
    }

    function _depositAndPark(uint256 assets) internal {
        _deposit(alice, assets);
        core.rebalanceIdle();
        assertEq(core.idleAssetsBooked(), assets);
        assertEq(_cash(), 0);
    }

    // ------------------------------------------------------------------
    // Parking (SOL-9)
    // ------------------------------------------------------------------

    function test_SOL9_rebalanceSuppliesTheCashAboveTheBufferToAave() public {
        _deposit(alice, 1_000e6);
        _setBuffer(100e6);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(900e6, 0, 900e6);
        core.rebalanceIdle();
        assertEq(_cash(), 100e6);
        assertEq(aToken.balanceOf(address(aaveIdle)), 900e6);
        assertEq(usdc.balanceOf(address(aaveIdle)), 0);
        assertEq(_idleValue(), 900e6);
        assertEq(usdc.allowance(address(core), address(aaveIdle)), 0);
        assertEq(usdc.allowance(address(aaveIdle), address(aave)), 0);
        assertEq(_surplus(), 0);
        _assertSOL14();
    }

    function test_SOL9_rebalanceParksNoMoreThanTheSupplyCapLeaves() public {
        aave.setSupplyCap(600); // 600 USDC
        _deposit(alice, 1_000e6);
        (uint256 assetsIn,) = core.rebalanceIdle();
        assertEq(assetsIn, 600e6);
        assertEq(_cash(), 400e6);
        assertEq(core.idleAssetsBooked(), 600e6);
        // Nothing more while the cap is reached.
        (assetsIn,) = core.rebalanceIdle();
        assertEq(assetsIn, 0);
        assertEq(_surplus(), 0);
    }

    function test_SOL9_nothingParkedWhileAaveIsPausedOrFrozen() public {
        _deposit(alice, 1_000e6);
        aave.setFlags(true, false, true);
        (uint256 assetsIn, uint256 assetsOut) = core.rebalanceIdle();
        assertEq(assetsIn + assetsOut, 0);
        aave.setFlags(true, true, false);
        (assetsIn, assetsOut) = core.rebalanceIdle();
        assertEq(assetsIn + assetsOut, 0);
        assertEq(core.idleAssetsBooked(), 0);
        assertEq(_cash(), 1_000e6);
    }

    // ------------------------------------------------------------------
    // Pulls: draws and settlements (SOL-14)
    // ------------------------------------------------------------------

    function test_SOL14_drawPullsTheShortfallFromAave() public {
        _deposit(alice, 1_000e6);
        _setBuffer(200e6);
        core.rebalanceIdle(); // cash 200, Aave 800
        assertEq(core.availableLiquidity(), 1_000e6);

        vm.expectEmit(address(core));
        emit IPoolCore.IdleRebalanced(0, 300e6, 500e6);
        module.draw(500e6);
        assertEq(_cash(), 0);
        assertEq(aToken.balanceOf(address(aaveIdle)), 500e6);
        assertEq(core.idleAssetsBooked(), 500e6);
        assertEq(usdc.balanceOf(address(module)), 500e6);
        assertEq(_surplus(), 0);
        _assertSOL14();

        module.draw(500e6);
        assertEq(core.idleAssetsBooked(), 0);
        assertEq(aaveIdle.balanceOf(address(core)), 0);
    }

    /// Aave lent most of the reserve out: PoolCore counts only what Aave can pay now, a draw
    /// above it reverts and a settlement is capped by it.
    function test_SOL14_aLiquidityCrunchInAaveCapsDrawsAndSettlements() public {
        _depositAndPark(1_000e6);
        aave.borrow(makeAddr("borrower"), 700e6);
        _assertSOL14();
        assertEq(core.availableLiquidity(), 300e6);

        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 300e6 + 1, 300e6, 0));
        module.draw(300e6 + 1);

        uint256 id = _request(alice, 400e6);
        assertEq(core.pendingClaims(id), 300e6);
        assertEq(vault.pendingRedeemRequest(id, alice), 100e6);
        assertEq(core.idleAssetsBooked(), 700e6);
        assertEq(_surplus(), 0);
        _assertSOL14();
    }

    function test_SOL14_aPausedAaveLetsNothingOut() public {
        _depositAndPark(1_000e6);
        aave.setFlags(true, false, true);
        assertEq(core.availableLiquidity(), 0);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, 1, 0, 0));
        module.draw(1);
        uint256 id = _request(alice, 100e6);
        assertEq(core.pendingClaims(id), 0);
        // Value is still read, so a harvest still works and books nothing.
        assertEq(core.harvestIdleYield(), 0);
    }

    // ------------------------------------------------------------------
    // Harvest (SOL-8)
    // ------------------------------------------------------------------

    function test_SOL8_harvestOfAaveYieldTakesTheFee() public {
        _setFee(1_000); // 10%
        registry.setShares(0, 3_000); // 30% of a performance fee to the protocol
        _deposit(alice, 1_000e6);
        _setBuffer(100e6);
        core.rebalanceIdle(); // cash 100, Aave 900
        _accrue(500); // +5%: 45 USDC
        uint256 gross = _idleValue() - 900e6;
        assertApproxEqAbs(gross, 45e6, 1);
        uint256 fee = (gross * 1_000 + BPS - 1) / BPS;
        uint256 protocolPart = fee * 3_000 / BPS;

        vm.expectEmit(address(core));
        emit IPoolCore.IdleYieldHarvested(int256(gross), fee, protocolPart, 900e6 + gross);
        assertEq(core.harvestIdleYield(), int256(gross));

        assertEq(core.idleAssetsBooked(), _idleValue()); // SOL-8
        assertEq(escrow.poolRoleBalance(Payees.PROTOCOL_FEE), protocolPart);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), fee - protocolPart);
        assertEq(_cash(), 100e6 - fee);
        assertEq(_juniorCapital(), 1_000e6 + gross - fee);
        assertEq(_surplus(), 0);
        assertEq(core.harvestIdleYield(), 0); // nothing new
    }

    /// The fee is pulled from Aave when PoolCore holds no cash; SOL-8 holds after the pull.
    function test_SOL8_harvestPullsItsFeeFromAave() public {
        _setFee(1_000);
        _depositAndPark(1_000e6);
        _accrue(1_000); // +10%
        int256 gross = core.harvestIdleYield();
        assertApproxEqAbs(uint256(gross), 100e6, 2);
        uint256 fee = usdc.balanceOf(address(escrow));
        assertApproxEqAbs(fee, 10e6, 1);
        assertEq(core.idleAssetsBooked(), _idleValue());
        assertEq(_juniorCapital(), 1_000e6 + uint256(gross) - fee);
        assertEq(_surplus(), 0);
    }

    function testFuzz_SOL8_harvestOfAaveYield(uint256 deposit, uint256 yieldBps, uint16 feeBps, uint256 buffer) public {
        deposit = bound(deposit, 1e6, 1e13);
        yieldBps = bound(yieldBps, 0, 5_000);
        feeBps = uint16(bound(feeBps, 0, 1_000));
        buffer = bound(buffer, 0, deposit);
        _setFee(feeBps);
        _deposit(alice, deposit);
        _setBuffer(buffer);
        core.rebalanceIdle();
        vm.warp(block.timestamp + 1 days);
        _accrue(yieldBps);
        core.harvestIdleYield();
        assertEq(core.idleAssetsBooked(), _idleValue());
        assertEq(_surplus(), 0);
        _assertSOL14();
    }

    function test_WTF13_harvestOfAnAaveLossIsTakenFromJunior() public {
        _depositAndPark(1_000e6);
        aave.setIndex(RAY * 9 / 10);
        assertEq(_juniorCapital(), 1_000e6); // nothing booked before the harvest
        int256 gross = core.harvestIdleYield();
        assertApproxEqAbs(gross, -100e6, 1);
        assertEq(_juniorCapital(), 1_000e6 - uint256(-gross));
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), uint256(-gross));
        assertEq(core.idleAssetsBooked(), _idleValue());
        assertEq(escrow.totalOwed(), 0);
        assertEq(_surplus(), 0);
    }

    // ------------------------------------------------------------------
    // setIdleVault: cash vault <-> Aave vault (SOL-9, ACL-15)
    // ------------------------------------------------------------------

    function test_SOL9_fromTheAaveVaultToTheCashVaultAndBack() public {
        _depositAndPark(1_000e6);
        _accrue(300);
        core.harvestIdleYield();

        uint256 shares = aaveIdle.balanceOf(address(core));
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.IdleVaultNotEmpty.selector, address(aaveIdle), shares));
        core.setIdleVault(address(cashIdle));

        // Pull everything: every share is burnt.
        _setBuffer(type(uint256).max);
        core.rebalanceIdle();
        assertEq(aaveIdle.balanceOf(address(core)), 0);
        assertEq(core.idleAssetsBooked(), 0);
        vm.prank(owner);
        vm.expectEmit(address(core));
        emit IPoolCore.IdleVaultChanged(address(aaveIdle), address(cashIdle));
        core.setIdleVault(address(cashIdle));

        _setBuffer(0);
        core.rebalanceIdle();
        uint256 parked = core.idleAssetsBooked();
        assertEq(cashIdle.balanceOf(address(core)), parked);
        assertEq(_surplus(), 0);

        // And back, once the cash vault is empty again.
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.IdleVaultNotEmpty.selector, address(cashIdle), parked));
        core.setIdleVault(address(aaveIdle));
        _setBuffer(type(uint256).max);
        core.rebalanceIdle();
        vm.prank(owner);
        core.setIdleVault(address(aaveIdle));
        _setBuffer(0);
        core.rebalanceIdle();
        assertEq(core.idleAssetsBooked(), parked);
        assertApproxEqAbs(_idleValue(), parked, 1);
        assertEq(_surplus(), 0);
    }

    /// The full exit that `setIdleVault` needs works whatever the yield accrued, from one unit of
    /// the asset up. A position of a few wei is the case of the next test.
    function testFuzz_SOL9_fullExitFromAaveAfterYield(uint256 deposit, uint256 yieldBps, uint256 indexBps) public {
        deposit = bound(deposit, 1e6, 1e13);
        aave.setIndex(RAY * bound(indexBps, 10_000, 15_000) / 10_000 + 1);
        _deposit(alice, deposit);
        core.rebalanceIdle();
        _accrue(bound(yieldBps, 1, 3_000));
        core.harvestIdleYield();
        _setBuffer(type(uint256).max);
        core.rebalanceIdle();
        assertEq(aaveIdle.balanceOf(address(core)), 0);
        assertEq(core.idleAssetsBooked(), 0);
        vm.prank(owner);
        core.setIdleVault(address(cashIdle));
    }

    /// Known limit, open in DEV-3255: a position of a few wei can end with a share worth nothing.
    /// Aave rounds a 3-wei supply down to 1 wei, the withdrawal of that wei burns 2 of the 3
    /// shares, and `setIdleVault` refuses while a share is left. Parking and pulling again does
    /// not clear it: the share price stays below one unit.
    function test_SOL9_aPositionOfAFewWeiCanLeaveAShareWorthNothing() public {
        aave.setIndex(RAY * 3 / 2 + 1);
        _deposit(alice, 3);
        core.rebalanceIdle();
        core.harvestIdleYield();
        _setBuffer(type(uint256).max);
        core.rebalanceIdle();
        assertEq(aaveIdle.balanceOf(address(core)), 1);
        assertEq(_idleValue(), 0);
        assertEq(core.idleAssetsBooked(), 0);
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.IdleVaultNotEmpty.selector, address(aaveIdle), 1));
        core.setIdleVault(address(cashIdle));

        _deposit(alice, 1_000e6);
        _setBuffer(0);
        core.rebalanceIdle();
        core.harvestIdleYield();
        _setBuffer(type(uint256).max);
        core.rebalanceIdle();
        assertEq(_idleValue(), 0);
        assertGt(aaveIdle.balanceOf(address(core)), 0);
    }

    /// ACL-15: a clone of the Aave implementation initialized for another PoolCore is refused.
    function test_ACL15_anAaveVaultOfAnotherPoolIsRefused() public {
        AaveIdleVault other = AaveIdleVault(Clones.clone(address(aaveImpl)));
        other.initialize(makeAddr("otherCore"));
        vm.prank(owner);
        core.setIdleVault(address(cashIdle));
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.NotAllowlisted.selector, address(other)));
        core.setIdleVault(address(other));
    }
}
