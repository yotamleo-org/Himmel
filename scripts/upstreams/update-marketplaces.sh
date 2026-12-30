#!/usr/bin/env bash
# update-marketplaces.sh — re-sync the installed Claude Code marketplaces that
# NOTHING else updates.
#

set -uo pipefail

CLAUDE_BIN="${HIMMEL_UPDATE_CLAUDE_BIN:-claude}"

_user_home() {
    printf '%s' "${HOME:-/tmp}"
}

KNOWN_MKTS="${DRIFT_KNOWN_MARKETPLACES:-${CLAUDE_CONFIG_DIR:-$(_user_home)/.claude}/plugins/known_marketplaces.json}"

mode="apply"
only_names=""
case "${1:-}" in
    --check|--dry-run) mode="check"; shift ;;
esac
while [ $# -gt 0 ]; do
    case "$1" in
        -*)
            echo "usage: bash scripts/upstreams/update-marketplaces.sh [--check] [name ...]" >&2
            exit 2
            ;;
        *) only_names="$only_names
$1" ;;
    esac
    shift
done

# An update from v1.1.2 or older goes on with its own steps after the pull, and those leave
# himmel's plugin copies at the old version. This call shape is theirs; newer updates set the results file.
if [ "$mode" = apply ] && [ -z "$only_names" ] && [ -n "${HIMMEL_UPDATE_CLAUDE_BIN:-}" ] \
    && [ -z "${HIMMEL_UPDATE_MKT_RESULTS+x}" ] && [ -z "${DRIFT_KNOWN_MARKETPLACES:-}" ]; then
    bash "$(dirname "${BASH_SOURCE[0]}")/../himmel-update.sh" --only plugin-refresh </dev/null \
        || echo "update-marketplaces: himmel's own plugins were not all refreshed (see above); run the update once more." >&2
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "update-marketplaces: python3 not available — cannot parse known_marketplaces.json." >&2
    exit 2
fi

if [ ! -f "$KNOWN_MKTS" ]; then
    echo "update-marketplaces: CANNOT RUN — no known_marketplaces.json at $KNOWN_MKTS; the installed marketplaces were NOT checked." >&2
    exit 2
fi

rows="$(python3 - "$KNOWN_MKTS" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding='utf-8'))
# A registry that parses but is not a name->entry mapping (a top-level list, a
# scalar) is MALFORMED, not empty. Raising routes it to rc 2 — silently
# yielding zero rows would report "nothing to update" on a broken file, which
# is the one thing this script must never do.
if not isinstance(data, dict):
    raise ValueError('known_marketplaces.json is not an object')
mkts = data.get('marketplaces', data)
if not isinstance(mkts, dict):
    raise ValueError('known_marketplaces.json "marketplaces" is not an object')
for name, info in sorted(mkts.items()):
    # A non-object ENTRY is malformed for the same reason a non-object
    # top-level doc is: silently skipping it would let a
    # corrupted registry report a clean run for the very rows it corrupted.
    # Raise -> rc 2, consistent with the shape checks above.
    if not isinstance(info, dict):
        raise ValueError('known_marketplaces.json entry %r is not an object' % (name,))
    if name == 'himmel':
        continue
    # autoUpdate decides whether this row is ours to sweep, so a malformed value
    # must not be guessed at. The string "false" is TRUTHY in Python, so a
    # quoted boolean would silently mark the row auto-updating and drop it from
    # the sweep while the run still reported success. Same fail-loud rule as the
    # shape checks above -- rc 2, never a partial clean.
    auto = info.get('autoUpdate')
    if auto is not None and not isinstance(auto, bool):
        raise ValueError('known_marketplaces.json entry %r has a non-boolean autoUpdate: %r' % (name, auto))
    if auto:
        continue
    print(name)
PY
)" || {
    echo "update-marketplaces: could not parse $KNOWN_MKTS (python3 error) — refusing to report a clean run." >&2
    exit 2
}

if [ -n "$only_names" ] && [ -n "$rows" ]; then
    rows="$(printf '%s\n' "$rows" | grep -Fxf <(printf '%s\n' "$only_names" | sed '/^$/d') || true)"
fi

if [ -z "$rows" ]; then
    echo "update-marketplaces: no manual-tier marketplaces installed — nothing to update."
    exit 0
fi

_strip_cr() { printf '%s' "${1%$'\r'}"; }

if [ "$mode" = "check" ]; then
    echo "update-marketplaces: would update (manual-tier, autoUpdate off):"
    while IFS= read -r name; do
        name="$(_strip_cr "$name")"
        [ -n "$name" ] || continue
        echo "    $name"
    done <<EOF
$rows
EOF
    exit 0
fi

if ! command -v "$CLAUDE_BIN" >/dev/null 2>&1; then
    echo "update-marketplaces: claude CLI not on PATH ($CLAUDE_BIN) — cannot update." >&2
    exit 2
fi

updated=""
failed=""
while IFS= read -r name; do
    name="$(_strip_cr "$name")"
    [ -n "$name" ] || continue
    echo "    ==> claude plugin marketplace update $name"
    if "$CLAUDE_BIN" plugin marketplace update "$name" </dev/null; then
        updated="$updated $name"
        [ -z "${HIMMEL_UPDATE_MKT_RESULTS:-}" ] || printf '%s ok\n' "$name" >> "$HIMMEL_UPDATE_MKT_RESULTS"
    else
        failed="$failed $name"
        [ -z "${HIMMEL_UPDATE_MKT_RESULTS:-}" ] || printf '%s failed\n' "$name" >> "$HIMMEL_UPDATE_MKT_RESULTS"
    fi
done <<EOF
$rows
EOF

echo ""
echo "update-marketplaces: updated:${updated:- none}"
if [ -n "$failed" ]; then
    echo "update-marketplaces: FAILED:${failed} — re-run per name: $CLAUDE_BIN plugin marketplace update <name>" >&2
    exit 1
fi
exit 0
