/**
 * Checks the carried suite against V3 (`make test_v3`) against test/foundry/V3_ALLOWLIST.md.
 *
 * Usage (from the repository root, `forge` on PATH):
 *
 *   node_modules/.bin/ts-node test/foundry/tools/check-v3-allowlist.ts < forge-test-output.json
 *
 * `make test_v3_check` runs `make test_v3 ARGS=--json` and pipes the output here. Reads the
 * `forge test --json` result on stdin and exits non-zero when a test fails that the allowlist
 * does not list, or when a listed test passes (the entry is stale) or no longer exists.
 */
import { readFileSync } from "fs";
import { join } from "path";

type ForgeResult = Record<string, { test_results: Record<string, { status: string }> }>;

const allowlistPath = join(__dirname, "..", "V3_ALLOWLIST.md");

/** `File.t.sol` + test name -> reason code, from the "Failing tests" table. */
function readAllowlist(): Map<string, string> {
  const listed = new Map<string, string>();
  let inTable = false;
  for (const line of readFileSync(allowlistPath, "utf8").split("\n")) {
    if (line.startsWith("## ")) inTable = line.startsWith("## Failing tests");
    if (!inTable) continue;
    const m = /^\| (\S+\.t\.sol) \| (\w+) \| (\w+) \|$/.exec(line);
    if (m) listed.set(`${m[1]}::${m[2]}`, m[3]);
  }
  return listed;
}

function readForgeJson(text: string): ForgeResult {
  // `forge test --json` prints one JSON object; anything before it (compiler output) is skipped.
  const start = text.indexOf("{");
  if (start < 0) throw new Error("no JSON on stdin: run `forge test --json`");
  return JSON.parse(text.slice(start)) as ForgeResult;
}

function main(): void {
  const listed = readAllowlist();
  const result = readForgeJson(readFileSync(0, "utf8"));
  const seen = new Set<string>();
  const unexpected: string[] = [];
  const stale: string[] = [];
  let passed = 0;
  let failed = 0;
  for (const [suite, { test_results }] of Object.entries(result)) {
    const file = suite.split(":")[0].split("/").pop() as string;
    for (const [signature, { status }] of Object.entries(test_results)) {
      const key = `${file}::${signature.replace(/\(.*$/, "")}`;
      seen.add(key);
      const ok = status === "Success";
      ok ? passed++ : failed++;
      if (!ok && !listed.has(key)) unexpected.push(key);
      if (ok && listed.has(key)) stale.push(key);
    }
  }
  const missing = [...listed.keys()].filter((k) => !seen.has(k));
  console.log(`V3 carried suite: ${passed} passed, ${failed} failed, ${listed.size} allowlisted`);
  for (const k of unexpected) console.log(`  failing, not allowlisted: ${k}`);
  for (const k of stale) console.log(`  allowlisted, now passes:   ${k}`);
  for (const k of missing) console.log(`  allowlisted, not run:      ${k}`);
  if (unexpected.length + stale.length + missing.length > 0) process.exit(1);
  console.log("ok: every failure is allowlisted");
}

main();
