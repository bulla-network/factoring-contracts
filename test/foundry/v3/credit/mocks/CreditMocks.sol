// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IFeeEscrow} from "contracts/interfaces/IFeeEscrow.sol";
import {IRateModel} from "contracts/interfaces/IRateModel.sol";

/// @notice Mocks of the pool side for the credit module's unit tests (DEV-3295). Each mock does only
///         what the module relies on, and records what it was asked.

/// @notice PoolCore as the credit module sees it: the three capital calls and the wiring views.
contract CreditMockPoolCore {
    IERC20 public immutable asset;
    address public settings;
    address public feeEscrow;
    address public registry;
    address public demandBook;
    address public interestToken;

    mapping(address => uint256) public drawnCapitalOf;
    uint256 public drawnCapital;
    address public module;

    uint256 public drawCalls;
    uint256 public lastDrawPrincipal;
    uint256 public lastDrawMaturity;
    uint256 public returnCalls;
    uint256 public lastDrawnClosed;
    uint256 public lastPrincipalReturned;
    uint256 public lastRealizedInterest;
    uint256 public totalPrincipalReturned;
    uint256 public totalInterestReceived;
    uint256 public totalLossBooked;
    uint256 public totalRecovered;

    error NotModule(address caller);
    error ExceedsDrawnCapital(address module, uint256 amount, uint256 drawn);
    error ReturnExceedsClosed(uint256 principalReturned, uint256 drawnClosed);
    error InterestTokenMismatch(address expected, address actual);

    constructor(IERC20 asset_, address settings_, address feeEscrow_, address registry_, address demandBook_) {
        asset = asset_;
        settings = settings_;
        feeEscrow = feeEscrow_;
        registry = registry_;
        demandBook = demandBook_;
        interestToken = address(asset_);
    }

    function setModule(address module_) external {
        module = module_;
    }

    function drawCapital(uint256 principal, uint256 expectedMaturity) external {
        if (msg.sender != module) revert NotModule(msg.sender);
        drawCalls++;
        lastDrawPrincipal = principal;
        lastDrawMaturity = expectedMaturity;
        drawnCapitalOf[msg.sender] += principal;
        drawnCapital += principal;
        asset.transfer(msg.sender, principal);
    }

    function returnCapital(uint256 drawnClosed, uint256 principalReturned, address interestToken_, uint256 realizedInterest)
        external
    {
        if (msg.sender != module) revert NotModule(msg.sender);
        if (interestToken_ != interestToken) revert InterestTokenMismatch(interestToken, interestToken_);
        if (drawnClosed > drawnCapitalOf[msg.sender]) {
            revert ExceedsDrawnCapital(msg.sender, drawnClosed, drawnCapitalOf[msg.sender]);
        }
        if (principalReturned > drawnClosed) revert ReturnExceedsClosed(principalReturned, drawnClosed);
        returnCalls++;
        lastDrawnClosed = drawnClosed;
        lastPrincipalReturned = principalReturned;
        lastRealizedInterest = realizedInterest;
        drawnCapitalOf[msg.sender] -= drawnClosed;
        drawnCapital -= drawnClosed;
        totalPrincipalReturned += principalReturned;
        totalInterestReceived += realizedInterest;
        totalLossBooked += drawnClosed - principalReturned;
        asset.transferFrom(msg.sender, address(this), principalReturned + realizedInterest);
    }

    function recoverLoss(uint256 recoveredAssets) external {
        if (msg.sender != module) revert NotModule(msg.sender);
        totalRecovered += recoveredAssets;
        asset.transferFrom(msg.sender, address(this), recoveredAssets);
    }
}

/// @notice The pool's settings contract: owner, insurer and rate model.
contract CreditMockPoolSettings {
    address public owner;
    address public insurer;
    address public rateModel;

    constructor(address owner_, address insurer_, address rateModel_) {
        owner = owner_;
        insurer = insurer_;
        rateModel = rateModel_;
    }

    function setOwner(address a) external {
        owner = a;
    }

    function setInsurer(address a) external {
        insurer = a;
    }

    function setRateModel(address a) external {
        rateModel = a;
    }
}

/// @notice The fee escrow: pulls the total of each credit from its caller and keeps one balance per role.
contract CreditMockFeeEscrow {
    IERC20 public immutable asset;
    mapping(bytes32 => uint256) public poolRoleBalance;
    uint256 public creditCalls;

    constructor(IERC20 asset_) {
        asset = asset_;
    }

    function credit(IFeeEscrow.RoleCredit[] calldata poolRoleCredits) external returns (uint256 total) {
        for (uint256 i = 0; i < poolRoleCredits.length; i++) total += poolRoleCredits[i].amount;
        creditCalls++;
        if (total == 0) return 0;
        asset.transferFrom(msg.sender, address(this), total);
        for (uint256 i = 0; i < poolRoleCredits.length; i++) {
            poolRoleBalance[poolRoleCredits[i].role] += poolRoleCredits[i].amount;
        }
    }
}

/// @notice The protocol registry: the DAO and the protocol fee rate.
contract CreditMockRegistry {
    address public bullaDao;
    uint16 public protocolFeeAprBps;

    constructor(address bullaDao_, uint16 protocolFeeAprBps_) {
        bullaDao = bullaDao_;
        protocolFeeAprBps = protocolFeeAprBps_;
    }

    function setProtocolFeeAprBps(uint16 bps) external {
        protocolFeeAprBps = bps;
    }
}

/// @notice A rate model that returns a set rate. Tests check its arguments with `vm.expectCall`.
contract CreditTestRateModel is IRateModel {
    uint16 public rateBps;

    constructor(uint16 rateBps_) {
        rateBps = rateBps_;
    }

    function setRateBps(uint16 bps) external {
        rateBps = bps;
    }

    function getBorrowRateBps(address, uint256, uint256) external view returns (uint16) {
        return rateBps;
    }
}

/// @notice An underwriter module that returns terms stored ahead of funding, used up by `underwrite`.
contract CreditMockUnderwriter is IUnderwriterModule {
    address public creditModule;
    mapping(uint256 => Terms) internal _terms;
    mapping(uint256 => bool) public approved;

    uint256 public underwriteCalls;
    Request internal _lastRequest;
    bytes public lastData;
    /// @dev When set, `underwrite` calls back into the credit module with this calldata.
    bytes public reenterWith;

    error NotCreditModule(address caller);
    error NotApproved(uint256 invoiceId);

    constructor(address creditModule_) {
        creditModule = creditModule_;
    }

    function setCreditModule(address m) external {
        creditModule = m;
    }

    function approve(uint256 invoiceId, uint16 upfrontBps, uint16 spreadBps, uint256 initialInvoiceValueOverride) external {
        _terms[invoiceId] = Terms(upfrontBps, spreadBps, initialInvoiceValueOverride);
        approved[invoiceId] = true;
    }

    function setReenterWith(bytes calldata data) external {
        reenterWith = data;
    }

    function lastRequest() external view returns (Request memory) {
        return _lastRequest;
    }

    function underwrite(Request calldata request, bytes calldata data) external returns (Terms memory terms) {
        if (msg.sender != creditModule) revert NotCreditModule(msg.sender);
        if (!approved[request.invoiceId]) revert NotApproved(request.invoiceId);
        underwriteCalls++;
        _lastRequest = request;
        lastData = data;
        terms = _terms[request.invoiceId];
        delete approved[request.invoiceId];
        if (reenterWith.length > 0) {
            (bool ok, bytes memory ret) = creditModule.call(reenterWith);
            if (!ok) {
                assembly {
                    revert(add(ret, 32), mload(ret))
                }
            }
        }
    }

    function previewUnderwrite(Request calldata request, bytes calldata)
        external
        view
        returns (bool allowed, Terms memory terms, bytes memory refusal)
    {
        if (!approved[request.invoiceId]) {
            return (false, terms, abi.encodeWithSelector(NotApproved.selector, request.invoiceId));
        }
        return (true, _terms[request.invoiceId], "");
    }
}

/// @notice An invoice provider and its adapter in one: invoices are NFTs of this contract, paid in
///         one token, with BullaClaim's paid callback and impair target.
contract CreditMockInvoiceProvider is ERC721, IInvoiceProviderAdapterV3 {
    struct Claim {
        address token;
        uint256 amount;
        uint256 paid;
        uint256 dueDate;
        uint256 grace;
        address debtor;
        bool canceled;
        bool impaired;
        bool initialized;
        address callbackTarget;
        bytes4 callbackSelector;
    }

    mapping(uint256 => Claim) public claims;
    uint256 public nextId = 1;

    error NotCreditor(address caller);

    constructor() ERC721("Credit mock claim", "CMC") {}

    function createInvoice(address creditor, address debtor, address token, uint256 amount, uint256 dueDate, uint256 grace)
        external
        returns (uint256 id)
    {
        id = nextId++;
        Claim storage c = claims[id];
        c.token = token;
        c.amount = amount;
        c.dueDate = dueDate;
        c.grace = grace;
        c.debtor = debtor;
        _mint(creditor, id);
    }

    function setCanceled(uint256 id) external {
        claims[id].canceled = true;
    }

    /// @notice The debtor pays `amount`; the creditor (NFT owner) receives it, and the paid callback
    ///         runs when the claim becomes fully paid, reverting the payment if it reverts.
    function pay(uint256 id, uint256 amount) external {
        Claim storage c = claims[id];
        IERC20(c.token).transferFrom(msg.sender, ownerOf(id), amount);
        c.paid += amount;
        if (c.paid >= c.amount && c.callbackTarget != address(0)) {
            (bool ok, bytes memory ret) = c.callbackTarget.call(abi.encodeWithSelector(c.callbackSelector, id));
            if (!ok) {
                assembly {
                    revert(add(ret, 32), mload(ret))
                }
            }
        }
    }

    // ---- provider-side targets ----

    function setPaidClaimCallback(uint256 id, address target, bytes4 selector) external {
        if (msg.sender != ownerOf(id)) revert NotCreditor(msg.sender);
        claims[id].callbackTarget = target;
        claims[id].callbackSelector = selector;
    }

    function impairClaim(uint256 id) external {
        if (msg.sender != ownerOf(id)) revert NotCreditor(msg.sender);
        claims[id].impaired = true;
    }

    // ---- IInvoiceProviderAdapterV3 ----

    function initializeInvoice(uint256 invoiceId) external {
        if (_ownerOf(invoiceId) == address(0)) revert InvoiceNotFound(invoiceId);
        claims[invoiceId].initialized = true;
    }

    function getInvoiceDetails(uint256 invoiceId) external view returns (Invoice memory invoice) {
        Claim storage c = claims[invoiceId];
        if (!c.initialized) revert InvoiceNotFound(invoiceId);
        invoice.principalToken = c.token;
        invoice.principalAmount = c.amount;
        invoice.paidPrincipal = c.paid;
        invoice.interestToken = c.token;
        invoice.dueDate = c.dueDate;
        invoice.impairmentGracePeriod = c.grace;
        invoice.creditor = ownerOf(invoiceId);
        invoice.debtor = c.debtor;
        invoice.isCanceled = c.canceled;
        invoice.isPaid = c.paid >= c.amount;
    }

    function getInvoiceContractAddress(uint256) external view returns (address) {
        return address(this);
    }

    function getSetPaidInvoiceTarget(uint256) external view returns (address target, bytes4 selector) {
        return (address(this), this.setPaidClaimCallback.selector);
    }

    function getImpairTarget(uint256) external view returns (address target, bytes4 selector) {
        return (address(this), this.impairClaim.selector);
    }
}
