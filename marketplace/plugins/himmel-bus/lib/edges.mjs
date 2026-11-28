import { legacyNamesOn } from '../../../../scripts/lib/env-alias.mjs';

export const canonRole = value => (value === 'console' ? 'chief' : value === 'leg' && legacyNamesOn() ? 'worker' : value);
const role = (peers, name) => canonRole(peers[name]?.role);
const PAIRED = ['worker', 'judge', 'consult'];

function declared(peers, name) {
  const me = peers[name];
  const mine = role(peers, name);
  const out = [];
  if (me.console && PAIRED.includes(mine) && role(peers, me.console) === 'chief') out.push(me.console);
  const mate = role(peers, me.pair);
  if (me.pair && PAIRED.includes(mine) && PAIRED.includes(mate) && (mine === 'worker' || mate === 'worker')) out.push(me.pair);
  if (me.predecessor && mine === 'chief' && role(peers, me.predecessor) === 'chief') out.push(me.predecessor);
  return out.filter(other => other !== name);
}

export function edgeList(peers, name) {
  if (!peers[name]) return [];
  const out = new Set(declared(peers, name));
  for (const other of Object.keys(peers)) {
    if (declared(peers, other).includes(name)) out.add(other);
  }
  return [...out].sort();
}

export function check(peers, from, to) {
  const list = edgeList(peers, from);
  if (list.includes(to)) return { ok: true };
  return { ok: false, error: `no edge to ${to}; your edges: ${list.join(', ') || '(none)'}` };
}
