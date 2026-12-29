#!/usr/bin/env bash
# evidence: Codex defaults to a 90 percent ceiling, six-hour freshness and warning on unknown. Neither Antigravity pool allows unknown.
# verify: feature
# mutate: controlplane/internal/quota/defaults.json::"codex": {"ceiling":90, "age":21600, "use":true},
set -uo pipefail
# not-shown: Admission, reservation ownership and recovery, which only the Go suite under https://go.dev/doc/articles/race_detector exercises.

cd "${EVIDENCE_REPO:-.}" || exit 2
if jq -e '
    .codex == {"ceiling":90, "age":21600, "use":true} and
    all(."antigravity-gemini", ."antigravity-third-party";
        .ceiling == 98 and .age == 60 and (.use | not))
' controlplane/internal/quota/defaults.json >/dev/null; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: missing or incorrect quota bank defaults"
    exit 1
fi
