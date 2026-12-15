// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";

/// @title IIdleVault
/// @notice Where one V3 pool parks the cash it is not lending: an ERC-4626 vault of the pool
///         asset that serves that pool alone. Invariants: docs/v3/invariants.md (SOL-8, SOL-9,
///         SOL-14, ACL-15, ACL-20).
/// @dev One idle vault per pool. An idle vault is an EIP-1167 clone of an implementation the
///      Bulla DAO allows (`IProtocolRegistry.isIdleVaultImplementationAllowed`), initialized for
///      one PoolCore. PoolCore accepts a vault only when `poolCore()` is itself
///      (`IPoolCore.setIdleVault`), so two pools never park cash in the same contract: the
///      balance of an idle vault is one pool's, and a loss, a shortfall or a freeze of one
///      pool's idle position reaches no other pool.
///
///      An implementation that places the cash in a venue shared with others (a lending market)
///      is still cloned once per pool: the clone holds that pool's position in the venue. A
///      vault that is not such a clone, a third party's shared vault in particular, cannot be a
///      pool's idle vault.
///
///      What PoolCore relies on beyond ERC-4626:
///      - only `poolCore()` deposits or mints, and only for itself: `maxDeposit` and `maxMint`
///        are 0 for every other receiver, and `deposit` and `mint` revert for every other
///        caller;
///      - `asset`, `balanceOf`, `convertToAssets`, `maxDeposit` and `maxWithdraw` do not revert,
///        since pool calls read them (`IPoolCore.availableLiquidity` among others);
///      - no call into the vault calls back into the pool (ACL-20).
interface IIdleVault is IERC4626 {
    /// @notice The PoolCore this vault serves. Set once, when the clone is initialized; never
    ///         zero afterwards and never changed.
    function poolCore() external view returns (address);
}
