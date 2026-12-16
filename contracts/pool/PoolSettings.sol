// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {Payees} from "../interfaces/IFeeEscrow.sol";
import {IProtocolRegistry} from "../interfaces/IProtocolRegistry.sol";
import {PoolRoles} from "../interfaces/IV3Errors.sol";
import {Tranche} from "../interfaces/V3Types.sol";

/// @title PoolSettings
/// @notice What the owner of a V3 pool decides (`IPoolSettings`): the owner itself (OpenZeppelin
///         `Ownable`, as V2.2), the admin fee recipient, the insurer, the rate model, the idle
///         performance fee and the cash buffer target, with their immediate setters.
/// @dev This version serves a single-tranche pool and does not build the delayed settings
///      (DEV-3252): `seniorOpen` is false, a raise of `minJuniorRatioBps` and any change of
///      `riskTransferBps` are refused with the range that is open now (`ParameterOutOfBounds`),
///      there is never a pending change to apply (`NoPendingChange`), and opening the Senior
///      tranche reverts `TrancheNotConfigured(SENIOR)` as the spec states for a pool with no
///      Senior vault. Holds no asset and makes no state-changing call (invariant ACL-25).
contract PoolSettings is IPoolSettings, Ownable, Initializable {
    address private _poolCore;
    address private _adminFeeRecipient;
    address private _insurer;
    address private _rateModel;
    uint16 private _minJuniorRatioBps;
    uint16 private _riskTransferBps;
    uint16 private _idlePerformanceFeeBps;
    uint256 private _cashBufferTarget;
    string private _poolName;

    /// @notice Initial values of a settings clone.
    struct InitParams {
        address poolCore;
        string poolName;
        address owner;
        address adminFeeRecipient;
        address insurer;
        address rateModel;
        uint16 minJuniorRatioBps;
        uint16 riskTransferBps;
        uint16 idlePerformanceFeeBps;
        uint256 cashBufferTarget;
    }

    constructor() Ownable(msg.sender) {
        _transferOwnership(address(0));
        _disableInitializers();
    }

    /// @notice Initializes a settings clone. Once, after its PoolCore, whose bounds it reads.
    function initialize(InitParams calldata p) external initializer {
        if (p.poolCore == address(0) || p.owner == address(0) || p.adminFeeRecipient == address(0) || p.rateModel == address(0)) {
            revert ZeroAddress();
        }
        _poolCore = p.poolCore;
        _poolName = p.poolName;
        IPoolCore.ImmutableBounds memory b = IPoolCore(p.poolCore).immutableBounds();
        if (p.minJuniorRatioBps < b.minJuniorRatioFloor || p.minJuniorRatioBps > 10_000) {
            revert ParameterOutOfBounds("minJuniorRatioBps", p.minJuniorRatioBps, b.minJuniorRatioFloor, 10_000);
        }
        if (p.riskTransferBps > b.maxRiskTransferBps) {
            revert ParameterOutOfBounds("riskTransferBps", p.riskTransferBps, 0, b.maxRiskTransferBps);
        }
        if (p.idlePerformanceFeeBps > b.maxFeeBps) {
            revert ParameterOutOfBounds("idlePerformanceFeeBps", p.idlePerformanceFeeBps, 0, b.maxFeeBps);
        }
        _transferOwnership(p.owner);
        _adminFeeRecipient = p.adminFeeRecipient;
        _insurer = p.insurer;
        _rateModel = p.rateModel;
        _minJuniorRatioBps = p.minJuniorRatioBps;
        _riskTransferBps = p.riskTransferBps;
        _idlePerformanceFeeBps = p.idlePerformanceFeeBps;
        _cashBufferTarget = p.cashBufferTarget;
        emit AdminFeeRecipientChanged(address(0), p.adminFeeRecipient);
        emit InsurerChanged(address(0), p.insurer);
        emit RateModelChanged(address(0), p.rateModel);
    }

    // ------------------------------------------------------------------
    // Roles
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolSettings
    function poolCore() external view returns (address) {
        return _poolCore;
    }

    /// @inheritdoc IPoolSettings
    function poolName() external view returns (string memory) {
        return _poolName;
    }

    /// @inheritdoc IPoolSettings
    function owner() public view override(IPoolSettings, Ownable) returns (address) {
        return Ownable.owner();
    }

    /// @inheritdoc IPoolSettings
    function adminFeeRecipient() external view returns (address) {
        return _adminFeeRecipient;
    }

    /// @inheritdoc IPoolSettings
    function insurer() external view returns (address) {
        return _insurer;
    }

    /// @inheritdoc IPoolSettings
    function payeeOf(bytes32 role) external view returns (address) {
        if (role == Payees.PROTOCOL_FEE) {
            return IProtocolRegistry(IPoolCore(_poolCore).registry()).protocolFeeRecipient();
        }
        if (role == Payees.ADMIN_FEE) return _adminFeeRecipient;
        if (role == Payees.INSURER) return _insurer;
        return address(0);
    }

    // ------------------------------------------------------------------
    // Settings
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolSettings
    function rateModel() external view returns (address) {
        return _rateModel;
    }

    /// @inheritdoc IPoolSettings
    function minJuniorRatioBps() external view returns (uint16) {
        return _minJuniorRatioBps;
    }

    /// @inheritdoc IPoolSettings
    /// @dev Never a pending raise in this version.
    function pendingMinJuniorRatioBps() external pure returns (uint16 newBps, uint64 applicableAt) {
        return (0, 0);
    }

    /// @inheritdoc IPoolSettings
    function riskTransferBps() external view returns (uint16) {
        return _riskTransferBps;
    }

    /// @inheritdoc IPoolSettings
    /// @dev Never a pending change in this version.
    function pendingRiskTransferBps() external pure returns (uint16 newBps, uint64 applicableAt) {
        return (0, 0);
    }

    /// @inheritdoc IPoolSettings
    /// @dev Always false: this version serves a pool with no Senior vault.
    function seniorOpen() external pure returns (bool) {
        return false;
    }

    /// @inheritdoc IPoolSettings
    function pendingSeniorOpening() external pure returns (uint64 applicableAt) {
        return 0;
    }

    /// @inheritdoc IPoolSettings
    function idlePerformanceFeeBps() external view returns (uint16) {
        return _idlePerformanceFeeBps;
    }

    /// @inheritdoc IPoolSettings
    function cashBufferTarget() external view returns (uint256) {
        return _cashBufferTarget;
    }

    // ------------------------------------------------------------------
    // Owner configuration
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolSettings
    function setRateModel(address newRateModel) external onlyOwner {
        if (newRateModel == address(0)) revert ZeroAddress();
        emit RateModelChanged(_rateModel, newRateModel);
        _rateModel = newRateModel;
    }

    /// @inheritdoc IPoolSettings
    /// @dev A lower or equal value applies at once. A raise needs the delay of DEV-3252, which this
    ///      version does not build: it reverts `ParameterOutOfBounds` with the current value as the
    ///      upper bound.
    function setMinJuniorRatioBps(uint16 newBps) external onlyOwner {
        uint16 floor = IPoolCore(_poolCore).immutableBounds().minJuniorRatioFloor;
        uint16 current = _minJuniorRatioBps;
        if (newBps < floor || newBps > current) {
            revert ParameterOutOfBounds("minJuniorRatioBps", newBps, floor, current);
        }
        if (newBps == current) return;
        _minJuniorRatioBps = newBps;
        emit MinJuniorRatioBpsChanged(current, newBps);
    }

    /// @inheritdoc IPoolSettings
    function applyMinJuniorRatioBps() external pure {
        revert NoPendingChange("minJuniorRatioBps");
    }

    /// @inheritdoc IPoolSettings
    /// @dev Proposing the current value drops the pending change, of which there is none here, so
    ///      it does nothing. Any other value needs the delay of DEV-3252, which this version does
    ///      not build: it reverts `ParameterOutOfBounds` with the current value as both bounds.
    function proposeRiskTransferBps(uint16 newBps) external view onlyOwner {
        uint16 current = _riskTransferBps;
        if (newBps != current) revert ParameterOutOfBounds("riskTransferBps", newBps, current, current);
    }

    /// @inheritdoc IPoolSettings
    function applyRiskTransferBps() external pure {
        revert NoPendingChange("riskTransferBps");
    }

    /// @inheritdoc IPoolSettings
    function proposeSeniorOpening() external view onlyOwner {
        revert IPoolCore.TrancheNotConfigured(Tranche.SENIOR);
    }

    /// @inheritdoc IPoolSettings
    function cancelSeniorOpening() external view onlyOwner {
        revert NoPendingChange("seniorOpening");
    }

    /// @inheritdoc IPoolSettings
    function applySeniorOpening() external pure {
        revert NoPendingChange("seniorOpening");
    }

    /// @inheritdoc IPoolSettings
    function setIdlePerformanceFeeBps(uint16 newBps) external onlyOwner {
        uint16 maxFeeBps = IPoolCore(_poolCore).immutableBounds().maxFeeBps;
        if (newBps > maxFeeBps) revert ParameterOutOfBounds("idlePerformanceFeeBps", newBps, 0, maxFeeBps);
        emit IdlePerformanceFeeBpsChanged(_idlePerformanceFeeBps, newBps);
        _idlePerformanceFeeBps = newBps;
    }

    /// @inheritdoc IPoolSettings
    function setCashBufferTarget(uint256 newTarget) external onlyOwner {
        emit CashBufferTargetChanged(_cashBufferTarget, newTarget);
        _cashBufferTarget = newTarget;
    }

    /// @inheritdoc IPoolSettings
    function setAdminFeeRecipient(address newRecipient) external onlyOwner {
        if (newRecipient == address(0)) revert ZeroAddress();
        emit AdminFeeRecipientChanged(_adminFeeRecipient, newRecipient);
        _adminFeeRecipient = newRecipient;
    }

    /// @inheritdoc IPoolSettings
    function setInsurer(address newInsurer) external onlyOwner {
        emit InsurerChanged(_insurer, newInsurer);
        _insurer = newInsurer;
    }

    // ------------------------------------------------------------------
    // Ownable
    // ------------------------------------------------------------------

    /// @dev Owner-only calls revert with the V3 error, `Unauthorized(caller, PoolRoles.OWNER)`.
    function _checkOwner() internal view override {
        if (msg.sender != owner()) revert Unauthorized(msg.sender, PoolRoles.OWNER);
    }
}
