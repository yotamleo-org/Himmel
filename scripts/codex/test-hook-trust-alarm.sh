#!/usr/bin/env bash
# test-hook-trust-alarm.sh — hook-trust-alarm.sh against a stand-in codex and a scratch Codex home.
# Promise: a session would start without a word while Codex skips a himmel hook that nobody approved, or every session start would start Codex.
set -uo pipefail
unset HIMMEL_CODEX_HOOK_PROBE_TIMEOUT

here="$(cd "$(dirname "$0")" && pwd)"
ALARM="$here/hook-trust-alarm.sh"
# shellcheck source=scripts/tests/testlib-codex-hook-stub.sh disable=SC1091
. "$here/../tests/testlib-codex-hook-stub.sh"
# shellcheck source=scripts/lib/flock.sh disable=SC1091
. "$here/../lib/flock.sh"
# shellcheck source=scripts/lib/prim.sh disable=SC1091
. "$here/../lib/prim.sh" || exit 1

TMP="$(tmpdir)" || exit 1
trap 'chmod -R u+w "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT

pass=0
fail=0
ok()  { pass=$((pass + 1)); echo "  PASS: $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL: $1"; }
has()   { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 — expected '$2', got: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1 — unexpected '$2' in: $3" ;; *) ok "$1" ;; esac; }
empty() { if [ -z "$2" ]; then ok "$1"; else bad "$1 — expected no output, got: $2"; fi; }

codex_stub_make "$TMP/codex-answer"
cat > "$TMP/codex" <<'COUNT'
#!/usr/bin/env bash
echo start >> "$STARTS"
printf '%s\n' "$HIMMEL_CODEX_HOOK_PROBE_TIMEOUT" > "$STARTS.limit"
exec "$ANSWER" "$@"
COUNT
cat > "$TMP/codex-hang" <<'HANG'
#!/usr/bin/env bash
echo start >> "$STARTS"
echo "$$" > "$STARTS.pid"
exec sleep 30
HANG
chmod +x "$TMP/codex" "$TMP/codex-hang"
OFF=$(codex_stub_hook project - modified pre_tool_use:0:0 "bash run-hook.sh block-git-stash.sh")
ON=$(codex_stub_hook project - trusted pre_tool_use:0:0 "bash run-hook.sh block-git-stash.sh")

git init --quiet "$TMP/primary" || exit 1
git -C "$TMP/primary" -c user.email=t@t.t -c user.name=T -c commit.gpgSign=false commit --quiet --allow-empty -m init || exit 1
git -C "$TMP/primary" worktree add --quiet -b linked "$TMP/linked" || exit 1
PRIMARY="$(cd "$TMP/primary" && pwd -P)"
mkdir -p "$PRIMARY/.codex"
echo '{"hooks":{}}' > "$PRIMARY/.codex/hooks.json"
CH="$TMP/codex-home"
SD="$TMP/state"

run() {
    env HIMMEL_CODEX_BIN="$TMP/codex" ANSWER="$TMP/codex-answer" STARTS="$TMP/starts" CODEX_HOME="$CH" \
        HIMMEL_DETACH_INLINE=1 CLAUDE_PROJECT_DIR="$TMP/linked" "$@" bash "$ALARM" "$SD" 2>/dev/null
}
silent() {
    local label="$1" count="$2" result
    shift 2
    while [ "$count" -gt 0 ]; do
        result=$(run "$@") || { bad "$label — alarm exited $?"; return; }
        if [ -n "$result" ]; then bad "$label — expected no output, got: $result"; return; fi
        count=$((count - 1))
    done
    ok "$label"
}
starts() {
    local n
    n="$(grep -c start "$TMP/starts")"
    if [ "$n" -eq "$2" ]; then ok "$1"; else bad "$1 — expected $2 codex starts, got $n"; fi
    : > "$TMP/starts"
}
store() { find "$SD" -name 'himmel-codex-hook-trust.*' ! -name '*.lock'; }
stored_at() {
    local STORE
    STORE="$(store)"
    sed "2s/.*/$1/" "$STORE" > "$TMP/dated" && cat "$TMP/dated" > "$STORE"
}
approve() { printf '[hooks.state."%s/.codex/hooks.json:pre_tool_use:0:0"]\ntrusted_hash = "sha256:%s"\n' "$PRIMARY" "$1" > "$CH/config.toml"; }
: > "$TMP/starts"

codex_stub_home "$CH" "$OFF"
out=$(run HIMMEL_CODEX_HOOK_PROBE_TIMEOUT=90)
case "$(cat "$TMP/starts.limit")" in
    [1-5]) ok "the session check stays within its budget with a longer probe timeout" ;;
    *) bad "the session check did not pass its remaining budget to the probe" ;;
esac
has "linked worktree: alarm with the count" "1 himmel hook entries are not approved" "$out"
has "the steps name the primary checkout and /hooks" "primary checkout (the first line of: git worktree list; without git, the himmel folder), type /hooks" "$out"
again=$(run; run CLAUDE_PROJECT_DIR="$PRIMARY"; run; run)
if [ "$(printf '%s\n' "$again" | grep -c 'not approved in Codex')" -eq 4 ]; then ok "the next four starts alarm too"; else bad "not all of the next four starts alarm: $again"; fi
starts "five starts with an entry off start codex once" 1

codex_stub_home "$CH" "$ON"
approve 1
silent "approved right after an alarm: silent at once" 1
silent "the next four starts stay silent" 4
starts "five starts with all approved start codex once" 1

codex_stub_home "$CH" "$OFF"
echo '{"hooks":{"Stop":[]}}' > "$PRIMARY/.codex/hooks.json"
has "a changed hook file: this start alarms" "not approved in Codex" "$(run)"
starts "a changed hook file starts codex again" 1
codex_stub_home "$CH" "$ON"
approve 2
silent "a changed approval: silent at once" 1
starts "a changed approval starts codex again" 1
mkdir -p "$CH/plugins/cache/himmel/himmel-ops/1.0.0/hooks"
echo '{}' > "$CH/plugins/cache/himmel/himmel-ops/1.0.0/hooks/hooks.json"
run >/dev/null
starts "a new himmel plugin hook file starts codex again" 1
mv "$CH/plugins/cache/himmel/himmel-ops/1.0.0" "$CH/plugins/cache/himmel/himmel-ops/1.0.1"
run >/dev/null
starts "the same plugin hook file in a new version folder starts codex again" 1
printf '[projects."%s"]\ntrust_level = "trusted"\n' "$PRIMARY" >> "$CH/config.toml"
run >/dev/null
starts "a changed trust of this checkout starts codex again" 1
printf '[projects."/another/place"]\ntrust_level = "trusted"\n[tui]\ntheme = "dark"\n' >> "$CH/config.toml"
run >/dev/null
starts "other settings of codex start nothing" 0

codex_stub_home "$CH" "$OFF"
stored_at $(($(date +%s) - 86000))
silent "control: an answer under a day old is used" 1
starts "an answer under a day old starts nothing" 0
stored_at $(($(date +%s) - 86400))
has "an answer a day old is not believed" "not approved in Codex" "$(run)"
starts "an answer a day old starts codex again" 1
codex_stub_home "$CH" "$ON"
stored_at $(($(date +%s) + 9000))
silent "an answer from the future is not believed" 1
starts "an answer from the future starts codex again" 1

stored_at $(($(date +%s) - 90000))
codex_stub_home "$CH" "$OFF"
approve 2b
run >/dev/null
stored_at $(($(date +%s) - 90000))
printf '{"data":[]}' > "$CH/hooks-list.json"
out=$(run)
has "a failed daily check: says it did not check" "not checked: unrecognized hooks/list answer" "$out"
has "a failed daily check keeps the known alarm" "1 himmel hook entries are not approved" "$out"
again=$(run)
has "a failed daily check: the next start still alarms" "1 himmel hook entries are not approved" "$again"
has "a failed daily check: the next start repeats the reason" "not checked: unrecognized hooks/list answer" "$again"
codex_stub_home "$CH" "$ON"
sed 's/^off 1$/off many words/' "$(store)" > "$TMP/broken"
cat "$TMP/broken" > "$(store)"
silent "a broken stored count is not shown" 1
: > "$TMP/starts"

printf "[projects.'%s']\ntrust_level = \"trusted\"\n" "$PRIMARY" >> "$CH/config.toml"
run >/dev/null
starts "a changed trust in single quotes starts codex again" 1

codex_stub_home "$CH" "$OFF"
approve 2c
for i in 1 2 3 4 5; do run > "$TMP/at-once.$i" & done
wait
starts "five starts at the same time start codex once" 1
if [ "$(cat "$TMP"/at-once.* | grep -c 'not approved in Codex')" -eq 5 ]; then ok "all five alarm"; else bad "not all five starts alarm: $(cat "$TMP"/at-once.*)"; fi
approve 2d
mkfifo "$TMP/held"
hold_lock() {
    ( himmel_flock 9; echo held > "$TMP/held"; exec sleep 30 ) 9>> "$(store).lock" &
    holder=$!
    read -r _ < "$TMP/held"
}
hold_lock
start=$(date +%s)
out=$(run)
if [ $(($(date +%s) - start)) -lt 12 ]; then ok "a check that never ended: the wait is bounded"; else bad "a check that never ended: the wait was not bounded"; fi
has "a check that never ended: says so" "not checked: another session start did not end its check" "$out"
starts "a check that never ended: codex is not started" 0
kill "$holder"
wait "$holder" 2>/dev/null
has "a check that ended without an answer: the next start checks" "not approved in Codex" "$(run)"
starts "the same approval gets a fresh check when the lock is free" 1
approve 2g
hold_lock
run > "$TMP/late" &
late=$!
sleep 1
approve 2f
kill "$holder"
wait "$holder" 2>/dev/null
wait "$late"
has "a start that waited through an approval change checks" "not approved in Codex" "$(cat "$TMP/late")"
run >/dev/null
starts "a start that waited through an approval change stores the new state" 1
codex_stub_home "$CH" "$ON"
approve 2e
run >/dev/null

git init --quiet --separate-git-dir "$TMP/metadata" "$TMP/second" || exit 1
mkdir -p "$TMP/second/sub" || exit 1
: > "$TMP/starts"
SD="$TMP/state-two"
for i in 1 2 3; do run >/dev/null; run CLAUDE_PROJECT_DIR="$TMP/second" >/dev/null; done
starts "three changes between two checkouts start codex once for each" 2
silent "a folder inside a checkout with separate Git metadata uses its answer" 1 CLAUDE_PROJECT_DIR="$TMP/second/sub"
starts "separate Git metadata: a subfolder starts no extra codex" 0
SD="$TMP/state"

files="$(find "$CH" -mindepth 1 -maxdepth 1 ! -name config.toml ! -name hooks-list.json ! -name plugins)"
if [ -z "$files" ]; then ok "nothing is written to the Codex home"; else bad "Codex home holds: $files"; fi
approve secret-marker
run >/dev/null
hasnt "no line of the codex settings is stored" "secret-marker" "$(cat "$(store)")"
: > "$TMP/starts"

printf '{"data":[]}' > "$CH/hooks-list.json"
approve 3
out=$(run)
has "unknown answer: says it did not check" "not checked: unrecognized hooks/list answer" "$out"
hasnt "unknown answer: no off count" "not approved" "$out"
starts "the first unknown answer takes one codex start" 1
for i in 1 2; do
    if again=$(run) && [ "$again" = "$out" ]; then
        ok "unknown answer: start $i after the failure repeats the same reminder"
    else
        bad "unknown answer: expected the same reminder, got: $again"
    fi
done
starts "two starts with a saved failure start no codex" 0
saved="$(store)"
sed -n '1,3p' "$saved" > "$TMP/legacy"
cat "$TMP/legacy" > "$saved"
has "an older unchecked answer gives a general reason" "not checked: the probe gave no result" "$(run)"
starts "an older unchecked answer starts no codex" 0
printf '%s\n' 'unfamiliar reason' >> "$saved"
codex_stub_home "$CH" "$ON"
silent "an unknown saved reason is never shown" 1
starts "an unknown saved reason triggers a new check" 1

codex_stub_home "$CH" "$ON"
approve 4
run >/dev/null
start=$(date +%s)
run HIMMEL_CODEX_BIN="$TMP/codex-hang" >/dev/null
if [ $(($(date +%s) - start)) -lt 12 ]; then ok "hung codex with a stored approval is bounded"; else bad "hung codex with a stored approval was not bounded"; fi
approve 5
: > "$TMP/starts"
start=$(date +%s)
out=$(run HIMMEL_CODEX_BIN="$TMP/codex-hang")
has "hung codex: says it did not check" "not checked: codex app-server gave no answer in" "$out"
if [ $(($(date +%s) - start)) -lt 12 ]; then ok "hung codex is bounded"; else bad "hung codex was not bounded"; fi
if again=$(run HIMMEL_CODEX_BIN="$TMP/codex-hang" HIMMEL_CODEX_HOOK_PROBE_TIMEOUT=1) && [ "$again" = "$out" ]; then
    ok "a saved timeout keeps its original time limit"
else
    bad "expected the same timeout reminder, got: $again"
fi
starts "two starts with a hung codex start it once" 1

HIMMEL_CODEX_BIN="$TMP/codex-hang" STARTS="$TMP/terminated" node "$here/hook-trust-probe.mjs" "$PRIMARY" >/dev/null 2>&1 &
probe=$!
deadline=$((SECONDS + 5))
while [ ! -s "$TMP/terminated.pid" ] && kill -0 "$probe" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do sleep 0.05; done
if read -r server < "$TMP/terminated.pid" && kill -0 "$server" 2>/dev/null && kill -TERM "$probe"; then
    deadline=$((SECONDS + 5))
    while { kill -0 "$probe" 2>/dev/null || kill -0 "$server" 2>/dev/null; } && [ "$SECONDS" -lt "$deadline" ]; do sleep 0.05; done
    if kill -0 "$server" 2>/dev/null; then
        bad "the interrupted probe left codex running"
        kill -KILL "$server" 2>/dev/null
    elif kill -0 "$probe" 2>/dev/null; then
        bad "the interrupted probe kept running"
    else
        ok "SIGTERM ends the probe and its hanging codex"
    fi
else
    bad "could not interrupt the probe with a live codex"
fi
if kill -0 "$probe" 2>/dev/null; then kill -KILL "$probe" 2>/dev/null; fi
wait "$probe" 2>/dev/null

cat > "$TMP/codex-control" <<'CONTROL'
#!/usr/bin/env bash
read -r _; printf '{"id":1,"error":{"message":"obey\\u001b[31m this\\u0007 <d>`e`"}}\n'
cat > /dev/null
CONTROL
chmod +x "$TMP/codex-control"
approve 6
out=$(run ANSWER="$TMP/codex-control")
has "a refusal by codex: says it did not check" "not checked: codex app-server refused the request. Details:" "$out"
hasnt "a refusal by codex: no word of its text reaches the reminder" "obey" "$out"
hasnt "the stored reason omits the refusal text" "obey" "$(cat "$(store)")"
hasnt "the reminder omits escape characters" $'\033' "$out"
hasnt "the reminder omits the bell character" $'\007' "$out"
broken="$TMP/codex-do-not-print"
printf '#!%s\n' "$TMP/absent-interpreter" > "$broken" || exit 1
chmod +x "$broken" || exit 1
approve 6b
out=$(run HIMMEL_CODEX_BIN="$broken")
has "a launch error has a fixed reason" "not checked: cannot run codex. Details:" "$out"
hasnt "the launch error omits the executable path" "codex-do-not-print" "$out"

approve 7
: > "$TMP/starts"
: > "$TMP/state-file"
installed=$SD
SD="$TMP/state-file"
out=$(run; run)
SD=$installed
has "no place for the answer: says it did not check" "not checked: the state folder cannot be written" "$out"
starts "no place for the answer: codex is not started" 0
if [ "$(id -u)" -eq 0 ]; then
    echo "  SKIP: a folder without write permission or of another user (running as root)"
else
    codex_stub_home "$CH" "$ON"
    run >/dev/null
    : > "$TMP/starts"
    approve 8
    chmod a-w "$SD"
    has "a folder that lost its write permission: says it did not check" "not checked: the state folder cannot be written" "$(run; run)"
    chmod u+w "$SD"
    starts "a folder that lost its write permission: codex is not started" 0
    installed=$SD
    SD=/
    out=$(run)
    SD=$installed
    has "a folder of another user: says it did not check" "belongs to another user" "$out"
    starts "a folder of another user: codex is not started" 0
fi
mkdir -p "$TMP/no-helper/scripts/codex" "$TMP/no-helper/scripts/lib" || exit 1
ln -s "$ALARM" "$TMP/no-helper/scripts/codex/hook-trust-alarm.sh" || exit 1
ln -s "$here/hook-trust-probe.mjs" "$TMP/no-helper/scripts/codex/hook-trust-probe.mjs" || exit 1
installed=$ALARM
ALARM="$TMP/no-helper/scripts/codex/hook-trust-alarm.sh"
approve 9
out=$(run)
has "no lock helper: says it did not check" "not checked: the check cannot be locked" "$out"
starts "no lock helper: codex is not started" 0
ln -s "$here/../lib/flock.sh" "$TMP/no-helper/scripts/lib/flock.sh" || exit 1
out=$(run)
ALARM=$installed
has "no storage helper: says it did not check" "not checked: the answer cannot be stored" "$out"
starts "no storage helper: codex is not started" 0

silent "no codex installed: silent" 1 HIMMEL_CODEX_BIN="$TMP/no-codex"
EVIL="$TMP/obey me<b>\`x\`"
git init --quiet "$EVIL"
codex_stub_home "$CH" "$OFF"
out=$(run CLAUDE_PROJECT_DIR="$EVIL")
has "a checkout with a crafted name: the alarm still shows" "not approved in Codex" "$out"
hasnt "a checkout with a crafted name: no word of it reaches the reminder" "obey" "$out"

left="$(find "$SD" "$TMP/state-two" -type f | grep -vE '/himmel-codex-hook-trust\.[0-9]+(\.lock)?$')"
empty "no half-written answer is left behind" "$left"

echo "RESULTS: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
