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

PREP_REAL_GIT="$(command -v git)"
export PREP_REAL_GIT
cat > "$WORK/bin/git" <<'SH'
#!/usr/bin/env bash
if [ "${3:-}" = cat-file ]; then
    case "${5:-}" in *:scripts/cr/real-use.py) exit 1 ;; esac
fi
if [ "${1:-}" = merge-base ] && [ -n "${PREP_CLASS_REPO_LOG:-}" ]; then
    "$PREP_REAL_GIT" rev-parse --show-toplevel >> "$PREP_CLASS_REPO_LOG"
fi
exec "$PREP_REAL_GIT" "$@"
SH
chmod +x "$WORK/bin/git"

PREP_REAL_BASH="$(command -v bash)"
export PREP_REAL_BASH
cat > "$WORK/bin/bash" <<'SH'
#!/bin/sh
case "${1:-}" in
    */ready-check.sh) cat "$GH_FIXTURE_DIR/ready-$3.txt" 2>/dev/null || echo "READY-CHECK PASS"
                      grep -q '^\[FAIL\]' "$GH_FIXTURE_DIR/ready-$3.txt" && exit 1
                      exit 0 ;;
esac
exec "$PREP_REAL_BASH" "$@"
SH
chmod +x "$WORK/bin/bash"

H1="$(git -C "$REPO_ROOT" merge-base HEAD origin/main 2>/dev/null || git -C "$REPO_ROOT" rev-parse HEAD)" || exit 1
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

prep 6501 "$H1" --letter FT
eq "letter: rc 0" "$rc" 0
has "letter: the qid carries the prefix" "$(printf '%s\n' "$so" | sed -n 1p)" "JUDGE-PREP FTj6501a"
has "letter: the nonce opens with the letter" "$(printf '%s' "$so" | sed -n 's/^agent-input: //p' | jq -r .prompt)" "FT-FTj6501a-"
prep 6501 "$H1" --letter ft
if [ "$rc" = 2 ]; then pass "letter: lower case is a usage error"; else fail "letter: lower case rc $rc"; fi
prep 6501 "$H1" --letter FTXY
if [ "$rc" = 2 ]; then pass "letter: four letters is a usage error"; else fail "letter: four letters rc $rc"; fi

prep 6501 "${H1:0:7}"
eq "short head: 7 hex resolves, rc 0" "$rc" 0
has "short head: the block names the full head" "$so" "pr: 6501 head: $H1"
prep 6501 "${H1:0:39}"
eq "short head: 39 hex resolves, rc 0" "$rc" 0
prep 6501 "${H2:0:7}"
if [ "$rc" != 0 ]; then pass "short head mismatch: non-zero"; else fail "short head mismatch: rc 0"; fi
has "short head mismatch: the reason names the PR's head" "$se" "$H1"
eq "short head mismatch: one reason line" "$(printf '%s\n' "$se" | grep -c '^')" 1
eq "short head mismatch: nothing on stdout" "$so" ""
prep 6501 "${H1:0:6}"
if [ "$rc" = 2 ]; then pass "short head: 6 hex is a usage error"; else fail "short head: 6 hex rc $rc"; fi
prep 6501 "ABCDEF1"
if [ "$rc" = 2 ]; then pass "short head: upper case is a usage error"; else fail "short head: upper case rc $rc"; fi

prep 6504 "$H1"
eq "no request: the live head is judged, rc 0" "$rc" 0
has "no request: the block names the head" "$so" "pr: 6504 head: $H1"
has "no request: stderr says the bullet was absent" "$se" "no JUDGE-REQUEST 6504"
has "no request: the brief names the PR in place of a worker document" "$(printf '%s' "$so" | sed -n 's/^agent-input: //p' | jq -r .prompt)" "PR 6504 at its live head"
prep 6504
eq "no head: the live head is judged, rc 0" "$rc" 0
has "no head: the block names the live head" "$so" "pr: 6504 head: $H1"
prep 6502 "$H1"
if [ "$rc" != 0 ]; then pass "no request control: a moved head still refuses"; else fail "no request control: moved head rc 0"; fi
prep 6504 ""
if [ "$rc" = 2 ]; then pass "empty head: a usage error, not the live head"; else fail "empty head: rc $rc"; fi
printf '{"headRefOid":"%s","title":"feat(x): no ticket key and no request"}\n' "$H1" > "$WORK/pr-6505.json"
prep 6505 "$H1"
eq "no request and no ticket key: one reason line, no warning before it" "$(printf '%s\n' "$se" | grep -c '^')" 1

SCOPE="${GS#"$HANDOVER_DIR"/}"
mkdir -p "$WORK/home"
export HOME="$WORK/home"
bash -c '. "$1/scripts/lib/go-gate.sh" && go_key_ensure' _ "$REPO_ROOT" >/dev/null 2>&1 || fail "re-judge: cannot create the GO key under the sandbox home"
nogo() {
    local d="$GS/verdicts/$1" f
    mkdir -p "$d"; f="$d/judge.md"
    {
        # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        printf '# VERDICT %s - judge\n\nwriter-session: s\nwritten-at: 2026-11-01T00:00:00Z\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: %s\n' "$1" "$3" "$2"
        [ -z "$4" ] || printf '%s\n' "$4"
        printf '\n## Evidence checked\n\nclass: other\n'
    } > "$f"
    printf 'mac: %s\n' "$(bash -c '. "$1/scripts/lib/go-gate.sh"; go_verdict_mac "$2" "$3" "$4" < "$5"' _ "$REPO_ROOT" "$SCOPE" "$1" judge "$f")" >> "$f"
}
rm -rf "$GS/verdicts"
nogo j6501a 6501 "$H1" "nogo-cause: ci"
B="$GS" prep 6501 "$H1"
if [ "$rc" != 0 ]; then pass "re-judge: a same-head NO-GO refuses without a flag"; else fail "re-judge: rc 0 with no flag"; fi
has "re-judge: the reason names the earlier qid and rejudge_reason" "$se" "j6501a"
eq "re-judge: one reason line" "$(printf '%s\n' "$se" | grep -c '^')" 1
B="$GS" prep 6501 "$H1" --rejudge-reason "the base moved after the first read"
eq "re-judge: --rejudge-reason dispatches, rc 0" "$rc" 0
has "re-judge: the next qid is taken" "$(printf '%s\n' "$so" | sed -n 1p)" "JUDGE-PREP j6501b"
B="$GS" prep 6501 "$H1" --supersedes j6501a
eq "re-judge: --supersedes of a ci NO-GO dispatches, rc 0" "$rc" 0
has "re-judge: the judge's write line pins the record" "$(printf '%s' "$so" | sed -n 's/^agent-input: //p' | jq -r .prompt)" "--supersedes j6501a/judge:"
B="$GS" prep 6501 "$H1" --supersedes j6501z
if [ "$rc" != 0 ]; then pass "re-judge: --supersedes of a qid with no NO-GO refuses"; else fail "re-judge: unknown supersedes rc 0"; fi
nogo j6501c 6501 "$H1" "nogo-cause: authority"
B="$GS" prep 6501 "$H1" --supersedes j6501a --supersedes j6501c
if [ "$rc" != 0 ]; then pass "re-judge: an authority NO-GO without --ruling refuses"; else fail "re-judge: authority without ruling rc 0"; fi
B="$GS" prep 6501 "$H1" --supersedes j6501a --supersedes j6501c --ruling 1797
eq "re-judge: an authority NO-GO with --ruling dispatches, rc 0" "$rc" 0
has "re-judge: the write line cites the ruling" "$(printf '%s' "$so" | sed -n 's/^agent-input: //p' | jq -r .prompt)" "--ruling 1797"
B="$GS" prep 6501 "$H1" --ruling x
if [ "$rc" = 2 ]; then pass "re-judge: a non-numeric --ruling is a usage error"; else fail "re-judge: ruling x rc $rc"; fi
B="$GS" prep 6501 "$H1" --delta-class bogus
if [ "$rc" = 2 ]; then pass "re-judge: a bad --delta-class is a usage error"; else fail "re-judge: delta-class bogus rc $rc"; fi
B="$GS" prep 6501 "$H1" --delta-class finding --rejudge-reason "the finding was fixed"
eq "re-judge: --delta-class finding dispatches a Sonnet delta judge" "$rc,$(printf '%s' "$so" | sed -n 's/^agent-input: //p' | jq -r '.model')" "0,sonnet"
has "re-judge: the delta judge opens with the ROUTE re-judge finding line" "$(printf '%s' "$so" | sed -n 's/^agent-input: //p' | jq -r .prompt | head -n 1)" "ROUTE: judge re-judge finding $H1"
lacks "re-judge: the delta judge carries no retired DELTA-JUDGE line" "$(printf '%s' "$so" | sed -n 's/^agent-input: //p' | jq -r .prompt)" "DELTA-JUDGE:"
has "re-judge: the prep reports the finding class from the ROUTE line" "$so" "class: finding"

himmel_branch="$(git -C "$REPO_ROOT" symbolic-ref -q --short HEAD)"
himmel_parent="$(git -C "$REPO_ROOT" rev-parse -q --verify "HEAD^{commit}^" 2>/dev/null)"
if [ -n "$himmel_branch" ] && [ -n "$himmel_parent" ]; then
    printf '{"headRefOid":"%s","headRefName":"%s","isCrossRepository":false,"title":"fix(x): [%s-9001] an unpushed head"}\n' "$himmel_parent" "$himmel_branch" "$KP" > "$WORK/pr-6526.json"
    prep 6526 "$himmel_head"
    eq "13148 unpushed: the local tip on top of the PR's live head prepares" "$rc" 0
    has "13148 unpushed: the brief is marked unpublished" "$(printf '%s' "$so" | sed -n 's/^agent-input: //p' | jq -r .prompt)" "UNPUBLISHED head \`$himmel_head\`"
    prep 6526 "$(printf '%s' "$himmel_head" | cut -c1-12)"
    eq "13148 unpushed: a short head resolves to the local tip" "$rc" 0
    has "13148 unpushed: the short head's block names the full local tip" "$so" "head: $himmel_head"
    printf '{"headRefOid":"%s","headRefName":"%s","isCrossRepository":true,"title":"fix(x): [%s-9001] a fork PR"}\n' "$himmel_parent" "$himmel_branch" "$KP" > "$WORK/pr-6528.json"
    prep 6528 "$himmel_head"
    if [ "$rc" != 0 ]; then pass "13148 unpushed: a fork PR's branch name never selects the local tip"; else fail "13148 unpushed: rc 0 for a fork PR"; fi
    printf '{"headRefOid":"%s","headRefName":"no-such-branch-13148","isCrossRepository":false,"title":"fix(x): [%s-9001] no local branch"}\n' "$himmel_parent" "$KP" > "$WORK/pr-6527.json"
    prep 6527 "$himmel_head"
    if [ "$rc" != 0 ]; then pass "13148 unpushed: a head that is not the local tip of the PR's branch refuses"; else fail "13148 unpushed: rc 0 with no local branch"; fi
    has "13148 unpushed: the refusal names the live head" "$se" "$himmel_parent"
    eq "13148 unpushed: the refusal prints nothing on stdout" "$so" ""
else
    printf 'SKIP: 13148 unpushed: the checkout is on a detached head or a root commit\n'
fi

printf '{"headRefOid":"%s","title":"feat(x): [%s-9001] open gaps"}\n' "$H1" "$KP" > "$WORK/pr-6530.json"
printf '[FAIL] 2. statusCheckRollup: not-green — lint=COMPLETED/FAILURE, unit=IN_PROGRESS/\n[FAIL] 7. PR body has no Ticket coverage section\n[FAIL] 4. CR ledger: no row\nREADY-CHECK FAIL\n' > "$WORK/ready-6530.txt"
prep 6530 "$H1"
eq "14375 two gaps: refused" "$rc" 1
has "14375 two gaps: names the red check" "$se" "[FAIL] 2. statusCheckRollup"
has "14375 two gaps: names the paperwork gap in the same pass" "$se" "[FAIL] 7."
lacks "14375 two gaps: a judgment item is not listed as a gap" "$se" "[FAIL] 4."
eq "14375 two gaps: no judge input on stdout" "$so" ""
printf '{"headRefOid":"%s","title":"feat(x): [%s-9001] open gaps","statusCheckRollup":[{"status":"IN_PROGRESS","conclusion":""},{"state":"PENDING"}]}\n' "$H1" "$KP" > "$WORK/pr-6530.json"
printf '[FAIL] 1. head=%s (want %s), mergeStateStatus=UNSTABLE (want CLEAN)\n[FAIL] 2. statusCheckRollup: not-green — CI: build (OS=LINUX, arch)=QUEUED/, unit=IN_PROGRESS/null, review=PENDING\n[FAIL] 19. suite evidence: 1 suite(s) proven nowhere: s.sh (no settled CI run (latest shell-unit (ubuntu-latest): IN_PROGRESS/ 7))\nREADY-CHECK FAIL\n' "$H1" "$H1" > "$WORK/ready-6530.txt"
prep 6530 "$H1"
eq "14375 only running checks: the judge is prepared" "$rc" 0
has "14375 only running checks: and they are printed" "$se" "open while CI runs, not blocking: 2."
printf '[FAIL] 20. conflicts resolved: 1 file has no line; add to the PR body:\n       - the-line-to-paste\nREADY-CHECK FAIL\n' > "$WORK/ready-6530.txt"
prep 6530 "$H1"
has "14375 a gap: keeps the line that closes it" "$se" "the-line-to-paste"
printf '[FAIL] 7. half a run\n' > "$WORK/ready-6530.txt"
prep 6530 "$H1"
has "14375 no result line: refused" "$se" "ended without a result"
printf '[PASS] 2. checks\n[FAIL] 4. CR ledger: no row\n[FAIL] 1. head=%s (want %s), mergeStateStatus=BLOCKED (want CLEAN)\nREADY-CHECK FAIL\n' "$H1" "$H1" > "$WORK/ready-6530.txt"
prep 6530 "$H1"
eq "14375 only a judgment item open: the judge is prepared" "$rc" 0
has "14375 only a judgment item open: and it is printed" "$se" "open for the judgment, not blocking: 4."
printf '[FAIL] 1. head=moved (want %s), mergeStateStatus=BLOCKED (want CLEAN)\nREADY-CHECK FAIL\n' "$H1" > "$WORK/ready-6530.txt"
prep 6530 "$H1"
eq "14375 a head that moved under a blocked pull request: refused" "$rc" 1
printf '{"headRefOid":"%s","title":"feat(x): [%s-9001] open gaps","statusCheckRollup":[{"status":"COMPLETED","conclusion":"FAILURE"},{"status":"IN_PROGRESS","conclusion":""}]}\n' "$H1" "$KP" > "$WORK/pr-6530.json"
printf '[FAIL] 2. statusCheckRollup: not-green — unit=IN_PROGRESS/null\nREADY-CHECK FAIL\n' > "$WORK/ready-6530.txt"
prep 6530 "$H1"
eq "14375 a check that failed since the ready check ran: refused" "$rc" 1

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
