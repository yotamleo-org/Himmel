// scripts/lanes/lane-readiness.mjs
// Says for each lane whether it returns work: a gated lane without enough passes in a row in the
// ledger, or without a readable ledger, is down.
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isMain } from '../lib/is-main.mjs';
import { ledgerPath } from './verify-return.mjs';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));

export function trailingPasses(ledgerText, laneId) {
  let count = 0;
  for (const line of String(ledgerText ?? '').split('\n')) {
    const t = line.trim();
    if (!t) continue;
    let row;
    try { row = JSON.parse(t); } catch { continue; }
    if (!row || row.flow !== 'verify-return' || row.ev !== 'end' || typeof row.note !== 'string') continue;
    const m = /^(PASS|FAILED) \S+ (\S+)/.exec(row.note);
    if (!m) continue;
    if (!m[2].startsWith(`${laneId}/`)) continue;
    count = m[1] === 'PASS' ? count + 1 : 0;
  }
  return count;
}

export function laneStates(lanesJson, ledgerText) {
  const lanes = Array.isArray(lanesJson?.lanes) ? lanesJson.lanes : [];
  return lanes
    .filter((l) => l && typeof l.id === 'string')
    .map((l) => {
      const need = l.readiness?.passesRequired;
      if (typeof need !== 'number' || !Number.isFinite(need) || need <= 0) {
        return { lane: l.id, state: 'ready' };
      }
      return { lane: l.id, state: trailingPasses(ledgerText, l.id) >= need ? 'ready' : 'down' };
    });
}

export const REMEDY_HINTS = {};

export function remedyFor(laneId) {
  return REMEDY_HINTS[laneId];
}

function main() {
  const lanesPath = process.env.LANES_REGISTRY || join(SCRIPT_DIR, 'lanes.json');
  let lanesJson;
  try {
    lanesJson = JSON.parse(readFileSync(lanesPath, 'utf8'));
  } catch (e) {
    process.stderr.write(`lane-readiness: cannot read registry ${lanesPath}: ${e.message}\n`);
    process.exitCode = 1;
    return;
  }
  let ledgerText = '';
  try {
    ledgerText = readFileSync(ledgerPath(), 'utf8');
  } catch {
  }
  for (const { lane, state } of laneStates(lanesJson, ledgerText)) {
    process.stdout.write(`${lane} ${state}\n`);
    if (state === 'down') {
      const hint = remedyFor(lane);
      if (hint) process.stderr.write(`lane-readiness: ${lane} is down — remedy: ${hint}\n`);
    }
  }
}

if (isMain(import.meta.url)) {
  main();
}
