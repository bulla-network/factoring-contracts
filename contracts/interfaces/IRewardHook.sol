// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IRewardHook
/// @notice Notification a TrancheVault sends on every share balance change, so an external reward
///         module can attribute streamed rewards to holders. Plan sections 3 and 5.
/// @dev The vault calls the hook only when its immutable `rewardHook` is non-zero (the pool
///      has a reward distributor); otherwise no call is made.
interface IRewardHook {
    /// @notice Called by a TrancheVault on every mint, transfer between holders and burn,
    ///         including the settlement burn of the shares of a redemption request.
    /// @dev Called BEFORE balances and total supply change, so the hook reads the pre-change
    ///      `balanceOf(from)`, `balanceOf(to)` and `totalSupply()` of the calling vault and checkpoints
    ///      both accounts against them. The vault is `msg.sender`; a hook serving two vaults tells
    ///      them apart by it. A revert in the hook reverts the share movement.
    ///
    ///      Shares in a redemption request. `requestRedeem` moves the shares from their owner
    ///      into the vault's own balance and `cancelRedeemRequest` moves them back (ERC-7540
    ///      custody). The vault makes no hook call for either move, and reports the settlement
    ///      burn as a burn from the request's owner (`from == owner`, `to == address(0)`). For
    ///      the hook, a share in a request therefore never leaves its owner: it keeps earning
    ///      for the owner until it is burned, and the vault's own address never appears as
    ///      `from` or `to`. A hook that reads `balanceOf(owner)` on the vault must add
    ///      `ITrancheVault.escrowedShares(owner)` to it.
    /// @param from Sender of the shares; zero on a mint.
    /// @param to Receiver of the shares; zero on a burn.
    /// @param amount Shares moved.
    function onShareBalanceChanged(address from, address to, uint256 amount) external;
}
