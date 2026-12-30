#!/usr/bin/env bash
# Promise: tmp-reap.sh keeps a ticket's scratch folder while a branch, worktree or open PR has its number, or that cannot be read,
# gives the entries of the temp folder T3 sessions share a day before they go, and warns when the pile it leaves grows.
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
    "ls-remote "*) f=remote; [ ! -e "$FAKE/late" ] || cat "$FAKE/late" >> "$FAKE/refs" ;;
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
    rm -f "$T"/*.fail "$T/late"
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

echo "== 3. the temp folder that T3 sessions share =="
P=session.t3-p; Q=session.t3-q
shared() {
    fresh
    mk $P/old $P/day $P/inner $P/open $P/cwd $P/argv $P/env $P/below $P/tree $P/$K-9201 $P/$K-9209 $Q/named session.plain/child
    aged 4320 "$DK"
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
    absent "$w: an old entry nothing uses goes (control)" "$DK/$P/old"
    absent "$w: a ticket folder with no branch, worktree or PR goes (control)" "$DK/$P/$K-9209"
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

echo
[ "$fails" -eq 0 ] && { echo "ALL PASS"; exit 0; } || { echo "$fails FAILURE(S)"; exit 1; }
