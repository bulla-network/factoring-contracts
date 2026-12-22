// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IUnderwriterModule} from "../interfaces/IUnderwriterModule.sol";
import {IInvoiceProviderAdapterV3} from "../interfaces/IInvoiceProviderAdapterV3.sol";
import {ICreditModule} from "../interfaces/ICreditModule.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {IV3Errors, PoolRoles} from "../interfaces/IV3Errors.sol";
import {Permissions} from "../Permissions.sol";

/// @title UnderwriterModuleBase
/// @notice An underwriter module that stores no approval: it funds every invoice that passes the
///         pool owner's settings, at `maxUpfrontBps` and the factorer's spread. Usable as it is.
/// @dev The pool owner sets everything, with immediate effect. A module that adds its own
///      decision overrides `_proposeTerms` and `_onAccept`.
contract UnderwriterModuleBase is IUnderwriterModule, IV3Errors {
    error UnauthorizedFactoring(address caller);
    error UnauthorizedReceiverAddress(address receiver);
    error DueDateTooFar(uint256 dueDate, uint256 latestDueDate);
    error InvoiceNotAccepted();

    event FactoringPermissionsChanged(address newAddress);
    event MaxUpfrontBpsChanged(uint16 maxUpfrontBps);
    event MaxTimeToDueDateChanged(uint256 maxTimeToDueDate);
    event RequireDebtorAcceptanceChanged(bool required);
    event FactorerSpreadChanged(address indexed factorer, uint16 spreadBps);

    /// @inheritdoc IUnderwriterModule
    address public immutable creditModule;

    /// @notice Who may factor, and who may receive an advance in a factorer's place. Zero: anyone.
    Permissions public factoringPermissions;

    /// @notice The most the pool advances on an invoice, in bps of its value. 1 to 10_000.
    uint16 public maxUpfrontBps;

    /// @notice Whether the debtor must have accepted the invoice.
    bool public requireDebtorAcceptance;

    /// @notice Longest time from funding to the due date, in seconds. 0: no limit.
    uint256 public maxTimeToDueDate;

    /// @notice The least spread a factorer is charged, in bps a year.
    mapping(address factorer => uint16) public spreadOf;

    constructor(address creditModule_, address factoringPermissions_, uint16 maxUpfrontBps_) {
        if (creditModule_ == address(0)) revert ZeroAddress();
        _checkUpfront(maxUpfrontBps_);
        creditModule = creditModule_;
        factoringPermissions = Permissions(factoringPermissions_);
        maxUpfrontBps = maxUpfrontBps_;
    }

    modifier onlyOwner() {
        if (msg.sender != owner()) revert Unauthorized(msg.sender, PoolRoles.OWNER);
        _;
    }

    /// @notice The owner of the pool of `creditModule`.
    function owner() public view returns (address) {
        return IPoolSettings(IPoolCore(ICreditModule(creditModule).poolCore()).settings()).owner();
    }

    /// @inheritdoc IUnderwriterModule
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
    function previewUnderwrite(Request calldata request, bytes calldata data)
        external
        view
        returns (bool allowed, Terms memory terms, bytes memory refusal)
    {
        (terms, refusal) = _decide(request, data);
        allowed = refusal.length == 0;
        if (!allowed) delete terms;
    }

    /// @dev The one decision behind `underwrite` and `previewUnderwrite`: the terms, or the
    ///      error data of the refusal.
    function _decide(Request calldata request, bytes calldata data)
        internal
        view
        returns (Terms memory terms, bytes memory refusal)
    {
        refusal = _checkRequest(request);
        if (refusal.length != 0) return (terms, refusal);
        (terms, refusal) = _proposeTerms(request, data);
        if (refusal.length != 0) return (terms, refusal);

        if (terms.upfrontBps > maxUpfrontBps) terms.upfrontBps = maxUpfrontBps;
        uint16 minSpread = spreadOf[request.factorer];
        if (terms.spreadBps < minSpread) terms.spreadBps = minSpread;
    }

    function _checkRequest(Request calldata request) private view returns (bytes memory refusal) {
        Permissions permissions = factoringPermissions;
        if (address(permissions) != address(0)) {
            if (!permissions.isAllowed(request.factorer)) {
                return abi.encodeWithSelector(UnauthorizedFactoring.selector, request.factorer);
            }
            if (request.receiver != request.factorer && !permissions.isAllowed(request.receiver)) {
                return abi.encodeWithSelector(UnauthorizedReceiverAddress.selector, request.receiver);
            }
        }

        IInvoiceProviderAdapterV3.Invoice calldata invoice = request.invoice;
        uint256 maxTime = maxTimeToDueDate;
        if (maxTime != 0 && invoice.dueDate > block.timestamp + maxTime) {
            return abi.encodeWithSelector(DueDateTooFar.selector, invoice.dueDate, block.timestamp + maxTime);
        }
        if (requireDebtorAcceptance && !invoice.isBinding) {
            return abi.encodeWithSelector(InvoiceNotAccepted.selector);
        }
    }

    /// @dev The terms before the cap and the spread floor, or the error data of a refusal. Must
    ///      not revert on any `data`.
    function _proposeTerms(Request calldata, bytes calldata)
        internal
        view
        virtual
        returns (Terms memory terms, bytes memory refusal)
    {
        terms.upfrontBps = maxUpfrontBps;
        return (terms, refusal);
    }

    /// @dev Called by `underwrite` after it accepts. Reverts with the funding if the funding fails.
    function _onAccept(Request calldata request, bytes calldata data, Terms memory terms) internal virtual {}

    function setFactoringPermissions(address newFactoringPermissions) external onlyOwner {
        factoringPermissions = Permissions(newFactoringPermissions);
        emit FactoringPermissionsChanged(newFactoringPermissions);
    }

    function setMaxUpfrontBps(uint16 newMaxUpfrontBps) external onlyOwner {
        _checkUpfront(newMaxUpfrontBps);
        maxUpfrontBps = newMaxUpfrontBps;
        emit MaxUpfrontBpsChanged(newMaxUpfrontBps);
    }

    function setMaxTimeToDueDate(uint256 newMaxTimeToDueDate) external onlyOwner {
        maxTimeToDueDate = newMaxTimeToDueDate;
        emit MaxTimeToDueDateChanged(newMaxTimeToDueDate);
    }

    function setRequireDebtorAcceptance(bool required) external onlyOwner {
        requireDebtorAcceptance = required;
        emit RequireDebtorAcceptanceChanged(required);
    }

    function setFactorerSpread(address factorer, uint16 spreadBps) external onlyOwner {
        spreadOf[factorer] = spreadBps;
        emit FactorerSpreadChanged(factorer, spreadBps);
    }

    function _checkUpfront(uint16 bps) private pure {
        if (bps == 0 || bps > 10_000) revert ParameterOutOfBounds("maxUpfrontBps", bps, 1, 10_000);
    }
}
