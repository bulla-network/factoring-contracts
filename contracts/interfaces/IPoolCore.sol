// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IV3Errors} from "./IV3Errors.sol";
import {Tranche} from "./V3Types.sol";

/// @title IPoolCore
/// @notice Custody and accounting core of a V3 pool: holds the underlying asset, the idle-vault
///         position, the tranche capital accounts, the drawn-capital ledger and the ring-fenced
///         redemption claims. Runs the Senior / Junior waterfall. Invariants: docs/v3/invariants.md.
/// @dev One PoolCore per pool, deployed as an EIP-1167 clone. Outside callers reach it only through
///      a TrancheVault, the redemption queue or a credit module, apart from the views, the keeper
///      entrypoints and the owner / DAO setters.
///
///      Two contracts of the pool hold what is neither custody nor accounting, so that PoolCore
///      stays under the contract size limit. The settings contract (`IPoolSettings`) holds the
///      owner, the fee recipient, the insurer and every value the owner can change apart from
///      the credit module registry and the idle vault; PoolCore reads a setting in the call
///      that uses it. The demand book (`IDemandBook`) holds the funding demands and runs
///      their fills; PoolCore calls it at the end of a deposit and of a switch to Junior, in
///      `processDemands` and in every draw, and takes one call from it (`bookCover`). The
///      projections of capital over time are on the lens (`IFactoringLens`).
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
interface IPoolCore is IV3Errors {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice Every module address wired to this pool (plan section 11.2).
    /// @param asset Underlying principal token.
    /// @param seniorVault Senior TrancheVault, or zero for a pool that can never have a Senior
    ///        tranche. A pool created with one may open it later (`IPoolSettings.seniorOpen`).
    /// @param juniorVault Junior TrancheVault. Never zero: a single-tranche pool is Junior only.
    /// @param queue Redemption queue. Never zero.
    /// @param rewardDistributor Reward distributor, or zero when realized interest accumulates into
    ///        tranche capital.
    /// @param idleVault The pool's own ERC-4626 idle vault (`IIdleVault`). Never zero: a pool with
    ///        no idle strategy names a cash idle vault (`setIdleVault`).
    /// @param feeEscrow The pool's `IFeeEscrow`: holds fees and insurance premiums until their
    ///        payees claim them. Never zero. PoolCore and the credit modules credit it.
    /// @param creditModules Every registered credit module that is not RETIRED, in registration order.
    /// @param rateModel Borrow-rate model (`IPoolSettings.rateModel`). Never zero: every pool has
    ///        one. One pointer for the pool, set by the owner; every credit module reads it and
    ///        clamps what it returns to its own immutable bounds.
    /// @param settings The pool's `IPoolSettings`. Never zero.
    /// @param demandBook The pool's `IDemandBook`. Never zero.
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
        address settings;
        address demandBook;
    }

    /// @notice Values fixed at clone initialization (plan section 10, "Strictly Immutable").
    /// @param maxNoticePeriod Upper bound of the queue's `noticePeriod`, in seconds.
    /// @param changeDelay Time, in seconds, an investor has to see a proposed change and give
    ///        notice. At least 3 days (`ProtocolLimits.MIN_CHANGE_DELAY`). Every delayed change
    ///        of the pool applies no sooner than `changeDelay` plus the queue's `noticePeriod`
    ///        at the proposal, so a notice given within `changeDelay` matures before the change
    ///        applies. The delayed changes: a new credit module (`proposeCreditModule`),
    ///        `IPoolSettings.riskTransferBps`, a raise of `IPoolSettings.minJuniorRatioBps`, the
    ///        opening of the Senior tranche and the notice period itself
    ///        (`IRedemptionQueue.proposeNoticePeriod`). A pool can promise more than 3 days,
    ///        never less, and what it promised holds for its whole life.
    /// @param maxFeeBps Upper bound of every bps fee of this pool (entry, exit, idle performance).
    /// @param minJuniorRatioFloor Lower bound of `IPoolSettings.minJuniorRatioBps`.
    /// @param maxRiskTransferBps Upper bound of `IPoolSettings.riskTransferBps`, the plan's `k`. It has no
    ///        effect while the pool has no Senior capital. It caps what the owner can ever move from Senior's interest to
    ///        Junior.
    /// @param recoveryStartBps Part of a credit loss, in bps, that the deposit price counts as
    ///        coming back when the loss is booked (`expectedRecovery`). At most 10_000. 0
    ///        switches the figure off: the deposit price then counts no loss as coming back,
    ///        as in V2.2.
    /// @param recoveryHalfLife Time, in seconds, over which the amount still counted halves
    ///        (`expectedRecovery`). Above 0 when `recoveryStartBps` is above 0.
    /// @dev Initialization reverts `ParameterOutOfBounds` when `changeDelay` is below 3 days,
    ///      when `recoveryStartBps` is above 10_000, or is above 0 with `recoveryHalfLife` 0.
    ///      `changeDelay` and the last two values are settings, not bounds: like the bounds,
    ///      nobody can change them after initialization, the owner and the DAO included.
    struct ImmutableBounds {
        uint64 maxNoticePeriod;
        uint64 changeDelay;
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
    /// @param minBps The pool's `IPoolSettings.minJuniorRatioBps`.
    error SubordinationBreached(uint256 currentBps, uint256 minBps);

    /// @notice The credit module is not in a status that allows the call.
    error CreditModuleNotActive(address module, CreditModuleStatus status);

    /// @notice The credit module's activation timelock has not elapsed.
    error CreditModuleTimelocked(address module, uint64 activatableAt, uint64 nowTs);

    /// @notice The address is not a clone of a DAO-allowlisted implementation, or the clone was
    ///         not initialized for this PoolCore. Raised for a credit module and for an idle vault.
    error NotAllowlisted(address implementation);

    /// @notice A credit module tried to close more capital than it has drawn, or to be retired
    ///         while it still has drawn capital.
    error ExceedsDrawnCapital(address module, uint256 amount, uint256 drawn);

    /// @notice A credit module tried to return more principal than the drawn capital it closes.
    error ReturnExceedsClosed(uint256 principalReturned, uint256 drawnClosed);

    /// @notice Interest must be paid in `interestToken()`: the pool asset when the pool has no reward
    ///         distributor, otherwise the distributor's interest token.
    error InterestTokenMismatch(address expected, address actual);

    /// @notice PoolCore's shares of the idle vault are still worth something, so the vault
    ///         cannot be replaced.
    error IdleVaultNotEmpty(address idleVault, uint256 remainingShares);

    /// @notice The proposed idle vault's `asset()` is not the pool asset.
    error IdleVaultAssetMismatch(address idleVault, address expected, address actual);

    /// @notice The tranche has shares outstanding and no value at the deposit price (no capital,
    ///         no accrued interest and no expected recovery), so a deposit or a switch into it
    ///         cannot be priced (`unrecoveredLoss`, "Two prices").
    error TrancheHasNoValue(Tranche tranche);

    /// @notice The pool has no vault for this tranche. Only SENIOR can be missing.
    error TrancheNotConfigured(Tranche tranche);

    /// @notice The pool has a vault for this tranche, but the tranche has not been opened
    ///         (`IPoolSettings.seniorOpen`). Only SENIOR can be in that state.
    error TrancheNotOpen(Tranche tranche);

    // ------------------------------------------------------------------
    // Events (indexed by the subgraph)
    // ------------------------------------------------------------------

    /// @notice Emitted once, at clone initialization. `seniorVault` is zero for a pool that can
    ///         never have a Senior tranche; `seniorOpen` is `IPoolSettings.seniorOpen` at that
    ///         moment: whether the Senior tranche is open from creation.
    event PoolCoreInitialized(
        address indexed asset,
        address indexed seniorVault,
        address indexed juniorVault,
        address queue,
        address rewardDistributor,
        address feeEscrow,
        address settings,
        address demandBook,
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
    event TrancheFeeCharged(Tranche indexed tranche, bool indexed isExit, uint256 feeAssets, uint256 protocolFeeAssets);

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

    event CreditModuleProposed(address indexed module, uint64 activatableAt);
    event CreditModuleStatusChanged(address indexed module, CreditModuleStatus status);
    event IdleVaultChanged(address indexed oldIdleVault, address indexed newIdleVault);

    /// @notice Cash was parked in (`assetsIn`) or pulled from (`assetsOut`) the idle vault.
    event IdleRebalanced(uint256 assetsIn, uint256 assetsOut, uint256 idleAssetsBooked);

    /// @notice Idle-vault yield (or loss) since the last harvest was booked.
    /// @param grossYield Change in the idle position's value; negative on a loss.
    /// @param feeAssets Performance fee, in assets, taken from a positive `grossYield` and credited
    ///        to the fee escrow.
    /// @param protocolFeeAssets Part of `feeAssets` credited to `Payees.PROTOCOL_FEE`.
    event IdleYieldHarvested(int256 grossYield, uint256 feeAssets, uint256 protocolFeeAssets, uint256 idleAssetsBooked);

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

    /// @notice The values fixed at initialization: the safety bounds, the delay of every
    ///         delayed change (`changeDelay`) and the two recovery settings
    ///         (`expectedRecovery`).
    function immutableBounds() external view returns (ImmutableBounds memory);

    /// @notice The pool's fee escrow. Immutable. It pays a pool role to the payee the settings
    ///         contract names (`IPoolSettings.payeeOf`).
    function feeEscrow() external view returns (address);

    /// @notice The pool's settings contract (`IPoolSettings`): the owner, the fee recipient, the
    ///         insurer and the values the owner can change. Immutable, never zero. Every
    ///         "owner only" call of this interface is authorized against its `owner()`.
    function settings() external view returns (address);

    /// @notice The pool's demand book (`IDemandBook`): the funding demands and their fills.
    ///         Immutable, never zero.
    function demandBook() external view returns (address);

    /// @notice The protocol registry (`IProtocolRegistry`). Immutable.
    /// @dev Holds what is the same for every pool and is stored on none: the Bulla DAO address,
    ///      the protocol fee recipient, the protocol's share of the tranche fees and of the idle
    ///      performance fee, and the DAO's allowlists of credit module implementations and idle
    ///      vault implementations. PoolCore and the other modules of the pool read a
    ///      value in the call that uses it. A fee share above
    ///      `ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS` is applied as that cap.
    function registry() external view returns (address);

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
    ///      measured on (`IDemandBook.postDemand`, "The cover").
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
    ///      in (`IDemandBook.postDemand`, "The cover").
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

    /// @notice Assets the pool can pay out now: its free cash, plus what the idle vault lets
    ///         PoolCore withdraw now (`idleVault.maxWithdraw`).
    /// @dev Free cash is the cash on PoolCore net of `totalPendingClaims` and of any asset that
    ///      was sent to PoolCore outside a pool call. Such an asset stays on PoolCore as cash:
    ///      PoolCore never parks it, lends it or pays it out, and no figure of the pool counts it
    ///      (invariant SOL-4). Free cash is therefore the lower of `cash - totalPendingClaims`
    ///      and `S + J - D - idleAssetsBooked`; the two are equal in a pool that received no
    ///      such transfer.
    function availableLiquidity() external view returns (uint256);

    /// @notice The most a credit module could draw now by each of the two checks of
    ///         `drawCapital`, funding demands left aside.
    /// @dev The demand book reads it to tell whether a demand can be filled and what it is
    ///      short of (`IDemandBook.demandShortfall`).
    /// @return liquidity `availableLiquidity()` minus the current value of every redemption
    ///         request that has matured and is not settled yet, floored at zero.
    /// @return juniorCover The largest `p` for which `juniorCapital * 10_000 >=
    ///         minJuniorRatioBps * (drawnCapital + p)`. `type(uint256).max` when the minimum
    ///         is 0.
    function drawHeadroom() external view returns (uint256 liquidity, uint256 juniorCover);

    /// @notice Status of a credit module, and when a PENDING module becomes activatable.
    function creditModuleStatus(address module) external view returns (CreditModuleStatus status, uint64 activatableAt);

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
    ///      wait before a request can settle and what `IFactoringLens.projectedDrawCapacity` tells borrowers;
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
    ///      Before either check and before any asset moves, PoolCore tells the demand book
    ///      of the draw (`IDemandBook.onDraw`), and a draw the book refuses reverts. A draw
    ///      outside a fill reverts `IDemandBook.DemandsOpen` while a funding demand is open that
    ///      can still be filled: the demands asked first, and no draw passes ahead of the
    ///      queue. Demands at the head that can no longer be filled (expired, or of a module
    ///      that is not ACTIVE) do not count and are removed by the call. Inside the fill of a
    ///      demand, the draws of the module being filled are subject to the same two checks
    ///      and may not exceed the demand's `amount` in total (`IDemandBook.DrawExceedsDemand`).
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
    ///      PoolCore takes no part in insurance; the pool only names the insurer
    ///      (`IPoolSettings.insurer`). A credit module that offers insurance counts the insurer's
    ///      payout in `principalReturned`; who may trigger that, and when, is the module's rule
    ///      (`IInvoiceFactoringModule`).
    ///
    ///      Interest routing (plan section 5):
    ///      - No reward distributor: the interest is split between the tranches by WaterfallMath and
    ///        added to tranche capital.
    ///      - With a reward distributor: the same split is computed and the interest is transferred
    ///        to it with `notifyReward(seniorAmount, juniorAmount)`. Tranche capital is unchanged.
    ///      The split applies `IPoolSettings.riskTransferBps` to the whole realized interest: Senior receives its
    ///      pro-rata share less `IPoolSettings.riskTransferBps` of that share, and Junior the rest. (The plan's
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
    // TrancheVault calls
    // ------------------------------------------------------------------

    /// @notice Books a deposit the calling TrancheVault has just transferred into PoolCore.
    /// @dev Caller must be one of the pool's TrancheVaults (`Unauthorized(caller, PoolRoles.TRANCHE_VAULT)`).
    ///      Reverts `TrancheNotOpen(SENIOR)` when the caller is the Senior vault and the Senior
    ///      tranche is not open (`IPoolSettings.seniorOpen`).
    ///      The vault transfers `assets` from the depositor to PoolCore, then calls this. The
    ///      vault's tranche capital rises by `assets - feeAssets`, and PoolCore credits `feeAssets`
    ///      to the fee escrow, the registry's `protocolTrancheFeeShareBps` of it (read in this
    ///      call, rounded down) to `Payees.PROTOCOL_FEE` and the rest to `Payees.ADMIN_FEE`,
    ///      approving the escrow for exactly that amount. Ends by settling matured redemption
    ///      requests, and
    ///      then by having the demand book fill the funding demands this deposit lets the pool
    ///      fill (`IDemandBook.fillForDeposit`, rules on `IDemandBook.postDemand`); a
    ///      fill that fails reverts this call, and the deposit with it. The vault mints the
    ///      deposit's shares before it calls this, so the deposit is complete and every price
    ///      is final when PoolCore settles and the demand book fills.
    /// @param assets Assets the vault transferred in, entry fee included.
    /// @param feeAssets Entry fee inside `assets`, computed by the vault from its `feeConfig`,
    ///        rounded up. At most `assets`.
    /// @param sender The caller of the vault's `deposit`; the fill fees of the demands this
    ///        deposit fills go to it.
    /// @param receiver Account the deposit's shares were minted to; cover shares go to it.
    /// @return coverShares Cover shares PoolCore had the vault mint to `receiver` for the
    ///         demands this deposit filled (`bookCover`). Zero when it earned no cover.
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
    ///        800, Junior 200, `IPoolSettings.riskTransferBps` 2_000, 50 of accrued interest (Senior's part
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
    ///      Ends, once the Junior shares are minted, by having the demand book fill the funding
    ///      demands this switch lets the pool fill (`IDemandBook.fillForSwitch`, rules on
    ///      `IDemandBook.postDemand`, "A switch from Senior to Junior").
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
    ///        keeps its place, as V2.2 does. A part whose realized value rounds down to zero is
    ///        not settled (`sharesSettled == 0`): no share is burned for zero assets because
    ///        liquidity ran out. A whole request whose value rounds down to zero is settled,
    ///        for zero assets, so that it does not hold up the requests behind it.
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
    // Demand book calls
    // ------------------------------------------------------------------

    /// @notice Books the cover of a filled funding demand: adds `coverAssets` to the capital of
    ///         `tranche` and has its vault mint the cover shares to `receiver`. Demand book
    ///         only (`Unauthorized(caller, PoolRoles.DEMAND_BOOK)`), inside a fill.
    /// @dev The one way the demand book changes the pool's books (invariant DMD-16). PoolCore
    ///      pulls `coverAssets` of `asset()` from the demand book, which approves it for
    ///      exactly that amount immediately before the call; capital of `tranche` rises by
    ///      `coverAssets` (`CapitalChangeReason.DEMAND_COVER`); and PoolCore calls the vault's
    ///      `mintForCover` for the shares a deposit of `coverAssets` with no entry fee would
    ///      mint at the vault's deposit price, rounded down. That is the price before the
    ///      fill: a draw moves no price. PoolCore works the shares out itself. The demand book
    ///      states assets and never shares, so it can add capital to a tranche and cannot
    ///      dilute it. A call with zero `coverAssets` does nothing and returns 0.
    ///
    ///      Reverts outside a fill that PoolCore started (`IDemandBook.fillForDeposit`,
    ///      `IDemandBook.fillForSwitch`, `IDemandBook.process`), and `TrancheHasNoValue` when the
    ///      tranche cannot be priced.
    /// @param tranche The tranche the deposit went into; JUNIOR for a switch.
    /// @param receiver Account the cover shares are minted to.
    /// @param coverAssets The cover, in assets.
    /// @return coverShares Shares minted to `receiver`.
    function bookCover(Tranche tranche, address receiver, uint256 coverAssets) external returns (uint256 coverShares);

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
    ///      PoolCore passes the call to the demand book (`IDemandBook.process`) with its caller
    ///      as the filler, so that this fill too runs inside a PoolCore call and under its
    ///      reentrancy lock.
    ///      Fills as `IDemandBook.postDemand` describes, with no cover; the fill fees go to the caller,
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

    /// @notice Moves free cash above `IPoolSettings.cashBufferTarget` into the idle vault, or pulls from the idle vault
    ///         to restore the buffer. Parks no more than the idle vault accepts
    ///         (`idleVault.maxDeposit`). No-op when nothing needs to move or nothing can.
    /// @dev The buffer is measured on free cash (`availableLiquidity`): cash net of
    ///      `totalPendingClaims` and of any asset sent to PoolCore outside a pool call, which is
    ///      never parked.
    /// @return assetsIn Assets parked in the idle vault.
    /// @return assetsOut Assets pulled from the idle vault.
    function rebalanceIdle() external returns (uint256 assetsIn, uint256 assetsOut);

    /// @notice Books idle-vault yield since the last harvest and takes the performance fee.
    /// @dev A positive yield, net of `IPoolSettings.idlePerformanceFeeBps`, is split between the tranches pro rata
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
    // Owner and DAO configuration (plan section 10). The owner is `IPoolSettings.owner()`, the DAO
    // `IProtocolRegistry.bullaDao()`. Every other setting of the pool is on `IPoolSettings`.
    // ------------------------------------------------------------------

    /// @notice Proposes a credit module. Owner only.
    /// @dev `module` must be a clone of an implementation the registry allows
    ///      (`IProtocolRegistry.isCreditModuleImplementationAllowed`, else `NotAllowlisted`) whose
    ///      `poolCore()` is this contract. The module becomes activatable after a timelock of
    ///      `changeDelay` (`immutableBounds`, at least 3 days) plus the queue's `noticePeriod` at
    ///      the time of this call: an LP has `changeDelay` to see the proposal and give notice,
    ///      and that notice matures before the module can draw. The number of modules is not
    ///      capped; the timelock and `retireCreditModule` bound it.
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
    /// @dev The current idle position must be fully withdrawn: the shares PoolCore holds of the
    ///      current idle vault must be worth nothing (`convertToAssets` of its balance is 0), else
    ///      `IdleVaultNotEmpty`. Shares worth nothing, which rounding in a vault can leave, do not
    ///      block the change and stay behind. `newIdleVault`
    ///      must be an EIP-1167 clone of an implementation the registry allows
    ///      (`IProtocolRegistry.isIdleVaultImplementationAllowed`) whose `poolCore()` is this
    ///      PoolCore (`IIdleVault`), else `NotAllowlisted`; and its `asset()` must be the pool
    ///      asset (`IdleVaultAssetMismatch`). Reverts `ZeroAddress` for the zero address: a pool
    ///      always has an idle vault, from its initialization, which makes the same checks.
    ///
    ///      Every pool has its own idle vault, and no two pools share one. A pool with no idle
    ///      strategy names a cash idle vault: a clone that holds the asset PoolCore parks in it
    ///      and returns it one for one. It has no yield and no loss, so a harvest books nothing.
    ///      PoolCore has no separate code path for such a pool: it parks, pulls and harvests as
    ///      with any idle vault.
    function setIdleVault(address newIdleVault) external;
}
