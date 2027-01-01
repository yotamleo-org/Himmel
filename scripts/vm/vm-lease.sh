#!/usr/bin/env bash
# The read-only tick can also use macOS ps with VirtualBox and ss. Other lease operations require /proc.
# Usage: vm-lease.sh take <vm> [--operator] [--ttl MIN] | drop <vm> | scope <vm> | port <vm> | status | tick
# Exit: 0 ok; 1 write failed; 2 usage; 4 unreadable (status, tick); 5 skipped.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REGISTRY="$HERE/../lib/vms.json"
LEASES="${HOME:?}/.himmel/vm/leases"

HOLD_SECS=$((240 * 60))
OPERATOR_TTL_MAX=$((7 * 24 * 60))
BOOTING_SECS=$((5 * 60))
READ_BOUND=10
RUN_BOUND=60
CI_PREFIX=himmel-ci-
CI_UNIT_PREFIX=himmel-ci-runner
PEERJOB_PREFIX=himmel-peerjob-
PEER_GOLDEN=himmel-peer-golden

# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
# shellcheck source=../lib/proc-tree.sh
. "$HERE/../lib/proc-tree.sh"
# shellcheck source=../lib/session-name.sh
. "$HERE/../lib/session-name.sh"
# shellcheck source=vm-lock.sh
. "$HERE/vm-lock.sh"
# shellcheck source=../lib/vm-mode.sh
. "$HERE/../lib/vm-mode.sh"
# shellcheck source=../lib/flock.sh
. "$HERE/../lib/flock.sh"

if [ -n "${VBOXMANAGE_PATH:-}" ]; then
    case "$VBOXMANAGE_PATH" in
        /*) VBOX="$VBOXMANAGE_PATH" ;;
        */*) VBOX="$PWD/$VBOXMANAGE_PATH" ;;
        *) VBOX="$(command -v "$VBOXMANAGE_PATH" 2>/dev/null)" ;;
    esac
else
    VBOX="$(command -v VBoxManage 2>/dev/null)"
fi
cd "$HOME" 2>/dev/null || cd / || exit 1

DEADLINE=$((SECONDS + RUN_BOUND))

say() { printf 'vm-lease: %s\n' "$*" >&2; }

skip_reason() {
    if [ -z "$VBOX" ] || [ ! -x "$VBOX" ]; then echo "no VBoxManage"; return 0; fi
    if [ "$verb" = tick ] && [ "$(uname -s)" = Darwin ] && command -v ss >/dev/null 2>&1; then return 1; fi
    [ -d /proc/self ] || { echo "no /proc"; return 0; }
    return 1
}

vbox() {
    local left=$((DEADLINE - SECONDS)) b=$READ_BOUND
    [ "$left" -gt 0 ] || return 98
    [ "$left" -lt "$b" ] && b=$left
    timeout -k 2 "$b" "$VBOX" "$@" 2>/dev/null </dev/null
}

REG_ROWS=""
load_registry() {
    [ -r "$REGISTRY" ] || return 1
    REG_ROWS="$(python3 -I -c '
import json, os, sys
try:
    with open(sys.argv[1]) as f:
        reg = json.load(f)
except (OSError, ValueError):
    sys.exit(1)
if not isinstance(reg, dict):
    sys.exit(1)
cfg = os.environ.get("HIMMEL_VM_MODE_CONFIG") or os.path.expanduser("~/.himmel/config.json")
if os.path.exists(cfg):
    try:
        with open(cfg) as f:
            doc = json.load(f)
        vm = doc.get("vm", {}) if isinstance(doc, dict) else None
        extra = vm.get("registry", {}) if isinstance(vm, dict) else None
        if not isinstance(extra, dict):
            raise ValueError("vm.registry is not an object")
        for k, v in extra.items():
            if (isinstance(v, dict) and isinstance(v.get("os"), str) and v["os"].strip()
                    and type(v.get("ssh_port")) is int and 0 < v["ssh_port"] < 65536):
                reg[k] = {**(reg[k] if isinstance(reg.get(k), dict) else {}), **v}
            else:
                sys.stderr.write("vm-lease: ignoring vm.registry entry %s: needs a non-empty os and an integer ssh_port 1..65535\n" % k)
    except (OSError, ValueError) as e:
        sys.stderr.write("vm-lease: ignoring vm.registry from %s: %s\n" % (cfg, e))
for name, spec in reg.items():
    if not isinstance(spec, dict):
        sys.exit(1)
    print("\t".join([name, str(spec.get("kind", "vm")), str(spec.get("ssh_port", ""))]))
' "$REGISTRY")" || return 1
    return 0
}

reg_field() {
    local name kind port
    while IFS=$'\t' read -r name kind port; do
        if [ "$name" = "$1" ]; then
            if [ "$2" = 2 ]; then printf '%s\n' "$kind"; else printf '%s\n' "$port"; fi
            return 0
        fi
    done <<<"$REG_ROWS"
    return 1
}

scope_of() {
    local kind n ar_max bvl_max="${HIMMEL_VM_BVL_MAX:-2}"
    vm_pool_load
    ar_max="$VM_POOL_MAX"
    [ -z "$VM_POOL_ERROR" ] || ar_max=0
    if kind="$(reg_field "$1" 2)"; then
        if [ "$kind" = station ]; then echo out; else echo save; fi
        return 0
    fi
    case "$1" in
        "$PEERJOB_PREFIX"* | "$PEER_GOLDEN") echo out; return 0 ;;
        "$VM_POOL_PREFIX"[1-9]*)
            n="${1#"$VM_POOL_PREFIX"}"
            case "$n" in *[!0-9]*) ;; *)
                case "$ar_max" in '' | *[!0-9]*) ;; *)
                    if reg_field ubuntu_new 2 >/dev/null && [ "$((10#$ar_max))" -ge 1 ] && [ "$((10#$n))" -le "$((10#$ar_max))" ]; then
                        echo save; return 0
                    fi ;;
                esac ;;
            esac ;;
        himmel-bvl-[1-9]*)
            n="${1#himmel-bvl-}"
            case "$n" in *[!0-9]*) ;; *)
                case "$bvl_max" in '' | *[!0-9]*) ;; *)
                    if reg_field ubuntu_new 2 >/dev/null && [ "$((10#$bvl_max))" -ge 1 ] && [ "$((10#$n))" -le "$((10#$bvl_max))" ]; then
                        echo save; return 0
                    fi ;;
                esac ;;
            esac ;;
    esac
    case "$1" in himmel-* | "$VM_POOL_PREFIX"[1-9]*) echo show ;; *) echo out ;; esac
}

info_field() {
    sed -n "s/^$2=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" <<<"$1" | head -n 1
}

forward_port() {
    local port spec proto hostip hostport guestport
    if port="$(reg_field "$1" 3)" && [ -n "$port" ]; then printf '%s\n' "$port"; return 0; fi
    while IFS= read -r spec; do
        IFS=, read -r _ proto hostip hostport _ guestport <<<"$spec"
        proto="$(printf '%s' "$proto" | tr '[:upper:]' '[:lower:]')"
        if [ "$proto" = tcp ] && { [ -z "$hostip" ] || [ "$hostip" = 127.0.0.1 ]; } && [ "$guestport" = 22 ]; then
            case "$hostport" in '' | *[!0-9]*) continue ;; esac
            printf '%s\n' "$hostport"; return 0
        fi
    done < <(sed -n 's/^Forwarding([0-9]*)="\(.*\)"$/\1/p' <<<"$2")
    return 1
}

boot_of() {
    local dir log
    BOOT_PID="" BOOT_ID="" BOOT_WHY=""
    dir="$(info_field "$1" LogFldr)"
    log="$dir/VBox.log"
    if [ -z "$dir" ] || [ ! -r "$log" ]; then BOOT_WHY=vboxlog; return 1; fi
    BOOT_PID="$(head -n 200 "$log" 2>/dev/null | sed -n 's/^.*Process ID: \([0-9][0-9]*\)[[:space:]]*$/\1/p' | head -n 1)"
    if [ -z "$BOOT_PID" ]; then BOOT_WHY=no-process-id; return 1; fi
    if ! BOOT_ID="$(proc_tree_process_identity "$BOOT_PID")"; then BOOT_WHY=identity; return 1; fi
    return 0
}

start_epoch() {
    local _w a b c d
    read -r _w a b c d _ <<<"${1#posix:}"
    env LC_ALL=C TZ=UTC date -d "$a $b $c $d" +%s 2>/dev/null ||
        env LC_ALL=C TZ=UTC date -j -f '%b %e %T %Y' "$a $b $c $d" +%s
}

kv() {
    sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n 1
}

isnum() { case "$1" in '' | *[!0-9]*) return 1 ;; *) return 0 ;; esac; }

lease_read() {
    local dir="$LEASES/$1" f kind pid ident name renewed expires now rc bid
    local any_live=0 newest_live=-1 any_dead=0 any_bad=0 any_expired=0 newest_renew=-1 latest_exp=-1
    L_STATE=none L_WHO="" L_AGE_FROM=""
    now=$(date +%s)
    [ -d "$dir" ] || return 0
    if [ -e "$dir/boot" ]; then
        [ -r "$dir/boot" ] || { L_STATE=unknown; return 0; }
        bid="$(kv "$dir/boot" identity)"
        [ -n "$bid" ] || { L_STATE=unknown; return 0; }
        [ "$bid" = "$2" ] || return 0
    else
        return 0
    fi
    for f in "$dir"/h-*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        if [ ! -f "$f" ] || [ ! -r "$f" ]; then any_bad=1; continue; fi
        kind="$(kv "$f" kind)" pid="$(kv "$f" pid)" ident="$(kv "$f" identity)" name="$(kv "$f" name)"
        renewed="$(kv "$f" renewed)" expires="$(kv "$f" expires)"
        if ! isnum "$renewed" || ! isnum "$expires" || ! isnum "$(kv "$f" taken)"; then any_bad=1; continue; fi
        case "$kind" in
            operator) name=operator ;;
            session | process)
                if ! isnum "$pid" || [ -z "$ident" ]; then any_bad=1; continue; fi
                [ -n "$name" ] || name="pid$pid" ;;
            *) any_bad=1; continue ;;
        esac
        if [ "$expires" -le "$now" ]; then
            any_expired=1; [ "$expires" -gt "$latest_exp" ] && latest_exp=$expires
            continue
        fi
        [ "$renewed" -gt "$newest_renew" ] && newest_renew=$renewed
        rc=0; [ "$kind" = operator ] || proc_tree_process_identity_matches "$pid" "$ident" || rc=$?
        case "$rc" in
            0) any_live=1; if [ "$renewed" -gt "$newest_live" ]; then newest_live=$renewed; L_WHO="$name"; fi ;;
            1) any_dead=1 ;;
            *) any_bad=1 ;;
        esac
    done
    if [ "$any_live" -eq 1 ]; then L_STATE=live
    elif [ "$any_bad" -eq 1 ]; then L_STATE=unknown
    elif [ "$any_dead" -eq 1 ]; then L_STATE=dead; L_AGE_FROM=$newest_renew
    elif [ "$any_expired" -eq 1 ]; then L_STATE=expired; L_AGE_FROM=$latest_exp
    fi
    return 0
}

examine() {
    local vm="$1" info="$2" i out vl now start port conns unknown_why=""
    R_STATE="" R_KIND="" R_WHO="" R_AGE="" R_BOOT=""
    now=$(date +%s)
    if boot_of "$info"; then
        R_BOOT="$BOOT_ID"
        start="$(start_epoch "$BOOT_ID")"
        isnum "$start" || { R_STATE=unknown R_KIND=identity; return 0; }
    else
        unknown_why="$BOOT_WHY"
    fi
    case "$vm" in "$CI_PREFIX"[0-9]*)
        i="${vm#"$CI_PREFIX"}"
        if isnum "$i"; then
            out="$(timeout -k 2 "$READ_BOUND" systemctl --user is-active "$CI_UNIT_PREFIX@$i.service" 2>/dev/null </dev/null)"
            case "$out" in
                active) R_STATE=owned R_KIND=ci R_WHO=ci ;;
                inactive | failed) ;;
                *) [ -n "$unknown_why" ] || unknown_why=ci-unit ;;
            esac
        fi ;;
    esac
    if [ -z "$R_STATE" ]; then
        vl="$(vm_lock_holder_live "$vm")"
        case "$vl" in
            live) R_STATE=owned R_KIND=vmlock R_WHO=vmlock ;;
            dead | none) ;;
            *) [ -n "$unknown_why" ] || unknown_why=vmlock ;;
        esac
    fi
    if [ -z "$R_STATE" ] && [ -n "$R_BOOT" ]; then
        lease_read "$vm" "$R_BOOT"
        case "$L_STATE" in
            live) R_STATE=owned R_KIND=lease R_WHO="$L_WHO" ;;
            unknown) [ -n "$unknown_why" ] || unknown_why=holder ;;
        esac
    fi
    if [ "$R_STATE" = owned ]; then
        [ -n "$R_BOOT" ] && R_AGE=$(((now - start) / 60))
        [ -n "$R_AGE" ] || R_AGE=0
        return 0
    fi
    if [ -n "$unknown_why" ]; then R_STATE=unknown R_KIND="$unknown_why"; return 0; fi
    case "$L_STATE" in
        dead) R_KIND=dead R_AGE=$(((now - L_AGE_FROM) / 60)) ;;
        expired) R_KIND=expired R_AGE=$(((now - L_AGE_FROM) / 60)) ;;
        *)
            if [ $((now - start)) -lt "$BOOTING_SECS" ]; then
                R_STATE=owned R_KIND=booting R_WHO=booting R_AGE=$(((now - start) / 60))
                return 0
            fi
            R_KIND=nolease R_AGE=$(((now - start) / 60)) ;;
    esac
    if ! port="$(forward_port "$vm" "$info")"; then R_STATE=unknown R_KIND=no-forward; return 0; fi
    if ! conns="$(timeout -k 2 "$READ_BOUND" ss -Htn state established "( sport = :$port )" 2>/dev/null </dev/null)"; then
        R_STATE=unknown R_KIND=ss; return 0
    fi
    if [ -n "$conns" ]; then R_KIND=ssh-only R_AGE=$(((now - start) / 60)); fi
    R_STATE=orphan
    return 0
}

scan() {
    local list vm info rc
    S_VM=() S_STATE=() S_KIND=() S_WHO=() S_AGE=() S_BOOT=()
    load_registry || return 4
    list="$(vbox list runningvms)" || return 4
    while IFS= read -r vm; do
        [ -n "$vm" ] || continue
        [ "$(scope_of "$vm")" = out ] && continue
        rc=0; info="$(vbox showvminfo "$vm" --machinereadable)" || rc=$?
        if [ "$rc" -eq 98 ] || [ "$SECONDS" -ge "$DEADLINE" ]; then return 4; fi
        if [ "$rc" -ne 0 ]; then
            R_STATE=unknown R_KIND=showvminfo R_WHO="" R_AGE="" R_BOOT=""
        else
            examine "$vm" "$info"
        fi
        [ "$SECONDS" -lt "$DEADLINE" ] || return 4
        S_VM+=("$vm") S_STATE+=("$R_STATE") S_KIND+=("$R_KIND") S_WHO+=("$R_WHO") S_AGE+=("$R_AGE") S_BOOT+=("$R_BOOT")
    done < <(sed -n 's/^"\(.*\)" {[^}]*}$/\1/p' <<<"$list")
    return 0
}

status_lines() {
    local i
    for i in "${!S_VM[@]}"; do
        case "${S_STATE[$i]}" in
            owned) printf '%s owned %s %s %sm\n' "${S_VM[$i]}" "${S_KIND[$i]}" "${S_WHO[$i]}" "${S_AGE[$i]}" ;;
            orphan) printf '%s orphan %s %sm\n' "${S_VM[$i]}" "${S_KIND[$i]}" "${S_AGE[$i]}" ;;
            *) printf '%s unknown %s\n' "${S_VM[$i]}" "${S_KIND[$i]}" ;;
        esac
    done
}

holder_self() {
    local sid
    if [ -n "${CLAUDE_PID:-}" ]; then
        C_KIND=session C_PID="$CLAUDE_PID"
    else
        sid="$(ps -o sid= -p "$$" 2>/dev/null | tr -d '[:space:]')"
        isnum "$sid" && [ "$sid" -gt 0 ] || return 1
        C_KIND=process C_PID="$sid"
    fi
    isnum "$C_PID" || return 1
    C_ID="$(proc_tree_process_identity "$C_PID")" || return 1
    C_NAME="$(current_session_name 2>/dev/null)" || C_NAME=""
    return 0
}

write_kv() {
    local f="$1"
    shift
    printf '%s\n' "$@" | atomic_write "$f" 2>/dev/null
}

lock_dir() {
    { exec 9>>"$1/.lock"; } 2>/dev/null || return 1
    # prim-ok: a bounded wait (-w) on a fd the caller keeps for its whole update; with_lock scopes a lock to one command and has no deadline
    "${HIMMEL_FLOCK_BIN:-flock}" -w "$READ_BOUND" 9 2>/dev/null
}

cmd_take() {
    local vm="" operator=0 ttl=240 why dir info now f expires old_exp taken kind pid ident rc
    while [ $# -gt 0 ]; do
        case "$1" in
            --operator) operator=1 ;;
            --ttl) [ $# -ge 2 ] || { say "take: --ttl needs minutes"; return 2; }; ttl="$2"; shift ;;
            -*) say "take: unknown flag $1"; return 2 ;;
            *) [ -z "$vm" ] || { say "take: one VM name"; return 2; }; vm="$1" ;;
        esac
        shift
    done
    [ -n "$vm" ] || { say "take: usage: take <vm> [--operator] [--ttl MIN]"; return 2; }
    case "$vm" in */* | .* | *[[:space:]]*) say "take: bad VM name"; return 2 ;; esac
    if ! isnum "$ttl" || [ "$((10#$ttl))" -lt 1 ] || [ "$((10#$ttl))" -gt "$OPERATOR_TTL_MAX" ]; then
        say "take: --ttl must be 1 to $OPERATOR_TTL_MAX minutes"; return 2
    fi
    if why="$(skip_reason)"; then printf '# skipped %s\n' "$why"; return 5; fi
    load_registry || REG_ROWS=""
    [ "$(reg_field "$vm" 2)" = station ] && return 0
    info="$(vbox showvminfo "$vm" --machinereadable)" || { say "take $vm: cannot read the VM"; return 1; }
    boot_of "$info" || { say "take $vm: cannot read the VM's boot ($BOOT_WHY)"; return 1; }
    if [ "$operator" -eq 0 ]; then
        holder_self || { say "take $vm: cannot identify the holder process"; return 1; }
    fi
    dir="$LEASES/$vm"
    if ! mkdir -p "$dir" 2>/dev/null || ! lock_dir "$dir"; then say "take $vm: cannot write $dir"; return 1; fi
    if [ "$(kv "$dir/boot" identity)" != "$BOOT_ID" ]; then
        rm -f "$dir/boot" "$dir"/h-* 2>/dev/null || { say "take $vm: cannot clear the previous boot's holders"; return 1; }
        write_kv "$dir/boot" "pid=$BOOT_PID" "identity=$BOOT_ID" || { say "take $vm: cannot write $dir/boot"; return 1; }
    fi
    now=$(date +%s)
    for f in "$dir"/h-*; do
        [ -f "$f" ] || continue
        kind="$(kv "$f" kind)" pid="$(kv "$f" pid)" ident="$(kv "$f" identity)" expires="$(kv "$f" expires)"
        isnum "$expires" || continue
        if [ "$expires" -le "$now" ]; then rm -f "$f"; continue; fi
        case "$kind" in session | process)
            rc=0; proc_tree_process_identity_matches "$pid" "$ident" || rc=$?
            [ "$rc" -eq 1 ] && rm -f "$f" ;;
        esac
    done
    if [ "$operator" -eq 1 ]; then
        f="$dir/h-operator"
        taken="$(kv "$f" taken)"; isnum "$taken" || taken=$now
        write_kv "$f" kind=operator pid= identity= name=operator "taken=$taken" "renewed=$now" "expires=$((now + 10#$ttl * 60))" \
            || { say "take $vm: cannot write $f"; return 1; }
        return 0
    fi
    f="$dir/h-$C_PID"
    expires=$((now + HOLD_SECS)) taken=$now
    if [ "$(kv "$f" identity)" = "$C_ID" ]; then
        old_exp="$(kv "$f" expires)"; isnum "$old_exp" && [ "$old_exp" -gt "$expires" ] && expires=$old_exp
        taken="$(kv "$f" taken)"; isnum "$taken" || taken=$now
    fi
    write_kv "$f" "kind=$C_KIND" "pid=$C_PID" "identity=$C_ID" "name=$C_NAME" "taken=$taken" "renewed=$now" "expires=$expires" \
        || { say "take $vm: cannot write $f"; return 1; }
    return 0
}

cmd_drop() {
    local vm="${1:-}" dir
    [ -n "$vm" ] && [ $# -eq 1 ] || { say "drop: usage: drop <vm>"; return 2; }
    case "$vm" in */* | .* | *[[:space:]]*) say "drop: bad VM name"; return 2 ;; esac
    dir="$LEASES/$vm"
    [ -d "$dir" ] || return 0
    holder_self || { say "drop $vm: cannot identify the holder process"; return 1; }
    [ -e "$dir/h-$C_PID" ] || return 0
    lock_dir "$dir" || { say "drop $vm: cannot lock $dir"; return 1; }
    rm -f "$dir/h-$C_PID" 2>/dev/null || { say "drop $vm: cannot remove its holder"; return 1; }
    return 0
}

cmd_status() {
    local why rc=0
    if why="$(skip_reason)"; then printf '# skipped %s\n' "$why"; return 5; fi
    scan || rc=$?
    if [ "$rc" -ne 0 ]; then printf '# unreadable\n'; return 4; fi
    status_lines
    return 0
}

cache_write() {
    { date +%s; printf '%s\n' "$@"; } | atomic_write "$LEASES/.tick.last" 2>/dev/null
}

cmd_tick() {
    local why rc=0 i vms="" orph="" stamp keep f entry now
    mkdir -p "$LEASES" 2>/dev/null || { say "tick: cannot write $LEASES"; return 1; }
    { exec 8>>"$LEASES/.tick.lock"; } 2>/dev/null || { say "tick: cannot open the tick lock"; return 1; }
    # prim-ok: a non-blocking try-lock (-n): a tick that finds another running does nothing; with_lock only blocks
    "${HIMMEL_FLOCK_BIN:-flock}" -n 8 || rc=$?
    [ "$rc" -ne 1 ] || return 0
    [ "$rc" -eq 0 ] || { say "tick: cannot take the tick lock (lock call exit $rc)"; return 1; }
    if why="$(skip_reason)"; then cache_write skipped; printf '# skipped %s\n' "$why"; return 5; fi
    scan || rc=$?
    if [ "$rc" -ne 0 ]; then cache_write unreadable; return 4; fi
    now=$(date +%s)
    keep=" "
    for i in "${!S_VM[@]}"; do
        case "${S_STATE[$i]}" in
            owned) entry="${S_VM[$i]}:${S_WHO[$i]}:${S_AGE[$i]}m"; vms="${vms:+$vms,}$entry" ;;
            orphan)
                orph="${orph:+$orph,}${S_VM[$i]}:${S_KIND[$i]}:${S_AGE[$i]}m"
                keep="$keep${S_VM[$i]} "
                stamp="$LEASES/${S_VM[$i]}.stamp"
                if [ "$(kv "$stamp" boot)" != "${S_BOOT[$i]}" ] || ! isnum "$(kv "$stamp" first_seen)"; then
                    write_kv "$stamp" "vm=${S_VM[$i]}" "boot=${S_BOOT[$i]}" "first_seen=$now" "save_failed_at=" \
                        || say "tick: cannot write $stamp"
                fi ;;
            *)
                orph="${orph:+$orph,}${S_VM[$i]}:unknown"
                keep="$keep${S_VM[$i]} " ;;
        esac
    done
    for f in "$LEASES"/*.stamp; do
        [ -f "$f" ] || continue
        entry="${f##*/}"; entry="${entry%.stamp}"
        case "$keep" in *" $entry "*) ;; *) rm -f "$f" ;; esac
    done
    cache_write "vms=$vms" "vmorphan=$orph" || { say "tick: cannot write the cache"; return 1; }
    return 0
}

cmd_scope() {
    [ $# -eq 1 ] && [ -n "$1" ] || { say "scope: usage: scope <vm>"; return 2; }
    load_registry || REG_ROWS=""
    scope_of "$1"
}

cmd_port() {
    local info
    [ $# -eq 1 ] && [ -n "$1" ] || { say "port: usage: port <vm>"; return 2; }
    load_registry || REG_ROWS=""
    if reg_field "$1" 3 >/dev/null; then forward_port "$1" ""; return 0; fi
    skip_reason >/dev/null && return 0
    info="$(vbox showvminfo "$1" --machinereadable)" || return 0
    forward_port "$1" "$info"
    return 0
}

verb="${1:-}"
[ $# -gt 0 ] && shift
case "$verb" in
    take) cmd_take "$@" ;;
    drop) cmd_drop "$@" ;;
    scope) cmd_scope "$@" ;;
    port) cmd_port "$@" ;;
    status) cmd_status "$@" ;;
    tick) cmd_tick "$@" ;;
    *) say "usage: vm-lease.sh take|drop|scope|port|status|tick ..."; exit 2 ;;
esac
