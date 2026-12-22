// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IRewardHook} from "contracts/interfaces/IRewardHook.sol";
import {PoolMockCreditModule} from "./PoolMockCreditModule.sol";

/// @notice Reward hook stand-in: when shares are minted to the chosen receiver, it has the credit
///         module draw one unit of capital, a call into PoolCore from inside a share mint.
contract PoolMockRewardHook is IRewardHook {
    PoolMockCreditModule internal _module;
    address internal _receiver;

    function drawOnMintTo(PoolMockCreditModule module, address receiver) external {
        _module = module;
        _receiver = receiver;
    }

    function onShareBalanceChanged(address from, address to, uint256) external {
        if (from == address(0) && to == _receiver) _module.draw(1);
    }
}
