// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IV3Errors} from "./IV3Errors.sol";

/// @title IFeeEscrow
/// @notice Holds everything a pool owes to a party that is not an investor: protocol fees, admin
///         fees and spread gains, the insurer's premiums and recovery share, and factorers'
///         kickbacks. One per pool, a clone wired by the factory to that pool's PoolCore.
///         Invariants: docs/v3/invariants.md, group ESC.
/// @dev Why it exists. A contract that earns one of these amounts (a credit module, or PoolCore
///      for the idle performance fee) hands it to the escrow in the call that books it and keeps
///      no balance of its own. Two things follow:
///      - no contract of the pool transfers to a recipient it does not control. In particular not
///        inside the debtor's payment callback, where a recipient that cannot receive the token
///        would block the payment;
///      - a credit module's solvency statement has no fee terms, and the statement about fees is
///        made once, here, on a contract with no other job.
///
///      The escrow has no owner and no parameters, and knows nothing about fee kinds. It keeps
///      three kinds of balance:
///      - a pool role balance, keyed by role id: one total for the whole pool, whichever contract
///        credited it. Paid to the address PoolCore names for that role at the moment of the claim
///        (`IPoolCore.payeeOf`). Protocol fees and admin fees are pool roles;
///      - a module role balance, keyed by (credit module, role id), for a role that exists only
///        inside one module. Paid to the address that module names at the moment of the claim.
///        The insurer is a module role;
///      - an account balance, keyed by address and paid to that address. Used for kickbacks.
///      A role balance follows the role: when the fee recipient or the insurer is replaced, the
///      new holder also receives what the previous one had not claimed, with no migration step.
///
///      Credit is atomic. `credit` pulls the tokens from its caller with `transferFrom` and
///      raises the balances in the same call; there is no way to send tokens first and assign them
///      later. Approval: immediately before calling `credit`, the caller approves the escrow on
///      the asset for exactly the total of that call. `credit` pulls exactly that total, so the
///      allowance is zero again when it returns. No contract of the pool gives the escrow a
///      standing allowance, and the escrow never grants one.
///
///      Anyone can credit a pool role or an account, with their own tokens. A module role is
///      credited only by that module. Anyone can trigger a claim: the destination is fixed by the
///      balance, never by the caller. Money only moves one way: in from a creditor, out to a
///      payee. A creditor cannot take a credit back.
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

    /// @notice An amount credited to an address.
    struct AccountCredit {
        address account;
        uint256 amount;
    }

    // ------------------------------------------------------------------
    // Events (indexed by the subgraph)
    // ------------------------------------------------------------------

    /// @notice `creditor` credited `amount` to the pool role `role`.
    event PoolRoleCredited(address indexed creditor, bytes32 indexed role, uint256 amount);

    /// @notice `module` credited `amount` to its own role `role`.
    event ModuleRoleCredited(address indexed module, bytes32 indexed role, uint256 amount);

    /// @notice `creditor` credited `amount` to `account`.
    event AccountCredited(address indexed creditor, address indexed account, uint256 amount);

    /// @notice The whole balance of the pool role `role` was paid to `payee`.
    event PoolRoleClaimed(bytes32 indexed role, address indexed payee, uint256 amount);

    /// @notice The whole balance of `module`'s role `role` was paid to `payee`.
    event ModuleRoleClaimed(address indexed module, bytes32 indexed role, address indexed payee, uint256 amount);

    /// @notice The whole balance of `account` was paid to it.
    event AccountClaimed(address indexed account, uint256 amount);

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice The pool's PoolCore, which names the payee of every pool role. Immutable.
    function poolCore() external view returns (address);

    /// @notice The pool's asset; the only token the escrow accounts for. Immutable.
    function asset() external view returns (address);

    /// @notice Unclaimed balance of the pool role `role`.
    function poolRoleBalance(bytes32 role) external view returns (uint256);

    /// @notice Unclaimed balance of `module`'s role `role`.
    function moduleRoleBalance(address module, bytes32 role) external view returns (uint256);

    /// @notice Unclaimed balance of `account`.
    function accountBalance(address account) external view returns (uint256);

    /// @notice Sum of every pool role balance, module role balance and account balance.
    function totalOwed() external view returns (uint256);

    // ------------------------------------------------------------------
    // Credit
    // ------------------------------------------------------------------

    /// @notice Pulls tokens from the caller and credits them to several balances, in one call.
    /// @dev Callable by anyone. Pulls the sum of all amounts from the caller with a single
    ///      `transferFrom`; the caller must have approved the escrow for that sum (see the
    ///      interface note on approval). Then raises `poolRoleBalance(role)` for each pool role
    ///      credit, `moduleRoleBalance(msg.sender, role)` for each module role credit, and
    ///      `accountBalance(account)` for each account credit. An entry with a zero amount is
    ///      skipped and a call whose total is zero pulls nothing, so a caller can pass what it
    ///      computed without branching. Reverts `ZeroAddress` for an account credit to the zero
    ///      address.
    /// @param poolRoleCredits Credits to pool roles (payee named by PoolCore).
    /// @param moduleRoleCredits Credits to the caller's own module roles (payee named by the caller).
    /// @param accountCredits Credits to addresses.
    /// @return total Assets pulled from the caller.
    function credit(
        RoleCredit[] calldata poolRoleCredits,
        RoleCredit[] calldata moduleRoleCredits,
        AccountCredit[] calldata accountCredits
    ) external returns (uint256 total);

    // ------------------------------------------------------------------
    // Claim
    // ------------------------------------------------------------------

    /// @notice Pays the whole balance of the pool role `role` to the payee PoolCore names now.
    /// @dev Callable by anyone. Zeroes the balance before it calls PoolCore or transfers. Returns
    ///      0 when the balance is zero. Reverts `ZeroAddress` when PoolCore names no payee for
    ///      the role; the balance then stays until it does.
    /// @return amount Assets transferred.
    function claimPoolRole(bytes32 role) external returns (uint256 amount);

    /// @notice Pays the whole balance of `module`'s role `role` to the payee `module` names now.
    /// @dev Callable by anyone. Zeroes the balance before it calls `module` or transfers. Returns
    ///      0 when the balance is zero. Reverts `ZeroAddress` when `module` names no payee; the
    ///      balance then stays until it does.
    /// @return amount Assets transferred.
    function claimModuleRole(address module, bytes32 role) external returns (uint256 amount);

    /// @notice Pays the whole balance of `account` to `account`.
    /// @dev Callable by anyone. Returns 0 without reverting when the balance is zero.
    /// @return amount Assets transferred.
    function claimAccount(address account) external returns (uint256 amount);
}

/// @title IPayeeSource
/// @notice Implemented by PoolCore for pool roles and by a credit module for its own roles.
interface IPayeeSource {
    /// @notice Current payee of `role`, or zero if there is none.
    /// @dev Read by the escrow at every role claim. The answer may change over time (a new fee
    ///      recipient, a new insurer); the unclaimed balance follows it.
    function payeeOf(bytes32 role) external view returns (address);
}

/// @notice Role ids the V3.0 contracts credit. A later module may define its own.
library Payees {
    /// @dev Pool role. Bulla protocol fee. Payee: `IPoolCore.protocolFeeRecipient()`.
    bytes32 internal constant PROTOCOL_FEE = "PROTOCOL_FEE";
    /// @dev Pool role. Admin fee, spread gains and the idle performance fee. Payee:
    ///      `IPoolCore.adminFeeRecipient()`.
    bytes32 internal constant ADMIN_FEE = "ADMIN_FEE";
    /// @dev Module role. Insurance premiums and the insurer's share of recoveries. Payee: the
    ///      crediting module's insurer.
    bytes32 internal constant INSURER = "INSURER";
}
