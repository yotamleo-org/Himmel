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
command -v python3 >/dev/null 2>&1 || { echo "python3 is required" >&2; exit 2; }
[ -f "$CATALOG" ] || { echo "missing catalog: $CATALOG" >&2; exit 2; }

fails=0
err() { echo "FAIL: $1" >&2; fails=$((fails + 1)); }

jq -e '
  .version == 1
  and (.synced_at | type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}\\z"))
  and (.cli_version | type == "string" and test("\\A[0-9]+\\.[0-9]+\\.[0-9]+"))
  and (.plugin_version | type == "string" and test("\\A[0-9]+\\.[0-9]+\\.[0-9]+"))
  and (.tracked_types | type == "array" and length > 0)
  and (.models | type == "array" and length > 0)
  and ([.models[].job_type] | length == (unique | length))
  and all(.models[];
    (.job_type | type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9._/-]*\\z"))
    and (.display_name | type == "string" and length > 0)
    and (.type | type == "string" and length > 0)
    and (.family | type == "string" and length > 0)
    and (.guide_ref | type == "string" and test("\\Areferences/[A-Za-z0-9._/-]+\\z") and (split("/") | all(. != "" and . != "." and . != "..")))
    and (.levels | type == "object")
  )
' "$CATALOG" >/dev/null || err "catalog schema check failed: $CATALOG"

catalog_ver="$(jq -r '.plugin_version' "$CATALOG")"
plugin_ver="$(jq -r '.version' "$PLUGIN_DIR/.claude-plugin/plugin.json")"
if [ "$catalog_ver" != "$plugin_ver" ]; then
  err "plugin_version mismatch: catalog=$catalog_ver plugin.json=$plugin_ver"
fi

if [ ! -d "$SKILL_DIR/references" ] || [ -L "$SKILL_DIR/references" ]; then
  echo "invalid references dir: $SKILL_DIR/references" >&2
  exit 2
fi

if ! python3 -I - "$CATALOG" "$SKILL_DIR" <<'PY'
import json, os, re, sys

catalog_path, skill_dir = sys.argv[1], sys.argv[2]
refs_dir = os.path.join(skill_dir, "references")
if os.path.islink(refs_dir) or not os.path.isdir(refs_dir):
    print(f"invalid references dir: {refs_dir}", file=sys.stderr)
    sys.exit(2)
refs_root = os.path.realpath(refs_dir)
skill_md = os.path.join(skill_dir, "SKILL.md")
skill_text = ""
if os.path.isfile(skill_md):
    with open(skill_md, encoding="utf-8") as sfh:
        skill_text = sfh.read()
ref_re = re.compile(r"\Areferences/[A-Za-z0-9._/-]+\Z")

try:
    with open(catalog_path, encoding="utf-8") as fh:
        data = json.load(fh)
except Exception as exc:
    print(f"FAIL: unreadable catalog {catalog_path}: {exc}", file=sys.stderr)
    sys.exit(1)

models = data.get("models") if isinstance(data, dict) else None
if not isinstance(models, list):
    sys.exit(1)

bad = 0
for entry in models:
    if not isinstance(entry, dict):
        bad += 1
        continue
    jt = entry.get("job_type")
    ref = entry.get("guide_ref")
    if not isinstance(jt, str) or not isinstance(ref, str):
        print(f"FAIL: {jt!r}: invalid guide_ref {ref!r}", file=sys.stderr)
        bad += 1
        continue
    parts = ref.split("/")
    if not ref_re.fullmatch(ref) or any(p in ("", ".", "..") for p in parts):
        print(f"FAIL: {jt}: invalid guide_ref {ref}", file=sys.stderr)
        bad += 1
        continue
    cur = skill_dir
    escaped = False
    for p in parts:
        cur = os.path.join(cur, p)
        if os.path.islink(cur):
            escaped = True
            break
    if escaped:
        print(f"FAIL: {jt}: invalid guide_ref {ref}", file=sys.stderr)
        bad += 1
        continue
    if not os.path.isfile(cur):
        print(f"FAIL: {jt}: missing guide_ref {ref}", file=sys.stderr)
        bad += 1
        continue
    resolved = os.path.realpath(cur)
    if os.path.commonpath([refs_root, resolved]) != refs_root or resolved == refs_root:
        print(f"FAIL: {jt}: invalid guide_ref {ref}", file=sys.stderr)
        bad += 1
        continue
    with open(resolved, encoding="utf-8") as rfh:
        ref_text = rfh.read()
    if jt not in ref_text and jt not in skill_text:
        print(f"FAIL: {jt}: not mentioned in {ref} or SKILL.md", file=sys.stderr)
        bad += 1

sys.exit(1 if bad else 0)
PY
then
  fails=$((fails + 1))
fi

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
