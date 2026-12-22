// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IRewardHook} from "contracts/interfaces/IRewardHook.sol";
import {PoolMockCreditModule} from "./PoolMockCreditModule.sol";

/// @notice Reward hook stand-in: on the chosen share movement (a mint has `from` zero, a burn has
///         `to` zero) it has the credit module draw one unit of capital, a call into PoolCore
///         from inside a share mint or burn.
contract PoolMockRewardHook is IRewardHook {
    PoolMockCreditModule internal _module;
    address internal _from;
    address internal _to;

    function drawOn(PoolMockCreditModule module, address from, address to) external {
        _module = module;
        _from = from;
        _to = to;
    }

    function onShareBalanceChanged(address from, address to, uint256) external {
        if (address(_module) != address(0) && from == _from && to == _to) _module.draw(1);
    }
}
