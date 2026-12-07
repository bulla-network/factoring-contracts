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
import "@bulla-network/contracts/contracts/interfaces/IBullaClaim.sol";
import "../../contracts/interfaces/IInvoiceProviderAdapter.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import "contracts/interfaces/IBullaFactoring.sol";

import { CommonSetup } from './CommonSetup.t.sol';
import {PoolTypes} from "./helpers/PoolTypes.sol";


contract TestDepositAndRedemption is CommonSetup {
    event InvoiceApproved(uint256 indexed invoiceId, uint256 validUntil, PoolTypes.FeeParams feeParams);
    event InvoiceFunded(uint256 indexed invoiceId, uint256 fundedAmount, address indexed originalCreditor, uint256 dueDate, uint16 upfrontBps, uint256 protocolFee, address fundsReceiver);
    event ActivePaidInvoicesReconciled(uint256[] paidInvoiceIds);
    event InvoicePaid(uint256 indexed invoiceId, uint256 trueInterest, uint256 trueSpreadAmount, uint256 trueAdminFee, uint256 fundedAmountNet, uint256 kickbackAmount, address indexed originalCreditor);

    event ProtocolFeesWithdrawn(address indexed bullaDao, uint256 amount);
    event AdminFeesWithdrawn(address indexed bullaDao, uint256 amount);
    event SpreadGainsWithdrawn(address indexed owner, uint256 amount);

    function testWhitelistDeposit() public {
        vm.startPrank(userWithoutPermissions);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedDeposit(address)", userWithoutPermissions));
        _deposit(1 ether, alice);
        vm.stopPrank();
    }
    
    function testFundBalanceGoesToZero() public {
        uint256 initialBalanceAlice = asset.balanceOf(alice);
        uint256 initialDepositAlice = 10 ether;
        vm.startPrank(alice);
        _deposit(initialDepositAlice, alice);
        vm.stopPrank();

        // Alice redeems all her funds
        vm.startPrank(alice);
        _redeem(_shareToken().balanceOf(alice), alice, alice);
        vm.stopPrank();

        uint256 aliceBalanceAfterRedemption = asset.balanceOf(alice);
        assertEq(aliceBalanceAfterRedemption, initialBalanceAlice, "Alice's balance should be equal to her initial deposit after redemption");

        // New depositor Bob comes in
        uint256 initialDepositBob = 20 ether;
        vm.startPrank(bob);
        _deposit(initialDepositBob, bob);
        vm.stopPrank();

        assertEq(1000, _previewRedeem(1000), "Price should go back to the scaling factor for new depositor in empty asset vault");
    }
    
    function testAvailableAssetsLessThanTotal() public {
        // Alice deposits into the fund
        uint256 initialDepositAlice = 20000000000000;
        vm.startPrank(alice);
        _approveAssetToPool(initialDepositAlice);
        _deposit(initialDepositAlice, alice);
        vm.stopPrank();

        // Bob funds an invoice
        uint invoiceIdAmount = 10000000; // Amount of the invoice
        vm.prank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceIdAmount, dueBy);
        vm.startPrank(underwriter);
        _approveInvoice(invoiceId, interestApr, spreadBps, upfrontBps, 0);
        vm.stopPrank();
        vm.startPrank(bob);
        bullaClaim.approve(_creditModuleAddress(), invoiceId);
        _fundInvoice(invoiceId, upfrontBps, address(0));
        vm.stopPrank();

        // Debtor pays the invoice
        vm.startPrank(alice);
        asset.approve(address(bullaClaim), invoiceIdAmount);
        bullaClaim.payClaim(invoiceId, invoiceIdAmount);
        vm.stopPrank();
    
        

        // insuranceBalance also sits in pool cash earmarked for the insurer and is excluded
        // from totalAssets(), so it must be added back to reconcile the balance invariant.
        uint fees =  _adminFeeBalance() + _protocolFeeBalance() + _insuranceBalance();

        assertEq(_poolAssetBalance(), _totalAssets() + fees, "Available Assets should be lower than total assets by the sum of fees");
    }

    function testInvestorRedeemsAllFunds() public {
        assertEq(_shareToken().totalSupply(), 0, "Total supply should be 0");
        assertEq(_shareToken().balanceOf(alice), 0, "Alice's balance should start at 0");

        dueBy = block.timestamp + 60 days; // Invoice due in 60 days
        uint256 invoiceAmount = 100000; // Invoice amount is $100000
        interestApr = 1000; // 10% APR
        upfrontBps = 8000; // 80% upfront

        uint aliceInitialBalance = asset.balanceOf(alice);

        uint256 initialDeposit = 200000;
        vm.startPrank(alice);
        _deposit(initialDeposit, alice);
        vm.stopPrank();

        // Creditor creates the invoice
        vm.startPrank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceAmount, dueBy);
        vm.stopPrank();

        // Underwriter approves the invoice
        vm.startPrank(underwriter);
        PoolTypes.FeeParams memory expectedFeeParams = PoolTypes.FeeParams({
            targetYieldBps: interestApr,
            spreadBps: spreadBps,
            upfrontBps: upfrontBps,
            protocolFeeBps: protocolFeeBps,
            adminFeeBps: adminFeeBps,
            impairmentGrossGainBps: 0,
            recoveryProfitRatioBps: 0
        });
        
        vm.expectEmit(true, true, true, true);
        emit InvoiceApproved(invoiceId, block.timestamp + _approvalDuration(), expectedFeeParams);
        _approveInvoice(invoiceId, interestApr, spreadBps, upfrontBps, 0);
        vm.stopPrank();

        // creditor funds the invoice
        vm.startPrank(bob);
        bullaClaim.approve(_creditModuleAddress(), invoiceId);
        
        // Calculate expected funded amount (calculateTargetFees now includes insurance premium)
        (, , , , , , uint256 expectedFundedAmount) = _calculateTargetFees(invoiceId, upfrontBps);

        vm.expectEmit(true, true, true, true);
        emit InvoiceFunded(invoiceId, expectedFundedAmount, bob, dueBy, upfrontBps, 250, address(bob));
        _fundInvoice(invoiceId, upfrontBps, address(0));
        vm.stopPrank();

        // Simulate debtor paying in 30 days instead of 60
        uint256 actualDaysUntilPayment = 30;
        vm.warp(block.timestamp + actualDaysUntilPayment * 1 days);

        // Debtor pays the invoice
        vm.startPrank(alice);
        asset.approve(address(bullaClaim), invoiceAmount);
        bullaClaim.payClaim(invoiceId, invoiceAmount);
        vm.stopPrank();        

        // Alice redeems all her funds
        vm.startPrank(alice);
        uint redeemedAmount = _redeem(_shareToken().balanceOf(alice), alice, alice);
        vm.stopPrank();

        uint aliceBalanceAfterRedemption = asset.balanceOf(alice);

        assertTrue(redeemedAmount > initialDeposit, "Alice's redeem amount should be greater than her initial deposit after redemption");

        assertGt(aliceBalanceAfterRedemption + invoiceAmount, aliceInitialBalance , "Alice's balance should be greater than her initial deposit after redemption");

        assertEq(_shareToken().balanceOf(alice), 0, "Alice's balance should be 0 after full redemption");

        // Expect fee withdrawal events
        uint256 adminFeeAmount = _adminFeeBalance();
        
        if (adminFeeAmount > 0) {
            vm.expectEmit(true, true, true, true);
            emit AdminFeesWithdrawn(address(this), adminFeeAmount);
        }
        _withdrawAdminFeesAndSpreadGains(); 
    }

    function testMaxRedemtionIsZeroAfterAllRedemptions() public {
        dueBy = block.timestamp + 60 days; // Invoice due in 60 days
        uint256 invoiceAmount = 100000; // Invoice amount is $100000
        interestApr = 1000; // 10% APR
        upfrontBps = 8000; // 80% upfront

        uint256 initialDeposit = 200000;
        vm.startPrank(alice);
        _deposit(initialDeposit, alice);
        vm.stopPrank();

        // Creditor creates the invoice
        vm.startPrank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceAmount, dueBy);
        vm.stopPrank();

        // Underwriter approves the invoice
        vm.startPrank(underwriter);
        _approveInvoice(invoiceId, interestApr, spreadBps, upfrontBps, 0);
        vm.stopPrank();

        // creditor funds the invoice
        vm.startPrank(bob);
        bullaClaim.approve(_creditModuleAddress(), invoiceId);
        _fundInvoice(invoiceId, upfrontBps, address(0));
        vm.stopPrank();

        // Simulate debtor paying in 30 days instead of 60
        uint256 actualDaysUntilPayment = 30;
        vm.warp(block.timestamp + actualDaysUntilPayment * 1 days);

        // Debtor pays the invoice
        vm.startPrank(alice);
        asset.approve(address(bullaClaim), invoiceAmount);
        bullaClaim.payClaim(invoiceId, invoiceAmount);
        vm.stopPrank();

        

        // Alice redeems all her funds
        vm.startPrank(alice);
        _redeem(_shareToken().balanceOf(alice), alice, alice);
        vm.stopPrank();

        assertEq(_maxRedeem(), 0, "maxRedeem should be zero");
        assertEq(_totalAssets(), 0, "availableAssets should be zero");
    }

    function testBalanceOfFundShouldBeZeroAfterAllFeeWithdrawals() public {
        dueBy = block.timestamp + 60 days; // Invoice due in 60 days
        uint256 invoiceAmount = 10000000; // Invoice amount is $10000000
        interestApr = 1000; // 10% APR
        upfrontBps = 8000; // 80% upfront

        uint256 initialDeposit = 20000000;
        vm.startPrank(alice);
        _deposit(initialDeposit, alice);
        vm.stopPrank();

        // Creditor creates the invoice
        vm.startPrank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceAmount, dueBy);
        vm.stopPrank();

        // Underwriter approves the invoice
        vm.startPrank(underwriter);
        _approveInvoice(invoiceId, interestApr, spreadBps, upfrontBps, 0);
        vm.stopPrank();

        // creditor funds the invoice
        vm.startPrank(bob);
        bullaClaim.approve(_creditModuleAddress(), invoiceId);
        _fundInvoice(invoiceId, upfrontBps, address(0));
        vm.stopPrank();

        // Simulate debtor paying in 30 days instead of 60
        uint256 actualDaysUntilPayment = 30;
        vm.warp(block.timestamp + actualDaysUntilPayment * 1 days);

        // Debtor pays the invoice
        vm.startPrank(alice);
        asset.approve(address(bullaClaim), invoiceAmount);
        bullaClaim.payClaim(invoiceId, invoiceAmount);
        vm.stopPrank();

        

        // Alice redeems all her funds
        vm.startPrank(alice);
        _redeem(_shareToken().balanceOf(alice), alice, alice);
        vm.stopPrank();

        assertEq(_maxRedeem(), 0, "maxRedeem should be zero");
        assertEq(_totalAssets(), 0, "availableAssets should be zero");
        assertEq(_shareToken().balanceOf(alice), 0, "Alice should have no balance left");

        // withdraw all fess
        _withdrawAdminFeesAndSpreadGains();
        assertEq(_adminFeeBalance(), 0, "Admin fee balance should be 0");

        uint256 protocolFeeAmount = _protocolFeeBalance();
        vm.prank(bullaDao);
        if (protocolFeeAmount > 0) {
            vm.expectEmit(true, true, true, true);
            emit ProtocolFeesWithdrawn(bullaDao, protocolFeeAmount);
        }
        _withdrawProtocolFees();
        assertEq(_protocolFeeBalance(), 0, "Protocol fee balance should be 0");
        vm.stopPrank();

        // Insurance premiums are withheld at funding and remain in pool cash until the insurer
        // withdraws them — drain insuranceBalance too before asserting pool cash is empty.
        vm.prank(_insurer());
        _withdrawInsuranceBalance();
        assertEq(_insuranceBalance(), 0, "Insurance balance should be 0");

        assertEq(_poolAssetBalance(), 0, "Bulla Factoring should have no balance left");
    }

    function testDepositPriceDeclinesWhenAccruedProfits() public {
        dueBy = block.timestamp + 30 days;
        uint256 invoiceAmount = 100000;
        interestApr = 1000; // 10% APR
        upfrontBps = 8000; // 80% upfront

        uint256 initialDeposit = 10000000;
        vm.startPrank(alice);
        uint shares1 = _deposit(initialDeposit, alice);
        vm.stopPrank();

        // Creditor creates the invoice
        vm.startPrank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceAmount, dueBy);
        vm.stopPrank();

        // Underwriter approves the invoice
        vm.startPrank(underwriter);
        _approveInvoice(invoiceId, interestApr, spreadBps, upfrontBps, 0);
        vm.stopPrank();

        // creditor funds the invoice
        vm.startPrank(bob);
        bullaClaim.approve(_creditModuleAddress(), invoiceId);
        _fundInvoice(invoiceId, upfrontBps, address(0));
        vm.stopPrank();

        // Simulate 30 days pass, hence some accrued interest in the pool
        vm.warp(block.timestamp + 30 days);

        // Alice deposits again
        vm.startPrank(alice);
        uint shares2 = _deposit(initialDeposit, alice);
        vm.stopPrank();

        assertGt(shares1, shares2, "Shares issued should be reduced when there is accrued interest in the pool");
    }

    function testEmptyVaultStillAbleToDeposit() public {
        dueBy = block.timestamp + 30 days;
        uint256 invoiceAmount = 100000000000;
        interestApr = 1000; // 10% APR
        upfrontBps = 10000; // 100% upfront

        uint256 initialDeposit = 100000000000;
        vm.startPrank(alice);
        _deposit(initialDeposit, alice);
        vm.stopPrank();

        // Creditor creates the invoice
        vm.startPrank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceAmount, dueBy);
        vm.stopPrank();

        // Underwriter approves the invoice
        vm.startPrank(underwriter);
        _approveInvoice(invoiceId, interestApr, spreadBps, upfrontBps, 0);
        vm.stopPrank();

        // creditor funds the invoice
        vm.startPrank(bob);
        bullaClaim.approve(_creditModuleAddress(), invoiceId);
        _fundInvoice(invoiceId, upfrontBps, address(0));
        vm.stopPrank();

        // Fast forward time
        vm.warp(block.timestamp + 30 days);

        // Alice pays the invoice
        vm.startPrank(alice);
        asset.approve(address(bullaClaim), invoiceAmount);
        bullaClaim.payClaim(invoiceId, invoiceAmount);
        vm.stopPrank();

        // Withdraw all fees
        _withdrawAdminFeesAndSpreadGains();
        vm.prank(bullaDao);
        _withdrawProtocolFees();

        // Alice redeems all her shares to empty the vault
        vm.startPrank(alice);
        _redeem(_shareToken().balanceOf(alice), alice, alice);
        vm.stopPrank();

        assertEq(_shareToken().totalSupply(), 0, "Total supply should be 0");
        assertEq(_totalAssets(), 0, "Total assets should be 0");

        // Alice deposits again into empty vault
        vm.startPrank(alice);
        uint shares = _deposit(initialDeposit, alice);
        vm.stopPrank();

        assertGt(shares, 0, "Shares still get issued when depositing into an empty vault");
    }

    function testPreviewRedeemReturnsSameAsActualRedeem() public {
        dueBy = block.timestamp + 30 days;
        interestApr = 1000; // 10% APR
        upfrontBps = 10000; // 100% upfront

        uint256 initialDeposit = 100000000000;
        uint256 invoiceAmount =   50000000000;

        vm.startPrank(alice);
        _deposit(initialDeposit, alice);
        vm.stopPrank();

        // Preview redeem before funding invoice
        uint256 previewRedeem1 = _previewRedeem(_shareToken().balanceOf(alice) / 2);

        // Creditor creates the invoice
        vm.startPrank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceAmount, dueBy);
        vm.stopPrank();

        // Underwriter approves the invoice
        vm.startPrank(underwriter);
        _approveInvoice(invoiceId, interestApr, spreadBps, upfrontBps, 0);
        vm.stopPrank();

        // creditor funds the invoice
        vm.startPrank(bob);
        bullaClaim.approve(_creditModuleAddress(), invoiceId);
        _fundInvoice(invoiceId, upfrontBps, address(0));
        vm.stopPrank();

        // Preview redeem after funding invoice
        uint256 previewRedeem2 = _previewRedeem(_shareToken().balanceOf(alice) / 2);

        assertEq(previewRedeem1, previewRedeem2, "previewed redemption amounts should be the same after invoice funded");

        // Alice redeems all her funds
        vm.startPrank(alice);
        uint256 redemption = _redeem(_shareToken().balanceOf(alice) / 2, alice, alice);
        vm.stopPrank();

        assertEq(previewRedeem2, redemption, "previewed redemption amount is the same as actual redemption amount");
    }

    function testPreviewWithdrawReturnsSameAsActualWithdraw() public {
        dueBy = block.timestamp + 30 days;
        interestApr = 1000; // 10% APR
        upfrontBps = 10000; // 100% upfront

        uint256 initialDeposit = 100000000000;
        uint256 invoiceAmount =   50000000000;

        vm.startPrank(alice);
        _deposit(initialDeposit, alice);
        vm.stopPrank();

        // Preview withdraw before funding invoice
        uint256 previewWithdraw1 = _previewWithdraw(initialDeposit / 2);

        // Creditor creates the invoice
        vm.startPrank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceAmount, dueBy);
        vm.stopPrank();

        // Underwriter approves the invoice
        vm.startPrank(underwriter);
        _approveInvoice(invoiceId, interestApr, spreadBps, upfrontBps, 0);
        vm.stopPrank();

        // creditor funds the invoice
        vm.startPrank(bob);
        bullaClaim.approve(_creditModuleAddress(), invoiceId);
        _fundInvoice(invoiceId, upfrontBps, address(0));
        vm.stopPrank();

        // Preview withdraw after funding invoice
        uint256 previewWithdraw2 = _previewWithdraw(initialDeposit / 2);

        assertEq(previewWithdraw1, previewWithdraw2, "previewed withdrawal amounts should be the same after invoice funded");

        // Alice withdraws all her funds
        vm.startPrank(alice);
        uint256 withdrawal = _withdraw(initialDeposit / 2, alice, alice);
        vm.stopPrank();

        assertEq(previewWithdraw2, withdrawal, "previewed withdrawal amount is the same as actual withdrawal amount");
    }

    function testPreviewdepositReturnsSameAsActualdeposit() public {
        dueBy = block.timestamp + 30 days;
        interestApr = 1000; // 10% APR
        upfrontBps = 10000; // 100% upfront

        uint256 initialDeposit = 100000000000;
        uint256 invoiceAmount =   50000000000;

        // Preview deposit before everything
        uint256 previewDeposit0 = _previewDeposit(initialDeposit);

        vm.startPrank(alice);
        uint256 deposit0 = _deposit(initialDeposit, alice);
        vm.stopPrank();

        assertEq(previewDeposit0, deposit0, "previewed deposit amount is the same as actual deposit amount");

        // Preview deposit before funding invoice
        uint256 previewDeposit1 = _previewDeposit(initialDeposit);

        vm.startPrank(alice);
        uint256 deposit1 = _deposit(initialDeposit, alice);
        vm.stopPrank();

        assertEq(previewDeposit1, deposit1, "previewed deposit amount is the same as actual deposit amount");

        // Creditor creates the invoice
        vm.startPrank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceAmount, dueBy);
        vm.stopPrank();

        // Underwriter approves the invoice
        vm.startPrank(underwriter);
        _approveInvoice(invoiceId, interestApr, spreadBps, upfrontBps, 0);
        vm.stopPrank();

        // creditor funds the invoice
        vm.startPrank(bob);
        bullaClaim.approve(_creditModuleAddress(), invoiceId);
        _fundInvoice(invoiceId, upfrontBps, address(0));
        vm.stopPrank();

        // Preview deposit after funding invoice
        uint256 previewDeposit2 = _previewDeposit(initialDeposit);

        assertEq(previewDeposit2, previewDeposit1, "depositing after an invoice is funded should grant the same shares as before");

        // Alice deposits again
        vm.startPrank(alice);
        uint256 deposit2 = _deposit(initialDeposit, alice);
        vm.stopPrank();

        assertEq(previewDeposit2, deposit2, "previewed deposit amount is the same as actual deposit amount");
    }

    function testDeductRealizedProfitInAccruedInterest() public {
        dueBy = block.timestamp + 30 days;
        interestApr = 1000; // 10% APR
        upfrontBps = 8000; // 80% upfront

        uint256 initialDeposit = 100000000000;
        uint256 invoiceAmount =   50000000000;

        vm.startPrank(alice);
        _deposit(initialDeposit, alice);
        vm.stopPrank();

        // Creditor creates the invoice
        vm.startPrank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceAmount, dueBy);
        vm.stopPrank();

        // Underwriter approves the invoice
        vm.startPrank(underwriter);
        _approveInvoice(invoiceId, interestApr, spreadBps, upfrontBps, 0);
        vm.stopPrank();

        // creditor funds the invoice
        vm.startPrank(bob);
        bullaClaim.approve(_creditModuleAddress(), invoiceId);
        _fundInvoice(invoiceId, upfrontBps, address(0));
        vm.stopPrank();

        // After days of interest is not 0
        vm.warp(block.timestamp + 1 days);

        // Preview deposit after funded invoice but before partial claim payment
        uint256 previewDepositBefore = _previewDeposit(initialDeposit);

        uint256 halfOfInvoiceAmount = invoiceAmount / 2;
        // Debtor pays half of the invoice
        vm.startPrank(alice);
        asset.approve(address(bullaClaim), halfOfInvoiceAmount);
        bullaClaim.payClaim(invoiceId, halfOfInvoiceAmount);
        vm.stopPrank();
        
        // Preview deposit after funded invoice but before partial claim payment
        uint256 previewDepositAfterHalfPay = _previewDeposit(initialDeposit);
        
        assertEq(previewDepositAfterHalfPay, previewDepositBefore, "payments that have not generated profit should not change accrued interest");

        uint256 invoiceRemainder = invoiceAmount - halfOfInvoiceAmount;

        // Debtor pays remainder before reconciliation
        vm.startPrank(alice);
        asset.approve(address(bullaClaim), invoiceRemainder);
        bullaClaim.payClaim(invoiceId, invoiceRemainder);
        vm.stopPrank();

        // Preview deposit after claim payment
        uint256 previewDepositAfterFullPay = _previewDeposit(initialDeposit);
        
        // Allow small margin of error for rounding differences in dailyInterestRate calculations (~0.000039%)
        assertApproxEqAbs(previewDepositAfterFullPay, previewDepositAfterHalfPay, 10000, "Reconciliation should not change deposit value");
    }

    function testOnlyAuthorizedDepositorsCanRedeem() public {
        vm.startPrank(userWithoutPermissions);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedRedeem(address)", userWithoutPermissions));
        _redeem(1 ether, userWithoutPermissions, alice);
        vm.stopPrank();
    }

    function testOnlyAuthorizedOwnersCanRedeem() public {
        uint256 initialDeposit = 20000000;

        // Alice deposits
        vm.startPrank(alice);
        _deposit(initialDeposit, alice);

        // Alice tries to send BFTs to unauthorized user — transfer restricted
        uint sharesBalance = _shareToken().balanceOf(alice);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedTransfer(address)", userWithoutPermissions));
        _shareToken().transfer(userWithoutPermissions, sharesBalance);
        vm.stopPrank();

        // Even if we grant deposit permissions (to allow receiving tokens),
        // redeem still requires redeem permissions
        depositPermissions.allow(userWithoutPermissions);

        vm.startPrank(alice);
        _shareToken().transfer(userWithoutPermissions, sharesBalance);
        vm.stopPrank();

        vm.startPrank(userWithoutPermissions);
        _shareToken().approve(alice, initialDeposit);
        vm.stopPrank();

        vm.startPrank(alice);
        vm.expectRevert(abi.encodeWithSignature("UnauthorizedRedeem(address)", userWithoutPermissions));
        _redeem(sharesBalance, userWithoutPermissions, userWithoutPermissions);
        vm.stopPrank();
    }

    /*
    @dev this test passes, showing how inflations by traditional stealth deposits don't work since those funds aren't taken into consideration
    when calculating depositor shares.
    */
    function testDepositInflationAttack() public {
        address firstDepositor = makeAddr("firstDepositor");
        address secondDepositor = makeAddr("secondDepositor");

        uint256 firstDepositAmount = 1;
        uint256 secondDepositAmount = 1e18;
        uint256 inflationAmount = 100e18;

        permitUser(firstDepositor, true, firstDepositAmount + inflationAmount);
        permitUser(secondDepositor, true, secondDepositAmount);

        vm.startPrank(firstDepositor);
        uint256 firstDepositorShares = _deposit(firstDepositAmount, firstDepositor);
        vm.stopPrank();

        // Inflation isn't tracked due to internal accounting logic
        vm.prank(address(firstDepositor));
        asset.transfer(_custodyAddress(), inflationAmount);

        vm.startPrank(secondDepositor);
        uint256 secondDepositorShares = _deposit(secondDepositAmount, secondDepositor);
        vm.stopPrank();

        assertEq(firstDepositorShares, 1, "First depositor should have 1 share");
        assertEq(secondDepositorShares, 1e18, "Second depositor should have 1e18 shares");
    }
}