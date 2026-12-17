// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {V3Fixture} from "../../V3Fixture.sol";

/// @notice The pool the carried suite runs against under the `v3` profile (`make test_v3`): a V3
///         pool in the V2-equivalence configuration. `CommonSetup` imports it as
///         `active-pool-fixture/`, which the `v3` profile in foundry.toml maps to this folder.
abstract contract ActivePoolFixture is V3Fixture {}
