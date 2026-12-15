// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {IRateModel} from "contracts/interfaces/IRateModel.sol";
import {TestRateModel} from "../helpers/TestRateModel.sol";

contract SmallTestRateModelTest is Test {
    function testFuzz_returnsTheRateLastSetWhateverTheQuery(
        uint16 initial,
        uint16 next,
        address pool,
        uint256 draw,
        uint256 tenor
    ) public {
        TestRateModel model = new TestRateModel(initial);
        IRateModel m = IRateModel(address(model));
        assertEq(m.getBorrowRateBps(pool, draw, tenor), initial);
        model.setRateBps(next);
        assertEq(m.getBorrowRateBps(pool, draw, tenor), next);
        assertEq(model.rateBps(), next);
    }
}
