// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title Shared V3 types
/// @notice The one type used by more than one V3 module. Every other enum, reason code and error
///         is declared by the module that owns it, so a new module adds its own without a change here.

/// @notice The two tranches of a pool. Every pool has a JUNIOR tranche. A single-tranche pool
///         is JUNIOR only: its holders take the first loss with no tranche beneath them, which
///         is what Junior means. Such a pool has no Senior capital, either because it has no
///         Senior vault (`seniorVault == address(0)`, for good) or because its Senior tranche
///         has not been opened yet (`IPoolSettings.seniorOpen`).
/// @dev Two tranches are fixed in the ABI because the waterfall (WaterfallMath) is defined for two:
///      one first-loss tranche under one protected tranche. With no Senior capital every rule
///      of the waterfall holds as written, with no special case: all interest and every loss
///      fall on Junior, the plan's `k` (`riskTransferBps`) moves nothing, and the Junior
///      minimum (`minJuniorRatioBps`) is met at any value, because drawn capital never
///      exceeds `J`.
enum Tranche {
    SENIOR,
    JUNIOR
}
