#!/usr/bin/env bash
# pr-check-offbox-keeper.sh — runs on a test machine as its login user, sent by pr-check-offbox.sh: makes a user for one check, runs every job as that user, writes the logs itself, prints one OFFBOX1 line and cleans up.
# Usage: bash keeper.sh, in the payload folder that holds meta, setup, pins, packages, tree.pack, guest.sh and jobs.
# Exit: 0 with a result; 91 with a result, but the machine is not clean afterwards; 90 when this machine may not take the run; anything else is no result either.
# shellcheck disable=SC2015,SC2016,SC2024
set -uo pipefail
umask 077
export LC_ALL=C PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
    GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
die() { echo "offbox-guest: $*" >&2; exit 1; }
unfit() { echo "offbox-guest: $*" >&2; exit 90; }

own=$PWD
chmod 700 "$own" && chmod 600 meta || die "cannot close the payload folder"
nonce="" head="" tree="" base="" commit="" place="" suite_jobs="" js_jobs="" limit="" budget="" caps=()
while IFS='=' read -r key value; do
    case "$key" in
        nonce) nonce=$value ;;
        head) head=$value ;;
        tree) tree=$value ;;
        base) base=$value ;;
        commit) commit=$value ;;
        place) place=$value ;;
        jobs) suite_jobs=$value ;;
        js_jobs) js_jobs=$value ;;
        limit) limit=$value ;;
        budget) budget=$value ;;
        SUITE_TIMEOUT) caps+=("$key=$value") ;;
        *) die "unknown meta key $key" ;;
    esac
done <meta || die "cannot read meta"
for value in "$nonce" "$head" "$tree" "$base" "$commit" "$place" "$suite_jobs" "$js_jobs" "$limit" "$budget"; do [ -n "$value" ] || die "meta is not whole"; done

system=/usr/local/bin:/usr/bin:/bin
[ "$(id -u)" != 0 ] || unfit "refused root, for which some suites skip cases"
[ ! -e "$HOME/.offbox-unclean" ] || unfit "the machine is not clean"
getent passwd | awk '/^offbox-/ {found = 1} END {exit found}' || unfit "a user of an earlier run is still there"
ps -e -o user:32= | awk '/^[0-9]+$/ {found = 1} END {exit found}' || unfit "a process of a removed user is still there"
answer=$(curl -s --noproxy '*' --max-time 5 -H 'Metadata-Flavor: Google' -w '\n%{http_code}' http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/)
status=${answer##*$'\n'} accounts=${answer%"$status"}
case "$place:$status" in
    *:200) [ -z "${accounts//[[:space:]]/}" ] || unfit "the machine has a service account" ;;
    *:404) ;;
    google:*) unfit "cannot tell whether the machine has a service account" ;;
esac

installed() { dpkg-query -W -f '${Version}' "$1" 2>/dev/null; }
release() { local version=${1#*:}; printf '%s' "${version%%[-+]*}"; }
install_packages() {
    local name version sum got wanted=()
    while IFS=$'\t' read -r name version sum; do
        [ "$sum" = - ] || [ "$(installed "$name")" = "$version" ] || wanted+=("$name=$version")
    done <packages
    [ "${#wanted[@]}" != 0 ] || return 0
    mkdir "$own/debs" && sudo -n apt-get update -qq </dev/null >"$own/apt.log" 2>&1 || unfit "cannot read the package lists for ${wanted[*]}"
    while IFS=$'\t' read -r name version sum; do
        [ "$sum" != - ] || continue
        mkdir "$own/debs/$name" && (cd "$own/debs/$name" && apt-get download -qq "$name=$version" </dev/null >>"$own/apt.log" 2>&1) || unfit "cannot download $name $version"
        got=$(cat "$own/debs/$name"/*.deb | sha256sum)
        [ "${got%% *}" = "$sum" ] || unfit "$name $version is not the pinned package"
    done <packages
    sudo -n env DEBIAN_FRONTEND=noninteractive dpkg -i "$own"/debs/*/*.deb </dev/null >>"$own/apt.log" 2>&1 || unfit "cannot install ${wanted[*]}"
}
[ "$place" != boat ] || install_packages
while IFS=$'\t' read -r name version _; do
    found=$(installed "$name")
    [ -n "$found" ] || unfit "the machine has no $name"
    [ "$(release "$found")" = "$(release "$version")" ] || unfit "the machine has $name $(release "$found"), not $(release "$version")"
done <packages

user="offbox-$(od -An -tx1 -N6 /dev/urandom | tr -d ' \n')" uid="" test_home="" clock=""
linger="/var/lib/systemd/linger/$user" kept="/var/lib/$user"
shared=()
for folder in /tmp /var/tmp /dev/shm /run/lock /var/crash /var/spool/cron; do [ ! -d "$folder" ] || shared+=("$folder"); done
no_process() { pgrep -u "$uid" >/dev/null; [ "$?" = 1 ]; }
no_user() { getent passwd "$user" >/dev/null; [ "$?" = 2 ]; }
no_file() {
    local found
    found=$(sudo -n find "$@" -xdev -ignore_readdir_race -uid "$uid" -print -quit) && [ -z "$found" ]
}
gone() { no_user && no_process && [ ! -e "$test_home" ] && [ ! -e "$linger" ] && [ ! -e "$kept" ] && no_file "${shared[@]}"; }
clean_up() {
    [ -n "$test_home" ] || return 0
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        sudo -n pkill -KILL -u "$uid" >/dev/null 2>&1
        sudo -n find "${shared[@]}" -xdev -uid "$uid" -delete >/dev/null 2>&1
        sudo -n rm -f "$linger"
        sudo -n rm -rf "${kept:?}" >/dev/null 2>&1
        sudo -n userdel -r "$user" >/dev/null 2>&1
        if gone; then
            if no_file / /run; then return 0; else return 1; fi
        fi
        sleep 1
    done
    return 1
}
# shellcheck disable=SC2329
finish() {
    local rc=$?
    trap '' HUP INT TERM PIPE
    trap - EXIT
    # shellcheck disable=SC2046
    kill $(jobs -p) 2>/dev/null
    sudo -n rm -rf "${own:?}/measure"
    if ! clean_up; then
        : >"$HOME/.offbox-unclean"
        echo "offbox-guest: cannot remove everything of $user, so the machine is marked as not clean" >&2
        [ "$rc" != 0 ] || rc=91
    fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

last=20000
[ ! -f "$HOME/.offbox-uid" ] || last=$(cat "$HOME/.offbox-uid")
[[ "$last" =~ ^[2-5][0-9]{4}$ ]] || unfit "the number of the last user is not readable"
uid=$((last + 1))
printf '%s\n' "$uid" >"$HOME/.offbox-uid" && [ -z "$(getent passwd "$uid")" ] || unfit "the number $uid for the new user is taken"
sudo -n useradd -m -U -u "$uid" -s /bin/bash "$user" </dev/null >/dev/null || unfit "cannot make the user of this run"
test_home=$(getent passwd "$user" | cut -d: -f6)
[ -n "$test_home" ] || unfit "the user of this run has no home"
[ "$(id -G "$user" | wc -w)" = 1 ] || unfit "the user of this run is in another group"
! sudo -n -u "$user" sudo -n true </dev/null >/dev/null 2>&1 || unfit "the user of this run has sudo"
! sudo -n -u "$user" test -w /var/run/docker.sock </dev/null || unfit "the user of this run may use docker"

run="$test_home/himmel-offbox/run"
co="$run/himmel" anchor="$kept/anchor" result="$run/result" locks="$run/locks"
mkdir "$own/logs" "$own/frame" "$own/groups" "$own/measure" && cd / || die "cannot make the work folders"
plain() { sudo -n -H -u "$user" env -i PATH="$system" HOME="$test_home" LANG=C.UTF-8 "$@"; }
as_test() {
    sudo -n -H -u "$user" env -i PATH="$kept/bin:$kept/node/bin:$system" HOME="$run/home" TMPDIR="$run/tmp" HIMMEL_TMP_ROOT="$run/tmp" USER="$user" LANG=C.UTF-8 \
        bash -c 'umask 022 && cd "$1" && shift && exec "$@"' _ "$co" "$@"
}
names() { awk -F '\t' -v kind="$1" '$1 == kind {print $2}' "$own/jobs"; }
names shell >"$own/list" && awk -F '\t' '$1 == "js"' "$own/jobs" >"$own/js" || die "cannot read the jobs"
cpus=$(nproc)
[ "$suite_jobs" -le "$cpus" ] || suite_jobs=$cpus
[ "$js_jobs" -le "$cpus" ] || js_jobs=$cpus
handed=(setup pins tree.pack guest.sh list)
if [ -f "$own/deny" ]; then
    handed+=(deny)
    caps+=("SUITE_PARALLEL_DENY=$test_home/payload/deny")
fi
tar -C "$own" -cf - "${handed[@]}" |
    plain bash -c 'umask 022 && mkdir "$HOME/payload" && cd "$HOME/payload" && tar -xf - && mv setup meta' || die "cannot hand over the files"
plain bash -c 'umask 022 && cd "$HOME/payload" && exec bash guest.sh' </dev/null >"$own/setup.log" &
wait "$!" || exit 90

end_all() {
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        sudo -n pkill -KILL -u "$uid" >/dev/null 2>&1
        no_process || { sleep 1; continue; }
        return 0
    done
    die "a process of the suites cannot be ended"
}
end_all
cat >"$own/ended.mjs" <<'REPORTER' || die "cannot write the reporter"
export default async function* ended(source) {
    for await (const event of source) {
        if (event.type === 'test:summary' && event.data.file) yield `\nOFFBOX-NODE ended ${event.data.file}\n`;
    }
}
REPORTER
sudo -n mkdir -m 755 "$kept" && plain tar -C "$run" -cf - anchor bin node </dev/null | sudo -n tar -C "$kept" -xpf - --no-same-owner &&
    sudo -n install -m 644 "$own/ended.mjs" "$kept/ended.mjs" && plain rm -rf "$run/anchor" "$run/bin" "$run/node" </dev/null &&
    links=$(sudo -n find "$kept" -type l -exec realpath -m {} +) && real_home=$(realpath "$test_home") || die "cannot set up the folder of the programs" # prim-ok: links to files, and to places that don't exist; canon_path takes an existing folder only
case $'\n'"$links"$'\n' in *$'\n'"$real_home"/* | *$'\n'"$real_home"$'\n'*) die "a link in the folder of the programs leads into the home of the tests" ;; esac

missing=$(as_test bash -c 'for tool in "$@"; do command -v "$tool" >/dev/null || printf " %s" "$tool"; done
python3 -I -c "import yaml" 2>/dev/null || printf " python3-yaml" # prim-ok: the names of tools, no lock is taken' _ \
    at awk base64 bash bison bun bwrap column crontab curl expect ffmpeg file find fish flock gawk gcc getent git gitleaks gzip hexdump install ip jq killall less \
    lsof make mkfifo nc node patch pgrep ping pkill ps python python3 rsync sed setsid sha256sum shellcheck shfmt socat sqlite3 ssh ssh-keygen sudo tar timeout tmux tree unzip \
    wget xxd xz zip zsh zstd </dev/null) || die "cannot look for the tools"
[ -z "$missing" ] || unfit "the machine has no$missing"

measured_git() {
    sudo -n env -i PATH="$system" HOME="$own/measure" GIT_CONFIG_NOSYSTEM=1 GIT_DIR="$own/measure/git" GIT_WORK_TREE="$co" GIT_INDEX_FILE="$own/measure/$1" \
        bash -c 'cd "$GIT_WORK_TREE" && "$@"' _ "${@:2}" </dev/null
}
tree_on_disk() {
    measured_git "$1" bash -c 'git update-index -z --index-info <"$HOME/entries" && git add -A && git write-tree --missing-ok'
}
git init -q --bare "$own/measure/git" && plain git -C "$co" ls-tree -r -z --full-tree "$commit" </dev/null >"$own/measure/entries" &&
    before=$(tree_on_disk before) || die "cannot measure the checkout before the suites"
[ "$before" = "$tree" ] || die "the checkout is not the head's tree"

(
    exec </dev/null >/dev/null 2>&1
    sleep "$((limit > SECONDS ? limit - SECONDS : 0))" && : >"$own/over"
    while :; do
        sudo -n pkill -KILL -u "$uid"
        sleep 1
    done
) &
clock=$!

jobs=0
job() {
    local n=$1 kind=$2 name=$3 log="$own/logs/$1.log" pipe="$own/logs/$1.pipe" reader rc
    shift 3
    [ ! -e "$own/over" ] || return 0
    mkfifo -m 622 "$pipe" || return 1
    printf 'OFFBOX-LOG %s %s %s %s\n' "$nonce" "$head" "$kind" "$name" >"$log"
    cat <"$pipe" >>"$log" &
    reader=$!
    as_test "$@" </dev/null >"$pipe" 2>&1 &
    wait "$!"
    rc=$?
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        kill -0 "$reader" 2>/dev/null || break
        sleep 0.1
    done
    kill "$reader" 2>/dev/null
    wait "$reader" 2>/dev/null
    [ -e "$own/over" ] || printf '\nOFFBOX-END %s %s\n' "$nonce" "$rc" >>"$log"
    printf '%s\t%s\n' "$kind" "$name" >"$own/logs/$n.job"
}

if [ -s "$own/list" ]; then
    [ "$(as_test bash -c '. scripts/lib/suite-bwrap.sh && suite_bwrap_decide /dev/null/offbox' </dev/null)" = bwrap ] || suite_jobs=1
    jobs=$((jobs + 1))
    job "$jobs" shell batch env SUITE_TIER_MODE=all SUITE_MANIFEST="$result/manifest" FAIL_LOG_DIR="$result/fail-logs" SUITE_ROTATE=0 \
        SUITE_LOCK_WAIT=60 SUITE_LOCK_DIR="$locks/scan" SUITE_HOST_LOCK="$locks/host" HIMMEL_SUITE_SEMAPHORE_DIR="$locks/slots" \
        HIMMEL_REQUIRE_SHFMT=1 SUITE_RUN_BUDGET="$budget" ${caps[@]+"${caps[@]}"} SUITE_JOBS="$suite_jobs" bash scripts/ci/run-shell-tests.sh --only-list "$test_home/payload/list" .
    end_all
fi

reporters="--test-reporter=spec --test-reporter-destination=stdout --test-reporter=$kept/ended.mjs --test-reporter-destination=stdout"
while IFS=$'\t' read -r _ suite sign; do
    jobs=$((jobs + 1))
    case "$suite" in
        marketplace/plugins/claude-hud/*) package=claude-hud ;;
        marketplace/plugins/luna-mcp/*) package=luna-mcp ;;
        *) package=$(as_test bash "$anchor/scripts/cr/impacted-suites.sh" --pkg-dir "$suite" </dev/null) || package="" ;;
    esac
    group=$jobs
    [ -z "$package" ] || group="package-${package//\//_}"
    printf '%s\t%s\t%s\n' "$jobs" "$sign" "$suite" >>"$own/groups/$group" || die "cannot write a group"
done <"$own/js"
lane() {
    local group n sign suite options
    for group in "$own"/groups/*; do
        case "$group" in *.taken) continue ;; esac
        [ -f "$group" ] && mkdir "$group.taken" 2>/dev/null || continue
        while IFS=$'\t' read -r n sign suite; do
            options=()
            [ "$sign" != node ] || options=(NODE_OPTIONS="$reporters")
            job "$n" js "$suite" env HIMMEL_REPO="$anchor" ${options[@]+"${options[@]}"} bash "$anchor/scripts/cr/pr-check-offbox-nonshell.sh" --uncut "$suite"
        done <"$group"
    done
}
lanes=()
for ((i = 0; i < js_jobs; i++)); do
    lane &
    lanes+=("$!")
done
wait "${lanes[@]}"
end_all

if [ -n "$(names fast)" ]; then
    jobs=$((jobs + 1))
    job "$jobs" fast "$(names fast)" env HIMMEL_REPO="$anchor" bash -c 'rc=0
bash "$1/scripts/cr/impacted-suites.sh" --fast-local "$2" || rc=$?
line() { printf "OFFBOX-FAST %s %s\n" "$1" "$(gzip -c | base64 | tr -d "\n")"; }
for run in "$(git rev-parse --path-format=absolute --git-common-dir)/fast-local/$3.d"/*; do
    cd "$run" 2>/dev/null || continue
    home=$(cd "$HOME" && pwd -P)
    work="$home/himmel_tmp/fast-local/${3:0:12}/${run##*/}"
    printf "top\t%s\nbase\t%s\ntmp\t%s\nhome\t%s\n" "$4" "$work/base" "$work/tmp" "$home" | line roots
    line record <"$run/../../$3.tsv"
    for file in P[123]/list P[123]/header P[123]/manifest P[123]/canary.status P[123]/canary.log P[123]/fail-logs/.run-complete P[123]/fail-logs/*; do
        [ ! -f "$file" ] || line "$file" <"$file"
    done
done
exit "$rc"' _ "$anchor" "$base..$commit" "$commit" "$co"
    end_all
fi
if [ -n "$(names commands)" ]; then
    jobs=$((jobs + 1))
    job "$jobs" commands "$(names commands)" env HIMMEL_REPO="$anchor" DOCCMD_SRC_ROOT="$co" DOCCMD_MANIFEST="$co/scripts/testing/documented-commands.tsv" DOCCMD_ONLY="" \
        bash "$anchor/scripts/testing/test-documented-commands.sh"
fi
kill "$clock"
wait "$clock" 2>/dev/null

end_all
left="" after=none
left=$(sudo -n test ! -L "$co" && sudo -n find "$co" -mindepth 2 -name .git -print -quit) || left="?"
[ -n "$left" ] || after=$(tree_on_disk after) || after=none
if [[ "$after" =~ ^[0-9a-f]{40}$ ]]; then
    measured_git after git diff --name-only --no-renames -z "$before" "$after" |
        jq -Rs 'split("\u0000") | map(select(. != "")) | .[:20]' >"$own/frame/changed" || die "cannot compare the checkout"
else
    jq -cn --arg left "${left#"$co"/}" '[if $left == "" or $left == "?" then "it can no longer be read" else "a test left a repository there: " + $left end]' >"$own/frame/changed" || die "cannot name the change"
fi

pack() { gzip -c | base64 | tr -d '\n' >"$own/frame/data"; }
file_row() {
    plain bash -c '[ -f "$1" ] && [ ! -L "$1" ]' _ "$2" </dev/null || return 0
    plain head -c 10000000 "$2" </dev/null | pack && jq -cn --arg key "$1" --rawfile data "$own/frame/data" '{($key): $data}' >>"$own/frame/files"
}
: >"$own/frame/files" && : >"$own/frame/jobs" || die "cannot write the result"
file_row manifest "$result/manifest" && file_row skips "$result/fail-logs/skip-passes.txt" || die "cannot collect the result"
for ((i = 1; i <= jobs; i++)); do
    [ -f "$own/logs/$i.job" ] || continue
    IFS=$'\t' read -r kind name <"$own/logs/$i.job" && pack <"$own/logs/$i.log" &&
        jq -cn --arg kind "$kind" --arg name "$name" --rawfile log "$own/frame/data" '{kind: $kind, name: $name, log: $log}' >>"$own/frame/jobs" || die "cannot collect the logs"
done
cut=false
[ ! -e "$own/over" ] || cut=true
printf '%s' "$nonce" >"$own/frame/nonce"
jq -cn --rawfile nonce "$own/frame/nonce" --argjson cut "$cut" --arg before "$before" --arg after "$after" --slurpfile changed "$own/frame/changed" \
    --slurpfile jobs "$own/frame/jobs" --slurpfile files "$own/frame/files" \
    '{nonce: $nonce, cut: $cut, before: $before, after: $after, changed: $changed[0], jobs: $jobs, files: ($files | add // {})}' |
    base64 | tr -d '\n' >"$own/frame/frame" || die "cannot build the result"
printf 'OFFBOX1 %s %s\n' "$(sha256sum <"$own/frame/frame" | cut -d ' ' -f 1)" "$(cat "$own/frame/frame")" || die "cannot print the result"
