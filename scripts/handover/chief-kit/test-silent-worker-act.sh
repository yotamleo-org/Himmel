#!/usr/bin/env bash
# test-silent-worker-act.sh — silent-worker-act.sh owes a message for a silent worker with a live
# window past bound one, owes a row for a worker with no live window past bound two, never
# ends a live window but quotes its last words from its transcript, owes a row on any failed step, acts the same under a succession signal,
# and leaves a worker with a fresh doc write alone.
# The process census is stubbed
# (SILENT_ACT_CENSUS); owe.sh and append-results.sh are real,
# run on fixtures. bash 3.2-safe.
#
# SILENT_ACT overrides the script under test (the RED control).
#
# Run: bash scripts/handover/chief-kit/test-silent-worker-act.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ACT="${SILENT_ACT:-$HERE/silent-worker-act.sh}"

fails=0
check() {
    if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (want '$2' got '$3')"; fails=$((fails + 1)); fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/silent-worker-act-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
LIVE_PID=""
trap '[ -z "$LIVE_PID" ] || kill "$LIVE_PID" 2>/dev/null; rm -rf "$WORK"' EXIT

NOW="$(date +%s)"
touch_at() { local e=$1; shift; touch -d "@$e" "$@" 2>/dev/null || touch -t "$(date -r "$e" +%Y%m%d%H%M.%S)" "$@"; }
old() { touch_at "$((NOW - $2 * 60))" "$1"; }

BUCKET="$WORK/bucket"; mkdir -p "$BUCKET"
CHIEF_DOC="$BUCKET/DEMO-chief-2026-11-25.md"
printf '# chief\n\n## Results\n\n- 10:00 LIVE - x\n' > "$CHIEF_DOC"
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do
    f="$BUCKET/DEMO-$n-N$n-w-2026-11-25.md"
    printf '# worker\n\n## Results\n\n- 10:00 LIVE - x\n' > "$f"
    [ "$n" -eq 2 ] || old "$f" 161
done
W() { echo "$BUCKET/DEMO-$1-N$1-w-2026-11-25.md"; }
MANIFEST="$BUCKET/DEMO-chief-2026-11-25.fleet.json"
rows=""
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do rows="$rows${rows:+,}{\"doc\":\"$(W $n)\",\"label\":\"N$n\",\"lane\":\"native\"}"; done
printf '{"schema":1,"workers":[%s]}\n' "$rows" > "$MANIFEST"

sleep 600 &
LIVE_PID=$!
cat > "$WORK/census.sh" <<'EOF'
#!/usr/bin/env bash
cat "$WORK/census.txt"  # read-sink-ok: the suite's own census fixture under its mktemp dir
exit "${CENSUS_RC:-0}"
EOF
printf '#!/usr/bin/env bash\nprintf "%%s\\t%%s\\topus\\t200000\\n" 999 other-session\nexit 2\n' > "$WORK/census-fail.sh"
{
    printf '%s\t%s\topus\t200000\n' "$LIVE_PID" "DEMO-9-N9-w-2026-11-25"
    printf '%s\t%s\topus\t200000\n' 205 "DEMO-5-N5-w-2026-11-25-RESUME"
    printf '%s\t%s\topus\t200000\n' 110 "DEMO-10-N10-w-2026-11-25"
    printf '%s\t%s\topus\t200000\n' 108 "DEMO-8-N8-w-2026-11-25"
} > "$WORK/census.txt"
chmod +x "$WORK"/*.sh
PROJ="$WORK/claude/projects/-demo"; mkdir -p "$PROJ"
{
    printf '{"type":"custom-title","customTitle":"DEMO-9-N9-w-2026-11-25","sessionId":"s9"}\n'
    printf '{"type":"agent-name","agentName":"DEMO-9-N9-w-2026-11-25","sessionId":"s9"}\n'
    printf '{"type":"assistant","message":{"content":[{"type":"text","text":"Running the suite."},{"type":"tool_use","name":"Bash"}]}}\n'
    printf '{"type":"user","message":{"content":"hook refused"}}\n'
    printf '{"type":"assistant","message":{"content":[{"type":"text","text":"BLOCKED: every hook refuses every tool call.\\nRun: git -C /w checkout tables.json"}]}}\n'
    printf '{"type":"user","message":{"content":"hook refused"}}\n'
} > "$PROJ/s9.jsonl"
printf '{"type":"custom-title","customTitle":"DEMO-99-N99-w-2026-11-25"}\n{"type":"assistant","message":{"content":[{"type":"text","text":"not N9"}]}}\n' > "$PROJ/s99.jsonl"
export WORK HIMMELCTL_CACHE_DIR="$WORK/cache" CLAUDE_CONFIG_DIR="$WORK/claude"
export SILENT_ACT_CENSUS="$WORK/census.sh"
unset CHIEF_WAIT_WORKER_SILENT_MIN

run() { bash "$ACT" --doc "$CHIEF_DOC" --fleet "$MANIFEST" --bucket "$BUCKET" --chief DEMO-chief-2026-11-25 "$@" 2>&1; }
owed_count() { bash "$HERE/owe.sh" list --bucket "$BUCKET" | wc -l | tr -d ' '; }

out="$(run N1 161)"
check "1a. silent 161m, no live window: nothing restarts it, it owes" "SILENT-ACT N1 nudge=no-window restart=owed owed=o1" "$out"
if tail -n1 "$CHIEF_DOC" | grep -q 'SILENT-ACT N1 nudge=no-window restart=owed.* silent=161m'; then
    check "1e. the chief doc logs the action and the worker" ok ok
else
    check "1e. the chief doc logs the action and the worker" ok "$(tail -n1 "$CHIEF_DOC")"
fi
check "1f. one owed row" "1" "$(owed_count)"

out="$(run N1 170)"
check "2a. the repeat acts on nothing" "SILENT-ACT N1 done" "$out"
check "2b. still one owed row" "1" "$(owed_count)"

out="$(run N2 161)"
check "3a. fresh doc write: untouched" "SILENT-ACT N2 fresh" "$out"
out="$(run N3 44)"
check "3b. 44 minutes: nothing" "SILENT-ACT N3 none" "$out"

out="$(run --signal succession-partial N3 161)"
check "4a. succession: the same owed row" "SILENT-ACT N3 nudge=no-window restart=owed owed=o2" "$out"

out="$(run N4 161)"
check "5a. a worker with no RESUME doc owes the same way" "SILENT-ACT N4 nudge=no-window restart=owed owed=o3" "$out"
check "5b. one open owed row, kind step, naming the worker" "1" "$(bash "$HERE/owe.sh" list --bucket "$BUCKET" | awk -F'\t' '$2 == "step" && $6 ~ /N4/' | wc -l | tr -d ' ')"

out="$(run N5 161)"
check "6a. a RESUME window already runs: nothing owed" "SILENT-ACT N5 nudge=no-window live-window" "$out"
check "6b. owed rows unchanged" "3" "$(owed_count)"

out="$(run N6 60)"
check "7a. past bound one only, no window: owed" "SILENT-ACT N6 nudge=no-window owed=o4" "$out"

out="$(run N7 161)"
check "8a. past bound two with no window owes a restart" "SILENT-ACT N7 nudge=no-window restart=owed owed=o5" "$out"

out="$(run N9 161)"
check "9d. a live window past bound two is never ended: it owes a message and a named blocked step, and quotes the worker's last words from its transcript" "SILENT-ACT N9 nudge=failed live-silent owed=o6,o7 last=\"BLOCKED: every hook refuses every tool call. Run: git -C /w checkout tables.json\"" "$out"
case "$(tail -n1 "$CHIEF_DOC")" in *'last="BLOCKED: every hook refuses every tool call.'*) bullet_ok=1 ;; *) bullet_ok=0 ;; esac
if [ "$bullet_ok" -eq 1 ]; then
    check "9h. the chief doc bullet carries the last words" ok ok
else
    check "9h. the chief doc bullet carries the last words" ok "$(tail -n1 "$CHIEF_DOC")"
fi
check "9e. its process is still alive" "yes" "$(kill -0 "$LIVE_PID" 2>/dev/null && echo yes)"
out="$(run N9 161)"
check "9g. the next call for the same doc write does nothing" "SILENT-ACT N9 done" "$out"

out="$(CHIEF_WAIT_WORKER_SILENT_MIN=100 run N10 161)"
check "10a. bound 100: 161 minutes is past one, not past two: a live window owes a message" "SILENT-ACT N10 nudge=failed owed=o8" "$out"

out="$(CENSUS_RC=3 run N11 161)"
check "14a. a partial census (rc 3) that does not show the worker owes, census unknown" "SILENT-ACT N11 nudge=no-window census=unknown owed=o9" "$out"
printf '%s\t%s\topus\t200000\n' 301 "DEMO-12-N12-w-2026-11-25" >> "$WORK/census.txt"
out="$(CENSUS_RC=3 run N12 161)"
check "14d. a partial census keeps its readable rows: the worker it shows owes as a live window; with no transcript it carries no last words" "SILENT-ACT N12 nudge=failed live-silent owed=o10,o11" "$out"
out="$(SILENT_ACT_CENSUS="$WORK/census-fail.sh" run N13 161)"
check "14e. a census that fails (rc 2) owes, census unknown" "SILENT-ACT N13 nudge=no-window census=unknown owed=o12" "$out"
out="$(SILENT_ACT_CENSUS='' SILENT_ACT_CENSUS_LIB="$WORK/no-such-lib.sh" run N14 161)"
check "14f. a census library that cannot be loaded owes, census unknown" "SILENT-ACT N14 nudge=no-window census=unknown owed=o13" "$out"

bash "$ACT" --doc "$CHIEF_DOC" >/dev/null 2>&1; check "12a. missing arguments exit 2" "2" "$?"

if command -v flock >/dev/null 2>&1; then
    owed_before="$(owed_count)"
    exec 7>>"$BUCKET/silent-act.N8.lock"; flock -n 7
    out="$(run N8 161)"
    exec 7>&-
    check "13a. a second helper on a worker already being acted on is busy" "SILENT-ACT N8 busy" "$out"
    check "13b. and adds no owed row" "$owed_before" "$(owed_count)"
    mkdir -p "$WORK/badlock"; printf '#!/bin/sh\nexit 65\n' > "$WORK/badlock/flock"; chmod +x "$WORK/badlock/flock"
    out="$(PATH="$WORK/badlock:$PATH" run N8 161)"; rc=$?
    check "13c. a lock call that fails is an error, not busy" "1 silent-worker-act: cannot take the lock of N8 (lock call exit 65)" "$rc $out"
    check "13d. and adds no owed row" "$owed_before" "$(owed_count)"
fi

echo
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
