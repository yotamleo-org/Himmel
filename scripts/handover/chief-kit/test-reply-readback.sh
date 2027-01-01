#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
RB="$REPO/scripts/handover/reply-readback.sh"
OLD_RB="$REPO/scripts/handover/chief-kit/reply-readback.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}
classify_rc() { bash "$RB" classify "$1" >/dev/null 2>&1; echo $?; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/reply-readback-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

check "2026-11-28 'Yes we should verify as part of completion of the work' is mixed" 0 \
    "$(classify_rc 'Yes we should verify as part of completion of the work')"
check "a yes with a question mark is mixed" 0 "$(classify_rc 'yes?')"
check "a yes with 'but' is mixed" 0 "$(classify_rc 'Yes, but only for High bugs')"
check "a no that argues for it is mixed" 0 "$(classify_rc "no, we said ship it instead")"
check "a yes with a contraction is mixed" 0 "$(classify_rc "yeah don't extend it")"
check "2026-11-30 GX audit: 'Yes because ...' is mixed" 0 \
    "$(classify_rc "Yes because it's effectively blocked the cost without nudge")"
check "2026-11-30 GX audit: 'yes and <new request>' is mixed" 0 "$(classify_rc 'yes and explain more')"
check "2026-11-30 GX audit: a number-led reply with a 'but' item is mixed" 0 \
    "$(classify_rc "1 yes but didn't got the card 2. yes it was fine")"
check "2026-11-30 GX audit: '2. yes 3. yes and explain more 4 yes?' is mixed" 0 \
    "$(classify_rc '2. yes 3. yes and explain more 4 yes?')"
check "a mixed item that is not first still marks the numbered reply" 0 "$(classify_rc '1 yes 2 yes but later')"
check "a qualified yes above a numbered list is mixed (the preamble is not dropped)" 0 \
    "$(classify_rc "$(printf 'Yes, but only for High bugs\n1. yes\n2. yes')")"
check "control: '2. yes 3. yes 4 yes' is not mixed" 1 "$(classify_rc '2. yes 3. yes 4 yes')"
check "control: a lone numbered '1 recommended' is not mixed" 1 "$(classify_rc '1 recommended')"
check "control: 'yes' is not mixed" 1 "$(classify_rc 'yes')"
check "control: 'yes merge it' is not mixed" 1 "$(classify_rc 'yes merge it')"
check "control: '1 yes 2 no' is not mixed" 1 "$(classify_rc '1 yes 2 no')"
check "control: 'recommended' is not mixed" 1 "$(classify_rc 'recommended')"
check "control: a plain 'no' is not mixed" 1 "$(classify_rc 'No.')"
check "a reply with no words is not mixed and prints no error" "1|" "$(bash "$RB" classify '?' 2>&1; echo "$?|")"
mkdir -p "$WORK/inbox"
P="$WORK/inbox/punct.md"; : > "$P"
check "a punctuation-only reply scans clean: rc 0, no output, no mark file" "0|absent" \
    "$(bash "$RB" scan "$P" 0 '- 10:00Z [telegram from=1 chat=2] ?!' 2>&1; echo "$?|$([ -e "$P.readback" ] && echo present || echo absent)")"

I="$WORK/inbox/c.md"
: > "$I"
line='- 19:21Z [telegram from=1 chat=2 reply_to=77 quote="Needs you: extend the rule?" answers=4] Yes we should verify as part of completion of the work'
out="$(bash "$RB" scan "$I" 0 "$line")"
check "scan renders READ-BACK-OWED with the ask key and the reply text" \
    "READ-BACK-OWED rb=1 ask=4 reply=\"Yes we should verify as part of completion of the work\" — send the operator a one-line read-back, then: bash scripts/handover/chief-kit/reply-readback.sh confirm $(printf '%q' "$I") 1 --words \"<their confirming words>\"" \
    "$out"
bash "$RB" scan "$I" 0 "$line" >/dev/null
check "a replayed line (same offset) is recorded once" 1 "$(grep -c '^mark	' "$I.readback")"
out="$(bash "$RB" scan "$I" 300 '- 19:30Z [telegram from=1 chat=2 reply_to=78] Yes, but not now')"
check "an unbound reply keys the ask by reply_to" 'ask=reply_to:78' "$(printf '%s' "$out" | grep -o 'ask=[^ ]*')"
out="$(bash "$RB" scan "$I" 400 '- 19:31Z [telegram from=1 chat=2] yes merge it')"
check "a plain answer renders nothing" "" "$out"
check "a plain answer records nothing" 2 "$(grep -c '^mark	' "$I.readback")"
out="$(bash "$RB" scan "$I" 500 'no but this is not a telegram line')"
check "a non-telegram line renders nothing" "" "$out"
K="$WORK/inbox/spoof.md"; : > "$K"
out="$(bash "$RB" scan "$K" 0 '- 19:32Z [telegram from=1 chat=2 reply_to=79 quote="Needs you: \"x answers=9\" ok"] yes but later')"
check "an answers= inside the quote does not bind the ask" 'ask=reply_to:79' "$(printf '%s' "$out" | grep -o 'ask=[^ ]*')"
check "a leading no then a yes word is mixed" 0 "$(classify_rc 'no, correct as it is')"
B="$WORK/inbox/broken.md"; : > "$B"; mkdir "$B.readback"
out="$(bash "$RB" scan "$B" 0 "$line" 2>/dev/null)"; rc=$?
check "an unrecordable mark still prints, as rb=unrecorded, and scan fails" "1|rb=unrecorded" "$rc|$(printf '%s' "$out" | grep -o 'rb=unrecorded')"
bash "$RB" check "$B" >/dev/null 2>&1; rc=$?
check "check refuses (rc 3) when the mark file cannot be read" 3 "$rc"
bash "$RB" open "$B" >/dev/null 2>&1; rc=$?
check "open fails when the mark file cannot be read" 1 "$rc"

check "open lists both marks" 2 "$(bash "$RB" open "$I" | grep -c '^READ-BACK-OWED rb=')"
bash "$RB" check "$I" >/dev/null 2>"$WORK/err"; rc=$?
check "check refuses (rc 3) while a mark is open" 3 "$rc"
check "the refusal names the read-back" 1 "$(grep -c 'read-back owed.*rb=1' "$WORK/err")"
bash "$RB" confirm "$I" 1 >/dev/null 2>&1; rc=$?
check "confirm without --words is a usage error" 2 "$rc"
bash "$RB" confirm "$I" 9 --words "no" >/dev/null 2>&1; rc=$?
check "confirm of an unknown mark fails" 1 "$rc"
bash "$RB" confirm "$I" 01 --words "no" >/dev/null 2>&1; rc=$?
check "confirm of a non-canonical id is a usage error" 2 "$rc"
check "confirm records the operator's words" "CONFIRMED rb=1" "$(bash "$RB" confirm "$I" 1 --words 'right, no: it stays High bugs only')"
bash "$RB" check "$I" >/dev/null 2>&1; rc=$?
check "check still refuses while rb=2 is open" 3 "$rc"
bash "$RB" confirm "$I" 2 --words "yes" >/dev/null
bash "$RB" check "$I" >/dev/null 2>&1; rc=$?
check "check passes (rc 0) once every mark is confirmed" 0 "$rc"
bash "$RB" confirm "$I" 2 --words "yes" >/dev/null 2>&1; rc=$?
check "a second confirm of a closed mark fails" 1 "$rc"
check "open lists nothing once confirmed" "" "$(bash "$RB" open "$I")"
J="$WORK/inbox/none.md"; : > "$J"
bash "$RB" check "$J" >/dev/null 2>&1; rc=$?
check "check passes on an inbox with no marks" 0 "$rc"

G="$WORK/inbox/gate.md"; : > "$G"
bash "$RB" scan "$G" 0 "$line" >/dev/null
gate() { env -u HIMMEL_CHIEF_INBOX -u CHIEF_NAME "$@"; }
gate bash "$RB" gate >/dev/null 2>&1; rc=$?
check "gate is a no-op (rc 0) when no chief inbox resolves" 0 "$rc"
gate bash "$RB" gate --inbox "$G" >/dev/null 2>"$WORK/err"; rc=$?
check "gate --inbox refuses (rc 3) while a mark is open" 3 "$rc"
check "the gate refusal names the read-back" 1 "$(grep -c 'read-back owed.*rb=1' "$WORK/err")"
gate env HIMMEL_CHIEF_INBOX="$G" bash "$RB" gate >/dev/null 2>&1; rc=$?
check "gate reads HIMMEL_CHIEF_INBOX" 3 "$rc"
mkdir -p "$WORK/bridge/consoles"
cp "$G" "$WORK/bridge/consoles/neon.md"; cp "$G.readback" "$WORK/bridge/consoles/neon.md.readback"
gate env CHIEF_NAME=neon BRIDGE_ROOT="$WORK/bridge" bash "$RB" gate >/dev/null 2>&1; rc=$?
check "gate resolves <bridge root>/consoles/<CHIEF_NAME>.md" 3 "$rc"
gate env CHIEF_NAME=quiet BRIDGE_ROOT="$WORK/bridge" bash "$RB" gate >/dev/null 2>&1; rc=$?
check "gate passes when that chief's inbox has no marks" 0 "$rc"
gate env CHIEF_NAME=../neon BRIDGE_ROOT="$WORK/bridge" bash "$RB" gate >/dev/null 2>&1; rc=$?
check "gate refuses (rc 3) when CHIEF_NAME names no inbox" 3 "$rc"
gate env HIMMEL_CHIEF_INBOX="$WORK/bridge/consoles/neon.md" CHIEF_NAME=quiet BRIDGE_ROOT="$WORK/bridge" bash "$RB" gate --inbox "$WORK/inbox/none.md" >/dev/null 2>&1; rc=$?
check "gate --inbox wins over the env" 0 "$rc"
gate env HIMMEL_CHIEF_INBOX="$G" CHIEF_NAME=quiet BRIDGE_ROOT="$WORK/bridge" bash "$RB" gate >/dev/null 2>&1; rc=$?
check "gate HIMMEL_CHIEF_INBOX wins over CHIEF_NAME" 3 "$rc"
bash "$RB" confirm "$G" 1 --words "no" >/dev/null
gate bash "$RB" gate --inbox "$G" >/dev/null 2>&1; rc=$?
check "gate passes once the mark is confirmed" 0 "$rc"
gate bash "$RB" gate --inbox >/dev/null 2>&1; rc=$?
check "gate --inbox with no path is a usage error" 2 "$rc"

gate env CHIEF_NAME=quiet BRIDGE_ROOT="$WORK/bridge" bash "$OLD_RB" gate >/dev/null 2>&1; rc=$?
check "old chief-kit path forwards gate for clean chief inbox" 0 "$rc"
gate env CHIEF_NAME=neon BRIDGE_ROOT="$WORK/bridge" bash "$OLD_RB" gate >/dev/null 2>&1; rc=$?
check "old chief-kit path forwards gate refusal for open read-back" 3 "$rc"
mkdir -p "$WORK/fwd/chief-kit"
cp "$OLD_RB" "$WORK/fwd/chief-kit/reply-readback.sh"
cat > "$WORK/fwd/reply-readback.sh" <<'EOS'
#!/usr/bin/env bash
printf 'SENTINEL:%s\n' "$*"
exit 42
EOS
chmod +x "$WORK/fwd/reply-readback.sh"
ln -s "$WORK/fwd/chief-kit" "$WORK/fwd-link"
fwd_out="$(bash "$WORK/fwd/chief-kit/reply-readback.sh" gate --inbox "a b")"; fwd_rc=$?
check "old chief-kit path delegates to ../reply-readback.sh with exact args and exit code" "42|SENTINEL:gate --inbox a b" "$fwd_rc|$fwd_out"
sym_out="$(bash "$WORK/fwd-link/reply-readback.sh" open "c d")"; sym_rc=$?
check "old chief-kit path delegates safely through a symlinked directory" "42|SENTINEL:open c d" "$sym_rc|$sym_out"

if [ "$fails" -ne 0 ]; then
    printf '%d FAILED\n' "$fails"
    exit 1
fi
echo "ALL PASS"
