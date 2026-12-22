#!/usr/bin/env bash
# evidence: a cost ledger enrolled on btrfs keeps its binding when a reboot moves st_dev (57 to 54 on the same file, inode and filesystem, which refused the live T0b paid20 run as ledger-drift), a dev:inode record from before the fix is rebound only while the inode and every booked row still match, and a replaced inode, a symlink swap and a torn ledger still read as drift.
# verify: fix
# mutate: scripts/vm/boat/lib/boat-ledger.sh::printf 'fs:
# not-shown: a real btrfs mount and reboot (https://btrfs.readthedocs.io/en/latest/Subvolumes.html), so st_dev, findmnt and the fsid are shell functions over the real boat-ledger.sh, and boat-run.sh preflight and rebind-ledger end to end, which test-boat-run.sh runs on Linux
# shellcheck disable=SC2329,SC1091
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/vm/boat/lib/boat-ledger.sh ] || fail no-boat-ledger
case_dir="$(mktemp -d "${TMPDIR:?}/ev-13055.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
case_dir="$(cd "$case_dir" && pwd -P)" || fail setup-scratch
trap 'rm -rf "$case_dir"' EXIT
. scripts/vm/boat/lib/boat-ledger.sh || fail setup-lib

real_inode() { if command stat --version >/dev/null 2>&1; then command stat -c %i "$1"; else command stat -f %i "$1"; fi; }
real_owner() { if command stat --version >/dev/null 2>&1; then command stat -c %u:%a "$1"; else command stat -f %u:%Lp "$1"; fi; }
stat() {
    if [ "$1" = -f ]; then echo "$FSID"; return; fi
    case "$2" in
        %d:%i) printf '%s:%s\n' "$DEV" "$(real_inode "$3")" ;;
        %u:%a) real_owner "$3" ;;
        *) return 1 ;;
    esac
}
findmnt() { case "$2" in UUID) echo "$UUID" ;; FSTYPE) echo "$FSTYPE" ;; esac; }
: >"$case_dir/probe"
command mv -T "$case_dir/probe" "$case_dir/probed" 2>/dev/null || mv() { [ "$1" != -T ] || shift; command mv "$@"; }

BTRFS_UUID=00000000-0000-4000-8000-000000000001
enroll() {
    export BOAT_STATE="$case_dir/$1/state" BOAT_ACCOUNTS_DIR="$case_dir/$1/accounts" BOAT_ACCOUNT=acct_1 BOAT_NOW=1797768000
    ledger="$case_dir/$1/ledger/vm-cost.jsonl"
    boat_enroll "$ledger" >/dev/null || fail "setup-enroll-$1"
}
bound() { jq -r .ledger.inode "$(boat_account_record)"; }
shown() { sed 's/:[0-9]*$/:<inode>/'; }
ledger_ok() { boat_ledger_ok "$ledger" "$(bound)"; }
claims=""
expect() {
    local claim="$1" want="$2" label="$3" got
    shift 3
    "$@" >/dev/null 2>&1
    got=$?
    echo "$label: exit $got"
    [ "$got" = "$want" ] || claims+="$claim "
}

DEV=57 FSTYPE=btrfs UUID="$BTRFS_UUID" FSID=00000000000000f1
enroll fresh
echo "enrolled on btrfs at st_dev 57: bound $(bound | shown)"
DEV=54
expect claim-1 0 "same file after a reboot moved st_dev to 54" ledger_ok
cp "$ledger" "$ledger.new" && command mv "$ledger.new" "$ledger"
expect claim-1 2 "another inode at the ledger path" ledger_ok

DEV=57 FSTYPE=ext4 UUID="" FSID=0
enroll legacy
was="$(bound)"
echo "a record from before the fix: bound $(shown <<<"$was")"
DEV=54 FSTYPE=btrfs UUID="$BTRFS_UUID" FSID=00000000000000f1
row="$(jq -cn '{vm: "sbx_000001", usd: 0.004}')"
boat_append run "$(jq -cn --arg r "$row" '{run_id: "run1", entries: [{state: "settled", row: $r}]}')" || fail setup-run
expect claim-2 2 "that record after the reboot, not yet rebound" ledger_ok
expect claim-2 2 "rebind with the booked row missing from the ledger" boat_ledger_rebind
printf '%s\n' "$row" >"$ledger"
expect claim-2 0 "rebind with the same inode and every booked row" boat_ledger_rebind
echo "rebound from $(shown <<<"$was") to $(bound | shown)"
expect claim-2 0 "the rebound ledger" ledger_ok
DEV=61
expect claim-2 0 "the rebound ledger after another reboot" ledger_ok

printf '{"vm":' >>"$ledger"
expect claim-3 2 "a torn line appended" ledger_ok
printf '%s\n' "$row" >"$ledger"
command mv "$ledger" "$ledger.real" && ln -s "$ledger.real" "$ledger"
expect claim-3 2 "a symlink to the same inode at the ledger path" ledger_ok
rm "$ledger" && command mv "$ledger.real" "$ledger"
expect claim-3 0 "the ledger put back" ledger_ok
UUID=11111111-2222-3333-4444-555555555555
expect claim-3 2 "the same inode number on another filesystem" ledger_ok

[ -z "$claims" ] || fail "$(printf '%s\n' "$claims" | tr ' ' '\n' | sort -u | xargs)"
echo "EVIDENCE-CLAIM holds"
