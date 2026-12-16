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
import {WaterfallMath} from "../libraries/WaterfallMath.sol";

/// @title PoolIdle
/// @notice Idle position area of PoolCore: the idle-vault pointer, parking and pulling cash, and
///         the harvest of idle yield. A pool always has an idle vault, so there is no separate
///         code path for a pool without an idle strategy: it uses a cash idle vault, which holds
///         what is parked and earns nothing. Cash is parked only by `rebalanceIdle`, and only the
///         part above `cashBufferTarget`; it is pulled back whenever a draw, a settlement or a fee
///         needs it.
abstract contract PoolIdle is PoolCapital {
    using SafeERC20 for IERC20;

    /// @inheritdoc IPoolCore
    function idleAssetsBooked() external view returns (uint256) {
        return _idleAssetsBooked;
    }

    /// @inheritdoc IPoolCore
    function rebalanceIdle() external lock returns (uint256 assetsIn, uint256 assetsOut) {
        IERC4626 idle = IERC4626(_idleVault);
        uint256 free = _freeCash();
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
    /// @dev The fee is paid in cash. When cash is short the fee is pulled from the idle vault
    ///      before the position is measured for good: a withdrawal burns shares rounded up, so
    ///      the shares left can be worth less than the value before minus the assets pulled.
    ///      The yield is what the shares left are worth plus what was pulled, less the book, so
    ///      that rounding is booked with the yield and `idle` is exactly the value of the shares
    ///      held when the call returns (SOL-8).
    function harvestIdleYield() external lock returns (int256 grossYield) {
        IERC4626 idle = IERC4626(_idleVault);
        uint256 value = idle.convertToAssets(idle.balanceOf(address(this)));
        uint256 booked = _idleAssetsBooked;
        if (value == booked) return 0;

        uint256 feeBps;
        uint256 feeCap;
        uint256 pulled;
        if (value > booked) {
            feeBps = IPoolSettings(_settings).idlePerformanceFeeBps();
            feeCap = ((value - booked) * feeBps + BPS - 1) / BPS;
            uint256 free = _freeCash();
            if (feeCap > free) {
                // The book takes the value first: the pull may exceed what was booked before.
                pulled = feeCap - free;
                _idleAssetsBooked = value;
                _pullIdle(pulled);
                value = idle.convertToAssets(idle.balanceOf(address(this)));
            }
        }
        _idleAssetsBooked = value;
        uint256 worth = value + pulled;
        if (worth == booked) return 0;

        uint256 fee;
        uint256 protocolPart;
        if (worth > booked) {
            uint256 gain = worth - booked;
            grossYield = int256(gain);
            fee = (gain * feeBps + BPS - 1) / BPS;
            // Free cash covers `feeCap`. With a vault that rounds as ERC-4626 requires, the yield
            // measured after the pull is not above the one measured before it.
            if (fee > feeCap) fee = feeCap;
            if (fee != 0) {
                protocolPart = _creditFee(fee, IProtocolRegistry(_registry).protocolPerformanceFeeShareBps());
            }
            // Net idle yield is split pro rata, with no risk transfer (WTF-13).
            _bookInterest(
                WaterfallMath.routeInterest(
                    gain - fee,
                    _trancheCapital[uint256(Tranche.SENIOR)],
                    _trancheCapital[uint256(Tranche.JUNIOR)],
                    0,
                    _unrecoveredLoss[uint256(Tranche.SENIOR)],
                    true
                ),
                CapitalChangeReason.IDLE_YIELD
            );
        } else {
            uint256 loss = booked - worth;
            grossYield = -int256(loss);
            WaterfallMath.LossSplit memory split =
                WaterfallMath.splitLoss(loss, _trancheCapital[uint256(Tranche.JUNIOR)]);
            _bookLoss(Tranche.SENIOR, split.senior);
            _bookLoss(Tranche.JUNIOR, split.junior);
        }
        emit IdleYieldHarvested(grossYield, fee, protocolPart, _idleAssetsBooked);
    }

    /// @inheritdoc IPoolCore
    function setIdleVault(address newIdleVault) external lock {
        _onlyOwner();
        address old = _idleVault;
        uint256 remaining = IERC4626(old).balanceOf(address(this));
        if (remaining != 0 && IERC4626(old).convertToAssets(remaining) != 0) {
            revert IdleVaultNotEmpty(old, remaining);
        }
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
