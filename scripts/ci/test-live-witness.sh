#!/usr/bin/env bash
# shellcheck disable=SC2016  # wrapped command bodies are single-quoted on purpose: their $vars must stay literal
# scripts/ci/test-live-witness.sh — scripts/ci/live-witness.sh keeps a wrapped
# command off the station's live state and says which path it wrote.
# Platform guard: bash-only, like every suite in this family; Linux/macOS.
set -uo pipefail
_TK='HIMMEL-'

LW="$(cd "$(dirname "$0")" && pwd)/live-witness.sh"
failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

sb=$(mktemp -d "${TMPDIR:-/tmp}/lw-test.XXXXXX") || { echo "FAIL: mktemp"; exit 1; }
trap 'rm -rf "$sb"' EXIT
export HOME="$sb/outer-home"
mkdir -p "$HOME"
: > "$sb/exempt-none"
export SUITE_LIVE_EXEMPT="$sb/exempt-none"
unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME LIVE_WITNESS_ACCOUNT_HOME

if HIMMEL_LUNA_CONFIG_PATH="$sb/outer.json" HIMMEL_LANE_POLICY_PATH="$sb/outer-lanes.json" HIMMEL_POLICY_FOLLOWS_HOME=0 bash "$LW" run --label policy -- bash -c '
    [ "${HIMMEL_POLICY_FOLLOWS_HOME:-}" = 1 ] && [ -z "${HIMMEL_LUNA_CONFIG_PATH:-}${HIMMEL_LANE_POLICY_PATH:-}" ] && [ -f "$HOME/.himmel/config.json" ]'; then
  pass "policy follows the decoy home"
else
  fail "the wrapped command inherited the caller's settings"
fi

echo "== W1: a write under the decoy HOME exits 86 and names the label and the path =="
out=$(bash "$LW" run --label x -- bash -c 'mkdir -p "$HOME/.claude/p"' 2>&1)
rc=$?
if [ "$rc" -eq 86 ]; then pass "W1: exit 86"; else fail "W1: expected 86, got $rc; out: $out"; fi
if grepq "$out" -E '\[LIVE-STATE\] x — .*\.claude/p'; then pass "W1: the line names x and .claude/p"; else fail "W1: no [LIVE-STATE] line naming x and .claude/p; out: $out"; fi
if grepq "$out" -x 'live-witness: on, x, 1 hits, cmd rc=0'; then pass "W1: the summary line"; else fail "W1: no summary line; out: $out"; fi
if [ ! -e "$HOME/.claude" ]; then pass "W1: the outer HOME is untouched"; else fail "W1: the command wrote the outer HOME"; fi

echo "== W2: a write under the command's own temp dir passes =="
out=$(bash "$LW" run --label x -- bash -c 'd=$(mktemp -d "${TMPDIR:-/tmp}/lw-own.XXXXXX") && mkdir -p "$d/.claude/p" && rm -rf "$d"' 2>&1)
rc=$?
if [ "$rc" -eq 0 ]; then pass "W2: exit 0"; else fail "W2: expected 0, got $rc; out: $out"; fi
if grepq "$out" -x 'live-witness: on, x, 0 hits, cmd rc=0'; then pass "W2: the summary line"; else fail "W2: no summary line; out: $out"; fi
if grepq "$out" -F '[LIVE-STATE]'; then fail "W2: a clean command got a [LIVE-STATE] line; out: $out"; else pass "W2: no [LIVE-STATE] line"; fi

echo "== W3: the command's rc passes through =="
out=$(bash "$LW" run --label x -- bash -c 'exit 3' 2>&1)
rc=$?
if [ "$rc" -eq 3 ]; then pass "W3: exit 3"; else fail "W3: expected 3, got $rc; out: $out"; fi
if grepq "$out" -x 'live-witness: on, x, 0 hits, cmd rc=3'; then pass "W3: the summary keeps rc=3"; else fail "W3: no summary line; out: $out"; fi

echo "== W4: a hit wins over the command's rc =="
out=$(bash "$LW" run --label x -- bash -c 'mkdir -p "$HOME/.claude/p"; exit 3' 2>&1)
rc=$?
if [ "$rc" -eq 86 ]; then pass "W4: exit 86"; else fail "W4: expected 86, got $rc; out: $out"; fi
if grepq "$out" -x 'live-witness: on, x, 1 hits, cmd rc=3'; then pass "W4: the summary keeps rc=3"; else fail "W4: no summary line with rc=3; out: $out"; fi

echo "== W5: live_witness_reset refuses a home outside its lane root =="
mkdir -p "$sb/lane" "$sb/elsewhere/home" "$sb/elsewhere/hroot"
: > "$sb/elsewhere/home/keep"
(
  # shellcheck source=live-witness.sh
  . "$LW"
  live_witness_reset "$sb/lane" "$sb/elsewhere/home" "$sb/elsewhere/hroot"
)
rc=$?
if [ "$rc" -eq 2 ]; then pass "W5: returns 2"; else fail "W5: expected 2, got $rc"; fi
if [ -e "$sb/elsewhere/home/keep" ]; then pass "W5: removes nothing"; else fail "W5: removed a file outside the lane root"; fi

mkdir -p "$sb/lane/inner"
(
  # shellcheck source=live-witness.sh
  . "$LW"
  live_witness_reset "$sb/lane" "$sb/lane/../elsewhere/home" "$sb/lane/inner/hroot"
)
rc=$?
if [ "$rc" -eq 2 ]; then pass "W5: a home that climbs out of the lane through .. returns 2"; else fail "W5: expected 2 for a .. path, got $rc"; fi
if [ -e "$sb/elsewhere/home/keep" ]; then pass "W5: the .. path removed nothing"; else fail "W5: the .. path removed a file outside the lane root"; fi

echo "== W6: an account-home write exits 86 and no exempt line makes it a WARN =="
mkdir -p "$sb/acct"
printf 'x %s1 measured\n' "$_TK" > "$sb/exempt-x"
out=$(env HIMMEL_TEST_FIXTURE=1 LIVE_WITNESS_ACCOUNT_HOME="$sb/acct" SUITE_LIVE_EXEMPT="$sb/exempt-x" \
  bash "$LW" run --label x -- bash -c 'd="${LIVE_WITNESS_ACCOUNT_HOME:?}/.himmel/state/api-credit"; mkdir -p "$d" && touch -t 209901010000 "$d/x"' 2>&1)
rc=$?
if [ "$rc" -eq 86 ]; then pass "W6: exit 86"; else fail "W6: expected 86, got $rc; out: $out"; fi
if grepq "$out" -E '\[LIVE-STATE\] x — .*api-credit/x.*account home'; then pass "W6: the line names the account-home path"; else fail "W6: no account-home line; out: $out"; fi
if grepq "$out" -F 'WARN'; then fail "W6: the account-home hit was a WARN; out: $out"; else pass "W6: never a WARN"; fi
if grepq "$out" -x 'live-witness: on, x, 1 hits, cmd rc=0'; then pass "W6: the summary says 1 hits"; else fail "W6: no 1-hit summary; out: $out"; fi

echo "== W7: the XDG route lands in the decoy, never the host's directory =="
mkdir -p "$sb/xdg"
out=$(env XDG_STATE_HOME="$sb/xdg" bash "$LW" run --label x -- bash -c 'd="${XDG_STATE_HOME:-$HOME/.local/state}/himmel"; mkdir -p "$d" && : > "$d/x"' 2>&1)
rc=$?
if [ "$rc" -eq 86 ]; then pass "W7: exit 86"; else fail "W7: expected 86, got $rc; out: $out"; fi
if grepq "$out" -E '\[LIVE-STATE\] x — .*\.local/state/himmel/x'; then pass "W7: the line names .local/state/himmel/x"; else fail "W7: no line naming .local/state/himmel/x; out: $out"; fi
if [ -z "$(ls -A "$sb/xdg")" ]; then pass "W7: the host XDG_STATE_HOME stays empty"; else fail "W7: the command wrote the host XDG_STATE_HOME: $(ls -A "$sb/xdg")"; fi

echo "== W7b: an exported HANDOVER_DIR is replaced by the decoy notes root =="
mkdir -p "$sb/notes"
out=$(env HANDOVER_DIR="$sb/notes" bash "$LW" run --label x -- bash -c ': > "${HANDOVER_DIR:?}/x"' 2>&1)
rc=$?
if [ "$rc" -eq 86 ]; then pass "W7b: exit 86"; else fail "W7b: expected 86, got $rc; out: $out"; fi
if grepq "$out" -E '\[LIVE-STATE\] x — wrote x.* in the decoy handover root'; then pass "W7b: the witness names the notes write"; else fail "W7b: missing notes write; out: $out"; fi
if [ -z "$(ls -A "$sb/notes")" ]; then pass "W7b: the caller's HANDOVER_DIR stays empty"; else fail "W7b: the command wrote the caller's HANDOVER_DIR: $(ls -A "$sb/notes")"; fi

if env HANDOVER_DIR= bash "$LW" run --label x -- bash -c 'grep -Fxq "HANDOVER_DIR=${HANDOVER_DIR:?}" "$HOME/.himmel/himmel.conf"'; then
  pass "W7c: an empty export gets the configured decoy root"
else
  fail "W7c: an empty export did not get the configured decoy root"
fi
if env -u HANDOVER_DIR bash "$LW" run --label x -- bash -c '[ -z "${HANDOVER_DIR+x}" ]'; then
  pass "W7d: an unset HANDOVER_DIR stays unset"
else
  fail "W7d: the command inherited an unexpected HANDOVER_DIR"
fi

echo "== W7e: exported config and bucket folders do not lead out of the decoy =="
for seam in HIMMEL_CONFIG_DIR HIMMEL_BUCKET_DIR; do
  mkdir -p "$sb/$seam"
  out=$(env "$seam=$sb/$seam" bash "$LW" run --label x -- bash -c ': > "${!1:-$HOME/.himmel}/x"' _ "$seam" 2>&1)
  rc=$?
  if [ "$rc" -eq 86 ]; then pass "W7e $seam: exit 86"; else fail "W7e $seam: expected 86, got $rc; out: $out"; fi
  if [ -z "$(ls -A "$sb/$seam")" ]; then pass "W7e $seam: the caller's folder stays empty"; else fail "W7e $seam: the command wrote the caller's folder"; fi
done

echo "== W8: an existing .claude.json does not make an absent .claude look removed =="
mkdir -p "$sb/acct8"
printf '{}\n' > "$sb/acct8/.claude.json"
out=$(env HIMMEL_TEST_FIXTURE=1 LIVE_WITNESS_ACCOUNT_HOME="$sb/acct8" bash "$LW" run --label x -- true 2>&1)
rc=$?
if [ "$rc" -eq 0 ]; then pass "W8: a clean command exits 0"; else fail "W8: expected 0, got $rc; out: $out"; fi
if grepq "$out" -F '[LIVE-STATE]'; then fail "W8: a clean command got a [LIVE-STATE] line; out: $out"; else pass "W8: no [LIVE-STATE] line"; fi

echo "== W9: the exempt loader has no all-suites form =="
printf '* %s1 measurement\n' "$_TK" > "$sb/exempt-star"
out=$(env SUITE_LIVE_EXEMPT="$sb/exempt-star" bash "$LW" run --label x -- true 2>&1)
rc=$?
if [ "$rc" -eq 2 ]; then pass "W9: a '*' glob line exits 2"; else fail "W9: expected 2, got $rc; out: $out"; fi
for _g in '*[!/]' '*[^/]' '*[!x]' '*/test-[a-z].sh'; do
  printf '%s %s1 every suite\n' "$_g" "$_TK" > "$sb/exempt-bracket"
  out=$(env SUITE_LIVE_EXEMPT="$sb/exempt-bracket" bash "$LW" run --label x -- true 2>&1)
  rc=$?
  if [ "$rc" -eq 2 ]; then pass "W9: the bracket glob $_g exits 2"; else fail "W9: expected 2 for $_g, got $rc; out: $out"; fi
done

echo "== W10: an exempt glob's last part is plain file-name characters only =="
w10_glob() {
  printf '%s %s1 reason\n' "$2" "$_TK" > "$sb/exempt-last"
  out=$(env LC_ALL="$1" SUITE_LIVE_EXEMPT="$sb/exempt-last" bash "$LW" run --label x -- true 2>&1)
  rc=$?
  if [ "$rc" -eq 2 ]; then pass "W10: the glob $2 exits 2 ($1)"; else fail "W10: expected 2 for $2 ($1), got $rc; out: $out"; fi
  if grepq "$out" -F "names a family, not one suite file: $2 ${_TK}1"; then pass "W10: the message names the $2 line"; else fail "W10: no message naming the $2 line; out: $out"; fi
}
w10_glob C '*/!(x)'
w10_glob C '*/te+st.sh'
w10_glob C '*/té.sh'
if LC_ALL=en_US.UTF-8 bash -c 're="^[0-9]$"; [[ "²" =~ $re ]]' 2>/dev/null; then
  w10_glob en_US.UTF-8 '*/té.sh'
else
  echo "  NOTE  W10: en_US.UTF-8 does not widen [0-9] on this host, so the locale rows are not run"
fi
printf '*/scripts/foo/test-x.sh %s1 reason\n' "$_TK" > "$sb/exempt-last"
out=$(env SUITE_LIVE_EXEMPT="$sb/exempt-last" bash "$LW" run --label x -- true 2>&1)
rc=$?
if [ "$rc" -eq 0 ]; then pass "W10: a one-suite glob still loads"; else fail "W10: expected 0 for */scripts/foo/test-x.sh, got $rc; out: $out"; fi

echo "== W11: the go program counts nothing in the decoy home, and any other write under .config is still a hit =="
out=$(bash "$LW" run --label x -- bash -c '[ "$(cat "$HOME/.config/go/telemetry/mode")" = off ]' 2>&1)
rc=$?
if [ "$rc" -eq 0 ]; then pass "W11: the counters are off, and the switch itself is no hit"; else fail "W11: expected 0, got $rc; out: $out"; fi
if command -v go >/dev/null 2>&1; then
  mkdir -p "$sb/gosrc"
  printf 'module x\n' > "$sb/gosrc/go.mod"
  printf 'package main\nfunc main() {}\n' > "$sb/gosrc/main.go"
  out=$(cd "$sb/gosrc" && env GOCACHE="$sb/gocache" GOTOOLCHAIN=local GOFLAGS= bash "$LW" run --label x -- go build -o "$sb/gobin" . 2>&1)
  rc=$?
  if [ "$rc" -eq 0 ] && [ -s "$sb/gobin" ]; then pass "W11: a real go build is no hit"; else fail "W11: go build: expected 0, got $rc; out: $out"; fi
else
  echo "  NOTE  W11: no go program here, so the real build is not run"
fi
for _f in .config/x .config/himmel/x .config/go/env .config/go/telemetry/local/x.count; do
  out=$(bash "$LW" run --label x -- bash -c 'mkdir -p "$HOME/${1%/*}" && : > "$HOME/$1"' _ "$_f" 2>&1)
  rc=$?
  if [ "$rc" -eq 86 ] && grepq "$out" -F "wrote $_f"; then pass "W11: a write to $_f is a hit"; else fail "W11: $_f: expected 86 and its name, got $rc; out: $out"; fi
done
w11_hit() {
  out=$(bash "$LW" run --label x -- bash -c "$3" _ "$sb/w11-$4" 2>&1)
  rc=$?
  if [ "$rc" -eq 86 ] && grepq "$out" -F "$2"; then pass "W11: $1 is a hit"; else fail "W11: $1: expected 86 and '$2', got $rc; out: $out"; fi
}
w11_hit "a changed switch" 'wrote .config/go/telemetry/mode' 'echo on > "$HOME/.config/go/telemetry/mode"' a
w11_hit "a removed switch" 'removed .config/go/telemetry/mode' 'rm "$HOME/.config/go/telemetry/mode"' b
w11_hit "a removed .config" 'removed .config ' 'rm -rf "$HOME/.config"' c
w11_hit "a .config that is now a link to the same files" 'removed .config ' 'mv "$HOME/.config" "$1" && ln -s "$1" "$HOME/.config"' d
w11_hit "a seeded file that is now a link to the same file" 'removed .claude.json ' 'mv "$HOME/.claude.json" "$1" && ln -s "$1" "$HOME/.claude.json"' e

echo
if [ "$failures" -eq 0 ]; then
  echo "OK: all cases passed"
  exit 0
fi
echo "FAIL: $failures case(s) failed"
exit 1
