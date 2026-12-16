/**
 * Checks that the frozen V2.2 reference copy under test/reference/v2_2/ is unchanged.
 *
 * Usage (from the repository root):
 *
 *   node_modules/.bin/ts-node test/foundry/tools/check-v2-reference.ts           # check (make check_v2_reference)
 *   node_modules/.bin/ts-node test/foundry/tools/check-v2-reference.ts --write   # regenerate the manifest
 *
 * The manifest, test/foundry/tools/v2-reference.manifest.json, holds the SHA-256 of every file
 * under test/reference/v2_2/. The check exits non-zero when a file's hash differs, a listed file
 * is missing, or a file is there that the manifest does not list. The V2.2 pool is the reference
 * the V3 dual run (test/foundry/v3/equivalence) and the carried suite compare against, so it is
 * never edited: `--write` is for a deliberate, reviewed change of the reference only.
 *
 * Line endings are normalised to LF before hashing, so a Windows checkout with CRLF endings
 * hashes the same as the repository.
 */
import { createHash } from "crypto";
import { readdirSync, readFileSync, statSync, writeFileSync } from "fs";
import { join, relative, sep } from "path";

const root = join(__dirname, "..", "..", "..");
const referenceDir = join(root, "test", "reference", "v2_2");
const manifestPath = join(__dirname, "v2-reference.manifest.json");

type Manifest = { root: string; algorithm: "sha256"; files: Record<string, string> };

function listFiles(dir: string): string[] {
  const out: string[] = [];
  for (const name of readdirSync(dir).sort()) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) out.push(...listFiles(path));
    else out.push(path);
  }
  return out;
}

function hashFile(path: string): string {
  const text = readFileSync(path).toString("utf8").replace(/\r\n/g, "\n");
  return createHash("sha256").update(text, "utf8").digest("hex");
}

function current(): Record<string, string> {
  const files: Record<string, string> = {};
  for (const path of listFiles(referenceDir)) {
    files[relative(referenceDir, path).split(sep).join("/")] = hashFile(path);
  }
  return files;
}

function main(): void {
  const files = current();
  if (process.argv.includes("--write")) {
    const manifest: Manifest = { root: "test/reference/v2_2", algorithm: "sha256", files };
    writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + "\n");
    console.log(`wrote ${Object.keys(files).length} hashes to ${relative(root, manifestPath)}`);
    return;
  }

  const manifest = JSON.parse(readFileSync(manifestPath, "utf8")) as Manifest;
  const problems: string[] = [];
  for (const [file, hash] of Object.entries(manifest.files)) {
    if (!(file in files)) problems.push(`missing: ${file}`);
    else if (files[file] !== hash) problems.push(`changed: ${file}`);
  }
  for (const file of Object.keys(files)) {
    if (!(file in manifest.files)) problems.push(`not in the manifest: ${file}`);
  }

  if (problems.length > 0) {
    console.error(`test/reference/v2_2 differs from ${relative(root, manifestPath)}:`);
    for (const p of problems) console.error(`  ${p}`);
    console.error("The V2.2 reference copy is frozen: restore it (git checkout -- test/reference/v2_2).");
    process.exit(1);
  }
  console.log(`ok: ${Object.keys(files).length} files of test/reference/v2_2 match the manifest`);
}

main();
