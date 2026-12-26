#!/usr/bin/env bash
# evidence: the chief restart and the recovery after a computer restart send the registered T3 chief thread one message, refusing a settled one, and start no chief outside T3.
# verify: feature
# mutate: scripts/station-ops/chief-restart.sh::t3-send.sh" --refuse-settled "$thread"
# not-shown: a live T3 server or Telegram bridge (stubs stand in, https://github.com/pingdotgg/t3code), the approval through the root helper, and a real computer restart
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-12959.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
[ -f scripts/station-ops/chief-restart.sh ] || { echo "setup: chief-restart.sh is absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq is absent"; exit 2; }
bad=""

repo="$w/repo"
mkdir -p "$repo/scripts/t3" "$repo/scripts/handover" "$repo/scripts/telegram" "$w/cp" "$w/bin" "$w/root/var/lib/himmel"
[ -f scripts/t3/chief-thread.sh ] && cp scripts/t3/chief-thread.sh "$repo/scripts/t3/chief-thread.sh"
cat > "$repo/scripts/t3/t3-send.sh" <<EOF
#!/bin/sh
echo "\$1 \$2" >> "$w/sent"
if [ -e "$w/settled" ]; then exit 6; fi
echo "sent \$2 (chief)"
EOF
cat > "$repo/scripts/handover/arm-resume.sh" <<EOF
#!/bin/sh
echo "\$*" >> "$w/armed"
EOF
printf '#!/bin/sh\nexit 0\n' > "$repo/scripts/telegram/restart-bridge.sh"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/systemctl"
chmod +x "$w/bin/systemctl"
printf 'body\n' > "$w/doc.md"
printf '{"v":1,"chiefs":{"chiefdemo":{"mode":"t3","state":"active","threadId":"thr-chief","doc":"%s"}}}\n' "$w/doc.md" > "$w/cp/chief-target.json"
printf '{"user":"%s","doc":"%s","repo":"%s","armed_at":1}\n' "$(id -un)" "$w/doc.md" "$repo" > "$w/root/var/lib/himmel/reboot-recover.json"
one_message() { [ "$(cat "$w/sent" 2>/dev/null)" = "--refuse-settled thr-chief" ] && [ ! -e "$w/armed" ]; }

echo "== chief-restart sends the chief thread a message"
env CP_STATE_DIR="$w/cp" bash scripts/station-ops/chief-restart.sh --id ev1 --operator-user "$(id -un)" --session other \
    --chief chiefdemo --doc "$w/doc.md" --repo "$repo" >/dev/null 2>&1
if one_message; then echo "   one message, nothing started"; else bad="$bad restart-not-sent"; fi

echo "== a settled chief thread is reported, not sent"
: > "$w/settled"
out=$(env CP_STATE_DIR="$w/cp" bash scripts/station-ops/chief-restart.sh --id ev2 --operator-user "$(id -un)" --session other \
    --chief chiefdemo --doc "$w/doc.md" --repo "$repo" 2>&1)
rc=$?
if [ "$rc" -ne 0 ] && grep -qF 'is settled' <<<"$out"; then echo "   refused"; else bad="$bad settled-not-reported"; fi
rm -f "$w/settled"

echo "== the recovery after a computer restart sends the same kind of message"
rm -f "$w/sent" "$w/armed"
env CP_STATE_DIR="$w/cp" PATH="$w/bin:$PATH" HIMMEL_RECOVER_ROOT="$w/root" HIMMEL_RECOVER_STATE="$w/state" \
    HIMMEL_RECOVER_T3_PROBE=true HIMMEL_RECOVER_T3_WAIT=1 TELEGRAM_ENV="$w/none" \
    bash scripts/station-ops/recover.sh >/dev/null 2>&1
if one_message; then echo "   one message, nothing started"; else bad="$bad recovery-not-sent"; fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
