#!/usr/bin/env bash
# evidence: the station pulse reports a handover folder it cannot look up instead of passing with an empty one, and names why it skipped the usage build.
# verify: fix
# mutate: scripts/observability/station-state-pulse.sh::if [ -z "$root" ]; then step_done owe_spool 1
# not-shown: a real timer and its environment, the dangling config links and the heal skip (the suites hold those rows), macOS
set -uo pipefail

repo="$PWD"
[ -f scripts/observability/station-state-pulse.sh ] || { echo "setup: no pulse script"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13543.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/state/usage/.lock" "$w/state/cp" "$w/bucket" || { echo "setup: fixture folders"; exit 2; }
: > "$w/bucket/chief-a.md"
printf '{"chiefs":{"chief-a":{"state":"active","doc":"%s"}},"epochs":{},"v":1}\n' "$w/bucket/chief-a.md" > "$w/state/cp/chief-target.json"
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/quiet"
chmod +x "$w/quiet"

out="$(env HOME="$w/home" HIMMEL_TEST_FIXTURE=1 HIMMEL_STATE_HEALTH_ALLOW_DIR="$w" JIRA_PROJECT_KEY="ACME" HANDOVER_DIR="$w/no-such-folder" \
    HIMMEL_USAGE_STORE="$w/state/usage" PULSE_STATE_DIR="$w/state" PULSE_REPO="$repo" PULSE_UNIT_DIR="$w/units" \
    PULSE_SYNC="$w/quiet" PULSE_OWED="$w/quiet" PULSE_USAGE="$w/quiet" PULSE_CHIEF_LOAD="$w/quiet" PULSE_JIRA="$w/quiet" \
    PULSE_BOARD="$w/quiet" PULSE_BRANCHES="$w/quiet" PULSE_ALERT="$w/quiet" PULSE_GIT="$w/quiet" \
    bash scripts/observability/station-state-pulse.sh run 2>&1)"
rc=$?
spool="$(cat "$w/state/health/owe_spool.json" 2>/dev/null)"
usage="$(cat "$w/state/health/usage.json" 2>/dev/null)"
printf 'pulse rc=%s\n%s\nowe_spool: %s\nusage: %s\n' "$rc" "$out" "$spool" "$usage"

case "$spool" in *'"last_rc":1'*) ;; *) echo "EVIDENCE-CLAIM fails: a handover folder that cannot be looked up is not a failure"; exit 1 ;; esac
case "$spool" in *"cannot look up the handover folder"*) ;; *) echo "EVIDENCE-CLAIM fails: the failed lookup is not named"; exit 1 ;; esac
case "$usage" in *'"note":"skipped:store-locked"'*) ;; *) echo "EVIDENCE-CLAIM fails: the skip has no reason"; exit 1 ;; esac
echo "EVIDENCE-CLAIM holds"
