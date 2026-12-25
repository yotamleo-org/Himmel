#!/usr/bin/env bash
# evidence: the PR-tier shell-suite plan skips the legacy headed, waiter and tick suites that now carry a local row, and still runs a trust-path suite; the emergency-brake script, brake gate and Telegram brake route are gone.
# mutate: scripts/cr/pr-check-context.sh::':(top)scripts/telegram/peer-notify-route.ts'
# not-shown: the suites themselves; the runner prints its run/skip plan with --list and runs nothing
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-12959.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
[ -f scripts/ci/run-shell-tests.sh ] || { echo "setup: run-shell-tests.sh is absent"; exit 2; }

env SUITE_TIER_MODE=pr bash scripts/ci/run-shell-tests.sh --list >"$w/plan" || { echo "setup: the runner --list failed"; exit 2; }
bad=""

echo "== a legacy relay-launch suite is skipped in the PR plan"
line=$(grep -F 'scripts/t3/test-relay-launch.sh' "$w/plan" || true)
if grep -qi 'skip' <<<"$line"; then
    echo "   skipped"
else
    bad="$bad relay-launch-not-skipped"
fi

echo "== a trust-path suite is not skipped"
if ! grep -qF 'scripts/lib/test-register-auto-arm-hook.sh' "$w/plan"; then
    bad="$bad trust-path-absent"
elif line=$(grep -F 'scripts/lib/test-register-auto-arm-hook.sh' "$w/plan" || true); grep -qi 'skip' <<<"$line"; then
    bad="$bad trust-path-skipped"
else
    echo "   not skipped"
fi

echo "== the emergency-brake and its Telegram route are retired"
for f in scripts/mission-control/emergency-brake.py scripts/lib/brake-gate.sh scripts/telegram/brake-route.ts; do
    if [ -e "$f" ]; then
        bad="$bad brake-file-present:$f"
    fi
done
if grep -qi 'brake' scripts/telegram/router.ts scripts/telegram/poller.ts; then
    bad="$bad telegram-brake-wiring-remains"
else
    echo "   retired"
fi
if grep -qF 'brake-route' scripts/cr/pr-check-context.sh; then
    bad="$bad cr-pathspec-names-brake-route"
elif ! grep -qF "':(top)scripts/telegram/peer-notify-route.ts'" scripts/cr/pr-check-context.sh; then
    bad="$bad cr-pathspec-lost-peer-notify-route"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
