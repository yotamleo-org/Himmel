#!/usr/bin/env bash
# Smoke test for scripts/lib/handover-path.sh.
set -uo pipefail

LIB="$(cd "$(dirname "$0")" && pwd)/handover-path.sh"
# shellcheck source=handover-path.sh
# shellcheck disable=SC1091
. "$LIB"
# shellcheck source=fixture-tempdir.sh
# shellcheck disable=SC1091
. "$(dirname "$LIB")/fixture-tempdir.sh"

assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "PASS $label"
    else
        echo "FAIL $label — expected '$expected', got '$actual'"
        FAILED=$((FAILED + 1))
    fi
}

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

FAILED=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
# shellcheck disable=SC1091
{ . "$(dirname "$0")/testlib-config-isolation.sh" && isolate_himmel_config "$TMP"; } || { echo "FAIL - config isolation unavailable" >&2; exit 1; }

# expected_inline_root <repo> -- <repo>/handovers spelled the way handover_root
# derives it (git toplevel), NOT the logical mktemp spelling: they differ on
# macOS (/var vs /private/var) and Git Bash (/tmp vs /c/Users/...).
expected_inline_root() {
    local top
    top=$(git -C "$1" rev-parse --show-toplevel) || return 1
    (cd "$top/handovers" && pwd)
}

# T1: HANDOVER_DIR unset → inline default under repo root (pure)
# PURE handover_root only resolves when the dir already exists, and himmel's
# own checkout has no tracked handovers/, so resolve inside a
# hermetic temp repo that has one.
unset HANDOVER_DIR
TMP_REPO_INLINE=$(fixture_mktemp_dir) || exit 1
git -C "$TMP_REPO_INLINE" init --quiet
mkdir "$TMP_REPO_INLINE/handovers"
expected=$(expected_inline_root "$TMP_REPO_INLINE")
got=$(cd "$TMP_REPO_INLINE" && handover_root)
if [ -z "$expected" ]; then
    echo "FAIL T1 fixture: expected inline root is empty (vacuous comparison)"
    FAILED=$((FAILED + 1))
fi
assert_eq "T1 mode A resolves to repo/handovers" "$expected" "$got"
assert_eq "T1 mode A reports A" "A" "$(handover_mode)"

# T1b: pure handover_root in Mode A with MISSING dir → rc=2.
# Use an isolated temp git repo with no handovers/ to exercise the pure
# fail-closed path without polluting himmel state.
TMP_REPO_PURE=$(fixture_mktemp_dir) || exit 1
git -C "$TMP_REPO_PURE" init --quiet
(
    cd "$TMP_REPO_PURE" || exit 1
    unset HANDOVER_DIR
    handover_root >/dev/null 2>&1
)
assert_rc "T1b pure handover_root rc=2 when inline missing" 2 "$?"
if [ -d "$TMP_REPO_PURE/handovers" ]; then
    echo "FAIL T1b pure resolver should NOT have mkdir'd"
    FAILED=$((FAILED + 1))
else
    echo "PASS T1b pure resolver did not mkdir"
fi
rm -rf "$TMP_REPO_PURE"

# T1c: handover_root_ensure in Mode A with missing dir → creates + rc=0.
TMP_REPO_ENSURE=$(fixture_mktemp_dir) || exit 1
git -C "$TMP_REPO_ENSURE" init --quiet
got_ensure=$(
    cd "$TMP_REPO_ENSURE" || exit 1
    unset HANDOVER_DIR
    handover_root_ensure 2>/dev/null
)
expected_ensure=$(expected_inline_root "$TMP_REPO_ENSURE" 2>/dev/null)
assert_eq "T1c ensure resolves to repo/handovers" "$expected_ensure" "$got_ensure"
if [ -d "$TMP_REPO_ENSURE/handovers" ]; then
    echo "PASS T1c ensure did mkdir"
else
    echo "FAIL T1c ensure should have mkdir'd"
    FAILED=$((FAILED + 1))
fi
rm -rf "$TMP_REPO_ENSURE"

# T2: HANDOVER_DIR set to existing dir → mode B
mkdir -p "$TMP/external"
HANDOVER_DIR="$TMP/external"
got=$(handover_root)
expected=$(cd "$TMP/external" && pwd)
assert_eq "T2 mode B resolves to HANDOVER_DIR" "$expected" "$got"
assert_eq "T2 mode B reports B" "B" "$(handover_mode)"

# T3: HANDOVER_DIR set to non-existent dir → fail-closed rc=2
HANDOVER_DIR="$TMP/does-not-exist"
( handover_root >/dev/null 2>&1 )
assert_rc "T3 missing HANDOVER_DIR fails closed" 2 "$?"

HANDOVER_DIR="$TMP/PLACEHOLDER-NOT-A-DIR"
got=$(handover_root 2>"$TMP/t3b-stderr")
assert_rc "T3b invalid HANDOVER_DIR fails closed" 2 "$?"
assert_eq "T3b invalid HANDOVER_DIR prints no stdout" "" "$got"
assert_eq "T3b diagnostic names the key without its value" \
    "handover-path: HANDOVER_DIR is set but is not a directory" "$(cat "$TMP/t3b-stderr")"

got=$(
    # shellcheck disable=SC1091
    . "${LIB%/*}/../../templates/luna-second-brain/scripts/lib/handover-path.sh" || exit 1
    handover_root 2>"$TMP/t3c-stderr"
)
assert_rc "T3c template invalid HANDOVER_DIR fails closed" 2 "$?"
assert_eq "T3c template invalid HANDOVER_DIR prints no stdout" "" "$got"
assert_eq "T3c template diagnostic names the key without its value" \
    "handover-path: HANDOVER_DIR is set but is not a directory" "$(cat "$TMP/t3c-stderr")"

# T4: HANDOVER_DIR set to a file (not dir) → fail-closed rc=2
touch "$TMP/not-a-dir"
HANDOVER_DIR="$TMP/not-a-dir"
( handover_root >/dev/null 2>&1 )
assert_rc "T4 HANDOVER_DIR is a file" 2 "$?"

# T5: HANDOVER_DIR empty string → treat as unset → inline default
unset HANDOVER_DIR
export HANDOVER_DIR=""
got=$(cd "$TMP_REPO_INLINE" && handover_root)
expected=$(expected_inline_root "$TMP_REPO_INLINE")
if [ -z "$expected" ]; then
    echo "FAIL T5 fixture: expected inline root is empty (vacuous comparison)"
    FAILED=$((FAILED + 1))
fi
assert_eq "T5 empty HANDOVER_DIR falls back to inline" "$expected" "$got"
rm -rf "$TMP_REPO_INLINE"

# T6: trailing slash on HANDOVER_DIR is normalised
HANDOVER_DIR="$TMP/external/"
got=$(handover_root)
expected=$(cd "$TMP/external" && pwd)
assert_eq "T6 trailing slash normalised" "$expected" "$got"

# T7: _hp_json_field / _hp_json_escape unit cases. Direct coverage of the flat-JSON parser/escaper shared by
# queue-lock.sh and arm-resume.sh (previously only exercised indirectly
# through their acquire/rewrite flows).

# T7a: a value ending in a backslash immediately before the field's closing
# quote (the parity boundary) -- the raw value's trailing backslash doubles
# under _hp_json_escape, so the closing quote must read as UNESCAPED (an
# EVEN trailing-backslash count) and correctly terminate the value there.
raw7a=$'abc\\'
_hp_json_escape "$raw7a"; esc7a="$_HP_ESC"
line7a="{\"key\":\"$esc7a\",\"next\":\"ok\"}"
_hp_json_field "$line7a" key
assert_eq "T7a trailing-backslash value extracts in full (escaped form)" "$esc7a" "$_HP_FIELD"
_hp_json_field "$line7a" next
assert_eq "T7a boundary correctly found -- next field still parses" "ok" "$_HP_FIELD"

# T7b: a raw value with a literal backslash immediately adjacent to a
# literal double-quote -- escaping produces an ODD trailing-backslash run
# before an ESCAPED quote (the quote is part of the value, not the
# terminator), so the scan must keep going past it instead of truncating.
raw7b='x\"y'
_hp_json_escape "$raw7b"; esc7b="$_HP_ESC"
line7b="{\"key\":\"$esc7b\"}"
_hp_json_field "$line7b" key
assert_eq "T7b backslash-adjacent-to-quote value round-trips" "$esc7b" "$_HP_FIELD"

# T7c: an empty value ("key":"") extracts as the empty string, not a miss,
# and the scan still finds the next field's boundary correctly.
line7c='{"key":"","next":"ok"}'
_hp_json_field "$line7c" key
assert_eq "T7c empty value extracts as empty string" "" "$_HP_FIELD"
_hp_json_field "$line7c" next
assert_eq "T7c boundary correctly found after an empty value" "ok" "$_HP_FIELD"

# T7d: a key entirely absent from the line -- the return-on-miss branch
# reports the miss via $_HP_FIELD="" rather than leaving a stale value from
# a prior call.
_HP_FIELD="stale-from-a-prior-call"
line7d='{"other":"value"}'
_hp_json_field "$line7d" key
assert_eq "T7d absent key resets _HP_FIELD to empty (miss branch)" "" "$_HP_FIELD"

# T7e: the inverse used by legacy arms-registry migration preserves adjacent
# backslashes and quotes exactly.
_hp_json_unescape "$esc7b"
assert_eq "T7e escaped registry value decodes to the original raw value" "$raw7b" "$_HP_UNESC"

# T7f: all supported JSON escapes, including ASCII Unicode.
_hp_json_unescape 'repo\/x'
assert_eq "T7f escaped slash" 'repo/x' "$_HP_UNESC"
_hp_json_unescape 'repo\"x'
assert_eq "T7f escaped quote" 'repo"x' "$_HP_UNESC"
u7f="\\u"
_hp_json_unescape "repo${u7f}0041"
assert_eq "T7f ASCII Unicode escape" 'repoA' "$_HP_UNESC"
_hp_json_unescape '\b\f\n\r\t'
assert_eq "T7f control escapes" $'\b\f\n\r\t' "$_HP_UNESC"
_hp_json_unescape "${u7f}0001${u7f}000a${u7f}0022${u7f}005C${u7f}007f"
assert_eq "T7f ASCII range and hex case" $'\001\n"\\\177' "$_HP_UNESC"
for bad7f in '\q' "prefix\\" '\u12' '\u00xz' "${u7f}0080" '\uD800' "${u7f}0000"; do
    _hp_json_unescape "$bad7f"
    assert_eq "T7f rejects $bad7f" 0 "${_HP_UNESC_OK:-missing}"
    assert_eq "T7f clears partial result for $bad7f" '' "$_HP_UNESC"
done
_hp_json_unescape 'plain'
assert_eq "T7f success clears prior failure" 1 "${_HP_UNESC_OK:-missing}"
assert_eq "T7f plain text preserved" plain "$_HP_UNESC"

# T7g: _hp_ascii_lower must fold ASCII only, under ANY locale.
# macOS bash 3.2 (and bash >= 4.3 with globasciiranges off) expands [A-Z] by
# locale collation in en_US, matching lowercase too, which deleted lowercase
# letters from registry keys on the nightly macOS worker. Runs in a subshell so
# the locale/shopt change cannot leak.
loc7g=""
locales7g=$(locale -a 2>/dev/null)
for cand7g in en_US.UTF-8 en_US.utf8; do
    case "
$locales7g
" in
        *"
$cand7g
"*) loc7g="$cand7g"; break ;;
    esac
done
if [ -n "$loc7g" ]; then
    got7g=$(
        export LC_ALL="$loc7g"
        shopt -u globasciiranges 2>/dev/null
        _hp_ascii_lower "Himmel-TEST_1.md"
        printf '%s' "$_HP_LOWER"
    )
    assert_eq "T7g ASCII fold survives a collating locale ($loc7g)" "himmel-test_1.md" "$got7g"
else
    echo "SKIP T7g: no en_US UTF-8 locale on this host (not exercised here)"
fi

# T8: registry identity is canonical, root-relative, and
# uniformly case-folded. The scheduler canonicalizer remains platform-specific,
# while the durable registry key must compare identically across machines.
ROOT8A="$TMP/layout-a/handovers"
ROOT8B="$TMP/layout-b/handovers"
mkdir -p "$ROOT8A/HIMMEL-1344-test" "$ROOT8B/HIMMEL-1344-test"
HO8A="$ROOT8A/HIMMEL-1344-test/next-session-1.md"
HO8B="$ROOT8B/HIMMEL-1344-test/next-session-1.md"
: > "$HO8A"
: > "$HO8B"
key8a=$(_arm_registry_identity_path "$ROOT8A/HIMMEL-1344-test/../HIMMEL-1344-test/next-session-1.md" "$ROOT8A")
key8b=$(_arm_registry_identity_path "$HO8B" "$ROOT8B")
expected8="root-relative:himmel-1344-test/next-session-1.md"
assert_eq "T8a alternate spelling canonicalizes to the folded root-relative key" "$expected8" "$key8a"
assert_eq "T8b different absolute layouts share one registry key" "$key8a" "$key8b"
MIXED8="$ROOT8A/HiMmEl-1344-TeSt/NeXt-SeSsIoN-1.Md"
key8_linux=$(PLATFORM=linux _arm_registry_identity_path "$MIXED8" "$ROOT8A")
key8_macos=$(PLATFORM=macos _arm_registry_identity_path "$MIXED8" "$ROOT8A")
assert_eq "T8c mixed-case registry key is equal across simulated platforms" "$key8_linux" "$key8_macos"
assert_eq "T8d mixed-case root-relative remainder is uniformly folded" "$expected8" "$key8_linux"
# T8e/T8f: the outside-root `absolute:` branch
# PRESERVES case. It makes no cross-machine promise (documented cross-layout
# limitation), so folding buys nothing there — while on a case-sensitive
# filesystem it would collapse two genuinely distinct files onto one registry
# key and let one handover's re-arm retire the other's pending record.
outside8=$(PLATFORM=linux _arm_registry_identity_path "$TMP/Outside.MD" "$ROOT8A")
outside8_expected=$(PLATFORM=linux _arm_identity_path "$TMP/Outside.MD")
outside8_expected=$(printf 'absolute:%s' "$outside8_expected")
assert_eq "T8e outside-root absolute fallback preserves case" "$outside8_expected" "$outside8"
outside8_lower=$(PLATFORM=linux _arm_registry_identity_path "$TMP/outside.md" "$ROOT8A")
if [ "$outside8" != "$outside8_lower" ]; then
    echo "PASS T8f case-distinct outside-root handovers keep distinct registry keys"
else
    echo "FAIL T8f outside-root Foo.md and foo.md collapsed to one key '$outside8'"
    FAILED=$((FAILED + 1))
fi

# T9: _arm_identity_path memoizes per (path, $PLATFORM) pair in
# $_ARM_CACHE_DIR (every call site is `x=$(_arm_identity_path ...)`, a command
# substitution that forks a subshell an in-memory cache cannot survive).
# Assert the cache dir/file actually gets created + populated (proves the
# mechanism is live, not just that recomputation happens to agree with
# itself), that a repeated call with the SAME path but a DIFFERENT $PLATFORM
# does not trip the cache (T9c; the proof that the platform differs in the
# answer needs a case twin on disk, which T11a/T11b/T11e build: a naive path-only
# cache key served a stale cross-platform value), and — T9e — that a second call
# with the identical (path, PLATFORM) genuinely SKIPS recomputation rather
# than merely landing on the same answer by coincidence: a counting `realpath`
# stub on PATH proves it is invoked exactly once across two lookups.
# The suite mints $_ARM_CACHE_DIR once here at top level (sandboxed TMPDIR and
# HOME, so the real /tmp and stamp are untouched) and clears its CONTENTS only:
# removing the directory would leave every later subshell with no cache dir.
TMPDIR="$TMP" HOME="$TMP/home" _arm_cache_dir_ensure
rm -f "${_ARM_CACHE_DIR:?}/identity" 2>/dev/null || true
T9PATH="$TMP/layout-a/handovers/HIMMEL-1344-test/next-session-1.md"
first9=$(PLATFORM=linux _arm_identity_path "$T9PATH")
if [ -n "${_ARM_CACHE_DIR:-}" ] && [ -s "$_ARM_CACHE_DIR/identity" ]; then
    echo "PASS T9a identity-path cache dir/file is created and populated on first call"
else
    echo "FAIL T9a identity-path cache dir/file missing/empty after a call"
    FAILED=$((FAILED + 1))
fi
second9=$(PLATFORM=linux _arm_identity_path "$T9PATH")
assert_eq "T9b a cache HIT (same path, same PLATFORM) returns the identical value" "$first9" "$second9"
PLATFORM=macos _arm_identity_path "$T9PATH" >/dev/null
linux9_again=$(PLATFORM=linux _arm_identity_path "$T9PATH")
assert_eq "T9c a different PLATFORM for the SAME path is not served the other platform's cached value" "$first9" "$linux9_again"

# T9e: a counting realpath stub proves the SECOND identical lookup is an
# actual cache HIT (skips recomputation), not just an equal answer.
rm -f "${_ARM_CACHE_DIR:?}/identity" 2>/dev/null || true
T9E_BIN="$TMP/t9e-bin"; mkdir -p "$T9E_BIN"
T9E_COUNT="$TMP/t9e-realpath-calls"
: > "$T9E_COUNT"
T9E_REAL_REALPATH=$(command -v realpath)
cat > "$T9E_BIN/realpath" <<EOF
#!/usr/bin/env bash
echo x >> "$T9E_COUNT"
exec "$T9E_REAL_REALPATH" "\$@"
EOF
chmod +x "$T9E_BIN/realpath"
_t9e_old_path="$PATH"
PATH="$T9E_BIN:$PATH"
PLATFORM=linux _arm_identity_path "$T9PATH" >/dev/null
PLATFORM=linux _arm_identity_path "$T9PATH" >/dev/null
PATH="$_t9e_old_path"
t9e_calls=$(wc -l < "$T9E_COUNT" | tr -d ' ')
assert_eq "T9e the SECOND identical lookup skips realpath entirely (cache hit, not a coincidental recompute)" "1" "$t9e_calls"

# T9f: the SAME relative path string means a
# DIFFERENT file after a `cd` — the cache key must include $PWD, or a stale
# cross-directory answer gets served back.
rm -f "${_ARM_CACHE_DIR:?}/identity" 2>/dev/null || true
T9F_DIR_A="$TMP/t9f-a"; T9F_DIR_B="$TMP/t9f-b"
mkdir -p "$T9F_DIR_A" "$T9F_DIR_B"
t9f_from_a=$(cd "$T9F_DIR_A" && PLATFORM=linux _arm_identity_path "rel.md")
t9f_from_b=$(cd "$T9F_DIR_B" && PLATFORM=linux _arm_identity_path "rel.md")
if [ "$t9f_from_a" != "$t9f_from_b" ]; then
    echo "PASS T9f the same relative path resolves independently per \$PWD (not cross-directory cached)"
else
    echo "FAIL T9f a relative path lookup after cd returned the OTHER directory's cached identity ($t9f_from_a)"
    FAILED=$((FAILED + 1))
fi

# An `[ -O "$_stale" ]` ownership guard is
# the PRIMARY defense ahead of the content-shape checks T9g/T9h below (a
# foreign-owned directory can never pass it, closing the class no
# content-shape heuristic alone can). Not exercised by its own test here:
# proving the negative (a directory NOT owned by this process survives)
# needs a second real OS user/UID, which this hermetic single-user suite has
# no way to simulate. T9g/T9h below still hold — they cover the OTHER half
# (a directory this process DOES own but that isn't actually one of ours).
#
# T9g: the GC sweep must never delete a
# same-named `arm-resume-cache.*` directory it did not create itself — only
# a candidate whose ENTIRE contents are exactly our own known filenames is
# eligible. TMPDIR is redirected to this test's own sandbox so the sweep
# never touches the real system temp dir.
T9G_TMPDIR="$TMP/t9g-tmpdir"; mkdir -p "$T9G_TMPDIR"
T9G_FOREIGN="$T9G_TMPDIR/arm-resume-cache.foreign"
mkdir -p "$T9G_FOREIGN"
printf 'not ours\n' > "$T9G_FOREIGN/unrelated-file.txt"
# Backdate it past the 1-day sweep threshold so age alone can't be why it survives.
touch -d '2 days ago' "$T9G_FOREIGN" 2>/dev/null || touch -t 202001010000 "$T9G_FOREIGN" 2>/dev/null || true
T9G_OURS="$T9G_TMPDIR/arm-resume-cache.ours"
mkdir -p "$T9G_OURS"
: > "$T9G_OURS/identity"
touch -d '2 days ago' "$T9G_OURS" 2>/dev/null || touch -t 202001010000 "$T9G_OURS" 2>/dev/null || true
TMPDIR="$T9G_TMPDIR" _arm_cache_dir_gc
if [ -d "$T9G_FOREIGN" ]; then
    echo "PASS T9g the GC sweep left a foreign same-named directory (unrecognized contents) alone"
else
    echo "FAIL T9g the GC sweep deleted a foreign same-named directory it did not create"
    FAILED=$((FAILED + 1))
fi
if [ ! -d "$T9G_OURS" ]; then
    echo "PASS T9g the GC sweep DID remove its own stale (>1 day) cache dir"
else
    echo "FAIL T9g the GC sweep left its own stale cache dir behind"
    FAILED=$((FAILED + 1))
fi

# T9h: a foreign entry that merely SHARES a
# name (`identity`) with our known file but is itself a DIRECTORY (holding
# arbitrary nested data) must NOT pass the shape check on name alone.
T9H_TRAP="$T9G_TMPDIR/arm-resume-cache.trap"
mkdir -p "$T9H_TRAP/identity"
printf 'nested foreign data\n' > "$T9H_TRAP/identity/payload.txt"
touch -d '2 days ago' "$T9H_TRAP" 2>/dev/null || touch -t 202001010000 "$T9H_TRAP" 2>/dev/null || true
TMPDIR="$T9G_TMPDIR" _arm_cache_dir_gc
if [ -d "$T9H_TRAP" ]; then
    echo "PASS T9h a directory named 'identity' (not a file) disqualifies the candidate, even though the name matches"
else
    echo "FAIL T9h the GC sweep deleted a directory holding foreign nested data because its name matched 'identity'"
    FAILED=$((FAILED + 1))
fi

# T9i: $_ARM_CACHE_DIR can be validly minted at source time and
# then vanish LATER while the shell stays alive -- a session alive past the
# GC's 1440-minute threshold keeps exporting a path some OTHER fresh
# top-level process has already deleted (or a reboot just wiped /tmp
# outright). Simulate that directly: point $_ARM_CACHE_DIR at a directory
# that does not exist, then call both cache consumers. Assertion (b) below
# is the one the original bug missed entirely and the one that matters most:
# the `|| true` on the write already guarantees rc=0 regardless, so only an
# INDEPENDENTLY captured, empty stderr proves the raw shell diagnostic
# ("No such file or directory") is actually gone, not merely that it didn't
# fail the script.
T9I_SAVED_CACHE_DIR="$_ARM_CACHE_DIR"
_ARM_CACHE_DIR="$TMP/arm-resume-cache.GONE-$$"
T9I_STDERR="$TMP/t9i-stderr"
T9I_PATH="$TMP/layout-a/handovers/HIMMEL-1344-test/next-session-1.md"
t9i_expected=$(_arm_realpath "$T9I_PATH")
t9i_id1=$(PLATFORM=linux _arm_identity_path "$T9I_PATH" 2>"$T9I_STDERR")
t9i_id2=$(PLATFORM=linux _arm_identity_path "$T9I_PATH" 2>>"$T9I_STDERR")
assert_eq "T9i identity lookup with a vanished cache dir still returns the correct (degraded, uncached) value" "$t9i_expected" "$t9i_id1"
assert_eq "T9i a second lookup after a vanished cache dir agrees with the first (recompute, not a stale/garbage answer)" "$t9i_id1" "$t9i_id2"
if [ -s "$T9I_STDERR" ]; then
    echo "FAIL T9i a vanished \$_ARM_CACHE_DIR leaked raw shell diagnostics to stderr:"
    sed 's/^/    /' "$T9I_STDERR"
    FAILED=$((FAILED + 1))
else
    echo "PASS T9i a vanished \$_ARM_CACHE_DIR produced NOTHING on stderr"
fi
_ARM_CACHE_DIR="$T9I_SAVED_CACHE_DIR"

# T9J-T9N: sourcing the library mints nothing and searches nothing; only
# _arm_cache_dir_ensure mints, once per top-level process, never in a subshell,
# and its GC sweep is rate-limited by a stamp. Every row runs a
# fresh `bash -c` child with TMPDIR and HOME in the row's own sandbox and
# _ARM_CACHE_DIR unset, so no row touches the real /tmp or the real $HOME. The
# child's `find` is a stub that counts the GC's aggregate search (first argument
# = the child's TMPDIR) and then runs the real find. The child scripts are
# single-quoted on purpose: their $LIB and $P expand in the child, not here.
T9X_REAL_FIND=$(command -v find)
t9x_sandbox() {
    local sb
    sb=$(mktemp -d "$TMP/t9x.XXXXXX") || return 1
    mkdir -p "$sb/tmp" "$sb/home" "$sb/bin"
    : > "$sb/find-calls"
    cat > "$sb/bin/find" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "$STUB_TMPDIR" ] && echo x >> "$STUB_COUNT"
exec "$STUB_REAL_FIND" "$@"
EOF
    chmod +x "$sb/bin/find"
    printf '%s\n' "$sb"
}
t9x_run() {
    env -u _ARM_CACHE_DIR PATH="$1/bin:$PATH" TMPDIR="$2" HOME="$1/home" LIB="$LIB" P="${T9X_P:-}" \
        STUB_TMPDIR="$2" STUB_COUNT="$1/find-calls" STUB_REAL_FIND="$T9X_REAL_FIND" \
        bash -c "$3" 2>/dev/null
}
t9x_dirs() { "$T9X_REAL_FIND" "$1" -maxdepth 1 -name 'arm-resume-cache.*' -type d | wc -l | tr -d ' '; }
t9x_calls() { wc -l < "$1/find-calls" | tr -d ' '; }
t9x_fresh() { grep -q . <<< "$("$T9X_REAL_FIND" "$1" -maxdepth 0 -mmin -1 ! -mmin -0 2>/dev/null)"; }
T9X_STAMP_REL=home/.himmel/state/arm-resume-cache-gc.stamp
# shellcheck disable=SC2016
T9X_SRC='. "$LIB"'
# shellcheck disable=SC2016
T9X_LOOKUPS='for _i in 1 2 3 4 5; do x=$(_arm_identity_path "$P"); done'
# shellcheck disable=SC2016
T9X_LOOKUPS_ECHO='for _i in 1 2 3 4 5; do _arm_identity_path "$P"; echo; done'
T9X_STRICT='set -euo pipefail'

t9j_sb=$(t9x_sandbox)
for _t9j_i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    t9x_run "$t9j_sb" "$t9j_sb/tmp" "$T9X_SRC; handover_root >/dev/null 2>&1"
done
assert_eq "T9J 20 runs that only source the library leave 0 arm-resume-cache directories" "0" "$(t9x_dirs "$t9j_sb/tmp")"

t9k_sb=$(t9x_sandbox)
t9x_run "$t9k_sb" "$t9k_sb/tmp" "$T9X_SRC; handover_root >/dev/null 2>&1"
assert_eq "T9K sourcing the library runs 0 GC finds" "0" "$(t9x_calls "$t9k_sb")"

T9X_P="$TMP/layout-a/handovers/HIMMEL-1344-test/next-session-1.md"
t9l_sb=$(t9x_sandbox)
t9x_run "$t9l_sb" "$t9l_sb/tmp" "$T9X_SRC; _arm_cache_dir_ensure; $T9X_LOOKUPS"
assert_eq "T9L ensure plus 5 lookups mint exactly 1 directory" "1" "$(t9x_dirs "$t9l_sb/tmp")"
t9l_lines=0
for _t9l_f in "$t9l_sb"/tmp/arm-resume-cache.*/identity; do
    [ -f "$_t9l_f" ] && t9l_lines=$(wc -l < "$_t9l_f" | tr -d ' ')
done
assert_eq "T9L the memo file holds 1 line after 5 lookups of one path" "1" "$t9l_lines"
t9l_sb2=$(t9x_sandbox)
t9l_expected=$(_arm_realpath "$T9X_P")
t9l_vals=$(T9X_P="$T9X_P" t9x_run "$t9l_sb2" "$t9l_sb2/tmp" "$T9X_SRC; $T9X_LOOKUPS_ECHO")
t9l_want=$(printf '%s\n%s\n%s\n%s\n%s' "$t9l_expected" "$t9l_expected" "$t9l_expected" "$t9l_expected" "$t9l_expected")
assert_eq "T9L 5 lookups with no ensure return the uncached value" "$t9l_want" "$t9l_vals"
assert_eq "T9L 5 lookups with no ensure mint 0 directories" "0" "$(t9x_dirs "$t9l_sb2/tmp")"
t9l_sb3=$(t9x_sandbox)
t9x_run "$t9l_sb3" "$t9l_sb3/tmp" "$T9X_SRC; ( _arm_cache_dir_ensure )"
assert_eq "T9L ensure inside a subshell mints 0 directories" "0" "$(t9x_dirs "$t9l_sb3/tmp")"
T9X_P=""

t9x_touch_rel() {
    touch -d "$2" "$1" 2>/dev/null || touch -t "$3" "$1" 2>/dev/null || true
}
t9m_sb=$(t9x_sandbox); mkdir -p "$t9m_sb/home/.himmel/state"; printf '%s\n' "$t9m_sb/tmp" > "$t9m_sb/$T9X_STAMP_REL"
t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_SRC; _arm_cache_dir_ensure"
assert_eq "T9M a fresh stamp for this TMPDIR skips the GC find" "0" "$(t9x_calls "$t9m_sb")"
t9m_sb=$(t9x_sandbox); mkdir -p "$t9m_sb/home/.himmel/state"; printf '%s\n' "$t9m_sb/tmp" > "$t9m_sb/$T9X_STAMP_REL"
t9x_touch_rel "$t9m_sb/$T9X_STAMP_REL" '2 hours ago' 202001010000
t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_SRC; _arm_cache_dir_ensure"
assert_eq "T9M a stamp backdated 2 hours runs the GC find once" "1" "$(t9x_calls "$t9m_sb")"
if t9x_fresh "$t9m_sb/$T9X_STAMP_REL"; then echo "PASS T9M the backdated stamp was refreshed"; else echo "FAIL T9M the backdated stamp was not refreshed"; FAILED=$((FAILED + 1)); fi
t9m_sb=$(t9x_sandbox); mkdir -p "$t9m_sb/home/.himmel/state"; printf '%s\n' "$t9m_sb/tmp" > "$t9m_sb/$T9X_STAMP_REL"
t9x_touch_rel "$t9m_sb/$T9X_STAMP_REL" '2 hours' 203601010000
t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_SRC; _arm_cache_dir_ensure"
assert_eq "T9M a stamp dated 2 hours ahead counts as stale and runs the GC find once" "1" "$(t9x_calls "$t9m_sb")"
if t9x_fresh "$t9m_sb/$T9X_STAMP_REL"; then echo "PASS T9M the future-dated stamp was refreshed"; else echo "FAIL T9M the future-dated stamp was not refreshed"; FAILED=$((FAILED + 1)); fi
t9m_sb=$(t9x_sandbox); mkdir -p "$t9m_sb/home/.himmel/state" "$t9m_sb/tmpB"; printf '%s\n' "$t9m_sb/tmpB" > "$t9m_sb/$T9X_STAMP_REL"
t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_SRC; _arm_cache_dir_ensure"
assert_eq "T9M a fresh stamp that records another TMPDIR does not skip this TMPDIR's GC find" "1" "$(t9x_calls "$t9m_sb")"
assert_eq "T9M the stamp now records this TMPDIR" "$t9m_sb/tmp" "$(cat "$t9m_sb/$T9X_STAMP_REL")"
t9m_sb=$(t9x_sandbox); mkdir -p "$t9m_sb/home/.himmel/state"
printf 'target-original\n' > "$t9m_sb/target"
t9x_touch_rel "$t9m_sb/target" '3 hours ago' 202001010000
ln -s "$t9m_sb/target" "$t9m_sb/$T9X_STAMP_REL"
t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_SRC; _arm_cache_dir_ensure"
assert_eq "T9M a symlinked stamp runs the GC find once" "1" "$(t9x_calls "$t9m_sb")"
assert_eq "T9M a symlinked stamp's target content is not written through" "target-original" "$(cat "$t9m_sb/target")"
if grep -q . <<< "$("$T9X_REAL_FIND" "$t9m_sb/target" -maxdepth 0 -mmin +60)"; then echo "PASS T9M a symlinked stamp's target mtime is unchanged"; else echo "FAIL T9M a symlinked stamp's target was touched"; FAILED=$((FAILED + 1)); fi
t9m_sb=$(t9x_sandbox); mkdir -p "$t9m_sb/$T9X_STAMP_REL"
t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_SRC; _arm_cache_dir_ensure"
assert_eq "T9M a stamp that is a directory runs the GC find once" "1" "$(t9x_calls "$t9m_sb")"
t9m_sb=$(t9x_sandbox)
t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_SRC; _arm_cache_dir_ensure"
assert_eq "T9M a home with no state directory runs the GC find once" "1" "$(t9x_calls "$t9m_sb")"
assert_eq "T9M a home with no state directory is not written to" "absent" "$([ -e "$t9m_sb/home/.himmel" ] && echo present || echo absent)"
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP T9M read-only state directory cases: running as root ignores the mode bits"
else
    t9m_sb=$(t9x_sandbox); mkdir -p "$t9m_sb/home/.himmel/state"; chmod 0500 "$t9m_sb/home/.himmel/state"
    t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_SRC; _arm_cache_dir_ensure"
    assert_eq "T9M a read-only state directory runs the GC find once" "1" "$(t9x_calls "$t9m_sb")"
    chmod 0700 "$t9m_sb/home/.himmel/state"
    t9m_sb=$(t9x_sandbox); mkdir -p "$t9m_sb/home/.himmel/state"; chmod 0500 "$t9m_sb/home/.himmel/state"
    t9m_out=$(t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_STRICT; $T9X_SRC; _arm_cache_dir_ensure; echo reached"); t9m_rc=$?
    chmod 0700 "$t9m_sb/home/.himmel/state"
    assert_eq "T9M ensure under set -euo pipefail with a read-only state directory reaches the next line" "reached 0" "$t9m_out $t9m_rc"
fi
t9m_sb=$(t9x_sandbox)
t9m_out=$(t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_STRICT; unset HOME _ARM_CACHE_DIR; $T9X_SRC; _arm_cache_dir_ensure; echo reached"); t9m_rc=$?
assert_eq "T9M ensure under set -euo pipefail with HOME unset reaches the next line" "reached 0" "$t9m_out $t9m_rc"
t9m_sb=$(t9x_sandbox); mkdir -p "$t9m_sb/home/.himmel/state"
printf 'target-original\n' > "$t9m_sb/target"
ln -s "$t9m_sb/target" "$t9m_sb/$T9X_STAMP_REL"
t9m_out=$(t9x_run "$t9m_sb" "$t9m_sb/tmp" "$T9X_STRICT; $T9X_SRC; _arm_cache_dir_ensure; echo reached"); t9m_rc=$?
assert_eq "T9M ensure under set -euo pipefail with a symlinked stamp reaches the next line" "reached 0" "$t9m_out $t9m_rc"

# T9N: a directory the user does not own is not a usable cache directory.
# /tmp is writable but owned by root, so only the ownership test can reject it;
# the row runs no lookup, so nothing is written to /tmp.
if [ -O /tmp ]; then
    echo "SKIP T9N: /tmp is owned by this user (running as root), so no foreign-owned directory exists to test"
else
    t9n_saved="$_ARM_CACHE_DIR"
    _ARM_CACHE_DIR=/tmp
    _arm_cache_dir_usable; t9n_rc=$?
    _ARM_CACHE_DIR="$t9n_saved"
    if [ "$t9n_rc" -ne 0 ]; then
        echo "PASS T9N a writable directory owned by another user is not usable"
    else
        echo "FAIL T9N a writable directory owned by another user was accepted as the cache directory"
        FAILED=$((FAILED + 1))
    fi
fi

# T10: _arm_realpath on a host whose realpath lacks -m (macOS/BSD)
# and has no armored python must still canonicalise -- T8a/T8b/T9f went red in the
# extended-tier nightly because it fell through to the input unchanged. A shell
# function named realpath shadows the binary and fails like BSD's "illegal option".
mkdir -p "$TMP/t10/real/sub"
ln -s "$TMP/t10/real" "$TMP/t10/link"
T10_REAL=$(cd -P "$TMP/t10/real" && pwd -P)
# shellcheck disable=SC2317,SC2329 # realpath() is invoked by _arm_realpath, not directly
t10_bsd_realpath() { (realpath() { return 1; }; _arm_realpath "$@"); }
assert_eq "T10a no-realpath-m: symlinked dir + '..' + missing leaf canonicalises" \
    "$T10_REAL/sub/new.md" "$(t10_bsd_realpath "$TMP/t10/link/sub/../sub/new.md")"
assert_eq "T10b no-realpath-m: '..' after a missing component pops it lexically" \
    "$T10_REAL/x" "$(t10_bsd_realpath "$TMP/t10/link/missing/../x")"
assert_eq "T10c no-realpath-m: a relative path resolves against \$PWD" \
    "$T10_REAL/sub/f" "$(cd "$T10_REAL" && t10_bsd_realpath "sub/../sub/f")"
assert_eq "T10d no-realpath-m: root stays root" "/" "$(t10_bsd_realpath "/")"
assert_eq "T10e no-realpath-m: empty input is returned unchanged" "" "$(t10_bsd_realpath "")"
if realpath -m / >/dev/null 2>&1; then
    assert_eq "T10f the pure-bash walk agrees with GNU realpath -m" \
        "$(realpath -m "$TMP/t10/link/sub/../sub/new.md")" "$(_arm_realpath_walk "$TMP/t10/link/sub/../sub/new.md")"
else
    echo "SKIP T10f: this host's realpath has no -m (no GNU reference to compare against)"
fi

# T11: macOS folds identity case only when the lowercased path is
# the SAME file (APFS case-insensitive). A hard link stands in for that on any
# host: Foo11.md and foo11.md are one inode. Linux output is unchanged.
T11_DIR="$TMP/t11"; mkdir -p "$T11_DIR"
printf 'x\n' > "$T11_DIR/Foo11.md"
ln "$T11_DIR/Foo11.md" "$T11_DIR/foo11.md" 2>/dev/null
printf 'x\n' > "$T11_DIR/Bar11.md"
printf 'y\n' > "$T11_DIR/bar11.md"
printf 'x\n' > "$T11_DIR/Baz11.md"
# The fold lowercases the WHOLE path (APFS folds directories too), so a mktemp
# dir with capitals needs a lowercase alias to stand in for that.
_hp_ascii_lower "$TMP"; T11_ALIAS="$_HP_LOWER"
T11_ALIAS_MADE=0
T11_ALIAS_PARENT="${T11_ALIAS%/*}"
[ "$T11_ALIAS" = "$TMP" ] || { mkdir -p "$T11_ALIAS_PARENT" && ln -s "$TMP" "$T11_ALIAS" 2>/dev/null && T11_ALIAS_MADE=1; }
if [ "$T11_DIR/Foo11.md" -ef "$T11_DIR/foo11.md" ]; then
    assert_eq "T11a macos folds a case variant that is the same file" \
        "$(PLATFORM=macos _arm_identity_path "$T11_DIR/foo11.md")" "$(PLATFORM=macos _arm_identity_path "$T11_DIR/Foo11.md")"
    assert_eq "T11b linux keeps the case (byte-identical to realpath)" \
        "$(_arm_realpath "$T11_DIR/Foo11.md")" "$(PLATFORM=linux _arm_identity_path "$T11_DIR/Foo11.md")"
    # Linux first, then macos on the same path: a path-only cache key would
    # serve macos the cached linux value (T11a/T11b above run the other way).
    rm -f "${_ARM_CACHE_DIR:?}/identity" 2>/dev/null || true
    PLATFORM=linux _arm_identity_path "$T11_DIR/Foo11.md" >/dev/null
    assert_eq "T11e macos is not served the cached linux value for the same path" \
        "$(PLATFORM=macos _arm_identity_path "$T11_DIR/foo11.md")" "$(PLATFORM=macos _arm_identity_path "$T11_DIR/Foo11.md")"
else
    echo "SKIP T11a/b/e: this host cannot hard-link"
fi
# T11c/d need a case-SENSITIVE volume: on APFS Bar11.md/bar11.md are one file
# and baz11.md resolves to Baz11.md, so their premise cannot be built there.
if [ "$T11_DIR/Bar11.md" -ef "$T11_DIR/bar11.md" ] || [ -e "$T11_DIR/baz11.md" ]; then
    echo "SKIP T11c/d: this volume is case-insensitive (T11a covers the fold)"
else
    assert_eq "T11c macos keeps case when the lowercase name is a DIFFERENT file" \
        "$(_arm_realpath "$T11_DIR/Bar11.md")" "$(PLATFORM=macos _arm_identity_path "$T11_DIR/Bar11.md")"
    assert_eq "T11d macos keeps case when the lowercase name does not exist" \
        "$(_arm_realpath "$T11_DIR/Baz11.md")" "$(PLATFORM=macos _arm_identity_path "$T11_DIR/Baz11.md")"
fi
if [ "$T11_ALIAS_MADE" = 1 ]; then rm -f "$T11_ALIAS"; rmdir -p "$T11_ALIAS_PARENT" 2>/dev/null || true; fi

T12_B="$TMP/t12/bucket"; mkdir -p "$T12_B"
assert_eq "T12a subdir launch prints <bucket>/launch" "$T12_B/launch" "$(handover_subdir "$T12_B" launch 2>/dev/null)"
assert_eq "T12a subdir cloud-brief prints <bucket>/cloud-briefs" "$T12_B/cloud-briefs" "$(handover_subdir "$T12_B" cloud-brief 2>/dev/null)"
assert_eq "T12a subdir archive prints <bucket>/archive" "$T12_B/archive" "$(handover_subdir "$T12_B" archive 2>/dev/null)"
handover_subdir "$T12_B" no-such-kind >/dev/null 2>&1
assert_rc "T12b subdir unknown kind" 2 "$?"
assert_eq "T12c pure subdir creates nothing" "0" "$(find "$T12_B" -mindepth 1 | wc -l | tr -d ' ')"
assert_eq "T12d CLI form prints the same path as the function" \
    "$(handover_subdir "$T12_B" launch 2>/dev/null)" "$(bash "$LIB" subdir "$T12_B" launch 2>/dev/null)"
bash "$LIB" subdir "$T12_B" no-such-kind >/dev/null 2>&1
assert_rc "T12d CLI form unknown kind" 2 "$?"
assert_eq "T12e launcher names launch/ when no file exists" "$T12_B/launch/launch-N9.sh" "$(handover_launcher "$T12_B" N9 2>/dev/null)"
mkdir -p "$T12_B/launch"; : > "$T12_B/launch/launch-N9.sh"; : > "$T12_B/launch-N9.sh"
assert_eq "T12e launcher prefers launch/ over a legacy top-level file" "$T12_B/launch/launch-N9.sh" "$(handover_launcher "$T12_B" N9 2>/dev/null)"
: > "$T12_B/launch-N9-CA.sh"
assert_eq "T12e launcher falls back to a suffixed legacy top-level file" "$T12_B/launch-N9-CA.sh" "$(handover_launcher "$T12_B" N9-CA 2>/dev/null)"
assert_eq "T12e CLI launcher prints the same path" "$T12_B/launch-N9-CA.sh" "$(bash "$LIB" launcher "$T12_B" N9-CA 2>/dev/null)"
assert_eq "T12f cloud-brief names cloud-briefs/ when no file exists" "$T12_B/cloud-briefs/cloud-brief-PROJ-5.md" "$(handover_cloud_brief "$T12_B" PROJ-5 2>/dev/null)"
: > "$T12_B/cloud-brief-PROJ-5.md"
assert_eq "T12f cloud-brief falls back to a legacy top-level brief" "$T12_B/cloud-brief-PROJ-5.md" "$(handover_cloud_brief "$T12_B" PROJ-5 2>/dev/null)"
mkdir -p "$T12_B/cloud-briefs"; : > "$T12_B/cloud-briefs/cloud-brief-PROJ-5.md"
assert_eq "T12f cloud-brief prefers cloud-briefs/ over a legacy file" "$T12_B/cloud-briefs/cloud-brief-PROJ-5.md" "$(handover_cloud_brief "$T12_B" PROJ-5 2>/dev/null)"
assert_eq "T12f CLI cloud-brief prints the same path" "$T12_B/cloud-briefs/cloud-brief-PROJ-5.md" "$(bash "$LIB" cloud-brief "$T12_B" PROJ-5 2>/dev/null)"
printf 'launch\tlaunch-x\ncloud-brief\tbriefs-x\narchive\tarchive-x\n' > "$TMP/t12/table.tsv"
assert_eq "T12g a seeded table with launch<TAB>launch-x prints <bucket>/launch-x" "$T12_B/launch-x" "$(HANDOVER_LAYOUT_TABLE="$TMP/t12/table.tsv" handover_subdir "$T12_B" launch 2>/dev/null)"
assert_eq "T12g the CLI form reads the seeded table too" "$T12_B/briefs-x" "$(HANDOVER_LAYOUT_TABLE="$TMP/t12/table.tsv" bash "$LIB" subdir "$T12_B" cloud-brief 2>/dev/null)"
HANDOVER_LAYOUT_TABLE="$TMP/t12/missing.tsv" handover_subdir "$T12_B" launch >/dev/null 2>&1
assert_rc "T12h an unreadable table is rc 2" 2 "$?"
printf 'launch\t../outside\n' > "$TMP/t12/up.tsv"
HANDOVER_LAYOUT_TABLE="$TMP/t12/up.tsv" handover_subdir "$T12_B" launch >/dev/null 2>&1
assert_rc "T12i a table folder with a parent component is rc 2" 2 "$?"
printf 'launch\t/abs/place\n' > "$TMP/t12/abs.tsv"
HANDOVER_LAYOUT_TABLE="$TMP/t12/abs.tsv" handover_subdir "$T12_B" launch >/dev/null 2>&1
assert_rc "T12i a table folder that is an absolute path is rc 2" 2 "$?"
mkdir -p "$T12_B/launch/launch-N7.sh"; : > "$T12_B/launch-N7.sh"
assert_eq "T12j a directory in the launch folder does not mask the legacy file" "$T12_B/launch-N7.sh" "$(handover_launcher "$T12_B" N7 2>/dev/null)"

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
