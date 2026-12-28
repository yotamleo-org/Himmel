#!/usr/bin/env bash
# evidence: a session over the usage cap is stopped once, also when the same reset is written another way, and nothing is scheduled; hop prints the command to run and the schedule guard no longer exempts the removed resume script.
# verify: feature
# mutate: scripts/hooks/auto-arm-on-cap.sh::display, key = resets, reset_key(resets)
# not-shown: a live Claude session and a real scheduler daemon (https://man7.org/linux/man-pages/man1/at.1p.html); claude, at and crontab are stubs here
set -u

broke() { echo "EVIDENCE-HARNESS error: $1"; exit 2; }

cd "${EVIDENCE_REPO:-.}" || broke "no checkout"
tree="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12959.XXXXXX")" || broke "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/notes/tester" "$w/s1" "$w/s2" "$w/s3" "$w/bin" "$w/user" "$w/cfg" "$w/repo" || broke "folders"
for tool in at atq crontab; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\nexit 0\n' "$tool" "$w" > "$w/bin/$tool" || broke "stub"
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
writes=$(grep -v '^crontab -l' "$w/calls" 2>/dev/null | grep -c . || true)
expect no-scheduler-write 0 "$writes" "" ""

if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
