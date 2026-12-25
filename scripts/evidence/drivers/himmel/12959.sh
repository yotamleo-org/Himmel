#!/usr/bin/env bash
# evidence: /arm sends the handover to the registered T3 chief thread, refusing a settled one and a clock time, and a T3 Claude launch on a spent budget is refused; the legacy suites and the emergency brake stay retired.
# verify: feature
# mutate: scripts/t3/launch-preflight.sh::check_claude_bank "$brief" "$model"; return 0
# not-shown: a live T3 server or Telegram bridge (stubs stand in, https://github.com/pingdotgg/t3code), the break-glass sends, and the suites the --list plan names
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

echo "== /arm sends to the chief thread and refuses a clock time"
mkdir -p "$w/docs"
printf 'body\n' > "$w/docs/h.md"
cat > "$w/send" <<EOF
#!/bin/sh
echo "\$1 \$2" >> "$w/sent"
if [ -e "$w/settled" ]; then exit 6; fi
echo "sent \$2 (chief)"
EOF
printf '#!/bin/sh\necho thr-chief\n' > "$w/thread"
printf '#!/bin/sh\necho SKIPPED-BANK\n' > "$w/spent"
printf '#!/bin/sh\nexit 0\n' > "$w/lint"
printf '#!/bin/sh\nexit 3\n' > "$w/no-arm"
chmod +x "$w/send" "$w/thread" "$w/spent" "$w/lint" "$w/no-arm"
arm() {
    env HANDOVER_DIR="$w/docs" AUTO_ACTION_SEND_CMD="$w/send" AUTO_ACTION_THREAD_CMD="$w/thread" AUTO_ACTION_ARM_CMD="$w/no-arm" \
        bash scripts/telegram/auto-action.sh arm-resume "$w/docs/h.md" "$1" >/dev/null 2>"$w/err"
}
: > "$w/sent"
if arm smart && grep -qF -e '--refuse-settled thr-chief' "$w/sent"; then echo "   sent"; else bad="$bad arm-not-sent"; fi
: > "$w/sent"
if ! arm 02:00 && [ ! -s "$w/sent" ]; then echo "   clock time refused"; else bad="$bad arm-clock-time-accepted"; fi
: > "$w/settled"
if ! arm smart && grep -qF 'the chief thread is settled' "$w/err"; then echo "   settled thread reported as not sent"; else bad="$bad arm-settled-accepted"; fi
rm -f "$w/settled"

echo "== a Claude launch on a spent budget is refused"
printf '# ACME-1\nROUTE: build\n' > "$w/brief.md"
out=$(env LAUNCH_PREFLIGHT_NO_FETCH=1 LAUNCH_PREFLIGHT_LINT="$w/lint" LAUNCH_PREFLIGHT_USAGE_PREFLIGHT="$w/spent" \
    bash scripts/t3/launch-preflight.sh check "$w/brief.md" --instance claudeAgent_x 2>&1)
rc=$?
if [ "$rc" -ne 0 ] && grep -qF 'PREFLIGHT BANK defer lane=native' <<<"$out"; then echo "   refused"; else bad="$bad spent-budget-launched"; fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
