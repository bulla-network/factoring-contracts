// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IRateModel} from "contracts/interfaces/IRateModel.sol";

/// @notice Stand-in for a rate model: a fixed quote.
contract PoolMockRateModel is IRateModel {
    function getBorrowRateBps(address, uint256, uint256) external pure returns (uint16) {
        return 1_000;
    }
}
