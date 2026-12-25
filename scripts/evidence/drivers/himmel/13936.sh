#!/usr/bin/env bash
# evidence: a critic-policy row whose git answers 65 s late still passes, past the old 60 s limit and within the new one, and the lowered spec-sign lint count equals the limits that suite raises (https://bun.sh/docs/cli/test)
# verify: fix
# mutate: scripts/lint/landmines/.oxlintrc.json::spec-sign.test.ts": 3
# tools: bun
# not-shown: running the spec-sign, go-answer and model-replay suites, and a really loaded computer; a late git stands in for its delay against the bun test limit (https://bun.sh/docs/cli/test)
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

entry="$(grep -o 'spec-sign\.test\.ts": [0-9]*' scripts/lint/landmines/.oxlintrc.json | grep -o '[0-9]*$')"
limits="$(grep -oE 'testTimeout:|hookTimeout:|^ *\}, [0-9_]+\);' scripts/jira/src/release/spec-sign.test.ts | wc -l | tr -d ' ')"
echo "spec-sign: lint count ${entry:-none}, raised limits in the suite $limits"
if [ "$entry" != "$limits" ]; then
    echo "EVIDENCE-CLAIM fails: the lint count does not match the suite"
    exit 1
fi

cd scripts/handover/chief-kit ||{ echo "EVIDENCE-CLAIM fails: no suite folder"; exit 1; }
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
