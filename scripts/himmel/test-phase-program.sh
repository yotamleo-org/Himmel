#!/usr/bin/env bash
# scripts/himmel/test-phase-program.sh - `on` places only the file whose digest was named, `off` removes it, and the wrapper follows both.
# Promise: an unchecked or half-copied file would become the program, or `off` would not bring today's command back.
# Platform guard: Linux/macOS bash 3.2+ (sha256sum or shasum) and jq. Every run has a temporary HOME.
set -uo pipefail
unset HIMMEL_HOOK_INTEGRITY_DIR

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
tmp="$(tmpdir)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"; mkdir -p "$HOME"
fails=0; passes=0
pass()  { echo "ok - $1"; passes=$((passes+1)); }
flunk() { echo "FAIL - $1"; fails=$((fails+1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else flunk "$1: [$2]!=[$3]"; fi; }
sha_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'; else shasum -a 256 "$1" | awk '{ print $1 }'; fi; }

co="$tmp/checkout"; PIN="$co/scripts/hooks/lib/phase-pin.sh"
mkdir -p "$co/scripts/himmel/phase" "$co/scripts/hooks/lib" "$co/scripts/lib"
cp "$HERE/../lib/resolve-node.sh" "$HERE/../lib/release-check.sh" "$co/scripts/lib/"
cp "$HERE/phase-program.sh" "$HERE/phase-entry.sh" "$co/scripts/himmel/"
CMD="$co/scripts/himmel/phase-program.sh"
BIN="$HOME/.himmel/phase/himmel"
RECORD="$HOME/.himmel/phase/placed"
built="$tmp/built"
cat > "$built" <<'BUILT'
#!/bin/sh
while [ $# -gt 1 ]; do [ "$1" != --report ] || printf 'ran a.sh\nallow\n' > "$2"; shift; done
BUILT
export CLAUDE_PROJECT_DIR="$tmp/proj"; mkdir -p "$CLAUDE_PROJECT_DIR/scripts/himmel/phase"
printf 'a.sh\n' > "$CLAUDE_PROJECT_DIR/scripts/himmel/phase/shell-chain.checks"
digest=$(sha_of "$built")
cmd() { bash -p "$CMD" "$@" > /dev/null 2>&1; rc=$?; }
place_state() { if [ -e "$BIN" ]; then echo placed; else echo absent; fi; }
today_runs() { printf '{}' | bash -p "$HERE/phase-entry.sh" PostToolUse shell-chain 9 'echo today' 2>&1; }
zeros=0000000000000000000000000000000000000000000000000000000000000000
write_pin() { printf '%s\n' '# shellcheck shell=bash' "export PHASE_PIN_PROGRAM=$1" "export PHASE_PIN_WRAPPER=$zeros" "export PHASE_PIN_ENTRY='shell-chain $zeros $zeros'" > "$PIN"; }

check "no pin file: on is refused, and says why" "$(bash -p "$CMD" on "$built" "$digest" 2>&1; echo "rc=$?")" "phase program: no pin file in this checkout; nothing changed
rc=1"
check "no pin file: nothing placed" "$(place_state)" "absent"
printf '%s\n' "export PHASE_PIN_WRAPPER=$zeros" > "$PIN"
check "a pin file without a program line: on is refused, and says why" "$(bash -p "$CMD" on "$built" "$digest" 2>&1; echo "rc=$?")" "phase program: the pin file of this checkout has another form; nothing changed
rc=1"
case "$(uname -sm)" in
    'Linux x86_64') mine=linux_amd64 other=darwin_arm64 ;;
    'Linux aarch64') mine=linux_arm64 other=linux_amd64 ;;
    'Darwin arm64') mine=darwin_arm64 other=linux_amd64 ;;
    *) mine=darwin_amd64 other=linux_amd64 ;;
esac
say_on() { OSTYPE=$1 HOSTTYPE=$2 bash -p "$CMD" on "$built" "$digest" 2>&1; echo "rc=$?"; }
line_of() { printf 'export PHASE_PIN_PROGRAM_%s=%s' "$1" "$2"; }
pin_of() { printf '%s\n' '# shellcheck shell=bash' "export PHASE_PIN_PROGRAM=$1" "${@:2}" > "$PIN"; }
bare="export PHASE_PIN_WRAPPER=$zeros"
entry_of() { printf "export PHASE_PIN_ENTRY='%s'" "$1"; }
chain_entry="$(entry_of "shell-chain $zeros $zeros")"
wrapper="$bare"$'\n'"$chain_entry"
another_form="phase program: the pin file of this checkout has another form; nothing changed
rc=1"
pin_of "$zeros" "$(line_of "$mine" "$digest")" "$wrapper"
check "the pin names a digest for this system: on places it" "$(say_on "$OSTYPE" "$HOSTTYPE")" "phase program: on, $digest
rc=0"
cmd off
for faked in 'darwin26 arm64' 'linux-gnu x86_64'; do
    pin_of "$digest" "$(line_of "$other" "$digest")" "$wrapper"
    check "only another system has a line, the environment says $faked: on is refused" "$(say_on "${faked% *}" "${faked#* }")" "phase program: the pin file of this checkout has no program line for this computer; nothing changed
rc=1"
done
pin_of "$zeros" "$(line_of "$mine" "$digest")" "$(line_of "$mine" "$digest")" "$wrapper"
check "this system twice: on is refused" "$(say_on "$OSTYPE" "$HOSTTYPE")" "$another_form"
pin_of "$zeros" "$wrapper" "$(line_of "$mine" "$digest")"
check "a system after the wrapper: on is refused" "$(say_on "$OSTYPE" "$HOSTTYPE")" "$another_form"
printf '%s\n' '# shellcheck shell=bash' "$(line_of "$mine" "$digest")" "$wrapper" > "$PIN"
check "no general program line: on is refused" "$(say_on "$OSTYPE" "$HOSTTYPE")" "$another_form"
pin_of "$digest" "$wrapper"
printf '%s' "$(cat "$PIN")" > "$PIN.cut" && mv "$PIN.cut" "$PIN"
check "no end of line at the end: on is refused" "$(say_on "$OSTYPE" "$HOSTTYPE")" "$another_form"
for fault in "" "$(entry_of "shell-chain $zeros")" "$(entry_of "shell-chain $zeros $zeros $zeros")" "$(entry_of "shell-chain $zeros ${zeros%0}g")" \
    "$(entry_of "shell/chain $zeros $zeros")" "${chain_entry%?}" "$chain_entry"$'\n'"$chain_entry" "$chain_entry"$'\n'"$(entry_of "a-check $zeros $zeros")"; do
    printf '%s\n' '# shellcheck shell=bash' "export PHASE_PIN_PROGRAM=$digest" "$bare" ${fault:+"$fault"} > "$PIN"
    check "an entry line the starter does not take (${fault:-none}): on is refused" "$(say_on "$OSTYPE" "$HOSTTYPE")" "$another_form"
done
pin_of "$digest" "$wrapper"
printf '%s\0\n' "$(cat "$PIN")" > "$PIN.zero" && mv "$PIN.zero" "$PIN"
check "a zero byte at the end of a line: on is refused" "$(say_on "$OSTYPE" "$HOSTTYPE")" "$another_form"
check "a pin file of another form: nothing placed" "$(place_state)" "absent"
write_pin "$zeros"

cmd on "$built" 0000000000000000000000000000000000000000000000000000000000000000
check "wrong digest: refused" "$rc" "1"
check "wrong digest: nothing placed" "$(place_state)" "absent"
check "wrong digest: no leftover file" "$(find "$HOME/.himmel/phase" -type f ! -name off 2>/dev/null | wc -l | tr -d ' ')" "0"
write_pin "$digest"

mkdir -p "$tmp/failing"; printf '#!/bin/sh\nexit 1\n' > "$tmp/failing/sha256sum"; chmod 755 "$tmp/failing/sha256sum"
PATH="$tmp/failing:$PATH" bash -p "$CMD" on "$built" "" > /dev/null 2>&1; rc=$?
check "empty digest with a failing checksum tool: usage" "$rc" "2"
check "empty digest: nothing placed" "$(place_state)" "absent"

mkdir -p "$BIN"
cmd on "$built" "$digest"
check "a directory at the fixed place: refused" "$rc" "1"
rmdir "$BIN"

mkdir -p "$RECORD"
cmd on "$built" "$digest"
check "a directory where the record goes: refused" "$rc" "1"
check "a directory where the record goes: nothing placed" "$(place_state)" "absent"
rmdir "$RECORD"

cmd on "$tmp/no-such-file" "$digest"
check "missing built file: refused" "$rc" "1"

cmd on "$built" "$digest"
check "on: exit 0" "$rc" "0"
check "on: the file stands at the fixed place" "$(sha_of "$BIN")" "$digest"
check "on: it can be run" "$([ -x "$BIN" ] && echo yes || echo no)" "yes"
check "on: the record holds the digest" "$(grep -c "^sha256=$digest\$" "$RECORD")" "1"
check "on: the record holds the size" "$(grep -c "^size=$(wc -c < "$BIN" | tr -d ' ')\$" "$RECORD")" "1"
check "on: the record holds the time" "$(grep -cE '^mtime=[0-9]+$' "$RECORD")" "1"
check "after on: the wrapper uses the program" "$(today_runs)" ""
mkdir -p "$HOME/.himmel/log"
printf 'entry=group-a\nentry=group-a\nentry=group-a\n' > "$HOME/.himmel/log/answered.log"
printf 'time=t entry=group-a event=Stop cause=time status=137 session=s\ntime=t entry=group-b event=Stop cause=status status=44 session=s\n' > "$HOME/.himmel/log/fallback.log"
check "count: calls through Go and fallbacks by cause, per entry" "$(bash -p "$CMD" count)" "group-a: 3 through Go, 1 fallbacks (time 1)
group-b: 0 through Go, 1 fallbacks (status 1)"
printf 'time=t entry=shell-chain event=PreToolUse cause=pin status=- session=s\n' > "$HOME/.himmel/log/fallback.log"
check "count: sessions behind the pin stand apart from fallbacks" "$(bash -p "$CMD" count | grep '^shell-chain')" "shell-chain: 0 through Go, 0 fallbacks, 1 sessions behind the pin"
rm -f "$HOME/.himmel/log/answered.log"
bash -p "$CMD" count > /dev/null 2>&1; rc=$?
check "count with one of the two logs: exit 0" "$rc" "0"
rm -f "$HOME/.himmel/log/fallback.log"
check "count with no calls" "$(bash -p "$CMD" count)" "no calls yet"

printf 'other\n' > "$tmp/other"
cmd on "$tmp/other" "$digest"
check "a later wrong file: refused" "$rc" "1"
check "a later wrong file: the placed one stays" "$(sha_of "$BIN")" "$digest"

printf '#!/bin/sh\nexit 0\n' > "$tmp/second"
mkdir -p "$tmp/slow-mv"
# shellcheck disable=SC2016
printf '#!/bin/sh\n"%s" "$@" || exit\ncase "$3" in */.himmel/phase/himmel) [ -e "%s/ran" ] || { : > "%s/ran"; cat "%s/second-pin" > "%s"; bash -p "%s" on "%s/second" %s > /dev/null 2>&1; echo $? > "%s/second-rc"; } ;; esac\n' \
    "$(command -v mv)" "$tmp" "$tmp" "$tmp" "$PIN" "$CMD" "$tmp" "$(sha_of "$tmp/second")" "$tmp" > "$tmp/slow-mv/mv"
chmod 755 "$tmp/slow-mv/mv"
write_pin "$(sha_of "$tmp/second")"
mv "$PIN" "$tmp/second-pin"
write_pin "$digest"
PATH="$tmp/slow-mv:$PATH" bash -p "$CMD" on "$built" "$digest" > /dev/null 2>&1
check "two on side by side: the record is the standing program's" "$(sed -n 's/^sha256=//p' "$RECORD")" "$(sha_of "$BIN")"
check "two on side by side: the second is refused" "$(cat "$tmp/second-rc")" "1"
write_pin "$digest"

check "state: the placed file agrees with its record" "$(bash -p "$CMD" state | head -n 1)" "program: $digest"
printf '\n' >> "$BIN"
check "state: a changed placed file is named" "$(bash -p "$CMD" state | head -n 1)" "program: $digest (the placed file differs from this record)"

cmd off
check "off: exit 0" "$rc" "0"
check "off: the file is gone" "$(place_state)" "absent"
check "off: the record is gone" "$([ -e "$RECORD" ] && echo yes || echo no)" "no"
check "after off: today's command runs" "$(today_runs)" "today"
cmd off
check "off twice: exit 0" "$rc" "0"

mkdir -p "$tmp/off-between"
# shellcheck disable=SC2016
printf '#!/bin/sh\n"%s" "$@" || exit\ncase "$3" in */.himmel/phase/himmel) bash -p "%s" off > /dev/null 2>&1 ;; esac\n' "$(command -v mv)" "$CMD" > "$tmp/off-between/mv"
chmod 755 "$tmp/off-between/mv"
check "off in the middle of on: on says that it is off" "$(PATH="$tmp/off-between:$PATH" bash -p "$CMD" on "$built" "$digest" 2>&1; echo "rc=$? $(place_state)")" "phase program: it was switched off meanwhile, so it is off
rc=1 absent"
cmd off

write_pin "$zeros"
cmd on "$built" "$digest"
check "the pin file names another program: refused" "$rc" "1"
check "the pin file names another program: nothing placed" "$(place_state)" "absent"
write_pin "$digest"
cmd on "$built" "$digest"
check "the pin file names this program: placed" "$rc" "0"
printf 'a.sh\n' > "$co/scripts/himmel/phase/shell-chain.checks"
mkdir -p "$HOME/.claude/himmel/hook-integrity"
printf '{"pins":{"scripts/hooks/lib/phase-pin.sh":"%s"}}' "$(git hash-object --no-filters "$PIN")" > "$HOME/.claude/himmel/hook-integrity/s-1.json"
check "a pin file lets the wrapper start the program before a call" \
    "$(printf '{"session_id":"s-1"}' | CLAUDE_PROJECT_DIR="$co" bash -p "$co/scripts/himmel/phase-entry.sh" PreToolUse shell-chain 180 'echo today' 2>&1)" ""
cmd off

cmd off
rm "$HOME/.himmel/phase/off"
git -C "$co" init -q -b main
git -C "$co" config user.name t
git -C "$co" config user.email t@invalid
save_pin() { git -C "$co" add -A && git -C "$co" commit -q --allow-empty -m pin; }
on_main() { git -C "$co" update-ref refs/remotes/origin/main HEAD; }
mkdir -p "$tmp/net"
cat > "$tmp/net/curl" <<'NET'
#!/bin/sh
for last in "$@"; do :; done
while [ $# -gt 1 ]; do [ "$1" != -o ] || out=$2; shift; done
echo "$last" >> "$ASKED"
[ -z "$MEANWHILE" ] || sh -c "$MEANWHILE" > /dev/null 2>&1
[ -n "$SERVED" ] || { echo "curl: (22) 404" >&2; exit 22; }
cat "$SERVED" > "$out"
NET
chmod 755 "$tmp/net/curl"
export ASKED="$tmp/asked" MEANWHILE=''
fetch() { : > "$ASKED"; said=$(SERVED=$2 PATH="$tmp/net:$PATH" bash -p "$CMD" "$1" 2>&1); rc=$?; }
left() { find "$HOME/.himmel" -mindepth 1 -name '.*' ! -name '.tick' | wc -l | tr -d ' '; }

pin_of "$digest" "$wrapper"
save_pin; on_main
fetch fetch "$built"
check "no line per system: nothing is fetched" "$rc $(place_state) $(wc -l < "$ASKED" | tr -d ' ')" "3 absent 0"
pin_of "$digest" "$(line_of "$other" "$digest")" "$wrapper"
save_pin; on_main
fetch fetch "$built"
check "no line for this system: nothing is fetched" "$rc $(place_state) $(wc -l < "$ASKED" | tr -d ' ')" "3 absent 0"
pin_of "$zeros" "$(line_of "$mine" "$digest")" "$wrapper"
save_pin
fetch fetch "$built"
check "a pin file that is not on main: nothing is fetched" "$rc $(place_state) $(wc -l < "$ASKED" | tr -d ' ')" "1 absent 0"
on_main
fetch due "$built"
check "due: names the digest and places nothing" "$rc $said $(place_state)" "0 $digest absent"
fetch fetch "$tmp/second"
check "another file is served: nothing is placed" "$rc $(place_state) $(left)" "1 absent 0"
fetch fetch ""
check "nothing is served: nothing is placed" "$rc $(place_state) $(left)" "1 absent 0"
fetch fetch "$built"
check "the named file is served: it is placed" "$rc $(sha_of "$BIN") $(left)" "0 $digest 0"
check "it is asked for by its digest" "$(cat "$ASKED")" "https://github.com/yotamleo-org/Himmel/releases/download/phase-program/himmel-$digest"
fetch fetch "$built"
check "it is placed already: nothing is fetched" "$rc $(wc -l < "$ASKED" | tr -d ' ')" "3 0"
fetch due "$built"
check "it is placed already: nothing is due" "$rc" "3"
printf '\n' >> "$BIN"
fetch fetch "$built"
check "the placed file was changed: the named one comes back" "$rc $(sha_of "$BIN")" "0 $digest"
cmd off
fetch fetch "$built"
check "switched off by hand: an update does not place it again" "$rc $(place_state) $(wc -l < "$ASKED" | tr -d ' ')" "3 absent 0"
cmd on "$built" "$digest"
rm "$BIN"
fetch due "$built"
check "switched on by hand again: an update goes on placing it" "$rc $said" "0 $digest"
echo '# own change' >> "$PIN"
fetch fetch "$built"
check "a pin file with a change of one's own: nothing is fetched" "$rc $(place_state) $(wc -l < "$ASKED" | tr -d ' ')" "1 absent 0"
git -C "$co" checkout -q -- "$PIN"
MEANWHILE="bash -p '$CMD' off"
fetch fetch "$built"
check "switched off during the download: it stays off" "$rc $(place_state) $([ -f "$HOME/.himmel/phase/off" ] && echo marked)" "1 absent marked"
MEANWHILE=''
mkdir -p "$tmp/off-mv"
cat > "$tmp/off-mv/mv" <<OFFMV
#!/bin/sh
"$(command -v mv)" "\$@" || exit
case "\$3" in */.himmel/phase/placed) : > "$HOME/.himmel/phase/off" ;; esac
OFFMV
chmod 755 "$tmp/off-mv/mv"
rm "$HOME/.himmel/phase/off"
PATH="$tmp/off-mv:$PATH" fetch fetch "$built"
check "switched off while it is being placed: it is off" "$rc $(place_state) $(left)" "1 absent 0"
cat > "$tmp/off-mv/mv" <<OFFMV
#!/bin/sh
case "\$3" in */.himmel/phase/placed) : > "$HOME/.himmel/phase/off"; exit 1 ;; esac
exec "$(command -v mv)" "\$@"
OFFMV
rm "$HOME/.himmel/phase/off"
PATH="$tmp/off-mv:$PATH" fetch fetch "$built"
check "switched off and the record cannot be written: it is off" "$rc $(place_state) $(left)" "1 absent 0"
rm "$HOME/.himmel/phase/off"
echo keep > "$tmp/target"
ln -s "$tmp/target" "$HOME/.himmel/phase/off"
fetch fetch "$built"
check "the off mark is a link: it counts as off" "$rc $(place_state)" "3 absent"
cmd off
check "off does not write through a link" "$rc $(cat "$tmp/target") $([ -L "$HOME/.himmel/phase/off" ] && echo link || echo file)" "0 keep file"
rm "$HOME/.himmel/phase/off"
mv "$HOME/.himmel/phase" "$tmp/elsewhere"
ln -s "$tmp/elsewhere" "$HOME/.himmel/phase"
fetch fetch "$built"
check "the program's folder is a link: nothing is fetched" "$rc $(place_state) $(wc -l < "$ASKED" | tr -d ' ')" "1 absent 0"
rm "$HOME/.himmel/phase"
mv "$tmp/elsewhere" "$HOME/.himmel/phase"
MEANWHILE="mv '$HOME/.himmel/phase' '$tmp/elsewhere' && ln -s '$tmp/elsewhere' '$HOME/.himmel/phase'"
fetch fetch "$built"
check "the program's folder becomes a link during the download: nothing is placed" "$rc $(place_state) $(wc -l < "$ASKED" | tr -d ' ')" "1 absent 1"
MEANWHILE=''
rm "$HOME/.himmel/phase"
mv "$tmp/elsewhere" "$HOME/.himmel/phase"
echo ": > '$ASKED.ran'" >> "$co/scripts/lib/release-check.sh"
fetch fetch "$built"
check "a changed helper beside it: it is read, not run" "$rc $(sha_of "$BIN") $([ -e "$ASKED.ran" ] && echo ran || echo not)" "0 $digest not"
git -C "$co" checkout -q -- "$co/scripts/lib/release-check.sh"
chmod 644 "$BIN"
fetch fetch "$built"
check "the placed file cannot be run: it is placed again" "$rc $([ -x "$BIN" ] && echo runs || echo not)" "0 runs"
touch -t 202401010000 "$BIN"
fetch fetch "$built"
check "the record does not fit the placed file: it is placed again" "$rc $(wc -l < "$ASKED" | tr -d ' ')" "0 1"
rm "$BIN"
git -C "$co" update-index --assume-unchanged "$PIN"
pin_of "$zeros" "$(line_of "$mine" "$(sha_of "$tmp/second")")" "$wrapper"
fetch fetch "$tmp/second"
check "a change git was told not to see: nothing is fetched" "$rc $(place_state) $(wc -l < "$ASKED" | tr -d ' ')" "1 absent 0"
git -C "$co" update-index --no-assume-unchanged "$PIN"
git -C "$co" checkout -q -- "$PIN"
git -C "$co" checkout -q -b side
pin_of "$zeros" "$(line_of "$mine" "$(sha_of "$tmp/second")")" "$wrapper"
save_pin
git -C "$co" checkout -q main
git -C "$co" commit -q --allow-empty -m other
git -C "$co" merge -q -s ours -m join side
on_main
git -C "$co" checkout -q side
fetch fetch "$tmp/second"
check "main joined this branch but kept its own pin: nothing is fetched" "$rc $(place_state) $(wc -l < "$ASKED" | tr -d ' ')" "1 absent 0"
git -C "$co" checkout -q main
said=$(bash -p "$CMD" due side 2>&1); rc=$?
check "due for a commit: its pin file counts, not the one here" "$rc" "1"
git -C "$co" checkout -q side
said=$(bash -p "$CMD" due main 2>&1); rc=$?
check "due for a commit: names the digest of that commit" "$rc $said" "0 $digest"
git -C "$co" checkout -q main
pin_of "$zeros" "$(line_of "$mine" "$(sha_of "$tmp/second")")" "$wrapper"
fetch fetch "$tmp/second"
check "a well-formed pin file that is not committed: nothing is fetched" "$rc $(place_state) $(wc -l < "$ASKED" | tr -d ' ')" "1 absent 0"

cmd
check "no verb: usage" "$rc" "2"
cmd on "$built"
check "on without a digest: usage" "$rc" "2"

mkdir -p "$tmp/cwd" "$tmp/no-mktemp" "$tmp/no-cp"
printf '#!/bin/sh\nexit 1\n' > "$tmp/no-mktemp/mktemp"
chmod 755 "$tmp/no-mktemp/mktemp"
: > "$tmp/cwd/.placed"; : > "$tmp/cwd/.live"
write_pin "$digest"
( cd "$tmp/cwd" && PATH="$tmp/no-mktemp:$PATH" bash -p "$CMD" on "$built" "$digest" > /dev/null 2>&1 ); rc=$?
check "no new file can be made: refused" "$rc" "1"
check "no new file can be made: the caller's folder is left alone" "$(find "$tmp/cwd" -type f | wc -l | tr -d ' ')" "2"
check "no new file can be made: the lock is gone" "$([ -d "$HOME/.himmel/phase/.lock" ] && echo held || echo free)" "free"

cmd on "$built" "$digest"
write_pin "$(sha_of "$tmp/second")"
printf 'PreToolUse one x y z\n' > "$tmp/list"
cat > "$tmp/no-cp/cp" <<NOCP
#!/bin/sh
case "\$*" in *"$tmp/list"*) exit 1 ;; esac
exec "$(command -v cp)" "\$@"
NOCP
chmod 755 "$tmp/no-cp/cp"
PATH="$tmp/no-cp:$PATH" bash -p "$CMD" on "$tmp/second" "$(sha_of "$tmp/second")" "$tmp/list" > /dev/null 2>&1; rc=$?
check "the live list cannot be copied: refused" "$rc" "1"
check "the live list cannot be copied: the placed program stays" "$(sha_of "$BIN")" "$digest"
check "the live list cannot be copied: its record stays" "$(sed -n 's/^sha256=//p' "$RECORD")" "$digest"
cmd off

echo "passes=$passes fails=$fails"
[ "$fails" -eq 0 ]
