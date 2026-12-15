// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {InvoiceFactoringModule} from "contracts/InvoiceFactoringModule.sol";
import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {CreditModuleBase} from "./CreditModuleBase.sol";
import {CreditMockUnderwriter} from "./mocks/CreditMocks.sol";

/// @notice Initialization, wiring, the owner's setters and the members this ticket does not build.
contract TestCreditAccess is CreditModuleBase {
    function test_initialize_wiring() public view {
        assertEq(module.poolCore(), address(pool));
        assertEq(address(module.assetAddress()), address(asset));
        assertEq(address(module.settings()), address(settings));
        assertEq(module.feeEscrow(), address(escrow));
        assertEq(address(module.registry()), address(registry));
        assertEq(module.underwriterModule(), address(underwriter));
        assertEq(module.adminFeeBps(), ADMIN_FEE_BPS);
        assertEq(module.insuranceFeeBps(), INSURANCE_FEE_BPS);
        assertEq(asset.allowance(address(module), address(pool)), type(uint256).max, "the one standing allowance");
        assertEq(module.drawnCapital(), 0);
    }

    function test_initialize_implementationLockedCloneOnce() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        _initialize(implementation, address(underwriter));
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        _initialize(module, address(underwriter));
    }

    function test_initialize_reverts() public {
        InvoiceFactoringModule m = InvoiceFactoringModule(Clones.clone(address(implementation)));
        CreditMockUnderwriter u = new CreditMockUnderwriter(address(module)); // serves another module
        vm.expectRevert(
            abi.encodeWithSelector(IInvoiceFactoringModule.UnderwriterModuleMismatch.selector, address(u), address(module))
        );
        _initialize(m, address(u));

        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        m.initialize(address(0), IInvoiceProviderAdapterV3(address(provider)), address(u), 0, 0, 0, 0, 1, 0);

        u.setCreditModule(address(m));
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.ParameterOutOfBounds.selector, bytes32("minRateBps"), 2, 0, 1));
        m.initialize(address(pool), IInvoiceProviderAdapterV3(address(provider)), address(u), 2, 1, 0, 0, 1, 0);
    }

    function test_ownerSetters_onlyOwner() public {
        bytes memory err = abi.encodeWithSelector(IV3Errors.Unauthorized.selector, stranger, PoolRoles.OWNER);
        vm.startPrank(stranger);
        vm.expectRevert(err);
        module.setAdminFeeBps(1);
        vm.expectRevert(err);
        module.setInsuranceParams(1, 1, 1);
        vm.expectRevert(err);
        module.setUnderwriterModule(address(underwriter));
        vm.stopPrank();

        // The owner is read from the settings contract at the call (ACL-10).
        settings.setOwner(stranger);
        vm.prank(stranger);
        module.setAdminFeeBps(77);
        assertEq(module.adminFeeBps(), 77);
    }

    function test_setters_bounds() public {
        vm.startPrank(owner);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        module.setAdminFeeBps(10_001);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        module.setInsuranceParams(10_001, 1, 1);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        module.setInsuranceParams(1, 10_001, 1);
        vm.expectRevert(IInvoiceFactoringModule.InvalidPercentage.selector);
        module.setInsuranceParams(1, 1, 10_001);
        vm.stopPrank();
    }

    function test_setUnderwriterModule() public {
        CreditMockUnderwriter next = new CreditMockUnderwriter(address(module));
        vm.expectEmit(true, true, false, false, address(module));
        emit IInvoiceFactoringModule.UnderwriterModuleChanged(address(underwriter), address(next));
        vm.prank(owner);
        module.setUnderwriterModule(address(next));
        assertEq(module.underwriterModule(), address(next));

        vm.prank(owner);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        module.setUnderwriterModule(address(0));

        CreditMockUnderwriter wrong = new CreditMockUnderwriter(stranger);
        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(IInvoiceFactoringModule.UnderwriterModuleMismatch.selector, address(wrong), stranger)
        );
        module.setUnderwriterModule(address(wrong));
    }

    function test_underwrite_onlyFromTheCreditModule() public {
        IUnderwriterModule.Request memory req;
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(CreditMockUnderwriter.NotCreditModule.selector, stranger));
        underwriter.underwrite(req, "");
    }

    function test_previewUnderwriteById_passesTheRequestThrough() public {
        uint256 id = _createInvoice(10_000e6, 30);
        provider.initializeInvoice(id);
        (bool allowed,, bytes memory refusal) = module.previewUnderwriteById(id, factorer, address(0), 8_000, "");
        assertFalse(allowed);
        assertEq(refusal, abi.encodeWithSelector(CreditMockUnderwriter.NotApproved.selector, id));
        _approve(id, 8_000);
        IUnderwriterModule.Terms memory terms;
        (allowed, terms,) = module.previewUnderwriteById(id, factorer, address(0), 8_000, "");
        assertTrue(allowed);
        assertEq(terms.upfrontBps, 8_000);
        assertEq(terms.spreadBps, SPREAD_BPS);
    }

    // ---- not built in this ticket; the module posts no demand ----

    function test_fillDemand_demandBookOnly_andReverts() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, stranger, PoolRoles.DEMAND_BOOK));
        module.fillDemand(1, 0);
        vm.prank(demandBook);
        vm.expectRevert(IInvoiceFactoringModule.FunctionNotSupported.selector);
        module.fillDemand(1, 0);
        assertEq(module.previewFillDemand(1, 0), 0);
    }

    function test_fundingRequestsAndWriteOff_notBuilt() public {
        IInvoiceFactoringModule.RequestFundingParams memory p;
        vm.expectRevert(IInvoiceFactoringModule.FunctionNotSupported.selector);
        module.requestFunding(p);
        vm.expectRevert(abi.encodeWithSelector(IInvoiceFactoringModule.NoFundingRequest.selector, 5));
        module.cancelFundingRequest(5);
        assertEq(module.fundingRequest(5).demandId, 0);
        assertEq(module.invoiceOfDemand(5), 0);
        vm.prank(owner);
        vm.expectRevert(IInvoiceFactoringModule.FunctionNotSupported.selector);
        module.writeOffInvoice(1);
    }
}
