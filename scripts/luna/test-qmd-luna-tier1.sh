#!/usr/bin/env bash
# Promise: a dirty note reaches the qmd index, and a failed run never loses its queue entry or advances the watermark.
# Tests for qmd-luna-tier1.sh against a fake qmd: dirty-only runs, watermark, failure keeps the queue, flock, tier-2 cap and nice.
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/qmd-luna-tier1.sh"
TMP="$(mktemp -d "${TMPDIR:?}/luna-tier1.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok() { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1 ${2:-}"; FAIL=$((FAIL+1)); }
calls() { wc -l < "$CALLS"; } # read-sink-ok: CALLS is the fake qmd log inside this test's own mktemp dir
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2' want '$3'"; fi; }

VAULT="$TMP/vault"; STATE="$TMP/state"; CALLS="$TMP/calls"
mkdir -p "$VAULT/Clippings"
cat > "$TMP/qmd" <<EOF
#!/usr/bin/env bash
echo "\$* nice=\$(nice)" >> "$CALLS"
[ -f "$TMP/fail" ] && exit 3
[ -f "$TMP/slow" ] && sleep 2
exit 0
EOF
chmod +x "$TMP/qmd"
run() { bash "$SCRIPT" "$@" --vault "$VAULT" --state-dir "$STATE" --qmd-bin "$TMP/qmd"; }

echo "- idle run does not call qmd"
run tier1 >/dev/null
check "no qmd call when nothing dirty" "$([ -f "$CALLS" ] && echo called || echo none)" none
check "no watermark when nothing dirty" "$([ -f "$STATE/qmd-luna-watermark.json" ] && echo yes || echo no)" no

echo "- queued path triggers a collection update and a watermark"
printf '%s\n' "$VAULT/Clippings/a.md" > /dev/null
bash "$SCRIPT" enqueue "$VAULT/Clippings/a.md" --state-dir "$STATE"
bash "$SCRIPT" enqueue "$VAULT/Clippings/a.md" --state-dir "$STATE"
before=$(date +%s)
run tier1 >/dev/null
check "update scoped to the luna collection" "$(cut -d' ' -f1-3 "$CALLS" | head -1)" "update -c luna"
check "queue consumed" "$([ -s "$STATE/qmd-dirty-paths.queue" ] && echo left || echo empty)" empty
check "queued_paths deduped" "$(jq .queued_paths "$STATE/qmd-luna-watermark.json")" 1
check "status ok" "$(jq -r .last_run_status "$STATE/qmd-luna-watermark.json")" ok
wm=$(date -u -d "$(jq -r .watermark_ts "$STATE/qmd-luna-watermark.json")" +%s)
if [ "$wm" -ge "$((before-1))" ] && [ "$wm" -le "$(date +%s)" ]; then ok "watermark_ts is the run start"; else bad "watermark_ts" "$wm"; fi

echo "- mtime sweep finds a note nobody queued"
rm -f "$CALLS"
sleep 1
echo hi > "$VAULT/Clippings/unqueued.md"
run tier1 >/dev/null
check "swept note triggers update" "$(calls)" 1
check "newer_paths counted" "$(jq .newer_paths "$STATE/qmd-luna-watermark.json")" 1

echo "- failed update keeps the queue and the old watermark"
old_wm=$(jq -r .watermark_ts "$STATE/qmd-luna-watermark.json")
touch "$TMP/fail"
bash "$SCRIPT" enqueue "$VAULT/Clippings/b.md" --state-dir "$STATE"
rc=0; run tier1 >/dev/null 2>&1 || rc=$?
check "rc propagates" "$rc" 3
check "queue restored" "$(cat "$STATE/qmd-dirty-paths.queue")" "$VAULT/Clippings/b.md"
check "watermark unchanged" "$(jq -r .watermark_ts "$STATE/qmd-luna-watermark.json")" "$old_wm"
check "status failed" "$(jq -r .last_run_status "$STATE/qmd-luna-watermark.json")" failed
rm -f "$TMP/fail"

echo "- flock: a second run while one holds the lock does nothing"
rm -f "$CALLS"
touch "$TMP/slow"
( run tier1 >/dev/null ) &
sleep 0.7
out=$(run tier1)
wait
rm -f "$TMP/slow"
case "$out" in *"holds the lock"*) ok "second run yields" ;; *) bad "second run yields" "$out" ;; esac
check "only one qmd call" "$(calls)" 1

echo "- tier-2: batch cap 50, niced, bounded"
rm -f "$CALLS"
run tier2 >/dev/null
line=$(cat "$CALLS")
case "$line" in *"embed -c luna --max-docs-per-batch 50 --timeout 2"*) ok "embed flags carry the 50 cap and a timeout" ;; *) bad "embed flags" "$line" ;; esac
want_nice=$(( $(nice) + 15 )); [ "$want_nice" -le 19 ] || want_nice=19
case "$line" in *"nice=$want_nice") ok "runs 15 niceness above the caller" ;; *) bad "nice" "$line" ;; esac
check "cap recorded" "$(jq .tier2_max_docs "$STATE/qmd-luna-watermark.json")" 50

echo "- watermark keeps its tier-2 fields across a tier-1 run"
bash "$SCRIPT" enqueue "$VAULT/Clippings/c.md" --state-dir "$STATE"
run tier1 >/dev/null
check "tier2_max_docs survives" "$(jq .tier2_max_docs "$STATE/qmd-luna-watermark.json")" 50

echo "- a queue claimed by a killed run is picked up again"
rm -f "$CALLS"
printf '%s\n' "$VAULT/Clippings/stranded.md" > "$STATE/qmd-dirty-paths.queue.taking.99999"
run tier1 >/dev/null
check "stranded claim triggers an update" "$(calls)" 1
check "stranded claim removed" "$(find "$STATE" -name 'qmd-dirty-paths.queue.taking.*' | wc -l)" 0

echo "- a first run with no watermark sweeps recent notes"
STATE2="$TMP/state2"
rm -f "$CALLS"
echo hi > "$VAULT/Clippings/direct-save.md"
bash "$SCRIPT" tier1 --vault "$VAULT" --state-dir "$STATE2" --qmd-bin "$TMP/qmd" >/dev/null
check "recent note triggers the first update" "$(calls)" 1
check "first watermark written" "$([ -f "$STATE2/qmd-luna-watermark.json" ] && echo yes || echo no)" yes

echo "- a failed first update leaves no epoch watermark behind"
STATE4="$TMP/state4"
touch "$TMP/fail"
bash "$SCRIPT" tier1 --vault "$VAULT" --state-dir "$STATE4" --qmd-bin "$TMP/qmd" >/dev/null 2>&1
rm -f "$TMP/fail"
check "no watermark after a failed first run" "$([ -f "$STATE4/qmd-luna-watermark.json" ] && echo yes || echo no)" no

echo "- a watermark that cannot be written keeps the queue"
rm -f "$CALLS"
STATE3="$TMP/state3"
mkdir -p "$STATE3/qmd-luna-watermark.lock"
bash "$SCRIPT" enqueue "$VAULT/Clippings/keep.md" --state-dir "$STATE3"
rc=0; bash "$SCRIPT" tier1 --vault "$VAULT" --state-dir "$STATE3" --qmd-bin "$TMP/qmd" >/dev/null 2>&1 || rc=$?
check "rc 3 when the watermark write fails" "$rc" 3
check "queue kept" "$(cat "$STATE3/qmd-dirty-paths.queue")" "$VAULT/Clippings/keep.md"

echo "- print-cron prints the two schedules and arms nothing"
cron=$(run print-cron)
check "tier-1 every 2 minutes" "$(printf '%s\n' "$cron" | grep -c '^\*/2 \* \* \* \* bash .*qmd-luna-tier1.sh tier1 ')" 1
spaced=$(bash "$SCRIPT" print-cron --vault "$TMP/my vault" --state-dir "$STATE" --qmd-bin "$TMP/qmd")
case "$spaced" in *'my\ vault'*) ok "paths with spaces are shell-quoted" ;; *) bad "paths with spaces are shell-quoted" "$spaced" ;; esac
check "tier-2 line present" "$(printf '%s\n' "$cron" | grep -c 'qmd-luna-tier1.sh tier2 ')" 1

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
