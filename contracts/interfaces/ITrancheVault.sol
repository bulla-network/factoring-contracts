// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {IERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Permit.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IERC5267} from "@openzeppelin/contracts/interfaces/IERC5267.sol";
import {IV3Errors} from "./IV3Errors.sol";
import {Tranche} from "./V3Types.sol";

/// @title ITrancheVault
/// @notice Share token of one tranche of a V3 pool: a non-rebasing ERC-20 with a synchronous
///         ERC-4626 deposit side and an asynchronous redemption side that complies with
///         ERC-7540. It holds the shares of unsettled requests (to redeem, or to switch
///         tranche) and no assets; custody of assets and pricing inputs are on PoolCore.
///         Invariants: docs/v3/invariants.md.
/// @dev One vault per tranche, deployed as an EIP-1167 clone. This is the only contract an investor,
///      feeder vault, marketplace or agent calls to deposit, request, cancel and claim.
///
///      ---- Deposits: ERC-4626, synchronous ---------------------------------------------------
///      `totalAssets()`       The tranche's realized capital (`IPoolCore.trancheCapital`). V2.2
///                            returned liquid assets only; that figure is `IPoolCore.availableLiquidity`.
///      `convertToShares` / `convertToAssets`  Realized share price, no fees, rounded down. They
///                            never revert: this is the share price on chain.
///      `previewDeposit(a)`   Shares a deposit of `a` assets made now would mint. First the
///                            deposit's own shares: `a` after the entry fee, at the deposit
///                            price, rounded down. No reward distributor: the deposit price
///                            is against realized capital plus the tranche's accrued profits
///                            plus its expected recovery. With one: against realized capital
///                            plus its expected recovery, and the depositor's share of accrued
///                            interest is held back from its rewards (invariant RWD-12). A
///                            tranche is left as if no loss came back, and entered at the
///                            part of its losses the pool still counts as coming back
///                            (`IPoolCore.expectedRecovery`; `IPoolCore.unrecoveredLoss`,
///                            "Two prices"). Then the
///                            cover shares the deposit would
///                            earn for the funding demands it would fill
///                            (`IDemandBook.previewCoverShares`): none when no demand is open.
///      `previewMint(s)`      Assets needed for `s` shares at the price of a deposit's own
///                            shares, rounded up, with no cover: `mint` is disabled and fills
///                            no demand. This is the marketplace ceiling (plan section 8.4).
///      `deposit(a, r)`       Synchronous. The deposit must pass
///                            `depositPermissions.checkDeposit(caller, r, a)`
///                            (`ComplianceRejected`). Transfers `a` assets from the caller to PoolCore.
///                            A deposit that brings the capital a funding demand was waiting
///                            for funds it in the same call, with nothing more to send, and
///                            earns cover shares, minted to `r` on top (`IDemandBook.postDemand`).
///                            `deposit` returns, and `Deposit` carries, the deposit's shares
///                            plus the cover shares, and `previewDeposit` includes them. A
///                            demand whose module says the funding would fail
///                            (`ICreditModule.previewFillDemand`) is removed and gives no
///                            cover. A fill that fails after its module said it would go
///                            through reverts the deposit, so a deposit never mints less
///                            than was previewed for that reason (`IDemandBook.postDemand`).
///      `mint(s, r)`          Disabled, as in V2.2. Reverts
///                            `FunctionNotSupported(mint.selector)`; `maxMint` returns 0.
///      `maxDeposit(r)`       0 when `depositPermissions.checkHolder(r)` refuses, when the
///                            tranche cannot be priced (`IPoolCore.TrancheHasNoValue`) or,
///                            on a Senior vault, while the Senior tranche is not open
///                            (`IPoolSettings.seniorOpen`); otherwise `type(uint256).max`. A
///                            deposit into a Senior vault that is not open reverts
///                            `IPoolCore.TrancheNotOpen`.
///
///      ---- Redemptions: ERC-7540, asynchronous ------------------------------------------------
///      Redemptions follow ERC-7540 in full. `supportsInterface` returns true for ERC-165
///      (0x01ffc9a7), the ERC-7540 operator interface (0xe3bc4e65), ERC-7540 asynchronous
///      redemption (0x620ee8e4) and ERC-7575 (0x2f0a18c5). An exit has three steps:
///      1. Request. `requestRedeem` moves the shares out of the owner's balance into the vault's
///         own (`balanceOf(address(this))`), where they stay until they are settled or the
///         request is cancelled. They still count in `totalSupply` and still take the tranche's
///         gains and losses: a request is priced when it settles, not when it is made.
///      2. Settlement. Once the request has matured and the pool has the cash, PoolCore burns
///         the shares and sets their value, less the exit fee, aside for the request, which is
///         then claimable. No asset is pushed to anyone.
///      3. Claim. `redeem(shares, receiver, controller)` and `withdraw(assets, receiver,
///         controller)` are the ERC-7540 claim functions. They pay out settled requests of
///         `controller` and do nothing else: they burn no share and move no price.
///         `claimRedeem(requestId, receiver)` claims one request by its id.
///      `previewRedeem(s)` / `previewWithdraw(a)`
///                            Always revert (`FunctionNotSupported`), as ERC-7540 requires: the
///                            price of a redemption is not known when it is requested.
///                            `quoteRedeem` gives the figure as it stands now.
///      `maxRedeem(c)` / `maxWithdraw(c)`
///                            Shares / assets `c` can claim now: the settled, unclaimed part of
///                            the requests it controls on this vault.
///      `redeem(s, r, c)` / `withdraw(a, r, c)`
///                            The claim of step 3. The caller is `c` or an operator of `c`
///                            (`Unauthorized(caller, VaultRoles.CONTROLLER_OR_OPERATOR)`); the
///                            receiver rule is that of `claimRedeem`. They take from `c`'s
///                            settled requests oldest first, and revert with OpenZeppelin's
///                            `ERC4626ExceededMaxRedeem(c, s, max)` / `ERC4626ExceededMaxWithdraw(c,
///                            a, max)` above what is claimable. `redeem` rounds the assets down,
///                            `withdraw` rounds the shares up. Both emit the ERC-4626 `Withdraw`
///                            event, with the controller as its `owner`.
///      There is no exit in one call. With a zero notice period, liquidity and nothing queued
///      ahead, `requestRedeem` leaves the request claimable when it returns, because it ends by
///      settling matured requests: a smart account batches `requestRedeem` and `redeem` in one
///      transaction, any other account sends them one after the other. The V2.2 one-call
///      `redeem` has no counterpart.
///      A request may name any controller, so an account can become the controller of requests
///      it did not ask for; they only add to what it can claim. `redeem` and `withdraw` visit
///      the controller's settled requests oldest first and stop when the amount is reached;
///      `claimRedeem` claims one request without visiting any other.
///      Two additions lie outside what ERC-7540 defines: `cancelRedeemRequest`, which is
///      synchronous (the standard has no cancellation; this is not the asynchronous cancel of
///      draft ERC-7887), and a narrower rule on whom an operator may pay (`setOperator`).
///
///      ---- Secondary market: reserved for a later fee -----------------------------------------
///      A share trades between two prices this vault publishes: what a seller would get by
///      redeeming (`quoteRedeem`, the floor) and what a buyer would pay by depositing
///      (`previewMint`, the ceiling). A later contract, planned for V3.2 and not part of V3.0,
///      is meant to charge a protocol fee on such trades as a share of what each side saves
///      against those prices: a buyer who pays `p` for a share pays the fee rate on
///      `ceiling - p`, and a seller who receives `p` pays it on `p - floor`. At the floor the
///      buyer pays it on the whole spread and the seller nothing; at the middle each pays it
///      on half the spread. V3.0 only has to leave room for it, and does: both prices are
///      views, and a share transfer is gated by `depositPermissions` alone, so a marketplace
///      contract can settle trades between allowed holders. No V3.0 change may take either
///      away.
///
///      ---- Exits are not gated ----------------------------------------------------------------
///      V3 has no redeem permissions. V2.2 asked a `redeemPermissions` contract about the
///      caller, the owner and the receiver of every redemption; in practice it was the deposit
///      permissions contract a second time, and it let a pool owner refuse an investor's exit.
///      In V3 no permissions contract is consulted when an exit is requested, cancelled,
///      settled or claimed. Deposits, switches into a vault and share transfers stay gated by
///      `depositPermissions`. A lockup is a matter of the notice period and of `minDelay`, not
///      of a permission.
///
interface ITrancheVault is IERC4626, IERC20Permit, IERC5267, IERC165, IV3Errors {
    // ------------------------------------------------------------------
    // Errors (generic errors: IV3Errors; ERC-20 / ERC-4626 errors: OpenZeppelin IERC20Errors, ERC4626)
    // ------------------------------------------------------------------

    /// @notice `account` failed a permissions check.
    /// @param account The rejected account. For a refused deposit, the receiver.
    /// @param gate A `VaultComplianceGate` code: which check of this vault refused.
    /// @param reason The `ComplianceReasons` code the permissions contract returned with its
    ///        refusal (`IDepositPermissions`), passed on unchanged: why it refused.
    /// @param requiredDocVersion The agreement version the permissions contract requires for this
    ///        vault, when the contract exposes `poolDocumentVersion(address)`; otherwise 0.
    error ComplianceRejected(address account, uint8 gate, uint8 reason, uint256 requiredDocVersion);

    /// @notice A deadline or signature expiry has passed.
    error DeadlineExpired(uint256 deadline, uint256 nowTs);

    /// @notice The function exists for interface compatibility but is disabled.
    error FunctionNotSupported(bytes4 selector);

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

    /// @notice A request to switch `shares` from Junior to Senior was submitted
    ///         (`requestSwitchToSenior`). Same fields as `RedeemRequest`.
    event SwitchRequest(
        address indexed controller, address indexed owner, uint256 indexed requestId, address sender, uint256 shares
    );

    /// @notice ERC-7540. `controller` approved or revoked `operator`.
    event OperatorSet(address indexed controller, address indexed operator, bool approved);

    /// @notice `principal` allowed or disallowed `sink` as an address its operators may pay.
    event PayoutSinkSet(address indexed principal, address indexed sink, bool allowed);

    event FeesChanged(uint16 entryFeeBps, uint16 exitFeeBps);
    event DepositPermissionsChanged(address newAddress);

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
    // Shares held for requests
    // ------------------------------------------------------------------

    /// @notice Shares of `owner` the vault holds for `owner`'s unsettled requests, to redeem or
    ///         to switch tranche. They are in the vault's own balance, not in `balanceOf(owner)`.
    /// @dev The sum over all owners is `balanceOf(address(this))`, which is also the queue's
    ///      `totalPendingShares(tranche)`: the vault holds shares for no other reason
    ///      (invariants NTC-1, NTC-5). Nobody can transfer, approve or request them; they leave
    ///      only burned at settlement or returned to their owner by a cancellation.
    function escrowedShares(address owner) external view returns (uint256);

    // ------------------------------------------------------------------
    // Operators and payout sinks (ERC-7540 operators; plan sections 8.2 and 11.1)
    // ------------------------------------------------------------------

    /// @notice ERC-7540. Whether `operator` may act for `controller`.
    function isOperator(address controller, address operator) external view returns (bool status);

    /// @notice ERC-7540. Approves or revokes `operator` for the caller. Always returns true.
    /// @dev An operator can request, cancel and claim for the caller, as in ERC-7540. This
    ///      vault adds one restriction the standard does not have: what an operator claims is paid to
    ///      the caller or to one of the caller's payout sinks, never to an address the caller did
    ///      not choose, and an operator can never name a controller other than the caller.
    function setOperator(address operator, bool approved) external returns (bool success);

    /// @notice Whether `principal` listed `sink` as an address its operators may pay.
    function isPayoutSink(address principal, address sink) external view returns (bool);

    /// @notice Allows or disallows `sink` as a receiver for the caller's operators: a contract
    ///         the caller wants its proceeds sent to by a keeper, such as an auto-compounder or
    ///         a collateral position proxy.
    /// @dev Only the account itself lists its sinks: an operator cannot add one for its
    ///      principal (invariant ACL-19), so approving an operator never lets it choose where
    ///      the money goes. A sink is not an operator and gets no right from being listed. The
    ///      account can always claim to any receiver itself; sinks only widen what its
    ///      operators can do.
    function setPayoutSink(address sink, bool allowed) external;

    // ------------------------------------------------------------------
    // Redemption requests
    // ------------------------------------------------------------------

    /// @notice ERC-7540. Requests redemption of `shares` of `owner`, maturing after the pool's
    ///         notice period, and takes the shares into the vault. Same as the five-argument
    ///         overload with `minDelay == 0` and no idempotency key.
    function requestRedeem(uint256 shares, address controller, address owner) external returns (uint256 requestId);

    /// @notice Requests redemption of `shares` of `owner`.
    /// @dev Authorization, as ERC-7540: the caller is `owner`, or an operator of `owner`, or holds an ERC-20
    ///      allowance from `owner` of at least `shares` (which is consumed), otherwise
    ///      `Unauthorized(caller, VaultRoles.OWNER_OR_OPERATOR)`. A caller other than `owner` must pass
    ///      `controller == owner` (`ControllerMustBeOwner`). No permissions contract is asked.
    ///
    ///      Effects: `shares` move from `owner` to the vault (OpenZeppelin's
    ///      `ERC20InsufficientBalance` if `owner` holds fewer) and `escrowedShares[owner]` rises
    ///      by `shares`; the queue records the request, which waits for the longer of the
    ///      notice period and `minDelay` (`IRedemptionQueueV3.requestRedeem` gives the exact
    ///      `matureAt`); emits `RedeemRequest`.
    ///      The move is not a transfer between holders: no deposit permission is checked, and
    ///      no reward hook call is made, so for a reward distributor the shares stay the
    ///      owner's and keep earning until they are burned (`IRewardHook`). The call then
    ///      settles matured requests, so with `noticePeriod == 0`, liquidity and nothing queued
    ///      ahead, the request is claimable when this returns.
    /// @param shares Shares to redeem. Non-zero.
    /// @param controller Account that will control the request: it can cancel and claim.
    /// @param owner Account whose shares the vault takes.
    /// @param minDelay Shortest time, in seconds from the block of this call, the caller wants
    ///        the request to wait before it can settle (0 for none). It does not add to
    ///        the notice period: the request waits for the longer of the two. It is a duration,
    ///        not a date, so a caller who wants 30 days passes 30 days whenever the transaction
    ///        lands. Reverts in the queue if above its `maxUnlockHorizon`.
    /// @param idempotencyKey Client-chosen key, or zero for none. A non-zero key can be used once per
    ///        `owner` (`DuplicateRequest`), so a retried transaction cannot request twice.
    ///        V3.0 has no signed-request path, so the key is the only replay protection a
    ///        request needs; there is no EIP-712 nonce for requests.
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

    /// @notice ERC-7540. Shares of redemption request `requestId` the vault still holds,
    ///         unsettled, if `controller` controls it; otherwise 0, and 0 for a request to
    ///         switch tranche, which redeems nothing (`pendingSwitchRequest`). Never reverts.
    function pendingRedeemRequest(uint256 requestId, address controller) external view returns (uint256 shares);

    /// @notice ERC-7540. Shares of request `requestId` already settled whose proceeds are unclaimed,
    ///         if `controller` controls it; otherwise 0. The proceeds are `IPoolCore.pendingClaims`.
    function claimableRedeemRequest(uint256 requestId, address controller) external view returns (uint256 shares);

    /// @notice Cancels the unsettled part of a request and returns its shares to the request's
    ///         owner at once (plan sections 4.1 and 8.1). Not part of ERC-7540.
    /// @dev Caller must be the request's controller or an operator of the controller
    ///      (`Unauthorized(caller, VaultRoles.CONTROLLER_OR_OPERATOR)`). Works before and after maturity, as
    ///      long as shares remain unsettled. Proceeds already settled stay claimable. The shares
    ///      go back to the owner they came from, with no deposit permission check and no
    ///      reward hook call, as on the way in. This is not the asynchronous cancel of draft
    ///      ERC-7887, which has a different signature.
    /// @return sharesReturned Shares moved from the vault back to the request's owner.
    function cancelRedeemRequest(uint256 requestId) external returns (uint256 sharesReturned);

    /// @notice What `shares` would settle for now: their value at the realized share price, less
    ///         the exit fee, rounded down. Excludes accrued, unrealized interest.
    /// @dev Indicative: a request is priced when it settles, so this is not a promise to a
    ///      request made now. It is the figure a settlement would use if it ran in this block,
    ///      and the marketplace floor (plan section 8.4). ERC-7540 forbids `previewRedeem` on
    ///      this vault; this view carries the same number under a name the standard does not
    ///      reserve.
    function quoteRedeem(uint256 shares) external view returns (uint256 assets);

    /// @notice Pays all the settled, unclaimed proceeds of one request to `receiver`. Not part
    ///         of ERC-7540, whose claim functions (`redeem`, `withdraw`) take no request id.
    /// @dev Caller must be the request's controller or an operator of the controller. When the
    ///      caller is not the controller, `receiver` must be the controller or one of the
    ///      controller's payout sinks (`ReceiverNotAllowed`). No permissions contract is asked:
    ///      V2.2 checked a redemption's owner and receiver at payout, V3 checks neither.
    ///      The queue reverts `NothingToClaim` if nothing is settled, or `NoticeNotMatured` if the
    ///      request has not matured. Emits the ERC-4626 `Withdraw` event, as `redeem` and
    ///      `withdraw` do, with the controller as its `owner`.
    /// @return assets Assets transferred to `receiver`.
    function claimRedeem(uint256 requestId, address receiver) external returns (uint256 assets);

    // ------------------------------------------------------------------
    // Bounded and single-transaction deposits (plan section 11.5)
    // ------------------------------------------------------------------

    /// @notice `deposit(assets, receiver)` that reverts `SlippageExceeded` if it would mint fewer
    ///         than `minSharesOut` shares, and `DeadlineExpired` after `deadline`.
    /// @dev `minSharesOut` is compared with everything the deposit mints to `receiver`, cover
    ///      shares included, as `previewDeposit` counts them.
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
    // Switching tranche
    // ------------------------------------------------------------------
    // An investor can move its position between the two tranches without leaving the pool. No
    // asset is paid out and no fee is charged in either direction. The price rule is stated
    // once, on `IPoolCore.switchTranche`: the investor's realized value moves, together with
    // the accrued interest that follows it, into shares of the other tranche at that tranche's
    // deposit price. Senior to Junior is immediate; Junior to Senior waits the notice period.

    /// @notice Converts `shares` Senior shares of the caller into Junior shares for
    ///         `receiver`, in one call and with no notice period. Exists on the Senior vault only.
    /// @dev Capital moves from the Senior tranche to the Junior tranche
    ///      (`IPoolCore.switchTranche`). That adds first-loss cover and lowers nothing a borrower
    ///      relies on, which is why it needs no notice.
    ///
    ///      Price. The switch rule of `IPoolCore.switchTranche`, with no entry fee and no exit
    ///      fee. The Junior shares the investor receives are worth, at the Junior deposit
    ///      price, the realized value of the Senior shares burned plus its part of Senior's
    ///      accrued interest: in this direction it loses nothing while neither tranche has an
    ///      unrecovered loss. It leaves its part of Senior's unrecovered loss to the Senior
    ///      holders who stay and pays for its part of Junior's expected recovery
    ///      (`IPoolCore.expectedRecovery`).
    ///
    ///      Checks. The switch must pass the Junior vault's deposit permissions for the capital
    ///      moved, `checkDeposit(caller, receiver, capitalMoved)` (`ComplianceRejected`). Reverts
    ///      OpenZeppelin's `ERC20InsufficientBalance` when the caller holds
    ///      fewer shares, `SlippageExceeded` when fewer than `minJuniorSharesOut` would
    ///      be minted, `ZeroAmount` when the shares have no realized value,
    ///      `IPoolCore.TrancheHasNoValue` when the Junior tranche cannot be priced, and
    ///      `FunctionNotSupported(switchToJunior.selector)` on a Junior vault. Every pool has
    ///      a Junior tranche, and a Senior vault that is not open has no shares to switch.
    ///
    ///      Burns the Senior shares and mints the Junior shares, each with its reward hook call.
    ///
    ///      Funding demands. A switch that brings the Junior capital a funding demand was held
    ///      back by funds it in the same call and earns cover shares: Junior shares minted to
    ///      `receiver` on top (`IDemandBook.postDemand`, "A switch from Senior to Junior").
    ///      A fill that fails reverts the switch, as it reverts a deposit.
    ///      `previewSwitchToJunior` gives the whole of what a switch would mint, and
    ///      `minJuniorSharesOut` is compared with that whole, cover shares included.
    /// @param shares Senior shares of the caller to convert. Non-zero.
    /// @param receiver Account that receives the Junior shares.
    /// @param minJuniorSharesOut Fewest Junior shares the caller accepts.
    /// @return juniorShares Junior shares minted to `receiver`, cover shares included.
    function switchToJunior(uint256 shares, address receiver, uint256 minJuniorSharesOut)
        external
        returns (uint256 juniorShares);

    /// @notice Requests the switch of `shares` Junior shares of `owner` into Senior shares for
    ///         `controller`, after the notice period. Exists on the Junior vault only.
    /// @dev Leaving Junior removes first-loss cover, so this direction waits like an exit: the
    ///      request is queued with the Junior redemption requests and matures like them
    ///      (`IRedemptionQueueV3.requestSwitch`). It is not an ERC-7540 redemption: nothing is
    ///      redeemed and there is nothing to claim.
    ///
    ///      Authorization, custody, `minDelay` and `idempotencyKey` are those of `requestRedeem`:
    ///      the shares move into the vault and stay there until the request settles or is
    ///      cancelled with `cancelRedeemRequest`. Emits `SwitchRequest`.
    ///
    ///      Settlement. Once the request has matured, the next settlement pass
    ///      (`IPoolCore.processRedemptions`, or the pass that ends a deposit, a repayment or a
    ///      request) burns the Junior shares and mints Senior shares to `controller`
    ///      (`IPoolCore.settleSwitch`). The investor sends no second transaction. The price is
    ///      that of the settlement, by the switch rule: the realized value of the Junior shares
    ///      and the interest it accrues at the Senior rate; the first-loss premium accrued on
    ///      interest not yet realized stays in Junior. No cash is needed, so the settlement
    ///      does not wait for liquidity. It does wait for the Junior minimum
    ///      (`minJuniorRatioBps`), and settles in part when only part fits.
    ///
    ///      Checks. The Senior vault's deposit permissions must allow the controller,
    ///      `checkDeposit(controller, controller, value)`, in this call (`ComplianceRejected`)
    ///      and again when the request settles. Refused then, the request is cancelled in the
    ///      settlement pass and the Junior shares go back to `owner`
    ///      (`IPoolCore.SwitchRequestCancelled` carries the reason). A request does not
    ///      settle while Junior capital is zero: it stays queued, as a redemption request
    ///      does. Reverts
    ///      `FunctionNotSupported(requestSwitchToSenior.selector)` on a Senior vault,
    ///      `IPoolCore.TrancheNotConfigured` in a pool with no Senior vault and
    ///      `IPoolCore.TrancheNotOpen` while the Senior tranche is not open.
    /// @param shares Junior shares to switch. Non-zero.
    /// @param controller Account that controls the request and receives the Senior shares.
    /// @param owner Account whose Junior shares the vault takes.
    /// @param minDelay As in `requestRedeem`.
    /// @param idempotencyKey As in `requestRedeem`; keys are shared between the two functions.
    /// @return requestId The new request's id, from the same sequence as redemption requests.
    function requestSwitchToSenior(
        uint256 shares,
        address controller,
        address owner,
        uint64 minDelay,
        bytes32 idempotencyKey
    ) external returns (uint256 requestId);

    /// @notice Junior shares of switch request `requestId` the vault still holds, unsettled, if
    ///         `controller` controls it; otherwise 0. Never reverts.
    function pendingSwitchRequest(uint256 requestId, address controller) external view returns (uint256 shares);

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

    /// @notice `depositPermissions.checkDeposit(caller, receiver, assets)`, called as this
    ///         vault: whether a deposit of `assets` by `caller` for `receiver` would pass, and
    ///         the permissions contract's reason when it would not. Permissions contracts that
    ///         key their rules by caller see this vault's address as the pool.
    function checkDeposit(address caller, address receiver, uint256 assets)
        external
        view
        returns (bool allowed, uint8 reason);

    /// @notice `depositPermissions.checkHolder(account)`, called as this vault: what a share
    ///         transfer checks for each of its two sides, with the reason for a refusal.
    function checkHolder(address account) external view returns (bool allowed, uint8 reason);

    /// @notice Entry and exit fees in bps. Both default to 0 and are bounded by the pool's `maxFeeBps`.
    /// @dev Neither fee applies to a switch of tranche, in either direction.
    ///      Fees are paid in the pool asset, never in shares. The entry fee is taken out of the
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

    // ------------------------------------------------------------------
    // PoolCore calls
    // ------------------------------------------------------------------

    /// @notice Burns `shares` the vault holds for a request of `owner`, at settlement. PoolCore
    ///         only.
    /// @dev Burns them from the vault's own balance and lowers `escrowedShares[owner]` by
    ///      `shares`; the exit fee is taken in assets by PoolCore. Apart from a cancellation,
    ///      this is the only way shares leave the vault's balance (invariant NTC-2). The reward
    ///      hook is told of a burn from `owner`: for it, the shares never left the owner.
    function burnForSettlement(address owner, uint256 shares) external;

    /// @notice Returns `shares` the vault holds for a request to switch of `owner` back to
    ///         `owner`, when the request is cancelled at settlement
    ///         (`IPoolCore.settleSwitch`). PoolCore only, and only on the Junior vault.
    /// @dev Moves them from the vault's own balance to `owner` and lowers
    ///      `escrowedShares[owner]` by `shares`, as `cancelRedeemRequest` does: no deposit
    ///      permission check and no reward hook call.
    function returnCancelledShares(address owner, uint256 shares) external;

    /// @notice Mints `shares` to `receiver` for a position arriving from the other tranche,
    ///         without pulling any asset and without a fee. PoolCore only, inside a switch
    ///         (`IPoolCore.switchTranche` on the Junior vault, `IPoolCore.settleSwitch` on the
    ///         Senior vault).
    /// @dev PoolCore has computed `shares` by the switch rule. The vault checks its deposit
    ///      permissions, `checkDeposit(account, receiver, capitalMoved)`, reverts
    ///      `ComplianceRejected` on a refusal, and mints, with the reward hook call of any mint.
    /// @param account The investor switching: the caller of `switchToJunior`, or the controller
    ///        of a switch request.
    /// @param receiver Account the shares are minted to.
    /// @param capitalMoved Capital arriving in this tranche, the amount the permission check sees.
    /// @param shares Shares to mint.
    function mintForSwitch(address account, address receiver, uint256 capitalMoved, uint256 shares) external;

    /// @notice Junior shares a `switchToJunior` of `shares` made now would mint to its
    ///         receiver: the shares of the switch itself, by the switch rule of
    ///         `IPoolCore.switchTranche`, plus the cover shares it would earn for the funding
    ///         demands it would fill (`IDemandBook.previewSwitchCoverShares`). On the Senior
    ///         vault only.
    /// @dev The cover is counted as in `previewDeposit`: only for the demands whose module
    ///      says the funding would go through (`IDemandBook.postDemand`, "The preview"). It is
    ///      zero unless the Junior minimum is what holds the oldest demand back and the
    ///      switch brings enough Junior capital. A `switchToJunior` in the same transaction
    ///      mints exactly this or reverts.
    ///      Checks neither a balance nor the deposit permissions. Returns 0 on a Junior
    ///      vault and when the Junior tranche cannot be priced.
    ///      Reverts only
    ///      `IDemandBook.InsufficientGasForFill`, as the switch would.
    function previewSwitchToJunior(uint256 shares) external view returns (uint256 juniorShares);

    /// @notice Mints `shares` cover shares to `receiver`. PoolCore only, inside the fill of a
    ///         funding demand (`IDemandBook.postDemand`).
    /// @dev PoolCore has pulled the cover's assets from the demand book, which had them from
    ///      the credit module, and added them to this tranche's capital (`IPoolCore.bookCover`). The vault mints with the reward hook call of any mint and
    ///      makes no deposit permission check: `receiver` passed it for the deposit or the
    ///      switch the cover rewards, in the same call.
    function mintForCover(address receiver, uint256 shares) external;
}

/// @notice `gate` values of `ITrancheVault.ComplianceRejected`: which check of the vault refused,
///         and the role of the rejected account. Why it refused is the error's `reason`, a
///         `ComplianceReasons` code of `IDepositPermissions.sol`.
library VaultComplianceGate {
    /// @dev The deposit or the switch as a whole (caller, receiver, amount) was refused.
    uint8 internal constant DEPOSIT = 1;
    /// @dev The sender of a share transfer may not hold the shares.
    uint8 internal constant TRANSFER_FROM = 2;
    /// @dev The recipient of a share transfer may not hold the shares.
    uint8 internal constant TRANSFER_TO = 3;
}

/// @notice Role ids the vault names in `IV3Errors.Unauthorized`.
library VaultRoles {
    /// @dev The request's controller, or an operator the controller approved.
    bytes32 internal constant CONTROLLER_OR_OPERATOR = "CONTROLLER_OR_OPERATOR";
    /// @dev The share owner, an operator the owner approved, or a spender with allowance.
    bytes32 internal constant OWNER_OR_OPERATOR = "OWNER_OR_OPERATOR";
}
