// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IIdleVault} from "./interfaces/IIdleVault.sol";
import {IV3Errors, PoolRoles} from "./interfaces/IV3Errors.sol";

/// @title CashIdleVault
/// @notice The idle vault of a pool with no idle strategy (`IIdleVault`; invariants SOL-9 and
///         ACL-15): it keeps the asset its PoolCore parks in it and returns it one for one. It
///         does nothing with the cash, so it has no yield and no loss.
/// @dev One per pool, as every idle vault. The implementation is deployed once per asset (the
///      asset is immutable, so every clone has it) and the DAO allows the implementation; each
///      pool gets an EIP-1167 clone, initialized with its PoolCore. The implementation itself
///      cannot be initialized.
///
///      One share is one unit of the asset. `totalAssets()` is the share supply, not the token
///      balance, so the OpenZeppelin conversions (`x * (supply + 1) / (totalAssets + 1)`) return
///      `x` exactly, in both directions and for every rounding. Tokens sent to the vault
///      directly are therefore not counted: they change no conversion and no limit, belong to
///      no one and stay in the vault. The balance always covers the share supply, because every
///      share is minted against one unit pulled in and burnt against one unit paid out.
///
///      Only the PoolCore deposits, and only for itself. It can transfer its shares as any
///      ERC-20 holder can; PoolCore has no code that does.
contract CashIdleVault is ERC4626, IIdleVault, Initializable, IV3Errors {
    address private _poolCore;

    /// @param asset_ The pool asset of every clone of this implementation. Non-zero.
    constructor(IERC20 asset_) ERC20("", "") ERC4626(asset_) {
        if (address(asset_) == address(0)) revert ZeroAddress();
        _disableInitializers();
    }

    /// @notice Binds the clone to its pool. Once.
    /// @param poolCore_ The PoolCore this vault serves. Non-zero.
    function initialize(address poolCore_) external initializer {
        if (poolCore_ == address(0)) revert ZeroAddress();
        _poolCore = poolCore_;
    }

    /// @inheritdoc IIdleVault
    function poolCore() external view returns (address) {
        return _poolCore;
    }

    /// @dev A constant: a clone does not run the ERC-20 constructor that stores a name.
    function name() public pure override(ERC20, IERC20Metadata) returns (string memory) {
        return "Bulla cash idle vault";
    }

    /// @dev A constant, as `name`.
    function symbol() public pure override(ERC20, IERC20Metadata) returns (string memory) {
        return "bCASH";
    }

    /// @notice The share supply: one share is one unit of the asset, whatever the token balance.
    function totalAssets() public view override(ERC4626, IERC4626) returns (uint256) {
        return totalSupply();
    }

    /// @notice Unlimited for the PoolCore, 0 for every other receiver.
    function maxDeposit(address receiver) public view override(ERC4626, IERC4626) returns (uint256) {
        return receiver == _poolCore ? type(uint256).max : 0;
    }

    /// @notice Unlimited for the PoolCore, 0 for every other receiver.
    function maxMint(address receiver) public view override(ERC4626, IERC4626) returns (uint256) {
        return receiver == _poolCore ? type(uint256).max : 0;
    }

    /// @dev Only the PoolCore deposits. With `maxDeposit` and `maxMint`, it deposits only for
    ///      itself.
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        if (caller != _poolCore) revert Unauthorized(caller, PoolRoles.POOL_CORE);
        super._deposit(caller, receiver, assets, shares);
    }
}
