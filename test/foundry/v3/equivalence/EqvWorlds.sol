// SPDX-License-Identifier: BUSL-1.1
pragma solidity 0.8.30;

import {Vm} from "forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MockUSDC} from "contracts/mocks/MockUSDC.sol";
import {MockPermissions} from "contracts/mocks/MockPermissions.sol";
import {BullaClaimV2InvoiceProviderAdapterV2} from "contracts/BullaClaimV2InvoiceProviderAdapterV2.sol";
import {LockState} from "bulla-contracts-v2/src/interfaces/IBullaClaimV2.sol";
import {BullaFrendLendV2} from "bulla-contracts-v2/src/BullaFrendLendV2.sol";
import {BullaControllerRegistry} from "bulla-contracts-v2/src/BullaControllerRegistry.sol";
import {BullaClaimV2} from "bulla-contracts-v2/src/BullaClaimV2.sol";
import {BullaInvoice} from "bulla-contracts-v2/src/BullaInvoice.sol";
import {BullaApprovalRegistry} from "bulla-contracts-v2/src/BullaApprovalRegistry.sol";
import {CreateClaimParams, ClaimBinding} from "bulla-contracts-v2/src/types/Types.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {PoolFixture} from "test/foundry/helpers/PoolFixture.sol";
import {IRedemptionQueue} from "test/reference/v2_2/interfaces/IRedemptionQueue.sol";
import {V2Fixture} from "test/foundry/helpers/V2Fixture.sol";
import {V3Fixture} from "test/foundry/helpers/V3Fixture.sol";

/// @notice What both worlds of the dual run are built from: the same actors, the same pool parameters.
struct WorldConfig {
    address owner;
    address dao;
    address insurer;
    address underwriter;
    uint16 protocolFeeBps;
    uint16 adminFeeBps;
    uint16 targetYieldBps;
    uint16 insuranceFeeBps;
    uint16 impairmentGrossGainBps;
    uint16 recoveryProfitRatioBps;
    address[] actors;
    uint256 mintAmount;
}

/// @notice One world of the V2.2 / V3 dual run (DEV-3251, docs/v3/invariants.md group 8): its own asset token, its
///         own BullaClaim stack and one pool, deployed and driven through a `PoolFixture`, so the deployment code is
///         the fixture's. The harness owns one `V2World` and one `V3World` and applies every action to both with
///         the same arguments; the actors are the same addresses in both, so balances compare directly.
/// @dev Every action takes its caller explicitly and pranks it here, because the fixture's pool call is made from
///      this contract. Every call reverts as the pool reverted, so the harness can tell a rejected action.
abstract contract EqvWorld is PoolFixture {
    Vm internal constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    MockUSDC public token;
    MockPermissions public depositPerms;
    MockPermissions public redeemPerms;
    MockPermissions public factoringPerms;
    BullaClaimV2 public claims;
    BullaClaimV2InvoiceProviderAdapterV2 public adapter;

    address public owner;
    address public dao;
    address public insurer;
    address public underwriter;

    /// @notice What has left each fee balance by withdrawal or claim (EQV-7: balance plus withdrawn).
    uint256 public protocolFeesWithdrawn;
    uint256 public adminFeesWithdrawn;

    function init(WorldConfig memory c) external {
        owner = c.owner;
        dao = c.dao;
        insurer = c.insurer;
        underwriter = c.underwriter;

        token = new MockUSDC();
        depositPerms = new MockPermissions();
        redeemPerms = new MockPermissions();
        factoringPerms = new MockPermissions();
        BullaControllerRegistry controllers = new BullaControllerRegistry();
        BullaApprovalRegistry approvals = new BullaApprovalRegistry(address(controllers));
        claims = new BullaClaimV2(address(approvals), LockState.Unlocked, 0, address(new MockPermissions()));
        BullaFrendLendV2 frendLend = new BullaFrendLendV2(address(claims), address(this), 50, 0);
        BullaInvoice invoices = new BullaInvoice(address(claims), address(this), 50);
        adapter = new BullaClaimV2InvoiceProviderAdapterV2(address(claims), address(frendLend), address(invoices));
        approvals.setAuthorizedContract(address(claims), true);

        for (uint256 i = 0; i < c.actors.length; i++) {
            depositPerms.allow(c.actors[i]);
            redeemPerms.allow(c.actors[i]);
            factoringPerms.allow(c.actors[i]);
        }

        VM.prank(c.owner);
        _deployPool(
            PoolParams({
                asset: IERC20(address(token)),
                invoiceProviderAdapter: adapter,
                underwriter: c.underwriter,
                depositPermissions: depositPerms,
                redeemPermissions: redeemPerms,
                factoringPermissions: factoringPerms,
                bullaDao: c.dao,
                protocolFeeBps: c.protocolFeeBps,
                adminFeeBps: c.adminFeeBps,
                poolName: "EQV Pool",
                targetYieldBps: c.targetYieldBps,
                tokenName: "EQV Pool Token",
                tokenSymbol: "EQV",
                insurer: c.insurer,
                insuranceFeeBps: c.insuranceFeeBps,
                impairmentGrossGainBps: c.impairmentGrossGainBps,
                recoveryProfitRatioBps: c.recoveryProfitRatioBps
            })
        );
        claims.addToPaidCallbackWhitelist(_creditModuleAddress(), _paidCallbackSelector());

        for (uint256 i = 0; i < c.actors.length; i++) {
            address a = c.actors[i];
            token.mint(a, c.mintAmount);
            VM.prank(a);
            _approveAssetToPool(type(uint256).max);
            VM.prank(a);
            token.approve(address(claims), type(uint256).max);
        }
    }

    // ============ Actions ============

    function createInvoice(address creditor, address debtor, uint256 amount, uint256 dueBy, uint256 grace)
        external
        returns (uint256)
    {
        VM.prank(creditor);
        return claims.createClaim(
            CreateClaimParams({
                creditor: creditor,
                debtor: debtor,
                claimAmount: amount,
                description: "",
                token: address(token),
                binding: ClaimBinding.Unbound,
                dueBy: dueBy,
                impairmentGracePeriod: grace
            })
        );
    }

    function deposit(address caller, uint256 assets, address receiver) external returns (uint256 shares) {
        VM.prank(caller);
        shares = _deposit(assets, receiver);
    }

    /// @notice An exit (EQV-10): V2.2 `redeem(shares, receiver, owner)`; V3 `requestRedeem` and the claim of what
    ///         settled at once (the fixture's `_redeem`). Returns the assets paid now.
    function exit(address caller, uint256 shares, address receiver) external returns (uint256 assets) {
        VM.prank(caller);
        assets = _redeem(shares, receiver, caller);
    }

    function approveInvoice(uint256 id, uint16 rateBps, uint16 spreadBps, uint16 upfrontBps) external {
        VM.prank(underwriter);
        _approveInvoice(id, rateBps, spreadBps, upfrontBps, 0);
    }

    function fund(address factorer, uint256 id, uint16 upfrontBps, address receiver) external returns (uint256) {
        VM.prank(factorer);
        claims.approve(_creditModuleAddress(), id);
        VM.prank(factorer);
        return _fundInvoice(id, upfrontBps, receiver);
    }

    /// @notice The debtor pays on BullaClaim; a payment in full calls the pool back (`reconcileSingleInvoice`).
    function pay(address debtor, uint256 id, uint256 amount) external {
        VM.prank(debtor);
        claims.payClaim(id, amount);
    }

    function reconcile(address caller, uint256 id) external {
        VM.prank(caller);
        _reconcile(id);
    }

    function unfactor(address caller, uint256 id) external {
        VM.prank(caller);
        _unfactor(id);
    }

    function impair(uint256 id) external virtual;

    function transferShares(address from, address to, uint256 shares) external {
        VM.prank(from);
        bool ok = IERC20(_vaultAddress()).transfer(to, shares);
        require(ok, "EqvWorld: share transfer returned false");
    }

    /// @notice Pays what settled since the last action (V3); nothing to do on V2.2, whose queue pays on processing.
    function settle() external virtual {}

    /// @notice EQV-8 / EQV-9 condition: every settled claim, fee escrow balance, kickback balance and V2.2 fee and
    ///         insurance balance withdrawn.
    function checkpoint(address[] calldata actors) external virtual;

    // ============ Views ============

    function shareBalance(address who) external view virtual returns (uint256);

    function freeShares(address who) external view returns (uint256) {
        return IERC20(_vaultAddress()).balanceOf(who);
    }

    function totalShares() external view returns (uint256) {
        return _shareToken().totalSupply();
    }

    function capitalAccount() external view returns (uint256) {
        return _capitalAccount();
    }

    function drawn() external view virtual returns (uint256);

    function accrued() external view returns (uint256) {
        return _accruedProfits();
    }

    function liquidity() external view returns (uint256) {
        return _totalAssets();
    }

    function previewDeposit(uint256 assets) external view returns (uint256) {
        return _previewDeposit(assets);
    }

    function convertToShares(uint256 assets) external view returns (uint256) {
        return _convertToShares(assets);
    }

    function convertToAssets(uint256 shares) external view returns (uint256) {
        return _convertToAssets(shares);
    }

    /// @notice V2.2 `previewRedeem`, V3 `quoteRedeem` (the fixture maps it).
    function previewRedeem(uint256 shares) external view returns (uint256) {
        return _previewRedeem(shares);
    }

    function protocolFeeTotal() external view returns (uint256) {
        return _protocolFeeBalance() + protocolFeesWithdrawn;
    }

    function adminFeeTotal() external view returns (uint256) {
        return _adminFeeBalance() + adminFeesWithdrawn;
    }

    function protocolFeeBalance() external view returns (uint256) {
        return _protocolFeeBalance();
    }

    function adminFeeBalance() external view returns (uint256) {
        return _adminFeeBalance();
    }

    function balanceOf(address who) external view returns (uint256) {
        return token.balanceOf(who);
    }

    /// @notice EQV-9: the V2.2 pool's asset balance; PoolCore's plus the invoice module's.
    function poolHoldings() external view virtual returns (uint256);

    function activeInvoiceCount() external view returns (uint256) {
        return _getActiveInvoicesCount();
    }

    function isActive(uint256 id) external view returns (bool) {
        uint256[] memory ids = _getActiveInvoices();
        for (uint256 i = 0; i < ids.length; i++) {
            if (ids[i] == id) return true;
        }
        return false;
    }

    /// @notice What a settlement pass could pay now, in shares (V2.2 `maxRedeem()`, the V3 lens).
    function maxRedeemNow() external view returns (uint256) {
        return _maxRedeem();
    }

    function queueEmpty() external view returns (bool) {
        return _isRedemptionQueueEmpty();
    }

    function creditModule() external view returns (address) {
        return _creditModuleAddress();
    }

    function vault() external view returns (address) {
        return _vaultAddress();
    }

    /// @notice V2.2 `previewImpair` / the V3 lens: admin fee owed and the gross LP credit it is charged against.
    function impairFigures(uint256 id) external view returns (uint256 adminFeeOwed, uint256 grossLpCredit) {
        (, uint256 grossGain, uint256 adminOwed,,,) = _previewImpair(id);
        (,,,,,, uint256 gross, uint256 net,,, uint256 packed,,,) = _approvedInvoices(id);
        // protocol fee and premium are packed (128 bits each) and left for their owners at funding
        uint256 fees = (packed >> 128) + (packed & type(uint128).max);
        adminFeeOwed = adminOwed;
        grossLpCredit = grossGain + gross - net - fees;
    }

    function targetFees(uint256 id, uint16 upfrontBps) external returns (uint256 gross, uint256 net) {
        (gross,,,,,, net) = _calculateTargetFees(id, upfrontBps);
    }
}

/// @notice The V2.2 world: the frozen reference pool through `V2Fixture`.
contract V2World is EqvWorld, V2Fixture {
    function impair(uint256 id) external override {
        VM.prank(insurer);
        _impairInvoice(id);
    }

    function checkpoint(address[] calldata) external override {
        uint256 p = bullaFactoring.protocolFeeBalance();
        if (p != 0) {
            VM.prank(dao);
            bullaFactoring.withdrawProtocolFees();
            protocolFeesWithdrawn += p;
        }
        uint256 a = bullaFactoring.adminFeeBalance();
        if (a != 0) {
            VM.prank(owner);
            bullaFactoring.withdrawAdminFeesAndSpreadGains();
            adminFeesWithdrawn += a;
        }
        if (bullaFactoring.insuranceBalance() != 0) {
            VM.prank(insurer);
            bullaFactoring.withdrawInsuranceBalance();
        }
    }

    function shareBalance(address who) external view override returns (uint256) {
        return bullaFactoring.balanceOf(who);
    }

    /// @notice The next queued exit of the V2.2 queue: owner, receiver, shares, assets.
    function queueHead() external view returns (address, address, uint256, uint256) {
        IRedemptionQueue.QueuedRedemption memory r = IRedemptionQueue(_redemptionQueue()).getNextRedemption();
        return (r.owner, r.receiver, r.shares, r.assets);
    }

    /// @dev `calculateCapitalAccount() - totalAssets()` is `capitalAtRiskPlusWithheldFees` exactly (it is private).
    function drawn() external view override returns (uint256) {
        return bullaFactoring.calculateCapitalAccount() - bullaFactoring.totalAssets();
    }

    function poolHoldings() external view override returns (uint256) {
        return token.balanceOf(address(bullaFactoring));
    }
}

/// @notice The V3 world: real V3 contracts, wired exactly as `V3Fixture` wires them.
contract V3World is EqvWorld, V3Fixture {
    /// @dev The insurer's payout comes whole from its wallet (no escrow pre-claim): the module call itself.
    ///      Its premiums are claimed at checkpoints.
    function impair(uint256 id) external override {
        VM.prank(insurer);
        v3Module.impairInvoice(id);
    }

    function settle() external override {
        _claimSettledExits();
    }

    function checkpoint(address[] calldata actors) external override {
        _claimSettledExits();
        protocolFeesWithdrawn += v3Escrow.claimPoolRole(Payees.PROTOCOL_FEE);
        adminFeesWithdrawn += v3Escrow.claimPoolRole(Payees.ADMIN_FEE);
        v3Escrow.claimPoolRole(Payees.INSURER);
        for (uint256 i = 0; i < actors.length; i++) {
            v3Module.withdrawKickbacks(actors[i]);
        }
    }

    /// @dev EQV-1: the shares the vault holds for the investor's requests count as the investor's.
    function shareBalance(address who) external view override returns (uint256) {
        return v3Vault.balanceOf(who) + v3Vault.escrowedShares(who);
    }

    function drawn() external view override returns (uint256) {
        return v3Core.drawnCapital();
    }

    function poolHoldings() external view override returns (uint256) {
        return token.balanceOf(address(v3Core)) + token.balanceOf(address(v3Module));
    }

    function escrowBalance() external view returns (uint256) {
        return token.balanceOf(address(v3Escrow));
    }

    function kickbacksOwed() external view returns (uint256) {
        return v3Module.totalKickbacksOwed();
    }

    function pendingClaims() external view returns (uint256) {
        return v3Core.totalPendingClaims();
    }

    function adminFeeShortfall(uint256 id) external view returns (uint256) {
        return v3Module.adminFeeShortfall(id);
    }
}
