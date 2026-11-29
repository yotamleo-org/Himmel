#!/usr/bin/env bash
# selector: tree-scan
# test-judge-request-prep.sh — judge-request-prep.sh turns a chief-path JUDGE-REQUEST <pr> <head>
# into one block (the class, the brief path, the Agent input), refuses a moved head or a PR with no
# request with one reason line, and writes nothing under the judge desk's directory. Every path is a
# fixture: a fleet manifest and worker doc in a temp bucket, a gh shim on PATH, no network, no launch.
#
# Run: bash scripts/handover/chief-kit/test-judge-request-prep.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
SUT="${JUDGE_REQUEST_PREP:-$HERE/judge-request-prep.sh}"
GUARD="$REPO_ROOT/scripts/hooks/guard-agent-model.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 (found '$3')" ;; *) pass "$1" ;; esac; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/judge-request-prep-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HIMMEL_TEST_FIXTURE=1 HANDOVER_DIR="$WORK/handovers" USER_SLUG=u
unset HIMMEL_BUCKET_DIR HIMMEL_BUS_NAME
mkdir -p "$WORK/handovers" "$WORK/bin"

H1=1111111111111111111111111111111111111111
H2=2222222222222222222222222222222222222222
CHIEF="HIMMEL-nextleg-2026-11-29FU-test-chief"

cat > "$WORK/bin/gh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = pr ] && [ "${2:-}" = view ] && [ -f "$GH_FIXTURE_DIR/pr-${3:-}.json" ]; then
    cat "$GH_FIXTURE_DIR/pr-${3:-}.json"
    exit 0
fi
exit 1
SH
chmod +x "$WORK/bin/gh"
export GH_FIXTURE_DIR="$WORK" PATH="$WORK/bin:$PATH"

B="$WORK/bucket"; mkdir -p "$B/judge-desk"
DOC="$B/HIMMEL-9001-N1-fixture-worker-2026-11-29.md"
printf -- '---\ndescription: "fixture worker"\n---\n\n## Results\n\n- 14:02 LIVE — PR 6501 opened; JUDGE-REQUEST 6501 %s sent to the chief\n' "$H1" > "$DOC"
printf '## Results\n\n- 14:05 LIVE JUDGE-REQUEST 6502 %s\n' "$H1" > "$B/other.md"
python3 -I -c 'import json,sys; json.dump({"schema":1,"workers":[{"doc":d,"label":"N1","lane":"native"} for d in sys.argv[2:]]},open(sys.argv[1],"w"))' "$B/chief.fleet.json" "$DOC" "$B/other.md"
printf '{"headRefOid":"%s","title":"feat(x): [HIMMEL-9001] a fixture change"}\n' "$H1" > "$WORK/pr-6501.json"
printf '{"headRefOid":"%s","title":"feat(x): [HIMMEL-9002] a moved head"}\n' "$H2" > "$WORK/pr-6502.json"
printf '{"headRefOid":"%s","title":"feat(x): no ticket key here"}\n' "$H1" > "$WORK/pr-6503.json"
printf '{"headRefOid":"%s","title":"feat(x): [HIMMEL-9004] no request"}\n' "$H1" > "$WORK/pr-6504.json"
printf '## Results\n\n- 14:06 LIVE JUDGE-REQUEST 6503 %s\n' "$H1" >> "$B/other.md"

printf '{"workers": 1}\n' > "$B/bad.fleet.json"
printf 'desk-runs-row\n' > "$B/judge-desk/desk-runs.jsonl"
printf 'request-row\n' > "$B/judge-desk/judge-requests.jsonl"
sum_before="$(cksum "$B/judge-desk/desk-runs.jsonl" "$B/judge-desk/judge-requests.jsonl")"
files_before="$(find "$B" | LC_ALL=C sort)"

OUT="$WORK/out"
prep() { bash "$SUT" "$@" --bucket "$B" --chief "$CHIEF" --out-dir "$OUT" >"$WORK/stdout" 2>"$WORK/stderr"; rc=$?; so="$(cat "$WORK/stdout")"; se="$(cat "$WORK/stderr")"; }

prep 6501 "$H1"
eq "block: rc 0" "$rc" 0
has "block: the class" "$so" "class: first"
has "block: names the PR and head" "$so" "pr: 6501 head: $H1"
brief="$(printf '%s\n' "$so" | sed -n 's/^brief: //p')"
if [ -n "$brief" ] && [ -s "$brief" ]; then pass "block: the brief path is a non-empty file"; else fail "block: brief path '$brief' is not a non-empty file"; fi
has "block: the brief carries the head" "$(cat "$brief" 2>/dev/null)" "$H1"
ai="$(printf '%s\n' "$so" | sed -n 's/^agent-input: //p')"
eq "block: the Agent input is one JSON object with judge-ro and the explicit model" "$(printf '%s' "$ai" | jq -r '[.subagent_type,.model,(.prompt|length>0)]|join(",")' 2>/dev/null)" "judge-ro,opus,true"
eq "block: the Agent input carries the judge-brief line" "$(printf '%s' "$ai" | jq -r '.prompt' 2>/dev/null | grep -c '^JUDGE-BRIEF: ')" 1
eq "block: five lines (header, class, pr and head, brief, Agent input)" "$(printf '%s\n' "$so" | grep -c '^')" 5
has "block: the header names the qid" "$(printf '%s\n' "$so" | sed -n 1p)" "JUDGE-PREP j6501a"
eq "block: ticket read from the PR title" "$(printf '%s' "$ai" | jq -r '.description' 2>/dev/null)" "Judge j6501a on HIMMEL-9001"

[ -n "$ai" ] || fail "guard: no Agent input to pipe (the guard fails open on an empty payload)"
payload="$(printf '%s' "$ai" | jq -c '{tool_name:"Agent",tool_input:.}' 2>/dev/null)"
g_out="$(printf '%s' "$payload" | bash "$GUARD" 2>&1)"; g_rc=$?
eq "guard-agent-model.sh allows the Agent input (rc)" "$g_rc" 0
lacks "guard-agent-model.sh allows the Agent input (no deny)" "$g_out" "deny"

prep 6501 "$H1"
brief2="$(printf '%s\n' "$so" | sed -n 's/^brief: //p')"
if [ -n "$brief2" ] && [ "$brief2" != "$brief" ] && [ -s "$brief" ]; then pass "a second call gets its own run directory and leaves the first brief"; else fail "second call reused '$brief' ('$brief2')"; fi
eq "a manifest whose workers is not a list is skipped without a traceback" "$(printf '%s\n' "$se" | grep -c Traceback)" 0

prep 6502 "$H1"
if [ "$rc" != 0 ]; then pass "moved head: non-zero"; else fail "moved head: rc 0"; fi
has "moved head: the reason names the PR's current head" "$se" "$H2"
eq "moved head: one reason line" "$(printf '%s\n' "$se" | grep -c '^')" 1
eq "moved head: nothing on stdout" "$so" ""

prep 6504 "$H1"
if [ "$rc" != 0 ]; then pass "no request: non-zero"; else fail "no request: rc 0"; fi
has "no request: the reason says so" "$se" "no JUDGE-REQUEST"
eq "no request: one reason line" "$(printf '%s\n' "$se" | grep -c '^')" 1
eq "no request: nothing on stdout" "$so" ""

prep 6503 "$H1"
if [ "$rc" != 0 ]; then pass "no ticket key: non-zero"; else fail "no ticket key: rc 0"; fi
has "no ticket key: the reason says so" "$se" "ticket key"
eq "no ticket key: one reason line" "$(printf '%s\n' "$se" | grep -c '^')" 1

prep 6501 abc123
if [ "$rc" != 0 ]; then pass "short head: non-zero"; else fail "short head: rc 0"; fi
eq "short head: one reason line" "$(printf '%s\n' "$se" | grep -c '^')" 1

eq "desk-runs.jsonl and judge-requests.jsonl are byte-for-byte unchanged" "$(cksum "$B/judge-desk/desk-runs.jsonl" "$B/judge-desk/judge-requests.jsonl")" "$sum_before"
eq "nothing was added under the bucket" "$(find "$B" | LC_ALL=C sort)" "$files_before"

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
