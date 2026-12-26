#!/usr/bin/env bash
# evidence: a notice whose sending was cut short is sent by the next run, exactly once, and a confirmed one is not sent again
# verify: fix
# mutate: scripts/hooks/detect-token-in-output.sh::[ "$now" = "$holder" ] || continue
# not-shown: a real message; the sender is a stand-in that only counts (https://core.telegram.org/bots/api#sendmessage)
set -u

cd "${EVIDENCE_REPO:-$PWD}" || { echo "EVIDENCE-CLAIM fails: no tree under test"; exit 1; }
tmp="${TMPDIR:?}/ev14060.$$"
mkdir "$tmp" || { echo "EVIDENCE-CLAIM fails: the scratch folder could not be made"; exit 1; }
trap 'rm -rf "$tmp"' EXIT

B62=0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz
body=$(printf 'A%.0s' {1..30})
read -r b0 b1 b2 b3 < <(printf '%s' "$body" | gzip -c | tail -c 8 | head -c 4 | od -An -v -tu1)
c=$((b0 + b1 * 256 + b2 * 65536 + b3 * 16777216)) sum=""
for _ in 1 2 3 4 5 6; do sum="${B62:c%62:1}$sum"; c=$((c / 62)); done
export VALUE="ghp""_$body$sum" SENT_LOG="$tmp/sent.log" END_PID="$tmp/pid" MARK=""
: >"$SENT_LOG"
printf '{"allowFrom":["12345"]}\n' >"$tmp/access.json"
cat >"$tmp/send.sh" <<'EOF'
#!/usr/bin/env bash
echo x >>"$SENT_LOG"
EOF
cat >"$tmp/cut.sh" <<'EOF'
#!/usr/bin/env bash
kill -9 "$(cat "$END_PID")"
EOF
cat >"$tmp/start.sh" <<'EOF'
echo "$$" >"$END_PID"
exec bash "$1"
EOF
cat >"$tmp/confirms.sh" <<'EOF'
kill() { echo sent >"$MARK"; return 1; }
EOF
chmod +x "$tmp/send.sh" "$tmp/cut.sh"

run() {
    jq -cn '{session_id: "s", tool_name: "Bash", tool_input: {command: "x"}, tool_response: {stdout: env.VALUE}}' |
        env HIMMEL_TEST_FIXTURE=1 TOKEN_ALERT_DIR="$tmp/alerts" MERGE_BLOCK_ALERT_CMD="$tmp/$1" \
            TELEGRAM_ACCESS_PATH="$tmp/access.json" bash "$tmp/start.sh" scripts/hooks/detect-token-in-output.sh >/dev/null 2>&1
}
sent() { wc -l <"$SENT_LOG" | tr -d ' '; }
bad=0
say() { echo "$1: sent $2, wanted $3"; [ "$2" -eq "$3" ] || bad=1; }

run cut.sh
MARK=$(find "$tmp/alerts" -name 's__*')
[ -n "$MARK" ] || { echo "EVIDENCE-CLAIM fails: the first run left no mark"; exit 1; }
say "sender cut off before it sent" "$(sent)" 0
run send.sh
say "next run" "$(sent)" 1
run send.sh
say "run after that" "$(sent)" 1
echo "$$" >"$MARK"
BASH_ENV="$tmp/confirms.sh" run send.sh
say "sender confirms while its mark is read" "$(sent)" 1

[ "$bad" -eq 0 ] || { echo "EVIDENCE-CLAIM fails: a notice was lost or sent twice"; exit 1; }
echo "EVIDENCE-CLAIM holds"
