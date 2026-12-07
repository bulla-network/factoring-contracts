// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Role} from "./V3Types.sol";

/// @title Shared V3 error catalog
/// @notice Errors raised by more than one V3 module. Every V3 module interface inherits this, so each
///         module's ABI carries the errors it can raise and a client can decode a revert from any
///         module with one ABI. Module-specific errors are declared on the module's own interface.
///         Full catalog with selectors: docs/v3/errors-and-events.md.
/// @dev Plan section 11.4: errors carry the bounds a client needs to correct its call. An error is
///      parameterless only where there is nothing to report.
interface IV3Errors {
    /// @notice `caller` does not hold `required`.
    error Unauthorized(address caller, Role required);

    /// @notice An address argument or configured address was zero where zero is not allowed.
    error ZeroAddress();

    /// @notice An amount argument was zero where zero is not allowed.
    error ZeroAmount();

    /// @notice The pool cannot pay out `requested` assets now.
    /// @param requested Assets the call needed.
    /// @param available Assets the pool could commit to this call. For `drawCapital` this is liquid
    ///        assets minus the amount reserved for redemption requests maturing on or before the
    ///        draw's expected maturity.
    /// @param nextMaturityDay Earliest day (unix timestamp / 1 days) holding an unsettled redemption
    ///        request, or 0 if the queue is empty.
    error InsufficientLiquidity(uint256 requested, uint256 available, uint256 nextMaturityDay);

    /// @notice The action would leave Junior first-loss cover below the pool minimum.
    /// @param currentBps `juniorCapital * 10_000 / deployedPrincipal` as it would be after the action.
    /// @param minBps The pool's `minJuniorRatioBps`.
    error SubordinationBreached(uint256 currentBps, uint256 minBps);

    /// @notice The redemption request has not reached its maturity.
    error NoticeNotMatured(uint256 requestId, uint64 matureAt, uint64 nowTs);

    /// @notice `account` failed a permissions check.
    /// @param account The rejected account.
    /// @param reasonCode A `ComplianceReason` code: which gate failed and in which role.
    /// @param requiredDocVersion The agreement version the permissions contract requires for this
    ///        vault, when the contract exposes `poolDocumentVersion(address)`; otherwise 0.
    error ComplianceRejected(address account, uint8 reasonCode, uint256 requiredDocVersion);

    /// @notice A configuration value is outside its allowed range.
    /// @param parameter Short ASCII name of the parameter, left-aligned (for example "noticePeriod").
    /// @param value The rejected value.
    /// @param min Lowest allowed value.
    /// @param max Highest allowed value.
    error ParameterOutOfBounds(bytes32 parameter, uint256 value, uint256 min, uint256 max);

    /// @notice A deadline or signature expiry has passed.
    error DeadlineExpired(uint256 deadline, uint256 nowTs);

    /// @notice A caller acting for `principal` named a `receiver` that is neither `principal` nor a
    ///         payout sink `principal` allowlisted (plan section 11.1).
    error ReceiverNotAllowed(address caller, address principal, address receiver);

    /// @notice The redemption request does not exist, or belongs to another vault.
    error RequestNotFound(uint256 requestId);

    /// @notice Nothing is claimable on this redemption request.
    error NothingToClaim(uint256 requestId);

    /// @notice The function exists for interface compatibility but is disabled.
    error FunctionNotSupported(bytes4 selector);
}
