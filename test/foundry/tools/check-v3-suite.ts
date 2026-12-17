/**
 * Checks the carried suite against V3 (`make test_v3_check`).
 *
 * Usage (from the repository root, `forge` on PATH):
 *
 *   node_modules/.bin/ts-node test/foundry/tools/check-v3-suite.ts forge test <the arguments of `make test_v3`>
 *
 * Runs the given `forge test` command twice with `--json` and exits non-zero unless:
 *
 * 1. no test fails. A test that V3 cannot pass on purpose carries `v2Only(reason)` and is skipped
 *    (`test/foundry/helpers/PoolFixture.sol`, "Where V3 differs from V2.2 on purpose");
 * 2. with `V3_RUN_V2_ONLY=true`, which makes V3 run the `v2Only` tests, exactly those tests fail. One that
 *    passes does not need its marker.
 *
 * So the tests are the only place that says where V3 differs: there is no list to keep.
 */
import { spawnSync } from "child_process";

type TestResult = { status: string; reason?: string | null };
type ForgeResult = Record<string, { test_results: Record<string, TestResult> }>;

/** Runs the forge command with `--json` and returns `File.t.sol:Contract::test` -> result. */
function run(command: string[], env: NodeJS.ProcessEnv): Map<string, TestResult> {
  const out = spawnSync(command[0], [...command.slice(1), "--json"], {
    env,
    encoding: "utf8",
    maxBuffer: 1 << 30,
    stdio: ["ignore", "pipe", "inherit"],
  });
  if (out.error) throw out.error;
  // `forge test --json` prints one JSON object; anything before it (compiler output) is skipped.
  const start = out.stdout.indexOf("{");
  if (start < 0) throw new Error(`no JSON from: ${command.join(" ")}`);
  const results = new Map<string, TestResult>();
  for (const [suite, { test_results }] of Object.entries(JSON.parse(out.stdout.slice(start)) as ForgeResult)) {
    const file = suite.split("/").pop() as string;
    for (const [signature, result] of Object.entries(test_results)) {
      results.set(`${file}::${signature.replace(/\(.*$/, "")}`, result);
    }
  }
  return results;
}

function withStatus(results: Map<string, TestResult>, status: string): string[] {
  return [...results].filter(([, r]) => r.status === status).map(([name]) => name);
}

function main(): void {
  const command = process.argv.slice(2);
  if (command.length === 0) throw new Error("usage: check-v3-suite.ts forge test <arguments>");
  let failures = 0;

  const normal = run(command, { ...process.env, V3_RUN_V2_ONLY: "false" });
  const failed = withStatus(normal, "Failure");
  const skipped = withStatus(normal, "Skipped");
  console.log(
    `V3 carried suite: ${withStatus(normal, "Success").length} passed, ${failed.length} failed, ` +
      `${skipped.length} V2.2 only`
  );
  for (const name of failed) console.log(`  fails on V3:                ${name}`);
  failures += failed.length;

  const byReason = new Map<string, number>();
  for (const name of skipped) {
    const reason = normal.get(name)?.reason ?? "(no reason)";
    byReason.set(reason, (byReason.get(reason) ?? 0) + 1);
  }
  for (const [reason, count] of [...byReason].sort()) console.log(`  ${String(count).padStart(3)}  ${reason}`);

  const forced = run(command, { ...process.env, V3_RUN_V2_ONLY: "true" });
  const marked = new Set(skipped);
  for (const [name, result] of forced) {
    if (marked.has(name) && result.status !== "Failure") {
      console.log(`  v2Only, but passes on V3:   ${name}`);
      failures++;
    }
    if (!marked.has(name) && result.status === "Failure") {
      console.log(`  fails with V3_RUN_V2_ONLY:  ${name}`);
      failures++;
    }
  }
  for (const name of skipped) {
    if (!forced.has(name)) {
      console.log(`  v2Only, not run:            ${name}`);
      failures++;
    }
  }

  if (failures > 0) process.exit(1);
  console.log("ok: nothing fails on V3, and every v2Only test still needs its marker");
}

main();
