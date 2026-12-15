// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {MockUSDC} from "contracts/mocks/MockUSDC.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolCore} from "contracts/pool/PoolCore.sol";
import {PoolSettings} from "contracts/pool/PoolSettings.sol";
import {TrancheVault} from "contracts/pool/TrancheVault.sol";
import {PoolTestSetup} from "./PoolTestSetup.sol";
import {PoolMockCreditModule} from "./mocks/PoolMockCreditModule.sol";
import {PoolMockQueue} from "./mocks/PoolMockQueue.sol";
import {PoolMockIdleVault} from "./mocks/PoolMockIdleVault.sol";

/// @notice Drives a single-tranche pool through deposits, requests, claims, share transfers,
///         draws, repayments with interest or a loss, recoveries, keeper passes, direct
///         token transfers to PoolCore, and the idle position: rebalances with a moving buffer,
///         harvests, and a yield or a loss of the idle vault.
contract PoolInvariantHandler is Test {
    MockUSDC internal usdc;
    PoolCore internal core;
    TrancheVault internal vault;
    PoolMockCreditModule internal module;
    PoolMockQueue internal queue;
    PoolSettings internal settings;
    PoolMockIdleVault internal idleVault;

    address[] internal actors;
    /// @dev Assets sent to PoolCore outside any pool call: the only thing that may move `surplus`.
    ///      A yield or a loss of the idle vault does not count: `idle` is its book value (SOL-2),
    ///      and a harvest moves it and tranche capital (net of the fee, which leaves the cash) by
    ///      the same amount.
    uint256 public donated;
    uint256 public calls;

    struct Wiring {
        MockUSDC usdc;
        PoolCore core;
        TrancheVault vault;
        PoolMockCreditModule module;
        PoolMockQueue queue;
        PoolSettings settings;
        PoolMockIdleVault idleVault;
    }

    constructor(Wiring memory w) {
        usdc = w.usdc;
        core = w.core;
        vault = w.vault;
        module = w.module;
        queue = w.queue;
        settings = w.settings;
        idleVault = w.idleVault;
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

    function rebalance() external {
        calls++;
        core.rebalanceIdle();
    }

    function harvest() external {
        calls++;
        core.harvestIdleYield();
    }

    /// @dev A yield of the idle vault: the asset arrives in the vault outside any pool call.
    function idleYield(uint256 amount) external {
        calls++;
        amount = bound(amount, 1, 10_000e6);
        usdc.mint(address(idleVault), amount);
    }

    /// @dev A loss of the idle vault, at most what it holds.
    function idleLoss(uint256 amount) external {
        calls++;
        uint256 bal = usdc.balanceOf(address(idleVault));
        if (bal == 0) return;
        idleVault.lose(bound(amount, 1, bal));
    }

    function setBuffer(uint256 target) external {
        calls++;
        target = bound(target, 0, 2_000_000e6);
        vm.prank(settings.owner());
        settings.setCashBufferTarget(target);
    }
}

/// @notice SOL-1 and SOL-2 of docs/v3/invariants.md on a single-tranche pool with the mock module,
///         plus the custody lines that keep them honest (SOL-3, SOL-5, NTC-1, WTF-10, SOL-14,
///         SOL-16). This run parks, pulls and harvests, and sends cash directly to PoolCore, but
///         the idle vault has no yield and no loss of its own; `PoolIdleInvariantTest` runs the
///         reverse. A loss of the idle vault on cash sent directly to PoolCore and then parked
///         breaks SOL-2 and SOL-10: see the FINDING tests in `PoolIdle.t.sol`.
contract PoolInvariantTest is PoolTestSetup {
    PoolInvariantHandler internal handler;

    function setUp() public override {
        super.setUp();
        vm.prank(owner);
        settings.setIdlePerformanceFeeBps(500); // a non-zero performance fee
        registry.setShares(2_500, 3_000);
        handler = new PoolInvariantHandler(
            PoolInvariantHandler.Wiring(usdc, core, vault, module, queue, settings, idleVault)
        );
        targetContract(address(handler));

        bytes4[15] memory all = [
            PoolInvariantHandler.deposit.selector,
            PoolInvariantHandler.requestRedeem.selector,
            PoolInvariantHandler.cancel.selector,
            PoolInvariantHandler.claim.selector,
            PoolInvariantHandler.transfer.selector,
            PoolInvariantHandler.draw.selector,
            PoolInvariantHandler.repay.selector,
            PoolInvariantHandler.recover.selector,
            PoolInvariantHandler.process.selector,
            PoolInvariantHandler.donate.selector,
            PoolInvariantHandler.rebalance.selector,
            PoolInvariantHandler.harvest.selector,
            PoolInvariantHandler.idleYield.selector,
            PoolInvariantHandler.idleLoss.selector,
            PoolInvariantHandler.setBuffer.selector
        ];
        bytes4[] memory excluded = _excludedActions();
        bytes4[] memory selectors = new bytes4[](all.length);
        uint256 n;
        for (uint256 i; i < all.length; ++i) {
            bool skip;
            for (uint256 k; k < excluded.length; ++k) {
                if (all[i] == excluded[k]) skip = true;
            }
            if (!skip) selectors[n++] = all[i];
        }
        assembly {
            mstore(selectors, n)
        }
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// @dev Handler actions this run leaves out: none. Direct transfers to PoolCore run together
    ///      with yields and losses of the idle vault.
    function _excludedActions() internal pure virtual returns (bytes4[] memory excluded) {
        excluded = new bytes4[](0);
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

    /// @dev SOL-9 / SOL-16: the vault holds no allowance of PoolCore's between calls, and neither
    ///      does the fee escrow.
    function invariant_SOL16_noAllowanceBetweenCalls() public view {
        assertEq(usdc.allowance(address(core), address(idleVault)), 0);
        assertEq(usdc.allowance(address(core), address(escrow)), 0);
    }

    /// @dev SOL-4: what was sent to PoolCore directly stays there as cash, and the idle vault
    ///      holds tranche capital only.
    function invariant_SOL4_directTransfersStayAsCash() public view {
        assertGe(usdc.balanceOf(address(core)), core.totalPendingClaims() + handler.donated(), "cash >= C + surplus");
        assertLe(
            core.idleAssetsBooked() + core.drawnCapital(),
            core.trancheCapital(Tranche.SENIOR) + core.trancheCapital(Tranche.JUNIOR),
            "idle <= S + J - D"
        );
    }

    /// @dev SOL-14 for this PoolCore: `availableLiquidity()` is the cash above the settled claims
    ///      and the direct transfers, plus `idleVault.maxWithdraw(PoolCore)`.
    function invariant_SOL14_availableLiquidity() public view {
        assertEq(
            core.availableLiquidity(),
            usdc.balanceOf(address(core)) - core.totalPendingClaims() - handler.donated()
                + idleVault.maxWithdraw(address(core))
        );
    }

    function afterInvariant() external view {
        assertGt(handler.calls(), 0);
    }
}
