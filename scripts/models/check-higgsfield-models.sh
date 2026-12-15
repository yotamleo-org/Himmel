#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$HERE/../.." && pwd -P)"
CATALOG="${HIGGSFIELD_MODELS_CATALOG:-$REPO_ROOT/scripts/models/higgsfield-models.json}"
PLUGIN_DIR="$REPO_ROOT/marketplace/plugins/higgsfield-prompting"
SKILL_DIR="$PLUGIN_DIR/skills/higgsfield-prompting"
LIVE=0
LIVE_JSON=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --live) LIVE=1 ;;
    --live-json)
      shift
      [ -n "${1:-}" ] || { echo "missing path after --live-json" >&2; exit 2; }
      LIVE=1
      LIVE_JSON="$1"
      ;;
    --catalog)
      shift
      [ "$#" -gt 0 ] || { echo "missing path after --catalog" >&2; exit 2; }
      CATALOG="$1"
      ;;
    -h|--help)
      printf 'Usage: %s [--live | --live-json <file>] [--catalog <file>]\n' "$0"
      exit 0
      ;;
    *)
      echo "unknown option: $1" >&2
      exit 2
      ;;
  esac
  shift
done

command -v jq >/dev/null 2>&1 || { echo "jq is required" >&2; exit 2; }
[ -f "$CATALOG" ] || { echo "missing catalog: $CATALOG" >&2; exit 2; }

fails=0
err() { echo "FAIL: $1" >&2; fails=$((fails + 1)); }

jq -e '
  .version == 1
  and (.synced_at | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))
  and (.cli_version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+"))
  and (.plugin_version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+"))
  and (.tracked_types | type == "array" and length > 0)
  and (.models | type == "array" and length > 0)
  and ([.models[].job_type] | length == (unique | length))
  and all(.models[];
    (.job_type | type == "string" and test("^[A-Za-z0-9][A-Za-z0-9._/-]*$"))
    and (.display_name | type == "string" and length > 0)
    and (.type | type == "string" and length > 0)
    and (.family | type == "string" and length > 0)
    and (.guide_ref | type == "string" and startswith("references/") and (startswith("/") | not) and (contains("\u0000") | not) and (split("/") | all(. != "" and . != "." and . != "..")))
    and (.levels | type == "object")
  )
' "$CATALOG" >/dev/null || err "catalog schema check failed: $CATALOG"

catalog_ver="$(jq -r '.plugin_version' "$CATALOG")"
plugin_ver="$(jq -r '.version' "$PLUGIN_DIR/.claude-plugin/plugin.json")"
if [ "$catalog_ver" != "$plugin_ver" ]; then
  err "plugin_version mismatch: catalog=$catalog_ver plugin.json=$plugin_ver"
fi

refs_root="$(cd "$SKILL_DIR/references" && pwd -P)" || { echo "missing references dir: $SKILL_DIR/references" >&2; exit 2; }
while IFS=$'\t' read -r jt ref; do
  case "$ref" in
    references/*) ;;
    *) err "$jt: invalid guide_ref $ref"; continue ;;
  esac
  case "/$ref/" in
    */../*|*/./*|*//*) err "$jt: invalid guide_ref $ref"; continue ;;
  esac
  ref_path="$SKILL_DIR/$ref"
  if [ ! -f "$ref_path" ] || [ -L "$ref_path" ]; then
    err "$jt: missing guide_ref $ref"
    continue
  fi
  ref_dir="$(cd "$(dirname "$ref_path")" 2>/dev/null && pwd -P)" || ref_dir=""
  case "$ref_dir" in
    "$refs_root"|"$refs_root"/*) ;;
    *) err "$jt: invalid guide_ref $ref"; continue ;;
  esac
  if ! grep -Fq -e "$jt" -- "$ref_path" && ! grep -Fq -e "$jt" -- "$SKILL_DIR/SKILL.md"; then
    err "$jt: not mentioned in $ref or SKILL.md"
  fi
done < <(jq -r '.models[] | [.job_type, .guide_ref] | @tsv' "$CATALOG")

if [ "$LIVE" -eq 1 ]; then
  if [ -n "$LIVE_JSON" ]; then
    [ -f "$LIVE_JSON" ] || { echo "missing live json: $LIVE_JSON" >&2; exit 2; }
    live_data="$(cat "$LIVE_JSON")" # read-sink-ok: the operator names the snapshot; it is only parsed as JSON
  else
    command -v higgsfield >/dev/null 2>&1 || { echo "higgsfield CLI not on PATH" >&2; exit 2; }
    live_data="$(higgsfield model list --json)" || { echo "higgsfield model list failed" >&2; exit 2; }
  fi

  drift="$(jq -rn --argjson live "$live_data" --slurpfile cat "$CATALOG" '
    ($cat[0].tracked_types) as $types
    | ($cat[0].models | map(.job_type)) as $known
    | ($cat[0].ignored_job_types // []) as $ignored
    | ($live | map(select(.type as $t | $types | index($t) != null))) as $live_scoped
    | ($live_scoped | map(.job_type)) as $live_ids
    | (
        ($live_scoped | map(select((.job_type as $id | ($known | index($id)) == null and ($ignored | index($id)) == null))) | map("NEW_MODEL\t\(.type)\t\(.job_type)\t\(.display_name)"))
        + ($known | map(select(. as $id | ($live_ids | index($id)) == null)) | map("REMOVED_MODEL\t-\t\(.)\t-"))
      ) | .[]
  ')" || { echo "live drift comparison failed" >&2; exit 2; }

  if [ -n "$drift" ]; then
    printf '%s\n' "$drift"
    err "live Higgsfield model catalog drifted from $CATALOG — update higgsfield-models.json and the prompting guides"
  fi
fi

if [ "$fails" -ne 0 ]; then
  exit 1
fi
printf 'OK higgsfield-models: %s tracked models (synced %s, cli %s, plugin %s)\n' \
  "$(jq '.models | length' "$CATALOG")" \
  "$(jq -r '.synced_at' "$CATALOG")" \
  "$(jq -r '.cli_version' "$CATALOG")" \
  "$plugin_ver"
