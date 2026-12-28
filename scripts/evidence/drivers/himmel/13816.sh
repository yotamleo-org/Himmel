#!/usr/bin/env bash
# evidence: the honesty lint refuses a new shell test with no Tests: line and says what to add, and passes its twin that names the file under test; the prompt a panel reviewer gets asks whether a new test's fault could come back, for each of three model families
# verify: feature
# mutate: scripts/lint/honesty-canfail.mjs::if (header) report(isNew && !grace, header);
# not-shown: the lint job on GitHub and the broken-file runs, which only print and need a sandbox inside the sandbox; no model is called, so what a reviewer does with the question is not shown; the builder texts are not run; the Claude floor reviewer does not carry the question (https://docs.github.com/actions/reference/runners/github-hosted-runners)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13816.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/t" "$w/scripts/lint" "$w/scripts/lanes" || fail "fixture folders"
cp "$src/scripts/lint/honesty-canfail.mjs" "$w/scripts/lint/" 2>/dev/null || fail "no can-fail check at this ref, so a useless new test is not refused"
cp "$src/scripts/lanes/skill-cost.mjs" "$w/scripts/lanes/" || fail "no helper"
# shellcheck disable=SC2016 # written into the fixture as it stands
printf 'greet() { echo "hello $1"; }\n' > "$w/tool.sh"
git init -q "$w" || fail "git init"
git -C "$w" add -A || fail "git add"
git -C "$w" -c user.name=ev -c user.email=ev -c commit.gpgsign=false commit -q -m base || fail "base commit"
printf 'echo "PASS x"\n' > "$w/t/test-useless.sh"
# shellcheck disable=SC2016 # written into the fixture as it stands
printf '# Tests: tool.sh\nout=$(bash tool.sh bob)\n[ -z "$out" ] || { echo "FAIL"; exit 1; }\n' > "$w/t/test-good.sh"

gate() { (cd "$w" && HONESTY_BASE=HEAD node scripts/lint/honesty-canfail.mjs --files "$1" 2>&1); }

echo "1. honesty-canfail.mjs --files t/test-useless.sh"
out="$(gate t/test-useless.sh)"; rc=$?
printf '%s\n' "$out"
echo "   exit $rc"
[ "$rc" -eq 1 ] || fail "a new test with no Tests: line was not refused"
printf '%s\n' "$out" | grep -qF 'has no "# Tests: <path>" line' || fail "the refusal does not say what to add"

echo "2. honesty-canfail.mjs --files t/test-good.sh"
out="$(gate t/test-good.sh)"; rc=$?
printf '%s\n' "$out"
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the twin that names its file was refused"

echo "3. critic-first-pass.sh --print-prompt"
asked="- Could this new test's fault come back after this PR, and would anything else catch it? If it only confirms the change it came with, it is a one-off: ask for it to be removed and its result named in the PR text."
diff='diff --git a/foo.sh b/foo.sh
--- a/foo.sh
+++ b/foo.sh
@@ -1 +1,2 @@
 line
+another line'

for model in gpt-5.5 claude-opus-4-8 qwen/qwen3-coder-480b; do
    printf '%s' "$diff" | CRITIC_KNOWN_FINDINGS=0 HIMMEL_FLOW_RUNS_LEDGER="$w/flow.jsonl" CR_LEDGER="$w/ledger.jsonl" \
        bash scripts/cr/critic-first-pass.sh --model "$model" --print-prompt > "$w/prompt" 2> "$w/err" || fail "no prompt for $model"
    grep -qxF -- "$asked" "$w/prompt" || fail "the prompt for $model does not ask the one-off question"
    next="$(grep -xF -A1 -- "$asked" "$w/prompt" | tail -n 1)"
    case "$next" in
        "- DO NOT INVENT FINDINGS."*) ;;
        *) fail "the rule after the question is gone from the prompt for $model" ;;
    esac
    echo "$model: the prompt asks the question and keeps the rule after it"
done

echo "EVIDENCE-CLAIM holds"
