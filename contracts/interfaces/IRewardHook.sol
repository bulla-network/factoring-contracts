// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IRewardHook
/// @notice Notification a TrancheVault sends on every share balance change, so an external reward
///         module can attribute streamed rewards to holders. Plan sections 3 and 5.
/// @dev The vault calls the hook only when its immutable `rewardHook` is non-zero (the pool
///      has a reward distributor); otherwise no call is made.
interface IRewardHook {
    /// @notice Called by a TrancheVault inside `_update`, on mint, transfer and burn, including the
    ///         settlement burn of locked shares.
    /// @dev Called BEFORE balances and total supply change, so the hook reads the pre-change
    ///      `balanceOf(from)`, `balanceOf(to)` and `totalSupply()` of the calling vault and checkpoints
    ///      both accounts against them. The vault is `msg.sender`; a hook serving two vaults tells
    ///      them apart by it. A revert in the hook reverts the share movement.
    ///
    ///      `requestRedeem` and `cancelRedeemRequest` move no balance (queued shares stay in
    ///      `balanceOf(owner)` under `lockedShares`), so they make no hook call and locked shares
    ///      keep earning until the settlement burn.
    /// @param from Sender of the shares; zero on a mint.
    /// @param to Receiver of the shares; zero on a burn.
    /// @param amount Shares moved.
    function onShareBalanceChanged(address from, address to, uint256 amount) external;
}
