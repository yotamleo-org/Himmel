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

printf '{"vaults":{"e":"%s"}}\n' "$SB/explicit" >"$SB/regexplicit.json"
mkcfg "$(printf '{"vault_path":"%s"}' "$SB/explicit")"
check "a declared vault_path wins over LUNA_VAULT_PATH" "$SB/explicit" \
  "$(LUNA_VAULT_PATH="$SB/env" resolve_vault_root "$SB/cfg.json" "$SB/regexplicit.json")"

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

printf '\xef\xbb\xbf{"vault_path":"%s"}\n' "$SB/explicit" >"$SB/cfg.json"
printf '\xef\xbb\xbf{"vaults":{"e":"%s"}}\n' "$SB/explicit" >"$SB/regexplicitbom.json"
check "BOM-prefixed config and registry parse (not skip)" "$SB/explicit" \
  "$(LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$SB/regexplicitbom.json")"

printf '\xef\xbb\xbf{"vaults":{"bomreg":"/tmp/bomreg"}}\n' >"$SB/regbom.json"
mkcfg '{"vault":"bomreg"}'
check "BOM-prefixed registry resolves name" "/tmp/bomreg" \
  "$(LUNA_VAULT_PATH='' resolve_vault_root "$SB/cfg.json" "$SB/regbom.json")"

TR="$SB/trepo"; mkdir -p "$TR/.claude" "$SB/thome/Documents/realv/.obsidian" "$SB/thome/Documents/plain"
git -C "$TR" init -q
tcfg() { printf '{"vault_path":"%s"}\n' "$1" >"$TR/.claude/end-session-wiki.json"; git -C "$TR" add .claude/end-session-wiki.json || { echo "FAIL: setup: git add of the config"; fails=$((fails + 1)); }; }
tres() { HOME="$SB/thome" LUNA_VAULT_PATH="${LUNA_VAULT_PATH:-}" resolve_vault_root "$TR/.claude/end-session-wiki.json" "${2:-$NOREG}" "${1:-false}" 2>/dev/null; }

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
mkdir -p "$SB/thome/Documents/work/my vault/.obsidian" "$SB/declared-vault"
tcfg "$SB/thome/Documents/work/my vault"
check "tracked config: a nested ~/Documents vault with a space -> honored" "$SB/thome/Documents/work/my vault" "$(tres)"
ln -s "$SB/declared-vault" "$SB/link-to-declared"
tcfg "$SB/link-to-declared"
check "tracked config: a link to a declared vault -> honored" "$SB/link-to-declared" "$(tres false "$SB/regd.json")"
printf '{"vaults":{"d":"%s"}}\n' "$SB/link-to-declared" >"$SB/reglink.json"
tcfg "$SB/declared-vault"
check "tracked config: a vault declared through a link -> honored" "$SB/declared-vault" "$(tres false "$SB/reglink.json")"

CL="$SB/thome/Documents/clone"
mkdir -p "$CL/.claude" "$CL/.obsidian" "$CL/notes/.obsidian" "$SB/thome/Documents/own/.obsidian" "$SB/thome/Documents/own/.git"
ccfg() { printf '{"vault_path":"%s"}\n' "$1" >"$CL/.claude/end-session-wiki.json"; }
cres() { HOME="$SB/thome" LUNA_VAULT_PATH='' resolve_vault_root "$CL/.claude/end-session-wiki.json" "${1:-$NOREG}" 2>/dev/null; }
ccfg "$CL/notes"
check "a vault inside the repo that names it, no .git there -> skip" "" "$(cres)"
ccfg "$CL"
check "a repo below ~/Documents that names itself -> skip" "" "$(cres)"
printf '{"vaults":{"n":"%s"}}\n' "$CL/notes" >"$SB/regclone.json"
ccfg "$CL/notes"
check "a vault inside the repo that names it, with a registry entry -> honored" "$CL/notes" "$(cres "$SB/regclone.json")"
ccfg "$SB/thome/Documents/own"
check "a vault beside the repo that is a git checkout itself -> honored" "$SB/thome/Documents/own" "$(cres)"
mkdir -p "$CL/.git"
tcfg "$CL/notes"
check "a vault inside another git checkout below ~/Documents -> skip" "" "$(tres)"

ucfg() { printf '{"vault_path":"%s"}\n' "$1" >"$SB/untracked.json"; }
ures() { HOME="$SB/thome" LUNA_VAULT_PATH='' resolve_vault_root "$SB/untracked.json" "${2:-$NOREG}" "${1:-false}"; }
ucfg "$SB/outside-vault"
check "untracked config: undeclared vault_path -> skip" "" "$(ures 2>/dev/null)"
check "untracked config: undeclared vault_path + dry-run -> skip" "" "$(ures true 2>/dev/null)"
ucfg "$SB/declared-vault"
check "untracked config: registry-declared vault_path -> honored" "$SB/declared-vault" "$(ures false "$SB/regd.json")"
ucfg "$SB/a/../../etc"
check "untracked config: traversal vault_path -> skip" "" "$(ures 2>/dev/null)"
printf '{"vaults":{"w":"C:\\\\v\\\\..\\\\w"}}\n' >"$SB/regback.json"
ucfg 'C:\\v\\..\\w'
check "untracked config: traversal with backslashes -> skip, also when declared" "" "$(ures false "$SB/regback.json" 2>/dev/null)"
ucfg "declared-vault"
check "a relative vault_path is refused, also from a folder where it names a declared vault" "" \
  "$(cd "$SB" && ures false "$SB/regd.json" 2>/dev/null)"

ucfg "$SB/outside-vault"
msg="$(ures 2>&1 >/dev/null)"
check "refusal: exactly one line on stderr" "1" "$(printf '%s\n' "$msg" | wc -l | tr -d ' ')"
for want in "$SB/outside-vault" "$T/.claude/luna-vaults.json" '/end-session-wiki-setup'; do
  case "$msg" in *"$want"*) got=named ;; *) got="missing in: $msg" ;; esac
  check "refusal: names ${want##*/}" "named" "$got"
done
check "an honored vault_path prints nothing on stderr" "" "$(ucfg "$SB/declared-vault"; ures false "$SB/regd.json" 2>&1 >/dev/null)"
ucfg "$SB/x\\ny\\u001b[2Jz"
msg="$(ures 2>&1 >/dev/null)"
check "refusal: control characters in the path are shown as ?" "1:0" \
  "$(printf '%s\n' "$msg" | wc -l | tr -d ' '):$(printf '%s' "$msg" | tr -d '\n' | LC_ALL=C tr -cd '[:cntrl:]' | wc -c | tr -d ' ')"
case "$msg" in *"x?y?[2Jz"*) got=shown ;; *) got="$msg" ;; esac
check "refusal: the path itself is still shown" "shown" "$got"

mkdir -p "$SB/gitstub"
printf '#!/bin/sh\n: >"%s"\nexit 1\n' "$SB/git-was-started" >"$SB/gitstub/git"
chmod +x "$SB/gitstub/git"
tcfg "$SB/declared-vault"
got="$(PATH="$SB/gitstub:$PATH" tres false "$SB/regd.json")"
check "resolving starts no git, and the declared vault is honored" "$SB/declared-vault:no" \
  "$got:$([ -e "$SB/git-was-started" ] && echo yes || echo no)"

mkdir -p "$SB/Case/Vault"
printf '{"vaults":{"c":"%s"}}\n' "$SB/Case/Vault" >"$SB/regcase.json"
tcfg "$SB/case/vault"
want=""; [ -d "$SB/case/vault" ] && want="$SB/case/vault"
check "letter case: honored only where the disk says it is the same folder" "$want" "$(tres false "$SB/regcase.json")"

mkdir -p "$SB/thome/Documents" "$SB/inrepo/.claude" "$SB/inrepo/notes/.obsidian" "$SB/away/v/.obsidian" "$SB/co/v/.obsidian" "$SB/co/.git"
ln -s "$SB/inrepo/notes" "$SB/thome/Documents/into-repo"
ln -s "$SB/co/v" "$SB/thome/Documents/into-checkout"
ln -s "$SB/away/v" "$SB/thome/Documents/elsewhere"
lres() { printf '{"vault_path":"%s"}\n' "$1" >"$SB/inrepo/.claude/end-session-wiki.json"; HOME="$SB/thome" LUNA_VAULT_PATH='' resolve_vault_root "$SB/inrepo/.claude/end-session-wiki.json" "$NOREG" 2>/dev/null; }
check "a link below ~/Documents into the repo that names it -> skip" "" "$(lres "$SB/thome/Documents/into-repo")"
check "a link below ~/Documents into another checkout -> skip" "" "$(lres "$SB/thome/Documents/into-checkout")"
check "your own link below ~/Documents to a vault elsewhere -> honored" "$SB/thome/Documents/elsewhere" "$(lres "$SB/thome/Documents/elsewhere")"
mkdir -p "$SB/thome/Documents/ctl
x/.obsidian"
check "a vault_path with a control character -> skip" "" "$(lres "$SB/thome/Documents/ctl\\nx")"

if [ "$fails" -eq 0 ]; then
  echo "ALL PASS"
  exit 0
else
  echo "$fails FAILED"
  exit 1
fi
