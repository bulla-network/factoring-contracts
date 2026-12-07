import { execFileSync } from 'child_process';

const SOURCE = 'release/v2.2';
const TARGET = 'main';
const REMOTE = 'origin';
const DRY_RUN = process.argv.includes('--dry-run');

function git(args: string[]): string {
    return execFileSync('git', args, { encoding: 'utf8' }).trim();
}

function main(): void {
    git(['fetch', REMOTE, SOURCE, TARGET]);

    const ahead = Number(git(['rev-list', '--count', `${REMOTE}/${TARGET}..${REMOTE}/${SOURCE}`]));
    if (ahead === 0) {
        console.log(`Nothing to merge: ${TARGET} already contains ${SOURCE}.`);
        return;
    }

    console.log(`Pending commits (${SOURCE} -> ${TARGET}):`);
    console.log(git(['log', '--oneline', `${REMOTE}/${TARGET}..${REMOTE}/${SOURCE}`]));

    if (DRY_RUN) {
        console.log(`Dry run: ${ahead} commit(s) on ${SOURCE} are not in ${TARGET}.`);
        return;
    }

    const dirty = git(['status', '--porcelain', '--untracked-files=no']);
    if (dirty) {
        console.error('Refusing to merge: you have uncommitted tracked changes.');
        console.error(dirty);
        console.error('Commit or stash them first, then re-run yarn sync:forward.');
        process.exit(1);
    }

    const shortSha = git(['rev-parse', '--short', `${REMOTE}/${SOURCE}`]);
    const branch = `sync/release-v2.2-into-main-${shortSha}`;
    git(['checkout', '-b', branch, `${REMOTE}/${TARGET}`]);

    try {
        git(['merge', '--no-ff', '-m', `chore: merge release/v2.2 into main (${shortSha})`, `${REMOTE}/${SOURCE}`]);
    } catch {
        const conflicts = git(['diff', '--name-only', '--diff-filter=U']);
        console.error(`Merge conflict. Conflicted files:`);
        console.error(conflicts || '(none listed)');
        console.error('');
        console.error('Resolution rules:');
        console.error('1. CURRENT_POOL_VERSION (scripts/network-config.ts) and POOL_DEPLOYS_ENABLED_ON_THIS_BRANCH');
        console.error('   (scripts/utils/deploy-branch.ts): keep main\'s value.');
        console.error('2. Files under contracts/, script/, test/: keep main\'s version; if the release side is a');
        console.error('   contract fix, open a ticket to decide whether main needs the same fix.');
        console.error('3. Deploy scripts main has rewritten: resolve by hand.');
        console.error('');
        console.error('The merge is left in progress. Resolve, then git commit to finish, or git merge --abort.');
        process.exit(1);
    }

    console.log(`Merged ${SOURCE} into ${branch}. Next steps:`);
    console.log(`  git push -u origin ${branch}`);
    console.log(`  Open a PR into main: https://github.com/bulla-network/factoring-contracts/compare/main...${branch}?expand=1`);
    console.log('  Merge that PR with "Create a merge commit", never squash or rebase: a squash drops the link to');
    console.log('  release/v2.2, so every later forward merge would replay these commits and conflict.');
}

try {
    main();
} catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exit(1);
}