// T3 Code observations -> the leg-trajectory rows the Tool health rollup already reads.
// Pure: no I/O. The SQLite read lives in scripts/config-ui/t3-tool-health.ts; this turns its grouped rows
// into one synthetic row per T3 thread+session under lane 't3', skipping a session the journal already digested.

const TOOL_OF_TYPE = { command_execution: 'Bash', file_change: 'Edit', web_search: 'WebSearch', file_search: 'FileSearch', subagent: 'Agent' };
const DRIVER_PROFILE = { claudeagent: 'claude', codex: 'codex', antigravity: 'antigravity', cursor: 'cursor', grok: 'grok', acpregistry: 'acp' };
const GUARD = /^(?:⛔\s*|BLOCKED:\s*)?([a-z][a-z0-9-]*[a-z0-9])(?=[:\s]|$)/;
const DAY = /^\d{4}-\d{2}-\d{2}$/;

export const toolName = (type, name) => {
  if (type !== 'dynamic_tool') return TOOL_OF_TYPE[type] ?? null;
  if (typeof name !== 'string' || !name) return null;
  const m = /^([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+)$/.exec(name);
  return m ? `mcp__${m[1]}__${m[2]}` : name;
};

export const guardOf = (head) => {
  const m = GUARD.exec(String(head ?? '').trim());
  return m ? m[1] : 'other';
};

export function profileOf(instance) {
  if (typeof instance !== 'string' || !instance) return 'unknown';
  const i = instance.indexOf('_');
  const driver = (i < 0 ? instance : instance.slice(0, i)).toLowerCase();
  if (i < 0) return DRIVER_PROFILE[driver] ?? 'unknown';
  const p = instance.slice(i + 1).toLowerCase().replace(/^claude[_-]/, '').replace(/_/g, '-');
  return /^[a-z0-9][a-z0-9-]{0,40}$/.test(p) ? p : 'unknown';
}

const OUTCOME = (status, denied) => status === 'completed' ? 'ok' : status === 'failed' ? (denied ? 'denied' : 'error')
  : status === 'interrupted' || status === 'cancelled' ? 'interrupted' : 'unknown';

export function t3Evals(rows, skip = new Set()) {
  const groups = new Map(), dropped = new Set();
  let calls = 0;
  for (const r of Array.isArray(rows) ? rows : []) {
    if (!r || typeof r.thread !== 'string' || !DAY.test(r.day) || typeof r.tool !== 'string' || !(Number.isSafeInteger(r.n) && r.n > 0)) continue;
    const session = typeof r.session === 'string' && r.session ? r.session : null;
    if (session && skip.has(session)) { dropped.add(`${r.thread}\0${session}`); continue; }
    const key = `${r.thread}\0${session ?? ''}`;
    const g = groups.get(key) ?? { thread: r.thread, session, instance: r.instance, model: r.model, tools: new Map(), fails: new Map() };
    const t = g.tools.get(`${r.day}\0${r.tool}`) ?? { tool: r.tool, day: r.day, calls: 0, errors: 0, denials: 0, classes: {}, outcomes: { ok: 0, ok_blocked: 0, error: 0, denied: 0, no_verdict: 0, interrupted: 0, unknown: 0 } };
    const denied = typeof r.head === 'string';
    const outcome = OUTCOME(r.status, denied);
    t.calls += r.n; t.outcomes[outcome] += r.n; calls += r.n;
    if (outcome === 'denied' || outcome === 'error') {
      const guard = outcome === 'denied' ? guardOf(r.head) : null;
      const cls = outcome === 'denied' ? `denied/${guard}` : `error/${r.tool}`;
      t[outcome === 'denied' ? 'denials' : 'errors'] += r.n; t.classes[cls] = (t.classes[cls] ?? 0) + r.n;
      const f = g.fails.get(cls) ?? { class: cls, failure: outcome, count: 0, first: r.day, last: r.day };
      f.count += r.n; if (r.day < f.first) f.first = r.day; if (r.day > f.last) f.last = r.day;
      g.fails.set(cls, f);
    }
    g.tools.set(`${r.day}\0${r.tool}`, t); groups.set(key, g);
  }
  const evals = [...groups.values()].map((g) => {
    const days = [...g.tools.values()].map((t) => t.day).sort();
    const agent = { id: 'main', role: 'agent', kind: null, model: g.model || 'unknown' };
    const profile = profileOf(g.instance);
    const started = Date.parse(`${days[0]}T00:00:00Z`);
    return {
      eval: 'leg-trajectory', run_id: `t3:${g.thread}:${g.session ?? '-'}`, status: 'ok', lane: 't3', model: agent.model, ts: new Date(started).toISOString(),
      config: { profile }, meta: { started_ts: started, profile, source: 't3-store', tool_health: [...g.tools.values()].map((t) => ({ agent, lane: 't3', profile, tool: t.tool, day: t.day,
        calls: t.calls, failures: t.errors + t.denials, errors: t.errors, denials: t.denials, classes: t.classes, outcomes: t.outcomes })),
      tool_failures: [...g.fails.values()].map((f) => ({ agent, class: f.class, failure: f.failure, count: f.count, recovered: null, identical_retry: null,
        first_ts: Date.parse(`${f.first}T00:00:00Z`), last_ts: Date.parse(`${f.last}T23:59:59Z`), tool_call_ids: [] })) },
    };
  });
  return { evals, threads: new Set([...groups.values()].map((g) => g.thread)).size, calls, deduped: dropped.size };
}
