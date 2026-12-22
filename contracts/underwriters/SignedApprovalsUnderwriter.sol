// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {PoolRoles} from "../interfaces/IV3Errors.sol";
import {UnderwriterModuleBase} from "./UnderwriterModuleBase.sol";

/// @title SignedApprovalsUnderwriter
/// @notice Not in the V3.0 audit scope and not used by a pool today. Kept to show that
///         `IUnderwriterModule` carries an approval signed off chain and used once.
/// @dev `underwriterData` is `abi.encode(Approval, bytes signature)`. The approval names the
///      invoice's details, not its id, so it can be signed before the invoice exists. On top of
///      the base's checks, the approval must match the invoice, not be expired, used or
///      cancelled, and be signed by `signer` (EIP-712, `SignatureChecker`). Its terms are then
///      capped by `maxUpfrontBps` and raised to the factorer's spread.
///      The signer is set by the pool owner, not named in the message, so ACL-17 as written
///      does not cover this contract.
contract SignedApprovalsUnderwriter is UnderwriterModuleBase, EIP712 {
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

    bytes32 public constant APPROVAL_TYPEHASH = keccak256(
        "Approval(address creditor,address debtor,address token,uint256 amount,uint256 dueDate,uint256 impairmentGracePeriod,uint16 maxAdvanceBps,uint16 spreadBps,uint256 expiry,uint256 nonce)"
    );

    error MalformedApprovalData();
    error ApprovalMismatch();
    error ApprovalExpired();
    error ApprovalAlreadyUsed(bytes32 digest);
    error InvalidSignature();

    event ApprovalUsed(bytes32 indexed digest, uint256 indexed invoiceId, uint256 nonce);
    event ApprovalCancelled(bytes32 indexed digest, address indexed by);
    event SignerChanged(address indexed oldSigner, address indexed newSigner);

    address public signer;

    mapping(bytes32 => bool) public approvalUsed;

    constructor(address creditModule_, address factoringPermissions_, uint16 maxUpfrontBps_, address signer_)
        UnderwriterModuleBase(creditModule_, factoringPermissions_, maxUpfrontBps_)
        EIP712("SignedApprovalsUnderwriter", "1")
    {
        if (signer_ == address(0)) revert ZeroAddress();
        signer = signer_;
    }

    /// @notice Replaces the signer, which revokes every unused approval of the old one.
    function setSigner(address newSigner) external onlyOwner {
        if (newSigner == address(0)) revert ZeroAddress();
        emit SignerChanged(signer, newSigner);
        signer = newSigner;
    }

    /// @notice Marks an approval used. Pool owner or signer.
    function cancelApproval(bytes32 digest) external {
        if (msg.sender != signer && msg.sender != owner()) revert Unauthorized(msg.sender, PoolRoles.OWNER);
        if (approvalUsed[digest]) return;
        approvalUsed[digest] = true;
        emit ApprovalCancelled(digest, msg.sender);
    }

    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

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

    /// @dev External so that `_proposeTerms` can catch malformed data instead of reverting.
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

    function _onAccept(Request calldata request, bytes calldata data, Terms memory terms) internal override {
        super._onAccept(request, data, terms);
        (Approval memory approval,) = abi.decode(data, (Approval, bytes));
        bytes32 digest = approvalDigest(approval);
        approvalUsed[digest] = true;
        emit ApprovalUsed(digest, request.invoiceId, approval.nonce);
    }
}
