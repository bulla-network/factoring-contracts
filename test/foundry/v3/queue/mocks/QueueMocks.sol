// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {IRedemptionQueueV3} from "contracts/interfaces/IRedemptionQueueV3.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";

/// @notice Pool asset with a receiver blocklist, standing in for a token such as USDC.
contract QueueMockAsset is ERC20 {
    mapping(address => bool) public blocked;

    error QueueMockBlocked(address account);

    constructor() ERC20("Queue Mock Asset", "QMA") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setBlocked(address account, bool isBlocked) external {
        blocked[account] = isBlocked;
    }

    function _update(address from, address to, uint256 value) internal override {
        if (blocked[to]) revert QueueMockBlocked(to);
        super._update(from, to, value);
    }
}

/// @notice The pool's settings contract, reduced to `owner()`.
contract QueueMockSettings {
    address public owner;

    constructor(address owner_) {
        owner = owner_;
    }

    function setOwner(address owner_) external {
        owner = owner_;
    }
}

/// @notice A TrancheVault reduced to share custody: it holds the shares of unsettled requests in
///         its own balance and passes the investor calls to the queue. No authorization of its
///         own: the queue tests call it directly as the investor would through the real vault.
contract QueueMockVault is ERC20 {
    IRedemptionQueueV3 public queue;
    address public poolCore;

    error QueueMockOnlyPoolCore();

    constructor(string memory name_, address poolCore_) ERC20(name_, name_) {
        poolCore = poolCore_;
    }

    function setQueue(address queue_) external {
        queue = IRedemptionQueueV3(queue_);
    }

    function mint(address to, uint256 amount) external {
        // Tests mint directly; PoolCore mints Senior shares at a switch.
        _mint(to, amount);
    }

    function requestRedeem(address owner, address controller, uint256 shares, uint64 minDelay)
        external
        returns (uint256 requestId, uint64 matureAt)
    {
        _transfer(owner, address(this), shares);
        return queue.requestRedeem(owner, controller, shares, minDelay);
    }

    function requestSwitch(address owner, address controller, uint256 shares, uint64 minDelay)
        external
        returns (uint256 requestId, uint64 matureAt)
    {
        _transfer(owner, address(this), shares);
        return queue.requestSwitch(owner, controller, shares, minDelay);
    }

    function cancelRedeemRequest(uint256 requestId) external returns (uint256 sharesReturned) {
        address owner;
        (owner, sharesReturned) = queue.cancelRedeemRequest(requestId);
        _transfer(address(this), owner, sharesReturned);
    }

    function claim(uint256 requestId, address receiver) external returns (uint256 shares, uint256 assets) {
        return queue.claim(requestId, receiver);
    }

    function claimShares(address controller, address receiver, uint256 shares) external returns (uint256) {
        return queue.claimShares(controller, receiver, shares);
    }

    function claimAssets(address controller, address receiver, uint256 assets) external returns (uint256) {
        return queue.claimAssets(controller, receiver, assets);
    }

    function burnForSettlement(address, uint256 shares) external {
        if (msg.sender != poolCore) revert QueueMockOnlyPoolCore();
        _burn(address(this), shares);
    }

    function returnCancelledShares(address owner, uint256 shares) external {
        if (msg.sender != poolCore) revert QueueMockOnlyPoolCore();
        _transfer(address(this), owner, shares);
    }
}

/// @notice PoolCore reduced to what the queue calls and reads: the vaults, the settings, the
///         settlement of a request (cash-limited, price per tranche, optional cap standing in for
///         the Junior minimum, optional zero capital), the settlement of a switch (cancelled when
///         the Senior deposit permissions refuse the controller), the payment of a claim and
///         the pool's `changeDelay`.
contract QueueMockPoolCore {
    uint256 public constant WAD = 1e18;

    QueueMockAsset public immutable asset;
    address public immutable settingsAddress;
    address public queue;
    address public seniorVault;
    address public juniorVault;

    /// @dev Assets per share, WAD-scaled, per tranche.
    uint256[2] public price;
    /// @dev Tranche capital is zero: nothing settles.
    bool[2] public zeroCapital;
    /// @dev Shares of the tranche that may still settle (the Junior minimum); max = no limit.
    uint256[2] public settleRoom;
    /// @dev Exit fee, bps of the value of the settled shares; the fee stays in the mock.
    uint256 public exitFeeBps;
    /// @dev Controllers the Senior deposit permissions refuse.
    mapping(address => bool) public seniorRefuses;
    /// @dev The pool's `ImmutableBounds.changeDelay`. Fixed in a real pool; a knob here.
    uint64 public changeDelay;

    mapping(uint256 => uint256) public pendingClaims;
    uint256 public totalPendingClaims;
    uint256 public feesCharged;

    uint256 public settleRequestCalls;
    uint256 public settleSwitchCalls;

    /// @dev Ghosts for the invariant tests: shares settled and cancelled per request, and
    ///      settlements the queue asked for before the request's `matureAt` (NTC-3).
    mapping(uint256 => uint256) public settledOf;
    mapping(uint256 => uint256) public cancelledOf;
    uint256 public prematureSettlements;

    error QueueMockOnlyQueue();
    error ZeroAmount();

    constructor(QueueMockAsset asset_, address settings_) {
        asset = asset_;
        settingsAddress = settings_;
        price[0] = WAD;
        price[1] = WAD;
        settleRoom[0] = type(uint256).max;
        settleRoom[1] = type(uint256).max;
    }

    modifier onlyQueue() {
        if (msg.sender != queue) revert QueueMockOnlyQueue();
        _;
    }

    // ---- wiring and knobs ----

    function wire(address queue_, address senior_, address junior_) external {
        queue = queue_;
        seniorVault = senior_;
        juniorVault = junior_;
    }

    function setPrice(Tranche t, uint256 wadPrice) external {
        price[uint8(t)] = wadPrice;
    }

    function setZeroCapital(Tranche t, bool zero) external {
        zeroCapital[uint8(t)] = zero;
    }

    function setSettleRoom(Tranche t, uint256 shares) external {
        settleRoom[uint8(t)] = shares;
    }

    function setExitFeeBps(uint256 bps) external {
        exitFeeBps = bps;
    }

    function setSeniorRefuses(address controller, bool refuses) external {
        seniorRefuses[controller] = refuses;
    }

    function setChangeDelay(uint64 delay) external {
        changeDelay = delay;
    }

    // ---- views the queue reads ----

    function trancheVault(Tranche t) external view returns (address) {
        return t == Tranche.SENIOR ? seniorVault : juniorVault;
    }

    function settings() external view returns (address) {
        return settingsAddress;
    }

    /// @dev Only `changeDelay` is read by the queue; the other values are zero.
    function immutableBounds() external view returns (IPoolCore.ImmutableBounds memory b) {
        b.changeDelay = changeDelay;
    }

    function availableLiquidity() public view returns (uint256) {
        return asset.balanceOf(address(this)) - totalPendingClaims - feesCharged;
    }

    // ---- keeper ----

    function processRedemptions(uint256 maxRequests) external returns (uint256, uint256) {
        return IRedemptionQueueV3(queue).settleMatured(availableLiquidity(), maxRequests);
    }

    function settleWith(uint256 maxAssets, uint256 maxRequests) external returns (uint256, uint256) {
        return IRedemptionQueueV3(queue).settleMatured(maxAssets, maxRequests);
    }

    // ---- queue calls ----

    function settleRequest(uint256 requestId, Tranche tranche, address, uint256 shares)
        external
        onlyQueue
        returns (uint256 sharesSettled, uint256 assets)
    {
        ++settleRequestCalls;
        _checkMatured(requestId);
        uint8 t = uint8(tranche);
        if (zeroCapital[t]) return (0, 0);
        uint256 p = price[t];
        uint256 byCash = availableLiquidity() * WAD / p;
        sharesSettled = _min(_min(shares, byCash), settleRoom[t]);
        if (sharesSettled == 0) return (0, 0);
        if (settleRoom[t] != type(uint256).max) settleRoom[t] -= sharesSettled;
        uint256 value = sharesSettled * p / WAD;
        uint256 fee = (value * exitFeeBps + 9_999) / 10_000;
        if (fee > value) fee = value;
        assets = value - fee;
        feesCharged += fee;
        QueueMockVault(tranche == Tranche.SENIOR ? seniorVault : juniorVault).burnForSettlement(address(0), sharesSettled);
        pendingClaims[requestId] += assets;
        totalPendingClaims += assets;
        settledOf[requestId] += sharesSettled;
    }

    function settleSwitch(uint256 requestId, address owner, address controller, uint256 shares)
        external
        onlyQueue
        returns (uint256 sharesSettled, uint256 seniorShares, bool cancelled)
    {
        ++settleSwitchCalls;
        _checkMatured(requestId);
        if (seniorRefuses[controller]) {
            cancelledOf[requestId] += shares;
            QueueMockVault(juniorVault).returnCancelledShares(owner, shares);
            return (0, 0, true);
        }
        if (zeroCapital[uint8(Tranche.JUNIOR)]) return (0, 0, false);
        sharesSettled = _min(shares, settleRoom[1]);
        if (sharesSettled == 0) return (0, 0, false);
        if (settleRoom[1] != type(uint256).max) settleRoom[1] -= sharesSettled;
        QueueMockVault(juniorVault).burnForSettlement(owner, sharesSettled);
        seniorShares = sharesSettled * price[1] / price[0];
        QueueMockVault(seniorVault).mint(controller, seniorShares);
        settledOf[requestId] += sharesSettled;
    }

    function payClaim(uint256 requestId, address receiver, uint256 assets) external onlyQueue {
        if (assets == 0 || assets > pendingClaims[requestId]) revert ZeroAmount();
        pendingClaims[requestId] -= assets;
        totalPendingClaims -= assets;
        asset.transfer(receiver, assets);
    }

    function _checkMatured(uint256 requestId) private {
        if (block.timestamp < IRedemptionQueueV3(queue).getRequest(requestId).matureAt) ++prematureSettlements;
    }

    function _min(uint256 a, uint256 b) private pure returns (uint256) {
        return a < b ? a : b;
    }
}
