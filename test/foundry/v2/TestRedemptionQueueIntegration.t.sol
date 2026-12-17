// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "../CommonSetup.t.sol";
import {IRedemptionQueue} from "test/reference/v2_2/interfaces/IRedemptionQueue.sol";
import {CreateClaimApprovalType} from "bulla-contracts-v2/src/types/Types.sol";
import {EIP712Helper} from "../utils/EIP712Helper.sol";

/**
 * @title TestRedemptionQueueIntegration
 * @notice Tests redemption queue functionality integrated with BullaFactoring
 * @dev Tests automatic queue processing, FIFO ordering, and integration with other contract functions
 */
contract TestRedemptionQueueIntegration is CommonSetup {
    
    EIP712Helper public sigHelper;
    // Additional test users
    address david = address(0x4);
    address eve = address(0x5);
    
    function setUp() public override {
        super.setUp();
        sigHelper = new EIP712Helper(address(bullaClaim));

        // Grant permissions to charlie for deposits/redemptions
        depositPermissions.allow(charlie);
        redeemPermissions.allow(charlie);
        factoringPermissions.allow(alice);
        factoringPermissions.allow(charlie);

        // Set up permitCreateClaim for Bob to create loans via BullaFrendLend
        bullaClaim.approvalRegistry().permitCreateClaim({
            user: bob,
            controller: address(bullaFrendLend),
            approvalType: CreateClaimApprovalType.Approved,
            approvalCount: type(uint64).max,
            isBindingAllowed: true,
            signature: sigHelper.signCreateClaimPermit({
                pk: bobPK,
                user: bob,
                controller: address(bullaFrendLend),
                approvalType: CreateClaimApprovalType.Approved,
                approvalCount: type(uint64).max,
                isBindingAllowed: true
            })
        });

        // Setup additional test users with asset
        deal(address(asset), david, 10000000);
        deal(address(asset), eve, 10000000);
        
        // Grant permissions for additional users
        depositPermissions.allow(david);
        depositPermissions.allow(eve);
        redeemPermissions.allow(david);
        redeemPermissions.allow(eve);
        factoringPermissions.allow(david);
        factoringPermissions.allow(eve);
        bullaApprovalRegistry.setAuthorizedContract(david, true);
        bullaApprovalRegistry.setAuthorizedContract(eve, true);
        
        // Approve asset for all test users
        vm.prank(david);
        asset.approve(address(bullaFactoring), type(uint256).max);
        
        vm.prank(eve);
        asset.approve(address(bullaFactoring), type(uint256).max);
        
        // Additional approvals for bullaClaim contract for payments
        vm.prank(alice);
        asset.approve(address(bullaClaim), type(uint256).max);
        
        vm.prank(bob);
        asset.approve(address(bullaClaim), type(uint256).max);
        
        vm.prank(charlie);
        asset.approve(address(bullaClaim), type(uint256).max);
        
        vm.prank(david);
        asset.approve(address(bullaClaim), type(uint256).max);
        
        vm.prank(eve);
        asset.approve(address(bullaClaim), type(uint256).max);
    }

    // ============================================
    // 1. Basic Queue Functionality Tests
    // ============================================

    function testRedeemAndOrQueue_FullRedemptionWhenSufficientLiquidity() public {
        uint256 depositAmount = 1000000;
        uint256 redeemShares = 500000;
        
        // Alice deposits
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        
        // Alice attempts to redeem - should fully redeem
        vm.prank(alice);
        vm.recordLogs();
        uint256 redeemedAssets = bullaFactoring.redeem(redeemShares, alice, alice);

        (uint256 queuedShares, ) = getQueuedSharesAndAssetsFromEvent();
        
        assertEq(redeemedAssets, redeemShares, "Should redeem full amount");
        assertEq(queuedShares, 0, "Should not queue any shares");
        assertTrue(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should be empty");
    }

    function testRedeemAndOrQueue_PartialRedemptionWithQueuing() public {
        uint256 depositAmount = 1000000;
        uint256 redeemShares = 800000;
        uint256 invoiceAmount = 600000;
        
        // Alice deposits
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        
        // Fund an invoice to reduce liquidity
        vm.prank(alice);
        uint256 invoiceId = createClaim(alice, bob, invoiceAmount, dueBy);
        vm.prank(underwriter);
        _approveInvoice(invoiceId, 1000, 100, 8000, 0);
        
        vm.prank(alice);
        bullaClaim.approve(address(bullaFactoring), invoiceId);
        vm.prank(alice);
        _fundInvoice(invoiceId, 8000, address(0));
        
        // Alice attempts to redeem more than available - should partially redeem and queue
        vm.recordLogs();
        vm.prank(alice);
        uint256 redeemedAssets = bullaFactoring.redeem(redeemShares, alice, alice);
        
        // Parse the RedemptionQueued event to get actual queued shares
        (uint256 queuedShares, ) = getQueuedSharesAndAssetsFromEvent();
        
        assertTrue(redeemedAssets > 0, "Should redeem some amount");
        assertTrue(queuedShares > 0, "Should queue remaining shares");
        assertEq(redeemedAssets + queuedShares, redeemShares, "Total should equal requested");
        assertFalse(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should not be empty");
    }

    function testRedeemAndOrQueue_ZeroRedemptionWithFullQueuing() public {
        uint256 depositAmount = 1000000;
        uint256 redeemShares = 500000;
        
        // Alice deposits
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        
        // Fund an invoice that uses all liquidity
        vm.prank(bob);
        uint256 invoiceId = createClaim(bob, alice, depositAmount, dueBy);
        vm.prank(underwriter);
        _approveInvoice(invoiceId, 1000, 100, 10000, 0);
        
        vm.prank(bob);
        bullaClaim.approve(address(bullaFactoring), invoiceId);
        vm.prank(bob);
        _fundInvoice(invoiceId, 10000, address(0));

        // Alice attempts to redeem - should queue all shares
        vm.expectEmit(true, true, false, true);
        emit IRedemptionQueue.RedemptionQueued(alice, alice, redeemShares, 0, 0);
        
        vm.prank(alice);
        uint256 redeemedAssets = bullaFactoring.redeem(redeemShares, alice, alice);
        
        assertEq(redeemedAssets, 0, "Should redeem nothing");
        assertFalse(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should not be empty");
    }

    function testWithdrawAndOrQueue_FullWithdrawalWhenSufficientLiquidity() public {
        uint256 depositAmount = 1000000;
        uint256 withdrawAssets = 500000;
        
        // Alice deposits
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        
        // Alice attempts to withdraw - should fully withdraw
        vm.recordLogs();
        vm.prank(alice);
        uint256 redeemedShares = bullaFactoring.withdraw(withdrawAssets, alice, alice);
        (, uint256 queuedAssets) = getQueuedSharesAndAssetsFromEvent();
        
        assertEq(redeemedShares, withdrawAssets, "Should redeem equivalent shares");
        assertEq(queuedAssets, 0, "Should not queue any assets");
        assertTrue(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should be empty");
    }

    function testWithdrawAndOrQueue_PartialWithdrawalWithQueuing() public {
        uint256 depositAmount = 1000000;
        uint256 withdrawAssets = 800000;
        uint256 invoiceAmount = 600000;
        
        // Alice deposits
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        
        // Fund an invoice to reduce liquidity
        vm.prank(bob);
        uint256 invoiceId = createClaim(bob, alice, invoiceAmount, dueBy);
        vm.prank(underwriter);
        _approveInvoice(invoiceId, 1000, 100, 8000, 0);
        
        vm.prank(bob);
        bullaClaim.approve(address(bullaFactoring), invoiceId);
        vm.prank(bob);
        _fundInvoice(invoiceId, 8000, address(0));
        
        // Alice attempts to withdraw more than available - should partially withdraw and queue
        vm.recordLogs();
        vm.prank(alice);
        uint256 redeemedShares = bullaFactoring.withdraw(withdrawAssets, alice, alice);
        
        // Parse the RedemptionQueued event to get actual queued assets
        (, uint256 queuedAssets) = getQueuedSharesAndAssetsFromEvent();
        
        assertTrue(redeemedShares > 0, "Should redeem some shares");
        assertTrue(queuedAssets > 0, "Should queue remaining assets");
        assertFalse(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should not be empty");
    }

    function testWithdrawAndOrQueue_ZeroWithdrawalWithFullQueuing() public {
        uint256 depositAmount = 1000000;
        uint256 withdrawAssets = 500000;
        
        // Alice deposits
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        
        // Fund an invoice that uses all liquidity
        vm.prank(bob);
        uint256 invoiceId = createClaim(bob, alice, depositAmount, dueBy);
        vm.prank(underwriter);
        _approveInvoice(invoiceId, 1000, 100, 10000, 0);
        
        vm.prank(bob);
        bullaClaim.approve(address(bullaFactoring), invoiceId);
        vm.prank(bob);
        _fundInvoice(invoiceId, 10000, address(0));
        
        vm.recordLogs();
        vm.expectEmit(true, true, false, true);
        emit IRedemptionQueue.RedemptionQueued(alice, alice, 0, withdrawAssets, 0);
        
        vm.prank(alice);
        uint256 redeemedShares = bullaFactoring.withdraw(withdrawAssets, alice, alice);
        (, uint256 queuedAssets) = getQueuedSharesAndAssetsFromEvent();
        
        assertEq(redeemedShares, 0, "Should redeem nothing");
        assertEq(queuedAssets, withdrawAssets, "Should queue all assets");
        assertFalse(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should not be empty");
    }

    // ============================================
    // 3. FIFO Queue Order Tests
    // ============================================

    function testFIFOQueueOrder_MultipleUsersQueueInOrder() public {
        uint256 depositAmount = 1000000;
        uint256 queueAmount =    600000;
        
        // All users deposit
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        vm.prank(bob);
        bullaFactoring.deposit(depositAmount, bob);
        vm.prank(charlie);
        bullaFactoring.deposit(depositAmount, charlie);
        
        // Fund large invoice to eliminate liquidity
        vm.prank(david);
        uint256 invoiceId = createClaim(david, eve, 2500000, dueBy);
        vm.prank(underwriter);
        _approveInvoice(invoiceId, 1000, 100, 10000, 0);
        vm.prank(david);
        bullaClaim.approve(address(bullaFactoring), invoiceId);
        vm.prank(david);
        _fundInvoice(invoiceId, 10000, address(0));
        
        // Users queue redemptions in order: Alice, Bob, Charlie
        vm.prank(alice);
        bullaFactoring.redeem(queueAmount, alice, alice);
        
        vm.prank(bob);
        bullaFactoring.redeem(queueAmount, bob, bob);
        
        vm.prank(charlie);
        bullaFactoring.redeem(queueAmount, charlie, charlie);
        
        // Read balances before triggering queue processing
        uint256 aliceBalanceBefore = asset.balanceOf(alice);
        uint256 bobBalanceBefore = asset.balanceOf(bob);
        uint256 charlieBalanceBefore = asset.balanceOf(charlie);
        
        // Add limited liquidity through deposits - enough for only Alice's redemption (600k + buffer)
        vm.prank(david);
        bullaFactoring.deposit(650000, david); // Only enough for Alice's redemption + some for Bob

        
        bullaFactoring.processRedemptionQueue();
        
        uint256 aliceBalanceAfter = asset.balanceOf(alice);
        uint256 bobBalanceAfter = asset.balanceOf(bob);
        uint256 charlieBalanceAfter = asset.balanceOf(charlie);
        
        // Alice should be processed first (FIFO), Bob may be partially processed, Charlie should not be processed
        assertTrue(aliceBalanceAfter > aliceBalanceBefore, "Alice should be processed first (FIFO)");
        
        // Bob might get partially processed if there's enough liquidity left after Alice
        uint256 aliceIncrease = aliceBalanceAfter - aliceBalanceBefore;
        uint256 bobIncrease = bobBalanceAfter - bobBalanceBefore;
        uint256 charlieIncrease = charlieBalanceAfter - charlieBalanceBefore;
        
        // Verify FIFO: Alice processed first, then Bob, then Charlie gets nothing
        assertTrue(aliceIncrease > 0, "Alice should be processed first");
        assertEq(charlieIncrease, 0, "Charlie should NOT be processed (FIFO - last in queue)");
        
        // Alice should have smaller increase than Bob since Alice had smaller queue amount
        assertTrue(aliceIncrease < bobIncrease, "Alice should have smaller redemption than Bob (different queue amounts)");
        
        // Queue should still have pending redemptions (Charlie and possibly remaining Bob)
        assertFalse(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should still have pending redemptions");
    }

    // ============================================
    // 4. Integration with Contract State Tests
    // ============================================

    function testRedeemAndOrQueue_RespectsMaxRedeemLimits() public {
        uint256 depositAmount = 1000000;
        uint256 excessiveRedeemAmount = 2000000; // More than user's balance
        
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        
        uint256 aliceBalance = bullaFactoring.balanceOf(alice);
        
        vm.recordLogs();
        vm.prank(alice);
        uint256 redeemedAssets = bullaFactoring.redeem(excessiveRedeemAmount, alice, alice);
        
        // Request should be capped to user's balance
        // Since queue is empty and full liquidity available, all shares are redeemed immediately
        assertEq(redeemedAssets, aliceBalance, "Should redeem full balance (capped from excessive request)");
        assertEq(bullaFactoring.balanceOf(alice), 0, "Alice should have 0 shares after redemption");
        assertTrue(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should be empty - no excess beyond balance");
    }

    // ============================================
    // 5. Edge Cases and Error Conditions
    // ============================================

    function testQueueRedemption_WithZeroShares() public {
        vm.prank(alice);
        bullaFactoring.deposit(1000000, alice);
            
        vm.recordLogs();
        vm.prank(alice);
        uint256 redeemedAssets = bullaFactoring.redeem(0, alice, alice);
        
        (uint256 queuedShares, ) = getQueuedSharesAndAssetsFromEvent();
        
        assertEq(queuedShares, 0, "Should queue nothing");
        assertEq(redeemedAssets, 0, "Should redeem nothing");
        assertTrue(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should remain empty");
    }

    function testQueueProcessing_OwnerInsufficientBalance() public {
        uint256 depositAmount = 1000000;
        uint256 queueAmount = 500000;
        
        // Alice deposits and queues redemption
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        
        // Create liquidity constraint
        vm.prank(bob);
        uint256 invoiceId = createClaim(bob, alice, 800000, dueBy);
        vm.prank(underwriter);
        _approveInvoice(invoiceId, 1000, 100, 9000, 0);
        vm.prank(bob);
        bullaClaim.approve(address(bullaFactoring), invoiceId);
        vm.prank(bob);
        _fundInvoice(invoiceId, 9000, address(0));
        
        vm.prank(alice);
        bullaFactoring.redeem(queueAmount, alice, alice);
        
        uint256 aliceShares = bullaFactoring.balanceOf(alice);

        // Alice transfers away her shares
        vm.prank(alice);
        bullaFactoring.transfer(bob, aliceShares);
        
        // Pay invoice to restore liquidity
        vm.prank(alice);
        bullaClaim.payClaim(invoiceId, 800000);
        
        // Processing should skip Alice's redemption due to insufficient balance
        uint256 aliceBalanceBefore = asset.balanceOf(alice);
        
        bullaFactoring.processRedemptionQueue();
        uint256 aliceBalanceAfter = asset.balanceOf(alice);
        
        assertEq(aliceBalanceAfter, aliceBalanceBefore, "Alice should not receive anything");
        assertTrue(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should be empty after transfer");
    }

    function testQueueProcessing_SkipsOwnerWithRevokedRedeemPermissions() public {
        uint256 depositAmount = 1000000;
        uint256 queueAmount = 500000;

        // Alice deposits while permitted
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);

        // Create liquidity constraint so the redemption must be queued.
        // Use david as the debtor so paying the invoice does not change alice's USDC balance.
        vm.prank(bob);
        uint256 invoiceId = createClaim(bob, david, 800000, dueBy);
        vm.prank(underwriter);
        _approveInvoice(invoiceId, 1000, 100, 9000, 0);
        vm.prank(bob);
        bullaClaim.approve(address(bullaFactoring), invoiceId);
        vm.prank(bob);
        _fundInvoice(invoiceId, 9000, address(0));

        // Alice queues a redemption while still permitted
        vm.prank(alice);
        bullaFactoring.redeem(queueAmount, alice, alice);
        assertFalse(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should hold Alice's redemption");

        uint256 aliceSharesBeforeRevoke = bullaFactoring.balanceOf(alice);
        uint256 aliceAssetsBeforeRevoke = asset.balanceOf(alice);

        // Admin revokes Alice's redeem permissions after the redemption is queued
        redeemPermissions.disallow(alice);

        // Restore liquidity so the queue would otherwise drain — invoice repayment
        // automatically triggers processRedemptionQueue inside reconcileActivePaidInvoices.
        vm.prank(david);
        bullaClaim.payClaim(invoiceId, 800000);

        // And an explicit call to be sure
        bullaFactoring.processRedemptionQueue();

        assertEq(
            asset.balanceOf(alice),
            aliceAssetsBeforeRevoke,
            "Revoked owner should not receive queued payout"
        );
        assertEq(
            bullaFactoring.balanceOf(alice),
            aliceSharesBeforeRevoke,
            "Revoked owner should retain their shares (no burn)"
        );
        assertTrue(
            bullaFactoring.getRedemptionQueue().isQueueEmpty(),
            "Queue entry for revoked owner should be dropped"
        );

        // Gate is on current state, not grandfathered.
        redeemPermissions.allow(alice);
        vm.prank(alice);
        bullaFactoring.redeem(queueAmount, alice, alice);
        bullaFactoring.processRedemptionQueue();
        assertGt(
            asset.balanceOf(alice),
            aliceAssetsBeforeRevoke,
            "Re-permitted owner should be able to redeem"
        );
    }

    function testQueueProcessing_SkipsReceiverWithRevokedRedeemPermissions() public {
        uint256 depositAmount = 1000000;
        uint256 queueAmount = 500000;

        // Charlie is the payout receiver and plays no role in the invoice, so his
        // balance only ever moves from a queued payout. Permit him to redeem.
        redeemPermissions.allow(charlie);

        // Alice deposits while permitted
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);

        // Create liquidity constraint so the redemption must be queued.
        // Use david as the debtor so paying the invoice does not change charlie's USDC balance.
        vm.prank(bob);
        uint256 invoiceId = createClaim(bob, david, 800000, dueBy);
        vm.prank(underwriter);
        _approveInvoice(invoiceId, 1000, 100, 9000, 0);
        vm.prank(bob);
        bullaClaim.approve(address(bullaFactoring), invoiceId);
        vm.prank(bob);
        _fundInvoice(invoiceId, 9000, address(0));

        // Alice queues a redemption paying out to Charlie (receiver != owner) while both permitted
        vm.prank(alice);
        bullaFactoring.redeem(queueAmount, charlie, alice);
        assertFalse(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should hold Alice's redemption");

        uint256 aliceSharesBeforeRevoke = bullaFactoring.balanceOf(alice);
        uint256 charlieAssetsBeforeRevoke = asset.balanceOf(charlie);

        // Admin revokes the receiver's (Charlie's) redeem permissions, leaving the owner (Alice) allowed
        redeemPermissions.disallow(charlie);

        // Restore liquidity so the queue would otherwise drain — invoice repayment
        // automatically triggers processRedemptionQueue inside reconcileActivePaidInvoices.
        vm.prank(david);
        bullaClaim.payClaim(invoiceId, 800000);

        // And an explicit call to be sure
        bullaFactoring.processRedemptionQueue();

        assertEq(
            asset.balanceOf(charlie),
            charlieAssetsBeforeRevoke,
            "Revoked receiver should not receive queued payout"
        );
        assertEq(
            bullaFactoring.balanceOf(alice),
            aliceSharesBeforeRevoke,
            "Owner should retain their shares when receiver is revoked (no burn)"
        );
        assertTrue(
            bullaFactoring.getRedemptionQueue().isQueueEmpty(),
            "Queue entry for revoked receiver should be dropped"
        );

        // Gate is on current state, not grandfathered.
        redeemPermissions.allow(charlie);
        vm.prank(alice);
        bullaFactoring.redeem(queueAmount, charlie, alice);
        bullaFactoring.processRedemptionQueue();
        assertGt(
            asset.balanceOf(charlie),
            charlieAssetsBeforeRevoke,
            "Re-permitted receiver should be able to receive the payout"
        );
    }

    // ============================================
    // 6. Queue State Management Tests
    // ============================================

    function testGetNextRedemption_ReturnsCorrectData() public {
        uint256 depositAmount = 1000000;
        uint256 queueAmount = 300000;
        
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        
        // Create liquidity constraint and queue
        vm.prank(bob);
        uint256 invoiceId = createClaim(bob, alice, 800000, dueBy);
        vm.prank(underwriter);
        _approveInvoice(invoiceId, 1000, 100, 9000, 0);
        vm.prank(bob);
        bullaClaim.approve(address(bullaFactoring), invoiceId);
        vm.prank(bob);
        _fundInvoice(invoiceId, 9000, address(0));
        
        vm.recordLogs();
        vm.prank(alice);
        bullaFactoring.redeem(queueAmount, alice, alice);
        
        (uint256 queuedShares, ) = getQueuedSharesAndAssetsFromEvent();
        
        IRedemptionQueue.QueuedRedemption memory redemption = bullaFactoring.getRedemptionQueue().getNextRedemption();
        
        assertEq(redemption.owner, alice, "Owner should be Alice");
        assertEq(redemption.receiver, alice, "Receiver should be Alice");
        assertEq(redemption.shares, queuedShares, "Shares should match queued amount");
        assertEq(redemption.assets, 0, "Assets should be 0 for share-based redemption");
    }

    // ============================================
    // 7. Complex Scenarios
    // ============================================

    function testMixedShareAndAssetRedemptions() public {
        uint256 depositAmount = 1000000;
        
        // Multiple users deposit
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        vm.prank(bob);
        bullaFactoring.deposit(depositAmount, bob);
        vm.prank(charlie);
        bullaFactoring.deposit(depositAmount, charlie);
        
        // Create liquidity constraint
        vm.prank(david);
        uint256 invoiceId = createClaim(david, eve, 2500000, dueBy);
        vm.prank(underwriter);
        _approveInvoice(invoiceId, 1000, 100, 10000, 0);
        vm.prank(david);
        bullaClaim.approve(address(bullaFactoring), invoiceId);
        vm.prank(david);
        _fundInvoice(invoiceId, 10000, address(0));
        
        // Mixed redemption types
        vm.prank(alice);
        bullaFactoring.redeem(depositAmount, alice, alice); // Share-based
        
        vm.prank(bob);
        bullaFactoring.withdraw(depositAmount, bob, bob); // Asset-based
        
        vm.prank(charlie);
        bullaFactoring.redeem(depositAmount, charlie, charlie); // Share-based
        
        assertFalse(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should have mixed redemptions");
        
        // Read balances before triggering queue processing
        uint256 aliceBalanceBefore = asset.balanceOf(alice);
        uint256 charlieBalanceBefore = asset.balanceOf(charlie);
        
        // Add limited liquidity through deposits - enough for only Alice's redemption (1M + buffer)
        vm.prank(david);
        bullaFactoring.deposit(1100000, david); // Only enough for Alice's redemption + some for Bob
        
        
        bullaFactoring.processRedemptionQueue();
        
        // Verify FIFO processing works with mixed types
        uint256 aliceIncrease = asset.balanceOf(alice) - aliceBalanceBefore;
        uint256 charlieIncrease = asset.balanceOf(charlie) - charlieBalanceBefore;
        
        // Alice should be processed first (FIFO), Charlie should not be processed
        assertTrue(aliceIncrease > 0, "Alice should be processed (first in FIFO)");
        assertEq(charlieIncrease, 0, "Charlie should NOT be processed yet (FIFO order)");
        
        // Bob might get partially processed if there's enough liquidity after Alice
        // Verify queue still has pending redemptions
        assertFalse(bullaFactoring.getRedemptionQueue().isQueueEmpty(), "Queue should still have pending redemptions");
    }

    // ============================================
    // 8. Permission and Access Control
    // ============================================

    function testQueueRespects_PermissionChanges() public {
        uint256 depositAmount = 1000000;
        
        vm.prank(alice);
        bullaFactoring.deposit(depositAmount, alice);
        
        // Queue redemption
        vm.prank(alice);
        bullaFactoring.redeem(500000, alice, alice);
        
        // Remove Alice's redeem permissions
        vm.prank(address(this));
        redeemPermissions.disallow(alice);
        
        // Attempt to queue another redemption should fail
        vm.prank(alice);
        vm.expectRevert();
        bullaFactoring.redeem(200000, alice, alice);
    }

    // ============================================
    // 10. Multiple Operation Integration
    // ============================================

} 
