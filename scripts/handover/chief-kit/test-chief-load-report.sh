#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
R="$HERE/chief-load-report.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/chief-load-report.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }

row() {
    printf '{"schema":1,"shift":"%s","workers_mean":%s,"hours":%s,"ctx_start":%s,"ctx_end":%s,"reason":"%s"}\n' "$@"
}
B="$tmp/bucket"; mkdir -p "$B"
{
    row DB 13.0 1.388 87643 459446 fill
    row DC 18.0 1.079 106082 463487 fill
    row DD 20.0 0.736 97623 420825 fill
    row DE 21.5 1.609 99554 458597 fill
    row DF 19.0 0.864 106580 437931 fill
    row DG 17.0 0.955 102888 449391 fill
    row DH 23.5 0.953 95539 480011 operator-asked
} > "$B/chief-load.jsonl"

out="$(python3 "$R" "$B")"; rc=$?
check "the report on the seven review shifts exits 0" "$rc" "0"
check "the report prints about 17,400 tokens per live worker-hour" "$(printf '%s\n' "$out" | grep -c '^tokens per live worker-hour: 17,442$')" "1"
check "the report prints the start-up context" "$(printf '%s\n' "$out" | grep -c '^start-up context (median at the first waiter arm): 99,554$')" "1"
check "the report prints 1.08 h at 18.7 workers" "$(printf '%s\n' "$out" | grep -c '^T(18.7) = 1.08 h')" "1"
check "the report prints one line per shift with its handover reason" "$(printf '%s\n' "$out" | grep -c '^shift D[B-H] .* reason ')" "7"
check "the report carries the last shift's reason" "$(printf '%s\n' "$out" | grep -c '^shift DH .* reason operator-asked$')" "1"

out="$(python3 "$R" "$B/chief-load.jsonl" --last 2)"
check "--last 2 prints the last two shifts" "$(printf '%s\n' "$out" | grep '^shift ' | cut -d' ' -f2 | tr '\n' ' ')" "DG DH "
check "--last 2 pools only those two shifts" "$(printf '%s\n' "$out" | grep -c '^shifts 2 of 2,')" "1"

out="$(python3 "$R" "$B" --workers 40)"
check "--workers sets N for T(N)" "$(printf '%s\n' "$out" | grep -c '^T(40.0) = 0.51 h')" "1"

printf '{"schema":1,"shift":"DX","workers_mean":20,"hours":null,"ctx_start":null,"ctx_end":400000,"reason":"unstated"}\n' >> "$B/chief-load.jsonl"
out="$(python3 "$R" "$B" --last 8)"
check "a row missing a field is listed with dashes" "$(printf '%s\n' "$out" | grep -c '^shift DX workers 20.0 hours - start - end 400000 per-worker-hour - reason unstated$')" "1"
check "a row missing a field is left out of the pooled figures" "$(printf '%s\n' "$out" | grep -c '^shifts 7 of 8,')" "1"

rc=0; python3 "$R" "$tmp/none" >/dev/null 2>&1 || rc=$?
check "a missing record exits 2" "$rc" "2"
printf '{"schema":1,"shift":"DY","workers_mean":0,"hours":1,"ctx_start":1,"ctx_end":2}\n' > "$tmp/empty.jsonl"
rc=0; python3 "$R" "$tmp/empty.jsonl" >/dev/null 2>&1 || rc=$?
check "a record with no usable row exits 3" "$rc" "3"
printf '{"schema":1,"shift":"DZ","workers_mean":2,"hours":1,"ctx_start":5,"ctx_end":5}\n' > "$tmp/flat.jsonl"
check "a shift with no context growth leaves T(N) undefined" "$(python3 "$R" "$tmp/flat.jsonl" | grep -c '^T(2.0) undefined')" "1"
check "the fixture appends a line of invalid UTF-8" "$(printf '\377\376 not utf-8\n' >> "$tmp/flat.jsonl" && echo appended)" "appended"
rc=0; python3 "$R" "$tmp/flat.jsonl" >/dev/null 2>&1 || rc=$?
check "a line of invalid UTF-8 is skipped" "$rc" "0"
printf '{"schema":1,"shift":"DI","workers_mean":2,"hours":1,"ctx_start":5,"ctx_end":1e309}\n' >> "$tmp/flat.jsonl"
out="$(python3 "$R" "$tmp/flat.jsonl")"; rc=$?
check "a non-finite value is listed as a dash and leaves the report running" "$rc $(printf '%s\n' "$out" | grep -c '^shift DI .* end - ')" "0 1"
for w in -1 0 nan inf; do
    rc=0; python3 "$R" "$B" --workers "$w" >/dev/null 2>&1 || rc=$?
    check "--workers $w is a usage error" "$rc" "2"
done

J="$tmp/join"; mkdir -p "$J"
printf '%s\n' \
    '{"schema":1,"shift":"P0","workers_mean":10,"hours":1,"ctx_start":100000,"ctx_end":300000,"reason":"fill"}' \
    '{"schema":2,"shift":"P1","workers_mean":20,"hours":2,"ctx_start":90000,"ctx_end":410000,"reason":"fill","wakes_by_kind":{"tick":2},"boot_calls":9}' \
    '{"schema":2,"shift":"P2","workers_mean":15,"hours":1,"ctx_start":null,"ctx_end":200000,"reason":"unstated","boot_calls":null}' > "$J/chief-load.jsonl"
printf '%s\n' \
    '{"schema":2,"backfill":true,"shift":"B0","workers_mean":null,"hours":3,"ctx_start":80000,"ctx_end":420000,"reason":null}' \
    '{"schema":2,"backfill":true,"shift":"P1","workers_mean":null,"hours":9,"ctx_start":1,"ctx_end":2,"reason":null,"boot_calls":1}' \
    '{"schema":2,"backfill":true,"shift":"P2","workers_mean":null,"hours":9,"ctx_start":70000,"ctx_end":9,"reason":null,"boot_calls":14}' > "$J/chief-load-backfill.jsonl"
out="$(python3 "$R" "$J" --last 10)"; rc=$?
check "the report reads a schema 1 row, a schema 2 row and a backfill row (exit 0)" "$rc $(printf '%s\n' "$out" | grep -c '^shift ')" "0 4"
check "a shift in both files is listed once, with the live row's values" "$(printf '%s\n' "$out" | grep '^shift P1 ')" "shift P1 workers 20.0 hours 2.00 start 90000 end 410000 per-worker-hour 8000 reason fill"
check "a null field of the live row is filled from the backfill row, and only a null one" "$(printf '%s\n' "$out" | grep '^shift P2 ')" "shift P2 workers 15.0 hours 1.00 start 70000 end 200000 per-worker-hour 8666 reason unstated"
check "a shift only the backfill file holds is listed first, its null fields as dashes" "$(printf '%s\n' "$out" | grep '^shift ' | head -n 1)" "shift B0 workers - hours 3.00 start 80000 end 420000 per-worker-hour - reason -"
check "a schema 1 row beside schema 2 rows still reads" "$(printf '%s\n' "$out" | grep -c '^shift P0 workers 10.0 hours 1.00 start 100000 end 300000 per-worker-hour 20000 reason fill$')" "1"
check "the backfill-only row is left out of the pooled figures" "$(printf '%s\n' "$out" | grep -c '^shifts 3 of 4,')" "1"
rc=0; python3 "$R" "$J/chief-load.jsonl" --last 10 > "$tmp/by-file.out" 2>/dev/null || rc=$?
check "naming the live file reads the backfill file beside it, with the same report as the directory form (exit 0)" "$rc $(cmp -s "$tmp/by-file.out" <(printf '%s\n' "$out") && echo same || echo differs)" "0 same"
mkdir -p "$tmp/only-backfill"; cp "$J/chief-load-backfill.jsonl" "$tmp/only-backfill/"
rc=0; python3 "$R" "$tmp/only-backfill" >/dev/null 2>&1 || rc=$?
check "a bucket holding only the backfill file reads (no usable row: exit 3, not 2)" "$rc" "3"
mkdir -p "$tmp/odd"
printf '%s\n' '{"schema":2,"shift":["x"],"workers_mean":1,"hours":1,"ctx_start":1,"ctx_end":9}' '{"schema":2,"shift":{"a":1},"workers_mean":1,"hours":1,"ctx_start":1,"ctx_end":9}' '{"schema":2,"shift":"R1","workers_mean":1,"hours":1,"ctx_start":1,"ctx_end":9}' > "$tmp/odd/chief-load.jsonl"
cp "$tmp/odd/chief-load.jsonl" "$tmp/odd/chief-load-backfill.jsonl"
rc=0; out="$(python3 "$R" "$tmp/odd" 2>&1)" || rc=$?
check "a row whose shift is an array or an object is listed unkeyed, never joined, and does not stop the join (exit 0)" "$rc $(printf '%s\n' "$out" | grep -c '^shift ')" "0 5"
rc=0; python3 "$R" "$J/chief-load.jsnol" >/dev/null 2>&1 || rc=$?
check "a mistyped record name beside a backfill file is an unreadable record (exit 2), not a backfill-only report" "$rc" "2"
printf '{"schema":2,"shift":"Q1","workers_mean":5,"hours":1,"ctx_start":1,"ctx_end":5001}\n{"schema":2,"workers_mean":5,"hours":1,"ctx_start":1,"ctx_end":9}\n{"schema":2,"workers_mean":5,"hours":1,"ctx_start":1,"ctx_end":9}\n{"schema":2,"shift":"Q1","workers_mean":9,"hours":9,"ctx_start":9,"ctx_end":9}\n' > "$tmp/dup.jsonl"
check "a repeated shift counts once, rows with no shift all stay" "$(python3 "$R" "$tmp/dup.jsonl" | grep -c '^shift ')" "3"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
