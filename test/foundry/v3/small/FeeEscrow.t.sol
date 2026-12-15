// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {FeeEscrow} from "contracts/FeeEscrow.sol";
import {ProtocolRegistry} from "contracts/ProtocolRegistry.sol";
import {IFeeEscrow, Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {IV3Errors} from "contracts/interfaces/IV3Errors.sol";
import {MockUSDC} from "contracts/mocks/MockUSDC.sol";
import {
    SmallMockPoolCore,
    SmallMockPoolSettings,
    SmallMockBlocklistToken,
    SmallMockReentrantToken,
    SmallMockReentrantOnPullToken
} from "./mocks/SmallMocks.sol";

contract SmallFeeEscrowTest is Test {
    event PoolRoleCredited(address indexed creditor, bytes32 indexed role, uint256 amount);
    event PoolRoleClaimed(bytes32 indexed role, address indexed payee, uint256 amount);

    bytes32 constant PROTOCOL = Payees.PROTOCOL_FEE;
    bytes32 constant ADMIN = Payees.ADMIN_FEE;
    bytes32 constant INSURER = Payees.INSURER;
    bytes32 constant OTHER = "OTHER";

    address dao = makeAddr("dao");
    address protocolRecipient = makeAddr("protocolRecipient");
    address admin = makeAddr("admin");
    address insurer = makeAddr("insurer");
    address creditor = makeAddr("creditor");
    address stranger = makeAddr("stranger");

    address implementation;
    ProtocolRegistry registry;
    SmallMockPoolSettings settings;
    SmallMockPoolCore poolCore;
    MockUSDC asset;
    FeeEscrow escrow;

    function setUp() public {
        implementation = address(new FeeEscrow());
        registry = new ProtocolRegistry(dao, protocolRecipient, 730, 0, 0);
        settings = new SmallMockPoolSettings(registry);
        settings.setAdminFeeRecipient(admin);
        settings.setInsurer(insurer);
        poolCore = new SmallMockPoolCore(address(settings));
        asset = new MockUSDC();
        escrow = _newEscrow(address(poolCore), address(asset));
    }

    // ---------------------------------------------------------------- helpers

    function _newEscrow(address core, address token) internal returns (FeeEscrow e) {
        e = FeeEscrow(Clones.clone(implementation));
        e.initialize(core, token);
    }

    function _credits3(uint256 p, uint256 a, uint256 i) internal pure returns (IFeeEscrow.RoleCredit[] memory c) {
        c = new IFeeEscrow.RoleCredit[](3);
        c[0] = IFeeEscrow.RoleCredit(PROTOCOL, p);
        c[1] = IFeeEscrow.RoleCredit(ADMIN, a);
        c[2] = IFeeEscrow.RoleCredit(INSURER, i);
    }

    function _one(bytes32 role, uint256 amount) internal pure returns (IFeeEscrow.RoleCredit[] memory c) {
        c = new IFeeEscrow.RoleCredit[](1);
        c[0] = IFeeEscrow.RoleCredit(role, amount);
    }

    /// The pool's pattern: mint, approve exactly the total, credit.
    function _credit(address from, IFeeEscrow.RoleCredit[] memory c) internal returns (uint256 total) {
        uint256 sum;
        for (uint256 i; i < c.length; ++i) sum += c[i].amount;
        asset.mint(from, sum);
        vm.startPrank(from);
        asset.approve(address(escrow), sum);
        total = escrow.credit(c);
        vm.stopPrank();
    }

    function _sumOfRoles() internal view returns (uint256) {
        return escrow.poolRoleBalance(PROTOCOL) + escrow.poolRoleBalance(ADMIN) + escrow.poolRoleBalance(INSURER)
            + escrow.poolRoleBalance(OTHER);
    }

    // ---------------------------------------------------------------- initialization

    function test_initialize_wiresPoolAndAsset() public view {
        assertEq(escrow.poolCore(), address(poolCore));
        assertEq(escrow.asset(), address(asset));
        assertEq(escrow.totalOwed(), 0);
    }

    function test_initialize_rejectsZeroAddresses() public {
        FeeEscrow e = FeeEscrow(Clones.clone(implementation));
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        e.initialize(address(0), address(asset));
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        e.initialize(address(poolCore), address(0));
    }

    function test_implementation_cannotBeInitialized() public {
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        FeeEscrow(implementation).initialize(address(poolCore), address(asset));
    }

    // ---------------------------------------------------------------- ESC-1

    function test_ESC_1_balanceCoversTotalOwedAndTotalOwedIsTheSum() public {
        _credit(creditor, _credits3(100, 200, 300));
        _credit(stranger, _credits3(7, 0, 11));
        assertEq(escrow.totalOwed(), _sumOfRoles());
        assertEq(escrow.totalOwed(), 618);
        assertGe(asset.balanceOf(address(escrow)), escrow.totalOwed());

        escrow.claimPoolRole(ADMIN);
        assertEq(escrow.totalOwed(), _sumOfRoles());
        assertGe(asset.balanceOf(address(escrow)), escrow.totalOwed());

        // A donation outside `credit` is nobody's balance: ">=" still holds.
        asset.mint(address(escrow), 5);
        assertGe(asset.balanceOf(address(escrow)), escrow.totalOwed());
        assertEq(escrow.totalOwed(), _sumOfRoles());
    }

    // ---------------------------------------------------------------- ESC-2

    function test_ESC_2_creditPullsExactlyTheTotalAndRaisesTheBalances() public {
        asset.mint(creditor, 1_000);
        vm.startPrank(creditor);
        asset.approve(address(escrow), 600);
        vm.expectEmit(address(escrow));
        emit PoolRoleCredited(creditor, PROTOCOL, 100);
        vm.expectEmit(address(escrow));
        emit PoolRoleCredited(creditor, ADMIN, 200);
        vm.expectEmit(address(escrow));
        emit PoolRoleCredited(creditor, INSURER, 300);
        uint256 total = escrow.credit(_credits3(100, 200, 300));
        vm.stopPrank();

        assertEq(total, 600);
        assertEq(asset.balanceOf(creditor), 400);
        assertEq(asset.balanceOf(address(escrow)), 600);
        assertEq(escrow.poolRoleBalance(PROTOCOL), 100);
        assertEq(escrow.poolRoleBalance(ADMIN), 200);
        assertEq(escrow.poolRoleBalance(INSURER), 300);
        assertEq(escrow.totalOwed(), 600);
    }

    function test_ESC_2_zeroEntriesAreSkippedAndAZeroTotalPullsNothing() public {
        vm.recordLogs();
        vm.prank(creditor); // no tokens, no allowance
        uint256 total = escrow.credit(_credits3(0, 0, 0));
        assertEq(total, 0);
        assertEq(vm.getRecordedLogs().length, 0, "no event, no transfer");

        vm.prank(creditor);
        assertEq(escrow.credit(new IFeeEscrow.RoleCredit[](0)), 0);
        assertEq(escrow.totalOwed(), 0);

        _credit(creditor, _credits3(0, 50, 0));
        assertEq(escrow.poolRoleBalance(PROTOCOL), 0);
        assertEq(escrow.poolRoleBalance(ADMIN), 50);
        assertEq(escrow.totalOwed(), 50);
    }

    function test_ESC_2_repeatedRoleEntriesAddUp() public {
        IFeeEscrow.RoleCredit[] memory c = new IFeeEscrow.RoleCredit[](2);
        c[0] = IFeeEscrow.RoleCredit(ADMIN, 40);
        c[1] = IFeeEscrow.RoleCredit(ADMIN, 2);
        assertEq(_credit(creditor, c), 42);
        assertEq(escrow.poolRoleBalance(ADMIN), 42);
        assertEq(asset.balanceOf(address(escrow)), 42);
    }

    function test_ESC_2_aFailedPullRaisesNoBalance() public {
        asset.mint(creditor, 1_000);
        vm.startPrank(creditor);
        asset.approve(address(escrow), 599); // one short
        vm.expectRevert();
        escrow.credit(_credits3(100, 200, 300));
        vm.stopPrank();
        assertEq(escrow.totalOwed(), 0);
        assertEq(_sumOfRoles(), 0);
        assertEq(asset.balanceOf(address(escrow)), 0);
    }

    function test_ESC_2_aTotalThatOverflowsReverts() public {
        IFeeEscrow.RoleCredit[] memory c = new IFeeEscrow.RoleCredit[](2);
        c[0] = IFeeEscrow.RoleCredit(ADMIN, type(uint256).max);
        c[1] = IFeeEscrow.RoleCredit(INSURER, 1);
        vm.prank(creditor);
        vm.expectRevert(); // arithmetic overflow
        escrow.credit(c);
    }

    // ---------------------------------------------------------------- ESC-3

    function test_ESC_3_claimPaysTheWholeBalanceToTheCurrentPayee() public {
        _credit(creditor, _credits3(100, 200, 300));

        vm.expectEmit(address(escrow));
        emit PoolRoleClaimed(INSURER, insurer, 300);
        vm.prank(stranger);
        assertEq(escrow.claimPoolRole(INSURER), 300);

        assertEq(asset.balanceOf(insurer), 300);
        assertEq(escrow.poolRoleBalance(INSURER), 0);
        assertEq(escrow.totalOwed(), 300);

        assertEq(escrow.claimPoolRole(PROTOCOL), 100);
        assertEq(asset.balanceOf(protocolRecipient), 100);
        assertEq(escrow.claimPoolRole(ADMIN), 200);
        assertEq(asset.balanceOf(admin), 200);
        assertEq(asset.balanceOf(address(escrow)), 0);
        assertEq(escrow.totalOwed(), 0);
    }

    function test_ESC_3_aZeroBalanceReturnsZeroWithoutReadingThePayee() public {
        // A PoolCore with no code would make any payee lookup revert: the claim never makes one.
        FeeEscrow e = _newEscrow(makeAddr("noCode"), address(asset));
        vm.recordLogs();
        assertEq(e.claimPoolRole(ADMIN), 0);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function test_ESC_3_aRoleBalanceFollowsTheRole() public {
        _credit(creditor, _credits3(10, 20, 30));
        address newAdmin = makeAddr("newAdmin");
        address newInsurer = makeAddr("newInsurer");
        address newProtocol = makeAddr("newProtocol");
        settings.setAdminFeeRecipient(newAdmin);
        settings.setInsurer(newInsurer);
        vm.prank(dao);
        registry.setProtocolFeeRecipient(newProtocol);

        escrow.claimPoolRole(PROTOCOL);
        escrow.claimPoolRole(ADMIN);
        escrow.claimPoolRole(INSURER);
        assertEq(asset.balanceOf(newProtocol), 10);
        assertEq(asset.balanceOf(newAdmin), 20);
        assertEq(asset.balanceOf(newInsurer), 30);
        assertEq(asset.balanceOf(protocolRecipient) + asset.balanceOf(admin) + asset.balanceOf(insurer), 0);
    }

    // ---------------------------------------------------------------- ESC-4

    function test_ESC_4_aCreditChangesOnlyTheRolesItNames() public {
        _credit(creditor, _credits3(1, 2, 3));
        _credit(creditor, _one(ADMIN, 10));
        assertEq(escrow.poolRoleBalance(PROTOCOL), 1);
        assertEq(escrow.poolRoleBalance(ADMIN), 12);
        assertEq(escrow.poolRoleBalance(INSURER), 3);
        assertEq(escrow.poolRoleBalance(OTHER), 0);
    }

    function test_ESC_4_aClaimChangesOnlyItsRole() public {
        _credit(creditor, _credits3(1, 2, 3));
        escrow.claimPoolRole(ADMIN);
        assertEq(escrow.poolRoleBalance(PROTOCOL), 1);
        assertEq(escrow.poolRoleBalance(ADMIN), 0);
        assertEq(escrow.poolRoleBalance(INSURER), 3);
    }

    function test_ESC_4_aRoleWithNoPayeeKeepsItsBalanceAndBlocksNoOtherClaim() public {
        _credit(creditor, _credits3(100, 200, 0));
        _credit(creditor, _one(OTHER, 9)); // settings name no payee for an unknown role
        vm.prank(dao);
        registry.setProtocolFeeRecipient(address(0));

        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        escrow.claimPoolRole(PROTOCOL);
        vm.expectRevert(IV3Errors.ZeroAddress.selector);
        escrow.claimPoolRole(OTHER);
        assertEq(escrow.poolRoleBalance(PROTOCOL), 100);
        assertEq(escrow.poolRoleBalance(OTHER), 9);
        assertEq(escrow.totalOwed(), 309);

        assertEq(escrow.claimPoolRole(ADMIN), 200);
        assertEq(asset.balanceOf(admin), 200);

        // The balance stays until a payee is named, then goes to it.
        address later = makeAddr("later");
        vm.prank(dao);
        registry.setProtocolFeeRecipient(later);
        assertEq(escrow.claimPoolRole(PROTOCOL), 100);
        assertEq(asset.balanceOf(later), 100);
    }

    function test_ESC_4_aPayeeTheAssetRefusesBlocksOnlyItsRole() public {
        SmallMockBlocklistToken token = new SmallMockBlocklistToken();
        FeeEscrow e = _newEscrow(address(poolCore), address(token));
        token.mint(creditor, 30);
        vm.startPrank(creditor);
        token.approve(address(e), 30);
        e.credit(_credits3(10, 20, 0));
        vm.stopPrank();

        token.setBlocked(admin, true);
        vm.expectRevert("blocked");
        e.claimPoolRole(ADMIN);
        assertEq(e.poolRoleBalance(ADMIN), 20, "restored by the revert");
        assertEq(e.totalOwed(), 30);

        assertEq(e.claimPoolRole(PROTOCOL), 10);
        assertEq(token.balanceOf(protocolRecipient), 10);
    }

    // ---------------------------------------------------------------- ESC-5

    function test_ESC_5_aReentrantClaimIsNotPaidTwice() public {
        SmallMockReentrantToken token = new SmallMockReentrantToken();
        FeeEscrow e = _newEscrow(address(poolCore), address(token));
        token.mint(creditor, 1_000);
        vm.startPrank(creditor);
        token.approve(address(e), 1_000);
        e.credit(_credits3(0, 1_000, 0));
        vm.stopPrank();
        token.mint(address(e), 1_000); // extra tokens a second payment could take

        token.arm(e, ADMIN);
        assertEq(e.claimPoolRole(ADMIN), 1_000);
        assertEq(token.reentrantClaimResult(), 0, "the re-entered claim finds a zero balance");
        assertEq(token.balanceOf(admin), 1_000);
        assertEq(e.poolRoleBalance(ADMIN), 0);
        assertEq(e.totalOwed(), 0);
    }

    function test_ESC_5_aClaimReenteredFromThePullFindsTheBalanceBeforeTheCredit() public {
        // `credit` pulls first and raises the balances after, so a token that re-enters
        // `claimPoolRole` from `transferFrom` is paid what the role held before this credit and
        // nothing of it, and the escrow's balance covers `totalOwed()` throughout.
        SmallMockReentrantOnPullToken token = new SmallMockReentrantOnPullToken();
        FeeEscrow e = _newEscrow(address(poolCore), address(token));
        token.mint(creditor, 100);
        vm.startPrank(creditor);
        token.approve(address(e), 100);
        e.credit(_one(ADMIN, 40));
        vm.stopPrank();

        token.arm(e, ADMIN);
        vm.prank(creditor);
        assertEq(e.credit(_one(ADMIN, 60)), 60);

        assertEq(token.balanceOf(admin), 40, "the re-entered claim pays the earlier balance only");
        assertEq(e.poolRoleBalance(ADMIN), 60);
        assertEq(e.totalOwed(), 60);
        assertEq(token.balanceOf(address(e)), 60);
        assertEq(token.balanceOf(creditor), 0);
    }

    // ---------------------------------------------------------------- ESC-6

    function test_ESC_6_anyoneCreditsAndClaimsAndNothingCanBeReconfigured() public {
        address anyone = makeAddr("anyone");
        _credit(anyone, _one(INSURER, 5));
        vm.prank(anyone);
        assertEq(escrow.claimPoolRole(INSURER), 5);
        assertEq(asset.balanceOf(insurer), 5, "the destination is the role's, never the caller's");
        assertEq(asset.balanceOf(anyone), 0);

        vm.expectRevert(Initializable.InvalidInitialization.selector);
        escrow.initialize(makeAddr("otherCore"), makeAddr("otherAsset"));
        vm.prank(dao);
        vm.expectRevert(Initializable.InvalidInitialization.selector);
        escrow.initialize(makeAddr("otherCore"), makeAddr("otherAsset"));
        assertEq(escrow.poolCore(), address(poolCore));
        assertEq(escrow.asset(), address(asset));
    }

    // ---------------------------------------------------------------- ESC-7

    function test_ESC_7_creditPullsFromTheCallerOnlyAndLeavesNoAllowance() public {
        // Another account's allowance is never used: the pull is from msg.sender.
        asset.mint(creditor, 100);
        vm.prank(creditor);
        asset.approve(address(escrow), 100);
        vm.prank(stranger);
        vm.expectRevert();
        escrow.credit(_one(ADMIN, 100));
        assertEq(asset.balanceOf(creditor), 100);

        // An exact approval is consumed entirely.
        vm.prank(creditor);
        escrow.credit(_one(ADMIN, 100));
        assertEq(asset.allowance(creditor, address(escrow)), 0);

        // The escrow grants no allowance to anyone it talks to.
        escrow.claimPoolRole(ADMIN);
        assertEq(asset.allowance(address(escrow), admin), 0);
        assertEq(asset.allowance(address(escrow), creditor), 0);
        assertEq(asset.allowance(address(escrow), address(poolCore)), 0);
        assertEq(asset.allowance(address(escrow), address(settings)), 0);
    }

    // ---------------------------------------------------------------- fuzz

    /// After any sequence of credits, claims and payee changes, the sum of the balances equals
    /// the escrow's asset balance, and every claim pays the payee named at that moment.
    function testFuzz_sumOfBalancesEqualsAssetBalance(uint256[] calldata ops) public {
        bytes32[4] memory roles = [PROTOCOL, ADMIN, INSURER, OTHER];
        uint256 paidOut;
        uint256 n = ops.length > 64 ? 64 : ops.length;
        for (uint256 k; k < n; ++k) {
            uint256 op = ops[k];
            uint256 kind = op % 4;
            bytes32 role = roles[(op >> 8) % 4];
            if (kind <= 1) {
                // credit up to three roles
                IFeeEscrow.RoleCredit[] memory c = new IFeeEscrow.RoleCredit[](3);
                for (uint256 j; j < 3; ++j) {
                    c[j] = IFeeEscrow.RoleCredit(roles[(op >> (16 + 8 * j)) % 4], (op >> (48 + 40 * j)) % 1e12);
                }
                address from = address(uint160(uint256(keccak256(abi.encode(k, op)))));
                _credit(from, c);
            } else if (kind == 2) {
                address payee = settings.payeeOf(role);
                uint256 owed = escrow.poolRoleBalance(role);
                if (owed != 0 && payee == address(0)) {
                    vm.expectRevert(IV3Errors.ZeroAddress.selector);
                    escrow.claimPoolRole(role);
                    assertEq(escrow.poolRoleBalance(role), owed);
                } else {
                    uint256 before = asset.balanceOf(payee);
                    assertEq(escrow.claimPoolRole(role), owed);
                    if (owed != 0) assertEq(asset.balanceOf(payee) - before, owed, "paid the current payee");
                    assertEq(escrow.poolRoleBalance(role), 0);
                    paidOut += owed;
                }
            } else {
                // change the payee of a role (possibly to zero)
                address next = (op >> 200) % 5 == 0 ? address(0) : address(uint160(op >> 96));
                if (next == address(escrow)) next = address(0);
                if (role == PROTOCOL) {
                    vm.prank(dao);
                    registry.setProtocolFeeRecipient(next);
                } else if (role == ADMIN) {
                    settings.setAdminFeeRecipient(next);
                } else if (role == INSURER) {
                    settings.setInsurer(next);
                }
            }
            assertEq(_sumOfRoles(), asset.balanceOf(address(escrow)));
            assertEq(escrow.totalOwed(), asset.balanceOf(address(escrow)));
        }
    }

    /// A claim made after the payee changed pays the new payee, including what the previous one
    /// had not claimed.
    function testFuzz_claimAfterPayeeChangePaysTheNewPayee(uint96 a, uint96 b, address newPayee) public {
        vm.assume(newPayee != address(0) && newPayee != address(escrow) && newPayee != admin);
        _credit(creditor, _one(ADMIN, a));
        settings.setAdminFeeRecipient(newPayee);
        _credit(stranger, _one(ADMIN, b));
        uint256 before = asset.balanceOf(newPayee);
        assertEq(escrow.claimPoolRole(ADMIN), uint256(a) + b);
        assertEq(asset.balanceOf(newPayee) - before, uint256(a) + b);
        assertEq(asset.balanceOf(admin), 0);
        assertEq(asset.balanceOf(address(escrow)), 0);
    }
}
