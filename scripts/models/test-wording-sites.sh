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
if ! jq -e '(.sites | type == "array" and length > 0) and (.data_sources | type == "array" and length > 0)' "$INV" >/dev/null 2>&1; then
  bad "inventory needs non-empty sites and data_sources arrays"
  printf '%d passed, %d failed\n' "$pass" "$fail"
  exit 1
fi
ok

dupes=$(jq -r '[.sites[].id, .data_sources[].id] | group_by(.) | map(select(length > 1) | .[0]) | .[]' "$INV")
if [ -n "$dupes" ]; then bad "duplicate ids: $dupes"; else ok; fi

ds_ids=$(jq -r '.data_sources[].id' "$INV")
while IFS=$'\t' read -r id path; do
  if [ -n "$path" ] && [ -f "$ROOT/$path" ]; then ok; else bad "data source $id: '$path' is not a file"; fi
done < <(jq -r '.data_sources[] | [.id, (.path // "")] | @tsv' "$INV")

n=$(jq '.sites | length' "$INV")
i=0
while [ "$i" -lt "$n" ]; do
  row=$(jq -c ".sites[$i]" "$INV")
  id=$(printf '%s' "$row" | jq -r '.id // ""')
  file=$(printf '%s' "$row" | jq -r '.file // ""')
  anchor=$(printf '%s' "$row" | jq -r '.anchor // ""')
  kind=$(printf '%s' "$row" | jq -r '.kind // ""')
  fams=$(printf '%s' "$row" | jq -r '.families | if type == "array" and length > 0 and all(.[]; IN("haiku", "sonnet", "opus", "fable", "gpt", "gemini")) then "ok" else "bad" end')
  claim=$(printf '%s' "$row" | jq -r '.claim // ""')
  src=$(printf '%s' "$row" | jq -r '.source // ""')
  restates=$(printf '%s' "$row" | jq -r '.restates // ""')
  i=$((i + 1))
  if [ -z "$id" ] || [ -z "$file" ] || [ -z "$anchor" ] || [ -z "$claim" ] || [ -z "$src" ]; then
    bad "site #$i: id, file, anchor, claim and source are required"
    continue
  fi
  case "$anchor" in
    *$'\n'*) bad "site $id: anchor spans more than one line"; continue ;;
  esac
  case "$kind" in
    prose|code-comment|code) ;;
    *) bad "site $id: kind '$kind' is not prose, code-comment or code"; continue ;;
  esac
  if [ "$fams" != "ok" ]; then bad "site $id: families must be a non-empty list of haiku, sonnet, opus, fable, gpt, gemini"; continue; fi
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
