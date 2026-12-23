#!/usr/bin/env bash
# ledger-cases.sh — the cost ledger's binding across a reboot, with st_dev, the filesystem UUID and the btrfs fsid faked.
# Usage: ledger-cases.sh <case-dir>. Prints one "ok <name>" or "bad <name>" per check; exit 0 only when all are ok.
# shellcheck disable=SC2329,SC1091
set -u
mkdir -p "$1/fake" || exit 1
CASE="$(cd "$1" && pwd -P)"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/boat-ledger.sh" || exit 1
FAKE="$CASE/fake"
UUID=0b6d7f0e-5c1a-4c0e-9d57-2f3b8a1c4e90
FSID=5fa1c2d3e4b6a798
bad=0 N=0

real_stat() { if command stat --version >/dev/null 2>&1; then command stat -c "$1" "$3"; else command stat -f "$2" "$3"; fi; }
stat() {
    if [ "$1" = -f ]; then cat "$FAKE/fsid"; return; fi
    [ "$1" = -c ] || return 1
    case "$2" in
        %d:%i) printf '%s:%s\n' "$(cat "$FAKE/dev")" "$(real_stat %i %i "$3")" ;;
        %u:%a) real_stat %u:%a %u:%Lp "$3" ;;
        *) return 1 ;;
    esac
}
findmnt() { case "$2" in UUID) cat "$FAKE/uuid" ;; FSTYPE) cat "$FAKE/fstype" ;; esac; }
: >"$FAKE/probe"
command mv -T "$FAKE/probe" "$FAKE/probed" 2>/dev/null || mv() { [ "$1" != -T ] || shift; command mv "$@"; }

t() { local n="$1"; shift; if "$@"; then echo "ok $n"; else echo "bad $n"; bad=1; fi; }
not() { ! "$@"; }
mounted() { printf '%s\n' "$1" >"$FAKE/dev"; printf '%s\n' "$2" >"$FAKE/fstype"; printf '%s\n' "$3" >"$FAKE/uuid"; printf '%s\n' "$4" >"$FAKE/fsid"; }
rebooted() { mounted 54 btrfs "$UUID" "$FSID"; }
bound() { jq -r .ledger.inode "$(boat_account_record)"; }
ledger_ok() { boat_ledger_ok "$(jq -r .ledger.path "$(boat_account_record)")" "$(bound)"; }
enroll() {
    N=$((N + 1))
    export BOAT_STATE="$CASE/$N/state" BOAT_ACCOUNTS_DIR="$CASE/$N/accounts" BOAT_ACCOUNT=acct_1 BOAT_NOW=1797768000
    LEDGER="$CASE/$N/ledger/vm-cost.jsonl"
    boat_enroll "$LEDGER" >/dev/null || { echo "bad enroll $N"; exit 1; }
}
enroll_legacy() {
    mounted 57 "" "" 0
    enroll
    WAS="$(bound)"
    [[ "$WAS" =~ ^57:[0-9]+$ ]] || { echo "bad legacy enroll $N: $WAS"; exit 1; }
}
replace_inode() { cp "$LEDGER" "$LEDGER.new" && command mv "$LEDGER.new" "$LEDGER"; }
swap_for_symlink() { command mv "$LEDGER" "$LEDGER.real" && ln -s "$LEDGER.real" "$LEDGER"; }
unswap() { rm "$LEDGER" && command mv "$LEDGER.real" "$LEDGER"; }
rebind() { REASON="$(boat_ledger_rebind)"; }
refused() {
    local name="$1" reason="$2"
    rebind
    t "$name: rebind refused" test "$?:$REASON" = "2:$reason"
    t "$name: the record keeps its binding" test "$(bound)" = "$WAS"
}

enroll_legacy
t "no UUID: the binding stays dev:inode and holds" ledger_ok
rebooted
t "dev:inode record after a reboot: still drift until rebound" not ledger_ok
rebind
t "btrfs reboot, same inode: rebind succeeds" test "$?:$REASON" = 0:
t "rebind records the UUID, the fsid and the inode" test "$(bound)" = "fs:$UUID:$FSID:${WAS#*:}"
t "rebind records what it replaced" test "$(jq -r .ledger.rebound.from "$(boat_account_record)")" = "$WAS"
t "rebound ledger holds" ledger_ok
mounted 61 btrfs "$UUID" "$FSID"
t "rebound ledger holds across the next reboot" ledger_ok
WAS="$(bound)"
refused "an fs binding" "the record holds no dev:inode binding"
mounted 61 btrfs 11111111-2222-3333-4444-555555555555 "$FSID"
t "another filesystem UUID: drift" not ledger_ok
mounted 61 btrfs "$UUID" 5fa1c2d3e4b6a799
t "another btrfs subvolume: drift" not ledger_ok
mounted 61 btrfs "$UUID" "$FSID"
printf '{"vm":' >"$LEDGER"
t "torn ledger: drift" not ledger_ok
: >"$LEDGER"
t "restored ledger holds" ledger_ok
swap_for_symlink
t "symlink to the same inode: drift" not ledger_ok
unswap
t "unswapped ledger holds" ledger_ok
replace_inode
t "replaced inode: drift" not ledger_ok

mounted 57 btrfs "$UUID" "$FSID"
enroll
t "btrfs enrollment binds the UUID, the fsid and the inode" test "$(bound)" = "fs:$UUID:$FSID:$(real_stat %i %i "$LEDGER")"
rebooted
t "btrfs enrollment holds across a reboot" ledger_ok
replace_inode
t "btrfs enrollment, replaced inode: drift" not ledger_ok
mounted 57 btrfs "" "$FSID"
enroll
t "btrfs with no UUID binds the fsid" test "$(bound)" = "fs::$FSID:$(real_stat %i %i "$LEDGER")"
mounted 54 btrfs "" "$FSID"
t "btrfs with no UUID holds across a reboot" ledger_ok
mounted 57 btrfs "$UUID" 0
N=$((N + 1))
t "btrfs with a zero fsid: no binding" not boat_ledger_bind "$CASE/$N/ledger/vm-cost.jsonl"

enroll_legacy; rebooted; replace_inode
refused "replaced inode" "another inode is at the recorded path"
enroll_legacy; rebooted; swap_for_symlink
refused "symlink swap" "no regular file at the recorded path"
enroll_legacy; mounted 54 ext4 "$UUID" 0
refused "st_dev moved off btrfs" "the device changed on a filesystem that is not btrfs"
mounted 57 ext4 "$UUID" 0
rebind
t "same st_dev on a UUID filesystem: rebind succeeds" test "$?:$(bound)" = "0:fs:$UUID::${WAS#*:}"
enroll_legacy; mounted 54 "" "" 0
refused "no UUID and not btrfs" "the filesystem offers no reboot-stable identity"
enroll_legacy; rebooted; printf '{"vm":' >"$LEDGER"
refused "torn ledger" "the ledger is not a writable JSONL file"
enroll_legacy; rebooted; chmod 664 "$LEDGER"
refused "group-writable ledger" "the ledger is not ours alone to write"
enroll_legacy; rebooted
boat_ledger_identity() { printf 'fs:%s:%s:1\n' "$UUID" "$FSID"; }
refused "ledger replaced during the rebind" "another inode is at the recorded path"
. "$HERE/../lib/boat-ledger.sh" || exit 1

enroll_legacy
row="$(jq -cn '{vm: "sbx_000001", usd: 0.004}')"
boat_append run "$(jq -cn --arg r "$row" '{run_id: "run1", entries: [{state: "settled", row: $r}, {state: "live"}]}')" || { echo "bad seed run"; exit 1; }
rebooted
refused "truncated ledger" "the ledger lacks a booked row"
jq -cn '{vm: "sbx_000001", usd: 9}' >"$LEDGER"
refused "booked row altered" "the ledger lacks a booked row"
printf '%s\n' "$row" >"$LEDGER"
printf '{"entries":' >"$BOAT_STATE/runs/torn.json"
refused "unreadable run record" "a run record is unreadable"
rm "$BOAT_STATE/runs/torn.json"
rebind
t "every booked row present: rebind succeeds" test "$?:$REASON" = 0:
t "booked ledger holds once rebound" ledger_ok

exit "$bad"
