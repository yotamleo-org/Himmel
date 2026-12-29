#!/usr/bin/env bash
# evidence: one more combination of values in a command's output is reported as a real token
# verify: fix
# mutate: scripts/hooks/detect-token-in-output.sh::more=${t:6}; split=${more//ya29./ ya29.}
# not-shown: a real message; the sender is a stand-in that only counts (https://core.telegram.org/bots/api#sendmessage)
set -u

cd "${EVIDENCE_REPO:-$PWD}" || { echo "EVIDENCE-CLAIM fails: no tree under test"; exit 1; }
tmp="${TMPDIR:?}/ev13873.$$"
mkdir "$tmp" || { echo "EVIDENCE-CLAIM fails: the scratch folder could not be made"; exit 1; }
trap 'rm -rf "$tmp"' EXIT

export SENT_LOG="$tmp/sent.log"
: >"$SENT_LOG"
printf '{"allowFrom":["12345"]}\n' >"$tmp/access.json"
cat >"$tmp/send.sh" <<'EOF'
#!/usr/bin/env bash
echo x >>"$SENT_LOG"
EOF
chmod +x "$tmp/send.sh"

pre="ya""29."
varied="Q7xK2mZ9""pL4vT8wR""3nB6yH1c"
made_up="${pre}abcdefgh""ijklmnop""qrstuvwx"
bad=0
n=0
check() {
    local label="$1" want="$3"
    n=$((n + 1))
    export VALUE="$2"
    got=$(jq -cn --arg s "s$n" '{session_id: $s, tool_name: "Bash", tool_input: {command: "x"}, tool_response: {stdout: env.VALUE}}' |
        env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$tmp/alerts" MERGE_BLOCK_ALERT_CMD="$tmp/send.sh" \
            TELEGRAM_ACCESS_PATH="$tmp/access.json" bash scripts/hooks/detect-token-in-output.sh 2>/dev/null |
        grep -oE 'LIVE|PLACEHOLDER' | sort -u | tr '\n' ' ')
    echo "$label: ${got}wanted $want"
    [ "$got" = "$want " ] || bad=1
}

check "control, a value alone" "$pre$varied" LIVE
check "control, a made-up value alone" "$made_up" PLACEHOLDER
check "one more combination, 1" "$made_up${pre}a0Q7x.$varied" LIVE
check "one more combination, 2" "${pre}a0Q7x.$varied${pre}abcdefgh" LIVE

[ "$bad" -eq 0 ] || { echo "EVIDENCE-CLAIM fails: a value was sorted wrongly"; exit 1; }
echo "EVIDENCE-CLAIM holds"
