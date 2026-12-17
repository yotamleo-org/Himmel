#!/usr/bin/env bash
# evidence: luna-index-hygiene.sh --ignores-only --apply on a scratch config adds the five search ignore lines once, writes no membership key, and a second run adds nothing
# not-shown: a run against the live qmd config or a live index, which the live-path refusal rows of the hygiene suite cover
# not-shown: the dry-run preview and the default membership run, covered by scripts/luna/test-luna-index-hygiene.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
# shellcheck disable=SC1091
. "$src/scripts/lib/prim.sh" || fail "setup: prim.sh"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/vault/notes" "$w/home"
export HOME="$w/home" XDG_CONFIG_HOME="$w/home/.config" XDG_CACHE_HOME="$w/home/.cache"
unset QMD_CONFIG_DIR INDEX_NAME LUNA_HYGIENE_LIVE
: > "$w/maintenance.marker"
export QMD_MAINTENANCE_MARKER="$w/maintenance.marker"

cfg="$w/scratch.yml"
cat > "$cfg" <<EOF
collections:
  luna:
    path: $w/vault
    pattern: "**/*.md"
    ignore:
      - "chats/**"
EOF

run() { bash "$src/scripts/luna/luna-index-hygiene.sh" --vault "$w/vault" --qmd-config "$cfg" --ignores-only --apply 2>&1; }

out="$(run)" || { echo "$out"; fail "--ignores-only --apply did not run"; }
echo "$out"
ignore_count="$(grep -c '^      - ' "$cfg")"
echo "ignore lines after the first run: $ignore_count"
[ "$ignore_count" = 5 ] || fail "expected five ignore lines, found $ignore_count"
grep -q -E 'membership_mode|curated_(allow|deny)_prefixes' "$cfg" && fail "a membership key was written"
cp "$cfg" "$w/once.yml"
out="$(run)" || fail "the second run failed"
cmp -s "$cfg" "$w/once.yml" || fail "the second run changed the config"
echo "EVIDENCE-CLAIM holds"
