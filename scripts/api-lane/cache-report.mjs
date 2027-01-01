// per-kind cache hit rate and TTL pick from launches.jsonl.
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { cacheReadWeight } from '../lib/burn-weights.mjs';

if ((process.argv[2] === '-h' || process.argv[2] === '--help')) {
  process.stdout.write(`cache-report.mjs: cache hit rate and cheaper TTL per call kind and model, from the API launch records.
Usage: node cache-report.mjs [<launches.jsonl>]   (default: the API lane's state folder in your home)
Gaps are measured between completion times, so a long call can make an expired prefix look reusable.
Exit: 0 report printed, 2 this help.
`);
  process.exit(2);
}
const file = process.argv[2] ?? join(homedir(), '.himmel', 'state', 'api-credit', 'launches.jsonl');
const kinds = Object.create(null);
for (const line of readFileSync(file, 'utf8').split('\n')) {
  let r;
  try { r = JSON.parse(line); } catch { continue; }
  if (![r.input_tokens, r.cache_creation_tokens, r.cache_read_tokens].every(Number.isInteger)) continue;
  if (r.lane === 'native') continue;
  (kinds[`${r.kind ?? 'other'} | ${r.model ?? '?'} | ${r.organization_id ?? '?'}`] ??= []).push({ ...r, t: Date.parse(r.ts) });
}

const out = Object.create(null);
for (const [kind, rows] of Object.entries(kinds)) {
  rows.sort((a, b) => a.t - b.t);
  let input = 0, create = 0, read = 0, cost5 = 0, cost1h = 0;
  const gaps = [];
  rows.forEach((r, i) => {
    input += r.input_tokens; create += r.cache_creation_tokens; read += r.cache_read_tokens;
    const p = r.cache_creation_tokens + r.cache_read_tokens;
    const gap = i === 0 ? Infinity : (r.t - rows[i - 1].t) / 1000;
    if (i > 0) gaps.push(gap);
    const rw = cacheReadWeight(r.model);
    cost5 += gap <= 300 ? rw * p : 1.25 * p;
    cost1h += gap <= 3600 ? rw * p : 2 * p;
  });
  out[kind] = { runs: rows.length, input, cache_creation: create, cache_read: read,
    hit_rate: read / (input + create + read), gaps_s: gaps,
    cost_5m_eq: cost5, cost_1h_eq: cost1h, recommended_ttl: cost1h < cost5 ? '1h' : '5m' };
}
console.log(JSON.stringify(out, null, 2));
