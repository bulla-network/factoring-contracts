// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IV3Errors} from "./IV3Errors.sol";

/// @title IFeeEscrow
/// @notice Holds everything a pool owes to a party that is not an investor: protocol fees, admin
///         fees and spread gains, the insurer's premiums and recovery share, and factorers'
///         kickbacks. One per pool, a clone wired by the factory. Invariants: docs/v3/invariants.md,
///         group ESC.
/// @dev Why it exists. A contract that earns one of these amounts (a "source": a credit module, or
///      PoolCore for the idle performance fee) transfers it here in the call that books it and
///      keeps no balance of its own. Two things follow:
///      - a source never transfers to a recipient it does not control. In particular not inside
///        the debtor's payment callback, where a recipient that cannot receive the token would
///        block the payment;
///      - a source's own solvency statement has no fee terms, and the statement about fees is
///        made once, here, on a contract with no other job.
///
///      The escrow has no owner, no roles and no parameters, and knows nothing about fee kinds. It
///      keeps two kinds of balance:
///      - a role balance, keyed by (source, role id). It is paid to whoever the source names as
///        the payee of that role at the moment of the claim (`IFeeEscrowSource.payeeOf`). Changing
///        a recipient therefore carries the unclaimed balance over to the new one, with no
///        migration step;
///      - an account balance, keyed by address, paid to that address. Used for kickbacks.
///
///      Anyone can credit: a credit pulls the tokens from the caller, and a role credit is always
///      keyed by the caller, so a source cannot add to, or redirect, another source's balance.
///      Anyone can trigger a claim: the destination is fixed by the balance, never by the caller.
///      Money only moves one way: in from a source, out to a payee. A source cannot take a credit
///      back.
///
///      The escrow assumes an asset that transfers exactly the amount asked (no fee on transfer).
interface IFeeEscrow is IV3Errors {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice An amount credited to a role of the calling source.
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

    /// @notice `source` credited `amount` to its role `role`.
    event RoleCredited(address indexed source, bytes32 indexed role, uint256 amount);

    /// @notice `source` credited `amount` to `account`.
    event AccountCredited(address indexed source, address indexed account, uint256 amount);

    /// @notice The whole balance of (`source`, `role`) was paid to `payee`.
    event RoleClaimed(address indexed source, bytes32 indexed role, address indexed payee, uint256 amount);

    /// @notice The whole balance of `account` was paid to it.
    event AccountClaimed(address indexed account, uint256 amount);

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice The pool's asset; the only token the escrow accounts for. Immutable.
    function asset() external view returns (address);

    /// @notice Unclaimed balance of `role` for `source`.
    function roleBalance(address source, bytes32 role) external view returns (uint256);

    /// @notice Unclaimed balance of `account`.
    function accountBalance(address account) external view returns (uint256);

    /// @notice Sum of every role balance and every account balance.
    function totalOwed() external view returns (uint256);

    /// @notice Address a claim of (`source`, `role`) would pay now: `IFeeEscrowSource(source).payeeOf(role)`.
    function payeeOf(address source, bytes32 role) external view returns (address);

    // ------------------------------------------------------------------
    // Credit
    // ------------------------------------------------------------------

    /// @notice Credits several balances with one token transfer.
    /// @dev Callable by anyone. Pulls the sum of all amounts from the caller in a single
    ///      `transferFrom`, then raises `roleBalance(msg.sender, role)` for each role credit and
    ///      `accountBalance(account)` for each account credit. An entry with a zero amount is
    ///      skipped and a call whose total is zero transfers nothing, so a source can pass what it
    ///      computed without branching. Reverts `ZeroAddress` for an account credit to the zero
    ///      address.
    /// @return total Assets pulled from the caller.
    function credit(RoleCredit[] calldata roleCredits, AccountCredit[] calldata accountCredits)
        external
        returns (uint256 total);

    // ------------------------------------------------------------------
    // Claim
    // ------------------------------------------------------------------

    /// @notice Pays the whole balance of (`source`, `role`) to the payee the source names now.
    /// @dev Callable by anyone. Zeroes the balance before it calls the source or transfers.
    ///      Returns 0 without calling the source when the balance is zero. Reverts `ZeroAddress`
    ///      when the source names no payee; the balance then stays until it names one.
    /// @return amount Assets transferred.
    function claimRole(address source, bytes32 role) external returns (uint256 amount);

    /// @notice Pays the whole balance of `account` to `account`.
    /// @dev Callable by anyone. Returns 0 without reverting when the balance is zero.
    /// @return amount Assets transferred.
    function claimAccount(address account) external returns (uint256 amount);
}

/// @title IFeeEscrowSource
/// @notice What a contract that credits role balances in an `IFeeEscrow` must answer.
interface IFeeEscrowSource {
    /// @notice Current payee of `role` for this source, or zero if there is none.
    /// @dev Read by the escrow at every `claimRole`. The answer may change over time (a new fee
    ///      recipient, a new insurer); the unclaimed balance follows it.
    function payeeOf(bytes32 role) external view returns (address);
}

/// @notice Role ids the V3.0 sources credit. A later source may define its own.
library Payees {
    /// @dev Bulla protocol fee. Payee: `IPoolCore.protocolFeeRecipient()`.
    bytes32 internal constant PROTOCOL_FEE = "PROTOCOL_FEE";
    /// @dev Admin fee, spread gains and the idle performance fee. Payee: `IPoolCore.adminFeeRecipient()`.
    bytes32 internal constant ADMIN_FEE = "ADMIN_FEE";
    /// @dev Insurance premiums and the insurer's share of recoveries. Payee: the credit module's insurer.
    bytes32 internal constant INSURER = "INSURER";
}
