// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IUnderwriterModule} from "../interfaces/IUnderwriterModule.sol";
import {IInvoiceProviderAdapterV3} from "../interfaces/IInvoiceProviderAdapterV3.sol";
import {ICreditModule} from "../interfaces/ICreditModule.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {IV3Errors, PoolRoles} from "../interfaces/IV3Errors.sol";
import {Permissions} from "../Permissions.sol";

/// @title UnderwriterLimits
/// @notice The limits an underwriter module can read on chain, shared by `RulesUnderwriter` and
///         `SignedApprovalsUnderwriter`. Each kind of module adds only its own decision: where
///         the terms come from (`_proposeTerms`) and what it uses up when it accepts
///         (`_onAccept`).
/// @dev Every limit is set by the pool owner (`IPoolSettings.owner()` of the pool of
///      `creditModule`, `Unauthorized(caller, PoolRoles.OWNER)` otherwise), takes effect at once
///      (the pool owner is trusted, as in V2.2) and can be switched off. All are off at
///      construction except the factoring permissions, if a contract is given:
///      - `factoringPermissions`: who may be a factorer, and who may be named to receive an
///        advance in place of the factorer. Off: the zero address.
///      - `maxAdvanceRateBps`: caps the `upfrontBps` returned. Off: 0.
///      - `maxTimeToDueDate`: refuses an invoice due later than this many seconds after the
///        funding. Off: 0.
///      - `requireDebtorAcceptance`: refuses an invoice the debtor has not accepted
///        (`isBinding`). Off: false.
///      - `requireTitleAssetEscrow`: refuses an invoice that has a title asset not in escrow.
///        An invoice without a title asset passes. Off: false.
///      - the spread: `spreadOf(factorer)`, the factorer's own spread if the owner set one,
///        otherwise `defaultSpreadBps`. It is the least spread the module returns. Off: a
///        default of 0 and no spread set per factorer.
///
///      What the module judges is the request as given (`IUnderwriterModule`, "What it
///      judges"): the invoice is never looked up, so the preview answers for an invoice not
///      created yet. The credit module's own checks (INV-14) are not repeated here.
///
///      Adding a limit. A limit that refuses overrides `_checkLimits`, calls `super` first and
///      adds its own check. A limit that bounds the terms overrides `_boundTerms` the same way.
///      A limit that counts what is funded (a cap per borrower) also overrides `_onAccept`,
///      calls `super` and records the funding there: `underwrite` calls it only after the
///      decision accepted, and its effects revert with the funding (`IUnderwriterModule`,
///      "What the credit module guarantees it"). `underwrite` and `previewUnderwrite` both
///      decide through `_decide`, so a new limit keeps them in agreement (INV-29).
///
///      The module holds no asset and no allowance of the pool, and has no role anywhere
///      (ACL-11). It has no write-off function: the pool owner asks the credit module directly
///      (`IInvoiceFactoringModule.writeOffInvoice`).
abstract contract UnderwriterLimits is IUnderwriterModule, IV3Errors {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice `caller` may not factor invoices (`factoringPermissions`).
    error UnauthorizedFactoring(address caller);
    /// @notice `receiver`, named in place of the factorer, may not receive an advance
    ///         (`factoringPermissions`).
    error UnauthorizedReceiverAddress(address receiver);
    /// @notice The invoice is due after `latestDueDate`, the funding time plus `maxTimeToDueDate`.
    error DueDateTooFar(uint256 dueDate, uint256 latestDueDate);
    /// @notice The debtor has not accepted the invoice and `requireDebtorAcceptance` is on.
    error InvoiceNotAccepted();
    /// @notice The invoice's title asset is not in escrow and `requireTitleAssetEscrow` is on.
    error TitleAssetNotEscrowed();

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice V2.2 event: `factoringPermissions` changed. The zero address switches it off.
    event FactoringPermissionsChanged(address newAddress);
    /// @notice `maxAdvanceRateBps` changed. 0 switches it off.
    event MaxAdvanceRateChanged(uint16 maxAdvanceRateBps);
    /// @notice `maxTimeToDueDate` changed. 0 switches it off.
    event MaxTimeToDueDateChanged(uint256 maxTimeToDueDate);
    /// @notice `requireDebtorAcceptance` changed.
    event RequireDebtorAcceptanceChanged(bool required);
    /// @notice `requireTitleAssetEscrow` changed.
    event RequireTitleAssetEscrowChanged(bool required);
    /// @notice `defaultSpreadBps` changed.
    event DefaultSpreadChanged(uint16 spreadBps);
    /// @notice The spread of `factorer` was set (`isSet`) or cleared, so that it falls back to
    ///         `defaultSpreadBps`.
    event FactorerSpreadChanged(address indexed factorer, bool isSet, uint16 spreadBps);

    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------

    /// @dev A spread set for one factorer. `isSet` lets a factorer have a spread of 0.
    struct FactorerSpread {
        bool isSet;
        uint16 spreadBps;
    }

    /// @inheritdoc IUnderwriterModule
    address public immutable creditModule;

    /// @notice Who may be a factorer, and who may be named to receive an advance. Zero: anyone.
    Permissions public factoringPermissions;

    /// @notice The most `upfrontBps` the module returns, in bps. 0: no cap.
    uint16 public maxAdvanceRateBps;

    /// @notice Whether the debtor must have accepted the invoice (`isBinding`).
    bool public requireDebtorAcceptance;

    /// @notice Whether an invoice's title asset, if it has one, must be in escrow.
    bool public requireTitleAssetEscrow;

    /// @notice The spread of a factorer with none of its own, in bps a year.
    uint16 public defaultSpreadBps;

    /// @notice Longest time, in seconds, from the funding to the invoice's due date. 0: none.
    uint256 public maxTimeToDueDate;

    mapping(address => FactorerSpread) private _factorerSpreads;

    // ------------------------------------------------------------------
    // Construction and access
    // ------------------------------------------------------------------

    /// @param creditModule_ The invoice module this module serves. Immutable. Its pool must exist
    ///        before an owner call, not at construction, so the two can be deployed in either order.
    /// @param factoringPermissions_ The factoring permissions contract, or zero for none.
    constructor(address creditModule_, address factoringPermissions_) {
        if (creditModule_ == address(0)) revert ZeroAddress();
        creditModule = creditModule_;
        factoringPermissions = Permissions(factoringPermissions_);
    }

    modifier onlyOwner() {
        if (msg.sender != owner()) revert Unauthorized(msg.sender, PoolRoles.OWNER);
        _;
    }

    /// @notice The pool owner: `IPoolSettings.owner()` of the pool of `creditModule`.
    function owner() public view returns (address) {
        return IPoolSettings(IPoolCore(ICreditModule(creditModule).poolCore()).settings()).owner();
    }

    // ------------------------------------------------------------------
    // Underwriting
    // ------------------------------------------------------------------

    /// @inheritdoc IUnderwriterModule
    /// @dev Credit module only (`Unauthorized(caller, PoolRoles.CREDIT_MODULE)`). Decides with
    ///      `_decide`, reverts with the refusal's error data, then calls `_onAccept`.
    function underwrite(Request calldata request, bytes calldata data) external returns (Terms memory terms) {
        if (msg.sender != creditModule) revert Unauthorized(msg.sender, PoolRoles.CREDIT_MODULE);
        bytes memory refusal;
        (terms, refusal) = _decide(request, data);
        if (refusal.length != 0) {
            assembly ("memory-safe") {
                revert(add(refusal, 32), mload(refusal))
            }
        }
        _onAccept(request, data, terms);
    }

    /// @inheritdoc IUnderwriterModule
    /// @dev Makes the decision of `underwrite` with the same code (`_decide`).
    function previewUnderwrite(Request calldata request, bytes calldata data)
        external
        view
        returns (bool allowed, Terms memory terms, bytes memory refusal)
    {
        (terms, refusal) = _decide(request, data);
        allowed = refusal.length == 0;
        if (!allowed) delete terms;
    }

    /// @notice The spread `factorer` is charged at least: its own, if the owner set one, or
    ///         `defaultSpreadBps`.
    function spreadOf(address factorer) public view returns (uint16) {
        FactorerSpread memory s = _factorerSpreads[factorer];
        return s.isSet ? s.spreadBps : defaultSpreadBps;
    }

    /// @notice The spread set for `factorer`, if any.
    function factorerSpread(address factorer) external view returns (bool isSet, uint16 spreadBps) {
        FactorerSpread memory s = _factorerSpreads[factorer];
        return (s.isSet, s.spreadBps);
    }

    /// @dev The decision of `underwrite` and `previewUnderwrite`: the limits on the request, then
    ///      the module's own terms, then the limits on the terms. Returns the terms, or the error
    ///      data of the refusal (non-empty).
    function _decide(Request calldata request, bytes calldata data)
        internal
        view
        returns (Terms memory terms, bytes memory refusal)
    {
        refusal = _checkLimits(request);
        if (refusal.length != 0) return (terms, refusal);
        (terms, refusal) = _proposeTerms(request, data);
        if (refusal.length != 0) return (terms, refusal);
        terms = _boundTerms(request, terms);
    }

    /// @dev The limits on the request, in this order: the factorer's permission
    ///      (`UnauthorizedFactoring`), the receiver's (`UnauthorizedReceiverAddress`), the due
    ///      date (`DueDateTooFar`), the debtor's acceptance (`InvoiceNotAccepted`), the title
    ///      asset (`TitleAssetNotEscrowed`). Empty when none refuses.
    function _checkLimits(Request calldata request) internal view virtual returns (bytes memory refusal) {
        Permissions permissions = factoringPermissions;
        if (address(permissions) != address(0)) {
            if (!permissions.isAllowed(request.factorer)) {
                return abi.encodeWithSelector(UnauthorizedFactoring.selector, request.factorer);
            }
            // A receiver named in place of the factorer must be allowed too, as V2.2.
            if (request.receiver != request.factorer && !permissions.isAllowed(request.receiver)) {
                return abi.encodeWithSelector(UnauthorizedReceiverAddress.selector, request.receiver);
            }
        }

        IInvoiceProviderAdapterV3.Invoice calldata invoice = request.invoice;
        uint256 maxTime = maxTimeToDueDate;
        if (maxTime != 0) {
            uint256 latest = block.timestamp + maxTime;
            if (invoice.dueDate > latest) return abi.encodeWithSelector(DueDateTooFar.selector, invoice.dueDate, latest);
        }
        if (requireDebtorAcceptance && !invoice.isBinding) {
            return abi.encodeWithSelector(InvoiceNotAccepted.selector);
        }
        if (requireTitleAssetEscrow && invoice.titleAsset.token != address(0) && !invoice.titleAsset.isEscrowed) {
            return abi.encodeWithSelector(TitleAssetNotEscrowed.selector);
        }
    }

    /// @dev The limits on the terms: `upfrontBps` is capped at `maxAdvanceRateBps`, and
    ///      `spreadBps` is raised to `spreadOf(factorer)`.
    function _boundTerms(Request calldata request, Terms memory terms) internal view virtual returns (Terms memory) {
        uint16 maxAdvance = maxAdvanceRateBps;
        if (maxAdvance != 0 && terms.upfrontBps > maxAdvance) terms.upfrontBps = maxAdvance;
        uint16 minSpread = spreadOf(request.factorer);
        if (terms.spreadBps < minSpread) terms.spreadBps = minSpread;
        return terms;
    }

    /// @dev The module's own terms for a request that passed `_checkLimits`, or the error data
    ///      of its refusal. Must not revert on any `data`.
    function _proposeTerms(Request calldata request, bytes calldata data)
        internal
        view
        virtual
        returns (Terms memory terms, bytes memory refusal);

    /// @dev Called by `underwrite` once the request is accepted: what the decision uses up is
    ///      used up here. Nothing in the base.
    function _onAccept(Request calldata request, bytes calldata data, Terms memory terms) internal virtual {}

    // ------------------------------------------------------------------
    // Owner settings (immediate)
    // ------------------------------------------------------------------

    /// @notice Replaces the factoring permissions; the zero address switches the check off. Pool
    ///         owner only.
    function setFactoringPermissions(address newFactoringPermissions) external onlyOwner {
        factoringPermissions = Permissions(newFactoringPermissions);
        emit FactoringPermissionsChanged(newFactoringPermissions);
    }

    /// @notice Sets the cap on the advance rate returned, in bps; 0 switches it off. Pool owner
    ///         only. `ParameterOutOfBounds` above 10_000.
    function setMaxAdvanceRate(uint16 newMaxAdvanceRateBps) external onlyOwner {
        if (newMaxAdvanceRateBps > 10_000) {
            revert ParameterOutOfBounds("maxAdvanceRateBps", newMaxAdvanceRateBps, 0, 10_000);
        }
        maxAdvanceRateBps = newMaxAdvanceRateBps;
        emit MaxAdvanceRateChanged(newMaxAdvanceRateBps);
    }

    /// @notice Sets the longest time from funding to due date, in seconds; 0 switches it off.
    ///         Pool owner only.
    function setMaxTimeToDueDate(uint256 newMaxTimeToDueDate) external onlyOwner {
        maxTimeToDueDate = newMaxTimeToDueDate;
        emit MaxTimeToDueDateChanged(newMaxTimeToDueDate);
    }

    /// @notice Sets whether the debtor must have accepted the invoice. Pool owner only.
    function setRequireDebtorAcceptance(bool required) external onlyOwner {
        requireDebtorAcceptance = required;
        emit RequireDebtorAcceptanceChanged(required);
    }

    /// @notice Sets whether a title asset must be in escrow. Pool owner only.
    function setRequireTitleAssetEscrow(bool required) external onlyOwner {
        requireTitleAssetEscrow = required;
        emit RequireTitleAssetEscrowChanged(required);
    }

    /// @notice Sets the spread of factorers with none of their own, in bps a year. Pool owner only.
    function setDefaultSpread(uint16 newSpreadBps) external onlyOwner {
        defaultSpreadBps = newSpreadBps;
        emit DefaultSpreadChanged(newSpreadBps);
    }

    /// @notice Sets the spread of `factorer`, in bps a year, 0 included. Pool owner only.
    function setFactorerSpread(address factorer, uint16 spreadBps) external onlyOwner {
        _factorerSpreads[factorer] = FactorerSpread({isSet: true, spreadBps: spreadBps});
        emit FactorerSpreadChanged(factorer, true, spreadBps);
    }

    /// @notice Clears the spread of `factorer`, which falls back to `defaultSpreadBps`. Pool owner only.
    function clearFactorerSpread(address factorer) external onlyOwner {
        delete _factorerSpreads[factorer];
        emit FactorerSpreadChanged(factorer, false, 0);
    }
}
