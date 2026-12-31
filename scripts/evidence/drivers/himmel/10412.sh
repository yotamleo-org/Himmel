#!/usr/bin/env bash
# evidence: the chief tick names an armed-resume job whose flow-run ledger row ended with exit 24, and its fire time, and lists no exit-0 job.
# not-shown: a real scheduled arm refusing at fire time, and the live station ledger
# not-shown: the other tick fields, which this driver runs with their probes switched off
set -u
export HIMMEL_SECRETS_KEYRING=off

TICK="scripts/handover/chief-kit/tick.sh"
[ -f "$TICK" ] || { echo "EVIDENCE-CLAIM fails: $TICK is absent at this commit"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-10412.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/h" "$w/handover" "$w/state"

row_start() { printf '{"v":1,"ev":"start","flow":"armed-resume","run_id":"%s","fired_at":"%s","host":null,"lane":"claude","model":null,"task_name":"%s","log_path":null,"pid":1}\n' "$1" "$2" "$3"; }
row_end() { printf '{"v":1,"ev":"end","flow":"armed-resume","run_id":"%s","ended_at":"%s","exit_code":%s,"outcome":"%s","items_processed":null,"note":"x"}\n' "$1" "$2" "$3" "$4"; }

fired="$(date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%SZ)" # gnu-ok: the chief kit and its evidence run on Linux only
{
    row_start ok-1 "$fired" handover-resume-fine; row_end ok-1 "$fired" 0 complete
    row_start bad-1 "$fired" handover-resume-refused; row_end bad-1 "$fired" 24 error
} > "$w/ledger.jsonl"

export HOME="$w/h" HIMMEL_FLOW_RUNS_LEDGER="$w/ledger.jsonl"
export TICK_ARMREFUSED_HOURS=24 TRACKER=none FORGE=none HANDOVER_DIR="$w/handover" TICK_STATE_DIR="$w/state" TICK_TMPDIR="$w" REPO="$PWD"

mkdir -p "$w/bin" && printf '#!/bin/sh\nexit 1\n' > "$w/bin/crontab" && chmod +x "$w/bin/crontab" && export PATH="$w/bin:$PATH"

echo "1. a ledger with one armed-resume job that exited 0 and one that exited 24, two hours ago"
out="$(bash "$TICK" --workers '' 2>&1)"
line="$(printf '%s\n' "$out" | grep -E '^TICK ' | head -n 1)"
field="$(printf '%s\n' "$line" | sed -n -E 's/.* armed-refused=([^ ]*).*/\1/p')"
echo "   armed-refused=${field:-<absent>}"

bad=""
[ "$field" = "handover-resume-refused@${fired:0:16}Z" ] || bad="$bad refused-job-not-named"
case "$line" in *handover-resume-fine*) bad="$bad exit0-job-listed" ;; esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
