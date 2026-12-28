#!/usr/bin/env bash
# Promise: a suite fixture that is not one absolute line under its own temp root, or whose git common dir is outside it, never reaches worktree.sh.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/testlib-fixture-root-guard.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/testlib-fixture-root-guard.sh"

PASS=0
FAIL=0
export FRG_CHECK_HOME=0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -lt 2 ] || printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }

# shellcheck source=lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/himmel-tmp.sh" || exit 1
root_dir=$(himmel_tmp_mkdir frg) || exit 1
outside_dir=""
trap 'rm -rf "$root_dir" "$outside_dir"' EXIT
outside_dir=$(himmel_tmp_mkdir frg-out) || exit 1
ROOT=$(realpath "$root_dir") || exit 1
OUTSIDE=$(realpath "$outside_dir") || exit 1
export HOME="$ROOT/home" TMPDIR="$ROOT" HIMMEL_WORKTREE_LOG_DIR="$ROOT/worktree-logs"; mkdir -p "$HOME" || exit 1
unset T3CODE_HOME T3_USERDATA CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON
cd "$ROOT" || exit 1

STUB="$ROOT/worktree-stub.sh"
CALLS="$ROOT/stub-calls"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$PWD" "$*" >> "%s"\n' "$CALLS" > "$STUB"
chmod +x "$STUB"
: > "$CALLS"

guarded_prune() {
    local repo="$1"
    frg_check "$ROOT" "$repo" || return 1
    ( cd "$repo" && bash "$STUB" prune )
}
calls() { grep -c . "$CALLS" || true; }
expect_calls() { if [ "$(calls)" = "$1" ]; then pass "$2"; else fail "$2" "calls=$(calls)"; fi; }

echo "ROW: the old make_repo shape returned git's stdout as the path (the incident)"
old_make_repo() {
    local repo="$ROOT/$1"
    git init -q "$repo"
    git -C "$repo" config user.email t@test.com
    git -C "$repo" config user.name t
    git -C "$repo" commit -q --allow-empty -m base
    git -C "$repo" commit -m again
    printf '%s\n' "$repo"
}
old_make_repo repo-old >/dev/null 2>&1
old_out=$(old_make_repo repo-old 2>/dev/null)
if [ "$(printf '%s\n' "$old_out" | grep -c .)" -gt 1 ]; then pass "reused name: old shape yields a multi-line path"; else fail "reused name: old shape yields a multi-line path" "$old_out"; fi
if guarded_prune "$old_out" 2>/dev/null; then fail "multi-line path reaches prune"; else pass "multi-line path is refused before prune"; fi
expect_calls 0 "stub worktree.sh never invoked (multi-line)"

echo "ROW: a reused fixture name is refused"
if frg_make_repo "$ROOT" repo-a >/dev/null 2>&1; then pass "first make_repo succeeds"; else fail "first make_repo succeeds"; fi
if frg_make_repo "$ROOT" repo-a >/dev/null 2>&1; then fail "reused name refused"; else pass "reused name refused"; fi

echo "ROW: a failed git init is refused"
SHIM="$ROOT/shim"; mkdir -p "$SHIM"
printf '#!/bin/sh\ncase "$*" in *init*) exit 1;; esac\nexec %s "$@"\n' "$(command -v git)" > "$SHIM/git"
chmod +x "$SHIM/git"
if PATH="$SHIM:$PATH" frg_make_repo "$ROOT" repo-fail >/dev/null 2>&1; then fail "failed git init refused"; else pass "failed git init refused"; fi

echo "ROW: a fixture is refused before git init when its root or path is wrong"
mkdir -p "$ROOT/exists-dir"
if frg_make_repo "" repo-noroot >/dev/null 2>&1; then fail "empty root refused"; else pass "empty root refused"; fi
if frg_make_repo "$OUTSIDE/missing-parent" repo-x >/dev/null 2>&1; then fail "missing root refused"; else pass "missing root refused"; fi
for bad in "" "rel/path" "$ROOT/../escape" "$ROOT/exists-dir" "$OUTSIDE/new"; do
    if frg_check_new "$ROOT" "$bad" 2>/dev/null; then fail "frg_check_new refuses [$bad]"; else pass "frg_check_new refuses [$bad]"; fi
done
if frg_check_new "$ROOT" "$ROOT/fresh-name" 2>/dev/null; then pass "frg_check_new accepts a new name under the root"; else fail "frg_check_new accepts a new name under the root"; fi

echo "ROW: a git common dir outside the root is refused"
if ! { git init -q "$OUTSIDE/real" && git -C "$OUTSIDE/real" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base \
    && git -C "$OUTSIDE/real" worktree add -q "$ROOT/linked" -b linked; }; then echo "setup: outside repo fixture failed" >&2; exit 1; fi
if guarded_prune "$ROOT/linked" 2>/dev/null; then fail "outside common dir refused"; else pass "outside common dir refused"; fi
expect_calls 0 "stub worktree.sh never invoked (outside common dir)"

echo "ROW: an empty path (make_repo aborted before its printf) is refused and the stub never runs"
EMPTY=""
if guarded_prune "$EMPTY" 2>/dev/null; then fail "empty path refused"; else pass "empty path refused"; fi
expect_calls 0 "stub worktree.sh never invoked (empty path)"

echo "ROW: relative, empty and outside-root paths are refused"
for bad in "" "repo-a" "$OUTSIDE/real"; do
    if frg_check "$ROOT" "$bad" 2>/dev/null; then fail "refused: [$bad]"; else pass "refused: [$bad]"; fi
done

echo "ROW: HOME outside the root is refused when the suite exports HOME"
if FRG_CHECK_HOME=1 HOME="$OUTSIDE" frg_check "$ROOT" "$ROOT/repo-a" 2>/dev/null; then fail "HOME outside refused"; else pass "HOME outside refused"; fi
mkdir -p "$ROOT/home"
if FRG_CHECK_HOME=1 HOME="$ROOT/home" frg_check "$ROOT" "$ROOT/repo-a" 2>/dev/null; then pass "HOME inside accepted"; else fail "HOME inside accepted"; fi

echo "ROW: the happy path passes and reaches the stub once"
if guarded_prune "$ROOT/repo-a"; then pass "happy path"; else fail "happy path"; fi
expect_calls 1 "stub invoked exactly once"

SCAN="$ROOT/tripwire.awk"
cat > "$SCAN" <<'AWK'
function stripq(w) { gsub(/["'{}]/, "", w); return w }
function cnt(s, p,   n, i) { n = 0; while (p != "" && (i = index(s, p)) > 0) { n++; s = substr(s, i + length(p)) } return n }
function proc(ln,   t, n, segs, i, w, nw, j, cmd, tgt, k, isb, call, ok, l, P, gl) {
    t = ln
    gsub(/&&|\|\||[;|()`]/, "\001", t)
    n = split(t, segs, "\001")
    for (i = 1; i <= n; i++) {
        nw = split(segs[i], w, /[ \t]+/)
        j = 1
        while (j <= nw) {
            if (w[j] == "" || w[j] ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || w[j] ~ /^(env|exec|command|time|nohup|then|do|else|elif|if|while|until|!|\{)$/) { j++; continue }
            if (w[j] == "timeout") { j++; while (j <= nw && (w[j] ~ /^-/ || w[j] ~ /^[0-9]+$/)) j++; continue }
            break
        }
        if (j > nw) continue
        cmd = w[j]
        if (cmd == "frg_check" || cmd == "sweep_guard") {
            P = (cmd == "frg_check") ? w[j + 2] : w[j + 1]
            if (ln ~ /\|\|[ \t]*(return|exit)/) { G[scope] = FNR; GP[scope] = P }
            continue
        }
        isb = (cmd == "bash" || cmd == "sh" || cmd == "zsh")
        call = 0
        if (isb) {
            k = j + 1
            while (k <= nw && w[k] ~ /^-/) k++
            tgt = (k <= nw) ? stripq(w[k]) : ""
            if (tgt !~ /^\$(QUEUE_LOCK|GUARD|CEILING_LIB)$/ && tgt !~ /queue-lock\.sh$/) call = 1
        } else {
            tgt = stripq(cmd)
            if ((tgt in svars) || tgt ~ /(^|\/)(worktree|clean|close-sweep|_new-worktree)\.sh$/) call = 1
        }
        if (!call) continue
        calls++
        ok = 0
        if ((scope in G) && FNR - G[scope] <= 12 && GP[scope] != "") {
            gl = G[scope]; P = GP[scope]
            if (gl == FNR) ok = (cnt(L[FNR], P) >= 2)
            else for (l = gl + 1; l <= FNR; l++) if (index(L[l], P) > 0 && (l == FNR || L[l] ~ /(^|[^A-Za-z_])cd[ \t]/)) ok = 1
        }
        if (!ok) print FILENAME ":" FNR ": " ln
    }
}
FNR == NR {
    if ($0 ~ /^[ \t]*(export[ \t]+)?[A-Z_][A-Z0-9_]*=/ && $0 ~ /(worktree|clean|close-sweep|_new-worktree)\.sh/) {
        v = $0; sub(/^[ \t]*(export[ \t]+)?/, "", v); sub(/=.*/, "", v); svars["$" v] = 1
    }
    next
}
{
    ln = $0
    L[FNR] = ""
    if (hd != "") { t = ln; gsub(/^[ \t]+|[ \t]+$/, "", t); if (t == hd) hd = ""; next }
    if (ln ~ /^[ \t]*#/) next
    if (match(ln, /[ \t]#/)) { tail = substr(ln, RSTART + 1); if (tail !~ /["']/) ln = substr(ln, 1, RSTART - 1) }
    L[FNR] = ln
    if (match(ln, /<<-?[ \t]*["']?[A-Za-z_][A-Za-z0-9_]*["']?/) && ln !~ /<<</) {
        h = substr(ln, RSTART, RLENGTH); sub(/^<<-?[ \t]*["']?/, "", h); sub(/["']$/, "", h); hd = h
    }
    if (ln ~ /^[A-Za-z_][A-Za-z0-9_]*\(\)[ \t]*\{/) {
        scope++
        proc(ln)
        if (ln ~ /\}[ \t]*$/) scope++; else infn = 1
        next
    }
    if (infn && ln ~ /^\}/) { infn = 0; scope++; next }
    proc(ln)
}
END { print "calls=" calls + 0 }
AWK
scan() { awk -f "$SCAN" "$1" "$1"; }
scan_bad() { scan "$1" | grep -v '^calls='; }
scan_calls() { scan "$1" | sed -n 's/^calls=//p'; }

echo "ROW: the tripwire catches every unguarded call shape (RED fixtures)"
fx() { printf '%s\n' "$2" > "$ROOT/fx-$1.sh"; }
# shellcheck disable=SC2016
PRE='CLEAN_GARDEN="$SCRIPT_DIR/worktree.sh"'
fx green "$PRE
run() {
    frg_check \"\$ROOT\" \"\$R\" || return 1
    ( cd \"\$R\" && bash \"\$CLEAN_GARDEN\" prune )
}"
fx braces "$PRE
run() { ( cd \"\$R\" && bash \"\${CLEAN_GARDEN}\" prune ); }"
fx unquoted "$PRE
run() { ( cd \"\$R\" && bash \$CLEAN_GARDEN prune ); }"
fx literal "$PRE
run() { ( cd \"\$R\" && bash \"\$SCRIPT_DIR/worktree.sh\" prune ); }"
fx param "run() {
    local s=\"\$1\"
    ( cd \"\$R\" && bash \"\$s\" prune )
}"
fx nobash "$PRE
run() { ( cd \"\$R\" && \"\$CLEAN_GARDEN\" prune ); }"
fx envprefix "$PRE
run() { ( cd \"\$R\" && FORGE=github nohup env X=1 bash \"\$CLEAN_GARDEN\" prune ); }"
# shellcheck disable=SC2016
fx sweep 'SWEEP="$HERE/close-sweep.sh"
run_sweep() { CLOSE_SWEEP_STATE_DIR="$1" bash "$SWEEP" --drain; }'
fx comment "$PRE
run() {
    # frg_check \"\$ROOT\" \"\$R\" || return 1
    ( cd \"\$R\" && bash \"\$CLEAN_GARDEN\" prune )
}"
fx otherfn "$PRE
guard() {
    frg_check \"\$ROOT\" \"\$R\" || return 1
}
run() {
    ( cd \"\$R\" && bash \"\$CLEAN_GARDEN\" prune )
}"
fx otherpath "$PRE
run() {
    frg_check \"\$ROOT\" \"\$OTHER\" || return 1
    ( cd \"\$R\" && bash \"\$CLEAN_GARDEN\" prune )
}"
fx mention "$PRE
run() {
    frg_check \"\$ROOT\" \"\$R\" || return 1
    echo \"guarded \$R\"
    ( cd \"\$OTHER\" && bash \"\$CLEAN_GARDEN\" prune )
}"
fx openguard "$PRE
run() {
    frg_check \"\$ROOT\" \"\$R\"
    ( cd \"\$R\" && bash \"\$CLEAN_GARDEN\" prune )
}"
fx stale "$PRE
run() {
    frg_check \"\$ROOT\" \"\$R\" || return 1
$(printf "    a=1\n%.0s" 1 2 3 4 5 6 7 8 9 10 11 12 13)
    ( cd \"\$R\" && bash \"\$CLEAN_GARDEN\" prune )
}"
if [ -z "$(scan_bad "$ROOT/fx-green.sh")" ] && [ "$(scan_calls "$ROOT/fx-green.sh")" = 1 ]; then pass "tripwire: a guarded call is accepted and counted"; else fail "tripwire: a guarded call is accepted and counted" "$(scan "$ROOT/fx-green.sh")"; fi
for shape in braces unquoted literal param nobash envprefix sweep comment otherfn otherpath mention openguard stale; do
    if [ -n "$(scan_bad "$ROOT/fx-$shape.sh")" ]; then pass "tripwire flags: $shape"; else fail "tripwire flags: $shape" "$(scan "$ROOT/fx-$shape.sh")"; fi
done

echo "ROW: no worktree.sh, clean or close-sweep call in the guarded suites bypasses the guard"
for s in test-clean-stray-sweep test-worktree-orphans test-clean-only test-clean-fresh-lock \
         test-clean-garden-accounting test-new-worktree-ceiling handover/chief-kit/test-close-sweep; do
    f="$SCRIPT_DIR/$s.sh"
    if ! grep -q 'testlib-fixture-root-guard.sh' "$f"; then fail "$s sources the guard"; continue; fi
    bad=$(scan_bad "$f")
    n=$(scan_calls "$f")
    if [ -n "$bad" ]; then fail "$s: unguarded call" "$bad"
    elif [ "${n:-0}" -lt 1 ]; then fail "$s: the tripwire matched no call (vacuous)" "calls=$n"
    else pass "$s: all $n calls follow a guard"; fi
done

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
