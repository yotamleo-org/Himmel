#!/usr/bin/env bash
# evidence: an armed nightly drift-fix job with an old job file is named by the update and the doctor, and the update re-arms it with its own times and model.
# verify: fix
# mutate: scripts/himmel-update.sh::        drift-fix-cadence) _driftfix_rearm_args "$bat_dir" ;;
# not-shown: a real crontab (https://man7.org/linux/man-pages/man5/crontab.5.html) and a real re-arm: stubs stand in for both
set -uo pipefail

repo="${EVIDENCE_REPO:-$PWD}"
cd "$repo" || exit 2
w="$(mktemp -d "${TMPDIR:?}/ev-13952.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/job" "$w/none" "$w/root/scripts/upstreams" || exit 2
export HOME="$w/home" USERPROFILE=""
for v in PIPELINE_BAT_DIR GRAPHMAP_BAT_DIR QMD_CADENCE_BAT_DIR UPSTREAMWATCH_BAT_DIR GRAPH_CHOICES_BAT_DIR STEERING_CULL_RUNNER_DIR; do
    export "$v=$w/none"
done
export DRIFTFIX_BAT_DIR="$w/job" DRIFTFIX_CRONTAB="$w/crontab" HIMMEL_REARM_ROOT="$w/root"
printf '#!/bin/sh\n# himmel-cadence-runner-format: 1\n    /bin/claude --model opus run < /dev/null\n' >"$w/job/drift-fix.sh"
printf '#!/bin/sh\necho "15 06 * * * /x/d.sh # HIMMEL-DriftFix"\necho "45 07 * * * /x/r.sh # HIMMEL-ForkResync"\n' >"$w/crontab"
printf '#!/usr/bin/env bash\necho "$*" >>"%s"\necho ARMED\n' "$w/arm.log" >"$w/root/scripts/upstreams/drift-fix-cadence.sh"
chmod +x "$w/crontab"

echo "1. the update, applying"
update="$(HIMMEL_UPDATE_LIB=1 . "$repo/scripts/himmel-update.sh" && report_cadence_stale apply 2>&1)"
armed="$(cat "$w/arm.log" 2>/dev/null)"
bad=""
case "$update" in
    *"drift-fix-cadence runners were STALE"*"re-armed"*) echo "   update named the stale drift-fix job and reported re-arming it" ;;
    *) bad="$bad update message" ;;
esac
if [ "$armed" = "arm --force --time 06:15 --resync-time 07:45 --model opus" ]; then
    echo "   kept 06:15, 07:45 and opus"
else
    bad="$bad arm arguments"
fi
echo "2. the doctor"
doctor="$(bash scripts/himmel-doctor.sh --only C8 --root "$repo" --no-color 2>&1 | grep C8-cadence)"
case "$doctor" in *"drift-fix-cadence runners are stale"*) echo "   doctor named the stale drift-fix job" ;; *) bad="$bad doctor" ;; esac
if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
