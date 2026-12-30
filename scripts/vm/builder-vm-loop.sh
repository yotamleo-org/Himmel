#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+; the vbox clone path needs VBoxManage and the lease on the Linux station.
# Usage: builder-vm-loop.sh start [--vm <name>] --worktree <path> [--target vbox|tart] [--max-minutes N] | sync --session <id> | run --session <id> -- <cmd...> | prove --session <id> --key <KEY> --target <target> | stop --session <id>. Exit: run returns the guest command's exact exit code; 2 usage or a bad name; 3 refused (primary checkout, main branch, bad worktree, held slot, tracked secret, guest link, source image); 4 session limit passed, only stop works; 1 other failure (prove: a side, the harness or the teardown failed).
# loop-lib: 1

BVL_SELF="${BASH_SOURCE[0]}"
if [ "${BASH_SOURCE[0]}" = "$0" ]; then set -uo pipefail; fi

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BVL_REPO="$(cd "$HERE/../.." && pwd)"
LEASE="${HIMMEL_BVL_LEASE:-$HERE/vm-lease.sh}"
GEXEC="${HIMMEL_BVL_GUEST_EXEC:-$HERE/guest-exec.sh}"
TART="${HIMMEL_BVL_TART:-tart}"
STATE_DIR="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}/builder-vm-loop"
SLOTS="${HIMMEL_BVL_SLOTS:-$HOME/.himmel/vm/bvl-slots}"
VMS_JSON="${HIMMEL_BVL_VMS_JSON:-$HERE/../lib/vms.json}"
SSH_KEY="${HIMMEL_VM_AR_SSH_KEY:-$HOME/.ssh/id_ed25519}"
BVL_DEFAULT_MINUTES=120
BVL_MAX_MINUTES=240

# shellcheck source=../lib/proc-tree.sh
. "$HERE/../lib/proc-tree.sh"
# shellcheck source=../lib/vm-guest-excludes.sh
. "$HERE/../lib/vm-guest-excludes.sh"

say() { printf 'builder-vm-loop: %s\n' "$*" >&2; }
die() { say "$1"; exit "${2:-1}"; }
fail() { say "$1"; exit 1; }
usage() {
    say "usage: start [--vm <name>] --worktree <path> [--target vbox|tart] [--max-minutes N] | sync --session <id> | run --session <id> -- <cmd...> | prove --session <id> --key <KEY> --target <target> | stop --session <id>"
    exit 2
}

valid_name() { case "$1" in '' | *[!A-Za-z0-9_.-]* | .*) return 1 ;; esac; return 0; }
isnum() { case "$1" in '' | *[!0-9]*) return 1 ;; *) return 0 ;; esac; }
kv() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1; }

state_get() { sed -n "s/^  \"$2\": \"\(.*\)\",\{0,1\}\$/\1/p" "$STATE_DIR/$1.json" | head -n 1; }
state_write() {
    printf '{\n  "session": "%s",\n  "vm": "%s",\n  "target": "%s",\n  "worktree": "%s",\n  "lease": "%s",\n  "port": "%s",\n  "started": "%s",\n  "max_minutes": "%s",\n  "slot": "%s",\n  "backend": "%s",\n  "clone": "%s"\n}\n' \
        "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9" "${10}" "${11}" > "$STATE_DIR/$1.json"
}

vms_user() {
    python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1]))
u = d.get(sys.argv[2], {}).get("user")
sys.exit(1) if not u else print(u)
' "$VMS_JSON" "$1" 2>/dev/null
}

guest_user() {
    local u="${HIMMEL_BVL_GUEST_USER:-}" src
    if [ -z "$u" ] && [ "${G_CLONE:-0}" = 1 ]; then
        u="${HIMMEL_VM_AR_GUEST_USER:-}"
        src="${HIMMEL_VM_AR_SOURCE_VM:-ubuntu_new}"
        [ -n "$u" ] || u="$(vms_user "$src")"
    fi
    [ -n "$u" ] || u="$(vms_user "$G_VM")"
    [ -n "$u" ] || { say "no guest user for $G_VM in $VMS_JSON (set HIMMEL_BVL_GUEST_USER)"; return 1; }
    printf '%s\n' "$u"
}

g_ssh() {
    local host user
    if [ "$G_TARGET" = tart ]; then
        host="$("$TART" ip "${G_GUEST:-$G_VM}" 2>/dev/null)" || { say "tart ip ${G_GUEST:-$G_VM} failed"; return 1; }
        user="${HIMMEL_BVL_GUEST_USER:-admin}"
        ${G_WRAP[@]+"${G_WRAP[@]}"} ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
            -o ConnectTimeout=15 -o BatchMode=yes "$user@$host" "$1"
    else
        user="$(guest_user)" || return 1
        ${G_WRAP[@]+"${G_WRAP[@]}"} ssh -i "$SSH_KEY" -p "$G_PORT" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
            -o ConnectTimeout=15 -o ServerAliveInterval=30 -o BatchMode=yes "$user@127.0.0.1" "$1"
    fi
}

g_run() {
    if [ "$G_TARGET" = tart ]; then g_ssh "$1"; else ${G_WRAP[@]+"${G_WRAP[@]}"} bash "$GEXEC" "$G_VM" -- "$1"; fi
}

bvl_guest_sh() { g_ssh "$1"; }

load_session() {
    G_SESSION="$1"
    valid_name "$G_SESSION" || die "invalid session id '$G_SESSION'" 2
    [ -f "$STATE_DIR/$G_SESSION.json" ] || die "no such session '$G_SESSION'" 1
    G_VM="$(state_get "$G_SESSION" vm)"; G_TARGET="$(state_get "$G_SESSION" target)"
    G_WT="$(state_get "$G_SESSION" worktree)"; G_LEASE="$(state_get "$G_SESSION" lease)"
    G_PORT="$(state_get "$G_SESSION" port)"; G_STARTED="$(state_get "$G_SESSION" started)"
    G_MAX="$(state_get "$G_SESSION" max_minutes)"; G_CLONE="$(state_get "$G_SESSION" clone)"
    G_DIR="\$HOME/himmel-bvl/$G_SESSION"
    G_PIDF="\$HOME/himmel-bvl/$G_SESSION.pid"
    [ -n "$G_VM" ] && [ -n "$G_WT" ] || die "session state for '$G_SESSION' is unreadable" 1
}

slot_dir() { printf '%s/%s' "$SLOTS" "$1"; }

holder_self() {
    local sid=""
    if [ -n "${CLAUDE_PID:-}" ] && isnum "$CLAUDE_PID"; then
        H_PID="$CLAUDE_PID"
    else
        sid="$(ps -o sid= -p "$$" 2>/dev/null | tr -d '[:space:]')"
        if isnum "$sid" && [ "$sid" -gt 1 ]; then H_PID="$sid"; else H_PID="$PPID"; fi
    fi
    H_ID="$(proc_tree_process_identity "$H_PID")" || H_ID=""
}

lock_reclaim() {
    local lk="$1" seen="$2" tmp="$3" rc=1
    command -v python3 >/dev/null 2>&1 || return 1
    case "$lk" in "$SLOTS"/*/verb.lock) ;; *) return 1 ;; esac
    exec 8>> "$lk.reclaim" || return 1
    if python3 -I -c 'import fcntl, signal; signal.alarm(10); fcntl.flock(8, fcntl.LOCK_EX)' 2>/dev/null \
        && [ "$(cat "$lk" 2>/dev/null)" = "$seen" ]; then
        rm -f "$lk"
        if ln "$tmp" "$lk" 2>/dev/null; then rc=0; fi
    fi
    exec 8>&-
    return "$rc"
}

lock_try() {
    local d f tmp ident seen lp li rc
    d="$(slot_dir "$1")"; f="$d/verb.lock"
    mkdir -p "$d" || return 1
    tmp="$d/.lock.$$.$RANDOM"
    ident="$(proc_tree_process_identity "$$")" || ident=""
    printf 'session=%s\npid=%s\nidentity=%s\n' "$2" "$$" "$ident" > "$tmp" || return 1
    if ln "$tmp" "$f" 2>/dev/null; then rm -f "$tmp"; LOCK_VM="$1"; return 0; fi
    seen="$(cat "$f" 2>/dev/null)" || seen=""
    if [ -z "$seen" ] && ln "$tmp" "$f" 2>/dev/null; then rm -f "$tmp"; LOCK_VM="$1"; return 0; fi
    lp="$(printf '%s\n' "$seen" | sed -n 's/^pid=//p' | head -n 1)"
    li="$(printf '%s\n' "$seen" | sed -n 's/^identity=//p' | head -n 1)"
    rc=0
    if isnum "$lp"; then proc_tree_liveness_matches "$lp" "$li" || rc=$?; else rc=1; fi
    if [ "$rc" -eq 1 ] && [ -n "$seen" ] && lock_reclaim "$f" "$seen" "$tmp"; then
        rm -f "$tmp"; LOCK_VM="$1"; return 0
    fi
    rm -f "$tmp"
    return 1
}

lock_release() {
    local f
    [ -n "${LOCK_VM:-}" ] || return 0
    f="$(slot_dir "$LOCK_VM")/verb.lock"
    if [ "$(kv "$f" pid)" = "$$" ]; then rm -f "$f"; fi
    LOCK_VM=""
}

slot_session() { kv "$(slot_dir "$1")/session" session; }

slot_claim() {
    local sf lim hp hid rc=0 now tmp
    sf="$(slot_dir "$1")/session"
    now="$(date +%s)"
    if [ -f "$sf" ]; then
        hp="$(kv "$sf" pid)"; hid="$(kv "$sf" identity)"; lim="$(kv "$sf" limit)"
        if isnum "$hp"; then proc_tree_liveness_matches "$hp" "$hid" || rc=$?; else rc=1; fi
        if [ "$rc" -ne 1 ] && isnum "$lim" && [ "$now" -lt "$lim" ]; then return 1; fi
    fi
    holder_self
    tmp="$sf.$$"
    if printf 'session=%s\npid=%s\nidentity=%s\nstarted=%s\nlimit=%s\n' "$2" "$H_PID" "$H_ID" "$now" "$3" > "$tmp" \
        && mv -f "$tmp" "$sf"; then # prim-ok: the temp sits beside the session file in the same slot directory, so the rename is atomic
        return 0
    fi
    rm -f "$tmp"
    return 1
}

slot_release() {
    local sf; sf="$(slot_dir "$1")/session"
    if [ "$(kv "$sf" session)" = "$2" ]; then rm -f "$sf"; fi
}

check_limit() {
    local now; now="$(date +%s)"
    if isnum "$G_STARTED" && isnum "$G_MAX" && [ "$now" -ge $((G_STARTED + G_MAX * 60)) ]; then
        die "the session limit of $G_MAX minutes has passed; only stop works: builder-vm-loop.sh stop --session $G_SESSION" 4
    fi
}

slot_must_be_mine() {
    [ "$(slot_session "$G_VM")" = "$G_SESSION" ] || die "the slot of $G_VM was taken by another session; only stop works: builder-vm-loop.sh stop --session $G_SESSION" 3
}

session_guard() {
    slot_must_be_mine
    check_limit
    lock_try "$G_VM" "$G_SESSION" || die "a verb of this session or another still holds the slot lock of $G_VM (pid $(kv "$(slot_dir "$G_VM")/verb.lock" pid))" 1
    slot_must_be_mine
}

bvl_clone_init() {
    [ -z "${BVL_CLONE_READY:-}" ] || return 0
    # shellcheck disable=SC2034  # read by the sourced vm-clone.sh
    SOURCE_VM="${HIMMEL_VM_AR_SOURCE_VM:-ubuntu_new}"
    SNAPSHOT="${HIMMEL_VM_AR_SNAPSHOT:-suite-ready-v4}"
    : "${VBOXMANAGE_PATH:=${HIMMEL_VM_AR_VBOXMANAGE_DEFAULT:-/usr/bin/VBoxManage}}"
    export VBOXMANAGE_PATH
    # shellcheck disable=SC2034  # read by the sourced vm-clone.sh
    REPO_ROOT="$BVL_REPO"
    # shellcheck source=port-alloc.sh
    . "$HERE/port-alloc.sh"
    # shellcheck source=vm-lock.sh
    . "$HERE/vm-lock.sh"
    # shellcheck source=lib/vm-clone.sh
    . "$HERE/lib/vm-clone.sh"
    vm_env_init
    BVL_CLONE_READY=1
}

clone_source_check() {
    local src="${HIMMEL_VM_AR_SOURCE_VM:-ubuntu_new}" snap="${HIMMEL_VM_AR_SNAPSHOT:-suite-ready-v4}"
    valid_name "$src" || die "invalid source image name '$src' (HIMMEL_VM_AR_SOURCE_VM)" 2
    valid_name "$snap" || die "invalid snapshot name '$snap' (HIMMEL_VM_AR_SNAPSHOT)" 2
    case "$src" in himmel-bvl-*) die "refusing source image '$src': it is a loop clone, not a golden image" 3 ;; esac
    [ "$src" = ubuntu_new ] || vms_user "$src" >/dev/null \
        || die "refusing source image '$src': it is not listed with a guest user in $VMS_JSON" 3
}

clone_source_read() {
    vbox_py '
import re, subprocess
vm = sys.argv[1]

def ask(*args):
    try:
        rc, out = vbox._run(*args)
    except (OSError, subprocess.SubprocessError) as e:
        sys.exit("vbox: %s: %s" % (args[0], e))
    if rc != 0:
        sys.exit("vbox: %s failed: %s" % (args[0], out.strip()[-200:]))
    return out

def users(medium):
    names, listed = set(), False
    for line in medium.splitlines():
        listed = line.startswith("In use by VMs:") or (listed and line.startswith(" " * 16))
        if listed:
            names.add(line[16:].split(" (UUID: ")[0])
    return names

def source_of(disk):
    seen = set()
    while disk not in seen:
        seen.add(disk)
        medium = ask("showmediuminfo", "disk", disk)
        others = users(medium) - {vm}
        if others:
            return others
        if not users(medium):
            break
        parent = re.search(r"^Parent UUID: +(\S+)", medium, re.M)
        if not parent or parent[1] == "base":
            break
        disk = parent[1]
    return {""}

info = dict(re.findall(r"^\"(.+?)\"=\"(.*)\"$", ask("showvminfo", vm, "--machinereadable"), re.M))
found = set()
for key, disk in info.items():
    slot = re.fullmatch(r"(.+)-ImageUUID-(\d+-\d+)", key)
    if slot and not info.get(slot[1] + "-" + slot[2], "").lower().endswith((".iso", ".viso")):
        found |= source_of(disk)
if len(found) != 1 or "" in found:
    sys.exit("vbox: the disks of %s name no single source VM" % vm)
print(found.pop())
' "$1"
}

clone_source_match() {
    local f made
    f="$(slot_dir "$1")/clone-source"
    if vm_ar_vm_exists "$1"; then
        made="$(kv "$f" source)"
        if [ -z "$made" ]; then
            made="$(clone_source_read "$1")" || made=""
            valid_name "$made" || die "refusing: cannot tell which image the clone $1 was made from; delete the clone (VBoxManage unregistervm $1 --delete) and start again" 3
            printf 'source=%s\n' "$made" > "$f" || die "cannot record the source image of $1"
        fi
        [ "$made" = "$SOURCE_VM" ] || die "refusing: the clone $1 was made from '$made', not '$SOURCE_VM'; set HIMMEL_VM_AR_SOURCE_VM=$made, or delete the clone (VBoxManage unregistervm $1 --delete)" 3
    else
        printf 'source=%s\n' "$SOURCE_VM" > "$f" || die "cannot record the source image of $1"
    fi
}

clone_poweroff() {
    bvl_clone_init
    CLONE_NAME="$1"
    vbox_py 'vbox.power_off(sys.argv[1])' "$1"
}

under_link() {
    local d="$2"
    while case "$d" in */*) true ;; *) false ;; esac; do
        d="${d%/*}"
        [ ! -L "$1/$d" ] || return 0
    done
    return 1
}

manifest() {
    local wt="$1" out="$2" stage="${3:-$2-stage}" p kind bad=0 mode
    rm -f "$out" "$out".*
    rm -rf "$stage"
    git -C "$wt" -c core.quotepath=off ls-files -z > "$out.tracked.z" || { rm -f "$out".*; return 1; }
    git -C "$wt" -c core.quotepath=off ls-files -co --exclude-standard -z > "$out.all.z" || { rm -f "$out".*; return 1; }
    tr '\0' '\n' < "$out.tracked.z" | LC_ALL=C sort > "$out.tracked"
    : > "$out.cand.z"; : > "$out.reg"; : > "$out.mode"; : > "$out.lnk"; : > "$out.refused"; : > "$out.nl"
    while IFS= read -r -d '' p; do
        [ -n "$p" ] || continue
        case "$p" in *$'\n'*) printf '%q\n' "$p" >> "$out.nl"; continue ;; esac
        if under_link "$wt" "$p"; then continue; fi
        [ -L "$wt/$p" ] || [ -f "$wt/$p" ] || continue
        if vm_guest_loop_refused_name "$p"; then
            if grep -Fxq -- "$p" "$out.tracked"; then printf '%s\n' "$p" >> "$out.refused"; fi
            continue
        fi
        if [ "${p##*/}" = .npmrc ] && ! grep -Fxq -- "$p" "$out.tracked"; then continue; fi
        printf './%s\0' "$p" >> "$out.cand.z"
    done < "$out.all.z"
    if [ -s "$out.nl" ]; then
        say "refusing: a file name holds a newline, nothing was sent: $(tr '\n' ' ' < "$out.nl")"
        bad=1
    fi
    if [ -s "$out.refused" ]; then
        say "refusing: tracked secret file(s), nothing was sent: $(tr '\n' ' ' < "$out.refused")"
        bad=1
    fi
    if [ "$bad" = 1 ]; then rm -f "$out".*; return 3; fi
    mkdir -m 700 "$stage" || { rm -f "$out".*; return 1; }
    if [ -s "$out.cand.z" ] && ! ( set -o pipefail; tar -C "$wt" --no-recursion --null -T "$out.cand.z" -cf - | tar -C "$stage" -xpf - ); then
        rm -f "$out".*; rm -rf "$stage"; return 1
    fi
    while IFS= read -r -d '' p; do
        p="${p#./}"
        if under_link "$wt" "$p" || under_link "$stage" "$p"; then continue; fi
        if [ -L "$stage/$p" ]; then kind=l; elif [ -f "$stage/$p" ]; then kind=f; else continue; fi
        if [ "${p##*/}" = .npmrc ] && [ "$kind" = f ] && vm_guest_loop_npmrc_credential "$stage/$p"; then
            printf '%s\n' "$p" >> "$out.refused"
            continue
        fi
        if [ "$kind" = l ]; then
            printf '%s\n' "$p" >> "$out.lnk"
        else
            printf '%s\n' "$p" >> "$out.reg"
            if [ -x "$stage/$p" ]; then mode=100755; else mode=100644; fi
            printf '%s\n' "$mode" >> "$out.mode"
        fi
    done < "$out.cand.z"
    if [ -s "$out.refused" ]; then
        say "refusing: tracked secret file(s), nothing was sent: $(tr '\n' ' ' < "$out.refused")"
        rm -f "$out".*; rm -rf "$stage"; return 3
    fi
    ( cd "$stage" && git hash-object --no-filters --stdin-paths < "$out.reg" ) > "$out.regsha" || { rm -f "$out".*; rm -rf "$stage"; return 1; }
    paste "$out.mode" "$out.regsha" "$out.reg" > "$out.rows"
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        printf '120000\t%s\t%s\n' "$(readlink "$stage/$p" | git hash-object --stdin)" "$p" >> "$out.rows"
    done < "$out.lnk"
    LC_ALL=C sort "$out.rows" > "$out" || { rm -f "$out" "$out".*; rm -rf "$stage"; return 1; }
    rm -f "$out".*
    return 0
}

# shellcheck disable=SC2016  # literal guest-shell text: the guest shell expands it
BVL_GUEST_PLAN='set -f; nl=$(printf "\n."); nl=${nl%.}; IFS=$nl; plan=$(cat) || exit 1; dl=$nl; for e in $plan; do case "$e" in D:*) dl="$dl${e#??}$nl" ;; esac; done; chk() { r=$1; p=; while :; do case "$r" in */*) p=${p:+$p/}${r%%/*}; r=${r#*/} ;; *) return 0 ;; esac; if [ -L "$p" ]; then if [ "$2" = C ]; then case "$dl" in *"$nl$p$nl"*) return 0 ;; esac; fi; printf "bvl-link: %s\n" "$p"; exit 3; fi; done; }; for e in $plan; do case "$e" in D:*) chk "${e#??}" D ;; C:*) chk "${e#??}" C ;; esac; done; for e in $plan; do case "$e" in D:*) rm -rf -- "${e#??}" || exit 1 ;; esac; done'

push_fail() {
    rm -f "$new" "$changed" "$gone" "$dirfix" "$plan"
    rm -rf "$stage"
    [ -z "${1:-}" ] || say "$1"
}

push_changes() {
    local mode="${1:-delta}" new old changed gone dirfix stage plan st rc g p nrm links
    new="$STATE_DIR/$G_SESSION.manifest.new"; old="$STATE_DIR/$G_SESSION.manifest"; stage="$STATE_DIR/$G_SESSION.stage"
    changed="$STATE_DIR/$G_SESSION.changed"; gone="$STATE_DIR/$G_SESSION.gone"; dirfix="$STATE_DIR/$G_SESSION.dirfix"
    plan="$STATE_DIR/$G_SESSION.plan.z"
    manifest "$G_WT" "$new" "$stage"; rc=$?
    if [ "$rc" -ne 0 ]; then rm -f "$new"; [ "$rc" -eq 3 ] || say "cannot read the worktree files"; return "$rc"; fi
    if [ "$mode" = full ] || [ ! -f "$old" ]; then : > "$old"; fi
    if ! ( set -o pipefail; LC_ALL=C sort "$old" > "$old.s" && LC_ALL=C sort "$new" > "$new.s" \
        && LC_ALL=C comm -13 "$old.s" "$new.s" | cut -f3- > "$changed" \
        && cut -f3- "$old" | LC_ALL=C sort > "$old.p" && cut -f3- "$new" | LC_ALL=C sort > "$new.p" \
        && LC_ALL=C comm -23 "$old.p" "$new.p" > "$gone" \
        && awk 'NR==FNR { s=$0; while (match(s, /\/[^\/]*$/)) { s=substr(s,1,RSTART-1); d[s]=1 } next } ($0 in d) { print }' "$old.p" "$changed" > "$dirfix" ); then
        rm -f "$old.s" "$new.s" "$old.p" "$new.p"
        push_fail "cannot write the sync plan to $STATE_DIR"
        return 1
    fi
    rm -f "$old.s" "$new.s" "$old.p" "$new.p"
    for g in "$gone" "$dirfix"; do
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            case "$p" in /* | .. | ../* | */../* | */..) push_fail "refusing to delete '$p' on the guest"; return 1 ;; esac
        done < "$g"
    done
    g_ssh "mkdir -p $G_DIR" || { push_fail "cannot reach the guest"; return 1; }
    PUSH_WROTE=1
    { sed 's/^/D:/' "$gone" "$dirfix" && sed 's/^/C:/' "$changed"; } > "$plan" || { push_fail "cannot write the sync plan to $STATE_DIR"; return 1; }
    if [ -s "$plan" ]; then
        links="$(g_ssh "[ ! -L \$HOME/himmel-bvl ] && [ ! -L $G_DIR ] && cd $G_DIR && sh -c '$BVL_GUEST_PLAN'" < "$plan" 2>/dev/null)"; rc=$?
        if [ "$rc" -ne 0 ]; then
            links="$(printf '%s\n' "$links" | sed -n "s/^bvl-link: \(.*\)$/'\1'/p" | tr '\n' ' ')"
            if [ -n "$links" ]; then
                push_fail "refusing: on the guest, ${links}is a link where the loop keeps a folder; nothing was deleted or copied through it. Remove the link on the guest, or stop the session"
                return 3
            fi
            push_fail "the delete on the guest failed; the next sync deletes again"
            return 1
        fi
    fi
    if [ -s "$changed" ]; then
        sed 's|^|./|' "$changed" | tr '\n' '\0' | tar -C "$stage" --no-recursion --null -T - -cf - | g_ssh "tar -C $G_DIR -xf -"
        st=("${PIPESTATUS[@]}")
        if [ "${st[2]}" -ne 0 ] || [ "${st[3]}" -ne 0 ]; then
            push_fail "the copy to the guest did not complete"; return 1
        fi
    fi
    nrm="$(wc -l < "$gone" | tr -d ' ')"
    printf 'synced %s changed, %s removed\n' "$(wc -l < "$changed" | tr -d ' ')" "$nrm"
    rm -rf "$stage"
    mv -f "$new" "$old" || { push_fail "cannot save the manifest"; return 1; }
    rm -f "$changed" "$gone" "$dirfix" "$plan"
    return 0
}

R_LEASE=0 R_BOOT=0 R_VM="" R_SESSION="" R_STATE=0 START_PENDING=0 PUSH_WROTE=0
PROVE_ACTIVE=0 P_WORK="" P_CHILD=""

start_rollback() {
    local keep=0
    if [ "$PUSH_WROTE" = 1 ] && ! g_ssh "rm -rf $G_DIR && [ ! -e $G_DIR ]" >/dev/null 2>&1; then
        if [ "${G_CLONE:-0}" = 1 ]; then
            say "could not remove the staged copy from $R_VM; its next start restores the clone"
        else
            say "could not remove the staged copy from $R_VM: the session, slot and lease are kept; run builder-vm-loop.sh stop --session $R_SESSION"
            return 0
        fi
    fi
    if [ "$R_LEASE" = 1 ]; then
        bash "$LEASE" drop "$R_VM" >/dev/null 2>&1 || { say "lease drop $R_VM failed: drop it by hand (vm-lease.sh drop $R_VM)"; keep=1; }
    fi
    if [ "$keep" = 0 ]; then
        if [ "$R_BOOT" = 1 ]; then clone_poweroff "$R_VM" >/dev/null 2>&1 || say "could not power $R_VM off"; fi
        if [ "$R_STATE" = 1 ]; then rm -f "$STATE_DIR/$R_SESSION.json" "$STATE_DIR/$R_SESSION.manifest"; fi
        [ -z "$R_VM" ] || slot_release "$R_VM" "$R_SESSION"
    else
        say "the slot of $R_VM stays with session $R_SESSION until the lease is dropped"
    fi
}

bvl_exit() {
    local rc=$?
    trap - EXIT
    if [ "$START_PENDING" = 1 ]; then
        START_PENDING=0
        start_rollback
        [ "$rc" -ne 0 ] || rc=1
    fi
    if [ "$PROVE_ACTIVE" = 1 ]; then
        PROVE_ACTIVE=0
        prove_teardown >&2
        [ "$rc" -ne 0 ] || rc=1
    fi
    [ -z "$P_WORK" ] || rm -rf "$P_WORK"
    lock_release
    exit "$rc"
}

own_group() {
    local pg
    [ -z "${BVL_OWN_PG:-}" ] || { unset BVL_OWN_PG; return 0; }
    [ ! -t 0 ] || return 0
    pg="$(ps -o pgid= -p "$$" 2>/dev/null | tr -d '[:space:]')"
    [ "$pg" != "$$" ] || return 0
    command -v python3 >/dev/null 2>&1 || return 0
    export BVL_OWN_PG=1
    exec python3 -I -c '
import os, sys
try:
    os.setpgid(0, 0)
except OSError:
    pass
os.execvp(sys.argv[1], sys.argv[1:])
' bash "$BVL_SELF" "$@"
}

cmd_start() {
    local vm="" wt="" target=vbox maxmin="$BVL_DEFAULT_MINUTES" gd cdir top ref port="" session lease=none n max out rc now limit clone=0 tmpm
    while [ $# -gt 0 ]; do
        case "$1" in
            --vm) [ $# -ge 2 ] || usage; vm="$2"; shift 2 ;;
            --worktree) [ $# -ge 2 ] || usage; wt="$2"; shift 2 ;;
            --target) [ $# -ge 2 ] || usage; target="$2"; shift 2 ;;
            --max-minutes) [ $# -ge 2 ] || usage; maxmin="$2"; shift 2 ;;
            *) usage ;;
        esac
    done
    [ -n "$wt" ] || usage
    [ -z "$vm" ] || valid_name "$vm" || die "invalid vm name '$vm'" 2
    case "$target" in vbox | tart) ;; *) die "--target must be vbox or tart" 2 ;; esac
    [ "$target" = vbox ] || [ -n "$vm" ] || usage
    isnum "$maxmin" && [ "$maxmin" -ge 1 ] && [ "$maxmin" -le "$BVL_MAX_MINUTES" ] || die "--max-minutes must be 1 to $BVL_MAX_MINUTES" 2
    maxmin=$((10#$maxmin))
    max="${HIMMEL_VM_BVL_MAX:-2}"
    isnum "$max" && [ "$max" -ge 1 ] || die "HIMMEL_VM_BVL_MAX must be a positive integer, got '$max'" 2
    [ "$vm" != ubuntu_new ] || die "refusing ubuntu_new: it is the golden image; omit --vm to take a clone" 3
    [ -d "$wt" ] || die "worktree '$wt' is not a directory" 3
    wt="$(cd "$wt" && pwd -P)" || die "cannot enter '$wt'" 3
    gd="$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null)" || die "'$wt' is not a git worktree" 3
    cdir="$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || die "'$wt' is not a git worktree" 3
    [ "$gd" != "$cdir" ] || die "refusing the primary checkout '$wt': work in a linked worktree" 3
    top="$(git -C "$wt" rev-parse --show-toplevel 2>/dev/null)" || die "'$wt' is not a git worktree" 3
    top="$(cd "$top" && pwd -P)" || die "'$wt' is not a git worktree" 3
    [ "$top" = "$wt" ] || die "refusing '$wt': it is below the worktree top '$top'; name the top" 3
    ref="$(git -C "$wt" symbolic-ref -q HEAD 2>/dev/null)" || ref=""
    case "$ref" in refs/heads/main | refs/heads/master) die "refusing a worktree on '${ref#refs/heads/}': use a feature branch" 3 ;; esac

    [ -n "$vm" ] || clone_source_check
    mkdir -p "$STATE_DIR" "$SLOTS" || die "cannot create $STATE_DIR"
    tmpm="$STATE_DIR/precheck.$$"
    manifest "$wt" "$tmpm" "$STATE_DIR/precheck-stage.$$"; rc=$?
    rm -f "$tmpm" "$tmpm".*; rm -rf "$STATE_DIR/precheck-stage.$$"
    [ "$rc" -eq 0 ] || die "the worktree has files the loop will not send" "$rc"

    now="$(date +%s)"; limit=$((now + maxmin * 60))
    session="bvl-$now-$$"
    R_SESSION="$session"; START_PENDING=1
    trap bvl_exit EXIT
    if [ -n "$vm" ]; then
        lock_try "$vm" "$session" || die "$vm is held by another loop session" 3
        slot_claim "$vm" "$session" "$limit" || die "$vm is held by another loop session" 3
        R_VM="$vm"
    else
        n=1
        while [ "$n" -le "$max" ]; do
            if lock_try "himmel-bvl-$n" "$session"; then
                if slot_claim "himmel-bvl-$n" "$session" "$limit"; then vm="himmel-bvl-$n"; break; fi
                lock_release
            fi
            n=$((n + 1))
        done
        [ -n "$vm" ] || die "no free clone slot: himmel-bvl-1 to himmel-bvl-$max are held" 3
        R_VM="$vm"; clone=1
    fi

    if [ "$clone" = 1 ]; then
        bvl_clone_init
        # shellcheck disable=SC2034  # read by the sourced vm-clone.sh
        CLONE_NAME="$vm"
        G_CLONE=1; G_VM="$vm"
        clone_source_match "$vm"
        vm_clone_ensure "$SNAPSHOT" >&2
        vm_restore "$SNAPSHOT" >&2
        R_BOOT=1
        vm_boot
        # shellcheck disable=SC2153  # PORT is set by vm_restore of the sourced vm-clone.sh
        port="$PORT"
    fi
    if [ "$target" = vbox ]; then
        out="$(bash "$LEASE" take "$vm")"; rc=$?
        [ "$rc" -eq 0 ] || die "lease take $vm failed (exit $rc)${out:+: $out}"
        R_LEASE=1; lease=held
        if [ -z "$port" ]; then
            port="$(bash "$LEASE" port "$vm" 2>/dev/null | head -n 1)"
            case "$port" in '' | *[!0-9]*) die "no ssh port for $vm" ;; esac
        fi
    fi
    state_write "$session" "$vm" "$target" "$wt" "$lease" "$port" "$now" "$maxmin" "$vm" "$target" "$clone" \
        || die "cannot write the session state"
    R_STATE=1
    load_session "$session"
    push_changes full >&2; rc=$?
    [ "$rc" -eq 0 ] || die "staging failed" "$rc"
    # shellcheck disable=SC2088  # the guest shell, not this one, expands the tilde
    vm_guest_assert_clean bvl_guest_sh "~/himmel-bvl/$session" loop >&2 \
        || die "the guest scan found a secret file; refusing" 3
    g_ssh "cd $G_DIR && { git init -q . && git add -A && git -c user.name=bvl -c user.email=bvl@localhost commit -qm baseline; } >/dev/null 2>&1 || true" || true
    START_PENDING=0
    printf '%s\n' "$session"
}

cmd_sync() {
    local s="" rc
    while [ $# -gt 0 ]; do
        case "$1" in --session) [ $# -ge 2 ] || usage; s="$2"; shift 2 ;; *) usage ;; esac
    done
    [ -n "$s" ] || usage
    load_session "$s"
    trap bvl_exit EXIT
    session_guard
    push_changes delta; rc=$?
    exit "$rc"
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
    trap bvl_exit EXIT
    session_guard
    for a in "$@"; do cmdline="$cmdline $(printf '%q' "$a")"; done
    g_run "cd $G_DIR && { set -m; $cmdline & p=\$!; printf '%s\\n' \"\$p\" > $G_PIDF; wait \"\$p\"; rc=\$?; rm -f $G_PIDF; exit \$rc; }"
    exit $?
}

tart_drop() {
    local f="$STATE_DIR/$G_SESSION.tartclone" c
    [ -f "$f" ] || return 0
    c="$(cat "$f")"
    valid_name "$c" || { say "bad tart clone name in $f"; return 1; }
    "$TART" stop "$c" >/dev/null 2>&1
    "$TART" delete "$c" >/dev/null 2>&1 || { say "could not delete the tart clone $c"; return 1; }
    rm -f "$f"
}

prove_state() {
    state_write "$G_SESSION" "$G_VM" "$G_TARGET" "$G_WT" "$G_LEASE" "$G_PORT" "$G_STARTED" "$G_MAX" "$G_VM" "$G_TARGET" "$G_CLONE"
}

prove_teardown() {
    local rc=0 st
    G_WRAP=()
    if [ "$G_TARGET" = tart ]; then
        tart_drop || rc=1
        G_GUEST=""
        g_ssh "rm -rf $G_DIR" >/dev/null 2>&1 || say "teardown: could not remove the copy from $G_VM (continuing)"
    else
        g_ssh "rm -rf $G_DIR && [ ! -e $G_DIR ]" >/dev/null 2>&1 || { say "teardown: could not remove the copy from $G_VM"; rc=1; }
        if [ "$G_LEASE" = held ]; then
            if bash "$LEASE" drop "$G_VM" >/dev/null; then G_LEASE=none; else say "teardown: lease drop $G_VM failed"; rc=1; fi
        fi
        if clone_poweroff "$G_VM" >/dev/null 2>&1; then
            st="$(vbox_py 'print(vbox.state(sys.argv[1]))' "$G_VM")" || st=""
            [ "$st" = poweroff ] || { say "teardown: $G_VM reads '$st', not poweroff"; rc=1; }
        else
            say "teardown: could not power $G_VM off"; rc=1
        fi
    fi
    if [ "$rc" -eq 0 ]; then
        rm -f "$STATE_DIR/$G_SESSION.json" "$STATE_DIR/$G_SESSION.manifest" || rc=1
        slot_release "$G_VM" "$G_SESSION"
        [ "$(slot_session "$G_VM")" != "$G_SESSION" ] || { say "teardown: the slot of $G_VM is still held"; rc=1; }
    else
        prove_state
        say "teardown is not complete; run builder-vm-loop.sh stop --session $G_SESSION"
    fi
    return "$rc"
}

prove_cold() {
    local side="$1" n c
    if [ "$G_TARGET" = tart ]; then
        tart_drop || fail "the tart clone of the last side is still there"
        n="$("$TART" list --format json 2>/dev/null | jq '[.[] | select(.State == "running")] | length' 2>/dev/null)" || n=""
        isnum "$n" || die "tart list is unreadable: refusing to start a macOS guest blind" 3
        [ "$n" -lt 2 ] || die "refusing: $n macOS guests are running and Apple's limit is 2 per host" 3
        c="$G_VM-bvl-$$-$side"
        printf '%s\n' "$c" > "$STATE_DIR/$G_SESSION.tartclone" || fail "cannot record the tart clone"
        "$TART" clone "$P_IMAGE" "$c" >&2 || fail "tart clone $P_IMAGE failed"
        "$TART" run --no-graphics "$c" >/dev/null 2>&1 < /dev/null &
        "$TART" ip --wait 180 "$c" >/dev/null || fail "the tart clone $c got no address"
        G_GUEST="$c"
        return 0
    fi
    if [ "$G_LEASE" = held ]; then
        bash "$LEASE" drop "$G_VM" >/dev/null || fail "lease drop $G_VM failed"
        G_LEASE=none
        prove_state
    fi
    clone_poweroff "$G_VM" >&2 || fail "could not power $G_VM off"
    # shellcheck disable=SC2034  # read by the sourced vm-clone.sh
    CLONE_NAME="$G_VM"
    vm_restore "$SNAPSHOT" >&2
    vm_boot
    # shellcheck disable=SC2153  # PORT is set by vm_restore of the sourced vm-clone.sh
    G_PORT="$PORT"
    bash "$LEASE" take "$G_VM" >&2 || fail "lease take $G_VM failed"
    G_LEASE=held
    prove_state || fail "cannot write the session state"
}

prove_side() {
    local side="$1" check="$2" runs_on="$3" tree="$P_WORK/$1" left st cmd
    prove_cold "$side"
    g_ssh "rm -rf $G_DIR && mkdir -p $G_DIR" || fail "$side: cannot reach the guest"
    tar -C "$tree" -cf - . | g_ssh "tar -C $G_DIR -xf -"
    st=("${PIPESTATUS[@]}")
    [ "${st[0]}" -eq 0 ] && [ "${st[1]}" -eq 0 ] || fail "$side: the copy to the guest did not complete"
    # shellcheck disable=SC2088  # the guest shell, not this one, expands the tilde
    vm_guest_assert_clean bvl_guest_sh "~/himmel-bvl/$G_SESSION" loop >&2 || die "$side: the guest scan found a secret file; refusing" 3
    left=$((G_STARTED + G_MAX * 60 - $(date +%s)))
    [ "$left" -gt 0 ] || die "the session limit of $G_MAX minutes has passed" 4
    P_LOG="$STATE_DIR/$G_SESSION-prove-$side.log"
    if [ "$runs_on" = guest ]; then
        cmd="bash $(printf '%q' "$check")"
        G_WRAP=(timeout "$left")
        g_run "cd $G_DIR && { set -m; $cmd & p=\$!; set +m; printf '%s\\n' \"\$p\" > $G_PIDF; wait \"\$p\"; rc=\$?; rm -f $G_PIDF; exit \$rc; }" > "$P_LOG" 2>&1 < /dev/null
        P_RC=$?
        G_WRAP=()
    else
        timeout -k 10 "$left" env -i HOME="$HOME" PATH="$PATH" LIVE_VM="${G_GUEST:-$G_VM}" LIVE_PORT="$G_PORT" bash "$tree/$check" > "$P_LOG" 2>&1 < /dev/null &
        P_CHILD=$!
        wait "$P_CHILD"
        P_RC=$?
        P_CHILD=""
    fi
    P_LAST="$(tail -n 1 "$P_LOG" | tr -d '\r')"
}

prove_term() {
    PROVE_ACTIVE=0
    if [ -n "$P_CHILD" ]; then
        kill -TERM -- "-$P_CHILD" 2>/dev/null
        local n=0
        while kill -0 -- "-$P_CHILD" 2>/dev/null && [ "$n" -lt 10 ]; do sleep 0.1; n=$((n + 1)); done
        kill -KILL -- "-$P_CHILD" 2>/dev/null
    fi
    exit 143
}

prove_broken() { fail "$1 (exit $P_RC); no receipt. Output: $P_LOG"; }

prove_secrets() {
    local tree="$1" p bad=""
    while IFS= read -r -d '' p; do
        p="${p#./}"
        if vm_guest_loop_refused_name "$p"; then bad="$bad $p"
        elif [ "${p##*/}" = .npmrc ] && [ ! -L "$tree/$p" ] && vm_guest_loop_npmrc_credential "$tree/$p"; then bad="$bad $p"
        fi
    done < <(cd "$tree" && find . ! -type d -print0)
    [ -z "$bad" ] || die "refusing: committed secret file(s), nothing was sent:$bad" 3
}

cmd_prove() {
    local s="" key="" target="" backend head base ref check runs_on dirty own blob started image receipt sha
    while [ $# -gt 0 ]; do
        case "$1" in
            --session) [ $# -ge 2 ] || usage; s="$2"; shift 2 ;;
            --key) [ $# -ge 2 ] || usage; key="$2"; shift 2 ;;
            --target) [ $# -ge 2 ] || usage; target="$2"; shift 2 ;;
            *) usage ;;
        esac
    done
    [ -n "$s" ] && [ -n "$key" ] && [ -n "$target" ] || usage
    [[ "$key" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] || die "not a ticket key: $key" 2
    [[ "$target" =~ ^[a-z][a-z0-9_]*$ ]] || die "not a target: $target" 2
    load_session "$s"
    trap bvl_exit EXIT
    trap prove_term TERM
    session_guard
    [ "$G_TARGET" = tart ] || [ "$G_CLONE" = 1 ] || die "refusing: $G_VM is a registered VM that others use; start without --vm to prove" 3
    backend="$(jq -r --arg t "$target" '.targets[$t].backend // empty' "$BVL_REPO/scripts/verify/live-targets.json")" || backend=""
    [ "$backend" = "$G_TARGET" ] || die "refusing: target $target needs backend '${backend:-none}', this session is $G_TARGET" 3
    dirty="$(git -C "$G_WT" status --porcelain --untracked-files=all)" || die "cannot read the worktree" 1
    [ -z "$dirty" ] || die "refusing: uncommitted or untracked files; commit first: $(printf '%s' "$dirty" | head -n 3 | tr '\n' ' ')" 3
    head="$(git -C "$G_WT" rev-parse --verify HEAD)" || die "cannot read HEAD" 1
    # shellcheck source=../lib/review-default-base.sh
    . "$HERE/../lib/review-default-base.sh"
    ref="$(cd "$G_WT" && cr_default_base_ref)" || die "refusing: cannot resolve the origin default branch" 3
    base="$(git -C "$G_WT" merge-base "$ref" "$head")" || die "refusing: no merge base with $ref" 3
    check="scripts/evidence/drivers/live/himmel/${key##*-}-$target.sh"
    blob="$(git -C "$G_WT" rev-parse --verify -q "$head:$check")" || die "refusing: no live check $check in HEAD" 3
    runs_on="$(git -C "$G_WT" cat-file blob "$blob" | sed -n '1,8s/^# runs-on: //p' | head -n 1)"
    case "$runs_on" in guest | station) ;; *) die "refusing: $check needs a header '# runs-on: guest' or '# runs-on: station', got '$runs_on'" 3 ;; esac
    own="$(bash "$BVL_REPO/scripts/verify/live-receipt.sh" own --key "$key" --base "$base" --tip "$head" --repo "$G_WT")" \
        || die "refusing: no runtime file that needs a machine between $base and HEAD (see the line above)" 3

    if [ "$G_TARGET" = tart ]; then
        P_IMAGE="${HIMMEL_BVL_TART_IMAGE:-${HIMMEL_TART_VANILLA:-}}"
        [ -n "$P_IMAGE" ] || die "refusing: set HIMMEL_BVL_TART_IMAGE to the stopped image a cold tart guest is cloned from" 3
        image="$P_IMAGE"
    else
        clone_source_check
        bvl_clone_init
        image="$SOURCE_VM@$SNAPSHOT"
    fi

    P_WORK="$STATE_DIR/$G_SESSION.prove"
    rm -rf "$P_WORK"
    mkdir -m 700 "$P_WORK" "$P_WORK/before" "$P_WORK/after" || fail "cannot make $P_WORK"
    ( set -o pipefail; git -C "$G_WT" archive --format=tar "$base" | tar -C "$P_WORK/before" -xpf - ) || fail "cannot export the merge base"
    ( set -o pipefail; git -C "$G_WT" archive --format=tar "$head" | tar -C "$P_WORK/after" -xpf - ) || fail "cannot export HEAD"
    { mkdir -p "$P_WORK/before/${check%/*}" && rm -f "$P_WORK/before/$check"; } || fail "cannot place the check in the merge base tree"
    git -C "$G_WT" cat-file blob "$blob" > "$P_WORK/before/$check" || fail "cannot place the check in the merge base tree"
    prove_secrets "$P_WORK/before"
    prove_secrets "$P_WORK/after"
    # shellcheck source=../lib/portable-timeout.sh
    . "$HERE/../lib/portable-timeout.sh"

    started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    PROVE_ACTIVE=1
    prove_side before "$check" "$runs_on"
    [ "$P_RC" -ne 0 ] || prove_broken "the Before side passes, so the check proves nothing"
    [ "$P_RC" -eq 1 ] || prove_broken "the Before side broke"
    case "$P_LAST" in 'LIVE-CLAIM fails:'*) ;; *) prove_broken "the Before side has no 'LIVE-CLAIM fails:' last line" ;; esac
    rm -f "$P_LOG"
    prove_side after "$check" "$runs_on"
    [ "$P_RC" -eq 0 ] && [ "$P_LAST" = 'LIVE-CLAIM holds' ] || prove_broken "the After side did not end 'LIVE-CLAIM holds'"
    rm -f "$P_LOG"
    PROVE_ACTIVE=0
    prove_teardown >&2 || fail "the teardown failed; no receipt"

    jq -n --arg key "$key" --arg target "$target" --arg backend "$G_TARGET" --arg head "$head" --arg base "$base" \
        --arg own "$own" --arg cp "$check" --arg blob "$blob" --arg runs "$runs_on" --arg image "$image" \
        --arg started "$started" --arg ended "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        '{schema:1,key:$key,target:$target,backend:$backend,head:$head,base:$base,own_sha256:$own,check_path:$cp,check_blob:$blob,runs_on:$runs,image:$image,rc_before:1,rc_after:0,teardown:"ok",started:$started,ended:$ended,cost_usd:0}' \
        > "$P_WORK/receipt.json" || fail "cannot build the receipt"
    receipt="$(bash "$BVL_REPO/scripts/verify/live-receipt.sh" write --file "$P_WORK/receipt.json")" || fail "the receipt was not written"
    # shellcheck source=../lib/sha256-bin.sh
    . "$HERE/../lib/sha256-bin.sh"
    sha="$(sha256_hex "$receipt")" || fail "cannot hash $receipt"
    printf '%s\nLive proof: %s %s %s %s\n' "$receipt" "$key" "$target" "$head" "$sha"
    exit 0
}

end_own_verb() {
    local f lp li ls rc
    f="$(slot_dir "$G_VM")/verb.lock"
    [ -f "$f" ] || return 0
    ls="$(kv "$f" session)"; lp="$(kv "$f" pid)"; li="$(kv "$f" identity)"
    [ "$ls" = "$G_SESSION" ] && isnum "$lp" && [ "$lp" != "$$" ] || return 0
    rc=0; proc_tree_liveness_matches "$lp" "$li" || rc=$?
    [ "$rc" -eq 0 ] || return 0
    say "ending the running verb of this session (pid $lp)"
    rc=0; proc_tree_terminate "$lp" 2 "$li" || rc=$?
    case "$rc" in 0 | 3) ;; *) say "could not end pid $lp (code $rc)" ;; esac
    return 0
}

leave_if_taken() {
    [ "$(slot_session "$G_VM")" != "$G_SESSION" ] || return 0
    say "the slot of $G_VM is no longer this session's; clearing only this session's state"
    rm -f "$STATE_DIR/$G_SESSION.json" "$STATE_DIR/$G_SESSION.manifest"
    exit 0
}

cmd_stop() {
    local s="" rc=0 wait_s deadline
    while [ $# -gt 0 ]; do
        case "$1" in --session) [ $# -ge 2 ] || usage; s="$2"; shift 2 ;; *) usage ;; esac
    done
    [ -n "$s" ] || usage
    load_session "$s"
    trap bvl_exit EXIT
    end_own_verb
    leave_if_taken
    wait_s="${HIMMEL_BVL_STOP_WAIT:-30}"; isnum "$wait_s" || wait_s=30
    deadline=$((SECONDS + wait_s))
    until lock_try "$G_VM" "$G_SESSION"; do
        if [ "$SECONDS" -ge "$deadline" ]; then
            say "a verb (pid $(kv "$(slot_dir "$G_VM")/verb.lock" pid)) still holds the slot lock of $G_VM after ${wait_s}s; the session is kept, run stop again"
            exit 1
        fi
        sleep 1
    done
    leave_if_taken
    gone="w=0; while kill -0 -- -\$p 2>/dev/null && [ \$w -lt 20 ]; do w=\$((w+1)); sleep 0.25; done"
    tart_drop || rc=1
    g_ssh "p=\$(cat $G_PIDF 2>/dev/null); case \"\$p\" in '' | *[!0-9]*) ;; *) kill -TERM -- -\$p 2>/dev/null; $gone; kill -KILL -- -\$p 2>/dev/null ;; esac; rm -f $G_PIDF; rm -rf $G_DIR" >/dev/null 2>&1 \
        || say "could not clean the guest scratch checkout (continuing)"
    if [ "$G_LEASE" = held ]; then
        bash "$LEASE" drop "$G_VM" >/dev/null || { say "lease drop $G_VM failed"; rc=1; }
    fi
    if [ "$rc" -eq 0 ] && [ "$G_CLONE" = 1 ]; then
        clone_poweroff "$G_VM" >/dev/null 2>&1 || { say "could not power $G_VM off"; rc=1; }
    fi
    if [ "$rc" -eq 0 ]; then
        rm -f "$STATE_DIR/$G_SESSION.json" "$STATE_DIR/$G_SESSION.manifest"
        slot_release "$G_VM" "$G_SESSION"
    fi
    exit "$rc"
}

bvl_main() {
    local verb="${1:-}"
    [ $# -gt 0 ] && shift
    case "$verb" in
        start | sync | run | prove | stop)
            [ -z "${LIVE_VM:-}" ] || die "refusing '$verb': LIVE_VM is set, and a live check starts no session" 3 ;;
    esac
    case "$verb" in
        start | sync | run | prove) own_group "$verb" "$@" ;;
    esac
    case "$verb" in
        start) cmd_start "$@" ;;
        sync) cmd_sync "$@" ;;
        run) cmd_run "$@" ;;
        prove) cmd_prove "$@" ;;
        stop) cmd_stop "$@" ;;
        *) usage ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    bvl_main "$@"
fi
