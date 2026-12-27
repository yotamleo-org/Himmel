#!/usr/bin/env bash
# verify: fix
# mutate: scripts/lint/shell-lint-batch.awk::|| quoted_slash_subst($0)
# evidence: The shell lint flags the text substitution that the Mac's old bash reads differently, and none of the touched checks still carries it (https://github.com/yotamleo-org/Himmel).
# not-shown: the checks under the Mac's own bash; their rows run by hand on a Mac (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lint/test-shell-lint.sh ] || fail "no shell lint suite at this ref"

rows="$(bash scripts/lint/test-shell-lint.sh 2>&1)" || fail "the shell lint suite is red"
for n in 3 4 5 6 7; do
    case "$rows" in *"PASS: bash32 flags the quoted form on line $n"*) echo "lint flags form on line $n" ;; *) fail "the lint passes the form on line $n" ;; esac
done

for f in scripts/guardrails/lesson-write-fence.sh scripts/hooks/block-antigravity-read-fence.sh \
    scripts/state/observe.sh scripts/lib/ticket-status.sh scripts/lib/gh-ci-cache.sh scripts/evidence/record.sh; do
    out="$(bash scripts/lint/shell-lint.sh "$f" 2>&1)"
    [ $? -le 1 ] || fail "the lint did not run on $f"
    case "$out" in *'[bash32]'*) fail "$f still carries the form" ;; esac
    echo "clean: $f"
done

echo "EVIDENCE-CLAIM holds"
