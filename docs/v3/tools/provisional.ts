/**
 * Lists every open PROVISIONAL(Gn) reading of the V3 spec, straight from the NatSpec.
 *
 * A `PROVISIONAL(Gn)` tag marks a point where the V3 plan is silent or two of its sections disagree and an
 * interface picked one reading. The reading and its reason are written once, in the sentence that follows
 * `PROVISIONAL(Gn):`. Every other mention of the tag is a reference to it. Settling a reading means changing
 * the NatSpec and deleting the tag, so this list shrinks to nothing as the plan is completed.
 *
 *   node_modules/.bin/ts-node docs/v3/tools/provisional.ts                     # Markdown on stdout
 *   node_modules/.bin/ts-node docs/v3/tools/provisional.ts --link-base <url>   # with links: <url>/<path>#L<line>
 *
 * Exits 1 when a tag is used without its reading being stated anywhere, or is stated twice. CI runs this on
 * every pull request and posts the output as a comment (.github/workflows/v3-spec.yml).
 */
import * as fs from 'fs';
import * as path from 'path';

const ROOT = path.resolve(__dirname, '..', '..', '..');
const SOURCES = ['contracts/interfaces', 'docs/v3/invariants.md'];
const TAG = /PROVISIONAL\(G(\d+)\)(:?)/g;
// First line of the comment the CI job looks for when it updates its pull request comment.
const MARKER = '<!-- v3-provisional -->';

interface Mention {
    file: string;
    line: number;
}

interface Reading {
    id: number;
    statedAt: Mention[];
    text: string;
    references: Mention[];
}

function sourceFiles(): string[] {
    const files: string[] = [];
    for (const source of SOURCES) {
        const abs = path.join(ROOT, source);
        if (fs.statSync(abs).isDirectory()) {
            for (const name of fs.readdirSync(abs).sort()) if (name.endsWith('.sol')) files.push(`${source}/${name}`);
        } else {
            files.push(source);
        }
    }
    return files;
}

// A line of prose with its comment marker removed, or null when the line is not prose (code, a blank line,
// the next NatSpec tag or the next list item), which is where a reading ends at the latest.
function prose(line: string, solidity: boolean): string | null {
    let text = line;
    if (solidity) {
        const match = /^\s*\/\/\/?(.*)$/.exec(line);
        if (!match) return null;
        text = match[1];
    }
    text = text.trim();
    if (text === '' || /^(@|- |\d+\. |-{4,})/.test(text)) return null;
    return text;
}

// The sentence that starts right after `PROVISIONAL(Gn):`, continued over the following comment lines.
function readingAt(lines: string[], index: number, column: number, solidity: boolean): string {
    let text = lines[index].slice(column);
    for (let i = index + 1; i < lines.length; i++) {
        const next = prose(lines[i], solidity);
        if (next === null) break;
        text += ' ' + next;
    }
    const nextTag = text.search(/\(?PROVISIONAL\(G\d+\)/);
    if (nextTag >= 0) text = text.slice(0, nextTag);
    const sentenceEnd = /[.:](?=\s+[A-Z`(]|\s*$)/.exec(text);
    if (sentenceEnd) text = text.slice(0, sentenceEnd.index + 1);
    text = text.trim();
    // A reading written inside parentheses ends with the closing one.
    const unmatched = (text.match(/\)/g) || []).length - (text.match(/\(/g) || []).length;
    if (unmatched > 0) text = text.replace(/\)\.?$/, '');
    text = text.replace(/\s+/g, ' ').replace(/[.:]$/, '') + '.';
    return text.charAt(0).toUpperCase() + text.slice(1);
}

function collect(): Map<number, Reading> {
    const readings = new Map<number, Reading>();
    for (const file of sourceFiles()) {
        const solidity = file.endsWith('.sol');
        const lines = fs.readFileSync(path.join(ROOT, file), 'utf8').split('\n');
        lines.forEach((line, index) => {
            for (const match of line.matchAll(TAG)) {
                const id = Number(match[1]);
                const reading = readings.get(id) || { id, statedAt: [], text: '', references: [] };
                readings.set(id, reading);
                const mention = { file, line: index + 1 };
                const after = line.slice(match.index! + match[0].length);
                // `PROVISIONAL(Gn): <words>` states the reading; anything else refers to it.
                if (match[2] === ':' && (after.trim() !== '' || prose(lines[index + 1] || '', solidity) !== null)) {
                    reading.statedAt.push(mention);
                    reading.text = readingAt(lines, index, match.index! + match[0].length, solidity);
                } else {
                    reading.references.push(mention);
                }
            }
        });
    }
    return readings;
}

function render(readings: Reading[], linkBase: string | null): string {
    const where = (m: Mention) => {
        const label = `${path.basename(m.file)}:${m.line}`;
        return linkBase ? `[${label}](${linkBase}/${m.file}#L${m.line})` : `\`${label}\``;
    };
    const cell = (text: string) => text.replace(/\|/g, '\\|');
    const out = [
        MARKER,
        `### V3 spec: ${readings.length} open PROVISIONAL readings`,
        '',
        'Each row is a point where the V3 plan is silent or contradicts itself and an interface picked a reading. ' +
            'The text is the NatSpec sentence at the tag. To settle one, change the NatSpec and delete its tag.',
        '',
        '| Id | Reading | Stated at | Also referenced at |',
        '| --- | --- | --- | --- |',
    ];
    for (const r of readings) {
        out.push(`| G${r.id} | ${cell(r.text)} | ${r.statedAt.map(where).join(', ')} | ${r.references.map(where).join(', ')} |`);
    }
    return out.join('\n') + '\n';
}

function main(): void {
    const args = process.argv.slice(2);
    const linkAt = args.indexOf('--link-base');
    const linkBase = linkAt >= 0 && args[linkAt + 1] ? args[linkAt + 1].replace(/\/$/, '') : null;

    const readings = [...collect().values()].sort((a, b) => a.id - b.id);
    const errors: string[] = [];
    for (const r of readings) {
        const first = r.references[0] || r.statedAt[0];
        if (r.statedAt.length === 0) {
            errors.push(`G${r.id} is used (${first.file}:${first.line}) but no "PROVISIONAL(G${r.id}): <reading>" states it`);
        }
        if (r.statedAt.length > 1) {
            errors.push(
                `G${r.id} is stated ${r.statedAt.length} times (${r.statedAt.map(m => `${m.file}:${m.line}`).join(', ')}); state it once`,
            );
        }
    }
    process.stdout.write(render(readings, linkBase));
    if (errors.length) {
        console.error(`PROVISIONAL tags need fixing (${errors.length}):\n  ${errors.join('\n  ')}`);
        process.exit(1);
    }
}

main();
