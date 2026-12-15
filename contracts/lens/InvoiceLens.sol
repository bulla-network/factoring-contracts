// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import "../interfaces/IInvoiceProviderAdapter.sol";
import {IInvoiceProviderAdapterV3} from "../interfaces/IInvoiceProviderAdapterV3.sol";
import {IInvoiceFactoringModule} from "../interfaces/IInvoiceFactoringModule.sol";
import "../libraries/FeeCalculations.sol";
import {InvoiceMath} from "../libraries/InvoiceMath.sol";

/// @notice The carried V2.2 getters of the invoice module the lens reads. The carve (DEV-3250)
///         merges them into `IInvoiceFactoringModule`.
interface IInvoiceRecordSource {
    function invoiceProviderAdapter() external view returns (IInvoiceProviderAdapterV3);

    function approvedInvoices(uint256 invoiceId)
        external
        view
        returns (
            bool approved,
            address creditor,
            uint256 validUntil,
            uint256 invoiceDueDate,
            uint256 impairmentDate,
            uint256 fundedTimestamp,
            uint256 fundedAmountGross,
            uint256 fundedAmountNet,
            uint256 initialInvoiceValue,
            uint256 initialPaidAmount,
            uint256 protocolFeeAndInsurancePremium,
            address receiverAddress,
            IInvoiceFactoringModule.FeeParams memory feeParams,
            uint256 perSecondInterestRateRay
        );
}

/// @title InvoiceLens
/// @notice The read-only views of an invoice module that the module itself never needs in a
///         state-changing call: the V2.2 `calculateKickbackAmount`, `viewPoolStatus`,
///         `previewUnfactor` and `previewImpair`, each taking the module's address. They are here,
///         and not on the module, to keep the module under the contract size limit. This is the
///         invoice part of `FactoringLens` (the ownership map, docs/v3/tools/ownership-map.json).
/// @dev The lens holds no state and no asset and is called by no contract of a pool, so replacing
///      it changes no pool, and one lens serves every invoice module. It computes with the code
///      the module computes with: `FeeCalculations` and `InvoiceMath`, compiled into both. A view
///      about an invoice the module has not funded answers from an all-zero record.
contract InvoiceLens {
    /// @notice V2.2 `calculateKickbackAmount`: what closing a funded invoice now would pay back to
    ///         its receiver, and the fees it would charge.
    /// @param module The invoice module.
    /// @param invoiceId The invoice.
    /// @return kickbackAmount The kickback.
    /// @return trueInterest The interest accrued.
    /// @return trueSpreadAmount The spread accrued.
    /// @return trueAdminFee The admin fee accrued.
    function calculateKickbackAmount(address module, uint256 invoiceId)
        external
        view
        returns (uint256 kickbackAmount, uint256 trueInterest, uint256 trueSpreadAmount, uint256 trueAdminFee)
    {
        return FeeCalculations.calculateKickbackAmount(_record(module, invoiceId), _invoice(module, invoiceId));
    }

    /// @notice V2.2 `viewPoolStatus`: the active invoices of a page that are past their
    ///         impairment date. For automation services.
    /// @dev It reads each invoice's record from the module, one call per invoice, so a page costs
    ///      far more gas than the V2.2 view did: use pages a node will run in one `eth_call`.
    ///      `limit` is capped at 25_000, as V2.2. A caller that pages should also read the module's
    ///      `activeInvoicesVersion` (pinned to the same block) before and after: a change says the
    ///      active set moved between pages and the iteration must restart from offset 0.
    /// @param module The invoice module.
    /// @param offset Index of the first active invoice to check.
    /// @param limit Most invoices to check.
    /// @return impairedInvoiceIds The invoices of the page that are past their impairment date.
    /// @return hasMore Whether active invoices remain beyond this page.
    function viewPoolStatus(address module, uint256 offset, uint256 limit)
        external
        view
        returns (uint256[] memory impairedInvoiceIds, bool hasMore)
    {
        uint256 activeCount = IInvoiceFactoringModule(module).getActiveInvoicesCount();
        if (limit > 25000) limit = 25000;
        uint256 endIndex = Math.min(offset + limit, activeCount);
        hasMore = endIndex < activeCount;

        // Allocated for the worst case: every invoice of the page is impaired.
        impairedInvoiceIds = new uint256[](endIndex > offset ? endIndex - offset : 0);
        uint256 impairedCount = 0;
        for (uint256 i = offset; i < endIndex; i++) {
            uint256 invoiceId = IInvoiceFactoringModule(module).getActiveInvoiceAt(i);
            if (InvoiceMath.isPastImpairmentDate(_record(module, invoiceId).impairmentDate)) {
                impairedInvoiceIds[impairedCount++] = invoiceId;
            }
        }
        assembly ("memory-safe") {
            mstore(impairedInvoiceIds, impairedCount)
        }
    }

    /// @notice V2.2 `previewUnfactor`: what unfactoring a funded invoice now would cost its
    ///         original creditor. Reverts `InvoiceAlreadyPaid` for a paid invoice, as
    ///         `unfactorInvoice` does.
    /// @param module The invoice module.
    /// @param invoiceId The invoice.
    /// @return totalRefundOrPaymentAmount What the original creditor pays the pool when positive,
    ///         and what the pool refunds it when negative.
    function previewUnfactor(address module, uint256 invoiceId) external view returns (int256 totalRefundOrPaymentAmount) {
        (totalRefundOrPaymentAmount,,,) = InvoiceMath.unfactorAmounts(_record(module, invoiceId), _invoice(module, invoiceId));
    }

    /// @notice V2.2 `previewImpair`: what impairing a funded invoice now would pay and charge.
    /// @dev `outOfPocketCost` is the whole `impairmentGrossGain`: V3 pulls the whole payout from
    ///      the insurer's wallet.
    /// @param module The invoice module.
    /// @param invoiceId The invoice.
    /// @return outstandingBalance What the invoice still owes.
    /// @return impairmentGrossGain The insurer's payout.
    /// @return adminFeeOwed The admin fee accrued.
    /// @return outOfPocketCost What the insurer pays from its wallet.
    /// @return currentPaidAmount What has been paid on the invoice.
    /// @return spreadOwed The spread accrued.
    function previewImpair(address module, uint256 invoiceId)
        external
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
        return InvoiceMath.impairAmounts(_record(module, invoiceId), _invoice(module, invoiceId));
    }

    /// @dev The module's record of `invoiceId` (`approvedInvoices`), all zero when it has none.
    function _record(address module, uint256 invoiceId)
        private
        view
        returns (IInvoiceFactoringModule.InvoiceApproval memory a)
    {
        (
            a.approved,
            a.creditor,
            a.validUntil,
            a.invoiceDueDate,
            a.impairmentDate,
            a.fundedTimestamp,
            a.fundedAmountGross,
            a.fundedAmountNet,
            a.initialInvoiceValue,
            a.initialPaidAmount,
            a.protocolFeeAndInsurancePremium,
            a.receiverAddress,
            a.feeParams,
            a.perSecondInterestRateRay
        ) = IInvoiceRecordSource(module).approvedInvoices(invoiceId);
    }

    /// @dev The invoice as the module's adapter reports it now, in the V2.2 shape the module
    ///      computes with.
    function _invoice(address module, uint256 invoiceId) private view returns (IInvoiceProviderAdapterV2.Invoice memory) {
        return InvoiceMath.toV2Invoice(IInvoiceRecordSource(module).invoiceProviderAdapter().getInvoiceDetails(invoiceId));
    }
}
