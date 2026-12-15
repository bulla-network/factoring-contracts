// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {FeeCalculationsV3Harness} from "./harness/FeeCalculationsV3Harness.sol";
import {FeeCalculationsV2_2Harness} from "./harness/FeeCalculationsV2_2Harness.sol";

/// @title Symbolic proofs that the carried FeeCalculations and ApprovalPacking match V2.2 (Halmos, INV-7)
/// @notice Each check calls the copy in contracts/libraries/ and the frozen V2.2 copy in test/reference/v2_2/ with the
///         same symbolic inputs, through two harnesses that differ only in their imports, and asserts the same
///         outcome: both revert, or both return the same words. Equal results for every input are equal rounding:
///         the carried copy rounds as V2.2 does, wherever V2.2 rounds. Every input is a full `uint256` (the fee
///         inputs a `uint16`) unless the function states a bound. `calculateTargetFees` is left to a differential
///         fuzz test (test/foundry/v3/math/TestFeeCalculationsV2_2.t.sol): its paths do not finish in 10 minutes here. The fee checks need `--loop 8`, for the copy of
///         the six-word array: `make halmos` passes it.
contract FeeCalculationsCheck is Test {
    FeeCalculationsV3Harness internal v3;
    FeeCalculationsV2_2Harness internal v22;

    function setUp() public {
        v3 = new FeeCalculationsV3Harness();
        v22 = new FeeCalculationsV2_2Harness();
    }

    function _same(bytes memory callData) internal view {
        (bool ok3, bytes memory out3) = address(v3).staticcall(callData);
        (bool ok22, bytes memory out22) = address(v22).staticcall(callData);
        assert(ok3 == ok22);
        if (ok3) {
            assert(out3.length == out22.length);
            assert(keccak256(out3) == keccak256(out22));
        }
    }

    function check_perSecondInterestRateRay_sameAsV2_2(uint256 principal, uint16 targetYieldBps) public view {
        _same(abi.encodeCall(v3.perSecondInterestRateRay, (principal, targetYieldBps)));
    }

    function check_accruedInterest_sameAsV2_2(uint256 rateRay, uint256 secondsElapsed) public view {
        _same(abi.encodeCall(v3.accruedInterest, (rateRay, secondsElapsed)));
    }

    function check_fees_sameAsV2_2(uint256[6] calldata amounts, uint16[3] calldata bps, uint256 secondsOfInterest)
        public
        view
    {
        _same(abi.encodeCall(v3.fees, (amounts, bps, secondsOfInterest)));
    }

    function check_kickback_sameAsV2_2(uint256[6] calldata amounts, uint16[3] calldata bps) public view {
        _same(abi.encodeCall(v3.kickback, (amounts, bps)));
    }

    function check_packFees_sameAsV2_2(uint256 protocolFee, uint256 insurancePremium) public view {
        _same(abi.encodeCall(v3.packFees, (protocolFee, insurancePremium)));
    }

    function check_unpackFees_sameAsV2_2(uint256 packed) public view {
        _same(abi.encodeCall(v3.unpackFees, (packed)));
    }

    // ------------------------------------------------------------------
    // ApprovalPacking round trip
    // ------------------------------------------------------------------

    /// pack then unpack returns both fields, for every pair of uint128 values.
    function check_approvalPacking_roundTrip(uint128 protocolFee, uint128 insurancePremium) public view {
        uint256 packed = v3.packFees(protocolFee, insurancePremium);
        (uint256 fee, uint256 premium) = v3.unpackFees(packed);
        assert(fee == protocolFee);
        assert(premium == insurancePremium);
    }

    /// unpack then pack returns the word, for every word: no packed word is lost.
    function check_approvalPacking_unpackThenPack(uint256 packed) public view {
        (uint256 fee, uint256 premium) = v3.unpackFees(packed);
        assert(v3.packFees(fee, premium) == packed);
    }

    /// pack refuses a field above uint128 instead of truncating it.
    function check_approvalPacking_refusesOverflow(uint256 protocolFee, uint256 insurancePremium) public view {
        vm.assume(protocolFee > type(uint128).max || insurancePremium > type(uint128).max);
        (bool ok,) = address(v3).staticcall(abi.encodeCall(v3.packFees, (protocolFee, insurancePremium)));
        assert(!ok);
    }
}
