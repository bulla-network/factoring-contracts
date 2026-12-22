"""Mutation testing of the V3 contracts (`make mutation`).

Line coverage says a line ran; it does not say a test would notice if the line were wrong. Mutation
testing changes the code one small edit at a time (a `+` becomes `-`, a `require` is commented out, a
function body becomes `revert()`) and runs the tests: a mutant the tests still pass on (a survivor)
marks a behaviour no assertion checks.

Mutants come from slither-mutate's mutation operators (run as a library: generation only). This script
then applies each sampled mutant to a scratch copy of the repo (never to the working tree), runs only the
test directories that exercise the mutated file (`test/mutation/targets.json`), and writes a report.
slither-mutate's own runner is not used: it edits the sources in place, recompiles the whole project per
mutant and cannot sample. Gambit (Certora) was the other candidate: its source is not reachable from our
build machines and it needs a Rust build in CI, while slither installs from PyPI.

Adding a contract: only the files listed in `test/mutation/targets.json` are mutated. A new V3 contract
that holds logic needs an entry there (the file, a priority, the test directories that exercise it).
Every report lists the contracts that have no entry.

Run through `make mutation` (it starts this script with uv and a pinned slither-analyzer; needs `forge`,
`uv` and `node_modules`). The options are make variables:

  make mutation FILES=contracts/libraries/WaterfallMath.sol     one file, all its mutants
  make mutation PRIORITY=1 MAX=200 SEED=0 JOBS=8                 200 mutants of the priority 1 files
  make mutation MUTATION_ARGS=--list                             generate and list only
  make mutation PRIORITY=2 JOBS=8 MUTATION_ARGS=--resume         continue an interrupted run

  --files     comma list of target paths, or empty for every target in targets.json
  --priority  only targets with priority <= this (1, 2 or 3; default 3)
  --max       most mutants to run (0 = all)
  --seed      which window of the mutant list to run: mutants are put in a fixed order (by a hash of
              each mutant), and the run takes `max` of them starting at seed * max, wrapping around.
              Consecutive seeds therefore cover consecutive windows, and every mutant is run once every
              ceil(total / max) seeds.
  --jobs      parallel workers, each with its own scratch copy (about one per two cores)
  --budget-minutes  stop starting new mutants after this many minutes (0 = no limit)
  --timeout   seconds one mutant's test run may take before it counts as killed (timeout)
  --out       output directory (default .mutation, ignored by git)
  --resume    keep the results already in <out>/results.jsonl and skip the mutants they cover

Output, in <out>: `report.md` (per file the mutants generated, sampled, run, killed, survived, timed out
and invalid, then every survivor as a diff), `results.jsonl` (one line per mutant), `summary.json` (the
totals and the measured seconds per mutant), `mutants.json` (every generated mutant). A timeout counts as
killed. An invalid mutant does not compile; slither emits many, they cost almost nothing and are left out
of the score.

Reading a survivor, it is one of three things: an equivalent mutant (it cannot change behaviour: ignore
it), a path the pool cannot reach yet (Senior tranche paths in a Junior-only pool), or a real gap: write
the test that kills it.

Exit code: 0 when the run finished (survivors do not fail it), 2 on a tooling error (the unmutated tests
fail in the scratch copy, slither cannot parse a target, forge is missing, ...).
"""

from __future__ import annotations

import argparse
import concurrent.futures as futures
import difflib
import hashlib
import json
import logging
import os
import platform
import queue
import re
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
TARGETS_FILE = REPO / "test" / "mutation" / "targets.json"
# What a scratch copy needs: the sources, the V3 tests, the config. lib and node_modules are linked.
# test/foundry/v3/math compares the carried fee math with the frozen V2.2 copy through the Halmos harnesses.
COPY_DIRS = ["contracts", "test/foundry/v3", "test/halmos/harness", "test/reference/v2_2"]
COPY_FILES = ["foundry.toml", "remappings.txt"]
LINK_DIRS = ["lib", "node_modules"]
COMPILE_FAILURE = re.compile(r"Compiler run failed|^Error(?: \(\d+\))?:", re.MULTILINE)

log = logging.getLogger("mutation")


class ToolingError(Exception):
    pass


# --------------------------------------------------------------------------------------------------
# Targets and mutant generation
# --------------------------------------------------------------------------------------------------


def load_targets(files_arg: str, priority: int) -> list[dict]:
    targets = json.loads(TARGETS_FILE.read_text())["targets"]
    if files_arg:
        wanted = [f.strip().replace("\\", "/") for f in files_arg.split(",") if f.strip()]
        known = {t["file"] for t in targets}
        unknown = [f for f in wanted if f not in known]
        if unknown:
            raise ToolingError(f"not in {TARGETS_FILE.name}: {', '.join(unknown)}")
        targets = [t for t in targets if t["file"] in wanted]
    return [t for t in targets if t["priority"] <= priority]


def contracts_without_entry() -> list[str]:
    """The contracts `make mutation` never mutates: every source under contracts/ that is neither an
    interface nor a mock and has no entry in targets.json. The report lists them, so a contract added
    without an entry shows up there."""
    listed = {t["file"] for t in json.loads(TARGETS_FILE.read_text())["targets"]}
    found = []
    for path in sorted((REPO / "contracts").rglob("*.sol")):
        rel = path.relative_to(REPO).as_posix()
        if rel.startswith(("contracts/interfaces/", "contracts/mocks/")) or rel in listed:
            continue
        found.append(rel)
    return found


def solc_version() -> str:
    m = re.search(r'^solc\s*=\s*"([^"]+)"', (REPO / "foundry.toml").read_text(), re.MULTILINE)
    if not m:
        raise ToolingError("no solc version in foundry.toml")
    return m.group(1)


def solc_path() -> str:
    if os.environ.get("SOLC"):
        return os.environ["SOLC"]
    v = solc_version()
    exe = f"solc-{v}.exe" if platform.system() == "Windows" else f"solc-{v}"
    p = Path.home() / ".svm" / v / exe
    if not p.exists():
        raise ToolingError(f"{p} not found: run a forge build first (it installs solc {v}) or set SOLC")
    return str(p)


def remappings() -> list[str]:
    text = (REPO / "foundry.toml").read_text()
    block = re.search(r"remappings\s*=\s*\[(.*?)\]", text, re.DOTALL)
    if not block:
        return []
    return [a or b for a, b in re.findall(r"'([^']+)'|\"([^\"]+)\"", block.group(1))]


def generate(target: dict, solc: str, remaps: list[str]) -> list[dict]:
    """All mutants of one file, deduplicated by mutated content."""
    from slither import Slither  # pylint: disable=import-outside-toplevel
    from slither.tools.mutator.mutators import all_mutators  # pylint: disable=import-outside-toplevel
    from slither.tools.mutator.mutators.abstract_mutator import (  # pylint: disable=import-outside-toplevel
        AbstractMutator,
    )

    import crytic_compile.crytic_compile as cc  # pylint: disable=import-outside-toplevel

    # crytic-compile finds foundry.toml and would fetch its own solc through solc-select; use the solc
    # forge installed instead (crytic-compile 0.3.x, pinned through slither-analyzer in the Makefile).
    cc._configure_solc = lambda *_a, **_k: solc  # pylint: disable=protected-access

    rel = target["file"]
    path = REPO / rel
    original = path.read_bytes()
    cwd = os.getcwd()
    os.chdir(REPO)  # remappings are relative to the repo root
    try:
        sl = Slither(rel, solc=solc, solc_remaps=remaps, compile_force_framework="solc")
    except Exception as e:  # pylint: disable=broad-except
        raise ToolingError(f"slither cannot parse {rel}: {e}") from e
    finally:
        os.chdir(cwd)

    mutator_classes = [
        c
        for c in vars(all_mutators).values()
        if isinstance(c, type) and issubclass(c, AbstractMutator) and c is not AbstractMutator
    ]
    mutants: dict[str, dict] = {}
    for cu in sl.compilation_units:
        for contract in cu.contracts:
            if contract.is_interface:
                continue
            if Path(contract.source_mapping.filename.absolute).resolve() != path.resolve():
                continue
            for cls in sorted(mutator_classes, key=lambda c: c.NAME):
                m = cls(cu, 0, "", None, contract, None, False, Path("."), [])
                try:
                    found = m._mutate()  # pylint: disable=protected-access
                except Exception as e:  # pylint: disable=broad-except
                    log.warning("%s failed on %s.%s: %s", cls.NAME, rel, contract.name, e)
                    continue
                for patches in found.get("patches", {}).values():
                    for p in patches:
                        mutated = original[: p["start"]] + p["new_string"].encode() + original[p["end"] :]
                        if mutated == original:
                            continue
                        mid = hashlib.sha1(rel.encode() + b"\0" + mutated).hexdigest()[:12]
                        if mid in mutants:
                            continue
                        mutants[mid] = {
                            "id": mid,
                            "file": rel,
                            "operator": cls.NAME,
                            "line": p["line_number"],
                            "start": p["start"],
                            "end": p["end"],
                            "new": p["new_string"],
                            "diff": make_diff(rel, original, mutated),
                        }
    return list(mutants.values())


def make_diff(rel: str, original: bytes, mutated: bytes) -> str:
    a = original.decode("utf8").splitlines(keepends=True)
    b = mutated.decode("utf8").splitlines(keepends=True)
    return "".join(difflib.unified_diff(a, b, f"a/{rel}", f"b/{rel}", n=1))


def sample(mutants: list[dict], max_n: int, seed: int) -> list[dict]:
    """A window of `max_n` mutants out of a fixed order; see --seed."""
    ordered = sorted(mutants, key=lambda m: hashlib.sha1(m["id"].encode()).hexdigest())
    if max_n <= 0 or max_n >= len(ordered):
        return ordered
    start = (seed * max_n) % len(ordered)
    return (ordered + ordered)[start : start + max_n]


# --------------------------------------------------------------------------------------------------
# Scratch copies and test runs
# --------------------------------------------------------------------------------------------------


def forge_env() -> dict:
    env = dict(os.environ)
    env["FOUNDRY_PROFILE"] = "test"
    return env


def match_glob(test_dirs: list[str]) -> str:
    return test_dirs[0] + "/**" if len(test_dirs) == 1 else "{" + ",".join(test_dirs) + "}/**"


def forge_test(cwd: Path, test_dirs: list[str], timeout: int | None) -> tuple[str, str, float]:
    """Returns (status, output tail, seconds). status: passed | failed | invalid | timeout."""
    cmd = [
        "forge", "test", "--via-ir", "--fail-fast",
        "--match-path", match_glob(test_dirs),
        "--no-match-path", "**/Invariant.t.sol",
        "--no-match-contract", "Fork",
    ]  # fmt: skip
    t0 = time.monotonic()
    try:
        r = subprocess.run(
            cmd, cwd=cwd, env=forge_env(), capture_output=True, text=True, timeout=timeout, check=False
        )
    except subprocess.TimeoutExpired:
        return "timeout", "", time.monotonic() - t0
    except FileNotFoundError as e:
        raise ToolingError("forge not found on PATH") from e
    out = (r.stdout or "") + (r.stderr or "")
    secs = time.monotonic() - t0
    if r.returncode == 0:
        return "passed", out[-2000:], secs
    if COMPILE_FAILURE.search(out):
        return "invalid", out[-2000:], secs
    return "failed", out[-2000:], secs


def make_scratch(dest: Path) -> None:
    if dest.exists():
        shutil.rmtree(dest)
    dest.mkdir(parents=True)
    for d in COPY_DIRS:
        shutil.copytree(REPO / d, dest / d)
    for f in COPY_FILES:
        if (REPO / f).exists():
            shutil.copy2(REPO / f, dest / f)
    for d in LINK_DIRS:
        src = (REPO / d).resolve()
        if not src.exists():
            raise ToolingError(f"{d}/ missing in the repo (run forge install / yarn)")
        try:
            os.symlink(src, dest / d, target_is_directory=True)
        except OSError:  # Windows without symlink rights
            shutil.copytree(src, dest / d)


def clone_scratch(src: Path, dest: Path) -> None:
    """Copy a built scratch copy (with its forge cache) so the next worker starts compiled."""
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(src, dest, symlinks=True)


# --------------------------------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------------------------------


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--files", default="")
    p.add_argument("--priority", type=int, default=3)
    p.add_argument("--max", type=int, default=0)
    p.add_argument("--seed", type=int, default=0)
    p.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 4) // 4))
    p.add_argument("--budget-minutes", type=float, default=0)
    p.add_argument("--timeout", type=int, default=600)
    p.add_argument("--out", default=".mutation")
    p.add_argument("--resume", action="store_true")
    p.add_argument("--list", action="store_true", help="only generate and list the mutants, run nothing")
    return p.parse_args()


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(message)s", datefmt="%H:%M:%S")
    for noisy in ("Slither", "CryticCompile", "Slither-Mutate"):
        logging.getLogger(noisy).setLevel(logging.ERROR)
    args = parse_args()
    out = (REPO / args.out).resolve() if not Path(args.out).is_absolute() else Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    t_start = time.monotonic()

    targets = load_targets(args.files, args.priority)
    if not targets:
        raise ToolingError("no targets selected")
    by_file = {t["file"]: t for t in targets}

    # 1. A first scratch copy, built and checked unmutated. This also installs solc for slither.
    work = out / "work"
    w0 = work / "w0"
    log.info("building the scratch copy %s", w0)
    make_scratch(w0)
    test_sets = sorted({tuple(t["tests"]) for t in targets})
    baseline_secs = {}
    for ts in test_sets:
        status, tail, secs = forge_test(w0, list(ts), None)
        if status != "passed":
            raise ToolingError(f"unmutated tests fail in the scratch copy ({', '.join(ts)}):\n{tail}")
        baseline_secs[",".join(ts)] = round(secs, 1)
        log.info("baseline %s passed in %.0f s", ",".join(ts), secs)

    # 2. Generate, then sample.
    solc, remaps = solc_path(), remappings()
    generated: dict[str, int] = {}
    all_mutants: list[dict] = []
    for t in targets:
        ms = generate(t, solc, remaps)
        generated[t["file"]] = len(ms)
        all_mutants += ms
        log.info("%s: %d mutants", t["file"], len(ms))
    (out / "mutants.json").write_text(json.dumps(all_mutants, indent=1))
    chosen = sample(all_mutants, args.max, args.seed)

    results_path = out / "results.jsonl"
    done: dict[str, dict] = {}
    if args.resume and results_path.exists():
        for line in results_path.read_text().splitlines():
            r = json.loads(line)
            done[r["id"]] = r
    elif results_path.exists():
        results_path.unlink()
    todo = [m for m in chosen if m["id"] not in done]
    log.info(
        "%d mutants generated, %d sampled (max %d, seed %d), %d already done, %d to run with %d workers",
        len(all_mutants), len(chosen), args.max, args.seed, len(chosen) - len(todo), len(todo), args.jobs,
    )  # fmt: skip
    no_entry = contracts_without_entry()
    log.info("%d contracts have no entry in %s and are never mutated", len(no_entry), TARGETS_FILE.name)
    if args.list:
        for m in chosen:
            print(f"{m['id']} {m['file']}:{m['line']} {m['operator']}")
        for f in no_entry:
            print(f"no entry in {TARGETS_FILE.name}: {f}")
        return 0

    # 3. Workers: one scratch copy each.
    jobs = max(1, min(args.jobs, len(todo) or 1))
    workers = [w0] + [work / f"w{i}" for i in range(1, jobs)]
    for w in workers[1:]:
        clone_scratch(w0, w)
    originals = {f: (REPO / f).read_bytes() for f in by_file}
    pending: queue.Queue = queue.Queue()
    for m in todo:
        pending.put(m)
    lock = threading.Lock()
    deadline = t_start + args.budget_minutes * 60 if args.budget_minutes > 0 else None
    counter = {"n": 0}

    def run_worker(wdir: Path) -> None:
        while True:
            if deadline and time.monotonic() > deadline:
                return
            try:
                m = pending.get_nowait()
            except queue.Empty:
                return
            orig = originals[m["file"]]
            mutated = orig[: m["start"]] + m["new"].encode() + orig[m["end"] :]
            target = wdir / m["file"]
            try:
                target.write_bytes(mutated)
                status, tail, secs = forge_test(wdir, by_file[m["file"]]["tests"], args.timeout)
            finally:
                target.write_bytes(orig)
            result = {
                "passed": "survived",
                "failed": "killed",
                "timeout": "timeout",
                "invalid": "invalid",
            }[status]
            rec = {**m, "result": result, "seconds": round(secs, 1)}
            if result == "invalid":
                rec["error"] = tail[-600:]
            with lock:
                counter["n"] += 1
                with results_path.open("a", encoding="utf8") as fh:
                    fh.write(json.dumps(rec) + "\n")
                log.info(
                    "[%d/%d] %s %s:%s %s -> %s (%.0f s)",
                    counter["n"], len(todo), m["id"], m["file"], m["line"], m["operator"], result, secs,
                )  # fmt: skip

    with futures.ThreadPoolExecutor(max_workers=jobs) as ex:
        for f in [ex.submit(run_worker, w) for w in workers]:
            f.result()

    # The scratch copies must hold the original sources again.
    for w in workers:
        for f, orig in originals.items():
            if (w / f).read_bytes() != orig:
                raise ToolingError(f"{w / f} was not restored")

    # 4. Report.
    results = {}
    if results_path.exists():
        for line in results_path.read_text().splitlines():
            r = json.loads(line)
            results[r["id"]] = r
    chosen_ids = {m["id"] for m in chosen}
    results = {k: v for k, v in results.items() if k in chosen_ids}
    elapsed = time.monotonic() - t_start
    summary = write_report(out, targets, generated, chosen, results, args, elapsed, baseline_secs, jobs)
    log.info("report: %s", out / "report.md")
    log.info(
        "run %d, killed %d, survived %d, timeout %d, invalid %d, not run %d in %.0f min",
        summary["run"], summary["killed"], summary["survived"], summary["timeout"], summary["invalid"],
        summary["not_run"], elapsed / 60,
    )  # fmt: skip
    return 0


def write_report(out, targets, generated, chosen, results, args, elapsed, baseline_secs, jobs) -> dict:
    rows = []
    totals = {"generated": 0, "sampled": 0, "run": 0, "killed": 0, "survived": 0, "timeout": 0, "invalid": 0}
    for t in targets:
        f = t["file"]
        rs = [r for r in results.values() if r["file"] == f]
        row = {
            "file": f,
            "generated": generated.get(f, 0),
            "sampled": sum(1 for m in chosen if m["file"] == f),
            "run": len(rs),
            "killed": sum(r["result"] == "killed" for r in rs),
            "survived": sum(r["result"] == "survived" for r in rs),
            "timeout": sum(r["result"] == "timeout" for r in rs),
            "invalid": sum(r["result"] == "invalid" for r in rs),
        }
        rows.append(row)
        for k in totals:
            totals[k] += row[k]
    valid = [r for r in results.values() if r["result"] != "invalid"]
    secs_per_mutant = round(sum(r["seconds"] for r in results.values()) / len(results), 1) if results else 0
    summary = {
        **totals,
        "not_run": totals["sampled"] - totals["run"],
        "seed": args.seed,
        "max": args.max,
        "jobs": jobs,
        "minutes": round(elapsed / 60, 1),
        "seconds_per_mutant_per_worker": secs_per_mutant,
        "baseline_seconds": baseline_secs,
        "files": rows,
        "score": round(100 * (totals["killed"] + totals["timeout"]) / len(valid), 1) if valid else None,
    }
    (out / "summary.json").write_text(json.dumps(summary, indent=1))

    head = [
        "# Mutation testing report",
        "",
        f"Seed {args.seed}, max {args.max or 'all'}, {jobs} workers, {summary['minutes']} min, "
        f"{secs_per_mutant} s per mutant per worker. Mutation score (killed or timed out, of the mutants "
        f"that compile): {summary['score']}%.",
        "",
        "| File | Generated | Sampled | Run | Killed | Survived | Timeout | Invalid |",
        "|---|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in rows + [{"file": "**Total**", **totals}]:
        head.append(
            f"| {r['file']} | {r['generated']} | {r['sampled']} | {r['run']} | {r['killed']} | "
            f"{r['survived']} | {r['timeout']} | {r['invalid']} |"
        )
    if summary["not_run"]:
        head += ["", f"{summary['not_run']} sampled mutants were not run (time budget)."]
    no_entry = contracts_without_entry()
    if no_entry:
        head += [
            "",
            f"<details><summary>{len(no_entry)} contracts have no entry in test/mutation/targets.json and "
            "are never mutated (interfaces and mocks not counted)</summary>",
            "",
            *[f"- {f}" for f in no_entry],
            "",
            "</details>",
        ]
    surv = sorted(
        (r for r in results.values() if r["result"] == "survived"), key=lambda r: (r["file"], r["line"])
    )
    body = ["", f"## Surviving mutants ({len(surv)})", ""]
    if not surv:
        body.append("None.")
    for r in surv:
        body += [f"### `{r['id']}` {r['file']}:{r['line']} ({r['operator']})", "", "```diff", r["diff"].rstrip(), "```", ""]
    (out / "report.md").write_text("\n".join(head + body) + "\n")
    return summary


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ToolingError as err:
        log.error("tooling error: %s", err)
        sys.exit(2)
