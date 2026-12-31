#!/usr/bin/env bash
# Promise: words a session hands in for the operator stay the same bytes and stay on the list until `done` keeps them; losing either loses a rule.
# Every rule in this file is invented.
# Platform guard: bash 3.2+ on Linux and macOS.
# shellcheck disable=SC2015
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/rulings-inbox.sh"
RIF="$HERE/chief-kit/rulings-in-force.sh"
# shellcheck source=../lib/permission-test.sh
. "$HERE/../lib/permission-test.sh"
# shellcheck source=../lib/timeout-bin.sh
. "$HERE/../lib/timeout-bin.sh"
# shellcheck source=../lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh"
W="$(himmel_tmp_mkdir rulings-inbox-test)" || exit 1
trap 'chmod -R u+w "$W" 2>/dev/null; rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
cd "$W" || exit 1
unset HIMMEL_BUCKET_DIR CHIEF_BUCKET CLAUDE_CODE_SESSION_ID T3_THREAD_ID
fails=0
same() { if [ "$2" = "$3" ]; then printf 'ok - %s\n' "$1"; else printf "FAIL - %s (got '%s', want '%s')\n" "$1" "$2" "$3"; fails=$((fails + 1)); fi; }

pin="$W/pin"; mkdir -p "$pin"
printf '#!/bin/sh\necho 2026-11-04T10:00:00Z\n' > "$pin/date"; chmod +x "$pin/date"
stamp=20261104T100000Z

B="$W/bucket"; I="$B/specs/decisions/inbox"
mkdir -p "$B"
run() { rc=0; out="$(PATH="$pin:$PATH" bash "$SUT" "$@" 2>"$W/err")" || rc=$?; err="$(cat "$W/err")"; }
add() { run add --bucket "$B" --line 'an invented rule' "$@"; }
bytes_kept() {
  local n
  case "$1" in "$W"/*) ;; *) echo outside; return ;; esac
  case "$2" in "$W"/*) ;; *) echo outside; return ;; esac
  n="$(wc -c < "$2" | tr -d ' ')"
  if tail -c "$n" "$1" 2>/dev/null | cmp -s - "$2" && [ "$(head -c "$(($(wc -c < "$1") - n))" "$1" | tail -n 1)" = "" ]; then echo same; else echo differ; fi
}
hidden() { find "$1" -name '.*' -type f 2>/dev/null | wc -l | tr -d ' '; }

run list --bucket "$B"
same "A1 list with no folder yet prints nothing and exits 0" "$rc/$out" "0/"

w="$W/words.txt"
# shellcheck disable=SC2016
printf '%s\r\n\n%s\n%s\n' 'An invented rule: "quotes" and '"'"'more'"'" '$(touch pwned) `touch pwned` \n %s' 'שלום, כלל מומצא' > "$w"
printf 'no line end' >> "$w"
CLAUDE_CODE_SESSION_ID=session-one add --words-file "$w" --for repo:/some/repo --note note-7
first="$I/$stamp-1.txt"
same "A1 add exits 0 and prints the file" "$rc/$out" "0/$first"
same "A1 the words are the same bytes" "$(bytes_kept "$first" "$w")" "same"
same "A1 the head lines" "$(sed '/^$/,$d' "$first" 2>/dev/null)" "session: session-one
said: 2026-11-04T10:00:00Z
for: repo:/some/repo
line: an invented rule
note: note-7"
printf 'second invented rule\n' > "$W/words2.txt"
T3_THREAD_ID=thread-two add --words-file "$W/words2.txt"
second="$I/$stamp-2.txt"
same "A1 a second call in the same second gives a second file" "$rc/$out/$(bytes_kept "$first" "$w")" "0/$second/same"
same "A1 the T3 thread is the session, and without --for the line reads ?" "$(sed '/^$/,$d' "$second" 2>/dev/null)" "session: thread-two
said: 2026-11-04T10:00:00Z
for: ?
line: an invented rule"
add --words-file "$W/words2.txt" --for users
same "A1 with neither id the session is unknown" "$(sed -n 1p "$I/$stamp-3.txt" 2>/dev/null)" "session: unknown"
run list --bucket "$B"
same "A1 list prints the waiting files, oldest first" "$rc/$out" "0/$first
$second
$I/$stamp-3.txt"
for _n in 4 5 6 7 8 9 10; do cp "$second" "$I/$stamp-$_n.txt" 2>/dev/null; done
run list --bucket "$B"
same "A1 the tenth file of a second is listed after the ninth" "$(printf '%s\n' "$out" | tail -n 2)" "$I/$stamp-9.txt
$I/$stamp-10.txt"
for _n in 3 4 5 6 7 8 9 10; do rm -f "$I/$stamp-$_n.txt"; done

E="$W/refused"; mkdir -p "$E"
: > "$W/empty.txt"
refused() { local name="$1"; shift; run add --bucket "$E" "$@"; same "A1 $name: exit 1, nothing left behind" "$rc/$(find "$E" -mindepth 1 | wc -l | tr -d ' ')" "1/0"; }
refused "an empty words file" --words-file "$W/empty.txt" --line 'an invented rule'
refused "a missing words file" --words-file "$W/none.txt" --line 'an invented rule'
refused "a folder as words file" --words-file "$W" --line 'an invented rule'
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP - A1 a words file without read right: this runs as root"
else
    cp "$w" "$W/locked.txt"; chmod 000 "$W/locked.txt"
    refused "a words file without read right" --words-file "$W/locked.txt" --line 'an invented rule'
fi
refused "a --line with a line break" --words-file "$w" --line 'one
two'
refused "an empty --line" --words-file "$w" --line ''
refused "an unknown --for" --words-file "$w" --line 'an invented rule' --for someday
refused "a --for repo: with no path" --words-file "$w" --line 'an invented rule' --for repo:
refused "a --note with a space" --words-file "$w" --line 'an invented rule' --note 'two words'
refused "a --for with a line break" --words-file "$w" --line 'an invented rule' --for 'repo:/some/repo
kept as: 12'
refused "a --note with a line break" --words-file "$w" --line 'an invented rule' --note 'note-7
kept'
run add --bucket "$E" --words-file "$w" --line 'an invented rule' --for someday
same "A1 a refused --for says to leave it out" "$(printf '%s\n' "$err" | grep -cF 'leave --for out, the chief decides')" "1"

mkdir -p "$W/badln"; printf '#!/bin/sh\nexit 1\n' > "$W/badln/ln"; chmod +x "$W/badln/ln"
rc=0; err="$(PATH="$W/badln:$PATH" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 20} bash "$SUT" add --bucket "$E" --line 'an invented rule' --words-file "$w" 2>&1)" || rc=$?
same "A1 an ln that always fails ends the call, with the way out and no temporary file" "$rc/$(printf '%s\n' "$err" | grep -c 'Operator rule:')/$(find "$E" -type f | wc -l | tr -d ' ')" "1/1/0"

run add --bucket "$W/no-such-bucket" --line 'an invented rule' --words-file "$w"
same "A2 a folder that is not there: exit 1, Operator rule:, and no folder is made" "$rc/$(printf '%s\n' "$err" | grep -c 'Operator rule:')/$([ -e "$W/no-such-bucket" ] && echo made || echo none)" "1/1/none"

S="$W/sessions"; mkdir -p "$S"
CLAUDE_CODE_SESSION_ID=session-one run add --bucket "$S" --line 'an invented rule' --words-file "$w" --session session-nine
same "A2 a given --session is the session, not the caller's own id" "$rc/$(sed -n 1p "$out" 2>/dev/null)" "0/session: session-nine"
CLAUDE_CODE_SESSION_ID=session-one run add --bucket "$S" --line 'an invented rule' --words-file "$w" --session unknown
same "A2 --session unknown is allowed" "$rc/$(sed -n 1p "$out" 2>/dev/null)" "0/session: unknown"
CLAUDE_CODE_SESSION_ID=session-one run add --bucket "$S" --line 'an invented rule' --words-file "$w"
same "A2 without --session it stays the caller's own id" "$rc/$(sed -n 1p "$out" 2>/dev/null)" "0/session: session-one"
refused_session() { run add --bucket "$E" --words-file "$w" --line 'an invented rule' --session "$2"; same "A2 $1 as --session: exit 1, nothing left behind" "$rc/$(find "$E" -type f | wc -l | tr -d ' ')" "1/0"; }
refused_session "an empty value" ''
refused_session "a blank value" '  '
refused_session "a value with a line break" 'one
two'
refused_session "a value with a bare return" "$(printf 'one\rtwo')"

ready() { printf '%s\n' "$err" | grep -cF -- "\`--session $1\`"; }
CLAUDE_CODE_SESSION_ID=session-five run add --bucket "$W/no-such-bucket" --line 'an invented rule' --words-file "$w"
same "A2 words that are not handed in: the answer holds the caller's id, ready to copy" "$rc/$(ready session-five)" "1/1"
CLAUDE_CODE_SESSION_ID=session-five run add --bucket "$W/no-such-bucket" --line 'an invented rule' --words-file "$w" --session session-nine
same "A2 words that are not handed in: a given --session is the id in the answer" "$rc/$(ready session-nine)" "1/1"
run add --bucket "$W/no-such-bucket" --line 'an invented rule' --words-file "$w"
same "A2 words that are not handed in: with no id the answer says unknown" "$rc/$(ready unknown)" "1/1"

run "done" "$first" --as 12 --bucket "$B"
same "A2 done exits 0, the waiting file is gone" "$rc/$([ -e "$first" ] && echo there || echo gone)" "0/gone"
same "A2 done keeps the words as the same bytes" "$(bytes_kept "$first.done" "$w")" "same"
same "A2 the finished head says what it is kept as" "$(sed '/^$/,$d' "$first.done" 2>/dev/null | tail -n 2)" "note: note-7
kept as: 12"
printf 'a leftover\n' > "$I/.$stamp.abcdef" 2>/dev/null
run list --bucket "$B"
same "A2 the finished file and a leftover temporary file are off the list" "$rc/$out" "0/$second"
rm -f "$I/.$stamp.abcdef"

cp "$second" "$W/second.keep" 2>/dev/null
run "done" "$second" --reason 'asked again, not a rule' --bucket "$B"
same "A2 done --reason keeps the reason in the head" "$rc/$(sed '/^$/,$d' "$second.done" 2>/dev/null | tail -n 1)" "0/kept as: asked again, not a rule"
cp "$W/second.keep" "$second" 2>/dev/null; cp "$second.done" "$W/second.done" 2>/dev/null
run list --bucket "$B"
same "A2 after a stop between the two steps the file is off the list" "$rc/$out" "0/"
run "done" "$second" --reason other --bucket "$B"
same "A2 done again only removes the waiting file" "$rc/$([ -e "$second" ] && echo there || echo gone)/$(cmp -s "$second.done" "$W/second.done" && echo same || echo differ)" "0/gone/same"
add --words-file "$W/words2.txt"
third="$I/$stamp-3.txt"
same "A2 the name of a finished file is not used again" "$rc/$out" "0/$third"

printf 'session: x\n\nan invented rule\n' > "$B/specs/decisions/outside.txt" 2>/dev/null
ln -s "$B/specs/decisions/outside.txt" "$I/link.txt" 2>/dev/null
mkdir -p "$W/elsewhere"; cp "$W/second.keep" "$W/elsewhere/$stamp-3.txt" 2>/dev/null
left() { find "$B" "$W/elsewhere" | LC_ALL=C sort; }
before="$(left)"
for _f in "$B/specs/decisions/outside.txt" "$I/../outside.txt" "$I/link.txt" "$W/elsewhere/$stamp-3.txt" "$I/none.txt" "$I/$stamp-1.txt.done"; do
    run "done" "$_f" --as 13 --bucket "$B"
    same "A2 done refuses ${_f#"$W"/}" "$rc" "1"
done
run "done" "$third" --as '' --bucket "$B"; same "A2 done refuses an empty --as" "$rc" "1"
run "done" "$third" --as '  ' --bucket "$B"; same "A2 done refuses a blank --as" "$rc" "1"
same "A2 a refused done changes nothing" "$(left)" "$before"

D="$W/ways"; mkdir -p "$D"
run add --bucket "$D" --line 'an invented rule' --words-file "$w"
way="$out"
refused_done() {
    local name="$1" want="$2"; shift 2
    run "done" "$way" --bucket "$D" "$@"
    same "A2 done refuses $name, says what to use, and the file still waits" "$rc/$(printf '%s\n' "$err" | grep -cF -- "$want")/$(find "$D" -type f)" "1/1/$way"
}
refused_done "a --reason made only of digits" "use --as" --reason 12
refused_done "a --reason of digits and spaces" "use --as" --reason ' 1 2 '
refused_done "--as and --reason together" "not both" --as 12 --reason 'not a rule'
refused_done "--reason and --as together" "not both" --reason 'not a rule' --as 12
refused_done "neither --as nor --reason" "or --reason"
refused_done "an --as that is no number" "use --reason" --as 'not a rule'
refused_done "an --as with a line break" "use --reason" --as '12
13'
refused_done "an empty --reason" "--reason" --reason ''
refused_done "a --reason with a line break" "--reason" --reason 'one
two'
run list --bucket "$B"
same "A2 a link in the folder is not listed" "$out" "$third"
rm -f "$I/link.txt"

if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP - A2 a folder without write right: this runs as root"
else
    R="$W/readonly"; mkdir -p "$R/specs/decisions/inbox"; chmod 555 "$R/specs/decisions/inbox"
    if test_dir_unwritable "$R/specs/decisions/inbox" "A2 a folder without write right"; then
        CLAUDE_CODE_SESSION_ID=session-five run add --bucket "$R" --line 'an invented rule' --words-file "$w"
        same "A2 a folder without write right: exit 1, Operator rule: and the caller's id" "$rc/$(printf '%s\n' "$err" | grep -c 'Operator rule:')/$(ready session-five)" "1/1/1"
    fi
    chmod 755 "$R/specs/decisions/inbox"
fi

K="$W/clock"; mkdir -p "$K" "$W/badclock"
printf '#!/bin/sh\nexit 1\n' > "$W/badclock/date"; chmod +x "$W/badclock/date"
rc=0; err="$(PATH="$W/badclock:$PATH" bash "$SUT" add --bucket "$K" --line 'an invented rule' --words-file "$w" 2>&1)" || rc=$?
same "A1 a clock that fails: exit 1, Operator rule:, and nothing is handed in" "$rc/$(printf '%s\n' "$err" | grep -c 'the time cannot be read.*Operator rule:')/$(find "$K" -type f | wc -l | tr -d ' ')" "1/1/0"

N="$W/name-taken"; NI="$N/specs/decisions/inbox"; mkdir -p "$NI" "$W/lateln"
printf 'the finished words of another session\n' > "$W/other.done"
cat > "$W/lateln/ln" <<'LN'
#!/bin/sh
for target; do :; done
if [ ! -e "$LATE_ONCE" ]; then : > "$LATE_ONCE"; cp "$LATE_DONE" "$target.done"; fi
exec "$LATE_LN" "$@"
LN
chmod +x "$W/lateln/ln"
rc=0; out="$(LATE_ONCE="$W/late-once" LATE_DONE="$W/other.done" LATE_LN="$(command -v ln)" PATH="$W/lateln:$pin:$PATH" bash "$SUT" add --bucket "$N" --line 'an invented rule' --words-file "$w" 2>"$W/err")" || rc=$?
same "A2 a name that is finished while add runs is not used: the words wait under the next one" "$rc/$out/$(bytes_kept "$NI/$stamp-2.txt" "$w")" "0/$NI/$stamp-2.txt/same"
same "A2 the finished file of the other session is unchanged and alone" "$(cmp -s "$NI/$stamp-1.txt.done" "$W/other.done" && echo same || echo differ)/$([ -e "$NI/$stamp-1.txt" ] && echo there || echo gone)" "same/gone"
run list --bucket "$N"
same "A2 list shows the words handed in meanwhile" "$rc/$out" "0/$NI/$stamp-2.txt"

Z="$W/closed-at-once"; mkdir -p "$Z" "$W/quickln"
cat > "$W/quickln/ln" <<'LN'
#!/bin/sh
"$LATE_LN" "$@" || exit
for target; do :; done
[ ! -e "$LATE_ONCE" ] || exit 0
: > "$LATE_ONCE"
PATH="$LATE_PATH" bash "$LATE_SUT" "done" "$target" --as 12 --bucket "$LATE_BUCKET" >/dev/null 2>&1
LN
chmod +x "$W/quickln/ln"
was="$PATH"
rc=0; out="$(LATE_ONCE="$W/quick-once" LATE_SUT="$SUT" LATE_BUCKET="$Z" LATE_PATH="$was" LATE_LN="$(command -v ln)" PATH="$W/quickln:$pin:$PATH" bash "$SUT" add --bucket "$Z" --line 'an invented rule' --words-file "$w" 2>"$W/err")" || rc=$?
same "A2 words the chief keeps while add still runs are not handed in a second time" "$rc/$out/$(find "$Z" -type f)" "0/$Z/specs/decisions/inbox/$stamp-1.txt/$Z/specs/decisions/inbox/$stamp-1.txt.done"

foreign() {
    local name="$1" bucket="$W/foreign-$2" waits
    mkdir -p "$bucket"
    run add --bucket "$bucket" --line 'an invented rule' --words-file "$w"
    waits="$out"
    case "$2" in
        empty) : > "$waits.done" ;;
        other) cp "$W/other.done" "$waits.done" ;;
        link) ln -s "$bucket/nowhere" "$waits.done" ;;
        linked) { sed -n '1,4p' "$waits"; echo 'kept as: 12'; sed '1,4d' "$waits"; } > "$bucket/copy"; ln -s "$bucket/copy" "$waits.done" ;;
        folder) mkdir "$waits.done" ;;
        cut) { sed -n '1,4p' "$waits"; echo 'kept as: 12'; echo; } > "$waits.done" ;;
        blank) { sed -n '1,4p' "$waits"; echo 'kept as: '; sed '1,4d' "$waits"; } > "$waits.done" ;;
        pipe) mkfifo "$waits.done" ;;
    esac
    run "done" "$waits" --as 12 --bucket "$bucket"
    same "A2 $name is there already: done refuses and the words still wait" "$rc/$(bytes_kept "$waits" "$w")" "1/same"
    run list --bucket "$bucket"
    same "A2 $name does not take the words off the list" "$rc/$out" "0/$waits"
}
foreign "an empty finished file" empty
foreign "a finished file with other words" other
foreign "a finished file that is a link to nothing" link
foreign "a finished file that is a link to the right words" linked
foreign "a folder with the name of the finished file" folder
foreign "a finished file without the words" cut
foreign "a finished file that does not say what the words are kept as" blank
foreign "a pipe with the name of the finished file" pipe

P="$W/no-python"; mkdir -p "$P" "$W/badpython"
printf '#!/bin/sh\nexit 1\n' > "$W/badpython/python3"; chmod +x "$W/badpython/python3"
run add --bucket "$P" --line 'an invented rule' --words-file "$w"
waits="$out"
blind() { rc=0; out="$(PATH="$W/badpython:$PATH" bash "$SUT" "$@" --bucket "$P" 2>"$W/err")" || rc=$?; err="$(cat "$W/err")"; }
told() { printf '%s\n' "$err" | grep -c 'cannot be compared.*python3.*still waits'; }
blind "done" "$waits" --as 12
same "A2 done without a working python3: exit 1, it says so, and only the waiting file is there" "$rc/$(told)/$(find "$P" -type f)" "1/1/$waits"
blind "done" "$waits" --as 12
same "A2 a second done without a working python3 says the same" "$rc/$(told)/$(find "$P" -type f)" "1/1/$waits"
blind list
same "A2 list without a working python3 still shows the words" "$rc/$out" "0/$waits"
{ sed -n '1,4p' "$waits"; echo 'kept as: 12'; sed '1,4d' "$waits"; } > "$waits.done"
blind "done" "$waits" --as 12
same "A2 with the right finished file there, done without a working python3 does not call it wrong" "$rc/$(told)/$(bytes_kept "$waits" "$w")" "1/1/same"
run "done" "$waits" --as 12 --bucket "$P"
same "A2 done completes it once python3 works again" "$rc/$(bytes_kept "$waits.done" "$w")/$([ -e "$waits" ] && echo there || echo gone)" "0/same/gone"

V="$W/late-pipe"; mkdir -p "$V" "$W/pipegrep"
run add --bucket "$V" --line 'an invented rule' --words-file "$w"
waits="$out"
{ sed -n '1,4p' "$waits"; echo 'kept as: 12'; sed '1,4d' "$waits"; } > "$waits.done"
cat > "$W/pipegrep/grep" <<'GREP'
#!/bin/sh
rm -f "$LATE_DONE"; mkfifo "$LATE_DONE"
exec "$LATE_GREP" "$@"
GREP
chmod +x "$W/pipegrep/grep"
if [ -n "${_TIMEOUT_BIN:-}" ]; then
    rc=0; LATE_DONE="$waits.done" LATE_GREP="$(command -v grep)" PATH="$W/pipegrep:$PATH" "$_TIMEOUT_BIN" 20 bash "$SUT" list --bucket "$V" >/dev/null 2>&1 || rc=$?
    same "A2 a finished file that turns into a pipe while list looks at it does not hold list up" "$rc" "0"
else
    echo "SKIP - A2 a finished file that turns into a pipe: no timeout command here"
fi

if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP - A2 a closed folder above the inbox: this runs as root"
else
    C="$W/closed"; mkdir -p "$C"
    run add --bucket "$C" --line 'an invented rule' --words-file "$w"
    chmod 000 "$C/specs/decisions"
    run list --bucket "$C"
    chmod 755 "$C/specs/decisions"
    same "A2 list with a closed folder above the inbox: exit 1 and a word about it, never an empty list" "$rc/$out/$(printf '%s\n' "$err" | grep -c 'cannot be read')" "1//1"
fi

Q="$W/report"; mkdir -p "$Q/specs/decisions"
printf 'OPERATOR words of 950, invented, filed and never recorded.\n' > "$Q/specs/decisions/verbatim-decision-950-x.txt"
rep_before="$(bash "$RIF" report --bucket "$Q" 2>&1)"
run add --bucket "$Q" --line 'an invented rule' --words-file "$w"
same "A3 a file waits beside the numbered list" "$rc" "0"
same "A3 the report on the decisions prints the same with a waiting file" "$(bash "$RIF" report --bucket "$Q" 2>&1)" "$rep_before"
same "A3 the report it compares is not empty" "$(printf '%s\n' "$rep_before" | grep -c '^UNRECORDED 950 ')" "1"

always_rules="$(awk '/^## Always$/{in_always=1; next} /^## /{in_always=0} in_always' "$HERE/../../AGENTS.md")"
inbox_rule="- When the operator tells you a rule, hand it in with \`bash <main checkout>/scripts/handover/rulings-inbox.sh add --words-file <file> --line <one line>\`."
inbox_rel="${inbox_rule#*<main checkout>/}"
inbox_rel="${inbox_rel%% *}"
same "A4 AGENTS.md tells agents to hand in operator rules with an existing executable rulings-inbox.sh" "$(printf '%s\n' "$always_rules" | grep -cFx -- "$inbox_rule")/$([ -f "$HERE/../../$inbox_rel" ] && [ -x "$HERE/../../$inbox_rel" ] && echo yes || echo no)" "1/yes"

same "no temporary file is left in any folder" "$(hidden "$B")$(hidden "$E")$(hidden "$Q")" "000"
same "nothing in the words was run" "$([ -e pwned ] && echo ran || echo no)" "no"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
