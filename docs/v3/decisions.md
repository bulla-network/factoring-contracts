# Decisions for Ben

The five decisions DEV-3248 leaves open. The interfaces and documents in this PR are written against the recommended option of each, and every place that depends on one carries the tag `PROVISIONAL(Dn)`:

```
grep -rn "PROVISIONAL(D" contracts/interfaces docs/v3
```

| # | Decision | Recommendation | If Ben picks otherwise, what changes |
| -- | -- | -- | -- |
| D1 | Insurance, and who triggers `realizeLoss` | No insurer in V3.0. The underwriter or pool owner writes an invoice off once it is past its impairment date; anyone can after a further fixed backstop | Invoice module surface and storage, adapter `getImpairTarget`, 47 + 18 tests |
| D2 | `FactoringFundManager` and `GhoBullaFacilitator` | Fund manager: keep, pointed at a `TrancheVault`, no code change. GHO facilitator: leave on V2.x | Nothing in the interfaces |
| D3 | Fee settlement | Pull balances, as V2.2 | Two slots and two functions in the invoice module, 37 tests |
| D4 | `mint` | Stays disabled; `previewMint` is implemented | Three members of `ITrancheVault`, 3 tests |
| D5 | LP migration from V2.x | Redeem, then deposit; no tooling in V3.0 | Nothing in the interfaces |

Test counts are test functions in `test/foundry/` on `main` at the time of writing (692 `function test...` declarations, counted by declaration, so a lower bound on the 723 that `forge test` runs). "Keeps" means the test survives the carve with at most a setup or symbol rename; "retires" means it is deleted and replaced by a V3 test.

---

## D1. Insurance, and who triggers `realizeLoss`

**V2.2 today.** A premium (`insuranceFeeBps` of the funded amount) is withheld at funding into `insuranceBalance`. Only the `insurer` can call `impairInvoice`. The insurance fund then pays the pool `impairmentGrossGainBps` of the outstanding balance, topped up from the insurer's own wallet when the fund is short, and whatever is left of the gross funded amount is recorded as `impairmentLosses`. Later recoveries above the insurer's payout are shared with investors by `recoveryProfitRatioBps`.

**Plan.** Section 1 says the Junior tranche "generalizes V2.2's bespoke insurer / insurance reserve". Section 3 gives PoolCore `realizeLoss` and `recoverLoss`, callable by a credit module. Nothing says who makes the credit module call them.

### Part 1: is there an insurer in V3.0?

| Option | What it means | Cost |
| -- | -- | -- |
| **A. No insurer (recommended)** | The insurance state, parameters, role and events are removed. A loss goes to Junior capital first, then Senior. In a single-tranche pool there is no first-loss buffer: a write-off lowers the share price directly | Retires `TestInsurance.t.sol` (47 tests, already tagged "replaced by waterfall tests" in DEV-3247). 18 tests in 13 other files mention an insurance symbol and need the reference removed. The differential fixture runs V2.2 with `insuranceFeeBps = 0` |
| B. Keep the insurance fund next to the tranches | Two loss absorbers. The spec must then define their order, the solvency invariant gains an `insuranceBalance` term, and the insurer's wallet top-up stays as an external dependency of a write-off | Keeps the 47 tests. Adds the fund's state and functions to the invoice module, and the fund to every waterfall proof and to the audit scope |
| C. Insurance only in single-tranche pools | A per-pool switch between B and A | Both code paths to build, test and audit |

A measurement that makes A cheap: with `insuranceFeeBps` set to 0 in `CommonSetup`, 700 of the 723 tests still pass. The 23 that fail are 22 in `TestInsurance` and `testUnfactorLeavesInsuranceBalanceUnbackedByCash`, which is itself about the insurance balance. No other carried-over test depends on the premium.

What A gives up: a pool that wants first-loss protection without selling a Junior tranche has no mechanism for it. The answer in V3 is a Junior tranche held by the party that used to be the insurer.

### Part 2: who triggers the write-off, and when?

"Impairment date" below is the invoice's due date plus the grace period recorded on the claim (`impairmentGracePeriod`), which V2.2 already reads from the adapter.

| Option | Risk |
| -- | -- |
| Underwriter or pool owner only, after the impairment date | Nobody is obliged to act. Redemptions settle at the realized price, which still counts a defaulted invoice at full value until it is written off, so investors who exit first are paid in full and the loss stays with those who remain |
| Anyone, as soon as the impairment date passes | A debtor a few days late is written off by a stranger and recovered a week later. Each swing moves the share price, and someone who deposits between the two profits at the expense of existing investors |
| **Both (recommended):** underwriter or pool owner from the impairment date; anyone after a further `writeOffBackstop` | The underwriter keeps discretion over a late payer, and a loss cannot be hidden indefinitely |

`writeOffBackstop` would be set at pool creation and not changeable. 30 days is a reasonable default; the value is Ben's.

**What the recommendation looks like in this PR.** `IPoolCore.realizeLoss(principalLoss)` and `recoverLoss(recoveredAssets)` take no insurer. The invoice module gets `writeOffInvoice(invoiceId)` in place of `impairInvoice`; payments on a written-off invoice go to `recoverLoss`. `IInvoiceProviderAdapterV3.getImpairTarget` stays, because the claim is still marked impaired on BullaClaim. The ownership map lists every insurance symbol as removed.

**Question for Ben.** Confirm no insurer role in V3.0, and the hybrid trigger with a 30-day backstop?

---

## D2. `FactoringFundManager` and `GhoBullaFacilitator`

Neither is in the plan. Both are periphery contracts in this repository that hold a pool address.

### `BullaFactoringFundManager` (capital calls)

It uses two functions of the pool: `asset()` and `deposit(assets, receiver)`. Both are plain ERC-4626 and exist unchanged on `ITrancheVault`.

| Option | Cost |
| -- | -- |
| **Keep as periphery, pointed at a `TrancheVault` (recommended)** | No contract change. Its 61 tests (50 under `test/foundry/FundManager/`, 11 in `TestFundManagerFactoringIntegration`) keep running once their setup deploys a V3 pool. The fund manager's address must be allowed by the vault's `depositPermissions`, as today |
| Leave on V2.x only | The 61 tests are deleted from `main`. A fund that raises by capital call cannot use a V3 pool |

One fund manager serves one vault. A fund that calls capital into both tranches deploys two.

### `GhoBullaFacilitator`

It depends on three things V3 changes: `redeem` paying out in the same call, the V2.2 queue API (`getRedemptionQueue().isQueueEmpty()`), and `maxWithdraw` meaning "liquid now". In V3 an exit is request, settle, claim.

| Option | Cost |
| -- | -- |
| **Leave on V2.x for V3.0 (recommended)** | Its 25 tests (`TestGhoBullaFacilitator`) leave `main` with the V2.2 pool; they stay on `release/v2.2`. No GHO facilitator on V3 pools until it is ported |
| Port to V3 now | A rewrite of its redeem and settle path against the request and claim flow, new tests, and another contract in the V3.0 audit scope. No V3 GHO pool is scheduled that would use it |

If a GHO pool on V3 is wanted later, the port is a V3.1 ticket and needs nothing from the core: the facilitator is an ordinary investor that calls `requestRedeem` and `claimRedeem`.

PROVISIONAL(D2): nothing in the interfaces depends on this. It decides which periphery tests DEV-3250 carries and which it leaves behind (`v2-equivalence.md`, "Periphery").

**Question for Ben.** Keep the fund manager on V3 unchanged, and leave the GHO facilitator on V2.x until a V3 GHO pool is planned?

---

## D3. Fee settlement: push or pull

**Plan.** Section 9 says "direct push per batch to recipients (or local pull balance)"; the DEV-3256 scope line says "direct fee push".

**V2.2 today.** Protocol fees and admin fees with spread gains accumulate in `protocolFeeBalance` and `adminFeeBalance` and are withdrawn by the DAO and the owner.

| Option | For | Against |
| -- | -- | -- |
| **Pull balances, as V2.2 (recommended)** | Keeps the 37 tests outside `TestInsurance` that read a fee balance or call a withdrawal, and lets the differential suite (DEV-3251) compare fee balances between V2.2 and V3 after every step. Adds no transfer to the payment callback | Two storage slots and two functions stay in the invoice module. Someone has to call the withdrawals |
| Push per batch | Two slots and two functions fewer | The 37 tests are rewritten against recipient balances. More importantly, admin and spread fees are realized inside `reconcileSingleInvoice`, which BullaClaim calls as the debtor pays, and BullaClaim reverts the payment if that callback reverts. A fee recipient that cannot receive the token (a blacklisted address, a contract that rejects it) would then block debtors from paying |

The second point decides it. The same exposure already exists for the kickback transfer (`plan-gaps.md`, G26) and should not be widened.

With pull balances, the withdrawals pay `IPoolCore.protocolFeeRecipient()` and `IPoolCore.adminFeeRecipient()`. Both default to the DAO and the pool owner, so the equivalence configuration behaves as V2.2.

**Question for Ben.** Keep pull balances for invoice fees?

---

## D4. `mint`

**V2.2 today.** `mint` reverts `FunctionNotSupported()`. `maxMint` is not overridden, so it returns OpenZeppelin's `type(uint256).max` although `mint` cannot succeed. **Plan.** Section 8.4 needs `previewMint(shares)` as the deposit-side price ceiling for the marketplace; it does not ask for `mint`.

| Option | Cost |
| -- | -- |
| **Keep `mint` disabled, implement `previewMint` (recommended)** | Keeps the 3 `mint` tests in `TestMissingCoverage` (the error gains a selector parameter). V3 makes `maxMint` return 0, which is how ERC-4626 says "disabled", so integrators that follow the standard are not misled (V2.2 reports the maximum) |
| Enable `mint` | A second entry path that needs the same compliance checks, slippage bound, entry-fee handling and rounding proofs as `deposit`. No periphery contract, feeder or the marketplace design calls it |

**What the recommendation looks like in this PR.** `ITrancheVault.mint` reverts `FunctionNotSupported(mint.selector)`, `maxMint` returns 0, and `previewMint` returns the assets a deposit would need for that many shares, rounded up.

**Question for Ben.** Keep `mint` disabled?

---

## D5. LP migration from V2.x

V2.x pools are immutable and stay live. An investor moves by redeeming from the V2.x pool and depositing into the V3 vault.

| Option | Cost |
| -- | -- |
| **Redeem, then deposit; no tooling in V3.0 (recommended)** | None in contracts. Two things the investor-facing side has to handle, below |
| A migration contract that redeems and deposits in one transaction | A new audited periphery contract that depends on V2.x liquidity at the moment of the call (a queued V2.x redemption cannot be made atomic), for a one-time action |

What the recommended path still needs outside the contracts:

- **The offering agreement is signed again.** `ComplianceDepositPermissions` and `AgreementSignatureRepo` record the agreement per pool address. The V3 vault is a new address, so every investor signs for it, and separately for Senior and Junior. KYC and sanctions checks are not per pool and carry over.
- **A V2.x exit can queue.** An investor leaving a V2.x pool that is fully deployed waits in its queue as today. Nothing in V3 changes that.

PROVISIONAL(D5): nothing in the interfaces depends on this.

**Question for Ben.** Confirm redeem-then-deposit with no migration tooling in V3.0?

---

## Where each decision shows up

| Decision | Interfaces | Documents |
| -- | -- | -- |
| D1 | `IPoolCore.realizeLoss`, `IInvoiceProviderAdapterV3.getImpairTarget` | `README.md` (invoice module surface), `ownership-map.md` (insurance symbols, `impairInvoice`), `storage-layout.md`, `invariants.md` (INV group), `errors-and-events.md`, `v2-equivalence.md` |
| D2 | none | `v2-equivalence.md` |
| D3 | none | `README.md`, `ownership-map.md` (fee balances and withdrawals), `storage-layout.md`, `errors-and-events.md` |
| D4 | `ITrancheVault` (`mint`, `maxMint`, `previewMint`) | `ownership-map.md`, `v2-equivalence.md` |
| D5 | none | `v2-equivalence.md` |
