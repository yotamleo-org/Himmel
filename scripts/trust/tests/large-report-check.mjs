#!/usr/bin/env node
// large-report-check.mjs: does `report` keep its memory flat on a ledger file above 512 MB? Writes only into --dir.
// usage: node large-report-check.mjs --recorder <shadow-ledger.mjs> --dir <scratch folder> [--rows N] [--max-mb N]

import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

function arg(name, fallback) {
  const i = process.argv.indexOf(name);
  return i === -1 ? fallback : process.argv[i + 1];
}

const recorder = arg('--recorder');
const dir = arg('--dir');
const rows = Number(arg('--rows', '40000'));
const maxMb = Number(arg('--max-mb', '200'));
if (!recorder || !dir || !Number.isFinite(rows) || !Number.isFinite(maxMb)) {
  process.stderr.write('usage: large-report-check.mjs --recorder <shadow-ledger.mjs> --dir <scratch> [--rows N] [--max-mb N]\n');
  process.exit(2);
}

const { chainHash } = await import(pathToFileURL(path.resolve(recorder)).href);
fs.mkdirSync(dir, { recursive: true });
const file = path.join(dir, 'ledger.jsonl');
const hook = path.join(dir, 'rss-hook.mjs');
if (fs.existsSync(file) || fs.existsSync(hook)) {
  process.stderr.write(`refusing to overwrite ${dir}: it already holds a ledger.jsonl or rss-hook.mjs\n`);
  process.exit(2);
}

let code = 1;
let made = false;
try {
  const fd = fs.openSync(file, 'wx');
  made = true;
  let prev = '0'.repeat(64);
  const pad = 'x'.repeat(13500);
  const start = Date.now() - rows * 1000;
  let batch = [];
  for (let i = 0; i < rows; i++) {
    const row = {
      ts: new Date(start + i * 1000).toISOString(),
      kind: 'request',
      ref: `toolu_${i}`,
      session_id: 'large',
      tool: 'Bash',
      class: 'bash:ls',
      target: 'ls',
      target_hash: pad.slice(0, 64),
      permission_mode: 'auto',
      shadow_verdict: 'allow',
      actual_verdict: null,
      pad,
      prev_hash: prev,
    };
    row.hash = chainHash(prev, row);
    prev = row.hash;
    batch.push(JSON.stringify(row));
    if (batch.length === 500) {
      fs.writeSync(fd, `${batch.join('\n')}\n`);
      batch = [];
    }
  }
  if (batch.length) fs.writeSync(fd, `${batch.join('\n')}\n`);
  fs.closeSync(fd);
  const bytes = fs.statSync(file).size;

  fs.writeFileSync(hook, [
    "import { readFileSync } from 'node:fs';",
    'const peakKb = () => {',
    '  try {',
    "    return /VmHWM:\\s+(\\d+) kB/.exec(readFileSync('/proc/self/status', 'utf8'))[1];",
    '  } catch {',
    '    return process.resourceUsage().maxRSS;',
    '  }',
    '};',
    "process.on('exit', () => process.stderr.write(`MAXRSS_KB ${peakKb()}\\n`));",
    '',
  ].join('\n'), { flag: 'wx' });
  const child = spawnSync(process.execPath, ['--import', hook, path.resolve(recorder), 'report', '--json'], {
    encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024,
    env: { ...process.env, HIMMEL_TRUST_LEDGER_DIR: dir },
  });
  const rss = Number((/MAXRSS_KB (\d+)/.exec(child.stderr) ?? [])[1]);
  let requests = null;
  let unreadable = null;
  try {
    const j = JSON.parse(child.stdout);
    requests = j.requests;
    unreadable = j.integrity?.unreadable ?? null;
  } catch {
  }
  const rssMb = Number.isFinite(rss) ? Math.round(rss / 1024) : null;
  process.stdout.write(`file ${(bytes / 1048576).toFixed(0)} MB, requests ${requests} (expected ${rows}), unreadable ${unreadable}, peak memory ${rssMb} MB (limit ${maxMb} MB)\n`);
  if (requests === rows && rssMb !== null && rssMb < maxMb) {
    process.stdout.write('OK\n');
    code = 0;
  } else {
    process.stdout.write(`FAIL ${child.stderr.split('\n').filter((l) => l && !l.startsWith('MAXRSS')).slice(0, 3).join(' | ')}\n`);
  }
} finally {
  for (const f of made ? [file, hook] : []) {
    try {
      fs.rmSync(f, { force: true });
    } catch {
    }
  }
}
process.exit(code);
