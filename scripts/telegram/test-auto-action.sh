#!/usr/bin/env bash
# Smoke / invariant tests for scripts/telegram/auto-action.sh (B2).
#
# auto-action.sh is the privileged half of the remote auto-action surface: the
# trusted bridge invokes it (argv array) to resolve a ticket|path to a resume
# handover and wake the chief's T3 thread. These tests stub the send and thread
# commands (AUTO_ACTION_SEND_CMD, AUTO_ACTION_THREAD_CMD) so nothing is ever sent, and use a
# fixture HANDOVER_DIR so resolution is deterministic.
set -uo pipefail

AA="$(cd "$(dirname "$0")" && pwd)/auto-action.sh"
[ -x "$AA" ] || chmod +x "$AA" 2>/dev/null || true

TMP=$(mktemp -d)
export TMPDIR="$TMP"
trap 'rm -rf "$TMP"' EXIT

assert_rc() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then echo "PASS $label (rc=$actual)"
    else echo "FAIL $label — expected rc=$expected, got rc=$actual"; cat "$TMP/err"; FAILED=$((FAILED + 1)); fi
}
assert_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in *"$needle"*) echo "PASS $label" ;; *) echo "FAIL $label — missing: $needle"; FAILED=$((FAILED + 1)) ;; esac
}
assert_not_contains() {
    local label="$1" needle="$2" haystack="$3"
    case "$haystack" in *"$needle"*) echo "FAIL $label — unexpectedly contains: $needle"; FAILED=$((FAILED + 1)) ;; *) echo "PASS $label" ;; esac
}
FAILED=0

export HANDOVER_DIR="$TMP/handovers"
mkdir -p "$HANDOVER_DIR/yotam/himmel/specs/design"

cat > "$HANDOVER_DIR/yotam/himmel/2026-06-20-acme-777-resume.md" <<'EOF'
---
type: handover
ticket: ACME-777
---
resume me
EOF

cat > "$HANDOVER_DIR/yotam/himmel/specs/design/2026-06-20-acme-888-design.md" <<'EOF'
# design notes
not a resume target
EOF

cat > "$HANDOVER_DIR/yotam/himmel/2026-06-19-acme-999-a.md" <<'EOF'
---
type: handover
---
a
EOF
cat > "$HANDOVER_DIR/yotam/himmel/2026-06-20-acme-999-b.md" <<'EOF'
---
type: handover
---
b
EOF

ARM_STUB="$TMP/send-stub.sh"
cat > "$ARM_STUB" <<'EOF'
#!/usr/bin/env bash
flag=""; [ "$1" != --refuse-settled ] || { flag="$1"; shift; }
case "$2" in */auto-action-msg.*) ;; *) echo "not the message file: $2" >&2; exit 9 ;; esac
{ printf 'thread=%s\nflag=%s\n' "$1" "$flag"; cat "$2"; } > "$ARM_ARGS_FILE"
echo "${ARM_STUB_OUT-sent $1 (chief)}"
exit "${ARM_STUB_RC:-0}"
EOF
THREAD_STUB="$TMP/thread-stub.sh"
cat > "$THREAD_STUB" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$THREAD_ARGS_FILE"
[ -z "${THREAD_NONE:-}" ] || exit 3
if [ -n "${THREAD_BROKEN:-}" ] && [ "${1:-}" = --doc ]; then exit 4; fi
if [ -n "${THREAD_TWO:-}" ] && [ "${1:-}" = --doc ]; then echo "chief-thread: more than one active T3 chief matches" >&2; exit 3; fi
echo thr-chief
EOF
chmod +x "$ARM_STUB" "$THREAD_STUB"
export AUTO_ACTION_SEND_CMD="bash $ARM_STUB" AUTO_ACTION_THREAD_CMD="bash $THREAD_STUB"
export ARM_ARGS_FILE="$TMP/arm-args" THREAD_ARGS_FILE="$TMP/thread-args"

run() { ARM_STUB_RC="${ARM_STUB_RC:-0}" bash "$AA" "$@" 2>"$TMP/err"; }

out=$(run bogus-op ACME-777 smart); rc=$?
assert_rc "T1 unknown op" 2 "$rc"

out=$(run arm-resume ACME-777 nope); rc=$?
assert_rc "T2 bad time" 1 "$rc"
out=$(run arm-resume ACME-777 25:00); rc=$?
assert_rc "T2b bad HH:MM" 1 "$rc"

out=$(run arm-resume ACME-777 smart); rc=$?
assert_rc "T3 ticket resolves (case-insensitive)" 0 "$rc"
assert_contains "T3 echoes resolved basename" "resolved=2026-06-20-acme-777-resume.md" "$out"
args=$(cat "$ARM_ARGS_FILE" 2>/dev/null)
assert_contains "T3 the wake names the resolved handover" "2026-06-20-acme-777-resume.md" "$args"
assert_contains "T3 the wake goes to the chief thread" "thread=thr-chief" "$args"
assert_contains "T3 a settled thread is refused by the send" "flag=--refuse-settled" "$args"
assert_contains "T3 the thread is looked up by the handover doc" "--doc" "$(cat "$THREAD_ARGS_FILE")"
assert_not_contains "T3 nothing is scheduled" "--long-gap" "$args"

out=$(run arm-resume ACME-888 smart); rc=$?
assert_rc "T4 specs/ excluded → no handover" 3 "$rc"

out=$(run arm-resume ACME-999 smart); rc=$?
assert_rc "T5 ambiguous" 4 "$rc"
assert_contains "T5 lists a candidate" "acme-999" "$(cat "$TMP/err")"

out=$(run arm-resume ACME-000 smart); rc=$?
assert_rc "T6 no match" 3 "$rc"

out=$(run arm-resume "$HANDOVER_DIR/nope.md" smart); rc=$?
assert_rc "T7 non-existent path" 3 "$rc"

OUTSIDE="$TMP/outside.md"; echo "x" > "$OUTSIDE"
out=$(run arm-resume "$OUTSIDE" smart); rc=$?
assert_rc "T8 path outside handover_root rejected" 3 "$rc"

INSIDE="$HANDOVER_DIR/yotam/himmel/2026-06-20-acme-777-resume.md"
out=$(run arm-resume "$INSIDE" smart); rc=$?
assert_rc "T9 valid in-root path arms" 0 "$rc"
rm -f "$ARM_ARGS_FILE"
out=$(run arm-resume "$INSIDE" 02:00); rc=$?
assert_rc "T9b a clock time is refused" 1 "$rc"
assert_contains "T9c in a plain sentence" "cannot wait for 02:00" "$(cat "$TMP/err")"
assert_not_contains "T9d and nothing is sent" "thread=" "$(cat "$ARM_ARGS_FILE" 2>/dev/null)"

out=$(ARM_STUB_OUT="ALREADY_SENT thr-chief (chief)" run arm-resume ACME-777 smart); rc=$?
assert_rc "T10 an already-sent wake maps to rc 5" 5 "$rc"
out=$(THREAD_NONE=1 run arm-resume ACME-777 smart); rc=$?
assert_rc "T10b no registered chief thread maps to rc 6" 6 "$rc"
: > "$ARM_ARGS_FILE"
out=$(THREAD_TWO=1 run arm-resume ACME-777 smart); rc=$?
assert_rc "T10c two chiefs for one handover map to rc 6" 6 "$rc"
assert_not_contains "T10d and the primary chief is not sent it instead" "thread=" "$(cat "$ARM_ARGS_FILE" 2>/dev/null)"

: > "$ARM_ARGS_FILE"
out=$(THREAD_BROKEN=1 run arm-resume ACME-777 smart); rc=$?
assert_rc "T10g an unreadable registry maps to rc 6" 6 "$rc"
assert_not_contains "T10h and the primary chief is not sent it" "thread=" "$(cat "$ARM_ARGS_FILE" 2>/dev/null)"
out=$(ARM_STUB_OUT="" run arm-resume ACME-777 smart); rc=$?
assert_rc "T10e a silent success of the sender is not reported as sent" 6 "$rc"
out=$(ARM_STUB_RC=137 ARM_STUB_OUT="" run arm-resume ACME-777 smart); rc=$?
assert_contains "T10f a killed sender reads may have been sent" "may have been sent" "$(cat "$TMP/err")"

out=$(ARM_STUB_RC=2 run arm-resume ACME-777 smart); rc=$?
assert_rc "T11 send failure maps to rc 6" 6 "$rc"

out=$(ARM_STUB_RC=9 run arm-resume ACME-777 smart); rc=$?
assert_rc "T11b any other send failure maps to rc 6" 6 "$rc"
out=$(ARM_STUB_RC=6 run arm-resume ACME-777 smart); rc=$?
assert_rc "T11c a settled thread maps to rc 6" 6 "$rc"
assert_contains "T11d and says so" "settled; nothing sent" "$(cat "$TMP/err")"
out=$(ARM_STUB_RC=1 ARM_STUB_OUT="WRITE_STATE: unknown" run arm-resume ACME-777 smart); rc=$?
assert_contains "T11e an unknown outcome is not called a failure to send" "may have been sent" "$(cat "$TMP/err")"

MERGE_STUB="$TMP/merge-stub.sh"
cat > "$MERGE_STUB" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$MERGE_ARGS_FILE"
echo "merge-public-on-green: [stub] pr=$1 sha=$2 rc=${MERGE_STUB_RC:-0}"
exit "${MERGE_STUB_RC:-0}"
EOF
chmod +x "$MERGE_STUB"
export AUTO_ACTION_MERGE_PUBLIC_CMD="bash $MERGE_STUB"
export MERGE_ARGS_FILE="$TMP/merge-args"

runmp() { MERGE_STUB_RC="${MERGE_STUB_RC:-0}" bash "$AA" "$@" 2>"$TMP/err"; }

out=$(runmp merge-public 123 abcdef123456); rc=$?
assert_rc "T12 merge-public recognized, stub rc 0 passes through" 0 "$rc"
assert_contains "T12 stub invoked with pr + sha positional args" "pr=123 sha=abcdef123456" "$out"
args=$(cat "$MERGE_ARGS_FILE" 2>/dev/null)
assert_contains "T12 merge chokepoint got the PR number" "123" "$args"
assert_contains "T12 merge chokepoint got the SHA" "abcdef123456" "$args"

rm -f "$MERGE_ARGS_FILE"
out=$(runmp merge-public abc abcdef123456); rc=$?
assert_rc "T13 non-numeric PR → exit 1" 1 "$rc"
if [ -f "$MERGE_ARGS_FILE" ]; then
    echo "FAIL T13 — merge chokepoint was invoked despite a bad PR number"; FAILED=$((FAILED + 1))
else
    echo "PASS T13 chokepoint not invoked on bad PR"
fi

rm -f "$MERGE_ARGS_FILE"
out=$(runmp merge-public 123 abc12); rc=$?
assert_rc "T14a SHA too short → exit 1" 1 "$rc"
out=$(runmp merge-public 123 not-a-sha); rc=$?
assert_rc "T14b non-hex SHA → exit 1" 1 "$rc"
if [ -f "$MERGE_ARGS_FILE" ]; then
    echo "FAIL T14 — merge chokepoint was invoked despite a bad SHA"; FAILED=$((FAILED + 1))
else
    echo "PASS T14 chokepoint not invoked on bad SHA"
fi

rm -f "$MERGE_ARGS_FILE"
SHA40="0123456789abcdef0123456789abcdef01234567"
out=$(runmp merge-public 123 "$SHA40"); rc=$?
assert_rc "T15 full 40-char SHA accepted" 0 "$rc"

rm -f "$MERGE_ARGS_FILE"
out=$(MERGE_STUB_RC=16 runmp merge-public 123 abcdef123456); rc=$?
assert_rc "T16 chokepoint rc 16 (not-green) relayed verbatim" 16 "$rc"
out=$(MERGE_STUB_RC=15 runmp merge-public 123 abcdef123456); rc=$?
assert_rc "T16b chokepoint rc 15 (head-moved) relayed verbatim" 15 "$rc"
out=$(MERGE_STUB_RC=19 runmp merge-public 123 abcdef123456); rc=$?
assert_rc "T16c chokepoint rc 19 (CLAUDECODE self-refusal) relayed verbatim" 19 "$rc"

out=$(run launch-bypass-worker "$INSIDE" UNKNOWN_OK); rc=$?
assert_rc "retired launch rejects unknown bypass variable" 19 "$rc"
out=$(run launch-bypass-worker "$OUTSIDE" HIMMEL_HOOK_INTEGRITY_BYPASS_OK); rc=$?
assert_rc "retired launch rejects outside doc" 19 "$rc"
out=$(run launch-bypass-worker "$HANDOVER_DIR/yotam/himmel/../himmel/2026-06-20-acme-777-resume.md" HIMMEL_HOOK_INTEGRITY_BYPASS_OK); rc=$?
assert_rc "retired launch rejects dot-dot even within root" 19 "$rc"
out=$(run cr-grant-delta 123 abcdef123456); rc=$?
assert_rc "reset requires full SHA" 1 "$rc"

export USER_SLUG=yotam
LAUNCH_STUB="$TMP/launch-stub.sh"
cat > "$LAUNCH_STUB" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$LAUNCH_ARGS_FILE"
printf '%s|%s|%s\n' "${HIMMEL_HOOK_INTEGRITY_BYPASS_OK:-}" "${TELEGRAM_BOT_TOKEN:-}" "${TELEGRAM_OWN_POLLER:-}" > "$LAUNCH_ENV_FILE"
[ -f "$5" ] || exit 8
exit "${LAUNCH_STUB_RC:-0}"
EOF
export AUTO_ACTION_LAUNCH_CMD="bash $LAUNCH_STUB"
export LAUNCH_ARGS_FILE="$TMP/launch-args" LAUNCH_ENV_FILE="$TMP/launch-env"
launch() { (unset CLAUDECODE; run launch-bypass-worker "$1" HIMMEL_HOOK_INTEGRITY_BYPASS_OK); }
out=$(launch "$INSIDE"); rc=$?
assert_rc "legacy-bypass-without-claim-refused" 19 "$rc"
assert_contains "launch gives station migration instructions" "start hook workers at the station" "$(cat "$TMP/err")"
if [ ! -f "$LAUNCH_ARGS_FILE" ] && [ ! -f "$LAUNCH_ENV_FILE" ]; then
    echo "PASS retired launch never invokes launcher or exports bypass"
else
    echo "FAIL retired launch invoked launcher"; FAILED=$((FAILED + 1))
fi
rm -f "$LAUNCH_ARGS_FILE"
out=$(CLAUDECODE=1 run launch-bypass-worker "$INSIDE" HIMMEL_HOOK_INTEGRITY_BYPASS_OK); rc=$?
assert_rc "launch refuses agent authority" 19 "$rc"
[ ! -f "$LAUNCH_ARGS_FILE" ] || FAILED=$((FAILED + 1))

out=$(HANDOVER_DIR="$TMP/no-such-root" launch "$INSIDE"); rc=$?
assert_rc "launch refusal precedes handover_root resolution" 19 "$rc"
assert_not_contains "launch refusal never reaches the resolver" "handover_root unresolved" "$(cat "$TMP/err")"
out=$(CLAUDECODE=1 HANDOVER_DIR="$TMP/no-such-root" run launch-bypass-worker "$INSIDE" HIMMEL_HOOK_INTEGRITY_BYPASS_OK); rc=$?
assert_rc "agent launch refusal precedes handover_root resolution" 19 "$rc"

mkdir -p "$TMP/repo" "$TMP/bin"
git init -q "$TMP/repo"
git -C "$TMP/repo" checkout -qb feat/example
LEDGER_WRITER="$(dirname "$AA")/../cr/ledger-append.sh"
record_review() { (cd "$TMP/repo" || exit; bash "$LEDGER_WRITER" "$@"); }
mkdir -p "$TMP/repo/.git/cr-review-rounds/feat"
printf '4\n' > "$TMP/repo/.git/cr-review-rounds/feat/example.round"
printf 'keep\n' > "$TMP/repo/.git/cr-review-rounds/feat/example.delta"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '{"headRefOid":"%s","headRefName":"%s","isCrossRepository":%s}\n' "${PR_HEAD:-0123456789abcdef0123456789abcdef01234567}" "${PR_BRANCH:-feat/example}" "${PR_FORK:-false}"
EOF
chmod +x "$TMP/bin/gh"
reset_rounds() { (cd "$TMP/repo" || exit; unset CLAUDECODE; PATH="$TMP/bin:$PATH" run cr-grant-delta 123 "$SHA40"); }
out=$(PR_HEAD=ffffffffffffffffffffffffffffffffffffffff reset_rounds); rc=$?
assert_rc "reset refuses stale SHA" 15 "$rc"
assert_contains "stale grant leaves counter" "4" "$(cat "$TMP/repo/.git/cr-review-rounds/feat/example.round")"
git -C "$TMP/repo" config user.name tester
git -C "$TMP/repo" config user.email tester@example.invalid
printf 'before\n' > "$TMP/repo/file"
git -C "$TMP/repo" add file
git -C "$TMP/repo" commit -qm 'test fixture reviewed'
REVIEWED=$(git -C "$TMP/repo" rev-parse HEAD)
printf 'after\n' > "$TMP/repo/file"
git -C "$TMP/repo" commit -qam 'test fixture fixed'
PR_HEAD=$(git -C "$TMP/repo" rev-parse HEAD)
export PR_HEAD
printf '%s\n' "$PR_HEAD" > "$TMP/repo/.git/cr-review-rounds/feat/example.head"
printf '%s %s fix\n' "$REVIEWED" "$PR_HEAD" > "$TMP/repo/.git/cr-review-rounds/feat/example.delta"
printf 'keep-verdicts\n' > "$TMP/repo/.git/cr-review-rounds/feat/example.verdicts"
grant_delta() { (cd "$TMP/repo" || exit; unset CLAUDECODE; PATH="$TMP/bin:$PATH" run cr-grant-delta 123 "$REVIEWED"); }
out=$(grant_delta); rc=$?
assert_rc "grant refuses unreviewed ancestor" 4 "$rc"
record_review avail --branch feat/example --head "$REVIEWED" --model codex --status ok
record_review finding --branch feat/example --head "$REVIEWED" --model codex --id f1 --severity imp --file file --line 1 --verdict fixed
out=$(grant_delta); rc=$?
assert_rc "grant refuses an unspent pending delta" 4 "$rc"
record_review avail --branch feat/example --head "$PR_HEAD" --model codex --status ok
out=$(grant_delta); rc=$?
assert_rc "grant restores reviewed ancestor and removes spent delta" 0 "$rc"
assert_contains "grant reports backups" "backup=" "$out"
assert_contains "grant keeps round counter" "4" "$(cat "$TMP/repo/.git/cr-review-rounds/feat/example.round")"
assert_contains "grant keeps consumed verdicts" "keep-verdicts" "$(cat "$TMP/repo/.git/cr-review-rounds/feat/example.verdicts")"
assert_contains "grant sets reviewed head" "$REVIEWED" "$(cat "$TMP/repo/.git/cr-review-rounds/feat/example.head")"
[ ! -e "$TMP/repo/.git/cr-review-rounds/feat/example.delta" ] || FAILED=$((FAILED + 1))
for backup in "$TMP/repo/.git/cr-review-rounds/feat/example.head."*; do
    assert_contains "head backup preserves previous head" "$PR_HEAD" "$(cat "$backup")"
done
for backup in "$TMP/repo/.git/cr-review-rounds/feat/example.delta."*; do
    assert_contains "delta backup preserves spent pair" "$REVIEWED $PR_HEAD fix" "$(cat "$backup")"
done
out=$(PR_FORK=true grant_delta); rc=$?
assert_rc "grant refuses fork PR" 13 "$rc"
out=$(PR_BRANCH=feat/missing grant_delta); rc=$?
assert_rc "grant refuses branch without round state" 3 "$rc"
out=$(PR_BRANCH=../escape grant_delta); rc=$?
assert_rc "grant rejects unsafe branch" 1 "$rc"
out=$(CLAUDECODE=1 run cr-grant-delta 123 "$REVIEWED"); rc=$?
assert_rc "grant refuses agent authority" 19 "$rc"
record_review amend --branch feat/example --head "$REVIEWED" --id f1 --set verdict=disproved --set reason_code=wrong --reason 'negative test fixture'
out=$(grant_delta); rc=$?
assert_rc "grant refuses finding later disproved" 4 "$rc"
cat > "$TMP/repo/.git/cr-critic-scores.jsonl" <<EOF
{"kind":"avail","branch":"feat/example","head":"$REVIEWED","model":"codex","status":"ok"}
{"kind":"finding","branch":"feat/example","head":"$REVIEWED","model":"codex","finding_id":"legacy-1","verdict":"fixed"}
{"kind":"amend","branch":"","target_head":"$REVIEWED","finding_id":"legacy-1","set":{"verdict":"disproved"}}
EOF
out=$(grant_delta); rc=$?
assert_rc "grant honors historical branchless disproval" 4 "$rc"
SHORT_REVIEWED=$(printf '%s' "$REVIEWED" | cut -c1-12)
cat > "$TMP/repo/.git/cr-critic-scores.jsonl" <<EOF
{"kind":"avail","branch":"feat/example","head":"$SHORT_REVIEWED","model":"codex","status":"ok"}
{"kind":"finding","branch":"feat/example","head":"$SHORT_REVIEWED","model":"codex","finding_id":"short-1","verdict":"fixed"}
EOF
out=$(grant_delta); rc=$?
assert_rc "grant refuses a short-prefix ledger head as review" 4 "$rc"
SHORT_PR_HEAD=$(printf '%s' "$PR_HEAD" | cut -c1-12)
printf '%s %s fix\n' "$REVIEWED" "$PR_HEAD" > "$TMP/repo/.git/cr-review-rounds/feat/example.delta"
cat > "$TMP/repo/.git/cr-critic-scores.jsonl" <<EOF
{"kind":"avail","branch":"feat/example","head":"$REVIEWED","model":"codex","status":"ok"}
{"kind":"finding","branch":"feat/example","head":"$REVIEWED","model":"codex","finding_id":"short-2","verdict":"fixed"}
{"kind":"avail","branch":"feat/example","head":"$SHORT_PR_HEAD","model":"codex","status":"ok"}
EOF
out=$(grant_delta); rc=$?
assert_rc "grant refuses a short-prefix ledger head as the spent delta review" 4 "$rc"
rm -f "$TMP/repo/.git/cr-review-rounds/feat/example.delta"
cat > "$TMP/repo/.git/cr-critic-scores.jsonl" <<EOF
{"kind":"avail","branch":"feat/example","head":"$REVIEWED","model":"codex","status":"ok"}
{"kind":"finding","branch":"feat/example","head":"$REVIEWED","model":"codex","finding_id":"local-1","verdict":"fixed"}
EOF
git -C "$TMP/repo" branch feat/same "$REVIEWED" || { echo "FAIL 13148 fixture: feat/same"; FAILED=$((FAILED + 1)); }
git -C "$TMP/repo" branch feat/side "$(git -C "$TMP/repo" commit-tree -m side "$REVIEWED^{tree}")" || { echo "FAIL 13148 fixture: feat/side"; FAILED=$((FAILED + 1)); }
out=$(PR_HEAD="$REVIEWED" PR_BRANCH=feat/same grant_delta); rc=$?
assert_rc "13148 grant refuses a reviewed PR head with no local work on top" 15 "$rc"
out=$(PR_HEAD="$REVIEWED" PR_BRANCH=feat/side grant_delta); rc=$?
assert_rc "13148 grant refuses a reviewed PR head the local tip does not descend from" 15 "$rc"
out=$(PR_HEAD="$REVIEWED" PR_BRANCH=feat/nolocal grant_delta); rc=$?
assert_rc "13148 grant refuses a reviewed PR head with no local branch" 15 "$rc"
out=$(PR_HEAD="$REVIEWED" CLAUDECODE=1 run cr-grant-delta 123 "$REVIEWED"); rc=$?
assert_rc "13148 grant at a local-descendant tip still refuses agent authority" 19 "$rc"
printf '%s\n' "$PR_HEAD" > "$TMP/repo/.git/cr-review-rounds/feat/example.head"
out=$(PR_HEAD="$REVIEWED" grant_delta); rc=$?
assert_rc "13148 grant accepts the reviewed PR head when the unpushed local tip descends from it" 0 "$rc"
assert_contains "13148 grant sets the reviewed PR head as .head" "$REVIEWED" "$(cat "$TMP/repo/.git/cr-review-rounds/feat/example.head")"
rm "$TMP/repo/.git/cr-review-rounds/feat/example.head"
ln -s "$OUTSIDE" "$TMP/repo/.git/cr-review-rounds/feat/example.head"
out=$(grant_delta); rc=$?
assert_rc "grant rejects symlinked state" 3 "$rc"
assert_contains "grant leaves symlink target untouched" "x" "$(cat "$OUTSIDE")"

echo "----"
if [ "$FAILED" -eq 0 ]; then echo "ALL PASS"; else echo "$FAILED FAILED"; exit 1; fi
