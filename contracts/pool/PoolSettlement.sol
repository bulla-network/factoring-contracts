// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {ITrancheVault} from "../interfaces/ITrancheVault.sol";
import {IRedemptionQueue} from "../interfaces/IRedemptionQueue.sol";
import {PoolRoles} from "../interfaces/IV3Errors.sol";
import {Tranche} from "../interfaces/V3Types.sol";
import {WaterfallMath} from "../libraries/WaterfallMath.sol";
import {PoolCoreBase} from "./PoolCoreBase.sol";

/// @title PoolSettlement
/// @notice Settlement and claims area of PoolCore: the settlement passes of the redemption queue,
///         the settlement of one request, the ring-fenced pull claims and their payment.
abstract contract PoolSettlement is PoolCoreBase {
    using SafeERC20 for IERC20;

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function pendingClaims(uint256 requestId) external view returns (uint256) {
        return _pendingClaims[requestId];
    }

    /// @inheritdoc IPoolCore
    function totalPendingClaims() external view returns (uint256) {
        return _totalPendingClaims;
    }

    // ------------------------------------------------------------------
    // Keeper entrypoint
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function processRedemptions(uint256 maxRequests)
        external
        lock
        returns (uint256 assetsSettled, uint256 sharesBurned)
    {
        return _settleMatured(maxRequests, false);
    }

    // ------------------------------------------------------------------
    // Redemption queue calls
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function settleRequest(uint256 requestId, Tranche tranche, address owner, uint256 shares)
        external
        returns (uint256 sharesSettled, uint256 assets)
    {
        _enterFromQueue();
        address vault = _vaultOf(tranche);
        if (vault == address(0)) revert TrancheNotConfigured(tranche);
        uint256 i = uint256(tranche);
        uint256 capital = _trancheCapital[i];
        // Zero capital: nothing settles and the request stays queued (no share burned for nothing).
        if (capital != 0 && shares != 0) {
            uint256 supply = ITrancheVault(vault).totalSupply();

            // As many shares as the liquidity covers (`_committableLiquidity`): their realized
            // value is at most `room`.
            uint256 room = _committableLiquidity();
            if (tranche == Tranche.JUNIOR) {
                // Keep juniorCapital * 10_000 >= minJuniorRatioBps * drawnCapital after the settlement.
                uint256 releasable = WaterfallMath.juniorReleasable(
                    capital, _drawnCapital, IPoolSettings(_settings).minJuniorRatioBps()
                );
                if (releasable < room) room = releasable;
            }
            uint256 maxShares = WaterfallMath.sharesForRealizedValue(room, supply, capital);
            sharesSettled = shares < maxShares ? shares : maxShares;
            uint256 value = WaterfallMath.realizedValue(sharesSettled, supply, capital);
            // A part of a request whose value rounds to zero is not settled (WTF-15): at a price
            // below one, the last unit of liquidity would otherwise burn a share of every queued
            // request for nothing, in every pass. A whole request worth nothing is settled, so
            // that it does not hold up the requests behind it.
            if (value == 0 && sharesSettled < shares) sharesSettled = 0;

            if (sharesSettled != 0) {
                (, uint16 exitFeeBps) = ITrancheVault(vault).feeConfig();
                uint256 fee = (value * exitFeeBps + BPS - 1) / BPS;
                assets = value - fee;

                // Cash must back every claim (invariant SOL-3) and pay the fee.
                _ensureFreeCash(value);

                _trancheCapital[i] = capital - value;
                emit TrancheCapitalChanged(
                    tranche, CapitalChangeReason.REDEMPTION_SETTLED, -int256(value), capital - value
                );
                _pendingClaims[requestId] += assets;
                _totalPendingClaims += assets;

                ITrancheVault(vault).burnForSettlement(owner, sharesSettled);
                _creditTrancheFee(tranche, true, fee);
                emit RedemptionSettled(requestId, tranche, owner, sharesSettled, assets, fee);
            }
        }
        _phase = PHASE_SETTLING;
    }

    /// @inheritdoc IPoolCore
    /// @dev The Senior tranche is not built yet (DEV-3252), so there is no request to switch to
    ///      settle.
    function settleSwitch(uint256, address, address, uint256) external view returns (uint256, uint256, bool) {
        if (msg.sender != _queue) revert Unauthorized(msg.sender, PoolRoles.REDEMPTION_QUEUE);
        revert TrancheNotConfigured(Tranche.SENIOR);
    }

    /// @inheritdoc IPoolCore
    function payClaim(uint256 requestId, address receiver, uint256 assets) external lock {
        if (msg.sender != _queue) revert Unauthorized(msg.sender, PoolRoles.REDEMPTION_QUEUE);
        uint256 claim = _pendingClaims[requestId];
        if (assets == 0 || assets > claim) revert ZeroAmount();
        _pendingClaims[requestId] = claim - assets;
        _totalPendingClaims -= assets;
        IERC20(_asset).safeTransfer(receiver, assets);
        emit ClaimPaid(requestId, receiver, assets);
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    /// @dev Accepts a call from the queue only inside a settlement pass of this PoolCore, and holds
    ///      every other entry off while it runs. The caller restores `PHASE_SETTLING` at the end.
    function _enterFromQueue() internal {
        if (msg.sender != _queue) revert Unauthorized(msg.sender, PoolRoles.REDEMPTION_QUEUE);
        if (_phase != PHASE_SETTLING) revert ReentrancyGuardReentrantCall();
        _phase = PHASE_BUSY;
    }

    /// @inheritdoc PoolCoreBase
    function _settleMatured(uint256 maxRequests, bool tolerant)
        internal
        override
        returns (uint256 assetsSettled, uint256 sharesBurned)
    {
        uint8 phase = _phase;
        _phase = PHASE_SETTLING;
        IRedemptionQueue queue = IRedemptionQueue(_queue);
        uint256 available = _committableLiquidity();
        if (tolerant) {
            try queue.settleMatured(available, maxRequests) returns (uint256 a, uint256 s) {
                (assetsSettled, sharesBurned) = (a, s);
            } catch {}
        } else {
            (assetsSettled, sharesBurned) = queue.settleMatured(available, maxRequests);
        }
        _phase = phase;
    }
}
