// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IDepositPermissions, ComplianceReasons} from "contracts/interfaces/IDepositPermissions.sol";

/// @notice Stand-in for the deposit permissions: everyone allowed unless denied, with a reason.
contract PoolMockDepositPermissions is IDepositPermissions {
    mapping(address => uint8) public deniedReason;
    uint256 public documentVersion;

    function deny(address account, uint8 reason) external {
        deniedReason[account] = reason;
    }

    function allow(address account) external {
        deniedReason[account] = ComplianceReasons.NONE;
    }

    function setDocumentVersion(uint256 v) external {
        documentVersion = v;
    }

    function poolDocumentVersion(address) external view returns (uint256) {
        return documentVersion;
    }

    function checkDeposit(address caller, address receiver, uint256) external view returns (bool, uint8) {
        if (deniedReason[caller] != 0) return (false, deniedReason[caller]);
        if (deniedReason[receiver] != 0) return (false, deniedReason[receiver]);
        return (true, ComplianceReasons.NONE);
    }

    function checkHolder(address account) external view returns (bool, uint8) {
        uint8 r = deniedReason[account];
        return (r == 0, r);
    }
}
