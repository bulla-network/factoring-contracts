// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IIdleVault} from "../interfaces/IIdleVault.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {IProtocolRegistry} from "../interfaces/IProtocolRegistry.sol";
import {Tranche} from "../interfaces/V3Types.sol";
import {PoolCapital} from "./PoolCapital.sol";
import {PoolWaterfall} from "./PoolWaterfall.sol";

/// @title PoolIdle
/// @notice Idle position area of PoolCore: the idle-vault pointer, parking and pulling cash, and
///         the harvest of idle yield. With an empty idle vault (`maxDeposit == 0`) nothing is ever
///         parked, `idleAssetsBooked` stays 0 and every call here is a no-op; there is no separate
///         code path for a pool without an idle strategy.
abstract contract PoolIdle is PoolCapital {
    using SafeERC20 for IERC20;

    /// @inheritdoc IPoolCore
    function idleAssetsBooked() external view returns (uint256) {
        return _idleAssetsBooked;
    }

    /// @inheritdoc IPoolCore
    function rebalanceIdle() external lock returns (uint256 assetsIn, uint256 assetsOut) {
        IERC4626 idle = IERC4626(_idleVault);
        uint256 cash = _cash();
        uint256 free = cash > _totalPendingClaims ? cash - _totalPendingClaims : 0;
        uint256 target = IPoolSettings(_settings).cashBufferTarget();
        if (free > target) {
            assetsIn = free - target;
            uint256 cap = idle.maxDeposit(address(this));
            if (assetsIn > cap) assetsIn = cap;
            if (assetsIn == 0) return (0, 0);
            IERC20(_asset).forceApprove(address(idle), assetsIn);
            idle.deposit(assetsIn, address(this));
            IERC20(_asset).forceApprove(address(idle), 0);
            _idleAssetsBooked += assetsIn;
        } else if (free < target) {
            assetsOut = target - free;
            uint256 cap = idle.maxWithdraw(address(this));
            if (assetsOut > cap) assetsOut = cap;
            if (assetsOut > _idleAssetsBooked) assetsOut = _idleAssetsBooked;
            if (assetsOut == 0) return (0, 0);
            idle.withdraw(assetsOut, address(this), address(this));
            _idleAssetsBooked -= assetsOut;
        } else {
            return (0, 0);
        }
        emit IdleRebalanced(assetsIn, assetsOut, _idleAssetsBooked);
    }

    /// @inheritdoc IPoolCore
    function harvestIdleYield() external lock returns (int256 grossYield) {
        IERC4626 idle = IERC4626(_idleVault);
        uint256 value = idle.convertToAssets(idle.balanceOf(address(this)));
        uint256 booked = _idleAssetsBooked;
        if (value == booked) return 0;
        _idleAssetsBooked = value;

        uint256 fee;
        uint256 protocolPart;
        if (value > booked) {
            uint256 gain = value - booked;
            grossYield = int256(gain);
            fee = (gain * IPoolSettings(_settings).idlePerformanceFeeBps() + BPS - 1) / BPS;
            if (fee != 0) {
                _ensureCash(_totalPendingClaims + fee);
                protocolPart = _creditFee(fee, IProtocolRegistry(_registry).protocolPerformanceFeeShareBps());
            }
            _bookInterest(gain - fee, CapitalChangeReason.IDLE_YIELD);
        } else {
            uint256 loss = booked - value;
            grossYield = -int256(loss);
            (uint256 seniorLoss, uint256 juniorLoss) = PoolWaterfall.allocateLoss(
                _trancheCapital[uint256(Tranche.SENIOR)], _trancheCapital[uint256(Tranche.JUNIOR)], loss
            );
            _bookLoss(Tranche.SENIOR, seniorLoss);
            _bookLoss(Tranche.JUNIOR, juniorLoss);
        }
        emit IdleYieldHarvested(grossYield, fee, protocolPart, _idleAssetsBooked);
    }

    /// @inheritdoc IPoolCore
    function setIdleVault(address newIdleVault) external lock {
        _onlyOwner();
        uint256 remaining = IERC4626(_idleVault).balanceOf(address(this));
        if (remaining != 0) revert IdleVaultNotEmpty(_idleVault, remaining);
        address old = _idleVault;
        _checkIdleVault(newIdleVault);
        _idleVault = newIdleVault;
        emit IdleVaultChanged(old, newIdleVault);
    }

    /// @dev An idle vault must be non-zero, an EIP-1167 clone of an implementation the registry
    ///      allows, initialized for this PoolCore, and of the pool asset. `poolCore()` is read
    ///      only on a clone of allowed code.
    function _checkIdleVault(address vault) internal view {
        if (vault == address(0)) revert ZeroAddress();
        address implementation = _cloneImplementation(vault);
        if (
            implementation == address(0)
                || !IProtocolRegistry(_registry).isIdleVaultImplementationAllowed(implementation)
                || IIdleVault(vault).poolCore() != address(this)
        ) revert NotAllowlisted(vault);
        address vaultAsset = IERC4626(vault).asset();
        if (vaultAsset != _asset) revert IdleVaultAssetMismatch(vault, _asset, vaultAsset);
    }
}
