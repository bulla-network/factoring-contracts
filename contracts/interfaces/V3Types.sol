// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title Shared V3 types
/// @notice The one type used by more than one V3 module. Every other enum, reason code and error
///         is declared by the module that owns it, so a new module adds its own without a change here.

/// @notice The two tranches of a pool. A single-tranche pool has SENIOR only: `juniorVault == address(0)`,
///         `riskTransferBps == 0` (the plan's `k`) and `minJuniorRatioBps == 0`.
/// @dev Two tranches are fixed in the ABI because the waterfall (WaterfallMath) is defined for two:
///      one first-loss tranche under one protected tranche.
enum Tranche {
    SENIOR,
    JUNIOR
}
