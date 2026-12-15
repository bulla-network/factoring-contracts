// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {MockUSDC} from "contracts/mocks/MockUSDC.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolCore} from "contracts/pool/PoolCore.sol";
import {TrancheVault} from "contracts/pool/TrancheVault.sol";
import {PoolTestSetup} from "./PoolTestSetup.sol";
import {PoolMockCreditModule} from "./mocks/PoolMockCreditModule.sol";
import {PoolMockQueue} from "./mocks/PoolMockQueue.sol";

/// @notice Drives a single-tranche pool through deposits, requests, claims, share transfers,
///         draws, repayments with interest or a loss, recoveries, keeper passes and direct
///         token transfers to PoolCore.
contract PoolInvariantHandler is Test {
    MockUSDC internal usdc;
    PoolCore internal core;
    TrancheVault internal vault;
    PoolMockCreditModule internal module;
    PoolMockQueue internal queue;

    address[] internal actors;
    /// @dev Assets sent to PoolCore outside any pool call: the only thing that may move `surplus`.
    uint256 public donated;
    uint256 public calls;

    constructor(MockUSDC usdc_, PoolCore core_, TrancheVault vault_, PoolMockCreditModule module_, PoolMockQueue queue_) {
        usdc = usdc_;
        core = core_;
        vault = vault_;
        module = module_;
        queue = queue_;
        actors.push(makeAddr("investor1"));
        actors.push(makeAddr("investor2"));
        actors.push(makeAddr("investor3"));
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function deposit(uint256 seed, uint256 assets) external {
        calls++;
        address a = _actor(seed);
        assets = bound(assets, 1, 1_000_000e6);
        if (vault.maxDeposit(a) == 0) return;
        usdc.mint(a, assets);
        vm.startPrank(a);
        usdc.approve(address(vault), assets);
        vault.deposit(assets, a);
        vm.stopPrank();
    }

    function requestRedeem(uint256 seed, uint256 shares) external {
        calls++;
        address a = _actor(seed);
        uint256 bal = vault.balanceOf(a);
        if (bal == 0) return;
        shares = bound(shares, 1, bal);
        vm.prank(a);
        vault.requestRedeem(shares, a, a);
    }

    function cancel(uint256 seed) external {
        calls++;
        uint256 n = queue.nextId();
        if (n <= 1) return;
        uint256 id = bound(seed, 1, n - 1);
        address controller = queue.getRequest(id).controller;
        if (vault.pendingRedeemRequest(id, controller) == 0) return;
        vm.prank(controller);
        vault.cancelRedeemRequest(id);
    }

    function claim(uint256 seed, uint256 shares) external {
        calls++;
        address a = _actor(seed);
        uint256 max = vault.maxRedeem(a);
        if (max == 0) return;
        shares = bound(shares, 1, max);
        vm.prank(a);
        vault.redeem(shares, a, a);
    }

    function transfer(uint256 seedFrom, uint256 seedTo, uint256 shares) external {
        calls++;
        address from = _actor(seedFrom);
        uint256 bal = vault.balanceOf(from);
        if (bal == 0) return;
        shares = bound(shares, 1, bal);
        vm.prank(from);
        vault.transfer(_actor(seedTo), shares);
    }

    function draw(uint256 amount) external {
        calls++;
        (uint256 liquidity,) = core.drawHeadroom();
        if (liquidity == 0) return;
        amount = bound(amount, 1, liquidity);
        module.draw(amount);
    }

    function repay(uint256 closed, uint256 returnedBps, uint256 interest) external {
        calls++;
        uint256 drawn = core.drawnCapitalOf(address(module));
        if (drawn == 0) return;
        closed = bound(closed, 1, drawn);
        uint256 returned = closed * bound(returnedBps, 0, 10_000) / 10_000;
        interest = bound(interest, 0, closed / 5);
        uint256 need = returned + interest;
        uint256 bal = usdc.balanceOf(address(module));
        if (bal < need) usdc.mint(address(module), need - bal);
        module.repay(closed, returned, interest);
    }

    function recover(uint256 amount) external {
        calls++;
        amount = bound(amount, 0, core.unrecoveredLoss(Tranche.JUNIOR) + 1_000e6);
        usdc.mint(address(module), amount);
        module.recover(amount);
    }

    function process(uint256 maxRequests) external {
        calls++;
        core.processRedemptions(bound(maxRequests, 0, 20));
    }

    function donate(uint256 amount) external {
        calls++;
        amount = bound(amount, 1, 1_000e6);
        usdc.mint(address(core), amount);
        donated += amount;
    }
}

/// @notice SOL-1 and SOL-2 of docs/v3/invariants.md on a single-tranche pool with the mock module,
///         plus the custody lines that keep them honest (SOL-3, SOL-5, NTC-1, WTF-10).
contract PoolInvariantTest is PoolTestSetup {
    PoolInvariantHandler internal handler;

    function setUp() public override {
        super.setUp();
        handler = new PoolInvariantHandler(usdc, core, vault, module, queue);
        targetContract(address(handler));
    }

    /// @dev SOL-1. `cash + idle + D >= S + J + C`.
    function invariant_SOL1_physicalSolvency() public view {
        uint256 cash = usdc.balanceOf(address(core));
        assertGe(
            cash + core.idleAssetsBooked() + core.drawnCapital(),
            core.trancheCapital(Tranche.SENIOR) + core.trancheCapital(Tranche.JUNIOR) + core.totalPendingClaims()
        );
    }

    /// @dev SOL-2. No pool call moves `surplus`: it equals what was sent to PoolCore outside a pool call.
    function invariant_SOL2_surplusMovesOnlyByDirectTransfers() public view {
        assertEq(_surplus(), int256(handler.donated()));
    }

    /// @dev SOL-3. Settled claims are backed by cash on PoolCore.
    function invariant_SOL3_claimsBackedByCash() public view {
        assertGe(usdc.balanceOf(address(core)), core.totalPendingClaims());
    }

    /// @dev SOL-5 / V31-6. The ledger agrees with the module.
    function invariant_SOL5_drawnLedger() public view {
        assertEq(core.drawnCapital(), core.drawnCapitalOf(address(module)));
        assertEq(core.drawnCapital(), module.drawnCapital());
    }

    /// @dev NTC-1. The vault holds exactly the shares of unsettled requests.
    function invariant_NTC1_vaultHoldsOnlyRequestShares() public view {
        assertEq(vault.balanceOf(address(vault)), queue.totalPendingShares(Tranche.JUNIOR));
    }

    /// @dev WTF-10. Single-tranche pool: nothing ever reaches Senior.
    function invariant_WTF10_juniorOnly() public view {
        assertEq(core.trancheCapital(Tranche.SENIOR), 0);
        assertEq(core.unrecoveredLoss(Tranche.SENIOR), 0);
        assertLe(core.drawnCapital(), core.trancheCapital(Tranche.JUNIOR));
    }

    function afterInvariant() external view {
        assertGt(handler.calls(), 0);
    }
}
