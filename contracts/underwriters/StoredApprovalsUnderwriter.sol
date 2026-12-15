// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IUnderwriterModule} from "../interfaces/IUnderwriterModule.sol";
import {IInvoiceProviderAdapterV3} from "../interfaces/IInvoiceProviderAdapterV3.sol";
import {IInvoiceFactoringModule} from "../interfaces/IInvoiceFactoringModule.sol";
import {ICreditModule} from "../interfaces/ICreditModule.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {IV3Errors, PoolRoles} from "../interfaces/IV3Errors.sol";
import {Permissions} from "../Permissions.sol";

/// @notice The carried V2.2 getter of the invoice module this underwriter module reads its
///         adapter from. The carve (DEV-3250) merges it into `IInvoiceFactoringModule`.
interface IInvoiceAdapterSource {
    function invoiceProviderAdapter() external view returns (IInvoiceProviderAdapterV3);
}

/// @notice Role ids this module names in `IV3Errors.Unauthorized`.
library UnderwriterRoles {
    /// @dev The underwriter address of a `StoredApprovalsUnderwriter` (`underwriter()`).
    bytes32 internal constant UNDERWRITER = "UNDERWRITER";
}

/// @title StoredApprovalsUnderwriter
/// @notice The underwriter module that stores approvals: an underwriter address approves
///         invoices ahead of funding with `approveInvoices`, as on a V2.2 pool, and the module
///         returns the stored terms when the invoice module funds the invoice. This is the V2.2
///         behaviour, and the one the V2-equivalence configuration uses.
/// @dev Holds the V2.2 members the ownership map assigns to `UnderwriterModule`:
///      `approveInvoices`, `approvalDuration` and its setter and event, `factoringPermissions` and
///      its setter and event, and `InvoiceApproved`. The V2.2 validation of `approveInvoices` and
///      the approval checks of V2.2 `_fundInvoice` are moved here in their V2.2 order and with
///      their V2.2 error names.
///
///      Changes from V2.2:
///      - an approval carries no interest rate: the rate is the rate model's quote, read by the
///        invoice module at funding (INV-24). `ApproveInvoiceParams` loses `targetYieldBps`;
///      - `underwrite` uses the approval up: it is deleted when the invoice module funds the
///        invoice, so one approval funds one invoice once;
///      - the factorer and the receiver of the advance are checked against
///        `factoringPermissions` here, in `underwrite`, and no longer in the invoice module
///        (INV-14);
///      - the underwriter address, not the invoice module, asks for a write-off
///        (`writeOffInvoice`), which the invoice module accepts from its underwriter module.
///
///      Owner calls are authorized against the pool owner, `IPoolSettings.owner()` of the pool
///      of `creditModule` (`Unauthorized(caller, PoolRoles.OWNER)`). The module holds no asset
///      and no allowance of the pool, and has no role anywhere but on its credit module
///      (ACL-11).
contract StoredApprovalsUnderwriter is IUnderwriterModule, IV3Errors {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice What the underwriter approves an invoice on. V2.2 `ApproveInvoiceParams` without
    ///         `targetYieldBps`.
    /// @param invoiceId The invoice.
    /// @param spreadBps Pool owner's margin, in bps a year, on top of the rate model's quote.
    /// @param upfrontBps Most the pool may advance, in bps of the invoice's value. 1 to 10_000.
    /// @param initialInvoiceValueOverride Invoice value to price on. 0 uses what the invoice
    ///        still owes at approval, as V2.2.
    struct ApproveInvoiceParams {
        uint256 invoiceId;
        uint16 spreadBps;
        uint16 upfrontBps;
        uint256 initialInvoiceValueOverride;
    }

    /// @notice A stored approval: the V2.2 approval fields set at approval time, less the rate.
    /// @param approved True while the approval exists. False for an invoice never approved, or
    ///        whose approval was used by a funding.
    /// @param creditor The invoice's creditor at approval. The invoice must still have it.
    /// @param upfrontBps Most the pool may advance, in bps of the invoice's value.
    /// @param spreadBps Pool owner's margin, in bps a year.
    /// @param validUntil Last timestamp the approval can be used at.
    /// @param initialPaidAmount Amount paid on the invoice at approval
    ///        (`paidPrincipal + paidInterest`). The invoice must still show it.
    /// @param initialInvoiceValue The value the invoice is priced on: the override, or what the
    ///        invoice still owed at approval. Returned as `Terms.initialInvoiceValueOverride`.
    struct StoredApproval {
        bool approved;
        address creditor;
        uint16 upfrontBps;
        uint16 spreadBps;
        uint256 validUntil;
        uint256 initialPaidAmount;
        uint256 initialInvoiceValue;
    }

    // ------------------------------------------------------------------
    // Errors (V2.2 names)
    // ------------------------------------------------------------------

    /// @notice `upfrontBps` is 0 or above 10_000, or the advance asked for is 0 or above the
    ///         approved `upfrontBps`.
    error InvalidPercentage();
    /// @notice The invoice is paid.
    error InvoiceAlreadyPaid();
    /// @notice The invoice owes nothing.
    error InvoiceCannotBePaid();
    /// @notice The invoice is already held by the credit module.
    error InvoiceAlreadyFunded();
    /// @notice The invoice's principal token is not the pool's asset.
    error InvoiceTokenMismatch();
    /// @notice The invoice has no stored approval.
    error InvoiceNotApproved();
    /// @notice The approval's `validUntil` has passed.
    error ApprovalExpired();
    /// @notice The invoice was rejected or rescinded.
    error InvoiceCanceled();
    /// @notice The amount paid on the invoice changed since its approval.
    error InvoicePaidAmountChanged();
    /// @notice The invoice's creditor changed since its approval.
    error InvoiceCreditorChanged();
    /// @notice `caller` may not factor invoices (`factoringPermissions`).
    error UnauthorizedFactoring(address caller);
    /// @notice `receiver`, named in place of the factorer, may not receive an advance
    ///         (`factoringPermissions`).
    error UnauthorizedReceiverAddress(address receiver);

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice The underwriter approved an invoice. V2.2 `InvoiceApproved`, with the terms this
    ///         module stores in place of the V2.2 `FeeParams`.
    event InvoiceApproved(
        uint256 indexed invoiceId, uint256 validUntil, uint16 upfrontBps, uint16 spreadBps, uint256 initialInvoiceValue
    );
    /// @notice V2.2 event: `approvalDuration` changed.
    event ApprovalDurationChanged(uint256 newDuration);
    /// @notice V2.2 event: `factoringPermissions` changed.
    event FactoringPermissionsChanged(address newAddress);
    /// @notice The underwriter address changed. V2.2 event of the same name.
    event UnderwriterChanged(address indexed oldUnderwriter, address indexed newUnderwriter);

    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------

    /// @inheritdoc IUnderwriterModule
    address public immutable creditModule;

    /// @notice The address that approves invoices and asks for write-offs.
    address public underwriter;

    /// @notice Who may be a factorer, and who may be named to receive an advance.
    Permissions public factoringPermissions;

    /// @notice How long an approval can be used for, from the approval. V2.2 default.
    uint256 public approvalDuration = 1 hours;

    mapping(uint256 => StoredApproval) private _approvals;

    // ------------------------------------------------------------------
    // Construction
    // ------------------------------------------------------------------

    /// @param creditModule_ The invoice module this module serves. Immutable. Its pool must
    ///        exist before an owner call or an approval is made, not at construction, so the
    ///        two can be deployed in either order.
    /// @param underwriter_ The underwriter address.
    /// @param factoringPermissions_ The factoring permissions contract.
    constructor(address creditModule_, address underwriter_, address factoringPermissions_) {
        if (creditModule_ == address(0) || underwriter_ == address(0) || factoringPermissions_ == address(0)) {
            revert ZeroAddress();
        }
        creditModule = creditModule_;
        underwriter = underwriter_;
        factoringPermissions = Permissions(factoringPermissions_);
    }

    // ------------------------------------------------------------------
    // Access
    // ------------------------------------------------------------------

    modifier onlyOwner() {
        if (msg.sender != owner()) revert Unauthorized(msg.sender, PoolRoles.OWNER);
        _;
    }

    modifier onlyUnderwriter() {
        if (msg.sender != underwriter) revert Unauthorized(msg.sender, UnderwriterRoles.UNDERWRITER);
        _;
    }

    /// @notice The pool owner: `IPoolSettings.owner()` of the pool of `creditModule`.
    function owner() public view returns (address) {
        return IPoolSettings(IPoolCore(ICreditModule(creditModule).poolCore()).settings()).owner();
    }

    // ------------------------------------------------------------------
    // Approvals
    // ------------------------------------------------------------------

    /// @notice Approves invoices for funding. Underwriter only
    ///         (`Unauthorized(caller, UnderwriterRoles.UNDERWRITER)`).
    /// @dev V2.2 `approveInvoices` without the rate. For each invoice, in the V2.2 order: checks
    ///      `upfrontBps` (`InvalidPercentage`), initializes the invoice at the credit module's
    ///      adapter and reads it, refuses a paid invoice (`InvoiceAlreadyPaid`), one that owes
    ///      nothing (`InvoiceCannotBePaid`), one the credit module already holds
    ///      (`InvoiceAlreadyFunded`) and one not in the pool's asset (`InvoiceTokenMismatch`),
    ///      then stores the approval, valid until `block.timestamp + approvalDuration`, over
    ///      any earlier one, and emits `InvoiceApproved`.
    function approveInvoices(ApproveInvoiceParams[] calldata params) external onlyUnderwriter {
        IInvoiceProviderAdapterV3 adapter = IInvoiceAdapterSource(creditModule).invoiceProviderAdapter();
        address asset = IPoolCore(ICreditModule(creditModule).poolCore()).asset();
        for (uint256 i = 0; i < params.length; i++) {
            _approveInvoice(params[i], adapter, asset);
        }
    }

    /// @notice The stored approval of `invoiceId`. All zero when there is none.
    function approvals(uint256 invoiceId) external view returns (StoredApproval memory) {
        return _approvals[invoiceId];
    }

    function _approveInvoice(ApproveInvoiceParams calldata params, IInvoiceProviderAdapterV3 adapter, address asset)
        internal
    {
        if (params.upfrontBps <= 0 || params.upfrontBps > 10000) revert InvalidPercentage();
        uint256 _validUntil = block.timestamp + approvalDuration;
        adapter.initializeInvoice(params.invoiceId);
        IInvoiceProviderAdapterV3.Invoice memory invoiceSnapshot = adapter.getInvoiceDetails(params.invoiceId);
        (uint256 invoiceAmount, uint256 paidAmount) = _v2Amounts(invoiceSnapshot);
        if (invoiceSnapshot.isPaid) revert InvoiceAlreadyPaid();
        if (invoiceAmount - paidAmount == 0) revert InvoiceCannotBePaid();
        // if the invoice was already funded, the credit module holds it: do not override the approval
        if (invoiceSnapshot.creditor == creditModule) revert InvoiceAlreadyFunded();
        // check claim token is equal to pool token
        if (invoiceSnapshot.principalToken != asset) revert InvoiceTokenMismatch();

        uint256 _initialInvoiceValue = params.initialInvoiceValueOverride != 0
            ? params.initialInvoiceValueOverride
            : invoiceAmount - paidAmount;

        _approvals[params.invoiceId] = StoredApproval({
            approved: true,
            creditor: invoiceSnapshot.creditor,
            upfrontBps: params.upfrontBps,
            spreadBps: params.spreadBps,
            validUntil: _validUntil,
            initialPaidAmount: paidAmount,
            initialInvoiceValue: _initialInvoiceValue
        });
        emit InvoiceApproved(params.invoiceId, _validUntil, params.upfrontBps, params.spreadBps, _initialInvoiceValue);
    }

    // ------------------------------------------------------------------
    // Underwriting
    // ------------------------------------------------------------------

    /// @inheritdoc IUnderwriterModule
    /// @dev Returns the stored terms and deletes the approval. Refusals, in this order (the
    ///      V2.2 order of `fundInvoices`): `UnauthorizedFactoring`, `InvoiceNotApproved`
    ///      (also for invoice id 0), `InvalidPercentage`, `ApprovalExpired`, `InvoiceCanceled`,
    ///      `InvoiceAlreadyPaid`, `InvoicePaidAmountChanged`, `InvoiceCreditorChanged`,
    ///      `UnauthorizedReceiverAddress`. `data` is not read.
    function underwrite(Request calldata request, bytes calldata) external returns (Terms memory terms) {
        if (msg.sender != creditModule) revert Unauthorized(msg.sender, PoolRoles.CREDIT_MODULE);
        bytes memory refusal;
        (terms, refusal) = _decide(request);
        if (refusal.length != 0) {
            assembly ("memory-safe") {
                revert(add(refusal, 32), mload(refusal))
            }
        }
        delete _approvals[request.invoiceId];
    }

    /// @inheritdoc IUnderwriterModule
    /// @dev Makes the decision of `underwrite` with the same code. Answers `allowed == false`
    ///      (`InvoiceNotApproved`) for invoice id 0.
    function previewUnderwrite(Request calldata request, bytes calldata)
        external
        view
        returns (bool allowed, Terms memory terms, bytes memory refusal)
    {
        (terms, refusal) = _decide(request);
        allowed = refusal.length == 0;
    }

    /// @dev The decision of `underwrite` and `previewUnderwrite`: the terms, or the error data
    ///      of the refusal (non-empty).
    function _decide(Request calldata request) internal view returns (Terms memory terms, bytes memory refusal) {
        Permissions permissions = factoringPermissions;
        if (!permissions.isAllowed(request.factorer)) {
            return (terms, abi.encodeWithSelector(UnauthorizedFactoring.selector, request.factorer));
        }

        StoredApproval memory approval = _approvals[request.invoiceId];
        if (request.invoiceId == 0 || !approval.approved) {
            return (terms, abi.encodeWithSelector(InvoiceNotApproved.selector));
        }
        if (request.factorerUpfrontBps > approval.upfrontBps || request.factorerUpfrontBps == 0) {
            return (terms, abi.encodeWithSelector(InvalidPercentage.selector));
        }
        if (block.timestamp > approval.validUntil) return (terms, abi.encodeWithSelector(ApprovalExpired.selector));

        IInvoiceProviderAdapterV3.Invoice calldata invoice = request.invoice;
        if (invoice.isCanceled) return (terms, abi.encodeWithSelector(InvoiceCanceled.selector));
        if (invoice.isPaid) return (terms, abi.encodeWithSelector(InvoiceAlreadyPaid.selector));
        if (approval.initialPaidAmount != invoice.paidPrincipal + invoice.paidInterest) {
            return (terms, abi.encodeWithSelector(InvoicePaidAmountChanged.selector));
        }
        if (approval.creditor != invoice.creditor) {
            return (terms, abi.encodeWithSelector(InvoiceCreditorChanged.selector));
        }

        // A receiver named in place of the factorer must be allowed too, as V2.2.
        if (request.receiver != request.factorer && !permissions.isAllowed(request.receiver)) {
            return (terms, abi.encodeWithSelector(UnauthorizedReceiverAddress.selector, request.receiver));
        }

        terms = Terms({
            upfrontBps: approval.upfrontBps,
            spreadBps: approval.spreadBps,
            initialInvoiceValueOverride: approval.initialInvoiceValue
        });
    }

    /// @dev The V2.2 `invoiceAmount` and `paidAmount` of a V3 invoice
    ///      (`IInvoiceProviderAdapterV3`, change 1).
    function _v2Amounts(IInvoiceProviderAdapterV3.Invoice memory invoice)
        internal
        pure
        returns (uint256 invoiceAmount, uint256 paidAmount)
    {
        invoiceAmount = invoice.principalAmount + invoice.accruedInterest + invoice.paidInterest;
        paidAmount = invoice.paidPrincipal + invoice.paidInterest;
    }

    // ------------------------------------------------------------------
    // Write-off
    // ------------------------------------------------------------------

    /// @notice Asks the credit module to write the invoice off (`IInvoiceFactoringModule.writeOffInvoice`).
    ///         Underwriter only (`Unauthorized(caller, UnderwriterRoles.UNDERWRITER)`).
    /// @dev The credit module makes every other check (`WriteOffTooEarly`, the invoice is
    ///      active) and its reverts reach the caller unchanged.
    function writeOffInvoice(uint256 invoiceId) external onlyUnderwriter {
        IInvoiceFactoringModule(creditModule).writeOffInvoice(invoiceId);
    }

    // ------------------------------------------------------------------
    // Owner settings
    // ------------------------------------------------------------------

    /// @notice Sets how long new approvals can be used for. Pool owner only. Approvals already
    ///         stored keep their `validUntil`. V2.2 `setApprovalDuration`.
    function setApprovalDuration(uint256 _duration) external onlyOwner {
        approvalDuration = _duration;
        emit ApprovalDurationChanged(_duration);
    }

    /// @notice Replaces the factoring permissions. Pool owner only; `ZeroAddress` for zero.
    ///         V2.2 `setFactoringPermissions`. Applies to every later `underwrite`, including
    ///         invoices already approved.
    function setFactoringPermissions(address _newFactoringPermissionsAddress) external onlyOwner {
        if (_newFactoringPermissionsAddress == address(0)) revert ZeroAddress();
        factoringPermissions = Permissions(_newFactoringPermissionsAddress);
        emit FactoringPermissionsChanged(_newFactoringPermissionsAddress);
    }

    /// @notice Replaces the underwriter address. Pool owner only; `ZeroAddress` for zero.
    ///         Approvals already stored stay valid.
    function setUnderwriter(address newUnderwriter) external onlyOwner {
        if (newUnderwriter == address(0)) revert ZeroAddress();
        emit UnderwriterChanged(underwriter, newUnderwriter);
        underwriter = newUnderwriter;
    }
}
