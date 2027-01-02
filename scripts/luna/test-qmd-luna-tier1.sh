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

export HOME="$TMP/home" HIMMEL_PROVENANCE_DIR="$TMP/provenance"
unset QMD_CADENCE_BAT_DIR QMD_MAINTENANCE_MARKER INDEX_PATH
export XDG_CACHE_HOME="$TMP/cron cache"
mkdir -p "$HOME" "$TMP/cronbin"
for tool in bash node; do ln -s "$(command -v "$tool")" "$TMP/cronbin/$tool"; done
export PATH="$TMP/cronbin:$PATH"
VAULT="$TMP/vault"; STATE="$TMP/state"; CALLS="$TMP/calls"
mkdir -p "$VAULT/Clippings"
cat > "$TMP/qmd" <<EOF
#!/usr/bin/env bash
echo "\$* nice=\$(nice)" >> "$CALLS"
if [ -n "\${CHECK_REFRESH_LOCK:-}" ]; then
    rc=0
    flock -n "\$CHECK_REFRESH_LOCK" true || rc=\$?
    [ "\$rc" = 1 ] || echo "overlap rc=\$rc" >> "$CALLS"
fi
[ -f "$TMP/fail" ] && exit 3
[ -f "$TMP/slow" ] && sleep 2
cat "$TMP/says" 2>/dev/null
exit 0
EOF
chmod +x "$TMP/qmd"
run() { bash "$SCRIPT" "$@" --vault "$VAULT" --state-dir "$STATE" --qmd-bin "$TMP/qmd"; }

echo "- idle run does not call qmd"
run tier1 >/dev/null
check "no qmd call when nothing dirty" "$([ -f "$CALLS" ] && echo called || echo none)" none
run tier2 >/dev/null
check "tier-2 rests before the first refresh" "$([ -f "$CALLS" ] && echo called || echo none)" none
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

echo "- a lock call that fails is an error, not another run"
mkdir -p "$TMP/badlock"; printf '#!/bin/sh\nexit 65\n' > "$TMP/badlock/flock"; chmod +x "$TMP/badlock/flock"
for t in tier1 tier2; do
    rc=0; out=$(PATH="$TMP/badlock:$PATH" run "$t" 2>&1) || rc=$?
    check "$t exits 2" "$rc" 2
    check "$t names the lock and the exit code" "$out" "ERR qmd-luna-tier1: cannot take $STATE/qmd-luna-$t.lock (lock call exit 65)"
done

cat > "$TMP/badlock/flock" <<'STUB'
#!/bin/sh
[ "$1" != -w ] || exit 65
exit 0
STUB
rc=0; out=$(PATH="$TMP/badlock:$PATH" run tier2 2>&1) || rc=$?
check "watermark lock failure reaches the tier-2 caller" "$rc" 2
check "watermark failure names the exit code" "$out" "ERR qmd-luna: cannot take the watermark lock (lock call exit 65)"

echo "- tier-2: batch cap 50, niced, bounded"
rm -f "$CALLS"
run tier2 >/dev/null
line=$(cat "$CALLS")
case "$line" in *"embed -c luna --max-docs-per-batch 50 --timeout 2"*) ok "embed flags carry the 50 cap and a timeout" ;; *) bad "embed flags" "$line" ;; esac
want_nice=$(( $(nice) + 15 )); [ "$want_nice" -le 19 ] || want_nice=19
case "$line" in *"nice=$want_nice") ok "runs 15 niceness above the caller" ;; *) bad "nice" "$line" ;; esac
check "cap recorded" "$(jq .tier2_max_docs "$STATE/qmd-luna-watermark.json")" 50

echo "- tier-2 rests once qmd said that nothing is left, until the next refresh"
echo "✓ All content hashes already have embeddings." > "$TMP/says"
run tier2 >/dev/null
rm -f "$CALLS"
run tier2 >/dev/null
check "nothing new, no qmd" "$([ -f "$CALLS" ] && echo called || echo none)" none
touch "$TMP/fail"
bash "$SCRIPT" enqueue "$VAULT/Clippings/c.md" --state-dir "$STATE"
run tier1 >/dev/null 2>&1
rm -f "$TMP/fail"
run tier2 >/dev/null
check "a failed refresh does not wake tier-2" "$(grep -c embed "$CALLS")" 0

echo "- watermark keeps its tier-2 fields across a tier-1 run"
bash "$SCRIPT" enqueue "$VAULT/Clippings/c.md" --state-dir "$STATE"
run tier1 >/dev/null
rm -f "$CALLS"
touch "$TMP/fail"; run tier2 >/dev/null; rm -f "$TMP/fail"
for says in "Another embed process is already running." "✓ Done! Embedded 3 chunks from 1 documents in 1s" "✓ All content hashes already have embeddings."; do
    echo "$says" > "$TMP/says"
    run tier2 >/dev/null
done
run tier2 >/dev/null
check "after a refresh it runs until nothing is left" "$(calls | tr -d ' ')" 4
rm -f "$TMP/says"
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
check "tier-1 every 2 minutes off the hour" "$(printf '%s\n' "$cron" | grep -c '^1-59/2 \* \* \* \* bash .*qmd-luna-tier1.sh tier1 ')" 1
spaced=$(bash "$SCRIPT" print-cron --vault "$TMP/my vault" --state-dir "$STATE" --qmd-bin "$TMP/qmd")
case "$spaced" in *'my\ vault'*) ok "paths with spaces are shell-quoted" ;; *) bad "paths with spaces are shell-quoted" "$spaced" ;; esac
check "tier-2 avoids the hourly boundary and default tier-1" "$(printf '%s\n' "$cron" | grep -c '^4-59/10 .*qmd-luna-tier1.sh tier2 ')" 1

echo "- a live daily reindex makes both tiers skip and keeps the queue"
rm -f "$CALLS"
LOCK="$HOME/.claude/qmd-cadence/qmd-reindex.log.lock"
mkdir -p "$LOCK"; echo $$ > "$LOCK/pid"
bash "$SCRIPT" enqueue "$VAULT/Clippings/wait.md" --state-dir "$STATE"
out="$(run tier1; run tier2)"
check "both tiers name the reindex" "$(printf '%s\n' "$out" | grep -c 'the daily reindex is running')" 2
check "no qmd call during the reindex" "$([ -f "$CALLS" ] && echo called || echo none)" none
check "queue kept during the reindex" "$(cat "$STATE/qmd-dirty-paths.queue")" "$VAULT/Clippings/wait.md"
echo 2147483646 > "$LOCK/pid"
run tier1 >/dev/null
check "a dead reindex owner does not block the tier" "$(calls | tr -d ' ')" 1
rm -rf "$LOCK"

echo "- both tiers and the daily reindex share a lock before the PID is visible"
refresh_lock="$HOME/.claude/qmd-cadence/qmd-reindex.log.refresh.lock"
exec 5>>"$refresh_lock"
flock -n 5 || exit 1
rm -f "$CALLS"
bash "$SCRIPT" enqueue "$VAULT/Clippings/race.md" --state-dir "$STATE"
out=$(run tier1 5>&-; run tier2 5>&-)
check "exclusive reindex lock stops both tiers with no PID" "$(printf '%s\n' "$out" | grep -c 'daily reindex is running')" 2
check "no qmd call inside daily refresh" "$([ -f "$CALLS" ] && echo called || echo none)" none
check "daily lock leaves queue intact" "$(cat "$STATE/qmd-dirty-paths.queue")" "$VAULT/Clippings/race.md"
exec 5>&-
rm -f "$CALLS"
CHECK_REFRESH_LOCK="$refresh_lock" run tier1 >/dev/null
CHECK_REFRESH_LOCK="$refresh_lock" run tier2 >/dev/null
check "both tiers run once after release" "$(calls | tr -d ' ')" 2
check "neither tier admits a daily writer during qmd" "$(grep -c overlap "$CALLS")" 0
rm -f "$refresh_lock"; mkdir "$refresh_lock"
rc=0; run tier2 >/dev/null 2>&1 || rc=$?
check "broken refresh lock stops the tier" "$rc" 2
rmdir "$refresh_lock"

echo "- a refused egress gate stops both tiers before qmd"
rm -f "$CALLS"
bash "$SCRIPT" enqueue "$VAULT/Clippings/gated.md" --state-dir "$STATE"
mkdir -p "$TMP/cache/qmd"; : > "$TMP/cache/qmd/.maintenance.marker"
rc=0; XDG_CACHE_HOME="$TMP/cache" run tier1 >/dev/null 2>&1 || rc=$?
check "tier-1 refused with rc 10" "$rc" 10
before_gate=$(jq 'del(.tier2_last_run_ts)' "$STATE/qmd-luna-watermark.json")
printf '%s\n' "$before_gate" > "$STATE/qmd-luna-watermark.json"
rc=0; XDG_CACHE_HOME="$TMP/cache" run tier2 >/dev/null 2>&1 || rc=$?
check "tier-2 refused with rc 10" "$rc" 10
check "no tier-2 timestamp on refusal" "$(cat "$STATE/qmd-luna-watermark.json")" "$before_gate"
check "no qmd call past the gate" "$([ -f "$CALLS" ] && echo called || echo none)" none
check "queue kept after the refusal" "$(cat "$STATE/qmd-dirty-paths.queue")" "$VAULT/Clippings/gated.md"

echo "- arm, status and disarm the two entries in a fake crontab"
TAB="$TMP/crontab.txt"
cat > "$TMP/crontab" <<EOF
#!/bin/sh
case "\$1" in
    -l) [ ! -f "$TMP/crontab-broken" ] || { echo "crontab: not allowed" >&2; exit 1; }
        [ -f "$TAB" ] || { echo "no crontab for x" >&2; exit 1; }; cat "$TAB" ;;
    -) cat > "$TAB" ;;
esac
EOF
chmod +x "$TMP/crontab"
export QMD_LUNA_CRONTAB="$TMP/crontab"
entries() { grep -c "# HIMMEL-LunaQmd-Tier$1\$" "$TAB" || true; }
printf '5 5 * * * /bin/true # HIMMEL-Qmd-Reindex\n' > "$TAB"
out=$(run status)
check "status before arm" "$(printf '%s\n' "$out" | grep -c '^not armed ')" 2
out=$(run arm --dry-run)
check "dry-run prints both entries" "$(printf '%s\n' "$out" | grep -c '# HIMMEL-LunaQmd-Tier[12]$')" 2
check "dry-run arms nothing" "$(entries 1)$(entries 2)" 00
rc=0; run arm --every-minutes 5 >/dev/null || rc=$?
check "arm rc" "$rc" 0
rc=0; run arm --every-minutes 5 >/dev/null || rc=$?
check "second arm rc" "$rc" 0
check "arming twice leaves one tier-1 entry" "$(entries 1)" 1
check "arming twice leaves one tier-2 entry" "$(entries 2)" 1
check "the daily reindex entry is untouched" "$(grep -c '^5 5 .*# HIMMEL-Qmd-Reindex$' "$TAB")" 1
check "tier-1 interval taken from the flag" "$(grep -c '^1-59/5 .* tier1 ' "$TAB")" 1
check "qmd pinned by absolute path" "$(grep -cF -- "--qmd-bin $TMP/qmd" "$TAB")" 2
out=$(run status)
check "status after arm" "$(printf '%s\n' "$out" | grep -c '^ARMED ')" 2
cp "$TAB" "$TAB.active"
sed '/Tier1$/s/^/  # /' "$TAB.active" > "$TAB"
out=$(run status)
check "commented entry is paused" "$(printf '%s\n' "$out" | grep -c '^PAUSED .*Tier1')" 1
check "only the active entry is armed" "$(printf '%s\n' "$out" | grep -c '^ARMED ')" 1
mv "$TAB.active" "$TAB"
rm -f "$CALLS"
bash "$SCRIPT" enqueue "$VAULT/Clippings/fired.md" --state-dir "$STATE"
mkdir -p "$XDG_CACHE_HOME/qmd"
: > "$XDG_CACHE_HOME/qmd/.maintenance.marker"
for tier in 1 2; do
    line=$(grep "# HIMMEL-LunaQmd-Tier$tier\$" "$TAB" | cut -d' ' -f6- | sed 's/\\%/%/g')
    rc=0; env -i HOME="$HOME" /bin/sh -c "$line" || rc=$?
    check "armed tier $tier observes the custom cache marker" "$rc" 10
done
rm -f "$XDG_CACHE_HOME/qmd/.maintenance.marker"
line=$(grep '# HIMMEL-LunaQmd-Tier1$' "$TAB" | cut -d' ' -f6- | sed 's/\\%/%/g')
env -i HOME="$HOME" /bin/sh -c "$line"
check "the armed tier-1 line refreshes the index from a bare cron environment" "$(calls | tr -d ' ')" 1
for bad_every in 0 16 x 010; do
    rc=0; run arm --every-minutes "$bad_every" >/dev/null 2>&1 || rc=$?
    check "arm refuses --every-minutes $bad_every" "$rc" 1
    rc=0; run print-cron --every-minutes "$bad_every" >/dev/null 2>&1 || rc=$?
    check "print-cron refuses --every-minutes $bad_every" "$rc" 1
done
printf '#!/bin/sh\nexit 1\n' > "$TMP/qmd-broken"; chmod +x "$TMP/qmd-broken"
rc=0; bash "$SCRIPT" arm --vault "$VAULT" --state-dir "$STATE" --qmd-bin "$TMP/qmd-broken" >/dev/null 2>&1 || rc=$?
check "arm refuses a qmd that does not answer" "$rc" 2
mkdir -p "$TMP/rel-vault" "$TMP/gnubin" "$TMP/bat/qmd-reindex.log.lock"
for rel in --vault=rel-vault --state-dir=rel-state --qmd-js=rel.js; do
    rc=0; err=$( cd "$TMP" && bash "$SCRIPT" arm --dry-run --vault "$VAULT" --state-dir "$STATE" --qmd-bin "$TMP/qmd" "${rel%%=*}" "${rel#*=}" 2>&1 >/dev/null ) || rc=$?
    check "arm refuses a relative ${rel%%=*}" "$rc" 2
    case "$err" in *"give an absolute path, got '${rel#*=}'"*) ok "the refusal names ${rel#*=}" ;; *) bad "the refusal names ${rel#*=}" "$err" ;; esac
done
printf '#!/bin/sh\nexec %s "$@"\n' "$(command -v date)" > "$TMP/gnubin/date"; chmod +x "$TMP/gnubin/date"
out=$(PATH="$TMP/gnubin:$PATH" run arm --dry-run)
check "the armed PATH holds only folders" "$(printf '%s\n' "$out" | sed -n 's/.* PATH=\([^ ]*\) .*/\1/p' | tr ':' '\n' | grep -vc '^/')" 0
first=$(printf '%s\n' "$out" | sed -n 's/.* PATH=\([^ ]*\) .*/\1/p' | head -n 1 | tr ':' '\n' | grep -xE "$TMP/gnubin|/usr/bin|/bin" | head -n 1)
check "the armed PATH puts a non-system date ahead of the system directories" "$first" "$TMP/gnubin"
mkdir -p "$TMP/toolbin"
printf '#!/bin/sh\nexit 0\n' > "$TMP/toolbin/node"
printf '#!/bin/sh\necho "date: invalid date" >&2\nexit 1\n' > "$TMP/toolbin/date"
chmod +x "$TMP/toolbin/node" "$TMP/toolbin/date"
tab_before_path=$(cat "$TAB")
rc=0; err=$(PATH="$TMP/gnubin:$TMP/toolbin:$PATH" run arm 2>&1 >/dev/null) || rc=$?
check "arm refuses a cron PATH that would run another date" "$rc" 2
case "$err" in *"GNU date is in '$TMP/gnubin', node is in '$TMP/toolbin'"*) ok "the refusal names both folders" ;; *) bad "the refusal names both folders" "$err" ;; esac
check "a refused arm writes nothing" "$(cat "$TAB")" "$tab_before_path"
rc=0; PATH="$TMP/gnubin:$PATH" run arm >/dev/null 2>&1 || rc=$?
check "arm still arms with a non-system GNU date and no conflict" "$rc $(entries 1)$(entries 2)" "0 11"
tab_armed=$(cat "$TAB")
mkdir -p "$TMP/nodebin"
printf '#!/bin/sh\nexit 0\n' > "$TMP/nodebin/node"; cp "$TMP/nodebin/node" "$TMP/gnubin/node"; chmod +x "$TMP/nodebin/node" "$TMP/gnubin/node"
out=$(PATH="$TMP/nodebin:$TMP/gnubin:$PATH" run arm --dry-run)
check "a node beside that date does not shadow the node in use" "$(printf '%s\n' "$out" | grep -cF "PATH=$TMP/nodebin:$TMP/gnubin:")" 2
rm -f "$TMP/gnubin/node"
case "$(command -v date)" in
    /bin/date|/usr/bin/date)
        mkdir -p "$TMP/otherbin"
        cp "$TMP/nodebin/node" "$TMP/otherbin/node"; ln -s "$(command -v bash)" "$TMP/otherbin/bash"
        rc=0; err=$(PATH="$TMP/nodebin:$TMP/otherbin:$PATH" run arm 2>&1 >/dev/null) || rc=$?
        check "arm refuses a cron PATH that would run another node" "$rc" 2
        case "$err" in *"node is in '$TMP/nodebin'"*"and node '$TMP/otherbin/node'"*) ok "the refusal names both nodes" ;; *) bad "the refusal names both nodes" "$err" ;; esac
        check "that refused arm writes nothing" "$(cat "$TAB")" "$tab_armed" ;;
    *) echo "  SKIP: another node beside bash (this date is not a system date, so the cron PATH starts with the node in use)" ;;
esac
line=$(QMD_CADENCE_BAT_DIR="$TMP/bat" run arm --dry-run | grep '# HIMMEL-LunaQmd-Tier1$' | cut -d' ' -f6- | sed 's/\\%/%/g')
echo $$ > "$TMP/bat/qmd-reindex.log.lock/pid"
rm -f "$CALLS"
bash "$SCRIPT" enqueue "$VAULT/Clippings/bat.md" --state-dir "$STATE"
rc=0; env -i HOME="$HOME" /bin/sh -c "$line" || rc=$?
check "the armed line sees a reindex lock in a custom runner directory" "$([ -f "$CALLS" ] && echo called || echo none)" none
check "that armed line exits 0" "$rc" 0
check "that armed line logs the skip" "$(grep -c 'the daily reindex is running' "$STATE/qmd-luna-tier1.log")" 1
before_tab=$(cat "$TAB")
: > "$TMP/crontab-broken"
rc=0; run disarm >/dev/null 2>&1 || rc=$?
check "an unreadable crontab fails the disarm" "$rc" 4
rm -f "$TMP/crontab-broken"
check "an unreadable crontab is never rewritten" "$(cat "$TAB")" "$before_tab"
run disarm >/dev/null
check "disarm removes both entries" "$(entries 1)$(entries 2)" 00
check "disarm keeps the daily reindex entry" "$(grep -c 'HIMMEL-Qmd-Reindex' "$TAB")" 1
rc=0; run disarm >/dev/null || rc=$?
check "a second disarm is a no-op" "$rc" 0

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
