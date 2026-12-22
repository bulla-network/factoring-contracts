// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {MockUSDC} from "contracts/mocks/MockUSDC.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolCore} from "contracts/pool/PoolCore.sol";
import {PoolSettings} from "contracts/pool/PoolSettings.sol";
import {TrancheVault} from "contracts/pool/TrancheVault.sol";
import {EmptyDemandBook} from "contracts/pool/EmptyDemandBook.sol";
import {PoolMockRegistry} from "./mocks/PoolMockRegistry.sol";
import {PoolMockFeeEscrow} from "./mocks/PoolMockFeeEscrow.sol";
import {PoolMockDepositPermissions} from "./mocks/PoolMockDepositPermissions.sol";
import {PoolMockIdleVault} from "./mocks/PoolMockIdleVault.sol";
import {PoolMockRateModel} from "./mocks/PoolMockRateModel.sol";
import {PoolMockCreditModule} from "./mocks/PoolMockCreditModule.sol";
import {PoolMockQueue} from "./mocks/PoolMockQueue.sol";

/// @notice Builds a single-tranche (Junior only) V3 pool the way the factory will: implementations,
///         EIP-1167 clones, then the initializers in dependency order. Everything outside
///         `contracts/pool/` is a mock behind its frozen interface.
abstract contract PoolTestSetup is Test {
    MockUSDC internal usdc;
    PoolMockRegistry internal registry;
    PoolMockFeeEscrow internal escrow;
    PoolMockDepositPermissions internal permissions;
    PoolMockIdleVault internal idleVaultImpl;
    PoolMockIdleVault internal idleVault;
    PoolMockRateModel internal rateModel;
    PoolMockQueue internal queue;

    PoolCore internal poolCoreImpl;
    PoolSettings internal settingsImpl;
    TrancheVault internal vaultImpl;
    EmptyDemandBook internal bookImpl;
    PoolMockCreditModule internal moduleImpl;

    PoolCore internal core;
    PoolSettings internal settings;
    TrancheVault internal vault;
    EmptyDemandBook internal book;
    PoolMockCreditModule internal module;

    address internal owner = makeAddr("owner");
    address internal dao = makeAddr("dao");
    address internal protocolFeeRecipient = makeAddr("protocolFeeRecipient");
    address internal adminFeeRecipient = makeAddr("adminFeeRecipient");
    address internal insurer = makeAddr("insurer");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    function _bounds() internal pure virtual returns (IPoolCore.ImmutableBounds memory) {
        return IPoolCore.ImmutableBounds({
            maxNoticePeriod: 90 days,
            // Not the 3-day floor, so a hard-coded 3 days would fail.
            changeDelay: 5 days,
            maxFeeBps: 1_000,
            minJuniorRatioFloor: 0,
            maxRiskTransferBps: 5_000,
            recoveryStartBps: 0,
            recoveryHalfLife: 0
        });
    }

    function _minJuniorRatioBps() internal pure virtual returns (uint16) {
        return 0;
    }

    /// @dev The pool's demand book: the empty one, unless a test puts a stand-in there.
    function _demandBook() internal view virtual returns (address) {
        return address(book);
    }

    /// @dev The Junior vault's reward hook: none, unless a test puts a stand-in there.
    function _rewardHook() internal view virtual returns (address) {
        return address(0);
    }

    function setUp() public virtual {
        usdc = new MockUSDC();
        registry = new PoolMockRegistry(dao, protocolFeeRecipient);
        permissions = new PoolMockDepositPermissions();
        rateModel = new PoolMockRateModel();
        queue = new PoolMockQueue();

        poolCoreImpl = new PoolCore();
        settingsImpl = new PoolSettings();
        vaultImpl = new TrancheVault();
        bookImpl = new EmptyDemandBook();
        moduleImpl = new PoolMockCreditModule();
        idleVaultImpl = new PoolMockIdleVault(usdc);

        core = PoolCore(Clones.clone(address(poolCoreImpl)));
        settings = PoolSettings(Clones.clone(address(settingsImpl)));
        vault = TrancheVault(Clones.clone(address(vaultImpl)));
        book = EmptyDemandBook(Clones.clone(address(bookImpl)));
        module = PoolMockCreditModule(Clones.clone(address(moduleImpl)));
        idleVault = PoolMockIdleVault(Clones.clone(address(idleVaultImpl)));
        escrow = new PoolMockFeeEscrow(address(core), address(usdc));

        registry.allowCreditModuleImplementation(address(moduleImpl), true);
        registry.allowIdleVaultImplementation(address(idleVaultImpl), true);

        module.initialize(address(core), address(usdc));
        idleVault.initialize(address(core));
        core.initialize(_coreParams());
        settings.initialize(
            PoolSettings.InitParams({
                poolCore: address(core),
                poolName: "V3 Pool",
                owner: owner,
                adminFeeRecipient: adminFeeRecipient,
                insurer: insurer,
                rateModel: address(rateModel),
                minJuniorRatioBps: _minJuniorRatioBps(),
                riskTransferBps: 0,
                idlePerformanceFeeBps: 0,
                cashBufferTarget: 0
            })
        );
        vault.initialize(
            TrancheVault.InitParams({
                poolCore: address(core),
                queue: address(queue),
                tranche: Tranche.JUNIOR,
                rewardHook: _rewardHook(),
                depositPermissions: address(permissions),
                name: "Junior Pool Share",
                symbol: "JPS"
            })
        );
        book.initialize(address(core));
        queue.initialize(address(core), address(vault));

        vm.label(address(core), "PoolCore");
        vm.label(address(settings), "PoolSettings");
        vm.label(address(vault), "JuniorVault");
        vm.label(address(book), "EmptyDemandBook");
        vm.label(address(module), "CreditModule");
        vm.label(address(queue), "Queue");
        vm.label(address(idleVault), "IdleVault");
    }

    function _coreParams() internal view returns (PoolCore.InitParams memory) {
        return PoolCore.InitParams({
            asset: address(usdc),
            juniorVault: address(vault),
            queue: address(queue),
            idleVault: address(idleVault),
            feeEscrow: address(escrow),
            settings: address(settings),
            demandBook: _demandBook(),
            registry: address(registry),
            creditModule: address(module),
            bounds: _bounds()
        });
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    function _deposit(address who, uint256 assets) internal returns (uint256 shares) {
        usdc.mint(who, assets);
        vm.startPrank(who);
        usdc.approve(address(vault), assets);
        shares = vault.deposit(assets, who);
        vm.stopPrank();
    }

    function _request(address who, uint256 shares) internal returns (uint256 requestId) {
        vm.prank(who);
        requestId = vault.requestRedeem(shares, who, who);
    }

    /// @dev Module closes `drawnClosed`, returns `principalReturned` and pays `interest`.
    function _repay(uint256 drawnClosed, uint256 principalReturned, uint256 interest) internal {
        // The module holds what it drew; mint the interest (and any shortfall) it pays in.
        uint256 need = principalReturned + interest;
        uint256 bal = usdc.balanceOf(address(module));
        if (bal < need) usdc.mint(address(module), need - bal);
        module.repay(drawnClosed, principalReturned, interest);
    }

    /// @dev How many of `logs` (from `vm.getRecordedLogs()`) PoolCore emitted with `topic0`.
    function _emittedByCore(Vm.Log[] memory logs, bytes32 topic0) internal view returns (uint256 n) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == address(core) && logs[i].topics[0] == topic0) ++n;
        }
    }

    /// @dev `cash + idle + D - S - J - C` (invariant SOL-1, SOL-2).
    function _surplus() internal view returns (int256) {
        return int256(usdc.balanceOf(address(core))) + int256(core.idleAssetsBooked()) + int256(core.drawnCapital())
            - int256(core.trancheCapital(Tranche.SENIOR)) - int256(core.trancheCapital(Tranche.JUNIOR))
            - int256(core.totalPendingClaims());
    }
}
