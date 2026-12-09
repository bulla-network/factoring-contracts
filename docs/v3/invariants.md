# V3.0 invariant spec

The seven groups of plan section 12, plus the V2-equivalence claims (group 8) and the fee escrow (group 9), one numbered invariant per line. DEV-3259 turns each line into a Foundry invariant or a Halmos check, DEV-3260 into a CVL rule, DEV-3251 uses group 8. An id is never reused or renumbered: a dropped invariant keeps its number with the word "withdrawn".

This is the only hand-written document of the V3 spec. Everything else is the NatSpec of `contracts/interfaces/` or is generated from the contracts:

```
node_modules/.bin/ts-node docs/v3/tools/ownership-map.ts   # V2.2 symbol -> V3 module map, checked against the compiler
node_modules/.bin/ts-node docs/v3/tools/provisional.ts     # open PROVISIONAL(Gn) readings; CI posts this on every PR
```

Each line ends with its kind:

- `[S]` state invariant: holds in every state reachable between calls.
- `[T]` transition rule: holds across every single call (pre-state to post-state).
- `[A]` access rule: the call reverts unless the stated condition on the caller holds.

A line that rests on a reading the plan does not settle carries the `PROVISIONAL(Gn)` tag of the interface NatSpec where that reading is stated.

## Symbols

| Symbol | Meaning |
| -- | -- |
| `cash` | `asset.balanceOf(PoolCore)` |
| `idle` | `IPoolCore.idleAssetsBooked()` |
| `D`, `D[m]` | `drawnCapital()`, `drawnCapitalOf(m)`: assets credit modules have drawn from PoolCore and not returned or written off |
| `S`, `J` | `trancheCapital(SENIOR)`, `trancheCapital(JUNIOR)` (`J = 0` in a single-tranche pool) |
| `C`, `C[id]` | `totalPendingClaims()`, `pendingClaims(id)` |
| `surplus` | `cash + idle + D - S - J - C` |
| `price(t)` | realized share price of tranche `t`: `trancheCapital(t) / vault(t).totalSupply()` |
| `escrow[v][u]` | `escrowedShares(u)` on vault `v`: shares of `u` the vault holds for `u`'s unsettled requests |
| a request is *active* | its `pendingShares > 0` |
| a request is *matured* | `block.timestamp >= matureAt` |

## 1. Physical solvency (`PoolCore`)

- **SOL-1.** `cash + idle + D >= S + J + C`. `[S]`
- **SOL-2.** No call to any contract of the pool changes `surplus`; only a token transfer made outside a pool call does. In a pool that never received such a transfer, SOL-1 holds with equality. `[T]` The idle position is counted at its book value, `idle`: an equality on `idleVault.convertToAssets` would fail between harvests, by a wei on idle deposits and after any direct transfer.
- **SOL-3.** `cash >= C`: settled claims are backed by cash on PoolCore, never by the idle position or by drawn capital. `[S]`
- **SOL-4.** A direct transfer of any token to any contract of the pool changes no capital figure (`S`, `J`, `D`, `C`, `idle`), no share price and no preview; it can only raise `availableLiquidity()`. `[T]`
- **SOL-5.** `D == sum of D[m]` over every registered credit module. `[S]`
- **SOL-6.** `C == sum of C[id]` over every request id. `[S]`
- **SOL-7.** `C[id]` rises only in `settleRequest` for that id and falls only in `payClaim` for that id, by exactly the assets that call transfers; no loss, fee, draw or idle movement changes it. `[T]`
- **SOL-8.** Immediately after `harvestIdleYield()`, `idle == idleVault.convertToAssets(idleVault.balanceOf(PoolCore))`; between harvests `idle` changes only by the assets PoolCore parks in or pulls from the idle vault. `[T]`
- **SOL-9.** `idleVault == address(0)` implies `idle == 0`, and `setIdleVault` succeeds only when PoolCore holds no shares of the current idle vault. `[S]`
- **SOL-10.** `D <= S + J`: a write-off can never exceed tranche capital. `[S]`
- **SOL-11.** `trancheCapital(t)` changes only in `recordDeposit`, `switchTranche`, `settleSwitch`, `settleRequest`, `returnCapital`, `recoverLoss` and `harvestIdleYield`, and each change emits exactly one `TrancheCapitalChanged` whose `delta` is the change and whose `capitalAfter` is the new value. `[T]`
- **SOL-12.** Deposits, tranche switches, requests, cancellations, settlements, claims and share transfers never lower `price(t)` of either tranche; only a loss does. `[T]`
- **SOL-13.** Every conversion rounds against the caller: shares minted on deposit, assets set aside at settlement and assets paid by `redeem` round down; `previewMint` rounds up, and so do the shares a `withdraw` uses up. `[T]`
- **SOL-14.** `availableLiquidity() <= cash - C + idleVault.maxWithdraw(PoolCore)`, and a successful draw, settlement or claim never needs more than that. `[S]`
- **SOL-15.** PoolCore holds no token on behalf of fees or rewards: invoice fees and premiums go from the credit module to the fee escrow, tranche entry and exit fees and the idle performance fee go from PoolCore to the fee escrow in the call that charges them, and reward tokens go to the distributor in the call that realizes them. `[S]`
- **SOL-16.** Between calls PoolCore has granted no allowance on any token to any address. Inside a call it approves only the idle vault, for the exact amount it parks, and the fee escrow, for the exact amount it credits, and each allowance is zero again when the call returns. PoolCore calls `transferFrom` only with `from == msg.sender`, and only for a registered credit module in `returnCapital` and `recoverLoss`. `[S]`
- **SOL-17.** Every tranche entry fee, exit fee and idle performance fee is paid in the pool asset, to the fee escrow, in the call that charges it, in two parts that add up to the fee: the registry's `protocolTrancheFeeShareBps` of a tranche fee and `protocolPerformanceFeeShareBps` of a performance fee, read in that call, applied as at most 10_000 and rounded down, to the pool role `Payees.PROTOCOL_FEE`, and the rest to `Payees.ADMIN_FEE`. No share is ever minted, or kept from a burn, for a fee. `[T]`

## 2. Waterfall conservation (`WaterfallMath`, `PoolCore`)

- **WTF-1.** For every `returnCapital`, `seniorInterest + juniorInterest == realizedInterest`, to the wei. `[T]`
- **WTF-2.** For every `returnCapital`, the loss is `drawnClosed - principalReturned`, computed by PoolCore, and `juniorLoss + seniorLoss` equals it, to the wei. `D[m]` falls by exactly `drawnClosed`. No other call records a credit loss. `[T]`
- **WTF-3.** `seniorLoss > 0` only if `J == 0` after the call: Senior takes no principal loss while Junior capital remains. `[T]`
- **WTF-4.** For every `recoverLoss`, `seniorRestored + juniorRestored + surplus == recoveredAssets`; `juniorRestored > 0` only if `unrecoveredLoss(SENIOR) == 0` after the call; `surplus > 0` only if both are zero after the call. The surplus is realized interest: it goes to the reward distributor when the pool has one whose interest token is the pool asset, and into tranche capital otherwise. `[T]`
- **WTF-5.** `unrecoveredLoss(t)` rises only in `returnCapital`, by the loss allocated to `t`, and falls only in `recoverLoss`, by the amount restored to `t`; a loss in the idle vault is not recorded in it. `[T]`
- **WTF-6.** After every successful `drawCapital`, `J * 10_000 >= minJuniorRatioBps * D`. `[T]`
- **WTF-7.** After every settlement of a Junior request, to redeem or to switch to Senior, `J * 10_000 >= minJuniorRatioBps * D`; when the inequality already fails, no Junior share settles. `[T]`
- **WTF-8.** The subordination minimum never blocks a Senior deposit, a Senior settlement, a switch from Senior to Junior, a claim, a repayment, a write-off or a recovery. `[T]`
- **WTF-9.** With `riskTransferBps == 0` the interest split is pro rata to `S` and `J`; for any `riskTransferBps`, `seniorInterest` is at most Senior's pro-rata share and is non-increasing in `riskTransferBps`. `[T]`
- **WTF-10.** In a single-tranche pool `juniorInterest == 0`, `juniorLoss == 0`, `juniorRestored == 0` and `J == 0` always. `[S]`
- **WTF-11.** Pool without a reward distributor: `returnCapital` raises `S + J` by exactly `realizedInterest` and sends nothing to a distributor. `[T]`
- **WTF-12.** Pool with a reward distributor: `returnCapital` leaves `S` and `J` unchanged by interest, raises the distributor's `interestToken` balance by exactly `realizedInterest`, and calls `notifyReward(seniorInterest, juniorInterest)` in the same call. `[T]`
- **WTF-13.** Net idle yield is split pro rata to `S` and `J`; a negative idle harvest is taken from `J` down to zero, then from `S`. `[T]`
- **WTF-14.** `riskTransferBps <= maxRiskTransferBps` and `minJuniorRatioFloor <= minJuniorRatioBps <= 10_000`, always. `riskTransferBps` changes only in `applyRiskTransferBps`, and `minJuniorRatioBps` rises only in `applyMinJuniorRatioBps`: each to the value the owner proposed, and not before 3 days plus the notice period at the proposal have elapsed since the proposal. `setMinJuniorRatioBps` lowers the minimum at once. `[T]`
- **WTF-15.** `closed()` becomes true in the call that books a loss leaving a tranche with shares outstanding and zero capital, and never becomes false again. In a closed pool `recordDeposit` and `drawCapital` revert (`PoolIsClosed`), for both tranches and for ever, and no switch of tranche is made; the flag changes nothing in `returnCapital`, `recoverLoss`, redemption requests, cancellations, settlements or claims. No share is ever burned for zero assets: a request of a tranche with zero capital stays queued, so its holders keep their claim on a later recovery. `[T]`
- **WTF-16.** `WaterfallMath` functions are pure, never revert on inputs within `uint128` and never return more than they were given. `[T]`
- **WTF-17.** A switch of tranche (`switchTranche` from Senior to Junior, `settleSwitch` from Junior to Senior) burns shares of the source tranche and moves `capitalMoved`, their realized value rounded down, from the source's capital to the destination's: `S + J` is unchanged, no asset is transferred and no fee is charged. It mints destination shares worth `capitalMoved + accruedMoved` at the destination's deposit price before the move, rounded down, where `accruedMoved` is the rise of `trancheAccruedProfits(destination)` the move causes. Capital leaves Senior for Junior at once; it leaves Junior for Senior only at the settlement of a matured switch request, never before its `matureAt`. `[T]`
- **WTF-18.** No switch takes value from a holder who does not switch, and none gives value to the one who does: across a switch, the realized share price of neither tranche falls, the deposit price (`(trancheCapital + trancheAccruedProfits) / totalSupply`) of neither tranche falls, and the switcher's position, valued at deposit prices, does not rise. In a switch from Senior to Junior it is unchanged, up to rounding. In a switch from Junior to Senior it falls by the first-loss premium accrued on interest not yet realized, which stays with the remaining Junior holders. `[T]`

## 3. Redemption requests and daily-bucket queue (`TrancheVault`, `NoticeFifoQueue`)

Redemptions follow ERC-7540: the vault holds the shares of a request from the request to its settlement. A request is a request to redeem unless a line says otherwise; a request to switch from Junior to Senior is queued, matures, is cancelled and has its shares held in the same way, and differs only in how it settles (WTF-17).

- **NTC-1.** `v.balanceOf(address(v)) == queue.totalPendingShares(tranche)` for every vault: the vault holds exactly the shares of the unsettled requests of its tranche, and holds shares for no other reason. `[S]`
- **NTC-2.** Shares enter the vault's own balance only in a request, from the request's `owner`, and leave it only burned in `burnForSettlement`, for the request being settled, or returned to that `owner` in `cancelRedeemRequest`. Each move changes `escrow[v][owner]` by the same amount. No transfer, approval, permit or request can take shares from the vault's own balance. `[T]`
- **NTC-3.** No share of a request settles before the request's `matureAt`. `[T]`
- **NTC-4.** For every request, with `wait = max(noticePeriod, minDelay)` (the notice period at submission, the `minDelay` the caller passed, `minDelay <= maxUnlockHorizon`): if `wait == 0`, `matureAt == submittedAt`; otherwise `matureAt` is a multiple of `1 days` and `submittedAt + wait <= matureAt < submittedAt + wait + 1 days`. A request never settles before its whole wait has elapsed. `[S]`
- **NTC-5.** `escrow[v][u] ==` the sum of `pendingShares` over `u`'s active requests on `v`'s tranche, and `v.balanceOf(address(v)) ==` the sum of `escrow[v][u]` over `u`. `[S]`
- **NTC-6.** `totalPendingShares(t) ==` the sum of `scheduledSharesByDay(t, d)` over `d`; for each tranche, the bitmap bit of day `d` is set exactly when some request of that tranche with `matureAt / 1 days == d` is active. `[S]`
- **NTC-7.** `noticePeriod <= maxNoticePeriod`, always. `noticePeriod` changes only in `applyNoticePeriod`, to the value the owner proposed and not before 3 days plus the notice period at the proposal have elapsed since the proposal; the one exception is a closed pool, where `proposeNoticePeriod` lowers it at once. A change of the notice period changes no existing request. `[T]`
- **NTC-8.** `cancelRedeemRequest` returns exactly the request's `pendingShares` from the vault to the request's `owner`, changes no other balance, no claim and no price, and never lowers `projectedAvailableCapital(T)` for any `T`. `[T]`
- **NTC-9.** `payClaim` transfers exactly the amount it lowers `C[id]` by, so no unit of a claim is paid twice; a failed transfer for one request reverts that call only and leaves settlement and claims of every other request unaffected. `[T]`
- **NTC-10.** When the caller of `redeem`, `withdraw` or `claimRedeem` is not the controller, `receiver` is the controller or an address for which `isPayoutSink(controller, receiver)` is true; when the caller of `requestRedeem` is not `owner`, `controller == owner`. `[A]`
- **NTC-11.** A request id is non-zero, unique across both tranches and never reused; a request's `owner`, `controller`, `tranche`, `submittedAt` and `matureAt` never change. `[S]`
- **NTC-12.** For every request, shares requested `== pendingShares +` shares settled `+` shares cancelled, and `pendingShares` never rises. For a redemption request, shares settled `== settledShares +` shares claimed. A request to switch has `settledShares == 0` and `C[id] == 0` always: its settled shares became Senior shares in the settlement itself. `[S]`
- **NTC-13.** `settleRequest` burns every share it settles, lowers tranche capital by their realized value rounded down, credits the exit fee (rounded up) out of that value to the fee escrow, and raises `C[id]` by the rest: capital lowered `==` claim raised `+` fee credited. `[T]`
- **NTC-14.** A matured request is never left unsettled, while liquidity is available, because another request is unmatured, cancelled, held back by the subordination minimum or part of a tranche with zero capital. A matured request to switch needs no liquidity: it is never left unsettled because a redemption request is waiting for cash. `[T]`
- **NTC-15.** Among matured requests of one tranche, an earlier day bucket settles before a later one and, within a bucket, an earlier request before a later one; a partly settled request keeps its place; matured Senior requests settle before matured Junior requests, and a request to switch takes its place among the Junior requests. `[T]`
- **NTC-16.** For `T < noticeHorizon()`, a new request never raises `pendingSharesMaturingBy(t, T)`. `[T]`
- **NTC-17.** `processRedemptions`, `rebalanceIdle`, `harvestIdleYield` and `reconcileSingleInvoice` return zero and change no state when there is nothing to do; they do not revert. `[T]`
- **NTC-18.** Withdrawn: V3 has no redeem permissions (ACL-3), so no request is cancelled at settlement because of a permission.
- **NTC-19.** A non-zero idempotency key maps to at most one request per owner, for ever. `[S]`
- **NTC-20.** `redeem(shares, receiver, controller)` and `withdraw(assets, receiver, controller)` are claims and nothing else: they burn no share, change no tranche capital and no price, and pay exactly what they lower the controller's `C[id]` by. They revert when `shares > maxRedeem(controller)` or `assets > maxWithdraw(controller)`. `previewRedeem` and `previewWithdraw` revert for every caller and every input. No call burns shares and pays their value in the same step: an exit is a request, a settlement and a claim. `[T]`
- **NTC-21.** A failure while settling redemptions at the end of `recordDeposit`, `returnCapital` or `recoverLoss` does not revert the deposit, repayment or recovery. `[T]`
- **NTC-22.** `requestRedeem` moves the shares from `owner` to the vault and `cancelRedeemRequest` moves them back. Neither changes the total supply, a price or a claim, neither asks a permissions contract, and neither makes a reward hook call: for the reward hook the shares stay the owner's until they are burned (RWD-4). `[T]`
- **NTC-23.** Shares that are not in a request stay transferable during a notice period, subject only to ACL-1. `[T]`
- **NTC-24.** For every `T` from now to before `noticeHorizon()`, `projectedDrawCapacity(T)` is lowered only by a draw and by a loss (a credit loss, an idle-vault loss, and the closing of the pool that a loss causes). No redemption request, cancellation, settlement, claim, deposit, tranche switch, share transfer, proposal or application of a parameter change lowers it by more than the rounding of one share conversion. A paused credit module cannot draw, whatever the figure. `[T]`
- **NTC-25.** `noticeHorizon()` never decreases, except when the owner lowers the notice period of a closed pool. No request submitted in or after a block matures before the `noticeHorizon()` of that block. `[T]`
- **NTC-26.** `drawCapital` succeeds only while `principal <= availableLiquidity() -` the current value of every matured, unsettled redemption request: a draw never takes cash a matured request is waiting for. A request that has not matured restricts no draw, whatever the draw's expected maturity. `[T]`
- **NTC-27.** On every vault, `maxRedeem(c) ==` the sum of `settledShares`, and `maxWithdraw(c) ==` the sum of `C[id]`, over the requests of its tranche that `c` controls. A claim takes from them oldest request first; taking `s` of a request's `settledShares` pays `C[id] * s / settledShares` rounded down, and taking all of them pays all of `C[id]`. `claimRedeem(id, receiver)` pays all of `C[id]` and touches no other request. `[T]`

## 4. Reward boundary (`PoolCore`, `TrancheVault`)

A pool is created with or without a reward distributor, for good. The V3.0 spec fixes only where PoolCore and the vaults touch one: the balance-change hook and `notifyReward`. How a distributor streams rewards, how holders claim them and what its owner can set are defined with its implementation (DEV-3254), which is why most lines of this group are withdrawn.

- **RWD-1.** Withdrawn: internal to the reward distributor, which the V3.0 spec does not define. DEV-3254 states it when the distributor is built.
- **RWD-2.** Withdrawn: internal to the reward distributor, which the V3.0 spec does not define. DEV-3254 states it when the distributor is built.
- **RWD-3.** Withdrawn: internal to the reward distributor, which the V3.0 spec does not define. DEV-3254 states it when the distributor is built. The vault's side of it is NTC-22: taking shares into a request and returning them makes no hook call.
- **RWD-4.** The vault calls `onShareBalanceChanged(from, to, amount)` before every mint, burn and transfer between holders, while the balances and the total supply still have their old values, and makes no hook call when no balance changes. The two moves of a request are the exception: the vault makes no hook call when shares enter or leave its own balance for a request, and reports the settlement burn as a burn from the request's owner. Its own address never appears as `from` or `to`. `[T]`
- **RWD-5.** Withdrawn: internal to the reward distributor, which the V3.0 spec does not define. DEV-3254 states it when the distributor is built.
- **RWD-6.** Withdrawn: internal to the reward distributor, which the V3.0 spec does not define. DEV-3254 states it when the distributor is built.
- **RWD-7.** `notifyReward` is callable only by PoolCore, `seniorAmount + juniorAmount` equals the tokens PoolCore transferred to the distributor in the same call, and `juniorAmount == 0` in a single-tranche pool. PoolCore pushes the tokens and never grants the distributor an allowance. `[A]`
- **RWD-8.** Withdrawn: internal to the reward distributor, which the V3.0 spec does not define. DEV-3254 states it when the distributor is built.
- **RWD-9.** `rewardHook()` on a vault is the pool's reward distributor, or zero when the pool has none; in that case the vault makes no hook call and realized interest is added to tranche capital (WTF-11). `[S]`
- **RWD-10.** Tokens held by the distributor are never counted in `S`, `J`, `cash` or `availableLiquidity()`. `[S]`
- **RWD-11.** Withdrawn: reward pass-through inside a feeder vault is periphery that the V3.0 spec does not define.

## 5. Invoice accounting, insurance and collateral custody (`InvoiceFactoringModule`)

- **INV-1.** `module.drawnCapital() ==` the sum of `fundedAmountGross - returnedPrincipal` over active invoices `== IPoolCore.drawnCapitalOf(module)`. `module.deployedCapital() ==` the sum of `fundedAmountNet - returnedPrincipal` over active invoices, and `drawnCapital() == deployedCapital() + withheldFees() +` the sum of `protocolFee + insurancePremium` over active invoices. `[S]`
- **INV-2.** `asset.balanceOf(module) >= withheldFees() + totalKickbacksOwed() +` the payments received on its invoices that no call has passed on yet, with equality in a module that never received a token transfer outside its own calls. `unreconciledBalance()` is the balance less the first two terms, floored at zero. `withheldFees()` is the sum over active invoices of `fundedAmountGross - fundedAmountNet - protocolFee - insurancePremium`, and `totalKickbacksOwed()` the sum of `kickbackBalance` over all accounts. The module holds no fee or premium balance. `[S]`
- **INV-3.** `accruedProfits()` equals the sum over active invoices of the interest each has accrued, up to the rounding bound fixed in DEV-3249, and the checkpoint never underflows when an invoice is removed. `[S]`
- **INV-4.** An invoice is funded at most once per approval. `invoiceStatus` moves only from NONE to ACTIVE (funding), from ACTIVE to exactly one of PAID, UNFACTORED or IMPAIRED, and from IMPAIRED to PAID or UNFACTORED. PAID and UNFACTORED are final. An invoice leaves the active set exactly once, when it leaves ACTIVE. `[T]`
- **INV-5.** The `returnCapital` calls made for an invoice close its `fundedAmountGross` exactly, in total: early returns while it is ACTIVE, each with `drawnClosed == principalReturned` and no interest (INV-25), and exactly one closing call when it leaves the active set, whose `drawnClosed` is `fundedAmountGross - returnedPrincipal` and whose `principalReturned` includes any insurer payout. The module passes no loss figure: the loss is what PoolCore derives in the closing call (WTF-2). `[T]`
- **INV-6.** Every unit the module receives for an invoice is assigned to exactly one of: principal returned, realized interest or recovery, all three paid to PoolCore; a credit in the fee escrow (protocol fee, admin fee and spread, insurer); or the kickback balance of the invoice's receiver on the module. `[T]`
- **INV-7.** Every formula carried from V2.2 (`FeeCalculations`) keeps the V2.2 rounding, `Math.mulDiv` rounding down, so that a pool in the V2-equivalence configuration matches V2.2 to the wei (group 8). Math that is new in V3 rounds against the caller: amounts paid out round down and amounts charged round up (the tranche entry and exit fees, the idle performance fee, SOL-13), and a split loses nothing (WTF-1, WTF-2, SOL-17). `[T]`
- **INV-8.** `writeOffInvoice` succeeds only for the underwriter or the pool owner, and only on an ACTIVE invoice past its impairment date; `impairInvoice` succeeds only for the insurer. Both lead to the same state, IMPAIRED, at most once per invoice, and neither is ever permissionless. `[A]`
- **INV-9.** Money received on an IMPAIRED invoice is applied in this order: (1) the insurer is repaid the purchase price it paid at the impairment, credited to the pool role `Payees.INSURER` (nothing on an invoice impaired without the insurer); (2) the invoice's admin fee shortfall (INV-21), credited to `Payees.ADMIN_FEE`; (3) the rest is split between the insurer and the investors by `recoveryProfitRatioBps` as V2.2, or goes to the investors in full on an invoice impaired without the insurer. The investors' part is paid into `IPoolCore.recoverLoss`, which restores Senior's loss, then Junior's (WTF-4). The only money the module takes on an IMPAIRED invoice is the debtor's payment of the invoice and the payment of an unfactoring: no function takes a third party's payment against it. `[T]`
- **INV-10.** A collateral NFT the module holds leaves it only: to the invoice's debtor, in `releaseCollateralToDebtor`, once the invoice is PAID; to the original creditor, in `unfactorInvoice`; or to a collateral manager the registry allows, in `transferSeizedCollateral`, while the invoice is IMPAIRED. The module never sells collateral and never takes a sale price. `[T]`
- **INV-11.** A collateralized invoice is funded only when the adapter reports `collateral.isEscrowed`. `[T]`
- **INV-12.** For every invoice the adapter reports, `paidPrincipal <= principalAmount`, and `principalAmount + accruedInterest + paidInterest` and `paidPrincipal + paidInterest` equal the V2.2 adapter's `invoiceAmount` and `paidAmount`. `[S]`
- **INV-13.** The module calls `drawCapital` only inside `fundInvoices`, with `principal ==` the batch's total `fundedAmountGross`. `[T]`
- **INV-14.** Approval rules carry from V2.2 unchanged: only the underwriter approves, an approval expires, and an invoice changed since approval cannot be funded. The underwriter may be a contract, and the module requires no time to pass between an approval and the funding it allows, so both can happen in one transaction. The module applies no rule of its own on the advance rate, the due date or the debtor beyond the V2.2 ones: those belong to the underwriter. `[A]`
- **INV-15.** The loss PoolCore derives for an invoice (WTF-2) is its `fundedAmountGross` minus payments since funding, minus its withheld amount net of the admin fee and spread charged, minus the insurer's payout (zero when impaired without the insurer), floored at zero; Junior and Senior never bear more than that. The admin fee is charged before the spread, and the two together never take more than the withheld amount plus the payout. `[T]`
- **INV-16.** A pool whose `IPoolCore.insurer()` is the zero address charges no premium, credits nothing to `Payees.INSURER`, and `impairInvoice` cannot succeed on it. `[S]`
- **INV-17.** `writeOffInvoice` makes no call to the insurer and needs nothing from it: an insurer that does not pay can never delay the recognition of a loss. `[T]`
- **INV-18.** `reconcileSingleInvoice`, the debtor's payment callback, transfers tokens to no address other than PoolCore and the pool's fee escrow, books a kickback without transferring it, and returns without effect when the invoice has nothing to apply. `[T]`
- **INV-19.** The module transfers the asset only to PoolCore; to the fee escrow; in `fundInvoices` to the invoice's receiver, the net funded amount plus that receiver's kickback balance; in `withdrawKickbacks` to the account whose balance it is; and in `unfactorInvoice` to the original creditor when it is the caller, what the pool owes it. It never transfers to a fee recipient or to the insurer. `impairInvoice` pulls the whole insurer payout from the insurer. `[T]`
- **INV-20.** The only standing allowance the module grants on the asset is to PoolCore. Inside a call it approves the fee escrow for the exact amount it credits, and that allowance is zero again when the call returns. It calls `transferFrom` only with `from == msg.sender` (a factorer unfactoring) or with `from ==` the insurer inside `impairInvoice`, which only the insurer can call. No caller can make the module spend another address's allowance. `[S]`
- **INV-21.** `adminFeeShortfall(id)` is zero for an invoice that was never IMPAIRED. It is set once, when the invoice becomes IMPAIRED, to the admin fee accrued then minus the admin fee charged then, and afterwards only falls, each time by exactly the amount credited to the pool role `Payees.ADMIN_FEE` for that invoice in the same call. The admin fee of an invoice stops accruing when the invoice leaves the active set. `[T]`
- **INV-22.** `kickbackBalance(a)` rises only when an invoice whose receiver is `a` is paid, by its kickback, or when the pool owner unfactors an invoice whose original creditor is `a`, by the refund. It falls only to zero, in `fundInvoices` for a receiver `a` or in `withdrawKickbacks(a)`, with exactly that amount transferred to `a` in the same call. `[T]`
- **INV-23.** The protocol fee of an invoice is fixed in `fundInvoices`: `initialInvoiceValue * rate * (dueDate - fundingTime) / (10_000 * 365 days)`, rounded down, where `rate` is the registry's `protocolFeeAprBps` read in that call and applied as at most 1_000, and zero when `dueDate <= fundingTime`. It is credited to `Payees.PROTOCOL_FEE` in that call. No later call changes it, refunds part of it or adds to it, whenever the invoice is paid. `[T]`
- **INV-24.** In a pool with a rate model (`IPoolCore.rateModel() != address(0)`), the `targetYieldBps` of an approval is the model's quote at the time of `approveInvoices`, clamped to the module's immutable `rateBounds()`, and `approveInvoices` reverts when the underwriter passes a non-zero rate. The underwriter's `spreadBps` is added on top and is the only term that raises what the factorer pays above the quote. In a pool without a rate model the underwriter sets the rate, as V2.2. `[T]`
- **INV-25.** `returnedPrincipal(id)` rises only in `reconcileSingleInvoice` on an ACTIVE invoice that is not fully paid, to `min(payments since funding, fundedAmountNet)`, by exactly the amount returned to PoolCore in that call, and never falls. An early return changes no other figure of the invoice: its accrued interest, admin fee and spread, its withheld amount, and every amount computed when it is paid, unfactored or impaired (interest, fees, kickback, refund, insurer payout, loss) are what they would be had no early return been made. `[T]`
- **INV-26.** `recoveryApplied(id)` rises only when recovery money on an IMPAIRED invoice is distributed, by exactly the amount distributed, never falls, and never exceeds the payments received since the impairment plus the payment of an unfactoring. After every such call, what the insurer, the admin fee recipient and the investors have received for the invoice since its impairment is what the order of INV-9 gives when applied once to `recoveryApplied(id)`: the number and size of the calls change nothing, to the wei. `[T]`
- **INV-27.** `reconcileSingleInvoice(id)` reads the adapter for `id` and reads and writes the state of `id` only: its cost does not depend on the number of active invoices, and no figure PoolCore uses for liquidity, draw capacity or a share price is computed by reading invoices. No amount it applies depends on the module's token balance, so a token sent to the module directly is never returned as principal or distributed as a recovery. `[T]`

## 6. Access control and compliance

- **ACL-1.** A share transfer requires `depositPermissions.checkHolder` to allow both `from` and `to`, and passes no amount. A settlement burn requires it for neither, and neither does the move of shares into the vault for a request or back to their owner on a cancellation. Shares are minted only by a deposit or a tranche switch, under ACL-2. `[A]`
- **ACL-2.** `deposit` requires `depositPermissions.checkDeposit(caller, receiver, assets)` to allow it, with the assets deposited, entry fee included. A refusal reverts `ComplianceRejected` carrying the reason code the permissions contract returned, unchanged; the vault decides on `allowed` alone and never on the code. A switch requires the same of the destination vault's `depositPermissions`, with the capital moved: for the caller and the receiver in `switchToJunior`; for the request's controller, as caller and receiver, when a switch to Senior is requested and again when it settles. A switch request whose controller is refused at settlement does not settle and is not cancelled. `[A]`
- **ACL-3.** No permissions contract is consulted when an exit is requested, cancelled, settled or claimed, and no vault stores a redeem permissions contract: the pool owner cannot refuse or freeze an investor's exit. Only a request's controller, or its operator, cancels a request. `[A]`
- **ACL-4.** `IPoolCore.recordDeposit` is callable only by the pool's vaults, and `switchTranche` only by the Senior vault. `[A]`
- **ACL-5.** `IPoolCore.settleRequest`, `settleSwitch` and `payClaim` are callable only by the pool's queue. `[A]`
- **ACL-6.** `drawCapital` is callable only by an ACTIVE credit module; `returnCapital` and `recoverLoss` by an ACTIVE, PAUSED or RETIRED one. Pausing or retiring a module stops its draws and nothing else. `[A]`
- **ACL-7.** `ITrancheVault.burnForSettlement` and `mintForSwitch` are callable only by PoolCore. `[A]`
- **ACL-8.** The queue's `requestRedeem`, `requestSwitch`, `cancelRedeemRequest`, `claim`, `claimShares` and `claimAssets` are callable only by the pool's vaults, each only for requests of its own tranche, and `requestSwitch` only by the Junior vault; `settleMatured` only by PoolCore. `[A]`
- **ACL-9.** `IRewardDistributor.notifyReward` is callable only by PoolCore, and `onShareBalanceChanged` only by the pool's vaults. `[A]`
- **ACL-10.** Every setter and every proposal of a delayed change is callable only by the role its NatSpec names (pool owner, or Bulla DAO); applying a delayed change once its delay has elapsed is open to anyone. The owner is read from PoolCore and the DAO from the protocol registry (`IProtocolRegistry.bullaDao()`), each at the moment of the call; no other module stores either. `[A]`
- **ACL-11.** The underwriter is a role of a credit module only. The insurer is named once, on PoolCore, for the whole pool. Neither grants anything on PoolCore, the vaults, the queue or the distributor: the insurer can only impair invoices on a credit module and be paid by the fee escrow. `[A]`
- **ACL-12.** Every module initializes once; an implementation contract cannot be initialized; `asset`, the vaults, the queue, the distributor, the fee escrow, `interestToken`, `registry` and the immutable bounds never change afterwards. `[S]`
- **ACL-13.** After every setter and every applied change: `noticePeriod <= maxNoticePeriod`; entry, exit and idle performance fees `<= maxFeeBps`; `minJuniorRatioFloor <= minJuniorRatioBps <= 10_000`; `riskTransferBps <= maxRiskTransferBps`. Whatever the registry returns, a pool applies a protocol fee rate of at most 1_000 bps a year and protocol fee shares of at most 10_000 bps (`ProtocolLimits`). `[S]`
- **ACL-14.** A credit module's status moves only NONE to PENDING (owner, a clone of an implementation the registry allows), PENDING to ACTIVE (owner, not before `activatableAt`), between ACTIVE and PAUSED (owner or DAO), and from PENDING or PAUSED to RETIRED (owner or DAO, only while `drawnCapitalOf(module) == 0`). RETIRED is final. `activatableAt ==` proposal time plus 3 days plus the notice period at proposal. `[T]`
- **ACL-15.** The idle vault is zero or an ERC-4626 vault whose `asset()` is the pool asset and which the registry allowed (`isIdleVaultAllowed`) when it was set. `[S]`
- **ACL-16.** A module accepts privileged calls only from the modules of its own pool: no contract of pool A can move capital, shares, claims or rewards of pool B. `[A]`
- **ACL-17.** Every signature a V3 contract verifies goes through `SignatureChecker` against an address named in the message, never a recovered one, at the moment of use; every signature-taking function has a `bytes` form; a nonce is used once; the EIP-712 domain binds the chain id and the clone's own address. `[A]`
- **ACL-18.** No V3 contract reads `tx.origin`, and none allows or refuses a call because the caller has or lacks code; the only code-length test is the one inside `SignatureChecker` that picks the verification method. `[S]`
- **ACL-19.** Only an account itself can set its operators and its payout sinks: `setOperator` and `setPayoutSink` act on `msg.sender` alone, so an operator can add neither an operator nor a sink for its principal. `[A]`
- **ACL-20.** No state-changing entrypoint of PoolCore, a vault, the queue or the distributor can be re-entered from a token transfer, a reward hook, a permissions check or the idle vault. `[T]`
- **ACL-21.** PoolCore makes no call to a RETIRED credit module and reads nothing from it, and `drawnCapitalOf` of a RETIRED module is zero for ever: a retired module cannot affect a deposit, a preview, a settlement or any other call of the pool. `[S]`
- **ACL-22.** A pool stores no protocol-wide value. The Bulla DAO address, the protocol fee recipient, the protocol's fee rates and the DAO's allowlists are read from `registry()` in the call that uses them, and `registry()` never changes. `IPoolCore.payeeOf(Payees.PROTOCOL_FEE)` is the registry's `protocolFeeRecipient()` at the moment of the call. `[S]`

## 7. Later modules

Rules the V3.0 interfaces impose on a credit module or a rate model added later; DEV-3258 checks them with the mock modules. Rules about the inside of a V3.1 module are withdrawn: the ticket that builds the module states them.

- **V31-1.** Withdrawn: internal to the Tap Credit module, which the V3.0 spec does not define. DEV-3264 states it.
- **V31-2.** Withdrawn: internal to the Tap Credit module. DEV-3264 states it.
- **V31-3.** Withdrawn: internal to the Tap Credit module. DEV-3264 states it; ACL-17 already binds every signature a V3 contract verifies.
- **V31-4.** Withdrawn: internal to the adaptive rate model. DEV-3263 states it; V31-5 already bounds what any rate model can do to a pool.
- **V31-5.** Whatever an `IRateModel` returns, the credit module clamps it to its immutable bounds before use. `[T]`
- **V31-6.** For every credit module `m` on a pool, `m.drawnCapital() == IPoolCore.drawnCapitalOf(m)`, so SOL-5 holds with any number of modules. `[S]`
- **V31-7.** A module whose interest token differs from the pool asset never passes interest as principal or principal as interest: `returnCapital` pulls `principalReturned` in `asset()` and `realizedInterest` in `interestToken()` only. `[T]`

## 8. V2-equivalence (differential suite, DEV-3251)

A V3 pool is in the V2-equivalence configuration when it has a Senior vault only (`riskTransferBps == 0`, `minJuniorRatioBps == 0`), no reward distributor, `noticePeriod == 0`, no idle vault, zero entry, exit and idle performance fees, no rate model, one `InvoiceFactoringModule` active from creation, `adminFeeRecipient` the owner and the registry's `protocolFeeRecipient` the DAO, and the same insurer, invoice parameters, factoring permissions and deposit permissions as the V2.2 pool it is compared with (the deposit permissions contract behind the `IDepositPermissions` adapter). The V2.2 pool's redeem permissions contract allows every account, since V3 has none.

The claims hold for any sequence of deposits, approvals, fundings, debtor payments, reconciliations, unfactorings, insurer impairments, share transfers and exits that both pools accept, under four conditions:

1. Protocol fee. Every invoice is funded exactly `d` days before its due date, and the registry's `protocolFeeAprBps` and the V2.2 pool's flat `protocolFeeBps` are chosen so that `protocolFeeAprBps * d / 365 == protocolFeeBps` exactly: for example 730 bps a year over 30 days against 60 bps flat. The two fees are then equal to the wei (INV-23), so the protocol fee is compared, not switched off.
2. Admin fee shortfall. No impairment leaves an admin fee shortfall: V2.2 forgoes it and V3 records it (INV-21).
3. Kickbacks. V2.2 pays a kickback when the invoice is paid; V3 books it on the module. Balances outside the pools (EQV-8, EQV-9) are compared once every kickback balance has been withdrawn.
4. Partial payments. `reconcileSingleInvoice` is called only on an invoice that is fully paid. V2.2 reverts on any other (`InvoiceNotPaid`) and applies a partial payment only when the invoice closes; V3 applies it when called (INV-25, INV-26). A partial payment that is not reconciled before the invoice closes is compared like any other payment.

After every step:

- **EQV-1.** Every share balance, counting the shares a V3 vault holds for an investor's requests as that investor's, and the total supply are equal. `[S]`
- **EQV-2.** V2.2 `calculateCapitalAccount()` equals `trancheCapital(SENIOR)`. `[S]`
- **EQV-3.** V2.2 `capitalAtRiskPlusWithheldFees` equals `drawnCapital()`. `[S]`
- **EQV-4.** V2.2 `calculateAccruedProfits()` equals the module's `accruedProfits()`. `[S]`
- **EQV-5.** V2.2 `totalAssets()` (liquid assets) equals `availableLiquidity()`. `[S]`
- **EQV-6.** `previewDeposit`, `convertToShares` and `convertToAssets` return the same value for every amount, and V2.2 `previewRedeem` equals V3 `quoteRedeem`. `[S]`
- **EQV-7.** The V2.2 `protocolFeeBalance` and `adminFeeBalance`, plus what was withdrawn from each, equal the totals credited to the pool roles `Payees.PROTOCOL_FEE` and `Payees.ADMIN_FEE` in the fee escrow. `[S]`
- **EQV-8.** The asset balance of every investor, factorer, debtor, fee recipient and the insurer is equal, once every settled V3 claim and every fee escrow balance has been claimed, every kickback balance withdrawn, and every V2.2 fee and insurance balance withdrawn. `[S]`
- **EQV-9.** Under the same condition, the V2.2 pool's asset balance equals PoolCore's plus the invoice module's. `[S]`
- **EQV-10.** An exit is compared as an outcome: V2.2 `redeem(shares, receiver, owner)` against V3 `requestRedeem` followed by the claim (`redeem`) once settled gives the same assets received and shares burned, including when the exit is paid in parts as liquidity arrives. `[T]`

## 9. Fee escrow (`FeeEscrow`)

- **ESC-1.** `asset.balanceOf(escrow) >= totalOwed()`, and `totalOwed()` equals the sum of every pool role balance. `[S]`
- **ESC-2.** A balance rises only in `credit`, and the balances credited in one call rise in total by exactly what that call pulled from its caller with `transferFrom`: tokens and balances move together or not at all. `[T]`
- **ESC-3.** A pool role balance falls only in `claimPoolRole(role)`, to zero, with exactly that amount transferred to the address `poolCore.payeeOf(role)` returns in that call. `[T]`
- **ESC-4.** No call changes a balance other than the ones its arguments name. The escrow calls no contract other than the asset and PoolCore, so a credit module cannot block a claim; a role for which PoolCore names no payee keeps its balance until it does, and that blocks no other claim. `[T]`
- **ESC-5.** A claim zeroes the balance before it calls PoolCore or transfers, so a contract or a token that re-enters is not paid twice. `[T]`
- **ESC-6.** No function of the escrow is restricted to a caller, and the escrow has no owner and no parameter that can change; `poolCore()` and `asset()` are fixed at initialization. `[A]`
- **ESC-7.** The escrow calls `transferFrom` only inside `credit`, with `from == msg.sender`, for exactly the sum that call credits. It never grants an allowance, and no contract of the pool leaves it one between calls. `[S]`
