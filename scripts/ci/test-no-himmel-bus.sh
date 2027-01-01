#!/usr/bin/env bash
# selector: tree-scan
# test-no-himmel-bus.sh — the himmel-bus plugin is gone, and no tracked file names it outside history, the readers of old transcripts and its removal.
# Usage: bash scripts/ci/test-no-himmel-bus.sh   (POSIX bash 3.2)
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)" || exit 1
cd "$ROOT" || exit 1

HISTORY='docs/release/*
docs/migration/*
docs/decisions/*
scripts/evidence/drivers/*
scripts/eval/*/results/*
scripts/eval/*/tasks/*
scripts/eval/prose-ablation/*
scripts/eval/qmd-quality/golden/*
*/fixtures/*
*/testdata/*
*-fixtures/*'
READERS='scripts/config-ui/agui/journal-mapper.ts
scripts/config-ui/tests/agui-journal-mapper.test.ts
scripts/config-ui/tests/tool-health*.test.ts
scripts/eval/README.md
scripts/eval/friction/friction.py
scripts/eval/lone-comm-count.py
scripts/eval/review-panel/test-review-panel-b.sh
scripts/eval/test-handover-cost.sh
scripts/eval/test-lone-comm-count.sh
scripts/eval/worker-digest/test-worker-digest.sh'
REMOVAL='docs/setup/updating.md
scripts/install/optional-tools.json
scripts/machine-setup/README.md
scripts/machine-setup/remove-retired-plugin.sh
scripts/machine-setup/test-remove-retired-plugin.sh
scripts/ci/test-no-himmel-bus.sh'

fails=0
fail() { echo "FAIL: $1"; fails=$((fails + 1)); }

set -f
skip=()
while IFS= read -r p; do
    [ -n "$(git ls-files -- "$p" | head -n 1)" ] || fail "the pattern $p matches no tracked file; take it out"
    skip+=(":(exclude)$p")
done <<EOF
$HISTORY
$READERS
$REMOVAL
EOF

[ -z "$(git ls-files -- marketplace/plugins/himmel-bus)" ] || fail "marketplace/plugins/himmel-bus is tracked"
hits="$(git grep -nI \( -e 'himmel-bus' --or -e 'HIMMEL_BUS_' --or -e 'chief-bus-exec' \) --and --not -e 'test-no-himmel-bus\.sh' -- . "${skip[@]}")"; rc=$?
case "$rc" in
    0) fail "these lines still name the message bus:"; printf '%s\n' "$hits" | cut -c1-200 ;;
    1) ;;
    *) fail "git grep failed (rc $rc)" ;;
esac

[ "$fails" -eq 0 ] || exit 1
echo "ok: nothing names the message bus"
