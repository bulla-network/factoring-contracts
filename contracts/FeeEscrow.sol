// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IFeeEscrow, IPayeeSource} from "./interfaces/IFeeEscrow.sol";
import {IPoolCore} from "./interfaces/IPoolCore.sol";

/// @title FeeEscrow
/// @notice Holds what a pool owes to its pool roles until their payees claim it. One per pool,
///         a clone the factory initializes with the pool's PoolCore and asset.
/// @dev Asset behaviour, as the interface decides it:
///      - Fee on transfer: not supported (the interface assumes an asset that transfers exactly
///        the amount asked). With such an asset the escrow would book more than it received, and
///        the last claim of a role would revert for want of tokens.
///      - An asset that reverts or returns false: `SafeERC20` turns it into a revert of the whole
///        call. A failed pull in `credit` raises no balance; a failed transfer in `claimPoolRole`
///        restores the balance, so a payee the asset refuses (a blocklisted address) blocks the
///        claim of its own role only.
///      - A zero payee: `claimPoolRole` reverts `ZeroAddress` and the balance stays until the
///        settings contract names one.
contract FeeEscrow is IFeeEscrow, Initializable {
    using SafeERC20 for IERC20;

    address private _poolCore;
    address private _asset;
    uint256 private _totalOwed;
    mapping(bytes32 role => uint256) private _poolRoleBalance;

    /// @dev The implementation behind the clones is never initialized.
    constructor() {
        _disableInitializers();
    }

    /// @notice Wires the clone to its pool. Called once, by the factory.
    /// @dev Takes the asset as an argument rather than reading it from PoolCore, so the escrow
    ///      can be initialized before PoolCore, which names the escrow at its own initialization.
    /// @param poolCore_ The pool's PoolCore. Non-zero.
    /// @param asset_ The pool's asset. Non-zero.
    function initialize(address poolCore_, address asset_) external initializer {
        if (poolCore_ == address(0) || asset_ == address(0)) revert ZeroAddress();
        _poolCore = poolCore_;
        _asset = asset_;
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IFeeEscrow
    function poolCore() external view returns (address) {
        return _poolCore;
    }

    /// @inheritdoc IFeeEscrow
    function asset() external view returns (address) {
        return _asset;
    }

    /// @inheritdoc IFeeEscrow
    function poolRoleBalance(bytes32 role) external view returns (uint256) {
        return _poolRoleBalance[role];
    }

    /// @inheritdoc IFeeEscrow
    function totalOwed() external view returns (uint256) {
        return _totalOwed;
    }

    // ------------------------------------------------------------------
    // Credit
    // ------------------------------------------------------------------

    /// @inheritdoc IFeeEscrow
    /// @dev The order the interface gives: the pull first, then the balances. The escrow's asset
    ///      balance therefore covers `totalOwed()` at every point of the call (ESC-1), also for
    ///      an asset that re-enters from `transferFrom`: a claim re-entered there finds the
    ///      balances as they were before this call.
    function credit(RoleCredit[] calldata poolRoleCredits) external returns (uint256 total) {
        uint256 length = poolRoleCredits.length;
        for (uint256 i; i < length; ++i) {
            total += poolRoleCredits[i].amount;
        }
        if (total == 0) return 0;

        IERC20(_asset).safeTransferFrom(msg.sender, address(this), total);

        _totalOwed += total;
        for (uint256 i; i < length; ++i) {
            uint256 amount = poolRoleCredits[i].amount;
            if (amount == 0) continue;
            bytes32 role = poolRoleCredits[i].role;
            _poolRoleBalance[role] += amount;
            emit PoolRoleCredited(msg.sender, role, amount);
        }
    }

    // ------------------------------------------------------------------
    // Claim
    // ------------------------------------------------------------------

    /// @inheritdoc IFeeEscrow
    function claimPoolRole(bytes32 role) external returns (uint256 amount) {
        amount = _poolRoleBalance[role];
        if (amount == 0) return 0;
        _poolRoleBalance[role] = 0;
        _totalOwed -= amount;

        address payee = IPayeeSource(IPoolCore(_poolCore).settings()).payeeOf(role);
        if (payee == address(0)) revert ZeroAddress();

        emit PoolRoleClaimed(role, payee, amount);
        IERC20(_asset).safeTransfer(payee, amount);
    }
}
