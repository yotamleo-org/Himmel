#!/usr/bin/env bash
# scripts/upstreams/test-drift-fix-cadence.sh — hermetic suite for the nightly
# upstream-drift repair cadence: two workers, HIMMEL-DriftFix
# (/drift-fix) and HIMMEL-ForkResync (/fork-resync).
#
# Never touches the real scheduler: crontab is replaced by a fake via
# DRIFTFIX_CRONTAB, the runner dir by DRIFTFIX_BAT_DIR, and
# the himmel root by DRIFTFIX_HIMMEL_ROOT pointing at a stub tree. The stub tree
# deliberately omits scripts/lib/ensure-workspace-trust.sh so the arm path's
# workspace pre-seed short-circuits instead of writing to the real ~/.claude.json.
#
# bash 3.2-safe (macOS ships 3.2): no mapfile, no associative arrays.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CADENCE="$SCRIPT_DIR/drift-fix-cadence.sh"

fails=0
pass() { echo "  ok   — $1"; }
fail() { echo "  FAIL — $1"; fails=$((fails + 1)); }

assert_rc() {
  local want="$1" label="$2"; shift 2
  local out rc
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" -eq "$want" ]; then pass "$label (rc=$rc)"
  else fail "$label — expected rc=$want got rc=$rc; output: $out"; fi
}

assert_has() {
  local hay="$1" needle="$2" label="$3"
  case "$hay" in
    *"$needle"*) pass "$label" ;;
    *) fail "$label — '$needle' not found in output" ;;
  esac
}

assert_lacks() {
  local hay="$1" needle="$2" label="$3"
  case "$hay" in
    *"$needle"*) fail "$label — '$needle' unexpectedly present" ;;
    *) pass "$label" ;;
  esac
}

make_root() {
  local root
  root=$(mktemp -d)
  mkdir -p "$root/scripts/upstreams" "$root/.claude/commands"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$root/scripts/check-plugin-drift.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$root/scripts/upstreams/apply-drift-bump.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$root/scripts/upstreams/apply-tool-upgrade.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$root/scripts/upstreams/resync-fork.sh"
  printf 'stub runbook\n' > "$root/.claude/commands/drift-fix.md"
  printf 'stub runbook\n' > "$root/.claude/commands/fork-resync.md"
  printf '%s' "$root"
}

make_fake_crontab() {
  local state="$1" f="$1/crontab"
  cat > "$f" <<'FAKE'
#!/usr/bin/env bash
state="$(dirname "$0")"
if [ -f "$state/cron_fail" ]; then
  echo "crontab: totally unexpected failure" >&2; exit 7
fi
case "${1:-}" in
  -l)
    if [ -f "$state/tab" ]; then cat "$state/tab"; exit 0; fi
    echo "no crontab for tester" >&2; exit 1 ;;
  -)
    if [ -f "$state/install_fail" ]; then
      echo "crontab: simulated install failure" >&2; exit 9
    fi
    cat > "$state/tab"; exit 0 ;;
esac
exit 0
FAKE
  chmod +x "$f"
  printf '%s' "$f"
}

make_stub_claude() {
  local f="$1/claude"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$f"
  chmod +x "$f"
  printf '%s' "$f"
}

echo "[test-drift-fix-cadence] an unknown system is refused before probing tools"
out=$(DRIFTFIX_PLATFORM=beos bash "$CADENCE" status 2>&1); rc=$?
if [ "$rc" -eq 2 ]; then pass "beos status is rc=2"; else fail "beos status rc=$rc: $out"; fi
assert_has "$out" "unsupported platform" "beos is rejected at the platform gate"

echo "[test-drift-fix-cadence] usage + arg validation"
assert_rc 1 "no subcommand is rc=1" bash "$CADENCE"
assert_rc 1 "unknown subcommand is rc=1" bash "$CADENCE" bogus
assert_rc 0 "--help is rc=0" bash "$CADENCE" --help
assert_rc 1 "bad --time rejected" bash "$CADENCE" arm --time 25:00
assert_rc 1 "non-numeric --time rejected" bash "$CADENCE" arm --time noon
assert_rc 1 "--time with no value rejected" bash "$CADENCE" arm --time
assert_rc 1 "bad --resync-time rejected" bash "$CADENCE" arm --resync-time 25:99
assert_rc 1 "--resync-time with no value rejected" bash "$CADENCE" arm --resync-time
assert_rc 1 "--model with no value rejected" bash "$CADENCE" arm --model
assert_rc 1 "--model with shell metacharacters rejected" bash "$CADENCE" arm --model 'sonnet; rm -rf /'
assert_rc 1 "--time is arm-only" bash "$CADENCE" status --time 05:00
assert_rc 1 "--resync-time is arm-only" bash "$CADENCE" status --resync-time 05:30
assert_rc 1 "--model is arm-only" bash "$CADENCE" disarm --model sonnet
assert_rc 1 "unknown flag rejected" bash "$CADENCE" arm --nope
assert_rc 1 "bad --time is rc=1 even on an unsupported platform" \
  env DRIFTFIX_PLATFORM=plan9 bash "$CADENCE" arm --time 99:99
assert_rc 2 "unsupported platform is rc=2" \
  env DRIFTFIX_PLATFORM=plan9 bash "$CADENCE" arm

echo "[test-drift-fix-cadence] missing payload is rc=2, never a silent arm"
state=$(mktemp -d); fake_cron=$(make_fake_crontab "$state"); fake_claude=$(make_stub_claude "$state")
assert_rc 2 "absent payload blocks arming" \
  env DRIFTFIX_PLATFORM=posix DRIFTFIX_HIMMEL_ROOT="$state" \
      DRIFTFIX_CRONTAB="$fake_cron" DRIFTFIX_BAT_DIR="$state/bat" \
      DRIFTFIX_CLAUDE="$fake_claude" bash "$CADENCE" arm
root=$(make_root)
rm -f "$root/scripts/upstreams/apply-tool-upgrade.sh"
assert_rc 2 "absent vendor-CLI upgrader blocks arming" \
  env DRIFTFIX_PLATFORM=posix DRIFTFIX_HIMMEL_ROOT="$root" \
      DRIFTFIX_CRONTAB="$fake_cron" DRIFTFIX_BAT_DIR="$state/bat" \
      DRIFTFIX_CLAUDE="$fake_claude" bash "$CADENCE" arm
rm -rf "$root"
root=$(make_root)
rm -f "$root/scripts/upstreams/apply-drift-bump.sh"
assert_rc 2 "absent pin bumper blocks arming" \
  env DRIFTFIX_PLATFORM=posix DRIFTFIX_HIMMEL_ROOT="$root" \
      DRIFTFIX_CRONTAB="$fake_cron" DRIFTFIX_BAT_DIR="$state/bat" \
      DRIFTFIX_CLAUDE="$fake_claude" bash "$CADENCE" arm
rm -rf "$root"
root=$(make_root)
rm -f "$root/.claude/commands/fork-resync.md"
assert_rc 2 "absent /fork-resync runbook blocks arming" \
  env DRIFTFIX_PLATFORM=posix DRIFTFIX_HIMMEL_ROOT="$root" \
      DRIFTFIX_CRONTAB="$fake_cron" DRIFTFIX_BAT_DIR="$state/bat" \
      DRIFTFIX_CLAUDE="$fake_claude" bash "$CADENCE" arm
rm -rf "$root"
root=$(make_root)
rm -f "$root/scripts/upstreams/resync-fork.sh"
assert_rc 2 "absent fork resync script blocks arming" \
  env DRIFTFIX_PLATFORM=posix DRIFTFIX_HIMMEL_ROOT="$root" \
      DRIFTFIX_CRONTAB="$fake_cron" DRIFTFIX_BAT_DIR="$state/bat" \
      DRIFTFIX_CLAUDE="$fake_claude" bash "$CADENCE" arm
rm -rf "$root" "$state"

echo "[test-drift-fix-cadence] claude must resolve at arm time"
root=$(make_root); state=$(mktemp -d); fake_cron=$(make_fake_crontab "$state"); fake_claude=$(make_stub_claude "$state")
assert_rc 2 "a DRIFTFIX_CLAUDE pointing at nothing blocks arming" \
  env DRIFTFIX_PLATFORM=posix DRIFTFIX_HIMMEL_ROOT="$root" \
      DRIFTFIX_CRONTAB="$fake_cron" DRIFTFIX_BAT_DIR="$state/bat" \
      DRIFTFIX_CLAUDE="$state/no-such-claude" bash "$CADENCE" arm
rm -rf "$root" "$state"

echo "[test-drift-fix-cadence] POSIX (crontab) arm — both workers"
root=$(make_root); state=$(mktemp -d); fake_cron=$(make_fake_crontab "$state"); fake_claude=$(make_stub_claude "$state")
cron_env() {
  env DRIFTFIX_PLATFORM=posix DRIFTFIX_HIMMEL_ROOT="$root" \
      DRIFTFIX_CRONTAB="$fake_cron" DRIFTFIX_BAT_DIR="$state/bat" \
      HIMMEL_PROVENANCE_DIR="$state/provenance" \
      DRIFTFIX_CLAUDE="$fake_claude" "$@"
}

out=$(cron_env bash "$CADENCE" arm --dry-run 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "posix dry-run arm exits 0"; else fail "posix dry-run arm rc=$rc: $out"; fi
assert_has "$out" "00 05 * * *" "dry-run shows the default 05:00 drift schedule"
assert_has "$out" "30 05 * * *" "dry-run shows the default 05:30 resync schedule"
assert_has "$out" "# HIMMEL-DriftFix" "drift cron entry is marker-tagged"
assert_has "$out" "# HIMMEL-ForkResync" "resync cron entry is marker-tagged"
assert_has "$out" "/drift-fix" "drift runner fires the /drift-fix runbook"
assert_has "$out" "/fork-resync" "resync runner fires the /fork-resync runbook"
assert_has "$out" "scripts/upstreams.json" "resync prompt selects registered fork entries, not qmd only"
assert_has "$out" "block" "resync prompt scopes to entries with a fork block (not a hardcoded plugin name)"
assert_has "$out" "regression" "resync prompt defers a non-additive result's regression-or-known-gap call to each entry's own note"
assert_has "$out" "--push" "unattended resync prompt explicitly forbids the push path"
assert_has "$out" "fork-rebase" "drift prompt makes a conflicting fork sync a fork-rebase step in the same run"
assert_has "$out" "deferral" "drift prompt names deferral as the thing a conflicting fork must never become"
assert_has "$out" "REBASED" "drift prompt reports each fork as CURRENT, REBASED in this fix or HELD"
assert_has "$out" "OWED" "drift prompt lists the OWED state for a default-branch fast-forward"
assert_has "$out" "< /dev/null" "runner gives the session stdin EOF"
assert_lacks "$out" "--print" "runner never uses --print (subscription billing)"
assert_lacks "$out" " -p " "runner never uses -p (subscription billing)"
assert_has "$out" "--model sonnet" "runner pins the model explicitly"
assert_has "$out" "himmel-cadence-runner-format:" "runner carries the format stamp"
if [ ! -f "$state/tab" ]; then pass "dry-run installed no crontab"; else fail "dry-run wrote a crontab"; fi
if [ ! -f "$state/bat/drift-fix.sh" ] && [ ! -f "$state/bat/fork-resync.sh" ]; then
  pass "dry-run wrote no runners"
else
  fail "dry-run wrote a runner"
fi

out=$(cron_env bash "$CADENCE" arm --time 06:30 --resync-time 07:15 --model haiku 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "posix arm exits 0"; else fail "posix arm rc=$rc: $out"; fi
assert_has "$out" "drift-fix-cadence ARMED" "arm prints the summary banner"
if [ -f "$state/tab" ]; then
  tab=$(cat "$state/tab")
  assert_has "$tab" "30 06 * * *" "--time landed in the drift worker's cron schedule"
  assert_has "$tab" "15 07 * * *" "--resync-time landed in the resync worker's cron schedule"
  assert_lacks "$tab" "30 07 * * *" "--resync-time did not change the drift worker's schedule"
  assert_has "$tab" "# HIMMEL-DriftFix" "drift entry is marker-tagged"
  assert_has "$tab" "# HIMMEL-ForkResync" "resync entry is marker-tagged"
  pass "crontab installed with both entries"
  jobs=$(HIMMEL_PROVENANCE_DIR="$state/provenance" bash -c '. "$1/lib/provenance.sh" && . "$1/lib/provenance-read.sh" && prov_read_load >/dev/null && prov_read_units --kind job | jq -r ".unit + \" ours=\" + (.ours|tostring) + \" scheduler=\" + .fields.scheduler" | LC_ALL=C sort' _ "$SCRIPT_DIR/..")
  assert_has "$jobs" "HIMMEL-DriftFix ours=true scheduler=cron" "drift worker recorded as a job row"
  assert_has "$jobs" "HIMMEL-ForkResync ours=true scheduler=cron" "resync worker recorded as a job row"
else
  fail "crontab was not installed"
fi
if [ -f "$state/bat/drift-fix.sh" ]; then
  runner=$(cat "$state/bat/drift-fix.sh")
  assert_has "$runner" "--model haiku" "--model landed in the drift runner"
  assert_has "$runner" "cd " "drift runner cds before running claude"
  assert_has "$runner" "$root" "drift runner cds into the resolved himmel root"
  assert_has "$runner" "/drift-fix" "drift runner carries the /drift-fix prompt"
  # shellcheck disable=SC2016  # literal '$log' is the assertion — the runner expands it at fire time, not here
  assert_has "$runner" '$log.prev' "drift runner rotates its log"
  assert_has "$runner" "[exit rc=" "drift runner stamps its exit rc for status"
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/../lib/cadence-format.sh"
  assert_has "$runner" "# himmel-cadence-runner-format: $CADENCE_RUNNER_FORMAT_VERSION" "drift runner stamps the current format"
  assert_has "$runner" "CLAUDE_CODE_OAUTH_TOKEN" "drift runner has the token-file load"
  assert_has "$runner" "HIMMEL_CLAUDE_TOKEN_FILE" "drift runner honours HIMMEL_CLAUDE_TOKEN_FILE"
  tok_dir=$(mktemp -d "${TMPDIR:-/tmp}/drift-token.XXXXXX") || exit 1
  printf '%s\n' "$runner" | awk '/^if \[ -z "\$\{CLAUDE_CODE_OAUTH_TOKEN/{p=1} p{print} p&&/^fi$/{exit}' > "$tok_dir/snippet.sh"
  printf 'fake-token-123\n' > "$tok_dir/tok"
  # shellcheck disable=SC2016  # the inner sh expands the variables, not this shell
  tok_got=$(env -i PATH=/usr/bin:/bin HIMMEL_CLAUDE_TOKEN_FILE="$tok_dir/tok" /bin/sh -c '. "$1"; exec /bin/sh -c '\''printf "<%s>" "${CLAUDE_CODE_OAUTH_TOKEN-UNSET}"'\''' _ "$tok_dir/snippet.sh")
  if [ "$tok_got" = "<fake-token-123>" ]; then pass "drift runner snippet exports the token file's first line"; else fail "drift runner snippet gave '$tok_got'"; fi
  rm -rf "$tok_dir"
  if [ -x "$state/bat/drift-fix.sh" ]; then pass "drift runner is executable"; else fail "drift runner is not executable"; fi
else
  fail "drift-fix.sh runner was not written"
fi
if [ -f "$state/bat/fork-resync.sh" ]; then
  runner=$(cat "$state/bat/fork-resync.sh")
  assert_has "$runner" "--model haiku" "--model landed in the resync runner"
  assert_has "$runner" "/fork-resync" "resync runner fires /fork-resync, not /drift-fix"
  assert_lacks "$runner" "/drift-fix" "resync runner does not carry the drift prompt"
  assert_has "$runner" "fork-resync.log" "resync runner carries its own log path"
  if [ -x "$state/bat/fork-resync.sh" ]; then pass "resync runner is executable"; else fail "resync runner is not executable"; fi
else
  fail "fork-resync.sh runner was not written"
fi

echo "[test-drift-fix-cadence] POSIX dedup: rc=3 when only ONE worker is armed"
cp "$state/tab" "$state/tab.full"
grep -v '# HIMMEL-ForkResync' "$state/tab.full" > "$state/tab"
out=$(cron_env bash "$CADENCE" arm 2>&1); rc=$?
if [ "$rc" -eq 3 ]; then pass "dedup refuses when only the drift worker is armed (rc=3)"; else fail "expected rc=3, got rc=$rc: $out"; fi
assert_has "$out" "already armed: HIMMEL-DriftFix." "dedup message names the armed worker"
assert_lacks "$out" "HIMMEL-ForkResync" "dedup message does not mention the unarmed worker"
mv "$state/tab.full" "$state/tab"

echo "[test-drift-fix-cadence] --only re-arms one task and never switches the other on"
cp "$state/tab" "$state/tab.full"; cp "$state/bat/drift-fix.sh" "$state/drift.before"
{ printf '# 30 06 * * * /x/d.sh # HIMMEL-DriftFix\n'; grep '# HIMMEL-ForkResync' "$state/tab.full"; } > "$state/tab"
out=$(cron_env bash "$CADENCE" arm --force --only fork-resync --resync-time 07:45 --model haiku 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "--only fork-resync exits 0"; else fail "--only fork-resync rc=$rc: $out"; fi
tab=$(cat "$state/tab")
assert_has "$tab" "45 07 * * *" "--only fork-resync re-armed it at its time"
if [ "$(grep -v '^#' "$state/tab" | grep -c '# HIMMEL-ForkResync')" -eq 1 ]; then pass "--only fork-resync leaves one fork row, not the old one beside the new"; else fail "--only fork-resync left more or less than one fork row: $tab"; fi
if [ "$(grep -v '^#' "$state/tab" | grep -c 'HIMMEL-DriftFix')" -eq 0 ]; then pass "the switched-off drift worker stays off"; else fail "--only fork-resync armed the drift worker: $tab"; fi
assert_has "$tab" "# 30 06 * * * /x/d.sh # HIMMEL-DriftFix" "the commented drift row is kept"
if cmp -s "$state/drift.before" "$state/bat/drift-fix.sh"; then pass "the drift runner is untouched"; else fail "--only fork-resync rewrote the drift runner"; fi
assert_rc 1 "--only refuses an unknown task" cron_env bash "$CADENCE" arm --only nope
assert_rc 1 "--only is refused outside arm" cron_env bash "$CADENCE" disarm --only drift-fix
mv "$state/tab.full" "$state/tab"

echo "[test-drift-fix-cadence] POSIX dedup + force (both workers armed)"
assert_rc 3 "second arm is refused (dedup, both workers armed)" cron_env bash "$CADENCE" arm
out=$(cron_env bash "$CADENCE" arm --force --time 08:00 --resync-time 08:30 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "--force replaces"; else fail "--force rc=$rc: $out"; fi
tab=$(cat "$state/tab")
assert_has "$tab" "00 08 * * *" "--force re-armed the drift worker at the new time"
assert_has "$tab" "30 08 * * *" "--force re-armed the resync worker at the new time"
drift_entries=$(printf '%s\n' "$tab" | grep -cF "# HIMMEL-DriftFix")
resync_entries=$(printf '%s\n' "$tab" | grep -cF "# HIMMEL-ForkResync")
if [ "$drift_entries" -eq 1 ]; then pass "--force left exactly one drift entry (no duplicate)"; else fail "--force left $drift_entries drift entries"; fi
if [ "$resync_entries" -eq 1 ]; then pass "--force left exactly one resync entry (no duplicate)"; else fail "--force left $resync_entries resync entries"; fi

echo "[test-drift-fix-cadence] POSIX --force re-arm with a failing install keeps old runners + entries"
before_drift=$(cat "$state/bat/drift-fix.sh")
before_resync=$(cat "$state/bat/fork-resync.sh")
before_tab=$(cat "$state/tab")
touch "$state/install_fail"
out=$(cron_env bash "$CADENCE" arm --force --time 09:00 --resync-time 09:30 --model opus 2>&1); rc=$?
if [ "$rc" -eq 4 ]; then pass "failed install under --force is rc=4"; else fail "expected rc=4, got rc=$rc: $out"; fi
assert_has "$out" "runners left in place" "failure message explains runners are left in place"
after_drift=$(cat "$state/bat/drift-fix.sh")
after_resync=$(cat "$state/bat/fork-resync.sh")
after_tab=$(cat "$state/tab")
if [ "$before_drift" = "$after_drift" ]; then
  pass "no runner promoted to its final path on write failure (drift runner byte-identical)"
else
  fail "drift runner content changed despite the failed install"
fi
if [ "$before_resync" = "$after_resync" ]; then
  pass "no runner promoted to its final path on write failure (resync runner byte-identical)"
else
  fail "resync runner content changed despite the failed install"
fi
assert_lacks "$after_drift" "--model opus" "restored drift runner does not carry the never-installed --model opus"
assert_lacks "$after_resync" "--model opus" "restored resync runner does not carry the never-installed --model opus"
if [ "$before_tab" = "$after_tab" ]; then
  pass "cron --force re-arm with failing install keeps old runners + entries (crontab untouched)"
else
  fail "crontab changed despite the failed install"
fi
rm -f "$state/install_fail"

echo "[test-drift-fix-cadence] POSIX: mid-loop runner-write failure restores ALL pre-existing runners (CR round 5)"
before_drift=$(cat "$state/bat/drift-fix.sh")
before_resync=$(cat "$state/bat/fork-resync.sh")
before_tab=$(cat "$state/tab")
rm -f "$state/bat/fork-resync.sh"
mkdir -p "$state/bat/fork-resync.sh"
out=$(cron_env bash "$CADENCE" arm --force --time 10:00 --resync-time 10:30 --model haiku 2>&1); rc=$?
if [ "$rc" -eq 4 ]; then pass "mid-loop write failure is rc=4"; else fail "expected rc=4, got rc=$rc: $out"; fi
assert_has "$out" "could not write" "failure message names the write failure"
after_drift=$(cat "$state/bat/drift-fix.sh")
if [ "$before_drift" = "$after_drift" ]; then
  pass "worker processed BEFORE the mid-loop failure was restored to its pre-existing content"
else
  fail "worker processed before the mid-loop failure was left mutated (half-armed cadence)"
fi
assert_lacks "$after_drift" "--model haiku" "restored drift runner does not carry the never-installed --model haiku"
after_tab=$(cat "$state/tab")
if [ "$before_tab" = "$after_tab" ]; then
  pass "crontab untouched -- cron_install was never reached"
else
  fail "crontab changed despite the mid-loop write failure"
fi
rm -rf "$state/bat/fork-resync.sh"
printf '%s' "$before_resync" > "$state/bat/fork-resync.sh"
chmod +x "$state/bat/fork-resync.sh"

echo "[test-drift-fix-cadence] POSIX status + disarm"
out=$(cron_env bash "$CADENCE" status 2>&1)
assert_has "$out" "ARMED" "status reports ARMED"
assert_has "$out" "HIMMEL-DriftFix" "status names the drift worker"
assert_has "$out" "HIMMEL-ForkResync" "status names the resync worker"
case "$out" in *DUPLICATE*) fail "status flags a single entry as duplicate" ;; *) pass "status does not flag single entries" ;; esac
cp "$state/tab" "$state/tab.single"
grep -F "# HIMMEL-DriftFix" "$state/tab.single" | head -1 >>"$state/tab"
out=$(cron_env bash "$CADENCE" status 2>&1)
assert_has "$out" "[DUPLICATE: 2 cron entries]" "status flags a doubled drift worker with its count"
sed '/# HIMMEL-DriftFix/s/^/#/' "$state/tab.single" >"$state/tab"
out=$(cron_env bash "$CADENCE" status 2>&1)
assert_has "$out" "not armed  HIMMEL-DriftFix" "a commented-out drift entry reads as not armed"
assert_has "$out" "ARMED      HIMMEL-ForkResync" "the live entry beside it still reads as armed"
assert_rc 3 "arm without --force does not switch a commented-out entry back on" cron_env bash "$CADENCE" arm
cp "$state/tab.single" "$state/tab"
out=$(cron_env bash "$CADENCE" disarm --dry-run 2>&1)
assert_has "$out" "DRY" "disarm --dry-run is a preview"
if [ -f "$state/bat/drift-fix.sh" ] && [ -f "$state/bat/fork-resync.sh" ]; then
  pass "disarm --dry-run kept both runners"
else
  fail "disarm --dry-run removed a runner"
fi
out=$(cron_env bash "$CADENCE" disarm 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "disarm exits 0"; else fail "disarm rc=$rc: $out"; fi
tab=$(cat "$state/tab")
if grepq "$tab" -F "# HIMMEL-DriftFix"; then
  fail "disarm left the drift cron entry behind"
else
  pass "disarm removed the drift cron entry"
fi
if grepq "$tab" -F "# HIMMEL-ForkResync"; then
  fail "disarm left the resync cron entry behind"
else
  pass "disarm removed the resync cron entry"
fi
if [ ! -f "$state/bat/drift-fix.sh" ] && [ ! -f "$state/bat/fork-resync.sh" ]; then
  pass "disarm removed both runners"
else
  fail "disarm left a runner behind"
fi
out=$(cron_env bash "$CADENCE" disarm 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "disarm is idempotent"; else fail "second disarm rc=$rc: $out"; fi
assert_has "$out" "no-op" "second disarm says it was a no-op"
out=$(cron_env bash "$CADENCE" status 2>&1)
assert_has "$out" "not armed" "status reports not armed after disarm"
rm -rf "$root" "$state"

echo "[test-drift-fix-cadence] POSIX: a failed crontab read never reads as 'not armed'"
root=$(make_root); state=$(mktemp -d); fake_cron=$(make_fake_crontab "$state"); fake_claude=$(make_stub_claude "$state")
touch "$state/cron_fail"
assert_rc 2 "crontab -l failure is fail-closed rc=2 on arm" \
  env DRIFTFIX_PLATFORM=posix DRIFTFIX_HIMMEL_ROOT="$root" \
      DRIFTFIX_CRONTAB="$fake_cron" DRIFTFIX_BAT_DIR="$state/bat" \
      DRIFTFIX_CLAUDE="$fake_claude" bash "$CADENCE" arm
assert_rc 2 "crontab -l failure is fail-closed rc=2 on disarm" \
  env DRIFTFIX_PLATFORM=posix DRIFTFIX_HIMMEL_ROOT="$root" \
      DRIFTFIX_CRONTAB="$fake_cron" DRIFTFIX_BAT_DIR="$state/bat" \
      DRIFTFIX_CLAUDE="$fake_claude" bash "$CADENCE" disarm
rm -rf "$root" "$state"

echo "[test-drift-fix-cadence] the runner basenames are registered for staleness probes"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/cadence-format.sh"
case " $CADENCE_RUNNER_BASENAMES " in
  *" drift-fix "*) pass "drift-fix is in CADENCE_RUNNER_BASENAMES" ;;
  *) fail "drift-fix missing from CADENCE_RUNNER_BASENAMES — himmel-doctor/himmel-update will not see a stale runner" ;;
esac
case " $CADENCE_RUNNER_BASENAMES " in
  *" fork-resync "*) pass "fork-resync is in CADENCE_RUNNER_BASENAMES" ;;
  *) fail "fork-resync missing from CADENCE_RUNNER_BASENAMES — himmel-doctor/himmel-update will not see a stale runner" ;;
esac

echo "[test-drift-fix-cadence] the drift-fix runbook brings every fork current"
df_core="$SCRIPT_DIR/../../.claude/commands/drift-fix.md"
df_refs="step2a-vendor-clis step2b-marketplaces step2c-forks step6-ticket"
runbook=$(cat "$df_core") || fail "drift-fix.md could not be read"
for r in $df_refs; do
  assert_has "$runbook" "Read \`scripts/upstreams/drift-fix-ref/$r.md\`" "drift-fix core points at drift-fix-ref/$r.md"
  if [ -f "$SCRIPT_DIR/drift-fix-ref/$r.md" ] && [ -r "$SCRIPT_DIR/drift-fix-ref/$r.md" ]; then pass "drift-fix-ref/$r.md exists and is readable"; else fail "drift-fix-ref/$r.md missing or unreadable"; fi
done
df_count=$(find "$SCRIPT_DIR/drift-fix-ref" -name '*.md' | wc -l | tr -d ' ')
if [ "$df_count" = 4 ]; then pass "drift-fix-ref holds exactly the 4 named files"; else fail "drift-fix-ref holds $df_count files, expected 4"; fi
for r in $df_refs; do
  if df_text=$(cat "$SCRIPT_DIR/drift-fix-ref/$r.md"); then runbook="$runbook
$df_text"; else fail "drift-fix-ref/$r.md could not be read"; fi
done
assert_has "$runbook" "fork-rebase step" "runbook has a fork-rebase step"
assert_has "$runbook" "REBASED in this fix" "runbook reports a fork as CURRENT, REBASED in this fix or HELD"
assert_has "$runbook" "operator hold" "runbook leaves a fork behind only for an operator hold"
assert_lacks "$runbook" "qmd is the standing example" "runbook no longer parks qmd as a standing skip"
assert_lacks "$runbook" "--push" "drift-fix never runs resync-fork.sh --push"
assert_lacks "$runbook" "force-with-lease" "drift-fix never force-pushes a fork"
assert_has "$runbook" "git -C <clone> push --atomic fork HEAD:refs/heads/himmel-main-upstream-" "drift-fix publishes a new branch and tag with a plain push"
flatbook=$(printf '%s' "$runbook" | tr -s '[:space:]' ' ')
assert_has "$flatbook" "--sync <owner/repo> --dry-run" "drift-fix names the audit-only --sync form, wrapped or not"
assert_lacks "$flatbook" '--sync <owner/repo>`' "drift-fix never names an unflagged --sync, wrapped or not (it force-pushes the himmel branch)"
assert_has "$runbook" "OWED to the operator (<command>)" "drift-fix report template lists the OWED state"
assert_has "$runbook" "not a failed run" "drift-fix says an OWED fork is not a failed run"
assert_has "$flatbook" "never retry the push" "drift-fix reports a failed plain push and never retries it"
assert_has "$runbook" "ls-remote --exit-code fork refs/heads/himmel-main-upstream-" "drift-fix proves the new refs are free before it pushes"
assert_has "$runbook" "bash scripts/himmel-update.sh --skip env_migration,codex" "drift-fix's unattended catch-up leaves the key migration and Codex to a person"
assert_lacks "$runbook" "bash scripts/worktree.sh prune" "drift-fix removes only its own worktree"
resyncbook=$(cat "$SCRIPT_DIR/../../.claude/commands/fork-resync.md")
assert_lacks "$resyncbook" 'resync-fork.sh <name> --push`' "fork-resync no longer allows resync-fork.sh --push to publish"
assert_has "$resyncbook" "git -C <clone> push --atomic fork HEAD:refs/heads/himmel-main-upstream-" "fork-resync publishes a new branch and tag with a plain push"
assert_has "$resyncbook" "ls-remote --exit-code fork refs/heads/himmel-main-upstream-" "fork-resync proves the new refs are free before it pushes"
assert_has "$(printf '%s' "$resyncbook" | tr -s '[:space:]' ' ')" "never retry the push" "fork-resync reports a failed plain push and never retries it"
assert_has "$(cat "$CADENCE")" "run --sync only with --dry-run" "the resync prompt allows --sync only as --dry-run"


echo "[test-drift-fix-cadence] the runner finds the user's own programs under cron's PATH"
root=$(make_root); state=$(mktemp -d -t drift-path.XXXXXX) || exit 1; fake_cron=$(make_fake_crontab "$state")
mkdir -p "$root/scripts/lib" "$state/home/.local/bin" "$state/home/.bun/bin" "$state/nodebin"
cp "$SCRIPT_DIR/../lib/resolve-bun.sh" "$root/scripts/lib/resolve-bun.sh"
for prog in "$state/home/.local/bin/codex" "$state/home/.local/bin/rtk" "$state/home/.bun/bin/bun" \
    "$state/nodebin/node" "$state/nodebin/codex"; do
  printf '#!/bin/sh\nexit 0\n' > "$prog"; chmod +x "$prog"
done
printf '#!/bin/sh\necho "ran recorded node"\n' > "$state/nodebin/node"
printf '#!/bin/sh\necho "ran local codex"\n' > "$state/home/.local/bin/codex"
# shellcheck disable=SC2016  # the stub expands these when it runs
printf '#!/bin/sh\nfor p in codex rtk bun node; do echo "found $p=$(command -v $p)"; done\nnode\ncodex\n' > "$state/home/.local/bin/claude"
chmod +x "$state/home/.local/bin/claude"
fake_claude="$state/home/.local/bin/claude"
PATH="$state/nodebin:$PATH" cron_env bash "$CADENCE" arm >/dev/null 2>&1
env -i HOME="$state/home" PATH=/usr/bin:/bin /bin/sh "$state/bat/drift-fix.sh"
log=$(cat "$state/bat/drift-fix.log" 2>/dev/null)
assert_has "$log" "found codex=$state/home/.local/bin/codex" "the user's codex is found, ahead of one beside node"
assert_has "$log" "found rtk=$state/home/.local/bin/rtk" "rtk is found under cron's PATH"
assert_has "$log" "found bun=$state/home/.bun/bin/bun" "bun is found under cron's PATH"
assert_has "$log" "found node=$state/nodebin/node" "the node recorded at arm time is found"
printf '#!/bin/sh\nexit 0\n' > "$state/home/.local/bin/node"; chmod +x "$state/home/.local/bin/node"
env -i HOME="$state/home" PATH=/usr/bin:/bin /bin/sh "$state/bat/drift-fix.sh"
log=$(cat "$state/bat/drift-fix.log" 2>/dev/null)
assert_has "$log" "ran recorded node" "the recorded node stays ahead of one in ~/.local/bin"
assert_has "$log" "ran local codex" "a local node does not move the other codex ahead of the user's copy"
rm -rf "$root" "$state"

echo ""
if [ "$fails" -eq 0 ]; then
  echo "[test-drift-fix-cadence] all checks passed"
  exit 0
fi
echo "[test-drift-fix-cadence] $fails check(s) FAILED"
exit 1
