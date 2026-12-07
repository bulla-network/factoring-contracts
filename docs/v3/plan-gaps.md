# Plan gaps and conflicts

Points where the plan is silent, or where two sections (or the plan and a standard it names) disagree. For each, this spec took the reading below so that the interfaces could be written. None of them is one of Ben's five decisions (`decisions.md`), but each is his to overrule. The tag `PROVISIONAL(Gn)` marks the affected places in the interfaces and documents.

The six that change what an investor, borrower or integrator sees are G1 to G5 and G11. The rest are implementation choices that needed one answer.

| # | Topic | Reading taken | Affects |
| -- | -- | -- | -- |
| G1 | ERC-7540 conformance | The plan's behaviours win; the vault does not report the ERC-7540 async-redeem interface id | `ITrancheVault` |
| G2 | `redeem` / `withdraw` | Instant, all-or-revert, at zero notice only | `ITrancheVault` |
| G3 | Maturity-aware funding guardrail | Reserve liquidity for every request maturing on or before the draw's maturity | `IPoolCore.drawCapital` |
| G4 | Subordination ratio | Junior capital over deployed principal | `IPoolCore`, `IV3Errors` |
| G5 | `k` | Immutable; applies to the whole realized credit interest | `IPoolCore`, `WaterfallMath` |
| G6 | Recovery beyond recorded losses | Treated as realized interest into tranche capital | `IPoolCore.recoverLoss` |
| G7 | Idle yield: fee recipient, losses, dual-token pools | Fee to `adminFeeRecipient`; a loss goes through the waterfall | `IPoolCore.harvestIdleYield` |
| G8 | Entry / exit fee recipient | `adminFeeRecipient`, paid in shares | `ITrancheVault` |
| G9 | Compliance reason codes | The code names the failed gate, not the underlying cause | `IV3Errors`, `V3Types` |
| G10 | Who calls cancel and claim | Investors call the vault; the queue is internal | `ITrancheVault`, `IRedemptionQueueV3` |
| G11 | Two tranches, one queue | Shared request ids, separate lanes, Senior settles first | `IRedemptionQueueV3` |
| G12 | Who computes the reward split | PoolCore | `IRewardDistributor` |
| G13 | How the rate model binds a credit | Not bound in this freeze; zero address means underwriter-set | `IRateModel` |
| G14 | Partial settlement | Allowed | `IPoolCore.settleRequest` |
| G15 | Redeem permission after the request | Owner checked at settlement, receiver at claim | `IPoolCore.settleRequest`, `ITrancheVault.claimRedeem` |
| G16 | Bucket granularity | Exact `matureAt`, FIFO within the day; bitmap is word-mapped | `IRedemptionQueueV3` |
| G17 | `minUnlockAt` beyond the horizon | Reverts | `IRedemptionQueueV3` |
| G18 | `processRedemptions()` signature | Takes `maxRequests` | `IPoolCore` |
| G19 | Wiped-out tranche | Deposits revert | `IPoolCore.recordDeposit` |
| G20 | Where roles live | `owner` and `bullaDao` once, on PoolCore | all modules |
| G21 | Credit-module timelock and the DAO allowlist | Timelock is the notice period at proposal; allowlist interface comes with the factory | `IPoolCore` |
| G22 | "Exact" solvency equality | Stated on book values, with a surplus that only donations change | `invariants.md` |
| G23 | Reward deposit warmup | No interface | `IRewardDistributor` |
| G24 | Idempotency | A client key on `requestRedeem` | `ITrancheVault` |
| G25 | Invoice-module errors and interface | Carried unparameterized through the carve | `errors-and-events.md` |
| G26 | Kickback push in the payment callback | Carried from V2.2, flagged | `InvoiceFactoringModule` |
| G27 | `rateModel` and module list in the topology | Stored on PoolCore; the list includes every status | `IPoolCore.getTopology` |
| G28 | Settlement at the end of a deposit or repayment | A failure in it does not revert the deposit or repayment | `IPoolCore` |

---

## G1. ERC-7540 conformance

**Plan.** Sections 1, 3 and 4 call the vault ERC-7540. Section 8.4 requires `previewRedeem(shares)` to return realized NAV as the marketplace floor. Section 4.1 requires queued shares to stay in `balanceOf[owner]` under `lockedShares[owner]`. Sections 3 and 4.4 claim proceeds with `claim(requestId, receiver)`.

**Standard** (ERC-7540, Final, read from eips.ethereum.org on 2026-12-07). For a vault with asynchronous redemption: `previewRedeem` and `previewWithdraw` MUST revert; shares MUST be removed from the owner's custody at `requestRedeem`; claims go through `redeem` / `withdraw` per controller, and the standard defines no claim by request id ("a future standard can optimize for nonzero request ID"). Cancellation is not in ERC-7540; draft ERC-7887 defines an asynchronous `cancelRedeemRequest(uint256 requestId, address controller)`.

**Reading.** The three plan behaviours stand; each has a stated reason in the plan (marketplace pricing, rewards during notice, feeder vaults with many concurrent requests). The vault therefore keeps the exact ERC-7540 signatures and events for `requestRedeem`, `pendingRedeemRequest`, `claimableRedeemRequest`, `isOperator`, `setOperator`, `RedeemRequest` and `OperatorSet` (the selector XORs were checked against the standard's ids `0xe3bc4e65` and `0x620ee8e4`), reports the operator interface id, and does not report the async-redeem interface id. Calling the vault "ERC-7540" in external documentation would be inaccurate; "ERC-7540 request and operator interface, with in-place escrow and claim by request id" is accurate. `cancelRedeemRequest(uint256)` is the plan's immediate cancel and deliberately does not use the ERC-7887 signature, whose flow is different.

**If overruled.** Full conformance needs: `previewRedeem` reverting (the marketplace and lens then need another price view), queued shares moved into the vault (the reward module then has to track queued shares itself, which the plan set out to avoid), and an aggregate per-controller claim through `redeem` (a loop over the controller's requests).

## G2. `redeem` and `withdraw`

**Plan.** Silent on the two ERC-4626 exit functions. Section 4.4 says that with `noticePeriod == 0`, liquidity and nothing queued ahead, "exits settle immediately". DEV-3250 gives the skeleton vault "synchronous redemption (zero notice)".

**Reading.** They are an instant path: request, settle and claim in one call, all or revert, and available only when `noticePeriod == 0`. `maxRedeem` / `maxWithdraw` return what that path accepts now, so ERC-4626's "must not exceed max" rule holds and a zero-notice pool works as a plain ERC-4626 vault for an integrator. With a notice period they revert and `requestRedeem` is the only exit.

**Differs from V2.2**, where `redeem` paid what liquidity allowed and queued the rest in the same call. In V3 the same outcome is `requestRedeem` followed by `claimRedeem`; the `PoolFixture` seam (DEV-3247) can express a V2.2-style `_redeem` that way.

**If overruled.** The alternative is ERC-7540's meaning (`redeem` is the claim), which needs the aggregate claim in G1.

## G3. Maturity-aware funding guardrail

**Plan.** Names a "maturity-aware funding guardrail" on `drawCapital(principal, expectedMaturity)` and the error `InsufficientLiquidity(requested, available, nextMaturityDay)`, and says a request in its notice window "does NOT freeze" funding. No formula.

**Reading.** A draw may use liquidity that is not needed by redemption requests maturing on or before the draw's own expected maturity:

```
available = availableLiquidity() - value of all requests with matureAt <= expectedMaturity
```

A request maturing after the loan is due does not restrict the draw. A request maturing before does, to the extent of its value. This is the conservative bound: it ignores repayments of other loans that will arrive before the request matures. It keeps the forward guarantee of plan section 4.3 honest in the other direction too, because the pool never lends out capital it has promised to return first.

With `noticePeriod == 0` every request is already matured, and matured requests are settled before anything else whenever cash exists, so a pool with an unsettled queue has no drawable liquidity. That reproduces the effect of V2.2's `RedemptionQueueNotEmpty` freeze in the equivalence configuration.

**If overruled.** A looser rule (reserve only for matured requests, or count scheduled repayments) raises utilization and weakens the guarantee to exiting investors. The interface does not change, only `drawCapital`'s revert condition.

## G4. Subordination ratio

**Plan.** Section 7B: "Junior cannot redeem (and new loans cannot draw) if Junior share drops below `minJuniorRatioBps`", without saying share of what. Section 7C: `deployable_capital = min(S + J, J / min_junior_ratio)`, with the example of 1M Junior and 10M Senior at 20% giving 5M deployable.

**Reading.** The ratio is Junior capital over deployed principal, which is the only reading under which the 7C example works (Junior over total capital would be 9% there and would block everything). So: a draw reverts if afterwards `J * 10_000 < minJuniorRatioBps * deployedPrincipal`; a Junior settlement is limited to what keeps that inequality; Senior deposits are never restricted. A loss may push the ratio below the minimum; draws and Junior exits then stay blocked until capital is restored.

**If overruled.** Junior over total capital would also have to cap Senior deposits, which the plan does not mention.

## G5. `k`

**Plan.** Section 7B defines `Y_senior = r_aave + (1 - k) x pool_spread` and `Y_junior = r_aave + (1 + k x S/J) x pool_spread`, with `k` a "per-pool risk-transfer coefficient". It does not say whether `k` can change. The formulas apply `k` to the spread over the idle rate, but `returnCapital` carries only `realizedInterest`, with no idle-rate component to separate out.

**Reading.** `k` is immutable per pool (`ImmutableBounds.riskTransferBps`): changing it moves yield between tranches under investors who are inside a notice period. On each repayment the waterfall splits the whole realized credit interest: Senior receives its pro-rata share reduced by `k`, Junior receives the rest; idle yield is split pro rata to capital with no `k`. Conservation is exact by construction. The split is `WaterfallMath`'s to define precisely (DEV-3249); this spec only fixes that its inputs are the interest amount, `S`, `J` and `k`.

**If overruled.** Applying `k` only to the spread over `r_aave` needs an idle-rate input at each repayment, and therefore a rate source on PoolCore.

## G6. Recovery beyond recorded losses

**Plan.** `recoverLoss` restores Senior losses first, then Junior. Silent on proceeds beyond both.

**Reading.** The excess is realized interest paid in the pool asset and is split by the waterfall into tranche capital, in both yield modes. In a DISTRIBUTING pool it is not sent to the distributor, because the pool asset may not be the interest token.

## G7. Idle yield

**Plan.** Section 9 gives the idle performance fee a settlement pattern (mint fee shares in Mode 1, skim in Mode 2) but no recipient. Silent on a loss in the idle vault, and on idle yield in a DISTRIBUTING pool whose interest token is not the pool asset.

**Reading.** The fee goes to `adminFeeRecipient`. A negative change in the idle position is a loss through the waterfall (Junior first). Net idle yield in a DISTRIBUTING pool goes to the distributor only when the interest token is the pool asset; otherwise it raises tranche capital.

## G8. Entry and exit fees

**Plan.** Section 9: "mint fee shares (or deduct to recipients)", recipients "allowlisted or exempt when redeeming minted fee shares". No recipient named.

**Reading.** Fees are paid in shares to `adminFeeRecipient` and move no assets: the entry fee is minted out of the depositor's shares, the exit fee is kept from the settlement burn instead of burned. The recipient may receive fee shares without passing `depositPermissions` and pays no exit fee on them, but exits through the queue like anyone else and must pass `redeemPermissions`.

## G9. Compliance reason codes

**Plan.** `ComplianceRejected(account, reasonCode, requiredDocVersion)`, and the compliance contracts are unchanged periphery.

**Gap.** The existing `Permissions.isAllowed(address) returns (bool)` gives no reason. So `reasonCode` can only say which gate failed and in which role (`ComplianceReason` in `V3Types.sol`), and `requiredDocVersion` is read from `poolDocumentVersion(vault)` when the permissions contract has it (`ComplianceDepositPermissions` does) and is 0 otherwise. Telling a sanctions hit from a missing KYC from an unsigned agreement needs a new view on the permissions contracts; `FactoringLens` can already tell them apart by querying the sanctions list, KYC gate and signature repo directly.

**Consequence to plan for.** `ComplianceDepositPermissions.isAllowed` and `AgreementSignatureRepo` key the agreement by `msg.sender`. In V3 the caller is the TrancheVault, so a pool's document version and its investors' signatures are recorded against each vault address, Senior and Junior separately.

## G10. Who calls cancel and claim

**Plan.** The interface sketch puts `cancelRedeemRequest` and `claim` on the queue. The lifecycle text has investors and feeders calling the TrancheVault, operator approvals live on the vault (`setOperator`), and `pendingClaims` is on PoolCore.

**Reading.** Investors, feeders, the marketplace and agents call only the vault: `requestRedeem`, `cancelRedeemRequest`, `claimRedeem`. The vault does the authorization and compliance checks and forwards to the queue, which forwards the payout to PoolCore. The queue keeps the sketch's function names; its mutating functions accept calls only from the pool's vaults and PoolCore. One address per tranche is what an agent needs to know.

## G11. Two tranches, one queue

**Plan.** "Single global NoticeFifoQueue", and `getTopology()` returns one `queue`. The sketch's `requestRedeem(owner, controller, shares, minUnlockAt)` has no tranche. Silent on ordering between a Senior and a Junior request.

**Reading.** One queue per pool. Request ids are unique across both tranches, which is what a feeder's one-to-one `coreRequestId` map needs. The tranche of a request is the vault that submitted it. Shares of the two vaults have different prices, so `scheduledSharesByDay`, `pendingSharesMaturingBy` and `totalPendingShares` are per tranche. `NoticeFifoQueue` settles matured Senior requests before matured Junior requests, and a Junior request held back by the subordination minimum never blocks a Senior one.

**If overruled.** One queue per vault is the alternative; PoolCore would then hold two queue addresses and the topology struct changes.

## G12. Who computes the reward split

**Plan.** The module map says `RewardDistributor` "splits Senior/Junior rewards via `WaterfallMath`"; section 5 says realized interest "routes out to `RewardDistributor` (split via `WaterfallMath`)".

**Reading.** PoolCore computes the split, since it must compute the same split for ACCUMULATING pools, and passes two amounts to `notifyReward`. The waterfall is then proved once, in one place.

## G13. How the rate model binds a credit

**Plan.** `IRateModel.getBorrowRateBps(pool, drawAmount, tenorSeconds)`, clamped inside the credit module. Silent on how the quote relates to the rate the underwriter sets on an invoice approval, and on where `r_aave` comes from, given that PoolCore must not import Aave.

**Reading.** The interface is frozen as sketched. A zero `rateModel` means the underwriter sets the rate freely, as in V2.2, which the equivalence configuration needs. How a non-zero model binds an approval (a floor, or the rate itself) and where the model reads the idle rate are settled in DEV-3256.

## G14. Partial settlement

**Plan.** Silent on a matured request larger than available cash.

**Reading.** It is settled in part, as V2.2 does for the request at the front: `pendingShares` falls, `pendingClaims[requestId]` rises, and the request keeps its place. A request can therefore hold both unsettled shares and unclaimed proceeds; cancelling releases only the former.

## G15. Redeem permission after the request

**Plan.** Feeder vaults re-check compliance at exit. DEV-3253 asks for a regression test of "redeem permissions re-validated at payout".

**Reading.** V2.2 drops a queued redemption at payout when the owner or the receiver has lost permission. V3 has no receiver until the claim, so the check splits: at settlement the owner must pass `redeemPermissions`, otherwise the request is cancelled and its shares unlocked; at claim the controller and the receiver must pass, otherwise the claim reverts and the proceeds wait.

## G16. Bucket granularity

**Plan.** "`maturityDay = matureAt / 1 days`", FIFO within a day, a "`uint256` bitmap".

**Reading.** A request settles only when `block.timestamp >= matureAt`, to the second. Within a day's bucket the order is insertion order, and settlement of the bucket stops at the first request not yet mature. After `noticePeriod` is lowered, a later request can sit behind an earlier one that matures later the same day; the delay is under 24 hours. One `uint256` covers 256 days, less than a one-year unlock horizon, so the bitmap is a mapping from word index to word.

## G17. `minUnlockAt` beyond the horizon

**Plan.** "Clamped to e.g. `now + 365 days`" in section 4.1, "bounded by `maxUnlockHorizon`" in the sketch.

**Reading.** The queue reverts with `UnlockHorizonExceeded` rather than silently shortening a lockup the caller asked for.

## G18. `processRedemptions()` signature

**Plan.** `PoolCore.processRedemptions()`.

**Reading.** `processRedemptions(uint256 maxRequests)`. V2.2 bounded the settlement loop's gas by capping the queue at `maxQueueSize`; with the cap gone the bound moves to the call.

## G19. Wiped-out tranche

**Plan.** Silent.

**Reading.** When a tranche has shares outstanding and zero capital, a deposit cannot be priced and reverts with `TrancheWipedOut`. V2.2 reverts with a division by zero in the same state.

## G20. Where roles live

**Plan.** Section 10 lists `onlyOwner` and `onlyBullaDao` rules per component without saying where the addresses are stored.

**Reading.** `owner` and `bullaDao` are stored once, on PoolCore, and every module reads them, so a pool cannot end up with modules owned by different addresses. Ownership keeps OpenZeppelin `Ownable` semantics, as V2.2. The `underwriter` is per credit module.

## G21. Credit-module timelock and the DAO allowlist

**Plan.** Adding a module needs a "`BullaDAO`-allowlisted impl + timelock >= `noticePeriod`". Idle vaults must be allowlisted. No interface for the allowlist.

**Reading.** The timelock is the queue's `noticePeriod` at the time of the proposal. PoolCore reads the allowlists from an immutable `registry()`; its interface is defined with the factory in DEV-3257. Modules wired by the factory at pool creation start ACTIVE.

## G22. "Exact" solvency equality

**Plan.** `cash + idleVault.convertToAssets(idleShares) + deployedPrincipal == seniorCapital + juniorCapital + totalPendingClaims`, "exact conservation".

**Gap.** As written, the equality fails between harvests (the idle position accrues continuously), by a wei on idle deposits (ERC-4626 rounds against the depositor), and after any direct token transfer to PoolCore.

**Reading.** `invariants.md` states it on PoolCore's book value of the idle position, as an inequality whose slack no pool function can change (SOL-1, SOL-2). In a pool that never received a direct transfer the slack is zero and the plan's equality holds on book values at all times, and on `convertToAssets` right after a harvest (SOL-8).

## G23. Reward deposit warmup

**Plan.** "Optional deposit warmup/epoch delay can be configured on the distributor."

**Reading.** No interface in this freeze: its mechanism is not specified, and it needs per-account state. DEV-3254 adds it through an interface PR if it is built.

## G24. Idempotency

**Plan.** "Optional client idempotency keys / replay-safe EIP-712 nonces so RPC timeout retries cannot double-lock `requestRedeem` shares."

**Reading.** A client key on the extended `requestRedeem` overload, usable once per owner. V3.0 has no signed-request path, so there is no nonce to make replay-safe.

## G25. Invoice-module errors and interface

**Plan.** Parameterized errors everywhere (section 11.4); the invoice logic "moves, it is not rewritten" (DEV-3250).

**Tension.** Adding parameters to an error changes its selector, and the carried-over tests match V2.2 selectors.

**Reading.** The carve keeps the invoice module's V2.2 errors as they are. The new V3 surfaces (PoolCore, vault, queue, distributor) are parameterized from the start. DEV-3256 parameterizes the invoice errors an agent needs bounds from (`errors-and-events.md` lists the targets) together with the test updates.

## G26. Kickback push in the payment callback

**Observation, not a plan gap.** `reconcileSingleInvoice` is the BullaClaim paid callback, and a reverting callback reverts the debtor's payment (`CallbackFailed`). V2.2 transfers the kickback to the factorer's receiver address inside that callback, so a receiver that cannot receive the token blocks the final payment of that invoice. The carve keeps this unchanged. Making the kickback a pull balance would remove the last third-party transfer from the debtor's payment path; it is outside the plan and needs its own ticket if wanted. This is also the reason decision 3 recommends against adding fee pushes to the same path.

## G27. `rateModel` and the module list in the topology

**Plan.** `getTopology()` returns `rateModel` and `creditModules[]`; section 10 says the rate model's output is clamped "inside credit module".

**Reading.** The pool-wide `rateModel` pointer is stored on PoolCore and read by credit modules. `creditModules` lists every module ever registered, whatever its status; `creditModuleStatus(module)` gives the status.

## G28. Settlement at the end of a deposit or repayment

**Plan.** Deposits and repayments settle matured redemptions as they arrive (section 4.4). Silent on what happens when that settlement fails.

**Why it matters.** Settlement makes external calls: the permissions contract, the reward hook, and the idle vault when cash is short. `returnCapital` is reached from the BullaClaim payment callback, where a revert reverts the debtor's payment. Without a rule, a paused idle vault or a faulty permissions contract would stop debtors from paying.

**Reading.** In `recordDeposit`, `returnCapital` and `recoverLoss`, the trailing settlement is isolated: if it fails, the deposit, repayment or recovery still succeeds and the requests stay queued for the next `processRedemptions` call (invariant NTC-21). A direct call to `processRedemptions` is not isolated and reports the failure.

