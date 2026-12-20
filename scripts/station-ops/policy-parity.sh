#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$ROOT/scripts/lib/himmel-tmp.sh"
PROBE_OUT=""
trap '[ -z "$PROBE_OUT" ] || rm -f "$PROBE_OUT" "$PROBE_OUT.timeout"' EXIT

die() { printf '%s\n' "$1" >&2; exit 2; }

probe_t3() {
    local pid wd rc=0
    command -v t3 >/dev/null 2>&1 || die "t3 environment list failed: t3 not on PATH"
    local tdir="${TMPDIR:-}"
    if [ -z "$tdir" ]; then
        { tdir="$(himmel_tmp_root)" && (umask 077 && mkdir -p "$tdir"); } || die "t3 environment list failed: no temp dir"
    fi
    PROBE_OUT="$(mktemp "$tdir/t3-probe.XXXXXX")" || die "t3 environment list failed: exit 1"
    set -m
    t3 environment list --json > "$PROBE_OUT" 2>/dev/null < /dev/null &
    pid=$!
    ( sleep 10; : > "$PROBE_OUT.timeout"; kill -TERM -- "-$pid"; sleep 1; kill -KILL -- "-$pid" ) > /dev/null 2>&1 &  # kill-after-ok: the spec fixes TERM at 10s and KILL at 11s, with no timeout binary
    wd=$!
    set +m
    wait "$pid" 2>/dev/null || rc=$?
    while kill -0 -- "-$pid" 2>/dev/null; do sleep 0.1; done
    kill -KILL -- "-$wd" 2>/dev/null
    wait "$wd" 2>/dev/null
    [ ! -e "$PROBE_OUT.timeout" ] || die "t3 environment list failed: timed out after 10s"
    [ "$rc" -eq 0 ] || die "t3 environment list failed: exit $rc"
}

cmd="${1:-}"
case "$cmd" in
    emit|t3-links|t3-reduce|t3-publish|t3-compare|compare) shift ;;
    *) die "usage: policy-parity.sh emit [--repo <dir>] | compare [--repo <dir>|--local <emit.json>] <peer|-> | t3-links | t3-reduce --station <slug> | t3-publish <peer-policy> <local-envelope> <peer-envelope> | t3-compare [--local <emit.json>] [--apply-plan --reference <station>] [<generation>|-]" ;;
esac

need_probe=0
case "$cmd" in
    t3-links) need_probe=1 ;;
    emit|compare)
        case " $* " in
            *" --local "*) ;;
            *)
                state="$(node -e 'process.stdout.write(require(process.argv[1]).t3Binding().state)' "$HERE/../lib/station-id.cjs" 2>/dev/null)" || state=""
                [ "$state" = "" ] || [ "$state" = absent ] || need_probe=1 ;;
        esac ;;
esac
[ "$need_probe" -eq 0 ] || probe_t3

JS=""
IFS= read -r -d '' JS <<'JS' || true
const fs = require("node:fs"), os = require("node:os"), path = require("node:path"), crypto = require("node:crypto"), cp = require("node:child_process");
const [lib, root, cmd, ...args] = process.argv.slice(1);
const station = require(path.join(lib, "station-id.cjs"));
const { policyConfigPath } = require(path.join(lib, "policy-home.cjs"));
const die = (m) => { process.stderr.write(m + "\n"); process.exit(2); };
const fixture = process.env.HIMMEL_TEST_FIXTURE === "1";
const now = fixture && process.env.PARITY_NOW ? Number(process.env.PARITY_NOW) : Math.floor(Date.now() / 1000);
const iso = (s) => new Date(s * 1000).toISOString().replace(/\.\d+Z$/, "Z");
const stateDir = () => (fixture && process.env.PS_STATE_DIR) || path.join(process.env.HOME || os.homedir(), ".himmel", "state");
const t3Home = () => process.env.T3CODE_HOME || path.join(process.env.HOME || os.homedir(), ".t3");
const sha = (s) => crypto.createHash("sha256").update(s).digest("hex");
const isObj = (o) => o !== null && typeof o === "object" && !Array.isArray(o);
const sortKeys = (o) => Array.isArray(o) ? o.map(sortKeys) : isObj(o) ? Object.fromEntries(Object.keys(o).sort().map((k) => [k, sortKeys(o[k])])) : o;
const same = (a, b) => JSON.stringify(sortKeys(a)) === JSON.stringify(sortKeys(b));
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const TS = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/;
const epoch = (s) => Math.floor(Date.parse(s.replace(/\.\d+Z$/, "Z")) / 1000);
const guard = (fn) => { try { return fn(); } catch (err) { return die(err.message); } };

function links() {
  let list;
  try { list = JSON.parse(fs.readFileSync(process.env.PROBE_OUT, "utf8")); } catch { list = null; }
  if (!Array.isArray(list) || !list.every((e) => isObj(e) && typeof e.environmentId === "string")) die("t3 environment list failed: output is not a JSON array");
  return list.map((e) => {
    const x = e.expiresAt ?? null;
    if (x !== null && !(typeof x === "string" && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$/.test(x) && !Number.isNaN(Date.parse(x)))) die("t3 environment list failed: unexpected expiresAt on " + e.environmentId.slice(0, 8));
    if (!["reachable", "unreachable", "expired"].includes(e.status)) die("t3 environment list failed: output is not a JSON array");
    return { environment_id: e.environmentId, status: e.status, expires_at: x };
  }).sort((a, b) => (a.environment_id < b.environment_id ? -1 : 1));
}

function policy() {
  const file = policyConfigPath();
  let cfg;
  try { cfg = JSON.parse(fs.readFileSync(file, "utf8")); } catch (err) {
    if (err.code === "ENOENT") return {};
    die("local config unreadable: " + file);
  }
  const p = isObj(cfg) && isObj(cfg.policy) ? cfg.policy : {};
  return Object.fromEntries(Object.keys(p).sort().map((k) => [k, typeof p[k] === "string" ? p[k] : JSON.stringify(p[k])]));
}

const repoRoot = (repo) => {
  const r = cp.spawnSync("git", ["-C", repo, "rev-parse", "--path-format=absolute", "--git-common-dir"], { encoding: "utf8" });
  if (r.status !== 0) die("project.conf unreadable: " + repo + " is not a git checkout");
  return path.dirname(r.stdout.trim());
};
function projectConf(repo) {
  const file = path.join(repoRoot(repo), ".himmel", "project.conf");
  try { return sha(fs.readFileSync(file)); } catch (err) {
    if (err.code === "ENOENT") return "absent";
    return die("project.conf unreadable: " + file);
  }
}

function emit(repo) {
  const binding = guard(() => station.t3Binding());
  let t3 = null;
  if (binding.state !== "absent") {
    const file = path.join(t3Home(), "userdata", "settings.json");
    let providers = [];
    try {
      const s = JSON.parse(fs.readFileSync(file, "utf8"));
      providers = Object.keys(s.providerInstances || {}).sort();
    } catch (err) {
      if (err.code !== "ENOENT") die("T3 settings unreadable: " + file);
    }
    t3 = { environment_id: binding.actual, binding: binding.state, configured_id8: binding.state === "mismatch" ? binding.configured.slice(0, 8) : null, links: links(), provider_instances: providers };
  }
  return { v: 2, station_id: guard(() => station.stationId()), read_at: iso(now), policy: policy(), project_conf: projectConf(repo), t3 };
}

const out = [];
const line = (verb, item, text) => verb.padEnd(12) + " " + item + "  " + text;
const unique = (a) => [...new Set(a)];

function report(label, drift, info, extra, hints, n, a, b) {
  drift.sort((x, y) => (x[0] < y[0] ? -1 : x[0] > y[0] ? 1 : 0));
  const failed = unique(drift.map((d) => d[0])).length;
  const summary = failed ? `${label}: ${failed} of ${n} items differ between ${a} and ${b}` : `${label}: OK, ${n} items match on ${a} and ${b}`;
  process.stdout.write([...drift.map((d) => d[1]), ...info, ...extra, ...unique(hints), summary].join("\n") + "\n");
  process.exitCode = failed ? 1 : 0;
}

function readInput(source, missing) {
  let text;
  if (source === "-") { try { text = fs.readFileSync(0, "utf8"); } catch { text = ""; } }
  else { try { text = fs.readFileSync(source, "utf8"); } catch { die(missing + source); } }
  return text;
}

function compare(local, peer, repo) {
  const a = local.station_id, b = peer.station_id;
  const drift = [], info = [], hints = [];
  const add = (verb, item, text) => drift.push([item, line(verb, item, text)]);
  const keys = unique([...Object.keys(local.policy), ...Object.keys(peer.policy)]).sort();
  for (const k of keys) {
    const has = (o) => Object.prototype.hasOwnProperty.call(o, k);
    if (!has(local.policy)) add("MISSING", k, "absent on " + a);
    else if (!has(peer.policy)) add("MISSING", k, "absent on " + b);
    else if (local.policy[k] !== peer.policy[k]) add("DIFFERS", k, `${a} and ${b} hold different values`);
    else continue;
    hints.push(`see a value with: jq .policy.${k} ~/.himmel/config.json on each station`);
  }
  if (local.project_conf !== peer.project_conf) {
    if (local.project_conf === "absent") add("MISSING", "project.conf", "absent on " + a);
    else if (peer.project_conf === "absent") add("MISSING", "project.conf", "absent on " + b);
    else add("DIFFERS", "project.conf", `${a} and ${b} hold different values`);
    hints.push(`compare the file with: sha256sum ${repoRoot(repo)}/.himmel/project.conf on each station`);
  }
  let n = keys.length + 1;
  const A = local.t3, B = peer.t3;
  if (A && B) {
    n += 3;
    for (const [name, t] of [[a, A], [b, B]]) {
      if (t.binding === "mismatch") { add("MISMATCH", "t3.binding", `${name}: config ${t.configured_id8}, T3 ${t.environment_id.slice(0, 8)}`); hints.push(station.BIND_HINT(name)); }
      if (t.binding === "unbound") { info.push(line("INFO", "t3.binding", `${name} unbound (t3 ${t.environment_id.slice(0, 8)})`)); hints.push(station.BIND_HINT(name)); }
    }
    let live = false;
    for (const [name, other, t, o] of [[a, b, A, B], [b, a, B, A]]) {
      for (const l of t.links) {
        if (l.environment_id !== o.environment_id || l.status === "expired" || (l.expires_at !== null && epoch(l.expires_at) <= now)) continue;
        live = true;
        if (l.status === "unreachable") info.push(line("INFO", "t3.link", `${name} lists ${other} as unreachable`));
      }
    }
    if (!live) { add("MISSING", "t3.link", `${a} and ${b} have no live T3 link`); hints.push("link with: t3 environment link on either station"); }
    for (const [name, mine, theirs] of [[a, A, B], [b, B, A]]) {
      const lack = theirs.provider_instances.filter((i) => !mine.provider_instances.includes(i));
      if (!lack.length) continue;
      const shown = lack.slice(0, 3).join(", ") + (lack.length > 3 ? ` and ${lack.length - 3} more` : "");
      add("MISSING", "t3.provider_instances", `${lack.length} ids absent on ${name}: ${shown}`);
      hints.push(`list them with: bash scripts/t3/provider-instances.sh --dry-run --settings-file ~/.t3/userdata/settings.json on ${name}`);
    }
  } else if (A || B) {
    n += 1;
    add("MISSING", "t3", "T3 Code absent on " + (A ? b : a));
  } else info.push(line("INFO", "t3", "T3 Code absent on both stations"));
  report("policy parity", drift, info, [], hints, n, a, b);
}

const isEmit = (o) => isObj(o) && o.v === 2 && station.isStationId(o.station_id) && isObj(o.policy) && typeof o.project_conf === "string" && (o.t3 === null || (isObj(o.t3) && Array.isArray(o.t3.links) && Array.isArray(o.t3.provider_instances)));

function parsePeer(text) {
  if (!text.trim()) die("peer input empty (did the ssh or emit step fail?)");
  let o;
  try { o = JSON.parse(text); } catch { die("peer JSON malformed"); }
  if (isObj(o) && o.v !== 2) die(`peer format v${o.v} not supported`);
  if (!isEmit(o)) die("peer JSON malformed");
  return o;
}

const readLocal = (file) => {
  const text = readInput(file, "local emit file missing: ");
  let o;
  try { o = JSON.parse(text); } catch { die("local emit malformed: " + file); }
  if (!isEmit(o)) die("local emit malformed: " + file);
  return o;
};

const MODES = ["repo_conventions", "conventional_commits", "custom"];
const ENVMODES = ["local", "worktree"];
function reduce(slug) {
  let input;
  try { input = JSON.parse(fs.readFileSync(0, "utf8")); } catch { die("t3-reduce: stdin is not JSON"); }
  const bad = (m) => die("t3-reduce: " + m);
  const E = input?.environment, M = input?.mcp_servers;
  if (!isObj(E) || !isObj(M) || !isObj(E.result) || !isObj(M.result)) bad("a part is missing");
  if (E.requested !== M.requested) bad("the two requests name different environments");
  if (typeof E.result.environmentId !== "string") bad("missing environmentId");
  if (E.result.environmentId !== E.requested || !UUID.test(E.requested)) bad("the returned environmentId is not the requested one");
  for (const p of [E, M]) if (typeof p.captured_at !== "string" || !TS.test(p.captured_at) || Number.isNaN(Date.parse(p.captured_at)) || epoch(p.captured_at) > now + 300) bad("a captured_at is malformed or in the future");
  const servers = M.result.servers;
  if (!isObj(servers)) bad("servers is missing or not an object");
  if (typeof E.result.serverVersion !== "string") bad("serverVersion is missing or not a string");
  const P = E.result.preferences;
  if (!isObj(P)) bad("preferences is missing or not an object");
  const unclassified = [], preferences = {}, machine = {};
  const nullBool = (v) => v === null || typeof v === "boolean";
  const style = P.sourceControlWritingStyle;
  if (!isObj(style)) bad("sourceControlWritingStyle is missing or not an object");
  if (typeof style.truncated !== "boolean") bad("sourceControlWritingStyle.truncated is absent or not a boolean");
  if (style.truncated) die(`customInstructions truncated on ${slug}; compare in T3 settings`);
  for (const k of Object.keys(P)) {
    if (k === "newWorktreesStartFromOrigin" || k === "enableProviderUpdateChecks") { if (!nullBool(P[k])) bad(k + " has the wrong type"); preferences[k] = P[k]; }
    else if (k === "defaultThreadEnvMode") { if (!ENVMODES.includes(P[k])) bad(k + " has the wrong type"); preferences[k] = P[k]; }
    else if (k === "backgroundActivity") {
      if (!isObj(P[k])) bad(k + " has the wrong type");
      for (const j of Object.keys(P[k])) {
        if (j !== "profile") unclassified.push("preferences.backgroundActivity." + j);
        else if (typeof P[k][j] !== "string" || !/^[a-z_-]+$/.test(P[k][j])) bad("backgroundActivity.profile has the wrong type");
        else machine["backgroundActivity.profile"] = P[k][j];
      }
    } else if (k !== "sourceControlWritingStyle") unclassified.push("preferences." + k);
  }
  const s = {};
  for (const k of Object.keys(style)) {
    if (k === "truncated") continue;
    if (k === "mode") { if (!MODES.includes(style[k])) bad("sourceControlWritingStyle.mode has the wrong type"); s.mode = style[k]; }
    else if (k === "followChangeRequestTemplates") { if (!nullBool(style[k])) bad("sourceControlWritingStyle.followChangeRequestTemplates has the wrong type"); s[k] = style[k]; }
    else if (k === "customInstructions") { if (typeof style[k] !== "string") bad("sourceControlWritingStyle.customInstructions has the wrong type"); s.customInstructions_sha256 = sha(style[k]); }
    else unclassified.push("preferences.sourceControlWritingStyle." + k);
  }
  preferences.sourceControlWritingStyle = s;
  const mcp = Object.fromEntries(Object.keys(servers).sort().map((k) => [k, sha(JSON.stringify(sortKeys(servers[k])))]));
  process.stdout.write(JSON.stringify({ v: 1, station_id: slug, environment_id: E.requested, read_at: E.captured_at < M.captured_at ? E.captured_at : M.captured_at, server_version: E.result.serverVersion, preferences, machine_local: machine, unclassified: unclassified.sort(), mcp }) + "\n");
}

const keysAre = (o, want) => isObj(o) && same(Object.keys(o).sort(), [...want].sort());
const ENVKEYS = ["v", "station_id", "environment_id", "read_at", "server_version", "preferences", "machine_local", "unclassified", "mcp"];
const POLKEYS = ["v", "station_id", "read_at", "policy", "project_conf", "t3"];

function identity(gen, saved) {
  const bad = (m) => die("generation malformed: " + m);
  const peer = guard(() => station.peer());
  if (!peer) die("no peer configured (.station.peer)");
  const binding = guard(() => station.t3Binding());
  const local = saved ? saved.station_id : guard(() => station.stationId());
  const localEnv = saved ? saved.t3?.environment_id ?? null : binding.actual;
  const { local_station, peer_station, peer_policy: pol, envelopes } = gen;
  if (!isObj(pol) || !isObj(envelopes) || !isObj(envelopes.local) || !isObj(envelopes.peer)) bad("a part is missing");
  const L = envelopes.local, R = envelopes.peer;
  if (local_station !== local) die("local_station does not name this station");
  if (peer_station !== peer.id) die("peer_station does not name the configured peer");
  for (const [n, e] of [["local", L], ["peer", R]]) {
    if (!keysAre(e, ENVKEYS) || e.v !== 1 || !isObj(e.preferences) || !isObj(e.mcp) || !Array.isArray(e.unclassified) || !isObj(e.machine_local)) bad(`the ${n} envelope has the wrong shape`);
  }
  if (pol.v !== 2) die(`peer policy format v${pol.v} not supported`);
  if (!keysAre(pol, POLKEYS)) bad("the peer policy has the wrong shape");
  if (L.station_id !== local) die("the local envelope station_id is not the local station");
  if (L.environment_id !== localEnv) die("the local envelope environment_id is not this station's T3 id");
  if (L.environment_id === R.environment_id) die(`both envelopes describe ${String(L.environment_id).slice(0, 8)}`);
  if (R.station_id !== peer.id) die("the peer envelope station_id is not the configured peer");
  if (R.environment_id !== peer.t3_environment_id) die("the peer envelope environment_id is not the configured peer T3 id");
  if (R.environment_id !== pol.t3?.environment_id) die("the peer envelope environment_id is not the peer policy's T3 id");
  if (pol.station_id !== peer.id) die("the peer policy is not from the configured peer");
  for (const [n, o] of [["peer policy", pol], ["local envelope", L], ["peer envelope", R]]) {
    if (typeof o.read_at !== "string" || !TS.test(o.read_at) || Number.isNaN(Date.parse(o.read_at))) die(`the ${n} read_at is malformed`);
    if (epoch(o.read_at) > now + 300) die(`the ${n} read_at is in the future`);
  }
}

const staleParts = (gen) => [["policy", gen.peer_station, gen.peer_policy.read_at], ["preferences", gen.local_station, gen.envelopes.local.read_at], ["preferences", gen.peer_station, gen.envelopes.peer.read_at]]
  .filter(([, , r]) => now - epoch(r) > 86400)
  .map(([part, name, r]) => line("STALE", "t3.envelope", `${part} on ${name} read ${Math.floor((now - epoch(r)) / 3600)}h ago`));

function publish(polFile, localFile, peerFile) {
  const read = (f) => { let o; try { o = JSON.parse(fs.readFileSync(f, "utf8")); } catch { die("generation malformed: cannot read " + f); } return o; };
  const pol = read(polFile), L = read(localFile), R = read(peerFile);
  const peer = guard(() => station.peer());
  if (!peer) die("no peer configured (.station.peer)");
  const gen = { v: 1, local_station: guard(() => station.stationId()), peer_station: peer.id, peer_policy: pol, envelopes: { local: L, peer: R } };
  identity(gen, null);
  const stale = staleParts(gen);
  if (stale.length) die("stale input: " + stale[0].replace(/^STALE +t3\.envelope +/, ""));
  const dir = stateDir(), dest = path.join(dir, "peer-generation.json"), tmp = `${dest}.tmp.${process.pid}`;
  fs.mkdirSync(dir, { recursive: true });
  try { fs.writeFileSync(tmp, JSON.stringify(gen) + "\n"); fs.renameSync(tmp, dest); } finally { fs.rmSync(tmp, { force: true }); }
  const oldest = Math.min(epoch(pol.read_at), epoch(L.read_at), epoch(R.read_at));
  process.stdout.write(`published ${dest} (${gen.local_station} and ${gen.peer_station}, oldest read ${Math.floor((now - oldest) / 3600)}h ago)\n`);
}

const FIELDS = [
  ["serverVersion", "report", (e) => e.server_version],
  ["newWorktreesStartFromOrigin", "write", (e) => e.preferences.newWorktreesStartFromOrigin],
  ["enableProviderUpdateChecks", "write", (e) => e.preferences.enableProviderUpdateChecks],
  ["defaultThreadEnvMode", "write", (e) => e.preferences.defaultThreadEnvMode],
  ["sourceControlWritingStyle.mode", "write", (e) => e.preferences.sourceControlWritingStyle?.mode],
  ["sourceControlWritingStyle.followChangeRequestTemplates", "write", (e) => e.preferences.sourceControlWritingStyle?.followChangeRequestTemplates],
  ["sourceControlWritingStyle.customInstructions", "write", (e) => e.preferences.sourceControlWritingStyle?.customInstructions_sha256],
];
const nest = (item, value) => {
  const [head, leaf] = item.split(".");
  return leaf ? { [head]: { [leaf]: value } } : { [head]: value };
};

function t3compare(source, saved, apply, reference) {
  const dflt = path.join(stateDir(), "peer-generation.json");
  const file = source || dflt;
  const text = readInput(file, "generation missing: ");
  let gen;
  try { gen = JSON.parse(text); } catch { die("generation malformed: not JSON"); }
  if (!isObj(gen)) die("generation malformed: not an object");
  if (gen.v !== 1) die(`generation format v${gen.v} not supported`);
  if (!keysAre(gen, ["v", "local_station", "peer_station", "peer_policy", "envelopes"])) die("generation malformed: unexpected keys");
  identity(gen, saved);
  const a = gen.local_station, b = gen.peer_station;
  if (apply && reference !== a && reference !== b) die(`--reference ${reference} names neither station`);
  const stale = staleParts(gen);
  if (stale.length) {
    process.stdout.write([...stale, "refresh with: the chief runs the peer fetch (docs/internals/enforcement.md)", `t3 parity: stale, ${a} and ${b} not compared`].join("\n") + "\n");
    process.exitCode = 3;
    return;
  }
  const L = gen.envelopes.local, R = gen.envelopes.peer;
  const drift = [], info = [], hints = [], writable = [];
  const add = (verb, item, txt) => drift.push([item, line(verb, item, txt)]);
  let n = 0;
  for (const [item, cls, get] of FIELDS) {
    const x = get(L), y = get(R);
    if (x === undefined && y === undefined) continue;
    n++;
    if (x === y) continue;
    if (x === undefined) add("MISSING", item, "absent on " + a);
    else if (y === undefined) add("MISSING", item, "absent on " + b);
    else add("DIFFERS", item, `${a} and ${b} hold different values` + (item.endsWith("customInstructions") ? ` (sha ${x.slice(0, 8)}, ${y.slice(0, 8)})` : ""));
    if (cls === "write") writable.push([item, x, y]);
    else hints.push("update T3 Code on the older station");
  }
  for (const k of unique([...Object.keys(L.mcp), ...Object.keys(R.mcp)]).sort()) {
    n++;
    const item = "mcp." + k;
    if (L.mcp[k] === R.mcp[k]) continue;
    if (L.mcp[k] === undefined) add("MISSING", item, "absent on " + a);
    else if (R.mcp[k] === undefined) add("MISSING", item, "absent on " + b);
    else add("DIFFERS", item, `${a} and ${b} hold different values`);
    hints.push("fix MCP servers in T3 settings or with t3_mcp_server_update (operator)");
  }
  const paths = unique([...L.unclassified, ...R.unclassified]).sort();
  for (const p of paths) {
    n++;
    for (const [name, e] of [[a, L], [b, R]]) if (e.unclassified.includes(p)) add("UNCLASSIFIED", p, `on ${name}; classify it as writable, report-only or machine-local in scripts/station-ops/policy-parity.sh`);
  }
  const pa = L.machine_local["backgroundActivity.profile"], pb = R.machine_local["backgroundActivity.profile"];
  if (pa !== pb) info.push(line("INFO", "backgroundActivity.profile", `machine-local: ${a} ${pa ?? "absent"}, ${b} ${pb ?? "absent"}`));
  const extra = [];
  if (writable.length) {
    hints.push(`see a value with: jq .envelopes.<local|peer>.preferences ${stateDir()}/peer-generation.json`);
    if (!apply) hints.push("plan the fix with: bash scripts/station-ops/policy-parity.sh t3-compare --apply-plan --reference <station>");
  }
  if (apply) {
    if (paths.length) hints.push("apply plan withheld: classify the UNCLASSIFIED items first");
    else {
      const target = reference === a ? b : a;
      const env = reference === a ? R : L;
      for (const [item, x, y] of writable) {
        const value = reference === a ? x : y;
        if (value === undefined || value === null) { extra.push(line("MANUAL", item, `on ${target}: ${reference} has no value to send; change it in T3 settings`)); continue; }
        const send = item.endsWith("customInstructions") ? `<text of a fresh t3_environment_read on ${reference}, sha256 ${value.slice(0, 8)}…>` : value;
        extra.push(line("apply", item, `on ${target} (t3 ${env.environment_id.slice(0, 8)}): t3_environment_preferences_update ${JSON.stringify({ environmentId: env.environment_id, ...nest(item, send) })}`));
      }
    }
  }
  report("t3 parity", drift, info, extra, hints, n, a, b);
}

const flags = { repo: root, local: null, apply: false, reference: null, station: null };
const rest = [];
for (let i = 0; i < args.length; i++) {
  const x = args[i];
  if (x === "--repo" || x === "--local" || x === "--reference" || x === "--station") {
    if (args[i + 1] === undefined) die(`${x} needs a value`);
    flags[x.slice(2)] = args[++i];
  } else if (x === "--apply-plan") flags.apply = true;
  else if (x.startsWith("--")) die("unknown option " + x);
  else rest.push(x);
}
if (cmd === "emit" && !rest.length) process.stdout.write(JSON.stringify(emit(flags.repo)) + "\n");
else if (cmd === "t3-links" && !rest.length) process.stdout.write(JSON.stringify(links()) + "\n");
else if (cmd === "compare" && rest.length === 1) {
  const peer = parsePeer(readInput(rest[0], "peer file missing: "));
  const local = flags.local ? readLocal(flags.local) : emit(flags.repo);
  if (peer.station_id === local.station_id) die(`peer station_id equals the local one (${local.station_id})`);
  compare(local, peer, flags.repo);
} else if (cmd === "t3-reduce" && !rest.length) {
  if (!station.isStationId(flags.station)) die("t3-reduce needs --station <slug>");
  reduce(flags.station);
} else if (cmd === "t3-publish" && rest.length === 3) publish(...rest);
else if (cmd === "t3-compare" && rest.length <= 1) {
  if (flags.apply && !flags.reference) die("--apply-plan needs --reference");
  t3compare(rest[0], flags.local ? readLocal(flags.local) : null, flags.apply, flags.reference);
} else die("usage: policy-parity.sh " + cmd + ": wrong arguments");
JS

PROBE_OUT="$PROBE_OUT" node -e "$JS" -- "$HERE/../lib" "$ROOT" "$cmd" "$@"
