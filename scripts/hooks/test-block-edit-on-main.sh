#!/usr/bin/env bash
# Smoke test for scripts/hooks/block-edit-on-main.sh.
#
# Usage: bash scripts/hooks/test-block-edit-on-main.sh
#
# The hook resolves the repo from the EDITED FILE's path (Himmel#45) by walking
# the file's own ancestors for a `.git`, NOT from CLAUDE_PROJECT_DIR. So the
# cases below build real throwaway repos under a sandbox and assert the hook
# reads the FILE's repo branch (not the launch dir's). Because repo_real is a
# literal prefix of the canonicalised file path, no GIT_CEILING/cygpath
# normalisation is needed (the resolution never calls `git -C <dir>
# --show-toplevel`, so there is no path-form mismatch to bridge). The only
# environmental assumption is that the runner's TMPDIR is not itself inside a
# git repo — asserted with a WARN at setup.
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/block-edit-on-main.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK"

FAILED=0

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label (rc=$actual)"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$actual"
        FAILED=$((FAILED + 1))
    fi
}

SANDBOX=$(mktemp -d)
SANDBOX_IN_REPO=0
if git -C "$SANDBOX" rev-parse --show-toplevel >/dev/null 2>&1; then
    SANDBOX_IN_REPO=1
    echo "WARN: SANDBOX ($SANDBOX) is inside a git repo — SKIPPING the unbounded-walk-up cases T4/T13/T14 (they would escape into the enclosing repo and mis-assert)."
fi

mkrepo() {
    mkdir -p "$1"
    git -C "$1" init -q
    git -C "$1" symbolic-ref HEAD "refs/heads/$2"
}

rc_of() {
    local file="$1"; shift
    printf '%s' "{\"tool_input\":{\"file_path\":\"$file\"}}" \
        | env "$@" bash "$HOOK" >/dev/null 2>&1
    echo "$?"
}

patch_rc_of() {
    local patch="$1"; shift
    jq -n --arg cmd "$patch" '{tool_name:"apply_patch", tool_input:{command:$cmd}}' \
        | env "$@" bash "$HOOK" >/dev/null 2>&1
    echo "$?"
}

patch_rc_of_cwd() {
    local patch="$1" cwd="$2"; shift 2
    jq -n --arg cmd "$patch" --arg cwd "$cwd" '{tool_name:"apply_patch", tool_input:{command:$cmd,cwd:$cwd}}' \
        | env "$@" bash "$HOOK" >/dev/null 2>&1
    echo "$?"
}

patch_add()    { printf '*** Begin Patch\n*** Add File: %s\n+hello\n*** End Patch\n' "$1"; }
patch_update() { printf '*** Begin Patch\n*** Update File: %s\n@@\n-old\n+new\n*** End Patch\n' "$1"; }
patch_delete() { printf '*** Begin Patch\n*** Delete File: %s\n*** End Patch\n' "$1"; }

mkrepo "$SANDBOX/mainrepo" main
mkrepo "$SANDBOX/featrepo" feat/x
mkrepo "$SANDBOX/masterrepo" master
mkdir -p "$SANDBOX/mainrepo/src" "$SANDBOX/mainrepo/handovers" "$SANDBOX/plain"

mkrepo "$SANDBOX/outer" feat/o
mkrepo "$SANDBOX/outer/sc/nested" main
mkdir -p "$SANDBOX/outer/sc/nested/src"

mkrepo "$SANDBOX/outer2" main
mkrepo "$SANDBOX/outer2/sc/nested" feat/n
mkdir -p "$SANDBOX/outer2/sc/nested/src"

mkrepo "$SANDBOX/wtrepo" main
git -C "$SANDBOX/wtrepo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$SANDBOX/wtrepo" worktree add -q "$SANDBOX/wtrepo/.claude/worktrees/feat+x" -b feat/x >/dev/null 2>&1
mkdir -p "$SANDBOX/wtrepo/.claude/worktrees/feat+x/src"

mkrepo "$SANDBOX/brokenrepo" main
mkdir -p "$SANDBOX/brokenrepo/src"
rm -f "$SANDBOX/brokenrepo/.git/HEAD"

assert_rc "T1 main-repo edit blocks" 2 "$(rc_of "$SANDBOX/mainrepo/src/foo.js")"

assert_rc "T2 feature branch in primary checkout blocks" 2 "$(rc_of "$SANDBOX/featrepo/foo.js")"
t2err=$(printf '%s' "{\"tool_input\":{\"file_path\":\"$SANDBOX/featrepo/foo.js\"}}" | bash "$HOOK" 2>&1 >/dev/null)
case "$t2err" in
    *"on a feature branch"*) echo "PASS T2b primary-feature block message" ;;
    *) echo "FAIL T2b primary-feature block message — got: $t2err"; FAILED=$((FAILED + 1)) ;;
esac

assert_rc "T3 nested-on-main under outer-feature blocks (Himmel#45)" 2 \
    "$(rc_of "$SANDBOX/outer/sc/nested/src/foo.js" CLAUDE_PROJECT_DIR="$SANDBOX/outer")"

assert_rc "T3b nested-on-feature in primary blocks" 2 \
    "$(rc_of "$SANDBOX/outer2/sc/nested/src/foo.js" CLAUDE_PROJECT_DIR="$SANDBOX/outer2")"
t3berr=$(printf '%s' "{\"tool_input\":{\"file_path\":\"$SANDBOX/outer2/sc/nested/src/foo.js\"}}" \
    | env CLAUDE_PROJECT_DIR="$SANDBOX/outer2" bash "$HOOK" 2>&1 >/dev/null)
case "$t3berr" in
    *"on a feature branch"*) echo "PASS T3b message proves nested-repo anchoring (not outer-main)" ;;
    *) echo "FAIL T3b anchoring message — got: $t3berr"; FAILED=$((FAILED + 1)) ;;
esac

assert_rc "T3c sibling repo on main blocks (launch dir ignored)" 2 \
    "$(rc_of "$SANDBOX/mainrepo/src/foo.js" CLAUDE_PROJECT_DIR="$SANDBOX/featrepo")"

SCR="$SANDBOX/claude-$(id -u)/proj/sess/scratchpad"
mkrepo "$SCR/gfork/feat" feat/z
mkrepo "$SCR/gfork/onmain" main
mkrepo "$SCR/gfork/himmelish" feat/h
: > "$SCR/gfork/himmelish/.himmel-dev"
ln -sfn "$SANDBOX/featrepo" "$SCR/linkprim"
assert_rc "T3d scratchpad clone on a feature branch allows" 0 \
    "$(rc_of "$SCR/gfork/feat/src/foo.js" TMPDIR="$SANDBOX")"
assert_rc "T3d scratchpad clone .single-writer marker allows" 0 \
    "$(rc_of "$SCR/gfork/feat/.single-writer" TMPDIR="$SANDBOX")"
assert_rc "T3d scratchpad clone on main allows" 0 \
    "$(rc_of "$SCR/gfork/onmain/foo.js" TMPDIR="$SANDBOX")"
assert_rc "T3d clone outside the scratch roots still blocks" 2 \
    "$(rc_of "$SANDBOX/featrepo/foo.js" TMPDIR="$SANDBOX")"
assert_rc "T3d scratchpad clone with .himmel-dev still blocks" 2 \
    "$(rc_of "$SCR/gfork/himmelish/foo.js" TMPDIR="$SANDBOX")"
assert_rc "T3d scratchpad symlink into a primary still blocks" 2 \
    "$(rc_of "$SCR/linkprim/foo.js" TMPDIR="$SANDBOX")"
assert_rc "T3d scratchpad .. path into a primary still blocks" 2 \
    "$(rc_of "$SCR/gfork/../../../../../featrepo/foo.js" TMPDIR="$SANDBOX")"
mkdir -p "$SCR/gfork/lnk"
ln -s "$SANDBOX/featrepo/.git" "$SCR/gfork/lnk/.git"
mkdir -p "$SCR/gfork/cdir/.git"
printf 'ref: refs/heads/feat/x\n' > "$SCR/gfork/cdir/.git/HEAD"
printf '%s\n' "$SANDBOX/featrepo/.git" > "$SCR/gfork/cdir/.git/commondir"
mkrepo "$SCR/gfork/cw" feat/c
git -C "$SCR/gfork/cw" config core.worktree "$SANDBOX/featrepo"
mkrepo "$SCR/gfork/cfgln" feat/c
rm -f "$SCR/gfork/cfgln/.git/config"
ln -s "$SANDBOX/featrepo/.git/config" "$SCR/gfork/cfgln/.git/config"
assert_rc "T3d scratchpad clone with .git/config symlinked into a primary blocks" 2 \
    "$(rc_of "$SCR/gfork/cfgln/foo.js" TMPDIR="$SANDBOX")"
assert_rc "T3d scratchpad dir with a symlinked .git into a primary blocks" 2 \
    "$(rc_of "$SCR/gfork/lnk/foo.js" TMPDIR="$SANDBOX")"
assert_rc "T3d scratchpad .git dir with a commondir file into a primary blocks" 2 \
    "$(rc_of "$SCR/gfork/cdir/foo.js" TMPDIR="$SANDBOX")"
assert_rc "T3d scratchpad clone with core.worktree set blocks" 2 \
    "$(rc_of "$SCR/gfork/cw/foo.js" TMPDIR="$SANDBOX")"

SB9626=$(mktemp -d "${TMPDIR:-/tmp}/t3e.XXXXXX") || exit 1
SCR2="$SB9626/claude-$(id -u)/proj/sess/scratchpad"
mkdir -p "$SB9626/.git" "$SCR2/sub" "$SB9626/other"
assert_rc "T3e stray .git at the temp root: a Write into the scratchpad allows" 0 \
    "$(rc_of "$SCR2/x.py" TMPDIR="$SB9626")"
assert_rc "T3e stray .git at the temp root: a Write into a scratchpad subdir allows" 0 \
    "$(rc_of "$SCR2/sub/x.py" TMPDIR="$SB9626")"
assert_rc "T3e stray .git at the temp root: a Write elsewhere under the temp root still fails closed" 2 \
    "$(rc_of "$SB9626/other/x.py" TMPDIR="$SB9626")"
assert_rc "T3e stray .git at the temp root: a Write outside the session layout still fails closed" 2 \
    "$(rc_of "$SB9626/claude-$(id -u)/proj/x.py" TMPDIR="$SB9626")"
mkdir -p "$SCR2/sub/.git"
assert_rc "T3e a .git inside the scratchpad still fails closed" 2 \
    "$(rc_of "$SCR2/sub/x.py" TMPDIR="$SB9626")"
ln -sfn "$SANDBOX/featrepo" "$SCR2/linkprim"
assert_rc "T3e a scratchpad symlink into a primary still blocks" 2 \
    "$(rc_of "$SCR2/linkprim/foo.js" TMPDIR="$SANDBOX")"
assert_rc "T3e a scratchpad symlink into a primary still blocks under the stray .git" 2 \
    "$(rc_of "$SCR2/linkprim/foo.js" TMPDIR="$SB9626")"
mkdir -p "$SANDBOX/mainrepo/tmproot/claude-$(id -u)/proj/sess/scratchpad"
assert_rc "T3e a temp root inside a checkout on main still blocks a scratchpad Write" 2 \
    "$(rc_of "$SANDBOX/mainrepo/tmproot/claude-$(id -u)/proj/sess/scratchpad/x.py" TMPDIR="$SANDBOX/mainrepo/tmproot")"
P9626="$SB9626/claude-$(id -u)"
mkdir -p "$P9626/projA/sessA/scratchpad" "$P9626/projB/sessB/scratchpad" "$P9626/projB/sessB/.git" \
    "$P9626/projC/sessC/scratchpad" "$P9626/projD/sessD/scratchpad" "$P9626/projE/sessE/scratchpad/.git"
ln -s "$SANDBOX/mainrepo/.git" "$P9626/projA/sessA/.git"
printf 'ref: refs/heads/main\n' > "$P9626/projB/sessB/.git/HEAD"
printf '%s\n' "$SANDBOX/mainrepo/.git" > "$P9626/projB/sessB/.git/commondir"
mkrepo "$P9626/projC" main
mkrepo "$P9626/projD/sessD" main
assert_rc "T3e a session-level .git symlinked into a primary on main blocks" 2 \
    "$(rc_of "$P9626/projA/sessA/scratchpad/x.py" TMPDIR="$SB9626")"
assert_rc "T3e a session-level .git with a commondir into a primary on main blocks" 2 \
    "$(rc_of "$P9626/projB/sessB/scratchpad/x.py" TMPDIR="$SB9626")"
assert_rc "T3e a real repo on main at the project level blocks" 2 \
    "$(rc_of "$P9626/projC/sessC/scratchpad/x.py" TMPDIR="$SB9626")"
assert_rc "T3e a real repo on main at the session level blocks" 2 \
    "$(rc_of "$P9626/projD/sessD/scratchpad/x.py" TMPDIR="$SB9626")"
assert_rc "T3e a .git directly in the scratchpad blocks" 2 \
    "$(rc_of "$P9626/projE/sessE/scratchpad/x.py" TMPDIR="$SB9626")"
SBA9626=$(mktemp -d "${TMPDIR:-/tmp}/t3f.XXXXXX") || exit 1
mkdir -p "$SBA9626/claude-$(id -u)/proj/sess/scratchpad" "$SBA9626/.git"
printf '%s\n' "$SANDBOX/mainrepo/.git" > "$SBA9626/.git/commondir"
ln -s refs/heads/main "$SBA9626/.git/HEAD"
assert_rc "T3e a temp-root .git with a commondir into a primary and a symlinked HEAD blocks" 2 \
    "$(rc_of "$SBA9626/claude-$(id -u)/proj/sess/scratchpad/x.py" TMPDIR="$SBA9626")"
mkdir -p "$SANDBOX/mainrepo/tmpg/claude-$(id -u)/proj/sess/scratchpad" "$SANDBOX/mainrepo/tmph/claude-$(id -u)/proj/sess/scratchpad"
printf 'garbage\n' > "$SANDBOX/mainrepo/tmpg/.git"
assert_rc "T3e a garbage gitfile at a temp root inside a checkout on main blocks" 2 \
    "$(rc_of "$SANDBOX/mainrepo/tmpg/claude-$(id -u)/proj/sess/scratchpad/x.py" TMPDIR="$SANDBOX/mainrepo/tmpg")"
mkdir -p "$SANDBOX/mainrepo/tmph/.git"
assert_rc "T3e an empty .git at a temp root inside a checkout on main blocks" 2 \
    "$(rc_of "$SANDBOX/mainrepo/tmph/claude-$(id -u)/proj/sess/scratchpad/x.py" TMPDIR="$SANDBOX/mainrepo/tmph")"
assert_rc "T3e an empty .git at a temp root inside a checkout on main blocks when git stops at a ceiling directory" 2 \
    "$(rc_of "$SANDBOX/mainrepo/tmph/claude-$(id -u)/proj/sess/scratchpad/x.py" TMPDIR="$SANDBOX/mainrepo/tmph" GIT_CEILING_DIRECTORIES="$SANDBOX/mainrepo")"
SBB9626=$(mktemp -d "${TMPDIR:-/tmp}/t3g.XXXXXX") || exit 1
mkdir -p "$SBB9626/claude-$(id -u)/proj/sess/scratchpad" "$SBB9626/.git"
printf '%s\n' "$SANDBOX/mainrepo/.git" > "$SBB9626/commondir"
ln -s refs/heads/main "$SBB9626/HEAD"
assert_rc "T3e a temp root that is a git dir with a commondir into a primary and a symlinked HEAD blocks" 2 \
    "$(rc_of "$SBB9626/claude-$(id -u)/proj/sess/scratchpad/x.py" TMPDIR="$SBB9626")"
t3eerr=$(printf '%s' "{\"tool_input\":{\"file_path\":\"$SB9626/other/x.py\"}}" | env TMPDIR="$SB9626" bash "$HOOK" 2>&1 >/dev/null)
case "$t3eerr" in
    *"$SB9626/.git"*) echo "PASS T3e the rc 3 message names the .git it found" ;;
    *) echo "FAIL T3e the rc 3 message names the .git it found — got: $t3eerr"; FAILED=$((FAILED + 1)) ;;
esac

if [ "$SANDBOX_IN_REPO" -eq 0 ]; then
    assert_rc "T4 outside any repo allows" 0 "$(rc_of "$SANDBOX/plain/foo.js")"
else
    echo "SKIP T4 (SANDBOX inside a repo)"
fi

assert_rc "T5 worktree (feature branch) edit allows" 0 \
    "$(rc_of "$SANDBOX/wtrepo/.claude/worktrees/feat+x/src/foo.js")"

assert_rc "T6 handover doc on main allows" 0 "$(rc_of "$SANDBOX/mainrepo/handovers/status.md")"

assert_rc "T7 new file in new subdir on main blocks" 2 "$(rc_of "$SANDBOX/mainrepo/new/deep/foo.js")"

assert_rc "T7b new file in new subdir on feature-primary blocks" 2 "$(rc_of "$SANDBOX/featrepo/new/deep/foo.js")"
assert_rc "T7c new file in new subdir inside a worktree allows" 0 \
    "$(rc_of "$SANDBOX/wtrepo/.claude/worktrees/feat+x/new/deep/foo.js")"

assert_rc "T8 bypass allows" 0 "$(rc_of "$SANDBOX/mainrepo/src/foo.js" EDIT_ON_MAIN_OK=1)"
stderr_bytes=$(printf '%s' "{\"tool_input\":{\"file_path\":\"$SANDBOX/mainrepo/src/foo.js\"}}" \
    | env EDIT_ON_MAIN_OK=1 bash "$HOOK" 2>&1 >/dev/null | wc -c | tr -d ' ')
assert_rc "T8b bypass silent stderr" 0 "$stderr_bytes"

rc=$(printf '%s' "{\"tool_input\":{\"notebook_path\":\"$SANDBOX/mainrepo/x.ipynb\"}}" \
    | bash "$HOOK" >/dev/null 2>&1; echo "$?")
assert_rc "T9 NotebookEdit on main blocks" 2 "$rc"

rc=$(printf '%s' '{"tool_input":{}}' | bash "$HOOK" >/dev/null 2>&1; echo "$?")
assert_rc "T10 missing file_path allows" 0 "$rc"

assert_rc "T11 master-repo edit blocks" 2 "$(rc_of "$SANDBOX/masterrepo/foo.js")"

assert_rc "T12 traversal into main repo blocks" 2 \
    "$(rc_of "$SANDBOX/mainrepo/.claude/worktrees/../foo.sh")"

if [ "$SANDBOX_IN_REPO" -eq 0 ]; then
    assert_rc "T13 traversal out to non-repo allows" 0 \
        "$(rc_of "$SANDBOX/mainrepo/../plain/foo.js")"
else
    echo "SKIP T13 (SANDBOX inside a repo)"
fi

if [ "$SANDBOX_IN_REPO" -eq 0 ]; then
    err=$(printf '%s' "{\"tool_input\":{\"file_path\":\"$SANDBOX/brokenrepo/src/foo.js\"}}" | bash "$HOOK" 2>&1 >/dev/null); rc=$?
    assert_rc "T14 unreadable branch fails closed" 2 "$rc"
    case "$err" in
        *"cannot determine branch"*) echo "PASS T14 refusal message" ;;
        *) echo "FAIL T14 refusal message — got: $err"; FAILED=$((FAILED + 1)) ;;
    esac
else
    echo "SKIP T14 (SANDBOX inside a repo)"
fi

if command -v python3 >/dev/null 2>&1; then
    assert_rc "T15 python3 canon — main blocks" 2 \
        "$(rc_of "$SANDBOX/mainrepo/src/foo.js" CANON_FORCE=python3)"
    assert_rc "T15b python3 canon — worktree allows" 0 \
        "$(rc_of "$SANDBOX/wtrepo/.claude/worktrees/feat+x/src/foo.js" CANON_FORCE=python3)"
else
    echo "SKIP T15 (no python3 on PATH)"
fi

assert_rc "T16 unknown CANON_MODE — fail closed" 2 \
    "$(rc_of "$SANDBOX/mainrepo/src/foo.js" CANON_FORCE=does-not-exist)"

if grep -qi coreutils < <(timeout --version 2>/dev/null); then
    WEDGE_BIN=$(mktemp -d)
    cat > "$WEDGE_BIN/python3" <<'EOF'
#!/usr/bin/env bash
trap '' TERM
sleep 30
EOF
    chmod +x "$WEDGE_BIN/python3"
    start=$(date +%s)
    rc=$(printf '%s' "{\"tool_input\":{\"file_path\":\"$SANDBOX/mainrepo/src/foo.js\"}}" \
        | env PATH="$WEDGE_BIN:$PATH" PY_ARMOR_TIMEOUT=1 PY_ARMOR_KILL_AFTER=1 \
          CANON_FORCE=python3 bash "$HOOK" >/dev/null 2>&1; echo "$?")
    elapsed=$(( $(date +%s) - start ))
    assert_rc "T17 wedged python3 stub fails closed" 2 "$rc"
    if [ "$elapsed" -lt 15 ]; then
        echo "PASS T17 bounded (${elapsed}s)"
    else
        echo "FAIL T17 bounded — took ${elapsed}s"
        FAILED=$((FAILED + 1))
    fi
    rm -rf "$WEDGE_BIN" 2>/dev/null || true
else
    echo "SKIP T17 (no GNU coreutils timeout on this runner)"
fi

LIBLESS=$(mktemp -d)
mkdir -p "$LIBLESS/hooks" "$LIBLESS/guardrails"
cp "$HOOK" "$LIBLESS/hooks/"
cp "$(dirname "$HOOK")/../guardrails/lib.sh" "$LIBLESS/guardrails/"
err=$(printf '%s' "{\"tool_input\":{\"file_path\":\"$SANDBOX/mainrepo/src/foo.js\"}}" | bash "$LIBLESS/hooks/block-edit-on-main.sh" 2>&1 >/dev/null); rc=$?
assert_rc "T18 missing py-armor lib fails closed" 2 "$rc"
case "$err" in
    *"cannot source py-armor.sh"*) echo "PASS T18 refusal message" ;;
    *) echo "FAIL T18 refusal message — got: $err"; FAILED=$((FAILED + 1)) ;;
esac
rm -rf "$LIBLESS" 2>/dev/null || true

GUARDRAILLESS=$(mktemp -d)
mkdir -p "$GUARDRAILLESS/hooks" "$GUARDRAILLESS/lib"
cp "$HOOK" "$GUARDRAILLESS/hooks/"
cp "$(dirname "$HOOK")/../lib/py-armor.sh" "$GUARDRAILLESS/lib/" 2>/dev/null || true
err=$(printf '%s' "{\"tool_input\":{\"file_path\":\"$SANDBOX/mainrepo/src/foo.js\"}}" | bash "$GUARDRAILLESS/hooks/block-edit-on-main.sh" 2>&1 >/dev/null); rc=$?
assert_rc "T19 missing guardrails lib fails closed" 2 "$rc"
case "$err" in
    *"cannot source guardrails/lib.sh"*) echo "PASS T19 refusal message" ;;
    *) echo "FAIL T19 refusal message — got: $err"; FAILED=$((FAILED + 1)) ;;
esac
rm -rf "$GUARDRAILLESS" 2>/dev/null || true

mkrepo "$SANDBOX/swparent" main
mkrepo "$SANDBOX/swparent/sc/nested" main
mkdir -p "$SANDBOX/swparent/sc/nested/src"
touch "$SANDBOX/swparent/.single-writer"

mkrepo "$SANDBOX/swrepo" main
touch "$SANDBOX/swrepo/.single-writer"
mkdir -p "$SANDBOX/swrepo/src"
assert_rc "T20 single-writer marker present on main allows" 0 \
    "$(rc_of "$SANDBOX/swrepo/src/foo.md")"

mkrepo "$SANDBOX/nswrepo" main
mkdir -p "$SANDBOX/nswrepo/src"
assert_rc "T21 single-writer marker absent on main blocks" 2 \
    "$(rc_of "$SANDBOX/nswrepo/src/foo.md")"

assert_rc "T22 nested repo without own marker blocks (parent marker does not leak)" 2 \
    "$(rc_of "$SANDBOX/swparent/sc/nested/src/foo.md" CLAUDE_PROJECT_DIR="$SANDBOX/swparent")"

assert_rc "T23 EDIT_ON_MAIN_OK=1 allows with no marker" 0 \
    "$(rc_of "$SANDBOX/nswrepo/src/foo.md" EDIT_ON_MAIN_OK=1)"

mkrepo "$SANDBOX/swdir" main
mkdir -p "$SANDBOX/swdir/.single-writer"
mkdir -p "$SANDBOX/swdir/src"
assert_rc "T24 dir-shaped marker on main blocks (fail-closed)" 2 \
    "$(rc_of "$SANDBOX/swdir/src/foo.md")"

mkrepo "$SANDBOX/swfeat" feat/x
touch "$SANDBOX/swfeat/.single-writer"
assert_rc "T25 marker present on feature-branch primary allows" 0 \
    "$(rc_of "$SANDBOX/swfeat/foo.md")"

assert_rc "T26 EDIT_ON_MAIN_OK=1 + marker present allows (env bypass wins)" 0 \
    "$(rc_of "$SANDBOX/swrepo/src/foo.md" EDIT_ON_MAIN_OK=1)"

assert_rc "T27 EDIT_ON_MAIN_OK=1 allows feature branch in primary" 0 \
    "$(rc_of "$SANDBOX/featrepo/foo.js" EDIT_ON_MAIN_OK=1)"

mkrepo "$SANDBOX/trackedrepo" main
printf '*.local.json\n' > "$SANDBOX/trackedrepo/.gitignore"
printf '{}\n' > "$SANDBOX/trackedrepo/tracked.local.json"
git -C "$SANDBOX/trackedrepo" add -f .gitignore tracked.local.json
git -C "$SANDBOX/trackedrepo" -c user.email=t@t -c user.name=t commit -q -m init
assert_rc "T28 tracked file (even if gitignore-matching) on main blocks" 2 \
    "$(rc_of "$SANDBOX/trackedrepo/tracked.local.json")"

mkrepo "$SANDBOX/ignoredrepo" main
printf '*.local.json\n' > "$SANDBOX/ignoredrepo/.gitignore"
git -C "$SANDBOX/ignoredrepo" add .gitignore
git -C "$SANDBOX/ignoredrepo" -c user.email=t@t -c user.name=t commit -q -m init
printf '{}\n' > "$SANDBOX/ignoredrepo/critics.local.json"
assert_rc "T29 untracked+gitignored file on main allows" 0 \
    "$(rc_of "$SANDBOX/ignoredrepo/critics.local.json")"

printf '{}\n' > "$SANDBOX/ignoredrepo/plain.js"
assert_rc "T30 untracked-but-not-ignored file on main blocks" 2 \
    "$(rc_of "$SANDBOX/ignoredrepo/plain.js")"

mkrepo "$SANDBOX/ignoredfeatrepo" feat/x
printf '*.local.json\n' > "$SANDBOX/ignoredfeatrepo/.gitignore"
git -C "$SANDBOX/ignoredfeatrepo" add .gitignore
git -C "$SANDBOX/ignoredfeatrepo" -c user.email=t@t -c user.name=t commit -q -m init
printf '{}\n' > "$SANDBOX/ignoredfeatrepo/critics.local.json"
assert_rc "T31 untracked+gitignored file on feature-branch primary allows" 0 \
    "$(rc_of "$SANDBOX/ignoredfeatrepo/critics.local.json")"

GITSTUB_BIN=$(mktemp -d)
REAL_GIT=$(command -v git)
cat > "$GITSTUB_BIN/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    case "\$a" in
        ls-files|check-ignore) exit 129 ;;
    esac
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$GITSTUB_BIN/git"
assert_rc "T32 git failure during untracked/ignore check fails closed" 2 \
    "$(rc_of "$SANDBOX/ignoredrepo/critics.local.json" PATH="$GITSTUB_BIN:$PATH")"
rm -rf "$GITSTUB_BIN" 2>/dev/null || true

mkrepo "$SANDBOX/secretrepo" main
printf '.env\nid_ed25519\n' > "$SANDBOX/secretrepo/.gitignore"
git -C "$SANDBOX/secretrepo" add .gitignore
git -C "$SANDBOX/secretrepo" -c user.email=t@t -c user.name=t commit -q -m init
printf 'KEY=x\n' > "$SANDBOX/secretrepo/.env"
printf 'key\n' > "$SANDBOX/secretrepo/id_ed25519"
assert_rc "T33 untracked+gitignored .env on main still blocks (secret carve-out)" 2 \
    "$(rc_of "$SANDBOX/secretrepo/.env")"
assert_rc "T34 untracked+gitignored id_ed25519 on main still blocks (secret carve-out)" 2 \
    "$(rc_of "$SANDBOX/secretrepo/id_ed25519")"

assert_rc "T35 untracked+gitignored critics.local.json still allows after carve-out" 0 \
    "$(rc_of "$SANDBOX/ignoredrepo/critics.local.json")"

CIONLY_BIN=$(mktemp -d)
REAL_GIT=$(command -v git)
cat > "$CIONLY_BIN/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    case "\$a" in
        check-ignore) exit 128 ;;
    esac
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$CIONLY_BIN/git"
assert_rc "T36 check-ignore failure alone fails closed (ls-files real)" 2 \
    "$(rc_of "$SANDBOX/ignoredrepo/critics.local.json" PATH="$CIONLY_BIN:$PATH")"
rm -rf "$CIONLY_BIN" 2>/dev/null || true

mkrepo "$SANDBOX/casesecretrepo" main
printf '.env\nid_rsa\n' > "$SANDBOX/casesecretrepo/.gitignore"
git -C "$SANDBOX/casesecretrepo" add .gitignore
git -C "$SANDBOX/casesecretrepo" -c user.email=t@t -c user.name=t commit -q -m init
printf 'KEY=x\n' > "$SANDBOX/casesecretrepo/.ENV"
printf 'key\n' > "$SANDBOX/casesecretrepo/ID_RSA"
assert_rc "T37 untracked .ENV on main blocks (case-insensitive carve-out)" 2 \
    "$(rc_of "$SANDBOX/casesecretrepo/.ENV")"
assert_rc "T37b untracked ID_RSA on main blocks (case-insensitive carve-out)" 2 \
    "$(rc_of "$SANDBOX/casesecretrepo/ID_RSA")"

assert_rc "T37c untracked '.env ' (trailing space) on main blocks" 2 \
    "$(rc_of "$SANDBOX/casesecretrepo/.env ")"
assert_rc "T37d untracked '.env.' (trailing dot) on main blocks" 2 \
    "$(rc_of "$SANDBOX/casesecretrepo/.env.")"

assert_rc "T38 apply_patch Add File on main blocks" 2 \
    "$(patch_rc_of "$(patch_add "$SANDBOX/mainrepo/src/newfile.js")")"
assert_rc "T39 apply_patch Update File on main blocks" 2 \
    "$(patch_rc_of "$(patch_update "$SANDBOX/mainrepo/src/foo.js")")"
assert_rc "T40 apply_patch Delete File on main blocks" 2 \
    "$(patch_rc_of "$(patch_delete "$SANDBOX/mainrepo/src/foo.js")")"

assert_rc "T41 apply_patch Add File in worktree allows" 0 \
    "$(patch_rc_of "$(patch_add "$SANDBOX/wtrepo/.claude/worktrees/feat+x/src/foo.js")")"

assert_rc "T42 apply_patch malformed command allows (fail-open, mirrors T10)" 0 \
    "$(patch_rc_of "not a patch at all, no File: lines here")"

multi_patch=$(printf '*** Begin Patch\n*** Add File: %s\n+ok\n*** Update File: %s\n@@\n-old\n+new\n*** End Patch\n' \
    "$SANDBOX/wtrepo/.claude/worktrees/feat+x/src/ok.js" "$SANDBOX/mainrepo/src/foo.js")
assert_rc "T43 apply_patch multi-target, one fenced, blocks" 2 "$(patch_rc_of "$multi_patch")"

multi_patch_ok=$(printf '*** Begin Patch\n*** Add File: %s\n+ok\n*** Add File: %s\n+ok2\n*** End Patch\n' \
    "$SANDBOX/wtrepo/.claude/worktrees/feat+x/src/ok.js" "$SANDBOX/wtrepo/.claude/worktrees/feat+x/src/ok2.js")
assert_rc "T44 apply_patch multi-target all in worktree allows" 0 "$(patch_rc_of "$multi_patch_ok")"

patch_move=$(printf '*** Begin Patch\n*** Update File: %s\n*** Move to: %s\n@@\n-old\n+new\n*** End Patch\n' \
    "$SANDBOX/wtrepo/.claude/worktrees/feat+x/src/old.js" "$SANDBOX/mainrepo/src/moved.js")
assert_rc "T45 apply_patch Update allowed-source + Move to fenced (main) destination blocks" 2 "$(patch_rc_of "$patch_move")"

patch_move_ok=$(printf '*** Begin Patch\n*** Update File: %s\n*** Move to: %s\n@@\n-old\n+new\n*** End Patch\n' \
    "$SANDBOX/wtrepo/.claude/worktrees/feat+x/src/old.js" "$SANDBOX/wtrepo/.claude/worktrees/feat+x/src/moved.js")
assert_rc "T46 apply_patch Update allowed-source + Move to allowed (worktree) destination allows" 0 "$(patch_rc_of "$patch_move_ok")"

assert_rc "T47 apply_patch relative target + cwd=main-repo blocks" 2 \
    "$(patch_rc_of_cwd "$(patch_add "src/rel.js")" "$SANDBOX/mainrepo")"
assert_rc "T48 apply_patch relative target + cwd=worktree allows" 0 \
    "$(patch_rc_of_cwd "$(patch_add "src/rel.js")" "$SANDBOX/wtrepo/.claude/worktrees/feat+x")"

patch_standalone_move=$(printf '*** Begin Patch\n*** Move to: %s/src/foo.js\n*** End Patch\n' "$SANDBOX/mainrepo")
assert_rc "T49 apply_patch standalone Move-to allows (fail-open, no target extracted)" 0 \
    "$(patch_rc_of "$patch_standalone_move")"

mkrepo "$SANDBOX/swwrite" main
mkdir -p "$SANDBOX/swwrite/.git/info"
echo ".single-writer" >> "$SANDBOX/swwrite/.git/info/exclude"
if ! git -C "$SANDBOX/swwrite" check-ignore -q -- .single-writer; then
    echo "FAIL T50 fixture: .single-writer not ignored in swwrite — row would be vacuous"
    FAILED=$((FAILED + 1))
fi
assert_rc "T50 Write .single-writer (untracked+gitignored) on main blocks" 2 \
    "$(rc_of "$SANDBOX/swwrite/.single-writer")"

git -C "$SANDBOX/wtrepo" worktree remove --force "$SANDBOX/wtrepo/.claude/worktrees/feat+x" 2>/dev/null || true
rm -rf "$SANDBOX" "$SB9626" "$SBA9626" "$SBB9626" 2>/dev/null || true

if [ "$FAILED" -gt 0 ]; then
    echo "---"
    echo "FAIL $FAILED case(s)"
    exit 1
fi
echo "---"
echo "PASS all cases"
exit 0
