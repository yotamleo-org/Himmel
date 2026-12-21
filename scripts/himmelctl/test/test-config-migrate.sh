#!/usr/bin/env bash
# Promise: himmelctl config migrate moves the legacy overlay sources into config.json losslessly: a dry run by default, an
# audited atomic write only with --apply, and a refusal that writes nothing when both sides differ.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$HERE/../bin.js"
# shellcheck source=_hermetic-home.sh
. "$HERE/_hermetic-home.sh"
command -v node >/dev/null 2>&1 || { echo "SKIP - node not installed"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP - jq not installed"; exit 0; }
tmp=$(mktemp -d "${_HPROV_BASE%/}/config-migrate.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got [$2] want [$3])"; fi; }
has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (missing '$2' in: $3)" ;; esac; }
lacks() { case "$3" in *"$2"*) fail "$1 (found '$2' in: $3)" ;; *) pass "$1" ;; esac; }

unset WHISPER_MODEL FIRECRAWL_BASE_URL
mkdir -p "$tmp/home" "$tmp/repo/scripts/lanes" "$tmp/repo/scripts/cr" "$tmp/cache" "$tmp/state"
for d in guardrails lib; do ln -s "$HERE/../../$d" "$tmp/repo/scripts/$d"; done
cfg="$tmp/config.json"
run() {
    HOME="$tmp/home" HIMMELCTL_REPO_ROOT="$tmp/repo" HIMMELCTL_CACHE_DIR="$tmp/cache" HIMMEL_LUNA_CONFIG_PATH="$cfg" \
        HIMMEL_CONFIG_DIR="$tmp" HIMMEL_CONFIG_AUDIT_DIR="$tmp/state" HIMMEL_CONFIG_AUDIT_ENV_FILE="$tmp/no.env" \
        node "$BIN" config migrate "$@" 2>"$tmp/err"
}
sha() { if [ -e "$1" ]; then shasum -a 256 "$1" | cut -d' ' -f1; else echo absent; fi; }

LANES='{"lanes":[{"id":"zz-a","probe":{"kind":"always"}},{"id":"zz-b","probe":{"kind":"never"}}],"profileAllowlist":["zz-a"]}'
printf '%s\n' "$LANES" > "$tmp/cache/lanes.local.json"

out=$(run); rc=$?
eq "dry run is the default: rc" "$rc" "0"
has "dry run names the move" "migrate: $tmp/cache/lanes.local.json -> overlays.lanes" "$out"
has "dry run says so" "dry run only" "$out"
eq "dry run writes nothing" "$(sha "$cfg")" "absent"

out=$(run --apply --dry-run); rc=$?
eq "--apply with --dry-run is refused" "$rc" "2"

out=$(run --apply); rc=$?
eq "apply: rc" "$rc" "0"
eq "apply: overlays.lanes is lossless" "$(jq -cS .overlays.lanes "$cfg")" "$(printf '%s' "$LANES" | jq -cS .)"
eq "apply: legacy file is left in place" "$([ -f "$tmp/cache/lanes.local.json" ] && echo yes)" "yes"

before=$(sha "$cfg")
out=$(run --apply); rc=$?
eq "re-apply: rc" "$rc" "0"
has "re-apply: nothing to migrate" "nothing to migrate" "$out"
eq "re-apply: config.json byte-identical" "$(sha "$cfg")" "$before"

printf '%s\n' '{"lanes":[{"id":"zz-other","probe":{"kind":"always"}}]}' > "$tmp/cache/lanes.local.json"
out=$(run --apply); rc=$?
eq "conflict: rc 2" "$rc" "2"
has "conflict is named" "overlays.lanes in config.json differs from" "$(cat "$tmp/err")"
eq "conflict: config.json untouched" "$(sha "$cfg")" "$before"

printf '%s\n' "$LANES" > "$tmp/cache/lanes.local.json"
printf '%s\n' '{"panel":[{"slug":"zz","mode":"advisory"}]}' > "$tmp/cache/critics.local.json"
out=$(run --apply); rc=$?
eq "protected overlays.critics is refused without an operator terminal: rc 3" "$rc" "3"
eq "a refused plan writes none of its items" "$(sha "$cfg")" "$before"
rm -f "$tmp/cache/critics.local.json"

printf '%s\n' '{nope' > "$tmp/cache/lanes.local.json"
out=$(run --apply); rc=$?
eq "malformed legacy file: rc 2" "$rc" "2"
has "malformed legacy file is named" "not valid JSON" "$(cat "$tmp/err")"
eq "malformed legacy file: config.json untouched" "$(sha "$cfg")" "$before"
printf '%s\n' "$LANES" > "$tmp/cache/lanes.local.json"

out=$(FIRECRAWL_BASE_URL=https://fc.example WHISPER_MODEL=/m/ggml.bin run); rc=$?
eq "env sources dry run: rc" "$rc" "0"
has "FIRECRAWL_BASE_URL maps to egress.firecrawl_base_url" "\$FIRECRAWL_BASE_URL -> egress.firecrawl_base_url" "$out"
has "WHISPER_MODEL maps to bridge.whisper.modelPath" "\$WHISPER_MODEL -> bridge.whisper.modelPath" "$out"
eq "env sources dry run: config.json untouched" "$(sha "$cfg")" "$before"

printf '%s\n' '{nope' > "$tmp/bad.json"
HOME="$tmp/home" HIMMELCTL_REPO_ROOT="$tmp/repo" HIMMELCTL_CACHE_DIR="$tmp/cache" HIMMEL_LUNA_CONFIG_PATH="$tmp/bad.json" \
    node "$BIN" config migrate --apply >/dev/null 2>"$tmp/err"; rc=$?
eq "malformed config.json is refused: rc 1" "$rc" "1"
eq "malformed config.json is left alone" "$(cat "$tmp/bad.json")" "{nope"
lacks "no stack trace" "    at " "$(cat "$tmp/err")"

[ "$FAIL" -eq 0 ] || cat "$tmp/err"
echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
