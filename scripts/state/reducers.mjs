
const EXIT = { containment: 2, 'schema-too-new': 3, 'migration-pending': 3, 'row-conflict': 4, 'rows-not-ready': 9 };

export class StateDbError extends Error {
  constructor(code, message) {
    super(message ?? code);
    this.name = 'StateDbError';
    this.code = code;
    this.exitCode = EXIT[code] ?? 1;
  }
}

export const CACHE_TABLES = ['skip_seen', 'ingest_runs', 'ingest_obs', 'scope_obs', 'pending_assess', 'cursor', 'assessment', 'pr_seen', 'cache_meta', 'verdicts'];
export const META_EVENT_KEYS = ['created', 'enabled', 'generation', 'lifecycle_seq', 'source', 'clock_start', 'clean_since', 'roster_confirmed', 'roster_dirty', 'status_log_generation'];


const INTS = new Set(['generation', 'number', 'offset', 'lock_gone_sweeps', 'malformed', 'lock_seen', 'record_present', 'is_draft', 'is_fork',
  'review_synthetic', 'status_log_generation', 'matched', 'ambiguous', 'mono', 'from', 'to', 'prev', 'level', 'drift', 'came_in', 'done', 'open']);
const ARRS = new Set(['scopes', 'covers', 'flags']);
const OBJS = new Set(['witness', 'data', 'log']);
const BOOLS = new Set(['overflow', 'rebase', 'needs_model_call', 'repo_inferred', 'late']);
export const PROOF_TARGETS = ['sandbox', 'container', 'microvm', 'full_vm'];
export const PRE_PR_STEPS = ['reviewed', 'checks-passed', 'checks-refused'];
export const GO_STEPS = [...PRE_PR_STEPS, 'recorded', 'ready', 'checklist', 'judge', 'chief', 'go-signed', 'manual-merge', 'merged'];
export const DRIFT_REASONS = ['unrecorded', 'write-not-applied', 'first-seen'];
const SHA_FIELDS = ['sha', 'sha_before', 'sha_after', 'sha_recorded'];
const CAPS = { reason: 500, thread: 500, raw_state: 40, doc: 1024, path: 1024, added: 8192, removed: 8192, changed: 8192 };
const DEFAULT_CAP = 1024;

const spec = (s) => {
  const req = [], opt = [];
  for (const t of s.split(/\s+/).filter(Boolean)) (t.endsWith('!') ? req : opt).push(t.replace('!', ''));
  return { req, opt };
};
export const BODY_SPECS = {
  'state.enable': spec('generation! scopes project'),
  'state.disable': spec('generation! reason'),
  'state.migrate': spec('from! to! file'),
  'state.cache-reset': spec('reason'),
  'ticket.record': spec('key! state! record_present! leg doc raw_state malformed lock_seen lock_gone_sweeps'),
  'ticket.proof_meta.set': spec('needs_model_call! proof_target'),
  'pr.go_step': spec('number! head_sha! step! note'),
  'version.count': spec('version! at! came_in! done! open!'),
  'merge.recorded': spec('repo! number! ticket! sha! contract! remaining slice repo_inferred'),
  'slice.added': spec('ticket! slice! spec!'),
  'config.write': spec('path! file! action! sha_before sha_after added removed changed backup script late'),
  'config.drift': spec('path! file! reason! sha sha_recorded added removed changed'),
  'config.ack': spec('path! file! sha drift'),
  'ticket.held': spec('ticket! kind! reason! owner! set_at! review_by! review_synthetic! on thread until_date line_sha rebase flags'),
  'ticket.hold-released': spec('ticket! reason line_sha rebase flags'),
  'pr.seen': spec('repo! number! branch! author! is_draft! is_fork! created_at! gh_state head slice'),
  'pr.gone': spec('repo! number!'),
  'hold.row': spec('slug! name! kind! ticket label doc source pr granted_at grantor session bytes_sha'),
  'hold.gone': spec('slug! name!'),
  'queue.doc': spec('doc! repo! state!'),
  'queue.held': spec('doc! name!'),
  'queue.unheld': spec('doc! name!'),
  'ingest.cursor-generation': spec('status_log_generation!'),
  'ingest.discontinuity': spec('source! reason! offset detail'),
  'ingest.rebase': spec('source! reason! status_log_generation! matched ambiguous history'),
  'ingest.dropped': spec('covers! reason! scopes overflow id at witness'),
  'shadow.scope-add': spec('scope! class! reason'),
  'shadow.scope-retire': spec('scope! reason'),
  'shadow.roster-confirm': spec('generation! scopes! reason'),
  'shadow.pending': spec('class! subject! op! since'),
  'shadow.diff': spec('class! subject! since detail'),
  'shadow.clear': spec('class! subject!'),
  'shadow.explain': spec('class! subject! reason!'),
  'shadow.gap-open': spec('scope! why! since! until witness'),
  'shadow.gap-close': spec('scope! witness'),
  'shadow.clock-start': spec('generation'),
  'row.open': spec('id! type! level data! state log'),
  'row.claim': spec('id! prev! state!'),
  'row.set': spec('id! prev! state! data log'),
  'row.close': spec('id! prev! state! data'),
};

const CLAIM_MS = 20 * 60 * 1000;
const claimEnd = (ts) => new Date(Date.parse(ts) + CLAIM_MS).toISOString();

function changeRow(tx, row) {
  const b = row.body;
  const cur = tx.get('SELECT type, state, owner, claim_until, body, event_id FROM rows WHERE id=?', [b.id]);
  if (!cur) throw new StateDbError('row-conflict', `no row ${b.id}`);
  if (cur.event_id !== b.prev) throw new StateDbError('row-conflict', `row ${b.id} is ${cur.state}${cur.owner ? `, held by ${cur.owner}` : ''}; it changed after event ${b.prev}`);
  let { owner, claim_until: until } = cur;
  if (row.kind === 'row.claim') { owner = row.actor; until = claimEnd(row.ts); }
  else if (row.kind === 'row.close') until = null;
  else if (b.state === 'open') { owner = null; until = null; }
  else if (owner === row.actor && until !== null) until = claimEnd(row.ts);
  const data = { ...b.data };
  if (cur.type === 'line' && data.owner !== undefined) {
    owner = data.owner;
    delete data.owner;
  }
  tx.run('UPDATE rows SET state=?, owner=?, claim_until=?, changed=?, body=?, event_id=? WHERE id=?',
    [b.state, owner, until, row.ts, JSON.stringify(sortKeys({ ...JSON.parse(cur.body), ...data })), row.id, b.id]);
}

const CTRL = /[\u0000-\u001f\u007f]/g;
export function clean(v, key, kind) {
  if (v === null || typeof v === 'boolean') return v;
  if (typeof v === 'string') {
    const s = v.replace(CTRL, '');
    const cap = CAPS[key] ?? DEFAULT_CAP;
    return s.length > cap ? s.slice(0, cap) : s;
  }
  if (typeof v === 'number') {
    if (!Number.isSafeInteger(v)) throw new StateDbError('bad-body', `${kind}: ${key} is not a safe integer`);
    return v;
  }
  if (Array.isArray(v)) return v.map((x) => clean(x, key, kind));
  if (typeof v === 'object') {
    const o = {};
    for (const k of Object.keys(v)) if (v[k] !== undefined) o[k] = clean(v[k], k, kind);
    return o;
  }
  throw new StateDbError('bad-body', `${kind}: ${key} has an unsupported value`);
}

function hasExpectedType(k, v) {
  if (INTS.has(k)) return Number.isSafeInteger(v);
  if (ARRS.has(k)) return Array.isArray(v);
  if (OBJS.has(k)) return typeof v === 'object' && !Array.isArray(v);
  if (BOOLS.has(k)) return typeof v === 'boolean';
  return typeof v === 'string';
}

function validateGoStepBody(body, out) {
  if (!GO_STEPS.includes(body.step)) throw new StateDbError('bad-body', 'invalid go step');
  if (!(out.number > 0 || (out.number === 0 && PRE_PR_STEPS.includes(body.step)))) throw new StateDbError('bad-body', 'invalid pr number');
  if (!/^[0-9a-f]{40}$/.test(body.head_sha)) throw new StateDbError('bad-body', 'invalid head_sha');
}

function validateVersionCountBody(out) {
  if (!out.version.trim()) throw new StateDbError('bad-body', 'invalid version');
  const at = Date.parse(out.at);
  if (!Number.isFinite(at) || new Date(at).toISOString() !== out.at) throw new StateDbError('bad-body', 'invalid time');
  for (const k of ['came_in', 'done', 'open']) if (out[k] < 0) throw new StateDbError('bad-body', `invalid ${k}`);
}

function validateConfigBody(kind, out) {
  for (const k of SHA_FIELDS) if (out[k] !== undefined && !/^[0-9a-f]{64}$/.test(out[k])) throw new StateDbError('bad-body', `${kind}: ${k} is not a sha256`);
  if (kind === 'config.drift' && !DRIFT_REASONS.includes(out.reason)) throw new StateDbError('bad-body', 'invalid drift reason');
}

function validateKindRules(kind, body, out) {
  if (kind === 'ticket.proof_meta.set') {
    if (body.proof_target !== undefined && !PROOF_TARGETS.includes(body.proof_target)) {
      throw new StateDbError('bad-body', 'invalid proof_target');
    }
    out.proof_target ??= 'sandbox';
  }
  if (kind === 'pr.go_step') validateGoStepBody(body, out);
  if (kind === 'version.count') validateVersionCountBody(out);
  if (kind.startsWith('config.')) validateConfigBody(kind, out);
}

export function validateBody(kind, body) {
  const sp = BODY_SPECS[kind];
  if (!sp) throw new StateDbError('unknown-kind', `no body allowlist for ${kind}`);
  if (body === null || typeof body !== 'object' || Array.isArray(body)) throw new StateDbError('bad-body', `${kind}: body is not an object`);
  const out = {};
  for (const k of Object.keys(body)) {
    const v = body[k];
    if (!sp.req.includes(k) && !sp.opt.includes(k)) throw new StateDbError('bad-body', `${kind}: unknown key ${k}`);
    if (v === undefined || v === null) continue;
    if (!hasExpectedType(k, v)) throw new StateDbError('bad-body', `${kind}: ${k} has the wrong type`);
    out[k] = clean(v, k, kind);
  }
  for (const k of sp.req) if (out[k] === undefined) throw new StateDbError('bad-body', `${kind}: missing ${k}`);
  validateKindRules(kind, body, out);
  return out;
}

export function sortKeys(v) {
  if (v === null || typeof v === 'string' || typeof v === 'boolean') return v;
  if (typeof v === 'number') {
    if (!Number.isSafeInteger(v)) throw new StateDbError('bad-body', 'canonical encoding refuses a non-integer number');
    return v;
  }
  if (Array.isArray(v)) return v.map(sortKeys);
  if (typeof v === 'object') {
    const o = {};
    for (const k of Object.keys(v).sort()) if (v[k] !== undefined) o[k] = sortKeys(v[k]);
    return o;
  }
  throw new StateDbError('bad-body', 'canonical encoding got an unsupported value');
}


const getMeta = (tx, k) => tx.get('SELECT value FROM meta WHERE key=?', [k])?.value ?? null;
const setMeta = (tx, k, v) => tx.run('INSERT INTO meta(key,value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value', [k, String(v)]);
const delMeta = (tx, k) => tx.run('DELETE FROM meta WHERE key=?', [k]);

function later(a, b) {
  if (a == null) return b;
  if (b == null) return a;
  const x = Date.parse(a), y = Date.parse(b);
  if (Number.isFinite(x) && Number.isFinite(y) && x !== y) return x > y ? a : b;
  return a >= b ? a : b;
}
const setClean = (tx, ts) => setMeta(tx, 'clean_since', later(getMeta(tx, 'clean_since'), ts));

export function scopeClass(scope) {
  if (scope.startsWith('prs:') || scope.startsWith('queue:')) return 'a';
  if (scope === 'status-log') return 'd';
  if (scope === 'workers') return 'b';
  if (scope === 'holds-register') return 'g';
  if (scope.startsWith('jira-mirror:')) return 'c';
  return 'a';
}

function ensureScope(tx, row, scope, cls, dirty, revive = false) {
  const cur = tx.get('SELECT state FROM roster WHERE scope=?', [scope]);
  if (!cur) {
    tx.run("INSERT INTO roster(scope,class,state,event_id) VALUES (?,?,'required',?)", [scope, cls ?? scopeClass(scope), row.id]);
    if (dirty) setMeta(tx, 'roster_dirty', '1');
  } else if (cur.state === 'retired' && revive) {
    tx.run("UPDATE roster SET state='required', class=?, event_id=? WHERE scope=?", [cls ?? scopeClass(scope), row.id, scope]);
    setMeta(tx, 'roster_dirty', '1');
  }
}

function mergeWitness(curJson, w) {
  const o = curJson ? JSON.parse(curJson) : {};
  if (w && typeof w.boot === 'string' && Number.isSafeInteger(w.mono)) o[w.boot] = Math.max(o[w.boot] ?? -Infinity, w.mono);
  const keys = Object.keys(o).sort();
  if (!keys.length) return null;
  return JSON.stringify(Object.fromEntries(keys.map((k) => [k, o[k]])));
}

function openGap(tx, row, scope, since, why, until, witness) {
  const cur = tx.get('SELECT until, until_mono FROM open_gaps WHERE scope=?', [scope]);
  if (!cur) {
    tx.run('INSERT INTO open_gaps(scope,since,why,until,until_mono,event_id) VALUES (?,?,?,?,?,?)',
      [scope, since, why, until ?? null, mergeWitness(null, witness), row.id]);
    return;
  }
  const nu = until == null ? cur.until : later(cur.until, until);
  tx.run('UPDATE open_gaps SET until=?, until_mono=? WHERE scope=?', [nu ?? null, mergeWitness(cur.until_mono, witness), scope]);
}

function setConfigFile(tx, row, sha) {
  const b = row.body;
  tx.run(`INSERT INTO config_files(path,sha,backup,acked_event,event_id) VALUES (?,?,?,?,?)
    ON CONFLICT(path) DO UPDATE SET sha=excluded.sha, backup=coalesce(excluded.backup, backup), acked_event=coalesce(excluded.acked_event, acked_event), event_id=excluded.event_id`,
  [b.path, sha ?? null, b.backup ?? null, b.drift ?? null, row.id]);
}

const ticketOf = (branch) => branch.match(/[a-z][a-z0-9]*-[0-9]+/i)?.[0].toUpperCase() ?? null;

function foldHolds(tx, row) {
  const t = row.subject;
  const evs = tx.all("SELECT id, kind, body FROM events WHERE subject=? AND kind IN ('ticket.held','ticket.hold-released') AND id<=? ORDER BY julianday(ts), id", [t, row.id]);
  const out = [];
  let open = null;
  for (const e of evs) {
    if (e.kind === 'ticket.held') {
      if (open) open.released_event = e.id;
      open = { event_id: e.id, released_event: null, b: JSON.parse(e.body) };
      out.push(open);
    } else if (open) {
      open.released_event = e.id;
      open = null;
    }
  }
  tx.run('DELETE FROM ticket_holds WHERE ticket=?', [t]);
  for (const h of out) {
    const b = h.b;
    tx.run('INSERT INTO ticket_holds(ticket,kind,on_key,thread,reason,owner,set_at,until_date,review_by,review_synthetic,released_event,event_id) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)',
      [t, b.kind, b.on ?? null, b.thread ?? null, b.reason, b.owner, b.set_at, b.until_date ?? null, b.review_by, b.review_synthetic, h.released_event, h.event_id]);
  }
}

function gapScopes(tx, b) {
  if (!b.overflow && b.scopes?.length) return b.scopes;
  return tx.all("SELECT scope FROM roster WHERE class='a' AND state='required' ORDER BY scope").map((r) => r.scope);
}


export function parseRepo(s) {
  if (typeof s !== 'string') return null;
  const t = s.trim();
  const m = t.match(/^(?:https:\/\/github\.com\/|ssh:\/\/git@github\.com\/|git@github\.com:|github\.com\/)([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+?)(?:\.git)?\/?$/)
    ?? t.match(/^([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+)$/);
  return m ? `${m[1]}/${m[2]}`.toLowerCase() : null;
}

export const reducers = {
  'slice.added'(tx, { id, body: b }) {
    tx.run("INSERT INTO slices(ticket,slice,spec,state,event_id) VALUES (?,?,?,'open',?) ON CONFLICT(ticket,slice) DO NOTHING",
      [b.ticket, b.slice, b.spec, id]);
  },
  'merge.recorded'(tx, { id, body: b }) {
    const repo = parseRepo(b.repo);
    if (!repo) throw new StateDbError('bad-body', 'invalid merge repository');
    const inserted = tx.run(`INSERT INTO merges(repo,number,ticket,slice,sha,contract,remaining,event_id) VALUES (?,?,?,?,?,?,?,?)
      ON CONFLICT(repo,number,ticket) DO UPDATE SET slice=excluded.slice, contract=excluded.contract, remaining=excluded.remaining, event_id=excluded.event_id
      WHERE (SELECT source FROM events WHERE id=merges.event_id)='github' AND (SELECT source FROM events WHERE id=excluded.event_id)<>'github'`,
      [repo, b.number, b.ticket, b.slice ?? null, b.sha, b.contract, b.remaining ?? null, id]);
    if (!inserted.changes || !b.slice) return;
    tx.run(`INSERT INTO slices(ticket,slice,spec,state,repo,pr,event_id) VALUES (?,?,'merge-row','merged',?,?,?)
      ON CONFLICT(ticket,slice) DO UPDATE SET state='merged', repo=excluded.repo, pr=excluded.pr, event_id=excluded.event_id
      WHERE slices.state != 'merged'`, [b.ticket, b.slice, repo, b.number, id]);
  },
  'state.enable'(tx, row) {
    const b = row.body;
    setMeta(tx, 'enabled', '1');
    setMeta(tx, 'generation', b.generation);
    setMeta(tx, 'lifecycle_seq', Number(getMeta(tx, 'lifecycle_seq') ?? 0) + 1);
    for (const k of ['clock_start', 'clean_since', 'roster_confirmed']) delMeta(tx, k);
    setMeta(tx, 'roster_dirty', '0');
    for (const t of ['assessment', 'scope_obs', 'pending_assess', 'cache_meta']) tx.run(`DELETE FROM ${t}`);
    for (const s of b.scopes ?? []) ensureScope(tx, row, s.scope, s.class, false);
  },
  'state.disable'(tx) {
    setMeta(tx, 'enabled', '0');
    setMeta(tx, 'lifecycle_seq', Number(getMeta(tx, 'lifecycle_seq') ?? 0) + 1);
  },
  'state.migrate'(tx, row) {
    if (getMeta(tx, 'created') !== null) return;
    setMeta(tx, 'created', row.ts);
    for (const [k, v] of [['enabled', '0'], ['generation', '0'], ['lifecycle_seq', '0'], ['source', 'files'], ['status_log_generation', '1'], ['roster_dirty', '0']]) setMeta(tx, k, v);
  },
  'state.cache-reset'(tx) {
    for (const t of CACHE_TABLES) {
      if (tx.get("SELECT 1 x FROM sqlite_master WHERE type='table' AND name=?", t)) tx.run(`DELETE FROM ${t}`);
    }
  },
  'ticket.record'(tx, row) {
    const b = row.body;
    tx.run(`INSERT INTO tickets(key,leg,doc,state,raw_state,malformed,lock_seen,lock_gone_sweeps,record_present,event_id) VALUES (?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(key) DO UPDATE SET leg=excluded.leg, doc=excluded.doc, state=excluded.state, raw_state=excluded.raw_state, malformed=excluded.malformed,
      lock_seen=excluded.lock_seen, lock_gone_sweeps=excluded.lock_gone_sweeps, record_present=excluded.record_present, event_id=excluded.event_id`,
    [b.key, b.leg ?? null, b.doc ?? null, b.state, b.raw_state ?? null, b.malformed ?? 0, b.lock_seen ?? null, b.lock_gone_sweeps ?? null, b.record_present, row.id]);
  },
  'ticket.proof_meta.set'() {},
  'pr.go_step'() {},
  'version.count'() {},
  'config.write': (tx, row) => setConfigFile(tx, row, row.body.sha_after),
  'config.drift': (tx, row) => setConfigFile(tx, row, row.body.sha),
  'config.ack': (tx, row) => setConfigFile(tx, row, row.body.sha),
  'ticket.held': foldHolds,
  'ticket.hold-released': foldHolds,
  'pr.seen'(tx, row) {
    const b = row.body;
    tx.run(`INSERT INTO prs(repo,number,branch,ticket,author,head,gh_state,is_draft,is_fork,created_at,slice,event_id) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(repo,number) DO UPDATE SET branch=excluded.branch, ticket=excluded.ticket, author=excluded.author, head=excluded.head, gh_state=excluded.gh_state,
      is_draft=excluded.is_draft, is_fork=excluded.is_fork, created_at=excluded.created_at, slice=excluded.slice, event_id=excluded.event_id`,
    [b.repo, b.number, b.branch, ticketOf(b.branch), b.author, b.head ?? null, b.gh_state ?? 'open', b.is_draft, b.is_fork, b.created_at, b.slice ?? null, row.id]);
  },
  'pr.gone'(tx, row) {
    tx.run("UPDATE prs SET gh_state='gone', event_id=? WHERE repo=? AND number=?", [row.id, row.body.repo, row.body.number]);
  },
  'hold.row'(tx, row) {
    const b = row.body;
    tx.run(`INSERT INTO holds(slug,name,kind,ticket,label,doc,source,pr,granted_at,grantor,session,bytes_sha,event_id) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
      ON CONFLICT(slug,name) DO UPDATE SET kind=excluded.kind, ticket=excluded.ticket, label=excluded.label, doc=excluded.doc, source=excluded.source, pr=excluded.pr,
      granted_at=excluded.granted_at, grantor=excluded.grantor, session=excluded.session, bytes_sha=excluded.bytes_sha, event_id=excluded.event_id`,
    [b.slug, b.name, b.kind, b.ticket ?? null, b.label ?? null, b.doc ?? null, b.source ?? null, b.pr ?? null, b.granted_at ?? null, b.grantor ?? null, b.session ?? null, b.bytes_sha ?? null, row.id]);
  },
  'hold.gone'(tx, row) {
    tx.run('DELETE FROM holds WHERE slug=? AND name=?', [row.body.slug, row.body.name]);
  },
  'queue.doc'(tx, row) {
    const b = row.body;
    tx.run('INSERT INTO queue_docs(doc,repo,state,event_id) VALUES (?,?,?,?) ON CONFLICT(doc) DO UPDATE SET repo=excluded.repo, state=excluded.state, event_id=excluded.event_id',
      [b.doc, b.repo, b.state, row.id]);
  },
  'queue.held'(tx, row) {
    const b = row.body;
    if (!tx.get('SELECT 1 x FROM queue_docs WHERE doc=?', [b.doc])) throw new StateDbError('bad-body', `queue.held: unknown doc ${b.doc}`);
    tx.run('INSERT INTO queue_holds(doc,name,event_id) VALUES (?,?,?) ON CONFLICT(doc,name) DO UPDATE SET event_id=excluded.event_id', [b.doc, b.name, row.id]);
  },
  'queue.unheld'(tx, row) {
    tx.run('DELETE FROM queue_holds WHERE doc=? AND name=?', [row.body.doc, row.body.name]);
  },
  'ingest.cursor-generation'(tx, row) {
    setMeta(tx, 'status_log_generation', row.body.status_log_generation);
  },
  'ingest.discontinuity'() {},
  'ingest.rebase'(tx, row) {
    setMeta(tx, 'status_log_generation', row.body.status_log_generation);
  },
  'ingest.dropped'(tx, row) {
    const b = row.body;
    for (const scope of gapScopes(tx, b)) {
      ensureScope(tx, row, scope, null, true);
      if (tx.get('SELECT state FROM roster WHERE scope=?', [scope]).state !== 'required') continue;
      openGap(tx, row, scope, b.covers[0], b.reason, b.covers[1], b.witness);
    }
  },
  'shadow.scope-add'(tx, row) {
    ensureScope(tx, row, row.body.scope, row.body.class, true, true);
    setMeta(tx, 'roster_dirty', '1');
  },
  'shadow.scope-retire'(tx, row) {
    const s = row.body.scope;
    if (!tx.get('SELECT 1 x FROM roster WHERE scope=?', [s])) tx.run("INSERT INTO roster(scope,class,state,event_id) VALUES (?,?,'retired',?)", [s, scopeClass(s), row.id]);
    else tx.run("UPDATE roster SET state='retired', event_id=? WHERE scope=?", [row.id, s]);
    if (tx.get('SELECT 1 x FROM open_gaps WHERE scope=?', [s])) {
      tx.run('DELETE FROM open_gaps WHERE scope=?', [s]);
      setClean(tx, row.ts);
    }
    if (s.startsWith('queue:')) tx.run("UPDATE queue_docs SET state='retired', event_id=? WHERE doc=?", [row.id, s.slice(6)]);
    setMeta(tx, 'roster_dirty', '1');
  },
  'shadow.roster-confirm'(tx, row) {
    setMeta(tx, 'roster_confirmed', row.ts);
    setMeta(tx, 'roster_dirty', '0');
    setClean(tx, row.ts);
  },
  'shadow.pending'(tx, row) {
    const b = row.body;
    if (b.op !== 'open' && b.op !== 'done') throw new StateDbError('bad-body', 'shadow.pending: op must be open or done');
    if (b.op === 'open') tx.run('INSERT OR IGNORE INTO shadow_subjects(class,subject,pending_since,event_id) VALUES (?,?,?,?)', [b.class, b.subject, b.since ?? row.ts, row.id]);
    else tx.run('DELETE FROM shadow_subjects WHERE class=? AND subject=?', [b.class, b.subject]);
  },
  'shadow.diff'(tx, row) {
    const b = row.body;
    tx.run("INSERT OR IGNORE INTO shadow_open(class,subject,since,state,event_id) VALUES (?,?,?,'open',?)", [b.class, b.subject, b.since ?? row.ts, row.id]);
  },
  'shadow.clear'(tx, row) {
    tx.run('DELETE FROM shadow_open WHERE class=? AND subject=?', [row.body.class, row.body.subject]);
    setClean(tx, row.ts);
  },
  'shadow.explain'(tx, row) {
    tx.run("UPDATE shadow_open SET state='explained', event_id=? WHERE class=? AND subject=?", [row.id, row.body.class, row.body.subject]);
    setClean(tx, row.ts);
  },
  'shadow.gap-open'(tx, row) {
    const b = row.body;
    ensureScope(tx, row, b.scope, null, true);
    if (tx.get('SELECT state FROM roster WHERE scope=?', [b.scope]).state !== 'required') return;
    openGap(tx, row, b.scope, b.since, b.why, b.until, b.witness);
  },
  'shadow.gap-close'(tx, row) {
    tx.run('DELETE FROM open_gaps WHERE scope=?', [row.body.scope]);
    setClean(tx, row.ts);
  },
  'shadow.clock-start'(tx, row) {
    setMeta(tx, 'clock_start', row.ts);
    setClean(tx, row.ts);
  },
  'row.open'(tx, row) {
    const b = row.body;
    if (b.state !== undefined && !['line', 'chieforder', 'branch', 'worktree', 'pull'].includes(b.type) && (b.type !== 'run' || !b.data.run_id)) throw new StateDbError('bad-body', 'only lines, the order of work, branches, work trees, pull requests and imported runs have an initial state');
    const data = { ...b.data };
    const owner = b.type === 'line' || b.state !== undefined ? data.owner : null;
    if (owner !== null) delete data.owner;
    tx.run('INSERT INTO rows(type,id,state,owner,level,opened,changed,body,event_id) VALUES (?,?,?,?,?,?,?,?,?)',
      [b.type, b.id, b.state ?? 'open', owner ?? null, b.level ?? null, row.ts, row.ts, JSON.stringify(sortKeys(data)), row.id]);
  },
  'row.claim': changeRow,
  'row.set': changeRow,
  'row.close': changeRow,
};
