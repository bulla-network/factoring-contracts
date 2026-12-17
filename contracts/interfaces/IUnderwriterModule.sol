// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IInvoiceProviderAdapterV3} from "./IInvoiceProviderAdapterV3.sol";

/// @title IUnderwriterModule
/// @notice The module an `InvoiceFactoringModule` asks, at funding, whether an invoice may be
///         funded and on what terms. Invariants: docs/v3/invariants.md, group INV (INV-14,
///         INV-28, INV-29).
/// @dev It sits under one credit module (`creditModule()`), which names it
///      (`IInvoiceFactoringModule.underwriterModule()`) and calls it inside `fundInvoices`. It
///      holds every rule about which invoices a pool funds, and for whom, so that the credit
///      module holds none: who may be a factorer and who may receive an advance (the V2.2
///      factoring permissions) are its rules too. PoolCore, the vaults and the queue do not
///      know it exists, and a credit module of another kind may have none.
///
///      How it decides is its own business, and is what lets one credit module serve pools
///      that work differently. Three kinds are planned (DEV-3282); none is part of this
///      interface:
///      - rules only: it checks limits it can read on chain (a maximum advance rate, a
///        maximum time to the due date, who the debtor is, a cap per borrower) and returns
///        the terms its owner configured. Such a pool needs no back end and no underwriter
///        transaction: the factorer's funding call is the only one;
///      - signed approvals: a credit officer judges off chain and signs the terms; the
///        factorer passes the signature in `data`; the module verifies it, and its on-chain
///        limits, in the funding call. The underwriter pays no gas;
///      - stored approvals: an underwriter address sends approvals ahead of funding, as V2.2
///        `approveInvoices` does, and the module returns what it stored. This is the V2.2
///        behaviour, and the one the V2-equivalence configuration uses.
///
///      What the credit module guarantees it:
///      - the credit module makes its own checks on the invoice before the call (it is in the
///        pool's asset, not cancelled, not paid and still owes something:
///        `IInvoiceFactoringModule.invoiceRefusal`) and checks the terms returned after it
///        (`0 < factorerUpfrontBps <= upfrontBps <= 10_000`). An underwriter module repeats
///        neither: its answer, and its preview, cover its own rules only;
///      - `underwrite` is called once for every invoice funded, in the funding transaction,
///        with the invoice exactly as the adapter reports it in that call, and before the
///        module draws capital or pays anyone;
///      - if anything later in that transaction fails, the call's effects revert with it. The
///        module may therefore use up what it approved on (a stored approval, a signature, room
///        under a cap) in `underwrite`;
///      - neither `fundInvoices` nor the fill of a funding request can be re-entered, so a
///        call back into the credit module from `underwrite` reverts.
///
///      Funding requests. An invoice is also funded some time after its factorer asked, when
///      the pool has the capital (`IInvoiceFactoringModule`, "Funding requests"). `underwrite`
///      is then called in the fill, not at the request, with the request's factorer, receiver,
///      advance and `data`, and the guarantees above hold for that call. What the module
///      approves on (a stored approval, a signature) must therefore still be good at the fill.
///      The `previewUnderwrite` the credit module makes when the request is recorded commits
///      the module to nothing.
///
///      What it judges. The invoice in the request, as given: it does not look the invoice
///      up at the invoice protocol. In `underwrite` the request comes from the credit module,
///      which read the invoice from the adapter in that call. In `previewUnderwrite` it comes
///      from whoever asks, so the preview also answers for an invoice that does not exist
///      yet: a factorer can learn whether the pool would fund an invoice, and on what terms,
///      before creating it.
///
///      What it cannot do. It returns an advance rate and a spread; it does not set the
///      interest rate, which is the quote of the pool's rate model
///      (`IInvoiceFactoringModule`, "Pricing"). It holds no asset of the pool, needs no
///      allowance and has no role on PoolCore, the vaults, the queue or the fee escrow.
///      The pool trusts it for which invoices are funded, as a V2.2 pool trusts its
///      underwriter address, and for nothing else.
interface IUnderwriterModule {
    /// @notice One invoice a factorer asks the pool to fund.
    /// @param invoiceId The invoice. 0 in a preview for an invoice that is not created yet.
    /// @param factorer The caller of `fundInvoices`: the invoice's creditor.
    /// @param receiver Address the advance is paid to: the factorer, or the address it named.
    /// @param factorerUpfrontBps Advance the factorer asks for, in bps of the invoice's value.
    /// @param invoice The invoice as the adapter reports it in the funding call. In a preview
    ///        for an invoice not created yet, the details it will have.
    struct Request {
        uint256 invoiceId;
        address factorer;
        address receiver;
        uint16 factorerUpfrontBps;
        IInvoiceProviderAdapterV3.Invoice invoice;
    }

    /// @notice Terms on which the invoice may be funded.
    /// @param upfrontBps Most the pool may advance, in bps of the invoice's value. From 1 to
    ///        10_000; the credit module reverts on any other value, and when
    ///        `factorerUpfrontBps` exceeds it.
    /// @param spreadBps Pool owner's margin, in bps a year, added on top of the interest rate.
    /// @param initialInvoiceValueOverride Invoice value to price on. 0 uses what the invoice
    ///        still owes, as the V2.2 field of the same name.
    struct Terms {
        uint16 upfrontBps;
        uint16 spreadBps;
        uint256 initialInvoiceValueOverride;
    }

    /// @notice The credit module this underwriter module serves. Immutable.
    function creditModule() external view returns (address);

    /// @notice Decides whether `request` is funded and on what terms. Reverts when it is not.
    /// @dev Callable only by `creditModule()` (`IV3Errors.Unauthorized` otherwise): the call
    ///      may use up an approval or count against a limit, so nobody else may make it.
    ///      A refusal reverts with an error of the implementation that says why.
    /// @param request The invoice, the factorer, the receiver and the advance asked for.
    /// @param data Whatever the implementation needs from the factorer, passed through
    ///        unread by the credit module (`FundInvoiceParams.underwriterData`): a signed
    ///        approval, or nothing.
    /// @return terms The terms the credit module funds the invoice on.
    function underwrite(Request calldata request, bytes calldata data) external returns (Terms memory terms);

    /// @notice What `underwrite` would do for the same arguments in the current state, without
    ///         changing anything. For factorers, front ends and the lens.
    /// @dev Never reverts on a refusal, and never because the invoice does not exist: the
    ///      invoice is `request.invoice` as given, and is not looked up. `allowed` is true,
    ///      with the same `terms`, exactly when `underwrite` called now by the credit module
    ///      with the same arguments would return them.
    ///
    ///      Called with `invoiceId` 0 and the details of an invoice not created yet, it says
    ///      whether that invoice would be funded once it exists with those details. An
    ///      implementation whose approvals are tied to an invoice id (stored approvals) cannot
    ///      tell that case from invoice 0 itself, which is a real invoice: it answers from the
    ///      approval stored for invoice 0, so `allowed == false` unless there is one. The answer
    ///      commits nobody: the module's limits
    ///      and configuration can change before the funding, and only an approval the module
    ///      accepts at funding (a signature, for the signed kind) is a commitment.
    ///
    ///      To preview an existing invoice by its id, with the request built as
    ///      `fundInvoices` builds it, use `IInvoiceFactoringModule.previewUnderwriteById`.
    /// @return allowed Whether the invoice would be funded.
    /// @return terms The terms, when `allowed`.
    /// @return refusal When not `allowed`, the error data `underwrite` would revert with.
    function previewUnderwrite(Request calldata request, bytes calldata data)
        external
        view
        returns (bool allowed, Terms memory terms, bytes memory refusal);
}
