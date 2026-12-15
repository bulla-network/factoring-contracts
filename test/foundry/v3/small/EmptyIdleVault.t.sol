// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {EmptyIdleVault} from "contracts/EmptyIdleVault.sol";
import {ProtocolRegistry} from "contracts/ProtocolRegistry.sol";
import {IV3Errors} from "contracts/interfaces/IV3Errors.sol";
import {MockUSDC} from "contracts/mocks/MockUSDC.sol";

contract SmallEmptyIdleVaultTest is Test {
    address dao = makeAddr("dao");
    address poolCoreA = makeAddr("poolCoreA");
    address poolCoreB = makeAddr("poolCoreB");
    MockUSDC asset;
    EmptyIdleVault vault;
    ProtocolRegistry registry;

    function setUp() public {
        asset = new MockUSDC();
        vault = new EmptyIdleVault(asset);
        registry = new ProtocolRegistry(dao, dao, 0, 0, 0);
    }

    function test_constructor_rejectsAZeroAsset() public {
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new EmptyIdleVault(IERC20(address(0)));
    }

    /// ACL-15: an ERC-4626 vault whose `asset()` is the pool asset, which the registry can allow,
    /// and whose `maxDeposit` is 0 for every address.
    function test_ACL_15_anAllowedERC4626VaultOfThePoolAssetThatAcceptsNoDeposit() public {
        IERC4626 v = IERC4626(address(vault));
        assertEq(v.asset(), address(asset));
        assertEq(v.decimals(), asset.decimals());
        assertEq(v.totalAssets(), 0);
        assertEq(v.totalSupply(), 0);
        assertEq(v.maxDeposit(poolCoreA), 0);
        assertEq(v.maxMint(poolCoreA), 0);

        vm.prank(dao);
        registry.setIdleVaultAllowed(address(vault), true);
        assertTrue(registry.isIdleVaultAllowed(address(vault)));
    }

    function testFuzz_ACL_15_maxDepositAndMaxMintAreZeroForEveryAddress(address who) public view {
        assertEq(vault.maxDeposit(who), 0);
        assertEq(vault.maxMint(who), 0);
        assertEq(vault.maxWithdraw(who), 0);
        assertEq(vault.maxRedeem(who), 0);
    }

    /// SOL-9 (the vault's side): nothing can be parked in an empty idle vault, by any pool, so a
    /// pool that names it keeps `idle == 0`.
    function testFuzz_SOL_9_nothingCanBeDeposited(uint256 amount) public {
        amount = bound(amount, 1, 1e30);
        _tryToPark(poolCoreA, amount);
        _tryToPark(poolCoreB, amount);
        assertEq(vault.totalSupply(), 0);
        assertEq(vault.balanceOf(poolCoreA), 0);
        assertEq(vault.balanceOf(poolCoreB), 0);
        assertEq(asset.balanceOf(address(vault)), 0);
        assertEq(vault.convertToAssets(vault.balanceOf(poolCoreA)), 0);
    }

    function _tryToPark(address core, uint256 amount) internal {
        asset.mint(core, amount);
        vm.startPrank(core);
        asset.approve(address(vault), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxDeposit.selector, core, amount, 0));
        vault.deposit(amount, core);
        vm.expectRevert(abi.encodeWithSelector(ERC4626.ERC4626ExceededMaxMint.selector, core, amount, 0));
        vault.mint(amount, core);
        vm.stopPrank();
        assertEq(asset.balanceOf(core), amount);
    }

    function test_SOL_9_aZeroDepositMintsNothing() public {
        vm.prank(poolCoreA);
        assertEq(vault.deposit(0, poolCoreA), 0);
        assertEq(vault.totalSupply(), 0);
    }
}
