/**
 * Proves the arithmetic lemmas of test/lemmas/ with z3, over the integers.
 *
 * Why this exists. The properties of WaterfallMath that rest on the value of a division (rounding, the two
 * prices, the Junior minimum, the fade, no overflow) cannot be proved by Halmos: its solvers work on 256-bit
 * words and do not decide a 256-bit division in any useful time, at any input width. Over the integers the same
 * properties are short: a division rounded down is defined by `q * d <= n < q * d + d`, and z3 proves each
 * lemma from that in milliseconds, for every integer, with no bound on the inputs.
 *
 * What is proved, and what is read. model.smt2 states the formulas of WaterfallMath.sol as integer formulas,
 * one function for one function; that transcription is read against the Solidity, and the fuzz tests of
 * test/foundry/v3/math/ check the Solidity against the same properties. Each other file states its hypotheses
 * and then a chain of claims. Every claim is proved before it is used: `(push) (assert (not claim)) (check-sat)
 * (pop)` must answer `unsat`, and only then is the claim asserted for the next ones. A file starts and ends
 * with a `(check-sat)` that must answer `sat`: its hypotheses, and its hypotheses with every proved step, can
 * hold, so nothing is proved from a contradiction.
 *
 *   node_modules/.bin/ts-node test/lemmas/check.ts          # every file
 *   node_modules/.bin/ts-node test/lemmas/check.ts prices   # one file
 *
 * z3 is the binary named by the environment variable Z3, or `z3` on the PATH (`pip install halmos` brings one).
 * Every `(check-sat)` must be announced by an `(echo "expect sat: ...")` or `(echo "expect unsat: ...")` line.
 * Exits 1 when an answer is not the expected one, when a `(check-sat)` is not announced, or when z3 fails.
 */
import { spawnSync } from 'child_process';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';

const DIR = __dirname;
const MODEL = 'model.smt2';
// Seconds z3 may spend on one file. Every file takes well under a second.
const TIMEOUT_SECONDS = 120;

interface Outcome {
    file: string;
    checks: number;
    failures: string[];
}

function countCheckSat(source: string): number {
    const code = source
        .split('\n')
        .map(line => line.replace(/;.*$/, ''))
        .join('\n');
    return (code.match(/\(check-sat\)/g) || []).length;
}

function run(z3: string, file: string): Outcome {
    const source = fs.readFileSync(path.join(DIR, file), 'utf8');
    const model = fs.readFileSync(path.join(DIR, MODEL), 'utf8');
    const tmp = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'lemmas-')), file);
    fs.writeFileSync(tmp, `${model}\n${source}`);
    const result = spawnSync(z3, [`-T:${TIMEOUT_SECONDS}`, tmp], { encoding: 'utf8' });
    fs.rmSync(path.dirname(tmp), { recursive: true, force: true });

    const failures: string[] = [];
    if (result.error) {
        return { file, checks: 0, failures: [`cannot run ${z3}: ${result.error.message}`] };
    }
    let expectation: { want: string; label: string } | undefined;
    let checks = 0;
    for (const raw of result.stdout.split('\n')) {
        const line = raw.trim().replace(/^"|"$/g, '');
        if (line === '') continue;
        const expect = /^expect (sat|unsat): (.*)$/.exec(line);
        if (expect) {
            if (expectation) failures.push(`no answer for: ${expectation.label}`);
            expectation = { want: expect[1], label: expect[2] };
            continue;
        }
        if (!expectation) {
            failures.push(`an answer nobody announced: ${line}`);
            continue;
        }
        checks++;
        if (line !== expectation.want) {
            failures.push(`expected ${expectation.want}, got ${line}: ${expectation.label}`);
        }
        expectation = undefined;
    }
    if (expectation) failures.push(`no answer for: ${expectation.label}`);
    const written = countCheckSat(source);
    if (checks !== written) failures.push(`${written} (check-sat) in the file, ${checks} answered`);
    if (result.status !== 0 && failures.length === 0) {
        failures.push(`z3 exited with ${result.status}: ${result.stderr.trim()}`);
    }
    return { file, checks, failures };
}

function main(): void {
    const z3 = process.env.Z3 || 'z3';
    const wanted = process.argv.slice(2).map(name => (name.endsWith('.smt2') ? name : `${name}.smt2`));
    const files = fs
        .readdirSync(DIR)
        .filter(name => name.endsWith('.smt2') && name !== MODEL)
        .filter(name => wanted.length === 0 || wanted.includes(name))
        .sort();
    if (files.length === 0) {
        console.error('no lemma file to check');
        process.exit(1);
    }
    let failed = false;
    let total = 0;
    for (const file of files) {
        const outcome = run(z3, file);
        total += outcome.checks;
        if (outcome.failures.length === 0) {
            console.log(`ok    ${file}: ${outcome.checks} checks`);
            continue;
        }
        failed = true;
        console.log(`FAIL  ${file}`);
        for (const failure of outcome.failures) console.log(`      ${failure}`);
    }
    console.log(failed ? 'lemmas: FAILED' : `lemmas: ${total} checks in ${files.length} files, all as expected`);
    process.exit(failed ? 1 : 0);
}

main();
