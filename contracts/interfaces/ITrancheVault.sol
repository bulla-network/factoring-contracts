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
///         Invariants: docs/v3/invariants.md.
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
///      `previewDeposit(a)`   Shares for `a` assets, after the entry fee, rounded down. No reward distributor:
///                            priced against realized capital plus the tranche's accrued profits.
///                            With one: against realized capital only.
///      `previewMint(s)`      Assets needed for `s` shares at the same price as `previewDeposit`,
///                            rounded up. This is the marketplace ceiling (plan section 8.4).
///      `convertToShares` / `convertToAssets`  Realized share price, no fees, rounded down.
///      `deposit(a, r)`       Synchronous. The deposit must pass
///                            `depositPermissions.isDepositAllowed(caller, r, a)`
///                            (`ComplianceRejected`). Transfers `a` assets from the caller to PoolCore.
///      `mint(s, r)`          Disabled, as in V2.2. Reverts
///                            `FunctionNotSupported(mint.selector)`; `maxMint` returns 0.
///      `redeem(s, r, o)` / `withdraw(a, r, o)`
///                            Instant path, all or revert: `maxRedeem` stays honest and a
///                            zero-notice pool works as a plain ERC-4626 vault. An exit that cannot
///                            be paid at once is queued with `requestRedeem`, which also works with
///                            a zero notice period. Succeeds only when the whole amount can be
///                            requested, settled and claimed in this call: `noticePeriod == 0`, no
///                            earlier matured request is waiting and liquidity covers it. Otherwise
///                            reverts with OpenZeppelin's `ERC4626ExceededMaxRedeem(owner, shares,
///                            max)` / `ERC4626ExceededMaxWithdraw(owner, assets, max)`. Nothing is
///                            queued: use `requestRedeem` for that. Authorization and receiver rules
///                            are those of `requestRedeem` followed by `claimRedeem`.
///      `maxRedeem(o)` / `maxWithdraw(o)`
///                            The largest amount the instant path accepts for `o` now; 0 whenever
///                            `noticePeriod != 0` or `o` fails `redeemPermissions`.
///      `maxDeposit(r)`       0 when `depositPermissions.isAllowed(r)` is false or the pool is closed
///                            (`IPoolCore.closed`), otherwise `type(uint256).max`.
///
///      ---- Relation to ERC-7540 ---------------------------------------------------------------
///      The request, operator and view functions below have the exact ERC-7540 signatures and
///      events. PROVISIONAL(G1): three behaviours the plan requires are not allowed by ERC-7540
///      for an asynchronous redemption vault; the plan's behaviours win and this vault does not
///      report the ERC-7540 async-redeem interface id.
///      1. `previewRedeem` / `previewWithdraw` return a price; ERC-7540 says they MUST revert.
///      2. Queued shares stay in `balanceOf(owner)` under `lockedShares[owner]`; ERC-7540 says
///         shares MUST leave the owner's custody at `requestRedeem`.
///      3. Proceeds are claimed per request with `claimRedeem(requestId, receiver)`; ERC-7540 claims
///         through `redeem` / `withdraw` per controller and defines no claim by request id.
///      `supportsInterface` returns true for ERC-165 (0x01ffc9a7), the ERC-7540 operator interface
///      (0xe3bc4e65) and ERC-7575 (0x2f0a18c5), and false for ERC-7540 async redeem (0x620ee8e4).
interface ITrancheVault is IERC4626, IERC20Permit, IERC5267, IERC165, IV3Errors {
    // ------------------------------------------------------------------
    // Errors (generic errors: IV3Errors; ERC-20 / ERC-4626 errors: OpenZeppelin IERC20Errors, ERC4626)
    // ------------------------------------------------------------------

    /// @notice `account` failed a permissions check.
    /// @param account The rejected account. For a refused deposit, the receiver.
    /// @param reasonCode A `VaultComplianceReason` code: which gate failed and in which role.
    ///        PROVISIONAL(G9): the plan asks for compliance reason codes, but a permissions
    ///        contract answers with a bool and no reason, so the code names the failed gate
    ///        and cannot tell a sanctions hit from a missing KYC or an amount over a cap.
    /// @param requiredDocVersion The agreement version the permissions contract requires for this
    ///        vault, when the contract exposes `poolDocumentVersion(address)`; otherwise 0.
    error ComplianceRejected(address account, uint8 reasonCode, uint256 requiredDocVersion);

    /// @notice A deadline or signature expiry has passed.
    error DeadlineExpired(uint256 deadline, uint256 nowTs);

    /// @notice The function exists for interface compatibility but is disabled.
    error FunctionNotSupported(bytes4 selector);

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

    /// @notice Contract notified on every share balance change, or zero when the pool has no reward
    ///         distributor. Immutable.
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
    // Operators (ERC-7540; plan sections 8.2 and 11.1)
    // ------------------------------------------------------------------

    /// @notice ERC-7540. Whether `operator` may act for `controller`.
    function isOperator(address controller, address operator) external view returns (bool status);

    /// @notice ERC-7540. Approves or revokes `operator` for the caller. Always returns true.
    /// @dev An operator can request, cancel and claim for the caller. What it claims is paid to
    ///      the caller and to no one else, and it can never name a controller other than the
    ///      caller. There is no list of other addresses an operator may pay.
    function setOperator(address operator, bool approved) external returns (bool success);

    // ------------------------------------------------------------------
    // Redemption requests
    // ------------------------------------------------------------------

    /// @notice ERC-7540. Requests redemption of `shares` of `owner`, maturing after the pool's
    ///         notice period. Same as the five-argument overload with `minDelay == 0` and no
    ///         idempotency key.
    function requestRedeem(uint256 shares, address controller, address owner) external returns (uint256 requestId);

    /// @notice Requests redemption of `shares` of `owner`.
    /// @dev Authorization: the caller is `owner`, or an operator of `owner`, or holds an ERC-20
    ///      allowance from `owner` of at least `shares` (which is consumed), otherwise
    ///      `Unauthorized(caller, VaultRoles.OWNER_OR_OPERATOR)`. A caller other than `owner` must pass
    ///      `controller == owner` (`ControllerMustBeOwner`). The caller and `owner` must pass
    ///      `redeemPermissions` (`ComplianceRejected`).
    ///
    ///      Effects: `lockedShares[owner] += shares` (reverts `InsufficientUnlockedShares` if `owner`
    ///      has fewer unlocked shares); the queue records the request, which waits for the longer
    ///      of the notice period and `minDelay` (`IRedemptionQueueV3.requestRedeem` gives the
    ///      exact `matureAt`); emits `RedeemRequest`.
    ///      No reward hook call is made: balances do not change. The call then settles matured
    ///      requests, so with `noticePeriod == 0`, liquidity and nothing queued ahead, the request is
    ///      claimable when this returns.
    /// @param shares Shares to redeem. Non-zero.
    /// @param controller Account that will control the request: it can cancel and claim.
    /// @param owner Account whose shares are locked.
    /// @param minDelay Shortest time, in seconds from the block of this call, the caller wants
    ///        the shares to stay locked before they can settle (0 for none). It does not add to
    ///        the notice period: the request waits for the longer of the two. It is a duration,
    ///        not a date, so a caller who wants 30 days passes 30 days whenever the transaction
    ///        lands. Reverts in the queue if above its `maxUnlockHorizon`.
    /// @param idempotencyKey Client-chosen key, or zero for none. A non-zero key can be used once per
    ///        `owner` (`DuplicateRequest`), so a retried transaction cannot lock shares twice.
    ///        PROVISIONAL(G24): the plan asks for "idempotency keys / replay-safe EIP-712 nonces";
    ///        V3.0 has no signed-request path, so only the key exists.
    /// @return requestId The new request's id. Ids are unique per pool and never zero.
    function requestRedeem(
        uint256 shares,
        address controller,
        address owner,
        uint64 minDelay,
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
    ///      (`Unauthorized(caller, VaultRoles.CONTROLLER_OR_OPERATOR)`). Works before and after maturity, as
    ///      long as shares remain unsettled. Proceeds already settled stay claimable. This is not
    ///      the asynchronous cancel of draft ERC-7887, which has a different signature.
    /// @return sharesUnlocked Shares released from `lockedShares[owner]`.
    function cancelRedeemRequest(uint256 requestId) external returns (uint256 sharesUnlocked);

    /// @notice Pulls the settled proceeds of a request to `receiver`.
    /// @dev Caller must be the request's controller or an operator of the controller. When the
    ///      caller is not the controller, `receiver` must be the controller
    ///      (`ReceiverNotAllowed`). The controller and `receiver` must pass
    ///      `redeemPermissions` (`ComplianceRejected`); the proceeds stay claimable until they do.
    ///      V2.2 checks a redemption's owner and receiver at payout. V3 has no receiver until the
    ///      claim, so the owner is checked at settlement and the receiver at the claim.
    ///      The queue reverts `NothingToClaim` if nothing is settled, or `NoticeNotMatured` if the
    ///      request has not matured.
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
    // Switching from Senior to Junior
    // ------------------------------------------------------------------

    /// @notice Converts `shares` unlocked Senior shares of the caller into Junior shares for
    ///         `receiver`, in one call and with no notice period. Exists on the Senior vault only.
    /// @dev No asset is paid out: capital moves from the Senior tranche to the Junior tranche
    ///      (`IPoolCore.switchTranche`). That adds first-loss cover and lowers nothing a borrower
    ///      relies on, which is why it needs no notice. The other direction does not exist: an
    ///      investor leaves Junior only with `requestRedeem` and the notice period.
    ///
    ///      Price. The Senior shares are valued at the realized share price with no exit fee
    ///      (`convertToAssets(shares)`, rounded down). That value is put into the Junior vault
    ///      exactly as a deposit of the same amount would be: at the Junior deposit price, less
    ///      the Junior entry fee (the Junior vault's `previewDeposit`).
    ///
    ///      Checks. The switch must pass the Junior vault's deposit permissions for the value
    ///      moved, `isDepositAllowed(caller, receiver, assets)` (`ComplianceRejected`). Reverts `InsufficientUnlockedShares` when the caller holds
    ///      fewer unlocked shares, `SlippageExceeded` when fewer than `minJuniorSharesOut` would
    ///      be minted, `IPoolCore.PoolIsClosed` in a closed pool,
    ///      `IPoolCore.TrancheNotConfigured` in a single-tranche pool, and
    ///      `FunctionNotSupported(switchToJunior.selector)` on a Junior vault.
    ///
    ///      Burns the Senior shares and mints the Junior shares, each with its reward hook call.
    /// @param shares Senior shares of the caller to convert. Non-zero.
    /// @param receiver Account that receives the Junior shares.
    /// @param minJuniorSharesOut Fewest Junior shares the caller accepts.
    /// @return juniorShares Junior shares minted to `receiver`.
    function switchToJunior(uint256 shares, address receiver, uint256 minJuniorSharesOut)
        external
        returns (uint256 juniorShares);

    // ------------------------------------------------------------------
    // Share approvals by signature (plan section 11.3)
    // ------------------------------------------------------------------

    /// @notice EIP-2612 approval with an arbitrary-length signature, for ERC-1271 accounts whose
    ///         signatures are not 65 bytes. The `(v, r, s)` overload inherited from `IERC20Permit`
    ///         verifies through the same `SignatureChecker` path.
    /// @dev The signature is checked against the named `owner` with OpenZeppelin `SignatureChecker`
    ///      (ECDSA for an EOA, ERC-1271 for a contract) at the moment of use; the signer is never
    ///      recovered. The EIP-712 domain is built from `address(this)` and `block.chainid`, not
    ///      cached in an implementation immutable, because every vault is a clone. Reverts
    ///      `DeadlineExpired` or `InvalidSignature(owner)` (invariant ACL-17).
    function permit(address owner, address spender, uint256 value, uint256 deadline, bytes calldata signature)
        external;

    // ------------------------------------------------------------------
    // Compliance and fees
    // ------------------------------------------------------------------

    /// @notice Permissions contract (`IDepositPermissions`) asked about every deposit and every
    ///         switch into this vault, with the amount, and about both sides of every transfer.
    function depositPermissions() external view returns (address);

    /// @notice Permissions contract checked on requests, settlements and claims.
    function redeemPermissions() external view returns (address);

    /// @notice `depositPermissions.isDepositAllowed(caller, receiver, assets)`, called as this
    ///         vault: whether a deposit of `assets` by `caller` for `receiver` would pass.
    ///         Permissions contracts that key their rules by caller see this vault's address as
    ///         the pool.
    function isDepositAllowed(address caller, address receiver, uint256 assets) external view returns (bool);

    /// @notice `depositPermissions.isAllowed(account)`, called as this vault: what a share
    ///         transfer checks for each of its two sides.
    function isHolderAllowed(address account) external view returns (bool);

    /// @notice `redeemPermissions.isAllowed(account)`, called as this vault.
    function isRedeemAllowed(address account) external view returns (bool);

    /// @notice Entry and exit fees in bps. Both default to 0 and are bounded by the pool's `maxFeeBps`.
    /// @dev Fees are paid in the pool asset, never in shares. The entry fee is taken out of the
    ///      assets deposited: the depositor receives shares for the rest. The exit fee is taken out
    ///      of the assets a settlement produces: every settled share is burned and the request's
    ///      claim is their value less the fee. A fee rounds up, so what the investor receives rounds
    ///      down. PoolCore credits each fee to the fee escrow in the call that charges it, split
    ///      between the pool roles `Payees.PROTOCOL_FEE` and `Payees.ADMIN_FEE`
    ///      (`IPoolCore.recordDeposit`, `IPoolCore.settleRequest`). No fee recipient ever holds
    ///      shares because of a fee.
    function feeConfig() external view returns (uint16 entryFeeBps, uint16 exitFeeBps);

    /// @notice Sets the entry and exit fees. Pool owner only. Each bounded by `maxFeeBps`
    ///         (`ParameterOutOfBounds`).
    function setFees(uint16 entryFeeBps, uint16 exitFeeBps) external;

    /// @notice Replaces the deposit permissions contract. Pool owner only. Non-zero. It must
    ///         implement `IDepositPermissions`; a V2.2 `Permissions` contract goes behind the
    ///         adapter described there.
    function setDepositPermissions(address newDepositPermissions) external;

    /// @notice Replaces the redeem permissions contract. Pool owner only. Non-zero.
    function setRedeemPermissions(address newRedeemPermissions) external;

    // ------------------------------------------------------------------
    // PoolCore calls
    // ------------------------------------------------------------------

    /// @notice Burns locked shares of `owner` at settlement. PoolCore only.
    /// @dev Lowers `lockedShares[owner]` by `shares` and burns all of them; the exit fee is taken
    ///      in assets by PoolCore. This is the only path that reduces `balanceOf(owner)` below
    ///      what the lock check would allow (invariant NTC-2). Notifies the reward hook like any
    ///      other burn.
    function burnForSettlement(address owner, uint256 shares) external;

    /// @notice Mints to `receiver` the shares a deposit of `assets` by `account` would mint,
    ///         without pulling any asset. PoolCore only, and only on the Junior vault, inside
    ///         `IPoolCore.switchTranche`.
    /// @dev Applies the same deposit permission check, deposit price and entry fee as `deposit`.
    /// @return shares Junior shares minted.
    /// @return feeAssets Entry fee inside `assets`, which PoolCore credits to the fee escrow.
    function mintForSwitch(address account, address receiver, uint256 assets)
        external
        returns (uint256 shares, uint256 feeAssets);

    /// @notice Lowers `lockedShares[owner]` by `shares` without burning, when the queue cancels a
    ///         request at settlement because the owner lost redeem permission. PoolCore only.
    function releaseLocked(address owner, uint256 shares) external;
}

/// @notice `reasonCode` values of `ITrancheVault.ComplianceRejected`: the gate that failed and the
///         role of the rejected account. Another module that raises compliance errors declares its
///         own codes.
library VaultComplianceReason {
    /// @dev The deposit or the switch as a whole (caller, receiver, amount) was refused.
    uint8 internal constant DEPOSIT = 1;
    uint8 internal constant REDEEM_CALLER = 2;
    uint8 internal constant REDEEM_OWNER = 3;
    uint8 internal constant REDEEM_RECEIVER = 4;
    uint8 internal constant TRANSFER_FROM = 5;
    uint8 internal constant TRANSFER_TO = 6;
}

/// @notice Role ids the vault names in `IV3Errors.Unauthorized`.
library VaultRoles {
    /// @dev The request's controller, or an operator the controller approved.
    bytes32 internal constant CONTROLLER_OR_OPERATOR = "CONTROLLER_OR_OPERATOR";
    /// @dev The share owner, an operator the owner approved, or a spender with allowance.
    bytes32 internal constant OWNER_OR_OPERATOR = "OWNER_OR_OPERATOR";
}
