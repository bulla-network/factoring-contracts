# The V2-equivalence configuration

A V3 pool configured as below is meant to behave like a V2.2 pool. The carve (DEV-3250) is tested against it, and the differential suite (DEV-3251) runs the same operations on a V2.2 pool and on a V3 pool in this configuration and compares them step by step.

"Equivalent" has a precise meaning here: section 2 lists what must be equal, section 3 lists every behaviour that is not, and anything in neither list is a bug in one of the two.

## 1. The configuration

### Pool

| Parameter | Value | Where |
| -- | -- | -- |
| Tranches | Senior only | `getTopology().juniorVault == address(0)` |
| `riskTransferBps` (the plan's `k`) | `0` | `immutableBounds()` |
| `minJuniorRatioFloor`, `minJuniorRatioBps` | `0`, `0` | `immutableBounds()`, `minJuniorRatioBps()` |
| `yieldMode` | `ACCUMULATING` | `yieldMode()` |
| `rewardDistributor` | `address(0)` | `getTopology()` |
| `interestToken` | the pool asset | `interestToken()` |
| `noticePeriod` | `0` | `IRedemptionQueueV3.noticePeriod()` |
| `maxNoticePeriod` | `0` in the differential fixture, so the notice period cannot be raised mid-test | `immutableBounds()` |
| `idleVault` | `address(0)` | `getTopology()` |
| `cashBufferTarget`, `idlePerformanceFeeBps` | `0`, `0` | |
| `entryFeeBps`, `exitFeeBps` | `0`, `0` | `ITrancheVault.feeConfig()` |
| `rateModel` | `address(0)` | `getTopology()` |
| Credit modules | Exactly one `InvoiceFactoringModule`, ACTIVE from creation | `getTopology().creditModules` |
| `adminFeeRecipient` | the pool owner | |
| `protocolFeeRecipient` | the Bulla DAO | |

The first six rows and `idleVault`, `entryFeeBps`, `exitFeeBps` are the ticket's definition. The remaining rows are what it leaves implicit and what has to be pinned for the comparison to be exact.

### Invoice module and permissions

Same values as the V2.2 pool being compared: `underwriter`, `protocolFeeBps`, `adminFeeBps`, `targetYieldBps`, `approvalDuration`, and the same `depositPermissions`, `redeemPermissions` and `factoringPermissions` contracts. Permissions contracts that keep per-pool state (`ComplianceDepositPermissions`) are configured for the V3 vault's address as they were for the V2.2 pool's.

### The V2.2 side of the comparison

| Setting | Value | Why |
| -- | -- | -- |
| `insuranceFeeBps` | `0` | V3 charges no premium (PROVISIONAL(D1)). With a non-zero premium `fundedAmountNet` differs on every invoice |
| Impairments | Not part of compared sequences | The two loss mechanisms differ by design (section 3.4) |
| Queue `maxQueueSize` | Large enough never to bind | V3 has no cap |

`CommonSetup` on `main` deploys V2.2 with `insuranceFeeBps = 100`. Measured: setting it to 0 makes 23 of 723 tests fail, 22 in `TestInsurance` and one about the insurance balance on unfactoring. No other test depends on the premium.

## 2. What must be equal

For any sequence of deposits, approvals, fundings, debtor payments, reconciliations, unfactorings, share transfers and exits that both pools accept, after every step:

| V2.2 | V3 |
| -- | -- |
| `balanceOf(a)`, `totalSupply()` | Same on the Senior vault |
| `calculateCapitalAccount()` | `trancheCapital(SENIOR)` |
| `capitalAtRiskPlusWithheldFees` | `deployedPrincipal()` |
| `calculateAccruedProfits()` | `ICreditModule.accruedProfits()` and `trancheAccruedProfits(SENIOR)` |
| `totalAssets()` (liquid assets) | `availableLiquidity()` |
| `previewDeposit(x)`, `previewRedeem(x)`, `convertToShares(x)`, `convertToAssets(x)` | Same on the vault |
| `protocolFeeBalance`, `adminFeeBalance` | Same on the invoice module (PROVISIONAL(D3)) |
| Per-invoice approval record, funded amounts, kickback, fees | Same on the invoice module |
| Asset balance of every investor, factorer, debtor and fee recipient | Same, once every settled V3 claim has been claimed |
| Asset balance of the pool | PoolCore's plus the invoice module's |

An exit is compared as an outcome, not as a call: V2.2 `redeem(shares, receiver, owner)` against V3 `requestRedeem(shares, owner, owner)` followed by `claimRedeem(requestId, receiver)` once settled. The assets received and the shares burned must match, including when the exit is paid in several parts as liquidity arrives.

## 3. What still differs

### 3.1 Structure

| # | V2.2 | V3 in this configuration |
| -- | -- | -- |
| 1 | One contract is pool, share token, queue client and invoice book | Four addresses: PoolCore, the Senior vault (the share token), the queue, the invoice module |
| 2 | Depositors approve the pool | Depositors approve the vault; the tokens go to PoolCore |
| 3 | The pool is the BullaClaim creditor and callback target and holds the invoice NFTs | The invoice module is |
| 4 | `owner` on the pool; a separate owner on the queue (the factory, for factory-created pools) | One `owner` and one `bullaDao`, on PoolCore. The queue has no owner |
| 5 | `setBullaDaoAddress` | `IPoolCore.setBullaDao` |
| 6 | `setRedemptionQueue` | Removed: the queue is fixed at creation |
| 7 | Pool created by `new` from caller-supplied bytecode checked by hash | Modules cloned from DAO-allowlisted implementations; pool addresses are not comparable |
| 8 | Views `pricePerShare`, `viewPoolStatus`, `calculateTargetFees`, `calculateKickbackAmount`, `previewUnfactor`, `previewImpair`, `getFundInfo`, `maxRedeem()` on the pool | On `FactoringLens` (DEV-3257) |

### 3.2 Exits

| # | V2.2 | V3 in this configuration |
| -- | -- | -- |
| 9 | `redeem` / `withdraw` pay what liquidity allows and queue the rest in the same call, returning the part paid | `redeem` / `withdraw` pay the whole amount or revert (PROVISIONAL(G2)). A partial exit is `requestRedeem`: it settles what liquidity allows at once and leaves the rest queued |
| 10 | Queue processing pushes assets to the receiver | Settlement moves assets to `pendingClaims[requestId]`; the receiver gets them on `claimRedeem`. A queued exit costs one more transaction |
| 11 | The receiver is fixed when the redemption is queued | The receiver is named at claim |
| 12 | Queued shares stay transferable; if the owner's balance is short at payout the entry is silently dropped | Queued shares are locked in place and cannot be transferred; a request is never dropped for lack of balance |
| 13 | One queued redemption per owner: a new one cancels the previous | Any number of concurrent requests per owner |
| 14 | `withdraw` can queue an asset-denominated entry | Requests are in shares only; `withdraw` exists on the instant path alone |
| 15 | `cancelQueuedRedemption(queueIndex)` on the queue contract, by the owner | `cancelRedeemRequest(requestId)` on the vault, by the controller or its operator |
| 16 | The queue is capped (`maxQueueSize`, `RedemptionQueueFull`) and its owner can clear and compact it | No cap and no admin functions; `processRedemptions(maxRequests)` bounds each call |
| 17 | At payout, an entry whose owner or receiver lost redeem permission is dropped | At settlement, a request whose owner lost permission is cancelled and its shares unlocked. At claim, a controller or receiver without permission makes the claim revert and the proceeds wait (PROVISIONAL(G15)) |
| 18 | A receiver that cannot receive the token reverts queue processing, and with it the deposit or repayment that triggered it | It reverts only that receiver's own claim (invariants NTC-9, NTC-21) |
| 19 | `maxRedeem(owner)`, `maxWithdraw(owner)`: limited by liquidity | Also zero while an earlier matured request is waiting, and they exclude the owner's locked shares |

### 3.3 Funding

| # | V2.2 | V3 in this configuration |
| -- | -- | -- |
| 20 | `fundInvoices` reverts `RedemptionQueueNotEmpty` while anything is queued | No freeze as such. A draw must leave enough liquidity for every matured request (PROVISIONAL(G3)); at zero notice every request is matured and an unsettled one means liquidity is exhausted, so the draw reverts `InsufficientLiquidity`. Same outcome, different error |
| 21 | `InsufficientFunds(available, required)` | `InsufficientLiquidity(requested, available, nextMaturityDay)` |
| 22 | `reconcileSingleInvoice` reverts `InvoiceNotPaid` when nothing is due | Returns without effect (plan section 11.5) |
| 23 | Protocol and admin fee withdrawals pay the DAO and the caller (the owner) | They pay `protocolFeeRecipient` and `adminFeeRecipient`, which this configuration sets to the same two addresses |

### 3.4 Losses (PROVISIONAL(D1))

| # | V2.2 | V3 in this configuration |
| -- | -- | -- |
| 24 | Insurance premium withheld at funding; `insurer` role; `insuranceBalance` | None |
| 25 | `impairInvoice`, insurer only: the insurance fund buys the invoice at `impairmentGrossGainBps` of the outstanding balance and investors bear the rest | `writeOffInvoice`: no purchase; the principal not covered by payments received is the loss. With a single tranche it lowers the share price directly |
| 26 | Recoveries above the insurer's payout are shared by `recoveryProfitRatioBps` | Recoveries go to the pool in full through `recoverLoss` |
| 27 | Only the insurer decides when | Underwriter or owner after the impairment date; anyone after the backstop |
| 28 | `gracePeriodDays` and its setter exist and are never read | Removed |

### 3.5 Pricing and views

| # | V2.2 | V3 in this configuration |
| -- | -- | -- |
| 29 | `totalAssets()` is liquid assets (capital account minus capital at risk) | `totalAssets()` is the realized capital, as ERC-4626 defines it. The V2.2 figure is `IPoolCore.availableLiquidity()` |
| 30 | `previewMint` prices at the realized share price | `previewMint` prices like `previewDeposit`, with accrued profits (plan section 8.4) |
| 31 | `maxMint` returns `type(uint256).max` although `mint` reverts | `maxMint` returns 0 (PROVISIONAL(D4)) |
| 32 | `mint` reverts `FunctionNotSupported()` | `mint` reverts `FunctionNotSupported(bytes4)` |
| 33 | A negative capital account is reported as 0; deposits into a wiped-out pool hit a division by zero | Capital cannot go negative (invariant SOL-10); such a deposit reverts `TrancheWipedOut` |

### 3.6 Compliance, errors, events

| # | V2.2 | V3 in this configuration |
| -- | -- | -- |
| 34 | The permissions contract sees the pool as caller; the agreement version and signatures are recorded against the pool address | It sees the vault (plan gap G9) |
| 35 | `UnauthorizedDeposit`, `UnauthorizedRedeem`, `UnauthorizedWithdrawal`, `UnauthorizedTransfer` | `ComplianceRejected(account, reasonCode, requiredDocVersion)` |
| 36 | `CallerNotBullaDao`, OpenZeppelin `OwnableUnauthorizedAccount` on pool-level setters | `Unauthorized(caller, role)` on PoolCore, the vault and the queue. The invoice module keeps its V2.2 errors through the carve (PROVISIONAL(G25)) |
| 37 | One `Withdraw` event per payout | `Withdraw` on the instant path only; `RedemptionSettled` and `ClaimPaid` on the request path (`errors-and-events.md`) |
| 38 | Capital account derived from four counters | One figure per tranche, with `TrancheCapitalChanged` giving the breakdown |

### 3.7 Added in V3, absent from V2.2

Not differences in existing behaviour, listed so the fixture knows they exist: operators and payout sinks, `permit` on shares, bounded and permit deposits, idempotency keys, `minUnlockAt`, `getTopology`, ERC-165, `projectedAvailableCapital`.

## 4. Periphery

- **`BullaFactoringFundManager`** (PROVISIONAL(D2)): works against the Senior vault unchanged. It needs `asset()` and `deposit(assets, receiver)`, and its own address must pass the vault's `depositPermissions`, as it must pass the pool's today.
- **`GhoBullaFacilitator`** (PROVISIONAL(D2)): not equivalent and not carried. It relies on rows 9, 10 and 19 of section 3.2 and on `getRedemptionQueue().isQueueEmpty()`.
- **Existing V2.x investors** (PROVISIONAL(D5)): move by redeeming from the V2.x pool and depositing into the V3 vault. Because of row 34 they sign the offering agreement again for the vault's address.

## 5. How the test seam uses this

DEV-3247 routes pool-touching test calls through `PoolFixture`. Against V3 its helpers map as follows (helper names here are descriptive; the seam itself is defined in DEV-3247); a test that needs anything from section 3 is not a carried test and is rewritten in the ticket that owns the behaviour.

| Fixture helper | V2.2 | V3 |
| -- | -- | -- |
| deposit | `pool.deposit` | `vault.deposit` |
| redeem | `pool.redeem` | `vault.requestRedeem`, then `vault.claimRedeem` if anything settled |
| process queue | `pool.processRedemptionQueue()` | `poolCore.processRedemptions(type(uint256).max)`, then `claimRedeem` for each settled request |
| capital account | `pool.calculateCapitalAccount()` | `poolCore.trancheCapital(SENIOR)` |
| liquid assets | `pool.totalAssets()` | `poolCore.availableLiquidity()` |
| invoice calls | `pool.approveInvoices`, `fundInvoices`, `reconcileSingleInvoice`, `unfactorInvoice` | Same names on the invoice module |
