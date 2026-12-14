// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IV3Errors} from "./IV3Errors.sol";
import {Tranche} from "./V3Types.sol";

/// @title IDemandBook
/// @notice The funding demands of a V3 pool: the queue of capital its credit modules are waiting
///         for, and the fills that a deposit, a switch from Senior to Junior or a keeper call
///         pays out of it. The rules are on `postDemand`. Invariants: docs/v3/invariants.md,
///         group DMD.
/// @dev One demand book per pool, an EIP-1167 clone the factory wires to that pool's PoolCore.
///      Every pool has one (`IPoolCore.demandBook`, never zero); a pool whose modules post no
///      demand has an empty one.
///
///      Why it is a contract of its own. The queue, the planning of the fills, the cover
///      arithmetic and the calls to the credit modules are a large part of the pool's code and
///      none of them is custody or capital accounting. PoolCore keeps those two and stays under
///      the contract size limit; the demand book holds the rest and no asset.
///
///      What it can do to the pool is narrow (invariant DMD-16):
///      - it holds no asset between two calls. In a fill it pulls the `charge` from the credit
///        module, pays the fill fee to the filler and gives the cover to PoolCore, in one call;
///      - it changes the pool's books in one way, `IPoolCore.bookCover`: PoolCore pulls the cover
///        assets from the book, adds them to a tranche's capital and has the vault mint shares
///        for them at the deposit price. PoolCore works the shares out itself, so the book can
///        add capital to a tranche and can never dilute it;
///      - it cannot draw, and a draw it refuses (`onDraw`) is a draw PoolCore does not make.
///
///      Who calls it. Credit modules post and cancel demands, the pool owner removes one and
///      sets the three demand settings, anyone reads, and the vaults read the two previews.
///      Only PoolCore starts a fill (`fillForDeposit`, `fillForSwitch`, `process`), always
///      inside one of its own calls, so the pool's reentrancy lock covers every fill. PoolCore
///      itself never calls a credit module to fill a demand: the demand book does.
///
///      The owner is the pool's (`IPoolSettings.owner`), and the status of a credit module is
///      PoolCore's (`IPoolCore.creditModuleStatus`).
interface IDemandBook is IV3Errors {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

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
    /// @param fillGas Gas the demand book gives the module's `previewFillDemand`, and then its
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
    ///      `IPoolCore.processDemands`; in a deposit or a switch such a fill reverts the call instead.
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

    // ------------------------------------------------------------------
    // Events (indexed by the subgraph)
    // ------------------------------------------------------------------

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
    ///        or `switchToJunior`, or of `IPoolCore.processDemands`.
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

    event DemandFillFeeChanged(uint256 oldFee, uint256 newFee);

    event MaxDemandLifetimeChanged(uint64 oldLifetime, uint64 newLifetime);

    event DemandGasBudgetChanged(uint256 oldBudget, uint256 newBudget);

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice The PoolCore this demand book serves. Immutable.
    function poolCore() external view returns (address);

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
    ///         and only `IPoolCore.processDemands` does.
    function demandGasBudget() external view returns (uint256);

    /// @notice What the oldest open demand is missing to be filled, in assets.
    /// @dev Both figures are capital the pool must gain, after any entry fee. They are zero
    ///      when the demand can be filled now, and when no demand is open.
    /// @return demandId The oldest open demand, or 0.
    /// @return liquidity Liquidity short of what `IPoolCore.drawCapital(amount)` needs: any deposit
    ///         brings it.
    /// @return juniorCapital Junior capital short of the Junior minimum after such a draw: only
    ///         capital entering Junior brings it.
    function demandShortfall()
        external
        view
        returns (uint256 demandId, uint256 liquidity, uint256 juniorCapital);

    /// @notice Cover shares a deposit of `assets` into `tranche` made now would earn: what
    ///         `IPoolCore.recordDeposit` would return for it. The vault's `previewDeposit` adds them to
    ///         the deposit's own shares.
    /// @dev The rule is on `postDemand`, "The preview". Reverts only
    ///      `InsufficientGasForFill`, as the deposit would. Zero when no demand is open, when
    ///      the deposit would leave the oldest demand short, and when that demand could
    ///      already be filled without it.
    /// @param tranche The tranche deposited into.
    /// @param assets Assets of the deposit, entry fee included.
    /// @param feeAssets Entry fee inside `assets`, as the vault would pass it to
    ///        `IPoolCore.recordDeposit`.
    function previewCoverShares(Tranche tranche, uint256 assets, uint256 feeAssets)
        external
        view
        returns (uint256 coverShares);

    /// @notice Junior cover shares a switch from Senior to Junior moving `capitalMoved` made
    ///         now would earn: the second value `IPoolCore.switchTranche` would return for it. The
    ///         Senior vault's `previewSwitchToJunior` adds them to the shares of the switch.
    /// @dev By the same rule as `previewCoverShares` (`postDemand`, "The preview"), and with
    ///      the same one revert. Zero unless the Junior minimum is what holds the oldest
    ///      demand back and the switch brings enough Junior capital.
    /// @param capitalMoved Realized value of the Senior shares the switch would burn.
    function previewSwitchCoverShares(uint256 capitalMoved) external view returns (uint256 coverShares);

    // ------------------------------------------------------------------
    // Credit module calls
    // ------------------------------------------------------------------

    /// @notice Posts a funding demand for `amount` assets. Credit module only.
    /// @dev Caller must be an ACTIVE credit module (`IPoolCore.CreditModuleNotActive`). Reverts
    ///      `ZeroAmount` for a zero `amount`, and
    ///      `ParameterOutOfBounds` when `maxCoverBps > 10_000`, `expiry <= block.timestamp` or
    ///      `expiry > block.timestamp + maxDemandLifetime`. Moves no asset and changes no
    ///      capital and no price. Ids rise by one from 1, in posting order.
    ///
    ///      Order. Demands are filled oldest first and none is passed over: a demand is filled
    ///      only when every older one has left the queue. And the queue comes before any
    ///      direct draw: while a demand is open, no credit module can draw outside a fill
    ///      (`IPoolCore.drawCapital`, `DemandsOpen`). The capital that arrives goes to the demands in
    ///      the order they asked. So that one demand the pool cannot fill does not hold back
    ///      the others for long, a demand lives at most `maxDemandLifetime`, its module can
    ///      cancel it, and the pool owner can remove it (`removeDemand`).
    ///
    ///      When a demand can be filled. When `IPoolCore.drawCapital(amount)` by its module would pass
    ///      its two checks now: the liquidity not held for matured redemption requests, and
    ///      the Junior minimum. `demandShortfall` reports what is missing.
    ///
    ///      Who fills it. The demand book, when PoolCore calls it: at the end of
    ///      `IPoolCore.recordDeposit`, so with every deposit into either vault (`fillForDeposit`), at
    ///      the end of `IPoolCore.switchTranche`, so with every switch from Senior to Junior
    ///      (`fillForSwitch`), and in `IPoolCore.processDemands`, which anyone can call (`process`).
    ///      There is no call to fill a demand: an investor deposits or switches as always, and
    ///      a fill always runs inside a call to PoolCore.
    ///
    ///      A fill, of the oldest demand, in this order:
    ///      1. The demand book works out the cover (below) and calls
    ///         `ICreditModule.fillDemand(demandId, charge)` on the demand's module, with
    ///         `fillGas` gas. `charge` is the cover plus the demand's `fillFee`.
    ///      2. In that call the module funds its borrower as it would in a direct funding,
    ///         except that the borrower receives `charge` less. It draws with `IPoolCore.drawCapital`:
    ///         more than zero, and at most `amount` in total.
    ///      3. The demand book pulls `charge` assets from the module and hands the cover to
    ///         PoolCore (`IPoolCore.bookCover`), which pulls it from the book, adds it to the
    ///         capital of the tranche the deposit went into
    ///         (`IPoolCore.CapitalChangeReason.DEMAND_COVER`) and has that vault mint the cover
    ///         shares to the deposit's receiver (`ITrancheVault.mintForCover`).
    ///      4. The demand book pays the `fillFee` to the filler: the account whose call triggered the
    ///         fill.
    ///      The demand leaves the queue and `DemandFilled` is emitted. `surplus` (invariant
    ///      SOL-1) does not change: cash falls by the draw less the cover, drawn capital rises
    ///      by the draw and tranche capital by the cover.
    ///
    ///      A deposit plans its fills before it makes any. Once its capital is booked and its
    ///      shares are minted, the demand book walks the open demands, oldest first, and asks the
    ///      module of each one the deposit can fill what the fill would draw:
    ///      `ICreditModule.previewFillDemand(demandId, charge)`, with `fillGas` gas. An answer
    ///      of 0, or a call that reverts, means the funding would fail: the demand is removed
    ///      (`DemandRemoved`, `WOULD_FAIL`) without a call to `fillDemand`. Any other answer
    ///      puts the fill in the plan, and the walk goes on with the liquidity and the
    ///      capital the pool will have after it. Every module so answers on the state before
    ///      the first fill, which is the state it answers on for the vault's
    ///      `previewDeposit`. The demand book then makes the planned fills, in order. A demand whose
    ///      invoice was paid, cancelled or refused since it was posted therefore never makes
    ///      a deposit fail.
    ///
    ///      A fill is all or nothing, and in a deposit or a switch one that fails reverts the
    ///      whole call. A fill fails when the module reverts, draws another amount than it
    ///      answered, or leaves the demand book unable to pull the charge. A deposit therefore mints
    ///      exactly what the vault's `previewDeposit` returned for it, or reverts, as
    ///      ERC-4626 requires ("The preview"). The price: a demand whose module answers yes
    ///      and whose fill fails blocks every deposit and switch that would fill it, until it
    ///      expires, its module cancels it or the pool owner removes it (`removeDemand`). A
    ///      correct module never answers yes to a fill that then fails for a reason it could
    ///      read. It can still happen between two demands: the first, once funded, makes the
    ///      second fail, by using up a limit of the underwriter module for instance. Every
    ///      deposit that would fill both then reverts; one that fills the first alone goes
    ///      through, and the second is removed on its module's next answer.
    ///      `IPoolCore.processDemands` has nothing to preview: it asks each module right before its
    ///      fill, and does not revert on a failed fill. Everything the fill did is undone and
    ///      the demand is removed (`FILL_FAILED`), which is how anyone clears such a demand
    ///      once the pool has the capital for it.
    ///      Gas. The demand book asks a module, and starts a fill, only with `fillGas` gas left for
    ///      the call, and reverts the whole call otherwise (`InsufficientGasForFill`), so
    ///      that nobody can have a demand removed by sending too little gas.
    ///
    ///      The fill fee. A funding runs inside someone else's deposit, and that depositor
    ///      pays its gas. The fee repays it: a flat amount per demand, in the pool asset, set
    ///      by the pool owner (`setDemandFillFee`) and fixed for a demand when it is posted.
    ///      The borrower pays it out of its advance, as it pays the cover. The filler is the
    ///      caller of the vault's `deposit` or `switchToJunior`, or the caller of
    ///      `IPoolCore.processDemands`. A fee the demand book cannot pay reverts the whole call and is not a
    ///      failed fill, so an account that cannot receive the asset cannot have a demand
    ///      removed.
    ///
    ///      A demand is removed without a call to its module when it has expired
    ///      (`EXPIRED`) and when its module is no longer ACTIVE (`MODULE_NOT_ACTIVE`).
    ///
    ///      While a fill runs, PoolCore, the vaults, the queue and the demand book accept one
    ///      call only: `IPoolCore.drawCapital` from the module being filled. The two calls PoolCore
    ///      and the demand book make to each other for the fill are part of it (`onDraw`,
    ///      `IPoolCore.bookCover`). The deposit that triggered the fill is
    ///      complete before the fill starts: its capital is booked and its shares are minted.
    ///
    ///      The cover. A deposit of `x` assets into a vault bears, on entry,
    ///        entryCost(x) = fee(x) + (x - fee(x)) * (A + E) / (C + A + E)
    ///      where `fee(x)` is the vault's entry fee, `C` the tranche's capital, `A` its
    ///      accrued, unrealized interest (`IPoolCore.trancheAccruedInterest`) and `E` its
    ///      `IPoolCore.expectedRecovery`: the entry fee, and the deposit's share of the interest that
    ///      accrued and of the recoveries the deposit price counts on. It is the distance
    ///      between the deposit price and the realized share price (`IPoolCore.unrecoveredLoss`, "Two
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
    ///      `IPoolCore.processDemands` there is no deposit and the cover is 0.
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
    ///      entry fee and keeps its accrued interest (`IPoolCore.switchTranche`): its cover is a reward
    ///      for taking the first loss, of the size a Junior deposit filling the same demand
    ///      would have earned. The
    ///      cover shares are Junior shares, minted to the switch's receiver.
    ///
    ///      How many. Each demand states the rough gas cost of its funding (`fillGas`), and
    ///      the pool owner sets a budget (`demandGasBudget`). One deposit or switch fills
    ///      demands for as long as the sum of their `fillGas` stays within the budget, and
    ///      stops at the first that would exceed it; that one waits for the next deposit or
    ///      for `IPoolCore.processDemands`, which is bounded by its own argument and not by the budget.
    ///      A demand counts for its `fillGas` whether it is filled or removed on its module's
    ///      answer, and the module is given that much gas for its answer and again for the
    ///      fill. A deposit can therefore fund several invoices, and what it can cost in gas
    ///      is known in advance: at most twice the budget.
    ///
    ///      The preview. `previewCoverShares` returns the cover shares a deposit made now
    ///      would earn, and the vault's `previewDeposit` includes them. The demand book walks the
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

    // ------------------------------------------------------------------
    // PoolCore calls
    // ------------------------------------------------------------------

    /// @notice Fills the funding demands a deposit lets the pool fill. PoolCore only
    ///         (`Unauthorized(caller, PoolRoles.POOL_CORE)`), at the end of
    ///         `IPoolCore.recordDeposit`.
    /// @dev By the rules of `postDemand`: plans the fills, removes the demands whose module
    ///      answers that the funding would fail, makes the planned fills and reverts if one
    ///      of them fails. Mints nothing itself: the cover shares are minted by the vault, on
    ///      PoolCore's call (`IPoolCore.bookCover`).
    /// @param tranche The tranche deposited into.
    /// @param assets Assets of the deposit, entry fee included.
    /// @param feeAssets Entry fee inside `assets`.
    /// @param filler The caller of the vault's `deposit`: the fill fees go to it.
    /// @param receiver Account the deposit's shares were minted to: the cover shares go to it.
    /// @return coverShares Cover shares minted to `receiver`: what `previewCoverShares`
    ///         returned for the same deposit on the same state.
    function fillForDeposit(Tranche tranche, uint256 assets, uint256 feeAssets, address filler, address receiver)
        external
        returns (uint256 coverShares);

    /// @notice Fills the funding demands a switch from Senior to Junior lets the pool fill.
    ///         PoolCore only, at the end of `IPoolCore.switchTranche`.
    /// @dev As `fillForDeposit`, by the rule of `postDemand`, "A switch from Senior to
    ///      Junior".
    /// @param capitalMoved Capital the switch moved into Junior.
    /// @param filler The investor switching: the fill fees go to it.
    /// @param receiver Account the Junior shares of the switch were minted to: the Junior
    ///        cover shares go to it.
    /// @return coverShares Junior cover shares minted to `receiver`: what
    ///         `previewSwitchCoverShares` returned for the same switch on the same state.
    function fillForSwitch(uint256 capitalMoved, address filler, address receiver)
        external
        returns (uint256 coverShares);

    /// @notice Does the work of `IPoolCore.processDemands`, whose rules are stated there. PoolCore
    ///         only.
    /// @param maxDemands The most demands to visit.
    /// @param filler The caller of `IPoolCore.processDemands`: the fill fees go to it.
    /// @return filled Demands filled.
    /// @return removed Demands removed.
    function process(uint256 maxDemands, address filler) external returns (uint256 filled, uint256 removed);

    /// @notice Tells the demand book that credit module `module` is drawing `principal`.
    ///         PoolCore only, in every `IPoolCore.drawCapital`, before any asset moves.
    /// @dev Outside a fill: removes the demands at the head of the queue that can no longer
    ///      be filled (expired, or of a module that is not ACTIVE), then reverts `DemandsOpen`
    ///      if a demand is still open. Inside a fill: reverts `Unauthorized` unless `module`
    ///      is the module being filled, and `DrawExceedsDemand` when the draws of the fill
    ///      would exceed the demand's `amount`; otherwise adds `principal` to what the fill
    ///      has drawn. The two checks of `IPoolCore.drawCapital` itself stay with PoolCore.
    function onDraw(address module, uint256 principal) external;

    // ------------------------------------------------------------------
    // Owner configuration. The owner is `IPoolSettings.owner()`.
    // ------------------------------------------------------------------

    /// @notice Removes an open demand. Pool owner only.
    /// @dev The owner's way to clear a demand that holds the queue back. Reverts
    ///      `DemandNotOpen` when the demand is not open. Emits `DemandRemoved` with
    ///      `REMOVED_BY_OWNER`.
    function removeDemand(uint256 demandId) external;

    /// @notice Sets `demandGasBudget`. Owner only. Sized to the gas of the credit modules'
    ///         fundings: a budget below a module's `fillGas` leaves that module's demands to
    ///         `IPoolCore.processDemands`.
    function setDemandGasBudget(uint256 newBudget) external;

    /// @notice Sets `maxDemandLifetime`. Owner only. Takes effect for demands posted from now
    ///         on; an open demand keeps its `expiry`.
    function setMaxDemandLifetime(uint64 newLifetime) external;

    /// @notice Sets `demandFillFee`. Owner only. Takes effect for demands posted from now on;
    ///         an open demand keeps its fee.
    function setDemandFillFee(uint256 newFee) external;
}
