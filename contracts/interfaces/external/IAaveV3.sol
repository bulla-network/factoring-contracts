// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IAaveV3Pool
/// @notice The part of the Aave V3 Pool that `AaveIdleVault` calls, declared here because no Aave
///         package is installed. Signatures and struct layout checked against Aave's own source,
///         the npm package aave-dao/aave-v3-origin 3.6.0 (scope `aave-dao`), `src/contracts/interfaces/IPool.sol` and
///         `src/contracts/protocol/libraries/types/DataTypes.sol`. Every function here exists, with
///         this signature, from Aave V3.0 on, except `getVirtualUnderlyingBalance` (V3.1 on).
interface IAaveV3Pool {
    /// @dev `DataTypes.ReserveDataLegacy`, the return type of `getReserveData` (V3.0's
    ///      `ReserveData`, with the same layout). Only `variableBorrowIndex`, `aTokenAddress`,
    ///      `variableDebtTokenAddress` and `accruedToTreasury` are read.
    struct ReserveDataLegacy {
        uint256 configuration;
        uint128 liquidityIndex;
        uint128 currentLiquidityRate;
        uint128 variableBorrowIndex;
        uint128 currentVariableBorrowRate;
        uint128 currentStableBorrowRate;
        uint40 lastUpdateTimestamp;
        uint16 id;
        address aTokenAddress;
        address stableDebtTokenAddress;
        address variableDebtTokenAddress;
        address interestRateStrategyAddress;
        uint128 accruedToTreasury;
        uint128 unbacked;
        uint128 isolationModeTotalDebt;
    }

    function supply(address asset, uint256 amount, address onBehalfOf, uint16 referralCode) external;

    function withdraw(address asset, uint256 amount, address to) external returns (uint256);

    /// @dev Returns `DataTypes.ReserveConfigurationMap`, a struct of one `uint256 data`; same ABI.
    function getConfiguration(address asset) external view returns (uint256);

    function getReserveData(address asset) external view returns (ReserveDataLegacy memory);

    function getReserveNormalizedIncome(address asset) external view returns (uint256);

    function getReserveNormalizedVariableDebt(address asset) external view returns (uint256);

    function getVirtualUnderlyingBalance(address asset) external view returns (uint128);
}

/// @title IAaveV3AToken
/// @notice The part of an Aave V3 aToken that `AaveIdleVault` reads (`IScaledBalanceToken`;
///         `balanceOf` is ERC-20's). `scaledTotalSupply` is also read on the reserve's variable
///         debt token. Same source as `IAaveV3Pool`.
interface IAaveV3AToken {
    function balanceOf(address account) external view returns (uint256);

    function scaledTotalSupply() external view returns (uint256);
}
