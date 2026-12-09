// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IDepositPermissions
/// @notice What a TrancheVault asks its deposit permissions contract. V2.2 asks one question
///         about one address (`Permissions.isAllowed(address)`). V3 asks about a deposit as a
///         whole, with its amount, so a pool owner can write rules V2.2 could not express: a
///         minimum or a maximum ticket, a cap per investor. Invariants: docs/v3/invariants.md
///         (ACL-1, ACL-2).
/// @dev Both functions are views and the vault is their `msg.sender`: a contract that serves
///      several vaults tells them apart by it, and can read the vault's balances to apply a cap.
///
///      A V2.2 `Permissions` contract does not implement `isDepositAllowed`. It is used behind an
///      adapter, built with the TrancheVault, that answers `isDepositAllowed` with
///      `isAllowed(caller) && isAllowed(receiver)` and forwards `isAllowed`. The wrapped
///      contract then sees the adapter as its caller, so one that keys its rules by caller (the
///      agreement version of `ComplianceDepositPermissions`) is configured for the adapter's
///      address.
///
///      There is no counterpart for exits: V3 has no redeem permissions (`ITrancheVault`,
///      "Exits are not gated").
interface IDepositPermissions {
    /// @notice Whether `caller` may put `assets` into the vault for shares minted to `receiver`.
    /// @dev Asked on every deposit, with the assets deposited (entry fee included), and on a
    ///      switch from Senior to Junior, by the Junior vault, with the value moved.
    /// @param caller Account that pays the assets, or whose Senior shares are converted.
    /// @param receiver Account the shares are minted to.
    /// @param assets Amount, in the vault's asset.
    function isDepositAllowed(address caller, address receiver, uint256 assets) external view returns (bool);

    /// @notice Whether `account` may hold the vault's shares. Asked for both sides of a share
    ///         transfer, which carries no amount. The V2.2 question, unchanged.
    function isAllowed(address account) external view returns (bool);
}
