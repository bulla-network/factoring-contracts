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

    /// @notice False when the pool cannot fund invoice id 0, the first id a new BullaClaim issues.
    ///         `CommonSetup` then spends id 0 on a claim no test uses.
    function _canFundInvoiceIdZero() internal pure virtual returns (bool) {
        return true;
    }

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
