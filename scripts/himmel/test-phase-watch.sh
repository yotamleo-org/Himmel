#!/usr/bin/env bash
# Promise: when the built safety program is out of use for ten minutes, the chief is told once and told what to run.
# Layer: runs phase-watch.sh with stand-ins for the clock, phase-program.sh, the sender and ssh.
# Nearest test: test-phase-program.sh proves what `due` answers.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)" || exit 1
. "$here/../lib/prim.sh" || exit 1
tmp="$(tmpdir)" && tmp="$(cd "$tmp" && pwd -P)" || exit 1
trap 'rm -rf "$tmp"' EXIT

fail=0
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1 (want '$3', got '$2')"; fail=1; fi; }

repo="$tmp/home/my repo"
mkdir -p "$repo/scripts/himmel" "$repo/scripts/audits" "$repo/scripts/lib" "$tmp/bin"
cp "$here/phase-watch.sh" "$repo/scripts/himmel/" || exit 1
cp "$here/../lib/prim.sh" "$here/../lib/portable-timeout.sh" "$repo/scripts/lib/" || exit 1
cat > "$repo/scripts/himmel/phase-program.sh" <<'STUB'
[ "$*" = "due refs/remotes/origin/main" ] && [ -s "$DUE" ] || exit 3
[ "$(cat "$DUE")" != unreadable ] || exit 1
cat "$DUE"
STUB
cat > "$repo/scripts/audits/chief-alert.sh" <<'STUB'
[ ! -e "$SENT.down" ] || exit 1
printf '%s\n' "$1" >> "$SENT"
STUB
real_date="$(command -v date)"
cat > "$tmp/bin/date" <<STUB
#!/usr/bin/env bash
[ "\$1" != +%s ] || { cat "$tmp/clock"; exit; }
exec "$real_date" "\$@"
STUB
cat > "$tmp/bin/ssh" <<'STUB'
#!/usr/bin/env bash
[ ! -e "$OTHER.down" ] || exit 255
while [ "$1" = -o ]; do shift 2; done
echo "$*" > "$OTHER.asked"
[ "$1" != hangs ] || { touch "$OTHER.held-up"; exit 1; }
shift
cd "$OTHER" && HOME="$OTHER" DUE="$OTHER/due" exec bash -c "$*"
STUB
cat > "$tmp/bin/timeout" <<'STUB'
#!/usr/bin/env bash
[ "$1" != --version ] || exit 0
shift
case " $* " in
    *" hangs "*)
        for ((i = 0; i < 100; i++)); do [ ! -e "$OTHER.asked" ] || exit 124; sleep 0.1; done
        touch "$OTHER.held-up"
        exit 124 ;;
esac
exec "$@"
STUB
chmod +x "$tmp/bin/date" "$tmp/bin/ssh" "$tmp/bin/timeout"
export HOME="$tmp/home" DUE="$tmp/due" SENT="$tmp/sent" OTHER="$tmp/other" PATH="$tmp/bin:$PATH"

at() { perl -e 'utime $ARGV[0], $ARGV[0], $ARGV[1] or exit 1' "$1" "$2"; }
placed() { mkdir -p "$1/.himmel/phase" "$1/.himmel/log" && : > "$1/.himmel/phase/himmel" && : > "$1/.himmel/log/answered.log"; }
fresh() { rm -rf "$HOME/.himmel"; placed "$HOME"; : > "$DUE"; : > "$SENT"; }
look() {
    echo "$1" > "$tmp/clock"
    at "$2" "$HOME/.himmel/phase" && at "$3" "$HOME/.himmel/log/answered.log"
    bash "$repo/scripts/himmel/phase-watch.sh" look 2>> "$tmp/err"
}
sent() { grep -c . "$SENT"; }

pulled=1798839631 last_answer=1798839949
fresh
echo 38c176e66d7e > "$DUE"
told_at=""
for ((now = pulled - 31; now < pulled + 7200; now += 300)); do
    [ "$now" -ge "$pulled" ] || { : > "$DUE"; look "$now" "$now" "$now"; echo 38c176e66d7e > "$DUE"; continue; }
    answered=$now
    [ "$now" -le "$last_answer" ] || answered=$last_answer
    look "$now" "$now" "$answered"
    [ -n "$told_at" ] || [ "$(sent)" = 0 ] || told_at=$(((now - pulled) / 60))
done
ok "1 January, 22:40:31 new checksum, 22:45:49 last answer: told after 14 minutes, at 22:55" "$told_at" 14
ok "and told once in two hours" "$(sent)" 1
ok "the line says what to run" "$(grep -c 'Run himmel-update' "$SENT")" 1

t=1800000000
fresh
for m in 0 5 10 15 20; do look $((t + m * 60)) $((t + m * 60)) $((t - 60)); done
ok "checks asked and none answered, right program: told once" "$(sent)" 1
ok "the line gives the minutes without an answer" "$(grep -c 'answered no check for 11 minutes' "$SENT")" 1
ok "the line names the look at the cause, as an update would change nothing" "$(grep -c 'phase-program.sh count' "$SENT") $(grep -c himmel-update "$SENT")" "1 0"
look $((t + 1500)) $((t + 1500)) $((t + 1500))
for m in 30 35 40; do look $((t + m * 60)) $((t + m * 60)) $((t + 1500)); done
ok "it worked again and stopped again: told again" "$(sent)" 2

fresh
for m in 0 5 10 15 20; do look $((t + m * 60)) $((t + m * 60 - 20)) $((t + m * 60 - 20)); done
ok "a program that answers: silent" "$(sent)" 0
for m in 30 60 90; do look $((t + m * 60)) $((t + 1180)) $((t + 1180)); done
look $((t + 7200)) $((t + 7199)) $((t + 1180))
look $((t + 7500)) $((t + 7490)) $((t + 7490))
ok "hours without work, then the first check: silent" "$(sent)" 0

fresh
for m in 5 10 15 20; do look $((t + m * 60)) $((t + 120)) "$t"; done
ok "the last check of the day got no answer, then nobody works: silent" "$(sent)" 0

fresh
echo abc > "$DUE"
look "$t" "$t" "$t"
: > "$DUE"
look $((t + 300)) $((t + 300)) $((t + 300))
echo abc > "$DUE"
look $((t + 660)) $((t + 660)) $((t + 660))
ok "a new checksum placed within ten minutes: silent" "$(sent)" 0

fresh
rm "$HOME/.himmel/phase/himmel"
for m in 0 5 10 15; do look $((t + m * 60)) $((t + m * 60)) $((t - 9000)); done
ok "a program that is switched off: silent" "$(sent)" 0

fresh
echo unreadable > "$DUE"
look "$t" "$t" "$t"
ok "the checksum cannot be compared: an error, silent for the chief" "$? $(sent)" "1 0"

fresh
echo abc > "$DUE"
touch "$SENT.down"
for m in 0 5 10; do look $((t + m * 60)) $((t + m * 60)) $((t + m * 60)); done
rm "$SENT.down"
look $((t + 900)) $((t + 900)) $((t + 900))
ok "a line that could not be sent goes with the next look" "$(sent)" 1

fresh
placed "$OTHER"
mkdir -p "$HOME/.himmel/state" && ln -s "$repo" "$OTHER/my repo" && echo abc > "$OTHER/due"
printf 'hangs\nsecond' > "$HOME/.himmel/state/phase-watch.hosts"
for m in 0 5 10 15; do look $((t + m * 60)) $((t + m * 60)) $((t + m * 60)); done
ok "the second computer alone is behind: one line, with its name" "$(sent) $(grep -c 'on second:' "$SENT")" "1 1"
ok "it is asked by its path in the home folder" "$(cat "$OTHER.asked")" 'second bash my\ repo/scripts/himmel/phase-watch.sh facts'
ok "a computer before it that never replies has a time limit and holds up nobody" "$([ -e "$OTHER.held-up" ] && echo held up)" ""
touch "$OTHER.down"
: > "$tmp/err"
look $((t + 1200)) $((t + 1200)) $((t + 1200))
ok "a second computer that gives no answer: silent for the chief, said in the log" "$? $(sent) $(grep -c 'no answer from second' "$tmp/err")" "1 1 1"

rm "$OTHER.down"
fresh
mkdir -p "$HOME/.himmel/state"
echo here > "$HOME/.himmel/state/phase-watch.hosts"
for m in 0 5 10 15; do look $((t + m * 60)) $((t + m * 60)) $((t + m * 60)); done
ok "a second computer with the name here keeps its own times" "$(sent) $(grep -c 'on here:' "$SENT")" "1 1"
exit "$fail"
