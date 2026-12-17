// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IRateModel} from "contracts/interfaces/IRateModel.sol";

/// @title TestRateModel
/// @notice Rate model of the V2-equivalence configuration (`docs/v3/invariants.md`, group 8). Not
///         in audit scope. The fixture sets, before each funding, the rate the V2.2 underwriter
///         passed for that invoice, and every quote returns it whatever the pool, amount or tenor.
///         A batch that funds invoices approved at different rates sets one rate per draw amount
///         and tenor (`setRateFor`); a quote for a draw with no such rate returns `rateBps`.
contract TestRateModel is IRateModel {
    /// @notice The rate every quote returns, in bps a year.
    uint16 public rateBps;

    /// @dev Rate plus one, by `keccak256(abi.encode(drawAmount, tenorSeconds))`; 0 when unset.
    ///      Storage slot 1: `V3Fixture` writes it with `vm.store`.
    mapping(bytes32 => uint32) private _rateFor;

    event RateSet(uint16 rateBps);

    constructor(uint16 rateBps_) {
        rateBps = rateBps_;
    }

    /// @notice Sets the rate the next quotes return. Anyone: a test helper.
    function setRateBps(uint16 rateBps_) external {
        rateBps = rateBps_;
        emit RateSet(rateBps_);
    }

    /// @notice Sets the rate quotes for a draw of `drawAmount` over `tenorSeconds` return.
    ///         Anyone: a test helper.
    function setRateFor(uint256 drawAmount, uint256 tenorSeconds, uint16 rateBps_) external {
        _rateFor[keccak256(abi.encode(drawAmount, tenorSeconds))] = uint32(rateBps_) + 1;
    }

    /// @inheritdoc IRateModel
    function getBorrowRateBps(address, uint256 drawAmount, uint256 tenorSeconds) external view returns (uint16) {
        uint32 set = _rateFor[keccak256(abi.encode(drawAmount, tenorSeconds))];
        return set == 0 ? rateBps : uint16(set - 1);
    }
}
