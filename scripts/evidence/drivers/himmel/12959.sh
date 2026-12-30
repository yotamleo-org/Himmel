#!/usr/bin/env bash
# evidence: a session over the usage cap is stopped once, also when the same reset is written another way, and nothing is scheduled; hop prints the command to run and the schedule guard no longer exempts the removed resume script; the chief restart and the recovery after a computer restart still send the registered T3 chief thread one message, refusing a settled one; the model wording check passes on the real tree, with no row left for the removed command page.
# verify: fix
# mutate: scripts/models/wording-sites.json::"why": "a lane setting"
# not-shown: a live Claude session and a real scheduler daemon (https://man7.org/linux/man-pages/man1/at.1p.html); claude, at and crontab are stubs here
# not-shown: a live T3 server or Telegram bridge (stubs stand in, https://github.com/pingdotgg/t3code), the approval through the root helper, and a real computer restart
set -u
unset CLAUDE_CODE_ENTRYPOINT HIMMEL_ARMED_RELAUNCH AUTO_ARM_DISABLE AUTO_ARM_SUBAGENT_DISABLE AUTO_ARM_THRESHOLD AUTO_ARM_MAX_CACHE_AGE AUTO_ARM_STALE_ESCALATE_AGE AUTO_ARM_STALE_MIN_CHECKS

broke() { echo "EVIDENCE-HARNESS error: $1"; exit 2; }

cd "${EVIDENCE_REPO:-.}" || broke "no checkout"
tree="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12959.XXXXXX")" || broke "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/notes/tester" "$w/s1" "$w/s2" "$w/bin" "$w/user" "$w/cfg" "$w/repo" || broke "folders"
: > "$w/calls" || broke "call log"
for tool in at atq crontab; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls" || exit 1\nexit 0\n' "$tool" "$w" > "$w/bin/$tool" || broke "stub"
done
printf '#!/bin/sh\nexit 0\n' > "$w/bin/claude" || broke "stub"
chmod +x "$w/bin/at" "$w/bin/atq" "$w/bin/crontab" "$w/bin/claude" || broke "stub mode"
printf '{"oauthAccount":{"accountUuid":"uuid-try"}}' > "$w/user/.claude.json"
printf '{"policy":{"workflowGuards":{"rogue_claude_schedule":true}}}\n' > "$w/cfg/config.json"
acct=$(HOME="$w/user" bash -c '. "$1/scripts/lib/usage-cache-identity.sh" && current_account_hash' _ "$tree") || broke "account"
epoch=$(( ($(date +%s) + 7200) / 60 * 60 ))
iso=$(python3 -I -c 'import datetime as d, sys; print(d.datetime.fromtimestamp(int(sys.argv[1]), d.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S"))' "$epoch") || broke "time"
git -C "$w/repo" init -q || broke "git init"

cache() {
    printf '{"five_hour":{"utilization":95,"resets_at":%s},"seven_day":{"utilization":10,"resets_at":"2099-01-01T00:00:00+00:00"},"account":"%s"}\n' \
        "$1" "$acct" > "$w/cache.json" || broke "usage figures"
}
run() {
    env HOME="$w/user" PATH="$w/bin:$PATH" HANDOVER_DIR="$w/notes" USER_SLUG=tester \
        HIMMEL_QUOTA_GAUGE_LEDGER="$w/gauge" AUTO_ARM_CACHE="$w/cache.json" AUTO_ARM_CHECK_INTERVAL=0 "$@"
}
bad=""
expect() {
    local word="$1" want="$2" got="$3" text="$4" out="$5"
    if [ "$got" = "$want" ] && { [ -z "$text" ] || grep -qF -- "$text" <<<"$out"; }; then
        echo "   ok: $word (rc=$got)"
    else
        echo "   no: $word (rc=$got, wanted $want)"
        bad="$bad $word"
    fi
}
cap() {
    printf '{"session_id":"one","tool_name":"Bash"}' | run AUTO_ARM_STATE_DIR="$w/s1" bash "$tree/scripts/hooks/auto-arm-on-cap.sh" 2>&1
}

echo "1. the cap hook, one reset written three ways"
cache "$epoch"
out=$(cap); expect stops-once 2 $? "No resume is scheduled" "$out"
cache "\"${iso}+00:00\""
out=$(cap); expect same-reset-as-text 0 $? "" "$out"
cache "\"${iso}.250000+00:00\""
out=$(cap); expect same-reset-with-fraction 0 $? "" "$out"

echo "2. the sub-agent cap hook"
out=$(printf '{"session_id":"two","tool_name":"Agent","tool_response":{"content":"You have hit your session limit"}}' \
    | run AUTO_ARM_STATE_DIR="$w/s2" bash "$tree/scripts/hooks/auto-arm-on-subagent-cap.sh" 2>&1)
expect subagent-stop 2 $? "No resume is scheduled" "$out"

echo "3. hop"
out=$(cd "$w/repo" && run bash "$tree/scripts/handover/hop.sh" --handover-root "$w/notes/tester" --message "pick up the work" 2>&1)
expect hop-prints 0 $? "Nothing was scheduled" "$out"

echo "4. the schedule guard"
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"bash scripts/handover/arm-resume.sh; crontab /bin/claude"}}' \
    | run HIMMEL_CONFIG_DIR="$w/cfg" bash "$tree/scripts/hooks/block-rogue-claude-schedule.sh" 2>&1)
expect removed-script-not-exempt 2 $? "" "$out"

echo "5. the scheduler was only read"
[ -r "$w/calls" ] || broke "call log"
writes=$(grep -vE '^(crontab -l|atq)' "$w/calls" | grep -c . || true)
expect no-scheduler-write 0 "$writes" "" ""

command -v jq >/dev/null 2>&1 || broke "jq is absent"
repo="$w/chief"
mkdir -p "$repo/scripts/t3" "$repo/scripts/handover" "$repo/scripts/telegram" "$w/cp" "$w/root/var/lib/himmel" || broke "folders"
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
chmod +x "$w/bin/systemctl" || broke "stub mode"
printf 'body\n' > "$w/doc.md"
printf '{"v":1,"chiefs":{"chiefdemo":{"mode":"t3","state":"active","threadId":"thr-chief","doc":"%s"}}}\n' "$w/doc.md" > "$w/cp/chief-target.json"
printf '{"user":"%s","doc":"%s","repo":"%s","armed_at":1}\n' "$(id -un)" "$w/doc.md" "$repo" > "$w/root/var/lib/himmel/reboot-recover.json"
one_message() { [ "$(cat "$w/sent" 2>/dev/null)" = "--refuse-settled thr-chief" ] && [ ! -e "$w/armed" ]; }

echo "6. chief-restart sends the chief thread a message"
env CP_STATE_DIR="$w/cp" bash scripts/station-ops/chief-restart.sh --id ev1 --operator-user "$(id -un)" --session other \
    --chief chiefdemo --doc "$w/doc.md" --repo "$repo" >/dev/null 2>&1
if one_message; then echo "   one message, nothing started"; else bad="$bad restart-not-sent"; fi

echo "7. a settled chief thread is reported, not sent"
: > "$w/settled"
out=$(env CP_STATE_DIR="$w/cp" bash scripts/station-ops/chief-restart.sh --id ev2 --operator-user "$(id -un)" --session other \
    --chief chiefdemo --doc "$w/doc.md" --repo "$repo" 2>&1)
rc=$?
if [ "$rc" -ne 0 ] && grep -qF 'is settled' <<<"$out" && [ ! -e "$w/armed" ]; then echo "   refused"; else bad="$bad settled-not-reported"; fi
rm -f "$w/settled"

echo "8. the recovery after a computer restart sends the same kind of message"
rm -f "$w/sent" "$w/armed"
env CP_STATE_DIR="$w/cp" PATH="$w/bin:$PATH" HIMMEL_RECOVER_ROOT="$w/root" HIMMEL_RECOVER_STATE="$w/state" \
    HIMMEL_RECOVER_T3_PROBE=true HIMMEL_RECOVER_T3_WAIT=1 TELEGRAM_ENV="$w/none" \
    bash scripts/station-ops/recover.sh >/dev/null 2>&1
if one_message; then echo "   one message, nothing started"; else bad="$bad recovery-not-sent"; fi

echo "9. the model wording check on the real tree"
out=$(bash scripts/models/check-wording-sites.sh 2>&1)
expect wording-check 0 $? "check-wording-sites: OK" "$out"

if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
