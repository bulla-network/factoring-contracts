// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {IInvoiceProviderAdapterV2} from "contracts/interfaces/IInvoiceProviderAdapter.sol";
import {IInvoiceProviderAdapterV2 as ReferenceInvoiceProviderAdapterV2} from "test/reference/v2_2/interfaces/IInvoiceProviderAdapter.sol";
import {Permissions} from "contracts/Permissions.sol";
import {Permissions as ReferencePermissions} from "test/reference/v2_2/Permissions.sol";

/// @notice Reinterprets `contracts/` handles as the types of the frozen V2.2 reference copy, through
///         `address`, for code that deploys the reference pool (`V2Fixture`, and the tests that
///         deploy it directly whichever fixture is active).
abstract contract V2ReferenceCasts {
    function _v2(IInvoiceProviderAdapterV2 adapter) internal pure returns (ReferenceInvoiceProviderAdapterV2) {
        return ReferenceInvoiceProviderAdapterV2(address(adapter));
    }

    function _v2(Permissions permissions) internal pure returns (ReferencePermissions) {
        return ReferencePermissions(address(permissions));
    }
}
