// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title Shared V3 types
/// @notice Enums and constants used by more than one V3 interface. Spec: docs/v3/README.md.
/// @dev Nothing in this file has storage or bytecode. Appending a member to an enum is an interface
///      change and goes through a PR against this file until the audit freeze (DEV-3261).

/// @notice How realized interest is paid. Immutable per pool (plan section 5).
/// @dev ACCUMULATING: `rewardDistributor == address(0)`; realized interest raises tranche capital.
///      DISTRIBUTING: `rewardDistributor != address(0)`; realized interest is sent to the distributor.
enum YieldMode {
    ACCUMULATING,
    DISTRIBUTING
}

/// @notice The two tranches of a pool. A single-tranche pool has SENIOR only: `juniorVault == address(0)`,
///         `riskTransferBps == 0` (the plan's `k`) and `minJuniorRatioBps == 0`.
enum Tranche {
    SENIOR,
    JUNIOR
}

/// @notice Lifecycle of a credit module on a PoolCore (plan section 10, "ICreditModule list").
/// @dev NONE -> PENDING (proposed, timelocked) -> ACTIVE <-> PAUSED. A PAUSED module cannot draw but
///      can still return capital, realize losses and recover losses. A module is never removed.
enum CreditModuleStatus {
    NONE,
    PENDING,
    ACTIVE,
    PAUSED
}

/// @notice Role named in `IV3Errors.Unauthorized`, so a client can tell which key it is missing.
enum Role {
    OWNER, // pool owner, stored on PoolCore
    BULLA_DAO, // protocol multisig, stored on PoolCore
    UNDERWRITER, // per credit module
    POOL_CORE, // the pool's PoolCore
    TRANCHE_VAULT, // one of the pool's TrancheVaults
    REDEMPTION_QUEUE, // the pool's redemption queue
    CREDIT_MODULE, // a credit module registered on the PoolCore
    CONTROLLER_OR_OPERATOR, // the request's controller, or an operator the controller approved
    OWNER_OR_OPERATOR, // the share owner, an operator the owner approved, or a spender with allowance
    COMPOUNDER // an auto-compounder the pool owner allowlisted on the RewardDistributor
}

/// @notice Why capital of a tranche changed; carried by `IPoolCore.TrancheCapitalChanged`.
enum CapitalChangeReason {
    DEPOSIT,
    REDEMPTION_SETTLED,
    INTEREST,
    IDLE_YIELD,
    LOSS,
    RECOVERY
}

/// @notice Why a redemption request was cancelled; carried by `IRedemptionQueueV3.RedeemRequestCancelled`.
enum CancelReason {
    BY_CONTROLLER, // the controller or its operator called `cancelRedeemRequest`
    REDEEM_PERMISSION_REVOKED // the owner failed `redeemPermissions` when the request came up for settlement
}

/// @notice `reasonCode` values of `IV3Errors.ComplianceRejected`. FactoringLens preflight views
///         (`canDeposit`, `canFundInvoice`) return the same codes, plus codes from 32 upward that
///         DEV-3257 defines for non-compliance failures.
/// @dev The code names the gate that failed and the role of the rejected account. The V2.2
///      `Permissions.isAllowed(address) returns (bool)` interface carries no finer reason. PROVISIONAL(G9).
library ComplianceReason {
    uint8 internal constant NONE = 0;
    uint8 internal constant DEPOSIT_CALLER = 1;
    uint8 internal constant DEPOSIT_RECEIVER = 2;
    uint8 internal constant REDEEM_CALLER = 3;
    uint8 internal constant REDEEM_OWNER = 4;
    uint8 internal constant REDEEM_RECEIVER = 5;
    uint8 internal constant TRANSFER_FROM = 6;
    uint8 internal constant TRANSFER_TO = 7;
    uint8 internal constant FACTORING_CALLER = 8;
    uint8 internal constant FACTORING_RECEIVER = 9;
}
