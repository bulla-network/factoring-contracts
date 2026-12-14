// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IV3Errors} from "./IV3Errors.sol";
import {IPayeeSource} from "./IFeeEscrow.sol";
import {Tranche} from "./V3Types.sol";

/// @title IPoolCore
/// @notice Custody and accounting core of a V3 pool: holds the underlying asset, the idle-vault
///         position, the tranche capital accounts, the drawn-capital ledger and the ring-fenced
///         redemption claims. Runs the Senior / Junior waterfall. Invariants: docs/v3/invariants.md.
/// @dev One PoolCore per pool, deployed as an EIP-1167 clone. Outside callers reach it only through
///      a TrancheVault, the redemption queue or a credit module, apart from the views, the keeper
///      entrypoints and the owner / DAO setters.
///
///      Accounting never reads a token balance: tranche capital changes only through the functions
///      below, so a direct token transfer to PoolCore cannot move a share price (invariant SOL-4).
///
///      A pool either accumulates realized interest into tranche capital (`rewardDistributor ==
///      address(0)`) or sends it to its reward distributor. There is no mode flag: the wiring is the
///      mode, so a different payout scheme is a different distributor behind the same call.
///
///      `PROVISIONAL(Gn)` marks a point where the plan is silent or two sections disagree and this
///      interface picked one reading. The reading and its reason are stated at the tag. CI lists
///      every open tag on each pull request (docs/v3/tools/provisional.ts).
interface IPoolCore is IV3Errors, IPayeeSource {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice Every module address wired to this pool (plan section 11.2).
    /// @param asset Underlying principal token.
    /// @param seniorVault Senior TrancheVault, or zero for a pool that can never have a Senior
    ///        tranche. A pool created with one may open it later (`seniorOpen`).
    /// @param juniorVault Junior TrancheVault. Never zero: a single-tranche pool is Junior only.
    /// @param queue Redemption queue. Never zero.
    /// @param rewardDistributor Reward distributor, or zero when realized interest accumulates into
    ///        tranche capital.
    /// @param idleVault ERC-4626 idle vault. Never zero: a pool that keeps its idle capital as
    ///        cash names an empty idle vault (`setIdleVault`).
    /// @param feeEscrow The pool's `IFeeEscrow`: holds fees and insurance premiums until their
    ///        payees claim them. Never zero. PoolCore and the credit modules credit it.
    /// @param creditModules Every registered credit module that is not RETIRED, in registration order.
    /// @param rateModel Borrow-rate model. Never zero: every pool has one. One pointer for the
    ///        pool, stored here and set by the owner; every credit module reads it and clamps
    ///        what it returns to its own immutable bounds.
    struct Topology {
        address asset;
        address seniorVault;
        address juniorVault;
        address queue;
        address rewardDistributor;
        address idleVault;
        address feeEscrow;
        address[] creditModules;
        address rateModel;
    }

    /// @notice Values fixed at clone initialization (plan section 10, "Strictly Immutable").
    /// @param maxNoticePeriod Upper bound of the queue's `noticePeriod`, in seconds.
    /// @param maxFeeBps Upper bound of every bps fee of this pool (entry, exit, idle performance).
    /// @param minJuniorRatioFloor Lower bound of `minJuniorRatioBps`.
    /// @param maxRiskTransferBps Upper bound of `riskTransferBps`, the plan's `k`. It has no
    ///        effect while the pool has no Senior capital. It caps what the owner can ever move from Senior's interest to
    ///        Junior.
    /// @param recoveryStartBps Part of a credit loss, in bps, that the deposit price counts as
    ///        coming back when the loss is booked (`expectedRecovery`). At most 10_000. 0
    ///        switches the figure off: the deposit price then counts no loss as coming back,
    ///        as in V2.2.
    /// @param recoveryHalfLife Time, in seconds, over which the amount still counted halves
    ///        (`expectedRecovery`). Above 0 when `recoveryStartBps` is above 0.
    /// @dev Initialization reverts `ParameterOutOfBounds` when `recoveryStartBps` is above
    ///      10_000, or is above 0 with `recoveryHalfLife` 0. The last two values are settings,
    ///      not bounds: like the bounds, nobody can change them after initialization, the
    ///      owner and the DAO included.
    struct ImmutableBounds {
        uint64 maxNoticePeriod;
        uint16 maxFeeBps;
        uint16 minJuniorRatioFloor;
        uint16 maxRiskTransferBps;
        uint16 recoveryStartBps;
        uint64 recoveryHalfLife;
    }

    /// @notice Lifecycle of a credit module on this PoolCore (plan section 10).
    /// @dev NONE -> PENDING (proposed, timelocked) -> ACTIVE <-> PAUSED, and PENDING or PAUSED ->
    ///      RETIRED. Only an ACTIVE module can draw. `returnCapital` and `recoverLoss` work for an
    ///      ACTIVE, a PAUSED and a RETIRED module alike, so money on its way back is never
    ///      refused. RETIRED is final and requires that the module has no drawn capital. PoolCore
    ///      no longer calls or reads a RETIRED module.
    enum CreditModuleStatus {
        NONE,
        PENDING,
        ACTIVE,
        PAUSED,
        RETIRED
    }

    /// @notice Why capital of a tranche changed; carried by `TrancheCapitalChanged`.
    enum CapitalChangeReason {
        DEPOSIT,
        REDEMPTION_SETTLED,
        INTEREST,
        IDLE_YIELD,
        LOSS,
        RECOVERY,
        TRANCHE_SWITCH,
        DEMAND_COVER
    }

    /// @notice A funding demand: capital a credit module is waiting for because the pool cannot
    ///         give it yet, kept on chain so that anyone can read it and a deposit can fill it
    ///         ("Funding demands", `postDemand`).
    /// @param module The credit module that posted it, and that a fill calls.
    /// @param amount The most the module draws when the demand is filled, in assets.
    /// @param maxCoverBps The most the borrower pays of a filler's entry cost, in bps of that
    ///        cost. 0 to 10_000. 0: the borrower pays no cover, whatever `coverRamp`; the
    ///        demand is filled in its turn all the same and pays its fill fee only.
    /// @param postedAt Timestamp of `postDemand`.
    /// @param coverRamp Seconds over which the cover rises from 0 to `maxCoverBps`. 0: no
    ///        ramp, the cover is `maxCoverBps` from the start. It does not mean no cover:
    ///        that is `maxCoverBps` 0.
    /// @param expiry Timestamp from which the demand is no longer filled.
    /// @param fillGas Gas PoolCore gives the module's `previewFillDemand`, and then its
    ///        `fillDemand`: the module's rough cost of one funding, which is what the pool's
    ///        `demandGasBudget` is counted in.
    /// @param fillFee The pool's `demandFillFee` when the demand was posted, in assets: what
    ///        the borrower pays whoever's call fills the demand.
    struct Demand {
        address module;
        uint256 amount;
        uint16 maxCoverBps;
        uint64 postedAt;
        uint32 coverRamp;
        uint64 expiry;
        uint32 fillGas;
        uint256 fillFee;
    }

    /// @notice Why a demand left the queue without being filled; carried by `DemandRemoved`.
    /// @dev `WOULD_FAIL`: its module answered that the funding would fail
    ///      (`ICreditModule.previewFillDemand`), and no fill was attempted. `FILL_FAILED`: its
    ///      module answered that the funding would go through and the fill failed, in
    ///      `processDemands`; in a deposit or a switch such a fill reverts the call instead.
    enum DemandRemoval {
        CANCELLED,
        EXPIRED,
        MODULE_NOT_ACTIVE,
        FILL_FAILED,
        REMOVED_BY_OWNER,
        WOULD_FAIL
    }

    // ------------------------------------------------------------------
    // Errors (generic errors: IV3Errors)
    // ------------------------------------------------------------------

    /// @notice The pool cannot commit `requested` assets to a draw now.
    /// @param requested Assets the draw needed.
    /// @param available Liquid assets minus the amount reserved for redemption requests that have
    ///        matured and are not settled yet.
    /// @param nextMaturityDay Earliest day (unix timestamp / 1 days) holding an unsettled redemption
    ///        request, or 0 if the queue is empty.
    error InsufficientLiquidity(uint256 requested, uint256 available, uint256 nextMaturityDay);

    /// @notice The draw would leave Junior first-loss cover below the pool minimum.
    /// @param currentBps `juniorCapital * 10_000 / drawnCapital` as it would be after the draw.
    /// @param minBps The pool's `minJuniorRatioBps`.
    error SubordinationBreached(uint256 currentBps, uint256 minBps);

    /// @notice The credit module is not in a status that allows the call.
    error CreditModuleNotActive(address module, CreditModuleStatus status);

    /// @notice The credit module's activation timelock has not elapsed.
    error CreditModuleTimelocked(address module, uint64 activatableAt, uint64 nowTs);

    /// @notice The address is not a clone of a DAO-allowlisted implementation (or, for an idle vault,
    ///         not a DAO-allowlisted vault).
    error NotAllowlisted(address implementation);

    /// @notice A credit module tried to close more capital than it has drawn, or to be retired
    ///         while it still has drawn capital.
    error ExceedsDrawnCapital(address module, uint256 amount, uint256 drawn);

    /// @notice A credit module tried to return more principal than the drawn capital it closes.
    error ReturnExceedsClosed(uint256 principalReturned, uint256 drawnClosed);

    /// @notice Interest must be paid in `interestToken()`: the pool asset when the pool has no reward
    ///         distributor, otherwise the distributor's interest token.
    error InterestTokenMismatch(address expected, address actual);

    /// @notice The idle vault still holds a position, so it cannot be replaced.
    error IdleVaultNotEmpty(address idleVault, uint256 remainingShares);

    /// @notice The proposed idle vault's `asset()` is not the pool asset.
    error IdleVaultAssetMismatch(address idleVault, address expected, address actual);

    /// @notice The tranche has shares outstanding and no value at the deposit price (no capital,
    ///         no accrued interest and no expected recovery), so a deposit or a switch into it
    ///         cannot be priced (`unrecoveredLoss`, "Two prices").
    error TrancheHasNoValue(Tranche tranche);

    /// @notice A credit module tried to draw outside a fill while a funding demand is open.
    ///         The demands asked first: post a demand, or wait until the queue is empty.
    /// @param oldestDemandId The demand at the head of the queue.
    error DemandsOpen(uint256 oldestDemandId);

    /// @notice `demandId` is not an open funding demand.
    error DemandNotOpen(uint256 demandId);

    /// @notice Inside the fill of demand `demandId`, its module tried to draw more than the
    ///         demand's `amount` in total.
    error DrawExceedsDemand(uint256 demandId, uint256 drawn, uint256 amount);

    /// @notice The call has less gas left than the module of demand `demandId` must be given,
    ///         to answer for the fill or to make it. Send more gas: a module is never asked,
    ///         a fill never attempted and a demand never removed for lack of gas.
    error InsufficientGasForFill(uint256 demandId, uint256 fillGas, uint256 gasLeft);

    /// @notice The pool has no vault for this tranche. Only SENIOR can be missing.
    error TrancheNotConfigured(Tranche tranche);

    /// @notice The pool has a vault for this tranche, but the tranche has not been opened
    ///         (`seniorOpen`). Only SENIOR can be in that state.
    error TrancheNotOpen(Tranche tranche);

    // ------------------------------------------------------------------
    // Events (indexed by the subgraph)
    // ------------------------------------------------------------------

    /// @notice Emitted once, at clone initialization. `seniorVault` is zero for a pool that can
    ///         never have a Senior tranche; `seniorOpen` tells whether the Senior tranche is
    ///         open from creation.
    event PoolCoreInitialized(
        address indexed asset,
        address indexed seniorVault,
        address indexed juniorVault,
        address queue,
        address rewardDistributor,
        address feeEscrow,
        ImmutableBounds bounds,
        bool seniorOpen
    );

    /// @notice Emitted on every change of a tranche's capital, whatever the cause. `capitalAfter`
    ///         with the vault's `totalSupply` gives the realized share price after the change.
    event TrancheCapitalChanged(
        Tranche indexed tranche, CapitalChangeReason indexed reason, int256 delta, uint256 capitalAfter
    );

    /// @notice A credit module drew principal.
    event CapitalDrawn(address indexed module, uint256 principal, uint256 expectedMaturity);

    /// @notice A credit module closed drawn capital and paid in realized interest.
    /// @param drawnClosed Drawn capital closed by the call.
    /// @param principalReturned Part of `drawnClosed` that came back. The rest is a loss, reported
    ///        by `LossRealized` in the same call.
    /// @param seniorInterest Part of `realizedInterest` allocated to Senior by the waterfall.
    /// @param juniorInterest Part Junior receives: its part by the waterfall, less what the call
    ///        redirected to Senior (`SeniorLossRestoredFromJunior`). `seniorInterest +
    ///        juniorInterest` plus the amount redirected `== realizedInterest`.
    event CapitalReturned(
        address indexed module,
        uint256 drawnClosed,
        uint256 principalReturned,
        address indexed interestToken,
        uint256 realizedInterest,
        uint256 seniorInterest,
        uint256 juniorInterest
    );

    /// @notice A `returnCapital` call closed more drawn capital than it returned.
    ///         `principalLoss == drawnClosed - principalReturned`, and
    ///         `juniorLoss + seniorLoss == principalLoss`.
    event LossRealized(address indexed module, uint256 principalLoss, uint256 juniorLoss, uint256 seniorLoss);

    /// @notice A credit module paid in recovery proceeds.
    ///         `seniorRestored + juniorRestored + surplus == recoveredAssets`.
    event LossRecovered(
        address indexed module, uint256 recoveredAssets, uint256 seniorRestored, uint256 juniorRestored, uint256 surplus
    );

    /// @notice Junior's part of an interest payment or of idle yield went to Senior, because
    ///         Senior has an unrecovered loss (`returnCapital`, "Senior's loss before Junior's
    ///         interest"). Emitted by `returnCapital` and `harvestIdleYield`, only when
    ///         `redirected > 0`.
    /// @param redirected What Junior would have received and Senior received instead, in the
    ///        token it was paid in.
    /// @param restored Part of `redirected` counted against `unrecoveredLoss(SENIOR)`: all of
    ///        it when it was paid in `asset()`, zero otherwise.
    /// @param unrecoveredLossAfter `unrecoveredLoss(SENIOR)` after the call.
    event SeniorLossRestoredFromJunior(uint256 redirected, uint256 restored, uint256 unrecoveredLossAfter);

    /// @notice Shares the vault held for a redemption request were burned and their value, less
    ///         the exit fee, moved into the request's pull claim.
    /// @param sharesBurned Shares burned. Every settled share is burned.
    /// @param assets Assets added to the request's pull claim, net of the exit fee.
    /// @param feeAssets Exit fee, credited to the fee escrow; 0 when `exitFeeBps == 0`. Tranche
    ///        capital fell by `assets + feeAssets`.
    event RedemptionSettled(
        uint256 indexed requestId,
        Tranche indexed tranche,
        address indexed owner,
        uint256 sharesBurned,
        uint256 assets,
        uint256 feeAssets
    );

    /// @notice A tranche entry fee (`isExit == false`) or exit fee (`isExit == true`) was credited
    ///         to the fee escrow.
    /// @param feeAssets The whole fee, in assets.
    /// @param protocolFeeAssets Part of `feeAssets` credited to `Payees.PROTOCOL_FEE`; the rest
    ///        was credited to `Payees.ADMIN_FEE`.
    event TrancheFeeCharged(
        Tranche indexed tranche, bool indexed isExit, uint256 feeAssets, uint256 protocolFeeAssets
    );

    /// @notice An investor's position moved from tranche `from` to the other tranche. No asset
    ///         moved and no fee was charged (`switchTranche`).
    /// @param from The tranche left: SENIOR for the immediate switch, JUNIOR for a switch request
    ///        that settled.
    /// @param account The investor whose shares of `from` were burned.
    /// @param receiver Account the shares of the other tranche were minted to.
    /// @param requestId The switch request that settled, or 0 for the immediate switch.
    /// @param sharesBurned Shares of `from` burned.
    /// @param capitalMoved Realized value of those shares: capital of `from` fell by it and
    ///        capital of the other tranche rose by it.
    /// @param accruedMoved Accrued, unrealized interest that followed the capital to the other
    ///        tranche and was counted in the shares minted.
    /// @param sharesMinted Shares of the other tranche minted to `receiver`.
    event TrancheSwitched(
        Tranche indexed from,
        address indexed account,
        address indexed receiver,
        uint256 requestId,
        uint256 sharesBurned,
        uint256 capitalMoved,
        uint256 accruedMoved,
        uint256 sharesMinted
    );

    /// @notice A matured request to switch from Junior to Senior could not settle and was
    ///         cancelled: its unsettled Junior shares went back to their owner (`settleSwitch`).
    /// @param requestId The switch request.
    /// @param controller The request's controller, who would have received the Senior shares.
    /// @param sharesReturned Junior shares returned to the request's owner.
    /// @param reason Why: the `ComplianceReasons` code the Senior vault's deposit permissions
    ///        returned for `controller`, unchanged.
    event SwitchRequestCancelled(
        uint256 indexed requestId, address indexed controller, uint256 sharesReturned, uint8 reason
    );

    /// @notice A pull claim was paid out, in whole or in part.
    event ClaimPaid(uint256 indexed requestId, address indexed receiver, uint256 assets);

    /// @notice A credit module posted a funding demand (`postDemand`).
    event DemandPosted(
        uint256 indexed demandId,
        address indexed module,
        uint256 amount,
        uint16 maxCoverBps,
        uint32 coverRamp,
        uint64 expiry,
        uint256 fillFee
    );

    /// @notice A funding demand was filled: its module drew `drawn` and funded its borrower.
    /// @param receiver Account the cover shares were minted to: the receiver of the deposit
    ///        or of the switch to Junior that made the fill possible. Zero when the fill gave
    ///        no cover.
    /// @param tranche Tranche of those shares. Meaningless when `receiver` is zero.
    /// @param drawn Assets the module drew.
    /// @param coveredAssets Part of the deposit, or of the capital switched, the demand needed.
    /// @param cover Assets the borrower paid towards the entry cost of `coveredAssets`; the
    ///        tranche's capital rose by it.
    /// @param coverShares Shares minted for `cover`.
    /// @param filler Account whose call filled the demand: the caller of the vault's `deposit`
    ///        or `switchToJunior`, or of `processDemands`.
    /// @param fillFee Assets paid to `filler`.
    event DemandFilled(
        uint256 indexed demandId,
        address indexed module,
        address indexed receiver,
        Tranche tranche,
        uint256 drawn,
        uint256 coveredAssets,
        uint256 cover,
        uint256 coverShares,
        address filler,
        uint256 fillFee
    );

    /// @notice A funding demand left the queue without being filled.
    event DemandRemoved(uint256 indexed demandId, address indexed module, DemandRemoval reason);

    event CreditModuleProposed(address indexed module, uint64 activatableAt);
    event CreditModuleStatusChanged(address indexed module, CreditModuleStatus status);
    event IdleVaultChanged(address indexed oldIdleVault, address indexed newIdleVault);
    event CashBufferTargetChanged(uint256 oldTarget, uint256 newTarget);

    /// @notice Cash was parked in (`assetsIn`) or pulled from (`assetsOut`) the idle vault.
    event IdleRebalanced(uint256 assetsIn, uint256 assetsOut, uint256 idleAssetsBooked);

    /// @notice Idle-vault yield (or loss) since the last harvest was booked.
    /// @param grossYield Change in the idle position's value; negative on a loss.
    /// @param feeAssets Performance fee, in assets, taken from a positive `grossYield` and credited
    ///        to the fee escrow.
    /// @param protocolFeeAssets Part of `feeAssets` credited to `Payees.PROTOCOL_FEE`.
    event IdleYieldHarvested(
        int256 grossYield, uint256 feeAssets, uint256 protocolFeeAssets, uint256 idleAssetsBooked
    );

    event RateModelChanged(address indexed oldRateModel, address indexed newRateModel);
    event MinJuniorRatioBpsChanged(uint16 oldBps, uint16 newBps);
    event RiskTransferBpsChanged(uint16 oldBps, uint16 newBps);

    /// @notice The owner proposed a raise of `minJuniorRatioBps` to `newBps`, applicable from
    ///         `applicableAt`. `applicableAt == 0` means the pending raise was dropped.
    event MinJuniorRatioBpsRaiseProposed(uint16 newBps, uint64 applicableAt);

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
    event DemandFillFeeChanged(uint256 oldFee, uint256 newFee);
    event MaxDemandLifetimeChanged(uint64 oldLifetime, uint64 newLifetime);
    event DemandGasBudgetChanged(uint256 oldBudget, uint256 newBudget);

    // ------------------------------------------------------------------
    // Discovery and configuration views
    // ------------------------------------------------------------------

    /// @notice All wired module addresses in one call (plan section 11.2).
    function getTopology() external view returns (Topology memory);

    /// @notice The underlying principal token. Immutable.
    function asset() external view returns (address);

    /// @notice Token realized interest is paid in: `asset()` when the pool has no reward distributor,
    ///         otherwise the distributor's `interestToken()`. Immutable.
    function interestToken() external view returns (address);

    /// @notice The vault of `tranche`. Never zero for JUNIOR; zero for SENIOR in a pool that can
    ///         never have a Senior tranche. Immutable.
    function trancheVault(Tranche tranche) external view returns (address);

    /// @notice Whether the Senior tranche takes capital. False for ever in a pool with no Senior
    ///         vault. In a pool created with a Senior vault it is true from creation, or
    ///         becomes true once, when the owner opens the tranche (`proposeSeniorOpening`),
    ///         and never becomes false again.
    /// @dev While it is false the pool is a single-tranche pool: `trancheCapital(SENIOR)` and
    ///      the Senior vault's `totalSupply()` are zero, a deposit into the Senior vault and a
    ///      request to switch to Senior revert (`TrancheNotConfigured(SENIOR)` with no Senior
    ///      vault, `TrancheNotOpen(SENIOR)` otherwise), and the Junior holders bear every loss
    ///      and receive all interest (invariant WTF-10).
    function seniorOpen() external view returns (bool);

    /// @notice When the pending proposal to open the Senior tranche can be applied. 0 when
    ///         there is none.
    function pendingSeniorOpening() external view returns (uint64 applicableAt);

    /// @notice The values fixed at initialization: the safety bounds and the two recovery
    ///         settings (`expectedRecovery`).
    function immutableBounds() external view returns (ImmutableBounds memory);

    /// @notice Pool owner. Every V3 module of the pool authorizes "owner" calls against this address.
    /// @dev Same semantics as OpenZeppelin `Ownable` in V2.2, including `transferOwnership` and
    ///      `renounceOwnership`, which the implementation exposes. The owner is stored once per
    ///      pool, here. The Bulla DAO is not stored on a pool: every module authorizes "DAO" calls
    ///      against `IProtocolRegistry.bullaDao()`, read from `registry()` at the moment of the call.
    function owner() external view returns (address);

    /// @notice Recipient of admin-side fees: the payee of the pool role `Payees.ADMIN_FEE` in the
    ///         fee escrow (its part of the tranche entry and exit fees and of the idle performance
    ///         fee, credited by PoolCore; admin fees and spread gains, credited by credit modules).
    ///         Owner-editable; a new recipient also receives what the previous one had not claimed.
    function adminFeeRecipient() external view returns (address);

    /// @notice The pool's insurer, or zero when the pool has no insurance. Payee of the pool role
    ///         `Payees.INSURER` in the fee escrow, and the only address a credit module lets impair.
    /// @dev PoolCore stores who the insurer is and nothing else about insurance. Whether a credit
    ///      module charges a premium, at what rate, what the insurer pays on an impairment and how
    ///      it shares in recoveries are settings of that module; a module that offers no insurance
    ///      has none of them and never reads this. Owner-editable; a new insurer also receives what
    ///      the previous one had not claimed. While it is zero, a balance of `Payees.INSURER` stays
    ///      in the escrow.
    function insurer() external view returns (address);

    /// @notice The pool's fee escrow. Immutable. For it, PoolCore answers `payeeOf` with the
    ///         registry's `protocolFeeRecipient()`, read in that call, for `Payees.PROTOCOL_FEE`,
    ///         with `adminFeeRecipient()` for `Payees.ADMIN_FEE`, with `insurer()` for
    ///         `Payees.INSURER`, and with zero for every other role.
    function feeEscrow() external view returns (address);

    /// @notice The protocol registry (`IProtocolRegistry`). Immutable.
    /// @dev Holds what is the same for every pool and is stored on none: the Bulla DAO address,
    ///      the protocol fee recipient, the protocol's share of the tranche fees and of the idle
    ///      performance fee, and the DAO's allowlists of credit module implementations and idle
    ///      vaults. PoolCore and the other modules of the pool read a
    ///      value in the call that uses it. A fee share above
    ///      `ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS` is applied as that cap.
    function registry() external view returns (address);

    /// @notice Display name of the pool, set at initialization.
    function poolName() external view returns (string memory);

    /// @notice Block timestamp of initialization.
    function creationTimestamp() external view returns (uint256);

    // ------------------------------------------------------------------
    // Accounting views
    // ------------------------------------------------------------------

    /// @notice Realized capital of `tranche`, in assets: deposits plus realized gains, minus settled
    ///         redemptions and realized losses. A settlement, and the vault's `quoteRedeem`, price
    ///         against this figure.
    function trancheCapital(Tranche tranche) external view returns (uint256);

    /// @notice The tranche's share of interest accrued but not yet realized across all credit
    ///         modules that are not RETIRED, in assets. Always 0 in a pool with a reward
    ///         distributor. `previewDeposit` and `previewMint` price against `trancheCapital +
    ///         trancheAccruedProfits + expectedRecovery` (`unrecoveredLoss`, "Two prices").
    /// @dev The share is by the waterfall split alone. The rule that sends Junior's part to
    ///      Senior while Senior has an unrecovered loss (`returnCapital`, "Senior's loss before
    ///      Junior's interest") is not applied here: what it pays back comes off Senior's
    ///      `expectedRecovery` first, so it moves Senior's deposit price only by what it pays
    ///      back beyond that figure. The same holds for `trancheAccruedInterest`.
    function trancheAccruedProfits(Tranche tranche) external view returns (uint256);

    /// @notice The tranche's share of interest accrued but not yet realized across all credit
    ///         modules that are not RETIRED, in assets, whether or not the pool has a reward
    ///         distributor. Without one it equals `trancheAccruedProfits`.
    /// @dev With a distributor the deposit price leaves this figure out. It is then what the
    ///      distributor holds a new holder's rewards back by (`IRewardDistributor`, invariant
    ///      RWD-12), and in both kinds of pool it is what the cover of a funding demand is
    ///      measured on (`postDemand`, "The cover").
    function trancheAccruedInterest(Tranche tranche) external view returns (uint256);

    /// @notice Capital `tranche` lost and has not got back: credit losses (`returnCapital`) and
    ///         losses of the idle vault (`harvestIdleYield`).
    /// @dev `recoverLoss` restores it, Senior's first. Senior's is also paid back out of
    ///      Junior's interest (`returnCapital`, "Senior's loss before Junior's interest").
    ///      Junior's is restored by `recoverLoss` only.
    ///
    ///      Two prices. A tranche is left at the realized share price and entered at the
    ///      deposit price:
    ///        realized share price = trancheCapital / totalSupply
    ///        deposit price        = (trancheCapital + trancheAccruedProfits + expectedRecovery)
    ///                               / totalSupply
    ///      The first counts no loss as coming back. The second counts the part of the
    ///      unrecovered loss the pool still expects back (`expectedRecovery`): a share of each
    ///      credit loss that is fixed when the pool is created and fades with the age of the
    ///      loss. An exit therefore takes nothing from the holders who stay: an investor who
    ///      leaves leaves its part of later recoveries to them. One who enters pays for its
    ///      part of them at what the pool counts them to be worth: the holders who stay gain
    ///      when less comes back than was counted, and share the difference with the entrant
    ///      when more does. The deposit price is the pool's fixed estimate, not a measurement:
    ///      shares change hands between permitted holders at the price they agree, and a
    ///      borrower can pay part of the difference between the two prices to bring a deposit
    ///      in (`postDemand`, "The cover").
    ///
    ///      The pool never needs to know who held a share when a loss was booked. A loss, the
    ///      right to its recovery and what Junior's interest owes Senior belong to the tranche:
    ///      every share of a tranche carries the same rights at all times, and a loss never
    ///      closes the pool or cancels a share. A tranche with no shares mints one share per
    ///      unit of value. A deposit or a switch into a tranche that has shares and whose
    ///      deposit price is zero reverts `TrancheHasNoValue`.
    function unrecoveredLoss(Tranche tranche) external view returns (uint256);

    /// @notice The part of `unrecoveredLoss(tranche)` that the deposit price counts as coming
    ///         back, in assets. Never above `unrecoveredLoss(tranche)`. Always 0 when
    ///         `recoveryStartBps` is 0.
    /// @dev It stands for the chance that an impaired receivable is still paid, which falls
    ///      with the time since the loss. Two values fixed at initialization set it
    ///      (`immutableBounds`): `recoveryStartBps`, the chance when a loss is booked, and
    ///      `recoveryHalfLife`, the time over which it halves. PoolCore knows neither the
    ///      receivable behind a loss nor its age, so both apply to every credit loss of the
    ///      pool alike.
    ///
    ///      - A loss booked. When a credit loss raises `unrecoveredLoss(tranche)` by `x`
    ///        (`returnCapital`), the figure rises by `x * recoveryStartBps / 10_000`, rounded
    ///        down. A loss of the idle vault adds nothing: no debtor owes it.
    ///      - Money back. Whenever `unrecoveredLoss(tranche)` falls by `x` (a restoration by
    ///        `recoverLoss`; for Senior also what Junior's interest and idle yield pay back),
    ///        the figure falls by `x`, down to zero: what comes back is taken off what was
    ///        expected first. Where the money is added to tranche capital, a restoration
    ///        within the figure therefore raises the realized share price and leaves the
    ///        deposit price where it was; only the part beyond the figure raises the deposit
    ///        price.
    ///      - The fade. Let `H = recoveryHalfLife`, and for a time `t` let `n(t)` be the whole
    ///        periods of `H` seconds elapsed since `creationTimestamp()` and `r(t)` the
    ///        seconds elapsed since the last of them (`0 <= r(t) < H`). A figure `p` at time
    ///        `a` is, at a later time `b` with no loss booked and nothing restored between,
    ///          p * (2 * H - r(b)) / ((2 * H - r(a)) * 2^(n(b) - n(a)))
    ///        rounded down. It never rises with time, halves over any `H` seconds, and falls
    ///        in a straight line between two of the pool's period marks. PoolCore fixes the
    ///        figure, rounded down, each time a loss is booked or an amount restored, and the
    ///        fade runs on from there: the figure at any time follows from the losses booked,
    ///        the amounts restored and their times alone, whoever called and however often.
    ///        Every loss fades on the pool's one clock, so the pool keeps one figure per
    ///        tranche and no record per loss, per share or per holder.
    ///
    ///      With `recoveryStartBps` 0 a tranche that a loss has emptied and that still has
    ///      shares cannot take a deposit (`TrancheHasNoValue`). With a value above 0 it can,
    ///      at a price that falls as the figure fades, until the figure rounds down to zero.
    ///
    ///      Reference values. The Commercial Collection Agencies of America publish the
    ///      chance that a commercial debt is collected in full by its age past the due date:
    ///      95.1% at the due date, 88.7% at 30 days, 80.4% at 60 days, 68.9% at 90 days,
    ///      51.3% at 6 months, 21.4% at 1 year, 8.9% at 2 years. A `recoveryHalfLife` of 180
    ///      days follows that table to within a few points, with `recoveryStartBps` the
    ///      table's value at the age at which the pool's credit modules book a loss: 8_000
    ///      where a receivable is impaired 60 days after its due date.
    function expectedRecovery(Tranche tranche) external view returns (uint256);

    /// @notice Assets all credit modules have drawn from PoolCore and not yet returned or written
    ///         off. The Junior minimum and the loss limit are measured against this figure.
    /// @dev "Drawn" is what left PoolCore for a module, not what reached a borrower: a module may
    ///      hold part of it back (the invoice module withholds fees), and reports that split itself.
    function drawnCapital() external view returns (uint256);

    /// @notice Assets one credit module has drawn and not yet returned or written off.
    function drawnCapitalOf(address module) external view returns (uint256);

    /// @notice Assets owed to one redemption request for its settled shares and not claimed yet.
    ///         Ring-fenced: excluded from tranche capital and from `availableLiquidity`.
    function pendingClaims(uint256 requestId) external view returns (uint256);

    /// @notice Sum of `pendingClaims` over all requests.
    function totalPendingClaims() external view returns (uint256);

    /// @notice Book value of the idle-vault position: assets parked minus assets pulled, plus
    ///         harvested yield, minus harvested losses.
    function idleAssetsBooked() external view returns (uint256);

    /// @notice Assets the pool can pay out now: cash net of `totalPendingClaims`, plus what the idle
    ///         vault lets PoolCore withdraw now (`idleVault.maxWithdraw`).
    function availableLiquidity() external view returns (uint256);

    /// @notice Lower bound on tranche capital that will still be in the pool at `targetTimestamp`:
    ///         total tranche capital minus the current value of every redemption request maturing on
    ///         or before `targetTimestamp` (plan section 4.3). A request to switch tranche is not
    ///         counted: it takes no capital out of the pool.
    /// @dev A request submitted from now on cannot mature before the queue's `noticeHorizon()`,
    ///      so for `targetTimestamp < noticeHorizon()` the figure can only be raised by later calls
    ///      (cancellations), never lowered by new requests. The comparison is strict: a request
    ///      made now may mature exactly at the horizon. Losses can still lower it.
    function projectedAvailableCapital(uint64 targetTimestamp) external view returns (uint256);

    /// @notice Lower bound on what the credit modules together can still draw and have
    ///         outstanding at `targetTimestamp`, in assets. It is the smaller of two figures,
    ///         floored at zero:
    ///         - capital: `projectedAvailableCapital(targetTimestamp) - drawnCapital()`;
    ///         - Junior cover: `juniorCapitalAt * 10_000 / minJuniorRatioAt - drawnCapital()`,
    ///           where `juniorCapitalAt` is Junior capital minus the current value of every
    ///           Junior request, to redeem or to switch to Senior, maturing on or before
    ///           `targetTimestamp`, and
    ///           `minJuniorRatioAt` is `minJuniorRatioBps`, or the pending raise when it is
    ///           applicable on or before `targetTimestamp`. No limit when `minJuniorRatioAt` is 0.
    /// @dev What a borrower can rely on (invariant NTC-24): for a `targetTimestamp` before the
    ///      queue's `noticeHorizon()`, nothing lowers this figure except a draw and a loss. An
    ///      investor who wants out, a transfer of shares, a switch of tranche and every change
    ///      the owner can make take effect at the horizon or later. A borrower who reads the
    ///      figure today for a date inside the horizon knows what the pool can still lend it by
    ///      then, short of a loss.
    ///
    ///      Two limits. It is a figure about capital, not about cash: it says the capital stays
    ///      in the pool, not that the idle vault will let PoolCore withdraw it on that day
    ///      (`availableLiquidity`). And a draw is still subject to the liquidity check of
    ///      `drawCapital`, which holds cash back for the requests that have already matured.
    function projectedDrawCapacity(uint64 targetTimestamp) external view returns (uint256);

    /// @notice The open funding demand `demandId`, as posted. All zero for an id that is not
    ///         open: never posted, filled or removed.
    function demand(uint256 demandId) external view returns (Demand memory);

    /// @notice Id of the oldest open funding demand, the next one to be filled, or 0 when none
    ///         is open.
    function oldestDemand() external view returns (uint256 demandId);

    /// @notice Number of open funding demands and the sum of their `amount`: what borrowers are
    ///         waiting for beyond what the pool can lend now.
    function openDemand() external view returns (uint256 count, uint256 amount);

    /// @notice Share of a filler's entry cost the borrower of demand `demandId` pays now, in
    ///         bps: `maxCoverBps * min(now - postedAt, coverRamp) / coverRamp`, or `maxCoverBps`
    ///         when `coverRamp` is 0. Zero for a demand that is not open or has expired.
    function demandCoverBps(uint256 demandId) external view returns (uint256 coverBps);

    /// @notice The flat fee, in assets, a borrower pays whoever's call fills its demand, for
    ///         the gas of the funding. Owner-editable (`setDemandFillFee`). A demand keeps the
    ///         fee in force when it was posted (`Demand.fillFee`).
    function demandFillFee() external view returns (uint256);

    /// @notice The longest a funding demand can stay open, in seconds: `postDemand` accepts no
    ///         `expiry` later than this from now. It bounds how long one demand can hold back
    ///         the draws behind it. Owner-editable (`setMaxDemandLifetime`).
    function maxDemandLifetime() external view returns (uint64);

    /// @notice Gas one deposit or one switch may spend on fundings: it fills demands, oldest
    ///         first, for as long as the sum of their `fillGas` stays within this budget.
    ///         Owner-editable (`setDemandGasBudget`). 0: deposits and switches fill nothing,
    ///         and only `processDemands` does.
    function demandGasBudget() external view returns (uint256);

    /// @notice What the oldest open demand is missing to be filled, in assets.
    /// @dev Both figures are capital the pool must gain, after any entry fee. They are zero
    ///      when the demand can be filled now, and when no demand is open.
    /// @return demandId The oldest open demand, or 0.
    /// @return liquidity Liquidity short of what `drawCapital(amount)` needs: any deposit
    ///         brings it.
    /// @return juniorCapital Junior capital short of the Junior minimum after such a draw: only
    ///         capital entering Junior brings it.
    function demandShortfall()
        external
        view
        returns (uint256 demandId, uint256 liquidity, uint256 juniorCapital);

    /// @notice Cover shares a deposit of `assets` into `tranche` made now would earn: what
    ///         `recordDeposit` would return for it. The vault's `previewDeposit` adds them to
    ///         the deposit's own shares.
    /// @dev The rule is on `postDemand`, "The preview". Reverts only
    ///      `InsufficientGasForFill`, as the deposit would. Zero when no demand is open, when
    ///      the deposit would leave the oldest demand short, and when that demand could
    ///      already be filled without it.
    /// @param tranche The tranche deposited into.
    /// @param assets Assets of the deposit, entry fee included.
    /// @param feeAssets Entry fee inside `assets`, as the vault would pass it to
    ///        `recordDeposit`.
    function previewCoverShares(Tranche tranche, uint256 assets, uint256 feeAssets)
        external
        view
        returns (uint256 coverShares);

    /// @notice Junior cover shares a switch from Senior to Junior moving `capitalMoved` made
    ///         now would earn: the second value `switchTranche` would return for it. The
    ///         Senior vault's `previewSwitchToJunior` adds them to the shares of the switch.
    /// @dev By the same rule as `previewCoverShares` (`postDemand`, "The preview"), and with
    ///      the same one revert. Zero unless the Junior minimum is what holds the oldest
    ///      demand back and the switch brings enough Junior capital.
    /// @param capitalMoved Realized value of the Senior shares the switch would burn.
    function previewSwitchCoverShares(uint256 capitalMoved) external view returns (uint256 coverShares);

    /// @notice The pool's borrow-rate model (`IRateModel`). Never zero: a pool is initialized
    ///         with one and cannot be left without one. One pointer for the whole pool; each
    ///         credit module reads it when it prices a loan and clamps the result to its own
    ///         immutable bounds. Owner-editable (`setRateModel`).
    function rateModel() external view returns (address);

    /// @notice Minimum Junior first-loss cover, in bps of drawn capital. See `drawCapital`.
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

    /// @notice Share of positive idle yield taken as a performance fee, in bps.
    function idlePerformanceFeeBps() external view returns (uint16);

    /// @notice Cash the pool tries to keep outside the idle vault.
    function cashBufferTarget() external view returns (uint256);

    /// @notice Status of a credit module, and when a PENDING module becomes activatable.
    function creditModuleStatus(address module)
        external
        view
        returns (CreditModuleStatus status, uint64 activatableAt);

    // ------------------------------------------------------------------
    // Credit module calls
    // ------------------------------------------------------------------

    /// @notice Draws `principal` assets to the calling credit module.
    /// @dev Caller must be an ACTIVE credit module (`CreditModuleNotActive` otherwise).
    ///
    ///      Reverts `InsufficientLiquidity(principal, available, nextMaturityDay)` when `principal`
    ///      exceeds `availableLiquidity()` minus the current value of every redemption request
    ///      that has matured and is not settled yet. That is the whole funding guardrail: a draw
    ///      never takes cash a matured request is waiting for, and a request that has not matured
    ///      does not restrict a draw, whatever the maturity of either. The pool can therefore
    ///      lend cash that a request maturing tomorrow will want; that request is then paid from
    ///      repayments, in queue order, before any later draw. The notice period guarantees the
    ///      wait before a request can settle and what `projectedDrawCapacity` tells borrowers;
    ///      it does not guarantee that the cash is there on the day of maturity.
    ///
    ///      Reverts `SubordinationBreached(currentBps, minBps)` when, after the draw,
    ///      `juniorCapital * 10_000 < minJuniorRatioBps * drawnCapital`. The minimum is measured
    ///      against drawn capital, not against total capital: with a 20% minimum, 1M of Junior
    ///      capital lets 5M be drawn whatever the Senior capital (the example of plan section 7C).
    ///
    ///      Effects: pulls from the idle vault if cash is short; `drawnCapitalOf(msg.sender)`
    ///      and `drawnCapital` rise by `principal`; transfers `principal` assets to the caller.
    ///
    ///      A draw outside a fill reverts `DemandsOpen` while a funding demand is open that
    ///      can still be filled: the demands asked first, and no draw passes ahead of the
    ///      queue. Demands at the head that can no longer be filled (expired, or of a module
    ///      that is not ACTIVE) do not count and are removed by the call. Inside the fill of a
    ///      demand, the draws of the module being filled are subject to the same two checks
    ///      and may not exceed the demand's `amount` in total (`DrawExceedsDemand`).
    /// @param principal Assets to draw. For the invoice module this is the invoice's
    ///        `fundedAmountGross`.
    /// @param expectedMaturity Timestamp by which the module expects the principal back.
    ///        PoolCore applies no rule to it; `CapitalDrawn` carries it so the maturity profile
    ///        of drawn capital can be rebuilt off chain.
    function drawCapital(uint256 principal, uint256 expectedMaturity) external;

    /// @notice Closes `drawnClosed` of the caller's drawn capital: `principalReturned` of it comes
    ///         back, the rest is a loss. Pays in `realizedInterest` with it.
    /// @dev Caller must be a registered credit module in status ACTIVE, PAUSED or RETIRED.
    ///
    ///      PoolCore pulls `principalReturned` of `asset()` and `realizedInterest` of
    ///      `interestToken_` from the caller, which must have approved PoolCore. `interestToken_`
    ///      must equal `interestToken()` (`InterestTokenMismatch` otherwise). `drawnClosed` must not
    ///      exceed `drawnCapitalOf(msg.sender)` (`ExceedsDrawnCapital`) and `principalReturned` must
    ///      not exceed `drawnClosed` (`ReturnExceedsClosed`). Any amount may be 0.
    ///      `drawnCapitalOf(msg.sender)` and `drawnCapital` fall by `drawnClosed`.
    ///
    ///      Loss. `drawnClosed - principalReturned` is the loss, and PoolCore computes it: there
    ///      is no call that records a loss on its own. Drawn capital cannot be closed without its
    ///      shortfall becoming a loss, and a loss cannot be recorded without closing the drawn
    ///      capital it belongs to, so the two never disagree. The loss is taken from Junior capital
    ///      down to zero, then from Senior capital, and recorded in `unrecoveredLoss`. A full
    ///      repayment is `drawnClosed == principalReturned`. A loss closes nothing: a tranche it
    ///      leaves with shares outstanding and zero capital keeps its shares, which hold its
    ///      right to later recoveries, and can still be entered at the deposit price for as
    ///      long as part of its loss is counted as coming back (`expectedRecovery`). A credit
    ///      loss raises `expectedRecovery` of the tranche that bears it by `recoveryStartBps`
    ///      of the loss.
    ///
    ///      PoolCore takes no part in insurance; it only names the insurer (`insurer()`). A credit
    ///      module that offers insurance counts the insurer's payout in `principalReturned`; who may
    ///      trigger that, and when, is the module's rule (`IInvoiceFactoringModule`).
    ///
    ///      Interest routing (plan section 5):
    ///      - No reward distributor: the interest is split between the tranches by WaterfallMath and
    ///        added to tranche capital.
    ///      - With a reward distributor: the same split is computed and the interest is transferred
    ///        to it with `notifyReward(seniorAmount, juniorAmount)`. Tranche capital is unchanged.
    ///      The split applies `riskTransferBps` to the whole realized interest: Senior receives its
    ///      pro-rata share less `riskTransferBps` of that share, and Junior the rest. (The plan's
    ///      formula applies it to the spread over the idle rate, which this call does not carry.)
    ///
    ///      Senior's loss before Junior's interest. Junior carries the first loss, so it earns
    ///      nothing while Senior is out of pocket: as long as `unrecoveredLoss(SENIOR)` is above
    ///      zero, Junior's part of the split goes to Senior instead, up to that loss, and lowers
    ///      it by the same amount. Junior receives only what is left once Senior's loss is back
    ///      to zero. The loss of this call is booked before its interest is split, so the rule
    ///      already applies to the interest paid in with the loss.
    ///      - The rule is the tranche's, not a holder's: it applies to every Junior share,
    ///        whenever it was minted, which is what keeps the shares fungible. Capital that
    ///        enters Junior while Senior has an unrecovered loss earns nothing until that loss
    ///        is paid back; the figure is public before the deposit.
    ///      - The redirected amount is routed as Senior's interest is: added to Senior capital
    ///        in a pool without a reward distributor (reported with the reason `RECOVERY`, not
    ///        `INTEREST`), and paid to the distributor for Senior's holders in a pool with one,
    ///        inside `seniorAmount` of `notifyReward`. There Senior's holders are paid back in
    ///        rewards: the loss falls and Senior capital does not rise.
    ///      - What is paid back comes off Senior's `expectedRecovery` by the same amount, down
    ///        to zero, as a recovery does.
    ///      - Interest paid in a token other than `asset()`: Junior's whole part goes to
    ///        Senior's holders while Senior's loss is above zero, and the loss does not fall.
    ///        PoolCore reads no price, so it cannot count that token against a loss in assets;
    ///        in such a pool only `recoverLoss` and idle yield lower the loss.
    ///      - Senior's own part of the interest is interest: it does not lower Senior's loss.
    ///        Junior's own loss is restored by `recoverLoss` only, never out of interest.
    ///      - The same rule applies to Junior's part of positive idle yield
    ///        (`harvestIdleYield`). `SeniorLossRestoredFromJunior` reports each redirection.
    ///
    ///      Ends by settling matured redemption requests, as `processRedemptions` does. A failure
    ///      in the settlement that ends `returnCapital`, `recoverLoss` or `recordDeposit` does not
    ///      revert the call, so a repayment made from a payment callback cannot be blocked by the
    ///      queue, the idle vault or a permissions contract. The settlement is done by a later call.
    /// @param drawnClosed Drawn capital this call closes, in assets.
    /// @param principalReturned Part of `drawnClosed` being returned, in assets.
    /// @param interestToken_ Token the interest is paid in.
    /// @param realizedInterest Interest realized on this repayment, in `interestToken_` units.
    function returnCapital(
        uint256 drawnClosed,
        uint256 principalReturned,
        address interestToken_,
        uint256 realizedInterest
    ) external;

    /// @notice Pays into the pool money received on capital that was closed at a loss.
    /// @dev Caller must be a registered credit module in status ACTIVE, PAUSED or RETIRED. PoolCore
    ///      pulls `recoveredAssets` of `asset()` from the caller. The proceeds restore Senior
    ///      `unrecoveredLoss` first, then Junior: they are added to tranche capital, so to the
    ///      realized share price of whoever holds the shares then. Both figures include losses
    ///      of the idle vault, so a recovery larger than the credit losses restores those before
    ///      any of it counts as interest. Each restoration lowers the tranche's
    ///      `expectedRecovery` by the same amount, down to zero, so a recovery the deposit
    ///      price had counted on does not move that price. Proceeds beyond both recorded
    ///      losses are realized interest paid in `asset()`: they are split by the waterfall
    ///      and routed as `returnCapital` routes interest. In a pool with a reward distributor
    ///      whose `interestToken()` is `asset()` they are transferred to it with `notifyReward`;
    ///      in every other pool they are added to tranche capital.
    ///
    ///      Ends by settling matured redemption requests, as `processRedemptions` does.
    /// @param recoveredAssets Recovery proceeds, in assets.
    function recoverLoss(uint256 recoveredAssets) external;

    // ------------------------------------------------------------------
    // Funding demands
    // ------------------------------------------------------------------
    // A draw the pool cannot make reverts and leaves no trace. A demand is the trace: a credit
    // module posts the capital it is waiting for, anyone can read it, and the deposit that
    // brings the missing capital funds it in the same call. To bring that deposit in, the
    // borrower pays part of what entering the pool costs the depositor: the cover.

    /// @notice Posts a funding demand for `amount` assets. Credit module only.
    /// @dev Caller must be an ACTIVE credit module (`CreditModuleNotActive`). Reverts
    ///      `ZeroAmount` for a zero `amount`, and
    ///      `ParameterOutOfBounds` when `maxCoverBps > 10_000`, `expiry <= block.timestamp` or
    ///      `expiry > block.timestamp + maxDemandLifetime`. Moves no asset and changes no
    ///      capital and no price. Ids rise by one from 1, in posting order.
    ///
    ///      Order. Demands are filled oldest first and none is passed over: a demand is filled
    ///      only when every older one has left the queue. And the queue comes before any
    ///      direct draw: while a demand is open, no credit module can draw outside a fill
    ///      (`drawCapital`, `DemandsOpen`). The capital that arrives goes to the demands in
    ///      the order they asked. So that one demand the pool cannot fill does not hold back
    ///      the others for long, a demand lives at most `maxDemandLifetime`, its module can
    ///      cancel it, and the pool owner can remove it (`removeDemand`).
    ///
    ///      When a demand can be filled. When `drawCapital(amount)` by its module would pass
    ///      its two checks now: the liquidity not held for matured redemption requests, and
    ///      the Junior minimum. `demandShortfall` reports what is missing.
    ///
    ///      Who fills it. PoolCore, at the end of `recordDeposit`, so with every deposit into
    ///      either vault, at the end of `switchTranche`, so with every switch from Senior to
    ///      Junior, and in `processDemands`, which anyone can call. There is no call to fill a
    ///      demand: an investor deposits or switches as always.
    ///
    ///      A fill, of the oldest demand, in this order:
    ///      1. PoolCore works out the cover (below) and calls
    ///         `ICreditModule.fillDemand(demandId, charge)` on the demand's module, with
    ///         `fillGas` gas. `charge` is the cover plus the demand's `fillFee`.
    ///      2. In that call the module funds its borrower as it would in a direct funding,
    ///         except that the borrower receives `charge` less. It draws with `drawCapital`:
    ///         more than zero, and at most `amount` in total.
    ///      3. PoolCore pulls `charge` assets from the module, adds the cover to the capital of
    ///         the tranche the deposit went into (`CapitalChangeReason.DEMAND_COVER`) and has
    ///         that vault mint the cover shares to the deposit's receiver
    ///         (`ITrancheVault.mintForCover`).
    ///      4. PoolCore pays the `fillFee` to the filler: the account whose call triggered the
    ///         fill.
    ///      The demand leaves the queue and `DemandFilled` is emitted. `surplus` (invariant
    ///      SOL-1) does not change: cash falls by the draw less the cover, drawn capital rises
    ///      by the draw and tranche capital by the cover.
    ///
    ///      A deposit plans its fills before it makes any. Once its capital is booked and its
    ///      shares are minted, PoolCore walks the open demands, oldest first, and asks the
    ///      module of each one the deposit can fill what the fill would draw:
    ///      `ICreditModule.previewFillDemand(demandId, charge)`, with `fillGas` gas. An answer
    ///      of 0, or a call that reverts, means the funding would fail: the demand is removed
    ///      (`DemandRemoved`, `WOULD_FAIL`) without a call to `fillDemand`. Any other answer
    ///      puts the fill in the plan, and the walk goes on with the liquidity and the
    ///      capital the pool will have after it. Every module so answers on the state before
    ///      the first fill, which is the state it answers on for the vault's
    ///      `previewDeposit`. PoolCore then makes the planned fills, in order. A demand whose
    ///      invoice was paid, cancelled or refused since it was posted therefore never makes
    ///      a deposit fail.
    ///
    ///      A fill is all or nothing, and in a deposit or a switch one that fails reverts the
    ///      whole call. A fill fails when the module reverts, draws another amount than it
    ///      answered, or leaves PoolCore unable to pull the charge. A deposit therefore mints
    ///      exactly what the vault's `previewDeposit` returned for it, or reverts, as
    ///      ERC-4626 requires ("The preview"). The price: a demand whose module answers yes
    ///      and whose fill fails blocks every deposit and switch that would fill it, until it
    ///      expires, its module cancels it or the pool owner removes it (`removeDemand`). A
    ///      correct module never answers yes to a fill that then fails for a reason it could
    ///      read. It can still happen between two demands: the first, once funded, makes the
    ///      second fail, by using up a limit of the underwriter module for instance. Every
    ///      deposit that would fill both then reverts; one that fills the first alone goes
    ///      through, and the second is removed on its module's next answer.
    ///      `processDemands` has nothing to preview: it asks each module right before its
    ///      fill, and does not revert on a failed fill. Everything the fill did is undone and
    ///      the demand is removed (`FILL_FAILED`), which is how anyone clears such a demand
    ///      once the pool has the capital for it.
    ///      Gas. PoolCore asks a module, and starts a fill, only with `fillGas` gas left for
    ///      the call, and reverts the whole call otherwise (`InsufficientGasForFill`), so
    ///      that nobody can have a demand removed by sending too little gas.
    ///
    ///      The fill fee. A funding runs inside someone else's deposit, and that depositor
    ///      pays its gas. The fee repays it: a flat amount per demand, in the pool asset, set
    ///      by the pool owner (`setDemandFillFee`) and fixed for a demand when it is posted.
    ///      The borrower pays it out of its advance, as it pays the cover. The filler is the
    ///      caller of the vault's `deposit` or `switchToJunior`, or the caller of
    ///      `processDemands`. A fee PoolCore cannot pay reverts the whole call and is not a
    ///      failed fill, so an account that cannot receive the asset cannot have a demand
    ///      removed.
    ///
    ///      A demand is removed without a call to its module when it has expired
    ///      (`EXPIRED`) and when its module is no longer ACTIVE (`MODULE_NOT_ACTIVE`).
    ///
    ///      While a fill runs, PoolCore, the vaults and the queue accept one call only:
    ///      `drawCapital` from the module being filled. The deposit that triggered the fill is
    ///      complete before the fill starts: its capital is booked and its shares are minted.
    ///
    ///      The cover. A deposit of `x` assets into a vault bears, on entry,
    ///        entryCost(x) = fee(x) + (x - fee(x)) * (A + E) / (C + A + E)
    ///      where `fee(x)` is the vault's entry fee, `C` the tranche's capital, `A` its
    ///      accrued, unrealized interest (`trancheAccruedInterest`) and `E` its
    ///      `expectedRecovery`: the entry fee, and the deposit's share of the interest that
    ///      accrued and of the recoveries the deposit price counts on. It is the distance
    ///      between the deposit price and the realized share price (`unrecoveredLoss`, "Two
    ///      prices"). In a pool without a reward distributor the deposit pays both shares in
    ///      its price, and `entryCost(x)` is `x` less the realized value of the shares the
    ///      deposit itself mints (`vault.convertToAssets` of them, cover shares left out). In
    ///      a pool with one the price leaves the accrued interest out and the distributor
    ///      holds the depositor's rewards back by the same share (invariant RWD-12). The cost
    ///      is the same in both kinds of pool, and so is the cover. In a tranche whose
    ///      expected recovery is large against its capital the cost is most of the deposit,
    ///      and `maxCoverBps` bounds the borrower's share of it. The borrower pays a share of
    ///      the cost that rises with the age of the demand:
    ///        coverBps = maxCoverBps * min(now - postedAt, coverRamp) / coverRamp
    ///        cover    = entryCost(coveredAssets) * coverBps / 10_000, rounded down
    ///      (`coverBps` is `maxCoverBps` when `coverRamp` is 0). `coveredAssets` is the part of
    ///      the deposit the demand needed: the smallest amount the deposit could have been for
    ///      the demand to be fillable, less what the demands filled before it in the same call
    ///      needed. A deposit therefore earns cover only on a demand it made fillable, and
    ///      only on the part of it that was needed: nothing on a demand that could already be
    ///      filled before it, and nothing for a deposit that leaves the demand short. In
    ///      `processDemands` there is no deposit and the cover is 0.
    ///
    ///      Cover shares are what a deposit of `cover` assets with no entry fee would mint, at
    ///      the vault's deposit price as it stands before the fill, rounded down. The holders
    ///      already in the tranche pay nothing: the cover's assets come from the borrower, and
    ///      neither the realized share price nor the deposit price of the tranche falls.
    ///
    ///      A switch from Senior to Junior. It fills demands as a deposit does and earns cover
    ///      by the same rule, with the capital it moves in place of the deposit's assets and
    ///      the Junior vault's `entryCost`. A switch brings Junior capital and no liquidity,
    ///      so it makes a demand fillable only when the Junior minimum is what refuses the
    ///      draw, and it earns nothing in any other case. Unlike a deposit, a switch pays no
    ///      entry fee and keeps its accrued interest (`switchTranche`): its cover is a reward
    ///      for taking the first loss, of the size a Junior deposit filling the same demand
    ///      would have earned. The
    ///      cover shares are Junior shares, minted to the switch's receiver.
    ///
    ///      How many. Each demand states the rough gas cost of its funding (`fillGas`), and
    ///      the pool owner sets a budget (`demandGasBudget`). One deposit or switch fills
    ///      demands for as long as the sum of their `fillGas` stays within the budget, and
    ///      stops at the first that would exceed it; that one waits for the next deposit or
    ///      for `processDemands`, which is bounded by its own argument and not by the budget.
    ///      A demand counts for its `fillGas` whether it is filled or removed on its module's
    ///      answer, and the module is given that much gas for its answer and again for the
    ///      fill. A deposit can therefore fund several invoices, and what it can cost in gas
    ///      is known in advance: at most twice the budget.
    ///
    ///      The preview. `previewCoverShares` returns the cover shares a deposit made now
    ///      would earn, and the vault's `previewDeposit` includes them. PoolCore walks the
    ///      open demands as the deposit would, by the rules above, and asks the same question
    ///      of each module: an answer of 0, or a call that reverts, is a demand the deposit
    ///      would remove, which gives no cover; any other answer is a fill, with its cover.
    ///      A deposit in the same transaction mints exactly what was previewed, or reverts:
    ///      the preview and the deposit ask the same modules the same questions on the same
    ///      state, and the deposit reverts unless every planned fill does what was answered.
    ///      A switch from Senior to Junior is previewed by the same rule:
    ///      `previewSwitchCoverShares`, which the Senior vault's `previewSwitchToJunior`
    ///      includes.
    /// @param amount The most the module will draw when the demand is filled. Non-zero.
    /// @param maxCoverBps The most the borrower pays of a filler's entry cost, in bps. 0: no
    ///        cover.
    /// @param coverRamp Seconds over which the cover rises from 0 to `maxCoverBps`. 0: the
    ///        cover is `maxCoverBps` from the start.
    /// @param expiry Timestamp from which the demand is no longer filled.
    /// @param fillGas Gas the module's `fillDemand` needs at most, and its
    ///        `previewFillDemand`. A fill that runs out of it fails.
    /// @return demandId The new demand's id.
    function postDemand(uint256 amount, uint16 maxCoverBps, uint32 coverRamp, uint64 expiry, uint32 fillGas)
        external
        returns (uint256 demandId);

    /// @notice Removes an open demand. Only the credit module that posted it
    ///         (`Unauthorized(caller, PoolRoles.CREDIT_MODULE)`).
    /// @dev Reverts `DemandNotOpen` when the demand is not open. Works whatever the module's
    ///      status. Emits `DemandRemoved` with `CANCELLED`.
    function cancelDemand(uint256 demandId) external;

    /// @notice Removes an open demand. Pool owner only.
    /// @dev The owner's way to clear a demand that holds the queue back. Reverts
    ///      `DemandNotOpen` when the demand is not open. Emits `DemandRemoved` with
    ///      `REMOVED_BY_OWNER`.
    function removeDemand(uint256 demandId) external;

    // ------------------------------------------------------------------
    // TrancheVault calls
    // ------------------------------------------------------------------

    /// @notice Books a deposit the calling TrancheVault has just transferred into PoolCore.
    /// @dev Caller must be one of the pool's TrancheVaults (`Unauthorized(caller, PoolRoles.TRANCHE_VAULT)`).
    ///      Reverts `TrancheNotOpen(SENIOR)` when the caller is the Senior vault and the Senior
    ///      tranche is not open (`seniorOpen`).
    ///      The vault transfers `assets` from the depositor to PoolCore, then calls this. The
    ///      vault's tranche capital rises by `assets - feeAssets`, and PoolCore credits `feeAssets`
    ///      to the fee escrow, the registry's `protocolTrancheFeeShareBps` of it (read in this
    ///      call, rounded down) to `Payees.PROTOCOL_FEE` and the rest to `Payees.ADMIN_FEE`,
    ///      approving the escrow for exactly that amount. Ends by settling matured redemption
    ///      requests, and
    ///      then by filling the funding demands this deposit lets it fill (`postDemand`); a
    ///      fill that fails reverts this call, and the deposit with it. The vault mints the
    ///      deposit's shares before it calls this, so the deposit is complete and every price
    ///      is final when PoolCore settles and fills.
    /// @param assets Assets the vault transferred in, entry fee included.
    /// @param feeAssets Entry fee inside `assets`, computed by the vault from its `feeConfig`,
    ///        rounded up. At most `assets`.
    /// @param sender The caller of the vault's `deposit`; the fill fees of the demands this
    ///        deposit fills go to it.
    /// @param receiver Account the deposit's shares were minted to; cover shares go to it.
    /// @return coverShares Cover shares PoolCore had the vault mint to `receiver` for the
    ///         demands this deposit filled. Zero when it earned no cover.
    function recordDeposit(uint256 assets, uint256 feeAssets, address sender, address receiver)
        external
        returns (uint256 coverShares);

    /// @notice Moves an investor's position from the Senior tranche to the Junior tranche, at
    ///         once (`ITrancheVault.switchToJunior`).
    /// @dev Caller must be the pool's Senior vault, which has just burned `sharesBurned` Senior
    ///      shares of `account` worth `capitalMoved` at the realized share price. Reverts
    ///      `ZeroAmount` when
    ///      `capitalMoved` is zero (no share is burned for zero assets) and
    ///      `TrancheHasNoValue(JUNIOR)` when the Junior tranche cannot be priced.
    ///
    ///      The switch rule, the same in both directions (this call and `settleSwitch`):
    ///      1. `capitalMoved` is the realized value of the source shares burned, rounded down.
    ///         The source tranche's capital falls by it and the destination's rises by it. No
    ///         asset is transferred and no fee of either vault is charged: a switch costs the
    ///         investor nothing and takes nothing out of the pool's capital.
    ///      2. `accruedMoved` is the rise of `trancheAccruedProfits(destination)` that the move
    ///         of capital causes: the accrued, unrealized interest that follows the capital,
    ///         under the same waterfall split as always. Zero in a pool with a reward
    ///         distributor.
    ///      3. The switcher receives destination shares worth `capitalMoved + accruedMoved` at
    ///         the destination's deposit price as it stood before the move:
    ///           sharesMinted = (capitalMoved + accruedMoved) * destinationSupply
    ///                          / (destinationCapital + destinationAccruedProfits
    ///                             + destinationExpectedRecovery)
    ///         rounded down; one share per unit of value when the destination has no shares.
    ///         PoolCore calls the destination vault's `mintForSwitch`, which checks its deposit
    ///         permissions and mints.
    ///      What the rule guarantees (invariants WTF-17, WTF-18): the source tranche's realized
    ///      share price and the destination's deposit price do not move, so no holder who stays
    ///      loses anything, and the switcher cannot arrive with more than it left with. Entering
    ///      at the deposit price is what stops a switch from capturing interest the destination
    ///      tranche accrued before the switcher was in it.
    ///      - Senior to Junior: `accruedMoved` is the whole of the switcher's part of Senior's
    ///        accrued interest, so the switcher loses nothing either while neither tranche
    ///        has an unrecovered loss.
    ///      - Junior to Senior: `accruedMoved` is what the capital accrues at the Senior rate.
    ///        The first-loss premium accrued on interest not yet realized stays in Junior, with
    ///        the holders who carry the first loss until that interest is paid. Example: Senior
    ///        800, Junior 200, `riskTransferBps` 2_000, 50 of accrued interest (Senior's part
    ///        32, Junior's 18). A holder of half of Junior (100 of capital, 9 accrued) switches:
    ///        100 of capital moves, Senior's accrued part rises to 36, and the holder receives
    ///        Senior shares worth 104. The other 5 stay with the remaining Junior holders.
    ///      - Unrecovered losses, in both directions: the switcher leaves its part of the
    ///        source tranche's unrecovered loss to the holders who stay, as an exit does, and
    ///        pays for its part of the destination's expected recovery, as a deposit does.
    ///
    ///      Capital moving up to Junior adds first-loss cover and takes nothing from a borrower,
    ///      so this direction needs no notice. Capital leaving Junior removes cover: the other
    ///      direction is a request that waits the notice period (`settleSwitch`).
    ///
    ///      Ends, once the Junior shares are minted, by filling the funding demands this switch
    ///      lets PoolCore fill (`postDemand`, "A switch from Senior to Junior").
    /// @param account The investor switching; the fill fees of the demands the switch fills
    ///        go to it.
    /// @param receiver Account that receives the Junior shares.
    /// @param sharesBurned Senior shares the vault burned.
    /// @param capitalMoved Realized value of those shares.
    /// @return juniorShares Junior shares minted to `receiver` for the switch itself.
    /// @return coverShares Junior cover shares minted to `receiver` on top, for the demands
    ///         the switch filled. Zero when it earned no cover.
    function switchTranche(address account, address receiver, uint256 sharesBurned, uint256 capitalMoved)
        external
        returns (uint256 juniorShares, uint256 coverShares);

    // ------------------------------------------------------------------
    // Redemption queue calls
    // ------------------------------------------------------------------

    /// @notice Settles up to `shares` shares the vault holds for one matured request: burns them
    ///         at the realized share price and moves their value into `pendingClaims[requestId]`.
    /// @dev Caller must be the pool's redemption queue. PoolCore does not check maturity: the queue
    ///      is responsible for calling this only for matured requests (invariant NTC-3).
    ///
    ///      No permissions contract is asked: an exit is not gated (`ITrancheVault`).
    ///
    ///      - If the tranche has zero capital, because a loss wiped it out, nothing is
    ///        settled and the request stays queued: burning shares for zero assets would take from
    ///        their holder the claim on a later recovery. The holder can cancel, or wait for a
    ///        recovery to restore capital.
    ///      - Otherwise PoolCore settles as many of `shares` as `availableLiquidity()` covers, and for
    ///        the Junior tranche as many as keep `juniorCapital * 10_000 >= minJuniorRatioBps *
    ///        drawnCapital`. `sharesSettled < shares` tells the queue the request stays partly
    ///        queued: a matured request larger than the available cash is settled in part and
    ///        keeps its place, as V2.2 does.
    ///      - Settlement calls the vault to burn all the settled shares and lowers tranche capital
    ///        by their realized value, rounded down. The exit fee (the vault's `exitFeeBps` of that
    ///        value, rounded up) is credited to the fee escrow, split as an entry fee is in
    ///        `recordDeposit`; the rest is `assets`, which raises `pendingClaims[requestId]` and
    ///        `totalPendingClaims`. The value leaves the idle vault if cash is short, so cash
    ///        always covers `totalPendingClaims`.
    /// @return sharesSettled Shares taken out of the request and burned.
    /// @return assets Assets added to the request's pull claim, net of the exit fee.
    function settleRequest(uint256 requestId, Tranche tranche, address owner, uint256 shares)
        external
        returns (uint256 sharesSettled, uint256 assets);

    /// @notice Settles up to `shares` shares of one matured request to switch from Junior to
    ///         Senior: burns the Junior shares the vault holds for it and mints Senior shares to
    ///         the request's controller, by the switch rule of `switchTranche`.
    /// @dev Caller must be the pool's redemption queue, which calls this only for a matured
    ///      switch request (invariant NTC-3). No cash is needed and none moves, so the
    ///      settlement does not depend on `availableLiquidity()`.
    ///
    ///      - If the Junior tranche has zero capital, because a loss wiped it out, or the
    ///        Senior tranche cannot be priced (`TrancheHasNoValue`), nothing is settled and
    ///        the request stays queued, as a redemption request does (`settleRequest`): no
    ///        share is burned for zero assets.
    ///      - A request that Senior will not take is cancelled, not left in the queue: that is
    ///        when the Senior vault's deposit permissions refuse the controller
    ///        (`checkDeposit(controller, controller, capitalMoved)`). PoolCore then settles
    ///        nothing, has the Junior vault return `shares` to `owner`
    ///        (`ITrancheVault.returnCancelledShares`), emits `SwitchRequestCancelled` and returns
    ///        `cancelled == true`, on which the queue closes the unsettled part of the request
    ///        as a cancellation by the controller would. The owner holds its Junior shares
    ///        again and can redeem them, or request the switch again once it is allowed.
    ///      - Otherwise PoolCore settles as many of `shares` as keep `juniorCapital * 10_000 >=
    ///        minJuniorRatioBps * drawnCapital` after the capital has moved. `sharesSettled <
    ///        shares` tells the queue the request stays partly queued and keeps its place.
    ///      - Settlement burns the settled shares from the Junior vault's balance
    ///        (`burnForSettlement`), moves their realized value from Junior capital to Senior
    ///        capital, mints the Senior shares to `controller` and emits `TrancheSwitched`.
    ///        Nothing is added to `pendingClaims`: a switch request has nothing to claim.
    /// @return sharesSettled Junior shares taken out of the request and burned.
    /// @return seniorShares Senior shares minted to `controller`.
    /// @return cancelled True when the Senior deposit permissions refused the controller:
    ///         `shares` went back to `owner` and the queue cancels them.
    function settleSwitch(uint256 requestId, address owner, address controller, uint256 shares)
        external
        returns (uint256 sharesSettled, uint256 seniorShares, bool cancelled);

    /// @notice Pays `assets` of `pendingClaims[requestId]` to `receiver` and lowers the claim by
    ///         that amount.
    /// @dev Caller must be the pool's redemption queue, which has already established that the
    ///      claimant may claim to `receiver` and how much of the claim this payment takes: all of
    ///      it for a claim by request id, part of it when an ERC-7540 `redeem` or `withdraw`
    ///      stops inside a request. Reverts `ZeroAmount` when `assets` is zero and when it exceeds
    ///      the claim. A transfer failure (for example a blocklisted receiver) reverts this call
    ///      only; it cannot affect any other request (invariant NTC-9).
    function payClaim(uint256 requestId, address receiver, uint256 assets) external;

    // ------------------------------------------------------------------
    // Permissionless keeper entrypoints (idempotent: a no-op returns zero, never reverts)
    // ------------------------------------------------------------------

    /// @notice Settles matured redemption requests with available liquidity, visiting at most
    ///         `maxRequests` requests.
    /// @dev Calls the queue's `settleMatured(availableLiquidity(), maxRequests)`. Returns (0, 0)
    ///      when nothing is due or no liquidity is available (plan section 11.5); a matured
    ///      request to switch tranche settles in this call even then, since it needs no cash. The queue has
    ///      no maximum size, so the caller bounds the gas of one call with `maxRequests`; V2.2
    ///      bounded it by capping the queue (`maxQueueSize`).
    /// @return assetsSettled Assets moved into pull claims.
    /// @return sharesBurned Shares taken out of requests and burned.
    function processRedemptions(uint256 maxRequests) external returns (uint256 assetsSettled, uint256 sharesBurned);

    /// @notice Fills the funding demands that can be filled now and removes those that cannot
    ///         be funded any more, oldest first, visiting at most `maxDemands` demands.
    /// @dev For liquidity that did not come with a deposit, such as a repayment: a repayment
    ///      does not fill demands itself, so that a debtor's payment never runs a funding. A
    ///      batch that pays invoices a V3 pool is the creditor of adds this call after the
    ///      payments, in the same transaction: the liquidity they brought then goes to the
    ///      waiting demands at once.
    ///      Fills as `postDemand` describes, with no cover; the fill fees go to the caller,
    ///      which is what pays a keeper to make this call. It asks the module of each demand
    ///      it visits, whether or not the pool has the capital for it, and removes the demand
    ///      on an answer of 0: anyone can so clear a demand that can no longer be funded,
    ///      without waiting for a deposit to reach it. Unlike a deposit, it does not revert
    ///      on a fill that fails: it removes that demand. Stops at the first demand that could
    ///      be funded and that the pool has no capital for. Returns (0, 0) when there is
    ///      nothing to do.
    /// @return filled Demands filled.
    /// @return removed Demands removed: expired, of a module that is not ACTIVE, that its
    ///         module answered would fail, or whose fill failed.
    function processDemands(uint256 maxDemands) external returns (uint256 filled, uint256 removed);

    /// @notice Moves cash above `cashBufferTarget` into the idle vault, or pulls from the idle vault
    ///         to restore the buffer. Parks no more than the idle vault accepts
    ///         (`idleVault.maxDeposit`). No-op when nothing needs to move or nothing can, which
    ///         is always the case with an empty idle vault.
    /// @return assetsIn Assets parked in the idle vault.
    /// @return assetsOut Assets pulled from the idle vault.
    function rebalanceIdle() external returns (uint256 assetsIn, uint256 assetsOut);

    /// @notice Books idle-vault yield since the last harvest and takes the performance fee.
    /// @dev A positive yield, net of `idlePerformanceFeeBps`, is split between the tranches pro rata
    ///      to capital. The fee is paid in the asset: the registry's
    ///      `protocolPerformanceFeeShareBps` of it, read in this call and rounded down, is
    ///      credited to the pool role `Payees.PROTOCOL_FEE` in the fee escrow and
    ///      the rest to `Payees.ADMIN_FEE`; PoolCore approves the escrow for exactly their sum and
    ///      pulls from the idle vault if cash is short. The net yield raises tranche capital, except
    ///      in a pool with a reward distributor whose `interestToken()` is `asset()`, where it goes
    ///      to the distributor. While Senior has an unrecovered loss, Junior's part of the net
    ///      yield goes to Senior, up to that loss, and lowers it (`returnCapital`, "Senior's
    ///      loss before Junior's interest").
    ///
    ///      A negative yield is a loss of the idle vault. It goes through the loss waterfall: it is
    ///      taken from Junior capital down to zero, then from Senior, and recorded in
    ///      `unrecoveredLoss` of the tranche that bears it, like a credit loss. Unlike one, it
    ///      adds nothing to `expectedRecovery`.
    /// @return grossYield Change in the idle position's value since the last harvest.
    function harvestIdleYield() external returns (int256 grossYield);

    // ------------------------------------------------------------------
    // Owner and DAO configuration (plan section 10). The DAO is `IProtocolRegistry.bullaDao()`.
    // ------------------------------------------------------------------

    /// @notice Proposes a credit module. Owner only.
    /// @dev `module` must be a clone of an implementation the registry allows
    ///      (`IProtocolRegistry.isCreditModuleImplementationAllowed`, else `NotAllowlisted`) whose
    ///      `poolCore()` is this contract. The module becomes activatable after a timelock of 3
    ///      days plus the queue's `noticePeriod` at the time of this call: an LP has 3 days to see
    ///      the proposal and give notice, and that notice matures before the module can draw. The
    ///      number of modules is not capped; the timelock and `retireCreditModule` bound it.
    function proposeCreditModule(address module) external;

    /// @notice Activates a PENDING credit module once its timelock has elapsed. Owner only.
    function activateCreditModule(address module) external;

    /// @notice Pauses (immediately) or unpauses an ACTIVE / PAUSED credit module. Owner or DAO.
    /// @dev Pausing stops `drawCapital` only. It never stops a repayment, a loss or a recovery.
    function setCreditModulePaused(address module, bool paused) external;

    /// @notice Retires a PENDING or PAUSED credit module for good. Owner or DAO.
    /// @dev Reverts `ExceedsDrawnCapital` while `drawnCapitalOf(module) != 0`. The module
    ///      leaves `getTopology().creditModules`, and PoolCore stops calling and reading it (for
    ///      `trancheAccruedProfits` in particular), so a module that reverts can no longer affect
    ///      a deposit or a preview. A retired module cannot be proposed again; it can still call
    ///      `returnCapital` and `recoverLoss`.
    function retireCreditModule(address module) external;

    /// @notice Replaces the idle vault. Owner only.
    /// @dev The current idle position must be fully withdrawn (`IdleVaultNotEmpty`). `newIdleVault`
    ///      must be an ERC-4626 vault the registry allows
    ///      (`IProtocolRegistry.isIdleVaultAllowed`, else `NotAllowlisted`) whose `asset()` is the
    ///      pool asset (`IdleVaultAssetMismatch`). Reverts `ZeroAddress` for the zero address: a
    ///      pool always has an idle vault, from its initialization.
    ///
    ///      A pool that keeps its idle capital as cash names an empty idle vault: an allowed
    ///      ERC-4626 vault of the pool asset whose `maxDeposit` is 0 for every address. PoolCore
    ///      then never parks anything, `idleAssetsBooked()` stays 0, a harvest books nothing
    ///      and all the pool's cash stays on PoolCore. PoolCore has no separate code path for
    ///      a pool without an idle strategy: it treats the empty vault as any vault that
    ///      accepts nothing at the moment. The empty vault holds nothing and has no owner, so
    ///      one per asset serves every pool.
    function setIdleVault(address newIdleVault) external;

    /// @notice Sets the cash buffer target. Owner only.
    function setCashBufferTarget(uint256 newTarget) external;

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
    ///        `applyMinJuniorRatioBps` once 3 days plus the queue's `noticePeriod` at the time of
    ///        this call have elapsed. A higher minimum lowers what borrowers can draw, so they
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
    ///      `applyRiskTransferBps` once 3 days plus the queue's `noticePeriod` at the time of this
    ///      call have elapsed, the delay of a new credit module: an investor has 3 days to see
    ///      the proposal and give notice, and that notice matures before the change applies. A new
    ///      proposal replaces the pending one and starts the delay again; proposing the current
    ///      value drops the pending change.
    function proposeRiskTransferBps(uint16 newBps) external;

    /// @notice Applies the pending change of `riskTransferBps`. Callable by anyone once its delay
    ///         has elapsed (`ChangeTimelocked` before, `NoPendingChange` if there is none).
    function applyRiskTransferBps() external;

    /// @notice Proposes to open the Senior tranche of a pool that was created with a Senior
    ///         vault and has run as a single-tranche (Junior only) pool so far. Owner only.
    /// @dev Reverts `TrancheNotConfigured(SENIOR)` in a pool with no Senior vault: such a pool
    ///      stays Junior only for good, which its investors can read from `getTopology()` on
    ///      the day it is created. Does nothing when the tranche is already open.
    ///
    ///      Why a delay. Opening Senior changes what a Junior share is: Junior becomes the
    ///      first-loss cover of Senior capital, earns the premium `k` for it, is held by the
    ///      Junior minimum when it exits (`settleRequest`), settles after Senior requests, and
    ///      pays Senior's loss back out of its interest (`returnCapital`). So the opening can
    ///      be applied with `applySeniorOpening` only once 3 days plus the queue's
    ///      `noticePeriod` at the time of this call have elapsed, the delay of a new credit
    ///      module: a Junior holder has 3 days to see the proposal and give notice, and that
    ///      notice matures before the tranche opens. A new proposal restarts the delay.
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

    /// @notice Sets the admin fee recipient. Owner only. Non-zero.
    function setAdminFeeRecipient(address newRecipient) external;

    /// @notice Sets the pool's insurer. Owner only, as V2.2. Zero means the pool has no insurance.
    function setInsurer(address newInsurer) external;

    /// @notice Sets `demandGasBudget`. Owner only. Sized to the gas of the credit modules'
    ///         fundings: a budget below a module's `fillGas` leaves that module's demands to
    ///         `processDemands`.
    function setDemandGasBudget(uint256 newBudget) external;

    /// @notice Sets `maxDemandLifetime`. Owner only. Takes effect for demands posted from now
    ///         on; an open demand keeps its `expiry`.
    function setMaxDemandLifetime(uint64 newLifetime) external;

    /// @notice Sets `demandFillFee`. Owner only. Takes effect for demands posted from now on;
    ///         an open demand keeps its fee.
    function setDemandFillFee(uint256 newFee) external;
}
