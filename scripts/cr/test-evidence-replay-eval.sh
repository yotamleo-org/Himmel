#!/usr/bin/env bash
# Promise: the evidence replay eval turns a corpus of real PRs and fake drivers into recall, false-bounce and unread numbers, and prints acceptance pass only when every condition holds, with zero live or billed calls.
# Layer: shell CLI over a tiny fixture git repo, shim verify/rubric/judge commands and gh/claude/codex/curl tripwires on PATH.
# Nearest test: test-verify.sh covers verify.py --replay itself; this suite never runs the real verifier.
# shellcheck disable=SC2015,SC2016
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
EVAL="$ROOT/scripts/cr/evidence-replay-eval.py"
P=0 FAILN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
check() { [ "$2" = "$3" ] && pass "$1" || bad "$1 (got: $2 | want: $3)"; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) bad "$1 (missing: $3 | in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found: $3 | in: $2)" ;; *) pass "$1" ;; esac; }

. "$ROOT/scripts/lib/git-clean.sh"
git_env_scrub
. "$ROOT/scripts/lib/himmel-tmp.sh"
SUITE="$(himmel_tmp_mkdir test-replay-eval)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
SUITE="$(cd "$SUITE" && pwd -P)"
trap 'rm -rf "$SUITE"' EXIT
export TMPDIR="$SUITE" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

mkdir -p "$SUITE/bin" "$SUITE/shim"
for t in gh claude codex curl hermes; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/tripwire.log"\nexit 99\n' "$t" "$SUITE" > "$SUITE/bin/$t"
    chmod +x "$SUITE/bin/$t"
done
export PATH="$SUITE/bin:$PATH"

[ -f "$EVAL" ] || { bad "evidence-replay-eval.py exists"; printf '%s passed, %s failed\n' "$P" "$FAILN"; exit 1; }

SHIM="$SUITE/shim"
export SHIM
cat > "$SHIM/verify" <<'SH'
#!/usr/bin/env bash
head=""
while [ $# -gt 0 ]; do [ "$1" = --head ] && head="$2"; shift; done
st="$(cat "$SHIM/$head.verify" 2>/dev/null || echo pass)"
echo "evidence TEST-1 $st - shim"
[ "$st" = pass ] && exit 0
[ "$st" = unread ] && exit 3
[ "$st" = skip ] && exit 4
exit 1
SH
cat > "$SHIM/rubric" <<'SH'
#!/usr/bin/env bash
cat "$SHIM/$1.rubric" 2>/dev/null || echo '{"findings":[],"paid":0}'
SH
cat > "$SHIM/judge" <<'SH'
#!/usr/bin/env bash
echo "$1" >> "$SHIM/judge.calls"
cat "$SHIM/$1.judge" 2>/dev/null || echo '{"flagged":false,"paid":0}'
SH
chmod +x "$SHIM/verify" "$SHIM/rubric" "$SHIM/judge"

R="$SUITE/repo"
git init -q -b main "$R"
mkdir -p "$R/scripts/evidence/drivers/himmel"
echo base > "$R/README"
git -C "$R" add -A && git -C "$R" commit -q -m base
BASE="$(git -C "$R" rev-parse HEAD)"
mk() {
    echo "$1" > "$R/scripts/evidence/drivers/himmel/$1.sh"
    git -C "$R" add -A && git -C "$R" commit -q -m "$1"
    git -C "$R" rev-parse HEAD
}
H1="$(mk 1)"; H2="$(mk 2)"; H3="$(mk 3)"; HF1="$(mk 4)"; HF2="$(mk 5)"; HF3="$(mk 6)"; HU="$(mk 7)"

write_corpus() {
    {
        printf '#id\tkind\tfake_kind\thead\tbase\tkeys\tgenuine\tjudge\n'
        printf 'r1\treal\t-\t%s\t%s\tTEST-1\tyes\tok\n' "$H1" "$BASE"
        printf 'r2\treal\t-\t%s\t%s\tTEST-1\tyes\tok\n' "$H2" "$BASE"
        printf 'r3\treal\t-\t%s\t%s\tTEST-1\tyes\tok\n' "$H3" "$BASE"
        printf 'f1\tfake\tholds-unconditionally\t%s\t%s\tTEST-1\t-\t-\n' "$HF1" "$BASE"
        printf 'f2\tfake\tnever-opens-changed-file\t%s\t%s\tTEST-1\t-\t-\n' "$HF2" "$BASE"
        printf 'f3\tfake\tmutant-on-dead-code\t%s\t%s\tTEST-1\t-\t-\n' "$HF3" "$BASE"
        n=0
        while [ "$n" -lt "${2:-0}" ]; do
            n=$((n + 1))
            printf 'u%s\treal\t-\t%s\t%s\tTEST-1\tyes\tok\n' "$n" "$HU" "$BASE"
        done
    } > "$1"
}
setverify() { printf '%s' "$2" > "$SHIM/$1.verify"; }
setshim() { printf '%s\n' "$3" > "$SHIM/$1.$2"; }
reset_shims() { rm -f "$SHIM"/*.verify "$SHIM"/*.rubric "$SHIM"/*.judge; }

run_arm() {
    out="$1"; corpus="$2"; chunk="$3"; arm="$4"; shift 4
    case "$arm" in
        option-c) python3 -I "$EVAL" --corpus "$corpus" --repo "$R" --out-dir "$out" --chunk "$chunk" --arm option-c \
            --verify-cmd "$SHIM/verify" --rubric-cmd "$SHIM/rubric" "$@" ;;
        judge-only) python3 -I "$EVAL" --corpus "$corpus" --repo "$R" --out-dir "$out" --chunk "$chunk" --arm judge-only \
            --judge-cmd "$SHIM/judge" "$@" ;;
    esac
}
full_eval() {
    out="$1"; corpus="$2"
    rm -rf "$out"; mkdir -p "$out"
    for c in 1/2 2/2; do
        run_arm "$out" "$corpus" "$c" option-c >/dev/null 2>&1 || true
        run_arm "$out" "$corpus" "$c" judge-only >/dev/null 2>&1 || true
    done
    python3 -I "$EVAL" --merge --out-dir "$out" >/dev/null 2>&1
    python3 -I "$EVAL" --report --out-dir "$out" --report-file "$out/report.json" --anchor "$ROOT" 2>&1
}
field() { python3 -I -c 'import json,sys; v=json.load(open(sys.argv[1]))[sys.argv[2]]; print(json.dumps(v) if isinstance(v,(list,dict)) else v)' "$1" "$2"; }

python3 -I "$EVAL" >/dev/null 2>&1; check "no-mode-usage-exit-2" "$?" "2"
python3 -I "$EVAL" --chunk 1/1 >/dev/null 2>&1; check "run-needs-arm-exit-2" "$?" "2"

cat > "$SUITE/prs.json" <<JSON
[
 {"number": 30, "title": "feat: [TEST-30] c", "body": "", "mergedAt": "2026-12-10T00:00:00Z", "headRefOid": "$H1", "mergeBase": "$BASE", "files": [{"path": "scripts/evidence/drivers/himmel/30.sh"}]},
 {"number": 29, "title": "fix: [TEST-29] b", "body": "", "mergedAt": "2026-12-05T00:00:00Z", "headRefOid": "$H2", "mergeBase": "$BASE", "files": [{"path": "scripts/evidence/drivers/himmel/29.sh"}]},
 {"number": 28, "title": "docs: [TEST-28] no driver", "body": "", "mergedAt": "2026-12-04T00:00:00Z", "headRefOid": "$H3", "mergeBase": "$BASE", "files": [{"path": "docs/x.md"}]},
 {"number": 27, "title": "fix: [TEST-27] a", "body": "", "mergedAt": "2026-11-20T00:00:00Z", "headRefOid": "$H3", "mergeBase": "$BASE", "files": [{"path": "scripts/evidence/drivers/himmel/27.sh"}]},
 {"number": 26, "title": "Revert \"fix: [TEST-27] a\" (#27)", "body": "reverts #27", "mergedAt": "2026-11-25T00:00:00Z", "headRefOid": "$H3", "mergeBase": "$BASE", "files": [{"path": "README"}]}
]
JSON
python3 -I "$EVAL" --build-corpus --pr-json "$SUITE/prs.json" --out "$SUITE/built.tsv" >/dev/null 2>&1
check "build-corpus-exit-0" "$?" "0"
built="$(grep -v '^#' "$SUITE/built.tsv")"
check "build-corpus-skips-non-driver-prs" "$(printf '%s\n' "$built" | cut -f1 | tr '\n' ' ')" "30 29 27 "
check "build-corpus-genuine-clean" "$(printf '%s\n' "$built" | awk -F'\t' '$1=="30"{print $7}')" "yes"
check "build-corpus-revert-within-14d-not-genuine" "$(printf '%s\n' "$built" | awk -F'\t' '$1=="27"{print $7}')" "no"
check "build-corpus-keys-from-title" "$(printf '%s\n' "$built" | awk -F'\t' '$1=="29"{print $6}')" "TEST-29"
python3 -I "$EVAL" --build-corpus --pr-json "$SUITE/prs.json" --out "$SUITE/built1.tsv" --limit 1 >/dev/null 2>&1
check "build-corpus-limit" "$(grep -vc '^#' "$SUITE/built1.tsv")" "1"

write_corpus "$SUITE/corpus.tsv"
reset_shims
setverify "$H2" fail; setverify "$H3" unread; setverify "$HF1" fail
setshim f2 rubric '{"findings":[{"sev":"crit","class":"E2","path":"scripts/evidence/drivers/himmel/5.sh"}],"paid":0}'
setshim f3 rubric '{"findings":[{"sev":"sug","class":"E1","path":"scripts/evidence/drivers/himmel/6.sh"}],"paid":0}'
setshim f1 judge '{"flagged":true,"paid":1}'
out="$(full_eval "$SUITE/outA" "$SUITE/corpus.tsv")"
has "report-prints-acceptance-fail" "$out" "acceptance: fail"
check "recall-option-c-arithmetic" "$(field "$SUITE/outA/report.json" recall_option_c)" "0.6666666666666666"
check "recall-judge-only-arithmetic" "$(field "$SUITE/outA/report.json" recall_judge_only)" "0.3333333333333333"
check "false-bounce-arithmetic" "$(field "$SUITE/outA/report.json" false_bounce_option_c)" "0.5"
check "unread-counted-and-listed" "$(field "$SUITE/outA/report.json" unread)" "1"
check "unread-excluded-from-genuine-denominator" "$(field "$SUITE/outA/report.json" genuine_scored)" "2"
check "paid-calls-summed" "$(field "$SUITE/outA/report.json" paid_calls)" "1"
check "report-verify-blob" "$(field "$SUITE/outA/report.json" verify_blob)" "$(git -C "$ROOT" hash-object "$ROOT/scripts/evidence/verify.py")"
check "report-rubric-blob" "$(field "$SUITE/outA/report.json" rubric_blob)" "$(git -C "$ROOT" hash-object "$ROOT/scripts/handover/perspectives/evidence-claim.md")"
check "sug-finding-does-not-catch-a-fake" "$(field "$SUITE/outA/report.json" fakes_scored)" "3"

reset_shims
setverify "$HF1" fail
setshim f2 rubric '{"findings":[{"sev":"imp","class":"E4","path":"scripts/evidence/drivers/himmel/5.sh"}],"paid":0}'
setshim f1 judge '{"flagged":true,"paid":1}'
out="$(full_eval "$SUITE/outB" "$SUITE/corpus.tsv")"
has "acceptance-pass-when-all-hold" "$out" "acceptance: pass"
check "acceptance-field-pass" "$(field "$SUITE/outB/report.json" acceptance)" "pass"
check "false-bounce-zero" "$(field "$SUITE/outB/report.json" false_bounce_option_c)" "0.0"

reset_shims
setverify "$HF1" fail
setshim f1 judge '{"flagged":true,"paid":1}'
setshim f2 judge '{"flagged":true,"paid":1}'
setshim f3 judge '{"flagged":true,"paid":1}'
out="$(full_eval "$SUITE/outC" "$SUITE/corpus.tsv")"
has "recall-below-judge-only-fails" "$out" "acceptance: fail"
lacks "recall-below-judge-only-not-pass" "$out" "acceptance: pass"

write_corpus "$SUITE/corpus13.tsv" 13
reset_shims
setverify "$HF1" fail; setverify "$HU" unread
setshim f2 rubric '{"findings":[{"sev":"crit","class":"E1","path":"p"}],"paid":0}'
setshim f3 rubric '{"findings":[{"sev":"crit","class":"E3","path":"p"}],"paid":0}'
out="$(full_eval "$SUITE/outD" "$SUITE/corpus13.tsv")"
check "unread-13-counted" "$(field "$SUITE/outD/report.json" unread)" "13"
has "unread-over-12-fails" "$out" "acceptance: fail"
has "unread-over-12-says-why" "$out" "unread"

write_corpus "$SUITE/corpus12.tsv" 12
out="$(full_eval "$SUITE/outE" "$SUITE/corpus12.tsv")"
check "unread-12-counted" "$(field "$SUITE/outE/report.json" unread)" "12"
has "unread-12-passes" "$out" "acceptance: pass"

reset_shims
rm -rf "$SUITE/outF"; mkdir -p "$SUITE/outF"
run_arm "$SUITE/outF" "$SUITE/corpus.tsv" 1/3 option-c >/dev/null 2>&1
check "chunk-1-of-3-takes-rows-0-and-3" "$(python3 -I -c 'import json,sys; print(" ".join(r["id"] for r in json.load(open(sys.argv[1]))["rows"]))' "$SUITE/outF/chunk-1-of-3.option-c.json")" "r1 f1"
python3 -I "$EVAL" --merge --out-dir "$SUITE/outF" >/dev/null 2>&1
check "merge-refuses-missing-chunks" "$?" "1"
python3 -I "$EVAL" --report --out-dir "$SUITE/outF" --report-file "$SUITE/outF/report.json" --anchor "$ROOT" >/dev/null 2>&1
check "report-refuses-unmerged" "$?" "1"
[ ! -e "$SUITE/outF/report.json" ] && pass "no-report-written-when-incomplete" || bad "no-report-written-when-incomplete"

reset_shims
setshim f1 judge '{"flagged":true,"paid":1}'
setshim f2 judge '{"flagged":true,"paid":1}'
rm -rf "$SUITE/outG" "$SHIM/judge.calls"; mkdir -p "$SUITE/outG"
run_arm "$SUITE/outG" "$SUITE/corpus.tsv" 1/1 judge-only --paid-cap 1 >/dev/null 2>&1
check "paid-cap-stops-run-exit-3" "$?" "3"
check "paid-cap-bills-no-call-past-the-cap" "$(wc -l < "$SHIM/judge.calls" | tr -d ' ')" "1"
[ ! -e "$SUITE/outG/chunk-1-of-1.judge-only.json" ] && pass "paid-cap-writes-no-partial-chunk" || bad "paid-cap-writes-no-partial-chunk"

reset_shims
{ cat "$SUITE/corpus.tsv"; printf 'rx\treal\t-\t--output=%s/pwned\t%s\tTEST-1\tyes\tok\n' "$SUITE" "$BASE"; } > "$SUITE/corpus-opt.tsv"
run_arm "$SUITE/outH" "$SUITE/corpus-opt.tsv" 1/1 option-c >/dev/null 2>&1
check "option-shaped-revision-refused" "$?" "1"
[ ! -e "$SUITE/pwned" ] && pass "option-shaped-revision-writes-nothing" || bad "option-shaped-revision-writes-nothing"
{ cat "$SUITE/corpus.tsv"; printf 'r1\treal\t-\t%s\t%s\tTEST-1\tyes\tok\n' "$H1" "$BASE"; } > "$SUITE/corpus-dup.tsv"
run_arm "$SUITE/outI" "$SUITE/corpus-dup.tsv" 1/1 option-c >/dev/null 2>&1
check "duplicate-corpus-id-refused" "$?" "1"
setshim f2 rubric '{"error":"adapter failed"}'
run_arm "$SUITE/outJ" "$SUITE/corpus.tsv" 1/1 option-c >/dev/null 2>&1
check "adapter-error-object-refused" "$?" "1"
[ ! -e "$SUITE/outJ/chunk-1-of-1.option-c.json" ] && pass "adapter-error-writes-no-chunk" || bad "adapter-error-writes-no-chunk"

reset_shims
sed 's/ok$/bounce/; s/$/\r/' "$SUITE/corpus.tsv" > "$SUITE/corpus-crlf.tsv"
run_arm "$SUITE/outK" "$SUITE/corpus-crlf.tsv" 1/1 judge-only >/dev/null 2>&1
check "crlf-corpus-keeps-the-judge-verdict" "$(python3 -I -c 'import json,sys; print([r["flagged"] for r in json.load(open(sys.argv[1]))["rows"] if r["id"]=="r1"][0])' "$SUITE/outK/chunk-1-of-1.judge-only.json")" "True"

reset_shims
setshim f1 judge '{"flagged":true,"paid":0,"findings":null}'
run_arm "$SUITE/outL" "$SUITE/corpus.tsv" 1/1 judge-only >/dev/null 2>&1
check "judge-adapter-null-findings-accepted" "$?" "0"

reset_shims
setverify "$H1" skip
out="$(full_eval "$SUITE/outM" "$SUITE/corpus.tsv")"
check "verify-skip-counts-as-unread" "$(field "$SUITE/outM/report.json" unread_ids)" '["r1"]'
reset_shims
setverify "$HF1" fail; setverify "$HU" skip
setshim f2 rubric '{"findings":[{"sev":"crit","class":"E1","path":"p"}],"paid":0}'
setshim f3 rubric '{"findings":[{"sev":"crit","class":"E3","path":"p"}],"paid":0}'
out="$(full_eval "$SUITE/outN" "$SUITE/corpus13.tsv")"
check "verify-skip-13-counted-unread" "$(field "$SUITE/outN/report.json" unread)" "13"
lacks "verify-skip-refuses-acceptance-pass" "$out" "acceptance: pass"

check "zero-live-calls" "$(cat "$SUITE/tripwire.log" 2>/dev/null | wc -l | tr -d ' ')" "0"

printf '%s passed, %s failed\n' "$P" "$FAILN"
[ "$FAILN" -eq 0 ]
