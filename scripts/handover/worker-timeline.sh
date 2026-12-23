#!/usr/bin/env bash
# scripts/handover/worker-timeline.sh
#
# Reconstruct a per-worker critical-path timeline from data that already exists:
#   - worker dispatches : claudex-sessions/*/meta.json
#                         (started_at = dispatch; meta.json mtime = exit/land stamp,
#                          since NO meta.json carries an explicit end timestamp —
#                          verified across every session; the file's mtime is the
#                          instant status flipped to a terminal value).
#   - gate renders      : <primary-checkout>/.git/cr-critic-scores.jsonl
#                         (CR ledger; avail/finding rows carry ts + head + model).
#   - chain-ledger stamps: the operator's luna chain-ledger markdown (some lines
#                          carry an ISO timestamp + an event tag).
#
# All three sources are READ-ONLY. This script never writes any of them.
#
# Usage:
#   scripts/handover/worker-timeline.sh <since-ts>
#     <since-ts>  ISO-8601 lower bound. UTC is assumed when no offset is given,
#                 so '2026-08-03T00:00' == '2026-08-03T00:00Z'. Events at or after
#                 this instant are shown.
#
# Output:
#   - A table, one row per event sorted by ts: ts · source · worker/branch · event ·
#     delta-from-previous.
#   - A summary block: total span, per-worker dispatch→land, gate-wait vs
#     gate-run where derivable, and a one-line wall-clock summary
#     (total worker time + % waiting).
#
# Source paths are env-overridable (see test-worker-timeline.sh):
#   WORKER_SESSION_TIMELINE_WORKER_CLAUDEX,
#   WORKER_SESSION_TIMELINE_CR_LEDGER, WORKER_SESSION_TIMELINE_CHAIN_LEDGER.
#
# Tooling: jq (JSONL field extraction) + node. node is the ONLY portable
# ISO-8601-with-offset / sub-second / file-mtime reader across Linux (GNU
# date) and macOS bash 3.2 (BSD date): `date -d` is GNU-only, `date -r` means
# different things on GNU vs BSD, `stat -c/-f` flags differ, and jq's fromdate
# rejects `+0200` offsets and sub-seconds. node is a hard repo dependency
# (the Jira CLI, lanes, etc.), so leaning on it costs no new assumption.
#
# bash 3.2-safe (macOS ships 3.2): no mapfile, no associative arrays.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/load-dotenv.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/load-dotenv.sh"
# shellcheck source=../lib/user-slug.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/user-slug.sh"
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/handover-path.sh"
# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/prim.sh" || exit 2
load_dotenv --root "$(_load_dotenv_primary_for "$SCRIPT_DIR/../..")" HANDOVER_DIR USER_SLUG

claudex_dir="${WORKER_SESSION_TIMELINE_WORKER_CLAUDEX:-}"
claudex_legacy=""
if [ -z "$claudex_dir" ]; then
  if [ -n "${BRIDGE_ROOT:-}" ]; then
    claudex_dir="$BRIDGE_ROOT/claudex-sessions"
  else
    claudex_dir="$HOME/.himmel/bridge/claudex-sessions"
    claudex_legacy="$HOME/.claude/handover/bridge/claudex-sessions"
  fi
fi
if [ -n "${WORKER_SESSION_TIMELINE_CHAIN_LEDGER:-}" ]; then
  chain_ledger="$WORKER_SESSION_TIMELINE_CHAIN_LEDGER"
elif handover_base=$(handover_root 2>/dev/null) && handover_slug=$(user_slug 2>/dev/null); then
  chain_ledger="$handover_base/$handover_slug/himmel/specs/plan/2026-07-28-chain-ledger.md"
else
  chain_ledger=""
fi

if [ -z "${WORKER_SESSION_TIMELINE_CR_LEDGER:-}" ]; then
  common_dir=$(git rev-parse --git-common-dir 2>/dev/null || printf '.git')
  case "$common_dir" in
    /*) : ;;
    *) common_dir="$PWD/$common_dir" ;;
  esac
  cr_ledger="$common_dir/cr-critic-scores.jsonl"
else
  cr_ledger="$WORKER_SESSION_TIMELINE_CR_LEDGER"
fi

usage() {
  cat >&2 <<EOF
Usage: $0 <since-ts>

Reconstruct a per-worker critical-path timeline.
  <since-ts>  ISO-8601 lower bound (UTC assumed when no offset), e.g.
              '2026-08-03T00:00'.

Env overrides: WORKER_SESSION_TIMELINE_WORKER_CLAUDEX,
               WORKER_SESSION_TIMELINE_CR_LEDGER, WORKER_SESSION_TIMELINE_CHAIN_LEDGER.
EOF
}

if [ "$#" -ne 1 ]; then
  usage
  exit 1
fi
since_raw="$1"

since_epoch=$(printf '%s' "$since_raw" | node -e '
  const s = require("fs").readFileSync(0, "utf8").trim();
  const dateOnly = /^\d{4}-\d{2}-\d{2}$/.test(s);
  const hasOffset = /[Zz]$|[+-]\d{2}:?\d{2}$/.test(s);
  const normalized = dateOnly ? s + "T00:00:00Z" : (hasOffset ? s : s + "Z");
  const ms = Date.parse(normalized);
  process.stdout.write(Number.isNaN(ms) ? "" : String(ms));
')
if [ -z "$since_epoch" ]; then
  printf 'ERROR: could not parse since-ts [%s] as ISO-8601.\n' "$since_raw" >&2
  usage
  exit 1
fi

tmp=$(tmpdir) || tmp=""
if [ -z "$tmp" ] || [ ! -d "$tmp" ]; then
  printf 'ERROR: mktemp failed (no temp dir created); aborting.\n' >&2
  exit 1
fi
trap 'rm -rf "$tmp"' EXIT
raw="$tmp/raw.tsv"
allnorm="$tmp/allnorm.tsv"
events="$tmp/events.tsv"

: > "$raw"

gather_workers() {
  node -e '
    const fs = require("fs");
    // "blocked" is a real terminal status (content-filter) emitted by
    // spawn-common.ts finalMeta alongside done/timeout/failed/capped; without it a
    // blocked session never gets a land row. "aborted" is NOT a finalMeta status.
    const TERM = new Set(["done","timeout","failed","capped","blocked"]);
    const dirs = process.argv.slice(1);
    for (const d of dirs){
      let names = [];
      try { names = fs.readdirSync(d); } catch (e) { continue; }   // missing dir -> skip
      for (const n of names){
        const p = d.replace(/\/$/, "") + "/" + n + "/meta.json";
        let j;
        try { j = JSON.parse(fs.readFileSync(p, "utf8")); } catch (e) { continue; }  // bad json -> skip
        if (!j.started_at) continue;
        const worker = j.shared_branch || j.task_name || n;
        const lane = j.lane || "?";
        const st = j.status || "?";
        process.stdout.write(j.started_at + "\tworker\t" + worker + "\tdispatch " + lane + " " + st + "\t" + n + "\n");
        if (TERM.has(st)){
          let iso;
          try { iso = fs.statSync(p).mtime.toISOString(); } catch (e) { iso = ""; }
          if (iso){
            const rc = ("exit_code" in j) ? (" rc=" + j.exit_code) : "";
            process.stdout.write(iso + "\tworker\t" + worker + "\tland " + st + rc + "\t" + n + "\n");
          }
        }
      }
    }
  ' -- "$claudex_dir" "$claudex_legacy"
}

gather_gate() {
  [ -f "$cr_ledger" ] || return 0
  jq -Rr '
    fromjson? |
    select(type == "object" and .ts) |
    "\(.ts)\tgate\t\((.branch//"chain") + "@" + ((.head//"-")[0:7]))\t" +
    ( if .kind == "avail"   then "avail "   + (.model//"")
      elif .kind == "finding" then "finding " + (.model//"") + " " + (.severity//"")
      elif .kind == "usage"  then "usage "   + (.model//"")
      else                             (.kind//"?") + " " + (.model//"") end ) + "\t-"
  ' "$cr_ledger" 2>/dev/null
}

gather_ledger() {
  [ -f "$chain_ledger" ] || return 0
  node -e '
    const fs = require("fs");
    const p = process.argv[1];
    let buf;
    try { buf = fs.readFileSync(p); } catch (e) { process.exit(0); }   // missing -> skip
    const text = buf.toString("utf8");                 // bad bytes -> replacement chars, ignored
    // optional fractional seconds then an optional offset; without the
    // (?:\.\d+)? clause a stamp like T13:40:00.5+02:00 captures truncated
    // before ".5+02:00", silently stripping the offset.
    const RE = /(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?)/;
    for (const line of text.split(/\r?\n/)){
      const m = line.match(RE);
      if (!m) continue;
      let prefix = line.slice(0, m.index).trim().replace(/\s+/g, " ");
      if (prefix.length > 40) prefix = prefix.slice(0, 37) + "...";
      process.stdout.write(m[1] + "\tledger\tchain\t" + prefix + "\t-\n");
    }
  ' "$chain_ledger"
}

w_claudex=0; w_gate=0; w_ledger=0; w_gate_malformed=0
{ [ -d "$claudex_dir" ] || { [ -n "$claudex_legacy" ] && [ -d "$claudex_legacy" ]; }; } && w_claudex=1
[ -f "$cr_ledger" ]   && w_gate=1
[ -f "$chain_ledger" ] && w_ledger=1

{ gather_workers; gather_gate; gather_ledger; } >> "$raw" 2>/dev/null
if [ "$w_gate" -eq 1 ]; then
  w_gate_malformed=$(jq -Rn '
    reduce inputs as $line (0;
      if $line == "" then .
      else (try ($line | fromjson) catch null) as $row |
        if $row == null or ($row | type) != "object" then . + 1 else . end
      end)
  ' "$cr_ledger" 2>/dev/null) || w_gate_malformed=0
fi

node -e '
  const fs = require("fs");
  const rows = [];
  for (const line of fs.readFileSync(0, "utf8").split(/\r?\n/)){
    if (line === "") continue;
    const c = line.split("\t");
    if (c.length < 5) continue;
    // Offset-less stamps parse as HOST-local while since_epoch normalizes
    // offset-less input to UTC — append Z so filtering and output agree. A
    // trailing z/Z (case-insensitive) or numeric offset is an existing designator.
    const ts = /[Zz]$|[+-]\d\d:?\d\d$/.test(c[0]) ? c[0] : c[0] + "Z";
    const ms = Date.parse(ts);
    if (Number.isNaN(ms)) continue;
    const iso = new Date(ms).toISOString().replace(/\.\d{3}Z$/, "Z");
    rows.push([ms, c[1], c[2], c[3], c[4], iso]);
  }
  rows.sort((a, b) => (a[0] - b[0]) || (a[1] < b[1] ? -1 : (a[1] > b[1] ? 1 : 0)));
  for (const r of rows) process.stdout.write(r.join("\t") + "\n");
' < "$raw" > "$allnorm"

node -e '
  const since = parseInt(process.argv[1], 10);   // epoch ms or NaN
  for (const line of require("fs").readFileSync(0, "utf8").split(/\r?\n/)){
    if (line === "") continue;
    const ep = Number(line.split("\t")[0]);
    if (Number.isNaN(since) || ep >= since) process.stdout.write(line + "\n");
  }
' "$since_epoch" < "$allnorm" > "$events"

fmtdur() {
  local ms=${1:-0}
  [ "$ms" -lt 0 ] && ms=0
  local s=$(( ms / 1000 ))
  local h=$(( s / 3600 ))
  local m=$(( (s % 3600) / 60 ))
  local sec=$(( s % 60 ))
  if [ "$h" -gt 0 ]; then printf '+%dh%02dm' "$h" "$m"
  elif [ "$m" -gt 0 ]; then printf '+%dm%02ds' "$m" "$sec"
  else printf '+%ds' "$sec"; fi
}

compact_ts() { printf '%s' "${1#????-}" | sed 's/T/ /; s/Z$//'; }

trunc() { local s="$1" w="${2:-28}"; local n=${#s}; if [ "$n" -gt "$w" ]; then printf '%s' "${s:0:$((w-1))}…"; else printf '%s' "$s"; fi; }

event_count=$(wc -l < "$events" | tr -d ' ')

agent_label=$(node "$SCRIPT_DIR/../lib/ui-names.mjs" label worker ${UI_NAMES_FILE:+--file "$UI_NAMES_FILE"}) || {
  printf 'ERROR: the UI glossary is unreadable or malformed; aborting.\n' >&2
  exit 2
}
agent_label_title="$(printf '%s' "${agent_label:0:1}" | tr '[:lower:]' '[:upper:]')${agent_label:1}"
agent_label_caps=$(printf '%s' "$agent_label" | tr '[:lower:]' '[:upper:]')

echo
echo "=== $agent_label_title timeline (since $(node -e 'process.stdout.write(new Date(Number(process.argv[1])).toISOString())' "$since_epoch")) ==="
echo "events: $event_count"
echo
if [ "$event_count" -gt 0 ]; then
  printf '%-15s  %-6s  %-28s  %-9s  %s\n' "TS(UTC)" "SOURCE" "$agent_label_caps/BRANCH" "DELTA" "EVENT"
  printf '%-15s  %-6s  %-28s  %-9s  %s\n' "-------" "------" "----------" "-----" "-----"
  prev=""
  while IFS=$'\t' read -r ep src worker ev _ ts; do
    if [ -z "$prev" ]; then delta="-"; else delta=$(fmtdur $(( ep - prev ))); fi
    printf '%-15s  %-6s  %-28s  %-9s  %s\n' "$(compact_ts "$ts")" "$src" "$(trunc "$worker" 28)" "$delta" "$(trunc "$ev" 60)"
    prev="$ep"
  done < "$events"
else
  echo "(no events in window)"
fi

echo
echo "=== Summary ==="

gap=""
[ "$w_claudex" -eq 0 ] && gap="${gap}  - worker(claudex) dir missing: $claudex_dir"$'\n'
[ "$w_gate" -eq 0 ]    && gap="${gap}  - CR ledger missing: $cr_ledger"$'\n'
[ "$w_gate_malformed" -gt 0 ] && gap="${gap}  - CR ledger malformed rows skipped: $w_gate_malformed"$'\n'
if [ "$w_ledger" -eq 0 ]; then
  if [ -n "$chain_ledger" ]; then
    gap="${gap}  - chain ledger missing: $chain_ledger"$'\n'
  else
    gap="${gap}  - chain ledger unresolved via handover_root"$'\n'
  fi
fi
if [ -n "$gap" ]; then
  echo "sources:"
  printf '%s' "$gap"
fi

# shellcheck disable=SC2016
node -e '
  const fs = require("fs");
  const since = parseInt(process.argv[1], 10);   // epoch ms (window lower bound)
  const inWin = (ms) => Number.isNaN(since) || ms >= since;
  // branch name = label with the appended "@<head>" suffix stripped. Split on
  // the LAST '@' (the head is the trailing hex token) so a branch name that
  // itself contains '@' is not truncated.
  const branch = (worker) => { const i = worker.lastIndexOf("@"); return i < 0 ? worker : worker.slice(0, i); };
  const rows = [];
  for (const line of fs.readFileSync(0, "utf8").split(/\r?\n/)){
    if (line === "") continue;
    const c = line.split("\t");
    if (c.length < 6) continue;
    rows.push({ ms: Number(c[0]), src: c[1], worker: c[2], ev: c[3], session: c[4], iso: c[5] });
  }
  const fmt = (ms) => {
    let s = Math.floor(ms/1000), neg = s < 0; if (neg) s = -s;
    const h = Math.floor(s/3600), m = Math.floor((s%3600)/60), sec = s%60;
    let out = h>0 ? `${h}h${String(m).padStart(2,"0")}m` : (m>0 ? `${m}m${String(sec).padStart(2,"0")}s` : `${sec}s`);
    return (neg?"-":"") + out;
  };
  // Window bounds come from IN-WINDOW rows (the displayed table). Pairing reads
  // the unfiltered set so a pre-window dispatch that lands in-window is no longer
  // dropped.
  const win = rows.filter(r => inWin(r.ms));
  if (win.length === 0){ process.stdout.write("(no events — nothing to summarize)\n"); process.exit(0); }

  const min = win[0].ms, max = win[win.length-1].ms;
  const span = max - min;

  // Per-worker dispatch→land: pair by bridge session, never by shared branch.
  const sessions = new Map();   // session -> { worker, disp:{ms,ev}, land:{ms,ev} }
  for (const r of rows){
    if (r.src !== "worker") continue;
    const isDisp = r.ev.startsWith("dispatch");
    const isLand = r.ev.startsWith("land");
    if (!isDisp && !isLand) continue;
    if (!sessions.has(r.session)) sessions.set(r.session, { worker: r.worker });
    const o = sessions.get(r.session);
    if (isDisp && !o.disp) o.disp = r;
    if (isLand) o.land = r;
  }

  // Worker busy UNION (merge overlapping dispatch→land intervals) for % waiting.
  // A pair contributes only when it LANDS in-window; its interval is clamped to
  // the window so a pre-window dispatch counts only its in-window busy time.
  const iv = [];
  for (const o of sessions.values()){
    if (!(o.disp && o.land && inWin(o.land.ms))) continue;
    const a = Math.max(Math.min(o.disp.ms, o.land.ms), since);
    const b = Math.min(Math.max(o.disp.ms, o.land.ms), max);
    if (b >= a) iv.push([a, b]);
  }
  iv.sort((x,y) => x[0]-y[0]);
  let union = 0;
  if (iv.length){
    let [lo, hi] = iv[0];
    for (let i = 1; i < iv.length; i++){
      const [a, b] = iv[i];
      if (a <= hi) hi = Math.max(hi, b);
      else { union += hi - lo; lo = a; hi = b; }
    }
    union += hi - lo;
  }

  // Per-branch gate run (last-first ts) + gate wait (first gate - dispatch of
  // the same worker, when a worker dispatched that branch).
  const gate = new Map();   // branch -> [firstMs, lastMs]
  for (const r of rows){
    if (r.src !== "gate" || !inWin(r.ms)) continue;
    const br = branch(r.worker);
    if (!gate.has(br)) gate.set(br, [r.ms, r.ms]);
    else { const g = gate.get(br); g[0] = Math.min(g[0], r.ms); g[1] = Math.max(g[1], r.ms); }
  }

  // total span (event count = in-window rows, matching the displayed table)
  process.stdout.write(`total span: ${fmt(span)}  (${win.length} events, ${min}..${max})\n`);

  // per-worker dispatch->land. A session is shown when it lands in-window (its
  // dispatch may predate the window — marked "dispatched pre-window") or was
  // dispatched in-window and has not landed yet (still running).
  process.stdout.write(`\n${process.argv[2]} dispatch→land:\n`);
  let anyWorker = false;
  for (const [session, o] of sessions){
    if (!o.disp) continue;
    const landInWin = o.land && inWin(o.land.ms);
    if (!landInWin && !inWin(o.disp.ms)) continue;   // nothing in-window for this session
    anyWorker = true;
    const tag = (o.disp.ms < since) ? " (dispatched pre-window)" : "";
    const land = o.land ? `${fmt(o.land.ms - o.disp.ms)} (land ${o.land.ev.replace(/^land /,"")})${tag}` : "(never landed — still running or aborted)";
    const label = `${o.worker} [${session}]`;
    const name = label.length > 34 ? label.slice(0,33)+"…" : label;
    process.stdout.write(`  ${name.padEnd(34)} ${land}\n`);
  }
  if (!anyWorker) process.stdout.write("  (no worker dispatches in window)\n");

  // gate run per branch + derivable wait
  process.stdout.write("\ngate run per branch (first→last critic event):\n");
  if (gate.size === 0){
    process.stdout.write("  (no gate events in window)\n");
  } else {
    // order branches by first-gate ts
    const order = [...gate.entries()].sort((x,y) => x[1][0]-y[1][0]);
    for (const [br, g] of order){
      const run = fmt(g[1] - g[0]);
      // wait = first gate - earliest worker dispatch of that same branch
      // A worker row is the RAW shared_branch (no @<head> suffix), so compare it
      // as-is; only gate labels carry the suffix branch() strips.
      let waitStr = "n/a";
      let best = null;
      for (const o of sessions.values()) if (o.disp && o.worker === br && (!best || o.disp.ms < best)) best = o.disp.ms;
      if (best !== null) waitStr = fmt(g[0] - best);
      const name = br.length > 34 ? br.slice(0,33)+"…" : br;
      process.stdout.write(`  ${name.padEnd(34)} run=${run.padEnd(8)} wait-to-first=${waitStr}\n`);
    }
  }

  // one-line wall-clock summary
  const pctWaiting = span > 0 ? Math.max(0, Math.min(100, ((span - union) / span) * 100)) : 0;
  process.stdout.write(`\nwall-clock: total ${fmt(span)}, worker-active ${fmt(union)} (${(100-pctWaiting).toFixed(0)}% of span), waiting ${pctWaiting.toFixed(0)}%\n`);
' "$since_epoch" "$agent_label" < "$allnorm"

exit 0
