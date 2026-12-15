// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IPayeeSource, IFeeEscrow} from "contracts/interfaces/IFeeEscrow.sol";
import {IProtocolRegistry, ProtocolLimits} from "contracts/interfaces/IProtocolRegistry.sol";
import {Payees} from "contracts/interfaces/IFeeEscrow.sol";
import {Permissions} from "contracts/Permissions.sol";

/// @notice Stands in for PoolCore: the escrow only reads `settings()`.
contract SmallMockPoolCore {
    address public settings;

    constructor(address settings_) {
        settings = settings_;
    }
}

/// @notice Stands in for the pool's settings contract: `payeeOf` as `IPoolSettings` defines it,
///         with the protocol fee recipient read from the registry in the call.
contract SmallMockPoolSettings is IPayeeSource {
    IProtocolRegistry public immutable registry;
    address public adminFeeRecipient;
    address public insurer;

    constructor(IProtocolRegistry registry_) {
        registry = registry_;
    }

    function setAdminFeeRecipient(address a) external {
        adminFeeRecipient = a;
    }

    function setInsurer(address a) external {
        insurer = a;
    }

    function payeeOf(bytes32 role) external view returns (address) {
        if (role == Payees.PROTOCOL_FEE) return registry.protocolFeeRecipient();
        if (role == Payees.ADMIN_FEE) return adminFeeRecipient;
        if (role == Payees.INSURER) return insurer;
        return address(0);
    }

    /// @notice What a pool applies: the lower of the registry's value and the cap (ACL-22 tests).
    function effectiveProtocolFeeAprBps() external view returns (uint16) {
        uint16 v = registry.protocolFeeAprBps();
        return v < ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS ? v : ProtocolLimits.MAX_PROTOCOL_FEE_APR_BPS;
    }
}

/// @notice ERC-20 that reverts any transfer to a blocked address (a USDC-style blocklist).
contract SmallMockBlocklistToken is ERC20 {
    mapping(address => bool) public blocked;

    constructor() ERC20("Blocklist", "BLK") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setBlocked(address a, bool b) external {
        blocked[a] = b;
    }

    function _update(address from, address to, uint256 value) internal override {
        require(!blocked[to], "blocked");
        super._update(from, to, value);
    }
}

/// @notice ERC-20 that, on its first transfer out of the escrow, re-enters `claimPoolRole`.
contract SmallMockReentrantToken is ERC20 {
    IFeeEscrow public escrow;
    bytes32 public role;
    bool public armed;
    uint256 public reentrantClaimResult = type(uint256).max;

    constructor() ERC20("Reentrant", "RE") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function arm(IFeeEscrow escrow_, bytes32 role_) external {
        escrow = escrow_;
        role = role_;
        armed = true;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (armed && from == address(escrow)) {
            armed = false;
            reentrantClaimResult = escrow.claimPoolRole(role);
        }
    }
}

/// @notice ERC-20 that, during `transferFrom` into the escrow, re-enters `claimPoolRole`.
contract SmallMockReentrantOnPullToken is ERC20 {
    IFeeEscrow public escrow;
    bytes32 public role;
    bool public armed;

    constructor() ERC20("ReentrantPull", "REP") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function arm(IFeeEscrow escrow_, bytes32 role_) external {
        escrow = escrow_;
        role = role_;
        armed = true;
    }

    function _update(address from, address to, uint256 value) internal override {
        if (armed && to == address(escrow)) {
            armed = false;
            escrow.claimPoolRole(role);
        }
        super._update(from, to, value);
    }
}

/// @notice A V2.2 permissions contract that reverts instead of answering.
contract SmallMockRevertingPermissions is Permissions {
    function isAllowed(address) external pure override returns (bool) {
        revert("no answer");
    }
}

/// @notice A V2.2 permissions contract that answers with no return data, or with a word that is not a bool.
contract SmallMockMalformedPermissions {
    bool public empty;

    function setEmpty(bool e) external {
        empty = e;
    }

    fallback() external {
        if (empty) {
            assembly {
                return(0, 0)
            }
        }
        assembly {
            mstore(0, 2)
            return(0, 32)
        }
    }
}
