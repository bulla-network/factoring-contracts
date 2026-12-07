# Factoring Contracts V3.0: interface and invariant spec

This directory is the V3.0 spec freeze (DEV-3248). Implementation tickets build against it. The architecture itself is the plan: the `content` of the Linear project "Factoring Contracts V3". This spec does not repeat the plan; it fixes the points the plan leaves open enough for two people to implement differently.

Interfaces are expected to change under pressure from the carve (DEV-3250) and the prototypes (DEV-3258). A change goes through a PR against the interface file and the matching line of this spec, until the audit code freeze.

## Contents

| File | What it fixes |
| -- | -- |
| `../../contracts/interfaces/` | The V3 Solidity interfaces (list below) |
| [`decisions.md`](decisions.md) | The five decisions that are Ben's, with options, cost and a recommendation each |
| [`plan-gaps.md`](plan-gaps.md) | Every point where the plan is silent or two sections disagree, and the reading this spec took |
| [`invariants.md`](invariants.md) | The invariant spec: seven groups, one numbered invariant per line |
| [`storage-layout.md`](storage-layout.md) | State owned by each module |
| [`errors-and-events.md`](errors-and-events.md) | Error catalog and the events the subgraph indexes, with the V2.2 to V3 event mapping |
| [`signature-policy.md`](signature-policy.md) | `SignatureChecker` / ERC-1271 policy |
| [`v2-equivalence.md`](v2-equivalence.md) | The V2-equivalence configuration and the behaviours that still differ from V2.2 |
| [`ownership-map.md`](ownership-map.md) | Every V2.2 state variable and function, assigned to a V3 module or removed (generated; source is `ownership-map.json`) |
| `tools/ownership_map.py` | Builds and checks the ownership map from the compiler output |

## What is provisional, and how to find it

Two tags mark everything that is not settled. Both appear in the interface NatSpec and in these documents.

- `PROVISIONAL(D1)` to `PROVISIONAL(D5)`: depends on one of Ben's five decisions. The interfaces are written against the recommended option.
- `PROVISIONAL(G1)` to `PROVISIONAL(G28)`: the plan is silent or inconsistent and this spec picked a reading. Each is one entry in `plan-gaps.md`.

```
grep -rn "PROVISIONAL(D" contracts/interfaces docs/v3
grep -rn "PROVISIONAL(G" contracts/interfaces docs/v3
```

## Interfaces

| File | Type | Implemented by | Ticket |
| -- | -- | -- | -- |
| `IPoolCore.sol` | `IPoolCore` | `PoolCore` | DEV-3250, DEV-3252 |
| `ITrancheVault.sol` | `ITrancheVault` | `TrancheVault` | DEV-3250, DEV-3252 |
| `IRedemptionQueueV3.sol` | `IRedemptionQueueV3` | `NoticeFifoQueue`, later `EpochQueue` | DEV-3253 |
| `IRewardHook.sol` | `IRewardHook` | `RewardDistributor` | DEV-3254 |
| `IRewardDistributor.sol` | `IRewardDistributor` | `RewardDistributor` | DEV-3254 |
| `ICreditModule.sol` | `ICreditModule` | `InvoiceFactoringModule`, later `TapCreditModule` | DEV-3250, DEV-3256 |
| `IRateModel.sol` | `IRateModel` | `FixedSpreadRateModel`, later `AdaptiveSpreadRateModel` | DEV-3256 |
| `IInvoiceProviderAdapterV3.sol` | `IInvoiceProviderAdapterV3` | the V3 BullaClaim adapter | DEV-3256 |
| `IV3Errors.sol` | `IV3Errors` | inherited by every module interface | |
| `V3Types.sol` | enums, `ComplianceReason` | | |

### Naming, and how the carve reconciles it with V2.2

`contracts/interfaces/` already holds the V2.2 `IRedemptionQueue` (`IRedemptionQueue.sol`) and `IInvoiceProviderAdapterV2` (`IInvoiceProviderAdapter.sol`). V2.2 contracts compile against both, and `script/PreDeployChecks.s.sol` reads the compiled `IInvoiceProviderAdapterV2` artifact. Neither file is touched. The V3 versions use new file names and new type names, so no source file, type or build artifact collides.

- **Queue.** The V3 interface is `IRedemptionQueueV3` in `IRedemptionQueueV3.sol`. When DEV-3250 has moved the V2.2 `RedemptionQueue.sol` and its interface to the frozen reference copy under `test/reference/v2_2/` and nothing under `contracts/` imports the V2.2 interface any more, it deletes `contracts/interfaces/IRedemptionQueue.sol` and renames the V3 file and type to `IRedemptionQueue`, the name the plan uses. The rename changes no ABI: interface names are not part of selectors.
- **Adapter.** The V3 interface is `IInvoiceProviderAdapterV3` in `IInvoiceProviderAdapterV3.sol` and keeps that name. Adapters are already versioned by name. DEV-3250 leaves `IInvoiceProviderAdapter.sol` in place for as long as the pre-deploy checks and V2.2 pool records on `main` read its artifact (the scoping work is in that ticket), and deletes it after.
- **Invoice module.** There is no `IInvoiceFactoringModule` in this PR, on purpose. The carve derives it in place from `IBullaFactoring.sol` by removing the vault and insurance members, so the structs that the audited `FeeCalculations` and `ApprovalPacking` libraries take as parameters keep their types and those libraries need no edit. What V3 adds to that module is listed under "InvoiceFactoringModule surface" below.

## Module contracts and who calls whom

Each arrow is a call. Nothing else crosses a module boundary.

```
investor / feeder / marketplace / agent
        |
        v
  TrancheVault  --recordDeposit----------------------------->  PoolCore
        |                                                       ^  |  ^
        | requestRedeem / cancelRedeemRequest / claim           |  |  | drawCapital / returnCapital
        v                                                       |  |  | realizeLoss / recoverLoss
  RedemptionQueue  --settleRequest / payClaim-------------------+  |  |
        ^                                                          |  CreditModule <--> borrower
        +----------settleMatured-----------------------------------+
                                                                   |
  TrancheVault  <--burnForSettlement / releaseLocked / mintFeeShares
  RewardDistributor  <--notifyReward (DISTRIBUTING only)-----------+
  RewardDistributor  <--onShareBalanceChanged-- TrancheVault (DISTRIBUTING only)
  idle ERC-4626 vault <--deposit / withdraw------------------------+
```

Trust is by address, fixed at clone initialization: PoolCore accepts `recordDeposit` only from its vaults, `settleRequest` and `payClaim` only from its queue, and the four capital calls only from registered credit modules. A vault accepts its three privileged calls only from PoolCore. The queue accepts requests, cancels and claims only from the pool's vaults and `settleMatured` only from PoolCore.

Roles are stored once, on PoolCore: `owner` and `bullaDao`. Every module authorizes against them by reading PoolCore. The `underwriter` belongs to the credit module (PROVISIONAL(G20)).

### Deposit

1. The depositor calls `ITrancheVault.deposit(assets, receiver)`. The vault checks `depositPermissions` for the caller and the receiver, prices the shares with `previewDeposit`, and transfers `assets` from the caller to PoolCore.
2. The vault calls `IPoolCore.recordDeposit(assets)`. PoolCore raises the tranche's capital, then settles matured redemption requests with the new liquidity.
3. The vault mints the shares (and, if `entryFeeBps != 0`, the fee shares).

### Redemption

1. **Request.** The owner (or its operator) calls `ITrancheVault.requestRedeem`. The vault checks `redeemPermissions`, raises `lockedShares[owner]` and calls `IRedemptionQueueV3.requestRedeem`, which assigns the request id and `matureAt`. Shares do not move.
2. **Settle.** Anyone calls `IPoolCore.processRedemptions(maxRequests)`; deposits, repayments and recoveries call it too. PoolCore calls `IRedemptionQueueV3.settleMatured`, and for each matured request the queue calls `IPoolCore.settleRequest`. PoolCore asks the vault to burn the locked shares at the realized price and moves the assets into `pendingClaims[requestId]`.
3. **Claim.** The controller (or its operator) calls `ITrancheVault.claimRedeem(requestId, receiver)`. The vault checks the receiver rule and `redeemPermissions`, then calls `IRedemptionQueueV3.claim`, which calls `IPoolCore.payClaim`.

With `noticePeriod == 0`, liquidity and nothing queued ahead, step 2 happens inside step 1, and `ITrancheVault.redeem` / `withdraw` do all three steps in one call.

### Credit

1. **Draw.** The credit module calls `IPoolCore.drawCapital(principal, expectedMaturity)` and receives `principal`. For an invoice, `principal` is `fundedAmountGross`; the module pays `fundedAmountNet` to the factorer and keeps the withheld fees.
2. **Repay.** The module calls `IPoolCore.returnCapital(principal, interestToken, realizedInterest)`. PoolCore pulls both amounts, routes the interest by yield mode and settles matured redemptions.
3. **Loss.** The module calls `IPoolCore.realizeLoss(principalLoss)`. Junior capital absorbs it first, then Senior.
4. **Recovery.** The module calls `IPoolCore.recoverLoss(recoveredAssets)`. Senior's recorded loss is restored first, then Junior's.

## InvoiceFactoringModule surface

The carve moves the invoice logic of `BullaFactoringV2_2` into `InvoiceFactoringModule` without rewriting it (DEV-3250). `ownership-map.md` lists every V2.2 symbol that moves there. V3 adds or changes the following; DEV-3250 and DEV-3256 add them to the module's interface.

| Function | Access | Purpose | Depends on |
| -- | -- | -- | -- |
| `poolCore()`, `accruedProfits()`, `deployedPrincipal()` | view | `ICreditModule` | |
| `writeOffInvoice(invoiceId)` | underwriter or pool owner once `block.timestamp > impairmentDate`; anyone once `block.timestamp > impairmentDate + writeOffBackstop` | Removes the invoice from the active set, marks the claim impaired through the adapter's impair target, and calls `IPoolCore.realizeLoss` with the principal not covered by payments received since funding | PROVISIONAL(D1) |
| `reconcileSingleInvoice(invoiceId)` on a written-off invoice | permissionless, callback | Pays amounts received after the write-off into `IPoolCore.recoverLoss` | PROVISIONAL(D1) |
| `withdrawProtocolFees()`, `withdrawAdminFeesAndSpreadGains()` | DAO, owner | Kept as in V2.2; pay `IPoolCore.protocolFeeRecipient()` and `IPoolCore.adminFeeRecipient()` | PROVISIONAL(D3) |
| `onERC721Received`, optionally `onERC1155Received` | callback | Accepts a foreclosed collateral NFT and records `seizedCollateral[invoiceId]` | plan section 3B |
| `settleSeizedCollateral(invoiceId, buyer, minProceeds)` | owner | Sells the seized NFT to `buyer` for at least `minProceeds` and pays the proceeds into `IPoolCore.recoverLoss` | plan section 3B |
| `transferSeizedCollateral(invoiceId, auctionHouse)` | owner, DAO-allowlisted target | Hands the seized NFT to an approved auction house | plan section 3B |
| `unfactorInvoice(invoiceId)` | as V2.2 | Also returns any seized collateral NFT to the original creditor | plan section 3B |
| `fundInvoices` on a collateralized invoice | as V2.2 | Requires `collateral.isEscrowed` and `isBinding` | plan section 3B |
| `reconcileSingleInvoice` when nothing is due | permissionless | Returns without reverting (V2.2 reverts `InvoiceNotPaid`) | plan section 11.5 |

Removed from the module relative to `BullaFactoringV2_2`: everything the ownership map assigns elsewhere (the ERC-4626 vault, the redemption queue handling, the views that move to `FactoringLens`) and the insurance surface (PROVISIONAL(D1)).

## Size

`ITrancheVault` is the widest interface: 62 functions including the inherited ERC-20, ERC-4626 and permit surface, against a plan target of about 6 to 8 KB. If the implementation in DEV-3252 comes in over, the first candidates to move to periphery are `depositWithPermit`, the bounded `deposit` overload and the `bytes` permit overload; none of them changes accounting.
