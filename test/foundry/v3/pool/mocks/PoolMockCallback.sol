// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

/// @notice A call a stand-in makes back into the pool, once, passing its revert on.
abstract contract PoolMockCallback {
    address private _target;
    bytes private _data;

    function _setCallback(address target, bytes calldata data) internal {
        _target = target;
        _data = data;
    }

    function _callback() internal {
        address target = _target;
        if (target == address(0)) return;
        _target = address(0);
        (bool ok, bytes memory ret) = target.call(_data);
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }
}
