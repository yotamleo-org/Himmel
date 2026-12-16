#!/usr/bin/env bash
set -uo pipefail

_here_dir="$(dirname -- "${BASH_SOURCE[0]}" && printf x)" || exit 2
_here_dir="${_here_dir%x}"
_here_dir="${_here_dir%$'\n'}"
case "$_here_dir" in
  /*|./*|../*) ;;
  *) _here_dir="./$_here_dir" ;;
esac
HERE="$(CDPATH='' cd -P -- "$_here_dir" >/dev/null && pwd -P && printf x)" || exit 2
HERE="${HERE%x}"
HERE="${HERE%$'\n'}"
REPO_ROOT="$(CDPATH='' cd -P -- "$HERE/../.." >/dev/null && pwd -P && printf x)" || exit 2
REPO_ROOT="${REPO_ROOT%x}"
REPO_ROOT="${REPO_ROOT%$'\n'}"
CATALOG="${HIGGSFIELD_MODELS_CATALOG:-$REPO_ROOT/scripts/models/higgsfield-models.json}"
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
      [ -n "${1:-}" ] || { echo "missing path after --catalog" >&2; exit 2; }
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
case "$CATALOG" in
  /*|./*|../*) ;;
  *) CATALOG="./$CATALOG" ;;
esac
[ -f "$CATALOG" ] || { echo "missing catalog: $CATALOG" >&2; exit 2; }
[ -r "$CATALOG" ] || { echo "unreadable catalog: $CATALOG" >&2; exit 2; }

fails=0
err() { echo "FAIL: $1" >&2; fails=$((fails + 1)); }

jq -e '
  .version == 1
  and (.synced_at | type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}\\z"))
  and (.cli_version | type == "string" and test("\\A[0-9]+\\.[0-9]+\\.[0-9]+([.-][A-Za-z0-9._-]+)?\\z"))
  and (.plugin_version | type == "string" and test("\\A[0-9]+\\.[0-9]+\\.[0-9]+([.-][A-Za-z0-9._-]+)?\\z"))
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
' -- "$CATALOG" >/dev/null || err "catalog schema check failed: $CATALOG"

py_rc=0
plugin_ver="$(python3 -I - "$CATALOG" "$REPO_ROOT" <<'PY'
import json, os, re, sys

catalog_path, repo_root_arg = sys.argv[1], sys.argv[2]
repo_root = os.path.realpath(os.path.abspath(repo_root_arg))

def walk_contained(base_path, parts, label, expect_file=False):
    cur = base_path
    for idx, part in enumerate(parts):
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            print(f"invalid {label}: {cur}", file=sys.stderr)
            sys.exit(2)
        is_last = idx == len(parts) - 1
        if is_last and expect_file:
            if not os.path.isfile(cur):
                print(f"invalid {label}: {cur}", file=sys.stderr)
                sys.exit(2)
        elif not os.path.isdir(cur):
            print(f"invalid {label}: {cur}", file=sys.stderr)
            sys.exit(2)
        resolved = os.path.realpath(cur)
        if os.path.commonpath([repo_root, resolved]) != repo_root or resolved == repo_root:
            print(f"invalid {label}: {cur}", file=sys.stderr)
            sys.exit(2)
    return cur, os.path.realpath(cur)

plugin_dir, _ = walk_contained(
    repo_root_arg,
    ("marketplace", "plugins", "higgsfield-prompting"),
    "skill dir",
)
_, plugin_manifest_real = walk_contained(
    plugin_dir,
    (".claude-plugin", "plugin.json"),
    "plugin manifest",
    expect_file=True,
)
try:
    with open(plugin_manifest_real, encoding="utf-8") as pfh:
        manifest = json.load(pfh)
except Exception as exc:
    print(f"failed to read plugin manifest: {plugin_manifest_real}: {exc}", file=sys.stderr)
    sys.exit(2)
plugin_ver = manifest.get("version") if isinstance(manifest, dict) else None
if not isinstance(plugin_ver, str) or not plugin_ver:
    print(f"failed to read plugin manifest: {plugin_manifest_real}", file=sys.stderr)
    sys.exit(2)

skill_dir, skill_root = walk_contained(
    plugin_dir,
    ("skills", "higgsfield-prompting"),
    "skill dir",
)
_, refs_root = walk_contained(
    skill_dir,
    ("references",),
    "references dir",
)
if os.path.commonpath([skill_root, refs_root]) != skill_root or refs_root == skill_root:
    print(f"invalid references dir: {os.path.join(skill_dir, 'references')}", file=sys.stderr)
    sys.exit(2)

_, skill_md_real = walk_contained(
    skill_dir,
    ("SKILL.md",),
    "SKILL.md",
    expect_file=True,
)
if os.path.commonpath([skill_root, skill_md_real]) != skill_root or skill_md_real == skill_root:
    print(f"invalid SKILL.md: {os.path.join(skill_dir, 'SKILL.md')}", file=sys.stderr)
    sys.exit(2)
with open(skill_md_real, encoding="utf-8") as sfh:
    skill_text = sfh.read()

ref_re = re.compile(r"\Areferences/[A-Za-z0-9._/-]+\Z")

try:
    with open(catalog_path, encoding="utf-8") as fh:
        data = json.load(fh)
except Exception as exc:
    print(f"FAIL: unreadable catalog {catalog_path}: {exc}", file=sys.stderr)
    sys.exit(1)

if not isinstance(data, dict):
    sys.exit(1)

bad = 0
catalog_ver = data.get("plugin_version")
if catalog_ver != plugin_ver:
    print(f"FAIL: plugin_version mismatch: catalog={catalog_ver} plugin.json={plugin_ver}", file=sys.stderr)
    bad += 1

models = data.get("models")
if not isinstance(models, list):
    sys.exit(1)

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

if bad:
    sys.exit(1)
print(plugin_ver)
PY
)" || py_rc=$?
if [ "$py_rc" -eq 2 ]; then
  exit 2
elif [ "$py_rc" -ne 0 ]; then
  fails=$((fails + 1))
fi

if [ "$LIVE" -eq 1 ]; then
  if [ -n "$LIVE_JSON" ]; then
    case "$LIVE_JSON" in
      /*|./*|../*) ;;
      *) LIVE_JSON="./$LIVE_JSON" ;;
    esac
    [ -f "$LIVE_JSON" ] || { echo "missing live json: $LIVE_JSON" >&2; exit 2; }
    [ -r "$LIVE_JSON" ] || { echo "unreadable live json: $LIVE_JSON" >&2; exit 2; }
    live_data="$(cat < "$LIVE_JSON")" || { echo "failed to read live json: $LIVE_JSON" >&2; exit 2; } # read-sink-ok: the operator names the snapshot; it is only parsed as JSON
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
  "$(jq '.models | length' -- "$CATALOG")" \
  "$(jq -r '.synced_at' -- "$CATALOG")" \
  "$(jq -r '.cli_version' -- "$CATALOG")" \
  "$plugin_ver"
