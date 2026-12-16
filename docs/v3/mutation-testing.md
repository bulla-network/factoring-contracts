# Mutation testing of the V3 contracts

Line coverage says a line ran; it does not say a test would notice if the line were wrong. Mutation
testing changes the code one small edit at a time (a `+` becomes `-`, a `require` is commented out, a
function body becomes `revert()`) and runs the tests: a mutant the tests still pass on ("survivor")
marks a behaviour no assertion checks.

## Tool

Mutants come from the operators of [slither-mutate](https://github.com/crytic/slither/wiki/Mutator)
(slither-analyzer, pinned in the `Makefile`), used only to generate them. `test/mutation/mutate.py` does
the rest: it applies each mutant to a scratch copy of the repo under `.mutation/` (the working tree is
never touched), runs only the test directories mapped to that file, and writes the report.
slither-mutate's own runner was not used: it edits the sources in place, recompiles the whole project
per mutant and cannot sample. Gambit (Certora) was the other candidate; its source is not reachable from
our build machines and it needs a Rust build in CI, while slither installs from PyPI.

Targets and the tests each one maps to: `test/mutation/targets.json`.

## Running it locally

Needs `forge`, `uv` and the usual `node_modules` (yarn). Options are make variables:

```
make mutation FILES=contracts/pool/PoolWaterfall.sol           # one file, all its mutants
make mutation PRIORITY=1 MAX=200 SEED=0 JOBS=8                 # 200 mutants of the priority-1 files
make mutation MUTATION_ARGS=--list                             # generate and list only
make mutation PRIORITY=2 JOBS=8 MUTATION_ARGS=--resume         # continue an interrupted run
```

`FILES` (comma list, empty = all targets), `PRIORITY` (1–3), `MAX` (0 = all), `SEED`, `JOBS` (parallel
workers, each with its own scratch copy; about one per two cores), `BUDGET` (minutes after which no new
mutant starts), `MUTATION_OUT` (default `.mutation`). On this repo a mutant takes 3–15 s on one worker
(the test profile recompiles the dependents of the mutated file in about 3 s); with 8 workers on a
16-core machine the 4,162 mutants of priorities 1 and 2 ran in 35 minutes.

## Reading the report

`<out>/report.md`: per file the mutants generated, sampled, run, killed, survived, timed out (counts as
killed) and invalid (does not compile; slither emits many of these, they cost almost nothing and are
left out of the score), then every survivor as a diff. `results.jsonl` has one line per mutant,
`summary.json` the totals, `mutants.json` every generated mutant.

For each survivor decide: an **equivalent** mutant (cannot change behaviour: ignore), a path **not
reachable yet** (Senior tranche paths in the Junior-only pool), or a **real gap**: write the test that
kills it. The first baseline and its classification: `test/mutation/baseline-2026-12-16.md`.

## Nightly job

`.github/workflows/mutation.yml` runs at 07:00 UTC and on `workflow_dispatch`, never on pushes or pull
requests. All mutants of all targets are put in a fixed order (by a hash of each mutant); a run takes
`MAX` of them starting at `SEED × MAX`, wrapping around. The nightly seed is the number of days since
1970-01-01, so consecutive nights take consecutive windows and every mutant runs once every
`ceil(total / MAX)` nights: with 8,620 mutants and `MAX=1500`, every 6 nights. A change to a contract
changes the ids of that file's mutants, so the windows shift; coverage stays statistical, not exact.

Sizing: measured on a 16-core machine, a mutant takes 8 s per worker on average over all targets (4 s for
the pool and credit files, 17 s for `NoticeFifoQueue`, whose suite is the slowest; invalid mutants about
0.4 s). Assuming a GitHub runner is twice as slow per core and has 2 cores (one worker each), 1,500
mutants take about 3.5 h; with 4 cores about half. Each run's `summary.json` gives the measured
`seconds_per_mutant_per_worker`: raise `MAX` in the workflow once a few nights show the margin.

The job stops starting mutants after 300 minutes (`BUDGET`) and GitHub stops it at 330; unrun mutants
are listed as "not run". The report goes to the job summary and to the `mutation-report-<seed>`
artifact. Survivors never fail the job; a tooling error (exit code 2: the unmutated tests fail, a target
does not parse, forge is missing) does.
