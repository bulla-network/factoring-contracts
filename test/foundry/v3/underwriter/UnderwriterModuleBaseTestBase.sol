// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {UnderwriterModuleBase} from "contracts/underwriters/UnderwriterModuleBase.sol";
import {SignedApprovalsUnderwriter} from "contracts/underwriters/SignedApprovalsUnderwriter.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {
    UnderwriterMockSettings,
    UnderwriterMockPoolCore,
    UnderwriterMockPermissions,
    UnderwriterMockAdapter,
    UnderwriterMockCreditModule
} from "./mocks/UnderwriterMocks.sol";

/// @notice Shared setup of the tests of `UnderwriterModuleBase` and of the module built on it,
///         against mocks of the invoice module and its pool. A setup says how the module is
///         deployed, what valid `underwriterData` is, and what terms it gives.
abstract contract UnderwriterModuleBaseTestBase is Test {
    UnderwriterModuleBase internal lim;
    UnderwriterMockSettings internal settings;
    UnderwriterMockPoolCore internal pool;
    UnderwriterMockPermissions internal permissions;
    UnderwriterMockAdapter internal adapter;
    UnderwriterMockCreditModule internal credit;

    address internal poolOwner = makeAddr("poolOwner");
    address internal bob = makeAddr("bob"); // factorer, creditor, allowed
    address internal alice = makeAddr("alice"); // debtor
    address internal charlie = makeAddr("charlie"); // not allowed
    address internal dave = makeAddr("dave"); // allowed receiver
    address internal asset = makeAddr("asset");

    /// @dev The upfront the module gives as deployed, and the spread a signed approval carries.
    uint16 internal constant ADVANCE = 8000;
    uint16 internal constant SPREAD = 300;
    uint256 internal constant INVOICE_AMOUNT = 100_000;
    uint256 internal dueBy;

    function setUp() public virtual {
        vm.warp(1_700_000_000);
        dueBy = block.timestamp + 30 days;
        settings = new UnderwriterMockSettings(poolOwner);
        pool = new UnderwriterMockPoolCore(asset, address(settings));
        permissions = new UnderwriterMockPermissions();
        adapter = new UnderwriterMockAdapter();
        credit = new UnderwriterMockCreditModule(address(pool), address(adapter));
        lim = _deploy();
        credit.setUnderwriterModule(address(lim));
        permissions.allow(bob);
        permissions.allow(dave);
    }

    // ------------------------------------------------------------------
    // What each module's setup provides
    // ------------------------------------------------------------------

    function _deploy() internal virtual returns (UnderwriterModuleBase);

    /// @dev `maxUpfrontBps` as deployed.
    function _deployedMaxUpfront() internal view virtual returns (uint16);

    /// @dev The upfront the module returns when `maxUpfrontBps` is `cap`.
    function _expectedUpfront(uint16 cap) internal view virtual returns (uint16);

    /// @dev Valid `underwriterData` for `request`, used once.
    function _data(IUnderwriterModule.Request memory request) internal virtual returns (bytes memory);

    /// @dev The spread the module returns when the factorer's spread is `floor`.
    function _expectedSpread(uint16 floor) internal view virtual returns (uint16);

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _invoice() internal view returns (IInvoiceProviderAdapterV3.Invoice memory inv) {
        inv.principalToken = asset;
        inv.principalAmount = INVOICE_AMOUNT;
        inv.interestToken = asset;
        inv.dueDate = dueBy;
        inv.impairmentGracePeriod = 60 days;
        inv.creditor = bob;
        inv.debtor = alice;
    }

    function _request(address factorer, address receiver) internal view returns (IUnderwriterModule.Request memory r) {
        r.invoiceId = 1;
        r.factorer = factorer;
        r.receiver = receiver;
        r.factorerUpfrontBps = ADVANCE;
        r.invoice = _invoice();
        r.invoice.creditor = factorer;
    }

    function _bobRequest() internal view returns (IUnderwriterModule.Request memory) {
        return _request(bob, bob);
    }

    /// @dev Asserts the preview and `underwrite` both accept `r` with these terms.
    function _assertAccepted(IUnderwriterModule.Request memory r, uint16 upfront, uint16 spread) internal {
        bytes memory data = _data(r);
        (bool allowed, IUnderwriterModule.Terms memory p, bytes memory refusal) = lim.previewUnderwrite(r, data);
        assertTrue(allowed, "preview allows");
        assertEq(refusal.length, 0, "no refusal");
        IUnderwriterModule.Terms memory t = credit.underwrite(r, data);
        assertEq(t.upfrontBps, upfront, "upfrontBps");
        assertEq(t.spreadBps, spread, "spreadBps");
        assertEq(t.initialInvoiceValueOverride, 0, "priced on what the invoice owes");
        assertEq(keccak256(abi.encode(p)), keccak256(abi.encode(t)), "INV-29: preview terms are underwrite's");
    }

    /// @dev Asserts the preview and `underwrite` both refuse `r` with `err`.
    function _assertRefused(IUnderwriterModule.Request memory r, bytes memory err) internal {
        _assertRefused(r, _data(r), err);
    }

    function _assertRefused(IUnderwriterModule.Request memory r, bytes memory data, bytes memory err) internal {
        (bool allowed, IUnderwriterModule.Terms memory p, bytes memory refusal) = lim.previewUnderwrite(r, data);
        assertFalse(allowed, "preview refuses");
        assertEq(refusal, err, "refusal");
        assertEq(keccak256(abi.encode(p)), keccak256(abi.encode(IUnderwriterModule.Terms(0, 0, 0))), "no terms on a refusal");
        vm.expectRevert(err);
        credit.underwrite(r, data);
    }

    /// @dev INV-29 in one state: what the preview answers is what `underwrite` does.
    function _assertPreviewIsUnderwrite(IUnderwriterModule.Request memory r, bytes memory data) internal {
        (bool allowed, IUnderwriterModule.Terms memory p, bytes memory refusal) = lim.previewUnderwrite(r, data);
        (bool ok, bytes memory ret) = address(credit).call(abi.encodeCall(credit.underwrite, (r, data)));
        assertEq(ok, allowed, "INV-29: allowed exactly when underwrite returns");
        if (ok) {
            assertEq(keccak256(ret), keccak256(abi.encode(p)), "INV-29: same terms");
        } else {
            assertEq(ret, refusal, "INV-29: refusal is the revert data");
        }
    }

    function _asOwner() internal {
        vm.prank(poolOwner);
    }
}

/// @notice Deploys an `UnderwriterModuleBase` with the mock permissions and an upfront of ADVANCE.
abstract contract BaseSetup is UnderwriterModuleBaseTestBase {
    function _deploy() internal virtual override returns (UnderwriterModuleBase) {
        return new UnderwriterModuleBase(address(credit), address(permissions), ADVANCE);
    }

    function _deployedMaxUpfront() internal view virtual override returns (uint16) {
        return ADVANCE;
    }

    function _expectedUpfront(uint16 cap) internal view virtual override returns (uint16) {
        return cap;
    }

    function _data(IUnderwriterModule.Request memory) internal virtual override returns (bytes memory) {
        return "";
    }

    function _expectedSpread(uint16 floor) internal view virtual override returns (uint16) {
        return floor;
    }
}

/// @notice Deploys a `SignedApprovalsUnderwriter` with the mock permissions, an EOA signer and an
///         upfront cap of 100%. A valid approval gives ADVANCE and SPREAD.
abstract contract SignedSetup is UnderwriterModuleBaseTestBase {
    SignedApprovalsUnderwriter internal signed;
    uint256 internal signerPk = 0xA11CE;
    address internal signerAddr;
    uint256 internal nonceCounter;

    function _deploy() internal virtual override returns (UnderwriterModuleBase) {
        signerAddr = vm.addr(signerPk);
        signed = new SignedApprovalsUnderwriter(address(credit), address(permissions), 10_000, signerAddr);
        return signed;
    }

    function _deployedMaxUpfront() internal view virtual override returns (uint16) {
        return 10_000;
    }

    function _expectedUpfront(uint16 cap) internal view virtual override returns (uint16) {
        return cap < ADVANCE ? cap : ADVANCE;
    }

    function _approvalFor(IUnderwriterModule.Request memory r)
        internal
        returns (SignedApprovalsUnderwriter.Approval memory a)
    {
        a.creditor = r.invoice.creditor;
        a.debtor = r.invoice.debtor;
        a.token = r.invoice.principalToken;
        a.amount = r.invoice.principalAmount;
        a.dueDate = r.invoice.dueDate;
        a.impairmentGracePeriod = r.invoice.impairmentGracePeriod;
        a.maxAdvanceBps = ADVANCE;
        a.spreadBps = SPREAD;
        a.expiry = block.timestamp + 1 days;
        a.nonce = ++nonceCounter;
    }

    function _sign(SignedApprovalsUnderwriter m, SignedApprovalsUnderwriter.Approval memory a, uint256 pk)
        internal
        view
        returns (bytes memory)
    {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, m.approvalDigest(a));
        return abi.encodePacked(r, s, v);
    }

    function _encode(SignedApprovalsUnderwriter.Approval memory a, bytes memory sig)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encode(a, sig);
    }

    function _data(IUnderwriterModule.Request memory r) internal virtual override returns (bytes memory) {
        SignedApprovalsUnderwriter.Approval memory a = _approvalFor(r);
        return _encode(a, _sign(signed, a, signerPk));
    }

    function _expectedSpread(uint16 floor) internal view virtual override returns (uint16) {
        return floor > SPREAD ? floor : SPREAD;
    }
}
