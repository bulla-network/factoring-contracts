// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {PoolRoles} from "../interfaces/IV3Errors.sol";
import {UnderwriterLimits} from "./UnderwriterLimits.sol";

/// @title SignedApprovalsUnderwriter
/// @notice The underwriter module of a pool whose back end pays no gas: a credit officer judges
///         an invoice off chain and signs its terms (EIP-712); the factorer passes the approval
///         and the signature in `underwriterData`; the module verifies them, and its on-chain
///         limits (`UnderwriterLimits`), in the funding call.
/// @dev An approval covers the invoice's details, not its id: the creditor, the debtor, the
///      principal token, the principal amount, the due date and the impairment grace period (the
///      creditor sets it when creating the invoice, and it decides from when the insurer can
///      impair it), with the terms approved
///      (`maxAdvanceBps`, `spreadBps`) and an `expiry`. It can therefore be signed before the
///      invoice exists, and the factorer can create and fund the invoice in one transaction.
///      `nonce` is chosen freely by the signer: approvals are unordered and can be signed in
///      parallel, and two invoices with the same details need two nonces.
///
///      The EIP-712 domain is `SignedApprovalsUnderwriter`, version `1`, with the chain id and
///      this module's address as `verifyingContract`, so a signature is good for this module
///      on this chain only. The signature is checked with OpenZeppelin `SignatureChecker`
///      against `signer`, the address the pool owner set, and never against a recovered
///      address, so a contract signer (ERC-1271) works (ACL-17, ACL-18).
///
///      `underwriterData` is `abi.encode(Approval approval, bytes signature)`. The decision, in
///      this order after the limits on the request: the data decodes
///      (`MalformedApprovalData`); the approval's details are the invoice's
///      (`ApprovalMismatch`); `block.timestamp <= expiry` (`ApprovalExpired`); the approval was
///      not used (`ApprovalAlreadyUsed`); the signature is the signer's (`InvalidSignature`).
///      The terms are then `maxAdvanceBps` and `spreadBps`, bounded by the limits on the terms
///      (the cap on the advance rate, the spread floor `spreadOf(factorer)`), and an
///      `initialInvoiceValueOverride` of 0: the invoice is priced on what it still owes at
///      funding.
///
///      Used once: `underwrite` marks the approval's EIP-712 digest used when it accepts. The
///      mark reverts with the funding if anything later in the funding fails. The pool owner or
///      the signer cancels one approval with `cancelApproval`, which marks its digest the same
///      way. Replacing the signer revokes every approval it signed that is not used yet.
contract SignedApprovalsUnderwriter is UnderwriterLimits, EIP712 {
    /// @notice An approval signed by `signer`.
    /// @param creditor The invoice's creditor, who is the factorer.
    /// @param debtor The invoice's debtor.
    /// @param token The invoice's principal token.
    /// @param amount The invoice's principal amount (`principalAmount`).
    /// @param dueDate The invoice's due date.
    /// @param impairmentGracePeriod The invoice's impairment grace period, in seconds.
    /// @param maxAdvanceBps Most the pool may advance, in bps of the invoice's value.
    /// @param spreadBps Pool owner's margin, in bps a year, on top of the rate model's quote.
    /// @param expiry Last timestamp the approval can be used at.
    /// @param nonce Any value the signer chooses, so that identical details can be approved twice.
    struct Approval {
        address creditor;
        address debtor;
        address token;
        uint256 amount;
        uint256 dueDate;
        uint256 impairmentGracePeriod;
        uint16 maxAdvanceBps;
        uint16 spreadBps;
        uint256 expiry;
        uint256 nonce;
    }

    /// @notice The EIP-712 type hash of `Approval`.
    bytes32 public constant APPROVAL_TYPEHASH = keccak256(
        "Approval(address creditor,address debtor,address token,uint256 amount,uint256 dueDate,uint256 impairmentGracePeriod,uint16 maxAdvanceBps,uint16 spreadBps,uint256 expiry,uint256 nonce)"
    );

    /// @notice `underwriterData` is not `abi.encode(Approval, bytes)`.
    error MalformedApprovalData();
    /// @notice The approval's creditor, debtor, token, amount, due date or impairment grace
    ///         period is not the invoice's.
    error ApprovalMismatch();
    /// @notice The approval's `expiry` has passed.
    error ApprovalExpired();
    /// @notice The approval with this digest has already funded an invoice, or was cancelled.
    error ApprovalAlreadyUsed(bytes32 digest);
    /// @notice The signature is not `signer`'s for this approval.
    error InvalidSignature();

    /// @notice An approval funded `invoiceId`.
    event ApprovalUsed(bytes32 indexed digest, uint256 indexed invoiceId, uint256 nonce);
    /// @notice The approval with this digest was cancelled by `by`, the pool owner or the signer.
    event ApprovalCancelled(bytes32 indexed digest, address indexed by);
    /// @notice The signer changed.
    event SignerChanged(address indexed oldSigner, address indexed newSigner);

    /// @notice The address whose signature approves an invoice: an EOA or an ERC-1271 contract.
    address public signer;

    /// @notice Whether the approval with this EIP-712 digest has funded an invoice or was
    ///         cancelled: it funds nothing any more.
    mapping(bytes32 => bool) public approvalUsed;

    /// @param creditModule_ The invoice module this module serves. Immutable.
    /// @param factoringPermissions_ The factoring permissions contract, or zero for none.
    /// @param signer_ The signer. Not zero.
    constructor(address creditModule_, address factoringPermissions_, address signer_)
        UnderwriterLimits(creditModule_, factoringPermissions_)
        EIP712("SignedApprovalsUnderwriter", "1")
    {
        if (signer_ == address(0)) revert ZeroAddress();
        signer = signer_;
    }

    /// @notice Replaces the signer. Pool owner only; `ZeroAddress` for zero. Approvals the old
    ///         signer signed are no longer accepted.
    function setSigner(address newSigner) external onlyOwner {
        if (newSigner == address(0)) revert ZeroAddress();
        emit SignerChanged(signer, newSigner);
        signer = newSigner;
    }

    /// @notice Cancels one approval before it is used: marks its digest (`approvalDigest`) used.
    ///         The pool owner or the signer; `Unauthorized(caller, PoolRoles.OWNER)` for anyone
    ///         else. Cancelling a digest already used or cancelled changes nothing and emits
    ///         nothing. The digest need not be of an approval that was signed.
    function cancelApproval(bytes32 digest) external {
        if (msg.sender != signer && msg.sender != owner()) revert Unauthorized(msg.sender, PoolRoles.OWNER);
        if (approvalUsed[digest]) return;
        approvalUsed[digest] = true;
        emit ApprovalCancelled(digest, msg.sender);
    }

    /// @notice The EIP-712 domain separator of this module on this chain.
    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    /// @notice The EIP-712 digest the signer signs for `approval`, and that marks it used.
    function approvalDigest(Approval memory approval) public view returns (bytes32) {
        return _hashTypedDataV4(
            keccak256(
                abi.encode(
                    APPROVAL_TYPEHASH,
                    approval.creditor,
                    approval.debtor,
                    approval.token,
                    approval.amount,
                    approval.dueDate,
                    approval.impairmentGracePeriod,
                    approval.maxAdvanceBps,
                    approval.spreadBps,
                    approval.expiry,
                    approval.nonce
                )
            )
        );
    }

    /// @notice Decodes `underwriterData`. Reverts when it is not `abi.encode(Approval, bytes)`.
    /// @dev External so the decision can call it in a `try` and refuse malformed data without
    ///      reverting.
    function decodeApprovalData(bytes calldata data) external pure returns (Approval memory, bytes memory) {
        return abi.decode(data, (Approval, bytes));
    }

    function _proposeTerms(Request calldata request, bytes calldata data)
        internal
        view
        override
        returns (Terms memory terms, bytes memory refusal)
    {
        Approval memory approval;
        bytes memory signature;
        try this.decodeApprovalData(data) returns (Approval memory a, bytes memory s) {
            (approval, signature) = (a, s);
        } catch {
            return (terms, abi.encodeWithSelector(MalformedApprovalData.selector));
        }

        if (
            approval.creditor != request.invoice.creditor || approval.debtor != request.invoice.debtor
                || approval.token != request.invoice.principalToken
                || approval.amount != request.invoice.principalAmount || approval.dueDate != request.invoice.dueDate
                || approval.impairmentGracePeriod != request.invoice.impairmentGracePeriod
        ) {
            return (terms, abi.encodeWithSelector(ApprovalMismatch.selector));
        }
        if (block.timestamp > approval.expiry) return (terms, abi.encodeWithSelector(ApprovalExpired.selector));

        bytes32 digest = approvalDigest(approval);
        if (approvalUsed[digest]) return (terms, abi.encodeWithSelector(ApprovalAlreadyUsed.selector, digest));
        if (!SignatureChecker.isValidSignatureNow(signer, digest, signature)) {
            return (terms, abi.encodeWithSelector(InvalidSignature.selector));
        }

        terms.upfrontBps = approval.maxAdvanceBps;
        terms.spreadBps = approval.spreadBps;
    }

    /// @dev Marks the approval used. `data` decoded in `_proposeTerms`, so it decodes here.
    function _onAccept(Request calldata request, bytes calldata data, Terms memory terms) internal override {
        super._onAccept(request, data, terms);
        (Approval memory approval,) = abi.decode(data, (Approval, bytes));
        bytes32 digest = approvalDigest(approval);
        approvalUsed[digest] = true;
        emit ApprovalUsed(digest, request.invoiceId, approval.nonce);
    }
}
