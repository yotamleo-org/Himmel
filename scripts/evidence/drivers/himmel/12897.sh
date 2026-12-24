#!/usr/bin/env bash
# evidence: When the Telegram bridge poller runs code older than the newest bridge commit, the doctor's stale-bridge warning tells the operator to run the chief-kit restart script, not a raw systemctl restart, and still says the check never restarts anything.
# verify: fix
# mutate: scripts/himmel-doctor.sh::the restart is automatic after station-sync (last restart: $last_fmt)
# not-shown: A real systemd user bus (https://www.freedesktop.org/software/systemd/man/latest/systemctl.html) and a live bridge restart.
set -uo pipefail
umask 077

work=$(mktemp -d "${TMPDIR:?}/c77.XXXXXX") || exit 2 # prim-ok: isolated fixture repo and fake systemctl in the recorder sandbox
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/probe" "$work/claude" "$work/home" "$work/repo/scripts/lib" || exit 2
export HOME="$work/home"

cat > "$work/probe/systemctl" <<'EOF'
#!/bin/sh
if [ "$1 $2" = "--user is-enabled" ]; then echo enabled; exit 0; fi
if [ "$1 $2" = "--user show" ]; then echo @1792000000; exit 0; fi
exit 1
EOF
chmod +x "$work/probe/systemctl" || exit 2

git -C "$work/repo" init -q || exit 2
printf 'x\n' > "$work/repo/scripts/lib/a.sh"
git -C "$work/repo" add -A || exit 2
GIT_AUTHOR_DATE='2026-10-27T10:00:00Z' GIT_COMMITTER_DATE='2026-10-27T10:00:00Z' \
    git -C "$work/repo" -c user.name=t -c user.email=t@t commit -q -m 'fix: lib change' || exit 2

echo '1. bash scripts/himmel-doctor.sh --no-color --only C77 --root <fixture repo newer than the poller start>'
out=$(HIMMEL_DOCTOR_SYSTEMCTL="$work/probe/systemctl" CLAUDE_DIR="$work/claude" HOME="$work/home" \
    bash scripts/himmel-doctor.sh --no-color --only C77 --root "$work/repo" 2>&1)
printf '%s\n' "$out" | grep -A1 'C77-bridge-stale'

grep -q 'WARN C77-bridge-stale' <<< "$out" || { echo 'EVIDENCE-CLAIM fails: no stale-bridge warning'; exit 1; }
grep -qF 'bash scripts/handover/chief-kit/restart-telegram-bridge.sh' <<< "$out" || { echo 'EVIDENCE-CLAIM fails: the hint does not name the restart script'; exit 1; }
grep -qF 'this check never restarts it' <<< "$out" || { echo 'EVIDENCE-CLAIM fails: the hint lost the never-restarts statement'; exit 1; }
grep -qF 'systemctl --user restart' <<< "$out" && { echo 'EVIDENCE-CLAIM fails: the hint still names a raw systemctl restart'; exit 1; }
echo 'EVIDENCE-CLAIM holds'
