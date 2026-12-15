// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

/// @title PoolWaterfall
/// @notice The tranche capital arithmetic of PoolCore, in one place: the interest split, the loss
///         allocation and the order in which a recovery restores losses. Pure functions only.
/// @dev Stand-in for `WaterfallMath` (DEV-3249), which replaces this library when the Senior
///      tranche is added. While a pool is Junior only (`S == 0`) every function gives Junior all
///      interest, every loss and every restoration (invariant WTF-10).
library PoolWaterfall {
    uint256 internal constant BPS = 10_000;

    /// @notice Splits `amount` of interest between Senior (capital `s`) and Junior (capital `j`):
    ///         Senior receives its pro-rata share less `riskTransferBps` of that share, Junior the
    ///         rest. Rounds Senior's part down, so nothing is lost (invariant WTF-1).
    function splitInterest(uint256 s, uint256 j, uint256 riskTransferBps, uint256 amount)
        internal
        pure
        returns (uint256 senior, uint256 junior)
    {
        if (s == 0) return (0, amount);
        uint256 proRata = amount * s / (s + j);
        senior = proRata - proRata * riskTransferBps / BPS;
        junior = amount - senior;
    }

    /// @notice Allocates a loss: Junior capital first, down to zero, then Senior (invariant WTF-3).
    ///         Never allocates more than `s + j`.
    function allocateLoss(uint256 s, uint256 j, uint256 loss)
        internal
        pure
        returns (uint256 seniorLoss, uint256 juniorLoss)
    {
        juniorLoss = loss < j ? loss : j;
        uint256 rest = loss - juniorLoss;
        seniorLoss = rest < s ? rest : s;
    }

    /// @notice Applies `amount` of recovery: Senior's unrecovered loss first, then Junior's; the
    ///         rest is surplus (invariant WTF-4).
    function allocateRecovery(uint256 seniorLoss, uint256 juniorLoss, uint256 amount)
        internal
        pure
        returns (uint256 seniorRestored, uint256 juniorRestored, uint256 surplus)
    {
        seniorRestored = amount < seniorLoss ? amount : seniorLoss;
        uint256 rest = amount - seniorRestored;
        juniorRestored = rest < juniorLoss ? rest : juniorLoss;
        surplus = rest - juniorRestored;
    }
}
