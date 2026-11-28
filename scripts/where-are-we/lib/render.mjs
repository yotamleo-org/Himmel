// scripts/where-are-we/lib/render.mjs
import { inFlight } from './fold.mjs';

function naturalCompare(a, b) {
  const ax = String(a).match(/\d+|\D+/g) || [];
  const bx = String(b).match(/\d+|\D+/g) || [];
  const n = Math.min(ax.length, bx.length);
  for (let i = 0; i < n; i++) {
    const as = ax[i];
    const bs = bx[i];
    if (/^\d/.test(as) && /^\d/.test(bs)) {
      const an = Number(as);
      const bn = Number(bs);
      if (an !== bn) return an < bn ? -1 : 1;
      if (as !== bs) return as < bs ? -1 : 1;
    } else if (as !== bs) {
      return as < bs ? -1 : 1;
    }
  }
  if (ax.length !== bx.length) return ax.length < bx.length ? -1 : 1;
  return 0;
}

const byKey = (a, b) => naturalCompare(a.key, b.key);

function section(title, lines) {
  return `## ${title}\n\n` + (lines.length ? lines.join('\n') : '_(none)_') + '\n';
}

export function renderItem(item, locks) {
  const lines = [`# ${item.key}`, '', `- status: ${item.status || '—'}`,
    item.next_action ? `- next: ${item.next_action}` : null,
    (item.blockers && item.blockers.length) ? `- blockers: ${item.blockers.join('; ')}` : null,
    ...locks.map((l) => `- lock: ${l.lock}`)].filter(Boolean);
  return lines.join('\n') + '\n';
}

export function render(state) {
  const flight = inFlight(state);
  const awaiting = [...state.awaiting_operator].sort(byKey)
    .map((a) => `- **${a.key}** — ${a.items.join(', ')}`);
  const inflight = flight.filter((it) => it.status === 'in-progress').sort(byKey)
    .map((it) => `- **${it.key}**${it.next_action ? ` — ${it.next_action}` : ''}`);
  const other = flight
    .filter((it) => it.status != null && it.status !== 'in-progress' && it.status !== 'blocked')
    .sort(byKey)
    .map((it) => `- **${it.key}** (${it.status})${it.next_action ? ` — ${it.next_action}` : ''}`);
  const blocked = flight.filter((it) => it.status === 'blocked').sort(byKey)
    .map((it) => `- **${it.key}** — ${(it.blockers || []).join('; ') || 'blocked'}`);
  const locks = [...state.locks].sort(byKey).map((l) => `- **${l.key}** — ${l.lock}`);
  return [
    '# Where are we',
    '',
    section('Awaiting YOU (operator)', awaiting),
    section('In flight', inflight),
    section('Other in-flight', other),
    section('Blocked', blocked),
    section('Locks', locks),
  ].join('\n');
}
