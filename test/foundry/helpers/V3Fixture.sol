// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {Vm, VmSafe} from "forge-std/Vm.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IInvoiceProviderAdapterV2} from "contracts/interfaces/IInvoiceProviderAdapter.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {IInvoiceFactoringModule} from "contracts/interfaces/IInvoiceFactoringModule.sol";
import {IPoolCore} from "contracts/interfaces/IPoolCore.sol";
import {ITrancheVault, VaultComplianceGate} from "contracts/interfaces/ITrancheVault.sol";
import {ComplianceReasons} from "contracts/interfaces/IDepositPermissions.sol";
import {IV3Errors, PoolRoles} from "contracts/interfaces/IV3Errors.sol";
import {IRedemptionQueue} from "contracts/interfaces/IRedemptionQueue.sol";
import {IFeeEscrow, Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {ProtocolLimits} from "contracts/interfaces/IProtocolRegistry.sol";
import {Tranche} from "contracts/interfaces/V3Types.sol";
import {Permissions} from "contracts/Permissions.sol";
import {PoolCore} from "contracts/pool/PoolCore.sol";
import {PoolSettings} from "contracts/pool/PoolSettings.sol";
import {TrancheVault} from "contracts/pool/TrancheVault.sol";
import {EmptyDemandBook} from "contracts/pool/EmptyDemandBook.sol";
import {NoticeFifoQueue} from "contracts/NoticeFifoQueue.sol";
import {InvoiceFactoringModule} from "contracts/InvoiceFactoringModule.sol";
import {StoredApprovalsUnderwriter, UnderwriterRoles} from "contracts/underwriters/StoredApprovalsUnderwriter.sol";
import {FeeEscrow} from "contracts/FeeEscrow.sol";
import {ProtocolRegistry} from "contracts/ProtocolRegistry.sol";
import {CashIdleVault} from "contracts/CashIdleVault.sol";
import {PermissionsDepositAdapter} from "contracts/PermissionsDepositAdapter.sol";
import {FactoringLens} from "contracts/lens/FactoringLens.sol";
import {TestRateModel} from "test/foundry/v3/helpers/TestRateModel.sol";
import {V3InvoiceAdapterBridge} from "./V3InvoiceAdapterBridge.sol";
import {PoolFixture} from "./PoolFixture.sol";
import {PoolTypes} from "./PoolTypes.sol";
import {FeeCalculations} from "contracts/libraries/FeeCalculations.sol";

/// @notice `PoolFixture` on a real V3 pool in the V2-equivalence configuration
///         (docs/v3/invariants.md, group 8): PoolCore, PoolSettings, the Junior TrancheVault,
///         NoticeFifoQueue at zero notice, InvoiceFactoringModule, StoredApprovalsUnderwriter,
///         FeeEscrow, ProtocolRegistry, a CashIdleVault that never receives anything
///         (`cashBufferTarget` the maximum), PermissionsDepositAdapter, EmptyDemandBook, the test
///         rate model and FactoringLens. Every contract is the real one, deployed as the
///         factory will: implementations, EIP-1167 clones, initializers, PoolCore first.
/// @dev How the V2.2 calls map:
///      - The vault, the share token and the deposit target are the Junior TrancheVault; the
///        credit module (invoice NFTs, paid callback, unfactoring) is the invoice module; the
///        custodian is PoolCore.
///      - Approvals go to the stored-approvals underwriter. The rate a V2.2 approval carried is
///        kept here and given to the test rate model for that invoice's draw before each
///        funding (and each fee preview). Group 8 condition 1: before each funding the registry's
///        `protocolFeeAprBps` is set to the rate that turns the pool's flat V2.2 `protocolFeeBps`
///        into an annual rate over the first invoice's time to its due date, rounded to the
///        nearest bps and capped at `ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS`. Both are written
///        with `vm.store`, because a test's `vm.prank`, `vm.expectRevert` and `vm.expectEmit`
///        apply to the next call, which must be the pool call.
///      - A V2.2 one-call exit (`_redeem`, `_withdraw`) is `requestRedeem` followed by the claim
///        of what settled at once (EQV-10). The part that did not settle stays queued; every later
///        fixture call that can settle it claims it for the V2.2 receiver, as the V2.2 queue
///        paid it on processing.
///      - Fees: the fee balances are the escrow's role balances (EQV-7) and a withdrawal is the
///        escrow's `claimPoolRole`, which pays the payee whoever calls. `adminFeeRecipient` is
///        the owner and the registry's `protocolFeeRecipient` the DAO.
///      - Figures V3 does not keep are rebuilt from what it keeps: `paidInvoicesGain` is Junior
///        capital less the deposits, plus what left by settled exits and the losses booked at
///        impairment, all counted by this fixture.
///      - V2.2 settings with no V3 home (`targetYieldBps`, `gracePeriodDays`, redeem permissions)
///        are kept here and change nothing in the pool; `setRedemptionQueue` reverts.
abstract contract V3Fixture is PoolFixture {
    using Math for uint256;

    Vm private constant _cheats = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    PoolCore internal v3Core;
    PoolSettings internal v3Settings;
    TrancheVault internal v3Vault;
    NoticeFifoQueue internal v3Queue;
    InvoiceFactoringModule internal v3Module;
    StoredApprovalsUnderwriter internal v3Underwriter;
    FeeEscrow internal v3Escrow;
    ProtocolRegistry internal v3Registry;
    CashIdleVault internal v3IdleVault;
    EmptyDemandBook internal v3DemandBook;
    TestRateModel internal v3RateModel;
    FactoringLens internal v3Lens;
    V3InvoiceAdapterBridge internal v3Adapter;

    IERC20 private _v3Asset;
    IInvoiceProviderAdapterV2 private _v3V2Adapter;
    Permissions private _v3RedeemPermissions;
    uint16 private _v3ProtocolFeeBps;
    uint16 private _v3TargetYieldBps;
    uint256 private _v3GracePeriodDays;

    // Per invoice: the rate of its V2.2 approval, and the value and due date its draw is priced on.
    mapping(uint256 => uint16) private _v3Rate;
    mapping(uint256 => bool) private _v3RateSet;
    mapping(uint256 => uint256) private _v3Value;
    mapping(uint256 => uint256) private _v3Due;

    // Accounting this fixture keeps for the V2.2 figures V3 does not store.
    uint256 private _v3DepositsIn;
    uint256 private _v3Claimed;
    uint256 private _v3Losses;
    mapping(uint256 => bool) private _v3LossCounted;

    // Exits requested through `_redeem` / `_withdraw` that may still settle, with their V2.2 receiver.
    uint256[] private _v3OpenRequests;
    mapping(uint256 => address) private _v3RequestReceiver;

    uint64 private constant MAX_NOTICE_PERIOD = 90 days;
    uint64 private constant MAX_UNLOCK_HORIZON = 365 days;
    uint256 private constant RATE_MODEL_RATE_FOR_SLOT = 1;
    uint256 private constant REGISTRY_FEE_SLOT = 0;
    uint256 private constant VAULT_BALANCES_SLOT = 0;
    uint256 private constant VAULT_TOTAL_SUPPLY_SLOT = 2;
    uint256 private constant CORE_TRANCHE_CAPITAL_SLOT = 10;
    uint256 private constant SETTINGS_INSURER_SLOT = 3;
    uint256 private constant ESCROW_ROLE_BALANCE_SLOT = 3;
    uint256 private constant MODULE_IMPAIRMENT_INFO_SLOT = 15;

    // ============ Where V3 differs from V2.2 on purpose: the V3 side ============
    // `PoolFixture` states each difference. None of the `_expect...` functions makes an external call.

    /// @dev V3 skips a V2.2-only test and reports why. With the environment variable `V3_RUN_V2_ONLY=true` the test
    ///      runs instead: `make test_v3_check` uses it to find a marker on a test that V3 passes.
    modifier v2Only(V2Only reason) override {
        if (!_cheats.envOr("V3_RUN_V2_ONLY", false)) _cheats.skip(true, _v2OnlyReason(reason));
        _;
    }

    /// @dev The agreement version in `ComplianceRejected` is 0: the adapter exposes no `poolDocumentVersion`.
    function _expectComplianceRejected(address account, uint8 gate) private {
        _cheats.expectRevert(
            abi.encodeWithSelector(
                ITrancheVault.ComplianceRejected.selector, account, gate, ComplianceReasons.UNSPECIFIED, uint256(0)
            )
        );
    }

    function _expectRevertUnauthorizedDeposit(address, address receiver) internal virtual override {
        _expectComplianceRejected(receiver, VaultComplianceGate.DEPOSIT);
    }

    function _expectRevertUnauthorizedSender(address account) internal virtual override {
        _expectComplianceRejected(account, VaultComplianceGate.TRANSFER_FROM);
    }

    function _expectRevertUnauthorizedRecipient(address account) internal virtual override {
        _expectComplianceRejected(account, VaultComplianceGate.TRANSFER_TO);
    }

    function _expectRevertNotUnderwriter(address caller) internal virtual override {
        _cheats.expectRevert(
            abi.encodeWithSelector(IV3Errors.Unauthorized.selector, caller, UnderwriterRoles.UNDERWRITER)
        );
    }

    function _expectRevertNotOwner(address caller) internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, caller, PoolRoles.OWNER));
    }

    function _expectRevertNotBullaDao(address caller) internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(IV3Errors.Unauthorized.selector, caller, PoolRoles.BULLA_DAO));
    }

    function _expectRevertInsufficientFunds(uint256 available, uint256 required) internal virtual override {
        _cheats.expectRevert(
            abi.encodeWithSelector(IPoolCore.InsufficientLiquidity.selector, required, available, uint256(0))
        );
    }

    function _expectRevertZeroUnderwriter() internal virtual override {
        _cheats.expectRevert(abi.encodeWithSelector(IV3Errors.ZeroAddress.selector));
    }

    /// @dev Nothing to expect: the claim pays 0 and returns.
    function _expectRevertNoFeesToWithdraw() internal virtual override {}

    /// @dev Nothing to expect: the call returns without effect.
    function _expectRevertReconcileOfClosedInvoice() internal virtual override {}

    function _expectEmitInvoiceApproved(
        uint256 invoiceId,
        uint256 validUntil,
        PoolTypes.FeeParams memory feeParams,
        uint256 initialInvoiceValue
    ) internal virtual override {
        _cheats.expectEmit(true, true, true, true, address(v3Underwriter));
        emit StoredApprovalsUnderwriter.InvoiceApproved(
            invoiceId, validUntil, feeParams.upfrontBps, feeParams.spreadBps, initialInvoiceValue
        );
    }

    function _expectEmitProtocolFeesWithdrawn(address recipient, uint256 amount) internal virtual override {
        _cheats.expectEmit(true, true, true, true, address(v3Escrow));
        emit IFeeEscrow.PoolRoleClaimed(Payees.PROTOCOL_FEE, recipient, amount);
    }

    function _expectEmitBullaDaoAddressChanged(address, address newAddress) internal virtual override {
        _cheats.expectEmit(true, true, true, true, address(v3Registry));
        emit ProtocolRegistry.ProtocolFeeRecipientSet(newAddress);
    }

    function _expectEmitProtocolFeeBpsChanged(uint16, uint16 newBps) internal virtual override {
        _cheats.expectEmit(true, true, true, true, address(v3Registry));
        emit ProtocolRegistry.ProtocolFeeAprSet(newBps);
    }

    /// @dev The adapter is the next contract this test contract creates, in `_setDepositPermissions`.
    function _expectEmitDepositPermissionsChanged(address) internal virtual override {
        address adapter = _cheats.computeCreateAddress(address(this), _cheats.getNonce(address(this)));
        _cheats.expectEmit(true, true, true, true, address(v3Vault));
        emit ITrancheVault.DepositPermissionsChanged(adapter);
    }

    // ============ Callers ============

    /// @dev The caller a test set for the next pool call (`vm.prank` / `vm.startPrank`), or this
    ///      contract. A single-call prank is taken off, so the fixture can make several calls and
    ///      give each the caller it needs.
    function _takeCaller() private returns (address sender, VmSafe.CallerMode mode) {
        (mode, sender,) = _cheats.readCallers();
        if (mode == VmSafe.CallerMode.Prank || mode == VmSafe.CallerMode.RecurrentPrank) {
            _cheats.stopPrank();
        } else {
            sender = address(this);
        }
    }

    /// @dev Puts back a `vm.startPrank` taken off by `_takeCaller`.
    function _restoreCaller(address sender, VmSafe.CallerMode mode) private {
        if (mode == VmSafe.CallerMode.RecurrentPrank) _cheats.startPrank(sender);
    }

    /// @dev Makes `who` the caller of the next call, unless it is this contract.
    function _callAs(address who) private {
        if (who != address(this)) _cheats.prank(who);
    }

    // ============ Deployment and addresses ============

    function _deployPool(PoolParams memory params) internal virtual override {
        (address deployer, VmSafe.CallerMode mode) = _takeCaller();
        _v3Asset = params.asset;
        _v3V2Adapter = params.invoiceProviderAdapter;
        _v3RedeemPermissions = params.redeemPermissions;
        _v3ProtocolFeeBps = params.protocolFeeBps;
        _v3TargetYieldBps = params.targetYieldBps;
        _v3GracePeriodDays = 0;
        delete _v3OpenRequests;
        _v3DepositsIn = 0;
        _v3Claimed = 0;
        _v3Losses = 0;

        v3Registry = new ProtocolRegistry(params.bullaDao, params.bullaDao, 0, 0, 0);
        v3RateModel = new TestRateModel(params.targetYieldBps);
        v3Adapter = new V3InvoiceAdapterBridge(params.invoiceProviderAdapter);
        if (address(v3Lens) == address(0)) v3Lens = new FactoringLens();

        PoolCore coreImpl = new PoolCore();
        PoolSettings settingsImpl = new PoolSettings();
        TrancheVault vaultImpl = new TrancheVault();
        EmptyDemandBook bookImpl = new EmptyDemandBook();
        NoticeFifoQueue queueImpl = new NoticeFifoQueue();
        InvoiceFactoringModule moduleImpl = new InvoiceFactoringModule();
        FeeEscrow escrowImpl = new FeeEscrow();
        CashIdleVault idleImpl = new CashIdleVault(params.asset);

        v3Core = PoolCore(Clones.clone(address(coreImpl)));
        v3Settings = PoolSettings(Clones.clone(address(settingsImpl)));
        v3Vault = TrancheVault(Clones.clone(address(vaultImpl)));
        v3DemandBook = EmptyDemandBook(Clones.clone(address(bookImpl)));
        v3Queue = NoticeFifoQueue(Clones.clone(address(queueImpl)));
        v3Module = InvoiceFactoringModule(Clones.clone(address(moduleImpl)));
        v3Escrow = FeeEscrow(Clones.clone(address(escrowImpl)));
        v3IdleVault = CashIdleVault(Clones.clone(address(idleImpl)));

        _callAs(params.bullaDao);
        v3Registry.setCreditModuleImplementationAllowed(address(moduleImpl), true);
        _callAs(params.bullaDao);
        v3Registry.setIdleVaultImplementationAllowed(address(idleImpl), true);

        v3IdleVault.initialize(address(v3Core));
        v3Escrow.initialize(address(v3Core), address(params.asset));
        v3Core.initialize(
            PoolCore.InitParams({
                asset: address(params.asset),
                juniorVault: address(v3Vault),
                queue: address(v3Queue),
                idleVault: address(v3IdleVault),
                feeEscrow: address(v3Escrow),
                settings: address(v3Settings),
                demandBook: address(v3DemandBook),
                registry: address(v3Registry),
                creditModule: address(v3Module),
                bounds: IPoolCore.ImmutableBounds({
                    maxNoticePeriod: MAX_NOTICE_PERIOD,
                    changeDelay: ProtocolLimits.MIN_CHANGE_DELAY,
                    maxFeeBps: 1_000,
                    minJuniorRatioFloor: 0,
                    maxRiskTransferBps: 0,
                    recoveryStartBps: 0,
                    recoveryHalfLife: 0
                })
            })
        );
        v3Settings.initialize(
            PoolSettings.InitParams({
                poolCore: address(v3Core),
                poolName: params.poolName,
                owner: deployer,
                adminFeeRecipient: deployer,
                insurer: params.insurer,
                rateModel: address(v3RateModel),
                minJuniorRatioBps: 0,
                riskTransferBps: 0,
                idlePerformanceFeeBps: 0,
                cashBufferTarget: type(uint256).max
            })
        );
        v3Vault.initialize(
            TrancheVault.InitParams({
                poolCore: address(v3Core),
                queue: address(v3Queue),
                tranche: Tranche.JUNIOR,
                rewardHook: address(0),
                depositPermissions: address(new PermissionsDepositAdapter(params.depositPermissions)),
                name: params.tokenName,
                symbol: params.tokenSymbol
            })
        );
        v3DemandBook.initialize(address(v3Core));
        v3Queue.initialize(address(v3Core), MAX_NOTICE_PERIOD, MAX_UNLOCK_HORIZON, 0);
        v3Underwriter = new StoredApprovalsUnderwriter(
            address(v3Module), params.underwriter, address(params.factoringPermissions)
        );
        v3Module.initialize(
            address(v3Core),
            IInvoiceProviderAdapterV3(address(v3Adapter)),
            address(v3Underwriter),
            0,
            type(uint16).max,
            params.adminFeeBps,
            params.insuranceFeeBps,
            params.impairmentGrossGainBps,
            params.recoveryProfitRatioBps
        );
        _restoreCaller(deployer, mode);
    }

    function _paidCallbackSelector() internal pure virtual override returns (bytes4) {
        return InvoiceFactoringModule.reconcileSingleInvoice.selector;
    }

    function _vaultAddress() internal view virtual override returns (address) {
        return address(v3Vault);
    }

    function _creditModuleAddress() internal view virtual override returns (address) {
        return address(v3Module);
    }

    function _custodyAddress() internal view virtual override returns (address) {
        return address(v3Core);
    }

    function _shareToken() internal view virtual override returns (IERC20Metadata) {
        return IERC20Metadata(address(v3Vault));
    }

    /// @dev PoolCore, the invoice module, the fee escrow and the idle vault (EQV-9: once the
    ///      escrow and the kickbacks are paid out, PoolCore plus the module).
    /// @dev Group 8, condition 3: V2.2 pays a kickback when the invoice is paid, V3 books it on
    ///      the module, and pool balances are compared once every kickback is withdrawn (EQV-9).
    ///      The kickbacks the module still owes are therefore not counted as the pool's.
    function _poolAssetBalance() internal view virtual override returns (uint256) {
        return _v3Asset.balanceOf(address(v3Core)) + _v3Asset.balanceOf(address(v3Module))
            + _v3Asset.balanceOf(address(v3Escrow)) + _v3Asset.balanceOf(address(v3IdleVault))
            - v3Module.totalKickbacksOwed();
    }

    /// @dev Two allowances: the vault pulls deposits, the invoice module pulls unfactoring
    ///      payments and the insurer's payout.
    function _approveAssetToPool(uint256 amount) internal virtual override returns (bool) {
        (address caller, VmSafe.CallerMode mode) = _takeCaller();
        _callAs(caller);
        bool ok = _v3Asset.approve(address(v3Vault), amount);
        _callAs(caller);
        ok = _v3Asset.approve(address(v3Module), amount) && ok;
        _restoreCaller(caller, mode);
        return ok;
    }

    // ============ Vault: deposits and redemptions ============

    function _deposit(uint256 assets, address receiver) internal virtual override returns (uint256 shares) {
        shares = v3Vault.deposit(assets, receiver);
        if (shares != 0) _v3DepositsIn += assets;
        _claimSettledExits();
    }

    /// @dev V3 has no `mint` (`ITrancheVault`): the vault reverts `FunctionNotSupported`.
    function _mintShares(uint256 shares, address receiver) internal virtual override returns (uint256) {
        return v3Vault.mint(shares, receiver);
    }

    /// @dev V2.2 `redeem`: shares capped at the owner's balance; as many as the liquidity pays
    ///      are redeemed now, the rest waits in the queue. V3: one request for the capped shares,
    ///      then the claim of what settled at once.
    function _redeem(uint256 shares, address receiver, address owner) internal virtual override returns (uint256 assets) {
        uint256 capped = Math.min(shares, _balanceOfShares(owner));
        if (capped == 0) return 0;
        assets = _requestAndClaim(capped, receiver, owner);
    }

    /// @dev V2.2 `withdraw`: assets capped at the value of the owner's shares; converted to shares
    ///      rounding up (V2.2 `previewWithdraw`), then as `_redeem`. Returns the shares redeemed now.
    function _withdraw(uint256 assets, address receiver, address owner) internal virtual override returns (uint256 shares) {
        uint256 supply = uint256(_cheats.load(address(v3Vault), bytes32(VAULT_TOTAL_SUPPLY_SLOT)));
        uint256 capital = uint256(_cheats.load(address(v3Core), bytes32(CORE_TRANCHE_CAPITAL_SLOT + uint256(Tranche.JUNIOR))));
        uint256 balance = _balanceOfShares(owner);
        uint256 maxAssets = supply == 0 ? balance : balance.mulDiv(capital, supply);
        uint256 capped = Math.min(assets, maxAssets);
        if (capped == 0) return 0;
        uint256 toBurn = supply == 0 ? capped : capped.mulDiv(supply, capital, Math.Rounding.Ceil);
        toBurn = Math.min(toBurn, balance);
        uint256 supplyBefore = supply;
        _requestAndClaim(toBurn, receiver, owner);
        uint256 supplyAfter = uint256(_cheats.load(address(v3Vault), bytes32(VAULT_TOTAL_SUPPLY_SLOT)));
        shares = supplyBefore - supplyAfter;
    }

    /// @dev Share balance read from storage: a call would take the test's prank and expectRevert.
    function _balanceOfShares(address owner) private view returns (uint256) {
        return uint256(_cheats.load(address(v3Vault), keccak256(abi.encode(owner, VAULT_BALANCES_SLOT))));
    }

    function _requestAndClaim(uint256 shares, address receiver, address owner) private returns (uint256 assets) {
        (address caller, VmSafe.CallerMode mode) = _takeCaller();
        _callAs(caller);
        uint256 requestId = v3Vault.requestRedeem(shares, owner, owner);
        if (requestId == 0) {
            // Reverted under the test's vm.expectRevert.
            _restoreCaller(caller, mode);
            return 0;
        }
        _v3OpenRequests.push(requestId);
        _v3RequestReceiver[requestId] = receiver;
        assets = _claimRequest(requestId);
        _claimSettledExits();
        _restoreCaller(caller, mode);
    }

    /// @dev Claims for its receiver what request `requestId` has settled; 0 when nothing.
    function _claimRequest(uint256 requestId) private returns (uint256 assets) {
        IRedemptionQueue.RedeemRequestInfo memory info;
        try v3Queue.getRequest(requestId) returns (IRedemptionQueue.RedeemRequestInfo memory r) {
            info = r;
        } catch {
            return 0;
        }
        if (info.settledShares == 0) return 0;
        _callAs(info.owner);
        assets = v3Vault.claimRedeem(requestId, _v3RequestReceiver[requestId]);
        _v3Claimed += assets;
    }

    /// @dev Pays every exit of this fixture that has settled since, as the V2.2 queue paid
    ///      queued exits when it processed them, and forgets the ones that are closed.
    function _claimSettledExits() internal {
        uint256 n = _v3OpenRequests.length;
        if (n == 0) return;
        (address caller, VmSafe.CallerMode mode) = _takeCaller();
        uint256 i;
        while (i < n) {
            uint256 id = _v3OpenRequests[i];
            _claimRequest(id);
            bool open;
            try v3Queue.getRequest(id) returns (IRedemptionQueue.RedeemRequestInfo memory r) {
                open = r.pendingShares != 0 || r.settledShares != 0;
            } catch {}
            if (open) {
                ++i;
            } else {
                _v3OpenRequests[i] = _v3OpenRequests[n - 1];
                _v3OpenRequests.pop();
                --n;
            }
        }
        _restoreCaller(caller, mode);
    }

    function _maxRedeem() internal view virtual override returns (uint256) {
        return v3Lens.maxRedeem(address(v3Core));
    }

    function _maxRedeem(address owner) internal view virtual override returns (uint256) {
        return v3Lens.maxRedeem(address(v3Core), owner);
    }

    function _maxWithdraw(address owner) internal view virtual override returns (uint256) {
        return v3Lens.maxWithdraw(address(v3Core), owner);
    }

    function _previewDeposit(uint256 assets) internal view virtual override returns (uint256) {
        return v3Vault.previewDeposit(assets);
    }

    /// @dev EQV-6: V2.2 `previewRedeem` against V3 `quoteRedeem`.
    function _previewRedeem(uint256 shares) internal view virtual override returns (uint256) {
        return v3Vault.quoteRedeem(shares);
    }

    function _previewWithdraw(uint256 assets) internal view virtual override returns (uint256) {
        return v3Lens.previewWithdraw(address(v3Core), assets);
    }

    function _convertToAssets(uint256 shares) internal view virtual override returns (uint256) {
        return v3Vault.convertToAssets(shares);
    }

    function _convertToShares(uint256 assets) internal view virtual override returns (uint256) {
        return v3Vault.convertToShares(assets);
    }

    // ============ Pool accounting ============

    /// @dev EQV-5: V2.2 `totalAssets()` (liquid assets) against `availableLiquidity()`.
    function _totalAssets() internal view virtual override returns (uint256) {
        return v3Core.availableLiquidity();
    }

    function _pricePerShare() internal view virtual override returns (uint256) {
        return v3Lens.pricePerShare(address(v3Core));
    }

    /// @dev EQV-2.
    function _capitalAccount() internal view virtual override returns (uint256) {
        return v3Core.trancheCapital(Tranche.JUNIOR);
    }

    /// @dev EQV-4.
    function _accruedProfits() internal view virtual override returns (uint256) {
        return v3Module.accruedProfits();
    }

    /// @dev V2.2 `calculateCapitalAccount = deposits + paidInvoicesGain - withdrawals - impairmentLosses`,
    ///      solved for the gain with V3 figures: withdrawals are the value of settled exits (claimed
    ///      or still pending on PoolCore), losses the principal losses booked at impairment.
    function _paidInvoicesGain() internal view virtual override returns (uint256) {
        int256 gain = int256(v3Core.trancheCapital(Tranche.JUNIOR)) - int256(_v3DepositsIn)
            + int256(v3Core.totalPendingClaims() + _v3Claimed) + int256(_v3Losses);
        return gain > 0 ? uint256(gain) : 0;
    }

    function _getFundInfo() internal view virtual override returns (PoolTypes.FundInfo memory) {
        FactoringLens.FundInfo memory info = v3Lens.getFundInfo(address(v3Core));
        return PoolTypes.FundInfo({
            name: info.name,
            creationTimestamp: info.creationTimestamp,
            fundBalance: info.fundBalance,
            deployedCapital: info.deployedCapital,
            capitalAccount: info.capitalAccount,
            price: info.price,
            tokensAvailableForRedemption: info.tokensAvailableForRedemption,
            adminFeeBps: info.adminFeeBps,
            targetYieldBps: _v3TargetYieldBps
        });
    }

    // ============ Credit module: invoices ============

    /// @dev The approval without its rate goes to the underwriter module; the rate is kept here
    ///      for the invoice's draw (group 8: the test rate model returns the rate the V2.2
    ///      underwriter passed).
    function _approveInvoices(PoolTypes.ApproveInvoiceParams[] memory params) internal virtual override {
        StoredApprovalsUnderwriter.ApproveInvoiceParams[] memory v3Params =
            new StoredApprovalsUnderwriter.ApproveInvoiceParams[](params.length);
        for (uint256 i = 0; i < params.length; i++) {
            v3Params[i] = StoredApprovalsUnderwriter.ApproveInvoiceParams({
                invoiceId: params[i].invoiceId,
                spreadBps: params[i].spreadBps,
                upfrontBps: params[i].upfrontBps,
                initialInvoiceValueOverride: params[i].initialInvoiceValueOverride
            });
        }
        v3Underwriter.approveInvoices(v3Params);
        (address caller, VmSafe.CallerMode mode) = _takeCaller();
        for (uint256 i = 0; i < params.length; i++) {
            uint256 id = params[i].invoiceId;
            StoredApprovalsUnderwriter.StoredApproval memory a = v3Underwriter.approvals(id);
            if (!a.approved || a.validUntil != block.timestamp + v3Underwriter.approvalDuration()) continue;
            _v3Rate[id] = params[i].targetYieldBps;
            _v3RateSet[id] = true;
            _v3Value[id] = a.initialInvoiceValue;
            _v3Due[id] = v3Adapter.getInvoiceDetails(id).dueDate;
        }
        _restoreCaller(caller, mode);
    }

    function _fundInvoices(PoolTypes.FundInvoiceParams[] memory params, address[] memory receiverAddresses)
        internal
        virtual
        override
        returns (uint256[] memory fundedAmounts)
    {
        IInvoiceFactoringModule.FundInvoiceParams[] memory v3Params =
            new IInvoiceFactoringModule.FundInvoiceParams[](params.length);
        for (uint256 i = 0; i < params.length; i++) {
            v3Params[i] = IInvoiceFactoringModule.FundInvoiceParams({
                invoiceId: params[i].invoiceId,
                factorerUpfrontBps: params[i].factorerUpfrontBps,
                receiverAddressIndex: params[i].receiverAddressIndex,
                underwriterData: ""
            });
            _setQuote(params[i].invoiceId, params[i].factorerUpfrontBps, i == 0);
        }
        fundedAmounts = v3Module.fundInvoices(v3Params, receiverAddresses);
    }

    /// @dev Writes, without a call, the test rate model's quote for the draw funding
    ///      `invoiceId` now would make and, with `setProtocolFee`, the registry's protocol fee
    ///      rate for that invoice's time to its due date (group 8, condition 1).
    function _setQuote(uint256 invoiceId, uint16 factorerUpfrontBps, bool setProtocolFee) private {
        if (!_v3RateSet[invoiceId]) return;
        uint256 due = _v3Due[invoiceId];
        uint256 tenor = due > block.timestamp ? due - block.timestamp : 0;
        uint256 draw = Math.mulDiv(_v3Value[invoiceId], factorerUpfrontBps, 10000);
        bytes32 key = keccak256(abi.encode(draw, tenor));
        _cheats.store(
            address(v3RateModel),
            keccak256(abi.encode(key, RATE_MODEL_RATE_FOR_SLOT)),
            bytes32(uint256(_v3Rate[invoiceId]) + 1)
        );
        if (setProtocolFee) _storeProtocolFeeApr(_aprFor(tenor));
    }

    /// @dev The annual rate equal, over `tenor`, to the flat V2.2 `protocolFeeBps`; nearest bps.
    function _aprFor(uint256 tenor) private view returns (uint16) {
        if (tenor == 0) return 0;
        uint256 apr = (uint256(_v3ProtocolFeeBps) * 365 days + tenor / 2) / tenor;
        return apr > ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS ? ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS : uint16(apr);
    }

    function _storeProtocolFeeApr(uint16 apr) private {
        uint256 word = uint256(_cheats.load(address(v3Registry), bytes32(REGISTRY_FEE_SLOT)));
        word = (word & ~(uint256(0xffff) << 160)) | (uint256(apr) << 160);
        _cheats.store(address(v3Registry), bytes32(REGISTRY_FEE_SLOT), bytes32(word));
    }

    function _unfactor(uint256 invoiceId) internal virtual override {
        v3Module.unfactorInvoice(invoiceId);
        _claimSettledExits();
    }

    function _reconcile(uint256 invoiceId) internal virtual override {
        v3Module.reconcileSingleInvoice(invoiceId);
        _claimSettledExits();
    }

    function _previewUnfactor(uint256 invoiceId) internal view virtual override returns (int256) {
        return v3Lens.previewUnfactor(address(v3Module), invoiceId);
    }

    function _calculateTargetFees(uint256 invoiceId, uint16 factorerUpfrontBps)
        internal
        virtual
        override
        returns (uint256, uint256, uint256, uint256, uint256, uint256, uint256)
    {
        _setQuote(invoiceId, factorerUpfrontBps, true);
        return v3Lens.calculateTargetFees(address(v3Module), invoiceId, factorerUpfrontBps);
    }

    function _calculateKickbackAmount(uint256 invoiceId)
        internal
        view
        virtual
        override
        returns (uint256, uint256, uint256, uint256)
    {
        return v3Lens.calculateKickbackAmount(address(v3Module), invoiceId);
    }

    function _approvedInvoices(uint256 invoiceId)
        internal
        view
        virtual
        override
        returns (
            bool approved,
            address creditor,
            uint256 validUntil,
            uint256 invoiceDueDate,
            uint256 impairmentDate,
            uint256 fundedTimestamp,
            uint256 fundedAmountGross,
            uint256 fundedAmountNet,
            uint256 initialInvoiceValue,
            uint256 initialPaidAmount,
            uint256 protocolFeeAndInsurancePremium,
            address receiverAddress,
            PoolTypes.FeeParams memory feeParams,
            uint256 perSecondInterestRateRay
        )
    {
        IInvoiceFactoringModule.FeeParams memory f;
        (
            approved,
            creditor,
            validUntil,
            invoiceDueDate,
            impairmentDate,
            fundedTimestamp,
            fundedAmountGross,
            fundedAmountNet,
            initialInvoiceValue,
            initialPaidAmount,
            protocolFeeAndInsurancePremium,
            receiverAddress,
            f,
            perSecondInterestRateRay
        ) = v3Module.approvedInvoices(invoiceId);
        if (!approved) {
            // Before funding the approval lives in the underwriter module; V2.2 shows it in its
            // own record from `approveInvoices` on.
            StoredApprovalsUnderwriter.StoredApproval memory a = v3Underwriter.approvals(invoiceId);
            if (a.approved) {
                IInvoiceProviderAdapterV3.Invoice memory inv = v3Adapter.getInvoiceDetails(invoiceId);
                return (
                    true,
                    a.creditor,
                    a.validUntil,
                    inv.dueDate,
                    inv.dueDate + inv.impairmentGracePeriod,
                    0,
                    0,
                    0,
                    a.initialInvoiceValue,
                    a.initialPaidAmount,
                    0,
                    address(0),
                    PoolTypes.FeeParams({
                        targetYieldBps: _v3Rate[invoiceId],
                        spreadBps: a.spreadBps,
                        upfrontBps: a.upfrontBps,
                        protocolFeeBps: _v3ProtocolFeeBps,
                        adminFeeBps: v3Module.adminFeeBps(),
                        impairmentGrossGainBps: 0,
                        recoveryProfitRatioBps: 0
                    }),
                    FeeCalculations.calculatePerSecondInterestRateRay(a.initialInvoiceValue, _v3Rate[invoiceId])
                );
            }
        }
        feeParams = PoolTypes.FeeParams({
            targetYieldBps: f.targetYieldBps,
            spreadBps: f.spreadBps,
            upfrontBps: f.upfrontBps,
            protocolFeeBps: f.protocolFeeBps,
            adminFeeBps: f.adminFeeBps,
            impairmentGrossGainBps: f.impairmentGrossGainBps,
            recoveryProfitRatioBps: f.recoveryProfitRatioBps
        });
    }

    function _originalCreditor(uint256 invoiceId) internal view virtual override returns (address) {
        return v3Module.originalCreditors(invoiceId);
    }

    function _getActiveInvoices() internal view virtual override returns (uint256[] memory) {
        return v3Module.getActiveInvoices();
    }

    function _getActiveInvoicesCount() internal view virtual override returns (uint256) {
        return v3Module.getActiveInvoicesCount();
    }

    function _activeInvoicesVersion() internal view virtual override returns (uint256) {
        return v3Module.activeInvoicesVersion();
    }

    function _viewPoolStatus(uint256 offset, uint256 limit)
        internal
        view
        virtual
        override
        returns (uint256[] memory, bool)
    {
        return v3Lens.viewPoolStatus(address(v3Module), offset, limit);
    }

    // ============ Fees ============

    /// @dev EQV-7: what the escrow holds for `Payees.PROTOCOL_FEE`.
    function _protocolFeeBalance() internal view virtual override returns (uint256) {
        return v3Escrow.poolRoleBalance(Payees.PROTOCOL_FEE);
    }

    /// @dev EQV-7: what the escrow holds for `Payees.ADMIN_FEE` (admin fees and spread).
    function _adminFeeBalance() internal view virtual override returns (uint256) {
        return v3Escrow.poolRoleBalance(Payees.ADMIN_FEE);
    }

    /// @dev The V2.2 flat rate this pool's protocol fee is set from at each funding.
    function _protocolFeeBps() internal view virtual override returns (uint16) {
        return _v3ProtocolFeeBps;
    }

    function _adminFeeBps() internal view virtual override returns (uint16) {
        return v3Module.adminFeeBps();
    }

    function _withdrawProtocolFees() internal virtual override {
        v3Escrow.claimPoolRole(Payees.PROTOCOL_FEE);
    }

    function _withdrawAdminFeesAndSpreadGains() internal virtual override {
        v3Escrow.claimPoolRole(Payees.ADMIN_FEE);
    }

    // ============ Configuration ============

    function _poolOwner() internal view virtual override returns (address) {
        return v3Settings.owner();
    }

    function _poolUnderwriter() internal view virtual override returns (address) {
        return v3Underwriter.underwriter();
    }

    /// @dev No V3 equivalent (ownership map): kept here, read by nothing.
    function _targetYieldBps() internal view virtual override returns (uint16) {
        return _v3TargetYieldBps;
    }

    function _approvalDuration() internal view virtual override returns (uint256) {
        return v3Underwriter.approvalDuration();
    }

    /// @dev Dead state in V2.2 (ownership map): kept here, read by nothing.
    function _gracePeriodDays() internal view virtual override returns (uint256) {
        return _v3GracePeriodDays;
    }

    function _invoiceProviderAdapter() internal view virtual override returns (IInvoiceProviderAdapterV2) {
        return _v3V2Adapter;
    }

    /// @dev V3 has no redeem permissions (ACL-3): kept here, consulted by nothing.
    function _redeemPermissions() internal view virtual override returns (Permissions) {
        return _v3RedeemPermissions;
    }

    /// @dev Sets the registry's protocol fee rate to `newProtocolFeeBps` (DAO only, at most
    ///      `MAX_PROTOCOL_FEE_APR_BPS`) and keeps it as the flat rate the fixture converts at each
    ///      funding.
    function _setProtocolFeeBps(uint16 newProtocolFeeBps) internal virtual override {
        v3Registry.setProtocolFeeAprBps(newProtocolFeeBps);
        if (v3Registry.protocolFeeAprBps() == newProtocolFeeBps) _v3ProtocolFeeBps = newProtocolFeeBps;
    }

    function _setAdminFeeBps(uint16 newAdminFeeBps) internal virtual override {
        v3Module.setAdminFeeBps(newAdminFeeBps);
    }

    /// @dev The registry's DAO is fixed at its creation: the new address becomes the
    ///      `protocolFeeRecipient` (DAO only).
    function _setBullaDaoAddress(address newBullaDao) internal virtual override {
        v3Registry.setProtocolFeeRecipient(newBullaDao);
    }

    function _setUnderwriter(address newUnderwriter) internal virtual override {
        v3Underwriter.setUnderwriter(newUnderwriter);
    }

    /// @dev No V3 equivalent (ownership map). Kept here; no call, so no owner check.
    function _setTargetYield(uint16 newTargetYieldBps) internal virtual override {
        _v3TargetYieldBps = newTargetYieldBps;
    }

    function _setApprovalDuration(uint256 duration) internal virtual override {
        v3Underwriter.setApprovalDuration(duration);
    }

    /// @dev No V3 equivalent (ownership map). Kept here; no call, so no owner check.
    function _setGracePeriodDays(uint256 days_) internal virtual override {
        _v3GracePeriodDays = days_;
    }

    /// @dev The vault takes an `IDepositPermissions` contract: the permissions contract goes
    ///      behind a new `PermissionsDepositAdapter` first.
    function _setDepositPermissions(address newDepositPermissions) internal virtual override {
        (address caller, VmSafe.CallerMode mode) = _takeCaller();
        address adapter = address(new PermissionsDepositAdapter(Permissions(newDepositPermissions)));
        _callAs(caller);
        v3Vault.setDepositPermissions(adapter);
        _restoreCaller(caller, mode);
    }

    /// @dev V3 has no redeem permissions (ACL-3). Kept here; no call, so no owner check.
    function _setRedeemPermissions(address newRedeemPermissions) internal virtual override {
        _v3RedeemPermissions = Permissions(newRedeemPermissions);
    }

    function _setFactoringPermissions(address newFactoringPermissions) internal virtual override {
        v3Underwriter.setFactoringPermissions(newFactoringPermissions);
    }

    // ============ Redemption queue ============

    function _redemptionQueue() internal view virtual override returns (address) {
        return address(v3Queue);
    }

    function _isRedemptionQueueEmpty() internal view virtual override returns (bool) {
        return v3Queue.totalPendingShares(Tranche.JUNIOR) == 0;
    }

    function _processRedemptionQueue() internal virtual override {
        v3Core.processRedemptions(type(uint256).max);
        _claimSettledExits();
    }

    /// @dev The queue is fixed per pool (ownership map).
    function _setRedemptionQueue(address) internal virtual override {
        revert("V3Fixture: the redemption queue is fixed at creation");
    }

    // ============ Insurance and insurer-driven impairment ============

    function _insurer() internal view virtual override returns (address) {
        return v3Settings.insurer();
    }

    /// @dev What the escrow holds for `Payees.INSURER`: premiums and recoveries.
    function _insuranceBalance() internal view virtual override returns (uint256) {
        return v3Escrow.poolRoleBalance(Payees.INSURER);
    }

    function _insuranceFeeBps() internal view virtual override returns (uint16) {
        return v3Module.insuranceFeeBps();
    }

    function _impairmentGrossGainBps() internal view virtual override returns (uint16) {
        return v3Module.impairmentGrossGainBps();
    }

    function _recoveryProfitRatioBps() internal view virtual override returns (uint16) {
        return v3Module.recoveryProfitRatioBps();
    }

    /// @dev The principal losses booked at impairment through this fixture.
    function _impairmentLosses() internal view virtual override returns (uint256) {
        return _v3Losses;
    }

    function _impairedInvoices(uint256 index) internal view virtual override returns (uint256) {
        return v3Module.impairedInvoices(index);
    }

    function _impairmentInfo(uint256 invoiceId)
        internal
        view
        virtual
        override
        returns (bool, uint256, uint256, uint256)
    {
        return v3Module.impairmentInfo(invoiceId);
    }

    function _previewImpair(uint256 invoiceId)
        internal
        view
        virtual
        override
        returns (uint256, uint256, uint256, uint256, uint256, uint256)
    {
        (uint256 outstanding, uint256 grossGain, uint256 adminFeeOwed,, uint256 paid, uint256 spreadOwed) =
            v3Lens.previewImpair(address(v3Module), invoiceId);
        // The lens reports the whole payout as out of pocket; `_impairInvoice` pays the insurer's
        // escrow balance in first, as V2.2 does with its insurance balance.
        uint256 held = v3Escrow.poolRoleBalance(Payees.INSURER);
        return (outstanding, grossGain, adminFeeOwed, grossGain > held ? grossGain - held : 0, paid, spreadOwed);
    }

    /// @dev V2.2 pays an impairment out of the pool's insurance balance first and pulls only the
    ///      rest from the insurer. V3 keeps the premiums in the fee escrow as the insurer's role
    ///      balance and pulls the whole payout (IInvoiceFactoringModule, "Lifecycle"; EQV-8 compares
    ///      once the insurance balance is withdrawn). When the insurer impairs while it has an
    ///      escrow balance, the fixture claims that balance for it first, lets the module pull the
    ///      claimed part with the payout, and credits back what the payout did not use, so the
    ///      insurer's wallet, allowance and `_insuranceBalance()` move as in V2.2. Reads the insurer
    ///      and the balance with `vm.load`, so with no balance the pending prank or expectRevert
    ///      reaches the module.
    function _impairInvoice(uint256 invoiceId) internal virtual override {
        (address caller, VmSafe.CallerMode mode) = _takeCaller();
        address insurer =
            address(uint160(uint256(_cheats.load(address(v3Settings), bytes32(SETTINGS_INSURER_SLOT)))));
        uint256 held = uint256(
            _cheats.load(address(v3Escrow), keccak256(abi.encode(Payees.INSURER, ESCROW_ROLE_BALANCE_SLOT)))
        );
        bool impaired =
            uint256(_cheats.load(address(v3Module), keccak256(abi.encode(invoiceId, MODULE_IMPAIRMENT_INFO_SLOT)))) & 0xff != 0;
        if (caller != insurer || held == 0 || impaired) {
            _callAs(caller);
            v3Module.impairInvoice(invoiceId);
        } else {
            v3Escrow.claimPoolRole(Payees.INSURER);
            uint256 allowanceBefore = _v3Asset.allowance(insurer, address(v3Module));
            _cheats.prank(insurer);
            _v3Asset.approve(
                address(v3Module),
                allowanceBefore > type(uint256).max - held ? type(uint256).max : allowanceBefore + held
            );
            _cheats.prank(insurer);
            v3Module.impairInvoice(invoiceId);
            (, uint256 payout,,) = v3Module.impairmentInfo(invoiceId);
            if (held > payout) {
                _cheats.prank(insurer);
                _v3Asset.approve(address(v3Module), allowanceBefore);
                IFeeEscrow.RoleCredit[] memory back = new IFeeEscrow.RoleCredit[](1);
                back[0] = IFeeEscrow.RoleCredit({role: Payees.INSURER, amount: held - payout});
                _cheats.prank(insurer);
                _v3Asset.approve(address(v3Escrow), held - payout);
                _cheats.prank(insurer);
                v3Escrow.credit(back);
            }
        }
        _restoreCaller(caller, mode);
        if (!_v3LossCounted[invoiceId]) {
            (bool isImpaired,,, uint256 principalLoss) = v3Module.impairmentInfo(invoiceId);
            if (isImpaired) {
                _v3LossCounted[invoiceId] = true;
                _v3Losses += principalLoss;
            }
        }
        _claimSettledExits();
    }

    function _setInsurer(address newInsurer) internal virtual override {
        v3Settings.setInsurer(newInsurer);
    }

    function _setInsuranceParams(uint16 insuranceFeeBps, uint16 impairmentGrossGainBps, uint16 recoveryProfitRatioBps)
        internal
        virtual
        override
    {
        v3Module.setInsuranceParams(insuranceFeeBps, impairmentGrossGainBps, recoveryProfitRatioBps);
    }

    function _withdrawInsuranceBalance() internal virtual override {
        v3Escrow.claimPoolRole(Payees.INSURER);
    }
}
