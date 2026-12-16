// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IAaveV3Pool} from "contracts/interfaces/external/IAaveV3.sol";

/// @notice An aToken with Aave V3.5+ rounding: balances are `scaled * index` rounded down, a supply
///         mints `amount / index` rounded down, a withdrawal or a transfer moves `amount / index`
///         rounded up. It holds the underlying; only its pool mints and burns.
contract MockAToken {
    using SafeERC20 for IERC20;

    uint256 internal constant RAY = 1e27;

    MockAavePool public immutable POOL;
    IERC20 public immutable UNDERLYING;
    mapping(address => uint256) public scaledBalanceOf;
    uint256 public scaledTotalSupply;

    constructor(MockAavePool pool_, IERC20 underlying_) {
        POOL = pool_;
        UNDERLYING = underlying_;
    }

    function balanceOf(address account) external view returns (uint256) {
        return Math.mulDiv(scaledBalanceOf[account], POOL.index(), RAY);
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        uint256 scaled = Math.mulDiv(amount, RAY, POOL.index(), Math.Rounding.Ceil);
        scaledBalanceOf[msg.sender] -= scaled;
        scaledBalanceOf[to] += scaled;
        return true;
    }

    function mint(address to, uint256 scaled) external {
        require(msg.sender == address(POOL), "only pool");
        scaledBalanceOf[to] += scaled;
        scaledTotalSupply += scaled;
    }

    function burn(address from, address to, uint256 scaled, uint256 amount) external {
        require(msg.sender == address(POOL), "only pool");
        scaledBalanceOf[from] -= scaled;
        scaledTotalSupply -= scaled;
        UNDERLYING.safeTransfer(to, amount);
    }

    /// @dev What the pool lends out leaves the aToken.
    function lend(address to, uint256 amount) external {
        require(msg.sender == address(POOL), "only pool");
        UNDERLYING.safeTransfer(to, amount);
    }
}

/// @notice The variable debt token of the mock reserve: only its scaled total, set by the test.
contract MockDebtToken {
    uint256 public scaledTotalSupply;

    function setScaledTotalSupply(uint256 scaled) external {
        scaledTotalSupply = scaled;
    }
}

/// @notice The part of an Aave V3 Pool `AaveIdleVault` calls, for one reserve, with the checks of
///         Aave V3.6 `ValidationLogic.validateSupply` and `validateWithdraw` and its virtual balance.
///         A supply or a withdrawal first brings the reserve up to date, as Aave's
///         `ReserveLogic.updateState` does: the treasury's part of the debt interest since the
///         last update is added to `accruedToTreasury`.
///         Test knobs: the flags, the supply cap, the liquidity index (yield, or a loss Aave
///         itself never shows), borrowing out liquidity, paying less than asked, and debt whose
///         index has grown since the reserve's last update.
contract MockAavePool is IAaveV3Pool {
    using SafeERC20 for IERC20;

    uint256 internal constant RAY = 1e27;

    IERC20 public immutable ASSET;
    MockAToken public immutable A_TOKEN;
    MockDebtToken public immutable DEBT_TOKEN;
    uint8 public immutable DECIMALS;

    uint256 public index = RAY;
    bool public active = true;
    bool public frozen;
    bool public paused;
    uint256 public supplyCap; // whole tokens; 0 = none
    uint128 public accruedToTreasury; // scaled
    uint128 public virtualBalance;
    uint256 public shortPay; // withheld from every withdrawal
    uint256 public reserveFactorBps;
    uint256 public variableBorrowIndex = RAY; // at the reserve's last update
    uint256 public nextVariableBorrowIndex = RAY; // now

    constructor(IERC20 asset_, uint8 decimals_) {
        ASSET = asset_;
        DECIMALS = decimals_;
        A_TOKEN = new MockAToken(this, asset_);
        DEBT_TOKEN = new MockDebtToken();
    }

    // --- knobs ---------------------------------------------------------------------------

    function setFlags(bool active_, bool frozen_, bool paused_) external {
        (active, frozen, paused) = (active_, frozen_, paused_);
    }

    function setSupplyCap(uint256 cap) external {
        supplyCap = cap;
    }

    function setAccruedToTreasury(uint128 scaled) external {
        accruedToTreasury = scaled;
    }

    /// @dev Debt of `scaledDebt` whose index has grown from `indexThen` (the reserve's last
    ///      update) to `indexNow`, with `factorBps` of its interest going to the treasury.
    function setDebt(uint256 scaledDebt, uint256 indexThen, uint256 indexNow, uint256 factorBps) external {
        DEBT_TOKEN.setScaledTotalSupply(scaledDebt);
        (variableBorrowIndex, nextVariableBorrowIndex, reserveFactorBps) = (indexThen, indexNow, factorBps);
    }

    /// @dev Aave V3.6 `ReserveLogic._accrueToTreasury`, then the debt index is up to date.
    function _updateState() internal {
        uint256 debtInterest =
            Math.mulDiv(DEBT_TOKEN.scaledTotalSupply(), nextVariableBorrowIndex - variableBorrowIndex, RAY);
        uint256 toTreasury = (debtInterest * reserveFactorBps + 5_000) / 10_000;
        if (toTreasury != 0) accruedToTreasury += uint128(Math.mulDiv(toTreasury, RAY, index));
        variableBorrowIndex = nextVariableBorrowIndex;
    }

    function setShortPay(uint256 amount) external {
        shortPay = amount;
    }

    /// @dev Moves the index. The caller funds the aToken for a rise (`fundYield`).
    function setIndex(uint256 newIndex) external {
        index = newIndex;
    }

    /// @dev Underlying paid in by borrowers, which backs a rise of the index.
    function fundYield(uint256 amount) external {
        ASSET.safeTransferFrom(msg.sender, address(A_TOKEN), amount);
        virtualBalance += uint128(amount);
    }

    /// @dev A borrower takes liquidity out.
    function borrow(address to, uint256 amount) external {
        virtualBalance -= uint128(amount);
        A_TOKEN.lend(to, amount);
    }

    // --- IAaveV3Pool ---------------------------------------------------------------------

    function supply(address asset, uint256 amount, address onBehalfOf, uint16) external {
        require(asset == address(ASSET), "asset");
        _updateState();
        uint256 scaled = Math.mulDiv(amount, RAY, index);
        require(scaled != 0, "InvalidAmount");
        require(active, "ReserveInactive");
        require(!paused, "ReservePaused");
        require(!frozen, "ReserveFrozen");
        require(
            supplyCap == 0
                || Math.mulDiv(A_TOKEN.scaledTotalSupply() + scaled + accruedToTreasury, index, RAY)
                    <= supplyCap * 10 ** DECIMALS,
            "SupplyCapExceeded"
        );
        virtualBalance += uint128(amount);
        ASSET.safeTransferFrom(msg.sender, address(A_TOKEN), amount);
        A_TOKEN.mint(onBehalfOf, scaled);
    }

    function withdraw(address asset, uint256 amount, address to) external returns (uint256) {
        require(asset == address(ASSET), "asset");
        _updateState();
        uint256 scaled = Math.mulDiv(amount, RAY, index, Math.Rounding.Ceil);
        require(scaled != 0, "InvalidAmount");
        require(scaled <= A_TOKEN.scaledBalanceOf(msg.sender), "NotEnoughAvailableUserBalance");
        require(active, "ReserveInactive");
        require(!paused, "ReservePaused");
        virtualBalance -= uint128(amount); // reverts on a liquidity shortfall, as Aave does
        A_TOKEN.burn(msg.sender, to, scaled, amount - shortPay);
        return amount - shortPay;
    }

    function getConfiguration(address) external view returns (uint256 config) {
        config = uint256(DECIMALS) << 48;
        if (active) config |= 1 << 56;
        if (frozen) config |= 1 << 57;
        if (paused) config |= 1 << 60;
        config |= reserveFactorBps << 64;
        config |= supplyCap << 116;
        config |= 1 << 252;
    }

    function getReserveData(address asset) external view returns (ReserveDataLegacy memory data) {
        if (asset != address(ASSET)) return data;
        data.aTokenAddress = address(A_TOKEN);
        data.liquidityIndex = uint128(index);
        data.variableBorrowIndex = uint128(variableBorrowIndex);
        data.variableDebtTokenAddress = address(DEBT_TOKEN);
        data.accruedToTreasury = accruedToTreasury;
    }

    function getReserveNormalizedVariableDebt(address) external view returns (uint256) {
        return nextVariableBorrowIndex;
    }

    function getReserveNormalizedIncome(address) external view returns (uint256) {
        return index;
    }

    function getVirtualUnderlyingBalance(address) external view returns (uint128) {
        return virtualBalance;
    }
}
