#!/usr/bin/env bash
# evidence: scripts whose usage text was only a header comment now print it for --help and exit 0.
# verify: fix
# mutate: scripts/cr/escape-classes.sh::Usage: escape-classes.sh
# not-shown: scripts that ignore --help before this change, and the folders not in this change (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
tree=$(pwd)
fails=""

check() {
    local run="$1" path="$2" want="$3" out rc
    out=$(CLAUDECODE='' "$run" "$tree/$path" --help 2>/dev/null </dev/null)
    rc=$?
    case "$out" in
        *"$want"*) ;;
        *) fails="$fails $path text;" ;;
    esac
    [ "$rc" = 0 ] || fails="$fails $path exit $rc;"
    echo "$path: exit $rc"
}

s=scripts
check bash $s/merge-public-on-green.sh 'Usage: merge-public-on-green.sh <pr> <sha> [--dry-run]'
check bash $s/plugin-test.sh 'Usage: bash scripts/plugin-test.sh <plugin>'
check bash $s/preflight-adopter.sh 'bash scripts/preflight-adopter.sh [--strict] [--no-vault]'
check bash $s/sessions-reindex.sh 'Usage: sessions-reindex.sh [--vault <path>]'

s=scripts/cr
check bash $s/base-history-gate.sh 'base-history-gate.sh [--base <ref>]'
check bash $s/cr-round-metrics.sh 'cr-round-metrics.sh --check-slices'
check bash $s/cr-trigger-ledger.sh 'cr-trigger-ledger.sh alert-once <key>'
check bash $s/cr-tune.sh 'cr-tune.sh [--window N]'
check bash $s/mark-deferred-escape.sh 'mark-deferred-escape.sh <fix-key>'
check bash $s/retrigger-ci.sh 'retrigger-ci.sh <pr-number>'
check bash $s/standards-cadence.sh 'standards-cadence.sh [--since <N>d]'
check bash $s/test-suite-file-selection.sh 'test-suite-file-selection.sh [--fixtures-only'
out=$(bash $s/class-recurrence.sh --help 2>&1 </dev/null)
rc=$?
case "$out" in *'class-recurrence.sh [--days N]'*) ;; *) fails="$fails class-recurrence.sh text;" ;; esac
[ "$rc" = 0 ] || fails="$fails class-recurrence.sh exit $rc;"
echo "$s/class-recurrence.sh: exit $rc"

check_guarded_help() {
    local path="$1" want="$2"
    awk 'index($0,"--help)"){b=1;last=""} b {l=$0; end=sub(/;;[[:space:]]*(#.*)?$/,"",l); if (l !~ /^[[:space:]]*$/) last=l; if (end) {if (last ~ /^[[:space:]]*exit 0[[:space:]]*$/) ok=1; b=0}} END{exit !ok}' "$tree/$path" || { fails="$fails $path help branch does not exit;"; return; }
    check bash "$path" "$want"
}

# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || exit 2
stub=$(tmpdir) || exit 2
trap 'rm -rf "$stub"' EXIT
ln -s /bin/false "$stub/ssh" || exit 2
PATH="$stub:$PATH" check_guarded_help scripts/test-luna-upgrade-vm.sh 'Usage: bash scripts/test-luna-upgrade-vm.sh [user@host] [port] [identity]'
PATH="$stub:$PATH" check_guarded_help scripts/test-tarball-install-vm.sh 'Usage: bash scripts/test-tarball-install-vm.sh [user@host] [port] [identity]'
check_guarded_help scripts/ci/test-snyk-weekly-workflow.sh 'Env:   SNYK_WEEKLY_YML'
check_guarded_help scripts/ci/test-workflow-red-workflow.sh 'Env:   WORKFLOW_RED_YML'
check_guarded_help scripts/cr/advisory-rows.sh 'advisory-rows.sh [<critics.json>]'
check_guarded_help scripts/cr/doc-freshness-advisory.sh 'Stdout contract'
check_guarded_help scripts/cr/escape-classes.sh 'Usage: escape-classes.sh'

if [ -n "$fails" ]; then
    echo "EVIDENCE-CLAIM fails:$fails"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
