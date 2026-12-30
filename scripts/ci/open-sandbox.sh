#!/usr/bin/env bash
# Allows unprivileged user namespaces, then opens a sandbox with the tool the job's tests use, so one that cannot open is named here.
# usage: open-sandbox.sh unshare|bwrap (exit 0 opens, 1 cannot open, 2 usage)
# Platform guard: Linux CI runners only.
set -u
case "${1:-}" in
    unshare) open=(unshare -rn sh -c 'ip link set lo up') ;;
    bwrap) open=(bwrap --die-with-parent --unshare-pid --unshare-net --ro-bind / / --dev /dev --proc /proc true) ;;
    *) echo "usage: open-sandbox.sh unshare|bwrap" >&2; exit 2 ;;
esac
sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 || true
if ! why="$("${open[@]}" 2>&1)"; then
    echo "::error::the sandbox cannot be opened ($1): ${why:-no message}" >&2
    exit 1
fi
echo "the sandbox opens ($1)"
