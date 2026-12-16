// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IV3Errors} from "./IV3Errors.sol";
import {IPayeeSource} from "./IFeeEscrow.sol";

/// @title IPoolSettings
/// @notice What the owner of a V3 pool decides and can change: who owns the pool, who receives
///         the admin fees, who the insurer is, the rate model, the Junior minimum, the
///         first-loss premium `k`, the idle settings, and whether the Senior tranche is open.
///         Invariants: docs/v3/invariants.md, groups ACL and NTC.
/// @dev One settings contract per pool, an EIP-1167 clone the factory wires to that pool's
///      PoolCore (`IPoolCore.settings`, never zero).
///
///      Why it is a contract of its own. Setters, their delays and their events are a large
///      part of the pool's code and none of them moves an asset. PoolCore keeps custody and
///      accounting and reads a setting in the call that uses it; this contract holds the
///      values and the rules for changing them, holds no asset, and calls nothing but views.
///      No call here changes a balance, a capital account or a price at the moment it is
///      made: a new value takes effect in the next call that reads it.
///
///      What is not here. The credit module registry and the idle vault pointer stay on
///      PoolCore (`IPoolCore.proposeCreditModule`, `IPoolCore.setIdleVault`): they decide who can
///      draw and where the pool's cash is. The demand settings are on the demand book, the
///      fees and permissions of a tranche on its vault, the notice period on the queue.
///
///      The bounds named below (`minJuniorRatioFloor`, `maxRiskTransferBps`, `maxFeeBps`) and
///      `changeDelay`, the pool's fixed delay of at least 3 days, are those of
///      `IPoolCore.immutableBounds()`, and the notice period is the queue's.
interface IPoolSettings is IV3Errors, IPayeeSource {
    // ------------------------------------------------------------------
    // Events (indexed by the subgraph)
    // ------------------------------------------------------------------

    event RateModelChanged(address indexed oldRateModel, address indexed newRateModel);

    event CashBufferTargetChanged(uint256 oldTarget, uint256 newTarget);

    event MinJuniorRatioBpsChanged(uint16 oldBps, uint16 newBps);

    /// @notice The owner proposed a raise of `minJuniorRatioBps` to `newBps`, applicable from
    ///         `applicableAt`. `applicableAt == 0` means the pending raise was dropped.
    event MinJuniorRatioBpsRaiseProposed(uint16 newBps, uint64 applicableAt);

    event RiskTransferBpsChanged(uint16 oldBps, uint16 newBps);

    /// @notice The owner proposed a change of `riskTransferBps` to `newBps`, applicable from
    ///         `applicableAt`. `applicableAt == 0` means the pending change was dropped.
    event RiskTransferBpsChangeProposed(uint16 newBps, uint64 applicableAt);

    /// @notice The owner proposed to open the Senior tranche. It can be applied from
    ///         `applicableAt`.
    event SeniorOpeningProposed(uint64 applicableAt);

    /// @notice The owner withdrew the pending proposal to open the Senior tranche.
    event SeniorOpeningCancelled();

    /// @notice The Senior tranche is open, for good.
    event SeniorTrancheOpened();

    event IdlePerformanceFeeBpsChanged(uint16 oldBps, uint16 newBps);

    event AdminFeeRecipientChanged(address indexed oldRecipient, address indexed newRecipient);

    event InsurerChanged(address indexed oldInsurer, address indexed newInsurer);

    // ------------------------------------------------------------------
    // Roles
    // ------------------------------------------------------------------

    /// @notice The PoolCore these settings belong to. Immutable.
    function poolCore() external view returns (address);

    /// @notice Display name of the pool, set at initialization. Immutable.
    /// @dev Display only: no contract of the pool reads it. It is stored here and not on
    ///      PoolCore to keep PoolCore's bytecode for custody and accounting.
    function poolName() external view returns (string memory);

    /// @notice Pool owner. Every V3 module of the pool authorizes "owner" calls against this address.
    /// @dev Same semantics as OpenZeppelin `Ownable` in V2.2, including `transferOwnership` and
    ///      `renounceOwnership`, which the implementation exposes. The owner is stored once per
    ///      pool, here: PoolCore, the vaults, the queue, the demand book and the credit modules
    ///      read it from this contract. The Bulla DAO is not stored on a pool: every module authorizes "DAO" calls
    ///      against `IProtocolRegistry.bullaDao()`, read from `IPoolCore.registry()` at the moment of the call.
    function owner() external view returns (address);

    /// @notice Recipient of admin-side fees: the payee of the pool role `Payees.ADMIN_FEE` in the
    ///         fee escrow (its part of the tranche entry and exit fees and of the idle performance
    ///         fee, credited by PoolCore; admin fees and spread gains, credited by credit modules).
    ///         Owner-editable; a new recipient also receives what the previous one had not claimed.
    function adminFeeRecipient() external view returns (address);

    /// @notice The pool's insurer, or zero when the pool has no insurance. Payee of the pool role
    ///         `Payees.INSURER` in the fee escrow, and the only address a credit module lets impair.
    /// @dev The pool stores who the insurer is and nothing else about insurance. Whether a credit
    ///      module charges a premium, at what rate, what the insurer pays on an impairment and how
    ///      it shares in recoveries are settings of that module; a module that offers no insurance
    ///      has none of them and never reads this. Owner-editable; a new insurer also receives what
    ///      the previous one had not claimed. While it is zero, a balance of `Payees.INSURER` stays
    ///      in the escrow.
    function insurer() external view returns (address);

    /// @notice Current payee of the pool role `role` in the fee escrow (`IPayeeSource`): the
    ///         registry's `protocolFeeRecipient()`, read in this call, for `Payees.PROTOCOL_FEE`,
    ///         `adminFeeRecipient()` for `Payees.ADMIN_FEE`, `insurer()` for `Payees.INSURER`,
    ///         and zero for every other role.
    function payeeOf(bytes32 role) external view returns (address);

    // ------------------------------------------------------------------
    // Settings
    // ------------------------------------------------------------------

    /// @notice The pool's borrow-rate model (`IRateModel`). Never zero: a pool is initialized
    ///         with one and cannot be left without one. One pointer for the whole pool; each
    ///         credit module reads it when it prices a loan and clamps the result to its own
    ///         immutable bounds. Owner-editable (`setRateModel`).
    function rateModel() external view returns (address);

    /// @notice Minimum Junior first-loss cover, in bps of drawn capital. See `IPoolCore.drawCapital`.
    ///         The owner lowers it at once and raises it only after a delay
    ///         (`setMinJuniorRatioBps`).
    function minJuniorRatioBps() external view returns (uint16);

    /// @notice A raise of `minJuniorRatioBps` that is waiting for its delay. `applicableAt == 0`
    ///         when there is none.
    function pendingMinJuniorRatioBps() external view returns (uint16 newBps, uint64 applicableAt);

    /// @notice The plan's `k`: the share of the Senior tranche's credit interest paid to Junior
    ///         for first-loss cover, in bps. Moves nothing while the pool has no Senior capital. Bounded by
    ///         `maxRiskTransferBps`. The owner changes it only after a delay
    ///         (`proposeRiskTransferBps`).
    function riskTransferBps() external view returns (uint16);

    /// @notice A change of `riskTransferBps` that is waiting for its delay. `applicableAt == 0`
    ///         when there is none.
    function pendingRiskTransferBps() external view returns (uint16 newBps, uint64 applicableAt);

    /// @notice Whether the Senior tranche takes capital. False for ever in a pool with no Senior
    ///         vault. In a pool created with a Senior vault it is true from creation, or
    ///         becomes true once, when the owner opens the tranche (`proposeSeniorOpening`),
    ///         and never becomes false again.
    /// @dev While it is false the pool is a single-tranche pool: `IPoolCore.trancheCapital(SENIOR)` and
    ///      the Senior vault's `totalSupply()` are zero, a deposit into the Senior vault and a
    ///      request to switch to Senior revert (`IPoolCore.TrancheNotConfigured(SENIOR)` with no Senior
    ///      vault, `IPoolCore.TrancheNotOpen(SENIOR)` otherwise), and the Junior holders bear every loss
    ///      and receive all interest (invariant WTF-10).
    function seniorOpen() external view returns (bool);

    /// @notice When the pending proposal to open the Senior tranche can be applied. 0 when
    ///         there is none.
    function pendingSeniorOpening() external view returns (uint64 applicableAt);

    /// @notice Share of positive idle yield taken as a performance fee, in bps.
    function idlePerformanceFeeBps() external view returns (uint16);

    /// @notice Cash the pool tries to keep outside the idle vault.
    /// @dev `IPoolCore.rebalanceIdle` parks only free cash above this figure. With
    ///      `type(uint256).max` nothing is ever parked and all cash stays on PoolCore: the value
    ///      for a pool with no idle strategy, whose idle vault is a cash vault that then stays
    ///      empty.
    function cashBufferTarget() external view returns (uint256);

    // ------------------------------------------------------------------
    // Owner configuration (plan section 10)
    // ------------------------------------------------------------------

    /// @notice Sets the rate model credit modules read. Owner only. Reverts `ZeroAddress` for
    ///         the zero address: a pool always has a rate model. A loan already priced keeps
    ///         its rate.
    function setRateModel(address newRateModel) external;

    /// @notice Sets the minimum Junior ratio. Owner only. Bounded below by `minJuniorRatioFloor`
    ///         and above by 10_000 (`ParameterOutOfBounds`).
    /// @dev The two directions are not treated alike, because they do not affect the same people.
    ///      - `newBps` at or below the current value applies at once, and drops a pending raise.
    ///        A lower minimum takes nothing from a borrower. For investors it is bounded by the
    ///        immutable `minJuniorRatioFloor`.
    ///      - `newBps` above the current value is only recorded. It can be applied with
    ///        `applyMinJuniorRatioBps` once `changeDelay` plus the queue's `noticePeriod` at the
    ///        time of this call have elapsed. A higher minimum lowers what borrowers can draw, so they
    ///        learn of it at least a notice period ahead (invariant NTC-24). A new proposal
    ///        replaces the pending one and starts the delay again.
    function setMinJuniorRatioBps(uint16 newBps) external;

    /// @notice Applies the pending raise of `minJuniorRatioBps`. Callable by anyone once its
    ///         delay has elapsed (`ChangeTimelocked` before, `NoPendingChange` if there is none).
    function applyMinJuniorRatioBps() external;

    /// @notice Proposes a new `riskTransferBps`. Owner only. Bounded by `maxRiskTransferBps`
    ///         (`ParameterOutOfBounds`).
    /// @dev Never applies at once, in either direction: a higher `k` takes interest from Senior
    ///      and a lower one takes it from Junior. The change can be applied with
    ///      `applyRiskTransferBps` once `changeDelay` plus the queue's `noticePeriod` at the time
    ///      of this call have elapsed, the delay of a new credit module: an investor has
    ///      `changeDelay` to see the proposal and give notice, and that notice matures before the
    ///      change applies. A new proposal replaces the pending one and starts the delay again;
    ///      proposing the current value drops the pending change.
    function proposeRiskTransferBps(uint16 newBps) external;

    /// @notice Applies the pending change of `riskTransferBps`. Callable by anyone once its delay
    ///         has elapsed (`ChangeTimelocked` before, `NoPendingChange` if there is none).
    function applyRiskTransferBps() external;

    /// @notice Proposes to open the Senior tranche of a pool that was created with a Senior
    ///         vault and has run as a single-tranche (Junior only) pool so far. Owner only.
    /// @dev Reverts `IPoolCore.TrancheNotConfigured(SENIOR)` in a pool with no Senior vault: such a pool
    ///      stays Junior only for good, which its investors can read from `IPoolCore.getTopology()` on
    ///      the day it is created. Does nothing when the tranche is already open.
    ///
    ///      Why a delay. Opening Senior changes what a Junior share is: Junior becomes the
    ///      first-loss cover of Senior capital, earns the premium `k` for it, is held by the
    ///      Junior minimum when it exits (`IPoolCore.settleRequest`), settles after Senior requests, and
    ///      pays Senior's loss back out of its interest (`IPoolCore.returnCapital`). So the opening can
    ///      be applied with `applySeniorOpening` only once `changeDelay` plus the queue's
    ///      `noticePeriod` at the time of this call have elapsed, the delay of a new credit
    ///      module: a Junior holder has `changeDelay` to see the proposal and give notice, and
    ///      that notice matures before the tranche opens. A new proposal restarts the delay.
    ///
    ///      `riskTransferBps` and `minJuniorRatioBps` are not part of the proposal. They have
    ///      no effect while there is no Senior capital and keep their own rules and delays;
    ///      an owner who wants other values at the opening proposes them in the same block.
    ///      The Senior vault's fees and deposit permissions are set on that vault.
    function proposeSeniorOpening() external;

    /// @notice Withdraws the pending proposal to open the Senior tranche. Owner only.
    ///         `NoPendingChange` if there is none.
    function cancelSeniorOpening() external;

    /// @notice Opens the Senior tranche. Callable by anyone once the delay of the proposal has
    ///         elapsed (`ChangeTimelocked` before, `NoPendingChange` if there is none).
    /// @dev Moves nothing: no balance, no capital account and no price changes in this call.
    ///      From the next call on the Senior vault takes deposits and Junior holders can
    ///      request a switch to Senior. A tranche that is open never closes.
    function applySeniorOpening() external;

    /// @notice Sets the idle performance fee. Owner only. Bounded by `maxFeeBps`.
    function setIdlePerformanceFeeBps(uint16 newBps) external;

    /// @notice Sets the cash buffer target. Owner only.
    function setCashBufferTarget(uint256 newTarget) external;

    /// @notice Sets the admin fee recipient. Owner only. Non-zero.
    function setAdminFeeRecipient(address newRecipient) external;

    /// @notice Sets the pool's insurer. Owner only, as V2.2. Zero means the pool has no insurance.
    function setInsurer(address newInsurer) external;
}
