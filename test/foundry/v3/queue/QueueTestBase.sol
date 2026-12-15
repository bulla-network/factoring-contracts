// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {NoticeFifoQueue} from "contracts/NoticeFifoQueue.sol";
import {IRedemptionQueueV3} from "contracts/interfaces/IRedemptionQueueV3.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {
    QueueMockAsset, QueueMockSettings, QueueMockVault, QueueMockPoolCore
} from "./mocks/QueueMocks.sol";

/// @notice Shared setup of the NoticeFifoQueue tests: a queue clone wired to the queue mocks.
abstract contract QueueTestBase is Test {
    uint64 internal constant MAX_NOTICE = 90 days;
    uint64 internal constant MAX_HORIZON = 365 days;
    uint64 internal constant NOTICE = 7 days;
    /// @dev The pool's `changeDelay`. Not the 3-day floor, so a hard-coded 3 days would fail.
    uint64 internal constant CHANGE_DELAY = 5 days;
    /// @dev Day 20_000 (2024-10-04) at 12:00.
    uint256 internal constant START = 20_000 days + 12 hours;

    NoticeFifoQueue internal implementation;
    NoticeFifoQueue internal queue;
    QueueMockAsset internal asset;
    QueueMockSettings internal settings;
    QueueMockPoolCore internal core;
    QueueMockVault internal senior;
    QueueMockVault internal junior;

    address internal poolOwner = makeAddr("poolOwner");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal attacker = makeAddr("attacker");

    uint256 internal constant SHARES = 1_000e18;

    function setUp() public virtual {
        vm.warp(START);
        implementation = new NoticeFifoQueue();
        asset = new QueueMockAsset();
        settings = new QueueMockSettings(poolOwner);
        core = new QueueMockPoolCore(asset, address(settings));
        core.setChangeDelay(CHANGE_DELAY);
        senior = new QueueMockVault("Senior", address(core));
        junior = new QueueMockVault("Junior", address(core));
        queue = _newQueue(NOTICE);

        address[4] memory investors = [alice, bob, carol, attacker];
        for (uint256 i; i < investors.length; ++i) {
            senior.mint(investors[i], 100 * SHARES);
            junior.mint(investors[i], 100 * SHARES);
        }
    }

    /// @dev A fresh queue clone with the given notice period, wired to the mocks.
    function _newQueue(uint64 notice) internal returns (NoticeFifoQueue q) {
        q = NoticeFifoQueue(Clones.clone(address(implementation)));
        q.initialize(address(core), MAX_NOTICE, MAX_HORIZON, notice);
        core.wire(address(q), address(senior), address(junior));
        senior.setQueue(address(q));
        junior.setQueue(address(q));
    }

    function _vault(Tranche t) internal view returns (QueueMockVault) {
        return t == Tranche.SENIOR ? senior : junior;
    }

    function _redeem(Tranche t, address owner, uint256 shares) internal returns (uint256 id) {
        (id,) = _vault(t).requestRedeem(owner, owner, shares, 0);
    }

    function _redeemDelay(Tranche t, address owner, uint256 shares, uint64 minDelay) internal returns (uint256 id) {
        (id,) = _vault(t).requestRedeem(owner, owner, shares, minDelay);
    }

    function _switch(address owner, uint256 shares) internal returns (uint256 id) {
        (id,) = junior.requestSwitch(owner, owner, shares, 0);
    }

    function _fund(uint256 assets) internal {
        asset.mint(address(core), assets);
    }

    function _req(uint256 id) internal view returns (IRedemptionQueueV3.RedeemRequestInfo memory) {
        return queue.getRequest(id);
    }

    function _day(uint256 ts) internal pure returns (uint256) {
        return ts / 1 days;
    }

    /// @dev Warps to the maturity of request `id`.
    function _warpToMaturity(uint256 id) internal {
        uint64 m = _req(id).matureAt;
        if (block.timestamp < m) vm.warp(m);
    }
}
