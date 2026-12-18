// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {IProtocolRegistry, ProtocolLimits} from "../interfaces/IProtocolRegistry.sol";
import {IFeeEscrow, Payees} from "../interfaces/IFeeEscrow.sol";
import {IRedemptionQueue} from "../interfaces/IRedemptionQueue.sol";
import {ITrancheVault} from "../interfaces/ITrancheVault.sol";
import {ICreditModule} from "../interfaces/ICreditModule.sol";
import {PoolRoles} from "../interfaces/IV3Errors.sol";
import {Tranche} from "../interfaces/V3Types.sol";
import {WaterfallMath} from "../libraries/WaterfallMath.sol";

/// @title PoolCoreBase
/// @notice Storage, call phases and the helpers every area of PoolCore shares. PoolCore is laid
///         out as one file per area (capital and waterfall, settlement and claims, idle position,
///         credit modules) on top of this contract, so the tickets that extend one area edit one file.
/// @dev Call phases. PoolCore runs one state-changing call at a time (invariant ACL-20). Two of its
///      calls let a known contract call back in, and only for one function each:
///      - a settlement pass (`_settleMatured`) lets the queue call `settleRequest` and `settleSwitch`;
///      - a fill of funding demands lets the module being filled call `drawCapital` (the demand
///        book checks which module that is, `IDemandBook.onDraw`) and the demand book call
///        `bookCover`.
///      Every other entry while a call runs reverts `ReentrancyGuardReentrantCall`.
abstract contract PoolCoreBase is IPoolCore {
    using SafeERC20 for IERC20;

    /// @notice A state-changing entrypoint was called while another PoolCore call runs, outside
    ///         the one callback that call allows. Same name and selector as OpenZeppelin's guard.
    error ReentrancyGuardReentrantCall();

    // ------------------------------------------------------------------
    // Call phases (transient)
    // ------------------------------------------------------------------

    uint8 internal constant PHASE_FREE = 0;
    uint8 internal constant PHASE_BUSY = 1;
    uint8 internal constant PHASE_SETTLING = 2;
    uint8 internal constant PHASE_FILLING = 3;

    uint8 internal transient _phase;

    /// @dev Requests the settlement pass at the end of a deposit, a repayment or a recovery visits
    ///      at most. A keeper settles the rest with `processRedemptions`.
    uint256 internal constant AUTO_SETTLE_MAX_REQUESTS = 50;

    uint256 internal constant BPS = 10_000;

    // ------------------------------------------------------------------
    // Wiring, fixed at initialization (invariant ACL-12)
    // ------------------------------------------------------------------

    address internal _asset;
    address internal _juniorVault;
    address internal _queue;
    address internal _feeEscrow;
    address internal _settings;
    address internal _demandBook;
    address internal _registry;
    uint256 internal _creationTimestamp;
    ImmutableBounds internal _bounds;

    /// @dev The idle vault: owner-editable (`setIdleVault`), never zero.
    address internal _idleVault;

    // ------------------------------------------------------------------
    // Accounting
    // ------------------------------------------------------------------

    /// @dev Indexed by `uint256(Tranche)`.
    uint256[2] internal _trancheCapital;
    uint256[2] internal _unrecoveredLoss;

    uint256 internal _drawnCapital;
    mapping(address module => uint256) internal _drawnCapitalOf;

    mapping(uint256 requestId => uint256) internal _pendingClaims;
    uint256 internal _totalPendingClaims;

    uint256 internal _idleAssetsBooked;

    // ------------------------------------------------------------------
    // Credit module registry
    // ------------------------------------------------------------------

    struct ModuleRecord {
        CreditModuleStatus status;
        uint64 activatableAt;
    }

    mapping(address module => ModuleRecord) internal _modules;
    /// @dev Every registered module that is not RETIRED, in registration order.
    address[] internal _moduleList;

    // ------------------------------------------------------------------
    // Phase helpers
    // ------------------------------------------------------------------

    /// @dev Enters a top-level state-changing call.
    modifier lock() {
        if (_phase != PHASE_FREE) revert ReentrancyGuardReentrantCall();
        _phase = PHASE_BUSY;
        _;
        _phase = PHASE_FREE;
    }

    /// @dev Runs a settlement pass of the queue (`PoolSettlement`). With `tolerant`, a failure of the
    ///      pass is swallowed and undone, so it cannot revert the calling deposit, repayment or
    ///      recovery (invariant NTC-21).
    function _settleMatured(uint256 maxRequests, bool tolerant)
        internal
        virtual
        returns (uint256 assetsSettled, uint256 sharesBurned);

    // ------------------------------------------------------------------
    // Authorization helpers
    // ------------------------------------------------------------------

    function _owner() internal view returns (address) {
        return IPoolSettings(_settings).owner();
    }

    function _onlyOwner() internal view {
        if (msg.sender != _owner()) revert Unauthorized(msg.sender, PoolRoles.OWNER);
    }

    function _onlyOwnerOrDao() internal view {
        if (msg.sender != _owner() && msg.sender != IProtocolRegistry(_registry).bullaDao()) {
            revert Unauthorized(msg.sender, PoolRoles.OWNER);
        }
    }

    /// @dev The vault of `tranche`; zero for SENIOR until the Senior tranche is built (DEV-3252).
    function _vaultOf(Tranche tranche) internal view returns (address) {
        return tranche == Tranche.JUNIOR ? _juniorVault : address(0);
    }

    // ------------------------------------------------------------------
    // Cash helpers
    // ------------------------------------------------------------------

    function _cash() internal view returns (uint256) {
        return IERC20(_asset).balanceOf(address(this));
    }

    /// @dev Cash PoolCore can use: what it holds above the settled claims, but never more than the
    ///      tranche capital that is neither drawn nor parked, `S + J - D - idle`. The second limit
    ///      leaves out `surplus`, the asset sent to PoolCore outside a pool call: that cash stays
    ///      on PoolCore and is never parked, lent or paid out (SOL-4), so the idle vault holds
    ///      tranche capital only and a loss there cannot exceed it (SOL-10). The two limits are
    ///      equal in a pool that received no such transfer. Read it while the capital figures
    ///      agree with each other, before a call changes one of them.
    function _freeCash() internal view returns (uint256) {
        uint256 cash = _cash();
        uint256 free = cash > _totalPendingClaims ? cash - _totalPendingClaims : 0;
        uint256 capital = _trancheCapital[0] + _trancheCapital[1];
        uint256 placed = _drawnCapital + _idleAssetsBooked;
        uint256 unplaced = capital > placed ? capital - placed : 0;
        return free < unplaced ? free : unplaced;
    }

    /// @dev Makes sure PoolCore has `amount` of free cash (`_freeCash`), pulling the shortfall
    ///      from the idle vault. A caller has checked `availableLiquidity`, so the idle vault can
    ///      pay it. Called before the caller changes a capital figure.
    function _ensureFreeCash(uint256 amount) internal {
        uint256 free = _freeCash();
        if (free < amount) _pullIdle(amount - free);
    }

    /// @dev Withdraws `assets` from the idle vault and lowers `_idleAssetsBooked` by as much, so
    ///      `surplus` (SOL-1) does not move.
    function _pullIdle(uint256 assets) internal {
        IERC4626(_idleVault).withdraw(assets, address(this), address(this));
        _idleAssetsBooked = _idleAssetsBooked > assets ? _idleAssetsBooked - assets : 0;
        emit IdleRebalanced(0, assets, _idleAssetsBooked);
    }

    /// @dev Credits to the fee escrow one of the two kinds of fee PoolCore charges itself, each
    ///      shared between the protocol and the pool admin:
    ///      - a tranche entry or exit fee (`_creditTrancheFee`), with the registry's
    ///        `protocolTrancheFeeShareBps`;
    ///      - the idle performance fee (`harvestIdleYield`), with the registry's
    ///        `protocolPerformanceFeeShareBps`.
    ///      No invoice fee passes here: the protocol fee, admin fee, spread and premium of a funded
    ///      invoice are credited to the escrow by the credit module (invariant SOL-15).
    ///      `protocolShareBps` of `fee` (applied as at most `MAX_PROTOCOL_FEE_SHARE_BPS`), rounded
    ///      down, goes to `Payees.PROTOCOL_FEE` and the rest to `Payees.ADMIN_FEE`. The escrow is
    ///      approved for exactly the fee (invariants SOL-16, SOL-17). Returns the protocol part.
    function _creditFee(uint256 fee, uint16 protocolShareBps) internal returns (uint256 protocolPart) {
        if (fee == 0) return 0;
        if (protocolShareBps > ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS) {
            protocolShareBps = ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS;
        }
        protocolPart = fee * protocolShareBps / BPS;
        IFeeEscrow.RoleCredit[] memory credits = new IFeeEscrow.RoleCredit[](2);
        credits[0] = IFeeEscrow.RoleCredit(Payees.PROTOCOL_FEE, protocolPart);
        credits[1] = IFeeEscrow.RoleCredit(Payees.ADMIN_FEE, fee - protocolPart);
        IERC20(_asset).forceApprove(_feeEscrow, fee);
        IFeeEscrow(_feeEscrow).credit(credits);
    }

    /// @dev Credits a tranche entry or exit fee and emits `TrancheFeeCharged`.
    function _creditTrancheFee(Tranche tranche, bool isExit, uint256 fee) internal {
        if (fee == 0) return;
        uint256 protocolPart = _creditFee(fee, IProtocolRegistry(_registry).protocolTrancheFeeShareBps());
        emit TrancheFeeCharged(tranche, isExit, fee, protocolPart);
    }

    // ------------------------------------------------------------------
    // Shared views
    // ------------------------------------------------------------------

    /// @inheritdoc IPoolCore
    function availableLiquidity() public view returns (uint256) {
        return _freeCash() + IERC4626(_idleVault).maxWithdraw(address(this));
    }

    /// @dev What a draw or a settlement can commit: `availableLiquidity()`, but never more than the
    ///      tranche capital not yet drawn, `S + J - D` (SOL-10). The two differ only while the idle
    ///      vault would pay out more than its book value, which is yield not harvested yet.
    function _committableLiquidity() internal view returns (uint256) {
        uint256 available = availableLiquidity();
        uint256 capital = _trancheCapital[0] + _trancheCapital[1];
        uint256 undrawn = capital > _drawnCapital ? capital - _drawnCapital : 0;
        return available < undrawn ? available : undrawn;
    }

    /// @dev Current value, at the realized share price, of every redemption request that has
    ///      matured and is not settled yet. Requests to switch need no cash and are left out.
    function _maturedUnsettledValue() internal view returns (uint256 value) {
        address vault = _juniorVault;
        uint256 capital = _trancheCapital[uint256(Tranche.JUNIOR)];
        if (capital == 0) return 0;
        uint64 nowTs = uint64(block.timestamp);
        uint256 shares = IRedemptionQueue(_queue).pendingSharesMaturingBy(Tranche.JUNIOR, nowTs)
            - IRedemptionQueue(_queue).pendingSwitchSharesMaturingBy(nowTs);
        if (shares == 0) return 0;
        value = WaterfallMath.realizedValue(shares, ITrancheVault(vault).totalSupply(), capital);
    }

    /// @dev Accrued, unrealized interest of every credit module that is not RETIRED.
    function _totalAccruedProfits() internal view returns (uint256 total) {
        uint256 n = _moduleList.length;
        for (uint256 i; i < n; ++i) {
            total += ICreditModule(_moduleList[i]).accruedProfits();
        }
    }

    /// @dev The implementation an EIP-1167 minimal proxy delegates to, or zero when `account`'s
    ///      code is not one.
    function _cloneImplementation(address account) internal view returns (address implementation) {
        if (account.code.length != 45) return address(0);
        bytes memory code = account.code;
        bytes32 head;
        bytes32 tail;
        assembly {
            head := mload(add(code, 32))
            tail := mload(add(code, 62))
        }
        // 363d3d373d3d3d363d73 <20-byte implementation> 5af43d82803e903d91602b57fd5bf3
        if (
            bytes10(head) != bytes10(0x363d3d373d3d3d363d73)
                || bytes15(tail) != bytes15(0x5af43d82803e903d91602b57fd5bf3)
        ) return address(0);
        implementation = address(uint160(uint256(head) >> 16));
    }
}
