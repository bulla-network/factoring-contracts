// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Stand-in for the empty idle vault (DEV-3291): an ERC-4626 vault that accepts no deposit.
contract PoolMockIdleVault is ERC4626 {
    constructor(IERC20 asset_) ERC20("Empty idle", "EIDLE") ERC4626(asset_) {}

    function maxDeposit(address) public pure override returns (uint256) {
        return 0;
    }

    function maxMint(address) public pure override returns (uint256) {
        return 0;
    }
}
