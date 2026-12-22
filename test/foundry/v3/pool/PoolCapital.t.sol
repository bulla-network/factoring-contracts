// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Vm} from "forge-std/Vm.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolTestSetup} from "./PoolTestSetup.sol";
import {PoolMockCreditModule} from "./mocks/PoolMockCreditModule.sol";
import {PoolSameTransaction} from "./mocks/PoolSameTransaction.sol";

/// @notice Returns, recoveries, deposits and the capital views of `PoolCapital`: the cases
///         `PoolCore.t.sol` leaves out (zero amounts, partial closes, a second loss, two modules).
contract PoolCapitalTest is PoolTestSetup {
    // ------------------------------------------------------------------
    // returnCapital
    // ------------------------------------------------------------------

    function test_returnCapital_ofNothingMakesNoTransfer() public {
        vm.expectCall(address(usdc), abi.encodeWithSelector(IERC20.transferFrom.selector), 0);
        module.repay(0, 0, 0);
    }

    function test_returnCapital_withoutLossOrInterestEmitsNeither() public {
        _deposit(alice, 1_000e6);
        module.draw(600e6);

        vm.recordLogs();
        _repay(600e6, 600e6, 0);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(_emitted(logs, IPoolCore.LossRealized.selector), 0);
        assertEq(_emitted(logs, IPoolCore.TrancheCapitalChanged.selector), 0);
        assertEq(_emitted(logs, IPoolCore.CapitalReturned.selector), 1);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 1_000e6);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 0);
    }

    function test_returnCapital_partialCloseLowersTheModulesDrawnCapitalByTheClosedPart() public {
        _deposit(alice, 1_000e6);
        module.draw(300e6);
        module.draw(200e6);

        _repay(100e6, 100e6, 0);

        assertEq(core.drawnCapital(), 400e6);
        assertEq(core.drawnCapitalOf(address(module)), 400e6);
    }

    function test_returnCapital_secondLossAddsToTheUnrecoveredLoss() public {
        _deposit(alice, 1_000e6);
        module.draw(600e6);

        _repay(300e6, 200e6, 0);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 100e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 900e6);

        _repay(200e6, 100e6, 0);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 200e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 800e6);
        assertEq(core.drawnCapital(), 100e6);
        assertEq(core.drawnCapitalOf(address(module)), 100e6);
    }

    // ------------------------------------------------------------------
    // recoverLoss
    // ------------------------------------------------------------------

    function test_recoverLoss_ofNothingMakesNoTransfer() public {
        vm.expectCall(address(usdc), abi.encodeWithSelector(IERC20.transferFrom.selector), 0);
        module.recover(0);
    }

    function test_recoverLoss_partialRecoveryLowersTheLossByTheRecoveredAmount() public {
        _deposit(alice, 1_000e6);
        module.draw(600e6);
        _repay(300e6, 100e6, 0);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 200e6);

        usdc.mint(address(module), 80e6);
        module.recover(50e6);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 150e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 850e6);

        module.recover(30e6);
        assertEq(core.unrecoveredLoss(Tranche.JUNIOR), 120e6);
        assertEq(core.trancheCapital(Tranche.JUNIOR), 880e6);
    }

    // ------------------------------------------------------------------
    // recordDeposit
    // ------------------------------------------------------------------

    function test_deposit_settlesAMaturedRedemptionRequest() public {
        _deposit(alice, 1_000e6);
        module.draw(1_000e6);
        uint256 id = _request(alice, 400e6);
        assertEq(core.pendingClaims(id), 0);

        _deposit(bob, 500e6);

        assertEq(vault.pendingRedeemRequest(id, alice), 0);
        assertEq(vault.claimableRedeemRequest(id, alice), 400e6);
        assertEq(core.pendingClaims(id), 400e6);
        assertEq(vault.totalSupply(), 1_100e6);
    }

    function test_deposit_releasesTheLock() public {
        PoolSameTransaction caller = new PoolSameTransaction();
        usdc.mint(address(caller), 1_000e6);

        caller.depositThenSettle(vault, core, 1_000e6);

        assertEq(vault.balanceOf(address(caller)), 1_000e6);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    function test_trancheAccruedInterest_isAllJuniors() public {
        _deposit(alice, 1_000e6);
        module.setAccruedProfits(250e6);

        assertEq(core.trancheAccruedInterest(Tranche.SENIOR), 0);
        assertEq(core.trancheAccruedInterest(Tranche.JUNIOR), 250e6);
    }

    function test_trancheAccruedProfits_addsUpTheModules() public {
        _deposit(alice, 1_000e6);
        PoolMockCreditModule second = PoolMockCreditModule(Clones.clone(address(moduleImpl)));
        second.initialize(address(core), address(usdc));
        vm.prank(owner);
        core.proposeCreditModule(address(second));
        vm.warp(block.timestamp + 5 days);
        vm.prank(owner);
        core.activateCreditModule(address(second));

        module.setAccruedProfits(100);
        second.setAccruedProfits(200);

        assertEq(core.trancheAccruedProfits(Tranche.JUNIOR), 300);
    }

    /// @dev How many of `logs` PoolCore emitted with `topic0`.
    function _emitted(Vm.Log[] memory logs, bytes32 topic0) internal view returns (uint256 n) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(core) && logs[i].topics[0] == topic0) ++n;
        }
    }
}
