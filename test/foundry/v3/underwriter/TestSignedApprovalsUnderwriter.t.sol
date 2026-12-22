// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {UnderwriterModuleBaseSuite} from "./UnderwriterModuleBaseSuite.sol";
import {SignedSetup} from "./UnderwriterModuleBaseTestBase.sol";
import {SignedApprovalsUnderwriter} from "contracts/underwriters/SignedApprovalsUnderwriter.sol";
import {UnderwriterModuleBase} from "contracts/underwriters/UnderwriterModuleBase.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";

/// @notice A contract signer: valid when its key signed the digest, and while it is not switched off.
contract MockContractSigner is IERC1271 {
    address public immutable key;
    bool public off;

    constructor(address key_) {
        key = key_;
    }

    function setOff(bool off_) external {
        off = off_;
    }

    function isValidSignature(bytes32 hash, bytes memory signature) external view returns (bytes4) {
        if (off) return 0xffffffff;
        (address recovered, ECDSA.RecoverError err,) = ECDSA.tryRecover(hash, signature);
        return
            err == ECDSA.RecoverError.NoError && recovered == key
                ? IERC1271.isValidSignature.selector
                : bytes4(0xffffffff);
    }
}

/// @notice A contract signer that reverts.
contract RevertingContractSigner {
    function isValidSignature(bytes32, bytes memory) external pure returns (bytes4) {
        revert("no");
    }
}

/// @notice `SignedApprovalsUnderwriter`: the base suite, and the signed approvals.
contract TestSignedApprovalsUnderwriter is SignedSetup, UnderwriterModuleBaseSuite {
    event ApprovalUsed(bytes32 indexed digest, uint256 indexed invoiceId, uint256 nonce);
    event SignerChanged(address indexed oldSigner, address indexed newSigner);
    event ApprovalCancelled(bytes32 indexed digest, address indexed by);

    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    string internal constant APPROVAL_TYPE =
        "Approval(address creditor,address debtor,address token,uint256 amount,uint256 dueDate,uint256 impairmentGracePeriod,uint16 maxAdvanceBps,uint16 spreadBps,uint256 expiry,uint256 nonce)";

    function _err(bytes4 selector) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(selector);
    }

    function _signedData(SignedApprovalsUnderwriter.Approval memory a) internal view returns (bytes memory) {
        return _encode(a, _sign(signed, a, signerPk));
    }

    // ---- construction and settings ----

    function test_constructor_zeroCreditModule() public override {
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new SignedApprovalsUnderwriter(address(0), address(permissions), 10_000, signerAddr);
    }

    function test_constructor_zeroSigner() public {
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        new SignedApprovalsUnderwriter(address(credit), address(permissions), 10_000, address(0));
    }

    function test_setSigner() public {
        address newSigner = makeAddr("newSigner");
        vm.expectEmit(address(signed));
        emit SignerChanged(signerAddr, newSigner);
        _asOwner();
        signed.setSigner(newSigner);
        assertEq(signed.signer(), newSigner);

        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        _asOwner();
        signed.setSigner(address(0));
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, charlie, PoolRoles.OWNER));
        vm.prank(charlie);
        signed.setSigner(charlie);
    }

    /// @dev An approval signed by the old signer is refused once the signer is replaced.
    function test_setSigner_revokesOldApprovals() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        bytes memory data = _data(r);
        _asOwner();
        signed.setSigner(makeAddr("newSigner"));
        _assertRefused(r, data, _err(SignedApprovalsUnderwriter.InvalidSignature.selector));
    }

    // ---- the EIP-712 message ----

    function test_eip712_typeAndDomain() public view {
        assertEq(signed.APPROVAL_TYPEHASH(), keccak256(bytes(APPROVAL_TYPE)));
        bytes32 domain = keccak256(
            abi.encode(
                DOMAIN_TYPEHASH, keccak256("SignedApprovalsUnderwriter"), keccak256("1"), block.chainid, address(signed)
            )
        );
        assertEq(signed.domainSeparator(), domain);
        SignedApprovalsUnderwriter.Approval memory a;
        a.creditor = bob;
        a.debtor = alice;
        a.token = asset;
        a.amount = 1;
        a.dueDate = 2;
        a.impairmentGracePeriod = 7;
        a.maxAdvanceBps = 3;
        a.spreadBps = 4;
        a.expiry = 5;
        a.nonce = 6;
        bytes32 structHash =
            keccak256(abi.encode(keccak256(bytes(APPROVAL_TYPE)), bob, alice, asset, 1, 2, 7, 3, 4, 5, 6));
        assertEq(signed.approvalDigest(a), keccak256(abi.encodePacked(hex"1901", domain, structHash)));
    }

    // ---- valid, expired, reused ----

    function test_valid_usesTheApproval() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        SignedApprovalsUnderwriter.Approval memory a = _approvalFor(r);
        bytes memory data = _signedData(a);
        bytes32 digest = signed.approvalDigest(a);
        assertFalse(signed.approvalUsed(digest));

        vm.expectEmit(address(signed));
        emit ApprovalUsed(digest, r.invoiceId, a.nonce);
        IUnderwriterModule.Terms memory t = credit.underwrite(r, data);
        assertEq(t.upfrontBps, ADVANCE);
        assertEq(t.spreadBps, SPREAD);
        assertEq(t.initialInvoiceValueOverride, 0);
        assertTrue(signed.approvalUsed(digest));

        // used once
        _assertRefused(r, data, abi.encodeWithSelector(SignedApprovalsUnderwriter.ApprovalAlreadyUsed.selector, digest));
    }

    /// @dev Two identical invoices need two nonces; approvals are unordered.
    function test_unorderedNonces() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        SignedApprovalsUnderwriter.Approval memory a = _approvalFor(r);
        a.nonce = 99;
        SignedApprovalsUnderwriter.Approval memory b = _approvalFor(r);
        b.nonce = 3;
        credit.underwrite(r, _signedData(a));
        credit.underwrite(r, _signedData(b));
    }

    function test_expired() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        SignedApprovalsUnderwriter.Approval memory a = _approvalFor(r);
        bytes memory data = _signedData(a);
        vm.warp(a.expiry);
        (bool allowed,,) = signed.previewUnderwrite(r, data);
        assertTrue(allowed, "the expiry is the last good timestamp");
        vm.warp(a.expiry + 1);
        _assertRefused(r, data, _err(SignedApprovalsUnderwriter.ApprovalExpired.selector));
    }

    // ---- cancelling one approval ----

    function test_cancelApproval_byTheSigner_refusesThatApprovalOnly() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        SignedApprovalsUnderwriter.Approval memory a = _approvalFor(r);
        SignedApprovalsUnderwriter.Approval memory b = _approvalFor(r);
        bytes32 digest = signed.approvalDigest(a);

        vm.expectEmit(address(signed));
        emit ApprovalCancelled(digest, signerAddr);
        vm.prank(signerAddr);
        signed.cancelApproval(digest);
        assertTrue(signed.approvalUsed(digest));

        _assertRefused(
            r, _signedData(a), abi.encodeWithSelector(SignedApprovalsUnderwriter.ApprovalAlreadyUsed.selector, digest)
        );
        (bool allowed,,) = signed.previewUnderwrite(r, _signedData(b));
        assertTrue(allowed, "another approval of the same invoice is still good");
    }

    function test_cancelApproval_byThePoolOwner() public {
        bytes32 digest = signed.approvalDigest(_approvalFor(_bobRequest()));
        _asOwner();
        signed.cancelApproval(digest);
        assertTrue(signed.approvalUsed(digest));
    }

    function test_cancelApproval_byAnyoneElse_reverts() public {
        bytes32 digest = signed.approvalDigest(_approvalFor(_bobRequest()));
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, bob, PoolRoles.OWNER));
        signed.cancelApproval(digest);
        assertFalse(signed.approvalUsed(digest));
    }

    function test_cancelApproval_twice_emitsNothingTheSecondTime() public {
        bytes32 digest = signed.approvalDigest(_approvalFor(_bobRequest()));
        vm.prank(signerAddr);
        signed.cancelApproval(digest);
        vm.recordLogs();
        vm.prank(signerAddr);
        signed.cancelApproval(digest);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    // ---- another invoice, module, chain, signer ----

    function test_anotherInvoice_eachField() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        bytes memory data = _data(r);
        bytes memory mismatch = _err(SignedApprovalsUnderwriter.ApprovalMismatch.selector);
        IUnderwriterModule.Request memory x;

        x = _bobRequest();
        x.invoice.principalAmount += 1;
        _assertRefused(x, data, mismatch);
        x = _bobRequest();
        x.invoice.dueDate += 1;
        _assertRefused(x, data, mismatch);
        x = _bobRequest();
        x.invoice.impairmentGracePeriod += 1;
        _assertRefused(x, data, mismatch);
        x = _bobRequest();
        x.invoice.debtor = charlie;
        _assertRefused(x, data, mismatch);
        x = _bobRequest();
        x.invoice.principalToken = makeAddr("otherToken");
        _assertRefused(x, data, mismatch);
        // another creditor and factorer, allowed by the permissions
        x = _request(dave, dave);
        _assertRefused(x, data, mismatch);

        // the invoice id is not part of the approval
        x = _bobRequest();
        x.invoiceId = 42;
        _assertAccepted(x, ADVANCE, SPREAD);
    }

    function test_anotherModule() public {
        SignedApprovalsUnderwriter other =
            new SignedApprovalsUnderwriter(address(credit), address(permissions), 10_000, signerAddr);
        IUnderwriterModule.Request memory r = _bobRequest();
        SignedApprovalsUnderwriter.Approval memory a = _approvalFor(r);
        bytes memory forOther = _encode(a, _sign(other, a, signerPk));
        _assertRefused(r, forOther, _err(SignedApprovalsUnderwriter.InvalidSignature.selector));
    }

    function test_anotherChain() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        bytes memory data = _data(r);
        uint256 chain = block.chainid;
        vm.chainId(chain + 1);
        _assertRefused(r, data, _err(SignedApprovalsUnderwriter.InvalidSignature.selector));
        vm.chainId(chain);
        _assertAccepted(r, ADVANCE, SPREAD);
    }

    function test_wrongSigner() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        SignedApprovalsUnderwriter.Approval memory a = _approvalFor(r);
        _assertRefused(
            r, _encode(a, _sign(signed, a, 0xB0B)), _err(SignedApprovalsUnderwriter.InvalidSignature.selector)
        );
        // a signature of the approval with other terms
        bytes memory sig = _sign(signed, a, signerPk);
        a.spreadBps = 0;
        _assertRefused(r, _encode(a, sig), _err(SignedApprovalsUnderwriter.InvalidSignature.selector));
        // no signature, garbage signature
        _assertRefused(r, _encode(a, ""), _err(SignedApprovalsUnderwriter.InvalidSignature.selector));
        _assertRefused(r, _encode(a, hex"0102"), _err(SignedApprovalsUnderwriter.InvalidSignature.selector));
    }

    function test_malformedData() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        bytes memory malformed = _err(SignedApprovalsUnderwriter.MalformedApprovalData.selector);
        _assertRefused(r, "", malformed);
        _assertRefused(r, hex"deadbeef", malformed);
        bytes memory data = _data(r);
        // a bad offset to the signature
        assembly {
            mstore(add(data, add(32, 320)), 0xffffffff)
        }
        _assertRefused(r, data, malformed);
    }

    // ---- ERC-1271 ----

    function test_contractSigner() public {
        uint256 keyPk = 0xC0FFEE;
        MockContractSigner wallet = new MockContractSigner(vm.addr(keyPk));
        _asOwner();
        signed.setSigner(address(wallet));

        IUnderwriterModule.Request memory r = _bobRequest();
        SignedApprovalsUnderwriter.Approval memory a = _approvalFor(r);
        bytes memory data = _encode(a, _sign(signed, a, keyPk));

        // the wallet's own rules decide, at the moment of use
        wallet.setOff(true);
        _assertRefused(r, data, _err(SignedApprovalsUnderwriter.InvalidSignature.selector));
        wallet.setOff(false);
        (bool allowed,,) = signed.previewUnderwrite(r, data);
        assertTrue(allowed);
        IUnderwriterModule.Terms memory t = credit.underwrite(r, data);
        assertEq(t.upfrontBps, ADVANCE);
        assertTrue(signed.approvalUsed(signed.approvalDigest(a)));
        // the key's own signature is not the wallet's: an EOA signature is checked against the
        // signer address, never against a recovered one
        _assertRefused(r, _data(r), _err(SignedApprovalsUnderwriter.InvalidSignature.selector));
    }

    function test_revertingContractSigner_isARefusal() public {
        RevertingContractSigner wallet = new RevertingContractSigner();
        _asOwner();
        signed.setSigner(address(wallet));
        IUnderwriterModule.Request memory r = _bobRequest();
        _assertRefused(r, _data(r), _err(SignedApprovalsUnderwriter.InvalidSignature.selector));
    }

    // ---- preview for an invoice not created yet ----

    function test_preview_invoiceNotCreatedYet() public {
        IUnderwriterModule.Request memory r = _bobRequest();
        r.invoiceId = 0;
        bytes memory data = _data(r);
        (bool allowed, IUnderwriterModule.Terms memory t, bytes memory refusal) = signed.previewUnderwrite(r, data);
        assertTrue(allowed);
        assertEq(refusal.length, 0);
        assertEq(t.upfrontBps, ADVANCE);
        assertEq(t.spreadBps, SPREAD);
        // the same approval then funds the invoice once it exists, under its id
        r.invoiceId = 17;
        credit.underwrite(r, data);
    }

    // ---- limits on top of the signature ----

    function test_limitsApplyOnTopOfTheSignature() public {
        _asOwner();
        signed.setMaxUpfrontBps(5000);
        _asOwner();
        signed.setFactorerSpread(bob, 900);
        IUnderwriterModule.Request memory r = _bobRequest();
        r.factorerUpfrontBps = 5000;
        _assertAccepted(r, 5000, 900);
        // a signed spread above the floor is kept
        _asOwner();
        signed.setFactorerSpread(bob, 100);
        _assertAccepted(r, 5000, SPREAD);
        // and a refusing limit refuses a valid signature
        permissions.revoke(bob);
        _assertRefused(r, abi.encodeWithSelector(UnderwriterModuleBase.UnauthorizedFactoring.selector, bob));
    }

    /// @dev A refusal after the request checks returns no terms, even when the factorer has a spread.
    function test_refusal_returnsNoTerms_withAFactorerSpread() public {
        _asOwner();
        signed.setFactorerSpread(bob, 900);
        IUnderwriterModule.Request memory r = _bobRequest();
        SignedApprovalsUnderwriter.Approval memory a = _approvalFor(r);
        _assertRefused(r, _encode(a, _sign(signed, a, 0xB0B)), _err(SignedApprovalsUnderwriter.InvalidSignature.selector));
    }

    // ---- INV-29 by fuzz over the approval ----

    function testFuzz_INV_29_signed(
        uint8 tweak,
        uint256 warpBy,
        uint16 maxAdvanceBps,
        uint16 spreadBps,
        bool useTwice,
        bool wrongKey
    ) public {
        IUnderwriterModule.Request memory r = _bobRequest();
        SignedApprovalsUnderwriter.Approval memory a = _approvalFor(r);
        a.maxAdvanceBps = maxAdvanceBps;
        a.spreadBps = spreadBps;
        bytes memory data = _encode(a, _sign(signed, a, wrongKey ? 0xB0B : signerPk));
        tweak = tweak % 6;
        if (tweak == 1) r.invoice.principalAmount += 1;
        else if (tweak == 2) r.invoice.dueDate -= 1;
        else if (tweak == 3) r.invoice.debtor = charlie;
        else if (tweak == 4) r.invoice.principalToken = charlie;
        else if (tweak == 5) data = abi.encodePacked(data, uint8(1)); // trailing byte: still decodes
        if (useTwice) {
            (bool used,) = address(credit).call(abi.encodeCall(credit.underwrite, (r, data)));
            used; // either outcome is a state to compare in
        }
        vm.warp(block.timestamp + bound(warpBy, 0, 2 days));
        _assertPreviewIsUnderwrite(r, data);
    }
}
