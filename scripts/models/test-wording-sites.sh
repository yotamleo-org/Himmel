#!/usr/bin/env bash
# selector: tree-scan
# test-wording-sites.sh — every row of scripts/models/wording-sites.json still
# points at a line the repo carries.
#
# A site fails when its file is gone, its anchor is no longer a substring of
# that file, its kind or families are missing, or its `restates` names no
# data source. A data source fails when its path is gone. An edited anchored
# line therefore fails here until its row is re-checked and updated.
#
# Platform guard: bash 3.2+, git, jq, grep.
# Usage: bash scripts/models/test-wording-sites.sh
set -u

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
INV="$ROOT/scripts/models/wording-sites.json"
fail=0
pass=0
bad() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }
ok() { pass=$((pass + 1)); }

if [ ! -f "$INV" ]; then
  bad "inventory missing: scripts/models/wording-sites.json"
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
ds_ids=$(jq -r "$STR"' .data_sources[].id | s' "$INV")
nds=$(jq '.data_sources | length' "$INV")
j=0
while [ "$j" -lt "$nds" ]; do
  id=$(jq -r "$STR .data_sources[$j].id | s" "$INV")
  path=$(jq -r "$STR .data_sources[$j].path | s" "$INV")
  j=$((j + 1))
  if [ -n "$id" ] && [ -n "$path" ] && [ -f "$ROOT/$path" ]; then ok; else bad "data source #$j ($id): '$path' is not a file"; fi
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
  restates=$(printf '%s' "$row" | jq -r "$STR (.restates // \"\") | s")
  restates_bad=$(printf '%s' "$row" | jq -r "$STR"' has("restates") and (.restates | s) == ""')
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
  if [ "$restates_bad" != "false" ]; then bad "site $id: restates must be a non-blank string when present"; continue; fi
  if [ -n "$restates" ] && ! grep -qxF -- "$restates" <<< "$ds_ids"; then
    bad "site $id: restates '$restates' names no data source"
    continue
  fi
  if [ ! -f "$ROOT/$file" ]; then bad "site $id: $file is gone"; continue; fi
  if grep -qF -- "$anchor" "$ROOT/$file"; then
    ok
  else
    bad "site $id: anchor no longer in $file: $anchor"
  fi
done

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
