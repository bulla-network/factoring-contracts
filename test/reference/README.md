# Reference copies

Test-only, frozen copies of released pool versions. `main` builds V3 in `contracts/`; the V2.2 pool that is live on chain is built from `release/v2.2`. The copy here lets `main` keep running the V2.2 test suite and the V2.2 deploy checks while `contracts/` changes.

## `v2_2/`

`BullaFactoring.sol`, `RedemptionQueue.sol` and every file in this repo that they import, with the layout they have under `contracts/` so their relative imports resolve inside the copy:

```
v2_2/BullaFactoring.sol
v2_2/RedemptionQueue.sol
v2_2/Permissions.sol
v2_2/interfaces/IBullaFactoring.sol
v2_2/interfaces/IInvoiceProviderAdapter.sol
v2_2/interfaces/IRedemptionQueue.sol
v2_2/libraries/ApprovalPacking.sol
v2_2/libraries/FeeCalculations.sol
```

Each file is byte-identical to `contracts/<same path>` on `release/v2.2`. OpenZeppelin and `bulla-contracts-v2` are not copied: both branches resolve them from the same `yarn.lock`.

Rules:

- Never edit a file under `v2_2/`. `TestV2_2Reference` pins the keccak256 of each one and fails on any change or any unpinned file.
- To check against the release branch:

  ```sh
  git fetch origin release/v2.2
  for f in $(cd test/reference/v2_2 && find . -type f | sed 's|^\./||'); do
    [ "$(git rev-parse origin/release/v2.2:contracts/$f)" = "$(git hash-object test/reference/v2_2/$f)" ] || echo "DIFFERS: $f"
  done
  ```

- If a contract fix lands on `release/v2.2`, the forward merge keeps `main`'s `contracts/` (see `CLAUDE.md`), so the fix reaches `main` here: copy the changed files again with `git cat-file blob origin/release/v2.2:contracts/<file>` and update the hashes in `TestV2_2Reference`.
- To freeze one more V2.2 file (for example the adapter, if V3 changes it), copy it the same way to the same relative path and pin it in `TestV2_2Reference`.
- The copy is removed at the V3 audit freeze.

## Who uses it

- `test/foundry/helpers/V2Fixture.sol` deploys the pool from here, so the V2.2 run of the suite does not compile `contracts/BullaFactoring.sol` or `contracts/RedemptionQueue.sol`.
- `script/PreDeployChecks.s.sol` reads the compiled `v2_2/interfaces/IInvoiceProviderAdapter.sol` for POOLDEPLOY-02, so a V2.2 pool's adapter is checked against the V2.2 interface.

## Types

A type comes from the tree its contract lives in. The pool, the redemption queue, `IBullaFactoringV2_2` and `IRedemptionQueue` come from here. The adapter, the permissions contracts and the mocks are still deployed from `contracts/`, with `contracts/` types. Solidity treats `v2_2/Permissions.sol:Permissions` and `contracts/Permissions.sol:Permissions` as different types, so `V2Fixture._v2(...)` converts between them through `address`. That is the only place the two trees meet.

## Two contracts with one name

`BullaFactoringV2_2`, `RedemptionQueue` and the six others exist twice in the build while `contracts/` still has them. Forge gives the shallower source file the short artifact path (`artifacts/foundry/BullaFactoring.sol/`) and prefixes the other with parent directories (`artifacts/foundry/v2_2/BullaFactoring.sol/`). Which one is which changes as soon as `contracts/` drops a name, so nothing may look an artifact up by path: use `PreDeployChecks.artifactPath(source, name)`, which matches the compilation target recorded in the artifact.
