#!/usr/bin/env bash
# Promise: periodic-state.sh drains owe-spool rows into owed.jsonl and syncs the station to a newly merged main with no kit console waiter running, runs heal and usage only when no waiter is live, is idempotent on a re-run, and refuses its test seams outside HIMMEL_TEST_FIXTURE=1 (a T3 chief runs no waiter, so without this pass merged guard fixes and owed rows never reach the station).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/periodic-state.sh"
KIT="$HERE/../handover/chief-kit"
W="$(mktemp -d "${TMPDIR:?}/periodic-state.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
export HIMMEL_POLICY_FOLLOWS_HOME=1 T3CODE_HOME="$W/t3home"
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

MU="$W/mr-units"
mr() { PS_UNIT_DIR="$MU" PS_SYSTEMCTL="$W/systemctl" PS_OS=Linux bash "$SCRIPT" "$@" 2>&1; }
mr arm >/dev/null
: > "$CALLS"
out="$(mr arm --unit merge-runner)"; rc=$?
check "mr1 arm --unit merge-runner rc" "$rc" 0
svc="$(cat "$MU/himmel-merge-runner.service")"
contains "mr1 the service runs the scan from this checkout" "$svc" "ExecStart=/usr/bin/env bash $ROOT_REAL/scripts/handover/silent-go-merge.sh --go-scan --state %h/.himmel/state/cp/merge-runner.log"
contains "mr1 the service keeps the children of a finished pass" "$svc" "KillMode=process"
contains "mr1 the service runs in the checkout" "$svc" "WorkingDirectory=$ROOT_REAL"
lacks "mr1 no placeholder left" "$svc" "@HIMMEL_ROOT@"
contains "mr1 the timer counts from the end of a pass" "$(cat "$MU/himmel-merge-runner.timer")" "OnUnitInactiveSec=60s"
contains "mr1 the merge timer is enabled" "$(cat "$CALLS")" "systemctl --user enable --now himmel-merge-runner.timer"
out="$(mr disarm --unit merge-runner)"; rc=$?
check "mr2 disarm --unit merge-runner rc" "$rc" 0
check "mr2 it removes only the merge units" "$(find "$MU" -type f | sed 's|.*/||' | sort | tr '\n' ' ')" "himmel-station-periodic.service himmel-station-periodic.timer "
mr arm --unit chief-news >/dev/null
contains "mr2b arm --unit chief-news runs the news round from this checkout" "$(cat "$MU/himmel-chief-news.service")" "ExecStart=/usr/bin/env python3 -I $ROOT_REAL/scripts/station-ops/chief-news.py run"
contains "mr2b the news timer is enabled" "$(cat "$CALLS")" "systemctl --user enable --now himmel-chief-news.timer"
mr disarm --unit chief-news >/dev/null
out="$(mr arm --unit other)"; rc=$?
check "mr3 an unknown unit exits 1" "$rc" 1
contains "mr3 it names the unit" "$out" "unknown unit: other"
out="$(PS_UNIT_DIR="$MU" PS_PLIST_DIR="$W/mr-agents" PS_LAUNCHCTL=true PS_OS=Darwin bash "$SCRIPT" arm --unit merge-runner 2>&1)"; rc=$?
check "mr4 macOS refuses the merge unit" "$rc" 2
check "mr4 and writes no plist" "$(find "$W/mr-agents" -type f 2>/dev/null | wc -l | tr -d ' ')" 0

UA=11111111-1111-1111-1111-111111111111
UB=22222222-2222-2222-2222-222222222222
UC=33333333-3333-3333-3333-333333333333
export PARITY_NOW=1800000000
utc() { node -e 'process.stdout.write(new Date(process.argv[1]*1000).toISOString().replace(/\.\d+Z$/,"Z"))' "$1"; }
T3BIN="$W/t3bin"; mkdir -p "$T3BIN" "$T3CODE_HOME/userdata" "$HOME/.himmel"
printf '#!/usr/bin/env bash\necho x >> "%s"\ncat "%s"\n' "$W/t3calls" "$W/links.json" > "$T3BIN/t3"; chmod +x "$T3BIN/t3"
export PATH="$T3BIN:$PATH"
printf '[{"environmentId":"%s","status":"reachable","expiresAt":null}]\n' "$UB" > "$W/links.json"
printf '{"providerInstances":{"codex":{}}}\n' > "$T3CODE_HOME/userdata/settings.json"
ST="$PS_STATE_DIR"; SNAP="$ST/station-policy.json"; GEN="$ST/peer-generation.json"
CFG="$HOME/.himmel/config.json"
paired_cfg() { jq -n --arg a "$1" --arg b "$UB" '{station:{id:"overlord",t3_environment_id:$a,peer:{id:"mac-mini",t3_environment_id:$b}},policy:{K:"1"}}' > "$CFG"; }
solo_cfg() { jq -n --arg a "$1" '{station:{id:"overlord",t3_environment_id:$a},policy:{K:"1"}}' > "$CFG"; }
bind_file() { printf '%s\n' "$1" > "$T3CODE_HOME/userdata/environment-id"; }
reference() { bash "$HERE/policy-parity.sh" emit --repo "$P"; }
rm -f "$GEN"; : > "$W/waiter-live"
pass() {
    printf 'old\n' > "$SNAP"; printf 'LAST-SEED\n' > "$ST/station-periodic.last"; : > "$ST/station-periodic.out"
    : > "$W/t3calls"
    run
    outfile="$(cat "$ST/station-periodic.out")"
}
expect() {
    contains "$1 line" "$out" "$2"
    check "$1 rc" "$rc" "$3"
    if [ "$3" = 0 ]; then lacks "$1 LAST advanced" "$(cat "$ST/station-periodic.last")" LAST-SEED
    else check "$1 LAST unchanged" "$(cat "$ST/station-periodic.last")" LAST-SEED; fi
}
fresh() { check "$1 snapshot is a fresh emit" "$(cat "$SNAP")" "$(reference)"; }  # read-sink-ok: fixture file under this test's scratch dir

bind_file "$UA"; solo_cfg "$UA"
pass
check "P1 full line" "$(printf '%s\n' "$out" | grep PERIODIC)" "PERIODIC waiter=live drain=ok catchup=skip-waiter heal=skip-waiter usage=skip-waiter parity=emitted t3parity=skip-unpaired"
expect "P1 no peer" "parity=emitted t3parity=skip-unpaired" 0; fresh "P1"
lacks "P1 no t3-compare line" "$outfile" "t3 parity"
solo_cfg "$UC"; pass
expect "P2 unpaired mismatch" "t3parity=fail-binding" 1; fresh "P2"
contains "P2 bind hint" "$outfile" "bind with: set .station.t3_environment_id"

paired_cfg "$UA"; pass
expect "P3 no generation" "parity=emitted t3parity=fail-missing" 1; fresh "P3"

envelope() {
    jq -nc --arg s "$1" --arg e "$2" --arg at "$(utc $PARITY_NOW)" \
        '{v:1,station_id:$s,environment_id:$e,read_at:$at,server_version:"1",preferences:{newWorktreesStartFromOrigin:true},machine_local:{},unclassified:[],mcp:{}}'
}
jq -nc --argjson pol "$(reference | jq -c --arg b "$UB" '.station_id="mac-mini" | .t3.environment_id=$b | .t3.links=[]')" \
    --argjson l "$(envelope overlord "$UA")" --argjson r "$(envelope mac-mini "$UB")" \
    '{v:1,local_station:"overlord",peer_station:"mac-mini",peer_policy:$pol,envelopes:{local:$l,peer:$r}}' > "$W/good.json"
gen() { jq -c "$1" "$W/good.json" > "$GEN"; }

gen .; pass
expect "P4 clean" "parity=ok t3parity=ok" 0; fresh "P4"
gen '.peer_policy.policy.K="2"'; pass
expect "P5 policy drift" "parity=fail-drift t3parity=ok" 1; fresh "P5"
gen '.peer_policy="junk"'; pass
expect "P6 malformed peer" "parity=fail t3parity=fail" 1; fresh "P6"
gen '.envelopes.peer.preferences.newWorktreesStartFromOrigin=false'; pass
expect "P7 preference drift" "parity=ok t3parity=fail-drift" 1; fresh "P7"
contains "P7 differs line" "$outfile" "DIFFERS      newWorktreesStartFromOrigin  overlord and mac-mini hold different values"
gen ".envelopes.peer.read_at=\"$(utc $((PARITY_NOW - 86401)))\""; pass
expect "P8 stale" "t3parity=fail-stale" 1
gen '.envelopes.local.truncated=false'; pass
expect "P9 raw key" "parity=ok t3parity=fail" 1; fresh "P9"

gen .; cp "$CFG" "$W/cfg.bak"; echo '{' > "$CFG"; pass
expect "P10 emit failure" "parity=fail t3parity=fail" 1
check "P10 prior snapshot kept" "$(cat "$SNAP")" old  # read-sink-ok: fixture file under this test's scratch dir
contains "P10 emit message" "$outfile" "local config unreadable"
cp "$W/cfg.bak" "$CFG"

gen .; cp "$GEN" "$W/before.json"
bash "$HERE/policy-parity.sh" t3-publish <(echo '{}') <(echo '{}') <(echo '{}') >/dev/null 2>&1
check "P11 failed publish rc" "$?" 2
check "P11 generation kept" "$(cat "$GEN")" "$(cat "$W/before.json")"  # read-sink-ok: fixture file under this test's scratch dir
pass; expect "P11 after failed publish" "t3parity=ok" 0

jq -c '.envelopes.peer.preferences.newWorktreesStartFromOrigin=false' "$W/good.json" > "$W/A.json"
jq -c '.peer_policy.policy.K="2"' "$W/good.json" > "$W/B.json"
for waiter in live none; do
    if [ "$waiter" = live ]; then : > "$W/waiter-live"; else rm -f "$W/waiter-live"; fi
    for pair in "A B parity=ok t3parity=fail-drift" "B A parity=fail-drift t3parity=ok"; do
        read -r first second a b <<< "$pair"
        cp "$W/$first.json" "$GEN"; cp "$W/$second.json" "$W/next.json"
        printf '#!/usr/bin/env bash\ncp "%s" "%s.new" && mv "%s.new" "%s"\n' "$W/next.json" "$GEN" "$GEN" "$GEN" > "$W/between"; chmod +x "$W/between"
        PS_PARITY_BETWEEN="$W/between" pass
        expect "P12 $first $waiter" "$a $b" 1
        check "P12 $first $waiter one probe" "$(grep -c x "$W/t3calls")" 1
    done
    gen .
    printf '#!/usr/bin/env bash\necho junk > "%s"\n' "$T3CODE_HOME/userdata/environment-id" > "$W/between"; chmod +x "$W/between"
    PS_PARITY_BETWEEN="$W/between" pass
    expect "P13 binding turns bad $waiter" "parity=ok t3parity=fail" 1
    contains "P13 $waiter diagnostic" "$outfile" "T3 environment-id malformed"
    check "P13 $waiter one probe" "$(grep -c x "$W/t3calls")" 1
    bind_file "$UA"; fresh "P13 $waiter"
done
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
