#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
#
# Usage: bash scripts/ci/test-budget-watch-workflow.sh
# Exit: 0 all cases passed, 1 at least one failed.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WF="$ROOT/.github/workflows/budget-watch.yml"
LIST="$ROOT/scripts/ci/workflow-red-list.txt"
RED_WF="$ROOT/.github/workflows/workflow-red.yml"
CI_WF="$ROOT/.github/workflows/ci.yml"
UPLOAD_PIN=cf430e030ddbb5b0abf93d22962f4752f3646cd9
fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

strip_comments() { sed -e 's/^[[:space:]]*#.*$//' -e 's/[[:space:]][[:space:]]*#.*$//' "$1"; }

step_of() {
    awk -v re="$1" '
        /^      - / { if (buf ~ re) { printf "%s", buf; found = 1; exit } buf = "" }
        { buf = buf $0 "\n" }
        END { if (!found && buf ~ re) printf "%s", buf }' # pipefail-ok: small input
}

check_file() {
    local f="$1" list="$2" redwf="$3" ci="$4" s events perms step n
    [ -f "$f" ] || { echo "workflow-missing"; return; }
    [ -f "$list" ] && [ -r "$list" ] && [ -f "$redwf" ] && [ -r "$redwf" ] && [ -f "$ci" ] && [ -r "$ci" ] || { echo "input-missing"; return; }
    s=$(strip_comments "$f")
    grep -qE '^name:[[:space:]]*budget-watch[[:space:]]*$' <<< "$s" || echo "name-not-budget-watch"
    events=$(awk '/^on:/{f=1;next} /^[^[:space:]]/{f=0} f && /^  [a-z_]+:/{sub(/:.*/,"");gsub(/ /,"");print}' <<< "$s" | sort | tr '\n' ' ') # pipefail-ok: small input
    [ "$events" = "schedule workflow_dispatch " ] || echo "bad-trigger"
    grep -qE "^[[:space:]]+-[[:space:]]*cron:[[:space:]]*'23 5 \\* \\* \\*'" <<< "$s" || echo "bad-trigger"
    perms=$(awk '/^permissions:/{f=1;next} /^[^[:space:]]/{f=0} f && NF' <<< "$s" | sed 's/^[[:space:]]*//' | sort | tr '\n' ' ') # pipefail-ok: small input
    [ "$perms" = "actions: read contents: read issues: write " ] || echo "bad-permissions"
    grep -qE '^    permissions:' <<< "$s" && echo "bad-permissions"
    step=$(step_of 'budgets\.mjs issue' <<< "$s")
    grep -qE "^        if:[[:space:]]*github\\.ref == 'refs/heads/main'[[:space:]]*\$" <<< "$step" || echo "issue-step-not-main-only"
    n=$(grep -cE 'budgets\.mjs issue' <<< "$s") # pipefail-ok: small input
    [ "$n" -eq 1 ] || echo "issue-step-not-main-only"
    for pat in 'gh api' 'budgets\.mjs nightly' 'budgets\.mjs issue'; do
        step=$(step_of "$pat" <<< "$s")
        [ -n "$step" ] || { echo "gh-token"; continue; }
        grep -qF "GH_TOKEN: \${{ github.token }}" <<< "$step" || echo "gh-token"
    done
    grep -qE 'git (commit|push)|contents:[[:space:]]*write|persist-credentials:[[:space:]]*true' <<< "$s" && echo "commits-or-pushes"
    grep -qE 'continue-on-error' <<< "$s" && echo "continue-on-error"
    grep -qE '\$\{\{[[:space:]]*secrets\.' <<< "$s" && echo "secrets-interpolated"
    grep -qE '^    timeout-minutes:[[:space:]]*10[[:space:]]*$' <<< "$s" || echo "no-timeout"
    grep -qxF 'budget-watch' "$list" && echo "on-red-list"
    grep -qF 'budget-watch' "$redwf" && echo "on-red-list"
    grep -qE 'budget-watch|budgets\.mjs nightly' "$ci" && echo "in-ci-yml"
    step=$(step_of "actions/upload-artifact@" <<< "$s")
    grep -qE "uses:[[:space:]]*actions/upload-artifact@$UPLOAD_PIN([[:space:]]|\$)" <<< "$step" || echo "artifact-retention"
    grep -qE '^[[:space:]]+name:[[:space:]]*budget-series[[:space:]]*$' <<< "$step" || echo "artifact-retention"
    grep -qE '^[[:space:]]+retention-days:[[:space:]]*90[[:space:]]*$' <<< "$step" || echo "artifact-retention"
    grep -qE '^[[:space:]]+overwrite:[[:space:]]*true[[:space:]]*$' <<< "$step" || echo "artifact-no-overwrite"
    step=$(step_of 'actions/checkout@' <<< "$s")
    grep -qE '^[[:space:]]+persist-credentials:[[:space:]]*false[[:space:]]*$' <<< "$step" || echo "checkout-persists-credentials"
    # shellcheck disable=SC2016
    grep -qF 'ref: ${{ github.ref }}' <<< "$step" || echo "checkout-not-branch-tip"
    grep -qF '.workflow_run.head_repository_id == .workflow_run.repository_id' <<< "$s" || echo "fork-artifact-plant"
    grep -qF '.workflow_run.repository_id != null' <<< "$s" || echo "fork-artifact-plant"
    grep -qE 'GITHUB_SHA' <<< "$s" && echo "sha-from-trigger"
    grep -qF 'git rev-parse HEAD' <<< "$s" || echo "sha-from-trigger"
    grep -E '^[[:space:]]*(-[[:space:]]+)?uses:' <<< "$s" | grep -vE 'uses:[[:space:]]*\./' | grep -qvE 'uses:[[:space:]]*[A-Za-z0-9_./-]+@[0-9a-f]{40}([[:space:]]|$)' && echo "unpinned-action" # pipefail-ok: small input
    grep -qE 'uses:[[:space:]]*actions/checkout@' <<< "$s" || echo "no-checkout"
}

got=$(check_file "$WF" "$LIST" "$RED_WF" "$CI_WF")
if [ -z "$got" ]; then ok "budget-watch.yml satisfies every property"; else bad "budget-watch.yml violates: ${got//$'\n'/ }"; fi

tmp=$(mktemp -d "${TMPDIR:-.}/bw-wf.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT

mutate() {
    local want="$1" expr="$2" out
    sed -e "$expr" "$WF" > "$tmp/m.yml"
    cmp -s "$WF" "$tmp/m.yml" && { bad "control: $want mutation changed nothing"; return; }
    out=$(check_file "$tmp/m.yml" "$LIST" "$RED_WF" "$CI_WF")
    if grep -qx "$want" <<< "$out"; then ok "control: $want detected"; else bad "control: $want NOT detected"; fi
}

mutate name-not-budget-watch 's#^name: budget-watch#name: CI budget#'
mutate bad-trigger 's#^  workflow_dispatch:#  push:\n  workflow_dispatch:#'
mutate bad-trigger 's#^  workflow_dispatch:#  pull_request:\n  workflow_dispatch:#'
mutate bad-permissions 's#^  contents: read#  contents: write#'
mutate bad-permissions 's#^  actions: read#  actions: write#'
mutate bad-permissions 's#^  issues: write#  issues: write\n  pull-requests: write#'
mutate issue-step-not-main-only "/^        if: github.ref == 'refs\/heads\/main'\$/d"
mutate issue-step-not-main-only "s#^        if: github.ref == 'refs/heads/main'#        if: always()#"
mutate gh-token '/^      - name: Fetch the previous series/,/^        run:/s#^          GH_TOKEN:.*#          X: y#'
mutate gh-token '/^      - name: Measure main/,/^        run:/s#^          GH_TOKEN:.*#          X: y#'
mutate gh-token '/^      - name: Open, refresh or close the issue/,/^        run:/s#^          GH_TOKEN:.*#          X: y#'
mutate commits-or-pushes 's#^      - name: Open, refresh or close the issue#      - name: Push\n        run: git push\n      - name: Open, refresh or close the issue#'
mutate commits-or-pushes 's#persist-credentials: false#persist-credentials: true#'
mutate continue-on-error 's#^      - name: Measure main#      - name: Measure main\n        continue-on-error: true#'
# shellcheck disable=SC2016
mutate secrets-interpolated 's#\${{ github.token }}#${{ secrets.GITHUB_TOKEN }}#'
mutate no-timeout 's#^    timeout-minutes: 10#    timeout: 10#'
mutate artifact-no-overwrite 's#overwrite: true#overwrite: false#'
mutate checkout-persists-credentials '/persist-credentials: false/d'
# shellcheck disable=SC2016
mutate checkout-not-branch-tip '/ref: ${{ github.ref }}/d'
# shellcheck disable=SC2016
mutate sha-from-trigger 's#git rev-parse HEAD#printf %s "$GITHUB_SHA"#'
# shellcheck disable=SC2016
mutate sha-from-trigger 's#git rev-parse HEAD#printf %s ${{ github.sha }}#'
mutate fork-artifact-plant 's# and .workflow_run.head_repository_id == .workflow_run.repository_id##'
mutate fork-artifact-plant 's# and .workflow_run.repository_id != null##'
mkdir "$tmp/dir-as-list"
out=$(check_file "$WF" "$tmp/dir-as-list" "$RED_WF" "$CI_WF")
if grep -qx input-missing <<< "$out"; then ok "control: input-missing detected (directory)"; else bad "control: input-missing NOT detected (directory)"; fi
mutate artifact-retention 's#retention-days: 90#retention-days: 5#'
mutate artifact-retention 's#actions/upload-artifact@[0-9a-f]\{40\}#actions/upload-artifact@0000000000000000000000000000000000000000#'
mutate unpinned-action 's#actions/setup-node@[0-9a-f]\{40\}#actions/setup-node@v7#'
mutate unpinned-action 's#actions/checkout@[0-9a-f]\{40\}#actions/checkout@v7#'

cp "$LIST" "$tmp/list.txt"; echo budget-watch >> "$tmp/list.txt"
out=$(check_file "$WF" "$tmp/list.txt" "$RED_WF" "$CI_WF")
if grep -qx on-red-list <<< "$out"; then ok "control: on-red-list detected (list)"; else bad "control: on-red-list NOT detected (list)"; fi
cp "$RED_WF" "$tmp/red.yml"; echo '      - budget-watch' >> "$tmp/red.yml"
out=$(check_file "$WF" "$LIST" "$tmp/red.yml" "$CI_WF")
if grep -qx on-red-list <<< "$out"; then ok "control: on-red-list detected (workflow-red.yml)"; else bad "control: on-red-list NOT detected (workflow-red.yml)"; fi
out=$(check_file "$WF" "$tmp/no-such-list.txt" "$RED_WF" "$CI_WF")
if grep -qx input-missing <<< "$out"; then ok "control: input-missing detected"; else bad "control: input-missing NOT detected"; fi
cp "$CI_WF" "$tmp/ci.yml"; printf '  budget-watch:\n    runs-on: ubuntu-24.04\n' >> "$tmp/ci.yml"
out=$(check_file "$WF" "$LIST" "$RED_WF" "$tmp/ci.yml")
if grep -qx in-ci-yml <<< "$out"; then ok "control: in-ci-yml detected"; else bad "control: in-ci-yml NOT detected"; fi

if bash "$ROOT/scripts/ci/check-actions-pinned.sh" "$ROOT/.github" > "$tmp/pinned.out" 2>&1; then ok "check-actions-pinned.sh passes"; else bad "check-actions-pinned.sh: $(cat "$tmp/pinned.out")"; fi
if bash "$ROOT/scripts/ci/check-no-secrets.sh" "$ROOT/.github/workflows" > "$tmp/secrets.out" 2>&1; then ok "check-no-secrets.sh passes"; else bad "check-no-secrets.sh: $(cat "$tmp/secrets.out")"; fi

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
