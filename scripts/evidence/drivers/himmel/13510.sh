#!/usr/bin/env bash
# evidence: a broken session record over a day old no longer keeps every finished session's folder; a folder changed since the record was written stays, and the record is named
# verify: fix
# mutate: scripts/tmp-reap.sh::[ ! "$UNREAD_REF" -nt "$f" ]
# not-shown: a real macOS run (https://ss64.com/mac/ps.html); this one says it is macOS and has stand-ins for ps and lsof
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13510.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
real="$(cd "$tmp" && pwd -P)" || fail "the scratch folder cannot be entered"
tmp="$real"
ended=11111111-1111-1111-1111-111111111111
touched=22222222-2222-2222-2222-222222222222
scratch="$tmp/root/claude-$(id -u)/-project"
mkdir -p "$scratch/$ended" "$scratch/$touched" "$tmp/sessions" "$tmp/bin" "$tmp/home"
printf '{' > "$tmp/sessions/$$.json"
touch -t 200101010000 "$tmp/sessions/$$.json"
touch -t 200001010000 "$scratch/$ended"
touch -t 200201010000 "$scratch/$touched"
printf '#!/bin/sh\necho "sleep 120 HOME=/x"\n' > "$tmp/bin/ps"
printf '#!/bin/sh\necho p1\necho n/usr/lib/x\n' > "$tmp/bin/lsof"
chmod +x "$tmp/bin/ps" "$tmp/bin/lsof"

out="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" HIMMEL_TMP_ROOT="$tmp/none" TMP_REAP_PLATFORM=darwin TMP_REAP_REPO="$tmp/none" \
    TMP_REAP_TMP_ROOT="$tmp/root" TMP_REAP_SESSIONS_DIR="$tmp/sessions" TMP_REAP_ARCHIVE_ROOT="$tmp/archive" \
    TMP_REAP_STATUS_FILE="$tmp/status.json" TMP_REAP_T3_BIN="$tmp/none" bash "$repo/scripts/tmp-reap.sh" --dry-run 2>&1)" || fail "the dry run did not finish"
shown="$(printf '%s\n' "$out" | grep -F -e "$scratch" -e "session record")"
shown="${shown//"$tmp"/<tmp>}"
shown="${shown//"claude-$(id -u)"/claude-<uid>}"
printf '%s\n' "${shown//"sessions/$$.json"/sessions/<pid>.json}"

verdict() { awk -v word="$1" -v folder="$scratch/$2" '$1 == word && index($0, folder) {found = 1} END {exit !found}' <<< "$out"; }
verdict REAP "$ended" || fail "the finished session's folder is not listed for removal"
verdict KEEP "$touched" || fail "the folder changed since the record was written is not listed as kept"
grep -qF "$tmp/sessions/$$.json cannot be read" <<< "$out" || fail "the broken record is not named"

echo "EVIDENCE-CLAIM holds"
