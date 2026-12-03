#!/usr/bin/env bash
# test-shell-lint.sh — Tests for scripts/lint/shell-lint.sh.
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

# grepq <text> [grep-args...] — a `grep -q` test against <text> with NO
# pipeline. printf/echo-into-`grep -q` is a trap under this file's
# `set -o pipefail`: grep -q exits the instant it matches, the producer
# then takes SIGPIPE writing the remainder, and pipefail reports the
# PIPELINE as failed — so a SUCCESSFUL match returns non-zero whenever
# the match lands early in a large input. A here-string is not a pipeline,
# so the status is grep's own verdict alone.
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

# --staged/--changed refuse to run without a shellcheck, so on a host with none (the macOS
# cadence) a no-op stub keeps the non-shellcheck cases running. HAVE_SHELLCHECK stays 0, so
# every assertion that needs a real finding is still skipped; 22e builds its own PATH without one.
if [ "$HAVE_SHELLCHECK" -eq 0 ]; then
    STUB_SC_BIN="$TMP_ROOT/stub-shellcheck-bin"
    mkdir -p "$STUB_SC_BIN"
    printf '#!/bin/sh\nexit 0\n' > "$STUB_SC_BIN/shellcheck"
    chmod +x "$STUB_SC_BIN/shellcheck"
    PATH="$STUB_SC_BIN:$PATH"
fi

# Probe filtering and exemptions must leave real calls visible, not message text.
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
PRIMEOF
    out="$(bash "$LINT" "$fixture" 2>&1)"
    for line in 4 9 11 13 14 18 25 30; do
        assert_contains "probe filter keeps raw flock on line $line" "[prim-lock] line $line:" "$out"
    done
    for line in 5 19 22 29; do
        assert_contains "probe filter keeps realpath on line $line" "[prim-canon] line $line:" "$out"
    done
    for line in 3 6 7 15 17 20 23 24 26 28; do
        assert_not_contains "probe filter ignores probes, messages and reasoned exemptions on line $line" "[prim-lock] line $line:" "$out"
    done
    for line in 8 21 23 24 25 27; do
        assert_not_contains "probe filter ignores realpath probes and messages on line $line" "[prim-canon] line $line:" "$out"
    done
}

# [kill-after]: a soft kill, a fixed sleep, then KILL. 23a is kill_tree from
# scripts/api-lane/bulk-call.sh at 30b42d7e verbatim (the 10-23 main red);
# 23b is the bounded kill -0 poll that replaced it.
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

# ---------------------------------------------------------------------------
# Case 1: success criterion — unused var + set -e leak, both caught
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# Case 2: clean file → exit 0
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# Case 3: statusline path is excluded (mirror the real gate)
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# Case 4: --staged mode lints staged shell in a git repo
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# Case 5: --help
# ---------------------------------------------------------------------------
printf '\nCase 5: --help\n'

HELP="$(bash "$LINT" --help 2>&1)"; HEC=$?
if [ "$HEC" -eq 0 ]; then pass "--help exits 0"; else fail "--help expected 0, got $HEC"; fi
assert_contains "--help mentions --staged" "--staged" "$HELP"

# ---------------------------------------------------------------------------
# Case 6: errexit variants — flagged vs not
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# Case 7: `set -e` inside a heredoc body is NOT flagged (prologue-only scan)
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# Case 8: --staged works from a subdirectory (repo-root path resolution)
# ---------------------------------------------------------------------------
printf '\nCase 8: --staged from a subdirectory\n'

mkdir -p "$REPO/sub/deeper"
OUT8="$(cd "$REPO/sub/deeper" && bash "$LINT" --staged 2>&1)"; EC8=$?
if [ "$EC8" -eq 1 ]; then pass "--staged from subdir still finds the staged issue"; else fail "expected exit 1 from subdir, got $EC8" "$OUT8"; fi
assert_contains "--staged from subdir reports the staged file" "staged.sh" "$OUT8"

# ---------------------------------------------------------------------------
# Case 9: explicit missing file is not a false clean (exit 2, not "clean")
# ---------------------------------------------------------------------------
printf '\nCase 9: all-missing explicit input is not a false clean\n'

OUT9="$(bash "$LINT" "$TMP_ROOT/does-not-exist.sh" 2>&1)"; EC9=$?
if [ "$EC9" -eq 2 ]; then pass "all-missing explicit input exits 2"; else fail "expected exit 2, got $EC9" "$OUT9"; fi
assert_not_contains "missing-file run does not report clean" "clean (" "$OUT9"

# ---------------------------------------------------------------------------
# Case 10: set -Ee (errtrace+errexit bundle) is flagged (case-insensitive prefix)
# ---------------------------------------------------------------------------
printf '\nCase 10: set -Ee flagged\n'

EE2="$TMP_ROOT/ee2.sh"
printf '#!/usr/bin/env bash\nset -Ee\necho hi\n' > "$EE2"
OUT10="$(bash "$LINT" "$EE2" 2>&1)"; EC10=$?
if [ "$EC10" -eq 1 ] && grepq "$OUT10" -F "[errexit]"; then
    pass "set -Ee flagged as errexit"
else
    fail "set -Ee should be flagged" "$OUT10"
fi

# ---------------------------------------------------------------------------
# Cases 11-17: CR-learnings advisory portability checks.
# ---------------------------------------------------------------------------

# Case 11: [regex-class] — \s/\d/\w in a grep -E pattern is flagged; a POSIX
# class ([[:space:]]) is not.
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

# Case 12: [mktemp] — no-template mktemp/-d is flagged; a templated form is not.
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

# Case 13: [bash32] — declare -A is flagged.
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

# Case 14: [echo-e] — echo -e is flagged.
printf '\nCase 14: echo-e detection\n'
EFLAG="$TMP_ROOT/eflag.sh"
cat > "$EFLAG" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
echo -e "hi"
EOF
OUT14="$(bash "$LINT" "$EFLAG" 2>&1)"
if grepq "$OUT14" -F '[echo-e]'; then pass "echo-e flags echo -e"; else fail "echo-e should flag echo -e" "$OUT14"; fi

# Case 15: [gnu-flag] — grep -P flagged; GNU||BSD portable idiom not; gnu-ok
# marker (preceding line) exempts.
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

# Case 15p: [prim-*] — ad-hoc tmpdir / lock / atomic-write / canonical-path forms
# are flagged, the scripts/lib/prim.sh calls are not, `# prim-ok:` exempts, and
# the baseline accepts existing findings but refuses a new one.
printf '\nCase 15p: prim-* detection, lib calls clean, prim-ok exemption, baseline\n'
PRIM_BAD="$TMP_ROOT/prim_bad.sh"
cat > "$PRIM_BAD" <<'PRIMEOF'
#!/usr/bin/env bash
set -uo pipefail
t=$(mktemp -d "${TMPDIR:-/tmp}/x.XXXXXX")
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
d=$(mktemp -d "${TMPDIR:-/tmp}/y.XXXXXX")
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
d2=$(mktemp -d "${TMPDIR:-/tmp}/z.XXXXXX")
PRIMEOF
OUT15U="$(bash "$LINT" --baseline "$PRIM_BASE" "$PRIM_BAD" 2>&1)"
if grepq "$OUT15U" -F '[prim-tmpdir]'; then pass "15p one new ad-hoc tmpdir over the baseline is refused"; else fail "15p a new finding over the baseline must be refused" "$OUT15U"; fi
# One ad-hoc form per fixture: a detected neighbour (flock beside mkdir, realpath
# beside readlink -f) cannot mask a broken pattern for the form under test.
# shellcheck disable=SC2016  # the forms are fixture text, not expansions
for _f in \
    'prim-tmpdir|t=$(mktemp -d "${TMPDIR:-/tmp}/x.XXXXXX")' \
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
# A probe line is not a use of the tool, but a call sharing the line with the probe is.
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

# Case 18: shell-lint reports no findings against its own test file
# — this suite's fixtures/assertions embed the same
# patterns/tags/hints as DATA (e.g. Case 12's `mktemp -d`, Case 16's grep
# alternation naming every advisory tag), so shell-lint exempts
# scripts/lint/test-shell-lint.sh from advisory checks alongside its own
# source. Guard that exemption directly against the real file on disk.
# ---------------------------------------------------------------------------
printf '\nCase 18: shell-lint has no findings on its own test file\n'
SELF="$SCRIPT_DIR/test-shell-lint.sh"
OUT18="$(bash "$LINT" "$SELF" 2>&1)"; EC18=$?
if [ "$EC18" -eq 0 ]; then pass "shell-lint exits 0 on test-shell-lint.sh"; else fail "expected exit 0, got $EC18" "$OUT18"; fi
if grepq "$OUT18" -E '\[(regex-class|mktemp|bash32|gnu-flag|echo-e)\]'; then
    fail "shell-lint should not report advisory findings on its own test file" "$OUT18"
else
    pass "no advisory findings on test-shell-lint.sh"
fi

# ---------------------------------------------------------------------------
# Case 19: [parse] + [quote-break] — an apostrophe in prose inside
# a single-quoted awk program ends the shell string early. The motivating
# incident broke a live hook in the WORKTREE (it then denied every command
# fleet-wide) and never reached a commit, so no commit-time gate ever saw it;
# only the worker's probe harness NEGATIVE controls went red. Both broken fixtures
# below are BUILT with printf from a $Q apostrophe rather than written
# literally, so this suite's own source stays parseable and Case 18's
# self-check stays clean.
# ---------------------------------------------------------------------------
printf '\nCase 19: apostrophe inside a single-quoted awk program\n'

Q="$(printf '\047')"

# 19a POSITIVE CONTROL — the incident shape: the stray apostrophe leaves the
# file unparseable, so [parse] fires and [quote-break] names the line.
BROKEN19="$TMP_ROOT/broken-awk.sh"
# SC2016: these printf format strings carry LITERAL $1/$cmd on purpose —
# they are the fixture source being written to disk, not expansions here.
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

# 19b THE SHAPE `bash -n` CANNOT SEE — two prose apostrophes re-balance the
# file, so it parses cleanly while awk receives a TRUNCATED program. This is
# exactly what [quote-break] buys over [parse] (and over shellcheck on a host
# that does not have it installed).
TRUNC19="$TMP_ROOT/truncated-awk.sh"
# SC2016: these printf format strings carry LITERAL $1/$cmd on purpose —
# they are the fixture source being written to disk, not expansions here.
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

# 19c NEGATIVE CONTROL — the same script with no stray apostrophe. A lint that
# cannot be shown to ACCEPT is as useless as one that cannot be shown to reject.
CLEAN19="$TMP_ROOT/clean-awk.sh"
# SC2016: these printf format strings carry LITERAL $1/$cmd on purpose —
# they are the fixture source being written to disk, not expansions here.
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

# 19d the checks must stay silent across the REAL hook corpus — a lint that
# fires on healthy production files is unshippable, and scripts/hooks/ is the
# deny-level surface this ticket names. Assert it directly, not by sampling.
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

# 19e — the false-NEGATIVE regression: a
# completely ordinary `awk -v` invocation. The old opener only traversed
# `-flag` tokens between the command and the program, so the `n=1` ASSIGNMENT
# broke the chain and the whole line was skipped — a miss on an entirely
# healthy shape. Two prose apostrophes re-balance the file (bash -n is blind,
# same construction as 19b) so this proves the detector, not bash -n.
FN19E="$TMP_ROOT/awk-v-flag.sh"
# SC2016: these printf format strings carry LITERAL $1/$cmd on purpose —
# they are the fixture source being written to disk, not expansions here.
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

# 19f — the false-POSITIVE regression: a
# shell comment that merely MENTIONS an awk program with an apostrophe is
# inert prose, not a program opener, and must not fire. The scanner only
# skips a `#`-led line when it is not already mid-program (19a/19b's own
# incident shape puts the stray apostrophe in a comment INSIDE the program,
# where that skip must NOT apply — this case is the other side of that line).
FP19F="$TMP_ROOT/comment-mention.sh"
# SC2016: these printf format strings carry LITERAL $1/$cmd on purpose —
# they are the fixture source being written to disk, not expansions here.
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

# 19g — the LINE-CONTINUATION false-
# NEGATIVE regression: the command ends its physical line with a `\`, and the
# quoted program opens on the NEXT one. The walk used to give up the instant
# it ran off the end of the first physical line without finding the opener.
# Octal escapes (\134=backslash \012=LF) build the REAL continuation bytes —
# a textual `\` + `\n` in a printf format string does not reliably survive
# this shell's own quoting layers (verified empirically: it can silently
# collapse to the literal two characters backslash-n). Two prose apostrophes
# re-balance the file (bash -n is blind, same construction as 19b/19e).
CONT19G="$TMP_ROOT/awk-continuation.sh"
# SC2016: these printf format strings carry LITERAL $1/$cmd on purpose —
# they are the fixture source being written to disk, not expansions here.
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

# 19h — a non-shell file handed DIRECTLY
# to hook-parse-check.sh (not through shell-lint.sh's own _is_shell_file gate)
# must be skipped outright: no output, exit 0. Both current callers already
# gate by file type, but the checker is a standalone tool with two consumers
# already — a THIRD caller must not get a bogus `bash -n` [parse] finding
# back for handing it a script in another language.
PS19H="$TMP_ROOT/example.ps1"
# SC2016: this printf format string carries LITERAL PowerShell $x on purpose —
# it is fixture source being written to disk, not an expansion here.
# shellcheck disable=SC2016
{
    printf 'param($x)\n'
    printf 'if ($x -eq 1) {\n'
    printf '    Write-Host "hi"\n'
    printf '}\n'
} > "$PS19H"

OUT19H="$(bash "$CHECKER19" "$PS19H" 2>&1)"; EC19H=$?
if [ "$EC19H" -eq 0 ]; then pass "19h .ps1 direct call exits 0"; else fail "19h expected exit 0, got $EC19H" "$OUT19H"; fi
if [ -z "$OUT19H" ]; then pass "19h .ps1 direct call prints nothing"; else fail "19h expected no output" "$OUT19H"; fi

# 19i — FALSE POSITIVE regression:
# `sed 's/x/y/'file` is ordinary, correct shell — the single-quoted program
# is complete and `file` is concatenated onto the same shell word as the
# operand. The old next-char test alone (closing quote immediately followed
# by a word character) cannot tell this apart from a genuine truncation and
# fired anyway. It must PARSE (it is valid shell, not a broken hook) and
# [quote-break] must stay silent.
FALSEPOS19I="$TMP_ROOT/concat-sed.sh"
# SC2016: this printf format string carries a LITERAL sed program on purpose —
# it is fixture source being written to disk, not an expansion here.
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

# 19j — NEGATIVE CONTROL for the false-
# NEGATIVE regression below: the SAME truncated awk program, but FIRST on its
# physical line (same shape as 19b/19e/19g). This must already fire —
# without this control, 19k passing would not prove anything: a test that
# stopped exercising the scanner at all would still pass.
TRUNCFIRST19J="$TMP_ROOT/truncated-first.sh"
# SC2016: this printf format string carries a LITERAL awk program on purpose —
# it is fixture source being written to disk, not an expansion here.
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

# 19k — the FALSE NEGATIVE itself: the
# identical truncated awk program from 19j, now preceded on the SAME physical
# line by a complete, unrelated `sed '...' foo;` invocation. The old rule
# found the closing quote of the awk program's opener, set inprog = 0, and
# fell off the end of the rule — the remainder of the line was never
# re-scanned, so this truncated program (the exact shape [quote-break] exists
# to catch) went unflagged.
MISSED19K="$TMP_ROOT/sed-then-truncated-awk.sh"
# SC2016: this printf format string carries a LITERAL sed+awk program on
# purpose — it is fixture source being written to disk, not an expansion here.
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

# 19l — a single-line
# truncation whose trailing prose is more than one word, but carries NO
# further apostrophe anywhere else on that physical line. A discriminator
# keyed only on "does another apostrophe reopen later on the line" (an
# earlier draft of the #2018 fix) misses this: nothing reopens, so it read
# as ordinary concatenation. The file globally re-balances via a SEPARATE,
# unrelated quoted string on the NEXT line (an ordinary `echo 'ok'`) — the
# same "bash -n is blind" shape as 19b, just spread across two lines instead
# of re-balancing within one.
TRUNCWORDS19L="$TMP_ROOT/truncated-multiword.sh"
# SC2016: this printf format string carries a LITERAL awk program on purpose —
# it is fixture source being written to disk, not an expansion here.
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

# 19m — the MULTI-LINE
# mirror of #2018: a program opened on an earlier line and closed on ITS OWN
# line as `'file` (the closing quote immediately followed by a concatenated
# bareword, nothing else on that line) is ordinary shell concatenation
# spanning multiple lines, not a truncation — it must not fire.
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

# 19n — the word-count
# discriminator (19i) fixed a BARE concatenated operand (`sed '...'file`
# alone on the line) but a later variant regressed the moment ordinary shell
# syntax followed the operand: redirection or a semicolon-chained command
# both count as "more than one word remains" under a pure word-count test,
# so `sed '...'file > out` / `sed '...'file; echo done` were flagged even
# though both are entirely valid, complete shell. Peeling off just the
# concatenated operand and checking whether a shell metacharacter follows
# (rather than counting words over the whole remainder) fixes this without
# reopening #2018 (19i stays green).
FALSEPOS19N_REDIR="$TMP_ROOT/concat-sed-redir.sh"
# SC2016: literal sed program on purpose (fixture source to disk).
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
# SC2016: literal sed program on purpose (fixture source to disk).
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

# 19o — the multi-word
# test (19l) catches a truncation whose trailing prose is SEVERAL words, but
# a truncation whose trailing fragment is exactly ONE word (e.g. a
# contraction split by the closing quote into two pieces, like the second
# half of a word ending in "-n't") is indistinguishable from a bare
# concatenated operand (19i/19m) by word count alone, and went unflagged.
# The fix: once a `#` comment marker has opened INSIDE the program on this
# physical line before the close, flag on ANY word character after the
# close, regardless of word count — the motivating incident (see this
# script's own header) is exactly a stray apostrophe inside an in-body
# comment. Re-balances via an unrelated quote on the NEXT line (bash -n
# blind, same shape as 19b/19l).
TRUNCONEWORD19O="$TMP_ROOT/truncated-oneword.sh"
# SC2016: literal awk program on purpose (fixture source to disk).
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

# 19p — the peel-one-
# operand-then-check-for-a-shell-metacharacter discriminator (19n) fixed
# redirection/chaining after a concatenated operand, but a SECOND,
# space-separated bareword operand (an entirely ordinary multi-file
# invocation) still isn't a shell metacharacter, so it was still flagged.
# There is no upper bound on how many further bareword arguments can
# legally follow a shell command, so no word-count-based test can be made
# reliable here -- this is the finding that forced the switch to the
# contraction-suffix discriminator, which does not look at word count at
# all.
FALSEPOS19P="$TMP_ROOT/concat-sed-twofiles.sh"
# SC2016: literal sed program on purpose (fixture source to disk).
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

# 19q — the comment-
# marker discriminator (19o) required a space or start-of-program before the
# `#`, so a comment with NO gap before it (program syntax ending directly
# against the `#`, e.g. a closing brace) was not recognized as a comment at
# all, and a single-trailing-word truncation past it went unflagged again.
# The contraction-suffix discriminator does not look for a `#` at all, so it
# is unaffected by whether or how a comment was introduced.
TRUNCNOGAP19Q="$TMP_ROOT/truncated-nogap-comment.sh"
# SC2016: literal awk program on purpose (fixture source to disk).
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

# 19r — the comment-
# marker discriminator (19o) treated ANY `#` preceded by whitespace as a
# comment opener, but a `#` can also be ordinary PROGRAM syntax (a sed
# pattern character, here literally " #" inside a regex) with no comment
# involved at all -- text alone cannot tell a real awk/sed/perl comment from
# `#` used as program content without actually parsing that language. The
# contraction-suffix discriminator sidesteps the question entirely: it never
# looks for a `#` anywhere, so this ordinary concatenation is not flagged.
FALSEPOS19R="$TMP_ROOT/concat-sed-hash-in-pattern.sh"
# SC2016: literal sed program on purpose (fixture source to disk).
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

# ---------------------------------------------------------------------------
# Case 20: [octal-arith] — a variable assigned from a leading-zero date field
# (date +%m/%d/%H/%M/%S/%j/%U/%V/%W, or cut of one) that later sits inside
# $(( )) / (( )) / let without 10# is octal in that context (08 and 09 error).
# Fixtures are written with quoted heredocs; Case 18 exempts this file.
# ---------------------------------------------------------------------------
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

# ---------------------------------------------------------------------------
# Case 21: the gate wiring — pre-commit entry, baseline, --changed, CI step
# ---------------------------------------------------------------------------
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
fi
HOOK_ENTRY="$(awk '/^ *- id: shell-lint$/{f=1;next} f&&/^ *- id:/{exit} f&&/^ *entry:/{sub(/^ *entry: */,"");print;exit}' "$REPO_ROOT/.pre-commit-config.yaml")"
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
    if (cd "$GATE" && git add .shellcheckrc && HOME="$TMP_ROOT/sc-empty-home" PATH="$TMP_ROOT/sc-thin-bin:$PATH" env -u SHELLCHECK_OPTS -u XDG_CONFIG_HOME -u APPDATA bash "$LINT" --staged) > "$TMP_ROOT/thin.out" 2>&1; then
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

# baseline: a count within its row passes; one more finding in the file fails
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

# --changed BASE..HEAD lints only files changed in the range
(cd "$GATE" && git add bad.sh good.sh && git commit -q -m add) >/dev/null 2>&1
printf '' > "$GATE/scripts/lint/shell-lint-baseline.tsv"
OUT21G="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --changed HEAD~1..HEAD --baseline scripts/lint/shell-lint-baseline.tsv 2>&1)"; EC21G=$?
if [ "$EC21G" -eq 1 ]; then pass "21g --changed fails on a violating file in the range"; else fail "21g expected exit 1, got $EC21G" "$OUT21G"; fi
assert_contains "21g names the violating file" "bad.sh" "$OUT21G"
assert_not_contains "21g does not lint a file outside the range" "shell-lint.sh:" "$OUT21G"
OUT21H="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --changed no-such-ref..HEAD 2>&1)"; EC21H=$?
if [ "$EC21H" -eq 2 ]; then pass "21h --changed with an unresolvable range exits 2 (fail closed)"; else fail "21h expected exit 2, got $EC21H" "$OUT21H"; fi

# --write-baseline round trip
OUT21I="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --baseline scripts/lint/shell-lint-baseline.tsv --write-baseline bad.sh 2>&1)"; EC21I=$?
if [ "$EC21I" -eq 0 ] && grepq "$(cat "$GATE/scripts/lint/shell-lint-baseline.tsv")" -F "bad.sh	mktemp	2"; then
    pass "21i --write-baseline records the per-file tag count"
else
    fail "21i baseline not written as expected (rc $EC21I)" "$OUT21I"
fi

# the committed baseline accepts the real linter and CI runs the changed-files step
OUT21J="$(cd "$REPO_ROOT" && bash scripts/lint/shell-lint.sh --baseline scripts/lint/shell-lint-baseline.tsv scripts/lint/shell-lint.sh scripts/lint/test-shell-lint.sh 2>&1)"; EC21J=$?
if [ "$EC21J" -eq 0 ]; then pass "21j committed baseline: the lint's own files are clean"; else fail "21j expected exit 0, got $EC21J" "$OUT21J"; fi
if grepq "$(cat "$REPO_ROOT/.github/workflows/ci.yml")" -F "shell-lint.sh --changed"; then
    pass "21k ci.yml runs shell-lint over the PR's changed files"
else
    fail "21k ci.yml has no shell-lint --changed step"
fi
# the PR checkout is a merge ref: HEAD^1 is the current base tip, so only the PR's own files are linted
if grepq "$(cat "$REPO_ROOT/.github/workflows/ci.yml")" -F 'shell-lint.sh --changed "HEAD^1..HEAD"'; then
    pass "21t ci.yml lints HEAD^1..HEAD, not a stale base sha range"
else
    fail "21t ci.yml shell-lint step does not use the merge-ref range HEAD^1..HEAD"
fi

# a renamed file is linted at its new path (--changed and --staged)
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

# --write-baseline never launders a finding no baseline can accept, and fails loudly when it cannot write
OUT21N="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --baseline "$TMP_ROOT/wb.txt" --write-baseline parse.sh 2>&1)"; EC21N=$?
if [ "$EC21N" -eq 1 ]; then pass "21n --write-baseline still reports a [parse] finding"; else fail "21n expected exit 1, got $EC21N" "$OUT21N"; fi
assert_contains "21n reports [parse]" "[parse]" "$OUT21N"
OUT21O="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --baseline "$TMP_ROOT/no-such-dir/wb.txt" --write-baseline good.sh 2>&1)"; EC21O=$?
if [ "$EC21O" -eq 2 ]; then pass "21o --write-baseline to an unwritable path exits 2"; else fail "21o expected exit 2, got $EC21O" "$OUT21O"; fi

# a non-ASCII filename is linted (git quotes it under the default core.quotePath), and a ./ path matches its baseline row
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

# a filename holding a newline is refused (exit 2), never skipped as two paths that both miss the file test
(cd "$GATE" && cat > "$(printf 'nl\nname.sh')" <<'EOF'
y=$(mktemp)
EOF
git add -A -- ':(glob)nl*') >/dev/null 2>&1
OUT21R="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --staged --baseline scripts/lint/shell-lint-baseline.tsv 2>&1)"; EC21R=$?
if [ "$EC21R" -eq 2 ]; then pass "21r --staged refuses a filename with a newline"; else fail "21r expected exit 2, got $EC21R" "$OUT21R"; fi
assert_contains "21r says why" "newline" "$OUT21R"

# a control byte in a name does not split it either
(cd "$GATE" && git rm -q -f --cached -- ':(glob)nl*' && rm -f nl*
cat > "$(printf 'ctl\001x.sh')" <<'EOF'
y=$(mktemp)
EOF
git add -A -- ':(glob)ctl*') >/dev/null 2>&1
OUT21S="$(cd "$GATE" && bash scripts/lint/shell-lint.sh --staged --baseline scripts/lint/shell-lint-baseline.tsv 2>&1)"
assert_contains "21s --staged lints a name holding a control byte" "ctl" "$OUT21S"

# ---------------------------------------------------------------------------
# 22: CI and the local gate lint with the SAME shellcheck, and
# --staged/--changed fail closed when there is none.
# ---------------------------------------------------------------------------
printf '\nCase 22: pinned shellcheck + fail-closed without shellcheck\n'

REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CI_YML="$REPO_ROOT/.github/workflows/ci.yml"
PC_YAML="$REPO_ROOT/.pre-commit-config.yaml"

# 22a-c: the pinned and the older shellcheck disagree on `[ a ] && [ b ] || continue`
# (SC2015: the older one reports it, the pinned one does not). The fixture is the
# shape PR 3049 failed CI on in scripts/handover/chief-kit/tick.sh.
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
if command -v uv >/dev/null 2>&1 && [ -n "$PIN_REV" ] \
   && uv pip install -q --target "$TMP_ROOT/sc-old" shellcheck-py==0.9.0.6 >/dev/null 2>&1 \
   && uv pip install -q --target "$TMP_ROOT/sc-pin" "shellcheck-py==$PIN_REV" >/dev/null 2>&1; then
    OUT22B="$(PATH="$TMP_ROOT/sc-old/bin:$PATH" bash "$LINT" "$SC15" 2>&1)"; EC22B=$?
    if [ "$EC22B" -eq 1 ]; then pass "22b shellcheck 0.9 first on PATH: shell-lint exits 1"; else fail "22b expected exit 1, got $EC22B" "$OUT22B"; fi
    assert_contains "22b names SC2015" "SC2015" "$OUT22B"
    OUT22C="$(PATH="$TMP_ROOT/sc-pin/bin:$PATH" bash "$LINT" "$SC15" 2>&1)"; EC22C=$?
    if [ "$EC22C" -eq 0 ]; then pass "22c pinned shellcheck first on PATH: shell-lint exits 0"; else fail "22c expected exit 0, got $EC22C" "$OUT22C"; fi
else
    printf '  SKIP: uv or network unavailable — 22b/22c (0.9 vs pinned shellcheck) skipped\n'
fi

# 22d: the CI lint job installs that pinned rev (read from the pre-commit config,
# never hand-copied) BEFORE the shell-lint step.
LINT_JOB="$(awk '/^  lint:/ {f=1; print; next} f && /^  [a-z]/ {exit} f {print}' "$CI_YML")"
PIN_LN="$(grep -n 'requirements-shellcheck.txt' <<< "$LINT_JOB" | head -1 | cut -d: -f1)"
SL_LN="$(grep -n 'shell-lint.sh --changed' <<< "$LINT_JOB" | head -1 | cut -d: -f1)"
if [ -n "$PIN_LN" ] && [ -n "$SL_LN" ] && [ "$PIN_LN" -lt "$SL_LN" ]; then pass "22d lint job installs the pinned shellcheck before the shell-lint step"; else fail "22d pinned shellcheck install not before shell-lint step in ci.yml" "pin line=${PIN_LN:-none} shell-lint line=${SL_LN:-none}"; fi
assert_contains "22d rev is read from .pre-commit-config.yaml" "pre-commit-config.yaml" "$LINT_JOB"
assert_not_contains "22d no hand-copied rev in the lint job" "shellcheck-py==0." "$LINT_JOB"
assert_contains "22d prints the shellcheck version" "shellcheck --version" "$LINT_JOB"

# 22e-f: no shellcheck on PATH. A PATH of symlinks to every tool except shellcheck.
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

# 22h: the shell-lint step refuses a shellcheck that is not the pinned one. Run the step's own
# run: block with a fake shell-lint.sh and a stub shellcheck printing each version.
STEP22H="$TMP_ROOT/step22h.sh"
awk '/- name: shell-lint changed files/ {f=1; next} f && /run: \|/ {g=1; next} g && /^      - name:/ {exit} g {sub(/^          /, ""); print}' <<< "$LINT_JOB" > "$STEP22H"
STUB22H="$TMP_ROOT/stub22h"
mkdir -p "$STUB22H/scripts/lint" "$STUB22H/bin"
printf 'exit 0\n' > "$STUB22H/scripts/lint/shell-lint.sh"
for _v in 0.9.0 0.11.0; do
    printf '#!/bin/sh\nprintf "ShellCheck - shell script analysis tool\\nversion: %s\\nlicense: GNU GPL, version 3\\n"\n' "$_v" > "$STUB22H/bin/shellcheck"
    chmod +x "$STUB22H/bin/shellcheck"
    OUT22H="$(cd "$STUB22H" && PATH="$STUB22H/bin:$PATH" SHELLCHECK_PIN=0.11.0.1 bash "$STEP22H" 2>&1)"; EC22H=$?
    if [ "$_v" = 0.9.0 ]; then
        if [ "$EC22H" -ne 0 ]; then pass "22h step fails when shellcheck $_v is not the pinned 0.11.0.1"; else fail "22h step passed with the wrong shellcheck" "$OUT22H"; fi
    else
        if [ "$EC22H" -eq 0 ]; then pass "22h step passes when shellcheck $_v is the pinned 0.11.0.1"; else fail "22h step failed with the pinned shellcheck" "$OUT22H"; fi
    fi
done

_test_kill_after

# ---------------------------------------------------------------------------
# Case 24: the baseline cannot grow silently. A count above the base version's,
# or a new row, needs a 4th-column reason; prim-* growth only warns.
# ---------------------------------------------------------------------------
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

# 25. The migrated prim-canon callers carry no prim-canon baseline row and lint
# clean against the real baseline.
for _pc in scripts/codex/bump-codex-sessionend-timeout.sh \
    scripts/eval/lane-quality/pilot-4869/lq-allow-hook.sh \
    scripts/eval/lane-quality/pilot-4869/pilot.sh \
    scripts/eval/lane-quality/pilot-4869/sandbox.sh \
    scripts/eval/lane-quality/run.sh \
    scripts/telegram/auto-action.sh; do
    if grepq "$(cat "$REPO_ROOT/scripts/lint/shell-lint-baseline.tsv")" -F "$_pc	prim-canon	"; then
        fail "25 $_pc still has a prim-canon baseline row"
    else
        pass "25 $_pc has no prim-canon baseline row"
    fi
    OUT25="$(cd "$REPO_ROOT" && bash scripts/lint/shell-lint.sh --baseline scripts/lint/shell-lint-baseline.tsv "$_pc" 2>&1)"; EC25=$?
    if [ "$EC25" -eq 0 ]; then pass "25 $_pc lints clean against the baseline"; else fail "25 $_pc expected lint exit 0, got $EC25" "$OUT25"; fi
done

# ---------------------------------------------------------------------------
printf '\n====================================\n'
printf 'test summary: %d passed, %d failed\n' "$PASS" "$FAIL"
printf '====================================\n'
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
