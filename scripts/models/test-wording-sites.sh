#!/usr/bin/env bash
# selector: tree-scan
set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
INV="${1:-$ROOT/scripts/models/wording-sites.json}"
fail=0
pass=0
bad() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }
ok() { pass=$((pass + 1)); }

if [ ! -f "$INV" ]; then
  bad "inventory missing: ${INV#"$ROOT"/}"
  printf '%d passed, %d failed\n' "$pass" "$fail"
  exit 1
fi
if ! jq -e -s 'length == 1 and (.[0] | (.sites | type == "array" and length > 0) and (.data_sources | type == "array" and length > 0))' "$INV" >/dev/null 2>&1; then
  bad "inventory must be one JSON object with non-empty sites and data_sources arrays"
  printf '%d passed, %d failed\n' "$pass" "$fail"
  exit 1
fi
ok

dupes=$(jq -r '[.sites[].id, .data_sources[].id] | group_by(.) | map(select(length > 1) | .[0]) | .[]' "$INV")
if [ -n "$dupes" ]; then bad "duplicate ids: $dupes"; else ok; fi

STR='def s: if type == "string" and test("\\S") then . else "" end;'
# shellcheck disable=SC2016
HAS_KEY='
def step($seg): ($seg | capture("^(?<n>[^\\[]+)(?<f>\\[(?<k>[^=\\]]*)(=(?<v>[^\\]]*))?\\])?$")) as $p
  | select(type == "object" and has($p.n)) | .[$p.n]
  | if $p.f == null then . else .[]? | select($p.k == "" or .[$p.k] == $p.v) end;
if $k | test("[.\\[]") then
  [$k | scan("[^.\\[\\]]+(?:\\[[^\\]]*\\])?")] as $parts
  | ($parts | join(".")) == $k and ((reduce $parts[] as $seg ([.]; [.[] | step($seg)])) | length > 0)
else [.. | objects | select(has($k))] | length > 0 end'
nds=$(jq '.data_sources | length' "$INV")
j=0
while [ "$j" -lt "$nds" ]; do
  id=$(jq -r "$STR .data_sources[$j].id | s" "$INV")
  path=$(jq -r "$STR .data_sources[$j].path | s" "$INV")
  j=$((j + 1))
  if [ -z "$id" ] || [ -z "$path" ] || [ ! -f "$ROOT/$path" ]; then bad "data source #$j ($id): '$path' is not a file"; continue; fi
  key=$(jq -r "$STR .data_sources[$((j - 1))].key | s" "$INV")
  case "$path" in
    *.json)
      while IFS= read -r part; do
        if jq -e --arg k "$part" "$HAS_KEY" "$ROOT/$path" >/dev/null 2>&1; then ok; else bad "data source $id: key '$part' is not in $path"; fi
      done <<< "${key//, /$'\n'}"
      ;;
    *) if grep -qv -e '^#' -e '^[[:space:]]*$' "$ROOT/$path"; then ok; else bad "data source $id: $path holds no row"; fi ;;
  esac
done

n=$(jq '.sites | length' "$INV")
i=0
while [ "$i" -lt "$n" ]; do
  row=$(jq -c ".sites[$i]" "$INV")
  id=$(printf '%s' "$row" | jq -r "$STR .id | s")
  file=$(printf '%s' "$row" | jq -r "$STR .file | s")
  anchor=$(printf '%s' "$row" | jq -r "$STR .anchor | s")
  multiline=$(printf '%s' "$row" | jq -r '.anchor | type == "string" and contains("\n")')
  kind=$(printf '%s' "$row" | jq -r "$STR .kind | s")
  fams=$(printf '%s' "$row" | jq -r '.families | if type == "array" and length > 0 and all(.[]; IN("haiku", "sonnet", "opus", "fable", "gpt", "gemini")) then "ok" else "bad" end')
  claim=$(printf '%s' "$row" | jq -r "$STR .claim | s")
  src=$(printf '%s' "$row" | jq -r "$STR .source | s")
  restates=$(jq -r "$STR"' (.data_sources | map(.id)) as $ids | .sites['"$i"'] | if has("restates") then ((.restates | s) as $r | if $r != "" and ($ids | index($r)) != null then "ok" else "bad" end) else "none" end' "$INV" 2>/dev/null)
  guide=$(printf '%s' "$row" | jq -r '
    if has("guide") | not then "has no guide key"
    elif .guide == null then "ok"
    elif (.guide | type == "string" and test("^[a-z]+ [0-9]{1,5}([.][0-9]{1,5})?$")) | not then "guide is not null or <family> <major>[.<minor>]"
    elif (.guide | split(" ")[0]) as $f | (.families | index([$f])) == null then "guide names a family the row does not list"
    elif (.source | test("prompting"; "i")) | not then "a non-null guide needs a source that mentions prompting"
    else "ok" end')
  i=$((i + 1))
  if [ -z "$id" ] || [ -z "$file" ] || [ -z "$anchor" ] || [ -z "$claim" ] || [ -z "$src" ]; then
    bad "site #$i: id, file, anchor, claim and source must be non-blank strings"
    continue
  fi
  if [ "$multiline" != "false" ]; then bad "site $id: anchor spans more than one line"; continue; fi
  case "$kind" in
    prose|code-comment|code) ;;
    *) bad "site $id: kind '$kind' is not prose, code-comment or code"; continue ;;
  esac
  if [ "$fams" != "ok" ]; then bad "site $id: families must be a non-empty list of haiku, sonnet, opus, fable, gpt, gemini"; continue; fi
  if [ "$restates" != "ok" ] && [ "$restates" != "none" ]; then bad "site $id: restates, when present, must be the id of a data source"; continue; fi
  if [ "$guide" != "ok" ]; then bad "site $id: ${guide:-guide cannot be read}"; continue; fi
  if [ ! -f "$ROOT/$file" ]; then bad "site $id: $file is gone"; continue; fi
  if grep -qF -- "$anchor" "$ROOT/$file"; then
    ok
  else
    bad "site $id: anchor no longer in $file: $anchor"
  fi
done

if [ "$#" -eq 0 ]; then
  if jq -e --arg k 'models[id=gpt-6.3-astra].family' "$HAS_KEY" <<< '{"models":[{"id":"gpt-6.3-astra","family":"gpt"}]}' >/dev/null; then
    ok
  else
    bad "a dot inside a model id must stay inside the filter"
  fi
  # shellcheck source=scripts/lib/himmel-tmp.sh
  . "$ROOT/scripts/lib/himmel-tmp.sh" || exit 1
  tmp=$(himmel_tmp_mkdir wording-sites-test) || exit 1
  trap 'rm -rf "$tmp"' EXIT
  rejects() {
    local out
    if ! jq "$2" "$INV" > "$tmp/inv.json"; then bad "$1: the fixture was not written"; return; fi
    if out=$(bash "$0" "$tmp/inv.json" 2>&1); then bad "$1: the suite passed"; return; fi
    case "$out" in *"$3"*) ok ;; *) bad "$1: [$3] not in the output" ;; esac
  }
  rejects "a data source key missing from its file fails" '(.data_sources[] | select(.id == "routing-alias") | .key) = "no_such_key"' "data source routing-alias: key 'no_such_key'"
  rejects "a site with no guide key fails" '.sites = [.sites[] | select(.id == "floor-opus5-literal") | del(.guide)]' "site floor-opus5-literal: has no guide key"
  rejects "a guide of a family the row does not list fails" '.sites = [.sites[] | select(.id == "floor-opus5-literal") | .guide = "fable 5.2"]' "site floor-opus5-literal: guide names a family"
  rejects "a malformed guide version fails" '.sites = [.sites[] | select(.id == "floor-opus5-literal") | .guide = "opus 5.x"]' "site floor-opus5-literal: guide is not null"
  rejects "a non-null guide's source mentions prompting" '.sites = [.sites[] | select(.id == "floor-opus5-literal") | .source = "Anthropic Opus 5 model page"]' "site floor-opus5-literal: a non-null guide needs"
fi

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
