#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in scripts/test-context-fill.sh
# suite-sandbox: git-overlay
# scripts/handover/test-headed-arm.sh - suite for headed-arm.sh.
# headed-arm.sh launches a headed successor session (a konsole window with a
# real TTY). The point is that the launch line clears
# CLAUDE_CODE_CHILD_SESSION and CLAUDE_PID and forces
# CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 - without that, the launched session
# inherits a throwaway-child marker, claude saves no transcript for it, and
# scripts/context-fill.sh reads it blind. This suite asserts:
#   1-3. the generated konsole argv carries the env -u clears, the force flag,
#        the session name, the model (explicit and default), and the
#        handover doc inside the prompt.
#   4-5. the pgrep dedup guard genuinely skips a relaunch (4), and the happy
#        path genuinely DOES invoke konsole (5, the positive control that
#        makes 4 meaningful).
#   6. the usage/arg-shape contract: too few args -> exit 2, a non-numeric
#      deadline -> exit 2, konsole missing from PATH -> exit 3.
#   7. the signal-file path (not just the deadline) also triggers a launch.
#
# Platform guard: POSIX bash 3.2+, same as headed-arm.sh itself.
#
# Seams used (see headed-arm.sh's own header): KONSOLE_CMD / PGREP_CMD point
# at stub binaries this suite writes per case; HEADED_ARM_REPO points at a
# throwaway repo dir so `cd "$REPO"` never touches the real checkout;
# HEADED_ARM_UNAME pins the platform read (default `uname -s`) that picks
# konsole vs. the macOS shim, so the macOS branch is exercised here too.
set -uo pipefail
export HEADED_ARM_CPUSLICE=off

HERE="$(cd "$(dirname "$0")" && pwd)"; SCRIPT="$HERE/headed-arm.sh"
unset HEADED_ARM_LAUNCHER HEADED_ARM_LAUNCHER_ENV HEADED_ARM_LAUNCHER_ENV_LINES HEADED_ARM_RECORDER 2>/dev/null || true
unset HEADED_ARM_ALLOW_TICKET_DUP
export UNGUARDED_LAUNCH_OK=1
unset HIMMEL_LAUNCH_GUARD_WARNED
export HEADED_ARM_UNAME=Linux
tmp="$(mktemp -d "${TMPDIR:-/tmp}/headed-arm-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
tmp="$(cd "$tmp" && pwd -P)"
trap 'rm -rf "$tmp"' EXIT
: > "$tmp/suite-start-marker"
export HIMMELCTL_CACHE_DIR="$tmp/pinned-himmelctl-cache"
REAL_HOME="$HOME"
export HOME="$tmp/pinned-home"
mkdir -p "$HOME"
# shellcheck source=../lib/host-caps.sh
. "$HERE/../lib/host-caps.sh"
if ! host_modes_stick; then
  host_skip "headed-arm.sh's claim-lock root needs a chmod/mkdir -m 0700 that sticks; this host's modes do not"
  exit 0
fi
fixture_profiles() {
  mkdir -p "$1/lanes" "$1/lib" || exit 1
  cp "$HERE/../lanes/plugin-profiles.mjs" "$HERE/../lanes/plugin-profiles.json" "$1/lanes/" || exit 1
  cp "$HERE/../lib/is-main.mjs" "$1/lib/" || exit 1
  cp "$HERE/../lib/dedupe-path.sh" "$1/lib/" || exit 1
  cp "$HERE/../lib/fleet-launch.sh" "$HERE/../lib/fleet_runtime.py" "$1/lib/" || exit 1
  cp "$HERE/../lib/chokepoint-seam-guard.sh" "$1/lib/" || exit 1
  if [ -d "$1/bare" ]; then cp "$HERE/argv-has-n-name.sh" "$1/bare/" || exit 1; fi
  return 0
}
fails=0
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }
check()        { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains()     { grepq "$2" -F -e "$3" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }
not_contains() {
  local _rc=0
  grepq "$2" -F -e "$3" || _rc=$?
  case "$_rc" in
    0) echo "FAIL - $1: output must NOT contain [$3]"; fails=$((fails+1)) ;;
    1) echo "ok - $1" ;;
    *) echo "FAIL - $1: grep itself failed (rc $_rc)"; fails=$((fails+1)) ;;
  esac
}

_fake_claude_proc() {
  local dir="$1" name="$2" pid="${3:-9001}"
  mkdir -p "$dir/proc/$pid"
  echo claude > "$dir/proc/$pid/comm"
  printf 'claude\0--model\0claude-fable-5-1\0-n\0%s\0load doc and continue\0' "$name" > "$dir/proc/$pid/cmdline"
}

mk_stub() {
  local dir="$1" pgrep_rc="$2" behavior="${3:-alive}" name="${4:-}"
  mkdir -p "$dir"
  [ -n "$name" ] && _fake_claude_proc "$dir" "$name"
  if [ "$behavior" = dying ]; then
    cat > "$dir/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
exit 1
KONSOLE_EOF
  else
    cat > "$dir/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
env | grep -E '^(HEADED_ARM_BRAKE_OFF|CADENCE_USAGE_BURST_CAP)=' > "$(dirname "$0")/konsole-env"
: > "$(dirname "$0")/confirmable"
sleep 5
KONSOLE_EOF
  fi
  chmod 755 "$dir/konsole"
  cat > "$dir/pgrep" <<PGREP_EOF
#!/usr/bin/env bash
if [ -e "$dir/confirmable" ]; then echo 9001; exit 0; fi
if [ "$pgrep_rc" -eq 0 ]; then echo 9001; exit 0; fi
exit $pgrep_rc
PGREP_EOF
  chmod 755 "$dir/pgrep"
}

mk_matcher_pgrep() {
  local dir="$1" candidate="$2" name="$3"
  mkdir -p "$dir"
  _fake_claude_proc "$dir" "$name"
  printf '%s\n' "$candidate" > "$dir/candidate"
  cat > "$dir/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
if [ -s "$(dirname "$0")/record" ]; then echo 9001; exit 0; fi
pattern="$2"
printf '%s\n' "$pattern" >> "$(dirname "$0")/pattern-seen"
candidate="$(cat "$(dirname "$0")/candidate" 2>/dev/null)"
if grep -Eq -- "$pattern" <<< "$candidate"; then echo 9001; exit 0; fi
exit 1
PGREP_EOF
  chmod 755 "$dir/pgrep"
}

wait_record() {
  local dir="$1" n=0
  while [ "$n" -lt 40 ]; do
    [ -s "$dir/record" ] && return 0
    sleep 0.05
    n=$((n+1))
  done
  return 1
}

settle() {
  local n=0
  while [ "$n" -lt 10 ]; do sleep 0.05; n=$((n+1)); done
}

run_headed_arm() {
  local stubdir="$1" repo="$2" name="$3" doc="$4" signal="$5" deadline="$6" model="${7:-}" context="${8:-}"
  local log="$stubdir/log"
  if [ -n "$context" ]; then
    KONSOLE_CMD="$stubdir/konsole" PGREP_CMD="$stubdir/pgrep" HEADED_ARM_REPO="$repo" HEADED_ARM_LOCK_DIR="$stubdir/locks" HEADED_ARM_PROC="$stubdir/proc" \
      bash "$SCRIPT" "$name" "$doc" "$signal" "$deadline" "$log" "$model" "$context"
  elif [ -n "$model" ]; then
    KONSOLE_CMD="$stubdir/konsole" PGREP_CMD="$stubdir/pgrep" HEADED_ARM_REPO="$repo" HEADED_ARM_LOCK_DIR="$stubdir/locks" HEADED_ARM_PROC="$stubdir/proc" \
      bash "$SCRIPT" "$name" "$doc" "$signal" "$deadline" "$log" "$model"
  else
    KONSOLE_CMD="$stubdir/konsole" PGREP_CMD="$stubdir/pgrep" HEADED_ARM_REPO="$repo" HEADED_ARM_LOCK_DIR="$stubdir/locks" HEADED_ARM_PROC="$stubdir/proc" \
      bash "$SCRIPT" "$name" "$doc" "$signal" "$deadline" "$log"
  fi
}

REPO="$tmp/repo"; mkdir -p "$REPO"
PAST=$(( $(date +%s) - 100 ))
FUTURE=$(( $(date +%s) + 100000 ))

d1="$tmp/c1"; mk_stub "$d1" 1 alive "PROJ-9999-worker"
rc=0
run_headed_arm "$d1" "$REPO" "PROJ-9999-worker" "some/handover-doc.md" "$d1/signal-never" "$PAST" >/dev/null 2>&1 || rc=$?
wait_record "$d1" || true
rec1="$(cat "$d1/record" 2>/dev/null || true)"
check "happy path: exit 0" "$rc" "0"
if [ -s "$d1/record" ]; then echo "ok - happy path: konsole IS invoked (positive control)"
else echo "FAIL - happy path: konsole IS invoked (positive control)"; fails=$((fails+1)); fi
contains "happy path: clears CLAUDE_CODE_CHILD_SESSION" "$rec1" "-u CLAUDE_CODE_CHILD_SESSION"
contains "happy path: clears CLAUDE_PID"                "$rec1" "-u CLAUDE_PID"
contains "happy path: clears CLAUDE_CODE_SESSION_ID"    "$rec1" "-u CLAUDE_CODE_SESSION_ID"
contains "happy path: clears CLAUDE_CODE_MESSAGING_SOCKET" "$rec1" "-u CLAUDE_CODE_MESSAGING_SOCKET"
contains "happy path: clears CLAUDE_CODE_MESSAGING_TOKEN"  "$rec1" "-u CLAUDE_CODE_MESSAGING_TOKEN"
contains "happy path: clears CLAUDE_JOB_DIR"               "$rec1" "-u CLAUDE_JOB_DIR"
contains "happy path: clears an inherited NO_COLOR"        "$rec1" "-u NO_COLOR"
contains "happy path: passes --separate (own process, not a hand-off)" "$rec1" "--separate"
contains "happy path: forces session persistence"       "$rec1" "CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1"
contains "happy path: carries the session name via -n"  "$rec1" "-n PROJ-9999-worker"
chief_model="$(HIMMEL_POLICY_FOLLOWS_HOME=1 node "$HERE/../lanes/route.mjs" ask --kind chief --no-lanes | jq -r '.model // empty')"
contains     "happy path: the default model is the router's chief model" "$rec1" "--model ${chief_model:-none-from-the-router} "
not_contains "happy path: default model is not Fable"   "$rec1" "claude-fable-5-1"
contains "happy path: doc reaches the prompt"            "$rec1" "load some/handover-doc.md and continue"
contains     "happy path: default context passes autocompact auto" "$rec1" "--autocompact auto"
not_contains "happy path: default context has no autocompact 200000" "$rec1" "--autocompact 200000"
not_contains "happy path: native-1M default model gets no [1m] suffix" "$rec1" "[1m]"
log1="$(cat "$d1/log" 2>/dev/null || true)"
contains "happy path: log records the default context (1m)" "$log1" "context=1m (default)"

d1b="$tmp/c1b"; mk_stub "$d1b" 1 alive "PROJ-9999b-worker"
rc1b=0
CHIEF_CONTEXT=1m run_headed_arm "$d1b" "$REPO" "PROJ-9999b-worker" "some/handover-doc.md" "$d1b/signal-never" "$PAST" >/dev/null 2>&1 || rc1b=$?
wait_record "$d1b" || true
rec1b="$(cat "$d1b/record" 2>/dev/null || true)"
check "CHIEF_CONTEXT=1m: exit 0" "$rc1b" "0"
contains     "CHIEF_CONTEXT=1m: passes autocompact auto"   "$rec1b" "--autocompact auto"
not_contains "CHIEF_CONTEXT=1m: no autocompact 200000"     "$rec1b" "--autocompact 200000"
log1b="$(cat "$d1b/log" 2>/dev/null || true)"
contains     "CHIEF_CONTEXT=1m: log spells the source (explicit)" "$log1b" "context=1m (explicit)"
not_contains "CHIEF_CONTEXT=1m: log no longer spells the mechanism as the source" "$log1b" "(CHIEF_CONTEXT=1m)"

d1bo="$tmp/c1bo"; mk_stub "$d1bo" 1 alive "PROJ-9999bo-worker"
rc1bo=0
CHIEF_CONTEXT=standard CONSOLE_CONTEXT=1m run_headed_arm "$d1bo" "$REPO" "PROJ-9999bo-worker" "some/handover-doc.md" "$d1bo/signal-never" "$PAST" >/dev/null 2>&1 || rc1bo=$?; : old-term-ok
wait_record "$d1bo" || true
rec1bo="$(cat "$d1bo/record" 2>/dev/null || true)"
check "CONSOLE_CONTEXT=1m (retired): exit 0" "$rc1bo" "0"; : old-term-ok
contains "CONSOLE_CONTEXT=1m (retired): autocompact stays 200000" "$rec1bo" "--autocompact 200000"; : old-term-ok
not_contains "CONSOLE_CONTEXT=1m (retired): no autocompact auto" "$rec1bo" "--autocompact auto"; : old-term-ok

d1bx="$tmp/c1bx"; mk_stub "$d1bx" 1 alive "PROJ-9999bx-worker"
rc1bx=0
CHIEF_CONTEXT=1m CONSOLE_CONTEXT=standard run_headed_arm "$d1bx" "$REPO" "PROJ-9999bx-worker" "some/handover-doc.md" "$d1bx/signal-never" "$PAST" >/dev/null 2>&1 || rc1bx=$?; : old-term-ok
wait_record "$d1bx" || true
rec1bx="$(cat "$d1bx/record" 2>/dev/null || true)"
check "CHIEF_CONTEXT=1m beside the retired CONSOLE_CONTEXT=standard: exit 0" "$rc1bx" "0"; : old-term-ok
contains "CHIEF_CONTEXT=1m beside the retired CONSOLE_CONTEXT=standard: autocompact auto" "$rec1bx" "--autocompact auto"; : old-term-ok

d1c="$tmp/c1c"; mk_stub "$d1c" 1 alive "PROJ-9999c-worker"
outc1c=$(env -u CHIEF_CONTEXT KONSOLE_CMD="$d1c/konsole" PGREP_CMD="$d1c/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d1c/locks" HEADED_ARM_PROC="$d1c/proc" \
    bash "$SCRIPT" --dry-run "PROJ-9999c-worker" "some/handover-doc.md" "$d1c/signal-never" "$PAST" "$d1c/log" claude-opus-5 1m 2>&1)
rcc1c=$?
check "positional 1m without env: exit 0" "$rcc1c" "0"
contains "positional 1m without env: explicit source" "$outc1c" "context=1m (explicit)"
contains "positional 1m without env: auto" "$outc1c" "--autocompact auto"
outc1c=$(CHIEF_CONTEXT=standard run_headed_arm "$d1c" "$REPO" "PROJ-9999c-worker" "some/handover-doc.md" "$d1c/signal-never" "$PAST" claude-opus-5 standard 2>&1)
check "positional standard: exit 0" "$?" "0"
wait_record "$d1c" || true
contains "positional standard: argv opts down" "$(cat "$d1c/record" 2>/dev/null || true)" "--autocompact 200000"

sfx_run() {
  local d="$tmp/sfx-$1"; mk_stub "$d" 1 alive
  KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d/locks" HEADED_ARM_PROC="$d/proc" \
    bash "$SCRIPT" --dry-run "HIMMEL-sfx-$1" "doc.md" "$d/signal-never" "$PAST" "$d/log" "$2" 1m 2>&1
}
contains     "suffix: claude-opus-4-6 gets [1m]"                "$(sfx_run opus46 claude-opus-4-6)" "claude-opus-4-6[1m]"
contains     "suffix: claude-sonnet-4-6 gets [1m]"              "$(sfx_run sonnet46 claude-sonnet-4-6)" "claude-sonnet-4-6[1m]"
eff_run() {
  local d="$tmp/eff-$1"; mk_stub "$d" 1 alive
  env -u WORKER_SESSION_EFFORT_FLAG ${2:+WORKER_SESSION_EFFORT_FLAG="$2"} KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d/locks" HEADED_ARM_PROC="$d/proc" \
    bash "$SCRIPT" --dry-run "HIMMEL-eff-$1" "doc.md" "$d/signal-never" "$PAST" "$d/log" claude-sonnet-5-5 1m 2>&1
}
contains     "effort flag: WORKER_SESSION_EFFORT_FLAG=high puts --effort high on the argv" "$(eff_run on high)" "--effort high"
out_eff_off="$(eff_run off '')"
contains     "effort flag: the unset run built a launch argv" "$out_eff_off" "--autocompact"
not_contains "effort flag: with it unset the argv carries no --effort"                    "$out_eff_off" "--effort"
eff_run_chief() {
  local d="$tmp/eff-chief-$1"; mk_stub "$d" 1 alive
  env -u WORKER_SESSION_EFFORT_FLAG WORKER_SESSION_EFFORT_FLAG="$2" KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d/locks" HEADED_ARM_PROC="$d/proc" \
    bash "$SCRIPT" --dry-run --role chief "HIMMEL-eff-chief-$1" "doc.md" "$d/signal-never" "$PAST" "$d/log" claude-sonnet-5-5 1m 2>&1
}
out_eff_chief="$(eff_run_chief c high)"
contains     "effort flag: a chief arm builds an argv" "$out_eff_chief" "--autocompact"
not_contains "effort flag: a chief arm never takes an inherited effort flag" "$out_eff_chief" "--effort"
out_eff_bad="$(eff_run bad banana)"
contains     "effort flag: an unknown value builds an argv" "$out_eff_bad" "--autocompact"
not_contains "effort flag: an unknown value puts no --effort on the argv" "$out_eff_bad" "--effort"
contains     "effort flag: with it unset the argv is the one built today"                 "$(eff_run off2 '')" "claude-sonnet-5-5"
bare_launch() {
  local out; out="$(sfx_run "$2" "$3")"
  contains     "suffix: $1 launches (argv present)" "$out" "--autocompact auto"
  not_contains "suffix: $1 launches bare"            "$out" "$3[1m]"
}
bare_launch "claude-sonnet-5-5"            sonnet55 claude-sonnet-5-5
bare_launch "claude-haiku-5-5"             haiku55  claude-haiku-5-5
bare_launch "gpt-5.6-sol never [1m]"       gpt      gpt-5.6-sol
bare_launch "glm-5.1 never [1m]"           glm      glm-5.1
bare_launch "a slash id never [1m]"        slash    openrouter/deepseek-v4
contains     "suffix: a native-1M id still passes --autocompact auto" "$(sfx_run sonnet55b claude-sonnet-5-5)" "--autocompact auto"

dfl="$tmp/cfl"; mk_stub "$dfl" 1 alive "HIMMEL-floor-worker"
printf '#!/bin/sh\necho "2.1.200 (Claude Code)"\n' > "$dfl/claude-old"; chmod 755 "$dfl/claude-old"
printf '#!/bin/sh\necho "2.1.296 (Claude Code)"\n' > "$dfl/claude-new"; chmod 755 "$dfl/claude-new"
rcfl=0
outfl=$(HEADED_ARM_CLAUDE_CLI="$dfl/claude-old" run_headed_arm "$dfl" "$REPO" "HIMMEL-floor-worker" "doc.md" "$dfl/signal-never" "$PAST" 2>&1) || rcfl=$?
check "below the floor: armed launch exits 2" "$rcfl" "2"
contains "below the floor: message names the installed version" "$outfl" "2.1.200"
contains "below the floor: message names the remedy" "$outfl" "claude update"
if [ -s "$dfl/record" ]; then echo "FAIL - below the floor: konsole must NOT be invoked"; fails=$((fails+1))
else echo "ok - below the floor: konsole is never invoked"; fi
rcfl=0
outfl=$(HEADED_ARM_CLAUDE_CLI="$dfl/claude-old" KONSOLE_CMD="$dfl/konsole" PGREP_CMD="$dfl/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$dfl/locks" HEADED_ARM_PROC="$dfl/proc" \
  bash "$SCRIPT" --dry-run "HIMMEL-floor-worker" "doc.md" "$dfl/signal-never" "$PAST" "$dfl/log" 2>&1) || rcfl=$?
check "below the floor: --dry-run only warns (exit 0)" "$rcfl" "0"
contains "below the floor: --dry-run still names the remedy" "$outfl" "claude update"
rcfl=0
outfl=$(HEADED_ARM_CLAUDE_CLI="$dfl/claude-new" run_headed_arm "$dfl" "$REPO" "HIMMEL-floor-worker" "doc.md" "$dfl/signal-never" "$PAST" 2>&1) || rcfl=$?
check "at the floor: armed launch proceeds (exit 0)" "$rcfl" "0"

for ambient in profile resolver both stale; do
  ambient_env=(-u HEADED_ARM_CONTEXT_PROFILE -u HEADED_ARM_WORKER_PROFILES -u HEADED_ARM_CONTEXT_PID)
  case "$ambient" in
    profile) ambient_env+=(HEADED_ARM_CONTEXT_PROFILE=design) ;;
    resolver) ambient_env+=(HEADED_ARM_WORKER_PROFILES=/nonexistent/ambient-resolver.mjs) ;;
    both) ambient_env+=(HEADED_ARM_CONTEXT_PROFILE=design HEADED_ARM_WORKER_PROFILES="$HERE/../lanes/plugin-profiles.mjs") ;;
    stale) ambient_env+=(HEADED_ARM_CONTEXT_PROFILE=design HEADED_ARM_WORKER_PROFILES="$HERE/../lanes/plugin-profiles.mjs" HEADED_ARM_CONTEXT_PID=1) ;;
  esac
  rc=0
  out="$(env -u CHIEF_CONTEXT "${ambient_env[@]}" KONSOLE_CMD="$BASH" PGREP_CMD="$BASH" \
    bash "$SCRIPT" --dry-run PROJ-4094-chief some/doc.md /tmp/nosig 99999999999 "$tmp/ambient-$ambient.log" claude-sonnet-5 standard 2>&1)" || rc=$?
  check "ambient profile inputs ($ambient): direct standard arm succeeds" "$rc" "0"
  contains "ambient profile inputs ($ambient): chief opt-down wins" "$out" "--autocompact 200000"
  not_contains "ambient profile inputs ($ambient): no profile 1m ceiling" "$out" "--autocompact 600000"
done

cat > "$tmp/ab-1m-resolver.mjs" <<'EOF'
process.stdout.write('{"contextMode":"1m","autocompact":1000000}\n');
EOF
ab_run() {
  local mode="$1" ctx="$2" val="$3" tag="$4" prof="${5:-worker-impl}" model="${6:-claude-sonnet-5}" sonnet="${7:-}" opus="${8:-}" pidx
  case "$mode" in
    paired) pidx='export HEADED_ARM_CONTEXT_PID="$$"' ;;
    stale)  pidx='export HEADED_ARM_CONTEXT_PID=1' ;;
    *)      pidx=':' ;;
  esac
  env -u CHIEF_CONTEXT HEADED_ARM_CONTEXT_PROFILE="$prof" HEADED_ARM_WORKER_PROFILES="${AB_PROFILES:-$HERE/../lanes/plugin-profiles.mjs}" \
    HEADED_ARM_AB_AUTOCOMPACT="$val" HEADED_ARM_SONNET_AUTOCOMPACT="$sonnet" HEADED_ARM_OPUS_AUTOCOMPACT="$opus" KONSOLE_CMD="$BASH" PGREP_CMD="$BASH" \
    bash -c "$pidx"'; exec bash "$@"' _ "$SCRIPT" --dry-run "PROJ-5193-$tag-worker" some/doc.md /tmp/nosig 99999999999 "$tmp/ab-$tag.log" "$model" "$ctx" 2>&1
}
rc=0; out="$(ab_run paired standard 400000 ok)" || rc=$?
check "A/B arm (paired pid, standard, 400000): exit 0" "$rc" "0"
contains "A/B arm (paired pid, standard, 400000): argv carries --autocompact 400000" "$out" "--autocompact 400000"
rc=0; out="$(ab_run paired standard "" none worker-docs)" || rc=$?
check "A/B arm control (paired, no marker, worker-docs): exit 0" "$rc" "0"
contains "A/B arm control (paired, no marker, worker-docs): stays 200000" "$out" "--autocompact 200000"
rc=0; out="$(ab_run paired standard "" implsonnet worker-impl claude-sonnet-5 850000)" || rc=$?
check "Sonnet ceiling marker (paired, standard): exit 0" "$rc" "0"
contains "Sonnet ceiling marker (paired, standard): argv carries --autocompact 850000" "$out" "--autocompact 850000"
rc=0; out="$(ab_run paired standard "" implrewritten worker-impl sonnet 850000)" || rc=$?
contains "Sonnet ceiling marker: honoured whatever the model string (the wrapper decided)" "$out" "--autocompact 850000"
rc=0; out="$(ab_run paired standard "" implnomarker worker-impl claude-sonnet-5)" || rc=$?
check "worker-impl on Sonnet, no marker: exit 0" "$rc" "0"
contains "worker-impl on Sonnet, no marker: stays 200000 (no second resolution from MODEL)" "$out" "--autocompact 200000"
not_contains "worker-impl on Sonnet, no marker: no 850000" "$out" "--autocompact 850000"
rc=0; out="$(ab_run paired standard "" implopus worker-impl claude-opus-5-5)" || rc=$?
check "worker-impl on Opus (paired, no marker): exit 0" "$rc" "0"
contains "worker-impl on Opus, no marker: argv stays --autocompact 200000 (no second resolution from MODEL)" "$out" "--autocompact 200000"
not_contains "worker-impl on Opus: no 850000" "$out" "--autocompact 850000"
rc=0; out="$(ab_run stale standard "" stalesonnet worker-impl claude-sonnet-5 850000)" || rc=$?
contains "Sonnet ceiling marker (stale pid): ignored, stays 200000" "$out" "--autocompact 200000"
not_contains "Sonnet ceiling marker (stale pid): no 850000" "$out" "--autocompact 850000"
for bad in 850001 199999 400000.5 abc; do
  rc=0; out="$(ab_run paired standard "" "badson$bad" worker-impl claude-sonnet-5 "$bad")" || rc=$?
  check "Sonnet ceiling marker ($bad): refused exit 2" "$rc" "2"
  not_contains "Sonnet ceiling marker ($bad): no launch argv" "$out" "--autocompact $bad"
done
rc=0; out="$(AB_PROFILES="$tmp/ab-1m-resolver.mjs" ab_run paired 1m "" sonnet1m design claude-sonnet-5 850000)" || rc=$?
check "Sonnet ceiling marker (1m context): refused exit 2" "$rc" "2"
contains "Sonnet ceiling marker (1m context): refused by the marker's own check" "$out" "refusing HEADED_ARM_SONNET_AUTOCOMPACT=850000"
rc=0; out="$(ab_run paired standard "" sonnetchief chief claude-sonnet-5 850000)" || rc=$?
check "Sonnet ceiling marker (chief profile): refused exit 2" "$rc" "2"
rc=0; out="$(ab_run paired standard "" opusok worker-impl claude-opus-5-5 "" 850000)" || rc=$?
check "Opus ceiling marker (paired, standard): exit 0" "$rc" "0"
contains "Opus ceiling marker (paired, standard): argv carries --autocompact 850000" "$out" "--autocompact 850000"
not_contains "Opus ceiling marker (paired, standard): no 1m suffix" "$out" "[1m]"
rc=0; out="$(ab_run stale standard "" opusstale worker-impl claude-opus-5-5 "" 850000)" || rc=$?
contains "Opus ceiling marker (stale pid): ignored, stays 200000" "$out" "--autocompact 200000"
not_contains "Opus ceiling marker (stale pid): no 850000" "$out" "--autocompact 850000"
rc=0; out="$(ab_run none standard "" opusnone worker-impl claude-opus-5-5 "" 850000)" || rc=$?
contains "Opus ceiling marker (no pid pairing): stays 200000" "$out" "--autocompact 200000"
for bad in 850001 199999 850000.5 abc; do
  rc=0; out="$(ab_run paired standard "" "badopus$bad" worker-impl claude-opus-5-5 "" "$bad")" || rc=$?
  check "Opus ceiling marker ($bad): refused exit 2" "$rc" "2"
  not_contains "Opus ceiling marker ($bad): no launch argv" "$out" "--autocompact $bad"
done
rc=0; out="$(AB_PROFILES="$tmp/ab-1m-resolver.mjs" ab_run paired 1m "" opus1m design claude-opus-5-5 "" 850000)" || rc=$?
check "Opus ceiling marker (1m context): refused exit 2" "$rc" "2"
contains "Opus ceiling marker (1m context): refused by the marker's own check" "$out" "refusing HEADED_ARM_OPUS_AUTOCOMPACT=850000"
rc=0; out="$(ab_run paired standard "" opuschief chief claude-opus-5-5 "" 850000)" || rc=$?
check "Opus ceiling marker (chief profile): refused exit 2" "$rc" "2"
rc=0; out="$(ab_run paired standard 400000 opusab worker-impl claude-opus-5-5 "" 850000)" || rc=$?
check "Opus ceiling marker beside the A/B marker: refused exit 2" "$rc" "2"
rc=0; out="$(ab_run paired standard "" opussonnet worker-impl claude-opus-5-5 850000 850000)" || rc=$?
check "Opus ceiling marker beside the Sonnet marker: refused exit 2" "$rc" "2"
rc=0; out="$(ab_run stale standard 400000 stale)" || rc=$?
check "A/B arm (stale pid): ignored, exit 0" "$rc" "0"
contains "A/B arm (stale pid): stays 200000" "$out" "--autocompact 200000"
not_contains "A/B arm (stale pid): no 400000" "$out" "--autocompact 400000"
rc=0; out="$(ab_run none standard 400000 nopid)" || rc=$?
contains "A/B arm (no pid pairing): stays 200000" "$out" "--autocompact 200000"
rc=0; out="$(ab_run paired 1m 400000 onem)" || rc=$?
check "A/B arm (1m context): refused exit 2" "$rc" "2"
rc=0; out="$(ab_run paired standard 300000 other)" || rc=$?
check "A/B arm (value 300000): refused exit 2" "$rc" "2"
not_contains "A/B arm (value 300000): no launch argv" "$out" "--autocompact 300000"

d1d="$tmp/c1d"; mk_stub "$d1d" 1 alive "PROJ-9999d-worker"
rc1d=0
CHIEF_CONTEXT=1m run_headed_arm "$d1d" "$REPO" "PROJ-9999d-worker" "some/handover-doc.md" "$d1d/signal-never" "$PAST" claude-opus-5 1m >/dev/null 2>&1 || rc1d=$?
wait_record "$d1d" || true
rec1d="$(cat "$d1d/record" 2>/dev/null || true)"
check "positional 1m with env: exit 0" "$rc1d" "0"
contains "positional 1m with env: passes autocompact auto" "$rec1d" "--autocompact auto"

run_chief_arm() {
  local stubdir="$1" name="$2"; shift 2
  env "$@" KONSOLE_CMD="$stubdir/konsole" PGREP_CMD="$stubdir/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$stubdir/locks" HEADED_ARM_PROC="$stubdir/proc" HIMMELCTL_CACHE_DIR="$stubdir/cache" \
    bash "$SCRIPT" --role chief "$name" "some/handover-doc.md" "$stubdir/signal-never" "$PAST" "$stubdir/log"
}
d1e="$tmp/c1e"; mk_stub "$d1e" 1 alive "PROJ-9999e-chief"; mkdir -p "$d1e/cache"
rc1e=0
run_chief_arm "$d1e" "PROJ-9999e-chief" -u CHIEF_CONTEXT >/dev/null 2>&1 || rc1e=$?
wait_record "$d1e" || true
check "durable record, default: exit 0 (precondition: the launch happened)" "$rc1e" "0"
if [ -s "$d1e/record" ]; then echo "ok - durable record, default: konsole IS invoked (precondition)"
else echo "FAIL - durable record, default: konsole IS invoked (precondition)"; fails=$((fails+1)); fi
rec1e="$(cat "$d1e/cache/launch-logs/PROJ-9999e-chief.log" 2>/dev/null || true)"
contains "durable record, default: names the role"    "$rec1e" "headed-arm: role=chief session=PROJ-9999e-chief "
contains "durable record, default: records the mode"  "$rec1e" " context=1m "
contains "durable record, default: records the source" "$rec1e" " source=default "
contains "durable record, default: records autocompact" "$rec1e" " autocompact=auto "

d1f="$tmp/c1f"; mk_stub "$d1f" 1 alive "PROJ-9999f-chief"; mkdir -p "$d1f/cache"
rc1f=0
run_chief_arm "$d1f" "PROJ-9999f-chief" CHIEF_CONTEXT=1m >/dev/null 2>&1 || rc1f=$?
wait_record "$d1f" || true
check "durable record, 1m opt-in: exit 0 (precondition: the launch happened)" "$rc1f" "0"
rec1f="$(cat "$d1f/cache/launch-logs/PROJ-9999f-chief.log" 2>/dev/null || true)"
contains "durable record, 1m opt-in: records the mode"   "$rec1f" " context=1m "
contains "durable record, 1m opt-in: records the source" "$rec1f" " source=explicit "
contains "durable record, 1m opt-in: records autocompact" "$rec1f" " autocompact=auto "

d1g="$tmp/c1g"; mk_stub "$d1g" 1 alive "PROJ-9999g-worker"; mkdir -p "$d1g/cache"
rc1g=0
env -u CHIEF_CONTEXT KONSOLE_CMD="$d1g/konsole" PGREP_CMD="$d1g/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d1g/locks" HEADED_ARM_PROC="$d1g/proc" HIMMELCTL_CACHE_DIR="$d1g/cache" \
    bash "$SCRIPT" "PROJ-9999g-worker" "some/handover-doc.md" "$d1g/signal-never" "$PAST" "$d1g/log" >/dev/null 2>&1 || rc1g=$?
wait_record "$d1g" || true
check "no --role: exit 0 (precondition: the launch happened)" "$rc1g" "0"
if [ -e "$d1g/cache/launch-logs/PROJ-9999g-worker.log" ]; then echo "FAIL - no --role: a non-chief arm wrote a durable context record"; fails=$((fails+1))
else echo "ok - no --role: a non-chief arm writes no durable context record"; fi

d1h="$tmp/c1h"; mk_stub "$d1h" 1 alive "PROJ-9999h-chief"; : > "$d1h/cache"
rc1h=0
run_chief_arm "$d1h" "PROJ-9999h-chief" -u CHIEF_CONTEXT >/dev/null 2>&1 || rc1h=$?
wait_record "$d1h" || true
check "unwritable launch-logs: launch still exits 0" "$rc1h" "0"
contains "unwritable launch-logs: WARN names the gap in the arm log" "$(cat "$d1h/log" 2>/dev/null || true)" "WARN context record NOT written"

d2="$tmp/c2"; mk_stub "$d2" 1 alive "HIMMEL-leg2"
run_headed_arm "$d2" "$REPO" "HIMMEL-leg2" "doc2.md" "$d2/signal-never" "$PAST" "claude-fable-5-1" >/dev/null 2>&1
wait_record "$d2" || true
rec2="$(cat "$d2/record" 2>/dev/null || true)"
contains     "explicit model: carries the given model (Fable stays reachable)" "$rec2" "claude-fable-5-1"
not_contains "explicit model: does not fall back to the default" "$rec2" "claude-opus-5"

d2b="$tmp/c2b"; mk_stub "$d2b" 1 alive "HIMMEL-leg2b"
run_headed_arm "$d2b" "$REPO" "HIMMEL-leg2b" "doc2b.md" "$d2b/signal-never" "$PAST" "claude-opus-5" "standard" >/dev/null 2>&1
wait_record "$d2b" || true
rec2b="$(cat "$d2b/record" 2>/dev/null || true)"
contains     "explicit standard context: passes autocompact 200000" "$rec2b" "--autocompact 200000"
not_contains "explicit standard context: no autocompact auto"       "$rec2b" "--autocompact auto"
not_contains "explicit standard context: no [1m] suffix"            "$rec2b" "[1m]"
log2b="$(cat "$d2b/log" 2>/dev/null || true)"
contains "explicit standard context: log records context=standard" "$log2b" "context=standard"

outc=$(bash "$SCRIPT" HIMMEL-leg2c doc2c.md "$tmp/signal-never-2c" "$PAST" "$tmp/log2c" claude-opus-5 bogus 2>&1)
rcc=$?
check    "bad context value: exit 2"      "$rcc" "2"
contains "bad context value: names the bad value" "$outc" "context must be 1m or standard, got: bogus"

d4="$tmp/c4"; mk_stub "$d4" 0 alive "HIMMEL-dedup"
rc4=0
run_headed_arm "$d4" "$REPO" "HIMMEL-dedup" "doc4.md" "$d4/signal-never" "$PAST" >/dev/null 2>&1 || rc4=$?
check "dedup: exit 0" "$rc4" "0"
settle
if [ -s "$d4/record" ]; then echo "FAIL - dedup: konsole must NOT be invoked"; fails=$((fails+1))
else echo "ok - dedup: konsole not invoked"; fi
log4="$(cat "$d4/log" 2>/dev/null || true)"
contains "dedup: log names it already running" "$log4" "already running"

d4b="$tmp/c4b"; mk_stub "$d4b" 0 alive "HIMMEL-dedup-4b"
rc4b=0
HEADED_ARM_OUTCOME_FILE="$d4b/outcome" run_headed_arm "$d4b" "$REPO" "HIMMEL-dedup-4b" "doc4b.md" "$d4b/signal-never" "$PAST" >/dev/null 2>&1 || rc4b=$?
check "typed outcome: a dedup exits 0 and says already-running" "$rc4b|$(cat "$d4b/outcome" 2>/dev/null)" "0|already-running"
d4c="$tmp/c4c"; mk_stub "$d4c" 1 alive "PROJ-9999-worker4c"
rc4c=0
HEADED_ARM_OUTCOME_FILE="$d4c/outcome" run_headed_arm "$d4c" "$REPO" "PROJ-9999-worker4c" "some/handover-doc.md" "$d4c/signal-never" "$PAST" >/dev/null 2>&1 || rc4c=$?
wait_record "$d4c" || true
check "typed outcome: a confirmed launch exits 0 and says launched" "$rc4c|$(cat "$d4c/outcome" 2>/dev/null)" "0|launched"
rc4d=0
run_headed_arm "$d4" "$REPO" "HIMMEL-dedup" "doc4.md" "$d4/signal-never" "$PAST" >/dev/null 2>&1 || rc4d=$?
check "typed outcome: no outcome file asked, none written (control)" "$rc4d|$([ -e "$d4/outcome" ] && echo written || echo none)" "0|none"

outu="$(bash "$SCRIPT" only one two three 2>&1)"; rcu=$?
check    "too few args: exit 2"     "$rcu" "2"
contains "too few args: usage text" "$outu" "usage: headed-arm.sh"

d6="$tmp/c6"; mk_stub "$d6" 1
rcd=0
KONSOLE_CMD="$d6/konsole" PGREP_CMD="$d6/pgrep" HEADED_ARM_REPO="$REPO" \
  bash "$SCRIPT" "HIMMEL-x" "doc.md" "$d6/signal-never" "not-a-number" "$d6/log" >/dev/null 2>&1 || rcd=$?
check "non-numeric deadline: exit 2" "$rcd" "2"

rck=0
PGREP_CMD="$d6/pgrep" KONSOLE_CMD="$tmp/does-not-exist/konsole" HEADED_ARM_REPO="$REPO" \
  bash "$SCRIPT" "HIMMEL-x" "doc.md" "$d6/signal-never" "$PAST" "$d6/log2" >/dev/null 2>&1 || rck=$?
check "missing konsole on PATH: exit 3" "$rck" "3"

d7="$tmp/c7"; mk_stub "$d7" 1 alive "HIMMEL-sig"
sig7="$d7/signal"; : > "$sig7"
run_headed_arm "$d7" "$REPO" "HIMMEL-sig" "doc7.md" "$sig7" "$FUTURE" >/dev/null 2>&1
wait_record "$d7" || true
if [ -s "$d7/record" ]; then echo "ok - signal file: triggers a launch"
else echo "FAIL - signal file: triggers a launch"; fails=$((fails+1)); fi
log7="$(cat "$d7/log" 2>/dev/null || true)"
contains "signal file: log records the signal seen" "$log7" "signal seen"

d7b="$tmp/c7b"; mk_stub "$d7b" 1 alive "HIMMEL-fastsig"
run_headed_arm "$d7b" "$REPO" "HIMMEL-fastsig" "doc7b.md" "$d7b/signal" "$FUTURE" >/dev/null 2>&1 &
ha7b=$!
n7b=0
while [ "$n7b" -lt 200 ] && ! grep -q ' armed: ' "$d7b/log" 2>/dev/null; do sleep 0.05; n7b=$((n7b+1)); done
sleep 0.5
: > "$d7b/signal"
t7b=$(date +%s)
n7b=0
while [ "$n7b" -lt 800 ] && ! grep -q 'signal seen' "$d7b/log" 2>/dev/null; do sleep 0.05; n7b=$((n7b+1)); done
e7b=$(( $(date +%s) - t7b ))
wait "$ha7b" 2>/dev/null || true
if grep -q 'signal seen' "$d7b/log" && [ "$e7b" -lt 3 ]; then echo "ok - signal file: a signal touched mid-wait is seen in under 3s (${e7b}s)"
else echo "FAIL - signal file: a signal touched mid-wait is seen in under 3s (${e7b}s)"; fails=$((fails+1)); fi

d8="$tmp/c8"; mk_stub "$d8" 1 dying
rc8=0
run_headed_arm "$d8" "$REPO" "HIMMEL-dying" "doc8.md" "$d8/signal-never" "$PAST" >/dev/null 2>&1 || rc8=$?
if [ "$rc8" -ne 0 ]; then echo "ok - dying konsole: exit non-zero, never 0"
else echo "FAIL - dying konsole: exit non-zero, never 0 (got rc=$rc8)"; fails=$((fails+1)); fi
log8="$(cat "$d8/log" 2>/dev/null || true)"
contains     "dying konsole: log says FAILED"           "$log8" "FAILED"
not_contains "dying konsole: log NEVER claims launched" "$log8" "konsole launched"

d9="$tmp/c9"; mkdir -p "$d9/locks/HIMMEL-locked.lock"
date +%s > "$d9/locks/HIMMEL-locked.lock/acquired"
mk_stub "$d9" 1
rc9=0
KONSOLE_CMD="$d9/konsole" PGREP_CMD="$d9/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d9/locks" \
  bash "$SCRIPT" "HIMMEL-locked" "doc9.md" "$d9/signal-never" "$PAST" "$d9/log" >/dev/null 2>&1 || rc9=$?
check "held lock: exit 6 (unresolved, not a confirmed dedup)" "$rc9" "6"
settle
if [ -s "$d9/record" ]; then echo "FAIL - held lock: konsole must NOT be invoked"; fails=$((fails+1))
else echo "ok - held lock: konsole not invoked"; fi
log9="$(cat "$d9/log" 2>/dev/null || true)"
contains "held lock: log names the claim" "$log9" "still claimed after waiting"

d10a="$tmp/c10a"
mk_stub "$d10a" 0
mk_matcher_pgrep "$d10a" "claude --model x -n PROJ-2545Xworker load foo and continue" "PROJ-2545.worker"
rc10a=0
run_headed_arm "$d10a" "$REPO" "PROJ-2545.worker" "doc10a.md" "$d10a/signal-never" "$PAST" >/dev/null 2>&1 || rc10a=$?
check "regex metachar: exit 0 (a launch, not a dedup)" "$rc10a" "0"
wait_record "$d10a" || true
if [ -s "$d10a/record" ]; then echo "ok - regex metachar: literal '.' does NOT false-match a different session"
else echo "FAIL - regex metachar: literal '.' does NOT false-match a different session"; fails=$((fails+1)); fi
d10b="$tmp/c10b"
mk_stub "$d10b" 0
mk_matcher_pgrep "$d10b" "claude --model x -n PROJ-2545.worker load foo and continue" "PROJ-2545.worker"
rc10b=0
run_headed_arm "$d10b" "$REPO" "PROJ-2545.worker" "doc10b.md" "$d10b/signal-never" "$PAST" >/dev/null 2>&1 || rc10b=$?
check "regex metachar: still dedups its own literal name" "$rc10b" "0"
settle
if [ -s "$d10b/record" ]; then echo "FAIL - regex metachar: konsole must NOT be invoked (self-match)"; fails=$((fails+1))
else echo "ok - regex metachar: konsole not invoked (self-match)"; fi

d11="$tmp/c11"; mk_stub "$d11" 1
rc11=0
KONSOLE_CMD="$d11/konsole" PGREP_CMD="$tmp/does-not-exist/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d11/locks" \
  bash "$SCRIPT" "HIMMEL-nopgrep" "doc11.md" "$d11/signal-never" "$PAST" "$d11/log" >/dev/null 2>&1 || rc11=$?
check "missing pgrep: exit 4" "$rc11" "4"
settle
if [ -s "$d11/record" ]; then echo "FAIL - missing pgrep: konsole must NOT be invoked"; fails=$((fails+1))
else echo "ok - missing pgrep: konsole not invoked"; fi

d12="$tmp/c12"; mk_stub "$d12" 1
: > "$d12/blocker"
rc12=0
KONSOLE_CMD="$d12/konsole" PGREP_CMD="$d12/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d12/blocker/locks" \
  bash "$SCRIPT" "HIMMEL-nolockroot" "doc12.md" "$d12/signal-never" "$PAST" "$d12/log" >/dev/null 2>&1 || rc12=$?
check "unwritable lock root: exit 5, distinct from a dedup" "$rc12" "5"
settle
if [ -s "$d12/record" ]; then echo "FAIL - unwritable lock root: konsole must NOT be invoked"; fails=$((fails+1))
else echo "ok - unwritable lock root: konsole not invoked"; fi

d13="$tmp/c13"; mk_stub "$d13" 1 alive "HIMMEL-recover"
mkdir -p "$d13/locks/HIMMEL-recover.lock"
date +%s > "$d13/locks/HIMMEL-recover.lock/acquired"
( sleep 0.3; rm -rf "$d13/locks/HIMMEL-recover.lock" ) &
rc13=0
KONSOLE_CMD="$d13/konsole" PGREP_CMD="$d13/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d13/locks" HEADED_ARM_PROC="$d13/proc" \
  bash "$SCRIPT" "HIMMEL-recover" "doc13.md" "$d13/signal-never" "$PAST" "$d13/log" >/dev/null 2>&1 || rc13=$?
check "retry recovers a failed holder: exit 0" "$rc13" "0"
wait_record "$d13" || true
if [ -s "$d13/record" ]; then echo "ok - retry recovers a failed holder: konsole IS invoked"
else echo "FAIL - retry recovers a failed holder: konsole IS invoked"; fails=$((fails+1)); fi
log13="$(cat "$d13/log" 2>/dev/null || true)"
contains "retry recovers a failed holder: log says launched" "$log13" "konsole launched"

d14="$tmp/c14"; mk_stub "$d14" 1
mkdir -p "$d14/locks/HIMMEL-donedeal.lock"
date +%s > "$d14/locks/HIMMEL-donedeal.lock/acquired"
_fake_claude_proc "$d14" "HIMMEL-donedeal"
cat > "$d14/pgrep" <<PGREP_EOF
#!/usr/bin/env bash
n=\$(( \$(cat "$d14/pgrep-calls" 2>/dev/null || echo 0) + 1 ))
printf '%s' "\$n" > "$d14/pgrep-calls"
if [ "\$n" -ge 3 ]; then
    rm -rf "$d14/locks/HIMMEL-donedeal.lock"
    echo 9001
    exit 0
fi
exit 1
PGREP_EOF
chmod 755 "$d14/pgrep"
rc14=0
KONSOLE_CMD="$d14/konsole" PGREP_CMD="$d14/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d14/locks" HEADED_ARM_PROC="$d14/proc" \
  bash "$SCRIPT" "HIMMEL-donedeal" "doc14.md" "$d14/signal-never" "$PAST" "$d14/log" >/dev/null 2>&1 || rc14=$?
check "retry backs off on a genuine dedup: exit 0" "$rc14" "0"
settle
if [ -s "$d14/record" ]; then echo "FAIL - retry backs off on a genuine dedup: konsole must NOT be invoked"; fails=$((fails+1))
else echo "ok - retry backs off on a genuine dedup: konsole not invoked"; fi
log14="$(cat "$d14/log" 2>/dev/null || true)"
contains "retry backs off on a genuine dedup: log names the claim-retry loop's dedup line" "$log14" "a session named HIMMEL-donedeal is already running - not launching"

d15="$tmp/c15"; mkdir -p "$d15"
FAKEMKTEMP="$d15/fakemktemp"; mkdir -p "$FAKEMKTEMP"
for _t in bash cat chmod date dirname env grep kill mkdir mv printf rm rmdir sed sleep true; do
  _p="$(command -v "$_t" 2>/dev/null)" && ln -sf "$_p" "$FAKEMKTEMP/$_t" 2>/dev/null
done
cat > "$FAKEMKTEMP/mktemp" <<'MKTEMP_EOF'
#!/usr/bin/env bash
exit 1
MKTEMP_EOF
chmod 755 "$FAKEMKTEMP/mktemp"
# shellcheck disable=SC2016
mktemp_line_no="$(grep -n 'tmp="\$(mktemp -d' "$HERE/test-headed-arm.sh" | head -1 | cut -d: -f1)"
snippet_file="$d15/snippet.sh"
{
  sed -n "1,${mktemp_line_no}p" "$HERE/test-headed-arm.sh"
  # shellcheck disable=SC2016
  echo 'echo "REACHED-AFTER-MKTEMP: tmp=[$tmp]"'
} > "$snippet_file"
out15="$(PATH="$FAKEMKTEMP" bash "$snippet_file" 2>&1)"; rc15=$?
if [ "$rc15" -ne 0 ]; then echo "ok - suite's own mktemp failure: aborts non-zero"
else echo "FAIL - suite's own mktemp failure: aborts non-zero (got rc=0)"; fails=$((fails+1)); fi
not_contains "suite's own mktemp failure: never reaches past the check" "$out15" "REACHED-AFTER-MKTEMP"

race_run() {
  local root="$1"
  mkdir -p "$root/dA" "$root/dB" "$root/repo" "$root/barrier" "$root/locks/HIMMEL-race.lock" "$root/shared"
  echo $(( $(date +%s) - 999 )) > "$root/locks/HIMMEL-race.lock/acquired"
  local d
  for d in dA dB; do
    cat > "$root/$d/konsole" <<KONSOLE_EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "\$(dirname "\$0")/record"
: > "$root/shared/session-marker"
sleep 2
KONSOLE_EOF
    chmod 755 "$root/$d/konsole"
    _fake_claude_proc "$root/$d" "HIMMEL-race"
    cat > "$root/$d/pgrep" <<PGREP_EOF
#!/usr/bin/env bash
if [ -e "$root/shared/session-marker" ]; then echo 9001; exit 0; fi
exit 1
PGREP_EOF
    chmod 755 "$root/$d/pgrep"
  done
  local id
  for id in A B; do
    cat > "$root/barrier/hook$id" <<HOOK_EOF
#!/usr/bin/env bash
: > "$root/barrier/ready-$id"
n=0
while [ ! -e "$root/barrier/go-$id" ]; do sleep 0.01; n=\$((n+1)); [ "\$n" -lt 500 ] || break; done
HOOK_EOF
    chmod 755 "$root/barrier/hook$id"
  done
  local past; past=$(( $(date +%s) - 100 ))
  HEADED_ARM_LOCK_DIR="$root/locks" HEADED_ARM_STALE_HOOK="$root/barrier/hookA" \
    KONSOLE_CMD="$root/dA/konsole" PGREP_CMD="$root/dA/pgrep" HEADED_ARM_REPO="$root/repo" HEADED_ARM_PROC="$root/dA/proc" \
    bash "$SCRIPT" "HIMMEL-race" "docA.md" "$root/dA/signal-never" "$past" "$root/dA/log" >/dev/null 2>&1 &
  local pida=$!
  HEADED_ARM_LOCK_DIR="$root/locks" HEADED_ARM_STALE_HOOK="$root/barrier/hookB" \
    KONSOLE_CMD="$root/dB/konsole" PGREP_CMD="$root/dB/pgrep" HEADED_ARM_REPO="$root/repo" HEADED_ARM_PROC="$root/dB/proc" \
    bash "$SCRIPT" "HIMMEL-race" "docB.md" "$root/dB/signal-never" "$past" "$root/dB/log" >/dev/null 2>&1 &
  local pidb=$!
  local n=0
  while [ ! -e "$root/barrier/ready-A" ] || [ ! -e "$root/barrier/ready-B" ]; do
    sleep 0.02; n=$((n+1)); [ "$n" -lt 500 ] || break
  done
  race_a_ready=0; race_b_ready=0
  [ -e "$root/barrier/ready-A" ] && race_a_ready=1
  [ -e "$root/barrier/ready-B" ] && race_b_ready=1
  : > "$root/barrier/go-A"
  : > "$root/barrier/go-B"
  wait "$pida" 2>/dev/null; rc_a=$?
  wait "$pidb" 2>/dev/null; rc_b=$?
  race_a=0; race_b=0
  [ -s "$root/dA/record" ] && race_a=1
  [ -s "$root/dB/record" ] && race_b=1
}
race_both=0
race_neither_silent=0
race_neither_loud=0
race_one_winner=0
race_barrier_missed=0
race_iters=5
race_i=0
while [ "$race_i" -lt "$race_iters" ]; do
  race_i=$((race_i+1))
  rroot="$tmp/race$race_i"
  race_run "$rroot"
  if [ "$race_a_ready" -ne 1 ] || [ "$race_b_ready" -ne 1 ]; then
    race_barrier_missed=$((race_barrier_missed+1))
    echo "  race iteration $race_i: BARRIER NOT REACHED by both contenders (ready_a=$race_a_ready ready_b=$race_b_ready) - not a real race, result discarded"
    continue
  fi
  race_total=$((race_a + race_b))
  if [ "$race_total" -eq 2 ]; then
    race_both=$((race_both+1))
    echo "  race iteration $race_i: BOTH contenders launched (would be a duplicate window) - rc_a=$rc_a rc_b=$rc_b"
  elif [ "$race_total" -eq 0 ]; then
    if [ "$rc_a" -eq 0 ] && [ "$rc_b" -eq 0 ]; then
      race_neither_silent=$((race_neither_silent+1))
      echo "  race iteration $race_i: NEITHER contender launched, but BOTH A and B exited 0 without launching - vacuous success (rc_a=$rc_a rc_b=$rc_b)"
    elif [ "$rc_a" -eq 0 ]; then
      race_neither_silent=$((race_neither_silent+1))
      echo "  race iteration $race_i: NEITHER contender launched, but A exited 0 without launching - vacuous success (rc_a=$rc_a rc_b=$rc_b)"
    elif [ "$rc_b" -eq 0 ]; then
      race_neither_silent=$((race_neither_silent+1))
      echo "  race iteration $race_i: NEITHER contender launched, but B exited 0 without launching - vacuous success (rc_a=$rc_a rc_b=$rc_b)"
    else
      race_neither_loud=$((race_neither_loud+1))
      echo "  race iteration $race_i: NEITHER contender launched, but both said so loudly - a legitimate double-loss, not a stuck lock (rc_a=$rc_a rc_b=$rc_b)"
    fi
  else
    race_one_winner=$((race_one_winner+1))
  fi
done
if [ "$race_both" -eq 0 ] && [ "$race_neither_silent" -eq 0 ] && [ "$race_barrier_missed" -eq 0 ] && [ "$race_one_winner" -ge 1 ]; then
  echo "ok - atomic steal: $race_iters/$race_iters race iterations, never both launched, every zero-launch iteration ($race_neither_loud) was reported loudly by both arms, and $race_one_winner genuine one-winner reclamation(s) actually happened"
elif [ "$race_both" -eq 0 ] && [ "$race_neither_silent" -eq 0 ] && [ "$race_barrier_missed" -eq 0 ] && [ "$race_one_winner" -eq 0 ]; then
  echo "FAIL - atomic steal: every iteration was a double-loss - this run PROVED NOTHING about whether the lock can actually be reclaimed, not that it works"
  fails=$((fails+1))
else
  echo "FAIL - atomic steal: $race_both/$race_iters had BOTH launch, $race_neither_silent/$race_iters had a SILENT (exit 0) zero-launch, $race_barrier_missed/$race_iters never reached the race barrier (not a real race), $race_one_winner genuine winner(s)"
  fails=$((fails+1))
fi

d17="$tmp/c17"; mkdir -p "$d17/locks/HIMMEL-unresolved.lock"
date +%s > "$d17/locks/HIMMEL-unresolved.lock/acquired"
mk_stub "$d17" 1
rc17=0
KONSOLE_CMD="$d17/konsole" PGREP_CMD="$d17/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d17/locks" \
  bash "$SCRIPT" "HIMMEL-unresolved" "doc17.md" "$d17/signal-never" "$PAST" "$d17/log" >/dev/null 2>&1 || rc17=$?
check "unresolved arm: exit 6, distinct from dedup's exit 0" "$rc17" "6"
log17="$(cat "$d17/log" 2>/dev/null || true)"
contains "unresolved arm: log says UNRESOLVED" "$log17" "UNRESOLVED"

d18="$tmp/c18"; mkdir -p "$d18"
LOCK18="$d18/locks/HIMMEL-slow.lock"
cat > "$d18/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
sleep 5
KONSOLE_EOF
chmod 755 "$d18/konsole"
_fake_claude_proc "$d18" "HIMMEL-slow"
cat > "$d18/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
dir="$(dirname "$0")"
[ -s "$dir/record" ] || exit 1
count_file="$dir/post-launch-calls"
n=0
[ -f "$count_file" ] && n="$(cat "$count_file")"
n=$((n+1))
echo "$n" > "$count_file"
if [ "$n" -ge 20 ]; then echo 9001; exit 0; fi
exit 1
PGREP_EOF
chmod 755 "$d18/pgrep"
KONSOLE_CMD="$d18/konsole" PGREP_CMD="$d18/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d18/locks" HEADED_ARM_PROC="$d18/proc" \
  bash "$SCRIPT" "HIMMEL-slow" "doc18.md" "$d18/signal-never" "$PAST" "$d18/log" >/dev/null 2>&1 &
pid18=$!
asked18() { local c; c="$(cat "$d18/post-launch-calls" 2>/dev/null)"; [ "${c:-0}" -ge 5 ]; }
n18=0
while [ "$n18" -lt 400 ] && ! asked18; do sleep 0.05; n18=$((n18+1)); done
if [ ! -s "$d18/record" ]; then
  echo "FAIL - slow startup: the stand-in konsole never wrote its record, so the lock could not be judged"
  fails=$((fails+1))
elif ! asked18; then
  echo "FAIL - slow startup: the launcher did not look for the session 5 times, so the lock could not be judged"
  fails=$((fails+1))
elif [ -d "$LOCK18" ]; then
  echo "ok - slow startup: lock still held while the session is unconfirmed (not released before confirmation)"
else
  echo "FAIL - slow startup: lock already released before the session could be confirmed"
  fails=$((fails+1))
fi
wait "$pid18" 2>/dev/null; rc18=$?
check "slow startup: exit 0 once confirmed" "$rc18" "0"
log18="$(cat "$d18/log" 2>/dev/null || true)"
not_contains "slow startup: no UNCONFIRMED (it confirmed within budget)" "$log18" "UNCONFIRMED"

d19="$tmp/c19"; mk_stub "$d19" 1
cat > "$d19/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
exit 1
PGREP_EOF
chmod 755 "$d19/pgrep"
LOCK19="$d19/locks/HIMMEL-neverseen.lock"
rc19=0
KONSOLE_CMD="$d19/konsole" PGREP_CMD="$d19/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d19/locks" \
  bash "$SCRIPT" "HIMMEL-neverseen" "doc19.md" "$d19/signal-never" "$PAST" "$d19/log" >/dev/null 2>&1 || rc19=$?
check "budget exhausted: exit 7, distinct from a confirmed launch's exit 0" "$rc19" "7"
if [ -d "$LOCK19" ]; then
  echo "FAIL - budget exhausted: lock must be released, not held forever"
  fails=$((fails+1))
else
  echo "ok - budget exhausted: lock released anyway"
fi
log19="$(cat "$d19/log" 2>/dev/null || true)"
contains "budget exhausted: log names it plainly" "$log19" "UNCONFIRMED"

d20="$tmp/c20"; mkdir -p "$d20/dA" "$d20/repo" "$d20/locks"
chmod 755 "$d20/locks"
LOCK20="$d20/locks/HIMMEL-stampfail.lock"
cat > "$d20/dA/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
sleep 2
KONSOLE_EOF
chmod 755 "$d20/dA/konsole"
cat > "$d20/dA/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
exit 1
PGREP_EOF
chmod 755 "$d20/dA/pgrep"
: > "$d20/dA/log"
: > "$d20/stderr"
rc20=0
( umask 0777
  HEADED_ARM_LOCK_DIR="$d20/locks" KONSOLE_CMD="$d20/dA/konsole" PGREP_CMD="$d20/dA/pgrep" HEADED_ARM_REPO="$d20/repo" \
    bash "$SCRIPT" "HIMMEL-stampfail" "doc20.md" "$d20/dA/signal-never" "$PAST" "$d20/dA/log" >/dev/null 2>"$d20/stderr"
) || rc20=$?
stderr20="$(cat "$d20/stderr" 2>/dev/null || true)"
check "unstampable lock: exit 8, distinct from every other outcome" "$rc20" "8"
if [ -d "$LOCK20" ]; then
  chmod 700 "$LOCK20" 2>/dev/null; rm -rf "$LOCK20"
  echo "FAIL - unstampable lock: must be removed, never held as a silent wedge"
  fails=$((fails+1))
else
  echo "ok - unstampable lock: removed rather than wedged"
fi
if [ -s "$d20/dA/record" ]; then
  echo "FAIL - unstampable lock: konsole must NEVER be invoked (refused before launch)"
  fails=$((fails+1))
else
  echo "ok - unstampable lock: konsole never invoked (refused before launch)"
fi
contains "unstampable lock: stderr names the cause" "$stderr20" "acquired stamp"

d20b="$tmp/c20b"; mkdir -p "$d20b/dA" "$d20b/repo" "$d20b/locks" "$d20b/bin"
chmod 755 "$d20b/locks"
LOCK20B="$d20b/locks/HIMMEL-stampfail-bsd.lock"
SIBLING20B="$d20b/locks/HIMMEL-stampfail-bsd.lock.keep"
mkdir -p "$SIBLING20B"; : > "$SIBLING20B/acquired"
REAL_RM="$(command -v rm)"
cat > "$d20b/bin/rm" <<RM_EOF
#!/usr/bin/env bash
for a in "\$@"; do
  case "\$a" in -*) continue ;; esac
  if [ -d "\$a" ]; then
    case "\$(ls -ld "\$a")" in d---*) echo "rm: \$a: Permission denied" >&2; exit 1 ;; esac
  fi
done
exec "$REAL_RM" "\$@"
RM_EOF
chmod 755 "$d20b/bin/rm"
mkdir -p "$d20b/probe"; chmod 000 "$d20b/probe"
PATH="$d20b/bin:$PATH" rm -rf "$d20b/probe" 2>/dev/null
if [ -d "$d20b/probe" ]; then
  echo "ok - bsd-rm emulation: refuses a mode-000 directory"
else
  echo "FAIL - bsd-rm emulation: stub removed a mode-000 directory, so the case below is vacuous"
  fails=$((fails+1))
fi
chmod 700 "$d20b/probe"; "$REAL_RM" -rf "$d20b/probe"
cp "$d20/dA/konsole" "$d20b/dA/konsole"; cp "$d20/dA/pgrep" "$d20b/dA/pgrep"
: > "$d20b/dA/log"; : > "$d20b/stderr"
rc20b=0
( umask 0777
  PATH="$d20b/bin:$PATH" HEADED_ARM_LOCK_DIR="$d20b/locks" KONSOLE_CMD="$d20b/dA/konsole" PGREP_CMD="$d20b/dA/pgrep" HEADED_ARM_REPO="$d20b/repo" \
    bash "$SCRIPT" "HIMMEL-stampfail-bsd" "doc20b.md" "$d20b/dA/signal-never" "$PAST" "$d20b/dA/log" >/dev/null 2>"$d20b/stderr"
) || rc20b=$?
check "unstampable lock under bsd rm: still exit 8" "$rc20b" "8"
if [ -d "$LOCK20B" ]; then
  chmod 700 "$LOCK20B" 2>/dev/null; "$REAL_RM" -rf "$LOCK20B"
  echo "FAIL - unstampable lock under bsd rm: mode-000 lock left behind (a silent wedge)"
  fails=$((fails+1))
else
  echo "ok - unstampable lock under bsd rm: removed"
fi
if [ -f "$SIBLING20B/acquired" ]; then
  echo "ok - unstampable lock under bsd rm: sibling lock dir untouched"
else
  echo "FAIL - unstampable lock under bsd rm: cleanup reached a sibling path"
  fails=$((fails+1))
fi
if [ -s "$d20b/dA/record" ]; then
  echo "FAIL - unstampable lock under bsd rm: konsole must NEVER be invoked"
  fails=$((fails+1))
else
  echo "ok - unstampable lock under bsd rm: konsole never invoked"
fi

d20c="$tmp/c20c"; mkdir -p "$d20c/dA" "$d20c/repo" "$d20c/locks" "$d20c/bin" "$d20c/outside"
chmod 755 "$d20c/locks"
LOCK20C="$d20c/locks/HIMMEL-stampfail-link.lock"
chmod 000 "$d20c/outside"
cat > "$d20c/bin/mkdir" <<MKDIR_EOF
#!/usr/bin/env bash
"$(command -v mkdir)" "\$@" || exit \$?
case "\${!#}" in
  */HIMMEL-stampfail-link.lock)
    chmod 700 "\${!#}"; ln -s "$d20c/outside" "\${!#}/link" && : > "$d20c/planted"; chmod 000 "\${!#}" ;;
esac
MKDIR_EOF
chmod 755 "$d20c/bin/mkdir"
cp "$d20b/bin/rm" "$d20c/bin/rm"
cp "$d20/dA/konsole" "$d20c/dA/konsole"; cp "$d20/dA/pgrep" "$d20c/dA/pgrep"
: > "$d20c/dA/log"; : > "$d20c/stderr"
rc20c=0
( umask 0777
  PATH="$d20c/bin:$PATH" HEADED_ARM_LOCK_DIR="$d20c/locks" KONSOLE_CMD="$d20c/dA/konsole" PGREP_CMD="$d20c/dA/pgrep" HEADED_ARM_REPO="$d20c/repo" \
    bash "$SCRIPT" "HIMMEL-stampfail-link" "doc20c.md" "$d20c/dA/signal-never" "$PAST" "$d20c/dA/log" >/dev/null 2>"$d20c/stderr"
) || rc20c=$?
check "unstampable lock holding a symlink: still exit 8" "$rc20c" "8"
check "unstampable lock holding a symlink: symlink was planted inside the lock" "$([ -e "$d20c/planted" ] && echo yes || echo no)" "yes"
if [ -d "$LOCK20C" ]; then
  chmod -R 700 "$LOCK20C" 2>/dev/null; "$REAL_RM" -rf "$LOCK20C"
  echo "FAIL - unstampable lock holding a symlink: lock left behind"
  fails=$((fails+1))
else
  echo "ok - unstampable lock holding a symlink: removed"
fi
case "$(ls -ld "$d20c/outside")" in
  d---------*) echo "ok - unstampable lock holding a symlink: outside dir keeps mode 000 (chmod did not follow)" ;;
  *) echo "FAIL - unstampable lock holding a symlink: outside dir mode changed - chmod followed the link"
     fails=$((fails+1)) ;;
esac
chmod 700 "$d20c/outside" 2>/dev/null

d21="$tmp/c21"; mk_stub "$d21" 1 alive "HIMMEL-neardeadline"
NEAR_FUTURE=$(( $(date +%s) + 2 ))
rc21=0
KONSOLE_CMD="$d21/konsole" PGREP_CMD="$d21/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d21/locks" HEADED_ARM_PROC="$d21/proc" \
  bash "$SCRIPT" "HIMMEL-neardeadline" "doc21.md" "$d21/signal-never" "$NEAR_FUTURE" "$d21/log" >/dev/null 2>&1 &
pid21=$!
sleep 4
log21_early="$(cat "$d21/log" 2>/dev/null || true)"
wait "$pid21" 2>/dev/null; rc21=$?
contains "near deadline: fires within a small tolerance, not up to 30s late" "$log21_early" "deadline reached"
check "near deadline: exit 0 (a launch, not a dedup)" "$rc21" "0"

d22="$tmp/c22"; mk_stub "$d22" 1 alive "HIMMEL-leadingzero"
NEAR_FUTURE22=$(( $(date +%s) + 2 ))
DEADLINE_LZ="0${NEAR_FUTURE22}"
rc22=0
: > "$d22/stderr"
KONSOLE_CMD="$d22/konsole" PGREP_CMD="$d22/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d22/locks" HEADED_ARM_PROC="$d22/proc" \
  bash "$SCRIPT" "HIMMEL-leadingzero" "doc22.md" "$d22/signal-never" "$DEADLINE_LZ" "$d22/log" >/dev/null 2>"$d22/stderr" || rc22=$?
log22="$(cat "$d22/log" 2>/dev/null || true)"
stderr22="$(cat "$d22/stderr" 2>/dev/null || true)"
contains     "leading-zero deadline: still fires 'deadline reached'" "$log22" "deadline reached"
not_contains "leading-zero deadline: no bash arithmetic error on stderr" "$stderr22" "value too great for base"
if [ -s "$d22/record" ]; then echo "ok - leading-zero deadline: konsole IS invoked"
else echo "FAIL - leading-zero deadline: konsole IS invoked"; fails=$((fails+1)); fi
check "leading-zero deadline: exit 0 (a clean launch, confirmed)" "$rc22" "0"

d23="$tmp/c23"; mk_stub "$d23" 1
mkdir -p "$d23/real-elsewhere"
ln -s "$d23/real-elsewhere" "$d23/locks-symlink"
rc23=0
: > "$d23/stderr"
KONSOLE_CMD="$d23/konsole" PGREP_CMD="$d23/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d23/locks-symlink" \
  bash "$SCRIPT" "HIMMEL-symlink" "doc23.md" "$d23/signal-never" "$PAST" "$d23/log" >/dev/null 2>"$d23/stderr" || rc23=$?
stderr23="$(cat "$d23/stderr" 2>/dev/null || true)"
check "symlinked lock root: exit 5, distinct from a dedup" "$rc23" "5"
contains "symlinked lock root: stderr names the cause" "$stderr23" "SYMLINK"
if [ -s "$d23/record" ]; then echo "FAIL - symlinked lock root: konsole must NEVER be invoked"; fails=$((fails+1))
else echo "ok - symlinked lock root: konsole never invoked"; fi

d24="$tmp/c24"; mk_stub "$d24" 1
mkdir -p "$d24/locks-open"
chmod 777 "$d24/locks-open"
rc24=0
: > "$d24/stderr"
KONSOLE_CMD="$d24/konsole" PGREP_CMD="$d24/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d24/locks-open" \
  bash "$SCRIPT" "HIMMEL-writable" "doc24.md" "$d24/signal-never" "$PAST" "$d24/log" >/dev/null 2>"$d24/stderr" || rc24=$?
stderr24="$(cat "$d24/stderr" 2>/dev/null || true)"
check "group/world-writable lock root: exit 5, distinct from a dedup" "$rc24" "5"
contains "group/world-writable lock root: stderr names the cause" "$stderr24" "writable"
if [ -s "$d24/record" ]; then echo "FAIL - group/world-writable lock root: konsole must NEVER be invoked"; fails=$((fails+1))
else echo "ok - group/world-writable lock root: konsole never invoked"; fi
chmod 700 "$d24/locks-open" 2>/dev/null

if ! command -v sudo >/dev/null 2>&1 || ! sudo -n true >/dev/null 2>&1; then
  echo "ok - SKIPPED: lock root owned by another uid (no passwordless privilege escalation on this host to arrange one - sudo -n true failed)"
else
  d25="$tmp/c25"; mk_stub "$d25" 1
  mkdir -p "$d25/locks-otheruid"
  if sudo -n chown nobody:nobody "$d25/locks-otheruid" >/dev/null 2>&1; then
    rc25=0
    : > "$d25/stderr"
    KONSOLE_CMD="$d25/konsole" PGREP_CMD="$d25/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d25/locks-otheruid" \
      bash "$SCRIPT" "HIMMEL-otheruid" "doc25.md" "$d25/signal-never" "$PAST" "$d25/log" >/dev/null 2>"$d25/stderr" || rc25=$?
    stderr25="$(cat "$d25/stderr" 2>/dev/null || true)"
    check "lock root owned by another uid: exit 5, distinct from a dedup" "$rc25" "5"
    contains "lock root owned by another uid: stderr names the cause" "$stderr25" "owned"
    if [ -s "$d25/record" ]; then echo "FAIL - lock root owned by another uid: konsole must NEVER be invoked"; fails=$((fails+1))
    else echo "ok - lock root owned by another uid: konsole never invoked"; fi
    sudo -n chown "$(id -u):$(id -g)" "$d25/locks-otheruid" >/dev/null 2>&1
  else
    echo "ok - SKIPPED: lock root owned by another uid (sudo -n chown to nobody:nobody failed - no usable privilege on this host)"
  fi
fi

d26="$tmp/c26"; mk_stub "$d26" 1 alive "HIMMEL-freshroot"
rc26=0
KONSOLE_CMD="$d26/konsole" PGREP_CMD="$d26/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d26/locks-fresh" HEADED_ARM_PROC="$d26/proc" \
  bash "$SCRIPT" "HIMMEL-freshroot" "doc26.md" "$d26/signal-never" "$PAST" "$d26/log" >/dev/null 2>&1 || rc26=$?
check "fresh lock root: exit 0 (happy path unaffected)" "$rc26" "0"
root_mode="$(stat -c '%a' "$d26/locks-fresh" 2>/dev/null || stat -f '%Lp' "$d26/locks-fresh" 2>/dev/null || true)"  # gnu-ok: GNU stat -c is paired with the BSD stat -f fallback on this same line
check "fresh lock root: created mode 0700" "$root_mode" "700"
if [ -s "$d26/record" ]; then echo "ok - fresh lock root: konsole IS invoked"
else echo "FAIL - fresh lock root: konsole IS invoked"; fails=$((fails+1)); fi

d27="$tmp/c27"
mkdir -p "$d27"
cat > "$d27/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
sleep 5
KONSOLE_EOF
chmod 755 "$d27/konsole"
mkdir -p "$d27/proc/9001"; echo konsole > "$d27/proc/9001/comm"
cat > "$d27/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
dir="$(dirname "$0")"
[ -s "$dir/record" ] || exit 1
pattern="$2"
line="konsole --workdir /repo -p tabtitle=HIMMEL-argvtest -e env -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_PID -u CLAUDE_CODE_SESSION_ID CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1 HIMMEL_INITIATIVE=x ARMAUTOMERGE=1 claude --model claude-fable-5-1 -n HIMMEL-argvtest load doc27.md and continue"
if grep -Eq -- "$pattern" <<< "$line"; then echo 9001; exit 0; fi
exit 1
PGREP_EOF
chmod 755 "$d27/pgrep"
rc27=0
KONSOLE_CMD="$d27/konsole" PGREP_CMD="$d27/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d27/locks" HEADED_ARM_PROC="$d27/proc" \
  bash "$SCRIPT" "HIMMEL-argvtest" "doc27.md" "$d27/signal-never" "$PAST" "$d27/log" >/dev/null 2>&1 || rc27=$?
check "konsole-argv false match: exit 7, never confirmed via the launcher's own pid" "$rc27" "7"
log27="$(cat "$d27/log" 2>/dev/null || true)"
contains "konsole-argv false match: log says UNCONFIRMED" "$log27" "UNCONFIRMED"

d28="$tmp/c28"; mk_stub "$d28" 1 alive "HIMMEL-postlockrace"
cat > "$d28/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
dir="$(dirname "$0")"
count_file="$dir/call-count"
n=0
[ -f "$count_file" ] && n="$(cat "$count_file")"
n=$((n+1))
echo "$n" > "$count_file"
if [ "$n" -le 2 ]; then exit 1; fi
echo 9001
exit 0
PGREP_EOF
chmod 755 "$d28/pgrep"
rc28=0
KONSOLE_CMD="$d28/konsole" PGREP_CMD="$d28/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d28/locks" HEADED_ARM_PROC="$d28/proc" \
  bash "$SCRIPT" "HIMMEL-postlockrace" "doc28.md" "$d28/signal-never" "$PAST" "$d28/log" >/dev/null 2>&1 || rc28=$?
check "post-lock recheck: exit 0 (defers to the session that appeared)" "$rc28" "0"
if [ -s "$d28/record" ]; then echo "FAIL - post-lock recheck: konsole must NEVER be invoked"; fails=$((fails+1))
else echo "ok - post-lock recheck: konsole never invoked"; fi
if [ -d "$d28/locks/HIMMEL-postlockrace.lock" ]; then
  echo "FAIL - post-lock recheck: lock must be released, not held"
  fails=$((fails+1))
else
  echo "ok - post-lock recheck: lock released"
fi
log28="$(cat "$d28/log" 2>/dev/null || true)"
contains "post-lock recheck: log names the appeared-after-claim race" "$log28" "appeared after this arm claimed the lock"

d29="$tmp/c29"
mkdir -p "$d29"
_fake_claude_proc "$d29" "HIMMEL-handoff"
cat > "$d29/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
: > "$(dirname "$0")/confirmable"
exit 0
KONSOLE_EOF
chmod 755 "$d29/konsole"
cat > "$d29/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
if [ -e "$(dirname "$0")/confirmable" ]; then echo 9001; exit 0; fi
exit 1
PGREP_EOF
chmod 755 "$d29/pgrep"
rc29=0
KONSOLE_CMD="$d29/konsole" PGREP_CMD="$d29/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d29/locks" HEADED_ARM_PROC="$d29/proc" \
  bash "$SCRIPT" "HIMMEL-handoff" "doc29.md" "$d29/signal-never" "$PAST" "$d29/log" >/dev/null 2>&1 || rc29=$?
check "konsole hand-off (dead pid, confirmed session): exit 0, a success" "$rc29" "0"
log29="$(cat "$d29/log" 2>/dev/null || true)"
not_contains "konsole hand-off: log never says FAILED" "$log29" "FAILED"

d30="$tmp/c30"; mk_stub "$d30" 1
cat > "$d30/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
exit 2
PGREP_EOF
chmod 755 "$d30/pgrep"
rc30=0
KONSOLE_CMD="$d30/konsole" PGREP_CMD="$d30/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d30/locks" HEADED_ARM_PROC="$d30/proc" \
  bash "$SCRIPT" "HIMMEL-scanfail" "doc30.md" "$d30/signal-never" "$PAST" "$d30/log" >/dev/null 2>&1 || rc30=$?
check "pgrep scan failure (rc=2): refuses with its own distinct exit" "$rc30" "9"
if [ -s "$d30/record" ]; then echo "FAIL - pgrep scan failure: konsole must NEVER be invoked"; fails=$((fails+1))
else echo "ok - pgrep scan failure: konsole never invoked"; fi
log30="$(cat "$d30/log" 2>/dev/null || true)"
contains "pgrep scan failure: log names it INDETERMINATE" "$log30" "INDETERMINATE"

mk_count_pgrep() {
  local dir="$1" call="$2" result="$3"
  cat > "$dir/pgrep" <<PGREP_EOF
#!/usr/bin/env bash
echo scan >> "$dir/pgrep-calls"
if [ -e "$dir/confirmable" ]; then echo 9001; exit 0; fi
if [ "\$(wc -l < "$dir/pgrep-calls")" -eq "$call" ]; then
  if [ "$result" = fail ]; then exit 2; fi
  echo 9001
  exit 0
fi
exit 1
PGREP_EOF
  chmod 755 "$dir/pgrep"
}

run_scan_case() {
  local row="$1" call="$2" result="$3" expected="$4" log_text="$5"
  local dir="$tmp/$row" name="scan-$row" rc=0 outcome
  mk_stub "$dir" 1 alive "$name"
  mk_count_pgrep "$dir" "$call" "$result"
  HEADED_ARM_OUTCOME_FILE="$dir/outcome" run_headed_arm "$dir" "$REPO" "$name" "doc30.md" "$dir/signal-never" "$PAST" >/dev/null 2>&1 || rc=$?
  outcome="$(cat "$dir/outcome" 2>/dev/null || true)"
  check "11271 $row: status, outcome word and pgrep calls" "$rc|$outcome|$(wc -l < "$dir/pgrep-calls" | tr -d ' ')" "$expected|$call"
  contains "11271 $row: log names the scan result" "$(cat "$dir/log")" "$log_text"
  check "11271 $row: konsole never invoked" "$([ ! -e "$dir/record" ] && echo yes)" "yes"
  if [ "$call" -eq 3 ]; then
    check "11271 $row: the name lock is gone" "$([ ! -e "$dir/locks/$name.lock" ] && echo yes)" "yes"
  fi
}
run_scan_case W1 1 fail '9|scan-indeterminate' 'INDETERMINATE: pgrep scan failed checking for'
run_scan_case W2 2 fail '9|scan-indeterminate' 'INDETERMINATE: pgrep scan failed checking for'
run_scan_case W2c 2 match '0|already-running' 'a session named scan-W2c is already running'
run_scan_case W3 3 fail '9|scan-indeterminate' 'INDETERMINATE: pgrep scan failed re-checking for'
run_scan_case W3c 3 match '0|already-running' 'a session named scan-W3c appeared after this arm claimed the lock'

d30w4="$tmp/W4"
mk_stub "$d30w4" 1 alive scan-W4
cat > "$d30w4/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
if [ -e "$(dirname "$0")/confirmable" ]; then exit 2; fi
exit 1
PGREP_EOF
chmod 755 "$d30w4/pgrep"
rc30w4=0
HEADED_ARM_OUTCOME_FILE="$d30w4/outcome" run_headed_arm "$d30w4" "$REPO" scan-W4 "doc30.md" "$d30w4/signal-never" "$PAST" > "$d30w4/out" 2>&1 || rc30w4=$?
check "11271 W4: exit 9 with no outcome word" "$rc30w4|$(cat "$d30w4/outcome" 2>/dev/null || true)" "9|"
contains "11271 W4: stderr names the post-launch scan" "$(cat "$d30w4/out")" "pgrep scan failed confirming the post-launch session"
contains "11271 W4: log names the post-launch scan" "$(cat "$d30w4/log")" "INDETERMINATE: pgrep scan failed confirming scan-W4 after launch"
check "11271 W4: konsole invoked" "$([ -s "$d30w4/record" ] && echo yes)" "yes"

mk_positional_pgrep() {
  local dir="$1"; shift
  mkdir -p "$dir/proc/9001"
  echo claude > "$dir/proc/9001/comm"
  printf '%s\0' "$@" > "$dir/proc/9001/cmdline"
  cat > "$dir/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
if [ -e "$(dirname "$0")/confirmable" ]; then echo 9001; exit 0; fi
exit 1
PGREP_EOF
  chmod 755 "$dir/pgrep"
}
mk_alive_konsole() {
  cat > "$1/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
: > "$(dirname "$0")/confirmable"
sleep 5
KONSOLE_EOF
  chmod 755 "$1/konsole"
}

d31="$tmp/c31"; mkdir -p "$d31"
mk_alive_konsole "$d31"
mk_positional_pgrep "$d31" claude --model claude-fable-5-1 -n HIMMEL-someone-else \
  "load ... -n HIMMEL-promptonly ... and continue"
rc31=0
KONSOLE_CMD="$d31/konsole" PGREP_CMD="$d31/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d31/locks" HEADED_ARM_PROC="$d31/proc" \
  bash "$SCRIPT" "HIMMEL-promptonly" "doc31.md" "$d31/signal-never" "$PAST" "$d31/log" >/dev/null 2>&1 || rc31=$?
check "name only inside a PROMPT element: exit 7, never confirmed" "$rc31" "7"
log31="$(cat "$d31/log" 2>/dev/null || true)"
contains "name only inside a PROMPT element: log says UNCONFIRMED" "$log31" "UNCONFIRMED"

d32="$tmp/c32"; mkdir -p "$d32"
mk_alive_konsole "$d32"
mk_positional_pgrep "$d32" claude --model claude-fable-5-1 -n HIMMEL-genuine \
  "load doc32.md and continue"
rc32=0
KONSOLE_CMD="$d32/konsole" PGREP_CMD="$d32/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d32/locks" HEADED_ARM_PROC="$d32/proc" \
  bash "$SCRIPT" "HIMMEL-genuine" "doc32.md" "$d32/signal-never" "$PAST" "$d32/log" >/dev/null 2>&1 || rc32=$?
check "genuine positional -n match: exit 0, confirmed" "$rc32" "0"

d33="$tmp/c33"; mkdir -p "$d33"
mk_alive_konsole "$d33"
mk_positional_pgrep "$d33" claude --model claude-fable-5-1 -n PROJ-2545-x \
  "load other.md and continue"
rc33=0
KONSOLE_CMD="$d33/konsole" PGREP_CMD="$d33/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d33/locks" HEADED_ARM_PROC="$d33/proc" \
  bash "$SCRIPT" "PROJ-2545" "doc33.md" "$d33/signal-never" "$PAST" "$d33/log" >/dev/null 2>&1 || rc33=$?
check "name-prefix near-miss: exit 7, never confirmed" "$rc33" "7"
log33="$(cat "$d33/log" 2>/dev/null || true)"
contains "name-prefix near-miss: log says UNCONFIRMED" "$log33" "UNCONFIRMED"

d34="$tmp/c34"; mkdir -p "$d34/callerhome"
mk_stub "$d34" 1 alive "HIMMEL-relpath"
rc34=0
( cd "$d34/callerhome" && \
  KONSOLE_CMD="$d34/konsole" PGREP_CMD="$d34/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d34/proc" \
    HEADED_ARM_LOCK_DIR="rel-locks" \
    bash "$SCRIPT" "HIMMEL-relpath" "doc34.md" "signal-never" "$PAST" "rel.log" >/dev/null 2>&1 ) || rc34=$?
check "relative log/lock root: exit 0 (happy path unaffected)" "$rc34" "0"
rellog34="$(cat "$d34/callerhome/rel.log" 2>/dev/null || true)"
contains "relative log path: post-cd status line lands in the CALLER's log" "$rellog34" "konsole launched"
if [ -d "$d34/callerhome/rel-locks/HIMMEL-relpath.lock" ]; then
  echo "FAIL - relative lock root: lock left behind under the caller's cwd (cleanup targeted the wrong, post-cd-relative path)"
  fails=$((fails+1))
else
  echo "ok - relative lock root: lock actually removed from where it was created"
fi

d35="$tmp/c35"; mkdir -p "$d35"
mkdir -p "$d35/proc/9001"
echo claude > "$d35/proc/9001/comm"
printf 'claude\0--model\0claude-fable-5-1\0-n\0HIMMEL-endname\0' > "$d35/proc/9001/cmdline"
cat > "$d35/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
sleep 5
KONSOLE_EOF
chmod 755 "$d35/konsole"
cat > "$d35/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
pattern="$2"
candidate="claude --model x -n HIMMEL-endname"
if grep -Eq -- "$pattern" <<< "$candidate"; then echo 9001; exit 0; fi
exit 1
PGREP_EOF
chmod 755 "$d35/pgrep"
rc35=0
KONSOLE_CMD="$d35/konsole" PGREP_CMD="$d35/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d35/locks" HEADED_ARM_PROC="$d35/proc" \
  bash "$SCRIPT" "HIMMEL-endname" "doc35.md" "$d35/signal-never" "$PAST" "$d35/log" >/dev/null 2>&1 || rc35=$?
check "candidate argv ends at the name: exit 0 (a genuine dedup)" "$rc35" "0"
if [ -s "$d35/record" ]; then
  echo "FAIL - candidate argv ends at the name: konsole must NOT be invoked (would be a duplicate)"
  fails=$((fails+1))
else
  echo "ok - candidate argv ends at the name: konsole not invoked (correctly deduped)"
fi
log35="$(cat "$d35/log" 2>/dev/null || true)"
contains "candidate argv ends at the name: log names it already running" "$log35" "already running"

d36="$tmp/c36"; mk_stub "$d36" 1 alive "HIMMEL-launcher"
rc36=0
KONSOLE_CMD="$d36/konsole" PGREP_CMD="$d36/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36/proc" \
  HEADED_ARM_LOCK_DIR="$d36/locks" \
  bash "$SCRIPT" "HIMMEL-launcher" "doc36.md" "$d36/signal-never" "$PAST" "$d36/log" >/dev/null 2>&1 || rc36=$?
wait_record "$d36" || true
rec36="$(cat "$d36/record" 2>/dev/null || true)"
check "HEADED_ARM_LAUNCHER unset: exit 0" "$rc36" "0"
contains "HEADED_ARM_LAUNCHER unset: still execs claude directly" "$rec36" "claude --model"
not_contains "HEADED_ARM_LAUNCHER unset: no script(1) tty wrapper" "$rec36" "script -q -a -f"

d36c="$tmp/c36c"; mk_stub "$d36c" 1 alive "HIMMEL-launcher3"
rc36c=0
KONSOLE_CMD="$d36c/konsole" PGREP_CMD="$d36c/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36c/proc" \
  HEADED_ARM_LOCK_DIR="$d36c/locks" \
  HEADED_ARM_LAUNCHER_ENV="CLAUDEX_LANE_OK=1 CLAUDE_CODE_EFFORT_LEVEL=medium" \
  bash "$SCRIPT" "HIMMEL-launcher3" "doc36c.md" "$d36c/signal-never" "$PAST" "$d36c/log" >/dev/null 2>&1 || rc36c=$?
wait_record "$d36c" || true
rec36c="$(cat "$d36c/record" 2>/dev/null || true)"
check "HEADED_ARM_LAUNCHER_ENV without RECORDER: exit 0" "$rc36c" "0"
not_contains "HEADED_ARM_LAUNCHER_ENV without RECORDER: no script(1) tty wrapper" "$rec36c" "script -q -a -f"
contains "HEADED_ARM_LAUNCHER_ENV without RECORDER: env tokens still reach the konsole argv" "$rec36c" "CLAUDEX_LANE_OK=1 CLAUDE_CODE_EFFORT_LEVEL=medium"

d36d="$tmp/c36d"; mk_stub "$d36d" 1 alive "HIMMEL-launcher4"
cat > "$d36d/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
printf '%s' "${HEADED_ARM_LAUNCHER_ENV-UNSET}" > "$(dirname "$0")/launcher-env"
: > "$(dirname "$0")/confirmable"
sleep 5
KONSOLE_EOF
chmod 755 "$d36d/konsole"
rc36d=0
KONSOLE_CMD="$d36d/konsole" PGREP_CMD="$d36d/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36d/proc" \
  HEADED_ARM_LOCK_DIR="$d36d/locks" \
  HEADED_ARM_LAUNCHER_ENV="WORKER_SESSION_PROFILE_SETTINGS=/parent/settings.json" \
  bash "$SCRIPT" "HIMMEL-launcher4" "doc36d.md" "$d36d/signal-never" "$PAST" "$d36d/log" >/dev/null 2>&1 || rc36d=$?
wait_record "$d36d" || true
check "36d LAUNCHER_ENV: exit 0" "$rc36d" "0"
contains "36d LAUNCHER_ENV: the tokens still reach the konsole argv" "$(cat "$d36d/record" 2>/dev/null || true)" "WORKER_SESSION_PROFILE_SETTINGS=/parent/settings.json"
check "36d LAUNCHER_ENV: konsole (and so the worker) does not inherit HEADED_ARM_LAUNCHER_ENV" "$(cat "$d36d/launcher-env" 2>/dev/null || echo MISSING)" "UNSET"

d36d3="$tmp/c36d3"; mk_stub "$d36d3" 1 alive "HIMMEL-flags36d3"
cat > "$d36d3/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/record"
printf '%s|%s|%s' "${HEADED_ARM_HEADLESS-UNSET}" "${HEADED_ARM_LAUNCH_RECORD-UNSET}" "${HEADED_ARM_WAKER-UNSET}" > "$(dirname "$0")/flags-env"
: > "$(dirname "$0")/confirmable"
sleep 5
KONSOLE_EOF
chmod 755 "$d36d3/konsole"
rc36d3=0
HEADED_ARM_HEADLESS=0 HEADED_ARM_LAUNCH_RECORD="$d36d3/launch-record" HEADED_ARM_WAKER="$d36d3/no-such-waker.sh" \
  KONSOLE_CMD="$d36d3/konsole" PGREP_CMD="$d36d3/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36d3/proc" \
  HEADED_ARM_LOCK_DIR="$d36d3/locks" \
  bash "$SCRIPT" "HIMMEL-flags36d3" "doc36d3.md" "$d36d3/signal-never" "$PAST" "$d36d3/log" >/dev/null 2>&1 || rc36d3=$?
wait_record "$d36d3" || true
check "36d3 flags: exit 0" "$rc36d3" "0"
check "36d3 flags: the session sees none of HEADED_ARM_HEADLESS, _LAUNCH_RECORD, _WAKER" "$(cat "$d36d3/flags-env" 2>/dev/null || echo MISSING)" "UNSET|UNSET|UNSET"

if command -v setsid >/dev/null 2>&1; then
  for binding in paired stale; do
    compact_fixture="$tmp/compact-$binding"
    compact_name="PROJ-9999-compact-$binding"
    mk_stub "$compact_fixture" 1 alive "$compact_name"
    mkdir -m 700 "$compact_fixture/request"
    mkdir "$compact_fixture/waker"
    compact_doc="$compact_fixture/$compact_name.md"
    touch "$compact_doc"
    cat > "$compact_fixture/waker/stub" <<'WAKER_EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" "config=${CLAUDE_CONFIG_DIR:-}" > "$(dirname "$0")/record"
WAKER_EOF
    compact_rc=0
    KONSOLE_CMD="$compact_fixture/konsole" PGREP_CMD="$compact_fixture/pgrep" \
      HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$compact_fixture/proc" HEADED_ARM_LOCK_DIR="$compact_fixture/locks" \
      HEADED_ARM_WAKER="$compact_fixture/waker/stub" HEADED_ARM_COMPACT_DIR="$compact_fixture/request" \
      HEADED_ARM_LAUNCHER_ENV_LINES="CLAUDE_CONFIG_DIR=$compact_fixture/claude-config" \
      HEADED_ARM_TEST_BINDING="$binding" bash -c '
        HEADED_ARM_CONTEXT_PID=1
        if [ "$HEADED_ARM_TEST_BINDING" = paired ]; then HEADED_ARM_CONTEXT_PID=$$; fi
        export HEADED_ARM_CONTEXT_PID HEADED_ARM_CONTEXT_PROFILE=worker-impl
        exec bash "$@"
      ' bash "$SCRIPT" "$compact_name" "$compact_doc" "$compact_fixture/signal-never" "$PAST" "$compact_fixture/log" >/dev/null 2>&1 || compact_rc=$?
    wait_record "$compact_fixture/waker" || true
    check "checkpoint $binding: launcher exits 0" "$compact_rc" "0"
    compact_argv="$(cat "$compact_fixture/waker/record")"
    compact_pid="$(sed -n '8p' <<< "$compact_argv")"
    check "checkpoint $binding: waker PID is numeric" "$(if [[ $compact_pid =~ ^[1-9][0-9]*$ ]]; then printf valid; fi)" "valid"
    check "checkpoint $binding: regular terminal arguments" "$(sed -n '1,8p' <<< "$compact_argv")" \
      "$(printf '%s\n' --name "$compact_name" --service "org.kde.konsole-$compact_pid" --session /Sessions/1 --pid "$compact_pid")"
    if [ "$binding" = paired ]; then
      contains "checkpoint paired: sends private directory to waker" "$compact_argv" $'--compact-dir\n'"$compact_fixture/request"
      contains "checkpoint paired: sends doc to waker" "$compact_argv" $'--compact-doc\n'"$compact_doc"
      contains "checkpoint paired: sends worktree to waker" "$compact_argv" $'--compact-worktree\n'"$REPO"
      contains "checkpoint paired: waker uses worker transcript root" "$compact_argv" "config=$compact_fixture/claude-config"
    else
      not_contains "checkpoint stale: no compact binding to waker" "$compact_argv" "--compact-dir"
    fi
  done
fi

d36b="$tmp/c36b"; mk_stub "$d36b" 1 alive "HIMMEL-launcher2"
rc36b=0
KONSOLE_CMD="$d36b/konsole" PGREP_CMD="$d36b/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36b/proc" \
  HEADED_ARM_LOCK_DIR="$d36b/locks" \
  HEADED_ARM_LAUNCHER="/some/repo/scripts/claude-openrouter" \
  HEADED_ARM_LAUNCHER_ENV="CLAUDEX_LANE_OK=1 CLAUDE_CODE_EFFORT_LEVEL=medium" \
  HEADED_ARM_RECORDER=1 HEADED_ARM_UNAME=Linux \
  bash "$SCRIPT" "HIMMEL-launcher2" "doc36b.md" "$d36b/signal-never" "$PAST" "$d36b/log" "gpt-6-astra" >/dev/null 2>&1 || rc36b=$?
wait_record "$d36b" || true
rec36b="$(cat "$d36b/record" 2>/dev/null || true)"
check "HEADED_ARM_LAUNCHER=claude-openrouter + RECORDER=1: exit 0" "$rc36b" "0"
contains "resolved launcher: extra env tokens reach the konsole argv" "$rec36b" "CLAUDEX_LANE_OK=1 CLAUDE_CODE_EFFORT_LEVEL=medium"
contains "resolved launcher: wrapped in script(1) with the SAME log path, appending (-a)" "$rec36b" "script -q -a -f $d36b/log -c"
contains "resolved launcher: the launcher path reaches the recorded argv" "$rec36b" "/some/repo/scripts/claude-openrouter"
not_contains "resolved launcher: not force-wrapped in bash (execs via its own shebang)" "$rec36b" "bash /some/repo/scripts/claude-openrouter"
contains "resolved launcher: still carries --model gpt-6-astra, bare" "$rec36b" "--model gpt-6-astra --autocompact"
contains "resolved launcher: still carries -n NAME" "$rec36b" "-n HIMMEL-launcher2"
contains "resolved launcher (recorder branch): clears CLAUDE_JOB_DIR" "$rec36b" "-u CLAUDE_JOB_DIR"
contains "resolved launcher (recorder branch): clears an inherited NO_COLOR" "$rec36b" "-u NO_COLOR"
contains "resolved launcher (recorder branch): clears CLAUDE_CODE_MESSAGING_SOCKET" "$rec36b" "-u CLAUDE_CODE_MESSAGING_SOCKET"
contains "resolved launcher (recorder branch): clears CLAUDE_CODE_MESSAGING_TOKEN" "$rec36b" "-u CLAUDE_CODE_MESSAGING_TOKEN"
contains "resolved launcher: SHELL forced to bash ahead of script(1), independent of the launching shell" "$rec36b" "SHELL=/"

mk_lines_stub() {
  mk_stub "$1" 1 alive "$2"
  cat > "$1/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
printf '%q\n' "$@" >> "$(dirname "$0")/record"
: > "$(dirname "$0")/confirmable"
sleep 5
KONSOLE_EOF
  chmod 755 "$1/konsole"
}
LINE36='HIMMEL_HOLD_DOC=/x/a b/PROJ-1-N1-x.md'
d36f="$tmp/c36f"; mk_lines_stub "$d36f" "HIMMEL-lines36f"
KONSOLE_CMD="$d36f/konsole" PGREP_CMD="$d36f/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36f/proc" HEADED_ARM_LOCK_DIR="$d36f/locks" \
  bash "$SCRIPT" "HIMMEL-lines36f" "doc36f.md" "$d36f/signal-never" "$PAST" "$d36f/log" >/dev/null 2>&1
wait_record "$d36f" || true
mv "$d36f/record" "$d36f/record.unset"; rm -f "$d36f/confirmable"; rm -rf "$d36f/locks"
HEADED_ARM_LAUNCHER_ENV_LINES='' KONSOLE_CMD="$d36f/konsole" PGREP_CMD="$d36f/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36f/proc" HEADED_ARM_LOCK_DIR="$d36f/locks" \
  bash "$SCRIPT" "HIMMEL-lines36f" "doc36f.md" "$d36f/signal-never" "$PAST" "$d36f/log" >/dev/null 2>&1
wait_record "$d36f" || true
if [ "$(sed 's/session\.[A-Za-z0-9]*/session.X/' "$d36f/record.unset")" = "$(sed 's/session\.[A-Za-z0-9]*/session.X/' "$d36f/record")" ] && [ -s "$d36f/record" ]; then echo "ok - 36f LINES unset vs '': terminal argv byte-identical"
else echo "FAIL - 36f LINES unset vs '': terminal argv differs"; fails=$((fails+1)); fi
not_contains "36f LINES '': no empty argv element" "$(grep -Fx "''" "$d36f/record" 2>/dev/null || true)" "''"
check "36f LINES '': argv element count includes launch-context scrub and the subagent caps" "$(wc -l < "$d36f/record" | tr -d ' ')" "51"

d36e="$tmp/c36e"; mk_lines_stub "$d36e" "HIMMEL-lines36e"
rc36e=0
HEADED_ARM_LAUNCHER_ENV_LINES="$LINE36" KONSOLE_CMD="$d36e/konsole" PGREP_CMD="$d36e/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36e/proc" HEADED_ARM_LOCK_DIR="$d36e/locks" \
  bash "$SCRIPT" "HIMMEL-lines36e" "doc36e.md" "$d36e/signal-never" "$PAST" "$d36e/log" >/dev/null 2>&1 || rc36e=$?
wait_record "$d36e" || true
check "36e LINES with a space: exit 0" "$rc36e" "0"
check "36e LINES with a space: ONE argv element" "$(grep -Fxc 'HIMMEL_HOLD_DOC=/x/a\ b/PROJ-1-N1-x.md' "$d36e/record" 2>/dev/null || true)" "1"

d36e2="$tmp/c36e2"; mk_lines_stub "$d36e2" "HIMMEL-lines36e2"
rc36e2=0
HEADED_ARM_LAUNCHER_ENV_LINES="$LINE36" HEADED_ARM_RECORDER=1 HEADED_ARM_UNAME=Linux KONSOLE_CMD="$d36e2/konsole" PGREP_CMD="$d36e2/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36e2/proc" HEADED_ARM_LOCK_DIR="$d36e2/locks" \
  bash "$SCRIPT" "HIMMEL-lines36e2" "doc36e2.md" "$d36e2/signal-never" "$PAST" "$d36e2/log" >/dev/null 2>&1 || rc36e2=$?
wait_record "$d36e2" || true
check "36e2 LINES with a space, RECORDER: exit 0" "$rc36e2" "0"
check "36e2 LINES with a space, RECORDER: ONE argv element" "$(grep -Fxc 'HIMMEL_HOLD_DOC=/x/a\ b/PROJ-1-N1-x.md' "$d36e2/record" 2>/dev/null || true)" "1"

d36g="$tmp/c36g"; mk_lines_stub "$d36g" "HIMMEL-lines36g"
rc36g=0
err36g=$(HEADED_ARM_LAUNCHER_ENV_LINES=$'1BAD=x' KONSOLE_CMD="$d36g/konsole" PGREP_CMD="$d36g/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36g/proc" HEADED_ARM_LOCK_DIR="$d36g/locks" \
  bash "$SCRIPT" "HIMMEL-lines36g" "doc36g.md" "$d36g/signal-never" "$PAST" "$d36g/log" 2>&1 >/dev/null) || rc36g=$?
sleep 0.3
check "36g LINES bad name: exit 2" "$rc36g" "2"
contains "36g LINES bad name: names the shape" "$err36g" "is not NAME=VALUE"
if [ -e "$d36g/record" ]; then echo "FAIL - 36g LINES bad name: konsole must not be invoked"; fails=$((fails+1)); else echo "ok - 36g LINES bad name: konsole never invoked"; fi

d36h="$tmp/c36h"; mk_lines_stub "$d36h" "HIMMEL-lines36h"
rc36h=0
HEADED_ARM_LAUNCHER_ENV_LINES=$'HIMMEL_CONSOLE_RELAY=1\nHIMMEL_X=a b' KONSOLE_CMD="$d36h/konsole" PGREP_CMD="$d36h/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36h/proc" HEADED_ARM_LOCK_DIR="$d36h/locks" \
  bash "$SCRIPT" --role chief "HIMMEL-lines36h" "doc36h.md" "$d36h/signal-never" "$PAST" "$d36h/log" >/dev/null 2>&1 || rc36h=$?
wait_record "$d36h" || true
check "36h chief LINES: exit 0" "$rc36h" "0"
check "36h chief LINES: the other line survives as one element" "$(grep -Fxc 'HIMMEL_X=a\ b' "$d36h/record" 2>/dev/null || true)" "1"
check "36h chief LINES: HIMMEL_CONSOLE_RELAY=1 line dropped" "$(grep -Fxc 'HIMMEL_CONSOLE_RELAY=1' "$d36h/record" 2>/dev/null || true)" "0"

d36i="$tmp/c36i"; mk_lines_stub "$d36i" "HIMMEL-lines36i"
out36i=$(HEADED_ARM_LAUNCHER_ENV_LINES="$LINE36" KONSOLE_CMD="$d36i/konsole" PGREP_CMD="$d36i/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36i/proc" HEADED_ARM_LOCK_DIR="$d36i/locks" \
  bash "$SCRIPT" --dry-run "HIMMEL-lines36i" "doc36i.md" "$d36i/signal-never" "$PAST" "$d36i/log" 2>&1) || true
contains "36i dry-run prints the line" "$out36i" "launcher-env-line: $LINE36"

d36j="$tmp/c36j"; mkdir -p "$d36j"
printf '{}\n' > "$d36j/settings.json"
printf '#!/usr/bin/env bash\nexit 1\n' > "$d36j/pgrep"
cat > "$d36j/cli" <<CLI_EOF
#!/usr/bin/env bash
d="$d36j"
case "\$1" in
  --version) echo "2.1.296 (Claude Code)" ;;
  agents) if [ -e "\$d/launched" ]; then echo '[{"name":"HIMMEL-lines36j","pid":4242}]'; else echo '[]'; fi ;;
  --bg) printenv HIMMEL_HOLD_DOC > "\$d/envfile"; : > "\$d/launched" ;;
esac
exit 0
CLI_EOF
chmod 755 "$d36j/pgrep" "$d36j/cli"
rc36j=0
HEADED_ARM_LAUNCHER_ENV_LINES="$LINE36" HEADED_ARM_HEADLESS=1 WORKER_SESSION_PROFILE_SETTINGS="$d36j/settings.json" \
  HEADED_ARM_CLAUDE_CLI="$d36j/cli" HEADED_ARM_LAUNCHER="$d36j/cli" PGREP_CMD="$d36j/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36j/proc" HEADED_ARM_LOCK_DIR="$d36j/locks" \
  bash "$SCRIPT" "HIMMEL-lines36j" "doc36j.md" "$d36j/signal-never" "$PAST" "$d36j/log" >/dev/null 2>&1 || rc36j=$?
check "36j headless LINES: exit 0" "$rc36j" "0"
check "36j headless LINES: launch env holds the spaced value" "$(cat "$d36j/envfile" 2>/dev/null || echo MISSING)" "/x/a b/PROJ-1-N1-x.md"
check "36j headless LINES: settings env block holds the spaced value" "$(jq -r '.env.HIMMEL_HOLD_DOC' "$d36j/settings.json" 2>/dev/null || echo MISSING)" "/x/a b/PROJ-1-N1-x.md"

d36k="$tmp/c36k"; mkdir -p "$d36k"
printf '{}\n' > "$d36k/settings.json"
printf '#!/usr/bin/env bash\nexit 1\n' > "$d36k/pgrep"
cat > "$d36k/cli" <<CLI_EOF
#!/usr/bin/env bash
d="$d36k"
case "\$1" in
  --version) echo "2.1.296 (Claude Code)" ;;
  agents) if [ -e "\$d/launched" ]; then echo '[{"name":"HIMMEL-lines36k","pid":4242}]'; else echo '[]'; fi ;;
  --bg) env | grep -E '^(HIMMEL_API_LANE|HIMMEL_API_ACCOUNT|WORKER_SESSION_API_LANE|WORKER_SESSION_API_ACCOUNT)=' | sort > "\$d/envfile"; : > "\$d/launched" ;;
esac
exit 0
CLI_EOF
chmod 755 "$d36k/pgrep" "$d36k/cli"
run36k() {
  rm -f "$d36k/launched" "$d36k/envfile"
  env "$@" HEADED_ARM_HEADLESS=1 WORKER_SESSION_PROFILE_SETTINGS="$d36k/settings.json" \
    HEADED_ARM_CLAUDE_CLI="$d36k/cli" HEADED_ARM_LAUNCHER="$d36k/cli" PGREP_CMD="$d36k/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d36k/proc" HEADED_ARM_LOCK_DIR="$d36k/locks" \
    bash "$SCRIPT" "HIMMEL-lines36k" "doc36k.md" "$d36k/signal-never" "$PAST" "$d36k/log" >/dev/null 2>&1 || true
  cat "$d36k/envfile" 2>/dev/null || echo MISSING
}
LANE36K=(HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A WORKER_SESSION_API_LANE=on WORKER_SESSION_API_ACCOUNT=A)
check "36k a launch from inside a worker drops all four API-lane names" "$(run36k HIMMEL_CONSOLE_LEG=1 "${LANE36K[@]}")" ""
check "36k control: a chief launch (no HIMMEL_CONSOLE_LEG) is unchanged" "$(run36k -u HIMMEL_CONSOLE_LEG "${LANE36K[@]}" | tr '\n' ' ')" "HIMMEL_API_ACCOUNT=A HIMMEL_API_LANE=on WORKER_SESSION_API_ACCOUNT=A WORKER_SESSION_API_LANE=on "
check "36k control: a launcher-env line still carries the lane from a worker-side wrapper" \
  "$(run36k HIMMEL_CONSOLE_LEG=1 HEADED_ARM_LAUNCHER_ENV_LINES=HIMMEL_API_LANE=on)" "HIMMEL_API_LANE=on"

bypass36m() {
  printf '{}\n' > "$d36k/settings.json"
  run36k "$@" >/dev/null
  jq -r '.env.HIMMEL_HOOK_INTEGRITY_BYPASS_OK' "$d36k/settings.json" 2>/dev/null || echo MISSING
}
check "36m a launch from a maintainer session does not hand the bypass on" "$(bypass36m HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 HIMMEL_MAINTAINER_ACTION=hook-edit)" ""
check "36m control: the operator's bypass shell (no maintainer marker) hands it on" "$(bypass36m -u HIMMEL_MAINTAINER_ACTION HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1)" "1"

mutant36dir="$tmp/mutant-headed-arm-recorder"
mkdir -p "$mutant36dir/scripts/handover" "$mutant36dir/scripts/lib"
mutant36="$mutant36dir/scripts/handover/headed-arm.sh"
# shellcheck disable=SC2016 # single-quoted sed script; $RECORDER must stay literal
sed 's/if \[ "\$RECORDER" = "1" \]; then/if true; then/' "$SCRIPT" > "$mutant36"
cp "$HERE/../lib/chief-context.sh" "$mutant36dir/scripts/lib/chief-context.sh"
cp "$HERE/../lib/go-gate.sh" "$mutant36dir/scripts/lib/go-gate.sh"
cp "$HERE/../lib/prim.sh" "$mutant36dir/scripts/lib/prim.sh"
cp "$HERE/../lib/claude-version.sh" "$mutant36dir/scripts/lib/claude-version.sh"
cp "$HERE/argv-has-n-name.sh" "$mutant36dir/scripts/handover/argv-has-n-name.sh"
fixture_profiles "$mutant36dir/scripts"
chmod 755 "$mutant36"
d37="$tmp/c37"; mk_stub "$d37" 1 alive "HIMMEL-red36"
mrc36=0
KONSOLE_CMD="$d37/konsole" PGREP_CMD="$d37/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d37/proc" \
  HEADED_ARM_LOCK_DIR="$d37/locks" HEADED_ARM_UNAME=Linux \
  bash "$mutant36" "HIMMEL-red36" "doc37.md" "$d37/signal-never" "$PAST" "$d37/log" >/dev/null 2>&1 || mrc36=$?
wait_record "$d37" || true
mrec36="$(cat "$d37/record" 2>/dev/null || true)"
if [ "$mrc36" -eq 0 ] && grepq "$mrec36" -F -e "script -q -a -f"; then
  echo "ok - RED control: mutant forcing the RECORDER branch wraps the default launcher too, proving case 36's assertion is not vacuous"
else
  echo "FAIL - RED control: mutant (RECORDER branch forced) did not wrap the default launcher (rc=$mrc36, out=[$mrec36]) -- case 36's assertion would not catch a real regression"
  fails=$((fails+1))
fi

d38a="$tmp/c38a"; mk_stub "$d38a" 1 alive "HIMMEL-role38a"
rc38a=0
KONSOLE_CMD="$d38a/konsole" PGREP_CMD="$d38a/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d38a/locks" HEADED_ARM_PROC="$d38a/proc" \
  bash "$SCRIPT" --role chief "HIMMEL-role38a" "doc38a.md" "$d38a/signal-never" "$PAST" "$d38a/log" >/dev/null 2>&1 || rc38a=$?
wait_record "$d38a" || true
rec38a="$(cat "$d38a/record" 2>/dev/null || true)"
log38a="$(cat "$d38a/log" 2>/dev/null || true)"
check "38a --role chief: exit 0" "$rc38a" "0"
contains "38a --role chief: armed log line stamps role=chief" "$log38a" "role=chief"
contains "38a --role chief: konsole record clears HIMMEL_CONSOLE_RELAY" "$rec38a" "-u HIMMEL_CONSOLE_RELAY"

d38b="$tmp/c38b"; mk_stub "$d38b" 1 alive "HIMMEL-role38b"
rc38b=0
HIMMEL_CONSOLE_RELAY=1 \
  KONSOLE_CMD="$d38b/konsole" PGREP_CMD="$d38b/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d38b/locks" HEADED_ARM_PROC="$d38b/proc" \
  bash "$SCRIPT" --role chief "HIMMEL-role38b" "doc38b.md" "$d38b/signal-never" "$PAST" "$d38b/log" >/dev/null 2>&1 || rc38b=$?
wait_record "$d38b" || true
rec38b="$(cat "$d38b/record" 2>/dev/null || true)"
check "38b --role chief with inherited HIMMEL_CONSOLE_RELAY=1: exit 0" "$rc38b" "0"
contains "38b --role chief with inherited HIMMEL_CONSOLE_RELAY=1: still cleared in the child argv" "$rec38b" "-u HIMMEL_CONSOLE_RELAY"

outc38c=$(bash "$SCRIPT" --role relay "HIMMEL-role38c" "doc38c.md" "$tmp/signal-never-38c" "$PAST" "$tmp/log38c" 2>&1)
rc38c=$?
check "38c --role relay: exit 2" "$rc38c" "2"
contains "38c --role relay: error names 'console' as the only valid role" "$outc38c" "--role must be chief, got: relay"
not_contains "38c --role relay: usage does not advertise relay as a valid role" "$outc38c" "relay|chief"

outd38d=$(bash "$SCRIPT" --role bogus "HIMMEL-role38d" "doc38d.md" "$tmp/signal-never-38d" "$PAST" "$tmp/log38d" 2>&1)
rc38d=$?
check "38d --role bogus: exit 2" "$rc38d" "2"
contains "38d --role bogus: usage text" "$outd38d" "usage: headed-arm.sh"
contains "38d --role bogus: error names 'console' as the valid role" "$outd38d" "--role must be chief, got: bogus"
not_contains "38d --role bogus: error does not advertise relay as valid" "$outd38d" "relay or chief"

d38c2="$tmp/c38c2"; mk_stub "$d38c2" 1 alive "HIMMEL-role38c2"
outc38c2=$(HEADED_ARM_HEADLESS=0 KONSOLE_CMD="$d38c2/konsole" PGREP_CMD="$d38c2/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d38c2/locks" HEADED_ARM_PROC="$d38c2/proc" \
  bash "$SCRIPT" --role console "HIMMEL-role38c2" "doc38c2.md" "$d38c2/signal-never" "$PAST" "$d38c2/log" 2>&1)
rc38c2=$?
check "38c2 --role console: exit 2" "$rc38c2" "2"
contains "38c2 --role console: error names chief as the only valid role" "$outc38c2" "--role must be chief, got: console"
not_contains "38c2 --role console: not forwarded as a chief arm" "$outc38c2" "armed"
check "38c2 --role console: no log written" "$([ -e "$d38c2/log" ] && echo yes || echo no)" "no"
check "38c2 --role console: stub konsole never launched" "$([ -e "$d38c2/record" ] && echo yes || echo no)" "no"

oute38e=$(bash "$SCRIPT" --role 2>&1)
rc38e=$?
check "38e --role with no value: exit 2" "$rc38e" "2"
contains "38e --role with no value: usage text" "$oute38e" "usage: headed-arm.sh"

d38f="$tmp/c38f"; mk_stub "$d38f" 1 alive "HIMMEL-role38f"
rc38f=0
run_headed_arm "$d38f" "$REPO" "HIMMEL-role38f" "doc38f.md" "$d38f/signal-never" "$PAST" >/dev/null 2>&1 || rc38f=$?
wait_record "$d38f" || true
rec38f="$(cat "$d38f/record" 2>/dev/null || true)"
log38f="$(cat "$d38f/log" 2>/dev/null || true)"
check "38f no --role: exit 0" "$rc38f" "0"
contains "38f no --role: armed log line stamps role=unsplit" "$log38f" "role=unsplit"
not_contains "38f no --role: konsole record carries no HIMMEL_CONSOLE_RELAY clear" "$rec38f" "HIMMEL_CONSOLE_RELAY"
not_contains "38f no --role: konsole record exports no HIMMEL_CONSOLE_DOC" "$rec38f" "HIMMEL_CONSOLE_DOC"
not_contains "38f no --role: konsole record exports no HIMMEL_CONSOLE=1 chief marker" "$rec38f" "HIMMEL_CONSOLE=1"

d38g="$tmp/c38g"; mk_stub "$d38g" 1 alive "HIMMEL-role38g"
rc38g=0
KONSOLE_CMD="$d38g/konsole" PGREP_CMD="$d38g/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d38g/locks" HEADED_ARM_PROC="$d38g/proc" \
  bash "$SCRIPT" --role chief "HIMMEL-role38g" "doc38g.md" "$d38g/chain/sig-HIMMEL-role38g" "$PAST" "$d38g/log" >/dev/null 2>&1 || rc38g=$?
wait_record "$d38g" || true
rec38g="$(cat "$d38g/record" 2>/dev/null || true)"
check "38g --role chief: exit 0" "$rc38g" "0"
contains "38g --role chief: a repo-relative DOC is exported ABSOLUTE (against REPO, where the session runs)" "$rec38g" "HIMMEL_CONSOLE_DOC=$REPO/doc38g.md"
contains "38g --role chief: konsole record exports HIMMEL_CONSOLE_WORKDIR=dirname(signal)" "$rec38g" "HIMMEL_CONSOLE_WORKDIR=$d38g/chain"
contains "38g --role chief: konsole record exports the HIMMEL_CONSOLE=1 chief marker" "$rec38g" "HIMMEL_CONSOLE=1"
d38h="$tmp/c38h"; mk_stub "$d38h" 1 alive "HIMMEL-role38h"
rc38h=0
KONSOLE_CMD="$d38h/konsole" PGREP_CMD="$d38h/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d38h/locks" HEADED_ARM_PROC="$d38h/proc" \
  bash "$SCRIPT" --role chief "HIMMEL-role38h" "/abs/doc38h.md" "$d38h/chain/sig-HIMMEL-role38h" "$PAST" "$d38h/log" >/dev/null 2>&1 || rc38h=$?
wait_record "$d38h" || true
rec38h="$(cat "$d38h/record" 2>/dev/null || true)"
check "38h --role chief (absolute DOC): exit 0" "$rc38h" "0"
contains "38h --role chief: an absolute DOC is exported unchanged" "$rec38h" "HIMMEL_CONSOLE_DOC=/abs/doc38h.md"

d38i="$tmp/c38i"; mk_stub "$d38i" 1 alive "HIMMEL-role38i"
rc38i=0
KONSOLE_CMD="$d38i/konsole" PGREP_CMD="$d38i/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d38i/locks" HEADED_ARM_PROC="$d38i/proc" \
  HEADED_ARM_LAUNCHER_ENV="HIMMEL_CONSOLE_RELAY=1 CLAUDEX_LANE_OK=1 HIMMEL_CONSOLE_RELAY=2" \
  bash "$SCRIPT" --role chief "HIMMEL-role38i" "doc38i.md" "$d38i/signal-never" "$PAST" "$d38i/log" >/dev/null 2>&1 || rc38i=$?
wait_record "$d38i" || true
rec38i="$(cat "$d38i/record" 2>/dev/null || true)"
check "38i --role chief + LAUNCHER_ENV HIMMEL_CONSOLE_RELAY=1: exit 0" "$rc38i" "0"
contains "38i --role chief: the -u HIMMEL_CONSOLE_RELAY clear stays" "$rec38i" "-u HIMMEL_CONSOLE_RELAY"
not_contains "38i --role chief: no HIMMEL_CONSOLE_RELAY=<v> re-set after the clear (default branch)" "$rec38i" "HIMMEL_CONSOLE_RELAY="
contains "38i --role chief: the sibling LAUNCHER_ENV token still reaches the argv" "$rec38i" "CLAUDEX_LANE_OK=1"

d38j="$tmp/c38j"; mk_stub "$d38j" 1 alive "HIMMEL-role38j"
rc38j=0
KONSOLE_CMD="$d38j/konsole" PGREP_CMD="$d38j/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d38j/locks" HEADED_ARM_PROC="$d38j/proc" \
  HEADED_ARM_LAUNCHER_ENV="HIMMEL_CONSOLE_RELAY=1 CLAUDEX_LANE_OK=1" \
  HEADED_ARM_RECORDER=1 HEADED_ARM_UNAME=Linux \
  bash "$SCRIPT" --role chief "HIMMEL-role38j" "doc38j.md" "$d38j/signal-never" "$PAST" "$d38j/log" >/dev/null 2>&1 || rc38j=$?
wait_record "$d38j" || true
rec38j="$(cat "$d38j/record" 2>/dev/null || true)"
check "38j --role chief + LAUNCHER_ENV HIMMEL_CONSOLE_RELAY=1 + RECORDER=1: exit 0" "$rc38j" "0"
contains "38j RECORDER branch reached (script(1) wrapper present)" "$rec38j" "script -q -a -f"
contains "38j --role chief: the -u HIMMEL_CONSOLE_RELAY clear stays (recorder branch)" "$rec38j" "-u HIMMEL_CONSOLE_RELAY"
not_contains "38j --role chief: no HIMMEL_CONSOLE_RELAY=<v> re-set after the clear (recorder branch)" "$rec38j" "HIMMEL_CONSOLE_RELAY="
contains "38j --role chief: the sibling LAUNCHER_ENV token still reaches the argv (recorder branch)" "$rec38j" "CLAUDEX_LANE_OK=1"

d38k="$tmp/c38k"; mk_stub "$d38k" 1 alive "HIMMEL-role38k"
rc38k=0
KONSOLE_CMD="$d38k/konsole" PGREP_CMD="$d38k/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d38k/locks" HEADED_ARM_PROC="$d38k/proc" \
  HEADED_ARM_LAUNCHER_ENV="HIMMEL_CONSOLE_RELAY=1 CLAUDEX_LANE_OK=1" \
  bash "$SCRIPT" "HIMMEL-role38k" "doc38k.md" "$d38k/signal-never" "$PAST" "$d38k/log" >/dev/null 2>&1 || rc38k=$?
wait_record "$d38k" || true
rec38k="$(cat "$d38k/record" 2>/dev/null || true)"
check "38k no --role + LAUNCHER_ENV HIMMEL_CONSOLE_RELAY=1: exit 0" "$rc38k" "0"
contains "38k no --role: HIMMEL_CONSOLE_RELAY=1 in LAUNCHER_ENV is passed through unchanged" "$rec38k" "HIMMEL_CONSOLE_RELAY=1"

d38l="$tmp/c38l"; mk_stub "$d38l" 1 alive "HIMMEL-role38l"
rc38l=0
KONSOLE_CMD="$d38l/konsole" PGREP_CMD="$d38l/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d38l/locks" HEADED_ARM_PROC="$d38l/proc" \
  HEADED_ARM_LAUNCHER_ENV="HIMMEL_CONSOLE_RELAY_X=1 HIMMEL_CONSOLE_RELAY=1" \
  bash "$SCRIPT" --role chief "HIMMEL-role38l" "doc38l.md" "$d38l/signal-never" "$PAST" "$d38l/log" >/dev/null 2>&1 || rc38l=$?
wait_record "$d38l" || true
rec38l="$(cat "$d38l/record" 2>/dev/null || true)"
check "38l --role chief + prefix-sharing token: exit 0" "$rc38l" "0"
contains "38l --role chief: HIMMEL_CONSOLE_RELAY_X=1 (prefix-sharing) is NOT stripped" "$rec38l" "HIMMEL_CONSOLE_RELAY_X=1"
not_contains "38l --role chief: the exact HIMMEL_CONSOLE_RELAY=1 beside it IS stripped" "$rec38l" "HIMMEL_CONSOLE_RELAY="

d39="$tmp/c39"
mkdir -p "$d39"
cat > "$d39/konsole" <<'KONSOLE_EOF'
#!/usr/bin/env bash
echo invoked >> "$(dirname "$0")/konsole-calls"
KONSOLE_EOF
chmod 755 "$d39/konsole"
cat > "$d39/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
echo invoked >> "$(dirname "$0")/pgrep-calls"
exit 1
PGREP_EOF
chmod 755 "$d39/pgrep"
out39=$(KONSOLE_CMD="$d39/konsole" PGREP_CMD="$d39/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d39/locks" \
    bash "$SCRIPT" --dry-run --role chief "HIMMEL-dry39" "doc39.md" "$d39/signal-never" "$PAST" "$d39/log" 2>&1)
rc39=$?
check "39 --dry-run: exit 0" "$rc39" "0"
contains "39 --dry-run: reports the session name" "$out39" "HIMMEL-dry39"
contains "39 --dry-run: reports the doc" "$out39" "doc39.md"
contains "39 --dry-run: reports role=chief" "$out39" "role=chief"
if [ -e "$d39/konsole-calls" ]; then echo "FAIL - 39 --dry-run: konsole must NOT be invoked"; fails=$((fails+1))
else echo "ok - 39 --dry-run: konsole must NOT be invoked"; fi
if [ -e "$d39/pgrep-calls" ]; then echo "FAIL - 39 --dry-run: pgrep must NOT be invoked"; fails=$((fails+1))
else echo "ok - 39 --dry-run: pgrep must NOT be invoked"; fi
if [ -d "$d39/locks" ] && [ -n "$(ls -A "$d39/locks" 2>/dev/null)" ]; then
    echo "FAIL - 39 --dry-run: no claim lock left behind"; fails=$((fails+1))
else echo "ok - 39 --dry-run: no claim lock left behind"; fi

bash "$SCRIPT" --dry-run "<session-name>" "doc.md" "$tmp/signal-never" "$PAST" "$tmp/log39b" >/dev/null 2>&1
rcb39b=$?
check "39b --dry-run placeholder name '<session-name>': exit 2" "$rcb39b" "2"
bash "$SCRIPT" --dry-run "session" "doc.md" "$tmp/signal-never" "$PAST" "$tmp/log39b" >/dev/null 2>&1
rcc39b=$?
check "39b --dry-run placeholder name 'session': exit 2" "$rcc39b" "2"

real_ll="${HOME:-}/.claude/himmel/launch-logs"
polluted=""
if [ -n "${HOME:-}" ] && [ -d "$real_ll" ]; then
  for f in "$real_ll"/HIMMEL-role*.log "$real_ll"/PROJ-9999*.log "$real_ll"/HIMMEL-red*.log; do
    [ -e "$f" ] && [ "$f" -nt "$tmp/suite-start-marker" ] && polluted="$polluted$f "
  done
fi
check "40a no HIMMEL-role*/9999*/red* launch record was written into the real launch-record dir" "$polluted" ""
check "40b the --role chief rows landed in the suite's pinned record dir" \
  "$(grep -c '^headed-arm: role=chief session=HIMMEL-role38a ' "${HIMMELCTL_CACHE_DIR:-/nonexistent}/launch-logs/HIMMEL-role38a.log" 2>/dev/null || true)" "1"

d43="$tmp/c43"; mkdir -p "$d43/bare" "$d43/lib"
cp "$SCRIPT" "$d43/bare/headed-arm.sh"
cp "$HERE/../lib/chief-context.sh" "$d43/lib/chief-context.sh"
cp "$HERE/../lib/go-gate.sh" "$d43/lib/go-gate.sh"
cp "$HERE/../lib/prim.sh" "$d43/lib/prim.sh"
cp "$HERE/../lib/claude-version.sh" "$d43/lib/claude-version.sh"
fixture_profiles "$d43"
mk_stub "$d43" 1 alive
out43=$(HEADED_ARM_UNAME=Darwin PGREP_CMD="$d43/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d43/locks" \
  bash "$d43/bare/headed-arm.sh" "HIMMEL-mac43" "doc43.md" "$d43/signal-never" "$PAST" "$d43/log" 2>&1)
rc43=$?
[ "$rc43" = 3 ] || echo "  arm said: $(printf '%s' "$out43" | head -c 600)"
check "43 macOS default: exit 3 when the shim is absent" "$rc43" "3"
contains "43 macOS default resolves to the konsole-macos.sh shim" "$out43" "konsole-macos.sh"
not_contains "43 macOS default is never a bare 'konsole'" "$out43" "no 'konsole' on PATH"

d43b="$tmp/c43b"; mkdir -p "$d43b/bare" "$d43b/lib"
cp "$SCRIPT" "$d43b/bare/headed-arm.sh"
cp "$HERE/../lib/chief-context.sh" "$d43b/lib/chief-context.sh"
cp "$HERE/../lib/go-gate.sh" "$d43b/lib/go-gate.sh"
cp "$HERE/../lib/prim.sh" "$d43b/lib/prim.sh"
cp "$HERE/../lib/claude-version.sh" "$d43b/lib/claude-version.sh"
fixture_profiles "$d43b"
mk_stub "$d43b" 1 alive
out43b=$(env -u KONSOLE_CMD PATH="$d43b:$PATH" HEADED_ARM_UNAME=Linux PGREP_CMD="$d43b/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d43b/locks" \
  bash "$d43b/bare/headed-arm.sh" "HIMMEL-mac43b" "doc43b.md" "$d43b/signal-never" "$PAST" "$d43b/log" 2>&1)
wait_record "$d43b" || true
[ -e "$d43b/record" ] || echo "  arm said: $(printf '%s' "$out43b" | head -c 600)"
[ -e "$d43b/record" ] && echo "ok - 43b Linux default: the bare konsole on PATH is what launched" \
  || { echo "FAIL - 43b Linux default: the konsole on PATH was never invoked"; fails=$((fails+1)); }
not_contains "43b Linux default: never mentions the macOS shim" "$out43b" "konsole-macos.sh"

d43c="$tmp/c43c"; mkdir -p "$d43c/bare" "$d43c/lib"
cp "$SCRIPT" "$d43c/bare/headed-arm.sh"
cp "$HERE/../lib/chief-context.sh" "$d43c/lib/chief-context.sh"
cp "$HERE/../lib/go-gate.sh" "$d43c/lib/go-gate.sh"
cp "$HERE/../lib/prim.sh" "$d43c/lib/prim.sh"
cp "$HERE/../lib/claude-version.sh" "$d43c/lib/claude-version.sh"
fixture_profiles "$d43c"
mk_stub "$d43c" 1 alive
out43c=$(env -u KONSOLE_CMD -u HEADED_ARM_UNAME PATH="$d43c:$PATH" PGREP_CMD="$d43c/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d43c/locks" \
  bash "$d43c/bare/headed-arm.sh" "HIMMEL-mac43c" "doc43c.md" "$d43c/signal-never" "$PAST" "$d43c/log" 2>&1)
rc43c=$?
wait_record "$d43c" || true
if [ "$(uname -s)" = "Darwin" ]; then
  check "43c HEADED_ARM_UNAME unset (real macOS host): exit 3 when the shim is absent" "$rc43c" "3"
  contains "43c HEADED_ARM_UNAME unset (real macOS host): resolves to the konsole-macos.sh shim" "$out43c" "konsole-macos.sh"
  [ -e "$d43c/record" ] \
    && { echo "FAIL - 43c HEADED_ARM_UNAME unset (real macOS host): the stub konsole was invoked, but the macOS branch must refuse instead"; fails=$((fails+1)); } \
    || echo "ok - 43c HEADED_ARM_UNAME unset (real macOS host): the stub konsole was never invoked"
else
  [ -e "$d43c/record" ] && echo "ok - 43c HEADED_ARM_UNAME unset: the real uname's bare konsole on PATH is what launched" \
    || { echo "FAIL - 43c HEADED_ARM_UNAME unset: the konsole on PATH was never invoked"; fails=$((fails+1)); }
  not_contains "43c HEADED_ARM_UNAME unset: never mentions the macOS shim on this (non-macOS) runner" "$out43c" "konsole-macos.sh"
fi

d41="$tmp/c41"; mk_stub "$d41" 1 alive "HIMMEL-budget41"
KONSOLE_MACOS_STARTUP_TICKS=250 HEADED_ARM_UNAME=Darwin KONSOLE_CMD="$d41/konsole" PGREP_CMD="$d41/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d41/locks" HEADED_ARM_PROC="$d41/proc" \
  bash "$SCRIPT" "HIMMEL-budget41" "doc41.md" "$d41/signal-never" "$PAST" "$d41/log" >/dev/null 2>&1
wait_record "$d41" || true
log41="$(cat "$d41/log" 2>/dev/null || true)"
contains "41 macOS budget covers the launcher startup, not konsole's 5s" "$log41" "session-visibility budget 600 iters"
contains "41 macOS budget names the launcher budget it was derived from" "$log41" "250 ticks"

d41b="$tmp/c41b"; mk_stub "$d41b" 1 alive "HIMMEL-budget41b"
HEADED_ARM_UNAME=Linux KONSOLE_CMD="$d41b/konsole" PGREP_CMD="$d41b/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d41b/locks" HEADED_ARM_PROC="$d41b/proc" \
  bash "$SCRIPT" "HIMMEL-budget41b" "doc41b.md" "$d41b/signal-never" "$PAST" "$d41b/log" >/dev/null 2>&1
wait_record "$d41b" || true
not_contains "41b Linux arm keeps the 5s budget (no macOS budget line)" "$(cat "$d41b/log" 2>/dev/null || true)" "session-visibility budget"

d41c="$tmp/c41c"; mk_stub "$d41c" 1 alive "HIMMEL-budget41c"
KONSOLE_MACOS_STARTUP_TICKS=0200 HEADED_ARM_UNAME=Darwin KONSOLE_CMD="$d41c/konsole" PGREP_CMD="$d41c/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d41c/locks" HEADED_ARM_PROC="$d41c/proc" \
  bash "$SCRIPT" "HIMMEL-budget41c" "doc41c.md" "$d41c/signal-never" "$PAST" "$d41c/log" >/dev/null 2>&1
wait_record "$d41c" || true
log41c="$(cat "$d41c/log" 2>/dev/null || true)"
contains "41c a leading-zero tick count is read as decimal, not octal" "$log41c" "session-visibility budget 500 iters"
not_contains "41c the octal reading (356 iters) is gone" "$log41c" "session-visibility budget 356 iters"

d41d="$tmp/c41d"; mk_stub "$d41d" 1 alive "HIMMEL-budget41d"
KONSOLE_MACOS_STARTUP_TICKS=08 HEADED_ARM_UNAME=Darwin KONSOLE_CMD="$d41d/konsole" PGREP_CMD="$d41d/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d41d/locks" HEADED_ARM_PROC="$d41d/proc" \
  bash "$SCRIPT" "HIMMEL-budget41d" "doc41d.md" "$d41d/signal-never" "$PAST" "$d41d/log" >/dev/null 2>&1
wait_record "$d41d" || true
log41d="$(cat "$d41d/log" 2>/dev/null || true)"
contains "41d an 08 tick count does not abort the arm (8*2+100 iters)" "$log41d" "session-visibility budget 116 iters"

d44="$tmp/c44"; mk_stub "$d44" 0 alive
cat > "$d44/ps" <<'PS_EOF'
#!/usr/bin/env bash
# stands in for macOS `ps -o comm= -p <pid>`, which emits the FULL executable
# path (verified on a real Mac: `ps -o comm= -p $$` -> /bin/zsh). This stub echoes a full path so the
# ${comm##*/} basename strip -- the one macOS-specific adaptation in the
# fallback -- is exercised: a full path only matches once the strip is applied.
# session_confirmed() now also reads each pid's own argv
# (`ps -o args=`), so the stub answers the two queries separately.
case "$*" in
  *args=*) echo "/Users/x/.local/bin/claude --model m -n HIMMEL-mac44 load doc44.md and continue" ;;
  *)       echo /Users/x/.local/bin/claude ;;
esac
PS_EOF
chmod 755 "$d44/ps"
out44=$(PATH="$d44:$PATH" KONSOLE_CMD="$d44/konsole" PGREP_CMD="$d44/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d44/locks" HEADED_ARM_PROC="$d44/no-such-proc" \
  bash "$SCRIPT" "HIMMEL-mac44" "doc44.md" "$d44/signal-never" "$PAST" "$d44/log" 2>&1)
rc44=$?
check "44a no /proc: dedups on a real claude pid (exit 0)" "$rc44" "0"
contains "44a no /proc: announces the weaker read rather than degrading silently" "$out44" "whitespace-joined"
[ -e "$d44/record" ] && { echo "FAIL - 44a no /proc: deduped arm must not have launched konsole"; fails=$((fails+1)); } \
  || echo "ok - 44a no /proc: konsole was never invoked"

d44b="$tmp/c44b"; mk_stub "$d44b" 0 alive
cat > "$d44b/ps" <<'PS_EOF'
#!/usr/bin/env bash
# a pgrep-matched pid whose comm is NOT claude (a launcher quoting the
# claude command) must not confirm.
echo node
PS_EOF
chmod 755 "$d44b/ps"
PATH="$d44b:$PATH" KONSOLE_CMD="$d44b/konsole" PGREP_CMD="$d44b/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d44b/locks" HEADED_ARM_PROC="$d44b/no-such-proc" \
  bash "$SCRIPT" "HIMMEL-mac44b" "doc44b.md" "$d44b/signal-never" "$PAST" "$d44b/log" >/dev/null 2>&1
wait_record "$d44b" || true
[ -e "$d44b/record" ] && echo "ok - 44b no /proc: a non-claude comm does NOT dedup (konsole launched)" \
  || { echo "FAIL - 44b no /proc: a non-claude comm wrongly deduped the arm"; fails=$((fails+1)); }

d44c="$tmp/c44c"; mk_stub "$d44c" 0 alive
cat > "$d44c/ps" <<'PS_EOF'
#!/usr/bin/env bash
exit 1
PS_EOF
chmod 755 "$d44c/ps"
PATH="$d44c:$PATH" KONSOLE_CMD="$d44c/konsole" PGREP_CMD="$d44c/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d44c/locks" HEADED_ARM_PROC="$d44c/no-such-proc" \
  bash "$SCRIPT" "HIMMEL-mac44c" "doc44c.md" "$d44c/signal-never" "$PAST" "$d44c/log" >/dev/null 2>&1
wait_record "$d44c" || true
[ -e "$d44c/record" ] && echo "ok - 44c no /proc: a failing ps does NOT confirm (konsole launched)" \
  || { echo "FAIL - 44c no /proc: a failing ps was wrongly read as a confirmation"; fails=$((fails+1)); }

d44d="$tmp/c44d"; mk_stub "$d44d" 0 alive
cat > "$d44d/ps" <<'PS_EOF'
#!/usr/bin/env bash
exit 127
PS_EOF
chmod 755 "$d44d/ps"
PATH="$d44d:$PATH" KONSOLE_CMD="$d44d/konsole" PGREP_CMD="$d44d/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d44d/locks" HEADED_ARM_PROC="$d44d/no-such-proc" \
  bash "$SCRIPT" "HIMMEL-mac44d" "doc44d.md" "$d44d/signal-never" "$PAST" "$d44d/log" >/dev/null 2>&1
rc44d=$?
check "44d no /proc: a broken ps is indeterminate (exit 9)" "$rc44d" "9"
[ -e "$d44d/record" ] && { echo "FAIL - 44d no /proc: a broken ps must not launch konsole"; fails=$((fails+1)); } \
  || echo "ok - 44d no /proc: konsole was never invoked"

mk_ps_stub() {
  cat > "$1/ps" <<PS_EOF
#!/usr/bin/env bash
case "\$*" in
  *args=*) [ "${3:-0}" -eq 0 ] || exit ${3:-0}; printf '%s\n' "$2" ;;
  *)       echo /Users/x/.local/bin/claude ;;
esac
PS_EOF
  chmod 755 "$1/ps"
}
run44() {
  PATH="$1:$PATH" KONSOLE_CMD="$1/konsole" PGREP_CMD="$1/pgrep" \
    HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$1/locks" HEADED_ARM_PROC="$1/no-such-proc" \
    bash "$SCRIPT" "$2" "doc.md" "$1/signal-never" "$PAST" "$1/log" >/dev/null 2>&1
}
d44e="$tmp/c44e"; mk_stub "$d44e" 0 alive
mk_ps_stub "$d44e" "/Users/x/.local/bin/claude --model m -n HIMMEL-other44e load x and continue -n HIMMEL-mac44e now"
run44 "$d44e" "HIMMEL-mac44e"
wait_record "$d44e" || true
[ -e "$d44e/record" ] && echo "ok - 44e no /proc: the name only in a prompt does NOT dedup (konsole launched)" \
  || { echo "FAIL - 44e no /proc: a prompt carrying '-n NAME' wrongly deduped the arm"; fails=$((fails+1)); }
d44f="$tmp/c44f"; mk_stub "$d44f" 0 alive
mk_ps_stub "$d44f" "/Users/x/.local/bin/claude --model m -n HIMMEL-mac44f-x load x and continue"
run44 "$d44f" "HIMMEL-mac44f"
wait_record "$d44f" || true
[ -e "$d44f/record" ] && echo "ok - 44f no /proc: a name-prefix near-miss does NOT dedup (konsole launched)" \
  || { echo "FAIL - 44f no /proc: a name-prefix near-miss wrongly deduped the arm"; fails=$((fails+1)); }
d44g="$tmp/c44g"; mk_stub "$d44g" 0 alive
mk_ps_stub "$d44g" "/Users/x/.local/bin/claude --model m -n HIMMEL-mac44g load x and continue"
run44 "$d44g" "HIMMEL-mac44g"; rc44g=$?
check "44g no /proc: the exact -n NAME still dedups (exit 0)" "$rc44g" "0"
[ -e "$d44g/record" ] && { echo "FAIL - 44g no /proc: a genuine dedup must not launch konsole"; fails=$((fails+1)); } \
  || echo "ok - 44g no /proc: konsole was never invoked"
d44h="$tmp/c44h"; mk_stub "$d44h" 0 alive
mk_ps_stub "$d44h" "unused" 127
run44 "$d44h" "HIMMEL-mac44h"; rc44h=$?
check "44h no /proc: a failing argv read is indeterminate (exit 9)" "$rc44h" "9"
d44i="$tmp/c44i"; mk_stub "$d44i" 0 alive
mk_ps_stub "$d44i" "/Users/x/.local/bin/claude --append-system-prompt line one
line two -n HIMMEL-mac44i load x"
run44 "$d44i" "HIMMEL-mac44i"; rc44i=$?
check "44i no /proc: a -n after a multiline argv element still dedups (exit 0)" "$rc44i" "0"

d45="$tmp/c45"; mk_stub "$d45" 1 alive "HIMMEL-ticks45"
rc45=0
out45=$(KONSOLE_MACOS_STARTUP_TICKS=200+1 HEADED_ARM_UNAME=Darwin KONSOLE_CMD="$d45/konsole" PGREP_CMD="$d45/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d45/locks" HEADED_ARM_PROC="$d45/proc" \
  bash "$SCRIPT" "HIMMEL-ticks45" "doc45.md" "$d45/signal-never" "$PAST" "$d45/log" 2>&1) || rc45=$?
check "45 malformed KONSOLE_MACOS_STARTUP_TICKS on a Mac: exit 2" "$rc45" "2"
contains "45 malformed ticks: names the bad value" "$out45" "KONSOLE_MACOS_STARTUP_TICKS must be a plain decimal integer, got '200+1'"
wait_record "$d45" || true
[ -e "$d45/record" ] && { echo "FAIL - 45 malformed ticks: nothing may be launched"; fails=$((fails+1)); } \
  || echo "ok - 45 malformed ticks: konsole was never invoked"
d45b="$tmp/c45b"; mk_stub "$d45b" 1 alive "HIMMEL-ticks45b"
KONSOLE_MACOS_STARTUP_TICKS=200+1 HEADED_ARM_UNAME=Linux KONSOLE_CMD="$d45b/konsole" PGREP_CMD="$d45b/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d45b/locks" HEADED_ARM_PROC="$d45b/proc" \
  bash "$SCRIPT" "HIMMEL-ticks45b" "doc45b.md" "$d45b/signal-never" "$PAST" "$d45b/log" >/dev/null 2>&1
wait_record "$d45b" || true
[ -e "$d45b/record" ] && echo "ok - 45b Linux ignores KONSOLE_MACOS_STARTUP_TICKS (konsole launched)" \
  || { echo "FAIL - 45b a Linux arm must not refuse over a macOS-only var"; fails=$((fails+1)); }

# shellcheck disable=SC2317,SC2329  # grep() is invoked indirectly, through grepq
nc46=$( grep() { return 2; }; not_contains "46 probe" "x" "y" )
check "46 not_contains reports a grep error as a failure, not as absence" "$nc46" "FAIL - 46 probe: grep itself failed (rc 2)"

d42="$tmp/c42"; mkdir -p "$d42/bare" "$d42/lib"
cp "$SCRIPT" "$d42/bare/headed-arm.sh"
cp "$HERE/../lib/chief-context.sh" "$d42/lib/chief-context.sh"
cp "$HERE/../lib/go-gate.sh" "$d42/lib/go-gate.sh"
cp "$HERE/../lib/prim.sh" "$d42/lib/prim.sh"
cp "$HERE/../lib/claude-version.sh" "$d42/lib/claude-version.sh"
fixture_profiles "$d42"
mk_stub "$d42" 1 alive
cp "$d42/konsole" "$d42/bare/konsole-macos.sh"
rc42=0
out42=$(HEADED_ARM_RECORDER=1 HEADED_ARM_UNAME=Darwin PGREP_CMD="$d42/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d42/locks" HEADED_ARM_PROC="$d42/proc" \
  bash "$d42/bare/headed-arm.sh" "HIMMEL-rec42" "doc42.md" "$d42/signal-never" "$PAST" "$d42/log" 2>&1) || rc42=$?
check "42 macOS + RECORDER=1: exit 2" "$rc42" "2"
contains "42 macOS + RECORDER=1: names BSD script as the reason" "$out42" "BSD script rejects"
[ -e "$d42/bare/record" ] && { echo "FAIL - 42 macOS + RECORDER=1: refused arm must not have launched"; fails=$((fails+1)); } \
  || echo "ok - 42 macOS + RECORDER=1: nothing was launched"
[ -e "$d42/locks/HIMMEL-rec42.lock" ] && { echo "FAIL - 42c macOS + RECORDER=1: refusal must release the claim lock it holds"; fails=$((fails+1)); } \
  || echo "ok - 42c macOS + RECORDER=1: the refusal released its claim lock"

d42b="$tmp/c42b"; mk_stub "$d42b" 1 alive "HIMMEL-rec42b"
rc42b=0
HEADED_ARM_RECORDER=1 HEADED_ARM_UNAME=Darwin KONSOLE_CMD="$d42b/konsole" PGREP_CMD="$d42b/pgrep" \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d42b/locks" HEADED_ARM_PROC="$d42b/proc" \
  bash "$SCRIPT" "HIMMEL-rec42b" "doc42b.md" "$d42b/signal-never" "$PAST" "$d42b/log" >/dev/null 2>&1 || rc42b=$?
wait_record "$d42b" || true
rec42b="$(cat "$d42b/record" 2>/dev/null || true)"
check "42b macOS + RECORDER=1 + explicit KONSOLE_CMD: exit 0, not the refusal" "$rc42b" "0"
contains "42b explicit KONSOLE_CMD: the util-linux script(1) wrapper still reaches the argv" "$rec42b" "script -q -a -f $d42b/log -c"

d43="$tmp/c43"; mkdir -p "$d43"
rc43=0
out43=$(HEADED_ARM_HEADLESS=1 WORKER_SESSION_PROFILE_SETTINGS=/dev/null HEADED_ARM_CLAUDE_CLI=true \
  KONSOLE_CMD="$d43/konsole" PGREP_CMD=true HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d43/locks" HEADED_ARM_PROC="$d43/proc" \
  bash "$SCRIPT" --dry-run --role chief "HIMMEL-hl43" "doc43.md" "$d43/signal-never" "$PAST" "$d43/log" 2>&1) || rc43=$?
check "43 headless chief --dry-run: exit 0" "$rc43" "0"
contains "43 headless console: argv is the background launch" "$out43" "--bg"
contains "43 headless console: argv keeps the chief --settings" "$out43" "--settings"
contains "43 dry-run launch line: clears CLAUDE_JOB_DIR" "$out43" "-u CLAUDE_JOB_DIR"
contains "43 dry-run launch line: clears an inherited NO_COLOR" "$out43" "-u NO_COLOR"
contains "43 dry-run launch line: clears CLAUDE_CODE_MESSAGING_SOCKET" "$out43" "-u CLAUDE_CODE_MESSAGING_SOCKET"
contains "43 dry-run launch line: clears CLAUDE_CODE_MESSAGING_TOKEN" "$out43" "-u CLAUDE_CODE_MESSAGING_TOKEN"

for _m43 in headed headless; do
  d43b="$tmp/c43b-$_m43"; mk_stub "$d43b" 1 alive
  _hl43=0; [ "$_m43" = headless ] && _hl43=1
  rc43b=0
  out43b=$(HEADED_ARM_HEADLESS="$_hl43" WORKER_SESSION_PROFILE_SETTINGS=/dev/null HEADED_ARM_CLAUDE_CLI=true \
    KONSOLE_CMD="$d43b/konsole" PGREP_CMD=true HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d43b/locks" HEADED_ARM_PROC="$d43b/proc" \
    bash "$SCRIPT" --dry-run --role chief "HIMMEL-mc43b" "doc43b.md" "$d43b/signal-never" "$PAST" "$d43b/log" 2>&1) || rc43b=$?
  check "43b $_m43 chief --dry-run: exit 0" "$rc43b" "0"
  contains "43b $_m43 console: argv carries --strict-mcp-config" "$out43b" "--strict-mcp-config"
  contains "43b $_m43 console: argv carries the chief --mcp-config file" "$out43b" "chief.mcp.json"
done

for _m43r in headed headless recorder lanebin; do
  d43r="$tmp/c43r-$_m43r"; mk_stub "$d43r" 1 alive
  _hl43r=0; _rec43r=0; _lau43r=claude
  [ "$_m43r" = headless ] && _hl43r=1
  [ "$_m43r" = recorder ] && _rec43r=1
  [ "$_m43r" = lanebin ] && _lau43r="$d43r/claude-openrouter"
  rc43r=0
  out43r=$(HEADED_ARM_HEADLESS="$_hl43r" HEADED_ARM_RECORDER="$_rec43r" HEADED_ARM_LAUNCHER="$_lau43r" WORKER_SESSION_PROFILE_SETTINGS=/dev/null HEADED_ARM_CLAUDE_CLI=true \
    KONSOLE_CMD="$d43r/konsole" PGREP_CMD=true HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d43r/locks" HEADED_ARM_PROC="$d43r/proc" \
    bash "$SCRIPT" --dry-run --role chief "HIMMEL-rc43r" "doc43r.md" "$d43r/signal-never" "$PAST" "$d43r/log" 2>&1) || rc43r=$?
  check "43r $_m43r chief --dry-run: exit 0" "$rc43r" "0"
  if [ "$_m43r" = headed ]; then
    contains "43r headed native chief: argv carries --remote-control <session name>" "$out43r" "--remote-control HIMMEL-rc43r"
  else
    not_contains "43r $_m43r chief: argv carries no --remote-control" "$out43r" "--remote-control"
  fi
done

d43d="$tmp/c43d"; mk_stub "$d43d" 1 alive
python3 - "$HERE/../lanes/plugin-profiles.json" "$d43d/registry.json" <<'PYE'
import json, sys
d = json.load(open(sys.argv[1]))
d["profiles"]["chief"]["mcpServers"] = ["qmd", "no-such-server-5310"]
json.dump(d, open(sys.argv[2], "w"))
PYE
rc43d=0
out43d=$(PLUGIN_PROFILES_REGISTRY="$d43d/registry.json" KONSOLE_CMD="$d43d/konsole" PGREP_CMD=true HEADED_ARM_CLAUDE_CLI=true \
  HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d43d/locks" HEADED_ARM_PROC="$d43d/proc" \
  bash "$SCRIPT" --dry-run --role chief "HIMMEL-mc43d" "doc43d.md" "$d43d/signal-never" "$PAST" "$d43d/log" 2>&1) || rc43d=$?
check "43d unresolvable MCP allowlist: chief --dry-run exits 2" "$rc43d" "2"
contains "43d unresolvable MCP allowlist: names the MCP allowlist refusal" "$out43d" "chief MCP allowlist did not resolve"
[ ! -e "$d43d/record" ] && echo "ok - 43d konsole never invoked" \
  || { echo "FAIL - 43d konsole was invoked despite the refusal"; fails=$((fails+1)); }

for _m43f in headed headless; do
  d43f="$tmp/c43f-$_m43f"; mk_stub "$d43f" 1 alive
  _hl43f=0; [ "$_m43f" = headless ] && _hl43f=1
  rc43f=0
  out43f=$(HIMMEL_PROFILE_SETTINGS_DIR="$d43f/profiles" HEADED_ARM_HEADLESS="$_hl43f" WORKER_SESSION_PROFILE_SETTINGS=/dev/null HEADED_ARM_CLAUDE_CLI=true \
    KONSOLE_CMD="$d43f/konsole" PGREP_CMD=true HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d43f/locks" HEADED_ARM_PROC="$d43f/proc" \
    bash "$SCRIPT" --dry-run --role chief "HIMMEL-lean43f" "doc43f.md" "$d43f/signal-never" "$PAST" "$d43f/log" 2>&1) || rc43f=$?
  check "43f $_m43f chief --dry-run: exit 0" "$rc43f" "0"
  contains "43f $_m43f chief: argv appends the chief brief" "$out43f" "--append-system-prompt-file $(cd "$HERE/../.." && pwd)/docs/handover/chief-adhd-brief.md"
  set43f=$(printf '%s\n' "$out43f" | sed -n 's/.*--settings \([^ ]*chief\.json\).*/\1/p' | head -n 1)
  lean43f=$(node -e '
    const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    const deny = s.permissions?.deny ?? [];
    const want = ["Artifact", "ScheduleWakeup", "ReportFindings", "SendFeedback"];
    const keep = ["AskUserQuestion", "CronCreate", "SendMessage", "Agent"];
    const on = (id) => s.enabledPlugins?.[id] === true;
    const ok = want.every((t) => deny.includes(t)) && keep.every((t) => !deny.includes(t))
      && s.disableWorkflows === true && !on("lean-skills@himmel") && on("himmel-ops@himmel");
    process.stdout.write(ok ? "lean" : "full: " + JSON.stringify({ deny, dw: s.disableWorkflows }));
  ' "$set43f" 2>&1)
  check "43f $_m43f chief: the --settings profile is the lean one" "$lean43f" "lean"
done

d43g="$tmp/c43g"; mk_stub "$d43g" 1 alive
mkdir -p "$d43g/tree/scripts"
for _e43g in "$(cd "$HERE/.." && pwd)"/*; do ln -s "$_e43g" "$d43g/tree/scripts/"; done
rc43g=0
out43g=$(HIMMEL_PROFILE_SETTINGS_DIR="$d43g/profiles" HEADED_ARM_CLAUDE_CLI=true \
  KONSOLE_CMD="$d43g/konsole" PGREP_CMD=true HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d43g/locks" HEADED_ARM_PROC="$d43g/proc" \
  bash "$d43g/tree/scripts/handover/headed-arm.sh" --dry-run --role chief "HIMMEL-lean43g" "doc43g.md" "$d43g/signal-never" "$PAST" "$d43g/log" 2>&1) || rc43g=$?
check "43g chief with no brief: exit 2" "$rc43g" "2"
contains "43g chief with no brief: the refusal names the brief" "$out43g" "chief-adhd-brief.md is missing"

dbb="$tmp/cbb"; mk_stub "$dbb" 1 alive "HIMMEL-busbb"
cat > "$dbb/bus" <<'BUS_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/bus-calls"
[ -z "${BUS_STUB_FAIL:-}" ]
BUS_EOF
chmod 755 "$dbb/bus"
rcbb=0
HEADED_ARM_BUS=1 HEADED_ARM_BUS_CLI="$dbb/bus" run_headed_arm "$dbb" "$REPO" "HIMMEL-busbb" "docbb.md" "$dbb/signal-never" "$PAST" >/dev/null 2>&1 || rcbb=$?
wait_record "$dbb" || true
check "bba bind: launch exit 0" "$rcbb" "0"
check "bbb bind: bus bind <name> <confirmed pid> called exactly once" "$(cat "$dbb/bus-calls" 2>/dev/null)" "bind HIMMEL-busbb 9001"
contains "bbg bind: a successful bind is recorded in the arm log" "$(cat "$dbb/log" 2>/dev/null)" "bus: bound HIMMEL-busbb to pid 9001"
dbbb="$tmp/cbbb"; mk_stub "$dbbb" 1 alive "HIMMEL-busbbb"
cp "$dbb/bus" "$dbbb/bus"
rcbbb=0
HEADED_ARM_BUS_CLI="$dbbb/bus" run_headed_arm "$dbbb" "$REPO" "HIMMEL-busbbb" "docbb.md" "$dbbb/signal-never" "$PAST" >/dev/null 2>&1 || rcbbb=$?
wait_record "$dbbb" || true
check "bbc no flag: launch exit 0" "$rcbbb" "0"
check "bbd no flag: bus is never called" "$([ -e "$dbbb/bus-calls" ] && echo called || echo none)" "none"
dbbc="$tmp/cbbc"; mk_stub "$dbbc" 1 alive "HIMMEL-busbbc"
cp "$dbb/bus" "$dbbc/bus"
rcbbc=0
BUS_STUB_FAIL=1 HEADED_ARM_BUS=1 HEADED_ARM_BUS_CLI="$dbbc/bus" run_headed_arm "$dbbc" "$REPO" "HIMMEL-busbbc" "docbb.md" "$dbbc/signal-never" "$PAST" >/dev/null 2>&1 || rcbbc=$?
wait_record "$dbbc" || true
check "bbe failed bind: launch still exits 0" "$rcbbc" "0"
contains "bbf failed bind: warned into the arm log" "$(cat "$dbbc/log" 2>/dev/null)" "bus bind of HIMMEL-busbbc to pid 9001 failed"
dbbd="$tmp/cbbd"; mk_stub "$dbbd" 1 alive "HIMMEL-busbbd"
cp "$dbb/bus" "$dbbd/bus"
cat > "$dbbd/pgrep" <<'PGREP_EOF'
#!/usr/bin/env bash
exit 1
PGREP_EOF
chmod 755 "$dbbd/pgrep"
rcbbd=0
HEADED_ARM_BUS=1 HEADED_ARM_BUS_CLI="$dbbd/bus" KONSOLE_CMD="$dbbd/konsole" PGREP_CMD="$dbbd/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$dbbd/locks" \
  bash "$SCRIPT" "HIMMEL-busbbd" "docbb.md" "$dbbd/signal-never" "$PAST" "$dbbd/log" >/dev/null 2>&1 || rcbbd=$?
check "bbh unconfirmed launch: exit 7" "$rcbbd" "7"
check "bbi unconfirmed launch: bus bind is never called" "$([ -e "$dbbd/bus-calls" ] && echo called || echo none)" "none"
contains "bbj unconfirmed launch: the arm log says the bind was skipped" "$(cat "$dbbd/log" 2>/dev/null)" "WARN: bus bind of HIMMEL-busbbd skipped - no session confirmed"

dbg="$tmp/cbg"; mk_stub "$dbg" 1 alive "HIMMEL-busbg"
cat > "$dbg/bus" <<'BUS_EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$(dirname "$0")/bus-calls"
exec sleep 60
BUS_EOF
chmod 755 "$dbg/bus"
HEADED_ARM_BUS=1 HEADED_ARM_BUS_CLI="$dbg/bus" HEADED_ARM_BUS_BIND_SECS=2 \
  run_headed_arm "$dbg" "$REPO" "HIMMEL-busbg" "docbg.md" "$dbg/signal-never" "$PAST" >/dev/null 2>&1 &
pidbg=$!
nbg=0
while kill -0 "$pidbg" 2>/dev/null && [ "$nbg" -lt 150 ]; do sleep 0.1; nbg=$((nbg+1)); done
if kill -0 "$pidbg" 2>/dev/null; then
  hungbg=yes; kill "$pidbg" 2>/dev/null; pkill -f "$dbg/bus" 2>/dev/null || true
else
  hungbg=no
fi
rcbg=0; wait "$pidbg" 2>/dev/null || rcbg=$?
check "bgg hung bind: headed-arm.sh returns within 15s" "$hungbg" "no"
check "bgh hung bind: launch exit 0 (fail-open)" "$rcbg" "0"
contains "bgi hung bind: timeout warned into the arm log" "$(cat "$dbg/log" 2>/dev/null)" "bus bind of HIMMEL-busbg to pid 9001 failed"

dbj="$tmp/cbj"; mk_stub "$dbj" 1 alive "HIMMEL-busbj"
cat > "$dbj/bus" <<'BUS_EOF'
#!/usr/bin/env bash
trap '' TERM
while :; do sleep 1; done
BUS_EOF
chmod 755 "$dbj/bus"
HEADED_ARM_BUS=1 HEADED_ARM_BUS_CLI="$dbj/bus" HEADED_ARM_BUS_BIND_SECS=2 \
  run_headed_arm "$dbj" "$REPO" "HIMMEL-busbj" "docbj.md" "$dbj/signal-never" "$PAST" >/dev/null 2>&1 &
pidbj=$!
nbj=0
while kill -0 "$pidbj" 2>/dev/null && [ "$nbj" -lt 150 ]; do sleep 0.1; nbj=$((nbj+1)); done
if kill -0 "$pidbj" 2>/dev/null; then
  hungbj=yes; kill -9 "$pidbj" 2>/dev/null
else
  hungbj=no
fi
pkill -9 -f "$dbj/bus" 2>/dev/null || true
rcbj=0; wait "$pidbj" 2>/dev/null || rcbj=$?
check "bjj SIGTERM-ignoring bind: headed-arm.sh returns within 15s" "$hungbj" "no"
check "bjk SIGTERM-ignoring bind: launch exit 0 (fail-open)" "$rcbj" "0"
contains "bjl SIGTERM-ignoring bind: timeout warned into the arm log" "$(cat "$dbj/log" 2>/dev/null)" "timed out after 2s"

mk_tdup() {
  local dir="$1" live="$2" arm="$3"
  mk_stub "$dir" 1 alive "$arm"
  _fake_claude_proc "$dir" "$live" 9002
  cat > "$dir/pgrep" <<PGREP_EOF
#!/usr/bin/env bash
if [ -e "$dir/confirmable" ]; then echo 9001; exit 0; fi
case "\$*" in *"-n PROJ-8436-N"*) echo 9002; exit 0 ;; esac
exit 1
PGREP_EOF
  chmod 755 "$dir/pgrep"
}
td1="$tmp/td1"; mk_tdup "$td1" "PROJ-8436-N4000-first-worker-2026-10-31" "PROJ-8436-N4332-second-worker-2026-10-31"
tdout="$(run_headed_arm "$td1" "$REPO" "PROJ-8436-N4332-second-worker-2026-10-31" "doc8436.md" "$td1/signal-never" "$PAST" 2>&1)"; tdrc=$?
check "8436a a second worker on a ticket with a live worker is refused (exit 16)" "$tdrc" "16"
contains "8436b the refusal names the ticket and the live session" "$tdout" "PROJ-8436-N4000-first-worker-2026-10-31"
check "8436c the refused arm launched no konsole" "$([ -e "$td1/record" ] && echo launched || echo none)" "none"
check "8464p a scan refusal releases the ticket claim" "$(compgen -G "$td1/locks/ticket-*" | grep -c .)" "0"
td2="$tmp/td2"; mk_tdup "$td2" "PROJ-8436-N4332-first-worker-2026-10-31" "PROJ-8436-N4332b-second-worker-2026-10-31"
run_headed_arm "$td2" "$REPO" "PROJ-8436-N4332b-second-worker-2026-10-31" "doc8436.md" "$td2/signal-never" "$PAST" >/dev/null 2>&1; tdrc2=$?
check "8436d a second worker of the same worker lineage (same N) still launches" "$tdrc2" "0"
td3="$tmp/td3"; mk_tdup "$td3" "PROJ-8436-N4000-first-worker-2026-10-31" "PROJ-8436-N4332-second-worker-2026-10-31"
HEADED_ARM_ALLOW_TICKET_DUP=1 run_headed_arm "$td3" "$REPO" "PROJ-8436-N4332-second-worker-2026-10-31" "doc8436.md" "$td3/signal-never" "$PAST" >/dev/null 2>&1; tdrc3=$?
check "8436e HEADED_ARM_ALLOW_TICKET_DUP=1 lets a second worker on the ticket launch" "$tdrc3" "0"
td4="$tmp/td4"; mk_tdup "$td4" "PROJ-8436-N4000-first-worker-2026-10-31" "PROJ-8437-N4333-other-ticket-2026-10-31"
run_headed_arm "$td4" "$REPO" "PROJ-8437-N4333-other-ticket-2026-10-31" "doc8437.md" "$td4/signal-never" "$PAST" >/dev/null 2>&1; tdrc4=$?
check "8436f a worker on a different ticket launches" "$tdrc4" "0"
not_contains "8436g the refusal hands over no recipe for the override" "$tdout" "HEADED_ARM_ALLOW_TICKET_DUP"
td5="$tmp/td5"; mk_tdup "$td5" "PROJ-8436-N4000-first-worker-2026-10-31" "PROJ-8436-N4332-second-worker-2026-10-31"
cat > "$td5/konsole" <<KONSOLE_EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$td5/record"
printf '%s\n' "\${HEADED_ARM_ALLOW_TICKET_DUP-unset}" > "$td5/dupenv"
: > "$td5/confirmable"
sleep 5
KONSOLE_EOF
chmod 755 "$td5/konsole"
HEADED_ARM_ALLOW_TICKET_DUP=1 run_headed_arm "$td5" "$REPO" "PROJ-8436-N4332-second-worker-2026-10-31" "doc8436.md" "$td5/signal-never" "$PAST" >/dev/null 2>&1; tdrc5=$?
check "8436h the override launches the second worker" "$tdrc5" "0"
check "8436i the override does not ride into the launched worker's env" "$(cat "$td5/dupenv" 2>/dev/null)" "unset"

mk_pair() {
  local dir="$1" a="$2" b="$3"
  mkdir -p "$dir"
  _fake_claude_proc "$dir" "$a" 9001
  _fake_claude_proc "$dir" "$b" 9002
  cat > "$dir/konsole" <<KONSOLE_EOF
#!/usr/bin/env bash
n=""; p=""
for a in "\$@"; do [ "\$p" = -n ] && n="\$a"; p="\$a"; done
printf '%s\n' "\$*" >> "$dir/record"
: > "$dir/launched-\$n"
sleep 5
KONSOLE_EOF
  cat > "$dir/pgrep" <<PGREP_EOF
#!/usr/bin/env bash
pat="\$2"
case "\$pat" in
  *-N) sleep 0.6
       [ -e "$dir/launched-$a" ] && echo 9001
       [ -e "$dir/launched-$b" ] && echo 9002
       exit 0 ;;
esac
case "\$pat" in *"$a"*) [ -e "$dir/launched-$a" ] && { echo 9001; exit 0; } ;; esac
case "\$pat" in *"$b"*) [ -e "$dir/launched-$b" ] && { echo 9002; exit 0; } ;; esac
exit 1
PGREP_EOF
  chmod 755 "$dir/konsole" "$dir/pgrep"
}
run_pair() {
  local dir="$1" a="$2" b="$3" pa pb ra rb
  run_headed_arm "$dir" "$REPO" "$a" "doc8464.md" "$dir/signal-never" "$PAST" >/dev/null 2>&1 & pa=$!
  run_headed_arm "$dir" "$REPO" "$b" "doc8464.md" "$dir/signal-never" "$PAST" >/dev/null 2>&1 & pb=$!
  ra=0; wait "$pa" || ra=$?
  rb=0; wait "$pb" || rb=$?
  printf '%s|%s\n' "$(printf '%s\n' "$ra" "$rb" | sort -n | tr '\n' ' ')" "$(grep -c . "$dir/record" 2>/dev/null || echo 0)"
}
tp1="$tmp/tp1"; mk_pair "$tp1" "PROJ-8464-N1-first-2026-11-02" "PROJ-8464-N2-second-2026-11-02"
check "8464a two arms for one ticket started together: one launches (exit 0), one is refused (exit 16), one session" \
  "$(run_pair "$tp1" "PROJ-8464-N1-first-2026-11-02" "PROJ-8464-N2-second-2026-11-02")" "0 16 |1"
check "8464b the ticket claim is released after a launch and after a claim-held refusal" "$(compgen -G "$tp1/locks/ticket-*" | grep -c .)" "0"
tp2="$tmp/tp2"; mk_pair "$tp2" "PROJ-8464-N1-first-2026-11-02" "PROJ-8465-N2-second-2026-11-02"
check "8464c two arms for different tickets both launch" \
  "$(run_pair "$tp2" "PROJ-8464-N1-first-2026-11-02" "PROJ-8465-N2-second-2026-11-02")" "0 0 |2"
tp3="$tmp/tp3"; mk_pair "$tp3" "PROJ-8464-N7-first-2026-11-02" "PROJ-8464-N7b-second-2026-11-02"
check "8464d two arms of one worker lineage (same N) started together both launch" \
  "$(run_pair "$tp3" "PROJ-8464-N7-first-2026-11-02" "PROJ-8464-N7b-second-2026-11-02")" "0 0 |2"
tp4="$tmp/tp4"; mk_pair "$tp4" "PROJ-8464-N1-first-2026-11-02" "PROJ-8464-N2-second-2026-11-02"
mkdir -p "$tp4/locks/ticket-PROJ-8464.lock"; echo 1 > "$tp4/locks/ticket-PROJ-8464.lock/acquired"; echo "PROJ-8464-N9-crashed-2026-11-02" > "$tp4/locks/ticket-PROJ-8464.lock/holder"
run_headed_arm "$tp4" "$REPO" "PROJ-8464-N1-first-2026-11-02" "doc8464.md" "$tp4/signal-never" "$PAST" >/dev/null 2>&1; tprc4=$?
check "8464e a stale ticket claim is reclaimed and the arm launches" "$tprc4" "0"
tp5="$tmp/tp5"; mk_pair "$tp5" "PROJ-8464-N1-first-2026-11-02" "PROJ-8464-N2-second-2026-11-02"
mkdir -p "$tp5/locks/ticket-PROJ-8464.lock"; date +%s > "$tp5/locks/ticket-PROJ-8464.lock/acquired"; echo "PROJ-8464-N9-live-2026-11-02" > "$tp5/locks/ticket-PROJ-8464.lock/holder"
tpout="$(run_headed_arm "$tp5" "$REPO" "PROJ-8464-N1-first-2026-11-02" "doc8464.md" "$tp5/signal-never" "$PAST" 2>&1)"; tprc5=$?
check "8464f a fresh ticket claim held by another lineage refuses (exit 16)" "$tprc5" "16"
contains "8464g the refusal names the holder" "$tpout" "PROJ-8464-N9-live-2026-11-02"
check "8464h the refused arm launched no konsole" "$([ -e "$tp5/record" ] && echo launched || echo none)" "none"
check "8464i the refused arm left no name claim behind" "$(compgen -G "$tp5/locks/*.lock" | grep -c .)" "1"
tp6="$tmp/tp6"; mk_pair "$tp6" "PROJ-8464-N7-first-2026-11-02" "PROJ-8464-N7b-second-2026-11-02"
mkdir -p "$tp6/locks/ticket-PROJ-8464.lock"; date +%s > "$tp6/locks/ticket-PROJ-8464.lock/acquired"; echo "PROJ-8464-N7-first-2026-11-02" > "$tp6/locks/ticket-PROJ-8464.lock/holder"
tp6_t0=$(date +%s)
run_headed_arm "$tp6" "$REPO" "PROJ-8464-N7b-second-2026-11-02" "doc8464.md" "$tp6/signal-never" "$PAST" >/dev/null 2>&1; tprc6=$?
tp6_t1=$(date +%s)
check "8464j a same-lineage claim that is never released ends the arm with exit 6" "$tprc6" "6"
check "8464k that arm launched no konsole" "$([ -e "$tp6/record" ] && echo launched || echo none)" "none"
check "8464l that arm's own name claim is gone" "$(compgen -G "$tp6/locks/PROJ-8464-N7b-*.lock" | grep -c .)" "0"
check "8464m the held ticket claim is untouched" "$(cat "$tp6/locks/ticket-PROJ-8464.lock/holder" 2>/dev/null)" "PROJ-8464-N7-first-2026-11-02"
if [ "$(uname -s)" = Darwin ]; then tp6_bound=60; else tp6_bound=20; fi
check "8464n the wait is bounded (under ${tp6_bound}s)" "$([ $((tp6_t1 - tp6_t0)) -lt "$tp6_bound" ] && echo yes || echo "no:$((tp6_t1 - tp6_t0))s")" "yes"
tp7="$tmp/tp7"; mk_pair "$tp7" "PROJ-8464-N1-first-2026-11-02" "PROJ-8464-N2-second-2026-11-02"
cat > "$tp7/bus" <<'BUS_EOF'
#!/usr/bin/env bash
: > "$(dirname "$0")/bind-started"
exec sleep 30
BUS_EOF
chmod 755 "$tp7/bus"
HEADED_ARM_BUS=1 HEADED_ARM_BUS_CLI="$tp7/bus" HEADED_ARM_BUS_BIND_SECS=3 \
  run_headed_arm "$tp7" "$REPO" "PROJ-8464-N1-first-2026-11-02" "doc8464.md" "$tp7/signal-never" "$PAST" >/dev/null 2>&1 &
tp7_pid=$!
tp7_n=0
while [ ! -e "$tp7/bind-started" ] && [ "$tp7_n" -lt 100 ]; do sleep 0.05; tp7_n=$((tp7_n+1)); done
tp7_held="$(compgen -G "$tp7/locks/ticket-*" | grep -c .)"
tp7_alive="$(kill -0 "$tp7_pid" 2>/dev/null && echo yes || echo no)"
tp7_started="$([ -e "$tp7/bind-started" ] && echo yes || echo no)"
check "8464o the ticket claim is gone while the bus bind still runs" "$tp7_held|$tp7_alive|$tp7_started" "0|yes|yes"
mkdir -p "$tp7/locks/ticket-PROJ-8464.lock"; date +%s > "$tp7/locks/ticket-PROJ-8464.lock/acquired"; echo "PROJ-8464-N2-second-2026-11-02" > "$tp7/locks/ticket-PROJ-8464.lock/holder"
wait "$tp7_pid" 2>/dev/null; pkill -f "$tp7/bus" 2>/dev/null || true
check "8464q the first arm's exit leaves a successor's ticket claim alone" "$(cat "$tp7/locks/ticket-PROJ-8464.lock/holder" 2>/dev/null)" "PROJ-8464-N2-second-2026-11-02"

HP="$HERE/chief-kit/holds.py"
HH="$tmp/hroot"; mkdir -p "$HH/u/r"
hp() { HIMMEL_CONSOLE_LEG='' HANDOVER_DIR="$HH" python3 -I "$HP" "$@"; }
hdoc() { local f="$HH/u/r/$1"; shift; printf '%s\n' "$@" > "$f"; printf '%s' "$f"; }
hrow() { local s="${2:-$REPO}"; printf '%s/.himmel/state/holds/%s/%s' "$HOME" "${s//\//%2F}" "$(printf '%s' "$1" | sed 's#/#%2F#g')"; }
hrows() { find "$HOME/.himmel/state/holds" -type f -not -name events.log 2>/dev/null | grep -c . || true; }
hlaunch() {
  HANDOVER_DIR="$HH" HIMMEL_HOLD_KEY="$(printf '%s' "$2" | grep -oE '^[A-Z]+-[0-9]+')" HIMMEL_HOLD_DOC="$3" HIMMEL_HOLD_LABEL="${4:-N1}" \
    run_headed_arm "$1" "${5:-$REPO}" "$2" "$3" "$1/signal-never" "$PAST"
}

HA="$(hdoc PROJ-9501-N1-a.md '# a')"
hp claim --key PROJ-9501 --label N1 --doc "$HA" --repo "$REPO" scripts/h1.sh >/dev/null 2>&1
h1_before="$(cat "$(hrow scripts/h1.sh)")"
HB="$(hdoc PROJ-9502-N2-b.md '# b' '> **Writes:** scripts/h0.sh scripts/h1.sh')"
dh1="$tmp/h1"; mk_stub "$dh1" 1 alive "PROJ-9502-N2-b"
h1out="$(hlaunch "$dh1" PROJ-9502-N2-b "$HB" N2 2>&1)"; h1rc=$?
check "8725a an overlapping launch is refused (exit 2)" "$h1rc" "2"
contains "8725b the refusal names the holder" "$h1out" "PROJ-9501"
contains "8725c the refusal prints the runnable grant line" "$h1out" "python3 -I "
contains "8725d ... for the refused key and file" "$h1out" "holds.py grant --key PROJ-9502 --repo $REPO scripts/h1.sh"
check "8725e the refused launch started no konsole" "$([ -e "$dh1/record" ] && echo launched || echo none)" "none"
check "8725f the refused seed made no row on an earlier file" "$([ -e "$(hrow scripts/h0.sh)" ] && echo row || echo none)" "none"
check "8725g the holder's row is byte-identical" "$(cat "$(hrow scripts/h1.sh)")" "$h1_before"
check "8725h the name lock and the ticket lock are both gone" "$(compgen -G "$dh1/locks/*" | grep -c .)" "0"
HB2="$(hdoc PROJ-9509-N1-b2.md '# b2' '> **Writes:** scripts/h1.sh' '## Results (newest at the bottom)')"
dh1b="$tmp/h1b"; mk_stub "$dh1b" 1 alive "PROJ-9509-N1-b2"
hlaunch "$dh1b" PROJ-9509-N1-b2 "$HB2" N1 >/dev/null 2>&1; h1brc=$?
check "8725h2 a refused launch with both streams discarded exits 2" "$h1brc" "2"
contains "8725h3 ... the log names the holder" "$(cat "$dh1b/log")" "holds: scripts/h1.sh is held by PROJ-9501"
contains "8725h4 ... and carries the runnable grant line" "$(cat "$dh1b/log")" "holds.py grant --key PROJ-9509 --repo $REPO scripts/h1.sh"
contains "8725h5 ... the brief gets a BLOCKED bullet naming the holder" "$(tail -n 1 "$HB2")" "BLOCKED launch of PROJ-9509-N1-b2 refused, not armed: holds: scripts/h1.sh is held by PROJ-9501"
contains "8725h6 ... and the grant line" "$(tail -n 1 "$HB2")" "holds.py grant --key PROJ-9509 --repo $REPO scripts/h1.sh"

RSP="$tmp/repo with space"; mkdir -p "$RSP"
HA3="$(hdoc PROJ-9510-N1-a3.md '# a3')"
hp claim --key PROJ-9510 --label N1 --doc "$HA3" --repo "$RSP" scripts/h1.sh >/dev/null 2>&1
HB3="$(hdoc PROJ-9511-N1-b3.md '# b3' '> **Writes:** scripts/h1.sh' '## Results (newest at the bottom)')"
dh1c="$tmp/h1c"; mk_stub "$dh1c" 1 alive "PROJ-9511-N1-b3"
h1cout="$(hlaunch "$dh1c" PROJ-9511-N1-b3 "$HB3" N1 "$RSP" 2>&1)"
contains "grant-quote the printed grant command quotes a repo path with a space" "$h1cout" "holds.py grant --key PROJ-9511 --repo $(printf '%q' "$RSP") scripts/h1.sh"

hp claim --key PROJ-9513 --label N1 --doc "$(hdoc PROJ-9513-N1-t.md '# t')" --repo "$REPO" scripts/check-ci.sh .claude/settings.json >/dev/null 2>&1
HT="$(hdoc PROJ-9514-N1-t2.md '# t2' '> **Writes:** scripts/check-ci.sh' '## Results (newest at the bottom)')"
dht="$tmp/ht"; mk_stub "$dht" 1 alive "PROJ-9514-N1-t2"
htout="$(HIMMEL_CONSOLE_DOC="$HH/u/r/chief.md" hlaunch "$dht" PROJ-9514-N1-t2 "$HT" N1 2>&1)"
contains "route-a a held trust path: the chief stamps it with its own doc" "$htout" "holds.py grant --key PROJ-9514 --repo $REPO --chief-doc $HH/u/r/chief.md scripts/check-ci.sh"
contains "route-b ... and a ! line is no operator terminal" "$htout" "not a ! line in a Claude window"
HS="$(hdoc PROJ-9515-N1-s.md '# s' '> **Writes:** .claude/settings.json' '## Results (newest at the bottom)')"
dhs="$tmp/hs"; mk_stub "$dhs" 1 alive "PROJ-9515-N1-s"
hsout="$(hlaunch "$dhs" PROJ-9515-N1-s "$HS" N1 2>&1)"
contains "route-c a held settings path: only the operator grants it" "$hsout" "only the operator grants it, in a real terminal"
check "route-d ... and no --chief-doc is offered" "$(printf '%s' "$hsout" | grep -c -e '--chief-doc')" "0"

W4DOC="$(hdoc PROJ-9512-N1-w4.md '# w4')"
mkdir -p "$tmp/w4-jira"
printf '%s\n' "const a = process.argv.slice(2);" "if (a[0] === 'release' && a[1] === 'bucket-check') for (const k of a.slice(a.indexOf('--mirror') + 2)) console.log('IN ' + k + ' current=v1.1.3 via=mirror');" "else process.exit(2);" > "$tmp/w4-jira/index.js"
export BRIEF_LINT_JIRA_CLI="$tmp/w4-jira/index.js"
w4_lead="$(HIMMEL_CONSOLE_LEG='' WRITE_HOLD_OK=1 bash "$HERE/chief-kit/headed-arm-worker.sh" --dry-run --no-profile --no-prior-art-check PROJ-9512-N1-w4 "$W4DOC" /tmp/nosig 99999999999 "$tmp/w4.log" claude-sonnet-5 2>&1)"
w4_leg="$(unset UNGUARDED_LAUNCH_OK; HIMMEL_CONSOLE_LEG=1 WRITE_HOLD_OK=1 bash "$HERE/chief-kit/headed-arm-worker.sh" --dry-run --no-profile --no-prior-art-check PROJ-9512-N1-w4 "$W4DOC" /tmp/nosig 99999999999 "$tmp/w4.log" claude-sonnet-5 2>&1)"
unset BRIEF_LINT_JIRA_CLI
contains "scrub-a control: WRITE_HOLD_OK=1 from a non-worker launching shell reaches the worker" "$w4_lead" "WRITE_HOLD_OK=1"
case "$w4_leg" in *"WRITE_HOLD_OK=<unset>"*) ;; *) printf 'scrub-b worker output:\n%s\n' "$w4_leg" | cut -c1-400 | head -n 12 >&2 ;; esac
contains "scrub-b WRITE_HOLD_OK=1 inherited by a worker's own launch (HIMMEL_CONSOLE_LEG set) is dropped" "$w4_leg" "WRITE_HOLD_OK=<unset>"

hp grant --key PROJ-9502 --repo "$REPO" scripts/h1.sh >/dev/null 2>&1
dh2="$tmp/h2"; mk_stub "$dh2" 1 alive "PROJ-9502-N2-b"
hlaunch "$dh2" PROJ-9502-N2-b "$HB" N2 >/dev/null 2>&1; h2rc=$?
check "8725i a launch naming a file granted to its key launches" "$h2rc" "0"

HC="$(hdoc PROJ-9503-N1-c.md '> **Writes:** scripts/h2a.sh scripts/lib/')"
dh3="$tmp/h3"; mk_stub "$dh3" 1 alive "PROJ-9503-N1-c"
hlaunch "$dh3" PROJ-9503-N1-c "$HC" N1 >/dev/null 2>&1; h3rc=$?
check "8725j a disjoint launch launches" "$h3rc" "0"
check "8725k ... its row has the key, label and doc" "$(cut -f1,2,3 "$(hrow scripts/h2a.sh)" | tr '\t' ' ')" "PROJ-9503 N1 $HC"
check "8725l a tree in Writes makes no row" "$(grep -rlF PROJ-9503 "$HOME/.himmel/state/holds" 2>/dev/null | wc -l | tr -d ' ')" "1"

HD="$(hdoc PROJ-9504-N1-d.md "> **Writes:** $HH/u/r/PROJ-9504-shared.md")"
dh4="$tmp/h4"; mk_stub "$dh4" 1 alive "PROJ-9504-N1-d"
hlaunch "$dh4" PROJ-9504-N1-d "$HD" N1 >/dev/null 2>&1
check "8725m an absolute bucket path is a row under _abs" "$(find "$HOME/.himmel/state/holds/_abs" -type f 2>/dev/null | grep -c .)" "1"
HE="$(hdoc PROJ-9505-N1-e.md "> **Writes:** $HH/u/r/PROJ-9504-shared.md" '## Results (newest at the bottom)')"
dh5="$tmp/h5"; mk_stub "$dh5" 1 alive "PROJ-9505-N1-e"
h5out="$(hlaunch "$dh5" PROJ-9505-N1-e "$HE" N1 2>&1)"; h5rc=$?
check "8725n a second brief on that bucket file is refused (exit 2)" "$h5rc" "2"
contains "8725n2 ... the refusal says no grant exists for a path outside the repo" "$h5out" "no grant exists for a path outside the repo"
check "8725n3 ... and prints no grant line that holds.py would refuse" "$(printf '%s' "$h5out" | grep -c 'holds.py grant')" "0"
contains "8725n4 ... the brief's BLOCKED bullet says the same" "$(tail -n 1 "$HE")" "no grant exists for a path outside the repo"

HF="$(hdoc PROJ-9506-N2-f.md '> **Writes:** scripts/h6.sh')"
dh6="$tmp/h6"; mk_pair "$dh6" "PROJ-9506-N1-first-2026-11-02" "PROJ-9506-N2-f"
mkdir -p "$dh6/locks/ticket-PROJ-9506.lock"; date +%s > "$dh6/locks/ticket-PROJ-9506.lock/acquired"; echo "PROJ-9506-N1-first-2026-11-02" > "$dh6/locks/ticket-PROJ-9506.lock/holder"
hlaunch "$dh6" PROJ-9506-N2-f "$HF" N2 >/dev/null 2>&1; h6rc=$?
check "8725o a ticket-rival refusal (exit 16) seeds nothing" "$h6rc|$([ -e "$(hrow scripts/h6.sh)" ] && echo row || echo none)" "16|none"
HG="$(hdoc PROJ-9507-N1-g.md '> **Writes:** scripts/h7.sh')"
dh7="$tmp/h7"; mk_stub "$dh7" 0 alive "PROJ-9507-N1-g"
hlaunch "$dh7" PROJ-9507-N1-g "$HG" N1 >/dev/null 2>&1; h7rc=$?
check "8725p a live duplicate name (exit 0, no launch) seeds nothing" "$h7rc|$([ -e "$(hrow scripts/h7.sh)" ] && echo row || echo none)" "0|none"

HM="$(hdoc PROJ-9540-PROJ-9541-N1-multi.md '> **Writes:** scripts/h40.sh')"
dhm1="$tmp/hm1"; mk_stub "$dhm1" 1 alive "PROJ-9540-PROJ-9541-N1-multi"
hlaunch "$dhm1" PROJ-9540-PROJ-9541-N1-multi "$HM" N1 >/dev/null 2>&1; hm1rc=$?
check "8725v2 a two-key doc launches and its row is keyed by the first key" "$hm1rc|$(cut -f1 "$(hrow scripts/h40.sh)")" "0|PROJ-9540"
HMR="$(hdoc PROJ-9540-PROJ-9541-N1b-multi-RESUME.md '# resume, no Writes line')"
dhm2="$tmp/hm2"; mk_stub "$dhm2" 1 alive "PROJ-9540-PROJ-9541-N1b-multi"
hlaunch "$dhm2" PROJ-9540-PROJ-9541-N1b-multi "$HMR" N1b >/dev/null 2>&1; hm2rc=$?
check "8725v3 ... its RESUME launch is not refused by its own row, which moves to the new doc" "$hm2rc|$(cut -f1,2 "$(hrow scripts/h40.sh)" | tr '\t' ' ')" "0|PROJ-9540 N1b"

HH2="$(hdoc PROJ-9508-N1-h.md '> **Writes:** scripts/h8.sh')"
dh8="$tmp/h8"; mk_stub "$dh8" 1 alive "PROJ-9508-N1-h"
HANDOVER_DIR="$HH" run_headed_arm "$dh8" "$REPO" PROJ-9508-N1-h "$HH2" "$dh8/signal-never" "$PAST" >/dev/null 2>&1; h8rc=$?
check "8725q no HIMMEL_HOLD_KEY: launches, no row" "$h8rc|$([ -e "$(hrow scripts/h8.sh)" ] && echo row || echo none)" "0|none"

HP1="$(hdoc PROJ-9510-N1-pred.md '> **Writes:** scripts/h10.sh')"
hp seed --key PROJ-9510 --label N1 --doc "$HP1" --repo "$REPO" >/dev/null 2>&1
HR="$(hdoc PROJ-9510-N1b-pred-RESUME.md '# resume, no Writes line')"
dh9="$tmp/h9"; mk_stub "$dh9" 1 alive "PROJ-9510-N1b-pred"
hlaunch "$dh9" PROJ-9510-N1b-pred "$HR" N1b >/dev/null 2>&1; h9rc=$?
check "8725r a RESUME launch with rows re-points them to the new doc and label" "$h9rc|$(cut -f2,3 "$(hrow scripts/h10.sh)" | tr '\t' ' ')" "0|N1b $HR"
contains "8725s holds.py read shows the new label" "$(hp read --repo "$REPO")" "N1b"
hdoc PROJ-9511-N1-pred.md '> **Writes:** scripts/h11.sh' >/dev/null
HR2="$(hdoc PROJ-9511-N1b-pred-RESUME.md '# resume, no Writes line')"
dh10="$tmp/h10"; mk_stub "$dh10" 1 alive "PROJ-9511-N1b-pred"
hlaunch "$dh10" PROJ-9511-N1b-pred "$HR2" N1b >/dev/null 2>&1
check "8725t a RESUME launch with no rows seeds from the predecessor's Writes, under the new doc" "$(cut -f1,2,3 "$(hrow scripts/h11.sh)" | tr '\t' ' ')" "PROJ-9511 N1b $HR2"
HR3="$(hdoc PROJ-9512-N1b-none-RESUME.md '# resume, no Writes anywhere')"
dh11="$tmp/h11"; mk_stub "$dh11" 1 alive "PROJ-9512-N1b-none"
hlaunch "$dh11" PROJ-9512-N1b-none "$HR3" N1b >/dev/null 2>&1; h11rc=$?
check "8725u no Writes anywhere: launches, no row" "$h11rc|$(grep -rlF PROJ-9512 "$HOME/.himmel/state/holds" 2>/dev/null | wc -l | tr -d ' ')" "0|0"
age_by() {
  local s="$1"; shift
  touch -d "$s seconds ago" "$@" 2>/dev/null && return 0  # gnu-ok: the BSD form follows
  touch -t "$(date -v-"$s"S +%Y%m%d%H%M.%S)" "$@"
}
HP3="$(hdoc PROJ-9513-N1-pred.md '> **Writes:** scripts/h13.sh')"
hp seed --key PROJ-9513 --label N1 --doc "$HP3" --repo "$REPO" >/dev/null 2>&1
age_by 259200 "$HP3" "$(hrow scripts/h13.sh)"
HR4="$(hdoc PROJ-9513-N1b-pred-RESUME.md '> **Writes:** scripts/h13.sh')"
age_by 259200 "$HR4"
HT="$(hdoc PROJ-9514-N1-thief.md '# thief')"
hp claim --key PROJ-9514 --label N1 --doc "$HT" --repo "$REPO" scripts/h13.sh >/dev/null 2>&1
dh12="$tmp/h12"; mk_stub "$dh12" 1 alive "PROJ-9513-N1b-pred"
h12out="$(hlaunch "$dh12" PROJ-9513-N1b-pred "$HR4" N1b 2>&1)"; h12rc=$?
check "8725v a RESUME launch whose rows were taken over is refused (exit 2)" "$h12rc" "2"
contains "8725w ... naming the new holder" "$h12out" "PROJ-9514"
HP4="$(hdoc PROJ-9520-N1-pred.md '> **Writes:** scripts/h20a.sh')"
hp seed --key PROJ-9520 --label N1 --doc "$HP4" --repo "$REPO" >/dev/null 2>&1
hp claim --key PROJ-9521 --label N1 --doc "$(hdoc PROJ-9521-N1-x.md '# x')" --repo "$REPO" scripts/h20b.sh >/dev/null 2>&1
HR5="$(hdoc PROJ-9520-N1b-pred-RESUME.md '> **Writes:** scripts/h20b.sh')"
dh13="$tmp/h13"; mk_stub "$dh13" 1 alive "PROJ-9520-N1b-pred"
hlaunch "$dh13" PROJ-9520-N1b-pred "$HR5" N1b >/dev/null 2>&1; h13rc=$?
age_by 7200 "$(hrow scripts/h20a.sh)"
check "8725x an aborted RESUME launch (exit 2) leaves the re-pointed row on the RESUME doc" "$h13rc|$(cut -f3 "$(hrow scripts/h20a.sh)")" "2|$HR5"
check "8725y ... and it reads alive past the grace on the RESUME clause" "$(hp alive --repo "$REPO" scripts/h20a.sh)" "alive"
HW="$(hdoc PROJ-9522-N1-w.md '> **Writes:** scripts/h22.sh')"
dh14="$tmp/h14"; mk_stub "$dh14" 1 dying "PROJ-9522-N1-w"
hlaunch "$dh14" PROJ-9522-N1-w "$HW" N1 >/dev/null 2>&1; h14rc=$?
age_by 7200 "$(hrow scripts/h22.sh)"
check "8725z a launch that fails after the seed keeps its row, dead past the grace with no lock held" "$([ "$h14rc" -ne 0 ] && echo failed)|$(hp alive --repo "$REPO" scripts/h22.sh)" "failed|dead"

HX="$(hdoc PROJ-9530-N1-x.md '> **Writes:** scripts/h30.sh')"
printf 'import sys\nsys.exit(1)\n' > "$tmp/holds-stub-fault.py"
printf 'import sys\nsys.stderr.write("holds: scripts/h30.sh is held by PROJ-1 (x, brief)\\n")\nsys.exit(1)\n' > "$tmp/holds-stub-refuse.py"
printf 'open(%s, "w").write("called")\n' "'$tmp/holds-stub-called'" > "$tmp/holds-stub-mark.py"
dh15="$tmp/h15"; mk_stub "$dh15" 1 alive "PROJ-9530-N1-x"
h15out="$(HEADED_ARM_HOLDS_PY="$tmp/holds-stub-fault.py" hlaunch "$dh15" PROJ-9530-N1-x "$HX" N1 2>&1)"; h15rc=$?
check "8725aa a holds.py exiting 1 with no holds: line (a crash) warns and launches" "$h15rc" "0"
contains "8725ab ... and says so" "$h15out" "WARN holds seed"
dh16="$tmp/h16"; mk_stub "$dh16" 1 alive "PROJ-9530-N1-x"
HEADED_ARM_HOLDS_PY="$tmp/holds-stub-refuse.py" hlaunch "$dh16" PROJ-9530-N1-x "$HX" N1 >/dev/null 2>&1; h16rc=$?
check "8725ac a holds.py exiting 1 with a holds: line refuses (exit 2)" "$h16rc" "2"
dh17="$tmp/h17"; mk_stub "$dh17" 1 alive "PROJ-9530-N1-x"
WRITE_HOLD_OK=1 HEADED_ARM_HOLDS_PY="$tmp/holds-stub-refuse.py" hlaunch "$dh17" PROJ-9530-N1-x "$HX" N1 >/dev/null 2>&1; h17rc=$?
check "8725ad WRITE_HOLD_OK=1: the same overlap warns and launches" "$h17rc" "0"
dh17z="$tmp/h17z"; mk_stub "$dh17z" 1 alive "PROJ-9530-N1-x"
WRITE_HOLD_OK=0 HEADED_ARM_HOLDS_PY="$tmp/holds-stub-refuse.py" hlaunch "$dh17z" PROJ-9530-N1-x "$HX" N1 >/dev/null 2>&1; h17zrc=$?
check "8725ad2 WRITE_HOLD_OK=0 is not the bypass: the overlap still refuses (exit 2)" "$h17zrc" "2"
mkdir -p "$HOME/.himmel/state/holds"; : > "$HOME/.himmel/state/holds/OFF"
dh18="$tmp/h18"; mk_stub "$dh18" 1 alive "PROJ-9530-N1-x"
HEADED_ARM_HOLDS_PY="$tmp/holds-stub-mark.py" hlaunch "$dh18" PROJ-9530-N1-x "$HX" N1 >/dev/null 2>&1; h18rc=$?
rm -f "$HOME/.himmel/state/holds/OFF"
check "8725ae OFF present: the seed still runs (S8: it claims only bucket files)" "$h18rc|$([ -e "$tmp/holds-stub-called" ] && echo called || echo none)" "0|called"
S8F="$HH/u/r/ZZS-9560-s8-shared.md"
hp claim --key ZZS-9560 --label N1 --doc "$(hdoc ZZS-9560-N1-s8h.md '# s8 holder')" --repo "$REPO" "$S8F" >/dev/null 2>&1
hp claim --key ZZS-9560 --label N1 --doc "$HH/u/r/ZZS-9560-N1-s8h.md" --repo "$REPO" scripts/s8-held.sh >/dev/null 2>&1
mkdir -p "$HOME/.himmel/state/holds"; : > "$HOME/.himmel/state/holds/OFF"
S8A="$(hdoc ZZS-9561-N1-s8a.md "> **Writes:** $S8F" '## Results (newest at the bottom)')"
ds8a="$tmp/s8a"; mk_stub "$ds8a" 1 alive "ZZS-9561-N1-s8a"
s8aout="$(hlaunch "$ds8a" ZZS-9561-N1-s8a "$S8A" N1 2>&1)"; s8arc=$?
check "S8a OFF present: a launch naming a bucket file another worker holds is refused (exit 2)" "$s8arc" "2"
contains "S8b ... the refusal says no grant exists for a path outside the repo" "$s8aout" "no grant exists for a path outside the repo"
contains "S8c ... and the brief gets the BLOCKED bullet" "$(tail -n 1 "$S8A")" "no grant exists for a path outside the repo"
S8B="$(hdoc ZZS-9562-N1-s8b.md '> **Writes:** scripts/s8-held.sh' '## Results (newest at the bottom)')"
ds8b="$tmp/s8b"; mk_stub "$ds8b" 1 alive "ZZS-9562-N1-s8b"
hlaunch "$ds8b" ZZS-9562-N1-s8b "$S8B" N1 >/dev/null 2>&1; s8brc=$?
check "S8d OFF present: a brief naming only a repo file another key holds launches" "$s8brc" "0"
ds8c="$tmp/s8c"; mk_stub "$ds8c" 1 alive "ZZS-9561-N1-s8a"
WRITE_HOLD_OK=1 hlaunch "$ds8c" ZZS-9561-N1-s8a "$S8A" N1 >/dev/null 2>&1; s8crc=$?
check "S8e control: WRITE_HOLD_OK=1 turns the bucket-file refusal into a warning" "$s8crc" "0"
rm -f "$HOME/.himmel/state/holds/OFF"
ds8d="$tmp/s8d"; mk_stub "$ds8d" 1 alive "ZZS-9562-N1-s8b"
hlaunch "$ds8d" ZZS-9562-N1-s8b "$S8B" N1 >/dev/null 2>&1; s8drc=$?
check "S8f control, OFF absent: a brief naming a repo file another key holds is still refused" "$s8drc" "2"
hrepo2="$tmp/hrepo2"; mkdir -p "$hrepo2" "$HOME/.himmel/state/holds"
: > "$HOME/.himmel/state/holds/${hrepo2//\//%2F}"
HY="$(hdoc PROJ-9531-N1-y.md '> **Writes:** scripts/h31.sh')"
dh19="$tmp/h19"; mk_stub "$dh19" 1 alive "PROJ-9531-N1-y"
h19out="$(hlaunch "$dh19" PROJ-9531-N1-y "$HY" N1 "$hrepo2" 2>&1)"; h19rc=$?
check "8725af an unreadable register: the seed exits 3, the launch goes ahead" "$h19rc" "0"
contains "8725ag ... warned" "$h19out" "WARN holds seed"
dh20="$tmp/h20"; mk_stub "$dh20" 1 alive "PROJ-9532-chief"
cat > "$dh20/konsole" <<KONSOLE_EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$dh20/record"
printf '%s\n' "\${HIMMEL_HOLD_KEY-unset}" > "$dh20/holdenv"
: > "$dh20/confirmable"
sleep 5
KONSOLE_EOF
chmod 755 "$dh20/konsole"
HZ="$(hdoc PROJ-9532-chief.md '> **Writes:** scripts/h32.sh')"
HANDOVER_DIR="$HH" HIMMEL_HOLD_KEY=PROJ-9532 HIMMEL_HOLD_DOC="$HZ" HIMMEL_HOLD_LABEL=N1 KONSOLE_CMD="$dh20/konsole" PGREP_CMD="$dh20/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$dh20/locks" HEADED_ARM_PROC="$dh20/proc" \
  bash "$SCRIPT" --role chief "PROJ-9532-chief" "$HZ" "$dh20/signal-never" "$PAST" "$dh20/log" >/dev/null 2>&1; h20rc=$?
wait_record "$dh20" || true
check "8725ah a chief launch seeds nothing and the child carries no key" "$h20rc|$([ -e "$(hrow scripts/h32.sh)" ] && echo row || echo none)|$(cat "$dh20/holdenv" 2>/dev/null)" "0|none|unset"

h_priv="$(grep -rlF "$tmp" "$HOME/.himmel/state/holds" 2>/dev/null | grep -c . || true)"
h_real="$(grep -rlF "$tmp" "$REAL_HOME/.himmel/state/holds" 2>/dev/null | grep -c . || true)"
check "8725ai the suite's rows are in the private register and none reached the real ~/.himmel/state/holds" "$([ "${h_priv:-0}" -gt 0 ] && echo private || echo none)|${h_real:-0}" "private|0"

GSCR="$tmp/guard-scratch"; mkdir -p "$GSCR"
glaunch() {
  local d="$1" n="$2"; shift 2
  ( unset UNGUARDED_LAUNCH_OK HIMMEL_LAUNCH_GUARD_WARNED; env "$@" KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" HEADED_ARM_REPO="${GREPO:-$GSCR}" \
      HEADED_ARM_LOCK_DIR="$d/locks" HEADED_ARM_PROC="$d/proc" bash "$SCRIPT" "$n" doc.md "$d/signal-never" "$PAST" "$d/log" ) 2>&1
}
dg1="$tmp/g1"; mk_stub "$dg1" 1 alive "PROJ-9026-g1"
gout1="$(glaunch "$dg1" PROJ-9026-g1 X=1)"; grc1=$?
settle
check "guard_refuses_scratch: rc 18" "$grc1" "18"
contains "guard_refuses_scratch: names the folder" "$gout1" "$GSCR does not load the himmel guard hooks (not a git work tree)"
contains "guard_refuses_scratch: names the opt-out" "$gout1" "UNGUARDED_LAUNCH_OK=1"
check "guard_refuses_scratch: konsole never called, no lock dir" "$([ -e "$dg1/record" ] && echo called || echo none)|$([ -e "$dg1/locks" ] && echo lock || echo none)" "none|none"

dg2="$tmp/g2"; mk_stub "$dg2" 1 alive
printf '#!/usr/bin/env bash\necho "$*" >> "%s/cli-record"\n' "$dg2" > "$dg2/claudecli"; chmod 755 "$dg2/claudecli"
gout2="$(glaunch "$dg2" PROJ-9026-g2 HEADED_ARM_HEADLESS=1 WORKER_SESSION_PROFILE_SETTINGS=/dev/null HEADED_ARM_CLAUDE_CLI="$dg2/claudecli")"; grc2=$?
contains "guard_refuses_headless: refusal text" "$gout2" "does not load the himmel guard hooks"
bg2=0; [ -e "$dg2/cli-record" ] && { bg2="$(grep -c -e "--bg" "$dg2/cli-record")"; true; }
check "guard_refuses_headless: rc 18, no --bg call" "$grc2|$bg2" "18|0"

dg3="$tmp/g3"; mk_stub "$dg3" 1 alive
gout3="$( unset UNGUARDED_LAUNCH_OK; KONSOLE_CMD="$dg3/konsole" PGREP_CMD="$dg3/pgrep" HEADED_ARM_REPO="$GSCR" HEADED_ARM_LOCK_DIR="$dg3/locks" HEADED_ARM_PROC="$dg3/proc" \
  bash "$SCRIPT" --dry-run PROJ-9026-g3 doc.md "$dg3/signal-never" "$PAST" "$dg3/log" 2>&1)"; grc3=$?
check "guard_refuses_dry_run: rc 18" "$grc3" "18"
not_contains "guard_refuses_dry_run: no would-exec report" "$gout3" "would exec"

GLUNA="$tmp/guard-luna"; mkdir -p "$GLUNA"; git -C "$GLUNA" init -q -b main; : > "$GLUNA/.single-writer"
dg4="$tmp/g4"; mk_stub "$dg4" 1 alive
gout4="$( unset UNGUARDED_LAUNCH_OK HIMMEL_LAUNCH_GUARD_WARNED; HANDOVER_DIR='' KONSOLE_CMD="$dg4/konsole" PGREP_CMD="$dg4/pgrep" HEADED_ARM_REPO="$GLUNA" HEADED_ARM_LOCK_DIR="$dg4/locks" HEADED_ARM_PROC="$dg4/proc" \
  bash "$SCRIPT" PROJ-9026-g4 doc.md "$dg4/signal-never" "$PAST" "$dg4/log" 2>&1)"; grc4=$?
check "guard_luna_no_handover_dir: rc 18" "$grc4" "18"
contains "guard_luna_no_handover_dir: refusal text" "$gout4" "does not load the himmel guard hooks"

dg5="$tmp/g5"; mk_stub "$dg5" 1 alive "PROJ-9026-g5"
gout5="$(glaunch "$dg5" PROJ-9026-g5 UNGUARDED_LAUNCH_OK=1)"; grc5=$?
wait_record "$dg5" || true
gwarn5="WARN unguarded launch of PROJ-9026-g5 in $GSCR (not a git work tree; UNGUARDED_LAUNCH_OK=1)"
check "guard_optout_warns_once: rc 0, konsole called" "$grc5|$([ -s "$dg5/record" ] && echo called || echo none)" "0|called"
check "guard_optout_warns_once: one WARN on stderr" "$(grep -cF -e "$gwarn5" <<< "$gout5")" "1"
check "guard_optout_warns_once: one WARN in the log" "$(grep -cF -e "$gwarn5" "$dg5/log" 2>/dev/null)" "1"

dg6="$tmp/g6"; mk_stub "$dg6" 1 alive "PROJ-9026-g6"
gout6="$(glaunch "$dg6" PROJ-9026-g6 UNGUARDED_LAUNCH_OK=1 HIMMEL_LAUNCH_GUARD_WARNED="$(cd -P "$GSCR" && pwd -P)")"; grc6=$?
wait_record "$dg6" || true
not_contains "guard_optout_marker_silences: no WARN" "$gout6" "WARN unguarded launch"
check "guard_optout_marker_silences: launch proceeds" "$grc6|$([ -s "$dg6/record" ] && echo called || echo none)" "0|called"

dg7="$tmp/g7"; mk_stub "$dg7" 1 alive
gout7="$(glaunch "$dg7" PROJ-9026-g7 HIMMEL_LAUNCH_GUARD_WARNED="$(cd -P "$GSCR" && pwd -P)")"; grc7=$?
contains "guard_marker_without_optout_still_refuses: refusal text" "$gout7" "does not load the himmel guard hooks"

GMISS="$tmp/guard-does-not-exist"
dg8="$tmp/g8"; mk_stub "$dg8" 1 alive
gout8="$(GREPO="$GMISS" glaunch "$dg8" PROJ-9026-g8 X=1)"; grc8=$?
settle
check "guard_unresolvable_folder: rc 18, no konsole call" "$grc8|$([ -e "$dg8/record" ] && echo called || echo none)" "18|none"
contains "guard_unresolvable_folder: names the reason" "$gout8" "folder cannot be resolved"
dg9="$tmp/g9"; mk_stub "$dg9" 1 alive
gout9="$(GREPO="$GMISS" glaunch "$dg9" PROJ-9026-g9 UNGUARDED_LAUNCH_OK=1)"; grc9=$?
gwarn9="WARN unguarded launch of PROJ-9026-g9 in $GMISS (folder cannot be resolved; UNGUARDED_LAUNCH_OK=1)"
check "guard_unresolvable_folder_optout: exactly one WARN naming the reason" "$(grep -cF -e "$gwarn9" <<< "$gout9")" "1"
check "guard_unresolvable_folder_optout: passes the guard, then the launch's own cd into REPO fails (rc 1), no konsole call" "$grc9|$([ -e "$dg9/record" ] && echo called || echo none)" "1|none"
check "guard_marker_without_optout_still_refuses: rc 18" "$grc7" "18"

GWT="$(cd "$HERE/../.." && pwd -P)"
dgc1="$tmp/gc1"; mk_stub "$dgc1" 1 alive "PROJ-9026-gc1"
goutc1="$(GREPO="$GWT" glaunch "$dgc1" PROJ-9026-gc1 X=1)"; grcc1=$?
wait_record "$dgc1" || true
check "guard_control_worktree_passes: rc 0, konsole called" "$grcc1|$([ -s "$dgc1/record" ] && echo called || echo none)" "0|called"
not_contains "guard_control_worktree_passes: no WARN" "$goutc1" "WARN unguarded launch"
not_contains "guard_control_worktree_passes: no refusal" "$goutc1" "refusing to launch"

GSTALE="$tmp/guard-stale-wt"
GOLDER="$(for r in refs/remotes/origin/main refs/heads/main HEAD; do git -C "$GWT" log -2 --format=%H "$r" -- .claude/settings.json 2>/dev/null && break; done | sed -n 2p)"
if [ -n "$GOLDER" ] && git -C "$GWT" worktree add -q --detach "$GSTALE" "$GOLDER" >/dev/null 2>&1; then
  trap 'git -C "$GWT" worktree remove --force "$GSTALE" >/dev/null 2>&1; rm -rf "$tmp"' EXIT
  dgc2="$tmp/gc2"; mk_stub "$dgc2" 1 alive "PROJ-9026-gc2"
  goutc2="$(GREPO="$GSTALE" glaunch "$dgc2" PROJ-9026-gc2 X=1)"; grcc2=$?
  wait_record "$dgc2" || true
  check "guard_control_stale_worktree_passes: rc 0, konsole called" "$grcc2|$([ -s "$dgc2/record" ] && echo called || echo none)" "0|called"
  not_contains "guard_control_stale_worktree_passes: no WARN" "$goutc2" "WARN unguarded launch"
else
  check "guard_control_stale_worktree_passes: fixture worktree created" "no" "yes"
fi

dgo="$tmp/go"; mk_stub "$dgo" 1 alive "PROJ-9026-go"
cat > "$dgo/konsole" <<KONSOLE_EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$dgo/record"
printf '%s\n' "\${PROMPT_TARGET_OK-absent}" > "$dgo/childenv-target"
printf '%s|%s\n' "\${UNGUARDED_LAUNCH_OK-absent}" "\${HIMMEL_LAUNCH_GUARD_WARNED-absent}" > "$dgo/childenv"
: > "$dgo/confirmable"
sleep 5
KONSOLE_EOF
chmod 755 "$dgo/konsole"
glaunch "$dgo" PROJ-9026-go UNGUARDED_LAUNCH_OK=1 HIMMEL_LAUNCH_GUARD_WARNED=/elsewhere PROMPT_TARGET_OK=1 >/dev/null; grcgo=$?
wait_record "$dgo" || true
n=0; while [ ! -s "$dgo/childenv" ] && [ "$n" -lt 40 ]; do sleep 0.05; n=$((n+1)); done
check "guard_optout_not_inherited: launch proceeds, child env carries neither name" "$grcgo|$(cat "$dgo/childenv" 2>/dev/null)" "0|absent|absent"
check "the launched command's environment has no PROMPT_TARGET_OK" "$(cat "$dgo/childenv-target" 2>/dev/null)" "absent"

lkblk="$tmp/lockdir-block.sh"
awk '/^if \[ -n "\$\{HEADED_ARM_LOCK_DIR:-\}" \]; then$/ { on = 1 } on { print } on && /^fi$/ { exit }' "$SCRIPT" > "$lkblk"
check "lock block extracted from headed-arm.sh" "$(grep -c 'LOCKDIR=' "$lkblk")" "3"
# shellcheck disable=SC2016
LK_PROG='eval "$LK_BLOCK"; printf "%s" "$LOCKDIR"'
lk_text="$(cat "$lkblk")"
lk_run() {
  env -u XDG_RUNTIME_DIR -u HEADED_ARM_LOCK_DIR LK_BLOCK="$lk_text" "$@" bash -c "$LK_PROG" "$SCRIPT"
}
mkdir -p "$tmp/lk-tmpA" "$tmp/lk-tmpB"
lk_a="$(lk_run TMPDIR="$tmp/lk-tmpA")"
lk_b="$(lk_run TMPDIR="$tmp/lk-tmpB")"
check "lock fallback: two different TMPDIRs give the same lock dir" "$lk_a" "$lk_b"
lk_want="$(bash -c '. "$1" && printf "%s/locks/himmel-headed-arm-locks.%s" "$(himmel_tmp_home_root)" "$(id -u)"' _ "$HERE/../lib/himmel-tmp.sh")"
check "lock fallback: the lock dir sits under the himmel home root, not TMPDIR" "$lk_a" "$lk_want"
check "lock fallback: XDG_RUNTIME_DIR still wins" "$(env -u HEADED_ARM_LOCK_DIR LK_BLOCK="$lk_text" XDG_RUNTIME_DIR="$tmp/lk-xdg" TMPDIR="$tmp/lk-tmpA" bash -c "$LK_PROG" "$SCRIPT")" "$tmp/lk-xdg/himmel-headed-arm-locks"
check "lock fallback: HEADED_ARM_LOCK_DIR still wins" "$(env -u XDG_RUNTIME_DIR LK_BLOCK="$lk_text" HEADED_ARM_LOCK_DIR="$tmp/lk-own" TMPDIR="$tmp/lk-tmpA" bash -c "$LK_PROG" "$SCRIPT")" "$tmp/lk-own"

BH_NAMES="HOME PATH TMPDIR HEADED_ARM_UNAME UNGUARDED_LAUNCH_OK HIMMELCTL_CACHE_DIR"
bh_env() {
  local -a kv=()
  local n
  for n in $BH_NAMES; do [ -z "${!n+x}" ] || kv+=("$n=${!n}"); done
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do kv+=("$1"); shift; done
  shift
  env -i "${kv[@]}" "$@"
}
bh_tree() {
  local d="$1"
  mkdir -p "$d/bare" "$d/lib"
  cp "$SCRIPT" "$d/bare/headed-arm.sh"
  cp "$HERE/../lib/chief-context.sh" "$HERE/../lib/prim.sh" "$HERE/../lib/claude-version.sh" "$d/lib/"
  cp "$HERE/../lib/go-gate.sh" "$d/lib/"
  fixture_profiles "$d"
  mk_stub "$d" 1 alive "$2"
  mv "$d/lib/fleet-launch.sh" "$d/lib/fleet-launch-real.sh"
  # shellcheck disable=SC2016  # deliberately unexpanded: written literally, evaluated when headed-arm.sh sources it.
  printf '%s\n' '_bh_lib="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"' '. "$_bh_lib/fleet-launch-real.sh"' \
    'fleet_launch_prepare() { FLEET_LAUNCH_MANAGED=true; }' \
    'fleet_launch_commit() { printf "[%s]\n" "$*" >> "$_bh_lib/../commit-args"; }' \
    'fleet_launch_outcome() { :; }' 'fleet_launch_finish() { :; }' 'fleet_launch_release() { :; }' > "$d/lib/fleet-launch.sh"
}
bh_run() {
  local d="$1" name="$2"
  shift 2
  bh_rc=0
  bh_out="$(bh_env "$@" KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_LOCK_DIR="$d/locks" \
    HEADED_ARM_PROC="$d/proc" -- bash "$d/bare/headed-arm.sh" "$name" "doc-$name.md" "$d/signal-never" "$PAST" "$d/log" 2>&1)" || bh_rc=$?
  wait_record "$d" || true
}
bh_commit() { cat "$1/commit-args" 2>/dev/null || echo MISSING; }
bh="$tmp/bh"
if [ -r /proc/self/environ ]; then
  bh_tree "$bh/one" HIMMEL-bh1; bh_run "$bh/one" HIMMEL-bh1 HEADED_ARM_BRAKE_OFF=1
  [ "$bh_rc" -eq 0 ] || echo "  BH1 arm said: $(printf '%s' "$bh_out" | tail -c 600)"
  check "BH1 HEADED_ARM_BRAKE_OFF=1: the headed launch exits 0" "$bh_rc" 0
  check "BH1 HEADED_ARM_BRAKE_OFF=1: the managed commit gets --brake-off" "$(bh_commit "$bh/one")" "[--brake-off]"
  not_contains "BH1 HEADED_ARM_BRAKE_OFF=1: no refusal line" "$bh_out" "HEADED_ARM_BRAKE_OFF not honoured"
  check "BH2 the konsole command never inherits HEADED_ARM_BRAKE_OFF" "$(cat "$bh/one/konsole-env" 2>/dev/null || echo MISSING)" ""
  for bh_v in yes ''; do
    bh_tree "$bh/v$bh_v" "HIMMEL-bh1v$bh_v"; bh_run "$bh/v$bh_v" "HIMMEL-bh1v$bh_v" "HEADED_ARM_BRAKE_OFF=$bh_v"
    check "BH1 (regression guard) HEADED_ARM_BRAKE_OFF='$bh_v': the managed commit gets no --brake-off" "$(bh_commit "$bh/v$bh_v")" "[]"
  done
  bh_tree "$bh/none" HIMMEL-bh1none; bh_run "$bh/none" HIMMEL-bh1none
  check "BH1 (regression guard) no HEADED_ARM_BRAKE_OFF: the managed commit gets no --brake-off" "$(bh_commit "$bh/none")" "[]"
  not_contains "BH1 (regression guard) no HEADED_ARM_BRAKE_OFF: no refusal line" "$bh_out" "HEADED_ARM_BRAKE_OFF"
  d_bhh="$bh/headless"; bh_tree "$d_bhh" HIMMEL-bh1h
  printf '{}\n' > "$d_bhh/settings.json"
  cat > "$d_bhh/cli" <<CLI_EOF
#!/usr/bin/env bash
case "\$1" in
  --version) echo "2.1.296 (Claude Code)" ;;
  agents) if [ -e "$d_bhh/launched" ]; then echo '[{"name":"HIMMEL-bh1h","pid":4242}]'; else echo '[]'; fi ;;
  --bg) : > "$d_bhh/launched" ;;
esac
exit 0
CLI_EOF
  chmod 755 "$d_bhh/cli"
  bh_run "$d_bhh" HIMMEL-bh1h HEADED_ARM_BRAKE_OFF=1 HEADED_ARM_HEADLESS=1 WORKER_SESSION_PROFILE_SETTINGS="$d_bhh/settings.json" \
    HEADED_ARM_CLAUDE_CLI="$d_bhh/cli" HEADED_ARM_LAUNCHER="$d_bhh/cli"
  check "BH1 (regression guard) a headless launch: the commit gets no --brake-off" "$(bh_commit "$d_bhh")" "[]"
  for bh_m in CLAUDECODE=1 CLAUDE_CODE_ENTRYPOINT=cli; do
    bh_tree "$bh/m${bh_m%%=*}" "HIMMEL-bh3${bh_m%%=*}"; bh_run "$bh/m${bh_m%%=*}" "HIMMEL-bh3${bh_m%%=*}" HEADED_ARM_BRAKE_OFF=1 "$bh_m"
    check "BH3 HEADED_ARM_BRAKE_OFF=1 beside ${bh_m%%=*}: the commit gets no --brake-off" "$(bh_commit "$bh/m${bh_m%%=*}")" "[]"
    contains "BH3 HEADED_ARM_BRAKE_OFF=1 beside ${bh_m%%=*}: stderr names HEADED_ARM_BRAKE_OFF" "$bh_out" "HEADED_ARM_BRAKE_OFF not honoured"
  done
  bh_tree "$bh/leg" HIMMEL-bh3leg; bh_run "$bh/leg" HIMMEL-bh3leg HEADED_ARM_BRAKE_OFF=1 HIMMEL_CONSOLE_LEG=1
  check "BH3 HEADED_ARM_BRAKE_OFF=1 beside the launcher's own HIMMEL_CONSOLE_LEG only: the commit still lifts" "$(bh_commit "$bh/leg")" "[--brake-off]"
  bh_tree "$bh/noguard" HIMMEL-bh4; rm -f "$bh/noguard/lib/chokepoint-seam-guard.sh"
  bh_run "$bh/noguard" HIMMEL-bh4 HEADED_ARM_BRAKE_OFF=1
  check "BH4 no guard library: the launch still arms" "$bh_rc" 0
  check "BH4 no guard library: the commit gets no --brake-off" "$(bh_commit "$bh/noguard")" "[]"
  contains "BH4 no guard library: stderr names HEADED_ARM_BRAKE_OFF" "$bh_out" "HEADED_ARM_BRAKE_OFF not honoured"
  bh_tree "$bh/noguard2" HIMMEL-bh4b; rm -f "$bh/noguard2/lib/chokepoint-seam-guard.sh"
  bh_run "$bh/noguard2" HIMMEL-bh4b
  check "BH4 (regression guard) no guard library, no name: the launch arms" "$bh_rc" 0
  check "BH4 (regression guard) no guard library, no name: the commit is called as before" "$(bh_commit "$bh/noguard2")" "[]"
else
  bh_tree "$bh/noproc" HIMMEL-bhnp; bh_run "$bh/noproc" HIMMEL-bhnp HEADED_ARM_BRAKE_OFF=1
  check "BH no /proc: the managed commit gets no --brake-off" "$(bh_commit "$bh/noproc")" "[]"
  contains "BH no /proc: stderr names HEADED_ARM_BRAKE_OFF" "$bh_out" "HEADED_ARM_BRAKE_OFF not honoured"
  echo "SKIP - BH1 to BH4 lift rows: this host has no /proc, where the hop drops the lift by design"
fi
bf_lib() {
  mkdir -p "$1"
  cp "$HERE/../lib/fleet-launch.sh" "$1/"
  printf '%s\n' 'import sys' 'sys.exit(0)' > "$1/fleet_runtime.py"
}
bf_call() {
  local lib="$1"
  local -a kv=()
  shift
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do kv+=("$1"); shift; done
  shift
  bf_rc=0
  # shellcheck disable=SC2016  # $1 and $@ belong to the bash -c body
  bh_env FLEET_LAUNCH_MANAGED=true FLEET_LAUNCH_NAME=PROJ-12223-N1-bf FLEET_LAUNCH_ATTEMPT=bf-attempt HIMMEL_CONSOLE_LEG=1 \
    ${kv[@]+"${kv[@]}"} -- bash -c '. "$1"; shift; fleet_launch_commit "$@"' _ "$lib/fleet-launch.sh" "$@" >/dev/null 2>&1 || bf_rc=$?
}
bf1="$tmp/bf1"; bf_lib "$bf1/lib"
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' \
  'printf "cap=%s leg=%s\n" "${CADENCE_USAGE_BURST_CAP-<unset>}" "${HIMMEL_CONSOLE_LEG-<unset>}" >> "$BF_STATE/rec"' 'echo PROCEED' > "$bf1/lib/usage-preflight.sh"
bf_call "$bf1/lib" BF_STATE="$bf1" -- --brake-off
check "BF1 fleet_launch_commit --brake-off returns 0" "$bf_rc" 0
bf_call "$bf1/lib" BF_STATE="$bf1" --
check "BF1 the commit preflight: the off value and no launcher marker with --brake-off; neither without" \
  "$(printf '%s\n' 'cap=off leg=<unset>' 'cap=<unset> leg=1')" "$(cat "$bf1/rec" 2>/dev/null)"
check "BF1 fleet-launch.sh names HIMMEL_CONSOLE_LEG on one line only" "$(grep -c HIMMEL_CONSOLE_LEG "$HERE/../lib/fleet-launch.sh")" 1
if [ -r /proc/self/environ ]; then
  # shellcheck disable=SC2016  # $1 and $$ belong to the bash -c body
  bf1_own="$(env -i PATH="$PATH" HIMMEL_CONSOLE_LEG=1 HEADED_ARM_BRAKE_OFF=1 bash -c '. "$1/chokepoint-seam-guard.sh"; . "$1/fleet-launch.sh"
    r() { if fleet_brake_hop_clean "/proc/$$/environ"; then printf keep; else printf drop; fi; }
    fleet_brake_lift_env; printf "%s %s " "${FLEET_BRAKE_LIFT_ENV[1]}" "${FLEET_BRAKE_LIFT_ENV[2]}"; r
    FLEET_BRAKE_LIFT_OWN_MARKER=BF_OWN_MARKER
    fleet_brake_lift_env; printf " %s %s " "${FLEET_BRAKE_LIFT_ENV[1]}" "${FLEET_BRAKE_LIFT_ENV[2]}"; r' _ "$HERE/../lib" 2>&1)"
  check "BF1 the recipe and the hop's filter both follow FLEET_BRAKE_LIFT_OWN_MARKER" \
    "-u HIMMEL_CONSOLE_LEG keep -u BF_OWN_MARKER drop" "$bf1_own"
  # shellcheck disable=SC2016  # $1 and $2 belong to the bash -c body
  check "BF1 the hop's check refuses an environ file outside /proc" \
    "drop" "$(bash -c '. "$1/chokepoint-seam-guard.sh"; . "$1/fleet-launch.sh"; printf "HEADED_ARM_BRAKE_OFF=1\0" > "$2"; if fleet_brake_hop_clean "$2"; then echo keep; else echo drop; fi' _ "$HERE/../lib" "$bf1/environ")"
else
  echo "SKIP - BF1 own-marker rows: the hop reads /proc, which this host does not have"
fi
if [ -r /proc/self/environ ]; then
  eval "$(sed -n '/^mk_guard_probe() {$/,/^}$/p' "$HERE/chief-kit/tests/testlib-headed-arm-worker.sh")"
  for bf2 in lift claudecode; do
    bf_lib "$tmp/bf2-$bf2/lib"
    mk_guard_probe "$tmp/bf2-$bf2/lib/usage-preflight.sh" "$tmp/bf2-$bf2/probe" "$HERE/../lib/chokepoint-seam-guard.sh" "$HERE/../chokepoints.json"
  done
  bf_call "$tmp/bf2-lift/lib" -- --brake-off
  check "BF2 --brake-off under the real guard: the commit returns 0" "$bf_rc" 0
  check "BF2 ... the guard allowed the call" "$(cat "$tmp/bf2-lift/probe/verdict" 2>/dev/null)" 0
  check "BF2 ... the probe's own environ held CADENCE_USAGE_BURST_CAP=off" "$(tr '\0' '\n' < "$tmp/bf2-lift/probe/environ" 2>/dev/null | grep -cx 'CADENCE_USAGE_BURST_CAP=off')" 1
  check "BF2 ... and its control verdict (plus HIMMEL_CONSOLE_LEG) is 96" "$(cat "$tmp/bf2-lift/probe/control" 2>/dev/null)" 96
  bf_call "$tmp/bf2-claudecode/lib" CLAUDECODE=1 -- --brake-off
  check "BF2 --brake-off beside CLAUDECODE=1: the guard refuses the call" "$(cat "$tmp/bf2-claudecode/probe/verdict" 2>/dev/null)" 96
  check "BF2 --brake-off beside CLAUDECODE=1: the commit returns 10" "$bf_rc" 10
else
  echo "SKIP - BF2: the guard probe reads /proc, which this host does not have"
fi
bf3="$tmp/bf3"; bf_lib "$bf3/lib"
printf '%s\n' '#!/usr/bin/env bash' 'echo "usage-preflight.sh: refusing" >&2' 'exit 96' > "$bf3/lib/usage-preflight.sh"
bf_call "$bf3/lib" --
check "BF3 (regression guard) a commit preflight exit 96 returns 10" "$bf_rc" 10

CS_KIT="$(cd -P "$HERE" && pwd -P)"
CS_BASH=""
for _b in /usr/bin/bash /bin/bash; do [ -x "$_b" ] && { CS_BASH="$_b"; break; }; done
cs_fixture() {
  local d="$1" ctl="${2:-cpuset cpu io memory pids}"
  mkdir -p "$d/cg/user.slice/user-$UID.slice/user@$UID.service"
  printf '%s\n' "$ctl" > "$d/cg/user.slice/user-$UID.slice/user@$UID.service/cgroup.controllers"
  printf '#!%s\nexit 0\n' "$CS_BASH" > "$d/busctl"
  # shellcheck disable=SC2016  # the stub's $ expands when the stub runs
  printf '#!%s\nwhile [ "${1:-}" = -k ]; do shift 3; done\nexec "$@"\n' "$CS_BASH" > "$d/timeout"
  chmod 755 "$d/busctl" "$d/timeout"
  printf '# t\n\n## Results\n\n' > "$d/doc.md"
}
cs_run() {
  local d="$1"; shift
  local -a kv=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do kv+=("$1"); shift; done
  shift
  env -u HEADED_ARM_CPUSLICE -u WORKER_SESSION_PROFILE_NO_SETTING_SOURCES \
    HEADED_ARM_BUSCTL="$d/busctl" HEADED_ARM_TIMEOUT="$d/timeout" HEADED_ARM_CGROUP_ROOT="$d/cg" \
    KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d/proc" HEADED_ARM_LOCK_DIR="$d/locks" \
    ${kv[@]+"${kv[@]}"} "$@"
}
cs_tree() {
  local t="$1" e b
  mkdir -p "$t/scripts/handover"
  for e in "$HERE/.."/* "$HERE/../.."/.[!.]*; do b="${e##*/}"; [ "$b" = scripts ] || [ -e "$t/$b" ] || ln -s "$e" "$t/$b"; done
  for e in "$HERE/.."/*; do b="${e##*/}"; [ "$b" = handover ] || ln -s "$e" "$t/scripts/$b"; done
  for e in "$HERE"/*; do b="${e##*/}"; case "$b" in headed-arm.sh|arm-resume.sh|fleet-slice-exec.sh) ;; *) ln -s "$e" "$t/scripts/handover/$b" ;; esac; done
  cp "$HERE/headed-arm.sh" "$t/scripts/handover/headed-arm.sh"
  [ -e "$HERE/arm-resume.sh" ] && cp "$HERE/arm-resume.sh" "$t/scripts/handover/arm-resume.sh"
  if [ "${2:-}" = with-wrapper ] && [ -e "$HERE/fleet-slice-exec.sh" ]; then cp "$HERE/fleet-slice-exec.sh" "$t/scripts/handover/fleet-slice-exec.sh"; fi
  return 0
}

d="$tmp/cs1"; mk_stub "$d" 1 alive HIMMEL-cs1; cs_fixture "$d"
out=$(cs_run "$d" -- bash "$SCRIPT" --dry-run HIMMEL-cs1 "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" 2>&1) || true
contains "cs1 dry-run prints cpuslice=on" "$out" "headed-arm: cpuslice=on"
cs_run "$d" -- bash "$SCRIPT" HIMMEL-cs1 "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" >/dev/null 2>&1; wait_record "$d" || true
rec="$(cat "$d/record" 2>/dev/null)"
contains "cs1 the konsole -e argv starts with the wrapper prefix" "$rec" "-e $CS_BASH -p $CS_KIT/fleet-slice-exec.sh $d/busctl $d/timeout $d/log -- env -u"

d="$tmp/cs2"; mk_stub "$d" 1 alive HIMMEL-cs2; cs_fixture "$d"
cs_run "$d" -- bash "$SCRIPT" --role chief HIMMEL-cs2 "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" >/dev/null 2>&1; wait_record "$d" || true
contains "cs2 a chief arm gets the wrapper prefix" "$(cat "$d/record" 2>/dev/null)" "-e $CS_BASH -p $CS_KIT/fleet-slice-exec.sh $d/busctl $d/timeout $d/log -- env -u"
d="$tmp/cs2r"; mk_stub "$d" 1 alive HIMMEL-cs2r; cs_fixture "$d"
cs_run "$d" HEADED_ARM_RECORDER=1 -- bash "$SCRIPT" HIMMEL-cs2r "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" >/dev/null 2>&1; wait_record "$d" || true
rec="$(cat "$d/record" 2>/dev/null)"
contains "cs2 the recorder branch has the prefix ahead of env ... script" "$rec" "-e $CS_BASH -p $CS_KIT/fleet-slice-exec.sh $d/busctl $d/timeout $d/log -- env -u"
contains "cs2 the recorder branch still runs script" "$rec" "script -q -a -f"

cs_noted() {
  local tag="$1" reason="$2" script="$3" dd; shift 3
  dd="$tmp/cs4-$tag"; mk_stub "$dd" 1 alive "HIMMEL-cs4-$tag"; cs_fixture "$dd"
  d="$dd"
  local o rc=0 dr
  dr=$(cs_run "$dd" "$@" -- bash "$script" --dry-run "HIMMEL-cs4-$tag" "$dd/doc.md" "$dd/signal-never" "$PAST" "$dd/log" 2>&1) || true
  contains "cs4 $tag dry-run prints cpuslice=off:$reason" "$dr" "headed-arm: cpuslice=off:$reason"
  o=$(cs_run "$dd" "$@" -- bash "$script" "HIMMEL-cs4-$tag" "$dd/doc.md" "$dd/signal-never" "$PAST" "$dd/log" 2>&1) || rc=$?
  wait_record "$dd" || true
  check "cs4 $tag exit 0" "$rc" 0
  check "cs4 $tag konsole launched" "$([ -s "$dd/record" ] && echo yes || echo no)" yes
  contains "cs4 $tag WARN on stdout" "$o" "headed-arm: WARN CPU slice NOT applied for HIMMEL-cs4-$tag ($reason) - launching unthrottled"
  contains "cs4 $tag WARN in the log" "$(cat "$dd/log" 2>/dev/null)" "WARN CPU slice NOT applied for HIMMEL-cs4-$tag ($reason) - launching unthrottled"
  check "cs4 $tag exactly one bullet" "$(grep -c "cpuslice=FAIL:$reason" "$dd/doc.md" 2>/dev/null)" 1
  not_contains "cs4 $tag the argv has no prefix" "$(cat "$dd/record" 2>/dev/null)" "fleet-slice-exec.sh"
}
cs_noted nobusctl "no busctl" "$SCRIPT" HEADED_ARM_BUSCTL="$tmp/does-not-exist"
cs_noted notimeout "no timeout" "$SCRIPT" HEADED_ARM_TIMEOUT="$tmp/does-not-exist"
cs_tree "$tmp/cs4-tree"
cs_noted nowrapper "no wrapper" "$tmp/cs4-tree/scripts/handover/headed-arm.sh"
cs_noted nocpu "cpu not delegated" "$SCRIPT" HEADED_ARM_CGROUP_ROOT="$tmp/cs4-empty-cg"
d="$tmp/cs4-dedup"; mk_stub "$d" 0 alive HIMMEL-cs4-dedup; cs_fixture "$d"
o=$(cs_run "$d" HEADED_ARM_BUSCTL="$tmp/does-not-exist" -- bash "$SCRIPT" HIMMEL-cs4-dedup "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" 2>&1) || true
not_contains "cs4 dedup hit: no WARN on stdout" "$o" "CPU slice NOT applied"
not_contains "cs4 dedup hit: no WARN in the log" "$(cat "$d/log" 2>/dev/null)" "CPU slice NOT applied"
check "cs4 dedup hit: no bullet" "$(grep -c 'cpuslice=FAIL' "$d/doc.md" 2>/dev/null)" 0
d="$tmp/cs4-paused"; mk_stub "$d" 1 alive HIMMEL-cs4-paused; cs_fixture "$d"
cs_tree "$d/tree" with-wrapper
rm -f "$d/tree/scripts/lib"
mkdir -p "$d/tree/scripts/lib"
for _e in "$HERE/../lib"/*; do ln -s "$_e" "$d/tree/scripts/lib/${_e##*/}"; done
rm -f "$d/tree/scripts/lib/fleet-launch.sh"
printf '%s\n' '. "'"$HERE"'/../lib/fleet-launch.sh"' 'fleet_launch_commit() { return 10; }' > "$d/tree/scripts/lib/fleet-launch.sh"
o=$(cs_run "$d" HEADED_ARM_BUSCTL="$tmp/does-not-exist" -- bash "$d/tree/scripts/handover/headed-arm.sh" HIMMEL-cs4-paused "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" 2>&1); rc=$?
check "cs4 fleet-paused: the arm exits 10" "$rc" 10
not_contains "cs4 fleet-paused: no WARN on stdout" "$o" "CPU slice NOT applied"
check "cs4 fleet-paused: no bullet" "$(grep -c 'cpuslice=FAIL' "$d/doc.md" 2>/dev/null)" 0
check "cs4 fleet-paused: the arm refused before konsole" "$([ -s "$d/record" ] && echo launched || echo refused)" refused

cs_note_early() {
  # shellcheck disable=SC2016  # the inserted line's $ expands when the mutant runs
  sed -e 's/^if \[ "\$DRY_RUN" -eq 1 \]; then$/[ -z "$_cs_reason" ] || _cs_note\n&/' "$1" > "$1.new" && mv "$1.new" "$1"
}
d="$tmp/cs4-mut-dedup"; mk_stub "$d" 0 alive HIMMEL-cs4-mdedup; cs_fixture "$d"
cs_tree "$d/tree" with-wrapper; cs_note_early "$d/tree/scripts/handover/headed-arm.sh"
o=$(cs_run "$d" HEADED_ARM_BUSCTL="$tmp/does-not-exist" -- bash "$d/tree/scripts/handover/headed-arm.sh" HIMMEL-cs4-mdedup "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" 2>&1) || true
contains "cs4 mutation: the note before the dedup check shows on a dedup hit (the CONTROL row would be RED)" "$o" "CPU slice NOT applied"
d="$tmp/cs4-mut-paused"; mk_stub "$d" 1 alive HIMMEL-cs4-mpaused; cs_fixture "$d"
cs_tree "$d/tree" with-wrapper; cs_note_early "$d/tree/scripts/handover/headed-arm.sh"
rm -f "$d/tree/scripts/lib"; mkdir -p "$d/tree/scripts/lib"
for _e in "$HERE/../lib"/*; do ln -s "$_e" "$d/tree/scripts/lib/${_e##*/}"; done
rm -f "$d/tree/scripts/lib/fleet-launch.sh"
printf '%s\n' '. "'"$HERE"'/../lib/fleet-launch.sh"' 'fleet_launch_commit() { return 10; }' > "$d/tree/scripts/lib/fleet-launch.sh"
o=$(cs_run "$d" HEADED_ARM_BUSCTL="$tmp/does-not-exist" -- bash "$d/tree/scripts/handover/headed-arm.sh" HIMMEL-cs4-mpaused "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" 2>&1) || true
contains "cs4 mutation: the note before the commit shows on a fleet-paused arm (the CONTROL row would be RED)" "$o" "CPU slice NOT applied"

cs_row5() {
  local script="$1" tag="$2" bad=0 a b v dd
  dd="$tmp/cs5-$tag"
  for v in darwin headless; do
    mk_stub "$dd-$v" 1 alive "HIMMEL-cs5-$v"; cs_fixture "$dd-$v"
    printf '#!%s\nexit 0\n' "$CS_BASH" > "$dd-$v/cli"; chmod 755 "$dd-$v/cli"; printf '{}\n' > "$dd-$v/settings.json"
    local -a kv=()
    [ "$v" = darwin ] && kv=(HEADED_ARM_UNAME=Darwin)
    [ "$v" = headless ] && kv=(HEADED_ARM_HEADLESS=1 WORKER_SESSION_PROFILE_SETTINGS="$dd-$v/settings.json" HEADED_ARM_CLAUDE_CLI="$dd-$v/cli" HEADED_ARM_LAUNCHER="$dd-$v/cli")
    a=$(cs_run "$dd-$v" "${kv[@]}" -- bash "$script" --dry-run "HIMMEL-cs5-$v" "$dd-$v/doc.md" "$dd-$v/signal-never" "$PAST" "$dd-$v/log" 2>&1; echo "rc=$?")
    b=$(cs_run "$dd-$v" "${kv[@]}" HEADED_ARM_CPUSLICE=off -- bash "$script" --dry-run "HIMMEL-cs5-$v" "$dd-$v/doc.md" "$dd-$v/signal-never" "$PAST" "$dd-$v/log" 2>&1; echo "rc=$?")
    a=$(printf '%s\n' "$a" | sed 's/session\.[A-Za-z0-9]*/session.X/'); b=$(printf '%s\n' "$b" | sed 's/session\.[A-Za-z0-9]*/session.X/')
    [ "$a" = "$b" ] || bad=1
    case "$a" in *cpuslice*|*"CPU slice"*) bad=1 ;; esac
    if [ "$v" = darwin ]; then
      cs_run "$dd-$v" "${kv[@]}" -- bash "$script" "HIMMEL-cs5-$v" "$dd-$v/doc.md" "$dd-$v/signal-never" "$PAST" "$dd-$v/log" >/dev/null 2>&1; wait_record "$dd-$v" || true
      case "$(cat "$dd-$v/record" 2>/dev/null)" in *fleet-slice-exec*|'') bad=1 ;; esac
    fi
  done
  return "$bad"
}
if cs_row5 "$SCRIPT" real; then echo "ok - cs5 the macOS shim and --headless are silent and byte-equal to the off-switch run"; else echo "FAIL - cs5 the macOS shim or --headless changed the dry run or the launch argv"; fails=$((fails+1)); fi
d="$tmp/cs5-off"; mk_stub "$d" 1 alive HIMMEL-cs5-off; cs_fixture "$d"
o=$(cs_run "$d" HEADED_ARM_CPUSLICE=off -- bash "$SCRIPT" --dry-run HIMMEL-cs5-off "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" 2>&1)
not_contains "cs5 the off switch on Linux prints no cpuslice line" "$o" "cpuslice"
cs_run "$d" HEADED_ARM_CPUSLICE=off -- bash "$SCRIPT" HIMMEL-cs5-off "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" >/dev/null 2>&1; wait_record "$d" || true
not_contains "cs5 the off switch on Linux launches with no prefix" "$(cat "$d/record" 2>/dev/null)" "fleet-slice-exec"
for _m in platform headless; do
  cs_tree "$tmp/cs5-mut-$_m"
  sed -e "/_cs_silent=$_m/d" "$tmp/cs5-mut-$_m/scripts/handover/headed-arm.sh" > "$tmp/cs5-mut-$_m/mut.new" && mv "$tmp/cs5-mut-$_m/mut.new" "$tmp/cs5-mut-$_m/scripts/handover/headed-arm.sh"
  if cmp -s "$HERE/headed-arm.sh" "$tmp/cs5-mut-$_m/scripts/handover/headed-arm.sh"; then echo "FAIL - cs5 mutation $_m changed nothing"; fails=$((fails+1))
  elif cs_row5 "$tmp/cs5-mut-$_m/scripts/handover/headed-arm.sh" "mut-$_m"; then echo "FAIL - cs5 mutation: dropping the $_m condition did not turn the row RED"; fails=$((fails+1))
  else echo "ok - cs5 mutation: dropping the $_m condition turns the row RED"; fi
done

CS_SEAMS="$(sed -n 's/^CPUSLICE_SEAMS="\(.*\)"$/\1/p' "$SCRIPT" | head -n 1)"
# shellcheck disable=SC2086  # the list is words by design
check "cs7 D4 rule 2's list is four names in one named list" 4 "$(printf '%s\n' $CS_SEAMS | grep -c .)"
for _s in $CS_SEAMS; do
  d="$tmp/cs7-$_s"; mk_stub "$d" 1 alive "HIMMEL-cs7"; cs_fixture "$d"
  rc7=0
  cs7_unset=()
  for _o in $CS_SEAMS; do [ "$_o" = "$_s" ] || cs7_unset+=(-u "$_o"); done
  cs_run "$d" WORKER_SESSION_PROFILE_NO_SETTING_SOURCES=1 "$_s=$d/x" -- env "${cs7_unset[@]}" bash "$SCRIPT" HIMMEL-cs7 "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" >/dev/null 2>&1 || rc7=$?
  check "cs7 a consult refuses $_s: exit 2" "$rc7" 2
  check "cs7 a consult refuses $_s: no lock directory left" "$(find "$d/locks" -mindepth 1 2>/dev/null | wc -l | tr -d ' ')" 0
  check "cs7 a consult refuses $_s: konsole never invoked" "$([ -e "$d/record" ] && echo invoked || echo never)" never
done
d="$tmp/cs7-off"; mk_stub "$d" 1 alive HIMMEL-cs7off; cs_fixture "$d"
rc7=0
cs_run "$d" WORKER_SESSION_PROFILE_NO_SETTING_SOURCES=1 HEADED_ARM_CPUSLICE=off -- bash "$SCRIPT" HIMMEL-cs7off "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" >/dev/null 2>&1 || rc7=$?
wait_record "$d" || true
check "cs7 the off switch under a consult launches" "$rc7" 0
d="$tmp/cs7-shadow"; mk_stub "$d" 1 alive HIMMEL-cs7shadow; cs_fixture "$d"
mkdir -p "$d/shadow"
for _x in busctl timeout; do printf '#!/bin/sh\ntouch "%s/ran-%s"\n' "$d/shadow" "$_x" > "$d/shadow/$_x"; chmod 755 "$d/shadow/$_x"; done
rc7=0
env -u HEADED_ARM_CPUSLICE -u HEADED_ARM_BUSCTL -u HEADED_ARM_TIMEOUT HEADED_ARM_CGROUP_ROOT="$d/cg" PATH="$d/shadow:$PATH" KONSOLE_CMD="$d/konsole" PGREP_CMD="$d/pgrep" HEADED_ARM_REPO="$REPO" HEADED_ARM_PROC="$d/proc" HEADED_ARM_LOCK_DIR="$d/locks" \
  bash "$SCRIPT" HIMMEL-cs7shadow "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" >/dev/null 2>&1 || rc7=$?
wait_record "$d" || true
check "cs7 a PATH-shadowed busctl and timeout are never executed" "$(find "$d/shadow" -name 'ran-*' | wc -l | tr -d ' ')" 0
not_contains "cs7 a PATH-shadowed binary is never a command word in the launch argv" "$(cat "$d/record" 2>/dev/null)" " $d/shadow/"
if [ -x /usr/bin/busctl ] && [ -x /usr/bin/timeout ]; then
  contains "cs7 the wrapper is started by the fixed bash, busctl and timeout, not a PATH lookup" "$(cat "$d/record" 2>/dev/null)" "-e $CS_BASH -p $CS_KIT/fleet-slice-exec.sh /usr/bin/busctl /usr/bin/timeout "
fi

eval "$(grep -E '^FS_(CALL_MS|KILL_MS|POLLS|POLL_MS)=[0-9]+$' "$HERE/fleet-slice-exec.sh" 2>/dev/null)"
eval "$(grep -E '^FS_BUDGET_MS=' "$HERE/fleet-slice-exec.sh" 2>/dev/null)"
WIN_ITERS="$(sed -n 's/^SESSION_VISIBLE_RETRY_ITERS=\([0-9]*\)$/\1/p' "$SCRIPT" | head -n 1)"
WIN_SLEEP="$(sed -n 's/^SESSION_VISIBLE_RETRY_SLEEP=\([0-9.]*\)$/\1/p' "$SCRIPT" | head -n 1)"
WIN_MS="$(awk -v i="${WIN_ITERS:-0}" -v s="${WIN_SLEEP:-0}" 'BEGIN { printf "%d", i * s * 1000 + 300 }')"
check "window the wrapper names its pre-exec budget" yes "$([ -n "${FS_BUDGET_MS:-}" ] && echo yes || echo no)"
check "window the confirmation window (ITERS x SLEEP + 0.3 s = ${WIN_MS} ms) exceeds the wrapper's budget (${FS_BUDGET_MS:-unset} ms)" yes "$([ -n "${FS_BUDGET_MS:-}" ] && [ "$WIN_MS" -gt "${FS_BUDGET_MS:-999999}" ] && echo yes || echo no)"

rl_refusing_tree() {
  local t="$1" _e
  cs_tree "$t"
  rm -f "$t/scripts/lib"; mkdir -p "$t/scripts/lib"
  for _e in "$HERE/../lib"/*; do ln -s "$_e" "$t/scripts/lib/${_e##*/}"; done
  rm -f "$t/scripts/lib/fleet-launch.sh"
  printf '%s\n' '. "'"$HERE"'/../lib/fleet-launch.sh"' 'fleet_launch_commit() { return 10; }' > "$t/scripts/lib/fleet-launch.sh"
}
for rl_name in HIMMEL-rl1 PROJ-9002-N1; do
  d="$tmp/rl-$rl_name"; mk_stub "$d" 1 alive "$rl_name"; cs_fixture "$d"; rl_refusing_tree "$d/tree"
  rl_rc=0; cs_run "$d" -- bash "$d/tree/scripts/handover/headed-arm.sh" "$rl_name" "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" >/dev/null 2>&1 || rl_rc=$?
  check "rl $rl_name: a launch refused at preflight exits 10" "$rl_rc" 10
  check "rl $rl_name: the refused launch leaves no name claim" "$([ -e "$d/locks/$rl_name.lock" ] && echo held || echo released)" released
  rl_rc=0; cs_run "$d" -- bash "$SCRIPT" "$rl_name" "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" >/dev/null 2>&1 || rl_rc=$?
  check "rl $rl_name: the next normal launch of the same name succeeds, not rc 6" "$rl_rc" 0
  check "rl $rl_name: the next launch reached konsole" "$([ -s "$d/record" ] && echo yes || echo no)" yes
done
d="$tmp/rl-held"; mk_stub "$d" 1 alive HIMMEL-rlheld; cs_fixture "$d"; rl_refusing_tree "$d/tree"
mkdir -p "$d/locks/HIMMEL-rlheld.lock"; date +%s > "$d/locks/HIMMEL-rlheld.lock/acquired"; echo 1 > "$d/locks/HIMMEL-rlheld.lock/owner"
rl_rc=0; cs_run "$d" -- bash "$d/tree/scripts/handover/headed-arm.sh" HIMMEL-rlheld "$d/doc.md" "$d/signal-never" "$PAST" "$d/log" >/dev/null 2>&1 || rl_rc=$?
check "rl control: a second launch while another launch holds a fresh claim is still refused (rc 6)" "$rl_rc" 6
check "rl control: the refused second launch leaves the other launch's claim in place" "$([ -d "$d/locks/HIMMEL-rlheld.lock" ] && echo held || echo released)" held

[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILED"; exit 1; }
