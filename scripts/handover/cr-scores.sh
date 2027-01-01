#!/usr/bin/env bash
# scripts/handover/cr-scores.sh — per-critic scorecard: quality view, advice and pooled history. Usage: cr-scores.sh [--since ISO] [--until ISO] [--json] [--gating] [--window N] [--artifact kind] [--perspective on|off] [--suggestion-touch] | cr-scores.sh --by-branch [<branch>].
# Reads CR_LEDGER (default: $(git rev-parse --git-common-dir)/cr-critic-scores.jsonl) and sibling <stem>.*.jsonl.zst archives; --json prints quality view JSON; --by-branch prints per-PR review spend.
# Exit: 0 success (incl. empty ledger), 2 usage error, missing zstd, or unreadable/empty archive or directory; CR_SCORES_DROP_BELOW (default 40) sets the low-agreement advice threshold.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/../cr/anchor-handoff.sh" || exit 2
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
    GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

CR_SCORES_DROP_BELOW="${CR_SCORES_DROP_BELOW:-40}"
WINDOW=20
FILTER_ARTIFACT=""
FILTER_PERSPECTIVE=""
BY_BRANCH=0
TOUCH=0
BRANCH_FILTER=""
SINCE=""
UNTIL=""
JSON=0
GATING=0

while [ $# -gt 0 ]; do
  case "$1" in
    --window) [ $# -ge 2 ] || { echo "cr-scores.sh: --window requires an argument" >&2; exit 2; }; WINDOW="$2"; shift 2;;
    --since) [ $# -ge 2 ] || { echo "cr-scores.sh: --since requires an ISO-8601 time" >&2; exit 2; }; SINCE="$2"; shift 2;;
    --until) [ $# -ge 2 ] || { echo "cr-scores.sh: --until requires an ISO-8601 time" >&2; exit 2; }; UNTIL="$2"; shift 2;;
    --json) JSON=1; shift;;
    --gating) GATING=1; shift;;
    --suggestion-touch) TOUCH=1; shift;;
    --artifact) [ $# -ge 2 ] || { echo "cr-scores.sh: --artifact requires an argument" >&2; exit 2; }; FILTER_ARTIFACT="$2"; shift 2;;
    --perspective) [ $# -ge 2 ] || { echo "cr-scores.sh: --perspective requires an argument" >&2; exit 2; }; FILTER_PERSPECTIVE="$2"; shift 2;;
    --by-branch)
      BY_BRANCH=1; shift
      if [ $# -gt 0 ]; then
        case "$1" in -*) ;; *) BRANCH_FILTER="$1"; shift ;; esac
      fi ;;
    *) echo "cr-scores.sh: unknown option $1" >&2; exit 2;;
  esac
done

[ "$JSON" = 1 ] && [ "$BY_BRANCH" = 1 ] && { echo "cr-scores.sh: --json is the quality view; it does not apply to --by-branch" >&2; exit 2; }

[ "$TOUCH" = 1 ] && { [ "$JSON" = 1 ] || [ "$BY_BRANCH" = 1 ]; } && { echo "cr-scores.sh: --suggestion-touch does not combine with --json or --by-branch" >&2; exit 2; }

ledger="${CR_LEDGER:-$(git rev-parse --git-common-dir 2>/dev/null)/cr-critic-scores.jsonl}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUTH="$here/../cr/ledger-amend-auth.js"
read_ledger="$ledger"
merged_ledger=""
trap '[ -z "$merged_ledger" ] || rm -f "$merged_ledger"' EXIT
if [ -n "$ledger" ]; then
  merged_ledger="$(mktemp -t cr-scores-merged.XXXXXX)" || { echo "cr-scores.sh: mktemp failed" >&2; exit 2; } # prim-ok: standalone script, the template form is portable
  # shellcheck disable=SC2016  # JS in single quotes
  LEDGER="$ledger" MERGED="$merged_ledger" node -e '
const fs = require("fs"), path = require("path"), cp = require("child_process");
const lp = process.env.LEDGER, out = process.env.MERGED;
const resolveDir = (p) => {
  try { return fs.realpathSync(p); } catch (err) {
    if (err && err.code === "ENOENT") return p;
    console.error("cr-scores.sh: cannot resolve ledger directory: " + (err && err.message || err));
    process.exit(2);
  }
};
const stepPath = (baseDir, rel) => {
  const parts = rel.split(path.sep);
  let acc = path.isAbsolute(rel) ? path.parse(rel).root : resolveDir(baseDir);
  for (let i = 0; i < parts.length - 1; i++) {
    const seg = parts[i];
    if (!seg || seg === ".") continue;
    acc = seg === ".." ? path.dirname(resolveDir(acc)) : resolveDir(path.join(acc, seg));
  }
  const last = parts[parts.length - 1];
  if (!last || last === ".") return acc;
  return last === ".." ? path.dirname(resolveDir(acc)) : path.join(resolveDir(acc), last);
};
let cur = stepPath(process.cwd(), lp);
for (let hop = 0; ; hop++) {
  let st;
  try { st = fs.lstatSync(cur); } catch (err) {
    if (err && err.code === "ENOENT") break;
    console.error("cr-scores.sh: cannot stat ledger path: " + (err && err.message || err));
    process.exit(2);
  }
  if (!st.isSymbolicLink()) break;
  if (hop >= 40) {
    console.error("cr-scores.sh: too many symbolic links resolving ledger path");
    process.exit(2);
  }
  let link;
  try { link = fs.readlinkSync(cur); } catch (err) {
    console.error("cr-scores.sh: cannot read ledger symlink: " + (err && err.message || err));
    process.exit(2);
  }
  cur = stepPath(path.dirname(cur), link);
}
const dir = resolveDir(path.dirname(cur)), name = path.basename(cur);
const prefix = (name.endsWith(".jsonl") ? name.slice(0, -6) : name) + ".";
let archives = [];
try {
  archives = fs.readdirSync(dir).filter(n => n.startsWith(prefix) && n.slice(prefix.length).endsWith(".jsonl.zst")).sort().map(n => path.join(dir, n));
} catch (err) {
  if (err && err.code === "ENOENT") { archives = []; }
  else { console.error("cr-scores.sh: cannot list ledger directory: " + (err && err.message || err)); process.exit(2); }
}
if (!archives.length) process.exit(3);
const seen = new Set(), lines = [];
const push = (text) => {
  for (const l of text.split("\n")) {
    if (!l.trim() || seen.has(l)) continue;
    seen.add(l); lines.push(l);
  }
};
for (const a of archives) {
  const r = cp.spawnSync("zstd", ["-dcq", "--", a], { encoding: "utf8", maxBuffer: 1 << 29 });
  if (r.error && r.error.code === "ENOENT") {
    console.error("cr-scores.sh: zstd is not installed");
    process.exit(2);
  }
  if (r.error || r.status !== 0) {
    console.error("cr-scores.sh: cannot read ledger archive " + path.basename(a));
    process.exit(2);
  }
  if (!(r.stdout || "").trim()) {
    console.error("cr-scores.sh: ledger archive is empty " + path.basename(a));
    process.exit(2);
  }
  push(r.stdout);
}
if (fs.existsSync(cur)) push(fs.readFileSync(cur, "utf8"));
fs.writeFileSync(out, lines.length ? lines.join("\n") + "\n" : "", "utf8");
'
  merge_rc=$?
  if [ "$merge_rc" -eq 0 ]; then
    read_ledger="$merged_ledger"
  elif [ "$merge_rc" -eq 3 ]; then
    rm -f "$merged_ledger"; merged_ledger=""
  else
    exit "$merge_rc"
  fi
fi
# shellcheck disable=SC2016  # JS in single quotes; the scorecard programs below start with it
INC_JS='
function incStats(lines, authPath, art, per) {
  const auth = require(authPath);
  const SEP = String.fromCharCode(31);
  const recs = [];
  for (const l of auth.filterLines(lines)) { try { recs.push(JSON.parse(l)); } catch (_) { continue; } }
  const round = new Map();
  for (const r of recs) {
    if (r.kind !== "round-scope" || !r.branch || !r.head) continue;
    const k = r.branch + SEP + r.head;
    round.set(k, Math.max(round.get(k) || 0, Number(r.round) || 0));
  }
  const inc = new Map();
  for (const r of recs) {
    if (r.kind !== "amend" || !r.set || typeof r.set.increment !== "string") continue;
    inc.set([r.branch || "", r.target_head, r.finding_id, r.artifact || "diff", r.perspective || "off"].join(SEP), r.set.increment);
  }
  const out = [], seen = new Set();
  for (const r of recs) {
    if (r.kind !== "finding" || !r.model || !r.branch) continue;
    if (art && (r.artifact || "diff") !== art) continue;
    if (per && (r.perspective || "off") !== per) continue;
    if ((round.get(r.branch + SEP + r.head) || 0) < 2) continue;
    const tail = [r.head, r.finding_id, r.artifact || "diff", r.perspective || "off"];
    const v = inc.get([r.branch].concat(tail).join(SEP)) || inc.get([""].concat(tail).join(SEP));
    const dk = [r.branch].concat(tail).join(SEP);
    if (!v || seen.has(dk)) continue;
    seen.add(dk);
    out.push({ r, in: v === "in" });
  }
  return out;
}
'
crl="$(dirname "${BASH_SOURCE[0]}")/../eval/cr-ledger/cr_ledger_eval.py"
crl_args=(--summary --ledger "$read_ledger" --agreement-below "$CR_SCORES_DROP_BELOW")
[ -n "$SINCE" ] && crl_args+=(--since "$SINCE")
[ -n "$UNTIL" ] && crl_args+=(--until "$UNTIL")
[ "$GATING" = 1 ] && crl_args+=(--gating)
[ -n "$FILTER_ARTIFACT" ] && crl_args+=(--artifact "$FILTER_ARTIFACT")
[ -n "$FILTER_PERSPECTIVE" ] && crl_args+=(--perspective "$FILTER_PERSPECTIVE")

if [ "$JSON" = 1 ]; then
  if [ ! -f "$read_ledger" ]; then
    echo '{"rows": [], "advice": [], "exclusions": {}, "note": "no critic scores recorded yet"}'
    exit 0
  fi
  [ -f "$crl" ] || { echo "cr-scores.sh: --json needs $crl, which is not here" >&2; exit 2; }
  qv_json="$(python3 -I "$crl" "${crl_args[@]}" --json)"; qv_rc=$?
  [ "$qv_rc" -eq 0 ] || { [ -z "$qv_json" ] || printf '%s\n' "$qv_json"; exit "$qv_rc"; }
  # shellcheck disable=SC2016  # JS in single quotes
  inc_win="$(printf '%s' "$qv_json" | python3 -I -c 'import json,sys
d=json.load(sys.stdin); print((d.get("since") or "") + "|" + (d.get("until") or ""))')" || { echo "cr-scores.sh: cannot read the quality-view window" >&2; exit 2; }
  inc_json="$(LEDGER="$read_ledger" AUTH="$AUTH" FILTER_ARTIFACT="$FILTER_ARTIFACT" FILTER_PERSPECTIVE="$FILTER_PERSPECTIVE" WIN_SINCE="${inc_win%%|*}" WIN_UNTIL="${inc_win#*|}" node -e "$INC_JS"'
const lines = require("fs").readFileSync(process.env.LEDGER, "utf8").split("\n").filter(Boolean);
const by = {}, lo = Date.parse(process.env.WIN_SINCE), hi = Date.parse(process.env.WIN_UNTIL);
for (const x of incStats(lines, process.env.AUTH, process.env.FILTER_ARTIFACT, process.env.FILTER_PERSPECTIVE)) {
  const t = Date.parse(x.r.ts);
  if ((lo && t < lo) || (hi && t > hi)) continue;
  const s = by[x.r.model] = by[x.r.model] || { in: 0, n: 0 };
  s.n++; if (x.in) s.in++;
}
console.log(JSON.stringify(by));
')" || { echo "cr-scores.sh: cannot compute the in-increment share" >&2; exit 2; }
  printf '%s' "$qv_json" | python3 -I -c 'import json,sys
d=json.load(sys.stdin); by=json.loads(sys.argv[1])
for r in d.get("rows", []):
    s=by.get(r.get("slug"), {"in": 0, "n": 0})
    r["in_increment_n"]=s["n"]
    r["in_increment_share"]=round(s["in"]/s["n"], 4) if s["n"] else None
print(json.dumps(d, indent=2, sort_keys=True))' "$inc_json"
  exit $?
fi

if [ "$TOUCH" = 1 ]; then
  if [ ! -s "$read_ledger" ]; then
    echo "no critic scores recorded yet (ledger: $ledger)"
    exit 0
  fi
  # shellcheck disable=SC2016  # $-refs below are inside the single-quoted node script (JS), not shell
  LEDGER="$read_ledger" AUTH="$AUTH" LA="$here/../cr/ledger-append.sh" SINCE="$SINCE" UNTIL="$UNTIL" FILTER_ARTIFACT="$FILTER_ARTIFACT" FILTER_PERSPECTIVE="$FILTER_PERSPECTIVE" node -e '
const fs = require("fs"), cp = require("child_process");
const auth = require(process.env.AUTH);
const since = Date.parse(process.env.SINCE || ""), until = Date.parse(process.env.UNTIL || "");
for (const [flag, name] of [["SINCE", "--since"], ["UNTIL", "--until"]]) {
  if (process.env[flag] && Number.isNaN(Date.parse(process.env[flag]))) { console.error("cr-scores.sh: " + name + " is not an ISO-8601 time: " + process.env[flag]); process.exit(2); }
}
const art = process.env.FILTER_ARTIFACT || "", per = process.env.FILTER_PERSPECTIVE || "";
const SEP = String.fromCharCode(31);
const rows = [];
for (const l of fs.readFileSync(process.env.LEDGER, "utf8").split("\n").filter(Boolean)) {
  try { rows.push(JSON.parse(l)); } catch (_) { continue; }
}
let kept;
try { kept = new Set(auth.filterRows(rows)); } catch (e) { console.error("cr-scores.sh: " + e.message); process.exit(2); }
const rank = { crit: 3, critical: 3, imp: 2, important: 2, sug: 1, suggestion: 1 };
const rankOf = (v) => rank[String(v == null ? "" : v).trim().toLowerCase()] || 0;
const amends = new Map();
for (const a of rows) {
  if (a.kind !== "amend" || !a.set || typeof a.set !== "object" || !kept.has(a)) continue;
  const k = [a.branch || "", a.target_head, a.finding_id, a.artifact || "diff", a.perspective || "off"].join(SEP);
  amends.set(k, Object.assign({}, amends.get(k) || {}, a.set));
}
const effOf = (o) => {
  const t = [o.head, o.finding_id, o.artifact || "diff", o.perspective || "off"];
  const legacy = amends.get([""].concat(t).join(SEP)), scoped = amends.get([o.branch || ""].concat(t).join(SEP));
  return (legacy || scoped) ? Object.assign({}, o, legacy || {}, scoped || {}) : o;
};
const heads = Object.create(null);
for (const r of rows) {
  if (r.kind !== "avail" || r.status !== "ok" || !r.branch || !r.head) continue;
  if (["claude", "claude-floor", "codex-adv"].includes(r.model)) continue;
  const h = heads[r.branch] = heads[r.branch] || [];
  if (!h.some((x) => x.startsWith(r.head) || r.head.startsWith(x))) h.push(r.head);
}
const git = (args) => {
  try { return cp.execFileSync("git", args, { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], maxBuffer: 1 << 28 }); } catch (_) { return null; }
};
const resolve = (h) => { const o = git(["rev-parse", "-q", "--verify", h + "^{commit}"]); return o === null ? null : o.trim(); };
const cache = new Map();
const hunks = (R, N, file) => {
  const k = [R, N, file].join(SEP);
  if (!cache.has(k)) {
    const out = git(["--literal-pathspecs", "diff", "-U0", "--no-color", "--no-ext-diff", "--no-renames", R, N, "--", file]);
    cache.set(k, out === null ? null : out.split("\n").map((l) => /^@@ -(\d+)(?:,(\d+))? /.exec(l)).filter(Boolean)
      .map((m) => { const a = Number(m[1]), c = m[2] === undefined ? 1 : Number(m[2]); return c ? [a, a + c - 1] : [a, a + 1]; }));
  }
  return cache.get(k);
};
let n = 0, touched = 0, unknown = 0, beside = 0, fixedSug = 0;
const seen = new Set();
for (const o of rows) {
  if (o.kind !== "finding" || !o.branch || (since && Date.parse(o.ts) < since) || (until && Date.parse(o.ts) > until)) continue;
  if ((art && (o.artifact || "diff") !== art) || (per && (o.perspective || "off") !== per)) continue;
  const e = effOf(o), dk = [o.branch, o.head, o.finding_id, o.artifact || "diff", o.perspective || "off"].join(SEP);
  const file = String(e.file == null ? "" : e.file).trim();
  if (seen.has(dk) || !file || /^\(.*\)$/.test(file) || Math.max(rankOf(o.severity), rankOf(e.severity)) !== 1) continue;
  seen.add(dk);
  if (typeof e.verdict === "string" && e.verdict.trim() === "fixed") fixedSug++;
  const line = Number(e.line);
  const hs = heads[o.branch] || [];
  const i = hs.findIndex((x) => x.startsWith(o.head) || o.head.startsWith(x));
  if (!Number.isInteger(line) || line < 1 || i < 0 || i + 1 >= hs.length) continue;
  const R = resolve(o.head), N = resolve(hs[i + 1]);
  const hk = R && N ? hunks(R, N, file) : null;
  if (!hk) { unknown++; continue; }
  n++;
  if (!hk.some(([a, b]) => a <= line + 3 && b >= line - 3)) continue;
  touched++;
  const args = ["suggestion-check", "--branch", o.branch, "--head", o.head, "--id", o.finding_id, "--artifact", o.artifact || "diff", "--perspective", o.perspective || "off"];
  const r = cp.spawnSync("bash", [process.env.LA].concat(args), { stdio: "ignore", env: Object.assign({}, process.env, { CR_LEDGER: process.env.LEDGER }) });
  if (r.status === 0) beside++;
}
console.log("suggestion-touch: " + touched + "/" + n + " (" + (n ? Math.round(touched * 100 / n) + "%" : "-") + "), unknown " + unknown + "; touched-beside-fix " + beside + "; window ±3");
console.log("sug-fixed " + fixedSug);
'
  exit $?
fi

if [ -f "$read_ledger" ] && [ -s "$read_ledger" ]; then
  _rows="$(grep -Evc '"kind":"(score|lineage)"' "$read_ledger" | tr -d ' ')"
  _since="$(grep -Ev '"kind":"(score|lineage)"' "$read_ledger" | grep -m1 -o '"ts":"[0-9-]*' | cut -c7-)"
  echo "NOTE: machine-local ledger, not backed up; other stations/clones and any pre-reclone history are NOT included."
  echo "      ledger: $ledger — ${_rows} row(s) since ${_since:-unknown}. Treat keep/drop calls from a short history as provisional."
else
  echo "NOTE: machine-local ledger, not backed up; an empty scorecard may mean the history was lost, not that no review ran."
fi

if [ ! -f "$read_ledger" ] || [ ! -s "$read_ledger" ]; then
  echo "no critic scores recorded yet (ledger: $ledger)"
  exit 0
fi

if [ "$BY_BRANCH" = "1" ]; then
  # shellcheck disable=SC2016  # the $-refs below are JS inside a single-quoted node script, not shell
  LEDGER="$read_ledger" BRANCH_FILTER="$BRANCH_FILTER" node -e '
const fs = require("fs");
const ledger = process.env.LEDGER;
const only   = process.env.BRANCH_FILTER || "";
const records = [];
for (const l of fs.readFileSync(ledger, "utf8").split("\n").filter(Boolean)) {
  try { records.push(JSON.parse(l)); } catch (_) { /* skip malformed */ }
}
const calls = Object.create(null), heads = Object.create(null), findings = Object.create(null);
for (const r of records) {
  const b = r.branch;
  if (!b) continue;                       // pre-branch records: not attributable
  if (only && b !== only) continue;
  if (r.head) { (heads[b] = heads[b] || new Set()).add(r.head); }
  if (r.kind === "avail" && r.model) {
    const m = ((calls[b] = calls[b] || {})[r.model] =
               calls[b][r.model] || { ok:0, unavailable:0, est_total:0 });
    if (r.status === "ok") m.ok++; else m.unavailable++;
  } else if (r.kind === "usage" && r.model) {
    const m = ((calls[b] = calls[b] || {})[r.model] =
               calls[b][r.model] || { ok:0, unavailable:0, est_total:0 });
    m.est_total += Number(r.est_total_tokens) || 0;
  } else if (r.kind === "finding") {
    findings[b] = (findings[b] || 0) + 1;
  }
}

const lastRow = Object.create(null);
for (const r of records) {
  const b = r.branch;
  if (!b || !r.head) continue;
  if (only && b !== only) continue;
  if (!lastRow[b] || r.ts > lastRow[b].ts) lastRow[b] = { ts: r.ts, head: r.head };
}
const SEP = String.fromCharCode(31);
const amendsMap = new Map();
for (const r of records) {
  if (r.kind !== "amend" || !r.set || typeof r.set !== "object") continue;
  const k = [r.target_head, r.finding_id, r.artifact || "diff", r.perspective || "off"].join(SEP);
  amendsMap.set(k, Object.assign({}, amendsMap.get(k) || {}, r.set));
}
const unadjByKey = new Map();
for (const r of records) {
  if (r.kind !== "finding") continue;
  const b = r.branch;
  if (!b || (only && b !== only)) continue;
  const latest = lastRow[b];
  if (!latest) continue;
  const k = [r.head, r.finding_id, r.artifact || "diff", r.perspective || "off"].join(SEP);
  const eff = amendsMap.has(k) ? Object.assign({}, r, amendsMap.get(k)) : r;
  if (eff.head !== latest.head) continue;
  const k2 = [b, r.finding_id, r.artifact || "diff", r.perspective || "off"].join(SEP);
  unadjByKey.set(k2, { b, verdict: typeof eff.verdict === "string" ? eff.verdict.trim() : eff.verdict });
}
const unadjudicated = Object.create(null);
for (const v of unadjByKey.values()) {
  if (v.verdict === undefined || v.verdict === null || v.verdict === "") {
    unadjudicated[v.b] = (unadjudicated[v.b] || 0) + 1;
  }
}

const branches = Object.keys(calls).sort();
const allUnadjBranches = Array.from(new Set(branches.concat(Object.keys(unadjudicated))));
const totalUnadjudicated = allUnadjBranches.reduce((s, b) => s + (unadjudicated[b] || 0), 0);
if (!branches.length) {
  if (only) {
    console.log(unadjudicated[only]
      ? ("no review spend recorded for branch " + only + ", but "
         + unadjudicated[only] + " unadjudicated finding(s) at its latest head")
      : ("no review spend recorded for branch " + only));
  } else if (totalUnadjudicated) {
    console.log("no branch-attributed review spend recorded yet");
    console.log("");
    console.log("Unadjudicated at latest head: " + totalUnadjudicated
                + " finding(s) across " + allUnadjBranches.length + " branch(es).");
  } else {
    console.log("no branch-attributed review spend recorded yet");
  }
  process.exit(0);
}
const W = [34, 16, 7, 7, 8, 11];
const row = cells => cells.map((c,i)=>String(c).padEnd(W[i])).join("  ");
console.log("=== Review spend per branch ===");
console.log("A call is one avail record = one (head, model) pair. Rounds are distinct heads.");
console.log("");
console.log(row(["branch","model","calls","failed","rounds","est_tokens"]));
console.log(W.map(w=>"-".repeat(w)).join("  "));
let worst = null;
for (const b of branches) {
  const rounds = heads[b] ? heads[b].size : 0;
  const models = Object.keys(calls[b]).sort();
  let first = true, branchCalls = 0;
  for (const m of models) {
    const c = calls[b][m];
    branchCalls += c.ok + c.unavailable;
    console.log(row([first ? b : "", m, c.ok + c.unavailable, c.unavailable,
                     first ? rounds : "", c.est_total || ""]));
    first = false;
  }
  console.log("    -> " + rounds + " round(s), " + branchCalls + " critic call(s), "
              + (findings[b] || 0) + " finding(s) recorded, "
              + (unadjudicated[b] || 0) + " unadjudicated at latest head");
  if (!worst || branchCalls > worst.calls) worst = { b, calls: branchCalls, rounds };
}
if (!only && worst) {
  console.log("");
  console.log("Most expensive branch: " + worst.b + " — " + worst.calls
              + " critic call(s) across " + worst.rounds + " round(s).");
}
if (!only) {
  console.log("");
  console.log("Unadjudicated at latest head: " + totalUnadjudicated
              + " finding(s) across " + allUnadjBranches.length + " branch(es).");
}
'
  exit 0
fi

if [ -f "$crl" ]; then
  echo
  python3 -I "$crl" "${crl_args[@]}" || exit $?
else
  echo
  echo "NOTE: quality view unavailable: $crl is not here, so no advice is given."
fi

# shellcheck disable=SC2016  # $-refs below are inside the single-quoted node script (JS), not shell
WINDOW="$WINDOW" LEDGER="$read_ledger" AUTH="$AUTH" FILTER_ARTIFACT="$FILTER_ARTIFACT" FILTER_PERSPECTIVE="$FILTER_PERSPECTIVE" node -e "$INC_JS"'
const fs = require("fs");
const WINDOW_N  = Number(process.env.WINDOW);
const ledger     = process.env.LEDGER;
const filterArtifact    = process.env.FILTER_ARTIFACT || "";
const filterPerspective = process.env.FILTER_PERSPECTIVE || "";

const lines = fs.readFileSync(ledger, "utf8").split("\n").filter(Boolean);
if (!lines.length) { console.log("no critic scores recorded yet"); process.exit(0); }

const records = [];
for (const l of lines) {
  try { records.push(JSON.parse(l)); } catch (_) { /* skip malformed */ }
}
const filteredRecords = records.filter(r => {
  if (filterArtifact && (r.artifact || "diff") !== filterArtifact) return false;
  if (filterPerspective && (r.perspective || "off") !== filterPerspective) return false;
  return true;
});

const headPrs = Object.create(null), branchPrs = Object.create(null);
for (const r of records) {
  const n = Number(r.pr);
  if (!Number.isInteger(n) || n <= 0) continue;
  if (r.head) (headPrs[r.head] = headPrs[r.head] || new Set()).add(n);
  if (r.branch) (branchPrs[r.branch] = branchPrs[r.branch] || new Set()).add(n);
}
const headPr = Object.create(null), branchPr = Object.create(null);
for (const [k, s] of Object.entries(headPrs)) if (s.size === 1) headPr[k] = [...s][0];
for (const [k, s] of Object.entries(branchPrs)) if (s.size === 1) branchPr[k] = [...s][0];
function unitOf(r) {
  const n = Number(r.pr);
  if (Number.isInteger(n) && n > 0) return "pr:" + n;
  if (!r.head) return null;
  if (headPr[r.head]) return "pr:" + headPr[r.head];
  if (r.branch && branchPr[r.branch]) return "pr:" + branchPr[r.branch];
  return "head:" + r.head;
}
const unitTs = {};
for (const r of filteredRecords) {
  const u = unitOf(r);
  if (!u) continue;
  if (!unitTs[u] || r.ts < unitTs[u]) unitTs[u] = r.ts;
}
const allUnits = Object.entries(unitTs).sort((a,b)=>a[1]<b[1]?-1:1).map(e=>e[0]);
const windowUnits = new Set(allUnits.slice(-WINDOW_N));
const anyPr = Object.keys(headPrs).length > 0 || Object.keys(branchPrs).length > 0 ||
  filteredRecords.some(r => Number.isInteger(Number(r.pr)) && Number(r.pr) > 0);
const winPrs = [...windowUnits].filter(u => u.startsWith("pr:")).length;
const windowNote = anyPr
  ? "window unit: PR (" + winPrs + " PR(s) + " + (windowUnits.size - winPrs) + " head-only unit(s): rows with no pr that map to none)"
  : "window unit: head (no row carries a pr field, so each distinct head counts)";

const SEP = String.fromCharCode(31);
const amendsMap = new Map();
for (const r of filteredRecords) {
  if (r.kind !== "amend" || !r.set || typeof r.set !== "object") continue;
  const k = [r.target_head, r.finding_id, r.artifact || "diff", r.perspective || "off"].join(SEP);
  amendsMap.set(k, Object.assign({}, amendsMap.get(k) || {}, r.set));
}

function emptyStats() {
  return { total:0, agreed:0, disproved:0, conflict:0, unaddressed:0, avail_ok:0, avail_total:0, inc_in:0, inc_n:0 };
}
const all = {}, win = {};
const usage = {};
function emptyUsage() { return { est_prompt:0, est_completion:0, est_total:0, n:0 }; }
for (const r of filteredRecords) {
  if (!r.model) continue;
  const inWin = windowUnits.has(unitOf(r));
  if (r.kind === "finding" || r.kind === "avail") {
    if (!all[r.model]) all[r.model] = emptyStats();
    if (!win[r.model]) win[r.model] = emptyStats();
  }
  if (r.kind === "finding") {
    const k = [r.head, r.finding_id, r.artifact || "diff", r.perspective || "off"].join(SEP);
    const eff = amendsMap.has(k) ? Object.assign({}, r, amendsMap.get(k)) : r;
    const effVerdict = typeof eff.verdict === "string" ? eff.verdict.trim() : eff.verdict;
    const bucket = effVerdict === "fixed" ? "agreed" : effVerdict;
    all[r.model].total++;
    all[r.model][bucket] = (all[r.model][bucket] || 0) + 1;
    if (inWin) {
      win[r.model].total++;
      win[r.model][bucket] = (win[r.model][bucket] || 0) + 1;
    }
  } else if (r.kind === "avail") {
    all[r.model].avail_total++;
    if (r.status === "ok") all[r.model].avail_ok++;
    if (inWin) {
      win[r.model].avail_total++;
      if (r.status === "ok") win[r.model].avail_ok++;
    }
  } else if (r.kind === "usage") {
    if (!usage[r.model]) usage[r.model] = emptyUsage();
    usage[r.model].est_prompt     += Number(r.est_prompt_tokens)     || 0;
    usage[r.model].est_completion += Number(r.est_completion_tokens) || 0;
    usage[r.model].est_total      += Number(r.est_total_tokens)      || 0;
    usage[r.model].n++;
  }
}

function pct(n, d) { return d === 0 ? "n/a" : Math.round(n * 100 / d) + "%"; }

try {
  for (const x of incStats(lines, process.env.AUTH, filterArtifact, filterPerspective)) {
    const m = x.r.model;
    if (!all[m]) continue;
    all[m].inc_n++; if (x.in) all[m].inc_in++;
    if (windowUnits.has(unitOf(x.r))) { win[m].inc_n++; if (x.in) win[m].inc_in++; }
  }
} catch (e) { console.error("cr-scores.sh: in_inc% skipped: " + e.message); }
const incCell = (s) => s.inc_n ? pct(s.inc_in, s.inc_n) + " (" + s.inc_n + ")" : "-";

const models = Object.keys(all).sort();
const usageModels = Object.keys(usage).sort();
if (!models.length && !usageModels.length) { console.log("no critic scores recorded yet"); process.exit(0); }

const cols = ["model","total","accept%","dispr%","conflict","unadd","avail%","in_inc% (n)"];
const W    = [22,     7,      8,        7,       9,        6,      7,       11];
function row(cells) {
  return cells.map((c,i)=>String(c).padEnd(W[i])).join("  ");
}
const sep = cols.map((_,i)=>"-".repeat(W[i])).join("  ");

function tableFor(stats, label, note) {
  console.log("\n" + label);
  if (note) console.log(note);
  console.log(row(cols));
  console.log(sep);
  for (const m of models) {
    const s = stats[m] || emptyStats();
    console.log(row([
      m,
      s.total,
      pct(s.agreed || 0, s.total),
      pct(s.disproved || 0, s.total),
      s.conflict || 0,
      s.unaddressed || 0,
      pct(s.avail_ok, s.avail_total),
      incCell(s),
    ]));
  }
}

const histNote = "accept% = agreed (fixed included) / all findings and dispr% = disproved / all findings;\n" +
  "every verdict source and model version pooled, so neither is precision or author agreement.";
if (models.length) {
  tableFor(all, "=== History: all-time ===", histNote);
  tableFor(win, "=== History: Last-" + WINDOW_N + "-PRs (window) ===", windowNote);
}

if (usageModels.length) {
  const uCols = ["model","est_prompt","est_compl","est_total","records"];
  const UW    = [22,      11,          10,          11,         8];
  const uRow  = cells => cells.map((c,i)=>String(c).padEnd(UW[i])).join("  ");
  console.log("\n=== Usage (estimated tokens — chars/4, NOT billed) ===");
  console.log(uRow(uCols));
  console.log(uCols.map((_,i)=>"-".repeat(UW[i])).join("  "));
  let cumTotal = 0, cumN = 0;
  for (const m of usageModels) {
    const u = usage[m];
    console.log(uRow([m, u.est_prompt, u.est_completion, u.est_total, u.n]));
    cumTotal += u.est_total; cumN += u.n;
  }
  console.log("cumulative: est_total=" + cumTotal + " over " + cumN + " critic call(s)");
}

const reasonCounts = {};
let hasReasons = false;
for (const r of filteredRecords) {
  if (r.kind === "avail" && r.model && r.reason) {
    hasReasons = true;
    const key = r.model + "\t" + r.reason;
    reasonCounts[key] = (reasonCounts[key] || 0) + 1;
  }
}
if (hasReasons) {
  const rCols = ["model","reason","count"];
  const RW    = [22,     16,      6];
  const rRow  = cells => cells.map((c,i)=>String(c).padEnd(RW[i])).join("  ");
  console.log("\n=== Unavailability breakdown ===");
  console.log(rRow(rCols));
  console.log(rCols.map((_,i)=>"-".repeat(RW[i])).join("  "));
  for (const key of Object.keys(reasonCounts).sort()) {
    const [m, reason] = key.split("\t");
    console.log(rRow([m, reason, reasonCounts[key]]));
  }
}
'
scores_rc=$?
count_args=()
[ -z "$SINCE" ] || count_args+=(--since "$SINCE")
[ -z "$UNTIL" ] || count_args+=(--until "$UNTIL")
node "$here/coderabbit-count.mjs" "${count_args[@]+"${count_args[@]}"}" || echo "cr-scores.sh: the CodeRabbit count failed" >&2
exit "$scores_rc"
