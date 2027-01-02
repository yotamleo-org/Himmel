#!/usr/bin/env bash
# evidence: a paid-account warning is delivered when bun is only under the user's own folder, and the health check counts a warning of the last 7 days that was not delivered.
# verify: fix
# mutate: scripts/api-lane/claude-api.sh::prefer_bun_on_path
# billed-exempt: hermetic evidence driver; it only reads send_alert out of claude-api.sh and a stand-in bun records the send, so no billed call is made
# not-shown: a real timer job, a real paid call and Telegram; a stand-in bun records the send, see https://github.com/yotamleo-org/Himmel
# shellcheck disable=SC2016,SC2329,SC2034
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13843.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/.bun/bin" "$w/.claude/channels/telegram" "$w/bridge"
export HOME="$w" BRIDGE_ROOT="$w/bridge" HIMMEL_API_ALERT_DIR="$w/alerts"
unset HIMMEL_API_ALERT_CMD HIMMEL_API_ACCOUNT MERGE_BLOCK_ALERT_CMD TELEGRAM_ACCESS_PATH
printf '{"allowFrom":["1234567"]}\n' >"$w/.claude/channels/telegram/access.json"
printf '#!/usr/bin/env bash\necho "$*" >>"%s/sent"\n' "$w" >"$w/.bun/bin/bun"
chmod +x "$w/.bun/bin/bun"

short=""
IFS=: read -r -a dirs <<<"$PATH"
n=0
for d in "${dirs[@]}"; do
    [ -n "$d" ] || continue
    if [ -e "$d/bun" ]; then
        n=$((n + 1))
        mkdir "$w/nobun$n" || fail "no mirror directory"
        for f in "$d"/*; do [ "${f##*/}" = bun ] || ln -s "$f" "$w/nobun$n/"; done
        d="$w/nobun$n"
    fi
    short="$short${short:+:}$d"
done
PATH="$short"
command -v bun >/dev/null 2>&1 && fail "the short PATH still finds a bun"

(
    REPO="$repo" KIND_SAFE=eval
    redact() { printf '%s' "$1"; }
    llm_backend_api_account_ok() { return 1; }
    eval "$(grep '^ALERT_DIR=' "$repo/scripts/api-lane/claude-api.sh")"
    eval "$(sed -n '/^send_alert() {/,/^}/p' "$repo/scripts/api-lane/claude-api.sh")"
    send_alert refused 2 "stand-in reason" "not run"
) 2>"$w/err"
grep -q 'reply --kind api-lane-alert 1234567 ' "$w/sent" 2>/dev/null || fail "the warning was not sent: $(head -n 1 "$w/err" | sed "s|$w|<scratch>|g" | cut -c1-120)"
[ ! -e "$w/alerts/undelivered.jsonl" ] || fail "a sent warning was recorded as undelivered"
echo "1. bun only under the user's folder: the warning was sent"

eval "$(sed -n '/^check_c91_api_policy_refusals() {/,/^}/p' "$repo/scripts/himmel-doctor.sh")"
emit() { printf '%s %s: %s\n' "$1" "$2" "$3"; }
SELF_DIR="$repo/scripts"
printf '{"ts":%s,"why":"bun not on PATH","reason":"private text"}\nnot json\n' "$(date +%s)" >"$w/alerts/undelivered.jsonl"
out="$(check_c91_api_policy_refusals)"
grep -q 'WARN C91-api-alert-undelivered: 1 .*bun not on PATH' <<<"$out" || fail "the health check does not count the undelivered warning"
grep -q 'private text' <<<"$out" && fail "the health check shows the record's reason field"
printf '{"ts":1,"why":"bun not on PATH"}\n' >"$w/alerts/undelivered.jsonl"
out="$(check_c91_api_policy_refusals)"
grep -q 'OK C91-api-policy-refusals' <<<"$out" || fail "the health check did not finish on an old record"
grep -q 'C91-api-alert-undelivered' <<<"$out" && fail "a record older than 7 days still warns"
echo "2. the health check warns for a recent record only, without its reason field"

echo "EVIDENCE-CLAIM holds"
exit 0
