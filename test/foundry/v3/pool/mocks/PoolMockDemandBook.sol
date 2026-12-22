// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolMockCallback} from "./PoolMockCallback.sol";

/// @notice Demand book stand-in: a fill (of a deposit, or of `processDemands`) makes the chosen
///         call (`callOnFill`), then calls `bookCover` once per queued cover and pays it from this
///         contract's balance. It has only the functions PoolCore calls.
contract PoolMockDemandBook is PoolMockCallback {
    struct Cover {
        Tranche tranche;
        uint256 assets;
    }

    Cover[] internal _covers;

    function callOnFill(address target, bytes calldata data) external {
        _setCallback(target, data);
    }

    function queueCover(Tranche tranche, uint256 assets) external {
        _covers.push(Cover(tranche, assets));
    }

    function fillForDeposit(Tranche, uint256, uint256, address, address receiver) external returns (uint256) {
        return _fill(receiver);
    }

    /// @dev Reports the cover shares as `filled`, so a test reads them from `processDemands`.
    function process(uint256, address caller) external returns (uint256 filled, uint256 removed) {
        return (_fill(caller), 0);
    }

    function onDraw(address, uint256) external {}

    function _fill(address receiver) private returns (uint256 coverShares) {
        IPoolCore pool = IPoolCore(msg.sender);
        _callback();
        IERC20 asset = IERC20(pool.asset());
        for (uint256 i; i < _covers.length; ++i) {
            asset.approve(msg.sender, _covers[i].assets);
            coverShares += pool.bookCover(_covers[i].tranche, receiver, _covers[i].assets);
        }
    }
}
