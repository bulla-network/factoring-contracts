// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Test, console} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";
import {DualRunHandler} from "./DualRunHandler.t.sol";

/// @notice Stateful dual run (DEV-3251): Foundry invariant campaign over `DualRunHandler`. Every handler action
///         asserts EQV-1 to EQV-7 and EQV-10 after it, and `checkpoint` EQV-8 and EQV-9; the invariant functions
///         below assert them again on the state between calls, and `afterInvariant` ends each run with a checkpoint.
///         A handler revert fails the run (`fail-on-revert`): an action V2.2 accepts and V3 rejects is a divergence.
/// @dev Runs and depth, set inline below for each profile: `make test` (profiles `default` / `test`) runs 12 x 60;
///      `make test_eqv` (profile `eqv`) runs 64 x 200.
/// forge-config: default.invariant.runs = 12
/// forge-config: default.invariant.depth = 60
/// forge-config: default.invariant.fail-on-revert = true
/// forge-config: test.invariant.runs = 12
/// forge-config: test.invariant.depth = 60
/// forge-config: test.invariant.fail-on-revert = true
/// forge-config: eqv.invariant.runs = 64
/// forge-config: eqv.invariant.depth = 200
/// forge-config: eqv.invariant.fail-on-revert = true
contract DualRunFuzz is StdInvariant, Test {
    DualRunHandler internal handler;

    function setUp() public {
        handler = new DualRunHandler();
        // Selectors weighted by repetition: money in and invoices more often than the rarer endings.
        bytes4[] memory s = new bytes4[](19);
        s[0] = DualRunHandler.deposit.selector;
        s[1] = DualRunHandler.deposit.selector;
        s[2] = DualRunHandler.fund.selector;
        s[3] = DualRunHandler.fund.selector;
        s[4] = DualRunHandler.fund.selector;
        s[5] = DualRunHandler.pay.selector;
        s[6] = DualRunHandler.pay.selector;
        s[7] = DualRunHandler.exit.selector;
        s[8] = DualRunHandler.exit.selector;
        s[9] = DualRunHandler.warp.selector;
        s[10] = DualRunHandler.warp.selector;
        s[11] = DualRunHandler.warp.selector;
        s[12] = DualRunHandler.impair.selector;
        s[13] = DualRunHandler.unfactor.selector;
        s[14] = DualRunHandler.transfer.selector;
        s[15] = DualRunHandler.reconcile.selector;
        s[16] = DualRunHandler.checkpoint.selector;
        s[17] = DualRunHandler.impair.selector;
        s[18] = DualRunHandler.unfactor.selector;
        targetSelector(FuzzSelector({addr: address(handler), selectors: s}));
        targetContract(address(handler));
    }

    /// @notice EQV-1 to EQV-7 and EQV-10 on the state between calls.
    function invariant_EQV1_to_EQV7_EQV10() public view {
        handler.assertState();
    }

    /// @notice EQV-8 and EQV-9 at the end of every run, after a last checkpoint. Logs the successful actions per
    ///         kind summed over the runs so far: each run starts from a fresh handler, so the sums are carried in
    ///         process environment variables (`EQV_OK_<k>`), which runs do not reset. Reading only: the minimums are
    ///         asserted by `DualRunCoverage`, which is deterministic.
    function afterInvariant() public {
        handler.checkpoint();
        (uint256[13] memory ok,) = handler.counts();
        string memory line = "dual run, successful actions over the runs so far:";
        string[13] memory names = [
            "deposit", "exit", "fund", "payPart", "payFull", "recovery", "reconcile", "unfactorByFactorer",
            "unfactorByOwner", "impair", "transfer", "warp", "checkpoint"
        ];
        for (uint256 k = 0; k < 13; k++) {
            string memory key = string.concat("EQV_OK_", vm.toString(k));
            uint256 sum = vm.envOr(key, uint256(0)) + ok[k];
            vm.setEnv(key, vm.toString(sum));
            line = string.concat(line, " ", names[k], "=", vm.toString(sum));
        }
        string memory key2 = "EQV_RUNS";
        uint256 runs = vm.envOr(key2, uint256(0)) + 1;
        vm.setEnv(key2, vm.toString(runs));
        console.log("%s runs=%s", line, runs);
    }
}

/// @notice Coverage of the stateful dual run: drives `DualRunHandler` with pseudo-random actions from fixed seeds,
///         asserts the claims after every step as the campaign does, and checks that every action kind succeeded
///         many times, so a harness that only bounces off reverts fails here.
contract DualRunCoverage is Test {
    uint256 internal constant SEEDS = 12;
    uint256 internal constant STEPS = 150;

    function test_EQV_fuzzReachesEveryState() public {
        // hundreds of two-pool steps: past the block gas limit, and gas is not what this test measures
        vm.pauseGasMetering();
        uint256[13] memory total;
        uint256[13] memory totalRejected;
        uint256 skipped2;
        uint256 queued;
        uint256 queuedPaid;
        uint256 skipped1;
        uint256 skippedF2;
        uint256 skippedF3;
        for (uint256 seed = 0; seed < SEEDS; seed++) {
            DualRunHandler h = new DualRunHandler();
            uint256 r = uint256(keccak256(abi.encode("dual-run", seed)));
            for (uint256 step = 0; step < STEPS; step++) {
                r = uint256(keccak256(abi.encode(r)));
                _act(h, r);
            }
            h.checkpoint();
            (uint256[13] memory ok, uint256[13] memory rej) = h.counts();
            for (uint256 k = 0; k < 13; k++) {
                total[k] += ok[k];
                totalRejected[k] += rej[k];
            }
            skipped2 += h.impairSkippedCondition2();
            queued += h.exitsQueued();
            queuedPaid += h.queuedPartsPaid();
            skipped1 += h.exitSkippedFinding1();
            skippedF2 += h.exitSkippedFinding2();
            skippedF3 += h.skippedFinding3();
        }
        string[13] memory names = [
            "deposit",
            "exit",
            "fund",
            "pay part",
            "pay in full (reconcile callback)",
            "recovery of an impaired invoice",
            "explicit reconcile",
            "unfactor by factorer",
            "unfactor by owner",
            "impair",
            "share transfer",
            "warp",
            "checkpoint"
        ];
        for (uint256 k = 0; k < 13; k++) {
            console.log("%s: %s (rejected by V2.2: %s)", names[k], total[k], totalRejected[k]);
        }
        console.log("exits left queued: %s, queued parts paid later: %s", queued, queuedPaid);
        console.log("impairments skipped for condition 2: %s", skipped2);
        console.log("skipped for FINDING 1: %s, FINDING 2: %s, FINDING 3: %s", skipped1, skippedF2, skippedF3);
        for (uint256 k = 0; k < 13; k++) {
            // An explicit reconcile is never accepted by V2.2 (DualRunHandler.reconcile): no minimum.
            if (k == 6) continue;
            assertGe(total[k], 10, string.concat("dual run reached too few: ", names[k]));
        }
        assertGe(queued, 10, "dual run reached too few queued exits");
        assertGe(queuedPaid, 10, "dual run paid too few queued parts");
    }

    function _act(DualRunHandler h, uint256 r) internal {
        uint256 a = r >> 8;
        uint256 b = uint256(keccak256(abi.encode(r, 1)));
        uint256 c = uint256(keccak256(abi.encode(r, 2)));
        uint256 d = uint256(keccak256(abi.encode(r, 3)));
        uint256 choice = r % 22;
        if (choice < 3) h.deposit(a, b % 4 == 0 ? b : b % 300_000e6);
        else if (choice < 7) h.fund(a, b, c, d, a >> 16, b >> 16, c >> 16, d >> 16);
        else if (choice < 10) h.pay(a, b, c % 3 == 0);
        else if (choice < 12) h.exit(a, b % 2 == 0 ? type(uint256).max : b);
        else if (choice < 15) h.warp(b % 3 == 0 ? b % 1 days : b);
        else if (choice < 17) h.impair(a);
        else if (choice < 20) h.unfactor(a, b % 3 == 0);
        else if (choice < 21) h.transfer(a, b, c);
        else if (r % 44 < 42) h.checkpoint();
        else h.reconcile(a, b);
    }
}
