// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IV3Errors} from "./IV3Errors.sol";

/// @title IFeeEscrow
/// @notice Holds what a pool owes to the three parties it pays fees to: protocol fees, admin fees
///         and spread gains, and the insurer's premiums and recovery share. One per pool, a clone
///         wired by the factory to that pool's PoolCore and settings contract. Invariants: docs/v3/invariants.md,
///         group ESC.
/// @dev Why it exists. A contract that earns one of these amounts (a credit module, or PoolCore
///      for the tranche entry and exit fees and the idle performance fee) hands it to the escrow
///      in the call that books it and keeps no balance of its own. Two things follow:
///      - no contract of the pool transfers to a recipient it does not control. In particular not
///        inside the debtor's payment callback, where a recipient that cannot receive the token
///        would block the payment;
///      - a credit module's solvency statement has no fee terms, and the statement about fees is
///        made once, here, on a contract with no other job.
///
///      The escrow has no owner and no parameters, and knows nothing about fee kinds. It keeps
///      one balance per pool role, keyed by role id: one total for the whole pool, whichever
///      contract credited it. It is paid to the address the pool's settings contract names for that role at the
///      moment of the claim (`IPoolSettings.payeeOf`). The protocol fee recipient, the admin fee
///      recipient and the insurer are the pool roles. A role balance follows the role: when the
///      fee recipient or the insurer is replaced, the new holder also receives what the previous
///      one had not claimed, with no migration step.
///
///      It holds nothing for factorers: a kickback is a balance on the credit module that owes
///      it (`IInvoiceFactoringModule.kickbackBalance`).
///
///      Credit is atomic. `credit` pulls the tokens from its caller with `transferFrom` and
///      raises the balances in the same call; there is no way to send tokens first and assign them
///      later. Approval: immediately before calling `credit`, the caller approves the escrow on
///      the asset for exactly the total of that call. `credit` pulls exactly that total, so the
///      allowance is zero again when it returns. No contract of the pool gives the escrow a
///      standing allowance, and the escrow never grants one.
///
///      Anyone can credit a pool role, with their own tokens. Anyone can trigger a claim: the
///      destination is fixed by the role, never by the caller. The only contracts
///      the escrow calls are the asset, PoolCore and the pool's settings contract, so a credit
///      module cannot block a claim.
///      Money only moves one way: in from a creditor, out to a payee. A creditor cannot take a
///      credit back.
///
///      The escrow assumes an asset that transfers exactly the amount asked (no fee on transfer).
interface IFeeEscrow is IV3Errors {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice An amount credited to a role.
    struct RoleCredit {
        bytes32 role;
        uint256 amount;
    }

    // ------------------------------------------------------------------
    // Events (indexed by the subgraph)
    // ------------------------------------------------------------------

    /// @notice `creditor` credited `amount` to the pool role `role`.
    event PoolRoleCredited(address indexed creditor, bytes32 indexed role, uint256 amount);

    /// @notice The whole balance of the pool role `role` was paid to `payee`.
    event PoolRoleClaimed(bytes32 indexed role, address indexed payee, uint256 amount);

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice The pool's PoolCore. Immutable. The payee of every pool role is named by that
    ///         pool's settings contract (`IPoolCore.settings`, `IPoolSettings.payeeOf`).
    function poolCore() external view returns (address);

    /// @notice The pool's asset; the only token the escrow accounts for. Immutable.
    function asset() external view returns (address);

    /// @notice Unclaimed balance of the pool role `role`.
    function poolRoleBalance(bytes32 role) external view returns (uint256);

    /// @notice Sum of every pool role balance.
    function totalOwed() external view returns (uint256);

    // ------------------------------------------------------------------
    // Credit
    // ------------------------------------------------------------------

    /// @notice Pulls tokens from the caller and credits them to several pool roles, in one call.
    /// @dev Callable by anyone. Pulls the sum of all amounts from the caller with a single
    ///      `transferFrom`; the caller must have approved the escrow for that sum (see the
    ///      interface note on approval). Then raises `poolRoleBalance(role)` for each credit. An
    ///      entry with a zero amount is skipped and a call whose total is zero pulls nothing, so a
    ///      caller can pass what it computed without branching.
    /// @param poolRoleCredits Credits to pool roles (payee named by the pool's settings).
    /// @return total Assets pulled from the caller.
    function credit(RoleCredit[] calldata poolRoleCredits) external returns (uint256 total);

    // ------------------------------------------------------------------
    // Claim
    // ------------------------------------------------------------------

    /// @notice Pays the whole balance of the pool role `role` to the payee the pool's settings
    ///         contract names now.
    /// @dev Callable by anyone. Zeroes the balance before it reads the payee or transfers. Returns
    ///      0 when the balance is zero. Reverts `ZeroAddress` when there is no payee for
    ///      the role; the balance then stays until it does.
    /// @return amount Assets transferred.
    function claimPoolRole(bytes32 role) external returns (uint256 amount);
}

/// @title IPayeeSource
/// @notice Implemented by the pool's settings contract (`IPoolSettings`), which names the payee
///         of every pool role.
interface IPayeeSource {
    /// @notice Current payee of `role`, or zero if there is none.
    /// @dev Read by the escrow at every role claim. The answer may change over time (a new fee
    ///      recipient, a new insurer); the unclaimed balance follows it.
    function payeeOf(bytes32 role) external view returns (address);
}

/// @notice Role ids the V3.0 contracts credit. A later module may define its own.
library Payees {
    /// @dev Pool role. Bulla protocol fee on invoices and the protocol's share of the tranche entry
    ///      and exit fees and of the idle performance fee. Payee: `IProtocolRegistry.protocolFeeRecipient()`,
    ///      which `IPoolSettings.payeeOf` returns.
    bytes32 internal constant PROTOCOL_FEE = "PROTOCOL_FEE";
    /// @dev Pool role. Admin fee, spread gains and the admin's part of the tranche entry and exit
    ///      fees and of the idle performance fee. Payee: `IPoolSettings.adminFeeRecipient()`.
    bytes32 internal constant ADMIN_FEE = "ADMIN_FEE";
    /// @dev Pool role. Insurance premiums and the insurer's share of recoveries, from every credit
    ///      module that offers insurance. Payee: `IPoolSettings.insurer()`.
    bytes32 internal constant INSURER = "INSURER";
}
