#!/usr/bin/env bash
# Promise: tmp-reap.sh keeps a ticket's scratch folder while a branch, worktree or open PR has its number, or that cannot be read,
# removes nothing inside the temp folders T3 sessions share, warns when the pile it leaves grows,
# and removes old test folders and dead codex shims from the himmel temp root.
# shellcheck disable=SC2015
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/tmp-reap.sh"
T="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/tmp-reap-shared.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
REAL="$(cd "$T" && pwd -P)" || exit 1
T="$REAL"
DK="$T/disk"; BIN="$T/bin"
mkdir -p "$BIN" "$T/home" "$T/repo" "$T/sessions"
export HOME="$T/home" HIMMEL_TMP_ROOT="$DK" TMP_REAP_PLATFORM=darwin TMP_REAP_REPO="$T/repo" FAKE="$T"
export TMP_REAP_TMP_ROOT="$T/tmp" TMP_REAP_ARCHIVE_ROOT="$T/archive" TMP_REAP_SESSIONS_DIR="$T/sessions"
export TMP_REAP_STATUS_FILE="$T/state/last.json" TMP_REAP_T3_BIN="$T/none" TMP_REAP_HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config"
export TMP_REAP_CRONTAB="$T/none" TMP_REAP_ATQ="$T/none" TMP_REAP_AT="$T/none" TMP_REAP_SCOPE_REAPER="$T/noop.sh"
: > "$T/noop.sh"
export TMP_REAP_GO_FILE="$T/tmp-reap.go" TMP_REAP_MACHINE_ID=test-machine
bash "$SCRIPT" --allow </dev/null > /dev/null 2>&1 && { echo "FAIL: --allow without a terminal allowed the clean-up" >&2; exit 1; }
echo test-machine > "$TMP_REAP_GO_FILE"
echo 10 > "${TMP_REAP_GO_FILE%.go}.passes"

fails=0
check()  { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
exists() { { [ -e "$2" ] || [ -L "$2" ]; } && echo "ok - $1" || { echo "FAIL - $1: $2 missing"; fails=$((fails+1)); }; }
absent() { [ ! -e "$2" ] && [ ! -L "$2" ] && echo "ok - $1" || { echo "FAIL - $1: $2 still exists"; fails=$((fails+1)); }; }
row()    { case "$2" in *"$3 temp-root $DK/$4 ("*) echo "ok - $1" ;; *) echo "FAIL - $1: no [$3 temp-root $4]"; fails=$((fails+1)) ;; esac; }

cat > "$BIN/ps" <<'STUB'
#!/bin/sh
cat "$FAKE/ps.txt"
STUB
cat > "$BIN/lsof" <<'STUB'
#!/bin/sh
cat "$FAKE/lsof.txt"
STUB
cat > "$BIN/git" <<'STUB'
#!/bin/sh
[ "$1 $2" = "-C $FAKE/repo" ] || exit 64
[ -z "${GIT_DIR:-}${GIT_WORK_TREE:-}${GIT_COMMON_DIR:-}" ] || { echo "worktree /elsewhere"; exit 0; }
case "$3 $4" in
    "remote get-url") f=origin ;;
    "worktree list") f=worktrees ;;
    "for-each-ref "*) f=refs ;;
    "ls-remote "*) f=remote; [ ! -e "$FAKE/late" ] || cat "$FAKE/late" >> "$FAKE/refs"
        [ ! -e "$FAKE/arrive" ] || echo y > "$(cat "$FAKE/arrive")" ;;
    *) exit 64 ;;
esac
[ ! -e "$FAKE/$f.fail" ] || exit 1
cat "$FAKE/$f"
STUB
cat > "$BIN/gh" <<'STUB'
#!/bin/sh
[ "$1 $2" = "pr list" ] || exit 64
[ -z "${GH_REPO:-}${GH_HOST:-}" ] || { echo '[]'; exit 0; }
f=prs
if [ "$3" = -R ]; then [ "$4" = "$(cat "$FAKE/origin")" ] || exit 64; f=prs-origin; fi
[ ! -e "$FAKE/$f.fail" ] || exit 1
cat "$FAKE/$f"
STUB
cat > "$BIN/rm" <<'STUB'
#!/bin/sh
case "$*" in *run.stuck*) exit 1 ;; esac
exec /bin/rm "$@"
STUB
chmod +x "$BIN/ps" "$BIN/lsof" "$BIN/git" "$BIN/gh" "$BIN/rm"
reap() { PATH="$BIN:$PATH" bash "$SCRIPT" "$@" 2>&1; }

ago() { date -v-"$1"M +%Y%m%d%H%M 2>/dev/null || date -d "$1 minutes ago" +%Y%m%d%H%M; }
aged() { local min="$1"; shift; find "$@" -exec touch -h -t "$(ago "$min")" {} +; }
fresh() {
    rm -rf "$DK" "$T/tmp" "$T/state"; mkdir -p "$DK" "$T/tmp"
    rm -f "$T"/*.fail "$T/late" "$T/arrive"
    echo "sleep 120 HOME=/x" > "$T/ps.txt"
    printf 'p1\nn/usr/lib/x\n' > "$T/lsof.txt"
    printf 'worktree /example/repo\nbranch refs/heads/main\n' > "$T/worktrees"
    echo refs/heads/main > "$T/refs"
    printf '0000\trefs/heads/main\n' > "$T/remote"
    echo '[]' > "$T/prs"; echo '[]' > "$T/prs-origin"
    echo https://forge.example/a/b.git > "$T/origin"
}
mk() { local d; for d in "$@"; do mkdir -p "$DK/$d"; echo x > "$DK/$d/f"; done; }

echo "== 1. a ticket's folder stays while its number is in use =="
K=HIMMEL; k=himmel
fresh
mk $K-9101-kit $K-9102 $K-9103 $K-9104 $K-9105 $K-9106-and-$K-9101 $K-91 $K-1019 $K-9109 $K-notes chief-route.old t5-1
echo work > "$DK/$K-9101-kit/work.bundle"; echo body > "$DK/$K-9101-body.md"
aged 180 "$DK"
mk $K-2
echo refs/heads/fix/$k-9101-topic >> "$T/refs"
printf '0000\trefs/heads/feat/%s-9102\n' "$K" >> "$T/remote"
printf 'worktree /example/trees/%s-9103/wt\ndetached\n' "$K" >> "$T/worktrees"
printf '[{"title":"fix(x): [%s-9104] text","headRefName":"a"},{"title":"b","headRefName":"fix/%s-9105-x"}]\n' "$K" "$k" > "$T/prs"
out="$(reap)"
row "1. a three-hour-old folder with a bundle is kept while its branch exists" "$out" KEEP "$K-9101-kit"
row "1. a folder with no branch, worktree or PR is listed (control)" "$out" REAP "$K-9109"
row "1. a folder changed just now is kept (control)" "$out" KEEP "$K-2"
check "1. a folder with an unknown name is not listed" "$(printf '%s\n' "$out" | grep -c t5-1)" 0
for v in GH_REPO=other/repo GH_HOST=other.example GIT_DIR=/elsewhere GIT_WORK_TREE=/elsewhere GIT_COMMON_DIR=/elsewhere; do
    out="$(export "${v?}"; reap)"
    row "1. ${v%%=*} in the environment does not change whose PRs count" "$out" KEEP "$K-9104"
    row "1. ... nor whose branches count" "$out" KEEP "$K-9101-kit"
    row "1. ... and an unheld folder is still listed (control)" "$out" REAP "$K-9109"
done
out="$(reap --apply)"; check "1. apply rc 0" "$?" 0
exists "1. a local branch keeps the folder and its bundle" "$DK/$K-9101-kit/work.bundle"
exists "1. ... and a loose file with the number" "$DK/$K-9101-body.md"
exists "1. a branch only on the remote keeps the folder" "$DK/$K-9102"
exists "1. a registered worktree elsewhere keeps the folder" "$DK/$K-9103"
exists "1. an open PR's title keeps the folder" "$DK/$K-9104"
exists "1. an open PR's branch keeps the folder" "$DK/$K-9105"
exists "1. a second ticket in the name keeps the folder" "$DK/$K-9106-and-$K-9101"
exists "1. a name without a number is kept" "$DK/$K-notes"
exists "1. a folder changed just now stays (control)" "$DK/$K-2"
exists "1. a folder with an unknown name stays (control)" "$DK/t5-1"
absent "1. a longer number with the same start does not hold a folder" "$DK/$K-91"
absent "1. a number that only shares digits does not hold a folder" "$DK/$K-1019"
absent "1. a folder with no branch, worktree or PR goes (control)" "$DK/$K-9109"
absent "1. an ordinary leftover of the same age goes (control)" "$DK/chief-route.old"
fresh; mk $K-9109 $K-9110; aged 180 "$DK"
echo refs/heads/fix/$k-9110-late > "$T/late"
reap --apply > /dev/null; check "1. a branch made during the run: apply rc 0" "$?" 0
exists "1. a branch made while the remote is asked keeps the folder" "$DK/$K-9110"
absent "1. ... and one without a branch goes (control)" "$DK/$K-9109"
fresh; mk $K-9109 $K-9111 $K-9112; aged 180 "$DK"
printf '[{"title":"[%s-9111] a","headRefName":"a"}]\n' "$K" > "$T/prs"
printf '[{"title":"[%s-9112] b","headRefName":"b"}]\n' "$K" > "$T/prs-origin"
out="$(reap)"
row "1. an open PR in the repository gh takes by itself keeps the folder" "$out" KEEP "$K-9111"
row "1. an open PR in origin's repository keeps the folder too" "$out" KEEP "$K-9112"
row "1. ... and one with a PR in neither is listed (control)" "$out" REAP "$K-9109"

echo "== 2. an answer that cannot be read keeps the folder =="
unread() {
    out="$(reap)"
    row "2. $1: the ticket folder is kept" "$out" KEEP "$K-9109"
    row "2. $1: an ordinary leftover is still listed (control)" "$out" REAP chief-route.old
}
for f in refs remote origin prs prs-origin; do
    fresh; mk $K-9109 chief-route.old; aged 180 "$DK"
    : > "$T/$f.fail"; unread "$f fails"
    rm -f "$T/$f.fail"; : > "$T/$f"; unread "$f is empty"
done
fresh; mk $K-9109 chief-route.old; aged 180 "$DK"
echo '{"message":"no"}' > "$T/prs"; unread "prs is no list"
echo '[{"title":"x"}]' > "$T/prs"; unread "a PR has no branch name"
jq -cn '[range(1000) | {title: "x", headRefName: "y"}]' > "$T/prs"
check "2. the cut-off list has 1000 rows" "$(jq length "$T/prs")" 1000
unread "the PR list is cut off"

fresh; mk $K-9209; aged 4320 "$DK"; echo "$DK/$K-9209/new" > "$T/arrive"
reap --apply > /dev/null; check "2. a file arriving while the remote answers: apply rc 0" "$?" 0
exists "2. a file that arrives while the remote answers keeps the folder" "$DK/$K-9209/new"

echo "== 3. nothing inside a temp folder that T3 sessions share is removed =="
P=session.t3-p; Q=session.t3-q
shared() {
    fresh
    mk $P/old $P/twoday $P/day $P/inner $P/open $P/cwd $P/argv $P/env $P/below $P/tree $P/$K-9201 $P/$K-9209 $Q/named session.plain/child session.other/old chief-route.old
    aged 4320 "$DK"
    aged 2880 "$DK/$P/twoday"
    aged 1380 "$DK/$P/day"; aged 1380 "$DK/$P/inner/f"
    {
        echo "tool TMPDIR=$1/$P/env"
        echo "tool TMPDIR=$1/$P/below/deep"
        echo "claude --x TMPDIR=$1/$Q HOME=/x"
        echo "tool TMPDIR=$1/session.plain"
        echo "bash run $1/$P/argv/x"
    } > "$T/ps.txt"
    printf 'p1\nn%s\nn%s/open/f\nn%s/cwd\n' "$DK/$P" "$DK/$P" "$DK/$P" > "$T/lsof.txt"
    printf 'worktree %s/tree/wt\n' "$DK/$P" >> "$T/worktrees"
    echo "refs/heads/fix/$k-9201-x" >> "$T/refs"
}
ln -s "$DK" "$T/link"
for root in "$DK" "$T/link"; do
    w="3. ${root##*/}"
    shared "$root"
    HIMMEL_TMP_ROOT="$root" reap --apply > /dev/null; check "$w: apply rc 0" "$?" 0
    exists "$w: an entry untouched for two days in a shared folder stays" "$DK/$P/twoday/f"
    exists "$w: an older entry there stays" "$DK/$P/old/f"
    exists "$w: a ticket folder there with no branch, worktree or PR stays" "$DK/$P/$K-9209/f"
    absent "$w: an old leftover outside the shared folders goes (control)" "$DK/chief-route.old"
    absent "$w: an old entry of a session folder of another kind goes (control)" "$DK/session.other/old"
    exists "$w: the shared folder itself stays" "$DK/$P"
    exists "$w: an entry changed within a day stays" "$DK/$P/day"
    exists "$w: an old entry with a file changed within a day stays" "$DK/$P/inner"
    exists "$w: an entry with an open file stays" "$DK/$P/open"
    exists "$w: an entry that is a working folder stays" "$DK/$P/cwd"
    exists "$w: an entry in a command line stays" "$DK/$P/argv"
    exists "$w: an entry named as TMPDIR stays" "$DK/$P/env"
    exists "$w: an entry above a TMPDIR stays" "$DK/$P/below"
    exists "$w: an entry with a registered worktree stays" "$DK/$P/tree"
    exists "$w: a ticket folder with a branch stays" "$DK/$P/$K-9201"
    exists "$w: a shared folder named as TMPDIR keeps its entries (control)" "$DK/$Q/named"
    exists "$w: a session folder of another kind named as TMPDIR keeps its entries (control)" "$DK/session.plain/child"
done
shared "$DK"; : > "$T/worktrees.fail"
reap --apply > /dev/null; check "3. an unreadable worktree list: apply rc 0" "$?" 0
exists "3. an unreadable worktree list keeps the entries" "$DK/$P/old"

fresh; mk session.t3-p/chief-route.old; aged 4320 "$DK"
HIMMEL_TMP_ROOT="$DK/$P" reap --apply > /dev/null; check "3. a temp root inside a shared folder: apply rc 0" "$?" 0
exists "3. a temp root inside a shared folder removes nothing there" "$DK/$P/chief-route.old/f"

echo "== 4. a growing pile raises the alert =="
pile() { out="$(TMP_REAP_PILE_MAX=3 reap --apply "$@")"; }
alert() {
    check "$1: status field" "$(jq -r .pile_alert "$TMP_REAP_STATUS_FILE")" "$2"
    check "$1: WARN lines" "$(printf '%s\n' "$out" | grep -c '^WARN tmp-reap: .* entries left')" "$3"
}
fresh; mk run.1 run.2 run.3
pile; alert "4. at the limit" false 0
mk run.4
pile; alert "4. above the limit and more than before" true 1
check "4. the status names how many are left" "$(jq -r .left "$TMP_REAP_STATUS_FILE")" 4
pile; alert "4. above the limit, not more than before" false 0
mk run.5; aged 180 "$DK/run.5"
pile --max-reap 0; alert "4. entries past the cap count as left" true 1
rm -rf "$T/state"
pile; alert "4. with no run before" false 0
fresh; mk run.1 run.2 run.3
pile; alert "4. at the limit again" false 0
mk run.stuck; aged 180 "$DK/run.stuck"
pile; alert "4. an entry that cannot be removed counts as left" true 1
fresh; mk run.1
out="$(TMP_REAP_PILE_MAX=5k reap --apply)"; check "4. a limit that is no number: apply rc 0" "$?" 0
check "4. ... no shell error" "$(printf '%s\n' "$out" | grep -cE 'tmp-reap\.sh: line [0-9]+:')" 0
check "4. ... and the status is written" "$(jq -r .left "$TMP_REAP_STATUS_FILE")" 1

echo "== 5. old test folders right in the himmel temp root =="
fresh
mk prim.aB3xY9 release-engine-Q1w2E3 quiet-run-Zz9a8b prim.dA1y23 himmel-fixture.tReE12 cgroup-host-oPeN12 warden-eN1v23 tmp.aB3xY9
mk warden-review prim.backup quiet-run-20261225 release-engine-README release-engine-PR1234 prim.Old_v2 warden-Phase2Notes session.plain/prim.aB3xY9 warden-Test42 release-engine-myTest prim.sG1d23
echo x > "$DK/quiet-run-hardening-ticket.md"; echo x > "$DK/gh-read.aB3xY9"
chmod 700 "$DK"/*/
chmod 2700 "$DK/prim.sG1d23"
mk warden-Phase2 release-engine-Docker; chmod 755 "$DK/warden-Phase2" "$DK/release-engine-Docker"
mkdir -p "$T/elsewhere"; echo x > "$T/elsewhere/f"; ln -s "$T/elsewhere" "$DK/prim.lInK12"; ln -s "$T/elsewhere" "$DK/prim.aB3xY9/out"
aged 4320 "$DK" "$T/elsewhere"
aged 1380 "$DK/prim.dA1y23"
printf 'worktree %s/himmel-fixture.tReE12/wt\n' "$DK" >> "$T/worktrees"
printf 'p1\nn%s/cgroup-host-oPeN12/f\n' "$DK" > "$T/lsof.txt"
printf 'tool TMPDIR=%s/warden-eN1v23\nclaude TMPDIR=%s/session.plain\n' "$DK" "$DK" > "$T/ps.txt"
reap --apply > /dev/null; check "5. apply rc 0" "$?" 0
for n in prim.aB3xY9 release-engine-Q1w2E3 quiet-run-Zz9a8b prim.sG1d23; do absent "5. an old test folder goes: $n" "$DK/$n"; done
exists "5. what a link in a removed folder leads to stays" "$T/elsewhere/f"
exists "5. a test folder changed within a day stays" "$DK/prim.dA1y23"
exists "5. a test folder with a registered worktree stays" "$DK/himmel-fixture.tReE12"
exists "5. a test folder with an open file stays" "$DK/cgroup-host-oPeN12"
exists "5. a test folder named as TMPDIR stays" "$DK/warden-eN1v23"
exists "5. a link with a test folder's name stays" "$DK/prim.lInK12"
for n in warden-review prim.backup quiet-run-20261225 release-engine-README release-engine-PR1234 prim.Old_v2 warden-Phase2Notes quiet-run-hardening-ticket.md gh-read.aB3xY9 warden-Phase2 release-engine-Docker warden-Test42 release-engine-myTest; do
    exists "5. a file, or a name somebody wrote by hand, stays: $n" "$DK/$n"
done
exists "5. a folder with another name stays (control)" "$DK/tmp.aB3xY9"
exists "5. an old entry of a shared folder stays while a session has the folder as TMPDIR" "$DK/session.plain/prim.aB3xY9"

fresh
mk prim.oT1h23 prim.rE1l23 prim.dE1p23 prim.dP1r23 prim.gO1n23 prim.oW1n23 prim.sY1m23
echo "gitdir: $T/other/.git/worktrees/w" > "$T/gitfile"; ln -s "$T/gitfile" "$DK/prim.sY1m23/.git"
G="$T/other/.git/worktrees/w"; mkdir -p "$G"
linked() { mkdir -p "$DK/$1"; echo "gitdir: $2" > "$DK/$1/.git"; }
linked prim.oT1h23/wt "$G"
linked prim.rE1l23 ../../other/.git/worktrees/w
linked prim.dE1p23/a/b/wt "$G"
linked prim.dP1r23/a/b/c/d/e/wt "$G"
linked prim.gO1n23/wt "$T/nowhere/.git/worktrees/w"
mkdir -p "$DK/prim.oW1n23/repo/.git/worktrees/w"; linked prim.oW1n23/wt ../repo/.git/worktrees/w
chmod 700 "$DK"/*/
aged 4320 "$DK"
reap --apply > /dev/null; check "5. linked worktrees: apply rc 0" "$?" 0
exists "5. a test folder with another repository's worktree stays" "$DK/prim.oT1h23/wt/.git"
exists "5. a test folder that is such a worktree, by a relative path, stays" "$DK/prim.rE1l23/f"
exists "5. such a worktree three folders down stays" "$DK/prim.dE1p23/a/b/wt/.git"
exists "5. such a worktree six folders down stays" "$DK/prim.dP1r23/a/b/c/d/e/wt/.git"
exists "5. a test folder whose .git is a link stays" "$DK/prim.sY1m23/f"
exists "5. a worktree whose repository cannot be reached stays" "$DK/prim.gO1n23/wt/.git"
absent "5. a worktree of a repository inside the folder goes with it (control)" "$DK/prim.oW1n23"

echo "== 6. codex shims =="
fresh
for n in 111 222 333 444 555 name; do mkdir -p "$DK/codex-shim-$n"; done
: > "$T/shim.sh"
ln -s "$T/shim.sh" "$DK/codex-shim-111/codex"
for n in 222 444 555 name; do ln -s "$T/gone.sh" "$DK/codex-shim-$n/codex"; done
echo x > "$DK/codex-shim-555/other"
ln -s "$T/gone.sh" "$DK/codex-shim-666"
aged 180 "$DK"; aged 10 "$DK/codex-shim-444"
reap --apply > /dev/null; check "6. apply rc 0" "$?" 0
absent "6. a shim whose link leads nowhere goes" "$DK/codex-shim-222"
exists "6. a shim with a working link stays" "$DK/codex-shim-111/codex"
exists "6. a shim folder without a link stays" "$DK/codex-shim-333"
exists "6. a dead shim changed just now stays" "$DK/codex-shim-444"
exists "6. a dead shim with another file in it stays" "$DK/codex-shim-555/other"
exists "6. a shim folder without a number stays" "$DK/codex-shim-name"
exists "6. a link with a shim's name stays" "$DK/codex-shim-666"

say_yes() {
    PATH="$BIN:$PATH" python3 -I - "$SCRIPT" "$1" <<'PY'
import os, pty, sys
pid, fd = pty.fork()
if pid == 0:
    os.execvp("bash", ["bash", sys.argv[1], "--allow"])
os.write(fd, (sys.argv[2] + "\n").encode())
try:
    while os.read(fd, 1024):
        pass
except OSError:
    pass
status = os.waitpid(pid, 0)[1]
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
PY
}
echo "== 7. nothing is deleted before a person allows it on this computer =="
unset TMP_REAP_MACHINE_ID
export TMP_REAP_GO_FILE="$T/state-go/tmp-reap.go"
fresh
mk prim.gOa1b2
chmod 700 "$DK/prim.gOa1b2"
aged 4320 "$DK"
out="$(reap --apply)"; check "7. apply without the go: rc 0" "$?" 0
exists "7. apply without the go deletes nothing" "$DK/prim.gOa1b2"
row "7. apply without the go lists what it would remove" "$out" REAP prim.gOa1b2
check "7. it says how a person lets it start" "$(printf '%s\n' "$out" | grep -c 'a person runs: bash .*tmp-reap.sh --allow')" 1
mkdir -p "$T/state-go"
: > "$TMP_REAP_GO_FILE"
reap --apply > /dev/null; exists "7. an empty mark deletes nothing" "$DK/prim.gOa1b2"
echo another-computer > "$TMP_REAP_GO_FILE"
reap --apply > /dev/null; exists "7. another computer's mark deletes nothing" "$DK/prim.gOa1b2"
out="$(TMP_REAP_MACHINE_ID="" reap --allow)"; check "7. no computer number: allow says no" "$?" 2
TMP_REAP_MACHINE_ID="" reap --apply > /dev/null
exists "7. no computer number deletes nothing" "$DK/prim.gOa1b2"
reap --allowed; check "7. asked: not allowed" "$?" 1
reap --allow </dev/null > /dev/null; check "7. allow without a terminal says no" "$?" 2
say_yes no > /dev/null; check "7. any other answer says no" "$?" 1
reap --allowed; check "7. asked: still not allowed" "$?" 1
say_yes yes > /dev/null; check "7. allow rc 0" "$?" 0
reap --allowed; check "7. asked: allowed" "$?" 0
echo 10 > "${TMP_REAP_GO_FILE%.go}.passes"
reap --apply > /dev/null; check "7. apply with the go rc 0" "$?" 0
absent "7. with the go the old folder goes" "$DK/prim.gOa1b2"

echo "== 8. the first ten passes only move aside, at most ten entries a pass =="
export TMP_REAP_GO_FILE="$T/state-aside/tmp-reap.go"
PASSES="$T/state-aside/tmp-reap.passes"
fresh
R="$TMP_REAP_TMP_ROOT"
say_yes yes > /dev/null
for i in 01 02 03 04 05 06 07 08 09 10 11 12; do mk "prim.aQ${i}xy"; chmod 700 "$DK/prim.aQ${i}xy"; done
mkdir -p "$R/mog-run.old"; echo x > "$R/mog-run.old/f"
aged 4320 "$DK" "$R"
out="$(reap --apply)"; check "8. move-aside pass rc 0" "$?" 0
moved() { find "$DK/tmp-reap-aside-$(id -u)" "$R/tmp-reap-aside-$(id -u)" -mindepth 2 -maxdepth 2 2>/dev/null | wc -l | tr -d ' '; }
left() { find "$DK" -mindepth 1 -maxdepth 1 -name 'prim.*' | wc -l | tr -d ' '; }
check "8. ten entries are moved aside" "$(moved)" 10
check "8. each move is printed" "$(printf '%s\n' "$out" | grep -c "^MOVED .* -> .*/tmp-reap-aside-$(id -u)/")" 10
check "8. the rest stays where it was" "$(left)" 3
check "8. a moved folder keeps its file" "$(cat "$DK"/tmp-reap-aside-"$(id -u)"/*/prim.aQ01xy/f "$DK"/tmp-reap-aside-"$(id -u)"/*/prim.aQ12xy/f 2>/dev/null | head -1)" x
absent "8. the fixture folder left the temp root" "$R/mog-run.old"
check "8. ... and stands aside on the same root" "$(cat "$R"/tmp-reap-aside-"$(id -u)"/*/mog-run.old/f 2>/dev/null)" x
check "8. the pass is counted" "$(cat "$PASSES" 2>/dev/null)" 1
echo 9 > "$PASSES"
reap --apply > /dev/null
check "8. the tenth pass still moves aside" "$(moved) $(left)" "13 0"
mk prim.aQ13xy; chmod 700 "$DK/prim.aQ13xy"; aged 4320 "$DK/prim.aQ13xy"
out="$(reap --apply)"
check "8. after ten passes nothing more is moved aside" "$(moved)" 13
absent "8. ... and the old folder is deleted" "$DK/prim.aQ13xy"
say_yes yes > /dev/null
absent "8. a new allow starts the ten passes again" "$PASSES"

say_yes yes > /dev/null
fresh
reap --apply > /dev/null
absent "8. a pass with nothing to move is not counted" "$PASSES"
mk prim.aQ14xy; chmod 700 "$DK/prim.aQ14xy"; aged 4320 "$DK"
reap --apply --max-reap 0 > /dev/null
absent "8. a pass with --max-reap 0 is not counted" "$PASSES"
ln -s "$T/nowhere" "$DK/tmp-reap-aside-$(id -u)"
reap --apply > /dev/null
absent "8. a pass whose moves fail is not counted" "$PASSES"
exists "8. ... and nothing is deleted" "$DK/prim.aQ14xy/f"

echo
[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILURE(S)"; exit 1; }
