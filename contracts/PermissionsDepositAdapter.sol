// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IDepositPermissions, ComplianceReasons} from "./interfaces/IDepositPermissions.sol";
import {IV3Errors} from "./interfaces/IV3Errors.sol";
import {Permissions} from "./Permissions.sol";

/// @title PermissionsDepositAdapter
/// @notice Puts a V2.2 `Permissions` contract behind `IDepositPermissions`, so a TrancheVault can
///         use it: `checkDeposit` is `isAllowed(caller) && isAllowed(receiver)` and
///         `checkHolder` is `isAllowed(account)`. A refusal carries `ComplianceReasons.UNSPECIFIED`.
/// @dev The wrapped contract sees this adapter as its caller, so one that keys its rules by
///      caller is configured for the adapter's address.
///
///      The checks never revert. A call to the wrapped contract that reverts, or that returns
///      anything but an ABI-encoded `true`, counts as a refusal. The vault reads these checks
///      in its ERC-4626 `maxDeposit`, which must not revert, and a refusal is the safe answer:
///      a deposit or a transfer the wrapped contract cannot vouch for does not go through.
contract PermissionsDepositAdapter is IDepositPermissions, IV3Errors {
    /// @notice The V2.2 permissions contract this adapter asks. Immutable.
    Permissions public immutable permissions;

    /// @param permissions_ The V2.2 `Permissions` contract to wrap. Non-zero.
    constructor(Permissions permissions_) {
        if (address(permissions_) == address(0)) revert ZeroAddress();
        permissions = permissions_;
    }

    /// @inheritdoc IDepositPermissions
    function checkDeposit(address caller, address receiver, uint256)
        external
        view
        returns (bool allowed, uint8 reason)
    {
        allowed = _isAllowed(caller) && _isAllowed(receiver);
        reason = allowed ? ComplianceReasons.NONE : ComplianceReasons.UNSPECIFIED;
    }

    /// @inheritdoc IDepositPermissions
    function checkHolder(address account) external view returns (bool allowed, uint8 reason) {
        allowed = _isAllowed(account);
        reason = allowed ? ComplianceReasons.NONE : ComplianceReasons.UNSPECIFIED;
    }

    /// @dev `permissions.isAllowed(account)`, with a revert or a malformed answer read as false.
    function _isAllowed(address account) private view returns (bool) {
        (bool success, bytes memory data) =
            address(permissions).staticcall(abi.encodeCall(Permissions.isAllowed, (account)));
        return success && data.length >= 32 && abi.decode(data, (uint256)) == 1;
    }
}
