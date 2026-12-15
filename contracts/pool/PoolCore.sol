// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {ProtocolLimits} from "../interfaces/IProtocolRegistry.sol";
import {IDemandBook} from "../interfaces/IDemandBook.sol";
import {Tranche} from "../interfaces/V3Types.sol";
import {PoolCoreBase} from "./PoolCoreBase.sol";
import {PoolIdle} from "./PoolIdle.sol";
import {PoolSettlement} from "./PoolSettlement.sol";
import {PoolCreditModules} from "./PoolCreditModules.sol";

/// @title PoolCore
/// @notice Custody and accounting core of a V3 pool (`IPoolCore`). This version runs a
///         single-tranche pool, Junior only: no Senior vault, no reward distributor, realized
///         interest added to Junior capital, `recoveryStartBps == 0`. The areas are in their own
///         files: `PoolCapital` (capital and waterfall), `PoolSettlement` (settlement and claims),
///         `PoolIdle` (idle position) and `PoolCreditModules` (credit module registry).
/// @dev Deployed as an EIP-1167 clone and initialized once (`initialize`); the implementation
///      itself cannot be initialized (invariant ACL-12).
contract PoolCore is Initializable, PoolIdle, PoolSettlement, PoolCreditModules {
    /// @notice Everything a PoolCore clone is wired to and fixed with at initialization.
    /// @param asset Underlying principal token.
    /// @param seniorVault Must be zero: this PoolCore has no Senior tranche.
    /// @param juniorVault Junior TrancheVault (initialized with this PoolCore).
    /// @param queue Redemption queue.
    /// @param rewardDistributor Must be zero: realized interest accumulates into tranche capital.
    /// @param idleVault The pool's own idle vault: a clone of an implementation the registry
    ///        allows, initialized with this PoolCore (a cash idle vault for a pool with no idle
    ///        strategy).
    /// @param feeEscrow The pool's fee escrow.
    /// @param settings The pool's settings contract.
    /// @param demandBook The pool's demand book.
    /// @param registry The protocol registry.
    /// @param creditModule The credit module ACTIVE from creation: a clone of an implementation
    ///        the registry allows, whose `poolCore()` is this contract.
    /// @param poolName Display name.
    /// @param bounds The immutable bounds; `recoveryStartBps` must be 0.
    struct InitParams {
        address asset;
        address seniorVault;
        address juniorVault;
        address queue;
        address rewardDistributor;
        address idleVault;
        address feeEscrow;
        address settings;
        address demandBook;
        address registry;
        address creditModule;
        string poolName;
        ImmutableBounds bounds;
    }

    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a PoolCore clone. Once.
    /// @dev Reverts `ZeroAddress` for a missing module address, and `ParameterOutOfBounds` for a
    ///      Senior vault, a reward distributor or a `recoveryStartBps` other than zero (not built
    ///      in this version) and for a bps bound above 10_000.
    function initialize(InitParams calldata p) external initializer {
        if (
            p.asset == address(0) || p.juniorVault == address(0) || p.queue == address(0)
                || p.feeEscrow == address(0) || p.settings == address(0) || p.demandBook == address(0)
                || p.registry == address(0)
        ) revert ZeroAddress();
        if (p.seniorVault != address(0)) revert ParameterOutOfBounds("seniorVault", uint160(p.seniorVault), 0, 0);
        if (p.rewardDistributor != address(0)) {
            revert ParameterOutOfBounds("rewardDistributor", uint160(p.rewardDistributor), 0, 0);
        }
        ImmutableBounds calldata b = p.bounds;
        if (b.changeDelay < ProtocolLimits.MIN_CHANGE_DELAY) {
            revert ParameterOutOfBounds("changeDelay", b.changeDelay, ProtocolLimits.MIN_CHANGE_DELAY, type(uint64).max);
        }
        if (b.recoveryStartBps != 0) revert ParameterOutOfBounds("recoveryStartBps", b.recoveryStartBps, 0, 0);
        if (b.maxFeeBps > BPS) revert ParameterOutOfBounds("maxFeeBps", b.maxFeeBps, 0, BPS);
        if (b.minJuniorRatioFloor > BPS) revert ParameterOutOfBounds("minJuniorRatioFloor", b.minJuniorRatioFloor, 0, BPS);
        if (b.maxRiskTransferBps > BPS) revert ParameterOutOfBounds("maxRiskTransferBps", b.maxRiskTransferBps, 0, BPS);

        _asset = p.asset;
        _juniorVault = p.juniorVault;
        _queue = p.queue;
        _feeEscrow = p.feeEscrow;
        _settings = p.settings;
        _demandBook = p.demandBook;
        _registry = p.registry;
        _poolName = p.poolName;
        _creationTimestamp = block.timestamp;
        _bounds = b;

        _checkIdleVault(p.idleVault);
        _idleVault = p.idleVault;

        emit PoolCoreInitialized(
            p.asset,
            address(0),
            p.juniorVault,
            p.queue,
            address(0),
            p.feeEscrow,
            p.settings,
            p.demandBook,
            b,
            IPoolSettings(p.settings).seniorOpen()
        );
        emit IdleVaultChanged(address(0), p.idleVault);
        _registerInitialModule(p.creditModule);
    }

    // ------------------------------------------------------------------
    // Discovery and configuration views
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function getTopology() external view returns (Topology memory) {
        return Topology({
            asset: _asset,
            seniorVault: address(0),
            juniorVault: _juniorVault,
            queue: _queue,
            rewardDistributor: address(0),
            idleVault: _idleVault,
            feeEscrow: _feeEscrow,
            creditModules: _moduleList,
            rateModel: IPoolSettings(_settings).rateModel(),
            settings: _settings,
            demandBook: _demandBook
        });
    }

    /// @inheritdoc IPoolCore
    function asset() external view returns (address) {
        return _asset;
    }

    /// @inheritdoc IPoolCore
    function interestToken() external view returns (address) {
        return _asset;
    }

    /// @inheritdoc IPoolCore
    function trancheVault(Tranche tranche) external view returns (address) {
        return _vaultOf(tranche);
    }

    /// @inheritdoc IPoolCore
    function immutableBounds() external view returns (ImmutableBounds memory) {
        return _bounds;
    }

    /// @inheritdoc IPoolCore
    function feeEscrow() external view returns (address) {
        return _feeEscrow;
    }

    /// @inheritdoc IPoolCore
    function settings() external view returns (address) {
        return _settings;
    }

    /// @inheritdoc IPoolCore
    function demandBook() external view returns (address) {
        return _demandBook;
    }

    /// @inheritdoc IPoolCore
    function registry() external view returns (address) {
        return _registry;
    }

    /// @inheritdoc IPoolCore
    function poolName() external view returns (string memory) {
        return _poolName;
    }

    /// @inheritdoc IPoolCore
    function creationTimestamp() external view returns (uint256) {
        return _creationTimestamp;
    }

    // ------------------------------------------------------------------
    // Keeper entrypoint
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function processDemands(uint256 maxDemands) external lock returns (uint256 filled, uint256 removed) {
        _phase = PHASE_FILLING;
        (filled, removed) = IDemandBook(_demandBook).process(maxDemands, msg.sender);
        _phase = PHASE_BUSY;
    }
}
