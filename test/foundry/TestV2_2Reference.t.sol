// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {PreDeployChecks} from "../../script/PreDeployChecks.s.sol";

/// @title The V2.2 reference copy is frozen
/// @notice `test/reference/v2_2/` holds the V2.2 pool as it is on `release/v2.2`, so that the V2.2 run of the suite
///         and the V2.2 deploy checks do not follow `contracts/` while it is carved into V3 (see test/reference/README.md).
///         The hashes below are of the files on `release/v2.2`. Editing a reference file fails here; so does adding one
///         without pinning it.
contract TestV2_2Reference is Test {
    string internal constant ROOT = "test/reference/v2_2/";
    uint256 internal constant FILES = 8;

    /// @dev keccak256 of `git cat-file blob origin/release/v2.2:contracts/<file>` (release/v2.2 at c01c7a6).
    function _frozen() internal pure returns (string[FILES] memory files, bytes32[FILES] memory hashes) {
        files[0] = "BullaFactoring.sol";
        hashes[0] = 0xc6d84d8b4bccfe4af464f20177580cd5cf0e57aad85fe42afcc45dd0c5f1909c;
        files[1] = "Permissions.sol";
        hashes[1] = 0x8bdcc615d9e779530079fd83978ffa0b420dc5b1ed2d0c0f4e9e28b94fc72139;
        files[2] = "RedemptionQueue.sol";
        hashes[2] = 0x415e71023e02f2385f582ee64fd2304677c929992de6df5c93ab7512c6c9ca21;
        files[3] = "interfaces/IBullaFactoring.sol";
        hashes[3] = 0xc500a706af89a70386b11e4d3d85586935f6eb6be29397456850d6150b1a8ce7;
        files[4] = "interfaces/IInvoiceProviderAdapter.sol";
        hashes[4] = 0xd83de7880761756c0d7663b50f1c539d65da2a7f9b79c6c0d1a2976bc016921d;
        files[5] = "interfaces/IRedemptionQueue.sol";
        hashes[5] = 0x88085a348de6b815e4eba396193bc2645c7776f149241af22f4538f0509fb1a0;
        files[6] = "libraries/ApprovalPacking.sol";
        hashes[6] = 0xe8938ace883f6d1b221d0bd5741353ed896fcffac8ad8ba591bb6898f260e76a;
        files[7] = "libraries/FeeCalculations.sol";
        hashes[7] = 0x906ce380ae8a03074432fddc8e70a11b73ea87e2cb211203f64c20279bbdd266;
    }

    function test_referenceFilesAreTheV2_2Bytes() public view {
        (string[FILES] memory files, bytes32[FILES] memory hashes) = _frozen();
        for (uint256 i; i < FILES; i++) {
            assertEq(
                keccak256(vm.readFileBinary(string.concat(ROOT, files[i]))),
                hashes[i],
                string.concat(ROOT, files[i], " differs from release/v2.2")
            );
        }
    }

    function test_referenceHoldsOnlyTheFrozenFiles() public view {
        Vm.DirEntry[] memory entries = vm.readDir(ROOT, 8);
        uint256 found;
        for (uint256 i; i < entries.length; i++) {
            if (!entries[i].isDir) found++;
        }
        assertEq(found, FILES, "test/reference/v2_2 holds a file that is not pinned here");
    }

    function test_deployChecksReadTheReferenceAdapterInterface() public {
        // On this branch contracts/ builds V3, so the V2.2 adapter interface is the frozen one (POOLDEPLOY-02)
        PreDeployChecks checks = new PreDeployChecks();
        assertEq(
            checks.adapterInterfaceSource(),
            string.concat(ROOT, "interfaces/IInvoiceProviderAdapter.sol"),
            "PreDeployChecks does not read the frozen V2.2 adapter interface"
        );
    }
}
