#!/usr/bin/env bash
# scripts/ci/test-workflow-red-workflow.sh -- shape guard for
# .github/workflows/workflow-red.yml: the reporter that runs
# scripts/ci/workflow-red-issue.sh after each completed run of a tracked
# workflow. Text assertions over the workflow with comments stripped; no network.
#
# It pins what makes the reporter safe and complete: the trigger names exactly
# the workflows in workflow-red-list.txt (each a real workflow `name:`, CI not
# among them), completed runs only, pull_request runs gated out, issues: write
# without any write to code, the default-branch checkout, serialised without
# cancelling, and the script run with the run id.
#
#
# Usage: bash scripts/ci/test-workflow-red-workflow.sh
# Env:   WORKFLOW_RED_YML  workflow under test (default: the tracked file).
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WF="${WORKFLOW_RED_YML:-$ROOT/.github/workflows/workflow-red.yml}"
LIST="$ROOT/scripts/ci/workflow-red-list.txt"
WFDIR="$ROOT/.github/workflows"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

if [ ! -f "$WF" ]; then
  bad "workflow file missing: $WF"
  echo "$fails check(s) failed." >&2
  exit 1
fi

s="$(sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]][[:space:]]*#.*$//' "$WF")"
has() { grep -Eq -- "$1" <<< "$s"; }

trig="$(sed -n 's/^[[:space:]]*workflows: \[\(.*\)\][[:space:]]*$/\1/p' <<< "$s" | head -n 1 | tr ',' '\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' | sort)"
listed="$(sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*$/d' "$LIST" | sort)"
if [ -n "$trig" ] && [ "$trig" = "$listed" ]; then
  ok "workflow_run trigger names exactly the workflows in workflow-red-list.txt"
else
  bad "trigger list differs from workflow-red-list.txt; trigger: $trig; list: $listed"
fi

while IFS= read -r name; do
  [ -n "$name" ] || continue
  if grep -Eqx "name: \"?$(printf '%s' "$name" | sed 's/[][()\.*^$+?|{}]/\\&/g')\"?" "$WFDIR"/*.yml; then
    ok "'$name' is a real workflow name"
  else
    bad "'$name' matches no workflow's name:"
  fi
done <<< "$listed"
ci_name="$(sed -n 's/^name:[[:space:]]*//p' "$WFDIR/ci.yml" | head -n 1)"
if grep -Fxq "$ci_name" <<< "$listed"; then bad "CI must stay out of the list (main-sweep-red.yml owns it)"; else ok "CI is not tracked here (main-red keeps it)"; fi

unaccounted() {
  python3 -I - "$1" "$2" <<'PY'
import glob, os, sys, yaml
with open(sys.argv[2], encoding="utf-8") as h:
    lines = h.read().splitlines()
listed = {l for l in lines if l and not l.startswith("#")}
for path in sorted(glob.glob(os.path.join(sys.argv[1], "*.yml")) + glob.glob(os.path.join(sys.argv[1], "*.yaml"))):
    with open(path, encoding="utf-8") as h:
        doc = yaml.safe_load(h)
    on = doc.get("on", doc.get(True))
    if "schedule" not in ([on] if isinstance(on, str) else on):
        continue
    name = str(doc.get("name") or "")
    mark = "# not-listed: %s -- " % name
    if not name:
        print("%s (no name:)" % os.path.basename(path))
    elif name not in listed and not any(l.startswith(mark) and l[len(mark):].strip() for l in lines):
        print(name)
PY
}
if ! missing="$(unaccounted "$WFDIR" "$LIST")"; then
  bad "the scheduled workflows could not be read (python3 with yaml is required)"
elif [ -z "$missing" ]; then
  ok "every scheduled workflow is listed or named as not listed with a reason"
else
  bad "scheduled workflows neither listed nor named with a reason in workflow-red-list.txt: $missing"
fi
# shellcheck source=../lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/himmel-tmp.sh" || { echo "FAIL - cannot load himmel-tmp.sh" >&2; exit 1; }
TMP="$(himmel_tmp_mkdir workflow-red)" || { echo "FAIL - no disk temp root" >&2; exit 1; }
if [ -z "$TMP" ] || [ ! -d "$TMP" ]; then echo "FAIL - no temp dir" >&2; exit 1; fi
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/block" "$TMP/flow" "$TMP/broken" || { echo "FAIL - no control dirs" >&2; exit 1; }
printf 'name: planted-nightly\non:\n  schedule:\n    - cron: "1 1 * * *"\n' > "$TMP/block/planted.yml"
printf "name: 'planted-nightly' # nightly\non: {schedule: [{cron: '1 1 * * *'}]}\n" > "$TMP/flow/planted.yaml"
printf 'name: [\n' > "$TMP/broken/planted.yml"
printf '# not-listed: planted-nightly --  \n' > "$TMP/no-reason.txt"
printf '# not-listed: planted-nightly -- it files its own issue\n' > "$TMP/reason.txt"
control=1
for d in "$TMP/block" "$TMP/flow"; do
  [ "$(unaccounted "$d" "$LIST")" = planted-nightly ] || control=0
  [ "$(unaccounted "$d" "$TMP/no-reason.txt")" = planted-nightly ] || control=0
  [ -z "$(unaccounted "$d" "$TMP/reason.txt")" ] || control=0
done
if unaccounted "$TMP/broken" "$LIST" > /dev/null 2>&1; then control=0; fi
if [ "$control" -eq 1 ]; then
  ok "control: a planted scheduled workflow, block or flow style, is refused until listed or given a reason; an unreadable one fails"
else
  bad "control: the planted scheduled workflow was not judged as expected"
fi

if has '^[[:space:]]+types: \[completed\]'; then ok "fires on completed runs only"; else bad "types must be [completed]"; fi
if has "github.event.workflow_run.event != 'pull_request'"; then ok "job is gated off pull_request runs"; else bad "job must skip pull_request runs"; fi

perms="$(awk '/^permissions:/ {f=1; next} f && /^[a-z]/ {f=0} f' <<< "$s")"
if grep -Eq 'issues: write' <<< "$perms" && grep -Eq 'contents: read' <<< "$perms" \
   && ! grep -Eq 'contents: write|pull-requests: write|actions: write' <<< "$perms"; then
  ok "permissions: issues write, contents read, no code write"
else
  bad "permissions must be issues: write + contents: read only"
fi

if has 'uses: actions/checkout@' && ! has 'ref:' && ! has 'head_sha'; then
  ok "checks out the default branch, never the triggering sha"
else
  bad "checkout must take no ref / head_sha"
fi
if has 'group: workflow-red-.*workflow_run\.name.*workflow_run\.head_branch'; then ok "concurrency group is per workflow and branch (no cross-drop of pending reports)"; else bad "concurrency group must include workflow_run.name and head_branch"; fi
if has 'cancel-in-progress: false'; then ok "reports serialise without cancelling"; else bad "concurrency must not cancel in progress"; fi
if has 'scripts/ci/workflow-red-issue\.sh "\$\{\{ github\.event\.workflow_run\.id \}\}"'; then ok "runs the script with the run id"; else bad "must run workflow-red-issue.sh with the run id"; fi

echo
if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed." >&2; exit 1; fi
echo "all passed."
