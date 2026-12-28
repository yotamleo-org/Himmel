#!/usr/bin/env bash
# Promise: the round-trip harness reports ok, mismatch, no-run and sender failure, settles its thread, and calls T3 only when told to.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
RT="$HERE/t3-roundtrip-vm.sh"
T="$(mktemp -d -t t3rt-test.XXXXXX)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }

cat > "$T/t3" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_DIR/calls"
case "$1 $2" in
  "thread start")
      if [ -f "$STUB_DIR/no-start" ]; then echo "error: no server"; exit 3; fi
      case "$*" in *" --provider "*" --model "*) ;; *) echo "Pass modelSelection: the project has no default model."; exit 1 ;; esac
      echo "thr-1"
      if [ -f "$STUB_DIR/noisy-start" ]; then echo "warning: slow server" >&2; fi ;;
  "thread settle") if [ -f "$STUB_DIR/no-settle" ]; then echo "error: settle refused" >&2; exit 1; fi ;;
  "thread show")
      if [ -f "$STUB_DIR/noisy-show" ]; then echo "warning: slow server" >&2; fi
      if [ -f "$STUB_DIR/sent" ]; then cat "$STUB_DIR/show-after.json"
      elif [ -f "$STUB_DIR/busy" ]; then rm "$STUB_DIR/busy"; echo '{"thread":{"latestRunId":"run-1","status":"running"},"messages":[]}'
      else cat "$STUB_DIR/show-before.json"; fi ;;
esac
STUB
chmod +x "$T/t3"
printf 'hello wake\n' > "$T/msg"
SHA="$(sha256sum < "$T/msg" | cut -d' ' -f1)"
: > "$T/empty"
mkdir "$T/nosha"
printf '#!/usr/bin/env bash\nexit 1\n' > "$T/nosha/sha256sum"
chmod +x "$T/nosha/sha256sum"
export STUB_DIR="$T" T3_SEND_BIN="$T/t3" T3_RT_WAIT=0
echo '{"thread":{"latestRunId":"run-1"},"messages":[{"role":"user","text":"probe"}]}' > "$T/show-before.json"

run_case() {
    local name="$1" after="$2" wantrc="$3" wantout="$4" msg="${5:-$T/msg}" out rc
    rm -f "$T/sent"
    echo "$after" > "$T/show-after.json"
    : > "$T/calls"
    out="$(bash "$RT" --send-real 'touch "$STUB_DIR/sent"' "$msg" 2>/dev/null)"; rc=$?
    [ "$rc" = "$wantrc" ] && [ "${out#"$wantout"}" != "$out" ] && grep -qx 'thread settle thr-1' "$T/calls" && { ok "$name"; return; }
    bad "$name (rc=$rc out=$out calls=$(tr '\n' ';' < "$T/calls"))"
}

run_case "ok: the newest user message matches and a run started" \
    '{"thread":{"latestRunId":"run-2"},"messages":[{"role":"user","text":"probe"},{"role":"assistant","text":"x"},{"role":"user","text":"hello wake\n"}]}' \
    0 "ROUNDTRIP ok sha=$SHA"
run_case "mismatch: a different newest user message fails" \
    '{"thread":{"latestRunId":"run-2"},"messages":[{"role":"user","text":"other text"}]}' \
    1 "ROUNDTRIP fail newest user message differs"
run_case "no run: a matching message with no new run fails" \
    '{"thread":{"latestRunId":"run-1"},"messages":[{"role":"user","text":"hello wake\n"}]}' \
    1 "ROUNDTRIP fail no run started"
run_case "no run: a run id that disappears is no new run" \
    '{"thread":{"latestRunId":null},"messages":[{"role":"user","text":"hello wake\n"}]}' \
    1 "ROUNDTRIP fail no run started"
run_case "bytes: a message without its last line break fails" \
    '{"thread":{"latestRunId":"run-2"},"messages":[{"role":"user","text":"hello wake"}]}' \
    1 "ROUNDTRIP fail newest user message differs"
run_case "broken answer: a warning mixed into thread show stops with that reason" \
    'warning: slow server
{"thread":{"latestRunId":"run-2"},"messages":[{"role":"user","text":"hello wake\n"}]}' \
    1 "ROUNDTRIP fail thread show gave no readable answer"
run_case "empty history: an empty file does not match a missing message" \
    '{"thread":{"latestRunId":"run-2"},"messages":[{"role":"assistant","text":"x"}]}' \
    1 "ROUNDTRIP fail no user message" "$T/empty"
PATH="$T/nosha:$PATH" run_case "empty hash: a failing sha256sum is no match" \
    '{"thread":{"latestRunId":"run-2"},"messages":[{"role":"user","text":"other text"}]}' \
    1 "ROUNDTRIP fail no hash"
touch "$T/noisy-start"
run_case "noisy start: a warning on stderr is not taken for the thread id" \
    '{"thread":{"latestRunId":"run-2"},"messages":[{"role":"user","text":"hello wake\n"}]}' \
    0 "ROUNDTRIP ok sha=$SHA"
rm -f "$T/noisy-start"
touch "$T/noisy-show"
run_case "noisy show: a warning on stderr leaves a healthy answer readable" \
    '{"thread":{"latestRunId":"run-2"},"messages":[{"role":"user","text":"hello wake\n"}]}' \
    0 "ROUNDTRIP ok sha=$SHA"
rm -f "$T/noisy-show"

printf 'hello wake\n' > "$T/strip"
echo '{"thread":{"latestRunId":"run-2"},"messages":[{"role":"user","text":"hello wake"}]}' > "$T/show-after.json"
rm -f "$T/sent"
out="$(bash "$RT" --send-real 'printf "hello wake" > "$RT_MSG"; touch "$STUB_DIR/sent"' "$T/strip" 2>/dev/null)"; rc=$?
if [ "$rc" = 1 ] && [ "${out#"ROUNDTRIP fail newest user message differs"}" != "$out" ]; then ok "a sender that rewrites the file is held to the bytes it was given"; else bad "rewritten file (rc=$rc out=$out)"; fi

rm -f "$T/sent"
touch "$T/no-start"
: > "$T/calls"
out="$(bash "$RT" --send-real 'touch "$STUB_DIR/sent"' "$T/msg" 2>/dev/null)"; rc=$?
if [ "$rc" = 1 ] && [ "$out" = "ROUNDTRIP fail thread start exited 3" ] && [ "$(grep -c . "$T/calls")" = 1 ] && [ ! -f "$T/sent" ]; then ok "a failed thread start stops before any further call"; else bad "failed start (rc=$rc out=$out calls=$(tr '\n' ';' < "$T/calls"))"; fi
rm -f "$T/no-start"

: > "$T/calls"
out="$(bash "$RT" --send-real "exit 7" "$T/msg" 2>/dev/null)"; rc=$?
if [ "$rc" = 1 ] && [ "$out" = "ROUNDTRIP fail sender exited 7" ] && grep -qx 'thread settle thr-1' "$T/calls"; then ok "a failing sender fails the round trip"; else bad "failing sender (rc=$rc out=$out)"; fi

touch "$T/no-settle"
rm -f "$T/sent"
printf '%s\n' '{"thread":{"latestRunId":"run-2"},"messages":[{"role":"user","text":"hello wake\n"}]}' > "$T/show-after.json"
out="$(bash "$RT" --send-real 'touch "$STUB_DIR/sent"' "$T/msg" 2>"$T/err")"; rc=$?
err="$(cat "$T/err")"
if [ "$rc" = 1 ] && [ "$out" = "ROUNDTRIP fail the probe thread was not settled" ] && [[ $err == *"error: settle refused"*"thr-1 was not settled"* ]]; then ok "a failed settle is reported and is no ok"; else bad "failed settle (rc=$rc out=$out err=$err)"; fi
rm -f "$T/no-settle"

touch "$T/busy"
rm -f "$T/sent"
: > "$T/calls"
out="$(T3_RT_WAIT=5 bash "$RT" --send-real 'grep -c "^thread show" "$STUB_DIR/calls" > "$STUB_DIR/shows-at-send"; touch "$STUB_DIR/sent"' "$T/msg" 2>/dev/null)"; rc=$?
if [ "$rc" = 0 ] && [ "$(cat "$T/shows-at-send")" = 2 ]; then ok "a first run still running is waited for before the send"; else bad "busy first run (rc=$rc out=$out shows=$(cat "$T/shows-at-send"))"; fi

echo '{"thread":{"latestRunId":"run-1","status":"running"},"messages":[]}' > "$T/show-before.json"
rm -f "$T/sent"
out="$(bash "$RT" --send-real 'touch "$STUB_DIR/sent"' "$T/msg" 2>/dev/null)"; rc=$?
if [ "$rc" = 1 ] && [ "$out" = "ROUNDTRIP fail the first run did not end" ] && [ ! -f "$T/sent" ]; then ok "a first run that does not end stops before the send"; else bad "endless first run (rc=$rc out=$out)"; fi

for before in 'warning: slow server' '{"thread":{"latestRunId":null},"messages":[]}'; do
    echo "$before" > "$T/show-before.json"
    rm -f "$T/sent"
    out="$(bash "$RT" --send-real 'touch "$STUB_DIR/sent"' "$T/msg" 2>/dev/null)"; rc=$?
    if [ "$rc" = 1 ] && [ "$out" = "ROUNDTRIP fail no run id before the send" ] && [ ! -f "$T/sent" ]; then ok "no run id before the send stops the round trip"; else bad "no run id before (rc=$rc out=$out)"; fi
done

: > "$T/calls"
bash "$RT" --send "true" "$T/msg" >/dev/null 2>&1; rc=$?
if [ "$rc" = 2 ] && [ ! -s "$T/calls" ]; then ok "without --send-real no T3 command runs"; else bad "no switch (rc=$rc calls=$(cat "$T/calls"))"; fi

: > "$T/calls"
T3_RT_WAIT=30s bash "$RT" --send-real "true" "$T/msg" >/dev/null 2>&1; rc=$?
if [ "$rc" = 2 ] && [ ! -s "$T/calls" ]; then ok "a wait that is no number is a usage error"; else bad "wait 30s (rc=$rc calls=$(cat "$T/calls"))"; fi

bash "$RT" --send-real "true" 2>/dev/null; rc=$?
if [ "$rc" = 2 ]; then ok "a missing message file is a usage error"; else bad "usage rc=$rc"; fi

echo "t3-roundtrip-vm: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
