// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {DualRunBase} from "./DualRunBase.t.sol";

/// @notice Scripted dual-run scenarios (DEV-3251): each runs one readable sequence on the V2.2 world and the V3 world
///         and asserts EQV-1 to EQV-7 and EQV-10 after every step (`DualRunBase._assertStep`), and EQV-8 / EQV-9 at
///         every `_checkpoint`. Each test is named after the claim it is written for; every test checks all claims.
contract DualRunScenarios is DualRunBase {
    function setUp() public {
        _setUpWorlds();
    }

    /// @dev A plain invoice: 100k, 10% a year, 10% spread, 80% upfront approved and taken.
    function _fundPlain(address factorer, address debtor, uint256 amount) internal returns (uint256) {
        return _createAndFund(factorer, debtor, amount, 1000, 1000, 8000, 8000, address(0), 0);
    }

    // ============ EQV-1: share balances and supply ============

    function test_EQV1_depositsAndShareTransfers() public {
        _deposit(inv1, 100_000e6);
        _deposit(inv2, 33_333_333_333);
        _transferShares(inv1, inv3, 12_345e6);
        _fundPlain(fac1, deb1, 50_000e6);
        _warp(7 days);
        _deposit(inv3, 777_777_777);
        _transferShares(inv2, inv1, 1);
        _checkpoint();
    }

    // ============ EQV-2 / EQV-4: capital and accrued profits ============

    function test_EQV2_EQV4_fundAccrueAndPayInFull() public {
        _deposit(inv1, 200_000e6);
        uint256 id = _fundPlain(fac1, deb1, 100_000e6);
        _warp(10 days);
        _warp(3 hours + 17);
        _pay(id, deb1, 100_000e6);
        _checkpoint();
    }

    function test_EQV2_EQV4_paidLate() public {
        _deposit(inv1, 200_000e6);
        uint256 id = _createAndFund(fac1, deb1, 100_000e6, 1500, 500, 9000, 7500, fac2, 0);
        _warp(45 days);
        _pay(id, deb1, 100_000e6);
        _checkpoint();
    }

    // ============ EQV-3: drawn capital ============

    function test_EQV3_severalInvoices() public {
        _deposit(inv1, 500_000e6);
        uint256 a = _fundPlain(fac1, deb1, 100_000e6);
        _warp(2 days);
        uint256 b = _createAndFund(fac2, deb2, 60_000e6, 2000, 0, 10000, 10000, address(0), 0);
        _warp(5 days);
        uint256 c = _createAndFund(fac1, deb2, 12_345_678_901, 500, 2500, 6000, 3000, fac2, 1_000e6);
        _warp(4 days);
        _pay(b, deb2, 60_000e6);
        _warp(20 days);
        _pay(a, deb1, 100_000e6);
        _pay(c, deb2, 12_345_678_901 - 1_000e6);
        _checkpoint();
    }

    // ============ EQV-5: liquidity, partial payments ============

    function test_EQV5_partialPaymentsThenFull() public {
        _deposit(inv1, 150_000e6);
        uint256 id = _fundPlain(fac1, deb1, 100_000e6);
        _warp(5 days);
        _pay(id, deb1, 30_000e6);
        _warp(5 days);
        _pay(id, deb1, 1);
        _warp(25 days);
        _pay(id, deb1, 100_000e6 - 30_000e6 - 1);
        _checkpoint();
    }

    // ============ EQV-6: conversions ============

    function testFuzz_EQV6_conversionsAtAnyAmount(uint256 amount, uint256 secs) public {
        amount = bound(amount, 0, 1e30);
        secs = bound(secs, 0, 40 days);
        _deposit(inv1, 300_000e6);
        uint256 id = _fundPlain(fac1, deb1, 100_000e6);
        _warp(secs);
        _assertConversionsAt(amount, "fuzz");
        _pay(id, deb1, 100_000e6);
        _assertConversionsAt(amount, "fuzz paid");
    }

    // ============ EQV-7: fee totals ============

    function test_EQV7_feesWithdrawnMidway() public {
        _deposit(inv1, 300_000e6);
        uint256 a = _fundPlain(fac1, deb1, 100_000e6);
        _checkpoint();
        _warp(15 days);
        _pay(a, deb1, 100_000e6);
        _checkpoint();
        uint256 b = _createAndFund(fac2, deb2, 80_000e6, 1200, 1500, 9000, 9000, address(0), 0);
        _warp(31 days);
        _pay(b, deb2, 80_000e6);
        _checkpoint();
    }

    // ============ EQV-8 / EQV-9: balances outside the pools ============

    function test_EQV8_EQV9_impairThenRecoverInFull() public {
        _deposit(inv1, 300_000e6);
        // an odd amount, so the recovery split has a remainder to round
        uint256 id = _fundPlain(fac1, deb1, 100_000_000_001);
        _warp(TENOR + GRACE + 1 days);
        _impair(id);
        assertFalse(v2.isActive(id), "impaired");
        _checkpoint();
        _warp(10 days);
        _pay(id, deb1, 40_000e6);
        _pay(id, deb1, 60_000_000_001);
        _checkpoint();
    }

    function test_EQV8_EQV9_impairAfterPartialPayment() public {
        _deposit(inv1, 300_000e6);
        uint256 id = _fundPlain(fac1, deb1, 100_000e6);
        _warp(20 days);
        _pay(id, deb1, 25_000e6);
        _warp(TENOR + GRACE);
        _impair(id);
        _checkpoint();
    }

    function test_EQV8_unfactorByFactorer() public {
        _deposit(inv1, 300_000e6);
        uint256 a = _fundPlain(fac1, deb1, 100_000e6);
        uint256 b = _createAndFund(fac2, deb2, 50_000e6, 1000, 1000, 8000, 8000, fac1, 0);
        _warp(6 days);
        _unfactor(a, fac1);
        _pay(b, deb2, 49_000e6);
        _warp(1 days);
        _unfactor(b, fac2);
        _checkpoint();
    }

    function test_EQV8_unfactorByPoolOwnerAfterImpairmentDate() public {
        _deposit(inv1, 300_000e6);
        uint256 id = _fundPlain(fac1, deb1, 100_000e6);
        _warp(10 days);
        _pay(id, deb1, 10_000e6);
        _warp(TENOR + GRACE);
        _unfactor(id, owner);
        _checkpoint();
    }

    // ============ EQV-10: exits ============

    function test_EQV10_exitPaidAtOnce() public {
        _deposit(inv1, 100_000e6);
        _deposit(inv2, 50_000e6);
        uint256 id = _fundPlain(fac1, deb1, 60_000e6);
        _warp(30 days);
        _pay(id, deb1, 60_000e6);
        _exit(inv1, 40_000e6);
        _checkpoint();
    }

    function test_EQV10_exitPaidInPartsAsLiquidityArrives() public {
        _deposit(inv1, 100_000e6);
        _deposit(inv2, 20_000e6);
        uint256 a = _fundPlain(fac1, deb1, 60_000e6);
        uint256 b = _fundPlain(fac2, deb2, 60_000e6);
        _warp(3 days);
        // more than the liquidity: part now, the rest queued
        uint256 paidNow = _exit(inv1, 90_000e6);
        assertGt(paidNow, 0, "part paid at once");
        assertFalse(v2.queueEmpty(), "the rest is queued in V2.2");
        assertFalse(v3.queueEmpty(), "the rest is queued in V3");
        _exit(inv2, 20_000e6);
        _warp(10 days);
        uint256 before = v2.balanceOf(inv1);
        _pay(a, deb1, 60_000e6);
        assertGt(v2.balanceOf(inv1), before, "a queued part was paid when the invoice was");
        _deposit(inv3, 5_000e6);
        _warp(25 days);
        _pay(b, deb2, 60_000e6);
        _checkpoint();
    }

    function test_EQV10_exitQueuedThenImpairmentAndUnfactor() public {
        _deposit(inv1, 100_000e6);
        uint256 a = _fundPlain(fac1, deb1, 70_000e6);
        uint256 b = _createAndFund(fac2, deb2, 30_000e6, 1000, 1000, 9000, 9000, address(0), 0);
        _exit(inv1, 50_000e6);
        _warp(TENOR + GRACE + 1);
        _impair(a);
        _unfactor(b, fac2);
        _checkpoint();
    }

    // ============ Reconcile (condition 4) ============

    /// @dev The paid callback is `reconcileSingleInvoice`; a direct call on an invoice paid in full is accepted by
    ///      neither as an action to compare (V2.2 reverts `InvoiceNotActive`, V3 returns without effect, INV-18), so
    ///      the reconcile step here is the callback of the payment in full.
    function test_EQV2_reconcileViaPaidCallback() public {
        _deposit(inv1, 300_000e6);
        uint256 id = _fundPlain(fac1, deb1, 100_000e6);
        _warp(29 days);
        _pay(id, deb1, 99_999e6);
        _pay(id, deb1, 1e6);
        vm.expectRevert();
        v2.reconcile(fac2, id);
        v3.reconcile(fac2, id);
        _assertStep("explicit reconcile, V3 no effect");
        _checkpoint();
    }
}
