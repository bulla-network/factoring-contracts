// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {CashIdleVault} from "contracts/CashIdleVault.sol";
import {ProtocolRegistry} from "contracts/ProtocolRegistry.sol";
import {IIdleVault} from "contracts/interfaces/IIdleVault.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {MockUSDC} from "contracts/mocks/MockUSDC.sol";

contract SmallCashIdleVaultTest is Test {
    address dao = makeAddr("dao");
    address poolCoreA = makeAddr("poolCoreA");
    address poolCoreB = makeAddr("poolCoreB");
    address stranger = makeAddr("stranger");
    MockUSDC asset;
    CashIdleVault implementation;
    CashIdleVault vaultA;
    CashIdleVault vaultB;
    ProtocolRegistry registry;

    function setUp() public {
        asset = new MockUSDC();
        implementation = new CashIdleVault(asset);
        vaultA = _cloneFor(poolCoreA);
        vaultB = _cloneFor(poolCoreB);
        registry = new ProtocolRegistry(dao, dao, 0, 0, 0);
        for (uint256 i; i < 2; ++i) {
            address core = i == 0 ? poolCoreA : poolCoreB;
            vm.startPrank(core);
            asset.approve(address(vaultA), type(uint256).max);
            asset.approve(address(vaultB), type(uint256).max);
            vm.stopPrank();
        }
    }

    function _cloneFor(address core) internal returns (CashIdleVault vault) {
        vault = CashIdleVault(Clones.clone(address(implementation)));
        vault.initialize(core);
    }

    function _park(CashIdleVault vault, address core, uint256 amount) internal {
        asset.mint(core, amount);
        vm.prank(core);
        vault.deposit(amount, core);
    }

    // ------------------------------------------------------------------
    // Deployment: one implementation per asset, one clone per pool
    // ------------------------------------------------------------------

    function test_constructor_rejectsAZeroAsset() public {
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new CashIdleVault(IERC20(address(0)));
    }

    function test_initialize_bindsACloneToItsPoolOnce() public {
        assertEq(vaultA.poolCore(), poolCoreA);
        assertEq(vaultB.poolCore(), poolCoreB);

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        vaultA.initialize(poolCoreB);

        CashIdleVault fresh = CashIdleVault(Clones.clone(address(implementation)));
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        fresh.initialize(address(0));
    }

    function test_initialize_theImplementationServesNoPool() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        implementation.initialize(poolCoreA);
        assertEq(implementation.poolCore(), address(0));
    }

    /// ACL-15: a clone of an implementation the registry can allow, of the pool asset, bound to
    /// one PoolCore.
    function test_ACL_15_aCloneOfThePoolAssetBoundToOnePoolCore() public {
        IIdleVault v = IIdleVault(address(vaultA));
        assertEq(v.asset(), address(asset));
        assertEq(v.decimals(), asset.decimals());
        assertEq(v.name(), "Bulla cash idle vault");
        assertEq(v.symbol(), "bCASH");
        assertEq(v.poolCore(), poolCoreA);
        assertEq(v.totalAssets(), 0);
        assertEq(v.totalSupply(), 0);

        vm.prank(dao);
        registry.setIdleVaultImplementationAllowed(address(implementation), true);
        assertTrue(registry.isIdleVaultImplementationAllowed(address(implementation)));
        assertFalse(registry.isIdleVaultImplementationAllowed(address(vaultA)));
    }

    // ------------------------------------------------------------------
    // ACL-15: only its PoolCore deposits, and only for itself
    // ------------------------------------------------------------------

    function testFuzz_ACL_15_maxDepositAndMaxMintAreZeroForEveryOtherReceiver(address who) public view {
        vm.assume(who != poolCoreA);
        assertEq(vaultA.maxDeposit(who), 0);
        assertEq(vaultA.maxMint(who), 0);
        assertEq(vaultA.maxDeposit(poolCoreA), type(uint256).max);
        assertEq(vaultA.maxMint(poolCoreA), type(uint256).max);
    }

    function testFuzz_ACL_15_noOtherCallerDeposits(address caller, uint256 amount) public {
        vm.assume(caller != poolCoreA && caller != address(0) && caller != address(vaultA));
        amount = bound(amount, 0, 1e30);
        asset.mint(caller, amount);
        uint256 balanceBefore = asset.balanceOf(caller);
        vm.startPrank(caller);
        asset.approve(address(vaultA), type(uint256).max);
        // For the pool: the caller is not the PoolCore.
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, caller, PoolRoles.POOL_CORE));
        vaultA.deposit(amount, poolCoreA);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, caller, PoolRoles.POOL_CORE));
        vaultA.mint(amount, poolCoreA);
        // For itself: the receiver is not the PoolCore.
        if (amount != 0) {
            vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxDeposit.selector, caller, amount, 0));
            vaultA.deposit(amount, caller);
            vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxMint.selector, caller, amount, 0));
            vaultA.mint(amount, caller);
        }
        vm.stopPrank();
        assertEq(vaultA.totalSupply(), 0);
        assertEq(asset.balanceOf(address(vaultA)), 0);
        assertEq(asset.balanceOf(caller), balanceBefore);
    }

    function testFuzz_ACL_15_thePoolCoreDepositsOnlyForItself(address receiver, uint256 amount) public {
        vm.assume(receiver != poolCoreA);
        amount = bound(amount, 1, 1e30);
        asset.mint(poolCoreA, amount);
        vm.startPrank(poolCoreA);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxDeposit.selector, receiver, amount, 0));
        vaultA.deposit(amount, receiver);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxMint.selector, receiver, amount, 0));
        vaultA.mint(amount, receiver);
        vm.stopPrank();
        assertEq(vaultA.totalSupply(), 0);
    }

    /// ACL-15: no two pools have the same idle vault. Another pool's PoolCore cannot park in
    /// this pool's vault, and what one pool parks is not in the other's.
    function testFuzz_ACL_15_onePoolsCashIsNotInAnotherPoolsVault(uint256 a, uint256 b) public {
        a = bound(a, 1, 1e30);
        b = bound(b, 1, 1e30);
        _park(vaultA, poolCoreA, a);
        _park(vaultB, poolCoreB, b);

        assertEq(asset.balanceOf(address(vaultA)), a);
        assertEq(asset.balanceOf(address(vaultB)), b);
        assertEq(vaultA.balanceOf(poolCoreB), 0);
        assertEq(vaultB.balanceOf(poolCoreA), 0);
        assertEq(vaultA.maxWithdraw(poolCoreB), 0);

        asset.mint(poolCoreB, 1);
        vm.prank(poolCoreB);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, poolCoreB, PoolRoles.POOL_CORE));
        vaultA.deposit(1, poolCoreA);

        // Pool B pulling all of its cash leaves pool A's vault as it was.
        vm.prank(poolCoreB);
        vaultB.withdraw(b, poolCoreB, poolCoreB);
        assertEq(asset.balanceOf(address(vaultA)), a);
        assertEq(vaultA.maxWithdraw(poolCoreA), a);
    }

    // ------------------------------------------------------------------
    // ACL-15, SOL-8: one for one, no yield and no loss
    // ------------------------------------------------------------------

    /// One share is one unit of the asset in every conversion and preview, whatever was parked
    /// and whatever was transferred to the vault directly.
    function testFuzz_ACL_15_oneShareIsOneUnitWhateverIsTransferredToTheVault(
        uint256 parked,
        uint256 donated,
        uint256 x
    ) public {
        parked = bound(parked, 0, 1e30);
        donated = bound(donated, 0, 1e30);
        x = bound(x, 0, 1e30);
        if (parked != 0) _park(vaultA, poolCoreA, parked);
        asset.mint(address(vaultA), donated);

        assertEq(vaultA.totalAssets(), parked);
        assertEq(vaultA.totalSupply(), parked);
        assertEq(vaultA.convertToAssets(x), x);
        assertEq(vaultA.convertToShares(x), x);
        assertEq(vaultA.previewDeposit(x), x);
        assertEq(vaultA.previewMint(x), x);
        assertEq(vaultA.previewWithdraw(x), x);
        assertEq(vaultA.previewRedeem(x), x);
        // SOL-8: the position is worth what was parked, so a harvest finds no yield and no loss.
        assertEq(vaultA.convertToAssets(vaultA.balanceOf(poolCoreA)), parked);
        assertEq(vaultA.maxWithdraw(poolCoreA), parked);
        assertEq(vaultA.maxRedeem(poolCoreA), parked);
    }

    /// The PoolCore gets back exactly what it parked, in any number of parts, and a transfer
    /// made to the vault directly neither adds to it nor can be pulled.
    function testFuzz_SOL_8_whatIsParkedComesBackOneForOne(uint256 parked, uint256 pulled, uint256 donated) public {
        parked = bound(parked, 1, 1e30);
        pulled = bound(pulled, 0, parked);
        donated = bound(donated, 0, 1e30);
        _park(vaultA, poolCoreA, parked);
        asset.mint(address(vaultA), donated);

        vm.startPrank(poolCoreA);
        assertEq(vaultA.withdraw(pulled, poolCoreA, poolCoreA), pulled);
        assertEq(asset.balanceOf(poolCoreA), pulled);
        assertEq(vaultA.balanceOf(poolCoreA), parked - pulled);
        assertEq(vaultA.convertToAssets(vaultA.balanceOf(poolCoreA)), parked - pulled);

        uint256 rest = parked - pulled;
        vm.expectRevert(
            abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxWithdraw.selector, poolCoreA, rest + 1, rest)
        );
        vaultA.withdraw(rest + 1, poolCoreA, poolCoreA);

        assertEq(vaultA.redeem(rest, poolCoreA, poolCoreA), rest);
        vm.stopPrank();

        assertEq(asset.balanceOf(poolCoreA), parked);
        assertEq(vaultA.totalSupply(), 0);
        assertEq(vaultA.totalAssets(), 0);
        assertEq(asset.balanceOf(address(vaultA)), donated);
    }

    /// The token balance always covers the share supply.
    function testFuzz_theBalanceCoversTheShareSupply(uint256[6] memory amounts, uint8 parks) public {
        uint256 held;
        for (uint256 i; i < amounts.length; ++i) {
            if ((parks >> i) & 1 == 1 || held == 0) {
                uint256 amount = bound(amounts[i], 1, 1e24);
                _park(vaultA, poolCoreA, amount);
                held += amount;
            } else {
                uint256 amount = bound(amounts[i], 1, held);
                vm.prank(poolCoreA);
                vaultA.withdraw(amount, poolCoreA, poolCoreA);
                held -= amount;
            }
            assertEq(vaultA.totalSupply(), held);
            assertEq(asset.balanceOf(address(vaultA)), held);
        }
    }

    function test_noOneWithdrawsForThePoolCoreWithoutAnAllowance() public {
        _park(vaultA, poolCoreA, 100e6);
        vm.prank(stranger);
        vm.expectRevert();
        vaultA.withdraw(1, stranger, poolCoreA);
        assertEq(vaultA.balanceOf(poolCoreA), 100e6);
    }
}
