/**
 * Per-branch deploy switch for pool deployments.
 *
 * This is the one line that differs between branches: it is `true` on a
 * release branch (pools are deployed from it) and is set to `false` on
 * `main` while `main` builds an unreleased version. Forward merges from
 * release branches into `main` never touch this flag.
 */
export const POOL_DEPLOYS_ENABLED_ON_THIS_BRANCH: boolean = false;

/** The branch pools are currently deployed from. */
export const POOL_DEPLOY_BRANCH = 'release/v2.2';

/**
 * Throws when pool deploys are not allowed on the current branch, so
 * deploy scripts refuse to run from a branch that must not deploy pools.
 */
export function assertPoolDeploysAllowed(): void {
    if (!POOL_DEPLOYS_ENABLED_ON_THIS_BRANCH) {
        throw new Error(
            `Pools are not deployed from this branch. Check out ${POOL_DEPLOY_BRANCH}, deploy there, then merge it forward into main (yarn sync:forward). See CLAUDE.md.`
        );
    }
}
