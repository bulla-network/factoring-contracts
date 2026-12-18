// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IIdleVault} from "./interfaces/IIdleVault.sol";
import {IV3Errors, PoolRoles} from "./interfaces/IV3Errors.sol";
import {IAaveV3Pool, IAaveV3AToken} from "./interfaces/external/IAaveV3.sol";

/// @title AaveIdleVault
/// @notice The idle vault of a pool that earns Aave V3 supply yield on its idle cash (`IIdleVault`;
///         invariants SOL-8, SOL-9, SOL-14 and ACL-15). It supplies what its PoolCore parks to
///         the Aave V3 Pool and holds the aTokens; a withdrawal takes the assets back out of
///         Aave. PoolCore sees only ERC-4626: it never calls Aave.
/// @dev One per pool, as every idle vault. The implementation is deployed once per Aave market and
///      asset (both immutable, so every clone has them) and the DAO allows the implementation;
///      each pool gets an EIP-1167 clone, initialized with its PoolCore. The implementation itself
///      cannot be initialized. The vault has no owner, no setter, no pause and no upgrade.
///
///      Value: `totalAssets()` is the vault's aToken balance, which grows with Aave's liquidity
///      index, plus the asset the vault holds itself. That cash is only ever a deposit too small
///      for Aave to take (worth less than one scaled aToken unit, a wei or so; Aave V3.5 and
///      later refuse it) or a transfer to the vault; it is paid out first by a withdrawal.
///      Counting it keeps every share worth what was deposited for it, so a full exit stays
///      possible after a one-wei deposit. A fall of the aToken balance (an Aave loss) lowers the
///      value of PoolCore's shares, and PoolCore books it at its next harvest. The share conversions are OpenZeppelin's (one
///      virtual share, no decimals offset), rounded as ERC-4626 requires (deposit and redeem
///      down, mint and withdraw up), except while the vault has no shares: then one share is one
///      unit of the asset. So aTokens left in an empty vault (Aave's rounding dust, or a
///      donation) cannot round the next deposit's shares down: they add to what that deposit's
///      shares are worth, and PoolCore books them as yield. No decimals offset either: while a
///      share is worth at least one unit, withdrawing `maxWithdraw` burns every share, which
///      `setIdleVault` needs (SOL-9).
///
///      Limits: `maxDeposit` is 0 whenever Aave would refuse a supply (reserve inactive, frozen or
///      paused, supply cap reached) and otherwise the room left under the supply cap, so PoolCore
///      parks nothing Aave would refuse (SOL-9). `maxWithdraw` and `maxRedeem` are also bounded by
///      what the vault can pay now: its own cash plus what Aave can pay (0 when the reserve is
///      inactive or paused, else its available liquidity), so `IPoolCore.availableLiquidity()` counts only what can be withdrawn now
///      (SOL-14) and a settlement is capped by it rather than reverted.
///
///      Not handled: Aave incentives. Rewards that the Aave incentives controller accrues to the
///      vault's aTokens are not claimed and nothing here can claim them; they stay with the
///      controller. Nor is the asset of an Aave reserve with a deficit treated apart: the aToken
///      balance is the value until Aave changes it.
///
///      Only the PoolCore deposits, and only for itself. Withdrawals follow ERC-4626 (the owner of
///      the shares, or a spender it approved); PoolCore holds every share and has no code that
///      transfers them. No call into the vault calls back into PoolCore (ACL-20): the asset, the
///      aToken and the Aave Pool are the only contracts it calls.
contract AaveIdleVault is ERC4626, IIdleVault, Initializable, IV3Errors {
    using SafeERC20 for IERC20;

    /// @notice Aave paid out a different amount than the vault withdrew.
    error AaveWithdrawalMismatch(uint256 requested, uint256 received);

    uint256 private constant RAY = 1e27;
    // `ReserveConfigurationMap` bits (Aave `ReserveConfiguration.sol`).
    uint256 private constant DECIMALS_START_BIT = 48;
    uint256 private constant ACTIVE_BIT = 1 << 56;
    uint256 private constant FROZEN_BIT = 1 << 57;
    uint256 private constant PAUSED_BIT = 1 << 60;
    uint256 private constant RESERVE_FACTOR_START_BIT = 64;
    uint256 private constant PERCENTAGE_FACTOR = 10_000;
    uint256 private constant SUPPLY_CAP_START_BIT = 116;
    uint256 private constant SUPPLY_CAP_MASK = (1 << 36) - 1;

    /// @notice The Aave V3 Pool this vault supplies to.
    IAaveV3Pool public immutable AAVE_POOL;
    /// @notice The aToken of the asset in `AAVE_POOL`, where the vault keeps what it is given.
    IAaveV3AToken public immutable A_TOKEN;

    address private _poolCore;

    /// @param asset_ The pool asset of every clone of this implementation. Non-zero and listed in
    ///        `aavePool_`.
    /// @param aavePool_ The Aave V3 Pool (the market's proxy). Non-zero.
    constructor(IERC20 asset_, IAaveV3Pool aavePool_) ERC20("", "") ERC4626(asset_) {
        if (address(asset_) == address(0) || address(aavePool_) == address(0)) revert ZeroAddress();
        address aToken = aavePool_.getReserveData(address(asset_)).aTokenAddress;
        if (aToken == address(0)) revert ZeroAddress();
        AAVE_POOL = aavePool_;
        A_TOKEN = IAaveV3AToken(aToken);
        _disableInitializers();
    }

    /// @notice Binds the clone to its pool. Once.
    /// @param poolCore_ The PoolCore this vault serves. Non-zero.
    function initialize(address poolCore_) external initializer {
        if (poolCore_ == address(0)) revert ZeroAddress();
        _poolCore = poolCore_;
    }

    /// @inheritdoc IIdleVault
    function poolCore() external view returns (address) {
        return _poolCore;
    }

    /// @dev A constant: a clone does not run the ERC-20 constructor that stores a name.
    function name() public pure override(ERC20, IERC20Metadata) returns (string memory) {
        return "Bulla Aave idle vault";
    }

    /// @dev A constant, as `name`.
    function symbol() public pure override(ERC20, IERC20Metadata) returns (string memory) {
        return "bAAVE";
    }

    /// @notice What Aave owes the vault now, interest included (its aToken balance), plus the
    ///         asset the vault holds itself.
    function totalAssets() public view override(ERC4626, IERC4626) returns (uint256) {
        return A_TOKEN.balanceOf(address(this)) + IERC20(asset()).balanceOf(address(this));
    }

    /// @notice For the PoolCore: what Aave accepts now (0 if the reserve is inactive, frozen or
    ///         paused; the room under the supply cap, or unlimited with no cap). 0 for every other
    ///         receiver.
    function maxDeposit(address receiver) public view override(ERC4626, IERC4626) returns (uint256) {
        return receiver == _poolCore ? _aaveSupplyRoom() : 0;
    }

    /// @notice `maxDeposit` in shares, rounded down. 0 for every receiver but the PoolCore.
    function maxMint(address receiver) public view override(ERC4626, IERC4626) returns (uint256) {
        if (receiver != _poolCore) return 0;
        uint256 room = _aaveSupplyRoom();
        return room == type(uint256).max ? room : _convertToShares(room, Math.Rounding.Floor);
    }

    /// @notice What `owner`'s shares are worth, rounded down, but no more than the vault can pay
    ///         now (its cash plus what Aave can pay).
    function maxWithdraw(address owner) public view override(ERC4626, IERC4626) returns (uint256) {
        return Math.min(super.maxWithdraw(owner), _payableNow());
    }

    /// @notice `owner`'s shares, but no more than the vault can pay now, in shares rounded down.
    function maxRedeem(address owner) public view override(ERC4626, IERC4626) returns (uint256) {
        return Math.min(balanceOf(owner), _convertToShares(_payableNow(), Math.Rounding.Floor));
    }

    /// @dev Only the PoolCore deposits; with `maxDeposit` and `maxMint`, only for itself. The
    ///      assets pulled in are supplied to Aave in the same call, for the vault. An amount
    ///      worth less than one scaled aToken unit (`assets * RAY / index` rounds to 0: a wei or
    ///      so) is not supplied, since Aave V3.5 and later refuse it: it stays in the vault as
    ///      cash, counted in `totalAssets`. Without this, a rebalance that parks a wei would
    ///      revert.
    function _deposit(address caller, address receiver, uint256 assets, uint256 shares) internal override {
        if (caller != _poolCore) revert Unauthorized(caller, PoolRoles.POOL_CORE);
        super._deposit(caller, receiver, assets, shares);
        IERC20 token = IERC20(asset());
        if (assets < Math.ceilDiv(AAVE_POOL.getReserveNormalizedIncome(address(token)), RAY)) return;
        token.forceApprove(address(AAVE_POOL), assets);
        AAVE_POOL.supply(address(token), assets, address(this), 0);
    }

    /// @dev Burns the shares and pays `assets` to `receiver`: from the vault's own cash first,
    ///      the rest withdrawn from Aave to the vault. Reverts if Aave pays a different amount.
    function _withdraw(address caller, address receiver, address owner, uint256 assets, uint256 shares)
        internal
        override
    {
        if (caller != owner) _spendAllowance(owner, caller, shares);
        _burn(owner, shares);
        IERC20 token = IERC20(asset());
        uint256 cash = token.balanceOf(address(this));
        if (assets > cash) {
            uint256 fromAave = assets - cash;
            AAVE_POOL.withdraw(address(token), fromAave, address(this));
            uint256 received = token.balanceOf(address(this)) - cash;
            if (received != fromAave) revert AaveWithdrawalMismatch(fromAave, received);
        }
        token.safeTransfer(receiver, assets);
        emit Withdraw(caller, receiver, owner, assets, shares);
    }

    /// @dev The vault's own cash plus what Aave can pay it now.
    function _payableNow() internal view returns (uint256) {
        return IERC20(asset()).balanceOf(address(this)) + _aaveWithdrawRoom();
    }

    /// @dev Aave's supply checks (`ValidationLogic.validateSupply`): active, not paused, not
    ///      frozen, and the reserve's supplied total plus the amount within the supply cap. The
    ///      total is the aTokens in issue plus what is accrued to the treasury, at the current
    ///      index. A supply first brings the reserve up to date, which accrues to the treasury
    ///      its part (the reserve factor) of the debt interest since the reserve's last update,
    ///      so that part is counted here too (`ReserveLogic._accrueToTreasury`); the stored
    ///      `accruedToTreasury` alone would leave more room than Aave gives. Every step is
    ///      rounded up, where Aave rounds half up (before V3.5) or down (V3.5 and later), so the
    ///      room is never more than Aave accepts, and at most a few wei less. Stable-rate debt,
    ///      which Aave V3.2 removed, is not counted.
    function _aaveSupplyRoom() internal view returns (uint256) {
        address token = asset();
        uint256 config = AAVE_POOL.getConfiguration(token);
        if (config & ACTIVE_BIT == 0 || config & (FROZEN_BIT | PAUSED_BIT) != 0) return 0;
        uint256 cap = (config >> SUPPLY_CAP_START_BIT) & SUPPLY_CAP_MASK;
        if (cap == 0) return type(uint256).max;
        cap *= 10 ** ((config >> DECIMALS_START_BIT) & 0xFF);

        IAaveV3Pool.ReserveDataLegacy memory reserve = AAVE_POOL.getReserveData(token);
        uint256 index = AAVE_POOL.getReserveNormalizedIncome(token);
        uint256 debtIndexGrowth = AAVE_POOL.getReserveNormalizedVariableDebt(token) - reserve.variableBorrowIndex;
        uint256 debtInterest = Math.mulDiv(
            IAaveV3AToken(reserve.variableDebtTokenAddress).scaledTotalSupply(),
            debtIndexGrowth,
            RAY,
            Math.Rounding.Ceil
        );
        uint256 toTreasury = Math.mulDiv(
            debtInterest, (config >> RESERVE_FACTOR_START_BIT) & 0xFFFF, PERCENTAGE_FACTOR, Math.Rounding.Ceil
        );
        uint256 scaled = A_TOKEN.scaledTotalSupply() + reserve.accruedToTreasury
            + Math.mulDiv(toTreasury, RAY, index, Math.Rounding.Ceil);
        uint256 supplied = Math.mulDiv(scaled, index, RAY, Math.Rounding.Ceil);
        return supplied < cap ? cap - supplied : 0;
    }

    /// @dev Aave's withdrawal checks (`ValidationLogic.validateWithdraw`): active and not paused,
    ///      and the reserve must hold the amount. Aave V3.4 and later account every reserve's
    ///      liquidity virtually (`getVirtualUnderlyingBalance`, which a withdrawal lowers) and pay
    ///      from the aToken's asset balance, so the room is the lower of the two. Needs Aave V3.1
    ///      or later (`getVirtualUnderlyingBalance`).
    function _aaveWithdrawRoom() internal view returns (uint256) {
        address token = asset();
        uint256 config = AAVE_POOL.getConfiguration(token);
        if (config & ACTIVE_BIT == 0 || config & PAUSED_BIT != 0) return 0;
        return Math.min(AAVE_POOL.getVirtualUnderlyingBalance(token), IERC20(token).balanceOf(address(A_TOKEN)));
    }

    /// @dev One share per unit of the asset while the vault has no shares, OpenZeppelin's
    ///      conversion otherwise. See the contract notes on dust and donations.
    function _convertToShares(uint256 assets, Math.Rounding rounding) internal view override returns (uint256) {
        return totalSupply() == 0 ? assets : super._convertToShares(assets, rounding);
    }

    /// @dev As `_convertToShares`.
    function _convertToAssets(uint256 shares, Math.Rounding rounding) internal view override returns (uint256) {
        return totalSupply() == 0 ? shares : super._convertToAssets(shares, rounding);
    }
}
