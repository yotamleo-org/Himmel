#!/usr/bin/env bash
# Hermetic test for the merged-worktree untracked-stray prune logic in
# clean-garden.sh. Temp git repo + real worktrees + a stub gh
# whose merged-PR query returns >0 so the dirty check is reached. Follows the
# pattern of scripts/test-cr-marker-sweep.sh.
set -euo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLEAN_GARDEN="$SCRIPT_DIR/worktree.sh"

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2317,SC2329  # invoked indirectly via `trap cleanup EXIT`
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

TMP_ROOT=$(mktemp -d)
TMP_ROOT_UNIX="$TMP_ROOT"

unset T3CODE_HOME T3_USERDATA CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON
export HOME="$TMP_ROOT/home" TMPDIR="$TMP_ROOT" HIMMEL_WORKTREE_LOG_DIR="$TMP_ROOT/worktree-logs"
for own in "$HOME" "${T3_USERDATA:-${T3CODE_HOME:-$HOME/.t3}/userdata}" "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" "$HIMMEL_WORKTREE_LOG_DIR"; do
    case "$own" in
        "$TMP_ROOT"/*) ;;
        *) fail "0: the test would reach outside its own folder: $own"; exit 1 ;;
    esac
done
pass "0: home, T3 folder, plugin list and prune log are the test's own"
mkdir -p "$HOME/.t3/userdata"
python3 -I - "$HOME/.t3/userdata/statev2.sqlite" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.commit()
PY

REPO="$TMP_ROOT/repo"
git init -q --initial-branch=main "$REPO" 2>/dev/null || {
    git init -q "$REPO"
    git -C "$REPO" symbolic-ref HEAD refs/heads/main || true
}
git -C "$REPO" config user.email t@test.com
git -C "$REPO" config user.name t
printf 'base\n' > "$REPO/README"
git -C "$REPO" add README
git -C "$REPO" commit -q -m "base"
git -C "$REPO" branch -m main 2>/dev/null || true
git -C "$REPO" remote add origin https://github.com/owner/repo.git

STUB_DIR="$TMP_ROOT_UNIX/bin"
mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
if grep -q "auth status" <<<"$args"; then exit 0; fi
if grep -q "repo view" <<<"$args"; then echo "owner/repo"; exit 0; fi
if grep -q "api --paginate repos/owner/repo/pulls" <<<"$args"; then
    while IFS=' ' read -r branch sha; do
        printf 'owner/repo\t%s\tmerged\t%s\n' "$branch" "$sha"
    done < <(git for-each-ref --format='%(refname:short) %(objectname)' refs/heads/feat)
    exit 0
fi
if grep -q -- <<<"$args" "--state merged"; then echo "1"; exit 0; fi
if grep -q -- <<<"$args" "--state open"; then exit 0; fi
exit 0
STUB
chmod +x "$STUB_DIR/gh"

mk_wt() {
    local name="$1" branch="$2"
    git -C "$REPO" worktree add -q "$TMP_ROOT/$name" -b "$branch" >/dev/null 2>&1
    echo "$TMP_ROOT/$name"
}

WT_LOCK=$(mk_wt wt-lock     feat/lock)
WT_CODEX=$(mk_wt wt-codex   feat/codex)
WT_NOTES=$(mk_wt wt-notes   feat/notes)
WT_WIP=$(mk_wt wt-wip       feat/wip)
WT_CLEAN=$(mk_wt wt-clean   feat/clean)
WT_NESTED=$(mk_wt wt-nested feat/nested)
WT_MIXED=$(mk_wt wt-mixed   feat/mixed)
WT_BAK=$(mk_wt wt-bak       feat/bak)
WT_SCAN=$(mk_wt wt-scan     feat/scan)
WT_PYCACHE=$(mk_wt wt-pycache feat/pycache)
WT_PYSRC=$(mk_wt wt-pysrc   feat/pysrc)
WT_PYNEW=$(mk_wt wt-pynew   feat/pynew)
WT_VITEST=$(mk_wt wt-vitest feat/vitest)
WT_SCRATCH=$(mk_wt wt-scratch feat/scratch)
WT_SCRNEST=$(mk_wt wt-scrnest feat/scrnest)
WT_SCRWIP=$(mk_wt wt-scrwip feat/scrwip)
WT_SCRPFX=$(mk_wt wt-scrpfx feat/scrpfx)

printf 'lock\n' > "$WT_LOCK/package-lock.json"
WT_AGENTS=$(mk_wt wt-agents feat/agents)
mkdir -p "$WT_CODEX/.codex"; printf 'x\n' > "$WT_CODEX/.codex/config.toml"; printf 'x\n' > "$WT_AGENTS/AGENTS.md"
printf 'x\n' > "$WT_NOTES/notes.txt"
printf 'changed\n' >> "$WT_WIP/README"; printf 'lock\n' > "$WT_WIP/package-lock.json"
mkdir -p "$WT_NESTED/pkg/sub"; printf 'lock\n' > "$WT_NESTED/pkg/sub/package-lock.json"
printf 'lock\n' > "$WT_MIXED/package-lock.json"; printf 'x\n' > "$WT_MIXED/notes.txt"
mkdir -p "$WT_BAK/docs"; printf 'x\n' > "$WT_BAK/docs/AGENTS.md.bak"
rm -f "$WT_SCAN/.git"
mkdir -p "$WT_PYCACHE/scripts/lib/__pycache__" "$WT_PYCACHE/scripts/luna/__pycache__"
printf 'x\n' > "$WT_PYCACHE/scripts/lib/__pycache__/vbox.cpython-314.pyc"
printf 'x\n' > "$WT_PYCACHE/scripts/luna/__pycache__/fetch-health.cpython-314.pyc"
mkdir -p "$WT_PYSRC/scripts/lib"; printf 'x\n' > "$WT_PYSRC/scripts/lib/vbox.py"
mkdir -p "$WT_PYNEW/scripts/__pycache__"
printf 'x\n' > "$WT_PYNEW/scripts/newthing.py"
printf 'x\n' > "$WT_PYNEW/scripts/__pycache__/newthing.cpython-314.pyc"
mkdir -p "$WT_VITEST/scripts/jira/.vitest/json"
printf '{}\n' > "$WT_VITEST/scripts/jira/.vitest/json/output.json"

mkdir -p "$WT_SCRATCH/.himmel-scratch/gate-e2e"
printf 'x\n' > "$WT_SCRATCH/.himmel-scratch/gate-e2e/run.log"
: > "$WT_SCRATCH/.done"

OFF_NAMES=(.pr-body.txt .pr-title.txt .git-pr-body.md .git-pr-title.txt .commit-msg-1.tmp
    panel-stdout.log panel-stderr-2.log .suite-verdicts.txt .suites5.txt .verdicts-empty.txt
    .msg-5k1.txt .done-note .new base-suites.sh base-suites.log prepublish.log .scratch/a.txt
    .himmel-scratch/b.txt .os-verify-logs-9/c.log .base-qmd-check/d.sh .superpowers/plan.md
    .red-base/e.txt .n71-tmp/f.txt)
OFF_WTS=()
for i in "${!OFF_NAMES[@]}"; do
    OFF_WTS+=("$(mk_wt "wt-off$i" "feat/off$i")")
    mkdir -p "$(dirname "${OFF_WTS[$i]}/${OFF_NAMES[$i]}")"
    printf 'by hand\n' > "${OFF_WTS[$i]}/${OFF_NAMES[$i]}"
done

mkdir -p "$REPO/.claude" "$REPO/.git/info"
printf '.claude/settings.local.json\n' >> "$REPO/.git/info/exclude"
printf '{"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"1"}}\n' > "$REPO/.claude/settings.local.json"
WT_SEEDED=$(mk_wt wt-seeded feat/seeded)
WT_EDITED=$(mk_wt wt-edited feat/edited)
WT_BADSET=$(mk_wt wt-badset feat/badset)
for w in "$WT_SEEDED" "$WT_EDITED"; do bash "$SCRIPT_DIR/lib/seed-worktree-local.sh" "$REPO" "$w" 2>/dev/null; done
printf '{"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"1"},"permissions":{"allow":["Bash(ls)"]}}\n' > "$WT_EDITED/.claude/settings.local.json"
mkdir -p "$WT_BADSET/.claude"; printf 'not json\n' > "$WT_BADSET/.claude/settings.local.json"
WT_DUP=$(mk_wt wt-dup feat/dup)
mkdir -p "$WT_DUP/.claude"
printf '{"env":{"MINE":"1"},"env":{"CLAUDE_HUD_ALLOW_EXTRA_CMD":"1"},"enabledPlugins":{"atlassian@claude-plugins-official":false}}\n' > "$WT_DUP/.claude/settings.local.json"
WT_IGNMARK=$(mk_wt wt-ignmark feat/ignmark)
printf '.done\n' >> "$REPO/.git/info/exclude"
: > "$WT_IGNMARK/.done"
mkdir -p "$WT_SCRNEST/pkg"; printf 'x\n' > "$WT_SCRNEST/pkg/.pr-body.txt"
mkdir -p "$WT_SCRPFX/.pr-body-notes"; printf 'x\n' > "$WT_SCRPFX/.pr-body-notes/design.md"
printf 'x\n' > "$WT_SCRWIP/.pr-body.txt"; printf 'changed\n' >> "$WT_SCRWIP/README"

mk_nested_repo() {
    git init -q "$1"
    printf 'x\n' > "$1/f"
    git -C "$1" add f
    git -C "$1" -c user.email=t@test.com -c user.name=t commit -q -m "unpushed"
}
WT_NEST1=$(mk_wt wt-nest1 feat/nest1)
WT_NEST2=$(mk_wt wt-nest2 feat/nest2)
WT_NEST3=$(mk_wt wt-nest3 feat/nest3)
WT_NEST4=$(mk_wt wt-nest4 feat/nest4)
cp "$SCRIPT_DIR/../.gitignore" "$WT_NEST4/.gitignore"
git -C "$WT_NEST4" add .gitignore
git -C "$WT_NEST4" -c user.email=t@test.com -c user.name=t commit -q -m "carry the real repo .gitignore"
mkdir -p "$WT_NEST4/.himmel-scratch"
mk_nested_repo "$WT_NEST4/.himmel-scratch/nested"
mkdir -p "$WT_NEST1/.scratch" "$WT_NEST2/.himmel-scratch" "$WT_NEST3/.os-verify-logs-1"
mk_nested_repo "$WT_NEST1/.scratch/nested"
mk_nested_repo "$WT_NEST2/.himmel-scratch/nested"
mk_nested_repo "$WT_NEST3/.os-verify-logs-1/nested"

mk_leftovers() {
    mkdir -p "$1/.base-qmd-check/scripts/lib" "$1/.superpowers/sdd" "$1/scripts/jira"
    printf 'x\n' > "$1/.base-qmd-check/scripts/lib/prim.sh"
    printf 'x\n' > "$1/.superpowers/sdd/skill-vm-run.log"
    ln -s "$SHARED_MODULES" "$1/scripts/jira/node_modules"
}
SHARED_MODULES="$TMP_ROOT/shared-modules"
mkdir -p "$SHARED_MODULES"; printf 'keep\n' > "$SHARED_MODULES/marker"
WT_LEFT=$(mk_wt wt-left feat/left)
WT_LEFTWIP=$(mk_wt wt-leftwip feat/leftwip)
WT_LEFTNEW=$(mk_wt wt-leftnew feat/leftnew)
WT_LEFTNEST=$(mk_wt wt-leftnest feat/leftnest)
mk_leftovers "$WT_LEFT"
mk_leftovers "$WT_LEFTWIP"; printf 'changed\n' >> "$WT_LEFTWIP/README"
mk_leftovers "$WT_LEFTNEW"; printf 'real\n' > "$WT_LEFTNEW/design-note.md"
mkdir -p "$WT_LEFTNEST/.base-qmd-check"; mk_nested_repo "$WT_LEFTNEST/.base-qmd-check/nested"
WT_LINK=$(mk_wt wt-link feat/link)
mkdir -p "$WT_LINK/scripts/jira"; ln -s "$SHARED_MODULES" "$WT_LINK/scripts/jira/node_modules"
WT_LEFTFILE=$(mk_wt wt-leftfile feat/leftfile)
mkdir -p "$WT_LEFTFILE/scripts/jira"; printf 'real\n' > "$WT_LEFTFILE/scripts/jira/node_modules"

run_clean() {
    (
        export PATH="${STUB_DIR}:${PATH}"
        cd "$REPO" || exit 1
        bash "$CLEAN_GARDEN" prune "$@" 2>&1
    )
}

echo "RUN A: --dry-run"
dry_out=$(run_clean --dry-run)
case "$dry_out" in
    *"would prune feat/lock"*) pass "6: dry-run reports would-prune feat/lock" ;;
    *) fail "6: expected 'would prune feat/lock'" "$dry_out" ;;
esac
case "$dry_out" in
    *"discarding untracked strays"*) pass "6: dry-run names discarded strays" ;;
    *) fail "6: expected 'discarding untracked strays' in dry output" "$dry_out" ;;
esac
if [ -d "$WT_LOCK" ] && [ -d "$WT_CLEAN" ]; then
    pass "6: dry-run mutated nothing (worktrees still present)"
else
    fail "6: dry-run removed a worktree" "$dry_out"
fi
if [ -d "$WT_NOTES" ] && [ -d "$WT_WIP" ] && [ -d "$WT_NESTED" ] && [ -d "$WT_MIXED" ] && [ -d "$WT_BAK" ] && [ -d "$WT_SCAN" ] && [ -d "$WT_PYCACHE" ] && [ -d "$WT_PYSRC" ] && [ -d "$WT_PYNEW" ] && [ -d "$WT_VITEST" ]; then
    pass "6: dry-run mutated nothing across all branch types (forgotten/tracked/nested/mixed/bak/scanfail/pycache/pysrc/pynew/vitest)"
else
    fail "6: dry-run removed a non-stray worktree" "$dry_out"
fi
if grepq "$(printf '%s\n' "$dry_out" | grep -F "feat/clean")" "discarding"; then
    fail "6: dry-run clean worktree wrongly shows strays text" "$dry_out"
else
    pass "6: dry-run clean worktree plain would-prune (no strays text)"
fi

echo "RUN B: real prune"
out=$(run_clean)

if [ ! -d "$WT_LOCK" ]; then pass "1: lock-stray worktree pruned (force-remove worked)"; else fail "1: lock-stray worktree NOT pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/lock")" "discarding untracked strays: package-lock.json"; then
    pass "1: NOTE names package-lock.json"
else
    fail "1: expected strays NOTE naming package-lock.json for feat/lock" "$out"
fi

if [ -f "$WT_CODEX/.codex/config.toml" ]; then pass "2: worktree with an untracked .codex/ kept"; else fail "2: worktree with an untracked .codex/ was pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/codex")" "not known strays.*\.codex/"; then pass "2: WARN names .codex/"; else fail "2: expected 'not known strays' WARN naming .codex/ for feat/codex" "$out"; fi
if [ -f "$WT_AGENTS/AGENTS.md" ]; then pass "2: worktree with an untracked AGENTS.md kept"; else fail "2: worktree with an untracked AGENTS.md was pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/agents")" "not known strays.*AGENTS\.md"; then pass "2: WARN names AGENTS.md"; else fail "2: expected 'not known strays' WARN naming AGENTS.md for feat/agents" "$out"; fi

if [ -d "$WT_NOTES" ]; then pass "3: non-stray worktree kept"; else fail "3: non-stray worktree was pruned" "$out"; fi
case "$out" in *"not known strays"*"notes.txt"*) pass "3: WARN names notes.txt" ;; *) fail "3: expected 'not known strays' WARN naming notes.txt" "$out" ;; esac

if [ -d "$WT_WIP" ]; then pass "4: tracked-WIP worktree kept"; else fail "4: tracked-WIP worktree was pruned" "$out"; fi
case "$out" in *"feat/wip has uncommitted changes"*) pass "4: WARN reports uncommitted changes" ;; *) fail "4: expected 'has uncommitted changes' for feat/wip" "$out" ;; esac
if grepq "$(printf '%s\n' "$out" | grep -F "feat/wip")" "discarding untracked strays"; then
    fail "4: tracked-WIP wrongly took the strays path (D1 precedence broken)" "$out"
else
    pass "4: tracked-WIP did NOT take the strays path (D1 wins over D2)"
fi

if [ ! -d "$WT_CLEAN" ]; then pass "5: clean worktree pruned"; else fail "5: clean worktree NOT pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/clean")" "discarding untracked strays"; then
    fail "5: clean worktree wrongly took the strays/force path" "$out"
else
    pass "5: clean worktree took plain-remove path (no strays NOTE)"
fi

if [ ! -d "$WT_NESTED" ]; then pass "8: nested-lockfile worktree pruned (depth invariance)"; else fail "8: nested-lockfile worktree NOT pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/nested")" "discarding untracked strays:.*package-lock.json"; then
    pass "8: NOTE names the nested package-lock.json"
else
    fail "8: expected strays NOTE naming pkg/sub/package-lock.json" "$out"
fi

if [ -d "$WT_MIXED" ]; then pass "9: mixed (stray+non-stray) worktree kept"; else fail "9: mixed worktree was pruned (a coexisting stray must not mask forgotten work)" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/mixed")" "not known strays.*notes.txt"; then
    pass "9: WARN names the non-stray notes.txt"
else
    fail "9: expected 'not known strays' WARN naming notes.txt for feat/mixed" "$out"
fi

if [ -d "$WT_BAK" ]; then pass "10: AGENTS.md.bak worktree kept (boundary: .bak != AGENTS.md)"; else fail "10: AGENTS.md.bak wrongly classified as stray and pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/bak")" "not known strays.*AGENTS.md.bak"; then
    pass "10: kept AS forgotten — WARN names AGENTS.md.bak"
else
    fail "10: expected 'not known strays' WARN naming AGENTS.md.bak for feat/bak" "$out"
fi

if [ -d "$WT_SCAN" ]; then pass "11: scanfail worktree kept (fail-closed on unknown state)"; else fail "11: scanfail worktree was pruned (must fail closed)" "$out"; fi
case "$out" in *"feat/scan working-tree scan failed"*) pass "11: WARN reports working-tree scan failed" ;; *) fail "11: expected 'working-tree scan failed' for feat/scan" "$out" ;; esac

if [ ! -d "$WT_PYCACHE" ]; then pass "12: pycache-stray worktree pruned"; else fail "12: pycache-stray worktree NOT pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/pycache")" "discarding untracked strays:.*\.pyc"; then
    pass "12: NOTE names the .pyc stray"
else
    fail "12: expected strays NOTE naming a .pyc file for feat/pycache" "$out"
fi

if [ -d "$WT_PYSRC" ]; then pass "13: .py-source worktree kept (boundary: .py != .pyc)"; else fail "13: .py-source worktree wrongly classified as stray and pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/pysrc")" "not known strays.*vbox.py"; then
    pass "13: kept as forgotten — WARN names vbox.py"
else
    fail "13: expected 'not known strays' WARN naming vbox.py for feat/pysrc" "$out"
fi

pynew_line=$(printf '%s\n' "$out" | grep -F "feat/pynew")
if [ -d "$WT_PYNEW" ]; then pass "14: new-script worktree kept (untracked source blocks prune)"; else fail "14: new-script worktree wrongly pruned (unsaved work would be lost)" "$out"; fi
if grepq "$pynew_line" "not known strays.*newthing.py"; then
    pass "14: kept as forgotten — WARN names newthing.py"
else
    fail "14: expected 'not known strays' WARN naming newthing.py for feat/pynew" "$out"
fi
if grepq "$pynew_line" "newthing.cpython-314.pyc"; then
    fail "14: WARN unexpectedly also names the sibling .pyc — forgotten list should carry only the non-stray source" "$out"
else
    pass "14: WARN does not name the sibling .pyc (only the non-stray source is listed as forgotten)"
fi

if [ ! -d "$WT_VITEST" ]; then pass "15: vitest-output-stray worktree pruned"; else fail "15: vitest-output-stray worktree NOT pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/vitest")" "discarding untracked strays:.*output.json"; then
    pass "15: NOTE names the .vitest output.json stray"
else
    fail "15: expected strays NOTE naming .vitest/json/output.json for feat/vitest" "$out"
fi

if [ ! -d "$WT_SCRATCH" ]; then pass "16: live-gate output and an empty .done: worktree pruned"; else fail "16: worktree with only program output NOT pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/scratch")" "discarding untracked strays:.*gate-e2e/run\.log"; then
    pass "16: NOTE names the live-gate output"
else
    fail "16: expected strays NOTE naming gate-e2e/run.log for feat/scratch" "$out"
fi
for i in "${!OFF_NAMES[@]}"; do
    if [ -f "${OFF_WTS[$i]}/${OFF_NAMES[$i]}" ] && grepq "$(printf '%s\n' "$out" | grep -F "feat/off$i ")" -F "${OFF_NAMES[$i]}"; then
        pass "30: a file written by hand as ${OFF_NAMES[$i]} keeps the worktree and is named"
    else
        fail "30: ${OFF_NAMES[$i]} did not keep its worktree or was not named" "$out"
    fi
done
if [ ! -d "$WT_SEEDED" ]; then pass "31: settings holding only our script's text: worktree pruned"; else fail "31: seeded-settings worktree NOT pruned" "$out"; fi
if [ -f "$WT_EDITED/.claude/settings.local.json" ]; then pass "31: settings edited by hand keep the worktree"; else fail "31: hand-edited settings were removed" "$out"; fi
if [ -f "$WT_BADSET/.claude/settings.local.json" ]; then pass "31: settings that cannot be compared keep the worktree"; else fail "31: unreadable settings were removed" "$out"; fi
if [ -f "$WT_DUP/.claude/settings.local.json" ]; then pass "31: a repeated key hiding a hand-written block keeps the worktree"; else fail "31: hand-written block under a repeated key was removed" "$out"; fi
if [ ! -d "$WT_IGNMARK" ]; then pass "33: an ignored empty marker does not keep the worktree"; else fail "33: ignored empty .done kept the worktree" "$out"; fi
if grepq "$out" -E "kept for T3 threads: 0; worktrees removed: [1-9]"; then pass "32: the run prints the two numbers, also with 0 kept"; else fail "32: no line with the T3 numbers" "$out"; fi
if [ -d "$WT_SCRNEST" ]; then pass "17: nested .pr-body.txt worktree kept"; else fail "17: nested .pr-body.txt worktree was pruned" "$out"; fi
if [ -d "$WT_SCRWIP" ]; then pass "18: tracked-WIP + root scratch worktree kept"; else fail "18: tracked-WIP + root scratch worktree was pruned" "$out"; fi
if [ -d "$WT_SCRPFX" ]; then pass "19: .pr-body-notes/ dir worktree kept"; else fail "19: .pr-body-notes/ dir worktree was pruned" "$out"; fi
if [ -d "$WT_NEST1/.scratch/nested/.git" ]; then pass "20: nested repo under .scratch/ kept"; else fail "20: nested repo under .scratch/ was pruned" "$out"; fi
if [ -d "$WT_NEST2/.himmel-scratch/nested/.git" ]; then pass "21: nested repo under .himmel-scratch/ kept"; else fail "21: nested repo under .himmel-scratch/ was pruned" "$out"; fi
if [ -d "$WT_NEST3/.os-verify-logs-1/nested/.git" ]; then pass "22: nested repo under .os-verify-logs-1/ kept"; else fail "22: nested repo under .os-verify-logs-1/ was pruned" "$out"; fi
if [ -d "$WT_NEST4/.himmel-scratch/nested/.git" ]; then pass "23: nested repo under .himmel-scratch/ kept with the REAL .gitignore"; else fail "23: nested repo under .himmel-scratch/ was pruned with the REAL .gitignore" "$out"; fi
ign_rc=0; git -C "$WT_NEST4" check-ignore -q .himmel-scratch/notes.md || ign_rc=$?
if [ "$ign_rc" -eq 1 ]; then pass "24: the repo .gitignore does not ignore .himmel-scratch"; else fail "24: the repo .gitignore ignores .himmel-scratch (check-ignore rc=$ign_rc)"; fi

left_line=$(printf '%s\n' "$out" | grep -F "feat/left " | grep -F "not known strays" | head -1 || true)
if [ -d "$WT_LEFT" ] && grepq "$left_line" "\.base-qmd-check/scripts/lib/prim\.sh" && grepq "$left_line" "\.superpowers/sdd/skill-vm-run\.log"; then
    pass "25: hand folders keep the worktree and are named"
else
    fail "25: expected feat/left kept and both files named" "$out"
fi
if [ ! -d "$WT_LINK" ]; then pass "25: a node_modules link alone does not keep the worktree"; else fail "25: node_modules-link worktree NOT pruned" "$out"; fi
if [ -f "$SHARED_MODULES/marker" ]; then pass "25: the node_modules symlink target survived the prune"; else fail "25: the node_modules symlink target was deleted" "$out"; fi
if [ -d "$WT_LEFTWIP" ] && grepq "$(cat "$WT_LEFTWIP/README")" changed; then pass "26: leftovers + tracked edit worktree kept, edit intact"; else fail "26: worktree with a real edit was pruned or lost the edit" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/leftwip")" "uncommitted changes.*$WT_LEFTWIP"; then pass "26: WARN reports the kept worktree path"; else fail "26: expected WARN naming the path of feat/leftwip" "$out"; fi
if grepq "$(git -C "$REPO" show "refs/checkpoints/wt-leftwip-autosave:README" 2>/dev/null)" changed; then pass "26: the real edit is saved under refs/checkpoints"; else fail "26: the checkpoint for feat/leftwip does not hold the edited README" "$out"; fi
if [ -d "$WT_LEFTNEW" ] && [ -f "$WT_LEFTNEW/design-note.md" ]; then pass "27: leftovers + untracked real file worktree kept"; else fail "27: worktree with an untracked real file was pruned" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/leftnew")" "design-note\.md"; then pass "27: WARN names the untracked real file"; else fail "27: expected WARN naming design-note.md for feat/leftnew" "$out"; fi
if [ -d "$WT_LEFTNEST/.base-qmd-check/nested/.git" ]; then pass "28: nested repo under .base-qmd-check/ kept"; else fail "28: nested repo under .base-qmd-check/ was pruned" "$out"; fi
if [ -f "$WT_LEFTFILE/scripts/jira/node_modules" ] && [ ! -L "$WT_LEFTFILE/scripts/jira/node_modules" ]; then pass "29: a regular file named node_modules keeps its worktree"; else fail "29: a regular file named node_modules was discarded with its worktree" "$out"; fi
if grepq "$(printf '%s\n' "$out" | grep -F "feat/leftfile")" "not known strays.*scripts/jira/node_modules"; then pass "29: WARN names the regular node_modules file"; else fail "29: expected WARN naming scripts/jira/node_modules for feat/leftfile" "$out"; fi

echo "RUN C: one worktree of a thread, one finished"
WT_OWNED=$(mk_wt wt-owned feat/owned)
WT_FREE=$(mk_wt wt-free feat/free)
grep -vxF '.claude/settings.local.json' "$REPO/.git/info/exclude" > "$TMP_ROOT/exclude"
cp "$TMP_ROOT/exclude" "$REPO/.git/info/exclude"
bash "$SCRIPT_DIR/lib/seed-worktree-local.sh" "$REPO" "$WT_FREE" 2>/dev/null
if grepq "$(git -C "$WT_FREE" status --porcelain --untracked-files=all)" -xF '?? .claude/settings.local.json'; then
    pass "32: the finished worktree holds seeded settings that are untracked, not ignored"
else
    fail "32: setup: no untracked seeded settings in wt-free"
fi
python3 -I - "$HOME/.t3/userdata/statev2.sqlite" "$WT_OWNED" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t1', NULL, NULL, ?)", (json.dumps({"worktreePath": sys.argv[2]}),))
con.commit()
PY
out=$(run_clean)
if [ -d "$WT_OWNED" ] && [ ! -d "$WT_FREE" ] && grepq "$out" -F "kept for T3 threads: 1; worktrees removed: 1"; then
    pass "32: one kept for a thread, one with untracked seeded settings removed, both counted"
else
    fail "32: expected 'kept for T3 threads: 1; worktrees removed: 1'" "$out"
fi

echo "RUN D: a thread's idle worktree that both reclaim paths look at"
export HANDOVER_DIR="$TMP_ROOT/handover-root" HANDOVER_REGISTRY="$TMP_ROOT/handover-registry.json"
mkdir -p "$HANDOVER_DIR"
WT_IDLE="$REPO/.claude/worktrees/idle"
git -C "$REPO" worktree add -q "$WT_IDLE" -b own/idle >/dev/null 2>&1
idle_gd=$(git -C "$WT_IDLE" rev-parse --absolute-git-dir)
touch -t 201901010000 "$WT_IDLE/README"
git -C "$WT_IDLE" update-index --refresh >/dev/null
touch -t 202001010000 "$idle_gd/index" "$idle_gd/HEAD" "$idle_gd/logs/HEAD" "$WT_IDLE"
python3 -I - "$HOME/.t3/userdata/statev2.sqlite" "$WT_IDLE" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t2', NULL, NULL, ?)", (json.dumps({"worktreePath": sys.argv[2]}),))
con.commit()
PY
out=$(run_clean)
if grepq "$out" -F "superseded own/idle ($WT_IDLE): keep-rule:" && grepq "$out" -F "parked own/idle ($WT_IDLE): keep-rule:"; then
    pass "33: both paths reach the idle thread worktree"
else
    fail "33: setup: the two keep lines for own/idle are not both there" "$out"
fi
if [ -d "$WT_IDLE" ] && grepq "$out" -F "kept for T3 threads: 2; worktrees removed: 0"; then
    pass "33: a worktree both paths keep is counted once"
else
    fail "33: expected 'kept for T3 threads: 2; worktrees removed: 0'" "$out"
fi

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
