// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolMockCreditModule} from "./PoolMockCreditModule.sol";

/// @notice Demand book stand-in: a fill (of a deposit, or of `processDemands`) has the credit
///         module make the queued draw, then calls `bookCover` once per queued cover and pays it
///         from this contract's balance. It has only the functions PoolCore calls.
contract PoolMockDemandBook {
    struct Cover {
        Tranche tranche;
        uint256 assets;
    }

    Cover[] internal _covers;
    PoolMockCreditModule internal _drawModule;
    uint256 internal _drawPrincipal;

    function queueDraw(PoolMockCreditModule module, uint256 principal) external {
        _drawModule = module;
        _drawPrincipal = principal;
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
        if (_drawPrincipal != 0) _drawModule.draw(_drawPrincipal);
        IERC20 asset = IERC20(pool.asset());
        for (uint256 i; i < _covers.length; ++i) {
            asset.approve(msg.sender, _covers[i].assets);
            coverShares += pool.bookCover(_covers[i].tranche, receiver, _covers[i].assets);
        }
    }
}
