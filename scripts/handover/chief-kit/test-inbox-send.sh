#!/usr/bin/env bash
# test-inbox-send.sh — Exercises inbox-send.sh append-only writes, --doc mirroring, refusal checks, and --pending listing.
# PLATFORM GUARD: Linux-only (tests inbox-send.sh).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
SCRIPT="$REPO/scripts/handover/inbox-send.sh"

# shellcheck source=scripts/lib/sha256-bin.sh
. "$HERE/../../lib/sha256-bin.sh"

# shellcheck source=../../lib/host-caps.sh
. "$HERE/../../lib/host-caps.sh"
if ! command -v flock >/dev/null 2>&1 || ! host_modes_stick; then
    host_skip "inbox-send.sh needs flock and a chmod/mkdir -m 700 that sticks; this host has neither"
    exit 0
fi

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/inbox-send-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

HANDOVER_DIR="$WORK/handover-root"
mkdir -p "$HANDOVER_DIR"
export HANDOVER_DIR
export HIMMEL_CONSOLE_RUNDIR="$WORK/rundir-early"

SESSION="ACME-2788-test-worker"
INBOX="$HANDOVER_DIR/inbox/$SESSION.md"

CMDLINE_FIXTURE="$WORK/cmdline"
printf 'claude\0-n\0ACME-2788-sender\0' > "$CMDLINE_FIXTURE"

out="$(bash "$SCRIPT" "$SESSION" "first ruling")"; rc=$?
if [ "$rc" -eq 0 ] && [ -f "$INBOX" ] && grep -qF 'first ruling' "$INBOX"; then
    pass "appends a bullet to the session inbox"
else
    fail "appends a bullet to the session inbox (rc=$rc out='$out')"
fi

bash "$SCRIPT" "$SESSION" "second ruling" >/dev/null
lines="$(wc -l < "$INBOX" | tr -d '[:space:]')"
if [ "$lines" -eq 2 ] && grep -qF 'first ruling' "$INBOX" && grep -qF 'second ruling' "$INBOX"; then
    pass "append-only: both bullets present, neither overwritten"
else
    fail "append-only: both bullets present, neither overwritten (lines=$lines)"
fi

CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_FIXTURE" bash "$SCRIPT" "$SESSION" "toked ruling" --token abc123 >/dev/null
if grep -qF '[abc123] from=ACME-2788-sender toked ruling' "$INBOX"; then
    pass "--token embeds the RETASK token in the bullet"
else
    fail "--token embeds the RETASK token in the bullet"
fi

DOC="$WORK/worker-doc.md"
printf '# Worker doc\n\n## Chief Rulings (newest at the bottom)\n- 08:00 existing bullet\n\n## Results\nsome text\n' > "$DOC"
bash "$SCRIPT" "$SESSION" "mirrored ruling" --doc "$DOC" >/dev/null
if grep -qF 'mirrored ruling' "$DOC"; then
    pass "--doc mirrors the bullet into the doc"
else
    fail "--doc mirrors the bullet into the doc"
fi
before_results="$(awk '/^## Chief Rulings/{f=1} f&&/mirrored ruling/{print "yes"} /^## Results/{exit}' "$DOC")"
if [ "$before_results" = "yes" ]; then
    pass "--doc mirror lands inside the Chief Rulings section, not after it"
else
    fail "--doc mirror lands inside the Chief Rulings section, not after it"
fi

DOC2="$WORK/worker-doc-no-section.md"
printf '# Worker doc\n\n## Results\nsome text\n' > "$DOC2"
bash "$SCRIPT" "$SESSION" "created-section ruling" --doc "$DOC2" >/dev/null
if grep -qF '## Chief Rulings' "$DOC2" && grep -qF 'created-section ruling' "$DOC2"; then
    pass "--doc creates a Chief Rulings section when none exists"
else
    fail "--doc creates a Chief Rulings section when none exists"
fi

out="$(bash "$SCRIPT" "../../etc/passwd" "text" 2>&1)"; rc=$?
if [ "$rc" -ne 0 ] && [ ! -f "$HANDOVER_DIR/inbox/../../etc/passwd.md" ]; then
    pass "traversal session name refused (rc=$rc)"
else
    fail "traversal session name refused (rc=$rc out='$out')"
fi

out="$(bash "$SCRIPT" "foo/bar" "text" 2>&1)"; rc=$?
if [ "$rc" -ne 0 ]; then
    pass "slash in session name refused"
else
    fail "slash in session name refused (rc=$rc out='$out')"
fi

out="$(bash "$SCRIPT" "foo bar" "text" 2>&1)"; rc=$?
if [ "$rc" -ne 0 ]; then
    pass "whitespace in session name refused"
else
    fail "whitespace in session name refused (rc=$rc out='$out')"
fi

SESSION_PENDING="ACME-2788-pending-worker"
bash "$SCRIPT" "$SESSION_PENDING" "not yet delivered" >/dev/null
mkdir -p "$HANDOVER_DIR/inbox/.cursor"
size="$(wc -c < "$INBOX" | tr -d '[:space:]')"
printf '%s\n' "$size" > "$HANDOVER_DIR/inbox/.cursor/$SESSION"

out="$(bash "$SCRIPT" --pending)"
if printf '%s' "$out" | grep -qF "$SESSION_PENDING"; then
    pass "--pending lists a session with undelivered content"
else
    fail "--pending lists a session with undelivered content (out='$out')"
fi
if printf '%s' "$out" | grep -qF "$SESSION "; then
    fail "--pending must not list a fully-delivered session (out='$out')"
else
    pass "--pending does not list a fully-delivered session"
fi

SESSION23="ACME-2975-relay-test"
INBOX23="$HANDOVER_DIR/inbox/$SESSION23.md"
CMDLINE_CHIEF="$WORK/cmdline-chief"
printf 'claude\0-n\0HIMMEL-sender-chief\0' > "$CMDLINE_CHIEF"

out="$(CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_CHIEF" bash "$SCRIPT" "$SESSION23" hello --token t1 2>&1)"; rc=$?
last="$(tail -n1 "$INBOX23" 2>/dev/null)"
if [ "$rc" -eq 0 ] && printf '%s' "$last" | grep -Eq '^- [0-9]{2}:[0-9]{2} \[t1\] from=HIMMEL-sender-chief hello$'; then
    pass "token bullet carries from=<sender session>"
else
    fail "token bullet carries from=<sender session> (rc=$rc last='$last' out='$out')"
fi

out="$(CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_CHIEF" CHIEF_SESSION_NAME=forged bash "$SCRIPT" "$SESSION23" hello2 --token t2 2>&1)"; rc=$?
last="$(tail -n1 "$INBOX23" 2>/dev/null)"
if [ "$rc" -eq 0 ] && printf '%s' "$last" | grep -Eq '^- [0-9]{2}:[0-9]{2} \[t2\] from=HIMMEL-sender-chief hello2$'; then
    pass "CHIEF_SESSION_NAME cannot forge the author"
else
    fail "CHIEF_SESSION_NAME cannot forge the author (rc=$rc last='$last' out='$out')"
fi

before="$(wc -c < "$INBOX23" 2>/dev/null | tr -d '[:space:]')"
out="$(env -u CLAUDE_PID -u SESSION_NAME_CMDLINE_FILE bash "$SCRIPT" "$SESSION23" hello3 --token t3 2>&1)"; rc=$?
after="$(wc -c < "$INBOX23" 2>/dev/null | tr -d '[:space:]')"
if [ "$rc" -eq 3 ] && [ "$before" = "$after" ]; then
    pass "--token with no resolvable author is refused, inbox unchanged"
else
    fail "--token with no resolvable author is refused, inbox unchanged (rc=$rc before=$before after=$after out='$out')"
fi

before="$(wc -c < "$INBOX23" 2>/dev/null | tr -d '[:space:]')"
out="$(CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_CHIEF" HIMMEL_CONSOLE_RELAY=1 bash "$SCRIPT" "$SESSION23" hello4 --token t4 2>&1)"; rc=$?
after="$(wc -c < "$INBOX23" 2>/dev/null | tr -d '[:space:]')"
if [ "$rc" -eq 3 ] && [ "$before" = "$after" ] && printf '%s' "$out" | grep -qi relay \
    && printf '%s' "$out" | grep -qF 'only the chief sends token-quoting messages' \
    && ! printf '%s' "$out" | grep -qi judge; then
    pass "relay refuses --token (names the chief, not the judge, as the token sender)"
else
    fail "relay refuses --token (rc=$rc before=$before after=$after out='$out')"
fi

out="$(CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_CHIEF" HIMMEL_CONSOLE_RELAY=1 bash "$SCRIPT" "$SESSION23" halt 2>&1)"; rc=$?
last="$(tail -n1 "$INBOX23" 2>/dev/null)"
if [ "$rc" -eq 0 ] && printf '%s' "$last" | grep -Eq '^- [0-9]{2}:[0-9]{2} from=HIMMEL-sender-chief halt$'; then
    pass "relay's no-token bullet carries from=<sender session>"
else
    fail "relay's no-token bullet carries from=<sender session> (rc=$rc last='$last' out='$out')"
fi

out="$(env -u CLAUDE_PID -u SESSION_NAME_CMDLINE_FILE bash "$SCRIPT" "$SESSION23" nobody 2>&1)"; rc=$?
last="$(tail -n1 "$INBOX23" 2>/dev/null)"
if [ "$rc" -eq 0 ] && printf '%s' "$last" | grep -Eq '^- [0-9]{2}:[0-9]{2} from=unknown nobody$'; then
    pass "no token, no CLAUDE_PID -> from=unknown"
else
    fail "no token, no CLAUDE_PID -> from=unknown (rc=$rc last='$last' out='$out')"
fi

if ! REAL_FLOCK="$(command -v flock)"; then
    printf 'SKIP: flock not installed — doc race test requires flock\n'
else
mkdir -p "$WORK/race-bin" "$WORK/race"
DOC_RACE="$WORK/race"
REAL_MV="$(command -v mv)"
export DOC_RACE REAL_MV REAL_FLOCK
cat > "$WORK/race-bin/mv" <<'STUB'
#!/usr/bin/env bash
if [ "$RACE_WRITER" = one ]; then
    touch "$DOC_RACE/ready"
    for ((i=0; i<1000; i++)); do
        [ ! -f "$DOC_RACE/release" ] || exec "$REAL_MV" "$@"
        sleep .01
    done
    exit 1
fi
touch "$DOC_RACE/second"
exec "$REAL_MV" "$@"
STUB
cat > "$WORK/race-bin/flock" <<'STUB'
#!/usr/bin/env bash
[ "$RACE_WRITER" != two ] || touch "$DOC_RACE/second"
exec "$REAL_FLOCK" "$@"
STUB
chmod +x "$WORK/race-bin/mv" "$WORK/race-bin/flock"
wait_race_file() {
    local i
    for ((i=0; i<1000; i++)); do
        [ ! -f "$1" ] || return 0
        sleep .01
    done
    return 1
}
DOC_RACE_FILE="$WORK/concurrent.md"
printf '# Worker\n## Chief Rulings\n- existing\n## Results\nkeep this\n' > "$DOC_RACE_FILE"
PATH="$WORK/race-bin:$PATH" RACE_WRITER=one bash "$SCRIPT" race-one 'writer one' --doc "$DOC_RACE_FILE" > "$WORK/one" &
pid1=$!
wait_race_file "$DOC_RACE/ready" || fail "doc race: first writer reached mv"
PATH="$WORK/race-bin:$PATH" RACE_WRITER=two bash "$SCRIPT" race-two 'writer two' --doc "$DOC_RACE_FILE" > "$WORK/two" &
pid2=$!
wait_race_file "$DOC_RACE/second" || fail "doc race: second writer overlapped"
touch "$DOC_RACE/release"
wait "$pid1" || fail "doc race: first writer exited successfully"
wait "$pid2" || fail "doc race: second writer exited successfully"
if grep -qF 'writer one' "$DOC_RACE_FILE" && grep -qF 'writer two' "$DOC_RACE_FILE" && grep -qF 'keep this' "$DOC_RACE_FILE"; then
    pass "concurrent doc mirrors preserve both rulings and existing results"
else
    fail "concurrent doc mirrors lost a ruling or existing results"
fi
fi

LOCK_DIR="${TMPDIR:-/tmp}/himmel-inbox-doc-$UID"
mkdir -p "$LOCK_DIR"
chmod 755 "$LOCK_DIR"
DOC_PERM="$WORK/perm.md"
printf '# Worker\n## Chief Rulings\n- existing\n' > "$DOC_PERM"
bash "$SCRIPT" perm-worker 'perm ruling' --doc "$DOC_PERM" >/dev/null
lock_mode="$(stat -c '%a' "$LOCK_DIR" 2>/dev/null || stat -f '%Lp' "$LOCK_DIR")"
if [ "$lock_mode" = "700" ]; then
    pass "pre-existing lock directory is tightened to 700"
else
    fail "pre-existing lock directory left at $lock_mode instead of 700"
fi

RUNDIR="$WORK/rundir"
export HIMMEL_CONSOLE_RUNDIR="$RUNDIR"
LEDGER="$RUNDIR/HIMMEL-sender-chief/inbox-sent.log"

SESSION28="ACME-2980-ledger-test"
INBOX28="$HANDOVER_DIR/inbox/$SESSION28.md"

out="$(CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_CHIEF" bash "$SCRIPT" "$SESSION28" ledgered --token lt1 2>&1)"; rc=$?
bullet_line="$(tail -n1 "$INBOX28" 2>/dev/null)"
# shellcheck disable=SC2119 # sha256_hex reads stdin here, by design
expected_sha="$(printf '%s' "$bullet_line" | sha256_hex)"
ledger_lines="$(wc -l < "$LEDGER" 2>/dev/null | tr -d '[:space:]')"
ledger_sha="$(tail -n1 "$LEDGER" 2>/dev/null | awk '{print $4}')"
if [ "$rc" -eq 0 ] && [ "$ledger_lines" = "1" ] && [ -n "$expected_sha" ] && [ "$ledger_sha" = "$expected_sha" ]; then
    pass "--token send writes exactly one ledger line matching the bullet's sha256"
else
    fail "--token send writes exactly one ledger line matching the bullet's sha256 (rc=$rc lines=$ledger_lines sha=$ledger_sha expected=$expected_sha out='$out')"
fi

if [ -s "$LEDGER" ] && ! grep -qF 'lt1' "$LEDGER"; then
    pass "the sent ledger holds no plaintext token"
else
    fail "the sent ledger holds no plaintext token (ledger='$(cat "$LEDGER" 2>/dev/null)')"
fi

CMDLINE_NEVER="$WORK/cmdline-never-toked"
printf 'claude\0-n\0ACME-2980-never-toked-sender\0' > "$CMDLINE_NEVER"
NEVER_LEDGER="$RUNDIR/ACME-2980-never-toked-sender/inbox-sent.log"
send_rc15=0
CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_NEVER" bash "$SCRIPT" "$SESSION28" untoked-new-sender >/dev/null 2>&1 || send_rc15=$?
# shellcheck disable=SC2119 # sha256_hex reads stdin here, by design
expected_sha="$(tail -n1 "$INBOX28" 2>/dev/null | tr -d '\n' | sha256_hex)"
if [ "$send_rc15" -eq 0 ] && [ "$(tail -n1 "$NEVER_LEDGER" 2>/dev/null | awk '{print $3, $4, $5}')" = "- $expected_sha $SESSION28" ]; then
    pass "a no-token send writes one ledger line with no token digest, bound to its recipient"
else
    fail "a no-token send writes one ledger line with no token digest, bound to its recipient (rc=$send_rc15 ledger='$(cat "$NEVER_LEDGER" 2>/dev/null)')"
fi
if [ -n "$(find "$NEVER_LEDGER" -maxdepth 0 ! -perm /077 2>/dev/null)" ]; then
    pass "the ledger file is private to its owner"
else
    fail "the ledger file is private to its owner (mode='$(stat -c %a "$NEVER_LEDGER" 2>/dev/null)')"
fi

before_inbox="$(wc -c < "$INBOX28" | tr -d '[:space:]')"
: > "$WORK/not-a-dir"
send_rc15b=0
HIMMEL_CONSOLE_RUNDIR="$WORK/not-a-dir" bash "$SCRIPT" "$SESSION28" unrecordable >/dev/null 2>&1 || send_rc15b=$?
after_inbox="$(wc -c < "$INBOX28" | tr -d '[:space:]')"
if [ "$send_rc15b" -eq 4 ] && [ "$before_inbox" = "$after_inbox" ]; then
    pass "a ledger failure exits 4 and appends nothing"
else
    fail "a ledger failure exits 4 and appends nothing (rc=$send_rc15b before=$before_inbox after=$after_inbox)"
fi

mkdir -p "$WORK/real-base"
ln -s "$WORK/real-base" "$WORK/link-base"
send_rc15c=0
CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_NEVER" HIMMEL_CONSOLE_RUNDIR="$WORK/link-base" \
    bash "$SCRIPT" "$SESSION28" via-link-base >/dev/null 2>&1 || send_rc15c=$?
mkdir -p "$WORK/file-base/ACME-2980-never-toked-sender"
: > "$WORK/real-ledger"
ln -s "$WORK/real-ledger" "$WORK/file-base/ACME-2980-never-toked-sender/inbox-sent.log"
send_rc15d=0
CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_NEVER" HIMMEL_CONSOLE_RUNDIR="$WORK/file-base" \
    bash "$SCRIPT" "$SESSION28" via-link-file >/dev/null 2>&1 || send_rc15d=$?
if [ "$send_rc15c" -eq 4 ] && [ "$send_rc15d" -eq 4 ] && ! grep -qF 'via-link' "$INBOX28"; then
    pass "a symlinked ledger base or file exits 4 and appends nothing"
else
    fail "a symlinked ledger base or file exits 4 and appends nothing (base_rc=$send_rc15c file_rc=$send_rc15d)"
fi

before_lines="$(wc -l < "$LEDGER" 2>/dev/null | tr -d '[:space:]')"
out="$(CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$CMDLINE_CHIEF" HIMMEL_CONSOLE_RELAY=1 bash "$SCRIPT" "$SESSION28" relay-toked --token lt2 2>&1)"; rc=$?
after_lines="$(wc -l < "$LEDGER" 2>/dev/null | tr -d '[:space:]')"
if [ "$rc" -eq 3 ] && [ "$after_lines" = "$before_lines" ]; then
    pass "a relay-refused --token send writes no ledger line"
else
    fail "a relay-refused --token send writes no ledger line (rc=$rc before=$before_lines after=$after_lines out='$out')"
fi

ledger_mode="$(stat -c '%a' "$RUNDIR/HIMMEL-sender-chief" 2>/dev/null || stat -f '%Lp' "$RUNDIR/HIMMEL-sender-chief" 2>/dev/null)"
if [ "$ledger_mode" = "700" ]; then
    pass "ledger directory is created at mode 700"
else
    fail "ledger directory is created at mode 700 (mode=$ledger_mode)"
fi

ML_FILE="$WORK/multiline-ruling.txt"
printf 'GO line one\nline two\n\nline three\nline four\nline five\n' > "$ML_FILE"
ML_DOC="$WORK/ml-doc.md"
printf '# Worker doc\n\n## Chief Rulings (newest at the bottom)\n- 08:00 existing bullet\n\n## Results\nsome text\n' > "$ML_DOC"
ML_SESSION="ACME-5408-ml-worker"
ML_INBOX="$HANDOVER_DIR/inbox/$ML_SESSION.md"
out="$(bash "$SCRIPT" "$ML_SESSION" --file "$ML_FILE" --doc "$ML_DOC" 2>&1)"; rc=$?
ml_ok=1
for needle in 'GO line one' 'line two' 'line three' 'line four' 'line five'; do
    grep -qF "$needle" "$ML_DOC" || ml_ok=0
    grep -qF "$needle" "$ML_INBOX" 2>/dev/null || ml_ok=0
done
ml_inbox_lines="$(wc -l < "$ML_INBOX" 2>/dev/null | tr -d '[:space:]')"
ml_doc_bullets="$(grep -c 'GO line one' "$ML_DOC")"
if [ "$rc" -eq 0 ] && [ "$ml_ok" -eq 1 ] && [ "$ml_inbox_lines" = "1" ] && [ "$ml_doc_bullets" = "1" ] \
    && grep -qF 'GO line one / line two / line three / line four / line five' "$ML_INBOX" \
    && grep -qF 'GO line one / line two / line three / line four / line five' "$ML_DOC"; then
    pass "a multi-line --file ruling lands whole in one inbox bullet and one doc bullet"
else
    fail "a multi-line --file ruling lands whole (rc=$rc ok=$ml_ok inbox_lines=$ml_inbox_lines doc_bullets=$ml_doc_bullets out='$out')"
fi

mkdir -p "$WORK/fwd/chief-kit"
cp "$HERE/inbox-send.sh" "$WORK/fwd/chief-kit/"
printf '#!/usr/bin/env bash\nprintf "%%s|" "$@"\nexit 77\n' > "$WORK/fwd/inbox-send.sh"
fwd_out="$(bash "$WORK/fwd/chief-kit/inbox-send.sh" chief "a b" --token t)"; fwd_rc=$?
if [ "$fwd_rc:$fwd_out" = "77:chief|a b|--token|t|" ]; then pass "the old path hands every argument and the exit code on"; else fail "the old path hands on (got $fwd_rc:$fwd_out)"; fi

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "SOME FAILED"; exit 1
