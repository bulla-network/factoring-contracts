// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {MockUSDC} from "contracts/mocks/MockUSDC.sol";
import {InvoiceFactoringModule} from "contracts/InvoiceFactoringModule.sol";
import {InvoiceLens} from "contracts/lens/InvoiceLens.sol";
import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {
    CreditMockPoolCore,
    CreditMockPoolSettings,
    CreditMockFeeEscrow,
    CreditMockRegistry,
    CreditTestRateModel,
    CreditMockUnderwriter,
    CreditMockInvoiceProvider
} from "./mocks/CreditMocks.sol";

/// @notice Shared set-up of the credit module unit tests: one InvoiceFactoringModule clone on a mock
///         PoolCore with mock settings, fee escrow, registry, rate model and underwriter module.
abstract contract CreditModuleBase is Test {
    uint16 internal constant ADMIN_FEE_BPS = 50;
    uint16 internal constant INSURANCE_FEE_BPS = 100;
    uint16 internal constant GROSS_GAIN_BPS = 9_000;
    uint16 internal constant RECOVERY_RATIO_BPS = 5_000;
    uint16 internal constant RATE_BPS = 1_000;
    uint16 internal constant SPREAD_BPS = 200;
    uint16 internal constant MIN_RATE_BPS = 100;
    uint16 internal constant MAX_RATE_BPS = 3_000;
    uint16 internal constant PROTOCOL_FEE_APR_BPS = 730;
    uint256 internal constant GRACE = 30 days;
    uint256 internal constant POOL_CASH = 1_000_000e6;

    MockUSDC internal asset;
    CreditMockInvoiceProvider internal provider;
    CreditMockPoolCore internal pool;
    CreditMockPoolSettings internal settings;
    CreditMockFeeEscrow internal escrow;
    CreditMockRegistry internal registry;
    CreditTestRateModel internal rateModel;
    CreditMockUnderwriter internal underwriter;
    InvoiceFactoringModule internal implementation;
    InvoiceFactoringModule internal module;
    InvoiceLens internal lens;

    address internal owner = makeAddr("owner");
    address internal insurer = makeAddr("insurer");
    address internal dao = makeAddr("dao");
    address internal demandBook = makeAddr("demandBook");
    address internal factorer = makeAddr("factorer");
    address internal debtor = makeAddr("debtor");
    address internal receiver = makeAddr("receiver");
    address internal stranger = makeAddr("stranger");

    function setUp() public virtual {
        vm.warp(1_700_000_000);
        asset = new MockUSDC();
        rateModel = new CreditTestRateModel(RATE_BPS);
        settings = new CreditMockPoolSettings(owner, insurer, address(rateModel));
        escrow = new CreditMockFeeEscrow(asset);
        registry = new CreditMockRegistry(dao, PROTOCOL_FEE_APR_BPS);
        pool = new CreditMockPoolCore(asset, address(settings), address(escrow), address(registry), demandBook);
        provider = new CreditMockInvoiceProvider();

        implementation = new InvoiceFactoringModule();
        module = InvoiceFactoringModule(Clones.clone(address(implementation)));
        underwriter = new CreditMockUnderwriter(address(module));
        _initialize(module, address(underwriter));
        pool.setModule(address(module));
        lens = new InvoiceLens();

        asset.mint(address(pool), POOL_CASH);
        asset.mint(debtor, POOL_CASH);
        asset.mint(insurer, POOL_CASH);
        asset.mint(factorer, POOL_CASH);
        vm.prank(debtor);
        asset.approve(address(provider), type(uint256).max);
        vm.prank(insurer);
        asset.approve(address(module), type(uint256).max);
        vm.prank(factorer);
        asset.approve(address(module), type(uint256).max);
        vm.prank(owner);
        asset.approve(address(module), type(uint256).max);
        asset.mint(owner, POOL_CASH);
        vm.prank(factorer);
        provider.setApprovalForAll(address(module), true);
    }

    function _initialize(InvoiceFactoringModule m, address underwriterModule) internal {
        m.initialize(
            address(pool),
            IInvoiceProviderAdapterV3(address(provider)),
            underwriterModule,
            MIN_RATE_BPS,
            MAX_RATE_BPS,
            ADMIN_FEE_BPS,
            INSURANCE_FEE_BPS,
            GROSS_GAIN_BPS,
            RECOVERY_RATIO_BPS
        );
    }

    // ---- helpers ----

    function _createInvoice(uint256 amount, uint256 daysToDue) internal returns (uint256 id) {
        id = provider.createInvoice(factorer, debtor, address(asset), amount, block.timestamp + daysToDue * 1 days, GRACE);
    }

    function _approve(uint256 id, uint16 upfrontBps) internal {
        underwriter.approve(id, upfrontBps, SPREAD_BPS, 0);
    }

    function _params(uint256 id, uint16 factorerUpfrontBps, uint8 receiverIndex)
        internal
        pure
        returns (IInvoiceFactoringModule.FundInvoiceParams memory)
    {
        return IInvoiceFactoringModule.FundInvoiceParams({
            invoiceId: id,
            factorerUpfrontBps: factorerUpfrontBps,
            receiverAddressIndex: receiverIndex,
            underwriterData: ""
        });
    }

    /// @dev Funds one approved invoice for `factorer`, paid to `factorer`; returns the net amount.
    function _fund(uint256 id, uint16 factorerUpfrontBps) internal returns (uint256) {
        IInvoiceFactoringModule.FundInvoiceParams[] memory p = new IInvoiceFactoringModule.FundInvoiceParams[](1);
        p[0] = _params(id, factorerUpfrontBps, 0);
        address[] memory r = new address[](1);
        vm.prank(factorer);
        uint256[] memory nets = module.fundInvoices(p, r);
        return nets.length > 0 ? nets[0] : 0;
    }

    function _createApproveFund(uint256 amount, uint256 daysToDue, uint16 upfrontBps) internal returns (uint256 id) {
        id = _createInvoice(amount, daysToDue);
        _approve(id, upfrontBps);
        _fund(id, upfrontBps);
    }

    function _payInFull(uint256 id) internal {
        (, uint256 amount, uint256 paid,,,,,,,,) = provider.claims(id);
        vm.prank(debtor);
        provider.pay(id, amount - paid);
    }

    function _approval(uint256 id) internal view returns (IInvoiceFactoringModule.InvoiceApproval memory a) {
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
        ) = module.approvedInvoices(id);
    }

    function _protocolFeeOf(uint256 id) internal view returns (uint256) {
        return _approval(id).protocolFeeAndInsurancePremium & type(uint128).max;
    }

    function _premiumOf(uint256 id) internal view returns (uint256) {
        return _approval(id).protocolFeeAndInsurancePremium >> 128;
    }

    /// @dev INV-1 and INV-2 over the module's active invoices, for a module with no unreconciled payment.
    function _assertBooks() internal view {
        uint256[] memory active = module.getActiveInvoices();
        uint256 gross;
        uint256 net;
        uint256 feesOut;
        for (uint256 i = 0; i < active.length; i++) {
            IInvoiceFactoringModule.InvoiceApproval memory a = _approval(active[i]);
            gross += a.fundedAmountGross;
            net += a.fundedAmountNet;
            feesOut += _protocolFeeOf(active[i]) + _premiumOf(active[i]);
        }
        assertEq(module.drawnCapital(), gross, "INV-1: drawnCapital is the sum of fundedAmountGross");
        assertEq(module.drawnCapital(), pool.drawnCapitalOf(address(module)), "INV-1: drawnCapital == drawnCapitalOf");
        assertEq(module.deployedCapital(), net, "INV-1: deployedCapital is the sum of fundedAmountNet");
        assertEq(
            module.drawnCapital(),
            module.deployedCapital() + module.withheldFees() + feesOut,
            "INV-1: drawn == deployed + withheld + protocol fees and premiums"
        );
        assertEq(
            asset.balanceOf(address(module)),
            module.withheldFees() + module.totalKickbacksOwed(),
            "INV-2: the module holds the withheld fees and the kickbacks"
        );
        assertEq(asset.allowance(address(module), address(escrow)), 0, "INV-20: no allowance left to the escrow");
    }
}
