// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {CreditModuleBase} from "./CreditModuleBase.sol";

/// @notice The fee formula written out a second time, for tests that check exact fee amounts.
///         Tests also pin the figures as literals, so an error here cannot hide one in the contracts.
abstract contract CreditFeeOracle is CreditModuleBase {
    uint256 internal constant SECONDS_PER_YEAR = 31_556_952;
    uint256 internal constant RAY = 1e27;

    struct FeeCtx {
        uint16 yieldBps;
        uint16 spreadBps;
        uint16 adminBps;
        uint256 secondsOfInterest;
        uint256 initialInvoiceValue;
        uint256 fundedAmountNet;
        uint256 protocolFee;
        uint256 premium;
        uint256 invoiceAmount;
        uint256 initialPaid;
    }

    struct FeeResults {
        uint256 interest;
        uint256 spread;
        uint256 admin;
        uint256 kickback;
        uint256 totalFees;
        uint256 available;
        uint256 withheldNonPool;
        uint256 totalRate;
    }

    function _computeFees(FeeCtx memory c) internal pure returns (FeeResults memory r) {
        r.withheldNonPool = c.protocolFee + c.premium;
        r.totalRate = _totalFeeRate(c.yieldBps, c.spreadBps, c.adminBps, c.secondsOfInterest);
        r.available = c.invoiceAmount - c.initialPaid - r.withheldNonPool;
        uint256 capKick = c.initialInvoiceValue > c.fundedAmountNet
            ? c.initialInvoiceValue - c.fundedAmountNet - r.withheldNonPool
            : 0;
        uint256 capTotal = r.available > c.fundedAmountNet ? r.available - c.fundedAmountNet : 0;
        uint256 minimumFees = capTotal > capKick ? capTotal - capKick : 0;
        uint256 capped = Math.min(capTotal, Math.mulDiv(c.initialInvoiceValue, r.totalRate, 10_000_000));
        r.totalFees = Math.max(capped, minimumFees);
        if (r.totalRate == 0 || r.totalFees == 0) {
            r.admin = 0;
            r.interest = 0;
        } else {
            r.admin = Math.mulDiv(r.totalFees, _rateMbps(c.adminBps, c.secondsOfInterest), r.totalRate);
            r.interest = Math.mulDiv(r.totalFees, _rateMbps(c.yieldBps, c.secondsOfInterest), r.totalRate);
        }
        r.spread = r.totalFees - r.admin - r.interest;
        uint256 totalDue = r.available > r.totalFees ? r.available - r.totalFees : 0;
        r.kickback = totalDue > c.fundedAmountNet ? totalDue - c.fundedAmountNet : 0;
    }

    function _rateMbps(uint16 bps, uint256 secondsOfInterest) internal pure returns (uint256) {
        return Math.mulDiv(uint256(bps) * 1000, secondsOfInterest, SECONDS_PER_YEAR);
    }

    function _totalFeeRate(uint16 yieldBps, uint16 spreadBps, uint16 adminBps, uint256 secondsOfInterest)
        internal
        pure
        returns (uint256)
    {
        return _rateMbps(yieldBps, secondsOfInterest) + _rateMbps(spreadBps, secondsOfInterest)
            + _rateMbps(adminBps, secondsOfInterest);
    }

    function _ctx(
        IInvoiceFactoringModule.InvoiceApproval memory a,
        uint256 secondsOfInterest,
        uint256 invoiceAmount,
        uint256 initialPaid
    ) internal pure returns (FeeCtx memory c) {
        c.yieldBps = a.feeParams.targetYieldBps;
        c.spreadBps = a.feeParams.spreadBps;
        c.adminBps = a.feeParams.adminFeeBps;
        c.secondsOfInterest = secondsOfInterest;
        c.initialInvoiceValue = a.initialInvoiceValue;
        c.fundedAmountNet = a.fundedAmountNet;
        c.protocolFee = a.protocolFeeAndInsurancePremium & type(uint128).max;
        c.premium = a.protocolFeeAndInsurancePremium >> 128;
        c.invoiceAmount = invoiceAmount;
        c.initialPaid = initialPaid;
    }
}
