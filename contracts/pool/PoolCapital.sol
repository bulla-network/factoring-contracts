// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {IDemandBook} from "../interfaces/IDemandBook.sol";
import {ITrancheVault} from "../interfaces/ITrancheVault.sol";
import {IRedemptionQueue} from "../interfaces/IRedemptionQueue.sol";
import {PoolRoles} from "../interfaces/IV3Errors.sol";
import {Tranche} from "../interfaces/V3Types.sol";
import {PoolCoreBase} from "./PoolCoreBase.sol";
import {WaterfallMath} from "../libraries/WaterfallMath.sol";

/// @title PoolCapital
/// @notice Capital and waterfall area of PoolCore: tranche capital, the three credit module calls
///         (`drawCapital`, `returnCapital`, `recoverLoss`), deposits, tranche switches and the
///         cover of funding demands. The arithmetic itself is `WaterfallMath`.
abstract contract PoolCapital is PoolCoreBase {
    using SafeERC20 for IERC20;

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function trancheCapital(Tranche tranche) external view returns (uint256) {
        return _trancheCapital[uint256(tranche)];
    }

    /// @inheritdoc IPoolCore
    function trancheAccruedProfits(Tranche tranche) public view returns (uint256) {
        // No reward distributor: equal to the accrued interest.
        return trancheAccruedInterest(tranche);
    }

    /// @inheritdoc IPoolCore
    function trancheAccruedInterest(Tranche tranche) public view returns (uint256) {
        (uint256 senior, uint256 junior) = WaterfallMath.splitInterest(
            _totalAccruedProfits(),
            _trancheCapital[uint256(Tranche.SENIOR)],
            _trancheCapital[uint256(Tranche.JUNIOR)],
            _riskTransferBps()
        );
        return tranche == Tranche.SENIOR ? senior : junior;
    }

    /// @inheritdoc IPoolCore
    function unrecoveredLoss(Tranche tranche) external view returns (uint256) {
        return _unrecoveredLoss[uint256(tranche)];
    }

    /// @inheritdoc IPoolCore
    /// @dev Always 0: initialization requires `recoveryStartBps == 0`.
    function expectedRecovery(Tranche) public pure returns (uint256) {
        return 0;
    }

    /// @inheritdoc IPoolCore
    function drawHeadroom() external view returns (uint256 liquidity, uint256 juniorCover) {
        uint256 available = _committableLiquidity();
        uint256 reserved = _maturedUnsettledValue();
        liquidity = available > reserved ? available - reserved : 0;
        juniorCover = WaterfallMath.juniorCoverHeadroom(
            _trancheCapital[uint256(Tranche.JUNIOR)], _drawnCapital, IPoolSettings(_settings).minJuniorRatioBps()
        );
    }

    // ------------------------------------------------------------------
    // Credit module calls
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function drawCapital(uint256 principal, uint256 expectedMaturity) external {
        CreditModuleStatus status = _modules[msg.sender].status;
        if (status != CreditModuleStatus.ACTIVE) revert CreditModuleNotActive(msg.sender, status);
        // A draw is a top-level call, or the one callback a fill of funding demands allows.
        uint8 phase = _phase;
        if (phase == PHASE_FREE) _phase = PHASE_BUSY;
        else if (phase != PHASE_FILLING) revert ReentrancyGuardReentrantCall();

        IDemandBook(_demandBook).onDraw(msg.sender, principal);

        uint256 available = _committableLiquidity();
        uint256 reserved = _maturedUnsettledValue();
        available = available > reserved ? available - reserved : 0;
        if (principal > available) {
            revert InsufficientLiquidity(principal, available, IRedemptionQueue(_queue).nextMaturityDay());
        }

        uint256 drawnAfter = _drawnCapital + principal;
        uint256 minBps = IPoolSettings(_settings).minJuniorRatioBps();
        uint256 juniorCapital = _trancheCapital[uint256(Tranche.JUNIOR)];
        if (!WaterfallMath.juniorMinimumMet(juniorCapital, drawnAfter, minBps)) {
            revert SubordinationBreached(WaterfallMath.juniorRatioBps(juniorCapital, drawnAfter), minBps);
        }

        _ensureFreeCash(principal);
        _drawnCapital = drawnAfter;
        _drawnCapitalOf[msg.sender] += principal;
        IERC20(_asset).safeTransfer(msg.sender, principal);
        emit CapitalDrawn(msg.sender, principal, expectedMaturity);

        _phase = phase;
    }

    /// @inheritdoc IPoolCore
    function returnCapital(
        uint256 drawnClosed,
        uint256 principalReturned,
        address interestToken_,
        uint256 realizedInterest
    ) external lock {
        _onlyRegisteredModule();
        if (interestToken_ != _asset) revert InterestTokenMismatch(_asset, interestToken_);
        uint256 drawn = _drawnCapitalOf[msg.sender];
        if (drawnClosed > drawn) revert ExceedsDrawnCapital(msg.sender, drawnClosed, drawn);
        if (principalReturned > drawnClosed) revert ReturnExceedsClosed(principalReturned, drawnClosed);

        uint256 pulled = principalReturned + realizedInterest;
        if (pulled != 0) IERC20(_asset).safeTransferFrom(msg.sender, address(this), pulled);

        _drawnCapitalOf[msg.sender] = drawn - drawnClosed;
        _drawnCapital -= drawnClosed;

        // The loss of this call is booked before its interest is split.
        WaterfallMath.ReturnResult memory result = WaterfallMath.returnCapital(
            WaterfallMath.ReturnInput({
                drawnClosed: drawnClosed,
                principalReturned: principalReturned,
                realizedInterest: realizedInterest,
                seniorCapital: _trancheCapital[uint256(Tranche.SENIOR)],
                juniorCapital: _trancheCapital[uint256(Tranche.JUNIOR)],
                seniorLoss: _unrecoveredLoss[uint256(Tranche.SENIOR)],
                riskTransferBps: _riskTransferBps(),
                interestInAsset: true
            })
        );
        if (result.loss != 0) {
            _bookLoss(Tranche.SENIOR, result.lossSplit.senior);
            _bookLoss(Tranche.JUNIOR, result.lossSplit.junior);
            emit LossRealized(msg.sender, result.loss, result.lossSplit.junior, result.lossSplit.senior);
        }
        _bookInterest(result.interest, CapitalChangeReason.INTEREST);
        emit CapitalReturned(
            msg.sender,
            drawnClosed,
            principalReturned,
            _asset,
            realizedInterest,
            result.interest.senior,
            result.interest.junior
        );

        _settleMatured(AUTO_SETTLE_MAX_REQUESTS, true);
    }

    /// @inheritdoc IPoolCore
    function recoverLoss(uint256 recoveredAssets) external lock {
        _onlyRegisteredModule();
        if (recoveredAssets != 0) IERC20(_asset).safeTransferFrom(msg.sender, address(this), recoveredAssets);

        WaterfallMath.RecoverySplit memory split = WaterfallMath.splitRecovery(
            recoveredAssets,
            _trancheCapital[uint256(Tranche.SENIOR)],
            _trancheCapital[uint256(Tranche.JUNIOR)],
            _unrecoveredLoss[uint256(Tranche.SENIOR)],
            _unrecoveredLoss[uint256(Tranche.JUNIOR)],
            _riskTransferBps()
        );
        _restore(Tranche.SENIOR, split.senior);
        _restore(Tranche.JUNIOR, split.junior);
        // A surplus is interest. Both losses are zero by then, so none of it is redirected.
        _bookInterest(split.surplusSplit, CapitalChangeReason.INTEREST);
        emit LossRecovered(msg.sender, recoveredAssets, split.senior, split.junior, split.surplus);

        _settleMatured(AUTO_SETTLE_MAX_REQUESTS, true);
    }

    // ------------------------------------------------------------------
    // TrancheVault calls
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function recordDeposit(uint256 assets, uint256 feeAssets, address sender, address receiver)
        external
        lock
        returns (uint256 coverShares)
    {
        // The Junior vault is the only tranche vault so far; DEV-3252 adds the Senior vault here.
        if (msg.sender != _juniorVault) revert Unauthorized(msg.sender, PoolRoles.TRANCHE_VAULT);
        Tranche tranche = Tranche.JUNIOR;

        _changeCapital(tranche, CapitalChangeReason.DEPOSIT, int256(assets - feeAssets));
        _creditTrancheFee(tranche, false, feeAssets);

        _settleMatured(AUTO_SETTLE_MAX_REQUESTS, true);

        _phase = PHASE_FILLING;
        coverShares = IDemandBook(_demandBook).fillForDeposit(tranche, assets, feeAssets, sender, receiver);
        _phase = PHASE_BUSY;
    }

    /// @inheritdoc IPoolCore
    /// @dev Only the Senior vault may call. The Senior tranche is not built yet (DEV-3252), so
    ///      every call reverts.
    function switchTranche(address, address, uint256, uint256) external view returns (uint256, uint256) {
        revert Unauthorized(msg.sender, PoolRoles.TRANCHE_VAULT);
    }

    // ------------------------------------------------------------------
    // Demand book calls
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function bookCover(Tranche tranche, address receiver, uint256 coverAssets)
        external
        returns (uint256 coverShares)
    {
        if (msg.sender != _demandBook || _phase != PHASE_FILLING) {
            revert Unauthorized(msg.sender, PoolRoles.DEMAND_BOOK);
        }
        if (coverAssets == 0) return 0;
        address vault = _vaultOf(tranche);
        if (vault == address(0)) revert TrancheNotConfigured(tranche);

        _phase = PHASE_BUSY;
        // Shares at the deposit price before the fill: a deposit of `coverAssets` with no entry fee.
        bool priced;
        (coverShares, priced) = WaterfallMath.sharesForValue(
            coverAssets,
            ITrancheVault(vault).totalSupply(),
            WaterfallMath.depositPriceNumerator(
                _trancheCapital[uint256(tranche)], trancheAccruedProfits(tranche), expectedRecovery(tranche)
            )
        );
        if (!priced) revert TrancheHasNoValue(tranche);
        IERC20(_asset).safeTransferFrom(msg.sender, address(this), coverAssets);
        _changeCapital(tranche, CapitalChangeReason.DEMAND_COVER, int256(coverAssets));
        ITrancheVault(vault).mintForCover(receiver, coverShares);
        _phase = PHASE_FILLING;
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    /// @dev Reverts unless the caller is a registered credit module in status ACTIVE, PAUSED or
    ///      RETIRED: money on its way back is never refused.
    function _onlyRegisteredModule() internal view {
        CreditModuleStatus status = _modules[msg.sender].status;
        if (status == CreditModuleStatus.NONE || status == CreditModuleStatus.PENDING) {
            revert CreditModuleNotActive(msg.sender, status);
        }
    }

    /// @dev `riskTransferBps` for a split of interest. The settings are read only when Senior has
    ///      capital, or a loss that this call may restore: with neither, Senior's capital is zero
    ///      at every split and `WaterfallMath` gives Junior all of it, whatever the figure.
    function _riskTransferBps() internal view returns (uint256) {
        if (_trancheCapital[uint256(Tranche.SENIOR)] == 0 && _unrecoveredLoss[uint256(Tranche.SENIOR)] == 0) return 0;
        return IPoolSettings(_settings).riskTransferBps();
    }

    /// @dev Adds to tranche capital interest paid in the asset (or net idle yield, `reason`) that
    ///      `WaterfallMath` has shared. The part of Junior's interest that goes to Senior while
    ///      Senior has an unrecovered loss lowers that loss (`SeniorLossRestoredFromJunior`).
    function _bookInterest(WaterfallMath.InterestSplit memory split, CapitalChangeReason reason) internal {
        if (split.redirected != 0) {
            _restore(Tranche.SENIOR, split.restored);
            emit SeniorLossRestoredFromJunior(
                split.redirected, split.restored, _unrecoveredLoss[uint256(Tranche.SENIOR)]
            );
        }
        _changeCapital(Tranche.SENIOR, reason, int256(split.senior));
        _changeCapital(Tranche.JUNIOR, reason, int256(split.junior));
    }

    /// @dev Takes `amount` of a loss from the capital of `tranche` and records it as unrecovered.
    function _bookLoss(Tranche tranche, uint256 amount) internal {
        if (amount == 0) return;
        _unrecoveredLoss[uint256(tranche)] += amount;
        _changeCapital(tranche, CapitalChangeReason.LOSS, -int256(amount));
    }

    /// @dev Restores `amount` of the unrecovered loss of `tranche` into its capital.
    function _restore(Tranche tranche, uint256 amount) internal {
        if (amount == 0) return;
        _unrecoveredLoss[uint256(tranche)] -= amount;
        _changeCapital(tranche, CapitalChangeReason.RECOVERY, int256(amount));
    }

    /// @dev The one place tranche capital changes, with its event (invariant SOL-11). A zero
    ///      change does nothing and emits nothing.
    function _changeCapital(Tranche tranche, CapitalChangeReason reason, int256 delta) internal {
        if (delta == 0) return;
        uint256 i = uint256(tranche);
        uint256 capitalAfter =
            delta > 0 ? _trancheCapital[i] + uint256(delta) : _trancheCapital[i] - uint256(-delta);
        _trancheCapital[i] = capitalAfter;
        emit TrancheCapitalChanged(tranche, reason, delta, capitalAfter);
    }
}
