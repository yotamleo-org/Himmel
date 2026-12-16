#!/usr/bin/env bash
# evidence: himmelctl cgroup precheck --host refuses ManagedOOMMemoryPressure=kill while systemd-oomd.service is inactive and names the operator enable command, passes once oomd is active, and cgroup-units.sh nice-recipe prints a nice 10 ananicy rule that leaves kwin_wayland and plasmashell alone.
# mutate: scripts/himmelctl/lib/cgroup.js:882
# not-shown: a real systemd-oomd, a real negative-nice worker scope, the live ananicy-cpp daemon and the host's /etc/ananicy.d
set -u

repo="$PWD"
[ -f "$repo/scripts/himmelctl/bin.js" ] || { echo "setup: no himmelctl"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-12806.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""
ctl() { HOME="$w" HIMMEL_CGROUP_STATE_DIR="$w/state" HIMMEL_CGROUP_ROOT="$w/cg" node "$repo/scripts/himmelctl/bin.js" cgroup "$@"; }

printf 'Id=himmel-batch.slice\nManagedOOMMemoryPressure=kill\n\nId=systemd-oomd.service\nActiveState=inactive\n' >"$w/off.txt"
printf 'Id=himmel-batch.slice\nManagedOOMMemoryPressure=kill\n\nId=systemd-oomd.service\nActiveState=active\n' >"$w/on.txt"

echo "== precheck --host while oomd is inactive and a slice asks for kill"
out="$(ctl precheck --host --show-from "$w/off.txt" 2>&1)"
rc=$?
echo "   exit $rc, ${out:-no output}"
[ "$rc" = 1 ] || bad="$bad inactive-oomd-allowed"
case "$out" in *"sudo systemctl enable --now systemd-oomd.service"*) ;; *) bad="$bad no-operator-command" ;; esac # t13b-ok: only matches the printed operator command, runs nothing

echo "== precheck --host once oomd is active"
out="$(ctl precheck --host --show-from "$w/on.txt" 2>&1)"
rc=$?
echo "   exit $rc, ${out:-no output}"
[ "$rc" = 0 ] || bad="$bad active-oomd-refused"

echo "== the nice recipe"
out="$(bash "$repo/scripts/station-ops/cgroup-units.sh" nice-recipe 2>&1)"
rc=$?
[ "$rc" = 0 ] || bad="$bad recipe-exit"
case "$out" in *'"nice": 10'*"99-himmel-workers.rules"* | *"99-himmel-workers.rules"*'"nice": 10'*) echo "   rule file and nice 10 present" ;; *) bad="$bad recipe-content" ;; esac
case "$out" in *'"name": "kwin_wayland"'* | *'"name": "plasmashell"'* | *'"nice": -'*) bad="$bad desktop-downgraded" ;; esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
