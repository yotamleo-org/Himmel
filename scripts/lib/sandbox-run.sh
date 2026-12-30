#!/usr/bin/env bash
# containment for hook classification, never destructive exec mode.
# Linux namespaces or Darwin sandbox-exec; missing confinement fails closed.
# Usage: sandbox-run.sh [--canary ABSENT_PATH] [--read-only INPUT]... -- CMD [ARG...]
#        sandbox-run.sh --write-mask-list FILE   (Linux: walk once, write a reusable list)
# SANDBOX_RUN_MASK_LIST=FILE reuses that list when it validates.
# Linux binds the runtime and the checkout (a socket, FIFO or device under either is masked
# with a null overlay) plus socket-free --read-only inputs, and bounds HOME/tmp in tmpfs.
# Darwin confines writes to private scratch; outputs use stdout/stderr only.
set -uo pipefail

setup_marker=''
closed_fds_exec() (
    [ -z "$setup_marker" ] || exec 2>&4
    [ -d /dev/fd ] && [ -r /dev/fd ] || { printf 'sandbox-run: /dev/fd is unreadable; cannot close caller descriptors\n' >&2; exit 125; }
    for fd in /dev/fd/*; do
        fd=${fd##*/}
        case "$fd" in
            0|1|2) continue ;;
            ''|*[!0-9]*) printf 'sandbox-run: unexpected /dev/fd entry: %s\n' "$fd" >&2; exit 125 ;;
        esac
        eval "exec ${fd}>&-" || { printf 'sandbox-run: cannot close caller descriptor %s\n' "$fd" >&2; exit 125; }
    done
    if [ -n "$setup_marker" ]; then
        printf '%s\n' "$BASHPID" > "$setup_marker.pid" || { printf 'sandbox-run: cannot write the launch pid\n' >&2; exit 125; }
        exec 3> "$setup_marker" || { printf 'sandbox-run: cannot open the setup marker\n' >&2; exit 125; }
    fi
    exec "$@"
)

platform=$(uname -s) || { printf 'sandbox-run: uname failed\n' >&2; exit 125; }
case "$platform" in
    Darwin)
        sandbox_exec=$(command -v sandbox-exec) || {
            printf 'sandbox-run: sandbox-exec is required; refusing unsandboxed execution\n' >&2
            exit 125
        }
        ;;
    Linux)
        if ! command -v bwrap >/dev/null 2>&1; then
            printf 'sandbox-run: bwrap is required; refusing unsandboxed execution\n' >&2
            exit 125
        fi
        if ! command -v prlimit >/dev/null 2>&1; then
            printf 'sandbox-run: prlimit is required; refusing unsandboxed execution\n' >&2
            exit 125
        fi
        ;;
    *) printf 'sandbox-run: Linux or Darwin confinement is required\n' >&2; exit 125 ;;
esac
ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)" || { printf 'sandbox-run: cannot resolve the checkout root\n' >&2; exit 125; }
canary=''
write_mask=''
inputs=("$ROOT")
while [ "$#" -gt 0 ]; do
    case "$1" in
        --canary)
            canary="${2:-}"
            case "$canary" in /*) ;; *) printf 'sandbox-run: canary must be an absolute absent path\n' >&2; exit 125 ;; esac
            [ "$#" -ge 2 ] || { printf 'sandbox-run: --canary needs a path\n' >&2; exit 125; }
            shift 2 ;;
        --read-only)
            [ "$#" -ge 2 ] || { printf 'sandbox-run: --read-only needs a path\n' >&2; exit 125; }
            if [ "$platform" = Darwin ]; then
                input=$(python3 -I -c 'import os,sys; p=os.path.realpath(sys.argv[1]); assert os.path.exists(p); print(p)' "$2") || { printf 'sandbox-run: input does not exist: %s\n' "$2" >&2; exit 125; }
            else
                # prim-ok: realpath -e resolves a file or a directory; canon_path cd's into its argument and fails for a file input
                input=$(realpath -e -- "$2") || { printf 'sandbox-run: input does not exist: %s\n' "$2" >&2; exit 125; }
            fi
            case "$input" in
                /|/tmp|/var|/var/tmp|/home|/run|/run/*|/var/run|/var/run/*|/proc|/proc/*|/dev|/dev/*|/etc|/usr|/bin|/sbin|/lib|/lib64|/sandbox|/sandbox/*)
                    printf 'sandbox-run: refusing broad or namespace input: %s\n' "$input" >&2; exit 125 ;;
            esac
            inputs+=("$input")
            shift 2 ;;
        --write-mask-list)
            [ "$#" -ge 2 ] || { printf 'sandbox-run: --write-mask-list needs a file\n' >&2; exit 125; }
            write_mask="$2"
            shift 2 ;;
        --) shift; break ;;
        *) printf 'sandbox-run: unknown option: %s\n' "$1" >&2; exit 125 ;;
    esac
done
if [ "$#" -eq 0 ] && [ -z "$write_mask" ]; then
    printf 'usage: sandbox-run.sh [--canary ABSENT_PATH] [--read-only INPUT]... -- COMMAND [ARG...]\n' >&2
    exit 125
fi

# prim-ok: a 0700 mktemp dir under TMPDIR (unset: the system default) that the EXIT trap removes; this tool sources no lib and keeps its exit-125 contract
if [ -n "${TMPDIR:-}" ]; then scratch_root=$(mktemp -d "${TMPDIR%/}/himmel-sandbox.XXXXXX"); else scratch_root=$(mktemp -d -t himmel-sandbox.XXXXXX); fi || { printf 'sandbox-run: cannot create the scratch directory under TMPDIR\n' >&2; exit 125; }
trap 'rm -rf "$scratch_root"' EXIT

find_tolerant() {
    local out=$1 what=$2 errf="$scratch_root/find-err" rc=0
    shift 2
    LC_ALL=C find "$@" > "$out" 2> "$errf" || rc=$?
    [ "$rc" -eq 0 ] && return 0
    if [ "$rc" -eq 1 ] && [ -s "$errf" ]; then
        grep -qvE ': No such file or directory$' "$errf"
        [ "$?" -eq 1 ] && return 0
    fi
    printf 'sandbox-run: %s failed (find exit %s): %s\n' "$what" "$rc" "$(head -c 400 "$errf")" >&2
    return 1
}
first_special() {
    local list="$scratch_root/special-first"
    find_tolerant "$list" "special-file scan of $1" "$1" ! -type f ! -type d ! -type l -print -quit || return 1
    IFS= read -r special < "$list" || special=''
    return 0
}
canary="${canary:-$scratch_root/canary}"
if [ -e "$canary" ] || [ -L "$canary" ]; then
    printf 'sandbox-run: canary already exists; refusing replay\n' >&2
    exit 125
fi

if [ "$platform" = Darwin ]; then
    [ -z "$write_mask" ] || { printf 'sandbox-run: --write-mask-list is Linux only\n' >&2; exit 125; }
    for input in "${inputs[@]}"; do
        first_special "$input" || exit 125
        if [ -n "$special" ]; then
            printf 'sandbox-run: refusing socket/device/FIFO input: %s\n' "$special" >&2
            exit 125
        fi
    done
    scratch_root=$(cd "$scratch_root" && pwd -P) || { printf 'sandbox-run: cannot resolve the scratch directory\n' >&2; exit 125; }
    writable_root="$scratch_root/work"
    mkdir -p "$writable_root/home" "$writable_root/tmp" || { printf 'sandbox-run: cannot create the scratch home\n' >&2; exit 125; }
    profile="$scratch_root/profile.sb"
    cat > "$profile" <<'PROFILE'
(version 1)
(allow default)
(deny network*)
(deny file-write*)
(allow file-write* (subpath (param "SCRATCH")) (literal "/dev/null"))
(allow file-write* (regex #"^/private/var/tmp(/+sh-thd[-._0-9A-Za-z]*)?$"))
PROFILE
    [ -s "$profile" ] || { printf 'sandbox-run: sandbox-exec profile was not written\n' >&2; exit 125; }
    darwin_env=(/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin LANG=C.UTF-8
        "HOME=$writable_root/home" "TMPDIR=$writable_root/tmp" "SANDBOX_CANARY=$canary")
    if ! closed_fds_exec "${darwin_env[@]}" "$sandbox_exec" -f "$profile" -D "SCRATCH=$writable_root" -- /usr/bin/true; then
        printf 'sandbox-run: sandbox-exec profile unusable; refusing execution\n' >&2
        exit 125
    fi
    closed_fds_exec "${darwin_env[@]}" "$sandbox_exec" -f "$profile" -D "SCRATCH=$writable_root" -- "$@"
    rc=$?
    if [ -e "$canary" ] || [ -L "$canary" ]; then
        printf 'sandbox-run: CANARY CHANGED; replay escaped containment\n' >&2
        exit 125
    fi
    exit "$rc"
fi

runtime=()
runtime_inputs=()
runtime_masks=()
binds=()
for input in /usr /bin /sbin /lib /lib64 /etc; do
    if [ -e "$input" ]; then
        runtime+=(--ro-bind "$input" "$input")
        runtime_inputs+=("$input")
    fi
done
mask_list="$scratch_root/runtime-masks"
walk_masks() {
    find_tolerant "$1" "runtime mask walk" "${runtime_inputs[@]}" \
        \( -type d \( ! -readable -o ! -executable \) -printf 'd\0%p\0' -prune \) \
        -o \( ! -type f ! -type d ! -type l -printf 'f\0%p\0' \)
}
mask_roots="${runtime_inputs[*]}"
mask_roots="${mask_roots// /:}"
mask_fingerprint() {
    # gnu-ok: Linux bwrap path only, Darwin exits above
    find "${runtime_inputs[@]}" -maxdepth 2 -type d -printf '%p\0%m\0%T@\0' 2>/dev/null | sha256sum | cut -d' ' -f1 # gnu-ok: Linux only
}
mask_list_trusted() {
    local f="${SANDBOX_RUN_MASK_LIST:-}" magic epoch huid hroots hfp hcount mode kind path now nul ttl=600
    [ -n "$f" ] && [ -f "$f" ] && [ ! -L "$f" ] || return 1
    [ "$(stat -c %u -- "$f")" = "$(id -u)" ] || return 1 # gnu-ok: Linux only
    mode=$(stat -c %a -- "$f") || return 1 # gnu-ok: Linux only
    [ $((8#$mode & 8#022)) -eq 0 ] || return 1
    read -r magic epoch huid hroots hfp hcount < "$f" || return 1
    [ "$magic" = himmel-mask-list-v1 ] && [ "$huid" = "$(id -u)" ] && [ "$hroots" = "$mask_roots" ] || return 1
    case "$epoch" in ''|*[!0-9]*|????????????*) return 1 ;; esac
    case "$hcount" in ''|*[!0-9]*|????????*) return 1 ;; esac
    now=$(date +%s)
    epoch=$((10#$epoch))
    [ "$epoch" -le "$now" ] && [ $((now - epoch)) -le "$ttl" ] || return 1
    [ "$hfp" = "$(mask_fingerprint)" ] || return 1
    tail -n +2 "$f" > "$mask_list" || return 1
    nul=$(tr -cd '\0' < "$mask_list" | wc -c) || return 1
    [ $((nul)) -eq $((2 * 10#$hcount)) ] || return 1
    while IFS= read -r -d '' kind && IFS= read -r -d '' path; do
        case "$kind" in d|f) ;; *) return 1 ;; esac
        [ -e "$path" ] || [ -L "$path" ] || return 1
    done < "$mask_list"
    return 0
}
if [ -n "$write_mask" ]; then
    build_fp=$(mask_fingerprint)
    walk_masks "$mask_list" || exit 125
    tmp_out=$(mktemp "$write_mask.XXXXXX") || { printf 'sandbox-run: cannot create a file beside %s\n' "$write_mask" >&2; exit 125; }
    chmod 600 "$tmp_out" || { printf 'sandbox-run: cannot chmod %s\n' "$tmp_out" >&2; exit 125; }
    nul=$(tr -cd '\0' < "$mask_list" | wc -c) || { printf 'sandbox-run: cannot count the mask list\n' >&2; exit 125; }
    { printf 'himmel-mask-list-v1 %s %s %s %s %s\n' "$(date +%s)" "$(id -u)" "$mask_roots" "$build_fp" "$((nul / 2))"
      cat "$mask_list"; } > "$tmp_out" || { rm -f "$tmp_out"; printf 'sandbox-run: cannot write %s\n' "$tmp_out" >&2; exit 125; }
    # prim-ok: tmp_out is already a same-directory 0600 mktemp file renamed into place, which is what atomic_write does; this sandbox tool sources no lib and keeps its exit-125 contract
    mv -f "$tmp_out" "$write_mask" || { printf 'sandbox-run: cannot move the mask list to %s\n' "$write_mask" >&2; exit 125; }
    exit 0
fi
if ! mask_list_trusted; then
    walk_masks "$mask_list" || exit 125
fi
while IFS= read -r -d '' kind && IFS= read -r -d '' input; do
    case "$kind" in
        d) runtime_masks+=(--tmpfs "$input" --remount-ro "$input") ;;
        f) runtime_masks+=(--ro-bind /dev/null "$input") ;;
        *) printf 'sandbox-run: corrupt runtime mask list entry kind: %s\n' "$kind" >&2; exit 125 ;;
    esac
done < "$mask_list"
root_specials="$scratch_root/root-specials"
find_tolerant "$root_specials" "special-file scan of $ROOT" "$ROOT" ! -type f ! -type d ! -type l -print0 || exit 125
special_id() {
    stat -c %d:%i:%.9Z -- "$1" 2>/dev/null # gnu-ok: Linux only
}
peer_paths=()
peer_ids=()
while IFS= read -r -d '' special; do
    if [ -e "$special" ] || [ -L "$special" ]; then
        runtime_masks+=(--ro-bind /dev/null "$special")
        peer_paths+=("$special")
        peer_ids+=("$(special_id "$special")")
    fi
done < "$root_specials"
supply_peers() {
    local i path
    while kill -0 "$$" 2>/dev/null; do
        for i in "${!peer_paths[@]}"; do
            path=${peer_paths[$i]}
            if [ -p "$path" ] && [ "$(special_id "$path")" != "${peer_ids[$i]}" ]; then
                dd if="$path" iflag=nonblock,nofollow count=0 status=none 2>/dev/null # gnu-ok: Linux only
            fi
        done
        sleep 0.1
    done
}
for input in "${inputs[@]}"; do
    if [ "$input" != "$ROOT" ]; then
        first_special "$input" || exit 125
        if [ -n "$special" ]; then
            printf 'sandbox-run: refusing socket/device/FIFO input: %s\n' "$special" >&2
            exit 125
        fi
    fi
    binds+=(--ro-bind "$input" "$input")
done

peer_pid=''
if [ "${#peer_paths[@]}" -gt 0 ]; then
    supply_peers </dev/null >/dev/null 2>&1 &
    peer_pid=$!
fi
case "${SANDBOX_RUN_SETUP_SECS:-}" in
    [1-9]|[12][0-9]|30) setup_secs=$SANDBOX_RUN_SETUP_SECS ;;
    *) setup_secs=30 ;;
esac
kill_tree() {
    local child children=()
    kill -STOP "$1" 2>/dev/null
    read -r -a children 2>/dev/null < "/proc/$1/task/$1/children"
    for child in "${children[@]}"; do
        kill_tree "$child"
    done
    kill -KILL "$1" 2>/dev/null
}
end_stuck_setup() {
    local deadline=$((SECONDS + setup_secs))
    while [ "$SECONDS" -le "$deadline" ]; do
        [ ! -s "$setup_marker" ] || return 0
        sleep 0.1
    done
    [ ! -s "$setup_marker" ] && [ -s "$setup_marker.pid" ] || return 0
    : > "$setup_marker.expired"
    kill_tree "$(cat "$setup_marker.pid")"
}
setup_marker="$scratch_root/setup-marker"
end_stuck_setup </dev/null >/dev/null 2>&1 &
watch_pid=$!
exec 4>&2
closed_fds_exec prlimit --as=1073741824 --cpu=60 -- \
    bwrap "${runtime[@]}" --unshare-all --unshare-user --unshare-net \
    --die-with-parent --new-session --cap-drop ALL --disable-userns \
    --proc /proc --remount-ro /proc --dev /dev --remount-ro /dev \
    --size 67108864 --tmpfs /tmp \
    --size 67108864 --tmpfs /sandbox/home \
    --tmpfs /run --remount-ro /run --symlink /run /var/run "${binds[@]}" "${runtime_masks[@]}" \
    --clearenv --setenv PATH /usr/bin:/bin --setenv LANG C.UTF-8 \
    --setenv HOME /sandbox/home --setenv TMPDIR /tmp \
    --setenv SANDBOX_CANARY "$canary" --chdir "$PWD" \
    -- /usr/bin/prlimit --as=1073741824 --cpu=60 --nproc=128 -- /bin/sh -c 'printf . >&3; exec 3>&-; exec "$@"' sh "$@" 2>/dev/null
rc=$?
exec 4>&-
kill "$watch_pid" 2>/dev/null
wait "$watch_pid" 2>/dev/null
if [ -e "$setup_marker.expired" ] && [ ! -s "$setup_marker" ]; then
    printf 'sandbox-run: the sandbox was not set up within %ss; refusing execution\n' "$setup_secs" >&2
    rc=125
fi
if [ -n "$peer_pid" ]; then
    kill "$peer_pid" 2>/dev/null
    wait "$peer_pid" 2>/dev/null
fi
if [ -e "$canary" ] || [ -L "$canary" ]; then
    printf 'sandbox-run: CANARY CHANGED; replay escaped containment\n' >&2
    exit 125
fi
exit "$rc"
