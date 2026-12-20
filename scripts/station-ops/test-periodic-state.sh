#!/usr/bin/env bash
# Promise: periodic-state.sh drains owe-spool rows into owed.jsonl and syncs the station to a newly merged main with no kit console waiter running, runs heal and usage only when no waiter is live, is idempotent on a re-run, and refuses its test seams outside HIMMEL_TEST_FIXTURE=1 (a T3 chief runs no waiter, so without this pass merged guard fixes and owed rows never reach the station).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/periodic-state.sh"
KIT="$HERE/../handover/chief-kit"
W="$(mktemp -d "${TMPDIR:?}/periodic-state.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2] != [$3]"; fails=$((fails + 1)); fi; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] lacks [$3]"; fails=$((fails + 1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] has [$3]"; fails=$((fails + 1)) ;; *) echo "ok - $1" ;; esac; }

P="$W/primary"; mkdir -p "$P"
git -C "$P" init -q -b main . && git -C "$P" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
git -C "$P" update-ref refs/remotes/origin/main HEAD
ROOT="$W/root"; BUCKET="$ROOT/bucket"; mkdir -p "$BUCKET"
CALLS="$W/calls"; : > "$CALLS"
cat > "$W/sync" <<'EOF'
#!/usr/bin/env bash
echo "sync $*" >> "$PS_T_CALLS"
if [ "$1" = "--files" ]; then echo "files: $(cat)" >> "$PS_T_CALLS"; fi
exit "${PS_T_SYNC_RC:-0}"
EOF
cat > "$W/usage" <<'EOF'
#!/usr/bin/env bash
echo "usage" >> "$PS_T_CALLS"
echo PROCEED
EOF
cat > "$W/waiter" <<'EOF'
#!/usr/bin/env bash
[ -f "$PS_T_WAITER" ]
EOF
chmod +x "$W/sync" "$W/usage" "$W/waiter"
export PS_T_CALLS="$CALLS" PS_T_WAITER="$W/waiter-live"
export HIMMEL_TEST_FIXTURE=1 PS_STATE_DIR="$W/pstate" PS_PRIMARY="$P" PS_BUCKET="$BUCKET" PS_CHIEF=chief-a
export PS_STATION_SYNC="$W/sync" PS_USAGE="$W/usage" PS_FETCH=true PS_WAITER_LIVE="$W/waiter"
export HANDOVER_DIR="$ROOT" JIRA_PROJECT_KEY=ACME
run() { : > "$CALLS"; out="$(bash "$SCRIPT" 2>&1)"; rc=$?; calls="$(cat "$CALLS")"; }

run
check "1 first pass rc" "$rc" 0
contains "1 baseline stamp, no sync of the whole history" "$out" "catchup=baseline"
contains "1 heal ran with no waiter" "$calls" "sync --heal --bucket $BUCKET --chief chief-a"
contains "1 usage ran with no waiter" "$calls" "usage"
lacks "1 no per-files sync yet" "$calls" "sync --files"

git -C "$P" -c user.email=t@t -c user.name=t commit -q --allow-empty -m merged
mkdir -p "$P/marketplace/plugins/himmel-guard"; echo x > "$P/marketplace/plugins/himmel-guard/a.sh"
git -C "$P" add . && git -C "$P" -c user.email=t@t -c user.name=t commit -q -m "merged guard fix"
git -C "$P" update-ref refs/remotes/origin/main HEAD
run
check "2 merged main rc" "$rc" 0
contains "2 the new main is synced by its changed paths" "$calls" "files: marketplace/plugins/himmel-guard/a.sh"
contains "2 line reports the sync" "$out" "catchup=synced:1"
run
contains "3 re-run finds nothing new" "$out" "catchup=none"
lacks "3 re-run starts no per-files sync" "$calls" "sync --files"

git -C "$P" -c user.email=t@t -c user.name=t commit -q --allow-empty -m next
git -C "$P" update-ref refs/remotes/origin/main HEAD
PS_T_SYNC_RC=1 run
check "4 a failed sync fails the pass" "$rc" 1
contains "4 the failure is named" "$out" "catchup=fail-sync"
run
contains "4 the failed range is retried, not skipped" "$out" "catchup=synced"

: > "$W/waiter-live"
git -C "$P" -c user.email=t@t -c user.name=t commit -q --allow-empty -m later
git -C "$P" update-ref refs/remotes/origin/main HEAD
run
contains "5 a live waiter owns heal, usage and catch-up" "$out" "waiter=live drain=ok catchup=skip-waiter heal=skip-waiter usage=skip-waiter"
check "5 no step ran under a live waiter" "$calls" ""
rm -f "$W/waiter-live"

G="git -C $P -c user.email=t@t -c user.name=t"
advance() { $G checkout -q -b adv && echo "$1" > "$P/marketplace/plugins/himmel-guard/$1.sh" && $G add . && $G commit -q -m "ahead $1" \
    && $G update-ref refs/remotes/origin/main HEAD && $G checkout -q main && $G branch -q -D adv; }
before="$($G rev-parse HEAD)"
advance b
cur9="$($G rev-parse origin/main)"
stamp9="$(cat "$W/pstate/station-periodic.synced-sha")"
echo dirty > "$P/dirty.txt"
run
check "9 a dirty primary is not an error" "$rc" 0
contains "9 dirty primary is named" "$out" "catchup=skip-dirty"
lacks "9 no sync on stale files" "$calls" "sync --files"
check "9 the stamp stays at prev" "$(cat "$W/pstate/station-periodic.synced-sha")" "$stamp9"
check "9 the primary HEAD did not move" "$($G rev-parse HEAD)" "$before"
rm -f "$P/dirty.txt"
run
contains "9 a clean main is fast-forwarded and synced" "$out" "catchup=synced:1"
contains "9 the merged file is installed from the advanced tree" "$calls" "files: marketplace/plugins/himmel-guard/b.sh"
check "9 the primary HEAD is now origin/main" "$($G rev-parse HEAD)" "$cur9"
check "9 the stamp is cur" "$(cat "$W/pstate/station-periodic.synced-sha")" "$cur9"

before10="$($G rev-parse HEAD)"
advance c
rm -f "$W/pstate/station-periodic.synced-sha"
run
contains "10 first pass behind origin/main stamps HEAD as baseline" "$out" "catchup=baseline"
check "10 baseline stamp is local HEAD not origin/main" "$(cat "$W/pstate/station-periodic.synced-sha")" "$before10"
run
contains "10 next pass syncs the commits that preceded installation" "$calls" "files: marketplace/plugins/himmel-guard/c.sh"
contains "10 catchup reports synced:1" "$out" "catchup=synced:1"

probe="$W/probe"; mkdir -p "$probe"
owe_stdin_ok=1
printf '{"actor":"proof"}' | bash "$KIT/owe.sh" add --chief c --kind step --key ACME-1 --text x --metadata-stdin --bucket "$probe" >/dev/null 2>&1 || owe_stdin_ok=0
state="$(. "$KIT/../../lib/ticket-status.sh" >/dev/null 2>&1; ts_state_dir)"
mkdir -p "$state"
printf 'proof\t2026-11-16\tthe live proof\tthe live proof: owed -> proof by 2026-11-16\n' |
    python3 -I "$KIT/owed-events.py" spool --spool "$state/owe-spool.jsonl" --key ACME-100 --pr 7 --repo owner/repo
owed_n() { bash "$KIT/owe.sh" list --all --json --bucket "$BUCKET" | python3 -I -c 'import json,sys; print(len(json.load(sys.stdin)))'; }
claims() { python3 -I -c 'import json,sys; print(sum(1 for l in open(sys.argv[1]) if l.strip() and json.loads(l)["kind"] == "claim"))' "$state/owe-spool.jsonl"; }
check "6 no row before the pass" "$(owed_n)" 0
run
check "6 the pass claimed the spool row with no tick" "$(claims)" 1
if [ "$owe_stdin_ok" -eq 1 ]; then
    contains "6 drain ok" "$out" "drain=ok"
    check "6 the spool row reached owed.jsonl with no tick" "$(owed_n)" 1
    run
    check "6 a re-run adds no second row" "$(owed_n)" 1
else
    echo "SKIP - 6 drain=ok and owed.jsonl row count: this host's owe.sh add --metadata-stdin reads an empty stdin (macOS); run on Linux"
fi

EP="$W/envprimary"; mkdir -p "$EP" "$W/envroot/slugx/envprimary"
git -C "$EP" init -q . && git -C "$EP" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
git -C "$EP" update-ref refs/remotes/origin/main HEAD
printf 'HANDOVER_DIR=%s\nUSER_SLUG=slugx\n' "$W/envroot" > "$EP/.env"
cat > "$W/drain" <<'EOF'
#!/usr/bin/env bash
echo "drain $* HD=${HANDOVER_DIR:-}" >> "$PS_T_CALLS"
EOF
chmod +x "$W/drain"
: > "$CALLS"
out="$(env -u HANDOVER_DIR -u USER_SLUG -u PS_BUCKET -u PS_CHIEF PS_PRIMARY="$EP" PS_STATE_DIR="$W/pstate2" PS_DRAIN="$W/drain" bash "$SCRIPT" 2>&1)"; rc=$?
calls="$(cat "$CALLS")"
check "8 env-loaded run rc" "$rc" 0
contains "8 the drain got the bucket resolved from .env" "$calls" "--bucket $W/envroot/slugx/envprimary"
contains "8 the chief derives from the bucket, not the literal chief" "$calls" "--chief envprimary"
contains "8 HANDOVER_DIR from .env reached the drain child" "$calls" "HD=$W/envroot"

out="$(HIMMEL_TEST_FIXTURE='' bash "$SCRIPT" 2>&1)"; rc=$?
check "7 seams outside fixture mode are refused" "$rc" 2
contains "7 the refusal names the seam" "$out" "honoured only under HIMMEL_TEST_FIXTURE=1"

for seam in PS_BUCKET PS_TIMEOUT PS_STATE_DIR PS_CHIEF; do
    out="$(env -i PATH="$PATH" HOME="$HOME" "$seam=x" bash "$SCRIPT" 2>&1)"; rc=$?
    check "7 $seam refused outside fixture mode rc" "$rc" 2
    contains "7 $seam refusal names it" "$out" "periodic-state: $seam is honoured only"
done

cat > "$W/baddrain" <<'EOF'
#!/usr/bin/env bash
echo '{"spool_bad": [3]}'
echo "drain diagnostic marker" >&2
exit 1
EOF
chmod +x "$W/baddrain"
out="$(PS_DRAIN="$W/baddrain" bash "$SCRIPT" 2>&1)"; rc=$?
check "14 a failed drain fails the pass" "$rc" 1
contains "14 the line reports drain=fail" "$out" "drain=fail"
contains "14 the drain diagnostic is left in the out file" "$(cat "$PS_STATE_DIR/station-periodic.out")" "drain diagnostic marker"

cat > "$W/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$PS_T_CALLS"
EOF
chmod +x "$W/systemctl"
UD="$W/units"
: > "$CALLS"
out="$(PS_UNIT_DIR="$UD" PS_SYSTEMCTL="$W/systemctl" PS_OS=Linux bash "$SCRIPT" arm --dry-run 2>&1)"; rc=$?
check "9 arm --dry-run rc" "$rc" 0
contains "9 dry-run says it would install" "$out" "DRY periodic-state: would install"
check "9 dry-run writes no unit" "$(find "$UD" -type f 2>/dev/null | wc -l | tr -d ' ')" 0
check "9 dry-run runs no systemctl" "$(cat "$CALLS")" ""

: > "$CALLS"
out="$(PS_UNIT_DIR="$UD" PS_SYSTEMCTL="$W/systemctl" PS_OS=Linux bash "$SCRIPT" arm 2>&1)"; rc=$?
check "10 arm rc" "$rc" 0
ROOT_REAL="$(cd "$HERE/../.." && pwd -P)"
contains "10 service ExecStart is rendered to this checkout" "$(cat "$UD/himmel-station-periodic.service")" "ExecStart=/usr/bin/env bash $ROOT_REAL/scripts/station-ops/periodic-state.sh"
lacks "10 no placeholder left in the service" "$(cat "$UD/himmel-station-periodic.service")" "@HIMMEL_ROOT@"
contains "10 timer carries its cadence" "$(cat "$UD/himmel-station-periodic.timer")" "OnUnitActiveSec=15min"
contains "10 timer is enabled" "$(cat "$CALLS")" "systemctl --user enable --now himmel-station-periodic.timer"

out="$(PS_UNIT_DIR="$UD" PS_PLIST_DIR="$W/agents" PS_LAUNCHCTL=true PS_OS=Darwin bash "$SCRIPT" arm 2>&1)"; rc=$?
check "11 mac arm rc" "$rc" 0
contains "11 plist ProgramArguments rendered" "$(cat "$W/agents/com.himmel.station-periodic.plist")" "$ROOT_REAL/scripts/station-ops/periodic-state.sh"
contains "11 plist home rendered" "$(cat "$W/agents/com.himmel.station-periodic.plist")" "$HOME/.himmel/station-periodic.err"

: > "$CALLS"
out="$(PS_UNIT_DIR="$UD" PS_SYSTEMCTL="$W/systemctl" PS_OS=Linux bash "$SCRIPT" disarm --dry-run 2>&1)"; rc=$?
contains "12 disarm --dry-run keeps the units" "$(ls "$UD")" "himmel-station-periodic.timer"
check "12 disarm --dry-run runs no systemctl" "$(cat "$CALLS")" ""
out="$(PS_UNIT_DIR="$UD" PS_SYSTEMCTL="$W/systemctl" PS_OS=Linux bash "$SCRIPT" disarm 2>&1)"; rc=$?
check "12 disarm rc" "$rc" 0
check "12 disarm removes the units" "$(find "$UD" -type f | wc -l | tr -d ' ')" 0
out="$(PS_UNIT_DIR="$UD" PS_SYSTEMCTL="$W/systemctl" PS_OS=Linux bash "$SCRIPT" disarm 2>&1)"
contains "12 second disarm is a no-op" "$out" "nothing armed"

out="$(env -i PATH="$PATH" HOME="$HOME" PS_UNIT_DIR=x bash "$SCRIPT" arm 2>&1)"; rc=$?
check "13 arm seam refused outside fixture mode rc" "$rc" 2

RU="$W/retire-units"; mkdir -p "$RU"
for u in himmel-pr-poll.service himmel-pr-poll.timer himmel-pr-poll-watchdog.service himmel-pr-poll-watchdog.timer himmel-station-periodic.timer; do : > "$RU/$u"; done
: > "$CALLS"
out="$(PS_DRAIN=true PS_UNIT_DIR="$RU" PS_SYSTEMCTL="$W/systemctl" PS_OS=Linux bash "$SCRIPT" 2>&1)"; rc=$?
calls="$(cat "$CALLS")"
check "15 a pass over an armed legacy poller rc" "$rc" 0
check "15 the retired poller timer is removed" "$([ -e "$RU/himmel-pr-poll.timer" ] && echo present || echo gone)" gone
check "15 the retired watchdog timer is removed" "$([ -e "$RU/himmel-pr-poll-watchdog.timer" ] && echo present || echo gone)" gone
contains "15 the poller timer is disabled" "$calls" "systemctl --user disable --now himmel-pr-poll.timer"
check "15 the periodic cadence unit is kept" "$([ -e "$RU/himmel-station-periodic.timer" ] && echo kept || echo lost)" kept
contains "15 the PERIODIC line is unchanged" "$out" "PERIODIC waiter="

: > "$CALLS"
out="$(PS_DRAIN=true PS_UNIT_DIR="$RU" PS_SYSTEMCTL="$W/systemctl" PS_OS=Linux bash "$SCRIPT" 2>&1)"
lacks "15 the next pass makes no systemctl call" "$(cat "$CALLS")" "systemctl"

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
