#!/usr/bin/env bash
# Hermetic test: a registered worktree that backs no open PR and is not held is reclaimed or reported by `worktree.sh prune`.
set -uo pipefail
unset HIMMEL_WORKTREE_CEILING HIMMEL_WORKTREE_ALARM RUN_REPO

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKTREE_SH="$SCRIPT_DIR/worktree.sh"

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
expect() {
    local label="$1" out="$2"; shift 2
    if "$@"; then pass "$label"; else fail "$label" "$out"; fi
}
expect_not() {
    local label="$1" out="$2" rc=0; shift 2
    "$@" || rc=$?
    if [ "$rc" -eq 1 ]; then pass "$label"; else fail "$label" "status=$rc: $out"; fi
}
is_dir() { [ -d "$1" ]; }
is_gone() { [ ! -d "$1" ]; }
is_file() { [ -f "$1" ]; }
rc_of() { printf '%s\n' "$1" | sed -n 's/^rc=//p' | tail -1; }
rc_is() { [ "$(rc_of "$1")" = "$2" ]; }
has_ref() { git -C "$REPO" rev-parse --verify -q "$1" >/dev/null; }
ref_is() { [ "$(git -C "$REPO" rev-parse --verify -q "$1")" = "$2" ]; }

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/himmel-wt-orphans.XXXXXX") || exit 1
# shellcheck source=scripts/lib/canon-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/canon-path.sh"
# shellcheck source=scripts/lib/testlib-fixture-root-guard.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/testlib-fixture-root-guard.sh"
TMP_ROOT=$(canon_path "$TMP_ROOT") || { echo "setup: canon_path failed" >&2; exit 1; }
cd "$TMP_ROOT" || exit 1
export HOME="$TMP_ROOT/home" TMPDIR="$TMP_ROOT"
export HIMMEL_WORKTREE_LOG_DIR="$TMP_ROOT/wtlogs" FRG_CHECK_HOME=1 HIMMEL_TMP_ROOT="$TMP_ROOT/scratch"
mkdir -p "$HOME" "$HIMMEL_TMP_ROOT"
unset T3CODE_HOME T3_USERDATA CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON
case "$(canon_path "$HOME")" in "$TMP_ROOT"/*) ;; *) echo "setup: HOME is not under the fixture root" >&2; exit 1 ;; esac

REPO="$TMP_ROOT/repo"
git init -q --initial-branch=main "$REPO" 2>/dev/null || {
    git init -q "$REPO"
    git -C "$REPO" symbolic-ref HEAD refs/heads/main || true
}
git -C "$REPO" config user.email t@test.com
git -C "$REPO" config user.name t
git -C "$REPO" config maintenance.auto false
printf 'base\n' > "$REPO/README"
git -C "$REPO" add README
git -C "$REPO" commit -q -m "base"
git -C "$REPO" branch -m main 2>/dev/null || true
git -C "$REPO" remote add origin "$TMP_ROOT/origin.git"
git init -q --bare "$TMP_ROOT/origin.git"
WT_HOME="$REPO/.claude/worktrees"
mkdir -p "$WT_HOME"
mkdir -p "$REPO/.git/info" && printf '.claude/logs/\n__pycache__/\n.env\n' >> "$REPO/.git/info/exclude"
push_branch() { git -C "$REPO" push -q origin "$1" >/dev/null 2>&1 || { echo "setup: push $1 failed" >&2; exit 1; }; }
HANDOVER_ROOT="$TMP_ROOT/handover-root"
mkdir -p "$HANDOVER_ROOT"

STUB_DIR="$TMP_ROOT/bin"
mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
if grep -q "auth status" <<<"$args"; then exit 0; fi
if grep -q "repo view" <<<"$args"; then echo "owner/repo"; exit 0; fi
if grep -q "api --paginate repos/owner/repo/pulls" <<<"$args"; then
    if ! grep -q "state=open" <<<"$args"; then
        while IFS=' ' read -r branch sha; do
            printf 'owner/repo\t%s\tmerged\t%s\n' "$branch" "$sha"
        done < <(git for-each-ref --format='%(refname:short) %(objectname)' refs/heads/feat)
    fi
    if ! grep -q "state=open" <<<"$args"; then
        while IFS=' ' read -r branch sha; do
            printf 'owner/repo\t%s\tclosed\t%s\n' "$branch" "$sha"
        done < <(git for-each-ref --format='%(refname:short) %(objectname)' refs/heads/closed)
    fi
    while IFS=' ' read -r branch sha; do
        printf 'owner/repo\t%s\topen\t%s\n' "$branch" "$sha"
    done < <(git for-each-ref --format='%(refname:short) %(objectname)' refs/heads/open)
    if [ -n "${STUB_LATE_PR:-}" ] && grep -q "state=open" <<<"$args"; then printf 'owner/repo\t%s\topen\t%s\n' "${STUB_LATE_PR%% *}" "${STUB_LATE_PR#* }"; fi
    exit 0
fi
exit 0
STUB
chmod +x "$STUB_DIR/gh"

mk_wt() {
    local name="$1" branch="$2" wt="$WT_HOME/$1"
    git -C "$REPO" worktree add -q "$wt" -b "$branch" >/dev/null 2>&1 || { echo "setup: worktree add $name failed" >&2; exit 1; }
    if [ "${3:-0}" = "1" ]; then
        printf '%s\n' "$name" > "$wt/$name.txt"
        { git -C "$wt" add "$name.txt" && git -C "$wt" commit -q -m "$name"; } || { echo "setup: commit in $name failed" >&2; exit 1; }
    fi
    echo "$wt"
}
mk_detached() {
    local name="$1" wt="$WT_HOME/$1"
    git -C "$REPO" worktree add -q --detach "$wt" main >/dev/null 2>&1 || { echo "setup: worktree add $name failed" >&2; exit 1; }
    if [ "${2:-0}" = "1" ]; then
        printf '%s\n' "$name" > "$wt/$name.txt"
        { git -C "$wt" add "$name.txt" && git -C "$wt" commit -q -m "$name"; } || { echo "setup: commit in $name failed" >&2; exit 1; }
    fi
    echo "$wt"
}

run_wt() {
    frg_check "$TMP_ROOT" "${RUN_REPO:-$REPO}" || return 1
    (
        export PATH="${RACE_PATH:+$RACE_PATH:}$STUB_DIR:$PATH"
        export FORGE=github
        export HANDOVER_DIR="$HANDOVER_ROOT"
        export HIMMEL_CONFIG_DIR="$TMP_ROOT/himmelcfg"
        export WORKTREE_ORPHAN_HOURS="${WORKTREE_ORPHAN_HOURS-0}"
        cd "${RUN_REPO:-$REPO}" || exit 1
        set +e
        out=$(bash "$WORKTREE_SH" "$@" 2>&1)
        rc=$?
        printf '%s\nrc=%s\n' "$out" "$rc"
    )
}

echo "CASE 1: fleet prune reclaims an idle detached tree"
WT_DET=$(mk_detached det-off 1) || exit 1
DET_TIP=$(git -C "$WT_DET" rev-parse HEAD)
WT_DET_MAIN=$(mk_detached det-main) || exit 1
WT_DET_DIRTY=$(mk_detached det-dirty) || exit 1
printf 'changed\n' >> "$WT_DET_DIRTY/README"
WT_DET_IGN=$(mk_detached det-ignored) || exit 1
printf '.env\n' >> "$(git -C "$WT_DET_IGN" rev-parse --git-common-dir)/info/exclude"
printf 'SECRET=1\n' > "$WT_DET_IGN/.env"
WT_MERGED=$(mk_wt merged feat/merged 1) || exit 1
WT_LOCALONLY=$(mk_wt localonly fix/local-only 1) || exit 1
LOCAL_TIP=$(git -C "$WT_LOCALONLY" rev-parse HEAD)
WT_DET_ONLOCAL="$WT_HOME/det-onlocal"
git -C "$REPO" worktree add -q --detach "$WT_DET_ONLOCAL" "$LOCAL_TIP" >/dev/null 2>&1 || { echo "setup: worktree add det-onlocal failed" >&2; exit 1; }
BRANCHES_BEFORE=$(git -C "$REPO" for-each-ref --format='%(refname)' refs/heads | grep -v '^refs/heads/feat/merged$')

out=$(run_wt prune)
expect "1: rc=0" "$out" rc_is "$out" 0
expect "1: detached tree with a commit on no ref is kept (push rule)" "$out" is_dir "$WT_DET"
expect "1: its KEEP row names class=unpushed" "$out" grepq "$out" -E "class=unpushed path=$WT_DET"
expect_not "1: its tip is no longer pinned to wip/detached-<sha12>" "$out" has_ref "refs/heads/wip/detached-${DET_TIP:0:12}"
expect "1: detached tree already on main reclaimed" "$out" is_gone "$WT_DET_MAIN"
expect_not "1: a tip already on main gets no pin" "$out" has_ref "refs/heads/wip/detached-$(git -C "$REPO" rev-parse main | cut -c1-12)"
expect "1: dirty detached tree kept" "$out" is_dir "$WT_DET_DIRTY"
expect "1: dirty detached file survives" "$out" grepq "$(cat "$WT_DET_DIRTY/README")" changed
expect "1: dirty detached tree checkpointed" "$out" has_ref "refs/checkpoints/det-dirty-autosave"
expect "1: detached tree with ignored user data kept" "$out" is_dir "$WT_DET_IGN"
expect "1: ignored .env still present" "$out" test -f "$WT_DET_IGN/.env"
expect "1: control: merged branch tree still pruned" "$out" is_gone "$WT_MERGED"
BRANCHES_AFTER=$(git -C "$REPO" for-each-ref --format='%(refname)' refs/heads | grep -v '^refs/heads/wip/detached-')
expect "1: no branch ref deleted by a detached reclaim" "$out" test "$BRANCHES_BEFORE" = "$BRANCHES_AFTER"
expect "1: no-PR tree with an unpushed commit is kept" "$out" is_dir "$WT_LOCALONLY"
expect "1: its KEEP row names class=unpushed" "$out" grepq "$out" -E "class=unpushed path=$WT_LOCALONLY"
expect "1: unpushed local-only ref still at its tip" "$out" ref_is refs/heads/fix/local-only "$LOCAL_TIP"
expect "1: detached tree on a local-only tip is kept" "$out" is_dir "$WT_DET_ONLOCAL"
expect "1: its KEEP row names class=unpushed" "$out" grepq "$out" -E "class=unpushed path=$WT_DET_ONLOCAL"
expect_not "1: a tip a local ref reaches gets no extra pin" "$out" has_ref "refs/heads/wip/detached-${LOCAL_TIP:0:12}"

echo "CASE 2: idle gate"
WT_FRESH=$(mk_detached det-fresh) || exit 1
out=$(WORKTREE_ORPHAN_HOURS=1 run_wt prune)
expect "2: rc=0" "$out" rc_is "$out" 0
expect "2: freshly used detached tree kept under a 1h gate" "$out" is_dir "$WT_FRESH"

echo "CASE 3: --only <detached>"
out=$(WORKTREE_ORPHAN_HOURS=1 run_wt prune --only "$WT_FRESH")
expect "3: rc=0" "$out" rc_is "$out" 0
expect "3: --only reclaimed the detached tree" "$out" is_gone "$WT_FRESH"

RACE_DIR="$TMP_ROOT/race-bin"
mkdir -p "$RACE_DIR"
cat > "$RACE_DIR/git" <<'SHIM'
#!/usr/bin/env bash
if [ ! -e "$RACE_DONE" ] && [[ " $* " == *" $RACE_ON "* ]]; then
    : > "$RACE_DONE"
    "$REAL_GIT" -C "$RACE_WT" commit -q --allow-empty -m race >/dev/null 2>&1
fi
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$RACE_DIR/git"
WT_RACE=$(mk_detached det-race) || exit 1
out=$(RACE_ON="for-each-ref --contains" REAL_GIT="$(command -v git)" RACE_WT="$WT_RACE" RACE_DONE="$TMP_ROOT/race-done" RACE_PATH="$RACE_DIR" run_wt prune --only "$WT_RACE")
RACE_TIP=$(git -C "$WT_RACE" rev-parse HEAD 2>/dev/null || true)
expect "3: the race fired" "$out" test -e "$TMP_ROOT/race-done"
expect "3: a detached tree whose HEAD moved during the prune is kept" "$out" is_dir "$WT_RACE"
expect "3: its new commit is still checked out" "$out" test "$(git -C "$WT_RACE" log -1 --format=%s 2>/dev/null)" = race
expect "3: the moved tree is reported" "$out" grepq "$out" "moved during prune"
[ -z "$RACE_TIP" ] || git -C "$REPO" worktree remove --force "$WT_RACE" >/dev/null 2>&1
WT_BRACE=$(mk_wt brace feat/brace 1) || exit 1
out=$(RACE_ON="status --porcelain --untracked-files=no" REAL_GIT="$(command -v git)" RACE_WT="$WT_BRACE" RACE_DONE="$TMP_ROOT/brace-done" RACE_PATH="$RACE_DIR" run_wt prune --only "$WT_BRACE")
expect "3: the branch race fired" "$out" test -e "$TMP_ROOT/brace-done"
expect "3: a merged tree whose branch moved during the prune is kept" "$out" is_dir "$WT_BRACE"
expect "3: its branch still holds the new commit" "$out" test "$(git -C "$REPO" log -1 --format=%s feat/brace 2>/dev/null)" = race
expect "3: the moved branch is reported" "$out" grepq "$out" "feat/brace moved during prune"
git -C "$REPO" worktree remove --force "$WT_BRACE" >/dev/null 2>&1

echo "CASE 4: prune --orphans"
WT_NOPR=$(mk_wt nopr fix/no-pr 1) || exit 1
WT_MDIRTY=$(mk_wt mdirty feat/mdirty 1) || exit 1
printf 'changed\n' >> "$WT_MDIRTY/README"
WT_OPEN=$(mk_wt openpr open/live 1) || exit 1
WT_LOCKED=$(mk_wt locked fix/locked 1) || exit 1
git -C "$REPO" worktree lock "$WT_LOCKED" >/dev/null 2>&1
WT_RESUME=$(mk_wt resumed fix/resumed 1) || exit 1
ln -s "$TMP_ROOT" "$TMP_ROOT/link" || exit 1
printf -- '---\nresume_cwd: %s\n---\n\n# resume\n' "$TMP_ROOT/link${WT_RESUME#"$TMP_ROOT"}" > "$HANDOVER_ROOT/ACME-1-N1b-x-RESUME.md"
WT_OLDRESUME=$(mk_wt oldresume fix/old-resume 1) || exit 1
printf -- '---\nresume_cwd: %s\n---\n' "$WT_OLDRESUME" > "$HANDOVER_ROOT/ACME-2-N2b-x-RESUME.md"
age_ts() { date -d "$1" +%Y%m%d%H%M 2>/dev/null || date -v"$2" +%Y%m%d%H%M; } # gnu-ok: BSD date -v is the fallback
old_ts=$(age_ts '30 days ago' '-30d') || { echo "setup: no date form for 30 days ago" >&2; exit 1; }
touch -t "$old_ts" "$HANDOVER_ROOT/ACME-2-N2b-x-RESUME.md" || { echo "setup: touch -t failed" >&2; exit 1; }

out=$(run_wt prune --orphans)
expect "4: rc=1 on an orphan" "$out" rc_is "$out" 1
expect "4: no-PR branch tree flagged" "$out" grepq "$out" -F "ORPHAN $WT_NOPR branch=fix/no-pr"
expect "4: merged dirty tree flagged with its dirt count" "$out" grepq "$out" -E "ORPHAN $WT_MDIRTY branch=feat/mdirty dirty=1 "
expect "4: dirty detached tree flagged" "$out" grepq "$out" -E "ORPHAN $WT_DET_DIRTY branch=detached:[0-9a-f]{12} dirty=1 "
expect "4: a RESUME brief older than the hold flags again" "$out" grepq "$out" -F "ORPHAN $WT_OLDRESUME "
expect_not "4: open-PR tree not flagged" "$out" grepq "$out" -F "ORPHAN $WT_OPEN "
expect_not "4: locked tree not flagged" "$out" grepq "$out" -F "ORPHAN $WT_LOCKED "
expect_not "4: RESUME-held tree not flagged" "$out" grepq "$out" -F "ORPHAN $WT_RESUME "
expect_not "4: primary never flagged" "$out" grepq "$out" -F "ORPHAN $REPO "
expect "4: read-only: flagged trees untouched" "$out" is_dir "$WT_NOPR"
expect "4: read-only: merged dirty tree untouched" "$out" is_dir "$WT_MDIRTY"

out=$(WORKTREE_ORPHAN_HOURS=1 run_wt prune --orphans)
expect "4b: a tree touched within the idle window is held" "$out" rc_is "$out" 0

echo "CASE 5: ceiling alarm"
out=$(HIMMEL_WORKTREE_ALARM=2 WORKTREE_ORPHAN_HOURS=1 run_wt prune --orphans)
expect "5: rc=1 at the alarm" "$out" rc_is "$out" 1
expect "5: CEILING line names live/ceiling" "$out" grepq "$out" -E "^CEILING [0-9]+/100 worktrees \(alarm at 2\)"
out=$(HIMMEL_WORKTREE_ALARM=99 WORKTREE_ORPHAN_HOURS=1 run_wt prune --orphans)
expect_not "5: no CEILING line under the alarm" "$out" grepq "$out" "^CEILING"

mkdir -p "$TMP_ROOT/himmelcfg"
printf '{"policy":{"HIMMEL_WORKTREE_CEILING":900,"HIMMEL_WORKTREE_ALARM":2}}\n' > "$TMP_ROOT/himmelcfg/config.json"
out=$(HIMMEL_WORKTREE_ALARM=99 WORKTREE_ORPHAN_HOURS=1 run_wt prune --orphans)
expect "5b: config alarm beats a higher env alarm" "$out" grepq "$out" -E "^CEILING [0-9]+/900 worktrees \(alarm at 2\)"
rm -f "$TMP_ROOT/himmelcfg/config.json"

mkdir -p "$TMP_ROOT/t3home/.t3/worktrees/proj"
git -C "$REPO" worktree add -q -b fix/t3-live "$TMP_ROOT/t3home/.t3/worktrees/proj/t3live" >/dev/null 2>&1 || { echo "setup: t3 worktree add failed" >&2; exit 1; }
CLAUDE_LIVE=$(git -C "$REPO" worktree list --porcelain | grep -c "^worktree $REPO/.claude/worktrees/" || true)
out=$(HOME="$TMP_ROOT/t3home" HIMMEL_WORKTREE_ALARM=$((CLAUDE_LIVE + 1)) WORKTREE_ORPHAN_HOURS=1 run_wt prune --orphans)
expect "5c: a t3 worktree counts toward the alarm" "$out" grepq "$out" -E "^CEILING $((CLAUDE_LIVE + 1))/100 worktrees \(alarm at $((CLAUDE_LIVE + 1))\)"
out=$(HOME="$TMP_ROOT/t3home" HIMMEL_WORKTREE_ALARM=$((CLAUDE_LIVE + 2)) WORKTREE_ORPHAN_HOURS=1 run_wt prune --orphans)
expect_not "5c: the alarm holds one past the combined count" "$out" grepq "$out" "^CEILING"
expect "5c: the sweep below the alarm ran to its end" "$out" grepq "$out" -E "^rc=[01]$"
expect_not "5c: the sweep below the alarm reports no counting error" "$out" grepq "$out" "SWEEP-ERROR (orphans) the live worktree count"
git -C "$REPO" worktree remove --force "$TMP_ROOT/t3home/.t3/worktrees/proj/t3live" >/dev/null 2>&1 || true
git -C "$REPO" branch -d fix/t3-live >/dev/null 2>&1 || true

echo "CASE 6: --orphans takes no other flag"
out=$(run_wt prune --orphans --dry-run)
expect "6: --orphans --dry-run refused" "$out" rc_is "$out" 1
expect "6: refusal names --orphans" "$out" grepq "$out" -- "--orphans"

echo "CASE 7: fleet prune reclaims an idle clean branch tree with no open PR"
git -C "$REPO" push -q origin main >/dev/null 2>&1 || { echo "setup: push main failed" >&2; exit 1; }
WT_PARK=$(mk_wt park fix/park 1) || exit 1
push_branch fix/park
WT_PARK_LOCAL=$(mk_wt parklocal fix/park-local 1) || exit 1
WT_PARK_MAIN=$(mk_wt parkmain fix/park-main) || exit 1
WT_PARK_DIRTY=$(mk_wt parkdirty fix/park-dirty 1) || exit 1
printf 'wip\n' > "$WT_PARK_DIRTY/untracked.txt"
WT_PARK_MOD=$(mk_wt parkmod fix/park-mod 1) || exit 1
printf 'changed\n' >> "$WT_PARK_MOD/README"
WT_PARK_DOC=$(mk_wt parkdoc fix/park-doc 1) || exit 1
WT_PARK_DOC2=$(mk_wt parkdoc2 fix/park-doc-2 1) || exit 1
push_branch fix/park-doc-2
push_branch fix/park-doc
printf -- '---\nresume_cwd: %s/elsewhere\n---\n\nbranch fix/park-doc\n' "$TMP_ROOT" > "$HANDOVER_ROOT/worker-live.md"
HANDOVER_DIR="$HANDOVER_ROOT" bash "$SCRIPT_DIR/handover/queue-lock.sh" acquire "$HANDOVER_ROOT/worker-live.md" "orphans-test-$$" >/dev/null 2>&1 \
    || { echo "setup: queue-lock acquire failed" >&2; exit 1; }
{ mkdir -p "$REPO/.git/info" && printf '.env.local\nnode_modules/\n' >> "$REPO/.git/info/exclude"; } \
    || { echo "setup: write info/exclude failed" >&2; exit 1; }
WT_PARK_IGN=$(mk_wt parkign fix/park-ign 1) || exit 1
printf 'secret\n' > "$WT_PARK_IGN/.env.local" || { echo "setup: .env.local failed" >&2; exit 1; }
git -C "$WT_PARK_IGN" check-ignore -q .env.local || { echo "setup: .env.local is not ignored" >&2; exit 1; }
WT_PARK_NM=$(mk_wt parknm fix/park-nm 1) || exit 1
push_branch fix/park-nm
{ mkdir "$WT_PARK_NM/node_modules" && printf 'x\n' > "$WT_PARK_NM/node_modules/pkg.js"; } \
    || { echo "setup: node_modules fixture failed" >&2; exit 1; }
git -C "$WT_PARK_NM" check-ignore -q node_modules/pkg.js || { echo "setup: node_modules is not ignored" >&2; exit 1; }
PARK_TIP=$(git -C "$REPO" rev-parse fix/park)
out=$(WORKTREE_ORPHAN_HOURS=1 run_wt prune)
expect "7: rc=0 under a 1h gate" "$out" rc_is "$out" 0
expect "7: a parked tree touched within the idle window is kept" "$out" is_dir "$WT_PARK"
out=$(run_wt prune --dry-run)
expect "7: dry-run names the parked tree" "$out" grepq "$out" -F "would reclaim parked fix/park"
expect "7: dry-run names its checkpoint and writes none" "$out" grepq "$out" -F "would checkpoint $WT_PARK -> refs/checkpoints/park-reclaim"
expect_not "7: dry-run wrote no -reclaim ref" "$out" has_ref refs/checkpoints/park-reclaim
expect "7: dry-run removes nothing" "$out" is_dir "$WT_PARK"
out=$(run_wt prune)
expect "7: rc=0" "$out" rc_is "$out" 0
expect "7: clean parked tree with a pushed commit reclaimed" "$out" is_gone "$WT_PARK"
expect "7: its branch still holds the commit" "$out" ref_is fix/park "$PARK_TIP"
expect "7: a -reclaim checkpoint parents its tip" "$out" test "$(git -C "$REPO" rev-parse --verify -q refs/checkpoints/park-reclaim^1)" = "$PARK_TIP"
expect "7: a parked tree whose commit is on no remote is kept" "$out" is_dir "$WT_PARK_LOCAL"
expect "7: its KEEP row names class=unpushed" "$out" grepq "$out" -E "class=unpushed path=$WT_PARK_LOCAL"
expect "7: clean parked tree with no commit reclaimed" "$out" is_gone "$WT_PARK_MAIN"
expect "7: its branch ref is kept" "$out" has_ref fix/park-main
expect "7: a parked tree with an untracked file is kept" "$out" is_dir "$WT_PARK_DIRTY"
expect "7: a parked tree with a tracked change is kept" "$out" is_dir "$WT_PARK_MOD"
expect "7: a parked tree holding an ignored non-disposable file is kept" "$out" is_dir "$WT_PARK_IGN"
expect "7: its ignored file survives" "$out" is_file "$WT_PARK_IGN/.env.local"
expect "7: a parked tree holding only disposable ignored content is reclaimed" "$out" is_gone "$WT_PARK_NM"
expect "7: the open-PR tree is kept" "$out" is_dir "$WT_OPEN"
expect "7: the locked tree is kept" "$out" is_dir "$WT_LOCKED"
expect "7: the RESUME-held tree is kept" "$out" is_dir "$WT_RESUME"
expect "7: the reclaim names the kept branch and its unpushed commits" "$out" grepq "$out" -F "branch fix/park kept (0 unpushed commit(s))"
expect "7: a no-commit branch reports 0 unpushed" "$out" grepq "$out" -F "branch fix/park-main kept (0 unpushed commit(s))"
expect "7: a tree whose branch a live worker doc names is kept" "$out" is_dir "$WT_PARK_DOC"
expect "7: a branch that only shares the doc's branch prefix is reclaimed" "$out" is_gone "$WT_PARK_DOC2"
HANDOVER_DIR="$HANDOVER_ROOT" bash "$SCRIPT_DIR/handover/queue-lock.sh" release "$HANDOVER_ROOT/worker-live.md" >/dev/null 2>&1 || true

WT_PARK_UNREAD=$(mk_wt parkunread fix/park-unread 1) || exit 1
printf -- '---\nresume_cwd: %s/elsewhere\n---\n\nbranch fix/other\n' "$TMP_ROOT" > "$HANDOVER_ROOT/worker-unread.md"
HANDOVER_DIR="$HANDOVER_ROOT" bash "$SCRIPT_DIR/handover/queue-lock.sh" acquire "$HANDOVER_ROOT/worker-unread.md" "orphans-test-unread-$$" >/dev/null 2>&1 \
    || { echo "setup: queue-lock acquire failed" >&2; exit 1; }
chmod 000 "$HANDOVER_ROOT/worker-unread.md"
if [ -r "$HANDOVER_ROOT/worker-unread.md" ]; then
    echo "    SKIP: 7: permission bits do not bind this user (root), unreadable-lock rows not run"
    chmod 600 "$HANDOVER_ROOT/worker-unread.md"
else
    out=$(run_wt prune)
    chmod 600 "$HANDOVER_ROOT/worker-unread.md"
    expect "7: a parked tree is kept when a live lock doc cannot be read" "$out" is_dir "$WT_PARK_UNREAD"
    WT_PARK_UNREAD2=$(mk_wt parkunread2 fix/park-unread-2 1) || exit 1
    chmod 000 "$HANDOVER_ROOT"/.locks/queue/*.lock/owner.json
    out=$(run_wt prune)
    chmod 600 "$HANDOVER_ROOT"/.locks/queue/*.lock/owner.json
    expect "7: a parked tree is kept when a lock's owner.json cannot be read" "$out" is_dir "$WT_PARK_UNREAD2"
    WT_PARK_UNREAD3=$(mk_wt parkunread3 fix/park-unread-3 1) || exit 1
    chmod 600 "$HANDOVER_ROOT"/.locks/queue/*.lock
    out=$(run_wt prune)
    chmod 700 "$HANDOVER_ROOT"/.locks/queue/*.lock
    expect "7: a parked tree is kept when a lock directory cannot be searched" "$out" is_dir "$WT_PARK_UNREAD3"
fi
HANDOVER_DIR="$HANDOVER_ROOT" bash "$SCRIPT_DIR/handover/queue-lock.sh" release "$HANDOVER_ROOT/worker-unread.md" >/dev/null 2>&1 || true

echo "CASE 8: --dry-run is read-only (no rename probe, no index rewrite)"
git -C "$REPO" worktree list --porcelain | sed -n 's/^worktree //p' | grep -F "$WT_HOME/" | while IFS= read -r stale_wt; do
    git -C "$REPO" worktree remove --force "$stale_wt" >/dev/null 2>&1 || true
done
WT_RO=$(mk_detached ro-det) || exit 1
WT_RO_GD=$(git -C "$WT_RO" rev-parse --absolute-git-dir)
touch "$WT_RO/README"
touch -t 202001010000 "$WT_RO_GD/index"
MV_LOG="$TMP_ROOT/mv.log"
MV_SHIM="$TMP_ROOT/mv-bin"
mkdir -p "$MV_SHIM"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\nexec %s "$@"\n' "$MV_LOG" "$(command -v mv)" > "$MV_SHIM/mv"
chmod +x "$MV_SHIM/mv"
stat_sig() { stat -c '%i %y' "$@" 2>/dev/null || stat -f '%i %m' "$@"; }
SIG_PARENT_BEFORE=$(stat_sig "$WT_HOME")
SIG_INDEX_BEFORE=$(stat_sig "$WT_RO_GD/index")
out=$(RACE_PATH="$MV_SHIM" WORKTREE_ORPHAN_HOURS=0 run_wt prune --dry-run)
expect "8: rc=0" "$out" rc_is "$out" 0
expect "8: the idle detached tree was planned for reclaim" "$out" grepq "$out" "would reclaim detached.*ro-det"
expect "8: no mv ran during --dry-run" "$out" test ! -s "$MV_LOG"
expect "8: the worktrees parent dir was not modified" "$out" test "$SIG_PARENT_BEFORE" = "$(stat_sig "$WT_HOME")"
expect "8: the git index was not rewritten" "$out" test "$SIG_INDEX_BEFORE" = "$(stat_sig "$WT_RO_GD/index")"
expect "8: the tree is still present" "$out" is_dir "$WT_RO"
git -C "$REPO" worktree remove --force "$WT_RO" >/dev/null 2>&1 || true

echo "CASE 9: a huge untracked list is classified fast and printed capped"
WT_BIG=$(mk_wt big feat/big 1) || exit 1
mkdir "$WT_BIG/junk" || exit 1
seq 1 5000 | sed 's#^#junk/f#' | (cd "$WT_BIG" && xargs touch) || { echo "setup: junk fixture failed" >&2; exit 1; }
BIG_LOGS="$TMP_ROOT/wtlogs"
now_ms() { perl -MTime::HiRes=time -e 'printf "%d", time() * 1000'; }
elapsed_under_2s() {
    case "$t0$t1" in ''|*[!0-9]*) return 1 ;; esac
    [ -n "$t0" ] && [ -n "$t1" ] && [ $((t1 - t0)) -lt 2000 ]
}
t0=$(now_ms)
out=$(HIMMEL_WORKTREE_LOG_DIR="$BIG_LOGS" run_wt prune --only "$WT_BIG")
t1=$(now_ms)
big_line=$(printf '%s\n' "$out" | grep "^WARN.*feat/big" | head -1)
expect "9: --only reports the kept tree as not pruned (rc=1)" "$out" rc_is "$out" 1
expect "9: the tree with unknown untracked files is kept" "$out" is_dir "$WT_BIG"
expect "9: the line names the first files and the overflow count" "$out" grepq "$big_line" -F "(+4995 more"
expect "9: the line is at most 200 bytes beyond the worktree path" "$out" test $(( ${#big_line} - ${#WT_BIG} )) -le 200
expect "9: classify + report under 2 seconds" "$out" elapsed_under_2s
expect "9: the full list is in a log under the log dir" "$out" test "$(cat "$BIG_LOGS"/*.log 2>/dev/null | grep -c 'junk/f')" -ge 5000
expect "9: the output names the log" "$out" grepq "$out" -F "$BIG_LOGS"
DRY_LOGS="$TMP_ROOT/dry-logs"
out=$(HIMMEL_WORKTREE_LOG_DIR="$DRY_LOGS" run_wt prune --dry-run --only "$WT_BIG")
expect "9: --dry-run on the same tree still reports it" "$out" grepq "$out" -F "(+4995 more"
expect "9: --dry-run creates no log file or log directory" "$out" test ! -e "$DRY_LOGS"
git -C "$REPO" worktree remove --force "$WT_BIG" >/dev/null 2>&1 || true

echo "CASE 10: one ignorable list (.done, test-temp dirs) for merged trees"
WT_DONE=$(mk_wt donemark feat/donemark 1) || exit 1
: > "$WT_DONE/.done"
WT_TMPD=$(mk_wt tmpdirs feat/tmpdirs 1) || exit 1
mkdir "$WT_TMPD/.n71001-tmp" "$WT_TMPD/.red-base" || exit 1
printf 'x\n' > "$WT_TMPD/.n71001-tmp/a.txt"
printf 'x\n' > "$WT_TMPD/.red-base/b.txt"
: > "$WT_TMPD/.new"
WT_NEWM=$(mk_wt newmark feat/newmark 1) || exit 1
: > "$WT_NEWM/.new"
WT_REAL=$(mk_wt realnote feat/realnote 1) || exit 1
printf 'x\n' > "$WT_REAL/notes.txt"
WT_NTMP=$(mk_wt ntmp feat/ntmp 1) || exit 1
mkdir -p "$WT_NTMP/.n7x-tmp/deep" || exit 1
printf 'x\n' > "$WT_NTMP/.n7x-tmp/deep/keep.txt"
out=$(run_wt prune --dry-run)
expect "10: a non-numeric .n<name>-tmp dir still blocks the prune" "$out" grepq "$out" "feat/ntmp.*not known strays.*keep.txt"
expect "10: merged tree holding only .done is prunable" "$out" grepq "$out" -F "would prune feat/donemark"
expect "10: hand-made temp folders block the prune" "$out" grepq "$out" "feat/tmpdirs.*not known strays.*a.txt"
expect "10: merged tree holding only an empty .new is prunable" "$out" grepq "$out" -F "would prune feat/newmark"
expect "10: a real untracked file still blocks the prune" "$out" grepq "$out" "feat/realnote.*not known strays.*notes.txt"
expect "10: dry-run left the .done tree in place" "$out" is_dir "$WT_DONE"
WT_DET_PY=$(mk_detached detpy) || exit 1
printf '__pycache__/\n.claude/logs/\n' >> "$(git -C "$WT_DET_PY" rev-parse --git-common-dir)/info/exclude"
mkdir -p "$WT_DET_PY/__pycache__" "$WT_DET_PY/.claude/logs"
printf 'x\n' > "$WT_DET_PY/__pycache__/m.pyc"
printf 'x\n' > "$WT_DET_PY/.claude/logs/l.log"
out=$(run_wt prune --dry-run)
expect "10: detached tree holding only __pycache__ and .claude/logs ignored dirs is reclaimable" "$out" grepq "$out" "would reclaim detached.*detpy"

echo "CASE 10b: --merged-idle-hours keeps a merged tree until it was left alone that long"
WT_MI_NEW=$(mk_wt minew feat/minew 1) || exit 1
WT_MI_OLD=$(mk_wt miold feat/miold 1) || exit 1
ts_25h=$(age_ts '25 hours ago' '-25H') || { echo "setup: no date form for 25 hours ago" >&2; exit 1; }
MI_GD=$(git -C "$WT_MI_OLD" rev-parse --absolute-git-dir) || exit 1
touch -t "$ts_25h" "$WT_MI_OLD" "$MI_GD/index" "$MI_GD/HEAD" "$MI_GD/logs/HEAD" || exit 1
out=$(run_wt prune --dry-run)
expect "10b: without the flag a merged tree of this minute is prunable" "$out" grepq "$out" -F "would prune feat/minew"
out=$(run_wt prune --dry-run --merged-idle-hours 24)
expect "10b: a merged tree of this minute waits" "$out" grepq "$out" -F "KEEP clean-garden: feat/minew ($WT_MI_NEW): merged, but it had git activity within 24 hours"
expect "10b: a merged tree untouched for 25 hours is prunable" "$out" grepq "$out" -F "would prune feat/miold"
out=$(run_wt prune --merged-idle-hours 24)
expect "10b: the real run keeps the one of this minute" "$out" is_dir "$WT_MI_NEW"
expect "10b: the real run removes the one untouched for 25 hours" "$out" is_gone "$WT_MI_OLD"
out=$(run_wt prune --only "$WT_MI_NEW" --merged-idle-hours 24)
expect "10b: the flag is refused with --only" "$out" grepq "$out" -F -- "--merged-idle-hours belongs to a fleet prune"
out=$(run_wt prune --merged-idle-hours soon)
expect "10b: a value that is no number is refused" "$out" grepq "$out" -F -- "--merged-idle-hours: needs whole hours"

echo "CASE 10c: a folder that plainly stays costs no git call of its own"
COUNT_BIN="$TMP_ROOT/count-bin"; GIT_CALLS="$TMP_ROOT/git-calls"
mkdir -p "$COUNT_BIN" "$TMP_ROOT/plain"
cat > "$COUNT_BIN/git" <<STUB
#!/bin/sh
echo x >> "$GIT_CALLS"
exec "$(command -v git)" "\$@"
STUB
cat > "$COUNT_BIN/sleep" <<STUB
#!/bin/sh
echo "\$1" >> "$TMP_ROOT/pauses"
STUB
chmod +x "$COUNT_BIN/git" "$COUNT_BIN/sleep"
git_calls() {
    : > "$GIT_CALLS"
    out=$(RACE_PATH="$COUNT_BIN" WORKTREE_ORPHAN_HOURS=6 run_wt prune --dry-run --no-accounting --merged-idle-hours 24)
    wc -l < "$GIT_CALLS"
}
would_go() { grep -oE 'would (prune|reclaim) .*' <<<"$1" | sort; }
calls_few=$(git_calls)
for n in 1 2 3 4; do
    mk_wt "fresh$n" "feat/fresh$n" 1 > /dev/null || exit 1
    mk_wt "busy$n" "open/busy$n" 1 > /dev/null || exit 1
    mk_wt "young$n" "wip/young$n" 1 > /dev/null || exit 1
    git -C "$REPO" worktree add -q "$TMP_ROOT/plain/p$n" -b "wip/plain$n" || exit 1
done
calls_many=$(git_calls)
out=$(WORKTREE_ORPHAN_HOURS=6 run_wt prune --dry-run --no-accounting --merged-idle-hours 24)
expect "10c: git was counted" "$out" test "$calls_few" -gt 0
expect "10c: 16 more folders that stay, no more git calls ($calls_few, then $calls_many)" "$out" test "$calls_many" -le "$calls_few"
expect "10c: a fresh merged one still says why it stays" "$out" grepq "$out" -F "KEEP clean-garden: feat/fresh3 ($WT_HOME/fresh3): merged, but it had git activity within 24 hours"
full=$(WORKTREE_ORPHAN_HOURS=6 run_wt prune --dry-run --no-accounting --merged-idle-hours 24 --verbose)
expect "10c: the folder-by-folder look names the same folders to remove" "$out" test "$(would_go "$out")" = "$(would_go "$full")"
: > "$TMP_ROOT/pauses"
out=$(RACE_PATH="$COUNT_BIN" WORKTREE_ORPHAN_HOURS=6 run_wt prune --dry-run --no-accounting --merged-idle-hours 24 --pause 7)
looked=$(grep -cx 7 "$TMP_ROOT/pauses")
trees=$(git -C "$REPO" worktree list | wc -l)
expect "10c: --pause waits before the closer looks, not before the 16 folders that plainly stay ($looked of $trees)" "$out" test "$looked" -gt 0 -a "$looked" -le $((trees - 17))
expect "10c: a project that gets the clean-up gets its look ahead too" "" grep -qx "  scripts/lib/worktree-lookahead.py" "$SCRIPT_DIR/adopt.sh"
if [ "$(uname -s)" = Linux ]; then
    SLOW_BIN="$TMP_ROOT/slow-bin"; mkdir -p "$SLOW_BIN"
    cat > "$SLOW_BIN/sleep" <<STUB
#!/bin/sh
: > "$TMP_ROOT/pausing"
while [ ! -e "$TMP_ROOT/entered" ]; do /bin/sleep 0.1; done
STUB
    chmod +x "$SLOW_BIN/sleep"
    (
        RACE_PATH="$SLOW_BIN" run_wt prune --dry-run --no-accounting --pause 1 > "$TMP_ROOT/entered.log" 2>&1 & p=$!
        while [ ! -e "$TMP_ROOT/pausing" ] && kill -0 "$p" 2>/dev/null; do sleep 0.1; done
        cd "$WT_HOME/fresh1" || echo "could not enter"; : > "$TMP_ROOT/entered"
        wait "$p"
    )
    out=$(cat "$TMP_ROOT/entered.log")
    expect "10c: a folder that a parent process enters during the run stays" "$out" grepq "$out" -F "KEEP clean-garden: feat/fresh1 ($WT_HOME/fresh1): the caller's own working directory, or one of its parent processes"
    expect "10c: another merged one goes in that run" "$out" grepq "$out" -F "would prune feat/fresh2"
fi
out=$(run_wt prune --pause soon)
expect "10c: --pause wants a number" "$out" grepq "$out" -F -- "--pause: needs whole seconds"
for n in 1 2 3 4; do
    for w in "$WT_HOME/fresh$n" "$WT_HOME/busy$n" "$WT_HOME/young$n" "$TMP_ROOT/plain/p$n"; do git -C "$REPO" worktree remove --force "$w" || exit 1; done
done

echo "CASE 11: a prune stopped by its time bound stops between trees and keeps unvisited stuck rows"
STUCK_TSV="$REPO/.git/sweep-health/stuck.tsv"
mkdir -p "$(dirname "$STUCK_TSV")"
out=$(run_wt prune)
printf '%s\t111\t2\told reason\n' "/unvisited/tree" > "$STUCK_TSV"
mk_wt b11a feat/b11a 1 > /dev/null || exit 1
WT_B11B=$(mk_wt b11b feat/b11b 1) || exit 1
ts_2h=$(age_ts '2 hours ago' '-2H') || { echo "setup: no date form for 2 hours ago" >&2; exit 1; }
touch -t "$ts_2h" "$REPO/.git/worktrees/b11a/logs/HEAD" "$REPO/.git/worktrees/b11b/logs/HEAD"
listed_before=$(git -C "$REPO" worktree list --porcelain | sed -n 's/^worktree //p')
live_before=$(printf '%s\n' "$listed_before" | grep -c .)
out=$(run_wt prune --time-budget 0)
listed_after=$(git -C "$REPO" worktree list --porcelain | sed -n 's/^worktree //p')
live_after=$(printf '%s\n' "$listed_after" | grep -c .)
all_intact() {
    local p
    while IFS= read -r p; do
        [ -e "$p/.git" ] || return 1
    done <<< "$listed_after"
}
only_one_gone() {
    local gone
    gone=$(comm -23 <(printf '%s\n' "$listed_before" | sort) <(printf '%s\n' "$listed_after" | sort) | grep -c .)
    [ "$gone" -eq 1 ]
}
expect "11: the sweep says it stopped on its time bound" "$out" grepq "$out" -F "time budget of 0s reached"
expect "11: no tree is partial or failed" "$out" grepq "$out" -E "0 partial, [0-9]+ skipped, 0 failed"
expect "11: exactly one tree was removed" "$out" only_one_gone
expect "11: the registered list shrank by exactly one" "$out" test "$live_after" -eq $((live_before - 1))
expect "11: the last tree in line was left alone by the prune loop" "$out" is_dir "$WT_B11B"
expect "11: every registered worktree is whole" "$out" all_intact
expect "11: the complete prior stuck row of an unvisited tree survives" "$out" test "$(grep -F '/unvisited/tree' "$STUCK_TSV" 2>/dev/null)" = "$(printf '/unvisited/tree\t111\t2\told reason')"
out=$(run_wt prune)
expect "11: the left-over tree was prunable, so the stop was the budget" "$out" is_gone "$WT_B11B"

echo "CASE 12: outside trees are never reclaimed; a T3 tree goes only when no open thread owns it"
has_wip_ref() { [ -n "$(git -C "$RB" for-each-ref refs/heads/wip 2>/dev/null)" ]; }
ref_in() { [ "$(git -C "$1" rev-parse --verify -q "$2")" = "$3" ]; }
has_ref_in() { git -C "$1" rev-parse --verify -q "$2" >/dev/null; }
mk_fix_repo() {
    local name="$1" r
    r=$(frg_make_repo "$TMP_ROOT" "$name") || return 1
    git init -q --bare "$TMP_ROOT/$name-origin.git" || return 1
    git -C "$r" remote add origin "$TMP_ROOT/$name-origin.git" || return 1
    git -C "$r" push -q origin main || return 1
    mkdir -p "$r/.git/info" && printf '.claude/logs/\n__pycache__/\n.env\n' >> "$r/.git/info/exclude" || return 1
    mkdir -p "$r/.claude/worktrees"
    printf '%s\n' "$r"
}
mkw() {
    local r="$1" name="$2" br="$3" commit="${4:-0}" wt="${5:-$1/.claude/worktrees/$2}"
    mkdir -p "$(dirname "$wt")"
    git -C "$r" worktree add -q "$wt" -b "$br" >/dev/null 2>&1 || { echo "setup: worktree add $name failed" >&2; exit 1; }
    if [ "$commit" = 1 ]; then
        printf '%s\n' "$name" > "$wt/$name.txt"
        { git -C "$wt" add "$name.txt" && git -C "$wt" commit -q -m "$name"; } || { echo "setup: commit in $name failed" >&2; exit 1; }
    fi
    printf '%s\n' "$wt"
}
mkw_detached() {
    local r="$1" name="$2" wt="${3:-$1/.claude/worktrees/$2}"
    mkdir -p "$(dirname "$wt")"
    git -C "$r" worktree add -q --detach "$wt" main >/dev/null 2>&1 || { echo "setup: detached add $name failed" >&2; exit 1; }
    printf '%s\n' "$wt"
}
push_to() { git -C "$1" push -q origin "$2" >/dev/null 2>&1 || { echo "setup: push $2 failed" >&2; exit 1; }; }
row_has() { grep -E -q -- "$2" <<<"$1"; }
RA=$(mk_fix_repo repoA) || exit 1
mkdir -p "$HOME/.t3/worktrees/proj"
t3_table() {
    mkdir -p "$1" && python3 -I - "$1/statev2.sqlite" "${@:2}" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE IF NOT EXISTS orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
for n, path in enumerate(sys.argv[2:]):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,NULL,NULL,?)", ("t15-%d" % n, json.dumps({"worktreePath": path})))
con.commit()
PY
}
t3_table "$HOME/.t3/userdata" || exit 1
t3_table "$TMP_ROOT/t3alt/userdata" || exit 1
WT_T3=$(mkw "$RA" t3m feat/t3m 1 "$HOME/.t3/worktrees/proj/t3m") || exit 1
out=$(RUN_REPO="$RA" run_wt prune)
expect "11433b R2: a T3 tree merged at its tip is pruned" "$out" is_gone "$WT_T3"
WT_T3O=$(mkw "$RA" t3o feat/t3o 1 "$HOME/.t3/worktrees/proj/t3o") || exit 1
out=$(RUN_REPO="$RA" run_wt prune --only "$WT_T3O")
expect "11433b R2: --only on a merged T3 tree prunes it" "$out" is_gone "$WT_T3O"
WT_T3B=$(mkw "$RA" t3n feat/t3n 1 "$TMP_ROOT/t3alt/worktrees/proj/t3n") || exit 1
out=$(T3CODE_HOME="$TMP_ROOT/t3alt" RUN_REPO="$RA" run_wt prune)
expect "11433b2 R2b: a merged tree under T3CODE_HOME/worktrees is pruned" "$out" is_gone "$WT_T3B"
if [ "$(uname -s)" = Darwin ]; then
    WT_T3U=$(mkw "$RA" t3u feat/t3u 1 "$HOME/.t3/worktrees/proj/t3u") || exit 1
    out=$(WORKTREE_INUSE_LSOF="$TMP_ROOT/no-lsof" RUN_REPO="$RA" run_wt prune)
    expect "14712: a T3 tree stays when lsof gives no answer" "$out" test -d "$WT_T3U"
    (cd "$WT_T3U" && exec sleep 300) & T3U_PID=$!
    out=$(RUN_REPO="$RA" run_wt prune)
    expect "14712: a T3 tree a program works in stays" "$out" test -d "$WT_T3U"
    kill "$T3U_PID"; wait "$T3U_PID" 2>/dev/null
    out=$(RUN_REPO="$RA" run_wt prune)
    expect "14712: the same T3 tree goes once the program ended" "$out" is_gone "$WT_T3U"
fi
WT_T3F=$(mkw "$RA" t3f feat/t3f 1 "$HOME/.t3/worktrees/proj/t3f") || exit 1
(cd / && exec sleep 300 9<"$WT_T3F/README") & T3F_PID=$!
out=$(RUN_REPO="$RA" run_wt prune)
expect "14712: a T3 tree stays while a program elsewhere has one of its files open" "$out" test -d "$WT_T3F"
kill "$T3F_PID"; wait "$T3F_PID" 2>/dev/null
out=$(RUN_REPO="$RA" run_wt prune)
expect "14712: and it goes once the file is closed" "$out" is_gone "$WT_T3F"
R14=$(mk_fix_repo repo14712) || exit 1
git -C "$R14" branch open/s-old
{ git -C "$R14" commit -q --allow-empty -m second && push_to "$R14" main && push_to "$R14" open/s-old; } || exit 1
P14="$HOME/.t3/worktrees/p14"
T14_OPEN=$(mkw "$R14" s-open t3/s-open 1 "$P14/s-open") || exit 1
T14_DONE=$(mkw "$R14" s-done t3/s-done 1 "$P14/s-done") || exit 1
T14_DIRTY=$(mkw "$R14" s-dirty t3/s-dirty 1 "$P14/s-dirty") || exit 1
T14_LOCAL=$(mkw "$R14" s-local t3/s-local 1 "$P14/s-local") || exit 1
T14_DET=$(mkw_detached "$R14" s-det "$P14/s-det") || exit 1
T14_DOPEN=$(mkw_detached "$R14" s-dopen "$P14/s-dopen") || exit 1
T14_DNEW=$(mkw_detached "$R14" s-dnew "$P14/s-dnew") || exit 1
: > "$T14_DNEW/.done"
T14_LOCK=$(mkw "$R14" s-lock t3/s-lock 1 "$P14/s-lock") || exit 1
git -C "$R14" worktree lock --reason "by hand" "$T14_LOCK"
T14_NOTHREAD=$(mkw "$R14" s-nothread t3/s-nothread 1 "$P14/s-nothread") || exit 1
T14_DNOTHREAD=$(mkw_detached "$R14" s-dnothread "$P14/s-dnothread") || exit 1
T14_PR=$(mkw "$R14" s-pr open/s-pr 1 "$P14/s-pr") || exit 1
T14_DPR=$(mkw_detached "$R14" s-dpr "$P14/s-dpr") || exit 1
git -C "$T14_DPR" checkout -q --detach open/s-old
T14_SAMEPR=$(mkw "$R14" s-samepr t3/s-samepr 0 "$P14/s-samepr") || exit 1
git -C "$T14_SAMEPR" reset -q --hard open/s-pr
push_to "$R14" t3/s-samepr
for b in t3/s-lock t3/s-nothread open/s-pr; do push_to "$R14" "$b"; done
for b in s-open s-done s-dirty; do push_to "$R14" "t3/$b"; done
printf 'x\n' > "$T14_DIRTY/notes.txt"
T14_TIP=$(git -C "$R14" rev-parse t3/s-done)
t3_table "$TMP_ROOT/t3s14/userdata" "$T14_OPEN" "$T14_DONE" "$T14_DIRTY" "$T14_LOCAL" "$T14_DET" "$T14_DOPEN" "$T14_DNEW" "$T14_LOCK" "$T14_PR" "$T14_DPR" "$T14_SAMEPR" || exit 1
t3_settle() {
    python3 -I - "$TMP_ROOT/t3s14/userdata/statev2.sqlite" "$@" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
for path in sys.argv[2:]:
    con.execute("UPDATE orchestration_v2_projection_threads SET payload_json = ? WHERE json_extract(payload_json, '$.worktreePath') = ?",
                (json.dumps({"worktreePath": path, "settledOverride": "settled"}), path))
con.commit()
PY
}
run14() { T3_USERDATA="$TMP_ROOT/t3s14/userdata" RUN_REPO="$R14" run_wt prune "$@"; }
out=$(run14)
expect "14712 control: with its thread open every T3 tree stays" "$out" is_dir "$T14_DONE"
expect "14712 control: with its thread open a detached T3 tree stays" "$out" is_dir "$T14_DET"
t3_settle "$T14_DONE" "$T14_DIRTY" "$T14_LOCAL" "$T14_DET" "$T14_DNEW" "$T14_LOCK" "$T14_PR" "$T14_DPR" "$T14_SAMEPR" || exit 1
T14_DTIP=$(git -C "$T14_DET" rev-parse HEAD)
out=$(WORKTREE_ORPHAN_HOURS=24 run14)
expect "14712: the tree of a settled thread stays within the idle hours" "$out" is_dir "$T14_DONE"
expect "14712: a detached tree of a settled thread stays within the idle hours" "$out" is_dir "$T14_DET"
out=$(WORKTREE_ORPHAN_HOURS=24 run14 --only "$T14_DET")
expect "14712: a detached tree of a settled thread stays within the idle hours when it is named with --only" "$out" is_dir "$T14_DET"
out=$(run14 --dry-run)
expect "14712: a dry run names the tree of a settled thread" "$out" grepq "$out" -F "would reclaim parked t3/s-done"
expect "14712: a dry run removes nothing" "$out" is_dir "$T14_DONE"
out=$(STUB_LATE_PR="t3/s-done newer" run14)
expect "14712: a pull request opened from its branch during the clean-up keeps the tree" "$out" is_dir "$T14_DONE"
out=$(STUB_LATE_PR="late $T14_TIP" run14)
expect "14712: a pull request opened at its commit during the clean-up keeps the tree" "$out" is_dir "$T14_DONE"
out=$(run14)
expect "14712: the clean tree of a settled thread is removed" "$out" is_gone "$T14_DONE"
expect "14712: its branch stays" "$out" ref_in "$R14" refs/heads/t3/s-done "$T14_TIP"
expect "14712: its last commit is saved" "$out" ref_in "$R14" "refs/checkpoints/s-done-reclaim^1" "$T14_TIP"
expect "14712: a clean detached tree of a settled thread is removed" "$out" is_gone "$T14_DET"
expect "14712: the last commit of the detached tree is saved" "$out" ref_in "$R14" "refs/checkpoints/s-det-reclaim^1" "$T14_DTIP"
expect "14712: a detached settled tree with a new file stays" "$out" is_file "$T14_DNEW/.done"
expect "14712: a locked settled tree stays" "$out" is_dir "$T14_LOCK"
expect "14712: a tree no T3 thread names stays" "$out" is_dir "$T14_NOTHREAD"
expect "14712: a detached tree no T3 thread names stays" "$out" is_dir "$T14_DNOTHREAD"
expect "14712: a settled tree with an open pull request stays" "$out" is_dir "$T14_PR"
expect "14712: a settled tree at the head of an open pull request of another branch stays" "$out" is_dir "$T14_SAMEPR"
expect "14712: a detached settled tree at the head of an open pull request stays" "$out" is_dir "$T14_DPR"
expect "14712: the tree of an open thread stays" "$out" is_dir "$T14_OPEN"
expect "14712: a detached tree of an open thread stays" "$out" is_dir "$T14_DOPEN"
expect "14712: a settled tree with a new file stays" "$out" is_file "$T14_DIRTY/notes.txt"
expect "14712: a settled tree with commits on no remote stays" "$out" is_dir "$T14_LOCAL"
T14_LAND=$(mkw "$R14" s-land land/s-land 1 "$P14/s-land") || exit 1
printf 's-land\n' > "$R14/s-land.txt"
{ git -C "$R14" add s-land.txt && git -C "$R14" commit -q -m "landed s-land" && push_to "$R14" main; } || exit 1
out=$(run14 --include-landed)
expect "14712: a landed tree no T3 thread names stays" "$out" is_dir "$T14_LAND"
expect "14712: and the reason is named" "$out" grepq "$out" -E "s-land.*no finished T3 thread names it"
out=$(run14)
expect "14712: the reason is named too for a quiet tree with commits on no remote" "$out" grepq "$out" -E "s-land.*no finished T3 thread names it"
expect "14712: and the tree stays on the list of stuck ones" "$out" grep -q "/s-land	.*no finished T3 thread names it" "$R14/.git/sweep-health/stuck.tsv"
RP=$(mk_fix_repo repoPacket) || exit 1
printf 'review-packet.md\nown-notes.txt\n' >> "$RP/.git/info/exclude"
WT_PK=$(mkw "$RP" pk feat/pk 1) || exit 1
WT_PKE=$(mkw "$RP" pke feat/pke 1) || exit 1
WT_PKO=$(mkw "$RP" pko closed/pko 1) || exit 1
push_to "$RP" closed/pko
PK_TIP=$(git -C "$RP" rev-parse --short=12 feat/pk)
for d in "$WT_PK" "$WT_PKE" "$WT_PKO"; do printf 'by hand\n' > "$d/review-packet.md"; done
PK_SUM=$(git hash-object "$WT_PK/review-packet.md" | cut -c1-12)
printf 'x\n' > "$WT_PKE/own-notes.txt"
printf 'x\n' > "$RP/.git/himmel-review-packets"
out=$(RUN_REPO="$RP" run_wt prune)
expect "14712: a tree whose review packet cannot be copied away stays" "$out" is_file "$WT_PK/review-packet.md"
rm -f "$RP/.git/himmel-review-packets"
out=$(RUN_REPO="$RP" run_wt prune)
expect "14712: a review packet alone no longer keeps a merged tree" "$out" is_gone "$WT_PK"
expect "14712: the review packet is kept outside the tree" "$out" grep -qx "by hand" "$RP/.git/himmel-review-packets/feat-pk-$PK_TIP-$PK_SUM.md"
git -C "$RP" worktree add -q "$WT_PK" -b feat-pk "$PK_TIP" >/dev/null 2>&1 && git -C "$RP" branch -q feat/pk "$PK_TIP" && git -C "$WT_PK" checkout -q feat/pk || exit 1
printf 'second\n' > "$WT_PK/review-packet.md"
out=$(RUN_REPO="$RP" run_wt prune)
expect "14712: the same branch and commit with another packet goes too" "$out" is_gone "$WT_PK"
expect "14712: the first packet is still there" "$out" grep -qx "by hand" "$RP/.git/himmel-review-packets/feat-pk-$PK_TIP-$PK_SUM.md"
expect "14712: the second packet is kept beside it" "$out" grep -qrx "second" "$RP/.git/himmel-review-packets"
expect "14712: another ignored file beside the packet still keeps a merged tree" "$out" is_file "$WT_PKE/own-notes.txt"
expect "14712: a review packet keeps a tree that is not merged" "$out" is_file "$WT_PKO/review-packet.md"
RL=$(mk_fix_repo repoL) || exit 1
LH="$TMP_ROOT/linkhome"
mkdir -p "$LH/.t3" "$TMP_ROOT/t3disk/proj" "$TMP_ROOT/t3linkcode" "$TMP_ROOT/t3codedisk/proj"
ln -s "$TMP_ROOT/t3disk" "$LH/.t3/worktrees"
ln -s "$TMP_ROOT/t3codedisk" "$TMP_ROOT/t3linkcode/worktrees"
mkw "$RL" t3l fix/t3l 1 "$TMP_ROOT/t3disk/proj/t3l" >/dev/null || exit 1
mkw "$RL" t3c fix/t3c 1 "$TMP_ROOT/t3codedisk/proj/t3c" >/dev/null || exit 1
mkw "$RL" nott3 fix/nott3 1 "$TMP_ROOT/out-nott3" >/dev/null || exit 1
mkw "$RL" t3s fix/t3s 1 "$TMP_ROOT/t3disk/proj/t3s" >/dev/null || exit 1
ln -s "$TMP_ROOT/t3disk" "$TMP_ROOT/t3alias"
printf '%s/proj/t3s/.git\n' "$TMP_ROOT/t3alias" > "$(git -C "$TMP_ROOT/t3disk/proj/t3s" rev-parse --absolute-git-dir)/gitdir"
mkdir -p "$TMP_ROOT/t3otherdisk"
mkw "$RL" t3p fix/t3p 1 "$TMP_ROOT/t3otherdisk/t3p" >/dev/null || exit 1
ln -s "$TMP_ROOT/t3otherdisk" "$TMP_ROOT/t3disk/projlink"
printf '%s/projlink/t3p/.git\n' "$TMP_ROOT/t3disk" > "$(git -C "$TMP_ROOT/t3otherdisk/t3p" rev-parse --absolute-git-dir)/gitdir"
mkw "$RL" t3q fix/t3q 1 "$TMP_ROOT/t3otherdisk/t3q" >/dev/null || exit 1
printf '%s/projlink/t3q/.git\n' "$TMP_ROOT/t3alias" > "$(git -C "$TMP_ROOT/t3otherdisk/t3q" rev-parse --absolute-git-dir)/gitdir"
mkw "$RL" t3r fix/t3r 1 "$TMP_ROOT/t3otherdisk/t3r" >/dev/null || exit 1
mkw "$RL" t3k fix/t3k 1 "$TMP_ROOT/t3codeother/t3k" >/dev/null || exit 1
ln -s "$TMP_ROOT/t3codeother" "$TMP_ROOT/t3codedisk/projlink"
mkw "$RL" t3w fix/t3w 1 "$TMP_ROOT/t3single" >/dev/null || exit 1
ln -s "$TMP_ROOT/t3single" "$TMP_ROOT/t3disk/treelink"
out=$(HOME="$LH" T3CODE_HOME="$TMP_ROOT/t3linkcode" RUN_REPO="$RL" run_wt prune)
expect "11433b6: a T3 tree listed through a second link to the root is a T3 worktree" "$out" row_has "$out" "fix/t3s .*T3 worktree"
expect "11433b7: a T3 tree under a project folder linked out of the root stays a T3 worktree" "$out" row_has "$out" "fix/t3p .*T3 worktree"
expect "11433b8: the same tree listed through a second link to the root is a T3 worktree" "$out" row_has "$out" "fix/t3q .*T3 worktree"
expect "13265a: a T3 tree listed by the real path of a linked project folder is a T3 worktree" "$out" row_has "$out" "fix/t3r .*T3 worktree"
expect "13265b: the same under T3CODE_HOME/worktrees is a T3 worktree" "$out" row_has "$out" "fix/t3k .*T3 worktree"
expect "13265c: a tree that a link in ~/.t3/worktrees names directly is a T3 worktree" "$out" row_has "$out" "fix/t3w .*T3 worktree"
expect "11433b3: a T3 tree listed by the real path of a linked ~/.t3/worktrees is a T3 worktree" "$out" row_has "$out" "fix/t3l .*T3 worktree"
expect "11433b4: a T3 tree listed by the real path of a linked T3CODE_HOME/worktrees is a T3 worktree" "$out" row_has "$out" "fix/t3c .*T3 worktree"
expect_not "11433b5 control: a tree outside every T3 root is not a T3 worktree" "$out" row_has "$out" "nott3.*T3 worktree"
WT_O_SUP=$(mkw "$RA" osup fix/o-sup 0 "$TMP_ROOT/out-sup") || exit 1
WT_O_DET=$(mkw_detached "$RA" odet "$TMP_ROOT/out-det") || exit 1
WT_O_PARK=$(mkw "$RA" opark fix/o-park 1 "$TMP_ROOT/out-park") || exit 1
push_to "$RA" fix/o-park
WT_I_SUP=$(mkw "$RA" isup fix/i-sup 0) || exit 1
WT_I_PARK=$(mkw "$RA" ipark fix/i-park 1) || exit 1
push_to "$RA" fix/i-park
out=$(CLEAN_SUPERSEDED_MIN_AGE_SECS=0 RUN_REPO="$RA" run_wt prune)
expect "11433c R3: an outside superseded tree is kept" "$out" is_dir "$WT_O_SUP"
expect "11433c R3: its KEEP row names class=outside" "$out" row_has "$out" "class=outside path=$WT_O_SUP"
expect "11433c2 R3b: an outside detached tree on main is kept" "$out" is_dir "$WT_O_DET"
expect "11433c2 R3b: its KEEP row names class=outside" "$out" row_has "$out" "class=outside path=$WT_O_DET"
expect "11433c3 R3c: an outside parked tree with a pushed head is kept" "$out" is_dir "$WT_O_PARK"
expect "11433c3 R3c: its KEEP row names class=outside" "$out" row_has "$out" "class=outside path=$WT_O_PARK"
expect "11433c control: the same superseded shape under .claude/worktrees is reclaimed" "$out" is_gone "$WT_I_SUP"
expect "11433c control: the same parked shape under .claude/worktrees is reclaimed" "$out" is_gone "$WT_I_PARK"

echo "CASE 13: a tip on no remote is kept; a pushed one is checkpointed first"
RB=$(mk_fix_repo repoB) || exit 1
WT_UNP=$(mkw "$RB" unpc closed/unp 1) || exit 1
WT_DUNP=$(mkw_detached "$RB" detunp) || exit 1
printf 'x\n' > "$WT_DUNP/detunp.txt"
{ git -C "$WT_DUNP" add detunp.txt && git -C "$WT_DUNP" commit -q -m detunp; } || { echo "setup: detunp commit failed" >&2; exit 1; }
STALE_TIP=$(git -C "$RB" commit-tree "main^{tree}" -p main -m stale </dev/null)
git -C "$RB" update-ref refs/remotes/origin/stale-gone "$STALE_TIP"
WT_DSTALE="$RB/.claude/worktrees/detstale"
git -C "$RB" worktree add -q --detach "$WT_DSTALE" "$STALE_TIP" >/dev/null 2>&1 || { echo "setup: detstale add failed" >&2; exit 1; }
out=$(RUN_REPO="$RB" run_wt prune)
expect "11433e R5: a closed-PR tree with a commit on no remote is kept" "$out" is_dir "$WT_UNP"
expect "11433e R5: its KEEP row names class=unpushed" "$out" row_has "$out" "class=unpushed path=$WT_UNP"
expect "11433e2 R5b: a detached tree with a commit on no ref is kept" "$out" is_dir "$WT_DUNP"
expect "11433e2 R5b: its KEEP row names class=unpushed" "$out" row_has "$out" "class=unpushed path=$WT_DUNP"
expect_not "11433e2 R5b: no wip/detached-* ref is made" "$out" has_wip_ref
expect "11433e3 R5c: a detached tree reached only by a stale origin ref is kept" "$out" is_dir "$WT_DSTALE"
expect "11433e3 R5c: its KEEP row names class=unpushed" "$out" row_has "$out" "class=unpushed path=$WT_DSTALE"
git -C "$RB" worktree remove --force "$WT_UNP" >/dev/null 2>&1
git -C "$RB" worktree remove --force "$WT_DUNP" >/dev/null 2>&1
git -C "$RB" worktree remove --force "$WT_DSTALE" >/dev/null 2>&1

WT_R11=$(mkw "$RB" r11 fix/r11 1) || exit 1
mkdir -p "$WT_R11/scripts" && printf 'echo hi\n' > "$WT_R11/scripts/real.sh"
{ git -C "$WT_R11" add scripts/real.sh && git -C "$WT_R11" commit -q -m "tracked script"; } || { echo "setup: r11 commit failed" >&2; exit 1; }
push_to "$RB" fix/r11
R11_TIP=$(git -C "$RB" rev-parse fix/r11)
mkdir -p "$WT_R11/scripts/__pycache__" && printf 'x\n' > "$WT_R11/scripts/__pycache__/y.pyc"
WT_R15=$(mkw "$RB" r15 fix/r15 1) || exit 1
push_to "$RB" fix/r15
out=$(RUN_REPO="$RB" run_wt prune --dry-run)
expect "11433p R15: a dry run names the reclaim checkpoint" "$out" grepq "$out" -F "would checkpoint $WT_R15 -> refs/checkpoints/r15-reclaim"
expect_not "11433p R15: a dry run writes no checkpoint ref" "$out" git -C "$RB" rev-parse --verify -q refs/checkpoints/r15-reclaim
expect "11433p R15: a dry run removes nothing" "$out" is_dir "$WT_R15"
WT_C1=$(mkw "$RB" c1 fix/c1 1) || exit 1
push_to "$RB" fix/c1
printf -- '---\nresume_cwd: %s\n---\n\nbranch fix/c1\n' "$WT_C1" > "$HANDOVER_ROOT/worker-c1.md"
HANDOVER_DIR="$HANDOVER_ROOT" bash "$SCRIPT_DIR/handover/queue-lock.sh" acquire "$HANDOVER_ROOT/worker-c1.md" "orphans-c1-$$" >/dev/null 2>&1 \
    || { echo "setup: queue-lock acquire failed" >&2; exit 1; }
WT_C3=$(mkw "$RB" c3 fix/c3 1) || exit 1
push_to "$RB" fix/c3
git -C "$RB" worktree lock "$WT_C3" >/dev/null 2>&1
WT_C4=$(mkw "$RB" c4 feat/c4 1) || exit 1
printf 'changed\n' >> "$WT_C4/README"
WT_C5=$(mkw "$RB" c5 fix/c5 1) || exit 1
push_to "$RB" fix/c5
printf 'SECRET=1\n' > "$WT_C5/.env"
out=$(RUN_REPO="$RB" run_wt prune)
expect "11433l R11: a pushed no-PR tree with an ignored __pycache__ is reclaimed" "$out" is_gone "$WT_R11"
expect "11433l R11: its -reclaim checkpoint parents the tip" "$out" test "$(git -C "$RB" rev-parse --verify -q refs/checkpoints/r11-reclaim^1)" = "$R11_TIP"
expect "11433l R11: its branch is kept" "$out" ref_in "$RB" refs/heads/fix/r11 "$R11_TIP"
expect "11433l R11: the reclaim names 0 unpushed commits" "$out" grepq "$out" -F "branch fix/r11 kept (0 unpushed commit(s))"
expect "11433p R15: the same shape is reclaimed in a real run" "$out" is_gone "$WT_R15"
expect "C1: a tree whose worker holds a FRESH lock is kept" "$out" is_dir "$WT_C1"
HANDOVER_DIR="$HANDOVER_ROOT" bash "$SCRIPT_DIR/handover/queue-lock.sh" release "$HANDOVER_ROOT/worker-c1.md" >/dev/null 2>&1 || true
expect "C3: a git-locked tree is kept" "$out" is_dir "$WT_C3"
expect "C4: a tree with a tracked change is kept" "$out" is_dir "$WT_C4"
expect "C4: it is checkpointed on -autosave" "$out" has_ref_in "$RB" refs/checkpoints/c4-autosave
expect "C5: a tree with an ignored .env is kept" "$out" is_dir "$WT_C5"
expect "C5: the .env is untouched" "$out" is_file "$WT_C5/.env"

RACE2_DIR="$TMP_ROOT/race2-bin"
mkdir -p "$RACE2_DIR"
cat > "$RACE2_DIR/git" <<'SHIM'
#!/usr/bin/env bash
if [ ! -e "$RACE_DONE" ] && [[ " $* " == *" update-ref $RACE_REF "* ]]; then
    : > "$RACE_DONE"
    case "$RACE_MODE" in
        hold) printf -- '---\nresume_cwd: %s\n---\n' "$RACE_WT" > "$RACE_DOC" ;;
        move) "$REAL_GIT" update-ref "$RACE_REF" "$RACE_TARGET" ;;
    esac
fi
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$RACE2_DIR/git"
WT_R13=$(mkw "$RB" r13 fix/r13 1) || exit 1
push_to "$RB" fix/r13
out=$(RACE_MODE=hold REAL_GIT="$(command -v git)" RACE_REF=refs/checkpoints/r13-reclaim RACE_WT="$WT_R13" RACE_DOC="$HANDOVER_ROOT/ACME-9-N9r13-x-RESUME.md" RACE_DONE="$TMP_ROOT/r13-done" RACE_PATH="$RACE2_DIR" RUN_REPO="$RB" run_wt prune)
expect "11433n R13: the race fired" "$out" test -e "$TMP_ROOT/r13-done"
expect "11433n R13: a hold that appears after the checkpoint keeps the tree" "$out" is_dir "$WT_R13"
expect "11433n R13: the hold is reported" "$out" grepq "$out" -F "gained a hold during prune"
rm -f "$HANDOVER_ROOT/ACME-9-N9r13-x-RESUME.md"
WT_R14=$(mkw "$RB" r14 fix/r14 1) || exit 1
push_to "$RB" fix/r14
out=$(RACE_MODE=move RACE_TARGET="$(git -C "$RB" rev-parse main)" REAL_GIT="$(command -v git)" RACE_REF=refs/checkpoints/r14-reclaim RACE_WT="$WT_R14" RACE_DONE="$TMP_ROOT/r14-done" RACE_PATH="$RACE2_DIR" RUN_REPO="$RB" run_wt prune)
expect "11433o R14: the race fired" "$out" test -e "$TMP_ROOT/r14-done"
expect "11433o R14: a checkpoint that loses the compare-and-swap keeps the tree" "$out" is_dir "$WT_R14"
expect "11433o R14: the failed write is reported" "$out" grepq "$out" -F "update-ref failed for fix/r14"

echo "CASE 14: every kept tree names one class"
RC=$(mk_fix_repo repoC) || exit 1
WT8_T3=$(mkw "$RC" t3c t3/c8 0 "$HOME/.t3/worktrees/p8/t3c") || exit 1
WT8_OUT=$(mkw "$RC" out8 fix/out8 0 "$TMP_ROOT/out8") || exit 1
WT8_LIVE=$(mkw "$RC" live8 fix/live8 0) || exit 1
git -C "$RC" worktree lock "$WT8_LIVE" >/dev/null 2>&1
WT8_HO=$(mkw "$RC" ho8 open/ho8 0) || exit 1
git -C "$RC" worktree lock "$WT8_HO" >/dev/null 2>&1
WT8_DIRTY=$(mkw "$RC" dirty8 fix/dirty8 0) || exit 1
printf 'changed\n' >> "$WT8_DIRTY/README"
WT8_DU=$(mkw "$RC" du8 fix/du8 1) || exit 1
printf 'changed\n' >> "$WT8_DU/README"
WT8_UNP=$(mkw "$RC" unp8 fix/unp8 1) || exit 1
WT8_OPEN=$(mkw "$RC" o8 open/o8 0) || exit 1
WT8_MERGED=$(mkw "$RC" m8 feat/m8 1) || exit 1
WT8_CLOSED=$(mkw "$RC" c8 closed/c8 1) || exit 1
push_to "$RC" closed/c8
WT8_NOPR=$(mkw "$RC" np8 fix/np8 1) || exit 1
push_to "$RC" fix/np8
out=$(RUN_REPO="$RC" run_wt prune --dry-run)
expect "11433h R8: a T3 tree is class=t3" "$out" row_has "$out" "class=t3 path=$WT8_T3"
expect "11433h R8: an outside tree is class=outside" "$out" row_has "$out" "class=outside path=$WT8_OUT"
expect "11433h R8: a git-locked tree is class=live" "$out" row_has "$out" "class=live path=$WT8_LIVE"
expect "11433h R8: a locked open-PR tree is class=live, not open-pr" "$out" row_has "$out" "class=live path=$WT8_HO"
expect "11433h R8: a tracked change is class=dirty" "$out" row_has "$out" "class=dirty path=$WT8_DIRTY"
expect "11433h R8: dirty and unpushed is class=dirty" "$out" row_has "$out" "class=dirty path=$WT8_DU"
expect "11433h R8: a commit on no remote is class=unpushed" "$out" row_has "$out" "class=unpushed path=$WT8_UNP"
expect "11433h R8: an open-PR tree is class=open-pr" "$out" row_has "$out" "class=open-pr path=$WT8_OPEN"
expect "11433h R8: a merged-PR tree is class=merged" "$out" row_has "$out" "class=merged path=$WT8_MERGED"
expect "11433h R8: a closed-PR tree is class=closed" "$out" row_has "$out" "class=closed path=$WT8_CLOSED"
expect "11433h R8: a pushed no-PR tree is class=no-pr" "$out" row_has "$out" "class=no-pr path=$WT8_NOPR"
expect "11433h R8: the classes line gives the exact counts and the room" "$out" grepq "$out" -F "clean-garden: classes — t3=1 outside=1 live=2 dirty=2 unpushed=1 open-pr=1 merged=1 closed=1 no-pr=1; counted toward the ceiling: 10/100 (from --room)"
FAILZ_DIR="$TMP_ROOT/failz-bin"
mkdir -p "$FAILZ_DIR"
cat > "$FAILZ_DIR/git" <<'SHIM'
#!/usr/bin/env bash
case " $* " in *" worktree list --porcelain -z "*) exit 1 ;; esac
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$FAILZ_DIR/git"
out=$(REAL_GIT="$(command -v git)" RACE_PATH="$FAILZ_DIR" RUN_REPO="$RC" run_wt prune --dry-run)
expect "11433i2 R9b: the classes line says the room could not be read" "$out" grepq "$out" -F "counted toward the ceiling: unknown (--room failed)"
out=$(REAL_GIT="$(command -v git)" RACE_PATH="$FAILZ_DIR" RUN_REPO="$RC" run_wt prune --orphans)
expect "11433i2 R9b: --orphans prints the room SWEEP-ERROR" "$out" grepq "$out" -F "SWEEP-ERROR (orphans) the worktree room could not be read — CEILING not checked"
expect "11433i2 R9b: --orphans exits 1" "$out" rc_is "$out" 1
for w in "$WT8_LIVE" "$WT8_HO"; do git -C "$RC" worktree unlock "$w" >/dev/null 2>&1; done

REPO2="$TMP_ROOT/repo2"
git init -q --initial-branch=main "$REPO2" 2>/dev/null || git init -q "$REPO2"
git -C "$REPO2" config user.email t@test.com
git -C "$REPO2" config user.name t
printf 'base\n' > "$REPO2/README"
git -C "$REPO2" add README
git -C "$REPO2" commit -q -m "base"
git -C "$REPO2" remote add origin https://github.com/owner/repo.git
HUSK="$REPO2/.claude/worktrees/husk"
mkdir -p "$HUSK"
printf 'x\n' > "$HUSK/leftover.txt"
ts_3d=$(age_ts '3 days ago' '-3d') || { echo "setup: no date form for 3 days ago" >&2; exit 1; }
touch -t "$ts_3d" "$HUSK/leftover.txt" "$HUSK"
mkdir -p "$REPO2/.git/sweep-health"
printf '%s\t111\t2\told reason\n' "$HUSK" > "$REPO2/.git/sweep-health/stuck.tsv"
out=$(RUN_REPO="$REPO2" run_wt prune --time-budget 0)
expect "11: the stray-husk step honours the time bound" "$out" grepq "$out" -F "time budget of 0s reached"
expect "11: the stray husk was left in place" "$out" is_dir "$HUSK"
expect "11: the husk's prior stuck row survives" "$out" grepq "$(cat "$REPO2/.git/sweep-health/stuck.tsv" 2>/dev/null)" -F "$HUSK"
out=$(RUN_REPO="$REPO2" run_wt prune)
expect "11: without a budget the same husk is swept" "$out" is_gone "$HUSK"
HUSK_CODEX="$REPO2/.claude/worktrees/husk-codex"
HUSK_NM="$REPO2/.claude/worktrees/husk-nm"
mkdir -p "$HUSK_CODEX/.codex" "$HUSK_NM/node_modules/p"
printf 'x\n' > "$HUSK_CODEX/.codex/config.toml"
printf 'x\n' > "$HUSK_NM/node_modules/p/f"
find "$HUSK_CODEX" "$HUSK_NM" -exec touch -t "$ts_3d" {} +
out=$(RUN_REPO="$REPO2" run_wt prune)
ts_2d=$(age_ts '2 days ago' '-2d') || { echo "setup: no date form for 2 days ago" >&2; exit 1; }
touch -t "$ts_2d" "$REPO2/.git/stray-quarantine/"husk-codex.*.himmel-quarantined-at "$REPO2/.git/stray-quarantine/"husk-nm.*.himmel-quarantined-at
out=$(RUN_REPO="$REPO2" run_wt prune)
HUSK_Q="$REPO2/.git/stray-quarantine"
q_codex=$(find "$HUSK_Q" -path '*husk-codex.*/.codex/config.toml')
q_nm=$(find "$HUSK_Q" -path '*husk-nm.*/node_modules/p/f')
expect "11: a quarantined husk holding .codex/config.toml is not deleted" "$out" test -n "$q_codex"
expect "11: a quarantined husk holding node_modules only is deleted beside it" "$out" test -z "$q_nm" -a ! -e "$HUSK_NM"
printf '# nwo=owner/repo\n# scope=branch feat/x\n# complete rows=0\n' > "$TMP_ROOT/branch-scoped.snap"
out=$(RUN_REPO="$REPO2" run_wt prune --pr-cache "$TMP_ROOT/branch-scoped.snap")
expect "11: a branch-scoped PR list is refused on a plain prune" "$out" grepq "$out" -F "worktree: --pr-cache: needs --only"
expect "11: the refusal exits 2" "$out" rc_is "$out" 2
out=$(run_wt prune --time-budget abc)
expect "11: a non-numeric time budget is refused" "$out" rc_is "$out" 2
out=$(run_wt prune --pr-cache "$TMP_ROOT/missing-snapshot")
expect "11: a plain prune takes a --pr-cache and refuses an unreadable one" "$out" grepq "$out" -F "worktree: --pr-cache: cannot read"

echo "CASE 15: 13521 keep rules on a plain prune: T3 owner and ignored user files"
printf 'own-notes/\n.superpowers/\n' >> "$REPO/.git/info/exclude"
K_IGN=$(mk_wt k15ign feat/k15ign 1) || exit 1
mkdir -p "$K_IGN/own-notes"; echo n > "$K_IGN/own-notes/n"
K_SUP=$(mk_wt k15sup feat/k15sup 1) || exit 1
mkdir -p "$K_SUP/.superpowers"; echo n > "$K_SUP/.superpowers/plan.md"
K_OWN=$(mk_wt k15own feat/k15own 1) || exit 1
K_DET=$(mk_detached k15det) || exit 1
K_FREE=$(mk_wt k15free feat/k15free 1) || exit 1
K_LAND=$(mk_wt k15land land/k15 1) || exit 1
printf 'k15land\n' > "$REPO/k15land.txt"
{ git -C "$REPO" add k15land.txt && git -C "$REPO" commit -q -m "landed k15"; } || exit 1
push_branch main
t3_table "$TMP_ROOT/t3ud" "$K_OWN" "$K_DET" "$K_LAND" || exit 1
out=$(T3_USERDATA="$TMP_ROOT/t3ud" run_wt prune --include-landed)
STUCK15="$REPO/.git/sweep-health/stuck.tsv"
expect "15: ignored user files keep a merged tree" "$out" is_file "$K_IGN/own-notes/n"
expect "15: an ignored .superpowers folder keeps a merged tree" "$out" is_file "$K_SUP/.superpowers/plan.md"
expect "15: a thread's merged tree stays" "$out" is_dir "$K_OWN"
expect "15: a thread's detached tree stays" "$out" is_dir "$K_DET"
expect "15: a landed tree with a thread stays" "$out" grepq "$out" -E "k15land.*keep-rule: owned by T3 thread t15-2"
expect "15: the thread is named" "$out" grepq "$out" -F "keep-rule: owned by T3 thread t15-0"
expect "15: a merged tree with no thread is removed" "$out" is_gone "$K_FREE"
expect "15: a tree kept for its files is in the stuck list" "$out" grepq "$(cat "$STUCK15" 2>/dev/null)" -F "k15ign"
expect_not "15: a tree kept for its thread is not" "$out" grepq "$(cat "$STUCK15" 2>/dev/null)" -F "k15own"
mkdir -p "$TMP_ROOT/t3bad"; echo "not a database" > "$TMP_ROOT/t3bad/statev2.sqlite"
K_UNR=$(mk_wt k15unr feat/k15unr 1) || exit 1
out=$(T3_USERDATA="$TMP_ROOT/t3bad" run_wt prune)
expect "15: T3 not readable keeps" "$out" is_dir "$K_UNR"
expect "15: and says so" "$out" grepq "$out" -F "keep-rule: the T3 threads cannot be read"
RO=$(mk_fix_repo repoO) || exit 1
for odd in number:7 true:true relative:'"nowhere/tree"'; do
    name="${odd%%:*}"
    K_ODD=$(mkw "$RO" "odd-$name" "feat/odd-$name" 1) || exit 1
    t3_table "$TMP_ROOT/t3odd-$name" "$RO" || exit 1
    python3 -I - "$TMP_ROOT/t3odd-$name/statev2.sqlite" "${odd#*:}" <<'PY' || exit 1
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-odd',NULL,NULL,?)", ('{"worktreePath": %s}' % sys.argv[2],))
con.commit()
PY
    out=$(T3_USERDATA="$TMP_ROOT/t3odd-$name" RUN_REPO="$RO" run_wt prune)
    expect "15: a folder entry that is a $name value keeps every tree, beside a good record" "$out" is_dir "$K_ODD"
    expect "15: and says the threads cannot be read ($name)" "$out" grepq "$out" -F "keep-rule: the T3 threads cannot be read"
done
TAKE_DIR="$TMP_ROOT/take-bin"
mkdir -p "$TAKE_DIR"
cat > "$TAKE_DIR/git" <<'SHIM'
#!/usr/bin/env bash
case " $* " in
    *"$TAKE_ON"*)
        if [ ! -e "$TAKE_DONE" ]; then
            : > "$TAKE_DONE"
            python3 -I - "$TAKE_DB" "$TAKE_WT" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-late',NULL,NULL,?)", (json.dumps({"worktreePath": sys.argv[2]}),))
con.commit()
PY
        fi ;;
esac
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$TAKE_DIR/git"
if [ "$(uname -s)" != Darwin ]; then
    RD=$(mk_fix_repo repoD) || exit 1
    WT_P2M=$(mkw "$RD" p2m feat/p2m 1) || exit 1
    ( exit 0 ) & P2_DEAD=$!
    wait "$P2_DEAD"
    git -C "$RD" worktree lock --reason "claude agent x (pid $P2_DEAD)" "$WT_P2M" || exit 1
    P2_GD=$(git -C "$WT_P2M" rev-parse --absolute-git-dir)
    t3_table "$TMP_ROOT/t3take-m" || exit 1
    P2_CALL=" -C $WT_P2M ls-files --others --ignored "
    out=$(T3_USERDATA="$TMP_ROOT/t3take-m" TAKE_ON="$P2_CALL" TAKE_DB="$TMP_ROOT/t3take-m/statev2.sqlite" TAKE_WT="$WT_P2M" TAKE_DONE="$TMP_ROOT/take-m" REAL_GIT="$(command -v git)" RACE_PATH="$TAKE_DIR" RUN_REPO="$RD" run_wt prune)
    expect "15: P2 merged: the thread arrived during the prune" "$out" test -e "$TMP_ROOT/take-m"
    expect "15: P2 merged: a thread that takes the tree before the removal keeps it" "$out" is_dir "$WT_P2M"
    expect "15: P2 merged: and is named" "$out" grepq "$out" -F "keep-rule: owned by T3 thread t-late"
    expect "15: P2 merged: the lock is held again" "$out" test -e "$P2_GD/locked"
    expect "15: P2 merged: no claimed lock file is left" "$out" test -z "$(find "$P2_GD" -maxdepth 1 -name 'locked.prune-*' 2>/dev/null)"
fi
RE=$(mk_fix_repo repoE) || exit 1
WT_P2D=$(mkw_detached "$RE" p2d) || exit 1
t3_table "$TMP_ROOT/t3take-d" || exit 1
out=$(T3_USERDATA="$TMP_ROOT/t3take-d" TAKE_ON=" for-each-ref --contains $(git -C "$WT_P2D" rev-parse HEAD) " TAKE_DB="$TMP_ROOT/t3take-d/statev2.sqlite" TAKE_WT="$WT_P2D" TAKE_DONE="$TMP_ROOT/take-d" REAL_GIT="$(command -v git)" RACE_PATH="$TAKE_DIR" RUN_REPO="$RE" run_wt prune)
expect "15: P2 detached: the thread arrived during the prune" "$out" test -e "$TMP_ROOT/take-d"
expect "15: P2 detached: a thread that takes the tree before the removal keeps it" "$out" is_dir "$WT_P2D"
expect "15: P2 detached: and is named" "$out" grepq "$out" -F "keep-rule: owned by T3 thread t-late"
LAST_DIR="$TMP_ROOT/last-read-bin"
mkdir -p "$LAST_DIR"
cat > "$LAST_DIR/python3" <<'SHIM'
#!/usr/bin/env bash
case " $* " in
    *statev2.sqlite*)
        : > "$READS/$$"
        "$REAL_PY" "$@"; rc=$?
        set -- "$READS"/*
        if [ "$#" -eq 2 ]; then echo secret > "$WRITE_WT/.env" && : > "$WRITE_DONE"; fi
        exit "$rc" ;;
esac
exec "$REAL_PY" "$@"
SHIM
chmod +x "$LAST_DIR/python3"
t3_table "$TMP_ROOT/t3last" || exit 1
count_files() { set -- "$1"/*; echo "$#"; }
for shape in detached parked superseded; do
    mkdir -p "$TMP_ROOT/reads-$shape" || exit 1
    RW=$(mk_fix_repo "repoW$shape") || exit 1
    case "$shape" in
        detached) WT_W=$(mkw_detached "$RW" w) || exit 1 ;;
        parked) WT_W=$(mkw "$RW" w fix/w 1) || exit 1; push_to "$RW" fix/w ;;
        superseded) WT_W=$(mkw "$RW" w fix/w 0) || exit 1 ;;
    esac
    out=$(T3_USERDATA="$TMP_ROOT/t3last" READS="$TMP_ROOT/reads-$shape" WRITE_WT="$WT_W" WRITE_DONE="$TMP_ROOT/wrote-$shape" REAL_PY="$(command -v python3)" CLEAN_SUPERSEDED_MIN_AGE_SECS=0 RACE_PATH="$LAST_DIR" RUN_REPO="$RW" run_wt prune)
    expect "15: $shape: the file arrived during the second owner read" "$out" test -e "$TMP_ROOT/wrote-$shape"
    expect "15: $shape: no owner read came after it" "$out" test "$(count_files "$TMP_ROOT/reads-$shape")" -eq 2
    expect "15: $shape: a file written during the last owner read stays" "$out" is_file "$WT_W/.env"
    expect "15: $shape: and the change is said" "$out" grepq "$out" -F "changed during prune"
done
GONE_DIR="$TMP_ROOT/gone-bin"
mkdir -p "$GONE_DIR"
cat > "$GONE_DIR/git" <<'SHIM'
#!/usr/bin/env bash
case "$LATE_KIND: $* " in
    half:*" worktree remove "*)
        for last; do :; done
        rm -f "$last/.git"
        exit 1 ;;
esac
case " $* " in
    *" worktree move "*|*" worktree remove "*)
        if [ ! -e "$LATE_DONE" ]; then
            : > "$LATE_DONE"
            case "$LATE_KIND" in
                ignored) echo late > "$LATE_WT/.env" ;;
                new) echo late > "$LATE_WT/late.txt" ;;
                thread) python3 -I - "$LATE_DB" "$LATE_WT" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-gone',NULL,NULL,?)", (json.dumps({"worktreePath": sys.argv[2]}),))
con.commit()
PY
                    ;;
                again)
                    echo late > "$LATE_WT/.env"
                    "$REAL_GIT" "$@"; rc=$?
                    mkdir -p "$LATE_WT" && echo second > "$LATE_WT/second.txt"
                    exit "$rc" ;;
            esac
        fi ;;
esac
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$GONE_DIR/git"
for kind in none ignored new thread again half; do
    for shape in merged strays detached parked superseded; do
        tag="$kind-$shape"
        RG=$(mk_fix_repo "repoG$tag") || exit 1
        case "$shape" in
            merged|strays) WT_G=$(mkw "$RG" g feat/g 1) || exit 1 ;;
            detached) WT_G=$(mkw_detached "$RG" g) || exit 1 ;;
            parked) WT_G=$(mkw "$RG" g fix/g 1) || exit 1; push_to "$RG" fix/g ;;
            superseded) WT_G=$(mkw "$RG" g fix/g 0) || exit 1 ;;
        esac
        [ "$shape" != strays ] || echo "{}" > "$WT_G/package-lock.json"
        t3_table "$TMP_ROOT/t3gone-$tag" || exit 1
        out=$(T3_USERDATA="$TMP_ROOT/t3gone-$tag" LATE_KIND="$kind" LATE_WT="$WT_G" LATE_DB="$TMP_ROOT/t3gone-$tag/statev2.sqlite" LATE_DONE="$TMP_ROOT/late-$tag" REAL_GIT="$(command -v git)" CLEAN_SUPERSEDED_MIN_AGE_SECS=0 RACE_PATH="$GONE_DIR" RUN_REPO="$RG" run_wt prune)
        expect "13594: $tag: the removal was reached" "$out" test -e "$TMP_ROOT/late-$tag"
        aside=$(find "$RG/.claude/worktrees" -maxdepth 1 -name 'g.removing-*')
        case "$kind" in
            none) expect "13594: $tag: a finished tree goes" "$out" is_gone "$WT_G" ;;
            ignored) expect "13594: $tag: the late file stays" "$out" is_file "$WT_G/.env" ;;
            new) expect "13594: $tag: the late file stays" "$out" is_file "$WT_G/late.txt" ;;
            thread)
                expect "13594: $tag: the tree stays" "$out" is_dir "$WT_G"
                expect "13594: $tag: the thread is named" "$out" grepq "$out" -F "t-gone" ;;
            again)
                expect "13594: $tag: the late file stays beside the new folder" "$out" is_file "$aside/.env"
                expect "13594: $tag: the new folder stays" "$out" is_file "$WT_G/second.txt"
                expect "13594: $tag: the place is named" "$out" grepq "$out" -F "now stands at $aside" ;;
            half)
                expect "13594: $tag: what is left stands at its old place" "$out" is_dir "$WT_G"
                expect "13594: $tag: it is reported GUTTED" "$out" grepq "$out" -F "GUTTED"
                expect "13594: $tag: it is counted failed" "$out" grepq "$out" -F "0 skipped, 1 failed" ;;
        esac
        if [ "$kind" != again ]; then expect "13594: $tag: no half-moved folder is left" "$out" test -z "$aside"; fi
        case "$kind" in
            none|again|half) ;;
            *) expect "13594: $tag: git still works in the kept tree" "$out" git -C "$WT_G" status --porcelain ;;
        esac
    done
done
t3_table "$TMP_ROOT/t3codex" || exit 1
RX=$(mk_fix_repo repoX) || exit 1
printf '.codex/\n' >> "$RX/.git/info/exclude"
WT_XM=$(mkw "$RX" xm feat/xm 1) || exit 1
WT_XD=$(mkw_detached "$RX" xd) || exit 1
WT_XF=$(mkw "$RX" xf feat/xf 1) || exit 1
mkdir -p "$WT_XM/.codex" "$WT_XD/.codex"
WT_XT=$(mkw "$RX" xt feat/xt 0) || exit 1
mkdir -p "$WT_XT/.codex"; echo ours > "$WT_XT/.codex/config.toml"
{ git -C "$WT_XT" add -f .codex/config.toml && git -C "$WT_XT" commit -q -m xt; } || exit 1
echo mine > "$WT_XM/.codex/config.toml"
echo mine > "$WT_XD/.codex/config.toml"
out=$(T3_USERDATA="$TMP_ROOT/t3codex" RUN_REPO="$RX" run_wt prune)
expect "15: an ignored .codex/config.toml keeps a merged tree" "$out" is_file "$WT_XM/.codex/config.toml"
expect "15: and the merged tree's folder is named" "$out" grepq "$out" -E "feat/xm.*ignored files that may be user data, first: \.codex/"
expect "15: an ignored .codex/config.toml keeps a detached tree" "$out" is_file "$WT_XD/.codex/config.toml"
expect "15: a tree without one is removed beside them" "$out" is_gone "$WT_XF"
expect "15: a tree whose .codex holds only tracked files is removed" "$out" is_gone "$WT_XT"
RY=$(mk_fix_repo repoY) || exit 1
printf '*\n' >> "$RY/.git/info/exclude"
WT_YM=$(mkw "$RY" ym feat/ym 0) || exit 1
mkdir -p "$WT_YM/.codex"; echo mine > "$WT_YM/.codex/notes"
printf 'ym\n' > "$WT_YM/ym.txt"
{ git -C "$WT_YM" add -f ym.txt && git -C "$WT_YM" commit -q -m ym; } || exit 1
out=$(T3_USERDATA="$TMP_ROOT/t3codex" RUN_REPO="$RY" run_wt prune)
expect "15: a .codex folder ignored as a whole keeps a merged tree" "$out" is_file "$WT_YM/.codex/notes"
expect "15: and it is named as the folder" "$out" grepq "$out" -E "feat/ym.*first: \.codex/$"
RU=$(mk_fix_repo repoU) || exit 1
WT_UM=$(mkw "$RU" um feat/um 1) || exit 1
WT_UD=$(mkw_detached "$RU" ud) || exit 1
WT_UA=$(mkw "$RU" ua feat/ua 1) || exit 1
WT_UN=$(mkw "$RU" un feat/un 0) || exit 1
mkdir -p "$WT_UM/.codex" "$WT_UD/.codex" "$WT_UN/pkg"
echo mine > "$WT_UM/.codex/config.toml"
echo mine > "$WT_UD/.codex/config.toml"
echo mine > "$WT_UA/AGENTS.md"
echo ours > "$WT_UN/pkg/kept.txt"
{ git -C "$WT_UN" add pkg/kept.txt && git -C "$WT_UN" commit -q -m un; } || exit 1
echo mine > "$WT_UN/pkg/AGENTS.md"
out=$(T3_USERDATA="$TMP_ROOT/t3codex" RUN_REPO="$RU" run_wt prune)
expect "15: an untracked .codex/config.toml keeps a merged tree" "$out" is_file "$WT_UM/.codex/config.toml"
expect "15: an untracked .codex/config.toml keeps a detached tree" "$out" is_file "$WT_UD/.codex/config.toml"
expect "15: an untracked AGENTS.md keeps a merged tree" "$out" is_file "$WT_UA/AGENTS.md"
expect "15: and AGENTS.md is named" "$out" grepq "$out" -E "feat/ua .*not known strays.*AGENTS\.md"
expect "15: a nested AGENTS.md keeps a merged tree" "$out" is_file "$WT_UN/pkg/AGENTS.md"
expect "15: and the nested AGENTS.md is named" "$out" grepq "$out" -E "feat/un .*not known strays.*pkg/AGENTS\.md"
RV=$(mk_fix_repo repoV) || exit 1
printf 'AGENTS.md\n' >> "$RV/.git/info/exclude"
WT_VA=$(mkw "$RV" va feat/va 1) || exit 1
echo mine > "$WT_VA/AGENTS.md"
out=$(T3_USERDATA="$TMP_ROOT/t3codex" RUN_REPO="$RV" run_wt prune)
expect "15: an ignored AGENTS.md keeps a merged tree" "$out" is_file "$WT_VA/AGENTS.md"
expect "15: and it is named as ignored" "$out" grepq "$out" -E "feat/va.*ignored files that may be user data, first: AGENTS\.md"
RS=$(mk_fix_repo repoS) || exit 1
s_tree() {
    local path="$1" kind="$2" n="$1-$2"
    case "$path" in
        merged) mkw "$RS" "$n" "feat/$n" 1 ;;
        landed)
            mkw "$RS" "$n" "land/$n" 1 >/dev/null || return 1
            printf '%s\n' "$n" > "$RS/$n.txt"
            { git -C "$RS" add "$n.txt" && git -C "$RS" commit -q -m "landed $n"; } || return 1
            printf '%s\n' "$RS/.claude/worktrees/$n" ;;
        detached) mkw_detached "$RS" "$n" ;;
        parked)
            mkw "$RS" "$n" "park/$n" 1 >/dev/null || return 1
            push_to "$RS" "park/$n"
            printf '%s\n' "$RS/.claude/worktrees/$n" ;;
        superseded) mkw "$RS" "$n" "fix/$n" 0 ;;
    esac
}
S_TREES=()
for path in landed merged detached parked superseded; do
    for kind in changed notes unreadable clean; do
        wt=$(s_tree "$path" "$kind") || exit 1
        case "$kind" in
            changed) echo changed >> "$wt/README" ;;
            notes) echo mine > "$wt/notes.txt" ;;
            unreadable)
                echo "gitdir: $TMP_ROOT/no-such-gitdir" > "$wt/.git"
                ! git -C "$wt" rev-parse --git-dir >/dev/null 2>&1 || { echo "setup: git still reads $wt" >&2; exit 1; } ;;
        esac
        S_TREES+=("$wt")
    done
done
push_to "$RS" main
S_DET=$(mkw_detached "$RS" lone-detached) || exit 1
echo lone > "$S_DET/lone.txt"
{ git -C "$S_DET" add lone.txt && git -C "$S_DET" commit -q -m lone; } || exit 1
S_BR=$(mkw "$RS" lone-branch keep/lone 1) || exit 1
mkdir -p "$TMP_ROOT/t3settled"
python3 -I - "$TMP_ROOT/t3settled/statev2.sqlite" "${S_TREES[@]}" "$S_DET" "$S_BR" <<'PY' || exit 1
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
for n, path in enumerate(sys.argv[2:]):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,NULL,NULL,?)", ("t-s%d" % n, json.dumps({"worktreePath": path, "settledOverride": "settled"})))
con.commit()
PY
out=$(T3_USERDATA="$TMP_ROOT/t3settled" CLEAN_SUPERSEDED_MIN_AGE_SECS=0 RUN_REPO="$RS" run_wt prune --include-landed)
W_S="$RS/.claude/worktrees"
for path in merged landed detached parked superseded; do
    expect "15: settled $path: a changed tracked file stays" "$out" grepq "$(cat "$W_S/$path-changed/README" 2>/dev/null)" -F changed
    expect "15: settled $path: untracked notes stay" "$out" is_file "$W_S/$path-notes/notes.txt"
    expect "15: settled $path: a tree git cannot read stays" "$out" is_file "$W_S/$path-unreadable/README"
    expect "15: settled $path: a clean tree goes" "$out" is_gone "$W_S/$path-clean"
done
expect "15: settled: a detached commit on no remote stays" "$out" is_file "$S_DET/lone.txt"
expect "15: settled: a branch commit on no remote stays" "$out" is_dir "$S_BR"

echo "CASE 16: two prunes never run or remove at once"
# shellcheck source=scripts/lib/flock.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/flock.sh" || exit 1
REAL_FLOCK=$(type -P flock || printf '%s' "$SCRIPT_DIR/lib/flock-fallback/flock")
export REAL_FLOCK
hold_lock() {
    mkdir -p "$(dirname "$1")"
    rm -f "$TMP_ROOT/held" "$TMP_ROOT/release"
    (
        exec 5>"$1"
        himmel_flock -n 5 || exit 1
        : >"$TMP_ROOT/held"
        i=0
        while [ ! -e "$TMP_ROOT/release" ] && [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
    ) &
    HOLDER=$!
    local n=0
    while [ ! -e "$TMP_ROOT/held" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
    [ -e "$TMP_ROOT/held" ] || { echo "setup: lock holder never held $1" >&2; exit 1; }
}
drop_lock() { : >"$TMP_ROOT/release"; wait "$HOLDER" 2>/dev/null; }
tree_lock() {
    local p
    p=$(cd "$1" && pwd -P) || return 1
    printf '%s-%s.lock' "$(basename "$p" | sed -E 's/[^A-Za-z0-9._-]/-/g')" "$(printf '%s' "$p" | cksum | tr ' ' '-')"
}

SHIM3="$TMP_ROOT/race3-bin"
mkdir -p "$SHIM3"
cat > "$SHIM3/git" <<'SHIM'
#!/usr/bin/env bash
for last in "$@"; do :; done
case "${S3_MODE:-}:$*" in
    second:*" worktree remove "*)
        if [ ! -e "$S3_DONE" ]; then
            : > "$S3_DONE"
            (cd "$S3_REPO" && bash "$S3_SH" prune) > "$S3_OUT" 2>&1
            echo "rc=$?" >> "$S3_OUT"
        fi ;;
    probe:*" worktree remove "*)
        last="${last%.removing-*}"
        lock="$S3_REPO/.git/himmel-worktree-prune.d/$(basename "$last")-$(printf '%s' "$last" | cksum | tr ' ' '-').lock"
        state=free
        if [ -e "$lock" ] && ! "$REAL_FLOCK" -n "$lock" true; then state=held; fi
        echo "$(basename "$last")=$state" >> "$S3_OUT" ;;
    released:*" worktree add "*)
        state=free
        "$REAL_FLOCK" -n "$S3_REPO/.git/himmel-worktree-prune.lock" true || state=held
        echo "$state" > "$S3_OUT" ;;
    tip:*" update-ref $S3_REF "*)
        if [ ! -e "$S3_DONE" ]; then
            : > "$S3_DONE"
            "$REAL_GIT" "$@"; rc=$?
            "$REAL_GIT" -C "$S3_WT" commit -q --allow-empty -m race >/dev/null 2>&1
            exit "$rc"
        fi ;;
esac
exec "$REAL_GIT" "$@"
SHIM
cat > "$SHIM3/flock" <<'SHIM'
#!/usr/bin/env bash
[ -z "${FL_RC:-}" ] || exit "$FL_RC"
if [ -n "${FL_ON:-}" ] && [ "$*" = "$FL_ON" ] && [ ! -e "$FL_DONE" ]; then
    if [ -n "${FL_HOLD_WT:-}" ]; then
        (cd "$FL_HOLD_WT" && exec sleep 30) >/dev/null 2>&1 5>&- 6>&- 8>&- &
        echo "$!" > "$FL_DONE"
        sleep 1
    else
        [ -z "${FL_IGN_WT:-}" ] || echo kept > "$FL_IGN_WT/.env"
        [ -z "${FL_HEAD_WT:-}" ] || { git -C "$FL_HEAD_WT" checkout -q --detach && git -C "$FL_HEAD_WT" commit -q --allow-empty --no-verify -m detached-work; } 5>&- 6>&- 8>&-
        echo 0 > "$FL_DONE"
    fi
fi
exec "$REAL_FLOCK" "$@"
SHIM
chmod +x "$SHIM3/git" "$SHIM3/flock"
s3() {
    S3_REPO="$RK" S3_SH="$WORKTREE_SH" S3_OUT="$TMP_ROOT/s3.out" S3_DONE="$TMP_ROOT/s3.done" \
        REAL_GIT="$(command -v git)" RACE_PATH="$SHIM3" RUN_REPO="$RK" run_wt "$@"
}
s3_reset() { rm -f "$TMP_ROOT/s3.out" "$TMP_ROOT/s3.done" "$TMP_ROOT/fl.done"; }

RK=$(mk_fix_repo repoK) || exit 1
ln -s "$SCRIPT_DIR" "$RK/scripts"
echo "scripts" >> "$RK/.git/info/exclude"
FLEET_LOCK="$RK/.git/himmel-worktree-prune.lock"
WT_Q=$(mkw "$RK" q1 feat/q1 1) || exit 1

s3_reset
hold_lock "$FLEET_LOCK"
out=$(RUN_REPO="$RK" run_wt prune)
expect "11433q R16: a prune beside a held lock says it is skipped" "$out" grepq "$out" -F "another prune holds the lock — skipped"
expect "11433q R16: it exits 0" "$out" rc_is "$out" 0
expect "11433q R16: it removes nothing" "$out" is_dir "$WT_Q"
expect_not "11433q R16: it prints no summary" "$out" grepq "$out" -F "prune summary"
out=$(RUN_REPO="$RK" run_wt prune --dry-run)
expect "11433q control: a dry run takes no lock and still plans" "$out" grepq "$out" -F "would prune feat/q1"
out=$(RUN_REPO="$RK" run_wt prune --accounting-only)
expect "13438 control: a report-only run takes no lock and still reports" "$out" grepq "$out" -F "full accounting"
expect_not "13438 control: and it is not skipped" "$out" grepq "$out" -F "another prune holds the lock"
expect "13438 control: and it removes nothing" "$out" is_dir "$WT_Q"
out=$(RUN_REPO="$RK" run_wt prune --lock-wait 1)
expect "11433q: --lock-wait gives up after its wait" "$out" grepq "$out" -F "another prune holds the lock — skipped"
out=$(RUN_REPO="$RK" run_wt prune --dry-run --lock-wait 99999999999999999999)
expect "11433q: --lock-wait past the shell's integer range is refused" "$out" rc_is "$out" 2
out=$(RUN_REPO="$RK" run_wt new fix/q3)
expect "11433q3 R16c: new skips the prune beside a held lock" "$out" grepq "$out" -F "another prune holds the lock — skipped"
expect "11433q3 R16c: new still creates the tree" "$out" is_dir "$RK/.claude/worktrees/fix+q3"
expect "11433q3 R16c: new exits 0" "$out" rc_is "$out" 0
expect "11433q3 R16c: new removed nothing" "$out" is_dir "$WT_Q"
(sleep 2; : >"$TMP_ROOT/release") &
out=$(RUN_REPO="$RK" run_wt prune --lock-wait 60)
wait
expect "11433q: --lock-wait runs once the lock frees" "$out" is_gone "$WT_Q"
drop_lock

s3_reset
out=$(s3 new fix/q4)
expect "11433q3: a prune that held the lock lets the tree be created" "$out" is_dir "$RK/.claude/worktrees/fix+q4"
s3_reset
out=$(S3_MODE=released s3 new fix/q5)
expect "11433q3: new releases the lock before it creates" "$out" test "$(cat "$TMP_ROOT/s3.out" 2>/dev/null)" = free
git -C "$RK" worktree remove --force "$RK/.claude/worktrees/fix+q3" >/dev/null 2>&1
git -C "$RK" worktree remove --force "$RK/.claude/worktrees/fix+q4" >/dev/null 2>&1
git -C "$RK" worktree remove --force "$RK/.claude/worktrees/fix+q5" >/dev/null 2>&1

out=$(RUN_REPO="$RK" run_wt prune --lock-wait abc)
expect "11433q: a non-numeric --lock-wait is refused" "$out" rc_is "$out" 2
expect "11433q: the refusal names --lock-wait" "$out" grepq "$out" -F -- "--lock-wait: needs whole seconds"
out=$(RUN_REPO="$RK" run_wt prune --only fix/nothing --lock-wait 1)
expect "11433q: --lock-wait with --only is refused" "$out" grepq "$out" -F -- "--lock-wait belongs to a fleet prune"
expect "11433q: that refusal exits 2" "$out" rc_is "$out" 2

s3_reset
WT_Q2=$(mkw "$RK" q2 feat/q2 1) || exit 1
out=$(S3_MODE=second s3 prune)
second=$(cat "$TMP_ROOT/s3.out" 2>/dev/null)
expect "11433q R16: a second prune started mid-sweep is skipped" "$second" grepq "$second" -F "another prune holds the lock — skipped"
expect "11433q R16: the second prune exits 0" "$second" grepq "$second" -x "rc=0"
expect_not "11433q R16: the second prune sweeps nothing" "$second" grepq "$second" -F "prune summary"
expect "11433q R16: the first prune finishes its removal" "$out" is_gone "$WT_Q2"
expect "11433q R16: nothing is FAILED" "$out" grepq "$out" -F "1 pruned, 0 partial, 0 skipped, 0 failed"

s3_reset
hold_lock "$FLEET_LOCK"
kill -9 "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
sleep 0.5
WT_Q6=$(mkw "$RK" q6 feat/q6 1) || exit 1
out=$(RUN_REPO="$RK" run_wt prune)
expect "11433q control: a lock whose owner was killed does not block" "$out" is_gone "$WT_Q6"

s3_reset
mkw "$RK" am feat/am 1 >/dev/null || exit 1
mkw "$RK" as fix/as 0 >/dev/null || exit 1
mkw "$RK" ap fix/ap 1 >/dev/null || exit 1
push_to "$RK" fix/ap
mkw_detached "$RK" ad >/dev/null || exit 1
out=$(S3_MODE=probe CLEAN_SUPERSEDED_MIN_AGE_SECS=0 s3 prune)
probes=$(sort "$TMP_ROOT/s3.out" 2>/dev/null | tr '\n' ' ')
expect "11433s: all four arms hold the tree lock across their removal" "$probes $out" test "$probes" = "ad=held am=held ap=held as=held "

s3_reset
for t in bm bs bp bd; do
    case "$t" in
        bm) mkw "$RK" bm feat/bm 1 >/dev/null || exit 1 ;;
        bs) mkw "$RK" bs fix/bs 0 >/dev/null || exit 1 ;;
        bp) mkw "$RK" bp fix/bp 1 >/dev/null || exit 1; push_to "$RK" fix/bp ;;
        bd) mkw_detached "$RK" bd >/dev/null || exit 1 ;;
    esac
    hold_lock "$RK/.git/himmel-worktree-prune.d/$(tree_lock "$RK/.claude/worktrees/$t")"
    out=$(CLEAN_SUPERSEDED_MIN_AGE_SECS=0 s3 prune)
    expect "11433s2 $t: a busy tree lock keeps the tree" "$out" is_dir "$RK/.claude/worktrees/$t"
    expect "11433s2 $t: it says another prune is removing it" "$out" grepq "$out" -F "in use: another prune is removing this tree — kept ($RK/.claude/worktrees/$t)"
    expect "11433s2 $t: it is class=live" "$out" grepq "$out" -E "class=live path=$RK/.claude/worktrees/$t"
    expect "11433s2 $t: nothing is FAILED" "$out" grepq "$out" -F " 0 failed"
    drop_lock
    out=$(CLEAN_SUPERSEDED_MIN_AGE_SECS=0 s3 prune)
    expect "11433s2 $t control: with the lock free the same tree goes" "$out" is_gone "$RK/.claude/worktrees/$t"
done

s3_reset
WT_K1=$(mkw "$RK" k1 feat/k1 1) || exit 1
hold_lock "$RK/.git/himmel-worktree-prune.d/$(tree_lock "$WT_K1")"
(
    n=0
    while [ ! -e "$TMP_ROOT/fl.done" ] && [ "$n" -lt 200 ]; do sleep 0.1; n=$((n + 1)); done
    rm -f "$WT_K1/.git"
    : >"$TMP_ROOT/release"
) &
out=$(FL_ON="-w 30 6" FL_DONE="$TMP_ROOT/fl.done" s3 prune --only "$WT_K1")
wait
expect "11433s3: a registered tree that lost its .git link is reported GUTTED" "$out" grepq "$out" -F "GUTTED"
expect_not "11433s3: it is not reported as unregistered" "$out" grepq "$out" -F "is not a registered worktree"
expect "11433s3: it is counted failed" "$out" grepq "$out" -F "0 pruned, 0 partial, 0 skipped, 1 failed"
git -C "$RK" worktree remove --force "$WT_K1" >/dev/null 2>&1 || { rm -rf "$WT_K1"; git -C "$RK" worktree prune; }

s3_reset
WT_FH=$(mkw "$RK" fh feat/fh 1) || exit 1
echo '{}' > "$WT_FH/package-lock.json"
out=$(FL_ON="-n 6" FL_DONE="$TMP_ROOT/fl.done" FL_HOLD_WT="$WT_FH" s3 prune)
expect "11433s4: a process that enters before the forced remove keeps the tree" "$out" is_dir "$WT_FH"
expect "11433s4: the late hold is reported" "$out" grepq "$out" -F "feat/fh gained a hold during prune"
[ ! -s "$TMP_ROOT/fl.done" ] || kill "$(cat "$TMP_ROOT/fl.done")" 2>/dev/null
git -C "$RK" worktree remove --force "$WT_FH" >/dev/null 2>&1

s3_reset
WT_TM=$(mkw "$RK" tm fix/tm 1) || exit 1
push_to "$RK" fix/tm
out=$(S3_MODE=tip S3_REF=refs/checkpoints/tm-reclaim S3_WT="$WT_TM" s3 prune --only "$WT_TM" --only-allow-unmerged)
expect "11433t: the race fired" "$out" test -e "$TMP_ROOT/s3.done"
expect "11433t: a branch that moves after its checkpoint keeps the tree" "$out" is_dir "$WT_TM"
expect "11433t: the branch keeps the new commit" "$out" test "$(git -C "$RK" log -1 --format=%s fix/tm 2>/dev/null)" = race
expect "11433t: the move is reported" "$out" grepq "$out" -F "fix/tm moved during prune"

for t in lm ld; do
    for who in entered nobody; do
        s3_reset
        n="$t-$who"
        case "$t" in
            lm) WT_L=$(mkw "$RK" "$n" "feat/$n" 1) || exit 1; said="feat/$n gained a hold during prune" ;;
            ld) WT_L=$(mkw_detached "$RK" "$n") || exit 1; echo '{}' > "$WT_L/package-lock.json"; said="is held (in use by a live process) — skipped" ;;
        esac
        if [ "$who" = entered ]; then
            out=$(FL_ON="-w 30 6" FL_DONE="$TMP_ROOT/fl.done" FL_HOLD_WT="$WT_L" s3 prune --only "$WT_L")
            pid=$(cat "$TMP_ROOT/fl.done" 2>/dev/null)
            [ "$pid" -gt 0 ] 2>/dev/null || pid=''
            expect "11433u $t: a process that enters during the lock wait keeps the tree" "$out" is_dir "$WT_L"
            expect "11433u $t: the process was recorded" "$out" test -n "$pid"
            [ -z "$pid" ] || expect "11433u $t: the process is still alive" "$out" kill -0 "$pid"
            expect "11433u $t: the hold is reported" "$out" grepq "$out" -F "$said"
            [ -z "$pid" ] || kill "$pid" 2>/dev/null
            git -C "$RK" worktree remove --force "$WT_L" >/dev/null 2>&1
        else
            out=$(FL_ON="-w 30 6" FL_DONE="$TMP_ROOT/fl.done" s3 prune --only "$WT_L")
            expect "11433u $t control: the lock wait happened" "$out" test -e "$TMP_ROOT/fl.done"
            expect "11433u $t control: with nobody in the tree it goes" "$out" is_gone "$WT_L"
        fi
    done
done

for t in wd wm; do
    [ "$t" = wd ] || [ "$(uname -s)" != Darwin ] || continue
    for who in written nothing; do
        s3_reset
        n="$t-$who"
        case "$t" in
            wd) WT_I=$(mkw_detached "$RK" "$n") || exit 1 ;;
            wm) WT_I=$(mkw "$RK" "$n" "feat/$n" 1 "$HOME/.t3/worktrees/proj/$n") || exit 1 ;;
        esac
        if [ "$who" = written ]; then
            out=$(FL_ON="-w 30 6" FL_DONE="$TMP_ROOT/fl.done" FL_IGN_WT="$WT_I" s3 prune --only "$WT_I")
            expect "11433w $t: an ignored file written during the lock wait survives" "$out" is_file "$WT_I/.env"
            expect "11433w $t: the reason is reported" "$out" grepq "$out" -F "gained ignored files that may be user data during prune"
            git -C "$RK" worktree remove --force "$WT_I" >/dev/null 2>&1
        else
            out=$(FL_ON="-w 30 6" FL_DONE="$TMP_ROOT/fl.done" s3 prune --only "$WT_I")
            expect "11433w $t control: with nothing written it goes" "$out" is_gone "$WT_I"
        fi
    done
done

s3_reset
WT_D=$(mkw "$RK" head-moved feat/head-moved 1) || exit 1
out=$(FL_ON="-w 30 6" FL_DONE="$TMP_ROOT/fl.done" FL_HEAD_WT="$WT_D" s3 prune --only "$WT_D")
expect "11433x: a commit made on a detached HEAD during the lock wait keeps the tree" "$out" test "$(git -C "$WT_D" log -1 --format=%s 2>/dev/null)" = detached-work
expect "11433x: the move is reported" "$out" grepq "$out" -F "feat/head-moved moved during prune"
git -C "$RK" worktree remove --force "$WT_D" >/dev/null 2>&1

s3_reset
WT_P1=$(mkw "$RK" col+x fix/col1 1) || exit 1
WT_P2=$(mkw "$RK" col-x fix/col2 1) || exit 1
push_to "$RK" fix/col1
push_to "$RK" fix/col2
for t in "$WT_P1" "$WT_P2"; do out=$(RUN_REPO="$RK" run_wt prune --only "$t" --only-allow-unmerged); done
locks=("$RK/.git/himmel-worktree-prune.d"/col-x*.lock)
expect "11433y: trees whose names differ only by + and - get a lock each" "$out" test "${#locks[@]}" = 2

for mode in fleet only; do
    s3_reset
    WT_X=$(mkw "$RK" "x-$mode" "feat/x-$mode" 1) || exit 1
    args=(prune)
    [ "$mode" = fleet ] || args=(prune --only "$WT_X")
    out=$(FL_RC=71 s3 "${args[@]}")
    expect "11433v $mode: a flock that exits 71 does not stop the prune" "$out" is_gone "$WT_X"
    expect "11433v $mode: one WARN names the code" "$out" test "$(grep -c "WARN clean-garden: the lock tool exited 71" <<<"$out")" = 1
    expect_not "11433v $mode: no other prune is claimed" "$out" grepq "$out" -F "another prune"
done

echo "CASE 18: a tree in the scratch folder goes after a day without use, unless something in it is only there"
R18=$(mk_fix_repo repo18) || exit 1
S18="$HIMMEL_TMP_ROOT/t18"
age_18() {
    local gd
    gd=$(git -C "$1" rev-parse --absolute-git-dir) || exit 1
    touch -t "$ts_25h" "$1" "$gd/index" "$gd/HEAD" "$gd/logs/HEAD" || exit 1
}
S18_DET=$(mkw_detached "$R18" det "$S18/det") || exit 1
S18_LOG=$(mkw_detached "$R18" log "$S18/log") || exit 1
S18_NEW=$(mkw_detached "$R18" new "$S18/new") || exit 1
S18_OUT=$(mkw_detached "$R18" out "$TMP_ROOT/elsewhere18/out") || exit 1
S18_MAIN=$(mkw "$R18" onmain s18/onmain 0 "$S18/onmain") || exit 1
S18_PUSHED=$(mkw "$R18" pushed s18/pushed 1 "$S18/pushed") || exit 1
S18_LOCAL=$(mkw "$R18" local s18/local 1 "$S18/local") || exit 1
S18_DIRTY=$(mkw "$R18" dirty s18/dirty 1 "$S18/dirty") || exit 1
S18_PR=$(mkw "$R18" pr open/s18-pr 1 "$S18/pr") || exit 1
S18_LOCK=$(mkw "$R18" lock s18/lock 1 "$S18/lock") || exit 1
S18_T3=$(mkw "$R18" t3 s18/t3 1 "$S18/t3") || exit 1
for b in s18/pushed s18/dirty open/s18-pr s18/lock s18/t3; do push_to "$R18" "$b"; done
git -C "$R18" fetch -q origin || exit 1
printf 'x\n' > "$S18_DIRTY/notes.txt"
git -C "$R18" worktree lock --reason "by hand" "$S18_LOCK" || exit 1
t3_table "$TMP_ROOT/t3s18/userdata" "$S18_T3" || exit 1
for t in "$S18_DET" "$S18_LOG" "$S18_OUT" "$S18_MAIN" "$S18_PUSHED" "$S18_LOCAL" "$S18_DIRTY" "$S18_PR" "$S18_LOCK" "$S18_T3"; do age_18 "$t"; done
S18_GD=$(git -C "$S18_LOG" rev-parse --absolute-git-dir) || exit 1
awk -F'\t' -v OFS='\t' -v old="$(($(date +%s) - 90000))" '{ n = split($1, a, " "); a[n - 1] = old; $1 = a[1]; for (i = 2; i <= n; i++) $1 = $1 " " a[i]; print }' "$S18_GD/logs/HEAD" > "$TMP_ROOT/log18" || exit 1
cat "$TMP_ROOT/log18" > "$S18_GD/logs/HEAD" || exit 1
S18_TIP=$(git -C "$R18" rev-parse s18/pushed)
out=$(T3CODE_HOME="$TMP_ROOT/t3s18" RUN_REPO="$R18" run_wt prune --dry-run)
expect_not "18: a prune without --merged-idle-hours leaves them alone" "$out" grepq "$out" -E "DRY clean-garden: would reclaim"
out=$(T3CODE_HOME="$TMP_ROOT/t3s18" RUN_REPO="$R18" run_wt prune --dry-run --merged-idle-hours 48)
expect_not "18: 25 hours are not enough when 48 are asked for" "$out" grepq "$out" -E "DRY clean-garden: would reclaim"
out=$(T3CODE_HOME="$TMP_ROOT/t3s18" RUN_REPO="$R18" run_wt prune --merged-idle-hours 1)
expect "18: a detached tree with its tip on main goes" "$out" is_gone "$S18_DET"
expect "18: a log file that only git's maintenance wrote again is no use" "$out" is_gone "$S18_LOG"
expect "18: a tree whose branch is on main goes" "$out" is_gone "$S18_MAIN"
expect "18: a tree whose branch is pushed goes" "$out" is_gone "$S18_PUSHED"
expect "18: both branches stay" "$out" test "$(git -C "$R18" for-each-ref --format=x refs/heads/s18/onmain refs/heads/s18/pushed | grep -c x):$(git -C "$R18" rev-parse s18/pushed)" = "2:$S18_TIP"
expect "18: a tree used within the day stays" "$out" is_dir "$S18_NEW"
expect "18: a tree in any other folder stays" "$out" is_dir "$S18_OUT"
expect "18: a tree with a commit that is only here stays" "$out" is_dir "$S18_LOCAL"
expect "18: a tree with a new file stays" "$out" is_file "$S18_DIRTY/notes.txt"
expect "18: a tree with an open pull request stays" "$out" is_dir "$S18_PR"
expect "18: a locked tree stays" "$out" is_dir "$S18_LOCK"
expect "18: a tree of an open T3 thread stays" "$out" is_dir "$S18_T3"

expect_not "17: portability: suite uses portable touch -t instead of GNU relative timestamps" "" grep -qE 'touch[[:space:]]+-d' "$SCRIPT_DIR/test-worktree-orphans.sh"
echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
