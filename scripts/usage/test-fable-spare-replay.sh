#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/fable-spare-replay.sh"
W="$(mktemp -d -t spare-replay.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then printf 'ok - %s\n' "$1"; else printf "FAIL - %s (expected '%s', got '%s')\n" "$1" "$2" "$3"; fails=$((fails + 1)); fi
}

gen() {
    python3 -I - "$@" > "$W/ledger.jsonl" <<'PY'
import datetime, json, sys
T0 = 1999998000
def iso(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
rows = []
specs = sys.argv[1:]
offsets = (0, 6, 7)
if specs[0] == "--hourly":
    offsets = range(8)
    specs = specs[1:]
for spec in specs:
    login, week, what = spec.split(":")
    start = T0 + int(week) * 604800
    if "=" in what:
        hour, used = what.split("=")
        points = [(int(hour), int(used))]
    else:
        points = [(int(what) + offset, 10) for offset in offsets]
    for hour, used in points:
        rows.append({"ts": iso(start + hour * 3600), "seven_day": str(used), "five_hour": "1", "age": "0",
                     "account": login.lower() * 16, "seven_day_reset": iso(start + 604800),
                     "fable_used": "0", "fable_reset": iso(start + 604800)})
for row in sorted(rows, key=lambda r: r["ts"]):
    print(json.dumps(row))
PY
}
run() { bash "$SUT" --ledger "$W/ledger.jsonl" --from 2033-01-01T00:00:00Z --to 2034-01-01T00:00:00Z "$@"; }
sum_of() { run "$@" | grep '^replay: points='; }
part() { printf '%s\n' "$1" | grep -o " $2=.*" | sed "s/^ $2=//; s/ [a-z_]*=.*//"; }

steady=(A:0:60 A:0:100 A:0:140 B:0:100 B:0:140)
gen --hourly "${steady[@]}"
check 'a steady ledger gives the known episodes and failures' \
    'replay: points=5 cap=2 yes_hours=20 episodes=5 logins=2 failures=0 launches=10 verdict=pass' "$(sum_of)"
check '--cap 1 adds fewer synthetic launches than the default' 5 "$(part "$(sum_of --cap 1)" launches)"

gen --hourly A:0:140
check 'an hour 3 hours after the last sample is skipped' 4 "$(part "$(sum_of)" yes_hours)"
gen --hourly A:0:140 A:0:148 A:0:153
out="$(sum_of)"
check 'adjacent yes hours are one episode' '17 1' "$(part "$out" yes_hours) $(part "$out" episodes)"

gen A:0:100 A:0:140 B:0:100 B:0:140
out="$(sum_of)"
check '4 episodes report not enough data' '4 not enough data' "$(part "$out" episodes) $(part "$out" verdict)"
gen A:0:100 A:1:100 A:2:100 A:3:100 A:4:100 A:5:100
out="$(sum_of)"
check '6 episodes on one login report not enough data' '6 1 not enough data' \
    "$(part "$out" episodes) $(part "$out" logins) $(part "$out" verdict)"

ten=(A:0:100 A:1:100 A:2:100 A:3:100 A:4:100 B:0:100 B:1:100 B:2:100 B:3:100 B:4:100)
nine=(A:0:100 A:1:100 A:2:100 A:3:100 A:4:100 B:0:100 B:1:100 B:2:100 B:3:100)
gen "${ten[@]}" A:0:120=96 B:0:120=96
out="$(sum_of)"
check '2 of 10 episodes failing reports fail' '10 2 fail' "$(part "$out" episodes) $(part "$out" failures) $(part "$out" verdict)"
gen "${ten[@]}" A:0:120=96
out="$(sum_of)"
check '1 of 10 failing reports pass' '10 1 pass' "$(part "$out" episodes) $(part "$out" failures) $(part "$out" verdict)"
gen "${nine[@]}" A:0:120=96
out="$(sum_of)"
check '1 of 9 failing reports fail' '9 1 fail' "$(part "$out" episodes) $(part "$out" failures) $(part "$out" verdict)"

gen A:0:140 A:1:140 A:2:140 B:0:140 B:1:140 A:0:155=96
check 'a reading of 96 % in the last 24 hours before the reset is not a failure' 0 "$(part "$(sum_of)" failures)"

gen A:0:100 A:1:100 A:2:100 B:0:100 B:1:100 A:0:120=80 A:1:120=80 A:2:120=80 B:0:120=80 B:1:120=80
five="$(sum_of --points 5)"; ten_points="$(sum_of --points 10)"
check '--points 5 passes the ledger' '0 pass' "$(part "$five" failures) $(part "$five" verdict)"
check '--points 10 fails the same ledger' '5 fail' "$(part "$ten_points" failures) $(part "$ten_points" verdict)"

gen A:0:100 B:0:160
out="$(run | grep '^replay: unspent' | sed 's/ reset=[^ ]*//' | paste -sd'|' -)"
check 'a login seen only before its reset reports an upper bound; one seen at it, a measured figure' \
    'replay: unspent account=aaaaaaaaaaaaaaaa weekly<=90.0 fable<=100.0|replay: unspent account=bbbbbbbbbbbbbbbb weekly=90.0 fable=100.0' "$out"

gen A:0:100=50 A:0:101=50 A:0:102=50 A:0:103=50 A:0:104=50 A:0:105=50 A:0:106=50 A:0:107=50
out="$(sum_of --points 60)"
check 'a launch still spending after the last sample counts against the episode' '1 1' "$(part "$out" episodes) $(part "$out" failures)"

run --cap x >/dev/null 2>&1
check 'a bad --cap is a usage error' 2 "$?"

if [ "$fails" -eq 0 ]; then echo 'PASS - test-fable-spare-replay.sh'; exit 0; fi
echo "FAIL - test-fable-spare-replay.sh ($fails failure(s))"; exit 1
