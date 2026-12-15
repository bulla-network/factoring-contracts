// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IRateModel} from "contracts/interfaces/IRateModel.sol";

/// @title TestRateModel
/// @notice Rate model of the V2-equivalence configuration (`docs/v3/invariants.md`, group 8). Not
///         in audit scope. The fixture sets, before each funding, the rate the V2.2 underwriter
///         passed for that invoice, and every quote returns it whatever the pool, amount or tenor.
contract TestRateModel is IRateModel {
    /// @notice The rate every quote returns, in bps a year.
    uint16 public rateBps;

    event RateSet(uint16 rateBps);

    constructor(uint16 rateBps_) {
        rateBps = rateBps_;
    }

    /// @notice Sets the rate the next quotes return. Anyone: a test helper.
    function setRateBps(uint16 rateBps_) external {
        rateBps = rateBps_;
        emit RateSet(rateBps_);
    }

    /// @inheritdoc IRateModel
    function getBorrowRateBps(address, uint256, uint256) external view returns (uint16) {
        return rateBps;
    }
}
