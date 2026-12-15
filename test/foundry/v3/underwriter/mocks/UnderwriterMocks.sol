// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IUnderwriterModule} from "contracts/interfaces/IUnderwriterModule.sol";
import {IInvoiceProviderAdapterV3} from "contracts/interfaces/IInvoiceProviderAdapterV3.sol";
import {Permissions} from "contracts/Permissions.sol";

/// @notice Pool settings: only the owner.
contract UnderwriterMockSettings {
    address public owner;

    constructor(address owner_) {
        owner = owner_;
    }

    function setOwner(address owner_) external {
        owner = owner_;
    }
}

/// @notice PoolCore: only the asset and the settings.
contract UnderwriterMockPoolCore {
    address public asset;
    address public settings;

    constructor(address asset_, address settings_) {
        asset = asset_;
        settings = settings_;
    }
}

/// @notice Factoring permissions with an allow list.
contract UnderwriterMockPermissions is Permissions {
    mapping(address => bool) public allowed;

    function allow(address account) external {
        allowed[account] = true;
        emit AccessGranted(account);
    }

    function revoke(address account) external {
        allowed[account] = false;
        emit AccessRevoked(account);
    }

    function isAllowed(address account) external view override returns (bool) {
        return allowed[account];
    }
}

/// @notice Invoice adapter whose invoices the test sets.
contract UnderwriterMockAdapter {
    mapping(uint256 => IInvoiceProviderAdapterV3.Invoice) internal _invoices;
    mapping(uint256 => bool) public exists;
    mapping(uint256 => bool) public initialized;

    function setInvoice(uint256 invoiceId, IInvoiceProviderAdapterV3.Invoice memory invoice) external {
        _invoices[invoiceId] = invoice;
        exists[invoiceId] = true;
    }

    function initializeInvoice(uint256 invoiceId) external {
        if (!exists[invoiceId]) revert IInvoiceProviderAdapterV3.InvoiceNotFound(invoiceId);
        initialized[invoiceId] = true;
    }

    function getInvoiceDetails(uint256 invoiceId) external view returns (IInvoiceProviderAdapterV3.Invoice memory) {
        if (!initialized[invoiceId]) revert IInvoiceProviderAdapterV3.InvoiceNotFound(invoiceId);
        return _invoices[invoiceId];
    }
}

/// @notice The invoice module, as far as the underwriter module sees it: its PoolCore, its
///         adapter, a pass-through to `underwrite` and a recording `writeOffInvoice`.
contract UnderwriterMockCreditModule {
    address public poolCore;
    address public invoiceProviderAdapter;
    address public underwriterModule;

    uint256 public writeOffCount;
    uint256 public lastWrittenOff;
    address public lastWriteOffCaller;
    bool public revertWriteOff;

    error MockWriteOffRefused(uint256 invoiceId);

    constructor(address poolCore_, address adapter_) {
        poolCore = poolCore_;
        invoiceProviderAdapter = adapter_;
    }

    function setUnderwriterModule(address module) external {
        underwriterModule = module;
    }

    function setRevertWriteOff(bool value) external {
        revertWriteOff = value;
    }

    /// @notice What `invoiceRefusal` answers: the test sets it. The checks themselves are the
    ///         invoice module's and are tested there.
    bytes public refusal;

    function setInvoiceRefusal(bytes calldata refusal_) external {
        refusal = refusal_;
    }

    function invoiceRefusal(IInvoiceProviderAdapterV3.Invoice calldata) external view returns (bytes memory) {
        return refusal;
    }

    /// @notice What `fundInvoices` does with the underwriter module: one `underwrite` call.
    function underwrite(IUnderwriterModule.Request calldata request, bytes calldata data)
        external
        returns (IUnderwriterModule.Terms memory)
    {
        return IUnderwriterModule(underwriterModule).underwrite(request, data);
    }

    function writeOffInvoice(uint256 invoiceId) external {
        if (revertWriteOff) revert MockWriteOffRefused(invoiceId);
        writeOffCount++;
        lastWrittenOff = invoiceId;
        lastWriteOffCaller = msg.sender;
    }
}
