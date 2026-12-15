// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IDemandBook} from "../interfaces/IDemandBook.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {PoolRoles} from "../interfaces/IV3Errors.sol";
import {Tranche} from "../interfaces/V3Types.sol";

/// @title EmptyDemandBook
/// @notice A demand book that holds no funding demand (`IDemandBook`), for a pool whose credit
///         modules post none. Same idea as the empty idle vault: PoolCore calls it where the spec
///         says (in every draw, at the end of every deposit, in `processDemands`) and it never
///         holds a draw back, fills nothing and previews zero cover. The real book (DEV-3293)
///         replaces it behind the same calls.
/// @dev `postDemand` reverts: its `maxDemandLifetime` is 0, so no `expiry` is in range
///      (`ParameterOutOfBounds`). Its three settings stay 0 and cannot be set. One clone per pool,
///      initialized with that pool's PoolCore.
contract EmptyDemandBook is IDemandBook, Initializable {
    address private _poolCore;

    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a clone for `poolCore_`. Once.
    function initialize(address poolCore_) external initializer {
        if (poolCore_ == address(0)) revert ZeroAddress();
        _poolCore = poolCore_;
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IDemandBook
    function poolCore() external view returns (address) {
        return _poolCore;
    }

    /// @inheritdoc IDemandBook
    function demand(uint256) external pure returns (Demand memory d) {
        return d;
    }

    /// @inheritdoc IDemandBook
    function oldestDemand() external pure returns (uint256) {
        return 0;
    }

    /// @inheritdoc IDemandBook
    function openDemand() external pure returns (uint256 count, uint256 amount) {
        return (0, 0);
    }

    /// @inheritdoc IDemandBook
    function demandCoverBps(uint256) external pure returns (uint256) {
        return 0;
    }

    /// @inheritdoc IDemandBook
    function demandFillFee() external pure returns (uint256) {
        return 0;
    }

    /// @inheritdoc IDemandBook
    function maxDemandLifetime() external pure returns (uint64) {
        return 0;
    }

    /// @inheritdoc IDemandBook
    function demandGasBudget() external pure returns (uint256) {
        return 0;
    }

    /// @inheritdoc IDemandBook
    function demandShortfall() external pure returns (uint256 demandId, uint256 liquidity, uint256 juniorCapital) {
        return (0, 0, 0);
    }

    /// @inheritdoc IDemandBook
    function previewCoverShares(Tranche, uint256, uint256) external pure returns (uint256) {
        return 0;
    }

    /// @inheritdoc IDemandBook
    function previewSwitchCoverShares(uint256) external pure returns (uint256) {
        return 0;
    }

    // ------------------------------------------------------------------
    // Credit module calls
    // ------------------------------------------------------------------

    /// @inheritdoc IDemandBook
    /// @dev Checks the caller as the spec orders, then refuses every `expiry`: with a
    ///      `maxDemandLifetime` of 0 the allowed range `(now, now + 0]` is empty.
    function postDemand(uint256 amount, uint16 maxCoverBps, uint32, uint64 expiry, uint32)
        external
        view
        returns (uint256)
    {
        (IPoolCore.CreditModuleStatus status,) = IPoolCore(_poolCore).creditModuleStatus(msg.sender);
        if (status != IPoolCore.CreditModuleStatus.ACTIVE) revert IPoolCore.CreditModuleNotActive(msg.sender, status);
        if (amount == 0) revert ZeroAmount();
        if (maxCoverBps > 10_000) revert ParameterOutOfBounds("maxCoverBps", maxCoverBps, 0, 10_000);
        revert ParameterOutOfBounds("expiry", expiry, block.timestamp + 1, block.timestamp);
    }

    /// @inheritdoc IDemandBook
    function cancelDemand(uint256 demandId) external pure {
        revert DemandNotOpen(demandId);
    }

    // ------------------------------------------------------------------
    // PoolCore calls
    // ------------------------------------------------------------------

    /// @inheritdoc IDemandBook
    function fillForDeposit(Tranche, uint256, uint256, address, address) external view returns (uint256) {
        _onlyPoolCore();
        return 0;
    }

    /// @inheritdoc IDemandBook
    function fillForSwitch(uint256, address, address) external view returns (uint256) {
        _onlyPoolCore();
        return 0;
    }

    /// @inheritdoc IDemandBook
    function process(uint256, address) external view returns (uint256 filled, uint256 removed) {
        _onlyPoolCore();
        return (0, 0);
    }

    /// @inheritdoc IDemandBook
    /// @dev No demand is ever open, so no draw is held back.
    function onDraw(address, uint256) external view {
        _onlyPoolCore();
    }

    // ------------------------------------------------------------------
    // Owner configuration
    // ------------------------------------------------------------------

    /// @inheritdoc IDemandBook
    function removeDemand(uint256 demandId) external view {
        _onlyOwner();
        revert DemandNotOpen(demandId);
    }

    /// @inheritdoc IDemandBook
    /// @dev An empty book takes no settings: only 0 is in range.
    function setDemandGasBudget(uint256 newBudget) external view {
        _onlyOwner();
        if (newBudget != 0) revert ParameterOutOfBounds("demandGasBudget", newBudget, 0, 0);
    }

    /// @inheritdoc IDemandBook
    /// @dev An empty book takes no settings: only 0 is in range.
    function setMaxDemandLifetime(uint64 newLifetime) external view {
        _onlyOwner();
        if (newLifetime != 0) revert ParameterOutOfBounds("maxDemandLifetime", newLifetime, 0, 0);
    }

    /// @inheritdoc IDemandBook
    /// @dev An empty book takes no settings: only 0 is in range.
    function setDemandFillFee(uint256 newFee) external view {
        _onlyOwner();
        if (newFee != 0) revert ParameterOutOfBounds("demandFillFee", newFee, 0, 0);
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    function _onlyPoolCore() private view {
        if (msg.sender != _poolCore) revert Unauthorized(msg.sender, PoolRoles.POOL_CORE);
    }

    function _onlyOwner() private view {
        if (msg.sender != IPoolSettings(IPoolCore(_poolCore).settings()).owner()) {
            revert Unauthorized(msg.sender, PoolRoles.OWNER);
        }
    }
}
