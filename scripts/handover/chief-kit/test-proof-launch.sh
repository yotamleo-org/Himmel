#!/usr/bin/env bash
# Promise: a fired proof wake arms exactly one read-only proof worker through the real gen-briefs.py and fleet_runtime, and a replayed, killed or lost run never arms a second worker for the same claim.
# test-proof-launch.sh - proof-launch.sh over a fixture repo with a real origin, the real owe.sh ledger, proof_wake.py, gen-briefs.py,
# fleet-manifest.sh and fleet_runtime.py; only the arm (headed-arm-worker.sh), launch-confirm.sh, gh, Jira and the worktree step are stubs.
# The arm stub writes the same launch-attempt receipt the real arm writes, through fleet_runtime's own writer.
# Run: bash scripts/handover/chief-kit/test-proof-launch.sh
# shellcheck disable=SC2016,SC2012  # single-quoted stub bodies expand at run time; ls of fixture-made names is safe
set -u
dflt_meta='{"actor":"proof","action":"next-step","due":"2026-12-30","source_pr":9001}'
HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$(cd "$HERE/../../lib" && pwd)"
LAUNCH="$HERE/proof-launch.sh"
KP=HIMMEL
KEY=$KP-9302
KEY2=$KP-9303
EVENT=$KP-9304
NOW0=1796126400
export UNGUARDED_LAUNCH_OK=1 HIMMEL_CORE_CHECK_BATCH=off
unset CLAUDE_GLM_CONFIG_DIR HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_BUS_NAME

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$3" = "$2" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi; }
contains() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (no '$3' in '$2')" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 ('$3' in '$2')" ;; *) pass "$1" ;; esac; }

# shellcheck source=../../lib/himmel-tmp.sh
. "$LIB/himmel-tmp.sh"
TMP_ROOT="$(himmel_tmp_root)" && mkdir -p "$TMP_ROOT" || exit 1
WORK="$(mktemp -d "$TMP_ROOT/proof-launch-test.XXXXXX")" || exit 1
WORK="$(cd "$WORK" && pwd -P)"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT

mkdir -p "$WORK/stub-jira"
cat > "$WORK/stub-jira/index.js" <<'EOF'
const fs = require('fs');
const a = process.argv.slice(2);
const after = (flag) => a.slice(a.indexOf(flag) + 1);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of after('--key')) console.log('NOT-CORE ' + k);
else if (a[0] === 'release' && a[1] === 'spec-check') for (const k of after('--mirror').slice(1)) console.log('SPEC ok ' + k + ' signed');
else if (a[0] === 'release' && a[1] === 'bucket-check') for (const k of after('--mirror').slice(1)) console.log('IN ' + k + ' current=v1.1.3 via=mirror');
else if (a[0] === 'mirror') process.exit(0);
else if (a[0] === 'live-test' && a[1] === '--json') process.stdout.write(fs.readFileSync(process.env.LT_FIXTURES + '/live-test-none.json', 'utf8'));
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
EOF
LT_FIXTURES="$(cd "$HERE/../../jira/src/fixtures" && pwd)"; export LT_FIXTURES
cat > "$WORK/jira" <<'EOF'
#!/bin/sh
case "$1" in
 comment) printf '%s\n' "$3" >> "$STUB_DIR/c.$2" ;;
 comments) cat "$STUB_DIR/c.$2" 2>/dev/null; exit 0 ;;
esac
EOF
printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/gh-down.sh"
cat > "$WORK/wt.sh" <<'EOF'
#!/usr/bin/env bash
w="$PWD/.claude/worktrees/$(printf '%s' "$1" | tr / +)"
git -C "$PWD" worktree add -q -b "$1" "$w" origin/main >/dev/null 2>&1 || exit 1
echo "created worktree $1"
EOF
chmod +x "$WORK/jira" "$WORK/gh-down.sh" "$WORK/wt.sh"

scenario() {
    S="$WORK/s$1"; rm -rf "$S"; mkdir -p "$S/home" "$S/handovers/u/b" "$S/mirror" "$S/state" "$S/stub"
    export HOME="$S/home" HANDOVER_DIR="$S/handovers" STUB_DIR="$S/stub" ARM_LOG="$S/arm.log" OWE_JIRA_CLI="$WORK/jira" \
        PROOF_LAUNCH_STATE="$S/state/proof-launch" TICKET_STATUS_STATE_DIR="$S/state" PROOF_WAKE_NOW="$NOW0" \
        GEN_BRIEFS_MIRROR="$S/mirror" GEN_BRIEFS_JIRA_CLI="$WORK/stub-jira/index.js" GEN_BRIEFS_GH_CMD="$WORK/gh-down.sh" \
        GEN_BRIEFS_WORKTREE_CMD="$WORK/wt.sh" GEN_BRIEFS_NO_WT_CHECK=1 BRIEF_LINT_JIRA_CLI="$WORK/stub-jira/index.js" BRIEF_LINT_MIRROR="$S/mirror" \
        PROOF_WAKE_GH="$WORK/gh-down.sh" PROOF_LAUNCH_CONFIRM_SECS=2
    unset PROOF_LAUNCH_KILL_AFTER PROOF_LAUNCH_MAX PROOF_LAUNCH_PER_HOUR PROOF_WAKE_GIT PROOF_LAUNCH_WAIT ARM_SLEEP
    : > "$ARM_LOG"; : > "$S/state-events"; : > "$S/state/status-events.jsonl"
    B="$S/handovers/u/b"; REPO="$S/repo"; M="$B/chief.fleet.json"
    git init -q --bare -b main "$S/origin.git"
    git clone -q "$S/origin.git" "$REPO" 2>/dev/null
    git -C "$REPO" config user.email t@example.com; git -C "$REPO" config user.name t
    mkdir -p "$REPO/scripts/handover/chief-kit"
    cat > "$REPO/scripts/handover/chief-kit/headed-arm-worker.sh" <<'EOF'
#!/usr/bin/env bash
fleet=""; while [ "$#" -gt 0 ]; do case "$1" in --fleet) fleet="$2"; shift 2 ;; --lane|--profile|--chief) shift 2 ;; *) break ;; esac; done
stem="$1" doc="$2" sig="$3" log="$5"
printf '%s\n' "$stem" >> "$ARM_LOG"
printf 'LAUNCH-START %s epoch=%s\n' "$stem" "$(date +%s)" >> "$log"
if [ -e "$STUB_DIR/arm-refuse-early" ]; then printf 'LAUNCH-REFUSED %s refused before an attempt was bound\n' "$stem" >> "$log"; exit 10; fi
receipt() { python3 -I -c 'import sys, uuid
sys.path.insert(0, sys.argv[1])
import fleet_runtime
fleet_runtime.receipt({"attempt_id": str(uuid.uuid4()), "name": sys.argv[2], "doc": sys.argv[3], "family": "fixture"}, sys.argv[4])' "$LIB" "$stem" "$doc" "$1"; }
if [ -e "$STUB_DIR/arm-refuse" ]; then receipt refused; printf 'LAUNCH-REFUSED %s the stub arm refuses\n' "$stem" >> "$log"; exit 1; fi
[ -z "${ARM_SLEEP:-}" ] || sleep "$ARM_SLEEP"
receipt launched
[ -z "$fleet" ] || bash "$(dirname "$0")/fleet-manifest.sh" add "$fleet" --lane native "$doc" >/dev/null
touch "$sig"
printf 'LAUNCH-OK %s launched\n' "$stem" >> "$log"
EOF
    cat > "$REPO/scripts/handover/chief-kit/launch-confirm.sh" <<'EOF'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do case "$1" in --since|--chief|--secs) shift 2 ;; *) break ;; esac; done
if grep -q "LAUNCH-OK $1" "$2" 2>/dev/null; then echo "LAUNCH-CONFIRMED $1 pid=1"; exit 0; fi
echo "LAUNCH-UNCONFIRMED $1 the stub saw no LAUNCH-OK" >&2; exit 1
EOF
    printf '#!/usr/bin/env bash\nexec bash %s/fleet-manifest.sh "$@"\n' "$HERE" > "$REPO/scripts/handover/chief-kit/fleet-manifest.sh"
    export LIB
    git -C "$REPO" add -A; git -C "$REPO" commit -q -m 'feat: the fixture repo (#9001)'
    git -C "$REPO" push -q origin HEAD:main 2>/dev/null; git -C "$REPO" fetch -q origin main
    SINCE="$(git -C "$REPO" rev-parse HEAD)"
    git clone -q "$S/origin.git" "$S/pusher" 2>/dev/null
    git -C "$S/pusher" config user.email t@example.com; git -C "$S/pusher" config user.name t
    DOC="$B/HIMMEL-nextleg-2026-12-05FA-chief.md"
    printf -- '---\nresume_cwd: %s\n---\n# chief\n## Results\n- 10:00 LIVE x\n' "$REPO" > "$DOC"
    bash "$HERE/fleet-manifest.sh" control init "$M" --target 4 >/dev/null 2>&1
    bash "$HERE/fleet-manifest.sh" control set "$M" --mode active --expect-gen 1 >/dev/null 2>&1
    mirror "$KEY"; mirror "$EVENT"
}
mirror() {
    printf -- '---\nkey: "%s"\nstatus: "To Do"\ntype: "Task"\npriority: "Medium"\nlabels: []\n---\n# %s: t\n\n## Description\n\nEdit the thing.\n\nDoD\n- %s\n\nProof\n- a RED row that fails before the change\n\n## Comments\n\nnone\n' \
        "$1" "$1" "${2:-the row is green}" > "$S/mirror/$1.md"
}
land() { git -C "$S/pusher" pull -q origin main 2>/dev/null; git -C "$S/pusher" commit -q --allow-empty -m "$1"; git -C "$S/pusher" push -q origin HEAD:main 2>/dev/null; }
owe() { OWE_NOW_EPOCH="${OWE_AT:-$NOW0}" bash "$HERE/owe.sh" "$@" --bucket "$B"; }
add_row() {
    owe add --chief c --kind step --key "${2:-$KEY}" --text "$1" --metadata "${3:-$dflt_meta}"
}
wake() {
    owe rewake --id "$1" --wake "$2" --reason 'waits on the event' --since-sha "$SINCE" --since-ts 2026-12-01T10:00:00Z
}
sha256() { python3 -I -c 'import hashlib, sys; print(hashlib.sha256(sys.argv[1].encode()).hexdigest())' "$1"; }
hold_lock() { python3 -I -c 'import fcntl, os, sys, time; os.makedirs(os.path.dirname(sys.argv[1]), exist_ok=True); fd = os.open(sys.argv[1], os.O_CREAT | os.O_RDWR, 0o600); fcntl.flock(fd, fcntl.LOCK_EX); time.sleep(float(sys.argv[2]))' "$1" "$2"; }
validate_row() {
    local refs; refs=$(printf '"%s",' "$@")
    printf '{"actor":"chief","action":"validate-proof","validation":"pending","owed_refs":[%s]}' "${refs%,}" |
        owe add --chief chief --kind proof --key "$KEY" --text 'Validate proof' --identity "$(sha256 "$*")" --metadata-stdin >/dev/null
}
close_row() { owe close --id "$1" --key "$KEY" --proof-result PASS --proof-artifact /x:1 >/dev/null 2>&1; }
woken_row() {
    local id; id=$(add_row "$2" "${3:-}" "${4:-}") && wake "$id" "$1"
}
launch() { bash "$LAUNCH" --bucket "$B" --doc "$DOC" --workers-from "$M" 2>&1; }
arms() { wc -l < "$ARM_LOG" | tr -d ' '; }
claims() { ls "$PROOF_LAUNCH_STATE"/*.json 2>/dev/null | wc -l | tr -d ' '; }
claim_field() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1])).get(sys.argv[2]))' "$(ls "$PROOF_LAUNCH_STATE"/*"-$3.json" | head -n 1)" "$2"; }
brief() { ls "$B"/"$KEY"-N0*-proof-wake-*.md 2>/dev/null | sed -n "${1:-1}p"; }
end_worker() { bash "$HERE/fleet-manifest.sh" remove "$M" "$@" >/dev/null 2>&1; }
later() { export PROOF_WAKE_NOW=$((PROOF_WAKE_NOW + $1)); }


scenario 1
o1=$(woken_row "merged:$EVENT" 'run the live check'); o2=$(woken_row "merged:$EVENT" 'run it on a fresh test VM'); o3=$(woken_row "merged:$EVENT" 'run the second check')
launch >/dev/null
check "11532-wake-launch: no arm before a [$EVENT] commit lands after since.sha" "0" "$(arms)"
check "11532-wake-launch: and no claim" "0" "$(claims)"
land "fix: [$EVENT] the named ticket merges (#9500)"
out="$(launch)"
check "11532-wake-launch: exactly one arm once it lands, for the key's two runnable rows" "1" "$(arms)"
contains "11532-wake-launch: it prints the DUTY-RAN line" "$out" "DUTY-RAN proof-launch $KEY N00000 rows=$o1,$o3 rc=0"
B1="$(brief)"
check "11532-wake-launch: gen-briefs wrote the brief" "yes" "$([ -s "$B1" ] && echo yes || echo no)"
contains "11532-wake-launch: the brief carries the proof-rows line of the runnable rows" "$(cat "$B1")" "proof-rows: $o1 $o3"
lacks "11532-staged-sibling-does-not-block: the staged sibling is not in the launch" "$(grep '^proof-rows:' "$B1")" "$o2"
launch >/dev/null
check "11532-wake-launch: the repeat run makes no arm" "1" "$(arms)"
check "11532-wake-launch: and writes no second claim" "1" "$(claims)"
check "11532-one-per-key: the claim holds both rows in one launch" "$o1 $o3" "$(python3 -I -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1]))["rows"]))' "$(ls "$PROOF_LAUNCH_STATE"/*.json | head -n 1)")"

scenario 2
o1=$(woken_row now 'run the live check')
hold_lock "$B/.proof-launch.lock" 3 &
holder=$!
sleep 1
bash "$LAUNCH" --bucket "$B" --doc "$DOC" --workers-from "$M" >/dev/null 2>&1; rc=$?
check "11532-lock-second-run-exits: exit 0 while another run holds the lock" "0" "$rc"
check "11532-lock-second-run-exits: no arm" "0" "$(arms)"
wait "$holder" 2>/dev/null
launch >/dev/null
check "11532-lock-second-run-exits: runs once the lock is free" "1" "$(arms)"

scenario 3
o1=$(woken_row now 'run it on a fresh test VM')
o2=$(add_row 'legacy row' "$KEY" '{"actor":"proof"}') || exit 1
jq -e --arg id "$o2" 'select(.id == $id and .actor == "proof")' "$B/owed.jsonl" >/dev/null || exit 1
jq -c --arg id "$o2" 'if .id == $id then del(.proof_wake) | .due = "2099-12-31" else . end' "$B/owed.jsonl" > "$B/legacy" || exit 1
mv "$B/legacy" "$B/owed.jsonl" || exit 1
launch >/dev/null
check "11532-staged-row-not-launched: a vm-staged row is never launched" "0" "$(arms)"
check "11532-legacy-due-notifies-not-launches: a row with neither wake nor source_pr is not launched" "0" "$(arms)"
scenario 4
o1=$(woken_row now 'run the live check')
validate_row "$o1"
launch >/dev/null
check "11532-validation-open-skips: an open validate-proof row naming the row holds the launch" "0" "$(arms)"

scenario 5
o1=$(woken_row date:2026-12-03 'run the live check')
launch >/dev/null
check "11532-date-fake-clock: not before the date" "0" "$(arms)"
later 259200
launch >/dev/null
check "11532-date-fake-clock: once the clock passes it" "1" "$(arms)"

scenario 6
o1=$(add_row 'KEEP next step: re-run the check' "$KEY" '{"actor":"proof","action":"next-step","due":"2026-12-02","source_pr":9001}')
launch >/dev/null
check "11532-keep-step-carries-source-pr-and-launches: launches immediately" "1" "$(arms)"
later 172800
launch >/dev/null
check "11532-keep-step-carries-source-pr-and-launches: stays launched across the former due date" "1" "$(arms)"
contains "11532-keep-step-carries-source-pr-and-launches: the brief names the merged PR" "$(cat "$(brief)")" "#9001"

scenario 7
printf -- '---\nkey: "%s"\nstatus: "To Do"\ntype: "Task"\npriority: "Medium"\nlabels: []\n---\n# %s: t\n\n## Description\n\nEdit the thing.\n\nDoD\n- the row is green\n\nProof\n- a fresh test VM install row\n\n## Comments\n\nnone\n' "$KEY" "$KEY" > "$S/mirror/$KEY.md"
o1=$(woken_row now 'run the unit suite on the station')
launch >/dev/null
check "11532-runnable-row-on-vm-ticket-launches: a runnable row of a ticket that names a VM launches" "1" "$(arms)"

scenario 8
o1=$(woken_row now 'run the live check')
PROOF_LAUNCH_KILL_AFTER=claim launch >/dev/null
check "11532-launch-kill-lost-retry: the kill left a claim and no arm" "1:0" "$(claims):$(arms)"
launch >/dev/null
check "11532-launch-kill-lost-retry: a young claim waits (no second claim, no arm)" "1:0" "$(claims):$(arms)"
later 700
launch >/dev/null
check "11532-launch-kill-lost-retry: an old claim with no arm is lost and retried" "2:1" "$(claims):$(arms)"
check "11532-launch-kill-lost-retry: the retry is attempt 2" "2" "$(claim_field . attempt 2)"

scenario 9
o1=$(woken_row now 'run the live check')
PROOF_LAUNCH_KILL_AFTER=gen-briefs launch >/dev/null
check "11532-kill-after-gen-briefs: the brief was written, nothing armed" "yes:0" "$([ -s "$(brief)" ] && echo yes || echo no):$(arms)"
later 700
launch >/dev/null
check "11532-kill-after-gen-briefs: the retry arms once" "1" "$(arms)"
check "11532-kill-after-gen-briefs: under a fresh label" "N00001" "$(claim_field . label 2)"

scenario 10
o1=$(woken_row now 'run the live check')
PROOF_LAUNCH_KILL_AFTER=arm launch >/dev/null
check "11532-kill-after-arm: the arm happened once" "1" "$(arms)"
end_worker "$(brief)"
later 700
launch >/dev/null
check "11532-kill-after-arm: the arm receipt is found, so no second arm" "1" "$(arms)"
check "11532-kill-after-arm: and the claim is recorded launched" "launched" "$(claim_field . outcome 1)"
scenario 11
o1=$(woken_row now 'run the live check')
PROOF_LAUNCH_KILL_AFTER=arm launch >/dev/null
end_worker "$(brief)"
rm -f "$HOME/.himmel/launch-refusals.jsonl"
later 700
launch >/dev/null
check "11532-receipt-deleted-rearms: with the receipt gone and no live session the next run arms again" "2" "$(arms)"

scenario 12
o1=$(woken_row now 'run the live check')
launch >/dev/null
F1="$(brief)"
o2=$(woken_row now 'run another check')
launch >/dev/null
check "11532-second-launch-same-key: a live worker holds the key, so no second arm" "1" "$(arms)"
end_worker "$F1"
close_row "$o1"
launch >/dev/null
check "11532-second-launch-same-key: the same day, a second arm" "2" "$(arms)"
check "11532-second-launch-same-key: under a new label, the first brief kept" "yes" "$([ -s "$F1" ] && [ -s "$B/$KEY-N00001-proof-wake-2026-12-01.md" ] && echo yes || echo no)"
end_worker "$B/$KEY-N00001-proof-wake-2026-12-01.md"
o3=$(woken_row now 'run a third check')
close_row "$o2"
later 86400
launch >/dev/null
check "11532-second-launch-same-key: a later day, a third arm with that day in its stem" "3" "$(arms)"
check "11532-second-launch-same-key: dated 2026-12-02" "yes" "$([ -s "$B/$KEY-N00002-proof-wake-2026-12-02.md" ] && echo yes || echo no)"

scenario 13
o1=$(woken_row now 'run the live check')
: > "$STUB_DIR/arm-refuse"
launch >/dev/null
check "11532-admission-is-headed-arm: the arm's refusal is recorded refused" "refused" "$(claim_field . outcome 1)"
check "11532-admission-is-headed-arm: proof_launch.py holds no admission check of its own" "0" "$(grep -c -E 'admit|FLEET_LAUNCH' "$HERE/proof_launch.py")"

scenario 14
o1=$(woken_row now 'run the live check')
launch >/dev/null
end_worker "$(brief)"
launch >/dev/null
check "11532-worker-ended-refires: refired once the worker is gone and nothing binds the row" "2" "$(arms)"
check "11532-worker-ended-refires: the first claim records that it ended" "True" "$(claim_field . ended 1)"

scenario 15
o1=$(woken_row now 'run the live check')
launch >/dev/null
end_worker "$(brief)"
validate_row "$o1"
launch >/dev/null
check "11532-verdict-posted-no-refire: a bound row is not refired" "1" "$(arms)"

scenario 16
o1=$(woken_row now 'run the live check')
: > "$STUB_DIR/arm-refuse"
launch >/dev/null; launch >/dev/null; launch >/dev/null
check "11532-refused-thrice-notice: three attempts" "3" "$(arms)"
check "11532-refused-thrice-notice: no notice before the third has failed" "0" "$(owe list --all --json | jq '[.[] | select(.event == "proof-launch-failed")] | length')"
launch >/dev/null; launch >/dev/null
check "11532-refused-thrice-notice: no fourth arm" "3" "$(arms)"
check "11532-refused-thrice-notice: exactly one notice" "1" "$(owe list --all --json | jq '[.[] | select(.event == "proof-launch-failed")] | length')"

scenario 17
export PROOF_LAUNCH_PER_HOUR=1
o1=$(woken_row now 'run the live check')
launch >/dev/null
end_worker "$(brief)"
close_row "$o1"
o2=$(woken_row now 'run a check on another key' "$KEY2")
mirror "$KEY2"
launch >/dev/null
check "11532-caps: the first claim was archived with its closed row, and still counts toward the hourly cap" "1:yes" "$(arms):$([ "$(find "$PROOF_LAUNCH_STATE/archive" -name "*.json" | wc -l | tr -d " ")" = 1 ] && echo yes || echo no)"
later 3700
launch >/dev/null
check "11532-caps: an hour later the cap is open again" "2" "$(arms)"
scenario 18
export PROOF_LAUNCH_PER_HOUR=1
: > "$STUB_DIR/arm-refuse"
o1=$(woken_row now 'run the live check')
launch >/dev/null
rm -f "$STUB_DIR/arm-refuse"
launch >/dev/null
check "11532-caps: a refused claim does not count toward the hourly cap" "2" "$(arms)"
unset PROOF_LAUNCH_PER_HOUR
scenario 19
export PROOF_LAUNCH_MAX=1
o1=$(woken_row now 'run the live check')
o2=$(woken_row now 'run a check on another key' "$KEY2")
mirror "$KEY2"
launch >/dev/null
check "11532-caps: at most PROOF_LAUNCH_MAX arms a run" "1" "$(arms)"
unset PROOF_LAUNCH_MAX

scenario 20
o1=$(woken_row now 'run the live check')
git -C "$REPO" remote set-url origin "$S/gone.git"
out=$(launch)
contains "11532-fetch-failure-skips: a failed fetch is named" "$out" "PROOF-LAUNCH-SKIP"
check "11532-fetch-failure-skips: a failed fetch arms nothing" "0" "$(arms)"
git -C "$REPO" remote set-url origin "$S/origin.git"
launch >/dev/null
check "11532-fetch-failure-skips: the next run with a good fetch arms" "1" "$(arms)"

scenario 21
mkdir -p "$PROOF_LAUNCH_STATE"
printf '{"bucket": "/another/bucket", "key": "%s-9399", "rows": ["Q9"], "created": %s, "outcome": "launched"}' "$KP" "$NOW0" > "$PROOF_LAUNCH_STATE/$KP-9399-aaaaaaaaaaaa-1.json"
o1=$(woken_row now 'run the live check')
launch >/dev/null
check "11532-claims-per-bucket: another bucket's claim is not archived by this bucket" "yes" "$([ -f "$PROOF_LAUNCH_STATE/$KP-9399-aaaaaaaaaaaa-1.json" ] && echo yes || echo no)"

scenario 22
o1=$(woken_row now 'first check')
PROOF_LAUNCH_KILL_AFTER=claim launch >/dev/null
o2=$(woken_row now 'second check')
launch >/dev/null
check "11532-claims-per-key: a changed row set waits for the unsettled claim of its key" "0" "$(arms)"
later 700
launch >/dev/null
check "11532-claims-per-key: once the old claim is settled the key launches" "1" "$(arms)"

scenario 23
o1=$(woken_row now 'run the live check')
launch >/dev/null
ids_only=$(sha256 "$o1" | cut -c1-12)
check "11532-claims-per-bucket: the claim name carries the bucket, not just the key and rows" "1:no" "$(claims):$([ -f "$PROOF_LAUNCH_STATE/$KEY-$ids_only-1.json" ] && echo yes || echo no)"
check "11532-claims-per-bucket: a claim file is private to its owner" "600" "$(python3 -I -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$(ls "$PROOF_LAUNCH_STATE"/*-1.json | head -n 1)")"

scenario 24
export ARM_SLEEP=4 PROOF_LAUNCH_WAIT=1
o1=$(woken_row now 'run the live check')
launch >/dev/null
launch >/dev/null
check "11532-launcher-still-running: a launcher past the wait is not retried while its claim is young" "1:1" "$(claims):$(arms)"
sleep 5
end_worker "$(brief)"
later 700
launch >/dev/null
check "11532-launcher-still-running: its receipt settles the claim as launched, no second arm" "1:launched" "$(arms):$(claim_field . outcome 1)"

scenario 25
o1=$(woken_row now 'a row under a key with a suffix' "$KP-11532-S3")
o2=$(woken_row now 'a row under a key that climbs out' '../escape')
o3=$(woken_row now 'a row under a plain key')
out=$(launch)
contains "11532-odd-key-skipped: a key with a suffix is named and skipped" "$out" "PROOF-LAUNCH-SKIP '$KP-11532-S3'"
contains "11532-odd-key-skipped: a key that climbs out is named and skipped" "$out" "PROOF-LAUNCH-SKIP '../escape'"
check "11532-odd-key-skipped: the plain key still launches, once" "1:1" "$(arms):$(claims)"
check "11532-odd-key-skipped: no claim is written outside the claim directory" "0" "$(find "$S/state" -maxdepth 1 -name 'escape*' | wc -l | tr -d ' ')"
launch >/dev/null
check "11532-odd-key-skipped: a second run neither crashes nor re-arms" "1" "$(arms)"

scenario 26
o1=$(woken_row now 'run the live check')
: > "$STUB_DIR/arm-refuse-early"
launch >/dev/null
check "11532-refused-early-retries: a launch refused before an attempt is bound is recorded refused" "refused" "$(claim_field . outcome 1)"
rm -f "$STUB_DIR/arm-refuse-early"
launch >/dev/null
check "11532-refused-early-retries: the next run retries it, its pending row holds no key" "2" "$(arms)"

scenario 27
o1=$(woken_row now 'run the live check')
o2=$(woken_row now 'run a check on another key' "$KEY2")
mirror "$KEY2"
( unset PROOF_WAKE_NOW; ARM_SLEEP=2 launch >/dev/null )
check "11532-claim-stamp: each claim carries the clock at its own creation" "2:True" "$(arms):$(python3 -I -c 'import glob, json, sys; c = sorted(json.load(open(p))["created"] for p in glob.glob(sys.argv[1] + "/*.json")); print(c[-1] - c[0] >= 2)' "$PROOF_LAUNCH_STATE")"

scenario 28
o1=$(woken_row now 'run the live check')
hold_lock "$PROOF_LAUNCH_STATE/.cap.lock" 6 &
holder=$!
sleep 1
launch >/dev/null &
runner=$!
sleep 3
check "11532-cap-lock-shared: a run waits on the lock of the shared claim directory before it claims" "0:0" "$(claims):$(arms)"
wait "$runner" 2>/dev/null; wait "$holder" 2>/dev/null
check "11532-cap-lock-shared: it launches once the lock is free" "1:1" "$(claims):$(arms)"

printf 'launch\tlaunch-x\ncloud-brief\tbriefs-x\narchive\tarchive-x\n' > "$WORK/remap.tsv"
for tag in default remapped; do
    lf=launch; af=archive
    if [ "$tag" = remapped ]; then lf=launch-x; af=archive-x; export HANDOVER_LAYOUT_TABLE="$WORK/remap.tsv"; fi
    scenario "9-$tag"
    mkdir -p "$B/$lf" "$B/$af/2026-11"
    : > "$B/$lf/launch-N00000.sh"; : > "$B/$af/2026-11/launch-N00001.sh"; : > "$B/launch-N00002.sh"
    o1=$(woken_row now 'run the live check')
    out="$(launch)"
    contains "11583-$tag: a label used in $lf/, in $af/ or at the top is skipped, and the launch runs" "$out" "DUTY-RAN proof-launch $KEY N00003 rows=$o1 rc=0"
    check "11583-$tag: the launcher it ran lies in $lf/" "yes:1" "$([ -s "$B/$lf/launch-N00003.sh" ] && echo yes || echo no):$(arms)"
    unset HANDOVER_LAYOUT_TABLE
done

if [ "$fails" -eq 0 ]; then echo "OK"; else echo "FAILED: $fails"; exit 1; fi
