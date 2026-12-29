#!/usr/bin/env bash
# evidence: ShellCheck over the 13 hot non-hook scripts (including tick.sh) peaks under 1 GiB of memory, where it peaked over 6 GiB before, and reports no finding beyond those the hook's ShellCheck does not emit.
# not-shown: scripts/handover/chief/test-chief.sh (pre-existing bwrap UID-65534 failure; its chief.sh target is being retired), the 3 scripts/hooks/* heavy scripts (separate maintainer-hooks slice), the hook's pinned ShellCheck 0.11.0 (the sandbox runs its own ShellCheck), and the full closure cache/micro-bin slice
# mutate: scripts/evidence/drivers/himmel/12838.check.py::cmd = ["shellcheck", "-f", "gcc", "-e", "SC1091,SC2209,SC2336,SC2337", *sys.argv[1:]]
set -uo pipefail

unset SHELLCHECK_OPTS
check="scripts/evidence/drivers/himmel/12838.check.py"
files=(
    scripts/handover/chief-kit/tick.sh
    scripts/handover/chief-kit/testlib-next-dispatchable-predicates.sh
    scripts/cr/review-round.sh
    scripts/handover/chief-kit/headed-arm-worker.sh
    scripts/handover/chief-kit/chief-wait.sh
    scripts/handover/chief-kit/ready-check.sh
    scripts/handover/arm-resume.sh
    scripts/handover/merge-on-green.sh
    scripts/handover/chief-kit/go.sh
    scripts/uninstall.sh
    scripts/cr/impacted-suites.sh
    scripts/ci/run-shell-tests.sh
    scripts/cr/critic-panel.sh
)
command -v shellcheck > /dev/null || { echo "EVIDENCE-CLAIM fails: shellcheck is missing"; exit 1; }

peak="$(python3 -I -c '
import subprocess, sys
from resource import RUSAGE_CHILDREN, getrusage
subprocess.run(["shellcheck", "-e", "SC1091", "-f", "gcc", *sys.argv[1:]], capture_output=True)
usage = getrusage(RUSAGE_CHILDREN)
rss = usage.ru_maxrss
print(rss // (1024 * 1024) if sys.platform == "darwin" else rss // 1024)
' "${files[@]}")" || { echo "EVIDENCE-CLAIM fails: the memory probe did not run"; exit 1; }

echo "shellcheck peak RSS: ${peak} MiB"
[ "$peak" -lt 1024 ] 2> /dev/null || { echo "EVIDENCE-CLAIM fails: peak ${peak} MiB is not under 1024 MiB"; exit 1; }

python3 -I "$check" "${files[@]}" || { echo "EVIDENCE-CLAIM fails: shellcheck was killed or reported a finding"; exit 1; }

echo "EVIDENCE-CLAIM holds"
