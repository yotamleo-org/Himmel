#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# Usage: builder-vm-loop.sh start --vm <name> --worktree <path> [--target vbox|tart] | sync --session <id> | run --session <id> -- <cmd...> | stop --session <id>
# Exit: run returns the guest command's exact exit code; 2 usage; 3 refused (primary checkout, main branch, bad worktree); 1 other failure.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LEASE="${HIMMEL_BVL_LEASE:-$HERE/vm-lease.sh}"
GEXEC="${HIMMEL_BVL_GUEST_EXEC:-$HERE/guest-exec.sh}"
TART="${HIMMEL_BVL_TART:-tart}"
STATE_DIR="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}/builder-vm-loop"
VMS_JSON="${HIMMEL_BVL_VMS_JSON:-$HERE/../lib/vms.json}"
SSH_KEY="${HIMMEL_VM_AR_SSH_KEY:-$HOME/.ssh/id_ed25519}"

say() { printf 'builder-vm-loop: %s\n' "$*" >&2; }
die() { say "$1"; exit "${2:-1}"; }
usage() {
    say "usage: start --vm <name> --worktree <path> [--target vbox|tart] | sync --session <id> | run --session <id> -- <cmd...> | stop --session <id>"
    exit 2
}

valid_name() { case "$1" in '' | *[!A-Za-z0-9_.-]* | .*) return 1 ;; esac; return 0; }

state_get() { sed -n "s/^  \"$2\": \"\(.*\)\",\{0,1\}\$/\1/p" "$STATE_DIR/$1.json" | head -n 1; }
state_write() {
    printf '{\n  "session": "%s",\n  "vm": "%s",\n  "target": "%s",\n  "worktree": "%s",\n  "lease": "%s",\n  "port": "%s"\n}\n' \
        "$1" "$2" "$3" "$4" "$5" "$6" > "$STATE_DIR/$1.json"
}

g_ssh() {
    local host user
    if [ "$G_TARGET" = tart ]; then
        host="$("$TART" ip "$G_VM" 2>/dev/null)" || { say "tart ip $G_VM failed"; return 1; }
        user="${HIMMEL_BVL_GUEST_USER:-admin}"
        ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
            -o ConnectTimeout=15 -o BatchMode=yes "$user@$host" "$1"
    else
        user="${HIMMEL_BVL_GUEST_USER:-}"
        [ -n "$user" ] || user="$(jq -r --arg v "$G_VM" '.[$v].user // empty' "$VMS_JSON" 2>/dev/null)"
        [ -n "$user" ] || { say "no guest user for $G_VM in $VMS_JSON (set HIMMEL_BVL_GUEST_USER)"; return 1; }
        ssh -i "$SSH_KEY" -p "$G_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
            -o ConnectTimeout=15 -o ServerAliveInterval=30 -o BatchMode=yes "$user@127.0.0.1" "$1"
    fi
}

g_run() {
    if [ "$G_TARGET" = tart ]; then g_ssh "$1"; else bash "$GEXEC" "$G_VM" -- "$1"; fi
}

load_session() {
    G_SESSION="$1"
    valid_name "$G_SESSION" || die "invalid session id '$G_SESSION'" 2
    [ -f "$STATE_DIR/$G_SESSION.json" ] || die "no such session '$G_SESSION'" 1
    G_VM="$(state_get "$G_SESSION" vm)"; G_TARGET="$(state_get "$G_SESSION" target)"
    G_WT="$(state_get "$G_SESSION" worktree)"; G_LEASE="$(state_get "$G_SESSION" lease)"
    G_PORT="$(state_get "$G_SESSION" port)"
    G_DIR="\$HOME/himmel-bvl/$G_SESSION"
    [ -n "$G_VM" ] && [ -n "$G_WT" ] || die "session state for '$G_SESSION' is unreadable" 1
}

secret_path() {
    case "${1##*/}" in
        .env.example) return 1 ;;
        .env | .env.* | .envrc | .npmrc | .netrc | .pypirc | *.local.json) return 0 ;;
    esac
    return 1
}

manifest() {
    local wt="$1" out="$2" p
    git -C "$wt" -c core.quotepath=off ls-files -co --exclude-standard -z > "$out.z" || { rm -f "$out.z"; return 1; }
    tr '\0' '\n' < "$out.z" | while IFS= read -r p; do
        [ -n "$p" ] || continue
        [ -f "$wt/$p" ] || [ -L "$wt/$p" ] || continue
        secret_path "$p" && continue
        printf '%s\n' "$p"
    done > "$out.paths"
    ( cd "$wt" && git hash-object --stdin-paths < "$out.paths" ) > "$out.shas" || { rm -f "$out.z" "$out.paths" "$out.shas"; return 1; }
    paste "$out.shas" "$out.paths" > "$out"
    rm -f "$out.z" "$out.paths" "$out.shas"
}

push_changes() {
    local mode="${1:-delta}" new old changed gone g st rmlist
    new="$STATE_DIR/$G_SESSION.manifest.new"; old="$STATE_DIR/$G_SESSION.manifest"
    changed="$STATE_DIR/$G_SESSION.changed"; gone="$STATE_DIR/$G_SESSION.gone"
    manifest "$G_WT" "$new" || { rm -f "$new"; die "cannot read the worktree files"; }
    if [ "$mode" = full ] || [ ! -f "$old" ]; then : > "$old"; fi
    sort "$old" > "$old.s"; sort "$new" > "$new.s"
    comm -13 "$old.s" "$new.s" | cut -f2- > "$changed"
    cut -f2- "$old" | sort > "$old.p"; cut -f2- "$new" | sort > "$new.p"
    comm -23 "$old.p" "$new.p" > "$gone"
    rm -f "$old.s" "$new.s" "$old.p" "$new.p"
    g_ssh "mkdir -p $G_DIR" || { rm -f "$new" "$changed" "$gone"; die "cannot reach the guest"; }
    if [ -s "$changed" ]; then
        sed 's|^|./|' "$changed" | tr '\n' '\0' | tar -C "$G_WT" --null -T - -cf - | g_ssh "tar -C $G_DIR -xf -"
        st=("${PIPESTATUS[@]}")
        if [ "${st[2]}" -ne 0 ] || [ "${st[3]}" -ne 0 ]; then
            rm -f "$new" "$changed" "$gone"; die "the copy to the guest did not complete"
        fi
    fi
    rmlist=""
    while IFS= read -r g; do
        [ -n "$g" ] || continue
        case "$g" in /* | .. | ../* | */../* | */..) die "refusing to delete '$g' on the guest" ;; esac
        rmlist="$rmlist $(printf '%q' "$g")"
    done < "$gone"
    [ -z "$rmlist" ] || g_ssh "cd $G_DIR && rm -f --$rmlist" >/dev/null 2>&1 || true
    printf 'synced %s changed, %s removed\n' "$(wc -l < "$changed" | tr -d ' ')" "$(wc -l < "$gone" | tr -d ' ')"
    mv -f "$new" "$old" || die "cannot save the manifest"
    rm -f "$changed" "$gone"
}

cmd_start() {
    local vm="" wt="" target=vbox gd cdir branch lease=held port="" session out rc
    while [ $# -gt 0 ]; do
        case "$1" in
            --vm) [ $# -ge 2 ] || usage; vm="$2"; shift 2 ;;
            --worktree) [ $# -ge 2 ] || usage; wt="$2"; shift 2 ;;
            --target) [ $# -ge 2 ] || usage; target="$2"; shift 2 ;;
            *) usage ;;
        esac
    done
    [ -n "$vm" ] && [ -n "$wt" ] || usage
    valid_name "$vm" || die "invalid vm name '$vm'" 2
    case "$target" in vbox | tart) ;; *) die "--target must be vbox or tart" 2 ;; esac
    [ -d "$wt" ] || die "worktree '$wt' is not a directory" 3
    wt="$(cd "$wt" && pwd -P)" || die "cannot enter '$wt'" 3
    gd="$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null)" || die "'$wt' is not a git worktree" 3
    cdir="$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || die "'$wt' is not a git worktree" 3
    [ "$gd" != "$cdir" ] || die "refusing the primary checkout '$wt': work in a linked worktree" 3
    branch="$(git -C "$wt" symbolic-ref --short -q HEAD 2>/dev/null)" || branch=""
    case "$branch" in main | master) die "refusing a worktree on '$branch': use a feature branch" 3 ;; esac

    mkdir -p "$STATE_DIR" || die "cannot create $STATE_DIR"
    session="bvl-$vm-$(date +%s)-$$"
    if [ "$target" = vbox ]; then
        out="$(bash "$LEASE" take "$vm")"; rc=$?
        [ "$rc" -eq 0 ] || die "lease take $vm failed (exit $rc)${out:+: $out}"
        port="$(bash "$LEASE" port "$vm" 2>/dev/null | head -n 1)"
        case "$port" in
            '' | *[!0-9]*) bash "$LEASE" drop "$vm" >/dev/null 2>&1; die "no ssh port for $vm" ;;
        esac
    else
        lease=none
    fi
    state_write "$session" "$vm" "$target" "$wt" "$lease" "$port" || {
        [ "$lease" != held ] || bash "$LEASE" drop "$vm" >/dev/null 2>&1 || die "cannot write the session state, and the lease drop for $vm failed: drop it by hand"
        die "cannot write the session state"
    }
    load_session "$session"
    (push_changes full >&2) || {
        cmd_stop --session "$session" >/dev/null 2>&1 || die "staging failed; the lease drop failed too, session $session kept for stop"
        die "staging failed; lease dropped"
    }
    g_ssh "cd $G_DIR && { git init -q . && git add -A && git -c user.name=bvl -c user.email=bvl@localhost commit -qm baseline; } >/dev/null 2>&1 || true" || true
    printf '%s\n' "$session"
}

cmd_sync() {
    local s=""
    while [ $# -gt 0 ]; do
        case "$1" in --session) [ $# -ge 2 ] || usage; s="$2"; shift 2 ;; *) usage ;; esac
    done
    [ -n "$s" ] || usage
    load_session "$s"
    push_changes delta
}

cmd_run() {
    local s="" cmdline="" a
    while [ $# -gt 0 ]; do
        case "$1" in
            --session) [ $# -ge 2 ] || usage; s="$2"; shift 2 ;;
            --) shift; break ;;
            *) usage ;;
        esac
    done
    [ -n "$s" ] && [ $# -ge 1 ] || usage
    load_session "$s"
    for a in "$@"; do cmdline="$cmdline $(printf '%q' "$a")"; done
    g_run "cd $G_DIR && exec$cmdline"
}

cmd_stop() {
    local s="" rc=0
    while [ $# -gt 0 ]; do
        case "$1" in --session) [ $# -ge 2 ] || usage; s="$2"; shift 2 ;; *) usage ;; esac
    done
    [ -n "$s" ] || usage
    load_session "$s"
    g_ssh "rm -rf $G_DIR" >/dev/null 2>&1 || say "could not clean the guest scratch checkout (continuing)"
    if [ "$G_LEASE" = held ]; then
        bash "$LEASE" drop "$G_VM" >/dev/null || { say "lease drop $G_VM failed"; rc=1; }
    fi
    [ "$rc" -ne 0 ] || rm -f "$STATE_DIR/$G_SESSION.json" "$STATE_DIR/$G_SESSION.manifest"
    return "$rc"
}

verb="${1:-}"
[ $# -gt 0 ] && shift
case "$verb" in
    start) cmd_start "$@" ;;
    sync) cmd_sync "$@" ;;
    run) cmd_run "$@" ;;
    stop) cmd_stop "$@" ;;
    *) usage ;;
esac
