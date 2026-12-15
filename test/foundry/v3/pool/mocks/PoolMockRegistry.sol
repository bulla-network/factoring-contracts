// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IProtocolRegistry} from "contracts/interfaces/IProtocolRegistry.sol";

/// @notice Stand-in for the protocol registry (DEV-3257): settable values and allowlists.
contract PoolMockRegistry is IProtocolRegistry {
    address public bullaDao;
    address public protocolFeeRecipient;
    uint16 public protocolFeeAprBps;
    uint16 public protocolTrancheFeeShareBps;
    uint16 public protocolPerformanceFeeShareBps;
    mapping(address => bool) public isCreditModuleImplementationAllowed;
    mapping(address => bool) public isIdleVaultImplementationAllowed;

    constructor(address dao, address feeRecipient) {
        bullaDao = dao;
        protocolFeeRecipient = feeRecipient;
    }

    function setProtocolFeeRecipient(address a) external {
        protocolFeeRecipient = a;
    }

    function setShares(uint16 trancheShareBps, uint16 performanceShareBps) external {
        protocolTrancheFeeShareBps = trancheShareBps;
        protocolPerformanceFeeShareBps = performanceShareBps;
    }

    function allowCreditModuleImplementation(address impl, bool allowed) external {
        isCreditModuleImplementationAllowed[impl] = allowed;
    }

    function allowIdleVaultImplementation(address impl, bool allowed) external {
        isIdleVaultImplementationAllowed[impl] = allowed;
    }
}
