// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IFeeEscrow} from "contracts/interfaces/IFeeEscrow.sol";
import {PoolMockCallback} from "./PoolMockCallback.sol";

/// @notice Stand-in for the fee escrow (DEV-3291): pulls exactly the credited total, keeps role balances.
///         `callOnCredit` has the next credit call into the pool.
contract PoolMockFeeEscrow is IFeeEscrow, PoolMockCallback {
    address public poolCore;
    address public asset;
    mapping(bytes32 => uint256) public poolRoleBalance;
    uint256 public totalOwed;

    constructor(address poolCore_, address asset_) {
        poolCore = poolCore_;
        asset = asset_;
    }

    function callOnCredit(address target, bytes calldata data) external {
        _setCallback(target, data);
    }

    function credit(RoleCredit[] calldata credits) external returns (uint256 total) {
        for (uint256 i; i < credits.length; ++i) {
            total += credits[i].amount;
        }
        if (total == 0) return 0;
        IERC20(asset).transferFrom(msg.sender, address(this), total);
        for (uint256 i; i < credits.length; ++i) {
            poolRoleBalance[credits[i].role] += credits[i].amount;
            emit PoolRoleCredited(msg.sender, credits[i].role, credits[i].amount);
        }
        totalOwed += total;
        _callback();
    }

    function claimPoolRole(bytes32) external pure returns (uint256) {
        return 0;
    }
}
