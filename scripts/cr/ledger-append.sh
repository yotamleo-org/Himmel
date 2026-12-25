#!/usr/bin/env bash
# scripts/cr/ledger-append.sh — deduped JSONL writer for the CR critic ledger.
# Findings dedup on (head,finding_id); usage dedups on
# (head,model). `avail` dedups on (head,model) too, but MONOTONE-SUPERSEDES
# rather than flatly deduping: a critic that times out on run 1
# and succeeds on run 2 at the same head used to have its run-2 `ok` silently
# dropped by the dedup, permanently wedging clear-cr-marker's gate 3 at that
# SHA. unavailable -> ok is now appended as a real improvement; an identical
# repeat stays a quiet no-op; ok -> unavailable (a downgrade that could dodge a
# real blocker) is refused/dropped, same as a plain duplicate. See the avail
# branch below for the transition logic. The `usage` kind records an ESTIMATED token count
# (chars/4 of the prompt+response) for the paid codex critic — hermes does not
# expose real usage through the one-shot chokepoint, so this is a cost SIGNAL,
# not a billed figure (every usage record carries "estimated":true).
# `attempt`: per-attempt timing for a critic invocation (the
# primary try AND each fallback candidate) — NEVER deduped, so a retried
# member leaves one row per try, letting a reader correlate timeout clusters
# with a peak-usage window (e.g. z.ai peak-hours throttling) instead of only
# seeing the final `avail` verdict. --status is ok|timeout|error|skipped (skipped:
# the member declined to run, a clean no-op, not a failure); --attempt is
# the 1-based try number; --duration-secs is the measured wall-clock elapsed.
# --reason/--detail: OPTIONAL failure-classification capture,
# mainly for `avail --status unavailable` records so cr-scores.sh can report
# WHY a critic was down. Additive + back-compat: omitted -> the fields are
# ABSENT from the JSON (never emitted as empty strings), so every pre-existing
# caller and the dedup key (unchanged) are byte-for-byte unaffected.
# --text: OPTIONAL one-line prose for a `finding` row — the
# panel's own rendered bullet, so an unadjudicated finding is still legible
# once the panel transcript is gone (previously the ledger recorded only
# id/severity/file/line/verdict, no claim text). Additive + back-compat, same
# posture as --reason/--detail: omitted -> ABSENT from the JSON, never an
# empty string, so every pre-existing row and caller is unaffected.
# --deferred-to: an honestly-recorded crit/imp finding that is
# out-of-diff / pre-existing / out-of-scope used to have only two mechanical
# exits at clear-cr-marker gate 4 — downgrade it to `sug`, or claim `disproved`.
# Both are lies, so the gate actively pushed an honest session toward
# mis-recording. `--verdict deferred --deferred-to <TICKET> --reason <text>`
# is the third, truthful exit: the finding stands, it is tracked, and the
# branch proceeds. The gate REQUIRES both the ticket key and the reason, so a
# bare "deferred" cannot become a free pass.
#
# `amend`: the ledger is append-only and had no way to correct a
# record. A finding logged at the wrong severity or keyed to the wrong head
# permanently wedged a branch — clear-cr-marker refuses, the CR-marker hook
# hard-blocks `gh pr create`, and the session cannot fix it (a ledger-rewrite
# script is classifier-denied as gate tampering; Edit is refused because the
# ledger lives under the PRIMARY checkout's .git/).
# `amend` appends a SUPERSEDE record rather than rewriting a line, so the
# ledger stays append-only and the correction is itself auditable.
#
# `delegation`: the /pr-check trusted-anchor entry point
# (scripts/cr/pr-check-context.sh) logs one row here every time it hands
# execution off to the reviewed branch's own copy of itself (branch
# self-review of a scripts/cr/-touching diff, moved out of the runbook fence
# and into the script - see that file's header). NEVER deduped - same posture
# as `attempt` - a delegation is a per-run EVENT, not a property of the
# (head, model) pair, so a re-run at the same head appends its own row rather
# than colliding with a prior one. Reuses the existing --branch/--head flags,
# plus --reason (why: the diff touches scripts/cr/) and --detail (which
# anchor, which branch copy) rather than inventing new ones.
#
# `score`: one row per COMPLETED critic run — the verdict counts
# (--critical/--important/--suggestions, plus --dropped citation-guard drops)
# and --raw-path, the durable copy of the critic's raw response. A clean 0/0/0
# verdict used to leave neither a raw artifact nor any row, so the one verdict
# that can carry the merge gate alone had nothing behind it; the row makes a
# 0-finding verdict distinguishable from a run that never happened (a failed or
# unavailable run writes no `score` row — its `avail` row says why). NEVER
# deduped, same posture as `attempt`: each run owns its own raw file. Readers
# key on `kind`, so the row is ignored by every gate/scorecard reader.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2
_kf_default="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/known-findings.json"
kind="${1:-}"; shift || true
la_kinds="finding avail usage amend rekey attempt delegation score ci-red-unlock preflight blast comments disposition dependabot-go round-scope impacted security-audit lineage pair loop-stop suggestion-check station-import"
reason_codes=("scope-creep:disproved,deferred,pushback" "by-design:disproved,pushback" "pre-existing:deferred,disproved" "wrong:disproved,pushback" "duplicate:disproved,deferred,pushback" "polish:deferred" "post-cap:deferred" "dismissed-unverified:disproved")
case "$kind" in *[!a-z-]*) _kind_chk="" ;; *) _kind_chk="$kind" ;; esac
case " $la_kinds batch " in
  *" $_kind_chk "*) ;;
  *) echo "ledger-append.sh: kind must be ${la_kinds// /|}|batch" >&2; exit 2;;
esac

branch="" caller_branch="" head="" model="" responding_model="" id="" severity="" file="" line="" verdict="" status="" artifact="diff" perspective="off"
prompt_chars="" response_chars="" reason="" detail="" deferred_to="" fu_class="" fu_why="" set_pairs="" attempt_num="" duration_secs="" batch_file="" text=""
round="" disposition_round="" hit_pairs=""
crit_n="" imp_n="" sug_n="" dropped_n="" raw_path="" effort=""
target_head="" disposition="" source="" attest="" pr="" mac=""
scope="" base_sha="" from_sha="" impacted_n="" unverdicted_n="" skip_n="" rc_n="" hard="-" critic_exit="" persp_sha="" report="" report_sha=""
local_pass_file="" ruled_skip_file="" count_n="" rekey_mode=0
suites_blob="" list_mb="" lister_id="" ops_file="" lineage_kind="" family="" actor=""
reason_code="" stop_kind="" size0_n="" size_n="" ratio_v="" key_v="" heads_v=""
bundle_file="" run_id="" dispatch_sha="" pair_result="" pair_base="" diff_sha="" ctx_sha="" slot_sha="" authors_csv="" first_j="" second_j="" floor_j="" cands_j="" verify_j="" paid_j=""
while [ $# -gt 0 ]; do case "$1" in
  --branch) branch="$2"; shift 2;; --head) head="$2"; shift 2;;
  --model) model="$2"; shift 2;; --responding-model) responding_model="$2"; shift 2;;
  --id) id="$2"; shift 2;;
  --severity) severity="$2"; shift 2;; --file) file="$2"; shift 2;;
  --line) line="$2"; shift 2;; --verdict) verdict="$2"; shift 2;;
  --status) status="$2"; shift 2;;
  --artifact) artifact="$2"; shift 2;; --perspective) perspective="$2"; shift 2;;
  --prompt-chars) prompt_chars="$2"; shift 2;; --response-chars) response_chars="$2"; shift 2;;
  --reason) reason="$2"; shift 2;; --detail) detail="$2"; shift 2;;
  --deferred-to) deferred_to="$2"; shift 2;;
  --reason-code) reason_code="$2"; shift 2;;
  --stop) stop_kind="$2"; shift 2;; --size0) size0_n="$2"; shift 2;; --size) size_n="$2"; shift 2;;
  --ratio) ratio_v="$2"; shift 2;; --key) key_v="$2"; shift 2;; --heads) heads_v="$2"; shift 2;;
  --fu-class) fu_class="$2"; shift 2;;
  --fu-why) fu_why="$2"; shift 2;;
  --text) text="$2"; shift 2;;
  --round) round="$2"; shift 2;;
  --disposition-round) disposition_round="$2"; shift 2;;
  --critical) crit_n="$2"; shift 2;; --important) imp_n="$2"; shift 2;;
  --suggestions) sug_n="$2"; shift 2;; --dropped) dropped_n="$2"; shift 2;;
  --raw-path) raw_path="$2"; shift 2;;
  --effort) effort="$2"; shift 2;;
  --set) set_pairs="$set_pairs$2"$'\n'; shift 2;;
  --hit) hit_pairs="$hit_pairs$2"$'\n'; shift 2;;
  --attempt) attempt_num="$2"; shift 2;; --duration-secs) duration_secs="$2"; shift 2;;
  --batch-file) batch_file="$2"; shift 2;;
  --ops-file) [ -n "${2:-}" ] || { echo "ledger-append.sh: --ops-file requires a path" >&2; exit 2; }
    ops_file="$2"; shift 2;;
  --target-head) target_head="$2"; shift 2;; --disposition) disposition="$2"; shift 2;;
  --source) source="$2"; shift 2;; --attest) attest="$2"; shift 2;;
  --kind-of|--family|--actor)
    if [ "$kind" != lineage ] || [ "$#" -lt 2 ]; then
      echo "ledger-append.sh: $1 requires a value and the lineage kind" >&2
      exit 2
    fi
    case "$1" in --kind-of) lineage_kind="$2" ;; --family) family="$2" ;; --actor) actor="$2" ;; esac
    shift 2;;
  --run|--dispatch|--result|--base|--diff-sha256|--context-sha256|--slot-sha256|--authors|--first|--second|--floor|--candidates|--verify|--paid-calls)
    if [ "$#" -lt 2 ] || { [ "$kind" != pair ] && { [ "$kind" != attempt ] || { [ "$1" != --run ] && [ "$1" != --dispatch ]; }; } && { [ "$kind" != loop-stop ] || [ "$1" != --floor ]; }; }; then
      echo "ledger-append.sh: $1 requires a value and the pair kind (the attempt kind takes --run and --dispatch)" >&2
      exit 2
    fi
    case "$1" in
      --run) run_id="$2" ;; --dispatch) dispatch_sha="$2" ;; --result) pair_result="$2" ;; --base) pair_base="$2" ;;
      --diff-sha256) diff_sha="$2" ;; --context-sha256) ctx_sha="$2" ;; --slot-sha256) slot_sha="$2" ;;
      --authors) authors_csv="$2" ;; --first) first_j="$2" ;; --second) second_j="$2" ;; --floor) floor_j="$2" ;;
      --candidates) cands_j="$2" ;; --verify) verify_j="$2" ;; --paid-calls) paid_j="$2" ;;
    esac
    shift 2;;
  --bundle)
    if [ "$kind" != station-import ] || [ "$#" -lt 2 ]; then
      echo "ledger-append.sh: --bundle requires a value and the station-import kind" >&2; exit 2
    fi
    bundle_file="$2"; shift 2;;
  --pr) pr="$2"; shift 2;; --mac) mac="$2"; shift 2;;
  --scope) scope="$2"; shift 2;; --base-sha) base_sha="$2"; shift 2;; --from) from_sha="$2"; shift 2;;
  --impacted) impacted_n="$2"; shift 2;; --unverdicted) unverdicted_n="$2"; shift 2;;
  --skip) skip_n="$2"; shift 2;; --rc) rc_n="$2"; shift 2;;
  --local-pass-file) local_pass_file="$2"; shift 2;; --ruled-skip-file) ruled_skip_file="$2"; shift 2;;
  --suites-blob) suites_blob="$2"; shift 2;; --mb) list_mb="$2"; shift 2;; --lister) lister_id="$2"; shift 2;;
  --hard) hard="$2"; shift 2;; --critical-n) crit_n="$2"; shift 2;;
  --important-n) imp_n="$2"; shift 2;; --dropped-n) dropped_n="$2"; shift 2;;
  --critic-exit) critic_exit="$2"; shift 2;; --perspective-sha256) persp_sha="$2"; shift 2;;
  --report) report="$2"; shift 2;; --report-sha256) report_sha="$2"; shift 2;;
  --count) count_n="$2"; shift 2;;
  *) echo "ledger-append.sh: unknown $1" >&2; exit 2;;
esac; done

if [ "$kind" = station-import ]; then
  [ -n "$bundle_file" ] || { echo "ledger-append.sh: station-import requires --bundle <file>" >&2; exit 2; }
  ledger="${CR_LEDGER:-}"
  if [ -z "$ledger" ]; then
    common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 2
    ledger="$common/cr-critic-scores.jsonl"
  fi
  exec node "${_kf_default%/*}/claude-floor.mjs" station-import "$bundle_file" "$ledger"
fi

STATION=""
case "$kind" in
  suggestion-check|station-import|batch) ;;
  *) STATION="$(node "${_kf_default%/*}/../lib/station-id.cjs" id)" || {
       echo "ledger-append.sh: cannot resolve this station's id - NOTHING was written" >&2; exit 2; } ;;
esac
export STATION

if [ "$kind" = lineage ]; then
  git check-ref-format "refs/heads/$branch" >/dev/null &&
    [ -n "$source" ] && [[ "$source" != *[[:cntrl:]]* ]] || {
    echo "ledger-append.sh: lineage requires a valid --branch and --source" >&2
    exit 2
  }
  case "$lineage_kind:$actor:$model" in
    model:launcher:?*|model:sweep:?*|model:chief:?*|void:chief:?*|none:chief:) ;;
    *) echo "ledger-append.sh: invalid lineage kind, actor or model" >&2; exit 2 ;;
  esac
  common=""
  if [ -z "${CR_LEDGER:-}" ]; then
    common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 2
  fi
  LEDGER="${CR_LEDGER:-$common/cr-critic-scores.jsonl}" \
    FAMILY_MODULE="${_kf_default%/*}/../lib/model-family.cjs" AMEND_AUTH="${_kf_default%/*}/ledger-amend-auth.js" \
    BRANCH="$branch" KIND_OF="$lineage_kind" FAMILY="$family" MODEL="$model" SOURCE="$source" ACTOR="$actor" node -e '
    const fs = require("node:fs"), e = process.env;
    const { signLineage } = require(e.AMEND_AUTH);
    const { familyOf } = require(e.FAMILY_MODULE);
    const want = familyOf(e.MODEL) || "unknown";
    if (e.FAMILY !== want) {
      console.error("ledger-append.sh: lineage --family must match the model");
      process.exit(2);
    }
    const row = signLineage({ kind: "lineage", branch: e.BRANCH, kind_of: e.KIND_OF,
      family: e.FAMILY, model: e.MODEL, source: e.SOURCE, actor: e.ACTOR, station_id: e.STATION });
    if (!row) {
      console.error("ledger-append.sh: lineage cannot be signed (no readable GO key)");
      process.exit(14);
    }
    fs.appendFileSync(e.LEDGER, JSON.stringify(row) + "\n");
    process.stdout.write(JSON.stringify(row) + "\n");
  '
  exit $?
fi

if [ "$kind" = pair ]; then
  _pr_die() { echo "ledger-append.sh: pair $1 - NOTHING was written" >&2; exit 2; }
  _pr_hex() { LC_ALL=C expr "$2" : "^[0-9a-f]\{$1\}\$" >/dev/null 2>&1; }
  pair_hit="${hit_pairs%$'\n'}"; pair_hit="${pair_hit##*$'\n'}"
  { [ -n "$branch" ] && git check-ref-format "refs/heads/$branch" >/dev/null 2>&1; } || _pr_die "needs a valid --branch"
  _pr_hex 40 "$head" || _pr_die "--head must be a full 40-hex sha (got '$head')"
  _pr_hex 32 "$run_id" || _pr_die "--run must be 32 hex (got '$run_id')"
  case "$scope" in blast|trust|refused) ;; *) _pr_die "--scope must be blast|trust|refused (got '$scope')" ;; esac
  case "$pair_result" in met|degraded|incomplete) ;; *) _pr_die "--result must be met|degraded|incomplete (got '$pair_result')" ;; esac
  [ -z "$pair_base" ] || _pr_hex 40 "$pair_base" || _pr_die "--base must be a full 40-hex sha (got '$pair_base')"
  for _pr_d in "--diff-sha256:$diff_sha" "--context-sha256:$ctx_sha" "--slot-sha256:$slot_sha"; do
    [ -z "${_pr_d#*:}" ] || _pr_hex 64 "${_pr_d#*:}" || _pr_die "${_pr_d%%:*} must be 64 hex (got '${_pr_d#*:}')"
  done
  case "$pair_result" in
    incomplete)
      case "$reason" in
        no-base|inputs-changed|pair-row-disabled|none-accepted|unfinished|config-error) ;;
        *) _pr_die "--reason must be no-base|inputs-changed|pair-row-disabled|none-accepted|unfinished|config-error for an incomplete record (got '$reason')" ;;
      esac ;;
    met|degraded)
      for _pr_f in "--hit:$pair_hit" "--base:$pair_base" "--diff-sha256:$diff_sha" "--context-sha256:$ctx_sha" "--slot-sha256:$slot_sha" \
                   "--authors:$authors_csv" "--candidates:$cands_j" "--verify:$verify_j" "--paid-calls:$paid_j"; do
        [ -n "${_pr_f#*:}" ] || _pr_die "a $pair_result row needs ${_pr_f%%:*}"
      done
      if [ "$pair_result" = met ]; then
        [ -n "$first_j" ] || _pr_die "a met row needs --first"
        [ -n "$second_j" ] || _pr_die "a met row needs --second"
      else
        [ -z "$second_j" ] || _pr_die "a degraded row takes no --second"
        case "$reason" in
          one-family|members-failed) [ -n "$first_j" ] || _pr_die "a degraded $reason row needs --first" ;;
          floor-only) [ -n "$floor_j" ] || _pr_die "a degraded floor-only row needs --floor" ;;
          *) _pr_die "--reason must be one-family|members-failed|floor-only for a degraded row (got '$reason')" ;;
        esac
      fi ;;
  esac
  case "$pair_hit" in *[[:cntrl:]]*) _pr_die "--hit holds a control character" ;; esac
  common=""
  if [ -z "${CR_LEDGER:-}" ]; then
    common=$(git rev-parse --path-format=absolute --git-common-dir) || exit 2
  fi
  LEDGER="${CR_LEDGER:-$common/cr-critic-scores.jsonl}" BRANCH="$branch" HEAD_="$head" RUN="$run_id" SCOPE="$scope" HIT="$pair_hit" \
    BASE="$pair_base" DIFF="$diff_sha" CTX="$ctx_sha" SLOT="$slot_sha" AUTHORS="$authors_csv" FIRST="$first_j" SECOND="$second_j" \
    FLOOR="$floor_j" CANDS="$cands_j" VERIFY="$verify_j" PAID="$paid_j" RESULT="$pair_result" REASON="$reason" node -e '
    const fs = require("node:fs"), e = process.env;
    const die = (m) => { console.error("ledger-append.sh: pair " + m + " - NOTHING was written"); process.exit(2); };
    const json = (flag, text, ok, what) => {
      if (text === "") return undefined;
      let v;
      try { v = JSON.parse(text); } catch { die(flag + " is not valid JSON"); }
      if (!ok(v)) die(flag + " must be " + what);
      return v;
    };
    const member = (v) => v !== null && typeof v === "object" && !Array.isArray(v) && typeof v.slug === "string" && v.slug !== "";
    const row = { kind: "pair", ts: new Date().toISOString().replace(/\.\d+Z$/, "Z"), branch: e.BRANCH, head: e.HEAD_,
      run: e.RUN, scope: e.SCOPE };
    const set = (k, v) => { if (v !== undefined && v !== "") row[k] = v; };
    set("hit", e.HIT); set("base", e.BASE); set("diff_sha256", e.DIFF); set("context_sha256", e.CTX); set("slot_sha256", e.SLOT);
    if (e.AUTHORS !== "") {
      const a = e.AUTHORS.split(",");
      if (a.some((x) => !/^[A-Za-z0-9._-]+$/.test(x))) die("--authors must be a comma list of family names");
      row.authors = a;
    }
    set("first", json("--first", e.FIRST, member, "an object with a slug"));
    set("second", json("--second", e.SECOND, member, "an object with a slug"));
    set("floor", json("--floor", e.FLOOR, member, "an object with a slug"));
    set("candidates", json("--candidates", e.CANDS, Array.isArray, "a JSON array"));
    set("verify", json("--verify", e.VERIFY, (v) => v !== null && typeof v === "object", "a JSON array or object"));
    set("paid_calls", json("--paid-calls", e.PAID, (v) => v !== null && typeof v === "object", "a JSON object or array"));
    row.result = e.RESULT;
    set("reason", e.REASON);
    row.station_id = e.STATION;
    fs.appendFileSync(e.LEDGER, JSON.stringify(row) + "\n");
    process.stdout.write(JSON.stringify(row) + "\n");
  '
  exit $?
fi

if [ "$kind" = "batch" ]; then
  [ -n "$ops_file" ] || { echo "ledger-append.sh: batch requires --ops-file <path> (one JSON array of argv strings per line)" >&2; exit 2; }
  [ -f "$ops_file" ] && [ ! -L "$ops_file" ] || { echo "ledger-append.sh: --ops-file '$ops_file' is not a regular file" >&2; exit 2; }
  OPS_KINDS="${la_kinds% station-import}" OPS_FILE="$ops_file" SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")" node - <<'JS'
const fs = require("fs"), cp = require("child_process"), e = process.env;
let text;
try { text = fs.readFileSync(e.OPS_FILE, "utf8"); } catch (_) {
  console.error("ledger-append.sh: --ops-file '" + e.OPS_FILE + "' is not readable"); process.exit(2);
}
const rows = [];
const kinds = new Set(e.OPS_KINDS.split(" "));
text.split("\n").forEach((ln, i) => {
  if (!ln.trim()) return;
  let a = null;
  try { a = JSON.parse(ln); } catch (_) { a = null; }
  if (!Array.isArray(a) || a.length < 1 || !a.every((x) => typeof x === "string" && !x.includes("\0")) || !kinds.has(a[0])) {
    console.error("ledger-append.sh: malformed batch row at line " + (i + 1) + " (want a JSON array of strings that starts with a ledger kind other than batch) - NOTHING was written");
    process.exit(2);
  }
  rows.push({ n: i + 1, a });
});
if (!rows.length) { console.error("ledger-append.sh: --ops-file holds no rows - NOTHING was written"); process.exit(2); }
let first = 0, failed = 0;
for (const r of rows) {
  const p = cp.spawnSync("bash", [e.SELF, ...r.a], { stdio: "inherit" });
  const rc = p.status === null ? 1 : p.status;
  if (rc !== 0) {
    failed++; if (!first) first = rc;
    console.error("ledger-append.sh: batch row " + r.n + " (" + r.a[0] + ") exited rc=" + rc);
  }
}
console.log("ledger-append.sh: batch ran " + rows.length + " row(s), " + failed + " failed");
process.exit(first);
JS
  exit $?
fi

[ -z "$ops_file" ] || { echo "ledger-append.sh: --ops-file is only supported for the batch kind" >&2; exit 2; }

if [ "$kind" = "rekey" ]; then
  rekey_usage="usage: ledger-append.sh rekey --head <sha> --id <finding-id> --line <token> [--file <path>] --reason <text> [--branch <b>]"
  [ -n "$head" ] || { echo "ledger-append.sh: rekey requires --head (the head the finding row is recorded at). $rekey_usage" >&2; exit 2; }
  [ -n "$id" ]   || { echo "ledger-append.sh: rekey requires --id. $rekey_usage" >&2; exit 2; }
  [ -n "$reason" ] || { echo "ledger-append.sh: rekey requires --reason (why the original token was wrong). $rekey_usage" >&2; exit 2; }
  [ -z "$set_pairs" ] || { echo "ledger-append.sh: rekey takes no --set. $rekey_usage" >&2; exit 2; }
  case "$line" in ""|*[!0-9-]*|-*|*-|*-*-*) _line_ok=0;; *) _line_ok=1;; esac
  [ "$_line_ok" = 1 ] || { echo "ledger-append.sh: rekey --line must be a line or range token like 1331 or 1331-1340 (got '$line'). $rekey_usage" >&2; exit 2; }
  case "$file" in
    *[[:cntrl:]]*) echo "ledger-append.sh: rekey --file holds a control character - NOTHING was written" >&2; exit 2;;
  esac
  set_pairs="rekey=true"$'\n'"line=$line"$'\n'
  [ -z "$file" ] || set_pairs="${set_pairs}file=$file"$'\n'
  rekey_mode=1
  kind=amend
fi

if [ -n "$batch_file" ]; then
  [ "$kind" = "finding" ] || { echo "ledger-append.sh: --batch-file is only supported for the finding kind" >&2; exit 2; }
  [ -f "$batch_file" ] || { echo "ledger-append.sh: --batch-file '$batch_file' not found" >&2; exit 2; }
fi

raw_head="$head"

normalize_head_arg() {
  local _label="$1" _value="$2" _full
  [ -n "$_value" ] || { printf '%s' "$_value"; return 0; }
  case "$_value" in *[!0-9a-fA-F]*) printf '%s' "$_value"; return 0 ;; esac
  [ "${#_value}" -lt 40 ] || { printf '%s' "$_value"; return 0; }
  _full=$(git rev-parse --verify "$_value^{commit}" 2>/dev/null) || {
    echo "ledger-append.sh: $_label '$_value' is an abbreviated SHA but does not resolve to exactly one commit; refusing to write an unresolvable ledger key." >&2
    return 2
  }
  printf '%s' "$_full"
}

if [ -n "$head" ]; then
  if [ "$kind" = "amend" ]; then
    head=$(normalize_head_arg "--head" "$head" 2>/dev/null) || head="$raw_head"
  else
    head=$(normalize_head_arg "--head" "$head")
    _nh_rc=$?
    [ "$_nh_rc" -eq 0 ] || exit "$_nh_rc"
  fi
fi

case "$artifact" in
  diff|spec|plan) ;;
  pair-verify) [ "$kind" = usage ] || { echo "ledger-append.sh: --artifact must be diff|spec|plan (pair-verify is for usage rows only)" >&2; exit 2; } ;;
  *) echo "ledger-append.sh: --artifact must be diff|spec|plan" >&2; exit 2;;
esac
case "$perspective" in on|off) ;; *) echo "ledger-append.sh: --perspective must be on|off" >&2; exit 2;; esac
for _round_value in "$round" "$disposition_round"; do
  if [ -n "$_round_value" ] && ! expr "$_round_value" : '^[1-9][0-9]*$' >/dev/null 2>&1; then
    echo "ledger-append.sh: --round/--disposition-round must be positive integers (got '$_round_value')" >&2
    exit 2
  fi
done

if [ "$kind" = "amend" ] && [ -z "$disposition_round" ] &&
   expr "${CR_REVIEW_ROUND:-}" : '^[1-9][0-9]*$' >/dev/null 2>&1; then
  disposition_round="$CR_REVIEW_ROUND"
fi

if [ -n "$reason_code" ] && { [ "$kind" != finding ] || [ -n "$batch_file" ]; }; then
  echo "ledger-append.sh: --reason-code applies to a single finding row (amend takes --set reason_code=, a batch row carries reason_code) - NOTHING was written" >&2
  exit 2
fi

valid_ticket() { printf '%s' "$1" | grep -qE '^[A-Z][A-Z0-9]*-[0-9]+$'; }
if [ -n "$deferred_to" ] && ! valid_ticket "$deferred_to"; then
  echo "ledger-append.sh: --deferred-to must be a ticket key like PROJ-123 (got '$deferred_to')" >&2
  exit 2
fi

valid_fu_class() { case "$1" in escape|hardening|polish) return 0;; *) return 1;; esac; }
valid_fu_why() { case "$1" in unseen-failure|no-check|vacuous-check|no-recovery|silent-rot) return 0;; *) return 1;; esac; }
valid_class() { [[ "$1" =~ ^(new:)?[a-z0-9][a-z0-9-]*$ ]]; }
if [ -n "$fu_class" ] && ! valid_fu_class "$fu_class"; then
  echo "ledger-append.sh: --fu-class must be escape|hardening|polish (got '$fu_class')" >&2
  exit 2
fi
if [ "$kind" = "finding" ] && [ -z "$batch_file" ] && { [ -n "$deferred_to" ] || [ "$verdict" = "deferred" ]; } && [ -z "$fu_class" ]; then
  echo "ledger-append.sh: a deferral needs --fu-class escape|hardening|polish (see docs/release/follow-up-triage.md) - NOTHING was written" >&2
  exit 2
fi
if [ -n "$fu_why" ] && ! valid_fu_why "$fu_why"; then
  echo "ledger-append.sh: --fu-why must be unseen-failure|no-check|vacuous-check|no-recovery|silent-rot (got '$fu_why') - NOTHING was written" >&2
  exit 2
fi
if [ -n "$fu_why" ] && [ "$fu_class" != "hardening" ]; then
  echo "ledger-append.sh: --fu-why applies only to --fu-class hardening - NOTHING was written" >&2
  exit 2
fi
if [ "$kind" = "finding" ] && [ -z "$batch_file" ] && [ "$fu_class" = "hardening" ] && [ -z "$fu_why" ]; then
  echo "ledger-append.sh: a hardening deferral needs --fu-why unseen-failure|no-check|vacuous-check|no-recovery|silent-rot - NOTHING was written" >&2
  exit 2
fi
if [ "$kind" = "finding" ] && [ -z "$batch_file" ]; then
  case "$verdict" in
    ""|agreed|disproved|pushback|conflict|unaddressed|deferred|fixed) ;;
    *) echo "ledger-append.sh: --verdict must be agreed|disproved|pushback|conflict|unaddressed|deferred|fixed (got '$verdict') - NOTHING was written" >&2
       exit 2 ;;
  esac
  [ -n "$branch" ] || branch=$(git symbolic-ref --short -q HEAD 2>/dev/null || true)
  if [ -z "$branch" ]; then
    echo "ledger-append.sh: finding needs --branch (no current branch to stamp: detached HEAD or not a repo) - NOTHING was written" >&2
    exit 2
  fi
  if [ -z "${head//[[:space:]]/}" ]; then
    echo "ledger-append.sh: finding needs --head <sha> (a row with no head can be neither promoted nor amended) - NOTHING was written" >&2
    exit 2
  fi
fi

# shellcheck disable=SC2016  # JS source, not shell expansions
DISPROVAL_JS='
  const NAMES = ["busybox ash","busybox sh","git-bash","busybox","freebsd","openbsd","netbsd","macos","darwin","bsd","msys","mingw","wsl","alpine","zsh","ksh","mksh","yash","posh","dash","bash","ash"];
  const VER = "[^A-Za-z0-9]{0,3}(?:v|version )?([0-9]+)\\.([0-9]+)", PRE = "(?<![A-Za-z0-9_-])";
  const MAJOR = "(?:[ \\t]{1,2}(?:v|version )?([0-9]+)(?![0-9]|\\.[0-9]))?";
  const concrete = (t) => /[A-Za-z0-9_.\/-]+\.[A-Za-z0-9]+:[0-9]+|(?<![A-Za-z0-9_.-])(?:Makefile|Dockerfile|Justfile|Rakefile|Gemfile):[0-9]+|(?<![A-Za-z0-9_])cmd:\s*(?:\S*\/\S*|\S+\s+\S+)/.test(String(t || ""));
  const measured = (t) => /measured|probed|reproduc|empiric|re-?verified|tested (on|under|against)|(on|under) (a )?real/i.test(t);
  const scan = (t) => {
    let rest = String(t || ""); const named = [], bare = [], versioned = [], vers = {};
    for (const n of NAMES) {
      const nm = n.replace(/ /g, "\\s+");
      const re = new RegExp("(" + PRE + nm + VER + ")|(" + PRE + nm + "(?![A-Za-z0-9_-])" + MAJOR + ")", "gi");
      rest = rest.replace(re, (m, v, maj, min, b, bmaj) => {
        if (!named.includes(n)) named.push(n);
        const into = v ? versioned : bare;
        if (!into.includes(n)) into.push(n);
        const ver = v ? [Number(maj), Number(min)] : (bmaj ? [Number(bmaj), null] : null);
        if (ver) (vers[n] = vers[n] || []).push(ver);
        return " ";
      });
    }
    return { named, bare, versioned, vers };
  };
'
disproval_bar_ok() {
  local unver
  unver=$(EVIDENCE="$1" DISPROVAL_JS="$DISPROVAL_JS" node -e '
    const { measured, scan } = new Function(process.env.DISPROVAL_JS + "; return { measured, scan };")();
    const t = process.env.EVIDENCE || "";
    if (!measured(t)) process.exit(0);
    const bad = scan(t).bare;
    if (bad.length) { process.stdout.write(bad.join(", ")); process.exit(1); }
  ') && return 0
  echo "ledger-append.sh: a disproved verdict resting on a shell/platform measurement must name the binary and version it ran against (e.g. 'measured on dash 0.5.13.4-1.1'); no version given for: $unver" >&2
  return 1
}
pushback_bar_ok() {
  EVIDENCE="$1" DISPROVAL_JS="$DISPROVAL_JS" node -e '
    const { concrete } = new Function(process.env.DISPROVAL_JS + "; return { concrete };")();
    process.exit(concrete(process.env.EVIDENCE) ? 0 : 1);
  ' && return 0
  echo "ledger-append.sh: a pushback verdict must carry concrete counter-evidence in the reason: a file:line citation (e.g. scripts/x.sh:42) or 'cmd: <command>' that shows the finding is wrong - NOTHING was written" >&2
  return 1
}
if [ "$kind" = "finding" ] && [ "$verdict" = "disproved" ]; then
  disproval_bar_ok "$reason" || exit 2
fi
if [ "$kind" = "finding" ] && [ -z "$batch_file" ] && [ "$verdict" = "pushback" ]; then
  pushback_bar_ok "$reason" || exit 2
fi

if [ "$kind" = "amend" ]; then
  amend_usage="usage: ledger-append.sh amend --head <sha> --id <finding-id> --set <key>=<value> [--set ...] --reason <text> [--artifact <a>] [--perspective <p>]"
  [ -n "$head" ] || { echo "ledger-append.sh: amend requires --head (the head the finding is CURRENTLY recorded at). $amend_usage" >&2; exit 2; }
  [ -n "$id" ]   || { echo "ledger-append.sh: amend requires --id. $amend_usage" >&2; exit 2; }
  [ -n "$set_pairs" ] || { echo "ledger-append.sh: amend requires at least one --set <key>=<value>. $amend_usage" >&2; exit 2; }
  [ -n "$reason" ] || { echo "ledger-append.sh: amend requires --reason (why the original record was wrong). $amend_usage" >&2; exit 2; }
  _disproving=0 _pushing=0 _pb_evidence="" _evidence="$reason"
  while IFS= read -r _pair; do
    [ -n "$_pair" ] || continue
    case "$_pair" in
      verdict=disproved) _disproving=1 ;;
      verdict=pushback) _pushing=1 ;;
      reason=*) _evidence="$_evidence ${_pair#reason=}"; _pb_evidence="${_pair#reason=}" ;;
    esac
    case "$_pair" in
      severity=*|head=*|verdict=*|deferred_to=*|fu_class=*|fu_why=*|class=*|reason=*|file=*|line=*|pre_existing=*|reason_code=*|increment=*) ;;
      rekey=true) [ "$rekey_mode" = 1 ] || { echo "ledger-append.sh: amend cannot set 'rekey' (use the rekey verb)" >&2; exit 2; } ;;
      *=*) echo "ledger-append.sh: amend cannot set '${_pair%%=*}' (allowed: severity, head, verdict, deferred_to, fu_class, fu_why, class, reason, file, line, pre_existing, reason_code, increment)" >&2; exit 2;;
      *)   echo "ledger-append.sh: --set expects <key>=<value> (got '$_pair')" >&2; exit 2;;
    esac
    case "$_pair" in
      deferred_to=*)
        if ! valid_ticket "${_pair#deferred_to=}"; then
          echo "ledger-append.sh: --set deferred_to= must be a ticket key like PROJ-123 (got '${_pair#deferred_to=}')" >&2
          exit 2
        fi ;;
      fu_class=*)
        if ! valid_fu_class "${_pair#fu_class=}"; then
          echo "ledger-append.sh: --set fu_class= must be escape|hardening|polish (got '${_pair#fu_class=}')" >&2
          exit 2
        fi ;;
      pre_existing=*)
        if [ "${_pair#pre_existing=}" != true ]; then
          echo "ledger-append.sh: --set pre_existing= must be true (got '${_pair#pre_existing=}')" >&2
          exit 2
        fi ;;
      fu_why=*)
        if ! valid_fu_why "${_pair#fu_why=}"; then
          echo "ledger-append.sh: --set fu_why= must be unseen-failure|no-check|vacuous-check|no-recovery|silent-rot (got '${_pair#fu_why=}')" >&2
          exit 2
        fi ;;
      class=*)
        if ! valid_class "${_pair#class=}"; then
          echo "ledger-append.sh: --set class= must be a known-findings class id or new:<slug> (lowercase letters, digits, hyphens; got '${_pair#class=}')" >&2
          exit 2
        fi ;;
      severity=*)
        case "${_pair#severity=}" in
          crit|imp|sug) ;;
          *) echo "ledger-append.sh: --set severity= must be crit|imp|sug (got '${_pair#severity=}') — an unrecognised severity is not blocking, so a typo here would silently clear the gate" >&2; exit 2;;
        esac ;;
      verdict=*)
        case "${_pair#verdict=}" in
          agreed|disproved|pushback|conflict|unaddressed|deferred|fixed) ;;
          *) echo "ledger-append.sh: --set verdict= must be agreed|disproved|pushback|conflict|unaddressed|deferred|fixed (got '${_pair#verdict=}')" >&2; exit 2;;
        esac ;;
      head=*)
        if ! printf '%s' "${_pair#head=}" | grep -qE '^[0-9a-fA-F]{7,64}$'; then
          echo "ledger-append.sh: --set head= must be a 7-64 char hex sha (got '${_pair#head=}') — anything else is not recognised as a head by the gate, so the finding would silently vanish from it" >&2
          exit 2
        fi ;;
    esac
  done <<< "$set_pairs"
  if grep -qE '^(verdict=deferred|deferred_to=)' <<< "$set_pairs" && ! grep -q '^fu_class=' <<< "$set_pairs"; then
    echo "ledger-append.sh: an amend that defers a finding needs --set fu_class=escape|hardening|polish (see docs/release/follow-up-triage.md) - NOTHING was written" >&2
    exit 2
  fi
  if grep -qx 'fu_class=hardening' <<< "$set_pairs" && ! grep -q '^fu_why=' <<< "$set_pairs"; then
    echo "ledger-append.sh: an amend that sets fu_class=hardening needs --set fu_why=unseen-failure|no-check|vacuous-check|no-recovery|silent-rot - NOTHING was written" >&2
    exit 2
  fi
  if grep -q '^fu_why=' <<< "$set_pairs" && ! grep -qx 'fu_class=hardening' <<< "$set_pairs"; then
    echo "ledger-append.sh: --set fu_why= applies only together with --set fu_class=hardening - NOTHING was written" >&2
    exit 2
  fi
  if [ "$_disproving" = 1 ]; then disproval_bar_ok "$_evidence" || exit 2; fi
  if [ "$_pushing" = 1 ]; then pushback_bar_ok "$_pb_evidence" || exit 2; fi
  if [ -z "$branch" ]; then
    caller_branch="$(git symbolic-ref --short -q HEAD 2>/dev/null || true)"
  fi
fi

if [ "$kind" = "preflight" ]; then
  [ -n "$head" ] || { echo "ledger-append.sh: preflight requires --head" >&2; exit 2; }
  [ -n "$branch" ] || branch=$(git symbolic-ref --short -q HEAD 2>/dev/null || true) # swallow-ok: empty is refused on the next line
  [ -n "$branch" ] || { echo "ledger-append.sh: preflight needs --branch (no current branch to stamp: detached HEAD or not a repo) - NOTHING was written" >&2; exit 2; }
  if [ -n "$duration_secs" ] && ! [[ "$duration_secs" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    echo "ledger-append.sh: preflight --duration-secs must be a non-negative number (got '$duration_secs')" >&2; exit 2
  fi
  _seen_hits=""
  while IFS= read -r _hit; do
    [ -n "$_hit" ] || continue
    case "$_hit" in *=*) ;; *) echo "ledger-append.sh: --hit expects <class>=<state> (got '$_hit')" >&2; exit 2;; esac
    _hc="${_hit%%=*}"; _hs="${_hit#*=}"
    valid_class "$_hc" || { echo "ledger-append.sh: --hit class must be a class id or new:<slug> (got '$_hc')" >&2; exit 2; }
    case " $_seen_hits " in *" $_hc "*) echo "ledger-append.sh: --hit class '$_hc' given twice; one state per class" >&2; exit 2;; esac
    _seen_hits="$_seen_hits $_hc"
    case "$_hs" in
      fixed|checked) ;;
      waived:?*) ;;
      *) echo "ledger-append.sh: --hit state must be fixed|checked|waived:<reason> (got '${_hs%%:*}'; a waived hit needs its reason)" >&2; exit 2;;
    esac
  done <<< "$hit_pairs"
fi

if [ "$kind" = "blast" ]; then
  [ -n "$head" ] || { echo "ledger-append.sh: blast requires --head" >&2; exit 2; }
  [ -n "$branch" ] || branch=$(git symbolic-ref --short -q HEAD 2>/dev/null || true) # swallow-ok: empty is refused on the next line
  [ -n "$branch" ] || { echo "ledger-append.sh: blast needs --branch (no current branch to stamp: detached HEAD or not a repo) - NOTHING was written" >&2; exit 2; }
  [ -n "$status" ] || status=ran
  case "$status" in
    ran) ;;
    off) [ -n "${reason//[[:space:]]/}" ] || { echo "ledger-append.sh: blast --status off needs --reason <why the pass was skipped> - NOTHING was written" >&2; exit 2; } ;;
    *) echo "ledger-append.sh: blast --status must be ran|off (got '$status')" >&2; exit 2;;
  esac
  if [ -n "$duration_secs" ] && ! [[ "$duration_secs" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    echo "ledger-append.sh: blast --duration-secs must be a non-negative number (got '$duration_secs')" >&2; exit 2
  fi
fi

if [ "$kind" = "comments" ]; then
  [ -n "$head" ] || { echo "ledger-append.sh: comments requires --head" >&2; exit 2; }
  [ -n "$branch" ] || branch=$(git symbolic-ref --short -q HEAD 2>/dev/null || true) # swallow-ok: empty is refused on the next line
  [ -n "$branch" ] || { echo "ledger-append.sh: comments needs --branch (no current branch to stamp: detached HEAD or not a repo) - NOTHING was written" >&2; exit 2; }
  case "$status" in
    ok) expr "$count_n" : '^[0-9][0-9]*$' >/dev/null 2>&1 || { echo "ledger-append.sh: comments --status ok needs --count <n>, the findings the review reported (got '$count_n') - NOTHING was written" >&2; exit 2; } ;;
    off) case "$reason" in
           codex-lane|agent-not-loaded) ;;
           *) echo "ledger-append.sh: comments --status off needs --reason codex-lane|agent-not-loaded (got '$reason') - NOTHING was written" >&2; exit 2 ;;
         esac ;;
    *) echo "ledger-append.sh: comments --status must be ok|off (got '$status') - NOTHING was written" >&2; exit 2;;
  esac
fi

_la9050_die() { echo "ledger-append.sh: $kind $1 - NOTHING was written" >&2; exit 2; }
_la9050_hex() { LC_ALL=C expr "$2" : "^[0-9a-f]\{$1\}\$" >/dev/null 2>&1; }
_la9050_num() { LC_ALL=C expr "$1" : '^[0-9][0-9]*$' >/dev/null 2>&1; }
if [ "$kind" = "round-scope" ] || [ "$kind" = "impacted" ] || [ "$kind" = "security-audit" ]; then
  [ -n "$branch" ] || _la9050_die "needs --branch"
  _la9050_hex 40 "$head" || _la9050_die "--head must be a full 40-hex sha (got '$head')"
fi
if [ "$kind" = "round-scope" ]; then
  _la9050_hex 40 "$base_sha" || _la9050_die "--base-sha must be a full 40-hex sha"
  case "$scope" in
    full) [ -z "$from_sha" ] || _la9050_die "--scope full takes no --from" ;;
    delta) _la9050_hex 40 "$from_sha" || _la9050_die "--scope delta needs --from <40-hex sha>" ;;
    *) _la9050_die "--scope must be full|delta (got '$scope')" ;;
  esac
  [ -n "$round" ] || _la9050_die "needs --round <n>"
  case "$source" in
    panel-first-pass) [ -z "$pr" ] || _la9050_die "--source panel-first-pass takes no --pr" ;;
    pr-diff) LC_ALL=C expr "$pr" : '^[1-9][0-9]*$' >/dev/null 2>&1 || _la9050_die "--source pr-diff needs --pr <n>" ;;
    *) _la9050_die "--source must be panel-first-pass|pr-diff (got '$source')" ;;
  esac
fi
if [ "$kind" = "impacted" ]; then
  for _v in "$impacted_n" "$unverdicted_n" "$skip_n"; do _la9050_num "$_v" || _la9050_die "--impacted, --unverdicted and --skip must be non-negative integers"; done
  case "$rc_n" in 0|1|2|3) ;; *) _la9050_die "--rc must be 0-3 (got '$rc_n')" ;; esac
  if [ -n "$local_pass_file" ] || [ -n "$ruled_skip_file" ]; then
    [ -n "$local_pass_file" ] && [ -n "$ruled_skip_file" ] || _la9050_die "--local-pass-file and --ruled-skip-file go together"
    for _f in "$local_pass_file" "$ruled_skip_file"; do
      [ -f "$_f" ] && [ -r "$_f" ] || _la9050_die "cannot read the list file '$_f'"
      _n=0
      while IFS= read -r _p || [ -n "$_p" ]; do
        _n=$((_n + 1))
        [ "$_n" -le 2000 ] || _la9050_die "a list file may hold at most 2000 lines ($_f)"
        case "$_p" in
          ''|/*|*..*) _la9050_die "a list line is empty, absolute or holds '..' (line $_n of $_f)" ;;
        esac
        LC_ALL=C expr "$_p" : '.*[[:cntrl:]]' >/dev/null 2>&1 && _la9050_die "a list line holds a control character (line $_n of $_f)"
      done < "$_f"
    done
  fi
  if [ -n "$suites_blob$list_mb$lister_id" ]; then
    for _v in "$suites_blob" "$list_mb" "$lister_id"; do
      _la9050_hex 40 "$_v" || _la9050_hex 64 "$_v" || _la9050_die "--suites-blob, --mb and --lister go together, each 40 or 64 lowercase hex (got '$_v')"
    done
  fi
fi
if [ "$kind" = "security-audit" ]; then
  LC_ALL=C expr "$pr" : '^[1-9][0-9]*$' >/dev/null 2>&1 || _la9050_die "--pr must be a positive integer (got '$pr')"
  _la9050_hex 40 "$base_sha" || _la9050_die "--base-sha must be a full 40-hex sha"
  [ "$hard" != "-" ] || _la9050_die "needs --hard <csv of H1-H5, may be empty>"
  if [ -n "$hard" ]; then
    [[ "$hard" =~ ^H[1-5](,H[1-5])*$ ]] || _la9050_die "--hard must be a comma list of H1-H5 (got '$hard')"
  fi
  for _v in "$crit_n" "$imp_n" "$dropped_n"; do _la9050_num "$_v" || _la9050_die "--critical-n, --important-n and --dropped-n must be non-negative integers"; done
  case "$critic_exit" in 0|4) ;; *) _la9050_die "--critic-exit must be 0 or 4 (got '$critic_exit')" ;; esac
  [ -n "$model" ] || _la9050_die "needs --model"
  case "$model" in [Cc][Ll][Aa][Uu][Dd][Ee]*) _la9050_die "the audit model may not be a Claude model (got '$model')" ;; esac
  _la9050_hex 64 "$persp_sha" || _la9050_die "--perspective-sha256 must be 64 hex"
  _la9050_hex 64 "$report_sha" || _la9050_die "--report-sha256 must be 64 hex"
  _la9050_gcd=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || _la9050_die "cannot resolve the git common dir"  # swallow-ok: a failed read refuses the row
  _la9050_base="$_la9050_gcd/outside-audits/$pr-$head-"
  case "$report" in "$_la9050_base"*.md) ;; *) _la9050_die "--report must be $_la9050_base<YYYYMMDDTHHMMSSZ>.md (got '$report')" ;; esac
  _la9050_ts="${report#"$_la9050_base"}"; _la9050_ts="${_la9050_ts%.md}"
  LC_ALL=C expr "$_la9050_ts" : '^[0-9]\{8\}T[0-9]\{6\}Z$' >/dev/null 2>&1 || _la9050_die "--report run timestamp must be YYYYMMDDTHHMMSSZ (got '$_la9050_ts')"
  if [ -n "$hard" ] || [ "$crit_n" -gt 0 ]; then _la9050_want=fail
  elif [ "$imp_n" -gt 0 ] || [ "$dropped_n" -gt 0 ] || [ "$critic_exit" = 4 ]; then _la9050_want=flagged
  else _la9050_want=pass; fi
  [ "$verdict" = "$_la9050_want" ] || _la9050_die "--verdict $verdict does not follow the counts (they give $_la9050_want)"
fi

if [ "$kind" = "loop-stop" ]; then
  [ -n "$branch" ] || _la9050_die "needs --branch"
  [ -n "$head" ] || _la9050_die "needs --head"
  case "$stop_kind" in
    growth)
      for _ls in "--size0:$size0_n" "--size:$size_n" "--floor:$floor_j"; do
        _la9050_num "${_ls#*:}" || _la9050_die "--stop growth needs ${_ls%%:*} as a non-negative integer (got '${_ls#*:}')"
      done
      LC_ALL=C expr "$ratio_v" : '^[0-9][0-9]*\(\.[0-9][0-9]*\)\{0,1\}$' >/dev/null 2>&1 || _la9050_die "--stop growth needs --ratio as a number (got '$ratio_v')" ;;
    repeat)
      [ -n "$key_v" ] && [[ "$key_v" != *[[:cntrl:]]* ]] || _la9050_die "--stop repeat needs --key without control characters"
      [[ "$heads_v" =~ ^[0-9A-Za-z]+(,[0-9A-Za-z]+)*$ ]] || _la9050_die "--stop repeat needs --heads as a comma list of shas (got '$heads_v')" ;;
    *) _la9050_die "--stop must be growth|repeat (got '$stop_kind')" ;;
  esac
fi

if [ "$kind" = "suggestion-check" ]; then
  for _sc in "branch:$branch" "head:$head" "id:$id"; do
    [ -n "${_sc#*:}" ] || { echo "ledger-append.sh: suggestion-check requires --${_sc%%:*}" >&2; exit 2; }
  done
  case "$severity" in ""|crit|imp|sug) ;; *) echo "ledger-append.sh: suggestion-check --severity must be crit|imp|sug (got '$severity')" >&2; exit 2;; esac
fi

if [ "$kind" = "disposition" ]; then
  for _dp in "branch:$branch" "head:$head" "id:$id" "target-head:$target_head" "disposition:$disposition" "source:$source" "pr:$pr" "mac:$mac"; do
    [ -n "${_dp#*:}" ] || { echo "ledger-append.sh: disposition requires --${_dp%%:*}" >&2; exit 2; }
  done
  expr "$target_head" : '^[0-9a-f]\{40\}$' >/dev/null 2>&1 || { echo "ledger-append.sh: disposition --target-head must be a full 40-hex sha (got '$target_head')" >&2; exit 2; }
  expr "$pr" : '^[1-9][0-9]*$' >/dev/null 2>&1 || { echo "ledger-append.sh: disposition --pr must be a positive integer (got '$pr')" >&2; exit 2; }
fi

if [ "$kind" = "dependabot-go" ]; then
  for _dg in "branch:$branch" "head:$head" "source:$source" "pr:$pr"; do
    [ -n "${_dg#*:}" ] || { echo "ledger-append.sh: dependabot-go requires --${_dg%%:*}" >&2; exit 2; }
  done
  LC_ALL=C expr "$head" : '^[0-9a-f]\{40\}$' >/dev/null 2>&1 || { echo "ledger-append.sh: dependabot-go --head must be a full 40-hex sha (got '$head')" >&2; exit 2; }
  LC_ALL=C expr "$pr" : '^[1-9][0-9]*$' >/dev/null 2>&1 || { echo "ledger-append.sh: dependabot-go --pr must be a positive integer (got '$pr')" >&2; exit 2; }
  LC_ALL=C expr "$source" : '^judge:[A-Za-z0-9._-][A-Za-z0-9._-]*$' >/dev/null 2>&1 || { echo "ledger-append.sh: dependabot-go --source must be judge:<qid> (got '$source')" >&2; exit 2; }
fi

if [ "$kind" = "attempt" ]; then
  [ -n "$head" ]  || { echo "ledger-append.sh: attempt requires --head" >&2; exit 2; }
  [ -n "$model" ] || { echo "ledger-append.sh: attempt requires --model" >&2; exit 2; }
  case "$status" in
    ok|timeout|error|skipped) ;;
    stopped)
      case "$reason" in
        panel-deadline|fallback-budget) ;;
        *) echo "ledger-append.sh: attempt --status stopped needs --reason panel-deadline|fallback-budget (got '$reason') - NOTHING was written" >&2; exit 2;;
      esac ;;
    *) echo "ledger-append.sh: attempt --status must be ok|timeout|error|skipped|stopped (got '$status')" >&2; exit 2;;
  esac
  if [ -n "$run_id" ] && ! LC_ALL=C expr "$run_id" : '^[0-9a-f]\{32\}$' >/dev/null 2>&1; then
    echo "ledger-append.sh: attempt --run must be 32 hex (got '$run_id') - NOTHING was written" >&2; exit 2
  fi
  if [ -n "$dispatch_sha" ] && ! LC_ALL=C expr "$dispatch_sha" : '^[0-9a-f]\{64\}$' >/dev/null 2>&1; then
    echo "ledger-append.sh: attempt --dispatch must be 64 hex (got '$dispatch_sha') - NOTHING was written" >&2; exit 2
  fi
  if [ -n "$attempt_num" ] && ! expr "$attempt_num" : '^[0-9][0-9]*$' > /dev/null 2>&1; then
    echo "ledger-append.sh: attempt --attempt must be a non-negative integer (got '$attempt_num')" >&2; exit 2
  fi
  if [ -n "$duration_secs" ] && ! expr "$duration_secs" : '^[0-9][0-9]*$' > /dev/null 2>&1; then
    echo "ledger-append.sh: attempt --duration-secs must be a non-negative integer (got '$duration_secs')" >&2; exit 2
  fi
fi

if [ -n "$effort" ]; then
  case "$kind" in
    score|avail)
      case "$effort" in
        none|minimal|low|medium|high|xhigh|max|ultra) ;;
        *) echo "ledger-append.sh: --effort '$effort' is not one of none|minimal|low|medium|high|xhigh|max|ultra" >&2; exit 2 ;;
      esac ;;
    *) echo "ledger-append.sh: --effort applies to score and avail rows only" >&2; exit 2 ;;
  esac
fi

if [ "$kind" = "score" ]; then
  [ -n "$head" ]     || { echo "ledger-append.sh: score requires --head" >&2; exit 2; }
  [ -n "$model" ]    || { echo "ledger-append.sh: score requires --model" >&2; exit 2; }
  [ -n "$raw_path" ] || { echo "ledger-append.sh: score requires --raw-path" >&2; exit 2; }
  for _sc in "critical:$crit_n" "important:$imp_n" "suggestions:$sug_n"; do
    expr "${_sc#*:}" : '^[0-9][0-9]*$' > /dev/null 2>&1 || { echo "ledger-append.sh: score --${_sc%%:*} must be a non-negative integer (got '${_sc#*:}')" >&2; exit 2; }
  done
  if [ -n "$dropped_n" ] && ! expr "$dropped_n" : '^[0-9][0-9]*$' > /dev/null 2>&1; then
    echo "ledger-append.sh: score --dropped must be a non-negative integer (got '$dropped_n')" >&2; exit 2
  fi
fi

if [ "$kind" = "delegation" ]; then
  [ -n "$head" ]   || { echo "ledger-append.sh: delegation requires --head" >&2; exit 2; }
  [ -n "$reason" ] || { echo "ledger-append.sh: delegation requires --reason" >&2; exit 2; }
fi

if [ "$kind" = "ci-red-unlock" ]; then
  [ -n "$head" ]   || { echo "ledger-append.sh: ci-red-unlock requires --head" >&2; exit 2; }
  [ -n "$reason" ] || { echo "ledger-append.sh: ci-red-unlock requires --reason" >&2; exit 2; }
fi

scrub_secrets() {
  printf '%s' "$1" | sed -E \
    -e 's/[0-9]{8,10}[[:space:]]*:[[:space:]]*[A-Za-z0-9_-]{35}/[REDACTED]/g' \
    -e 's/(Bearer|bearer)[[:space:]]+[A-Za-z0-9._-]{16,}/\1 [REDACTED]/g' \
    -e 's/sk-[A-Za-z0-9][A-Za-z0-9_-]{15,}/[REDACTED]/g' \
    -e 's/AKIA[0-9A-Z]{16}/[REDACTED]/g' \
    -e 's/([Aa][Pp][Ii][_-]?[Kk]ey|[Tt]oken|[Ss]ecret)[[:space:]]*[:=][[:space:]]*[A-Za-z0-9._-]{12,}/\1=[REDACTED]/g'
}
if [ -n "$detail" ]; then
  detail="$(printf '%s' "$detail" | tr '\n\r' '  ')"
  detail="$(scrub_secrets "$detail")"
  detail="$(printf '%s' "$detail" | cut -c1-200)"
fi

if [ -n "$reason" ]; then
  reason="$(printf '%s' "$reason" | tr '\n\r' '  ')"
  reason="$(scrub_secrets "$reason")"
fi

raw_text=""

if [ -n "$text" ]; then
  text="$(printf '%s' "$text" | tr '\n\r' '  ')"
  text="$(scrub_secrets "$text")"
  raw_text="$text"
  text="$(printf '%s' "$text" | cut -c1-500)"
fi

ledger="${CR_LEDGER:-$(git rev-parse --git-common-dir 2>/dev/null)/cr-critic-scores.jsonl}"
[ -n "$ledger" ] || { echo "ledger-append.sh: cannot resolve ledger path (not a git repo? set CR_LEDGER)" >&2; exit 2; }
[ "$kind" = suggestion-check ] || touch "$ledger" || { echo "ledger-append.sh: cannot write $ledger" >&2; exit 2; }

ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
# shellcheck disable=SC2016  # the $-refs inside are a JS heredoc (process.env), not shell expansions
KIND="$kind" BRANCH="$branch" CALLER_BRANCH="$caller_branch" HEAD_="$head" RAW_HEAD="$raw_head" MODEL="$model" RESPONDING_MODEL="$responding_model" ID="$id" SEV="$severity" \
FILE="$file" LINE="$line" VERDICT="$verdict" STATUS="$status" BATCH_FILE="$batch_file" \
PROMPT_CHARS="$prompt_chars" RESPONSE_CHARS="$response_chars" TS="$ts" LEDGER="$ledger" ARTIFACT="$artifact" PERSPECTIVE="$perspective" \
ATTEMPT_NUM="$attempt_num" DURATION_SECS="$duration_secs" ROUND="$round" DISPOSITION_ROUND="$disposition_round" \
CRIT_N="$crit_n" IMP_N="$imp_n" SUG_N="$sug_n" DROPPED_N="$dropped_n" RAW_PATH="$raw_path" EFFORT="$effort" \
RUN_ID="$run_id" DISPATCH_SHA="$dispatch_sha" REASON="$reason" DETAIL="$detail" DEFERRED_TO="$deferred_to" FU_CLASS="$fu_class" FU_WHY="$fu_why" TEXT="$text" RAW_TEXT="$raw_text" SET_PAIRS="$set_pairs" HIT_PAIRS="$hit_pairs" TARGET_HEAD="$target_head" DISPOSITION="$disposition" SOURCE="$source" ATTEST="$attest" PR="$pr" MAC="$mac" SCOPE="$scope" BASE_SHA="$base_sha" FROM_SHA="$from_sha" IMPACTED_N="$impacted_n" UNVERDICTED_N="$unverdicted_n" SKIP_N="$skip_n" RC_N="$rc_n" LOCAL_PASS_FILE="$local_pass_file" RULED_SKIP_FILE="$ruled_skip_file" SUITES_BLOB="$suites_blob" LIST_MB="$list_mb" LISTER_ID="$lister_id" HARD="$hard" CRITIC_EXIT="$critic_exit" PERSP_SHA="$persp_sha" REPORT="$report" REPORT_SHA="$report_sha" COUNT_N="$count_n" REKEY="$rekey_mode" REASON_CODE="$reason_code" REASON_CODES="${reason_codes[*]}" STOP_KIND="$stop_kind" SIZE0_N="$size0_n" SIZE_N="$size_n" RATIO_V="$ratio_v" FLOOR_J="$floor_j" KEY_V="$key_v" HEADS_V="$heads_v" KF_FILE="${KNOWN_FINDINGS_FILE:-$_kf_default}" AMEND_AUTH="${_kf_default%/*}/ledger-amend-auth.js" LINES="${_kf_default%/*}/ledger-lines.js" DISPROVAL_JS="$DISPROVAL_JS" node - <<'JS'
  const fs=require("fs"), cp=require("child_process"), crypto=require("crypto"), e=process.env;
  // The disproved-verdict bar's text test (see DISPROVAL_JS above).
  const {measured,scan,concrete}=new Function(e.DISPROVAL_JS+"; return {measured,scan,concrete};")();
  // Every amend is signed so the gate readers honour it (ledger-amend-auth.js);
  // a fixture copy run without that helper writes it unsigned.
  const signAmend=(rec)=>{
    rec.station_id=e.STATION;
    try { require(e.AMEND_AUTH).sign(rec); }
    catch(err){ process.stderr.write("ledger-append.sh: amend written unsigned ("+err.message.split("\n")[0]+")\n"); }
    return rec;
  };
  const reasonAllowed=new Map(e.REASON_CODES.split(" ").map(x=>{const i=x.indexOf(":");return [x.slice(0,i),x.slice(i+1).split(",")];}));
  const reasonCodeError=(code,verdict)=>{
    if(!reasonAllowed.has(code)) return "reason_code must be one of "+[...reasonAllowed.keys()].join("|")+" (got "+JSON.stringify(code)+")";
    if(verdict&&!reasonAllowed.get(code).includes(verdict)) return "reason_code "+code+" is not allowed for verdict "+verdict+" (allowed: "+reasonAllowed.get(code).join("|")+")";
    return "";
  };
  const refuseEarly=(m)=>{ process.stderr.write("ledger-append.sh: "+m+" - NOTHING was written\n"); process.exit(2); };
  const needsReasonCode=(v)=>v==="disproved"||v==="deferred"||v==="pushback";
  const missingReasonCode=(v)=>"a "+v+" verdict needs a reason_code ("+[...reasonAllowed.keys()].filter(c=>reasonAllowed.get(c).includes(v)).join("|")+")";
  if(e.KIND==="finding"&&!e.BATCH_FILE){
    if(e.REASON_CODE){
      const m=reasonCodeError(e.REASON_CODE,e.VERDICT);
      if(m) refuseEarly(m);
    } else if(needsReasonCode(e.VERDICT)) refuseEarly(missingReasonCode(e.VERDICT)+": pass --reason-code <code>");
  }
  if(e.KIND==="amend"){
    const pairs=(e.SET_PAIRS||"").split("\n").filter(Boolean).map(p=>[p.slice(0,p.indexOf("=")),p.slice(p.indexOf("=")+1)]);
    const lastOf=(k)=>{ const hit=pairs.filter(p=>p[0]===k).pop(); return hit?hit[1]:undefined; };
    const rc=lastOf("reason_code");
    if(rc!==undefined){ const m=reasonCodeError(rc,lastOf("verdict")||""); if(m) refuseEarly(m); }
    const inc=lastOf("increment");
    if(inc!==undefined&&!["in","outside-delta","pre-existing"].includes(inc)) refuseEarly("--set increment= must be in|outside-delta|pre-existing (got "+JSON.stringify(inc)+")");
  }
  // Keep this small inline copy in parity with finding-fingerprint.js. The
  // writer is intentionally standalone: anchor/fixture flows copy this one
  // script without adjacent JS files. test-ledger-append.sh locks single/batch
  // parity while test-finding-reraise.sh covers the shared panel helper.
  const foldWhitespace=(v)=>String(v==null?"":v).toLowerCase().replace(/\s+/g," ").trim();
  const normalizeFileAnchor=(v)=>String(v==null?"":v).replace(/\s+/g," ").trim().replace(/\\/g,"/").replace(/^\.\//,"").replace(/:(?:l)?\d+(?:-\d+)?$/i,"");
  // Case inside code is identity, case in prose is noise - keep
  // backtick spans and identifier-shaped tokens (camelCase, snake_case, dotted)
  // case-intact, fold everything else. Parity with finding-fingerprint.js.
  const isCodeToken=(t)=>{const c=t.replace(/^[^A-Za-z0-9_$]+/,"").replace(/[^A-Za-z0-9_$]+$/,"");
    return c?(/[a-z][A-Z]/.test(c)||c.includes("_")||/^[A-Za-z0-9_$]+(?:\.[A-Za-z0-9_$]+)+$/.test(c)):false;};
  // Classify identifier COMPONENTS inside an expression
  // (`config.LOGLEVEL(value)`) rather than the whole token — parity with
  // foldTokenCase in finding-fingerprint.js. Separator spans
  // fold too (a non-ASCII letter is itself outside [A-Za-z0-9_$.]), or
  // case-only Unicode prose escapes the fold.
  const foldTokenCase=(t)=>t.split(/([^A-Za-z0-9_$.]+)/).map((p,i)=>i%2===0&&isCodeToken(p)?p:p.toLowerCase()).join("");
  const foldClaimCase=(v)=>String(v).split(/(`[^`]*`)/).map((p,i)=>i%2===1?p:p.split(/(\s+)/).map(t=>foldTokenCase(t)).join("")).join("");
  const foldClaim=(v)=>foldClaimCase(String(v==null?"":v).replace(/\s+/g," ").trim());
  const normalizeClaim=(v)=>foldClaim(String(v==null?"":v).replace(/^\s*-\s*\[[^\]]+\]\s*:\s*/,"").replace(/\s*\[[^\]\r\n]+:\d+(?:-\d+)?\]\s*$/,"") );
  const findingFingerprint=(slug,file,text)=>{
    const s=foldWhitespace(slug), a=normalizeFileAnchor(file), c=normalizeClaim(text);
    if(!s||!c) return "";
    // fp3: old fp1/fp2 rows keep their identity, append-only.
    return "fp3:"+crypto.createHash("sha256").update([s,a,c].join(String.fromCharCode(31)),"utf8").digest("hex");
  };
  const led=e.LEDGER;
  // Batch rows carry spec.text straight from a caller-built JSON
  // file, bypassing the bash-side --text scrub/flatten/cap above entirely —
  // this is the path critic-panel.sh actually uses (--batch-file)
  // — so sanitize here too, same shape as the shell scrub. Single-row TEXT is
  // already scrubbed/flattened/capped by the shell before this process
  // starts; re-running it through here is a harmless no-op (a redacted
  // "[REDACTED]" marker does not match any of these patterns).
  // Same anchored patterns as the shell scrub_secrets function above —
  // keep both definitions in lockstep.
  const scrubSecrets=(s)=>s
    .replace(/[0-9]{8,10}[ \t\v\f]*:[ \t\v\f]*[A-Za-z0-9_-]{35}/g,"[REDACTED]")
    .replace(/(Bearer|bearer)[ \t\v\f]+[A-Za-z0-9._-]{16,}/g,"$1 [REDACTED]")
    .replace(/sk-[A-Za-z0-9][A-Za-z0-9_-]{15,}/g,"[REDACTED]")
    .replace(/AKIA[0-9A-Z]{16}/g,"[REDACTED]")
    .replace(/([Aa][Pp][Ii][_-]?[Kk]ey|[Tt]oken|[Ss]ecret)[ \t]*[:=][ \t]*[A-Za-z0-9._-]{12,}/g,"$1=[REDACTED]");
  // Flatten BEFORE scrubbing, not after —
  // a token+value pair an embedded newline happens to split (e.g.
  // "Token:\nabcdefghijklmnop") must become one line before scrubSecrets
  // sees it, or the whitespace-class gap in the pattern never spans it.
  // Truncate LAST, so a secret cannot survive by being cut in half either.
  const truncText=(s)=>{
    if(typeof s!=="string"||s==="") return "";
    // [\r\n] (not just \r?\n): a LONE \r also splits a token from its value
    // the same way \n does.
    const flat=scrubSecrets(s.replace(/[\r\n]/g," "));
    return flat.length>500?flat.slice(0,500):flat;
  };
  // Flatten -> scrub for the free-text reason/deferred_to fields a
  // batch spec (and an amend --set reason=) carries straight from caller-built
  // input; the shell twin above does the same for argv --reason. No cap (see
  // the shell block): a ticket key like ABC-1234 matches no pattern, so it
  // passes through byte-identical.
  const cleanFree=(s)=>scrubSecrets(String(s).replace(/[\r\n]/g," "));
  const pickFor=()=>{
    const rowless=["attempt","score","ci-red-unlock","preflight","blast","comments","round-scope","impacted","security-audit","loop-stop","delegation"];
    if(e.KIND==="suggestion-check") return {values:[e.BRANCH],branchless:true,cutover:true};
    if(["avail","usage","dependabot-go"].includes(e.KIND)) return {values:[e.HEAD_]};
    if(["amend","disposition"].includes(e.KIND)||(e.KIND==="finding"&&!e.BATCH_FILE)) return {values:[e.ID]};
    if(rowless.includes(e.KIND)) return {values:[]};
    if(e.KIND!=="finding") return {values:null};
    try{
      const specs=fs.readFileSync(e.BATCH_FILE,"utf8").split("\n").filter(Boolean).map(l=>JSON.parse(l));
      const inherits=(s)=>s.disposition_round&&s.text&&s.verdict&&!s.reason_code;
      return {values:specs.some(inherits)?null:specs.map(s=>s.id)};
    }catch{ return {values:null}; }
  };
  let pick=(file)=>fs.readFileSync(file,"utf8").split("\n").filter(Boolean);
  try{ pick=require(e.LINES); }catch(err){ if(err.code!=="MODULE_NOT_FOUND") throw err; }
  let existing=[];
  try{ existing=pick(led,pickFor()); }
  catch(err){
    if(err.code!=="ENOENT"){
      if(e.KIND!=="suggestion-check") throw err;
      process.stderr.write("ledger-append.sh: suggestion-check cannot read "+led+" ("+err.code+") - failing closed\n");
      process.exit(2);
    }
  }
  const parsed=existing.map(l=>{try{return JSON.parse(l);}catch{return null;}}).filter(Boolean);
  // Resolve-then-compare head matching -
  // the SAME posture clear-review-marker.sh already takes on READ (its atHead()
  // resolves an abbreviation through git rather than string-comparing it).
  // A plain === match is tried FIRST (the common case: both sides already
  // full, zero git calls); only a mismatch falls through to resolving BOTH
  // sides and comparing the results, so a legacy short-recorded row and a
  // now-always-full caller head still collide regardless of which form
  // either side happens to spell - closing this the same way for every
  // caller, not by threading the callers own raw pre-normalization spelling
  // through a second string-only fallback (the prior keyRaw approach, which
  // could only ever match a row whose stored spelling happened to equal what
  // THIS caller typed, not what any other caller had typed in the past).
  //
  // This used to call `git rev-parse --verify` per head, once
  // per DISTINCT stored head hit during the dedup scan - on a ledger that has
  // accumulated hundreds of distinct heads (most already full, from callers
  // that pre-resolve before writing) that is hundreds of process spawns for a
  // single row append (measured: 1615 spawns / ~55s on the live 3.4MB
  // ledger; reusable finding ids like "codex-1" that recur across nearly
  // every PR made this the norm, not an edge case). A canonical 40-hex SHA
  // needs no git call at all - resolving it through git can never change it -
  // and every genuinely abbreviated/legacy spelling in the WHOLE ledger can
  // be resolved together in ONE `git cat-file --batch-check` process instead
  // of one spawn each.
  const FULL_SHA_RE=/^[0-9a-f]{40}$/i;
  const showHead=(h)=>{ const s=String(h); return FULL_SHA_RE.test(s)?s.slice(0,8):s; };
  const resolveCache=new Map();
  {
    const candidates=new Set();
    const addCandidate=(v)=>{ if(typeof v==="string"&&v!==""&&!FULL_SHA_RE.test(v)&&!/\s/.test(v)) candidates.add(v); };
    addCandidate(e.HEAD_); addCandidate(e.RAW_HEAD);
    for(const o of parsed){
      addCandidate(o.head);
      if(o.kind==="amend"&&o.set&&typeof o.set==="object") addCandidate(o.set.head);
    }
    if(candidates.size){
      const list=[...candidates];
      const input=list.map(h=>h+"^{commit}").join("\n")+"\n";
      let out="";
      try{
        out=cp.execFileSync("git",["cat-file","--batch-check=%(objectname) %(objecttype)"],
          {input,encoding:"utf8",stdio:["pipe","pipe","ignore"]});
      }catch{ out=""; }
      const lines=out.split("\n");
      list.forEach((h,i)=>{
        const parts=(lines[i]||"").split(" ");
        resolveCache.set(h, parts.length===2&&parts[1]==="commit" ? parts[0] : null);
      });
    }
  }
  const resolveHead=(h)=>{
    if(typeof h!=="string"||h==="") return null;
    if(FULL_SHA_RE.test(h)) return h.toLowerCase();
    return resolveCache.has(h)?resolveCache.get(h):null;
  };
  const headsMatch=(a,b)=>{
    if(a===b) return true;
    const ra=resolveHead(a);
    return !!ra && ra===resolveHead(b);
  };
  const keyForHead=(o,h)=>o.kind==="finding"&&headsMatch(o.head,h)&&o.finding_id===e.ID
      &&(o.artifact||"diff")===e.ARTIFACT&&(o.perspective||"off")===e.PERSPECTIVE;
  const key=(o)=>keyForHead(o,e.HEAD_);

  // Resolve a finding through PRIOR amends (hoisted out of
  // the amend-only block so the finding-write verdict-only
  // check below can use it too - comparing a re-append against the RAW
  // original row let a second verdict change on an already-amended finding
  // silently mint another auto-amend instead of hitting the loud "use amend"
  // refusal, since the raw row verdict field always reads empty no matter how
  // many amends had already set it). A re-key leaves the original finding row
  // untouched (append-only), so after moving a finding A -> B the row still
  // reads A while the ledger EFFECTIVELY places it at B. Match either the
  // original row or its effective state; an emitted amend still keys on the
  // ORIGINAL head, so the reader in clear-cr-marker needs no matching logic
  // of its own.
  // The amend key gains branch, so an amend recorded FOR one
  // branch's review context never silently applies while evaluating another
  // branch at the SAME head (two branches can legitimately sit on the same
  // commit, and finding ids are minted in per-producer stream
  // order, not globally unique, so the same id routinely exists on both).
  // Back-compat: a legacy amend row with an empty branch (written before
  // branches were stamped) still applies to ANY branch - it is looked up
  // through the SAME "" bucket every branch checks, merged under whatever
  // branch-specific amend exists for the branch being evaluated (branch-
  // specific always merges LAST so it wins field-for-field conflicts; every
  // branch-specific amend post-dates the legacy ones, because the
  // writer always stamps a real branch).
  const SEP=String.fromCharCode(31);
  const amendsByKey=new Map();
  for(const a of parsed){
    if(a.kind!=="amend"||!a.set||typeof a.set!=="object") continue;
    const k=[a.branch||"",a.target_head,a.finding_id,a.artifact||"diff",a.perspective||"off"].join(SEP);
    amendsByKey.set(k,Object.assign({},amendsByKey.get(k)||{},a.set));
  }
  const effectiveSetFor=(branch,head,id,artifact,perspective)=>{
    const legacy=amendsByKey.get(["",head,id,artifact,perspective].join(SEP));
    const scoped=branch?amendsByKey.get([branch,head,id,artifact,perspective].join(SEP)):undefined;
    return (legacy||scoped)?Object.assign({},legacy||{},scoped||{}):null;
  };
  // branch defaults to e.BRANCH (the single branch this whole invocation is
  // for), overridable per-call for --batch-file, where each spec row carries
  // its OWN branch and the top-level invocation has none.
  const effective=(o,branch)=>{
    const s=effectiveSetFor(branch===undefined?e.BRANCH:branch,o.head,o.finding_id,o.artifact||"diff",o.perspective||"off");
    return s?Object.assign({},o,s):o;
  };

  const suggestionCheck=(rows,q)=>{
    const auth=require(e.AMEND_AUTH);
    const sevRank={crit:3,critical:3,imp:2,important:2,sug:1,suggestion:1};
    const rankOf=(v)=>sevRank[String(v==null?"":v).trim().toLowerCase()]||0;
    const codeLocated=(f)=>{ const t=String(f==null?"":f).trim(); return t!==""&&!/^\(.*\)$/.test(t); };
    const panelCritic=(m)=>m!=="claude"&&m!=="claude-floor"&&m!=="codex-adv";
    const kept=new Set(auth.filterRows(rows));
    const onBranch=(o)=>(o.branch||"")===""||o.branch===q.branch;
    const byBucket=new Map();
    const bucketKey=(b,h,id,a,p)=>[b,h,id,a,p].join(SEP);
    for(const a of rows){
      if(a.kind!=="amend"||!a.set||typeof a.set!=="object"||!kept.has(a)) continue;
      const k=bucketKey(a.branch||"",a.target_head,a.finding_id,a.artifact||"diff",a.perspective||"off");
      byBucket.set(k,Object.assign({},byBucket.get(k)||{},a.set));
    }
    const effOf=(o)=>{
      const art=o.artifact||"diff", per=o.perspective||"off";
      const legacy=byBucket.get(bucketKey("",o.head,o.finding_id,art,per));
      const scoped=q.branch?byBucket.get(bucketKey(q.branch,o.head,o.finding_id,art,per)):undefined;
      return (legacy||scoped)?Object.assign({},o,legacy||{},scoped||{}):o;
    };
    const routing=(o)=>Math.max(rankOf(o.severity),rankOf(effOf(o).severity));
    const atHead=(o)=>headsMatch(o.head,q.head)||headsMatch(effOf(o).head,q.head);
    const findings=rows.filter(o=>o.kind==="finding"&&onBranch(o));
    const matches=findings.filter(o=>o.finding_id===q.id&&(o.artifact||"diff")===q.artifact&&(o.perspective||"off")===q.perspective&&atHead(o));
    let file, rank;
    if(matches.length>1) return {code:2,msg:"suggestion-check: finding "+q.id+" matches "+matches.length+" distinct rows at "+q.head+" - refusing to guess"};
    if(matches.length===1){
      file=effOf(matches[0]).file;
      rank=routing(matches[0]);
    } else if(q.severity&&q.file){
      file=q.file;
      rank=rankOf(q.severity);
    } else {
      return {code:2,msg:"suggestion-check: unknown finding "+q.id+"@"+q.head};
    }
    if(!codeLocated(file)||rank!==1) return {code:0};
    const signedVerdict=(c)=>{
      let v="";
      for(const a of rows){
        if(a.kind!=="amend"||!a.set||typeof a.set.verdict!=="string"||!onBranch(a)) continue;
        if(a.target_head!==c.head||a.finding_id!==c.finding_id||(a.artifact||"diff")!==(c.artifact||"diff")||(a.perspective||"off")!==(c.perspective||"off")) continue;
        if(auth.isSignedAmend(a)) v=a.set.verdict;
      }
      return v;
    };
    const reviewed=(model)=>{
      if(!panelCritic(model)) return false;
      const last=rows.filter(a=>a.kind==="avail"&&a.model===model&&onBranch(a)&&headsMatch(a.head,q.head)).pop();
      return Boolean(last)&&last.status==="ok";
    };
    const qualifies=findings.some(c=>routing(c)>=2&&atHead(c)&&reviewed(c.model)&&["agreed","fixed"].includes(signedVerdict(c)));
    return qualifies?{code:0}:{code:3,msg:"SUGGESTION-DEFER "+q.id+"@"+q.head};
  };
  if(e.KIND==="suggestion-check"){
    let res;
    try{
      res=suggestionCheck(parsed,{branch:e.BRANCH,head:e.HEAD_,id:e.ID,artifact:e.ARTIFACT,perspective:e.PERSPECTIVE,severity:e.SEV,file:e.FILE});
    }catch(err){
      res={code:2,msg:"suggestion-check: "+String(err.message).split("\n")[0]};
    }
    if(res.msg) process.stderr.write(res.msg+(res.code===3?" - a code-located Suggestion is not recorded fixed alone: revert the change and run review-round.sh defer, or escalate with a signed amend --set severity=imp --reason <why>":"")+"\n");
    process.exit(res.code);
  }
  // BATCH: --batch-file writes N finding rows in ONE process -
  // one ledger read, one head-candidate resolution (above), N in-memory dedup
  // checks - instead of paying that fixed per-invocation cost N times over. A
  // panel writing 14 rows sequentially (14 separate `bash ledger-append.sh`
  // calls) was blowing a 120s tool budget even after the resolveHead fix,
  // because each invocation still re-reads and re-parses the whole ledger
  // file from scratch. Same dedup/amend/refusal semantics as the single-row
  // finding path below, just looped, with each appended row visible to the
  // NEXT row dedup check (mirrors what N separate invocations would see
  // by re-reading the file each time). Exits 3 if ANY row was refused, but
  // still processes every row first - a batch write is partial-success, not
  // all-or-nothing (a refused row must not hide a sibling row that succeeded).
  if(e.KIND==="finding"&&e.BATCH_FILE){
    let rows;
    try{
      rows=fs.readFileSync(e.BATCH_FILE,"utf8").split("\n").filter(Boolean).map(l=>JSON.parse(l));
    }catch(err){
      process.stderr.write("ledger-append.sh: --batch-file "+e.BATCH_FILE+" is not readable/valid JSONL: "+err.message+"\n");
      process.exit(2);
    }
    let anyFail=false;
    for(const spec of rows){
      const sid=spec.id, shead=spec.head;
      const artifact=spec.artifact||"diff", perspective=spec.perspective||"off";
      if(!shead||!FULL_SHA_RE.test(shead)){
        process.stderr.write("ledger-append.sh: batch row "+JSON.stringify(sid)+" has no full 40-hex --head ("+JSON.stringify(shead)+") - batch mode requires a pre-resolved head, refusing this row.\n");
        anyFail=true; continue;
      }
      if(!sid){
        process.stderr.write("ledger-append.sh: batch row for head "+shead.slice(0,8)+" is missing --id, refusing this row.\n");
        anyFail=true; continue;
      }
      // Structural check only - a citation-less finding legitimately carries
      // file:"" / line:"", so an empty VALUE is valid; a
      // MISSING key is not (the row silently writes `undefined` into the
      // ledger record). "in" tests key presence, not truthiness.
      const missingFields=["branch","model","severity","file","line","verdict"].filter(f=>!(f in spec));
      if(missingFields.length){
        process.stderr.write("ledger-append.sh: batch row "+sid+" is missing required field(s) ("+missingFields.join(",")+") - refusing this row.\n");
        anyFail=true; continue;
      }
      // "branch" in spec only checks key PRESENCE
      // (a citation-less file/line is legitimately ""), but an empty branch
      // is never legitimate here - unlike the single-row amend path, a batch
      // finding row has no caller checkout to default from, so a blank value
      // would mint a FRESH row that silently falls into the "" back-compat
      // bucket every branch checks, defeating this ticket's isolation fix for
      // every finding this batch writes.
      if(!spec.branch){
        process.stderr.write("ledger-append.sh: batch row "+sid+" has an empty branch - refusing this row.\n");
        anyFail=true; continue;
      }
      const positiveInteger=(v)=>(typeof v==="number"&&Number.isInteger(v)&&v>0)
          ||(typeof v==="string"&&/^[1-9][0-9]*$/.test(v));
      const invalidRoundFields=["round","disposition_round"].filter(f=>f in spec&&!positiveInteger(spec[f]));
      if(invalidRoundFields.length){
        process.stderr.write("ledger-append.sh: batch row "+sid+" has invalid positive-integer field(s) ("
          +invalidRoundFields.map(f=>f+"="+JSON.stringify(spec[f])).join(",")+") - refusing this row.\n");
        anyFail=true; continue;
      }
      // The same bar the single-row path applies in bash. A refused
      // row is skipped like any other refusal (exit 3, siblings still written).
      if(spec.verdict==="pushback"&&!concrete(spec.reason)){
        process.stderr.write("ledger-append.sh: batch row "+sid+": a pushback verdict must carry concrete counter-evidence in the reason (a file:line citation or 'cmd: <command>') - refusing this row.\n");
        anyFail=true; continue;
      }
      if(spec.verdict==="disproved"&&measured(String(spec.reason||""))){
        const unver=scan(String(spec.reason)).bare;
        if(unver.length){
          process.stderr.write("ledger-append.sh: batch row "+sid+": a disproved verdict resting on a shell/platform measurement must name the binary and version it ran against (e.g. 'measured on dash 0.5.13.4-1.1'); no version given for: "+unver.join(", ")+" - refusing this row.\n");
          anyFail=true; continue;
        }
      }
      const keyRow=(o)=>o.kind==="finding"&&headsMatch(o.head,shead)&&o.finding_id===sid
          &&(o.artifact||"diff")===artifact&&(o.perspective||"off")===perspective;
      const rec={kind:"finding",ts:spec.ts||e.TS,branch:spec.branch,head:shead,model:spec.model,
                 finding_id:sid,severity:spec.severity,file:spec.file,
                 line:Number(spec.line)||spec.line,verdict:spec.verdict,artifact,perspective};
      if(spec.responding_model) rec.responding_model=spec.responding_model;
      if(spec.reason) rec.reason=cleanFree(spec.reason);
      // Same flatten -> scrub -> 200-char cap the shell applies to
      // argv --detail (:325-327); a batch spec used to store it raw.
      if(spec.detail) rec.detail=scrubSecrets(String(spec.detail).replace(/[\r\n]/g," ")).slice(0,200);
      if(spec.deferred_to) rec.deferred_to=cleanFree(spec.deferred_to);
      if(["escape","hardening","polish"].includes(spec.fu_class)) rec.fu_class=spec.fu_class;
      if(rec.fu_class==="hardening"){
        if(!["unseen-failure","no-check","vacuous-check","no-recovery","silent-rot"].includes(spec.fu_why)){
          process.stderr.write("ledger-append.sh: batch row "+sid+": a hardening deferral needs fu_why unseen-failure|no-check|vacuous-check|no-recovery|silent-rot - refusing this row.\n");
          anyFail=true; continue;
        }
        rec.fu_why=spec.fu_why;
      }
      if(spec.reason_code!==undefined&&spec.reason_code!==null&&spec.reason_code!==""){
        const m=reasonCodeError(String(spec.reason_code),String(spec.verdict||""));
        if(m){
          process.stderr.write("ledger-append.sh: batch row "+sid+": "+m+" - refusing this row.\n");
          anyFail=true; continue;
        }
        rec.reason_code=String(spec.reason_code);
      }
      if(spec.round) rec.round=Number(spec.round);
      if(spec.disposition_round) rec.disposition_round=Number(spec.disposition_round);
      else if(spec.verdict&&spec.round) rec.disposition_round=Number(spec.round);
      if(spec.disposition_severity) rec.disposition_severity=spec.disposition_severity;
      // cr-thread-recorder.sh rows: the PR, the producer tag and the GitHub thread id.
      if(spec.pr&&Number.isInteger(Number(spec.pr))) rec.pr=Number(spec.pr);
      if(spec.source) rec.source=cleanFree(spec.source);
      if(spec.thread_id) rec.thread_id=cleanFree(spec.thread_id);
      if(spec.text){
        const fullText=scrubSecrets(String(spec.text).replace(/[\r\n]/g," "));
        rec.fingerprint=findingFingerprint(spec.model,spec.file,fullText);
        rec.text=fullText.length>500?fullText.slice(0,500):fullText;
      }

      if(!rec.reason_code&&needsReasonCode(String(spec.verdict||""))){
        const sameKind=(r)=>(r.artifact||"diff")===artifact&&(r.perspective||"off")===perspective;
        const lastRuled=(o)=>parsed.reduce((at,a,i)=>a===o||(a.kind==="amend"&&a.set&&a.set.verdict
            &&a.finding_id===o.finding_id&&headsMatch(a.target_head,o.head)&&sameKind(a))?i:at,-1);
        const earlier=spec.disposition_round&&rec.fingerprint&&parsed.filter(o=>o.kind==="finding"&&o.branch===spec.branch
            &&sameKind(o)&&(o.fingerprint||(o.text&&findingFingerprint(o.model,o.file,o.text)))===rec.fingerprint)
          .sort((a,b)=>lastRuled(a)-lastRuled(b))
          .map(o=>effective(o,spec.branch)).filter(o=>o.verdict).pop();
        if(!earlier||earlier.verdict!==spec.verdict){
          process.stderr.write("ledger-append.sh: batch row "+sid+": "+missingReasonCode(String(spec.verdict))+" - refusing this row.\n");
          anyFail=true; continue;
        }
        if(earlier.reason_code&&!reasonCodeError(earlier.reason_code,String(spec.verdict))) rec.reason_code=earlier.reason_code;
      }

      const priorMatches=parsed.filter(o=>keyRow(o)||keyRow(effective(o,spec.branch)));
      if(priorMatches.length>1){
        process.stderr.write("ledger-append.sh: finding "+sid+" matches "+priorMatches.length
          +" distinct existing rows (a legacy short-head + full-head pair) - refusing to guess which one to update.\n"
          +"  Reconcile manually: amend one row to re-key it onto the same head as the other\n"
          +"  (ledger-append.sh amend --head <its-current-head> --id "+sid+" --set head=<other-head> --reason \"<why>\"),\n"
          +"  then re-run.\n");
        anyFail=true; continue;
      }
      const prior=priorMatches.pop();
      if(prior){
        const priorEff=effective(prior,spec.branch);
        // Only ignore text when the
        // INCOMING record (rec) omits it - unconditionally dropping text on
        // BOTH sides let a genuinely DIFFERENT finding that reuses an id
        // (the realistic case: ids are minted in stream order, so a
        // reordered/updated producer run remaps e.g. coderabbit-2 onto new
        // text) compare EQUAL and silently drop, where before it was a loud
        // rc=3 refusal - trading a real signal away. Gate on rec, not prior:
        // the interactive verdict-only call never sends --text (the
        // convergence case this ticket needs), while a second PRODUCER
        // write for the same id DOES carry text and must still be compared,
        // so a genuinely different finding under the same id keeps refusing.
        const ignoreText=!("text" in rec);
        // Round fields are observation metadata, not historical content.
        // Fingerprint is compared when BOTH rows have one (so different full
        // claims sharing the same 500-char display prefix still refuse), but
        // ignored when either side predates fingerprints or omits text.
        const compareFingerprint=("fingerprint" in priorEff)&&("fingerprint" in rec);
        const compareDispositionSeverity=("disposition_severity" in priorEff)&&("disposition_severity" in rec);
        const norm=(o)=>{const c={...o}; delete c.ts; delete c.station_id; if(!compareFingerprint) delete c.fingerprint; if(!compareDispositionSeverity) delete c.disposition_severity; delete c.round; delete c.disposition_round; if(ignoreText) delete c.text; return JSON.stringify(Object.keys(c).sort().map(k=>[k,c[k]]));};
        if(norm(priorEff)!==norm(rec)){
          const priorWithVerdict={...priorEff,verdict:rec.verdict};
          if(rec.reason) priorWithVerdict.reason=rec.reason;
          if(rec.deferred_to) priorWithVerdict.deferred_to=rec.deferred_to;
          if(rec.reason_code) priorWithVerdict.reason_code=rec.reason_code;
          const verdictOnly=String(priorEff.verdict||"")===""&&String(rec.verdict||"")!==""&&norm(priorWithVerdict)===norm(rec);
          if(verdictOnly){
            const set={verdict:rec.verdict};
            if(rec.reason) set.reason=rec.reason;
            if(rec.deferred_to) set.deferred_to=rec.deferred_to;
            if(rec.reason_code) set.reason_code=rec.reason_code;
            const amend={kind:"amend",ts:spec.ts||e.TS,branch:spec.branch,target_head:prior.head,finding_id:sid,
                         artifact,perspective,set,reason:"verdict appended after adjudication"};
            fs.appendFileSync(led, JSON.stringify(signAmend(amend))+"\n");
            parsed.push(amend);
            const amKey=[amend.branch||"",amend.target_head,amend.finding_id,amend.artifact,amend.perspective].join(SEP);
            amendsByKey.set(amKey,Object.assign({},amendsByKey.get(amKey)||{},amend.set));
            process.stderr.write("ledger-append.sh: appended verdict amend for "+sid+" at "+shead.slice(0,8)+"\n");
            continue;
          }
          process.stderr.write("ledger-append.sh: finding "+sid+" is ALREADY recorded at head "+shead
            +" with different content - NOTHING was written (the ledger dedups on head+finding_id).\n"
            +"  Correct it with the amend verb, which appends an auditable supersede record:\n"
            +"    ledger-append.sh amend --head "+shead+" --id "+sid
            +" --set <key>=<value> --reason \"<why>\"\n");
          anyFail=true; continue;
        }
        // identical content: quiet no-op success, same as the single-row path.
        continue;
      }
      rec.station_id=e.STATION;
      fs.appendFileSync(led, JSON.stringify(rec)+"\n");
      parsed.push(rec);
      // One confirmation per fresh finding row, same shape as the amend lines, so a
      // reader (the AG-UI journal mapper) needs no inference from silence.
      process.stderr.write("ledger-append.sh: appended finding "+sid+" at "+shead.slice(0,8)
        +(rec.verdict?" -> "+JSON.stringify({verdict:rec.verdict}):"")+"\n");
    }
    process.exit(anyFail?3:0);
  }

  // AMEND: append a supersede record pointing at an EXISTING finding. It never
  // rewrites a line - the ledger stays append-only, and the correction is
  // itself auditable. Refuses loudly when there is nothing to amend: a silent
  // success here would recreate the exact failure this verb exists to fix
  // (caller sees 0, record unchanged, gate still refuses).
  if(e.KIND==="amend"){
    const findings=parsed.filter(o=>o.kind==="finding");
    // When the caller gave no --branch, resolve it from the ledger BEFORE
    // computing `matches` below (matches/effective() both read e.BRANCH, so
    // this must run first, not after). Two sources feed the candidate branch
    // set: a raw head match (keyForHead) AND any amend record that RE-KEYED
    // some finding of this id/artifact/perspective onto --head (a
    // raw-only check misses a finding chased through `--set head=`, so a
    // follow-up amend on the re-keyed head from a different checkout could
    // not locate its owning branch and fell through to the caller's own,
    // wrong, branch). clear-review-marker.sh / handover-bridge.sh key amendSetFor
    // on the TARGET FINDING ROW's own branch (o.branch||"") - for a
    // branch-less legacy finding that collapses their "scoped" and "legacy"
    // lookup keys to the same "" bucket, so an amend must itself be
    // branch-less to stay visible to those readers (stamping the caller's
    // checkout branch instead would treat an empty-branch match as a
    // cross-branch leak, but a branch-less finding is deliberately readable
    // from any branch by design, and an amend to it must inherit that same
    // scope). Exactly one DISTINCT candidate branch -> use it as-is, real or
    // "". More than one DISTINCT REAL branch -> refuse (guessing here would be
    // wrong); a "" candidate never itself adds
    // ambiguity, since it is compatible with any real one - a unique real
    // branch still wins over any "" candidates present. No candidate at all
    // -> fall back to the caller's checkout branch, refusing only if that is
    // also empty (detached HEAD).
    // A re-key counts only while it is the finding's CURRENT
    // effective head, resolved under the finding row's own branch (the scope
    // the readers use) - scanning every amend that ever set head=--head also
    // counted stale intermediate re-keys (A -> X -> Y still read as "at X").
    const branches=[...new Set(findings.filter(o=>keyForHead(o,e.HEAD_)
      ||keyForHead(effective(o,o.branch||""),e.HEAD_)).map(o=>o.branch||""))];
    // An explicit --branch no matching finding row carries writes
    // an amend no reader retrieves (they key on the row's own branch) - a
    // silent no-op disposition. Refuse before writing.
    if(e.BRANCH!==""&&branches.length&&!branches.includes(e.BRANCH)){
      const named=branches.map(b=>b===""?"(none - a branch-less legacy row)":b);
      process.stderr.write("ledger-append.sh: amend --branch "+e.BRANCH+" does not match finding "+e.ID
        +" at head "+e.HEAD_+", which is recorded on branch(es): "+named.join(", ")
        +" - an amend stamped with another branch is never read back. NOTHING was written.\n"
        +"  Pass the finding's own branch, or omit --branch to inherit it.\n");
      process.exit(3);
    }
    if(e.BRANCH===""){
      const realBranches=branches.filter(b=>b!=="");
      if(realBranches.length>1){
        process.stderr.write("ledger-append.sh: amend --head "+e.HEAD_+" for "+e.ID
          +" matches finding rows on "+realBranches.length+" different branches ("+realBranches.join(", ")+") - refusing to guess which one this amend is for. Pass --branch explicitly.\n");
        process.exit(3);
      } else if(realBranches.length===1){
        e.BRANCH=realBranches[0];
      } else if(branches.length===1){
        e.BRANCH=branches[0];
      } else if(e.CALLER_BRANCH){
        e.BRANCH=e.CALLER_BRANCH;
      } else {
        process.stderr.write("ledger-append.sh: amend requires --branch when the current checkout is not on a branch (detached HEAD) and no finding row with a branch of its own exists to infer one from.\n");
        process.exit(2);
      }
    }
    const matches=findings.filter(o=>key(o)||key(effective(o)));
    // Ambiguity: a stale legacy pair - a short-keyed row and a
    // full-keyed row for the SAME finding_id, both resolving to this --head -
    // used to fall through to .pop() and silently amend whichever happened to
    // be LAST in ledger order, not the row the operator actually meant. This
    // is exactly the recovery path the round-4 ambiguity refusal (finding
    // append, above) points callers at, so it must not itself pick blind.
    // Prefer the row whose EFFECTIVE (post-amend) head equals the --head
    // ARGUMENT byte-for-byte (RAW_HEAD - the literal spelling the caller
    // passed, before any bash-side resolve-to-full normalization) - an exact
    // match on what was actually typed beats a merely-resolved one. This must
    // compare against effective(o).head, NOT the row raw o.head:
    // a row that a PRIOR amend already re-keyed elsewhere still
    // carries its ORIGINAL raw head forever (append-only), so comparing raw
    // heads could match the wrong duplicate - the one whose stale original
    // spelling happens to equal --head - while missing the row a caller
    // actually re-keyed TO that head (whose raw field never changes to say
    // so). Still >1 (or 0) exact matches -> refuse loudly and name every
    // candidate row EFFECTIVE head so the operator can retry with the
    // precise spelling (two rows truly sharing the same effective head is a
    // genuine ambiguity no head-spelling can resolve; refusing is correct).
    let target;
    if(matches.length<=1){
      target=matches.pop();
    } else {
      const exact=matches.filter(o=>effective(o).head===e.RAW_HEAD);
      if(exact.length===1){
        target=exact[0];
      } else {
        const heads=[...new Set(matches.map(o=>effective(o).head))];
        process.stderr.write("ledger-append.sh: amend --head "+e.RAW_HEAD+" for "+e.ID
          +" matches "+matches.length+" distinct rows - still ambiguous, refusing to guess.\n"
          +"  The matched rows currently sit at: "+heads.join(", ")+"\n");
        if(exact.length===0){
          process.stderr.write("  None of them is EXACTLY \""+e.RAW_HEAD+"\" - re-run with --head set to one of the heads listed above.\n");
        } else {
          process.stderr.write("  "+exact.length+" of them are ALREADY at exactly \""+e.RAW_HEAD+"\" - no --head spelling can tell them apart.\n"
            +"  Inspect the ledger rows for finding "+e.ID+" directly and re-key one of them (--set head=<a-different-head>) before retrying.\n");
        }
        process.exit(3);
      }
    }
    if(!target){
      process.stderr.write("ledger-append.sh: amend found NO finding "+e.ID+" at head "+e.HEAD_
        +" (artifact="+e.ARTIFACT+" perspective="+e.PERSPECTIVE+") - nothing amended.\n"
        +"  Amend targets the head the finding sits at - either the one it was originally\n"
        +"  recorded at, or the one a previous amend moved it to - never the one you want\n"
        +"  it moved to next.\n");
      process.exit(3);
    }
    const set={};
    for(const p of (e.SET_PAIRS||"").split("\n").filter(Boolean)){
      const i=p.indexOf("=");
      let v=p.slice(i+1);
      const k=p.slice(0,i);
      if(k==="line"&&e.REKEY!=="1") v=Number(v)||v;
      if(k==="pre_existing"||k==="rekey") v=(v==="true");
      if(k==="reason") v=cleanFree(v);
      set[k]=v;
    }
    if(needsReasonCode(set.verdict)){
      const code=set.reason_code||effective(target).reason_code;
      const m=code?reasonCodeError(code,set.verdict):missingReasonCode(set.verdict);
      if(m){
        process.stderr.write("ledger-append.sh: finding "+e.ID+": "+m+": pass --set reason_code=<code> - NOTHING was written\n");
        process.exit(2);
      }
    }
    // The generic /pr-check step-4.5 reason carries no measurement,
    // so the text test in the bash pre-check never fires on it. When the FINDING
    // itself names a shell/platform, the disproving evidence must name each such
    // shell with a version - a claim about dash is not answered by "busybox ash
    // 1.36.1", and "adjudicated by /pr-check step 4.5" answers nothing.
    if(set.verdict==="disproved"&&target.text){
      const claim=scan(target.text).named;
      if(claim.length){
        const evText=String(e.REASON||"")+" "+String(set.reason||"");
        const ev=scan(evText);
        const missing=claim.filter(n=>!ev.versioned.includes(n)||ev.bare.includes(n));
        if(missing.length){
          process.stderr.write("ledger-append.sh: finding "+e.ID+" names "+claim.join(", ")+"; a disproved verdict on it must carry evidence naming each of them with a version - missing: "+missing.join(", ")
            +". Pass it in the evidence, e.g. --set 'reason=measured on "+missing[0]+" <version>: <what it showed>' (the generic --reason 'adjudicated by /pr-check step 4.5' is not evidence). NOTHING was written.\n");
          process.exit(2);
        }
        // A version the finding names must be covered by the evidence
        // (same major.minor; a major-only finding version by any version of that
        // major) unless the evidence states, with a reason, that it is irrelevant.
        if(!/version-irrelevant:\s*\S/i.test(evText)){
          const cf=scan(target.text), uncovered=[];
          for(const n of claim) for(const [maj,min] of (cf.vers[n]||[])){
            const ok=(ev.vers[n]||[]).some(([em,en])=>en!==null&&em===maj&&(min===null||en===min));
            if(!ok) uncovered.push(n+" "+maj+(min===null?"":"."+min));
          }
          if(uncovered.length){
            process.stderr.write("ledger-append.sh: finding "+e.ID+" names "+uncovered.join(", ")+"; a disproved verdict on it must carry evidence naming that shell at the same version (same major.minor) - evidence for a different version does not answer it. Measure the version the finding names, or state why it does not matter with 'version-irrelevant: <reason>' in the evidence. NOTHING was written.\n");
            process.exit(2);
          }
        }
      }
    }
    // A fixed or deferred amend carries the class it belongs to. The session
    // supplies class= only when this attribution (the globs + match test the
    // known-findings ladder uses) finds none. A fixed amend no class claims is
    // recorded as "unattributed" so a later slice can count them; a deferral
    // no class claims is refused, since a residual filed from it would carry
    // a placeholder class the recurrence detector cannot count.
    if((set.verdict==="fixed"||set.verdict==="deferred"||set.deferred_to)&&!set.class){
      set.class="unattributed";
      try{
        const globRe=(g)=>new RegExp("^"+g.replace(/[.+^${}()|[\]\\]/g,"\\$&").replace(/\*\*\//g,"\u0001").replace(/\*\*/g,"\u0002").replace(/\*/g,"[^/]*").replace(/\?/g,"[^/]").replace(/\u0001/g,"(?:.*/)?").replace(/\u0002/g,".*")+"$");
        const hit=(JSON.parse(fs.readFileSync(e.KF_FILE,"utf8")).classes||[]).find(c=>c.match&&target.file&&(c.globs||[]).some(g=>globRe(g).test(target.file))&&typeof target.text==="string"&&new RegExp(c.match,"i").test(target.text));
        if(hit) set.class=hit.id;
      }catch(err){ /* no readable catalog: the row stays unattributed */ }
      if(set.class==="unattributed"&&(set.verdict==="deferred"||set.deferred_to)){
        process.stderr.write("ledger-append.sh: finding "+e.ID+" matches no known-findings class, so a deferral of it needs --set class=<known-findings class id> or --set class=new:<slug> (lowercase letters, digits, hyphens). NOTHING was written.\n");
        process.exit(2);
      }
    }
    // By this point e.BRANCH has already been resolved above - explicit
    // --branch if given, else (for the "" case) the unique real candidate
    // branch a matching finding row or re-key amend belongs to, else the
    // CALLER's own current checkout branch, refusing before we ever got here
    // if none of those could be determined. It IS preferentially inherited
    // from the matching finding row's own branch when that is unambiguous -
    // that is the escalation case AE's round-2 ruling exists for - and never
    // guessed across more than one real candidate branch (the
    // ambiguous/cross-branch case this ticket exists to fix).
    const rec={kind:"amend",ts:e.TS,branch:e.BRANCH,target_head:target.head,finding_id:e.ID,
               artifact:e.ARTIFACT,perspective:e.PERSPECTIVE,set,reason:e.REASON};
    // The round a verdict was ADJUDICATED in is not the round the
    // finding was produced in. Record it on the amend event so the reader can
    // render "first seen rN / dispositioned rM" instead of reporting the
    // producer round as the disposition round. Only an amend that actually
    // sets a verdict is an adjudication; a bookkeeping amend carries no round.
    if(e.DISPOSITION_ROUND&&set.verdict) rec.disposition_round=Number(e.DISPOSITION_ROUND);
    fs.appendFileSync(led, JSON.stringify(signAmend(rec))+"\n");
    process.stderr.write("ledger-append.sh: "+(e.REKEY==="1"?"rekeyed ":"amended ")+e.ID+" at "+e.HEAD_.slice(0,8)+" -> "
      +JSON.stringify(set)+"\n");
    process.exit(0);
  }

  let rec, dup;
  if(e.KIND==="finding"){
    rec={kind:"finding",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,model:e.MODEL,finding_id:e.ID,severity:e.SEV,file:e.FILE,line:Number(e.LINE)||e.LINE,verdict:e.VERDICT,artifact:e.ARTIFACT,perspective:e.PERSPECTIVE};
    if(e.RESPONDING_MODEL) rec.responding_model=e.RESPONDING_MODEL;
    if(e.REASON) rec.reason=e.REASON;
    if(e.DETAIL) rec.detail=e.DETAIL;
    if(e.DEFERRED_TO) rec.deferred_to=e.DEFERRED_TO;
    if(e.FU_CLASS) rec.fu_class=e.FU_CLASS;
    if(e.FU_WHY) rec.fu_why=e.FU_WHY;
    if(e.REASON_CODE) rec.reason_code=e.REASON_CODE;
    if(e.ROUND) rec.round=Number(e.ROUND);
    if(e.DISPOSITION_ROUND) rec.disposition_round=Number(e.DISPOSITION_ROUND);
    else if(e.VERDICT&&e.ROUND) rec.disposition_round=Number(e.ROUND);
    if(e.RAW_TEXT){
      rec.fingerprint=findingFingerprint(e.MODEL,e.FILE,e.RAW_TEXT);
      rec.text=truncText(e.TEXT);
    }
    // A re-append that CHANGES the record is the wedge this ticket is about:
    // the old code hit the dedup key, wrote nothing, and exited 0, so the
    // caller believed the severity had been corrected while the gate kept
    // reading the original. Identical content is still a quiet success (re-
    // running /pr-check on the same head must stay idempotent); DIFFERING
    // content is now a loud refusal that names the sanctioned fix.
    //
    // Compare against the EFFECTIVE state, not
    // the raw append-only row: the raw row verdict field stays empty forever
    // once the panel writes it, so comparing against it let a SECOND verdict
    // change on an already-amended finding read as "prior verdict empty" all
    // over again and silently mint another auto-amend - overwriting the
    // first adjudication instead of hitting the loud "use amend" refusal a
    // genuine re-adjudication should go through.
    //
    // Legacy short-head rows: a
    // finding row written before this ticket can still carry a short head.
    // key() now resolves both sides through git before comparing (see
    // headsMatch above), so it collides with such a row regardless of
    // whether THIS caller happens to pass the short or the full spelling -
    // matching only the callers own raw pre-normalization spelling (an
    // earlier version of this fix) missed every legacy row once callers
    // (this files own pr-check.md included) always pass the full form.
    //
    // Re-keyed findings: also check
    // key(effective(o)) - a finding moved by a prior amend re-key (--set
    // head=) lives, EFFECTIVELY, at its new head while its raw stored row
    // still reads the old one; matching only the raw row missed it, the same
    // gap the amend verbs own target lookup above already closes.
    //
    // Ambiguity refusal: a stale legacy pair -
    // a short-keyed row AND a full-keyed row already both recorded for this
    // exact finding_id - now both resolve to the same commit and BOTH match,
    // and silently taking the last one via pop() would leave the OTHER row
    // (whichever was not picked) with its original verdict untouched,
    // possibly blocking gate 4 forever with no signal that anything was
    // wrong. Two distinct matches is a data-integrity anomaly the write path
    // must never guess through - refuse loudly and name both rows, same
    // posture as every other ambiguous-write refusal in this script.
    const priorMatches=parsed.filter(o=>key(o)||key(effective(o)));
    if(priorMatches.length>1){
      process.stderr.write("ledger-append.sh: finding "+e.ID+" matches "+priorMatches.length
        +" distinct existing rows (a legacy short-head + full-head pair) - refusing to guess which one to update.\n"
        +"  Reconcile manually: amend one row to re-key it onto the same head as the other\n"
        +"  (ledger-append.sh amend --head <its-current-head> --id "+e.ID+" --set head=<other-head> --reason \"<why>\"),\n"
        +"  then re-run.\n");
      process.exit(3);
    }
    const prior=priorMatches.pop();
    if(prior){
      const priorEff=effective(prior);
      // See the matching comment in the
      // --batch-file block above - ignore text only when rec (the incoming
      // write) omits it, never unconditionally.
      const ignoreText=!("text" in rec);
      // Round fields are observation metadata, not historical content.
      // Fingerprint is compared when BOTH rows have one (so different full
      // claims sharing the same 500-char display prefix still refuse), but
      // ignored when either side predates fingerprints or omits text.
      const compareFingerprint=("fingerprint" in priorEff)&&("fingerprint" in rec);
      const compareDispositionSeverity=("disposition_severity" in priorEff)&&("disposition_severity" in rec);
      const norm=(o)=>{const c={...o}; delete c.ts; delete c.station_id; if(!compareFingerprint) delete c.fingerprint; if(!compareDispositionSeverity) delete c.disposition_severity; delete c.round; delete c.disposition_round; if(ignoreText) delete c.text; return JSON.stringify(Object.keys(c).sort().map(k=>[k,c[k]]));};
      if(norm(priorEff)!==norm(rec)){
        const priorWithVerdict={...priorEff,verdict:rec.verdict};
        if(rec.reason) priorWithVerdict.reason=rec.reason;
        if(rec.deferred_to) priorWithVerdict.deferred_to=rec.deferred_to;
        if(rec.reason_code) priorWithVerdict.reason_code=rec.reason_code;
        const verdictOnly=String(priorEff.verdict||"")===""&&String(rec.verdict||"")!==""&&norm(priorWithVerdict)===norm(rec);
        if(verdictOnly){
          const set={verdict:rec.verdict};
          if(rec.reason) set.reason=rec.reason;
          if(rec.deferred_to) set.deferred_to=rec.deferred_to;
          if(rec.reason_code) set.reason_code=rec.reason_code;
          const amend={kind:"amend",ts:e.TS,branch:e.BRANCH,target_head:prior.head,finding_id:e.ID,
                       artifact:e.ARTIFACT,perspective:e.PERSPECTIVE,set,
                       reason:"verdict appended after adjudication"};
          fs.appendFileSync(led, JSON.stringify(signAmend(amend))+"\n");
          process.stderr.write("ledger-append.sh: appended verdict amend for "+e.ID+" at "+e.HEAD_.slice(0,8)+"\n");
          process.exit(0);
        }
        process.stderr.write("ledger-append.sh: finding "+e.ID+" is ALREADY recorded at head "+e.HEAD_
          +" with different content - NOTHING was written (the ledger dedups on head+finding_id).\n"
          +"  Correct it with the amend verb, which appends an auditable supersede record:\n"
          +"    ledger-append.sh amend --head "+e.HEAD_+" --id "+e.ID
          +" --set <key>=<value> --reason \"<why>\"\n");
        process.exit(3);
      }
      process.exit(0);
    }
    dup=false;
  } else if(e.KIND==="usage"){
    // chars/4 token estimate (hermes does not expose real usage via the one-shot
    // chokepoint). The /4 lives here so it is computed in ONE place.
    const pc=Math.max(0, Number(e.PROMPT_CHARS)||0), rc=Math.max(0, Number(e.RESPONSE_CHARS)||0);
    const ept=Math.round(pc/4), ect=Math.round(rc/4);
    rec={kind:"usage",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,model:e.MODEL,prompt_chars:pc,response_chars:rc,est_prompt_tokens:ept,est_completion_tokens:ect,est_total_tokens:ept+ect,estimated:true,artifact:e.ARTIFACT,perspective:e.PERSPECTIVE};
    if(e.RESPONDING_MODEL) rec.responding_model=e.RESPONDING_MODEL;
    if(e.REASON) rec.reason=e.REASON;
    if(e.DETAIL) rec.detail=e.DETAIL;
    dup=existing.some(l=>{try{const o=JSON.parse(l);return o.kind==="usage"&&o.head===e.HEAD_&&o.model===e.MODEL&&(o.artifact||"diff")===e.ARTIFACT&&(o.perspective||"off")===e.PERSPECTIVE;}catch{return false;}});
  } else if(e.KIND==="attempt"){
    // Per-attempt timing (start/duration/outcome) for a critic
    // invocation — the primary try AND every fallback candidate each get their
    // OWN row, so a chain of N tries at one head produces N rows. This is
    // deliberately NOT deduped like `avail` (one authoritative row per
    // head+model) — the whole point is to keep every attempt visible, so a
    // GLM row that times out on try 1 and completes on try 2 leaves BOTH
    // timings on the ledger for peak-window correlation, not just the last.
    // hour_utc is derived from ts here (one place) so a reader can bucket by
    // hour without re-parsing an ISO timestamp per row.
    rec={kind:"attempt",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,model:e.MODEL,status:e.STATUS,
         hour_utc:new Date(e.TS).getUTCHours(),artifact:e.ARTIFACT,perspective:e.PERSPECTIVE};
    if(e.RESPONDING_MODEL) rec.responding_model=e.RESPONDING_MODEL;
    if(e.ATTEMPT_NUM) rec.attempt=Number(e.ATTEMPT_NUM);
    if(e.DURATION_SECS!=="") rec.duration_secs=Number(e.DURATION_SECS)||0;
    if(e.DETAIL) rec.detail=e.DETAIL;
    if(e.RUN_ID) rec.run=e.RUN_ID;
    if(e.DISPATCH_SHA) rec.dispatch=e.DISPATCH_SHA;
    if(e.REASON) rec.reason=e.REASON;
    dup=false;
  } else if(e.KIND==="score"){
    // One row per COMPLETED critic run. Never deduped: each run
    // owns its own raw file, so a re-run at the same head appends its own row.
    rec={kind:"score",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,model:e.MODEL,
         critical:Number(e.CRIT_N),important:Number(e.IMP_N),suggestions:Number(e.SUG_N),
         raw_path:e.RAW_PATH};
    if(e.DROPPED_N!=="") rec.dropped=Number(e.DROPPED_N);
    if(e.RESPONDING_MODEL) rec.responding_model=e.RESPONDING_MODEL;
    if(e.EFFORT) rec.effort=e.EFFORT;
    dup=false;
  } else if(e.KIND==="ci-red-unlock"){
    // One row per CI-red post-cap unlock. Never deduped.
    // Readers key on kind, so every gate and scorecard reader ignores it.
    rec={kind:"ci-red-unlock",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,reason:e.REASON};
    if(e.DETAIL) rec.detail=e.DETAIL;
    dup=false;
  } else if(e.KIND==="preflight"){
    // One row per /pr-check step 2.8 pass. NEVER deduped: the latest row for a
    // branch is the pass's current state.
    const hits=(e.HIT_PAIRS||"").split("\n").filter(Boolean).map(p=>{
      const i=p.indexOf("="), c=p.slice(0,i), st=p.slice(i+1), j=st.indexOf(":");
      const h={class:c,state:j<0?st:st.slice(0,j)};
      if(j>=0) h.ref=st.slice(j+1).replace(/[\r\n]+/g," ").slice(0,200);
      return h;});
    const n=(s)=>hits.filter(h=>h.state===s).length;
    rec={kind:"preflight",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,hits,hit_n:hits.length,fixed:n("fixed"),waived:n("waived"),checked:n("checked")};
    if(e.DURATION_SECS!=="") rec.duration_secs=Number(e.DURATION_SECS)||0;
    dup=false;
  } else if(e.KIND==="blast"){
    // One row per blast-radius pass. NEVER deduped.
    rec={kind:"blast",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,status:e.STATUS};
    if(e.DURATION_SECS!=="") rec.duration_secs=Number(e.DURATION_SECS)||0;
    if(e.REASON) rec.reason=e.REASON;
    dup=false;
  } else if(e.KIND==="comments"){
    rec={kind:"comments",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,status:e.STATUS};
    if(e.STATUS==="ok") rec.count=Number(e.COUNT_N);
    if(e.REASON) rec.reason=e.REASON;
    dup=false;
  } else if(e.KIND==="round-scope"){
    // One row per panel round (or pr-diff review). NEVER deduped.
    rec={kind:"round-scope",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,scope:e.SCOPE,base_sha:e.BASE_SHA,
         from:e.FROM_SHA||null,round:Number(e.ROUND),source:e.SOURCE,pr:e.PR?Number(e.PR):null,status:"ok"};
    dup=false;
  } else if(e.KIND==="impacted"){
    rec={kind:"impacted",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,impacted_n:Number(e.IMPACTED_N),
         unverdicted_n:Number(e.UNVERDICTED_N),skip_n:Number(e.SKIP_N),rc:Number(e.RC_N),status:"ok"};
    // the path lists, validated by the shell above: sorted, no duplicates
    const lst=f=>[...new Set(fs.readFileSync(f,"utf8").split("\n").filter(Boolean))].sort();
    if(e.LOCAL_PASS_FILE){ rec.local_pass=lst(e.LOCAL_PASS_FILE); rec.ruled_skip=lst(e.RULED_SKIP_FILE); }
    if(e.SUITES_BLOB){ rec.suites_blob=e.SUITES_BLOB; rec.mb=e.LIST_MB; rec.lister=e.LISTER_ID; }
    dup=false;
  } else if(e.KIND==="security-audit"){
    rec={kind:"security-audit",ts:e.TS,pr:Number(e.PR),branch:e.BRANCH,head:e.HEAD_,base_sha:e.BASE_SHA,
         verdict:e.VERDICT,hard:e.HARD?e.HARD.split(","):[],critical_n:Number(e.CRIT_N),important_n:Number(e.IMP_N),
         dropped_n:Number(e.DROPPED_N),critic_exit:Number(e.CRITIC_EXIT),model:e.MODEL,auditor:"codex",
         perspective_sha256:e.PERSP_SHA,report:e.REPORT,report_sha256:e.REPORT_SHA,status:"ok"};
    dup=false;
  } else if(e.KIND==="disposition"){
    // The amend row cr-disposition.sh check reads (set.disposition, keyed on
    // the finding's branch + head + id). The finding must already be on the
    // ledger at --target-head; its artifact/perspective ride onto the row.
    let f=null;
    for(const o of parsed) if(o.kind==="finding"&&o.branch===e.BRANCH&&o.finding_id===e.ID&&o.head===e.TARGET_HEAD) f=o;
    if(!f){
      process.stderr.write("ledger-append.sh: disposition found no finding "+e.ID+"@"+e.TARGET_HEAD+" on "+e.BRANCH+" in the CR ledger - NOTHING was written\n");
      process.exit(2);
    }
    rec={kind:"amend",ts:e.TS,branch:e.BRANCH,target_head:e.TARGET_HEAD,finding_id:e.ID,
         artifact:f.artifact||"diff",perspective:f.perspective||"off",set:{disposition:e.DISPOSITION},
         reason:"disposition recorded by "+e.SOURCE,source:e.SOURCE,attest:e.ATTEST?e.ATTEST.split(","):[],
         pr:Number(e.PR),head:e.HEAD_,mac:e.MAC};
    dup=false;
  } else if(e.KIND==="dependabot-go"){
    // The row review-merge-gate.sh and ready-check.sh read for a Dependabot PR.
    // A repeat of the same branch, head, source and PR is a no-op; a row of
    // another kind or branch at that head never suppresses it.
    rec={kind:"dependabot-go",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,status:"ok",source:e.SOURCE,pr:Number(e.PR)};
    dup=parsed.some(o=>o.kind==="dependabot-go"&&o.branch===rec.branch&&o.head===rec.head&&o.status==="ok"&&o.source===rec.source&&o.pr===rec.pr);
  } else if(e.KIND==="loop-stop"){
    rec={kind:"loop-stop",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,stop:e.STOP_KIND};
    if(e.STOP_KIND==="growth"){
      rec.size0=Number(e.SIZE0_N); rec.size=Number(e.SIZE_N); rec.ratio=Number(e.RATIO_V); rec.floor=Number(e.FLOOR_J);
    } else {
      rec.key=e.KEY_V; rec.heads=e.HEADS_V.split(",");
    }
    dup=false;
  } else if(e.KIND==="delegation"){
    // One row per anchor->branch delegation event. NEVER
    // deduped, same posture as `attempt` - a repeat run at the same head
    // logs its own row rather than colliding with a prior one.
    rec={kind:"delegation",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,reason:e.REASON};
    if(e.DETAIL) rec.detail=e.DETAIL;
    dup=false;
  } else {
    rec={kind:"avail",ts:e.TS,branch:e.BRANCH,head:e.HEAD_,model:e.MODEL,status:e.STATUS,artifact:e.ARTIFACT,perspective:e.PERSPECTIVE};
    if(e.RESPONDING_MODEL) rec.responding_model=e.RESPONDING_MODEL;
    if(e.EFFORT) rec.effort=e.EFFORT;
    if(e.REASON) rec.reason=e.REASON;
    if(e.DETAIL) rec.detail=e.DETAIL;
    // Monotone supersede. The supersession identity is
    // (head, model) ONLY — availability is a property of the critic+commit
    // pair, so a critic down at one head is down regardless of which review
    // arm (artifact/perspective) probed it. An unavailable -> ok recovery at
    // the same (head, model) therefore supersedes EVEN WHEN the two readings
    // came back on different artifact/perspective arms; matching
    // on those conjuncts left stale unavailable evidence alive when the ok
    // returned on a different arm. The STATUS transition then decides the
    // outcome: the ledger is append-only, so the LAST matching line is the
    // current effective record. Only an EXACT-status repeat is a quiet no-op
    // (the pre-existing idempotent-rerun contract). unavailable -> ok is a
    // genuine improvement (the fix this ticket exists for) and gets appended.
    // ok -> unavailable is a downgrade - a later transient failure must never
    // erase an earlier success, since that could dodge a real blocker - so it
    // is refused/dropped with its own message, same as the plain dedup above.
    //
    // Same-status RECLASSIFICATION: an identical-status repeat
    // used to be a flat dedup no-op regardless of `reason`/`detail`, so a lane
    // first classified unavailable(reason=quota) that later degrades to
    // unavailable(reason=config) kept showing quota forever. `reason` is now
    // gate-relevant (CR_FLOOR_FALLBACK reads it to judge VERIFIED exhaustion),
    // so a genuine reason/detail change must land. No new record kind is
    // needed to keep this append-only + auditable: a fresh `avail` row is
    // appended and the pre-existing "last matching line is the current
    // effective record" contract (see the unavailable->ok case below, and how
    // clear-review-marker.sh reads this ledger) makes it authoritative without
    // rewriting anything — the superseded row stays on disk for audit.
    // An EXACT status+reason+detail repeat still dedups (the pre-existing
    // idempotent-rerun contract for a truly unchanged reading).
    const priorAvail=existing.map(l=>{try{return JSON.parse(l);}catch{return null;}})
        .filter(o=>o&&o.kind==="avail"&&o.head===e.HEAD_&&o.model===e.MODEL)
        .pop();
    if(!priorAvail){
      dup=false;
    } else if(priorAvail.status===e.STATUS){
      dup=(priorAvail.reason||"")===(e.REASON||"") && (priorAvail.detail||"")===(e.DETAIL||"");
    } else if(priorAvail.status==="unavailable"&&e.STATUS==="ok"){
      dup=false;
    } else if(e.STATUS==="unavailable"&&["certify-refused","record-failed"].includes(String(e.REASON||"").trim().toLowerCase())){
      // A panel certify refusal (critic-panel.sh exit 6) or a record-failed
      // batch is a deliberate fail-closed hold, not a transient failure. An
      // earlier ok at this (head, model) must never swallow it: the gate would
      // not see the refusal while panel-first-pass.sh read rc 0 as "recorded".
      dup=false;
    } else {
      process.stderr.write("ledger-append.sh: avail record for "+e.MODEL+" at head "
        +showHead(e.HEAD_)+" would DOWNGRADE status "+priorAvail.status+"->"+e.STATUS
        +" - refusing (an avail record may only improve unavailable->ok, never regress). Nothing written.\n");
      process.exit(0);
    }
  }
  // avail/usage keep the quiet-dedup contract: /pr-check re-runs them on the
  // same head as a matter of course, and turning that into an error would
  // break every existing caller. They are still not SILENT - the note says
  // plainly that nothing was written, which is what the incident actually
  // turned on. Only the finding kind (the record gate 4 blocks on) refuses a
  // conflicting rewrite, above.
  if(dup){
    process.stderr.write("ledger-append.sh: "+e.KIND+" record for "+(e.MODEL||e.SOURCE)+" at head "
      +showHead(e.HEAD_)+" already exists - nothing written (dedup on head+model).\n");
    process.exit(0);
  }
  rec.station_id=e.STATION;
  fs.appendFileSync(led, JSON.stringify(rec)+"\n");
  // A finding append confirms itself (the batch loop above prints the same line).
  if(e.KIND==="finding") process.stderr.write("ledger-append.sh: appended finding "+e.ID+" at "+showHead(e.HEAD_)
    +(rec.verdict?" -> "+JSON.stringify({verdict:rec.verdict}):"")+"\n");
JS
