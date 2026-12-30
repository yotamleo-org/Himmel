#!/usr/bin/env bash
# hud-drift: fail when the vendored claude-hud tree diverges from its recorded
# pin. himmel-contributor-only (gated by .himmel-dev). Default verify: recompute the upstream-derived-subtree hash and compare to `vendored_tree_hash` in VENDORED.md (drift prints the offending paths + the pin-bump command); `--write` recomputes and records it (pin bump / first vendor). rc: 0 pass | 1 drift | 2 cannot-evaluate (fail-closed). Hash scope: every git-tracked file under the vendored dir except the himmel-owned VENDORED.md, VENDORED.manifest, .gitignore, config/**; bash 3.2-safe.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "${1:-}" = "--staged" ]; then
    shift
    if _staged_names=$(git -c core.quotePath=false diff --cached --name-only --no-renames) \
        && [ -n "$_staged_names" ] && ! grep -Eq '^"|^(\.himmel-dev$|scripts/guardrails/lib\.sh$|marketplace/plugins/claude-hud/|scripts/statusline/check-hud-drift\.sh$)' <<< "$_staged_names"; then
        exit 0
    fi
fi

HUD_REL="marketplace/plugins/claude-hud"
OWNED_RE='^(VENDORED\.md$|VENDORED\.manifest$|\.gitignore$|config/)'

# shellcheck disable=SC1091
if ! . "$SCRIPT_DIR/../guardrails/lib.sh" 2>/dev/null; then
    echo "→ hud-drift: cannot source guardrails/lib.sh — fail-closed" >&2; exit 2
fi
rc=0; is_himmel_dev_repo || rc=$?
[ "$rc" -eq 2 ] && { echo "→ hud-drift: cannot resolve repo root — fail-closed" >&2; exit 2; }
[ "$rc" -eq 1 ] && exit 0
if [ "${HUD_DRIFT_OK:-0}" = "1" ]; then
    echo "→ hud-drift: HUD_DRIFT_OK=1 — skipping (verify the vendored tree manually)" >&2; exit 0
fi

top=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "→ hud-drift: cannot resolve repo root — fail-closed" >&2; exit 2; }
HUD_DIR="$top/$HUD_REL"
VENDORED_MD="$HUD_DIR/VENDORED.md"
MANIFEST="$HUD_DIR/VENDORED.manifest"
[ -d "$HUD_DIR" ] || { echo "→ hud-drift: $HUD_REL missing in a .himmel-dev checkout — fail-closed" >&2; exit 2; }
[ -f "$VENDORED_MD" ] || { echo "→ hud-drift: $HUD_REL/VENDORED.md missing — fail-closed" >&2; exit 2; }

sha256_stdin() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum | awk '{print $1}'
    else shasum -a 256 | awk '{print $1}'
    fi
}

files=$(git -C "$top" ls-files -- "$HUD_REL" \
    | sed "s|^$HUD_REL/||" \
    | grep -vE "$OWNED_RE" \
    | LC_ALL=C sort) || true
if [ -z "$files" ]; then
    echo "→ hud-drift: no upstream-derived files tracked under $HUD_REL — fail-closed" >&2; exit 2
fi

computed="" ; missing="" ; present=()
while IFS= read -r f; do
    if [ ! -f "$HUD_DIR/$f" ]; then
        missing="${missing}     MISSING  ${f}"$'\n'
        continue
    fi
    present[${#present[@]}]="$f"
done <<EOF
$files
EOF

if [ "${#present[@]}" -gt 0 ]; then
    hashes=$(printf '%s\0' "${present[@]/#/$HUD_REL/}" | xargs -0 git -C "$top" hash-object --) \
        || { echo "→ hud-drift: hash-object failed — fail-closed" >&2; exit 2; }
    i=0
    while IFS= read -r h; do
        computed="${computed}${h}  ${present[$i]}"$'\n'
        i=$((i + 1))
    done <<EOF
$hashes
EOF
    [ "$i" -eq "${#present[@]}" ] || { echo "→ hud-drift: hash-object answered $i of ${#present[@]} files — fail-closed" >&2; exit 2; }
fi

agg=$(printf '%s' "$computed" | sha256_stdin) \
    || { echo "→ hud-drift: sha256 tool unavailable — fail-closed" >&2; exit 2; }

if [ "${1:-}" = "--write" ]; then
    if [ -n "$missing" ]; then
        echo "⛔ hud-drift: refusing --write, tracked vendored files missing on disk:" >&2
        printf '%s' "$missing" >&2
        exit 1
    fi
    if ! grep -q '^vendored_tree_hash:' "$VENDORED_MD"; then
        echo "→ hud-drift: VENDORED.md has no vendored_tree_hash: line to record into — fail-closed" >&2
        exit 2
    fi
    printf '%s' "$computed" > "$MANIFEST" \
        || { echo "→ hud-drift: manifest write failed — fail-closed" >&2; exit 2; }
    tmp="$VENDORED_MD.tmp.$$"
    sed "s|^vendored_tree_hash:.*|vendored_tree_hash:   $agg  # sha256 over VENDORED.manifest|" \
        "$VENDORED_MD" > "$tmp" || { rm -f "$tmp"; echo "→ hud-drift: sed rewrite failed — fail-closed" >&2; exit 2; }
    mv "$tmp" "$VENDORED_MD" \
        || { rm -f "$tmp"; echo "→ hud-drift: mv rewrite failed — fail-closed" >&2; exit 2; }
    grep -q "^vendored_tree_hash:   $agg" "$VENDORED_MD" \
        || { echo "→ hud-drift: pin not recorded after rewrite — fail-closed" >&2; exit 2; }
    echo "→ hud-drift: recorded vendored_tree_hash=$agg (+ $(printf '%s' "$computed" | grep -c .) files in VENDORED.manifest)"
    echo "  Commit $HUD_REL/VENDORED.md + $HUD_REL/VENDORED.manifest with the pin bump."
    exit 0
fi

recorded=$(grep -m1 '^vendored_tree_hash:' "$VENDORED_MD" | awk '{print $2}') || true
[ -n "$recorded" ] || { echo "→ hud-drift: vendored_tree_hash line missing or empty in VENDORED.md — fail-closed" >&2; exit 2; }

if ! printf '%s' "$recorded" | grep -qE '^[0-9a-f]{64}$'; then
    echo "⛔ hud-drift: vendored_tree_hash is unset ($recorded)." >&2
    echo "   Record the pin:  bash scripts/statusline/check-hud-drift.sh --write" >&2
    exit 1
fi

if [ "$agg" = "$recorded" ] && [ -z "$missing" ]; then
    exit 0
fi

echo "⛔ hud-drift: vendored claude-hud tree diverges from the recorded pin." >&2
[ -n "$missing" ] && printf '%s' "$missing" >&2
if [ -f "$MANIFEST" ]; then
    tmp_new="$(mktemp)"
    printf '%s' "$computed" > "$tmp_new"
    echo "   offending paths (vs VENDORED.manifest):" >&2
    diff "$MANIFEST" "$tmp_new" | sed -n -E 's/^< [0-9a-f]{40,64}  /     pinned   /p; s/^> [0-9a-f]{40,64}  /     on-disk  /p' | LC_ALL=C sort -u -k2 >&2 || true
    rm -f "$tmp_new"
else
    echo "   (VENDORED.manifest missing — cannot list offending paths)" >&2
fi
cat >&2 <<EOF
   If this is an INTENTIONAL pin bump / re-vendor:
     bash scripts/statusline/check-hud-drift.sh --write   # then commit VENDORED.md + VENDORED.manifest
   Otherwise restore the file(s) to the pinned content (see VENDORED.md).
   Bypass (rare):  HUD_DRIFT_OK=1 git commit ...  (per-session env, not a prefix).
EOF
exit 1
