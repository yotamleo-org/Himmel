#!/usr/bin/env bash
# evidence: the scratch cleanup keeps the folder of a running session whose start time is written as a date, as macOS does, and still lists a finished session's folder
# verify: fix
# mutate: scripts/tmp-reap.sh::if session_live "$id"; then live=1
# not-shown: a real macOS run (https://ss64.com/mac/ps.html); this one says it is macOS and has stand-ins for ps and lsof
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13473.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
real="$(cd "$tmp" && pwd -P)" || fail "the scratch folder cannot be entered"
tmp="$real"
live=11111111-1111-1111-1111-111111111111
ended=22222222-2222-2222-2222-222222222222
scratch="$tmp/root/claude-$(id -u)/-project"
mkdir -p "$scratch/$live" "$scratch/$ended" "$tmp/sessions" "$tmp/bin" "$tmp/home"
printf '{"pid":%s,"sessionId":"%s","procStart":"Thu Dec 24 02:24:00 2026"}\n' "$$" "$live" > "$tmp/sessions/$$.json"
printf '{"pid":999999999,"sessionId":"%s","procStart":"Thu Dec 24 02:25:00 2026"}\n' "$ended" > "$tmp/sessions/999999999.json"
touch -t 200001010000 "$scratch/$live" "$scratch/$ended"
printf '#!/bin/sh\necho "sleep 120 HOME=/x"\n' > "$tmp/bin/ps"
printf '#!/bin/sh\necho p1\necho n/usr/lib/x\n' > "$tmp/bin/lsof"
chmod +x "$tmp/bin/ps" "$tmp/bin/lsof"

out="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" HIMMEL_TMP_ROOT="$tmp/none" TMP_REAP_PLATFORM=darwin TMP_REAP_REPO="$tmp/none" \
    TMP_REAP_TMP_ROOT="$tmp/root" TMP_REAP_SESSIONS_DIR="$tmp/sessions" TMP_REAP_ARCHIVE_ROOT="$tmp/archive" \
    TMP_REAP_STATUS_FILE="$tmp/status.json" TMP_REAP_T3_BIN="$tmp/none" bash "$repo/scripts/tmp-reap.sh" --dry-run 2>&1)" || fail "the dry run did not finish"
shown="$(printf '%s\n' "$out" | grep -F "$scratch")"
shown="${shown//"$tmp"/<tmp>}"
printf '%s\n' "${shown//"claude-$(id -u)"/claude-<uid>}"

verdict() { awk -v word="$1" -v folder="$scratch/$2" '$1 == word && index($0, folder) {found = 1} END {exit !found}' <<< "$out"; }
verdict REAP "$ended" || fail "the finished session's folder is not listed for removal"
verdict KEEP "$live" || fail "the running session's folder is not listed as kept"

echo "EVIDENCE-CLAIM holds"
