#!/usr/bin/env node
// semantic-batch-shim.mjs — a `claude -p` stand-in for graphify's claude-cli backend (prompt on stdin, result envelope on stdout), in two modes set by GRAPHIFY_BATCH_MODE.
// record writes each prompt to $GRAPHIFY_BATCH_DIR/<sha256>.txt and answers a one-node placeholder; replay answers from <sha256>.json and exits 1 on a prompt the batch did not answer.
// A chunk is matched by its full-prompt hash, else by its chunk-body key (see bodyKey below).
import { createHash } from 'node:crypto';
import { appendFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const args = process.argv.slice(2);
if (['--help', '-h'].includes(args[0])) {
  console.log('claude (himmel batch shim): -p [--model M] [--output-format json]; the prompt is read from stdin');
  process.exit(0);
}
for (let i = 0; i < args.length;) {
  if (['-p', '--no-session-persistence'].includes(args[i])) i += 1;
  else if (['--output-format', '--json-schema', '--model'].includes(args[i]) && i + 1 < args.length) i += 2;
  else { console.error(`batch shim: refusing unexpected argument '${args[i]}'`); process.exit(2); }
}
const mode = process.env.GRAPHIFY_BATCH_MODE;
const dir = process.env.GRAPHIFY_BATCH_DIR;
if (!['record', 'replay'].includes(mode) || !dir) { console.error('batch shim: GRAPHIFY_BATCH_MODE and GRAPHIFY_BATCH_DIR are required'); process.exit(2); }

const INSTRUCTION_END = /^Now extract the knowledge graph from the following source file[^\n]*\n\n/m;
const sha256 = (s) => createHash('sha256').update(s).digest('hex');
const input = readFileSync(0, 'utf8');
const end = INSTRUCTION_END.exec(input);
const bodyKey = end && input.length > end.index + end[0].length ? sha256(input.slice(end.index + end[0].length)) : '';
let prompt = input;
if (process.env.GRAPHIFY_SEMANTIC_ADDENDUM) prompt += `\n\n---\n${readFileSync(process.env.GRAPHIFY_SEMANTIC_ADDENDUM, 'utf8')}`;
const sha = sha256(prompt);

if (mode === 'record') {
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, `${sha}.txt`), prompt, { mode: 0o600 });
  if (bodyKey) writeFileSync(join(dir, `${sha}.key`), bodyKey, { mode: 0o600 });
  const placeholder = { nodes: [{ id: 'batch_record_placeholder', label: 'placeholder', file_type: 'document', source_file: 'placeholder.md' }], edges: [] };
  console.log(JSON.stringify({ type: 'result', subtype: 'success', is_error: false, result: JSON.stringify(placeholder), usage: {}, total_cost_usd: 0 }));
} else {
  let file = join(dir, `${sha}.json`);
  let kind = 'full';
  if (!existsSync(file)) {
    kind = 'body';
    let id = '';
    try { id = bodyKey ? JSON.parse(readFileSync(join(dir, 'bodies.json'), 'utf8'))[bodyKey] ?? '' : ''; } catch {}
    file = /^[a-f0-9]{64}$/.test(id) ? join(dir, `${id}.json`) : '';
  }
  if (!file || !existsSync(file)) {
    appendFileSync(join(dir, 'replay-matches.log'), 'miss\n');
    console.error(`batch shim: the batch holds no answer for prompt ${sha}`);
    process.exit(1);
  }
  appendFileSync(join(dir, 'replay-matches.log'), `${kind}\n`);
  process.stdout.write(readFileSync(file, 'utf8'));
}
