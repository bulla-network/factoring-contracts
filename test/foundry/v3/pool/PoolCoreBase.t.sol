// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {Vm} from "forge-std/Vm.sol";
import {IIdleVault} from "contracts/interfaces/IIdleVault.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolCoreBase} from "contracts/pool/PoolCoreBase.sol";
import {PoolTestSetup} from "./PoolTestSetup.sol";
import {PoolMockIdleVault} from "./mocks/PoolMockIdleVault.sol";

/// @notice The lock, the EIP-1167 clone check and the split of a tranche fee between the protocol
///         and the pool admin, all in `PoolCoreBase`.
contract PoolCoreBaseTest is PoolTestSetup {
    bytes internal constant CLONE_PREFIX = hex"363d3d373d3d3d363d73";
    bytes internal constant CLONE_SUFFIX = hex"5af43d82803e903d91602b57fd5bf3";

    // ------------------------------------------------------------------
    // Lock
    // ------------------------------------------------------------------

    // The fee escrow cannot start another pool call from inside a fee credit.
    function test_lock_refusesAPoolCallDuringAFeeCredit() public {
        vm.prank(owner);
        vault.setFees(100, 0);
        escrow.callOnCredit(address(core), abi.encodeCall(IPoolCore.processRedemptions, (1)));
        usdc.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdc.approve(address(vault), 1_000e6);

        vm.expectRevert(PoolCoreBase.ReentrancyGuardReentrantCall.selector);
        vault.deposit(1_000e6, alice);
    }

    // ------------------------------------------------------------------
    // Clone check
    // ------------------------------------------------------------------

    /// @dev An account with `code` that answers `poolCore()` and `asset()` like a good idle vault,
    ///      so that only the clone check can refuse it.
    function _accountWithCode(string memory name, bytes memory code) internal returns (address account) {
        account = makeAddr(name);
        vm.etch(account, code);
        vm.mockCall(account, abi.encodeWithSelector(IIdleVault.poolCore.selector), abi.encode(address(core)));
        vm.mockCall(account, abi.encodeWithSelector(IERC4626.asset.selector), abi.encode(address(usdc)));
    }

    function _expectRefused(address vault_) internal {
        vm.expectRevert(abi.encodeWithSelector(IPoolCore.NotAllowlisted.selector, vault_));
        vm.prank(owner);
        core.setIdleVault(vault_);
    }

    function test_setIdleVault_acceptsACloneOfAnAllowedImplementation() public {
        PoolMockIdleVault newIdle = PoolMockIdleVault(Clones.clone(address(idleVaultImpl)));
        newIdle.initialize(address(core));

        vm.expectEmit(address(core));
        emit IPoolCore.IdleVaultChanged(address(idleVault), address(newIdle));
        vm.prank(owner);
        core.setIdleVault(address(newIdle));

        assertEq(core.getTopology().idleVault, address(newIdle));
    }

    function test_setIdleVault_refusesCloneCodeWithOneMoreByte() public {
        bytes memory code = bytes.concat(CLONE_PREFIX, bytes20(address(idleVaultImpl)), CLONE_SUFFIX, hex"00");
        _expectRefused(_accountWithCode("46 bytes", code));
    }

    function test_setIdleVault_refusesAWrongFirstByte() public {
        bytes memory code = bytes.concat(hex"373d3d373d3d3d363d73", bytes20(address(idleVaultImpl)), CLONE_SUFFIX);
        _expectRefused(_accountWithCode("wrong prefix", code));
    }

    function test_setIdleVault_refusesAWrongLastByte() public {
        bytes memory code =
            bytes.concat(CLONE_PREFIX, bytes20(address(idleVaultImpl)), hex"5af43d82803e903d91602b57fd5b00");
        _expectRefused(_accountWithCode("wrong suffix", code));
    }

    // ------------------------------------------------------------------
    // Tranche fees
    // ------------------------------------------------------------------

    function _depositExpectingFee(uint256 fee, uint256 protocolPart) internal returns (uint256 shares) {
        usdc.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdc.approve(address(vault), 1_000e6);
        vm.expectEmit(address(core));
        emit IPoolCore.TrancheFeeCharged(Tranche.JUNIOR, false, fee, protocolPart);
        shares = vault.deposit(1_000e6, alice);
        vm.stopPrank();
    }

    // 1% of 1,000 is 10, of which 33.33% is 3.333 for the protocol.
    function test_entryFee_isSplitBetweenTheProtocolAndTheAdmin() public {
        vm.prank(owner);
        vault.setFees(100, 0);
        registry.setShares(3_333, 0);

        assertEq(_depositExpectingFee(10e6, 3_333_000), 990e6);

        assertEq(escrow.poolRoleBalance(Payees.PROTOCOL_FEE), 3_333_000);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), 6_667_000);
        assertEq(usdc.allowance(address(core), address(escrow)), 0);
    }

    function test_entryFee_protocolShareAbove100PercentIsAppliedAs100Percent() public {
        vm.prank(owner);
        vault.setFees(100, 0);
        registry.setShares(20_000, 0);

        _depositExpectingFee(10e6, 10e6);

        assertEq(escrow.poolRoleBalance(Payees.PROTOCOL_FEE), 10e6);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), 0);
    }

    // 0.5% of 200 is 1, of which 20% is 0.2 for the protocol.
    function test_exitFee_isSplitBetweenTheProtocolAndTheAdmin() public {
        vm.prank(owner);
        vault.setFees(0, 50);
        registry.setShares(2_000, 0);
        _deposit(alice, 1_000e6);

        vm.expectEmit(address(core));
        emit IPoolCore.TrancheFeeCharged(Tranche.JUNIOR, true, 1e6, 200_000);
        uint256 id = _request(alice, 200e6);

        assertEq(core.pendingClaims(id), 199e6);
        assertEq(escrow.poolRoleBalance(Payees.PROTOCOL_FEE), 200_000);
        assertEq(escrow.poolRoleBalance(Payees.ADMIN_FEE), 800_000);
        assertEq(usdc.allowance(address(core), address(escrow)), 0);
    }

    function test_noFee_emitsNoTrancheFeeCharged() public {
        vm.recordLogs();
        _deposit(alice, 1_000e6);
        uint256 id = _request(alice, 200e6);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(_emittedByCore(logs, IPoolCore.TrancheFeeCharged.selector), 0);
        assertEq(core.pendingClaims(id), 200e6);
        assertEq(escrow.totalOwed(), 0);
    }
}
