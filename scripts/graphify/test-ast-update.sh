#!/usr/bin/env bash
# test-ast-update.sh — hermetic tests for ast-update.sh,
# the wrapper that serializes the hourly free structural (AST) refresh
# against refresh-graph-map.sh's per-out-dir promote lock.
# Stubs `graphify` on PATH -- never a real extraction.
# Run: bash scripts/graphify/test-ast-update.sh
# shellcheck disable=SC2015  # A && pass || fail is the intentional test-assert idiom (pass/fail echo, always rc 0)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/ast-update.sh"
FAILS=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1"; FAILS=$((FAILS+1)); }

WS="$(mktemp -d)"; trap 'rm -rf "$WS"' EXIT

# make_stub <bindir> [sleep_seconds] -- a graphify stub that records every
# invocation (args + PID) to $CALL_LOG and optionally sleeps before
# succeeding, so a test can grab a deterministic window while the lock is
# held.
make_stub() {
  local dir="$1" sleep_s="${2:-0}"
  mkdir -p "$dir"
  cat > "$dir/graphify" <<STUB
#!/usr/bin/env bash
echo "\$\$ \$*" >> "$WS/call.log"
echo "NO_AUTO_REFRESH=\${GRAPHIFY_NO_AUTO_REFRESH-unset}" >> "$WS/env.log"
sleep $sleep_s
exit 0
STUB
  chmod +x "$dir/graphify"
}

# --- T1: lock held -> SKIP, loudly, non-zero, graphify never invoked -------
echo "T1: lock held -> skip (loud, non-zero, no graphify invocation)"
CORPUS1="$WS/c1"; mkdir -p "$CORPUS1"
OUT1="$CORPUS1/graphify-out"
mkdir -p "$OUT1/.promote.lock"
printf 'holder-token\n' > "$OUT1/.promote.lock/owner"
date -u +%s > "$OUT1/.promote.lock/acquired"

BIN1="$WS/bin1"; make_stub "$BIN1"
: > "$WS/call.log"
out1=$( PATH="$BIN1:$PATH" bash "$SCRIPT" "$CORPUS1" 2>&1 ); rc1=$?

[ "$rc1" -eq 4 ] && pass "T1 exits 4 (documented skip code), never 0" \
  || fail "T1 should exit 4 (got $rc1): $out1"
echo "$out1" | grep -q "SKIPPED" && pass "T1 stderr is a loud SKIPPED, not silent" \
  || fail "T1 stderr should say SKIPPED: $out1"
[ -s "$WS/call.log" ] && fail "T1 graphify was invoked despite the held lock (bypass!)" \
  || pass "T1 graphify was never invoked"
[ -f "$OUT1/.promote.lock/owner" ] && [ "$(cat "$OUT1/.promote.lock/owner")" = "holder-token" ] \
  && pass "T1 the held lock's owner token is untouched" \
  || fail "T1 the held lock's owner token was disturbed"

# --- T2: lock free -> runs graphify, then releases the lock ----------------
echo "T2: lock free -> runs, then releases"
CORPUS2="$WS/c2"; mkdir -p "$CORPUS2"
OUT2="$CORPUS2/graphify-out"

BIN2="$WS/bin2"; make_stub "$BIN2"
: > "$WS/call.log"
out2=$( PATH="$BIN2:$PATH" bash "$SCRIPT" "$CORPUS2" 2>&1 ); rc2=$?

[ "$rc2" -eq 0 ] && pass "T2 exits 0 on a free lock" || fail "T2 should exit 0 (got $rc2): $out2"
grep -qF -- "update $CORPUS2 --force" "$WS/call.log" 2>/dev/null \
  && pass "T2 a corpus with no forced-run stamp is invoked as: update <corpus-root> --force" \
  || fail "T2 graphify was not invoked with the expected args: $(cat "$WS/call.log" 2>/dev/null)"
[ -d "$OUT2/.promote.lock" ] && fail "T2 the lock directory was left behind after success" \
  || pass "T2 the lock directory is gone after a successful run"

# --- T3: while held, the stamp is a numeric epoch; and a takeover mid-run --
# is respected -- the wrapper never deletes a lock it no longer owns. -------
echo "T3: acquired stamp is numeric while held; owner-tokened release respects a takeover"
CORPUS3="$WS/c3"; mkdir -p "$CORPUS3"
OUT3="$CORPUS3/graphify-out"

BIN3="$WS/bin3"; make_stub "$BIN3" 2
: > "$WS/call.log"
PATH="$BIN3:$PATH" bash "$SCRIPT" "$CORPUS3" > "$WS/t3.out" 2> "$WS/t3.err" &
PID3=$!

i=0
while [ ! -d "$OUT3/.promote.lock" ] && [ "$i" -lt 200 ]; do
  sleep 0.05
  i=$((i + 1))
done
if [ -d "$OUT3/.promote.lock" ]; then
  pass "T3 the wrapper acquired the lock"
else
  fail "T3 setup: the wrapper never acquired the lock in time"
fi

stamp=$(cat "$OUT3/.promote.lock/acquired" 2>/dev/null || echo "")
case "$stamp" in
  ''|*[!0-9]*) fail "T3 'acquired' stamp is missing or non-numeric while held: '$stamp'" ;;
  *)           pass "T3 'acquired' stamp is a numeric epoch while held" ;;
esac

# Simulate a takeover: another refresh reclaimed this same lock while we're
# still "inside" the promote (mirrors refresh-graph-map.sh's stale-takeover
# window). The owner file now names a DIFFERENT token.
printf 'someone-elses-token\n' > "$OUT3/.promote.lock/owner"

wait "$PID3"; rc3=$?
[ "$rc3" -eq 0 ] && pass "T3 the wrapper still exits 0 (graphify itself succeeded)" \
  || fail "T3 should exit 0 (got $rc3): $(cat "$WS/t3.err")"
grep -q "taken over" "$WS/t3.err" && pass "T3 the takeover is called out loudly on stderr" \
  || fail "T3 stderr should WARN about the takeover: $(cat "$WS/t3.err")"
[ -d "$OUT3/.promote.lock" ] && [ "$(cat "$OUT3/.promote.lock/owner" 2>/dev/null)" = "someone-elses-token" ] \
  && pass "T3 the successor's lock was NOT deleted (owner-tokened release)" \
  || fail "T3 the wrapper deleted a lock it no longer owned"

# --- T5: GRAPHIFY_OUT override -- the lock follows the SAME out dir graphify
# itself will write to (relative name joins under corpus-root; absolute path
# is used as-is), not a hardcoded <corpus-root>/graphify-out. -----------------
echo "T5: GRAPHIFY_OUT override -- lock follows the resolved out dir"

# 5a: relative name -> joined under corpus-root.
CORPUS5A="$WS/c5a"; mkdir -p "$CORPUS5A"
OUT5A="$CORPUS5A/graphify-out-feature"
BIN5A="$WS/bin5a"; make_stub "$BIN5A"
out5a=$( PATH="$BIN5A:$PATH" GRAPHIFY_OUT="graphify-out-feature" bash "$SCRIPT" "$CORPUS5A" 2>&1 ); rc5a=$?
[ "$rc5a" -eq 0 ] && pass "T5a exits 0 with a relative GRAPHIFY_OUT override" \
  || fail "T5a should exit 0 (got $rc5a): $out5a"
[ -d "$OUT5A" ] && pass "T5a the relative override dir was used, joined under corpus-root" \
  || fail "T5a expected $OUT5A to exist"
[ -d "$CORPUS5A/graphify-out" ] && fail "T5a wrote the DEFAULT graphify-out despite the override (ignored the env var)" \
  || pass "T5a did not touch the default graphify-out dir"

# 5b: relative name, lock held -> skip, and the DEFAULT dir's (unrelated,
# never-contended) lock must be left completely alone -- proves the lock
# tracks the override, not a hardcoded path.
CORPUS5B="$WS/c5b"; mkdir -p "$CORPUS5B/graphify-out-feature/.promote.lock"
printf 'holder\n' > "$CORPUS5B/graphify-out-feature/.promote.lock/owner"
date -u +%s > "$CORPUS5B/graphify-out-feature/.promote.lock/acquired"
BIN5B="$WS/bin5b"; make_stub "$BIN5B"
: > "$WS/call.log"
out5b=$( PATH="$BIN5B:$PATH" GRAPHIFY_OUT="graphify-out-feature" bash "$SCRIPT" "$CORPUS5B" 2>&1 ); rc5b=$?
[ "$rc5b" -eq 4 ] && pass "T5b skips when the OVERRIDDEN dir's lock is held" \
  || fail "T5b should exit 4 (got $rc5b): $out5b"
[ -s "$WS/call.log" ] && fail "T5b graphify was invoked despite the overridden dir's held lock" \
  || pass "T5b graphify was never invoked (T5b)"

# 5c: absolute path -> used as-is, NOT joined under corpus-root.
CORPUS5C="$WS/c5c"; mkdir -p "$CORPUS5C"
SHARED_OUT="$WS/shared-graphify-out"
BIN5C="$WS/bin5c"; make_stub "$BIN5C"
out5c=$( PATH="$BIN5C:$PATH" GRAPHIFY_OUT="$SHARED_OUT" bash "$SCRIPT" "$CORPUS5C" 2>&1 ); rc5c=$?
[ "$rc5c" -eq 0 ] && pass "T5c exits 0 with an absolute GRAPHIFY_OUT override" \
  || fail "T5c should exit 0 (got $rc5c): $out5c"
[ -d "$SHARED_OUT" ] && pass "T5c the absolute override dir was used as-is (not joined under corpus-root)" \
  || fail "T5c expected $SHARED_OUT to exist"
[ -d "$CORPUS5C/graphify-out" ] && fail "T5c wrote the DEFAULT graphify-out despite the absolute override" \
  || pass "T5c did not touch the default graphify-out dir under corpus-root"
[ -d "$CORPUS5C$SHARED_OUT" ] && fail "T5c joined the absolute override under corpus-root instead of using it as-is" \
  || pass "T5c did not mistakenly join the absolute path under corpus-root"

# --- T4: usage error ---------------------------------------------------------
echo "T4: no corpus-root argument -> usage error"
out4=$( bash "$SCRIPT" 2>&1 ); rc4=$?
[ "$rc4" -eq 1 ] && pass "T4 missing corpus-root exits 1" || fail "T4 should exit 1 (got $rc4): $out4"

# --- T6: uncreatable OUT_DIR (a real fs failure) -> distinct FAILURE, NEVER
# exit 4 -- a swallowed `mkdir -p` used to fall through
# into the lock mkdir, whose failure (parent missing) was misread as "lock
# held" and reported hourly, forever, as a benign skip. GRAPHIFY_OUT points
# under a path component that exists as a FILE: mkdir -p under it fails
# portably (Windows Git Bash included) without needing permission tricks.
echo "T6: uncreatable OUT_DIR -> distinct FAILURE, never exit 4"
CORPUS6="$WS/c6"; mkdir -p "$CORPUS6"
BLOCKER="$WS/blocker-file"
: > "$BLOCKER"
BAD_OUT="$BLOCKER/graphify-out"

BIN6="$WS/bin6"; make_stub "$BIN6"
: > "$WS/call.log"
out6=$( PATH="$BIN6:$PATH" GRAPHIFY_OUT="$BAD_OUT" bash "$SCRIPT" "$CORPUS6" 2>&1 ); rc6=$?

[ "$rc6" -ne 4 ] && pass "T6 does NOT exit 4 for a real filesystem failure (got $rc6)" \
  || fail "T6 must not report a real fs failure as the benign lock-skip (exit 4): $out6"
[ "$rc6" -ne 0 ] && pass "T6 exits non-zero" || fail "T6 should not exit 0: $out6"
echo "$out6" | grep -qF "$BAD_OUT" && pass "T6 message names the resolved OUT_DIR" \
  || fail "T6 message should name the resolved OUT_DIR ($BAD_OUT): $out6"
echo "$out6" | grep -qF "GRAPHIFY_OUT" && pass "T6 message names the GRAPHIFY_OUT override" \
  || fail "T6 message should mention GRAPHIFY_OUT: $out6"
[ -s "$WS/call.log" ] && fail "T6 graphify was invoked despite the uncreatable OUT_DIR (bypass!)" \
  || pass "T6 graphify was never invoked"

# --- T7: the mandatory "acquired" stamp write itself fails (a real fs error,
# e.g. a bad mount, a stray directory left by something else) -> the lock is
# RELEASED (no stampless lock left for refresh-graph-map.sh's crashed-holder
# grace window to take over mid-write) and the script FAILS LOUDLY with exit
# 3 (not 4, not 0). Made to fail portably (Windows Git Bash included, no
# permission tricks) by shadowing `mkdir` on PATH: our stub intercepts the
# SAME `mkdir "$PROMOTE_LOCK"` call ast-update.sh itself makes to acquire the
# lock and, right after it really succeeds, pre-creates "acquired" as a
# directory INSIDE it -- deterministic, no timing race against the script.
echo "T7: acquired-stamp write fails -> FAILED (exit 3), lock released, no bypass"
CORPUS7="$WS/c7"; mkdir -p "$CORPUS7"
OUT7="$CORPUS7/graphify-out"

BIN7="$WS/bin7"
make_stub "$BIN7"
REAL_MKDIR="$(command -v mkdir)"
cat > "$BIN7/mkdir" <<STUB
#!/usr/bin/env bash
if [ "\$#" -eq 1 ]; then
  case "\$1" in
    */.promote.lock)
      "$REAL_MKDIR" "\$1" || exit \$?
      "$REAL_MKDIR" "\$1/acquired"
      exit 0
      ;;
  esac
fi
exec "$REAL_MKDIR" "\$@"
STUB
chmod +x "$BIN7/mkdir"
: > "$WS/call.log"
out7=$( PATH="$BIN7:$PATH" bash "$SCRIPT" "$CORPUS7" 2>&1 ); rc7=$?

[ "$rc7" -eq 3 ] && pass "T7 exits 3 (filesystem failure), not 4, not 0" \
  || fail "T7 should exit 3 (got $rc7): $out7"
echo "$out7" | grep -qF "$OUT7/.promote.lock/acquired" && pass "T7 message names the acquired-stamp path" \
  || fail "T7 message should name $OUT7/.promote.lock/acquired: $out7"
echo "$out7" | grep -q "filesystem failure" && pass "T7 message says this is a real filesystem failure" \
  || fail "T7 message should say filesystem failure: $out7"
[ -d "$OUT7/.promote.lock" ] && fail "T7 left a stampless lock directory behind (crashed-holder takeover risk)" \
  || pass "T7 the lock directory was released, nothing left behind"
[ -s "$WS/call.log" ] && fail "T7 graphify was invoked despite the stamp-write failure (bypass!)" \
  || pass "T7 graphify was never invoked"

# --- T8: graphify itself exits 4 -> the wrapper must NEVER surface its own
# reserved exit 4 (benign lock-skip) for a REAL graphify failure (exit-code
# collision) -- stub graphify to exit 4, assert the wrapper
# does not exit 4 and its message does not read as a benign skip.
echo "T8: graphify itself exits 4 -> not reported as this script's benign skip (exit 4)"
CORPUS8="$WS/c8"; mkdir -p "$CORPUS8"
OUT8="$CORPUS8/graphify-out"

BIN8="$WS/bin8"; mkdir -p "$BIN8"
cat > "$BIN8/graphify" <<STUB
#!/usr/bin/env bash
echo "\$\$ \$*" >> "$WS/call.log"
exit 4
STUB
chmod +x "$BIN8/graphify"
: > "$WS/call.log"
out8=$( PATH="$BIN8:$PATH" bash "$SCRIPT" "$CORPUS8" 2>&1 ); rc8=$?

[ "$rc8" -ne 4 ] && pass "T8 does NOT exit 4 when graphify itself exits 4 (got $rc8)" \
  || fail "T8 a real graphify failure must not masquerade as this script's reserved exit 4: $out8"
[ "$rc8" -ne 0 ] && pass "T8 exits non-zero" || fail "T8 should not exit 0: $out8"
echo "$out8" | grep -q "SKIPPED" && fail "T8 message must not read as a benign skip: $out8" \
  || pass "T8 message does not read as a benign skip"
echo "$out8" | grep -qF "graphify update exited 4" && pass "T8 message names graphify's real exit code (4)" \
  || fail "T8 message should name graphify's real exit code: $out8"
[ -s "$WS/call.log" ] && pass "T8 graphify was actually invoked" \
  || fail "T8 setup: graphify stub was never invoked"
[ -d "$OUT8/.promote.lock" ] && fail "T8 the lock directory was left behind after a graphify failure" \
  || pass "T8 the lock directory is released even after a graphify failure"

# --- T9: TOCTOU on the lock mkdir -- the first mkdir fails
# because another holder has the lock, but that holder releases it before
# classification would run; the retry must observe the lock is now free and
# acquire it, NOT report exit 3 (real filesystem failure). Shadow `mkdir` on
# PATH (same technique as T7): on the FIRST call for .promote.lock, pre-
# create the lock dir (simulating a concurrent holder), let the real mkdir
# attempt fail against it, then remove the dir (simulating that holder's
# release) before returning the failure -- exactly the window the fix closes.
# The second call (the wrapper's retry) hits an unshadowed path below and
# succeeds for real.
echo "T9: lock held then released before classification -> retry acquires, NOT exit 3"
CORPUS9="$WS/c9"; mkdir -p "$CORPUS9"
OUT9="$CORPUS9/graphify-out"

BIN9="$WS/bin9"
make_stub "$BIN9"
REAL_MKDIR9="$(command -v mkdir)"
cat > "$BIN9/mkdir" <<STUB
#!/usr/bin/env bash
if [ "\$#" -eq 1 ]; then
  case "\$1" in
    */.promote.lock)
      if [ ! -f "$WS/t9-first-attempt-done" ]; then
        touch "$WS/t9-first-attempt-done"
        "$REAL_MKDIR9" "\$1"
        "$REAL_MKDIR9" "\$1"
        rc=\$?
        rm -rf "\$1"
        exit "\$rc"
      fi
      ;;
  esac
fi
exec "$REAL_MKDIR9" "\$@"
STUB
chmod +x "$BIN9/mkdir"
: > "$WS/call.log"
out9=$( PATH="$BIN9:$PATH" bash "$SCRIPT" "$CORPUS9" 2>&1 ); rc9=$?

[ "$rc9" -ne 3 ] && pass "T9 does NOT exit 3 for a lock released between mkdir failure and classification (got $rc9)" \
  || fail "T9 must not report a benign TOCTOU race as a real filesystem failure (exit 3): $out9"
[ "$rc9" -eq 0 ] && pass "T9 the retry acquired the lock and ran graphify to completion (exit 0)" \
  || fail "T9 should exit 0 once the retry acquires the freed lock (got $rc9): $out9"
grep -qF -- "update $CORPUS9 --force" "$WS/call.log" 2>/dev/null \
  && pass "T9 graphify was invoked after the retry acquired the lock" \
  || fail "T9 graphify was not invoked: $(cat "$WS/call.log" 2>/dev/null)"
[ -d "$OUT9/.promote.lock" ] && fail "T9 the lock directory was left behind after a successful retry+run" \
  || pass "T9 the lock directory is gone after a successful retry+run"

# --- T10: nonexistent CORPUS_ROOT -> FAILED (exit 3), loud, no bypass, no
# stray directory created -- a typoed
# or missing corpus root would be silently accepted (mkdir -p happily
# creates the whole OUT_DIR tree under it), so graphify ran hourly against an
# empty directory while the real corpus's graph went stale unalerted. Must
# fail LOUDLY before creating anything, never fall through to graphify.
echo "T10: nonexistent CORPUS_ROOT -> FAILED (exit 3), no graphify invocation, nothing created"
CORPUS10="$WS/does-not-exist-c10"

BIN10="$WS/bin10"; make_stub "$BIN10"
: > "$WS/call.log"
out10=$( PATH="$BIN10:$PATH" bash "$SCRIPT" "$CORPUS10" 2>&1 ); rc10=$?

[ "$rc10" -eq 3 ] && pass "T10 exits 3 (filesystem failure) for a nonexistent corpus root" \
  || fail "T10 should exit 3 (got $rc10): $out10"
echo "$out10" | grep -qF "$CORPUS10" && pass "T10 message names the missing CORPUS_ROOT path" \
  || fail "T10 message should name $CORPUS10: $out10"
[ -s "$WS/call.log" ] && fail "T10 graphify was invoked despite the missing corpus root (bypass!)" \
  || pass "T10 graphify was never invoked"
[ -e "$CORPUS10" ] && fail "T10 a stray path was created at the bogus corpus root" \
  || pass "T10 no stray directory was created at the bogus corpus root"

# --- T11: a NON-DIRECTORY on the lock path is a permanent
# filesystem conflict, not contention. mkdir fails EEXIST forever, `-d` stays
# false, and OUT_DIR itself remains perfectly writable -- so the writability
# probe that classifies the retry-exhausted case would call this "contention"
# and skip every hour, permanently, under the BENIGN exit code. That is exactly
# the false-benign class exit 3 exists for, and being name-specific it is
# invisible to any probe of a sibling path. ---
echo "T11: a regular file on the lock path -> FAILED (exit 3), never the benign skip"
CORPUS11="$WS/c11"; mkdir -p "$CORPUS11/graphify-out"
: > "$CORPUS11/graphify-out/.promote.lock"          # a FILE where the lock dir belongs

BIN11="$WS/bin11"; make_stub "$BIN11"
: > "$WS/call.log"
out11=$( PATH="$BIN11:$PATH" bash "$SCRIPT" "$CORPUS11" 2>&1 ); rc11=$?

[ "$rc11" -eq 3 ] && pass "T11 exits 3 for a non-directory occupying the lock path" \
  || fail "T11 should exit 3, not $rc11 (4 would mean an hourly permanent silent skip): $out11"
echo "$out11" | grep -qF "NOT a directory" && pass "T11 message names the conflict" \
  || fail "T11 message should say the lock path is not a directory: $out11"
[ -s "$WS/call.log" ] && fail "T11 graphify ran despite an unacquirable lock (bypass!)" \
  || pass "T11 graphify was never invoked"
[ -f "$CORPUS11/graphify-out/.promote.lock" ] && pass "T11 left the conflicting file alone (operator removes it)" \
  || fail "T11 must not delete the conflicting path itself"

# --- T12: a SYMLINK on the lock path. Both variants defeat
# a classifier that does not look at the link itself: one pointing at a real
# directory satisfies `-d` and reads as "held by a semantic refresh", while a
# DANGLING one fails `-e` (which follows the link) and then passes the sibling
# writability probe as "contention". Both would skip forever under the benign
# exit 4 on an hourly worker. Skipped, loudly, where symlinks cannot be created --
# unprivileged Windows without Developer Mode -- mirroring T35's probe/skip
# pattern in test-refresh-graph-map.sh rather than failing for the wrong reason. ---
echo "T12: a symlink on the lock path -> FAILED (exit 3), never the benign skip"
SYMPROBE="$WS/symprobe"; mkdir -p "$SYMPROBE/target"
if ln -s "$SYMPROBE/target" "$SYMPROBE/link" 2>/dev/null && [ -L "$SYMPROBE/link" ]; then
  BIN12="$WS/bin12"; make_stub "$BIN12"
  for variant in dir dangling; do
    CORPUS12="$WS/c12-$variant"; mkdir -p "$CORPUS12/graphify-out"
    if [ "$variant" = "dir" ]; then
      mkdir -p "$CORPUS12/real-lock-target"
      ln -s "$CORPUS12/real-lock-target" "$CORPUS12/graphify-out/.promote.lock"
    else
      ln -s "$CORPUS12/nothing-here-at-all" "$CORPUS12/graphify-out/.promote.lock"
    fi
    : > "$WS/call.log"
    out12=$( PATH="$BIN12:$PATH" bash "$SCRIPT" "$CORPUS12" 2>&1 ); rc12=$?
    [ "$rc12" -eq 3 ] && pass "T12/$variant exits 3 for a symlink on the lock path" \
      || fail "T12/$variant should exit 3, not $rc12 (4 = permanent silent hourly skip): $out12"
    echo "$out12" | grep -qF "SYMLINK" && pass "T12/$variant message names the symlink" \
      || fail "T12/$variant message should name the symlink: $out12"
    [ -s "$WS/call.log" ] && fail "T12/$variant graphify ran despite an unacquirable lock (bypass!)" \
      || pass "T12/$variant graphify was never invoked"
    [ -L "$CORPUS12/graphify-out/.promote.lock" ] && pass "T12/$variant left the symlink alone" \
      || fail "T12/$variant must not delete the conflicting symlink itself"
  done
else
  pass "T12 SKIPPED (this environment cannot create symlinks -- unprivileged Windows without Developer Mode; the classifier is still guarded on POSIX CI)"
fi

# --- T13: the structural worker must refuse the same source
# directories the semantic worker does. Before this, GRAPHIFY_OUT=docs made the two
# workers disagree -- refresh-graph-map.sh refused while this one wrote graph
# artifacts straight into <corpus>/docs. ---
echo "T13: an overridden GRAPHIFY_OUT pointing at source content -> FAILED (exit 3)"
CORPUS13="$WS/c13"; mkdir -p "$CORPUS13/docs"
printf 'real source content\n' > "$CORPUS13/docs/handbook.md"
BIN13="$WS/bin13"; make_stub "$BIN13"
: > "$WS/call.log"
out13=$( PATH="$BIN13:$PATH" GRAPHIFY_OUT="docs" bash "$SCRIPT" "$CORPUS13" 2>&1 ); rc13=$?
[ "$rc13" -eq 3 ] && pass "T13 exits 3 for an override pointing at a source dir" \
  || fail "T13 should exit 3, not $rc13 (4 would read as a benign skip): $out13"
[ -s "$WS/call.log" ] && fail "T13 graphify ran against a source directory (bypass!)" \
  || pass "T13 graphify was never invoked"
[ -f "$CORPUS13/docs/handbook.md" ] && pass "T13 the refused directory's contents are untouched" \
  || fail "T13 must not modify the directory it refuses"

# --- T14: a RELATIVE GRAPHIFY_OUT must be a single
# directory name, exactly as refresh-graph-map.sh requires. `foo/bar` was
# accepted here and refused there, so the two cadence workers would sit on
# different directories with the semantic one failing forever; `../out`
# resolves outside the corpus root altogether. ---
echo "T14: a multi-segment / dot-dot relative GRAPHIFY_OUT -> FAILED (exit 3)"
BIN14="$WS/bin14"; make_stub "$BIN14"
for bad in "foo/bar" "../out"; do
  CORPUS14="$WS/c14-$(printf '%s' "$bad" | tr -c 'A-Za-z0-9' '_')"; mkdir -p "$CORPUS14"
  : > "$WS/call.log"
  out14=$( PATH="$BIN14:$PATH" GRAPHIFY_OUT="$bad" bash "$SCRIPT" "$CORPUS14" 2>&1 ); rc14=$?
  [ "$rc14" -eq 3 ] && pass "T14 '$bad' is refused with exit 3" \
    || fail "T14 '$bad' should exit 3, not $rc14: $out14"
  [ -s "$WS/call.log" ] && fail "T14 '$bad' invoked graphify anyway (bypass!)" \
    || pass "T14 '$bad' never invoked graphify"
done
# The single-name form still works -- the rule must not swallow the legitimate case.
CORPUS14OK="$WS/c14-ok"; mkdir -p "$CORPUS14OK"
out14=$( PATH="$BIN14:$PATH" GRAPHIFY_OUT="graphify-out-feature" bash "$SCRIPT" "$CORPUS14OK" 2>&1 ); rc14=$?
[ "$rc14" -eq 0 ] && [ -d "$CORPUS14OK/graphify-out-feature" ] \
  && pass "T14 a single-name relative override still works" \
  || fail "T14 the single-name form must still be accepted (rc=$rc14): $out14"

# --- T15: graphify runs with GRAPHIFY_NO_AUTO_REFRESH=1 -------
# An unattended hourly graphify run otherwise auto-refreshes the user's
# ~/.claude / ~/.codex / ~/.hermes skill dirs on a version mismatch.
echo "T15: graphify is invoked with GRAPHIFY_NO_AUTO_REFRESH=1"
CORPUS15="$WS/c15"; mkdir -p "$CORPUS15"
BIN15="$WS/bin15"; make_stub "$BIN15"
: > "$WS/env.log"
out15=$( unset GRAPHIFY_NO_AUTO_REFRESH; PATH="$BIN15:$PATH" bash "$SCRIPT" "$CORPUS15" 2>&1 ); rc15=$?
[ "$rc15" -eq 0 ] && grep -qx 'NO_AUTO_REFRESH=1' "$WS/env.log" \
  && pass "T15 graphify saw GRAPHIFY_NO_AUTO_REFRESH=1" \
  || fail "T15 graphify did not see GRAPHIFY_NO_AUTO_REFRESH=1 (rc=$rc15): $(cat "$WS/env.log") $out15"

# --- T16: a semantic node survives an AST topology rebuild ----------------
# Fixture shape copied from the live himmel graph.json (2026-10-16): a
# semantic node, and a semantic edge from the file's AST page node, both
# attached to marketplace/plugins/i-have-adhd/README.md. The stub's `update`
# rewrites graph.json AST-only, as a topology rebuild does.
echo "T16: semantic nodes/edges on a rebuilt file survive graphify update; the guard decision is logged"
CORPUS16="$WS/c16"; OUT16="$CORPUS16/graphify-out"; mkdir -p "$OUT16"
cat > "$OUT16/graph.json" <<'JSON'
{"directed": false, "multigraph": false, "graph": {}, "built_at_commit": "x",
 "nodes": [
  {"id": "marketplace_plugins_i_have_adhd_readme", "label": "i-have-adhd/README.md", "_origin": "ast", "file_type": "document", "node_kind": "page", "source_file": "marketplace/plugins/i-have-adhd/README.md", "source_location": "L1"},
  {"id": "ayghri_i_have_adhd_upstream", "label": "ayghri/i-have-adhd upstream repo", "_origin": "semantic", "file_type": "concept", "source_file": "marketplace/plugins/i-have-adhd/README.md", "source_location": null},
  {"id": "ayghri_second_fact", "label": "second fact", "_origin": "semantic", "file_type": "concept", "source_file": "marketplace/plugins/i-have-adhd/README.md", "source_location": null}],
 "links": [
  {"source": "marketplace_plugins_i_have_adhd_readme", "target": "ayghri_i_have_adhd_upstream", "relation": "cites", "_origin": "semantic", "confidence": "EXTRACTED", "source_file": "marketplace/plugins/i-have-adhd/README.md"}],
 "hyperedges": [
  {"id": "h1", "label": "group", "nodes": ["marketplace_plugins_i_have_adhd_readme", "ayghri_i_have_adhd_upstream", "ayghri_second_fact"], "relation": "participate_in", "_origin": "semantic", "source_file": "marketplace/plugins/i-have-adhd/README.md"}]}
JSON
BIN16="$WS/bin16"; mkdir -p "$BIN16"
cat > "$BIN16/graphify" <<'STUB'
#!/usr/bin/env bash
python3 - "$2" <<'PY'
import json, os, sys
p = os.path.join(sys.argv[1], "graphify-out", "graph.json")
g = json.load(open(p))
g["nodes"] = [n for n in g["nodes"] if n.get("_origin") == "ast"] + [{"id": "new_ast", "label": "n", "_origin": "ast", "file_type": "code", "source_file": "x.sh"}]
g["links"] = [e for e in g["links"] if e.get("_origin") == "ast"]
g["hyperedges"] = []
json.dump(g, open(p, "w"))
PY
exit 0
STUB
chmod +x "$BIN16/graphify"
out16=$( PATH="$BIN16:$PATH" bash "$SCRIPT" "$CORPUS16" 2>&1 ); rc16=$?
ids16=$(python3 -c 'import json,sys;g=json.load(open(sys.argv[1]));print(" ".join(sorted(n["id"] for n in g["nodes"])), len(g["links"]), len(g["hyperedges"]))' "$OUT16/graph.json")
[ "$rc16" -eq 0 ] && pass "T16 exits 0" || fail "T16 should exit 0 (got $rc16): $out16"
[ "$ids16" = "ayghri_i_have_adhd_upstream ayghri_second_fact marketplace_plugins_i_have_adhd_readme new_ast 1 1" ] \
  && pass "T16 both semantic nodes, their edge and the hyperedge survived the rebuild; the new AST node is kept" \
  || fail "T16 graph after rebuild: $ids16"
[ "$(tail -1 "$OUT16/semantic-runs.jsonl" 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin).get("ast_restored_nodes"))' 2>/dev/null)" = "2" ] \
  && pass "T16 the restore is logged in semantic-runs.jsonl" || fail "T16 no restore row: $(cat "$OUT16/semantic-runs.jsonl" 2>/dev/null)"
echo "$out16" | grep -q "restored 2 semantic node" && pass "T16 the restore is announced on stderr" || fail "T16 stderr: $out16"
[ ! -e "$OUT16/.graph.pre-ast.json" ] && pass "T16 no snapshot left behind" || fail "T16 snapshot left: $(ls -A "$OUT16")"

# --- T17: an existing graph that cannot be snapshotted aborts before the rebuild
echo "T17: unreadable graph.json -> FAILED (exit 5), graphify never invoked"
CORPUS17="$WS/c17"; OUT17="$CORPUS17/graphify-out"; mkdir -p "$OUT17"
printf '{"nodes":[],"links":[]}' > "$OUT17/graph.json"; chmod 000 "$OUT17/graph.json"
BIN17="$WS/bin17"; make_stub "$BIN17"; : > "$WS/call.log"
out17=$( PATH="$BIN17:$PATH" bash "$SCRIPT" "$CORPUS17" 2>&1 ); rc17=$?
chmod 600 "$OUT17/graph.json"
if [ "$(id -u)" -eq 0 ]; then pass "T17 skipped (root reads any file)"
else
  [ "$rc17" -eq 5 ] && pass "T17 exits 5" || fail "T17 should exit 5 (got $rc17): $out17"
  [ -s "$WS/call.log" ] && fail "T17 graphify ran without a snapshot" || pass "T17 graphify never invoked"
fi

# --- T18: graphify fails after rewriting graph.json -> the prior graph comes back
echo "T18: failed rebuild that clobbered graph.json -> exit 5, original graph restored"
CORPUS18="$WS/c18"; OUT18="$CORPUS18/graphify-out"; mkdir -p "$OUT18"
printf '{"nodes":[{"id":"keep"}],"links":[]}' > "$OUT18/graph.json"
BIN18="$WS/bin18"; mkdir -p "$BIN18"
cat > "$BIN18/graphify" <<STUB
#!/usr/bin/env bash
printf 'torn' > "$OUT18/graph.json"
exit 7
STUB
chmod +x "$BIN18/graphify"
out18=$( PATH="$BIN18:$PATH" bash "$SCRIPT" "$CORPUS18" 2>&1 ); rc18=$?
[ "$rc18" -eq 5 ] && pass "T18 exits 5" || fail "T18 should exit 5 (got $rc18): $out18"
grep -q '"keep"' "$OUT18/graph.json" && pass "T18 original graph.json restored" || fail "T18 graph.json: $(cat "$OUT18/graph.json")"
[ ! -e "$OUT18/.graph.pre-ast.json" ] && pass "T18 no snapshot left behind" || fail "T18 snapshot left"

# --- T19: a rebuild the restore cannot repair keeps the snapshot
echo "T19: rebuild succeeds but restore fails -> exit 5, pre-rebuild graph kept"
CORPUS19="$WS/c19"; OUT19="$CORPUS19/graphify-out"; mkdir -p "$OUT19"
printf '{"nodes":[{"id":"keep19"}],"links":[]}' > "$OUT19/graph.json"
BIN19="$WS/bin19"; mkdir -p "$BIN19"
cat > "$BIN19/graphify" <<STUB
#!/usr/bin/env bash
printf 'torn' > "$OUT19/graph.json"
exit 0
STUB
chmod +x "$BIN19/graphify"
out19=$( PATH="$BIN19:$PATH" bash "$SCRIPT" "$CORPUS19" 2>&1 ); rc19=$?
[ "$rc19" -eq 5 ] && pass "T19 exits 5" || fail "T19 should exit 5 (got $rc19): $out19"
grep -q '"keep19"' "$OUT19/graph.pre-ast.kept.json" 2>/dev/null && pass "T19 pre-rebuild graph kept" || fail "T19 nothing kept: $(ls -A "$OUT19")"
echo "$out19" | grep -q "graph.pre-ast.kept.json" && pass "T19 stderr names the kept file" || fail "T19 stderr: $out19"

# --- T20: the hourly rebuild keeps the shell sourcing edges
echo "T20: graphify update rewrites graph.json -> the harden re-adds the sources edge"
CORPUS20="$WS/c20"; OUT20="$CORPUS20/graphify-out"; mkdir -p "$CORPUS20/a"
cat > "$CORPUS20/a/caller.sh" <<'SH'
#!/usr/bin/env bash
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
SH
printf '#!/usr/bin/env bash\n' > "$CORPUS20/a/lib.sh"
BIN20="$WS/bin20"; mkdir -p "$BIN20"
cat > "$BIN20/graphify" <<STUB
#!/usr/bin/env bash
mkdir -p "$OUT20"
cat > "$OUT20/graph.json" <<'JSON'
{"directed": false, "multigraph": false, "graph": {}, "hyperedges": [], "links": [],
 "nodes": [
  {"id": "a_caller_sh", "label": "caller.sh", "source_file": "a/caller.sh", "file_type": "code", "source_location": "L1", "metadata": {"language": "bash", "kind": "file"}},
  {"id": "a_lib_sh", "label": "lib.sh", "source_file": "a/lib.sh", "file_type": "code", "source_location": "L1", "metadata": {"language": "bash", "kind": "file"}}]}
JSON
exit 0
STUB
chmod +x "$BIN20/graphify"
out20=$( PATH="$BIN20:$PATH" bash "$SCRIPT" "$CORPUS20" 2>&1 ); rc20=$?
[ "$rc20" -eq 0 ] && pass "T20 exits 0" || fail "T20 should exit 0 (got $rc20): $out20"
python3 -c 'import json,sys;g=json.load(open(sys.argv[1]));sys.exit(0 if any(e["relation"]=="sources" and e["source"]=="a_caller_sh" and e["target"]=="a_lib_sh" for e in g["links"]) else 1)' "$OUT20/graph.json" \
  && pass "T20 the rebuilt graph holds the caller to lib sources edge" || fail "T20 no sources edge after the tick: $(cat "$OUT20/graph.json" 2>&1)"
[ ! -e "$OUT20/.promote.lock" ] && pass "T20 the lock is released" || fail "T20 lock left behind"

# --- T21: a harden that fails (graph.json is not JSON) does not fail the tick
echo "T21: harden failure -> WARN, the tick still exits 0"
CORPUS21="$WS/c21"; OUT21="$CORPUS21/graphify-out"; mkdir -p "$CORPUS21"
BIN21="$WS/bin21"; mkdir -p "$BIN21"
cat > "$BIN21/graphify" <<STUB
#!/usr/bin/env bash
mkdir -p "$OUT21"
printf 'not json' > "$OUT21/graph.json"
exit 0
STUB
chmod +x "$BIN21/graphify"
out21=$( PATH="$BIN21:$PATH" bash "$SCRIPT" "$CORPUS21" 2>&1 ); rc21=$?
[ "$rc21" -eq 0 ] && pass "T21 exits 0 despite the harden failing" || fail "T21 should exit 0 (got $rc21): $out21"
echo "$out21" | grep -q "WARN harden-graph.py failed" && pass "T21 the failure is a WARN on stderr" || fail "T21 no WARN: $out21"
[ ! -e "$OUT21/.promote.lock" ] && pass "T21 the lock is released" || fail "T21 lock left behind"

# --- T22: a live worker keeps a heartbeat in the lock so a
# refresh does not judge a long AST run stale; a killed worker's heartbeat
# stops, and a clean exit leaves no heartbeat process behind.
echo "T22: heartbeat advances while the worker runs and stops when it dies"
CORPUS22="$WS/c22"; mkdir -p "$CORPUS22"
OUT22="$CORPUS22/graphify-out"
BIN22="$WS/bin22"; make_stub "$BIN22" 6
GRAPHIFY_PROMOTE_LOCK_HEARTBEAT_SECONDS=1 PATH="$BIN22:$PATH" bash "$SCRIPT" "$CORPUS22" > "$WS/t22.out" 2> "$WS/t22.err" &
PID22=$!
i=0
while [ ! -d "$OUT22/.promote.lock" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
sleep 3
hb1=$(cat "$OUT22/.promote.lock/heartbeat" 2>/dev/null || echo "")
acq22=$(cat "$OUT22/.promote.lock/acquired" 2>/dev/null || echo "")
case "$hb1" in
  ''|*[!0-9]*) fail "T22 no numeric heartbeat in the held lock: '$hb1'" ;;
  *) [ "$hb1" -gt "$acq22" ] && pass "T22 heartbeat is newer than the acquired stamp mid-run" \
       || fail "T22 heartbeat $hb1 not newer than acquired $acq22" ;;
esac
sleep 2
hb2=$(cat "$OUT22/.promote.lock/heartbeat" 2>/dev/null || echo "")
[ -n "$hb2" ] && [ -n "$hb1" ] && [ "$hb2" -gt "$hb1" ] && pass "T22 heartbeat keeps advancing" || fail "T22 heartbeat did not advance ($hb1 -> $hb2)"
wait "$PID22"; rc22=$?
[ "$rc22" -eq 0 ] && pass "T22 worker exits 0" || fail "T22 should exit 0 (got $rc22): $(cat "$WS/t22.err")"
[ ! -e "$OUT22/.promote.lock" ] && pass "T22 lock released with its heartbeat" || fail "T22 lock left behind"

CORPUS22B="$WS/c22b"; mkdir -p "$CORPUS22B"
OUT22B="$CORPUS22B/graphify-out"
GRAPHIFY_PROMOTE_LOCK_HEARTBEAT_SECONDS=1 PATH="$BIN22:$PATH" bash "$SCRIPT" "$CORPUS22B" > /dev/null 2>&1 &
PID22B=$!
i=0
while [ ! -f "$OUT22B/.promote.lock/heartbeat" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
kill -9 "$PID22B" 2>/dev/null
wait "$PID22B" 2>/dev/null
sleep 3
hbk1=$(cat "$OUT22B/.promote.lock/heartbeat" 2>/dev/null || echo "")
sleep 3
hbk2=$(cat "$OUT22B/.promote.lock/heartbeat" 2>/dev/null || echo "")
[ -n "$hbk1" ] && [ "$hbk1" = "$hbk2" ] && pass "T22 a killed worker's heartbeat stops advancing" \
  || fail "T22 heartbeat kept advancing after the worker was killed ($hbk1 -> $hbk2)"

echo "T23: graphify runs niced (>= 15) with at most 8 extraction workers"
BIN23="$WS/bin23"; mkdir -p "$BIN23"
cat > "$BIN23/graphify" <<STUB
#!/usr/bin/env bash
echo "nice=\$(ps -o nice= -p \$\$ | tr -d ' ') workers=\${GRAPHIFY_MAX_WORKERS-unset} io=\$(command -v ionice >/dev/null 2>&1 && ionice -p \$\$ || echo none)" > "$WS/prio.log"
exit 0
STUB
chmod +x "$BIN23/graphify"
run23() {
  local c="$WS/c23$1"; shift
  mkdir -p "$c"; : > "$WS/prio.log"
  out23=$( env "$@" PATH="$BIN23:$PATH" bash "$SCRIPT" "$c" 2>&1 ); rc23=$?
  ni23=$(sed -n 's/^nice=\([0-9-]*\) .*/\1/p' "$WS/prio.log")
  wk23=$(sed -n 's/.* workers=\([^ ]*\) .*/\1/p' "$WS/prio.log")
}
run23 a -u GRAPHIFY_MAX_WORKERS
[ "$rc23" -eq 0 ] && [ -n "$ni23" ] && [ "$ni23" -ge 15 ] && pass "T23 graphify runs at nice $ni23" \
  || fail "T23 graphify should run at nice 15 or higher (rc=$rc23 nice=$ni23): $out23"
[ "$wk23" = 8 ] && pass "T23 default worker cap is 8" || fail "T23 workers should be 8, got '$wk23'"
if command -v ionice >/dev/null 2>&1; then
  grep -q 'io=idle' "$WS/prio.log" && pass "T23 graphify runs in the idle I/O class" \
    || fail "T23 expected idle I/O class: $(cat "$WS/prio.log")"
fi
run23 b GRAPHIFY_MAX_WORKERS=32
[ "$wk23" = 8 ] && pass "T23 a larger preset is capped at 8" || fail "T23 preset 32 should cap to 8, got '$wk23'"
run23 c GRAPHIFY_MAX_WORKERS=2
[ "$wk23" = 2 ] && pass "T23 a smaller preset is kept" || fail "T23 preset 2 should stay 2, got '$wk23'"
BSD23="$WS/bsd23"; mkdir -p "$BSD23"
cat > "$BSD23/nice" <<STUB
#!/usr/bin/env bash
[ "\$#" -gt 0 ] || { echo "usage: nice [-n increment] utility [argument ...]" >&2; exit 125; }
exec "$(command -v nice)" "\$@"
STUB
chmod +x "$BSD23/nice"
mkdir -p "$WS/c23d"
out23=$( PATH="$BSD23:$BIN23:$PATH" bash "$SCRIPT" "$WS/c23d" 2>&1 ); rc23=$?
[ "$rc23" -eq 0 ] && pass "T23 a BSD nice (no bare form) does not stop the rebuild" \
  || fail "T23 BSD nice (rc=$rc23): $out23"

echo "T24: incremental by default; one forced run per 24 h per corpus"
CORPUS24="$WS/c24"; OUT24="$CORPUS24/graphify-out"; mkdir -p "$CORPUS24"
STAMP24="$OUT24/.ast-forced-at"
BIN24="$WS/bin24"; make_stub "$BIN24"
run24() { : > "$WS/call.log"; out24=$( PATH="$BIN24:$PATH" bash "$SCRIPT" "$CORPUS24" 2>&1 ); rc24=$?; }
forced24() { grep -qF -- "update $CORPUS24 --force" "$WS/call.log"; }
plain24() { grep -q -- "update $CORPUS24\$" "$WS/call.log"; }

run24
[ "$rc24" -eq 0 ] && forced24 && [ -s "$STAMP24" ] && pass "T24a no stamp -> forced, stamp written" \
  || fail "T24a (rc=$rc24) call=$(cat "$WS/call.log") stamp=$(cat "$STAMP24" 2>/dev/null)"
fresh24=$(( $(date -u +%s) - 3600 )); mkdir -p "$OUT24"; printf '%s\n' "$fresh24" > "$STAMP24"
run24
[ "$rc24" -eq 0 ] && plain24 && [ "$(cat "$STAMP24")" = "$fresh24" ] \
  && pass "T24b a fresh stamp -> update without --force (graphify extracts only changed files), stamp kept" \
  || fail "T24b (rc=$rc24) call=$(cat "$WS/call.log") stamp=$(cat "$STAMP24" 2>/dev/null)"
stale24=$(( $(date -u +%s) - 90000 )); printf '%s\n' "$stale24" > "$STAMP24"
run24
[ "$rc24" -eq 0 ] && forced24 && [ "$(cat "$STAMP24")" -gt "$((stale24 + 86400))" ] 2>/dev/null \
  && pass "T24c a stale stamp -> forced once, stamp refreshed" \
  || fail "T24c (rc=$rc24) call=$(cat "$WS/call.log") stamp=$(cat "$STAMP24" 2>/dev/null)"
run24
plain24 && pass "T24c the next run is incremental again" || fail "T24c second run: $(cat "$WS/call.log")"
printf 'garbage\n' > "$STAMP24"
run24
forced24 && pass "T24d an unreadable stamp -> forced" || fail "T24d call=$(cat "$WS/call.log")"

cat > "$BIN24/graphify" <<STUB
#!/usr/bin/env bash
echo "\$\$ \$*" >> "$WS/call.log"
echo "[graphify] WARNING: new graph has 1 nodes but existing graph.json has 2. Refusing to overwrite" >&2
exit 1
STUB
printf '%s\n' "$(date -u +%s)" > "$STAMP24"
run24
[ "$rc24" -eq 5 ] && plain24 && grep -q "Refusing to overwrite" <<<"$out24" \
  && pass "T24e a refused shrink on the plain path exits 5 (the cadence alerts) and shows the refusal" \
  || fail "T24e (rc=$rc24) call=$(cat "$WS/call.log"): $out24"
printf '%s\n' "$stale24" > "$STAMP24"
run24
[ "$rc24" -eq 5 ] && forced24 && [ "$(cat "$STAMP24")" = "$stale24" ] \
  && pass "T24f a failed forced run keeps the old stamp, so the next run forces again" \
  || fail "T24f (rc=$rc24) stamp=$(cat "$STAMP24" 2>/dev/null)"

echo "T25: rebuild from another checkout evicts deleted nodes even when the caller has matching files"
CALLER25="$WS/checkout"
CORPUS25="$CALLER25/corpus 25"
OUT25="$CORPUS25/graphify-out"
BIN25="$WS/bin25"
mkdir -p "$OUT25" "$BIN25/fallback" "$WS/corpus 25" &&
  touch "$CALLER25/deleted.sh" "$CALLER25/kept.sh" "$CORPUS25/deleted.sh" "$CORPUS25/kept.sh" &&
  cat > "$OUT25/graph.json" <<'JSON' || { fail "T25 could not create fixture"; exit 1; }
{"nodes":[{"id":"deleted","source_file":"deleted.sh"},{"id":"kept","source_file":"kept.sh"}],"links":[]}
JSON
cat > "$BIN25/graphify" <<'STUB' || { fail "T25 could not create Graphify stub"; exit 1; }
#!/usr/bin/env bash
[ "${1:-}" = update ] || exit 64
python3 - "$2/graphify-out/graph.json" <<'PY'
import json
import os
import sys

path = sys.argv[1]
with open(path) as f:
    graph = json.load(f)
graph["nodes"] = [node for node in graph["nodes"] if os.path.isfile(node["source_file"])]
with open(path, "w") as f:
    json.dump(graph, f)
print(len(graph["nodes"]))
PY
STUB
printf '#!/usr/bin/env bash\nexit 99\n' > "$BIN25/fallback/graphify" &&
  chmod +x "$BIN25/graphify" "$BIN25/fallback/graphify" &&
  rm "$CORPUS25/deleted.sh" || { fail "T25 could not finish fixture setup"; exit 1; }
if [ ! -f "$CALLER25/deleted.sh" ] || [ -e "$CORPUS25/deleted.sh" ]; then
  fail "T25 expected deleted.sh in the caller and absent from the corpus"
  exit 1
fi
out25=$(cd "$CALLER25" && CDPATH="$WS" PATH="../bin25:$BIN25/fallback:$PATH" bash "$SCRIPT" "corpus 25" 2>&1); rc25=$?
n25=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["nodes"]))' "$OUT25/graph.json")
[ "$rc25" -eq 0 ] && [ "$n25" -eq 1 ] && pass "T25 deleted source evicted (2 -> $n25 nodes)" \
  || fail "T25 expected 2 -> 1 nodes after deletion, got 2 -> $n25 (exit $rc25): $out25"
grep -Eq '"id":[[:space:]]*"kept"' "$OUT25/graph.json" && pass "T25 surviving node kept" \
  || fail "T25 expected the kept node in graph.json"

echo "T26: an incremental run over a graph carrying restored semantic nodes is not refused"
CORPUS26="$WS/c26"; OUT26="$CORPUS26/graphify-out"; mkdir -p "$OUT26"
touch "$CORPUS26/a.sh" "$CORPUS26/b.sh" "$CORPUS26/doc.md"
printf '%s\n' "$(date -u +%s)" > "$OUT26/.ast-forced-at"
cat > "$OUT26/graph.json" <<'JSON'
{"nodes":[
 {"id":"a1","_origin":"ast","source_file":"a.sh","community":0},
 {"id":"s_kept","_origin":"semantic","source_file":"doc.md","community":0},
 {"id":"s_restored","_origin":"semantic","source_file":"doc.md","label":"stub","_restored":true},
 {"id":"s_restored2","_origin":"semantic","source_file":"doc.md","label":"stub2","_restored":true}],
 "links":[{"source":"s_restored","target":"a1","_origin":"semantic","relation":"mentions"}],
 "hyperedges":[]}
JSON
BIN26="$WS/bin26"; mkdir -p "$BIN26"
cat > "$BIN26/graphify" <<'STUB'
#!/usr/bin/env bash
python3 - "$2" <<'PY'
import json, os, sys
p = os.path.join(sys.argv[1], "graphify-out", "graph.json")
g = json.load(open(p))
cand = [n for n in g["nodes"] if "community" in n] + [{"id": "a2", "_origin": "ast", "source_file": "b.sh", "community": 0}]
ids = {n["id"] for n in cand}
lost = [n for n in g["nodes"] if n["id"] not in ids and n.get("source_file") != "b.sh"]
if len(cand) < len(g["nodes"]) and lost:
    print(f"[graphify] WARNING: new graph has {len(cand)} nodes but existing graph.json has {len(g['nodes'])}. Refusing to overwrite", file=sys.stderr)
    sys.exit(1)
g["nodes"] = cand
g["links"] = [e for e in g["links"] if e["source"] in ids and e["target"] in ids]
json.dump(g, open(p, "w"))
PY
STUB
chmod +x "$BIN26/graphify"
cp "$OUT26/graph.json" "$WS/graph26.orig"
out26=$( PATH="$BIN26:$PATH" bash "$SCRIPT" "$CORPUS26" 2>&1 ); rc26=$?
ids26=$(python3 -c 'import json,sys;g=json.load(open(sys.argv[1]));print(" ".join(sorted(n["id"] for n in g["nodes"])), len(g["links"]))' "$OUT26/graph.json")
[ "$rc26" -eq 0 ] && pass "T26 the incremental run is not refused" || fail "T26 (rc=$rc26): $out26"
[ "$ids26" = "a1 a2 s_kept s_restored s_restored2 1" ] \
  && pass "T26 the restored nodes and their edge are back after the rebuild" || fail "T26 graph: $ids26"
grep -qF "set aside 2 restored semantic node(s)" <<<"$out26" \
  && pass "T26 only the two nodes restore put back are set aside" || fail "T26 set-aside count: $out26"

echo "T26b: a rebuild that really loses a node graphify wrote is still refused"
CORPUS26B="$WS/c26b"; OUT26B="$CORPUS26B/graphify-out"; BIN26B="$WS/bin26b"; mkdir -p "$OUT26B" "$BIN26B"
touch "$CORPUS26B/a.sh" "$CORPUS26B/b.sh" "$CORPUS26B/doc.md"
printf '%s\n' "$(date -u +%s)" > "$OUT26B/.ast-forced-at"
cp "$WS/graph26.orig" "$OUT26B/graph.json"
cat > "$BIN26B/graphify" <<'STUB'
#!/usr/bin/env bash
python3 - "$2" <<'PY'
import json, os, sys
g = json.load(open(os.path.join(sys.argv[1], "graphify-out", "graph.json")))
cand = [n for n in g["nodes"] if "community" in n and n["id"] != "a1"]
if len(cand) < len(g["nodes"]):
    print(f"[graphify] WARNING: new graph has {len(cand)} nodes but existing graph.json has {len(g['nodes'])}. Refusing to overwrite", file=sys.stderr)
    sys.exit(1)
PY
STUB
chmod +x "$BIN26B/graphify"
out26b=$( PATH="$BIN26B:$PATH" bash "$SCRIPT" "$CORPUS26B" 2>&1 ); rc26b=$?
left26b=$(find "$OUT26B" -name '*pre-ast*'); find26b=$?
[ "$find26b" -eq 0 ] && [ "$rc26b" -eq 5 ] &&grep -q "Refusing to overwrite" <<<"$out26b" && cmp -s "$OUT26B/graph.json" "$WS/graph26.orig" && [ -z "$left26b" ] \
  && pass "T26b the real loss is refused, graph.json is byte-equal and no snapshot is left" \
  || fail "T26b (rc=$rc26b) left=$left26b: $out26b"

echo "T27: a killed rebuild's leftover snapshot gives the set-aside nodes back on the next run"
CORPUS27="$WS/c27"; OUT27="$CORPUS27/graphify-out"; mkdir -p "$OUT27"
touch "$CORPUS27/a.sh" "$CORPUS27/b.sh" "$CORPUS27/doc.md"
printf '%s\n' "$(date -u +%s)" > "$OUT27/.ast-forced-at"
cat > "$OUT27/.graph.pre-ast.json" <<'JSON'
{"nodes":[
 {"id":"a1","_origin":"ast","source_file":"a.sh","community":0},
 {"id":"s_restored","_origin":"semantic","source_file":"doc.md","label":"stub"}],
 "links":[{"source":"s_restored","target":"a1","_origin":"semantic","relation":"mentions"}],
 "hyperedges":[]}
JSON
printf '%s\n' '{"nodes":[{"id":"a1","_origin":"ast","source_file":"a.sh","community":0}],"links":[],"hyperedges":[]}' > "$OUT27/graph.json"
out27=$( PATH="$BIN26:$PATH" bash "$SCRIPT" "$CORPUS27" 2>&1 ); rc27=$?
ids27=$(python3 -c 'import json,sys;g=json.load(open(sys.argv[1]));print(" ".join(sorted(n["id"] for n in g["nodes"])), len(g["links"]))' "$OUT27/graph.json")
[ "$rc27" -eq 0 ] && [ "$ids27" = "a1 a2 s_restored 1" ] && [ ! -e "$OUT27/.graph.pre-ast.json" ] \
  && pass "T27 the set-aside node and its edge came back, leftover removed" || fail "T27 (rc=$rc27) graph: $ids27 :: $out27"
printf 'not json\n' > "$OUT27/.graph.pre-ast.json"
cp "$OUT27/graph.json" "$WS/graph27.before"
out27=$( PATH="$BIN26:$PATH" bash "$SCRIPT" "$CORPUS27" 2>&1 ); rc27=$?
[ "$rc27" -eq 5 ] && [ -f "$OUT27/.graph.pre-ast.json" ] && cmp -s "$OUT27/graph.json" "$WS/graph27.before" \
  && pass "T27b an unrestorable leftover exits 5, keeps it and leaves graph.json alone" || fail "T27b (rc=$rc27): $out27"
rm -f "$OUT27/.graph.pre-ast.json"
printf 'not json\n' > "$OUT27/graph.json"
out27=$( PATH="$BIN26:$PATH" bash "$SCRIPT" "$CORPUS27" 2>&1 ); rc27=$?
[ "$rc27" -eq 5 ] && [ "$(cat "$OUT27/graph.json")" = "not json" ] && grep -q "could not set aside" <<<"$out27" \
  && pass "T27c a failed set-aside exits 5 with graph.json as it was" || fail "T27c (rc=$rc27): $out27"

echo "T28: a run killed while copying the snapshot does not block the next run"
CORPUS28="$WS/c28"; OUT28="$CORPUS28/graphify-out"; BIN28="$WS/bin28"; mkdir -p "$OUT28" "$BIN28"
touch "$CORPUS28/a.sh" "$CORPUS28/b.sh"
printf '%s\n' "$(date -u +%s)" > "$OUT28/.ast-forced-at"
printf '%s\n' '{"nodes":[{"id":"a1","_origin":"ast","source_file":"a.sh","community":0}],"links":[]}' > "$OUT28/graph.json"
cat > "$BIN28/cp" <<'STUB'
#!/usr/bin/env bash
printf '{"nodes":[' > "$2"
kill -9 "$PPID"
STUB
chmod +x "$BIN28/cp"
PATH="$BIN28:$BIN26:$PATH" bash "$SCRIPT" "$CORPUS28" >/dev/null 2>&1; killed28=$?
[ "$killed28" -eq 137 ] && [ "$(cat "$OUT28/.graph.pre-ast.json.tmp" 2>/dev/null)" = '{"nodes":[' ] && [ ! -e "$OUT28/.graph.pre-ast.json" ] \
  && pass "T28 the killed copy leaves only a partial temp file" || fail "T28 kill setup (rc=$killed28): $(ls -A "$OUT28")"
rm -rf "$OUT28/.promote.lock"
out28=$( PATH="$BIN26:$PATH" bash "$SCRIPT" "$CORPUS28" 2>&1 ); rc28=$?
[ "$rc28" -eq 0 ] && pass "T28 the run after a killed copy succeeds" || fail "T28 (rc=$rc28): $out28"

printf 'not json\n' > "$OUT28/graph.json"
rm -f "$BIN28/cp" "$OUT28/.graph.pre-ast.json"
# shellcheck disable=SC2016  # the stub's own $3 and $@ must reach the file unexpanded
printf '#!/usr/bin/env bash\ncase "$3" in */graph.json) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v mv)" > "$BIN28/mv"
chmod +x "$BIN28/mv"
out28=$( PATH="$BIN28:$BIN26:$PATH" bash "$SCRIPT" "$CORPUS28" 2>&1 ); rc28=$?
[ "$rc28" -eq 5 ] && grep -q "could not set aside" <<<"$out28" && grep -qF "kept at $OUT28/.graph.pre-ast.json" <<<"$out28" && ! grep -q "left as it was" <<<"$out28" && [ "$(cat "$OUT28/.graph.pre-ast.json" 2>/dev/null)" = "not json" ] \
  && pass "T28b a failed put-back after a failed set-aside names the kept snapshot" || fail "T28b (rc=$rc28): $out28"

echo "T29: a community-less node a --no-cluster semantic merge added reaches graphify and gets a community"
CORPUS29="$WS/c29"; OUT29="$CORPUS29/graphify-out"; BIN29="$WS/bin29"; mkdir -p "$OUT29" "$BIN29"
touch "$CORPUS29/a.sh" "$CORPUS29/doc.md"
printf '%s\n' "$(date -u +%s)" > "$OUT29/.ast-forced-at"
printf '%s\n' '{"nodes":[{"id":"a1","_origin":"ast","source_file":"a.sh","community":0},{"id":"s_merged","_origin":"semantic","source_file":"doc.md"}],"links":[]}' > "$OUT29/graph.json"
cat > "$BIN29/graphify" <<'STUB'
#!/usr/bin/env bash
python3 - "$2" <<'PY'
import json, os, sys
p = os.path.join(sys.argv[1], "graphify-out", "graph.json")
g = json.load(open(p))
for n in g["nodes"]:
    n["community"] = 7
g["nodes"].append({"id": "s_back", "_origin": "semantic", "source_file": "doc.md", "community": 7, "_restored": True})
json.dump(g, open(p, "w"))
PY
STUB
chmod +x "$BIN29/graphify"
out29=$( PATH="$BIN29:$PATH" bash "$SCRIPT" "$CORPUS29" 2>&1 ); rc29=$?
nodes29=$(python3 -c 'import json,sys;g=json.load(open(sys.argv[1]));print(" ".join("%s:%s:%s" % (n["id"], n.get("community"), "stamped" if "_restored" in n else "plain") for n in sorted(g["nodes"], key=lambda n: n["id"])))' "$OUT29/graph.json")
[ "$rc29" -eq 0 ] && grep -qF "s_merged:7:plain" <<<"$nodes29" \
  && pass "T29 the merged node was clustered" || fail "T29 (rc=$rc29) nodes: $nodes29 :: $out29"
grep -qF "s_back:7:plain" <<<"$nodes29" \
  && pass "T29 a node that comes out of the clustered pass loses its stamp" || fail "T29 stamp: $nodes29"

echo "T30: a node a full rebuild drops is stamped by restore and set aside on the next incremental run"
CORPUS30="$WS/c30"; OUT30="$CORPUS30/graphify-out"; BIN30="$WS/bin30"; mkdir -p "$OUT30" "$BIN30"
touch "$CORPUS30/a.sh" "$CORPUS30/b.sh" "$CORPUS30/doc.md"
printf '%s\n' "$(date -u +%s)" > "$OUT30/.ast-forced-at"
printf '%s\n' '{"nodes":[{"id":"a1","_origin":"ast","source_file":"a.sh","community":0},{"id":"s_dropped","_origin":"semantic","source_file":"doc.md"}],"links":[]}' > "$OUT30/graph.json"
cat > "$BIN30/graphify" <<'STUB'
#!/usr/bin/env bash
python3 - "$2" <<'PY'
import json, os, sys
p = os.path.join(sys.argv[1], "graphify-out", "graph.json")
g = json.load(open(p))
g["nodes"] = [n for n in g["nodes"] if n["id"] != "s_dropped"]
json.dump(g, open(p, "w"))
PY
STUB
chmod +x "$BIN30/graphify"
PATH="$BIN30:$PATH" bash "$SCRIPT" "$CORPUS30" >/dev/null 2>&1; rc30a=$?
out30=$( PATH="$BIN26:$PATH" bash "$SCRIPT" "$CORPUS30" 2>&1 ); rc30=$?
[ "$rc30a" -eq 0 ] && [ "$rc30" -eq 0 ] && grep -qF "set aside 1 restored semantic node(s)" <<<"$out30" && grep -qF '"s_dropped"' "$OUT30/graph.json" \
  && pass "T30 the dropped node is back, stamped, and the next run is not refused" || fail "T30 (rc=$rc30a/$rc30): $out30"

echo "T31: a semantic reference stub whose id the AST pass also mints is set aside, so graphify's provenance guard does not refuse"
CORPUS31="$WS/c31"; OUT31="$CORPUS31/graphify-out"; BIN31="$WS/bin31"; mkdir -p "$OUT31" "$BIN31"
touch "$CORPUS31/a.sh" "$CORPUS31/doc.md"
printf '%s\n' "$(date -u +%s)" > "$OUT31/.ast-forced-at"
cat > "$OUT31/graph.json" <<'JSON'
{"nodes":[
 {"id":"a1","_origin":"ast","source_file":"a.sh","community":0},
 {"id":"docs_setup_codex_hooks","label":".codex/hooks.json","_origin":"semantic","source_file":"doc.md","metadata":{"graphify_reference_stub":true}},
 {"id":"ref_other","label":"other.json","_origin":"semantic","source_file":"doc.md","metadata":{"graphify_reference_stub":true}},
 {"id":"s_kept","_origin":"semantic","source_file":"doc.md","community":0,"metadata":{"note":"real"}}],
 "links":[{"source":"a1","target":"docs_setup_codex_hooks","_origin":"semantic","relation":"references"}],
 "hyperedges":[]}
JSON
cat > "$BIN31/graphify" <<'STUB'
#!/usr/bin/env bash
python3 - "$2" <<'PY'
import json, os, sys
p = os.path.join(sys.argv[1], "graphify-out", "graph.json")
g = json.load(open(p))
fresh = {"id": "docs_setup_codex_hooks", "label": ".codex/hooks.json", "_origin": "ast", "source_file": ".codex/hooks.json", "community": 0}
new = [n for n in g["nodes"] if n["id"] != fresh["id"]] + [fresh]
by_id = {n["id"]: n for n in new}
stripped = [o["id"] for o in g["nodes"] if o.get("_origin") == "semantic" and o.get("metadata")
            and not by_id.get(o["id"], {"metadata": 1}).get("metadata")]
if stripped:
    print("[graphify] WARNING: Refusing to overwrite — saved semantic provenance field(s) stripped from %d node(s): %s." % (len(stripped), ", ".join(stripped)), file=sys.stderr)
    sys.exit(1)
g["nodes"] = new
json.dump(g, open(p, "w"))
PY
STUB
chmod +x "$BIN31/graphify"
out31=$( PATH="$BIN31:$PATH" bash "$SCRIPT" "$CORPUS31" 2>&1 ); rc31=$?
nodes31=$(python3 -c 'import json,sys;g=json.load(open(sys.argv[1]));print(" ".join("%s:%s:%s" % (n["id"], n.get("_origin"), "stamped" if n.get("_restored") else "plain") for n in sorted(g["nodes"], key=lambda n: n["id"])), " ".join("%s>%s:%s:%s" % (e["source"], e["target"], e.get("_origin"), e.get("relation")) for e in g["links"]))' "$OUT31/graph.json")
[ "$rc31" -eq 0 ] && ! grep -q "provenance field" <<<"$out31" \
  && pass "T31 the run exits 0 and graphify does not refuse" || fail "T31 (rc=$rc31): $out31"
[ "$nodes31" = "a1:ast:plain docs_setup_codex_hooks:ast:plain ref_other:semantic:stamped s_kept:semantic:plain a1>docs_setup_codex_hooks:semantic:references" ] \
  && pass "T31 the AST twin stands with the stub's edge, the other stub comes back stamped, the plain semantic node is untouched" \
  || fail "T31 graph: $nodes31"
grep -qF "set aside 0 restored semantic node(s) and 2 reference stub(s)" <<<"$out31" \
  && pass "T31 both reference stubs, and only they, are set aside" || fail "T31 set-aside: $out31"

if [ "$FAILS" -ne 0 ]; then echo "$FAILS FAILURES"; exit 1; fi
echo "ALL PASS"
