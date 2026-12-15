// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC5267} from "@openzeppelin/contracts/interfaces/IERC5267.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Nonces} from "@openzeppelin/contracts/utils/Nonces.sol";
import {SignatureChecker} from "@openzeppelin/contracts/utils/cryptography/SignatureChecker.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {Initializable} from "@openzeppelin/contracts/proxy/utils/Initializable.sol";
import {ITrancheVault, VaultComplianceGate, VaultRoles} from "../interfaces/ITrancheVault.sol";
import {IPoolCore} from "../interfaces/IPoolCore.sol";
import {IPoolSettings} from "../interfaces/IPoolSettings.sol";
import {IDemandBook} from "../interfaces/IDemandBook.sol";
import {IRedemptionQueueV3} from "../interfaces/IRedemptionQueueV3.sol";
import {IDepositPermissions} from "../interfaces/IDepositPermissions.sol";
import {IRewardHook} from "../interfaces/IRewardHook.sol";
import {PoolRoles} from "../interfaces/IV3Errors.sol";
import {Tranche} from "../interfaces/V3Types.sol";

/// @title TrancheVault
/// @notice Share token of one tranche of a V3 pool (`ITrancheVault`): ERC-4626 deposits, ERC-7540
///         asynchronous redemptions with the vault holding the shares of a request, EIP-2612
///         permits checked with `SignatureChecker`, and the operator and payout-sink rules.
/// @dev Deployed as an EIP-1167 clone. This version serves the Junior tranche of a single-tranche
///      pool: the tranche switches are not built (a Senior vault refuses deposits while its
///      tranche is not open, which it never is here).
contract TrancheVault is ITrancheVault, ERC20, Nonces, Initializable {
    using SafeERC20 for IERC20;
    using Math for uint256;

    /// @notice OpenZeppelin ERC-4626 errors, raised by the ERC-7540 claim functions.
    error ERC4626ExceededMaxRedeem(address owner, uint256 shares, uint256 max);
    error ERC4626ExceededMaxWithdraw(address owner, uint256 assets, uint256 max);
    /// @notice A user entrypoint was re-entered. Same name and selector as OpenZeppelin's guard.
    error ReentrancyGuardReentrantCall();

    uint256 private constant BPS = 10_000;
    /// @dev Requests the settlement pass at the end of a request visits at most.
    uint256 private constant AUTO_SETTLE_MAX_REQUESTS = 50;

    bytes32 private constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 private constant PERMIT_TYPEHASH =
        keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");

    /// @notice Initial values of a vault clone.
    struct InitParams {
        address poolCore;
        address queue;
        Tranche tranche;
        address rewardHook;
        address depositPermissions;
        string name;
        string symbol;
    }

    address private _poolCore;
    address private _queue;
    address private _asset;
    address private _rewardHook;
    address private _depositPermissions;
    Tranche private _tranche;
    uint8 private _decimals;
    uint16 private _entryFeeBps;
    uint16 private _exitFeeBps;
    string private _name;
    string private _symbol;

    mapping(address owner => uint256) private _escrowed;
    mapping(address controller => mapping(address operator => bool)) private _operators;
    mapping(address principal => mapping(address sink => bool)) private _payoutSinks;
    mapping(address owner => mapping(bytes32 key => uint256 requestId)) private _requestIdByKey;

    bool private transient _entered;

    modifier nonReentrant() {
        if (_entered) revert ReentrancyGuardReentrantCall();
        _entered = true;
        _;
        _entered = false;
    }

    modifier onlyPoolCore() {
        if (msg.sender != _poolCore) revert Unauthorized(msg.sender, PoolRoles.POOL_CORE);
        _;
    }

    modifier onlyOwner() {
        if (msg.sender != _settings().owner()) revert Unauthorized(msg.sender, PoolRoles.OWNER);
        _;
    }

    constructor() ERC20("", "") {
        _disableInitializers();
    }

    /// @notice Initializes a vault clone. Once, after its PoolCore, whose asset it takes.
    function initialize(InitParams calldata p) external initializer {
        if (p.poolCore == address(0) || p.queue == address(0) || p.depositPermissions == address(0)) {
            revert ZeroAddress();
        }
        _poolCore = p.poolCore;
        _queue = p.queue;
        _tranche = p.tranche;
        _rewardHook = p.rewardHook;
        _depositPermissions = p.depositPermissions;
        _name = p.name;
        _symbol = p.symbol;
        address asset_ = IPoolCore(p.poolCore).asset();
        _asset = asset_;
        _decimals = IERC20Metadata(asset_).decimals();
        emit DepositPermissionsChanged(p.depositPermissions);
    }

    // ------------------------------------------------------------------
    // ERC-20 metadata, ERC-165
    // ------------------------------------------------------------------

    /// @inheritdoc IERC20Metadata
    function name() public view override(ERC20, IERC20Metadata) returns (string memory) {
        return _name;
    }

    /// @inheritdoc IERC20Metadata
    function symbol() public view override(ERC20, IERC20Metadata) returns (string memory) {
        return _symbol;
    }

    /// @inheritdoc IERC20Metadata
    function decimals() public view override(ERC20, IERC20Metadata) returns (uint8) {
        return _decimals;
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == 0x01ffc9a7 // ERC-165
            || interfaceId == 0xe3bc4e65 // ERC-7540 operators
            || interfaceId == 0x620ee8e4 // ERC-7540 asynchronous redemption
            || interfaceId == 0x2f0a18c5; // ERC-7575
    }

    // ------------------------------------------------------------------
    // Wiring views
    // ------------------------------------------------------------------

    /// @inheritdoc ITrancheVault
    function poolCore() external view returns (address) {
        return _poolCore;
    }

    /// @inheritdoc ITrancheVault
    function queue() external view returns (address) {
        return _queue;
    }

    /// @inheritdoc ITrancheVault
    function tranche() external view returns (Tranche) {
        return _tranche;
    }

    /// @inheritdoc ITrancheVault
    function share() external view returns (address) {
        return address(this);
    }

    /// @inheritdoc ITrancheVault
    function rewardHook() external view returns (address) {
        return _rewardHook;
    }

    /// @inheritdoc ITrancheVault
    function escrowedShares(address owner) external view returns (uint256) {
        return _escrowed[owner];
    }

    // ------------------------------------------------------------------
    // ERC-4626: deposit side
    // ------------------------------------------------------------------

    /// @inheritdoc IERC4626
    function asset() external view returns (address) {
        return _asset;
    }

    /// @inheritdoc IERC4626
    /// @dev The tranche's realized capital.
    function totalAssets() public view returns (uint256) {
        return IPoolCore(_poolCore).trancheCapital(_tranche);
    }

    /// @inheritdoc IERC4626
    /// @dev Realized share price, rounded down. 0 when the tranche has shares and no capital.
    function convertToShares(uint256 assets) external view returns (uint256) {
        uint256 supply = totalSupply();
        if (supply == 0) return assets;
        uint256 capital = totalAssets();
        return capital == 0 ? 0 : assets.mulDiv(supply, capital);
    }

    /// @inheritdoc IERC4626
    function convertToAssets(uint256 shares) public view returns (uint256) {
        uint256 supply = totalSupply();
        if (supply == 0) return shares;
        return shares.mulDiv(totalAssets(), supply);
    }

    /// @inheritdoc IERC4626
    function maxDeposit(address receiver) external view returns (uint256) {
        (bool allowed,) = IDepositPermissions(_depositPermissions).checkHolder(receiver);
        if (!allowed || !_isOpen()) return 0;
        if (totalSupply() != 0 && _depositValue() == 0) return 0;
        return type(uint256).max;
    }

    /// @inheritdoc IERC4626
    function previewDeposit(uint256 assets) external view returns (uint256) {
        uint256 fee = _entryFee(assets);
        return _ownShares(assets - fee) + IDemandBook(IPoolCore(_poolCore).demandBook()).previewCoverShares(_tranche, assets, fee);
    }

    /// @inheritdoc IERC4626
    function deposit(uint256 assets, address receiver) external nonReentrant returns (uint256) {
        return _deposit(assets, receiver);
    }

    /// @inheritdoc ITrancheVault
    function deposit(uint256 assets, address receiver, uint256 minSharesOut, uint256 deadline)
        external
        nonReentrant
        returns (uint256 shares)
    {
        return _boundedDeposit(assets, receiver, minSharesOut, deadline);
    }

    /// @inheritdoc ITrancheVault
    function depositWithPermit(
        uint256 assets,
        address receiver,
        uint256 minSharesOut,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external nonReentrant returns (uint256 shares) {
        // A failed permit (front-run, or not supported) is ignored: the transfer checks the allowance.
        try IERC20Permit(_asset).permit(msg.sender, address(this), assets, deadline, v, r, s) {} catch {}
        return _boundedDeposit(assets, receiver, minSharesOut, deadline);
    }

    /// @inheritdoc IERC4626
    function maxMint(address) external pure returns (uint256) {
        return 0;
    }

    /// @inheritdoc IERC4626
    /// @dev Assets for `shares` at the deposit price, rounded up, grossed up for the entry fee.
    function previewMint(uint256 shares) external view returns (uint256) {
        uint256 supply = totalSupply();
        uint256 net;
        if (supply == 0) {
            net = shares;
        } else {
            uint256 value = _depositValue();
            if (value == 0) revert IPoolCore.TrancheHasNoValue(_tranche);
            net = shares.mulDiv(value, supply, Math.Rounding.Ceil);
        }
        uint256 feeBps = _entryFeeBps;
        if (feeBps == 0) return net;
        if (feeBps >= BPS) return type(uint256).max;
        return net.mulDiv(BPS, BPS - feeBps, Math.Rounding.Ceil);
    }

    /// @inheritdoc IERC4626
    function mint(uint256, address) external pure returns (uint256) {
        revert FunctionNotSupported(IERC4626.mint.selector);
    }

    // ------------------------------------------------------------------
    // ERC-7540: redemption side
    // ------------------------------------------------------------------

    /// @inheritdoc IERC4626
    function maxWithdraw(address controller) external view returns (uint256) {
        return IRedemptionQueueV3(_queue).claimableAssets(_tranche, controller);
    }

    /// @inheritdoc IERC4626
    function maxRedeem(address controller) external view returns (uint256) {
        return IRedemptionQueueV3(_queue).claimableShares(_tranche, controller);
    }

    /// @inheritdoc IERC4626
    function previewWithdraw(uint256) external pure returns (uint256) {
        revert FunctionNotSupported(IERC4626.previewWithdraw.selector);
    }

    /// @inheritdoc IERC4626
    function previewRedeem(uint256) external pure returns (uint256) {
        revert FunctionNotSupported(IERC4626.previewRedeem.selector);
    }

    /// @inheritdoc IERC4626
    /// @dev ERC-7540 claim of `assets` of `controller`'s settled requests.
    function withdraw(uint256 assets, address receiver, address controller)
        external
        nonReentrant
        returns (uint256 shares)
    {
        _checkClaimer(controller, receiver);
        uint256 max = IRedemptionQueueV3(_queue).claimableAssets(_tranche, controller);
        if (assets > max) revert ERC4626ExceededMaxWithdraw(controller, assets, max);
        shares = IRedemptionQueueV3(_queue).claimAssets(controller, receiver, assets);
        emit Withdraw(msg.sender, receiver, controller, assets, shares);
    }

    /// @inheritdoc IERC4626
    /// @dev ERC-7540 claim of `shares` settled shares of `controller`'s requests.
    function redeem(uint256 shares, address receiver, address controller)
        external
        nonReentrant
        returns (uint256 assets)
    {
        _checkClaimer(controller, receiver);
        uint256 max = IRedemptionQueueV3(_queue).claimableShares(_tranche, controller);
        if (shares > max) revert ERC4626ExceededMaxRedeem(controller, shares, max);
        assets = IRedemptionQueueV3(_queue).claimShares(controller, receiver, shares);
        emit Withdraw(msg.sender, receiver, controller, assets, shares);
    }

    /// @inheritdoc ITrancheVault
    function requestRedeem(uint256 shares, address controller, address owner) external nonReentrant returns (uint256) {
        return _request(shares, controller, owner, 0, bytes32(0));
    }

    /// @inheritdoc ITrancheVault
    function requestRedeem(
        uint256 shares,
        address controller,
        address owner,
        uint64 minDelay,
        bytes32 idempotencyKey
    ) external nonReentrant returns (uint256) {
        return _request(shares, controller, owner, minDelay, idempotencyKey);
    }

    /// @inheritdoc ITrancheVault
    function requestIdByKey(address owner, bytes32 idempotencyKey) external view returns (uint256) {
        return _requestIdByKey[owner][idempotencyKey];
    }

    /// @inheritdoc ITrancheVault
    function pendingRedeemRequest(uint256 requestId, address controller) external view returns (uint256) {
        (IRedemptionQueueV3.RedeemRequestInfo memory r, bool found) = _findRequest(requestId, controller);
        return found && !r.isSwitch ? r.pendingShares : 0;
    }

    /// @inheritdoc ITrancheVault
    function claimableRedeemRequest(uint256 requestId, address controller) external view returns (uint256) {
        (IRedemptionQueueV3.RedeemRequestInfo memory r, bool found) = _findRequest(requestId, controller);
        return found ? r.settledShares : 0;
    }

    /// @inheritdoc ITrancheVault
    function pendingSwitchRequest(uint256 requestId, address controller) external view returns (uint256) {
        (IRedemptionQueueV3.RedeemRequestInfo memory r, bool found) = _findRequest(requestId, controller);
        return found && r.isSwitch ? r.pendingShares : 0;
    }

    /// @inheritdoc ITrancheVault
    function cancelRedeemRequest(uint256 requestId) external nonReentrant returns (uint256 sharesReturned) {
        IRedemptionQueueV3 q = IRedemptionQueueV3(_queue);
        _checkControllerOrOperator(q.getRequest(requestId).controller);
        address owner;
        (owner, sharesReturned) = q.cancelRedeemRequest(requestId);
        _releaseEscrow(owner, sharesReturned);
    }

    /// @inheritdoc ITrancheVault
    function quoteRedeem(uint256 shares) external view returns (uint256) {
        uint256 value = convertToAssets(shares);
        return value - value.mulDiv(_exitFeeBps, BPS, Math.Rounding.Ceil);
    }

    /// @inheritdoc ITrancheVault
    function claimRedeem(uint256 requestId, address receiver) external nonReentrant returns (uint256 assets) {
        IRedemptionQueueV3 q = IRedemptionQueueV3(_queue);
        address controller = q.getRequest(requestId).controller;
        _checkClaimer(controller, receiver);
        uint256 shares;
        (shares, assets) = q.claim(requestId, receiver);
        emit Withdraw(msg.sender, receiver, controller, assets, shares);
    }

    // ------------------------------------------------------------------
    // Operators and payout sinks
    // ------------------------------------------------------------------

    /// @inheritdoc ITrancheVault
    function isOperator(address controller, address operator) external view returns (bool) {
        return _operators[controller][operator];
    }

    /// @inheritdoc ITrancheVault
    function setOperator(address operator, bool approved) external returns (bool) {
        _operators[msg.sender][operator] = approved;
        emit OperatorSet(msg.sender, operator, approved);
        return true;
    }

    /// @inheritdoc ITrancheVault
    function isPayoutSink(address principal, address sink) external view returns (bool) {
        return _payoutSinks[principal][sink];
    }

    /// @inheritdoc ITrancheVault
    function setPayoutSink(address sink, bool allowed) external {
        _payoutSinks[msg.sender][sink] = allowed;
        emit PayoutSinkSet(msg.sender, sink, allowed);
    }

    // ------------------------------------------------------------------
    // Tranche switches (not built in this version)
    // ------------------------------------------------------------------

    /// @inheritdoc ITrancheVault
    /// @dev A Senior vault's tranche is never open in this version, so it has no share to switch.
    function switchToJunior(uint256, address, uint256) external view returns (uint256) {
        if (_tranche == Tranche.JUNIOR) revert FunctionNotSupported(ITrancheVault.switchToJunior.selector);
        revert IPoolCore.TrancheNotOpen(Tranche.SENIOR);
    }

    /// @inheritdoc ITrancheVault
    function requestSwitchToSenior(uint256, address, address, uint64, bytes32) external view returns (uint256) {
        if (_tranche == Tranche.SENIOR) revert FunctionNotSupported(ITrancheVault.requestSwitchToSenior.selector);
        if (IPoolCore(_poolCore).trancheVault(Tranche.SENIOR) == address(0)) {
            revert IPoolCore.TrancheNotConfigured(Tranche.SENIOR);
        }
        revert IPoolCore.TrancheNotOpen(Tranche.SENIOR);
    }

    /// @inheritdoc ITrancheVault
    function previewSwitchToJunior(uint256) external pure returns (uint256) {
        return 0;
    }

    // ------------------------------------------------------------------
    // Permits (EIP-2612 through SignatureChecker; EIP-712 domain of this clone)
    // ------------------------------------------------------------------

    /// @inheritdoc IERC20Permit
    function permit(address owner, address spender, uint256 value, uint256 deadline, uint8 v, bytes32 r, bytes32 s)
        external
    {
        _permit(owner, spender, value, deadline, abi.encodePacked(r, s, v));
    }

    /// @inheritdoc ITrancheVault
    function permit(address owner, address spender, uint256 value, uint256 deadline, bytes calldata signature)
        external
    {
        _permit(owner, spender, value, deadline, signature);
    }

    /// @inheritdoc IERC20Permit
    function nonces(address owner) public view override(IERC20Permit, Nonces) returns (uint256) {
        return super.nonces(owner);
    }

    /// @inheritdoc IERC20Permit
    function DOMAIN_SEPARATOR() public view returns (bytes32) {
        return keccak256(
            abi.encode(DOMAIN_TYPEHASH, keccak256(bytes(_name)), keccak256("1"), block.chainid, address(this))
        );
    }

    /// @inheritdoc IERC5267
    function eip712Domain()
        external
        view
        returns (
            bytes1 fields,
            string memory name_,
            string memory version,
            uint256 chainId,
            address verifyingContract,
            bytes32 salt,
            uint256[] memory extensions
        )
    {
        return (hex"0f", _name, "1", block.chainid, address(this), bytes32(0), new uint256[](0));
    }

    // ------------------------------------------------------------------
    // Compliance and fees
    // ------------------------------------------------------------------

    /// @inheritdoc ITrancheVault
    function depositPermissions() external view returns (address) {
        return _depositPermissions;
    }

    /// @inheritdoc ITrancheVault
    function checkDeposit(address caller, address receiver, uint256 assets)
        external
        view
        returns (bool allowed, uint8 reason)
    {
        return IDepositPermissions(_depositPermissions).checkDeposit(caller, receiver, assets);
    }

    /// @inheritdoc ITrancheVault
    function checkHolder(address account) external view returns (bool allowed, uint8 reason) {
        return IDepositPermissions(_depositPermissions).checkHolder(account);
    }

    /// @inheritdoc ITrancheVault
    function feeConfig() external view returns (uint16 entryFeeBps, uint16 exitFeeBps) {
        return (_entryFeeBps, _exitFeeBps);
    }

    /// @inheritdoc ITrancheVault
    function setFees(uint16 entryFeeBps, uint16 exitFeeBps) external onlyOwner {
        uint16 maxFeeBps = IPoolCore(_poolCore).immutableBounds().maxFeeBps;
        if (entryFeeBps > maxFeeBps) revert ParameterOutOfBounds("entryFeeBps", entryFeeBps, 0, maxFeeBps);
        if (exitFeeBps > maxFeeBps) revert ParameterOutOfBounds("exitFeeBps", exitFeeBps, 0, maxFeeBps);
        _entryFeeBps = entryFeeBps;
        _exitFeeBps = exitFeeBps;
        emit FeesChanged(entryFeeBps, exitFeeBps);
    }

    /// @inheritdoc ITrancheVault
    function setDepositPermissions(address newDepositPermissions) external onlyOwner {
        if (newDepositPermissions == address(0)) revert ZeroAddress();
        _depositPermissions = newDepositPermissions;
        emit DepositPermissionsChanged(newDepositPermissions);
    }

    // ------------------------------------------------------------------
    // PoolCore calls
    // ------------------------------------------------------------------

    /// @inheritdoc ITrancheVault
    function burnForSettlement(address owner, uint256 shares) external onlyPoolCore {
        _escrowed[owner] -= shares;
        // For the reward hook the shares never left their owner.
        _notifyHook(owner, address(0), shares);
        ERC20._update(address(this), address(0), shares);
    }

    /// @inheritdoc ITrancheVault
    function returnCancelledShares(address owner, uint256 shares) external onlyPoolCore {
        if (_tranche != Tranche.JUNIOR) revert FunctionNotSupported(ITrancheVault.returnCancelledShares.selector);
        _releaseEscrow(owner, shares);
    }

    /// @inheritdoc ITrancheVault
    function mintForSwitch(address account, address receiver, uint256 capitalMoved, uint256 shares)
        external
        onlyPoolCore
    {
        _checkDeposit(account, receiver, capitalMoved);
        _mint(receiver, shares);
    }

    /// @inheritdoc ITrancheVault
    function mintForCover(address receiver, uint256 shares) external onlyPoolCore {
        _mint(receiver, shares);
    }

    // ------------------------------------------------------------------
    // Internal: deposits
    // ------------------------------------------------------------------

    function _boundedDeposit(uint256 assets, address receiver, uint256 minSharesOut, uint256 deadline)
        private
        returns (uint256 shares)
    {
        if (block.timestamp > deadline) revert DeadlineExpired(deadline, block.timestamp);
        shares = _deposit(assets, receiver);
        if (shares < minSharesOut) revert SlippageExceeded(shares, minSharesOut);
    }

    /// @dev The deposit: permission check, the deposit's own shares at the deposit price, the
    ///      transfer to PoolCore, the mint, then PoolCore books it, settles and fills demands.
    function _deposit(uint256 assets, address receiver) private returns (uint256) {
        if (!_isOpen()) revert IPoolCore.TrancheNotOpen(_tranche);
        _checkDeposit(msg.sender, receiver, assets);
        uint256 fee = _entryFee(assets);
        uint256 shares = _ownShares(assets - fee);
        IERC20(_asset).safeTransferFrom(msg.sender, _poolCore, assets);
        _mint(receiver, shares);
        shares += IPoolCore(_poolCore).recordDeposit(assets, fee, msg.sender, receiver);
        emit Deposit(msg.sender, receiver, assets, shares);
        return shares;
    }

    function _entryFee(uint256 assets) private view returns (uint256) {
        return assets.mulDiv(_entryFeeBps, BPS, Math.Rounding.Ceil);
    }

    /// @dev Capital plus accrued profits plus expected recovery: the numerator of the deposit price.
    function _depositValue() private view returns (uint256) {
        IPoolCore pool = IPoolCore(_poolCore);
        Tranche t = _tranche;
        return pool.trancheCapital(t) + pool.trancheAccruedProfits(t) + pool.expectedRecovery(t);
    }

    /// @dev Shares `net` assets buy at the deposit price, rounded down; one per unit of value when
    ///      the tranche has no shares. Reverts `TrancheHasNoValue` when it cannot be priced.
    function _ownShares(uint256 net) private view returns (uint256) {
        uint256 supply = totalSupply();
        if (supply == 0) return net;
        uint256 value = _depositValue();
        if (value == 0) revert IPoolCore.TrancheHasNoValue(_tranche);
        return net.mulDiv(supply, value);
    }

    /// @dev The Junior tranche is always open; a Senior one only once the settings say so.
    function _isOpen() private view returns (bool) {
        return _tranche == Tranche.JUNIOR || _settings().seniorOpen();
    }

    function _checkDeposit(address caller, address receiver, uint256 assets) private view {
        (bool allowed, uint8 reason) = IDepositPermissions(_depositPermissions).checkDeposit(caller, receiver, assets);
        if (!allowed) revert ComplianceRejected(receiver, VaultComplianceGate.DEPOSIT, reason, _docVersion());
    }

    /// @dev The agreement version the permissions contract requires for this vault, when it
    ///      exposes `poolDocumentVersion(address)`; otherwise 0.
    function _docVersion() private view returns (uint256 version) {
        (bool ok, bytes memory ret) = _depositPermissions.staticcall(
            abi.encodeWithSignature("poolDocumentVersion(address)", address(this))
        );
        if (ok && ret.length >= 32) version = abi.decode(ret, (uint256));
    }

    // ------------------------------------------------------------------
    // Internal: requests and claims
    // ------------------------------------------------------------------

    function _request(uint256 shares, address controller, address owner, uint64 minDelay, bytes32 key)
        private
        returns (uint256 requestId)
    {
        if (shares == 0) revert ZeroAmount();
        if (msg.sender != owner) {
            if (!_operators[owner][msg.sender]) {
                if (allowance(owner, msg.sender) < shares) {
                    revert Unauthorized(msg.sender, VaultRoles.OWNER_OR_OPERATOR);
                }
                _spendAllowance(owner, msg.sender, shares);
            }
            if (controller != owner) revert ControllerMustBeOwner(msg.sender, owner, controller);
        }
        if (key != bytes32(0)) {
            uint256 existing = _requestIdByKey[owner][key];
            if (existing != 0) revert DuplicateRequest(owner, key, existing);
        }

        // Into the vault's own balance: not a transfer between holders, no permission, no hook.
        ERC20._update(owner, address(this), shares);
        _escrowed[owner] += shares;

        (requestId,) = IRedemptionQueueV3(_queue).requestRedeem(owner, controller, shares, minDelay);
        if (key != bytes32(0)) _requestIdByKey[owner][key] = requestId;
        emit RedeemRequest(controller, owner, requestId, msg.sender, shares);

        // Settle what has matured, this request included when it had no wait. A failure there
        // leaves the request queued for the next pass.
        try IPoolCore(_poolCore).processRedemptions(AUTO_SETTLE_MAX_REQUESTS) {} catch {}
    }

    /// @dev Moves `shares` the vault holds for `owner` back to `owner`: no permission, no hook.
    function _releaseEscrow(address owner, uint256 shares) private {
        _escrowed[owner] -= shares;
        ERC20._update(address(this), owner, shares);
    }

    /// @dev The request `requestId` of this vault's tranche if `controller` controls it.
    function _findRequest(uint256 requestId, address controller)
        private
        view
        returns (IRedemptionQueueV3.RedeemRequestInfo memory r, bool found)
    {
        try IRedemptionQueueV3(_queue).getRequest(requestId) returns (IRedemptionQueueV3.RedeemRequestInfo memory info) {
            r = info;
            found = info.controller == controller && info.tranche == _tranche;
        } catch {}
    }

    function _checkControllerOrOperator(address controller) private view {
        if (msg.sender != controller && !_operators[controller][msg.sender]) {
            revert Unauthorized(msg.sender, VaultRoles.CONTROLLER_OR_OPERATOR);
        }
    }

    /// @dev The caller of a claim is the controller or its operator; an operator pays only the
    ///      controller or one of its payout sinks (invariant NTC-10).
    function _checkClaimer(address controller, address receiver) private view {
        _checkControllerOrOperator(controller);
        if (msg.sender != controller && receiver != controller && !_payoutSinks[controller][receiver]) {
            revert ReceiverNotAllowed(msg.sender, controller, receiver);
        }
    }

    // ------------------------------------------------------------------
    // Internal: ERC-20
    // ------------------------------------------------------------------

    /// @dev Every mint, burn and transfer between holders. A transfer needs both sides allowed
    ///      to hold shares (invariant ACL-1) and cannot reach the vault's own balance, which holds
    ///      request shares only (NTC-1). The moves of a request call `ERC20._update` directly.
    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0) && to != address(0)) {
            if (to == address(this)) revert ERC20InvalidReceiver(to);
            _checkHolder(from, VaultComplianceGate.TRANSFER_FROM);
            _checkHolder(to, VaultComplianceGate.TRANSFER_TO);
        }
        _notifyHook(from, to, value);
        super._update(from, to, value);
    }

    function _checkHolder(address account, uint8 gate) private view {
        (bool allowed, uint8 reason) = IDepositPermissions(_depositPermissions).checkHolder(account);
        if (!allowed) revert ComplianceRejected(account, gate, reason, _docVersion());
    }

    /// @dev Tells the reward hook of a balance change before it happens (invariant RWD-4).
    function _notifyHook(address from, address to, uint256 value) private {
        address hook = _rewardHook;
        if (hook != address(0) && value != 0) IRewardHook(hook).onShareBalanceChanged(from, to, value);
    }

    function _permit(address owner, address spender, uint256 value, uint256 deadline, bytes memory signature)
        private
    {
        if (block.timestamp > deadline) revert DeadlineExpired(deadline, block.timestamp);
        bytes32 structHash = keccak256(abi.encode(PERMIT_TYPEHASH, owner, spender, value, _useNonce(owner), deadline));
        bytes32 digest = MessageHashUtils.toTypedDataHash(DOMAIN_SEPARATOR(), structHash);
        if (!SignatureChecker.isValidSignatureNow(owner, digest, signature)) revert InvalidSignature(owner);
        _approve(owner, spender, value);
    }

    function _settings() private view returns (IPoolSettings) {
        return IPoolSettings(IPoolCore(_poolCore).settings());
    }
}
