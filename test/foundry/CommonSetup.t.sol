// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import 'forge-std/Test.sol';
import { PermissionsWithAragon } from 'contracts/PermissionsWithAragon.sol';
import { PermissionsWithSafe } from 'contracts/PermissionsWithSafe.sol';
import { BullaClaimV2InvoiceProviderAdapterV2 } from 'contracts/BullaClaimV2InvoiceProviderAdapterV2.sol';
import { MockUSDC } from 'contracts/mocks/MockUSDC.sol';
import { MockPermissions } from 'contracts/mocks/MockPermissions.sol';
import { DAOMock } from 'contracts/mocks/DAOMock.sol';
import { TestSafe } from 'contracts/mocks/gnosisSafe.sol';

import "../../contracts/interfaces/IInvoiceProviderAdapter.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import "@openzeppelin/contracts/token/ERC721/IERC721.sol";
// The pool under test. This import is the one place that picks the fixture the whole suite runs against:
// foundry.toml maps `active-pool-fixture/` to the V2.2 fixture, and its `v3` profile to the V3 one (`make test_v3`).
import {ActivePoolFixture} from 'active-pool-fixture/ActivePoolFixture.sol';
import {IBullaClaimV2, LockState} from "bulla-contracts-v2/src/interfaces/IBullaClaimV2.sol";
import {IBullaFrendLendV2} from "bulla-contracts-v2/src/interfaces/IBullaFrendLendV2.sol";
import {BullaFrendLendV2} from "bulla-contracts-v2/src/BullaFrendLendV2.sol";
import {BullaControllerRegistry} from "bulla-contracts-v2/src/BullaControllerRegistry.sol";
import {BullaClaimV2} from "bulla-contracts-v2/src/BullaClaimV2.sol";
import {IBullaInvoice} from "bulla-contracts-v2/src/interfaces/IBullaInvoice.sol";
import {BullaInvoice} from "bulla-contracts-v2/src/BullaInvoice.sol";
import {BullaApprovalRegistry} from "bulla-contracts-v2/src/BullaApprovalRegistry.sol";
import {CreateClaimParams, ClaimBinding} from "bulla-contracts-v2/src/types/Types.sol";
import {CreateInvoiceParams, InterestConfig} from "bulla-contracts-v2/src/interfaces/IBullaInvoice.sol";

contract CommonSetup is Test, ActivePoolFixture {
    BullaClaimV2InvoiceProviderAdapterV2 public invoiceAdapterBulla;
    MockUSDC public asset;
    MockPermissions public depositPermissions;
    MockPermissions public redeemPermissions;
    MockPermissions public factoringPermissions;
    PermissionsWithAragon public permissionsWithAragon;
    DAOMock public daoMock;
    PermissionsWithSafe public permissionsWithSafe;
    TestSafe public testSafe;
    BullaControllerRegistry public bullaControllerRegistry;
    BullaApprovalRegistry public bullaApprovalRegistry;
    MockPermissions public feeExemptionWhitelist;
    IBullaFrendLendV2 public bullaFrendLend;
    IBullaClaimV2 public bullaClaim;
    IBullaInvoice public bullaInvoice;

    uint256 bobPK = 0x1;
    uint256 charliePK = 0x2;

    address alice = address(0xA11c3);
    address bob = vm.addr(bobPK);
    address underwriter = address(0x1222);
    address userWithoutPermissions = address(0x743123);
    address charlie = vm.addr(charliePK);

    uint16 interestApr = 730;
    uint16 spreadBps = 1000;
    uint16 upfrontBps = 8000;
    uint256 dueBy = block.timestamp + 30 days;

    address bullaDao = address(this);
    uint16 protocolFeeBps = 25;
    uint16 adminFeeBps = 25;
    uint16 targetYield = 730;

    string poolName = 'Test Pool';
    string poolTokenName = 'Test Bulla Factoring Pool Token';
    string poolTokenSymbol = 'BFT-Test';

    function setUp() public virtual {
        asset = new MockUSDC();
        depositPermissions = new MockPermissions();
        factoringPermissions = new MockPermissions();
        redeemPermissions = new MockPermissions();
        daoMock = new DAOMock();
        feeExemptionWhitelist = new MockPermissions();
        bullaControllerRegistry = new BullaControllerRegistry();
        bullaApprovalRegistry = new BullaApprovalRegistry(address(bullaControllerRegistry));
        bullaClaim = new BullaClaimV2(address(bullaApprovalRegistry), LockState.Unlocked, 0, address(feeExemptionWhitelist));
        bullaFrendLend = new BullaFrendLendV2(address(bullaClaim), address(this), 50, 0);
        bullaInvoice = new BullaInvoice(address(bullaClaim), address(this), 50);
        invoiceAdapterBulla = new BullaClaimV2InvoiceProviderAdapterV2(address(bullaClaim), address(bullaFrendLend), address(bullaInvoice));
        bullaApprovalRegistry.setAuthorizedContract(address(bullaClaim), true);
        
        address[] memory safeOwners = new address[](2);
        safeOwners[0] = alice;
        safeOwners[1] = address(this);
        testSafe = new TestSafe(safeOwners, uint8(2));
        bytes32 ALLOW_PERMISSION_ID = keccak256("ALLOW_PERMISSION");
        permissionsWithAragon = new PermissionsWithAragon(address(daoMock), ALLOW_PERMISSION_ID);
        permissionsWithSafe = new PermissionsWithSafe(address(testSafe));

        // Allow alice and bob for deposits, and bob for factoring
        depositPermissions.allow(alice);
        depositPermissions.allow(bob);
        redeemPermissions.allow(alice);
        redeemPermissions.allow(bob);
        factoringPermissions.allow(bob);
        factoringPermissions.allow(address(this));

        _deployPool(_defaultPoolParams());

        // A V3 pool cannot fund invoice id 0 (V3Fixture), the first id BullaClaim issues: spend it
        // on a claim no test uses, so every test's invoices are ids the pool can fund.
        if (!_canFundInvoiceIdZero()) {
            bullaClaim.createClaim(CreateClaimParams({
                creditor: address(this),
                debtor: address(0xdead),
                claimAmount: 1,
                description: "",
                token: address(asset),
                binding: ClaimBinding.Unbound,
                dueBy: block.timestamp + 1 days,
                impairmentGracePeriod: 0
            }));
        }

        bullaClaim.addToPaidCallbackWhitelist(_creditModuleAddress(), _paidCallbackSelector());

        asset.mint(address(this), 10000 ether);
        asset.mint(alice, 1000 ether);
        asset.mint(bob, 1000 ether);
        asset.mint(charlie, 1000 ether);

        vm.startPrank(alice);
        _approveAssetToPool(1000 ether);
        vm.stopPrank();

        vm.startPrank(bob);
        _approveAssetToPool(1000 ether);
        vm.stopPrank();

        vm.startPrank(charlie);
        _approveAssetToPool(1000 ether);
        vm.stopPrank();
    }

    /// @dev The pool every test starts with. Copy, change a field and pass to `_deployPool` for a variant.
    function _defaultPoolParams() internal view returns (PoolParams memory) {
        return PoolParams({
            asset: asset,
            invoiceProviderAdapter: invoiceAdapterBulla,
            underwriter: underwriter,
            depositPermissions: depositPermissions,
            redeemPermissions: redeemPermissions,
            factoringPermissions: factoringPermissions,
            bullaDao: bullaDao,
            protocolFeeBps: protocolFeeBps,
            adminFeeBps: adminFeeBps,
            poolName: poolName,
            targetYieldBps: targetYield,
            tokenName: poolTokenName,
            tokenSymbol: poolTokenSymbol,
            insurer: address(0x1999),
            insuranceFeeBps: 100,
            impairmentGrossGainBps: 500,
            recoveryProfitRatioBps: 5000
        });
    }

    function permitUser(address user, bool canFactor, uint256 fundingAmount) internal {
        depositPermissions.allow(user);
        redeemPermissions.allow(user);
        if (canFactor) {
            factoringPermissions.allow(user);
        }
        if (fundingAmount > 0) {
            asset.mint(user, fundingAmount);
            vm.startPrank(user);
            _approveAssetToPool(fundingAmount);
            vm.stopPrank();
        }
    }

    function createClaim(
        address creditor, 
        address debtor, 
        uint256 claimAmount, 
        uint256 _dueBy
    ) internal returns (uint256) {
        string memory description = "";
        address claimToken = address(asset);

        CreateClaimParams memory params = CreateClaimParams({
            creditor: creditor,
            debtor: debtor,
            claimAmount: claimAmount,
            description: description,
            token: claimToken,
            binding: ClaimBinding.Unbound,
            dueBy: _dueBy,
            impairmentGracePeriod: 60 days
        });

        return bullaClaim.createClaim(params);
    }

    function createInvoice(
        address creditor, 
        address debtor, 
        uint256 principalAmount,
        uint256 _dueBy,
        uint256 interestRateBps,
        uint256 numberOfPeriodsPerYear
    ) internal returns (uint256) {
        CreateInvoiceParams memory params = CreateInvoiceParams({
            creditor: creditor,
            debtor: debtor,
            claimAmount: principalAmount,
            description: "Test Invoice",
            token: address(asset),
            dueBy: _dueBy,
            deliveryDate: 0, // No delivery date for simple invoices
            binding: ClaimBinding.Unbound,
            lateFeeConfig: InterestConfig({
                interestRateBps: uint16(interestRateBps),
                numberOfPeriodsPerYear: uint16(numberOfPeriodsPerYear)
            }),
            impairmentGracePeriod: 60 days,
            depositAmount: 0 // No deposit for simple invoices
        });

        return bullaInvoice.createInvoice(params);
    }

    /// @dev Helper function to extract queued shares and assets from RedemptionQueued events
    /// @return queuedShares Amount of shares queued (0 if none)
    /// @return queuedAssets Amount of assets queued (0 if none)
    function getQueuedSharesAndAssetsFromEvent() internal returns (uint256 queuedShares, uint256 queuedAssets) {
        Vm.Log[] memory entries = vm.getRecordedLogs();
        for (uint256 i = 0; i < entries.length; i++) {
            if (entries[i].topics[0] == keccak256("RedemptionQueued(address,address,uint256,uint256,uint256)")) {
                (uint256 shares, uint256 assets, ) = abi.decode(entries[i].data, (uint256, uint256, uint256));
                return (shares, assets);
            }
        }
        return (0, 0);
    }

}
