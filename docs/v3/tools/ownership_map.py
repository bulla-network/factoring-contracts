#!/usr/bin/env python3
"""V2.2 -> V3 ownership map: symbol extraction, completeness check, and Markdown rendering.

Usage (from the repo root; needs `forge` on PATH and `node_modules` installed):

    python3 docs/v3/tools/ownership_map.py            # check, then rewrite docs/v3/ownership-map.md
    python3 docs/v3/tools/ownership_map.py --check    # check only; non-zero exit on any mismatch
    python3 docs/v3/tools/ownership_map.py --symbols  # print the extracted symbol list as JSON

What it does:

1. Compiles the three V2.2 contracts with `forge build --ast` into a temporary directory and walks
   each contract's linearized inheritance chain in the compiler AST. Every state variable (including
   private, constant, immutable and inherited ones) and every external/public function (including
   inherited ones and the constructor) is a symbol.
2. Cross-checks that list against two independent compiler outputs: `forge inspect <c> methodIdentifiers`
   (every selector must be accounted for by a function or a public variable getter, and vice versa) and
   `forge inspect <c> storageLayout` (every storage slot label must be an extracted variable, and vice versa).
3. Requires docs/v3/ownership-map.json to assign every symbol, and to contain no assignment for a symbol
   that no longer exists. An assignment is {"to": [<V3 module>, ...] | ["REMOVED"], "v3": "<V3 symbol>",
   "note": "<why>"}. REMOVED needs a note (the reason).
"""
import json
import os
import subprocess
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
MAP_JSON = os.path.join(ROOT, "docs", "v3", "ownership-map.json")
MAP_MD = os.path.join(ROOT, "docs", "v3", "ownership-map.md")

TARGETS = [
    ("contracts/BullaFactoring.sol", "BullaFactoringV2_2"),
    ("contracts/RedemptionQueue.sol", "RedemptionQueue"),
    ("contracts/BullaFactoringFactoryV2_1.sol", "BullaFactoringFactoryV2_1"),
]

# Every value allowed in an assignment's "to" list.
MODULES = [
    "PoolCore",
    "TrancheVault",
    "NoticeFifoQueue",
    "InvoiceFactoringModule",
    "FactoringLens",
    "PoolFactory",
    "REMOVED",
]


def run(cmd):
    res = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
    if res.returncode != 0:
        sys.exit("command failed: %s\n%s" % (" ".join(cmd), res.stderr[-4000:]))
    return res.stdout


def load_asts():
    """Returns {contract AST id: (ContractDefinition node, source path)} for the three targets and their bases."""
    with tempfile.TemporaryDirectory() as tmp:
        run(["forge", "build", "--ast", "--skip", "test", "--skip", "script", "--no-metadata",
             "--out", os.path.join(tmp, "out"), "--cache-path", os.path.join(tmp, "cache")]
            + [path for path, _ in TARGETS])
        contracts = {}
        for dirpath, _, files in os.walk(os.path.join(tmp, "out")):
            if os.path.basename(dirpath) == "build-info":
                continue
            for name in files:
                if not name.endswith(".json"):
                    continue
                with open(os.path.join(dirpath, name)) as fh:
                    ast = json.load(fh).get("ast")
                if not ast:
                    continue
                for node in ast.get("nodes", []):
                    if node.get("nodeType") == "ContractDefinition":
                        contracts[node["id"]] = (node, ast["absolutePath"])
        return contracts


_source_cache = {}


def line_of(path, src):
    if path not in _source_cache:
        with open(os.path.join(ROOT, path), "rb") as fh:
            _source_cache[path] = fh.read()
    return _source_cache[path][: int(src.split(":")[0])].count(b"\n") + 1


def short(path):
    return path.replace("node_modules/@openzeppelin/contracts/", "@openzeppelin/")


def extract(contracts, target_path, target_name):
    """Returns (variables, functions) for one target, most-derived declaration first."""
    target = next(node for node, path in contracts.values()
                  if node["name"] == target_name and path == target_path)
    variables, functions, seen_selectors = [], [], set()
    for cid in target["linearizedBaseContracts"]:
        node, path = contracts[cid]
        for item in node["nodes"]:
            kind = item.get("nodeType")
            if kind == "VariableDeclaration" and item.get("stateVariable"):
                mutability = item.get("mutability", "mutable")
                variables.append({
                    "name": item["name"],
                    "visibility": item["visibility"],
                    "mutability": mutability,
                    "type": item["typeDescriptions"]["typeString"],
                    "selector": item.get("functionSelector"),
                    "declaredIn": node["name"],
                    "file": short(path),
                    "line": line_of(path, item["src"]),
                })
                if item.get("functionSelector"):
                    seen_selectors.add(item["functionSelector"])
            elif kind == "FunctionDefinition":
                if item["kind"] == "constructor":
                    if cid == target["id"]:
                        functions.append({"name": "constructor", "selector": None, "visibility": "public",
                                          "stateMutability": item["stateMutability"], "declaredIn": node["name"],
                                          "file": short(path), "line": line_of(path, item["src"])})
                    continue
                if item["visibility"] not in ("external", "public"):
                    continue
                selector = item.get("functionSelector")
                if selector is None or selector in seen_selectors:
                    continue  # overridden by a more-derived declaration (or by a public variable getter)
                if not item.get("implemented") and node.get("contractKind") == "interface":
                    # An interface declaration with no implementation further down the chain would make
                    # the target abstract; the implementing declaration has already been recorded.
                    continue
                seen_selectors.add(selector)
                functions.append({"name": item["name"], "selector": selector, "visibility": item["visibility"],
                                  "stateMutability": item["stateMutability"], "declaredIn": node["name"],
                                  "file": short(path), "line": line_of(path, item["src"])})
    return variables, functions


def symbols():
    contracts = load_asts()
    out = {}
    for path, name in TARGETS:
        variables, functions = extract(contracts, path, name)
        ident = "%s:%s" % (path, name)
        method_ids = json.loads(run(["forge", "inspect", ident, "methodIdentifiers", "--json"]))
        layout = json.loads(run(["forge", "inspect", ident, "storageLayout", "--json"]))["storage"]
        by_selector = {sel: sig for sig, sel in method_ids.items()}
        slots = {s["label"]: s for s in layout}

        errors = []
        ast_selectors = {f["selector"] for f in functions if f["selector"]} | \
                        {v["selector"] for v in variables if v["selector"]}
        for sel in sorted(set(by_selector) - ast_selectors):
            errors.append("%s: selector %s (%s) is in methodIdentifiers but was not extracted" % (name, sel, by_selector[sel]))
        for sel in sorted(ast_selectors - set(by_selector)):
            errors.append("%s: extracted selector %s is not in methodIdentifiers" % (name, sel))
        storage_vars = {v["name"] for v in variables if v["mutability"] == "mutable"}
        for label in sorted(set(slots) - storage_vars):
            errors.append("%s: storage slot label %s is in storageLayout but was not extracted" % (name, label))
        for label in sorted(storage_vars - set(slots)):
            errors.append("%s: extracted variable %s is not in storageLayout" % (name, label))
        if errors:
            sys.exit("symbol extraction does not match the compiler outputs:\n  " + "\n  ".join(errors))

        for f in functions:
            f["signature"] = by_selector[f["selector"]] if f["selector"] else "constructor"
        for v in variables:
            slot = slots.get(v["name"])
            v["slot"] = "%s+%s" % (slot["slot"], slot["offset"]) if slot else v["mutability"]
            v["getter"] = by_selector.get(v["selector"]) if v["selector"] else None
        out[name] = {"variables": variables, "functions": functions,
                     "selectorCount": len(by_selector), "slotLabelCount": len(slots)}
    return out


def check(syms, assignments):
    errors = []
    for contract, data in syms.items():
        assigned = assignments.get(contract, {})
        for group, key in (("variables", "name"), ("functions", "signature")):
            have = {s[key] for s in data[group]}
            mapped = assigned.get(group, {})
            for missing in sorted(have - set(mapped)):
                errors.append("%s.%s: UNASSIGNED" % (contract, missing))
            for stale in sorted(set(mapped) - have):
                errors.append("%s.%s: assigned but no longer exists in the source" % (contract, stale))
            for sym, a in mapped.items():
                to = a.get("to") or []
                if not to or any(t not in MODULES for t in to):
                    errors.append("%s.%s: 'to' must be a non-empty list drawn from %s" % (contract, sym, MODULES))
                if "REMOVED" in to and (len(to) != 1 or not a.get("note")):
                    errors.append("%s.%s: REMOVED must stand alone and carry a reason in 'note'" % (contract, sym))
                if "REMOVED" not in to and not a.get("v3"):
                    errors.append("%s.%s: an assigned symbol needs its V3 counterpart in 'v3'" % (contract, sym))
    for contract in assignments:
        if contract not in syms and not contract.startswith("_"):
            errors.append("%s: not one of the mapped contracts" % contract)
    return errors


def cell(text):
    return (text or "").replace("|", "\\|").replace("\n", " ")


def render(syms, assignments):
    preamble = assignments.get("_preamble", [])
    lines = ["<!-- GENERATED by docs/v3/tools/ownership_map.py from docs/v3/ownership-map.json. Do not edit by hand. -->",
             "", "# V2.2 -> V3 ownership map", ""]
    lines += preamble + [""]
    lines += ["## Totals", "",
              "| V2.2 contract | State variables | External/public functions | ABI selectors | Storage slot labels | Unassigned |",
              "| -- | -- | -- | -- | -- | -- |"]
    for contract, data in syms.items():
        lines.append("| `%s` | %d | %d | %d | %d | 0 |" % (contract, len(data["variables"]), len(data["functions"]),
                                                       data["selectorCount"], data["slotLabelCount"]))
    lines += ["", "Assignments by V3 owner (a symbol split across two modules counts once for each):", "",
              "| V3 owner | " + " | ".join("`%s`" % c for c in syms) + " |", "| -- |" + " -- |" * len(syms)]
    for module in MODULES:
        counts = []
        for contract in syms:
            a = assignments[contract]
            counts.append(sum(1 for g in ("variables", "functions") for x in a[g].values() if module in x["to"]))
        lines.append("| %s | %s |" % ("**Removed**" if module == "REMOVED" else "`%s`" % module,
                                      " | ".join(str(c) for c in counts)))
    for contract, data in syms.items():
        a = assignments[contract]
        lines += ["", "## `%s`" % contract, "", "### State variables", "",
                  "| # | Variable | Slot | Visibility | Declared in (line) | V3 owner | V3 symbol | Note |",
                  "| -- | -- | -- | -- | -- | -- | -- | -- |"]
        for i, v in enumerate(data["variables"], 1):
            x = a["variables"][v["name"]]
            lines.append("| %d | `%s` | %s | %s | `%s` (%s:%d) | %s | %s | %s |" % (
                i, v["name"], v["slot"], v["visibility"], v["declaredIn"], v["file"], v["line"],
                owner(x), cell(x.get("v3")), cell(x.get("note"))))
        lines += ["", "### External and public functions", "",
                  "| # | Function | Mutability | Declared in (line) | V3 owner | V3 symbol | Note |",
                  "| -- | -- | -- | -- | -- | -- | -- |"]
        for i, f in enumerate(data["functions"], 1):
            x = a["functions"][f["signature"]]
            lines.append("| %d | `%s` | %s | `%s` (%s:%d) | %s | %s | %s |" % (
                i, f["signature"], f["stateMutability"], f["declaredIn"], f["file"], f["line"],
                owner(x), cell(x.get("v3")), cell(x.get("note"))))
    return "\n".join(lines) + "\n"


def owner(x):
    return ", ".join("**Removed**" if t == "REMOVED" else "`%s`" % t for t in x["to"])


def main():
    syms = symbols()
    if "--symbols" in sys.argv:
        json.dump(syms, sys.stdout, indent=1)
        return
    with open(MAP_JSON) as fh:
        assignments = json.load(fh)
    errors = check(syms, assignments)
    if errors:
        sys.exit("ownership map is incomplete or stale:\n  " + "\n  ".join(errors))
    total = sum(len(d["variables"]) + len(d["functions"]) for d in syms.values())
    if "--check" in sys.argv:
        with open(MAP_MD) as fh:
            if fh.read() != render(syms, assignments):
                sys.exit("docs/v3/ownership-map.md is out of date: re-run without --check")
        print("ok: %d symbols, all assigned; ownership-map.md is current" % total)
        return
    with open(MAP_MD, "w") as fh:
        fh.write(render(syms, assignments))
    print("ok: %d symbols, all assigned; wrote %s" % (total, os.path.relpath(MAP_MD, ROOT)))


if __name__ == "__main__":
    main()
