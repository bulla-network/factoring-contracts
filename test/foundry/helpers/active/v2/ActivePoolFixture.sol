// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import {V2Fixture} from "../../V2Fixture.sol";

/// @notice The pool the carried suite runs against under the default and `test` profiles: the
///         frozen V2.2 reference copy. `CommonSetup` imports it as `active-pool-fixture/`, which
///         foundry.toml maps to this folder; the `v3` profile maps it to `../v3/`.
abstract contract ActivePoolFixture is V2Fixture {}
