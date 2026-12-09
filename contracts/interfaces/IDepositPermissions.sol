// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IDepositPermissions
/// @notice What a TrancheVault asks its deposit permissions contract. V2.2 asks one question
///         about one address and gets a yes or a no (`Permissions.isAllowed(address)`). V3 asks
///         about a deposit as a whole, with its amount, so a pool owner can write rules V2.2
///         could not express (a minimum or a maximum ticket, a cap per investor), and it gets a
///         reason with every refusal. Invariants: docs/v3/invariants.md (ACL-1, ACL-2).
/// @dev Both functions are views and the vault is their `msg.sender`: a contract that serves
///      several vaults tells them apart by it, and can read the vault's balances to apply a cap.
///
///      Reasons. Each answer is `allowed` and a `ComplianceReasons` code. The vault acts on
///      `allowed` alone and passes the code on unchanged, in `ITrancheVault.ComplianceRejected`
///      and in its own check views, so a client learns why a deposit or a transfer was refused
///      (sanctions, no verification, agreement not signed, amount outside the limits) without
///      knowing which permissions contract the pool uses. The code is `NONE` when `allowed` is
///      true.
///
///      A V2.2 `Permissions` contract does not implement this interface. It is used behind an
///      adapter, built with the TrancheVault, that answers `checkDeposit` with
///      `isAllowed(caller) && isAllowed(receiver)` and `checkHolder` with `isAllowed(account)`.
///      A V2.2 contract gives no reason, so the adapter's code for a refusal is `UNSPECIFIED`.
///      The wrapped contract sees the adapter as its caller, so one that keys its rules by
///      caller (the agreement version of `ComplianceDepositPermissions`) is configured for the
///      adapter's address.
///
///      There is no counterpart for exits: V3 has no redeem permissions (`ITrancheVault`,
///      "Exits are not gated").
interface IDepositPermissions {
    /// @notice Whether `caller` may put `assets` into the vault for shares minted to `receiver`,
    ///         and why not.
    /// @dev Asked on every deposit, with the assets deposited (entry fee included), and on
    ///      every switch into the vault, with the capital moved: by the Junior vault in a switch
    ///      from Senior to Junior; by the Senior vault when a switch from Junior to Senior is
    ///      requested and again when it settles, with the request's controller as both caller
    ///      and receiver.
    /// @param caller Account that pays the assets, or whose shares of the other tranche are
    ///        converted.
    /// @param receiver Account the shares are minted to.
    /// @param assets Amount, in the vault's asset.
    /// @return allowed True when the deposit may go ahead.
    /// @return reason A `ComplianceReasons` code: `NONE` when `allowed`, otherwise why not.
    function checkDeposit(address caller, address receiver, uint256 assets)
        external
        view
        returns (bool allowed, uint8 reason);

    /// @notice Whether `account` may hold the vault's shares, and why not. Asked for both sides
    ///         of a share transfer, which carries no amount. The V2.2 question, with a reason.
    /// @return allowed True when `account` may hold shares.
    /// @return reason A `ComplianceReasons` code: `NONE` when `allowed`, otherwise why not.
    function checkHolder(address account) external view returns (bool allowed, uint8 reason);
}

/// @notice Reason codes a permissions contract returns with a refusal. Codes 1 to 127 are fixed
///         here so that every client reads them the same way; a permissions contract with a
///         rule of its own uses a code from 128 up and documents it.
library ComplianceReasons {
    /// @dev Allowed: there is nothing to report.
    uint8 internal constant NONE = 0;
    /// @dev Refused, and the contract gives no reason (a V2.2 `Permissions` contract behind the
    ///      adapter).
    uint8 internal constant UNSPECIFIED = 1;
    /// @dev The account is not verified: no KYC, or not on the pool's allowlist.
    uint8 internal constant NOT_VERIFIED = 2;
    /// @dev The account is on a sanctions list.
    uint8 internal constant SANCTIONED = 3;
    /// @dev The account has not signed the agreement version the pool requires.
    uint8 internal constant AGREEMENT_NOT_SIGNED = 4;
    /// @dev The amount is below the pool's minimum.
    uint8 internal constant AMOUNT_BELOW_MINIMUM = 5;
    /// @dev The amount, or the position it would give the receiver, is above the pool's maximum.
    uint8 internal constant AMOUNT_ABOVE_MAXIMUM = 6;
}
