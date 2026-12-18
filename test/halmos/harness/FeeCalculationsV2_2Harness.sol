// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {FeeCalculations} from "test/reference/v2_2/libraries/FeeCalculations.sol";
import {ApprovalPacking} from "test/reference/v2_2/libraries/ApprovalPacking.sol";
import {IBullaFactoringV2_2 as ApprovalSource} from "test/reference/v2_2/interfaces/IBullaFactoring.sol";
import {IInvoiceProviderAdapterV2} from "test/reference/v2_2/interfaces/IInvoiceProviderAdapter.sol";

/// @notice External entry points to the frozen V2.2 copy in test/reference/v2_2/FeeCalculations and ApprovalPacking, with flat
///         arguments, so that test/halmos/FeeCalculationsCheck.t.sol can call both copies with the same inputs. The
///         two harnesses differ only in their imports: `ApprovalSource` is the interface that declares
///         `InvoiceApproval`, `IInvoiceFactoringModule` in V3 and `IBullaFactoringV2_2` in V2.2.
contract FeeCalculationsV2_2Harness {
    function perSecondInterestRateRay(uint256 principal, uint16 targetYieldBps) external pure returns (uint256) {
        return FeeCalculations.calculatePerSecondInterestRateRay(principal, targetYieldBps);
    }

    function accruedInterest(uint256 rateRay, uint256 secondsElapsed) external pure returns (uint256) {
        return FeeCalculations.calculateAccruedInterest(rateRay, secondsElapsed);
    }

    function fees(uint256[6] calldata amounts, uint16[3] calldata bps, uint256 secondsOfInterest)
        external
        pure
        returns (uint256 interest, uint256 spread, uint256 adminFee, uint256 kickback)
    {
        (ApprovalSource.InvoiceApproval memory approval, IInvoiceProviderAdapterV2.Invoice memory invoice) =
            _build(amounts, bps);
        return FeeCalculations.calculateFees(approval, secondsOfInterest, invoice);
    }

    function kickback(uint256[6] calldata amounts, uint16[3] calldata bps)
        external
        view
        returns (uint256 kickbackAmount, uint256 interest, uint256 spread, uint256 adminFee)
    {
        (ApprovalSource.InvoiceApproval memory approval, IInvoiceProviderAdapterV2.Invoice memory invoice) =
            _build(amounts, bps);
        return FeeCalculations.calculateKickbackAmount(approval, invoice);
    }

    function targetFees(uint256[6] calldata amounts, uint16[3] calldata bps, uint256 dueDate, uint16[3] calldata extra)
        external
        view
        returns (uint256[7] memory out)
    {
        (ApprovalSource.InvoiceApproval memory approval, IInvoiceProviderAdapterV2.Invoice memory invoice) =
            _build(amounts, bps);
        approval.invoiceDueDate = dueDate;
        (out[0], out[1], out[2], out[3], out[4], out[5], out[6]) =
            FeeCalculations.calculateTargetFees(approval, invoice, extra[0], extra[1], extra[2]);
    }

    function packFees(uint256 protocolFee, uint256 insurancePremium) external pure returns (uint256) {
        return ApprovalPacking.packFees(protocolFee, insurancePremium);
    }

    function unpackFees(uint256 packed) external pure returns (uint256 protocolFee, uint256 insurancePremium) {
        ApprovalSource.InvoiceApproval memory approval;
        approval.protocolFeeAndInsurancePremium = packed;
        return (ApprovalPacking.protocolFee(approval), ApprovalPacking.insurancePremium(approval));
    }

    /// @dev amounts: initialInvoiceValue, fundedAmountNet, initialPaidAmount, protocolFeeAndInsurancePremium,
    ///      invoiceAmount, fundedTimestamp; bps: targetYieldBps, spreadBps, adminFeeBps.
    function _build(uint256[6] calldata amounts, uint16[3] calldata bps)
        private
        pure
        returns (ApprovalSource.InvoiceApproval memory approval, IInvoiceProviderAdapterV2.Invoice memory invoice)
    {
        approval.initialInvoiceValue = amounts[0];
        approval.fundedAmountNet = amounts[1];
        approval.initialPaidAmount = amounts[2];
        approval.protocolFeeAndInsurancePremium = amounts[3];
        approval.fundedTimestamp = amounts[5];
        approval.feeParams.targetYieldBps = bps[0];
        approval.feeParams.spreadBps = bps[1];
        approval.feeParams.adminFeeBps = bps[2];
        invoice.invoiceAmount = amounts[4];
    }
}
