#!/usr/bin/env bash
# Doc-guard: block a new command/skill without its catalog, and a user-facing change without a look at llms.txt.
# himmel-contributor-only (gated by .himmel-dev). pre-commit = staged set;
# --pre-push = push range. rc: 0 pass | 1 violation | 2 cannot-evaluate.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAP="$SCRIPT_DIR/doc-guard-map.tsv"

if [ "${DOC_GUARD_FORCE_ERR:-0}" = "1" ]; then
    echo "→ doc-guard: DOC_GUARD_FORCE_ERR=1 — forced cannot-evaluate" >&2; exit 2
fi
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh"; } 2>/dev/null; then
    echo "→ doc-guard: cannot source guardrails/lib.sh — fail-closed" >&2; exit 2
fi
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/doc-guard-map.sh" ] && . "$SCRIPT_DIR/../lib/doc-guard-map.sh"; } 2>/dev/null; then
    echo "→ doc-guard: cannot source lib/doc-guard-map.sh — fail-closed" >&2; exit 2
fi
rc=0; is_himmel_dev_repo || rc=$?
[ "$rc" -eq 2 ] && { echo "→ doc-guard: cannot resolve repo root — fail-closed" >&2; exit 2; }
[ "$rc" -eq 1 ] && exit 0
if [ "${DOC_GUARD_OK:-0}" = "1" ]; then
    echo "→ doc-guard: DOC_GUARD_OK=1 — skipping (verify catalog manually)" >&2; exit 0
fi
[ -f "$MAP" ] || { echo "→ doc-guard: map file missing — fail-closed" >&2; exit 2; }

mode="${1:-pre-commit}"
if [ "$mode" = "--pre-push" ]; then
    db=$(default_branch)
    cur=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo HEAD)
    if [ "$cur" = "HEAD" ] || is_on_main; then exit 0; fi
    [ "${DOC_GUARD_NO_FETCH:-0}" = "1" ] || git fetch -q origin "$db" 2>/dev/null || true
    base=""
    if git rev-parse --verify --quiet "origin/$db" >/dev/null; then base="origin/$db"
    elif git rev-parse --verify --quiet "$db" >/dev/null; then base="$db"
    elif [ "${DOC_GUARD_NO_FETCH:-0}" = "1" ]; then
        echo "→ doc-guard: no base + NO_FETCH — skipping (verify catalog manually)" >&2; exit 0
    else echo "→ doc-guard: no diff base after fetch — fail-closed" >&2; exit 2; fi
    if ! added=$(git diff --diff-filter=A --name-only "$base...HEAD" 2>/dev/null); then
        echo "→ doc-guard: cannot compute range diff — fail-closed" >&2; exit 2; fi
    touched=$(git diff --name-only "$base...HEAD" 2>/dev/null || true)
else
    added=$(git diff --cached --name-only --diff-filter=A)
    touched=$(git diff --cached --name-only)
fi
[ -z "$touched" ] && exit 0

violations=""
check_rows() {
    local files="$2" looked="${3:-}" re doc hit
    while IFS=$'\t' read -r re doc; do
        [ -f "$doc" ] || continue
        hit=$(grep -m1 -E "$re" <<<"$files") || continue
        grep -qxF "$doc" <<<"$touched" || grep -qxF "$doc: still true" <<<"$looked" ||
            violations="${violations}     ${hit}  →  must also update ${doc}"$'\n'
    done < <(dgm_rows "$MAP" block "$1")
}
check_rows add "$added"
if [ "$mode" = "--pre-push" ]; then
    check_rows modify "$touched" "$(git log --format=%B "$base..HEAD")"
fi

[ -z "$violations" ] && exit 0
cat >&2 <<EOF
⛔ doc-guard: a page that has to keep up with this change was not touched.
$violations
   Fix: update the named doc in this change. For llms.txt: read it against your
   change and repair what is no longer true. Nothing to repair: write the line
       llms.txt: still true
   into a commit message of this change. Bypass for a doc-irrelevant add with  DOC_GUARD_OK=1 git commit ...  (per-session env, not a prefix).
EOF
exit 1
