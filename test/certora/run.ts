/**
 * Proves the rules of test/certora/specs/ with the Certora Prover, on the compiled WaterfallMath.
 *
 * Why this exists. The properties of WaterfallMath that rest on the value of a division (rounding, the two
 * prices, the Junior minimum, the switch, the fade, no revert within the bounds) cannot be proved by Halmos:
 * its solvers work on 256-bit words and do not decide a 256-bit division in any useful time. The Certora
 * Prover reads the same compiled bytecode and reasons about it over the integers, where these properties are
 * within reach. Halmos (test/halmos/) keeps the properties that hold whatever a division returns.
 *
 * What a rule is. A rule of a `.spec` file calls the library through test/certora/harness/MathHarness.sol and
 * asserts a property for every input within the bounds it states with `require`. Where the solvers do not find
 * a proof alone (the fade), the rule carries the steps of the proof as intermediate assertions: each assertion
 * is proved on its own, with the ones before it taken as known (`multi_assert_check`). A rule is also checked
 * not to be vacuous: its `require`s can hold (`rule_sanity`).
 *
 *   node_modules/.bin/ts-node test/certora/run.ts                    # every spec file
 *   node_modules/.bin/ts-node test/certora/run.ts Prices Interest    # some of them
 *   node_modules/.bin/ts-node test/certora/run.ts Prices -- --smt_timeout 900    # with options for certoraRun
 *
 * Needs on the PATH: `certoraRun` (pip install certora-cli), Java 21, `solc8.30`, the solvers z3, cvc5 and yices-smt2, and
 * the Prover itself as `$CERTORA/emv.jar` (the open-source build; with it the proofs run on this machine and
 * nothing is sent to Certora's cloud). The nightly workflow .github/workflows/halmos.yml installs all of it.
 *
 * Exits 1 when a rule is not proved (violated, timed out, vacuous), when a spec file's rules are not exactly
 * the ones the Prover reports, or when the Prover fails. The reports stay in `emv-*-certora-*` (git-ignored).
 */
import { spawnSync } from 'child_process';
import * as fs from 'fs';
import * as path from 'path';

const ROOT = path.resolve(__dirname, '..', '..');
const SPECS = path.join(__dirname, 'specs');
const CONF = 'test/certora/MathHarness.conf';
const CONTRACT = 'MathHarness';
// Imported by every spec file: the harness's functions and the input bounds. It has no rule.
const SHARED = 'Common.spec';
// The Prover's own check that every function declared `envfree` is one. Reported next to the rules.
const BUILT_IN = ['envfreeFuncsStaticCheck'];

interface Outcome {
    spec: string;
    seconds: number;
    proved: string[];
    failures: string[];
}

function specNames(): string[] {
    return fs
        .readdirSync(SPECS)
        .filter(file => file.endsWith('.spec') && file !== SHARED)
        .map(file => file.replace(/\.spec$/, ''))
        .sort();
}

function rulesOf(spec: string): string[] {
    const source = fs.readFileSync(path.join(SPECS, `${spec}.spec`), 'utf8');
    return [...source.matchAll(/^rule\s+([A-Za-z0-9_]+)/gm)].map(match => match[1]).sort();
}

function reportDirs(): string[] {
    return fs.readdirSync(ROOT).filter(name => /^emv-\d+-certora-/.test(name));
}

// The Prover reports a rule as a status, or as a map from status to the names under it. Anything that is
// not plainly a success counts as not proved: an empty map, a map with no name under SUCCESS, a name under
// another status, or a shape this script does not know.
function statusOf(value: unknown): string {
    if (typeof value === 'string') return value;
    if (!value || typeof value !== 'object' || Array.isArray(value)) return 'UNKNOWN';
    const entries = Object.entries(value as Record<string, unknown>);
    if (entries.some(([, names]) => !Array.isArray(names))) return 'UNKNOWN';
    const notProved = entries
        .filter(([status, names]) => status !== 'SUCCESS' && (names as unknown[]).length > 0)
        .map(([status]) => status);
    if (notProved.length > 0) return notProved.join('+');
    const succeeded = entries.find(([status]) => status === 'SUCCESS');
    return succeeded && (succeeded[1] as unknown[]).length > 0 ? 'SUCCESS' : 'NOTHING_CHECKED';
}

function run(spec: string, extraArgs: string[]): Outcome {
    const before = new Set(reportDirs());
    const started = Date.now();
    const result = spawnSync('certoraRun', [CONF, '--verify', `${CONTRACT}:test/certora/specs/${spec}.spec`, '--msg', spec, ...extraArgs], {
        cwd: ROOT,
        encoding: 'utf8',
        maxBuffer: 1 << 28,
    });
    const seconds = Math.round((Date.now() - started) / 1000);
    const outcome: Outcome = { spec, seconds, proved: [], failures: [] };
    if (result.error) {
        outcome.failures.push(`certoraRun did not start: ${result.error.message}`);
        return outcome;
    }
    const created = reportDirs().filter(name => !before.has(name));
    const report = created.map(name => path.join(ROOT, name, 'Reports', 'output.json')).find(file => fs.existsSync(file));
    if (!report) {
        const tail = `${result.stdout}\n${result.stderr}`.trim().split('\n').slice(-15).join('\n');
        outcome.failures.push(`the Prover wrote no report (exit code ${result.status}):\n${tail}`);
        return outcome;
    }
    const rules = (JSON.parse(fs.readFileSync(report, 'utf8')).rules ?? {}) as Record<string, unknown>;
    const reported = Object.keys(rules)
        .filter(name => !BUILT_IN.includes(name))
        .sort();
    const written = rulesOf(spec);
    if (written.length === 0) outcome.failures.push('the spec file has no rule');
    for (const name of written.filter(rule => !reported.includes(rule))) {
        outcome.failures.push(`${name}: written in the spec file, not reported by the Prover`);
    }
    for (const name of reported.filter(rule => !written.includes(rule))) {
        outcome.failures.push(`${name}: reported by the Prover, not written in the spec file`);
    }
    for (const [name, value] of Object.entries(rules)) {
        const status = statusOf(value);
        if (status === 'SUCCESS') {
            if (!BUILT_IN.includes(name)) outcome.proved.push(name);
        } else {
            outcome.failures.push(`${name}: ${status} (see ${path.relative(ROOT, path.dirname(report))})`);
        }
    }
    if (result.status !== 0 && outcome.failures.length === 0) {
        outcome.failures.push(`certoraRun exited with code ${result.status}`);
    }
    return outcome;
}

function main(): void {
    const args = process.argv.slice(2);
    const split = args.indexOf('--');
    const names = split === -1 ? args : args.slice(0, split);
    const extraArgs = split === -1 ? [] : args.slice(split + 1);
    const all = specNames();
    const options = names.filter(name => name.startsWith('-'));
    if (options.length > 0) {
        console.error(`${options.join(' ')}: options for certoraRun go after "--", for example: Prices -- --smt_timeout 900`);
        process.exit(1);
    }
    const unknown = names.filter(name => !all.includes(name));
    if (unknown.length > 0) {
        console.error(`No such spec file: ${unknown.join(', ')}. There are: ${all.join(', ')}.`);
        process.exit(1);
    }
    const chosen = names.length > 0 ? names : all;
    let failed = 0;
    let proved = 0;
    let seconds = 0;
    for (const spec of chosen) {
        const outcome = run(spec, extraArgs);
        seconds += outcome.seconds;
        proved += outcome.proved.length;
        const verdict = outcome.failures.length === 0 ? 'proved' : 'NOT PROVED';
        console.log(`${spec}: ${verdict}, ${outcome.proved.length} rules, ${outcome.seconds} s`);
        for (const name of outcome.proved.sort()) console.log(`    ok   ${name}`);
        for (const failure of outcome.failures) console.log(`    FAIL ${failure}`);
        if (outcome.failures.length > 0) failed += 1;
    }
    console.log(
        failed === 0
            ? `${proved} rules proved in ${chosen.length} spec files, ${seconds} s`
            : `${failed} of ${chosen.length} spec files not proved`,
    );
    process.exit(failed === 0 ? 0 : 1);
}

main();
