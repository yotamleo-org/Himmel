#!/usr/bin/env bash
# pr-check-offbox-keeper.sh — runs on a test machine as its login user, sent by pr-check-offbox.sh: makes a user for one check, runs every job as that user, writes the logs itself, prints one OFFBOX1 line and cleans up.
# Usage: bash keeper.sh, in the payload folder that holds meta, setup, pins, packages-<release>, tree.pack, guest.sh, checkout.sh, prim.sh and jobs.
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
# shellcheck source=../lib/prim.sh
. "$own/prim.sh" || die "cannot load prim.sh"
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

os_release=/etc/os-release
grep -qx 'ID=ubuntu' "$os_release" || unfit "the machine is not Ubuntu"
release_id=$(sed -n 's/^VERSION_ID="\{0,1\}\([0-9.]*\)"\{0,1\}$/\1/p' "$os_release")
packages="packages-$release_id"
[ -n "$release_id" ] && [ -f "$packages" ] || unfit "the machine is Ubuntu '$release_id', and the check has packages only for 24.04 and 26.04"

installed() { dpkg-query -W -f '${Version}' "$1" 2>/dev/null; }
release() { local version=${1#*:}; printf '%s' "${version%%[-+]*}"; }
install_packages() {
    local name version sum got wanted=()
    while IFS=$'\t' read -r name version sum; do
        [ "$sum" = - ] || [ "$(installed "$name")" = "$version" ] || wanted+=("$name=$version")
    done <"$packages"
    [ "${#wanted[@]}" != 0 ] || return 0
    mkdir "$own/debs" && sudo -n apt-get update -qq </dev/null >"$own/apt.log" 2>&1 || unfit "cannot read the package lists for ${wanted[*]}"
    while IFS=$'\t' read -r name version sum; do
        [ "$sum" != - ] || continue
        mkdir "$own/debs/$name" && (cd "$own/debs/$name" && apt-get download -qq "$name=$version" </dev/null >>"$own/apt.log" 2>&1) || unfit "cannot download $name $version"
        got=$(cat "$own/debs/$name"/*.deb | sha256sum)
        [ "${got%% *}" = "$sum" ] || unfit "$name $version is not the pinned package"
    done <"$packages"
    sudo -n env DEBIAN_FRONTEND=noninteractive dpkg -i "$own"/debs/*/*.deb </dev/null >>"$own/apt.log" 2>&1 || unfit "cannot install ${wanted[*]}"
}
[ "$place" != boat ] || install_packages
while IFS=$'\t' read -r name version _; do
    found=$(installed "$name")
    [ -n "$found" ] || unfit "the machine has no $name"
    [ "$(release "$found")" = "$(release "$version")" ] || unfit "the machine has $name $(release "$found"), not $(release "$version")"
done <"$packages"

user="offbox-$(od -An -tx1 -N6 /dev/urandom | tr -d ' \n')" uid="" test_home="" clock=""
linger="/var/lib/systemd/linger/$user" kept="/var/lib/$user" spool=/var/spool/cron
shared=()
for folder in /tmp /var/tmp /dev/shm /run/lock /var/crash /var/spool/cron; do [ ! -d "$folder" ] || shared+=("$folder"); done
places=() held=()
mounted() {
    places=() held=()
    while read -r what at type options _; do
        case "$type" in proc | sysfs | cgroup | cgroup2 | securityfs | debugfs | tracefs | configfs | pstore | efivarfs | bpf | fusectl | devpts | binfmt_misc | autofs | selinuxfs | nsfs | rpc_pipefs) continue ;; esac
        case ",$options," in *,ro,*) continue ;; esac
        what="$what $type $at"
        printf -v at '%b' "$at"
        case "$at" in /run/user/*) continue ;; esac
        places+=("$at") held+=("$what")
    done </proc/self/mounts
    [ "${#places[@]}" != 0 ]
}
mounted || unfit "cannot read the mounts of this machine"
for at in "${places[@]}"; do sudo -n find "$at" -maxdepth 1 >/dev/null 2>&1 || unfit "cannot look at the mounted place $at"; done
first=("${held[@]}")
still() { local at all; all=$(printf '%s\n' "${held[@]}"); for at in "${first[@]}"; do grep -qxF -- "$at" <<<"$all" || return 1; done; }
no_process() { pgrep -u "$uid" >/dev/null; [ "$?" = 1 ]; }
no_user() { getent passwd "$user" >/dev/null; [ "$?" = 2 ]; }
no_file() {
    local found rc
    found=$(sudo -n find "$@" -xdev -ignore_readdir_race -uid "$uid" -print -quit)
    rc=$?
    [ -z "$found" ] || return 1
    [ "$rc" = 0 ] || return 2
}
gone() { no_user && no_process && [ ! -e "$test_home" ] && [ ! -e "$linger" ] && [ ! -e "$kept" ] && no_file "${shared[@]}"; }
clean_up() {
    local look
    [ -n "$uid" ] || return 0
    if [ -z "$test_home" ]; then
        ! no_user || return 0
        test_home=$(getent passwd "$user" | cut -d: -f6)
        [ -n "$test_home" ] || return 1
    fi
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        sudo -n pkill -KILL -u "$uid" >/dev/null 2>&1
        sudo -n find "${shared[@]}" -xdev -uid "$uid" -delete >/dev/null 2>&1
        sudo -n rm -f "$linger"
        sudo -n rm -rf "${kept:?}" >/dev/null 2>&1
        sudo -n userdel -r "$user" >/dev/null 2>&1
        if gone; then
            for _ in 1 2 3 4 5; do
                mounted && still || return 1
                first=("${held[@]}")
                no_file "${places[@]}"
                look=$?
                [ "$look" != 1 ] && mounted && still || return 1
                [ "$look" != 0 ] || [ "${held[*]}" != "${first[*]}" ] || return 0
                first=("${held[@]}")
                [ -e "$HOME/.offbox-unclean" ] || return 1
                sleep 1
            done
            return 1
        fi
        sleep 1
    done
    return 1
}
guest_suite=scripts/test-tarball-install-vm.sh
guest="" guest_uid="" vm_config="" tainted="" door="$kept/door" sshd=/usr/sbin/sshd
make_guest() {
    local name number=$((uid + 1)) installed=0 state
    name="offbox-$(od -An -tx1 -N6 /dev/urandom | tr -d ' \n')"
    if [ ! -x "$sshd" ]; then
        sudo -n systemctl mask ssh.socket ssh.service </dev/null >"$own/sshd.log" 2>&1 &&
            sudo -n apt-get update -qq </dev/null >>"$own/sshd.log" 2>&1 &&
            sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq openssh-server </dev/null >>"$own/sshd.log" 2>&1 || installed=1
        sudo -n systemctl disable --now ssh.socket ssh.service </dev/null >>"$own/sshd.log" 2>&1
        state=$(sudo -n systemctl is-active ssh.socket ssh.service </dev/null 2>>"$own/sshd.log" | tr '\n' ' ')
        if ! [[ "$state" =~ ^((inactive|failed)\ ){2}$ ]]; then
            : >"$HOME/.offbox-unclean"
            tainted=1
            echo "offbox-guest: the system's ssh service is not shown stopped, so the machine is marked as not clean" >&2
            return 1
        fi
        [ "$installed" = 0 ] || return 1
    fi
    printf '%s\n' "$number" >"$HOME/.offbox-uid" && [ -z "$(getent passwd "$number")" ] || return 1
    sudo -n useradd -m -U -u "$number" -s /bin/bash "$name" </dev/null >/dev/null || return 1
    guest=$name guest_uid=$number
    [ "$(id -G "$guest" | wc -w)" = 1 ] && ! sudo -n -u "$guest" sudo -n true </dev/null >/dev/null 2>&1 || return 1
    sudo -n usermod -p '*' "$guest" </dev/null && sudo -n mkdir -m 755 "$door" &&
        plain ssh-keygen -q -t ed25519 -N "" -f "$test_home/guest-key" </dev/null &&
        plain cat "$test_home/guest-key.pub" </dev/null | sudo -n tee "$door/authorized_keys" >/dev/null &&
        sudo -n ssh-keygen -q -t ed25519 -N "" -f "$door/host_key" </dev/null &&
        printf '%s\n' 'Port 2222' 'ListenAddress 127.0.0.1' "HostKey $door/host_key" "PidFile $door/sshd.pid" "AuthorizedKeysFile $door/authorized_keys" \
            "AllowUsers $guest" 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'UsePAM no' "SetEnv PATH=$kept/bin:$kept/node/bin:$system" |
        sudo -n tee "$door/sshd_config" >/dev/null &&
        printf '{"vm":{"mode":"remote","remote":{"ssh":"%s@localhost","port":2222,"identity":"%s"}}}\n' "$guest" "$test_home/guest-key" |
        sudo -n tee "$door/vm.json" >/dev/null &&
        sudo -n chmod 644 "$door/authorized_keys" "$door/vm.json" && sudo -n mkdir -p /run/sshd &&
        sudo -n "$sshd" -f "$door/sshd_config" </dev/null >>"$own/sshd.log" 2>&1 || return 1
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        [ ! -f "$door/sshd.pid" ] || return 0
        sleep 0.5
    done
    : >"$HOME/.offbox-unclean"
    tainted=1
    echo "offbox-guest: the guest's ssh server left no pid file and cannot be stopped, so the machine is marked as not clean" >&2
    return 1
}
# shellcheck disable=SC2329
drop_guest() {
    local stopped=0
    [ -n "$guest" ] || return 0
    if [ -f "$door/sshd.pid" ]; then
        sudo -n pkill -F "$door/sshd.pid" </dev/null >/dev/null 2>&1
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            [ -f "$door/sshd.pid" ] || break
            sleep 0.5
        done
        [ ! -f "$door/sshd.pid" ] || stopped=1
    fi
    local user=$guest uid=$guest_uid test_home linger="${linger%/*}/$guest" kept="$kept-guest"
    test_home=$(getent passwd "$user" | cut -d: -f6)
    test_home=${test_home:-/home/$user}
    clean_up && [ "$stopped" = 0 ]
}
# shellcheck disable=SC2329
unclean() {
    fresh=""
    : >"$HOME/.offbox-unclean"
    if [ -e "$HOME/.offbox-unclean" ]; then echo "offbox-guest: $1, so the machine is marked as not clean" >&2; else echo "offbox-guest: $1, and the machine cannot be marked as not clean" >&2; fi
    [ "$rc" != 0 ] || rc=91
}
# shellcheck disable=SC2329
finish() {
    local rc=$? fresh=""
    trap '' HUP INT TERM PIPE
    trap - EXIT
    # shellcheck disable=SC2046
    kill $(jobs -p) 2>/dev/null
    sudo -n rm -rf "${own:?}/measure"
    rm -f "${own:?}/models.tar"
    (set -C && : >"$HOME/.offbox-unclean") 2>/dev/null && fresh=1
    drop_guest || unclean "cannot remove the guest"
    [ -z "$tainted" ] || { fresh="" && [ "$rc" != 0 ]; } || rc=91
    clean_up || unclean "cannot remove everything of $user"
    if [ -n "$fresh" ] && ! rm -f "$HOME/.offbox-unclean"; then
        echo "offbox-guest: cannot take the mark away, so the machine stays marked as not clean" >&2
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

rented=/etc/himmel-rented-machine
sudo -n install -m 644 /dev/null "$rented" </dev/null || die "cannot mark the machine as rented"

run="$test_home/himmel-offbox/run"
co="$run/himmel" anchor="$kept/anchor" result="$run/result" locks="$run/locks"
mkdir "$own/logs" "$own/frame" "$own/groups" "$own/measure" && cd / || die "cannot make the work folders"
plain() { sudo -n -H -u "$user" env -i PATH="$system" HOME="$test_home" LANG=C.UTF-8 "$@"; }
system_bin=/usr/local/bin
enter=(sudo -n unshare --mount --propagation private -- bash -c 'mount -t overlay overlay -o "lowerdir=$1:$2" "$2" || exit 90; shift 2; exec "$@"' _ "$kept/front" "$system_bin" "$(command -v sudo)" -n -H -u "$user")
as_test() {
    "${enter[@]}" env -i PATH="$kept/bin:$kept/node/bin:$system" HOME="$run/home" TMPDIR="$run/tmp" HIMMEL_TMP_ROOT="$run/tmp" GOMODCACHE="$kept/bin/gomod" GOTOOLCHAIN=local USER="$user" LANG=C.UTF-8 \
        bash -c 'umask 022 && cd "$1" && shift && exec "$@"' _ "$co" "$@"
}
names() { awk -F '\t' -v kind="$1" '$1 == kind {print $2}' "$own/jobs"; }
names shell >"$own/list" && names daily >"$own/daily" && awk -F '\t' '$1 == "js"' "$own/jobs" >"$own/js" || die "cannot read the jobs"
[ -f "$own/at-github" ] || : >"$own/at-github" || die "cannot write a list"
cpus=$(nproc)
[ "$suite_jobs" -le "$cpus" ] || suite_jobs=$cpus
[ "$js_jobs" -le "$cpus" ] || js_jobs=$cpus
handed=(setup pins tree.pack guest.sh list daily)
if [ -f "$own/deny" ]; then
    handed+=(deny)
    caps+=("SUITE_PARALLEL_DENY=$test_home/payload/deny")
fi
tar -C "$own" -cf - "${handed[@]}" |
    plain bash -c 'umask 022 && mkdir "$HOME/payload" && cd "$HOME/payload" && tar -xf - && mv setup meta' || die "cannot hand over the files"
plain bash -c 'umask 022 && cd "$HOME/payload" && exec bash guest.sh' </dev/null >"$own/setup.log" &
wait "$!" || exit 90

timed_jobs() {
    [ ! -d "$spool" ] || sudo -n find "$spool" -xdev -ignore_readdir_race -uid "$uid" -print "$@" || return 1
    [ ! -e "$linger" ] || echo "$linger"
}
end_all() {
    local found="" left clear=0 had
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        had=$found
        found+=$(timed_jobs -delete)
        [ "$found" = "$had" ] || clear=0
        sudo -n rm -f "$linger"
        sudo -n pkill -KILL -u "$uid" >/dev/null 2>&1
        if no_process && left=$(timed_jobs) && [ -z "$left" ]; then
            clear=$((clear + 1))
            [ "$clear" = 1 ] || return 0
        else
            found+=${left:-}
            clear=0
        fi
        sleep 1
    done
    die "a process or a timed job of the suites cannot be ended"
}
end_all
cat >"$own/ended.mjs" <<'REPORTER' || die "cannot write the reporter"
export default async function* ended(source) {
    for await (const event of source) {
        if (event.type === 'test:summary' && event.data.file) yield `\nOFFBOX-NODE ended ${event.data.file}\n`;
    }
}
REPORTER
cat >"$own/folder.py" <<'FOLDER' || die "cannot write the look at the programs"
import hashlib
import os
import stat
import sys


def entries(folder, names):
    for name in sorted(names):
        path = os.path.join(folder, name)
        info = os.lstat(path)
        yield path, info
        if stat.S_ISDIR(info.st_mode):
            yield from entries(path, os.listdir(path))


def row(path, info, root, source):
    mode = stat.S_IMODE(info.st_mode)
    owner = (info.st_uid, info.st_gid)
    if source:
        mode = 0o755 if stat.S_ISDIR(info.st_mode) or mode & 0o111 else 0o644
        owner = (os.getuid(), os.getgid())
    if stat.S_ISDIR(info.st_mode):
        kind, facts = "folder", [b"%o" % mode]
    elif stat.S_ISREG(info.st_mode):
        with open(path, "rb") as f:
            kind, facts = "file", [b"%o" % mode, b"%d" % info.st_size, hashlib.file_digest(f, "sha256").hexdigest().encode()]
    elif stat.S_ISLNK(info.st_mode):
        kind, facts = "link", [os.readlink(path)]
    else:
        refuse(path, "is no file, folder or link")
    return b"\t".join([os.path.relpath(path, root), kind.encode(), b"%d:%d" % owner, *facts]) + b"\0"


def way(link):
    """Every place on the way of a link, each step taken from a folder without links in its path."""
    at, steps, links = os.path.dirname(link), [os.path.basename(link)], 0
    while steps:
        step = steps.pop(0)
        if step in (b"", b"."):
            continue
        if step == b"..":
            at = os.path.dirname(at)
            continue
        place = os.path.join(at, step)
        yield place
        try:
            text = os.readlink(place) if stat.S_ISLNK(os.lstat(place).st_mode) else None
        except (FileNotFoundError, NotADirectoryError):
            text = None
        if text is None:
            at = place
            continue
        links += 1
        if links > 40:
            refuse(link, "is a link that leads on over more than 40 links")
        steps = text.split(b"/") + steps
        if text.startswith(b"/"):
            at = b"/"


def inside(place, folder):
    return place == folder or place.startswith(folder + b"/")


def refuse(path, why):
    print(f"{os.fsdecode(path)!r} {why}", file=sys.stderr)
    sys.exit(3)


def main(verb, root, *rest):
    root = os.path.realpath(root)
    if verb == b"list":
        rows = [row(path, info, root, bool(rest)) for path, info in entries(root, rest or os.listdir(root))]
        sys.stdout.buffer.write(b"".join(sorted(rows)))
    elif verb == b"links":
        refused = {*rest, *map(os.path.realpath, rest)}
        for path, info in entries(root, os.listdir(root)):
            for place in way(path) if stat.S_ISLNK(info.st_mode) else ():
                if not inside(place, root) and any(inside(place, folder) for folder in refused):
                    refuse(path, f"is a link that leads through {os.fsdecode(place)!r}")
    else:
        sys.exit("usage: folder.py list <root> [name...] | links <root> <refused place...>")


main(*map(os.fsencode, sys.argv[1:]))
FOLDER
look() {
    local to=$1 said
    shift
    said=$(sudo -n python3 -I "$own/folder.py" "$@" 2>&1 >"$own/$to" </dev/null) || die "the folder of the programs is refused: ${said##*$'\n'}"
}
programs=(anchor bin node)
! grep -q $'^java\t' "$own/pins" || programs+=(java tla)
look sources list "$run" "${programs[@]}"
sudo -n mkdir -m 755 "$kept" && plain tar -C "$run" -cf - "${programs[@]}" </dev/null | sudo -n tar -C "$kept" -xpf - --no-same-owner &&
    sudo -n chmod -R a-st,u=rwX,go=rX "$kept" || die "cannot copy the programs"
look copy list "$kept"
if ! cmp -s "$own/sources" "$own/copy"; then
    differs=$(comm -z -3 "$own/sources" "$own/copy" | tr '\0\n' '\n ' | sed -n '1{s/^\t//;p;}')
    die "the folder of the programs is refused: its copy differs from the source at ${differs%%$'\t'*}"
fi
look ways links "$kept" "$test_home" "${shared[@]}" /proc
[ ! -L "$kept/bin" ] && [ ! -L "$kept/bin/goroot" ] && [ ! -L "$kept/bin/goroot/go.env" ] || die "the folder of the programs is refused: Go's settings are a link"
sed "s|^GOMODCACHE=.*|GOMODCACHE=$kept/bin/gomod|" "$kept/bin/goroot/go.env" >"$own/go.env" && sudo -n install -m 644 "$own/go.env" "$kept/bin/goroot/go.env" ||
    die "cannot point Go at the kept module cache"
sudo -n install -m 644 "$own/ended.mjs" "$kept/ended.mjs" && sudo -n install -m 644 "$own/checkout.sh" "$kept/checkout.sh" && plain rm -rf "${programs[@]/#/$run/}" </dev/null ||
    die "cannot set up the folder of the programs"
sudo -n mkdir -m 755 "$kept/front" && sudo -n ln -s "$kept"/bin/* "$kept"/node/bin/* "$kept/front/" || die "cannot put the programs on the system path"

missing=$(as_test bash -c 'for tool in "$@"; do command -v "$tool" >/dev/null || printf " %s" "$tool"; done
python3 -I -c "import yaml" 2>/dev/null || printf " python3-yaml" # prim-ok: the names of tools, no lock is taken' _ \
    at awk base64 bash bison bun bwrap claude column crontab curl expect ffmpeg file find fish flock gawk gcc getent git gitleaks go gofmt gzip hexdump install ip jq killall less \
    lsof make mkfifo nc node patch pgrep ping pkill pre-commit ps python python3 rsync ruff sed setsid sha256sum shellcheck shfmt socat sqlite3 ssh ssh-keygen sudo tar timeout tmux tree unzip uv \
    wget xxd xz zip zsh zstd </dev/null) || die "cannot look for the tools"
[ -z "$missing" ] || unfit "the machine has no$missing"

measured_git() {
    sudo -n env -i PATH="$system" HOME="$own/measure" GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 GIT_DIR="$own/measure/git" GIT_WORK_TREE="$co" GIT_INDEX_FILE="$own/measure/$1" \
        bash -c 'cd "$GIT_WORK_TREE" && "$@"' _ "${@:2}" </dev/null
}
tree_on_disk() {
    measured_git "$1" bash -c 'git update-index -z --index-info <"$HOME/entries" && git add -A && git write-tree --missing-ok' 2>/dev/null
}
git init -q --bare "$own/measure/git" && plain git -C "$co" ls-tree -r -z --full-tree "$commit" </dev/null >"$own/measure/entries" &&
    before=$(tree_on_disk before) || die "cannot measure the checkout before the suites"
[ "$before" = "$tree" ] || die "the checkout is not the head's tree"

(
    exec </dev/null >/dev/null 2>&1
    sleep "$((limit > SECONDS ? limit - SECONDS : 0))" && : >"$own/over"
    for log in "$own"/logs/*.log; do
        [ ! -f "$log" ] || [ -e "${log%.log}.job" ] || printf '\nOFFBOX-OVER %s\n' "$nonce" >>"$log"
    done
    while :; do
        sudo -n pkill -KILL -u "$uid"
        sleep 1
    done
) &
clock=$!

pack() { gzip -c | base64 | tr -d '\n' >"$own/frame/data"; }
replay_job() {
    local why="" models="$run/models" made="$run/replay-out" main file rc=0
    main=$(sed -n 's/^anchor=//p' "$own/setup") && : >"$own/replay.json" && : >"$own/replay.err" && : >"$own/replay.files" || die "cannot prepare the replay"
    if ! as_test timeout 20 bwrap --ro-bind / / --dev /dev --unshare-net --die-with-parent -- bash -c '! (exec 3<>/dev/tcp/1.1.1.1/53)' </dev/null >/dev/null 2>&1; then
        why="no box without a network can be made on this machine"
    elif ! { plain mkdir "$models" </dev/null && plain tar -C "$models" -xf - <"$own/models.tar"; }; then
        why="the model files cannot be handed over"
    else
        as_test env JAVA="$kept/java/bin/java" TLA2TOOLS="$kept/tla/tla2tools.jar" HIMMEL_SUITE_SEMAPHORE_DIR="$locks/slots" \
            timeout -k 10 1020 node "$anchor/scripts/qa/qa-model-replay.mjs" --base "$base" --head "$commit" --repo "$co" --bucket "$models" \
            --out "$made" --budget-s 900 --anchor "$main" --require-box --json </dev/null >"$own/replay.json" 2>"$own/replay.err"
        rc=$?
        end_all
        why=$(tail -n 1 "$own/replay.err" | tr -cd '[:print:]' | cut -c1-600)
        [ -n "$why" ] || why="the replay ended with exit $rc"
        while IFS= read -r -d '' file; do
            plain head -c 10000000 "$file" </dev/null | pack && jq -cn --arg name "${file#"$made"/}" --rawfile data "$own/frame/data" '{($name): $data}' >>"$own/replay.files" || die "cannot collect the replay"
        done < <(plain find "$made" -mindepth 2 -maxdepth 2 -type f -print0 </dev/null 2>/dev/null)
    fi
    end_all
    sudo -n rm -rf "${models:?}" "${made:?}" "${run:?}/tmp" && plain mkdir "$run/tmp" </dev/null && rm -f "${own:?}/models.tar" || die "cannot delete the model files"
    pack <"$own/replay.json" && jq -cn --rawfile answer "$own/frame/data" --arg error "$why" --slurpfile files "$own/replay.files" \
        '{answer: $answer, error: $error, files: ($files | add // {})}' >"$own/frame/replay" || die "cannot keep the answer of the replay"
}
: >"$own/frame/replay" || die "cannot write the result"
[ -z "$(names replay)" ] || replay_job

guard() { as_test bash "$kept/checkout.sh" "$1" "$co" "$commit" </dev/null; }

jobs=0 one_at_a_time=0
job() {
    local n=$1 kind=$2 name=$3 log="$own/logs/$1.log" pipe="$own/logs/$1.pipe" reader rc wrote
    shift 3
    [ ! -e "$own/over" ] && [ ! -e "$own/broken" ] && [ ! -e "$own/stopped" ] || return 0
    rm -f "$pipe" && mkfifo -m 622 "$pipe" || return 1
    printf 'OFFBOX-LOG %s %s %s %s\n' "$nonce" "$head" "$kind" "$name" >"$log"
    cat <"$pipe" >>"$log" &
    reader=$!
    local input=/dev/null
    case "$kind" in
        shell) input="$own/list" ;;
        daily) input="$own/daily" ;;
    esac
    as_test "$@" <"$input" >"$pipe" 2>&1 &
    wait "$!"
    rc=$?
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        kill -0 "$reader" 2>/dev/null || break
        sleep 0.1
    done
    kill "$reader" 2>/dev/null
    wait "$reader" 2>/dev/null
    if [ "$one_at_a_time" = 1 ]; then
        end_all
        if ! wrote=$(guard check) && [ ! -e "$own/over" ]; then
            guard restore >/dev/null || [ -e "$own/over" ] || : >"$own/broken"
            printf '%s\n' "$wrote" >>"$own/rewrote"
            printf '\nthis test wrote into the checkout, so its result is void: %s\n' "$(head -n 20 <<<"$wrote" | paste -sd ' ' -)" >>"$log"
            [ "$rc" != 0 ] || rc=125
        fi
    fi
    [ "$rc" != 0 ] || [ ! -e "$own/logs/$n.was-red" ] || printf '\nthis test was red beside a writer, and is green on its run again: %s\n' "$name" >>"$log"
    [ -e "$own/over" ] || printf '\nOFFBOX-END %s %s\n' "$nonce" "$rc" >>"$log"
    printf '%s\t%s\n' "$kind" "$name" >"$own/logs/$n.job"
}

shell_unseen=0
batch() {
    local kind=$1 name=$2 list=$3 mode=$4 prefix=$5
    [ -s "$own/$list" ] || return 0
    [ "$(as_test bash -c 'ulimit -f 64 && . scripts/lib/suite-bwrap.sh && suite_bwrap_decide /dev/null/offbox' </dev/null 2>>"$own/probe.log")" = bwrap ] || suite_jobs=1
    { echo 'mode impacted'; cat "$own/$list" "$own/at-github" | sed 's/^/suite /'; } >"$own/beside" && sudo -n install -m 644 "$own/beside" "$kept/bin/keep-floor-list" || die "cannot write the list of the suites that run together"
    jobs=$((jobs + 1))
    job "$jobs" "$kind" "$name" env HOME="$test_home" TMPDIR="$test_home/himmel_tmp" HIMMEL_TMP_ROOT="$test_home/himmel_tmp" \
        SUITE_TIER_MODE="$mode" KEEP_FLOOR_GROUP2=names KEEP_FLOOR_MANIFEST="$kept/bin/keep-floor-list" SUITE_MANIFEST="$result/${prefix}manifest" FAIL_LOG_DIR="$result/${prefix}fail-logs" \
        SUITE_LOCK_WAIT=60 SUITE_LOCK_DIR="$locks/scan" SUITE_HOST_LOCK="$locks/host" SUITE_CHECKOUT_GUARD="$kept/checkout.sh" \
        HIMMEL_REQUIRE_SHFMT=1 SUITE_RUN_BUDGET="$budget" ${caps[@]+"${caps[@]}"} SUITE_JOBS="$suite_jobs" bash -c '
bash scripts/ci/run-shell-tests.sh --only-list "$1" . </dev/null && exit 0
rc=$?
while IFS= read -r suite; do
    safe=${suite//_/_u}
    safe=${safe//\//_s}
    for file in "$FAIL_LOG_DIR/$safe.first.log" "$FAIL_LOG_DIR/$safe.log"; do
        [ -f "$file" ] && [ ! -L "$file" ] || continue
        printf "\n    | %s (%s)\n" "$suite" "${file##*/}"
        sed "s/^/    | /" "$file"
    done
done
exit "$rc"' _ "$test_home/payload/$list"
    end_all
    guard check >/dev/null || { [ -e "$own/over" ] && shell_unseen=1; } || : >"$own/broken"
    ! grep -aqs '^run-shell-tests.sh: .* refusing to run \(more \)\{0,1\}suites$' "$own/logs/$jobs.log" || : >"$own/stopped"
}
if [ -s "$own/list" ] || [ -s "$own/daily" ]; then
    plain install -d -m 700 "$test_home/himmel_tmp" </dev/null || die "cannot make the shell scratch directory"
fi
if [ -n "$(names lint)" ]; then
    jobs=$((jobs + 1))
    job "$jobs" lint "$(names lint)" timeout -k 5 60 bash -c '
main=$2 commit=$3
work=$TMPDIR/lint && mkdir -p "$work" && git clone -q --shared --no-checkout . "$work/merged" && cd "$work/merged" &&
    printf "%s\n" "$1/.git/objects" >>.git/objects/info/alternates || exit 2
git checkout -q --detach "$main" && git -c user.name=offbox -c user.email=offbox@localhost merge -q --no-ff -m offbox "$commit" ||
    { echo "the change cannot be merged with main at ${main:0:12}"; exit 2; }
pin=$(awk "/repo:.*shellcheck-py/ {f=1; next} f && /rev:/ {sub(/^.*rev:[ ]*v?/, \"\"); print; exit}" .pre-commit-config.yaml)
shellcheck --version | grep -qxF "version: ${pin%.*}" || { echo "the machine has another ShellCheck than the pinned ${pin:-?}"; exit 2; }
git show HEAD^1:scripts/ci/lint-changed.sh >"$work/lint-changed.sh" || exit 2
exec bash "$work/lint-changed.sh" "$work/scratch" HEAD^1' _ "$anchor" "$(sed -n 's/^main=//p' "$own/setup")" "$commit"
    end_all
fi
if grep -q '^marketplace/plugins/obsidian-triage/' "$own/list" "$own/daily"; then
    in_time() { [ "$SECONDS" -lt "$limit" ] && [ ! -e "$own/over" ]; }
    if ! in_time || ! as_test bash marketplace/plugins/obsidian-triage/tools/ensure-deps.sh </dev/null >/dev/null 2>&1 || ! in_time; then
        die "cannot install the packages of marketplace/plugins/obsidian-triage/tools"
    fi
    end_all
fi
if [ "$place" = boat ] && awk -F '\t' -v suite="$guest_suite" '$2 == suite {found = 1} END {exit !found}' "$own/js"; then
    if make_guest; then vm_config="$door/vm.json"; else echo "offbox-guest: no guest for $guest_suite" >&2; fi
fi
batch shell batch list all ""
batch daily daily daily daily daily-

unbuilt=" "
build_for() {
    grep -Fq $'\t'"$1"$'\t' "$own/js" || return 0
    [ ! -e "$own/over" ] && [ ! -e "$own/broken" ] && [ ! -e "$own/stopped" ] || return 0
    as_test bash -c 'cd "$1" && npm ci --ignore-scripts --no-audit --no-fund && npm run build --ignore-scripts' _ "$2" </dev/null >/dev/null 2>&1 && return 0
    [ ! -e "$own/over" ] || return 0
    echo "offbox-guest: cannot build $2 for $1" >&2
    unbuilt+="$1 "
    end_all
    guard check >/dev/null || guard restore >/dev/null || [ -e "$own/over" ] || : >"$own/broken"
}
build_for scripts/bitbucket/src/env.test.ts scripts/bitbucket
build_for scripts/handover/chief-kit/readiness-tools.test.mjs scripts/jira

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
        [ -f "$group" ] || continue
        claim_file "$group.taken"
        case $? in 0) ;; 1) continue ;; *) die "a test group cannot be claimed" ;; esac
        while IFS=$'\t' read -r n sign suite; do
            options=()
            [ "$sign" != node ] || options=(NODE_OPTIONS="$reporters" HIMMEL_OFFBOX_NODE_REPORTER="$kept/ended.mjs")
            [ "$suite" != "$guest_suite" ] || [ -z "$vm_config" ] || options=(HIMMEL_VM_MODE_CONFIG="$vm_config")
            if [[ "$unbuilt" == *" $suite "* ]]; then
                job "$n" js "$suite" bash -c 'echo "the package of this test cannot be built on this machine"; exit 125'
            else
                job "$n" js "$suite" env HIMMEL_REPO="$co" HIMMEL_TMP_ROOT="$test_home/himmel_tmp" ${options[@]+"${options[@]}"} bash "$anchor/scripts/cr/pr-check-offbox-nonshell.sh" --uncut "$suite"
            fi
        done <"$group"
    done
    return 0
}
wave() {
    local i failed=0
    local -a lanes=()
    for ((i = 0; i < $1; i++)); do
        lane &
        lanes+=("$!")
    done
    for i in "${lanes[@]}"; do wait "$i" || failed=1; done
    end_all
    [ "$failed" = 0 ] || exit 1
}
withdraw_js() {
    local file
    for file in "$own"/logs/*.job; do
        grep -q $'^js\t' "$file" || continue
        grep -qx "OFFBOX-END $nonce 0" "${file%.job}.log" || : >"${file%.job}.was-red"
        rm -f "$file"
    done
}
js_unseen=1
[ "$js_jobs" != 1 ] || one_at_a_time=1 js_unseen=0
wave "$js_jobs"
one_at_a_time=1
if [ -e "$own/broken" ]; then :
elif js_wrote=$(guard check); then js_unseen=0
elif [ ! -e "$own/over" ]; then
    withdraw_js
    js_unseen=0
    if guard restore >/dev/null && [ -n "$js_wrote" ]; then
        echo "offbox-guest: a test wrote into the checkout, so these tests run again one at a time" >&2
        rm -f "$own"/groups/*.taken || die "cannot free the test groups"
        wave 1
        [ -e "$own/over" ] || while IFS= read -r path; do
            grep -qxF -e "$path" "$own/rewrote" 2>/dev/null || echo 'a write no test repeated alone' >"$own/broken"
        done <<<"$js_wrote"
    elif [ ! -e "$own/over" ]; then
        : >"$own/broken"
    fi
fi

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
if [ -e "$own/over" ] && [ ! -e "$own/broken" ] && ! guard check >/dev/null; then
    [ "$js_unseen" = 0 ] || withdraw_js
    [ "$shell_unseen" = 0 ] && guard restore >/dev/null || : >"$own/broken"
fi
left="" after=none
left=$(sudo -n test ! -L "$co" && sudo -n find "$co" -mindepth 2 -name .git -print -quit) || left="?"
[ -n "$left" ] || after=$(tree_on_disk after) || after=none
if [[ "$after" =~ ^[0-9a-f]{40}$ ]]; then
    measured_git after git diff --name-only --no-renames -z "$before" "$after" |
        jq -Rs 'split("\u0000") | map(select(. != "")) | .[:20]' >"$own/frame/changed" || die "cannot compare the checkout"
else
    jq -cn --arg left "${left#"$co"/}" '[if $left == "" or $left == "?" then "it can no longer be read" else "a test left a repository there: " + $left end]' >"$own/frame/changed" || die "cannot name the change"
fi
if [ -e "$own/broken" ]; then
    after=none
    [ "$(cat "$own/frame/changed")" != '[]' ] ||
        jq -cn --arg why "$(cat "$own/broken")" '[if $why == "" then "it could not be put back" else $why end]' >"$own/frame/changed" || die "cannot name the change"
fi

file_row() {
    plain bash -c '[ -f "$1" ] && [ ! -L "$1" ]' _ "$2" </dev/null || return 0
    plain head -c 10000000 "$2" </dev/null | pack && jq -cn --arg key "$1" --rawfile data "$own/frame/data" '{($key): $data}' >>"$own/frame/files"
}
: >"$own/frame/files" && : >"$own/frame/jobs" || die "cannot write the result"
file_row manifest "$result/manifest" && file_row skips "$result/fail-logs/skip-passes.txt" &&
    file_row daily-manifest "$result/daily-manifest" && file_row daily-skips "$result/daily-fail-logs/skip-passes.txt" || die "cannot collect the result"
for ((i = 1; i <= jobs; i++)); do
    [ -f "$own/logs/$i.job" ] || continue
    IFS=$'\t' read -r kind name <"$own/logs/$i.job" && pack <"$own/logs/$i.log" &&
        jq -cn --arg kind "$kind" --arg name "$name" --rawfile log "$own/frame/data" '{kind: $kind, name: $name, log: $log}' >>"$own/frame/jobs" || die "cannot collect the logs"
done
cut=false
[ ! -e "$own/over" ] || cut=true
printf '%s' "$nonce" >"$own/frame/nonce"
jq -cn --rawfile nonce "$own/frame/nonce" --argjson cut "$cut" --arg before "$before" --arg after "$after" --slurpfile changed "$own/frame/changed" \
    --slurpfile jobs "$own/frame/jobs" --slurpfile files "$own/frame/files" --slurpfile replay "$own/frame/replay" \
    '{nonce: $nonce, cut: $cut, before: $before, after: $after, changed: $changed[0], jobs: $jobs, files: ($files | add // {})} + (if $replay == [] then {} else {replay: $replay[0]} end)' |
    base64 | tr -d '\n' >"$own/frame/frame" || die "cannot build the result"
printf 'OFFBOX1 %s %s\n' "$(sha256sum <"$own/frame/frame" | cut -d ' ' -f 1)" "$(cat "$own/frame/frame")" || die "cannot print the result"
