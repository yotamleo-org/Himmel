#!/usr/bin/env bash
# selector: tree-scan
#
# Usage: bash scripts/lint/test-shell-lint.sh
#
# Cases:
#   1. success criterion : staged .sh with unused var + set -e leak →
#                          both caught, exit 1
#   2. clean file        : proper set -uo pipefail, vars used → exit 0
#   3. statusline exclude : a file under scripts/statusline/ is skipped (mirror gate)
#   4. --staged mode      : lints staged shell files in a git repo, exit 1 on issue
#   5. --help             : exits 0 and prints usage
#   6. errexit variants   : set -eu / set -euo / set -o errexit all flagged;
#                          set -uo pipefail / set -o pipefail NOT flagged
# 7-10. heredoc-body set -e, --staged-from-subdir, missing-file exit 2, set -Ee.
# 11-17. CR-learnings advisory checks: regex-class,
#        mktemp template, bash32 constructs, echo-e, gnu-flag (+BSD-fallback
#        exclusion + gnu-ok exemption).
#  19. [parse] + [quote-break]: an apostrophe in prose inside a
#      single-quoted awk program; includes the parses-but-truncated shape
#      that `bash -n` cannot see, a clean negative control, and a sweep of
#      the real scripts/hooks/ corpus. 19i-19k: a valid `sed '...'file` concatenation must NOT fire, and a
#      truncated program past an earlier complete invocation on the same
#      line MUST fire.
#  18. self-check: shell-lint reports no findings against this
#      suite's own file (its fixtures/assertions are exempted from advisory
#      checks the same way shell-lint.sh exempts its own source).
#  23. [kill-after]: the pre-fix bulk-call kill_tree (fixed sleep before
#      KILL) fires; the bounded kill -0 poll and a kill-after-ok line do not.
#      `--kill-after` runs this case alone.
#
# Exit: 0 all passed, 1 any failed. bash 3.2-safe; shellcheck-clean.

set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LINT="$SCRIPT_DIR/shell-lint.sh"

[ -f "$LINT" ] || { printf 'FAIL: shell-lint.sh not found at %s\n' "$LINT"; exit 1; }

PASS=0
FAIL=0
TMP_ROOT=""
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { printf '  PASS: %s\n' "$1"; PASS=$((PASS + 1)); }
fail() {
    printf '  FAIL: %s\n' "$1"
    [ $# -ge 2 ] && printf '        %s\n' "$2"
    FAIL=$((FAIL + 1))
}
assert_contains() {
    if grepq "$3" -F -- "$2"; then pass "$1"; else fail "$1" "missing: $2"; fi
}
assert_not_contains() {
    if grepq "$3" -F -- "$2"; then fail "$1" "unexpected: $2"; else pass "$1"; fi
}

HAVE_SHELLCHECK=0
command -v shellcheck >/dev/null 2>&1 && HAVE_SHELLCHECK=1
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/shell-lint.XXXXXX")" || { echo "FATAL: mktemp -d failed" >&2; exit 1; }
[ -n "$TMP_ROOT" ] || { echo "FATAL: mktemp -d returned empty" >&2; exit 1; }

TMP_ROOT="$(CDPATH='' cd "$TMP_ROOT" && pwd -P)" || exit 1

if [ "$HAVE_SHELLCHECK" -eq 0 ]; then
    STUB_SC_BIN="$TMP_ROOT/stub-shellcheck-bin"
    mkdir -p "$STUB_SC_BIN"
    printf '#!/bin/sh\nexit 0\n' > "$STUB_SC_BIN/shellcheck"
    chmod +x "$STUB_SC_BIN/shellcheck"
    PATH="$STUB_SC_BIN:$PATH"
fi

_test_prim_probes() {
    local fixture="$TMP_ROOT/probe-filter.sh" out line
    cat > "$fixture" <<'PRIMEOF'
#!/usr/bin/env bash
set -uo pipefail
command -v flock >/dev/null 2>&1 || exit 1
command -v flock >/dev/null 2>&1 && flock -x 9
if command -v realpath >/dev/null 2>&1; then p=$(realpath "$1"); fi
command -v flock >/dev/null 2>&1 || { echo "ERR vault-stall: flock not on PATH (install util-linux)" >&2; exit 1; }
command -v flock >/dev/null 2>&1 || { echo 'ERR vault-stall: flock not on PATH' >&2; exit 1; }
command -v realpath >/dev/null 2>&1 || printf '%s\n' 'ERR: realpath not on PATH' >&2
command -v flock && flock -x 9 # prim-ok
# prim-ok:
flock -x 9
# prim-ok:
flock -x 9
printf '%s\n' prim-ok; flock -x 9
flock -x 9 # prim-ok: descriptor intentionally owned here
# prim-ok: descriptor intentionally owned here
flock -x 9
command -v flock || { echo "ERR: flock not on PATH"; flock -x 9; }
command -v realpath || echo "$(realpath "$1")"
type flock >/dev/null 2>&1
which realpath >/dev/null 2>&1
command -v realpath && p=$(realpath "$1") # prim-ok:
type flock;which realpath
command -v flock;type flock;which realpath
type flock;which realpath;flock -x 9
command -v flock || echo -e "flock unavailable"
command -v realpath || printf -- '%s\n' 'realpath unavailable'
command -v flock || printf -v message '%s\n' 'flock unavailable'
command -v realpath || echo -n "$(realpath "$1")"
command -v flock || { echo -en "flock unavailable"; flock -x 9; }
echo "ERR: \"quoted\" flock not on PATH"
printf '%s\n' "ERR: \"quoted\" flock unavailable"
echo "ERR: \\"; flock -x 9
echo flock unavailable
echo "$(date)" "flock unavailable"
printf '# prim-ok: example'; flock -x 9
printf '# prim-ok: example'
flock -x 9
printf "# prim-ok: \"example\""; flock -x 9
echo "$(realpath "$1")" "flock unavailable"
flock -x 9 # swallow-ok: advisory # prim-ok: descriptor owned here
python3 -c '
x = 1
' "$1" && mv -f "$tmpfile" "$dest" # prim-ok: atomic rename after python block
case "$x" in a) echo "flock unavailable" ;; esac
if echo "flock unavailable"; then :; fi
while printf '%s\n' "flock unavailable"; do break; done
until echo "flock unavailable"; do break; done
msg="$(echo "flock unavailable")"
echo $'couldn\'t open lock'; flock -x 9
echo "$(case "$mode" in shared) flock -s 9 ;; esac)"
echo "$(printf '%s' "text # prim-ok: example")"; flock -x 9
echo ${prefix} 'realpath unavailable'
echo ${x:-$(realpath "$1")}
echo ${json#{}; realpath "$file"
result=`printf '%s %s' \`realpath "$1"\` "$2"`
echo '\''held'\''; flock -x 9
echo foo"; flock -x 9
python3 -c '
x = 1
' "$1" && mv -f "$tmpfile" "$dest"
python3 -c '
x = 1
' "$1" && mv -f "$tmpfile" "$dest" # prim-ok: it's atomic
true
>&2 echo "flock unavailable"
PRIMEOF
    out="$(bash "$LINT" "$fixture" 2>&1)"
    for line in 4 9 11 13 14 18 25 30 33 36 38 39 50 51 52 57 58; do
        assert_contains "probe filter keeps raw flock on line $line" "[prim-lock] line $line:" "$out"
    done
    for line in 5 19 22 29 40 54 55 56; do
        assert_contains "probe filter keeps realpath on line $line" "[prim-canon] line $line:" "$out"
    done
    assert_contains "probe filter keeps unexempted mv on closing line of quoted block" "[prim-atomic] line 61:" "$out"
    for line in 3 6 7 15 17 20 23 24 26 28 31 32 34 35 40 41 45 46 47 48 49 66; do
        assert_not_contains "probe filter ignores probes, messages and reasoned exemptions on line $line" "[prim-lock] line $line:" "$out"
    done
    for line in 44 64; do
        assert_not_contains "probe filter honors prim-ok on closing line of quoted block on line $line" "[prim-atomic] line $line:" "$out"
    done
    for line in 8 21 23 24 25 27 53; do
        assert_not_contains "probe filter ignores realpath probes and messages on line $line" "[prim-canon] line $line:" "$out"
    done
}

_test_kill_after() {
    local bad="$TMP_ROOT/ka_bad.sh" good="$TMP_ROOT/ka_good.sh" ok="$TMP_ROOT/ka_ok.sh" one="$TMP_ROOT/ka_one.sh" out ec
    printf '\nCase 23: kill-after detection\n'
    cat > "$bad" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
# TERM the whole tree, then KILL whatever ignored it after a short grace
# shellcheck disable=SC2329 # invoked from the TERM trap string below
kill_tree() {
  local pids p
  pids="$(tree_pids "$1")"
  for p in $pids; do kill -TERM "$p" 2>/dev/null; done
  sleep 2
  for p in $pids; do kill -KILL "$p" 2>/dev/null; done
}
EOF
    out="$(bash "$LINT" "$bad" 2>&1)"; ec=$?
    if [ "$ec" -eq 1 ]; then pass "23a exit 1 on the pre-fix bulk-call kill_tree"; else fail "23a expected exit 1, got $ec" "$out"; fi
    assert_contains "23a [kill-after] cites the fixed sleep" "[kill-after] line 9" "$out"
    cat > "$good" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
kill_tree() {
  local pids p i=0 live=1
  pids="$(tree_pids "$1")"
  for p in $pids; do kill -TERM "$p" 2>/dev/null; done
  # the call's own pid is this shell's child and stays a zombie until the wait below, so it is not polled
  while [ "$live" -eq 1 ] && [ "$i" -lt 100 ]; do
    live=0
    for p in $pids; do [ "$p" = "$1" ] || ! kill -0 "$p" 2>/dev/null || live=1; done
    [ "$live" -eq 0 ] || { sleep 0.1; i=$((i + 1)); }
  done
  for p in $pids; do kill -KILL "$p" 2>/dev/null; done
}
EOF
    out="$(bash "$LINT" "$good" 2>&1)"; ec=$?
    if [ "$ec" -eq 0 ]; then pass "23b exit 0 on the bounded poll"; else fail "23b expected exit 0, got $ec" "$out"; fi
    assert_not_contains "23b bounded kill -0 poll before KILL is clean" "[kill-after]" "$out"
    cat > "$ok" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
kill "$1" 2>/dev/null
sleep 1 # kill-after-ok: the stub ignores TERM by design
kill -9 "$1" 2>/dev/null
EOF
    out="$(bash "$LINT" "$ok" 2>&1)"; ec=$?
    if [ "$ec" -eq 0 ]; then pass "23c exit 0 on the exempted sequence"; else fail "23c expected exit 0, got $ec" "$out"; fi
    assert_not_contains "23c # kill-after-ok exempts" "[kill-after]" "$out"
    cat > "$one" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
kill "$1"; sleep 1; kill -9 "$1"
kill -s TERM "$1"
sleep 3
kill -s KILL "$1"
kill -0 "$1" && kill -TERM "$1"
sleep 2
kill -KILL "$1"
kill "$1"; sleep 2
kill -9 "$1"
kill "$1"
sleep 2; kill -9 "$1"
EOF
    out="$(bash "$LINT" "$one" 2>&1)"
    assert_contains "23d one-line form flagged" "[kill-after] line 3" "$out"
    assert_contains "23d kill -s TERM / -s KILL form flagged" "[kill-after] line 5" "$out"
    assert_contains "23d a kill -0 probe beside the TERM does not hide it" "[kill-after] line 8" "$out"
    assert_contains "23d soft kill and sleep on one line, KILL on the next" "[kill-after] line 10" "$out"
    assert_contains "23d soft kill, then sleep and KILL on one line" "[kill-after] line 13" "$out"
    out="$(bash "$LINT" --help 2>&1)"
    assert_contains "23e --help documents [kill-after]" "[kill-after]" "$out"
}

if [ "${1:-}" = --prim-probes ]; then
    _test_prim_probes
    printf 'test summary: %d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]; exit "$?"
fi
if [ "${1:-}" = --kill-after ]; then
    _test_kill_after
    printf 'test summary: %d passed, %d failed\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]; exit "$?"
fi

printf '\nCase 1: success criterion (unused var + set -e leak)\n'

BAD="$TMP_ROOT/bad.sh"
cat > "$BAD" <<'EOF'
#!/usr/bin/env bash
set -e
unused_var="never referenced"
echo "hi"
EOF

OUT1="$(bash "$LINT" "$BAD" 2>&1)"; EC1=$?

if [ "$EC1" -eq 1 ]; then pass "exit 1 on a file with issues"; else fail "expected exit 1, got $EC1" "$OUT1"; fi
assert_contains "errexit (set -e) leak detected" "[errexit]" "$OUT1"
if [ "$HAVE_SHELLCHECK" -eq 1 ]; then
    assert_contains "shellcheck unused-var (SC2034) surfaced" "SC2034" "$OUT1"
else
    printf '  SKIP: shellcheck not installed — SC2034 assertion skipped\n'
fi
OUT1_SKIP="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" "$BAD" 2>&1)"; EC1_SKIP=$?
if [ "$EC1_SKIP" -eq 1 ]; then pass "reuse mode still fails advisory findings"; else fail "reuse mode expected exit 1, got $EC1_SKIP" "$OUT1_SKIP"; fi
assert_contains "reuse mode still checks errexit" "[errexit]" "$OUT1_SKIP"
assert_not_contains "reuse mode does not repeat ShellCheck" "[shellcheck]" "$OUT1_SKIP"

printf '\nCase 2: clean file exits 0\n'

CLEAN="$TMP_ROOT/clean.sh"
cat > "$CLEAN" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
greeting="hello"
printf '%s\n' "$greeting"
EOF

OUT2="$(bash "$LINT" "$CLEAN" 2>&1)"; EC2=$?
if [ "$EC2" -eq 0 ]; then pass "clean file exits 0"; else fail "expected exit 0, got $EC2" "$OUT2"; fi

printf '\nCase 3: scripts/statusline/ excluded\n'

mkdir -p "$TMP_ROOT/scripts/statusline"
SL="$TMP_ROOT/scripts/statusline/vendored.sh"
cat > "$SL" <<'EOF'
#!/usr/bin/env bash
set -e
unused_var="x"
EOF

OUT3="$(bash "$LINT" "$SL" 2>&1)"; EC3=$?
if [ "$EC3" -eq 0 ]; then pass "statusline file skipped (exit 0)"; else fail "expected exit 0 (excluded), got $EC3" "$OUT3"; fi
assert_not_contains "statusline findings not reported" "[errexit]" "$OUT3"

printf '\nCase 4: --staged mode\n'

REPO="$TMP_ROOT/repo"
mkdir -p "$REPO"
(
    cd "$REPO" || exit 1
    git init -q
    git config user.email t@t.t
    git config user.name t
    printf '\xEF\xBB\xBF' > staged.sh
    cat >> staged.sh <<'EOF'
#!/usr/bin/env bash
set -e
echo hi
EOF
    printf '#!/usr/bin/env bash\nset -uo pipefail\necho clean\n' > unstaged.sh
    git add staged.sh
)
OUT4="$(cd "$REPO" && bash "$LINT" --staged 2>&1)"; EC4=$?
if [ "$EC4" -eq 1 ]; then pass "--staged exits 1 on a staged issue"; else fail "expected exit 1, got $EC4" "$OUT4"; fi
assert_contains "--staged reports the staged file" "staged.sh" "$OUT4"
assert_not_contains "--staged ignores the unstaged file" "unstaged.sh" "$OUT4"

printf '\nCase 5: --help\n'

HELP="$(bash "$LINT" --help 2>&1)"; HEC=$?
if [ "$HEC" -eq 0 ]; then pass "--help exits 0"; else fail "--help expected 0, got $HEC"; fi
assert_contains "--help mentions --staged" "--staged" "$HELP"

printf '\nCase 6: errexit variant detection\n'

for variant in "set -eu" "set -euo pipefail" "set -o errexit"; do
    f="$TMP_ROOT/ee.sh"
    printf '#!/usr/bin/env bash\n%s\necho hi\n' "$variant" > "$f"
    o="$(bash "$LINT" "$f" 2>&1)"; e=$?
    if [ "$e" -eq 1 ] && grepq "$o" -F "[errexit]"; then
        pass "errexit flagged: '$variant'"
    else
        fail "errexit should be flagged: '$variant'" "$o"
    fi
done

for ok in "set -uo pipefail" "set -o pipefail" "set -u"; do
    f="$TMP_ROOT/ok.sh"
    printf '#!/usr/bin/env bash\n%s\necho ok\n' "$ok" > "$f"
    o="$(bash "$LINT" "$f" 2>&1)"; e=$?
    if grepq "$o" -F "[errexit]"; then
        fail "errexit FALSE positive: '$ok'" "$o"
    else
        pass "errexit not flagged (correct): '$ok'"
    fi
done

printf '\nCase 7: heredoc-body set -e is not a false positive\n'

HD="$TMP_ROOT/heredoc.sh"
cat > "$HD" <<'OUTER'
#!/usr/bin/env bash
set -uo pipefail
cat > /dev/null <<'INNER'
set -e
INNER
echo finished
OUTER

OUT7="$(bash "$LINT" "$HD" 2>&1)"; EC7=$?
if [ "$EC7" -eq 0 ]; then pass "heredoc-body set -e not flagged (exit 0)"; else fail "expected exit 0, got $EC7" "$OUT7"; fi
assert_not_contains "no errexit false positive on heredoc body" "[errexit]" "$OUT7"

printf '\nCase 8: --staged from a subdirectory\n'

mkdir -p "$REPO/sub/deeper"
OUT8="$(cd "$REPO/sub/deeper" && bash "$LINT" --staged 2>&1)"; EC8=$?
if [ "$EC8" -eq 1 ]; then pass "--staged from subdir still finds the staged issue"; else fail "expected exit 1 from subdir, got $EC8" "$OUT8"; fi
assert_contains "--staged from subdir reports the staged file" "staged.sh" "$OUT8"

printf '\nCase 9: all-missing explicit input is not a false clean\n'

OUT9="$(bash "$LINT" "$TMP_ROOT/does-not-exist.sh" 2>&1)"; EC9=$?
if [ "$EC9" -eq 2 ]; then pass "all-missing explicit input exits 2"; else fail "expected exit 2, got $EC9" "$OUT9"; fi
assert_not_contains "missing-file run does not report clean" "clean (" "$OUT9"

printf '\nCase 10: set -Ee flagged\n'

EE2="$TMP_ROOT/ee2.sh"
printf '#!/usr/bin/env bash\nset -Ee\necho hi\n' > "$EE2"
OUT10="$(bash "$LINT" "$EE2" 2>&1)"; EC10=$?
if [ "$EC10" -eq 1 ] && grepq "$OUT10" -F "[errexit]"; then
    pass "set -Ee flagged as errexit"
else
    fail "set -Ee should be flagged" "$OUT10"
fi

printf '\nCase 11: regex-class detection\n'
RC_BAD="$TMP_ROOT/rc_bad.sh"
cat > "$RC_BAD" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
grep -E '\s+' file
EOF
OUT11="$(bash "$LINT" "$RC_BAD" 2>&1)"
if grepq "$OUT11" -F '[regex-class]'; then pass "regex-class flags \\s in grep -E"; else fail "regex-class should flag \\s" "$OUT11"; fi
RC_GOOD="$TMP_ROOT/rc_good.sh"
cat > "$RC_GOOD" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
grep -E '[[:space:]]+' file
EOF
OUT11b="$(bash "$LINT" "$RC_GOOD" 2>&1)"
if grepq "$OUT11b" -F '[regex-class]'; then fail "regex-class false positive on POSIX class" "$OUT11b"; else pass "regex-class ignores POSIX [[:space:]]"; fi

printf '\nCase 12: mktemp template detection\n'
MT_BAD="$TMP_ROOT/mt_bad.sh"
cat > "$MT_BAD" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
d="$(mktemp -d)"
EOF
OUT12="$(bash "$LINT" "$MT_BAD" 2>&1)"
if grepq "$OUT12" -F '[mktemp]'; then pass "mktemp flags no-template mktemp -d"; else fail "mktemp should flag no-template" "$OUT12"; fi
MT_GOOD="$TMP_ROOT/mt_good.sh"
cat > "$MT_GOOD" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
d="$(mktemp -d -t prefix.XXXXXX)"
EOF
OUT12b="$(bash "$LINT" "$MT_GOOD" 2>&1)"
if grepq "$OUT12b" -F '[mktemp]'; then fail "mktemp false positive on templated form" "$OUT12b"; else pass "mktemp ignores templated form"; fi
MT_PROBE="$TMP_ROOT/mt_probe.sh"
cat > "$MT_PROBE" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
tool="$(command -v mktemp)"
type mktemp; which mktemp
EOF
OUT12c="$(bash "$LINT" "$MT_PROBE" 2>&1)"
if grepq "$OUT12c" -F '[mktemp]'; then fail "mktemp false positive on tool lookup" "$OUT12c"; else pass "mktemp ignores tool lookups"; fi
MT_MIXED="$TMP_ROOT/mt_mixed.sh"
cat > "$MT_MIXED" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
command -v mktemp; mktemp
type mktemp && d="$(mktemp -d)"
EOF
OUT12d="$(bash "$LINT" "$MT_MIXED" 2>&1)"
for mt_line in 3 4; do
    if grepq "$OUT12d" -F "[mktemp] line $mt_line:"; then pass "mktemp retains real call after lookup on line $mt_line"; else fail "mktemp lookup hid real call on line $mt_line" "$OUT12d"; fi
done

printf '\nCase 13: bash32 detection\n'
B32="$TMP_ROOT/b32.sh"
cat > "$B32" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
declare -A seen
EOF
OUT13="$(bash "$LINT" "$B32" 2>&1)"
if grepq "$OUT13" -F '[bash32]'; then pass "bash32 flags declare -A"; else fail "bash32 should flag declare -A" "$OUT13"; fi

printf '\nCase 13b: bash32 flags a case arm in a command substitution without its leading paren\n'
B32C="$TMP_ROOT/b32c.sh"
{
    printf '%s\n' '#!/usr/bin/env bash' 'set -uo pipefail' 'v=a'
    printf 'x="\044(case "\044v" in *a*) echo y ;; esac)"\n'
} > "$B32C"
OUT13B="$(bash "$LINT" "$B32C" 2>&1)"
if grepq "$OUT13B" -F '[bash32]'; then pass "bash32 flags an unparenthesised case arm in command substitution"; else fail "bash32 should flag an unparenthesised case arm in command substitution" "$OUT13B"; fi
B32P="$TMP_ROOT/b32p.sh"
cat > "$B32P" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
v=a
x="$(case "$v" in (*a*) echo y ;; (*) echo n ;; esac)"
EOF
OUT13C="$(bash "$LINT" "$B32P" 2>&1)"
if grepq "$OUT13C" -F '[bash32]'; then fail "bash32 should not flag the leading-paren case form" "$OUT13C"; else pass "bash32 leaves the leading-paren case form alone"; fi

printf '\nCase 13d: bash32 flags a double-quoted substitution with a quoted or escaped slash\n'
B32Q="$TMP_ROOT/b32q.sh"
B32U="$TMP_ROOT/b32u.sh"
cat > "$B32Q" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
s="${s//\/\//\/}"
u="${u/:/\/}"
t="${t//"$d/"/x}"
x="pre $(printf '%s' "${s//\/.\//\/}") post"
refuse "${first//"$run/ev/driver.sh"/$path}" 1
EOF
tr -d '"' < "$B32Q" > "$B32U"
OUT13D="$(bash "$LINT" "$B32Q" 2>&1)"
for q_line in 3 4 5 6 7; do
    if grepq "$OUT13D" -F "[bash32] line $q_line:"; then pass "bash32 flags the quoted form on line $q_line"; else fail "bash32 should flag line $q_line" "$OUT13D"; fi
done
OUT13E="$(bash "$LINT" "$B32U" 2>&1)"
if grepq "$OUT13E" -F '[bash32]'; then fail "bash32 should pass the same text without double quotes" "$OUT13E"; else pass "bash32 passes the same text without double quotes"; fi
B32S="$TMP_ROOT/b32s.sh"
cat > "$B32S" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
a="${s//"$art_dir"/x/y}"
b="${s//\//_}"
c="${s%/*}/${s#*/}"
d="${s/"${BASH_REMATCH[0]}"/}"
f="${s//'\'//}"
e='${s//\/\//\/}'
EOF
OUT13F="$(bash "$LINT" "$B32S" 2>&1)"
if grepq "$OUT13F" -F '[bash32]'; then fail "bash32 should leave the portable quoted forms alone" "$OUT13F"; else pass "bash32 leaves the portable quoted forms alone"; fi

printf '\nCase 14: echo-e detection\n'
EFLAG="$TMP_ROOT/eflag.sh"
cat > "$EFLAG" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
echo -e "hi"
EOF
OUT14="$(bash "$LINT" "$EFLAG" 2>&1)"
if grepq "$OUT14" -F '[echo-e]'; then pass "echo-e flags echo -e"; else fail "echo-e should flag echo -e" "$OUT14"; fi

printf '\nCase 14b: lang-fork detection\n'
LF_BAD="$TMP_ROOT/lf_bad.sh"
cat > "$LF_BAD" <<'EOF'
#!/usr/bin/env bash
[ -n "${HOME:-}" ] || export LANG=C
a="$(LC_ALL=C ls -d -- "$1" 2>&1)" || exit 1
b=$(LC_ALL=C awk '{ print substr($0, 1) }' <<< "$a")
c=$(unset COLUMNS; TZ=UTC LC_ALL=C ps -p 1 2>/dev/null) || c=''
d=$(LANG=C git rev-parse HEAD || true)
e=$(LC_COLLATE=C sort -u "$1" && echo done)
f=$( LC_ALL=C ls "$1" 2>&1 )
g="$(LC_ALL=C grep "$(cat "$1")" "$2" 2>&1)"
h=$(LC_ALL=C grep -E "(a|b)" "$1" 2>&1)
printf '%s\n' "|| export LANG=C"; i=$(LC_ALL=C ls 2>&1)
printf '%s\n' "$a$b$c$d$e$f$g$h$i"
cat <<'SHOWN'
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
SHOWN
j=$(LC_ALL=C ls "a\"b" 2>&1)
cat > "$1" <<'WRITTEN'
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
WRITTEN
k=$(LC_ALL=C grep "a)b" "$1" 2>&1)
l=$(LC_ALL=C ls "$1" 2> >(cat))
printf '%s\n' 'start a script with
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
and go on'
m="$(LC_ALL=C grep -F "x # y" "$1" 2>&1)"
n=$(LC_ALL=C grep $(cat "$1")#x "$2" 2>&1)
start() {
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
}
o=$(LC_ALL=C grep a\;#b "$1" 2>&1)
p=$(LC_ALL=C ls "$1" 2>&1 && printf '%s\n' x | cat)
q=$(LC_ALL=C ls "$1"; printf '%s\n' x | cat)
r=$(LC_ALL=C ls ${1:-a)b} 2>&1)
s=${1:-$(LC_ALL=C ls 2>&1)}
t=$(LC_ALL=C sort "$1" >| "$2")
EOF
OUT14B="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" "$LF_BAD" 2>&1)"; EC14B=$?
if [ "$EC14B" -eq 1 ] && [ "$(grep -oE '\[lang-fork\] line [0-9]+' <<< "$OUT14B" | tr -dc '0-9\n' | tr '\n' ' ')" = '3 4 5 6 7 8 9 10 11 16 20 21 25 26 30 31 32 33 34 35 ' ]; then
    pass "lang-fork flags each form that can crash"
else
    fail "lang-fork should flag lines 3 to 11, 16, 20, 21, 25, 26 and 30 to 35 (rc=$EC14B)" "$OUT14B"
fi
LF_OK="$TMP_ROOT/lf_ok.sh"
cat > "$LF_OK" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
a="$(env LC_ALL=C ls -d -- "$1" 2>&1)" || exit 1
b=$(export LC_ALL=C; awk '{ print }' <<< "$a")
c=$(LC_ALL=C awk -F'>' '{ print $1 }' "$1") || exit 1
LC_ALL=C sort -u "$1" > "$2"
d=$(sort "$1" | LC_ALL=C uniq)
e=$(LC_ALL=C comm -12 <(sort "$1") <(sort "$2"))
f=$(LC_ALL=C tr -d x < "$1" | wc -c)
# g=$(LC_ALL=C ls 2>&1)
g=$(LC_ALL=C grep "a>b" "$1")
h="$(LC_ALL=C grep "$(sed -n 1p "$1" 2>/dev/null)" "$2")"
j=$(LC_ALL=C sort "$1" 2>&1 | head -1)
k=$(LC_ALL=C printf '%s\n' ${1:-x;y} | cat)
printf '%s\n' "$a$b$c$d$e$f$g$h" # not g=$(LC_ALL=C ls 2>&1)
printf '%s\n' "\$(LC_ALL=C ls 2>&1)"
i=$(LC_ALL=C grep "a\">b" "$1");# not i=$(LC_ALL=C ls 2>&1)
cat <<'SHOWN'
g=$(LC_ALL=C ls 2>&1)
SHOWN
EOF
OUT14C="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" "$LF_OK" 2>&1)"
LF_START="$TMP_ROOT/lf_start.sh"
{
    sed -n 1p "$LF_BAD"
    cat <<'EOF'
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C # a Mac without a language
EOF
    sed 1d "$LF_BAD"
} > "$LF_START"
OUT14D="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" "$LF_START" "$LF_BAD" 2>&1)"
if [ "$(grep -c '\[lang-fork\]' <<< "$OUT14D")" -eq 20 ]; then pass "lang-fork skips only the script that starts with a language"; else fail "lang-fork should flag one of the two files" "$OUT14D"; fi
if grepq "$OUT14C" -F '[lang-fork]'; then fail "lang-fork should leave the safe forms alone" "$OUT14C"; else pass "lang-fork leaves the safe forms alone"; fi

printf '\nCase 15: gnu-flag detection + BSD-fallback + gnu-ok exemption\n'
GF_BAD="$TMP_ROOT/gf_bad.sh"
cat > "$GF_BAD" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
echo "$x" | grep -oP '"id"'
EOF
OUT15="$(bash "$LINT" "$GF_BAD" 2>&1)"
if grepq "$OUT15" -F '[gnu-flag]'; then pass "gnu-flag flags grep -P"; else fail "gnu-flag should flag grep -P" "$OUT15"; fi
GF_FB="$TMP_ROOT/gf_fb.sh"
cat > "$GF_FB" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
mt=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f")
EOF
OUT15b="$(bash "$LINT" "$GF_FB" 2>&1)"
if grepq "$OUT15b" -F '[gnu-flag]'; then fail "gnu-flag false positive on GNU||BSD fallback" "$OUT15b"; else pass "gnu-flag ignores GNU||BSD portable idiom"; fi
GF_OK="$TMP_ROOT/gf_ok.sh"
cat > "$GF_OK" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
# gnu-ok: JSON extraction needs PCRE
echo "$x" | grep -oP '"id"'
EOF
OUT15c="$(bash "$LINT" "$GF_OK" 2>&1)"
if grepq "$OUT15c" -F '[gnu-flag]'; then fail "gnu-ok marker did not exempt grep -P" "$OUT15c"; else pass "gnu-ok marker exempts grep -P"; fi

printf '\nCase 15b: gnu-flag six more GNU-only habits (touch -d, seq -s, sed \\b, realpath -m, /proc/, /usr/bin/bash)\n'
GF_SIX_BAD="$TMP_ROOT/gf_six_bad.sh"
cat > "$GF_SIX_BAD" <<'EOF'
#!/usr/bin/bash
set -uo pipefail
touch -d '2 days ago' "$f"
touch   -dm '2020-01-01' "$f"
touch	--date='2020-01-01' "$f"
seq -s ',' 1 5
seq   -ws ',' 1 5
seq	--separator=',' 1 5
sed -E 's/\bfoo\b/bar/' "$f"
sed 's/(a|b)/x/; s/\bnative\b/y/' "$f"
sed "s/\bfoo\b/bar/" "$f"
bash -c "sed 's/\bfoo\b/bar/' \"$f\""
realpath -m "$f"
realpath   -sm "$f"
realpath	--canonicalize-missing "$f"
cat /proc/meminfo
read -r u _ </proc/uptime
cat "/proc/$pid/stat"
/usr/bin/bash "$f"
env /usr/bin/bash "$f"
bash -c '/usr/bin/bash "$1"' _ "$f"
BASH_BIN="/usr/bin/bash"
touch -d '2 days ago' "$f" || touch -t 202001010000 "$f"; touch -d '1 day ago' "$g"
touch -r "$ref" -d '+1 hour' "$f"
touch '-d' 'yesterday' "$f"
seq '-s' ',' 1 5
realpath '-m' "$f"
cat "${PROC_ROOT:-/proc/self}/stat"
timeout -- 5s /usr/bin/bash "$f"
touch \
  -d '2 days ago' "$f"
sed -E \
  's/\bfoo\b/bar/' "$f"
cat <<<"$(ls -l "/proc/$pid/fd")"
touch -d 'yesterday' "$f" || true || touch -t 202001010000 "$f"
cat "${PROC_ROOT:-${ALT_PROC_ROOT:-/proc/self}}/stat"
BASH_BIN=${BASH_BIN:-"/usr/bin/bash"}
touch report\ #1 \
  -d yesterday "$f"
cat <<'OUTER'
cat <<'stamp=$(touch -d yesterday f)'
OUTER
stamp=$(touch -d yesterday f)
cat <<'TRAIL'
trailing \
TRAIL
touch -d yesterday "$f"
cat <<UNQ
foo \
UNQ
cat <<'after=$(touch -d yesterday f)'
UNQ
after=$(touch -d yesterday f)
touch --dat=yesterday "$f"
seq --sep=, 1 4
realpath --canonicalize-miss "$f"
env -S 'touch -d yesterday f'
docker run image /usr/bin/bash
touch -d yesterday "$f" || touch -t 202001010000 "$other"
echo "Usage:
  $(
    touch -d yesterday "$f"
  )
"
touch -d yesterday '$f' || touch -t 202001010000 "$f"
touch -d yesterday '*.log' || touch -t 202001010000 *.log
cat <<'DOC' >& script.sh
touch -d yesterday "$f"
DOC
env -S 'touch' -d yesterday "$f"
env -iS'touch -d yesterday f'
env --split-str='touch -d yesterday f'
sed --expr='s/\bfoo\b/bar/' "$f"
ssh host 'exec /usr/bin/bash -c true'
env -S 'true # comment'; touch -d yesterday "$f"
echo "Usage:
  $(
    (echo hi)
    # comment )
    touch -d yesterday "$f"
  )
"
rg --files /proc/self
grep --reg=foo /proc/self/stat
docker run --dns 1.1.1.1 image /usr/bin/bash
docker container run image /usr/bin/bash
docker container exec name /usr/bin/bash
ssh host touch -d yesterday "$f"
exe=/usr/bin/bash
"$exe" -c true
runner=/usr/bin/bash; "$runner" -c true
docker run image touch -d yesterday "$f"
docker run image sh -c 'exec /usr/bin/bash'
ssh -- host 'touch -d yesterday f'
env -S touch 2>&1 -d yesterday "$f"
grep --color needle /proc/self/stat
echo "Usage: $( # comment )
  touch -d yesterday "$f"
)"
echo "Usage:
  $(
    case "$x" in
      foo)
        touch -d yesterday "$f"
        ;;
    esac
  )
"
env -S touch &>/dev/null -d yesterday "$f"
exe2=/usr/bin/bash
env exe2=/bin/bash true
"$exe2" -c true
docker exec -itw /work name touch -d yesterday "$f"
docker run --memory-swap 1g image touch -d yesterday "$f"
xargs -I{} touch -d yesterday {}
xargs -I {} realpath -m {}
n="$(( ${#a[@]} - 1 ))"
touch \
  -d yesterday "after-array-length"
text="$(cat <<'DOC'
literal text
DOC
)"
touch \
  -d yesterday "after-heredoc"
xargs -0I{} touch -d yesterday {}
xargs -0I {} realpath -m {}
out="$(python3 - <<'PY'
print('literal text')
PY
)"
touch \
  -d yesterday "after-python-heredoc"
bash -c "$(cat <<'DOC'
touch -d yesterday in-command-string
DOC
)"
EOF
OUT15_SIX_BAD="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" "$GF_SIX_BAD" 2>&1)"
for gf_line in 1 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 32 34 35 36 37 38 43 47 53 54 55 56 57 58 59 62 65 66 68 70 71 72 73 74 75 80 83 84 85 86 87 88 90 91 92 93 94 95 96 98 104 109 112 113 114 115 116 118; do
    assert_contains "15b flags GNU-only habit on line $gf_line" "[gnu-flag] line $gf_line:" "$OUT15_SIX_BAD"
done
assert_contains "15b joins a continuation after a quoted substitution heredoc" "[gnu-flag] line 124:" "$OUT15_SIX_BAD"
assert_contains "15b flags joined xargs options and replacement" "[gnu-flag] line 126:" "$OUT15_SIX_BAD"
assert_contains "15b flags joined xargs options with a separate replacement" "[gnu-flag] line 127:" "$OUT15_SIX_BAD"
assert_contains "15b joins a continuation after a nondisplay substitution heredoc" "[gnu-flag] line 132:" "$OUT15_SIX_BAD"
assert_contains "15b flags commands in an executed heredoc" "[gnu-flag] line 135:" "$OUT15_SIX_BAD"
GF_SIX_CLEAN="$TMP_ROOT/gf_six_clean.sh"
cat > "$GF_SIX_CLEAN" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
# touch -d '2 days ago' f; seq -s , 1 5; sed 's/\bfoo\b/bar/' f; realpath -m f; cat /proc/meminfo; /usr/bin/bash f
echo "touch -d '2 days ago' seq -s , sed 's/\bfoo\b/bar/' realpath -m /proc/meminfo /usr/bin/bash"
printf '%s\n' "touch -d seq -s realpath -m /proc/self/stat /usr/bin/bash"
touch -t 202001010000 "$f"
touch -d '2 days ago' "$f" 2>/dev/null || touch -t 202001010000 "$f"
touch -d '2 days ago' "$f" 2>/dev/null || /usr/bin/touch -t 202001010000 "$f"
touch -crdate "$f"
seq -w 1 5
seq -wfseconds%g 1 5
sed -E 's/[[:<:]]foo[[:>:]]/bar/' "$f"
sed 's/\[\[:<:\]\]/\\b/g' "$f"
sed 's/a/b/' "$f" | grep -E '\bfoo\b'
sed -n '/x/p' 'file\b'
sed -nf 'file\b' "$f"
realpath -q "$f"
cat /process/status
cat "$d/proc/1/stat"
cat "$d"/proc/1/stat
/bin/bash "$f"
BASH_BIN=${BASH_BIN:-"/usr/bin/bash"-debug}
for b in /usr/bin/bash /bin/bash; do [ -x "$b" ] && break; done
expect tst-no-touch-d "$tst" 0 'touch -d'
expect literal '${PROC_ROOT:-/proc/self}/stat'
neg proc-environ driver-secret-path 'cat /proc/1/environ'
echo hello \
  touch -d yesterday "$f"
cat <<"$(touch -d yesterday f)"
body
$(touch -d yesterday f)
cat <<$(touch -d yesterday f)
body
$(touch -d yesterday f)
cat <<--"$(touch -d yesterday f)"
	body
	-$(touch -d yesterday f)
cat <<'$(touch -d yesterday f)' <<'$(seq -s , 1 5)'
first
$(touch -d yesterday f)
second
$(seq -s , 1 5)
(( x = 1 << 2 )); cat <<'$(touch -d yesterday f)'
body
$(touch -d yesterday f)
: foo#bar <<'$(touch -d yesterday f)'
body
$(touch -d yesterday f)
cat <<DOC#marker <<'$(touch -d yesterday f)'
first
DOC#marker
second
$(touch -d yesterday f)
cat <<DOC
DO\
C
cat <<'$(touch -d yesterday f)'
body
$(touch -d yesterday f)
cat <<'$(touch -d yesterday f)' # gnu-ok: heredoc example
body
$(touch -d yesterday f)
cat <<'DOC'
#!/usr/bin/bash
cat /proc/meminfo
DOC
echo "Usage:
  touch -d yesterday file
  cat /proc/meminfo"
touch -d yesterday a b || touch -t 202001010000 b a
grep -q '/proc/self/fd' paths.ts
HELP="Usage:
  touch -d yesterday file
"
HELP=$'Usage:
  touch -d yesterday file
'
echo $'Usage:
  touch -d yesterday file
'
cat <<'DOC' > notes.txt
cat /proc/meminfo
DOC
docker build --build-arg SHELL=/usr/bin/bash .
rg -g '*.ts' '/proc/self/fd' paths.ts
rg --glob '*.sh' /proc/self paths.ts
grep --include '*.sh' /proc/self paths.ts
echo "Usage:
  $(
    echo hi
  ) /proc/mention
"
echo "Usage:
  `
    echo hi
  `
  touch -d yesterday help
"
ssh host echo /usr/bin/bash
ssh host echo 'touch -d yesterday f'
cat <<'DOC' 1>& 2
cat /proc/meminfo
DOC
cat <<'DOC' >&'2'
cat /proc/meminfo
DOC
exe=/usr/bin/bash
docker run image echo /usr/bin/bash
rg --glob '/proc/test' foo paths.ts
rg --glob=/proc/test foo paths.ts
grep --incl '*.sh' /proc/self paths.ts
env -S touch -d yesterday "$f" || touch -t 202001010000 "$f"
cat <<'DOC' 1>& '2-'
cat /proc/meminfo
DOC
(exe_sub=/usr/bin/bash)
"$exe_sub" -c true
rg --context-separator=/proc/test foo paths.ts
echo "Usage:
  $(
    printf '%s' case in
  )
  touch -d yesterday help
"
echo "Usage: $( echo case in )
  touch -d yesterday help"
n="$(( ${#a[@]} - 1 ))"
HELP="Usage:
  touch -d yesterday help
"
text=$(cat <<'DOC'
cat /proc/meminfo
DOC
)
text="$(cat <<'DOC'
touch -d yesterday help
DOC
)"
xargs -I{} echo touch -d yesterday {}
xargs -I {} realpath -q {}
x=1 # touch -d seq -s realpath -m /proc/self/stat /usr/bin/bash
touch -d '2 days ago' "$f" # gnu-ok: Linux-only
# gnu-ok: Linux-only
cat /proc/self/stat
EOF
OUT15_SIX_CLEAN="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" "$GF_SIX_CLEAN" 2>&1)"
assert_not_contains "15b clean fixture produces no [gnu-flag] false alarms" "[gnu-flag]" "$OUT15_SIX_CLEAN"
GF_SHB_OK="$TMP_ROOT/gf_shb_ok.sh"
printf '#!/usr/bin/bash # gnu-ok: Linux-only\nset -uo pipefail\nprintf ok\n' > "$GF_SHB_OK"
OUT15_SHB_OK="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" "$GF_SHB_OK" 2>&1)"
assert_not_contains "15b gnu-ok exempts #!/usr/bin/bash shebang" "[gnu-flag]" "$OUT15_SHB_OK"
for gf_doc in "touch -d" "seq -s" "realpath -m" "/proc/" "/usr/bin/bash"; do
    assert_contains "15b --help documents $gf_doc" "$gf_doc" "$HELP"
done

# are flagged, the scripts/lib/prim.sh calls are not, `# prim-ok:` exempts, and
printf '\nCase 15p: prim-* detection, lib calls clean, prim-ok exemption, baseline\n'
PRIM_BAD="$TMP_ROOT/prim_bad.sh"
cat > "$PRIM_BAD" <<'PRIMEOF'
#!/usr/bin/env bash
set -uo pipefail
t=$(mktemp -d --suffix=.d "$TMPDIR/x.XXXXXX")
mkdir "$LOCKDIR" || exit 1
flock -x 9
mv -f "$tmpfile" "$dest"
sed -i 's/a/b/' "$dest"
here=$(readlink -f "$0")
there=$(realpath "$1")
PRIMEOF
OUT15P="$(bash "$LINT" "$PRIM_BAD" 2>&1)"
for _tl in prim-tmpdir:3 prim-lock:4 prim-lock:5 prim-atomic:6 prim-atomic:7 prim-canon:8 prim-canon:9; do
    _t="${_tl%%:*}"; _l="${_tl##*:}"
    if grepq "$OUT15P" -F "[$_t] line $_l:"; then pass "15p $_t flags the ad-hoc form on line $_l"; else fail "15p $_t should flag the ad-hoc form on line $_l" "$OUT15P"; fi
done
PRIM_OK="$TMP_ROOT/prim_ok.sh"
cat > "$PRIM_OK" <<'PRIMEOF'
#!/usr/bin/env bash
set -uo pipefail
. "$(dirname "$0")/prim.sh"
t=$(tmpdir) || exit 1
with_lock "$t/lock" do_work
printf 'x\n' | atomic_write "$t/out"
here=$(canon_path "$0")
mkdir -p "$t/locks"
# prim-ok: the scratch dir is the fixture under test
d=$(mktemp -d --suffix=.d "$TMPDIR/y.XXXXXX")
PRIMEOF
OUT15Q="$(bash "$LINT" "$PRIM_OK" 2>&1)"
if grepq "$OUT15Q" -F '[prim-'; then fail "15p lib calls and a prim-ok line must be clean" "$OUT15Q"; else pass "15p lib calls, mkdir -p and prim-ok are clean"; fi
PRIM_NOOK="$TMP_ROOT/prim_nook.sh"
grep -v 'prim-ok' "$PRIM_OK" > "$PRIM_NOOK"
OUT15V="$(bash "$LINT" "$PRIM_NOOK" 2>&1)"
if grepq "$OUT15V" -F '[prim-tmpdir]'; then pass "15p the same fixture without prim-ok is flagged"; else fail "15p removing prim-ok must expose the tmpdir finding" "$OUT15V"; fi
mkdir -p "$TMP_ROOT/prim-skip"
cp "$PRIM_BAD" "$TMP_ROOT/prim-skip/normal.sh"
OUT15N="$(bash "$LINT" "$TMP_ROOT/prim-skip/normal.sh" 2>&1)"
if grepq "$OUT15N" -F '[prim-'; then pass "15p a normal-name file in the skip directory is scanned"; else fail "15p a normal-name file in the skip directory must be scanned" "$OUT15N"; fi
cp "$PRIM_BAD" "$TMP_ROOT/prim-skip/test-thing.sh"
OUT15R="$(bash "$LINT" "$TMP_ROOT/prim-skip/test-thing.sh" 2>&1)"
if grepq "$OUT15R" -F '[prim-'; then fail "15p a test-* file must not be scanned" "$OUT15R"; else pass "15p a test-* file is not scanned"; fi
cp "$PRIM_BAD" "$TMP_ROOT/prim-skip/prim.sh"
OUT15S="$(bash "$LINT" "$TMP_ROOT/prim-skip/prim.sh" 2>&1)"
if grepq "$OUT15S" -F '[prim-'; then fail "15p the lib's own prim.sh must not be scanned" "$OUT15S"; else pass "15p prim.sh is not scanned"; fi
PRIM_BASE="$TMP_ROOT/prim_base.tsv"
printf '%s\tprim-tmpdir\t1\n%s\tprim-lock\t2\n%s\tprim-atomic\t2\n%s\tprim-canon\t2\n' "$PRIM_BAD" "$PRIM_BAD" "$PRIM_BAD" "$PRIM_BAD" > "$PRIM_BASE"
OUT15T="$(bash "$LINT" --baseline "$PRIM_BASE" "$PRIM_BAD" 2>&1)"
if grepq "$OUT15T" -F '[prim-'; then fail "15p baselined findings must be accepted" "$OUT15T"; else pass "15p baselined findings are accepted"; fi
cat >> "$PRIM_BAD" <<'PRIMEOF'
d2=$(mktemp -d --suffix=.d "$TMPDIR/z.XXXXXX")
PRIMEOF
OUT15U="$(bash "$LINT" --baseline "$PRIM_BASE" "$PRIM_BAD" 2>&1)"
if grepq "$OUT15U" -F '[prim-tmpdir]'; then pass "15p one new ad-hoc tmpdir over the baseline is refused"; else fail "15p a new finding over the baseline must be refused" "$OUT15U"; fi
# shellcheck disable=SC2016  # the forms are fixture text, not expansions
for _f in \
    'prim-tmpdir|t=$(mktemp -d --suffix=.d "$TMPDIR/x.XXXXXX")' \
    'prim-tmpdir|t=$(mktemp -d --tmpdir x.XXXXXX)' \
    'prim-tmpdir|t=$(mktemp -d -p "$TMPDIR" x.XXXXXX)' \
    'prim-tmpdir|t=$(mktemp -d -u "$TMPDIR/x.XXXXXX")' \
    'prim-tmpdir|t=$(mktemp -d "$TMPDIR/x.XXXXXX.d")' \
    'prim-tmpdir|t=$(mktemp -d "$TMPDIR/x.XXXXXX"".d")' \
    'prim-tmpdir|t=$(mktemp -d "$TMPDIR"/x.XXXXXX"$ext")' \
    'prim-tmpdir|t=$(mktemp -d "$TMPDIR/x.XXXXXX" 2>/dev/null --suffix=.d)' \
    'prim-tmpdir|t=$(mktemp -d $TMPDIR/x.XXXXXX`date +%s`)' \
    'prim-tmpdir|t=$(mktemp -d --tmpdir="$TMPDIR"/x.XXXXXX)' \
    'prim-tmpdir|t=$(mktemp -d -p"$TMPDIR"/x.XXXXXX)' \
    'prim-tmpdir|t=$(mktemp -d "$TMPDIR/x.XX")' \
    'prim-tmpdir|t=$(mktemp -d "$TMPDIR/x")' \
    'prim-tmpdir|t=$(mktemp -d -t x)' \
    'prim-tmpdir|t=$(mktemp -d -t "$TMPDIR/x.XXXXXX")' \
    'prim-tmpdir|t=$(mktemp -d "$TMPDIR/x.XXXXXX" "$TMPDIR/y.XXXXXX")' \
    'prim-tmpdir|t=$(mktemp -d "$TMPDIR/x.XXXXXX"); u=$(mktemp -d -t y)' \
    'prim-lock|mkdir "$LOCKDIR" || exit 1' \
    'prim-lock|flock -x 9' \
    'prim-atomic|mv -f "$tmpfile" "$dest"' \
    'prim-atomic|sed -i "s/a/b/" "$dest"' \
    'prim-canon|here=$(readlink -f "$0")' \
    'prim-canon|there=$(realpath "$1")'; do
    _t="${_f%%|*}"; _form="${_f#*|}"
    PRIM_ONE="$TMP_ROOT/prim_one.sh"
    printf '#!/usr/bin/env bash\nset -uo pipefail\n%s\n' "$_form" > "$PRIM_ONE"
    OUT15O="$(bash "$LINT" "$PRIM_ONE" 2>&1)"
    if grepq "$OUT15O" -F "[$_t] line 3:"; then pass "15p alone, '$_form' is flagged as $_t"; else fail "15p alone, '$_form' must be flagged as $_t" "$OUT15O"; fi
done
PRIM_PLAIN="$TMP_ROOT/prim_plain.sh"
cat > "$PRIM_PLAIN" <<'PRIMEOF'
#!/usr/bin/env bash
set -uo pipefail
t=$(mktemp -d "${TMPDIR:?}/x.XXXXXX") || exit 1
t="$(mktemp -d "$(dirname "$dir")/.seed.XXXXXX")" || exit 1
t=$(mktemp -d -t x.XXXXXX 2>/dev/null) || exit 1
t=$(mktemp -dq "$TMPDIR"/x.XXXXXXXX) || exit 1
t=`mktemp -d '/var/x.XXXXXX'`; u=$(mktemp -d "$t/y.XXXXXX") || exit 1
mktemp -d "$TMPDIR/x.XXXXXX"
f=$(mktemp -t x.XXXXXX 2>/dev/null) || exit 1
PRIMEOF
OUT15X="$(bash "$LINT" "$PRIM_PLAIN" 2>&1)"
if grepq "$OUT15X" -F '[prim-'; then fail "15p a plain temporary folder with a name pattern is no finding" "$OUT15X"; else pass "15p a plain temporary folder with a name pattern is no finding"; fi
PRIM_PROBE_F="$TMP_ROOT/prim_probe.sh"
cat > "$PRIM_PROBE_F" <<'PRIMEOF'
#!/usr/bin/env bash
set -uo pipefail
command -v flock >/dev/null 2>&1 || exit 1
command -v flock >/dev/null 2>&1 && flock -x 9
if command -v realpath >/dev/null 2>&1; then p=$(realpath "$1"); fi
PRIMEOF
OUT15W="$(bash "$LINT" "$PRIM_PROBE_F" 2>&1)"
if grepq "$OUT15W" -F '[prim-lock] line 3:'; then fail "15p a probe-only line must not be flagged" "$OUT15W"; else pass "15p a probe-only line is not flagged"; fi
if grepq "$OUT15W" -F '[prim-lock] line 4:'; then pass "15p a flock call sharing a line with its probe is flagged"; else fail "15p a flock call sharing a line with its probe must be flagged" "$OUT15W"; fi
if grepq "$OUT15W" -F '[prim-canon] line 5:'; then pass "15p a realpath call sharing a line with its probe is flagged"; else fail "15p a realpath call sharing a line with its probe must be flagged" "$OUT15W"; fi

_test_prim_probes

printf '\nCase 15m: a bare mkdir claim is flagged whatever the folder is called\n'
CLAIM_ONE="$TMP_ROOT/claim_one.sh"
# shellcheck disable=SC2016  # the forms are fixture text, not expansions
for _form in \
    'if mkdir "$x"; then echo won; fi' \
    'if ! mkdir "$x" 2>/dev/null; then echo lost; fi' \
    'mkdir "$x" || return 1' \
    'mkdir "$x" && exit 0' \
    'mkdir "$x" && run_job' \
    'mkdir "$x" && { run_job; rmdir "$x"; }' \
    'mkdir "$x" && run_job; claim_file "$x/owner" || exit 1' \
    'mkdir "$x" || true; mkdir "$y" || exit 1' \
    'mkdir "$x" && claim_file "$x/owner"; mkdir "$y" || exit 1' \
    $'mkdir "$x" 2>/dev/null \\\n    || exit 1' \
    $'mkdir "$x" ||\n    exit 1' \
    'until mkdir "$x"; do sleep 1; done' \
    'while ! mkdir -- "$x"; do sleep 1; done' \
    'mkdir -m 700 "$x" || exit 1' \
    'mkdir --mode=700 "$x" || exit 1' \
    'mkdir "$x" || { echo lost; exit 1; }' \
    'mkdir "$x" || die lost' \
    'mkdir "$x" 2>/dev/null || echo lost' \
    'mkdir "$x" && run_job || true' \
    'mkdir "$x" 2>&1 && run_job || true' \
    'command mkdir x && run_job' \
    'if env mkdir x; then run_job; fi' \
    'if mkdir -vm700 "$x"; then run_job; fi' \
    'mkdir -m "700" "$x" && run_job' \
    $'mkdir "$x" || # another worker has it\n    exit 1' \
    'if mkdir "$x"; then claim_file "$x/owner" && exit 1; run_job; fi' \
    $'if ! mkdir "$x"; then exit 1; fi\nclaim_file "$x/owner" || { echo failed; }' \
    $'mkdir "$x" || exit 1\nclaim_file "$x/owner" && return 1' \
    'mkdir "$x" && run_job && claim_file "$x/owner"' \
    'if mkdir "$x"; then claim_file "$x/owner" && exit 0; run_job; fi' \
    $'mkdir "$x" || exit 1\nclaim_file "$x/owner" || {\n    echo failed # no exit 1 here\n}\nrun_job' \
    $'if mkdir "$x"; then\n    if ! claim_file "$x/owner"; then echo failed; fi\n    run_job\nfi' \
    $'if mkdir "$x"; then\n    if ! claim_file "$x/owner"; then\n        echo failed\n    fi\n    run_job\nfi'; do
    printf '#!/usr/bin/env bash\nset -uo pipefail\n%s\n' "$_form" > "$CLAIM_ONE"
    OUT15M="$(bash "$LINT" "$CLAIM_ONE" 2>&1)"
    if grepq "$OUT15M" -F '[mkdir-claim] line 3:'; then pass "15m '$_form' is flagged"; else fail "15m '$_form' must be flagged" "$OUT15M"; fi
done
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nset -uo pipefail\n# prim-ok: held until release\nmkdir "$x" || exit 1\n' > "$CLAIM_ONE"
OUT15M="$(bash "$LINT" "$CLAIM_ONE" 2>&1)"
if grepq "$OUT15M" -F '[mkdir-claim] line 4:'; then pass "15m prim-ok does not exempt a claim"; else fail "15m prim-ok must not exempt a claim" "$OUT15M"; fi
cat > "$CLAIM_ONE" <<'CLAIM_EMBEDDED'
#!/usr/bin/env bash
set -uo pipefail
ssh host bash -s <<'REMOTE'
mkdir "$x" || exit 1
REMOTE
bash -c '
mkdir "$x" || exit 1
'
out="$(
    mkdir "$x" || exit 1
)"
bash -c '
mkdir "$x" 2>/dev/null \
    || exit 1
'
out="$(
    mkdir "$x" 2>/dev/null \
        || exit 1
)"
CLAIM_EMBEDDED
OUT15M="$(bash "$LINT" "$CLAIM_ONE" 2>&1)"
for _claim_line in 4 7 10 13 17; do
    assert_contains "15m a claim in a shell snippet is flagged on line $_claim_line" "[mkdir-claim] line $_claim_line:" "$OUT15M"
done
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nset -uo pipefail\nt=$(mktemp -d "${TMPDIR:?}/x.XXXXXX") || exit 1\nif mkdir "$t/x" 2>/dev/null; then echo won; fi\n' > "$CLAIM_ONE"
OUT15M="$(bash "$LINT" "$CLAIM_ONE" 2>&1)"
if grepq "$OUT15M" -F '[mkdir-claim] line 4:'; then pass "15m a silenced claim inside a fresh folder is flagged"; else fail "15m a silenced claim inside a fresh folder must be flagged" "$OUT15M"; fi
CLAIM_OK="$TMP_ROOT/claim_ok.sh"
cat > "$CLAIM_OK" <<'CLAIMEOF'
#!/usr/bin/env bash
set -uo pipefail
mkdir -p "$x" || exit 1
if mkdir -p "$x"; then echo made; fi
mkdir "$x"
mkdir "$x" || true
mkdir "$x" 2>/dev/null || true; echo made
mkdir "$x" >/dev/null 2>&1 || true
(mkdir "$x" 2>/dev/null || :)
[ -d "$x" ] || mkdir "$x" || exit 1
t=$(mktemp -d "${TMPDIR:?}/x.XXXXXX") || exit 1
mkdir "$t/x" "$t/y" || exit 1
if mkdir "$x" 2>/dev/null && claim_file "$x/owner"; then echo won; fi
while :; do
    if mkdir "$x" 2>/dev/null; then
        claim_file "$x/owner" && break
        rmdir "$x"
    fi
done
if mkdir "$x" 2>/dev/null; then
    if claim_file "$x/owner"; then echo won; fi
fi
if mkdir "$x"; then
    claim_file "$x/owner" || exit 1
fi
if mkdir "$x"; then
    if ! claim_file "$x/owner"; then exit 1; fi
fi
if mkdir "$x"; then
    if ! claim_file "$x/owner"; then
        exit 1
    fi
fi
if mkdir "$x"; then claim_file "$x/owner" || exit 1; fi
if mkdir "$x"; then
    claim_file "$x/owner" || { rmdir "$x"; exit 1; }
fi
if mkdir "$x"; then claim_file "$x/owner" || { rmdir "${x}"; exit 1; }; fi
if mkdir "$x"; then claim_file "$x/owner" && exit 0; fi
if mkdir "$x"; then
    if ! claim_file "$x/owner"; then
        echo lost
    else
        run_job
    fi
fi
mkdir "$x" >/dev/null 2>&1 || exit 1
claim_file "$x/owner" || exit 1
command mkdir "$x" || exit 1
claim_file "$x/owner" || exit 1
if ! mkdir "$x" >/dev/null 2>&1; then exit 1; fi
claim_file "$x/owner" || exit 1
if mkdir "$x" >/dev/null 2>&1; then
    claim_file "$x/owner" || exit 1
fi
if mkdir "$x" >/dev/null 2>&1; then claim_file "$x/owner" || exit 1; fi
if mkdir "$x"; then # the owner file decides
    claim_file "$x/owner" || exit 1 # lost
fi
if mkdir "$x"; then
    claim_file "$x/owner" || {
        rmdir "$x"
        exit 1
    }
fi
while :; do
    if mkdir "$x"; then
        claim_file "$x/owner" && continue
    fi
    if mkdir "$y"; then
        claim_file "$y/owner" || continue
    fi
done
if ! mkdir "$x"; then exit 1; fi
claim_file "$x/owner" || exit 1
if mkdir "$x"; then
    claim_file "$x/owner" && return 0
fi
mkdir "$x" || exit 1
claim_file "$x/owner" || exit 1
CLAIMEOF
OUT15M="$(bash "$LINT" "$CLAIM_OK" 2>&1)"
if grepq "$OUT15M" -F '[mkdir-claim]'; then fail "15m a mkdir that is no claim must pass" "$OUT15M"; else pass "15m a mkdir that is no claim passes"; fi
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nset -uo pipefail\nmkdir "$x" || exit 1\n' > "$TMP_ROOT/prim-skip/test-claim.sh"
OUT15M="$(bash "$LINT" "$TMP_ROOT/prim-skip/test-claim.sh" 2>&1)"
if grepq "$OUT15M" -F '[mkdir-claim]'; then fail "15m a test-* file must not be scanned" "$OUT15M"; else pass "15m a test-* file is not scanned"; fi

printf '\nCase 18: shell-lint has no findings on its own test file\n'
SELF="$SCRIPT_DIR/test-shell-lint.sh"
OUT18="$(bash "$LINT" "$SELF" 2>&1)"; EC18=$?
if [ "$EC18" -eq 0 ]; then pass "shell-lint exits 0 on test-shell-lint.sh"; else fail "expected exit 0, got $EC18" "$OUT18"; fi
if grepq "$OUT18" -E '\[(regex-class|mktemp|bash32|gnu-flag|echo-e)\]'; then
    fail "shell-lint should not report advisory findings on its own test file" "$OUT18"
else
    pass "no advisory findings on test-shell-lint.sh"
fi

printf '\nCase 19: apostrophe inside a single-quoted awk program\n'

Q="$(printf '\047')"

BROKEN19="$TMP_ROOT/broken-awk.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'cmd="$1"\n'
    printf 'verdict=$(printf %s%%s\n%s "$cmd" | awk %s\n' "$Q" "$Q" "$Q"
    printf '    # the scanner walks each record; it%ss the entry point\n' "$Q"
    printf '    /danger/ { print "BLOCK"; exit }\n'
    printf '    { print "ALLOW" }\n'
    printf '%s)\n' "$Q"
    printf 'printf %sverdict=%%s\n%s "$verdict"\n' "$Q" "$Q"
} > "$BROKEN19"

OUT19A="$(bash "$LINT" "$BROKEN19" 2>&1)"; EC19A=$?
if [ "$EC19A" -eq 1 ]; then pass "19a broken awk program exits 1"; else fail "19a expected exit 1, got $EC19A" "$OUT19A"; fi
assert_contains "19a [parse] fires"       "[parse]"       "$OUT19A"
assert_contains "19a [quote-break] fires" "[quote-break]" "$OUT19A"

TRUNC19="$TMP_ROOT/truncated-awk.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'awk %sBEGIN { x = 1 }  # it%ss the parser%ss job\n' "$Q" "$Q" "$Q"
    printf '%s /dev/null\n' "$Q"
} > "$TRUNC19"

if bash -n "$TRUNC19" 2>/dev/null; then
    pass "19b fixture parses (bash -n is blind to this shape)"
else
    fail "19b fixture must PARSE, else it does not prove [quote-break] adds anything over [parse]"
fi
OUT19B="$(bash "$LINT" "$TRUNC19" 2>&1)"
assert_contains     "19b [quote-break] fires on the parseable-but-truncated program" "[quote-break]" "$OUT19B"
assert_not_contains "19b [parse] stays silent (the file parses)"                     "[parse]"       "$OUT19B"

CLEAN19="$TMP_ROOT/clean-awk.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'cmd="$1"\n'
    printf 'verdict=$(printf %s%%s\n%s "$cmd" | awk %s\n' "$Q" "$Q" "$Q"
    printf '    # the scanner walks each record; this is the entry point\n'
    printf '    /danger/ { print "BLOCK"; exit }\n'
    printf '    { print "ALLOW" }\n'
    printf '%s)\n' "$Q"
    printf 'printf %sverdict=%%s\n%s "$verdict"\n' "$Q" "$Q"
} > "$CLEAN19"

OUT19C="$(bash "$LINT" "$CLEAN19" 2>&1)"; EC19C=$?
if [ "$EC19C" -eq 0 ]; then pass "19c clean awk program exits 0"; else fail "19c expected exit 0, got $EC19C" "$OUT19C"; fi
assert_not_contains "19c no [parse] on a clean file"       "[parse]"       "$OUT19C"
assert_not_contains "19c no [quote-break] on a clean file" "[quote-break]" "$OUT19C"

HOOKS19="$(cd "$SCRIPT_DIR/../.." 2>/dev/null && pwd)/scripts/hooks"
if [ -d "$HOOKS19" ]; then
    FP19=""
    for _hf in "$HOOKS19"/*.sh; do
        [ -f "$_hf" ] || continue
        bash -n "$_hf" 2>/dev/null || FP19="$FP19 $(basename "$_hf")"
    done
    if [ -z "$FP19" ]; then pass "19d every scripts/hooks/*.sh parses"; else fail "19d hook files do not parse:$FP19"; fi
else
    printf '  SKIP: scripts/hooks not found — Case 19d skipped\n'
fi

FN19E="$TMP_ROOT/awk-v-flag.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'awk -v n=1 %sBEGIN { x = n }  # it%ss the parser%ss job\n' "$Q" "$Q" "$Q"
    printf '%s /dev/null\n' "$Q"
} > "$FN19E"

if bash -n "$FN19E" 2>/dev/null; then
    pass "19e fixture parses (bash -n is blind to this shape)"
else
    fail "19e fixture must PARSE, else it does not prove [quote-break] adds anything over [parse]"
fi
OUT19E="$(bash "$LINT" "$FN19E" 2>&1)"
assert_contains     "19e [quote-break] fires past an awk -v flag/assignment" "[quote-break]" "$OUT19E"
assert_not_contains "19e [parse] stays silent (the file parses)"            "[parse]"       "$OUT19E"

FP19F="$TMP_ROOT/comment-mention.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf '# example: awk %sBEGIN { print 1 } # it%ss only a comment%s\n' "$Q" "$Q" "$Q"
    printf 'echo ok\n'
} > "$FP19F"

OUT19F="$(bash "$LINT" "$FP19F" 2>&1)"; EC19F=$?
if [ "$EC19F" -eq 0 ]; then pass "19f comment-only mention exits 0"; else fail "19f expected exit 0, got $EC19F" "$OUT19F"; fi
assert_not_contains "19f no [quote-break] on a comment merely mentioning awk" "[quote-break]" "$OUT19F"

CHECKER19="$SCRIPT_DIR/hook-parse-check.sh"

CONT19G="$TMP_ROOT/awk-continuation.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'awk \134\012'
    printf '  %sBEGIN { x = 1 }  # it%ss the parser%ss job\n' "$Q" "$Q" "$Q"
    printf '%s /dev/null\n' "$Q"
} > "$CONT19G"

if bash -n "$CONT19G" 2>/dev/null; then
    pass "19g fixture parses (bash -n is blind to this shape)"
else
    fail "19g fixture must PARSE, else it does not prove [quote-break] adds anything over [parse]"
fi
OUT19G="$(bash "$LINT" "$CONT19G" 2>&1)"
assert_contains     "19g [quote-break] fires across a line continuation" "[quote-break]" "$OUT19G"
assert_not_contains "19g [parse] stays silent (the file parses)"        "[parse]"       "$OUT19G"

TXT19H="$TMP_ROOT/example.txt"
# shellcheck disable=SC2016
{
    printf 'param($x)\n'
    printf 'if ($x -eq 1) {\n'
    printf '    Write-Host "hi"\n'
    printf '}\n'
} > "$TXT19H"

OUT19H="$(bash "$CHECKER19" "$TXT19H" 2>&1)"; EC19H=$?
if [ "$EC19H" -eq 0 ]; then pass "19h .txt direct call exits 0"; else fail "19h expected exit 0, got $EC19H" "$OUT19H"; fi
if [ -z "$OUT19H" ]; then pass "19h .txt direct call prints nothing"; else fail "19h expected no output" "$OUT19H"; fi

FALSEPOS19I="$TMP_ROOT/concat-sed.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'sed %ss/x/y/%sfile\n' "$Q" "$Q"
} > "$FALSEPOS19I"

if bash -n "$FALSEPOS19I" 2>/dev/null; then
    pass "19i fixture parses (ordinary shell concatenation, not a broken hook)"
else
    fail "19i fixture must PARSE — it is valid shell"
fi
OUT19I="$(bash "$CHECKER19" "$FALSEPOS19I" 2>&1)"; EC19I=$?
if [ "$EC19I" -eq 0 ]; then pass "19i exits 0 on ordinary sed-then-concatenated-word"; else fail "19i expected exit 0, got $EC19I" "$OUT19I"; fi
assert_not_contains "19i no [quote-break] on ordinary sed-then-concatenated-word (#2018)" "[quote-break]" "$OUT19I"

TRUNCFIRST19J="$TMP_ROOT/truncated-first.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'awk %sBEGIN{ x = 1 } # user%ss own%ss note%s bar\n' "$Q" "$Q" "$Q" "$Q"
} > "$TRUNCFIRST19J"

if bash -n "$TRUNCFIRST19J" 2>/dev/null; then
    pass "19j fixture parses (bash -n is blind to this shape)"
else
    fail "19j fixture must PARSE, else it does not prove [quote-break] adds anything over [parse]"
fi
OUT19J="$(bash "$CHECKER19" "$TRUNCFIRST19J" 2>&1)"
assert_contains "19j [quote-break] fires when the truncated program is FIRST on the line (negative control)" "[quote-break]" "$OUT19J"

MISSED19K="$TMP_ROOT/sed-then-truncated-awk.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'sed %ss/a/b/%s foo; awk %sBEGIN{ x = 1 } # user%ss own%ss note%s bar\n' \
        "$Q" "$Q" "$Q" "$Q" "$Q" "$Q"
} > "$MISSED19K"

if bash -n "$MISSED19K" 2>/dev/null; then
    pass "19k fixture parses (bash -n is blind to this shape)"
else
    fail "19k fixture must PARSE, else it does not prove [quote-break] adds anything over [parse]"
fi
OUT19K="$(bash "$CHECKER19" "$MISSED19K" 2>&1)"
assert_contains "19k [quote-break] fires past a complete sed invocation earlier on the same line (#2017)" "[quote-break]" "$OUT19K"

TRUNCWORDS19L="$TMP_ROOT/truncated-multiword.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'awk %sBEGIN{ x = 1 } # user%ss note\n' "$Q" "$Q"
    printf 'echo %sok%s\n' "$Q" "$Q"
} > "$TRUNCWORDS19L"

if bash -n "$TRUNCWORDS19L" 2>/dev/null; then
    pass "19l fixture parses (bash -n is blind to this shape)"
else
    fail "19l fixture must PARSE, else it does not prove [quote-break] adds anything over [parse]"
fi
OUT19L="$(bash "$CHECKER19" "$TRUNCWORDS19L" 2>&1)"
assert_contains "19l [quote-break] fires on a multi-word single-line truncation with no further apostrophe on that line" "[quote-break]" "$OUT19L"

CONCATMULTILINE19M="$TMP_ROOT/concat-multiline.sh"
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'awk %s\n' "$Q"
    printf '    BEGIN { x = 1 }\n'
    printf '%sfile\n' "$Q"
} > "$CONCATMULTILINE19M"

if bash -n "$CONCATMULTILINE19M" 2>/dev/null; then
    pass "19m fixture parses (ordinary multi-line shell concatenation, not a broken hook)"
else
    fail "19m fixture must PARSE — it is valid shell"
fi
OUT19M="$(bash "$CHECKER19" "$CONCATMULTILINE19M" 2>&1)"; EC19M=$?
if [ "$EC19M" -eq 0 ]; then pass "19m exits 0 on a multi-line program closed as 'file"; else fail "19m expected exit 0, got $EC19M" "$OUT19M"; fi
assert_not_contains "19m no [quote-break] on multi-line concatenation" "[quote-break]" "$OUT19M"

FALSEPOS19N_REDIR="$TMP_ROOT/concat-sed-redir.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'sed %ss/x/y/%sfile > out\n' "$Q" "$Q"
} > "$FALSEPOS19N_REDIR"
if bash -n "$FALSEPOS19N_REDIR" 2>/dev/null; then
    pass "19n(redir) fixture parses (ordinary shell concatenation + redirection)"
else
    fail "19n(redir) fixture must PARSE — it is valid shell"
fi
OUT19N_REDIR="$(bash "$CHECKER19" "$FALSEPOS19N_REDIR" 2>&1)"; EC19N_REDIR=$?
if [ "$EC19N_REDIR" -eq 0 ]; then pass "19n(redir) exits 0 on concatenated-operand + redirection"; else fail "19n(redir) expected exit 0, got $EC19N_REDIR" "$OUT19N_REDIR"; fi
assert_not_contains "19n(redir) no [quote-break] past a concatenated operand + redirection (codex-1)" "[quote-break]" "$OUT19N_REDIR"

FALSEPOS19N_SEMI="$TMP_ROOT/concat-sed-semi.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'sed %ss/x/y/%sfile; echo done\n' "$Q" "$Q"
} > "$FALSEPOS19N_SEMI"
if bash -n "$FALSEPOS19N_SEMI" 2>/dev/null; then
    pass "19n(semi) fixture parses (ordinary shell concatenation + command chaining)"
else
    fail "19n(semi) fixture must PARSE — it is valid shell"
fi
OUT19N_SEMI="$(bash "$CHECKER19" "$FALSEPOS19N_SEMI" 2>&1)"; EC19N_SEMI=$?
if [ "$EC19N_SEMI" -eq 0 ]; then pass "19n(semi) exits 0 on concatenated-operand + semicolon chaining"; else fail "19n(semi) expected exit 0, got $EC19N_SEMI" "$OUT19N_SEMI"; fi
assert_not_contains "19n(semi) no [quote-break] past a concatenated operand + semicolon chaining (codex-1)" "[quote-break]" "$OUT19N_SEMI"

TRUNCONEWORD19O="$TMP_ROOT/truncated-oneword.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'awk %sBEGIN{ x = 1 } # this program can%st\n' "$Q" "$Q"
    printf 'echo %sok%s\n' "$Q" "$Q"
} > "$TRUNCONEWORD19O"
if bash -n "$TRUNCONEWORD19O" 2>/dev/null; then
    pass "19o fixture parses (bash -n is blind to this shape)"
else
    fail "19o fixture must PARSE, else it does not prove [quote-break] adds anything over [parse]"
fi
OUT19O="$(bash "$CHECKER19" "$TRUNCONEWORD19O" 2>&1)"
assert_contains "19o [quote-break] fires on a single-trailing-word truncation past an in-body comment marker (codex-2)" "[quote-break]" "$OUT19O"

FALSEPOS19P="$TMP_ROOT/concat-sed-twofiles.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'sed %ss/x/y/%sfile1 file2\n' "$Q" "$Q"
} > "$FALSEPOS19P"
if bash -n "$FALSEPOS19P" 2>/dev/null; then
    pass "19p fixture parses (ordinary shell concatenation + a second bareword operand)"
else
    fail "19p fixture must PARSE — it is valid shell"
fi
OUT19P="$(bash "$CHECKER19" "$FALSEPOS19P" 2>&1)"; EC19P=$?
if [ "$EC19P" -eq 0 ]; then pass "19p exits 0 on concatenated-operand + a second space-separated operand"; else fail "19p expected exit 0, got $EC19P" "$OUT19P"; fi
assert_not_contains "19p no [quote-break] past a concatenated operand + a second operand (codex-1 round 3)" "[quote-break]" "$OUT19P"

TRUNCNOGAP19Q="$TMP_ROOT/truncated-nogap-comment.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'awk %sBEGIN{}# this program can%st\n' "$Q" "$Q"
    printf 'echo %sok%s\n' "$Q" "$Q"
} > "$TRUNCNOGAP19Q"
if bash -n "$TRUNCNOGAP19Q" 2>/dev/null; then
    pass "19q fixture parses (bash -n is blind to this shape)"
else
    fail "19q fixture must PARSE, else it does not prove [quote-break] adds anything over [parse]"
fi
OUT19Q="$(bash "$CHECKER19" "$TRUNCNOGAP19Q" 2>&1)"
assert_contains "19q [quote-break] fires on a truncation past a comment marker with no preceding whitespace (codex-2 round 3)" "[quote-break]" "$OUT19Q"

FALSEPOS19R="$TMP_ROOT/concat-sed-hash-in-pattern.sh"
# shellcheck disable=SC2016
{
    printf '#!/usr/bin/env bash\n'
    printf 'set -uo pipefail\n'
    printf 'sed %ss/ #/x/%sfile\n' "$Q" "$Q"
} > "$FALSEPOS19R"
if bash -n "$FALSEPOS19R" 2>/dev/null; then
    pass "19r fixture parses (ordinary shell concatenation, # is program syntax not a comment)"
else
    fail "19r fixture must PARSE — it is valid shell"
fi
OUT19R="$(bash "$CHECKER19" "$FALSEPOS19R" 2>&1)"; EC19R=$?
if [ "$EC19R" -eq 0 ]; then pass "19r exits 0 on a concatenated operand past a program-syntax # (not a comment)"; else fail "19r expected exit 0, got $EC19R" "$OUT19R"; fi
assert_not_contains "19r no [quote-break] past a program-syntax # mistaken for a comment (codex-3 round 3)" "[quote-break]" "$OUT19R"

printf '\nCase 20: octal-arith detection\n'
OA_BAD="$TMP_ROOT/oa_bad.sh"
cat > "$OA_BAD" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
m=$(date +%m)
echo $((m+1))
EOF
OUT20="$(bash "$LINT" "$OA_BAD" 2>&1)"; EC20=$?
if [ "$EC20" -eq 1 ]; then pass "20a exit 1 on unnormalized date field in \$(( ))"; else fail "20a expected exit 1, got $EC20" "$OUT20"; fi
assert_contains "20a [octal-arith] fires" "[octal-arith]" "$OUT20"
assert_contains "20a cites the arithmetic line" "line 4" "$OUT20"

OA_OK="$TMP_ROOT/oa_ok.sh"
cat > "$OA_OK" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
m=$(date +%m)
echo $((10#$m+1))
EOF
OUT20B="$(bash "$LINT" "$OA_OK" 2>&1)"
assert_not_contains "20b 10# normalized operand is clean" "[octal-arith]" "$OUT20B"

OA_YEAR="$TMP_ROOT/oa_year.sh"
cat > "$OA_YEAR" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
y=$(date +%Y)
echo $((y+1))
EOF
OUT20C="$(bash "$LINT" "$OA_YEAR" 2>&1)"
assert_not_contains "20c date +%Y (no leading zero) is clean" "[octal-arith]" "$OUT20C"

OA_BRACKET="$TMP_ROOT/oa_bracket.sh"
cat > "$OA_BRACKET" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
m=$(date +%m)
[ "$m" -gt 5 ] && echo late
EOF
OUT20D="$(bash "$LINT" "$OA_BRACKET" 2>&1)"
assert_not_contains "20d single-bracket test is decimal, clean" "[octal-arith]" "$OUT20D"

OA_ESC="$TMP_ROOT/oa_esc.sh"
cat > "$OA_ESC" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
m=$(date +%m)
echo $((m+1)) # octal-ok: m is checked to be 1-7 above
EOF
OUT20E="$(bash "$LINT" "$OA_ESC" 2>&1)"
assert_not_contains "20e same-line # octal-ok suppresses" "[octal-arith]" "$OUT20E"

OA_FORMS="$TMP_ROOT/oa_forms.sh"
cat > "$OA_FORMS" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
d=$(date +%d)
h=$(date +%H | cut -c1-2)
(( d > 3 )) && echo a
let h2=h+1
EOF
OUT20F="$(bash "$LINT" "$OA_FORMS" 2>&1)"
assert_contains "20f (( )) form flagged" "[octal-arith] line 5" "$OUT20F"
assert_contains "20f let form flagged" "[octal-arith] line 6" "$OUT20F"

OA_EPOCH="$TMP_ROOT/oa_epoch.sh"
cat > "$OA_EPOCH" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
t=$(date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$at" +%s)
echo $((t+1))
EOF
OUT20G="$(bash "$LINT" "$OA_EPOCH" 2>&1)"
assert_not_contains "20g epoch output (+%s) with a %m input format is clean" "[octal-arith]" "$OUT20G"

OA_SELF="$TMP_ROOT/oa_self.sh"
cat > "$OA_SELF" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
m=$(date +%m)
m=$((m+1))
EOF
OUT20I="$(bash "$LINT" "$OA_SELF" 2>&1)"
assert_contains "20i reassignment from its own unnormalized value is flagged" "[octal-arith] line 4" "$OUT20I"

OA_NORM="$TMP_ROOT/oa_norm.sh"
cat > "$OA_NORM" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
m=$((10#$(date +%m)))
echo $((m+1))
EOF
OUT20J="$(bash "$LINT" "$OA_NORM" 2>&1)"
assert_not_contains "20j initializer already normalized with 10# is clean" "[octal-arith]" "$OUT20J"

OA_CUTFP="$TMP_ROOT/oa_cutfp.sh"
cat > "$OA_CUTFP" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
n=$(date +%d)
want=$(du -sk "x.$n" | cut -f1)
echo $((want+1))
EOF
OUT20K="$(bash "$LINT" "$OA_CUTFP" 2>&1)"
assert_not_contains "20k a cut that only mentions the tracked var in a path is clean" "[octal-arith]" "$OUT20K"

OA_CUTTP="$TMP_ROOT/oa_cuttp.sh"
cat > "$OA_CUTTP" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
d=$(date +%d)
x=$(echo "$d" | cut -c1-2)
echo $((x+1))
EOF
OUT20L="$(bash "$LINT" "$OA_CUTTP" 2>&1)"
assert_contains "20l cut of a tracked value stays tracked" "[octal-arith] line 5" "$OUT20L"

OA_PATHFP="$TMP_ROOT/oa_pathfp.sh"
cat > "$OA_PATHFP" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
pre="a/$(date +%Y-%m)/f"
want="$(sha256sum "$pre" | cut -d' ' -f1)"
echo $((want+1))
EOF
OUT20M="$(bash "$LINT" "$OA_PATHFP" 2>&1)"
assert_not_contains "20m a multi-field date format in a path is not a tracked field" "[octal-arith]" "$OUT20M"

OA_CMT="$TMP_ROOT/oa_cmt.sh"
cat > "$OA_CMT" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
m=$(date +%m) # normalize with 10# later
echo $((m+1))
EOF
OUT20N="$(bash "$LINT" "$OA_CMT" 2>&1)"
assert_contains "20n a 10# inside a trailing comment does not normalize" "[octal-arith] line 4" "$OUT20N"

OA_SAMELINE="$TMP_ROOT/oa_sameline.sh"
cat > "$OA_SAMELINE" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
m=$(date +%m); echo $((m+1))
EOF
OUT20O="$(bash "$LINT" "$OA_SAMELINE" 2>&1)"
assert_contains "20o assignment then arithmetic on one line is flagged" "[octal-arith] line 3" "$OUT20O"

OA_BOUND="$TMP_ROOT/oa_bound.sh"
cat > "$OA_BOUND" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
month=$(date +%m)
monthmonth=8
printf '%s %d\n' "$month" "$((monthmonth + 1))"
EOF
if bash "$LINT" "$OA_BOUND" >/dev/null 2>&1; then
    pass "20p repeated identifier monthmonth is not flagged as month"
else
    fail "20p repeated identifier monthmonth falsely flagged"
fi

OUT20H="$(bash "$LINT" --help 2>&1)"
assert_contains "20g --help documents [octal-arith]" "[octal-arith]" "$OUT20H"

printf '\nCase 21: pre-commit hook + baseline + CI changed-files step\n'

REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
mkdir -p "$TMP_ROOT/batch-bin"
cat > "$TMP_ROOT/batch-bin/shellcheck" <<'EOF'
#!/bin/sh
seen1=0
seen2=0
for arg in "$@"; do
    [ "$arg" = "$SC_FIRST" ] && seen1=1
    [ "$arg" = "$SC_SECOND" ] && seen2=1
done
[ "$seen1" -eq 1 ] && [ "$seen2" -eq 1 ] || exit 2
printf 'called\n' >> "$SC_CALLS"
EOF
chmod +x "$TMP_ROOT/batch-bin/shellcheck"
cp "$CLEAN" "$TMP_ROOT/batch-second.sh" || exit 1
if SC_CALLS="$TMP_ROOT/batch-calls" SC_FIRST="$CLEAN" SC_SECOND="$TMP_ROOT/batch-second.sh" PATH="$TMP_ROOT/batch-bin:$PATH" bash "$LINT" "$CLEAN" "$TMP_ROOT/batch-second.sh" >/dev/null &&
    [ "$(wc -l < "$TMP_ROOT/batch-calls")" -eq 1 ]; then pass "shellcheck succeeds once per batch"; else fail "batched shellcheck failed or started more than once"; fi
if [ "$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN)" -gt 1 ]; then
    mkdir -p "$TMP_ROOT/parallel-bin" "$TMP_ROOT/parallel-markers" "$TMP_ROOT/parallel-files"
    cat > "$TMP_ROOT/parallel-bin/shellcheck" <<'EOF'
#!/usr/bin/env python3
import os
from pathlib import Path
import sys
import time

markers = Path(os.environ["SC_MARKERS"])
(markers / Path(sys.argv[-1]).name).touch()
deadline = time.monotonic() + 10
while len(list(markers.iterdir())) < 2 and time.monotonic() < deadline:
    time.sleep(0.05)
sys.exit(0 if len(list(markers.iterdir())) >= 2 else 2)
EOF
    chmod +x "$TMP_ROOT/parallel-bin/shellcheck"
    PAR_ARGS=()
    for ((idx=1; idx<=129; idx++)); do
        cp "$CLEAN" "$TMP_ROOT/parallel-files/pad-$idx.sh"
        PAR_ARGS+=("$TMP_ROOT/parallel-files/pad-$idx.sh")
    done
    if CI=true SC_MARKERS="$TMP_ROOT/parallel-markers" PATH="$TMP_ROOT/parallel-bin:$PATH" bash "$LINT" "${PAR_ARGS[@]}" > "$TMP_ROOT/parallel.out" 2>&1 &&
        (set -- "$TMP_ROOT/parallel-markers/"*; [ "$#" -eq 2 ] && [ -f "$1" ] && [ -f "$2" ]); then
        pass "independent ShellCheck batches overlap"
    else
        fail "independent ShellCheck batches did not overlap" "$(cat "$TMP_ROOT/parallel.out")"
    fi
fi
if python3 -c 'import fcntl' 2>/dev/null; then
    mkdir -p "$TMP_ROOT/place-bin" "$TMP_ROOT/place-home/.himmel/locks"
    cat > "$TMP_ROOT/place-bin/shellcheck" <<'EOF'
#!/usr/bin/env bash
echo ran >> "$SC_RAN"
EOF
    chmod +x "$TMP_ROOT/place-bin/shellcheck"
    place_lint() { env CI="$1" HOME="$2" SC_RAN="$TMP_ROOT/place-ran" PATH="$TMP_ROOT/place-bin:$PATH" bash "$LINT" "$CLEAN"; }
    python3 - "$TMP_ROOT/place-home/.himmel/locks" <<'PY' &
import fcntl, os, pathlib, sys, time
folder = pathlib.Path(sys.argv[1])
held = [(folder / f"shellcheck-{n}").open("a") for n in range(os.cpu_count() or 1)]
for lock in held:
    fcntl.flock(lock, fcntl.LOCK_EX)
(folder / "held").touch()
time.sleep(600)
PY
    PLACE_HOLDER=$!
    while [ ! -e "$TMP_ROOT/place-home/.himmel/locks/held" ] && kill -0 "$PLACE_HOLDER" 2>/dev/null; do sleep 0.1; done
    if place_lint true "$TMP_ROOT/place-home" > "$TMP_ROOT/place-ci.out" 2>&1 && [ -e "$TMP_ROOT/place-ran" ] && ! grep -q waiting "$TMP_ROOT/place-ci.out"; then pass "with CI set ShellCheck waits for no other run"; else fail "with CI set ShellCheck did not run"; fi
    rm -f "$TMP_ROOT/place-ran"
    place_lint '' "$TMP_ROOT/place-home" > "$TMP_ROOT/place.out" 2>&1 &
    PLACE_RUN=$!
    while ! grep -q 'waiting' "$TMP_ROOT/place.out" && kill -0 "$PLACE_RUN" 2>/dev/null; do sleep 0.1; done
    if grep -q 'waiting' "$TMP_ROOT/place.out" && [ ! -e "$TMP_ROOT/place-ran" ]; then pass "ShellCheck waits while other runs hold all places"; else fail "ShellCheck ran although other runs hold all places" "$(cat "$TMP_ROOT/place.out")"; fi
    kill "$PLACE_HOLDER" 2>/dev/null
    wait "$PLACE_HOLDER" 2>/dev/null
    if wait "$PLACE_RUN" && [ -e "$TMP_ROOT/place-ran" ]; then pass "it goes on when a run that held them is killed"; else fail "the waiting run did not finish" "$(cat "$TMP_ROOT/place.out")"; fi
    : > "$TMP_ROOT/no-folder"
    if place_lint '' "$TMP_ROOT/no-folder" >/dev/null 2>&1; then pass "a home that can't hold the locks does not stop the lint"; else fail "a home that can't hold the locks stops the lint"; fi
fi
if command -v shellcheck >/dev/null 2>&1; then
    SC_FMT_DIR="$TMP_ROOT/sc-fmt"
    mkdir -p "$SC_FMT_DIR"
    printf '#!/usr/bin/env bash\nunused_var=1\n' > "$SC_FMT_DIR/warn.sh"
    printf '%s/warn.sh\tshellcheck\t1\tseed\n' "$SC_FMT_DIR" > "$SC_FMT_DIR/base.tsv"
    if SHELLCHECK_OPTS="--format=gcc" bash "$LINT" --baseline "$SC_FMT_DIR/base.tsv" "$SC_FMT_DIR/warn.sh" >/dev/null 2>&1; then
        pass "SHELLCHECK_OPTS format override does not break JSON parsing"
    else
        fail "SHELLCHECK_OPTS format override broke shell-lint JSON parsing"
    fi
    SC_SRC_DIR="$TMP_ROOT/sc-src-batch"
    mkdir -p "$SC_SRC_DIR"
    printf '#!/usr/bin/env bash\nexport SHARED_VAL=1\n' > "$SC_SRC_DIR/lib.sh"
    cat > "$SC_SRC_DIR/reader.sh" <<'EOF'
#!/usr/bin/env bash
. ./lib.sh
printf '%s\n' "$SHARED_VAL"
EOF
    SRC_ARGS=("$SC_SRC_DIR/reader.sh")
    for ((idx=1; idx<=130; idx++)); do
        printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s"\n' "$idx" > "$SC_SRC_DIR/pad-$idx.sh"
        SRC_ARGS+=("$SC_SRC_DIR/pad-$idx.sh")
    done
    SRC_ARGS+=("$SC_SRC_DIR/lib.sh")
    if (cd "$SC_SRC_DIR" && bash "$LINT" "${SRC_ARGS[@]}" >/dev/null 2>&1); then
        pass "cross-batch source dependency resolves deterministically past 128 files"
    else
        fail "cross-batch source dependency failed across 128-file boundary"
    fi
    printf '#!/usr/bin/env bash\nunused_var=1\n' > "${SRC_ARGS[1]}"
    printf '#!/usr/bin/env bash\nunused_var=2\n' > "${SRC_ARGS[130]}"
    OUT_ORD="$(cd "$SC_SRC_DIR" && bash "$LINT" "${SRC_ARGS[@]}" 2>&1)"; EC_ORD=$?
    ORDERED="$(grep -Fx -e "${SRC_ARGS[1]}:" -e "${SRC_ARGS[130]}:" <<< "$OUT_ORD")"
    if [ "$EC_ORD" -eq 1 ] && [ "$ORDERED" = "$(printf '%s:\n' "${SRC_ARGS[1]}" "${SRC_ARGS[130]}")" ]; then
        pass "parallel batches report findings in input batch order"
    else
        fail "parallel batch findings missing or out of order" "$OUT_ORD"
    fi
fi
HOOK_ENTRY="$(awk '/^ *- id: shell-lint$/{f=1;next} f&&/^ *- id:/{exit} f&&/^ *entry:/{sub(/^ *entry: */,"");print;exit}' "$REPO_ROOT/scripts/hooks/fixtures/former-commit-checks.yaml")"
if [ -n "$HOOK_ENTRY" ]; then pass "21a shell-lint hook is registered in .pre-commit-config.yaml"; else fail "21a no shell-lint hook in .pre-commit-config.yaml"; fi

GATE="$TMP_ROOT/gate"
mkdir -p "$GATE/scripts/lint"
mkdir -p "$GATE/scripts/lib"
cp "$SCRIPT_DIR/../lib/staged-index-files.py" "$GATE/scripts/lib/"
cp "$LINT" "$SCRIPT_DIR/hook-parse-check.sh" "$SCRIPT_DIR/shell-lint-batch.awk" "$SCRIPT_DIR/shell-lint-batch.py" "$GATE/scripts/lint/"
printf '' > "$GATE/scripts/lint/shell-lint-baseline.tsv"
(
    cd "$GATE" || exit 1
    git init -q
    git config user.email t@t
    git config user.name t
    git add scripts
    git commit -q -m seed
    cat > bad.sh <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
tmp=$(mktemp)
printf '%s\n' "$tmp"
EOF
    cat > good.sh <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
tmp=$(mktemp "${TMPDIR:-/tmp}/x.XXXXXX")
printf '%s\n' "$tmp"
EOF
) >/dev/null 2>&1

if [ "$HAVE_SHELLCHECK" = 1 ]; then
    printf 'disable=SC2034\n' > "$GATE/.shellcheckrc"
    (cd "$GATE" && git add .shellcheckrc && git commit -qm config) || exit 2
    printf '#!/bin/sh\nunused=value\n' > "$GATE/configured.sh"
    if (cd "$GATE" && git add configured.sh && bash "$LINT" --staged) > "$TMP_ROOT/configured.out" 2>&1; then
        pass "staged ShellCheck honors repository configuration"
    else
        fail "staged ShellCheck lost repository configuration" "$(cat "$TMP_ROOT/configured.out")"
    fi
    (cd "$GATE" && git reset -q configured.sh) || exit 2
    printf 'external-sources=true\nsource-path=SCRIPTDIR\ndisable=SC1091\n' > "$GATE/.shellcheckrc"
    mkdir "$GATE/nested"
    printf 'if then\n' > "$GATE/nested/include"
    (cd "$GATE" && git add .shellcheckrc nested/include && git commit -qm source) || exit 2
    printf '#!/bin/sh\n. ./include\n' > "$GATE/nested/reader.sh"
    (cd "$GATE" && git add nested/reader.sh) || exit 2
    src_rc=0
    src_out=$(cd "$GATE" && bash "$LINT" --staged 2>&1) || src_rc=$?
    if [ "$src_rc" = 1 ] && grepq "$src_out" -F 'SC1094'; then pass "staged ShellCheck follows indexed relative sources"; else fail "staged relative source diagnostics" "$src_out"; fi
    mkdir "$TMP_ROOT/sc-home"
    cp "$GATE/.shellcheckrc" "$TMP_ROOT/sc-home/.shellcheckrc"
    (cd "$GATE" && git rm -q .shellcheckrc) || exit 2
    src_rc=0
    src_out=$(cd "$GATE" && HOME="$TMP_ROOT/sc-home" env -u SHELLCHECK_OPTS bash "$LINT" --staged 2>&1) || src_rc=$?
    if [ "$src_rc" = 1 ] && grepq "$src_out" -F 'SC1094'; then pass "user ShellCheck configuration follows indexed sources"; else fail "user source configuration" "$src_out"; fi
    mkdir "$TMP_ROOT/sc-thin-bin" "$TMP_ROOT/sc-empty-home"
    printf '#!/bin/sh\ntest -f nested/reader.sh && test -f .shellcheckrc && test ! -e nested/include\n' > "$TMP_ROOT/sc-thin-bin/shellcheck"
    chmod +x "$TMP_ROOT/sc-thin-bin/shellcheck"
    printf 'external-sources=false\n# external-sources=true\n' > "$GATE/.shellcheckrc"
    if (cd "$GATE" && git add .shellcheckrc && HOME="$TMP_ROOT/sc-empty-home" PATH="$TMP_ROOT/sc-thin-bin:$PATH" env -u SHELLCHECK_OPTS -u XDG_CONFIG_HOME bash "$LINT" --staged) > "$TMP_ROOT/thin.out" 2>&1; then
        pass "disabled and commented source settings keep the snapshot scoped"
    else
        fail "disabled source settings expanded the snapshot" "$(cat "$TMP_ROOT/thin.out")"
    fi
    (cd "$GATE" && git reset -q nested/reader.sh) || exit 2
fi

OUT21B="$(cd "$GATE" && git add bad.sh && bash -c "${HOOK_ENTRY:-false}" 2>&1)"; EC21B=$?
if [ "$EC21B" -eq 1 ]; then pass "21b hook entry refuses a staged mktemp with no template"; else fail "21b expected exit 1, got $EC21B" "$OUT21B"; fi
assert_contains "21b reports [mktemp]" "[mktemp]" "$OUT21B"

OUT21C="$(cd "$GATE" && git reset -q bad.sh && git add good.sh && bash -c "${HOOK_ENTRY:-false}" 2>&1)"; EC21C=$?
if [ "$EC21C" -eq 0 ]; then pass "21c hook entry passes a clean staged file"; else fail "21c expected exit 0, got $EC21C" "$OUT21C"; fi

printf 'bad.sh\tmktemp\t1\n' > "$GATE/scripts/lint/shell-lint-baseline.tsv"
OUT21D="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --baseline scripts/lint/shell-lint-baseline.tsv bad.sh 2>&1)"; EC21D=$?
if [ "$EC21D" -eq 0 ]; then pass "21d finding within its baseline count is accepted"; else fail "21d expected exit 0, got $EC21D" "$OUT21D"; fi
cat >> "$GATE/bad.sh" <<'EOF'
x=$(mktemp)
EOF
OUT21E="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --baseline scripts/lint/shell-lint-baseline.tsv bad.sh 2>&1)"; EC21E=$?
if [ "$EC21E" -eq 1 ]; then pass "21e a finding above its baseline count fails"; else fail "21e expected exit 1, got $EC21E" "$OUT21E"; fi
printf '#!/usr/bin/env bash\nif then\n' > "$GATE/parse.sh"
printf 'parse.sh\tparse\t1\n' > "$GATE/scripts/lint/shell-lint-baseline.tsv"
OUT21F="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --baseline scripts/lint/shell-lint-baseline.tsv parse.sh 2>&1)"; EC21F=$?
if [ "$EC21F" -eq 1 ]; then pass "21f a [parse] row in the baseline is never honoured"; else fail "21f expected exit 1, got $EC21F" "$OUT21F"; fi

(cd "$GATE" && git add bad.sh good.sh && git commit -q -m add) >/dev/null 2>&1
printf '' > "$GATE/scripts/lint/shell-lint-baseline.tsv"
OUT21G="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --changed HEAD~1..HEAD --baseline scripts/lint/shell-lint-baseline.tsv 2>&1)"; EC21G=$?
if [ "$EC21G" -eq 1 ]; then pass "21g --changed fails on a violating file in the range"; else fail "21g expected exit 1, got $EC21G" "$OUT21G"; fi
assert_contains "21g names the violating file" "bad.sh" "$OUT21G"
assert_not_contains "21g does not lint a file outside the range" "shell-lint.sh:" "$OUT21G"
OUT21H="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --changed no-such-ref..HEAD 2>&1)"; EC21H=$?
if [ "$EC21H" -eq 2 ]; then pass "21h --changed with an unresolvable range exits 2 (fail closed)"; else fail "21h expected exit 2, got $EC21H" "$OUT21H"; fi

OUT21I="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --baseline scripts/lint/shell-lint-baseline.tsv --write-baseline bad.sh 2>&1)"; EC21I=$?
if [ "$EC21I" -eq 0 ] && grepq "$(cat "$GATE/scripts/lint/shell-lint-baseline.tsv")" -F "bad.sh	mktemp	2"; then
    pass "21i --write-baseline records the per-file tag count"
else
    fail "21i baseline not written as expected (rc $EC21I)" "$OUT21I"
fi

OUT21J="$(cd "$REPO_ROOT" && bash scripts/lint/shell-lint.sh --baseline scripts/lint/shell-lint-baseline.tsv scripts/lint/shell-lint.sh scripts/lint/test-shell-lint.sh 2>&1)"; EC21J=$?
if [ "$EC21J" -eq 0 ]; then pass "21j committed baseline: the lint's own files are clean"; else fail "21j expected exit 0, got $EC21J" "$OUT21J"; fi
if grepq "$(cat "$REPO_ROOT/scripts/ci/lint-changed.sh")" -E 'bash "scripts/lint/[$]1[.]sh" --changed "[$]base[.][.]HEAD"' &&
    grepq "$(cat "$REPO_ROOT/.github/workflows/pr.yml")" -E 'bash "[$]lint" "[$]RUNNER_TEMP/lint-changed" HEAD\^1$'; then
    pass "21k the lint job lints HEAD^1..HEAD, the PR's changed files, not a stale base sha range"
else
    fail "21k the lint job does not run shell-lint over HEAD^1..HEAD"
fi

(
    cd "$GATE" || exit 1
    git add bad.sh good.sh && git commit -q -m seed2
    git mv bad.sh moved.sh
    cat >> moved.sh <<'EOF'
y=$(mktemp)
EOF
    git add moved.sh && git commit -q -m rename
) >/dev/null 2>&1
printf '' > "$GATE/scripts/lint/shell-lint-baseline.tsv"
OUT21L="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --changed HEAD~1..HEAD --baseline scripts/lint/shell-lint-baseline.tsv 2>&1)"; EC21L=$?
if [ "$EC21L" -eq 1 ]; then pass "21l --changed lints a renamed file"; else fail "21l expected exit 1, got $EC21L" "$OUT21L"; fi
assert_contains "21l names the new path" "moved.sh" "$OUT21L"
(cd "$GATE" && git reset -q --hard HEAD~1 && git mv bad.sh moved.sh && cat >> moved.sh <<'EOF'
y=$(mktemp)
EOF
git add moved.sh) >/dev/null 2>&1
OUT21M="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --staged --baseline scripts/lint/shell-lint-baseline.tsv 2>&1)"; EC21M=$?
if [ "$EC21M" -eq 1 ]; then pass "21m --staged lints a renamed file"; else fail "21m expected exit 1, got $EC21M" "$OUT21M"; fi

OUT21N="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --baseline "$TMP_ROOT/wb.txt" --write-baseline parse.sh 2>&1)"; EC21N=$?
if [ "$EC21N" -eq 1 ]; then pass "21n --write-baseline still reports a [parse] finding"; else fail "21n expected exit 1, got $EC21N" "$OUT21N"; fi
assert_contains "21n reports [parse]" "[parse]" "$OUT21N"
OUT21O="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --baseline "$TMP_ROOT/no-such-dir/wb.txt" --write-baseline good.sh 2>&1)"; EC21O=$?
if [ "$EC21O" -eq 2 ]; then pass "21o --write-baseline to an unwritable path exits 2"; else fail "21o expected exit 2, got $EC21O" "$OUT21O"; fi

(cd "$GATE" && cat > "é.sh" <<'EOF'
y=$(mktemp)
EOF
git add "é.sh") >/dev/null 2>&1
OUT21P="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --staged --baseline scripts/lint/shell-lint-baseline.tsv 2>&1)"
assert_contains "21p --staged lints a non-ASCII filename" "é.sh" "$OUT21P"
cat > "$GATE/dot.sh" <<'EOF'
y=$(mktemp)
EOF
printf 'dot.sh\tmktemp\t9\ndot.sh\tshellcheck\t9\n' > "$TMP_ROOT/dot.txt"
OUT21Q="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --baseline "$TMP_ROOT/dot.txt" ./dot.sh 2>&1)"; EC21Q=$?
if [ "$EC21Q" -eq 0 ]; then pass "21q a ./ path matches its baseline row"; else fail "21q expected exit 0, got $EC21Q" "$OUT21Q"; fi

(cd "$GATE" && cat > "$(printf 'nl\nname.sh')" <<'EOF'
y=$(mktemp)
EOF
git add -A -- ':(glob)nl*') >/dev/null 2>&1
OUT21R="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --staged --baseline scripts/lint/shell-lint-baseline.tsv 2>&1)"; EC21R=$?
if [ "$EC21R" -eq 2 ]; then pass "21r --staged refuses a filename with a newline"; else fail "21r expected exit 2, got $EC21R" "$OUT21R"; fi
assert_contains "21r says why" "newline" "$OUT21R"

(cd "$GATE" && git rm -q -f --cached -- ':(glob)nl*' && rm -f nl*
cat > "$(printf 'ctl\001x.sh')" <<'EOF'
y=$(mktemp)
EOF
git add -A -- ':(glob)ctl*') >/dev/null 2>&1
OUT21S="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --staged --baseline scripts/lint/shell-lint-baseline.tsv 2>&1)"
assert_contains "21s --staged lints a name holding a control byte" "ctl" "$OUT21S"

if [ "$HAVE_SHELLCHECK" = 1 ]; then
    SRC="$TMP_ROOT/sources"
    mkdir -p "$SRC/lib"
    sources_commit() { (cd "$SRC" && git add -A && git -c user.email=t@t -c user.name=t commit -qm "$1") || exit 2; }
    sources_lint() { SRC_OUT="$(cd "$SRC" && bash "$LINT" --changed HEAD^1..HEAD "$@" 2>&1)"; SRC_RC=$?; }
    git init -q "$SRC" || exit 2
    printf 'disable=SC1091\n' > "$SRC/.shellcheckrc"
    cat > "$SRC/quiet.subshell" <<'EOF'
#!/usr/bin/env bash
quiet() { (export LC_ALL=C; sort "$1"); }
EOF
    cat > "$SRC/quiet.plain" <<'EOF'
#!/usr/bin/env bash
quiet() { sort "$1"; }
EOF
    cat > "$SRC/lib/middle.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck source=lib/quiet.sh
. lib/quiet.sh
EOF
    cat > "$SRC/dashed.sh" <<'EOF'
#!/usr/bin/env bash
. -- lib/quiet.sh
quiet "$0"
echo "$LC_ALL"
EOF
    cat > "$SRC/combined.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck disable=SC2034 source=lib/quiet.sh
. "$1"
quiet "$0"
echo "$LC_ALL"
EOF
    cat > "$SRC/reader.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck source=lib/middle.sh
. lib/middle.sh
quiet "$0"
EOF
    cp "$SRC/quiet.subshell" "$SRC/lib/quiet.sh"
    sources_commit seed
    cat >> "$SRC/reader.sh" <<'EOF'
echo "$LC_ALL"
EOF
    sources_commit reader
    sources_lint
    if [ "$SRC_RC" -eq 0 ]; then pass "21t the changed file alone shows no finding"; else fail "21t expected exit 0, got $SRC_RC" "$SRC_OUT"; fi
    sources_lint --with-sources
    if [ "$SRC_RC" -eq 1 ]; then pass "21u --with-sources reads what a changed file sources"; else fail "21u expected exit 1, got $SRC_RC" "$SRC_OUT"; fi
    assert_contains "21u names the finding in the changed file" "line 5: SC2031" "$SRC_OUT"

    cp "$SRC/quiet.plain" "$SRC/lib/quiet.sh"
    sources_commit "library without the subshell"
    sources_lint --with-sources
    if [ "$SRC_RC" -eq 0 ]; then pass "21v a clean library change stays green"; else fail "21v expected exit 0, got $SRC_RC" "$SRC_OUT"; fi
    assert_contains "21v counts the files that source it" "also read 4 file(s)" "$SRC_OUT"
    cp "$SRC/quiet.subshell" "$SRC/lib/quiet.sh"
    sources_commit "library with the subshell"
    sources_lint --with-sources
    if [ "$SRC_RC" -eq 1 ]; then pass "21w a library change that breaks a file which sources it is red"; else fail "21w expected exit 1, got $SRC_RC" "$SRC_OUT"; fi
    assert_contains "21w names the file that sources it" "/reader.sh:" "$SRC_OUT"
    printf 'reader.sh\tshellcheck\t9\n' > "$TMP_ROOT/reader.tsv"
    sources_lint --with-sources --baseline "$TMP_ROOT/reader.tsv"
    assert_contains "21w a baseline row does not hide a finding in an unchanged file" "/reader.sh:" "$SRC_OUT"
    SHELL_LINT_REUSE_SHELLCHECK=1 sources_lint --with-sources
    assert_contains "21w the reuse setting does not switch the sources off" "/reader.sh:" "$SRC_OUT"
    assert_contains "21w reads a source line with --" "/dashed.sh:" "$SRC_OUT"
    assert_contains "21w reads a directive with two settings" "/combined.sh:" "$SRC_OUT"
    mkdir "$TMP_ROOT/broken-grep"
    cat > "$TMP_ROOT/broken-grep/git" <<'EOF'
#!/usr/bin/env python3
import os
import signal
import sys

if "grep" in sys.argv:
    # SIGKILL, not abort(): macOS shows a crash window for an abort.
    os.kill(os.getpid(), signal.SIGKILL)
os.execv(os.environ["REAL_GIT"], ["git", *sys.argv[1:]])
EOF
    chmod +x "$TMP_ROOT/broken-grep/git"
    REAL_GIT="$(command -v git)" PATH="$TMP_ROOT/broken-grep:$PATH" sources_lint --with-sources
    if [ "$SRC_RC" -eq 2 ]; then pass "21y a search that dies stops the lint"; else fail "21y expected exit 2, got $SRC_RC" "$SRC_OUT"; fi
    (cd "$SRC" && git mv lib/quiet.sh lib/quiet) || exit 2
    sources_commit "library moved away"
    sources_lint --with-sources
    assert_contains "21z the old path of a moved library still counts its readers" "also read 4 file(s)" "$SRC_OUT"
    cat > "$SRC/plain.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck source=lib/quiet
. lib/quiet
quiet "$0"
echo "$LC_ALL"
EOF
    sed 1d "$SRC/lib/middle.sh" | sed 's/quiet[.]sh/quiet/' > "$SRC/lib/bridge.inc"
    sed 's/quiet$/bridge.inc/' "$SRC/plain.sh" > "$SRC/bridged.sh"
    sed 1d "$SRC/quiet.plain" > "$SRC/lib/quiet"
    sources_commit "library without a shebang"
    sed 1d "$SRC/quiet.subshell" > "$SRC/lib/quiet"
    sources_commit "library without a shebang, with the subshell"
    sources_lint --with-sources
    assert_contains "21z a library without .sh and shebang counts too" "/plain.sh:" "$SRC_OUT"
    assert_contains "21z a library between the two with another ending and no shebang counts too" "/bridged.sh:" "$SRC_OUT"
    mkdir "$TMP_ROOT/few-bin"
    cat > "$TMP_ROOT/few-bin/shellcheck" <<'EOF'
#!/usr/bin/env bash
mkdir "$SC_CALLS.busy" 2> /dev/null || echo together >> "$SC_CALLS"
while [ "$1" != -- ]; do shift; done
shift
printf '%s\n' "$#" >> "$SC_CALLS"
sleep 0.2
rmdir "$SC_CALLS.busy" 2> /dev/null || true
EOF
    chmod +x "$TMP_ROOT/few-bin/shellcheck"
    for reader in 1 2 3 4 5 6; do cp "$SRC/plain.sh" "$SRC/later$reader.sh"; done
    sources_commit "more files that load it"
    for reader in 1 2 3 4 5 6; do cp "$SRC/plain.sh" "$SRC/more$reader.sh"; done
    echo ':' >> "$SRC/lib/quiet"
    sources_commit "six files and the library"
    CI="" SHELL_LINT_JOBS="" SC_CALLS="$TMP_ROOT/few-calls" PATH="$TMP_ROOT/few-bin:$PATH" sources_lint --with-sources
    if [ "$SRC_RC" -eq 0 ] && [ "$(wc -l < "$TMP_ROOT/few-calls")" -ge 4 ] && ! grep -q together "$TMP_ROOT/few-calls"; then pass "21z outside CI one ShellCheck runs at a time"; else fail "21z ShellChecks ran side by side, or not at all (exit $SRC_RC)" "$(sort "$TMP_ROOT/few-calls" | uniq -c)"; fi
    if [ "$(grep -c '^[1-4]$' "$TMP_ROOT/few-calls")" -eq "$(wc -l < "$TMP_ROOT/few-calls")" ]; then pass "21z changed files go out in small groups too"; else fail "21z a ShellCheck got a long list" "$(sort "$TMP_ROOT/few-calls" | uniq -c)"; fi
fi
OUT21X="$(bash "$LINT" --with-sources "$CLEAN" 2>&1)"; EC21X=$?
if [ "$EC21X" -eq 2 ]; then pass "21x --with-sources without a range exits 2"; else fail "21x expected exit 2, got $EC21X" "$OUT21X"; fi

printf '\nCase 22: pinned shellcheck + fail-closed without shellcheck\n'

REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PR_YML="$REPO_ROOT/.github/workflows/pr.yml"
PC_YAML="$REPO_ROOT/.pre-commit-config.yaml"

PIN_REV="$(awk '/repo:.*shellcheck-py/ {f=1; next} f && /rev:/ {sub(/^.*rev:[ ]*v?/, ""); print; exit}' "$PC_YAML")"
if [ -n "$PIN_REV" ]; then pass "22a pinned shellcheck-py rev read from .pre-commit-config.yaml ($PIN_REV)"; else fail "22a no shellcheck-py rev in .pre-commit-config.yaml"; fi
SC15="$TMP_ROOT/sc2015.sh"
cat > "$SC15" <<'FIXEOF'
#!/usr/bin/env bash
set -uo pipefail
for x in 1 2; do
    [ "$x" = 1 ] && [ -n "$x" ] || continue
    echo "$x"
done
FIXEOF
sc_version() { "$1" --version 2>/dev/null | awk '/^version:/ {print $2}'; }
sc_fetch() { uv pip install -q --target "$TMP_ROOT/$1" "shellcheck-py==$2" >/dev/null 2>&1; }
PIN_VER="${PIN_REV%.*}"
PIN_BIN=""
if command -v uv >/dev/null 2>&1 && sc_fetch sc-old 0.10.0.1; then
    if [ "$(sc_version "$TMP_ROOT/sc-old/bin/shellcheck")" = 0.10.0 ]; then
        OUT22B="$(PATH="$TMP_ROOT/sc-old/bin:$PATH" bash "$LINT" "$SC15" 2>&1)"; EC22B=$?
        if [ "$EC22B" -eq 1 ]; then pass "22b shellcheck 0.10 first on PATH: shell-lint exits 1"; else fail "22b expected exit 1, got $EC22B" "$OUT22B"; fi
        assert_contains "22b names SC2015" "SC2015" "$OUT22B"
    else
        fail "22b the fetched shellcheck 0.10 does not run here"
    fi
else
    printf '  SKIP: uv or network unavailable — 22b (shellcheck 0.10) skipped\n'
fi
if command -v uv >/dev/null 2>&1 && [ -n "$PIN_REV" ] && sc_fetch sc-pin "$PIN_REV"; then
    if [ "$(sc_version "$TMP_ROOT/sc-pin/bin/shellcheck")" = "$PIN_VER" ]; then
        PIN_BIN="$TMP_ROOT/sc-pin/bin"
        OUT22C="$(PATH="$PIN_BIN:$PATH" bash "$LINT" "$SC15" 2>&1)"; EC22C=$?
        if [ "$EC22C" -eq 0 ]; then pass "22c pinned shellcheck first on PATH: shell-lint exits 0"; else fail "22c expected exit 0, got $EC22C" "$OUT22C"; fi
    else
        fail "22c the fetched pinned shellcheck does not run here as $PIN_VER"
    fi
else
    printf '  SKIP: uv or network unavailable — 22c (pinned shellcheck) skipped\n'
fi

LINT_JOB="$(awk '/^  lint:/ {f=1; print; next} f && /^  [a-z]/ {exit} f {print}' "$PR_YML")"
PIN_LN="$(grep -n 'requirements-shellcheck.txt' <<< "$LINT_JOB" | head -1 | cut -d: -f1)"
SL_LN="$(grep -n 'name: lints of the changed lines' <<< "$LINT_JOB" | head -1 | cut -d: -f1)"
if [ -n "$PIN_LN" ] && [ -n "$SL_LN" ] && [ "$PIN_LN" -lt "$SL_LN" ]; then pass "22d lint job installs the pinned shellcheck before the shell-lint step"; else fail "22d pinned shellcheck install not before shell-lint step in pr.yml" "pin line=${PIN_LN:-none} shell-lint line=${SL_LN:-none}"; fi
assert_contains "22d rev is read from .pre-commit-config.yaml" "pre-commit-config.yaml" "$LINT_JOB"
assert_not_contains "22d no hand-copied rev in the lint job" "shellcheck-py==0." "$LINT_JOB"
assert_contains "22d prints the shellcheck version" "shellcheck --version" "$LINT_JOB"

NOSC_BIN="$TMP_ROOT/nosc-bin"
mkdir -p "$NOSC_BIN"
_old_ifs="$IFS"; IFS=:
for _d in $PATH; do
    [ -d "$_d" ] || continue
    for _t in "$_d"/*; do
        [ -x "$_t" ] || continue
        [ -d "$_t" ] && continue
        _n="${_t##*/}"
        [ "$_n" = shellcheck ] && continue
        [ -e "$NOSC_BIN/$_n" ] || ln -s "$_t" "$NOSC_BIN/$_n" 2>/dev/null
    done
done
IFS="$_old_ifs"
NOSC_REPO="$TMP_ROOT/nosc-repo"
mkdir -p "$NOSC_REPO"
(cd "$NOSC_REPO" && git init -q . && git config user.email t@t && git config user.name t \
  && printf '#!/usr/bin/env bash\nset -uo pipefail\necho hi\n' > ok.sh && git add ok.sh) >/dev/null 2>&1
OUT22E="$(cd "$NOSC_REPO" && PATH="$NOSC_BIN" bash "$LINT" --staged 2>&1)"; EC22E=$?
if [ "$EC22E" -ne 0 ]; then pass "22e --staged without shellcheck exits non-zero ($EC22E)"; else fail "22e expected non-zero exit with no shellcheck, got 0" "$OUT22E"; fi
assert_contains "22e says shellcheck is required" "shellcheck is required" "$OUT22E"
OUT22F="$(cd "$NOSC_REPO" && PATH="$NOSC_BIN" bash "$LINT" ok.sh 2>&1)"; EC22F=$?
if [ "$EC22F" -eq 0 ]; then pass "22f explicit FILE mode without shellcheck still runs errexit checks (exit 0)"; else fail "22f expected exit 0, got $EC22F" "$OUT22F"; fi
(cd "$NOSC_REPO" && git commit -q -m init) >/dev/null 2>&1
OUT22G="$(cd "$NOSC_REPO" && PATH="$NOSC_BIN" bash "$LINT" --changed "HEAD..HEAD" 2>&1)"; EC22G=$?
if [ "$EC22G" -ne 0 ]; then pass "22g --changed without shellcheck exits non-zero ($EC22G)"; else fail "22g expected non-zero exit with no shellcheck, got 0" "$OUT22G"; fi
assert_contains "22g says shellcheck is required" "shellcheck is required" "$OUT22G"

STEP22H="$TMP_ROOT/step22h.sh"
awk '/- name: lints of the changed lines/ {f=1; next} f && /run: \|/ {g=1; next} g && /^      - name:/ {exit} g {sub(/^          /, ""); print}' <<< "$LINT_JOB" > "$STEP22H"
STUB22H="$TMP_ROOT/stub22h"
mkdir -p "$STUB22H/scripts/ci" "$STUB22H/bin"
cat > "$STUB22H/bin/git" <<'EOF'
#!/bin/sh
[ "$1" != cat-file ]
EOF
chmod +x "$STUB22H/bin/git"
cp "$PC_YAML" "$STUB22H/" && echo 'exit 0' > "$STUB22H/scripts/ci/lint-changed.sh"
for _v in 0.9.0 0.12.0; do
    printf '#!/bin/sh\nprintf "ShellCheck - shell script analysis tool\\nversion: %s\\nlicense: GNU GPL, version 3\\n"\n' "$_v" > "$STUB22H/bin/shellcheck"
    chmod +x "$STUB22H/bin/shellcheck"
    OUT22H="$(cd "$STUB22H" && PATH="$STUB22H/bin:$PATH" bash "$STEP22H" 2>&1)"; EC22H=$?
    if [ "$_v" = 0.9.0 ]; then
        if [ "$EC22H" -ne 0 ]; then pass "22h step fails when shellcheck $_v is not the pinned 0.12.0.1"; else fail "22h step passed with the wrong shellcheck" "$OUT22H"; fi
    else
        if [ "$EC22H" -eq 0 ]; then pass "22h step passes when shellcheck $_v is the pinned 0.12.0.1"; else fail "22h step failed with the pinned shellcheck" "$OUT22H"; fi
    fi
done

STEP22I="$TMP_ROOT/step22i.sh"
awk '/- name: pinned shellcheck for shell-lint/ {f=1; next} f && /^      - / {exit} f' <<< "$LINT_JOB" > "$TMP_ROOT/step22i.yml"
assert_not_contains "22i the step also runs in the CI image, which can be older than the pin" " if:" "$(cat "$TMP_ROOT/step22i.yml")"
sed -n 's/^          //p' "$TMP_ROOT/step22i.yml" > "$STEP22I"
mkdir -p "$STUB22H/.github/ci-image" && cp "$REPO_ROOT/.github/ci-image/requirements-shellcheck.txt" "$STUB22H/.github/ci-image/"
cat > "$STUB22H/bin/python" <<'EOF'
#!/bin/sh
echo "$*" >> "$RUNNER_TEMP/pip"
EOF
chmod +x "$STUB22H/bin/python"
for _v in 0.11.0 0.12.0; do
    mkdir -p "$TMP_ROOT/run22i-$_v" && : > "$TMP_ROOT/run22i-$_v/path"
    printf '#!/bin/sh\necho "version: %s"\n' "$_v" > "$STUB22H/bin/shellcheck"
    OUT22I="$(cd "$STUB22H" && PATH="$STUB22H/bin:$PATH" RUNNER_TEMP="$TMP_ROOT/run22i-$_v" GITHUB_PATH="$TMP_ROOT/run22i-$_v/path" bash -e "$STEP22I" 2>&1)"; EC22I=$?
    if [ "$EC22I" -eq 0 ]; then pass "22i the step ends well with shellcheck $_v on PATH"; else fail "22i the step ended with $EC22I" "$OUT22I"; fi
done
assert_contains "22i an older shellcheck is replaced from the hashed file" "--require-hashes" "$(cat "$TMP_ROOT/run22i-0.11.0/pip" 2>&1)"
assert_contains "22i the new one comes first on PATH" "$TMP_ROOT/run22i-0.11.0/shellcheck-pinned/bin" "$(cat "$TMP_ROOT/run22i-0.11.0/path")"
if [ ! -e "$TMP_ROOT/run22i-0.12.0/pip" ] && [ ! -s "$TMP_ROOT/run22i-0.12.0/path" ]; then pass "22i the pinned one stays as it is"; else fail "22i the pinned shellcheck was installed again" "$OUT22I"; fi

if [ "$HAVE_SHELLCHECK" -eq 1 ] && python3 -I -c 'import pre_commit, identify' 2>/dev/null; then
    REUSE_DIR="$TMP_ROOT/reuse-repo"
    mkdir -p "$REUSE_DIR/z-excluded" "$TMP_ROOT/reuse-bin" "$TMP_ROOT/reuse-home" "$TMP_ROOT/reuse-pre-commit"
    REAL_SC="$(command -v shellcheck)"
    cat > "$TMP_ROOT/reuse-bin/shellcheck" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$SC_LOG"
exec "$REAL_SC" "$@"
EOF
    chmod +x "$TMP_ROOT/reuse-bin/shellcheck"
    (
        cd "$REUSE_DIR" || exit 2
        git init -q -b main && git config user.email t@t && git config user.name t || exit 2
        cat > .pre-commit-config.yaml <<'EOF'
repos:
  - repo: local
    hooks:
      - id: shellcheck
        name: shellcheck
        entry: shellcheck
        language: system
        types: [shell]
        exclude: '^z-excluded/'
        alias: sc-alias
        stages: [manual]
EOF
        git add .pre-commit-config.yaml && git commit -qm base && git checkout -qb topic || exit 2
        for ((idx=1; idx<=128; idx++)); do
            cp "$CLEAN" "a-$idx.sh" || exit 2
        done
        printf '#!/usr/bin/env bash\nunused_var=1\n' > z-excluded/finding.sh
        git add -A && git commit -qm topic && git checkout -q main && git merge -q --no-ff topic || exit 2
    ) || exit 2
    OUT_REUSE="$(cd "$REUSE_DIR" && HOME="$TMP_ROOT/reuse-home" PRE_COMMIT_HOME="$TMP_ROOT/reuse-pre-commit" PATH="$TMP_ROOT/reuse-bin:$PATH" REAL_SC="$REAL_SC" SC_LOG="$TMP_ROOT/reuse-calls" SKIP='' SHELL_LINT_REUSE_SHELLCHECK=1 bash "$LINT" --changed HEAD^1..HEAD 2>&1)"; EC_REUSE=$?
    if [ "$EC_REUSE" -eq 1 ] && grepq "$OUT_REUSE" -F 'SC2034' && grepq "$OUT_REUSE" -F 'z-excluded/finding.sh:' &&
        [ "$(wc -l < "$TMP_ROOT/reuse-calls")" -eq 1 ]; then
        pass "CI reuses covered batches but checks an excluded shell file"
    else
        fail "CI reuse must retain excluded-file findings without rescanning covered batches" "$OUT_REUSE"
    fi
    : > "$TMP_ROOT/reuse-calls"
    OUT_SKIP_REUSE="$(cd "$REUSE_DIR" && HOME="$TMP_ROOT/reuse-home" PRE_COMMIT_HOME="$TMP_ROOT/reuse-pre-commit" PATH="$TMP_ROOT/reuse-bin:$PATH" REAL_SC="$REAL_SC" SC_LOG="$TMP_ROOT/reuse-calls" SKIP=' sc-alias ' SHELL_LINT_REUSE_SHELLCHECK=1 bash "$LINT" --changed HEAD^1..HEAD 2>&1)"; EC_SKIP_REUSE=$?
    if [ "$EC_SKIP_REUSE" -eq 1 ] && [ "$(wc -l < "$TMP_ROOT/reuse-calls")" -eq 2 ]; then
        pass "CI reuse falls back when a hook may have been skipped"
    else
        fail "CI reuse trusted a potentially skipped hook" "$OUT_SKIP_REUSE"
    fi
    (
        cd "$REUSE_DIR" || exit 2
        sed 's/\[manual\]/[pre-commit]/' .pre-commit-config.yaml > ../reuse-config && cp ../reuse-config .pre-commit-config.yaml || exit 2
        git commit -qam commit-stage && git checkout -qb stage-topic || exit 2
        printf '#!/usr/bin/env bash\nunused_var=1\n' > a-1.sh
        git add a-1.sh && git commit -qm finding && git checkout -q main && git merge -q --no-ff stage-topic || exit 2
    ) || exit 2
    OUT_STAGE_REUSE="$(cd "$REUSE_DIR" && HOME="$TMP_ROOT/reuse-home" PRE_COMMIT_HOME="$TMP_ROOT/reuse-pre-commit" SKIP='' SHELL_LINT_REUSE_SHELLCHECK=1 bash "$LINT" --changed HEAD^1..HEAD 2>&1)"; EC_STAGE_REUSE=$?
    if [ "$EC_STAGE_REUSE" -eq 1 ] && grepq "$OUT_STAGE_REUSE" -F 'SC2034'; then
        pass "CI reuse falls back for a hook that the sweep on GitHub does not run"
    else
        fail "CI reuse trusted a hook configured for another stage" "$OUT_STAGE_REUSE"
    fi
else
    printf '  SKIP: pre-commit classifier or ShellCheck not installed\n'
fi

_test_kill_after

printf '\nCase 23b: what the hook at a commit stopped before is stopped here\n'
BX="$TMP_ROOT/bash-ext"
mkdir -p "$BX"
(
    cd "$BX" || exit 2
    git init -q -b main && git config user.email t@t && git config user.name t && git commit -q --allow-empty -m base || exit 2
    printf '# shellcheck shell=bash\nset -e\n' > lib.bash
    git add lib.bash
) || exit 2
OUT_BX="$(cd "$BX" && SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" --staged 2>&1)"
assert_contains "a staged .bash file without a first line that names the shell is read" "lib.bash:" "$OUT_BX"
git -C "$BX" commit -qm lib || exit 2
OUT_BX="$(cd "$BX" && SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" --changed HEAD^1..HEAD 2>&1)"
assert_contains "a changed .bash file without a first line that names the shell is read" "lib.bash:" "$OUT_BX"
if grepq "$(cut -f2 "$SCRIPT_DIR/shell-lint-baseline.tsv")" -x shellcheck; then fail "the baseline allows a ShellCheck finding"; else pass "the baseline allows no ShellCheck finding"; fi

printf '\nCase 24: baseline growth needs a reason\n'

GR="$TMP_ROOT/growth"
mkdir -p "$GR/scripts/lint"
mkdir -p "$GR/scripts/lib"
cp "$SCRIPT_DIR/../lib/staged-index-files.py" "$GR/scripts/lib/"
cp "$LINT" "$SCRIPT_DIR/hook-parse-check.sh" "$SCRIPT_DIR/shell-lint-batch.awk" "$SCRIPT_DIR/shell-lint-batch.py" "$GR/scripts/lint/"
GRB=scripts/lint/shell-lint-baseline.tsv
(
    cd "$GR" || exit 1
    git init -q
    git config user.email t@t
    git config user.name t
    cat > a.sh <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
tmp=$(mktemp)
printf '%s\n' "$tmp"
EOF
    printf '#!/usr/bin/env bash\nset -uo pipefail\nprintf hi\n' > c.sh
    printf 'a.sh\tmktemp\t1\nc.sh\tprim-canon\t1\n' > "$GRB"
    git add -A
    git commit -q -m seed
) >/dev/null 2>&1
_gr_lint() { (cd "$GR" && bash scripts/lint/shell-lint.sh "$@" --baseline "$GRB" 2>&1); }

printf 'a.sh\tmktemp\t2\nc.sh\tprim-canon\t1\n' > "$GR/$GRB"
(cd "$GR" && git add "$GRB") >/dev/null 2>&1
OUT24A="$(_gr_lint --staged)"; EC24A=$?
if [ "$EC24A" -eq 1 ]; then pass "24a a raised count with no reason fails"; else fail "24a expected exit 1, got $EC24A" "$OUT24A"; fi
assert_contains "24a names the row and asks for a reason" "a.sh	mktemp" "$OUT24A"

printf 'a.sh\tmktemp\t2\tfixture needs a bare mktemp\nc.sh\tprim-canon\t1\n' > "$GR/$GRB"
(cd "$GR" && git add "$GRB") >/dev/null 2>&1
OUT24B="$(_gr_lint --staged)"; EC24B=$?
if [ "$EC24B" -eq 0 ]; then pass "24b a raised count with a reason passes"; else fail "24b expected exit 0, got $EC24B" "$OUT24B"; fi

printf 'a.sh\tmktemp\t1\nb.sh\tmktemp\t1\nc.sh\tprim-canon\t1\n' > "$GR/$GRB"
(cd "$GR" && git add "$GRB") >/dev/null 2>&1
OUT24C="$(_gr_lint --staged)"; EC24C=$?
if [ "$EC24C" -eq 1 ]; then pass "24c a new row with no reason fails"; else fail "24c expected exit 1, got $EC24C" "$OUT24C"; fi

printf 'a.sh\tmktemp\t1\nc.sh\tprim-canon\t3\n' > "$GR/$GRB"
(cd "$GR" && git add "$GRB") >/dev/null 2>&1
OUT24D="$(_gr_lint --staged)"; EC24D=$?
if [ "$EC24D" -eq 0 ]; then pass "24d prim-* growth without a reason does not fail"; else fail "24d expected exit 0, got $EC24D" "$OUT24D"; fi
assert_contains "24d prim-* growth warns" "warn" "$OUT24D"

printf 'a.sh\tmktemp\t1\n' > "$GR/$GRB"
(cd "$GR" && git add "$GRB") >/dev/null 2>&1
OUT24E="$(_gr_lint --staged)"; EC24E=$?
if [ "$EC24E" -eq 0 ]; then pass "24e a lowered count and a dropped row pass"; else fail "24e expected exit 0, got $EC24E" "$OUT24E"; fi

printf 'a.sh\tmktemp\t1\ta reason on an accepted finding\n' > "$GR/$GRB"
OUT24F="$(_gr_lint a.sh)"; EC24F=$?
if [ "$EC24F" -eq 0 ]; then pass "24f a row with a reason column still accepts its findings"; else fail "24f expected exit 0, got $EC24F" "$OUT24F"; fi

printf 'a.sh\tmktemp\t2\nc.sh\tprim-canon\t1\n' > "$GR/$GRB"
(cd "$GR" && git add -A && git commit -q -m raise) >/dev/null 2>&1
OUT24G="$(_gr_lint --changed HEAD~1..HEAD)"; EC24G=$?
if [ "$EC24G" -eq 1 ]; then pass "24g --changed range: a raised count with no reason fails"; else fail "24g expected exit 1, got $EC24G" "$OUT24G"; fi

(cd "$GR" && git reset -q --hard HEAD~1 && git mv a.sh moved.sh) >/dev/null 2>&1
printf 'moved.sh\tmktemp\t1\nc.sh\tprim-canon\t1\n' > "$GR/$GRB"
(cd "$GR" && git add -A) >/dev/null 2>&1
OUT24H="$(_gr_lint --staged)"; EC24H=$?
if [ "$EC24H" -eq 0 ]; then pass "24h a baseline row that follows a renamed file is not growth"; else fail "24h expected exit 0, got $EC24H" "$OUT24H"; fi

printf 'moved.sh\tmktemp\t2\nc.sh\tprim-canon\t1\n' > "$GR/$GRB"
(cd "$GR" && git add "$GRB") >/dev/null 2>&1
printf 'moved.sh\tmktemp\t2\ta reason added after staging\nc.sh\tprim-canon\t1\n' > "$GR/$GRB"
OUT24I="$(_gr_lint --staged)"; EC24I=$?
if [ "$EC24I" -eq 1 ]; then pass "24i --staged reads the indexed baseline: an unstaged reason does not approve a staged raise"; else fail "24i expected exit 1, got $EC24I" "$OUT24I"; fi

printf 'moved.sh\tmktemp\t1\nc.sh\tprim-canon\t1\n' > "$GR/$GRB"
cat >> "$GR/moved.sh" <<'EOF'
y=$(mktemp)
printf '%s\n' "$y"
EOF
(cd "$GR" && git add "$GRB" moved.sh) >/dev/null 2>&1
printf 'moved.sh\tmktemp\t2\ta reason added after staging\nc.sh\tprim-canon\t1\n' > "$GR/$GRB"
OUT24J="$(_gr_lint --staged)"; EC24J=$?
if [ "$EC24J" -eq 1 ]; then pass "24j --staged filters findings against the indexed baseline, not an unstaged allowance"; else fail "24j expected exit 1, got $EC24J" "$OUT24J"; fi

GR3="$TMP_ROOT/untracked"
mkdir -p "$GR3/scripts/lint"
mkdir -p "$GR3/scripts/lib"
cp "$SCRIPT_DIR/../lib/staged-index-files.py" "$GR3/scripts/lib/"
cp "$LINT" "$SCRIPT_DIR/hook-parse-check.sh" "$SCRIPT_DIR/shell-lint-batch.awk" "$SCRIPT_DIR/shell-lint-batch.py" "$GR3/scripts/lint/"
(
    cd "$GR3" || exit 1
    git init -q
    git config user.email t@t
    git config user.name t
    printf 'seed\n' > seed.txt
    git add seed.txt
    git commit -q -m seed
    cat > a.sh <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
tmp=$(mktemp)
printf '%s\n' "$tmp"
EOF
    git add a.sh
) >/dev/null 2>&1
printf 'a.sh\tmktemp\t1\tuntracked allowance\n' > "$GR3/$GRB"
OUT24K="$(cd "$GR3" && bash scripts/lint/shell-lint.sh --staged --baseline "$GRB" 2>&1)"; EC24K=$?
if [ "$EC24K" -eq 1 ]; then pass "24k --staged ignores a baseline that is not in the index"; else fail "24k expected exit 1, got $EC24K" "$OUT24K"; fi

GR4="$TMP_ROOT/threedot"
mkdir -p "$GR4/scripts/lint"
mkdir -p "$GR4/scripts/lib"
cp "$SCRIPT_DIR/../lib/staged-index-files.py" "$GR4/scripts/lib/"
cp "$LINT" "$SCRIPT_DIR/hook-parse-check.sh" "$SCRIPT_DIR/shell-lint-batch.awk" "$SCRIPT_DIR/shell-lint-batch.py" "$GR4/scripts/lint/"
(
    cd "$GR4" || exit 1
    git init -q
    git config user.email t@t
    git config user.name t
    git checkout -q -b main
    cat > a.sh <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
tmp=$(mktemp)
printf '%s\n' "$tmp"
EOF
    printf 'a.sh\tmktemp\t1\n' > "$GRB"
    git add -A
    git commit -q -m seed
    git checkout -q -b side
    printf 'a.sh\tmktemp\t2\n' > "$GRB"
    git commit -q -am side-raise
    git checkout -q main
    printf 'a.sh\tmktemp\t2\ta reason landed on main\n' > "$GRB"
    git commit -q -am main-raise
    git checkout -q side
) >/dev/null 2>&1
OUT24L="$(cd "$GR4" && bash scripts/lint/shell-lint.sh --changed main...side --baseline "$GRB" 2>&1)"; EC24L=$?
if [ "$EC24L" -eq 1 ]; then pass "24l --changed A...B compares against the merge base, not A"; else fail "24l expected exit 1, got $EC24L" "$OUT24L"; fi

GR5="$TMP_ROOT/reuse"
mkdir -p "$GR5/scripts/lint"
mkdir -p "$GR5/scripts/lib"
cp "$SCRIPT_DIR/../lib/staged-index-files.py" "$GR5/scripts/lib/"
cp "$LINT" "$SCRIPT_DIR/hook-parse-check.sh" "$SCRIPT_DIR/shell-lint-batch.awk" "$SCRIPT_DIR/shell-lint-batch.py" "$GR5/scripts/lint/"
(
    cd "$GR5" || exit 1
    git init -q
    git config user.email t@t
    git config user.name t
    printf '#!/usr/bin/env bash\nset -uo pipefail\nprintf hi\n' > a.sh
    printf 'a.sh\tmktemp\t3\tthe first reason\n' > "$GRB"
    git add -A
    git commit -q -m seed
) >/dev/null 2>&1
printf 'a.sh\tmktemp\t20\tthe first reason\n' > "$GR5/$GRB"
(cd "$GR5" && git add "$GRB") >/dev/null 2>&1
OUT24M="$(cd "$GR5" && bash scripts/lint/shell-lint.sh --staged --baseline "$GRB" 2>&1)"; EC24M=$?
if [ "$EC24M" -eq 1 ]; then pass "24m a raised count that reuses the base row's reason fails"; else fail "24m expected exit 1, got $EC24M" "$OUT24M"; fi

printf 'a.sh\tmktemp\t20\ta new reason for this raise\n' > "$GR5/$GRB"
(cd "$GR5" && git add "$GRB") >/dev/null 2>&1
OUT24N="$(cd "$GR5" && bash scripts/lint/shell-lint.sh --staged --baseline "$GRB" 2>&1)"; EC24N=$?
if [ "$EC24N" -eq 0 ]; then pass "24n a raised count with a changed reason passes"; else fail "24n expected exit 0, got $EC24N" "$OUT24N"; fi

cp "$SCRIPT_DIR/../lib/staged-net-diff.sh" "$GR5/scripts/lib/" || exit 1
(
    cd "$GR5" || exit 1
    git commit -qm commit-n || exit 1
    awk 'BEGIN { for (i = 1; i <= 1600; i++) printf "scripts/p1-%04d.sh\tshellcheck\t1\treason-%04d\n", i, i }' > "$GRB"
    git commit -qam head-big || exit 1
    git checkout -qb oct1 HEAD~1 || exit 1
    awk 'BEGIN { for (i = 1; i <= 1600; i++) printf "scripts/p2-%04d.sh\tshellcheck\t1\treason-%04d\n", i, i }' > "$GRB"
    git commit -qam oct1-big || exit 1
    git checkout -qb oct2 HEAD~1 || exit 1
    awk 'BEGIN { for (i = 1; i <= 1600; i++) printf "scripts/p3-%04d.sh\tshellcheck\t1\treason-%04d\n", i, i }' > "$GRB"
    git commit -qam oct2-big || exit 1
    git checkout -q -B main oct1~1 || exit 1
    awk 'BEGIN { for (i = 1; i <= 1600; i++) printf "scripts/p0-%04d.sh\tshellcheck\t1\treason-%04d\n", i, i }' > "$GRB"
    git commit -qam main-big || exit 1
    git merge -q --no-commit -s ours oct1 oct2 || exit 1
    printf 'scripts/extra.sh\tshellcheck\t1\toctopus-merge-reason\n' >> "$GRB"
    git add "$GRB" || exit 1
) >/dev/null 2>&1 || exit 1
OUT24O="$(cd "$GR5" && SHELL_LINT_SKIP_SHELLCHECK=1 bash scripts/lint/shell-lint.sh --staged --baseline "$GRB" 2>&1)"; EC24O=$?
if [ "$EC24O" -eq 0 ]; then pass "24o octopus merge baseline (>128 KiB across parents) passes without env overflow"; else fail "24o expected exit 0, got $EC24O" "$OUT24O"; fi

SNAP_OUT="$TMP_ROOT/snap-shell-only"
mkdir -p "$SNAP_OUT"
(
    cd "$GR5" || exit 1
    printf '\000\001\002binary-payload\n' > asset.bin
    printf '#!/usr/bin/env bash\nprintf ok\n' > extless-tool
    git add asset.bin extless-tool a.sh || exit 1
    printf 'asset.bin\0extless-tool\0a.sh\0' | python3 scripts/lib/staged-index-files.py --shell-only "$SNAP_OUT"
) || exit 1
if [ ! -e "$SNAP_OUT/asset.bin" ] && [ -f "$SNAP_OUT/extless-tool" ] && [ -f "$SNAP_OUT/a.sh" ]; then
    pass "24p --shell-only skips non-shell blobs while keeping .sh and shebang scripts"
else
    fail "24p --shell-only failed to filter non-shell blobs or dropped shell scripts"
fi

lint25() { (cd "$REPO_ROOT" && PATH="${PIN_BIN:+$PIN_BIN:}$PATH" bash scripts/lint/shell-lint.sh "$@" 2>&1); }
if [ -n "$PIN_BIN" ] || [ "$HAVE_SHELLCHECK" -eq 1 ]; then
    printf '#!/bin/sh\nunused=value\n' > "$TMP_ROOT/planted25.sh"
    OUT25="$(lint25 "$TMP_ROOT/planted25.sh")"; EC25=$?
    if [ "$EC25" -eq 1 ]; then pass "25 a planted shellcheck fault is still refused"; else fail "25 planted fault: expected exit 1, got $EC25" "$OUT25"; fi
    assert_contains "25 the planted fault is SC2034" "SC2034" "$OUT25"
fi

for _pc in scripts/codex/bump-codex-sessionend-timeout.sh \
    scripts/eval/lane-quality/run.sh \
    scripts/telegram/auto-action.sh; do
    if grepq "$(cat "$REPO_ROOT/scripts/lint/shell-lint-baseline.tsv")" -F "$_pc	prim-canon	"; then
        fail "25 $_pc still has a prim-canon baseline row"
    else
        pass "25 $_pc has no prim-canon baseline row"
    fi
    OUT25="$(lint25 --baseline scripts/lint/shell-lint-baseline.tsv "$_pc")"; EC25=$?
    if [ "$EC25" -eq 0 ]; then pass "25 $_pc lints clean against the baseline"; else fail "25 $_pc expected lint exit 0, got $EC25" "$OUT25"; fi
done

awk_bracket_slash() {
    perl -ne '
        BEGIN { $ok = qr{\A(?:\\.|\[\^?\]?(?:\\.|\[[:.=]\w+[:.=]\]|[^\]\\])*+\]|[^\\\[])*\z} }
        unless (/^\s*#/) {
            $lead = $in || $ARGV =~ /\.awk$/ || /\bawk\b/ ? qr{(?:^|[\x27{}(;!~,]|&&|\|\|)\s*} : qr{(?:^\s*(?=/.*/\s*\{)|!?~\s+|(?<=[\w\])])!?~|!~|\bg?sub\(\s*|\bmatch\([^()/]*,\s*|\bsplit\([^()/]*,[^()/]*,\s*)};
            while (/$lead(?=\/)/g) {
                if (substr($_, pos) =~ m{\A/((?:\\.|[^\\/])*)/}) {
                    $body = $1;
                    if ($body !~ $ok) { print "$ARGV:$.: $_"; last }
                }
            }
            ($q = $_) =~ s/\x27\\\x27\x27//g;
            $in ^= ($q =~ tr/\x27//) % 2 if $in || /\bawk\b/;
        }
        if (eof) { close ARGV; $in = 0 }
    ' "$@"
}
cat > "$TMP_ROOT/bad.awk" <<'AWK'
$1 ~ /(^|\/)test-[^/]+$/ { print }
/a[/]b/ { print }
{ sub(/[^/]*$/, "") }
{ if (/a[/]b/) n++ }
/a[/]b/
/[[:alpha:]/]/
AWK
cat > "$TMP_ROOT/bad.sh" <<'SH'
awk -F: '
    /a[/]b/
' file
python3 - <<'PY'
/a[/]b/ { print }
PY
SH
cat > "$TMP_ROOT/good.awk" <<'AWK'
$1 ~ /(^|\/)test-[^\/]+$/ { print }
{ match($0, "[^/]*$") }
/[[:alpha:]\/]/
{ if (a / b > c[1] / 2) n++ }
{ match($0, "(^|/)[^/]+$") }
AWK
cat > "$TMP_ROOT/good.sh" <<'SH'
awk -F: '{ print }' file
case "$p" in /*|*[/\\]*) ;; esac
SH
N26="$(awk_bracket_slash "$TMP_ROOT/bad.awk" "$TMP_ROOT/bad.sh" | wc -l)"
if [ "$N26" -eq 8 ]; then pass "26 the bracket-slash scan flags all eight bad literals"; else fail "26 expected 8 hits, got $N26"; fi
OUT26="$(awk_bracket_slash "$TMP_ROOT/good.awk" "$TMP_ROOT/good.sh")"; EC26=$?
if [ "$EC26" -eq 0 ] && [ -z "$OUT26" ]; then pass "26 the bracket-slash scan passes the portable forms"; else fail "26 false positive, rc=$EC26" "$OUT26"; fi
OUT26="$(cd "$REPO_ROOT" && git ls-files -z '*.awk' '*.sh' '*.bash' ':!scripts/lint/test-shell-lint.sh' ':!scripts/ci/run-unchecked-mktemp-under-bwk.sh' | xargs -0 bash -c "$(declare -f awk_bracket_slash)"'; awk_bracket_slash "$@"' _)"; EC26=$?
if [ "$EC26" -eq 0 ] && [ -z "$OUT26" ]; then pass "26 no awk regex literal ends early at a / inside a bracket (BSD awk: write [^\\/])"; else fail "26 BSD awk rejects an unescaped / in a bracket (write [^\\/]), rc=$EC26" "$OUT26"; fi

printf '\nCase 27: copied-program detection\n'
mkdir -p "$TMP_ROOT/c27"
cat > "$TMP_ROOT/c27/test-copy.sh" <<'SH'
cp "$(command -v bash)" "$d/claude"
cp -p /bin/sh "$d/hook"
cp "$BASH" "$d/agy"
cp -- /bin/sh "$d/dash"
SH
cat > "$TMP_ROOT/c27/test-link.sh" <<'SH'
ln -s "$(command -v bash)" "$d/claude"
cp "$d/stub" "$d/codex"
cp "$d/bin/claude" "$d/claude.ok"
SH
cp "$TMP_ROOT/c27/test-copy.sh" "$TMP_ROOT/c27/tool.sh"
OUT27="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" "$TMP_ROOT/c27/test-copy.sh" 2>&1)"; EC27=$?
if [ "$EC27" -eq 1 ]; then pass "27a a test file that copies a system program fails"; else fail "27a expected rc 1, got $EC27" "$OUT27"; fi
assert_contains "27b [copied-program] cites the command -v copy" "[copied-program] line 1" "$OUT27"
assert_contains "27c [copied-program] cites the /bin copy" "[copied-program] line 2" "$OUT27"
assert_contains "27d [copied-program] cites the \$BASH copy" "[copied-program] line 3" "$OUT27"
assert_contains "27e [copied-program] cites the copy behind --" "[copied-program] line 4" "$OUT27"
OUT27="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" "$TMP_ROOT/c27/test-link.sh" 2>&1)"; EC27=$?
if [ "$EC27" -eq 0 ]; then pass "27f a link and a copy of the test's own stub pass"; else fail "27f expected rc 0, got $EC27" "$OUT27"; fi
assert_not_contains "27g a link and a copy of the test's own stub are clean" "[copied-program]" "$OUT27"
OUT27="$(SHELL_LINT_SKIP_SHELLCHECK=1 bash "$LINT" "$TMP_ROOT/c27/tool.sh" 2>&1)"; EC27=$?
if [ "$EC27" -eq 0 ]; then pass "27h a script that is not a test file passes"; else fail "27h expected rc 0, got $EC27" "$OUT27"; fi
assert_not_contains "27i a script that is not a test file is not held to the rule" "[copied-program]" "$OUT27"

printf '\n====================================\n'
printf 'test summary: %d passed, %d failed\n' "$PASS" "$FAIL"
printf '====================================\n'
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
