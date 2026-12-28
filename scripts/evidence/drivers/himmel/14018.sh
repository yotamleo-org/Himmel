#!/usr/bin/env bash
# evidence: the unused CI job queue, its CI job and active lease models are gone. The other packages of the matrix are unchanged.
# not-shown: a hosted CI run, and the required check leaving the rules for main
# verify: fix
# mutate: scripts/qa/model-registry.json::"spec": "model-check/protocol-ci-lease-*/inputs/*.tla"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

bad=()
echo "1. package, helper and page in the repository archive"
check_absent() {
    local entry="$1" label="$2"
    if [ -e "$entry" ] || [ -L "$entry" ]; then
        echo "$label present."
        bad+=("$label still present")
    else
        echo "$label absent."
    fi
}
shopt -s dotglob nullglob
entries=(scripts/ci-orchestrator/*)
if [[ ! -L scripts/ci-orchestrator && ${#entries[@]} == 1 &&
      ${entries[0]} == scripts/ci-orchestrator/.npmrc && -f ${entries[0]} && ! -L ${entries[0]} ]]; then
    echo "package absent. Only the npm configuration remains."
else
    check_absent scripts/ci-orchestrator package
fi
check_absent scripts/lib/ci-queue-ledger-path.sh helper
check_absent docs/internals/ci-orchestrator.md page

pkgs="$(awk '
    /^  [A-Za-z0-9_-]+:$/ { job = ($0 == "  node-suites:") }
    job && /^        pkg: \[/ { sub(/^[^[]*\[/, ""); sub(/\].*/, ""); gsub(/, */, "\n"); print }
    job && /^          - pkg: / { print $3 }
' .github/workflows/ci.yml)" || fail "could not read ci.yml"
[ -n "$pkgs" ] || fail "no package found in the node-suites matrix"
got="${pkgs//$'\n'/ }"
echo "2. node-suites matrix: [$got]"
want="jira bitbucket himmel-run himmel-gh himmel-jira himmel-bus luna-mcp jira-node22-floor"
[ "$got" = "$want" ] || bad+=("the matrix is not the base list without ci-orchestrator")

if jq -e 'any(.not_registered[]; .spec == "model-check/protocol-ci-lease-*/inputs/*.tla")
    and all(.models[]; all(.. | strings; contains("scripts/ci-orchestrator/") | not))' \
    scripts/qa/model-registry.json >/dev/null; then
    echo "3. lease models retired."
else
    echo "3. lease model retirement failed."
    bad+=("the lease models must be retired")
fi

[ "${#bad[@]}" -eq 0 ] || fail "$(printf '%s; ' "${bad[@]}")"
echo "EVIDENCE-CLAIM holds"
exit 0
