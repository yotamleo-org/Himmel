#!/usr/bin/env bash
# evidence: the station cgroup profile floors the desktop at session.slice MemoryLow 2G with CPUWeight 500 and the user slices at 15G, rendered into the operator's set-property commands
# not-shown: a live station apply, which needs the operator's sudo and a real systemd user manager
# mutate: scripts/station-ops/cgroup/values.json:174
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

out="$(node -e '
const c = require("./scripts/himmelctl/lib/cgroup.js");
const steps = [...c.plan("1a", {}).steps, ...c.plan("2", {}).steps];
process.stdout.write(steps.flatMap((s) => s.forward).join("\n"));
')" || fail "plan did not render"

for want in \
    "set-property user.slice MemoryLow=15G" \
    "set-property user-1000.slice MemoryLow=15G" \
    "set-property user@1000.service MemoryLow=15G" \
    "systemctl --user set-property session.slice MemoryLow=2G CPUWeight=500" \
    "systemctl --user set-property plasma-kwin_wayland.service MemoryLow=1G"; do
    case "$out" in
        *"$want"*) ;;
        *) fail "rendered plan lacks: $want" ;;
    esac
done
echo "EVIDENCE-CLAIM holds: 15G user slices, session.slice 2G + CPUWeight 500, kwin 1G"
