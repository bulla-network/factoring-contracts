# Errors and events

The error catalog of plan section 11.4, the events the subgraph indexes, the role behind every setter, and the mapping from V2.2 events to V3 events. Signatures are in the interface files; this document says who raises what, and what a caller does about it.

A check at the end of the PR's verification confirms that every error and event declared in the V3 interfaces appears below.

## 1. Error rules

1. Errors are custom errors. No `require` strings.
2. An error carries the values a caller needs to correct the call without a second read: the bound that was exceeded, the time it becomes possible, the address that failed.
3. One error per cause. An error used by more than one module is declared once, in `IV3Errors`, and every module interface inherits it, so a client decodes any V3 revert with one ABI.
4. An error with no parameters is allowed only where nothing would help the caller (`ZeroAddress`, `ZeroAmount`).
5. Authorization failures are always `Unauthorized(caller, required)`, where `required` is a `Role` from `V3Types.sol`. There is no per-role error.

## 2. Shared errors (`IV3Errors`)

| Error | Raised when | What the caller does |
| -- | -- | -- |
| `Unauthorized(caller, required)` | The caller lacks the role the function needs | Call from the right account. `required` names it |
| `ZeroAddress()` | A required address argument is zero | |
| `ZeroAmount()` | A required amount is zero | |
| `InsufficientLiquidity(requested, available, nextMaturityDay)` | `drawCapital` asks for more than the funding guardrail allows (PROVISIONAL(G3)) | Retry with at most `available`, or after day `nextMaturityDay` (days since the epoch; 0 if no request is scheduled) |
| `SubordinationBreached(currentBps, minBps)` | A draw would leave Junior cover below the minimum (PROVISIONAL(G4)) | Draw less, or wait for Junior deposits |
| `NoticeNotMatured(requestId, matureAt, nowTs)` | An action needs a matured request | Retry at `matureAt` |
| `ComplianceRejected(account, reasonCode, requiredDocVersion)` | `account` failed a permissions check. `reasonCode` is a `ComplianceReason` naming the gate and the role (PROVISIONAL(G9)) | Stop and hand to a human: KYC, sanctions or a new agreement version to sign (`requiredDocVersion`, 0 if unknown) |
| `ParameterOutOfBounds(parameter, value, min, max)` | A setter argument is outside its bounds. `parameter` is the setter's name as `bytes32` | Use a value in `[min, max]` |
| `DeadlineExpired(deadline, nowTs)` | A bounded call or a permit arrived after its deadline | Re-sign or re-quote |
| `ReceiverNotAllowed(caller, principal, receiver)` | An operator named a receiver that is neither its principal nor one of the principal's payout sinks | Use the principal, or have the principal call `setPayoutSink` |
| `RequestNotFound(requestId)` | No such request | |
| `NothingToClaim(requestId)` | The request has no settled, unclaimed proceeds | Wait for settlement (`claimableRedeemRequest`) |
| `FunctionNotSupported(selector)` | The function exists for interface compatibility and is disabled (`mint`, PROVISIONAL(D4)) | Use `deposit` |

## 3. Module errors

### `IPoolCore`

| Error | Raised by |
| -- | -- |
| `CreditModuleNotActive(module, status)` | `drawCapital` (needs ACTIVE); `returnCapital`, `realizeLoss`, `recoverLoss` (need ACTIVE or PAUSED); `activateCreditModule`, `setCreditModulePaused` on a wrong status |
| `CreditModuleTimelocked(module, activatableAt, nowTs)` | `activateCreditModule` before the timelock |
| `NotAllowlisted(implementation)` | `proposeCreditModule`, `setIdleVault` |
| `ExceedsDeployedPrincipal(module, amount, deployed)` | `returnCapital`, `realizeLoss` |
| `InterestTokenMismatch(expected, actual)` | `returnCapital` |
| `IdleVaultNotEmpty(idleVault, remainingShares)` | `setIdleVault` |
| `IdleVaultAssetMismatch(idleVault, expected, actual)` | `setIdleVault` |
| `TrancheWipedOut(tranche)` | `recordDeposit` (PROVISIONAL(G19)) |
| `TrancheNotConfigured(tranche)` | Any call naming JUNIOR in a single-tranche pool |

### `ITrancheVault`

| Error | Raised by |
| -- | -- |
| `InsufficientUnlockedShares(owner, requested, unlocked)` | `transfer`, `transferFrom`, `requestRedeem`, `redeem`, `withdraw` |
| `ControllerMustBeOwner(caller, owner, controller)` | `requestRedeem` by an operator or allowance holder |
| `DuplicateRequest(owner, idempotencyKey, existingRequestId)` | `requestRedeem` with a key already used. The caller treats it as success and uses `existingRequestId` |
| `SlippageExceeded(actual, bound)` | Bounded `deposit`, `depositWithPermit` |
| `InvalidSignature(signer)` | Both `permit` overloads |

### `IRedemptionQueueV3`

| Error | Raised by |
| -- | -- |
| `UnlockHorizonExceeded(minUnlockAt, maxUnlockAt)` | `requestRedeem` (PROVISIONAL(G17)) |
| `NothingToCancel(requestId)` | `cancelRedeemRequest` on a request with no pending shares |

### `IRewardDistributor`

| Error | Raised by |
| -- | -- |
| `AutoCompoundDisabled()` | `claimFor` |
| `UnknownVault(vault)` | `claimFor`, `earned`, `onShareBalanceChanged` from an address that is not one of the pool's vaults |

### `IInvoiceProviderAdapterV3`

| Error | Raised by |
| -- | -- |
| `InvoiceNotFound(invoiceId)` | Every function |
| `UnknownClaimController(invoiceId, controller)` | `initializeInvoice`, `getInvoiceDetails` when the claim's controller is not one the adapter knows |

### Errors inherited from OpenZeppelin 5.3

They keep their OpenZeppelin names and parameters, which are already parameterized.

| Error | Where |
| -- | -- |
| `ERC20InsufficientBalance(sender, balance, needed)`, `ERC20InsufficientAllowance(spender, allowance, needed)`, `ERC20InvalidSender`, `ERC20InvalidReceiver`, `ERC20InvalidApprover`, `ERC20InvalidSpender` | Vault share ledger |
| `ERC4626ExceededMaxDeposit(receiver, assets, max)` | `deposit` when `maxDeposit(receiver) == 0` for a reason other than compliance (a wiped-out tranche) |
| `ERC4626ExceededMaxRedeem(owner, shares, max)`, `ERC4626ExceededMaxWithdraw(owner, assets, max)` | The instant path (PROVISIONAL(G2)) |
| `SafeERC20FailedOperation(token)` | Any token transfer |
| `ReentrancyGuardReentrantCall()` | Any guarded entrypoint |
| `InvalidInitialization()`, `NotInitializing()` | Clone initialization |

Two deliberate differences from OpenZeppelin defaults: owner checks revert `Unauthorized(caller, Role.OWNER)` and not `OwnableUnauthorizedAccount`, and `permit` reverts `DeadlineExpired` / `InvalidSignature(owner)` and not `ERC2612ExpiredSignature` / `ERC2612InvalidSigner`, because with `SignatureChecker` there is no recovered signer to report.

### `InvoiceFactoringModule`: errors carried from V2.2

The carve keeps these with their V2.2 selectors so the carried tests keep matching (PROVISIONAL(G25)). The last column is the parameterized form DEV-3256 moves to, together with the tests.

| V2.2 error | In V3 | Target in DEV-3256 |
| -- | -- | -- |
| `CallerNotUnderwriter()` | kept | `Unauthorized(caller, UNDERWRITER)` |
| `CallerNotBullaDao()` | kept | `Unauthorized(caller, BULLA_DAO)` |
| `CallerNotOriginalCreditor()` | kept | |
| `UnauthorizedFactoring(caller)` | kept | `ComplianceRejected(caller, FACTORING_CALLER, 0)` |
| `UnauthorizedReceiverAddress(receiver)` | kept | `ComplianceRejected(receiver, FACTORING_RECEIVER, 0)` |
| `InvoiceNotApproved()`, `InvoiceAlreadyFunded()`, `InvoiceAlreadyPaid()`, `InvoiceCanceled()`, `InvoiceNotActive()`, `InvoiceCannotBePaid()`, `InvoiceTokenMismatch()`, `InvoicePaidAmountChanged()`, `InvoiceCreditorChanged()` | kept | each gains `invoiceId` |
| `ApprovalExpired()` | kept | `ApprovalExpired(invoiceId, validUntil, nowTs)` |
| `InvoiceNotPaid()` | no longer raised by `reconcileSingleInvoice`, which becomes a no-op (plan section 11.5) | |
| `InsufficientFunds(available, required)` | replaced at the carve by `InsufficientLiquidity` from `IPoolCore.drawCapital` | |
| `RedemptionQueueNotEmpty()` | removed: the funding freeze is replaced by the guardrail (PROVISIONAL(G3)) | |
| `InvalidPercentage()`, `InvalidAddress()`, `InvalidReceiverAddressIndex()`, `FeesExceedFundedAmount()`, `NoFeesToWithdraw()`, `InvoiceSetPaidCallbackFailed()` | kept | `InvalidPercentage` becomes `ParameterOutOfBounds` |
| `InvoiceNotImpaired()`, `InvoiceAlreadyImpaired()`, `InvoiceImpairFailed()` | kept, for `writeOffInvoice` | each gains `invoiceId`. PROVISIONAL(D1) |
| `CallerNotInsurer()`, `ImpairmentGrossGainBpsMustBePositive()` | removed. PROVISIONAL(D1) | |
| `FunctionNotSupported()` | moves to the vault as `FunctionNotSupported(selector)`. PROVISIONAL(D4) | |
| `UnauthorizedDeposit(caller)`, `UnauthorizedWithdrawal(caller)`, `UnauthorizedRedeem(caller)`, `UnauthorizedTransfer(account)` | replaced at the carve by `ComplianceRejected` on the vault | |

New in V3, to be declared with the module's interface: `WriteOffTooEarly(invoiceId, allowedAt, nowTs)` (PROVISIONAL(D1)), `CollateralNotEscrowed(invoiceId)`, `InvoiceNotBinding(invoiceId)`, `NoSeizedCollateral(invoiceId)`, `ProceedsBelowMinimum(invoiceId, proceeds, minProceeds)`. Names are proposals for DEV-3256.

All twelve errors of the V2.2 `RedemptionQueue` are removed with it; their V3 counterparts are `Unauthorized`, `RequestNotFound`, `NothingToCancel` and `ReceiverNotAllowed`. The factory's errors are carried by `PoolFactory` except the two about init bytecode (DEV-3257).

## 4. Setters: role, bound, event

Roles are read from PoolCore (PROVISIONAL(G20)). "Owner" is `IPoolCore.owner()`, "DAO" is `IPoolCore.bullaDao()`.

| Module | Function | Role | Bound | Event |
| -- | -- | -- | -- | -- |
| PoolCore | `proposeCreditModule` | Owner | Allowlisted implementation | `CreditModuleProposed` |
| PoolCore | `activateCreditModule` | Owner | After `activatableAt` | `CreditModuleStatusChanged` |
| PoolCore | `setCreditModulePaused` | Owner or DAO | | `CreditModuleStatusChanged` |
| PoolCore | `setIdleVault` | Owner | Allowlisted, same asset, current position empty | `IdleVaultChanged` |
| PoolCore | `setCashBufferTarget` | Owner | | `CashBufferTargetChanged` |
| PoolCore | `setRateModel` | Owner | | `RateModelChanged` |
| PoolCore | `setMinJuniorRatioBps` | Owner | `[minJuniorRatioFloor, 10_000]` | `MinJuniorRatioBpsChanged` |
| PoolCore | `setIdlePerformanceFeeBps` | Owner | `[0, maxFeeBps]` | `IdlePerformanceFeeBpsChanged` |
| PoolCore | `setAdminFeeRecipient` | Owner | Non-zero | `AdminFeeRecipientChanged` |
| PoolCore | `setProtocolFeeRecipient` | DAO | Non-zero | `ProtocolFeeRecipientChanged` |
| PoolCore | `setBullaDao` | DAO | Non-zero | `BullaDaoChanged` |
| PoolCore | `transferOwnership`, `renounceOwnership` | Owner | | `OwnershipTransferred` (OpenZeppelin) |
| TrancheVault | `setFees` | Owner | Each `[0, maxFeeBps]` | `FeesChanged` |
| TrancheVault | `setDepositPermissions` | Owner | Non-zero | `DepositPermissionsChanged` |
| TrancheVault | `setRedeemPermissions` | Owner | Non-zero | `RedeemPermissionsChanged` |
| Queue | `setNoticePeriod` | Owner | `[0, maxNoticePeriod]` | `NoticePeriodChanged` |
| RewardDistributor | `setStreamDuration` | Owner | `streamDurationBounds()` | `StreamDurationChanged` |
| RewardDistributor | `setAutoCompoundAllowed` | Owner | | `AutoCompoundAllowedChanged` |
| RewardDistributor | `setCompounder` | Owner | | `CompounderSet` |
| InvoiceFactoringModule | `setUnderwriter`, `setApprovalDuration`, `setTargetYield`, `setAdminFeeBps`, `setFactoringPermissions`, `withdrawAdminFeesAndSpreadGains` | Owner | As V2.2 | As V2.2 |
| InvoiceFactoringModule | `setProtocolFeeBps`, `withdrawProtocolFees` | DAO | As V2.2 | As V2.2 |

Account-level settings need no role: `setOperator` (`OperatorSet`) and `setPayoutSink` (`PayoutSinkSet`) act on the caller only.

## 5. Events the subgraph indexes

Every state change a V3 pool makes is visible in an event of the module that made it. Nothing has to be read from call traces.

### `IPoolCore`

| Event | Emitted by | Use |
| -- | -- | -- |
| `PoolCoreInitialized` | `initialize` | Creates the pool entity with its topology, yield mode and bounds |
| `TrancheCapitalChanged` | Every change of a tranche's capital | The capital and price history of a tranche. `reason` gives the breakdown V2.2 kept in four counters |
| `CapitalDrawn` | `drawCapital` | Deployed principal per module |
| `CapitalReturned` | `returnCapital` | Repayments and the interest split |
| `LossRealized` | `realizeLoss` | Write-offs per tranche |
| `LossRecovered` | `recoverLoss` | Recoveries per tranche |
| `RedemptionSettled` | `settleRequest` | Shares burned and assets owed, per request |
| `ClaimPaid` | `payClaim` | Payouts |
| `CreditModuleProposed`, `CreditModuleStatusChanged` | Module lifecycle | Topology |
| `IdleVaultChanged`, `CashBufferTargetChanged`, `IdleRebalanced`, `IdleYieldHarvested` | Idle management | Idle position and yield |
| `RateModelChanged`, `MinJuniorRatioBpsChanged`, `IdlePerformanceFeeBpsChanged`, `AdminFeeRecipientChanged`, `ProtocolFeeRecipientChanged`, `BullaDaoChanged` | Setters | Configuration |

### `ITrancheVault`

| Event | Emitted by | Use |
| -- | -- | -- |
| `Transfer`, `Approval` (ERC-20) | Share ledger | Balances. A settlement burn is a `Transfer` to the zero address |
| `Deposit(sender, owner, assets, shares)` (ERC-4626) | `deposit` and its overloads | Deposits |
| `Withdraw(sender, receiver, owner, assets, shares)` (ERC-4626) | `redeem`, `withdraw` only (the instant path) | See the note below |
| `RedeemRequest` (ERC-7540) | `requestRedeem` | A new request, with the caller |
| `OperatorSet` (ERC-7540), `PayoutSinkSet` | Account settings | Delegations |
| `FeeSharesIssued` | Entry fee, exit fee, idle performance fee | Fee revenue in shares |
| `FeesChanged`, `DepositPermissionsChanged`, `RedeemPermissionsChanged` | Setters | Configuration |

**Exits are not one event.** ERC-4626 requires `Withdraw` only from `redeem` and `withdraw`, and that is the only place the vault emits it. On the request path an exit is `RedeemRequest`, then one or more `RedemptionSettled` (shares burned, assets owed), then `ClaimPaid` (assets paid). An indexer that reads only `Withdraw` sees no exits from a pool with a notice period.

### `IRedemptionQueueV3`

| Event | Emitted by | Use |
| -- | -- | -- |
| `RedeemRequestQueued` | `requestRedeem` | The request entity: tranche, owner, controller, shares, `matureAt` |
| `RedeemRequestCancelled` | `cancelRedeemRequest`, and settlement of a request whose owner lost permission | `reason` tells the two apart |
| `RedeemRequestClosed` | When a request has nothing pending and nothing unclaimed | Closes the entity |
| `NoticePeriodChanged` | `setNoticePeriod` | Configuration |

### `IRewardDistributor`

| Event | Emitted by | Use |
| -- | -- | -- |
| `RewardNotified` | `notifyReward` | Distributions per tranche |
| `RewardClaimed` | `claim`, `claimFor` | One dividend ledger entry per event (plan section 5) |
| `StreamDurationChanged`, `AutoCompoundAllowedChanged`, `CompounderSet` | Setters | Configuration |

### `InvoiceFactoringModule`

Carried from V2.2 with the same signatures: `InvoiceApproved`, `InvoiceFunded`, `InvoicePaid`, `InvoiceUnfactored`, `InvoiceKickbackAmountSent`, `ApprovalDurationChanged`, `UnderwriterChanged`, `ProtocolFeeBpsChanged`, `ProtocolFeesWithdrawn`, `AdminFeeBpsChanged`, `AdminFeesWithdrawn`, `FactoringPermissionsChanged`, `TargetYieldChanged`.

New, to be declared with the module's interface (names are proposals for DEV-3256): `InvoiceWrittenOff(invoiceId, outstandingBalance, principalLoss, caller)`, `WrittenOffInvoiceRecovered(invoiceId, amountRecovered)` (both PROVISIONAL(D1)), `CollateralSeized(invoiceId, token, tokenId)`, `SeizedCollateralSettled(invoiceId, buyer, proceeds)`, `SeizedCollateralTransferred(invoiceId, auctionHouse)`.

## 6. V2.2 events and what replaces them

### `BullaFactoringV2_2`

| V2.2 event | V3 |
| -- | -- |
| `Deposit`, `Transfer`, `Approval` | Same, on the vault |
| `Withdraw` | Vault `Withdraw` on the instant path; `RedemptionSettled` + `ClaimPaid` on the request path |
| `InvoiceApproved`, `InvoiceFunded`, `InvoicePaid`, `InvoiceUnfactored`, `InvoiceKickbackAmountSent` | Same, on the invoice module. PoolCore adds `CapitalDrawn` and `CapitalReturned` |
| `ActivePaidInvoicesReconciled` | Removed: declared in V2.2 and never emitted |
| `ApprovalDurationChanged`, `UnderwriterChanged`, `ProtocolFeeBpsChanged`, `AdminFeeBpsChanged`, `FactoringPermissionsChanged`, `TargetYieldChanged` | Same, on the invoice module |
| `ProtocolFeesWithdrawn`, `AdminFeesWithdrawn` | Same, on the invoice module. PROVISIONAL(D3) |
| `BullaDaoAddressChanged` | `IPoolCore.BullaDaoChanged` |
| `DepositPermissionsChanged`, `RedeemPermissionsChanged` | Same, on each vault |
| `RedemptionQueueChanged` | Removed: the queue is fixed at creation |
| `GracePeriodDaysChanged` | Removed with the dead variable |
| `InvoiceImpaired` | `InvoiceWrittenOff` on the module, `LossRealized` on PoolCore. PROVISIONAL(D1) |
| `ImpairedInvoiceReconciled` | `WrittenOffInvoiceRecovered` on the module, `LossRecovered` on PoolCore. PROVISIONAL(D1) |
| `InsurerChanged`, `InsuranceParamsChanged`, `InsuranceWithdrawn`, `InsuranceRecovered` | Removed. PROVISIONAL(D1) |
| `OwnershipTransferred` | Same, on PoolCore |

### `RedemptionQueue`

| V2.2 event | V3 |
| -- | -- |
| `RedemptionQueued(owner, receiver, shares, assets, queueIndex)` | `RedeemRequest` on the vault and `RedeemRequestQueued` on the queue. There is no receiver until the claim and no `assets` figure: requests are in shares |
| `RedemptionProcessed(owner, receiver, shares, assets, queueIndex)` | `RedemptionSettled` (shares, assets), then `ClaimPaid` (receiver) |
| `RedemptionCancelled(owner, queueIndex)` | `RedeemRequestCancelled(requestId, reason, sharesUnlocked)` |

### `BullaFactoringFactoryV2_1`

| V2.2 event | V3 (`PoolFactory`, DEV-3257) |
| -- | -- |
| `PoolCreated` | `PoolCreated` carrying the PoolCore address and topology; the per-module detail is in `PoolCoreInitialized` |
| `InvoiceProviderAdapterChanged`, `ZodiacRolesConfigChanged`, `ProtocolFeeBpsChanged`, `AssetWhitelistChanged`, `PoolCreationFeeChanged`, `FeesWithdrawn` | Same |
| `CallbacksWhitelisted(pool)` | Same, with the invoice module's address: the module is the BullaClaim callback target |
| `InitBytecodeConfigChanged` | Removed with bytecode verification |
