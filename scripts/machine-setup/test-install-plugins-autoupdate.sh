#!/usr/bin/env bash
# test-install-plugins-autoupdate.sh — hermetic test for the
# marketplace auto-update patch in scripts/machine-setup/install-plugins.sh.
#
# Stubs the `claude` CLI on PATH (marketplace add / install no-op; `plugin list`
# reports the enabled specs so the verify step passes), seeds a scope settings
# file as `marketplace add` would have written it, runs the REAL script
# (--scope local from a temp cwd), and asserts the patch:
#   1. flagged + registered marketplace → autoUpdate:true added
#   2. unflagged marketplace            → left untouched (no autoUpdate)
#   3. flagged but NOT registered       → skipped (no orphan entry created)
#   4. unrelated keys                   → preserved
#   5. re-run                           → idempotent (stays true, exit 0)
#   6. link pre-planted at the OLD predictable temp path
#      ("$SF.autoupdate.tmp") → not written through; patch still lands.
#
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel)
script="$repo_root/scripts/machine-setup/install-plugins.sh"
[ -f "$script" ] || { echo "FAIL: $script not found" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; echo "$(basename "$0"): SKIPPED — 0 cases ran (jq not on PATH)"; exit 0; }

FAILED=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HIMMEL_PROVENANCE_DIR="$TMP/provenance"

fail() { echo "FAIL: $1"; FAILED=$((FAILED + 1)); }

file_id() {
  stat -c '%d:%i' "$1" 2>/dev/null || stat -f '%d:%i' "$1" 2>/dev/null || true
}
plant_attack_link() {
  local link="$1" target="$2" li ti
  rm -f "$link"
  if ln -s "$target" "$link" 2>/dev/null && [ -L "$link" ]; then return 0; fi
  rm -f "$link"
  if command -v cygpath >/dev/null 2>&1; then
    MSYS_NO_PATHCONV=1 cmd.exe /c mklink /H "$(cygpath -w "$link")" "$(cygpath -w "$target")" >/dev/null 2>&1 || true
    li="$(file_id "$link")"; ti="$(file_id "$target")"
    if [ -n "$li" ] && [ "$li" = "$ti" ]; then return 0; fi
    rm -f "$link"
  fi
  ln "$target" "$link" 2>/dev/null || true
  li="$(file_id "$link")"; ti="$(file_id "$target")"
  if [ -n "$li" ] && [ "$li" = "$ti" ]; then return 0; fi
  echo "FATAL: plant_attack_link: could not plant an attack link at '$link' -- cannot exercise the HIMMEL-2324 case in this environment" >&2
  exit 1
}

STUB_DIR="$TMP/bin"
mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/claude" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "list" ]; then
  printf '  %s\n' "good@flagged" "good@unflagged"
fi
if [ "${1:-}" = "plugin" ] && [ "${2:-}" = "marketplace" ] && [ "${3:-}" = "add" ]; then
  f="$PWD/.claude/settings.local.json" n="${4##*/}"
  case "$n" in flagged|unflagged) ;; *) exit 0 ;; esac
  [ -f "$f" ] || exit 0
  jq --arg n "$n" --arg r "$4" '.extraKnownMarketplaces[$n] //= {source: {source: "github", repo: $r}}' "$f" >"$f.stub" 2>/dev/null \
    && mv "$f.stub" "$f"
  rm -f "$f.stub"
fi
exit 0
STUB
chmod +x "$STUB_DIR/claude"

TEMPLATE="$TMP/settings-template.json"
cat > "$TEMPLATE" <<'JSON'
{
  "enabledPlugins": { "good@flagged": true, "good@unflagged": true },
  "extraKnownMarketplaces": {
    "flagged":   { "source": { "source": "github", "repo": "a/flagged" }, "autoUpdate": true },
    "unflagged": { "source": { "source": "github", "repo": "a/unflagged" } },
    "ghost":     { "source": { "source": "github", "repo": "a/ghost" }, "autoUpdate": true }
  }
}
JSON

WORK="$TMP/work"
mkdir -p "$WORK/.claude"
SF="$WORK/.claude/settings.local.json"
cat > "$SF" <<'JSON'
{
  "theme": "dark"
}
JSON

( cd "$WORK" && PATH="$STUB_DIR:$PATH" bash "$script" --scope local --template "$TEMPLATE" ) \
  >/dev/null 2>&1 || fail "first run exited non-zero"

[ "$(jq -r '.extraKnownMarketplaces.flagged.autoUpdate' "$SF")" = "true" ] \
  || fail "flagged marketplace not patched"
[ "$(jq -r '.extraKnownMarketplaces.unflagged.autoUpdate // "absent"' "$SF")" = "absent" ] \
  || fail "unflagged marketplace wrongly patched"
[ "$(jq -r '.extraKnownMarketplaces | has("ghost")' "$SF")" = "false" ] \
  || fail "ghost (unregistered) entry wrongly created"
[ "$(jq -r '.theme' "$SF")" = "dark" ] \
  || fail "unrelated keys not preserved"
[ "$(jq -r '.extraKnownMarketplaces.flagged.source.repo' "$SF")" = "a/flagged" ] \
  || fail "flagged.source sub-object not preserved through the patch"
[ "$FAILED" -eq 0 ] && echo "ok: flagged patched, unflagged + ghost skipped, keys + source preserved"

( cd "$WORK" && PATH="$STUB_DIR:$PATH" bash "$script" --scope local --template "$TEMPLATE" ) \
  >/dev/null 2>&1 || fail "second run (idempotency) exited non-zero"
[ "$(jq -r '.extraKnownMarketplaces.flagged.autoUpdate' "$SF")" = "true" ] \
  || fail "idempotent re-run lost autoUpdate"
[ "$FAILED" -eq 0 ] && echo "ok: idempotent re-run"

BAD='{ this is not valid json'
printf '%s' "$BAD" > "$SF"
( cd "$WORK" && PATH="$STUB_DIR:$PATH" bash "$script" --scope local --template "$TEMPLATE" ) \
  >/dev/null 2>&1 || fail "invalid-JSON run exited non-zero"
[ "$(cat "$SF")" = "$BAD" ] || fail "invalid-JSON settings file was modified"
[ "$FAILED" -eq 0 ] && echo "ok: invalid-JSON settings left untouched"

rm -f "$SF"
( cd "$WORK" && PATH="$STUB_DIR:$PATH" bash "$script" --scope local --template "$TEMPLATE" ) \
  >/dev/null 2>&1 || fail "missing-file run exited non-zero"
[ ! -f "$SF" ] || fail "missing settings file was created"
[ "$FAILED" -eq 0 ] && echo "ok: missing settings file stays absent"

cat > "$SF" <<'JSON'
{
  "extraKnownMarketplaces": {
    "flagged": { "source": { "source": "github", "repo": "a/flagged" }, "autoUpdate": false }
  }
}
JSON
PRE_OP="$(jq -c '.extraKnownMarketplaces.flagged' "$SF")"
( cd "$WORK" && PATH="$STUB_DIR:$PATH" bash "$script" --scope local --template "$TEMPLATE" ) \
  >/dev/null 2>&1 || fail "operator-entry run exited non-zero"
[ "$(jq -c '.extraKnownMarketplaces.flagged' "$SF")" = "$PRE_OP" ] \
  || fail "the operator's pre-existing flagged entry was changed"
[ "$(jq -r '.extraKnownMarketplaces.unflagged.source.repo' "$SF")" = "a/unflagged" ] \
  || fail "the run did not register unflagged beside the operator entry"
[ "$FAILED" -eq 0 ] && echo "ok: an operator's pre-existing entry is left as it was"

cat > "$SF" <<'JSON'
{}
JSON
CANARY="$TMP/canary.txt"
printf 'CANARY-UNCHANGED\n' > "$CANARY"
plant_attack_link "$SF.autoupdate.tmp" "$CANARY"
( cd "$WORK" && PATH="$STUB_DIR:$PATH" bash "$script" --scope local --template "$TEMPLATE" ) \
  >/dev/null 2>&1 || fail "HIMMEL-2324 run exited non-zero"
[ "$(cat "$CANARY")" = "CANARY-UNCHANGED" ] || fail "write landed through the predictable temp path onto the canary file"
[ -f "$SF" ] || fail "settings file missing after patch"
[ ! -L "$SF" ] || fail "settings file ended up as a symlink"
[ "$(jq -r '.extraKnownMarketplaces.flagged.autoUpdate' "$SF")" = "true" ] \
  || fail "intended autoUpdate patch did not land"
[ "$FAILED" -eq 0 ] && echo "ok: HIMMEL-2324 — pre-planted link at the predictable temp path is not written through"

EXCL_DIR="$TMP/exclusivity"
mkdir -p "$EXCL_DIR"
EXCL_FIRST="$(mktemp "$EXCL_DIR/settings.json.autoupdate.XXXXXX")" || fail "exclusivity: first mktemp call failed"
EXCL_SECOND="$(mktemp "$EXCL_DIR/settings.json.autoupdate.XXXXXX")" || fail "exclusivity: second mktemp call failed"
[ "$EXCL_FIRST" != "$EXCL_SECOND" ] || fail "exclusivity: mktemp returned the SAME path twice — not exclusive"
if [ ! -f "$EXCL_FIRST" ] || [ ! -f "$EXCL_SECOND" ]; then
  fail "exclusivity: both mktemp paths should exist as real, distinct files"
fi
[ "$FAILED" -eq 0 ] && echo "ok: exclusivity — mktemp never returns/reuses an existing path"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"; exit 0
else
    echo "$FAILED FAILURE(S)"; exit 1
fi
