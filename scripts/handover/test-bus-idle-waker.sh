#!/usr/bin/env bash
# test-bus-idle-waker.sh — scripts/handover/bus-idle-waker.sh: a bus message or
# an inbox line for an idle session injects ONE fixed prompt, never content.
# shellcheck disable=SC2015,SC2016  # pass/fail chains and a literal injection fixture
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
WAKER="$HERE/bus-idle-waker.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/bus-waker.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
export HANDOVER_DIR="$tmp/handovers"
export BUS_WAKER_STATE_DIR="$tmp/wstate"
export BUS_WAKER_BUS_ROOT="$tmp/no-bus-root"
mkdir -p "$HANDOVER_DIR/inbox/.cursor"

FIX="$HERE/fixtures/bus-waker"
cat > "$tmp/qdbus" <<'EOF'
#!/usr/bin/env bash
case "$3" in
  org.kde.konsole.Session.processId)
    if [ -n "${QPID_LATER:-}" ] && [ -e "$QLOG.pid" ]; then printf '%s\n' "$QPID_LATER"; else printf '%s\n' "$QPID"; fi
    : > "$QLOG.pid" ;;
  org.kde.konsole.Session.getAllDisplayedText)
    if [ -n "${QSCREEN_LATER:-}" ] && [ -e "$QLOG.screen" ]; then cat "$QSCREEN_LATER"; else cat "$QSCREEN"; fi
    : > "$QLOG.screen" ;;
  *)
    printf '%s\n' "$*" >> "$QLOG"
    if [ "${QFAIL_COMPACT:-0}" -eq 1 ] && [[ ${4:-} == /compact\ * ]]; then exit 1; fi ;;
esac
EOF
cat > "$tmp/bus" <<'EOF'
#!/usr/bin/env bash
case "$1" in unread|tip) ;; *) exit 0 ;; esac
# BUS_AFTER_CALLS=<k> BUS_N_AFTER=<m> BUS_TIP_AFTER=<t>: after k unread calls the count turns into m and the
# newest record number into t (a read, an inbox line, or a new bus message). BUS_AFTER2_CALLS=<k2> BUS_N_AFTER2=<m2>
# turns the count into m2 after k2 calls (a read to 0, then a new message).
if [ "$1" = unread ] && { [ -n "${BUS_AFTER_CALLS:-}" ] || [ -n "${BUS_FAIL_FROM:-}" ]; }; then
  c=$(cat "$QLOG.busn" 2>/dev/null || echo 0); c=$((c + 1)); printf '%s' "$c" > "$QLOG.busn"
fi
c=$(cat "$QLOG.busn" 2>/dev/null || echo 0)
if [ "$1" = tip ]; then
  if [ -n "${BUS_TIP_FAIL:-}" ]; then
    t=$(cat "$QLOG.tipn" 2>/dev/null || echo 0); t=$((t + 1)); printf '%s' "$t" > "$QLOG.tipn"
    [ "$t" -gt "$BUS_TIP_FAIL" ] || exit 1
  fi
  if [ -n "${BUS_TIP_AT_SEND:-}" ] && [ "$(wc -l < "$QLOG")" -ge "${BUS_TIP_SEND_LINES:-0}" ]; then printf '%s\n' "$BUS_TIP_AT_SEND"; exit 0; fi
  if [ -n "${BUS_AFTER_CALLS:-}" ] && [ "$c" -gt "$BUS_AFTER_CALLS" ]; then printf '%s\n' "${BUS_TIP_AFTER:-0}"; else printf '%s\n' "${BUS_TIP:-0}"; fi
  exit 0
fi
if [ -n "${BUS_FAIL_FROM:-}" ] && [ "$c" -gt "$BUS_FAIL_FROM" ] && [ "$c" -le "${BUS_FAIL_TO:-0}" ]; then printf '1\n'; exit 1; fi
if [ -n "${BUS_AFTER2_CALLS:-}" ] && [ "$c" -gt "$BUS_AFTER2_CALLS" ]; then printf '%s\n' "${BUS_N_AFTER2:-0}"; exit 0; fi
if [ -n "${BUS_AFTER_CALLS:-}" ] && [ "$c" -gt "$BUS_AFTER_CALLS" ]; then printf '%s\n' "${BUS_N_AFTER:-0}"; exit 0; fi
printf '%s\n' "${BUS_N:-0}"
EOF
chmod +x "$tmp/qdbus" "$tmp/bus"
export QLOG="$tmp/qlog" QPID=4242 QSCREEN="$FIX/screen-idle.txt" BUS_WAKER_PROC="$tmp/proc"
mkdir -p "$tmp/proc/4242" "$tmp/proc/4343" "$tmp/proc/4444" "$tmp/proc/4646"
printf 'claude\0-n\0legX\0' > "$tmp/proc/4242/cmdline"
printf 'claude\0-n\0HIMMEL-nextleg-2026-10-19H-roadmap-chief\0' > "$tmp/proc/4343/cmdline"
printf 'zsh\0' > "$tmp/proc/4444/cmdline"
printf 'python3\0-n\0legX\0' > "$tmp/proc/4646/cmdline"
FIXED='You have unread himmel messages: call mcp__himmel-bus__read now.'

run() {
  local polls="$1" grace="$2"; shift 2
  : > "$QLOG"; rm -f "$QLOG.pid" "$QLOG.screen" "$QLOG.busn" "$QLOG.tipn"
  BUS_WAKER_QDBUS="$tmp/qdbus" BUS_WAKER_BUS="$tmp/bus" \
    bash "$WAKER" --name legX --service org.kde.konsole-1 --session /Sessions/3 \
    --poll 0.2 --grace "$grace" --rewake 100 --max-polls "$polls" "$@" >/dev/null 2>"$QLOG.err"
  RUN_RC=$?
}

echo "== waker =="
BUS_N=0 run 4 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "nothing unread: nothing sent" || fail "nothing unread but sent: $(cat "$QLOG")"

BUS_N=2 run 3 60
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "unread inside the grace window (hook may still deliver): nothing sent" || fail "sent inside grace"

BUS_N=2 run 8 0.5
n=$(grep -c sendText "$QLOG")
[ "$RUN_RC" -eq 0 ] && [ "$n" -eq 2 ] && pass "unread past grace: one wake is two sendText calls (rewake holds the next)" || fail "wanted 2 sendText (sentence, Enter), got $n"
SEND="org.kde.konsole-1 /Sessions/3 org.kde.konsole.Session.sendText"
[ "$(sed -n 1p "$QLOG")" = "$SEND $FIXED" ] \
  && pass "the first sendText is the fixed sentence with no Enter" || fail "first call differs: $(cat -A "$QLOG")"
[ "$(sed -n 2p "$QLOG")" = "$SEND "$'\r' ] \
  && pass "the Enter is its own second sendText" || fail "second call differs: $(cat -A "$QLOG")"

BUS_N=abc run 6 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a non-numeric count sends nothing" || fail "non-numeric count sent"

printf 'from=con $(touch %s/pwned); rm -rf ~\n' "$tmp" > "$HANDOVER_DIR/inbox/legX.md"
printf '0' > "$HANDOVER_DIR/inbox/.cursor/legX"
BUS_N=0 run 8 0.5
if grep -qF "$FIXED" "$QLOG" && ! grep -q -e 'pwned' -e 'rm -rf' "$QLOG" && [ ! -e "$tmp/pwned" ]; then
  pass "inbox line wakes with the fixed text only, never its content"
else fail "inbox wake: $(cat "$QLOG")"; fi

wc -c < "$HANDOVER_DIR/inbox/legX.md" | tr -d ' \n' > "$HANDOVER_DIR/inbox/.cursor/legX"
BUS_N=0 run 4 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a consumed inbox line sends nothing" || fail "consumed inbox woke"

cat > "$tmp/qdbus-dead" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$tmp/qdbus-dead"
BUS_N=2 BUS_WAKER_QDBUS="$tmp/qdbus-dead" BUS_WAKER_BUS="$tmp/bus" bash "$WAKER" --name legX --service s --session /S --poll 0.2 --grace 0 --rewake 0 --max-polls 50 >/dev/null 2>&1
rc=$?
[ "$rc" -eq 1 ] && pass "a dead session ends the waker with rc=1" || fail "dead session: expected rc=1, got rc=$rc"

cat > "$tmp/qdbus-denied" <<'EOF'
#!/usr/bin/env bash
printf 'Error: org.freedesktop.DBus.Error.AccessDenied\nSecurity sensitive DBus API is disabled in the settings.\n'
exit 2
EOF
chmod +x "$tmp/qdbus-denied"
BUS_N=2 BUS_WAKER_QDBUS="$tmp/qdbus-denied" BUS_WAKER_BUS="$tmp/bus" bash "$WAKER" --name legX --service s --session /S --poll 0.2 --grace 0 --rewake 0 --max-polls 50 >/dev/null 2>"$tmp/denied-err"
rc=$?
denied_line='bus-idle-waker: sendText denied (konsole security-sensitive D-Bus API is disabled, or this window predates enabling it; enable it, then relaunch the window): legX'
if [ "$rc" -eq 3 ] && grep -qxF "$denied_line" "$tmp/denied-err" && ! grep -q 'session gone' "$tmp/denied-err"; then
  pass "an AccessDenied sendText ends with rc=3 and names the denial, not a gone session"
else fail "denied: expected rc=3, got rc=$rc: $(cat "$tmp/denied-err")"; fi

cat > "$tmp/qdbus-denied-1l" <<'EOF'
#!/usr/bin/env bash
printf 'org.freedesktop.DBus.Error.AccessDenied: Security sensitive DBus API is disabled in the settings.\n' >&2
exit 2
EOF
chmod +x "$tmp/qdbus-denied-1l"
BUS_N=2 BUS_WAKER_QDBUS="$tmp/qdbus-denied-1l" BUS_WAKER_BUS="$tmp/bus" bash "$WAKER" --name legX --service s --session /S --poll 0.2 --grace 0 --rewake 0 --max-polls 50 >/dev/null 2>"$tmp/denied-err"
rc=$?
if [ "$rc" -eq 3 ] && grep -qxF "$denied_line" "$tmp/denied-err"; then
  pass "a one-line AccessDenied error also ends with rc=3 and the denial line"
else fail "denied one-line: expected rc=3, got rc=$rc: $(cat "$tmp/denied-err")"; fi

bash "$WAKER" --name legX --service s --session >/dev/null 2>&1
rc=$?
[ "$rc" -eq 64 ] && pass "an option with no value is refused (rc=64)" || fail "valueless option: expected rc=64, got rc=$rc"

bash "$WAKER" --name legX --service s --session /S --poll abc >/dev/null 2>&1
rc=$?
[ "$rc" -eq 64 ] && pass "a non-numeric --poll is refused (rc=64)" || fail "bad --poll: expected rc=64, got rc=$rc"

bash "$WAKER" --name legX --service s --session /S --poll 0 >/dev/null 2>&1
rc=$?
[ "$rc" -eq 64 ] && pass "--poll 0 is refused (rc=64)" || fail "--poll 0: expected rc=64, got rc=$rc"

bash "$WAKER" --name legX --service s --session /S --max-polls 0.5 >/dev/null 2>&1
rc=$?
[ "$rc" -eq 64 ] && pass "a fractional --max-polls is refused (rc=64)" || fail "--max-polls 0.5: expected rc=64, got rc=$rc"

printf '08' > "$HANDOVER_DIR/inbox/.cursor/legX"
printf 'aaaaaaa\nbbb\n' > "$HANDOVER_DIR/inbox/legX.md"
BUS_N=0 run 8 0.5
grep -qF "$FIXED" "$QLOG" && pass "a zero-padded cursor still counts bytes in decimal" || fail "08 cursor: $(cat "$QLOG")"

sleep 0 & dead=$!; wait "$dead"
: > "$QLOG"
BUS_N=0 BUS_WAKER_QDBUS="$tmp/qdbus" BUS_WAKER_BUS="$tmp/bus" bash "$WAKER" --name legX --service s --session /S --pid "$dead" --poll 0.2 --max-polls 50 >/dev/null 2>"$tmp/pid-err"
rc=$?
if [ "$rc" -eq 0 ] && grep -qxF "bus-idle-waker: konsole pid $dead gone, stopping: legX" "$tmp/pid-err"; then
  pass "--pid: a gone konsole ends the waker with rc=0"
else fail "--pid gone: expected rc=0 and the stop line, got rc=$rc: $(cat "$tmp/pid-err")"; fi
bash "$WAKER" --name legX --service s --session /S --pid 0 >/dev/null 2>&1
rc=$?
[ "$rc" -eq 64 ] && pass "--pid 0 is refused (rc=64): kill -0 0 would probe the process group" || fail "--pid 0: expected rc=64, got rc=$rc"
BUS_N=2 run 3 0 --pid "$$"
[ "$RUN_RC" -eq 0 ] && grep -qF 'unread himmel messages: call mcp__himmel-bus__read now.' "$QLOG" && pass "--pid: a live konsole still gets the wake" || fail "--pid live: rc=$RUN_RC, qlog: $(cat "$QLOG")"

echo "== rewake cap (ACME-8863) =="
sends() { grep -cF "$FIXED" "$QLOG"; }
wc -c < "$HANDOVER_DIR/inbox/legX.md" | tr -d ' \n' > "$HANDOVER_DIR/inbox/.cursor/legX"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=2 run 14 0 --rewake 0
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 5 ] && pass "unread mail nobody reads: the default cap stops the wakes at 5" || fail "rc=$RUN_RC default cap: wanted 5 wakes, got $(sends)"
[ "$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)" = capped ] && pass "the cap leaves state capped for the chief tick" || fail "capped state: '$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)'"
rm -rf "$BUS_WAKER_STATE_DIR"
: > "$QLOG"; rm -f "$QLOG.pid" "$QLOG.screen"
BUS_N=2 BUS_WAKER_QDBUS="$tmp/qdbus" BUS_WAKER_BUS="$tmp/bus" bash "$WAKER" --name legX --service org.kde.konsole-1 --session /Sessions/3 \
  --poll 0.2 --grace 0 --rewake 0 --max-polls 10 --max-wakes 2 >/dev/null 2>"$tmp/cap-err"
[ "$(sends)" -eq 2 ] && pass "--max-wakes 2 stops at 2 wakes" || fail "--max-wakes 2: got $(sends) wakes"
[ "$(grep -c 'rewake cap' "$tmp/cap-err")" -eq 1 ] && pass "the cap is reported once, not once per poll" || fail "cap report lines: $(cat "$tmp/cap-err")"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=2 BUS_AFTER_CALLS=6 BUS_N_AFTER=3 run 14 0 --rewake 0 --max-wakes 2
[ "$(sends)" -eq 4 ] && pass "a new message after the cap wakes again (2 wakes, then 2 more for the new count)" || fail "new mail after cap: wanted 4 wakes, got $(sends)"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=2 BUS_AFTER_CALLS=6 BUS_N_AFTER=0 run 14 0 --rewake 0 --max-wakes 2
[ "$(sends)" -eq 2 ] && [ ! -e "$BUS_WAKER_STATE_DIR/legX" ] && pass "mail read after the cap clears the capped state" || fail "read after cap: $(sends) wakes, state '$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)'"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=1 BUS_TIP=5 BUS_AFTER_CALLS=6 BUS_N_AFTER=1 BUS_TIP_AFTER=6 run 14 0 --rewake 0 --max-wakes 2
[ "$(sends)" -eq 4 ] && pass "a second bus message after the cap (unread stays the flag 1, tip moves) wakes again" || fail "flag 1 to 1, tip 5 to 6: wanted 4 wakes, got $(sends)"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=1 BUS_TIP=5 run 14 0 --rewake 0 --max-wakes 2
[ "$(sends)" -eq 2 ] && [ "$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)" = capped ] && pass "the same bus mail (flag 1, tip unchanged) stays capped at 2 wakes" || fail "flag 1, tip 5: wanted 2 wakes and capped, got $(sends) / '$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)'"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=1 BUS_TIP=5 BUS_AFTER_CALLS=6 BUS_N_AFTER=1 BUS_TIP_AFTER=0 run 14 0 --rewake 0 --max-wakes 2
[ "$(sends)" -eq 2 ] && pass "a tip that reads 0 (broken or unreadable log) does not reset the cap" || fail "tip 5 to 0: wanted 2 wakes, got $(sends)"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=1 BUS_TIP=5 BUS_AFTER_CALLS=6 BUS_N_AFTER=1 BUS_TIP_AFTER=6 run 7 0 --rewake 0 --max-wakes 2
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 3 ] && [ ! -e "$BUS_WAKER_STATE_DIR/legX" ] && pass "a tip that moves after the cap wakes again and clears the capped state" || fail "rc=$RUN_RC tip reset state: wanted 3 wakes and no state, got $(sends) / '$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)'"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=1 BUS_TIP=5 BUS_TIP_AT_SEND=6 BUS_TIP_SEND_LINES=3 run 3 0 --rewake 0 --max-wakes 2
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 3 ] && pass "a bus message that lands while the capping wake is typed is not swallowed: it wakes again" || fail "rc=$RUN_RC message during the capping send: wanted 3 wakes, got $(sends)"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=1 BUS_TIP=5 BUS_TIP_FAIL=1 BUS_AFTER_CALLS=6 BUS_N_AFTER=1 BUS_TIP_AFTER=6 run 7 0 --rewake 0 --max-wakes 2
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 3 ] && pass "a failed bus tip at the cap does not freeze the set: the next good read is the baseline and a new message wakes again" || fail "rc=$RUN_RC failed tip at the cap: wanted 3 wakes, got $(sends)"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=1 BUS_TIP=5 BUS_FAIL_FROM=4 BUS_FAIL_TO=6 run 10 0 --rewake 0 --max-wakes 2
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 2 ] && [ "$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)" = capped ] && pass "a bus unread that fails while capped holds the set: no extra wakes, state still capped" || fail "rc=$RUN_RC failed unread while capped: wanted 2 wakes and capped, got $(sends) / '$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)'"
rm -rf "$BUS_WAKER_STATE_DIR"
printf '0' > "$HANDOVER_DIR/inbox/.cursor/legX" || fail "inbox cursor not writable"
BUS_N=1 BUS_TIP=5 BUS_FAIL_FROM=4 BUS_FAIL_TO=6 run 10 0 --rewake 0 --max-wakes 2
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 2 ] && [ "$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)" = capped ] && pass "a bus unread that fails beside unread inbox lines keeps the capped set too" || fail "rc=$RUN_RC failed unread beside an inbox: wanted 2 wakes and capped, got $(sends) / '$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)'"
wc -c < "$HANDOVER_DIR/inbox/legX.md" | tr -d ' \n' > "$HANDOVER_DIR/inbox/.cursor/legX"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=1 BUS_TIP=0 BUS_AFTER_CALLS=6 BUS_N_AFTER=1 BUS_TIP_AFTER=5 run 14 0 --rewake 0 --max-wakes 2
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 2 ] && pass "a tip that reads 0 at the cap is no baseline: the log coming back at its old tip wakes nothing" || fail "rc=$RUN_RC tip 0 then 5: wanted 2 wakes, got $(sends)"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=1 BUS_TIP=5 BUS_FAIL_FROM=1 BUS_FAIL_TO=100 run 6 0 --rewake 0
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 1 ] && pass "a bus unread that fails after a count of 1 types no wake on the stale count" || fail "rc=$RUN_RC failed unread after a count: wanted 1 wake, got $(sends)"
rm -rf "$BUS_WAKER_STATE_DIR"
printf '0' > "$HANDOVER_DIR/inbox/.cursor/legX" || fail "inbox cursor not writable"
BUS_N=1 BUS_TIP=5 BUS_FAIL_FROM=1 BUS_FAIL_TO=100 run 6 0 --rewake 0
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 5 ] && pass "unread inbox lines still wake while the bus count is stale" || fail "rc=$RUN_RC stale bus count beside an inbox: wanted 5 wakes, got $(sends)"
wc -c < "$HANDOVER_DIR/inbox/legX.md" | tr -d ' \n' > "$HANDOVER_DIR/inbox/.cursor/legX"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=3 BUS_AFTER_CALLS=6 BUS_N_AFTER=2 run 7 0 --rewake 0 --max-wakes 2
[ "$(sends)" -eq 3 ] && [ ! -e "$BUS_WAKER_STATE_DIR/legX" ] && pass "a count falling from 3 to 2 after the cap ends the set: a wake, and the capped state cleared" || fail "3 to 2: wanted 3 wakes and no state, got $(sends) / '$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)'"
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=2 BUS_AFTER_CALLS=6 BUS_N_AFTER=0 BUS_AFTER2_CALLS=8 BUS_N_AFTER2=2 run 14 0 --rewake 0 --max-wakes 2
[ "$(sends)" -eq 4 ] && pass "mail read after the cap (2 to 0) and then new mail (0 to 2) wakes again" || fail "2 to 0 to 2: wanted 4 wakes, got $(sends)"
bash "$WAKER" --name legX --service s --session /S --max-wakes 0 >/dev/null 2>&1
rc=$?
[ "$rc" -eq 64 ] && pass "--max-wakes 0 is refused (rc=64)" || fail "--max-wakes 0: expected rc=64, got rc=$rc"
bash "$WAKER" --name legX --service s --session /S --max-wakes 00 --max-polls 1 >/dev/null 2>&1
rc=$?
[ "$rc" -eq 64 ] && pass "--max-wakes 00 is refused too (rc=64), it would silence every wake" || fail "--max-wakes 00: expected rc=64, got rc=$rc"

echo "== dialog and target =="
QSCREEN="$FIX/screen-permission.txt" BUS_N=2 run 8 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a pending permission dialog gets no keystroke (Enter would pick 1. Yes)" || fail "typed into a permission dialog: $(cat "$QLOG")"
QSCREEN="$FIX/screen-trust.txt" BUS_N=2 run 8 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a digit-free menu (the trust dialog) gets no keystroke either" || fail "typed into the trust dialog: $(cat "$QLOG")"
QSCREEN="$FIX/screen-busy.txt" BUS_N=2 run 8 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a running turn (spinner above the input box) gets no keystroke" || fail "typed into a busy turn: $(cat "$QLOG")"
QSCREEN="$FIX/screen-busy-todos.txt" BUS_N=2 run 8 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a running turn with 10 todo lines under its spinner gets no keystroke" || fail "typed into a busy turn with todos: $(cat "$QLOG")"
QSCREEN="$FIX/screen-idle.txt" QSCREEN_LATER="$FIX/screen-permission.txt" BUS_N=2 run 8 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a screen that turns into a permission dialog between the two reads gets no keystroke" || fail "typed after the screen changed to a dialog: $(cat "$QLOG")"
sed 's/^❯.*/❯ half-typed reply/' "$FIX/screen-idle.txt" > "$tmp/draft-screen"
grep -qFx '❯ half-typed reply' "$tmp/draft-screen" || fail "draft fixture was not generated"
QSCREEN="$tmp/draft-screen" BUS_N=2 run 8 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "an input box holding a draft gets no keystroke (Enter would submit it)" || fail "typed onto a draft: $(cat "$QLOG")"
: > "$tmp/empty-screen"
QSCREEN="$tmp/empty-screen" BUS_N=2 run 8 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a blank screen (no input box seen) gets no keystroke" || fail "typed blind: $(cat "$QLOG")"
BUS_N=2 run 3 0
if grep -q sendText "$QLOG" && ! sed 's/.*sendText //' "$QLOG" | grep -q '[0-9]'; then
  pass "the idle prompt is woken, and the typed line carries no digit"
else fail "idle wake or digit-free text: $(cat "$QLOG")"; fi
QSCREEN="$FIX/screen-idle-longname.txt" BUS_N=2 run 3 0
grep -qF "$FIXED" "$QLOG" && pass "an idle prompt under a truncated session-name rule is woken" || fail "long-name idle prompt not woken: $(cat "$QLOG")"
sed 's/^❯.*/❯ half-typed reply/' "$FIX/screen-idle-longname.txt" > "$tmp/draft-longname"
grep -qFx '❯ half-typed reply' "$tmp/draft-longname" || fail "long-name draft fixture was not generated"
QSCREEN="$tmp/draft-longname" BUS_N=2 run 8 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a draft under a truncated session-name rule gets no keystroke" || fail "typed onto a long-name draft: $(cat "$QLOG")"
QSCREEN="$FIX/screen-nonrule-top.txt" BUS_N=2 run 8 0
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a non-rule line ending in the rule character above an empty prompt gets no keystroke" || fail "woke on a non-rule top line: $(cat "$QLOG")"

QPID=4343 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "a konsole session running another claude (-n <chief>) is refused, rc=4" || fail "foreign target: rc=$RUN_RC, qlog: $(cat "$QLOG")"
QPID=4444 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "a konsole session that is not a named claude (a shell) is refused, rc=4" || fail "shell target: rc=$RUN_RC, qlog: $(cat "$QLOG")"
QPID=4646 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "another program carrying -n <name> is refused, rc=4" || fail "non-claude -n target: rc=$RUN_RC, qlog: $(cat "$QLOG")"
QPID_LATER=4444 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "a session whose process changed after startup is refused before the wake, rc=4" || fail "replaced target: rc=$RUN_RC, qlog: $(cat "$QLOG")"
mkdir -p "$tmp/proc/4545" && cp "$FIX/cmdline-leg" "$tmp/proc/4545/cmdline"
: > "$QLOG"
LEGNAME="$(tr '\0' '\n' < "$FIX/cmdline-leg" | grep -x -A1 -e '-n' | tail -n 1)"
QPID=4545 BUS_N=2 BUS_WAKER_QDBUS="$tmp/qdbus" BUS_WAKER_BUS="$tmp/bus" bash "$WAKER" --name "$LEGNAME" \
  --service org.kde.konsole-1 --session /Sessions/3 --poll 0.2 --grace 0 --rewake 100 --max-polls 3 >/dev/null 2>&1
rc=$?
[ "$rc" -eq 0 ] && grep -qF "$FIXED" "$QLOG" && pass "a real worker argv naming the session (-n <name>) is accepted" || fail "real worker argv: rc=$rc, qlog: $(cat "$QLOG")"
QPID=4545 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "the same real argv aimed at another --name is refused, rc=4" || fail "real argv, wrong name: rc=$RUN_RC"

fakeproc() {
  local p="$1" kids="$2"; shift 2
  mkdir -p "$tmp/proc/$p/task/$p"
  printf '%s' "$kids" > "$tmp/proc/$p/task/$p/children"
  : > "$tmp/proc/$p/cmdline"
  for a in "$@"; do printf '%s\0' "$a" >> "$tmp/proc/$p/cmdline"; done
}
fgstat() {
  printf '%s (claude) S 1 %s %s 34832 %s 4194304\n' "$1" "$2" "$2" "$3" > "$tmp/proc/$1/stat"
}
sent_once() {
  [ "$(grep -cF "$FIXED" "$QLOG")" -eq 1 ]
}
fakeproc 5000 5001 script -q -a -f /x.log -c /x/worker-claude-launcher.sh -n legX
fakeproc 5001 '' claude --model gpt-6.1-sol -n legX hello
fgstat 5001 5001 5001
QPID=5000 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 0 ] && sent_once && pass "a script wrapper whose child is the named claude is accepted" || fail "claudex wrapper: rc=$RUN_RC, qlog: $(cat "$QLOG")"
fakeproc 5010 5011 script -q -c /x/worker-claude-launcher.sh
fakeproc 5011 '' claude -n other
fgstat 5011 5011 5011
QPID=5010 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "a descendant claude with a different -n is refused, rc=4" || fail "wrapped foreign claude: rc=$RUN_RC, qlog: $(cat "$QLOG")"
fakeproc 5020 '5021 5022' script -q -c /x/worker-claude-launcher.sh
fakeproc 5021 '' claude -n legX
fakeproc 5022 '' claude -n legX
fgstat 5021 5021 5021
fgstat 5022 5022 5022
QPID=5020 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "two descendant claudes named alike are ambiguous, refused rc=4" || fail "ambiguous descendants: rc=$RUN_RC, qlog: $(cat "$QLOG")"
fakeproc 5030 5031 script -q
fakeproc 5031 5032 sh -c wrap
fakeproc 5032 5033 env wrap
fakeproc 5033 5034 env wrap
fakeproc 5034 '' claude -n legX
fgstat 5031 5031 5031
fgstat 5032 5032 5032
fgstat 5033 5033 5033
fgstat 5034 5034 5034
QPID=5030 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "a claude 4 levels below the session is out of reach, refused rc=4" || fail "depth bound: rc=$RUN_RC, qlog: $(cat "$QLOG")"
fakeproc 5040 5041 script -q
fakeproc 5041 5042 sh -c wrap
fakeproc 5042 5043 env wrap
fakeproc 5043 '' claude -n legX
fgstat 5041 5041 5041
fgstat 5042 5042 5042
fgstat 5043 5043 5043
QPID=5040 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 0 ] && sent_once && pass "a claude 3 levels below the session is accepted" || fail "depth 3: rc=$RUN_RC, qlog: $(cat "$QLOG")"
fakeproc 5050 5051 bash
fakeproc 5051 '' claude -n legX
fgstat 5051 5051 5999
QPID=5050 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "a background named claude (another foreground group owns the terminal) is refused, rc=4" || fail "background claude: rc=$RUN_RC, qlog: $(cat "$QLOG")"
fakeproc 5060 5061 bash
fakeproc 5061 '' claude -n legX
: > "$tmp/proc/5061/stat"
QPID=5060 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "a descendant claude whose stat cannot be read is refused, rc=4" || fail "unreadable stat: rc=$RUN_RC, qlog: $(cat "$QLOG")"
fakeproc 5070 '5071 5072' bash
fakeproc 5071 '' claude -n legX
fakeproc 5072 '' claude -n legX
fgstat 5071 5071 5072
fgstat 5072 5072 5072
QPID=5070 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 0 ] && sent_once && pass "of two named claudes only the foreground group counts, so the target is unambiguous" || fail "one foreground of two: rc=$RUN_RC, qlog: $(cat "$QLOG")"
fakeproc 5080 5081 bash
fakeproc 5081 5082 script -q -c /x/worker-claude-launcher.sh
fakeproc 5082 '' claude -n legX
fgstat 5081 5081 5999
fgstat 5082 5082 5082
QPID=5080 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "a foreground claude under a backgrounded script wrapper is refused, rc=4" || fail "background wrapper: rc=$RUN_RC, qlog: $(cat "$QLOG")"
fakeproc 5090 5091 bash
fakeproc 5091 5092 script -q -c /x/worker-claude-launcher.sh
fakeproc 5092 '' claude -n legX
fgstat 5091 5091 5091
fgstat 5092 5092 5092
QPID=5090 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 0 ] && sent_once && pass "a foreground claude under a foreground script wrapper below a shell is accepted" || fail "foreground wrapper: rc=$RUN_RC, qlog: $(cat "$QLOG")"
fakeproc 5100 5101 bash
fakeproc 5101 '' claude -n other $'notes\n-n\nlegX'
fgstat 5101 5101 5101
QPID=5100 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ ! -s "$QLOG" ] && pass "an argument containing newlines cannot spell -n <name>, refused rc=4" || fail "newline argument: rc=$RUN_RC, qlog: $(cat "$QLOG")"

echo "== waker state file =="
rm -rf "$BUS_WAKER_STATE_DIR"
BUS_N=2 BUS_WAKER_QDBUS="$tmp/qdbus-denied" BUS_WAKER_BUS="$tmp/bus" bash "$WAKER" --name legX --service s --session /S --poll 0.2 --grace 0 --rewake 0 --max-polls 50 >/dev/null 2>&1
[ "$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)" = rc3 ] && pass "an AccessDenied end (rc=3) leaves state rc3" || fail "rc3 state: '$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)'"
QPID=4343 BUS_N=2 run 3 0
[ "$RUN_RC" -eq 4 ] && [ "$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)" = rc4 ] && pass "a refused target (rc=4) leaves state rc4" || fail "rc4 state: rc=$RUN_RC '$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)'"
BUS_N=0 run 2 0
[ "$RUN_RC" -eq 0 ] && [ ! -e "$BUS_WAKER_STATE_DIR/legX" ] && pass "a healthy start clears a stale rc4 state" || fail "stale state kept: rc=$RUN_RC '$(cat "$BUS_WAKER_STATE_DIR/legX" 2>/dev/null)'"

echo "== node starts only when the bus files changed =="
cat > "$tmp/bus-count" <<'EOF'
#!/usr/bin/env bash
[ "$1" = unread ] || exit 0
printf 'x\n' >> "$BUSC"
cat "$BUSV"
EOF
chmod +x "$tmp/bus-count"
export BUSC="$tmp/busc" BUSV="$tmp/busv"
BROOT="$tmp/busroot"
mkdir -p "$BROOT/log" "$BROOT/cur"
brun() {
  : > "$QLOG"; rm -f "$QLOG.pid" "$QLOG.screen" "$BUSC"; : > "$BUSC"
  BUS_WAKER_QDBUS="$tmp/qdbus" BUS_WAKER_BUS="$tmp/bus-count" BUS_WAKER_BUS_ROOT="$3" \
    bash "$WAKER" --name legX --service org.kde.konsole-1 --session /Sessions/3 \
    --poll 0.1 --grace "$2" --rewake 100 --max-polls "$1" >/dev/null 2>&1 &
  BPID=$!
  [ "${4:-}" = bg ] || { wait "$BPID"; RUN_RC=$?; }
}
ncalls() { wc -l < "$BUSC" | tr -d ' '; }
: > "$HANDOVER_DIR/inbox/legX.md"; printf '0' > "$HANDOVER_DIR/inbox/.cursor/legX"
: > "$BROOT/log/legX.jsonl"; : > "$BROOT/cur/legX"

printf '0\n' > "$BUSV"
brun 30 0 "$BROOT"
c="$(ncalls)"
[ "$RUN_RC" -eq 0 ] && [ "$c" -eq 1 ] && pass "30 idle polls with no bus change start node exactly once (got $c)" || fail "idle polls started node $c times, rc=$RUN_RC"

printf '0\n' > "$BUSV"
brun 30 0 "$BROOT" bg
sleep 1
printf '1\n' > "$BUSV"; printf '{"n":1}\n' >> "$BROOT/log/legX.jsonl"
wait "$BPID"
grep -qF "$FIXED" "$QLOG" && pass "a bus append (count 0 to 1) wakes the worker" || fail "append did not wake: $(cat "$QLOG")"

: > "$BROOT/log/legX.jsonl"; : > "$BROOT/cur/legX"
printf '1\n' > "$BUSV"
brun 25 1 "$BROOT" bg
sleep 0.5
printf '0\n' > "$BUSV"; printf '1' > "$BROOT/cur/legX"
wait "$BPID"
c="$(ncalls)"
[ ! -s "$QLOG" ] && [ "$c" -ge 2 ] && pass "a cursor change (read, count to 0) ends the streak before the grace wake" || fail "cursor change: qlog '$(cat "$QLOG")', node calls $c"

: > "$BROOT/log/legX.jsonl"; : > "$BROOT/cur/legX"; rm -rf "$BROOT/seen"
printf '1\n' > "$BUSV"
brun 25 100 "$BROOT" bg
w=0; while [ "$(ncalls)" -lt 1 ] && [ "$w" -lt 100 ]; do sleep 0.1; w=$((w + 1)); done
mkdir -p "$BROOT/seen"; printf '[1]' > "$BROOT/seen/legX"
wait "$BPID"
c="$(ncalls)"
[ "$c" -ge 2 ] && pass "a mark written after a cached answer of 1 makes the next poll call the CLI again (got $c)" || fail "seen stamp: node calls $c, wanted 2 or more"
rm -rf "$BROOT/seen"

printf '0\n' > "$BUSV"
brun 10 0 "$tmp/no-such-bus-root"
c="$(ncalls)"
[ "$RUN_RC" -eq 0 ] && [ "$c" -eq 10 ] && pass "an unreadable bus root calls node every poll (got $c of 10)" || fail "unreadable stamp: node calls $c of 10, rc=$RUN_RC"

echo "== a capped waker reads the bus tip only when the bus files changed =="
cat > "$tmp/bus-tip" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  unread) echo 1 ;;
  tip) v="$(cat "$TIPV")"; printf 'x\n' >> "$TIPC"; printf '%s\n' "$v" ;;
esac
EOF
chmod +x "$tmp/bus-tip"
export TIPC="$tmp/tipc" TIPV="$tmp/tipv"
tips() { wc -l < "$TIPC" | tr -d ' '; }
grun() {
  rm -rf "$BUS_WAKER_STATE_DIR"; : > "$QLOG"; : > "$TIPC"; rm -f "$QLOG.pid" "$QLOG.screen"
  BUS_WAKER_QDBUS="$tmp/qdbus" BUS_WAKER_BUS="$tmp/bus-tip" BUS_WAKER_BUS_ROOT="$3" \
    bash "$WAKER" --name legX --service org.kde.konsole-1 --session /Sessions/3 \
    --poll 0.05 --grace 0 --rewake 0 --max-wakes 1 --max-polls "$1" >/dev/null 2>&1 &
  GPID=$!
  [ "${2:-}" = bg ] || { wait "$GPID"; RUN_RC=$?; }
}
: > "$BROOT/log/legX.jsonl"; : > "$BROOT/cur/legX"
printf '5\n' > "$TIPV"
grun 20 fg "$BROOT"
t="$(tips)"
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 1 ] && [ "$t" -eq 2 ] && pass "capped, bus files unchanged for 19 polls: the tip is read twice (before the cap wake, once on the first capped poll)" || fail "unchanged stamp: rc=$RUN_RC wakes $(sends), tip calls $t, wanted 1 wake and 2 calls"

printf '5\n' > "$TIPV"
grun 80 bg "$BROOT"
w=0; while [ "$(tips)" -lt 2 ] && [ "$w" -lt 100 ]; do sleep 0.1; w=$((w + 1)); done
printf '6\n' > "$TIPV"; printf '{"n":6}\n' >> "$BROOT/log/legX.jsonl"
wait "$GPID"; RUN_RC=$?
t="$(tips)"
[ "$RUN_RC" -eq 0 ] && [ "$(sends)" -eq 2 ] && [ "$t" -eq 5 ] && pass "capped, then a bus append: the moved stamp reads the tip, the new set wakes once and caps again, 5 tip calls in all" || fail "moved stamp: rc=$RUN_RC wakes $(sends), tip calls $t, wanted 2 wakes and 5 calls"

printf '5\n' > "$TIPV"
grun 12 fg "$tmp/no-such-bus-root"
t="$(tips)"
[ "$RUN_RC" -eq 0 ] && [ "$t" -eq 12 ] && pass "capped with an unreadable stamp (no bus root): the tip is read on every poll (got $t of 12)" || fail "unreadable stamp: rc=$RUN_RC tip calls $t, wanted 12"

echo "== idle pass starts two programs =="
CNT="$tmp/cnt"
mkdir -p "$CNT/only" "$CNT/proc/4242" "$CNT/broot/log" "$CNT/broot/cur"
for prog in stat sleep date cat wc tr tail awk git node dirname rm mkdir uname; do
  real="$(command -v "$prog" 2>/dev/null)" || continue
  [ "$prog" != rm ] || { real=/bin/rm; [ -x "$real" ] || real=/usr/bin/rm; }
  [ -x "$real" ] || continue
  printf '#!%s\nprintf "%%s\\n" %s >> "%s"\nexec %s "$@"\n' "$BASH" "$prog" "$CNT/starts" "$real" > "$CNT/only/$prog"
  chmod +x "$CNT/only/$prog"
done
printf '#!%s\nprintf "%%s\\n" qdbus >> "%s"\ncase "$3" in *processId) echo 4242 ;; esac\n' "$BASH" "$CNT/starts" > "$CNT/qdbus"
printf '#!%s\nprintf "%%s\\n" bus >> "%s"\necho 0\n' "$BASH" "$CNT/starts" > "$CNT/bus"
chmod +x "$CNT/qdbus" "$CNT/bus"
printf 'claude\0-n\0legX\0' > "$CNT/proc/4242/cmdline"
: > "$CNT/broot/log/legX.jsonl"; : > "$CNT/broot/cur/legX"
count_run() {
  : > "$CNT/starts"; rm -rf "$CNT/h"; mkdir -p "$CNT/h/inbox/.cursor"
  [ "$1" = with ] && { : > "$CNT/h/inbox/legX.md"; printf 0 > "$CNT/h/inbox/.cursor/legX"; }
  [ "$1" = link ] && { : > "$CNT/real-inbox-target.md"; ln -s "$CNT/real-inbox-target.md" "$CNT/h/inbox/legX.md"; printf 0 > "$CNT/h/inbox/.cursor/legX"; }
  PATH="$CNT/only" HANDOVER_DIR="$CNT/h" BUS_WAKER_BUS_ROOT="$CNT/broot" BUS_WAKER_PROC="$CNT/proc" \
    BUS_WAKER_QDBUS="$CNT/qdbus" BUS_WAKER_BUS="$CNT/bus" \
    "$BASH" "$WAKER" --name legX --service s --session /S --poll 0.01 --grace 20 --rewake 100 --max-polls "$2" >/dev/null 2>"$CNT/err"
  CNT_RC=$?
  CNT_N="$(wc -l < "$CNT/starts" | tr -d ' ')"
}
for mode in with without link; do
  count_run "$mode" 5; n5="$CNT_N"; rc5="$CNT_RC"; grep -q 'not found' "$CNT/err" && nf5=1 || nf5=0
  count_run "$mode" 10; n10="$CNT_N"; rc10="$CNT_RC"; grep -q 'not found' "$CNT/err" && nf10=1 || nf10=0
  diff=$((n10 - n5))
  [ "$rc5" -eq 0 ] && [ "$rc10" -eq 0 ] && [ "$nf5" -eq 0 ] && [ "$nf10" -eq 0 ] && [ "$diff" -le 10 ] \
    && pass "five more idle passes ($mode an inbox file) start at most 10 more programs (got $diff: $n5 then $n10)" \
    || fail "idle passes ($mode an inbox file): 5 polls $n5 programs, 10 polls $n10, diff $diff (wanted <= 10), rc $rc5/$rc10, not-found $nf5/$nf10: $(sort "$CNT/starts" | uniq -c | tr '\n' ' ')"
done
count_run without 10
nodes="$(grep -c '^node$' "$CNT/starts")"
[ "$CNT_RC" -eq 0 ] && [ "$nodes" -eq 0 ] && pass "no inbox file: ten idle passes start node 0 times" || fail "no inbox file: node started $nodes times in 10 idle passes, rc $CNT_RC"

t0="${EPOCHREALTIME//[.,]/}"
BUS_N=0 BUS_WAKER_QDBUS="$tmp/qdbus" BUS_WAKER_BUS="$tmp/bus" bash "$WAKER" --name legX --service s --session /S --grace 20 --rewake 100 --max-polls 2 >/dev/null 2>&1
t1="${EPOCHREALTIME//[.,]/}"
ms=$(((t1 - t0) / 1000))
[ "$ms" -ge 5000 ] && [ "$ms" -lt 12000 ] && pass "with no --poll, two passes take at least 5 s (took $ms ms)" || fail "default poll: two passes took $ms ms, wanted 5000 to 12000"

mkdir -p "$tmp/tsbin"
printf '#!%s\nprintf "%%s\\n" "${EPOCHREALTIME//[.,]/}" >> "$STATLOG"\nexec %s "$@"\n' "$BASH" "$(command -v stat)" > "$tmp/tsbin/stat"
cat > "$tmp/qdbus-ts" <<'EOF'
#!/usr/bin/env bash
case "$3" in
  org.kde.konsole.Session.processId) printf '%s\n' "$QPID" ;;
  org.kde.konsole.Session.getAllDisplayedText) cat "$QSCREEN" ;;
  *) printf '%s\n' "${EPOCHREALTIME//[.,]/}" >> "$QLOG.t"; printf '%s\n' "$*" >> "$QLOG" ;;
esac
EOF
chmod +x "$tmp/tsbin/stat" "$tmp/qdbus-ts"
deadline_case() {
  local label="$1" pre="$2" kind="$3" at="$4" dl="$tmp/dl-$1" arrive seen wake grace_ms=2000 poll_ms=500 slack_ms=1000 sent
  rm -rf "$dl"; mkdir -p "$dl/h/inbox/.cursor" "$dl/broot/log" "$dl/broot/cur"
  : > "$dl/broot/log/legX.jsonl"; : > "$dl/broot/cur/legX"; printf '0\n' > "$BUSV"
  [ "$pre" = yes ] && { : > "$dl/h/inbox/legX.md"; printf 0 > "$dl/h/inbox/.cursor/legX"; }
  : > "$dl/statlog"; : > "$dl/qlog"
  PATH="$tmp/tsbin:$PATH" STATLOG="$dl/statlog" QLOG="$dl/qlog" HANDOVER_DIR="$dl/h" BUS_WAKER_BUS_ROOT="$dl/broot" \
    BUS_WAKER_QDBUS="$tmp/qdbus-ts" BUS_WAKER_BUS="$tmp/bus-count" \
    bash "$WAKER" --name legX --service org.kde.konsole-1 --session /Sessions/3 --poll 0.5 --grace 2 --rewake 100 --max-polls 10 >/dev/null 2>&1 &
  local wpid=$!
  sleep "$at"
  arrive="${EPOCHREALTIME//[.,]/}"
  if [ "$kind" = bus ]; then printf '1\n' > "$BUSV"; printf '{"n":1}\n' >> "$dl/broot/log/legX.jsonl"
  else printf 'one line\n' > "$dl/h/inbox/legX.md"; printf 0 > "$dl/h/inbox/.cursor/legX"; fi
  wait "$wpid"
  seen="$(awk -v a="$arrive" '$1 >= a { print $1; exit }' "$dl/statlog")"
  wake="$(sed -n 1p "$dl/qlog.t" 2>/dev/null)"
  sent="$(grep -cF "$FIXED" "$dl/qlog")"
  if [ -n "$seen" ] && [ -n "$wake" ] && [ "$sent" -eq 1 ] \
    && [ $(((seen - arrive) / 1000)) -le $((poll_ms + slack_ms)) ] \
    && [ $(((wake - seen) / 1000)) -ge "$grace_ms" ] \
    && [ $(((wake - seen) / 1000)) -le $((grace_ms + poll_ms + slack_ms)) ]; then
    pass "$label: seen $(((seen - arrive) / 1000)) ms after arrival, woken $(((wake - seen) / 1000)) ms after that (grace 2000, poll 500), once"
  else
    fail "$label: arrive=$arrive seen=${seen:-none} wake=${wake:-none} sends=$sent"
  fi
}
deadline_case "a bus message with no inbox file is woken after the grace" no bus 0.75
deadline_case "an inbox made after pass 3 is counted on the next pass and woken after the grace" no inbox 1.25
deadline_case "one message, an empty inbox file present, wakes no earlier than the grace and no later than one poll after it" yes bus 1.25

printf 'abc\n' > "$HANDOVER_DIR/inbox/legX.md"; printf '100' > "$HANDOVER_DIR/inbox/.cursor/legX"
BUS_N=0 run 8 0.5
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "an inbox smaller than its cursor counts nothing unread: no wake" || fail "shrunken inbox woke: rc=$RUN_RC $(cat "$QLOG")"

SYM="$tmp/sym"
mkdir -p "$SYM/h/inbox/.cursor" "$SYM/target-dir-with-a-long-name-so-the-link-is-short-of-the-cursor"
SYMTARGET="$SYM/target-dir-with-a-long-name-so-the-link-is-short-of-the-cursor/real-inbox-file.md"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do printf 'a consumed inbox line of some length\n'; done > "$SYMTARGET"
ln -s "$SYMTARGET" "$SYM/h/inbox/legX.md"
wc -c < "$SYMTARGET" | tr -d ' \n' > "$SYM/h/inbox/.cursor/legX"
HANDOVER_DIR="$SYM/h" BUS_N=0 run 8 0.5
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a symlinked inbox whose lines are all consumed wakes nothing" || fail "consumed symlinked inbox woke: $(cat "$QLOG")"
printf 'a new line\n' >> "$SYMTARGET"
HANDOVER_DIR="$SYM/h" BUS_N=0 run 8 0.5
grep -qF "$FIXED" "$QLOG" && pass "a symlinked inbox is sized through the link: a new line past the cursor wakes" || fail "symlinked inbox new line did not wake (cursor $(cat "$SYM/h/inbox/.cursor/legX")): rc=$RUN_RC $(cat "$QLOG")"

echo "== succession doc =="
if grep -q 'run `bus adopt <new chief>` as the worker' "$REPO/docs/handover/worker-sections/succession.md" && grep -q 'no edge to' "$REPO/docs/handover/worker-sections/succession.md"; then pass "succession.md tells the worker to run bus adopt and why"; else fail "succession.md lacks the bus adopt instruction"; fi

echo "== headed checkpoint compaction =="
compact_dir="$tmp/compact"
compact_repo="$tmp/$(printf '%0108d' 0)/compact-repo"
compact_doc="$HANDOVER_DIR/ACME-9-N77-worker.md"
compact_cfg="$tmp/compact-cfg"
compact_sid=8c330cbc-0476-4f41-9913-b90caae905aa
compact_tr="$compact_cfg/projects/project/$compact_sid.jsonl"
printf 'claude\0-n\0legX\0--session-id\0%s\0' "$compact_sid" > "$tmp/proc/4242/cmdline"
printf '4242 (claude) S 1 4242 4242 1 4242\n' > "$tmp/proc/4242/stat"
mkdir -m 700 "$compact_dir"
mkdir -p "$(dirname "$compact_tr")" "$(dirname "$compact_repo")"
printf '%s\n' '{"type":"user","version":"2.1.332"}' > "$compact_tr"
git init -q -b worker "$compact_repo"
compact_git() { git -C "$compact_repo" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.email=t@t -c user.name=t "$@"; }
compact_git commit -q --allow-empty -m base
compact_git update-ref refs/remotes/origin/main HEAD
compact_head="$(compact_git rev-parse HEAD)"
request() {
    jq -cn --arg d "$compact_doc" --arg h "$compact_head" --arg s "$compact_sid" \
        --argjson at "${1:-$(date +%s)}" --arg branch "${2:-worker}" \
        '{doc:$d,head:$h,session:$s,written_at:$at,branch:$branch,boundary:-1}' > "$compact_dir/request.json"
    printf '## Results\n\n## Chief Rulings\n- 10:11 LIVE — CHECKPOINT %s clean\n\n## Token and console\nTOKEN_SHOULD_STAY_IN_DOC\n' "$compact_head" > "$compact_doc"
}
compact_run() {
    CLAUDE_CONFIG_DIR="$compact_cfg" BUS_N="${BUS_N:-0}" run 1 0 --compact-dir "$compact_dir" \
        --compact-doc "$compact_doc" --compact-worktree "$compact_repo"
}
compact_sent() {
    [ "$RUN_RC" -eq 0 ] && [ "$(wc -l < "$QLOG")" -eq 2 ] &&
        [ "$(tail -n 1 "$QLOG")" = "$SEND "$'\r' ] &&
        grep -qF "$SEND /compact " "$QLOG" && grep -qF "$compact_head" "$QLOG" &&
        ! grep -q 'TOKEN_SHOULD_STAY_IN_DOC' "$QLOG"
}
for reason in off expired moved-head wrong-branch foreign-session dirty hidden-untracked draft dialog menu boundary malformed unknown subagent grammar cap; do
    request
    original_doc="$compact_doc"
    case "$reason" in
        off) touch "$HANDOVER_DIR/.context-defaults-off" ;;
        expired) request "$(( $(date +%s) - 3601 ))" ;;
        moved-head)
            compact_git commit -q --allow-empty -m moved
            compact_git update-ref refs/remotes/origin/main HEAD ;;
        wrong-branch) request "$(date +%s)" other ;;
        foreign-session) printf 'claude\0-n\0legX\0--session-id\0%s\0' 9c330cbc-0476-4f41-9913-b90caae905aa > "$tmp/proc/4242/cmdline" ;;
        dirty|hidden-untracked)
            if [ "$reason" = hidden-untracked ]; then compact_git config --local status.showUntrackedFiles no; fi
            compact_git update-ref refs/remotes/origin/worker HEAD
            compact_git config --local branch.worker.remote origin
            compact_git config --local branch.worker.merge refs/heads/worker
            compact_git config --local remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
            sed 's/ clean$/ pushed/' "$compact_doc" > "$tmp/pushed-doc"
            cp "$tmp/pushed-doc" "$compact_doc"
            touch "$compact_repo/untracked" ;;
        boundary) printf '%s\n' '{"type":"system","subtype":"compact_boundary","isSidechain":false}' >> "$compact_tr" ;;
        malformed) printf 'invalid\n' > "$compact_dir/request.json" ;;
        unknown) printf '%s\n' '{"type":"user","version":"2.1.999"}' > "$compact_tr" ;;
        subagent)
            mkdir -p "${compact_tr%.jsonl}/subagents"
            printf '%s\n' '{"toolUseId":"toolu_1","requestShape":"background","agentType":"general-purpose"}' > "${compact_tr%.jsonl}/subagents/agent-1.meta.json" ;;
        grammar)
            compact_doc="$HANDOVER_DIR/"'ACME-9-N77-unsafe$.md'
            request ;;
        cap)
            compact_doc="$HANDOVER_DIR/ACME-9-N77-$(printf '%0170d' 0).md"
            long_branch="long-$(printf '%0134d' 0)"
            compact_git branch -m "$long_branch"
            request "$(date +%s)" "$long_branch" ;;
    esac
    case "$reason" in
        draft) QSCREEN="$tmp/draft-screen" compact_run ;;
        dialog) QSCREEN="$FIX/screen-permission.txt" compact_run ;;
        menu) QSCREEN="$FIX/screen-trust.txt" compact_run ;;
        *) compact_run ;;
    esac
    [ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "$reason blocks checkpoint typing" || fail "$reason checkpoint send"
    case "$reason" in
        expired|moved-head|wrong-branch|boundary|malformed)
            [ ! -e "$compact_dir/request.json" ] && pass "$reason request is dropped" || fail "$reason request stayed" ;;
    esac
    case "$reason" in
        moved-head) compact_head="$(compact_git rev-parse HEAD)" ;;
        cap) compact_git branch -m worker ;;
        foreign-session) printf 'claude\0-n\0legX\0--session-id\0%s\0' "$compact_sid" > "$tmp/proc/4242/cmdline" ;;
        subagent) rm -f "${compact_tr%.jsonl}/subagents/agent-1.meta.json" ;;
    esac
    compact_doc="$original_doc"
    rm -f "$HANDOVER_DIR/.context-defaults-off" "$compact_repo/untracked"
    printf '%s\n' '{"type":"user","version":"2.1.332"}' > "$compact_tr"
    request
    case "$reason" in dirty|hidden-untracked) cp "$tmp/pushed-doc" "$compact_doc" ;; esac
    compact_run
    compact_sent && pass "$reason control sends exactly one instructed compact" || fail "$reason control did not send"
    if [ "$reason" = hidden-untracked ]; then compact_git config --local --unset status.showUntrackedFiles; fi
    compact_git commit -q --allow-empty -m "$reason"
    compact_git update-ref refs/remotes/origin/main HEAD
    compact_head="$(compact_git rev-parse HEAD)"
done
request
compact_run
compact_sent && pass "second sha in the same launch can send" || fail "second sha did not send"
request
compact_run
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "a restarted waker never retypes a claimed sha" || fail "restarted waker replayed"

new_compact_head() {
    compact_git commit -q --allow-empty -m "$1"
    compact_git update-ref refs/remotes/origin/main HEAD
    compact_head="$(compact_git rev-parse HEAD)"
    printf '%s\n' '{"type":"user","version":"2.1.332"}' > "$compact_tr"
    request
}
for failure in wide-runtime lock; do
    new_compact_head "$failure"
    case "$failure" in
        wide-runtime)
            chmod 755 "$compact_dir"
            diagnostic='checkpoint runtime directory refused'
            ;;
        lock)
            rm -f -- "$compact_dir/lock"
            mkdir "$compact_dir/lock"
            diagnostic='checkpoint lock failed'
            ;;
    esac
    BUS_N=1 compact_run
    [ "$RUN_RC" -eq 0 ] && [ "$(wc -l < "$QLOG")" -eq 2 ] && grep -qFx "$SEND $FIXED" "$QLOG" &&
        ! grep -qF "$SEND /compact " "$QLOG" &&
        pass "$failure: ordinary mail wakes while compaction stays off" || fail "$failure: ordinary mail wake was lost"
    grep -qF "$diagnostic" "$QLOG.err" &&
        pass "$failure: the checkpoint refusal is logged" || fail "$failure: missing checkpoint diagnostic"
    case "$failure" in
        wide-runtime) chmod 700 "$compact_dir" ;;
        lock) rmdir "$compact_dir/lock" ;;
    esac
    compact_run
    compact_sent && pass "$failure control sends after correcting only the bad state" || fail "$failure control did not send"
done

new_compact_head spaced-doc
original_doc="$compact_doc"
compact_doc="$HANDOVER_DIR/ACME-9-N77-with space.md"
request
compact_run
compact_sent && grep -qF "$compact_doc" "$QLOG" &&
    pass "spaced handover doc reaches the terminal" || fail "spaced handover doc did not reach the terminal"
compact_doc="$original_doc"

new_compact_head near-expiry
request "$(( $(date +%s) - 3540 ))"
compact_run
compact_sent && pass "fresh request near expiry can send" || fail "near-expiry request did not send"
request "$(( $(date +%s) - 3601 ))"
printf '%s\n' '{"type":"system","subtype":"compact_boundary","isSidechain":false}' >> "$compact_tr"
compact_run
[ "$RUN_RC" -eq 0 ] && [ "$(wc -l < "$QLOG")" -eq 2 ] && grep -qFx "$SEND $FIXED" "$QLOG" &&
    pass "sent request wakes after the original request expires" || fail "sent request lost its post-boundary wake at original expiry"

new_compact_head expired-sent
compact_run
compact_sent && pass "sent expiry control can dispatch" || fail "sent expiry control did not dispatch"
printf '%s\n' "$(( $(date +%s) - 3601 ))" > "$compact_dir/claim.$compact_head/sent"
printf '%s\n' '{"type":"system","subtype":"compact_boundary","isSidechain":false}' >> "$compact_tr"
compact_run
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && [ ! -e "$compact_dir/request.json" ] &&
    pass "stale sent claim is no longer tracked" || fail "stale sent claim still triggers a wake"

new_compact_head ambiguous
QFAIL_COMPACT=1 compact_run
[ "$RUN_RC" -eq 1 ] && [ "$(wc -l < "$QLOG")" -eq 1 ] && pass "failed send attempts only the line" || fail "failed send shape"
compact_run
[ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] && pass "failed send is not retried" || fail "failed send retried"

for task in absent bash monitor; do
    new_compact_head "$task"
    case "$task" in
        bash) printf '%s\n' '{"type":"user","toolUseResult":{"backgroundTaskId":"job1"}}' >> "$compact_tr" ;;
        monitor) printf '%s\n' '{"type":"user","toolUseResult":{"taskId":"monitor1"}}' >> "$compact_tr" ;;
    esac
    compact_run
    compact_sent && pass "$task background control permits compact" || fail "$task background control did not compact"
    printf '%s\n' '{"type":"system","subtype":"compact_boundary","isSidechain":false}' >> "$compact_tr"
    compact_run
    if [ "$task" = absent ]; then
        [ "$(wc -l < "$QLOG")" -eq 2 ] && grep -qFx "$SEND $FIXED" "$QLOG" &&
            pass "after the boundary, absent task gets one fixed wake" || fail "missing post-boundary wake"
    else
        [ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] &&
            pass "after the boundary, live $task supplies its own wake" || fail "extra wake with live $task"
    fi
    compact_run
    [ "$RUN_RC" -eq 0 ] && [ ! -s "$QLOG" ] &&
        pass "$task wake decision survives a restart" || fail "$task wake decision replayed"
done

grep -vE '^[[:space:]]*(#|$)' "$REPO/scripts/ci/ci-trust-paths.txt" > "$tmp/trust-patterns"
grep -Eq -f "$tmp/trust-patterns" <<< 'scripts/handover/bus-idle-waker.sh' &&
    pass "the matcher covers the checkpoint typing sink" || fail "the checkpoint typing sink is outside the trust matcher"

: > "$tmp/t3-qlog"
QLOG="$tmp/t3-qlog" BUS_N=2 BUS_WAKER_QDBUS="$tmp/qdbus" BUS_WAKER_BUS="$tmp/bus" bash "$WAKER" --name legX --grace 0 --max-polls 2 >/dev/null 2>&1
t3_rc=$?
starts=$(git -C "$REPO" grep -l 'HEADED_ARM_WAKER=' -- 'scripts/*.sh' ':!scripts/*test-*' ':!scripts/evidence/*' | tr '\n' ' ')
[ "$t3_rc" -eq 64 ] && [ ! -s "$tmp/t3-qlog" ] && [ "$starts" = 'scripts/handover/chief-kit/headed-arm-worker.sh ' ] &&
    pass "a T3 thread is never armed: no konsole target, one konsole start site" || fail "T3 arm guard (rc=$t3_rc, start sites: $starts)"
: > "$tmp/t3-qlog"
QLOG="$tmp/t3-qlog" BUS_N=2 BUS_WAKER_QDBUS="$tmp/qdbus" BUS_WAKER_BUS="$tmp/bus" bash "$WAKER" --name legX --service org.kde.konsole-1 --session /Sessions/3 --poll 0.2 --rewake 100 --max-polls 30 >/dev/null 2>&1
[ "$(wc -l < "$tmp/t3-qlog")" -ge 2 ] && pass "the default grace wakes an idle session within 6s" || fail "no wake within 6s at the default grace"

echo "bus-idle-waker: $failures failure(s)"
exit "$failures"
