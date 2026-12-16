# V3 allowlist: carried tests that fail against V3Fixture on purpose

`make test_v3` runs the carried suite (`test/foundry/*.t.sol`) against a real V3 pool
(`test/foundry/helpers/V3Fixture.sol`). Every test that fails there is listed below with
the intentional difference that makes it fail and where the spec states it. A failing test
that is not listed here is a bug in V3 or in the fixture; `make test_v3_check` fails on it, and on an
entry that passes again. `make test` runs the same files
against V2.2 (`V2Fixture`), where all of them pass.

## Reasons

| Code | Reason | Stated in |
|---|---|---|
| C1 | Condition 1: the protocol fee is an annual rate (at most 10%/yr); the flat V2.2 bps used here has no exact rate for the tenor, or is above the cap | group 8 condition 1; INV-23; `ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS` |
| C3 | Condition 3: the kickback is booked on the module, not paid at reconciliation or unfactoring | group 8 condition 3; INV-18 |
| ERRV | Same refusal, V3 error: `ComplianceRejected` for deposits and share transfers | `ITrancheVault.ComplianceRejected`; `IDepositPermissions` NatSpec |
| ERRR | Same refusal, V3 error: `Unauthorized(caller, role)` for owner, underwriter and DAO checks | `IV3Errors.Unauthorized` |
| ERRL | Same refusal, V3 error: `InsufficientLiquidity` when the draw exceeds what the pool can lend | `IPoolCore.InsufficientLiquidity` |
| ERRZ | Same refusal, V3 error: `ZeroAddress` for a zero underwriter | `StoredApprovalsUnderwriter.setUnderwriter` NatSpec |
| EVT | Same change, V3 event: the underwriter, registry or escrow emits its own event | `StoredApprovalsUnderwriter.InvoiceApproved`; `ProtocolRegistry` events; `IFeeEscrow.claimPoolRole` |
| ESC | Fee claims are permissionless and return 0 on an empty balance, paid to the payee settings name | `IFeeEscrow.claimPoolRole` NatSpec; ESC-3, ESC-6 |
| NORP | V3 has no redeem permissions; the V2.2 pool of the comparison allows every account | group 8 configuration paragraph |
| DPA | The vault holds an `IDepositPermissions` adapter around the permissions contract; the event names the adapter | group 8 configuration paragraph |
| TY | No V3 parameter: the pool-level target yield has no equivalent (the rate model prices each draw); V2.2 `gracePeriodDays` is read by no formula | `IInvoiceFactoringModule` NatSpec, "Pricing"; group 8 configuration |
| Q | The redemption queue is fixed at creation and has the V3 `IRedemptionQueue` interface; V2.2 `setRedemptionQueue` and the V2.2 queue views do not exist | `ITrancheVault.queue` ("Immutable"); `IRedemptionQueue` |
| REC | Reconciling a closed invoice returns without effect; V2.2 reverts | INV-18; NTC-17 |
| GHO | The facilitator exits with a one-call ERC-4626 `redeem`/`withdraw`; a V3 exit is a request then a claim, and the facilitator is not ported to V3 | EQV-10; `ITrancheVault` NatSpec ("There is no exit in one call") |

## Failing tests (86)

| File | Test | Code |
|---|---|---|
| TestActivePaidInvoicesCheck.t.sol | test_ProcessRedemptionQueue_WorkWhenNoPaidInvoices | Q |
| TestAdvancedBullaInvoiceFactoring.t.sol | testBullaInvoiceFactoringCapacityLimits | ERRL |
| TestBatchOperations.t.sol | test_approveInvoices_onlyUnderwriter | ERRR |
| TestBullaInvoiceFactoring.t.sol | testBullaInvoiceEarlyPaymentKickback | C3 |
| TestBullaInvoiceFactoring.t.sol | testCreateAndApproveBasicBullaInvoice | EVT |
| TestDepositAndRedemption.t.sol | testBalanceOfFundShouldBeZeroAfterAllFeeWithdrawals | EVT |
| TestDepositAndRedemption.t.sol | testInvestorRedeemsAllFunds | EVT |
| TestDepositAndRedemption.t.sol | testOnlyAuthorizedDepositorsCanRedeem | NORP |
| TestDepositAndRedemption.t.sol | testOnlyAuthorizedOwnersCanRedeem | ERRV |
| TestDepositAndRedemption.t.sol | testWhitelistDeposit | ERRV |
| TestErrorHandlingAndEdgeCases.t.sol | testChangingFeesDoesNotAffectActiveInvoices | C1 |
| TestErrorHandlingAndEdgeCases.t.sol | testOnlyUnderwriterCanApprove | ERRR |
| TestErrorHandlingAndEdgeCases.t.sol | testSetDepositPermissions | DPA |
| TestErrorHandlingAndEdgeCases.t.sol | testUnderwriterCantBeAddressZero | ERRZ |
| TestFees.t.sol | testSetAdminFees | ESC |
| TestFees.t.sol | testSetBullaDao | EVT |
| TestFees.t.sol | testSetProtocolFees | EVT |
| TestFees.t.sol | testSetTargetYield | TY |
| TestFundManagerFactoringIntegration.t.sol | testCapitalCall_TriggersFactoringCapability | ERRL |
| TestFundManagerFactoringIntegration.t.sol | testFundManager_RespectsFactoringPoolPermissions | ERRV |
| TestGhoBullaFacilitator.t.sol | testDepositAndRedeemEmitEvents | GHO |
| TestGhoBullaFacilitator.t.sol | testDepositAndRedeemRevertIfFacilitatorNotAllowedByPool | GHO |
| TestGhoBullaFacilitator.t.sol | testDepositRecyclesHeldGhoBeforeMinting | GHO |
| TestGhoBullaFacilitator.t.sol | testPartialRedeemWithYieldStaysFullyBackedAndHarvests | GHO |
| TestGhoBullaFacilitator.t.sol | testQueuedRedemptionSettlesAfterPayout | GHO |
| TestGhoBullaFacilitator.t.sol | testRedeemBurnsAllMintedGho | GHO |
| TestGhoBullaFacilitator.t.sol | testRedeemWithYieldSendsExcessToTreasury | GHO |
| TestGhoBullaFacilitator.t.sol | testSettleGhoByNonOwnerBurnsButDoesNotHarvest | GHO |
| TestGhoBullaFacilitator.t.sol | testSettleGhoDoesNothingWithoutYield | GHO |
| TestGhoBullaFacilitator.t.sol | testSettleGhoHarvestCappedByPoolLiquidity | GHO |
| TestGhoBullaFacilitator.t.sol | testSettleGhoHarvestsSurplusToTreasuryWithoutMinting | GHO |
| TestGhoBullaFacilitator.t.sol | testSettleGhoSkipsHarvestWhileRedemptionQueueIsNonEmpty | GHO |
| TestGhoBullaFacilitator.t.sol | testSettleGhoSweepsDonationsAboveLevelToTreasury | GHO |
| TestInsurance.t.sol | testInsurancePremiumReducesNetFunding | C1 |
| TestInsurance.t.sol | testOnlyInsurerCanWithdraw | ESC |
| TestInsurance.t.sol | testReconciliationKickbackExcludesInsurancePremium | C1 |
| TestInsurance.t.sol | testRecoveredImpairedInvoiceCanBeReconciledTwice | REC |
| TestInsurance.t.sol | testRevertWhenUpfrontBpsEqualsProtocolPlusInsurance | C1 |
| TestInsurance.t.sol | testRevertWhenUpfrontBpsLessThanProtocolPlusInsurance | C1 |
| TestInvoiceFundingAndPayment.t.sol | testCanChangeDepositAndRedeemPermissionsIndependently | NORP |
| TestInvoiceFundingAndPayment.t.sol | testDepositAndRedeemPermissionsAreDifferent | ERRV |
| TestInvoiceFundingAndPayment.t.sol | testDisperseKickbackAmount | C3 |
| TestInvoiceFundingAndPayment.t.sol | testKickbackGoesToCorrectReceiver | C3 |
| TestInvoiceFundingAndPayment.t.sol | testKickbackGoesToMsgSenderWhenReceiverIsZero | C3 |
| TestInvoiceFundingAndPayment.t.sol | testRedeemPermissionsDoNotAffectDeposit | NORP |
| TestInvoiceUnfactoring.t.sol | testPoolOwnerUnfactoringPaysKickbackToOriginalCreditor | C3 |
| TestKycGate.t.sol | testNonKycUserCannotDeposit | ERRV |
| TestMissingCoverage.t.sol | testSetRedemptionQueueEmitsEvent | Q |
| TestMissingCoverage.t.sol | testSetRedemptionQueueMultipleTimes | Q |
| TestMissingCoverage.t.sol | testSetRedemptionQueueOnlyOwner | Q |
| TestMissingCoverage.t.sol | testSetRedemptionQueueSuccess | Q |
| TestMissingCoverage.t.sol | testSetRedemptionQueueWithZeroAddressReverts | Q |
| TestOnlyOwner.t.sol | testSetAdminFeeBpsOnlyCalledByOwner | ERRR |
| TestOnlyOwner.t.sol | testSetApprovalDurationOnlyCalledByOwner | ERRR |
| TestOnlyOwner.t.sol | testSetBullaDaoAddressOnlyCalledByOwner | ERRR |
| TestOnlyOwner.t.sol | testSetDepositPermissionsOnlyCalledByOwner | ERRR |
| TestOnlyOwner.t.sol | testSetFactoringPermissionsOnlyCalledByOwner | ERRR |
| TestOnlyOwner.t.sol | testSetGracePeriodDaysEmitsEvent | TY |
| TestOnlyOwner.t.sol | testSetGracePeriodDaysOnlyCalledByOwner | TY |
| TestOnlyOwner.t.sol | testSetProtocolFeeBpsOnlyCalledByOwner | ERRR |
| TestOnlyOwner.t.sol | testSetRedeemPermissionsEmitsEvent | NORP |
| TestOnlyOwner.t.sol | testSetTargetYieldOnlyCalledByOwner | TY |
| TestOnlyOwner.t.sol | testSetUnderwriterOnlyCalledByOwner | ERRR |
| TestOnlyOwner.t.sol | testWithdrawAdminFeesOnlyCalledByOwner | ESC |
| TestPermissionsAndAccessControl.t.sol | testAragonDaoInteractionUnHappyPath | ERRV |
| TestPermissionsAndAccessControl.t.sol | testGnosisPermissionsUnHappyPath | ERRV |
| TestPrincipalAmountOverride.t.sol | testPrincipalAmountOverride_InsufficientFundsWithLargeOverride | ERRL |
| TestProtocolFeeMissingCases.t.sol | testConstructorProtocolFeeValidation | C1 |
| TestProtocolFeeMissingCases.t.sol | testDoubleWithdrawalAttempt | ESC |
| TestProtocolFeeMissingCases.t.sol | testInsufficientFundsForProtocolFeeCollection | ERRL |
| TestProtocolFeeMissingCases.t.sol | testProtocolFeeBalanceOverflowProtection | C1 |
| TestProtocolFeeMissingCases.t.sol | testProtocolFeeCalculationPrecisionWithVariousBasisPoints | C1 |
| TestProtocolFeeMissingCases.t.sol | testProtocolFeeRateChangeRollback | C1 |
| TestProtocolFeeMissingCases.t.sol | testProtocolFeeRoundingBehavior | C1 |
| TestProtocolFeeMissingCases.t.sol | testSetProtocolFeeBps_BoundaryConditions | C1 |
| TestProtocolFeeMissingCases.t.sol | testSetProtocolFeeBps_InvalidRateAboveMaximum | C1 |
| TestProtocolFeeMissingCases.t.sol | testSetProtocolFeeBps_MaximumValidRate | C1 |
| TestProtocolFeeMissingCases.t.sol | testWithdrawProtocolFeesUnauthorizedAccess | ESC |
| TestProtocolFeeMissingCases.t.sol | testWithdrawProtocolFeesWhenBalanceIsZero | ESC |
| TestTransferRestrictions.t.sol | testDepositToUnapprovedReceiverReverts | ERRV |
| TestTransferRestrictions.t.sol | testRemovedUserCannotTransfer | ERRV |
| TestTransferRestrictions.t.sol | testTransferFromToUnapprovedReverts | ERRV |
| TestTransferRestrictions.t.sol | testTransferFromUnapprovedSenderReverts | ERRV |
| TestTransferRestrictions.t.sol | testTransferToUnapprovedAddressReverts | ERRV |
| TestWithdraw.t.sol | testOnlyAuthorizedDepositorsCanWithdraw | NORP |
| TestWithdraw.t.sol | testOnlyAuthorizedOwnersCanWithdraw | ERRV |

## Files not compiled under V3

These files call the V2.2 pool (`bullaFactoring`) and the V2.2 `RedemptionQueue` directly,
not through the fixture, so `make test_v3` skips them (`V3_SKIP` in the Makefile). They test
the V2.2 queue, which V3 replaces with `NoticeFifoQueue` (`IRedemptionQueue`, tested in
`test/foundry/v3`). Code Q.

| File | Tests |
|---|---|
| TestQueueRoundingUnderflow.t.sol | 1 |
| TestRedemptionQueueOversizedRequest.t.sol | 2 |
| TestQueueIndexBug.t.sol | 1 |
| TestEmptyRedemptionGas.t.sol | 6 |
| TestRedemptionQueueStealing.t.sol | 3 |
| TestAutomaticRedemptionQueueProcessing.t.sol | 7 |
| TestRedemptionQueueLimit.t.sol | 8 |
| TestRedemptionQueueInsufficientFunds.t.sol | 7 |
| TestRedemptionQueueIntegration.t.sol | 15 |
