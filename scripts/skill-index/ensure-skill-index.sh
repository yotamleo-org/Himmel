#!/usr/bin/env bash
# skill-index/ensure-skill-index — idempotently build the /skill-find index and register it as the qmd 'skills' collection.
# Never runs `qmd embed`; qmd absent or an empty index dir is a clean skip (rc 0).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../lib/qmd-bin.sh
. "$REPO_ROOT/scripts/lib/qmd-bin.sh"

if ! has_qmd; then
    echo "ensure-skill-index: qmd not resolvable -- skipping (qmd is optional)"
    exit 0
fi

out_dir="${SKILL_INDEX_DIR:-$HOME/.claude/skill-index}"
bash "$SCRIPT_DIR/build-skill-index.sh" --out "$out_dir" || exit $?

first_item=$(find "$out_dir" -maxdepth 1 -name '*.md' 2>/dev/null | head -n 1)
if [ -z "$first_item" ]; then
    echo "ensure-skill-index: no skill items found under $out_dir -- not registering"
    exit 0
fi

collections=$(qmd_cmd collection list) || exit $?
if grep -q '^skills[[:space:]]' < <(printf '%s\n' "$collections"); then
    qmd_cmd update -c skills
else
    qmd_register_collection "$out_dir" skills
fi
