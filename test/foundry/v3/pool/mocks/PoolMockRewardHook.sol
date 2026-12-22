// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IRewardHook} from "contracts/interfaces/IRewardHook.sol";
import {PoolMockCallback} from "./PoolMockCallback.sol";

/// @notice Reward hook stand-in: on the chosen share movement (a mint has `from` zero, a burn has
///         `to` zero) it makes the chosen call: a call into PoolCore from inside a share mint or
///         burn.
contract PoolMockRewardHook is IRewardHook, PoolMockCallback {
    address internal _from;
    address internal _to;

    function callOn(address target, bytes calldata data, address from, address to) external {
        _setCallback(target, data);
        _from = from;
        _to = to;
    }

    function onShareBalanceChanged(address from, address to, uint256) external {
        if (from == _from && to == _to) _callback();
    }
}
