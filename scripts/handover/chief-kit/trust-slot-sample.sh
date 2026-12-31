#!/usr/bin/env bash
# trust-slot-sample.sh - the slot sampler of the 24-hour trust run (plan section 7 of the 24-hour trust run plan, sampler 2).
# PLATFORM GUARD: the chief kit is Linux-only. Needs python3.
set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
trust-slot-sample.sh - are free worker slots filled? It writes nothing.

usage: trust-slot-sample.sh [--workers-from MANIFEST] [--doc CHIEF_DOC] [--launch-refusals FILE]
                            [--since ISO] [--now ISO]

One JSON row: ts, cap, live, free, fleet_reason, listed, started, refused, silent. silent names the
listed tickets that neither started nor were refused while a slot was free.
While a fleet hold or a dispatch pause stands, fleet_reason names it and silent stays empty.
--since defaults to 15 minutes before --now: pass the time of the last sample.

env:  HIMMEL_LAUNCH_REFUSALS  the default of --launch-refusals (else ~/.himmel/launch-refusals.jsonl)
exit: 0; 2 usage; 3 UNKNOWN <what>, a source could not be read and no row is printed
HELP
        exit 0 ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    printf 'usage: trust-slot-sample.sh [--workers-from MANIFEST] [--doc CHIEF_DOC] [--launch-refusals FILE] [--since ISO] [--now ISO]\n' >&2
    exit 2
}

dispatch_args=()
refusals="${HIMMEL_LAUNCH_REFUSALS:-$HOME/.himmel/launch-refusals.jsonl}"
since=""
now=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --workers-from) [ "$#" -ge 2 ] || usage; dispatch_args+=(--workers-from "$2"); shift 2 ;;
        --doc) [ "$#" -ge 2 ] || usage; dispatch_args+=(--doc "$2"); shift 2 ;;
        --launch-refusals) [ "$#" -ge 2 ] || usage; refusals="$2"; shift 2 ;;
        --since) [ "$#" -ge 2 ] || usage; since="$2"; shift 2 ;;
        --now) [ "$#" -ge 2 ] || usage; now="$2"; shift 2 ;;
        *) usage ;;
    esac
done
[ -n "$now" ] || now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"  # gnu-ok: chief kit is Linux-only

preflight="${TRUST_SLOT_PREFLIGHT_CMD:-$HERE/../../lib/usage-preflight.sh}"
dispatch="${TRUST_SLOT_DISPATCH_CMD:-$HERE/next-dispatchable.sh}"

unknown=()
pf_rc=0
pf_out="$(bash "$preflight" 2>&1)" || pf_rc=$?
[ "$pf_rc" -eq 0 ] || unknown+=("fleet")
fleet="$(printf '%s\n' "$pf_out" | sed -n -E 's/.*FLEET .*total=([0-9]+)\/([0-9]+).*/\1 \2/p' | tail -n 1)"
[ -n "$fleet" ] || { [ "$pf_rc" -ne 0 ] || unknown+=("fleet"); }
verdict="$(printf '%s\n' "$pf_out" | sed '/^[[:space:]]*$/d' | tail -n 1)"

dp_rc=0
dp_out="$(bash "$dispatch" --why --dispositions ${dispatch_args[@]+"${dispatch_args[@]}"} 2>/dev/null)" || dp_rc=$?  # swallow-ok: the rc is kept in dp_rc and read on the next line
if grep -q -E '^# (quota-pause|gh-stall)|open PRs unknown|live workers unknown' <<< "$dp_out" || [ "$dp_rc" -ne 0 ]; then
    unknown+=("dispatcher")
fi
[ -r "$refusals" ] || unknown+=("launch-refusals")

if [ "${#unknown[@]}" -gt 0 ]; then
    for u in "${unknown[@]}"; do printf 'UNKNOWN %s\n' "$u"; done
    exit 3
fi

read -r -d '' PY <<'PYEOF' || true  # swallow-ok: read -d '' exits 1 at the end of the heredoc
import datetime, json, os, re, sys

KEY = re.compile(r'^[A-Z][A-Z0-9_]*-\d+')


def utc(s):
    return datetime.datetime.fromisoformat(s.replace('Z', '+00:00')).astimezone(datetime.timezone.utc)


now = utc(os.environ['TS_NOW'])
since = utc(os.environ['TS_SINCE']) if os.environ['TS_SINCE'] else now - datetime.timedelta(minutes=15)
live, cap = (int(x) for x in os.environ['TS_FLEET'].split())
free = max(cap - live, 0)
verdict = os.environ['TS_VERDICT']
fleet_reason = None if verdict == 'PROCEED' else verdict

listed = []
for ln in os.environ['TS_DISPATCH'].split('\n'):
    m = re.match(r'^# disposition (\S+) listed\b', ln)
    if m and m.group(1) not in listed:
        listed.append(m.group(1))

started, refused = [], []
with open(os.environ['TS_REFUSALS'], encoding='utf-8') as fh:
    for ln in fh:
        try:
            r = json.loads(ln)
            ts = utc(r['ts'])
        except (ValueError, KeyError, TypeError):
            continue
        if not isinstance(r, dict) or not (since <= ts < now):
            continue
        m = KEY.match(str(r.get('name') or os.path.basename(str(r.get('doc') or ''))))
        if not m or m.group(0) not in listed:
            continue
        key = m.group(0)
        if r.get('outcome') == 'attempt-started' and key not in started:
            started.append(key)
        elif r.get('outcome') == 'refused':
            refused.append(dict(key=key, reason=r.get('reason') or r.get('cause') or ''))

silent = []
if free > 0 and fleet_reason is None:
    refused_keys = set(r['key'] for r in refused)
    silent = [k for k in listed if k not in started and k not in refused_keys]

print(json.dumps(dict(ts=now.strftime('%Y-%m-%dT%H:%M:%SZ'), cap=cap, live=live, free=free, fleet_reason=fleet_reason,
                      listed=listed, started=started, refused=refused, silent=silent)))
PYEOF

TS_NOW="$now" TS_SINCE="$since" TS_FLEET="$fleet" TS_VERDICT="$verdict" TS_DISPATCH="$dp_out" TS_REFUSALS="$refusals" \
    python3 -I -c "$PY" || {
    printf 'UNKNOWN sampler-error\n'
    exit 3
}
