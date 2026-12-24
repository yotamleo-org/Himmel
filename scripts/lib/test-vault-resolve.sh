#!/usr/bin/env bash
# Smoke test (the executable spec) for scripts/lib/vault-resolve.sh.
# bash 3.2-safe. Run: bash scripts/lib/test-vault-resolve.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
. "$HERE/vault-resolve.sh"
command -v resolve_vault_root >/dev/null 2>&1 || { echo "FATAL: resolve_vault_root not defined"; exit 2; }

T='~'
fails=0
check() {
  if [ "$2" = "$3" ]; then
    printf 'ok   - %s\n' "$1"
  else
    printf 'FAIL - %s\n      expected=[%s]\n      actual=  [%s]\n' "$1" "$2" "$3"
    fails=$((fails + 1))
  fi
}

SB="$(mktemp -d)"
trap 'rm -rf "$SB"' EXIT
mkcfg() { printf '%s\n' "$1" >"$SB/cfg.json"; }
NOREG="$SB/none.json"

mkcfg '{"enabled":true}'
FAKEHOME="$SB/fakehome"; mkdir -p "$FAKEHOME/Documents"
check "undeclared + no real luna vault -> skip" "" \
  "$(HOME="$FAKEHOME" LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$NOREG")"
check "undeclared + dry-run -> convention path" "$FAKEHOME/Documents/luna" \
  "$(HOME="$FAKEHOME" LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$NOREG" true)"
mkdir -p "$FAKEHOME/Documents/luna/.obsidian"
check "undeclared + real luna vault (.obsidian) -> convention path" "$FAKEHOME/Documents/luna" \
  "$(HOME="$FAKEHOME" LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$NOREG")"

mkcfg '{"vault_path":"/tmp/explicit"}'
check "vault_path wins" "/tmp/explicit" \
  "$(LUNA_VAULT_PATH=/tmp/env resolve_vault_root "$SB/cfg.json" "$NOREG")"

mkcfg '{"enabled":true}'
check "LUNA_VAULT_PATH env" "/tmp/envvault" \
  "$(LUNA_VAULT_PATH=/tmp/envvault resolve_vault_root "$SB/cfg.json" "$NOREG")"

mkcfg '{}'
check "F1-SC5 LUNA_VAULT_PATH consumed (empty cfg+reg)" "/tmp/scaffolded" \
  "$(LUNA_VAULT_PATH=/tmp/scaffolded resolve_vault_root "$SB/cfg.json" "$NOREG")"

printf '{"vaults":{"luna":"~/Documents/luna-alt"}}\n' >"$SB/regluna.json"
mkcfg '{"enabled":true}'
check "default via registry[luna]" "$T/Documents/luna-alt" \
  "$(LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$SB/regluna.json")"

# shellcheck disable=SC2016  # the $ and other metachars are literal test inputs
for bad in "" "." ".." "../x" "a/b" "-x" "~x" "a b" 'a$b' "a;b" "a..b"; do
  mkcfg "$(printf '{"vault":"%s"}' "$bad")"
  check "invalid vault '$bad' -> skip" "" \
    "$(LUNA_VAULT_PATH=/tmp/should_not_be_used resolve_vault_root "$SB/cfg.json" "$NOREG")"
done

printf '{"vaults":{"salus":"~/Documents/salus"}}\n' >"$SB/reg.json"
mkcfg '{"vault":"salus"}'
check "registry hit (literal ~/)" "$T/Documents/salus" \
  "$(resolve_vault_root "$SB/cfg.json" "$SB/reg.json")"

printf '{"vaults":{"x":"~/../../etc"}}\n' >"$SB/reg2.json"
mkcfg '{"vault":"x"}'
check "registry traversal value -> skip" "" \
  "$(resolve_vault_root "$SB/cfg.json" "$SB/reg2.json")"

printf 'not json{\n' >"$SB/bad.json"
mkcfg '{"vault":"nope"}'
check "malformed registry, no conv vault -> skip" "" \
  "$(LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$SB/bad.json")"

mkdir -p "$SB/home/Documents/realvault/.obsidian"
mkcfg '{"vault":"realvault"}'
check "convention + .obsidian" "$SB/home/Documents/realvault" \
  "$(HOME="$SB/home" LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$NOREG")"

mkdir -p "$SB/home/Documents/notavault"
mkcfg '{"vault":"notavault"}'
check "convention no .obsidian -> skip" "" \
  "$(HOME="$SB/home" LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$NOREG")"

mkcfg '{"vault":"futurevault"}'
check "dry_run bypasses marker" "$SB/home/Documents/futurevault" \
  "$(HOME="$SB/home" resolve_vault_root "$SB/cfg.json" "$NOREG" true)"

printf '{"vaults":{"other":"/somewhere"}}\n' >"$SB/reg3.json"
mkdir -p "$SB/home/Documents/medic/.obsidian"
mkcfg '{"vault":"medic"}'
check "registry missing key -> convention" "$SB/home/Documents/medic" \
  "$(HOME="$SB/home" LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$SB/reg3.json")"

printf '%s\n' '{"vault":"salus" BROKEN' >"$SB/cfg.json"
check "malformed config -> skip (not default)" "" \
  "$(LUNA_VAULT_PATH=/tmp/should_not_be_used resolve_vault_root "$SB/cfg.json" "$NOREG")"

long="$(printf '%065d' 0 | tr '0' 'a')"
mkcfg "$(printf '{"vault":"%s"}' "$long")"
check "65-char name -> skip (cap, not marker)" "" \
  "$(LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$NOREG" true)"

printf '{"vaults":{"rel":"relative/path"}}\n' >"$SB/reg4.json"
mkcfg '{"vault":"rel"}'
check "non-absolute registry value -> skip" "" \
  "$(LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$SB/reg4.json")"

printf '{"vaults":{"arr":["/a","/b"]}}\n' >"$SB/reg5.json"
mkcfg '{"vault":"arr"}'
check "array registry value -> skip" "" \
  "$(LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$SB/reg5.json")"

for nonobj in 'null' 'false' '[]' '"str"' '42' '[{"vault":"luna"}]'; do
  printf '%s\n' "$nonobj" >"$SB/cfg.json"
  check "non-object config '$nonobj' -> skip" "" \
    "$(LUNA_VAULT_PATH=/tmp/should_not_be_used resolve_vault_root "$SB/cfg.json" "$NOREG")"
done

: >"$SB/cfg.json"
check "empty config file -> skip" "" \
  "$(LUNA_VAULT_PATH=/tmp/should_not_be_used resolve_vault_root "$SB/cfg.json" "$NOREG")"

printf '\xef\xbb\xbf{"vault_path":"/tmp/bomvault"}\n' >"$SB/cfg.json"
check "BOM-prefixed config parses (not skip)" "/tmp/bomvault" \
  "$(LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$NOREG")"

printf '\xef\xbb\xbf{"vaults":{"bomreg":"/tmp/bomreg"}}\n' >"$SB/regbom.json"
mkcfg '{"vault":"bomreg"}'
check "BOM-prefixed registry resolves name" "/tmp/bomreg" \
  "$(LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$SB/regbom.json")"

TR="$SB/trepo"; mkdir -p "$TR/.claude" "$SB/thome/Documents/realv/.obsidian" "$SB/thome/Documents/plain"
git -C "$TR" init -q
tcfg() { printf '{"vault_path":"%s"}\n' "$1" >"$TR/.claude/end-session-wiki.json"; git -C "$TR" add .claude/end-session-wiki.json; }
tres() { HOME="$SB/thome" LUNA_VAULT_PATH="${LUNA_VAULT_PATH:-}" resolve_vault_root "$TR/.claude/end-session-wiki.json" "${2:-$NOREG}" "${1:-false}"; }

tcfg "$SB/outside-vault"
check "tracked config: outside vault_path -> skip" "" "$(tres)"
check "tracked config: outside vault_path + dry-run -> skip" "" "$(tres true)"
tcfg "$SB/thome/Documents/realv/../../../etc"
check "tracked config: traversal vault_path -> skip" "" "$(tres)"
tcfg "relative/vault"
check "tracked config: relative vault_path -> skip" "" "$(tres)"
tcfg "$SB/declared-vault"
printf '{"vaults":{"d":"%s"}}\n' "$SB/declared-vault" >"$SB/regd.json"
check "tracked config: registry-declared vault_path -> honored" "$SB/declared-vault" "$(tres false "$SB/regd.json")"
printf '{"vaults":{"d":"%s"}}\n' "$SB/declared-vault/" >"$SB/regd2.json"
check "tracked config: registry value with a trailing slash matches" "$SB/declared-vault" "$(tres false "$SB/regd2.json")"
check "tracked config: LUNA_VAULT_PATH-declared vault_path -> honored" "$SB/declared-vault" "$(LUNA_VAULT_PATH="$SB/declared-vault" tres)"
tcfg "$SB/thome/Documents/realv"
check "tracked config: real ~/Documents vault -> honored" "$SB/thome/Documents/realv" "$(tres)"
tcfg "$SB/thome/Documents/plain"
check "tracked config: ~/Documents dir without .obsidian -> skip" "" "$(tres)"
tcfg "$T/Documents/realv"
check "tracked config: ~/ spelling of a real vault -> honored" "$T/Documents/realv" "$(tres)"
printf '{"vault_path":"%s"}\n' "$SB/outside-vault" >"$SB/untracked.json"
check "untracked config: outside vault_path -> honored" "$SB/outside-vault" \
  "$(HOME="$SB/thome" resolve_vault_root "$SB/untracked.json" "$NOREG")"
printf '{"vault_path":"%s"}\n' "$SB/a/../../etc" >"$SB/untracked.json"
check "untracked config: traversal vault_path -> skip" "" \
  "$(HOME="$SB/thome" resolve_vault_root "$SB/untracked.json" "$NOREG")"

if [ "$fails" -eq 0 ]; then
  echo "ALL PASS"
  exit 0
else
  echo "$fails FAILED"
  exit 1
fi
