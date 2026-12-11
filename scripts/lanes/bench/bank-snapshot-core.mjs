#!/usr/bin/env node
// scripts/lanes/bench/bank-snapshot-core.mjs
// Pure parsing/threshold helpers for bank-snapshot.sh, plus the CLI that
// script shells out to. Reuses scripts/lanes/bank-status-core.mjs's
// parseBankStatusOutput (the same per-lane `<id> <funded|spent|unknown>
// <detail>` grammar `bun scripts/lanes/usage-status.ts` already emits)
// instead of re-parsing raw bank-status output a second, divergent way.
//
// Two thresholds here are DELIBERATELY DIFFERENT from usage-status.ts's own
// funded/spent verdict (LANE_FUNDED_MAX_PCT, default 90 codex / 99 others): this bench refuses
// at codex weekly >= 80% or Claude seven_day >= 70% (spec §7.2) — below
// the lane's own 90% refuse point, so a 2-3h, 20-dispatch batch cannot
// die mid-run right at the boundary.
import { readFileSync, writeFileSync } from 'node:fs';
import { isMain } from '../../lib/is-main.mjs';
import { parseBankStatusOutput } from '../bank-status-core.mjs';

export const CLAUDE_SEVEN_DAY_WINDOW_LABEL = 'weekly';

export function extractLaneWindowPct(bankStatusOutput, laneId, windowName) {
  const byLane = parseBankStatusOutput(bankStatusOutput);
  const status = byLane.get(laneId);
  if (!status || !status.detail.startsWith('measured ')) return null;
  const body = status.detail.slice('measured '.length);
  for (const segment of body.split(';')) {
    const m = /^\s*(\S+)\s+used=([0-9.]+)%/.exec(segment);
    if (m && m[1] === windowName) return Number(m[2]);
  }
  return null;
}

export const CODEX_WEEKLY_REFUSE_PCT = 80;
export const CLAUDE_SEVEN_DAY_REFUSE_PCT = 70;

export function evaluatePreflight({ codexWeeklyPct, claudeSevenDayPct }) {
  const reasons = [];
  if (!Number.isFinite(codexWeeklyPct)) {
    reasons.push('codex weekly UNKNOWN');
  } else if (codexWeeklyPct >= CODEX_WEEKLY_REFUSE_PCT) {
    reasons.push(`codex weekly ${codexWeeklyPct}% >= ${CODEX_WEEKLY_REFUSE_PCT}%`);
  }
  if (!Number.isFinite(claudeSevenDayPct)) {
    reasons.push('claude seven_day UNKNOWN');
  } else if (claudeSevenDayPct >= CLAUDE_SEVEN_DAY_REFUSE_PCT) {
    reasons.push(`claude seven_day ${claudeSevenDayPct}% >= ${CLAUDE_SEVEN_DAY_REFUSE_PCT}%`);
  }
  return { proceed: reasons.length === 0, reasons };
}

export function evaluateDelta(pre, post) {
  if (pre === null || pre === undefined || post === null || post === undefined) {
    return { status: 'UNMEASURED', reason: 'missing reading' };
  }
  if (post <= pre) return { status: 'UNMEASURED', reason: 'stale source (post <= pre)' };
  return { status: 'MEASURED', deltaPct: post - pre };
}

function readStdin() {
  return new Promise((resolve) => {
    let data = '';
    process.stdin.setEncoding('utf8');
    process.stdin.on('data', (c) => { data += c; });
    process.stdin.on('end', () => resolve(data));
  });
}

function parseFlags(args) {
  const out = {};
  for (let i = 0; i < args.length; i++) {
    if (args[i].startsWith('--')) { out[args[i].slice(2)] = args[i + 1]; i++; }
  }
  return out;
}

async function main() {
  const [cmd, ...rest] = process.argv.slice(2);
  const flags = parseFlags(rest);

  if (cmd === 'preflight' || cmd === 'check') {
    const output = await readStdin();
    const codexPct = extractLaneWindowPct(output, flags['codex-lane'] || 'codex-exec', 'weekly');
    const claudePct = extractLaneWindowPct(output, flags['claude-lane'] || 'sonnet', CLAUDE_SEVEN_DAY_WINDOW_LABEL);
    const result = evaluatePreflight({ codexWeeklyPct: codexPct, claudeSevenDayPct: claudePct });
    process.stdout.write(`codex weekly: ${codexPct === null ? 'unmeasured' : codexPct + '%'}\n`);
    process.stdout.write(`claude seven_day: ${claudePct === null ? 'unmeasured' : claudePct + '%'}\n`);
    if (!result.proceed) {
      process.stderr.write(`bank-snapshot ${cmd}: REFUSE — ${result.reasons.join('; ')}\n`);
      process.exitCode = 1;
      return;
    }
    process.stdout.write(`bank-snapshot ${cmd}: proceed\n`);
    return;
  }

  if (cmd === 'snapshot') {
    const output = await readStdin();
    const codexPct = extractLaneWindowPct(output, flags['codex-lane'] || 'codex-exec', 'weekly');
    const claudePct = extractLaneWindowPct(output, flags['claude-lane'] || 'sonnet', CLAUDE_SEVEN_DAY_WINDOW_LABEL);
    const record = { ts: new Date().toISOString(), codex: { usedPct: codexPct }, claude: { usedPct: claudePct } };
    const text = JSON.stringify(record, null, 2) + '\n';
    if (flags.out) writeFileSync(flags.out, text);
    else process.stdout.write(text);
    return;
  }

  if (cmd === 'delta') {
    if (!flags.pre || !flags.post) {
      process.stderr.write('bank-snapshot delta: --pre and --post are required\n');
      process.exitCode = 2;
      return;
    }
    const pre = JSON.parse(readFileSync(flags.pre, 'utf8'));
    const post = JSON.parse(readFileSync(flags.post, 'utf8'));
    for (const bank of ['codex', 'claude']) {
      const d = evaluateDelta(pre[bank]?.usedPct ?? null, post[bank]?.usedPct ?? null);
      if (d.status === 'UNMEASURED') process.stdout.write(`${bank}: UNMEASURED (stale source) — ${d.reason}\n`);
      else process.stdout.write(`${bank}: delta=+${d.deltaPct}%\n`);
    }
    return;
  }

  process.stderr.write('usage: bank-snapshot-core.mjs preflight|check|snapshot|delta ...\n');
  process.exitCode = 2;
}

if (isMain(import.meta.url)) {
  main();
}
