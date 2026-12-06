#!/usr/bin/env bash
# selector: tree-scan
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

WORK="$(mktemp -d -t judge-request-prep-test.XXXXXX)" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HIMMEL_TEST_FIXTURE=1 HANDOVER_DIR="$WORK/handovers" USER_SLUG=u
unset HIMMEL_BUCKET_DIR HIMMEL_BUS_NAME GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
mkdir -p "$WORK/handovers" "$WORK/bin"

H1=1111111111111111111111111111111111111111
H2=2222222222222222222222222222222222222222
KP=HIMMEL
CHIEF="HIMMEL-nextleg-2026-11-29FU-test-chief"

cat > "$WORK/bin/gh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = pr ] && [ "${2:-}" = view ] && [ -f "$GH_FIXTURE_DIR/pr-${3:-}.json" ]; then
    if [ -n "${GH_REPO:-}" ] || [ "$(git rev-parse --show-toplevel)" != "$GH_FIXTURE_REPO" ]; then
        exit 1
    fi
    if [ "${6:-}" = --jq ]; then
        exec jq -r "$7" "$GH_FIXTURE_DIR/pr-$3.json"
    fi
    cat "$GH_FIXTURE_DIR/pr-${3:-}.json"
    exit 0
fi
exit 1
SH
chmod +x "$WORK/bin/gh"
export GH_FIXTURE_DIR="$WORK" PATH="$WORK/bin:$PATH" GH_READ_ENV_ROOT="$WORK/no-read-token" GH_READ_QUIET=1
export GH_FIXTURE_REPO="$REPO_ROOT"
LUNA="$WORK/luna"
git init -q "$LUNA" && git -C "$LUNA" remote add origin https://github.com/fixture/luna.git || exit 1

B="$WORK/bucket"; mkdir -p "$B/judge-desk"
DOC="$B/${KP}-9001-N1-fixture-worker-2026-11-29.md"
printf -- '---\ndescription: "fixture worker"\n---\n\n## Results\n\n- 14:02 LIVE — PR 6501 opened; JUDGE-REQUEST 6501 %s sent to the chief\n' "$H1" > "$DOC"
printf '## Results\n\n- 14:05 LIVE JUDGE-REQUEST 6502 %s\n' "$H1" > "$B/other.md"
python3 -I -c 'import json,sys; json.dump({"schema":1,"workers":[{"doc":d,"label":"N1","lane":"native"} for d in sys.argv[2:]]},open(sys.argv[1],"w"))' "$B/chief.fleet.json" "$DOC" "$B/other.md"
printf '{"headRefOid":"%s","title":"feat(x): [%s-9001] a fixture change"}\n' "$H1" "$KP" > "$WORK/pr-6501.json"
printf '{"headRefOid":"%s","title":"feat(x): [%s-9002] a moved head"}\n' "$H2" "$KP" > "$WORK/pr-6502.json"
printf '{"headRefOid":"%s","title":"feat(x): no ticket key here"}\n' "$H1" > "$WORK/pr-6503.json"
printf '{"headRefOid":"%s","title":"feat(x): [%s-9004] no request"}\n' "$H1" "$KP" > "$WORK/pr-6504.json"
printf '## Results\n\n- 14:06 LIVE JUDGE-REQUEST 6503 %s\n' "$H1" >> "$B/other.md"
himmel_head="$(git -C "$REPO_ROOT" rev-parse HEAD)" || exit 1
printf -- '- 14:07 LIVE JUDGE-REQUEST 6524 %s\n' "$himmel_head" >> "$DOC"
printf '{"headRefOid":"%s","title":"fix(x): ['"${KP}"'-9001] a fixture change"}\n' "$himmel_head" > "$WORK/pr-6524.json"

printf '{"workers": 1}\n' > "$B/bad.fleet.json"
printf 'desk-runs-row\n' > "$B/judge-desk/desk-runs.jsonl"
printf 'request-row\n' > "$B/judge-desk/judge-requests.jsonl"
sum_before="$(cksum "$B/judge-desk/desk-runs.jsonl" "$B/judge-desk/judge-requests.jsonl")"
files_before="$(find "$B" | LC_ALL=C sort)"

OUT="$WORK/out"
prep() {
    (cd "${PREP_CWD:-.}" && bash "$SUT" "$@" --bucket "$B" --chief "$CHIEF" --out-dir "$OUT") >"$WORK/stdout" 2>"$WORK/stderr"
    rc=$?
    so="$(cat "$WORK/stdout")"
    se="$(cat "$WORK/stderr")"
}

case "$HANDOVER_DIR" in "$WORK"/*) pass "sandbox: the handover root the generator gets lies under this suite's work dir" ;;
    *) fail "sandbox: HANDOVER_DIR $HANDOVER_DIR escapes $WORK; a dispatch would mark the real bucket"; exit 1 ;; esac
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
eq "block: ticket read from the PR title" "$(printf '%s' "$ai" | jq -r '.description' 2>/dev/null)" "Judge j6501a on ${KP}-9001"

[ -n "$ai" ] || fail "guard: no Agent input to pipe (the guard fails open on an empty payload)"
payload="$(printf '%s' "$ai" | jq -c '{tool_name:"Agent",tool_input:.}' 2>/dev/null)"
g_out="$(printf '%s' "$payload" | bash "$GUARD" 2>&1)"; g_rc=$?
eq "guard-agent-model.sh allows the Agent input (rc)" "$g_rc" 0
lacks "guard-agent-model.sh allows the Agent input (no deny)" "$g_out" "deny"

prep 6501 "$H1"
brief2="$(printf '%s\n' "$so" | sed -n 's/^brief: //p')"
if [ -n "$brief2" ] && [ "$brief2" != "$brief" ] && [ -s "$brief" ]; then pass "a second call gets its own run directory and leaves the first brief"; else fail "second call reused '$brief' ('$brief2')"; fi
eq "a manifest whose workers is not a list is skipped without a traceback" "$(printf '%s\n' "$se" | grep -c Traceback)" 0

PREP_REAL_GIT="$(command -v git)"
export PREP_REAL_GIT
cat > "$WORK/bin/git" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = merge-base ] && [ -n "${PREP_CLASS_REPO_LOG:-}" ]; then
    "$PREP_REAL_GIT" rev-parse --show-toplevel >> "$PREP_CLASS_REPO_LOG"
fi
exec "$PREP_REAL_GIT" "$@"
SH
chmod +x "$WORK/bin/git"
judge_route() {
    sed -n 's/^agent-input: //p' "$WORK/stdout" | jq -r '[.model,.effort] | @tsv'
    sed -n '/^class: /p' "$WORK/stdout"
}
PREP_CWD="$REPO_ROOT" prep 6524 "$himmel_head"
eq "checkout cwd: reference dispatch succeeds" "$rc" 0
checkout_route="$(judge_route)"
PREP_CWD="$LUNA" B=../bucket OUT=../out GH_REPO=fixture/luna GIT_DIR="$LUNA/.git" \
    PREP_CLASS_REPO_LOG="$WORK/class-repo" prep 6524 "$himmel_head"
if [ "$rc" != 0 ]; then
    fail "Luna cwd: prep exited $rc ($se)"
else
    has "Luna cwd: prepares the Himmel PR" "$so" "JUDGE-PREP j6524a"
    eq "Luna cwd: same class, model and effort as the checkout" "$(judge_route)" "$checkout_route"
    luna_brief="$(printf '%s\n' "$so" | sed -n 's/^brief: //p')"
    [ -s "$luna_brief" ] || fail "Luna cwd: relative output directory lost the brief"
fi
eq "Luna cwd: brief classification uses the Himmel checkout" \
    "$(sort -u "$WORK/class-repo" 2>/dev/null)" "$REPO_ROOT"

has "the PR read rides scripts/lib/gh-read.sh, not a bare gh call" "$(cat "$SUT")" "\"\$GH_READ_BIN\" pr view"
lacks "no bare gh pr view in the script" "$(grep -v '^#' "$SUT")" 'gh pr view "'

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

GS="$HANDOVER_DIR/$(bash -c '. "$1/scripts/lib/go-gate.sh" && go_verdict_scope "$1" ""' _ "$REPO_ROOT")"
eq "marker: each prepared PR head holds exactly its one judge-pending marker in the GO scope dir" \
    "$(ls -A "$GS/judge-pending" 2>&1)" "6501.$H1.j6501a
6524.$himmel_head.j6524a"
rm -rf "$GS/judge-pending"; cp "$B/chief.fleet.json" "$DOC" "$B/other.md" "$GS/"
gs_before="$(find "$GS" | LC_ALL=C sort)"
B="$GS" prep 6501 "$H1"
eq "station layout: --bucket is the GO scope dir, rc 0" "$rc" 0
eq "station layout: exactly the one marker is added under the bucket" \
    "$(find "$GS" | LC_ALL=C sort | LC_ALL=C comm -13 <(printf '%s\n' "$gs_before") -)" "$GS/judge-pending
$GS/judge-pending/6501.$H1.j6501a"
rm -rf "$GS/judge-pending"; mkdir -p "$WORK/elsewhere"; ln -s "$WORK/elsewhere" "$GS/judge-pending"
B="$GS" prep 6501 "$H1"
if [ "$rc" != 0 ]; then pass "marker refused: non-zero"; else fail "marker refused: rc 0"; fi
has "marker refused: the reason is the generator's" "$se" "never hand-build the judge call"
eq "marker refused: one reason line" "$(printf '%s\n' "$se" | grep -c '^')" 1
eq "marker refused: nothing on stdout" "$so" ""
rm -f "$GS/judge-pending"

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
