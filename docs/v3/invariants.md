# Invariant spec

The seven groups of plan section 12, one numbered invariant per line. DEV-3259 turns each line into a Foundry invariant or a Halmos check, DEV-3260 into a CVL rule. An id is never reused or renumbered: a dropped invariant keeps its number with the word "withdrawn".

Each line ends with its kind:

- `[S]` state invariant: holds in every state reachable between calls.
- `[T]` transition rule: holds across every single call (pre-state to post-state).
- `[A]` access rule: the call reverts unless the stated condition on the caller holds.

Lines that depend on a decision or a plan gap carry the `PROVISIONAL` tag of `decisions.md` or `plan-gaps.md`.

## Symbols

| Symbol | Meaning |
| -- | -- |
| `cash` | `asset.balanceOf(PoolCore)` |
| `idle` | `IPoolCore.idleAssetsBooked()` |
| `D`, `D[m]` | `deployedPrincipal()`, `deployedPrincipalOf(m)` |
| `S`, `J` | `trancheCapital(SENIOR)`, `trancheCapital(JUNIOR)` (`J = 0` in a single-tranche pool) |
| `C`, `C[id]` | `totalPendingClaims()`, `pendingClaims(id)` |
| `surplus` | `cash + idle + D - S - J - C` |
| `price(t)` | realized share price of tranche `t`: `trancheCapital(t) / vault(t).totalSupply()` |
| `locked[v][u]` | `lockedShares(u)` on vault `v` |
| a request is *active* | its `pendingShares > 0` |
| a request is *matured* | `block.timestamp >= matureAt` |

## 1. Physical solvency (`PoolCore`)

- **SOL-1.** `cash + idle + D >= S + J + C`. `[S]`
- **SOL-2.** No call to any contract of the pool changes `surplus`; only a token transfer made outside a pool call does. In a pool that never received such a transfer, SOL-1 holds with equality. `[T]` PROVISIONAL(G22)
- **SOL-3.** `cash >= C`: settled claims are backed by cash on PoolCore, never by the idle position or by deployed principal. `[S]`
- **SOL-4.** A direct transfer of any token to any contract of the pool changes no capital figure (`S`, `J`, `D`, `C`, `idle`), no share price and no preview; it can only raise `availableLiquidity()`. `[T]`
- **SOL-5.** `D == sum of D[m]` over every registered credit module. `[S]`
- **SOL-6.** `C == sum of C[id]` over every request id. `[S]`
- **SOL-7.** `C[id]` rises only in `settleRequest` for that id and falls only in `payClaim` for that id, to zero; no loss, fee, draw or idle movement changes it. `[T]`
- **SOL-8.** Immediately after `harvestIdleYield()`, `idle == idleVault.convertToAssets(idleVault.balanceOf(PoolCore))`; between harvests `idle` changes only by the assets PoolCore parks in or pulls from the idle vault. `[T]` PROVISIONAL(G22)
- **SOL-9.** `idleVault == address(0)` implies `idle == 0`, and `setIdleVault` succeeds only when PoolCore holds no shares of the current idle vault. `[S]`
- **SOL-10.** `D <= S + J`: a write-off can never exceed tranche capital. `[S]`
- **SOL-11.** `trancheCapital(t)` changes only in `recordDeposit`, `settleRequest`, `returnCapital`, `realizeLoss`, `recoverLoss` and `harvestIdleYield`, and each change emits exactly one `TrancheCapitalChanged` whose `delta` is the change and whose `capitalAfter` is the new value. `[T]`
- **SOL-12.** Deposits, requests, cancellations, settlements, claims and share transfers never lower `price(t)` of either tranche; only a loss does. `[T]`
- **SOL-13.** Every conversion rounds against the caller: shares minted on deposit and assets paid at settlement round down; `previewMint` and `previewWithdraw` round up. `[T]`
- **SOL-14.** `availableLiquidity() <= cash - C + idleVault.maxWithdraw(PoolCore)`, and a successful draw, settlement or claim never needs more than that. `[S]`
- **SOL-15.** PoolCore holds no token on behalf of fees or rewards: invoice fees stay in the credit module, tranche fees are shares, and reward tokens go to the distributor in the call that realizes them. `[S]`

## 2. Waterfall conservation (`WaterfallMath`, `PoolCore`)

- **WTF-1.** For every `returnCapital`, `seniorInterest + juniorInterest == realizedInterest`, to the wei. `[T]`
- **WTF-2.** For every `realizeLoss`, `juniorLoss + seniorLoss == principalLoss`, to the wei. `[T]`
- **WTF-3.** `seniorLoss > 0` only if `J == 0` after the call: Senior takes no principal loss while Junior capital remains. `[T]`
- **WTF-4.** For every `recoverLoss`, `seniorRestored + juniorRestored + surplus == recoveredAssets`; `juniorRestored > 0` only if `unrecoveredLoss(SENIOR) == 0` after the call; `surplus > 0` only if both are zero after the call. `[T]` PROVISIONAL(G6)
- **WTF-5.** `unrecoveredLoss(t)` rises only in `realizeLoss`, by the loss allocated to `t`, and falls only in `recoverLoss`, by the amount restored to `t`; a loss in the idle vault is not recorded in it. `[T]` PROVISIONAL(G7)
- **WTF-6.** After every successful `drawCapital`, `J * 10_000 >= minJuniorRatioBps * D`. `[T]` PROVISIONAL(G4)
- **WTF-7.** After every settlement of a Junior request, `J * 10_000 >= minJuniorRatioBps * D`; when the inequality already fails, no Junior share settles. `[T]` PROVISIONAL(G4)
- **WTF-8.** The subordination minimum never blocks a Senior deposit, a Senior settlement, a claim, a repayment, a write-off or a recovery. `[T]`
- **WTF-9.** With `riskTransferBps == 0` the interest split is pro rata to `S` and `J`; for any `riskTransferBps`, `seniorInterest` is at most Senior's pro-rata share and is non-increasing in `riskTransferBps`. `[T]` PROVISIONAL(G5)
- **WTF-10.** In a single-tranche pool `juniorInterest == 0`, `juniorLoss == 0`, `juniorRestored == 0` and `J == 0` always. `[S]`
- **WTF-11.** ACCUMULATING: `returnCapital` raises `S + J` by exactly `realizedInterest` and sends nothing to a distributor. `[T]`
- **WTF-12.** DISTRIBUTING: `returnCapital` leaves `S` and `J` unchanged by interest, raises the distributor's `interestToken` balance by exactly `realizedInterest`, and calls `notifyReward(seniorInterest, juniorInterest)` in the same call. `[T]`
- **WTF-13.** Net idle yield is split pro rata to `S` and `J`; a negative idle harvest is taken from `J` down to zero, then from `S`. `[T]` PROVISIONAL(G7)
- **WTF-14.** `riskTransferBps` never changes; `minJuniorRatioFloor <= minJuniorRatioBps <= 10_000` after every `setMinJuniorRatioBps`. `[S]` PROVISIONAL(G5)
- **WTF-15.** A tranche with shares outstanding and zero capital accepts no deposit (`TrancheWipedOut`). `[T]` PROVISIONAL(G19)
- **WTF-16.** `WaterfallMath` functions are pure, never revert on inputs within `uint128` and never return more than they were given. `[T]`

## 3. In-place escrow and daily-bucket queue (`TrancheVault`, `NoticeFifoQueue`)

- **NTC-1.** `locked[v][u] <= v.balanceOf(u)` for every vault and account. `[S]`
- **NTC-2.** No transfer or burn leaves `v.balanceOf(u) < locked[v][u]`; only `burnForSettlement` removes locked shares from an account, and it lowers `locked[v][u]` by the same amount. `[T]`
- **NTC-3.** No share of a request settles before the request's `matureAt`. `[T]`
- **NTC-4.** For every request, `matureAt >= submittedAt + noticePeriod` (the notice period at submission), `matureAt >= minUnlockAt`, and `matureAt <= submittedAt + max(noticePeriod, maxUnlockHorizon)`. `[S]` PROVISIONAL(G17)
- **NTC-5.** `locked[v][u] ==` the sum of `pendingShares` over `u`'s active requests on `v`'s tranche, and `v.totalLockedShares() == queue.totalPendingShares(tranche) ==` the sum of `locked[v][u]` over `u`. `[S]`
- **NTC-6.** `totalPendingShares(t) ==` the sum of `scheduledSharesByDay(t, d)` over `d`; for each tranche, the bitmap bit of day `d` is set exactly when some request of that tranche with `matureAt / 1 days == d` is active. `[S]` PROVISIONAL(G16)
- **NTC-7.** `noticePeriod <= maxNoticePeriod` always, and `setNoticePeriod` changes no existing request. `[T]`
- **NTC-8.** `cancelRedeemRequest` unlocks exactly the request's `pendingShares`, changes no balance and no claim, and never lowers `projectedAvailableCapital(T)` for any `T`. `[T]`
- **NTC-9.** `payClaim` transfers exactly `C[id]` and zeroes it, so a claim pays once; a failed transfer for one request reverts that call only and leaves settlement and claims of every other request unaffected. `[T]`
- **NTC-10.** When the caller of `claimRedeem` is not the request's controller, `receiver` is the controller or one of the controller's payout sinks; when the caller of `requestRedeem` is not `owner`, `controller == owner`. `[A]`
- **NTC-11.** A request id is non-zero, unique across both tranches and never reused; a request's `owner`, `controller`, `tranche`, `submittedAt` and `matureAt` never change. `[S]`
- **NTC-12.** For every request, shares requested `== pendingShares + settledShares +` shares cancelled; `pendingShares` never rises. `[S]`
- **NTC-13.** `settleRequest` for `sharesSettled` shares lowers the vault's supply by `sharesBurned`, issues `feeShares` with `sharesBurned + feeShares == sharesSettled`, and lowers tranche capital and raises `C[id]` by the same `assets`, the realized value of `sharesBurned` rounded down. `[T]`
- **NTC-14.** A matured request is never left unsettled, while liquidity is available, because another request is unmatured, blocked by compliance, cancelled or held back by the subordination minimum. `[T]`
- **NTC-15.** Among matured requests of one tranche, an earlier day bucket settles before a later one and, within a bucket, an earlier request before a later one; a partly settled request keeps its place; matured Senior requests settle before matured Junior requests. `[T]` PROVISIONAL(G11) PROVISIONAL(G14) PROVISIONAL(G16)
- **NTC-16.** For `T < block.timestamp + noticePeriod`, a new request never raises `pendingSharesMaturingBy(t, T)`. `[T]`
- **NTC-17.** `processRedemptions`, `rebalanceIdle`, `harvestIdleYield` and `reconcileSingleInvoice` return zero and change no state when there is nothing to do; they do not revert. `[T]`
- **NTC-18.** A request whose owner fails `redeemPermissions` at settlement is cancelled: its shares are unlocked, nothing is burned, no claim is created. `[T]` PROVISIONAL(G15)
- **NTC-19.** A non-zero idempotency key maps to at most one request per owner, for ever. `[S]` PROVISIONAL(G24)
- **NTC-20.** `redeem` and `withdraw` either complete in full (shares burned, assets at the receiver, no active request and no claim left behind) or revert; they revert whenever `noticePeriod != 0`. `[T]` PROVISIONAL(G2)
- **NTC-21.** A failure while settling redemptions at the end of `recordDeposit`, `returnCapital` or `recoverLoss` does not revert the deposit, repayment or recovery. `[T]` PROVISIONAL(G28)
- **NTC-22.** `requestRedeem`, `cancelRedeemRequest` and `releaseLocked` change no share balance and make no reward hook call. `[T]`
- **NTC-23.** Unlocked shares stay transferable during a notice period, subject only to ACL-1. `[T]`

## 4. Reward conservation and attribution (`RewardDistributor`, feeder pass-through)

- **RWD-1.** `interestToken.balanceOf(distributor) >= totalAccruedUnclaimed() + totalUnstreamed()`. `[S]`
- **RWD-2.** Per vault, rewards claimed plus the sum of `earned(vault, account)` over accounts never exceeds the rewards notified for that vault. `[S]`
- **RWD-3.** Rewards accrue on `balanceOf`, locked shares included, until the settlement burn; `requestRedeem` and `cancelRedeemRequest` change nobody's `earned`. `[T]`
- **RWD-4.** The vault calls `onShareBalanceChanged(from, to, amount)` before every balance change (mint, burn, transfer, settlement burn, fee-share issue), and a balance change by itself changes neither party's `earned`. `[T]`
- **RWD-5.** `claimFor` reverts unless `autoCompoundAllowed`, the caller is an allowlisted compounder and an operator of `account` on `vault`, and `receiver` is `account` or one of its payout sinks. `[A]`
- **RWD-6.** `claim` and `claimFor` pay exactly the earned amount and zero it; the same reward is never paid twice. `[T]`
- **RWD-7.** `notifyReward` is callable only by PoolCore, `seniorAmount + juniorAmount` equals the tokens PoolCore transferred in the same call, and `juniorAmount == 0` in a single-tranche pool. `[A]` PROVISIONAL(G12)
- **RWD-8.** `rewardPerShare(vault)` never decreases; `rewardRate(vault) * (periodFinish(vault) - now)` never exceeds the vault's unstreamed rewards; `streamDuration` stays inside `streamDurationBounds()`. `[S]`
- **RWD-9.** An ACCUMULATING pool has no distributor: `rewardHook() == address(0)` on its vaults and no hook call is made. `[S]`
- **RWD-10.** Tokens held by the distributor are never counted in `S`, `J`, `cash` or `availableLiquidity()`. `[S]`
- **RWD-11.** Feeder pass-through (periphery; exercised by `MockComplianceFeederVault` in DEV-3258): the sum of investor entitlements inside a feeder never exceeds the rewards the feeder received, with `1e27` index rounding down per investor. `[S]`

## 5. Invoice accounting and collateral custody (`InvoiceFactoringModule`)

- **INV-1.** `module.deployedPrincipal() ==` the sum of `fundedAmountGross` over active invoices `== IPoolCore.deployedPrincipalOf(module)`. `[S]`
- **INV-2.** `asset.balanceOf(module) >= protocolFeeBalance + adminFeeBalance +` the sum over active invoices of `fundedAmountGross - fundedAmountNet - protocolFee` (the withheld amount not already counted in `protocolFeeBalance`) `+` payments received on active invoices and not yet reconciled. `[S]` PROVISIONAL(D3)
- **INV-3.** `accruedProfits()` equals the sum over active invoices of the interest each has accrued, up to the rounding bound fixed in DEV-3249, and the checkpoint never underflows when an invoice is removed. `[S]`
- **INV-4.** An invoice is funded at most once per approval and leaves the active set exactly once, by exactly one of repayment, unfactoring or write-off. `[T]`
- **INV-5.** When an invoice leaves the active set, the principal it returned through `returnCapital` plus the principal written off through `realizeLoss` equals its `fundedAmountGross`. `[T]`
- **INV-6.** Every unit the module receives for an invoice is assigned to exactly one of: principal returned, realized interest, `adminFeeBalance`, `protocolFeeBalance`, kickback to the factorer, recovery. `[T]`
- **INV-7.** `FeeCalculations` rounding favours the pool: amounts paid out round down, amounts charged round up. `[T]`
- **INV-8.** `writeOffInvoice` succeeds only for an active invoice past its impairment date, for the underwriter or the pool owner; for anyone once `writeOffBackstop` more has passed; at most once per invoice. `[A]` PROVISIONAL(D1)
- **INV-9.** Every payment received on a written-off invoice is paid into `IPoolCore.recoverLoss` in full. `[T]` PROVISIONAL(D1)
- **INV-10.** A seized collateral NFT leaves the module only through `settleSeizedCollateral` (proceeds of at least `minProceeds` paid into `recoverLoss` in the same call), `transferSeizedCollateral` to a DAO-allowlisted auction house, or `unfactorInvoice` (returned to the original creditor after full repayment). `[T]`
- **INV-11.** A collateralized invoice is funded only when the adapter reports `collateral.isEscrowed` and `isBinding`. `[T]`
- **INV-12.** For every invoice the adapter reports, `paidPrincipal <= principalAmount`, and `principalAmount + accruedInterest + paidInterest` and `paidPrincipal + paidInterest` equal the V2.2 adapter's `invoiceAmount` and `paidAmount`. `[S]`
- **INV-13.** The module calls `drawCapital` only inside `fundInvoices`, with `principal ==` the batch's total `fundedAmountGross`. `[T]`
- **INV-14.** Approval rules carry from V2.2 unchanged: only the underwriter approves, an approval expires, and an invoice changed since approval cannot be funded. `[A]`

## 6. Access control and compliance

- **ACL-1.** A share transfer requires `depositPermissions.isAllowed` for both `from` and `to`; a mint requires it for the receiver; a settlement burn requires it for neither. Fee shares issued to `adminFeeRecipient` are exempt. `[A]` PROVISIONAL(G8)
- **ACL-2.** `deposit` requires `depositPermissions.isAllowed` for the caller and the receiver. `[A]`
- **ACL-3.** `redeemPermissions.isAllowed` is required of the caller and the owner at request, of the owner at settlement, and of the controller and the receiver at claim. `[A]` PROVISIONAL(G15)
- **ACL-4.** `IPoolCore.recordDeposit` is callable only by the pool's vaults. `[A]`
- **ACL-5.** `IPoolCore.settleRequest` and `payClaim` are callable only by the pool's queue. `[A]`
- **ACL-6.** `drawCapital` is callable only by an ACTIVE credit module; `returnCapital`, `realizeLoss` and `recoverLoss` only by an ACTIVE or PAUSED one. `[A]`
- **ACL-7.** `ITrancheVault.burnForSettlement`, `releaseLocked` and `mintFeeShares` are callable only by PoolCore. `[A]`
- **ACL-8.** The queue's `requestRedeem`, `cancelRedeemRequest` and `claim` are callable only by the pool's vaults, each only for requests of its own tranche; `settleMatured` only by PoolCore. `[A]`
- **ACL-9.** `IRewardDistributor.notifyReward` is callable only by PoolCore, and `onShareBalanceChanged` only by the pool's vaults. `[A]`
- **ACL-10.** Every setter is callable only by the role `errors-and-events.md` lists for it (pool owner, or Bulla DAO), and both roles are read from PoolCore. `[A]` PROVISIONAL(G20)
- **ACL-11.** The underwriter role exists only on a credit module and grants nothing on PoolCore, the vaults, the queue or the distributor. `[A]`
- **ACL-12.** Every module initializes once; an implementation contract cannot be initialized; `asset`, the vaults, the queue, the distributor, `yieldMode`, `interestToken`, `registry` and the immutable bounds never change afterwards. `[S]`
- **ACL-13.** After every setter: `noticePeriod <= maxNoticePeriod`, entry, exit and idle performance fees `<= maxFeeBps`, `minJuniorRatioBps >= minJuniorRatioFloor`. `[S]`
- **ACL-14.** A credit module's status moves only NONE to PENDING (owner, allowlisted implementation), PENDING to ACTIVE (owner, not before `activatableAt`), and between ACTIVE and PAUSED (owner or DAO); `activatableAt >=` proposal time plus the notice period at proposal. `[T]` PROVISIONAL(G21)
- **ACL-15.** The idle vault is zero or a DAO-allowlisted ERC-4626 vault whose `asset()` is the pool asset. `[S]` PROVISIONAL(G21)
- **ACL-16.** A module accepts privileged calls only from the modules of its own pool: no contract of pool A can move capital, shares, claims or rewards of pool B. `[A]`
- **ACL-17.** Every signature a V3 contract verifies goes through `SignatureChecker`; a permit nonce is used once; the EIP-712 domain binds the chain id and the clone's own address. `[A]`
- **ACL-18.** No V3 contract reads `tx.origin`, and none allows or refuses a call because the caller has or lacks code; the only code-length test is the one inside `SignatureChecker` that picks the verification method. `[S]`
- **ACL-19.** Only an account itself can set its operators and payout sinks; an operator cannot add operators or sinks for its principal. `[A]`
- **ACL-20.** No state-changing entrypoint of PoolCore, a vault, the queue or the distributor can be re-entered from a token transfer, a reward hook, a permissions check or the idle vault. `[T]`

## 7. V3.1 modules

These bind V3.1 code. The V3.0 interfaces must not prevent them; DEV-3258 checks that with the mock modules.

- **V31-1.** A Tap Credit offer nonce cannot be used twice. `[T]`
- **V31-2.** An expired Tap Credit offer always reverts. `[T]`
- **V31-3.** Tap Credit offers are verified with `SignatureChecker` against the module's underwriter. `[A]`
- **V31-4.** `AdaptiveSpreadRateModel` output stays inside `[r_aave + s_min, R_cap]`. `[S]`
- **V31-5.** Whatever an `IRateModel` returns, the credit module clamps it to its immutable bounds before use. `[T]` PROVISIONAL(G13)
- **V31-6.** For every credit module `m` on a pool, `m.deployedPrincipal() == IPoolCore.deployedPrincipalOf(m)`, so SOL-5 holds with any number of modules. `[S]`
- **V31-7.** A module whose interest token differs from the pool asset never passes interest as principal or principal as interest: `returnCapital` pulls `principal` in `asset()` and `realizedInterest` in `interestToken()` only. `[T]`
