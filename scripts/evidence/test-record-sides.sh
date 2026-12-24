#!/usr/bin/env bash
# Promise: record-sides.sh runs the before, after and mutant verify sides concurrently up to EVIDENCE_PARALLEL_SIDES and reports the same exit, output order and receipt verdict as a serial run, propagating any side failure and leaving no child behind.
# Layer: shell behaviour suite over a stub record.sh; no sandbox, no network, no fixed wait (the overlap row waits on peer files, bounded).
# Nearest test: test-record.sh drives the real record.sh one side at a time (Linux only), never a multi-side run, so it cannot hold this promise.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$DIR/record-sides.sh"
FAILED=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
assert_eq() { if [ "$3" = "$2" ]; then ok "$1"; else bad "$1 -- expected '$2', got '$3'"; fi; }
assert_has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- missing '$3' in: $2" ;; esac; }

TMP=$(mktemp -d -t record-sides-test.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT
export TMP

cat > "$TMP/record.sh" <<'STUB'
#!/usr/bin/env bash
side="" out="" expect="" mutate=""
while [ $# -gt 0 ]; do
    case "$1" in
        --side) side="$2"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        --expect) expect="$2"; shift 2 ;;
        --mutate) mutate="$2"; shift 2 ;;
        *) shift ;;
    esac
done
mkdir -p "$out"
[ -z "$mutate" ] || printf '%s' "$mutate" > "$TMP/mutate.got"
if [ -n "${STUB_PEERS:-}" ]; then
    : > "$TMP/started.$side"
    seen=no
    for _ in $(seq 1 60); do
        if [ -e "$TMP/started.before" ] && [ -e "$TMP/started.after" ] && [ -e "$TMP/started.mutant" ]; then seen=yes; break; fi
        sleep 0.1
    done
    echo "peers=$seen"
fi
if [ -n "${STUB_HOLD:-}" ] && [ "$side" = mutant ]; then echo $$ > "$TMP/hold.pid"; sleep 30; fi
[ "${STUB_NORECEIPT:-}" = "$side" ] || echo "{\"side\":\"$side\"}" > "$out/side.json"
if [ "${STUB_FAIL:-}" = "$side" ]; then
    echo "EVIDENCE-REFUSED claim-mismatch side=$side exit=1" >&2
    exit 1
fi
echo "EVIDENCE-RECORDED side=$side claim=$expect"
STUB

SPECS=("before,fails,aaaa" "after,holds,bbbb" "mutant,fails,bbbb,cccc,scripts/x.sh:3")
run_sides() {
    local jobs="$1"; shift
    rm -rf "$TMP/out"
    OUT=$(bash "$SCRIPT" --record "$TMP/record.sh" --out-root "$TMP/out" --ticket TEST-1 --driver-ref 0000000000000000000000000000000000000000 --jobs "$jobs" "${SPECS[@]}" 2>"$TMP/err")
    RC=$?
    ERR=$(cat "$TMP/err")
}

run_sides 1
SER_OUT="$OUT" SER_RC="$RC"
assert_eq "serial: exit 0" 0 "$RC"
assert_has "serial: before reported" "$OUT" "record-sides: side=before rc=0"
run_sides 3
assert_eq "parallel: same stdout as serial" "$SER_OUT" "$OUT"
assert_eq "parallel: same exit as serial" "$SER_RC" "$RC"

rm -f "$TMP"/started.*
STUB_PEERS=1 run_sides 3
assert_has "parallel: sides overlapped" "$OUT" "peers=yes"
rm -f "$TMP"/started.*
STUB_PEERS=1 EVIDENCE_PARALLEL_SIDES=3 env -u CI bash "$SCRIPT" --record "$TMP/record.sh" --out-root "$TMP/out2" --ticket TEST-1 --driver-ref 0000000000000000000000000000000000000000 "${SPECS[@]}" > "$TMP/env.out" 2>/dev/null
assert_has "EVIDENCE_PARALLEL_SIDES drives the width" "$(cat "$TMP/env.out")" "peers=yes"

for j in 0 00; do
    rm -rf "$TMP/outz"
    bash "$SCRIPT" --record "$TMP/record.sh" --out-root "$TMP/outz" --ticket TEST-1 --driver-ref 0000000000000000000000000000000000000000 --jobs "$j" "${SPECS[@]}" >/dev/null 2>&1
    assert_eq "jobs $j: rejected exit 2" 2 "$?"
done
rm -rf "$TMP/outz"
bash "$SCRIPT" --record "$TMP/record.sh" --out-root "$TMP/outz" --ticket TEST-1 --driver-ref 0000000000000000000000000000000000000000 --jobs 08 "${SPECS[@]}" > "$TMP/j08.out" 2>/dev/null
assert_eq "jobs 08: accepted as decimal 8, exit 0" 0 "$?"
assert_has "jobs 08: sides recorded" "$(cat "$TMP/j08.out")" "record-sides: side=before rc=0"

STUB_FAIL=after run_sides 1
SER_OUT="$OUT" SER_RC="$RC"
assert_eq "serial failure: exit 1" 1 "$RC"
STUB_FAIL=after run_sides 3
assert_eq "parallel failure: same exit" "$SER_RC" "$RC"
assert_eq "parallel failure: same stdout" "$SER_OUT" "$OUT"
assert_has "parallel failure: the refusal is relayed" "$ERR" "claim-mismatch side=after"
assert_has "parallel failure: the other sides still recorded" "$OUT" "side=mutant rc=0"

STUB_NORECEIPT=before run_sides 3
assert_eq "missing receipt: exit 2" 2 "$RC"
assert_has "missing receipt: named" "$ERR" "receipt-missing side=before"

rm -f "$TMP/hold.pid"
(STUB_HOLD=1 exec bash "$SCRIPT" --record "$TMP/record.sh" --out-root "$TMP/out3" --ticket TEST-1 --driver-ref 0000000000000000000000000000000000000000 --jobs 3 "${SPECS[@]}" >/dev/null 2>&1) &
helper=$!
for _ in $(seq 1 100); do [ -s "$TMP/hold.pid" ] && break; sleep 0.1; done
kill -TERM "$helper" 2>/dev/null
wait "$helper" 2>/dev/null
held=$(cat "$TMP/hold.pid" 2>/dev/null)
if [ -n "$held" ] && ! kill -0 "$held" 2>/dev/null; then ok "interrupt: no orphan side"; else bad "interrupt: side $held survived"; kill "$held" 2>/dev/null; fi

rm -rf "$TMP/out4"
bash "$SCRIPT" --record "$TMP/record.sh" --out-root "$TMP/out4" --ticket TEST-1 --driver-ref 0000000000000000000000000000000000000000 "before,fails,aaaa" "before,holds,bbbb" >/dev/null 2>"$TMP/dup.err"
assert_eq "duplicate side: exit 2" 2 "$?"
assert_has "duplicate side: named" "$(cat "$TMP/dup.err")" "duplicate side 'before'"
if [ ! -e "$TMP/out4/before" ]; then ok "duplicate side: nothing ran"; else bad "duplicate side: a side ran"; fi

mutant_spec() {
    rm -rf "$TMP/outm" "$TMP/mutate.got"
    bash "$SCRIPT" --record "$TMP/record.sh" --out-root "$TMP/outm" --ticket TEST-1 --driver-ref 0000000000000000000000000000000000000000 --jobs 1 "$1" >/dev/null 2>&1
    cat "$TMP/mutate.got" 2>/dev/null
}
assert_eq "mutant spec with a comma and colon text" 'scripts/x.sh::if a, b: c' "$(mutant_spec 'mutant,fails,bbbb,cccc,scripts/x.sh::if a, b: c')"
assert_eq "mutant spec with a trailing comma" 'scripts/x.sh::"foo",' "$(mutant_spec 'mutant,fails,bbbb,cccc,scripts/x.sh::"foo",')"
assert_eq "mutant spec with an offset" 'scripts/x.sh::a, b::+3' "$(mutant_spec 'mutant,fails,bbbb,cccc,scripts/x.sh::a, b::+3')"
assert_eq "mutant spec in the line form" 'scripts/x.sh:3' "$(mutant_spec 'mutant,fails,bbbb,cccc,scripts/x.sh:3')"

bash "$SCRIPT" --record "$TMP/record.sh" >/dev/null 2>&1
assert_eq "usage: missing arguments exit 2" 2 "$?"

exit $((FAILED > 0 ? 1 : 0))
