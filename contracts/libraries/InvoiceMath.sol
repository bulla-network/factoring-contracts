// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import "../interfaces/IInvoiceProviderAdapter.sol";
import {IInvoiceProviderAdapterV3} from "../interfaces/IInvoiceProviderAdapterV3.sol";
import {IInvoiceFactoringModule} from "../interfaces/IInvoiceFactoringModule.sol";
import "./FeeCalculations.sol";
import "./ApprovalPacking.sol";

/// @title InvoiceMath
/// @notice The figures of an invoice that both the invoice module and the lens compute: what an
///         unfactoring pays or refunds, what an impairment pays, and whether an invoice is past
///         its impairment date. Written once, here: `InvoiceFactoringModule` moves funds on these
///         figures and `InvoiceLens` previews them with the same code.
/// @dev Internal functions only: they are compiled into the contract that calls them, and read
///      nothing but their arguments and the block timestamp.
library InvoiceMath {
    /// @notice The V2.2 invoice snapshot, from the V3 adapter: the module computes with the sums
    ///         of principal and interest, as `IInvoiceProviderAdapterV3` describes. Funding requires
    ///         interest in the principal token, so the sums are in one token.
    function toV2Invoice(IInvoiceProviderAdapterV3.Invoice memory invoice)
        internal
        pure
        returns (IInvoiceProviderAdapterV2.Invoice memory)
    {
        return IInvoiceProviderAdapterV2.Invoice({
            invoiceAmount: invoice.principalAmount + invoice.accruedInterest + invoice.paidInterest,
            dueDate: invoice.dueDate,
            paidAmount: invoice.paidPrincipal + invoice.paidInterest,
            impairmentGracePeriod: invoice.impairmentGracePeriod,
            creditor: invoice.creditor,
            isCanceled: invoice.isCanceled,
            isPaid: invoice.isPaid,
            debtor: invoice.debtor,
            tokenAddress: invoice.principalToken
        });
    }

    /// @notice What unfactoring a funded invoice now pays or refunds, and the fees it charges.
    ///         Reverts `InvoiceAlreadyPaid` for a paid invoice.
    /// @param approval The invoice's record (`approvedInvoices`).
    /// @param invoice The invoice as the adapter reports it now.
    /// @return totalRefundOrPaymentAmount What the original creditor pays the pool when positive,
    ///         and what the pool refunds it when negative.
    /// @return trueInterest The interest accrued.
    /// @return trueSpreadAmount The spread accrued.
    /// @return trueAdminFee The admin fee accrued.
    function unfactorAmounts(
        IInvoiceFactoringModule.InvoiceApproval memory approval,
        IInvoiceProviderAdapterV2.Invoice memory invoice
    )
        internal
        view
        returns (int256 totalRefundOrPaymentAmount, uint256 trueInterest, uint256 trueSpreadAmount, uint256 trueAdminFee)
    {
        if (invoice.isPaid) revert IInvoiceFactoringModule.InvoiceAlreadyPaid();

        uint256 paymentSinceFunding = invoice.paidAmount - approval.initialPaidAmount;

        // Calculate fees and amounts
        uint256 secondsSinceFunded = (block.timestamp > approval.fundedTimestamp) ? (block.timestamp - approval.fundedTimestamp) : 0;
        (trueInterest, trueSpreadAmount, trueAdminFee, ) = FeeCalculations.calculateFees(approval, secondsSinceFunded, invoice);
        totalRefundOrPaymentAmount = int256(approval.fundedAmountNet + trueInterest + trueSpreadAmount + trueAdminFee + ApprovalPacking.protocolFee(approval) + ApprovalPacking.insurancePremium(approval)) - int256(paymentSinceFunding);
    }

    /// @notice What impairing a funded invoice now pays and charges.
    /// @dev `outOfPocketCost` is the whole `impairmentGrossGain`: V3 pulls the whole payout from
    ///      the insurer's wallet.
    /// @param approval The invoice's record (`approvedInvoices`).
    /// @param invoice The invoice as the adapter reports it now.
    function impairAmounts(
        IInvoiceFactoringModule.InvoiceApproval memory approval,
        IInvoiceProviderAdapterV2.Invoice memory invoice
    )
        internal
        view
        returns (
            uint256 outstandingBalance,
            uint256 impairmentGrossGain,
            uint256 adminFeeOwed,
            uint256 outOfPocketCost,
            uint256 currentPaidAmount,
            uint256 spreadOwed
        )
    {
        currentPaidAmount = invoice.paidAmount;
        outstandingBalance = invoice.invoiceAmount - invoice.paidAmount;
        impairmentGrossGain = Math.mulDiv(outstandingBalance, approval.feeParams.impairmentGrossGainBps, 10000);
        uint256 secondsSinceFunded = (block.timestamp > approval.fundedTimestamp) ? (block.timestamp - approval.fundedTimestamp) : 0;
        (, spreadOwed, adminFeeOwed, ) = FeeCalculations.calculateFees(approval, secondsSinceFunded, invoice);
        outOfPocketCost = impairmentGrossGain;
    }

    /// @notice Whether an invoice with impairment date `impairmentDate` is past it. False for an
    ///         invoice with no record (date 0).
    function isPastImpairmentDate(uint256 impairmentDate) internal view returns (bool) {
        return impairmentDate != 0 && block.timestamp > impairmentDate;
    }
}
