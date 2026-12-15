// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IProtocolRegistry, ProtocolLimits} from "./interfaces/IProtocolRegistry.sol";
import {IV3Errors, PoolRoles} from "./interfaces/IV3Errors.sol";

/// @title ProtocolRegistry
/// @notice What is the same for every V3 pool, read by the pools in the call that uses it.
/// @dev The read side of `IProtocolRegistry` and the few Bulla DAO setters the tests need. The
///      full setter surface (a DAO handover among others) is defined with DEV-3257. Every view
///      is a plain storage read, so none reverts. Every value is kept within `ProtocolLimits`,
///      though a pool also caps what it reads.
contract ProtocolRegistry is IProtocolRegistry, IV3Errors {
    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice The protocol fee recipient became `recipient` (zero: none, balances stay in the escrows).
    event ProtocolFeeRecipientSet(address recipient);

    /// @notice The protocol fee on invoices became `aprBps` a year.
    event ProtocolFeeAprSet(uint16 aprBps);

    /// @notice The protocol's shares of tranche fees and of idle performance fees changed.
    event ProtocolFeeSharesSet(uint16 trancheFeeShareBps, uint16 performanceFeeShareBps);

    /// @notice Clones of `implementation` are allowed as credit modules, or no longer are.
    event CreditModuleImplementationAllowed(address indexed implementation, bool allowed);

    /// @notice Clones of `implementation` are allowed as idle vaults, or no longer are.
    event IdleVaultImplementationAllowed(address indexed implementation, bool allowed);

    // ------------------------------------------------------------------
    // Storage
    // ------------------------------------------------------------------

    address private immutable _bullaDao;
    address private _protocolFeeRecipient;
    uint16 private _protocolFeeAprBps;
    uint16 private _protocolTrancheFeeShareBps;
    uint16 private _protocolPerformanceFeeShareBps;
    mapping(address implementation => bool) private _creditModuleImplementationAllowed;
    mapping(address implementation => bool) private _idleVaultImplementationAllowed;

    /// @param bullaDao_ The Bulla DAO multisig. Non-zero.
    /// @param protocolFeeRecipient_ Payee of `Payees.PROTOCOL_FEE`; zero for none yet.
    /// @param protocolFeeAprBps_ At most `ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS`.
    /// @param protocolTrancheFeeShareBps_ At most `ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS`.
    /// @param protocolPerformanceFeeShareBps_ At most `ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS`.
    constructor(
        address bullaDao_,
        address protocolFeeRecipient_,
        uint16 protocolFeeAprBps_,
        uint16 protocolTrancheFeeShareBps_,
        uint16 protocolPerformanceFeeShareBps_
    ) {
        if (bullaDao_ == address(0)) revert ZeroAddress();
        _bullaDao = bullaDao_;
        _setProtocolFeeRecipient(protocolFeeRecipient_);
        _setProtocolFeeAprBps(protocolFeeAprBps_);
        _setProtocolFeeShares(protocolTrancheFeeShareBps_, protocolPerformanceFeeShareBps_);
    }

    modifier onlyBullaDao() {
        if (msg.sender != _bullaDao) revert Unauthorized(msg.sender, PoolRoles.BULLA_DAO);
        _;
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IProtocolRegistry
    function bullaDao() external view returns (address) {
        return _bullaDao;
    }

    /// @inheritdoc IProtocolRegistry
    function protocolFeeRecipient() external view returns (address) {
        return _protocolFeeRecipient;
    }

    /// @inheritdoc IProtocolRegistry
    function protocolFeeAprBps() external view returns (uint16) {
        return _protocolFeeAprBps;
    }

    /// @inheritdoc IProtocolRegistry
    function protocolTrancheFeeShareBps() external view returns (uint16) {
        return _protocolTrancheFeeShareBps;
    }

    /// @inheritdoc IProtocolRegistry
    function protocolPerformanceFeeShareBps() external view returns (uint16) {
        return _protocolPerformanceFeeShareBps;
    }

    /// @inheritdoc IProtocolRegistry
    function isCreditModuleImplementationAllowed(address implementation) external view returns (bool) {
        return _creditModuleImplementationAllowed[implementation];
    }

    /// @inheritdoc IProtocolRegistry
    function isIdleVaultImplementationAllowed(address implementation) external view returns (bool) {
        return _idleVaultImplementationAllowed[implementation];
    }

    // ------------------------------------------------------------------
    // Bulla DAO setters
    // ------------------------------------------------------------------

    /// @notice Sets the protocol fee recipient. Zero is allowed: the balances then stay in the escrows.
    function setProtocolFeeRecipient(address recipient) external onlyBullaDao {
        _setProtocolFeeRecipient(recipient);
    }

    /// @notice Sets the protocol fee on invoices. At most `ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS`.
    function setProtocolFeeAprBps(uint16 aprBps) external onlyBullaDao {
        _setProtocolFeeAprBps(aprBps);
    }

    /// @notice Sets the protocol's shares of tranche fees and of idle performance fees. Each at
    ///         most `ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS`.
    function setProtocolFeeShares(uint16 trancheFeeShareBps, uint16 performanceFeeShareBps) external onlyBullaDao {
        _setProtocolFeeShares(trancheFeeShareBps, performanceFeeShareBps);
    }

    /// @notice Allows or disallows clones of `implementation` as credit modules.
    function setCreditModuleImplementationAllowed(address implementation, bool allowed) external onlyBullaDao {
        if (implementation == address(0)) revert ZeroAddress();
        _creditModuleImplementationAllowed[implementation] = allowed;
        emit CreditModuleImplementationAllowed(implementation, allowed);
    }

    /// @notice Allows or disallows clones of `implementation` as idle vaults. A pool checks it
    ///         when it names an idle vault, so a vault already named stays where it is.
    function setIdleVaultImplementationAllowed(address implementation, bool allowed) external onlyBullaDao {
        if (implementation == address(0)) revert ZeroAddress();
        _idleVaultImplementationAllowed[implementation] = allowed;
        emit IdleVaultImplementationAllowed(implementation, allowed);
    }

    // ------------------------------------------------------------------
    // Internal
    // ------------------------------------------------------------------

    function _setProtocolFeeRecipient(address recipient) private {
        _protocolFeeRecipient = recipient;
        emit ProtocolFeeRecipientSet(recipient);
    }

    function _setProtocolFeeAprBps(uint16 aprBps) private {
        if (aprBps > ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS) {
            revert ParameterOutOfBounds("protocolFeeAprBps", aprBps, 0, ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS);
        }
        _protocolFeeAprBps = aprBps;
        emit ProtocolFeeAprSet(aprBps);
    }

    function _setProtocolFeeShares(uint16 trancheFeeShareBps, uint16 performanceFeeShareBps) private {
        if (trancheFeeShareBps > ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS) {
            revert ParameterOutOfBounds(
                "protocolTrancheFeeShareBps", trancheFeeShareBps, 0, ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS
            );
        }
        if (performanceFeeShareBps > ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS) {
            revert ParameterOutOfBounds(
                "protocolPerformanceFeeShareBps", performanceFeeShareBps, 0, ProtocolLimits.MAX_PROTOCOL_FEE_SHARE_BPS
            );
        }
        _protocolTrancheFeeShareBps = trancheFeeShareBps;
        _protocolPerformanceFeeShareBps = performanceFeeShareBps;
        emit ProtocolFeeSharesSet(trancheFeeShareBps, performanceFeeShareBps);
    }
}
