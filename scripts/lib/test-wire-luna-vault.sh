#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-wire-luna-vault.sh -- hermetic tests for wire-luna-vault.sh.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
wire="$here/wire-luna-vault.sh"
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

td="$(mktemp -d)"
export HIMMEL_PROVENANCE_DIR="$td/prov"

s1="$td/s1.json"
bash "$wire" "$s1" "/srv/Documents/luna" >/dev/null
check "create on missing file" "$(jq -r '.env.LUNA_VAULT_PATH' "$s1")" "/srv/Documents/luna"

s2="$td/s2.json"
printf '%s' '{"statusLine":{"type":"command"},"env":{"HIMMEL_REPO":"/srv/himmel"}}' > "$s2"
bash "$wire" "$s2" "/srv/Documents/luna" >/dev/null
check "sibling env key preserved" "$(jq -r '.env.HIMMEL_REPO' "$s2")" "/srv/himmel"
check "top-level key preserved"   "$(jq -r '.statusLine.type' "$s2")" "command"
check "LUNA_VAULT_PATH added"      "$(jq -r '.env.LUNA_VAULT_PATH' "$s2")" "/srv/Documents/luna"

s4="$td/s4.json"
printf '%s' 'not json {' > "$s4"
if bash "$wire" "$s4" "/srv/Documents/luna" >/dev/null 2>&1; then
  echo "FAIL: invalid JSON not refused"; fails=$((fails+1))
else
  echo "ok - refuses invalid JSON"
fi
check "invalid file unchanged" "$(cat "$s4")" "not json {"

s5="$td/s5.json"
bash "$wire" "$s5" "/srv/Documents/luna" >/dev/null
h5a="$(cat "$s5")"
bash "$wire" "$s5" "/srv/Documents/luna" >/dev/null
check "idempotent re-run" "$(cat "$s5")" "$h5a"

s6="$td/s6.json"
printf '%s' '{"env":{"LUNA_VAULT_PATH":"/srv/Documents/luna-old","KEEP":"x"}}' > "$s6"
bash "$wire" "$s6" "/srv/Documents/luna-new" >/dev/null
check "last-adopt-wins overwrite" "$(jq -r '.env.LUNA_VAULT_PATH' "$s6")" "/srv/Documents/luna-new"
check "overwrite keeps sibling"   "$(jq -r '.env.KEEP' "$s6")" "x"

s7="$td/s7.json"
printf '   \n' > "$s7"
bash "$wire" "$s7" "/srv/Documents/luna" >/dev/null
check "whitespace file -> created" "$(jq -r '.env.LUNA_VAULT_PATH' "$s7")" "/srv/Documents/luna"

s8="$td/s8.json"
bash "$wire" "$s8" "/srv/Documents/luna" >/dev/null
wired="$(jq -r '.env.LUNA_VAULT_PATH' "$s8")"
cfg8="$td/cfg8.json"; printf '%s' '{}' > "$cfg8"
reg8="$td/reg8.json"; printf '%s' '{"vaults":{}}' > "$reg8"
# shellcheck disable=SC1091  # sourced at runtime; linted standalone by pre-commit
. "$here/vault-resolve.sh"
prev_lvp="${LUNA_VAULT_PATH-__UNSET__}"
export LUNA_VAULT_PATH="$wired"
got8="$(resolve_vault_root "$cfg8" "$reg8")"
check "seam: settings.json env -> resolver step 3" "$got8" "/srv/Documents/luna"


if [ "$prev_lvp" = "__UNSET__" ]; then unset LUNA_VAULT_PATH; else export LUNA_VAULT_PATH="$prev_lvp"; fi

s10="$td/s10.json"
bash "$wire" "$s10" "/srv/Documents/luna" >/dev/null; bash "$wire" "$s10" "/srv/Documents/luna" >/dev/null
check "sessionend_wired_with_vault" "$(jq '[.hooks.SessionEnd[].hooks[] | select(.command | test("end-session-wiki[.]sh"))] | length' "$s10")" "1"

s11="$td/s11.json"; printf '{"hooks":[]}\n' > "$s11"
err11="$(bash "$wire" "$s11" "/srv/Documents/luna" 2>&1 >/dev/null)"
check "vault_survives_hook_failure: vault path wired" "$(jq -r '.env.LUNA_VAULT_PATH' "$s11")" "/srv/Documents/luna"
case "$err11" in *"SessionEnd hook (end-session-wiki.sh)"*) echo "ok - vault_survives_hook_failure: warns by name" ;; *) echo "FAIL - vault_survives_hook_failure: no warning naming the hook: [$err11]"; fails=$((fails+1)) ;; esac

check "hooks_array_settings: the hook failure leaves the file's hooks as they were" "$(jq -c .hooks "$s11")" "[]"
case "$err11" in *"is not wired"*|*"failed"*) echo "ok - hooks_array_settings: the wire's failure is reported" ;; *) echo "FAIL - hooks_array_settings: no failure reported: [$err11]"; fails=$((fails+1)) ;; esac

mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
s12="$td/s12.json"; printf '{"model":"x"}\n' > "$s12"; chmod 640 "$s12"
bash "$wire" "$s12" "/srv/Documents/luna" >/dev/null
check "settings_mode_kept: the settings file keeps its mode" "$(mode_of "$s12")" "640"
check "settings_mode_kept: the write took effect" "$(jq -r '.env.LUNA_VAULT_PATH' "$s12")" "/srv/Documents/luna"

s13="$td/s13.json"; printf '{"model":"y"}\n' > "$s13"; printf 'keep' > "$td/victim13"
ln -s "$td/victim13" "$s13.lunavault.tmp"; ln -s "$td/victim13" "$s13.wirehooks.tmp"
bash "$wire" "$s13" "/srv/Documents/luna" >/dev/null 2>&1
check "planted_temp_symlink: not written through" "$(cat "$td/victim13")" "keep"
check "planted_temp_symlink: the write still took effect" "$(jq -r '.env.LUNA_VAULT_PATH' "$s13")" "/srv/Documents/luna"

printf '{"model":"z"}\n' > "$td/real14.json"; ln -s "$td/real14.json" "$td/s14.json"
bash "$wire" "$td/s14.json" "/srv/Documents/luna" >/dev/null 2>&1; rc14=$?
check "symlinked_settings: refused" "$([ "$rc14" -ne 0 ] && echo refused || echo written)" "refused"
check "symlinked_settings: the target is not written through" "$(jq -c . "$td/real14.json")" '{"model":"z"}'
check "symlinked_settings: the link is left in place" "$([ -L "$td/s14.json" ] && echo link || echo replaced)" "link"

rm -rf "$td"
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
