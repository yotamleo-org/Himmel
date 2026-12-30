#!/usr/bin/env bash
# config-audit.sh — the station config audit log, its backups, the watcher and
# the restore.
#
# WHY: on 2026-10-31 ~/.himmel/config.json vanished and nothing said so. For
# about 5 hours the fleet cap fell to 4 and five gates switched off. No writer
# logged a write, so the deleter was never found, and only the operator at the
# keyboard could put it back.
#
#   config-audit.sh pre <file> [--script NAME]       back up the full set; prints the backup id
#   config-audit.sh post <id> <file> <action> [--script NAME] [--pid N] [--staged done|tried]
#                                                    append the audit row; keep N backups
#   config-audit.sh list                             the newest 10 backups of both groups, newest first,
#                                                    with a key-name diff (restore by id reaches older ones)
#   config-audit.sh scrub [--dry-run] "<names>" "<secret names>"
#                                                    drop those names' lines from every backup's .env
#                                                    copy, keeping the manifest sha256 and digest true;
#                                                    names only (migrate-env.sh, after a keyring move)
#   config-audit.sh restore <id> [--file NAME] [--key NAME] [--yes] [--script NAME]
#                                                    put a backup's set back, one file of it, or one
#                                                    key (a dotted name in JSON; --file picks one when
#                                                    two files hold it); audited, backed up. Its output
#                                                    lists the key names it removes and changes ahead of
#                                                    the result, and without --yes it writes nothing when
#                                                    it would remove any
#   config-audit.sh watch                            alert on a deleted, truncated or key-losing file, once a
#                                                    re-read agrees on the same loss;
#                                                    on a healthy read keep a value backup of the config files;
#                                                    a key whose value now sits under a new name is a rename:
#                                                    one information line on stderr, no alert
#   config-audit.sh check                            the same comparison, read-only (the doctor): LOSS rows
#                                                    (exit 3), RENAME <file> <old> <new> <path> rows (exit 0), then
#                                                    BACKUP <id> <age> and NOBACKUP <file> <path> for a present
#                                                    file no backup holds (exit 0); UNKNOWN .env <why> <path>
#                                                    when the .env read is not the recorded path (exit 0); a .env
#                                                    gone from the recorded path, or a recorded himmelctl cache
#                                                    .env gone, is a deleted LOSS
#   config-audit.sh accept [--live]                  take the live set as healthy (a deliberate hand edit);
#                                                    refuses (exit 1, watch.json unchanged) when no .env path resolves
#                                                    or the .env read is not the recorded one; --live records the
#                                                    .env read here in place of a recorded one that still exists
#   config-audit.sh denied <file> <action> [--script NAME] [--pid N]
#                                                    log a refused write (block-himmel-config-writes.sh)
#
# THE SET: every audited backup holds the whole station config together (a
# watcher backup holds the config files only, never .env; see STATE): the .env
# load_dotenv reads, ~/.himmel/himmel.conf, himmel.conf.local and config.json
# (plus the written file when it is none of these, e.g. a settings.json). So a
# restore brings back every key, including keys that lived in .env before the
# split. A whole restore writes back the four set files a backup holds and nothing
# else: it never deletes a file the backup lacks, and a settings.json copy under
# extra/ is for recovery by hand (restoring hook wiring remotely could unwire a
# newer guard). When a restored .env still holds behaviour or gate keys (a pre-split
# backup), the restore runs scripts/setup/migrate-env.sh to map them forward;
# without the operator's consent key that prints the plan and the keys keep
# working from .env with a DEPRECATED notice.
#
# STATE under ~/.himmel/state/config-audit/ (mode 700, files 600):
#   audit.jsonl   one row per write: ts, pid, session, script, file, action,
#                 before and after sha256, keys_added / keys_removed /
#                 keys_changed (NAMES, never values), backup id
#   backups/<id>/ the set as it was before a write; HIMMEL_CONFIG_BACKUPS_KEEP
#                 (default 10) newest are kept per written file. An unchanged
#                 set reuses the newest backup instead of copying it again.
#                 watch and accept also back the config files up (config.json,
#                 himmel.conf, himmel.conf.local; never .env) whenever they read
#                 healthy (script "watch"), the first run included: a changed
#                 value is a new backup and never replaces the last one, a value
#                 that flips back reuses its earlier backup, and a deleted or
#                 key-losing file backs up nothing, so the last good copy stays.
#                 Watcher and audited backups reuse and prune apart. A backup
#                 that fails exits watch with 4 after the alerts are sent. A dir
#                 with no manifest, or one that is not JSON, is removed
#                 after 10 minutes. A value change
#                 under the same key names reads healthy: the earlier value is
#                 the previous backup. A deleted .env restores only from an
#                 audited backup (or a migrate-env copy in ~/.himmel/env-backups,
#                 by hand); newer watcher backups push the audited ones off
#                 list, but restore by id still reaches them.
#   watch.json    the last healthy key snapshot of the set; an audited write
#                 moves it, so only an unaudited loss alerts
#   alerts.jsonl  every alert the watcher raised; alerted = the last one sent
#
# An alert goes to the operator's Telegram DM (the bridge outbox, as
# merge-block-alert.sh does) and to every armed chief inbox
# (<bridge root>/consoles/*.md, appended only when the file exists). It names
# the file, the lost keys and the newest backup that still holds them.
#
# Values never reach stdout, stderr, the audit log or an alert: keys are read
# by name. Backups hold values (they are copies), so they are mode 600.
#
# Exit: 0 ok; 1 a step failed (a writer warns and carries on: an audit fault
# never fails a config write); 2 usage; check exits 3 when it finds a loss; watch
# exits 4 when a healthy backup could not be kept (after its alerts went out).
#
#
# Seams (tests): HIMMEL_CONFIG_DIR (the station dir), HIMMEL_CONFIG_AUDIT_DIR,
# HIMMEL_CONFIG_AUDIT_ENV_FILE (the .env of the set), HIMMEL_CONFIG_BACKUPS_KEEP,
# HIMMEL_CONFIG_AUDIT_REREAD_MS (the wait before the re-read; default 2000),
# HIMMEL_CONFIG_ALERT_CMD (replaces both alert sinks; called as `$CMD <text>`),
# BRIDGE_ROOT, TELEGRAM_ACCESS_PATH. Under HIMMEL_TEST_FIXTURE=1 the default
# sinks refuse unless BRIDGE_ROOT names a sandbox.
# Platform: bash 3.2-safe; needs node.

_CA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=load-dotenv.sh
. "$_CA_DIR/load-dotenv.sh"

_ca_usage() {
    sed -n 's/^#   config-audit.sh/config-audit.sh/p' "${BASH_SOURCE[0]}" >&2
    printf '%s\n' "config-audit.sh staged <id> <file> <new file|-> <action> [--script NAME] [--pid N]   record the write as an event before its rename; prints done or tried, the word post takes after --staged" \
        "config-audit.sh drift   read-only (the doctor): DB, PASS, MISSING and DRIFT rows" \
        "config-audit.sh accept --file PATH   take one changed file that this set does not hold, such as the .env of another checkout; watch.json is unchanged" \
        "accept exits 1 with result=incomplete when the state database could not record it, a file cannot be read or a himmel write is under way" >&2
    echo "config-audit.sh week                             read-only: the watch passes and gaps of the last seven days (UTC)" >&2
    exit 2
}

_ca_env_file() {
    if [ -n "${HIMMEL_CONFIG_AUDIT_ENV_FILE:-}" ]; then printf '%s' "$HIMMEL_CONFIG_AUDIT_ENV_FILE"; return; fi
    local root="${HIMMEL_REPO:-}"
    [ -n "$root" ] && [ -d "$root" ] || root="$_CA_DIR/../.."
    ( cd "$root" 2>/dev/null && _load_dotenv_envfile "" )
}

# shellcheck disable=SC2016 # node source, not shell
_CA_JS='
const fs = require("fs"), path = require("path"), crypto = require("crypto");
const E = process.env;
const [verb, ...argv] = process.argv.slice(1);
const STATE = E.CA_STATE, BACK = path.join(STATE, "backups");
const KEEP = Math.max(1, parseInt(E.HIMMEL_CONFIG_BACKUPS_KEEP || "10", 10) || 10);
const SET = { ".env": E.CA_ENV, "himmel.conf": E.CA_CONF, "himmel.conf.local": E.CA_LOCAL, "config.json": E.CA_JSON };
const ID = /^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{4}$/;
const ORPHAN_GRACE_MS = 600000;
const sha = (b) => b === null ? null : crypto.createHash("sha256").update(b).digest("hex");
const read = (p) => { try { return fs.readFileSync(p); } catch { return null; } };
const opt = (name, dflt) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] : dflt; };
const mkdir = (d) => { fs.mkdirSync(d, { recursive: true, mode: 0o700 }); };
const now = () => new Date().toISOString().replace(/\.\d+Z$/, "Z");
const dayNow = () => E.HIMMEL_TEST_FIXTURE === "1" && E.HIMMEL_CONFIG_AUDIT_NOW
  ? new Date(E.HIMMEL_CONFIG_AUDIT_NOW).toISOString().replace(/\.\d+Z$/, "Z") : now();
const clean = (s) => String(s).replace(/[\x00-\x1f\x7f]/g, "?");
const say = (line) => console.log(clean(line));
const quoted = (p) => /^[A-Za-z0-9_\/.+@%:=,-]+$/.test(p) ? p : "\x27" + p.replace(/\x27/g, "\x27\\\x27\x27") + "\x27";

// Key names of one file, with a per-key value digest kept in memory only.
// JSON: dotted leaf paths through objects (an array is a leaf). null = unparseable.
function keys(name, buf) {
  const out = new Map();
  if (buf === null) return out;
  if (name.endsWith(".json")) {
    let doc;
    try { doc = JSON.parse(buf.toString("utf8")); } catch { return null; }
    if (!doc || typeof doc !== "object" || Array.isArray(doc)) return null;
    const walk = (o, pre) => {
      for (const k of Object.keys(o)) {
        const v = o[k], p = pre ? pre + "." + k : k;
        if (v && typeof v === "object" && !Array.isArray(v) && Object.keys(v).length) walk(v, p);
        else out.set(p, sha(JSON.stringify(v)));
      }
    };
    walk(doc, "");
    return out;
  }
  for (const raw of buf.toString("utf8").split("\n")) {
    const l = raw.replace(/\r$/, "");
    if (/^\s*#/.test(l)) continue;
    const i = l.indexOf("=");
    if (i < 1) continue;
    const k = l.slice(0, i).trim().replace(/^export\s+/, "");
    if (/^[A-Za-z_][A-Za-z0-9_]*$/.test(k)) out.set(k, sha(l.slice(i + 1)));
  }
  return out;
}
function diff(before, after) {
  const b = before || new Map(), a = after || new Map();
  return {
    keys_added: [...a.keys()].filter((k) => !b.has(k)).sort(),
    keys_removed: [...b.keys()].filter((k) => !a.has(k)).sort(),
    keys_changed: [...a.keys()].filter((k) => b.has(k) && b.get(k) !== a.get(k)).sort(),
  };
}
let known = null;
function knownNames() {
  if (!known) known = new Set(E.CA_NAMES.split("\n").flatMap((f) => (read(f) || Buffer.alloc(0)).toString("utf8").match(/\b[A-Z][A-Z0-9_]{2,63}\b/g) || []));
  return known;
}
function eventNames(name, d) {
  const show = (k) => name.endsWith(".json") ? k.replace(/\s+/g, "_") : knownNames().has(k) ? k : "?";
  const list = (l) => [...new Set(l.map(show))].join(" ") || undefined;
  return { added: list(d.keys_added), removed: list(d.keys_removed), changed: list(d.keys_changed) };
}
// A path through its links; an absent file through the links of its directory.
const real = (p) => {
  const r = path.resolve(p);
  try { return fs.realpathSync(r); } catch {}
  try { return path.join(fs.realpathSync(path.dirname(r)), path.basename(r)); } catch { return r; }
};
const sameEnv = (a, b) => Boolean(a && b && a.path && b.path && real(a.path) === real(b.path));
const isCache = (p) => Boolean(p && E.CA_ENV_CACHE && real(p) === real(E.CA_ENV_CACHE));
const wasCache = (s) => Boolean(s && (s.cache || isCache(s.path)));
const cacheGone = (s) => Boolean(s && s.present && wasCache(s) && !fs.existsSync(s.path));
const nameOf = (file) => {
  const r = real(file);
  for (const [n, p] of Object.entries(SET)) if (p && real(p) === r) return n;
  return null;
};
// Audited: a member of the set, or a file under ~/.claude (the settings the
// wire-* writers rewrite). Anything else (a test fixture, a scratch copy) is
// not station config, so it never backs up the live set.
const inScope = (file) => {
  if (nameOf(file)) return true;
  if (!E.HOME) return false;
  return real(file).startsWith(real(path.join(E.HOME, ".claude")) + path.sep);
};
// The members of a backup for a target: the set, plus the target when it is outside it.
function members(target) {
  const m = Object.entries(SET).filter(([, p]) => p).map(([n, p]) => [n, p]);
  if (target && !nameOf(target)) m.push(["extra/" + path.basename(target), real(target)]);
  return m;
}
function manifests() {
  let ids = [];
  try { ids = fs.readdirSync(BACK).filter((d) => ID.test(d)); } catch { return []; }
  const out = [];
  for (const id of ids) {
    const dir = path.join(BACK, id);
    try {
      if (!fs.lstatSync(dir).isDirectory()) continue;
      out.push(Object.assign(JSON.parse(fs.readFileSync(path.join(dir, "manifest.json"), "utf8")), { id, dir }));
    } catch { /* a half-written backup is skipped */ }
  }
  // Newest first: by write time (ms), then id; ids of one second differ only by
  // their random suffix.
  return out.sort((x, y) => ((y.ms || 0) - (x.ms || 0)) || (x.id < y.id ? 1 : -1));
}
function writeFile600(p, data) {
  const buf = Buffer.isBuffer(data) ? data : Buffer.from(data);
  const fd = fs.openSync(p, fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_EXCL | fs.constants.O_NOFOLLOW, 0o600);
  try { for (let off = 0; off < buf.length;) off += fs.writeSync(fd, buf, off, buf.length - off); } finally { fs.closeSync(fd); }
}
function appendRow(file, row) {
  mkdir(STATE);
  const fd = fs.openSync(file, fs.constants.O_WRONLY | fs.constants.O_APPEND | fs.constants.O_CREAT | fs.constants.O_NOFOLLOW, 0o600);
  try { fs.appendFileSync(fd, JSON.stringify(row) + "\n"); } finally { fs.closeSync(fd); }
}

function stateDb(op, input) {
  const r = require("child_process").spawnSync(process.execPath, ["--no-warnings", E.CA_STATE_LIB, op],
    { input: JSON.stringify(Object.assign({ station: E.CA_STATION }, input)), encoding: "utf8", maxBuffer: Infinity, timeout: 8000, killSignal: "SIGKILL" });
  if (r.error && r.error.code === "ETIMEDOUT") return { status: "locked" };
  try { return JSON.parse(r.stdout); } catch { return { status: fs.existsSync(E.CA_STATE_LIB) ? "broken" : "absent" }; }
}
const noState = (r) => r.status === "absent" || r.status === "disabled";
const stateSays = (r, what) => clean(`the state database is ${r.status}${r.why ? ` (${r.why})` : ""}; no event was recorded for ${what}`);
function stateWrite(target, before, after, w, op = "write") {
  const set = nameOf(target), name = set || "extra/" + path.basename(target);
  const names = eventNames(name, diff(keys(name, before), keys(name, after)));
  const r = stateDb(op, Object.assign({ path: set ? path.resolve(SET[set]) : real(target), file: name, action: w.action, script: w.script,
    pid: Number(w.pid) || null, late: w.late, backup: ID.test(w.id || "") ? path.join(BACK, w.id) : null, sha_before: sha(before), sha_after: sha(after) }, names));
  if (r.status !== "ok" && op === "write" && (w.late || noState(r))) console.error("config-audit: " + stateSays(r, name));
  return r.status === "ok" || noState(r) ? "done" : "tried";
}
function staged(id, target, next, action, script, pid) {
  if (!inScope(target)) return "done";
  return stateWrite(target, read(target), next === "-" ? null : fs.readFileSync(next), { id, action, script, pid });
}

function pre(target, script) {
  if (!inScope(target)) return "";
  mkdir(BACK);
  const watcher = script === "watch";
  // The watcher leaves .env out: it holds secrets, changes often, and a scrubbed
  // secret would be copied back within a minute. Only an audited write copies it.
  let m = members(target).filter(([n]) => !(watcher && n === ".env"));
  let envLeftOut;
  const env = m.find(([n]) => n === ".env");
  if (env) {
    const scope = require(E.CA_SCOPE);
    if (scope.leftOut(env[1], BACK)) {
      envLeftOut = env[1];
      m = m.filter(([n]) => n !== ".env");
      try { fs.writeSync(Number(E.CA_NOTE_FD) || 2, scope.note(envLeftOut) + "\n"); } catch {}
    }
  }
  const files = {};
  for (const [n, p] of m) { const b = read(p); files[n] = { path: p, sha256: sha(b) }; }
  const digest = sha(Buffer.from(JSON.stringify(m.map(([n]) => [n, files[n].sha256]))));
  // Reuse is per group: a watcher pass never stands in for an audited pre-image.
  const group = manifests().filter((x) => x.target === real(target) && (x.script === "watch") === watcher);
  if (watcher) {
    // A value that flips back to an earlier state reuses that backup and moves it
    // to the front, so a flapping value writes nothing.
    const same = group.find((x) => x.digest === digest);
    if (same) { if (same !== group[0]) bump(same, group[0]); return same.id; }
  } else if (group[0] && group[0].digest === digest) return group[0].id;
  const stamp = new Date().toISOString().replace(/[-:]/g, "").replace(/\.\d+Z$/, "Z");
  const id = stamp + "-" + crypto.randomBytes(2).toString("hex");
  const dir = path.join(BACK, id);
  fs.mkdirSync(dir, { mode: 0o700 });
  try {
    for (const [n, p] of m) {
      const b = read(p);
      if (b === null) continue;
      if (n.startsWith("extra/")) mkdir(path.join(dir, "extra"));
      writeFile600(path.join(dir, n), b);
    }
    writeFile600(path.join(dir, "manifest.json"), JSON.stringify({ ts: now(), ms: Date.now(), script, target: real(target), digest, files, env_left_out: envLeftOut }, null, 1) + "\n");
  } catch (e) {
    fs.rmSync(dir, { recursive: true, force: true });
    throw e;
  }
  return id;
}
// Moves a backup to the front of its group: a new write time in its manifest.
function bump(x, front) {
  const { id, dir, ...man } = x;
  man.ms = Math.max(Date.now(), (front.ms || 0) + 1);
  man.ts = now();
  const tmp = path.join(dir, "manifest.json.bump-" + process.pid);
  fs.rmSync(tmp, { force: true });
  writeFile600(tmp, JSON.stringify(man, null, 1) + "\n");
  fs.renameSync(tmp, path.join(dir, "manifest.json"));
}

function prune() {
  const byTarget = new Map();
  // Watcher backups are their own group, so watch churn never evicts the audited
  // history of the same file, nor the reverse.
  for (const x of manifests()) {
    const key = x.target + (x.script === "watch" ? "|watch" : "");
    const l = byTarget.get(key) || [];
    l.push(x);
    byTarget.set(key, l);
  }
  for (const l of byTarget.values()) for (const x of l.slice(KEEP)) fs.rmSync(x.dir, { recursive: true, force: true });
  // A killed or failed write can leave a backup dir whose manifest is missing or
  // not JSON, which manifests() skips and nothing else removes; it goes after a
  // grace period. Any other read error (a permission fault, an I/O error) says
  // nothing about the backup, so that dir stays.
  let ids = [];
  try { ids = fs.readdirSync(BACK).filter((d) => ID.test(d)); } catch { return; }
  for (const id of ids) {
    const dir = path.join(BACK, id);
    try {
      const st = fs.lstatSync(dir);
      if (!st.isDirectory() || Date.now() - st.mtimeMs <= ORPHAN_GRACE_MS) continue;
      try { JSON.parse(fs.readFileSync(path.join(dir, "manifest.json"), "utf8")); continue; } catch (e) {
        if (!(e instanceof SyntaxError || (e && e.code === "ENOENT"))) continue;
      }
      fs.rmSync(dir, { recursive: true, force: true });
    } catch { /* gone already */ }
  }
}

const DAYS = path.join(STATE, "watch-days.jsonl");
const GAP_MS = 600000, DAY_MS = 86400000, KEEP_DAYS = 60;
const pass = { failed: false, alerts: 0, rereads: 0 };
const dayBefore = (day, n) => new Date(Date.parse(day) - n * DAY_MS).toISOString().slice(0, 10);
function jsonRows(file) {
  let text = "";
  try {
    // lstat first: reading a FIFO left at this path would hang the watcher.
    if (!fs.lstatSync(file).isFile()) throw new Error("not a file");
    text = fs.readFileSync(file, "utf8");
  } catch (e) { if (e.code !== "ENOENT") throw e; }
  const out = [];
  for (const l of text.split("\n")) { try { const r = JSON.parse(l); if (r) out.push(r); } catch {} }
  return out;
}
const dayRows = () => jsonRows(DAYS).filter((r) => typeof r.day === "string" && Array.isArray(r.gaps)
  && [r.first, r.last].every((t) => typeof t === "string" && t.startsWith(r.day + "T") && Number.isFinite(Date.parse(t)))
  && r.first <= r.last);

function addPass() {
  const tmp = DAYS + ".tmp-" + process.pid;
  try {
    const ts = dayNow(), day = ts.slice(0, 10);
    const previous = dayRows(), cutoff = dayBefore(day, KEEP_DAYS - 1);
    const rows = previous.filter((r) => r.day >= cutoff);
    const pruned = rows.length < previous.length;
    let r = rows.find((x) => x.day === day);
    if (!r) rows.push(r = { v: 1, ts, host: require("os").hostname(), source: "config-audit", kind: "watch-day", day,
      first: ts, last: ts, runs: 0, failed: 0, alerts: 0, rereads: 0, gaps: [] });
    if (pruned) r.pruned = true;
    if (Date.parse(ts) - Date.parse(r.last) > GAP_MS) r.gaps.push([r.last, ts]);
    if (ts > r.last) r.last = ts;
    r.ts = ts;
    r.runs += 1;
    r.failed += pass.failed ? 1 : 0;
    r.alerts += pass.alerts;
    r.rereads += pass.rereads;
    writeFile600(tmp, rows.map((x) => JSON.stringify(x) + "\n").join(""));
    fs.renameSync(tmp, DAYS);
  } catch (e) {
    try { fs.unlinkSync(tmp); } catch {}
    throw e;
  }
}

function recordPass() {
  import(require("url").pathToFileURL(E.CA_DIRLOCK)).then((lib) => {
    mkdir(STATE);
    lib.withDirLock(DAYS + ".lock", { waitMs: 5000, crashAfterS: 1 }, addPass);
  }).catch((e) => console.error("config-audit: WARN: the day record was not written: " + (e && e.code ? e.code : "error")));
}

function week() {
  const rows = dayRows(), gaps = [], clock = (t) => t.slice(11);
  const at = dayNow(), today = at.slice(0, 10), from = dayBefore(today, 6) + "T00:00:00Z";
  const gap = (a, b) => { if (a && Date.parse(b) - Date.parse(a) > GAP_MS) gaps.push([a, b]); };
  say(`watch passes, last seven days (UTC), up to ${at}`);
  let prev = rows.some((r) => r.last < from || (r.pruned === true && r.last <= at)) ? from : null;
  for (let i = 6; i >= 0; i--) {
    const day = dayBefore(today, i), r = rows.find((x) => x.day === day && x.last <= at);
    if (!r) { say(`${day}  ${prev ? "no passes" : "no history"}`); continue; }
    say(`${day}  first ${clock(r.first)}  last ${clock(r.last)}  runs ${r.runs}  failed ${r.failed}  alerts ${r.alerts}  rereads ${r.rereads}`);
    gap(prev, r.first);
    for (const pair of r.gaps) {
      if (Array.isArray(pair) && pair.length === 2
          && pair.every((t) => typeof t === "string" && t >= r.first && t <= r.last)) {
        gap(pair[0], pair[1]);
      }
    }
    prev = r.last;
  }
  gap(prev, at);
  say(`gaps over ten minutes: ${gaps.length}`);
  for (const [a, b] of gaps) {
    const seconds = (Date.parse(b) - Date.parse(a)) / 1000;
    say(`gap ${a} to ${b} (${Math.floor(seconds / 60)} min${seconds % 60 ? " " + seconds % 60 + " s" : ""})`);
  }
  const alerts = jsonRows(path.join(STATE, "alerts.jsonl")).filter((a) => a.ts >= from && a.ts <= at && Array.isArray(a.problems));
  const groups = new Map();
  for (const a of alerts) {
    const keys = new Set(a.problems.flatMap((p) => p.lost));
    const title = keys.size === 1 && a.problems.every((p) => p.kind === "lost keys")
      ? "alerts naming only " + [...keys][0] : "other alerts";
    if (!groups.has(title)) groups.set(title, []);
    groups.get(title).push(a);
  }
  for (const [title, list] of groups) {
    say(`${title}: ${list.length}`);
    for (const a of list) say(`  ${a.ts}  ${a.problems.map(describe).join("; ")}`);
  }
}

// A healthy read is a restore point. The watcher backs up the config files
// through pre() (not .env), so a deletion of any cause leaves a copy of the last
// healthy values; an unchanged digest writes nothing. It runs only on the healthy
// path, so a deleted or key-losing file never replaces a good copy, and it skips
// a set with no member present. A failure prints a WARN row; _ca_watch turns it
// into stderr text and a non-zero exit after the alerts are sent.
function keepHealthy() {
  try {
    if (!Object.entries(SET).some(([n, p]) => p && n !== ".env" && read(p) !== null)) return;
    pre(SET["config.json"], "watch");
    prune();
  } catch (e) { pass.failed = true; console.log("WARN\tno healthy backup was kept: " + (e && e.code ? e.code : "error")); }
}

function snapshot() {
  const snap = {};
  for (const [n, p] of Object.entries(SET)) {
    if (!p) continue;
    const b = read(p);
    const k = keys(n, b);
    snap[n] = { path: p, present: b !== null, size: b === null ? 0 : b.length, sha256: sha(b), keys: k === null ? null : [...k.keys()].sort(),
      digests: k === null ? null : Object.fromEntries([...k.entries()].sort((x, y) => (x[0] < y[0] ? -1 : 1))) };
    if (n === ".env" && isCache(p)) snap[n].cache = true;
  }
  return snap;
}
const WATCH = path.join(STATE, "watch.json");
// The known set beside a loss alert that is still on its way; the shell makes it watch.json when the alert has arrived.
const WATCH_NEXT = path.join(STATE, "watch.next.json");
const loadWatch = () => { try { return JSON.parse(fs.readFileSync(WATCH, "utf8")); } catch { return null; } };
function saveWatch(snap, to = WATCH) {
  mkdir(STATE);
  const tmp = to + ".tmp-" + process.pid;
  fs.writeFileSync(tmp, JSON.stringify(snap, null, 1) + "\n", { mode: 0o600 });
  fs.renameSync(tmp, to);
}

function post(id, target, action, script, pid, how) {
  if (!inScope(target)) return;
  const name = nameOf(target) || "extra/" + path.basename(target);
  const backup = ID.test(id || "") ? path.join(BACK, id) : null;
  const before = backup ? read(path.join(backup, name)) : null;
  const after = read(target);
  const d = diff(keys(name, before), keys(name, after));
  appendRow(path.join(STATE, "audit.jsonl"), Object.assign({
    ts: now(), pid: Number(pid) || null, session: E.CLAUDE_SESSION_ID || E.CLAUDE_CODE_SESSION_ID || "", script,
    file: real(target), action, before_sha256: sha(before), after_sha256: sha(after),
  }, d, { backup: backup ? id : null }));
  prune();
  // An audited write is the new baseline for its file.
  if (nameOf(target)) {
    const w = loadWatch();
    if (w) { w[name] = snapshot()[name]; saveWatch(w); }
  }
  if (how !== "done") stateWrite(target, before, after, { id, action, script, pid, late: true });
}

// What is wrong with the live set against the snapshot.
function problems(snap, live) {
  const out = [];
  for (const [n, was] of Object.entries(snap)) {
    const is = live[n];
    if (n === ".env" && cacheGone(was) && !sameEnv(is, was)) { out.push({ file: n, path: was.path, kind: "deleted", lost: was.keys || [] }); continue; }
    if (n === ".env" && was.present && !sameEnv(is, was)) {
      out.push({ file: n, path: is ? is.path : "-", kind: "unknown", why: is && is.present ? "not the recorded file" : "no file found", lost: [] });
      continue;
    }
    if (!is || !was.present) continue;
    if (!is.present) { out.push({ file: n, path: was.path, kind: "deleted", lost: was.keys || [] }); continue; }
    if ((is.size === 0 && was.size > 0) || (was.keys !== null && is.keys === null)) { out.push({ file: n, path: was.path, kind: "truncated", lost: was.keys || [] }); continue; }
    let lost = (was.keys || []).filter((k) => !(is.keys || []).includes(k));
    const fresh = (is.keys || []).filter((k) => !(was.keys || []).includes(k)), taken = new Set(), renames = [];
    for (const k of lost) {
      const d = was.digests && was.digests[k];
      const to = d && is.digests ? fresh.find((f) => !taken.has(f) && is.digests[f] === d) : null;
      if (to) { taken.add(to); renames.push([k, to]); }
    }
    lost = lost.filter((k) => !renames.some((r) => r[0] === k));
    if (lost.length) out.push({ file: n, path: was.path, kind: "lost keys", lost, renames });
    else if (renames.length) out.push({ file: n, path: was.path, kind: "renamed", lost: [], renames });
  }
  return out;
}
const isLoss = (p) => p.kind !== "renamed" && p.kind !== "unknown";
const keepEnv = (live, snap) => {
  const S = snap[".env"];
  return !S || !S.present || sameEnv(live[".env"], S) ? live : Object.assign({}, live, { ".env": S });
};
// The known set beside a loss: every other change counts as known, the lost keys stay owed.
function knownBeside(live, snap, ps) {
  const out = { ...keepEnv(live, snap) };
  for (const p of ps) {
    const was = snap[p.file], is = live[p.file];
    if (p.kind !== "lost keys") { out[p.file] = was; continue; }
    const from = p.renames.map((r) => r[0]), to = p.renames.map((r) => r[1]), owed = [...p.lost, ...from];
    const digests = { ...is.digests };
    for (const k of to) delete digests[k];
    for (const k of owed) if (was.digests && k in was.digests) digests[k] = was.digests[k];
    // in the order snapshot() has, or the next pass pairs equal values another way and finds a new loss
    out[p.file] = { ...is, keys: [...is.keys.filter((k) => !to.includes(k)), ...owed].sort(), digests };
  }
  return out;
}
const renamed = (p) => p.renames.map((r) => r[0] + " to " + r[1]).join(", ");
// The newest backup whose copy of the file is present and holds every lost key.
function goodBackup(p) {
  for (const x of manifests()) {
    const b = read(path.join(x.dir, p.file));
    const k = keys(p.file, b);
    if (b !== null && k !== null && b.length && p.lost.every((key) => k.has(key))) return x.id;
  }
  return null;
}
const describe = (p) => `${p.path} ${p.kind}` + (p.lost.length ? `: ${p.lost.slice(0, 20).join(", ")}${p.lost.length > 20 ? ` (+${p.lost.length - 20} more)` : ""}` : "")
  + (p.renames && p.renames.length ? ` (renamed: ${renamed(p)})` : "");

function list() {
  const live = snapshot();
  const rows = [];
  for (const x of manifests().slice(0, 10)) {
    const parts = [];
    for (const n of Object.keys(SET)) {
      if (!x.files || !x.files[n]) continue;
      const L = live[n] || { present: false, keys: null, path: "" };
      if (!x.files[n].sha256) { if (L.present) parts.push(`${n} absent`); continue; }
      const b = read(path.join(x.dir, n)) || Buffer.alloc(0);
      const k = keys(n, b);
      if (k === null) { parts.push(`${n} unparseable`); continue; }
      const was = [...k.keys()], is = L.keys || [];
      if (!L.present) { parts.push(`${n} back (${was.length} keys)`); continue; }
      const back = was.filter((key) => !is.includes(key)), drop = is.filter((key) => !was.includes(key));
      if (back.length || drop.length) parts.push(n + (back.length ? ` +${back.join(",")}` : "") + (drop.length ? ` -${drop.join(",")}` : ""));
      else if (!b.equals(read(L.path) || Buffer.alloc(0))) parts.push(`${n} values differ`);
    }
    rows.push(`${x.id} ${x.ts} ${x.script || "-"} :: ${parts.length ? parts.join("; ") : "same as live"}`);
  }
  console.log(rows.length ? rows.map(clean).join("\n") : "no config backups");
}

// What check adds to the loss rows: BACKUP <id> <age> for the newest backup that holds a file, and
// NOBACKUP <file> <path> for each present set file that no backup holds.
function backupRows() {
  const ms = manifests(), live = snapshot(), rows = [];
  const holds = (x, n) => x.files && x.files[n] && x.files[n].sha256;
  const newest = ms.find((x) => Object.keys(x.files || {}).some((n) => holds(x, n)));
  if (newest) {
    const s = Math.max(0, Math.round((Date.now() - (newest.ms || 0)) / 1000));
    rows.push(`BACKUP\t${newest.id}\t` + (s < 60 ? s + "s" : s < 3600 ? Math.floor(s / 60) + "m" : s < 86400 ? Math.floor(s / 3600) + "h" : Math.floor(s / 86400) + "d"));
  }
  // .env is covered only by audited backups (the watcher leaves it out), so it is not warned on.
  for (const [n, L] of Object.entries(live)) {
    if (n !== ".env" && L.present && !ms.some((x) => holds(x, n))) rows.push(`NOBACKUP\t${n}\t${L.path}`);
  }
  return rows;
}

function keyOf(line) {
  const l = line.replace(/\r$/, "");
  if (/^\s*#/.test(l)) return "";
  const i = l.indexOf("=");
  return i < 1 ? "" : l.slice(0, i).trim().replace(/^export\s+/, "");
}
const isObject = (v) => Boolean(v && typeof v === "object" && !Array.isArray(v));
const parseObject = (buf) => { try { const d = JSON.parse(buf.toString("utf8")); return isObject(d) ? d : null; } catch { return null; } };
function jsonPaths(o, name, segs = [], out = []) {
  for (const k of Object.keys(o)) {
    if (k === "__proto__") continue;
    const s = segs.concat(k);
    if (s.join(".") === name) out.push(s);
    if (isObject(o[k])) jsonPaths(o[k], name, s, out);
  }
  return out;
}
const hasKey = (n, buf, key) => {
  if (!n.endsWith(".json")) { const k = keys(n, buf); return k.has(key); }
  const d = parseObject(buf);
  return Boolean(d && jsonPaths(d, key).length);
};
function withKey(n, live, copy, key) {
  if (!n.endsWith(".json")) {
    const mine = copy.toString("latin1").split("\n").filter((l) => keyOf(l) === key);
    const lines = (live === null ? "" : live.toString("latin1")).split("\n");
    const at = lines.findIndex((l) => keyOf(l) === key);
    const kept = lines.filter((l) => keyOf(l) !== key);
    kept.splice(at >= 0 ? at : kept[kept.length - 1] === "" ? kept.length - 1 : kept.length, 0, ...mine);
    return Buffer.from(kept.join("\n"), "latin1");
  }
  const doc = live === null || !live.length ? {} : parseObject(live);
  if (!doc) return null;
  const from = parseObject(copy), segs = jsonPaths(from, key)[0], last = segs[segs.length - 1];
  const value = segs.reduce((o, s) => o[s], from);
  let to = doc;
  for (const s of segs.slice(0, -1)) {
    if (!Object.prototype.hasOwnProperty.call(to, s) || !isObject(to[s])) to[s] = {};
    to = to[s];
  }
  if (live !== null && Object.prototype.hasOwnProperty.call(to, last) && JSON.stringify(to[last]) === JSON.stringify(value)) return live;
  to[last] = value;
  return Buffer.from(JSON.stringify(doc, null, 2) + "\n");
}

const inexact = (v) => typeof v === "number" ? !Number.isFinite(v) || Object.is(v, -0) || (Number.isInteger(v) && !Number.isSafeInteger(v))
  : Boolean(v && typeof v === "object" && Object.values(v).some(inexact));

function restore(id, key, file, yes, undo, script, pid) {
  const x = manifests().find((m) => m.id === id);
  const stop = (line) => { say(line); process.exit(1); };
  if (!ID.test(id) || !x) stop(`result=no-backup id=${id}`);
  if (x.env_left_out) console.error(require(E.CA_SCOPE).note(x.env_left_out));
  // Every member is checked before the first file is written.
  let todo = [];
  for (const [n, p] of Object.entries(SET)) {
    if (file && n !== file) continue;
    if (!p || !x.files || !x.files[n] || !x.files[n].sha256) continue;
    const b = read(path.join(x.dir, n));
    if (b === null || sha(b) !== x.files[n].sha256) stop(`result=corrupt id=${id} file=${n}`);
    todo.push([n, p, b]);
  }
  if (file && !todo.length) stop(`result=no-file id=${id} file=${file}`);
  if (key) {
    todo = todo.filter(([n, , b]) => hasKey(n, b, key));
    if (!todo.length) stop(`result=no-key id=${id} key=${key}`);
    if (todo.length > 1) stop(`result=ambiguous-key id=${id} key=${key} files=${todo.map((t) => t[0]).join(",")} (nothing was written; pass --file)`);
    const [n, p, b] = todo[0];
    if (n.endsWith(".json") && jsonPaths(parseObject(b), key).length > 1) stop(`result=ambiguous-key id=${id} key=${key} files=${n} (nothing was written; the name matches two places; pass --file alone)`);
    const current = read(p);
    if (n.endsWith(".json") && [b, current].some((buf) => buf !== null && inexact(parseObject(buf))))
      stop(`result=inexact-number id=${id} file=${n} (rewriting it for one key would round a large number; nothing was written; pass --file alone)`);
    const merged = withKey(n, current, b, key);
    if (merged === null) stop(`result=unparseable id=${id} file=${n} (the live file cannot be parsed, so one key cannot be put into it; nothing was written)`);
    todo = [[n, p, merged, current]];
  }
  let drops = false;
  todo = todo.map(([n, p, b, live]) => [n, p, b, live === undefined ? read(p) : live]).filter(([, , b, live]) => live === null || !live.equals(b));
  const envPath = todo.filter(([n]) => n === ".env").map(([, p]) => p)[0];
  if (envPath && require(E.CA_SCOPE).leftOut(envPath, BACK))
    stop(`result=no-undo-backup id=${id} file=.env (the undo backup leaves it out, so its present values would be lost; nothing was written; set HIMMEL_CONFIG_AUDIT_ENV_FILE=${envPath.replace(/[\x00-\x1f\x7f]/g, "?")} to include it, or pass --file for another file)`);
  for (const [n, , b, live] of todo) {
    const was = keys(n, live), d = diff(was, keys(n, b));
    if (was === null && live.length) { drops = true; say(`plan ${n} remove: unknown (the live file cannot be parsed)`); }
    if (d.keys_removed.length) { drops = true; say(`plan ${n} remove: ${d.keys_removed.join(",")}`); }
    if (d.keys_changed.length) say(`plan ${n} change: ${d.keys_changed.join(",")}`);
  }
  if (drops && !yes) stop(`result=refused-removes-keys id=${id} (nothing was written; to remove them run it again with --yes, or from Telegram send the next code followed by the word yes)`);
  const out = [];
  for (const [n, p, b, live] of todo) {
    let real = p;
    try { real = fs.realpathSync(p); } catch { /* absent: write at the path itself */ }
    mkdir(path.dirname(real));
    let mode = 0o600;
    try { mode = fs.statSync(real).mode & 0o777; } catch { /* new file keeps 600 */ }
    const tmp = real + ".config-restore.tmp-" + process.pid;
    writeFile600(tmp, b);
    fs.chmodSync(tmp, mode);
    const w = { id: undo, action: "restore", script, pid }, how = stateWrite(p, live, b, w);
    console.log("event " + how);
    const latest = read(p);
    if (latest === null ? live !== null : live === null || !latest.equals(live)) {
      fs.rmSync(tmp, { force: true });
      if (how === "done" && stateWrite(p, live, b, w, "withdraw") !== "done")
        console.error(`config-audit: the event of this restore could not be taken back, so the next watch may report ${n} as changed; after a look, run config-audit.sh accept`);
      stop(`result=live-changed id=${id} file=${n} (it changed after the plan was made; it is left as it is, run the restore again)`);
    }
    fs.renameSync(tmp, real);
    const d = diff(keys(n, live), keys(n, b));
    out.push(n + (d.keys_added.length ? ` +${d.keys_added.join(",")}` : "") + (d.keys_removed.length ? ` -${d.keys_removed.join(",")}` : ""));
    console.log(`restored ${n} ${p}`);
  }
  say(`result=restored id=${id} ${out.length ? out.join("; ") : "nothing differed"}`);
}

// Drops the lines of the names in <drop> from the .env copy of every backup, then
// rewrites the sha256 of that member and the manifest digest so a restore still
// verifies. <secrets> only decides which remaining lines are named as kept.
// Output: would-scrub|scrubbed <id> per changed backup, kept <id> NAME per
// secret-named line left. Names only.
function scrub(dry, drop, secrets) {
  const dropSet = new Set(drop.split(/\s+/).filter(Boolean)), secSet = new Set(secrets.split(/\s+/).filter(Boolean));
  for (const x of manifests()) {
    const f = x.files && x.files[".env"];
    if (!f || !f.sha256) continue;
    const p = path.join(x.dir, ".env");
    const b = read(p);
    if (b === null) continue;
    const lines = b.toString("latin1").split("\n");
    const kept = lines.filter((l) => !dropSet.has(keyOf(l)));
    if (kept.length !== lines.length) {
      if (dry) console.log("would-scrub " + x.id);
      else {
        const nb = Buffer.from(kept.join("\n"), "latin1");
        f.sha256 = sha(nb);
        x.digest = sha(Buffer.from(JSON.stringify(Object.keys(x.files).map((n) => [n, x.files[n].sha256]))));
        const { id, dir, ...man } = x;
        const tmpEnv = p + ".scrub-" + process.pid, tmpMan = path.join(dir, "manifest.json.scrub-" + process.pid);
        for (const t of [tmpEnv, tmpMan]) fs.rmSync(t, { force: true });
        writeFile600(tmpEnv, nb);
        writeFile600(tmpMan, JSON.stringify(man, null, 1) + "\n");
        fs.renameSync(tmpEnv, p);
        fs.renameSync(tmpMan, path.join(dir, "manifest.json"));
        console.log("scrubbed " + id);
      }
    }
    for (const k of new Set(kept.map(keyOf).filter((k) => secSet.has(k)))) console.log("kept " + x.id + " " + k);
  }
}

let waited = false;
function reread() {
  const ms = /^[0-9]{1,5}$/.test(E.HIMMEL_CONFIG_AUDIT_REREAD_MS || "") ? parseInt(E.HIMMEL_CONFIG_AUDIT_REREAD_MS, 10) : 2000;
  if (ms && !waited) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
  waited = true;
  return snapshot();
}
function rereadAgrees(snap, ps) {
  const sig = (l) => JSON.stringify(l.map((p) => [p.file, p.kind, p.lost]));
  return sig(problems(snap, reread()).filter(isLoss)) === sig(ps);
}

const lossesOf = (snap, live) => (snap ? problems(snap, live).filter(isLoss) : []);
// Read TELEGRAM_OLD_KEYS from himmel-doctor.sh so retired keys stay in one place.
// Losing only these does not make a file seen for the first time an unrecorded change.
const RETIRED_KEYS = (() => {
  const b = E.CA_DOCTOR ? read(E.CA_DOCTOR) : null;
  const m = b && /^TELEGRAM_OLD_KEYS="([^"]+)"$/m.exec(b.toString("utf8"));
  return m ? m[1].split(/\s+/).filter(Boolean) : [];
})();
function observed(snap, live) {
  const losses = lossesOf(snap, live);
  const lost = new Set(losses.filter((p) => p.kind !== "lost keys" || p.lost.some((k) => !RETIRED_KEYS.includes(k))).map((p) => path.resolve(p.path)));
  const rows = Object.entries(live).map(([n, is]) => {
    const file = path.resolve(is.path), was = snap && snap[n] && path.resolve(snap[n].path) === file ? snap[n] : null;
    const d = was && was.digests ? diff(new Map(Object.entries(was.digests)), new Map(Object.entries(is.digests || {}))) : diff();
    const said = oldLosses.filter((p) => p.file === n), names = said.flatMap((p) => p.renames || []);
    const owed = [...said.flatMap((p) => p.lost), ...names.map((r) => r[0])];
    d.keys_removed = d.keys_removed.filter((k) => !owed.includes(k));
    d.keys_added = d.keys_added.filter((k) => !names.some((r) => r[1] === k));
    return Object.assign({ path: file, file: n, sha: is.sha256, seen: was ? was.sha256 : null, loss: lost.has(file) }, eventNames(n, d));
  });
  for (const p of losses) if (!rows.some((r) => r.path === path.resolve(p.path))) rows.push({ path: path.resolve(p.path), file: p.file, sha: null, loss: true });
  return rows;
}
const ALERTED_DRIFT = path.join(STATE, "alerted-drift"), LAST_PASS = path.join(STATE, "last-pass");
const mark = (file, text) => { try { mkdir(STATE); fs.writeFileSync(file, text + "\n", { mode: 0o600 }); } catch { /* the next pass writes it */ } };
const keyNames = (d) => ["added", "removed", "changed"].filter((k) => d[k]).map((k) => ` (${k}: ${d[k].length > 300 ? d[k].slice(0, 300) + "..." : d[k]})`).join("");
const driftText = (d) => d.path + (d.reason === "write-not-applied" ? " was about to be changed by a himmel writer, and that change never arrived"
  : (d.sha ? " changed" : " was removed") + ", and no himmel write of it is on record")
  + keyNames(d);
let lossTold = false, oldLosses = [], beside = null, unsure = false, stateless = false;
const lossNames = new Map(), words = (l) => (l || "").split(" ").filter(Boolean);
function recordDrift(live, snap) {
  const first = observed(snap, live);
  let r = stateDb("compare", { files: first });
  if (r.status === "ok" && r.differ.length) {
    const at = new Map(r.differ.map((d) => [d.path, d.event]));
    const files = observed(snap, reread()).filter((f) => at.has(f.path) && first.some((x) => x.path === f.path && x.sha === f.sha))
      .map((f) => Object.assign(f, { event: at.get(f.path) }));
    unsure = files.length < r.differ.length;
    if (files.length) r = stateDb("drift", { files });
    if (r.passed) unsure = true;
  }
  if (r.status !== "ok") { stateless = noState(r); if (!stateless) console.log("STATE\t" + stateSays(r, "this pass")); return false; }
  if (r.open.length) console.log("OPEN");
  let told = 0;
  try {
    const m = /^drift:([0-9]+)@(.*)$/.exec(fs.readFileSync(ALERTED_DRIFT, "utf8").trim());
    if (m && m[2] === r.db && Number(m[1]) <= r.head) told = Number(m[1]);
  } catch {}
  const fresh = r.open.filter((d) => d.id > told);
  if (!fresh.length) return true;
  const fp = "drift:" + fresh[fresh.length - 1].id + "@" + r.db, covered = new Set(lossTold ? lossesOf(snap, live).map((p) => path.resolve(p.path)) : []);
  // the loss alert stands for a change when it names all of it; an earlier one that is still untold is told by itself
  const inLoss = (d) => {
    const n = lossNames.get(d.path);
    return n ? ["added", "removed", "changed"].every((k) => words(d[k]).every((w) => words(n[k]).includes(w))) : !unsure && d === fresh.filter((x) => x.path === d.path).at(-1);
  };
  const tell = fresh.filter((d) => !covered.has(d.path) || !inLoss(d));
  const textOf = (l) => "⚠️ himmel station config: " + l.map(driftText).join("; ") + ". List: /config backups. Restore: /config restore <id> <code>";
  if (lossTold) {
    const allCovered = [...covered].every((p) => fresh.some((d) => d.path === p));
    console.log((allCovered ? "UNTOLD-ALL" : "UNTOLD") + "\t" + fp + "\t" + clean(textOf(fresh)));
  }
  if (!tell.length) { console.log("COVERED\t" + fp); return true; }
  const text = textOf(tell);
  appendRow(path.join(STATE, "alerts.jsonl"), { ts: now(), drift: tell.map((d) => d.id), text });
  console.log("ALERT\t" + fp + "\t" + clean(text));
  return true;
}
function driftRows() {
  const live = snapshot(), gone = new Map(lossesOf(loadWatch(), live).filter((p) => p.kind === "deleted").map((p) => [path.resolve(p.path), p.file]));
  const absent = new Map(Object.entries(live).filter(([, x]) => !x.present).map(([n, x]) => [path.resolve(x.path), n]));
  const r = stateDb("view", { absent: [...absent.keys()] });
  for (const p of r.missing || []) gone.set(p, absent.get(p));
  let age = NaN;
  try { age = Math.max(0, Math.round((Date.now() - Date.parse(fs.readFileSync(LAST_PASS, "utf8").trim())) / 1000)); } catch {}
  const last = new Map((r.open || []).map((d) => [d.path, d]));
  for (const d of last.values()) {
    if (d.file === ".env" && !d.sha && fs.existsSync(path.dirname(d.path)) && !fs.existsSync(d.path)) gone.set(d.path, d.file);
  }
  return [`DB\t${r.status}`, `PASS\t${Number.isFinite(age) ? age : "-"}`, ...[...gone].map(([p, n]) => `MISSING\t${n}\t${clean(p)}`),
    ...[...last.values()].map((d) => `DRIFT\t${d.id}\t${d.reason}\t${d.ts}\t${d.file}\t${clean(d.path)}`)];
}

function sayRenamed(all) {
  const rn = all.filter((p) => p.kind === "renamed");
  if (rn.length) console.log("INFO\tℹ️ himmel station config: " + clean(rn.map((p) => `${p.path} renamed: ${renamed(p)}`).join("; ")) + " (same values, nothing lost)");
}
// What the same save added and changed in a file that lost a key: the loss alert is the only one for that save.
function besideLoss(p, was, is) {
  if (p.kind !== "lost keys" || !was.digests) return "";
  const d = diff(new Map(Object.entries(was.digests)), new Map(Object.entries(is.digests || {}))), to = p.renames.map((r) => r[1]);
  const more = eventNames(p.file, { ...d, keys_added: d.keys_added.filter((k) => !to.includes(k)), keys_removed: [] });
  const said = eventNames(p.file, { keys_added: to, keys_removed: [...p.lost.slice(0, 20), ...p.renames.map((r) => r[0])], keys_changed: [] });
  // only what the text shows, which cuts a long list
  lossNames.set(path.resolve(p.path), { added: `${said.added || ""} ${(more.added || "").slice(0, 300)}`, removed: said.removed, changed: (more.changed || "").slice(0, 300) });
  return keyNames(more);
}
function watch(readOnly, live = snapshot(), snap = loadWatch()) {
  if (!snap) { if (!readOnly) { saveWatch(live); keepHealthy(); } return []; }
  const all = problems(snap, live), ps = all.filter(isLoss);
  if (readOnly) return all;
  if (!ps.length) {
    saveWatch(keepEnv(live, snap)); keepHealthy(); try { fs.unlinkSync(path.join(STATE, "alerted")); } catch {}
    sayRenamed(all);
    return [];
  }
  for (const p of ps) p.backup = goodBackup(p);
  const text = "⚠️ himmel station config: " + ps.map((p) => describe(p) + besideLoss(p, snap[p.file], live[p.file]) + (p.backup ? ` (newest good backup ${p.backup})` : " (no backup holds them)")).join("; ")
    + ". List: /config backups. Restore: /config restore <id> <code>";
  const fp = sha(Buffer.from(JSON.stringify(ps)));
  let was = null;
  try { was = fs.readFileSync(path.join(STATE, "alerted"), "utf8").trim(); } catch {}
  if (was === fp) { oldLosses = ps; beside = { set: knownBeside(live, snap, ps), all }; return []; }
  pass.rereads = 1;
  if (!rereadAgrees(snap, ps)) return [];
  beside = { set: knownBeside(live, snap, ps), all };
  lossTold = true;
  appendRow(path.join(STATE, "alerts.jsonl"), { ts: now(), problems: ps, text });
  pass.alerts = 1;
  console.log("ALERT\t" + fp + "\t" + clean(text));
  return ps;
}

function lockIdentity(p) {
  let t = path.resolve(p);
  for (let i = 0; i < 40; i++) {
    let next;
    try { next = fs.readlinkSync(t); } catch { break; }
    t = path.resolve(path.dirname(t), next);
  }
  const rest = [];
  for (let dir = t; ; dir = path.dirname(dir)) {
    try { return path.join(fs.realpathSync(dir), ...rest); } catch {}
    if (path.dirname(dir) === dir) return t;
    rest.unshift(path.basename(dir));
  }
}

async function lock(verb, target, pid, timeout) {
  const lib = await import(require("url").pathToFileURL(E.CA_DIRLOCK));
  const dir = path.join(STATE, "locks");
  const id = lockIdentity(target);
  const file = path.join(dir, path.basename(id) + "-" + sha(Buffer.from(id)).slice(0, 12));
  const holder = Number(pid);
  if (!Number.isSafeInteger(holder) || holder <= 0) process.exit(2);
  if (verb === "unlock") {
    let recorded = "";
    try { recorded = fs.readFileSync(file + ".pid", "utf8").trim(); } catch {}
    if (recorded !== String(holder) || !fs.existsSync(file)) process.exit(1);
    fs.unlinkSync(file + ".pid");
    lib.releaseDirLock(file);
    return;
  }
  mkdir(dir);
  try {
    lib.acquireDirLock(file, { waitMs: Number(timeout || 10) * 1000, crashAfterS: 30, holderPid: holder });
  } catch (e) {
    // No lock folder means nobody holds it: the folder above refused the new one.
    if (e.code !== "DIRLOCK" || !fs.existsSync(file)) throw e;
    console.error(`config-audit: ${target} is locked by another writer`);
    process.exit(75);
  }
}

try {
  if (verb === "pre") console.log(pre(argv[0], opt("--script", "")));
  else if (verb === "lock" || verb === "unlock") lock(verb, argv[0], argv[1], argv[2]).catch((e) => {
    console.error(`config-audit: ${verb} failed: ${e && e.code ? e.code : "error"}`);
    process.exit(1);
  });
  else if (verb === "post") post(argv[0], argv[1], argv[2], opt("--script", ""), opt("--pid", ""), opt("--staged", ""));
  else if (verb === "staged") console.log(staged(argv[0], argv[1], argv[2], argv[3], opt("--script", ""), opt("--pid", "")));
  else if (verb === "drift") console.log(driftRows().join("\n"));
  else if (verb === "list") list();
  else if (verb === "restore") restore(argv[0], argv[1], argv[2], argv[3] === "yes", argv[4], opt("--script", ""), opt("--pid", ""));
  else if (verb === "scrub") { const dry = argv[0] === "--dry-run", a = dry ? argv.slice(1) : argv; scrub(dry, a[0] || "", a[1] || ""); }
  else if (verb === "watch") {
    try {
      const live = snapshot(), snap = loadWatch();
      watch(false, live, snap);
      const done = recordDrift(live, snap);
      // beside a loss, a change counts as known when it is on record with its names; without a record every change does, as it does without a loss
      if (beside && !unsure && (done || stateless)) { saveWatch(beside.set, lossTold ? WATCH_NEXT : WATCH); sayRenamed(beside.all); }
      if (done) mark(LAST_PASS, new Date().toISOString());
    } catch (e) { pass.failed = true; throw e; } finally { recordPass(); }
  }
  else if (verb === "week") week();
  else if (verb === "denied") appendRow(path.join(STATE, "audit.jsonl"), {
    ts: now(), pid: Number(opt("--pid", "")) || null, session: E.CLAUDE_SESSION_ID || E.CLAUDE_CODE_SESSION_ID || "",
    script: opt("--script", ""), file: real(argv[0]), action: argv[1], denied: true });
  else if (verb === "accept" && argv[0] === "--file") {
    const p = path.resolve(argv[1]), r = stateDb("accept", { path: p });
    console.log(r.status !== "ok" ? "result=refused: " + stateSays(r, "this accept") : r.acked ? "result=accepted"
      : "result=refused: " + (r.unreadable ? `${clean(p)} cannot be read` : r.missed ? `a himmel write of ${clean(p)} is under way; run it again in a minute` : `no open change of ${clean(p)} is on record`));
    if (!r.acked) process.exit(1);
  }
  else if (verb === "accept") {
    const head = stateDb("view", { absent: [] }).head, live = snapshot(), w = loadWatch(), S = w && w[".env"];
    if (!SET[".env"]) { console.log("result=refused: no .env path resolved; run it from the himmel checkout or set HIMMEL_REPO to it; watch.json is unchanged"); process.exit(1); }
    if (S && S.present && !sameEnv(live[".env"], S) && !cacheGone(S)) {
      const L = SET[".env"];
      if (!fs.existsSync(S.path)) {
        console.log(`result=refused: the .env read here (${L}) is not the recorded one (${S.path}); set HIMMEL_REPO to the checkout that holds the recorded one, or, when that checkout moved, run it once with HIMMEL_CONFIG_AUDIT_ENV_FILE=${S.path} to record that file gone; watch.json is unchanged`);
        process.exit(1);
      }
      if (!argv.includes("--live")) {
        const hint = wasCache(S) ? `set HIMMELCTL_CACHE_DIR=${path.dirname(S.path)} to read the recorded one`
          : isCache(L) ? "the himmelctl cache .env is read first while it exists"
          : "set HIMMEL_REPO to the checkout that holds the recorded one";
        console.log(`result=refused: the .env read here (${L}) is not the recorded one (${S.path}), which still exists; ${hint}, or run config-audit.sh accept --live to record ${L} in its place; watch.json is unchanged`);
        process.exit(1);
      }
    }
    saveWatch(live); keepHealthy(); try { fs.unlinkSync(path.join(STATE, "alerted")); } catch {}
    const files = Object.entries(live).map(([n, x]) => ({ path: path.resolve(x.path), file: n, sha: x.sha256 }));
    if (cacheGone(S) && !sameEnv(live[".env"], S)) files.push({ path: path.resolve(S.path), file: ".env" });
    const r = stateDb("accept", { files, head });
    if (r.status !== "ok") console.error("config-audit: " + stateSays(r, "this accept"));
    if (r.missed || r.unreadable || (r.status !== "ok" && !noState(r))) {
      console.log("result=incomplete: the key names are accepted, but " + (r.unreadable ? `${clean(r.unreadable)} cannot be read` : r.missed ? "a himmel write came in between" : "the change stays open in the state database") + "; run accept again" + (r.missed ? " in a minute" : ""));
      process.exit(1);
    }
    console.log("result=accepted");
    for (const p of r.left || []) say(`still open: ${p}, which this set does not hold; to take it too: config-audit.sh accept --file ${quoted(p)}`);
  }
  else if (verb === "check") {
    const found = watch(true);
    for (const p of found.filter(isLoss)) { p.backup = goodBackup(p); console.log(`LOSS\t${p.file}\t${p.kind}\t${clean(p.lost.join(",")) || "-"}\t${p.backup || "-"}\t${p.path}`); }
    for (const p of found) for (const [from, to] of p.renames || []) console.log(`RENAME\t${p.file}\t${clean(from)}\t${clean(to)}\t${p.path}`);
    for (const p of found.filter((x) => x.kind === "unknown")) console.log(`UNKNOWN\t${p.file}\t${p.why}\t${p.path}`);
    for (const r of backupRows()) console.log(r);
  }
  else process.exit(2);
} catch (e) {
  console.error(`config-audit: ${verb} failed: ${e && e.code ? e.code : "error"} ${e && e.message ? e.message.replace(/\n.*/s, "") : ""}`);
  process.exitCode = 1;
}
'

_ca_node() {
    local dir envf
    dir="$(_himmel_config_dir)"
    envf="$(_ca_env_file)"
    CA_STATE="${HIMMEL_CONFIG_AUDIT_DIR:-$dir/state/config-audit}" CA_ENV="$envf" \
        CA_ENV_CACHE="${HIMMELCTL_CACHE_DIR:-$HOME/.claude/himmel}/.env" \
        CA_CONF="$dir/himmel.conf" CA_LOCAL="$dir/himmel.conf.local" CA_JSON="$dir/config.json" \
        CA_STATION="$dir" CA_STATE_LIB="$_CA_DIR/../state/config-audit-events.mjs" \
        CA_DIRLOCK="$_CA_DIR/dir-lock.mjs" CA_SCOPE="$_CA_DIR/env-copy-scope.cjs" \
        CA_DOCTOR="$_CA_DIR/../himmel-doctor.sh" \
        CA_NAMES="$_CA_DIR/load-dotenv.sh
$_CA_DIR/himmel-secrets
$_CA_DIR/../../.env.example" \
        CA_NOTE_FD="${_CA_NOTE_FD:-2}" node -e "$_CA_JS" "$@"
}

_ca_operator_chat() {
    local access="${TELEGRAM_ACCESS_PATH:-$HOME/.claude/channels/telegram/access.json}"
    [ -r "$access" ] || return 1
    node -e 'const a = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
        const id = (a.allowFrom || []).map(String).find((x) => /^[1-9][0-9]*$/.test(x));
        if (!id) process.exit(1); process.stdout.write(id);' "$access" 2>/dev/null
}

_ca_sender_door() {
    local rc=0
    bash "$_CA_DIR/test-run-guard" check --quiet --tool bun config-audit-alert >/dev/null 2>&1 || rc=$?
    [ "$rc" -ne 77 ]
}

_ca_alert() {
    local text="$1" root ok=1 f chat tmo=""
    if [ -n "${HIMMEL_CONFIG_ALERT_CMD:-}" ]; then
        "$HIMMEL_CONFIG_ALERT_CMD" "$text"
        return
    fi
    if [ "${HIMMEL_TEST_FIXTURE:-}" = "1" ] && [ -z "${BRIDGE_ROOT:-}" ]; then return 1; fi
    root="${BRIDGE_ROOT:-$HOME/.claude/handover/bridge}"
    for f in "$root"/consoles/*.md; do
        [ -f "$f" ] || continue
        CA_FILE="$f" CA_LINE="[config-audit] $text" node -e '
            const fs = require("fs");
            const fd = fs.openSync(process.env.CA_FILE, fs.constants.O_WRONLY | fs.constants.O_APPEND);
            try { fs.appendFileSync(fd, process.env.CA_LINE + "\n"); } finally { fs.closeSync(fd); }' 2>/dev/null && ok=0
    done
    command -v timeout >/dev/null 2>&1 && tmo="timeout -k 5 30"
    if chat="$(_ca_operator_chat)" && command -v bun >/dev/null 2>&1 && _ca_sender_door; then
        # shellcheck disable=SC2086 # $tmo is "" or "timeout ..."
        $tmo bun "$_CA_DIR/../telegram/chief-route.ts" reply --kind config-audit "$chat" "$text" >/dev/null 2>&1 && ok=0
    fi
    return "$ok"
}

_ca_watch() {
    local state rc=0
    state="${HIMMEL_CONFIG_AUDIT_DIR:-$(_himmel_config_dir)/state/config-audit}"
    _ca_node lock "$state/watch" "$$" 2>/dev/null || rc=$?
    if [ "$rc" -eq 75 ]; then
        echo "config-audit: another watch is still running, so this pass is skipped" >&2
        return 0
    fi
    if [ "$rc" -ne 0 ]; then
        echo "config-audit: this pass is skipped, because its lock under $state/locks cannot be made" >&2
        return 1
    fi
    _ca_watch_pass "$state" || rc=$?
    _ca_node unlock "$state/watch" "$$" 2>/dev/null || true
    return "$rc"
}

_ca_watch_pass() {
    local out line fp text state="$1" rc=0 seen_file said="" untold=0 loss_fp="" told=0 still=0
    rm -f "$state/watch.next.json"
    out="$(_ca_node watch)" || return 1
    while IFS= read -r line; do
        case "$line" in
            ALERT*) ;;
            UNTOLD*) [ "$untold" -eq 1 ] || continue ;;
            WARN*) echo "config-audit: WARN: $(printf '%s' "$line" | cut -f2-)" >&2; rc=4; continue ;;
            INFO*) echo "config-audit: $(printf '%s' "$line" | cut -f2-)" >&2; continue ;;
            COVERED*) [ "$untold" -eq 1 ] || printf '%s\n' "$(printf '%s' "$line" | cut -f2)" > "$state/alerted-drift"; continue ;;
            STATE*) said="$(printf '%s' "$line" | cut -f2-)"; continue ;;
            OPEN) still=1; continue ;;
            *) continue ;;
        esac
        fp="$(printf '%s' "$line" | cut -f2)"
        text="$(printf '%s' "$line" | cut -f3-)"
        case "$fp" in
            drift:*)
                seen_file=alerted-drift
                case "$line" in ALERT*) [ "$untold" -eq 0 ] || continue ;; esac
                ;;
            *) seen_file=alerted; loss_fp="$fp" ;;
        esac
        echo "config-audit: $text" >&2
        told=1
        if _ca_alert "$text"; then
            [ -n "${HIMMEL_CONFIG_ALERT_CMD:-}" ] || bash "$_CA_DIR/../luna/cadence-alert.sh" noted config-audit "${text#*himmel station config: }" "$state/alerts.jsonl" >&2
            printf '%s\n' "$fp" > "$state/$seen_file"
            case "$line" in UNTOLD-ALL*) printf '%s\n' "$loss_fp" > "$state/alerted" ;; esac
        else
            untold=1
            echo "config-audit: the alert reached no sink; the next run retries" >&2
        fi
    done <<EOF
$out
EOF
    if [ -f "$state/watch.next.json" ] && [ -n "$loss_fp" ] && [ "$(cat "$state/alerted" 2>/dev/null)" = "$loss_fp" ] \
        && [ ! "$state/watch.json" -nt "$state/watch.next.json" ]; then
        mv -f "$state/watch.next.json" "$state/watch.json"
    fi
    rm -f "$state/watch.next.json"
    [ -z "$said" ] || echo "config-audit: $said" >&2
    [ "$told$still" != 00 ] || [ -n "$said" ] || [ -e "$state/alerted" ] || [ -n "${HIMMEL_CONFIG_ALERT_CMD:-}" ] || bash "$_CA_DIR/../luna/cadence-alert.sh" clear config-audit >&2
    return "$rc"
}

_ca_map_forward() {
    local envf conf pol key pv moved="" clash="" pclash="" punread="" wins=""
    envf="$(_ca_env_file)"
    conf="$(_himmel_config_dir)/himmel.conf"
    pol="$(_himmel_policy_dir)/config.json" || pol=""
    [ -f "$envf" ] || return 0
    # shellcheck disable=SC2013 # the sed prints identifiers, one name per word
    for key in $(sed -n 's/^[[:space:]]*\(export[[:space:]]\{1,\}\)\{0,1\}\([A-Za-z_][A-Za-z0-9_]*\)[[:space:]]*=.*/\2/p' "$envf"); do
        case "$(_himmel_key_class "$key")" in config|policy) moved="$moved $key" ;; *) continue ;; esac
        grep -q "^[[:space:]]*\(export[[:space:]]\{1,\}\)\{0,1\}${key}[[:space:]]*=" "$conf" 2>/dev/null && clash="$clash $key"
        if [ "$(_himmel_key_class "$key")" = policy ] && [ -f "$pol" ]; then
            if ! pv="$(_himmel_policy_json "$pol" "$key")"; then punread=1
            elif [ -n "$pv" ]; then pclash="$pclash $key"; fi
        fi
    done
    [ -z "$clash" ] || wins="himmel.conf still sets ${clash# }"
    [ -z "$pclash" ] || wins="${wins:+$wins and the live }config.json still sets ${pclash# }"
    [ -n "$moved" ] || return 0
    echo "restore: the restored .env predates the split (${moved# }); mapping forward through migrate-env.sh"
    if bash "$_CA_DIR/../setup/migrate-env.sh" --env "$envf" </dev/null >/dev/null 2>&1; then
        echo "restore: migrate-env.sh moved them"
    elif [ -n "$punread" ]; then
        echo "restore: migrate-env.sh left them in .env, and the live config.json cannot be read, so load_policy fails closed on it; the operator repairs it at a prompt"
    elif [ -n "$wins" ]; then
        echo "restore: migrate-env.sh left them in .env, and the live $wins, which wins over .env; the operator resolves each at a prompt"
    else
        echo "restore: migrate-env.sh left them in .env (they still work, with a DEPRECATED notice); the operator runs it at a prompt"
    fi
}

_ca_restore() {
    local id="$1" script="$2" key="$3" file="$4" yes="$5" out rc n f bid how=""
    case "$id" in [0-9]*T[0-9]*Z-*) ;; *) echo "result=no-backup id=$id"; return 1 ;; esac
    bid="$(_ca_node pre "$(_himmel_config_dir)/config.json" --script "$script")" \
        || { echo "result=no-undo-backup id=$id (the live set could not be backed up; nothing was written)"; return 1; }
    out="$(_ca_node restore "$id" "$key" "$file" "$yes" "$bid" --script "$script" --pid "$$")"; rc=$?
    printf '%s\n' "$out" | grep -v -e '^restored ' -e '^event '
    while IFS= read -r n; do
        case "$n" in "event "*) how="${n#event }"; continue ;; "restored "*) ;; *) continue ;; esac
        f="${n#restored * }"
        _ca_node post "$bid" "$f" restore --script "$script" --pid "$$" --staged "$how" || echo "config-audit: WARN: no audit row for $f" >&2
        case "$n" in "restored .env "*)
            if [ -z "$key$file" ]; then _ca_map_forward
            else echo "restore: migrate-env.sh was not run, because it writes other files and keys; a behaviour or gate key put back into .env stays there"
            fi ;;
        esac
    done <<EOF
$out
EOF
    [ "$rc" -eq 0 ]
}

config_audit_main() {
    local verb="${1:-}" script="" pid="$PPID" staged="" a
    [ -n "$verb" ] || _ca_usage
    shift
    command -v node >/dev/null 2>&1 || { echo "config-audit: node is not on PATH" >&2; return 1; }
    local -a rest=()
    while [ "$#" -gt 0 ]; do
        a="$1"; shift
        case "$a" in
            --script) script="${1:-}"; shift ;;
            --pid) pid="${1:-}"; shift ;;
            --staged) staged="${1:-}"; shift ;;
            *) rest+=("$a") ;;
        esac
    done
    set -- ${rest[@]+"${rest[@]}"}
    case "$verb" in
        pre) [ "$#" -eq 1 ] || _ca_usage; _ca_node pre "$1" --script "$script" ;;
        post) [ "$#" -eq 3 ] || _ca_usage; _ca_node post "$1" "$2" "$3" --script "$script" --pid "$pid" --staged "$staged" ;;
        staged) [ "$#" -eq 4 ] || _ca_usage; _ca_node staged "$1" "$2" "$3" "$4" --script "$script" --pid "$pid" ;;
        drift) [ "$#" -eq 0 ] || _ca_usage; _ca_node drift ;;
        list) _ca_node list ;;
        lock) { [ "$#" -eq 1 ] || { [ "$#" -eq 3 ] && [ "$2" = --timeout ]; }; } || _ca_usage
            _ca_node lock "$1" "$pid" "${3:-}" ;;
        unlock) [ "$#" -eq 1 ] || _ca_usage; _ca_node unlock "$1" "$pid" ;;
        scrub) _ca_node scrub "$@" ;;
        restore)
            local rid="" rkey="" rfile="" ryes=""
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    --key) [ -z "$rkey" ] && [ -n "${2:-}" ] || _ca_usage; rkey="$2"; shift ;;
                    --file) [ -z "$rfile" ] && [ -n "${2:-}" ] || _ca_usage; rfile="$2"; shift ;;
                    --yes) ryes=yes ;;
                    -*) _ca_usage ;;
                    *) [ -z "$rid" ] || _ca_usage; rid="$1" ;;
                esac
                shift
            done
            [ -n "$rid" ] || _ca_usage
            _ca_restore "$rid" "${script:-config-audit restore}" "$rkey" "$rfile" "$ryes" ;;
        watch) _ca_watch ;;
        week) [ "$#" -eq 0 ] || _ca_usage; _ca_node week ;;
        accept) [ "$#" -eq 0 ] || [ "$*" = --live ] || { [ "$#" -eq 2 ] && [ "$1" = --file ] && [ -n "$2" ]; } || _ca_usage; _ca_node accept "$@" ;;
        denied) [ "$#" -eq 2 ] || _ca_usage; _ca_node denied "$1" "$2" --script "$script" --pid "$pid" ;;
        check) local out; out="$(_ca_node check)" || return 1; [ -z "$out" ] && return 0; printf '%s\n' "$out"
            case "$out" in LOSS*|*"
LOSS"*) return 3 ;; esac
            return 0 ;;
        *) _ca_usage ;;
    esac
}

config_audit_pre() { if true 3>&2; then _CA_NOTE_FD=3 config_audit_main pre "$1" --script "$2" 3>&2 2>/dev/null; else config_audit_main pre "$1" --script "$2" 2>/dev/null; fi || { echo "config-audit: WARN: no backup before writing $1" >&2; return 0; }; }
config_audit_post() { config_audit_main post "$1" "$2" "$3" --script "$4" --pid "$$" || echo "config-audit: WARN: no audit row for $2" >&2; return 0; }
config_audit_scrub() { config_audit_main scrub "$@"; }

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    set -uo pipefail
    config_audit_main "$@"
fi
