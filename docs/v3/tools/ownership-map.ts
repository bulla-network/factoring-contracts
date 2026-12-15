/**
 * V2.2 -> V3 ownership map: symbol extraction, completeness check, and Markdown rendering.
 *
 * Usage (needs `forge` on PATH and `node_modules` installed; works from any cwd):
 *
 *   node_modules/.bin/ts-node docs/v3/tools/ownership-map.ts            # check, then write docs/v3/generated/ownership-map.md
 *   node_modules/.bin/ts-node docs/v3/tools/ownership-map.ts --check    # check only; non-zero exit on any mismatch
 *   node_modules/.bin/ts-node docs/v3/tools/ownership-map.ts --symbols  # print the extracted symbol list as JSON
 *
 * What it does:
 *
 * 1. Compiles the three V2.2 contracts (the pool and the queue from the frozen copy in test/reference/v2_2/) with `forge build --ast --extra-output storageLayout` into a temporary directory and walks
 *    each contract's linearized inheritance chain in the compiler AST. Every state variable
 *    (including private, constant, immutable and inherited ones), every external/public function
 *    (including inherited ones and the constructor) and every event (interfaces included) is a symbol.
 * 2. Cross-checks that list against two other compiler outputs of the same build: `methodIdentifiers`
 *    (every selector must be accounted for by a function or a public variable getter, and vice versa) and
 *    `storageLayout` (every storage slot label must be an extracted variable, and vice versa). Event names are cross-checked against the `event` entries of the contract ABI from the build
 *    output, both directions.
 * 3. Requires docs/v3/tools/ownership-map.json to assign every symbol, and to contain no assignment for a
 *    symbol that no longer exists. An assignment is {"to": [<V3 module>, ...] | ["REMOVED"],
 *    "v3": "<V3 symbol>", "note": "<why>"}. REMOVED needs a note (the reason).
 */
import { execFileSync } from 'child_process';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';

const ROOT = path.resolve(__dirname, '..', '..', '..');
const MAP_JSON = path.join(ROOT, 'docs', 'v3', 'tools', 'ownership-map.json');
const MAP_MD = path.join(ROOT, 'docs', 'v3', 'generated', 'ownership-map.md');

// The V2.2 pool and queue are read from the frozen reference copy (test/reference/README.md):
// contracts/ is carved into V3 and no longer holds them.
const TARGETS: [string, string][] = [
    ['test/reference/v2_2/BullaFactoring.sol', 'BullaFactoringV2_2'],
    ['test/reference/v2_2/RedemptionQueue.sol', 'RedemptionQueue'],
    ['contracts/BullaFactoringFactoryV2_1.sol', 'BullaFactoringFactoryV2_1'],
];

// Every value allowed in an assignment's "to" list.
const MODULES = [
    'PoolCore',
    'PoolSettings',
    'DemandBook',
    'TrancheVault',
    'NoticeFifoQueue',
    'InvoiceFactoringModule',
    'UnderwriterModule',
    'FeeEscrow',
    'FactoringLens',
    'PoolFactory',
    'ProtocolRegistry',
    'REMOVED',
];

// --- compiler AST shapes (only the fields this tool reads) -------------------------------

interface AstNode {
    nodeType: string;
    id?: number;
    name?: string;
    src?: string;
    stateVariable?: boolean;
    visibility?: string;
    mutability?: string;
    kind?: string;
    stateMutability?: string;
    functionSelector?: string;
    implemented?: boolean;
    contractKind?: string;
    linearizedBaseContracts?: number[];
    nodes?: AstNode[];
    typeDescriptions?: { typeString: string };
}

interface SourceUnitAst {
    absolutePath: string;
    nodes: AstNode[];
}

interface AbiEntry {
    type: string;
    name?: string;
}

interface BuildArtifact {
    ast?: SourceUnitAst;
    abi?: AbiEntry[];
    methodIdentifiers?: Record<string, string>;
    storageLayout?: { storage: StorageSlot[] };
}

interface ContractAst {
    node: AstNode;
    path: string;
    built: BuildArtifact | null; // the artifact built for this contract itself: ABI, selectors, storage layout
}

// --- extracted symbols -------------------------------------------------------------------

interface VariableSym {
    name: string;
    visibility: string;
    mutability: string;
    type: string;
    selector: string | null;
    declaredIn: string;
    file: string;
    line: number;
    slot?: string;
    getter?: string | null;
}

interface FunctionSym {
    name: string;
    selector: string | null;
    visibility: string;
    stateMutability: string;
    declaredIn: string;
    file: string;
    line: number;
    signature: string;
}

interface EventSym {
    name: string;
    declaredIn: string;
    file: string;
    line: number;
}

interface ContractSyms {
    variables: VariableSym[];
    functions: FunctionSym[];
    events: EventSym[];
    selectorCount: number;
    slotLabelCount: number;
}

interface Assignment {
    to?: string[];
    v3?: string;
    note?: string;
}

interface StorageSlot {
    label: string;
    slot: string;
    offset: number;
}

// --- helpers ------------------------------------------------------------------------------

function fail(message: string): never {
    process.stderr.write(message + '\n');
    process.exit(1);
}

function run(cmd: string[]): string {
    try {
        return execFileSync(cmd[0], cmd.slice(1), {
            cwd: ROOT,
            encoding: 'utf-8',
            maxBuffer: 64 * 1024 * 1024,
            stdio: ['ignore', 'pipe', 'pipe'],
        });
    } catch (err) {
        const e = err as { stderr?: string };
        fail(`command failed: ${cmd.join(' ')}\n${(e.stderr || '').slice(-4000)}`);
    }
}

/** {contract AST id: contract AST + source path + (for targets) built ABI}, from `forge build --ast`. */
function loadAsts(): Map<number, ContractAst> {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'ownership-map-'));
    try {
        run([
            'forge',
            'build',
            '--ast',
            '--skip',
            'test',
            '--skip',
            'script',
            '--no-metadata',
            '--extra-output',
            'storageLayout',
            '--out',
            path.join(tmp, 'out'),
            '--cache-path',
            path.join(tmp, 'cache'),
            ...TARGETS.map(([p]) => p),
        ]);
        const contracts = new Map<number, ContractAst>();
        const walk = (dir: string): void => {
            for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
                const full = path.join(dir, entry.name);
                if (entry.isDirectory()) {
                    if (entry.name !== 'build-info') walk(full);
                } else if (entry.name.endsWith('.json')) {
                    let artifact: BuildArtifact;
                    try {
                        artifact = JSON.parse(fs.readFileSync(full, 'utf-8')) as BuildArtifact;
                    } catch {
                        continue;
                    }
                    const ast = artifact.ast;
                    if (!ast) continue;
                    const base = entry.name.slice(0, -'.json'.length);
                    for (const node of ast.nodes) {
                        if (node.nodeType === 'ContractDefinition' && node.id !== undefined) {
                            // Each artifact carries the AST of its whole source file, so several artifacts
                            // describe the same contract; keep the artifact built for that name.
                            const prev = contracts.get(node.id);
                            const built = node.name === base && artifact.abi ? artifact : prev ? prev.built : null;
                            contracts.set(node.id, { node, path: ast.absolutePath, built });
                        }
                    }
                }
            }
        };
        walk(path.join(tmp, 'out'));
        return contracts;
    } finally {
        fs.rmSync(tmp, { recursive: true, force: true });
    }
}

const sourceCache = new Map<string, Buffer>();

function lineOf(relPath: string, src: string): number {
    if (!sourceCache.has(relPath)) {
        sourceCache.set(relPath, fs.readFileSync(path.join(ROOT, relPath)));
    }
    const buf = sourceCache.get(relPath)!;
    const offset = parseInt(src.split(':')[0], 10);
    let line = 1;
    for (let i = 0; i < offset; i++) if (buf[i] === 0x0a) line++;
    return line;
}

function short(relPath: string): string {
    return relPath.replace('node_modules/@openzeppelin/contracts/', '@openzeppelin/');
}

/** Returns (variables, functions, events, ABI) for one target, most-derived declaration first. */
function extract(
    contracts: Map<number, ContractAst>,
    targetPath: string,
    targetName: string,
): { variables: VariableSym[]; functions: FunctionSym[]; events: EventSym[]; built: BuildArtifact | null } {
    const target = [...contracts.values()].find(c => c.node.name === targetName && c.path === targetPath);
    if (!target) fail(`contract ${targetName} not found in ${targetPath}`);
    const variables: VariableSym[] = [];
    const functions: FunctionSym[] = [];
    const events: EventSym[] = [];
    const seenSelectors = new Set<string>();
    const seenEvents = new Set<string>();
    for (const cid of target.node.linearizedBaseContracts!) {
        const { node, path: srcPath } = contracts.get(cid)!;
        for (const item of node.nodes!) {
            const kind = item.nodeType;
            if (kind === 'VariableDeclaration' && item.stateVariable) {
                const mutability = item.mutability || 'mutable';
                variables.push({
                    name: item.name!,
                    visibility: item.visibility!,
                    mutability,
                    type: item.typeDescriptions!.typeString,
                    selector: item.functionSelector || null,
                    declaredIn: node.name!,
                    file: short(srcPath),
                    line: lineOf(srcPath, item.src!),
                });
                if (item.functionSelector) seenSelectors.add(item.functionSelector);
            } else if (kind === 'FunctionDefinition') {
                if (item.kind === 'constructor') {
                    if (cid === target.node.id) {
                        functions.push({
                            name: 'constructor',
                            selector: null,
                            visibility: 'public',
                            stateMutability: item.stateMutability!,
                            declaredIn: node.name!,
                            file: short(srcPath),
                            line: lineOf(srcPath, item.src!),
                            signature: 'constructor',
                        });
                    }
                    continue;
                }
                if (item.visibility !== 'external' && item.visibility !== 'public') continue;
                const selector = item.functionSelector;
                if (selector === undefined || seenSelectors.has(selector)) {
                    continue; // overridden by a more-derived declaration (or by a public variable getter)
                }
                if (!item.implemented && node.contractKind === 'interface') {
                    // An interface declaration with no implementation further down the chain would make
                    // the target abstract; the implementing declaration has already been recorded.
                    continue;
                }
                seenSelectors.add(selector);
                functions.push({
                    name: item.name!,
                    selector,
                    visibility: item.visibility,
                    stateMutability: item.stateMutability!,
                    declaredIn: node.name!,
                    file: short(srcPath),
                    line: lineOf(srcPath, item.src!),
                    signature: '',
                });
            } else if (kind === 'EventDefinition') {
                if (!seenEvents.has(item.name!)) {
                    seenEvents.add(item.name!);
                    events.push({
                        name: item.name!,
                        declaredIn: node.name!,
                        file: short(srcPath),
                        line: lineOf(srcPath, item.src!),
                    });
                }
            }
        }
    }
    return { variables, functions, events, built: target.built };
}

function symbols(): Record<string, ContractSyms> {
    const contracts = loadAsts();
    const out: Record<string, ContractSyms> = {};
    for (const [targetPath, name] of TARGETS) {
        const { variables, functions, events, built } = extract(contracts, targetPath, name);
        if (!built || !built.abi || !built.methodIdentifiers || !built.storageLayout) {
            fail(`${name}: the build output has no ABI, methodIdentifiers or storageLayout for it`);
        }
        const abi = built.abi;
        const methodIds = built.methodIdentifiers;
        const layout = built.storageLayout.storage;
        const bySelector = new Map<string, string>();
        for (const [sig, sel] of Object.entries(methodIds)) bySelector.set(sel, sig);
        const slots = new Map<string, StorageSlot>(layout.map(s => [s.label, s]));

        const errors: string[] = [];
        const astSelectors = new Set<string>([
            ...functions.filter(f => f.selector).map(f => f.selector!),
            ...variables.filter(v => v.selector).map(v => v.selector!),
        ]);
        for (const sel of [...new Set([...bySelector.keys()].filter(s => !astSelectors.has(s)))].sort()) {
            errors.push(`${name}: selector ${sel} (${bySelector.get(sel)}) is in methodIdentifiers but was not extracted`);
        }
        for (const sel of [...astSelectors].filter(s => !bySelector.has(s)).sort()) {
            errors.push(`${name}: extracted selector ${sel} is not in methodIdentifiers`);
        }
        const storageVars = new Set(variables.filter(v => v.mutability === 'mutable').map(v => v.name));
        for (const label of [...new Set([...slots.keys()].filter(l => !storageVars.has(l)))].sort()) {
            errors.push(`${name}: storage slot label ${label} is in storageLayout but was not extracted`);
        }
        for (const label of [...storageVars].filter(l => !slots.has(l)).sort()) {
            errors.push(`${name}: extracted variable ${label} is not in storageLayout`);
        }
        const abiEventNames = new Set(abi.filter(e => e.type === 'event' && e.name).map(e => e.name!));
        const extractedEventNames = new Set(events.map(e => e.name));
        for (const ev of [...abiEventNames].filter(e => !extractedEventNames.has(e)).sort()) {
            errors.push(`${name}: event ${ev} is in the ABI but was not extracted`);
        }
        for (const ev of [...extractedEventNames].filter(e => !abiEventNames.has(e)).sort()) {
            errors.push(`${name}: extracted event ${ev} is not in the ABI`);
        }
        if (errors.length) {
            fail('symbol extraction does not match the compiler outputs:\n  ' + errors.join('\n  '));
        }

        for (const f of functions) {
            f.signature = f.selector ? bySelector.get(f.selector)! : 'constructor';
        }
        for (const v of variables) {
            const slot = slots.get(v.name);
            v.slot = slot ? `${slot.slot}+${slot.offset}` : v.mutability;
            v.getter = v.selector ? bySelector.get(v.selector) || null : null;
        }
        out[name] = {
            variables,
            functions,
            events,
            selectorCount: bySelector.size,
            slotLabelCount: slots.size,
        };
    }
    return out;
}

function check(syms: Record<string, ContractSyms>, assignments: Record<string, unknown>): string[] {
    const errors: string[] = [];
    const asg = assignments as Record<string, Record<string, Record<string, Assignment>>>;
    for (const [contract, data] of Object.entries(syms)) {
        const assigned = asg[contract] || {};
        const groups: ['variables' | 'functions' | 'events', 'name' | 'signature'][] = [
            ['variables', 'name'],
            ['functions', 'signature'],
            ['events', 'name'],
        ];
        for (const [group, key] of groups) {
            const have = new Set((data[group] as unknown as Record<string, string>[]).map(s => s[key]));
            const mapped = assigned[group] || {};
            for (const missing of [...have].filter(h => !(h in mapped)).sort()) {
                errors.push(`${contract}.${missing}: UNASSIGNED`);
            }
            for (const stale of Object.keys(mapped)
                .filter(m => !have.has(m))
                .sort()) {
                errors.push(`${contract}.${stale}: assigned but no longer exists in the source`);
            }
            for (const [sym, a] of Object.entries(mapped)) {
                const to = a.to || [];
                if (!to.length || to.some(t => !MODULES.includes(t))) {
                    errors.push(`${contract}.${sym}: 'to' must be a non-empty list drawn from ${MODULES}`);
                }
                if (to.includes('REMOVED') && (to.length !== 1 || !a.note)) {
                    errors.push(`${contract}.${sym}: REMOVED must stand alone and carry a reason in 'note'`);
                }
                if (!to.includes('REMOVED') && !a.v3) {
                    errors.push(`${contract}.${sym}: an assigned symbol needs its V3 counterpart in 'v3'`);
                }
            }
        }
    }
    for (const contract of Object.keys(assignments)) {
        if (!(contract in syms) && !contract.startsWith('_')) {
            errors.push(`${contract}: not one of the mapped contracts`);
        }
    }
    return errors;
}

function cell(text: string | undefined): string {
    return (text || '').replace(/\|/g, '\\|').replace(/\n/g, ' ');
}

function owner(x: Assignment): string {
    return (x.to || []).map(t => (t === 'REMOVED' ? '**Removed**' : `\`${t}\``)).join(', ');
}

function render(syms: Record<string, ContractSyms>, assignments: Record<string, unknown>): string {
    const asg = assignments as Record<string, Record<string, Record<string, Assignment>>>;
    const preamble = (assignments._preamble || []) as string[];
    const lines: string[] = [
        '<!-- GENERATED by docs/v3/tools/ownership-map.ts from docs/v3/tools/ownership-map.json. Do not edit by hand. -->',
        '',
        '# V2.2 -> V3 ownership map',
        '',
    ];
    lines.push(...preamble, '');
    lines.push(
        'Generated by `docs/v3/tools/ownership-map.ts` from the compiler output and `docs/v3/tools/ownership-map.json`. Do not edit this file: edit the JSON, which is kept by hand.',
        '',
    );
    lines.push(
        '## Totals',
        '',
        '| V2.2 contract | State variables | External/public functions | Events | ABI selectors | Storage slot labels | Unassigned |',
        '| -- | -- | -- | -- | -- | -- | -- |',
    );
    for (const [contract, data] of Object.entries(syms)) {
        lines.push(
            `| \`${contract}\` | ${data.variables.length} | ${data.functions.length} | ${data.events.length} | ${data.selectorCount} | ${data.slotLabelCount} | 0 |`,
        );
    }
    lines.push(
        '',
        'Assignments by V3 owner (a symbol split across two modules counts once for each):',
        '',
        '| V3 owner | ' +
            Object.keys(syms)
                .map(c => `\`${c}\``)
                .join(' | ') +
            ' |',
        '| -- |' + ' -- |'.repeat(Object.keys(syms).length),
    );
    for (const module of MODULES) {
        const counts = Object.keys(syms).map(contract => {
            const a = asg[contract];
            return String(
                ['variables', 'functions', 'events'].flatMap(g => Object.values(a[g] || {})).filter(x => (x.to || []).includes(module))
                    .length,
            );
        });
        lines.push(`| ${module === 'REMOVED' ? '**Removed**' : `\`${module}\``} | ${counts.join(' | ')} |`);
    }
    for (const [contract, data] of Object.entries(syms)) {
        const a = asg[contract];
        lines.push(
            '',
            `## \`${contract}\``,
            '',
            '### State variables',
            '',
            '| # | Variable | Slot | Visibility | Declared in (line) | V3 owner | V3 symbol | Note |',
            '| -- | -- | -- | -- | -- | -- | -- | -- |',
        );
        data.variables.forEach((v, i) => {
            const x = a.variables[v.name];
            lines.push(
                `| ${i + 1} | \`${v.name}\` | ${v.slot} | ${v.visibility} | \`${v.declaredIn}\` (${v.file}:${v.line}) | ${owner(
                    x,
                )} | ${cell(x.v3)} | ${cell(x.note)} |`,
            );
        });
        lines.push(
            '',
            '### External and public functions',
            '',
            '| # | Function | Mutability | Declared in (line) | V3 owner | V3 symbol | Note |',
            '| -- | -- | -- | -- | -- | -- | -- |',
        );
        data.functions.forEach((f, i) => {
            const x = a.functions[f.signature];
            lines.push(
                `| ${i + 1} | \`${f.signature}\` | ${f.stateMutability} | \`${f.declaredIn}\` (${f.file}:${f.line}) | ${owner(x)} | ${cell(
                    x.v3,
                )} | ${cell(x.note)} |`,
            );
        });
        lines.push(
            '',
            '### Events',
            '',
            '| # | Event | Declared in (line) | V3 owner | V3 symbol | Note |',
            '| -- | -- | -- | -- | -- | -- |',
        );
        data.events.forEach((e, i) => {
            const x = a.events[e.name];
            lines.push(
                `| ${i + 1} | \`${e.name}\` | \`${e.declaredIn}\` (${e.file}:${e.line}) | ${owner(x)} | ${cell(x.v3)} | ${cell(x.note)} |`,
            );
        });
    }
    return lines.join('\n') + '\n';
}

function main(): void {
    const syms = symbols();
    if (process.argv.includes('--symbols')) {
        process.stdout.write(JSON.stringify(syms, null, 1));
        return;
    }
    const assignments = JSON.parse(fs.readFileSync(MAP_JSON, 'utf-8')) as Record<string, unknown>;
    const errors = check(syms, assignments);
    if (errors.length) {
        fail('ownership map is incomplete or stale:\n  ' + errors.join('\n  '));
    }
    const total = Object.values(syms).reduce((n, d) => n + d.variables.length + d.functions.length + d.events.length, 0);
    if (process.argv.includes('--check')) {
        process.stdout.write(`ok: ${total} symbols, all assigned\n`);
        return;
    }
    fs.mkdirSync(path.dirname(MAP_MD), { recursive: true });
    fs.writeFileSync(MAP_MD, render(syms, assignments));
    process.stdout.write(`ok: ${total} symbols, all assigned; wrote ${path.relative(ROOT, MAP_MD)}\n`);
}

main();
