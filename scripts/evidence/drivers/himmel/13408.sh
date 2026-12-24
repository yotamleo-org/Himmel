#!/usr/bin/env bash
# evidence: the VM scripts know himmel-or-1 as a registered test VM on ssh port 2239, and a name that is not in the registry stays unknown.
# verify: feature
# mutate: scripts/lib/vms.json::"himmel-or-1"
# not-shown: the VM itself, a linked clone (https://www.virtualbox.org/manual/ch08.html#vboxmanage-clonevm) that is made only after this row is on main; an ssh connection or a model start on it
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

lease=scripts/vm/vm-lease.sh
[ -f "$lease" ] || fail "no checkout"

got="$(bash "$lease" scope ubuntu_new) $(bash "$lease" port ubuntu_new)"
echo "ubuntu_new: $got"
[ "$got" = "save 2222" ] || fail "control: ubuntu_new reads [$got], want [save 2222]"

got="$(bash "$lease" scope himmel-or-9) $(bash "$lease" port himmel-or-9)"
echo "himmel-or-9: $got"
[ "$got" = "show " ] || fail "control: the unregistered himmel-or-9 reads [$got], want [show ]"

got="$(bash "$lease" scope himmel-or-1) $(bash "$lease" port himmel-or-1)"
echo "himmel-or-1: $got"
[ "$got" = "save 2239" ] || fail "himmel-or-1 reads [$got], want [save 2239]"

echo "EVIDENCE-CLAIM holds"
exit 0
