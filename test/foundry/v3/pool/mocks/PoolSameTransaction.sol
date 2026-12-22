// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {TrancheVault} from "contracts/pool/TrancheVault.sol";
import {PoolMockCreditModule} from "./PoolMockCreditModule.sol";

/// @notice Makes two pool calls in one transaction. PoolCore's lock is transient storage, which
///         the separate calls of a test do not share, so only this shows a lock left closed.
contract PoolSameTransaction {
    function drawThenSettle(PoolMockCreditModule module, IPoolCore core, uint256 principal) external {
        module.draw(principal);
        core.processRedemptions(1);
    }

    /// @dev Deposits `assets` of its own balance.
    function depositThenSettle(TrancheVault vault, IPoolCore core, uint256 assets) external {
        IERC20(vault.asset()).approve(address(vault), assets);
        vault.deposit(assets, address(this));
        core.processRedemptions(1);
    }
}
