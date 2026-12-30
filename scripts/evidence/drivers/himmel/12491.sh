#!/usr/bin/env bash
# evidence: usage-compute.sh aggregates a many-ticket ledger with less than 150 seconds of processor time, with output unchanged but for three added fields (totals.design, totals.build and leg_kind) and the digest over them, merge-on-green.sh starts station-sync in its own app.slice scope, and two failing usage_compute runs raise a pulse ALERT usage_store line.
# verify: fix
# mutate: scripts/observability/station-state-pulse.sh::echo "$message" >&2
# not-shown: a real systemd scope stop (the sandbox has no user bus; systemd-run is a stand-in), worker-event.sh's two launches, the live usage store and a real multi-week stall (https://github.com/yotamleo-org/Himmel; a stubbed usage-compute that fails twice stands in), live transcripts, the --repo join, and macOS
set -u

limit=240
cpu_limit=150
export KP=BETA
want="c37ad00d41da646d530cfbed8580c15673a78cb801381ea6a0ece078b288db7c"

. scripts/lib/prim.sh
d="$(tmpdir)" || exit 1
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/projects/slug" "$d/home"

i=0
while [ "$i" -lt 40 ]; do
    i=$((i + 1))
    {
        printf '{"type":"custom-title","customTitle":"%s-%s-N1-leg","sessionId":"s%s"}\n' "$KP" "$i" "$i"
        printf '{"type":"assistant","sessionId":"s%s","isSidechain":false,"timestamp":"2026-01-01T00:00:02.000Z","requestId":"r%s","message":{"usage":{"input_tokens":%s,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":1}}}\n' "$i" "$i" "$i"
    } > "$d/projects/slug/s$i.jsonl"
done
awk 'BEGIN {
    for (i = 1; i <= 30000; i++)
        printf "{\"kind\":\"finding\",\"ts\":\"2026-01-01T01:00:00Z\",\"branch\":\"feat/beta-%d-x\",\"head\":\"h%d\",\"model\":\"codex\",\"finding_id\":\"f%d\",\"severity\":\"imp\",\"verdict\":\"%s\"}\n",
            (i % 5000) + 1, i, i, (i % 3 == 0 ? "" : (i % 3 == 1 ? "agreed" : "disproved"))
}' > "$d/ledger.jsonl"
echo "fixture: 40 sessions, 30000 CR findings over 5000 tickets; limit ${cpu_limit}s of processor time, stopped after ${limit}s"

TIMEFORMAT='%3U %3S'
{ time HOME="$d/home" timeout "$limit" bash scripts/usage/usage-compute.sh --projects "$d/projects" --ledger "$d/ledger.jsonl" \
    --store "$d/store" --budget-seconds 0 --print > "$d/out.jsonl" 2> "$d/err.log"; } 2> "$d/cpu"
rc=$?
cpu_ms="$(awk '{ gsub(/[.,]/, ""); print $1 + $2 }' "$d/cpu")"
if [ "$rc" -eq 124 ]; then
    echo "usage-compute did not finish inside ${limit}s"
    echo "EVIDENCE-CLAIM fails: aggregation exceeded the ${limit}s limit"
    exit 1
fi
if [ "$rc" -ne 0 ]; then
    tail -n 3 "$d/err.log" # read-sink-ok: the stderr of the fixture run
    echo "EVIDENCE-CLAIM fails: usage-compute exit $rc"
    exit 1
fi
echo "usage-compute used ${cpu_ms} ms of processor time"
if [ "${cpu_ms:-$((cpu_limit * 1000))}" -ge "$((cpu_limit * 1000))" ]; then
    echo "EVIDENCE-CLAIM fails: aggregation used ${cpu_limit}s of processor time or more"
    exit 1
fi
jq -c 'select(has("legs"))' "$d/out.jsonl" > "$d/tickets.jsonl"
if ! jq -e -s 'all(.[]; .totals | (.design | type) == "object" and (.build | type) == "object") and ([.[].legs[]] | length > 0 and all(.[]; has("leg_kind") and (.leg_kind | IN(null, "design", "build"))))' "$d/tickets.jsonl" >/dev/null; then
    echo "EVIDENCE-CLAIM fails: totals.design or totals.build is not an object, a leg_kind is missing or invalid, or no record has a leg"
    exit 1
fi
jq -c 'del(.totals.design, .totals.build, .digest) | del(.legs[].leg_kind)' "$d/tickets.jsonl" > "$d/compared.jsonl"
got="$(sha256sum < "$d/compared.jsonl" | cut -d' ' -f1)"
echo "usage-compute finished inside ${limit}s: $(jq -s length "$d/tickets.jsonl") ticket records"
echo "records sha256, code of 42d75df23a, without digest and the added fields: $want"
echo "records sha256, this ref: $got"
if [ "$got" != "$want" ]; then
    echo "EVIDENCE-CLAIM fails: the records differ from the old code's"
    exit 1
fi

jq -c 'del(.digest)' "$d/tickets.jsonl" > "$d/bodies.jsonl"
jq -r '.digest' "$d/tickets.jsonl" > "$d/digests"
if ! python3 -I -c 'import hashlib, sys
bodies = open(sys.argv[1], "rb").read().splitlines()
digests = open(sys.argv[2], newline="").read().split("\n")[:-1]
sys.exit(not bodies or digests != [hashlib.sha256(b).hexdigest() for b in bodies])' "$d/bodies.jsonl" "$d/digests"; then
    echo "EVIDENCE-CLAIM fails: a record digest does not match its record"
    exit 1
fi

mkdir -p "$d/bin"
cat > "$d/bin/systemd-run" <<'EOF'
#!/usr/bin/env bash
args="$*"
while [ "$#" -gt 0 ]; do case "$1" in --) shift; break ;; -*) shift ;; *) break ;; esac; done
[ "${1:-}" = true ] || export LAUNCHED_BY="systemd-run ${args%% -- *}"
exec "$@"
EOF
cat > "$d/station" <<'EOF'
#!/usr/bin/env bash
echo "station-sync $* started by: ${LAUNCHED_BY:-setsid only, inside the worker cgroup}"
EOF
chmod +x "$d/bin/systemd-run" "$d/station"
eval "$(sed -n '/^trigger_station_post_merge() {/,/^}/p' scripts/handover/merge-on-green.sh)"
# shellcheck disable=SC2034
(
    PATH="$d/bin:$PATH"
    nwo=o/r HIMMEL_PUBLIC_ORIGIN_NWO=o/r himmel_repo="$PWD" MOG_DONE_CHECK=true MOG_STATION="$d/station" MOG_STATION_LOG="$d/station.log"
    trigger_station_post_merge 1
    wait
)
cat "$d/station.log" # read-sink-ok: the log of the fixture station
if ! grep -q 'started by: systemd-run .*--slice=app.slice' "$d/station.log"; then
    echo "EVIDENCE-CLAIM fails: station-sync shares the worker's scope and dies when it stops"
    exit 1
fi
mkdir -p "$d/ss/store"
printf '#!/bin/sh\necho fixture\n' > "$d/ss/git"
printf 'exit 0\n' > "$d/ss/alert"
cat > "$d/ss/usage" <<'EOS'
#!/usr/bin/env bash
echo "usage-compute: simulated stall" >&2
exit 3
EOS
chmod +x "$d/ss/git" "$d/ss/usage"
pulse() {
    unset SS_STATE SS_HEALTH_DIR SS_STATE_HEALTH_REGISTRY SS_USAGE_DIAG_DIR SS_USAGE_NOW
    unset PULSE_HEALTH_DIR PULSE_CHIEF_TARGET PULSE_TIMEOUT
    HOME="$d/home" HIMMEL_TEST_FIXTURE=1 PULSE_REPO="$PWD" PULSE_STATE_DIR="$d/ss/state" \
        PULSE_GIT="$d/ss/git" PULSE_ALERT="$d/ss/alert" PULSE_BRANCHES="/bin/true" PULSE_SYNC="/bin/true" \
        PULSE_USAGE="$d/ss/usage" HIMMEL_USAGE_STORE="$d/ss/store" \
        bash scripts/observability/station-state-pulse.sh run 2>&1
}
first="$(pulse)"
second="$(pulse)"
echo "first failing pulse: $(printf '%s\n' "$first" | grep -c '^ALERT usage_store') alert lines"
printf '%s\n' "$second" | grep '^ALERT usage_store' | sed 's/ diag=.*//'
if printf '%s\n' "$first" | grep -q '^ALERT usage_store'; then
    echo "EVIDENCE-CLAIM fails: a first failing usage_compute run already raised an ALERT"
    exit 1
fi
if ! printf '%s\n' "$second" | grep -q '^ALERT usage_store .*consecutive_failures=2 last_rc=3'; then
    echo "EVIDENCE-CLAIM fails: two failing usage_compute runs raised no ALERT"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
