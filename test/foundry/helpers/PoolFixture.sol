// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IInvoiceProviderAdapterV2} from "contracts/interfaces/IInvoiceProviderAdapter.sol";
import {Permissions} from "contracts/Permissions.sol";
import {PoolTypes} from "./PoolTypes.sol";

/// @notice The seam between the Foundry suite and the pool under test (DEV-3247).
/// @dev Test files call these internal functions instead of a concrete pool contract, so the same test can run
///      against the V2.2 monolith (`V2Fixture`) and against a V3 pool (`V3Fixture`, DEV-3250).
///
///      Rules for an implementation:
///      - The functions are internal, so they run in the test contract and `vm.prank` / `vm.startPrank` /
///        `vm.expectRevert` / `vm.expectEmit` set by the test apply to the pool call the function makes.
///      - The address accessors make no external call, so they can be used as arguments after a `vm.prank`.
///      - Under V2.2 every other function makes exactly one external call, the one it replaces. A fixture that needs
///        several calls for one operation (V3 redemption is request -> settle -> claim) must carry a single-call
///        `vm.prank` across them itself (`vm.readCallers`).
abstract contract PoolFixture {
    /// @notice Everything a pool deployment takes. `CommonSetup._defaultPoolParams()` returns the suite's defaults.
    struct PoolParams {
        IERC20 asset;
        IInvoiceProviderAdapterV2 invoiceProviderAdapter;
        address underwriter;
        Permissions depositPermissions;
        Permissions redeemPermissions;
        Permissions factoringPermissions;
        address bullaDao;
        uint16 protocolFeeBps;
        uint16 adminFeeBps;
        string poolName;
        uint16 targetYieldBps;
        string tokenName;
        string tokenSymbol;
        address insurer;
        uint16 insuranceFeeBps;
        uint16 impairmentGrossGainBps;
        uint16 recoveryProfitRatioBps;
    }

    // ============ Deployment and addresses ============

    /// @notice Deploys a pool and makes it the pool under test. The caller of the deployment owns the pool.
    function _deployPool(PoolParams memory params) internal virtual;

    /// @notice Selector the credit module exposes as the BullaClaim paid callback.
    function _paidCallbackSelector() internal view virtual returns (bytes4);

    /// @notice Contract depositors deal with: the ERC-4626 vault, which is also the share token.
    function _vaultAddress() internal view virtual returns (address);

    /// @notice Contract that approves, funds and holds invoices: the spender of invoice NFT approvals, the creditor
    ///         of funded invoices and the target of the paid callback.
    function _creditModuleAddress() internal view virtual returns (address);

    /// @notice Contract that holds the pool's cash.
    function _custodyAddress() internal view virtual returns (address);

    /// @notice The pool's share token.
    function _shareToken() internal view virtual returns (IERC20Metadata);

    /// @notice Asset held by the pool, across every contract that holds it.
    function _poolAssetBalance() internal view virtual returns (uint256);

    /// @notice The caller lets the pool pull `amount` of the asset, for deposits and for unfactoring.
    function _approveAssetToPool(uint256 amount) internal virtual returns (bool);

    // ============ Vault: deposits and redemptions ============

    function _deposit(uint256 assets, address receiver) internal virtual returns (uint256 shares);
    function _mintShares(uint256 shares, address receiver) internal virtual returns (uint256 assets);
    function _redeem(uint256 shares, address receiver, address owner) internal virtual returns (uint256 assets);
    function _withdraw(uint256 assets, address receiver, address owner) internal virtual returns (uint256 shares);

    function _maxRedeem() internal view virtual returns (uint256);
    function _maxRedeem(address owner) internal view virtual returns (uint256);
    function _maxWithdraw(address owner) internal view virtual returns (uint256);
    function _previewDeposit(uint256 assets) internal view virtual returns (uint256);
    function _previewRedeem(uint256 shares) internal view virtual returns (uint256);
    function _previewWithdraw(uint256 assets) internal view virtual returns (uint256);
    function _convertToAssets(uint256 shares) internal view virtual returns (uint256);
    function _convertToShares(uint256 assets) internal view virtual returns (uint256);

    // ============ Pool accounting ============

    function _totalAssets() internal view virtual returns (uint256);
    function _pricePerShare() internal view virtual returns (uint256);
    function _capitalAccount() internal view virtual returns (uint256);
    function _accruedProfits() internal view virtual returns (uint256);
    function _paidInvoicesGain() internal view virtual returns (uint256);
    function _getFundInfo() internal view virtual returns (PoolTypes.FundInfo memory);

    // ============ Credit module: invoices ============

    function _approveInvoices(PoolTypes.ApproveInvoiceParams[] memory params) internal virtual;
    function _fundInvoices(PoolTypes.FundInvoiceParams[] memory params, address[] memory receiverAddresses)
        internal
        virtual
        returns (uint256[] memory fundedAmounts);
    function _unfactor(uint256 invoiceId) internal virtual;
    function _reconcile(uint256 invoiceId) internal virtual;

    function _previewUnfactor(uint256 invoiceId) internal view virtual returns (int256 totalRefundOrPaymentAmount);
    /// @dev Not `view`: a V3 fixture sets the rate model's quote and the protocol fee rate for the invoice first.
    function _calculateTargetFees(uint256 invoiceId, uint16 factorerUpfrontBps)
        internal
        virtual
        returns (
            uint256 fundedAmountGross,
            uint256 adminFee,
            uint256 targetInterest,
            uint256 targetSpreadAmount,
            uint256 protocolFee,
            uint256 insurancePremium,
            uint256 netFundedAmount
        );
    function _calculateKickbackAmount(uint256 invoiceId)
        internal
        view
        virtual
        returns (uint256 kickbackAmount, uint256 trueInterest, uint256 trueSpreadAmount, uint256 trueAdminFee);

    /// @dev Returns the fields of `PoolTypes.InvoiceApproval` in declaration order.
    function _approvedInvoices(uint256 invoiceId)
        internal
        view
        virtual
        returns (
            bool approved,
            address creditor,
            uint256 validUntil,
            uint256 invoiceDueDate,
            uint256 impairmentDate,
            uint256 fundedTimestamp,
            uint256 fundedAmountGross,
            uint256 fundedAmountNet,
            uint256 initialInvoiceValue,
            uint256 initialPaidAmount,
            uint256 protocolFeeAndInsurancePremium,
            address receiverAddress,
            PoolTypes.FeeParams memory feeParams,
            uint256 perSecondInterestRateRay
        );
    function _originalCreditor(uint256 invoiceId) internal view virtual returns (address);
    function _getActiveInvoices() internal view virtual returns (uint256[] memory);
    function _getActiveInvoicesCount() internal view virtual returns (uint256);
    function _activeInvoicesVersion() internal view virtual returns (uint256);
    function _viewPoolStatus(uint256 offset, uint256 limit)
        internal
        view
        virtual
        returns (uint256[] memory impairedInvoiceIds, bool hasMore);

    // ============ Fees ============

    function _protocolFeeBalance() internal view virtual returns (uint256);
    function _adminFeeBalance() internal view virtual returns (uint256);
    function _protocolFeeBps() internal view virtual returns (uint16);
    function _adminFeeBps() internal view virtual returns (uint16);
    function _withdrawProtocolFees() internal virtual;
    function _withdrawAdminFeesAndSpreadGains() internal virtual;

    // ============ Configuration ============

    function _poolOwner() internal view virtual returns (address);
    function _poolUnderwriter() internal view virtual returns (address);
    function _targetYieldBps() internal view virtual returns (uint16);
    function _approvalDuration() internal view virtual returns (uint256);
    function _gracePeriodDays() internal view virtual returns (uint256);
    function _invoiceProviderAdapter() internal view virtual returns (IInvoiceProviderAdapterV2);
    function _redeemPermissions() internal view virtual returns (Permissions);

    function _setProtocolFeeBps(uint16 newProtocolFeeBps) internal virtual;
    function _setAdminFeeBps(uint16 newAdminFeeBps) internal virtual;
    function _setBullaDaoAddress(address newBullaDao) internal virtual;
    function _setUnderwriter(address newUnderwriter) internal virtual;
    function _setTargetYield(uint16 newTargetYieldBps) internal virtual;
    function _setApprovalDuration(uint256 duration) internal virtual;
    function _setGracePeriodDays(uint256 days_) internal virtual;
    function _setDepositPermissions(address newDepositPermissions) internal virtual;
    function _setRedeemPermissions(address newRedeemPermissions) internal virtual;
    function _setFactoringPermissions(address newFactoringPermissions) internal virtual;

    // ============ Redemption queue ============
    // V2.2 `RedemptionQueue`, V3 `NoticeFifoQueue`. A test that calls the V2.2 queue's own functions casts
    // `_redemptionQueue()` to the V2.2 `IRedemptionQueue` and is V2.2-specific at that point.

    /// @notice The pool's redemption queue.
    function _redemptionQueue() internal view virtual returns (address);
    /// @notice True when no exit waits in the queue.
    function _isRedemptionQueueEmpty() internal view virtual returns (bool);
    /// @notice Pays queued exits from the liquidity the pool has.
    function _processRedemptionQueue() internal virtual;
    function _setRedemptionQueue(address newRedemptionQueue) internal virtual;

    // ============ V2.2 only: insurance and insurer-driven impairment ============
    // Dropped in V3 in favour of the loss waterfall. A test that calls these is V2.2-specific at that point.

    function _insurer() internal view virtual returns (address);
    function _insuranceBalance() internal view virtual returns (uint256);
    function _insuranceFeeBps() internal view virtual returns (uint16);
    function _impairmentGrossGainBps() internal view virtual returns (uint16);
    function _recoveryProfitRatioBps() internal view virtual returns (uint16);
    function _impairmentLosses() internal view virtual returns (uint256);
    function _impairedInvoices(uint256 index) internal view virtual returns (uint256 invoiceId);
    function _impairmentInfo(uint256 invoiceId)
        internal
        view
        virtual
        returns (bool isImpaired, uint256 purchasePrice, uint256 paidAmountAtImpairment, uint256 principalLoss);
    function _previewImpair(uint256 invoiceId)
        internal
        view
        virtual
        returns (
            uint256 outstandingBalance,
            uint256 impairmentGrossGain,
            uint256 adminFeeOwed,
            uint256 outOfPocketCost,
            uint256 currentPaidAmount,
            uint256 spreadOwed
        );
    function _impairInvoice(uint256 invoiceId) internal virtual;
    function _setInsurer(address newInsurer) internal virtual;
    function _setInsuranceParams(uint16 insuranceFeeBps, uint16 impairmentGrossGainBps, uint16 recoveryProfitRatioBps)
        internal
        virtual;
    function _withdrawInsuranceBalance() internal virtual;

    // ============ Where V3 differs from V2.2 on purpose ============
    // The suite runs unchanged against both pools, so every intended difference is stated here, in one of two forms:
    //
    // - An expectation each pool words in its own way. The test calls `_expect...` where it called `vm.expectRevert`
    //   or `vm.expectEmit`, and each fixture expects its own pool's error or event. The behaviour tested is the same.
    // - `v2Only(reason)` on a test of something V3 does not do. V2.2 runs the test; V3 skips it and reports the reason
    //   (`_v2OnlyReason`). `make test_v3_check` runs the skipped tests too and fails when one of them passes on V3.
    //
    // A carried test that fails on V3 and is in neither form is a bug in V3 or in `V3Fixture`: there is no list of
    // accepted failures.
    //
    // Test files in `test/foundry/v2` are outside this seam: they call the V2.2 pool and its queue directly, to test
    // those contracts, and are not built for V3.
    //
    // The `_expect...` functions make no external call, so a single-call `vm.prank` set before them still applies to
    // the pool call that follows.

    /// @notice Why a carried test applies to V2.2 only.
    enum V2Only {
        /// The V3 protocol fee is an annual rate, at most 10% a year (`ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS`),
        /// read from the registry. The test needs the flat V2.2 fee to the wei, or a fee above the V3 cap.
        /// Group 8 condition 1; INV-23.
        ProtocolFeeIsAnAnnualRate,
        /// V3 books the kickback on the module for the creditor to claim. V2.2 pays it at reconciliation or
        /// unfactoring, and the test checks that payment. Group 8 condition 3; INV-18.
        KickbackIsOwedNotPaid,
        /// Anyone can start a V3 fee claim; the payee the settings name is paid. The test checks the V2.2 caller
        /// restriction. `IFeeEscrow.claimPoolRole`; ESC-6.
        FeeClaimsAreOpenToAnyCaller,
        /// V3 has no redeem permissions: an exit needs none. Group 8 configuration; ACL-3.
        NoRedeemPermissions,
        /// V3 has no pool-level target yield (the rate model prices each draw) and no `gracePeriodDays` setting.
        /// `IInvoiceFactoringModule`, "Pricing"; group 8 configuration.
        NoPoolTargetYieldOrGracePeriodDays,
        /// A V3 vault's redemption queue is fixed at creation and has the V3 `IRedemptionQueue` interface.
        /// `ITrancheVault.queue`.
        QueueIsFixedAtCreation,
        /// The GHO facilitator exits with a one-call ERC-4626 `redeem`. A V3 exit is a request, then a claim, and
        /// the facilitator is not ported to V3 yet (DEV-3275). EQV-10; `ITrancheVault`.
        GhoFacilitatorNotPorted
    }

    /// @notice Marks a test that applies to V2.2 only. See the section comment above.
    modifier v2Only(V2Only reason) virtual;

    /// @notice The text V3 reports when it skips a `v2Only` test.
    function _v2OnlyReason(V2Only reason) internal pure returns (string memory) {
        if (reason == V2Only.ProtocolFeeIsAnAnnualRate) {
            return "V2.2 only: the V3 protocol fee is an annual rate capped at 10% a year (group 8 condition 1)";
        }
        if (reason == V2Only.KickbackIsOwedNotPaid) {
            return "V2.2 only: V3 books the kickback on the module, it does not pay it (group 8 condition 3)";
        }
        if (reason == V2Only.FeeClaimsAreOpenToAnyCaller) {
            return "V2.2 only: anyone can start a V3 fee claim, the payee is paid (ESC-6)";
        }
        if (reason == V2Only.NoRedeemPermissions) return "V2.2 only: V3 has no redeem permissions (ACL-3)";
        if (reason == V2Only.NoPoolTargetYieldOrGracePeriodDays) {
            return "V2.2 only: V3 has no pool-level target yield and no gracePeriodDays setting";
        }
        if (reason == V2Only.QueueIsFixedAtCreation) {
            return "V2.2 only: a V3 vault's redemption queue is fixed at creation (ITrancheVault.queue)";
        }
        return "V2.2 only: the GHO facilitator is not ported to V3 (EQV-10, DEV-3275)";
    }

    // ---- Refusals: the same call is refused, each pool has its own error ----

    /// @notice The next call is a deposit refused because `refused` (the caller or the receiver) has no deposit
    ///         permission.
    /// @dev V2.2: `UnauthorizedDeposit(refused)`. V3: `ComplianceRejected(receiver, DEPOSIT, reason, version)`, which
    ///      names the receiver whichever of the two was refused (`ITrancheVault.ComplianceRejected`).
    function _expectRevertUnauthorizedDeposit(address refused, address receiver) internal virtual;

    /// @notice The next call is a share transfer refused because the sender `account` may not hold shares.
    /// @dev V2.2: `UnauthorizedTransfer(account)`. V3: `ComplianceRejected(account, TRANSFER_FROM, reason, version)`.
    function _expectRevertUnauthorizedSender(address account) internal virtual;

    /// @notice The next call is a share transfer refused because the recipient `account` may not hold shares.
    /// @dev V2.2: `UnauthorizedTransfer(account)`. V3: `ComplianceRejected(account, TRANSFER_TO, reason, version)`.
    function _expectRevertUnauthorizedRecipient(address account) internal virtual;

    /// @notice The next call is refused because `caller` is not the underwriter.
    /// @dev V2.2: `CallerNotUnderwriter()`. V3: `Unauthorized(caller, "UNDERWRITER")` (`IV3Errors.Unauthorized`).
    function _expectRevertNotUnderwriter(address caller) internal virtual;

    /// @notice The next call is refused because `caller` is not the pool owner.
    /// @dev V2.2: OpenZeppelin `OwnableUnauthorizedAccount(caller)`. V3: `Unauthorized(caller, "OWNER")`.
    function _expectRevertNotOwner(address caller) internal virtual;

    /// @notice The next call is refused because `caller` is not the Bulla DAO.
    /// @dev V2.2: `CallerNotBullaDao()`. V3: `Unauthorized(caller, "BULLA_DAO")`.
    function _expectRevertNotBullaDao(address caller) internal virtual;

    /// @notice The next call is a funding refused because it needs `required` and the pool can lend `available`.
    /// @dev V2.2: `InsufficientFunds(available, required)`. V3: `InsufficientLiquidity(required, available, 0)`, the
    ///      0 being the queue's next maturity day with no exit queued (`IPoolCore.InsufficientLiquidity`).
    function _expectRevertInsufficientFunds(uint256 available, uint256 required) internal virtual;

    /// @notice The next call sets the zero address as underwriter and is refused.
    /// @dev V2.2: `InvalidAddress()`. V3: `ZeroAddress()` (`IV3Errors.ZeroAddress`).
    function _expectRevertZeroUnderwriter() internal virtual;

    // ---- Calls V2.2 refuses and V3 completes without effect ----

    /// @notice The next call withdraws a fee balance that is empty.
    /// @dev V2.2 reverts `NoFeesToWithdraw()`. V3 expects nothing: a claim on an empty balance pays 0 and returns
    ///      (`IFeeEscrow.claimPoolRole`; ESC-3).
    function _expectRevertNoFeesToWithdraw() internal virtual;

    /// @notice The next call reconciles an invoice that is already closed.
    /// @dev V2.2 reverts. V3 expects nothing: the call returns without effect (INV-18; NTC-17).
    function _expectRevertReconcileOfClosedInvoice() internal virtual;

    // ---- Events: the same change, each pool has its own event ----

    /// @notice The next call approves `invoiceId` until `validUntil`.
    /// @dev V2.2: `InvoiceApproved(invoiceId, validUntil, feeParams)` from the pool. V3:
    ///      `InvoiceApproved(invoiceId, validUntil, upfrontBps, spreadBps, initialInvoiceValue)` from the
    ///      stored-approvals underwriter, which stores no rate and no fee rates (the rate model and the registry
    ///      price the draw at funding). `initialInvoiceValue` is read by V3 only.
    function _expectEmitInvoiceApproved(
        uint256 invoiceId,
        uint256 validUntil,
        PoolTypes.FeeParams memory feeParams,
        uint256 initialInvoiceValue
    ) internal virtual;

    /// @notice The next call pays `amount` of protocol fees to `recipient`.
    /// @dev V2.2: `ProtocolFeesWithdrawn(recipient, amount)`. V3: the escrow's
    ///      `PoolRoleClaimed(Payees.PROTOCOL_FEE, recipient, amount)`.
    function _expectEmitProtocolFeesWithdrawn(address recipient, uint256 amount) internal virtual;

    /// @notice The next call changes who receives protocol fees from `oldAddress` to `newAddress`.
    /// @dev V2.2: `BullaDaoAddressChanged(oldAddress, newAddress)`. V3: the registry's
    ///      `ProtocolFeeRecipientSet(newAddress)`; the DAO itself is fixed at the registry's creation.
    function _expectEmitBullaDaoAddressChanged(address oldAddress, address newAddress) internal virtual;

    /// @notice The next call changes the protocol fee from `oldBps` to `newBps`.
    /// @dev V2.2: `ProtocolFeeBpsChanged(oldBps, newBps)`. V3: the registry's `ProtocolFeeAprSet(newBps)`.
    function _expectEmitProtocolFeeBpsChanged(uint16 oldBps, uint16 newBps) internal virtual;

    /// @notice The next call is `_setDepositPermissions(newPermissions)`.
    /// @dev V2.2: `DepositPermissionsChanged(newPermissions)`. V3: the same event from the vault, naming the
    ///      `PermissionsDepositAdapter` the fixture puts in front of `newPermissions` (group 8 configuration).
    function _expectEmitDepositPermissionsChanged(address newPermissions) internal virtual;

    // ============ Single-invoice conveniences over the batch calls ============

    function _approveInvoice(
        uint256 invoiceId,
        uint16 targetYieldBps,
        uint16 spreadBps,
        uint16 upfrontBps,
        uint256 initialInvoiceValueOverride
    ) internal {
        PoolTypes.ApproveInvoiceParams[] memory params = new PoolTypes.ApproveInvoiceParams[](1);
        params[0] = PoolTypes.ApproveInvoiceParams({
            invoiceId: invoiceId,
            targetYieldBps: targetYieldBps,
            spreadBps: spreadBps,
            upfrontBps: upfrontBps,
            initialInvoiceValueOverride: initialInvoiceValueOverride
        });
        _approveInvoices(params);
    }

    function _fundInvoice(uint256 invoiceId, uint16 factorerUpfrontBps, address receiverAddress)
        internal
        returns (uint256)
    {
        PoolTypes.FundInvoiceParams[] memory params = new PoolTypes.FundInvoiceParams[](1);
        address[] memory receivers = new address[](1);
        receivers[0] = receiverAddress;
        params[0] = PoolTypes.FundInvoiceParams({
            invoiceId: invoiceId,
            factorerUpfrontBps: factorerUpfrontBps,
            receiverAddressIndex: 0
        });
        uint256[] memory amounts = _fundInvoices(params, receivers);
        return amounts[0];
    }

    function _fundInvoiceExpectRevert(uint256 invoiceId, uint16 factorerUpfrontBps, address receiverAddress) internal {
        PoolTypes.FundInvoiceParams[] memory params = new PoolTypes.FundInvoiceParams[](1);
        address[] memory receivers = new address[](1);
        receivers[0] = receiverAddress;
        params[0] = PoolTypes.FundInvoiceParams({
            invoiceId: invoiceId,
            factorerUpfrontBps: factorerUpfrontBps,
            receiverAddressIndex: 0
        });
        _fundInvoices(params, receivers);
    }
}
