#!/usr/bin/env bash
# evidence: reap-orphan-scopes.sh stops a himmel-batch-suite scope whose launcher and parent are both gone, and leaves a scope whose parent is still alive running
# verify: fix
# mutate: scripts/station-ops/reap-orphan-scopes.sh::alive "$pp" && return 1
set -u
# not-shown: a real systemd --user scope on a Linux station (https://www.freedesktop.org/software/systemd/man/latest/systemd-run.html); systemctl and the process table are stubs

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src=scripts/station-ops/reap-orphan-scopes.sh
[ -f "$src" ] || fail "reap-orphan-scopes.sh is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-12954.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/state/cgroup-scopes" "$w/proc/7002"

# shellcheck disable=SC2016  # the stub body expands when the stub runs
printf '%s\n' '#!/usr/bin/env bash' \
  'printf "%s\n" "$*" >> "$STUB_CALLS"' \
  '[ "$1" = --user ] || exit 64' \
  'case "$2" in list-units) cat "$STUB_UNITS" ;; stop) [ -n "${3:-}" ] || exit 64 ;; *) exit 64 ;; esac' > "$w/systemctl"
chmod +x "$w/systemctl"

dead=himmel-batch-suite-7001-1700000000.scope
kept=himmel-batch-suite-7003-1700000000.scope
printf '%s loaded active running x\n' "$dead" > "$w/units"
printf '%s loaded active running y\n' "$kept" >> "$w/units"
printf 'launcher_pid=7001\nparent_pid=7000\n' > "$w/state/cgroup-scopes/$dead.meta"
printf 'launcher_pid=7003\nparent_pid=7002\n' > "$w/state/cgroup-scopes/$kept.meta"
: > "$w/calls"

STUB_CALLS="$w/calls" STUB_UNITS="$w/units" REAP_SCOPES_SYSTEMCTL="$w/systemctl" \
  REAP_SCOPES_STATE_DIR="$w/state" REAP_SCOPES_PROC_DIR="$w/proc" bash "$src" > "$w/out" 2>&1

bad=""
echo "== the scope with a dead launcher and dead parent"
if grep -q "stop $dead" "$w/calls"; then echo "   stopped"; else echo "   not stopped"; bad="$bad orphan-not-reaped"; fi
echo "== the scope whose parent is alive"
if grep -q "stop $kept" "$w/calls"; then echo "   stopped by mistake"; bad="$bad live-reaped"; else echo "   left running"; fi

if [ -z "$bad" ]; then
  echo "EVIDENCE-CLAIM holds"
  exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
