// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ICreditModule} from "contracts/interfaces/ICreditModule.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";

/// @notice Stand-in for a credit module (DEV-3295), deployed as a clone: draws, returns and
///         recovers on command, and reports a settable `accruedProfits`. Approves PoolCore once,
///         the one standing allowance a module grants.
contract PoolMockCreditModule is ICreditModule {
    address public poolCore;
    address public asset;
    uint256 public accruedProfits;
    uint256 public drawnCapital;

    function initialize(address poolCore_, address asset_) external {
        require(poolCore == address(0), "initialized");
        poolCore = poolCore_;
        asset = asset_;
        IERC20(asset_).approve(poolCore_, type(uint256).max);
    }

    function setAccruedProfits(uint256 a) external {
        accruedProfits = a;
    }

    function draw(uint256 principal) external {
        drawnCapital += principal;
        IPoolCore(poolCore).drawCapital(principal, block.timestamp + 30 days);
    }

    /// @dev The module must hold `principalReturned + interest` assets (tests mint them).
    function repay(uint256 drawnClosed, uint256 principalReturned, uint256 interest) external {
        IPoolCore(poolCore).returnCapital(drawnClosed, principalReturned, asset, interest);
        drawnCapital -= drawnClosed;
    }

    function repayInToken(address token, uint256 drawnClosed, uint256 principalReturned, uint256 interest) external {
        IPoolCore(poolCore).returnCapital(drawnClosed, principalReturned, token, interest);
    }

    function recover(uint256 amount) external {
        IPoolCore(poolCore).recoverLoss(amount);
    }

    function fillDemand(uint256, uint256) external pure {
        revert("no demand");
    }

    function previewFillDemand(uint256, uint256) external pure returns (uint256) {
        return 0;
    }
}
