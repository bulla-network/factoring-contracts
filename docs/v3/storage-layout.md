# Storage layout per module

What state each V3.0 module owns, who may write it, and which fields are meant to share a slot. `ownership-map.md` says where every V2.2 variable went; this document is the same picture from the V3 side.

## Rules that apply to every module

1. **Clones, not proxies.** Every module is an EIP-1167 clone of a DAO-allowlisted implementation and is never upgraded. Slot numbers are therefore not part of the spec: no later version has to stay layout-compatible with this one. What is fixed is which module owns a variable, its type, and who writes it. Implementation tickets may reorder and pack as they see fit and record the result with `forge inspect <Contract> storageLayout` in their PR.
2. **"Immutable" means written once.** A clone has no constructor, so the plan's immutables are ordinary storage written in `initialize` and never again (invariant ACL-12). They are marked *init* below. Implementations disable initializers in their constructor.
3. **One owner of each fact.** No variable is duplicated across modules. A module that needs another module's value reads it through the interface. In particular `owner`, `bullaDao`, the fee recipients and the immutable bounds live only on PoolCore (PROVISIONAL(G20)).
4. **No accounting from balances.** No stored figure is derived from `balanceOf(address(this))` (invariant SOL-4).
5. **Packing groups** are suggestions for the fields read together on hot paths. Amounts are `uint256` in the interfaces; where a table shows a narrower type, the implementation must revert on overflow, not truncate.

Column "Writer" names the only functions that change the variable.

---

## PoolCore

Target size 8 to 10 KB. Implemented in DEV-3250 (skeleton) and DEV-3252.

### Wiring and bounds (init)

| Variable | Type | Notes |
| -- | -- | -- |
| `asset` | `IERC20` | |
| `seniorVault`, `juniorVault` | `address` | `juniorVault` is zero in a single-tranche pool |
| `queue` | `address` | |
| `rewardDistributor` | `address` | Zero in ACCUMULATING mode |
| `registry` | `address` | DAO allowlists; interface from DEV-3257 |
| `interestToken` | `address` | Equals `asset` in ACCUMULATING mode |
| `yieldMode` | `YieldMode` (`uint8`) | Packs with `interestToken` |
| `bounds` | `ImmutableBounds` (`uint64`, `uint16`, `uint16`, `uint16`) | One slot. The queue and the vaults read `maxNoticePeriod` and `maxFeeBps` from here |
| `creationTimestamp` | `uint64` | Packs with `bounds` |
| `poolName` | `string` | |

### Roles and recipients

| Variable | Type | Writer |
| -- | -- | -- |
| `owner` | `address` | `transferOwnership`, `renounceOwnership` (owner) |
| `bullaDao` | `address` | `setBullaDao` (DAO) |
| `adminFeeRecipient` | `address` | `setAdminFeeRecipient` (owner). Initialized to the owner |
| `protocolFeeRecipient` | `address` | `setProtocolFeeRecipient` (DAO). Initialized to the DAO |

### Configuration

| Variable | Type | Writer |
| -- | -- | -- |
| `idleVault` | `IERC4626` | `setIdleVault` (owner) |
| `rateModel` | `address` | `setRateModel` (owner). PROVISIONAL(G27) |
| `cashBufferTarget` | `uint256` | `setCashBufferTarget` (owner) |
| `minJuniorRatioBps` | `uint16` | `setMinJuniorRatioBps` (owner) |
| `idlePerformanceFeeBps` | `uint16` | `setIdlePerformanceFeeBps` (owner). Packs with `minJuniorRatioBps` |

### Accounting

| Variable | Type | Writer |
| -- | -- | -- |
| `trancheCapital[2]` | `uint128` each, one slot | `recordDeposit`, `settleRequest`, `returnCapital`, `realizeLoss`, `recoverLoss`, `harvestIdleYield` |
| `unrecoveredLoss[2]` | `uint128` each, one slot | `realizeLoss`, `recoverLoss` |
| `deployedPrincipal` | `uint128` | `drawCapital`, `returnCapital`, `realizeLoss` |
| `totalPendingClaims` | `uint128` | `settleRequest`, `payClaim`. Packs with `deployedPrincipal` |
| `idleAssetsBooked` | `uint256` | `rebalanceIdle`, `harvestIdleYield`, and any draw, settlement or claim that pulls from the idle vault |
| `deployedPrincipalOf` | `mapping(address module => uint256)` | `drawCapital`, `returnCapital`, `realizeLoss` |
| `pendingClaims` | `mapping(uint256 requestId => uint256)` | `settleRequest`, `payClaim` |

`trancheAccruedProfits(tranche)` is not stored: it is the waterfall split of the sum of `ICreditModule.accruedProfits()` over ACTIVE and PAUSED modules.

`trancheCapital` replaces four V2.2 counters (`totalDeposits`, `totalWithdrawals`, `paidInvoicesGain`, `impairmentLosses`) whose combination was the capital account. The subgraph rebuilds the breakdown from `TrancheCapitalChanged.reason`.

### Credit modules

| Variable | Type | Writer |
| -- | -- | -- |
| `creditModules` | `address[]` | `initialize`, `proposeCreditModule`. Append-only |
| `creditModuleInfo` | `mapping(address => { CreditModuleStatus status; uint64 activatableAt })` | `initialize`, `proposeCreditModule`, `activateCreditModule`, `setCreditModulePaused` |

### Guards

| Variable | Type | Notes |
| -- | -- | -- |
| initializer flag | `uint64` + `bool` | OpenZeppelin `Initializable` |
| reentrancy flag | transient | One guard shared by every state-changing entrypoint (invariant ACL-20) |

---

## TrancheVault

Target size 6 to 8 KB. One clone per tranche. Implemented in DEV-3250 (skeleton) and DEV-3252.

### Wiring (init)

| Variable | Type | Notes |
| -- | -- | -- |
| `poolCore` | `IPoolCore` | |
| `queue` | `address` | |
| `rewardHook` | `IRewardHook` | Zero in ACCUMULATING mode |
| `tranche` | `Tranche` (`uint8`) | Packs with `rewardHook` |
| `_asset` | `IERC20` | Same address as `IPoolCore.asset()`, kept for ERC-4626 `asset()` without an external call |
| `_underlyingDecimals` | `uint8` | Share decimals equal asset decimals, as V2.2 |
| `_name`, `_symbol` | `string` | |

### Share ledger

| Variable | Type | Writer |
| -- | -- | -- |
| `_balances` | `mapping(address => uint256)` | `_update` only |
| `_allowances` | `mapping(address => mapping(address => uint256))` | `approve`, `permit`, `transferFrom`, `requestRedeem` (allowance path) |
| `_totalSupply` | `uint256` | `_update` only |
| `_nonces` | `mapping(address => uint256)` | `permit` |

The EIP-712 domain separator is not cached in an immutable: an immutable would hold the implementation's address. It is computed from `address(this)` and `block.chainid` (`signature-policy.md`).

### Escrow, operators, idempotency

| Variable | Type | Writer |
| -- | -- | -- |
| `lockedShares` | `mapping(address owner => uint256)` | `requestRedeem`, `cancelRedeemRequest`, `burnForSettlement`, `releaseLocked` |
| `totalLockedShares` | `uint256` | Same four |
| `_operators` | `mapping(address controller => mapping(address operator => bool))` | `setOperator` |
| `_payoutSinks` | `mapping(address principal => mapping(address sink => bool))` | `setPayoutSink` |
| `_requestIdByKey` | `mapping(address owner => mapping(bytes32 key => uint256 requestId))` | `requestRedeem` with a non-zero key. PROVISIONAL(G24) |

### Compliance and fees

| Variable | Type | Writer |
| -- | -- | -- |
| `depositPermissions` | `Permissions` | `setDepositPermissions` (pool owner) |
| `redeemPermissions` | `Permissions` | `setRedeemPermissions` (pool owner) |
| `feeConfig` | `{ uint16 entryFeeBps; uint16 exitFeeBps }` | `setFees` (pool owner). Packs with `redeemPermissions` |

The vault stores no assets figure and no price: `totalAssets()` reads `IPoolCore.trancheCapital`.

---

## NoticeFifoQueue

Target size 6 to 8 KB. One clone per pool, serving both tranches (PROVISIONAL(G11)). Implemented in DEV-3253; DEV-3250 ships a zero-notice skeleton behind the same interface.

| Variable | Type | Writer |
| -- | -- | -- |
| `poolCore` (init) | `IPoolCore` | |
| `maxUnlockHorizon` (init) | `uint64` | Suggested 365 days. Packs with `noticePeriod` |
| `noticePeriod` | `uint64` | `setNoticePeriod` (pool owner) |
| `nextRequestId` | `uint256` | `requestRedeem`. Starts at 1; 0 means "no request" everywhere |
| `requests` | `mapping(uint256 requestId => Request)` | `requestRedeem`, `settleMatured`, `cancelRedeemRequest` |
| `buckets` | `mapping(Tranche => mapping(uint256 day => Bucket))` | `requestRedeem`, `settleMatured`, `cancelRedeemRequest` |
| `occupancy` | `mapping(Tranche => mapping(uint256 wordIndex => uint256))` | Same three. Bit `day % 256` of word `day / 256` (PROVISIONAL(G16)) |
| `totalPendingShares` | `uint256[2]` | Same three |
| `_activeRequests` | `mapping(address owner => EnumerableSet.UintSet)` | Same three |

```
struct Request {            // 3 slots
    address owner;          // slot 0
    uint64  submittedAt;    // slot 0
    Tranche tranche;        // slot 0
    address controller;     // slot 1
    uint64  matureAt;       // slot 1
    uint128 pendingShares;  // slot 2
    uint128 settledShares;  // slot 2
}

struct Bucket {
    uint256[] requestIds;     // insertion order
    uint256   head;           // index of the first request not yet fully settled or cancelled
    uint256   scheduledShares;// sum of pendingShares of the requests in this bucket
}
```

Notes for DEV-3253:

- A cancelled request is not removed from `requestIds`; settlement skips entries with `pendingShares == 0` and advances `head`. That keeps cancel O(1).
- `pendingSharesMaturingBy(tranche, T)` walks the set bits of `occupancy` up to `T / 1 days` and sums `scheduledShares`. It counts the whole bucket of `T`'s own day, so it can overstate what matures by `T` by at most one day's requests. Every consumer (`projectedAvailableCapital`, the funding guardrail) errs on the safe side as a result.
- The queue holds no shares and no assets, and stores no price. A request's claimable proceeds are `IPoolCore.pendingClaims(requestId)`.
- A request leaves `_activeRequests[owner]` when it has no pending shares and no unclaimed proceeds (`RedeemRequestClosed`). Its `Request` record stays readable.

V2.2's `maxQueueSize`, `activeQueueLength` and the single `queue` array with its `head` are gone (`ownership-map.md`).

---

## RewardDistributor

Target size 5 to 6 KB. One clone per DISTRIBUTING pool; none in ACCUMULATING mode. Implemented in DEV-3254.

| Variable | Type | Writer |
| -- | -- | -- |
| `poolCore` (init) | `IPoolCore` | |
| `interestToken` (init) | `IERC20` | |
| `minStreamDuration`, `maxStreamDuration` (init) | `uint64` each | |
| `streamDuration` | `uint64` | `setStreamDuration` (pool owner). Packs with the two bounds |
| `autoCompoundAllowed` | `bool` | `setAutoCompoundAllowed` (pool owner) |
| `_compounders` | `mapping(address => bool)` | `setCompounder` (pool owner) |
| `streams` | `mapping(address vault => Stream)` | `notifyReward`, and the checkpoint run by `onShareBalanceChanged`, `claim`, `claimFor` |
| `accounts` | `mapping(address vault => mapping(address account => Account))` | The same checkpoint |
| `totalAccruedUnclaimed` | `uint256` | The checkpoint (up), `claim` and `claimFor` (down) |
| `totalUnstreamed` | `uint256` | `notifyReward` (up), the checkpoint (down) |

```
struct Stream {
    uint256 rewardPerShareStored; // RAY (1e27) per share
    uint256 rewardRate;           // interest token per second, RAY-scaled
    uint64  periodFinish;
    uint64  lastUpdateTime;
}

struct Account {
    uint256 rewardPerSharePaid;   // RAY
    uint256 accrued;              // interest token, unclaimed
}
```

The distributor reads share balances and supply from the vaults; it stores neither. A deposit warmup, if DEV-3254 builds one, adds per-account state here (PROVISIONAL(G23)).

---

## InvoiceFactoringModule

Target size 10 to 12 KB. Carved out of `BullaFactoringV2_2` in DEV-3250, completed in DEV-3256. Its storage is the V2.2 invoice state, moved without change of type or meaning so that `FeeCalculations` and `ApprovalPacking` need no edit.

### Carried from V2.2 unchanged

| Variable | Type | Notes |
| -- | -- | -- |
| `underwriter` | `address` | Per credit module |
| `invoiceProviderAdapter` | `IInvoiceProviderAdapterV3` | Type changes; the adapter is V3 |
| `factoringPermissions` | `Permissions` | |
| `protocolFeeBps`, `adminFeeBps`, `targetYieldBps` | `uint16` each | |
| `approvalDuration` | `uint256` | |
| `approvedInvoices` | `mapping(uint256 => InvoiceApproval)` | Struct unchanged; its insurance fields are unused. PROVISIONAL(D1) |
| `originalCreditors` | `mapping(uint256 => address)` | |
| `_activeInvoices` | `EnumerableSet.UintSet` | |
| `activeInvoicesVersion` | `uint256` | |
| `totalPerSecondInterestRateRay`, `lastCheckpointTimestamp`, `accruedProfitsAtCheckpointRay` | as V2.2 | Read through `ICreditModule.accruedProfits()` |
| `capitalAtRiskPlusWithheldFees` | `uint256` | Read through `ICreditModule.deployedPrincipal()` (invariant INV-1) |
| `withheldFees` | `uint256` | The withheld cash sits in the module |
| `protocolFeeBalance`, `adminFeeBalance` | `uint256` each | PROVISIONAL(D3) |

### New or changed in V3

| Variable | Type | Notes |
| -- | -- | -- |
| `poolCore` (init) | `IPoolCore` | |
| `writeOffBackstop` (init) | `uint64` | PROVISIONAL(D1) |
| `writeOffInfo` | `mapping(uint256 invoiceId => WriteOffInfo)` | Replaces `impairmentInfo`: principal written off, amount paid at write-off, amount recovered since. PROVISIONAL(D1) |
| `_writtenOffInvoices` | `EnumerableSet.UintSet` | Replaces the `impairedInvoices` array. PROVISIONAL(D1) |
| `seizedCollateral` | `mapping(uint256 invoiceId => CollateralInfo)` | Plan section 3B |

### Removed

`insurer`, `insuranceFeeBps`, `impairmentGrossGainBps`, `recoveryProfitRatioBps`, `insuranceBalance` (PROVISIONAL(D1)); `gracePeriodDays` (dead state in V2.2); everything that moved to PoolCore or the vault.

The module holds cash: the withheld part of each active invoice, the two fee balances, and payments in transit between a debtor's payment and reconciliation (invariant INV-2). It holds no pool capital otherwise; principal drawn for an invoice is paid out in the same call.

---

## Modules without state of their own

| Module | State |
| -- | -- |
| `WaterfallMath`, `FeeCalculations`, `ApprovalPacking` | Libraries; none |
| `FixedSpreadRateModel` | Its parameters, fixed at deployment; shared by pools |
| `FactoringLens` | None; stateless reader (DEV-3257) |
| `PoolFactory` | Carried from the V2.1 factory per `ownership-map.md`, plus the implementation and idle-vault allowlists (`registry`). Defined in DEV-3257 |
| Idle ERC-4626 vault | External contract; PoolCore holds its shares and books their value in `idleAssetsBooked` |
