// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {DualRunBase} from "./DualRunBase.sol";

/// @notice FINDINGS of the dual run (DEV-3251): divergences between V2.2 and V3 that group 8 of docs/v3/invariants.md
///         does not explain. Each test is the minimal sequence that shows one, and asserts the two values as they
///         are today, so the suite stays green and the test fails the day the behaviour changes on either side.
///         These are reported, not fixed. `DualRunHandler` keeps out of each one by generation, as its NatSpec says.
contract DualRunFindings is DualRunBase {
    function setUp() public {
        _setUpWorlds();
    }

    /// @notice FINDING 1. A second exit by an investor whose first exit is still queued: the V2.2 queue cancels the
    ///         queued exit and queues the new one (`RedemptionQueue.queueRedemption`, `_cancelExistingRedemptionsForOwner`),
    ///         capped at the investor's whole balance, queued shares included; V3 keeps both requests. The investor
    ///         then has 30k shares pending in V2.2 and 50k in V3, and, once paid, receives different amounts (EQV-10).
    function test_FINDING1_secondExitWhileQueued_V22ReplacesTheQueuedExit() public {
        _deposit(inv1, 100_000e6);
        _fundPlain(100_000e6);
        // nothing liquid: both exits are queued whole
        _exit(inv1, 20_000e6);
        v2.exit(inv1, 30_000e6, inv1);
        v3.exit(inv1, 30_000e6, inv1);
        v3.settle();

        // the shares that would leave when liquidity comes: V2.2 queue entry against V3 escrow
        (, , uint256 queuedV2,) = _v2QueueHead();
        assertEq(queuedV2, 30_000e6, "V2.2: the second exit replaced the first");
        assertEq(v3.shareBalance(inv1) - v3.freeShares(inv1), 50_000e6, "V3: both exits pending");

        // liquidity arrives: V2.2 pays 30k shares, V3 pays 50k (price still 1:1, no time passed)
        uint256 before2 = v2.balanceOf(inv1);
        uint256 before3 = v3.balanceOf(inv1);
        v2.deposit(inv2, 100_000e6, inv2);
        v3.deposit(inv2, 100_000e6, inv2);
        v3.settle();
        assertEq(v2.balanceOf(inv1) - before2, 30_000e6, "V2.2 pays the second exit only");
        assertEq(v3.balanceOf(inv1) - before3, 50_000e6, "V3 pays both exits");
    }

    /// @notice FINDING 2. An exit request runs a settlement pass in V3 (`TrancheVault.requestRedeem`) and not in
    ///         V2.2: with exits already queued, V2.2 `redeem` only queues (`processRedemptionQueue` is not called).
    ///         It shows when a fresh pass can pay something the last pass left: after a loss (price below 1) a
    ///         pass that stops on a partly paid request can leave 1 wei of liquidity, worth a share at that price.
    ///         Both pools leave it (their passes compute the same); V3 pays it to the queued investor at the next
    ///         request, V2.2 at its next deposit, payment, unfactoring or impairment.
    function test_FINDING2_exitRequestSettlesTheQueueInV3Only() public {
        _deposit(inv1, 100_000e6);
        _deposit(inv2, 50_000e6);
        uint256 small = _createAndFund(fac1, deb1, 1_000e6, 0, 0, 10000, 10000, address(0), 0);
        _createAndFund(fac2, deb2, (v2.liquidity() * 99) / 100, 1000, 1000, 10000, 10000, address(0), 0);
        _exit(inv1, v3.freeShares(inv1)); // mostly queued
        _warp(TENOR + GRACE + 1);
        _impair(small); // a pass at a price below 1 pays part of inv1's exit
        assertFalse(v2.queueEmpty(), "inv1 still queued");
        assertLt(v2.capitalAccount(), v2.totalShares(), "price below 1");
        assertEq(v2.liquidity(), 1, "1 wei of liquidity left by the pass, in both (EQV-5 held)");

        uint256 inv1Shares = v2.shareBalance(inv1);
        uint256 supply2 = v2.totalShares();
        uint256 supply3 = v3.totalShares();
        uint256 inv1Assets = v2.balanceOf(inv1);
        v2.exit(inv2, 1_000e6, inv2);
        v3.exit(inv2, 1_000e6, inv2);
        v3.settle();
        assertEq(supply2 - v2.totalShares(), 0, "V2.2: the request only queues");
        assertEq(v2.shareBalance(inv1), inv1Shares, "V2.2: inv1 keeps its shares");
        // V3: the request's pass settles 1 share of inv1 and 1 share of inv2's new request, each for 0 assets
        assertEq(supply3 - v3.totalShares(), 2, "V3: the request's pass burns 2 shares");
        assertEq(v3.shareBalance(inv1), inv1Shares - 1, "V3: 1 share of inv1");
        assertEq(v3.balanceOf(inv1), inv1Assets, "V3: for nothing");
        assertEq(v3.liquidity(), 1, "V3: the wei is still there");
    }

    /// @notice FINDING 3. A settlement pass over several queued exits: V2.2 `processRedemptionQueue` computes its
    ///         share budget once, `convertToShares(liquidity)` at the start, and spends it request by request; V3
    ///         `PoolCore.settleRequest` recomputes it from the liquidity left for each request. When paying one
    ///         request whole rounds its assets down, the liquidity left can be worth one more share: V3 pays it to
    ///         the next request in the same pass, V2.2 leaves it for its next pass. Here the price is above 1.
    function test_FINDING3_settlementPassPaysOneMoreShareInV3() public {
        _deposit(inv1, 10_000e6);
        _deposit(inv2, 90_000_000_005);
        uint256 a = _createAndFund(fac1, deb1, 50_000e6, 100, 0, 10000, 10000, address(0), 0);
        _createAndFund(fac2, deb2, (v2.liquidity() * 999) / 1000, 1000, 1000, 10000, 10000, address(0), 0);
        _exit(inv1, 50_000_727);
        _exit(inv2, v3.freeShares(inv2));
        _warp(20 days);
        uint256 inv2Shares = v2.shareBalance(inv2);
        // the payment in full returns capital; the pass pays inv1 whole, then part of inv2
        v2.pay(deb1, a, 50_000e6);
        v3.pay(deb1, a, 50_000e6);
        v3.settle();
        assertGt(v2.capitalAccount(), v2.totalShares(), "price above 1");
        uint256 paid2 = inv2Shares - v2.shareBalance(inv2);
        uint256 paid3 = inv2Shares - v3.shareBalance(inv2);
        assertEq(paid3, paid2 + 1, "V3 settles one more of inv2's shares in the same pass");
    }

    /// @notice FINDING 3b, the same in its edge case: at a price below 1, with 1 wei liquid, the share V3 settles
    ///         is worth less than a wei, so it is burned for 0 assets and the wei stays for the next request, once
    ///         per queued request in each pass (V2.2: once per pass).
    function test_FINDING3b_zeroAssetSettlementBurnsOneSharePerRequestInV3() public {
        _deposit(inv1, 100_000e6);
        _deposit(inv2, 50_000e6);
        uint256 small = _createAndFund(fac1, deb1, 1_000e6, 0, 0, 10000, 10000, address(0), 0);
        _createAndFund(fac2, deb2, (v2.liquidity() * 99) / 100, 1000, 1000, 10000, 10000, address(0), 0);
        _exit(inv1, v3.freeShares(inv1));
        _exit(inv2, v3.freeShares(inv2)); // both queued, neither pool has run a pass since
        _warp(TENOR + GRACE + 1);
        uint256 supply2 = v2.totalShares();
        uint256 supply3 = v3.totalShares();
        // the impairment's pass: pays part of inv1's exit and stops on it, 1 wei left
        v2.impair(small);
        v3.impair(small);
        v3.settle();
        uint256 burned2 = supply2 - v2.totalShares();
        uint256 burned3 = supply3 - v3.totalShares();
        assertEq(v2.liquidity(), 1, "V2.2: 1 wei left");
        assertEq(v3.liquidity(), 1, "V3: 1 wei left");
        // V3 settles one more share, from inv2's request, for nothing
        assertEq(burned3, burned2 + 1, "V3 burns one share more");
        assertEq(v3.shareBalance(inv2) + 1, v2.shareBalance(inv2), "inv2's share");
    }

    function _fundPlain(uint256 amount) internal returns (uint256) {
        return _createAndFund(fac1, deb1, amount, 1000, 1000, 10000, 10000, address(0), 0);
    }

    function _v2QueueHead() internal view returns (address, address, uint256, uint256) {
        return v2.queueHead();
    }
}
