#!/usr/bin/env bash
# scripts/eval/worker-digest/test-worker-ledger.sh - hermetic suite for the worker ledgers.
# shellcheck disable=SC2016,SC2034
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
DIG="$HERE/worker-digest.ts"
LL="${WORKER_LEDGER_PY:-$HERE/worker_ledger.py}"
EVR="$HERE/../lib/eval_runs.py"
FX="$HERE/fixtures"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/worker-ledger-test.XXXXXX")" || { echo "test-worker-ledger: mktemp -d failed" >&2; exit 1; }
PHI_HOMES=()
cleanup() {
  local h
  for h in ${PHI_HOMES[@]+"${PHI_HOMES[@]}"}; do phi_dirs_restore "$h"; done
  rm -rf "$TMP"
}
trap cleanup EXIT
# shellcheck source=../../guardrails/testlib-phi-dirs.sh
. "$HERE/../../guardrails/testlib-phi-dirs.sh"
export HOME="$TMP/home"
# shellcheck source=fixtures/made-up-home.sh
. "$FX/made-up-home.sh"
made_up_home "$HOME" || { echo "test-worker-ledger: the made-up home cannot be built" >&2; exit 1; }
export MUH_DIR
unset CLAUDE_GLM_CONFIG_DIR
export RUN_HOOK_CHAIN_SKIP_LOG="$TMP/no-chain-skips.jsonl" RUN_HOOK_CHAIN_RUN_LOG="$TMP/no-chain-runs.jsonl"
export HIMMEL_EVAL_RUNS_LEDGER="$TMP/never-eval.jsonl"
unset HIMMEL_WORKER_SESSION_FAILURES_LEDGER
export HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$TMP/never-fail.jsonl"
export HIMMEL_CGROUP_EVENTS_LEDGER="$TMP/never-cgroup.jsonl"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
absent() { grep -q "$@"; [ $? = 1 ]; }
lines() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }

SID=4670c1a5-0000-4000-8000-000000000001
FL="$TMP/fail.jsonl"; EL="$TMP/eval.jsonl"; ST="$TMP/state"
cp "$FX/classes.jsonl" "$TMP/$SID.jsonl"
bun "$DIG" --transcript "$TMP/$SID.jsonl" --denials-ledger "$FX/classifier-denials.jsonl" >"$TMP/digest.json" 2>/dev/null || bad "the P1 digest exits 0"
rec() { python3 "$LL" record --failures-ledger "$FL" --eval-ledger "$EL" --state-dir "$ST" "$@"; }

echo "1. record: worker-failures rows and the leg-trajectory eval-runs row"
rec --digest "$TMP/digest.json" --worker N1373 --ticket ACME-4670 --chief demo-chief --pr 1990 --doc himmel/x.md >"$TMP/rec1.out" 2>&1 || bad "record exits 0: $(head -c 300 "$TMP/rec1.out")"
check "one worker-failures row per digest class" '[ "$(lines "$FL")" = "$(jq ".failures | length" "$TMP/digest.json")" ] && [ "$(lines "$FL")" -gt 10 ]'
check "one eval-runs row" '[ "$(lines "$EL")" = 1 ]'
check "validate passes on the worker-failures ledger" 'python3 "$LL" validate "$FL" >/dev/null'
check "validate passes on the eval-runs ledger" 'python3 "$EVR" validate "$EL" >/dev/null'
check "a worker-failures row carries the envelope and the worker fields" 'jq -e "select(.class == \"denied/guard-pr-check-literal\") | .v == 1 and .kind == \"leg-failure\" and .source == \"scripts/eval/worker-digest/worker_ledger.py\" and (.host | length > 0) and (.ts | length > 0) and .session == \"$SID\" and .leg == \"N1373\" and .ticket == \"ACME-4670\" and .console == \"demo-chief\" and .pr == 1990 and .count == 2 and .identical_retry == 1 and .recovered == false" "$FL" >/dev/null'
check "a suite row keeps final_red" 'jq -e "select(.class == \"suite/test-eval-runs.sh\") | .final_red == true" "$FL" >/dev/null'
check "the eval-runs row is the observational leg-trajectory row keyed by session" 'jq -e ".eval == \"leg-trajectory\" and .run_id == \"$SID\" and .status == \"ok\" and .meta.observational == true and .meta.leg == \"N1373\" and .meta.pr == 1990 and .n == 3 and .reps == 1 and .cases == null and .config.digest_v == 4 and .model == \"claude-opus-5-5\"" "$EL" >/dev/null'
check "its metrics are the digest metrics, booleans as 1/0" 'jq -e ".metrics | .fail_denied == 10 and .turns == 3 and .identical_denied_retries == 1 and has(\"red_before_green\") and has(\"verify_before_claim\")" "$EL" >/dev/null'
check "the digest file is written last and the row points at it" '[ -f "$ST/$SID.json" ] && [ "$(jq -r .artifact "$EL")" = "$ST/$SID.json" ]'

echo "1b. the old --leg and --console are no longer accepted"
python3 "$LL" record --failures-ledger "$TMP/ofail.jsonl" --eval-ledger "$TMP/oeval.jsonl" --state-dir "$TMP/ostate" --digest "$TMP/digest.json" --leg N1373 --ticket ACME-4670 --console demo-chief --pr 1990 --doc himmel/x.md >"$TMP/o.out" 2>"$TMP/o.err"; orc=$?
check "legacy flags are unknown" '[ "$orc" = 2 ] && grep -q "unrecognized arguments: --leg" "$TMP/o.err"'
check "legacy flags write no ledgers or state and offer no forwarding" '[ ! -e "$TMP/ofail.jsonl" ] && [ ! -e "$TMP/oeval.jsonl" ] && [ ! -e "$TMP/ostate" ] && ! grep -q "is deprecated: use" "$TMP/o.err"'

echo "2. idempotence by session id"
rec --digest "$TMP/digest.json" --worker N1373 >"$TMP/rec2.out" 2>&1 || bad "the second record exits 0"
check "a second run appends 0 rows to either ledger" '[ "$(lines "$FL")" = "$(jq ".failures | length" "$TMP/digest.json")" ] && [ "$(lines "$EL")" = 1 ]'
rm -f "$ST/$SID.json"
head -n 5 "$FL" >"$TMP/f5" && mv "$TMP/f5" "$FL"
: >"$EL"
rec --digest "$TMP/digest.json" --worker N1373 >"$TMP/rec3.out" 2>&1 || bad "the healing record exits 0"
check "a crash after five rows heals: the missing rows and the eval row, nothing doubled" '[ "$(lines "$FL")" = "$(jq ".failures | length" "$TMP/digest.json")" ] && [ "$(lines "$EL")" = 1 ] && [ -z "$(jq -r "[.agent.id, .class] | join(\" \")" "$FL" | sort | uniq -d)" ]'
rm -f "$ST/$SID.json"
rec --digest "$TMP/digest.json" --worker N1373 >/dev/null 2>&1
check "a crash before the digest file only rewrites the marker" '[ "$(lines "$FL")" = "$(jq ".failures | length" "$TMP/digest.json")" ] && [ "$(lines "$EL")" = 1 ] && [ -f "$ST/$SID.json" ]'

echo "3. the worker-failures validator"
row1="$(head -n 1 "$FL")"
vrow() { printf '%s\n' "$1" >"$TMP/v.jsonl"; python3 "$LL" validate "$TMP/v.jsonl" >/dev/null; }
check "a valid row passes" 'vrow "$row1"'
check "an unknown key fails" '! vrow "$(jq -c ". + {extra: 1}" <<<"$row1")"'
for k in content command message prompt path; do
  check "a $k field fails" '! vrow "$(jq -c --arg k "$k" ". + {(\$k): \"x\"}" <<<"$row1")"'
done
check "a free-text class fails" '! vrow "$(jq -c ".class = \"denied/run rm -rf\"" <<<"$row1")"'
check "a class whose prefix is not its failure fails" '! vrow "$(jq -c ".class = \"suite/other\" | .failure = \"denied\"" <<<"$row1")"'
check "more than five tool_call_ids fail" '! vrow "$(jq -c ".tool_call_ids = [\"t1\",\"t2\",\"t3\",\"t4\",\"t5\",\"t6\"]" <<<"$row1")"'
check "a non-UUID session fails" '! vrow "$(jq -c ".session = \"../x\"" <<<"$row1")"'
check "a missing envelope field fails" '! vrow "$(jq -c "del(.source)" <<<"$row1")"'
check "a not-JSON line fails" '! vrow "not json"'

echo "4. canary (spec 6.1)"
CS=4670c1a5-0000-4000-8000-0000000000cc
cp "$FX/canary.jsonl" "$TMP/$CS.jsonl"
bun "$DIG" --transcript "$TMP/$CS.jsonl" --denials-ledger "$FX/classifier-denials.jsonl" >"$TMP/canary.json" 2>/dev/null
rec --digest "$TMP/canary.json" >"$TMP/canary.out" 2>&1 || bad "the canary record exits 0"
check "the canary run wrote rows" '[ "$(grep -c "$CS" "$FL")" -gt 5 ]'
check "the canary appears in no ledger, digest file or output" 'absent CANARY4670zq "$FL" "$EL" "$ST/$CS.json" "$TMP/canary.out"'

echo "5. inconclusive, then superseded"
IS=4670c1a5-0000-4000-8000-0000000000dd
bun "$DIG" --transcript "$TMP/$IS.jsonl" >"$TMP/inc.json" 2>/dev/null
rec --digest "$TMP/inc.json" >/dev/null 2>&1 || bad "the inconclusive record exits 0"
check "an inconclusive digest writes a valid eval-runs row with null metrics" 'python3 "$EVR" validate "$EL" >/dev/null && jq -e "select(.run_id == \"$IS\") | .status == \"inconclusive\" and .metrics.turns == null" "$EL" >/dev/null'
rec --digest "$TMP/inc.json" >/dev/null 2>&1
check "a second inconclusive run appends nothing" '[ "$(grep -c "\"run_id\":\"$IS\"" "$EL")" = 1 ]'
cp "$FX/classes.jsonl" "$TMP/$IS.jsonl"
bun "$DIG" --transcript "$TMP/$IS.jsonl" --denials-ledger "$FX/classifier-denials.jsonl" >"$TMP/inc2.json" 2>/dev/null
rec --digest "$TMP/inc2.json" >/dev/null 2>&1
check "a later ok run supersedes it with one more row" '[ "$(grep -c "\"run_id\":\"$IS\"" "$EL")" = 2 ] && [ "$(jq -r "select(.run_id == \"$IS\") | .status" "$EL" | tail -n 1)" = ok ]'
rec --digest "$TMP/inc2.json" >/dev/null 2>&1
check "and an ok run is final" '[ "$(grep -c "\"run_id\":\"$IS\"" "$EL")" = 2 ]'

echo "6. backfill --since"
P="$TMP/projects"; mkdir -p "$P/$MUH_DIR"
B1=4670b000-0000-4000-8000-000000000001; B2=4670b000-0000-4000-8000-000000000002
B3=4670b000-0000-4000-8000-000000000003; B4=4670b000-0000-4000-8000-000000000004
title() { printf '{"type":"custom-title","customTitle":"%s","sessionId":"%s"}\n' "$1" "$2"; }
{ title ACME-4670-N1365-agui-spec "$B1"; sed "s#\"sessionId\"#\"cwd\": \"$TMP/w\", \"sessionId\"#" "$FX/classes.jsonl"; } >"$P/$MUH_DIR/$B1.jsonl"
B5=4670b000-0000-4000-8000-000000000005
{ title ACME-5-N6-nocwd "$B5"; cat "$FX/classes.jsonl"; } >"$P/$MUH_DIR/$B5.jsonl"
cat "$FX/classes.jsonl" >"$P/$MUH_DIR/$B2.jsonl"
B6=4670b000-0000-4000-8000-000000000006
{ title chief-roadmap "$B6"; sed "s#\"sessionId\"#\"cwd\": \"$TMP/w\", \"sessionId\"#" "$FX/classes.jsonl"; } >"$P/$MUH_DIR/$B6.jsonl"
B7=4670b000-0000-4000-8000-000000000007
sed "s#\"sessionId\"#\"cwd\": \"$TMP/w\", \"sessionId\"#" "$FX/classes.jsonl" >"$P/$MUH_DIR/$B7.jsonl"
{ title ACME-1-N9-old "$B3"; sed 's/2026-10-06T/2026-09-01T/g' "$FX/classes.jsonl"; } >"$P/$MUH_DIR/$B3.jsonl"
mkdir -p "$TMP/salus-root" && : >"$TMP/salus-root/.salus"
{ title ACME-2-N8-phi "$B4"; sed "s#\"sessionId\"#\"cwd\": \"$TMP/salus-root/w\", \"sessionId\"#" "$FX/classes.jsonl"; } >"$P/$MUH_DIR/$B4.jsonl"
mkdir -p "$P/$MUH_DIR/$B1/subagents"
{ title ACME-3-N7-sub "$B1"; cat "$FX/classes.jsonl"; } >"$P/$MUH_DIR/$B1/subagents/agent-x.jsonl"
BF="$TMP/bf-fail.jsonl"; BE="$TMP/bf-eval.jsonl"; BS="$TMP/bf-state"
bf() { python3 "$LL" backfill --since 2026-10-01 --projects "$P" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$BF" --eval-ledger "$BE" --state-dir "$BS"; }
bf >"$TMP/bf1.out" 2>&1 || bad "backfill exits 0: $(head -c 300 "$TMP/bf1.out")"
check "backfill digests the worker-titled, the titled non-worker and the titleless main journal from the window, not the old one" '[ "$(jq -r .run_id "$BE" | sort | tr "\n" " ")" = "$B1 $B6 $B7 " ]'
check "a titleless session with a cwd is digested with no launch name, and does not stop the run" 'jq -e "select(.run_id == \"$B7\") | .meta.leg == null and .meta.backfill == true" "$BE" >/dev/null'
check "a non-worker session is digested with no worker or ticket, marked backfill" 'jq -e "select(.run_id == \"$B6\") | .meta.leg == null and .meta.ticket == null and .meta.backfill == true" "$BE" >/dev/null'
check "the worker and ticket come from the title, marked backfill" 'jq -e "select(.run_id == \"$B1\") | .meta.leg == \"N1365\" and .meta.ticket == \"ACME-4670\" and .meta.backfill == true and .meta.observational == true" "$BE" >/dev/null'
check "the salus-rooted and the cwd-less journals are refused and counted" 'grep -q "salus=3" "$TMP/bf1.out" && absent "$B4" "$BF" "$BE" && absent "$B5" "$BF" "$BE" && absent "$B2" "$BF" "$BE"'
check "backfill reports its row counts" 'grep -qE "^backfill: .*workers=1 others=2 .*failures\+=[1-9][0-9]* eval\+=3" "$TMP/bf1.out"'
check "both backfill ledgers validate" 'python3 "$LL" validate "$BF" >/dev/null && python3 "$EVR" validate "$BE" >/dev/null'
n1="$(lines "$BF")"
bf >"$TMP/bf2.out" 2>&1
check "a second backfill appends 0 rows" '[ "$(lines "$BE")" = 3 ] && [ "$(lines "$BF")" = "$n1" ] && grep -qE "failures\+=0 eval\+=0" "$TMP/bf2.out"'
mkdir -p "$TMP/bfp-cache/launch-logs"
printf 'headed-arm-worker: profile=none lane=native model=m role=worker session=ACME-4670-N1365-agui-spec launched=2026-10-23T00:00:00Z\n' >"$TMP/bfp-cache/launch-logs/ACME-4670-N1365-agui-spec.log"
bfp() { HIMMELCTL_CACHE_DIR="$TMP/bfp-cache" python3 "$LL" backfill --since 2026-10-01 --projects "$P" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$TMP/bfp-f.jsonl" --eval-ledger "$TMP/bfp-e.jsonl" --state-dir "$TMP/bfp-s"; }
bfp >"$TMP/bfp1.out" 2>&1
check "backfill: a launch with a lane and no profile records the lane and no profile" 'jq -e "select(.run_id == \"$B1\") | .lane == \"native\" and .meta.profile == null" "$TMP/bfp-e.jsonl" >/dev/null'
printf 'headed-arm-worker: profile=worker-impl lane=native model=m role=worker session=ACME-4670-N1365-agui-spec launched=2026-10-23T00:00:00Z\n' >"$TMP/bfp-cache/launch-logs/ACME-4670-N1365-agui-spec.log"
bfp >"$TMP/bfp2.out" 2>&1
check "backfill asks a lane-known, profile-unknown session again, and the profile is stamped" 'jq -s "[.[] | select(.run_id == \"$B1\")] | length == 2 and (.[-1].meta.profile == \"worker-impl\")" "$TMP/bfp-e.jsonl" | grep -q true && jq -e "all(.tool_health[]; .profile == \"worker-impl\")" "$TMP/bfp-s/$B1.json" >/dev/null'
check "the attribution restamp keeps the original record time" 'jq -s "[.[] | select(.run_id == \"$B1\")] | .[0].ts == .[-1].ts" "$TMP/bfp-e.jsonl" | grep -q true'
mkdir -p "$TMP/h/.config/claude-glm/phi-roots"
HOME="$TMP/h" python3 "$LL" backfill --since 2026-10-01 --projects "$P" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$TMP/bf3-f.jsonl" --eval-ledger "$TMP/bf3-e.jsonl" --state-dir "$TMP/bf3-s" >"$TMP/bf3.out" 2>&1; rc3=$?
check "an unreadable PHI-roots file fails closed: nonzero, nothing written" '[ "$rc3" != 0 ] && [ ! -s "$TMP/bf3-e.jsonl" ]'
check "a usage error exits 2" 'python3 "$LL" backfill >/dev/null 2>&1; [ $? = 2 ]'
echo "6b. every PHI list state of phi-dir-cases.tsv, through backfill, with one session cwd under the fixture root"
PHIS=4670b000-0000-4000-8000-0000000000c1
for id in $(phi_dirs_cases); do
  case "$id" in C8|C9|C12|C13|C14|C17|C22|C23) if [ "$(id -u)" -eq 0 ]; then echo "  skip $id: chmod 000 takes nothing away from root"; continue; fi ;; esac
  d="$TMP/roots-$id"; h="$d/home"; PHI_HOMES+=("$h")
  ( made_up_home "$h" ) || { bad "$id: the made-up home is built"; continue; }
  pd="$d/p/$(made_up_dir "$h/.t3/worktrees/himmel/plain")"
  phi_dirs_build "$id" "$h" || { bad "$id: the fixture builds"; continue; }
  mkdir -p "$pd"
  { title ACME-1-N9-phi "$PHIS"; sed "s#\"sessionId\"#\"cwd\": \"$h/phi-root-fixture/w\", \"sessionId\"#" "$FX/classes.jsonl"; } >"$pd/$PHIS.jsonl"
  rcp=0
  ( phi_dirs_enter "$id" "$h" && python3 "$LL" backfill --since 2026-10-01 --projects "$d/p" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$d/f.jsonl" --eval-ledger "$d/e.jsonl" --state-dir "$d/s" ) >"$d/out" 2>&1 || rcp=$?
  if [ "$id" = C22 ]; then chmod 755 "$h/work"; fi
  case "$(phi_dirs_expect "$id" reader)" in
    covered*) check "PHI $id: the session under a listed root is salus and refused" '[ "$rcp" = 0 ] && grep -q "salus=1" "$d/out"' ;;
    unreadable) check "PHI $id: an unreadable list fails closed, nothing written" '[ "$rcp" != 0 ] && [ ! -s "$d/e.jsonl" ]' ;;
    unreadable-for-*) check "PHI $id: a list that only the shared script reads cannot be read: no session is opened" '[ "$rcp" = 1 ] && grep -q "stopped, no further session is opened" "$d/out" && [ ! -s "$d/e.jsonl" ]' ;;
    *) check "PHI $id: no new refusal" '[ "$rcp" = 0 ] && grep -q "salus=0" "$d/out"' ;;
  esac
  if [ "$(phi_dirs_expect "$id" rc_roots)" = 2 ]; then check "PHI $id: the error names the dir it cannot prove" 'grep -q "cannot be proven: " "$d/out"'; fi
done
check "PHI module that cannot be loaded: _roots raises, it never reads as no list" '! python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import worker_ledger as w; w.PHI_LIST_PATHS_MODULE = sys.argv[2]; w._roots(\"phi-roots\")" "$HERE" "$TMP/no-such-module.py" >/dev/null 2>&1'
check "the writer spawns only bun, never a model CLI" 'python3 -c "import ast,sys; t=ast.parse(open(sys.argv[1]).read()); calls=[n for n in ast.walk(t) if isinstance(n,ast.Call) and isinstance(n.func,ast.Attribute) and isinstance(n.func.value,ast.Name) and n.func.value.id==\"subprocess\"]; assert len(calls)==1 and calls[0].func.attr==\"run\" and isinstance(calls[0].args[0],ast.Name) and calls[0].args[0].id==\"cmd\"; assignments=[n for n in ast.walk(t) if isinstance(n,ast.Assign) and any(isinstance(x,ast.Name) and x.id==\"cmd\" for x in n.targets)]; assert len(assignments)==1 and isinstance(assignments[0].value,ast.List) and assignments[0].value.elts[0].value==\"bun\"" "$LL"'

echo "7. --digest-error: a closed-vocabulary reason in meta"
DE=4670c1a5-0000-4000-8000-0000000000de; DX=4670c1a5-0000-4000-8000-0000000000df
printf '{"digest_v":1,"mapper_v":1,"trajectory_v":null,"session":"%s","status":"inconclusive","model":null,"metrics":{},"failures":[]}\n' "$DE" >"$TMP/de.json"
rec --digest "$TMP/de.json" --digest-error timeout >/dev/null 2>&1
check "an accepted reason lands in meta.digest_error" 'jq -e "select(.run_id == \"$DE\") | .status == \"inconclusive\" and .meta.digest_error == \"timeout\"" "$EL" >/dev/null'
sed "s/$DE/$DX/" "$TMP/de.json" >"$TMP/dx.json"
python3 "$LL" record --failures-ledger "$FL" --eval-ledger "$EL" --state-dir "$ST" --digest "$TMP/dx.json" --digest-error "boom at line 3" >/dev/null 2>&1; rcx=$?
check "an unknown reason is refused and writes no row" '[ "$rcx" != 0 ] && absent "$DX" "$EL" && [ ! -f "$ST/$DX.json" ]'

echo "8. a partial-to-ok upgrade replaces the session's rows"
US=4670c1a5-0000-4000-8000-0000000000e1; OS=4670c1a5-0000-4000-8000-0000000000e2
UF="$TMP/up-fail.jsonl"; UE="$TMP/up-eval.jsonl"; US_ST="$TMP/up-state"
urec() { python3 "$LL" record --failures-ledger "$UF" --eval-ledger "$UE" --state-dir "$US_ST" "$@"; }
jq -c --arg s "$US" '.session = $s | .status = "partial" | .failures = [(.failures | map(select(.failure == "denied")) | .[0] | .count = 99), (.failures | map(select(.failure == "denied")) | .[0] | .class = "denied/stale-class")]' "$TMP/digest.json" >"$TMP/up-partial.json"
jq -c --arg s "$US" '.session = $s' "$TMP/digest.json" >"$TMP/up-ok.json"
jq -c --arg s "$OS" '.session = $s | .status = "partial" | .failures = (.failures | map(select(.failure == "denied")) | .[0:1])' "$TMP/digest.json" >"$TMP/other-partial.json"
urec --digest "$TMP/other-partial.json" >/dev/null 2>&1
urec --digest "$TMP/up-partial.json" >/dev/null 2>&1 || bad "the partial record exits 0"
check "the partial digest wrote its two rows" '[ "$(grep -c "\"session\":\"$US\"" "$UF")" = 2 ]'
urec --digest "$TMP/up-ok.json" >"$TMP/up.out" 2>&1 || bad "the upgrading record exits 0: $(head -c 300 "$TMP/up.out")"
check "after the upgrade the session has exactly the ok digest rows" '[ "$(grep -c "\"session\":\"$US\"" "$UF")" = "$(jq ".failures | length" "$TMP/up-ok.json")" ]'
check "no stale class survives the upgrade" 'absent "denied/stale-class" "$UF"'
check "no stale count survives the upgrade" 'absent "\"count\":99" "$UF"'
check "another session's rows are untouched" '[ "$(grep -c "\"session\":\"$OS\"" "$UF")" = 1 ]'
check "the upgraded ledger still validates" 'python3 "$LL" validate "$UF" >/dev/null'
urec --digest "$TMP/up-ok.json" >/dev/null 2>&1
check "a second ok run changes nothing" '[ "$(grep -c "\"session\":\"$US\"" "$UF")" = "$(jq ".failures | length" "$TMP/up-ok.json")" ]'

echo "9. backfill reads the LAST title in the whole journal"
P2="$TMP/projects2"; mkdir -p "$P2/$MUH_DIR"
T1=4670b000-0000-4000-8000-000000000011
{ title ACME-1-N1-scratch "$T1"; sed "s#\"sessionId\"#\"cwd\": \"$TMP/w\", \"sessionId\"#" "$FX/classes.jsonl"; title ACME-4701-N1418-late-title "$T1"; } >"$P2/$MUH_DIR/$T1.jsonl"
check "the fixture's final title sits past line 40" '[ "$(grep -n "late-title" "$P2/$MUH_DIR/$T1.jsonl" | cut -d: -f1)" -gt 40 ]'
python3 "$LL" backfill --since 2026-10-01 --projects "$P2" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$TMP/t-fail.jsonl" --eval-ledger "$TMP/t-eval.jsonl" --state-dir "$TMP/t-state" >"$TMP/t.out" 2>&1 || bad "title backfill exits 0"
check "the title after line 40 wins: worker and ticket come from it" 'jq -e ".meta.leg == \"N1418\" and .meta.ticket == \"ACME-4701\"" "$TMP/t-eval.jsonl" >/dev/null'

echo "10. backfill --live-minutes skips a still-live journal"
P3="$TMP/projects3"; mkdir -p "$P3/$MUH_DIR"
L1=4670b000-0000-4000-8000-000000000021; L2=4670b000-0000-4000-8000-000000000022
NOW="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
{ title ACME-4701-N1-live "$L1"; jq -c --arg n "$NOW" --arg c "$TMP/w" '.cwd = $c | if has("timestamp") then .timestamp = $n else . end' "$FX/classes.jsonl"; } >"$P3/$MUH_DIR/$L1.jsonl"
{ title ACME-4701-N2-old "$L2"; sed "s#\"sessionId\"#\"cwd\": \"$TMP/w\", \"sessionId\"#" "$FX/classes.jsonl"; } >"$P3/$MUH_DIR/$L2.jsonl"
lbf() { python3 "$LL" backfill --since 2026-10-01 --projects "$P3" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$TMP/l-fail.jsonl" --eval-ledger "$TMP/l-eval.jsonl" --state-dir "$TMP/l-state" "$@"; }
lbf >"$TMP/l1.out" 2>&1 || bad "live backfill exits 0: $(head -c 300 "$TMP/l1.out")"
check "the recent journal is counted live=1 and the old one is digested" 'grep -qE "workers=2 .*eval\+=1 live=1" "$TMP/l1.out" && [ "$(jq -r .run_id "$TMP/l-eval.jsonl")" = "$L2" ]'
check "the live journal has no marker and no rows in either ledger" '[ ! -e "$TMP/l-state/$L1.json" ] && absent "$L1" "$TMP/l-fail.jsonl" "$TMP/l-eval.jsonl"'
lbf --live-minutes 0 >"$TMP/l2.out" 2>&1
check "control: with the skip disabled (--live-minutes 0) the same journal is digested" 'grep -q "live=0" "$TMP/l2.out" && [ -f "$TMP/l-state/$L1.json" ] && grep -q "$L1" "$TMP/l-eval.jsonl"'

echo "W. the worker-session ledger name sets the path; the lane reads the worker-session name"
lpath() { python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import worker_ledger; print(worker_ledger.ledger_path())' "$HERE"; }
check "HIMMEL_WORKER_SESSION_FAILURES_LEDGER sets the ledger path" '[ "$(HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$TMP/new.jsonl" lpath)" = "$TMP/new.jsonl" ]'
printf '# ACME-1-N9 worker (WORKER_SESSION_LANE=claudex)\n' >"$TMP/wlane.md"
check "a doc title naming WORKER_SESSION_LANE gives the lane" '[ "$(python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import worker_ledger; print(worker_ledger.launch_lane({}, {\"doc\": sys.argv[2]}))" "$HERE" "$TMP/wlane.md")" = claudex ]'

WCF="$TMP/wconf"; mkdir -p "$WCF/only" "$WCF/empty" "$WCF/conf-root/d" "$WCF/env-root/d" "$WCF/cwd"
printf '# ACME-1-N9 worker (WORKER_SESSION_LANE=claudex)\n' >"$WCF/conf-root/d/doc.md"
printf '# ACME-1-N9 worker (WORKER_SESSION_LANE=cloud)\n' >"$WCF/env-root/d/doc.md"
printf 'HANDOVER_DIR=%s   # note\n' "$WCF/conf-root" >"$WCF/only/himmel.conf"
wlane() {
  ( cd "$WCF/cwd" && unset HANDOVER_DIR; [ -z "${WENV_ROOT:-}" ] || export HANDOVER_DIR="$WENV_ROOT"; export HIMMEL_CONFIG_DIR="$1"
    python3 -I -c 'import sys; sys.path.append(sys.argv[1]); import worker_ledger; print(worker_ledger.launch_lane({}, {"doc": "d/doc.md"}))' "$HERE" )
}
check "launch_lane: a relative doc is read under the conf HANDOVER_DIR" '[ "$(wlane "$WCF/only")" = claudex ]'
check "launch_lane: an env HANDOVER_DIR wins over the conf" '[ "$(WENV_ROOT="$WCF/env-root" wlane "$WCF/only")" = cloud ]'
check "launch_lane: with neither set the doc stays relative to the cwd (unknown)" '[ "$(wlane "$WCF/empty")" = unknown ]'

echo "11. the recorder stamps the launch profile on tool_health"
LP=4670c1a5-0000-4000-8000-0000000000f1; LQ=4670c1a5-0000-4000-8000-0000000000f2; LR=4670c1a5-0000-4000-8000-0000000000f3
LF="$TMP/lp-fail.jsonl"; LE="$TMP/lp-eval.jsonl"; LS="$TMP/lp-state"
lrec() { HIMMELCTL_CACHE_DIR="$TMP/cache" python3 "$LL" record --failures-ledger "$LF" --eval-ledger "$LE" --state-dir "$LS" "$@"; }
mkdir -p "$TMP/cache/launch-logs"
printf 'headed-arm-worker: profile=worker-impl lane=native model=m role=worker session=lp-worker launched=2026-10-23T00:00:00Z\n' >"$TMP/cache/launch-logs/lp-worker.log"
{ printf 'headed-arm-worker: profile=worker-impl lane=native model=m role=worker session=lp-two launched=2026-10-23T00:00:00Z\n'; printf 'headed-arm-worker: profile=judge lane=native model=m role=judge session=lp-two launched=2026-10-23T00:05:00Z\n'; } >"$TMP/cache/launch-logs/lp-two.log"
printf 'headed-arm-worker: profile=none lane=native model=m role=worker session=lp-none launched=2026-10-23T00:00:00Z\n' >"$TMP/cache/launch-logs/lp-none.log"
LN=4670c1a5-0000-4000-8000-0000000000f4
for s in "$LP" "$LQ" "$LR" "$LN"; do jq -c --arg s "$s" '.session = $s' "$TMP/digest.json" >"$TMP/lp-$s.json"; done
check "the digest under test carries tool_health" '[ "$(jq ".tool_health | length" "$TMP/digest.json")" -gt 0 ]'
lrec --digest "$TMP/lp-$LP.json" --launch-name lp-worker >/dev/null 2>&1
lrec --digest "$TMP/lp-$LQ.json" >/dev/null 2>&1
lrec --digest "$TMP/lp-$LR.json" --launch-name lp-two >/dev/null 2>&1
check "a launch record gives every tool_health row the launched profile" 'jq -e "select(.run_id == \"$LP\") | (.meta.tool_health | length > 0) and all(.meta.tool_health[]; .profile == \"worker-impl\") and .meta.profile == \"worker-impl\"" "$LE" >/dev/null'
check "no launch name reads unknown" 'jq -e "select(.run_id == \"$LQ\") | all(.meta.tool_health[]; .profile == \"unknown\")" "$LE" >/dev/null'
check "two launch lines that disagree read unknown" 'jq -e "select(.run_id == \"$LR\") | all(.meta.tool_health[]; .profile == \"unknown\")" "$LE" >/dev/null'
lrec --digest "$TMP/lp-$LN.json" --launch-name lp-none >/dev/null 2>&1
check "a launch with no profile (profile=none) reads unknown, never the literal none" 'jq -e "select(.run_id == \"$LN\") | .meta.profile == null and all(.meta.tool_health[]; .profile == \"unknown\")" "$LE" >/dev/null'
check "the saved digest marker carries the stamped profile too" 'jq -e "all(.tool_health[]; .profile == \"worker-impl\")" "$LS/$LP.json" >/dev/null'
lrec --digest "$TMP/lp-$LP.json" --launch-name ../../etc/passwd >/dev/null 2>&1; rcp=$?
check "a launch name with a path separator is refused" '[ "$rcp" != 0 ]'
LC=4670c1a5-0000-4000-8000-0000000000f5; LZ=4670c1a5-0000-4000-8000-0000000000f6; LX=4670c1a5-0000-4000-8000-0000000000f7
printf 'headed-arm: role=chief session=lp-chief context=1m source=default autocompact=auto launched=2026-10-23T00:00:00Z\n' >"$TMP/cache/launch-logs/lp-chief.log"
printf 'headed-arm-worker: profile=worker-impl lane=claudex model=m role=worker session=lp-lane launched=2026-10-23T00:00:00Z\n' >"$TMP/cache/launch-logs/lp-lane.log"
for s in "$LC" "$LZ" "$LX"; do jq -c --arg s "$s" '.session = $s | del(.lane)' "$TMP/digest.json" >"$TMP/lp-$s.json"; done
lrec --digest "$TMP/lp-$LC.json" --launch-name lp-chief >/dev/null 2>&1
lrec --digest "$TMP/lp-$LZ.json" --launch-name lp-worker-RESUME >/dev/null 2>&1
lrec --digest "$TMP/lp-$LX.json" --launch-name lp-lane >/dev/null 2>&1
check "a chief launch line gives its role as the profile" 'jq -e "select(.run_id == \"$LC\") | .meta.profile == \"chief\" and all(.meta.tool_health[]; .profile == \"chief\")" "$LE" >/dev/null'
check "a -RESUME launch name finds the launch record filed without the suffix" 'jq -e "select(.run_id == \"$LZ\") | .meta.profile == \"worker-impl\"" "$LE" >/dev/null'
check "a native launch gets its lane from the launch record" 'jq -e "select(.run_id == \"$LP\") | .lane == \"native\" and all(.meta.tool_health[]; .lane == \"native\")" "$LE" >/dev/null'
check "a claudex launch record gives claudex" 'jq -e "select(.run_id == \"$LX\") | .lane == \"claudex\"" "$LE" >/dev/null'
LK=4670c1a5-0000-4000-8000-0000000000fc
( HIMMELCTL_CACHE_DIR="$TMP/cache"; . "$HERE/../../lib/chief-context.sh"; chief_context_write_record lp-chief-real 1m default auto )
jq -c --arg s "$LK" '.session = $s | del(.lane)' "$TMP/digest.json" >"$TMP/lp-$LK.json"
lrec --digest "$TMP/lp-$LK.json" --launch-name lp-chief-real >/dev/null 2>&1
check "a chief row written by chief_context_write_record gives lane native and profile chief" 'jq -e "select(.run_id == \"$LK\") | .lane == \"native\" and .meta.profile == \"chief\" and (.meta | has(\"launch_gap\") | not)" "$LE" >/dev/null'

S1=4670c1a5-0000-4000-8000-0000000000f8; S2=4670c1a5-0000-4000-8000-0000000000f9; S3=4670c1a5-0000-4000-8000-0000000000fa; S4=4670c1a5-0000-4000-8000-0000000000fb
printf 'headed-arm-worker: profile=worker-impl lane=native model=m role=worker session=lp-by-sid session_id=%s launched=2026-10-23T00:00:00Z\n' "$S1" >"$TMP/cache/launch-logs/lp-by-sid.log"
printf 'headed-arm-worker: profile=worker-e2e lane=claudex model=m role=worker session=lp-by-doc launched=2026-10-23T00:00:00Z\n' >"$TMP/cache/launch-logs/lp-by-doc.log"
for s in "$S1" "$S2" "$S3" "$S4"; do jq -c --arg s "$s" '.session = $s | del(.lane)' "$TMP/digest.json" >"$TMP/lp-$s.json"; done
lrec --digest "$TMP/lp-$S1.json" >/dev/null 2>&1
lrec --digest "$TMP/lp-$S2.json" --doc "$TMP/handovers/lp-by-doc.md" >/dev/null 2>&1
lrec --digest "$TMP/lp-$S3.json" --kind release-manager >/dev/null 2>&1
check "the session id carries its explicit role alongside the profile" 'jq -e "select(.run_id == \"$S1\") | .meta.launch_role == \"worker\"" "$LE" >/dev/null'
check "no launch name: the launch record is found by the session id" 'jq -e "select(.run_id == \"$S1\") | .lane == \"native\" and .meta.profile == \"worker-impl\" and all(.meta.tool_health[]; .lane == \"native\" and .profile == \"worker-impl\")" "$LE" >/dev/null'
check "a doc match retains the explicit role without an id" 'jq -e "select(.run_id == \"$S2\") | .meta.launch_role == \"worker\"" "$LE" >/dev/null'
check "no launch name: the launch record is found by the doc stem" 'jq -e "select(.run_id == \"$S2\") | .lane == \"claudex\" and .meta.profile == \"worker-e2e\"" "$LE" >/dev/null'
check "a session with no launch record stays unknown and names its kind" 'jq -e "select(.run_id == \"$S3\") | .lane == \"unknown\" and .meta.launch_gap == \"release-manager\"" "$LE" >/dev/null'
check "a session with a launch record carries no launch_gap" 'jq -e "select(.run_id == \"$S1\") | (.meta | has(\"launch_gap\") | not)" "$LE" >/dev/null'
lrec --digest "$TMP/lp-$S4.json" >/dev/null 2>&1
printf 'headed-arm-worker: profile=lane-review lane=claudex model=m role=worker session=lp-late session_id=%s launched=2026-10-23T00:00:00Z\n' "$S4" >"$TMP/cache/launch-logs/lp-late.log"
lrec --digest "$TMP/lp-$S4.json" >/dev/null 2>&1
check "a session recorded unknown is recorded again once its launch record exists" '[ "$(jq -s "[.[] | select(.run_id == \"$S4\")] | map(.lane) | join(\",\")" -r "$LE")" = "unknown,claudex" ]'
check "the review profile specializes the worker role" 'jq -s -e "[.[] | select(.run_id == \"$S4\")][-1].meta.launch_role == \"critic\"" "$LE" >/dev/null'
check "a session recorded again does not repeat its failure rows" '[ "$(jq -s "[.[] | select(.session == \"$S4\")] | length" "$LF")" = "$(jq -s "[.[] | select(.session == \"$LP\")] | length" "$LF")" ]'
lrec --digest "$TMP/lp-$S4.json" >/dev/null 2>&1
check "and a third record of it changes nothing" '[ "$(jq -s "[.[] | select(.run_id == \"$S4\")] | length" "$LE")" = 2 ]'

echo "12. the daily tool-health record: validated row, one per day, and the eval feedback step"
THR="$HERE/tool_health_record.py"; FB="$HERE/../lib/eval_feedback.py"; RULES="$HERE/../feedback-rules.json"
TL="$TMP/th-eval.jsonl"
thbody() { jq -n --arg day "$1" --arg st "$2" --arg w "${3:-w1}" '{day: $day, status: $st, n: 10, config: {count_definition_version: 1, day_window: "utc-day", population: "all-production-sessions", wiring: $w}, metrics: {calls: 10, "guard.g.deny_rate": 0.3}, cases: {"guard:g": {denials: 3, eligible_calls: 10}}, meta: {audit: {missing_sources: []}}}'; }
thw() { thbody "$1" "$2" "${3:-w1}" >"$TMP/th-body.json"; python3 "$THR" write --body "$TMP/th-body.json" --ledger "$TL"; }
newest_ok_day() { python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import eval_runs; print([r for r in eval_runs.read_rows(sys.argv[2]) if r["eval"] == "tool-health" and r["status"] == "ok"][-1]["meta"]["day"])' "$HERE/../lib" "$TL" 2>/dev/null; }
printf '%s\n' '{"v": 1, "rules": [{"eval": "tool-health", "metric": "guard.*.deny_rate", "threshold": 0.1, "better": "lower", "absent": null, "change": "learning", "target": "x.md"}]}' >"$TMP/th-rules.json"
fbrun() { python3 "$FB" run --ledger "$TL" --changes "$1" --rules "$2"; }
thw 2026-10-27 ok >"$TMP/th1.out" 2>&1 || bad "the first day writes: $(head -c 300 "$TMP/th1.out")"
check "one validated tool-health row" '[ "$(lines "$TL")" = 1 ] && python3 "$EVR" validate "$TL" >/dev/null'
check "the envelope: eval, ok, n, no interval, one rep, the day in meta" 'jq -e ".eval == \"tool-health\" and .status == \"ok\" and .n == 10 and .reps == 1 and .ci == {} and .ci_level == null and .ci_method == null and .meta.day == \"2026-10-27\" and .cases.\"guard:g\".denials == 3" "$TL" >/dev/null'
thw 2026-10-27 ok >"$TMP/th2.out" 2>&1
check "the same day twice appends nothing" '[ "$(lines "$TL")" = 1 ] && grep -q "already\|exists" "$TMP/th2.out"'
thw 2026-10-28 ok >/dev/null 2>&1
check "a second day is a second row of the same series (same confighash)" '[ "$(lines "$TL")" = 2 ] && [ "$(jq -s "map(.confighash) | unique | length" "$TL")" = 1 ]'
check "the config carries neither the date nor a count" 'absent "2026-\|\"n\"\|denials" <<<"$(jq -c .config "$TL")"'
thw 2026-10-20 ok >/dev/null 2>&1
check "a late backfill is stored partial with its revision, never ok" 'jq -e "select(.meta.day == \"2026-10-20\") | .status == \"partial\" and .meta.revision == \"backfill\"" "$TL" >/dev/null'
check "the newest ok row is still the newest day, though the backfill was written last" '[ "$(newest_ok_day)" = 2026-10-28 ]'
thw 2026-10-20 ok >/dev/null 2>&1
check "the backfilled day twice appends nothing" '[ "$(lines "$TL")" = 3 ]'
fbrun "$TMP/th-ch0.jsonl" "$RULES" >"$TMP/fb0.out" 2>&1
fb0rc=$?
check "no rule in feedback-rules.json names tool-health, so the feedback step runs clean and writes nothing" '[ "$fb0rc" = 0 ] && [ ! -s "$TMP/th-ch0.jsonl" ] && ! grep -q "tool-health" "$TMP/fb0.out"'
fbrun "$TMP/th-ch1.jsonl" "$TMP/th-rules.json" >"$TMP/fb1.out" 2>&1
check "given a rule, feedback picks the newest ok day as its baseline, not the late backfill" '[ "$(lines "$TMP/th-ch1.jsonl")" = 1 ] && jq -e ".baseline_run_id | contains(\"2026-10-28\")" "$TMP/th-ch1.jsonl" >/dev/null'
thw 2026-10-29 partial >/dev/null 2>&1; thw 2026-10-29 partial >/dev/null 2>&1
check "a partial day twice appends one row" '[ "$(jq -s "map(select(.meta.day == \"2026-10-29\")) | length" "$TL")" = 1 ]'
check "a partial row is never the newest ok row" '[ "$(newest_ok_day)" = 2026-10-28 ]'
thw 2026-10-29 ok >/dev/null 2>&1
check "an ok body over that partial day is the finalized revision" '[ "$(jq -s "map(select(.meta.day == \"2026-10-29\")) | map(.status) | join(\",\")" "$TL" | tr -d \")" = "partial,ok" ] && [ "$(newest_ok_day)" = 2026-10-29 ]'
check "every run_id is unique" '[ "$(jq -s "map(.run_id) | length - (unique | length)" "$TL")" = 0 ]'
printf '%s\n' '{"day": "2026-10-30", "status": "ok", "extra": 1, "config": {}, "metrics": {"a": 1}}' >"$TMP/th-bad.json"
python3 "$THR" write --body "$TMP/th-bad.json" --ledger "$TL" >/dev/null 2>&1; rcb=$?
check "an unknown body key is refused (exit 2) and nothing is appended" '[ "$rcb" = 2 ] && [ "$(jq -s "map(select(.meta.day == \"2026-10-30\")) | length" "$TL")" = 0 ]'

thw 2026-10-18 ok w2 >/dev/null 2>&1
check "an older day under another wiring is stored partial too, because feedback picks its newest ok row across every series" 'jq -e "select(.meta.day == \"2026-10-18\") | .status == \"partial\" and .meta.revision == \"backfill\"" "$TL" >/dev/null && [ "$(newest_ok_day)" = 2026-10-29 ]'

echo "13. the ledger row carries the refusal line of a denied row only"
CR="$FX/chain-refusal"; RS=8575c1a5-0000-4000-8000-000000000001
mkdir -p "$TMP/rl/j"
cp "$CR/journal.jsonl" "$TMP/rl/j/$RS.jsonl"
bash "$CR/make-chain-log.sh" "$TMP/rl" >"$TMP/rl/make.out" 2>&1 || bad "the chain log builds: $(head -c 300 "$TMP/rl/make.out")"
RUN_HOOK_CHAIN_SKIP_LOG="$TMP/rl/no-skips.jsonl" RUN_HOOK_CHAIN_RUN_LOG="$TMP/rl/hook-runs.jsonl" bun "$DIG" --transcript "$TMP/rl/j/$RS.jsonl" --denials-ledger "$FX/classifier-denials.jsonl" >"$TMP/rl/digest.json" 2>/dev/null || bad "the digest of the chain-refusal journal exits 0"
RF="$TMP/rl/fail.jsonl"
python3 "$LL" record --failures-ledger "$RF" --eval-ledger "$TMP/rl/eval.jsonl" --state-dir "$TMP/rl/state" --digest "$TMP/rl/digest.json" --worker N1 >"$TMP/rl/rec.out" 2>&1 || bad "record of the refusal digest exits 0: $(head -c 300 "$TMP/rl/rec.out")"
lrow() { jq -c --arg k "$1" 'select(.class == $k)' "$RF"; }
check "a secret-bearing refusal: the ledger row carries the redacted line, and the secret is in neither the digest nor the ledger" '[ "$(lrow denied/block-read-secrets | jq -r .refusal_line)" = "refused: API_TOKEN=<redacted> was read" ] && absent SECRETVALUE8575zq "$TMP/rl/digest.json" "$RF"'
check "a refusal longer than 240 code points is exactly 240 in the ledger row" '[ "$(lrow denied/read-clamp | jq ".refusal_line | explode | length")" = 240 ]'
check "a call with no recorded line, a classifier denial and a permission prompt carry null, never an empty string" '[ "$(lrow denied/guard-pr-check-literal | jq -c .refusal_line)" = null ] && [ "$(lrow denied/classifier:merge-without-review | jq -c .refusal_line)" = null ] && [ "$(lrow denied/permission-prompt | jq -c .refusal_line)" = null ] && [ "$(jq "select(.refusal_line == \"\")" "$RF" | wc -c | tr -d " ")" = 0 ]'
check "an aggregated row carries the first line its refused calls have" '[ "$(lrow denied/check-push-target | jq -r .refusal_line)" = "check-push-target: push to a remote that is not the fork is refused (agg2)" ]'
check "the key is on denied rows only, and the ledger validates" '[ "$(jq -s "map(select(.failure != \"denied\" and has(\"refusal_line\"))) | length" "$RF")" = 0 ] && python3 "$LL" validate "$RF" >/dev/null'
check "canary: no journal text reaches the ledger" 'absent -e CANARY8575zq -e TESTORIGIN8575 -e WRONGMEMBER8575 "$RF"'
drow="$(lrow denied/check-push-target)"
check "control: a denied row without the key (every row written before this change) still validates" '[ "$(jq "has(\"refusal_line\")" <<<"$(jq -c "del(.refusal_line)" <<<"$drow")")" = false ] && vrow "$(jq -c "del(.refusal_line)" <<<"$drow")"'
srow="$(jq -c 'select(.failure == "suite")' "$FL" | head -n 1)"
check "validate refuses a refusal_line on a suite row" '! vrow "$(jq -c ". + {refusal_line: \"x\"}" <<<"$srow")"'
check "validate refuses an empty refusal_line, a line break, a control character, 241 code points and a non-string" '! vrow "$(jq -c ".refusal_line = \"\"" <<<"$drow")" && ! vrow "$(jq -c ".refusal_line = \"a\\nb\"" <<<"$drow")" && ! vrow "$(jq -c ".refusal_line = \"a\\u0007b\"" <<<"$drow")" && ! vrow "$(jq -c ".refusal_line = (\"x\" * 241)" <<<"$drow")" && ! vrow "$(jq -c ".refusal_line = 7" <<<"$drow")"'
check "validate takes 240 code points and null" 'vrow "$(jq -c ".refusal_line = (\"x\" * 240)" <<<"$drow")" && vrow "$(jq -c ".refusal_line = null" <<<"$drow")"'
check "validate still refuses a free-text key such as message beside a valid refusal_line" '! vrow "$(jq -c ". + {message: \"x\"}" <<<"$drow")"'

echo "14. a refusal_line canary is not forwarded"
export JIRA_PROJECT_KEY=HIMMEL
FRT="$HERE/failure_router.py"; FRV="$HERE/failure_review.py"; TH="$HERE/tool-health.mjs"
PIN="$TMP/pin"; mkdir -p "$PIN/stub"
export TZ=UTC
export FAILURE_ROUTER_NOTIFY_CMD="$PIN/stub/route-notify"
export FAILURE_REVIEW_FRICTION_CMD=""
export HIMMEL_EVAL_CHANGES_LEDGER="$PIN/never-changes.jsonl"
export HIMMEL_FAILURE_ROUTES_LOG="$PIN/never-log.jsonl" HIMMEL_FAILURE_ROUTES_STATE="$PIN/never-state.json" HIMMEL_FAILURE_INBOX="$PIN/never-inbox.md" HIMMEL_FAILURE_REVIEW_DIR="$PIN/never-review"
export FAILURE_ROUTE_SWEEP_CMD="$PIN/stub/tripwire" FAILURE_ROUTE_INBOX_SEND="$PIN/stub/tripwire" FAILURE_ROUTE_JIRA="$PIN/stub/tripwire"
export CADENCE_ALERT_FILE="$PIN/cadence-alerts.log" CADENCE_ALERT_DEDUPE_DIR="$PIN/alert-sent" CADENCE_ALERT_SEND_CMD="$PIN/stub/tripwire" CADENCE_ALERT_SEND_FAILED_MARK="$PIN/alert-send-failed"
cat >"$PIN/stub/jira" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
printf '%s\n' "$*" >>"$d/calls.log"
op="$1"; shift
while [ $# -gt 0 ]; do case "$1" in --desc-file|--comment-file) cp "$2" "$d/body.$op.$(wc -l <"$d/calls.log")"; shift 2 ;; *) shift ;; esac; done
case "$op" in list) ;; create) echo "Created ACME-9001" ;; comment) echo "Comment added" ;; *) exit 9 ;; esac
EOF
cat >"$PIN/stub/notify" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$(dirname "$0")/notify.log"
EOF
cat >"$PIN/stub/route-notify" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$(dirname "$0")/route-notify.log"
EOF
cat >"$PIN/stub/tripwire" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$0 $*" >>"$(dirname "$0")/../tripwire.log"
EOF
chmod +x "$PIN/stub/jira" "$PIN/stub/notify" "$PIN/stub/route-notify" "$PIN/stub/tripwire"
PNOW=2026-10-07T12:00:00Z
touch "$PIN/go"
export HIMMEL_FAILURE_ROUTES_GO="$PIN/go"
pinrows() {
  local n
  for n in 1 2 3; do
    jq -nc --arg cls "$2" --argjson rl "$3" --arg w "N$n" --arg sid "8575c1a5-0000-4000-8000-00000000009$n" '
      {v:1, ts:"2026-10-07T08:00:00Z", host:"h", source:"scripts/eval/worker-digest/worker_ledger.py", kind:"leg-failure", session:$sid,
       leg:$w, console:"c", ticket:"ACME-8575", pr:2030, agent:{id:"main", role:"worker", kind:"k", model:"claude-opus-5-5"},
       class:$cls, failure:"denied", count:2, identical_retry:1, recovered:false, stopped:true, first_ts:1, last_ts:2, tool_call_ids:["t"], refusal_line:$rl}' >>"$1"
  done
}
pinrun() {
  local c="$PIN/$1"
  python3 "$FRT" route --ledger "$c/ledger.jsonl" --state "$c/state.json" --log "$c/log.jsonl" --inbox "$c/inbox.md" --now "$PNOW" --jira-bin "$PIN/stub/jira" --notify-cmd "$PIN/stub/notify" >"$c/route.out" 2>&1
  mkdir -p "$c/rv"
  python3 "$FRV" --live --ledger "$c/ledger.jsonl" --state "$c/rv/state.json" --log "$c/rv/log.jsonl" --inbox "$c/rv/inbox.md" --out-dir "$c/rv/out" --now "$PNOW" --jira-bin "$PIN/stub/jira" --notify-cmd "$PIN/stub/notify" >"$c/review.out" 2>&1
  HOME="$PIN/home" HIMMEL_EVAL_RUNS_LEDGER="$TMP/rl/eval.jsonl" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$c/th-fail.jsonl" TH_PATH="$TH" bun -e 'const { readToolHealth } = await import(process.env.TH_PATH); console.log(JSON.stringify(readToolHealth(process.env, new URLSearchParams("days=30"), Date.parse("2026-11-03T00:00:00Z"))))' >"$c/tool-health.json" 2>"$c/tool-health.err"
}
pinleaks() { grep -ril -e "$2" "$PIN/stub" "$PIN/$1" 2>/dev/null | grep -Ev '/(ledger|th-fail)\.jsonl$'; }
mkdir -p "$PIN/green" "$PIN/red"
pinrows "$PIN/green/ledger.jsonl" denied/guard-pr-check-literal '"CANARY8575fw"'
jq -c 'select(.failure == "denied") | .refusal_line = "CANARY8575fw"' "$RF" >"$PIN/green/th-fail.jsonl"
pinrun green
check "precondition: the router filed, the review ran live and sent its line, and the tool-health reader returned the denied class" '[ -s "$PIN/stub/calls.log" ] && grep -q "^create " "$PIN/stub/calls.log" && [ -s "$PIN/stub/notify.log" ] && [ -s "$PIN/green/rv/out/failure-review-2026-10-07.md" ] && grep -q "denied/block-read-secrets" "$PIN/green/tool-health.json"'
check "the review's router lines reach the stub notifier (chief line and INTAKE), and no real notifier seam, alert or friction scan ran" '[ -s "$PIN/stub/route-notify.log" ] && grep -q "^chief failure-router: " "$PIN/stub/route-notify.log" && grep -q "^intake ACME-9001 " "$PIN/stub/route-notify.log" && [ ! -e "$PIN/tripwire.log" ] && [ ! -e "$PIN/never-changes.jsonl" ] && [ ! -e "$PIN/cadence-alerts.log" ]'
check "precondition: the ledger rows under test do carry the canary" 'grep -qi CANARY8575fw "$PIN/green/ledger.jsonl" && grep -qi CANARY8575fw "$PIN/green/th-fail.jsonl"'
check "canary in refusal_line: absent from the Jira stub arguments and bodies, the review file, the notifier lines and the tool-health output" '[ -z "$(pinleaks green CANARY8575fw)" ]'
rm -f "$PIN/stub/calls.log" "$PIN/stub/notify.log" "$PIN"/stub/body.*
pinrows "$PIN/red/ledger.jsonl" denied/guard-canary8575fw null
jq -c 'select(.failure == "denied") | .class = "denied/guard-canary8575fw"' "$RF" >"$PIN/red/th-fail.jsonl"
pinrun red
check "RED control: the same canary in the class is found in the Jira stub, the review and the notifier output, so the pin is not vacuous" '[ -n "$(pinleaks red CANARY8575fw)" ] && grep -qi canary8575fw "$PIN/stub/calls.log"'

echo "15. a salus-rooted session records no refusal_line"
SR="$TMP/salus-root"; mkdir -p "$SR/.claude/logs"
SS=8575c1a5-0000-4000-8000-0000000000a1
sed 's#"sessionId"#"cwd": "'"$SR"'/w", "sessionId"#; s#8575c1a5-0000-4000-8000-000000000001#'"$SS"'#g' "$CR/journal.jsonl" >"$TMP/$SS.jsonl"
mklayout() {
  mkdir -p "$1/scripts/eval/worker-digest" "$1/.claude/logs" || return 1
  cp "$HERE/worker-digest.ts" "$HERE/chain-incidents.mjs" "$1/scripts/eval/worker-digest/" || return 1
  ln -s "$HERE/../../config-ui" "$1/scripts/config-ui" && ln -s "$HERE/../../hooks" "$1/scripts/hooks" && ln -s "$HERE/../../observability" "$1/scripts/observability" && ln -s "$HERE/../lane-quality" "$1/scripts/eval/lane-quality" && ln -s "$HERE/../../lib" "$1/scripts/lib" && ln -s "$HERE/../../lanes" "$1/scripts/lanes"
}
chainrow() { jq -cn --arg c "$1" --arg m "$2" --arg l "$3" '{ts:"2026-11-02T12:00:09.000Z",v:1,origin:"production",event:"PreToolUse",session:"sess-8575",callId:$c,tool:"Bash",invocation:"000000000c01",exit:2,elapsed:20,members:[{member:$m,occurrence:1,outcome:"deny",reason:"RULE",elapsed:11,denyLine:$l}]}'; }
layout_digest() { env -u RUN_HOOK_CHAIN_SKIP_LOG -u RUN_HOOK_CHAIN_RUN_LOG bun "$1/scripts/eval/worker-digest/worker-digest.ts" --transcript "$TMP/$SS.jsonl" --denials-ledger "$FX/classifier-denials.jsonl" 2>/dev/null; }
ISO="$TMP/iso-checkout"; ISO2="$TMP/iso-checkout-2"
if ! { mklayout "$ISO" && mklayout "$ISO2" && mklayout "$SR"; }; then bad "the checkout layouts build"; fi
chainrow toolu_unrelated9 block-git-stash.sh "refused: HIMMELUNRELATED8575" >"$ISO/.claude/logs/hook-runs.jsonl"
chainrow toolu_sec1 block-read-secrets.sh "refused: HIMMELCANARY8575ix" >"$ISO2/.claude/logs/hook-runs.jsonl"
chainrow toolu_sec1 block-read-secrets.sh "refused: SALUSCANARY8575ph" >"$SR/.claude/logs/hook-runs.jsonl"
check "precondition: the salus root's own log holds the canary deny row, and the journal is under that root" 'grep -q SALUSCANARY8575ph "$SR/.claude/logs/hook-runs.jsonl" && grep -q "\"cwd\": \"$SR/w\"" "$TMP/$SS.jsonl"'
layout_digest "$ISO" >"$TMP/salus-digest.json" || bad "the himmel-side layout digest of the salus-rooted journal exits 0"
layout_digest "$ISO2" >"$TMP/salus-ctl-himmel.json"
layout_digest "$SR" >"$TMP/salus-ctl.json"
check "control: default resolution is live, a layout whose own log holds the call's row carries that row's line" '[ "$(jq -r ".failures[] | select(.class == \"denied/block-read-secrets\") | .refusal_line" "$TMP/salus-ctl-himmel.json")" = "refused: HIMMELCANARY8575ix" ]'
check "RED control: the same digest rooted at the salus root reads the log of that root and carries the canary, so the null below is the root the digest runs from" 'grep -q SALUSCANARY8575ph "$TMP/salus-ctl.json"'
check "the himmel-side digest of the salus-rooted journal carries a null line for the call and no salus canary" '[ "$(jq -r ".failures[] | select(.class == \"denied/block-read-secrets\") | .refusal_line" "$TMP/salus-digest.json")" = null ] && absent SALUSCANARY8575ph "$TMP/salus-digest.json"'
SF="$TMP/salus-fail.jsonl"
python3 "$LL" record --failures-ledger "$SF" --eval-ledger "$TMP/salus-eval.jsonl" --state-dir "$TMP/salus-state" --digest "$TMP/salus-digest.json" --worker N1 >"$TMP/salus-rec.out" 2>&1 || bad "record of the salus-rooted digest exits 0: $(head -c 300 "$TMP/salus-rec.out")"
check "the salus-rooted session's denied rows carry a null refusal_line, and the canary is in no digest, ledger, marker or eval row" '[ "$(jq -s "map(select(.failure == \"denied\")) | length" "$SF")" -gt 0 ] && [ "$(jq -s "map(select(.failure == \"denied\" and .refusal_line != null)) | length" "$SF")" = 0 ] && absent SALUSCANARY8575ph "$TMP/salus-digest.json" "$SF" "$TMP/salus-eval.jsonl" "$TMP/salus-state/$SS.json"'
SP="$TMP/salus-projects"; mkdir -p "$SP/$MUH_DIR"
{ title ACME-8575-N9-salus "$SS"; cat "$TMP/$SS.jsonl"; } >"$SP/$MUH_DIR/$SS.jsonl"
python3 "$LL" backfill --since 2026-10-01 --projects "$SP" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$TMP/salus-bf-f.jsonl" --eval-ledger "$TMP/salus-bf-e.jsonl" --state-dir "$TMP/salus-bf-s" >"$TMP/salus-bf.out" 2>&1
check "backfill refuses the salus-rooted journal (salus=1) and writes nothing, the canary included" 'grep -q "salus=1" "$TMP/salus-bf.out" && [ ! -s "$TMP/salus-bf-f.jsonl" ] && [ ! -s "$TMP/salus-bf-e.jsonl" ] && absent SALUSCANARY8575ph "$TMP/salus-bf.out"'

echo "16. backfill --refresh: a corrected classifier reaches an old session without moving it in time"
R1=4670b000-0000-4000-8000-0000000000f1
OLD_E=2026-10-06T12:30:00Z; OLD_F=2026-10-06T12:31:00Z
setup_refresh() {
    local d="$1"; mkdir -p "$d/p/$MUH_DIR"
    { title ACME-4670-N1365-refresh "$R1"; sed "s#\"sessionId\"#\"cwd\": \"$TMP/w\", \"sessionId\"#" "$FX/classes.jsonl"; } >"$d/p/$MUH_DIR/$R1.jsonl"
    python3 "$LL" backfill --since 2026-10-01 --projects "$d/p" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$d/f.jsonl" --eval-ledger "$d/e.jsonl" --state-dir "$d/s" >/dev/null 2>&1
    jq -c --arg t "$OLD_E" '.ts = $t | del(.meta.digest_id, .meta.tool_failures)' "$d/e.jsonl" >"$d/e2" && mv "$d/e2" "$d/e.jsonl"
    jq -c --arg t "$OLD_F" '.ts = $t' "$d/f.jsonl" >"$d/f2" && mv "$d/f2" "$d/f.jsonl"
    local first; first="$(head -n 1 "$d/f.jsonl")"
    printf '%s\n' "$first" | jq -c --arg t "2026-10-06T12:32:00Z" '.ts = $t | .class = "error/TaskStop" | .failure = "error" | del(.refusal_line)' >>"$d/f.jsonl"
    jq -c 'del(.digest_id)' "$d/s/$R1.json" >"$d/m2" && mv "$d/m2" "$d/s/$R1.json"
}
rf() { env HIMMEL_LEDGER_REFRESH_STOP_AFTER="${2:-}" python3 "$LL" backfill --refresh --since 2026-10-01 --projects "$1/p" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$1/f.jsonl" --eval-ledger "$1/e.jsonl" --state-dir "$1/s"; }
D="$TMP/rf1"; setup_refresh "$D"
check "control: the old generation carries the stale error/TaskStop class" 'grep -q "\"class\":\"error/TaskStop\"" "$D/f.jsonl"'
rf "$D" >"$D/out" 2>&1 || bad "refresh exits 0: $(head -c 300 "$D/out")"
check "refresh reports one refreshed session" 'grep -q "refreshed=1 unchanged=0 refused=0 inconclusive=0" "$D/out"'
check "the refreshed eval row keeps the original ts and records refreshed_at and digest_id apart" 'jq -s "[.[] | select(.run_id == \"$R1\")] | length == 2 and .[-1].ts == \"$OLD_E\" and (.[-1].meta.refreshed_at | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$\")) and (.[-1].meta.digest_id | test(\"^[0-9a-f]{32}$\"))" "$D/e.jsonl" | grep -q true'
check "the eval row carries its paired failures, without refusal text" 'jq -s ".[-1].meta.tool_failures | type == \"array\" and length > 0 and all(has(\"refusal_line\") | not)" "$D/e.jsonl" | grep -q true'
check "the stale TaskStop class is gone end to end" 'absent "error/TaskStop" "$D/f.jsonl" && jq -s ".[-1].meta.tool_failures | all(.class != \"error/TaskStop\")" "$D/e.jsonl" | grep -q true'
check "every superseding failure row keeps its original ts and names the generation" 'jq -s --arg id "$(jq -s -r ".[-1].meta.digest_id" "$D/e.jsonl")" "all(.ts == \"$OLD_F\" and .meta.digest_id == \$id and (.meta.refreshed_at | type == \"string\"))" "$D/f.jsonl" | grep -q true'
check "refreshed failure rows pass the v1 validator, and so do old ones" 'python3 "$LL" validate "$D/f.jsonl" >/dev/null && python3 "$LL" validate "$TMP/bf-fail.jsonl" >/dev/null'
check "the marker carries the digest_id last" '[ "$(jq -r .digest_id "$D/s/$R1.json")" = "$(jq -s -r ".[-1].meta.digest_id" "$D/e.jsonl")" ]'
cp "$D/f.jsonl" "$D/f.after"
rf "$D" >"$D/out2" 2>&1
check "the same digest_id on the marker is a complete no-op" 'grep -q "refreshed=0 unchanged=1" "$D/out2" && [ "$(jq -s "[.[] | select(.run_id == \"$R1\")] | length" "$D/e.jsonl")" = 2 ] && cmp -s "$D/f.jsonl" "$D/f.after"'

D="$TMP/rf1"; X="$(jq -s -r ".[-1].meta.digest_id" "$D/e.jsonl")"
gen_b="$(jq -s -c '.[-1] | .meta.digest_id = "ffffffffffffffffffffffffffffffff"' "$D/e.jsonl")"; printf '%s\n' "$gen_b" >>"$D/e.jsonl"
jq -c '.digest_id = "ffffffffffffffffffffffffffffffff"' "$D/s/$R1.json" >"$D/m3" && mv "$D/m3" "$D/s/$R1.json"
rf "$D" >"$D/out3" 2>&1
check "a generation that comes back (A, B, A) is appended again, so the newest row is A" 'grep -q "refreshed=1" "$D/out3" && [ "$(jq -s -r ".[-1].meta.digest_id" "$D/e.jsonl")" = "$X" ] && [ "$(jq -s "[.[] | select(.run_id == \"$R1\")] | length" "$D/e.jsonl")" = 4 ]'

D="$TMP/rf2"; setup_refresh "$D"
rf "$D" eval >/dev/null 2>&1
check "crash after the eval write: the new eval row is in, the failures and marker are still old" '[ "$(jq -s "[.[] | select(.run_id == \"$R1\")] | length" "$D/e.jsonl")" = 2 ] && grep -q "error/TaskStop" "$D/f.jsonl" && [ "$(jq -r ".digest_id // \"none\"" "$D/s/$R1.json")" = none ]'
rf "$D" >"$D/out" 2>&1
check "the replay finishes the failures and the marker with no duplicate eval row" 'grep -q "refreshed=1" "$D/out" && [ "$(jq -s "[.[] | select(.run_id == \"$R1\")] | length" "$D/e.jsonl")" = 2 ] && absent "error/TaskStop" "$D/f.jsonl" && [ "$(jq -r .digest_id "$D/s/$R1.json")" != null ]'
D="$TMP/rf3"; setup_refresh "$D"
rf "$D" failures >/dev/null 2>&1
check "crash after the failures write: rows replaced, marker still old" 'absent "error/TaskStop" "$D/f.jsonl" && [ "$(jq -r ".digest_id // \"none\"" "$D/s/$R1.json")" = none ]'
cp "$D/f.jsonl" "$D/f.crash"
rf "$D" >/dev/null 2>&1
check "the replay repairs the marker with no duplicate row anywhere" '[ "$(jq -s "[.[] | select(.run_id == \"$R1\")] | length" "$D/e.jsonl")" = 2 ] && cmp -s "$D/f.jsonl" "$D/f.crash" && [ "$(jq -r .digest_id "$D/s/$R1.json")" != null ]'

D="$TMP/rf4"; setup_refresh "$D"; : >"$D/e.jsonl"; cp "$D/f.jsonl" "$D/f.before"
rf "$D" >"$D/out" 2>&1
rcr=0; rf "$D" >/dev/null 2>&1 || rcr=$?
check "a refused refresh is a failed session, exit 1" '[ "$rcr" = 1 ] && grep -q "failed=1" "$D/out" && jq -e ".attempt.state == \"failed\"" "$D/s/backfill.status" >/dev/null'
check "no original ok eval row: refused, never stamped with the refresh time" 'grep -q "refused=1" "$D/out" && grep -q "no original ok eval row" "$D/out" && [ ! -s "$D/e.jsonl" ] && cmp -s "$D/f.jsonl" "$D/f.before"'
D="$TMP/rf5"; setup_refresh "$D"; printf '{not json\n' >>"$D/p/$MUH_DIR/$R1.jsonl"; cp "$D/f.jsonl" "$D/f.before"; cp "$D/e.jsonl" "$D/e.before"
rf "$D" >"$D/out" 2>&1
check "a partial re-digest leaves the previous measurement untouched" 'grep -q "inconclusive=1" "$D/out" && cmp -s "$D/f.jsonl" "$D/f.before" && cmp -s "$D/e.jsonl" "$D/e.before"'
D="$TMP/rf6"; setup_refresh "$D"; printf '{"type":"system","subtype":"x","timestamp":"%s","sessionId":"%s"}\n' "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" "$R1" >>"$D/p/$MUH_DIR/$R1.jsonl"; cp "$D/f.jsonl" "$D/f.before"
rf "$D" >"$D/out" 2>&1
check "a live session is not refreshed" 'grep -q "live=1" "$D/out" && cmp -s "$D/f.jsonl" "$D/f.before"'
D="$TMP/rf7"; setup_refresh "$D"
crf() { HIMMEL_CGROUP_EVENTS_LEDGER="$D/cg.jsonl" rf "$D" >"$D/out" 2>&1; }
crf || bad "the refresh before the cgroup-oom row exits 0: $(head -c 300 "$D/out")"
check "control: no cgroup-oom row, no cause" 'jq -es "length > 0 and all(.[]; has(\"cause\") | not)" "$D/f.jsonl" >/dev/null'
printf '{"ts":"2026-10-06T12:00:30Z","cause":"cgroup-oom","ticket":"ACME-4670","unit":"x.scope"}\n' >"$D/cg.jsonl"
crf || bad "the refresh after the cgroup-oom row exits 0: $(head -c 300 "$D/out")"
check "a cgroup-oom row that arrives later is a refresh, and the stored rows gain the cause" 'grep -q "refreshed=1 unchanged=0" "$D/out" && jq -es "any(.[]; .cause == \"cgroup-oom\")" "$D/f.jsonl" >/dev/null'
crf
check "the same attribution is unchanged" 'grep -q "refreshed=0 unchanged=1" "$D/out"'
row1="$(head -n 1 "$TMP/rf1/f.jsonl")"
printf '%s\n' "$(printf '%s' "$row1" | jq -c '.meta.extra = 1')" >"$TMP/rf-bad1.jsonl"
printf '%s\n' "$(printf '%s' "$row1" | jq -c '.meta.refreshed_at = "yesterday"')" >"$TMP/rf-bad2.jsonl"
printf '%s\n' "$(printf '%s' "$row1" | jq -c '.meta = "x"')" >"$TMP/rf-bad3.jsonl"
check "the validator rejects any other meta key, a bad refreshed_at and a non-object meta" '! python3 "$LL" validate "$TMP/rf-bad1.jsonl" >/dev/null 2>&1 && ! python3 "$LL" validate "$TMP/rf-bad2.jsonl" >/dev/null 2>&1 && ! python3 "$LL" validate "$TMP/rf-bad3.jsonl" >/dev/null 2>&1'
check "a normal record also writes the paired snapshot" 'jq -e "select(.run_id == \"$SID\") | (.meta.digest_id | test(\"^[0-9a-f]{32}$\")) and (.meta.tool_failures | type == \"array\")" "$EL" >/dev/null'

echo "17. backfill --refresh keeps each session's attribution, Claude version and effort, and reads the eval ledger once"
AT_TICKET=ACME-4701
CV="$TMP/cv"; mkdir -p "$CV/vers" "$CV/bin1" "$CV/bin2" "$CV/cache/launch-logs" "$CV/nocache"
for v in 1.2.3 4.5.6; do printf '#!/bin/sh\n' >"$CV/vers/$v"; chmod +x "$CV/vers/$v"; done
ln -s "$CV/vers/1.2.3" "$CV/bin1/claude"; ln -s "$CV/vers/4.5.6" "$CV/bin2/claude"
printf 'headed-arm-worker: profile=worker-impl lane=native model=m role=worker session=attr-launch session_id=9863b000-0000-4000-8000-000000000001 launched=2026-10-23T00:00:00Z\n' >"$CV/cache/launch-logs/attr-launch.log"
cat >"$CV/count.py" <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
import worker_ledger
scans = [0]
real = worker_ledger.eval_runs.scan_rows
def counted(*a, **k):
    scans[0] += 1
    return real(*a, **k)
worker_ledger.eval_runs.scan_rows = counted
rc = worker_ledger.main(sys.argv[2:])
print("scans=%d" % scans[0])
sys.exit(rc)
EOF
setup_attr() {
    local d="$1" s; shift; mkdir -p "$d/p/$MUH_DIR"
    for s in "$@"; do
        { title ACME-4670-N1365-attr "$s"; sed "s#\"sessionId\"#\"cwd\": \"$TMP/w\", \"sessionId\"#" "$FX/classes.jsonl"; } >"$d/p/$MUH_DIR/$s.jsonl"
        bun "$DIG" --transcript "$d/p/$MUH_DIR/$s.jsonl" --denials-ledger "$FX/classifier-denials.jsonl" >"$d/$s.digest" 2>/dev/null
        env PATH="$CV/bin1:$PATH" CLAUDE_CODE_EFFORT_LEVEL=medium HIMMELCTL_CACHE_DIR="$CV/cache" python3 "$LL" record --failures-ledger "$d/f.jsonl" --eval-ledger "$d/e.jsonl" --state-dir "$d/s" --digest "$d/$s.digest" --worker N7777 --ticket "$AT_TICKET" --chief demo-chief --pr 4242 --doc himmel/x.md --launch-name attr-launch >/dev/null 2>&1
        jq -c 'del(.digest_id)' "$d/s/$s.json" >"$d/m2" && mv "$d/m2" "$d/s/$s.json"
    done
    jq -c 'del(.meta.digest_id, .meta.tool_failures)' "$d/e.jsonl" >"$d/e2" && mv "$d/e2" "$d/e.jsonl"
}
arf() { local d="$1"; shift; env PATH="$CV/bin2:$PATH" CLAUDE_CODE_EFFORT_LEVEL=xhigh HIMMELCTL_CACHE_DIR="$CV/nocache" "$@" backfill --refresh --since 2026-10-01 --projects "$d/p" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$d/f.jsonl" --eval-ledger "$d/e.jsonl" --state-dir "$d/s"; }
A1=9863b000-0000-4000-8000-000000000001; A2=9863b000-0000-4000-8000-000000000002; A3=9863b000-0000-4000-8000-000000000003
D="$TMP/at1"; setup_attr "$D" "$A1"
check "precondition: the original row carries the attribution, the Claude version and the effort" 'jq -e "select(.run_id == \"$A1\") | .lane == \"native\" and (.meta | .leg == \"N7777\" and .ticket == \"$AT_TICKET\" and .console == \"demo-chief\" and .pr == 4242 and .doc == \"himmel/x.md\" and .profile == \"worker-impl\" and .cli_version == \"1.2.3\" and .effort == \"medium\")" "$D/e.jsonl" >/dev/null && [ "$(jq -s "map(select(.session == \"$A1\" and .pr == 4242 and .console == \"demo-chief\" and .ticket == \"$AT_TICKET\" and .leg == \"N7777\")) | length" "$D/f.jsonl")" -gt 0 ]'
arf "$D" python3 -I "$HERE/worker_ledger.py" >"$D/out" 2>&1 || bad "attribution refresh exits 0: $(head -c 300 "$D/out")"
check "the refresh ran: one refreshed session, a second eval row" 'grep -q "refreshed=1 unchanged=0" "$D/out" && [ "$(jq -s "[.[] | select(.run_id == \"$A1\")] | length" "$D/e.jsonl")" = 2 ]'
check "the refreshed eval row keeps leg, ticket, pr, console, doc, profile and lane (the title names N1365)" 'jq -s -e ".[-1] | .lane == \"native\" and (.meta | .leg == \"N7777\" and .ticket == \"$AT_TICKET\" and .console == \"demo-chief\" and .pr == 4242 and .doc == \"himmel/x.md\" and .profile == \"worker-impl\")" "$D/e.jsonl" >/dev/null'
check "refresh without the launch log preserves the recorded role" 'jq -s -e "length == 2 and all(.[]; .meta.launch_role == \"worker\")" "$D/e.jsonl" >/dev/null'
check "every refreshed failure row keeps leg, console, ticket and pr" 'jq -s -e --arg s "$A1" "map(select(.session == \$s)) | length > 0 and all(.leg == \"N7777\" and .console == \"demo-chief\" and .ticket == \"$AT_TICKET\" and .pr == 4242)" "$D/f.jsonl" >/dev/null'
check "the refresh under another CLAUDE_CODE_EFFORT_LEVEL and claude version leaves meta.cli_version and meta.effort at the original values" 'jq -s -e ".[-1].meta | .cli_version == \"1.2.3\" and .effort == \"medium\"" "$D/e.jsonl" >/dev/null'
D="$TMP/at2"; setup_attr "$D" "$A1" "$A2" "$A3"
arf "$D" python3 -I "$CV/count.py" "$HERE" >"$D/out" 2>&1 || bad "counted refresh exits 0: $(head -c 300 "$D/out")"
check "one backfill --refresh over three sessions refreshes all three and scans the eval ledger once" 'grep -q "refreshed=3 unchanged=0" "$D/out" && grep -qx "scans=1" "$D/out"'
cat >"$CV/stale.py" <<'EOF'
import json
import os
import sys
sys.path.insert(0, sys.argv[1])
import worker_ledger
d, session = sys.argv[2], sys.argv[3]
evals, fails, state = d + "/e.jsonl", d + "/f.jsonl", d + "/s"
with open(d + "/" + session + ".digest", encoding="utf-8") as fh:
    digest = json.load(fh)
who = {"leg": None, "ticket": None, "console": None, "pr": None, "doc": None, "lane": None, "state_dir": state,
       "backfill": True, "launch_name": None, "kind": "worker"}
index = worker_ledger._OkIndex(evals)
print(worker_ledger.refresh(digest, who, fails, evals, index))
marker = state + "/" + session + ".json"
with open(marker, encoding="utf-8") as fh:
    saved = json.load(fh)
del saved["digest_id"]
with open(marker, "w", encoding="utf-8") as fh:
    json.dump(saved, fh)
print(worker_ledger.refresh(digest, who, fails, evals, index))
print("eval_rows=%d" % sum(1 for line in open(evals, encoding="utf-8") if session in line))
EOF
D="$TMP/at3"; setup_attr "$D" "$A1"
env HIMMELCTL_CACHE_DIR="$CV/nocache" python3 -I "$CV/stale.py" "$HERE" "$D" "$A1" >"$D/out" 2>&1
check "an index built before another writer's eval row does not append the generation a second time" 'grep -qx "eval_rows=2" "$D/out"'
cat >"$CV/partial.py" <<'EOF'
import json
import sys
sys.path.insert(0, sys.argv[1])
import worker_ledger
d, session = sys.argv[2], sys.argv[3]
evals, fails, state = d + "/e.jsonl", d + "/f.jsonl", d + "/s"
with open(d + "/" + session + ".digest", encoding="utf-8") as fh:
    digest = json.load(fh)
who = {"leg": None, "ticket": None, "console": None, "pr": None, "doc": None, "lane": None, "state_dir": state,
       "backfill": True, "launch_name": None, "kind": "worker"}
print(worker_ledger.refresh(digest, who, fails, evals, worker_ledger._OkIndex(evals)))
with open(evals, "rb") as fh:
    data = fh.read()
start = data.rstrip(b"\n").rfind(b"\n") + 1
cut = start + (len(data) - start) // 2
with open(evals, "wb") as fh:
    fh.write(data[:cut])
index = worker_ledger._OkIndex(evals)
with open(evals, "ab") as fh:
    fh.write(data[cut:])
marker = state + "/" + session + ".json"
with open(marker, encoding="utf-8") as fh:
    saved = json.load(fh)
del saved["digest_id"]
with open(marker, "w", encoding="utf-8") as fh:
    json.dump(saved, fh)
print(worker_ledger.refresh(digest, who, fails, evals, index))
print("eval_rows=%d" % sum(1 for line in open(evals, encoding="utf-8") if session in line))
EOF
D="$TMP/at4"; setup_attr "$D" "$A1"
env HIMMELCTL_CACHE_DIR="$CV/nocache" python3 -I "$CV/partial.py" "$HERE" "$D" "$A1" >"$D/out" 2>&1
check "an index built while another writer's row is half appended reads that row whole and appends nothing again" 'grep -qx "eval_rows=2" "$D/out"'
D="$TMP/at5"; setup_attr "$D" "$A1"
jq -c '.meta.pr = null' "$D/e.jsonl" >"$D/e3" && mv "$D/e3" "$D/e.jsonl"
arf "$D" python3 -I "$HERE/worker_ledger.py" >"$D/out" 2>&1 || bad "refresh over an eval row without a pr exits 0: $(head -c 300 "$D/out")"
check "a field the eval row lacks keeps the value its failure rows already carry" 'grep -q "refreshed=1" "$D/out" && jq -s -e --arg s "$A1" "map(select(.session == \$s)) | length > 0 and all(.pr == 4242)" "$D/f.jsonl" >/dev/null'
D="$TMP/at6"; setup_attr "$D" "$A1"
jq -c '.meta.leg = null | .meta.ticket = null' "$D/e.jsonl" >"$D/e3" && mv "$D/e3" "$D/e.jsonl"
arf "$D" python3 -I "$HERE/worker_ledger.py" >"$D/out" 2>&1 || bad "refresh over an eval row without a leg or ticket exits 0: $(head -c 300 "$D/out")"
check "the failure rows' old leg and ticket beat the journal title when the eval row has none" 'grep -q "refreshed=1" "$D/out" && jq -s -e --arg s "$A1" --arg t "$AT_TICKET" "map(select(.session == \$s)) | length > 0 and all(.leg == \"N7777\" and .ticket == \$t)" "$D/f.jsonl" >/dev/null'
check "and the refreshed eval row takes the same leg and ticket, not the title's" 'jq -s -e --arg t "$AT_TICKET" ".[-1].meta | .leg == \"N7777\" and .ticket == \$t" "$D/e.jsonl" >/dev/null'
D="$TMP/at7"; setup_attr "$D" "$A1"
jq -c '.meta.leg = null | .meta.ticket = null' "$D/e.jsonl" >"$D/e3" && mv "$D/e3" "$D/e.jsonl"
arf "$D" HIMMEL_LEDGER_REFRESH_STOP_AFTER=eval python3 -I "$HERE/worker_ledger.py" >"$D/out1" 2>&1
arf "$D" python3 -I "$HERE/worker_ledger.py" >"$D/out" 2>&1 || bad "replayed refresh exits 0: $(head -c 300 "$D/out")"
check "a replay after a crash following the eval write keeps the held leg and ticket on the failure rows" 'grep -q "refreshed=1" "$D/out" && jq -s -e --arg s "$A1" --arg t "$AT_TICKET" "map(select(.session == \$s)) | length > 0 and all(.leg == \"N7777\" and .ticket == \$t)" "$D/f.jsonl" >/dev/null'
D="$TMP/at8"; setup_attr "$D" "$A1"
jq -c '.meta.leg = "N8888"' "$D/e.jsonl" >"$D/e3" && mv "$D/e3" "$D/e.jsonl"
arf "$D" python3 -I "$HERE/worker_ledger.py" >"$D/out" 2>&1 || bad "refresh over an eval row with another leg exits 0: $(head -c 300 "$D/out")"
check "the eval row's leg beats the old failure rows' leg on both refreshed rows" 'grep -q "refreshed=1" "$D/out" && jq -s -e ".[-1].meta.leg == \"N8888\"" "$D/e.jsonl" >/dev/null && jq -s -e --arg s "$A1" "map(select(.session == \$s)) | length > 0 and all(.leg == \"N8888\")" "$D/f.jsonl" >/dev/null'

echo "18. backfill --refresh keeps a failure row's stored refusal line when the re-digest cannot read one"
K1=9877c1a5-0000-4000-8000-000000000001
CKLOG=(RUN_HOOK_CHAIN_SKIP_LOG="$TMP/rl/no-skips.jsonl" RUN_HOOK_CHAIN_RUN_LOG="$TMP/rl/hook-runs.jsonl")
ck_setup() {
    local d="$1"; mkdir -p "$d/p/$MUH_DIR"
    { title ACME-4670-N1365-keep "$K1"; sed "s#\"sessionId\"#\"cwd\": \"$TMP/w\", \"sessionId\"#; s#$RS#$K1#g" "$CR/journal.jsonl"; } >"$d/p/$MUH_DIR/$K1.jsonl"
    env "${CKLOG[@]}" python3 "$LL" backfill --since 2026-10-01 --projects "$d/p" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$d/f.jsonl" --eval-ledger "$d/e.jsonl" --state-dir "$d/s" >"$d/setup.out" 2>&1
    cp "$d/f.jsonl" "$d/f.before"; jq -r .digest_id "$d/s/$K1.json" >"$d/id.before"
}
ck_stale() { jq -c '.digest_id = "ffffffffffffffffffffffffffffffff"' "$1/s/$K1.json" >"$1/m2" && mv "$1/m2" "$1/s/$K1.json"; }
ckr() { local d="$1"; shift; env "$@" python3 "$LL" backfill --refresh --since 2026-10-01 --projects "$d/p" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$d/f.jsonl" --eval-ledger "$d/e.jsonl" --state-dir "$d/s"; }
lmap() { jq -S -c -s 'map(select(.failure == "denied")) | map({(.class + "@" + .agent.id): .refusal_line}) | add' "$1"; }
D="$TMP/ck1"; ck_setup "$D"
check "precondition: the recorded session stores lines on some denied rows and null on others" '[ "$(jq -s "map(select(.refusal_line != null)) | length" "$D/f.before")" -ge 3 ] && [ "$(jq -s "map(select(.failure == \"denied\" and .refusal_line == null)) | length" "$D/f.before")" -ge 1 ] && [ -s "$D/id.before" ]'
ckr "$D" >"$D/out" 2>&1 || bad "refresh without the chain log exits 0: $(head -c 300 "$D/out")"
check "a re-digest that reads the same lines, or carries the stored ones, is a no-op: unchanged, ledger and marker id untouched" 'grep -q "refreshed=0 unchanged=1" "$D/out" && cmp -s "$D/f.jsonl" "$D/f.before" && [ "$(jq -r .digest_id "$D/s/$K1.json")" = "$(cat "$D/id.before")" ]'
D="$TMP/ck2"; ck_setup "$D"; ck_stale "$D"
jq -c 'if .class == "denied/guard-pr-check-literal" then del(.refusal_line) else . end' "$D/f.before" >"$D/f.jsonl"
ckr "$D" >"$D/out" 2>&1 || bad "refresh of a stale generation exits 0: $(head -c 300 "$D/out")"
check "the refresh ran (a stale marker id), and rewrote the failure rows" 'grep -q "refreshed=1 unchanged=0" "$D/out" && jq -s -e "all(.meta.refreshed_at | type == \"string\")" "$D/f.jsonl" >/dev/null'
check "every stored refusal line survives a refresh whose re-digest has none, each on its own (agent, class) row" '[ "$(jq -s "map(select(.refusal_line != null)) | length" "$D/f.jsonl")" -ge 3 ] && [ "$(lmap "$D/f.jsonl")" = "$(lmap "$D/f.before")" ]'
check "the carried line is the same text the original recording wrote" '[ "$(jq -r "select(.class == \"denied/block-read-secrets\") | .refusal_line" "$D/f.jsonl")" = "refused: API_TOKEN=<redacted> was read" ]'
check "a class with a null stored line, or none stored (key absent), stays null and a row of another class never takes a line" 'jq -s -e "map(select(.class == \"denied/guard-pr-check-literal\" or .class == \"denied/permission-prompt\")) | length >= 2 and all(.refusal_line == null)" "$D/f.jsonl" >/dev/null'
check "a non-denied row never gains the key, and the ledger validates" '[ "$(jq -s "map(select(.failure != \"denied\" and has(\"refusal_line\"))) | length" "$D/f.jsonl")" = 0 ] && python3 "$LL" validate "$D/f.jsonl" >/dev/null'
check "the generation id of the carried rows is the one the original recording had (the carried lines are part of the measurement)" '[ "$(jq -s -r ".[0].meta.digest_id" "$D/f.jsonl")" = "$(cat "$D/id.before")" ] && [ "$(jq -r .digest_id "$D/s/$K1.json")" = "$(cat "$D/id.before")" ]'
D="$TMP/ck3"; ck_setup "$D"; ck_stale "$D"
jq -c 'if .class == "denied/block-read-secrets" then .refusal_line = "STALE stored line" else . end' "$D/f.before" >"$D/f.jsonl"
ckr "$D" "${CKLOG[@]}" >"$D/out" 2>&1 || bad "refresh with the chain log exits 0: $(head -c 300 "$D/out")"
check "a re-digest that reads a new line replaces the stored one" '[ "$(jq -r "select(.class == \"denied/block-read-secrets\") | .refusal_line" "$D/f.jsonl")" = "refused: API_TOKEN=<redacted> was read" ] && [ "$(lmap "$D/f.jsonl")" = "$(lmap "$D/f.before")" ]'
D="$TMP/ck4"; ck_setup "$D"; ck_stale "$D"
jq -c 'if .class == "denied/block-read-secrets" then .refusal_line = ("x" * 241) else . end' "$D/f.before" >"$D/f.jsonl"
ckr "$D" >"$D/out" 2>&1 || bad "refresh over an invalid stored line exits 0: $(head -c 300 "$D/out")"
check "a stored line that does not validate is not carried: the row is null, the refresh still succeeds and the ledger validates" 'grep -q "refreshed=1" "$D/out" && [ "$(jq -c "select(.class == \"denied/block-read-secrets\") | .refusal_line" "$D/f.jsonl")" = null ] && python3 "$LL" validate "$D/f.jsonl" >/dev/null'
D="$TMP/ck5"; ck_setup "$D"; ck_stale "$D"
jq -c 'if .class == "denied/block-read-secrets" then .agent.id = "other-agent-9877" else . end' "$D/f.before" >"$D/f.jsonl"
ckr "$D" >"$D/out" 2>&1 || bad "refresh over another agent's stored row exits 0: $(head -c 300 "$D/out")"
check "a stored line under another agent id is never carried onto this agent's row of the same class" 'grep -q "refreshed=1" "$D/out" && [ "$(jq -c "select(.class == \"denied/block-read-secrets\") | .refusal_line" "$D/f.jsonl")" = null ] && absent other-agent-9877 "$D/f.jsonl"'
D="$TMP/ck6"; ck_setup "$D"; ck_stale "$D"
sed "s#\"cwd\": \"$TMP/w\"#\"cwd\": \"$TMP/salus-root/w\"#" "$D/p/$MUH_DIR/$K1.jsonl" >"$D/j2" && mv "$D/j2" "$D/p/$MUH_DIR/$K1.jsonl"
cp "$D/s/$K1.json" "$D/m.before"
ckr "$D" >"$D/out" 2>&1 || bad "refresh over a salus-rooted journal exits 0: $(head -c 300 "$D/out")"
check "a salus-rooted session is skipped before any digest: backfill refuses it, so the refresh neither reads nor rewrites its rows (the salus skip wins, nothing is carried or recorded)" 'grep -q "salus=1" "$D/out" && grep -q "refreshed=0" "$D/out" && cmp -s "$D/f.jsonl" "$D/f.before" && cmp -s "$D/s/$K1.json" "$D/m.before"'

echo "19. backfill reads the eval ledger once and stops at its budget"
VOL="$HERE/fixtures/backfill-volume.py"
# shellcheck source=../../lib/timeout-bin.sh
. "$HERE/../../lib/timeout-bin.sh"
D="$TMP/vol1"; mkdir -p "$D"
${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 120} python3 -I "$VOL" "$HERE" "$D" "$TMP/digest.json" 300 >"$D/out" 2>&1 || bad "a 300-session backfill exits 0: $(head -c 300 "$D/out")"
check "300 sessions are all recorded and the eval ledger is never rescanned per session" 'grep -q "^rc=0 scans=[01] marks=300 " "$D/out" && [ "$(lines "$D/e.jsonl")" = 300 ]'
check "the run finishes inside a one-minute budget" 'awk -F"seconds=" "/seconds=/{f = 1; if (\$2 >= 60) slow = 1} END {exit !f || slow}" "$D/out"'
D="$TMP/vol2"; mkdir -p "$D"
${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 120} python3 -I "$VOL" "$HERE" "$D" "$TMP/digest.json" 20 1 0.3 >"$D/out1" 2>&1 || bad "the budgeted backfill fixture runs: $(head -c 300 "$D/out1")"
check "a spent budget defers the rest and exits 3, never a complete success" 'grep -q "^rc=3 " "$D/out1" && grep -q "deferred=[1-9]" "$D/out1" && ! grep -q "marks=20 " "$D/out1" && jq -e ".attempt.state == \"partial\" and .attempt.deferred > 0 and .last_success_ts == null and .latest_event_ts == null" "$D/s/backfill.status" >/dev/null'
${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 120} python3 -I "$VOL" "$HERE" "$D" "$TMP/digest.json" 20 >"$D/out2" 2>&1 || bad "the resumed backfill exits 0: $(head -c 300 "$D/out2")"
check "the next run resumes from the markers and finishes the rest without a duplicate row" 'grep -q "^rc=0 .*marks=20 " "$D/out2" && [ "$(lines "$D/e.jsonl")" = 20 ]'

echo "20. a failed digest is counted, exits 1, leaves no ok marker and is digested again"
FD="$TMP/faildig"; mkdir -p "$FD/nobun" "$FD/bin"
ln -s "$(command -v git)" "$FD/nobun/git"; ln -s "$(command -v stat)" "$FD/nobun/stat"
PY="$(python3 -c 'import sys; print(sys.executable)')"
printf '#!/bin/sh\nexit 3\n' >"$FD/bin/crash"
printf '#!/bin/sh\necho not-json\n' >"$FD/bin/badjson"
printf '#!/bin/sh\necho "[1]"\n' >"$FD/bin/notobject"
printf '#!/bin/sh\necho "{\\"status\\":\\"ok\\",\\"session\\":\\"nope\\"}"\n' >"$FD/bin/valueerror"
printf '#!/bin/sh\nexec sleep 30\n' >"$FD/bin/hang"
chmod +x "$FD/bin/"*
F1=4670b000-0000-4000-8000-0000000000a1
jline() { printf '{"type":"user","timestamp":"%s","cwd":"%s","sessionId":"%s","message":{"role":"user","content":"go"}}\n' "$1" "$2" "$3"; }
fjournal() { mkdir -p "$1/p/$MUH_DIR"; { title ACME-8942-N1-fail "$F1"; jline 2026-10-05T10:00:00.000Z "$TMP/w" "$F1"; } >"$1/p/$MUH_DIR/$F1.jsonl"; }
fargs() { fa=(backfill --since 2026-10-01 --projects "$1/p" --failures-ledger "$1/f.jsonl" --eval-ledger "$1/e.jsonl" --state-dir "$1/s"); }
fbf() { local d="$1" bunstub="$2" fa; fargs "$d"
  mkdir -p "$d/stub"; rm -f "$d/stub/bun"; [ -z "$bunstub" ] || [ "$bunstub" = real ] || ln -s "$FD/bin/$bunstub" "$d/stub/bun"
  case "$bunstub" in
    '') env PATH="$FD/nobun" "$PY" "$LL" "${fa[@]}" ;;
    real) "$PY" "$LL" "${fa[@]}" ;;
    hang) env PATH="$d/stub:$PATH" "$PY" -c 'import sys; sys.path.insert(0, sys.argv[1]); import worker_ledger as w; w.DIGEST_TIMEOUT = 1; sys.exit(w.main(sys.argv[2:]))' "$HERE" "${fa[@]}" ;;
    *) env PATH="$d/stub:$PATH" "$PY" "$LL" "${fa[@]}" ;;
  esac
}
for mode in '' crash badjson notobject hang valueerror; do
  name="${mode:-missing-bun}"; d="$FD/$name"; fjournal "$d"
  fbf "$d" "$mode" >"$d/out" 2>&1; rc=$?
  check "$name: failed=1 in the output and exit 1" '[ "$rc" = 1 ] && grep -q "^backfill: .* settled=0 failed=1" "$d/out"'
  check "$name: no ok marker is left and the status says failed" '[ "$(jq -r .status "$d/s/$F1.json" 2>/dev/null)" != ok ] && jq -e ".attempt.state == \"failed\" and .attempt.failed == 1 and .last_success_ts == null and .latest_event_ts == null" "$d/s/backfill.status" >/dev/null'
  fbf "$d" real >"$d/out2" 2>&1; rc=$?
  check "$name: the next run digests the session again and exits 0" '[ "$rc" = 0 ] && grep -q "settled=1 failed=0" "$d/out2" && [ "$(jq -r .status "$d/s/$F1.json")" = ok ]'
done
if [ "$(id -u)" -eq 0 ]; then echo "  skip unreadable journal: chmod 000 takes nothing away from root"; else
  d="$FD/unreadable"; fjournal "$d"; chmod 000 "$d/p/$MUH_DIR/$F1.jsonl"
  fbf "$d" real >"$d/out" 2>&1; rc=$?
  chmod 644 "$d/p/$MUH_DIR/$F1.jsonl"
  check "an unreadable journal is counted as failed, not a traceback" '[ "$rc" = 1 ] && grep -q "settled=0 failed=1" "$d/out" && ! grep -q Traceback "$d/out"'
fi

d="$FD/vanished"; fjournal "$d"; FV=4670b000-0000-4000-8000-0000000000a9
{ title ACME-8942-N3-vanished "$FV"; jline 2026-10-05T10:00:00.000Z "$TMP/w" "$FV"; } >"$d/p/$MUH_DIR/$FV.jsonl"
printf '#!/bin/sh\nrm -f "%s"\nexec "%s" "$@"\n' "$d/p/$MUH_DIR/$FV.jsonl" "$(command -v bun)" >"$FD/bin/delete-next"; chmod +x "$FD/bin/delete-next"
fbf "$d" delete-next >"$d/out" 2>&1; rc=$?
check "a journal deleted after the listing is skipped, not failed: exit 0, the rest settled" '[ "$rc" = 0 ] && grep -q "settled=1 failed=0" "$d/out" && grep -qx "changed, gone or marked meanwhile: 1" "$d/out" && ! grep -q Traceback "$d/out"'
d="$FD/vanished-mid"; fjournal "$d"
printf '#!/bin/sh\nrm -f "%s"\nexit 3\n' "$d/p/$MUH_DIR/$F1.jsonl" >"$FD/bin/delete"; chmod +x "$FD/bin/delete"
fbf "$d" delete >"$d/out" 2>&1; rc=$?
check "a journal deleted while it is digested is skipped: exit 0 and no row or marker" '[ "$rc" = 0 ] && grep -q "settled=0 failed=0" "$d/out" && [ ! -e "$d/s/$F1.json" ] && [ ! -s "$d/e.jsonl" ]'
if [ "$(id -u)" -ne 0 ]; then
  d="$FD/locked-mid"; fjournal "$d"
  printf '#!/bin/sh\nchmod 000 "%s"\nexit 3\n' "$d/p/$MUH_DIR" >"$FD/bin/lock"; chmod +x "$FD/bin/lock"
  fbf "$d" lock >"$d/out" 2>&1; rc=$?
  chmod 755 "$d/p/$MUH_DIR"
  check "a journal whose folder is locked while it is digested counts as failed" '[ "$rc" = 1 ] && grep -q "settled=0 failed=1" "$d/out"'
fi
d="$FD/norestamp"; fjournal "$d"
fbf "$d" real >"$d/out" 2>&1 || bad "the first run exits 0: $(head -c 300 "$d/out")"
mkdir -p "$d/stub" "$d/nocache"
printf '#!/bin/sh\ncase "$*" in *--git-common-dir) exec "%s" "$@" ;; esac\necho x >>"%s"\nexit 1\n' "$(command -v git)" "$d/git.calls" >"$d/stub/git"; chmod +x "$d/stub/git"
fargs "$d"
env PATH="$d/stub:$PATH" HIMMELCTL_CACHE_DIR="$d/nocache" "$PY" "$LL" "${fa[@]}" >"$d/out" 2>&1; rc=$?
check "a recorded session with no launch record to gain is not rebuilt on the next run" '[ "$rc" = 0 ] && grep -q "already=1 .*settled=1 failed=0" "$d/out" && [ ! -e "$d/git.calls" ]'

echo "21. freshness: only a complete run moves the watermarks, and only a settled session counts"
d="$FD/fresh"; fjournal "$d"
F2=4670b000-0000-4000-8000-0000000000a2; F3=4670b000-0000-4000-8000-0000000000a3
{ title ACME-2-N8-phi "$F2"; jline 2026-10-09T10:00:00.000Z "$TMP/salus-root/w" "$F2"; } >"$d/p/$MUH_DIR/$F2.jsonl"
fbf "$d" real >"$d/out" 2>&1 || bad "the good run exits 0: $(head -c 300 "$d/out")"
st="$d/s/backfill.status"
check "a good run publishes ok, its success time and the newest settled entry, not the excluded journal's" 'grep -q "salus=1 .*settled=1 failed=0" "$d/out" && jq -e ".attempt.state == \"ok\" and .attempt.settled == 1 and (.last_success_ts | type == \"string\") and .latest_event_ts == \"2026-10-05T10:00:00Z\"" "$st" >/dev/null'
check "the excluded session reaches neither ledger, marker nor status" 'absent "$F2" "$d/e.jsonl" "$st" && [ ! -e "$d/s/$F2.json" ]'
jq -c '.last_success_ts = "2026-10-05T11:00:00Z"' "$st" >"$d/st" && mv "$d/st" "$st"
{ title ACME-8942-N2-broken "$F3"; jline 2026-10-08T10:00:00.000Z "$TMP/w" "$F3"; } >"$d/p/$MUH_DIR/$F3.jsonl"
fbf "$d" crash >"$d/out" 2>&1; rc=$?
check "a failed run keeps both earlier watermarks and reports settled and failed apart" '[ "$rc" = 1 ] && jq -e ".attempt.state == \"failed\" and .attempt.settled == 1 and .attempt.failed == 1 and .last_success_ts == \"2026-10-05T11:00:00Z\" and .latest_event_ts == \"2026-10-05T10:00:00Z\"" "$st" >/dev/null'
mkdir -p "$d/stub"; rm -f "$d/stub/bun"; ln -s "$FD/bin/hang" "$d/stub/bun"
fargs "$d"
. "$HERE/../../lib/timeout-bin.sh"
if [ -z "${_TIMEOUT_BIN:-}" ]; then echo "  skip a killed run: no timeout binary on this host"; else
  env PATH="$d/stub:$PATH" "$_TIMEOUT_BIN" 3 "$PY" "$LL" "${fa[@]}" >"$d/out" 2>&1; rc=$?
  check "a killed run stays running and keeps the watermarks" '[ "$rc" = 124 ] && jq -e ".attempt.state == \"running\" and .latest_event_ts == \"2026-10-05T10:00:00Z\"" "$st" >/dev/null'
fi
fbf "$d" real >"$d/out" 2>&1 || bad "the retry exits 0: $(head -c 300 "$d/out")"
check "the retry settles both and moves the watermarks forward" 'jq -e ".attempt.state == \"ok\" and .attempt.settled == 2 and .last_success_ts > \"2026-10-05T11:00:00Z\" and .latest_event_ts == \"2026-10-08T10:00:00Z\"" "$st" >/dev/null'

jline 2026-10-09T12:00:00.000Z "$TMP/w" "$F1" >>"$d/p/$MUH_DIR/$F1.jsonl"
fbf "$d" real >"$d/out" 2>&1 || bad "the run over a resumed session exits 0: $(head -c 300 "$d/out")"
check "entries added after a session was digested never move the event watermark" 'jq -e ".attempt.state == \"ok\" and .latest_event_ts == \"2026-10-08T10:00:00Z\"" "$st" >/dev/null'
if ! command -v flock >/dev/null 2>&1; then echo "  skip the status lock: no flock command on this host"; else
  exec 8>"$st.lock"; flock -x 8
  fargs "$d"; "$PY" "$LL" "${fa[@]}" >"$d/out" 2>&1 8>&- & bfpid=$!
  "$PY" -I -S - "$bfpid" "$st.lock" <<'PY' || bad "could not observe the status lock"
import os, sys, time

pid, path = sys.argv[1:]
inode = str(os.stat(path).st_ino)
deadline = time.monotonic() + 2
while time.monotonic() < deadline:
    try:
        with open("/proc/locks") as locks:
            if any(line.split()[1:6] == ["->", "FLOCK", "ADVISORY", "WRITE", pid]
                   and line.split()[6].endswith(":" + inode) for line in locks):
                break
    except (FileNotFoundError, PermissionError):
        time.sleep(max(0, deadline - time.monotonic()))
        break
    time.sleep(0.02)
PY
  check "a status publication waits for the writer that holds the lock" 'kill -0 "$bfpid" 2>/dev/null'
  flock -u 8; exec 8>&-
  wait "$bfpid" || bad "the blocked run finishes once the lock is free: $(head -c 300 "$d/out")"
fi

echo "15. a failure whose window holds a cgroup-oom row of its ticket gets cause cgroup-oom"
CO=4670c1a5-0000-4000-8000-0000000000c9
jq -c --arg s "$CO" '.session = $s' "$TMP/digest.json" >"$TMP/co.json"
corow() { printf '{"v":1,"ts":"%s","unit":"himmel-batch-suite-1-1.scope","class":"suite","cause":"%s","ticket":"%s"}\n' "$1" "$2" "$3"; }
crec() { rm -rf "$TMP/co-state" "$TMP/co-f.jsonl" "$TMP/co-e.jsonl"; HIMMEL_CGROUP_EVENTS_LEDGER="$TMP/co-events.jsonl" python3 "$LL" record --failures-ledger "$TMP/co-f.jsonl" --eval-ledger "$TMP/co-e.jsonl" --state-dir "$TMP/co-state" --digest "$TMP/co.json" "$@" >"$TMP/co.out" 2>&1; }
timed='[.[] | select(.first_ts != null)]'
corow 2026-10-06T12:00:30Z cgroup-oom ACME-4670 >"$TMP/co-events.jsonl"
crec --ticket ACME-4670 || bad "the cgroup-oom record exits 0: $(head -c 300 "$TMP/co.out")"
check "every timed failure in the window gets cause cgroup-oom" 'jq -es "$timed | length > 0 and all(.[]; .cause == \"cgroup-oom\")" "$TMP/co-f.jsonl" >/dev/null'
check "a row with the cause still validates" 'python3 "$LL" validate "$TMP/co-f.jsonl" >/dev/null'
corow 2026-10-06T12:00:30.123Z cgroup-oom ACME-4670 >"$TMP/co-events.jsonl"
crec --ticket ACME-4670 || bad "the millisecond record exits 0: $(head -c 300 "$TMP/co.out")"
check "a millisecond timestamp joins too" 'jq -es "$timed | length > 0 and all(.[]; .cause == \"cgroup-oom\")" "$TMP/co-f.jsonl" >/dev/null'
{ corow 2026-10-07T12:00:30Z cgroup-oom ACME-4670; corow 2026-10-06T12:00:30Z cgroup-oom ACME-9; corow 2026-10-06T12:00:30Z scoped ACME-4670; echo torn; } >"$TMP/co-events.jsonl"
crec --ticket ACME-4670 || bad "the control record exits 0: $(head -c 300 "$TMP/co.out")"
check "control: another day, another ticket or another cause gives no cause" 'jq -es "length > 0 and all(.[]; has(\"cause\") | not)" "$TMP/co-f.jsonl" >/dev/null'
printf '{"ts":"2026-10-06T12:00:30Z","cause":"cgroup-oom","unit":"x.scope"}\n' >"$TMP/co-events.jsonl"
crec || bad "the ticketless record exits 0: $(head -c 300 "$TMP/co.out")"
check "control: a session and a row with no ticket never join" 'jq -es "length > 0 and all(.[]; has(\"cause\") | not)" "$TMP/co-f.jsonl" >/dev/null'
rm -f "$TMP/co-events.jsonl" && mkdir "$TMP/co-events.jsonl"
crec --ticket ACME-4670; urc=$?
check "an unreadable events ledger records the rows without a cause" '[ "$urc" = 0 ] && jq -es "length > 0 and all(.[]; has(\"cause\") | not)" "$TMP/co-f.jsonl" >/dev/null'
check "validate refuses any other cause" '! vrow "$(jq -c ".cause = \"flaky\"" <<<"$row1")"'

echo "22. an unchanged journal is not read again, and a spent budget opens none"
NR="$TMP/noread"; NP="$NR/p/$MUH_DIR"; mkdir -p "$NP"
N1=1283600a-0000-4000-8000-000000000001; N2=1283600a-0000-4000-8000-000000000002; N3=1283600a-0000-4000-8000-000000000003
for s in "$N1" "$N2"; do { title ACME-1-N1-read "$s"; sed "s#\"sessionId\"#\"cwd\": \"$TMP/w\", \"sessionId\"#" "$FX/classes.jsonl" | grep '^{.*}$'; } >"$NP/$s.jsonl"; done
{ title ACME-2-N8-phi "$N3"; jline 2026-10-05T10:00:00.000Z "$TMP/salus-root/w" "$N3"; } >"$NP/$N3.jsonl"
cat >"$NR/opened.py" <<'EOF'
import itertools, os, sys
sys.path.insert(0, sys.argv[1])
import worker_ledger as w
root, clock, opened = sys.argv[2], sys.argv[3], []
sys.addaudithook(lambda e, a: e == "open" and str(a[0]).startswith(root) and opened.append(os.path.basename(a[0])))
if clock == "spent":
    ticks = itertools.count(0, 10**6)
    w.time.monotonic = lambda: next(ticks)
elif clock == "after-first":
    w.time.monotonic = lambda: 10**6 if opened else 0
rc = w.main(sys.argv[4:])
print("rc=%d opened=%s" % (rc, ",".join(sorted({n[35] for n in opened})) or "none"))
EOF
nr() {
  local d="$NR/$1" clock="$2"; shift 2
  python3 "$NR/opened.py" "$HERE" "$NP" "$clock" backfill --since 2026-10-01 --projects "$NR/p" --denials-ledger "$FX/classifier-denials.jsonl" --failures-ledger "$d.f" --eval-ledger "$d.e" --state-dir "$d" "$@"
}
nr a live >"$NR/1.out" 2>&1
check "control: the first run reads every journal and settles the two digested ones" 'grep -q "^rc=0 opened=1,2,3$" "$NR/1.out" && grep -q "salus=1 .*settled=2 failed=0" "$NR/1.out"'
cp "$NR/a.f" "$NR/f.first"; cp "$NR/a.e" "$NR/e.first"; jq -c 'del(.attempt.ts, .last_success_ts)' "$NR/a/backfill.status" >"$NR/st.first"
nr a live >"$NR/2.out" 2>&1
check "the second run opens only the salus-rooted journal, which keeps no head" 'grep -q "^rc=0 opened=3$" "$NR/2.out" && [ -z "$(find "$NR/a" -name "$N3*")" ]'
check "and reports the same sessions, ledgers and status" 'grep -q "journals=3 workers=2 others=0 salus=1 already=2 failures+=0 eval+=0 .*settled=2 failed=0" "$NR/2.out" && cmp -s "$NR/a.f" "$NR/f.first" && cmp -s "$NR/a.e" "$NR/e.first" && [ -s "$NR/st.first" ] && [ "$(jq -c "del(.attempt.ts, .last_success_ts)" "$NR/a/backfill.status")" = "$(cat "$NR/st.first")" ]'
rm -f "$NP/$N3.jsonl"
nr a live >"$NR/3.out" 2>&1
check "a fully digested sample opens no journal" 'grep -q "^rc=0 opened=none$" "$NR/3.out" && grep -q "already=2 .*settled=2" "$NR/3.out"'
nr a spent --budget-seconds 1 >"$NR/4.out" 2>&1
check "a spent budget leaves a fully digested sample settled and unopened" 'grep -q "^rc=0 opened=none$" "$NR/4.out" && grep -q "settled=2" "$NR/4.out"'
title ACME-1-N7-renamed "$N2" >>"$NP/$N2.jsonl"
nr a live >"$NR/5.out" 2>&1
check "a changed journal is read again, the unchanged one is not" 'grep -q "^rc=0 opened=2$" "$NR/5.out"'
nr b spent --budget-seconds 1 >"$NR/6.out" 2>&1
check "a budget already spent opens no journal and exits partial" 'grep -q "^rc=3 opened=none$" "$NR/6.out" && grep -q "deferred=2 " "$NR/6.out" && jq -e ".attempt.state == \"partial\"" "$NR/b/backfill.status" >/dev/null'
nr c after-first --budget-seconds 1 >"$NR/7.out" 2>&1
check "a budget spent during the first journal stops before the next read" 'grep -q "^rc=3 opened=1$" "$NR/7.out" && grep -q "deferred=2 " "$NR/7.out"'
nr d live >"$NR/8.out" 2>&1
rm -f "$NR"/d/*.json
heads="$(find "$NR/d" -name '*.head' | grep -c .)"
nr d after-first --budget-seconds 1 >"$NR/9.out" 2>&1
check "a budget spent during the live check starts no digest" '[ "$heads" = 2 ] && grep -q "^rc=3 opened=1$" "$NR/9.out" && grep -q "settled=0 .*deferred=2 " "$NR/9.out"'
if [ "$(id -u)" -eq 0 ]; then echo "  skip cached unreadable journal: chmod 000 takes nothing away from root"; else
  rm -f "$NR"/d/*.json; chmod 000 "$NP/$N1.jsonl"
  nr d live >"$NR/10.out" 2>&1
  chmod 644 "$NP/$N1.jsonl"
  check "a cached journal that became unreadable is counted, and the rest are still digested" 'grep -q "^rc=1 " "$NR/10.out" && grep -q "settled=1 failed=1" "$NR/10.out" && ! grep -q Traceback "$NR/10.out"'
fi

echo "24. backfill opens only the sessions that session_pick.py names"
PK="$TMP/pick"; PP="$PK/p"; PD="$PP/$MUH_DIR"; PV="$PP/$(made_up_dir "$MUH_PRIVATE")"; mkdir -p "$PD" "$PV"
pid() { printf '1364600a-0000-4000-8000-00000000000%s' "$1"; }
for n in 1 2 3; do
  o="$PD"; [ "$n" != 3 ] || o="$PV"
  { title "ACME-1-N$n-pick" "$(pid "$n")"; jline 2026-10-05T10:00:00.000Z "$TMP/w" "$(pid "$n")"; } >"$o/$(pid "$n").jsonl"
done
pk() { python3 "$NR/opened.py" "$HERE" "$PP" live backfill --since 2026-10-01 --projects "$PP" --failures-ledger "$PK/$1.f" --eval-ledger "$PK/$1.e" --state-dir "$PK/$1"; }
: >"$MUH_MARKS/$(pid 2)"
pk a >"$PK/a.out" 2>&1
check "a marked session and one from a private folder are never opened, not even their first line" 'grep -qx "rc=0 opened=1" "$PK/a.out" && [ "$(jq -r .run_id "$PK/a.e")" = "$(pid 1)" ] && [ -z "$(find "$PK/a" -name "$(pid 2)*" -o -name "$(pid 3)*")" ]'
check "the run says how many sessions and folders were left out" 'grep -qx "sessions left out: 1" "$PK/a.out" && grep -qx "folders left out, only their file names were read: 1" "$PK/a.out"'
rm -f "$MUH_MARKS/$(pid 2)"
mkdir -p "$PK/stub"; printf '#!/bin/sh\n: >"%s"\nexec "%s" "$@"\n' "$MUH_MARKS/$(pid 2)" "$(command -v bun)" >"$PK/stub/bun"; chmod +x "$PK/stub/bun"
PATH="$PK/stub:$PATH" pk b >"$PK/b.out" 2>&1
check "a session that gets its mark during the run is not opened any more" 'grep -qx "rc=0 opened=1" "$PK/b.out" && grep -qx "changed, gone or marked meanwhile: 1" "$PK/b.out"'
mv "$MUH_MARKS" "$MUH_MARKS.away"
pk c >"$PK/c.out" 2>&1
mv "$MUH_MARKS.away" "$MUH_MARKS"
check "without the marks no session is opened, the run fails and says so" 'grep -qx "rc=1 opened=none" "$PK/c.out" && grep -q "stopped, no further session is opened" "$PK/c.out" && jq -e ".attempt.state == \"failed\"" "$PK/c/backfill.status" >/dev/null'

echo "23. forked sessions skip copied calls marked with forkedFrom"
FK="$TMP/forked"; mkdir -p "$FK/st" "$FK/home"
P_SID=13555000-0000-4000-8000-000000000101
F_SID=13555000-0000-4000-8000-000000000102
cat >"$FK/$P_SID.jsonl" <<EOF
{"type":"user","uuid":"u1","message":{"role":"user","content":"Check files."},"sessionId":"$P_SID","timestamp":"2026-10-07T12:00:01.000Z","isSidechain":false}
{"type":"assistant","uuid":"a1","message":{"model":"claude-opus-5-6","id":"msg_1","role":"assistant","content":[{"type":"tool_use","id":"toolu_shared1","name":"Read","input":{"file_path":"/repo/missing-a.txt"}}]},"sessionId":"$P_SID","timestamp":"2026-10-07T12:00:02.000Z","isSidechain":false}
{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_shared1","content":"File does not exist.","is_error":true}]},"sessionId":"$P_SID","timestamp":"2026-10-07T12:00:03.000Z","isSidechain":false}
{"type":"assistant","uuid":"a2","message":{"model":"claude-opus-5-6","id":"msg_2","role":"assistant","content":[{"type":"tool_use","id":"toolu_ok1","name":"Read","input":{"file_path":"/repo/ok.txt"}}]},"sessionId":"$P_SID","timestamp":"2026-10-07T12:00:04.000Z","isSidechain":false}
{"type":"user","uuid":"u3","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_ok1","content":"ok","is_error":false}]},"sessionId":"$P_SID","timestamp":"2026-10-07T12:00:05.000Z","isSidechain":false}
EOF
{
  jq -c --arg f "$F_SID" --arg p "$P_SID" '.sessionId = $f | .forkedFrom = {sessionId: $p, messageUuid: .uuid}' "$FK/$P_SID.jsonl" &&
  printf '%s\n' "{\"type\":\"assistant\",\"uuid\":\"a3\",\"message\":{\"model\":\"claude-opus-5-6\",\"id\":\"msg_3\",\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"toolu_fork2\",\"name\":\"Read\",\"input\":{\"file_path\":\"/repo/missing-b.txt\"}}]},\"sessionId\":\"$F_SID\",\"timestamp\":\"2026-10-07T12:00:06.000Z\",\"isSidechain\":false}" &&
  printf '%s\n' "{\"type\":\"user\",\"uuid\":\"u4\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"toolu_fork2\",\"content\":\"File does not exist.\",\"is_error\":true}]},\"sessionId\":\"$F_SID\",\"timestamp\":\"2026-10-07T12:00:07.000Z\",\"isSidechain\":false}"
} >"$FK/$F_SID.jsonl"
: >"$FK/no-denials.jsonl"
fk_a_marks="$(grep -c '"forkedFrom"' "$FK/$F_SID.jsonl" || true)"
fk_a_rc=1
if [ "$fk_a_marks" = 5 ]; then
  bun "$DIG" --transcript "$FK/$P_SID.jsonl" --denials-ledger "$FK/no-denials.jsonl" >"$FK/p.json" 2>"$FK/p.err" &&
  bun "$DIG" --transcript "$FK/$F_SID.jsonl" --denials-ledger "$FK/no-denials.jsonl" >"$FK/f.json" 2>"$FK/f.err" &&
  python3 "$LL" record --digest "$FK/p.json" --failures-ledger "$FK/fail.jsonl" --eval-ledger "$FK/eval.jsonl" --state-dir "$FK/st" >/dev/null 2>"$FK/rp.err" &&
  python3 "$LL" record --digest "$FK/f.json" --failures-ledger "$FK/fail.jsonl" --eval-ledger "$FK/eval.jsonl" --state-dir "$FK/st" >/dev/null 2>"$FK/rf.err" &&
  HOME="$FK/home" HIMMEL_EVAL_RUNS_LEDGER="$FK/eval.jsonl" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$FK/fail.jsonl" TH_PATH="$TH" \
    bun -e 'const { readToolHealth } = await import(process.env.TH_PATH); console.log(JSON.stringify(readToolHealth(process.env, new URLSearchParams("days=30"), Date.parse("2026-10-10T00:00:00Z"))))' >"$FK/report.json" 2>"$FK/report.err" &&
  fk_a_rc=0
fi
check "forked session skips copied calls end to end: ledger counts 2 with only toolu_fork2 on fork, report counts 2 of 3 Read calls" '[ "$fk_a_marks" = 5 ] && [ "$fk_a_rc" = 0 ] && [ "$(jq -s "[.[] | select(.class == \"error/Read\")] | map(.count) | add // 0" "$FK/fail.jsonl")" = 2 ] && [ "$(jq -rs "[.[] | select(.session == \"$F_SID\" and .class == \"error/Read\")] | .[0].tool_call_ids | join(\",\")" "$FK/fail.jsonl")" = "toolu_fork2" ] && jq -e "(.tools[] | select(.tool == \"Read\") | .failures == 2 and .errors == 2 and .calls == 3 and .outcomes.error == 2 and .outcomes.ok == 1 and .rate == 0.6666666666666666) and ([.tools[].classes[] | select(.class == \"error/Read\") | .count] | add == 2)" "$FK/report.json" >/dev/null && python3 "$LL" validate "$FK/fail.jsonl" >/dev/null'

PB_SID=13555000-0000-4000-8000-000000000201
FB_SID=13555000-0000-4000-8000-000000000202
cat >"$FK/$PB_SID.jsonl" <<EOF
{"type":"user","uuid":"bu1","message":{"role":"user","content":"Check file."},"sessionId":"$PB_SID","timestamp":"2026-10-07T12:01:01.000Z","isSidechain":false}
{"type":"assistant","uuid":"ba1","message":{"model":"claude-opus-5-6","id":"msg_b1","role":"assistant","content":[{"type":"tool_use","id":"toolu_denied1","name":"Read","input":{"file_path":"/repo/x.md"}}]},"sessionId":"$PB_SID","timestamp":"2026-10-07T12:01:02.000Z","isSidechain":false}
{"type":"user","uuid":"bu2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_denied1","content":"PreToolUse:Read hook error: \u26d4 read-clamp: already read","is_error":true}]},"sessionId":"$PB_SID","timestamp":"2026-10-07T12:01:03.000Z","isSidechain":false}
EOF
{
  jq -c --arg f "$FB_SID" --arg p "$PB_SID" '.sessionId = $f | .forkedFrom = {sessionId: $p, messageUuid: .uuid}' "$FK/$PB_SID.jsonl" &&
  printf '%s\n' "{\"type\":\"assistant\",\"uuid\":\"ba2\",\"message\":{\"model\":\"claude-opus-5-6\",\"id\":\"msg_b2\",\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"toolu_own1\",\"name\":\"Read\",\"input\":{\"file_path\":\"/repo/y.md\"}}]},\"sessionId\":\"$FB_SID\",\"timestamp\":\"2026-10-07T12:01:04.000Z\",\"isSidechain\":false}" &&
  printf '%s\n' "{\"type\":\"user\",\"uuid\":\"bu3\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"toolu_own1\",\"content\":\"ok\",\"is_error\":false}]},\"sessionId\":\"$FB_SID\",\"timestamp\":\"2026-10-07T12:01:05.000Z\",\"isSidechain\":false}"
} >"$FK/$FB_SID.jsonl"
fk_b_marks="$(grep -c '"forkedFrom"' "$FK/$FB_SID.jsonl" || true)"
fk_b_rc=1
if [ "$fk_b_marks" = 3 ]; then
  bun "$DIG" --transcript "$FK/$FB_SID.jsonl" --denials-ledger "$FK/no-denials.jsonl" >"$FK/fb.json" 2>"$FK/fb.err" &&
  fk_b_rc=0
fi
check "forked session with copied guard refusal counts only its own call and reports no denial divergence" '[ "$fk_b_marks" = 3 ] && [ "$fk_b_rc" = 0 ] && jq -e ".status == \"ok\" and .metrics.tool_calls == 1 and .metrics.fail_denied == 0 and ([.failures[] | select(.failure == \"denied\")] | length) == 0 and .stats.denial_divergence == []" "$FK/fb.json" >/dev/null'

echo "24. rows already written count a call that two sessions hold once, and keep the rate"
cat >"$FK/rows.mjs" <<'EOF'
const { rollupToolHealth } = await import(process.env.TH_PATH);
const now = Date.parse('2026-10-08T12:00:00Z');
const day = (day, cls, denied) => ({ agent: { id: 'main' }, day, tool: 'Read', calls: 2, failures: 1, errors: denied ? 0 : 1, denials: denied ? 1 : 0, classes: { [cls]: 1 }, denied_calls: denied ? [[denied, cls]] : [] });
function report(sessions, query = 'days=7') {
  const evals = sessions.map((s, i) => ({ eval: 'leg-trajectory', run_id: `s${i}`, status: 'ok', ts: '2026-10-07T08:00:00Z', lane: 'native', config: { digest_v: 3 }, meta: { leg: 'N1', tool_health: s.days.map((d, n) => day(d, s.cls, s.denied ? s.ids[n] : null)) } }));
  const rows = sessions.map((s, i) => ({ session: `s${i}`, class: s.cls, failure: s.denied ? 'denied' : 'error', count: s.days.length, agent: { id: 'main' }, tool_call_ids: s.ids }));
  return rollupToolHealth(evals, rows, new URLSearchParams(query), now);
}
const pair = (a, b, extra = {}) => [{ days: ['2026-10-07'], cls: 'error/Read', ids: a, ...extra }, { days: ['2026-10-07'], cls: 'error/Read', ids: b, ...extra }];
const read = (r) => r.tools.find((t) => t.tool === 'Read');
const shared = report(pair(['a'], ['a']));
const t = read(shared), point = t.trend.find((p) => p.day === '2026-10-07');
const denied = report(pair(['d'], ['d'], { cls: 'denied/read-clamp', denied: true }));
const two = [{ days: ['2026-10-05', '2026-10-07'], cls: 'error/Read', ids: ['a', 'p'] }, { days: ['2026-10-05', '2026-10-07'], cls: 'error/Read', ids: ['a', 'f'] }];
const cls = 'denied/read-clamp';
const tool = (name, ids) => ({ agent: { id: 'main' }, day: '2026-10-07', tool: name, calls: 2, failures: ids.length, errors: 0, denials: ids.length, classes: { [cls]: ids.length }, denied_calls: ids.map((id) => [id, cls]) });
const forked = [[tool('Bash', ['x'])], [tool('Read', ['y']), tool('Bash', ['x'])]];
const split = rollupToolHealth(
  forked.map((tool_health, i) => ({ eval: 'leg-trajectory', run_id: `s${i}`, status: 'ok', ts: '2026-10-07T08:00:00Z', lane: 'native', config: { digest_v: 3 }, meta: { leg: 'N1', tool_health } })),
  [['x'], ['y', 'x']].map((ids, i) => ({ session: `s${i}`, class: cls, failure: 'denied', count: ids.length, agent: { id: 'main' }, tool_call_ids: ids })),
  new URLSearchParams('days=7'), now);
const counted = (name) => { const r = split.tools.find((x) => x.tool === name); return [r.failures, r.denials, r.copied]; };
console.log(JSON.stringify({
  split: [counted('Read'), counted('Bash')],
  shared: [t.failures, t.errors, t.copied, t.calls, t.rate, t.error_rate, shared.class_counts['error/Read'], t.classes[0].count, point.failures, point.rate, shared.class_rates['error/Read']],
  distinct: read(report(pair(['a'], ['b']))).failures,
  noIds: read(report(pair([], []))).failures,
  denied: [read(denied).failures, read(denied).denials, denied.hooks[0].failures, denied.class_counts['denied/read-clamp']],
  allDays: read(report(two)).failures,
  lastDay: read(report(two, 'since=2026-10-07T00:00:00Z')).failures,
}));
EOF
TH_PATH="$TH" bun "$FK/rows.mjs" >"$FK/rows.json" 2>"$FK/rows.err"
check "rows already written: a shared call counts once in failures, errors and class counts; calls and rates keep every booking" 'jq -e ".shared == [1,1,1,4,0.5,0.5,1,1,1,0.5,0.5]" "$FK/rows.json" >/dev/null'
check "rows already written: two different calls, and rows without ids, still count as two" 'jq -e ".distinct == 2 and .noIds == 2" "$FK/rows.json" >/dev/null'
check "rows already written: a copied refusal counts once" 'jq -e ".denied == [1,1,1,1]" "$FK/rows.json" >/dev/null'
check "rows already written: a copy before the window does not come off a later failure inside it" 'jq -e ".allDays == 3 and .lastDay == 2" "$FK/rows.json" >/dev/null'
check "rows already written: a copied refusal comes off the tool that holds the copy, not another tool in its class" 'jq -e ".split == [[1,1,0],[1,1,1]]" "$FK/rows.json" >/dev/null'

echo "test-worker-ledger: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
