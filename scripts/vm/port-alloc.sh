#!/usr/bin/env bash
# port-alloc.sh — loopback port allocator for the after-report VM clones; sourced by after-report.sh, read-only VBoxManage.
# Platform guard (linux-only): shells out to `VBoxManage list`/`showvminfo` on the Linux station.
set -uo pipefail

: "${HIMMEL_VM_AR_BASE_PORT:=2231}"

vm_ar_claimed_ports() {
    local vbm="${VBOXMANAGE_PATH:-VBoxManage}"
    if ! command -v "$vbm" >/dev/null 2>&1; then
        echo "vm_ar_claimed_ports: '$vbm' not found on PATH — cannot enumerate claimed ports" >&2
        return 1
    fi
    local list_out
    if ! list_out=$("$vbm" list vms 2>/dev/null); then
        echo "vm_ar_claimed_ports: '$vbm list vms' failed — cannot enumerate claimed ports" >&2
        return 1
    fi
    local line vm
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        vm="${line#\"}"
        vm="${vm%%\"*}"
        [ -n "$vm" ] || continue
        local vm_info
        if ! vm_info=$("$vbm" showvminfo "$vm" --machinereadable 2>/dev/null); then
            echo "vm_ar_claimed_ports: '$vbm showvminfo $vm' failed — cannot enumerate its claimed ports" >&2
            return 1
        fi
        grep -E '^Forwarding\([0-9]+\)=' <<< "$vm_info" \
            | sed -E 's/^Forwarding\([0-9]+\)="?//; s/"$//' \
            | awk -F',' '{ if (NF >= 4) print $4 }'
    done <<<"$list_out"
    return 0
}

vm_ar_next_ports() {
    local count="${1:?vm_ar_next_ports: count required}"
    case "$count" in ''|*[!0-9]*) echo "vm_ar_next_ports: count must be a non-negative integer, got '$count'" >&2; return 2 ;; esac
    local claimed
    if ! claimed=$(vm_ar_claimed_ports); then
        echo "vm_ar_next_ports: could not enumerate claimed ports — refusing to allocate (fail closed, CR finding codex-5)" >&2
        return 1
    fi
    local port=$HIMMEL_VM_AR_BASE_PORT found=0
    while [ "$found" -lt "$count" ]; do
        if ! grep -qx "$port" <<< "$claimed"; then
            printf '%s\n' "$port"
            claimed="${claimed}
${port}"
            found=$((found + 1))
        fi
        port=$((port + 1))
    done
}

vm_ar_vm_exists() {
    local name="${1:?vm_ar_vm_exists: name required}"
    local vbm="${VBOXMANAGE_PATH:-VBoxManage}"
    command -v "$vbm" >/dev/null 2>&1 || return 1
    local out
    out=$("$vbm" list vms 2>/dev/null | grep -F "\"$name\"")
    [ -n "$out" ]
}
