// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {FeeCalculationsV3Harness} from "../../../halmos/harness/FeeCalculationsV3Harness.sol";
import {FeeCalculationsV2_2Harness} from "../../../halmos/harness/FeeCalculationsV2_2Harness.sol";

/// @title The carried FeeCalculations matches the frozen V2.2 copy (differential fuzz, INV-7)
/// @notice The fuzz counterpart of test/halmos/FeeCalculationsCheck.t.sol, through the same two harnesses. It covers
///         `calculateTargetFees`, whose symbolic proof does not finish, and repeats the others at fuzz depth.
contract TestFeeCalculationsV2_2 is Test {
    FeeCalculationsV3Harness internal v3;
    FeeCalculationsV2_2Harness internal v22;

    function setUp() public {
        v3 = new FeeCalculationsV3Harness();
        v22 = new FeeCalculationsV2_2Harness();
    }

    function _same(bytes memory callData) internal view {
        (bool ok3, bytes memory out3) = address(v3).staticcall(callData);
        (bool ok22, bytes memory out22) = address(v22).staticcall(callData);
        assertEq(ok3, ok22, "one copy reverts and the other does not");
        assertEq(out3, out22, "the copies return different words");
    }

    function _realistic(uint256[6] memory amounts) internal pure returns (uint256[6] memory) {
        // invoice-sized amounts make the non-reverting paths common; the raw inputs keep the reverting ones
        for (uint256 i; i < 6; i++) {
            amounts[i] = amounts[i] % 1e30;
        }
        return amounts;
    }

    function testFuzz_targetFees_sameAsV2_2(
        uint256[6] memory amounts,
        uint16[3] memory bps,
        uint256 dueDate,
        uint16[3] memory extra,
        uint32 now_,
        bool realistic
    ) public {
        if (realistic) {
            amounts = _realistic(amounts);
            dueDate = uint256(now_) + dueDate % 400 days;
        }
        vm.warp(now_);
        _same(abi.encodeCall(v3.targetFees, (amounts, bps, dueDate, extra)));
    }

    function testFuzz_fees_sameAsV2_2(uint256[6] memory amounts, uint16[3] memory bps, uint256 secondsOfInterest, bool realistic)
        public
        view
    {
        if (realistic) {
            amounts = _realistic(amounts);
            secondsOfInterest %= 400 days;
        }
        _same(abi.encodeCall(v3.fees, (amounts, bps, secondsOfInterest)));
    }

    function testFuzz_kickback_sameAsV2_2(uint256[6] memory amounts, uint16[3] memory bps, uint32 now_, bool realistic)
        public
    {
        if (realistic) amounts = _realistic(amounts);
        vm.warp(now_);
        _same(abi.encodeCall(v3.kickback, (amounts, bps)));
    }
}
