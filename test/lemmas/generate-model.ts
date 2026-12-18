/**
 * Generates the integer model of contracts/libraries/WaterfallMath.sol that the z3 lemmas of test/lemmas/ are
 * proved on, a Foundry test that checks the model against the compiled library, and the lemmas that are stated
 * as Solidity properties.
 *
 *   test/lemmas/model.generated.smt2                           the model: each Solidity function as integer formulas
 *   test/foundry/v3/math/WaterfallMathModel.generated.t.sol    values the model computes, asserted on the library
 *   test/lemmas/properties.generated.smt2                      the properties of WaterfallMathProperties.t.sol as lemmas
 *
 * The three files are generated and committed. Nobody edits them: change WaterfallMath.sol or
 * WaterfallMathProperties.t.sol, then run
 *
 *   node_modules/.bin/ts-node test/lemmas/generate-model.ts            # writes the two files (make lemmas_model)
 *   node_modules/.bin/ts-node test/lemmas/generate-model.ts --check    # exits 1 when a committed file is stale
 *
 * The check is part of `make test`, which runs on every pull request, and of `make lemmas`.
 *
 * How the model is made. The Solidity source is parsed, and every function of the library becomes one SMT-LIB
 * `define-fun` per value it returns, over the integers: `+ - *` are the integer operations, `/` is `div`, `%` is
 * `mod`, `a >> n` is `(div a (pow2 n))`, `c ? a : b` and `if` are `ite`, a local variable is a `let`, and a call
 * of another function of the library is an application of its `define-fun`. Solidity 0.8 reverts when an
 * addition, a subtraction or a multiplication leaves [0, 2**256) and when a divisor is zero, so a call that
 * returns has computed exactly these integer formulas.
 *
 * What the generator refuses. Anything it does not translate exactly stops it with an error that names the line:
 * a loop, an `unchecked` block, assembly, a type other than `uint256`, `bool` and the structs of the library, a
 * cast, a call of anything that is not a function of the library. It never guesses.
 *
 * How a property becomes a lemma. test/foundry/v3/math/WaterfallMathProperties.t.sol states properties of the
 * library as fuzz tests named after the invariant they belong to. The same text is read as a lemma over the
 * integers: bounds and assumptions are hypotheses, assertions are claims, `// step:` comments are steps of the
 * proof. The comment at the top of that file gives the reading in full. So a property is written once, in
 * Solidity, fuzzed by Forge on the compiled library and proved by z3 for every input.
 *
 * How the generator itself is checked. For every function it draws inputs from a fixed seed, evaluates the model
 * on them and writes the results into the Foundry test, which `make test` runs on every pull request. A
 * translation mistake makes the model and the compiled library disagree there.
 */
import * as fs from 'fs';
import * as path from 'path';

// eslint-disable-next-line @typescript-eslint/no-var-requires
const parser = require('@solidity-parser/parser');

const ROOT = path.resolve(__dirname, '..', '..');
const SOURCE = 'contracts/libraries/WaterfallMath.sol';
const LIBRARY = 'WaterfallMath';
const GENERATOR = 'test/lemmas/generate-model.ts';
export const MODEL = 'test/lemmas/model.generated.smt2';
export const VECTORS = 'test/foundry/v3/math/WaterfallMathModel.generated.t.sol';
const PROPERTIES = 'test/foundry/v3/math/WaterfallMathProperties.t.sol';
export const LEMMAS = 'test/lemmas/properties.generated.smt2';
const INVARIANTS = 'docs/v3/invariants.md';
const WIDTH = 100;
// Vectors written for one function: between MIN_VECTORS and MAX_VECTORS, chosen among CANDIDATES inputs on
// which it returns.
const MIN_VECTORS = 3;
const MAX_VECTORS = 12;
const CANDIDATES = 1000;
const UINT256_MAX = (BigInt(1) << BigInt(256)) - BigInt(1);

// ---- S-expressions -------------------------------------------------------------------------------------------

/** A symbol, an application `[head, ...arguments]`, or `['let', [[name, value], ...], body]`. */
type Sexp = string | Sexp[];
type Sort = 'Int' | 'Bool';

const isLet = (e: Sexp): e is ['let', [string, Sexp][], Sexp] => Array.isArray(e) && e[0] === 'let';

function flat(e: Sexp): string {
    if (typeof e === 'string') return e;
    return `(${e.map(flat).join(' ')})`;
}

function equal(a: Sexp, b: Sexp): boolean {
    return flat(a) === flat(b);
}

function freeSymbols(e: Sexp, into: Set<string> = new Set()): Set<string> {
    if (typeof e === 'string') {
        into.add(e);
    } else if (isLet(e)) {
        for (const [, value] of e[1]) freeSymbols(value, into);
        const body = freeSymbols(e[2]);
        for (const [name] of e[1]) body.delete(name);
        body.forEach(name => into.add(name));
    } else {
        for (const part of e) freeSymbols(part, into);
    }
    return into;
}

/** Drops the bindings nothing reads, `(let ((x e)) x)` and an `ite` with two equal branches. */
function simplify(e: Sexp): Sexp {
    if (typeof e === 'string') return e;
    if (isLet(e)) {
        const body = simplify(e[2]);
        const used = freeSymbols(body);
        const bindings = e[1].filter(([name]) => used.has(name)).map(([name, value]) => [name, simplify(value)]);
        if (bindings.length === 0) return body;
        if (bindings.length === 1 && body === bindings[0][0]) return bindings[0][1];
        return ['let', bindings, body];
    }
    const parts = e.map(simplify);
    if (parts[0] === 'ite' && equal(parts[2], parts[3])) return parts[2];
    return parts;
}

function pretty(e: Sexp, indent: number): string {
    const oneLine = flat(e);
    if (typeof e === 'string' || indent + oneLine.length <= WIDTH) return oneLine;
    const pad = ' '.repeat(indent);
    if (isLet(e)) {
        const bindings = e[1].map(([name, value], i) => {
            const lead = i === 0 ? '' : `\n${pad}      `;
            return `${lead}(${name} ${pretty(value, indent + 8 + name.length)})`;
        });
        return `(let (${bindings.join('')})\n${pad}${pretty(e[2], indent)})`;
    }
    const [head, first, ...rest] = e;
    const start = `(${flat(head)} ${flat(first)}`;
    const lines = rest.map(part => `\n${pad}  ${pretty(part, indent + 2)}`);
    if (indent + start.length <= WIDTH) return `${start}${lines.join('')})`;
    return `(${flat(head)}\n${pad}  ${pretty(first, indent + 2)}${lines.join('')})`;
}

// ---- The Solidity source -------------------------------------------------------------------------------------

/* eslint-disable @typescript-eslint/no-explicit-any */
type Node = any;

interface Leaf {
    /** Path below the variable: '' for a `uint256` or a `bool`, `a.b` for the field `b` of the field `a`. */
    path: string;
    sort: Sort;
}

interface Output {
    /** Name of the `define-fun`. */
    name: string;
    sort: Sort;
    /** The variable the function returns when it ends without a `return`, if the return value is named. */
    variable?: string;
    /** Solidity expression that reads this value from the result of a call, `r` being the result. */
    read: string;
}

interface Fn {
    name: string;
    node: Node;
    params: { name: string; sort: Sort }[];
    outputs: Output[];
    calls: Set<string>;
    signature: string;
}

interface Definition {
    output: Output;
    body: Sexp;
}

/** One Solidity file: its text, and the two things a translation asks of it. */
class Source {
    constructor(readonly file: string, readonly content: string) {}

    refuse(node: Node, what: string): never {
        throw new Error(`${this.file}:${node.loc.start.line}: ${what} is not translated. ${GENERATOR} must learn it first.`);
    }

    /** For what is understood and wrong. */
    reject(node: Node, why: string): never {
        throw new Error(`${this.file}:${node.loc.start.line}: ${why}`);
    }

    text(node: Node): string {
        return this.content.slice(node.range[0], node.range[1] + 1).replace(/\s+/g, ' ');
    }
}

class Library {
    readonly constants = new Map<string, string>();
    readonly structs = new Map<string, Node>();
    readonly functions = new Map<string, Fn>();
    usesShift = false;
    usesMax = false;

    constructor(readonly src: Source) {
        const ast = parser.parse(src.content, { loc: true, range: true });
        const libraries = ast.children.filter((c: Node) => c.type === 'ContractDefinition');
        if (libraries.length !== 1 || libraries[0].name !== LIBRARY || libraries[0].kind !== 'library') {
            throw new Error(`${SOURCE}: expected exactly the library ${LIBRARY}`);
        }
        for (const node of libraries[0].subNodes) {
            if (node.type === 'StructDefinition') {
                this.structs.set(node.name, node);
            } else if (node.type === 'StateVariableDeclaration') {
                const variable = node.variables[0];
                if (!variable.isDeclaredConst || node.variables.length !== 1) this.refuse(node, 'a state variable');
                this.sortOf(variable.typeName, node);
                this.constants.set(variable.name, this.literal(variable.expression));
            } else if (node.type !== 'FunctionDefinition') {
                this.refuse(node, node.type);
            }
        }
        for (const node of libraries[0].subNodes) {
            if (node.type === 'FunctionDefinition') this.functions.set(node.name, this.declare(node));
        }
    }

    refuse(node: Node, what: string): never {
        return this.src.refuse(node, what);
    }

    text(node: Node): string {
        return this.src.text(node);
    }

    private literal(node: Node): string {
        if (node.type !== 'NumberLiteral' || node.subdenomination) this.refuse(node, `the literal ${this.text(node)}`);
        const digits = node.number.replace(/_/g, '');
        if (!/^[0-9]+$/.test(digits)) this.refuse(node, `the literal ${node.number}`);
        return BigInt(digits).toString();
    }

    private sortOf(typeName: Node, at: Node, src: Source = this.src): Sort {
        if (typeName.type === 'ElementaryTypeName' && typeName.name === 'uint256') return 'Int';
        if (typeName.type === 'ElementaryTypeName' && typeName.name === 'bool') return 'Bool';
        return src.refuse(at, `the type ${src.text(typeName)}`);
    }

    /** The `uint256` and `bool` values a variable of this type holds, a struct being its fields in order. */
    leaves(typeName: Node, at: Node, src: Source = this.src): Leaf[] {
        if (typeName.type !== 'UserDefinedTypeName') return [{ path: '', sort: this.sortOf(typeName, at, src) }];
        const struct = this.structs.get(typeName.namePath);
        if (!struct) src.refuse(at, `the type ${typeName.namePath}`);
        const result: Leaf[] = [];
        for (const member of struct.members) {
            for (const leaf of this.leaves(member.typeName, member)) {
                result.push({ path: join(member.name, leaf.path), sort: leaf.sort });
            }
        }
        return result;
    }

    private declare(node: Node): Fn {
        if (!node.body || node.visibility !== 'internal' || node.stateMutability !== 'pure' || node.modifiers.length) {
            this.refuse(node, `the function ${node.name} (only internal pure functions are)`);
        }
        const params: Fn['params'] = [];
        for (const p of node.parameters) {
            if (!p.name) this.refuse(p, 'a parameter without a name');
            for (const leaf of this.leaves(p.typeName, p)) params.push({ name: join(p.name, leaf.path), sort: leaf.sort });
        }
        const returns: Node[] = node.returnParameters || [];
        if (returns.length === 0) this.refuse(node, `the function ${node.name}, which returns nothing`);
        const outputs: Output[] = [];
        for (const r of returns) {
            if (returns.length > 1 && !r.name) this.refuse(r, 'one of several return values without a name');
            const prefix = returns.length > 1 ? join(node.name, r.name) : node.name;
            for (const leaf of this.leaves(r.typeName, r)) {
                outputs.push({
                    name: join(prefix, leaf.path),
                    sort: leaf.sort,
                    variable: r.name ? join(r.name, leaf.path) : undefined,
                    read: returns.length > 1 ? join(r.name, leaf.path) : join('r', leaf.path),
                });
            }
        }
        const declaration = (v: Node) => this.text(v);
        const signature =
            `function ${node.name}(${node.parameters.map(declaration).join(', ')}) ` + `returns (${returns.map(declaration).join(', ')})`;
        return { name: node.name, node, params, outputs, calls: new Set(), signature };
    }
}

function join(a: string, b: string): string {
    return b === '' ? a : `${a}.${b}`;
}

// ---- One function --------------------------------------------------------------------------------------------

/** What a statement list is translated for: the value the function returns, or the value a variable ends with. */
type Goal = { output: number } | { variable: string };

class Translation {
    /** Declared type of every parameter, return value and local variable of the function. */
    protected readonly types = new Map<string, Node>();

    /**
     * `src` is the file the function is in. `qualified` is false inside the library, where its functions and
     * constants are called by their name, and true outside it, where they are called `WaterfallMath.name`.
     */
    constructor(
        protected readonly lib: Library,
        protected readonly fn: Fn,
        protected readonly src: Source = lib.src,
        protected readonly qualified = false,
    ) {
        const node = fn.node;
        for (const p of [...node.parameters, ...(node.returnParameters || [])]) {
            if (p.name) this.declare(p);
        }
        this.declareLocals(node.body);
    }

    definitions(): Definition[] {
        const bound = new Set(this.fn.params.map(p => p.name));
        return this.fn.outputs.map((output, index) => ({
            output,
            body: simplify(this.sequence(this.fn.node.body.statements, bound, { output: index })),
        }));
    }

    protected declare(variable: Node): void {
        if (this.types.has(variable.name) || this.lib.constants.has(variable.name)) {
            this.src.refuse(variable, `a second declaration of ${variable.name}`);
        }
        this.lib.leaves(variable.typeName, variable, this.src);
        this.types.set(variable.name, variable.typeName);
    }

    protected declareLocals(node: Node): void {
        if (!node || typeof node !== 'object') return;
        if (Array.isArray(node)) return node.forEach(child => this.declareLocals(child));
        if (node.type === 'VariableDeclarationStatement') {
            for (const variable of node.variables) {
                if (!variable && !this.qualified) this.src.refuse(node, 'a declaration that skips a value');
                if (variable) this.declare(variable);
            }
            return;
        }
        for (const key of Object.keys(node)) {
            if (key !== 'loc' && key !== 'range') this.declareLocals(node[key]);
        }
    }

    // -- variables

    /** `a`, `a.b`, `a.b.c` for an identifier or a member access on a variable; undefined otherwise. */
    protected pathOf(e: Node): string | undefined {
        if (e.type === 'Identifier') return this.types.has(e.name) ? e.name : undefined;
        if (e.type === 'MemberAccess') {
            const base = this.pathOf(e.expression);
            return base === undefined ? undefined : `${base}.${e.memberName}`;
        }
        return undefined;
    }

    /** The values held under a path, each with its full name. */
    protected leavesAt(variablePath: string, at: Node): { name: string; sort: Sort }[] {
        const [variable, ...members] = variablePath.split('.');
        let typeName = this.types.get(variable);
        for (const member of members) {
            const struct = typeName.type === 'UserDefinedTypeName' ? this.lib.structs.get(typeName.namePath) : undefined;
            const field = struct && struct.members.find((m: Node) => m.name === member);
            if (!field) this.src.refuse(at, `the member ${member} of ${variablePath}`);
            typeName = field.typeName;
        }
        return this.lib.leaves(typeName, at, this.src).map(leaf => ({ name: join(variablePath, leaf.path), sort: leaf.sort }));
    }

    /** A variable not assigned yet holds the default value of its type. */
    protected read(leaf: { name: string; sort: Sort }, bound: Set<string>): Sexp {
        if (bound.has(leaf.name)) return leaf.name;
        return leaf.sort === 'Int' ? '0' : 'false';
    }

    // -- expressions

    /** One `uint256` or `bool` value. */
    protected expression(e: Node, bound: Set<string>): Sexp {
        const values = this.values(e, bound);
        if (values.length !== 1) this.src.refuse(e, `${this.src.text(e)} where one value is expected`);
        return values[0];
    }

    /** The values of an expression: one, or several for a tuple, a struct or a call that returns several. */
    protected values(e: Node, bound: Set<string>): Sexp[] {
        const variablePath = this.pathOf(e);
        if (variablePath !== undefined) return this.leavesAt(variablePath, e).map(leaf => this.read(leaf, bound));
        switch (e.type) {
            case 'NumberLiteral':
                if (e.subdenomination || !/^[0-9_]+$/.test(e.number)) break;
                return [BigInt(e.number.replace(/_/g, '')).toString()];
            case 'BooleanLiteral':
                return [e.value ? 'true' : 'false'];
            case 'Identifier':
                if (!this.qualified && this.lib.constants.has(e.name)) return [e.name];
                break;
            case 'TupleExpression': {
                if (e.isArray || e.components.some((c: Node) => !c)) break;
                return e.components.flatMap((c: Node) => this.values(c, bound));
            }
            case 'MemberAccess': {
                const of = e.expression;
                const isConstant = of.type === 'Identifier' && of.name === LIBRARY && this.lib.constants.has(e.memberName);
                if (this.qualified && isConstant) return [e.memberName];
                const isTypeOfUint256 =
                    of.type === 'FunctionCall' &&
                    of.expression.type === 'Identifier' &&
                    of.expression.name === 'type' &&
                    of.arguments.length === 1 &&
                    of.arguments[0].type === 'ElementaryTypeName' &&
                    of.arguments[0].name === 'uint256';
                if (isTypeOfUint256 && e.memberName === 'max') {
                    this.lib.usesMax = true;
                    return ['MAX_UINT256'];
                }
                break;
            }
            case 'Conditional':
                return [
                    [
                        'ite',
                        this.expression(e.condition, bound),
                        this.expression(e.trueExpression, bound),
                        this.expression(e.falseExpression, bound),
                    ],
                ];
            case 'UnaryOperation':
                if (e.operator === '!' && e.isPrefix) return [['not', this.expression(e.subExpression, bound)]];
                break;
            case 'BinaryOperation': {
                const operators: { [solidity: string]: string } = {
                    '+': '+',
                    '-': '-',
                    '*': '*',
                    '/': 'div',
                    '%': 'mod',
                    '<': '<',
                    '>': '>',
                    '<=': '<=',
                    '>=': '>=',
                    '==': '=',
                    '&&': 'and',
                    '||': 'or',
                };
                const left = () => this.expression(e.left, bound);
                const right = () => this.expression(e.right, bound);
                if (operators[e.operator]) return [[operators[e.operator], left(), right()]];
                if (e.operator === '!=') return [['not', ['=', left(), right()]]];
                if (e.operator === '>>') {
                    this.lib.usesShift = true;
                    return [['div', left(), ['pow2', right()]]];
                }
                break;
            }
            case 'FunctionCall': {
                const callee = this.callee(e.expression);
                if (!callee || e.names.length > 0) break;
                const args = e.arguments.flatMap((a: Node) => this.values(a, bound));
                if (args.length !== callee.params.length) break;
                this.fn.calls.add(callee.name);
                return callee.outputs.map(output => [output.name, ...args]);
            }
        }
        return this.src.refuse(e, `the expression ${this.src.text(e)}`);
    }

    /** The function of the library an expression names, if it names one. */
    protected callee(e: Node): Fn | undefined {
        if (!this.qualified) return e.type === 'Identifier' ? this.lib.functions.get(e.name) : undefined;
        const inLibrary = e.type === 'MemberAccess' && e.expression.type === 'Identifier' && e.expression.name === LIBRARY;
        return inLibrary ? this.lib.functions.get(e.memberName) : undefined;
    }

    // -- statements

    protected targets(e: Node): { name: string; sort: Sort }[] {
        if (e.type === 'TupleExpression' && !e.isArray && e.components.every((c: Node) => c)) {
            return e.components.flatMap((c: Node) => this.targets(c));
        }
        const variablePath = this.pathOf(e);
        if (variablePath === undefined) this.src.refuse(e, `an assignment to ${this.src.text(e)}`);
        return this.leavesAt(variablePath, e);
    }

    /** `[names, values]` of an assignment or of a declaration with a value; undefined for anything else. */
    protected assignment(s: Node, bound: Set<string>): [string, Sexp][] | undefined {
        let targets: { name: string; sort: Sort }[];
        let values: Sexp[];
        if (s.type === 'VariableDeclarationStatement') {
            if (!s.initialValue) return [];
            targets = s.variables.flatMap((v: Node) => this.leavesAt(v.name, v));
            values = this.values(s.initialValue, bound);
        } else if (s.type === 'ExpressionStatement' && s.expression.type === 'BinaryOperation') {
            const e = s.expression;
            targets = this.targets(e.left);
            if (e.operator === '=') {
                values = this.values(e.right, bound);
            } else if ((e.operator === '+=' || e.operator === '-=') && targets.length === 1 && targets[0].sort === 'Int') {
                values = [[e.operator[0], this.read(targets[0], bound), this.expression(e.right, bound)]];
            } else {
                return undefined;
            }
        } else {
            return undefined;
        }
        if (targets.length !== values.length) this.src.refuse(s, `${this.src.text(s)} (the two sides differ in size)`);
        return targets.map((target, i) => [target.name, values[i]]);
    }

    /** The variables a statement assigns, in the order of their first assignment. */
    protected assigned(s: Node, into: string[] = []): string[] {
        if (!s) return into;
        if (s.type === 'Block') {
            for (const child of s.statements) this.assigned(child, into);
        } else if (s.type === 'IfStatement') {
            this.assigned(s.trueBody, into);
            this.assigned(s.falseBody, into);
        } else if (s.type === 'VariableDeclarationStatement') {
            // A variable declared inside the statement is not visible after it.
        } else if (s.type === 'ExpressionStatement' && s.expression.type === 'BinaryOperation') {
            for (const target of this.targets(s.expression.left)) {
                if (!into.includes(target.name)) into.push(target.name);
            }
        }
        return into;
    }

    protected returns(s: Node): boolean {
        if (!s) return false;
        if (s.type === 'ReturnStatement') return true;
        if (s.type === 'Block') return s.statements.some((child: Node) => this.returns(child));
        if (s.type === 'IfStatement') return this.returns(s.trueBody) || this.returns(s.falseBody);
        return false;
    }

    protected sortOfVariable(name: string, at: Node): Sort {
        return this.leavesAt(name, at)[0].sort;
    }

    /** The value of `goal` after the statements, in terms of the variables bound before them. */
    protected sequence(statements: Node[], bound: Set<string>, goal: Goal): Sexp {
        if (statements.length === 0) {
            if ('variable' in goal)
                return this.read({ name: goal.variable, sort: this.sortOfVariable(goal.variable, this.fn.node) }, bound);
            const output = this.fn.outputs[goal.output];
            if (!output.variable) this.src.refuse(this.fn.node, `the function ${this.fn.name}, which can end without a return`);
            return this.read({ name: output.variable, sort: output.sort }, bound);
        }
        const [s, ...rest] = statements;
        if (s.type === 'Block') return this.sequence([...s.statements, ...rest], bound, goal);
        if (s.type === 'ReturnStatement') {
            if ('variable' in goal) throw new Error('internal: a return inside a merged branch');
            if (!s.expression) return this.sequence([], bound, goal);
            const values = this.values(s.expression, bound);
            if (values.length !== this.fn.outputs.length) this.src.refuse(s, `${this.src.text(s)} (wrong number of values)`);
            return values[goal.output];
        }
        if (s.type === 'IfStatement') {
            const condition = this.expression(s.condition, bound);
            const whenTrue = [s.trueBody];
            const whenFalse = s.falseBody ? [s.falseBody] : [];
            if (this.returns(s)) {
                return [
                    'ite',
                    condition,
                    this.sequence([...whenTrue, ...rest], bound, goal),
                    this.sequence([...whenFalse, ...rest], bound, goal),
                ];
            }
            const names = this.assigned(s);
            const bindings: [string, Sexp][] = names.map(name => [
                name,
                ['ite', condition, this.sequence(whenTrue, bound, { variable: name }), this.sequence(whenFalse, bound, { variable: name })],
            ]);
            return ['let', bindings, this.sequence(rest, new Set([...bound, ...names]), goal)];
        }
        const bindings = this.assignment(s, bound);
        if (bindings === undefined) this.src.refuse(s, `the statement ${this.src.text(s)}`);
        if (bindings.length === 0) return this.sequence(rest, bound, goal);
        return ['let', bindings, this.sequence(rest, new Set([...bound, ...bindings.map(([name]) => name)]), goal)];
    }
}

// ---- The model -----------------------------------------------------------------------------------------------

interface Model {
    lib: Library;
    /** Functions in an order in which each one comes after those it calls. */
    order: Fn[];
    definitions: Map<string, Definition[]>;
}

function build(): Model {
    const lib = new Library(new Source(SOURCE, fs.readFileSync(path.join(ROOT, SOURCE), 'utf8')));
    const definitions = new Map<string, Definition[]>();
    for (const fn of lib.functions.values()) definitions.set(fn.name, new Translation(lib, fn).definitions());
    const order: Fn[] = [];
    const state = new Map<string, 'visiting' | 'done'>();
    const visit = (fn: Fn) => {
        if (state.get(fn.name) === 'done') return;
        if (state.get(fn.name) === 'visiting') lib.refuse(fn.node, `the recursion through ${fn.name}`);
        state.set(fn.name, 'visiting');
        for (const callee of fn.calls) visit(lib.functions.get(callee) as Fn);
        state.set(fn.name, 'done');
        order.push(fn);
    };
    for (const fn of lib.functions.values()) visit(fn);
    return { lib, order, definitions };
}

/** Words joined into lines of at most WIDTH characters, each line starting with `pad`. */
function wrap(words: string[], pad: string): string[] {
    const lines: string[] = [];
    for (const word of words) {
        const last = lines.length - 1;
        if (last >= 0 && lines[last].length + 1 + word.length <= WIDTH) lines[last] += ` ${word}`;
        else lines.push(pad + word);
    }
    return lines;
}

function renderModel(model: Model): string {
    const out: string[] = [];
    out.push(
        `; GENERATED FILE. DO NOT EDIT.`,
        `;`,
        `;   source      ${SOURCE}`,
        `;   generator   ${GENERATOR}`,
        `;   regenerate  make lemmas_model`,
        `;`,
        `; \`make test\`, which runs on every pull request, and \`make lemmas\` fail when this file is not exactly`,
        `; what the generator writes from the source.`,
        `;`,
        `; The formulas of ${LIBRARY} over the integers, one \`define-fun\` for each value a function returns:`,
        `;   f          the value of a function that returns one value`,
        `;   f.name     the return value \`name\`, or the field \`name\` of the struct the function returns`,
        `; A struct parameter is one parameter for each field, named \`parameter.field\`.`,
        `;`,
        `; \`div\` is the integer division rounded down and \`mod\` its remainder, which is what the EVM computes for`,
        `; unsigned operands. Solidity 0.8 reverts when an addition, a subtraction or a multiplication leaves`,
        `; [0, 2**256) and when a divisor is zero, so a call that returns has computed exactly these integer`,
        `; formulas (bounds.smt2 proves that a call within the input bounds of the library does return). A lemma`,
        `; proved on this file therefore holds for every input of the Solidity function on which it does not revert.`,
        `;`,
        `; check.ts puts this file in front of every lemma file.`,
        ``,
    );
    for (const [name, value] of model.lib.constants) out.push(`(define-fun ${name} () Int ${value})`);
    if (model.lib.usesMax) out.push(`; type(uint256).max`, `(define-fun MAX_UINT256 () Int ${UINT256_MAX})`);
    if (model.lib.usesShift) {
        out.push(
            `; \`a >> n\` is \`(div a (pow2 n))\`: the division by 2**n, rounded down. \`pow2 n\` stands for 2**n and is`,
            `; left without a definition: a lemma states the facts about powers of two that it uses.`,
            `(declare-fun pow2 (Int) Int)`,
        );
    }
    for (const fn of model.order) {
        const signature = wrap(fn.signature.split(' '), ';      ');
        out.push(``, signature[0].replace(';     ', '; ----'), ...signature.slice(1));
        const params = fn.params.map(p => `(${p.name} ${p.sort})`);
        for (const { output, body } of model.definitions.get(fn.name) as Definition[]) {
            const head = `(define-fun ${output.name} (${params.join(' ')}) ${output.sort}`;
            const oneLine = `${head} ${flat(body)})`;
            if (oneLine.length <= WIDTH) {
                out.push(oneLine);
            } else if (head.length <= WIDTH) {
                out.push(`${head}\n  ${pretty(body, 2)})`);
            } else {
                const wrapped = wrap(params, '   ').join('\n').trimStart();
                out.push(`(define-fun ${output.name}\n  (${wrapped})\n  ${output.sort}\n  ${pretty(body, 2)})`);
            }
        }
    }
    return out.join('\n') + '\n';
}

// ---- The test vectors ----------------------------------------------------------------------------------------

type Value = bigint | boolean;

/** Thrown where the Solidity function reverts: a result outside [0, 2**256) or a division by zero. */
class Reverts extends Error {}

class Evaluator {
    /**
     * What the evaluation has covered since this set was last emptied: for every `ite` the branch taken, for
     * every comparison whether its left side was below, equal to or above its right side, and for every `and`
     * and `or` the values of its operands.
     */
    covered = new Set<string>();
    private readonly sites = new Map<Sexp, number>();
    private readonly functions = new Map<string, { params: string[]; body: Sexp }>();

    constructor(model: Model) {
        for (const [name, value] of model.lib.constants) this.functions.set(name, { params: [], body: value });
        this.functions.set('MAX_UINT256', { params: [], body: UINT256_MAX.toString() });
        for (const fn of model.order) {
            for (const { output, body } of model.definitions.get(fn.name) as Definition[]) {
                this.functions.set(output.name, { params: fn.params.map(p => p.name), body });
            }
        }
    }

    call(name: string, args: Value[]): Value {
        const fn = this.functions.get(name);
        if (!fn || fn.params.length !== args.length) throw new Error(`internal: no function ${name}/${args.length}`);
        return this.evaluate(fn.body, new Map(fn.params.map((p, i) => [p, args[i]])));
    }

    private cover(site: Sexp, outcome: string): void {
        if (!this.sites.has(site)) this.sites.set(site, this.sites.size);
        this.covered.add(`${this.sites.get(site)} ${outcome}`);
    }

    private evaluate(e: Sexp, env: Map<string, Value>): Value {
        if (typeof e === 'string') {
            if (e === 'true') return true;
            if (e === 'false') return false;
            if (/^[0-9]+$/.test(e)) return BigInt(e);
            const value = env.get(e);
            return value !== undefined ? value : this.call(e, []);
        }
        if (isLet(e)) {
            const inner = new Map(env);
            for (const [name, value] of e[1]) inner.set(name, this.evaluate(value, env));
            return this.evaluate(e[2], inner);
        }
        const head = e[0] as string;
        if (head === 'ite') {
            const taken = this.evaluate(e[1], env);
            this.cover(e, taken ? 'then' : 'else');
            return this.evaluate(taken ? e[2] : e[3], env);
        }
        const args = e.slice(1).map(part => this.evaluate(part, env));
        const [a, b] = args as bigint[];
        if (['<', '>', '<=', '>=', '='].includes(head)) this.cover(e, a < b ? 'below' : a > b ? 'above' : 'equal');
        if (head === 'and' || head === 'or') this.cover(e, args.join(' '));
        const inRange = (n: bigint) => {
            if (n < BigInt(0) || n > UINT256_MAX) throw new Reverts();
            return n;
        };
        const nonZero = (n: bigint) => {
            if (n === BigInt(0)) throw new Reverts();
            return n;
        };
        switch (head) {
            case '+':
                return inRange(a + b);
            case '-':
                return inRange(a - b);
            case '*':
                return inRange(a * b);
            case 'div':
                return a / nonZero(b);
            case 'mod':
                return a % nonZero(b);
            case 'pow2':
                // Beyond 2**256 the quotient of a uint256 is 0 whatever the power.
                return BigInt(1) << (a > BigInt(256) ? BigInt(256) : a);
            case '<':
                return a < b;
            case '>':
                return a > b;
            case '<=':
                return a <= b;
            case '>=':
                return a >= b;
            case '=':
                return args[0] === args[1];
            case 'not':
                return !args[0];
            case 'and':
                return args.every(Boolean);
            case 'or':
                return args.some(Boolean);
        }
        return this.call(head, args);
    }
}

/** A small deterministic generator (xorshift32), seeded by the name of the function. */
class Random {
    private state: number;

    constructor(seed: string) {
        let h = 2166136261;
        for (const c of seed) h = Math.imul(h ^ c.charCodeAt(0), 16777619);
        this.state = h >>> 0 || 1;
    }

    next(): number {
        let x = this.state;
        x ^= x << 13;
        x >>>= 0;
        x ^= x >>> 17;
        x ^= x << 5;
        x >>>= 0;
        this.state = x || 1;
        return x;
    }

    below(n: number): number {
        return this.next() % n;
    }

    /** A value of at most `bits` bits. */
    bits(bits: number): bigint {
        let value = BigInt(0);
        for (let done = 0; done < bits; done += 16) value = (value << BigInt(16)) | BigInt(this.below(65536));
        return value & ((BigInt(1) << BigInt(bits)) - BigInt(1));
    }
}

// Sizes of the inputs of a vector, in bits. A vector draws most of its inputs at one size, so that the
// divisions do not all round to 0 or to the dividend. Some inputs are 0, a constant of the library or a copy
// of another input, so that the comparisons are also met at equality.
const SIZES = [1, 4, 14, 20, 40, 64, 100, 128];

function draw(random: Random, fn: Fn, constants: bigint[]): Value[] {
    const size = SIZES[random.below(SIZES.length)];
    const integers: bigint[] = [];
    return fn.params.map(p => {
        if (p.sort === 'Bool') return random.below(2) === 1;
        const kind = random.below(16);
        let value: bigint;
        if (kind < 2) value = BigInt(0);
        else if (kind < 4 && integers.length > 0) value = integers[random.below(integers.length)];
        else if (kind < 5 && constants.length > 0) value = constants[random.below(constants.length)];
        else value = random.bits(kind < 8 ? SIZES[random.below(SIZES.length)] : size);
        integers.push(value);
        return value;
    });
}

interface Vector {
    inputs: Value[];
    expected: Value[];
    /** The branches and comparison outcomes the evaluation met. */
    covered: Set<string>;
    /** How many of the expected values are neither 0 nor 1 nor one of the inputs: values that were computed. */
    computed: number;
}

/**
 * The vectors of one function. Each one is the candidate that covers the most branches and comparison outcomes
 * no earlier vector has covered, and of those the one with the most computed values, until nothing new is
 * covered. The vectors so reach every branch of the function that the candidates reach, each comparison below,
 * at and above equality, and the arithmetic behind them.
 *
 * What the vectors were tried against: an operator of the translation table replaced by a neighbour (`%` by
 * `div`, `*` by `+`, `+` by `-`, `>=` by `>`, `>` by `>=`, `||` by `and`), `-=` read as `+=`, the two branches
 * of an `if` or of a `? :` swapped, a `return` inside an `if` misplaced, an unassigned variable read as 1, `>>`
 * dropped. The Foundry test fails for every one. It does not fail for `<` read as `<=` or `<=` read as `<`: the library uses `<` only to take
 * the smaller of two values and `<=` only where both readings return the same figure.
 */
function vectors(evaluator: Evaluator, fn: Fn, constants: bigint[]): Vector[] {
    const random = new Random(fn.name);
    const candidates: Vector[] = [];
    for (let attempt = 0; candidates.length < CANDIDATES; attempt++) {
        if (attempt > 100 * CANDIDATES) throw new Error(`too few inputs found on which ${fn.name} returns`);
        const inputs = draw(random, fn, constants);
        evaluator.covered = new Set();
        let expected: Value[];
        try {
            expected = fn.outputs.map(output => evaluator.call(output.name, inputs));
        } catch (error) {
            if (!(error instanceof Reverts)) throw error;
            continue;
        }
        const trivial = new Set<Value>([BigInt(0), BigInt(1), true, false, ...inputs]);
        const computed = new Set(expected.filter(value => !trivial.has(value))).size;
        candidates.push({ inputs, expected, covered: evaluator.covered, computed });
    }
    const chosen: Vector[] = [];
    const covered = new Set<string>();
    while (chosen.length < MAX_VECTORS) {
        let best: Vector | undefined;
        let bestGain = -1;
        for (const candidate of candidates) {
            if (chosen.includes(candidate)) continue;
            let gain = 0;
            candidate.covered.forEach(item => {
                if (!covered.has(item)) gain++;
            });
            if (gain > bestGain || (gain === bestGain && best && candidate.computed > best.computed)) {
                best = candidate;
                bestGain = gain;
            }
        }
        if (!best || (bestGain === 0 && chosen.length >= MIN_VECTORS)) break;
        chosen.push(best);
        best.covered.forEach(item => covered.add(item));
    }
    return chosen;
}

function renderVectors(model: Model): string {
    const lib = model.lib;
    const evaluator = new Evaluator(model);
    const show = (value: Value) => value.toString();
    const constants = [...lib.constants.values()].map(value => BigInt(value));
    const out: string[] = [];
    out.push(
        `// SPDX-License-Identifier: BUSL-1.1`,
        `// GENERATED FILE. DO NOT EDIT.`,
        `//`,
        `//   source      ${SOURCE}`,
        `//   generator   ${GENERATOR}`,
        `//   regenerate  make lemmas_model`,
        `//`,
        `// \`make test\`, which runs on every pull request, fails when this file is not exactly what the generator`,
        `// writes from the source.`,
        `pragma solidity ^0.8.20;`,
        ``,
        `import "forge-std/Test.sol";`,
        `import {${LIBRARY}} from "${SOURCE}";`,
        ``,
        `/// @title The integer model of ${LIBRARY} computes what the library computes`,
        `/// @notice The z3 lemmas of test/lemmas/ are proved on ${MODEL}, which`,
        `///         ${GENERATOR} writes from the Solidity source. Every expected value below was`,
        `///         computed by evaluating that model, on inputs drawn from a fixed seed. A function of the library`,
        `///         that returned anything else would show that the generator mistranslated it.`,
        `contract WaterfallMathModelGenerated is Test {`,
    );
    for (const fn of lib.functions.values()) {
        const node = fn.node;
        const returns: Node[] = node.returnParameters;
        out.push(`    function test_model_${fn.name}() public pure {`);
        vectors(evaluator, fn, constants).forEach((vector, n) => {
            let next = 0;
            // The arguments of the call: a struct parameter is built from its fields.
            const argument = (typeName: Node, at: Node): string => {
                if (typeName.type !== 'UserDefinedTypeName') return show(vector.inputs[next++]);
                const members: Node[] = (lib.structs.get(typeName.namePath) as Node).members;
                const fields = members.map(m => `${m.name}: ${argument(m.typeName, m)}`);
                return `${LIBRARY}.${typeName.namePath}({${fields.join(', ')}})`;
            };
            const call = `${LIBRARY}.${fn.name}(${node.parameters.map((p: Node) => argument(p.typeName, p)).join(', ')})`;
            const type = (r: Node) =>
                r.typeName.type === 'UserDefinedTypeName' ? `${LIBRARY}.${r.typeName.namePath} memory` : lib.text(r.typeName);
            const asserts = fn.outputs.map(
                (output, i) => `assertEq(${output.read}, ${show(vector.expected[i])}, "${output.name}, vector ${n + 1}");`,
            );
            out.push(`        {`);
            if (returns.length === 1) {
                out.push(`            ${type(returns[0])} r = ${call};`);
            } else {
                out.push(`            (${returns.map(r => `${type(r)} ${r.name}`).join(', ')}) = ${call};`);
            }
            for (const line of asserts) out.push(`            ${line}`);
            out.push(`        }`);
        });
        out.push(`    }`, ``);
    }
    out.pop();
    out.push(`}`);
    return out.join('\n') + '\n';
}

// ---- The properties ------------------------------------------------------------------------------------------

/** The forge-std assertions a property may use, and the comparison each one claims. */
const ASSERTIONS: { [name: string]: string } = { assertEq: '=', assertGe: '>=', assertGt: '>', assertLe: '<=', assertLt: '<' };

/** Whether an expression names a `FUZZ_` constant: such a bound or assumption is for the fuzz run only. */
function namesFuzzConstant(node: Node): boolean {
    if (!node || typeof node !== 'object') return false;
    if (Array.isArray(node)) return node.some(namesFuzzConstant);
    if (node.type === 'Identifier' && node.name.startsWith('FUZZ_')) return true;
    return Object.keys(node).some(key => key !== 'loc' && key !== 'range' && namesFuzzConstant(node[key]));
}

/**
 * One property function of PROPERTIES as a z3 lemma. The comment at the top of that file says how each statement
 * is read; this class is that reading.
 */
class Property extends Translation {
    private readonly out: string[] = [];
    private readonly known = new Set<string>();
    private readonly ids: string[];
    private proofs = 0;

    constructor(lib: Library, src: Source, private readonly node: Node, invariants: string) {
        super(lib, { name: node.name, node, params: [], outputs: [], calls: new Set(), signature: '' }, src, true);
        const named = /^test(?:Fuzz)?_((?:[A-Z]+[0-9]+_)+)[A-Za-z0-9]+$/.exec(node.name);
        const returnsNothing = !node.returnParameters || node.returnParameters.length === 0;
        if (!named || node.visibility !== 'public' || node.stateMutability !== 'pure' || !returnsNothing) {
            src.reject(node, `${node.name} is not a property: a property is \`function testFuzz_<ID>_<what>(...) public pure\`.`);
        }
        this.ids = named[1]
            .split('_')
            .filter(Boolean)
            .map(id => id.replace(/^([A-Z]+)([0-9]+)$/, '$1-$2'));
        for (const id of this.ids) {
            if (!invariants.includes(`**${id}.**`))
                src.reject(node, `${node.name} names the invariant ${id}, which ${INVARIANTS} does not have.`);
        }
    }

    lines(): string[] {
        const node = this.node;
        this.out.push(``, `; ---- ${node.name}   (${this.ids.join(', ')})   ${this.src.file}:${node.loc.start.line}`, `(push)`);
        for (const p of node.parameters) {
            const [leaf, ...more] = this.leavesAt(p.name, p);
            if (more.length > 0) this.src.refuse(p, `the struct parameter ${p.name}`);
            this.out.push(`(declare-const ${leaf.name} ${leaf.sort})${leaf.sort === 'Int' ? ` (assert (>= ${leaf.name} 0))` : ''}`);
            this.known.add(leaf.name);
        }
        // The statements and the `// step:` comments of the body, in the order of their lines.
        const items: { line: number; statement?: Node; step?: string }[] = node.body.statements.map((statement: Node) => ({
            line: statement.loc.start.line,
            statement,
        }));
        const lines = this.src.content.split('\n');
        for (let line = node.body.loc.start.line; line <= node.body.loc.end.line; line++) {
            const step = /^\s*\/\/ step: (.+)$/.exec(lines[line - 1]);
            if (step) items.push({ line, step: step[1].trim() });
        }
        items.sort((a, b) => a.line - b.line);
        for (const item of items) {
            if (item.step !== undefined) this.step(item.step, item.line);
            else this.statement(item.statement);
        }
        if (this.proofs === 0) this.src.reject(node, `${node.name} claims nothing.`);
        this.out.push(`(echo "expect sat: ${node.name}: the hypotheses and everything proved can hold together") (check-sat)`, `(pop)`);
        return this.out;
    }

    private hypothesis(condition: Sexp): void {
        this.out.push(`(assert ${flat(condition)})`);
    }

    /** Proves `claim` from what stands above it, then keeps it for what follows. */
    private prove(label: string, claim: Sexp): void {
        if (this.proofs++ === 0) {
            this.out.push(`(echo "expect sat: ${this.node.name}: the hypotheses can hold") (check-sat)`);
        }
        const text = flat(claim);
        this.out.push(
            `(echo "expect unsat: [${this.ids.join(', ')}] ${label.replace(/"/g, "'")}")`,
            `(push) (assert (not ${text})) (check-sat) (pop)`,
            `(assert ${text})`,
        );
    }

    private step(text: string, line: number): void {
        let expression: Node;
        try {
            const wrapped = `contract C { function f() public { bool step = (${text}); } }`;
            expression = parser.parse(wrapped, { loc: true, range: true }).children[0].subNodes[0].body.statements[0].initialValue;
            this.prove(`step, ${text}`, this.expression(expression, this.known));
        } catch (error) {
            throw new Error(`${this.src.file}:${line}: the step \`${text}\` is not translated: ${(error as Error).message}`);
        }
    }

    private statement(s: Node): void {
        const e = s.type === 'ExpressionStatement' ? s.expression : undefined;
        // T x = value;   (T x, U y) = WaterfallMath.f(...);
        if (s.type === 'VariableDeclarationStatement' && s.initialValue) {
            const values = this.values(s.initialValue, this.known);
            if (values.length !== s.variables.length) this.src.refuse(s, `${this.src.text(s)} (the two sides differ in size)`);
            s.variables.forEach((variable: Node, i: number) => {
                if (!variable) return;
                const [leaf, ...more] = this.leavesAt(variable.name, variable);
                if (more.length > 0) this.src.refuse(variable, `the struct variable ${variable.name}`);
                this.out.push(`(declare-const ${leaf.name} ${leaf.sort}) (assert (= ${leaf.name} ${flat(values[i])}))`);
                this.known.add(leaf.name);
                if (leaf.sort === 'Int') this.prove(`step, ${leaf.name} is not negative`, ['>=', leaf.name, '0']);
            });
            return;
        }
        // x = bound(x, low, high);
        if (e && e.type === 'BinaryOperation' && e.operator === '=' && e.right.type === 'FunctionCall') {
            const call = e.right;
            const isBound = call.expression.type === 'Identifier' && call.expression.name === 'bound' && call.arguments.length === 3;
            const [x, low, high] = call.arguments;
            if (isBound && e.left.type === 'Identifier' && x.type === 'Identifier' && x.name === e.left.name && this.known.has(x.name)) {
                if (namesFuzzConstant(low)) this.src.refuse(s, `the lower bound ${this.src.text(low)}`);
                // A parameter is already not negative.
                const lowest = this.expression(low, this.known);
                if (lowest !== '0') this.hypothesis(['>=', x.name, lowest]);
                if (!namesFuzzConstant(high)) this.hypothesis(['<=', x.name, this.expression(high, this.known)]);
                return;
            }
        }
        if (e && e.type === 'FunctionCall') {
            const callee = e.expression;
            // vm.assume(condition);
            const isAssume =
                callee.type === 'MemberAccess' &&
                callee.expression.type === 'Identifier' &&
                callee.expression.name === 'vm' &&
                callee.memberName === 'assume';
            if (isAssume && e.arguments.length === 1) {
                if (!namesFuzzConstant(e.arguments[0])) this.hypothesis(this.expression(e.arguments[0], this.known));
                return;
            }
            // assertGe(a, b, "label");   assertTrue(c, "label");
            const name = callee.type === 'Identifier' ? callee.name : '';
            const label = e.arguments[e.arguments.length - 1];
            const labelled = label && label.type === 'StringLiteral';
            if (ASSERTIONS[name] && e.arguments.length === 3 && labelled) {
                const [a, b] = e.arguments;
                return this.prove(label.value, [ASSERTIONS[name], this.expression(a, this.known), this.expression(b, this.known)]);
            }
            if ((name === 'assertTrue' || name === 'assertFalse') && e.arguments.length === 2 && labelled) {
                const condition = this.expression(e.arguments[0], this.known);
                return this.prove(label.value, name === 'assertTrue' ? condition : ['not', condition]);
            }
            if (ASSERTIONS[name] || name === 'assertTrue' || name === 'assertFalse') {
                this.src.reject(s, `${this.src.text(s)} needs its label as last argument: it names the claim in the lemma.`);
            }
        }
        this.src.refuse(s, `the statement ${this.src.text(s)}`);
    }
}

function renderLemmas(model: Model): string {
    const src = new Source(PROPERTIES, fs.readFileSync(path.join(ROOT, PROPERTIES), 'utf8'));
    const invariants = fs.readFileSync(path.join(ROOT, INVARIANTS), 'utf8');
    const contracts = parser.parse(src.content, { loc: true, range: true }).children.filter((c: Node) => c.type === 'ContractDefinition');
    if (contracts.length !== 1) throw new Error(`${PROPERTIES}: expected exactly one contract`);
    const out: string[] = [
        `; GENERATED FILE. DO NOT EDIT.`,
        `;`,
        `;   source      ${PROPERTIES}`,
        `;   generator   ${GENERATOR}`,
        `;   regenerate  make lemmas_model`,
        `;`,
        `; \`make test\`, which runs on every pull request, and \`make lemmas\` fail when this file is not exactly`,
        `; what the generator writes from the source.`,
        `;`,
        `; Each section is one property function of the source, read as a lemma over the integers: its parameters`,
        `; are any integers that are not negative, its bounds and assumptions are the hypotheses, and each of its`,
        `; assertions and \`// step:\` comments is proved from what stands above it, then asserted for what follows.`,
        `; The comment at the top of the source says how each statement is read. The functions of ${LIBRARY} are`,
        `; those of ${path.basename(MODEL)}, which check.ts puts in front of this file.`,
    ];
    for (const node of contracts[0].subNodes) {
        if (node.type === 'FunctionDefinition') {
            out.push(...new Property(model.lib, src, node, invariants).lines());
        } else {
            const constant = node.type === 'StateVariableDeclaration' && node.variables.length === 1 && node.variables[0].isDeclaredConst;
            if (!constant || !node.variables[0].name.startsWith('FUZZ_'))
                src.reject(node, `only properties and FUZZ_ constants belong in this contract.`);
        }
    }
    return out.join('\n') + '\n';
}

// ---- Entry points --------------------------------------------------------------------------------------------

/** The two generated files, as the generator writes them now: path from the repository root to content. */
export function generate(): Map<string, string> {
    const model = build();
    return new Map([
        [MODEL, renderModel(model)],
        [VECTORS, renderVectors(model)],
        [LEMMAS, renderLemmas(model)],
    ]);
}

/** The generated files that are missing or differ from what the generator writes now. */
export function stale(): string[] {
    const result: string[] = [];
    for (const [file, content] of generate()) {
        const at = path.join(ROOT, file);
        // A checkout may have turned the line ends into CRLF.
        if (!fs.existsSync(at) || fs.readFileSync(at, 'utf8').replace(/\r\n/g, '\n') !== content) result.push(file);
    }
    return result;
}

function main(): void {
    if (process.argv.includes('--check')) {
        const files = stale();
        if (files.length === 0) {
            console.log(`generated files are up to date with ${SOURCE} and ${PROPERTIES}`);
            return;
        }
        for (const file of files) console.error(`stale: ${file}`);
        console.error(`${SOURCE} or ${PROPERTIES} changed since these files were generated. Run: make lemmas_model`);
        process.exit(1);
    }
    for (const [file, content] of generate()) {
        fs.writeFileSync(path.join(ROOT, file), content);
        console.log(`wrote ${file}`);
    }
}

if (require.main === module) {
    try {
        main();
    } catch (error) {
        console.error((error as Error).message);
        process.exit(1);
    }
}
