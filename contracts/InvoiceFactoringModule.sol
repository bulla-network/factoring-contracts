// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import "./interfaces/IInvoiceProviderAdapter.sol";
import {IInvoiceProviderAdapterV3} from "./interfaces/IInvoiceProviderAdapterV3.sol";
import {IInvoiceFactoringModule} from "./interfaces/IInvoiceFactoringModule.sol";
import {ICreditModule} from "./interfaces/ICreditModule.sol";
import {IUnderwriterModule} from "./interfaces/IUnderwriterModule.sol";
import {IPoolCore} from "./interfaces/IPoolCore.sol";
import {IPoolSettings} from "./interfaces/IPoolSettings.sol";
import {IFeeEscrow, Payees} from "./interfaces/IFeeEscrow.sol";
import {IProtocolRegistry, ProtocolLimits} from "./interfaces/IProtocolRegistry.sol";
import {IRateModel} from "./interfaces/IRateModel.sol";
import {PoolRoles} from "./interfaces/IV3Errors.sol";
import '@openzeppelin/contracts/token/ERC721/IERC721.sol';
import "./libraries/FeeCalculations.sol";
import "./libraries/ApprovalPacking.sol";
import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

/// @title Invoice Factoring Module
/// @author @solidoracle
/// @notice The invoice logic of the V2.2 Bulla Factoring Fund, as a V3 credit module: it funds invoices
///         with capital drawn from the pool's PoolCore and returns it there. The spec is
///         `IInvoiceFactoringModule` and docs/v3/invariants.md, group INV.
/// @dev An EIP-1167 clone: the implementation cannot be initialized, a clone initializes once.
contract InvoiceFactoringModule is IInvoiceFactoringModule, Initializable, ReentrancyGuard {
    using Math for uint256;
    using SafeERC20 for IERC20;
    using EnumerableSet for EnumerableSet.UintSet;

    /// @inheritdoc IInvoiceFactoringModule
    uint16 public adminFeeBps;
    /// @notice Address of the underlying asset token (e.g., USDC): the pool asset. Immutable.
    IERC20 public assetAddress;
    /// @notice Address of the invoice provider contract adapter. Immutable.
    IInvoiceProviderAdapterV3 public invoiceProviderAdapter;
    /// @inheritdoc IInvoiceFactoringModule
    address public underwriterModule;
    /// Mapping from invoice ID to original creditor's address
    mapping(uint256 => address) public originalCreditors;

    /// Mapping from invoice ID to invoice approval details
    mapping(uint256 => InvoiceApproval) public approvedInvoices;

    /// Set to hold the IDs of all active invoices (O(1) add/remove/contains)
    EnumerableSet.UintSet private _activeInvoices;

    /// @notice Monotonic version of `_activeInvoices`, bumped on every add and remove.
    uint256 public activeInvoicesVersion;

    // ============ Aggregate State Tracking Variables ============
    /// @notice Total per-second interest rate across all active invoices in RAY units (sum of all perSecondInterestRate values)
    /// @dev RAY = 1e27 for high-precision per-second interest accrual (Aave V3 style)
    uint256 private totalPerSecondInterestRateRay = 0;

    /// @notice Timestamp when accrued profits were last checkpointed
    uint256 private lastCheckpointTimestamp;

    /// @notice Accrued profits at the last checkpoint in RAY units (1e27)
    /// @dev Stored in RAY for precision, converted to token decimals when accessed via accruedProfits()
    uint256 private accruedProfitsAtCheckpointRay = 0;

    /// @notice Total capital at risk plus withheld fees (sum of fundedAmountGross for all active invoices, where fundedAmountGross includes protocol fee)
    /// @dev What the module drew from PoolCore and has not returned: `drawnCapital()`.
    uint256 private capitalAtRiskPlusWithheldFees = 0;

    /// @inheritdoc IInvoiceFactoringModule
    /// @dev The protocol fee and the insurance premium are not part of it: they leave for the fee
    ///      escrow at funding.
    uint256 public withheldFees = 0;

    // ============ Insurance State Variables ============
    /// @inheritdoc IInvoiceFactoringModule
    uint16 public insuranceFeeBps;
    /// @inheritdoc IInvoiceFactoringModule
    uint16 public impairmentGrossGainBps;
    /// @inheritdoc IInvoiceFactoringModule
    uint16 public recoveryProfitRatioBps;
    mapping(uint256 => ImpairmentInfo) public impairmentInfo;
    uint256[] public impairedInvoices;

    // ============ V3 State Variables ============
    /// @inheritdoc ICreditModule
    address public poolCore;
    /// @notice The pool's settings contract (`IPoolCore.settings()`). Immutable.
    IPoolSettings public settings;
    /// @notice The pool's fee escrow (`IPoolCore.feeEscrow()`). Immutable.
    address public feeEscrow;
    /// @notice The protocol registry (`IPoolCore.registry()`). Immutable.
    IProtocolRegistry public registry;
    uint16 private minRateBps;
    uint16 private maxRateBps;

    /// @inheritdoc IInvoiceFactoringModule
    mapping(uint256 => InvoiceStatus) public invoiceStatus;
    /// @inheritdoc IInvoiceFactoringModule
    uint256 public deployedCapital;
    /// @inheritdoc IInvoiceFactoringModule
    mapping(address => uint256) public kickbackBalance;
    /// @inheritdoc IInvoiceFactoringModule
    uint256 public totalKickbacksOwed;
    /// @inheritdoc IInvoiceFactoringModule
    mapping(uint256 => uint256) public adminFeeShortfall;
    /// @inheritdoc IInvoiceFactoringModule
    mapping(uint256 => uint256) public recoveryApplied;
    /// @inheritdoc IInvoiceFactoringModule
    mapping(uint256 => uint256) public returnedPrincipal;
    /// @dev `adminFeeShortfall` as recorded at the impairment, so that the recovery order can be
    ///      evaluated on the whole recovery to date (invariant INV-26).
    mapping(uint256 => uint256) private adminFeeShortfallAtImpairment;

    modifier onlyOwner() {
        if (msg.sender != settings.owner()) revert Unauthorized(msg.sender, PoolRoles.OWNER);
        _;
    }

    constructor() {
        _disableInitializers();
    }

    /// @notice Initializes a clone.
    /// @param poolCore_ The PoolCore the module lends from; the asset, settings, fee escrow and
    ///        registry are read from it once, here (they never change, ACL-12).
    /// @param invoiceProviderAdapter_ The invoice provider adapter.
    /// @param underwriterModule_ The underwriter module; it must serve this module (INV-29).
    /// @param minRateBps_ Lower bound of the rate model's quote (`rateBounds`).
    /// @param maxRateBps_ Upper bound of the rate model's quote (`rateBounds`).
    function initialize(
        address poolCore_,
        IInvoiceProviderAdapterV3 invoiceProviderAdapter_,
        address underwriterModule_,
        uint16 minRateBps_,
        uint16 maxRateBps_,
        uint16 _adminFeeBps,
        uint16 _insuranceFeeBps,
        uint16 _impairmentGrossGainBps,
        uint16 _recoveryProfitRatioBps
    ) external initializer {
        if (poolCore_ == address(0) || address(invoiceProviderAdapter_) == address(0)) revert ZeroAddress();
        if (minRateBps_ > maxRateBps_) revert ParameterOutOfBounds("minRateBps", minRateBps_, 0, maxRateBps_);
        if (_adminFeeBps > 10000) revert InvalidPercentage();

        poolCore = poolCore_;
        assetAddress = IERC20(IPoolCore(poolCore_).asset());
        settings = IPoolSettings(IPoolCore(poolCore_).settings());
        feeEscrow = IPoolCore(poolCore_).feeEscrow();
        registry = IProtocolRegistry(IPoolCore(poolCore_).registry());
        invoiceProviderAdapter = invoiceProviderAdapter_;
        minRateBps = minRateBps_;
        maxRateBps = maxRateBps_;
        adminFeeBps = _adminFeeBps;
        _setInsuranceParams(_insuranceFeeBps, _impairmentGrossGainBps, _recoveryProfitRatioBps);
        _setUnderwriterModule(underwriterModule_);

        // The one standing allowance: PoolCore pulls what returnCapital and recoverLoss return.
        assetAddress.forceApprove(poolCore_, type(uint256).max);

        // Initialize aggregate state tracking
        lastCheckpointTimestamp = block.timestamp;
    }

    /// @notice Checkpoints the aggregate accrued profits state
    /// @dev Updates accruedProfitsAtCheckpointRay based on time passed and current totalPerSecondInterestRateRay
    /// @dev This should be called before any operation that modifies totalPerSecondInterestRateRay
    function _checkpointAccruedProfits() internal {
        if (block.timestamp > lastCheckpointTimestamp) {
            uint256 secondsSinceCheckpoint = block.timestamp - lastCheckpointTimestamp;

            // Accumulate interest in RAY units (no conversion yet - stays in RAY for precision)
            // perSecondRateRay * seconds = accumulated interest in RAY
            accruedProfitsAtCheckpointRay += totalPerSecondInterestRateRay * secondsSinceCheckpoint;

            // Update checkpoint timestamp
            lastCheckpointTimestamp = block.timestamp;
        }
    }

    /// @notice Calculates the kickback amount for a given funded amount allowing early payment
    /// @param invoiceId The ID of the invoice for which to calculate the kickback amount
    /// @return kickbackAmount The calculated kickback amount
    /// @return trueInterest The true interest amount
    /// @return trueSpreadAmount The true spread amount
    /// @return trueAdminFee The true admin fee amount
    function calculateKickbackAmount(uint256 invoiceId) external view returns (uint256 kickbackAmount, uint256 trueInterest, uint256 trueSpreadAmount, uint256 trueAdminFee) {
        IInvoiceProviderAdapterV2.Invoice memory invoice = _getInvoiceDetails(invoiceId);
        IInvoiceFactoringModule.InvoiceApproval memory approval = approvedInvoices[invoiceId];
        return FeeCalculations.calculateKickbackAmount(approval, invoice);
    }

    /// @notice Calculates the accrued profits of active invoices
    /// @dev This function uses accrued profits at last checkpoint + pending seconds since checkpoint * total per-second interest rate (all in RAY)
    /// @return The accrued profits in token decimals (converted from RAY)
    function accruedProfits() public view returns (uint256) {
        // Calculate seconds since last checkpoint
        uint256 secondsSinceCheckpoint = block.timestamp - lastCheckpointTimestamp;

        // O(1) calculation: checkpoint value (RAY) + accumulated interest since checkpoint (RAY)
        uint256 totalAccruedProfitsRay = accruedProfitsAtCheckpointRay + (totalPerSecondInterestRateRay * secondsSinceCheckpoint);

        // Convert from RAY to token decimals
        return totalAccruedProfitsRay / FeeCalculations.RAY;
    }

    /// @notice Registers the reconcile callback with the invoice provider
    /// @param invoiceId The ID of the invoice to register callback for
    function _registerInvoiceCallback(uint256 invoiceId) internal {
        (address target, bytes4 selector) = invoiceProviderAdapter.getSetPaidInvoiceTarget(invoiceId);
        (bool success, ) = target.call(abi.encodeWithSelector(selector, invoiceId, address(this), this.reconcileSingleInvoice.selector));
        if (!success) revert InvoiceSetPaidCallbackFailed();
    }

    /// @inheritdoc IInvoiceFactoringModule
    /// @dev No checks needed for the creditor, as transferFrom will revert unless it gets executed by the nft owner (i.e. claim creditor)
    function fundInvoices(FundInvoiceParams[] calldata params, address[] calldata receiverAddresses) external nonReentrant returns(uint256[] memory fundedAmounts) {
        _checkpointAccruedProfits();

        fundedAmounts = new uint256[](params.length);
        uint256[] memory receiverAmounts = new uint256[](receiverAddresses.length);

        // Accumulate per-invoice results
        uint256[7] memory totals; // [protocolFee, insurancePremium, fundedGross, withheldFees, perSecondRate, fundedNet, latestDueDate]

        for (uint256 i = 0; i < params.length; i++) {
            uint256 receiverIdx = params[i].receiverAddressIndex;
            (
                uint256 fundedAmountGross,
                uint256 fundedAmountNet,
                uint256 pFee,
                uint256 iPremium,
                uint256 perSecondRate,
                uint256 dueDate
            ) = _fundInvoice(params[i], receiverAddresses);

            fundedAmounts[i] = fundedAmountNet;
            totals[0] += pFee;
            totals[1] += iPremium;
            totals[2] += fundedAmountGross;
            totals[3] += fundedAmountGross - fundedAmountNet - pFee - iPremium;
            totals[4] += perSecondRate;
            totals[5] += fundedAmountNet;
            if (dueDate > totals[6]) totals[6] = dueDate;
            receiverAmounts[receiverIdx] += fundedAmountNet;
        }

        // Batch state updates (single SSTORE per variable)
        capitalAtRiskPlusWithheldFees += totals[2];
        withheldFees += totals[3];
        deployedCapital += totals[5];
        totalPerSecondInterestRateRay += totals[4];

        // One draw for the entire batch: PoolCore's liquidity and Junior cover checks replace the
        // V2.2 queue freeze and totalAssets check (INV-13).
        if (totals[2] > 0) IPoolCore(poolCore).drawCapital(totals[2], totals[6]);

        // The protocol fee and the premium leave for the fee escrow in this call.
        _creditFeeEscrow(Payees.PROTOCOL_FEE, totals[0], Payees.INSURER, totals[1]);

        // Batch transfers by receiver (address(0) slots go to msg.sender)
        uint256 msgSenderTotal = 0;
        for (uint256 i = 0; i < receiverAddresses.length; i++) {
            if (receiverAmounts[i] > 0) {
                if (receiverAddresses[i] == address(0)) {
                    msgSenderTotal += receiverAmounts[i];
                } else {
                    _payWithKickbacks(receiverAddresses[i], receiverAmounts[i]);
                }
            }
        }
        if (msgSenderTotal > 0) {
            _payWithKickbacks(msg.sender, msgSenderTotal);
        }
        return fundedAmounts;
    }

    /// @notice Internal function to process a single invoice within a batch — validates, asks the
    ///         underwriter module, prices, updates per-invoice storage, transfers NFT, but does NOT
    ///         transfer funds or update aggregate state.
    /// @return fundedAmountGross, fundedAmountNet, protocolFee, insurancePremium, perSecondInterestRateRay, dueDate
    function _fundInvoice(
        FundInvoiceParams calldata params,
        address[] calldata receiverAddresses
    ) internal returns (uint256, uint256, uint256, uint256, uint256, uint256) {
        if (invoiceStatus[params.invoiceId] != InvoiceStatus.NONE) revert InvoiceAlreadyFunded();
        if (params.receiverAddressIndex >= receiverAddresses.length) revert InvalidReceiverAddressIndex();
        address actualReceiver = receiverAddresses[params.receiverAddressIndex] == address(0) ? msg.sender : receiverAddresses[params.receiverAddressIndex];

        invoiceProviderAdapter.initializeInvoice(params.invoiceId);
        IInvoiceProviderAdapterV3.Invoice memory invoiceV3 = invoiceProviderAdapter.getInvoiceDetails(params.invoiceId);
        // The module's own checks on the invoice, made here and nowhere else (INV-14).
        _revertIfRefused(_invoiceRefusal(invoiceV3));
        IInvoiceProviderAdapterV2.Invoice memory invoicesDetails = _toV2Invoice(invoiceV3);

        // The underwriter module decides whether the invoice is funded and on what terms (INV-28).
        IUnderwriterModule.Terms memory terms = IUnderwriterModule(underwriterModule).underwrite(
            IUnderwriterModule.Request({
                invoiceId: params.invoiceId,
                factorer: msg.sender,
                receiver: actualReceiver,
                factorerUpfrontBps: params.factorerUpfrontBps,
                invoice: invoiceV3
            }),
            params.underwriterData
        );
        _revertIfRefused(_termsRefusal(params.factorerUpfrontBps, terms));

        IInvoiceFactoringModule.InvoiceApproval memory approval = _approvalAtFunding(terms, invoicesDetails, params.factorerUpfrontBps);

        uint256 protocolFee = _protocolFee(approval.initialInvoiceValue, approval.invoiceDueDate);
        (uint256 fundedAmountGross, uint256 fundedAmountNet, uint256 insurancePremium) = _targetAmounts(approval, invoicesDetails, params.factorerUpfrontBps, protocolFee);

        // Revert when protocol + insurance fees alone consume the entire funded amount.
        // These fees are credited to the fee escrow at funding, but can only be backed by
        // fundedAmountGross - fundedAmountNet.
        if (protocolFee + insurancePremium >= fundedAmountGross) revert FeesExceedFundedAmount();

        // Update per-invoice approval struct
        approval.fundedAmountGross = fundedAmountGross;
        approval.fundedAmountNet = fundedAmountNet;
        approval.feeParams.upfrontBps = params.factorerUpfrontBps;
        approval.protocolFeeAndInsurancePremium = ApprovalPacking.packFees(protocolFee, insurancePremium);
        approval.receiverAddress = actualReceiver;
        approvedInvoices[params.invoiceId] = approval;
        invoiceStatus[params.invoiceId] = InvoiceStatus.ACTIVE;

        // Per-invoice operations: NFT transfer, tracking, callback
        IERC721(invoiceProviderAdapter.getInvoiceContractAddress(params.invoiceId)).transferFrom(msg.sender, address(this), params.invoiceId);
        originalCreditors[params.invoiceId] = msg.sender;
        _activeInvoices.add(params.invoiceId);
        unchecked { ++activeInvoicesVersion; }
        _registerInvoiceCallback(params.invoiceId);

        emit InvoiceUnderwritten(params.invoiceId, underwriterModule, approval.feeParams.targetYieldBps, terms.spreadBps, terms.upfrontBps, approval.initialInvoiceValue);
        emit InvoiceFunded(params.invoiceId, fundedAmountNet, msg.sender, approval.invoiceDueDate, params.factorerUpfrontBps, protocolFee, actualReceiver);

        return (fundedAmountGross, fundedAmountNet, protocolFee, insurancePremium, approval.perSecondInterestRateRay, approval.invoiceDueDate);
    }

    /// @notice The invoice's record as it is written at funding, before the amounts: what V2.2
    ///         `_approveInvoice` wrote, from the underwriter module's terms and the rate model's quote.
    function _approvalAtFunding(
        IUnderwriterModule.Terms memory terms,
        IInvoiceProviderAdapterV2.Invoice memory invoiceSnapshot,
        uint16 factorerUpfrontBps
    ) internal view returns (IInvoiceFactoringModule.InvoiceApproval memory) {
        uint256 _initialInvoiceValue = terms.initialInvoiceValueOverride != 0 ? terms.initialInvoiceValueOverride : invoiceSnapshot.invoiceAmount - invoiceSnapshot.paidAmount;
        uint16 targetYieldBps = _quoteRate(Math.mulDiv(_initialInvoiceValue, factorerUpfrontBps, 10000), invoiceSnapshot.dueDate);

        FeeParams memory feeParams = FeeParams({
            targetYieldBps: targetYieldBps,
            spreadBps: terms.spreadBps,
            upfrontBps: terms.upfrontBps,
            protocolFeeBps: _protocolFeeAprBps(),
            adminFeeBps: adminFeeBps,
            impairmentGrossGainBps: impairmentGrossGainBps,
            recoveryProfitRatioBps: recoveryProfitRatioBps
        });

        return InvoiceApproval({
            approved: true,
            validUntil: block.timestamp,
            creditor: invoiceSnapshot.creditor,
            fundedTimestamp: block.timestamp,
            feeParams: feeParams,
            fundedAmountGross: 0,
            fundedAmountNet: 0,
            initialInvoiceValue: _initialInvoiceValue,
            initialPaidAmount: invoiceSnapshot.paidAmount,
            receiverAddress: address(0),
            invoiceDueDate: invoiceSnapshot.dueDate,
            impairmentDate: invoiceSnapshot.dueDate + invoiceSnapshot.impairmentGracePeriod,
            protocolFeeAndInsurancePremium: 0,
            perSecondInterestRateRay: FeeCalculations.calculatePerSecondInterestRateRay(_initialInvoiceValue, targetYieldBps)
        });
    }

    /// @notice V2.2 `calculateTargetFees`, with the protocol fee computed by the V3 formula and the
    ///         premium charged only while the pool has an insurer (INV-16).
    function _targetAmounts(
        IInvoiceFactoringModule.InvoiceApproval memory approval,
        IInvoiceProviderAdapterV2.Invoice memory invoice,
        uint16 factorerUpfrontBps,
        uint256 protocolFee
    ) internal view returns (uint256 fundedAmountGross, uint256 netFundedAmount, uint256 insurancePremium) {
        uint16 _insuranceFeeBps = settings.insurer() == address(0) ? 0 : insuranceFeeBps;
        uint256 adminFee;
        uint256 targetInterest;
        uint256 targetSpreadAmount;
        // protocolFeeBps 0: the library's flat fee is replaced by `protocolFee`, added below.
        (fundedAmountGross, adminFee, targetInterest, targetSpreadAmount, , insurancePremium, ) =
            FeeCalculations.calculateTargetFees(approval, invoice, factorerUpfrontBps, 0, _insuranceFeeBps);

        uint256 totalFees = adminFee + targetInterest + targetSpreadAmount + protocolFee + insurancePremium;
        netFundedAmount = fundedAmountGross > totalFees ? fundedAmountGross - totalFees : 0;
    }

    /// @notice The rate model's quote for a draw of `drawAmount` due at `dueDate`, clamped to
    ///         `rateBounds()` (INV-24, V31-5).
    function _quoteRate(uint256 drawAmount, uint256 dueDate) internal view returns (uint16) {
        uint256 tenorSeconds = dueDate > block.timestamp ? dueDate - block.timestamp : 0;
        uint16 quote = IRateModel(settings.rateModel()).getBorrowRateBps(poolCore, drawAmount, tenorSeconds);
        if (quote < minRateBps) return minRateBps;
        if (quote > maxRateBps) return maxRateBps;
        return quote;
    }

    /// @notice The registry's protocol fee rate, applied as at most `ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS`.
    function _protocolFeeAprBps() internal view returns (uint16) {
        uint16 rate = registry.protocolFeeAprBps();
        return rate > ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS ? ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS : rate;
    }

    /// @notice Protocol fee of an invoice funded now (INV-23): annual rate for the time to the due date.
    function _protocolFee(uint256 initialInvoiceValue, uint256 dueDate) internal view returns (uint256) {
        if (dueDate <= block.timestamp) return 0;
        return Math.mulDiv(initialInvoiceValue, uint256(_protocolFeeAprBps()) * (dueDate - block.timestamp), 10000 * 365 days);
    }

    function getActiveInvoices() external view returns (uint256[] memory) {
        return _activeInvoices.values();
    }

    function getActiveInvoicesCount() external view returns (uint256) {
        return _activeInvoices.length();
    }

    function getActiveInvoiceAt(uint256 index) external view returns (uint256) {
        return _activeInvoices.at(index);
    }

    /// @notice View pool status with pagination to handle large numbers of active invoices
    /// @dev To be called by Gelato or similar automation services. Limit is capped at 25000 invoices to prevent gas issues.
    /// @param offset The starting index in the activeInvoices array
    /// @param limit The maximum number of invoices to check (capped at 25000)
    /// @return impairedInvoiceIds Array of invoice IDs that are impaired in this page
    /// @return hasMore Whether there are more active invoices beyond this page
    /// @dev Paginated callers should also read `activeInvoicesVersion` (pinned to the same
    ///      block) before and after iteration; a change indicates `_activeInvoices` was
    ///      mutated between pages (EnumerableSet swaps positions on remove) and iteration
    ///      must be restarted from offset 0.
    function viewPoolStatus(uint256 offset, uint256 limit) external view returns (uint256[] memory impairedInvoiceIds, bool hasMore) {
        uint256 activeCount = _activeInvoices.length();

        // Cap the limit at 25000 to prevent gas issues
        if (limit > 25000) {
            limit = 25000;
        }

        // Calculate the end index for this page
        uint256 endIndex = Math.min(offset + limit, activeCount);

        // Check if there are more invoices beyond this page
        hasMore = endIndex < activeCount;

        // Allocate array for worst case (all invoices in range are impaired)
        uint256 rangeSize = endIndex > offset ? endIndex - offset : 0;
        impairedInvoiceIds = new uint256[](rangeSize);

        uint256 impairedCount = 0;

        // Check active invoices in the specified range
        for (uint256 i = offset; i < endIndex; i++) {
            uint256 invoiceId = _activeInvoices.at(i);

            if (_isInvoiceImpaired(invoiceId)) {
                impairedInvoiceIds[impairedCount++] = invoiceId;
            }
        }

        // Overwrite the length of the array
        assembly {
            mstore(impairedInvoiceIds, impairedCount)
        }
    }

    /// @notice Credits the admin fee and the spread of an invoice to the fee escrow
    /// @dev V2.2 added them to `adminFeeBalance` and the interest to `paidInvoicesGain`; in V3 the
    ///      interest goes to PoolCore with the closing `returnCapital`.
    /// @param trueSpreadAmount The true spread amount for the invoice
    /// @param trueAdminFee The true admin fee amount for the invoice
    function incrementProfitAndFeeBalances(uint256 trueSpreadAmount, uint256 trueAdminFee) private {
        _creditFeeEscrow(Payees.ADMIN_FEE, trueAdminFee + trueSpreadAmount, bytes32(0), 0);
    }

    /// @inheritdoc IInvoiceFactoringModule
    /// @dev Returns without effect for an invoice that is not ACTIVE or IMPAIRED. Reverts
    ///      `InvoiceNotPaid`, as V2.2, for one that is not paid in full: partial payments are not
    ///      applied yet.
    function reconcileSingleInvoice(uint256 invoiceId) external nonReentrant {
        InvoiceStatus status = invoiceStatus[invoiceId];
        if (status != InvoiceStatus.ACTIVE && status != InvoiceStatus.IMPAIRED) return;

        IInvoiceProviderAdapterV2.Invoice memory invoice = _getInvoiceDetails(invoiceId);
        if (!invoice.isPaid) revert InvoiceNotPaid();

        ImpairmentInfo memory _impairment = impairmentInfo[invoiceId];

        if (_impairment.isImpaired) {
            // recoveredAmount is the amount paid since impairment, not the full paidAmount
            uint256 recoveredAmount = invoice.paidAmount - _impairment.paidAmountAtImpairment;

            // Insurance gets back purchasePrice first, then the admin fee shortfall, then the
            // excess is split; the investors' share goes to PoolCore.recoverLoss.
            (uint256 insuranceShare, uint256 investorShare) = _applyRecovery(invoiceId, recoveredAmount);

            delete impairmentInfo[invoiceId];
            invoiceStatus[invoiceId] = InvoiceStatus.PAID;

            emit InsuranceRecovered(invoiceId, insuranceShare);

            for (uint256 i = 0; i < impairedInvoices.length; i++) {
                if (impairedInvoices[i] == invoiceId) {
                    impairedInvoices[i] = impairedInvoices[impairedInvoices.length - 1];
                    impairedInvoices.pop();
                    break;
                }
            }

            emit ImpairedInvoiceReconciled(invoiceId, recoveredAmount, insuranceShare, investorShare);
        } else {
            removeActivePaidInvoice(invoiceId);
            invoiceStatus[invoiceId] = InvoiceStatus.PAID;

            IInvoiceFactoringModule.InvoiceApproval memory approval = approvedInvoices[invoiceId];
            (uint256 kickbackAmount, uint256 trueInterest, uint256 trueSpreadAmount, uint256 trueAdminFee) = FeeCalculations.calculateKickbackAmount(approval, invoice);

            incrementProfitAndFeeBalances(trueSpreadAmount, trueAdminFee);

            address receiverAddress = approval.receiverAddress;

            if (kickbackAmount != 0) {
                // Booked, not transferred: a receiver that cannot take the token cannot block the payment.
                _bookKickback(invoiceId, receiverAddress, kickbackAmount);
            }

            // What this invoice brought in, less what left it: returned to PoolCore, principal
            // first. Normally exactly fundedAmountGross plus the interest.
            uint256 available = invoice.paidAmount - approval.initialPaidAmount + _withheldOf(approval);
            uint256 paidOut = trueSpreadAmount + trueAdminFee + kickbackAmount;
            _closeInvoice(approval.fundedAmountGross, available > paidOut ? available - paidOut : 0);

            emit InvoicePaid(invoiceId, trueInterest, trueSpreadAmount, trueAdminFee, approval.fundedAmountNet, kickbackAmount, receiverAddress);
        }
    }


    /// @notice Internal helper to calculate unfactor amounts
    /// @param invoiceId The ID of the invoice
    /// @return totalRefundOrPaymentAmount The total amount to be refunded (negative) or paid (positive)
    /// @return trueInterest The interest accrued
    /// @return trueSpreadAmount The spread amount accrued
    /// @return trueAdminFee The admin fee accrued
    function _calculateUnfactorAmounts(uint256 invoiceId) internal view returns (
        int256 totalRefundOrPaymentAmount,
        uint256 trueInterest,
        uint256 trueSpreadAmount,
        uint256 trueAdminFee
    ) {
        IInvoiceProviderAdapterV2.Invoice memory invoice = _getInvoiceDetails(invoiceId);

        if (invoice.isPaid) revert InvoiceAlreadyPaid();

        IInvoiceFactoringModule.InvoiceApproval memory approval = approvedInvoices[invoiceId];
        uint256 paymentSinceFunding = invoice.paidAmount - approval.initialPaidAmount;

        // Calculate fees and amounts
        uint256 secondsSinceFunded = (block.timestamp > approval.fundedTimestamp) ? (block.timestamp - approval.fundedTimestamp) : 0;
        (trueInterest, trueSpreadAmount, trueAdminFee, ) = FeeCalculations.calculateFees(approval, secondsSinceFunded, invoice);
        totalRefundOrPaymentAmount = int256(approval.fundedAmountNet + trueInterest + trueSpreadAmount + trueAdminFee + ApprovalPacking.protocolFee(approval) + ApprovalPacking.insurancePremium(approval)) - int256(paymentSinceFunding);
    }

    /// @notice Preview the refund or payment amount for unfactoring an invoice
    /// @param invoiceId The ID of the invoice to preview
    /// @return totalRefundOrPaymentAmount The total amount to be refunded (negative) or paid (positive)
    function previewUnfactor(uint256 invoiceId) external view returns (int256 totalRefundOrPaymentAmount) {
        (totalRefundOrPaymentAmount, , , ) = _calculateUnfactorAmounts(invoiceId);
    }

    /// @inheritdoc IInvoiceFactoringModule
    /// @dev Can be called by the original creditor anytime or by pool owner after impairment or if canceled
    function unfactorInvoice(uint256 invoiceId) external nonReentrant {
        (
            int256 totalRefundOrPaymentAmount,
            uint256 trueInterest,
            uint256 trueSpreadAmount,
            uint256 trueAdminFee
        ) = _calculateUnfactorAmounts(invoiceId);

        address originalCreditor = originalCreditors[invoiceId];
        bool isPoolOwnerUnfactoring = msg.sender == settings.owner();

        if (isPoolOwnerUnfactoring) {
            // Pool owner can unfactor impaired or canceled invoices
            IInvoiceProviderAdapterV2.Invoice memory invoice = _getInvoiceDetails(invoiceId);
            if (!_isInvoiceImpaired(invoiceId) && !invoice.isCanceled) revert InvoiceNotImpaired();
        } else {
            // Original creditor can unfactor anytime
            if (originalCreditor != msg.sender) revert CallerNotOriginalCreditor();
        }

        // Handle payment/kickback between original creditor (or pool owner) and pool
        if(totalRefundOrPaymentAmount > 0) {
            // Original creditor (or pool owner) owes the pool
            assetAddress.safeTransferFrom(msg.sender, address(this), uint256(totalRefundOrPaymentAmount));
        } else if (totalRefundOrPaymentAmount < 0) {
            // Pool owes original creditor a kickback: paid when it is the caller, booked on its
            // kickback balance when the pool owner unfactors.
            if (msg.sender == originalCreditor) {
                assetAddress.safeTransfer(originalCreditor, uint256(-totalRefundOrPaymentAmount));
            } else {
                _bookKickback(invoiceId, originalCreditor, uint256(-totalRefundOrPaymentAmount));
            }
        }

        address invoiceContractAddress = invoiceProviderAdapter.getInvoiceContractAddress(invoiceId);
        IERC721(invoiceContractAddress).transferFrom(address(this), msg.sender, invoiceId);

        IInvoiceFactoringModule.InvoiceApproval memory approval = approvedInvoices[invoiceId];
        removeActivePaidInvoice(invoiceId);
        invoiceStatus[invoiceId] = InvoiceStatus.UNFACTORED;
        incrementProfitAndFeeBalances(trueSpreadAmount, trueAdminFee);

        // withheld + payments since funding + the payment (or less the refund) is exactly
        // fundedAmountGross + interest + spread + admin fee: the pool gets the first two back.
        _closeInvoice(approval.fundedAmountGross, approval.fundedAmountGross + trueInterest);

        delete originalCreditors[invoiceId];

        emit InvoiceUnfactored(invoiceId, originalCreditor, totalRefundOrPaymentAmount, trueInterest, trueSpreadAmount, trueAdminFee, isPoolOwnerUnfactoring);
    }

    /// @notice Removes an invoice from the list of active invoices once it has been paid
    /// @param invoiceId The ID of the invoice to remove
    function removeActivePaidInvoice(uint256 invoiceId) private {
        if (!_activeInvoices.remove(invoiceId)) revert InvoiceNotActive();
        unchecked { ++activeInvoicesVersion; }

        uint256 perSecondRateRay = approvedInvoices[invoiceId].perSecondInterestRateRay;

        if (perSecondRateRay > 0) {
            // First, checkpoint to accumulate all interest up to this moment
            _checkpointAccruedProfits();

            // Calculate this invoice's total accrued interest since it was funded (in RAY units)
            uint256 secondsSinceFunding = block.timestamp - approvedInvoices[invoiceId].fundedTimestamp;
            uint256 invoiceAccruedInterestRay = perSecondRateRay * secondsSinceFunding;

            // Remove this invoice's accrued interest from the checkpoint (both in RAY)
            accruedProfitsAtCheckpointRay -= invoiceAccruedInterestRay;

            // Remove this invoice's per-second rate from future calculations (RAY units)
            totalPerSecondInterestRateRay -= perSecondRateRay;
        }
        IInvoiceFactoringModule.InvoiceApproval memory approval = approvedInvoices[invoiceId];

        // Remove from capital at risk plus withheld fees (fundedAmountGross includes protocol fee)
        capitalAtRiskPlusWithheldFees -= approval.fundedAmountGross;

        // Remove from withheld fees and from the capital with borrowers
        withheldFees -= _withheldOf(approval);
        deployedCapital -= approval.fundedAmountNet;
    }

    /// @inheritdoc IInvoiceFactoringModule
    function setUnderwriterModule(address newUnderwriterModule) external onlyOwner {
        _setUnderwriterModule(newUnderwriterModule);
    }

    function _setUnderwriterModule(address newUnderwriterModule) private {
        if (newUnderwriterModule == address(0)) revert ZeroAddress();
        address served = IUnderwriterModule(newUnderwriterModule).creditModule();
        if (served != address(this)) revert UnderwriterModuleMismatch(newUnderwriterModule, served);
        address oldUnderwriterModule = underwriterModule;
        underwriterModule = newUnderwriterModule;
        emit UnderwriterModuleChanged(oldUnderwriterModule, newUnderwriterModule);
    }

    /// @inheritdoc IInvoiceFactoringModule
    function setAdminFeeBps(uint16 _newAdminFeeBps) external onlyOwner {
        if (_newAdminFeeBps > 10000) revert InvalidPercentage();
        uint16 oldAdminFeeBps = adminFeeBps;
        adminFeeBps = _newAdminFeeBps;
        emit AdminFeeBpsChanged(oldAdminFeeBps, _newAdminFeeBps);
    }

    /// @inheritdoc IInvoiceFactoringModule
    function setInsuranceParams(uint16 _insuranceFeeBps, uint16 _impairmentGrossGainBps, uint16 _recoveryProfitRatioBps) external onlyOwner {
        _setInsuranceParams(_insuranceFeeBps, _impairmentGrossGainBps, _recoveryProfitRatioBps);
    }

    function _setInsuranceParams(uint16 _insuranceFeeBps, uint16 _impairmentGrossGainBps, uint16 _recoveryProfitRatioBps) private {
        if (_insuranceFeeBps > 10000) revert InvalidPercentage();
        if (_impairmentGrossGainBps == 0 && settings.insurer() != address(0)) revert ImpairmentGrossGainBpsMustBePositive();
        if (_impairmentGrossGainBps > 10000) revert InvalidPercentage();
        if (_recoveryProfitRatioBps > 10000) revert InvalidPercentage();
        insuranceFeeBps = _insuranceFeeBps;
        impairmentGrossGainBps = _impairmentGrossGainBps;
        recoveryProfitRatioBps = _recoveryProfitRatioBps;
        emit InsuranceParamsChanged(_insuranceFeeBps, _impairmentGrossGainBps, _recoveryProfitRatioBps);
    }

    /// @dev `outOfPocketCost` is the whole `impairmentGrossGain`: V3 pulls the whole payout from
    ///      the insurer's wallet.
    function previewImpair(uint256 invoiceId) public view returns (
        uint256 outstandingBalance,
        uint256 impairmentGrossGain,
        uint256 adminFeeOwed,
        uint256 outOfPocketCost,
        uint256 currentPaidAmount,
        uint256 spreadOwed
    ) {
        IInvoiceProviderAdapterV2.Invoice memory invoice = _getInvoiceDetails(invoiceId);
        IInvoiceFactoringModule.InvoiceApproval memory approval = approvedInvoices[invoiceId];
        currentPaidAmount = invoice.paidAmount;
        outstandingBalance = invoice.invoiceAmount - invoice.paidAmount;
        impairmentGrossGain = Math.mulDiv(outstandingBalance, approval.feeParams.impairmentGrossGainBps, 10000);
        uint256 secondsSinceFunded = (block.timestamp > approval.fundedTimestamp) ? (block.timestamp - approval.fundedTimestamp) : 0;
        (, spreadOwed, adminFeeOwed, ) = FeeCalculations.calculateFees(approval, secondsSinceFunded, invoice);
        outOfPocketCost = impairmentGrossGain;
    }

    /// @inheritdoc IInvoiceFactoringModule
    function impairInvoice(uint256 invoiceId) external nonReentrant {
        address insurer = settings.insurer();
        if (insurer == address(0) || msg.sender != insurer) revert CallerNotInsurer();
        if (impairmentInfo[invoiceId].isImpaired) revert InvoiceAlreadyImpaired();
        (uint256 outstandingBalance, uint256 _impairmentGrossGain, uint256 adminFeeOwed, , uint256 currentPaidAmount, uint256 spreadOwed) = previewImpair(invoiceId);
        removeActivePaidInvoice(invoiceId);
        invoiceStatus[invoiceId] = InvoiceStatus.IMPAIRED;
        (address target, bytes4 selector) = invoiceProviderAdapter.getImpairTarget(invoiceId);
        (bool success, ) = target.call(abi.encodeWithSelector(selector, invoiceId));
        if (!success) revert InvoiceImpairFailed();
        if (_impairmentGrossGain > 0) {
            assetAddress.safeTransferFrom(insurer, address(this), _impairmentGrossGain);
        }
        IInvoiceFactoringModule.InvoiceApproval memory _approval = approvedInvoices[invoiceId];
        // Combine insurance payout and withheld fees as the total gross LP credit, then charge the
        // accrued admin fee and then the accrued spread against it (V2.2 charged their sum).
        uint256 grossLPCredit = _impairmentGrossGain + _withheldOf(_approval);
        uint256 feesCharged = _chargeImpairmentFees(invoiceId, grossLPCredit, adminFeeOwed, spreadOwed);
        uint256 lpCredit = grossLPCredit - feesCharged;
        // Principal loss = fundedAmountGross - lpCredit - paymentsSinceFunding, computed by
        // PoolCore in the closing returnCapital. Loss is measured against the GROSS funded amount:
        // the protocol fee and premium left for the fee escrow at funding.
        // Only payments AFTER funding count as recovery (initialPaidAmount predates the pool).
        uint256 paymentsSinceFunding = currentPaidAmount - _approval.initialPaidAmount;
        uint256 credited = lpCredit + paymentsSinceFunding;
        uint256 _principalLoss = _approval.fundedAmountGross > credited ? _approval.fundedAmountGross - credited : 0;
        // credited above the gross funded exposure: the invoice was net-profitable at
        // impairment, and the surplus is paid to PoolCore as interest.
        _closeInvoice(_approval.fundedAmountGross, credited);
        impairmentInfo[invoiceId] = ImpairmentInfo({
            isImpaired: true,
            purchasePrice: _impairmentGrossGain,
            paidAmountAtImpairment: currentPaidAmount,
            principalLoss: _principalLoss
        });
        impairedInvoices.push(invoiceId);
        emit InvoiceImpaired(invoiceId, outstandingBalance, _impairmentGrossGain, feesCharged, _principalLoss);
    }

    /// @notice Charges the accrued admin fee, then the accrued spread, against `credit` and
    ///         credits them to the fee escrow; records the admin fee left unpaid (INV-15, INV-21).
    /// @return feesCharged Admin fee plus spread charged.
    function _chargeImpairmentFees(uint256 invoiceId, uint256 credit, uint256 adminFeeOwed, uint256 spreadOwed)
        private
        returns (uint256 feesCharged)
    {
        uint256 adminCharged = adminFeeOwed > credit ? credit : adminFeeOwed;
        uint256 spreadCharged = spreadOwed > credit - adminCharged ? credit - adminCharged : spreadOwed;
        feesCharged = adminCharged + spreadCharged;
        uint256 shortfall = adminFeeOwed - adminCharged;
        if (shortfall > 0) {
            adminFeeShortfall[invoiceId] = shortfall;
            adminFeeShortfallAtImpairment[invoiceId] = shortfall;
            emit AdminFeeShortfallRecorded(invoiceId, shortfall);
        }
        _creditFeeEscrow(Payees.ADMIN_FEE, feesCharged, bytes32(0), 0);
    }

    /// @notice Helper function to check if an invoice is impaired based on approved invoice data
    /// @param invoiceId The ID of the invoice to check
    /// @return true if the invoice is past its impairment date, false otherwise
    function _isInvoiceImpaired(uint256 invoiceId) private view returns (bool) {
        uint256 impairmentDate = approvedInvoices[invoiceId].impairmentDate;
        return impairmentDate != 0 && block.timestamp > impairmentDate;
    }

    // ------------------------------------------------------------------
    // V3: capital, fees, kickbacks and recoveries
    // ------------------------------------------------------------------

    /// @notice The V2.2 invoice snapshot, from the V3 adapter: the module computes with the sums
    ///         of principal and interest, as `IInvoiceProviderAdapterV3` describes. Funding requires
    ///         interest in the principal token, so the sums are in one token.
    function _toV2Invoice(IInvoiceProviderAdapterV3.Invoice memory invoice)
        private
        pure
        returns (IInvoiceProviderAdapterV2.Invoice memory)
    {
        return IInvoiceProviderAdapterV2.Invoice({
            invoiceAmount: invoice.principalAmount + invoice.accruedInterest + invoice.paidInterest,
            dueDate: invoice.dueDate,
            paidAmount: invoice.paidPrincipal + invoice.paidInterest,
            impairmentGracePeriod: invoice.impairmentGracePeriod,
            creditor: invoice.creditor,
            isCanceled: invoice.isCanceled,
            isPaid: invoice.isPaid,
            debtor: invoice.debtor,
            tokenAddress: invoice.principalToken
        });
    }

    function _getInvoiceDetails(uint256 invoiceId) private view returns (IInvoiceProviderAdapterV2.Invoice memory) {
        return _toV2Invoice(invoiceProviderAdapter.getInvoiceDetails(invoiceId));
    }

    /// @notice What the module holds back on an invoice: fundedAmountGross - fundedAmountNet, less
    ///         the protocol fee and the premium, which left for the fee escrow at funding.
    function _withheldOf(IInvoiceFactoringModule.InvoiceApproval memory approval) private pure returns (uint256) {
        return approval.fundedAmountGross - approval.fundedAmountNet - ApprovalPacking.protocolFee(approval)
            - ApprovalPacking.insurancePremium(approval);
    }

    /// @notice Closes an invoice's drawn capital with one `returnCapital` (INV-5): of `forPool`,
    ///         the assets this invoice leaves for the pool, up to `fundedAmountGross` is principal and
    ///         the rest interest. PoolCore books what is not returned as the loss.
    function _closeInvoice(uint256 fundedAmountGross, uint256 forPool) private {
        uint256 principal = forPool < fundedAmountGross ? forPool : fundedAmountGross;
        IPoolCore(poolCore).returnCapital(fundedAmountGross, principal, address(assetAddress), forPool - principal);
    }

    /// @notice Hands fees to the fee escrow in one `credit` call, approving exactly their sum.
    function _creditFeeEscrow(bytes32 roleA, uint256 amountA, bytes32 roleB, uint256 amountB) private {
        uint256 total = amountA + amountB;
        if (total == 0) return;
        IFeeEscrow.RoleCredit[] memory credits = new IFeeEscrow.RoleCredit[](amountB == 0 ? 1 : 2);
        credits[0] = IFeeEscrow.RoleCredit({role: roleA, amount: amountA});
        if (amountB != 0) credits[1] = IFeeEscrow.RoleCredit({role: roleB, amount: amountB});
        assetAddress.forceApprove(feeEscrow, total);
        IFeeEscrow(feeEscrow).credit(credits);
    }

    function _bookKickback(uint256 invoiceId, address account, uint256 amount) private {
        kickbackBalance[account] += amount;
        totalKickbacksOwed += amount;
        emit KickbackBooked(invoiceId, account, amount);
    }

    /// @notice Pays `amount` to `receiver` with its whole kickback balance, in one transfer.
    function _payWithKickbacks(address receiver, uint256 amount) private {
        uint256 kickbacks = kickbackBalance[receiver];
        if (kickbacks > 0) {
            kickbackBalance[receiver] = 0;
            totalKickbacksOwed -= kickbacks;
            emit KickbacksPaid(receiver, kickbacks, true);
        }
        assetAddress.safeTransfer(receiver, amount + kickbacks);
    }

    /// @notice Distributes the recovery of an IMPAIRED invoice by the recovery order, evaluated on
    ///         the whole recovery to date: each party receives the difference from what it had
    ///         already received (INV-9, INV-26).
    /// @param recoveredToDate Payments received on the invoice since its impairment.
    /// @return insurerTotal What the insurer has received over the whole recovery.
    /// @return investorTotal What the investors have received over the whole recovery.
    function _applyRecovery(uint256 invoiceId, uint256 recoveredToDate)
        private
        returns (uint256 insurerTotal, uint256 investorTotal)
    {
        uint256 applied = recoveryApplied[invoiceId];
        uint256 adminTotal;
        (insurerTotal, adminTotal, investorTotal) = _recoverySplit(invoiceId, recoveredToDate);
        if (recoveredToDate <= applied) return (insurerTotal, investorTotal);
        (uint256 insurerBefore, uint256 adminBefore, uint256 investorBefore) = _recoverySplit(invoiceId, applied);

        uint256 insurerAmount = insurerTotal - insurerBefore;
        uint256 adminFeeAmount = adminTotal - adminBefore;
        uint256 investorAmount = investorTotal - investorBefore;
        recoveryApplied[invoiceId] = recoveredToDate;

        if (adminFeeAmount > 0) {
            uint256 remaining = adminFeeShortfall[invoiceId] - adminFeeAmount;
            adminFeeShortfall[invoiceId] = remaining;
            emit AdminFeeShortfallPaid(invoiceId, adminFeeAmount, remaining);
        }
        _creditFeeEscrow(Payees.INSURER, insurerAmount, Payees.ADMIN_FEE, adminFeeAmount);
        if (investorAmount > 0) IPoolCore(poolCore).recoverLoss(investorAmount);

        emit RecoveryApplied(
            invoiceId, recoveredToDate - applied, insurerAmount, adminFeeAmount, investorAmount, recoveredToDate
        );
    }

    /// @notice The recovery order applied once to `recovered`: (1) the insurer's purchase price,
    ///         (2) the admin fee shortfall, (3) the rest split by `recoveryProfitRatioBps` as V2.2.
    function _recoverySplit(uint256 invoiceId, uint256 recovered)
        private
        view
        returns (uint256 insurerPart, uint256 adminPart, uint256 investorPart)
    {
        uint256 purchasePrice = impairmentInfo[invoiceId].purchasePrice;
        uint256 repaid = recovered < purchasePrice ? recovered : purchasePrice;
        uint256 rest = recovered - repaid;
        uint256 shortfall = adminFeeShortfallAtImpairment[invoiceId];
        adminPart = rest < shortfall ? rest : shortfall;
        uint256 excess = rest - adminPart;
        investorPart = Math.mulDiv(excess, approvedInvoices[invoiceId].feeParams.recoveryProfitRatioBps, 10000);
        insurerPart = repaid + excess - investorPart;
    }

    /// @inheritdoc ICreditModule
    function drawnCapital() external view returns (uint256) {
        return capitalAtRiskPlusWithheldFees;
    }

    /// @inheritdoc IInvoiceFactoringModule
    function rateBounds() external view returns (uint16, uint16) {
        return (minRateBps, maxRateBps);
    }

    /// @inheritdoc IInvoiceFactoringModule
    function unreconciledBalance() external view returns (uint256) {
        uint256 balance = assetAddress.balanceOf(address(this));
        uint256 held = withheldFees + totalKickbacksOwed;
        return balance > held ? balance - held : 0;
    }

    /// @inheritdoc IInvoiceFactoringModule
    function withdrawKickbacks(address account) external nonReentrant returns (uint256 amount) {
        amount = kickbackBalance[account];
        if (amount == 0) return 0;
        kickbackBalance[account] = 0;
        totalKickbacksOwed -= amount;
        emit KickbacksPaid(account, amount, false);
        assetAddress.safeTransfer(account, amount);
    }

    /// @inheritdoc IInvoiceFactoringModule
    function previewUnderwriteById(
        uint256 invoiceId,
        address factorer,
        address receiver,
        uint16 factorerUpfrontBps,
        bytes calldata underwriterData
    ) external view returns (bool allowed, IUnderwriterModule.Terms memory terms, bytes memory refusal) {
        IInvoiceProviderAdapterV3.Invoice memory invoice = invoiceProviderAdapter.getInvoiceDetails(invoiceId);
        bytes4 refused = invoiceStatus[invoiceId] != InvoiceStatus.NONE ? InvoiceAlreadyFunded.selector : _invoiceRefusal(invoice);
        if (refused != bytes4(0)) return (false, terms, _refusalData(refused));

        (allowed, terms, refusal) = IUnderwriterModule(underwriterModule).previewUnderwrite(
            IUnderwriterModule.Request({
                invoiceId: invoiceId,
                factorer: factorer,
                receiver: receiver == address(0) ? factorer : receiver,
                factorerUpfrontBps: factorerUpfrontBps,
                invoice: invoice
            }),
            underwriterData
        );
        if (allowed) {
            refusal = _refusalData(_termsRefusal(factorerUpfrontBps, terms));
            allowed = refusal.length == 0;
        }
    }

    /// @inheritdoc IInvoiceFactoringModule
    function invoiceRefusal(IInvoiceProviderAdapterV3.Invoice calldata invoice) external view returns (bytes memory) {
        return _refusalData(
            _invoiceRefusal(
                invoice.principalToken,
                invoice.interestToken,
                invoice.isCanceled,
                invoice.isPaid,
                invoice.principalAmount,
                invoice.accruedInterest,
                invoice.paidPrincipal
            )
        );
    }

    /// @notice The module's own checks on an invoice (INV-14): the selector of the error of the
    ///         first that fails, or zero. The one definition, used by `fundInvoices`,
    ///         `previewUnderwriteById` and `invoiceRefusal`.
    function _invoiceRefusal(
        address principalToken,
        address interestToken,
        bool isCanceled,
        bool isPaid,
        uint256 principalAmount,
        uint256 accruedInterest,
        uint256 paidPrincipal
    ) private view returns (bytes4) {
        if (principalToken != address(assetAddress) || interestToken != principalToken) return InvoiceTokenMismatch.selector;
        if (isCanceled) return InvoiceCanceled.selector;
        if (isPaid) return InvoiceAlreadyPaid.selector;
        // Owes nothing: principalAmount + accruedInterest <= paidPrincipal, written so that no
        // invoice details overflow.
        if (accruedInterest <= paidPrincipal && principalAmount <= paidPrincipal - accruedInterest) return InvoiceCannotBePaid.selector;
        return bytes4(0);
    }

    function _invoiceRefusal(IInvoiceProviderAdapterV3.Invoice memory invoice) private view returns (bytes4) {
        return _invoiceRefusal(
            invoice.principalToken,
            invoice.interestToken,
            invoice.isCanceled,
            invoice.isPaid,
            invoice.principalAmount,
            invoice.accruedInterest,
            invoice.paidPrincipal
        );
    }

    /// @notice The module's check of the terms an underwriter module returned against the advance
    ///         asked for (INV-14): `0 < factorerUpfrontBps <= upfrontBps <= 10_000`.
    function _termsRefusal(uint16 factorerUpfrontBps, IUnderwriterModule.Terms memory terms) private pure returns (bytes4) {
        if (terms.upfrontBps == 0 || terms.upfrontBps > 10000 || factorerUpfrontBps > terms.upfrontBps || factorerUpfrontBps == 0) {
            return InvalidPercentage.selector;
        }
        return bytes4(0);
    }

    /// @dev Reverts with the error `selector`, which takes no argument, when it is not zero.
    function _revertIfRefused(bytes4 selector) private pure {
        if (selector != bytes4(0)) {
            assembly ("memory-safe") {
                mstore(0, selector)
                revert(0, 4)
            }
        }
    }

    /// @dev The error data of a refusal: the selector, or nothing when it is zero.
    function _refusalData(bytes4 selector) private pure returns (bytes memory) {
        return selector == bytes4(0) ? bytes("") : abi.encodePacked(selector);
    }

    // ------------------------------------------------------------------
    // Not built yet: write-off (DEV-3295 scope note) and funding requests
    // ------------------------------------------------------------------

    /// @inheritdoc IInvoiceFactoringModule
    /// @dev Not built in the walking skeleton: reverts `FunctionNotSupported`.
    function writeOffInvoice(uint256) external pure {
        revert FunctionNotSupported();
    }

    /// @inheritdoc IInvoiceFactoringModule
    /// @dev Not built in the walking skeleton: reverts `FunctionNotSupported`, and the module posts no demand.
    function requestFunding(RequestFundingParams calldata) external pure returns (uint256) {
        revert FunctionNotSupported();
    }

    /// @inheritdoc IInvoiceFactoringModule
    function cancelFundingRequest(uint256 invoiceId) external pure {
        revert NoFundingRequest(invoiceId);
    }

    /// @inheritdoc IInvoiceFactoringModule
    function fundingRequest(uint256) external pure returns (FundingRequest memory request) {
        return request;
    }

    /// @inheritdoc IInvoiceFactoringModule
    function invoiceOfDemand(uint256) external pure returns (uint256) {
        return 0;
    }

    /// @inheritdoc ICreditModule
    /// @dev The module posts no demand, so it reverts for the demand book too.
    function fillDemand(uint256, uint256) external view {
        address demandBook = IPoolCore(poolCore).demandBook();
        if (msg.sender != demandBook) revert Unauthorized(msg.sender, PoolRoles.DEMAND_BOOK);
        revert FunctionNotSupported();
    }

    /// @inheritdoc ICreditModule
    /// @dev The module posts no demand: 0.
    function previewFillDemand(uint256, uint256) external pure returns (uint256) {
        return 0;
    }
}
