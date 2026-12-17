// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IInvoiceProviderAdapterV2} from "contracts/interfaces/IInvoiceProviderAdapter.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";

/// @notice Serves the V2.2 invoice adapter the suite deploys (`BullaClaimV2InvoiceProviderAdapterV2`)
///         behind `IInvoiceProviderAdapterV3`, for `V3Fixture`. Test glue, not a V3 contract: no
///         V3 adapter of BullaClaim exists on main yet.
/// @dev The V2.2 figures come back unchanged through the V3 sums the module computes with
///      (`IInvoiceProviderAdapterV3`, change 1): the whole `invoiceAmount` is reported as
///      principal and the whole `paidAmount` as paid principal, with no interest, so
///      `principalAmount + accruedInterest + paidInterest == invoiceAmount` and
///      `paidPrincipal + paidInterest == paidAmount`. `isBinding` is false and there is no
///      title asset; neither is read by the invoice module or the stored-approvals underwriter.
///      Every other call is forwarded, so the provider's cache, targets and selectors are the
///      V2.2 adapter's.
contract V3InvoiceAdapterBridge is IInvoiceProviderAdapterV3 {
    IInvoiceProviderAdapterV2 public immutable v2Adapter;

    constructor(IInvoiceProviderAdapterV2 v2Adapter_) {
        v2Adapter = v2Adapter_;
    }

    function initializeInvoice(uint256 invoiceId) external {
        v2Adapter.initializeInvoice(invoiceId);
    }

    function getInvoiceDetails(uint256 invoiceId) external view returns (Invoice memory invoice) {
        IInvoiceProviderAdapterV2.Invoice memory v2 = v2Adapter.getInvoiceDetails(invoiceId);
        invoice.principalToken = v2.tokenAddress;
        invoice.principalAmount = v2.invoiceAmount;
        invoice.paidPrincipal = v2.paidAmount;
        invoice.interestToken = v2.tokenAddress;
        invoice.dueDate = v2.dueDate;
        invoice.impairmentGracePeriod = v2.impairmentGracePeriod;
        invoice.creditor = v2.creditor;
        invoice.debtor = v2.debtor;
        invoice.isCanceled = v2.isCanceled;
        invoice.isPaid = v2.isPaid;
    }

    function getInvoiceContractAddress(uint256 invoiceId) external view returns (address) {
        return v2Adapter.getInvoiceContractAddress(invoiceId);
    }

    function getSetPaidInvoiceTarget(uint256 invoiceId) external view returns (address target, bytes4 selector) {
        return v2Adapter.getSetPaidInvoiceTarget(invoiceId);
    }

    function getImpairTarget(uint256 invoiceId) external view returns (address target, bytes4 selector) {
        return v2Adapter.getImpairTarget(invoiceId);
    }
}
