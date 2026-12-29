#!/usr/bin/env bash
# scripts/evidence/test-parity.sh -- regression suite for scripts/evidence/parity.sh, the local-vs-GCP Check 25 diff.
# Pins: identical projections pass, a drifted deterministic field fails, recorded_at and duration_ms are ignored,
# and both negative controls must refuse with the same reason on both hosts.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$ROOT/scripts/evidence/parity.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

T="$(mktemp -d -t parity-test.XXXXXX)" || exit 1
trap 'rm -rf "$T"' EXIT

mkdir_side() {
    local d="$1" side="$2" exit_code="$3" claim="$4" at="$5" ms="$6"
    mkdir -p "$d/$side" "$d/negative"
    jq -n --arg side "$side" --argjson exit "$exit_code" --arg claim "$claim" --arg at "$at" --argjson ms "$ms" '{
        schema: 1, mode: "verify", side: $side, recorded_at: $at, ref: "abc", driver_path: "d.sh", driver_blob: "blob1",
        exit: $exit, claim: $claim, duration_ms: $ms, sandbox: "bwrap", toolchain: "main@pin1",
        text_hashes: {final: "h1", transcript: "h2"}, opened_sha256: "op1", tools: ["jq", "git"]}' > "$d/$side/side.json"
}
fixture() {
    local d="$1" at="${2:-2026-01-01T00:00:00Z}" ms="${3:-100}"
    rm -rf "$d"
    mkdir_side "$d" before 1 fails "$at" "$ms"
    mkdir_side "$d" after 0 holds "$at" "$ms"
    mkdir_side "$d" mutant 1 fails "$at" "$ms"
    printf 'EVIDENCE-REFUSED claim-mismatch side=before exit=1\n' > "$d/negative/before-holds.txt"
    printf 'EVIDENCE-REFUSED mutate-invalid\n' > "$d/negative/mutate-blank.txt"
}
parity() { bash "$SUT" --local-dir "$T/local" --remote-dir "$T/remote" > "$T/out" 2>&1; echo $?; }
tweak() { local f="$1" expr="$2"; jq "$expr" "$f" > "$f.new" && mv "$f.new" "$f"; }

fixture "$T/local"; fixture "$T/remote"
rc="$(parity)"; if [ "$rc" -eq 0 ]; then ok "identical projections pass"; else bad "identical: rc=$rc"; cat "$T/out" >&2; fi
if grep -q 'ok - before matches' "$T/out" && grep -q 'ok - after matches' "$T/out" && grep -q 'ok - mutant matches' "$T/out"; then ok "all three sides are compared"; else bad "a side was not compared"; fi

fixture "$T/remote" 2027-06-06T06:06:06Z 99999
rc="$(parity)"; if [ "$rc" -eq 0 ]; then ok "recorded_at and duration_ms are ignored"; else bad "timestamps/duration failed the diff: rc=$rc"; cat "$T/out" >&2; fi

for case_ in 'exit|.exit = 7' 'claim|.claim = "fails"' 'text_hashes|.text_hashes.final = "other"' 'sandbox|.sandbox = "none"' \
             'driver_blob|.driver_blob = "blob2"' 'toolchain|.toolchain = "main@pin2"' 'opened_sha256|.opened_sha256 = "op2"' 'tools|.tools = ["jq"]'; do
    name="${case_%%|*}" expr="${case_#*|}"
    fixture "$T/remote"; tweak "$T/remote/after/side.json" "$expr"
    rc="$(parity)"
    if [ "$rc" -eq 1 ] && grep -q 'FAIL - after differs' "$T/out"; then ok "a drifted $name fails the diff"; else bad "drifted $name: rc=$rc"; fi
done

fixture "$T/remote"; tweak "$T/remote/mutant/side.json" '.exit = 0'
rc="$(parity)"; if [ "$rc" -eq 1 ] && grep -q 'FAIL - mutant differs' "$T/out"; then ok "a drifted mutant side fails"; else bad "mutant drift: rc=$rc"; fi

fixture "$T/remote"; rm "$T/remote/before/side.json"
rc="$(parity)"; if [ "$rc" -eq 1 ] && grep -q 'missing .*remote/before/side.json' "$T/out"; then ok "a missing side.json fails"; else bad "missing side: rc=$rc"; fi

fixture "$T/remote"; printf '{not json' > "$T/remote/after/side.json"
rc="$(parity)"; if [ "$rc" -eq 1 ]; then ok "an unreadable side.json fails"; else bad "unreadable side: rc=$rc"; fi

fixture "$T/remote"; printf 'EVIDENCE-REFUSED no-sandbox-available\n' > "$T/remote/negative/before-holds.txt"
rc="$(parity)"; if [ "$rc" -eq 1 ] && grep -q 'negative control before-holds' "$T/out"; then ok "a remote negative control that refuses for another reason fails"; else bad "negative control mismatch: rc=$rc"; fi

fixture "$T/remote"; printf 'EVIDENCE-REFUSED claim-mismatch side=before\n' > "$T/local/negative/mutate-blank.txt"
rc="$(parity)"; if [ "$rc" -eq 1 ] && grep -q 'negative control mutate-blank' "$T/out"; then ok "a local blank-line mutant that is not mutate-invalid fails"; else bad "mutate control: rc=$rc"; fi

fixture "$T/local"; fixture "$T/remote"; rm "$T/remote/negative/mutate-blank.txt"
rc="$(parity)"; if [ "$rc" -eq 1 ]; then ok "a missing negative-control record fails"; else bad "missing control: rc=$rc"; fi

fixture "$T/local"; fixture "$T/remote"
rc="$(bash "$SUT" --local-dir "$T/local" > /dev/null 2>&1; echo $?)"; if [ "$rc" -eq 2 ]; then ok "a missing --remote-dir is a usage error"; else bad "usage: rc=$rc"; fi
rc="$(bash "$SUT" --bogus > /dev/null 2>&1; echo $?)"; if [ "$rc" -eq 2 ]; then ok "an unknown flag is a usage error"; else bad "unknown flag: rc=$rc"; fi

R="$T/repo"
mkdir -p "$R/scripts/evidence" "$R/scripts/evidence/drivers/himmel" || exit 1
printf 'line one\n\nline three\n' > "$R/target.sh"
cat > "$R/scripts/evidence/record.sh" <<'STUB'
#!/usr/bin/env bash
side="" expect="" out="" mutate=""
while [ $# -gt 0 ]; do
    case "$1" in
        --side) side="$2"; shift 2 ;;
        --expect) expect="$2"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        --mutate) mutate="$2"; shift 2 ;;
        *) shift ;;
    esac
done
echo "record $side $expect ${mutate:-}" >> "$STUB_LOG"
if [ -n "$mutate" ]; then
    blank="$(awk -v n="${mutate##*:}" 'NR == n { print ($0 == "") }' "${mutate%:*}")"
    if [ "$blank" = 1 ]; then echo "EVIDENCE-REFUSED mutate-invalid" >&2; exit 2; fi
fi
if [ "$side" = before ] && [ "$expect" = holds ]; then echo "EVIDENCE-REFUSED claim-mismatch side=before exit=1" >&2; exit 1; fi
mkdir -p "$out"
printf '{"exit":0,"claim":"%s","text_hashes":{},"driver_blob":"b","toolchain":"t","sandbox":"bwrap","opened_sha256":"o","tools":[],"recorded_at":"%s","duration_ms":%s}\n' "$side" "$(date +%s)" "$RANDOM" > "$out/side.json"
STUB
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" -c user.email=t@t -c user.name=t commit -qm init || exit 1
export STUB_LOG="$T/record.log"; : > "$STUB_LOG"
mkdir -p "$T/l2" "$T/r2"
( cd "$R" && bash "$SUT" --run-local --ticket demo --base HEAD --head HEAD --mutate target.sh:3 --local-dir "$T/l2" --remote-dir "$T/r2" > "$T/out2" 2>&1 )
for side in before after mutant; do
    if [ -s "$T/l2/$side/side.json" ]; then ok "--run-local recorded the $side side"; else bad "--run-local did not record $side"; fi
done
if grep -q 'claim-mismatch' "$T/l2/negative/before-holds.txt" && grep -q 'mutate-invalid' "$T/l2/negative/mutate-blank.txt"; then ok "--run-local captured both negative controls (blank line found automatically)"; else bad "--run-local negative controls missing"; fi
if grep -q 'target.sh:2' "$STUB_LOG"; then ok "the blank-line mutant targets the first blank line of the mutate path"; else bad "blank line not derived: $(cat "$STUB_LOG")"; fi
: > "$STUB_LOG"; mkdir -p "$T/l3" "$T/r3"
( cd "$R" && bash "$SUT" --run-local --ticket demo --base HEAD --head HEAD --mutate 'target.sh::line three' --local-dir "$T/l3" --remote-dir "$T/r3" > "$T/out3" 2>&1 )
if [ -s "$T/l3/mutant/side.json" ] && grep -q 'record mutant fails target.sh::line three' "$STUB_LOG" && grep -q 'record mutant fails target.sh:2$' "$STUB_LOG"; then ok "text form path: the mutant gets the text value and the control gets path:blank"; else bad "text form path: $(cat "$STUB_LOG" "$T/out3")"; fi
rc="$( cd "$R" && bash "$SUT" --run-local --ticket demo --local-dir "$T/l2" --remote-dir "$T/r2" > /dev/null 2>&1; echo $? )"
if [ "$rc" -eq 2 ]; then ok "--run-local without --base/--head/--mutate is a usage error"; else bad "run-local usage: rc=$rc"; fi

R4="$T/repo4"
mkdir -p "$R4/scripts/evidence/drivers/test" || exit 1
printf 'line one\n\nline three\n' > "$R4/target.sh"
printf '# verify: refactor\n' > "$R4/scripts/evidence/drivers/test/2.sh"
cat > "$R4/scripts/evidence/record.sh" <<'STUB'
#!/usr/bin/env bash
[ "$1" != --print-header ] || exec bash "$REAL_RECORD" "$@"
side="" expect="" out="" mutate=""
while [ $# -gt 0 ]; do
    case "$1" in
        --side) side="$2"; shift 2 ;;
        --expect) expect="$2"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        --mutate) mutate="$2"; shift 2 ;;
        *) shift ;;
    esac
done
if [ -n "$mutate" ] && [ "${mutate##*:}" = 2 ]; then echo "EVIDENCE-REFUSED mutate-invalid" >&2; exit 2; fi
if [ "$side" = before ] && [ "$expect" = fails ]; then echo "EVIDENCE-REFUSED claim-mismatch side=before exit=0" >&2; exit 1; fi
mkdir -p "$out"
printf '{"exit":0,"claim":"%s","text_hashes":{},"driver_blob":"b","toolchain":"t","sandbox":"bwrap","opened_sha256":"o","tools":[]}\n' "$side" > "$out/side.json"
STUB
git -C "$R4" init -q && git -C "$R4" add -A && git -C "$R4" -c user.email=t@t -c user.name=t commit -qm init || exit 1
export REAL_RECORD="$ROOT/scripts/evidence/record.sh"
mkdir -p "$T/l4" && echo keep > "$T/l4/driver.sh"
( cd "$R4" && bash "$SUT" --run-local --ticket TEST-2 --base HEAD --head HEAD --mutate target.sh:3 --local-dir "$T/l4" --remote-dir "$T/l4" > "$T/out4" 2>&1 ); rc=$?
if [ "$rc" -eq 0 ] && grep -q claim-mismatch "$T/l4/negative/before-holds.txt"; then ok "P2 --run-local on a refactor driver agrees: Before holds and the negative control refuses fails"; else bad "P2 (rc=$rc): $(cat "$T/out4")"; fi
if [ "$(cat "$T/l4/driver.sh" 2>/dev/null)" = keep ]; then ok "P3 --run-local leaves a driver.sh already in --local-dir alone"; else bad "P3 --run-local overwrote or removed the driver.sh in --local-dir"; fi

if [ "$fails" -eq 0 ]; then echo "PASS: $0"; exit 0; fi
echo "FAILED: $fails case(s)" >&2
exit 1
