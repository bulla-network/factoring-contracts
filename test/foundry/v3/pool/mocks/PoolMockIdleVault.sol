// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IIdleVault} from "contracts/interfaces/IIdleVault.sol";

/// @notice Stand-in for a pool's idle vault (`IIdleVault`), deployed as a clone and bound to one
///         PoolCore. Left alone it behaves as the cash idle vault (DEV-3291): what is parked
///         comes back one for one. Unlike the cash idle vault, its `totalAssets()` is its token
///         balance, so a test makes a yield by minting the asset to it and a loss with `lose`,
///         and can limit what it accepts and pays out with the two caps.
contract PoolMockIdleVault is ERC4626, IIdleVault {
    using SafeERC20 for IERC20;

    address public poolCore;
    uint256 public depositCap;
    uint256 public withdrawCap;

    constructor(IERC20 asset_) ERC20("", "") ERC4626(asset_) {}

    function initialize(address poolCore_) external {
        require(poolCore == address(0), "initialized");
        poolCore = poolCore_;
        depositCap = type(uint256).max;
        withdrawCap = type(uint256).max;
    }

    function name() public pure override(ERC20, IERC20Metadata) returns (string memory) {
        return "Mock idle vault";
    }

    function symbol() public pure override(ERC20, IERC20Metadata) returns (string memory) {
        return "mIDLE";
    }

    /// @dev What the vault still accepts from its PoolCore.
    function setDepositCap(uint256 cap) external {
        depositCap = cap;
    }

    /// @dev What the vault lets its PoolCore withdraw now (an illiquid venue).
    function setWithdrawCap(uint256 cap) external {
        withdrawCap = cap;
    }

    /// @dev A loss of the venue: the assets leave the vault.
    function lose(uint256 assets) external {
        IERC20(asset()).safeTransfer(address(0xdead), assets);
    }

    function maxDeposit(address receiver) public view override(ERC4626, IERC4626) returns (uint256) {
        return receiver == poolCore ? depositCap : 0;
    }

    function maxMint(address receiver) public view override(ERC4626, IERC4626) returns (uint256) {
        return receiver == poolCore ? convertToShares(depositCap) : 0;
    }

    function maxWithdraw(address owner) public view override(ERC4626, IERC4626) returns (uint256) {
        uint256 max = super.maxWithdraw(owner);
        return max < withdrawCap ? max : withdrawCap;
    }

    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        require(caller == poolCore, "not the PoolCore");
        super._deposit(caller, receiver, assets, shares);
    }
}
