// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {EqvWorld, V2World, V3World, WorldConfig} from "./EqvWorlds.t.sol";

/// @notice The V2.2 / V3 dual run (DEV-3251): one V2.2 world and one V3 world in the V2-equivalence configuration
///         (docs/v3/invariants.md, group 8), the same actors, every action applied to both with the same arguments,
///         and the EQV claims asserted after every step, to the wei.
/// @dev The first four conditions of group 8 are kept by how actions are made here, never by filtering a failure
///      (conditions 5 to 7, on the exit queue, are kept by `DualRunHandler` and shown in `DualRunFindings`):
///      1. every invoice is created due exactly `TENOR` (30 days) after the block it is approved and funded in, and
///         the V2.2 pool's flat 60 bps protocol fee meets the 730 bps a year the V3 fixture sets on the registry for
///         that tenor (60 * 365 / 30 == 730 exactly);
///      2. `_impair` refuses an impairment whose admin fee owed exceeds the gross LP credit it is charged against
///         (that is the only case that leaves a shortfall);
///      3. kickbacks are withdrawn at `_checkpoint`, before EQV-8 and EQV-9 are asserted;
///      4. `_reconcile` is called only on an invoice that is paid in full.
abstract contract DualRunBase is Test {
    uint256 internal constant TENOR = 30 days;
    uint256 internal constant GRACE = 60 days;
    uint16 internal constant PROTOCOL_FEE_BPS = 60;
    uint16 internal constant ADMIN_FEE_BPS = 50;
    uint16 internal constant TARGET_YIELD_BPS = 1000;
    uint16 internal constant INSURANCE_FEE_BPS = 100;
    uint16 internal constant IMPAIRMENT_GROSS_GAIN_BPS = 9000;
    uint16 internal constant RECOVERY_PROFIT_RATIO_BPS = 5000;
    uint256 internal constant MINT = 1_000_000_000e6;

    V2World internal v2;
    V3World internal v3;

    address internal owner = address(0x0A0A);
    address internal dao = address(0xDA0);
    address internal insurer = address(0x1999);
    address internal underwriter = address(0x1222);
    address internal inv1 = address(0x1001);
    address internal inv2 = address(0x1002);
    address internal inv3 = address(0x1003);
    address internal fac1 = address(0x2001);
    address internal fac2 = address(0x2002);
    address internal deb1 = address(0x3001);
    address internal deb2 = address(0x3002);

    address[] internal actors;
    address[] internal investors;

    // Last-step figures for EQV-10 (assets received and shares burned by exits).
    uint256 internal lastExitAssetsV2;
    uint256 internal lastExitAssetsV3;

    function _setUpWorlds() internal {
        investors.push(inv1);
        investors.push(inv2);
        investors.push(inv3);
        actors.push(owner);
        actors.push(dao);
        actors.push(insurer);
        actors.push(inv1);
        actors.push(inv2);
        actors.push(inv3);
        actors.push(fac1);
        actors.push(fac2);
        actors.push(deb1);
        actors.push(deb2);

        WorldConfig memory c = WorldConfig({
            owner: owner,
            dao: dao,
            insurer: insurer,
            underwriter: underwriter,
            protocolFeeBps: PROTOCOL_FEE_BPS,
            adminFeeBps: ADMIN_FEE_BPS,
            targetYieldBps: TARGET_YIELD_BPS,
            insuranceFeeBps: INSURANCE_FEE_BPS,
            impairmentGrossGainBps: IMPAIRMENT_GROSS_GAIN_BPS,
            recoveryProfitRatioBps: RECOVERY_PROFIT_RATIO_BPS,
            actors: actors,
            mintAmount: MINT
        });
        v2 = new V2World();
        v3 = new V3World();
        v2.init(c);
        v3.init(c);
        _assertStep("setup");
    }

    // ============ Actions, applied to both worlds ============

    function _deposit(address who, uint256 assets) internal returns (uint256 shares) {
        shares = v2.deposit(who, assets, who);
        uint256 s3 = v3.deposit(who, assets, who);
        assertEq(s3, shares, "deposit: shares minted");
        v3.settle();
        _assertStep("deposit");
    }

    /// @notice EQV-10 on the exit itself: assets paid now and shares burned now are equal.
    function _exit(address who, uint256 shares) internal returns (uint256 assets) {
        uint256 supply2 = v2.totalShares();
        uint256 supply3 = v3.totalShares();
        assets = v2.exit(who, shares, who);
        uint256 a3 = v3.exit(who, shares, who);
        v3.settle();
        assertEq(a3, assets, "EQV-10: assets paid by the exit");
        assertEq(supply3 - v3.totalShares(), supply2 - v2.totalShares(), "EQV-10: shares burned by the exit");
        _assertStep("exit");
    }

    /// @notice Condition 1: the invoice is created, approved and funded in one block, due `TENOR` later.
    function _createAndFund(
        address factorer,
        address debtor,
        uint256 amount,
        uint16 rateBps,
        uint16 spreadBps,
        uint16 approvedUpfrontBps,
        uint16 upfrontBps,
        address receiver,
        uint256 prepaid
    ) internal returns (uint256 id) {
        id = v2.createInvoice(factorer, debtor, amount, block.timestamp + TENOR, GRACE);
        assertEq(v3.createInvoice(factorer, debtor, amount, block.timestamp + TENOR, GRACE), id, "invoice ids");
        if (prepaid != 0) {
            v2.pay(debtor, id, prepaid);
            v3.pay(debtor, id, prepaid);
        }
        v2.approveInvoice(id, rateBps, spreadBps, approvedUpfrontBps);
        v3.approveInvoice(id, rateBps, spreadBps, approvedUpfrontBps);
        _assertStep("approve");
        uint256 n2 = v2.fund(factorer, id, upfrontBps, receiver);
        uint256 n3 = v3.fund(factorer, id, upfrontBps, receiver);
        assertEq(n3, n2, "fund: net funded amount");
        v3.settle();
        _assertStep("fund");
    }

    function _pay(uint256 id, address debtor, uint256 amount) internal {
        v2.pay(debtor, id, amount);
        v3.pay(debtor, id, amount);
        v3.settle();
        _assertStep("pay");
    }

    /// @notice Condition 4: only on an invoice paid in full.
    function _reconcile(uint256 id, address caller) internal {
        v2.reconcile(caller, id);
        v3.reconcile(caller, id);
        v3.settle();
        _assertStep("reconcile");
    }

    function _unfactor(uint256 id, address caller) internal {
        v2.unfactor(caller, id);
        v3.unfactor(caller, id);
        v3.settle();
        _assertStep("unfactor");
    }

    /// @notice Condition 2: the impairment leaves no admin fee shortfall (asserted before, not filtered after).
    function _impair(uint256 id) internal {
        (uint256 owed, uint256 credit) = v2.impairFigures(id);
        require(owed <= credit, "DualRun: this impairment would leave an admin fee shortfall (condition 2)");
        v2.impair(id);
        v3.impair(id);
        assertEq(v3.adminFeeShortfall(id), 0, "condition 2: no admin fee shortfall");
        v3.settle();
        _assertStep("impair");
    }

    function _transferShares(address from, address to, uint256 shares) internal {
        v2.transferShares(from, to, shares);
        v3.transferShares(from, to, shares);
        _assertStep("transfer");
    }

    function _warp(uint256 secs) internal {
        vm.warp(block.timestamp + secs);
        _assertStep("warp");
    }

    /// @notice EQV-8 and EQV-9 after every claim, escrow, kickback, V2.2 fee and insurance balance is withdrawn.
    function _checkpoint() internal {
        v2.checkpoint(actors);
        v3.checkpoint(actors);
        _assertStep("checkpoint");
        _assertBalancesOutside();
    }

    // ============ The claims ============

    /// @notice EQV-1 to EQV-7 and EQV-10 (investors' assets received), after every step.
    function _assertStep(string memory step) internal view {
        // EQV-1
        for (uint256 i = 0; i < actors.length; i++) {
            assertEq(v3.shareBalance(actors[i]), v2.shareBalance(actors[i]), string.concat("EQV-1 share balance of ", vm.toString(actors[i]), " @", step));
        }
        assertEq(v3.totalShares(), v2.totalShares(), string.concat("EQV-1 total supply @", step));
        // EQV-2 .. EQV-5
        assertEq(v3.capitalAccount(), v2.capitalAccount(), string.concat("EQV-2 capital @", step));
        assertEq(v3.drawn(), v2.drawn(), string.concat("EQV-3 drawn capital @", step));
        assertEq(v3.accrued(), v2.accrued(), string.concat("EQV-4 accrued profits @", step));
        assertEq(v3.liquidity(), v2.liquidity(), string.concat("EQV-5 liquidity @", step));
        // EQV-6
        _assertConversions(step);
        // EQV-7
        assertEq(v3.protocolFeeTotal(), v2.protocolFeeTotal(), string.concat("EQV-7 protocol fee @", step));
        assertEq(v3.adminFeeTotal(), v2.adminFeeTotal(), string.concat("EQV-7 admin fee @", step));
        // EQV-10, parts paid as liquidity arrives: an investor's assets move only by deposits and exits
        for (uint256 i = 0; i < investors.length; i++) {
            assertEq(v3.balanceOf(investors[i]), v2.balanceOf(investors[i]), string.concat("EQV-10 assets of ", vm.toString(investors[i]), " @", step));
        }
    }

    function _assertConversions(string memory step) internal view {
        uint256[8] memory amounts =
            [uint256(1), 7, 1e6, 123_456_789, 1e12 + 1, v2.totalShares(), v2.capitalAccount(), v2.liquidity()];
        for (uint256 i = 0; i < amounts.length; i++) {
            _assertConversionsAt(amounts[i], step);
        }
    }

    function _assertConversionsAt(uint256 a, string memory step) internal view {
        assertEq(v3.previewDeposit(a), v2.previewDeposit(a), string.concat("EQV-6 previewDeposit @", step));
        assertEq(v3.convertToShares(a), v2.convertToShares(a), string.concat("EQV-6 convertToShares @", step));
        assertEq(v3.convertToAssets(a), v2.convertToAssets(a), string.concat("EQV-6 convertToAssets @", step));
        assertEq(v3.previewRedeem(a), v2.previewRedeem(a), string.concat("EQV-6 previewRedeem/quoteRedeem @", step));
    }

    /// @notice EQV-8 and EQV-9; call only after both worlds' `checkpoint`.
    function _assertBalancesOutside() internal view {
        assertEq(v3.pendingClaims(), 0, "checkpoint: a V3 claim is left unpaid");
        assertEq(v3.kickbacksOwed(), 0, "checkpoint: a V3 kickback is left");
        assertEq(v3.escrowBalance(), 0, "checkpoint: the V3 fee escrow is not empty");
        for (uint256 i = 0; i < actors.length; i++) {
            assertEq(v3.balanceOf(actors[i]), v2.balanceOf(actors[i]), string.concat("EQV-8 asset balance of ", vm.toString(actors[i])));
        }
        assertEq(v3.poolHoldings(), v2.poolHoldings(), "EQV-9 pool asset balance");
    }
}
