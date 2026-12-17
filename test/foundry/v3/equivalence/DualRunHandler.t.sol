// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {DualRunBase} from "./DualRunBase.t.sol";

/// @notice Bounded actions for the stateful dual run. Every action is applied to both worlds with the same
///         arguments and is followed by the EQV assertions of `DualRunBase` (EQV-8 / EQV-9 in `checkpoint`).
/// @dev The V2.2 pool is the reference: an action it rejects is skipped (and counted in `rejected`), since the claims
///      cover sequences both pools accept. An action it accepts and V3 rejects fails the run. The four conditions of
///      group 8 are kept by generation (see `DualRunBase`), and so are the V3 differences the spec states:
///      - a V3 vault holds the shares of a pending exit (EQV-1 counts them as the investor's), so an investor
///        transfers or exits only shares that are not already pending (`v3.freeShares`);
///      - condition 5, FINDING 1 (DualRunFindings): an investor exits only when no exit of theirs is pending, because a second
///        exit replaces the queued one in V2.2 and adds a request in V3. Counted in `exitSkippedFinding1`;
///      - condition 6, FINDING 2: with exits queued, an investor exits only when a settlement pass could pay nothing now
///        (V2.2 `maxRedeem() == 0`), since a V3 request runs a pass and a V2.2 one does not (`exitSkippedFinding2`);
///      - condition 7, FINDING 3: no action that runs a settlement pass (deposit, payment in full, unfactoring, impairment, exit)
///        while two or more investors have exits pending, since V2.2 computes a pass's share budget once and V3
///        per request, so V3 can pay the next request one share more (`skippedFinding3`);
///      - only invoices this handler funded are paid, unfactored or impaired, and only while active (an unfactored
///        invoice is the factorer's again).
contract DualRunHandler is DualRunBase {
    enum Kind {
        Deposit,
        Exit,
        Fund,
        PayPartial,
        PayFull,
        Recovery,
        Reconcile,
        UnfactorByFactorer,
        UnfactorByOwner,
        Impair,
        Transfer,
        Warp,
        Checkpoint
    }

    uint256 internal constant KINDS = 13;

    enum Status {
        None,
        Active,
        Impaired,
        Closed
    }

    struct Inv {
        uint256 id;
        address factorer;
        address debtor;
        uint256 amount;
        uint256 paid;
        uint256 due;
        Status status;
        // the debtor does not pay while the invoice is active, nor does the factorer unfactor it: it runs overdue
        bool defaulting;
    }

    uint256[KINDS] public ok;
    uint256[KINDS] public rejected;
    /// @notice Exits that left a part queued, and later actions that paid a queued part.
    uint256 public exitsQueued;
    uint256 public queuedPartsPaid;
    /// @notice Impairments skipped because they would leave an admin fee shortfall (condition 2).
    uint256 public impairSkippedCondition2;
    /// @notice Exits not made because the investor already had one pending (FINDING 1).
    uint256 public exitSkippedFinding1;
    uint256 public exitSkippedFinding2;
    /// @notice Actions not made because their settlement pass could burn shares for nothing (FINDING 3).
    uint256 public skippedFinding3;

    Inv[] internal invs;

    constructor() {
        _setUpWorlds();
    }

    function counts() external view returns (uint256[KINDS] memory, uint256[KINDS] memory) {
        return (ok, rejected);
    }

    function invoiceCount() external view returns (uint256) {
        return invs.length;
    }

    // ============ Actions ============

    function deposit(uint256 actorSeed, uint256 amount) external {
        address who = investors[actorSeed % investors.length];
        amount = _bound(amount, 1, 400_000e6);
        if (_finding3()) return;
        uint256[] memory before = _investorBalances();
        uint256 s2;
        try v2.deposit(who, amount, who) returns (uint256 s) {
            s2 = s;
        } catch {
            rejected[uint256(Kind.Deposit)]++;
            return;
        }
        uint256 s3;
        try v3.deposit(who, amount, who) returns (uint256 s) {
            s3 = s;
        } catch (bytes memory err) {
            _v3Rejected("deposit", err);
        }
        assertEq(s3, s2, "deposit: shares minted");
        _countQueuedPaid(before);
        _after(Kind.Deposit, "deposit");
    }

    function exit(uint256 actorSeed, uint256 shares) external {
        address who = investors[actorSeed % investors.length];
        uint256 free = v3.freeShares(who);
        if (free == 0) return;
        if (v3.shareBalance(who) != free) {
            exitSkippedFinding1++;
            return;
        }
        if (!v2.queueEmpty() && v2.maxRedeemNow() != 0) {
            exitSkippedFinding2++;
            return;
        }
        if (_finding3()) return;
        shares = _bound(shares, 1, free);
        uint256 supply2 = v2.totalShares();
        uint256 supply3 = v3.totalShares();
        uint256 a2;
        try v2.exit(who, shares, who) returns (uint256 a) {
            a2 = a;
        } catch {
            rejected[uint256(Kind.Exit)]++;
            return;
        }
        uint256 a3;
        try v3.exit(who, shares, who) returns (uint256 a) {
            a3 = a;
        } catch (bytes memory err) {
            _v3Rejected("exit", err);
        }
        v3.settle();
        assertEq(a3, a2, "EQV-10: assets paid by the exit");
        assertEq(supply3 - v3.totalShares(), supply2 - v2.totalShares(), "EQV-10: shares burned by the exit");
        if (!v2.queueEmpty()) exitsQueued++;
        _after(Kind.Exit, "exit");
    }

    function fund(
        uint256 who,
        uint256 amount,
        uint256 rate,
        uint256 spread,
        uint256 approvedUpfront,
        uint256 upfront,
        uint256 receiverSeed,
        uint256 prepaid
    ) external {
        address factorer = who % 2 == 0 ? fac1 : fac2;
        address debtor = (who >> 1) % 2 == 0 ? deb1 : deb2;
        amount = _bound(amount, 1_000e6, 300_000e6);
        rate = _bound(rate, 0, 3_000);
        spread = _bound(spread, 0, 3_000);
        approvedUpfront = _bound(approvedUpfront, 1_000, 10_000);
        upfront = _bound(upfront, 1_000, approvedUpfront);
        address receiver = receiverSeed % 3 == 0 ? address(0) : (receiverSeed % 3 == 1 ? fac1 : fac2);
        prepaid = prepaid % 4 == 0 ? _bound(prepaid, 1, amount / 2) : 0;

        uint256 due = block.timestamp + TENOR;
        uint256 id = v2.createInvoice(factorer, debtor, amount, due, GRACE);
        assertEq(v3.createInvoice(factorer, debtor, amount, due, GRACE), id, "invoice ids");
        if (prepaid != 0) {
            v2.pay(debtor, id, prepaid);
            v3.pay(debtor, id, prepaid);
        }
        v2.approveInvoice(id, uint16(rate), uint16(spread), uint16(approvedUpfront));
        v3.approveInvoice(id, uint16(rate), uint16(spread), uint16(approvedUpfront));
        _assertStep("approve");

        uint256 n2;
        try v2.fund(factorer, id, uint16(upfront), receiver) returns (uint256 n) {
            n2 = n;
        } catch {
            rejected[uint256(Kind.Fund)]++;
            return;
        }
        uint256 n3;
        try v3.fund(factorer, id, uint16(upfront), receiver) returns (uint256 n) {
            n3 = n;
        } catch (bytes memory err) {
            _v3Rejected("fund", err);
        }
        assertEq(n3, n2, "fund: net funded amount");
        invs.push(Inv(id, factorer, debtor, amount, prepaid, due, Status.Active, invs.length % 3 == 2));
        _after(Kind.Fund, "fund");
    }

    /// @notice A debtor payment; in full it calls `reconcileSingleInvoice` back (a recovery on an impaired invoice).
    function pay(uint256 invSeed, uint256 amount, bool full) external {
        // a third of the payments go to an impaired invoice first, so recoveries are reached
        (bool found, uint256 i) = invSeed % 3 == 0 ? _pick(invSeed / 3, Status.Impaired, Status.Impaired) : (false, 0);
        if (!found) (found, i) = _pick(invSeed, Status.Active, Status.Impaired);
        if (!found || (invs[i].defaulting && invs[i].status == Status.Active)) return;
        Inv storage inv = invs[i];
        uint256 remaining = inv.amount - inv.paid;
        // an impaired debtor settles in full half the time, so recoveries are reached
        if (inv.status == Status.Impaired && amount % 2 == 0) full = true;
        if (!full && remaining < 2) full = true;
        amount = full ? remaining : _bound(amount, 1, remaining - 1);
        if (full && _finding3()) return;
        Kind kind = !full ? Kind.PayPartial : (inv.status == Status.Impaired ? Kind.Recovery : Kind.PayFull);
        uint256[] memory before = _investorBalances();
        try v2.pay(inv.debtor, inv.id, amount) {}
        catch {
            rejected[uint256(kind)]++;
            return;
        }
        try v3.pay(inv.debtor, inv.id, amount) {}
        catch (bytes memory err) {
            _v3Rejected("pay", err);
        }
        inv.paid += amount;
        if (full) inv.status = Status.Closed;
        _countQueuedPaid(before);
        _after(kind, full ? "pay in full" : "pay part");
    }

    /// @notice Condition 4: only on an invoice paid in full. Its payment in full already reconciled it through the
    ///         paid callback, so V2.2 rejects it (`InvoiceNotActive`) and the step is skipped (V3 returns without
    ///         effect, INV-18).
    function reconcile(uint256 invSeed, uint256 callerSeed) external {
        (bool found, uint256 i) = _pick(invSeed, Status.Closed, Status.Closed);
        if (!found) return;
        Inv storage inv = invs[i];
        if (inv.paid != inv.amount) return;
        address caller = actors[callerSeed % actors.length];
        try v2.reconcile(caller, inv.id) {}
        catch {
            rejected[uint256(Kind.Reconcile)]++;
            return;
        }
        try v3.reconcile(caller, inv.id) {}
        catch (bytes memory err) {
            _v3Rejected("reconcile", err);
        }
        _after(Kind.Reconcile, "reconcile");
    }

    function unfactor(uint256 invSeed, bool byOwner) external {
        (bool found, uint256 i) = byOwner ? _pickOverdue(invSeed) : _pick(invSeed, Status.Active, Status.Active);
        if (!found || (!byOwner && invs[i].defaulting) || _finding3()) return;
        Inv storage inv = invs[i];
        address caller = byOwner ? owner : inv.factorer;
        Kind kind = byOwner ? Kind.UnfactorByOwner : Kind.UnfactorByFactorer;
        uint256[] memory before = _investorBalances();
        try v2.unfactor(caller, inv.id) {}
        catch {
            rejected[uint256(kind)]++;
            return;
        }
        try v3.unfactor(caller, inv.id) {}
        catch (bytes memory err) {
            _v3Rejected("unfactor", err);
        }
        inv.status = Status.Closed;
        _countQueuedPaid(before);
        _after(kind, byOwner ? "unfactor by owner" : "unfactor by factorer");
    }

    /// @notice Condition 2: an impairment that would leave an admin fee shortfall is not made.
    function impair(uint256 invSeed) external {
        (bool found, uint256 i) = _pickOverdue(invSeed);
        if (!found || _finding3()) return;
        Inv storage inv = invs[i];
        (uint256 owed, uint256 credit) = v2.impairFigures(inv.id);
        if (owed > credit) {
            impairSkippedCondition2++;
            return;
        }
        uint256[] memory before = _investorBalances();
        try v2.impair(inv.id) {}
        catch {
            rejected[uint256(Kind.Impair)]++;
            return;
        }
        try v3.impair(inv.id) {}
        catch (bytes memory err) {
            _v3Rejected("impair", err);
        }
        assertEq(v3.adminFeeShortfall(inv.id), 0, "condition 2: no admin fee shortfall");
        inv.status = Status.Impaired;
        _countQueuedPaid(before);
        _after(Kind.Impair, "impair");
    }

    function transfer(uint256 fromSeed, uint256 toSeed, uint256 shares) external {
        address from = investors[fromSeed % investors.length];
        address to = investors[toSeed % investors.length];
        uint256 free = v3.freeShares(from);
        if (free == 0) return;
        shares = _bound(shares, 1, free);
        try v2.transferShares(from, to, shares) {}
        catch {
            rejected[uint256(Kind.Transfer)]++;
            return;
        }
        try v3.transferShares(from, to, shares) {}
        catch (bytes memory err) {
            _v3Rejected("transfer", err);
        }
        _after(Kind.Transfer, "transfer");
    }

    function warp(uint256 secs) external {
        secs = _bound(secs, 1, 40 days);
        vm.warp(block.timestamp + secs);
        _after(Kind.Warp, "warp");
    }

    /// @notice EQV-8 and EQV-9.
    function checkpoint() external {
        v2.checkpoint(actors);
        v3.checkpoint(actors);
        _assertStep("checkpoint");
        _assertBalancesOutside();
        ok[uint256(Kind.Checkpoint)]++;
    }

    /// @notice The claims on the current state, for the invariant functions.
    function assertState() external view {
        _assertStep("invariant");
    }

    // ============ Internals ============

    function _after(Kind kind, string memory step) internal {
        v3.settle();
        _assertStep(step);
        ok[uint256(kind)]++;
    }

    function _v3Rejected(string memory action, bytes memory err) internal pure {
        revert(string.concat("DualRun: V3 rejected a ", action, " V2.2 accepted: ", vm.toString(err)));
    }

    /// @dev The first invoice from `seed` on whose status is `a` or `b`.
    function _pick(uint256 seed, Status a, Status b) internal view returns (bool, uint256) {
        uint256 n = invs.length;
        if (n == 0) return (false, 0);
        uint256 start = seed % n;
        for (uint256 k = 0; k < n; k++) {
            uint256 i = (start + k) % n;
            if (invs[i].status == a || invs[i].status == b) return (true, i);
        }
        return (false, 0);
    }

    /// @dev FINDING 3 state: exits of two or more investors pending (with FINDING 1 kept out, one each).
    function _finding3() internal returns (bool) {
        uint256 pending;
        for (uint256 i = 0; i < investors.length; i++) {
            if (v3.shareBalance(investors[i]) != v3.freeShares(investors[i])) pending++;
        }
        if (pending < 2) return false;
        skippedFinding3++;
        return true;
    }

    /// @dev The first active invoice from `seed` on that is past its impairment date (due date plus grace period).
    function _pickOverdue(uint256 seed) internal view returns (bool, uint256) {
        uint256 n = invs.length;
        if (n == 0) return (false, 0);
        uint256 start = seed % n;
        for (uint256 k = 0; k < n; k++) {
            uint256 i = (start + k) % n;
            if (invs[i].status == Status.Active && block.timestamp > invs[i].due + GRACE) return (true, i);
        }
        return (false, 0);
    }

    function _investorBalances() internal view returns (uint256[] memory b) {
        b = new uint256[](investors.length);
        for (uint256 i = 0; i < investors.length; i++) {
            b[i] = v2.balanceOf(investors[i]);
        }
    }

    /// @dev An investor's asset balance rises only when an exit is paid; outside `exit` that is a queued part.
    function _countQueuedPaid(uint256[] memory before) internal {
        for (uint256 i = 0; i < investors.length; i++) {
            if (v2.balanceOf(investors[i]) > before[i]) {
                queuedPartsPaid++;
                return;
            }
        }
    }
}
