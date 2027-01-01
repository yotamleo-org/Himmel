#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2034
set -uo pipefail

if [ "$(uname -s)" = Darwin ]; then
  echo "SKIP - tick.sh is Linux-only by design (tick.sh:11-12)"
  exit 0
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../../lib/portable-time.sh
. "$HERE/../../lib/portable-time.sh" || exit 1
SUT="$HERE/tick.sh"
W="$(mktemp -d "${TMPDIR:-$HOME}/tick-cpu-caches-test.XXXXXX")" || exit 1
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$W"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

mkdir -p "$W/repo/scripts/handover" "$W/repo/scripts/lib" "$W/repo/scripts/lanes/lib" "$W/handover/inbox/.cursor" "$W/bin" "$W/proc" "$W/home" "$W/projects/p" "$W/chief-work/chain"

cat > "$W/repo/scripts/handover/queue-lock.sh" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  heartbeat) exit 0 ;;
  status) printf '%s\n' free; exit 0 ;;
esac
exit 2
STUB
printf '#!/usr/bin/env bash\nprintf "%%s\\n" 28\n' > "$W/repo/scripts/context-fill.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/pgrep"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/bin/atq"
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/gh"
printf '#!/usr/bin/env bash\ncat "$PS_FIXTURE"\n' > "$W/bin/ps"
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/bin/bun"
printf '%s\n' '    1     0 40-00:00:01 /sbin/init' > "$W/ps-none.txt"
cp "$HERE/../../lanes/ceiling-conformance.sh" "$W/repo/scripts/lanes/ceiling-conformance.sh"
cp "$HERE/../../lanes/lib/claude-sessions.sh" "$W/repo/scripts/lanes/lib/claude-sessions.sh"
cat > "$W/repo/scripts/lib/usage-preflight.sh" <<'STUB'
#!/usr/bin/env bash
echo x >> "$CACHE_TEST_W/census-calls"
t="$(cat "$CACHE_TEST_W/census-total")"
[ "$t" = none ] || printf '%s\n' "bank-preflight: FLEET native=1 claudex=0 openrouter=0 reserved=0 total=$t" >&2
cat "$CACHE_TEST_W/census-verdict"
STUB
cat > "$W/bin/node" <<'STUB'
#!/usr/bin/env bash
case "$*" in *"release state"*) echo x >> "$CACHE_TEST_W/state-calls"; cat "$CACHE_TEST_W/state.json"; exit "$(cat "$CACHE_TEST_W/state-rc")" ;; esac
exit 0
STUB
chmod +x "$W/repo/scripts/handover/queue-lock.sh" "$W/repo/scripts/context-fill.sh" "$W/repo/scripts/lanes/ceiling-conformance.sh" "$W/repo/scripts/lib/usage-preflight.sh" "$W/bin/"*
printf '%s\n' '{"five_hour":{"utilization":30},"seven_day":{"utilization":28}}' > "$W/bank.json"
: > "$W/index.js"
printf '%s\n' 1/8 > "$W/census-total"; printf '%s\n' PROCEED > "$W/census-verdict"
printf '%s\n' 0 > "$W/state-rc"

export PATH="$W/bin:$PATH"
export HOME="$W/home"
export HIMMEL_VMLEASE_PROBE="$W/no-vmlease-probe"
export CACHE_TEST_W="$W"
export HANDOVER_DIR="$W/handover" REPO="$W/repo" TICK_TMPDIR="$W" PS_FIXTURE="$W/ps-none.txt"
export TICK_BANK_CACHE_FILE="$W/bank.json" TICK_STATE_DIR="$W/state" CLAUDE_SESSIONS_PROC="$W/proc"
export TICK_NO_SCAN=1
export TICK_LAUNCH_DIR="$W/chief-work" TICK_PROJECTS_DIR="$W/projects"
export TOKEN=t WORKERS=''
export HIMMEL_RELEASE_STATE_DIR="$W/releases" USER_SLUG=tester TICK_RMQ_CLI="$W/index.js"
export CADENCE_USAGE_CACHE="$W/usage.json"
unset TICK_RMQ_PROBE TICK_RMQ_TTL TICK_FLEET_CENSUS_TTL TICK_FORK_WINDOW_MIN CHIEF_WAIT_INTERVAL CADENCE_USAGE_LANE WORKER_SESSION_LANE
mkdir -p "$W/releases/R1" "$W/home/.himmel/state/jira-mirror/HIMMEL" "$W/home/.config/himmel/release"
for f in events.jsonl operator.jsonl requests.jsonl rulings.jsonl lease.json release.json; do printf '%s\n' "$f" > "$W/releases/R1/$f"; done
printf '%s\n' key > "$W/home/.config/himmel/release/R1.key"
printf '%s\n' v > "$W/home/.himmel/state/jira-mirror/HIMMEL.versions.tsv"
printf '%s\n' '{}' > "$W/usage.json"

state() { printf '{"status":"OK","versions":["v1.1.3"],"lease":null,"requests":{"open":%s,"claimed":[],"oldest_open":null}}\n' "$1" > "$W/state.json"; }
mkdoc() { printf '# chief\nrelease: %s\n' "$1" > "$W/handover/chief.md"; }
reset() { rm -f "$W/state-calls" "$W/census-calls" "$W"/state/tick-rm-state-* "$W"/state/tick-fleet-census-*; }
calls() { if [ -e "$1" ]; then grep -c '' "$1"; else echo 0; fi; }
tick() { bash "$SUT" --doc "$W/handover/chief.md" 2>/dev/null; }
field() {
    printf '%s\n' "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n 1
}

mkdoc R1
reset; state '[]'
out="$(tick)"
check 'state: the first tick reads the release state once' '1' "$(calls "$W/state-calls")"
check 'state: and shows the queue empty (the field is elided at zero)' '' "$(field rm-queue "$out")"
state '["Q-1"]'
out="$(tick)"
check 'state: a second tick inside the TTL with no ledger change asks nothing' '1' "$(calls "$W/state-calls")"
check 'state: and still shows the kept answer' '' "$(field rm-queue "$out")"
printf '%s\n' more >> "$W/releases/R1/requests.jsonl"
out="$(tick)"
check 'state: a request ledger that grew is read again' '2' "$(calls "$W/state-calls")"
check 'state: and shows the new answer' '1,0m' "$(field rm-queue "$out")"
printf '%s\n' more >> "$W/releases/R1/lease.json"
tick > /dev/null
check 'state: a lease file that changed is read again' '3' "$(calls "$W/state-calls")"
printf '%s\n' w >> "$W/home/.himmel/state/jira-mirror/HIMMEL.versions.tsv"
tick > /dev/null
check 'state: a mirror sync stamp that changed is served from the kept answer until its TTL' '3' "$(calls "$W/state-calls")"
tick > /dev/null
check 'state: and it stays kept' '3' "$(calls "$W/state-calls")"
TICK_RMQ_TTL=0 tick > /dev/null
TICK_RMQ_TTL=0 tick > /dev/null
check 'state: a zero TTL reads on every tick (RED control for the kept answer)' '5' "$(calls "$W/state-calls")"
reset; state '[]'; printf '%s\n' 3 > "$W/state-rc"
tick > /dev/null; tick > /dev/null
check 'state: a not-OK read (exit 3) is never kept' '2' "$(calls "$W/state-calls")"
reset; printf '%s\n' 124 > "$W/state-rc"
out="$(tick)"; tick > /dev/null
check 'state: a cut read (exit 124) is never kept' '2' "$(calls "$W/state-calls")"
check 'state: and shows ? for the cut read' '?' "$(field rm-queue "$out")"
printf '%s\n' 0 > "$W/state-rc"

reset
out="$(tick)"
check 'census: the first tick reads the census once' '1' "$(calls "$W/census-calls")"
check 'census: and shows the fleet' '1/8' "$(field fleet "$out")"
printf '%s\n' 5/8 > "$W/census-total"
out="$(tick)"
check 'census: a second tick inside the TTL reads nothing' '1' "$(calls "$W/census-calls")"
check 'census: and shows the kept answer' '1/8' "$(field fleet "$out")"
printf '%s\n' '{"five_hour":{"utilization":99}}' > "$W/usage.json"
printf '%s\n' SKIPPED-BANK > "$W/census-verdict"
out="$(tick)"
check 'census: the native lane reads no verdict, so a changed usage cache keeps its answer' '1' "$(calls "$W/census-calls")"
mkdir -p "$W/home/.himmel"; printf '%s\n' '{}' > "$W/home/.himmel/config.json"
out="$(tick)"
check 'census: a changed policy file (the cap lives there) is read at once' '2' "$(calls "$W/census-calls")"
check 'census: and shows the new fleet' '5/8' "$(field fleet "$out")"
reset; printf '%s\n' PROCEED > "$W/census-verdict"; printf '%s\n' '{}' > "$W/usage.json"
CADENCE_USAGE_LANE=openrouter tick > /dev/null
printf '%s\n' '{"five_hour":{"utilization":99}}' > "$W/usage.json"; printf '%s\n' SKIPPED-BANK > "$W/census-verdict"
CADENCE_USAGE_LANE=openrouter tick > /dev/null
check 'census: the openrouter lane reads its verdict live on every tick, so a refusal is never served the old PROCEED' '2' "$(calls "$W/census-calls")"
TICK_FLEET_CENSUS_TTL=0 tick > /dev/null
TICK_FLEET_CENSUS_TTL=0 tick > /dev/null
check 'census: a zero TTL reads on every tick (RED control for the kept answer)' '4' "$(calls "$W/census-calls")"
reset; printf '%s\n' none > "$W/census-total"
tick > /dev/null; tick > /dev/null
check 'census: an answer with no FLEET line is never kept' '2' "$(calls "$W/census-calls")"
printf '%s\n' 1/8 > "$W/census-total"; printf '%s\n' PROCEED > "$W/census-verdict"
reset; state '[]'
tick > /dev/null
cache_epoch=$(( $(date +%s) - 200 ))
cache_stamp=$(date -u -d "@$cache_epoch" +%Y%m%d%H%M.%S 2>/dev/null || date -u -r "$cache_epoch" +%Y%m%d%H%M.%S) || exit 1
TZ=UTC0 touch -t "$cache_stamp" "$W"/state/tick-rm-state-* "$W"/state/tick-fleet-census-* || exit 1
tick > /dev/null
check 'state: a kept answer one wait interval old (180 s) is still served by default' '1' "$(calls "$W/state-calls")"
check 'census: a kept answer one wait interval old (180 s) is still served by default' '1' "$(calls "$W/census-calls")"
reset; state '[]'
CHIEF_WAIT_INTERVAL=08 tick > /dev/null
CHIEF_WAIT_INTERVAL=08 tick > /dev/null
check 'state: a zero-padded wait interval (08) is read as decimal, so the second tick is served from the kept answer' '1' "$(calls "$W/state-calls")"
reset; state '[]'
tick > /dev/null
portable_touch_ago 10 "$W"/state/tick-rm-state-* "$W"/state/tick-fleet-census-*
tick > /dev/null
check 'state: a kept answer past its TTL with every input unchanged is read again' '2' "$(calls "$W/state-calls")"
check 'census: a kept answer past its TTL with every input unchanged is read again' '2' "$(calls "$W/census-calls")"

mkdir -p "$W/titles/pr"
REAL_GREP="$(command -v grep)"; export REAL_GREP
cat > "$W/bin/grep" <<'STUB'
#!/usr/bin/env bash
case "$*" in *customTitle*) echo x >> "$CACHE_TEST_W/grep-calls"; for a in "$@"; do case "$a" in /*) echo "$a" >> "$CACHE_TEST_W/grep-files" ;; esac; done ;; esac
exec "$REAL_GREP" "$@"
STUB
chmod +x "$W/bin/grep"
printf '%s\n' '{"customTitle":"alpha"}' > "$W/titles/pr/a.jsonl"
printf '%s\n' '{"x":1}' '{"customTitle":"beta"}' > "$W/titles/pr/b.jsonl"
printf '%s\n' '{"x":1}' > "$W/titles/pr/c.jsonl"
tick_title_idx_built=0; tick_title_idx=""; tick_tdirs=()
HOME="$W/home" TICK_PROJECTS_DIR="$W/titles"
eval "$(sed -n '/^tick_title_index() {$/,/^}$/p' "$SUT")"
run_index() { tick_title_idx_built=0; tick_title_idx=""; rm -f "$W/grep-calls" "$W/grep-files"; tick_title_index; }
run_index
check 'titles: the first pass finds every title' "$W/titles/pr/a.jsonl:\"customTitle\":\"alpha\"
$W/titles/pr/b.jsonl:\"customTitle\":\"beta\"" "$tick_title_idx"
check 'titles: and reads every transcript once, in one grep' '1' "$(calls "$W/grep-calls")"
run_index
check 'titles: an unchanged window reads no transcript' '0' "$(calls "$W/grep-calls")"
check 'titles: and gives the same index' "$W/titles/pr/a.jsonl:\"customTitle\":\"alpha\"
$W/titles/pr/b.jsonl:\"customTitle\":\"beta\"" "$tick_title_idx"
printf '%s\n' '{"customTitle":"gamma"}' >> "$W/titles/pr/c.jsonl"
run_index
check 'titles: a transcript that grew is read again, alone' "$W/titles/pr/c.jsonl" "$(sort -u "$W/grep-files" | tr '\n' ' ' | sed 's/ $//')"
check 'titles: and its new title is in the index' "$W/titles/pr/a.jsonl:\"customTitle\":\"alpha\"
$W/titles/pr/b.jsonl:\"customTitle\":\"beta\"
$W/titles/pr/c.jsonl:\"customTitle\":\"gamma\"" "$tick_title_idx"
rm -f "$W/titles/pr/a.jsonl"
run_index
check 'titles: a transcript that left the window leaves the index' "$W/titles/pr/b.jsonl:\"customTitle\":\"beta\"
$W/titles/pr/c.jsonl:\"customTitle\":\"gamma\"" "$tick_title_idx"
printf '%s\n' '{"customTitle":"delta"}' '{"x":1}' '{"customTitle":"delta"}' > "$W/titles/pr/d.jsonl"
run_index
check 'titles: a title a transcript repeats is listed and kept once' '1' "$(grep -c "$W/titles/pr/d.jsonl" "$W"/state/tick-title-index-*)"
printf '%s\n' '{"customTitle":"eps"}' > "$W/titles/pr/e.jsonl"
chmod 000 "$W/titles/pr/e.jsonl"
run_index
if [ ! -r "$W/titles/pr/e.jsonl" ]; then
    check 'titles: a transcript that could not be read is not kept as untitled' '0' "$(grep -c "$W/titles/pr/e.jsonl" "$W"/state/tick-title-index-*)"
fi

echo
if [ "$fails" -eq 0 ]; then echo "PASS: all tick CPU cache checks"; exit 0; fi
echo "FAILED: $fails"
exit 1
