#!/usr/bin/env bash
# Suite for scripts/handover/chief-kit/billed-bypass-req.sh.
#
# Every case runs on a temp bucket: the real bypass queue is never touched, no billed call is made and
# the daemon is never started. Brief-lint is the real one (through a wrapper that adds --skip-bucket,
# because a fixture ticket has no Jira mirror); the family admission is a stub that answers like
# fleet_runtime.py admit.
#
# Usage: bash scripts/handover/chief-kit/test-billed-bypass-req.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HELPER="$HERE/billed-bypass-req.sh"
FAILED=0
TMP="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/billed-bypass-req.XXXXXX")" || { echo "FAIL mktemp"; exit 1; }
TMP="$(cd "$TMP" && pwd -P)" || { echo "FAIL mktemp"; exit 1; }
trap 'rm -rf "$TMP"' EXIT

check() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1"; echo "  want: $2"; echo "  got:  $3"; FAILED=1; fi; }
has() { case "$3" in *"$2"*) echo "PASS $1" ;; *) echo "FAIL $1"; echo "  want substring: $2"; echo "  got: $3"; FAILED=1 ;; esac; }

B="$TMP/bucket"
mkdir -p "$B/bypass-queue"
cat > "$TMP/lint.sh" <<STUB
#!/usr/bin/env bash
exec bash "$HERE/brief-lint.sh" --skip-bucket "\$@"
STUB
cat > "$TMP/admit-free.sh" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat > "$TMP/admit-owned.sh" <<'STUB'
#!/usr/bin/env bash
echo "fleet-runtime: fleet-paused: family already owns worker or ticket" >&2
exit 10
STUB
chmod 0755 "$TMP/lint.sh" "$TMP/admit-free.sh" "$TMP/admit-owned.sh"

GOOD="$B/TEST-7-N7-eval-sweep.md"
cat > "$GOOD" <<'EOF'
---
description: "fixture resume brief"
---

# fixture resume brief

> **Prior art:** none found (fixture query)
EOF
BAD="$B/TEST-8-N8-no-prior-art.md"
printf '# a brief with no prior art line\n' > "$BAD"

unset SUPPORTED_MODELS_FILE
MODELS="$HERE/../../lib/supported-models.sh"
current() { bash "$MODELS" list --current --family "$@" | sed -n 1p; }
OPUS=$(current opus --lane none)
SONNET=$(current sonnet --lane none)
FABLE=$(current fable)
GPT=$(current gpt)
RETIRED=$(bash "$MODELS" list --family sonnet | grep -vxF -f <(bash "$MODELS" list --current --family sonnet) | sed -n 1p)
for id in "$OPUS" "$SONNET" "$FABLE" "$GPT" "$RETIRED"; do
    [ -n "$id" ] || { echo "FAIL the registry gives no model for a fixture"; exit 1; }
done

LINE='HIMMEL_BILLED_OK=1 bash scripts/eval/review-panel/run.sh --sweep SECRETWORD'
run() {
    OUT=$(BILLED_BYPASS_BRIEF_LINT="$TMP/lint.sh" BILLED_BYPASS_ADMIT="${ADMIT:-$TMP/admit-free.sh}" \
        bash "$HELPER" --bucket "$B" "$@" 2>&1)
    RC=$?
}
reqs() { local f n=0; for f in "$B"/bypass-queue/*.req; do [ -e "$f" ] && n=$((n + 1)); done; echo "$n"; }

run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --line "$LINE"
check "a valid resume brief: exit 0" "0" "$RC"
REQ="$B/bypass-queue/TEST-7-N7-eval-sweep.req"
check "a valid resume brief: one .req in the queue" "1" "$(reqs)"
has "a valid resume brief: the helper prints the .req path" "$REQ" "$OUT"
want=$(printf 'brief=%s\nmodel=%s\nchief=chief-A\nflags=HIMMEL_BILLED_OK\ndecision=921\nrecommend=go\n' "$GOOD" "$SONNET")
check "a valid resume brief: the .req carries exactly the daemon's fields" "$want" "$(cat "$REQ" 2>/dev/null)"
check "a valid resume brief: the refused line's arguments never reach the .req" "" "$(grep -c SECRETWORD "$REQ" 2>/dev/null | grep -v '^0$')"

DAEMON="$HERE/../../station-ops/bypass-launchd.sh"
if [ -f "$REQ" ]; then
    CHK=$(bash "$DAEMON" --check --bucket "$B" --request "$REQ" 2>&1)
    CHK_RC=$?
    check "a valid resume brief: the daemon's own request check exits 0" "0" "$CHK_RC"
    check "a valid resume brief: the daemon's own request check answers accepted" "accepted" "$(printf '%s\n' "$CHK" | sed -n 1p)"
fi

mv "$REQ" "$REQ.moved"
run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --effort high --blocks '#5700 #5699' --api-account B \
    --line 'HIMMEL_API_ACCOUNT=A HIMMEL_BILLED_OK=1 bash scripts/eval/review-panel/run.sh'
check "an API-lane line: exit 0" "0" "$RC"
has "an API-lane line: api_account is the one the chief named" "api_account=B" "$(cat "$REQ" 2>/dev/null)"
has "an API-lane line: effort passes through" "effort=high" "$(cat "$REQ" 2>/dev/null)"
has "an API-lane line: blocks passes through" "blocks=#5700 #5699" "$(cat "$REQ" 2>/dev/null)"

run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --line "$LINE"
check "an existing .req is never overwritten: exit 5" "5" "$RC"
has "an existing .req is never overwritten: it says so" "already exists" "$OUT"
rm -f "$REQ" "$REQ.moved"

run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --api-account auto --line "$LINE"
check "an explicit account on a billed line: exit 0" "0" "$RC"
has "an explicit account on a billed line: the account is the one named" "api_account=auto" "$(cat "$REQ" 2>/dev/null)"
rm -f "$REQ"
run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --line 'HIMMEL_API_ACCOUNT="A prod" HIMMEL_API_ACCOUNT=B HIMMEL_BILLED_OK=1 bash run.sh'
check "RED an API-lane line with no --api-account: exit 2, the line is never parsed for a value" "2" "$RC"
has "an API-lane line with no --api-account: the reason names --api-account" "--api-account" "$OUT"
check "an API-lane line with no --api-account: no .req" "0" "$(reqs)"
run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --api-account A-prod --line 'HIMMEL_API_LANE=on HIMMEL_BILLED_OK=1 bash run.sh'
check "RED an account that is not A, B, C, D or auto: exit 2" "2" "$RC"
check "an account that is not A, B, C, D or auto: no .req" "0" "$(reqs)"
run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --api-account A --api-account B --line "$LINE"
check "RED a repeated --api-account: exit 2, never the last one silently" "2" "$RC"
check "a repeated --api-account: no .req" "0" "$(reqs)"
(cd "$B" && BILLED_BYPASS_BRIEF_LINT="$TMP/lint.sh" BILLED_BYPASS_ADMIT="$TMP/admit-free.sh" \
    bash "$HELPER" --bucket . --brief ./TEST-7-N7-eval-sweep.md --chief chief-A --model "$SONNET" --decision 921 --line "$LINE" > "$TMP/rel.out" 2>&1)
check "RED a relative bucket and brief: exit 2, the request names absolute paths only" "2" "$?"
check "a relative bucket and brief: no .req" "0" "$(reqs)"

run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --line 'bash scripts/eval/review-panel/run.sh --sweep'
check "a line with no billed marker: exit 2" "2" "$RC"
check "a line with no billed marker: no .req" "0" "$(reqs)"
run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --api-account A --line 'HIMMEL_API_ACCOUNT=A bash scripts/lanes/run-api-worker.sh'
check "RED an API-lane line without the billed flag: exit 2, it may have a phone card pending" "2" "$RC"
has "an API-lane line without the billed flag: the reason says to file no second ask" "no second ask" "$OUT"
check "an API-lane line without the billed flag: no .req" "0" "$(reqs)"

run --brief "$GOOD" --chief chief-A --model "$SONNET" --line "$LINE"
check "a billed line with no decision: exit 2" "2" "$RC"
check "a billed line with no decision: no .req" "0" "$(reqs)"

run --brief "$BAD" --chief chief-A --model "$SONNET" --decision 921 --line "$LINE"
check "RED a brief that fails brief-lint: exit 3" "3" "$RC"
has "a brief that fails brief-lint: the reason names brief-lint" "brief-lint" "$OUT"
check "a brief that fails brief-lint: no .req" "0" "$(reqs)"

touch "$B/chief-A.fleet.json"
ADMIT="$TMP/admit-owned.sh" run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --line "$LINE"
check "RED a family-owned worker or ticket: exit 4" "4" "$RC"
has "a family-owned worker or ticket: the reason says the worker still owns it" "family already owns worker or ticket" "$OUT"
check "a family-owned worker or ticket: no .req" "0" "$(reqs)"
ADMIT="$TMP/admit-free.sh" run --brief "$GOOD" --chief chief-A --model "$SONNET" --decision 921 --line "$LINE"
check "a fleet manifest whose admission passes: exit 0" "0" "$RC"
rm -f "$REQ" "$B/chief-A.fleet.json"

mkdir -p "$TMP/elsewhere"
cp "$GOOD" "$TMP/elsewhere/TEST-7-N7-eval-sweep.md"
run --brief "$TMP/elsewhere/TEST-7-N7-eval-sweep.md" --chief chief-A --model "$SONNET" --decision 921 --line "$LINE"
check "a brief outside the bucket: exit 2" "2" "$RC"
check "a brief outside the bucket: no .req" "0" "$(reqs)"

run --brief "$GOOD" --chief chief-A --model gpt-4 --decision 921 --line "$LINE"
check "a model the daemon refuses: exit 2" "2" "$RC"
run --brief "$GOOD" --chief chief-A --model "$OPUS" --decision 921 --line "$LINE"
check "RED the current opus: exit 0" "0" "$RC"
has "the current opus: the .req names it" "model=$OPUS" "$(cat "$REQ" 2>/dev/null)"
if [ -f "$REQ" ]; then
    check "the current opus: the daemon's own request check accepts it" "accepted" "$(bash "$DAEMON" --check --bucket "$B" --request "$REQ" 2>&1 | sed -n 1p)"
fi
rm -f "$REQ"

refused() {
    run --brief "$GOOD" --chief chief-A --model "$2" --decision 921 --line "$LINE"
    check "$1: exit 2" "2" "$RC"
    check "$1: no .req" "0" "$(reqs)"
    rm -f "$REQ"
}
refused "a superseded claude id" "$RETIRED"
has "the refusal names the model" "model $RETIRED is not a current" "$OUT"
refused "a current fable id" "$FABLE"
refused "a current gpt id" "$GPT"
refused "a word with a line break" "$SONNET"$'\n'"$OPUS"

SUPPORTED_MODELS_FILE="$TMP/no-registry.json" refused "RED an unreadable registry" "$SONNET"
has "an unreadable registry: the reason names it" "model registry $TMP/no-registry.json" "$OUT"

cat > "$TMP/fable-only.json" <<'EOF'
{"version":1,"updated":"2026-01-01","family_defaults":{"fable":"claude-fable-9"},
 "models":[{"id":"claude-fable-9","family":"fable","line":"claude:fable","version":"9","status":"current"}]}
EOF
SUPPORTED_MODELS_FILE="$TMP/fable-only.json" refused "RED a registry with no opus, sonnet or haiku" "$SONNET"
has "a registry with no opus, sonnet or haiku: the reason says so" "lists no current Claude opus, sonnet or haiku" "$OUT"

cat > "$TMP/lanes.json" <<'EOF'
{"version":1,"updated":"2026-01-01","family_defaults":{"opus":"claude-opus-9"},
 "models":[{"id":"claude-opus-9","family":"opus","line":"claude:opus","version":"9","status":"current"},
  {"id":"claude-opus-9-1","family":"opus","line":"claude:opus-lane","version":"9.1","status":"current","lanes":["openrouter"]}]}
EOF
SUPPORTED_MODELS_FILE="$TMP/lanes.json" run --brief "$GOOD" --chief chief-A --model claude-opus-9 --decision 921 --line "$LINE"
check "a model bound to no lane, of the same registry: exit 0" "0" "$RC"
rm -f "$REQ"
SUPPORTED_MODELS_FILE="$TMP/lanes.json" refused "a model bound to a lane" claude-opus-9-1

check "the fixture queue holds no request after the refusals" "0" "$(reqs)"

exit "$FAILED"
