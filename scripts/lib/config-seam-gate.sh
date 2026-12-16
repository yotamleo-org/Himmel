#!/usr/bin/env bash
# The seam gate for the config test seams: HIMMEL_POLICY_FOLLOWS_HOME (policy-home.cjs) and
# HIMMELCTL_OPERATOR_PROC (himmelctl/lib/operator-gate.js). Run, not sourced: exit 0 honour, 96 refuse.
case "${BASH_SOURCE[0]}" in */*) _csg_dir="${BASH_SOURCE[0]%/*}" ;; *) _csg_dir=. ;; esac
_csg_lib="$_csg_dir/chokepoint-seam-guard.sh"
# shellcheck source=scripts/lib/chokepoint-seam-guard.sh
if ! { [ -r "$_csg_lib" ] && . "$_csg_lib"; }; then
    echo "config-seam-gate.sh: cannot load $_csg_lib - refusing" >&2
    exit 96
fi
chokepoint_seam_guard scripts/lib/config-seam-gate.sh || exit 96
exit 0
