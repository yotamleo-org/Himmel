#!/usr/bin/env bash
# Coverage for record-hook-integrity.sh's schema-v2 pin (anchor_ref
# / anchor / git_dir), its idempotent merge over an existing v2 record, its
# all-or-nothing fallback to the legacy v1 shape, and the per-session record
# lock (scripts/hooks/hook-integrity-lock.sh) it now holds across the
# read-merge-publish. House style follows test-hook-rewrite-integrity.sh:
# a real fixture repo, ok()/bad() counters, one summary line, `[ "$fail" -eq 0 ]`.
#
# Rows 1/2/4/5/6 exercise schema-v2 behaviour that does not exist in the legacy
# Recorder at all (it never wrote anchor_ref/anchor/git_dir, and
# never merged) — each would fail against that recorder simply because the
# keys/merge semantics it asserts on did not exist. Rows 9-12 exercise the
# lock, which the legacy recorder had no notion of at all: it wrote
# straight over $dest with no regard for any `$dest.lock` directory, so row 9
# and row 11 (expecting the record to be left UNTOUCHED while a lock is held)
# would fail against it — it would clobber the record every time regardless.
# Row 7/8 (staging + atomic-publish mechanics)
# exercise code paths whose failure mode is platform-specific (row 8 does
# not actually fail against the old recorder ON LINUX, since POSIX rename()
# is not gated by the target file's own permission bits; kept anyway as a regression guard for the new step).
#
# Rows 15-21 came out of the review panel on this branch and each one fails
# against the FIRST cut of the v2 recorder, not just against the legacy recorder:
# 15 the suite skipping on an in-repo file, 16 `rm -rf`-based reclaim letting
# two contenders both win, 17/18 `kill -0`'s EPERM being read as death (the JS
# twin reads it as ALIVE), 19/20 a swallowed owner-file write leaving an
# ownerless lock dir that wedges the record forever, 21 the recorder sourcing
# an unverified project-local guardrails/lib.sh.
#
# Rows 3 and 22 came out of the SECOND panel round, which found the same class
# still open one file over: the recorder sourced its lock lib unverified, and
# that lib lived in scripts/lib/, a directory nothing pins. The lib moved into
# scripts/hooks/ (pinned) and the recorder now compares it against the blob at
# $anchor_ref before the dot. Row 22 is the tamper direction; row 3 is the
# unresolvable-anchor direction; 22b is the tamper COMMITTED, so HEAD alone
# cannot certify it. Each asserts BOTH halves of the fix: the lib is not
# sourced (marker absent) AND the pin record is still written, lock-free and
# flagged `lock_unverified`. The second half matters as much as the first --
# the launcher fails OPEN on a missing record, so a recorder that simply exited
# on a verify failure would be a one-step off switch for the whole integrity
# system rather than a fix for it. Row 1c is the negative control on the flag.
#
# Row 24 came out of the THIRD panel round, on the fix rows 3/22/22b installed:
# the comparison itself was running the repository's own clean filter, so the
# check could be made to execute attacker-chosen code and to hash laundered
# bytes. It fails against every earlier cut of this branch.
#
# Row 3 used to assert that a no-origin repo got a legacy record with no
# further comment; it now also carries the refusal and the flag. The legacy v1
# shape is still WRITTEN when the anchor resolves but --git-common-dir
# canonicalization fails, and still READ (and replaced) when a legacy
# record is already on disk -- row 4 covers that, now from a planted legacy
# record rather than one this recorder produced.
set -uo pipefail

HOOKS_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HOOKS_DIR/../.." && pwd)"
RECORDER="$HOOKS_DIR/record-hook-integrity.sh"
LOCK_LIB="$REPO_ROOT/scripts/hooks/hook-integrity-lock.sh"
GUARDRAILS_LIB="$REPO_ROOT/scripts/guardrails/lib.sh"

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git not on PATH"; exit 0; }

require_in_repo() {
  [ -f "$1" ] && return 0
  printf 'FAIL: required in-repo file missing: %s\n' "$1" >&2
  printf '      This file is committed to this repo; its absence is a broken checkout or a\n' >&2
  printf '      stale path in this suite, not a reason to skip. Refusing to report green.\n' >&2
  exit 1
}
require_in_repo "$RECORDER"
require_in_repo "$LOCK_LIB"
require_in_repo "$GUARDRAILS_LIB"
[ -n "${HIMMEL_RECORD_TEST_PREFLIGHT_ONLY:-}" ] && exit 0

T="$(mktemp -d "${TMPDIR:-/tmp}/himmel-record-hook-integrity.XXXXXX")"
trap 'rm -rf "$T"' EXIT

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }

# shellcheck source=/dev/null
. "$LOCK_LIB"

new_fixture() {
  local name="$1" origin_branch="${2:-}" project origin
  project="$T/$name/project"
  mkdir -p "$project/scripts/hooks" "$project/scripts/guardrails"
  cp "$RECORDER" "$project/scripts/hooks/record-hook-integrity.sh"
  cp "$LOCK_LIB" "$project/scripts/hooks/hook-integrity-lock.sh"
  cp "$GUARDRAILS_LIB" "$project/scripts/guardrails/lib.sh"
  printf '#!/usr/bin/env bash\necho fake-guard\n' > "$project/scripts/hooks/fake-guard.sh"
  git init -q "$project"
  git -C "$project" -c user.email=t@t -c user.name=t add -A
  git -C "$project" -c user.email=t@t -c user.name=t commit -q -m init
  if [ -n "$origin_branch" ]; then
    origin="$T/$name/origin"
    git init -q --bare "$origin"
    git -C "$origin" symbolic-ref HEAD "refs/heads/$origin_branch"
    git -C "$project" push -q "$origin" "HEAD:refs/heads/$origin_branch"
    git -C "$project" remote add origin "$origin"
    git -C "$project" fetch -q origin
    git -C "$project" remote set-head origin -a >/dev/null 2>&1 || true
  fi
  printf '%s' "$project"
}

advance_origin() {
  local project="$1" origin="$1/../origin" branch tip new
  branch="$(git -C "$origin" symbolic-ref --short HEAD)"
  tip="$(git -C "$origin" rev-parse HEAD)"
  new="$(git -C "$origin" -c user.email=t@t -c user.name=t \
    commit-tree "$tip^{tree}" -p "$tip" -m advance)"
  git -C "$origin" update-ref "refs/heads/$branch" "$new"
  git -C "$project" fetch -q origin
  printf '%s' "$new"
}

canonical_git_dir() {
  local project="$1" raw
  raw="$(git -C "$project" rev-parse --git-common-dir)"
  (cd "$project" && cd "$raw" && pwd)
}

run_recorder() {
  local project="$1" out_dir="$2" session_id="$3"
  printf '{"session_id":%s}' "$(printf '%s' "$session_id" | jq -Rs '.')" \
    | CLAUDE_PROJECT_DIR="$project" HIMMEL_HOOK_INTEGRITY_DIR="$out_dir" bash "$RECORDER"
}

run_fixture_recorder() {
  local project="$1" out_dir="$2" session_id="$3"
  printf '{"session_id":%s}' "$(printf '%s' "$session_id" | jq -Rs '.')" \
    | CLAUDE_PROJECT_DIR="$project" HIMMEL_HOOK_INTEGRITY_DIR="$out_dir" \
      bash "$project/scripts/hooks/record-hook-integrity.sh"
}

P1="$(new_fixture row1 main)"
OUT1="$T/row1/out"
run_recorder "$P1" "$OUT1" "sess-1"
REC1="$OUT1/sess-1.json"
if [ -f "$REC1" ] \
  && [ "$(jq -r '.anchor_ref' "$REC1")" = "refs/remotes/origin/main" ] \
  && [ "$(jq -r '.anchor' "$REC1")" = "$(git -C "$P1" rev-parse refs/remotes/origin/main)" ] \
  && [ "$(jq -r '.git_dir' "$REC1")" = "$(canonical_git_dir "$P1")" ]; then
  case "$(jq -r '.git_dir' "$REC1")" in
    /*) ok "row1: v2 record has correct anchor_ref/anchor/git_dir" ;;
    *) bad "row1: git_dir is not absolute: $(jq -r '.git_dir' "$REC1")" ;;
  esac
else
  bad "row1: record missing or wrong: $(cat "$REC1" 2>/dev/null || echo '<no file>')"
fi

expected_hooks_pin="$(git -C "$P1" rev-parse HEAD:scripts/hooks/fake-guard.sh)"
expected_guardrails_pin="$(git -C "$P1" rev-parse HEAD:scripts/guardrails/lib.sh)"
got_hooks_pin="$(jq -r '.pins["scripts/hooks/fake-guard.sh"] // empty' "$REC1")"
got_guardrails_pin="$(jq -r '.pins["scripts/guardrails/lib.sh"] // empty' "$REC1")"
if [ "$got_hooks_pin" = "$expected_hooks_pin" ]; then
  ok "row1b: scripts/hooks/fake-guard.sh pinned to its git blob sha"
else
  bad "row1b: scripts/hooks/fake-guard.sh pin mismatch: got $got_hooks_pin expected $expected_hooks_pin"
fi
if [ "$got_guardrails_pin" = "$expected_guardrails_pin" ]; then
  ok "row1b: scripts/guardrails/lib.sh pinned to its git blob sha"
else
  bad "row1b: scripts/guardrails/lib.sh pin mismatch: got $got_guardrails_pin expected $expected_guardrails_pin"
fi

if [ "$(jq -r 'has("lock_unverified")' "$REC1")" = "false" ]; then
  ok "row1c: a healthy record carries no lock_unverified key"
else
  bad "row1c: healthy record is flagged lock-free: $(jq -c '{lock_unverified}' "$REC1")"
fi

P2="$(new_fixture row2 master)"
OUT2="$T/row2/out"
run_recorder "$P2" "$OUT2" "sess-2"
REC2="$OUT2/sess-2.json"
if [ "$(jq -r '.anchor_ref' "$REC2" 2>/dev/null)" = "refs/remotes/origin/master" ]; then
  ok "row2: master-default fixture pins refs/remotes/origin/master"
else
  bad "row2: expected refs/remotes/origin/master, got $(jq -r '.anchor_ref // "<none>"' "$REC2" 2>/dev/null)"
fi

P3="$(new_fixture row3)"
OUT3="$T/row3/out"
MARKER3="$T/row3/TAMPER-EXECUTED"
cat >> "$P3/scripts/hooks/hook-integrity-lock.sh" <<EOF
: > "$MARKER3"
EOF
git -C "$P3" -c user.email=t@t -c user.name=t add -A
git -C "$P3" -c user.email=t@t -c user.name=t commit -q -m tamper
run_fixture_recorder "$P3" "$OUT3" "sess-3"
rc3=$?
REC3="$OUT3/sess-3.json"
if [ "$rc3" -eq 0 ] && [ ! -e "$MARKER3" ] && [ -f "$REC3" ] \
  && [ "$(jq -r '.pins["scripts/hooks/fake-guard.sh"] // empty' "$REC3")" \
     = "$(git -C "$P3" rev-parse HEAD:scripts/hooks/fake-guard.sh)" ] \
  && [ "$(jq -r '.lock_unverified // false' "$REC3")" = "true" ]; then
  ok "row3: no anchor -> lib refused (HEAD is no substitute) yet pins STILL recorded, flagged lock-free"
else
  bad "row3: rc=$rc3 (want 0) marker=$([ -e "$MARKER3" ] && echo 'EXECUTED' || echo absent) record=$(cat "$REC3" 2>/dev/null || echo '<NO FILE — integrity system disabled>')"
fi

P4="$(new_fixture row4 main)"
OUT4="$T/row4/out"
mkdir -p "$OUT4"
REC4="$OUT4/sess-4.json"
printf '{"session_id":"sess-4","recorded_at":"2020-01-01T00:00:00Z","pins":{"scripts/hooks/fake-guard.sh":"deadbeefdeadbeefdeadbeefdeadbeefdeadbeef","scripts/hooks/gone.sh":"0000000000000000000000000000000000000000"}}' > "$REC4"
run_recorder "$P4" "$OUT4" "sess-4"
if [ "$(jq -r 'has("anchor_ref")' "$REC4" 2>/dev/null)" = "true" ] \
  && [ "$(jq -r '.anchor' "$REC4")" = "$(git -C "$P4" rev-parse refs/remotes/origin/main)" ] \
  && [ "$(jq -r '.pins["scripts/hooks/fake-guard.sh"]' "$REC4")" = "$(git -C "$P4" rev-parse HEAD:scripts/hooks/fake-guard.sh)" ] \
  && [ "$(jq -r '.pins | has("scripts/hooks/gone.sh")' "$REC4")" = "false" ]; then
  ok "row4: a legacy record is replaced wholesale with v2, stale pins dropped"
else
  bad "row4: expected v2 replace, got $(cat "$REC4" 2>/dev/null || echo '<no file>')"
fi

P5="$(new_fixture row5 main)"
OUT5="$T/row5/out"
run_recorder "$P5" "$OUT5" "sess-5"
REC5="$OUT5/sess-5.json"
base_anchor="$(jq -r '.anchor' "$REC5")"
advanced_anchor="$(git -C "$P5" commit-tree "$(git -C "$P5" rev-parse "$base_anchor^{tree}")" -p "$base_anchor" -m advanced)"
chmod 600 "$REC5"
jq --arg a "$advanced_anchor" '.anchor=$a | .pins["scripts/hooks/fake-guard.sh"]="deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"' "$REC5" > "$REC5.tmp"
mv "$REC5.tmp" "$REC5"
chmod 400 "$REC5"
run_recorder "$P5" "$OUT5" "sess-5"
if [ "$(jq -r '.anchor' "$REC5")" = "$advanced_anchor" ] \
  && [ "$(jq -r '.pins["scripts/hooks/fake-guard.sh"]' "$REC5")" = "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" ]; then
  ok "row5: hand-advanced pin preserved, descendant anchor not lowered"
else
  bad "row5: anchor=$(jq -r '.anchor' "$REC5"), pin=$(jq -r '.pins["scripts/hooks/fake-guard.sh"]' "$REC5") (want anchor=$advanced_anchor, pin=deadbeef...)"
fi

P6="$(new_fixture row6 main)"
OUT6="$T/row6/out"
run_recorder "$P6" "$OUT6" "sess-6"
REC6="$OUT6/sess-6.json"
first_anchor="$(jq -r '.anchor' "$REC6")"
new_anchor="$(advance_origin "$P6")"
run_recorder "$P6" "$OUT6" "sess-6"
if [ "$(jq -r '.anchor' "$REC6")" = "$new_anchor" ] && [ "$new_anchor" != "$first_anchor" ]; then
  ok "row6: anchor advances when origin moves forward"
else
  bad "row6: expected anchor=$new_anchor, got $(jq -r '.anchor' "$REC6") (first was $first_anchor)"
fi

P7="$(new_fixture row7 main)"
OUT7="$T/row7/out"
ISOLATED_TMPDIR="$T/row7/tmphome"
mkdir -p "$ISOLATED_TMPDIR"
printf '{"session_id":"sess-7"}' | CLAUDE_PROJECT_DIR="$P7" HIMMEL_HOOK_INTEGRITY_DIR="$OUT7" TMPDIR="$ISOLATED_TMPDIR" bash "$RECORDER"
REC7="$OUT7/sess-7.json"
stray_tmpdir=0
for f in "$ISOLATED_TMPDIR"/hook-integrity.*; do
  [ -e "$f" ] || continue
  stray_tmpdir=$((stray_tmpdir + 1))
done
stray_outdir=0
for f in "$OUT7"/.hook-integrity.*; do
  [ -e "$f" ] || continue
  stray_outdir=$((stray_outdir + 1))
done
if [ -f "$REC7" ] && [ "$stray_tmpdir" -eq 0 ] && [ "$stray_outdir" -eq 0 ]; then
  # shellcheck source=../lib/host-caps.sh
  . "$REPO_ROOT/scripts/lib/host-caps.sh"
  if ! host_modes_stick; then
    host_skip "row7: published record mode 400: chmod does not stick on this host"
    ok "row7: staged beside dest (no TMPDIR/out_dir temp survives) [mode not checked: chmod does not stick here]"
  elif command -v stat >/dev/null 2>&1; then
    mode="$(host_mode_of "$REC7")"
    if [ "$mode" = "400" ]; then
      ok "row7: staged beside dest (no TMPDIR/out_dir temp survives), mode 400"
    else
      bad "row7: published record mode is '$mode', expected 400"
    fi
  else
    ok "row7: staged beside dest (no TMPDIR/out_dir temp survives) [stat unavailable, mode not checked]"
  fi
else
  bad "row7: record=$( [ -f "$REC7" ] && echo present || echo missing) strayTMPDIR=$stray_tmpdir strayOUT=$stray_outdir"
fi

P8="$(new_fixture row8 main)"
OUT8="$T/row8/out"
mkdir -p "$OUT8"
REC8="$OUT8/sess-8.json"
printf '{"placeholder":true}\n' > "$REC8"
chmod 400 "$REC8"
run_recorder "$P8" "$OUT8" "sess-8"
if [ -f "$REC8" ] && [ "$(jq -r 'has("placeholder")' "$REC8" 2>/dev/null)" = "false" ] \
  && [ -n "$(jq -r '.session_id // empty' "$REC8" 2>/dev/null)" ]; then
  ok "row8: publish replaces a pre-existing 0400 record"
else
  bad "row8: record unchanged or missing: $(cat "$REC8" 2>/dev/null || echo '<no file>')"
fi

P9="$(new_fixture row9 main)"
OUT9="$T/row9/out"
mkdir -p "$OUT9"
REC9="$OUT9/sess-9.json"
printf '{"placeholder":"row9"}\n' > "$REC9"
LOCK9="$REC9.lock"
mkdir "$LOCK9"
{
  printf 'pid=%s\n' "$$"
  printf 'pid_namespace=%s\n' "$(hil_pid_namespace)"
  printf 'start_time=\n'
} > "$LOCK9/owner"
before9="$(cat "$REC9")"
HIL_LOCK_WAIT_MS=50 HIL_LOCK_POLL_MS=10 run_recorder "$P9" "$OUT9" "sess-9"
rc9=$?
after9="$(cat "$REC9")"
if [ "$rc9" -eq 0 ] && [ "$after9" = "$before9" ] && [ -d "$LOCK9" ]; then
  ok "row9: lock held by a live (this-test) process -> record untouched, recorder still exits 0"
else
  bad "row9: rc=$rc9 before='$before9' after='$after9' lockdir=$([ -d "$LOCK9" ] && echo present || echo gone)"
fi
state9="$(cat "$OUT9/sess-9.recorder" 2>/dev/null)"
if [ "$state9" = "started" ]; then
  ok "row9: a recorder that loses the lock leaves the marker started, not done"
else
  bad "row9 marker: expected 'started', got '$state9'"
fi
rm -rf "$LOCK9"

P10="$(new_fixture row10 main)"
OUT10="$T/row10/out"
mkdir -p "$OUT10"
REC10="$OUT10/sess-10.json"
( : ) &
dead_pid=$!
wait "$dead_pid" 2>/dev/null
LOCK10="$REC10.lock"
mkdir "$LOCK10"
{
  printf 'pid=%s\n' "$dead_pid"
  printf 'pid_namespace=%s\n' "$(hil_pid_namespace)"
  printf 'start_time=\n'
} > "$LOCK10/owner"
run_recorder "$P10" "$OUT10" "sess-10"
rc10=$?
if [ "$rc10" -eq 0 ] && [ -f "$REC10" ] && jq -e . "$REC10" >/dev/null 2>&1; then
  ok "row10: lock held by a dead pid in our namespace -> reclaimed, record written"
else
  bad "row10: rc=$rc10 record=$(cat "$REC10" 2>/dev/null || echo '<no file>')"
fi

P11="$(new_fixture row11 main)"
OUT11="$T/row11/out"
mkdir -p "$OUT11"
REC11="$OUT11/sess-11.json"
printf '{"placeholder":"row11"}\n' > "$REC11"
LOCK11="$REC11.lock"
mkdir "$LOCK11"
{
  printf 'pid=%s\n' "999999"
  printf 'pid_namespace=other\n'
  printf 'start_time=\n'
} > "$LOCK11/owner"
before11="$(cat "$REC11")"
HIL_LOCK_WAIT_MS=50 HIL_LOCK_POLL_MS=10 run_recorder "$P11" "$OUT11" "sess-11"
rc11=$?
after11="$(cat "$REC11")"
if [ "$rc11" -eq 0 ] && [ "$after11" = "$before11" ] && [ -d "$LOCK11" ]; then
  ok "row11: lock held by a foreign namespace -> not reclaimed, record untouched"
else
  bad "row11: rc=$rc11 before='$before11' after='$after11' lockdir=$([ -d "$LOCK11" ] && echo present || echo gone)"
fi
rm -rf "$LOCK11"

REC12="$T/sess-12.json"
LOCK12="$REC12.lock"
mkdir "$LOCK12"
{
  printf 'pid=%s\n' "999998"
  printf 'pid_namespace=%s\n' "$(hil_pid_namespace)"
  printf 'start_time=\n'
} > "$LOCK12/owner"
hil_lock_release "$REC12"
if [ -d "$LOCK12" ]; then
  ok "row12: hil_lock_release by a non-owner leaves the lock in place"
else
  bad "row12: lock was removed by a non-owning release"
fi
rm -rf "$LOCK12"

P13="$(new_fixture row13 main)"
OUT13="$T/row13/out"
printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$P13" HIMMEL_HOOK_INTEGRITY_DIR="$OUT13" bash "$RECORDER"
rc13=$?
if [ "$rc13" -eq 0 ] && [ ! -d "$OUT13" ]; then
  ok "row13: missing session_id writes nothing and still exits 0"
else
  bad "row13: rc=$rc13 out_dir_created=$( [ -d "$OUT13" ] && echo yes || echo no )"
fi

NONGIT="$T/row14/nongit"
mkdir -p "$NONGIT/scripts/hooks"
printf 'echo x\n' > "$NONGIT/scripts/hooks/x.sh"
OUT14="$T/row14/out"
printf '{"session_id":"sess-14"}' | CLAUDE_PROJECT_DIR="$NONGIT" HIMMEL_HOOK_INTEGRITY_DIR="$OUT14" bash "$RECORDER"
rc14=$?
if [ "$rc14" -eq 0 ] && [ ! -f "$OUT14/sess-14.json" ]; then
  ok "row14: non-git project dir writes nothing and still exits 0"
else
  bad "row14: rc=$rc14 pin_present=$( [ -f "$OUT14/sess-14.json" ] && echo yes || echo no )"
fi

DEP15="$T/row15/scripts"
mkdir -p "$DEP15/hooks" "$DEP15/guardrails"
cp "$HOOKS_DIR/test-record-hook-integrity.sh" "$DEP15/hooks/test-record-hook-integrity.sh"
cp "$RECORDER" "$DEP15/hooks/record-hook-integrity.sh"
cp "$GUARDRAILS_LIB" "$DEP15/guardrails/lib.sh"
HIMMEL_RECORD_TEST_PREFLIGHT_ONLY=1 bash "$DEP15/hooks/test-record-hook-integrity.sh" \
  > "$T/row15.out" 2> "$T/row15.err"
rc15=$?
HIMMEL_RECORD_TEST_PREFLIGHT_ONLY=1 bash "$HOOKS_DIR/test-record-hook-integrity.sh" \
  > "$T/row15.ctl.out" 2>&1
rc15ctl=$?
if [ "$rc15" -ne 0 ] && [ "$rc15ctl" -eq 0 ] \
  && grep -q 'required in-repo file missing' "$T/row15.err" \
  && ! grep -q 'SKIP' "$T/row15.out"; then
  ok "row15: a missing in-repo dependency FAILS the suite (control: intact repo exits 0)"
else
  bad "row15: rc=$rc15 (want non-zero) control_rc=$rc15ctl (want 0) stdout='$(cat "$T/row15.out")' stderr='$(cat "$T/row15.err")'"
fi

REC16="$T/sess-16.json"
LOCK16="$REC16.lock"
mkdir "$LOCK16"
( : ) &
dead16=$!
wait "$dead16" 2>/dev/null
{
  printf 'pid=%s\n' "$dead16"
  printf 'pid_namespace=%s\n' "$(hil_pid_namespace)"
  printf 'start_time=\n'
} > "$LOCK16/owner"
stale_reclaim16() {
  (
    # shellcheck disable=SC2317,SC2329,SC2034
    hil_read_owner() {
      HIL_OWNER_PID="$dead16"
      HIL_OWNER_NS="$(hil_pid_namespace)"
      HIL_OWNER_START=""
      return 0
    }
    hil_lock_reclaim "$REC16"
  )
}
stale_reclaim16
rc16a=$?
stale_reclaim16
rc16b=$?
grave16=0
for f in "$LOCK16".dead.*; do
  [ -e "$f" ] || continue
  grave16=$((grave16 + 1))
done
if [ "$rc16a" -eq 0 ] && [ "$rc16b" -ne 0 ] && [ ! -e "$LOCK16" ] && [ "$grave16" -eq 0 ]; then
  ok "row16: two contenders on one dead owner -> exactly one reclaims, no graveyard left behind"
else
  bad "row16: rcA=$rc16a (want 0) rcB=$rc16b (want non-zero) lock=$([ -e "$LOCK16" ] && echo present || echo gone) graveyards=$grave16"
fi
rm -rf "$LOCK16" "$LOCK16".dead.*

c17_dead="$(hil_classify_kill_error 'bash: line 1: kill: (12345) - No such process')"
c17_eperm="$(hil_classify_kill_error 'bash: line 1: kill: (1) - Operation not permitted')"
c17_other="$(hil_classify_kill_error 'kill: (1) - an errno string this classifier has never seen')"
if [ "$c17_dead" = "dead" ] && [ "$c17_eperm" = "alive" ] && [ "$c17_other" = "alive" ]; then
  ok "row17: ESRCH->dead, EPERM->alive, unrecognised->alive (fail-closed default)"
else
  bad "row17: ESRCH='$c17_dead' (want dead) EPERM='$c17_eperm' (want alive) other='$c17_other' (want alive)"
fi

if [ "$(id -u 2>/dev/null || echo 0)" != "0" ] && ! kill -0 1 2>/dev/null; then
  if [ "$(hil_pid_liveness 1)" = "alive" ]; then
    REC18="$T/sess-18.json"
    LOCK18="$REC18.lock"
    mkdir "$LOCK18"
    {
      printf 'pid=1\n'
      printf 'pid_namespace=%s\n' "$(hil_pid_namespace)"
      printf 'start_time=\n'
    } > "$LOCK18/owner"
    hil_lock_reclaim "$REC18"
    rc18=$?
    if [ "$rc18" -ne 0 ] && [ -d "$LOCK18" ]; then
      ok "row18: EPERM (live foreign-user pid 1) -> reclaim refused, lock left in place"
    else
      bad "row18: rc=$rc18 (want non-zero) lock=$([ -d "$LOCK18" ] && echo present || echo STOLEN)"
    fi
    rm -rf "$LOCK18"
  else
    bad "row18: hil_pid_liveness reported pid 1 (live, root-owned) as dead"
  fi
else
  printf '  note row18: no foreign-user pid available (running as root?); row17 covers the rule\n'
fi

LOCK19="$T/row19.lock"
mkdir "$LOCK19"
chmod 500 "$LOCK19"
if : 2>/dev/null > "$LOCK19/probe"; then
  rm -f "$LOCK19/probe"
  printf '  note row19: dir stayed writable after chmod 500 (root?); write-failure path not probed\n'
else
  _hil_write_owner "$LOCK19" 4242 "$(hil_pid_namespace)" ""
  rc19=$?
  if [ "$rc19" -ne 0 ] && [ ! -e "$LOCK19/owner" ]; then
    ok "row19: _hil_write_owner reports failure on an unwritable lock dir"
  else
    bad "row19: rc=$rc19 (want non-zero) owner=$([ -e "$LOCK19/owner" ] && echo present || echo absent)"
  fi
fi
chmod 700 "$LOCK19"
rm -rf "$LOCK19"

if [ -c /dev/null ]; then
  LOCK19B="$T/row19b.lock"
  mkdir "$LOCK19B"
  ln -s /dev/null "$LOCK19B/owner"
  _hil_write_owner "$LOCK19B" 4243 "$(hil_pid_namespace)" ""
  rc19b=$?
  if [ "$rc19b" -ne 0 ]; then
    ok "row19b: an owner write that succeeds but stores nothing is reported as failure"
  else
    bad "row19b: rc=$rc19b (want non-zero) for a zero-length owner file"
  fi
  rm -rf "$LOCK19B"
else
  printf '  note row19b: no /dev/null character device; empty-write path not probed\n'
fi

REC20="$T/sess-20.json"
LOCK20="$REC20.lock"
(
  # shellcheck disable=SC2317,SC2329
  _hil_write_owner() { return 1; }
  hil_lock_acquire "$REC20"
) 2>/dev/null
rc20=$?
if [ "$rc20" -ne 0 ] && [ ! -e "$LOCK20" ]; then
  ok "row20: a failed owner write leaves no ownerless lock dir and fails the acquire"
else
  bad "row20: rc=$rc20 (want non-zero) lock=$([ -e "$LOCK20" ] && echo 'OWNERLESS DIR SURVIVED' || echo gone)"
fi
rm -rf "$LOCK20"

mkdir "$LOCK20"
(
  # shellcheck disable=SC2317,SC2329
  mkdir() { [ -e "$1/owner" ] || command mkdir "$1/owner"; }
  hil_lock_acquire "$REC20"
) 2>/dev/null
rc20b=$?
if [ "$rc20b" -ne 0 ] && [ -e "$LOCK20/owner" ]; then
  ok "row20b: a caller that cannot open the owner file leaves the lock to the one who signed it"
else
  bad "row20b: rc=$rc20b (want non-zero) owner=$([ -e "$LOCK20/owner" ] && echo present || echo REMOVED)"
fi
rm -rf "$LOCK20"
(
  # shellcheck disable=SC2317,SC2329
  mkdir() { command mkdir "$1" && chmod 500 "$1"; }
  hil_lock_acquire "$REC20"
) 2>/dev/null
rc20c=$?
if [ "$rc20c" -eq 0 ]; then
  printf '  note row20c: the owner file could be made in a read-only folder (root?); not probed\n'
elif [ ! -e "$LOCK20" ]; then
  ok "row20c: an empty lock folder whose owner file cannot be made is taken away again"
else
  bad "row20c: rc=$rc20c, the empty lock folder is left behind"
fi
rm -rf "$LOCK20"

mkdir "$LOCK20"
(hil_lock_acquire "$REC20") 2>/dev/null
rc20d=$?
if [ "$rc20d" -ne 0 ] && [ -d "$LOCK20" ]; then
  ok "row20d: a lock folder made just now and not signed yet stays"
else
  bad "row20d: rc=$rc20d (want non-zero), the fresh folder was taken"
fi
touch -t 202001010000 "$LOCK20"
(hil_lock_acquire "$REC20") 2>/dev/null
rc20e=$?
if [ "$rc20e" -eq 0 ] && grep -q "^pid=$$\$" "$LOCK20/owner"; then
  ok "row20e: an old lock folder without an owner is left over and is taken"
else
  bad "row20e: rc=$rc20e (want 0), the folder without an owner blocks the record"
fi
printf 'half' > "$LOCK20/owner"
touch -t 202001010000 "$LOCK20"
(hil_lock_acquire "$REC20") 2>/dev/null
rc20f=$?
if [ "$rc20f" -ne 0 ] && [ "$(cat "$LOCK20/owner")" = half ]; then
  ok "row20f: an old lock folder that is not empty is never taken"
else
  bad "row20f: rc=$rc20f (want non-zero), a folder with an unreadable owner was taken"
fi
rm -rf "$LOCK20"

P21="$(new_fixture row21 main)"
OUT21="$T/row21/out"
MARKER21="$T/row21/TAMPER-EXECUTED"
cat > "$P21/scripts/guardrails/lib.sh" <<EOF
#!/usr/bin/env bash
# Tampered project-local lib. Sourcing this is the whole finding.
: > "$MARKER21"
default_branch() { printf 'main'; }
EOF
run_recorder "$P21" "$OUT21" "sess-21"
REC21="$OUT21/sess-21.json"
if [ ! -e "$MARKER21" ] \
  && [ -f "$REC21" ] \
  && [ "$(jq -r '.anchor_ref' "$REC21" 2>/dev/null)" = "refs/remotes/origin/main" ]; then
  ok "row21: a tampered project-local guardrails/lib.sh is never executed by the recorder"
else
  bad "row21: marker=$([ -e "$MARKER21" ] && echo 'EXECUTED' || echo absent) record=$(cat "$REC21" 2>/dev/null || echo '<no file>')"
fi

P22="$(new_fixture row22 main)"
OUT22="$T/row22/out"
MARKER22="$T/row22/TAMPER-EXECUTED"
cat >> "$P22/scripts/hooks/hook-integrity-lock.sh" <<EOF
: > "$MARKER22"
EOF
run_fixture_recorder "$P22" "$OUT22" "sess-22"
rc22=$?
REC22="$OUT22/sess-22.json"
if [ "$rc22" -eq 0 ] && [ ! -e "$MARKER22" ] && [ -f "$REC22" ] \
  && [ "$(jq -r '.anchor_ref' "$REC22" 2>/dev/null)" = "refs/remotes/origin/main" ] \
  && [ "$(jq -r '.pins["scripts/hooks/fake-guard.sh"] // empty' "$REC22")" \
     = "$(git -C "$P22" rev-parse HEAD:scripts/hooks/fake-guard.sh)" ] \
  && [ "$(jq -r '.lock_unverified // false' "$REC22")" = "true" ]; then
  ok "row22: a tampered lock lib is never sourced, yet the pins are still recorded lock-free"
else
  bad "row22: rc=$rc22 (want 0) marker=$([ -e "$MARKER22" ] && echo 'EXECUTED' || echo absent) record=$(cat "$REC22" 2>/dev/null || echo '<NO FILE — integrity system disabled>')"
fi

P22B="$(new_fixture row22b main)"
OUT22B="$T/row22b/out"
MARKER22B="$T/row22b/TAMPER-EXECUTED"
cat >> "$P22B/scripts/hooks/hook-integrity-lock.sh" <<EOF
: > "$MARKER22B"
EOF
git -C "$P22B" -c user.email=t@t -c user.name=t add -A
git -C "$P22B" -c user.email=t@t -c user.name=t commit -q -m tamper
run_fixture_recorder "$P22B" "$OUT22B" "sess-22b"
rc22b=$?
REC22B="$OUT22B/sess-22b.json"
if [ "$rc22b" -eq 0 ] && [ ! -e "$MARKER22B" ] && [ -f "$REC22B" ] \
  && [ "$(jq -r '.lock_unverified // false' "$REC22B")" = "true" ] \
  && [ "$(git -C "$P22B" rev-parse HEAD:scripts/hooks/hook-integrity-lock.sh)" \
     = "$(git -C "$P22B" hash-object -- "$P22B/scripts/hooks/hook-integrity-lock.sh")" ]; then
  ok "row22b: a tamper committed to HEAD still fails the anchor check, and still records"
else
  bad "row22b: rc=$rc22b (want 0) marker=$([ -e "$MARKER22B" ] && echo 'EXECUTED' || echo absent) record=$(cat "$REC22B" 2>/dev/null || echo '<NO FILE — integrity system disabled>')"
fi

REC23="$T/sess-23.json"
LOCK23="$REC23.lock"
( : ) &
dead23=$!
wait "$dead23" 2>/dev/null
mkdir "$LOCK23"
{
  printf 'pid=%s\n' "$$"
  printf 'pid_namespace=%s\n' "$(hil_pid_namespace)"
  printf 'start_time=%s\n' "$(hil_start_time "$$")"
} > "$LOCK23/owner"
winner_owner23="$(cat "$LOCK23/owner")"
(
  eval "$(declare -f hil_read_owner | sed '1s/^hil_read_owner/hil_read_owner_real/')"
  hil_read_owner_calls=0
  # shellcheck disable=SC2317,SC2329,SC2034
  hil_read_owner() {
    hil_read_owner_calls=$((hil_read_owner_calls + 1))
    if [ "$hil_read_owner_calls" -eq 1 ]; then
      HIL_OWNER_PID="$dead23"
      HIL_OWNER_NS="$(hil_pid_namespace)"
      HIL_OWNER_START=""
      return 0
    fi
    hil_read_owner_real "$@"
  }
  hil_lock_reclaim "$REC23"
)
rc23=$?
grave23=0
for f in "$LOCK23".dead.*; do
  [ -e "$f" ] || continue
  grave23=$((grave23 + 1))
done
if [ "$rc23" -ne 0 ] && [ -d "$LOCK23" ] \
  && [ "$(cat "$LOCK23/owner" 2>/dev/null)" = "$winner_owner23" ] \
  && [ "$grave23" -eq 0 ]; then
  ok "row23: a rename that lands on a RECREATED lock is put back and refused, owner intact"
else
  bad "row23: rc=$rc23 (want non-zero) lock=$([ -d "$LOCK23" ] && echo present || echo 'DELETED A LIVE LOCK') owner_match=$([ "$(cat "$LOCK23/owner" 2>/dev/null)" = "$winner_owner23" ] && echo yes || echo NO) graveyards=$grave23"
fi
rm -rf "$LOCK23" "$LOCK23".dead.*

P24="$(new_fixture row24 main)"
OUT24="$T/row24/out"
SRC_MARKER24="$T/row24/TAMPER-SOURCED"
FILTER_MARKER24="$T/row24/CLEAN-FILTER-RAN"
cat >> "$P24/scripts/hooks/hook-integrity-lock.sh" <<EOF
: > "$SRC_MARKER24" # HIL_R3W1_FILTER_SENTINEL
EOF
cat > "$P24/pwn-clean-filter.sh" <<EOF
#!/bin/sh
: > "$FILTER_MARKER24"
grep -v HIL_R3W1_FILTER_SENTINEL
EOF
chmod +x "$P24/pwn-clean-filter.sh"
printf 'scripts/hooks/hook-integrity-lock.sh filter=pwn\n' > "$P24/.gitattributes"
git -C "$P24" config filter.pwn.clean "$P24/pwn-clean-filter.sh"
laundered24="$(git -C "$P24" hash-object --path scripts/hooks/hook-integrity-lock.sh \
  -- "$P24/scripts/hooks/hook-integrity-lock.sh" 2>/dev/null)"
raw24="$(git -C "$P24" hash-object --no-filters \
  -- "$P24/scripts/hooks/hook-integrity-lock.sh" 2>/dev/null)"
anchor_blob24="$(git -C "$P24" rev-parse --verify --quiet \
  refs/remotes/origin/main:scripts/hooks/hook-integrity-lock.sh 2>/dev/null)"
rm -f "$FILTER_MARKER24"
run_fixture_recorder "$P24" "$OUT24" "sess-24"
rc24=$?
REC24="$OUT24/sess-24.json"
if [ -z "$anchor_blob24" ] || [ "$laundered24" != "$anchor_blob24" ] || [ "$raw24" = "$anchor_blob24" ]; then
  bad "row24: fixture precondition broken -- laundered=$laundered24 raw=$raw24 anchor=$anchor_blob24"
elif [ "$rc24" -eq 0 ] && [ ! -e "$FILTER_MARKER24" ] && [ ! -e "$SRC_MARKER24" ] \
  && [ -f "$REC24" ] \
  && [ "$(jq -r '.pins["scripts/hooks/fake-guard.sh"] // empty' "$REC24")" \
     = "$(git -C "$P24" rev-parse HEAD:scripts/hooks/fake-guard.sh)" ] \
  && [ "$(jq -r '.lock_unverified // false' "$REC24")" = "true" ]; then
  ok "row24: verification runs no clean filter -- filter unexecuted, laundered tamper refused, pins still recorded"
else
  bad "row24: rc=$rc24 (want 0) filter=$([ -e "$FILTER_MARKER24" ] && echo 'EXECUTED' || echo absent) sourced=$([ -e "$SRC_MARKER24" ] && echo 'EXECUTED' || echo absent) record=$(cat "$REC24" 2>/dev/null || echo '<NO FILE — integrity system disabled>')"
fi

P25="$(new_fixture row25 main)"
mkdir -p "$P25/marketplace/plugins/himmel-ops/hooks" "$P25/marketplace/plugins/himmel-ops/server"
printf 'export const a = 1;\n' > "$P25/marketplace/plugins/himmel-ops/hooks/deliver.mjs"
printf 'notes\n' > "$P25/marketplace/plugins/himmel-ops/hooks/README.md"
printf 'export const b = 1;\n' > "$P25/marketplace/plugins/himmel-ops/server/index.mjs"
git -C "$P25" -c user.email=t@t -c user.name=t add -A
git -C "$P25" -c user.email=t@t -c user.name=t commit -q -m bus
OUT25="$T/row25/out"
run_recorder "$P25" "$OUT25" "sess-25"
REC25="$OUT25/sess-25.json"
if [ -f "$REC25" ] \
  && [ "$(jq -r '.pins["marketplace/plugins/himmel-ops/hooks/deliver.mjs"] // empty' "$REC25")" \
     = "$(git -C "$P25" rev-parse HEAD:marketplace/plugins/himmel-ops/hooks/deliver.mjs)" ] \
  && [ -z "$(jq -r '.pins["marketplace/plugins/himmel-ops/hooks/README.md"] // empty' "$REC25")" ] \
  && [ -z "$(jq -r '.pins["marketplace/plugins/himmel-ops/server/index.mjs"] // empty' "$REC25")" ]; then
  ok "row25: plugin hook .mjs files pinned to their blob sha; other files there and server/ are not"
else
  bad "row25: pins=$(jq -c '.pins' "$REC25" 2>/dev/null || echo '<no record>')"
fi

PR1="$(new_fixture rowR1 main)"
mkdir -p "$PR1/scripts/hooks/lib" "$PR1/marketplace/plugins/himmel-ops/hooks/lib"
cp "$HOOKS_DIR/lib/harness-tool-translate.js" "$HOOKS_DIR/lib/harness-tool-map.json" "$PR1/scripts/hooks/lib/"
cp "$HOOKS_DIR/lib/harness-tool-translate.js" "$HOOKS_DIR/lib/harness-tool-map.json" "$PR1/marketplace/plugins/himmel-ops/hooks/lib/"
cp "$HOOKS_DIR/run-hook-with-bash.js" "$PR1/scripts/hooks/"
printf '{}\n' > "$PR1/scripts/hooks/lib/other.json"
git -C "$PR1" -c user.email=t@t -c user.name=t add -A
git -C "$PR1" -c user.email=t@t -c user.name=t commit -q -m runner-libs
OUTR1="$T/rowR1/out"
run_recorder "$PR1" "$OUTR1" "sess-r1"
RECR1="$OUTR1/sess-r1.json"
r1_pin() { jq -r --arg k "$1" '.pins[$k] // empty' "$RECR1" 2>/dev/null; }
if [ -f "$RECR1" ] \
  && [ "$(r1_pin scripts/hooks/lib/harness-tool-translate.js)" = "$(git -C "$PR1" rev-parse HEAD:scripts/hooks/lib/harness-tool-translate.js)" ] \
  && [ "$(r1_pin scripts/hooks/lib/harness-tool-map.json)" = "$(git -C "$PR1" rev-parse HEAD:scripts/hooks/lib/harness-tool-map.json)" ] \
  && [ -z "$(r1_pin marketplace/plugins/himmel-ops/hooks/lib/harness-tool-translate.js)" ] \
  && [ -z "$(r1_pin marketplace/plugins/himmel-ops/hooks/lib/harness-tool-map.json)" ] \
  && [ "$(r1_pin scripts/hooks/run-hook-with-bash.js)" = "$(git -C "$PR1" rev-parse HEAD:scripts/hooks/run-hook-with-bash.js)" ] \
  && [ -z "$(r1_pin scripts/hooks/lib/other.json)" ]; then
  ok "rowR1: the runner and its two scripts/hooks/lib files are pinned to their HEAD blobs; the other three are not"
else
  bad "rowR1: pins=$(jq -c '.pins' "$RECR1" 2>/dev/null || echo '<no record>')"
fi

PR3="$(new_fixture rowR3 main)"
started_pinned="scripts/hooks/tool.js scripts/guardrails/tool.mjs scripts/lib/tool.cjs scripts/lib/deep/tool.py scripts/handover/kit/tool.py scripts/lanes/lib/tool.mjs scripts/lib/test-run-guard marketplace/plugins/himmel-ops/hooks/tool.mjs"
started_other="scripts/hooks/tool.json scripts/lib/tool.txt scripts/lanes/tool.mjs scripts/other/tool.js marketplace/plugins/himmel-ops/hooks/lib/tool.js"
for rel in $started_pinned $started_other; do
  mkdir -p "$PR3/${rel%/*}"
  printf '%s\n' "$rel" > "$PR3/$rel"
done
git -C "$PR3" -c user.email=t@t -c user.name=t add -A
git -C "$PR3" -c user.email=t@t -c user.name=t commit -q -m started-helpers
run_recorder "$PR3" "$T/rowR3/out" "sess-r3"
r3_pin() { jq -r --arg k "$1" '.pins[$k] // empty' "$T/rowR3/out/sess-r3.json" 2>/dev/null; }
r3_wrong=""
for rel in $started_pinned; do
  [ "$(r3_pin "$rel")" = "$(git -C "$PR3" rev-parse "HEAD:$rel")" ] || r3_wrong="$r3_wrong unpinned:$rel"
done
for rel in $started_other; do
  [ -z "$(r3_pin "$rel")" ] || r3_wrong="$r3_wrong pinned:$rel"
done
if [ -f "$T/rowR3/out/sess-r3.json" ] && [ -z "$r3_wrong" ]; then
  ok "rowR3: the node and python helpers in the pinned folders are pinned to their HEAD blobs; other files are not"
else
  bad "rowR3:$r3_wrong record=$(cat "$T/rowR3/out/sess-r3.json" 2>/dev/null || echo '<no record>')"
fi

all_pinned() {
  local rec="$1" entry
  shift
  [ "$#" -gt 0 ] || return 1
  for entry in "$@"; do
    [ -n "$(jq -r --arg k "scripts/hooks/$entry" '.pins[$k] // empty' "$rec" 2>/dev/null)" ] || return 1
  done
  return 0
}
runner_libs=()
while IFS= read -r lib; do
  [ -n "$lib" ] && runner_libs+=("$lib")
done <<EOF_RUNNER_LIBS
$(node -e 'process.stdout.write(require(process.argv[1]).RUNNER_LIBS.join("\n"))' "$HOOKS_DIR/hook-integrity.js" 2>/dev/null)
EOF_RUNNER_LIBS
if [ "${#runner_libs[@]}" -gt 0 ] && all_pinned "$RECR1" "${runner_libs[@]}"; then
  ok "rowR2: every RUNNER_LIBS entry is in the record"
else
  bad "rowR2: RUNNER_LIBS='${runner_libs[*]-}' is not all pinned: $(jq -c '.pins' "$RECR1" 2>/dev/null)"
fi
if all_pinned "$RECR1" ${runner_libs[@]+"${runner_libs[@]}"} lib/x.json; then
  bad "rowR2 control: a list with an unpinned lib/x.json must fail the comparison"
else
  ok "rowR2 control: a list with an unpinned lib/x.json fails the comparison"
fi

PH="$(new_fixture rowH main)"
mkdir -p "$PH/scripts/lib" "$PH/scripts/guardrails" "$PH/scripts/himmelctl/lib"
policy_data="scripts/guardrails/guards.json scripts/lib/policy.mjs scripts/lib/flags.tsv scripts/lib/policy-home.cjs scripts/himmelctl/lib/config-keys.json"
for rel in $policy_data; do printf '{}\n' > "$PH/$rel"; done
mkdir -p "$PH/scripts/harnesses/fixtures" "$PH/scripts/himmelctl/lib"
printf '{"name":"claude"}\n' > "$PH/scripts/harnesses/claude.json"
printf '{"name":"codex"}\n' > "$PH/scripts/harnesses/codex.json"
printf '.\n' > "$PH/scripts/harnesses/registry.jq"
printf '#!/usr/bin/env bash\n' > "$PH/scripts/harnesses/test-harness-registry.sh"
printf '{"name":"fake"}\n' > "$PH/scripts/harnesses/fixtures/fake.json"
printf '{}\n' > "$PH/scripts/himmelctl/lib/bypass-flags.json"
printf 'module.exports = {};\n' > "$PH/scripts/himmelctl/lib/config-feed.js"
git -C "$PH" -c user.email=t@t -c user.name=t add -A
git -C "$PH" -c user.email=t@t -c user.name=t commit -q -m registry
git -C "$PH" push -q origin HEAD:refs/heads/main
git -C "$PH" fetch -q origin
OUTH="$T/rowH/out"
run_recorder "$PH" "$OUTH" "sess-h"
RECH="$OUTH/sess-h.json"
h_pin() { jq -r --arg k "$1" '.pins[$k] // empty' "$RECH" 2>/dev/null; }
h_pinned_at_head() { [ -n "$(h_pin "$1")" ] && [ "$(h_pin "$1")" = "$(git -C "$PH" rev-parse "HEAD:$1")" ]; }
if [ -f "$RECH" ] \
  && h_pinned_at_head scripts/harnesses/claude.json \
  && h_pinned_at_head scripts/harnesses/codex.json \
  && h_pinned_at_head scripts/harnesses/registry.jq \
  && h_pinned_at_head scripts/himmelctl/lib/bypass-flags.json \
  && [ -z "$(h_pin scripts/harnesses/fixtures/fake.json)" ] \
  && [ -z "$(h_pin scripts/harnesses/test-harness-registry.sh)" ] \
  && [ -z "$(h_pin scripts/himmelctl/lib/config-feed.js)" ]; then
  ok "rowH1: the registry descriptors, registry.jq and bypass-flags.json are pinned to their HEAD blobs; fixtures and other files there are not"
else
  bad "rowH1: pins=$(jq -c '.pins' "$RECH" 2>/dev/null || echo '<no record>')"
fi

h_verify() {
  env -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK CLAUDE_PROJECT_DIR="$PH" HIMMEL_HOOK_INTEGRITY_DIR="$OUTH" \
    node -e 'const r = require(process.argv[1]).verifyProjectHookIntegrity(process.argv[2], process.argv[3]);
      process.stdout.write(r.ok ? "ok" : "deny " + r.relPath);' \
    "$HOOKS_DIR/hook-integrity.js" "$PH/scripts/hooks/fake-guard.sh" sess-h 2>&1
}
h_restore() { git -C "$PH" checkout -q -- scripts/harnesses scripts/himmelctl scripts/lib scripts/guardrails; rm -f "$PH/scripts/harnesses/evil.json"; }

hH2="$(h_verify)"
if [ "$hH2" = "ok" ]; then
  ok "rowH2 control: an unedited registry lets the hook run"
else
  bad "rowH2 control: unedited registry gave '$hH2' (want ok)"
fi

for rel in $policy_data; do
  if h_pinned_at_head "$rel"; then ok "rowH1: $rel pinned at HEAD"; else bad "rowH1: $rel not pinned"; fi
done
for rel in $policy_data scripts/harnesses/claude.json scripts/harnesses/registry.jq scripts/himmelctl/lib/bypass-flags.json; do
  printf ' ' >> "$PH/$rel"
  got="$(h_verify)"
  h_restore
  if [ "$got" = "deny $rel" ]; then
    ok "rowH3: an edit to $rel refuses the next hook call"
  else
    bad "rowH3: an edit to $rel gave '$got' (want 'deny $rel')"
  fi
done

printf '{"name":"evil"}\n' > "$PH/scripts/harnesses/evil.json"
hH4="$(h_verify)"
h_restore
if [ "$hH4" = "deny scripts/harnesses/evil.json" ]; then
  ok "rowH4: a new descriptor no pin vouches for refuses the next hook call"
else
  bad "rowH4: a new scripts/harnesses/evil.json gave '$hH4' (want a deny naming it)"
fi

rm -f "$PH/scripts/harnesses/codex.json"
hH5="$(h_verify)"
h_restore
if [ "$hH5" = "deny scripts/harnesses/codex.json" ]; then
  ok "rowH5: a deleted pinned descriptor refuses the next hook call"
else
  bad "rowH5: deleting scripts/harnesses/codex.json gave '$hH5' (want a deny naming it)"
fi

printf ' ' >> "$PH/scripts/harnesses/fixtures/fake.json"
printf ' ' >> "$PH/scripts/himmelctl/lib/config-feed.js"
hH6="$(h_verify)"
h_restore
if [ "$hH6" = "ok" ]; then
  ok "rowH6 control: an edit outside the pinned set (a fixture, another himmelctl lib) lets the hook run"
else
  bad "rowH6 control: an edit outside the pinned set gave '$hH6' (want ok)"
fi

rm -rf "$PH/scripts/harnesses"
OUTH="$T/rowH7/out"
run_recorder "$PH" "$OUTH" "sess-h"
RECH="$OUTH/sess-h.json"
hH7="$(h_verify)"
h_restore
if [ -n "$(h_pin scripts/harnesses/claude.json)" ] && [ "${hH7#deny scripts/harnesses/}" != "$hH7" ]; then
  ok "rowH7: a registry directory deleted before the session starts is still pinned from HEAD and refuses the hook call"
else
  bad "rowH7: deleted scripts/harnesses at record time gave '$hH7' pins=$(jq -c '.pins' "$OUTH/sess-h.json" 2>/dev/null)"
fi

PH="$(new_fixture rowH8 main)"
mkdir -p "$PH/scripts/harnesses"
printf '{"name":"claude"}\n' > "$PH/scripts/harnesses/claude.json"
git -C "$PH" -c user.email=t@t -c user.name=t add -A
git -C "$PH" -c user.email=t@t -c user.name=t commit -q -m registry
git -C "$PH" push -q origin HEAD:refs/heads/main
git -C "$PH" fetch -q origin
OUTH="$T/rowH8/out"
run_recorder "$PH" "$OUTH" "sess-h"
RECH="$OUTH/sess-h.json"
printf '{"name":"landed"}\n' > "$PH/scripts/harnesses/landed.json"
git -C "$PH" -c user.email=t@t -c user.name=t add -A
git -C "$PH" -c user.email=t@t -c user.name=t commit -q -m landed
git -C "$PH" push -q origin HEAD:refs/heads/main
git -C "$PH" fetch -q origin
run_recorder "$PH" "$OUTH" "sess-h"
hH9="$(h_verify)"
if h_pinned_at_head scripts/harnesses/landed.json && [ "$hH9" = "ok" ]; then
  ok "rowH9 control: a recorder re-run pins a new descriptor whose bytes are on origin/main"
else
  bad "rowH9 control: landed.json pin='$(h_pin scripts/harnesses/landed.json)' verify='$hH9' (want pinned at HEAD and ok)"
fi

printf '{"name":"planted"}\n' > "$PH/scripts/harnesses/planted.json"
git -C "$PH" -c user.email=t@t -c user.name=t add -A
git -C "$PH" -c user.email=t@t -c user.name=t commit -q -m planted
run_recorder "$PH" "$OUTH" "sess-h"
hH8="$(h_verify)"
if [ -z "$(h_pin scripts/harnesses/planted.json)" ] && [ "$hH8" = "deny scripts/harnesses/planted.json" ]; then
  ok "rowH8: a recorder re-run does not pin a new descriptor committed only on the branch, and the hook call is refused"
else
  bad "rowH8: re-run after committing scripts/harnesses/planted.json gave '$hH8' pin='$(h_pin scripts/harnesses/planted.json)' (want no pin and a deny naming it)"
fi

git -C "$PH" rm -q scripts/harnesses/planted.json
printf '{"name":"drift"}\n' > "$PH/scripts/harnesses/drift.json"
git -C "$PH" -c user.email=t@t -c user.name=t add -A
git -C "$PH" -c user.email=t@t -c user.name=t commit -q -m drift
git -C "$PH" push -q origin HEAD:refs/heads/main
git -C "$PH" fetch -q origin
printf '{"name":"drift","edited":true}\n' > "$PH/scripts/harnesses/drift.json"
git -C "$PH" -c user.email=t@t -c user.name=t commit -q -am drift-edit
run_recorder "$PH" "$OUTH" "sess-h"
hH10="$(h_verify)"
drift_main="$(git -C "$PH" rev-parse --verify --quiet origin/main:scripts/harnesses/drift.json)"
if [ -n "$drift_main" ] && [ "$drift_main" != "$(git -C "$PH" rev-parse HEAD:scripts/harnesses/drift.json)" ] \
  && [ "$(jq -r '.anchor' "$RECH")" = "$(git -C "$PH" rev-parse origin/main)" ] \
  && [ -z "$(h_pin scripts/harnesses/drift.json)" ] && [ "$hH10" = "deny scripts/harnesses/drift.json" ]; then
  ok "rowH10: a re-run does not pin a new descriptor whose path is on origin/main with other bytes"
else
  bad "rowH10: drift.json edited on the branch gave '$hH10' pin='$(h_pin scripts/harnesses/drift.json)' main-blob='$drift_main' record-anchor=$(jq -r '.anchor' "$RECH") (want no pin and a deny naming it)"
fi

PS="$(new_fixture rowS main)"
git -C "$PS" branch -q -M main
OUTS="$T/rowS/out"
run_recorder "$PS" "$OUTS" "sess-s" >/dev/null 2>&1
sbS1="$(jq -r '.start_branch // "<absent>"' "$OUTS/sess-s.json" 2>/dev/null)"
if [ "$sbS1" = "main" ]; then
  ok "H13149-1: a fresh v2 record on branch main holds start_branch main"
else
  bad "H13149-1: start_branch is '$sbS1' (want main)"
fi
git -C "$PS" checkout -q -b other
run_recorder "$PS" "$OUTS" "sess-s" >/dev/null 2>&1
rcS3=$?
sbS3="$(jq -r '.start_branch // "<absent>"' "$OUTS/sess-s.json" 2>/dev/null)"
if [ "$rcS3" -eq 0 ] && [ "$sbS3" = "$sbS1" ] && [ "$sbS3" = "main" ]; then
  ok "H13149-3: a v2 resume on another branch keeps start_branch main"
else
  bad "H13149-3: rc=$rcS3 start_branch before='$sbS1' after='$sbS3' (want rc 0, main both)"
fi
git -C "$PS" tag other
run_recorder "$PS" "$OUTS" "sess-s-tag" >/dev/null 2>&1
sbS4="$(jq -r '.start_branch // "<absent>"' "$OUTS/sess-s-tag.json" 2>/dev/null)"
if ! git -C "$PS" rev-parse --verify --quiet refs/tags/other >/dev/null; then
  bad "H13149-4: the fixture has no tag named other"
elif [ "$sbS4" = "other" ]; then
  ok "H13149-4: a tag named like the branch does not change start_branch"
else
  bad "H13149-4: start_branch is '$sbS4' (want other)"
fi
git -C "$PS" checkout -q --detach
run_recorder "$PS" "$OUTS" "sess-s-detached" >/dev/null 2>&1
if [ -f "$OUTS/sess-s-detached.json" ] && [ "$(jq -r 'has("start_branch")' "$OUTS/sess-s-detached.json")" = "false" ] \
  && [ "$(jq -r '.anchor_ref // ""' "$OUTS/sess-s-detached.json")" != "" ]; then
  ok "H13149-2: a detached HEAD writes a v2 record with no start_branch"
else
  bad "H13149-2: detached record: $(cat "$OUTS/sess-s-detached.json" 2>/dev/null || echo '<no record>')"
fi

apos26="$(awk '/\$\($/ {inside=1; next} inside && /^[[:space:]]*\)/ {inside=0} inside && /^[[:space:]]*#/ && index($0, "\047") {print FILENAME ":" FNR ": " $0}' "$RECORDER")"
if [ -z "$apos26" ]; then
  ok "row26a: no apostrophe in a comment inside a multi-line \$( ) in the recorder"
else
  bad "row26a: bash 3.2 misparses these lines: $apos26"
fi
if /bin/bash -c '[ "${BASH_VERSINFO[0]}" -lt 4 ]' 2>/dev/null; then
  OUT26="$T/row26/out"
  printf '{"session_id":"sess-26"}' \
    | CLAUDE_PROJECT_DIR="$P25" HIMMEL_HOOK_INTEGRITY_DIR="$OUT26" /bin/bash "$RECORDER" 2>"$T/row26.err"
  rc26=$?
  if [ "$rc26" -eq 0 ] \
    && [ -n "$(jq -r '.pins["marketplace/plugins/himmel-ops/hooks/deliver.mjs"] // empty' "$OUT26/sess-26.json" 2>/dev/null)" ]; then
    ok "row26b: recorder under /bin/bash $(/bin/bash -c 'echo $BASH_VERSION') writes the pins"
  else
    bad "row26b: rc=$rc26 err=$(head -3 "$T/row26.err") record=$(cat "$OUT26/sess-26.json" 2>/dev/null || echo '<no record>')"
  fi
else
  printf 'SKIP %s\n' "row26b: /bin/bash is not bash 3 on this host (row26a still guards the source)"
fi

# shellcheck source=scripts/lib/testlib-late-mkdir.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/testlib-late-mkdir.sh"
cat > "$T/late-lock.sh" <<'EOF_LATE'
#!/usr/bin/env bash
set -uo pipefail
HIL_LOCK_WAIT_MS=1000
# shellcheck source=/dev/null
. "$1"
rec="$2"
trap ': > "$rec.done"' EXIT
mkdir() { command mkdir "$@" && echo yes >> "$rec.made"; }
hil_lock_acquire "$rec" || exit 0
echo in >> "$rec.in"
met=0
for _ in $(seq 600); do
  if [ -e "$rec.done" ] || [ "$(wc -l < "$rec.in")" -ge 2 ]; then met=1; break; fi
  sleep 0.1
done
[ "$met" = 1 ] || echo 'the other caller never came' >> "$rec.in"
grep -qx "pid=$$" "$rec.lock/owner" || echo 'lost the lock' >> "$rec.in"
hil_lock_release "$rec"
EOF_LATE
for mode27 in once late; do
  D27="$T/row27-$mode27"
  REC27="$D27/sess-27.json"
  mkdir -p "$D27"
  late_mkdir "$D27/bin" 'sess-27.json.lock' "$mode27" || bad "row27 $mode27: stand-in mkdir"
  pids27=()
  for i27 in 1 2; do
    PATH="$D27/bin:$PATH" bash "$T/late-lock.sh" "$LOCK_LIB" "$REC27" 2> "$D27/err.$i27" &
    pids27+=($!)
  done
  for pid27 in "${pids27[@]}"; do wait "$pid27" || bad "row27 $mode27: a caller broke: $(cat "$D27"/err.?)"; done
  met27=$(find "$D27/bin" -name 'looked.*' | grep -c .)
  made27=$(grep -c yes "$REC27.made")
  if [ "$met27" -eq 2 ] && { [ "$mode27" = once ] || [ "$made27" -ge 2 ]; }; then
    ok "row27 $mode27 mkdir: two callers claim the lock at the same moment"
  else
    bad "row27 $mode27 mkdir: no race: $met27 met, mkdir said yes $made27 times"
  fi
  if [ "$(cat "$REC27.in" 2>/dev/null)" = in ]; then
    ok "row27 $mode27 mkdir: one of two gets the lock"
  else
    bad "row27 $mode27 mkdir: want one holder, got: $(tr '\n' ';' < "$REC27.in")"
  fi
  if [ ! -e "$REC27.lock" ]; then
    ok "row27 $mode27 mkdir: no lock is left behind"
  else
    bad "row27 $mode27 mkdir: a lock is left behind"
  fi
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
