#!/usr/bin/env bash
# verify: feature
# evidence: the memory core ships its sources and a rules table naming the required keys, hand-off states, five note kinds and transitions; Go behaviour is not run here.
# mutate: controlplane/internal/memory/lint_rules.json::"kinds": ["fact", "convention", "quirk", "preference", "lesson"],
# not-shown: the Go tests under the race detector (https://go.dev/doc/articles/race_detector), which scripts/himmel/test-memory-core.sh runs.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
m=controlplane/internal/memory
for f in scan.go frontmatter.go lint.go rules.go handoff.go render.go memcore/main.go lint_rules.json; do
    [ -f "$m/$f" ] || fail "there is no $m/$f"
    echo "present $m/$f"
done

for entry in \
    '"required": ["kind"]' \
    '"states": {"creating": [' \
    '"kinds": ["fact", "convention", "quirk", "preference", "lesson"]' \
    '"transitions": {"none": ['; do
    grep -qF -- "$entry" "$m/lint_rules.json" || fail "the rules table has no entry $entry"
    echo "rules table has $entry"
done
grep -qF 'go:embed lint_rules.json' "$m/rules.go" || fail "the rules table is not embedded"
echo "EVIDENCE-CLAIM holds"
