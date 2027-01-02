#!/usr/bin/env bash
# scripts/ci/test-ci-main-cron.sh -- regression suite for the full CI run on main.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CI_YML="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
FULL_YML="${FULL_YML:-$ROOT/.github/workflows/main-full.yml}"
NIGHT_YML="${NIGHT_YML:-$ROOT/.github/workflows/proofs-nightly.yml}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

strip() { sed 's/^[[:space:]]*#.*$//; s/[[:space:]][[:space:]]*#.*$//' "$1"; }
stripped="$(strip "$CI_YML")"
night="$(strip "$NIGHT_YML")"

on_block="$(awk '/^on:/ {f=1; next} f && /^[^ ]/ {f=0} f' <<< "$stripped")"
triggers="$(sed -n 's/^  \([a-z_]*\):.*/\1/p' <<< "$on_block" | sort | tr '\n' ' ')"
if [ "$triggers" = "merge_group workflow_dispatch " ]; then ok "ci.yml starts by workflow_dispatch and for a merge queue only"
else bad "ci.yml triggers are '$triggers', expected merge_group and workflow_dispatch"; fi
full_on="$(strip "$FULL_YML" | awk '/^on:/ {f=1; next} f && /^[^ ]/ {f=0} f')"
if [ "$(sed -n 's/^  \([a-z_]*\):.*/\1/p' <<< "$full_on" | sort | tr '\n' ' ')" = "push schedule " ] && grep -q '^    branches: \[main\]$' <<< "$full_on"; then
  ok "main-full.yml starts on a push to main and by schedule"
else bad "main-full.yml does not start on a push to main and by schedule only"; fi

gates="$(awk '
  f && NF { match($0, /^ */); if (RLENGTH > ind) { print; next } f = 0 }
  /^[[:space:]]*(- )?if:/ { print; match($0, /^[[:space:]]*(- )?/); ind = RLENGTH; f = 1 }
' <<< "$stripped")"
if grep -qE "github\.event_name == '(push|schedule)'|github\.event\.schedule" <<< "$gates"; then
  bad "a gate still keys on push or on a schedule"
else ok "no gate keys on push or on a schedule"; fi

if grep -q 'git log --oneline' <<< "$stripped"; then ok "a run lists the merges it covers"
else bad "no merge-range step (git log --oneline prev..HEAD)"; fi

if grep -q '^  guard-corpus-full:' <<< "$stripped"; then bad "the slow guard-corpus replay is still in ci.yml"
else ok "the slow guard-corpus replay is not in ci.yml"; fi
if grep -q '^  guard-corpus-full:' <<< "$night" && grep -q '^    - cron:' <<< "$night" \
  && grep -q 'run: bash scripts/eval/guard-corpus/test-guard-corpus.sh' <<< "$night"; then
  ok "proofs-nightly.yml runs the guard-corpus replay by schedule"
else bad "proofs-nightly.yml does not run the guard-corpus replay by schedule"; fi

# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh" || exit 1
T="$(himmel_tmp_mkdir main-full)" || exit 1
trap 'rm -rf "$T"' EXIT
awk '/^        run: \|$/ {f=1; next} f' "$FULL_YML" | sed 's/^          //' > "$T/count.sh"
cat > "$T/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *"/runs?"*) while [ "$1" != --jq ]; do shift; done; jq -r "$2" "$RUNS" ;;
  *"/compare/"*) echo "$2" > "$RUNS.compared"; echo "$AHEAD" ;;
  "workflow run"*) echo "$*" > "$RUNS.started" ;;
  *) exit 9 ;;
esac
STUB
chmod +x "$T/gh"
count() {
  rm -f "$T/runs.started" "$T/runs.compared"
  printf '{"workflow_runs":%s}' "$3" > "$T/runs"
  PATH="$T:$PATH" RUNS="$T/runs" AHEAD="$2" REPO=o/r EVENT="$1" GITHUB_STEP_SUMMARY="$T/summary" bash "$T/count.sh" > "$T/out" 2>&1 || echo "rc $?"
  cat "$T/runs.started" 2>/dev/null
}
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$3', expected '$2'"; fi; }
last='[{"event":"workflow_dispatch","conclusion":"success","head_sha":"aaa"}]'
use="workflow run ci.yml --repo o/r --ref main -f store=use"
is "one merged commit starts the full run" "$use" "$(count push 1 "$last")"
is "a merge that the last full run already covers starts nothing" "" "$(count push 0 "$last")"
is "a red run counts as the last one" "" "$(count push 0 '[{"event":"workflow_dispatch","conclusion":"failure","head_sha":"aaa"}]')"
is "a run that is under way counts as the last one" "" "$(count push 0 '[{"event":"workflow_dispatch","conclusion":null,"head_sha":"aaa"}]')"
count push 10 '[{"event":"workflow_dispatch","conclusion":"cancelled","head_sha":"bbb"},{"event":"pull_request","conclusion":"success","head_sha":"ccc"},{"event":"workflow_dispatch","conclusion":"success","head_sha":"aaa"}]' > /dev/null
is "a cancelled run and a pull request's run are no full run" "repos/o/r/compare/aaa...main" "$(cat "$T/runs.compared")"
count push 10 '[{"event":"workflow_dispatch","conclusion":"startup_failure","head_sha":"bbb"},{"event":"workflow_dispatch","conclusion":"success","head_sha":"aaa"}]' > /dev/null
is "a run that GitHub could not start is no full run" "repos/o/r/compare/aaa...main" "$(cat "$T/runs.compared")"
count schedule 1 '[{"event":"push","conclusion":"failure","head_sha":"bbb"},{"event":"workflow_dispatch","conclusion":"success","head_sha":"aaa"}]' > /dev/null
is "the red mark of a ci.yml that GitHub refuses is no full run" "repos/o/r/compare/aaa...main" "$(cat "$T/runs.compared")"
is "the night starts it at one commit and leaves the store out" "workflow run ci.yml --repo o/r --ref main -f store=ignore" "$(count schedule 1 "$last")"
is "the night starts nothing when main did not move" "" "$(count schedule 0 "$last")"
is "no earlier run: it starts" "$use" "$(count push 0 '[]')"

starters="$(grep -lE '^[^#]*gh workflow run ci[.]yml' "$ROOT"/.github/workflows/*.yml | sed 's|.*/||' | tr '\n' ' ')"
is "no other workflow starts a second full run for the same merge" "main-full.yml " "$starters"

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
