#!/usr/bin/env bash
# test-boat-run.sh — offline self-test for the boat.dev backend.
# Promise: bytes returned from a boat sandbox are released only after the real scanner, the boat key shapes and the needle count all pass.
# selector: names boat-api.sh boat-gates.sh boat-ledger.sh boat-model.sh fake-boat-api.mjs sshd-fixture.sh
# shellcheck disable=SC2016
set -uo pipefail
umask 022

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
SCAN="$HERE/scan-stream.mjs"
# shellcheck source=../../lib/prim.sh
. "$REPO_ROOT/scripts/lib/prim.sh" || exit 1
# shellcheck source=../../lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh" || exit 1
WORK="$(himmel_tmp_mkdir boat-test)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HIMMEL_BOAT_TEST=1
unset SUITE_TIER_MODE SUITE_CHANGED_SINCE SUITE_IMPACTED_FROM_BASE SUITE_MANIFEST SUITE_REPORT_PR

FAILED=0
CASES=0
check() {
  local label="$1"; shift
  CASES=$((CASES + 1))
  if "$@"; then echo "PASS $label"; else echo "FAIL $label"; FAILED=$((FAILED + 1)); fi
}
rc_is() { [ "$rc" -eq "$1" ]; }
said() { grep -qF -- "$1" "$WORK/err"; }
empty_out() { [ ! -s "$WORK/out" ]; }

main_checks() {
OR_KEY="sk-or-v1-$(printf %s {0..9} {a..z})"
BOAT_KEY="boat_$(printf %s {0..9} {a..p})"
TOKEN="job-token-4f2c9a7e1b"

scan() {
  local mode="$1" input="$2"; shift 2
  printf '%s' "$input" | env BOAT_SCAN_NEEDLES="$TOKEN" "$@" node "$SCAN" "$mode" >"$WORK/out" 2>"$WORK/err"
  rc=$?
}
reply() { node -e 'process.stdout.write(JSON.stringify({exitCode:0,stdout:process.argv[1],stderr:process.argv[2]}))' -- "$1" "$2"; }
withheld() {
  check "$1: exit 3" rc_is 3
  check "$1: reason" said "$2"
  check "$1: nothing released" empty_out
  check "$1: no returned secret on stderr" bash -c '! grep -qF -e "$0" -e "$1" -e "$2" "$3"' "$OR_KEY" "$BOAT_KEY" "$TOKEN" "$WORK/err"
}

echo "== scan helper =="
scan response "$(reply 'all tests passed' 'warning: none')"
check "scan-clean-released: exit 0" rc_is 0
check "scan-clean-released: output" grep -qF '"stdout":"all tests passed"' "$WORK/out"
scan response "$(reply "key $OR_KEY" '')";  withheld scan-stdout-key-withheld "scanner=1"
scan response "$(reply 'ok' "$OR_KEY")";    withheld scan-stderr-only-key-withheld "scanner=1"
scan response "$(reply "$BOAT_KEY" '')";    withheld scan-boat-key-shape-withheld "boat-shape=1"
scan response "$(reply "x $TOKEN y" '')";   withheld scan-token-returned-withheld "needle=1"
scan text "{\"error\":\"$OR_KEY\"}";        withheld scan-error-body-text-withheld "scanner=1"
scan text '{"model":"m","usd":0}';          check "a clean receipt is released" rc_is 0
scan events "$(printf '{"type":"stdout","data":"%s"}\n{"type":"stdout","data":"%s"}\n{"type":"exit","exitCode":0}\n' "${BOAT_KEY:0:9}" "${BOAT_KEY:9}")"
withheld scan-split-across-events "boat-shape=1"
scan events '{"type":"stdout","data":"hi"}'; withheld scan-missing-exit-event "missing-exit-code"
node -e 'process.stdout.write(JSON.stringify({exitCode:0,stdout:"a ".repeat(2200000),stderr:""}))' > "$WORK/big.json"
env BOAT_SCAN_NEEDLES="$TOKEN" node "$SCAN" response <"$WORK/big.json" >"$WORK/out" 2>"$WORK/err"; rc=$?
withheld scan-over-cap-withheld "over-cap"
scan response '{"exitCode":0,"stdout":"x"}'; withheld scan-missing-stream-withheld "missing-stream"
scan response '{"exitCode":0,"stdout":"x","stderr":"","truncated":true}'; withheld scan-vendor-truncation-withheld "vendor-truncation"
printf 'process.exit(2);\n' > "$WORK/broken.mjs"
scan response "$(reply ok '')" HIMMEL_BOAT_SCAN_SCANNER="$WORK/broken.mjs"; withheld scan-scanner-error-withheld "scanner-failure"
scan response "$(reply ok '')" HIMMEL_BOAT_SCAN_PRODUCER=false; withheld scan-producer-fails-withheld "scanner-failure"
printf '#!/bin/sh\nprintf clean\nexit 1\n' > "$WORK/partial"; chmod +x "$WORK/partial"
scan response "$(reply ok '')" HIMMEL_BOAT_SCAN_PRODUCER="$WORK/partial"; withheld scan-partial-producer-withheld "scanner-failure"
mkdir -p "$WORK/nobash"; printf '#!/bin/sh\nexit 0\n' > "$WORK/nobash/bash"; chmod +x "$WORK/nobash/bash"
scan response "$(reply ok '')" PATH="$WORK/nobash:$PATH"; withheld scan-no-status-line-withheld "scanner-failure"
scan response "$(reply ok '')" HIMMEL_BOAT_TEST=0 HIMMEL_BOAT_SCAN_PRODUCER=false
check "scanner seams are ignored outside test mode" rc_is 0

env BOAT_SCAN_NEEDLES= node "$SCAN" witness >"$WORK/out" 2>"$WORK/err"; rc=$?
check "scan witness: all three hit and the control is clean" grep -qx 'witness openrouter=ok boat=ok canary=ok clean=ok' "$WORK/out"
check "scan witness: exit 0" rc_is 0
env HIMMEL_BOAT_SCAN_SCANNER="$WORK/broken.mjs" node "$SCAN" witness >"$WORK/out" 2>"$WORK/err"; rc=$?
check "scan witness: a broken scanner fails it with exit 3" rc_is 3

echo "== host key =="
if command -v ssh-keygen >/dev/null 2>&1; then
    ssh-keygen -q -t ed25519 -N '' -C job@boat -f "$WORK/hk"
    want="$(ssh-keygen -lf "$WORK/hk.pub" | cut -d' ' -f2)"
    scan hostkey "$(cat "$WORK/hk.pub")"
    check "host-key-fingerprint-only: exit 0" rc_is 0
    check "host-key-fingerprint-only: only the fingerprint" test "$(cat "$WORK/out")" = "$want"
else
    echo "  [SKIP] host-key fingerprint: no ssh-keygen here"
fi
scan hostkey "ssh-rsa AAAAB3NzaC1yc2E"; withheld "a non-ed25519 host key is refused" "malformed-host-key"
scan bogus x; check "an unknown mode is a usage error" rc_is 2

echo "== shard parser, on the real runner's output =="
# shellcheck source=lib/boat-guest.sh
. "$HERE/lib/boat-guest.sh" || exit 1
fx="$WORK/checkout"
mkdir -p "$fx/scripts/fx"
cp -R "$REPO_ROOT/scripts/ci" "$REPO_ROOT/scripts/lib" "$fx/scripts/"
find "$fx/scripts/ci" "$fx/scripts/lib" -type f -name 'test-*' -delete
for s in a b c d e f unrelated; do printf '#!/usr/bin/env bash\necho ok\nsleep 1\n' >"$fx/scripts/fx/test-$s.sh"; done
chmod +x "$fx"/scripts/fx/*.sh
git init -q "$fx" && git -C "$fx" add -A && git -C "$fx" -c user.name=t -c user.email=t@example.invalid commit -qm fixture
for s in a b c d e f; do echo "scripts/fx/test-$s.sh"; done >"$WORK/list"

wave() {
    local n="$1" k now
    shards='[]'
    for ((k = 1; k <= n; k++)); do
        (cd "$fx" && SUITE_LOCK=0 SUITE_LOCK_WAIT=120 HIMMEL_SUITE_SEMAPHORE_DIR="$WORK/sem" HIMMEL_SUITE_LEDGER="$WORK/ledger-$n-$k" bash scripts/ci/run-shell-tests.sh --only-list "$WORK/list" --shard "$k/$n" >"$WORK/shard-$k" 2>&1; echo "$?" >"$WORK/shard-$k.rc") &
    done
    wait
    now="$(date +%s)"
    for ((k = 1; k <= n; k++)); do
        shards="$(jq -c --rawfile o "$WORK/shard-$k" --argjson rc "$(cat "$WORK/shard-$k.rc")" --argjson t "$now" '. + [{start: $t, end: $t, exitCode: $rc, stdout: $o}]' <<<"$shards")"
    done
}
mutant_fails() {
    local label="$1" filter="$2"
    jq -c "$filter" <<<"$shards" >"$WORK/mutant"
    boat_wave_ok "$WORK/list" "$(cat "$WORK/mutant")"; rc=$?
    check "shard-parser: $label fails" rc_is 1
}
for n in 2 3 6; do
    wave "$n"
    boat_wave_ok "$WORK/list" "$shards"; rc=$?
    check "shard-parser: real output at width $n passes" rc_is 0
done
[ "$rc" = 0 ] || head -c 2000 "$WORK/shard-1"
mutant_fails "a missing shard" '.[1:]'
mutant_fails "a repeated shard" '. + [.[0]]'
mutant_fails "a failed shard" '.[0].exitCode = 1'
mutant_fails "an inner skip" '.[0].stdout |= sub("skipped=0"; "skipped=1")'
mutant_fails "a listed suite skipped" '.[0].stdout += "[SKIP] scripts/fx/test-a.sh — not in --only-list x\n"'
mutant_fails "another skip reason" '.[0].stdout += "[SKIP] scripts/fx/test-unrelated.sh — no tool\n"'
mutant_fails "a zero-sized shard" '.[0].stdout |= sub("OK: all [0-9]+"; "OK: all 0")'
mutant_fails "shards that never overlapped" '.[0] |= (.start -= 100 | .end -= 100)'

echo "== frozen suite list =="
list="$HERE/poc-suites.txt"
record="$HERE/poc-suites.qualified"
check "poc-suites-valid: the record is for this list" test "$(jq -r .list_sha256 "$record")" = "$(sha256sum "$list" | cut -d' ' -f1)"
check "poc-suites-valid: every listed suite passed at widths 2, 3 and 6" jq -e --rawfile l "$list" \
    '($l | split("\n") | map(select(. != "" and (startswith("#") | not))) | sort) as $want
     | (.widths | keys) == ["2", "3", "6"]
     and all(.widths[]; (.suites | keys) == $want and all(.suites[]; .pass == true and .seconds < 540))' "$record"
(cd "$REPO_ROOT" && bash scripts/ci/run-shell-tests.sh --list --only-list scripts/vm/boat/poc-suites.txt) >"$WORK/out" 2>"$WORK/err"; rc=$?
check "golden-preflight-real-list: discovery exits 0" rc_is 0
check "golden-preflight-real-list: the run set equals the list" test "$(sed -n 's/^\[RUN \] \([^ ]*\).*$/\1/p' "$WORK/out" | sort)" = "$(grep -vE '^(#|$)' "$list" | sort)"
check "golden-recipe parses" bash -n "$HERE/golden-recipe.sh"

echo "== a boat result certifies nothing =="
head40="$(printf '%040d' 7)"
mark="<!-- himmel:evidence-$head40 -->"
comment() { jq -cn --arg b "$1" '[{author_association: "OWNER", html_url: "https://example.invalid/c/1", body: $b}]' >"$WORK/comments.json"; }
matches() { bash "$REPO_ROOT/scripts/evidence/required.sh" match --comments "$WORK/comments.json" --head "$head40" >"$WORK/out" 2>"$WORK/err"; rc=$?; }
report="boat run r1 complete: OK: all 20 run suites passed skipped=0 on $head40"
comment "$report"
matches; check "boat-result-fails-evidence-match" rc_is 1
comment "$report"$'\n'"$mark"
matches; check "boat-result-fails-evidence-match: with the marker and no manifest" rc_is 1
comment "[manifest.json](https://example.invalid/m) sha256 \`$(printf '%064d' 1)\`"$'\n'"$mark"
matches; check "boat-result-fails-evidence-match: a same-head evidence control passes" rc_is 0

hx="$WORK/holds"
mkdir -p "$hx/bin" "$hx/root"
printf '#!/bin/sh\necho %s\n' "'{\"version\":\"2.0.0\"}'" >"$hx/bin/curl"
printf '#!/bin/sh\necho v2.0.0\n' >"$hx/bin/gh"
chmod +x "$hx/bin/curl" "$hx/bin/gh"
echo '{"name":"fx","dependencies":{"pkg":"^1.0.0"}}' >"$hx/root/package.json"
echo '{"lockfileVersion":3,"packages":{"":{},"node_modules/pkg":{"version":"1.0.0"}}}' >"$hx/root/package-lock.json"
: >"$hx/root/.pre-commit-config.yaml"
held() { echo '{"holds":[{"eco":"npm","key":"pkg","current":"'"$1"'","latest_reviewed":"2.0.0"}]}' >"$hx/holds.json"; PATH="$hx/bin:$PATH" python3 "$REPO_ROOT/scripts/upstreams/pin-scan.py" "$hx/root" "$hx/holds.json" >"$WORK/out" 2>&1; }
held 1.0.0; check "boat-result-holds-stay-held: before a report" grep -q 'pkg 1.0.0 .*: HELD' "$WORK/out"
printf '%s\n' "$report" "pkg 2.0.0 passed on boat" >"$hx/root/boat-report.txt"
held 1.0.0; check "boat-result-holds-stay-held: after a report" grep -q 'pkg 1.0.0 .*: HELD' "$WORK/out"
held 0.9.0; check "boat-result-holds-stay-held: a changed current reads BEHIND" grep -q 'pkg 1.0.0 .*: BEHIND' "$WORK/out"

echo "== evidence transcript checker =="
ev() { printf '%b' "$2" >"$WORK/$1"; }
ev base 'EVIDENCE-CLAIM fails: no-boat-run\n'
ev head 'EVIDENCE-SETUP ok\nEVIDENCE-CLAIM holds\n'
ev mutant 'EVIDENCE-SETUP ok\nEVIDENCE-OBSERVED create=1 fork=2\nEVIDENCE-CLAIM fails: claim-3\n'
ev broken 'EVIDENCE-CLAIM fails: setup-netns-rc-97\n'
checker() { bash "$HERE/fixtures/check-evidence-transcripts.sh" "$WORK/$1" "$WORK/$2" "$WORK/$3" 2>"$WORK/err"; rc=$?; }
checker base head mutant; check "evidence-transcripts: the three expected pass" rc_is 0
checker base broken mutant; check "evidence-isolation-fault-rejected: on the head" rc_is 1
checker base head broken; check "evidence-isolation-fault-rejected: on the mutant" rc_is 1
checker base head head; check "evidence-transcripts: a mutant that holds is rejected" rc_is 1

echo "== ledger identity across a reboot =="
bash "$HERE/fixtures/ledger-cases.sh" "$WORK/ledger" >"$WORK/out" 2>"$WORK/err"; rc=$?
grep -v '^ok ' "$WORK/out"
check "ledger-identity: every case holds" rc_is 0
check "ledger-identity: all 45 ran" test "$(grep -c '^ok ' "$WORK/out")" -eq 45

echo "== own limits and price, without namespaces =="
fixture_path="$PATH"
if [[ $OSTYPE == darwin* ]]; then
    mkdir -p "$WORK/bin" || exit 1
    cat >"$WORK/bin/date" <<'SH'
#!/bin/sh
if [ "$#" -eq 3 ] && [ "$1" = -d ] && [ "$3" = +%s ]; then
    exec /bin/date -u -j -f '%Y-%m-%dT%H:%M:%SZ' "$2" +%s
fi
exec /bin/date "$@"
SH
    chmod +x "$WORK/bin/date" || exit 1
    fixture_path="$WORK/bin:$PATH:$REPO_ROOT/scripts/lib/flock-fallback"
fi
ol="$WORK/own"
mkdir -p "$ol/state/runs" "$ol/gates"
: >"$ol/state/starts.jsonl"
echo '{"gate":"oc3","decision":"yes","account_id":"acct_1","plan":"paid20","plan_key":"plan_mid","date":"2026-12-19T09:00:00Z","recorded_by":"operator"}' >"$ol/gates/oc3.json"
own() {
    env PATH="$fixture_path" BOAT_STATE="$ol/state" BOAT_GATES_DIR="$ol/gates" BOAT_ACCOUNT=acct_1 BOAT_NOW=1797768000 \
        bash -c '. "$0/boat-gates.sh" && . "$0/boat-ledger.sh" && "$@"' "$HERE/lib" "$@" >"$WORK/out" 2>"$WORK/err"
    rc=$?
}
answered() { [ "$rc:$(cat "$WORK/out")" = "$1" ]; }
admit() { own boat_admission "$1" '{}' 1797768000 '{}' '{}' '{}'; }
echo '{"trial":{"share":1,"active":3,"usd_hour":0.1},"plan_mid":{"share":1,"active":7,"usd_hour":0.2}}' >"$ol/boat-limits.json"
own boat_price trial; check "own-limits: the price is the plan's own" answered "0:0.1"
own boat_price paid20; check "own-limits: the smaller paid plan's price is under the key of its yes" answered "0:0.2"
own boat_reservation 3600 0.5 0.1; check "own-limits: the reservation is priced by it" jq -e '.usd == 0.05' "$WORK/out"
own boat_minute_cap trial '{"share":1}' '{"starts":{"minute":{"limit":12}}}'; check "own-limits: a smaller plan's wave waits at the 80 percent that stops its start" answered "0:9"
own boat_minute_cap paid100 '{"share":1}' '{"starts":{"minute":{"limit":12}}}'; check "own-limits: an oc6 plan's wave waits at its own share" answered "0:12"
own boat_minute_cap paid100 '{"share":0.5}' '{"starts":{"minute":{"limit":12}}}'; check "own-limits: a smaller share lowers the minute cap" answered "0:6"
own boat_minute_cap paid100 '{"share":0.25,"minute_share":1}' '{"starts":{"minute":{"limit":12}}}'; check "own-limits: a larger minute share goes before the general one too" answered "0:12"
started_under() { own boat_admission paid20 "{\"canStart\":true,\"billingStatus\":\"active\",\"nextStartDollars\":0,\"sandboxPlanKey\":\"$1\"}" 1797768000 '{"hours":0.5,"usd":0.1}' '{}' '{}'; }
started_under plan_big; check "own-limits: a start under another plan than the money yes names is refused" answered "4:plan-mismatch"
started_under plan_mid; check "own-limits: the named plan passes that check" answered "4:missing-counter"
mkdir -p "$ol/boat-pool/demo"
echo '{"starts":[1797768000,1797768000]}' >"$ol/boat-pool/demo/pool.json"
own boat_admission paid20 '{"canStart":true,"billingStatus":"active","nextStartDollars":0,"sandboxPlanKey":"plan_mid",
    "activeSandboxes":0,"maxActiveSandboxes":7,"starts":{"minute":{"limit":2,"used":0}}}' \
    1797768000 '{"hours":0.5,"usd":0.1}' '{}' '{}'
check "a pool start and wake fill the local minute window" answered "4:local-window-minute"
own boat_minute_cap paid100 '{"share":1,"minute_share":0.25}' '{"starts":{"minute":{"limit":12}}}'; check "own-limits: the minute's own share goes before the general one" answered "0:3"
echo '{"trial":{"share":1,"active":3,"usd_hour":0.2}}' >"$ol/boat-limits.json"
booked() { own boat_admission trial '{}' 1797768000 "{\"hours\":0.5,\"usd\":$1}" '{}' '{}'; }
booked 0.05; check "own-limits: a price raised since the booking is refused" answered "4:price-changed"
booked 0.1; check "own-limits: the booked price passes that check" answered "4:account-cannot-start"
echo '{"trial":{"share":1,"active":3}}' >"$ol/boat-limits.json"
booked 0.1; check "own-limits: a price removed since the booking is refused" answered "4:price-changed"
own boat_price trial; check "own-limits: no price is refused, the file and the field named" answered "1:own-limits: $ol/boat-limits.json has no usd_hour for trial"
echo '{}' >"$ol/boat-limits.json"
admit trial; check "own-limits: a trial with no entry is refused" answered "4:own-limits: $ol/boat-limits.json has no entry for trial"
admit paid20; check "own-limits: a smaller paid plan with no entry is refused" answered "4:own-limits: $ol/boat-limits.json has no entry for plan_mid"
rm "$ol/boat-limits.json"
admit trial; check "own-limits: a trial with no settings file is refused" answered "4:own-limits: $ol/boat-limits.json has no entry for trial"

echo "== gate records =="
gr="$WORK/records"
mkdir -p "$gr/gates" "$gr/bin" "$gr/state"
echo '{}' >"$gr/state/config.json"
printf '#!/bin/sh\necho x >>"%s/jq.calls"\nexec "%s" "$@"\n' "$gr" "$(command -v jq)" >"$gr/bin/jq"
printf '#!/bin/sh\necho x >>"%s/date.calls"\nexec "%s" "$@"\n' "$gr" "$(command -v date)" >"$gr/bin/date"
chmod +x "$gr/bin/jq" "$gr/bin/date"
yes_record() {
    jq -cn --arg g "$2" --arg p "$3" --arg d "$4" '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: $d, recorded_by: "operator",
        price_dollars: 7, plan_key: "plan_big", asked_at: "2026-12-01T00:00:00Z", quote_ref: "note", extra_starts: "fail", auto_topup: "off", wallet_dollars: 0}' >"$gr/gates/$1.json"
}
clock_now=1797768000
gates() {
    : >"$gr/jq.calls"
    env PATH="$gr/bin:$fixture_path" BOAT_STATE="$gr/state" BOAT_GATES_DIR="$gr/gates" BOAT_ACCOUNT=acct_1 BOAT_NOW="$clock_now" \
        bash -c '. "$0/boat-gates.sh" && "$@"' "$HERE/lib" "$@" >"$WORK/out" 2>"$WORK/err"
    rc=$?
}
at_most() { local n; n="$(grep -c . "$gr/jq.calls")"; [ "$n" -gt 0 ] && [ "$n" -le "$1" ] || { echo "jq started $n times" >&2; return 1; }; }
both() { gates boat_gate_latest go-live '.plan == "paid100"'; }
for g in go-live oc4 oc5 oc6 oc1; do yes_record "$g" "$g" paid100 2026-12-18T09:00:00Z; done
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do yes_record "old-$n" oc4 trial "2026-12-01T00:$((n + 10)):00Z"; done
gates boat_start_gates_missing paid100
check "gate-records: all yeses stand, so no gate is missing" answered "1:"
check "gate-records: two starts answer for nineteen records, one for the closed sign and one for all gates" at_most 2
check "gate-records: no start for a date" test ! -e "$gr/date.calls"
yes_record newer go-live paid100 2026-12-18T10:00:00+02:00
both; check "gate-records: the latest record counts, with its own time zone" jq -e '.date == "2026-12-18T09:00:00Z" and .epoch == 1797584400' "$WORK/out"
yes_record newer go-live paid100 2026-12-18T10:00:00+01:00
both; check "gate-records: two records of one moment are refused" answered '0:{"refused":"equal-dates"}'
refused_record() { both; check "gate-records: $1 is refused" answered '0:{"refused":"malformed"}'; }
yes_record newer go-live paid100 2099-01-01T00:00:00Z; refused_record "a record from the future"
yes_record newer go-live paid100 2026-02-30T00:00:00Z; refused_record "a day that does not exist"
yes_record newer go-live paid100 2026-12-18T24:00:00Z; refused_record "an hour that does not exist"
yes_record newer go-live paid100 $'2026-12-18T10:00:00Z\n'; refused_record "a date with a second line"
yes_record newer go-live paid100 $'later\n2026-12-18T10:00:00Z'; refused_record "a date in the second line"
yes_record newer go-live paid100 2026-12-18T10:00:00Z
for clock_now in '[]' 1797768000.5 9223372036854775808 ''; do refused_record "the clock '$clock_now'"; done
clock_now=1797768000
yes_record newer go-live other 2026-12-18T10:00:00Z; refused_record "an unknown plan"
: >"$gr/gates/newer.json"; refused_record "an empty file"
echo '{"gate":"other"} {"gate":"other"}' >"$gr/gates/newer.json"; refused_record "a file with two records"
printf '{"gate":"other","note":"a\0b"}' >"$gr/gates/newer.json"; refused_record "a file with a zero byte"
echo '[]' >"$gr/gates/newer.json"; refused_record "a file that holds no record"
printf '{"gate":"other"' >"$gr/gates/newer.json"; printf '}' >"$gr/gates/newes.json"; refused_record "a record cut over two files"
rm "$gr/gates/newes.json"
echo '{"gate":"go-live","decision":"yes","account_id":"","plan":"paid100"}' >"$gr/gates/newer.json"; refused_record "a record without an account"
echo '{"gate":"go-live","decision":"yes","account_id":"acct_1","plan":"paid100","date":"2026-12-18T10:00:00Z","recorded_by":"chief"}' >"$gr/gates/newer.json"
refused_record "a chief's record without a quote"
echo '{"gate":"go-live","decision":"no","account_id":"acct_2","plan":"paid100","date":"2026-12-18T10:00:00Z","recorded_by":"operator"}' >"$gr/gates/newer.json"
both; check "gate-records: another account's record does not count" jq -e '.decision == "yes" and .account_id == "acct_1"' "$WORK/out"
yes_record newer reconcile trial 2026-12-18T10:00:00Z
jq -c '.scope = "all"' "$gr/gates/newer.json" >"$gr/scope" && mv "$gr/scope" "$gr/gates/newer.json"
gates boat_gate_latest reconcile '.scope.account == "acct_1"'
check "gate-records: a record the question cannot be put to is an error, not a missing record" answered "2:"

echo "== guard-proof preflight =="
gp="$WORK/gp"
mkdir -p "$gp/state" "$gp/evidence" "$gp/inputs"
guard_run() {
    env HIMMEL_BOAT_API="http://127.0.0.1:9/api/v1" HIMMEL_BOAT_STATE="$gp/state" HIMMEL_BOAT_EVIDENCE="$gp/evidence" HIMMEL_BOAT_INPUTS="$gp/inputs" \
        bash "$HERE/boat-run.sh" run "$@" --waves 2 --billed --log "$gp/run.log" >"$WORK/out" 2>"$WORK/err"
    rc=$?
}
guard_run --plan trial --guard-proof
check "trial-guard-proof-refused: exit 2" rc_is 2
check "trial-guard-proof-refused: names the paid20 requirement" said "--guard-proof requires --plan paid20"
check "trial-guard-proof-refused: refused before the config was read" bash -c '! grep -qF "run config" "$0"' "$WORK/err"
check "trial-guard-proof-refused: no run log, no state" test ! -e "$gp/run.log" -a -z "$(ls -A "$gp/state")"
guard_run --plan paid20 --guard-proof
check "paid20-guard-proof-passes-the-preflight: it reaches the config check" said "run config missing or malformed"

echo "== the closed file, single run =="
cr="$WORK/closed-run"
mkdir -p "$cr/state/runs" "$cr/evidence/gates"
jq -cn --arg f "$cr/closed" --arg h "$(printf '%040d' 0)" '{account_id: "acct_1", plan: "trial", ticket: "t", run_commit: $h,
    poc_suites_sha256: "x", model_case_sha256: "x", run_budget_usd: 1, month_budget_usd: 1, closed_file: $f}' >"$cr/state/config.json"
for g in go-live:both oc1:trial oc4:both oc5:both; do
    jq -cn --arg g "${g%:*}" --arg p "${g#*:}" '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: "2026-12-19T09:00:00Z",
        recorded_by: "operator", key_sha256: ("0" * 64), key_id: "key_1", trial_end: "2099-01-01T00:00:00Z"}' >"$cr/evidence/gates/${g%:*}.json"
done
echo '{"opt_in":"flag","plan":"trial"}' >"$cr/state/runs/r1.json"
closed_run() {
    env PATH="$fixture_path" HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_API="http://127.0.0.1:9/api/v1" HIMMEL_BOAT_STATE="$cr/state" HIMMEL_BOAT_EVIDENCE="$cr/evidence" HIMMEL_BOAT_INPUTS="$cr" \
        bash "$HERE/boat-run.sh" "$@" </dev/null >"$WORK/out" 2>"$WORK/err"
    rc=$?
}
: >"$cr/closed"
closed_run enroll
check "closed: a single-run start is refused: exit 2" rc_is 2
check "closed: a single-run start is refused: named" said "gate closed is not yes"
closed_run gate-check --run r1 --action model
check "closed: work on a running single run is refused" said "gate closed is not yes"
rm "$cr/closed"
closed_run gate-check --run r1 --action model
check "no closed file: the single run goes on" rc_is 0
}

if [ "${0##*/}" = test-boat-run.sh ] && [ -z "${BOAT_RUN_SKIP_PROBE:-}" ]; then
    main_checks
    mkdir -p "$WORK/noshare" && printf '#!/bin/sh\nexit 1\n' >"$WORK/noshare/unshare" && chmod +x "$WORK/noshare/unshare" || exit 1
    GITHUB_ACTIONS=false BOAT_RUN_SKIP_PROBE=1 PATH="$WORK/noshare:$PATH" bash "${BASH_SOURCE[0]}" >"$WORK/probe.out" 2>&1; rc=$?
    check "skip-without-namespaces: the run without them passes" rc_is 0
    check "skip-without-namespaces: the line is one the runner counts" grep -qE '^[[:space:]]*SKIP([[:space:]:]|$)' "$WORK/probe.out"
    check "skip-without-namespaces: what is missing and which cases did not run are named" grep -qE '^SKIP all — missing: unprivileged user/network/mount namespace.*not run:.* paid100-b7-wallet' "$WORK/probe.out"
    if [ "$(uname -s)" = Linux ]; then
        GITHUB_ACTIONS=true BOAT_RUN_SKIP_PROBE=1 PATH="$WORK/noshare:$PATH" bash "${BASH_SOURCE[0]}" >"$WORK/probe.out" 2>&1; rc=$?
        check "GitHub Linux: missing namespaces fail the suite" rc_is 1
        check "GitHub Linux: the missing prerequisite is named" grep -q 'FAIL.*missing: unprivileged user/network/mount namespace' "$WORK/probe.out"
    fi
fi

names="$(sed -n 's/^\([a-z][a-z0-9 |-]*\))$/\1/p' "$HERE/fixtures/driver-cases.sh" | tr -d ' ' | tr '|' '\n')"
missing=()
unshare -rnm true >/dev/null 2>&1 || missing+=("unprivileged user/network/mount namespace")
PATH="$PATH:/usr/sbin" command -v sshd >/dev/null || missing+=(sshd)
for tool in python3 ssh-keygen ssh ip mount timeout flock; do command -v "$tool" >/dev/null || missing+=("$tool"); done
if [ "${#missing[@]}" -gt 0 ]; then
    why="$(printf '%s, ' "${missing[@]}")"
    if [ "${GITHUB_ACTIONS:-}" = true ] && [ "$(uname -s)" = Linux ]; then
        echo "FAIL fixture self-checks and driver cases: missing: ${why%, }"
        exit 1
    fi
    [ "$CASES" -gt 0 ] || { echo "SKIP all — missing: ${why%, }; not run: ${names//$'\n'/ }"; exit 0; }
    echo "  SKIP: fixture self-checks and driver cases: missing: ${why%, }; not run: ${names//$'\n'/ }"
    echo "$((CASES - FAILED))/$CASES passed"
    [ "$FAILED" -eq 0 ]
    exit
fi

cases_for() {
    local part=${1##*/}
    case "$part" in
        test-boat-run.sh) part=1 ;;
        test-boat-run-?.sh) part=${part%.sh}; part=${part##*-} ;;
        *) return 1 ;;
    esac
    awk -v part="$part" '1 + (NR - 1) % 6 == part' <<<"$names"
}
if [ "${0##*/}" = test-boat-run.sh ]; then
    assigned="$(for suite in "$HERE"/test-boat-run*.sh; do cases_for "$suite"; done | sort)"
    check "driver cases: each name belongs to exactly one test file" test "$assigned" = "$(sort -u <<<"$names")"

    echo "== fixture self-checks =="
    selfcase="$WORK/selfcheck"
    timeout 90 bash "$HERE/fixtures/netns.sh" "$selfcase" bash "$HERE/fixtures/selfcheck.sh" "$selfcase" >"$WORK/out" 2>"$WORK/err"; rc=$?
    cat "$WORK/out"
    check "fixture self-checks: exit 0 under unshare -rnm" rc_is 0
    check "fixture self-checks: all eleven ran" test "$(grep -c '^ok ' "$WORK/out")" -eq 11

    if [ -z "${BOAT_RUN_SKIP_PROBE:-}" ]; then
        mkdir -p "$WORK/probe-bin" "$WORK/probe-state"
        printf '#!/usr/bin/env bash\necho 2\n' >"$WORK/probe-bin/nproc"
        chmod +x "$WORK/probe-bin/nproc"
        cat >"$WORK/probe-bin/timeout" <<'SH'
#!/usr/bin/env bash
limit="$1"
last=""
for last; do :; done
if [ -n "${PROBE_FAIL_RC:-}" ]; then exit "$PROBE_FAIL_RC"; fi
sync=no
if [ "$PPID" = "${PROBE_SUITE_PID:-}" ]; then
    kids="$(cat "/proc/$PROBE_SUITE_PID/task/$PROBE_SUITE_PID/children" 2>/dev/null || true)"
    kids="${kids% }"
    [ "$kids" = "$$" ] && sync=yes
fi
printf '%s:%s:%s\n' "$last" "$limit" "$sync" >>"$PROBE_DIR/events"
echo "ok $last: stub"
SH
        chmod +x "$WORK/probe-bin/timeout"
        probe_solo() {
            local label="$1" suite="$2" cases="$3" want="$4" pdir got
            pdir="$WORK/probe-state/$label"
            mkdir -p "$pdir"
            BOAT_RUN_SKIP_PROBE=1 BOAT_CASES="$cases" PROBE_DIR="$pdir" PATH="$WORK/probe-bin:$PATH" \
                bash -c 'export PROBE_SUITE_PID="$$"; exec bash "$1"' _ "$HERE/$suite" >"$pdir/out" 2>&1; rc=$?
            got="$(tr '\n' ' ' <"$pdir/events" 2>/dev/null || true)"
            check "driver-isolation: $label runs solo before parallel siblings ($want)" test "$rc" -eq 0 -a "$got" = "$want "
        }
        probe_solo "paid-waves-after-sibling" test-boat-run-5.sh "model-receipt-acceptance run-paid-waves-and-guard" "run-paid-waves-and-guard:300:yes model-receipt-acceptance:180:no"
        probe_solo "paid-waves-before-sibling" test-boat-run-5.sh "run-paid-waves-and-guard model-receipt-acceptance" "run-paid-waves-and-guard:300:yes model-receipt-acceptance:180:no"
        probe_solo "integration-paid20-solo" test-boat-run-4.sh "model-address-parsing integration-paid20" "integration-paid20:300:yes model-address-parsing:180:no"
        BOAT_RUN_SKIP_PROBE=1 BOAT_CASES="model-receipt-acceptance" PROBE_FAIL_RC=124 \
            PATH="$WORK/probe-bin:$PATH" bash "$HERE/test-boat-run-5.sh" >"$WORK/probe-rc.out" 2>&1; rc=$?
        check "driver-failure-rc: timed-out case exits 1 and reports exit 124" bash -c '[ "$1" -eq 1 ] && grep -qF "FAIL model-receipt-acceptance: exit 124 (0 assertions," "$2"' _ "$rc" "$WORK/probe-rc.out"
    fi
fi

echo "== driver cases =="
names="$(cases_for "$0")"
JOBS="$(nproc)"
[ "$JOBS" -le 2 ] || JOBS=2
check "driver cases: the list is not empty" test -n "$names"
run_case() {
    local name="$1" limit="${2:-180}" dir start="$SECONDS"
    dir="$WORK/c-$name"
    timeout "$limit" bash "$HERE/fixtures/netns.sh" "$dir" bash "$HERE/fixtures/driver-cases.sh" "$dir" "$name" >"$WORK/$name.out" 2>"$WORK/$name.err"  # gnu-ok: netns cases run on Linux only
    echo "$?" >"$WORK/$name.rc"
    echo $((SECONDS - start)) >"$WORK/$name.secs"
}
selected="${BOAT_CASES:-$(printf '%s\n' "$names" | grep paid; printf '%s\n' "$names" | grep -v paid)}"
for name in $selected; do
    case "$name" in
        run-paid-waves-and-guard|integration-paid20) run_case "$name" 300 ;;
    esac
done
for name in $selected; do
    case "$name" in
        run-paid-waves-and-guard|integration-paid20) continue ;;
    esac
    while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n; done
    run_case "$name" &
done
wait
ran=0
for name in ${BOAT_CASES:-$names}; do
    ran=$((ran + 1))
    rc="$(cat "$WORK/$name.rc" 2>/dev/null || echo 99)"
    grep -v '^ok ' "$WORK/$name.out"
    [ "$rc" -eq 0 ] || tail -n 5 "$WORK/$name.err"
    passed="$(grep -c '^ok ' "$WORK/$name.out")"
    check "$name: exit $rc ($passed assertions, $(cat "$WORK/$name.secs" 2>/dev/null)s)" test "$rc" -eq 0 -a "$passed" -gt 0
done
echo "driver cases run: $ran"

echo "$((CASES - FAILED))/$CASES passed"
[ "$FAILED" -eq 0 ]
