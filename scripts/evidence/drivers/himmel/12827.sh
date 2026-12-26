#!/usr/bin/env bash
# evidence: the cleaned test files carry no cygpath conversion and the Hermes parity guard suite passes; Telegram accepts a slash-rooted working directory and rejects drive, UNC and relative paths.
# verify: fix
# mutate: scripts/telegram/gate.ts::if (typeof cwd !== "string" || !ABSOLUTE_CWD.test(cwd)) return null;
set -u
# not-shown: macOS, chat delivery, the filesystem, the other product code and tools, and the test files left for a later slice; bun loads the TypeScript source as it is (https://bun.sh/docs/runtime/typescript)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
cd "$ROOT" || fail "no checkout"
bad=""

tests_part() {
    local files f total=0 left=0 out rc
    files="scripts/afk/test-build-plan.sh
scripts/afk/test-morning-report.sh
scripts/afk/test-self-heal.sh
scripts/afk/test-stop-marker.sh
scripts/chief/test-base-status.sh
scripts/chief/test-sweep-cr-threads.sh
scripts/cr/test-file-deferred-issues.sh
scripts/cr/test-hermes-critic.sh
scripts/cr/test-install-cr-gate.sh
scripts/graphify/test-graph-publish.sh
scripts/graphify/test-graph-refresh.sh
scripts/hermes/test-invoke.sh
scripts/hermes/test-parity-guard.sh
scripts/install/test-himmel-ops-plugin-enablement.sh
scripts/install/test-mcp-profile-providers.sh
scripts/install/test-observability-stack-manifest.sh
scripts/lanes/test-worker-pr-open.sh
scripts/lanes/tests/bench-dispatch-luna.test.mjs
scripts/luna/test-backfill-sessions.sh
scripts/luna/test-graphmap-cadence.sh
scripts/luna/test-pipeline-cadence.sh
scripts/luna/test-qmd-cadence.sh
scripts/luna/test-qmd-reindex.sh
scripts/machine-setup/test-install-plugins-autoupdate.sh
scripts/machine-setup/test-install-plugins-diagnostics.sh
scripts/machine-setup/test-reconcile-enabled-plugins.sh
scripts/observability/test-promtool-validation.sh
scripts/setup/test-check-user-slug.sh
scripts/telegram/test-phi-egress-guard-parity.sh
scripts/test-clean-garden-accounting.sh
scripts/test-clean-only.sh
scripts/test-clean-prune-strays.sh
scripts/test-clean-stray-sweep.sh
scripts/test-cr-marker-sweep.sh
scripts/test-himmel-doctor.sh
scripts/test-retitle.sh
scripts/test-sweep-health.sh
scripts/test-user-slug-resolve.sh
scripts/tests/testlib-himmel-doctor.sh"

    echo "tests: cleaned test files that still name cygpath"
    for f in $files; do
        [ -f "$f" ] || fail "$f is absent at this ref"
        total=$((total + 1))
        grep -q 'cygpath' "$f"
        case $? in
            0) left=$((left + 1)); echo "   $f" ;;
            1) ;;
            *) fail "cannot read $f" ;;
        esac
    done
    echo "   $left of $total files"

    echo "tests: bash scripts/hermes/test-parity-guard.sh"
    out="$(bash scripts/hermes/test-parity-guard.sh 2>&1)"
    rc=$?
    printf '%s\n' "$out" | tail -n 4 | sed 's/^/   /'
    echo "   exit $rc"

    [ "$left" -eq 0 ] || bad="$bad cygpath-left"
    { [ "$rc" -eq 0 ] && grep -qx 'ALL PASS' <<<"$out"; } || bad="$bad parity-guard-suite"
}

linux_part() {
    local rc
    command -v bun >/dev/null 2>&1 || fail "no bun"
    echo "linux: the working directory Telegram takes from a group"
    bun -e '
import { cwdForChat } from "./scripts/telegram/gate.ts";
let wrong = 0;
for (const [cwd, expected] of [["/work/a b", "/work/a b"], ["C:/work", null], ["\\\\server\\share", null], ["work", null]]) {
  const actual = cwdForChat({ groups: { "1": { cwd } } }, "1");
  console.log("   " + JSON.stringify({ cwd, actual }));
  if (actual !== expected) wrong = 1;
}
process.exit(wrong);
'
    rc=$?
    [ "$rc" -eq 0 ] || bad="$bad working-directory"
}

tests_part
linux_part

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
