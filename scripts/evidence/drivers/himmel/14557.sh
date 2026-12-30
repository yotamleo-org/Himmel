#!/usr/bin/env bash
# evidence: a ci.yml run that GitHub refused on a push to main opens the main-red issue and names the file
# verify: fix
# mutate: scripts/ci/main-sweep-red-issue.sh::printf '%s\n' "$REFUSED_JOB" >> "$TMP/failed"
# not-shown: GitHub itself (a stand-in answers gh with a refused run and records the calls), the push trigger of the workflow, and macOS
set -u

ROOT="${EVIDENCE_REPO:-$PWD}"
no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
command -v jq >/dev/null 2>&1 || setup "no jq"
work="$(mktemp -d "${TMPDIR:?}/ev-14557.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin" || setup "no folder"
cat > "$work/bin/gh" <<'SH' || setup "no stand-in"
#!/usr/bin/env bash
case "$*" in
  "api "*"/actions/runs?head_sha="*)
    f=""; prev=""
    for a in "$@"; do [ "$prev" = "--jq" ] && f="$a"; prev="$a"; done
    printf '%s' '{"workflow_runs":[{"id":900,"path":".github/workflows/ci.yml","name":".github/workflows/ci.yml"}]}' | jq -r "$f" ;;
  "api "*"/jobs"*|"api "*"/workflows/"*|"api "*"/compare/"*|"label create"*) : ;;
  "api "*"/actions/runs/900"*) echo "1111111 failure run-900" ;;
  "issue list"*) : ;;
  "issue create"*) echo "create" >> "$CALLS" ;;
  *) exit 99 ;;
esac
SH
chmod +x "$work/bin/gh" || setup "stand-in not executable"
: > "$work/calls" || setup "no record file"

out="$(CALLS="$work/calls" PATH="$work/bin:$PATH" GITHUB_REPOSITORY=o/r bash "$ROOT/scripts/ci/main-sweep-red-issue.sh" --refused 1111111 2>&1)"
rc=$?
created="$(grep -c create "$work/calls")"
named="no"
case "$out" in *"failed: GitHub refuses .github/workflows/ci.yml"*) named="yes" ;; esac
echo "exit $rc, issues opened: $created, report names the refused file: $named"
[ "$rc" = 0 ] && [ "$created" = 1 ] && [ "$named" = yes ] || no "the refused run did not open the issue"
echo "EVIDENCE-CLAIM holds"
