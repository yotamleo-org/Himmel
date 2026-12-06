#!/usr/bin/env bash
# Hermetic tests for scripts/setup/check-user-slug.sh and for
# setup.sh's step [0.5/9] wiring.
#
# The thing under test is a DISPOSITION, not a resolver: the resolver itself is
# covered by scripts/test-user-slug-resolve.sh. What matters here is that an
# unresolved slug leaves the install running (rc=3, never rc=1), says what that
# costs, and is still visible after "Setup complete." scrolls past.
#
# PLATFORM GUARD: POSIX bash 3.2+, testing scripts/setup/check-user-slug.sh;
# fixtures use POSIX shell plus git.
set -uo pipefail

here="$(cd -- "$(dirname -- "$0")" && pwd)"
script="$here/check-user-slug.sh"
setup_sh="$(cd -- "$here/.." && pwd)/setup.sh"
PASS=0; FAIL=0; TMP_ROOT=""
# shellcheck disable=SC2329,SC2317
cleanup() { [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ] && rm -rf "$TMP_ROOT" 2>/dev/null; return 0; }
trap cleanup EXIT
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "want='$2' got='$3'"; fi; }
assert_has() { if grep -q -F -- "$2" <<< "$3"; then pass "$1"; else fail "$1" "missing: $2"; fi; }
assert_lacks() { if grep -q -F -- "$2" <<< "$3"; then fail "$1" "unexpectedly present: $2"; else pass "$1"; fi; }

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/check-user-slug.XXXXXX") || {
  echo "FAIL: mktemp -d failed" >&2; exit 1;
}
if command -v cygpath >/dev/null 2>&1; then TMP_ROOT=$(cygpath -m "$TMP_ROOT"); fi

export HOME="$TMP_ROOT/home"; mkdir -p "$HOME"
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM 2>/dev/null || true
export GIT_CONFIG_NOSYSTEM=1
gh() { return 1; }
export -f gh

REPO="$TMP_ROOT/repo"
git init -q "$REPO"
git -C "$REPO" config user.email "test@test.invalid"
git -C "$REPO" remote add origin https://github.com/test/test.git

run() { ( cd "$REPO" && bash "$script" ); }

echo "TEST: resolved -> rc=0, stdout is the bare slug"
out=$(USER_SLUG=alice run 2>/dev/null); rc=$?
assert_eq "resolved rc=0" "0" "$rc"
assert_eq "stdout is exactly the slug" "alice" "$out"
err=$(USER_SLUG=alice run 2>&1 >/dev/null)
assert_has "stderr names the source" "USER_SLUG env" "$err"

echo "TEST: unresolved -> rc=3 (the advisory code), never rc=1"
git -C "$REPO" config --unset user.name 2>/dev/null || true
out=$(USER_SLUG='' run 2>/dev/null); rc=$?
assert_eq "unresolved rc=3" "3" "$rc"
assert_eq "unresolved stdout is empty" "" "$out"

err=$(USER_SLUG='' run 2>&1 >/dev/null)
assert_has "diagnostic is a WARN, since the run continues" "WARN user-slug" "$err"
assert_lacks "and is NOT framed as a fatal ERR" "ERR user-slug" "$err"
assert_has "says the setup continues" "Setup CONTINUES" "$err"
assert_has "names the consequence" "handover buckets" "$err"
assert_has "remedy 1: the env var" "USER_SLUG" "$err"
assert_has "remedy 2: the forge CLI" "gh auth login" "$err"
assert_has "remedy 3: the git identity" "git config" "$err"
assert_has "says no re-run of setup is needed" "no re-run of setup" "$err"

echo "TEST: --dotenv-root resolves the way a consumer does"
ENV_ROOT="$TMP_ROOT/envroot"; mkdir -p "$ENV_ROOT"
printf 'USER_SLUG=your-slug\n' > "$ENV_ROOT/.env.example"

run_env() { ( cd "$REPO" && bash "$script" --dotenv-root "$ENV_ROOT" ); }

out=$(USER_SLUG='' run_env 2>/dev/null); rc=$?
assert_eq "no .env -> still rc=3" "3" "$rc"

printf 'USER_SLUG=filled-by-operator\n' > "$ENV_ROOT/.env"
out=$(USER_SLUG='' run_env 2>/dev/null); rc=$?
assert_eq ".env value -> rc=0" "0" "$rc"
assert_eq ".env value is the resolved slug" "filled-by-operator" "$out"

printf 'USER_SLUG=your-slug\n' > "$ENV_ROOT/.env"
out=$(USER_SLUG='' run_env 2>/dev/null); rc=$?
assert_eq "placeholder .env -> still rc=3" "3" "$rc"
assert_eq "placeholder is never printed as a slug" "" "$out"
err=$(USER_SLUG='' run_env 2>&1 >/dev/null)
assert_has "placeholder rejection says why" "still .env.example's placeholder" "$err"

printf 'USER_SLUG=from-file\n' > "$ENV_ROOT/.env"
out=$(USER_SLUG=from-env run_env 2>/dev/null); rc=$?
assert_eq "env outranks .env" "from-env" "$out"

out=$( ( cd "$REPO" && bash "$script" --dotenv-root ) 2>/dev/null); rc=$?
assert_eq "--dotenv-root with no value -> usage rc=2" "2" "$rc"
out=$( ( cd "$REPO" && bash "$script" --bogus ) 2>/dev/null); rc=$?
assert_eq "unknown flag -> usage rc=2" "2" "$rc"

out=$( ( cd "$REPO" && bash "$script" --dotenv-root "$ENV_ROOT" extra ) 2>/dev/null); rc=$?
assert_eq "trailing arg after --dotenv-root <dir> -> usage rc=2" "2" "$rc"

echo "TEST: setup.sh step [0.5/9] wiring"
setup_src=$(cat "$setup_sh")
assert_has "step 0.5 calls check-user-slug.sh" "setup/check-user-slug.sh" "$setup_src"
assert_has "an unresolved slug is recorded for the footer" "_user_slug_manual=1" "$setup_src"
assert_has "the footer names the skipped step" "STILL MANUAL: USER_SLUG" "$setup_src"
assert_has "the footer re-probes with .env bridged in" "--dotenv-root" "$setup_src"
assert_has "the unverified row prescribes the .env-aware command" \
  "check-user-slug.sh --dotenv-root ." "$setup_src"
assert_eq "both probes bridge .env, not only the footer" "2" \
  "$(grep -c 'check-user-slug\.sh" --dotenv-root' "$setup_sh")"

s_line=$(grep -n '\[0\.5/9\] Resolving USER_SLUG' "$setup_sh" | head -1 | cut -d: -f1)
e_line=$(grep -n '\[1/9\] Installing pre-commit' "$setup_sh" | head -1 | cut -d: -f1)
if [ -n "$s_line" ] && [ -n "$e_line" ] && [ "$e_line" -gt "$s_line" ]; then
  block=$(sed -n "${s_line},${e_line}p" "$setup_sh")
  assert_lacks "step 0.5 no longer aborts the install" "exit 1" "$block"
else
  fail "could not locate the [0.5/9]..[1/9] block" "start=$s_line end=$e_line"
fi

echo
echo "TEST: setup.sh footer classification (known rc=3 vs. unverified)"
# shellcheck disable=SC2016 # single-quoted on purpose: matching setup.sh's literal "$_user_slug_manual", not expanding our own
footer_start=$(grep -n '^if \[ "\$_user_slug_manual" = "1" \]; then$' "$setup_sh" | head -1 | cut -d: -f1)
footer_end_marker=$(grep -n '^echo "NEXT:' "$setup_sh" | head -1 | cut -d: -f1)
if [ -z "$footer_start" ] || [ -z "$footer_end_marker" ]; then
  fail "could not locate the footer block markers" "start=$footer_start end_marker=$footer_end_marker"
else
  footer_end=$((footer_end_marker - 1))
  footer_block=$(sed -n "${footer_start},${footer_end}p" "$setup_sh")

  FOOTER_REPO="$TMP_ROOT/footer-repo"
  mkdir -p "$FOOTER_REPO/scripts/setup"

  run_footer() {
    local probe_rc="$1" initial_rc="$2"
    printf '#!/usr/bin/env bash\nexit %s\n' "$probe_rc" > "$FOOTER_REPO/scripts/setup/check-user-slug.sh"
    chmod +x "$FOOTER_REPO/scripts/setup/check-user-slug.sh"
    ( set -uo pipefail
      # shellcheck disable=SC2034 # read by footer_block via eval below, invisible to static analysis
      REPO_ROOT="$FOOTER_REPO"
      _user_slug_manual=1
      _slug_rc=$initial_rc
      eval "$footer_block"
      echo "MANUAL=$_user_slug_manual"
    )
  }

  out=$(run_footer 5 3)
  assert_has "known rc=3 keeps the confident row" "STILL MANUAL: USER_SLUG did not resolve" "$out"
  assert_lacks "known rc=3 is not relabeled 'could NOT be verified'" "could NOT be verified" "$out"

  out=$(run_footer 7 9)
  assert_has "unverified state gets its own row, with the footer's own rc" "STILL MANUAL: USER_SLUG could NOT be verified (check-user-slug.sh exited rc=7)" "$out"
  assert_lacks "unverified state does not claim confident non-resolution" "did not resolve (see [0.5/9]" "$out"

  out=$(run_footer 0 9)
  assert_has "a successful footer re-probe clears the manual flag" "MANUAL=0" "$out"
fi

echo
echo "TEST: broken probe (sourced lib unreachable) -> rc=4, never 0/2/3"
BROKEN_ROOT="$TMP_ROOT/broken-probe/scripts/setup"
mkdir -p "$BROKEN_ROOT"
cp "$script" "$BROKEN_ROOT/check-user-slug.sh"
run_broken() { USER_SLUG='' bash "$BROKEN_ROOT/check-user-slug.sh"; }
out=$(run_broken 2>/dev/null); rc=$?
assert_eq "broken probe rc=4 (not 0, 2 or 3)" "4" "$rc"
assert_eq "broken probe prints nothing to stdout" "" "$out"
err=$(run_broken 2>&1 >/dev/null)
assert_has "stderr says the probe itself did not run" "the probe itself did not run" "$err"
assert_has "stderr names the unreachable lib path" "user-slug.sh" "$err"

echo
echo "TEST: broken probe (load_dotenv call fails) -> rc=4, never 0/2/3"
BROKEN2_ROOT="$TMP_ROOT/broken-load-dotenv-call"
mkdir -p "$BROKEN2_ROOT/scripts/setup" "$BROKEN2_ROOT/scripts/lib"
cp "$script" "$BROKEN2_ROOT/scripts/setup/check-user-slug.sh"
cat > "$BROKEN2_ROOT/scripts/lib/user-slug.sh" <<'STUB'
user_slug_verify() { return 1; }
STUB
cat > "$BROKEN2_ROOT/scripts/lib/load-dotenv.sh" <<'STUB'
load_dotenv() { return 1; }
STUB
run_broken2() { USER_SLUG='' bash "$BROKEN2_ROOT/scripts/setup/check-user-slug.sh" --dotenv-root "$BROKEN2_ROOT"; }
out=$(run_broken2 2>/dev/null); rc=$?
assert_eq "load_dotenv call failure rc=4 (not 0, 2 or 3)" "4" "$rc"
assert_eq "load_dotenv call failure prints nothing to stdout" "" "$out"
err=$(run_broken2 2>&1 >/dev/null)
assert_has "stderr says the --dotenv-root probe itself did not run" "the --dotenv-root probe itself did not run" "$err"
assert_has "stderr says load_dotenv failed" "load_dotenv failed" "$err"

echo
echo "TEST: suite isolation actually holds"
assert_eq "GIT_CONFIG_NOSYSTEM is exported (not just GIT_CONFIG_SYSTEM unset)" "1" "${GIT_CONFIG_NOSYSTEM:-}"

echo
echo "test summary: $PASS passed, $FAIL failed"
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
