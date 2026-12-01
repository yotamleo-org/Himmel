#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in test-series-ledger.sh
# scripts/handover/chief-kit/test-series-next.sh - suite for series-next.sh, the driver of a stacked series
# (design section 5.2, failure rows F1 F2 F5 F7 F10 F13, invariants I3 I4 I5):
#   1. F5/F7  start       -> only the ledger's writer starts; one start per leg; item worktree on series/<sid>/<key>, locked
#   2. F1     pass        -> refuses a dirty authoring tree (names the key) and a HEAD past the ledger wip (SERIES-DRIFT)
#   3. commit/pass        -> commit records wip + committed; pass moves the writer; every other verb leaves it alone
#   4. F5     after pass  -> the old writer is refused, the new one starts the next item cut from the previous wip
#   5. F13    prune       -> the real worktree.sh prune keeps the locked item worktree (an unlocked twin is pruned)
#   6. F2     status      -> rows from ledger, git and gh alone; SERIES-DRIFT; GO-FILE; PR state
#   7. F10    abandon     -> marks the item abandoned; status prints PARENT-ABANDONED for the next item
#   8. item scope         -> start prints scope / do_not / commit_text from the ledger item; none = no block
#   9. integration        -> a ledger made by real gen-briefs, advanced by start + commit, holds the item's file in
#                            the real next-dispatchable.sh
#  10. series.md          -> exists, carries the hand-off order and the 8583 sentence
# SERIES_NEXT overrides the script under test (the RED control). Hermetic: temp dir, local bare origin, gh shim.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/../.." && pwd)"
DOCS="$(cd "$HERE/../../../docs/handover/worker-sections" && pwd)"
SCRIPT="${SERIES_NEXT:-$HERE/series-next.sh}"
LEDGER_PY="$HERE/series-ledger.py"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/series-next-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd -P)"
fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: output does not contain [$3]: [$2]"; fails=$((fails+1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: output contains [$3]: [$2]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }
sl()   { python3 -I "$LEDGER_PY" "$@"; }
jget() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2"; }

# nothing of the operator's environment may leak in: scratch HOME, a local origin that stands in for github
export HOME="$tmp/home"; mkdir -p "$HOME"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY
export XDG_CONFIG_HOME="$HOME/.config" GIT_CONFIG_NOSYSTEM=1 FORGE=github
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES SERIES_LEDGER_LOCK_TIMEOUT HIMMEL_FLAG_STACKED_SERIES
export HANDOVER_DIR="$tmp/handovers"; mkdir -p "$HANDOVER_DIR/.locks/go"
export HIMMEL_CORE_CHECK_BATCH=off
export HIMMEL_FLAG_PR_SIZE_GATE=0

git init -q --bare "$tmp/origin.git"
REPO="$tmp/repo"
git clone -q "$tmp/origin.git" "$REPO" 2>/dev/null
git -C "$REPO" config user.email t@test.local
git -C "$REPO" config user.name t
git -C "$REPO" config maintenance.auto false
git -C "$REPO" checkout -q -b main
printf 'base\n' > "$REPO/base.txt"
git -C "$REPO" add base.txt
git -C "$REPO" commit -q -m base
git -C "$REPO" push -q origin HEAD:main
git -C "$REPO" remote set-head origin main >/dev/null 2>&1 || git -C "$REPO" fetch -q origin
MAIN="$(git -C "$REPO" rev-parse HEAD)"

# gh shim: PR rows come from two fixture files. pulls = what `gh api --paginate repos/owner/repo/pulls` lists (worktree.sh
# prune reads it); prs = what `gh pr list --head <branch>` prints after its --jq (series-next status reads it).
mkdir -p "$tmp/bin"
export GH_PULLS="$tmp/gh.pulls" GH_PRS="$tmp/gh.prs"; : > "$GH_PULLS"; : > "$GH_PRS"
cat > "$tmp/bin/gh" <<'SHIM'
#!/usr/bin/env bash
case "$*" in
    *"auth status"*) exit 0 ;;
    *"repo view"*) echo owner/repo; exit 0 ;;
    *"api --paginate repos/owner/repo/pulls"*) cat "$GH_PULLS"; exit 0 ;;
    "pr list"*)
        b=""; p=""
        for a in "$@"; do [ "$p" = "--head" ] && b="$a"; p="$a"; done
        [ -n "${GH_PR_FAIL:-}" ] && exit 1
        awk -F'\t' -v b="$b" '$1 == b { print $2 "\t" $3 "\t" $4 }' "$GH_PRS"
        exit 0 ;;
esac
exit 0
SHIM
chmod +x "$tmp/bin/gh"
export GH_CMD="$tmp/bin/gh"

sn()      { rc=0; out="$( cd "$REPO" && bash "$SCRIPT" "$@" 2>&1 )" || rc=$?; }          # run from the primary checkout
sn_in()   { local d="$1"; shift; rc=0; out="$( cd "$d" && bash "$SCRIPT" "$@" 2>&1 )" || rc=$?; }
wtp()     { printf '%s/.claude/worktrees/series+%s+%s' "$REPO" "$1" "$2"; }
islocked() { git -C "$REPO" worktree list --porcelain | awk -v p="$1" '$1 == "worktree" { cur = ($2 == p) } cur && $1 == "locked" { f = 1 } END { exit !f }'; }
mk() { # <ledger> <writer> <key>...: a fresh ledger (sid = file name) with planned items
    local l="$1" w="$2"; shift 2
    sl create --ledger "$l" --sid "$(basename "$l" .json)" --completes-ticket no --writer "$w" || return 1
    local k; for k in "$@"; do sl add-item --ledger "$l" --key "$k" --writes "f-$k.txt" || return 1; done
}
commit_in() { # <worktree> <file>: one real commit
    printf 'work %s\n' "$2" > "$1/$2"; git -C "$1" add "$2"; git -C "$1" commit -q -m "work $2"
}

A="$tmp/handovers/doc-A.md"; B="$tmp/handovers/doc-B.md"; C="$tmp/handovers/doc-C.md"
L1="$tmp/ledgers/s1.json"; mkdir -p "$tmp/ledgers"
mk "$L1" "$A" K1 K2 K3 || { echo "FAIL: fixture ledger"; exit 1; }

# --- 1. F5 / F7: start --------------------------------------------------------------------------------------------
sn start --ledger "$L1" --doc "$B" K1
check "1: start by a doc that is not the writer refuses rc 2" "$rc" 2
contains "1: the refusal names the writer" "$out" "$A"
check "1: the refusal creates no worktree" "$([ -e "$(wtp s1 K1)" ] && echo yes || echo no)" no
check "1: the refusal leaves the item planned" "$(jget "$L1" 'd["items"][0]["state"]')" planned

sn start --ledger "$L1" --doc "$A" K1
check "1: start by the writer rc 0" "$rc" 0
check "1: item branch" "$(jget "$L1" 'd["items"][0]["branch"]')" series/s1/K1
check "1: item worktree" "$(jget "$L1" 'd["items"][0]["worktree"]')" "$(wtp s1 K1)"
check "1: item state authoring" "$(jget "$L1" 'd["items"][0]["state"]')" authoring
check "1: the first item is cut from origin/main" "$(jget "$L1" 'd["items"][0]["cut_from"]')" "$MAIN"
check "1: wip starts at the cut" "$(jget "$L1" 'd["items"][0]["wip"]')" "$MAIN"
check "1: the worktree is on the item branch at the cut" "$(git -C "$(wtp s1 K1)" rev-parse --abbrev-ref HEAD) $(git -C "$(wtp s1 K1)" rev-parse HEAD)" "series/s1/K1 $MAIN"
check "1: the worktree is locked (F13)" "$(islocked "$(wtp s1 K1)" && echo locked || echo free)" locked
check "1: start leaves the writer" "$(jget "$L1" 'd["writer"]')" "$A"
lacks "1: an item with no scope fields prints no ITEM-SCOPE block" "$out" "ITEM-SCOPE"

sn start --ledger "$L1" --doc "$A" K2
check "1: F7 a second start from the same doc refuses rc 2" "$rc" 2
contains "1: F7 refusal text" "$out" "one item per leg: hand off at READY"
check "1: F7 the second item stays planned" "$(jget "$L1" 'd["items"][1]["state"]')" planned
sn start --ledger "$L1" --doc "$A" K1
check "1: a started item cannot start again" "$rc" 2

# --- 2. F1: pass refusals --------------------------------------------------------------------------------------------
W1="$(wtp s1 K1)"
printf 'uncommitted\n' > "$W1/dirty.txt"
sn pass --ledger "$L1" --doc "$A" "$B"
check "2: F1 pass over a dirty authoring tree refuses rc 2" "$rc" 2
contains "2: F1 the refusal names the key" "$out" K1
check "2: F1 pass moved nothing" "$(jget "$L1" 'd["writer"]') $(jget "$L1" 'len(d["passes"])')" "$A 0"
sn commit --ledger "$L1" --doc "$A" K1
check "2: commit over a dirty tree refuses rc 2" "$rc" 2
check "2: the refused commit leaves the item authoring" "$(jget "$L1" 'd["items"][0]["state"]')" authoring
git -C "$W1" add dirty.txt; git -C "$W1" commit -q -m "k1 work"
sn pass --ledger "$L1" --doc "$A" "$B"
check "2: F1 pass with HEAD past the ledger wip refuses rc 2" "$rc" 2
contains "2: F1 SERIES-DRIFT K1 wip" "$out" "SERIES-DRIFT K1 wip"
check "2: F1 drift pass moved nothing" "$(jget "$L1" 'd["writer"]')" "$A"

# --- 3. commit / pass ---------------------------------------------------------------------------------------------
sn commit --ledger "$L1" --doc "$B" K1
check "3: commit by a non-writer refuses rc 2" "$rc" 2
sn commit --ledger "$L1" --doc "$A" K1
check "3: commit rc 0" "$rc" 0
K1WIP="$(git -C "$W1" rev-parse HEAD)"
check "3: commit records wip = the worktree HEAD" "$(jget "$L1" 'd["items"][0]["wip"]')" "$K1WIP"
check "3: commit moves the item to committed" "$(jget "$L1" 'd["items"][0]["state"]')" committed
check "3: commit leaves the writer" "$(jget "$L1" 'd["writer"]')" "$A"
sn commit --ledger "$L1" --doc "$A" K1
check "3: committing a committed item with nothing new is a no-op rc 0" "$rc $(jget "$L1" 'd["items"][0]["wip"]')" "0 $K1WIP"
sn commit --ledger "$L1" --doc "$A" K2
check "3: committing a planned item refuses rc 2" "$rc" 2

sn pass --ledger "$L1" --doc "$B" "$C"
check "3: pass by a non-writer refuses rc 2" "$rc" 2
sn pass --ledger "$L1" --doc "$A" "$B"
check "3: pass over committed clean work rc 0" "$rc" 0
check "3: pass moves the writer" "$(jget "$L1" 'd["writer"]')" "$B"
check "3: pass appends one {from,to}" "$(jget "$L1" 'd["passes"][0]["from"] + " " + d["passes"][0]["to"] + " " + str(len(d["passes"]))')" "$A $B 1"

# --- 4. F5 after pass ---------------------------------------------------------------------------------------------
sn commit --ledger "$L1" --doc "$A" K1
check "4: F5 the old writer is refused after pass" "$rc" 2
contains "4: F5 the refusal names the new writer" "$out" "$B"
sn start --ledger "$L1" --doc "$B" K2
check "4: F5 the new writer starts the next item rc 0" "$rc" 0
W2="$(wtp s1 K2)"
check "4: the next item is cut from the previous item's wip" "$(jget "$L1" 'd["items"][1]["cut_from"]') $(git -C "$W2" rev-parse HEAD)" "$K1WIP $K1WIP"
check "4: the next item's worktree is locked" "$(islocked "$W2" && echo locked || echo free)" locked
check "4: start leaves the writer" "$(jget "$L1" 'd["writer"]')" "$B"
sn start --ledger "$L1" --doc "$B" K3
check "4: F7 holds for the new writer too" "$rc" 2

# --- 5. F13: worktree.sh prune keeps the locked item worktree -------------------------------------------------------
# prune matches a merged PR row by branch name and exact tip. The row below says the PR for K2's branch merged at the very
# sha K2 starts on (K1's head); the twin is an UNLOCKED worktree on the same sha with the same row.
git -C "$REPO" worktree add -q -b series/s1/TWIN "$(wtp s1 TWIN)" "$K1WIP" 2>/dev/null; twin_rc=$?
check "5: F13 the unlocked twin was created (else the prune control is vacuous)" "$twin_rc $([ -e "$(wtp s1 TWIN)" ] && echo exists || echo missing)" "0 exists"
printf 'owner/repo\tseries/s1/K2\tmerged\t%s\nowner/repo\tseries/s1/TWIN\tmerged\t%s\n' "$K1WIP" "$K1WIP" > "$GH_PULLS"
prune_out="$( cd "$REPO" && bash "$SCRIPTS/worktree.sh" prune 2>&1 )"; prune_rc=$?
[ "$prune_rc" = 0 ] || printf '%s\n' "$prune_out"
check "5: F13 prune rc 0" "$prune_rc" 0
check "5: F13 the unlocked twin is pruned (the control)" "$([ -e "$(wtp s1 TWIN)" ] && echo kept || echo pruned)" pruned
check "5: F13 the locked item worktree is kept" "$([ -e "$W2" ] && echo kept || echo pruned)" kept
check "5: F13 the earlier locked item worktree is kept" "$([ -e "$W1" ] && echo kept || echo pruned)" kept
: > "$GH_PULLS"

# --- 6. F2: status from ledger, git and gh alone --------------------------------------------------------------------
sn_in "$W2" status --ledger "$L1"
check "6: status rc 0, run from another worktree of the repo" "$rc" 0
contains "6: F2 K1 row: state, wip, ahead count, no PR" "$out" "ITEM K1 state=committed wip=${K1WIP:0:12} ahead=1 pr=-"
contains "6: F2 K2 row: state, wip, ahead count" "$out" "ITEM K2 state=authoring wip=${K1WIP:0:12} ahead=0 pr=-"
contains "6: F2 K3 row: planned" "$out" "ITEM K3 state=planned"
lacks "6: F2 no drift while ledger and git agree" "$out" "SERIES-DRIFT"
contains "6: status names the series and its writer" "$out" "SERIES s1 writer=$B"
commit_in "$W2" k2.txt
sn status --ledger "$L1"
contains "6: F2 a worktree HEAD past the ledger wip gives SERIES-DRIFT K2 wip" "$out" "SERIES-DRIFT K2 wip"
check "6: status changed nothing" "$(jget "$L1" 'd["items"][1]["wip"]') $(jget "$L1" 'd["writer"]')" "$K1WIP $B"
sl set --ledger "$L1" --key K2 wip="$K1WIP" >/dev/null   # (undo the drift for the rows below)
git -C "$W2" reset -q --hard "$K1WIP"

# status of a published item: the PR comes from gh by publish_branch; a GO file for it is named
L5="$tmp/ledgers/s5.json"; mk "$L5" "$A" K1 K2 || exit 1
PUBHEAD="$(printf 'published\n' | git -C "$REPO" hash-object --stdin)"
sl set --ledger "$L5" --key K1 state=published publish_branch=series/s5/K1-pub published_head="$PUBHEAD" wip="$MAIN" cut_from="$MAIN" >/dev/null
printf 'series/s5/K1-pub\t4242\tMERGED\t%s\n' "$PUBHEAD" > "$GH_PRS"
sn status --ledger "$L5"
contains "6: a published item's row carries the PR from gh" "$out" "ITEM K1 state=published wip=${MAIN:0:12} ahead=0 pr=#4242 MERGED"
lacks "6: no GO-FILE without a GO file" "$out" "GO-FILE"
printf 'go\n' > "$HANDOVER_DIR/.locks/go/4242.$PUBHEAD"
sn status --ledger "$L5"
contains "6: GO-FILE <pr> <path> when the GO file exists" "$out" "GO-FILE 4242 $HANDOVER_DIR/.locks/go/4242.$PUBHEAD"
# a shell with no HANDOVER_DIR still names the GO file under the root the repo's .env configures
FXR="$tmp/fxrepo"; CFG="$tmp/cfgroot"
rm -rf "$FXR" "$CFG"
mkdir -p "$FXR/scripts/handover" "$FXR/handovers" "$CFG/.locks/go"
git -C "$FXR" init -q -b main
cp -R "$HERE/../../lib" "$FXR/scripts/lib"; cp -R "$HERE" "$FXR/scripts/handover/chief-kit"
printf 'HANDOVER_DIR=%s\n' "$CFG" > "$FXR/.env"
printf 'go\n' > "$CFG/.locks/go/4242.$PUBHEAD"
out="$( cd "$REPO" && env -u HANDOVER_DIR -u HIMMEL_CONFIG_DIR bash "$FXR/scripts/handover/chief-kit/series-next.sh" status --ledger "$L5" 2>&1 )"
contains "6: no HANDOVER_DIR: GO-FILE names the configured root's GO file" "$out" "GO-FILE 4242 $CFG/.locks/go/4242.$PUBHEAD"
GH_PR_FAIL=1 sn status --ledger "$L5"
contains "6: a gh failure shows pr=unknown, never a guess" "$out" "ITEM K1 state=published wip=${MAIN:0:12} ahead=0 pr=unknown"
: > "$GH_PRS"
sl set --ledger "$L5" --key K2 state=committed wip="$MAIN" worktree="$tmp/gone" >/dev/null
sn status --ledger "$L5"
contains "6: a committed item whose worktree is gone is drift" "$out" "SERIES-DRIFT K2 worktree"
sn status --ledger "$tmp/ledgers/none.json"
check "6: status of a missing ledger fails rc 1" "$rc" 1

# --- 7. F10: abandon --------------------------------------------------------------------------------------------------
L2="$tmp/ledgers/s2.json"; mk "$L2" "$A" K1 K2 || exit 1
sn abandon --ledger "$L2" --doc "$B" K1
check "7: abandon by a non-writer refuses rc 2" "$rc" 2
check "7: the refused abandon changed nothing" "$(jget "$L2" 'd["items"][0]["state"]')" planned
sn abandon --ledger "$L2" --doc "$A" K1
check "7: F10 abandon rc 0" "$rc" 0
check "7: F10 abandon marks K1 abandoned" "$(jget "$L2" 'd["items"][0]["state"]')" abandoned
check "7: abandon leaves the writer" "$(jget "$L2" 'd["writer"]')" "$A"
sn status --ledger "$L2"
contains "7: F10 status prints PARENT-ABANDONED K2" "$out" "PARENT-ABANDONED K2"
lacks "7: the abandoned item itself is not flagged" "$out" "PARENT-ABANDONED K1"
sn abandon --ledger "$L2" --doc "$A" K1
check "7: abandoning an abandoned item refuses rc 2" "$rc" 2
sn abandon --ledger "$L2" --doc "$A" K9
check "7: abandoning an unknown key refuses rc 2" "$rc" 2

# --- 7b. an abandoned item that never got a wip does not strand the next one ---------------------------------------------
L9="$tmp/ledgers/s9.json"; mk "$L9" "$A" K1 K2 || exit 1
sn abandon --ledger "$L9" --doc "$A" K1
sn start --ledger "$L9" --doc "$A" K2
check "7b: the first item abandoned, the second starts rc 0" "$rc" 0
check "7b: and is cut from origin/main" "$(jget "$L9" 'd["items"][1]["cut_from"]')" "$MAIN"
L10="$tmp/ledgers/s10.json"; mk "$L10" "$A" K1 K2 K3 || exit 1
sl set --ledger "$L10" --key K1 state=committed wip="$K1WIP" >/dev/null
sn abandon --ledger "$L10" --doc "$A" K2
sn start --ledger "$L10" --doc "$A" K3
check "7b: a middle item abandoned unstarted, the third starts rc 0" "$rc" 0
check "7b: and is cut from the nearest earlier wip" "$(jget "$L10" 'd["items"][2]["cut_from"]')" "$K1WIP"

# --- 8. the item's own scope, do-not lines and commit text ----------------------------------------------------------------
# a test-only fixture edit: series-ledger.py set does not list these item fields yet, so no production path writes them
cat > "$tmp/addfields.py" <<'PYEOF'
import json, sys
path = sys.argv[1]
d = json.load(open(path))
d["items"][1]["scope"] = "Edit only scripts/y.sh"
d["items"][1]["do_not"] = ["Do not touch scripts/x", "Do not turn stacked_series on"]
d["items"][1]["commit_text"] = "feat(y): [HIMMEL-9] y does the thing"
json.dump(d, open(path, "w"), indent=2)
PYEOF
L3="$tmp/ledgers/s3.json"; mk "$L3" "$A" K1 K2 || exit 1
sl set --ledger "$L3" --key K1 state=committed wip="$MAIN" branch=series/s3/K1 >/dev/null
python3 -I "$tmp/addfields.py" "$L3"
sn start --ledger "$L3" --doc "$A" K2
check "8: start on an item with scope fields rc 0" "$rc" 0
contains "8: the block opens with ITEM-SCOPE <key>" "$out" "ITEM-SCOPE K2"
contains "8: HIMMEL-8583 the do_not line is printed" "$out" "DO-NOT Do not touch scripts/x"
contains "8: the second do_not line is printed" "$out" "DO-NOT Do not turn stacked_series on"
contains "8: the scope is printed" "$out" "Edit only scripts/y.sh"
contains "8: the commit text is printed" "$out" "COMMIT-TEXT feat(y): [HIMMEL-9] y does the thing"
check "8: set-up by a fixture edit left the ledger a valid ledger" "$(sl read --ledger "$L3" >/dev/null 2>&1; echo $?)" 0
L4="$tmp/ledgers/s4.json"; mk "$L4" "$A" K1 || exit 1
sn start --ledger "$L4" --doc "$A" K1
check "8: an item with no fields starts rc 0" "$rc" 0
lacks "8: and prints no ITEM-SCOPE block" "$out" "ITEM-SCOPE"
lacks "8: and no DO-NOT or COMMIT-TEXT line" "$out" "DO-NOT"

# --- 8b. the one start per leg is claimed before any change ----------------------------------------------------------------
L6="$tmp/ledgers/s6.json"; mk "$L6" "$A" K1 K2 || exit 1
sl set --ledger "$L6" --key K1 state=committed wip="$MAIN" >/dev/null
for n in 1 2; do
    ( cd "$REPO" && bash "$SCRIPT" start --ledger "$L6" --doc "$A" K2 > "$tmp/race$n.out" 2>&1; echo $? > "$tmp/race$n.rc" ) &
done
wait
check "8b: two racing starts from one doc: exactly one wins" "$(cat "$tmp/race1.rc" "$tmp/race2.rc" | sort | tr '\n' ' ')" "0 2 "
check "8b: and the ledger holds one authoring K2" "$(jget "$L6" 'd["items"][1]["state"]')" authoring
L7="$tmp/ledgers/s7.json"; mk "$L7" "$A" K1 K2 || exit 1
sn start --ledger "$L7" --doc "$A" K2
check "8b: a start refused for a missing previous wip rc 2" "$rc" 2
sn start --ledger "$L7" --doc "$A" K1
check "8b: that refusal released the doc's claim: the next start works" "$rc" 0
L8="$tmp/ledgers/s8.json"; mk "$L8" "$A" K1 || exit 1
: > "$L8.starts.d"   # a claim that cannot be written
sn start --ledger "$L8" --doc "$A" K1
check "8b: a start whose claim cannot be written fails rc 1" "$rc" 1
check "8b: and changed nothing" "$(jget "$L8" 'd["items"][0]["state"]') $([ -e "$(wtp s8 K1)" ] && echo wt || echo none)" "planned none"

# a fix commit on an already committed item is recorded by commit again; without that, pass is stuck on drift
W4="$(jget "$L4" 'd["items"][0]["worktree"]')"
commit_in "$W4" x1.txt
sn commit --ledger "$L4" --doc "$A" K1
check "8b: commit on an authoring item rc 0" "$rc" 0
commit_in "$W4" x2.txt
sn pass --ledger "$L4" --doc "$A" "$B"
check "8b: a fix commit past the recorded wip blocks pass" "$rc" 2
contains "8b: as drift" "$out" "SERIES-DRIFT K1 wip"
sn commit --ledger "$L4" --doc "$A" K1
check "8b: commit on a committed item refreshes wip rc 0" "$rc" 0
check "8b: and wip is the new HEAD" "$(jget "$L4" 'd["items"][0]["wip"]')" "$(git -C "$W4" rev-parse HEAD)"
sn pass --ledger "$L4" --doc "$A" "$B"
check "8b: pass then succeeds" "$rc" 0
# pass accepts the writer doc under another spelling (a symlink) and a relative resume doc, and records the real writer and an absolute one
L11="$tmp/ledgers/s11.json"; mk "$L11" "$A" K1 || exit 1
ln -s "$A" "$tmp/handovers/doc-A-link.md"
sn pass --ledger "$L11" --doc "$tmp/handovers/doc-A-link.md" rel-resume.md
check "8b: pass by the writer under another spelling, to a relative resume doc, rc 0" "$rc" 0
check "8b: and the ledger records the resume doc as an absolute path" "$(jget "$L11" 'd["writer"]')" "$REPO/rel-resume.md"
check "8b: and the pass row names the recorded writer" "$(jget "$L11" 'd["passes"][0]["from"]')" "$A"
sl set --ledger "$L2" --key K2 state=published >/dev/null
sn commit --ledger "$L2" --doc "$A" K2
check "8b: a published item cannot commit" "$rc" 2

# --- 9. integration: real gen-briefs -> start + commit -> real next-dispatchable ----------------------------------------
IB="$tmp/ibucket"; mkdir -p "$tmp/stub-jira" "$tmp/imirror" "$tmp/isigned"
cat > "$tmp/stub-jira/index.js" <<'JSEOF'
const a = process.argv.slice(2);
if (a[0] === 'live-test') { process.stdout.write(require('fs').readFileSync(process.env.LT_NONE, 'utf8')); process.exit(0); }
const keys = a.slice(a.indexOf(a[1] === 'core-check' ? '--key' : '--mirror') + (a[1] === 'core-check' ? 1 : 2));
if (a[1] === 'core-check') { for (const k of keys) console.log('NOT-CORE ' + k); }
else { for (const k of keys) console.log('SPEC ok ' + k + ' x'); }
JSEOF
cat > "$tmp/wt-stub.sh" <<'WTEOF'
#!/usr/bin/env bash
w="$PWD/.claude/worktrees/$(printf '%s' "$1" | tr / +)"; mkdir -p "$w"
[ ! -e "$PWD/.git" ] || printf 'gitdir: %s\n' "$PWD/.git" > "$w/.git"
WTEOF
chmod +x "$tmp/wt-stub.sh"
SRP="HIMMEL-9000 (the earlier fix). Source: \`git log -3 -- scripts/sa\`."
cat > "$tmp/iworkers.json" <<IWEOF
[
 {"label":"N931","keys":["HIMMEL-9301"],"slug":"sr-a","branch":"feat/himmel-9301-sr-a","title":"series writer","desc":"d","why":"w","prior":"$SRP","writes":"scripts/sa/a.sh","scope":"\`scripts/sa/a.sh\` completes-ticket: no","scope_short":"a.sh","commit":"feat(sa): [HIMMEL-9301] a","series":["N932"],"series_grant":{"family":"scripts/sa/","decision":388}},
 {"label":"N932","keys":["HIMMEL-9302"],"slug":"sr-b","branch":"feat/himmel-9302-sr-b","title":"series item b","desc":"d","why":"w","prior":"$SRP","writes":"scripts/sa/b.sh","scope":"\`scripts/sa/b.sh\` completes-ticket: no","scope_short":"b.sh","commit":"feat(sa): [HIMMEL-9302] b"}
]
IWEOF
gb_out="$( HIMMEL_FLAG_STACKED_SERIES=1 GEN_BRIEFS_WORKTREE_CMD="$tmp/wt-stub.sh" WT_LOG="$tmp/wt.log" GEN_BRIEFS_MIRROR="$tmp/imirror" \
    TICKET_STATUS_STATE_DIR="$tmp/state-empty" GEN_BRIEFS_NO_WT_CHECK=1 GEN_BRIEFS_JIRA_CLI="$tmp/stub-jira/index.js" CG_STUB_SIGNED="$tmp/isigned" \
    LT_NONE="$HERE/../../jira/src/fixtures/live-test-none.json" python3 "$HERE/gen-briefs.py" "$tmp/iworkers.json" --base 4ccb59dd6de2eba962c75f136096cd7b721ae312 \
    --chief HIMMEL-nextleg-2026-10-08BZ-roadmap-chief --bucket "$IB" --date 2026-10-08 --repo "$REPO" --handover-root "$tmp/handovers" \
    --work-dir "$tmp/iwork" --deadline 1791475000 2>&1 )"; gb_rc=$?
[ "$gb_rc" = 0 ] || printf '%s\n' "$gb_out"
check "9: real gen-briefs writes the series brief and ledger (rc 0)" "$gb_rc" 0
IL="$IB/series/HIMMEL-9301-N931.json"; ID="$IB/HIMMEL-9301-N931-sr-a-2026-10-08.md"
check "9: the ledger names the brief as its writer" "$(jget "$IL" 'd["writer"]')" "$ID"
sn start --ledger "$IL" --doc "$ID" HIMMEL-9301
check "9: start on the gen-briefs ledger rc 0" "$rc" 0
commit_in "$(jget "$IL" 'd["items"][0]["worktree"]')" a.txt
sn commit --ledger "$IL" --doc "$ID" HIMMEL-9301
check "9: commit on the gen-briefs ledger rc 0" "$rc" 0
check "9: the item is committed in the ledger" "$(jget "$IL" 'd["items"][0]["state"]')" committed
mkdir -p "$tmp/inc/HIMMEL"
printf 'v1.0.1\tfalse\t\n' > "$tmp/inc/HIMMEL.versions.tsv"
printf -- '---\nkey: "HIMMEL-9390"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "x"\npriority: "High"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# HIMMEL-9390: wants a series file\n\n## Description\n\nEdit scripts/sa/a.sh please.\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n' > "$tmp/inc/HIMMEL/HIMMEL-9390.md"
printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/nd-gh"; chmod +x "$tmp/nd-gh"
printf '{"schema":1,"legs":[]}\n' > "$IB/fleet.json"   # the predecessor has WRAPPED: only the ledger holds the file
nd="$( HIMMEL_FLAG_STACKED_SERIES=1 NEXT_DISPATCH_JIRA_CLI="$tmp/stub-jira/index.js" NEXT_DISPATCH_MIRROR="$tmp/inc/HIMMEL" NEXT_DISPATCH_GH_CMD="$tmp/nd-gh" \
    bash "$HERE/next-dispatchable.sh" --workers-from "$IB/fleet.json" --no-classify --why 2>/dev/null )"; nd_rc=$?
check "9: next-dispatchable rc 0" "$nd_rc" 0
contains "9: a started + committed item's file is an overlap, not a drop (listed)" "$nd" "LOCAL?	HIMMEL-9390"
contains "9: the overlap names the series that wrote the file" "$nd" "# overlap HIMMEL-9390 scripts/sa/a.sh with series HIMMEL-9301-N931"

# --- 10. series.md --------------------------------------------------------------------------------------------------------
SM="$DOCS/series.md"
check "10: series.md exists" "$([ -f "$SM" ] && echo yes || echo no)" yes
sm="$(cat "$SM" 2>/dev/null)"
handoff="$(awk '/^## Hand-off at READY/ { on = 1; next } /^## / { on = 0 } on' "$SM" 2>/dev/null)"
pos() { local m; m="$(grep -n -m1 -F -- "$1" <<< "$handoff")"; printf '%s\n' "${m%%:*}"; }
p_resume="$(pos 'RESUME doc')"; p_commit="$(pos 'series-next.sh commit')"; p_pass="$(pos 'series-next.sh pass')"; p_wrap="$(pos 'WRAPPED')"
check "10: the hand-off order is RESUME doc, commit, pass, WRAPPED" "$([ -n "$p_resume" ] && [ -n "$p_commit" ] && [ -n "$p_pass" ] && [ -n "$p_wrap" ] && [ "$p_resume" -lt "$p_commit" ] && [ "$p_commit" -lt "$p_pass" ] && [ "$p_pass" -lt "$p_wrap" ] && echo ordered || echo "no:$p_resume,$p_commit,$p_pass,$p_wrap")" ordered
# shellcheck disable=SC2016  # the backticks are literal page text
contains "10: the 8583 sentence" "$sm" 'series-next.sh start` prints the item'"'"'s `scope`, `do_not` and `commit_text` from the ledger item'
contains "10: status after any compaction" "$sm" "series-next.sh status"
contains "10: one item per leg" "$sm" "one item per leg"
contains "10: no compact mode" "$sm" "No compact mode"
contains "10: never edit the ledger JSON" "$sm" "never edit the ledger JSON"
for v in "status --ledger" "start --ledger" "commit --ledger" "pass --ledger" "abandon --ledger"; do
    contains "10: series.md documents series-next.sh $v" "$sm" "series-next.sh $v"
done
check "10: series-next.sh reads no flag" "$(grep -c -E 'himmel_flag|flags\.sh|flags\.tsv' "$SCRIPT" 2>/dev/null || true)" 0

# --- 10b. every fenced command in series.md is a plain allow-listed command with an allow row -------------------
# A series leg runs these commands unattended; a command that no allow row names stops at a prompt nobody reads. The grammar is an
# ALLOWLIST, `bash <repo-relative .sh path> <word>...` with a word of [A-Za-z0-9._/,:=@+-]+ or one <placeholder>, so every
# shape it does not list is refused (the accepted shapes are finite). Fenced blocks tagged `text` hold output, not commands.
SETTINGS="$HERE/../../../.claude/settings.json"
cat > "$tmp/seriesmd-check.py" <<'PYEOF'
import json, re, sys
md, settings = sys.argv[1], sys.argv[2]
allow = set(json.load(open(settings))["permissions"]["allow"])
WORD = r"(?:[A-Za-z0-9._/,:=@+-]+|<[A-Za-z][A-Za-z ]*>)"
CMD = re.compile(r"bash (scripts/[A-Za-z0-9._/-]+\.sh)((?: " + WORD + r")*)")
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")
bad = n = 0
fence = None  # (fence char, length, is a command block)
for no, line in enumerate(open(md).read().split("\n"), 1):
    if fence is None:
        m = FENCE.match(line)
        if m:
            fence = (m.group(1)[0], len(m.group(1)), m.group(2).strip() != "text")
        continue
    if re.fullmatch(" {0,3}" + re.escape(fence[0]) + "{" + str(fence[1]) + r",}\s*", line):
        fence = None
        continue
    if not fence[2] or not line.strip():
        continue
    n += 1
    m = CMD.fullmatch(line)
    if not m or any(c in ("", ".", "..") for c in m.group(1).split("/")):
        print("GRAMMAR line %d: %s" % (no, line))
        bad += 1
    elif "Bash(bash %s:*)" % m.group(1) not in allow:
        print("NO-ALLOW-ROW %s (line %d)" % (m.group(1), no))
        bad += 1
if n == 0:
    print("NO-COMMANDS: no fenced command found in " + md)
    bad += 1
if bad == 0:
    print("OK %d commands" % n)
sys.exit(1 if bad else 0)
PYEOF
smc() { rc=0; out="$(python3 -I "$tmp/seriesmd-check.py" "$1" "${2:-$SETTINGS}" 2>&1)" || rc=$?; }   # <series.md> [settings]
smc "$SM"
check "10b: every fenced command in series.md matches the grammar and has an allow row (rc 0)" "$rc" 0
contains "10b: the check counted the commands" "$out" "OK 5 commands"
GOODLINE='bash scripts/handover/chief-kit/series-next.sh status --ledger <p>'
# shellcheck disable=SC2016  # the backticks are literal fence text
smfix() { { cat "$SM"; printf '\n```bash\n%s\n```\n' "$1"; } > "$tmp/series-fixture.md"; }   # the real page plus one more fenced command
smfix "$GOODLINE"; smc "$tmp/series-fixture.md"
check "10b: control: a clean extra command passes" "$rc" 0
# shellcheck disable=SC2016  # the dollar signs and backticks are literal shell text under test
for shape in \
    ';@@bash scripts/handover/chief-kit/series-next.sh status --ledger <p> ; touch x' \
    '&&@@bash scripts/handover/chief-kit/series-next.sh status --ledger <p> && touch x' \
    '|@@bash scripts/handover/chief-kit/series-next.sh status --ledger <p> | cat' \
    '&@@bash scripts/handover/chief-kit/series-next.sh status --ledger <p> &' \
    '$(@@bash scripts/handover/chief-kit/series-next.sh status --ledger $(whoami)' \
    'backtick@@bash scripts/handover/chief-kit/series-next.sh status --ledger `whoami`' \
    '<(@@bash scripts/handover/chief-kit/series-next.sh status --ledger <(echo x)' \
    'redirect@@bash scripts/handover/chief-kit/series-next.sh status --ledger <p> > out.txt' \
    'heredoc@@bash scripts/handover/chief-kit/series-next.sh status --ledger <p> <<EOF' \
    'VAR=value@@FOO=1 bash scripts/handover/chief-kit/series-next.sh status --ledger <p>' \
    "trailing backslash@@bash scripts/handover/chief-kit/series-next.sh status --ledger <p> \\" \
    'a dot-dot path@@bash scripts/../scripts/handover/chief-kit/series-next.sh status --ledger <p>' \
    'a quoted word@@bash scripts/handover/chief-kit/series-next.sh status --ledger "<p>"'; do
    smfix "${shape#*@@}"; smc "$tmp/series-fixture.md"
    check "10b: refusal: ${shape%%@@*}: rc 1" "$rc" 1
    contains "10b: refusal: ${shape%%@@*}: names the line as outside the grammar" "$out" "GRAMMAR"
done
smfix 'bash scripts/handover/chief-kit/not-a-series-script.sh status'; smc "$tmp/series-fixture.md"
check "10b: a grammar-clean command with no allow row is refused rc 1" "$rc" 1
contains "10b: and the refusal names the path" "$out" "NO-ALLOW-ROW scripts/handover/chief-kit/not-a-series-script.sh"
grep -v -F 'chief-kit/series-' "$SETTINGS" > "$tmp/settings-norows.json"
smc "$SM" "$tmp/settings-norows.json"
check "10b: series.md against a permission file without the series rows is refused rc 1" "$rc" 1
contains "10b: naming series-next.sh" "$out" "NO-ALLOW-ROW scripts/handover/chief-kit/series-next.sh"
printf '# no commands\n' > "$tmp/series-empty.md"; smc "$tmp/series-empty.md"
check "10b: a page with no fenced command is refused rc 1 (never a vacuous pass)" "$rc" 1
for p in series-next series-publish; do
    contains "10b: the permission file carries the $p.sh row" "$(cat "$SETTINGS")" "\"Bash(bash scripts/handover/chief-kit/$p.sh:*)\""
done

READTOK=ghp_READTOKEN0123456789
mkdir -p "$tmp/ttroot" "$tmp/emptyroot" "$tmp/tt" "$tmp/himmelcfg"
printf 'himmel_github_token_vm2=%s\n' "$READTOK" > "$tmp/ttroot/.env"
: > "$tmp/emptyroot/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$tmp/tt/gh"
TTLOG="$tmp/tt.log"
logn() { grep -c -E -- "$1" "$TTLOG"; }
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
L3TT="$tmp/ledgers/s3tt.json"; mk "$L3TT" "$A" K1 || exit 1
sl set --ledger "$L3TT" --key K1 state=published publish_branch=series/s3tt/K1-pub published_head="$PUBHEAD" wip="$MAIN" cut_from="$MAIN" >/dev/null
printf 'series/s3tt/K1-pub\t4243\tMERGED\t%s\n' "$PUBHEAD" > "$GH_PRS"
tt_status() {
    : > "$TTLOG"
    out="$( cd "$REPO" && env -u GH_CMD GH_READ_ENV_ROOT="$1" PATH="$tmp/tt:$PATH" GH_STUB_DELEGATE="$tmp/bin/gh" \
        GH_STUB_READ_TOKEN="$READTOK" GHLOG="$TTLOG" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$tmp/himmelcfg" \
        bash "$SCRIPT" status --ledger "$L3TT" 2>&1 )"; rc=$?
}
GH_STUB_MAINFAIL=rate tt_status "$tmp/ttroot"
check "11: main spent: status rc 0" "$rc" 0
contains "11: main spent: the head-branch PR list resolves" "$out" "ITEM K1 state=published wip=${MAIN:0:12} ahead=0 pr=#4243 MERGED"
check "11: main spent: the PR list logs tok=read" "$(logn '^tok=read argv=pr list --head series/s3tt/K1-pub ')" 1
check "11: main spent: no read logs tok=main" "$(logn '^tok=main ')" 0
tt_status "$tmp/emptyroot"
contains "11: control, no read token: the PR list resolves" "$out" "pr=#4243 MERGED"
check "11: control: the PR list logs tok=main" "$(logn '^tok=main argv=pr list --head series/s3tt/K1-pub ')" 1
check "11: control: no call logs tok=read" "$(logn '^tok=read ')" 0
: > "$TTLOG"
out="$( cd "$REPO" && GH_CMD="$tmp/bin/gh" GH_READ_ENV_ROOT="$tmp/ttroot" PATH="$tmp/tt:$PATH" GH_STUB_DELEGATE="$tmp/bin/gh" \
    GH_STUB_READ_TOKEN="$READTOK" GHLOG="$TTLOG" GH_STUB_MAINFAIL=rate HIMMEL_SECRETS_KEYRING=off bash "$SCRIPT" status --ledger "$L3TT" 2>&1 )"
contains "11: a set GH_CMD seam still wins (the shim answers, no stub log)" "$out" "pr=#4243 MERGED"
check "11: a set GH_CMD seam never reaches the two-token stub" "$(wc -l < "$TTLOG" | tr -d ' ')" 0
: > "$GH_PRS"

echo '.claude/settings.local.json' >> "$REPO/.git/info/exclude"
mkdir -p "$REPO/.claude"
jq -n '{enabledPlugins:{"p@x":true},hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:"node \"/a/scripts/hooks/guardrail-skip-in-himmel.js\" \"/a/scripts/hooks/block-read-secrets.sh\""}]}]}}' > "$REPO/.claude/settings.local.json"
L9="$tmp/ledgers/s9seed.json"; mk "$L9" "$A" K1 || { echo "FAIL: seed fixture ledger"; exit 1; }
sn start --ledger "$L9" --doc "$A" K1
check "seed: start rc 0" "$rc" 0
check "seed: the item worktree carries the trio and enabledPlugins" \
    "$(jq -r '"\(.hooks.PreToolUse[0].hooks[0].command | test("block-read-secrets")) \(.enabledPlugins["p@x"])"' "$(wtp s9seed K1)/.claude/settings.local.json" 2>&1)" "true true"
rm -f "$REPO/.claude/settings.local.json"

[ "$fails" -eq 0 ] && echo "ALL OK" || { echo "$fails FAILED"; exit 1; }
