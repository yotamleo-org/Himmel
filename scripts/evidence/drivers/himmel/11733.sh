#!/usr/bin/env bash
# evidence: A Codex hook smoke run passes only when the witness of that same run names a project hook that fired; no witness, another run's witness, an unknown hook name, a removed hooks file or an untrusted folder exits non-zero and says which.
# not-shown: a real billed codex exec turn, so it is unverified that codex exec honours the one-run folder trust override; the hook contract is at https://developers.openai.com/codex/hooks
# verify: fix
# mutate: scripts/codex/hook-smoke-demo.sh::CX_XF=$((CX_XF + 1))
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/codex/test-hook-smoke-demo.sh ] || fail "no suite at this ref"
: "${TMPDIR:?}"

out="$(bash scripts/codex/test-hook-smoke-demo.sh 2>&1)" || fail "the suite is red"

for row in \
    "a codex run where a hook fired is a PASS naming that hook" \
    "a clean codex run passes on its hook witness" \
    "codex-untrusted says which" \
    "codex-foreignwitness says which" \
    "codex-unknownhook says which" \
    "a script named only in hooks.json text is not a pass" \
    "a codex run where no hook fired exits non-zero" \
    "a clone without .codex/hooks.json exits non-zero" \
    "the run stops before the scratch path is used"
do
    grep -q -x -F "  ok: $row" <<<"$out" || fail "not shown: $row"
    echo "ok: $row"
done
echo "EVIDENCE-CLAIM holds"
