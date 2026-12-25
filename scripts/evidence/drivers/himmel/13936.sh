#!/usr/bin/env bash
# evidence: a critic-policy row whose git answers 65 s late still passes, past the old 60 s limit and within the new one (https://bun.sh/docs/cli/test)
# verify: fix
# mutate: scripts/handover/chief-kit/critic-policy.test.ts::setDefaultTimeout(T)
# tools: bun
# not-shown: the spec-sign, go-answer and model-replay suites, and a really loaded computer; a late git stands in for its delay against the bun test limit (https://bun.sh/docs/cli/test)
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-13936.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

real="$(command -v git)" || { echo "EVIDENCE-CLAIM fails: no git"; exit 1; }
mkdir "$w/bin"
cat >"$w/bin/git" <<EOF
#!/bin/sh
if mkdir "$w/late" 2>/dev/null; then sleep 65; fi
exec "$real" "\$@"
EOF
chmod +x "$w/bin/git"

cd scripts/handover/chief-kit || { echo "EVIDENCE-CLAIM fails: no suite folder"; exit 1; }
echo "one row of critic-policy.test.ts; the first git call answers after 65 s"
PATH="$w/bin:$PATH" bun test ./critic-policy.test.ts -t '^requested_round_exact_next$' >"$w/out" 2>&1
rc=$?
grep -E '^\(pass\)|^\(fail\)|timed out| pass$| fail$' "$w/out" | sed -E 's/ \[[0-9.]+m?s\]$//'

if [ "$rc" -eq 0 ] && [ -d "$w/late" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the row did not pass with a late git"
exit 1
