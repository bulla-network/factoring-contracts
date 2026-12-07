// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IERC5267} from "@openzeppelin/contracts/interfaces/IERC5267.sol";
import {IV3Errors} from "./IV3Errors.sol";
import {Tranche} from "./V3Types.sol";

/// @title ITrancheVault
/// @notice Share token of one tranche of a V3 pool: a non-rebasing ERC-20 with an ERC-4626 deposit
///         side, an asynchronous redemption side shaped after ERC-7540, and in-place escrow of
///         queued shares. It holds no assets; custody and pricing inputs are on PoolCore.
///         Spec: docs/v3/README.md.
/// @dev One vault per tranche, deployed as an EIP-1167 clone. This is the only contract an investor,
///      feeder vault, marketplace or agent calls to deposit, request, cancel and claim.
///
///      ---- ERC-4626 functions: V3 semantics -------------------------------------------------
///      `totalAssets()`       The tranche's realized capital (`IPoolCore.trancheCapital`). V2.2
///                            returned liquid assets only; that figure is `IPoolCore.availableLiquidity`.
///      `previewRedeem(s)`    Assets for `s` shares at the realized share price, after the exit fee,
///                            rounded down. Excludes accrued, unrealized interest. This is the price
///                            used at settlement and the marketplace floor (plan section 8.4).
///      `previewWithdraw(a)`  Shares needed for `a` assets at the realized price, after the exit fee,
///                            rounded up.
///      `previewDeposit(a)`   Shares for `a` assets, after the entry fee, rounded down. ACCUMULATING:
///                            priced against realized capital plus the tranche's accrued profits.
///                            DISTRIBUTING: against realized capital only.
///      `previewMint(s)`      Assets needed for `s` shares at the same price as `previewDeposit`,
///                            rounded up. This is the marketplace ceiling (plan section 8.4).
///      `convertToShares` / `convertToAssets`  Realized share price, no fees, rounded down.
///      `deposit(a, r)`       Synchronous. Caller and receiver must pass `depositPermissions`
///                            (`ComplianceRejected`). Transfers `a` assets from the caller to PoolCore.
///      `mint(s, r)`          PROVISIONAL(D4): disabled, as in V2.2. Reverts
///                            `FunctionNotSupported(mint.selector)`; `maxMint` returns 0.
///      `redeem(s, r, o)` / `withdraw(a, r, o)`
///                            Instant path, PROVISIONAL(G2). Succeeds only when the whole amount can
///                            be requested, settled and claimed in this call: `noticePeriod == 0`, no
///                            earlier matured request is waiting and liquidity covers it. Otherwise
///                            reverts with OpenZeppelin's `ERC4626ExceededMaxRedeem(owner, shares,
///                            max)` / `ERC4626ExceededMaxWithdraw(owner, assets, max)`. Nothing is
///                            queued: use `requestRedeem` for that. Authorization and receiver rules
///                            are those of `requestRedeem` followed by `claimRedeem`.
///      `maxRedeem(o)` / `maxWithdraw(o)`
///                            The largest amount the instant path accepts for `o` now; 0 whenever
///                            `noticePeriod != 0` or `o` fails `redeemPermissions`.
///      `maxDeposit(r)`       0 when `r` fails `depositPermissions` or the tranche is wiped out,
///                            otherwise `type(uint256).max`.
///
///      ---- Relation to ERC-7540, PROVISIONAL(G1) ----------------------------------------------
///      The request, operator and view functions below have the exact ERC-7540 signatures and
///      events. Three behaviours the plan requires are not allowed by ERC-7540 for an asynchronous
///      redemption vault, so this vault does not report the ERC-7540 async-redeem interface id:
///      1. `previewRedeem` / `previewWithdraw` return a price; ERC-7540 says they MUST revert.
///      2. Queued shares stay in `balanceOf(owner)` under `lockedShares[owner]`; ERC-7540 says
///         shares MUST leave the owner's custody at `requestRedeem`.
///      3. Proceeds are claimed per request with `claimRedeem(requestId, receiver)`; ERC-7540 claims
///         through `redeem` / `withdraw` per controller and defines no claim by request id.
///      `supportsInterface` returns true for ERC-165 (0x01ffc9a7), the ERC-7540 operator interface
///      (0xe3bc4e65) and ERC-7575 (0x2f0a18c5), and false for ERC-7540 async redeem (0x620ee8e4).
interface ITrancheVault is IERC4626, IERC20Permit, IERC5267, IERC165, IV3Errors {
    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice What a fee-share issue was charged for.
    enum FeeKind {
        ENTRY,
        EXIT,
        IDLE_PERFORMANCE
    }

    // ------------------------------------------------------------------
    // Errors (shared errors: IV3Errors; ERC-20 / ERC-4626 errors: OpenZeppelin IERC20Errors, ERC4626)
    // ------------------------------------------------------------------

    /// @notice A transfer, burn or new request needs more shares than `owner` holds unlocked.
    /// @param unlocked `balanceOf(owner) - lockedShares(owner)`.
    error InsufficientUnlockedShares(address owner, uint256 requested, uint256 unlocked);

    /// @notice A caller acting for `owner` tried to name a controller other than `owner`.
    error ControllerMustBeOwner(address caller, address owner, address controller);

    /// @notice `owner` already used this idempotency key; the earlier request is `existingRequestId`.
    error DuplicateRequest(address owner, bytes32 idempotencyKey, uint256 existingRequestId);

    /// @notice A bounded deposit would mint fewer than `bound` shares.
    error SlippageExceeded(uint256 actual, uint256 bound);

    /// @notice The signature does not verify for `signer` (EOA or ERC-1271).
    error InvalidSignature(address signer);

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice ERC-7540. A redemption request was submitted.
    event RedeemRequest(
        address indexed controller, address indexed owner, uint256 indexed requestId, address sender, uint256 shares
    );

    /// @notice ERC-7540. `controller` approved or revoked `operator`.
    event OperatorSet(address indexed controller, address indexed operator, bool approved);

    /// @notice `principal` allowed or disallowed `sink` as a payout receiver for its operators.
    event PayoutSinkSet(address indexed principal, address indexed sink, bool allowed);

    /// @notice Fee shares were issued to `recipient`: minted (ENTRY, IDLE_PERFORMANCE) or kept from
    ///         a settlement burn (EXIT).
    event FeeSharesIssued(address indexed recipient, FeeKind indexed kind, uint256 shares);

    event FeesChanged(uint16 entryFeeBps, uint16 exitFeeBps);
    event DepositPermissionsChanged(address newAddress);
    event RedeemPermissionsChanged(address newAddress);

    // ------------------------------------------------------------------
    // Wiring views
    // ------------------------------------------------------------------

    /// @notice The pool's PoolCore. Immutable.
    function poolCore() external view returns (address);

    /// @notice The pool's redemption queue. Immutable.
    function queue() external view returns (address);

    /// @notice Which tranche this vault is. Immutable.
    function tranche() external view returns (Tranche);

    /// @notice ERC-7575. The share token, which is this contract.
    function share() external view returns (address);

    /// @notice Contract notified on every share balance change, or zero in ACCUMULATING mode. Immutable.
    function rewardHook() external view returns (address);

    // ------------------------------------------------------------------
    // In-place escrow (plan section 4.1)
    // ------------------------------------------------------------------

    /// @notice Shares of `owner` committed to unsettled redemption requests. They stay in
    ///         `balanceOf(owner)`, keep earning, and cannot be transferred or requested again.
    function lockedShares(address owner) external view returns (uint256);

    /// @notice Sum of `lockedShares` over all owners.
    function totalLockedShares() external view returns (uint256);

    // ------------------------------------------------------------------
    // Operators and payout sinks (ERC-7540 operators; plan sections 8.2 and 11.1)
    // ------------------------------------------------------------------

    /// @notice ERC-7540. Whether `operator` may act for `controller`.
    function isOperator(address controller, address operator) external view returns (bool status);

    /// @notice ERC-7540. Approves or revokes `operator` for the caller. Always returns true.
    /// @dev An operator can request, cancel and claim for the caller, and claim rewards for the
    ///      caller on the RewardDistributor. It can never choose a receiver other than the caller or
    ///      one of the caller's payout sinks, and never a controller other than the caller.
    function setOperator(address operator, bool approved) external returns (bool success);

    /// @notice Whether `principal` allowlisted `sink` as a receiver its operators may pay out to.
    function isPayoutSink(address principal, address sink) external view returns (bool);

    /// @notice Allows or disallows `sink` (for example an AutoCompounder or CollateralPositionProxy)
    ///         as a receiver for the caller's operators.
    function setPayoutSink(address sink, bool allowed) external;

    // ------------------------------------------------------------------
    // Redemption requests
    // ------------------------------------------------------------------

    /// @notice ERC-7540. Requests redemption of `shares` of `owner`, maturing after the pool's
    ///         notice period. Same as the five-argument overload with `minUnlockAt == 0` and no
    ///         idempotency key.
    function requestRedeem(uint256 shares, address controller, address owner) external returns (uint256 requestId);

    /// @notice Requests redemption of `shares` of `owner`.
    /// @dev Authorization: the caller is `owner`, or an operator of `owner`, or holds an ERC-20
    ///      allowance from `owner` of at least `shares` (which is consumed), otherwise
    ///      `Unauthorized(caller, OWNER_OR_OPERATOR)`. A caller other than `owner` must pass
    ///      `controller == owner` (`ControllerMustBeOwner`). The caller and `owner` must pass
    ///      `redeemPermissions` (`ComplianceRejected`).
    ///
    ///      Effects: `lockedShares[owner] += shares` (reverts `InsufficientUnlockedShares` if `owner`
    ///      has fewer unlocked shares); the queue records the request with
    ///      `matureAt = max(block.timestamp + noticePeriod, minUnlockAt)`; emits `RedeemRequest`.
    ///      No reward hook call is made: balances do not change. The call then settles matured
    ///      requests, so with `noticePeriod == 0`, liquidity and nothing queued ahead, the request is
    ///      claimable when this returns.
    /// @param shares Shares to redeem. Non-zero.
    /// @param controller Account that will control the request: it can cancel and claim.
    /// @param owner Account whose shares are locked.
    /// @param minUnlockAt Earliest maturity the caller wants (0 for none). Does not stack with the
    ///        notice period. Reverts in the queue if beyond its maximum horizon.
    /// @param idempotencyKey Client-chosen key, or zero for none. A non-zero key can be used once per
    ///        `owner` (`DuplicateRequest`), so a retried transaction cannot lock shares twice.
    ///        PROVISIONAL(G24).
    /// @return requestId The new request's id. Ids are unique per pool and never zero.
    function requestRedeem(
        uint256 shares,
        address controller,
        address owner,
        uint64 minUnlockAt,
        bytes32 idempotencyKey
    ) external returns (uint256 requestId);

    /// @notice The request id `owner` created with `idempotencyKey`, or 0.
    function requestIdByKey(address owner, bytes32 idempotencyKey) external view returns (uint256 requestId);

    /// @notice ERC-7540. Shares of request `requestId` still locked and unsettled, if `controller`
    ///         controls it; otherwise 0.
    function pendingRedeemRequest(uint256 requestId, address controller) external view returns (uint256 shares);

    /// @notice ERC-7540. Shares of request `requestId` already settled whose proceeds are unclaimed,
    ///         if `controller` controls it; otherwise 0. The proceeds are `IPoolCore.pendingClaims`.
    function claimableRedeemRequest(uint256 requestId, address controller) external view returns (uint256 shares);

    /// @notice Cancels the unsettled part of a request and unlocks its shares at once (plan
    ///         sections 4.1 and 8.1).
    /// @dev Caller must be the request's controller or an operator of the controller
    ///      (`Unauthorized(caller, CONTROLLER_OR_OPERATOR)`). Works before and after maturity, as
    ///      long as shares remain unsettled. Proceeds already settled stay claimable. This is not
    ///      the asynchronous cancel of draft ERC-7887, which has a different signature.
    /// @return sharesUnlocked Shares released from `lockedShares[owner]`.
    function cancelRedeemRequest(uint256 requestId) external returns (uint256 sharesUnlocked);

    /// @notice Pulls the settled proceeds of a request to `receiver`.
    /// @dev Caller must be the request's controller or an operator of the controller. When the
    ///      caller is not the controller, `receiver` must be the controller or one of the
    ///      controller's payout sinks (`ReceiverNotAllowed`). The controller and `receiver` must pass
    ///      `redeemPermissions` (`ComplianceRejected`); the proceeds stay claimable until they do
    ///      (PROVISIONAL(G15)).
    ///      Reverts `NothingToClaim` if nothing is settled.
    /// @return assets Assets transferred to `receiver`.
    function claimRedeem(uint256 requestId, address receiver) external returns (uint256 assets);

    // ------------------------------------------------------------------
    // Bounded and single-transaction deposits (plan section 11.5)
    // ------------------------------------------------------------------

    /// @notice `deposit(assets, receiver)` that reverts `SlippageExceeded` if it would mint fewer
    ///         than `minSharesOut` shares, and `DeadlineExpired` after `deadline`.
    function deposit(uint256 assets, address receiver, uint256 minSharesOut, uint256 deadline)
        external
        returns (uint256 shares);

    /// @notice Bounded deposit preceded by an EIP-2612 `permit` on the asset, so an EOA needs no
    ///         separate approval transaction.
    /// @dev The asset's `permit` is attempted and its failure ignored when the allowance is already
    ///      sufficient, so a front-run permit cannot block the deposit. Smart accounts batch
    ///      `approve` and `deposit` themselves and do not need this function.
    function depositWithPermit(
        uint256 assets,
        address receiver,
        uint256 minSharesOut,
        uint256 deadline,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external returns (uint256 shares);

    // ------------------------------------------------------------------
    // Share approvals by signature (docs/v3/signature-policy.md)
    // ------------------------------------------------------------------

    /// @notice EIP-2612 approval with an arbitrary-length signature, for ERC-1271 accounts whose
    ///         signatures are not 65 bytes. The `(v, r, s)` overload inherited from `IERC20Permit`
    ///         verifies through the same `SignatureChecker` path.
    function permit(address owner, address spender, uint256 value, uint256 deadline, bytes calldata signature)
        external;

    // ------------------------------------------------------------------
    // Compliance and fees
    // ------------------------------------------------------------------

    /// @notice Permissions contract checked on deposits and on both sides of every transfer.
    function depositPermissions() external view returns (address);

    /// @notice Permissions contract checked on requests, settlements and claims.
    function redeemPermissions() external view returns (address);

    /// @notice `depositPermissions.isAllowed(account)`, called as this vault. Permissions contracts
    ///         that key their rules by caller (the agreement version of ComplianceDepositPermissions)
    ///         see this vault's address as the pool.
    function isDepositAllowed(address account) external view returns (bool);

    /// @notice `redeemPermissions.isAllowed(account)`, called as this vault.
    function isRedeemAllowed(address account) external view returns (bool);

    /// @notice Entry and exit fees in bps. Both default to 0 and are bounded by the pool's `maxFeeBps`.
    /// @dev Fees are paid in shares to `IPoolCore.adminFeeRecipient` and move no assets: the entry
    ///      fee is minted out of the depositor's shares, the exit fee is kept from the settlement
    ///      burn. PROVISIONAL(G8): the plan does not name the recipient of these fees.
    function feeConfig() external view returns (uint16 entryFeeBps, uint16 exitFeeBps);

    /// @notice Sets the entry and exit fees. Pool owner only. Each bounded by `maxFeeBps`
    ///         (`ParameterOutOfBounds`).
    function setFees(uint16 entryFeeBps, uint16 exitFeeBps) external;

    /// @notice Replaces the deposit permissions contract. Pool owner only. Non-zero.
    function setDepositPermissions(address newDepositPermissions) external;

    /// @notice Replaces the redeem permissions contract. Pool owner only. Non-zero.
    function setRedeemPermissions(address newRedeemPermissions) external;

    // ------------------------------------------------------------------
    // PoolCore calls
    // ------------------------------------------------------------------

    /// @notice Burns locked shares of `owner` at settlement. PoolCore only.
    /// @dev Lowers `lockedShares[owner]` by `shares`. Transfers `exitFeeBps` of them to
    ///      `adminFeeRecipient` and burns the rest. This is the only path that reduces
    ///      `balanceOf(owner)` below what the lock check would allow (invariant NTC-2). Notifies the
    ///      reward hook like any other burn or transfer.
    /// @return sharesBurned Shares burned.
    /// @return feeShares Shares transferred to the fee recipient. `sharesBurned + feeShares == shares`.
    function burnForSettlement(address owner, uint256 shares)
        external
        returns (uint256 sharesBurned, uint256 feeShares);

    /// @notice Lowers `lockedShares[owner]` by `shares` without burning, when the queue cancels a
    ///         request at settlement because the owner lost redeem permission. PoolCore only.
    function releaseLocked(address owner, uint256 shares) external;

    /// @notice Mints fee shares to `recipient` for the idle performance fee. PoolCore only.
    function mintFeeShares(address recipient, uint256 shares) external;
}
