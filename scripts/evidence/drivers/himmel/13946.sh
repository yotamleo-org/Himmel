#!/usr/bin/env bash
# evidence: on btrfs a run folder and a new worktree are made as a subvolume of their own; on another filesystem, on macOS, without the btrfs program and when the create is refused they are the plain folder of before; an existing folder is never converted and more than 200 trees in one folder give one warning; a run removes its own tree only after a green run with no process left in it, copying its logs out first.
# verify: fix
# mutate: scripts/lib/own-tree.sh::btrfs subvolume create "$1"
# not-shown: a real btrfs filesystem, where the create, the unprivileged removal and the speed were measured on the station (btrfs documents subvolumes at https://btrfs.readthedocs.io/en/latest/Subvolumes.html); stat and btrfs here are stand-ins on PATH, and the macOS row is a stat that rejects -c as BSD stat does
# shellcheck disable=SC2016  # fixture bodies stay literal
set -u
unset HIMMEL_TMP_ROOT

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD/scripts"
work=$(mktemp -d "${TMPDIR:?}/ev-13946.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT
work=$(cd "$work" && pwd -P) || fail "no scratch directory"
mkdir -p "$work/bin" "$work/nobtrfs" || fail "no stand-in folders"

printf '%s\n' '#!/bin/sh' '[ "${FS:-}" = bsd ] && { echo "stat: illegal option -- c" >&2; exit 1; }' 'echo "${FS:-ext2/ext3}"' > "$work/bin/stat"
printf '%s\n' '#!/bin/sh' '[ "${BT:-}" = refuse ] && { echo "ERROR: refused" >&2; exit 1; }' 'echo "$3" >> "$BTLOG"' 'mkdir "$3"' > "$work/bin/btrfs"
printf '%s\n' '#!/bin/sh' '[ "$1" = -di ] || { command -p ls "$@"; exit; }' 'if grep -qxF "$2" "$BTLOG" 2>/dev/null; then echo "256 $2"; else echo "1 $2"; fi' > "$work/bin/ls"
chmod +x "$work/bin/stat" "$work/bin/btrfs" "$work/bin/ls" || fail "no stand-ins"
for t in bash mkdir rmdir mktemp find wc stat; do
    p=$(command -v "$t") || fail "no $t"
    [ "$t" != stat ] || p="$work/bin/stat"
    ln -s "$p" "$work/nobtrfs/$t" || fail "no PATH without btrfs"
done

mask() {
    sed -E -e "s#$work#.#g" \
        -e 's/(run|row|stmp|tmp|impacted-suites|ev-13946)\.[A-Za-z0-9]{6,12}/\1.XXXXXX/g' \
        -e 's/[A-Za-z0-9]{20,}/XXXXXX/g'
}
{
bad=""
row() {
    local label=$1 path=$2 fs=$3 bt=$4 want=$5 root="$work/root-$1" out rc=0 made=0 mode
    mkdir -p "$root" || fail "no root"
    : > "$work/btlog"
    out=$(PATH="$path" FS="$fs" BT="$bt" BTLOG="$work/btlog" HIMMEL_TMP_ROOT="$root" HIMMEL_TEST_FIXTURE=1 bash -c '
        . "$1/lib/himmel-tmp.sh" || exit 9
        himmel_tmp_ram() { return 1; }
        himmel_tmp_mkdir row tree' _ "$src" 2>&1) || rc=$?
    while IFS= read -r _; do made=$((made + 1)); done < "$work/btlog"
    mode=$(command -p stat -c %a "$out" 2>/dev/null || command -p stat -f %Lp "$out" 2>/dev/null)
    echo "-- $label: exit $rc, btrfs creates $made, mode ${mode:-none}, printed root-$label/$(basename "$out" | cut -d. -f1).XXXXXX"
    case "$out" in "$root"/row.??????) ;; *) bad="$bad $label-name" ;; esac
    [ "$rc" -eq 0 ] && [ -d "$out" ] && [ "$mode" = 700 ] || bad="$bad $label-folder"
    [ "$made" -eq "$want" ] || bad="$bad $label-creates-$made"
}
with="$work/bin:$PATH"
row btrfs "$with" btrfs "" 1
row other-filesystem "$with" ext2/ext3 "" 0
row macos "$with" bsd "" 0
row no-btrfs-program "$work/nobtrfs" btrfs "" 0
row create-refused "$with" btrfs refuse 0
[ -z "$bad" ] || { echo "-- the five folder rows end here:"; fail "$bad"; }

mkdir "$work/many" || fail "no warning folder"
: > "$work/btlog"
out=$(PATH="$with" FS=btrfs BTLOG="$work/btlog" bash -c '
    . "$1/lib/own-tree.sh" || exit 9
    mkdir "$2/kept" && : > "$2/kept/file"
    own_tree_create "$2/kept" && echo converted
    [ -f "$2/kept/file" ] && echo kept
    find() { n=0; while [ "$n" -lt 201 ]; do echo x; n=$((n + 1)); done; }
    own_tree_create "$2/new" && echo made' _ "$src" "$work/many" 2>&1) || :
echo "-- existing folder and 201 trees:"
printf '%s\n' "$out" | while IFS= read -r l; do echo "   ${l//"$work"\//}"; done
case "$out" in *converted*) bad="$bad existing-converted" ;; esac
case "$out" in *kept*made*|*made*kept*) ;; *) bad="$bad existing-or-new" ;; esac
case "$out" in *"201 file trees"*) ;; *) bad="$bad no-warning" ;; esac

n=/dev/null
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" git -c user.name=t -c user.email=t@t -C "$work/repo" "$@"; }
mkdir -p "$work/repo" "$work/home" "$work/kit" || fail "no repo folder"
cp -R "$src" "$work/kit/scripts" || fail "cannot copy the program"
{ g init -q -b main && g commit -q --allow-empty -m seed; } || fail "cannot seed the repo"
: > "$work/btlog"
rc=0
out=$(cd "$work/repo" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR PATH="$with" FS=btrfs BTLOG="$work/btlog" HOME="$work/home" \
    GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" HIMMEL_TEST_FIXTURE=1 \
    bash "$work/kit/scripts/_new-worktree.sh" feat/row --no-install --no-fetch 2>&1) || rc=$?
echo "-- new worktree: exit $rc, btrfs made $(while IFS= read -r l; do printf '%s ' "${l#"$work"/}"; done < "$work/btlog")"
[ "$rc" -eq 0 ] || { printf '%s\n' "${out//"$work"/.}"; bad="$bad worktree-exit-$rc"; }
grep -qx "$work/repo/.claude/worktrees/feat+row" "$work/btlog" || bad="$bad worktree-not-a-tree"
[ -e "$work/repo/.claude/worktrees/feat+row/.git" ] || bad="$bad worktree-not-checked-out"

u="$work/u"
mkdir -p "$u/himmel_tmp" "$u/station" "$work/repo/scripts/ci" || fail "no station folders"
printf 'scripts/test-row.sh\t3\n' > "$work/repo/scripts/ci/suite-durations.tsv" || fail "no durations table"
{ g add scripts && g commit -q -m durations && g commit -q --allow-empty -m next; } || fail "cannot add the durations table"
: > "$work/btlog"
rc=0
out=$(cd "$work/repo" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR PATH="$with" FS=btrfs BTLOG="$work/btlog" HOME="$u" TMPDIR="$work" \
    GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" HIMMEL_TEST_FIXTURE=1 HIMMEL_SUITES_LOCAL=1 \
    bash "$work/kit/scripts/cr/impacted-suites.sh" --plan HEAD~1..HEAD 2>&1) || rc=$?
made=""
while IFS= read -r l; do made="$made ${l#"$work"/}"; done < "$work/btlog"
echo "-- suite list --plan: exit $rc, work folder made by btrfs:${made%.??????}.XXXXXX"
[ "$rc" -eq 0 ] || { printf '%s\n' "${out//"$work"/.}"; bad="$bad plan-exit-$rc"; }
case "$made" in " u/himmel_tmp/impacted-suites."??????) ;; *) bad="$bad plan-work-not-a-tree" ;; esac
[ ! -e "$work/${made# }" ] || bad="$bad plan-work-left"
printf '%s\n' '#!/bin/sh' 'echo "u:x:1000:1000::$FAKE_HOME:/bin/sh"' > "$work/bin/getent" || fail "no getent stand-in"
chmod +x "$work/bin/getent" || fail "no getent stand-in"
: > "$work/btlog"
out=$(PATH="$with" FS=btrfs BTLOG="$work/btlog" FAKE_HOME="$u" HIMMEL_TMP_ROOT="$u/himmel_tmp" bash -c '
    . "$1/lib/himmel-tmp.sh" || exit 9
    run=$(himmel_tmp_mkdir run tree) || exit 9
    own_tree_create "$2/himmel_tmp/session.t3-row" || exit 9
    for d in "$run" "$2/himmel_tmp/session.t3-row" "$2/station"; do
        rc=0
        HIMMEL_TEST_FIXTURE=1 HIMMEL_REAL_STATE_ASSUME_STATION=1 TMPDIR="$run" bash "$1/lib/test-run-guard" check --quiet row "$d/state" || rc=$?
        printf "%s:%s " "${d##*/}" "$rc"
    done' _ "$src" "$u" 2>&1) || bad="$bad guard-setup"
echo "-- test-run-guard on the two trees and on a folder outside them: ${out/run.??????:/run.XXXXXX:}"
case "$out" in run.??????":0 session.t3-row:0 station:77 ") ;; *) bad="$bad guard" ;; esac

mkdir "$work/end" || fail "no removal folder"
: > "$work/btlog"
out=$(PATH="$with" FS=btrfs BTLOG="$work/btlog" HIMMEL_TMP_ROOT="$work/end" HIMMEL_TEST_FIXTURE=1 bash -c '
    . "$1/lib/himmel-tmp.sh" || exit 9
    himmel_tmp_ram() { return 1; }
    sleep() { :; }
    umask 022
    set -o pipefail
    root=$2
    for case in green red busy open plain-red no-tree-asked; do
        kind=tree rc=0
        [ "$case" != no-tree-asked ] || kind=""
        d=$(himmel_tmp_mkdir run $kind) || exit 9
        mkdir -p "$d/evidence/a" "$d/x y" && echo e > "$d/evidence/a/raw" && echo l > "$d/x y/run.log" && echo b > "$d/x y/big" || exit 9
        mkdir -p "$d/tree-logs/inner" && echo r > "$d/tree-logs/inner/report" || exit 9
        holder=""
        case "$case" in
            red|no-tree-asked) rc=3 ;;
            busy) (cd "$d" && exec "$(command -v -p sleep)" 60) >/dev/null 2>&1 & holder=$! ; command sleep 1 ;;
            open) (exec "$(command -v -p sleep)" 60) > "$d/x y/open" 2>&1 & holder=$! ; command sleep 1 ;;
            plain-red) rc=3; : > "$3" ;;
        esac
        own_tree_done "$d" "$rc" "$root" 2>/dev/null
        [ -z "$holder" ] || kill "$holder"
        logs=$(cd "$root/tree-logs/${d##*/}" 2>/dev/null && find . -type f | LC_ALL=C sort | tr "\n" " ")
        [ -z "$logs" ] || logs="$logs(mode $(command -p stat -c %a "$root/tree-logs/${d##*/}" 2>/dev/null || command -p stat -f %Lp "$root/tree-logs/${d##*/}")) "
        if [ -e "$d" ]; then printf "%s:stays:%s; " "$case" "$logs"; else printf "%s:gone:%s; " "$case" "$logs"; fi
    done' _ "$src" "$work/end" "$work/btlog" 2>&1) || bad="$bad removal-setup"
echo "-- removal at the end of a run: $out"
[ "$out" = "green:gone:./evidence/a/raw ./tree-logs/inner/report ./x y/run.log (mode 700) ; red:stays:; busy:stays:; open:stays:; plain-red:gone:; no-tree-asked:gone:; " ] || bad="$bad removal"

mkdir "$work/late" || fail "no late folder"
: > "$work/btlog"
out=$(PATH="$with" FS=btrfs BTLOG="$work/btlog" HIMMEL_TMP_ROOT="$work/late" HIMMEL_TEST_FIXTURE=1 bash -c '
    . "$1/lib/himmel-tmp.sh" || exit 9
    himmel_tmp_ram() { return 1; }
    sleep() { :; }
    env() { if [ "$1 $2" = "LC_ALL=C find" ]; then shift 2; LC_ALL=C find "$@"; return; fi; command env "$@"; }
    set -o pipefail
    root=$2
    d=$(himmel_tmp_mkdir run tree) || exit 9
    pgrep() { return 1; }
    find() { case "$1" in /proc/*) printf "%s/\n" "$d"; return 1 ;; esac; command find "$@"; }
    own_tree_done "$d" 0 "$root" 2>/dev/null
    [ -e "$d" ] && printf "search-error:stays; " || printf "search-error:gone; "
    unset -f find pgrep
    d=$(himmel_tmp_mkdir run tree) || exit 9
    : > "$d/big"
    holder=""
    own_tree_copy_out() { (exec "$(command -v -p sleep)" 60) > "$d/held" 2>&1 & holder=$!; command sleep 1; }
    own_tree_done "$d" 0 "$root" 2>/dev/null
    [ -z "$holder" ] || kill "$holder"
    [ -e "$d" ] && printf "opened-while-copying:stays; " || printf "opened-while-copying:gone; "' _ "$src" "$work/late" 2>&1) || bad="$bad late-setup"
echo "-- late users: $out"
[ "$out" = "search-error:stays; opened-while-copying:stays; " ] || bad="$bad late"

mkdir "$work/nest" || fail "no nested folder"
: > "$work/btlog"
out=$(PATH="$with" FS=btrfs BTLOG="$work/btlog" HIMMEL_TMP_ROOT="$work/nest" HIMMEL_TEST_FIXTURE=1 bash -c '
    . "$1/lib/himmel-tmp.sh" || exit 9
    himmel_tmp_ram() { return 1; }
    sleep() { :; }
    root=$2
    d=$(himmel_tmp_mkdir run tree) || exit 9
    inner=$(HIMMEL_TMP_ROOT="$d" himmel_tmp_mkdir run tree) || exit 9
    mkdir -p "$inner/evidence" "$inner/tree-logs/deep" "$d/scripts/evidence" || exit 9
    echo e > "$inner/evidence/raw" && echo r > "$inner/tree-logs/deep/report" && echo s > "$d/scripts/evidence/source" || exit 9
    ln -s raw "$inner/evidence/link" && mkdir "$inner/evidence/none" || exit 9
    own_tree_done "$inner" 3 "$d" 2>/dev/null
    own_tree_done "$d" 0 "$root" 2>/dev/null
    [ ! -e "$d" ] || printf "outer:stays "
    cd "$root/tree-logs/${d##*/}" && find . \( -type f -o -type l -o -type d -empty \) | LC_ALL=C sort | tr "\n" " " && printf "link:%s " "$(readlink run.??????/evidence/link)"' _ "$src" "$work/nest" 2>&1) || bad="$bad nested-setup"
out=${out//run.??????/run.XXXXXX}
echo "-- a red run inside a green one: $out"
[ "$out" = "./run.XXXXXX/evidence/link ./run.XXXXXX/evidence/none ./run.XXXXXX/evidence/raw ./run.XXXXXX/tree-logs/deep/report link:raw " ] || bad="$bad nested"

mkdir -p "$work/doubt/real" || fail "no unreadable folder"
ln -s "$work/doubt/real" "$work/doubt/link" || fail "no linked folder"
: > "$work/btlog"
out=$(PATH="$with" FS=btrfs BTLOG="$work/btlog" HIMMEL_TMP_ROOT="$work/doubt/real" HIMMEL_TEST_FIXTURE=1 bash -c '
    . "$1/lib/himmel-tmp.sh" || exit 9
    himmel_tmp_ram() { return 1; }
    sleep() { :; }
    env() { if [ "$1 $2" = "LC_ALL=C find" ]; then shift 2; LC_ALL=C find "$@"; return; fi; command env "$@"; }
    root=$2
    eval "real_$(declare -f own_tree_copy_out)"
    for case in no-stat no-ls no-program silent-search log-search link-root late-write; do
        root=$2 rc=0 holder=""
        [ "$case" != link-root ] || root=$3
        d=$(HIMMEL_TMP_ROOT="$root" himmel_tmp_mkdir run tree) || exit 9
        echo l > "$d/run.log" || exit 9
        case "$case" in
            no-stat) rc=3; stat() { return 1; } ;;
            no-ls) rc=3; ls() { return 1; } ;;
            no-program) rc=3; command() { [ "$*" != "-v btrfs" ] || return 1; builtin command "$@"; } ;;
            silent-search) pgrep() { return 1; }; find() { case "$1" in /proc/*) return 1 ;; esac; command find "$@"; } ;;
            log-search) find() { case "$1" in .) return 1 ;; esac; command find "$@"; } ;;
            link-root) (cd "$d" && exec "$(command -v -p sleep)" 60) >/dev/null 2>&1 & holder=$! ; command sleep 1 ;;
            late-write) own_tree_copy_out() { real_own_tree_copy_out "$@" && echo late >> "$1/run.log"; } ;;
        esac
        own_tree_done "$d" "$rc" "$root" 2>/dev/null
        unset -f stat ls pgrep find command
        [ -z "$holder" ] || kill "$holder"
        if [ -e "$d" ]; then printf "%s:stays; " "$case"; else printf "%s:gone; " "$case"; fi
    done' _ "$src" "$work/doubt/real" "$work/doubt/link" 2>&1) || bad="$bad doubt-setup"
echo "-- when a read fails: $out"
[ "$out" = "no-stat:stays; no-ls:stays; no-program:stays; silent-search:stays; log-search:stays; link-root:stays; late-write:stays; " ] || bad="$bad doubt"

mkdir "$work/born" || fail "no start-time folder"
: > "$work/btlog"
"$(command -v -p sleep)" 60 >/dev/null 2>&1 &
older=$!
command -p sleep 1
out=$(PATH="$with" FS=btrfs BTLOG="$work/btlog" HIMMEL_TMP_ROOT="$work/born" HIMMEL_TEST_FIXTURE=1 bash -c '
    . "$1/lib/himmel-tmp.sh" || exit 9
    himmel_tmp_ram() { return 1; }
    root=$2
    command -p sleep 1
    "$(command -v -p sleep)" 60 >/dev/null 2>&1 &
    younger=$!
    sleep() { :; }
    env() { if [ "$1 $2" = "LC_ALL=C find" ]; then shift 2; LC_ALL=C find "$@"; return; fi; command env "$@"; }
    pgrep() { return 1; }
    for case in older younger; do
        who=$3
        [ "$case" != younger ] || who=$younger
        d=$(himmel_tmp_mkdir run tree) || exit 9
        find() { case "$1" in /proc/*) echo "find: \047/proc/$who/cwd\047: Permission denied" >&2; return 1 ;; esac; command find "$@"; }
        own_tree_done "$d" 0 "$root" 2>/dev/null
        unset -f find
        if [ -e "$d" ]; then printf "%s:stays; " "$case"; else printf "%s:gone; " "$case"; fi
    done
    kill "$younger"' _ "$src" "$work/born" "$older" 2>&1) || bad="$bad born-setup"
kill "$older"
echo "-- an unreadable process of ours, by when it started: $out"
[ "$out" = "older:gone; younger:stays; " ] || bad="$bad born"

mkdir "$work/qr" || fail "no quiet-run folder"
: > "$work/btlog"
qr() {
    local rc=0
    (cd "$work/repo" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR PATH="$with" FS=btrfs BTLOG="$work/btlog" HOME="$u" HIMMEL_TMP_ROOT="$work/qr" TMPDIR="$work" \
        HIMMEL_TEST_FIXTURE=1 bash "$work/kit/scripts/quiet-run.sh" row -- sh -c 'echo ran >> "$1"; '"$1" _ "$work/qr.ran" >/dev/null 2>&1) || rc=$?
    set -- "$work/qr"/run.*
    [ -e "$1" ] && echo "$#-rc$rc" || echo "0-rc$rc"
}
: > "$work/qr.ran"
g1=$(qr true)
r1=$(qr false)
ran=0
while IFS= read -r _; do ran=$((ran + 1)); done < "$work/qr.ran"
echo "-- quiet-run: trees left and exit, green command $g1, red one $r1, commands run $ran"
[ "$g1:$r1:$ran" = 0-rc0:1-rc1:2 ] || bad="$bad quiet-run-$g1:$r1:$ran"

rc=0
out=$(cd "$work/repo" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR PATH="$with" FS=btrfs BTLOG="$work/btlog" HOME="$u" HIMMEL_TEST_FIXTURE=1 \
    bash "$work/kit/scripts/quiet-run.sh" --max-bytes 900 row -- sh -c 'i=0; while [ "$i" -lt 60 ]; do echo "FAIL line $i padding padding padding"; i=$((i + 1)); done; exit 1' 2>&1) || rc=$?
bytes=$(printf '%s' "$out" | LC_ALL=C wc -c)
kept=no
case "$out" in *"stays: the run was red"*) kept=yes ;; esac
echo "-- quiet-run cut to 900 bytes, the kept tree line included: exit $rc, line $kept, within the cap $([ "$bytes" -le 900 ] && echo yes || echo no)"
[ "$rc:$kept" = 1:yes ] && [ "$bytes" -le 900 ] || bad="$bad cap-$rc-$kept-$((bytes))"

mkdir -p "$work/repo/scripts" || fail "no suite folder"
printf '#!/bin/sh\nexit 0\n' > "$work/repo/scripts/test-row.sh" || fail "no suite to list"
{ g add scripts && g commit -q -m suite; } || fail "cannot add the suite"
rc=0
out=$(cd "$work/repo" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR PATH="$with" FS=btrfs BTLOG="$work/btlog" HOME="$u" TMPDIR="$work" \
    GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" HIMMEL_TEST_FIXTURE=1 HIMMEL_SUITES_LOCAL=1 \
    bash "$work/kit/scripts/cr/impacted-suites.sh" --check HEAD~1..HEAD 2>&1 < /dev/null) || rc=$?
left=0
for d in "$u/himmel_tmp"/impacted-suites.*; do [ ! -e "$d" ] || left=$((left + 1)); done
echo "-- suite list --check with a verdict missing: exit $rc, work folders left $left"
[ "$rc:$left" = 1:0 ] || bad="$bad check-$rc-left-$left"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
} 2>&1 | mask
exit "${PIPESTATUS[0]}"
