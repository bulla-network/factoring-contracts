// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title IInvoiceProviderAdapterV3
/// @notice V3 view of an invoice held by an invoice provider (BullaClaimV2, BullaFrendLendV2,
///         BullaInvoice), read by `InvoiceFactoringModule`. Plan section 3, "Invoice Provider
///         Adapter & DvP NFT-Attached Invoice Support".
/// @dev The V2.2 interface is `IInvoiceProviderAdapterV2` in `IInvoiceProviderAdapter.sol`. It stays
///      untouched while V2.2 contracts compile on `main`, and `script/PreDeployChecks.s.sol` reads
///      its compiled artifact. This interface keeps the `V3` suffix permanently: adapters are
///      versioned by name (`BullaClaimV2InvoiceProviderAdapterV2`).
///
///      Three changes from V2.2:
///      1. Principal and interest are separate fields. The V2.2 adapter folded interest into
///         `invoiceAmount` and `paidAmount`, which cannot work when the two are paid in different
///         tokens. The V2.2 figures are recovered as
///           invoiceAmount = principalAmount + accruedInterest + paidInterest
///           paidAmount    = paidPrincipal + paidInterest
///         and the invoice module computes with those sums whenever `interestToken ==
///         principalToken`, which keeps V2.2 fee math unchanged in that case.
///      2. `TitleAssetInfo` describes an NFT escrowed against the invoice
///         (delivery-versus-payment): the title the invoice transfers, which the plan calls
///         collateral. The invoice protocol holds it and moves it; the pool never does.
///      3. `isBinding` reports whether the debtor has accepted the claim.
interface IInvoiceProviderAdapterV3 {
    /// @notice Title asset of an invoice: an NFT the invoice provider holds in escrow and
    ///         delivers to the debtor against full payment.
    /// @param token NFT contract; zero for an invoice without a title asset.
    /// @param tokenId Token id.
    /// @param isEscrowed True while the invoice provider holds the NFT in escrow.
    struct TitleAssetInfo {
        address token;
        uint256 tokenId;
        bool isEscrowed;
    }

    /// @notice Snapshot of an invoice.
    /// @param principalToken Token the principal is denominated and paid in.
    /// @param principalAmount Face principal of the invoice.
    /// @param paidPrincipal Principal paid so far.
    /// @param interestToken Token interest is paid in. Equals `principalToken` for a plain claim.
    /// @param accruedInterest Interest accrued and unpaid, in `interestToken` units.
    /// @param paidInterest Interest paid so far, in `interestToken` units.
    /// @param dueDate Due timestamp.
    /// @param impairmentGracePeriod Seconds after `dueDate` before the invoice counts as impaired.
    /// @param creditor Current creditor, which is the owner of the claim NFT.
    /// @param debtor Debtor.
    /// @param isCanceled True when the claim was rejected or rescinded.
    /// @param isPaid True when the provider reports the invoice fully paid.
    /// @param isBinding True when the debtor has accepted the claim (BullaClaim `ClaimBinding.Bound`),
    ///        so the debtor can no longer reject it. It says nothing about the title asset, and the
    ///        invoice module does not require it: whether a pool funds only accepted invoices is
    ///        a rule of its underwriter module.
    /// @param titleAsset Title asset, if any, and whether it is in escrow. The invoice module
    ///        does not require the escrow either: that too is a rule of the underwriter module.
    struct Invoice {
        address principalToken;
        uint256 principalAmount;
        uint256 paidPrincipal;
        address interestToken;
        uint256 accruedInterest;
        uint256 paidInterest;
        uint256 dueDate;
        uint256 impairmentGracePeriod;
        address creditor;
        address debtor;
        bool isCanceled;
        bool isPaid;
        bool isBinding;
        TitleAssetInfo titleAsset;
    }

    /// @notice The invoice id does not exist, or `initializeInvoice` was not called for it.
    error InvoiceNotFound(uint256 invoiceId);

    /// @notice The claim's controller is not a provider this adapter supports.
    error UnknownClaimController(uint256 invoiceId, address controller);

    /// @notice Caches the immutable facts of an invoice (its controller and grace period). Must be
    ///         called once before the views below are used for `invoiceId`.
    function initializeInvoice(uint256 invoiceId) external;

    /// @notice Current snapshot of an invoice.
    function getInvoiceDetails(uint256 invoiceId) external view returns (Invoice memory);

    /// @notice ERC-721 contract that holds the invoice NFT.
    function getInvoiceContractAddress(uint256 invoiceId) external view returns (address);

    /// @notice Target and selector for registering the paid callback on the provider.
    function getSetPaidInvoiceTarget(uint256 invoiceId) external view returns (address target, bytes4 selector);

    /// @notice Target and selector for marking the invoice impaired on the provider.
    /// @dev Called by both `impairInvoice` (insurer) and `writeOffInvoice` (underwriter module or owner), so
    ///      the claim is marked impaired on the provider either way.
    function getImpairTarget(uint256 invoiceId) external view returns (address target, bytes4 selector);
}
