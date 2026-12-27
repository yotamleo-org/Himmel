#!/usr/bin/env bash
# standalone-cli: chief — run one worktree's check on the shared warm T2 VM
# Usage: t2.sh --ticket KEY-N [--vm NAME] [--repo DIR] [--base REF] [--system] -- CMD... (--system: root, no sandbox, alone on the VM, snapshot restored after) | --receipt --ticket KEY-N --proof ID (main's vm row ID over an export of HEAD) | --verify-receipt FILE --head SHA --key KEY-N --id ID [--repo DIR] | Exit: 0 passed; 1 CMD, harness, assertion or receipt field failed; 2 usage or unreadable receipt; 3 no free VM; 4 setup failed (no artifact); 5 dirty tree; 6 id not on main.
set -uo pipefail

# shellcheck source=t3-lifecycle-vm.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/t3-lifecycle-vm.sh"

T2_STATE="$VERIFY_HOME/t2"
T2_TIMEOUT="${HIMMEL_T2_TIMEOUT:-600}"
T2_BOOT_WAIT="${HIMMEL_T2_BOOT_WAIT:-600}"
T2_POOL=""
T2_GUEST_BASE=/srv/himmel-t2
T2_USAGE='usage: t2.sh --ticket KEY-N [--vm NAME] [--repo DIR] [--base REF] [--system] -- CMD... | --receipt --ticket KEY-N --proof ID | --verify-receipt FILE --head SHA --key KEY-N --id ID'
T2_PROOFS=scripts/verify/e2e-proofs.tsv
T2_KEY_RE='^[A-Z][A-Z0-9]{0,15}-[0-9]+$'
T2_ID_RE='^[a-z0-9][a-z0-9-]{0,47}$'
t2_pool_init() {
    pool_require || return 2
    T2_POOL="${VM_POOL_PREFIX}1 ${VM_POOL_PREFIX}3"
    [ -z "${HIMMEL_VM_AR_MAX:-}" ] || return 0
    if [ "${VM_POOL_MAX:-0}" -ge 3 ] 2>/dev/null; then export HIMMEL_VM_AR_MAX="$VM_POOL_MAX"
    elif [ -n "$VM_POOL_MAX_SET" ]; then export HIMMEL_VM_AR_MAX="$VM_POOL_MAX"; T2_POOL="${VM_POOL_PREFIX}1"
    else export HIMMEL_VM_AR_MAX=3; fi
}

GFD="" JOB_USER="" SYSTEM=0 HELD=0

say() { printf 't2: %s\n' "$*" >&2; }

vm_running() {
    local info
    info="$(vbox showvminfo "$1" --machinereadable 2>/dev/null)" || return 2
    grep -q '^VMState="running"' <<<"$info"
}

vm_leased() {
    local status
    status="$(lease status 2>/dev/null)" || return 0
    grep -q "^$1 " <<<"$status"
}

guard_take() {
    mkdir -p "$T2_STATE" || return 1
    exec {GFD}>>"$T2_STATE/$1.guard" || return 1
    # prim-ok: a bounded wait on an fd held across a VM boot; with_lock has no deadline
    flock -w "$T2_BOOT_WAIT" "$GFD"
}

guard_drop() { [ -z "$GFD" ] || exec {GFD}>&-; GFD=""; }

detached() ( [ -z "$GFD" ] || exec {GFD}>&-; [ -z "$SLOT_FD" ] || exec {SLOT_FD}>&-; "$@" )

vbox() { detached "${HIMMEL_VERIFY_VBOX:-VBoxManage}" "$@"; }

lease() { detached bash "${HIMMEL_VERIFY_LEASE:-$VM_DIR/vm-lease.sh}" "$@"; }

t2_boot() { load_vm_clone && CLONE_NAME="$VM" && export CLONE_NAME && detached lx_up "$BASE_SNAPSHOT"; }

t2_poweroff() { detached vbox controlvm "$VM" poweroff >/dev/null 2>&1; }

t2_restore() {
    t2_poweroff
    detached vbox snapshot "$VM" restore "$BASE_SNAPSHOT" >/dev/null
}

t2_connect() {
    vm_conn
    MUXO="-i ${HIMMEL_VM_AR_SSH_KEY:-$HOME/.ssh/id_ed25519} -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=15 -o ServerAliveInterval=30 -o ServerAliveCountMax=4"
}

t2_prepare_guest() {
    vmux 'command -v bwrap >/dev/null || { if command -v pacman >/dev/null; then sudo -n pacman -Sy --noconfirm bubblewrap; else sudo -n apt-get update -qq && sudo -n env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l apt-get install -y -qq bubblewrap; fi >/dev/null 2>&1; }; command -v bwrap >/dev/null && command -v setpriv >/dev/null && command -v rsync >/dev/null'
}

lx_slot_lock_shared() {
    local lockfile dir
    pool_require || return 2
    dir="$(slot_lock_dir)" || { say "cannot read the clone-slot lock dir from vm-clone.sh"; return 1; }
    case "$1" in
        "$VM_POOL_PREFIX"[0-9]*) lockfile="$dir/himmel-vm-ar-${1#"$VM_POOL_PREFIX"}.lock" ;;
        *) lockfile="$dir/himmel-vm-$1.lock" ;;
    esac
    exec {SLOT_FD}>>"$lockfile" || return 1
    # prim-ok: non-blocking shared or exclusive slot hold kept for the whole job; with_lock only blocks inside a subshell
    flock -n "$2" "$SLOT_FD" || { say "$1: the clone slot is held"; exec {SLOT_FD}>&-; SLOT_FD=""; return 1; }
}

t2_unjoin() {
    [ -z "$SLOT_FD" ] || exec {SLOT_FD}>&-
    SLOT_FD=""
    guard_drop
}

t2_join() {
    local mode=-s running booted=0
    VM="$1"
    pool_require || return 2
    case "$VM" in ubuntu_new | "${VM_POOL_SOURCE:-ubuntu_new}") say "refusing $VM: the golden image is never a verify target"; return 3 ;; esac
    [ "$SYSTEM" -eq 0 ] || mode=-x
    guard_take "$VM" || { say "timed out waiting for $VM"; return 3; }
    lx_slot_lock_shared "$VM" "$mode" || { guard_drop; return 3; }
    if [ -e "$T2_STATE/$VM.dirty" ]; then
        # prim-ok: upgrades the slot fd this job already holds; with_lock cannot convert a held lock
        flock -n -x "$SLOT_FD" || { say "$VM is dirty and still in use"; t2_unjoin; return 3; }
        t2_restore || { t2_unjoin; return 4; }
        rm -f "$T2_STATE/$VM.dirty" "$T2_STATE/$VM.booted" "$T2_STATE/$VM.joined"
        # prim-ok: returns the held slot fd to its job mode; with_lock cannot convert a held lock
        flock "$mode" "$SLOT_FD"
    fi
    vm_running "$VM"
    running=$?
    [ "$running" -ne 2 ] || { t2_unjoin; return 3; }
    if [ "$running" -eq 0 ]; then
        if [ ! -e "$T2_STATE/$VM.joined" ] && vm_leased "$VM"; then
            say "$VM is leased by another session"
            t2_unjoin
            return 3
        fi
    else
        booted=1
    fi
    HELD=1
    t2_connect
    if [ "$booted" -eq 1 ]; then
        : >"$T2_STATE/$VM.booted"
        t2_boot || { say "boot of $VM failed"; guard_drop; return 4; }
    fi
    : >"$T2_STATE/$VM.joined"
    lease take "$VM" || { guard_drop; return 4; }
    if [ "$booted" -eq 1 ]; then
        vmux "sudo -n date -u -s @$(date +%s) >/dev/null" || say "guest clock resync failed on $VM"
    fi
    t2_prepare_guest || { say "$VM lacks bwrap, setpriv or rsync and cannot install them: refusing to run unisolated"; guard_drop; return 4; }
    guard_drop
}

t2_candidates() {
    local n
    for n in $(pool_names); do ! vm_declared_arch "$n" || echo "$n"; done
    for n in $T2_POOL; do [ ! -e "$T2_STATE/$n.joined" ] || echo "$n"; done
    for n in $T2_POOL; do [ -e "$T2_STATE/$n.joined" ] || echo "$n"; done
}

t2_acquire() {
    local n r list="${1:-}"
    [ -n "$list" ] || list="$(t2_candidates)"
    for n in $list; do
        t2_join "$n"
        r=$?
        [ "$r" -ne 0 ] || return 0
        [ "$r" -eq 3 ] || return "$r"
    done
    say "no free T2 VM"
    return 3
}

t2_release() {
    [ "$HELD" -eq 1 ] || { t2_unjoin; return 0; }
    HELD=0
    if [ -n "$JOB_USER" ]; then
        if ! t2_userdel "$JOB_USER"; then
            say "could not remove $JOB_USER: flagging $VM dirty"
            : >"$T2_STATE/$VM.dirty"
        fi
        JOB_USER=""
    fi
    [ -n "$GFD" ] || guard_take "$VM" || say "releasing $VM without its guard lock"
    # prim-ok: last-job-out test on the held slot fd; with_lock cannot convert a held lock
    if flock -n -x "$SLOT_FD"; then
        local dropped=1 off=1
        lease drop "$VM" >/dev/null 2>&1 || { dropped=0; say "could not drop the lease on $VM"; }
        if [ -e "$T2_STATE/$VM.dirty" ]; then
            if t2_restore; then rm -f "$T2_STATE/$VM.dirty"; else say "restore of $VM failed: left flagged dirty"; fi
        elif [ -e "$T2_STATE/$VM.booted" ]; then
            t2_poweroff || { off=0; say "could not power off $VM: it is still running"; }
        fi
        [ "$off" -eq 0 ] || rm -f "$T2_STATE/$VM.booted"
        [ "$dropped" -eq 0 ] || rm -f "$T2_STATE/$VM.joined"
    fi
    t2_unjoin
}

t2_useradd() {
    local base i u
    base="v-$(lower "$1")"
    for i in "" -2 -3 -4 -5 -6 -7 -8 -9; do
        u="$base$i"
        # prim-ok: guest-side lock inside an ssh command, where prim.sh is not available
        if vmux "sudo -n flock /run/t2-user.lock sh -c '! id $u >/dev/null 2>&1 && useradd -m -s /bin/bash $u'" >/dev/null 2>&1; then
            JOB_USER="$u"
            return 0
        fi
    done
    say "cannot create a guest user for $1"
    return 1
}

t2_userdel() {
    # prim-ok: guest-side lock inside an ssh command, where prim.sh is not available
    vmux "sudo -n pkill -KILL -u $1; sudo -n flock /run/t2-user.lock userdel -r $1 >/dev/null 2>&1; ! id $1 >/dev/null 2>&1 && ! sudo -n test -e /home/$1"
}

secret_path() {
    case "${1##*/}" in
        .env.example) return 1 ;;
        .env | .env.* | *.local.json) return 0 ;;
    esac
    return 1
}

t2_diff_lists() {
    local p
    : >"$3" && : >"$4" || return 1
    { git -C "$1" diff -z --name-only --no-renames "$2" && git -C "$1" ls-files -z --others --exclude-standard; } >"$3.all" || return 1
    while IFS= read -r -d '' p; do
        ! secret_path "$p" || continue
        if [ -L "$1/$p" ] || [ -f "$1/$p" ]; then printf '%s\0' "$p" >>"$3"; elif [ ! -e "$1/$p" ]; then printf '%s\0' "$p" >>"$4"; fi
    done <"$3.all"
    rm -f "$3.all"
}

t2_base_clean() {
    git -C "$1" ls-tree -r -z --name-only "$2" | {
        local p bad=0
        while IFS= read -r -d '' p; do
            ! secret_path "$p" || { say "refusing to send a base that tracks $p"; bad=1; }
        done
        [ "$bad" -eq 0 ]
    }
}

t2_stage_base() {
    local repo="$1" mb="$2" dir="$T2_GUEST_BASE/$2" rc=0 bfd
    t2_base_clean "$repo" "$mb" || return 1
    exec {bfd}>>"$T2_STATE/$VM.base.lock" || return 1
    # prim-ok: bounded wait while a sibling job uploads the same base
    flock -w "$T2_BOOT_WAIT" "$bfd" || return 1
    if ! vmux "test -e $dir.ok"; then
        vmux "sudo -n install -d -m 755 -o $GUEST_USER $T2_GUEST_BASE && rm -rf $dir && mkdir -p $dir" \
            && git -C "$repo" archive --format=tar "$mb" | vmux "tar -x -C $dir" \
            && vm_guest_assert_clean vmux "$dir" full && vmux "chmod -R a+rX $dir && touch $dir.ok" || rc=1
    fi
    exec {bfd}>&-
    return "$rc"
}

t2_root_run() { vmux "sudo -n sh -c $(printf '%q' "$1")"; }

t2_stage_job() {
    local repo="$1" mb="$2" work="$3" tree="/home/$JOB_USER/himmel" f p
    local -a gone=()
    # shellcheck source=../lib/vm-guest-excludes.sh
    . "$REPO_ROOT/scripts/lib/vm-guest-excludes.sh" || return 1
    t2_stage_base "$repo" "$mb" || return 1
    if [ "${4:-}" = export ]; then
        : >"$work/changed" && : >"$work/gone" || return 1
    else
        t2_diff_lists "$repo" "$mb" "$work/changed" "$work/gone" || return 1
    fi
    vmux "sudo -n cp -a $T2_GUEST_BASE/$mb $tree" || return 1
    while IFS= read -r -d '' p; do gone+=("$(printf '%q' "$tree/$p")"); done <"$work/gone"
    [ "${#gone[@]}" -eq 0 ] || t2_root_run "rm -f -- ${gone[*]}" || return 1
    if [ -s "$work/changed" ]; then
        rsync -a --from0 --files-from="$work/changed" --rsync-path="sudo -n rsync" -e "ssh $MUXO" "$repo/" "$GUEST_USER@127.0.0.1:$tree/" || return 1
    fi
    vm_guest_assert_clean t2_root_run "$tree" full || return 1
    f="$work/canary"
    canary_env_gen "$f" && canary_env_check "$f" || return 1
    vmux "sudo -n tee $tree/.env >/dev/null" <"$f" || return 1
    t2_root_run "chmod 600 $tree/.env && chown -R $JOB_USER: $tree" || return 1
    vmux "sudo -n -u $JOB_USER -H sh -c 'cd $tree && git init -q && git add -A && git -c user.email=t2@himmel.invalid -c user.name=t2 -c core.hooksPath=/dev/null commit -qm staged'"
}

t2_guest_cmd() {
    local home="/home/$JOB_USER" inner
    inner="env -i HOME=$home USER=$JOB_USER PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin LANG=C.UTF-8 HIMMEL_VERIFY_T2=1 HIMMEL_SECRETS_KEYRING=off bash -c $(printf '%q' "cd $home/himmel && $1")"
    if [ "$SYSTEM" -eq 1 ]; then
        printf 'sudo -n timeout -k 10 %s %s' "$T2_TIMEOUT" "$inner"
    else
        printf 'sudo -n timeout -k 10 %s bwrap --die-with-parent --unshare-pid --unshare-net --unshare-ipc --ro-bind / / --dev /dev --proc /proc --perms 1777 --tmpfs %s --perms 1777 --tmpfs %s --tmpfs /srv --tmpfs /run --tmpfs /home --bind %s %s -- setpriv --reuid=%s --regid=%s --init-groups %s' \
            "$T2_TIMEOUT" "$(printf '/%s' tmp)" "$(printf '/var/%s' tmp)" "$home" "$home" "$JOB_USER" "$JOB_USER" "$inner"
    fi
}

t2_exec() { bash "${HIMMEL_T2_GUEST_EXEC:-$VM_DIR/guest-exec.sh}" "$VM" --timeout $((10#$T2_TIMEOUT + 30)) -- "$1"; }

t2_artifact() {
    local head="$1" mb="$2" rc="$3" dirty="$4" ticket="$5" started="$6" wall="$7" dir="$VERIFY_HOME/$1"
    mkdir -p "$dir" || return 1
    jq -n --arg distro "$OS_ID" --arg img "$VM@$BASE_SNAPSHOT ($OS_ID $OS_VER)" --arg head "$head" --arg base "$mb" --argjson rc "$rc" --argjson wall "$wall" \
        --argjson dirty "$dirty" --arg ticket "$ticket" --arg started "$started" --arg ended "$(now_iso)" --arg net "$([ "$SYSTEM" -eq 1 ] && echo nat || echo none)" \
        '{schema:1,tier:"T2",distro:$distro,image_digest:$img,head:$head,base:$base,rc_head:$rc,wall_ms:$wall,doctor_fail_count:null,uninstall_rc:null,net:$net,creds:["canary"],started:$started,ended:$ended,cost_usd:0,ticket:$ticket}
         + (if $dirty == 1 then {dirty:true} else {} end)' >"$dir/t2.json.$$" && mv "$dir/t2.json.$$" "$dir/t2.json"
}

t2_gg() {
    declare -F go_msg_mac >/dev/null 2>&1 && return 0
    # shellcheck source=../lib/go-gate.sh
    . "$REPO_ROOT/scripts/lib/go-gate.sh"
}

t2_sha256() { t2_gg && printf '%s' "$1" | _go_sha256; }

t2_receipt_mac() { t2_gg && go_msg_mac himmel-t2-receipt-v1 "$1"; }

t2_main_row() {
    local rows
    rows="$(git -C "$1" show "origin/main:$T2_PROOFS")" || return 2
    awk -F'\t' -v id="$2" '$1 == id && $2 == "vm" { print; n++ } END { exit n == 1 ? 0 : 1 }' <<<"$rows"
}

t2_row_target() { cut -f3 <<<"$1"; }

t2_receipt_body() {
    local head="$1" tree="$2" key="$3" id="$4" row="$5" blob="$6" rc="$7" out="$8" sha last failures=null passed json mac=null sig
    sha="$(t2_sha256 "$row")" || return 1
    passed="$(tr -d '\r' <"$out" | sed -n 's/^PASS  *//p' | jq -R . | jq -sc .)" || return 1
    last="$(tr -d '\r' <"$out" | grep '^RESULT: ' | tail -n 1)"
    [[ "$last" =~ ^RESULT:\ ([0-9]+)\ failure\(s\)$ ]] && failures=$((10#${BASH_REMATCH[1]}))
    json="$(jq -ncS --arg head "$head" --arg tree "$tree" --arg key "$key" --arg id "$id" --arg sha "$sha" --arg blob "$blob" \
        --argjson argv "$(t2_row_target "$row" | jq -c .argv)" --argjson rc "$rc" --argjson passed "$passed" --argjson failures "$failures" \
        '{schema:2,head:$head,tree:$tree,key:$key,id:$id,row_sha256:$sha,harness_blob:$blob,argv:$argv,rc:$rc,passed:$passed,result_failures:$failures}')" || return 1
    ! sig="$(t2_receipt_mac "$json")" || mac="\"$sig\""
    jq -cS --argjson mac "$mac" '. + {mac:$mac}' <<<"$json"
}

t2_receipt_fail() { printf 'receipt: FAIL %s\n' "$1"; }

t2_field() { jq -e --arg v "$3" ".$2 == \$v" <<<"$1" >/dev/null; }

t2_receipt_verify() {
    local file="$1" head="$2" tree="$3" key="$4" id="$5" row="$6" main_blob="$7" head_blob="$8" json sha target want
    json="$(jq -cS 'if type == "object" then . else error("not an object") end' "$file" 2>/dev/null)" && [ -n "$json" ] \
        || { say "cannot read receipt $file"; return 2; }
    target="$(t2_row_target "$row")"
    sha="$(t2_sha256 "$row")" || { say "cannot hash the registry row"; return 2; }
    jq -e '.schema == 2' <<<"$json" >/dev/null || { t2_receipt_fail schema; return 1; }
    t2_field "$json" head "$head" || { t2_receipt_fail head; return 1; }
    t2_field "$json" tree "$tree" || { t2_receipt_fail tree; return 1; }
    t2_field "$json" key "$key" || { t2_receipt_fail key; return 1; }
    t2_field "$json" id "$id" || { t2_receipt_fail id; return 1; }
    t2_field "$json" row_sha256 "$sha" || { t2_receipt_fail row_sha256; return 1; }
    { [ -n "$main_blob" ] && [ "$main_blob" = "$head_blob" ]; } || { t2_receipt_fail harness_blob; return 1; }
    t2_field "$json" harness_blob "$main_blob" || { t2_receipt_fail harness_blob; return 1; }
    jq -e --argjson row "$target" '.argv == $row.argv' <<<"$json" >/dev/null || { t2_receipt_fail argv; return 1; }
    jq -e '.rc == 0' <<<"$json" >/dev/null || { t2_receipt_fail rc; return 1; }
    jq -e --argjson row "$target" '($row.asserts - .passed) == []' <<<"$json" >/dev/null 2>&1 || { t2_receipt_fail passed; return 1; }
    jq -e '.result_failures == 0' <<<"$json" >/dev/null || { t2_receipt_fail result_failures; return 1; }
    want="$(t2_receipt_mac "$(jq -cS 'del(.mac)' <<<"$json")")" || { t2_receipt_fail mac; return 1; }
    t2_field "$json" mac "$want" || { t2_receipt_fail mac; return 1; }
}

t2_verify_main() {
    local file="$1" head="$2" key="$3" id="$4" repo="$5" tree row rc harness
    [[ "$head" =~ ^[0-9a-f]{40}$ ]] && [[ "$key" =~ $T2_KEY_RE ]] && [[ "$id" =~ $T2_ID_RE ]] || { say "$T2_USAGE"; return 2; }
    [ -f "$file" ] && [ -r "$file" ] || { say "cannot read receipt $file"; return 2; }
    tree="$(git -C "$repo" rev-parse --verify -q "$head^{tree}")" || { say "cannot read the tree of $head"; return 2; }
    row="$(t2_main_row "$repo" "$id")"
    rc=$?
    [ "$rc" -ne 2 ] || { say "cannot read main's registry"; return 2; }
    [ "$rc" -eq 0 ] || { t2_receipt_fail id; return 1; }
    harness="$(t2_row_target "$row" | jq -r .harness)" || { say "cannot read the row for $id"; return 2; }
    t2_receipt_verify "$file" "$head" "$tree" "$key" "$id" "$row" \
        "$(git -C "$repo" rev-parse --verify -q "origin/main:$harness")" "$(git -C "$repo" rev-parse --verify -q "$head:$harness")"
}

t2_receipt_write() {
    local dir="$VERIFY_HOME/$1/t2/$2"
    mkdir -p "$dir" || return 1
    printf '%s\n' "$4" >"$dir/$3.json.$$" && mv "$dir/$3.json.$$" "$dir/$3.json" || return 1
    say "wrote $dir/$3.json"
}

t2_receipt_pass() {
    jq -e --argjson row "$(t2_row_target "$2")" '.rc == 0 and .result_failures == 0 and ($row.asserts - .passed) == []' <<<"$1" >/dev/null
}

t2_main() {
    local ticket="" want="" repo="$REPO_ROOT" base=origin/main cmd="" head mb work rc dirty=0 started t0
    local receipt=0 proof="" verify="" vhead="" vkey="" vid="" row="" tree="" blob="" body="" a
    local -a argv=()
    SYSTEM=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --ticket) ticket="${2:-}"; shift ;;
            --vm) want="${2:-}"; shift ;;
            --repo) repo="${2:-}"; shift ;;
            --base) base="${2:-}"; shift ;;
            --system) SYSTEM=1 ;;
            --receipt) receipt=1 ;;
            --proof) proof="${2:-}"; shift ;;
            --verify-receipt) verify="${2:-}"; shift ;;
            --head) vhead="${2:-}"; shift ;;
            --key) vkey="${2:-}"; shift ;;
            --id) vid="${2:-}"; shift ;;
            -h | --help) printf '%s\n' "$T2_USAGE"; return 0 ;;
            --) shift; if [ $# -le 1 ]; then cmd="${1:-}"; else cmd="$(printf '%q ' "$@")"; fi; break ;;
            *) say "unknown argument: $1"; return 2 ;;
        esac
        shift
    done
    [ -z "$verify" ] || { t2_verify_main "$verify" "$vhead" "$vkey" "$vid" "$repo"; return; }
    [[ "$ticket" =~ $T2_KEY_RE ]] || { say "--ticket must look like KEY-<n>"; return 2; }
    if [ "$receipt" -eq 1 ]; then
        [ -z "$cmd" ] && [[ "$proof" =~ $T2_ID_RE ]] || { say "$T2_USAGE"; return 2; }
    else
        [ -n "$cmd" ] || { say "$T2_USAGE"; return 2; }
    fi
    t2_pool_init || return 2
    repo="$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" || { say "--repo is not a git work tree"; return 2; }
    head="$(git -C "$repo" rev-parse HEAD)" || return 2
    mb="$(git -C "$repo" merge-base "$head" "$base" 2>/dev/null)" || { say "no merge base of HEAD with $base"; return 2; }
    [ -z "$(git -C "$repo" status --porcelain)" ] || dirty=1
    if [ "$receipt" -eq 1 ]; then
        [ "$dirty" -eq 0 ] || { say "the tree is dirty: a receipt proves a commit"; return 5; }
        row="$(t2_main_row "$repo" "$proof")" || { say "no vm row $proof on origin/main"; return 6; }
        tree="$(git -C "$repo" rev-parse "$head^{tree}")" || return 2
        blob="$(git -C "$repo" rev-parse --verify -q "origin/main:$(t2_row_target "$row" | jq -r .harness)")" || { say "main has no harness for $proof"; return 6; }
        while IFS= read -r -d '' a; do argv+=("$a"); done < <(t2_row_target "$row" | jq -j '.argv[] + "\u0000"')
        [ "${#argv[@]}" -gt 0 ] || { say "row $proof has no argv"; return 6; }
        cmd="$(printf '%q ' "${argv[@]}")"
        mb="$head"
    fi
    mkdir -p "$HOME/himmel_tmp" && work="$(TMPDIR="$HOME/himmel_tmp" tmpdir)" || return 4
    TMP_DIRS+=("$work")
    trap 't2_release; be_release' EXIT
    trap 'exit 143' HUP INT TERM
    started="$(now_iso)"
    t0="$(date +%s%3N)"
    t2_acquire "$want" || return $?
    os_release
    [ "$OS_ID" = arch ] || say "ARCH-UNAVAILABLE: $VM runs $OS_ID $OS_VER, so this run is NOT Arch coverage"
    t2_useradd "$ticket" || return 4
    t2_stage_job "$repo" "$mb" "$work" "$([ "$receipt" -eq 0 ] || echo export)" || { say "staging on $VM failed"; return 4; }
    [ "$SYSTEM" -eq 0 ] || : >"$T2_STATE/$VM.dirty" || { say "cannot flag $VM dirty: not running a --system job"; return 4; }
    if [ "$receipt" -eq 1 ]; then
        t2_exec "$(t2_guest_cmd "$cmd")" | tee "$work/out"
        rc="${PIPESTATUS[0]}"
        body="$(t2_receipt_body "$head" "$tree" "$ticket" "$proof" "$row" "$blob" "$rc" "$work/out")" || return 4
        t2_receipt_write "$head" "$ticket" "$proof" "$body" || return 4
        t2_receipt_pass "$body" "$row"
        return
    fi
    t2_exec "$(t2_guest_cmd "$cmd")"
    rc=$?
    t2_artifact "$head" "$mb" "$rc" "$dirty" "$ticket" "$started" $(($(date +%s%3N) - t0)) || return 4
    say "wrote $VERIFY_HOME/$head/t2.json (rc_head=$rc, $VM user $JOB_USER)"
    [ "$rc" -eq 0 ] || return 1
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then t2_main "$@"; fi
