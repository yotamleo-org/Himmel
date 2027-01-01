#!/usr/bin/env bash
# scripts/upstreams/test-upstream-watch-cadence.sh — hermetic suite for the
# daily upstream-watch scheduler cadence.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CADENCE="$SCRIPT_DIR/upstream-watch-cadence.sh"
HIMMEL_REPO_ROOT=$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)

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

make_root() {
  local root
  root=$(mktemp -d "${TMPDIR:-/tmp}/upstream-watch-cadence-test-root.XXXXXX")
  mkdir -p "$root/scripts/upstreams"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$root/scripts/upstreams/upstream-watch.sh"
  chmod +x "$root/scripts/upstreams/upstream-watch.sh"
  printf '%s' "$root"
}

make_fake_crontab() {
  local state="$1" f="$1/crontab"
  cat > "$f" <<'FAKE'
#!/usr/bin/env bash
state="$(dirname "$0")"
echo "$*" >> "$state/calls"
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

make_anchor() {
  local state="$1" anchor="$1/anchor"
  mkdir -p "$anchor/scripts/lib" "$state/external-handover"
  ln -sf "$HIMMEL_REPO_ROOT/scripts/lib/load-dotenv.sh" "$anchor/scripts/lib/load-dotenv.sh"
  printf 'HANDOVER_DIR=%s\n' "$state/external-handover" > "$anchor/.env"
  printf '%s' "$anchor"
}

make_bare_anchor() {
  local state="$1" anchor="$1/anchor-bare"
  mkdir -p "$anchor/scripts/lib" "$anchor/handovers"
  ln -sf "$HIMMEL_REPO_ROOT/scripts/lib/load-dotenv.sh" "$anchor/scripts/lib/load-dotenv.sh"
  ( cd "$anchor" && git init -q && git config user.email t@t.test && git config user.name t && git add -A && git commit -q -m init )
  printf '%s' "$anchor"
}

new_scratch_posix() {
  local state
  state=$(mktemp -d "${TMPDIR:-/tmp}/upstream-watch-cadence-test-posix.XXXXXX")
  make_fake_crontab "$state" >/dev/null
  printf '%s' "$state"
}

run_cadence_posix() {
  local state="$1"; shift
  local anchor; anchor=$(make_anchor "$state")
  env -u HANDOVER_DIR \
    HIMMEL_CONFIG_DIR="$state/no-config" \
    UPSTREAMWATCH_CRONTAB="$state/crontab" \
    UPSTREAMWATCH_BAT_DIR="$state/bat" \
    UPSTREAMWATCH_HIMMEL_ROOT="$state/root" \
    UPSTREAMWATCH_ANCHOR_ROOT="$anchor" \
    UPSTREAMWATCH_PLATFORM=posix \
    HIMMEL_OBSERVABILITY_CONFIG="$state/observability.json" \
    HIMMEL_PROVENANCE_DIR="$state/provenance" \
    HIMMEL_CRONTAB_LOCK="$state/cron.lock" \
    bash "$CADENCE" "$@"
}

run_cadence_posix_anchor() {
  local state="$1" anchor="$2"; shift 2
  ( cd "$anchor" && env -u HANDOVER_DIR \
      HIMMEL_CONFIG_DIR="$state/no-config" \
      UPSTREAMWATCH_CRONTAB="$state/crontab" \
      UPSTREAMWATCH_BAT_DIR="$state/bat" \
      UPSTREAMWATCH_HIMMEL_ROOT="$state/root" \
      UPSTREAMWATCH_ANCHOR_ROOT="$anchor" \
      UPSTREAMWATCH_PLATFORM=posix \
      HIMMEL_OBSERVABILITY_CONFIG="$state/observability.json" \
      HIMMEL_PROVENANCE_DIR="$state/provenance" \
      HIMMEL_CRONTAB_LOCK="$state/cron.lock" \
      bash "$CADENCE" "$@" )
}

registry_has_task() {
  local reg="$1"
  [ -f "$reg" ] && jq -e '.expected_tasks // [] | index("HIMMEL-UpstreamWatch")' "$reg" >/dev/null 2>&1
}

echo "== test: dropped Windows scheduler is refused before probing tools =="
for platform in windows msys cygwin win32 MINGW64_NT; do
  out=$(UPSTREAMWATCH_PLATFORM="$platform" bash "$CADENCE" status 2>&1); rc=$?
  if [ "$rc" -eq 2 ]; then pass "$platform status is rc=2"; else fail "$platform status rc=$rc: $out"; fi
  assert_has "$out" "unsupported platform" "$platform is rejected at the platform gate"
done

echo "== test: bad --time rejected =="
out=$(UPSTREAMWATCH_PLATFORM=windows bash "$CADENCE" arm --time nonsense 2>&1); rc=$?
if [ "$rc" -eq 1 ]; then pass "bad --time (rc=1)"; else fail "bad --time — expected rc=1 got rc=$rc; output: $out"; fi
assert_has "$out" "--time must be HH:MM" "bad --time: rejected for the right reason"

echo "== test: POSIX arm =="
pstate=$(new_scratch_posix); proot=$(make_root); mv "$proot" "$pstate/root"
out=$(run_cadence_posix "$pstate" arm 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "posix arm: rc=0"; else fail "posix arm: expected rc=0 got rc=$rc; output: $out"; fi
assert_has "$out" "ARMED" "posix arm: reports ARMED"
if [ -f "$pstate/bat/upstream-watch.sh" ]; then
  pass "posix arm: runner published"
else
  fail "posix arm: runner not published at $pstate/bat/upstream-watch.sh"
fi
if [ -f "$pstate/tab" ] && grep -q "HIMMEL-UpstreamWatch" "$pstate/tab"; then
  pass "posix arm: cron entry installed"
else
  fail "posix arm: cron entry missing from fake tab"
fi
if registry_has_task "$pstate/observability.json"; then
  pass "posix arm: registered in scratch registry"
else
  fail "posix arm: HIMMEL-UpstreamWatch missing from scratch registry"
fi
jobs=$(HIMMEL_PROVENANCE_DIR="$pstate/provenance" bash -c '. "$1/lib/provenance.sh" && . "$1/lib/provenance-read.sh" && prov_read_load >/dev/null && prov_read_units --kind job | jq -r ".unit + \" ours=\" + (.ours|tostring) + \" scheduler=\" + .fields.scheduler"' _ "$SCRIPT_DIR/..")
assert_has "$jobs" "HIMMEL-UpstreamWatch ours=true scheduler=cron" "posix arm: recorded the cron job row (ours, cron)"

echo "== test: POSIX runner alerts on failure, clears on success =="
. "$SCRIPT_DIR/../lib/cadence-runner-exec.sh"
for want in 2 0 10; do
  escr="$pstate/exec-$want"
  got=0
  cadence_exec_runner "$pstate/bat/upstream-watch.sh" "$pstate/root/scripts/upstreams/upstream-watch.sh" "$want" "$escr" \
    "$pstate/root/scripts/luna/cadence-alert.sh" || got=$?
  alerts=$(cat "$escr/alerts" 2>/dev/null)
  case "$want" in
    2)  assert_has "$alerts" "fail upstream-watch rc-2" "posix runner: rc 2 alerts fail"
        if [ "$got" -eq 2 ]; then pass "posix runner: rc 2 propagates"; else fail "posix runner: rc 2 expected exit 2 got $got"; fi ;;
    0)  assert_has "$alerts" "clear upstream-watch" "posix runner: rc 0 clears"
        if [ "$got" -eq 0 ]; then pass "posix runner: rc 0 exits 0"; else fail "posix runner: rc 0 expected exit 0 got $got"; fi ;;
    10) assert_has "$alerts" "clear upstream-watch" "posix runner: rc 10 (delta handled) clears, never pages"
        if [ "$got" -eq 0 ]; then pass "posix runner: rc 10 maps to exit 0"; else fail "posix runner: rc 10 expected exit 0 got $got"; fi ;;
  esac
done

echo "== test: POSIX status (armed) + dedup =="
out=$(run_cadence_posix "$pstate" status 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "posix status: rc=0"; else fail "posix status: expected rc=0 got rc=$rc"; fi
assert_has "$out" "ARMED" "posix status: reports ARMED"
case "$out" in *DUPLICATE*) fail "posix status: single entry flagged duplicate" ;; *) pass "posix status: single entry not flagged" ;; esac
cp "$pstate/tab" "$pstate/tab.single"
head -1 "$pstate/tab.single" >>"$pstate/tab"
out=$(run_cadence_posix "$pstate" status 2>&1)
assert_has "$out" "[DUPLICATE: 2 cron entries]" "posix status: flags a doubled entry with its count"
cp "$pstate/tab.single" "$pstate/tab"
printf '  # %s\n' "$(head -1 "$pstate/tab.single")" >>"$pstate/tab"
out=$(run_cadence_posix "$pstate" status 2>&1)
assert_has "$out" "ARMED" "posix status: live row with commented copy still ARMED"
case "$out" in *DUPLICATE*) fail "posix status: commented copy beside live row counted as duplicate" ;; *) pass "posix status: commented copy beside live row not counted as duplicate" ;; esac
printf '  # %s\n' "$(head -1 "$pstate/tab.single")" >"$pstate/tab"
out=$(run_cadence_posix "$pstate" status 2>&1)
assert_has "$out" "not armed" "posix status: commented-out row alone reports not armed"
assert_rc 3 "posix dedup: arm without --force still refuses commented-out row" run_cadence_posix "$pstate" arm
out=$(run_cadence_posix "$pstate" disarm 2>&1); rc=$?
if [ "$rc" -eq 0 ] && ! grep -qF "HIMMEL-UpstreamWatch" "$pstate/tab" 2>/dev/null; then
  pass "posix disarm: removes commented-out row"
else
  fail "posix disarm: did not remove commented-out row (rc=$rc)"
fi
cp "$pstate/tab.single" "$pstate/tab"
assert_rc 3 "posix dedup: re-arm without --force" run_cadence_posix "$pstate" arm

echo "== test: POSIX arm leaves runner unchanged when crontab install fails =="
pstate2=$(new_scratch_posix); proot2=$(make_root); mv "$proot2" "$pstate2/root"
touch "$pstate2/install_fail"
out=$(run_cadence_posix "$pstate2" arm 2>&1); rc=$?
if [ "$rc" -eq 4 ]; then pass "posix install-fail: rc=4"; else fail "posix install-fail: expected rc=4 got rc=$rc; output: $out"; fi
assert_has "$out" "crontab install failed" "posix install-fail: reports install failure"
if [ -f "$pstate2/bat/upstream-watch.sh" ]; then
  fail "posix install-fail: runner must not be created when crontab install fails"
else
  pass "posix install-fail: runner not created when crontab install fails"
fi
if ls "$pstate2/bat"/.upstream-watch.sh.* >/dev/null 2>&1; then
  fail "posix install-fail: stray staged runner left behind"
else
  pass "posix install-fail: staged runner cleaned up on failed install"
fi
if [ -f "$pstate2/tab" ]; then
  fail "posix install-fail: no cron entry should have been installed"
else
  pass "posix install-fail: no cron entry installed"
fi
rm -f "$pstate2/install_fail"
run_cadence_posix "$pstate2" arm --time 06:00 >/dev/null 2>&1
printf '# OLD-RUNNER-SENTINEL\n' >> "$pstate2/bat/upstream-watch.sh"
old_runner_sum=$(cksum < "$pstate2/bat/upstream-watch.sh")
touch "$pstate2/install_fail"
out=$(run_cadence_posix "$pstate2" arm --force --time 07:30 2>&1); rc=$?
if [ "$rc" -eq 4 ]; then pass "posix force install-fail: rc=4"; else fail "posix force install-fail: expected rc=4 got rc=$rc"; fi
assert_has "$out" "previous cadence and runner left unchanged" "posix force install-fail: reports previous cadence stays intact"
if grep -qF '# OLD-RUNNER-SENTINEL' "$pstate2/bat/upstream-watch.sh" && [ "$(cksum < "$pstate2/bat/upstream-watch.sh")" = "$old_runner_sum" ]; then
  pass "posix force install-fail: existing runner stays byte-identical when crontab write fails"
else
  fail "posix force install-fail: existing runner was overwritten despite failed crontab write"
fi
pstate2b=$(new_scratch_posix); proot2b=$(make_root); mv "$proot2b" "$pstate2b/root"
mkdir -p "$pstate2b/failmv"
cat > "$pstate2b/failmv/mv" <<'MVEOF'
#!/usr/bin/env bash
case "$*" in *upstream-watch.sh*) exit 1 ;; esac
exec /bin/mv "$@"
MVEOF
chmod +x "$pstate2b/failmv/mv"
out=$(PATH="$pstate2b/failmv:$PATH" run_cadence_posix "$pstate2b" arm 2>&1); rc=$?
if [ "$rc" -eq 4 ]; then pass "posix fresh mv-fail: rc=4"; else fail "posix fresh mv-fail: expected rc=4 got rc=$rc"; fi
assert_has "$out" "failed to publish runner" "posix fresh mv-fail: reports publish failure"
st=$(run_cadence_posix "$pstate2b" status 2>&1)
if [ -f "$pstate2b/tab" ] && case "$st" in *"not armed"*) true ;; *) false ;; esac; then
  pass "posix fresh mv-fail: crontab installed before mv and rolled back to not armed"
else
  fail "posix fresh mv-fail: expected crontab install-then-rollback to not armed"
fi
if ls "$pstate2b/bat"/.upstream-watch.sh.* >/dev/null 2>&1; then
  fail "posix fresh mv-fail: stray staged runner left behind"
else
  pass "posix fresh mv-fail: staged runner cleaned up"
fi
run_cadence_posix "$pstate2b" arm --time 06:00 >/dev/null 2>&1
printf '# FORCE-MV-SENTINEL\n' >> "$pstate2b/bat/upstream-watch.sh"
out=$(PATH="$pstate2b/failmv:$PATH" run_cadence_posix "$pstate2b" arm --force --time 07:30 2>&1); rc=$?
if [ "$rc" -eq 4 ]; then pass "posix force mv-fail: rc=4"; else fail "posix force mv-fail: expected rc=4 got rc=$rc"; fi
assert_has "$out" "crontab updated, but failed to publish runner" "posix force mv-fail: prints retry guidance"
if grep -qF '# FORCE-MV-SENTINEL' "$pstate2b/bat/upstream-watch.sh"; then
  pass "posix force mv-fail: existing runner stays intact when replacement publish fails"
else
  fail "posix force mv-fail: existing runner lost or changed"
fi
if ls "$pstate2b/bat"/.upstream-watch.sh.* >/dev/null 2>&1; then
  fail "posix force mv-fail: stray staged runner left behind"
else
  pass "posix force mv-fail: staged runner cleaned up"
fi
rm -f "$pstate2b/bat/upstream-watch.sh"
out=$(PATH="$pstate2b/failmv:$PATH" run_cadence_posix "$pstate2b" arm --force --time 08:30 2>&1); rc=$?
if [ "$rc" -eq 4 ]; then pass "posix force missing-runner mv-fail: rc=4"; else fail "posix force missing-runner mv-fail: expected rc=4 got rc=$rc"; fi
st=$(run_cadence_posix "$pstate2b" status 2>&1)
case "$st" in
  *"not armed"*) pass "posix force missing-runner mv-fail: status reports not armed instead of pointing at missing runner" ;;
  *) fail "posix force missing-runner mv-fail: left ARMED row pointing at missing runner" ;;
esac

echo "== test: POSIX disarm removes cron entry AND registry entry =="
out=$(run_cadence_posix "$pstate" disarm 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "posix disarm: rc=0"; else fail "posix disarm: expected rc=0 got rc=$rc; output: $out"; fi
assert_has "$out" "cadence disarmed" "posix disarm: confirms disarmed"
if [ -f "$pstate/tab" ] && grep -q "HIMMEL-UpstreamWatch" "$pstate/tab"; then
  fail "posix disarm: cron entry still present"
else
  pass "posix disarm: cron entry removed"
fi
if registry_has_task "$pstate/observability.json"; then
  fail "posix disarm: HIMMEL-UpstreamWatch still in registry"
else
  pass "posix disarm: registry entry removed"
fi

echo "== test: POSIX dry-run arm makes no changes =="
pstate3=$(new_scratch_posix); proot3=$(make_root); mv "$proot3" "$pstate3/root"
out=$(run_cadence_posix "$pstate3" arm --dry-run 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "posix dry-run arm: rc=0"; else fail "posix dry-run arm: expected rc=0 got rc=$rc"; fi
assert_has "$out" "dry-run complete" "posix dry-run arm: reports dry-run complete"
if [ -f "$pstate3/bat/upstream-watch.sh" ]; then
  fail "posix dry-run arm: runner should not be published"
else
  pass "posix dry-run arm: no runner published"
fi
if [ -f "$pstate3/tab" ]; then
  fail "posix dry-run arm: cron entry should not be installed"
else
  pass "posix dry-run arm: no cron entry installed"
fi

echo "== test: POSIX arm refuses when no external HANDOVER_DIR resolves =="
pstate4=$(new_scratch_posix); proot4=$(make_root); mv "$proot4" "$pstate4/root"
bare4=$(make_bare_anchor "$pstate4")
out=$(run_cadence_posix_anchor "$pstate4" "$bare4" arm 2>&1); rc=$?
if [ "$rc" -eq 2 ]; then pass "posix arm no-handover: rc=2"; else fail "posix arm no-handover: expected rc=2 got rc=$rc; output: $out"; fi
assert_has "$out" "refusing to arm into the inline handovers/ stub" "posix arm no-handover: reports the refusal reason"
if [ -f "$pstate4/bat/upstream-watch.sh" ]; then
  fail "posix arm no-handover: runner should not have been published"
else
  pass "posix arm no-handover: no runner published"
fi
if [ -f "$pstate4/tab" ]; then
  fail "posix arm no-handover: no cron entry should have been installed"
else
  pass "posix arm no-handover: no cron entry installed"
fi

echo "== test: POSIX generated runner exports the resolved external HANDOVER_DIR =="
pstate5=$(new_scratch_posix); proot5=$(make_root); mv "$proot5" "$pstate5/root"
out=$(run_cadence_posix "$pstate5" arm 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "posix arm with handover: rc=0"; else fail "posix arm with handover: expected rc=0 got rc=$rc; output: $out"; fi
runner_body=$(cat "$pstate5/bat/upstream-watch.sh" 2>/dev/null || echo "<missing>")
assert_has "$runner_body" "HANDOVER_DIR='$pstate5/external-handover'" "posix arm with handover: runner exports the resolved external root"
assert_has "$runner_body" "export HANDOVER_DIR" "posix arm with handover: HANDOVER_DIR is exported before the payload runs"
case "$runner_body" in
  *"$pstate5/root/handovers"*) fail "posix arm with handover: runner still references the inline <repo>/handovers stub" ;;
  *) pass "posix arm with handover: never references the inline <repo>/handovers stub" ;;
esac

make_capture_root() {
  local capture="$1" root
  root=$(mktemp -d "${TMPDIR:-/tmp}/upstream-watch-cadence-test-root.XXXXXX")
  mkdir -p "$root/scripts/upstreams"
  cat > "$root/scripts/upstreams/upstream-watch.sh" <<CAPEOF
#!/usr/bin/env bash
printf '%s' "\$HANDOVER_DIR" > "$capture"
exit 0
CAPEOF
  chmod +x "$root/scripts/upstreams/upstream-watch.sh"
  printf '%s' "$root"
}

run_cadence_posix_handover() {
  local state="$1" handover="$2" anchor="$3"; shift 3
  ( cd "$anchor" && HANDOVER_DIR="$handover" \
      UPSTREAMWATCH_CRONTAB="$state/crontab" \
      UPSTREAMWATCH_BAT_DIR="$state/bat" \
      UPSTREAMWATCH_HIMMEL_ROOT="$state/root" \
      UPSTREAMWATCH_ANCHOR_ROOT="$anchor" \
      UPSTREAMWATCH_PLATFORM=posix \
      HIMMEL_OBSERVABILITY_CONFIG="$state/observability.json" \
      HIMMEL_PROVENANCE_DIR="$state/provenance" \
      HIMMEL_CRONTAB_LOCK="$state/cron.lock" \
      bash "$CADENCE" "$@" )
}

echo "== test: POSIX generated runner exports a quote/space/\$/control-byte HANDOVER_DIR byte-exact under sh =="
pstate6=$(new_scratch_posix)
capture6="$pstate6/captured-handover"
proot6=$(make_capture_root "$capture6"); mv "$proot6" "$pstate6/root"
nasty_leaf=$'it\'s $weird\x1bdir'
nasty_dir="$pstate6/handover-parent/$nasty_leaf"
mkdir -p "$nasty_dir"
anchor6=$(make_bare_anchor "$pstate6")
out=$(run_cadence_posix_handover "$pstate6" "$nasty_dir" "$anchor6" arm 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "posix arm with nasty handover: rc=0"; else fail "posix arm with nasty handover: expected rc=0 got rc=$rc; output: $out"; fi
runner6="$pstate6/bat/upstream-watch.sh"
if [ -f "$runner6" ]; then pass "posix arm with nasty handover: runner published"; else fail "posix arm with nasty handover: runner missing"; fi
SH_BIN=$(command -v dash 2>/dev/null || command -v sh)
"$SH_BIN" "$runner6" >/dev/null 2>&1; runner6_rc=$?
if [ "$runner6_rc" -eq 0 ]; then pass "posix arm with nasty handover: $SH_BIN runner exits 0"; else fail "posix arm with nasty handover: $SH_BIN runner exited $runner6_rc"; fi
printf '%s' "$nasty_dir" > "$pstate6/expected-handover"
if cmp -s "$pstate6/expected-handover" "$pstate6/captured-handover" 2>/dev/null; then
  pass "posix arm with nasty handover: $SH_BIN exports the value byte-exact"
else
  fail "posix arm with nasty handover: $SH_BIN exported a corrupted HANDOVER_DIR"
fi

echo "== test: posix_sh_quote preserves a trailing-newline value =="
quote_fn=$(mktemp -t upstream-watch-cadence-posix-sh-quote.XXXXXX)
sed -n '/^posix_sh_quote() {/,/^}/p' "$CADENCE" > "$quote_fn"
# shellcheck source=/dev/null
. "$quote_fn"
trailing_nl_val=$'trailing-newline-value\n'
quoted=$(posix_sh_quote "$trailing_nl_val")
expected="'trailing-newline-value
'"
if [ "$quoted" = "$expected" ]; then
  pass "posix_sh_quote: trailing-newline value quoted byte-exact"
else
  fail "posix_sh_quote: trailing-newline value corrupted — got: $(printf '%s' "$quoted" | od -c | tr '\n' ' ')"
fi
rm -f "$quote_fn"

echo
if [ "$fails" -eq 0 ]; then
  echo "SUMMARY: all tests passed"
  exit 0
else
  echo "SUMMARY: $fails test(s) FAILED"
  exit 1
fi
