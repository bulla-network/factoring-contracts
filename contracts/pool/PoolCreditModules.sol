// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IProtocolRegistry} from "../interfaces/IProtocolRegistry.sol";
import {IRedemptionQueueV3} from "../interfaces/IRedemptionQueueV3.sol";
import {ICreditModule} from "../interfaces/ICreditModule.sol";
import {PoolCoreBase} from "./PoolCoreBase.sol";

/// @title PoolCreditModules
/// @notice Credit module area of PoolCore: the registry of modules and their lifecycle
///         (NONE -> PENDING -> ACTIVE <-> PAUSED, PENDING or PAUSED -> RETIRED), and the
///         drawn-capital ledger views. Invariant ACL-14.
abstract contract PoolCreditModules is PoolCoreBase {
    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function drawnCapital() external view returns (uint256) {
        return _drawnCapital;
    }

    /// @inheritdoc IPoolCore
    function drawnCapitalOf(address module) external view returns (uint256) {
        return _drawnCapitalOf[module];
    }

    /// @inheritdoc IPoolCore
    function creditModuleStatus(address module)
        external
        view
        returns (CreditModuleStatus status, uint64 activatableAt)
    {
        ModuleRecord memory record = _modules[module];
        return (record.status, record.activatableAt);
    }

    // ------------------------------------------------------------------
    // Owner and DAO configuration
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function proposeCreditModule(address module) external lock {
        _onlyOwner();
        _checkModule(module, true);
        uint64 activatableAt =
            uint64(block.timestamp) + _bounds.changeDelay + IRedemptionQueueV3(_queue).noticePeriod();
        _modules[module] = ModuleRecord(CreditModuleStatus.PENDING, activatableAt);
        _moduleList.push(module);
        emit CreditModuleProposed(module, activatableAt);
        emit CreditModuleStatusChanged(module, CreditModuleStatus.PENDING);
    }

    /// @inheritdoc IPoolCore
    function activateCreditModule(address module) external lock {
        _onlyOwner();
        ModuleRecord storage record = _modules[module];
        if (record.status != CreditModuleStatus.PENDING) revert CreditModuleNotActive(module, record.status);
        if (block.timestamp < record.activatableAt) {
            revert CreditModuleTimelocked(module, record.activatableAt, uint64(block.timestamp));
        }
        record.status = CreditModuleStatus.ACTIVE;
        emit CreditModuleStatusChanged(module, CreditModuleStatus.ACTIVE);
    }

    /// @inheritdoc IPoolCore
    function setCreditModulePaused(address module, bool paused) external lock {
        _onlyOwnerOrDao();
        ModuleRecord storage record = _modules[module];
        CreditModuleStatus from = paused ? CreditModuleStatus.ACTIVE : CreditModuleStatus.PAUSED;
        if (record.status != from) revert CreditModuleNotActive(module, record.status);
        CreditModuleStatus to = paused ? CreditModuleStatus.PAUSED : CreditModuleStatus.ACTIVE;
        record.status = to;
        emit CreditModuleStatusChanged(module, to);
    }

    /// @inheritdoc IPoolCore
    function retireCreditModule(address module) external lock {
        _onlyOwnerOrDao();
        ModuleRecord storage record = _modules[module];
        if (record.status != CreditModuleStatus.PENDING && record.status != CreditModuleStatus.PAUSED) {
            revert CreditModuleNotActive(module, record.status);
        }
        uint256 drawn = _drawnCapitalOf[module];
        if (drawn != 0) revert ExceedsDrawnCapital(module, 0, drawn);
        record.status = CreditModuleStatus.RETIRED;

        uint256 n = _moduleList.length;
        for (uint256 i; i < n; ++i) {
            if (_moduleList[i] == module) {
                // Keep registration order for the modules that remain.
                for (uint256 j = i; j + 1 < n; ++j) {
                    _moduleList[j] = _moduleList[j + 1];
                }
                _moduleList.pop();
                break;
            }
        }
        emit CreditModuleStatusChanged(module, CreditModuleStatus.RETIRED);
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    /// @dev Registers the module the pool is created with, ACTIVE from creation. PoolCore is
    ///      initialized before the module, so the module's `poolCore()` is not read.
    function _registerInitialModule(address module) internal {
        _checkModule(module, false);
        _modules[module] = ModuleRecord(CreditModuleStatus.ACTIVE, uint64(block.timestamp));
        _moduleList.push(module);
        emit CreditModuleStatusChanged(module, CreditModuleStatus.ACTIVE);
    }

    /// @dev A module must be new (status NONE; a retired module cannot come back), an EIP-1167
    ///      clone of an implementation the registry allows, and, with `checkPoolCore`, lend from
    ///      this PoolCore.
    function _checkModule(address module, bool checkPoolCore) internal view {
        if (module == address(0)) revert ZeroAddress();
        CreditModuleStatus status = _modules[module].status;
        if (status != CreditModuleStatus.NONE) revert CreditModuleNotActive(module, status);
        address implementation = _cloneImplementation(module);
        if (
            implementation == address(0)
                || !IProtocolRegistry(_registry).isCreditModuleImplementationAllowed(implementation)
                || (checkPoolCore && ICreditModule(module).poolCore() != address(this))
        ) revert NotAllowlisted(module);
    }
}
