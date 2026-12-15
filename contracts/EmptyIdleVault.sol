// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {IV3Errors} from "./interfaces/IV3Errors.sol";

/// @title EmptyIdleVault
/// @notice The idle vault of a pool with no idle strategy: an ERC-4626 vault of the pool asset
///         that accepts no deposit, so it never holds shares or capital of any pool
///         (`IPoolCore.setIdleVault`; invariants SOL-9 and ACL-15). It has no owner and no
///         parameter, so one per asset, allowed once by the DAO, serves every pool.
/// @dev `maxDeposit` and `maxMint` are 0 for every address, so `deposit` and `mint` revert
///      (`ERC4626ExceededMaxDeposit`, `ERC4626ExceededMaxMint`) for any non-zero amount and no
///      share is ever minted. With no shares, `maxWithdraw` and `maxRedeem` are 0 as well. Tokens
///      sent to it directly are not anyone's and stay there.
contract EmptyIdleVault is ERC4626, IV3Errors {
    /// @param asset_ The pool asset. Non-zero.
    constructor(IERC20 asset_) ERC20("Bulla empty idle vault", "bEMPTY") ERC4626(asset_) {
        if (address(asset_) == address(0)) revert ZeroAddress();
    }

    /// @notice Always 0: the vault accepts no deposit.
    function maxDeposit(address) public pure override returns (uint256) {
        return 0;
    }

    /// @notice Always 0: the vault mints no share.
    function maxMint(address) public pure override returns (uint256) {
        return 0;
    }
}
