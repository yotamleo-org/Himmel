#!/usr/bin/env bash
# evidence: A date hold whose until has passed is released by hold-auto-release.sh with the held label removed and one hold-release row, a date hold still before its until is left held, a second run releases nothing, and a hold on a ticket with a live worker is refused unless --park-worker parks it.
# verify: fix
# mutate: scripts/handover/chief-kit/hold-auto-release.sh::ok=$((ok + 1))
# not-shown: the tick printing hold-released= on a Linux station, which test-tick-fields.sh covers (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13122.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/state/workers"

cat >"$w/jira.sh" <<'EOS'
#!/usr/bin/env bash
cmd="$1"; key="$2"
case "$cmd" in
    edit) case "$3" in --add-labels) echo held > "$FX/labels.$key" ;; --remove-labels) : > "$FX/labels.$key" ;; esac ;;
    get) lab=$(cat "$FX/labels.$key" 2>/dev/null); printf '{"fields":{"status":{"name":"To Do"},"labels":[%s]}}\n' "${lab:+\"$lab\"}" ;;
esac
EOS
# shellcheck disable=SC2016  # $1 and $FX expand when the stub runs
printf '#!/bin/sh\necho "$1" >> "$FX/park.log"\n' >"$w/park.sh"
chmod +x "$w/jira.sh" "$w/park.sh"
export FX="$w" WORKER_SESSION_JIRA_CLI="$w/jira.sh"
export TICKET_HOLD_PARK_CMD="$w/park.sh"
export TICKET_STATUS_STATE_DIR="$w/state"
today=2026-12-21
export HOLD_AUTO_RELEASE_TODAY="$today"
log="$w/state/status-events.jsonl"
for k in EV-1 EV-2; do echo held > "$w/labels.$k"; done
printf '{"ts":"2026-12-01T00:00:00Z","event":"hold","key":"EV-1","owner":"op","reason":"r","kind":"date","until":"2026-12-20","result":"moved"}\n' >> "$log"
printf '{"ts":"2026-12-01T00:00:00Z","event":"hold","key":"EV-2","owner":"op","reason":"r","kind":"date","until":"2026-12-22","result":"moved"}\n' >> "$log"

bad=""
echo "1. first run: EV-1 is past its until, EV-2 is not"
out="$(bash scripts/handover/chief-kit/hold-auto-release.sh 2>&1)"
echo "$out"
[ "$out" = "hold-auto-release=1/1 released=EV-1" ] || bad="$bad first-run-output"
echo "EV-1 label: [$(cat "$w/labels.EV-1")]  EV-2 label: [$(cat "$w/labels.EV-2")]"
[ -z "$(cat "$w/labels.EV-1")" ] || bad="$bad expired-still-held"
[ "$(cat "$w/labels.EV-2")" = held ] || bad="$bad future-released"
echo "hold-release rows: $(grep -c '"event":"hold-release"' "$log")"
[ "$(grep -c '"event":"hold-release"' "$log")" = 1 ] || bad="$bad release-row-count"

echo "2. second run releases nothing"
out="$(bash scripts/handover/chief-kit/hold-auto-release.sh 2>&1)"
echo "[$out]"
[ -z "$out" ] || bad="$bad not-idempotent"

echo "3. a hold on a ticket with a live worker"
doc="$w/EV-3-N1-ev-2026-12-21.md"
printf '# w\n\n## Results\n- 10:00 LIVE x\n' > "$doc"
cat >"$w/lock.sh" <<'EOS'
#!/bin/sh
echo "{\"heartbeat\": \"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}"
exit 11
EOS
cat >"$w/census.sh" <<'EOS'
#!/bin/sh
printf '7\tEV-3-N1-ev-2026-12-21\t\t\n'
EOS
chmod +x "$w/lock.sh" "$w/census.sh"
export TICKET_STATUS_QUEUE_LOCK="$w/lock.sh"
export TICKET_HOLD_PARK_CENSUS="$w/census.sh"
printf '{"leg":"N1","state":"live","doc":"%s"}\n' "$doc" > "$w/state/workers/EV-3.json"
bash scripts/handover/chief-kit/ticket-hold.sh EV-3 --reason r --owner op >"$w/o3" 2>&1
rc=$?
echo "without --park-worker: exit $rc"
[ "$rc" = 3 ] || bad="$bad live-worker-not-refused"
bash scripts/handover/chief-kit/ticket-hold.sh EV-3 --reason r --owner op --park-worker >"$w/o3" 2>&1
rc=$?
echo "with --park-worker: exit $rc, parked leg: $(cat "$w/park.log" 2>/dev/null), record state: $(jq -r .state "$w/state/workers/EV-3.json")"
[ "$rc" = 0 ] && [ "$(jq -r .state "$w/state/workers/EV-3.json")" = parked ] && [ "$(cat "$w/park.log")" = EV-3-N1-ev-2026-12-21 ] || bad="$bad worker-not-parked"

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
exit 0
