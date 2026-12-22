# Project: Factoring Contracts

## Build & Test

- Always use `--via-ir` flag when running forge commands (build, test, etc.)
- Use `make test` / `make build` which set `FOUNDRY_PROFILE=test` automatically (lower optimizer_runs to avoid "Tag too large" errors)
- Default profile uses `optimizer_runs = 200` for production deployments
- Windows environment: do not use `VAR=value command` syntax in shell commands — it's not cross-platform
- When you add a V3 contract that holds logic (not an interface or a mock), add an entry for it to `test/mutation/targets.json`: the file, a priority and the test directories that exercise it. `make mutation` only mutates the files listed there; its report lists the contracts that have no entry.

## Branches & Deploys

- `release/v2.2` builds V2.2. Every V2.2 pool is deployed from it, and every change to the deploy tooling (`scripts/`, `script/`, `bulla_registry_export/`) lands on it first.
- `main` builds V3 (in development). Pools are not deployed from `main`: the deploy scripts refuse (`scripts/utils/deploy-branch.ts`).
- `release/v2.1` is frozen. Do not deploy from it or merge it anywhere.
- Merge forward, one direction: after every deploy or tooling change, merge `release/v2.2` into `main` with `yarn sync:forward` and open the PR it prints. Never merge `main` into `release/v2.2`.
- Merge the forward-merge PR with "Create a merge commit", never squash or rebase. A squash drops the link to `release/v2.2`, so `main` never counts as containing it and every later forward merge replays the same commits and conflicts.
- bulla-registry is notified only on a push to `main`, so a deployed pool reaches the backend, frontend, subgraph and CLI when the forward-merge PR is merged.
- To deploy a V2.2 pool: branch from `release/v2.2`, follow "Deploying a pool" in `FORGE_DEPLOYMENT.md`, PR into `release/v2.2`, then run `yarn sync:forward`.
- Forward-merge conflicts: keep `main`'s `CURRENT_POOL_VERSION` and `POOL_DEPLOYS_ENABLED_ON_THIS_BRANCH`; keep `main`'s `contracts/`, `script/` and `test/`, and open a ticket if the release side was a contract fix.
