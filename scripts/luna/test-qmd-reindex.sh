#!/usr/bin/env bash
# Unit tests for scripts/luna/qmd-reindex.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/qmd-reindex.sh"

PASS=0
FAIL=0
TMP_ROOT=""

# shellcheck disable=SC2329,SC2317
cleanup() {
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then
        rm -rf "$TMP_ROOT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
assert_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grep -qF -- "$needle" <<<"$haystack"; then pass "$name"; else fail "$name" "missing: $needle"; fi
}
assert_not_contains() {
    local name="$1" needle="$2" haystack="$3"
    if grep -qF -- "$needle" <<<"$haystack"; then fail "$name" "unexpected: $needle"; else pass "$name"; fi
}
assert_rc() {
    local name="$1" want="$2" got="$3"
    if [ "$got" = "$want" ]; then pass "$name"; else fail "$name" "expected rc=$want, got rc=$got"; fi
}
summary() {
    echo
    echo "===================================="
    echo "test summary: $PASS passed, $FAIL failed"
    echo "===================================="
    [ "$FAIL" -gt 0 ] && exit 1 || exit 0
}

TMP_ROOT=$(mktemp -d)
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)
STATE="$TMP_ROOT/state"
mkdir -p "$STATE"

FAKE_QMD="$TMP_ROOT/qmd"
cat >"$FAKE_QMD" <<FAKE
#!/bin/sh
STATE="$STATE"
FAKE
cat >>"$FAKE_QMD" <<'FAKE'
printf '%s\n' "$*" >> "$STATE/calls"
[ "${1:-}" != "--index" ] || shift 2
case "${1:-}" in
    update)
        if [ -e "$STATE/fail-update" ]; then
            echo "qmd: update exploded" >&2
            if [ -s "$STATE/fail-update" ]; then exit "$(cat "$STATE/fail-update")"; fi
            exit 7
        fi
        if [ -e "$STATE/slow-update" ]; then
            if [ -s "$STATE/slow-update" ]; then echo "SQLiteError: database is locked (errno 5, SQLITE_BUSY)" >&2; fi
            sleep 60
        fi
        if [ -e "$STATE/busy-update" ]; then
            want=$(cat "$STATE/busy-update")
            n=$(grep -c '^update' "$STATE/calls" 2>/dev/null || :)
            [ -n "$n" ] || n=0
            if [ "$want" -lt 0 ] || [ "$n" -le "$want" ]; then
                echo "SQLiteError: database is locked (errno 5, SQLITE_BUSY)" >&2
                exit 1
            fi
        fi
        if [ -e "$STATE/slow-recount" ] && grep -q '^embed' "$STATE/calls"; then sleep 60; fi
        if [ -e "$STATE/fail-recount" ] && grep -q '^embed' "$STATE/calls"; then
            echo "33515 unique hashes need vectors"
            exit 1
        fi
        echo "Indexed: 45 new, 22 updated, 14119 unchanged, 20 removed"
        echo "4 collections updated."
        if [ -e "$STATE/hash-count" ]; then
            echo "33515 unique hashes need vectors"
        fi
        ;;
    embed)
        # Records that the request would carry a provider key (never its value).
        if [ -n "${QMD_OPENAI_API_KEY:-}" ]; then echo key >> "$STATE/embed-key"; else echo nokey >> "$STATE/embed-key"; fi
        echo "${QMD_OPENAI_API_KEY:-}" >> "$STATE/embed-keyval"
        # `grep -c` PRINTS "0" and exits 1 when there are no matches, so a
        # `|| echo 0` fallback would emit a SECOND zero and make n="0\n0" —
        # which then blows up the numeric tests below with "integer expression
        # expected". Swallow grep's status instead, and floor an empty result
        # (file absent) to 0.
        n=$(grep -c '^embed' "$STATE/calls" 2>/dev/null || :)
        [ -n "$n" ] || n=0
        if [ -e "$STATE/busy" ] || { [ -e "$STATE/busy-verify" ] && [ "$n" -ge 2 ]; } || { [ -e "$STATE/busy-once" ] && [ "$n" -eq 1 ]; }; then
            echo "Another embed process is already running" >&2
            if [ -e "$STATE/busy-nonzero" ]; then exit 1; fi
            exit 0
        fi
        if [ -e "$STATE/fail-embed" ] && [ "$n" -eq 1 ]; then
            echo "qmd: embed exploded" >&2
            exit 9
        fi
        if [ -e "$STATE/fail-verify" ] && [ "$n" -ge 2 ]; then
            echo "qmd: verify embed exploded" >&2
            exit 9
        fi
        if [ -e "$STATE/tail-once" ] && [ "$n" -eq 2 ]; then
            echo "Embedded 6 chunks from 2 documents in 2s"
            exit 0
        fi
        if [ -e "$STATE/backlog" ] && [ "$n" -le "$(cat "$STATE/backlog")" ]; then
            echo "Embedded 100 chunks from 20 documents in 5s"
            exit 0
        fi
        if [ -e "$STATE/busy-slow-once" ] && [ "$n" -eq 1 ]; then
            sleep 3
            echo "Another embed process is already running" >&2
            exit 0
        fi
        if [ -e "$STATE/slow-embed" ]; then
            echo "Embedded 10 chunks from 2 documents in 1s"
            sleep 60
            exit 0
        fi
        if [ -e "$STATE/provider-503" ]; then
            # The fork's per-attempt log line, then the real end-of-session text
            # (src/cli/qmd.ts) of a session in which every chunk failed.
            i=0
            while [ "$i" -lt 3 ]; do echo "embed: request failed status=503 provider=DeepInfra" >&2; i=$((i+1)); done
            echo "✓ Done! Embedded 0 chunks from 3 documents in 30m 0s"
            echo "⚠ 30 chunks still failed after retries"
            exit 0
        fi
        if [ -e "$STATE/no-progress" ]; then
            echo "✓ Done! Embedded 0 chunks from 3 documents in 4s"
            exit 0
        fi
        if [ -e "$STATE/incomplete" ]; then
            echo "Embedded 100 chunks from 20 documents in 5s"
            exit 0
        fi
        # A future qmd release that REWORDS its no-op line. Note
        # what this says: the index IS complete, just phrased differently. The
        # runner must not report it as "INCOMPLETE" — that diagnosis would be
        # wrong, and wrong nightly.
        if [ -e "$STATE/reworded" ] && [ "$n" -ge 2 ]; then
            echo "Nothing to embed: every content hash is up to date."
            exit 0
        fi
        if [ -e "$STATE/did-work" ] && [ "$n" -eq 1 ]; then
            echo "Embedded 457 chunks from 81 documents in 22s"
            exit 0
        fi
        if [ -e "$STATE/tiered" ]; then echo "All eligible content hashes already have embeddings."; exit 0; fi
        if [ -e "$STATE/tiered-zero" ]; then echo "0 eligible hashes need vectors"; exit 0; fi
        if [ -e "$STATE/tiered-pending" ]; then echo "10 eligible hashes need vectors"; exit 0; fi
        echo "All content hashes already have embeddings."
        ;;
    cleanup)
        if [ -e "$STATE/fail-cleanup" ]; then
            echo "qmd: cleanup exploded" >&2
            exit 9
        fi
        echo "Cleaned up 10618 orphaned embedding chunks"
        ;;
    status)
        if [ -e "$STATE/fail-status" ]; then exit 1; fi
        files=5
        if [ -e "$STATE/files" ]; then files=$(cat "$STATE/files"); fi
        case "$files" in none) total=0 ;; odd|part) total=650 ;; *) total=$files ;; esac
        printf 'Documents\n  Total:    %s files indexed\n\n' "$total"
        if [ "$files" = none ] || [ "$files" = odd ]; then exit 0; fi
        if [ "$files" = part ]; then printf 'Collections\n  notes (qmd://notes/)\n    Files:    ?\n  docs (qmd://docs/)\n    Files:    7 (updated 1h ago)\n'; exit 0; fi
        printf 'Collections\n  notes (qmd://notes/)\n    Pattern:  **/*.md\n    Files:    %s (updated 1h ago)\n' "$files"
        ;;
    *)
        echo "qmd-fake: unsupported argv: $*" >&2
        exit 64
        ;;
esac
FAKE
chmod +x "$FAKE_QMD"

reset_state() {
    rm -f "${STATE:?}"/* 2>/dev/null || true
    : > "$STATE/calls"
}

calls() { cat "$STATE/calls" 2>/dev/null || true; }

PATH_NOQMD=""
_oldifs=$IFS; IFS=:
for _d in $PATH; do
    [ -n "$_d" ] || continue
    if [ -x "$_d/qmd" ]; then continue; fi
    PATH_NOQMD="${PATH_NOQMD:+$PATH_NOQMD:}$_d"
done
IFS=$_oldifs

export HOME="$TMP_ROOT/home"
mkdir -p "$HOME"
export BUN_INSTALL="$TMP_ROOT/bun-none"
unset QMD_CONFIG_DIR XDG_CONFIG_HOME XDG_CACHE_HOME INDEX_PATH QMD_EMBED_MODEL HIMMEL_QMD_EMBED_USAGE QMD_OPENAI_BASE_URL
export QMD_REINDEX_KEY_USAGE_CMD=/bin/false

echo "TEST: --help exits 0 and documents the exit codes"
rc=0; out=$(bash "$SCRIPT" --help 2>&1) || rc=$?
assert_rc "--help rc 0" 0 "$rc"
assert_contains "--help documents --qmd-bin" "--qmd-bin" "$out"
assert_contains "--help documents the incomplete-embed code" "5 embed incomplete" "$out"

echo "TEST: unknown arg exits 1"
rc=0; out=$(bash "$SCRIPT" --nope 2>&1) || rc=$?
assert_rc "unknown arg rc 1" 1 "$rc"
assert_contains "unknown arg names the offender" "unknown arg: --nope" "$out"

echo "TEST: --qmd-bin with no operand exits 1 with a message (not a silent set -e death)"
rc=0; out=$(bash "$SCRIPT" --qmd-bin 2>&1) || rc=$?
assert_rc "trailing --qmd-bin rc 1" 1 "$rc"
assert_contains "trailing --qmd-bin explains itself" "requires an absolute path operand" "$out"

echo "TEST: --qmd-bin swallowing the NEXT FLAG is refused"
rc=0; out=$(bash "$SCRIPT" --qmd-bin --dry-run 2>&1) || rc=$?
assert_rc "--qmd-bin --dry-run rc 1" 1 "$rc"
assert_contains "flag-as-operand explains itself" "requires an absolute path operand" "$out"

echo "TEST: an EXPLICITLY EMPTY --qmd-bin operand is refused (not silently PATH-resolved)"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "" 2>&1) || rc=$?
assert_rc "empty --qmd-bin operand rc 1" 1 "$rc"
assert_contains "empty operand explains itself" "requires an absolute path operand" "$out"
rc=0; out=$(bash "$SCRIPT" --qmd-bin= 2>&1) || rc=$?
assert_rc "empty --qmd-bin=VALUE rc 1" 1 "$rc"

echo "TEST: qmd not found (absent from PATH, no --qmd-bin) exits 2"
rc=0; out=$(env PATH="$PATH_NOQMD" bash "$SCRIPT" 2>&1) || rc=$?
assert_rc "missing qmd rc 2" 2 "$rc"
assert_contains "missing-qmd error is actionable" "no usable qmd found" "$out"

echo "TEST: --qmd-bin pointing at a non-existent file exits 2"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$TMP_ROOT/no-such-qmd" 2>&1) || rc=$?
assert_rc "bad --qmd-bin rc 2" 2 "$rc"
assert_contains "bad --qmd-bin says not executable" "is not an executable file" "$out"

echo "TEST: a RELATIVE --qmd-bin is refused (rc 2)"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "./qmd" 2>&1) || rc=$?
assert_rc "relative --qmd-bin rc 2" 2 "$rc"
assert_contains "relative --qmd-bin explains why" "non-absolute path" "$out"

echo "TEST: --qmd-bin=VALUE form is accepted"
reset_state
rc=0; out=$(bash "$SCRIPT" "--qmd-bin=$FAKE_QMD" --dry-run 2>&1) || rc=$?
assert_rc "--qmd-bin=VALUE rc 0" 0 "$rc"
assert_contains "--qmd-bin=VALUE resolves the fake" "$FAKE_QMD" "$out"

echo "TEST: --dry-run prints the plan and invokes qmd zero times"
reset_state
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --dry-run 2>&1) || rc=$?
assert_rc "dry-run rc 0" 0 "$rc"
assert_contains "dry-run previews update" "would run: $FAKE_QMD update" "$out"
assert_contains "dry-run previews embed" "would run: $FAKE_QMD embed" "$out"
assert_contains "dry-run previews the completeness assert" "completeness assert" "$out"
if [ ! -s "$STATE/calls" ]; then
    pass "dry-run invoked qmd zero times"
else
    fail "dry-run invoked qmd" "$(calls)"
fi

echo "TEST: happy path runs update, then embed, then the verify embed"
reset_state
touch "$STATE/did-work"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "happy path rc 0" 0 "$rc"
assert_contains "reports success" "index refreshed, all content hashes embedded" "$out"
assert_contains "step 1 labelled" "[1/3] qmd update" "$out"
assert_contains "step 2 labelled" "[2/3] qmd embed" "$out"
assert_contains "step 3 labelled" "[3/3] verifying embed completeness" "$out"
got_calls=$(calls | tr '\n' ',')
if [ "$got_calls" = "update,embed,embed,status,cleanup," ]; then
    pass "call sequence is update -> embed -> embed(verify) -> status -> cleanup"
else
    fail "wrong call sequence" "got: $got_calls"
fi

echo "TEST: --no-cleanup (incremental) runs update + embed + verify and skips cleanup"
reset_state
touch "$STATE/did-work"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --no-cleanup 2>&1) || rc=$?
assert_rc "--no-cleanup rc 0" 0 "$rc"
assert_contains "--no-cleanup still reports success" "index refreshed, all content hashes embedded" "$out"
got_calls=$(calls | tr '\n' ',')
if [ "$got_calls" = "update,embed,embed,status," ]; then
    pass "--no-cleanup call sequence is update -> embed -> embed(verify) -> status, no cleanup"
else
    fail "--no-cleanup call sequence" "got: $got_calls"
fi

echo "TEST: --update-collection updates one collection, embeds bare, leaves the stamp and state alone, skips cleanup"
reset_state
touch "$STATE/did-work"
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
mkdir -p "$HOME/.cache/qmd"
printf 'old-stamp\n' > "$HOME/.cache/qmd/refresh-stamp"
printf 'rc=0\nsummary=old\n' > "$HOME/.cache/qmd/reindex-state"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --update-collection himmel 2>&1) || rc=$?
assert_rc "--update-collection rc 0" 0 "$rc"
got_calls=$(calls | tr '\n' ',')
if [ "$got_calls" = "update -c himmel,embed,embed," ]; then
    pass "--update-collection call sequence is update -c himmel -> embed -> embed(verify), no cleanup"
else
    fail "--update-collection call sequence" "got: $got_calls"
fi
assert_contains "--update-collection keeps an earlier stamp byte for byte" "old-stamp" "$(cat "$HOME/.cache/qmd/refresh-stamp" 2>/dev/null || true)"
assert_contains "--update-collection keeps an earlier reindex-state" "summary=old" "$(cat "$HOME/.cache/qmd/reindex-state" 2>/dev/null || true)"
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
reset_state
touch "$STATE/did-work"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --update-collection himmel 2>&1) || rc=$?
assert_rc "--update-collection with no earlier stamp rc 0" 0 "$rc"
if [ ! -e "$HOME/.cache/qmd/refresh-stamp" ] && [ ! -e "$HOME/.cache/qmd/reindex-state" ]; then
    pass "--update-collection writes no stamp and no reindex-state"
else
    fail "--update-collection writes no stamp and no reindex-state" "$(ls "$HOME/.cache/qmd" 2>/dev/null)"
fi

echo "TEST: --update-collection fails the embed like a full run (rc 4) and refuses a bad name"
reset_state
touch "$STATE/fail-embed"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --update-collection himmel 2>&1) || rc=$?
assert_rc "--update-collection embed failure rc 4" 4 "$rc"
reset_state
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --update-collection "-x" 2>&1) || rc=$?
assert_rc "--update-collection with a flag-shaped name rc 1" 1 "$rc"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --update-collection 2>&1) || rc=$?
assert_rc "--update-collection with no operand rc 1" 1 "$rc"
reset_state
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --update-collection himmel --dry-run 2>&1) || rc=$?
assert_contains "--update-collection dry-run previews the scoped update" "would run: $FAKE_QMD update -c himmel" "$out"

echo "TEST: a successful reindex writes a refresh stamp"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/did-work"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "stamp-write happy path rc 0" 0 "$rc"
STAMP="$HOME/.cache/qmd/refresh-stamp"
if [ -f "$STAMP" ]; then
    pass "refresh stamp written on verified success"
else
    fail "refresh stamp written on verified success" "no file at $STAMP"
fi
stamp_line=$(cat "$STAMP" 2>/dev/null || true)
stamp_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z [0-9]+$'
if [[ $stamp_line =~ $stamp_re ]]; then
    pass "refresh stamp shape is ISO-8601 UTC + epoch"
else
    fail "refresh stamp shape is ISO-8601 UTC + epoch" "got: $stamp_line"
fi

echo "TEST: happy path passes NO -c flag (all collections is the default scope)"
assert_not_contains "no -c narrowing on any call" "-c " "$(calls)"

echo "TEST: an already-complete index (no embedding work) still succeeds"
reset_state
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "no-op embed rc 0" 0 "$rc"
assert_contains "still reports success" "index refreshed" "$out"

echo "TEST: qmd resolved from PATH when --qmd-bin is omitted"
reset_state
touch "$STATE/did-work"
rc=0; out=$(env PATH="$TMP_ROOT:$PATH" bash "$SCRIPT" 2>&1) || rc=$?
assert_rc "PATH-resolved qmd rc 0" 0 "$rc"
assert_contains "banner names the resolved qmd" "$FAKE_QMD" "$out"

echo "TEST: the bun-served install WINS over a PATH qmd, pinned as two tokens"
reset_state
touch "$STATE/did-work"
BUN_FIX="$TMP_ROOT/bunfix"
BUN_JS="$BUN_FIX/install/global/node_modules/@tobilu/qmd/dist/cli/qmd.js"
mkdir -p "$(dirname "$BUN_JS")" "$TMP_ROOT/bunbin"
printf 'stub\n' > "$BUN_JS"
cat >"$TMP_ROOT/bunbin/bun" <<BUNFAKE
#!/bin/sh
STATE="$STATE"
BUNFAKE
cat >>"$TMP_ROOT/bunbin/bun" <<'BUNFAKE'
js="$1"; shift
printf 'bun-js:%s %s\n' "$js" "$*" >> "$STATE/calls"
case "${1:-}" in
    update) echo "Indexed: 1 new" ;;
    embed)  echo "All content hashes already have embeddings" ;;
esac
exit 0
BUNFAKE
chmod +x "$TMP_ROOT/bunbin/bun"
BUNBIN_PATH="$TMP_ROOT/bunbin"
TMP_ROOT_PATH="$TMP_ROOT"
rc=0; out=$(env BUN_INSTALL="$BUN_FIX" PATH="$BUNBIN_PATH:$TMP_ROOT_PATH:$PATH_NOQMD" \
    bash "$SCRIPT" 2>&1) || rc=$?
assert_rc "bun-served resolution rc 0" 0 "$rc"
assert_contains "banner names the two-token bun invocation" "$BUN_JS" "$out"
assert_contains "bun was invoked with the js path first" "bun-js:$BUN_JS update" "$(calls)"
assert_not_contains "the PATH qmd was NOT what ran" "$FAKE_QMD" "$(calls)"

echo "TEST: 'qmd update' failure exits 3 and never embeds"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/fail-update"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "update failure rc 3" 3 "$rc"
assert_contains "update failure is explicit" "'qmd update' failed" "$out"
assert_contains "update failure surfaces qmd stderr" "update exploded" "$out"
assert_not_contains "no embed attempted after a failed update" "embed" "$(calls)"
if [ ! -e "$HOME/.cache/qmd/refresh-stamp" ]; then
    pass "failed update writes no refresh stamp"
else
    fail "failed update writes no refresh stamp" "stamp exists after a failed update"
fi

echo "TEST: 'qmd update' SQLITE_BUSY that clears within the wait is retried, not failed"
reset_state
echo 2 > "$STATE/busy-update"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=5 QMD_REINDEX_BUSY_RETRY_SECS=0 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "transient update lock rc 0" 0 "$rc"
assert_contains "transient update lock says it is waiting" "index busy" "$out"
got_calls=$(calls | tr '\n' ',')
if [ "$got_calls" = "update,update,update,embed,embed,status,cleanup," ]; then pass "transient update lock retries update only"; else fail "transient update lock retries update only" "$got_calls"; fi

echo "TEST: 'qmd update' SQLITE_BUSY held past the wait exits the classified busy code 75, loudly"
reset_state
echo -1 > "$STATE/busy-update"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=1 QMD_REINDEX_BUSY_RETRY_SECS=1 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "persistent update lock rc 75" 75 "$rc"
assert_contains "persistent update lock says the index is busy, not failed" "index BUSY" "$out"
assert_not_contains "persistent update lock is not reported as a failed update" "'qmd update' failed" "$out"
assert_contains "persistent update lock names the lock" "index still busy after" "$out"
assert_not_contains "no embed attempted while the index stays locked" "embed" "$(calls)"

echo "TEST: a 0 s retry step still naps, so a held lock is not hammered back to back"
reset_state
echo -1 > "$STATE/busy-update"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=2 QMD_REINDEX_BUSY_RETRY_SECS=0 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "0 s retry under a held lock ends rc 75" 75 "$rc"
assert_contains "0 s retry naps 1 s" "retrying in 1s" "$out"
update_calls=$(calls | grep -c '^update$' || true)
if [ "$update_calls" -le 3 ]; then pass "0 s retry makes at most 3 update attempts in a 2 s bound"; else fail "0 s retry makes at most 3 update attempts in a 2 s bound" "$update_calls attempts"; fi

echo "TEST: the busy log names each lock holder by pid AND command, not a bare pid"
reset_state
mkdir -p "$HOME/.cache/qmd"
: > "$HOME/.cache/qmd/index.sqlite"
holder_cmd="$TMP_ROOT/qmd-holder-probe"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\nexec 9< "$1"\nsleep 30\n' > "$holder_cmd"
chmod +x "$holder_cmd"
"$holder_cmd" "$HOME/.cache/qmd/index.sqlite" &
holder_pid=$!
sleep 1
echo -1 > "$STATE/busy-update"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=1 QMD_REINDEX_BUSY_RETRY_SECS=1 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
pkill -P "$holder_pid" 2>/dev/null || true
kill "$holder_pid" 2>/dev/null || true
wait "$holder_pid" 2>/dev/null || true
rm -f "$HOME/.cache/qmd/index.sqlite"
assert_rc "named-holder case rc 75" 75 "$rc"
assert_contains "busy line names the holder pid" "$holder_pid (" "$out"
assert_contains "busy line names the holder command" "qmd-holder-probe" "$out"

echo "TEST: the busy log names the process holding the WAL write lock, apart from mere openers"
if [ -r /proc/locks ] && command -v python3 >/dev/null 2>&1; then
    reset_state
    mkdir -p "$HOME/.cache/qmd"
    : > "$HOME/.cache/qmd/index.sqlite"
    : > "$HOME/.cache/qmd/index.sqlite-shm"
    reader_cmd="$TMP_ROOT/qmd-opener-probe"
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\nexec 9< "$1"\nsleep 30\n' > "$reader_cmd"
    chmod +x "$reader_cmd"
    "$reader_cmd" "$HOME/.cache/qmd/index.sqlite" &
    reader_pid=$!
    python3 -I -c 'import fcntl, sys, time; f = open(sys.argv[1], "r+b"); fcntl.lockf(f, fcntl.LOCK_EX, 1, 120, 0); print("locked", flush=True); time.sleep(30)' "$HOME/.cache/qmd/index.sqlite-shm" > "$TMP_ROOT/locker.out" &
    locker_pid=$!
    for _ in 1 2 3 4 5 6 7 8 9 10; do grep -q locked "$TMP_ROOT/locker.out" 2>/dev/null && break; sleep 0.5; done
    echo -1 > "$STATE/busy-update"
    rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=1 QMD_REINDEX_BUSY_RETRY_SECS=1 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    pkill -P "$reader_pid" 2>/dev/null || true
    kill "$reader_pid" "$locker_pid" 2>/dev/null || true
    wait "$reader_pid" "$locker_pid" 2>/dev/null || true
    rm -f "$HOME/.cache/qmd/index.sqlite" "$HOME/.cache/qmd/index.sqlite-shm"
    assert_rc "write-lock-holder case rc 75" 75 "$rc"
    assert_contains "busy line names the write-lock holder pid" "write-lock holder: pid $locker_pid (" "$out"
    assert_not_contains "a mere opener is not named the write-lock holder" "write-lock holder: pid $reader_pid" "$out"
else
    pass "write-lock holder case skipped: no /proc/locks or python3"
fi

echo "TEST: a non-BUSY 'qmd update' failure is not retried"
reset_state
touch "$STATE/fail-update"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=5 QMD_REINDEX_BUSY_RETRY_SECS=0 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "non-busy update failure rc 3" 3 "$rc"
got_calls=$(calls | tr '\n' ',')
if [ "$got_calls" = "update," ]; then pass "non-busy update failure runs update once"; else fail "non-busy update failure runs update once" "$got_calls"; fi
assert_not_contains "a non-busy update failure is not reported busy" "index BUSY" "$out"
reset_state
echo 75 > "$STATE/fail-update"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=5 QMD_REINDEX_BUSY_RETRY_SECS=0 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "a non-busy update failure with qmd's own rc 75 still exits 3" 3 "$rc"

echo "TEST: an update cut by the qmd deadline fails rc 3 with a line naming the deadline"
reset_state
touch "$STATE/slow-update"
rc=0; out=$(QMD_TIMEOUT_SECS=2 QMD_KILL_GRACE_SECS=1 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "deadline-cut update rc 3" 3 "$rc"
assert_contains "deadline-cut update names the deadline" "cut by the 2s deadline (QMD_TIMEOUT_SECS)" "$out"
assert_not_contains "deadline-cut update is not reported busy" "index BUSY" "$out"
assert_not_contains "no embed attempted after a deadline-cut update" "embed" "$(calls)"
reset_state
echo busy > "$STATE/slow-update"
rc=0; out=$(QMD_TIMEOUT_SECS=2 QMD_KILL_GRACE_SECS=1 QMD_REINDEX_BUSY_WAIT_SECS=1 QMD_REINDEX_BUSY_RETRY_SECS=0 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "deadline-cut update that printed SQLITE_BUSY rc 3, never busy 75" 3 "$rc"
assert_contains "deadline-cut busy update names the deadline" "cut by the 2s deadline (QMD_TIMEOUT_SECS)" "$out"
update_calls=$(calls | grep -c '^update$' || true)
if [ "$update_calls" -eq 1 ]; then pass "deadline-cut busy update is not retried"; else fail "deadline-cut busy update is not retried" "$update_calls attempts"; fi

echo "TEST: a non-numeric or negative wait/retry value falls back to the default instead of looping"
reset_state
echo 1 > "$STATE/busy-update"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=abc QMD_REINDEX_BUSY_RETRY_SECS=0 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "bad wait value still finishes" 0 "$rc"
assert_contains "bad wait value is called out" "ignoring invalid seconds value 'abc'" "$out"
reset_state
echo 1 > "$STATE/busy-update"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=2 QMD_REINDEX_BUSY_RETRY_SECS=-5 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "bad retry value still finishes" 0 "$rc"
assert_contains "bad retry value is called out" "ignoring invalid seconds value '-5'" "$out"
reset_state
echo 1 > "$STATE/busy-update"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=18446744073709551616 QMD_REINDEX_BUSY_RETRY_SECS=0 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "out-of-range wait value still finishes" 0 "$rc"
assert_contains "out-of-range wait value is called out" "ignoring invalid seconds value '18446744073709551616'" "$out"

echo "TEST: a leading-zero retry value is decimal, not octal"
reset_state
echo 1 > "$STATE/busy-update"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=5 QMD_REINDEX_BUSY_RETRY_SECS=08 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "08 retry is accepted" 0 "$rc"
assert_contains "08 retry waits" "retrying in" "$out"
assert_not_contains "08 retry is not parsed as octal" "value too great" "$out"

echo "TEST: one sleep never overshoots the wait bound"
reset_state
echo -1 > "$STATE/busy-update"
start=$SECONDS
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=1 QMD_REINDEX_BUSY_RETRY_SECS=30 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "short bound ends rc 75" 75 "$rc"
if [ $((SECONDS - start)) -le 5 ]; then pass "30s retry under a 1s bound ends within 5s"; else fail "30s retry under a 1s bound ends within 5s" "took $((SECONDS - start))s"; fi

echo "TEST: the hash-count relabel still applies to an update that succeeds after a retry"
reset_state
echo 1 > "$STATE/busy-update"
touch "$STATE/hash-count"
rc=0; out=$(QMD_REINDEX_BUSY_WAIT_SECS=5 QMD_REINDEX_BUSY_RETRY_SECS=0 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "retry plus hash count rc 0" 0 "$rc"
assert_contains "retried update output is relabelled" "not a pending chunk count" "$out"

echo "TEST: 'qmd embed' failure exits 4 and says vectors are stale"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/fail-embed"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "embed failure rc 4" 4 "$rc"
assert_contains "embed failure names the half-state" "lex index is fresh but vectors are NOT" "$out"
if [ ! -e "$HOME/.cache/qmd/refresh-stamp" ]; then
    pass "failed embed writes no refresh stamp"
else
    fail "failed embed writes no refresh stamp" "stamp exists after a failed embed"
fi

echo "TEST: a PRE-EXISTING stamp is invalidated when this run mutates the index but fails before verified-complete ([codex-1])"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
mkdir -p "$HOME/.cache/qmd"
printf '%s %s\n' "2020-01-01T00:00:00Z" "1577836800" >"$HOME/.cache/qmd/refresh-stamp"
touch "$STATE/fail-embed"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "embed failure still rc 4 with a pre-existing stamp" 4 "$rc"
if [ ! -e "$HOME/.cache/qmd/refresh-stamp" ]; then
    pass "a failed embed invalidates a pre-existing stamp from an earlier run"
else
    fail "a failed embed invalidates a pre-existing stamp from an earlier run" "the 2020 stamp survived a run that mutated the index and then failed"
fi

echo "TEST: a successful reindex invalidates a stale stamp it fails to overwrite (codex-2)"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
mkdir -p "$HOME/.cache/qmd"
printf '%s %s\n' "2020-01-01T00:00:00Z" "1577836800" >"$HOME/.cache/qmd/refresh-stamp"
FAKE_MV_DIR="$TMP_ROOT/fakemv"
mkdir -p "$FAKE_MV_DIR"
cat >"$FAKE_MV_DIR/mv" <<'FAKE'
#!/bin/sh
echo "mv: simulated failure installing the refresh stamp" >&2
exit 1
FAKE
chmod +x "$FAKE_MV_DIR/mv"
rc=0; out=$(PATH="$FAKE_MV_DIR:$PATH" bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "reindex still succeeds when the stamp mv fails" 0 "$rc"
assert_contains "the write failure is WARNed, not silent" "refresh stamp" "$out"
old_stamp=$(cat "$HOME/.cache/qmd/refresh-stamp" 2>/dev/null || true)
if [ "$old_stamp" != "2020-01-01T00:00:00Z 1577836800" ]; then
    pass "a successful reindex's failed stamp write does not leave the OLD stamp readable"
else
    fail "a successful reindex's failed stamp write does not leave the OLD stamp readable" "qmd-staleness.sh would read the 2020 stamp as this run's freshness, not fall back to the proxy"
fi

rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
echo "TEST: an INCOMPLETE embed exits 5 (this is the whole point of the periodic reindex)"
reset_state
touch "$STATE/incomplete"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "incomplete embed rc 5" 5 "$rc"
assert_contains "incomplete embed is named as such" "embed INCOMPLETE" "$out"
assert_contains "incomplete embed explains the likely cause" "session" "$out"
assert_contains "incomplete embed offers the manual escape" "embed --timeout 0" "$out"
assert_not_contains "incomplete embed never claims success" "index refreshed, all content hashes embedded" "$out"
if [ ! -e "$HOME/.cache/qmd/refresh-stamp" ]; then
    pass "incomplete embed writes no refresh stamp"
else
    fail "incomplete embed writes no refresh stamp" "stamp exists after an incomplete embed"
fi

echo "TEST: a REWORDED verifier exits 6 (unreadable), NOT 5 (incomplete)"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/reworded"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "reworded verifier rc 6" 6 "$rc"
assert_contains "names the real problem: cannot read the verifier" "UNRECOGNIZED verifier output" "$out"
assert_contains "explicitly denies the stale-index reading" "This is NOT 'the index is stale'" "$out"
assert_contains "surfaces the sentinel it looked for" "All content hashes already have embeddings" "$out"
assert_contains "names the version the sentinels were checked against" "qmd 2.6.3" "$out"
assert_contains "shows what qmd actually printed" "Nothing to embed" "$out"
assert_not_contains "does NOT misreport it as incomplete" "embed INCOMPLETE" "$out"
assert_not_contains "reworded verifier never claims success" "index refreshed, all content hashes embedded" "$out"
if [ ! -e "$HOME/.cache/qmd/refresh-stamp" ]; then
    pass "reworded verifier writes no refresh stamp"
else
    fail "reworded verifier writes no refresh stamp" "stamp exists after a reworded verifier"
fi

echo "TEST: a failing verify pass exits 4 (not silently treated as complete)"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/fail-verify"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "verify failure rc 4" 4 "$rc"
assert_contains "verify failure is explicit" "completeness re-check" "$out"
assert_not_contains "verify failure never claims success" "index refreshed, all content hashes embedded" "$out"
if [ ! -e "$HOME/.cache/qmd/refresh-stamp" ]; then
    pass "failing verify pass writes no refresh stamp"
else
    fail "failing verify pass writes no refresh stamp" "stamp exists after a failing verify pass"
fi

echo "TEST: a small tail after the first verify pass is retried once, then OK"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/tail-once"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "tail-once rc 0" 0 "$rc"
assert_contains "tail-once reports success" "index refreshed, all content hashes embedded" "$out"
got_calls=$(calls | tr '\n' ',')
if [ "$got_calls" = "update,embed,embed,embed,status,cleanup," ]; then
    pass "tail-once call sequence retries the verify embed exactly once"
else
    fail "tail-once call sequence" "got: $got_calls"
fi

echo "TEST: a backlog larger than one session completes across sessions with no operator action"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
echo 3 > "$STATE/backlog"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "multi-session backlog rc 0" 0 "$rc"
assert_contains "multi-session backlog reports success" "index refreshed, all content hashes embedded" "$out"
got_calls=$(calls | tr '\n' ',')
if [ "$got_calls" = "update,embed,embed,embed,embed,status,cleanup," ]; then
    pass "a progressing backlog resumes at once: 3 working sessions then the all-clear"
else
    fail "multi-session backlog call sequence" "got: $got_calls"
fi

echo "TEST: a backlog that never drains stops at the session bound and names the session cap"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/incomplete" "$STATE/hash-count"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "persistent backlog rc 5" 5 "$rc"
assert_not_contains "persistent backlog never claims success" "index refreshed, all content hashes embedded" "$out"
assert_contains "rc 5 names the session cap with the counts" "cause: session cap reached (4 of 4 sessions" "$out"
assert_contains "rc 5 prints the remaining hash count" "remaining: 33515 unique hashes" "$out"
assert_contains "rc 5 says no provider error was seen" "last provider error: none" "$out"
got_calls=$(calls | tr '\n' ',')
if [ "$got_calls" = "update,embed,embed,embed,embed,update," ]; then
    pass "the bound is 4 embed sessions, no cleanup, one recount for the remaining hashes"
else
    fail "persistent backlog call sequence" "got: $got_calls"
fi

echo "TEST: QMD_REINDEX_EMBED_MAX_SESSIONS and QMD_REINDEX_EMBED_MAX_SECS override the bounds"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/incomplete"
rc=0; out=$(QMD_REINDEX_EMBED_MAX_SESSIONS=2 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "sessions override rc 5" 5 "$rc"
assert_contains "sessions override is named in the cause" "cause: session cap reached (2 of 2 sessions" "$out"
reset_state
touch "$STATE/incomplete"
rc=0; out=$(QMD_REINDEX_EMBED_MAX_SECS=0 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "seconds override rc 5" 5 "$rc"
assert_contains "seconds override stops after one session" "cause: session cap reached (1 of 4 sessions," "$out"
assert_contains "seconds override names the 0s limit" "s of 0s used)" "$out"
reset_state
touch "$STATE/incomplete"
rc=0; out=$(QMD_REINDEX_EMBED_MAX_SESSIONS=abc bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_contains "an invalid sessions value warns and uses 4" "ignoring invalid seconds value 'abc'; using 4" "$out"
assert_contains "an invalid sessions value falls back to the default" "(4 of 4 sessions" "$out"

echo "TEST: a pinned provider answering HTTP 503 on every attempt exits 5 naming provider errors and 503"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/provider-503"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "provider outage rc 5" 5 "$rc"
assert_contains "rc 5 names provider errors" "cause: provider errors (HTTP 503)" "$out"
assert_contains "rc 5 prints the last provider error" "last provider error: embed: request failed status=503 provider=DeepInfra" "$out"
assert_not_contains "rc 5 does not blame the session cap" "cause: session cap" "$out"
got_calls=$(calls | tr '\n' ',')
if [ "$got_calls" = "update,embed,embed,update," ]; then
    pass "two sessions without progress stop the loop"
else
    fail "provider outage call sequence" "got: $got_calls"
fi

echo "TEST: two sessions without progress and no error line exit 5 naming no progress"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/no-progress"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "no progress rc 5" 5 "$rc"
assert_contains "rc 5 names no progress" "cause: no progress" "$out"
assert_contains "rc 5 says no provider error was seen" "last provider error: none" "$out"

echo "TEST: rc 5 persists remaining=<n> and last_error=<text> to the reindex state file"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/provider-503" "$STATE/hash-count"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "state file case rc 5" 5 "$rc"
RSTATE="$HOME/.cache/qmd/reindex-state"
if [ -f "$RSTATE" ]; then
    st=$(cat "$RSTATE")
    assert_contains "state file carries rc" "rc=5" "$st"
    assert_contains "state file carries the remaining hash count" "remaining=33515" "$st"
    assert_contains "state file carries the last provider error" "last_error=embed: request failed status=503 provider=DeepInfra" "$st"
else
    fail "rc 5 writes $RSTATE" "no state file"
fi

echo "TEST: rc 5 without a provider error or a recount records remaining=unknown, last_error=none"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/no-progress"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
st=$(cat "$RSTATE" 2>/dev/null || true)
assert_contains "unreadable recount is unknown" "remaining=unknown" "$st"
assert_contains "no provider error is none" "last_error=none" "$st"

echo "TEST: a verified-complete run replaces the state with remaining=0, last_error=none"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
mkdir -p "$HOME/.cache/qmd"
printf 'rc=5\nremaining=9\nlast_error=old\n' > "$RSTATE"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "complete run rc 0" 0 "$rc"
st=$(cat "$RSTATE" 2>/dev/null || true)
assert_contains "success state is remaining=0" "remaining=0" "$st"
assert_contains "success state is rc=0" "rc=0" "$st"
assert_not_contains "success state drops the old error" "old" "$st"

echo "TEST: a run that fails before the embed leaves no stale state behind"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
mkdir -p "$HOME/.cache/qmd"
printf 'rc=5\nremaining=9\nlast_error=old\n' > "$RSTATE"
touch "$STATE/fail-update"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "update failure rc 3" 3 "$rc"
if [ -e "$RSTATE" ]; then fail "update failure clears the old state" "state file survived"; else pass "update failure clears the old state"; fi

echo "TEST: QMD_REINDEX_EMBED_MAX_SECS cuts a running session at the budget plus the kill grace"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/slow-embed"
t0=$SECONDS
rc=0; out=$(QMD_REINDEX_EMBED_MAX_SECS=2 QMD_KILL_GRACE_SECS=1 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
elapsed=$((SECONDS - t0))
assert_rc "budget-cut session rc 5" 5 "$rc"
assert_contains "budget cut names the time budget" "cause: embed time budget reached" "$out"
if [ "$elapsed" -le 8 ]; then
    pass "the session stopped within budget + grace + slack (${elapsed}s for a 2s budget; the stub sleeps 60s)"
else
    fail "session bounded by the embed budget" "took ${elapsed}s for a 2s budget"
fi

echo "TEST: a session cut when the budget equals the command timeout is still the resumable rc 5"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/slow-embed"
rc=0; out=$(QMD_REINDEX_EMBED_MAX_SECS=2 QMD_TIMEOUT_SECS=2 QMD_KILL_GRACE_SECS=1 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "budget equal to the timeout rc 5" 5 "$rc"
assert_contains "budget equal to the timeout names the time budget" "cause: embed time budget reached" "$out"

echo "TEST: the BUSY retry gets only the embed budget the first attempt left"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/busy-slow-once" "$STATE/slow-embed"
t0=$SECONDS
rc=0; out=$(QMD_REINDEX_EMBED_MAX_SECS=4 QMD_KILL_GRACE_SECS=1 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
elapsed=$((SECONDS - t0))
assert_rc "busy retry past the budget rc 5" 5 "$rc"
if [ "$elapsed" -le 6 ]; then
    pass "the retry was cut at the remaining budget (${elapsed}s for a 4s budget; an uncapped retry would take about 8s)"
else
    fail "busy retry bounded by the remaining budget" "took ${elapsed}s for a 4s budget"
fi

echo "TEST: a recount that fails is discarded, so the remaining count reads as unknown"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/incomplete" "$STATE/fail-recount"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "failed recount rc 5" 5 "$rc"
assert_contains "a failed recount reads as unknown" "remaining: unknown" "$out"
assert_not_contains "a failed recount's partial count is not reported" "33515" "$out"

echo "TEST: the rc 5 recount is bounded by QMD_REINDEX_RECOUNT_SECS and reads as unknown"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/slow-embed" "$STATE/slow-recount"
t0=$SECONDS
rc=0; out=$(QMD_REINDEX_EMBED_MAX_SECS=2 QMD_KILL_GRACE_SECS=1 QMD_REINDEX_RECOUNT_SECS=2 bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
elapsed=$((SECONDS - t0))
assert_rc "slow recount rc 5" 5 "$rc"
assert_contains "a recount cut at its bound reads as unknown" "remaining: unknown" "$out"
if [ "$elapsed" -le 14 ]; then
    pass "the whole run stayed within budget + grace + recount bound + slack (${elapsed}s; the stubs sleep 60s)"
else
    fail "recount bounded" "took ${elapsed}s for a 2s budget and a 2s recount bound"
fi

echo "TEST: a failing qmd cleanup exits 8, distinct from embed (4/5/6) failures"
reset_state
rm -rf "$HOME/.cache/qmd" 2>/dev/null || true
touch "$STATE/fail-cleanup"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "cleanup failure rc 8" 8 "$rc"
assert_contains "cleanup failure has its own log line" "ERR qmd-reindex: 'qmd cleanup' failed" "$out"
assert_not_contains "cleanup failure is not misreported as incomplete embed" "embed INCOMPLETE" "$out"
assert_not_contains "cleanup failure never claims full success" "index refreshed, all content hashes embedded" "$out"
if [ -f "$HOME/.cache/qmd/refresh-stamp" ]; then
    pass "cleanup failure keeps the refresh stamp (vectors ARE complete)"
else
    fail "cleanup failure keeps the refresh stamp (vectors ARE complete)" "no stamp"
fi

for busy_case in busy busy-verify busy-nonzero; do
    echo "TEST: $busy_case exits BUSY with bounded retries and no success stamp"
    reset_state
    rm -rf "$TMP_ROOT/home/.cache/qmd" 2>/dev/null || true
    if [ "$busy_case" = busy-nonzero ]; then touch "$STATE/busy"; fi
    touch "$STATE/$busy_case"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "$busy_case rc 9" 9 "$rc"
    assert_contains "$busy_case named BUSY" "BUSY" "$out"
    assert_not_contains "$busy_case not unrecognized" "UNRECOGNIZED" "$out"
    assert_not_contains "$busy_case never claims success" "index refreshed, all content hashes embedded" "$out"
    got_calls=$(calls | tr '\n' ',')
    want_calls="update,embed,embed,"
    if [ "$busy_case" = busy-verify ]; then want_calls="update,embed,embed,embed,"; fi
    if [ "$got_calls" = "$want_calls" ]; then pass "$busy_case bounded retry, no cleanup"; else fail "$busy_case bounded retry" "$got_calls"; fi
    if [ ! -e "$HOME/.cache/qmd/refresh-stamp" ]; then pass "$busy_case no stamp"; else fail "$busy_case no stamp"; fi
done

echo "TEST: contention that clears on retry is verified before success"
reset_state
touch "$STATE/busy-once"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "transient busy rc 0" 0 "$rc"
assert_contains "transient busy reports success" "index refreshed, all content hashes embedded" "$out"
got_calls=$(calls | tr '\n' ',')
if [ "$got_calls" = "update,embed,embed,embed,status,cleanup," ]; then pass "transient busy still verifies"; else fail "transient busy still verifies" "$got_calls"; fi

echo "TEST: upstream hash count is not presented as pending chunk work"
reset_state
touch "$STATE/hash-count" "$STATE/did-work"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "hash count rc 0" 0 "$rc"
assert_not_contains "hash count does not claim pending vectors" "33515 unique hashes need vectors" "$out"
assert_contains "hash count explicitly disclaims pending chunk count" "not a pending chunk count" "$out"
assert_contains "hash count preserves upstream diagnostic count" "33515 unique hashes" "$out"

echo "TEST: an index embedded with another model exits 7 BEFORE qmd update"
if command -v sqlite3 >/dev/null 2>&1; then
    reset_state
    rm -rf "$HOME/.cache/qmd" "$HOME/.config/qmd" 2>/dev/null || true
    mkdir -p "$HOME/.cache/qmd" "$HOME/.config/qmd"
    sqlite3 "$HOME/.cache/qmd/index.sqlite" "CREATE TABLE content_vectors(hash TEXT, seq INT, model TEXT); INSERT INTO content_vectors VALUES('h',0,'hf:ggml-org/embeddinggemma-300M-GGUF/embeddinggemma-300M-Q8_0.gguf');"
    printf 'models:\n  embed: hf:Qwen/Qwen3-Embedding-0.6B-GGUF/Qwen3-Embedding-0.6B-Q8_0.gguf\n' > "$HOME/.config/qmd/index.yml"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "model mismatch rc 7" 7 "$rc"
    assert_contains "names the mismatch" "MODEL MISMATCH" "$out"
    assert_not_contains "never runs qmd update on a mismatched index" "update" "$(calls)"

    echo "TEST: a matching model passes the precheck"
    reset_state
    printf 'models:\n  embed: hf:ggml-org/embeddinggemma-300M-GGUF/embeddinggemma-300M-Q8_0.gguf\n' > "$HOME/.config/qmd/index.yml"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "matching model rc 0" 0 "$rc"
    assert_not_contains "matching model is not a mismatch" "MODEL MISMATCH" "$out"
    rm -rf "$HOME/.cache/qmd" "$HOME/.config/qmd" 2>/dev/null || true
else
    pass "model precheck skipped: sqlite3 not installed"
fi

echo "TEST: a remote index that still holds active salus documents exits 10 BEFORE qmd update"
if command -v sqlite3 >/dev/null 2>&1 && command -v node >/dev/null 2>&1; then
    reset_state
    rm -rf "$HOME/.cache/qmd" "$HOME/.config/qmd" 2>/dev/null || true
    mkdir -p "$HOME/.cache/qmd" "$HOME/.config/qmd" "$HOME/.himmel/state"
    printf 'QMD_OPENAI_API_KEY=sk-test-fixture\n' > "$HOME/.himmel/state/qmd-daemon.env"
    chmod 600 "$HOME/.himmel/state/qmd-daemon.env"
    sqlite3 "$HOME/.cache/qmd/index.sqlite" "CREATE TABLE content_vectors(hash TEXT, seq INT, model TEXT); CREATE TABLE documents(collection TEXT, active INTEGER); INSERT INTO documents VALUES('himmel',1),('salus',1);"
    printf 'collections:\n  himmel:\n    path: /x\nmodels:\n  embed: openai:qwen/qwen3-embedding-8b\n  openai_base_url: https://openrouter.ai/api/v1\n' > "$HOME/.config/qmd/index.yml"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "salus in a remote index rc 10" 10 "$rc"
    assert_contains "names the denied collection" "salus" "$out"
    assert_not_contains "never runs qmd update or embed" "update" "$(calls)"

    echo "TEST: the same remote index without salus passes the gate"
    reset_state
    sqlite3 "$HOME/.cache/qmd/index.sqlite" "DELETE FROM documents WHERE collection='salus';"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "no salus rc 0" 0 "$rc"
    rm -rf "$HOME/.cache/qmd" "$HOME/.config/qmd" 2>/dev/null || true

    echo "TEST: with XDG_CACHE_HOME set the gate reads the database qmd really opens"
    reset_state
    mkdir -p "$HOME/.config/qmd" "$HOME/xdgcache/qmd"
    sqlite3 "$HOME/xdgcache/qmd/index.sqlite" "CREATE TABLE content_vectors(hash TEXT, seq INT, model TEXT); CREATE TABLE documents(collection TEXT, active INTEGER); INSERT INTO documents VALUES('himmel',1),('salus',1);"
    printf 'collections:\n  himmel:\n    path: /x\nmodels:\n  embed: openai:qwen/qwen3-embedding-8b\n  openai_base_url: https://openrouter.ai/api/v1\n' > "$HOME/.config/qmd/index.yml"
    rc=0; out=$(XDG_CACHE_HOME="$HOME/xdgcache" bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "salus in the XDG database rc 10" 10 "$rc"
    assert_not_contains "never runs qmd update or embed" "update" "$(calls)"
    rm -rf "$HOME/xdgcache" "$HOME/.config/qmd" 2>/dev/null || true
else
    pass "egress gate check skipped: sqlite3 or node not installed"
fi

echo "TEST: an OpenRouter index embeds with the key from the daemon env file"
if command -v node >/dev/null 2>&1; then
    OR_CFG='collections:\n  himmel:\n    path: /x\nmodels:\n  embed: openai:qwen/qwen3-embedding-8b\n  openai_base_url: https://openrouter.ai/api/v1\n'
    rm -rf "$HOME/.cache/qmd" "$HOME/.config/qmd" "$HOME/.himmel" 2>/dev/null || true
    mkdir -p "$HOME/.cache/qmd" "$HOME/.config/qmd" "$HOME/.himmel/state"
    printf '%b' "$OR_CFG" > "$HOME/.config/qmd/index.yml"
    unset QMD_OPENAI_API_KEY QMD_DAEMON_ENV_FILE
    reset_state
    printf 'QMD_OPENAI_API_KEY=sk-test-fixture\n' > "$HOME/.himmel/state/qmd-daemon.env"
    chmod 600 "$HOME/.himmel/state/qmd-daemon.env"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "key from the daemon env file rc 0" 0 "$rc"
    assert_not_contains "every embed call carried a key" "nokey" "$(cat "$STATE/embed-key" 2>/dev/null)"
    assert_contains "the embed ran" "key" "$(cat "$STATE/embed-key" 2>/dev/null)"
    assert_not_contains "the key value is never printed" "sk-test-fixture" "$out"

    echo "TEST: no key anywhere exits 10 BEFORE qmd update and names the env file"
    reset_state
    rm -f "$HOME/.himmel/state/qmd-daemon.env"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "no key rc 10" 10 "$rc"
    assert_contains "names the daemon env file" "qmd-daemon.env" "$out"
    assert_not_contains "never runs qmd update or embed" "update" "$(calls)"

    echo "TEST: a group-readable daemon env file is refused"
    reset_state
    printf 'QMD_OPENAI_API_KEY=sk-test-fixture\n' > "$HOME/.himmel/state/qmd-daemon.env"
    chmod 644 "$HOME/.himmel/state/qmd-daemon.env"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "readable-by-others rc 10" 10 "$rc"
    assert_not_contains "never runs qmd update or embed" "update" "$(calls)"
    assert_not_contains "the key value is never printed" "sk-test-fixture" "$out"

    echo "TEST: the key assignment is hidden from bash -x"
    reset_state
    printf 'QMD_OPENAI_API_KEY=sk-test-fixture\n' > "$HOME/.himmel/state/qmd-daemon.env"
    chmod 600 "$HOME/.himmel/state/qmd-daemon.env"
    rc=0; out=$(bash -x "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "traced run rc 0" 0 "$rc"
    assert_not_contains "the key value never reaches the trace" "sk-test-fixture" "$out"

    echo "TEST: a non-OpenRouter remote config takes the daemon env file key too"
    reset_state
    printf 'collections:\n  himmel:\n    path: /x\nmodels:\n  embed: openai:text-embedding-3-small\n  openai_base_url: http://127.0.0.1:9/v1\n' > "$HOME/.config/qmd/index.yml"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "non-OpenRouter remote rc 0" 0 "$rc"
    assert_not_contains "every embed call carried a key" "nokey" "$(cat "$STATE/embed-key" 2>/dev/null)"

    echo "TEST: an exported session key never replaces the daemon env file key"
    reset_state
    printf '%b' "$OR_CFG" > "$HOME/.config/qmd/index.yml"
    rc=0; out=$(QMD_OPENAI_API_KEY=sk-stale-session bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "stale session key rc 0" 0 "$rc"
    assert_not_contains "the stale session key is not the one embedded with" "sk-stale-session" "$(cat "$STATE/embed-keyval" 2>/dev/null)"
    assert_contains "the daemon env file key is" "sk-test-fixture" "$(cat "$STATE/embed-keyval" 2>/dev/null)"

    echo "TEST: an exported session key does not stand in for a missing env file"
    reset_state
    rm -f "$HOME/.himmel/state/qmd-daemon.env"
    rc=0; out=$(QMD_OPENAI_API_KEY=sk-stale-session bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "session key alone rc 10" 10 "$rc"
    assert_not_contains "never runs qmd update or embed" "update" "$(calls)"
    rm -rf "$HOME/.cache/qmd" "$HOME/.config/qmd" "$HOME/.himmel" 2>/dev/null || true
else
    pass "provider-key check skipped: node not installed"
fi

USAGE_STUB="$TMP_ROOT/usage-stub"
cat >"$USAGE_STUB" <<STUB
#!/bin/sh
STATE="$STATE"
STUB
cat >>"$USAGE_STUB" <<'STUB'
n=$(cat "$STATE/usage-n" 2>/dev/null || echo 0)
n=$((n + 1))
echo "$n" > "$STATE/usage-n"
if [ "$n" -eq 1 ]; then echo 1.5; else echo 1.62; fi
STUB
chmod +x "$USAGE_STUB"
USAGE_FAIL="$TMP_ROOT/usage-fail"
printf '#!/bin/sh\necho "usage: provider unreachable" >&2\nexit 1\n' >"$USAGE_FAIL"
chmod +x "$USAGE_FAIL"
USAGE_BAD="$TMP_ROOT/usage-bad"
printf '#!/bin/sh\necho 01\n' >"$USAGE_BAD"
chmod +x "$USAGE_BAD"

usage_field() {
    python3 -I -c '
import json, sys
path, n, name = sys.argv[1], int(sys.argv[2]), sys.argv[3]
rows = [l for l in open(path, encoding="utf-8").read().splitlines() if l.strip()]
v = json.loads(rows[n - 1]).get(name, "")
print(json.dumps(v) if not isinstance(v, str) else v)
' "$HOME/.himmel/state/qmd-embed-usage.jsonl" "$1" "$2" 2>/dev/null || true
}
usage_rows() { grep -c . "$HOME/.himmel/state/qmd-embed-usage.jsonl" 2>/dev/null || true; }

echo "TEST: usage_row_written - an OpenRouter run appends one row with usage before and after and the chunks embedded"
if command -v node >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    rm -rf "$HOME/.cache/qmd" "$HOME/.config/qmd" "$HOME/.himmel" 2>/dev/null || true
    mkdir -p "$HOME/.cache/qmd" "$HOME/.config/qmd" "$HOME/.himmel/state"
    printf '%b' "$OR_CFG" > "$HOME/.config/qmd/index.yml"
    printf 'QMD_OPENAI_API_KEY=sk-test-fixture\n' > "$HOME/.himmel/state/qmd-daemon.env"
    chmod 600 "$HOME/.himmel/state/qmd-daemon.env"
    reset_state
    : > "$STATE/did-work"
    rc=0; out=$(QMD_REINDEX_KEY_USAGE_CMD="$USAGE_STUB" bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "usage run rc 0" 0 "$rc"
    assert_rc "one row appended" 1 "$(usage_rows)"
    assert_rc "usage_before is the first read" 1.5 "$(usage_field 1 usage_before)"
    assert_rc "usage_after is the second read" 1.62 "$(usage_field 1 usage_after)"
    assert_rc "chunks is the embedded count" 457 "$(usage_field 1 chunks)"
    assert_rc "the row says its bound" "upper, shared key" "$(usage_field 1 bound)"
    assert_rc "envelope v" 1 "$(usage_field 1 v)"
    assert_rc "envelope source" qmd-reindex "$(usage_field 1 source)"
    assert_rc "envelope kind" embed-usage "$(usage_field 1 kind)"
    if [ -n "$(usage_field 1 ts)" ]; then pass "envelope ts present"; else fail "envelope ts present"; fi
    if [ -n "$(usage_field 1 host)" ]; then pass "envelope host present"; else fail "envelope host present"; fi

    echo "TEST: usage_read_failure_keeps_rc - a failed usage read writes unknown and leaves the run's exit at 0"
    reset_state
    rm -f "$HOME/.himmel/state/qmd-embed-usage.jsonl"
    rc=0; out=$(QMD_REINDEX_KEY_USAGE_CMD="$USAGE_FAIL" bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "failed usage read rc 0" 0 "$rc"
    assert_rc "one row appended" 1 "$(usage_rows)"
    assert_rc "usage_before unknown" unknown "$(usage_field 1 usage_before)"
    assert_rc "usage_after unknown" unknown "$(usage_field 1 usage_after)"

    echo "TEST: a reading that is not a JSON number is recorded as unknown"
    reset_state
    rm -f "$HOME/.himmel/state/qmd-embed-usage.jsonl"
    rc=0; out=$(QMD_REINDEX_KEY_USAGE_CMD="$USAGE_BAD" bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "malformed reading rc 0" 0 "$rc"
    assert_rc "usage_before malformed is unknown" unknown "$(usage_field 1 usage_before)"
    assert_rc "usage_after malformed is unknown" unknown "$(usage_field 1 usage_after)"

    echo "TEST: a failing run still writes its row and keeps its own exit code"
    reset_state
    rm -f "$HOME/.himmel/state/qmd-embed-usage.jsonl"
    : > "$STATE/fail-embed"
    rc=0; out=$(QMD_REINDEX_KEY_USAGE_CMD="$USAGE_STUB" bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "embed failure keeps rc 4" 4 "$rc"
    assert_rc "the failed run wrote one row" 1 "$(usage_rows)"

    echo "TEST: key_never_in_row_or_log - the provider key reaches neither the row, the log nor a bash -x trace"
    reset_state
    rm -f "$HOME/.himmel/state/qmd-embed-usage.jsonl"
    rc=0; out=$(QMD_REINDEX_KEY_USAGE_CMD="$USAGE_STUB" bash -x "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "traced usage run rc 0" 0 "$rc"
    assert_not_contains "key not in the log or trace" "sk-test-fixture" "$out"
    assert_not_contains "key not in the row" "sk-test-fixture" "$(cat "$HOME/.himmel/state/qmd-embed-usage.jsonl" 2>/dev/null)"

    echo "TEST: the real curl read puts the key on stdin only and keeps it out of the trace, the log and the row"
    FAKEBIN="$TMP_ROOT/fakebin"
    mkdir -p "$FAKEBIN"
    cat >"$FAKEBIN/curl" <<CURL
#!/bin/sh
STATE="$STATE"
CURL
    cat >>"$FAKEBIN/curl" <<'CURL'
printf '%s\n' "$*" >> "$STATE/curl-argv"
cat >> "$STATE/curl-stdin"
echo '{"data":{"label":"k","usage":1.5,"usage_daily":0.2}}'
CURL
    chmod +x "$FAKEBIN/curl"
    reset_state
    rm -f "$HOME/.himmel/state/qmd-embed-usage.jsonl"
    rc=0; out=$( (unset QMD_REINDEX_KEY_USAGE_CMD; PATH="$FAKEBIN:$PATH" bash -x "$SCRIPT" --qmd-bin "$FAKE_QMD") 2>&1) || rc=$?
    assert_rc "curl-read run rc 0" 0 "$rc"
    assert_rc "usage_before is the curl reading" 1.5 "$(usage_field 1 usage_before)"
    assert_not_contains "key not in the log or trace" "sk-test-fixture" "$out"
    assert_not_contains "key not in curl's argv" "sk-test-fixture" "$(cat "$STATE/curl-argv" 2>/dev/null)"
    assert_not_contains "key not in the row" "sk-test-fixture" "$(cat "$HOME/.himmel/state/qmd-embed-usage.jsonl" 2>/dev/null)"
    assert_contains "key is on curl's stdin" "Bearer sk-test-fixture" "$(cat "$STATE/curl-stdin" 2>/dev/null)"

    echo "TEST: the key goes to OpenRouter only when the effective base URL is OpenRouter"
    OTHER_CFG='collections:\n  himmel:\n    path: /x\n# was https://openrouter.ai/api/v1\nmodels:\n  embed: openai:text-embedding-3-small\n  openai_base_url: http://127.0.0.1:9/v1\n'
    printf '%b' "$OTHER_CFG" > "$HOME/.config/qmd/index.yml"
    reset_state
    rm -f "$HOME/.himmel/state/qmd-embed-usage.jsonl"
    rc=0; out=$( (unset QMD_REINDEX_KEY_USAGE_CMD; PATH="$FAKEBIN:$PATH" bash "$SCRIPT" --qmd-bin "$FAKE_QMD") 2>&1) || rc=$?
    assert_rc "another service's config naming openrouter in a comment rc 0" 0 "$rc"
    assert_rc "no curl call for another base URL" "" "$(cat "$STATE/curl-argv" 2>/dev/null)"
    assert_rc "usage unknown for another base URL" unknown "$(usage_field 1 usage_before)"

    usage_curl_run() {
        printf '%b' "$1" > "$HOME/.config/qmd/index.yml"
        reset_state
        rm -f "$HOME/.himmel/state/qmd-embed-usage.jsonl"
        rc=0; out=$( (unset QMD_REINDEX_KEY_USAGE_CMD; PATH="$FAKEBIN:$PATH" bash "$SCRIPT" --qmd-bin "$FAKE_QMD") 2>&1) || rc=$?
    }
    CFG_HEAD='collections:\n  himmel:\n    path: /x\n'
    CFG_MODELS='models:\n  embed: openai:qwen/qwen3-embedding-8b\n'

    echo "TEST: an openai_base_url outside models: sends no curl call"
    usage_curl_run "${CFG_HEAD}other:\n  openai_base_url: https://openrouter.ai/api/v1\n${CFG_MODELS}  openai_base_url: http://127.0.0.1:9/v1\n"
    assert_rc "outside-models openrouter URL rc 0" 0 "$rc"
    assert_rc "no curl call when the models: URL is another" "" "$(cat "$STATE/curl-argv" 2>/dev/null)"
    assert_rc "usage unknown when the models: URL is another" unknown "$(usage_field 1 usage_before)"

    echo "TEST: the last openai_base_url under models: wins, as the gate reads it"
    usage_curl_run "${CFG_HEAD}${CFG_MODELS}  openai_base_url: https://openrouter.ai/api/v1\n  openai_base_url: http://127.0.0.1:9/v1\n"
    assert_rc "a later other URL rc 0" 0 "$rc"
    assert_rc "no curl call when the last URL is another" "" "$(cat "$STATE/curl-argv" 2>/dev/null)"

    echo "TEST: a quoted key under models: is read as the gate reads it"
    usage_curl_run "${CFG_HEAD}${CFG_MODELS}  openai_base_url: http://127.0.0.1:9/v1\n  \"openai_base_url\": \"https://openrouter.ai/api/v1\"\n"
    assert_rc "a later quoted openrouter URL rc 0" 0 "$rc"
    assert_rc "usage read when the last (quoted) URL is openrouter" 1.5 "$(usage_field 1 usage_before)"

    echo "TEST: an uppercase OpenRouter host is OpenRouter"
    usage_curl_run "${CFG_HEAD}${CFG_MODELS}  openai_base_url: https://OpenRouter.AI/api/v1\n"
    assert_rc "uppercase host rc 0" 0 "$rc"
    assert_rc "usage read for an uppercase host" 1.5 "$(usage_field 1 usage_before)"

    echo "TEST: the usage curl ignores the user's curl config (-q first)"
    usage_curl_run "$OR_CFG"
    assert_rc "curl run rc 0" 0 "$rc"
    case "$(head -n 1 "$STATE/curl-argv" 2>/dev/null)" in
        "-q "*) pass "curl argv starts with -q" ;;
        *) fail "curl argv starts with -q" "argv: $(head -n 1 "$STATE/curl-argv" 2>/dev/null)" ;;
    esac

    echo "TEST: a trailing-dot OpenRouter host is refused by the gate and sends no curl call"
    usage_curl_run "${CFG_HEAD}${CFG_MODELS}  openai_base_url: https://openrouter.ai./api/v1\n"
    assert_rc "trailing-dot host rc 10" 10 "$rc"
    assert_rc "no curl call for a trailing-dot host" "" "$(cat "$STATE/curl-argv" 2>/dev/null)"

    echo "TEST: a form-feed line inside models: does not end the section (the gate reads the later URL)"
    usage_curl_run "${CFG_HEAD}${CFG_MODELS}  openai_base_url: https://openrouter.ai/api/v1\n\f\n  openai_base_url: http://127.0.0.1:9/v1\n"
    assert_rc "form-feed config rc 0" 0 "$rc"
    assert_rc "no curl call when the gate resolves another" "" "$(cat "$STATE/curl-argv" 2>/dev/null)"

    echo "TEST: a BOM before models: is stripped, so an inherited openrouter URL does not override the config's URL"
    printf '\xef\xbb\xbfmodels:\n  embed: openai:qwen/qwen3-embedding-8b\n  openai_base_url: http://127.0.0.1:9/v1\ncollections:\n  himmel:\n    path: /x\n' > "$HOME/.config/qmd/index.yml"
    reset_state
    rm -f "$HOME/.himmel/state/qmd-embed-usage.jsonl"
    rc=0; out=$( (unset QMD_REINDEX_KEY_USAGE_CMD; QMD_OPENAI_BASE_URL=https://openrouter.ai/api/v1 PATH="$FAKEBIN:$PATH" bash "$SCRIPT" --qmd-bin "$FAKE_QMD") 2>&1) || rc=$?
    assert_rc "BOM config rc 0" 0 "$rc"
    assert_rc "no curl call when the gate resolves another" "" "$(cat "$STATE/curl-argv" 2>/dev/null)"

    echo "TEST: a local-model run writes no usage row"
    rm -rf "$HOME/.cache/qmd" "$HOME/.config/qmd" "$HOME/.himmel" 2>/dev/null || true
    reset_state
    rc=0; out=$(QMD_REINDEX_KEY_USAGE_CMD="$USAGE_STUB" bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
    assert_rc "local run rc 0" 0 "$rc"
    if [ ! -e "$HOME/.himmel/state/qmd-embed-usage.jsonl" ]; then pass "no ledger on a local-model run"; else fail "no ledger on a local-model run"; fi
    rm -rf "$HOME/.cache/qmd" "$HOME/.config/qmd" "$HOME/.himmel" 2>/dev/null || true
else
    pass "usage-row checks skipped: node or python3 not installed"
fi

echo "TEST: --index salus runs the same steps against the named index"
reset_state
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --index salus 2>&1) || rc=$?
assert_rc "--index salus rc 0" 0 "$rc"
assert_contains "update names the salus index" "--index salus update" "$(calls)"
assert_contains "embed names the salus index" "--index salus embed" "$(calls)"
assert_contains "cleanup names the salus index" "--index salus cleanup" "$(calls)"
assert_contains "the log shows --index salus" "--index salus" "$out"
assert_contains "the refresh stamp lands next to salus.sqlite" "salus.refresh-stamp" "$(ls "$HOME/.cache/qmd" 2>/dev/null)"
assert_not_contains "the default index stamp is left alone" "refresh-stamp" "$(find "$HOME/.cache/qmd" -name '*refresh-stamp' ! -name 'salus.*' 2>/dev/null)"
rm -rf "$HOME/.cache/qmd"

echo "TEST: the default run never passes --index"
reset_state
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_not_contains "no --index on a default run" "--index" "$(calls)"
rm -rf "$HOME/.cache/qmd"

echo "TEST: --dry-run --index salus prints the salus commands and runs nothing"
reset_state
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --index salus --dry-run 2>&1) || rc=$?
assert_rc "dry-run rc 0" 0 "$rc"
assert_contains "dry-run names --index salus" "--index salus update" "$out"
assert_eq_empty() { if [ -z "$2" ]; then pass "$1"; else fail "$1" "unexpected calls: $2"; fi; }
assert_eq_empty "dry-run invokes nothing" "$(cat "$STATE/calls")"

echo "TEST: --index rejects a missing or path-shaped name"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --index 2>&1) || rc=$?
assert_rc "--index with no operand rc 1" 1 "$rc"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --index ../evil 2>&1) || rc=$?
assert_rc "--index ../evil rc 1" 1 "$rc"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --index= 2>&1) || rc=$?
assert_rc "--index= with an empty name rc 1, never the default index" 1 "$rc"

echo "TEST: tiered eligible-hash completeness is verified complete and stamps the named index"
for flag in tiered tiered-zero; do
    reset_state; : > "$STATE/$flag"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --index gmail 2>&1) || rc=$?
    assert_rc "$flag sentinel rc 0" 0 "$rc"
    assert_contains "$flag writes the gmail refresh stamp" "gmail.refresh-stamp" "$(ls "$HOME/.cache/qmd" 2>/dev/null)"
    assert_contains "$flag writes the gmail reindex state" "gmail.reindex-state" "$(ls "$HOME/.cache/qmd" 2>/dev/null)"
    rm -rf "$HOME/.cache/qmd"
done

echo "TEST: eligible hashes still pending is not complete (rc 5, no stamp)"
reset_state; : > "$STATE/tiered-pending"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --index gmail 2>&1) || rc=$?
assert_rc "pending eligible hashes rc 5" 5 "$rc"
assert_contains "pending eligible hashes named" "eligible hashes still need vectors" "$out"
assert_not_contains "no gmail stamp" "gmail.refresh-stamp" "$(ls "$HOME/.cache/qmd" 2>/dev/null)"
rm -rf "$HOME/.cache/qmd"

echo "TEST: an active maintenance marker refuses rc 10 before any qmd call and keeps the existing stamp"
for kind in lock beside; do
    reset_state
    mkdir -p "$HOME/.cache/qmd"
    printf 'old-stamp\n' >"$HOME/.cache/qmd/gmail.refresh-stamp"
    printf 'old-state\n' >"$HOME/.cache/qmd/gmail.reindex-state"
    if [ "$kind" = lock ]; then : >"$HOME/.cache/qmd/.maintenance.lock.marker"; else : >"$HOME/.cache/qmd/.maintenance.marker"; fi
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --index gmail 2>&1) || rc=$?
    assert_rc "$kind marker rc 10" 10 "$rc"
    assert_contains "$kind marker is named" "maintenance active" "$out"
    assert_eq_empty "$kind marker: qmd never invoked" "$(calls)"
    assert_contains "$kind marker: stamp kept" "old-stamp" "$(cat "$HOME/.cache/qmd/gmail.refresh-stamp")"
    assert_contains "$kind marker: state kept" "old-state" "$(cat "$HOME/.cache/qmd/gmail.reindex-state")"
    rm -rf "$HOME/.cache/qmd"
done

echo "TEST: a symlinked index DB is refused by the marker beside its canonical path"
reset_state
mkdir -p "$HOME/.cache/qmd" "$TMP_ROOT/real"
: >"$TMP_ROOT/real/gmail.sqlite"; : >"$TMP_ROOT/real/.maintenance.marker"
ln -s "$TMP_ROOT/real/gmail.sqlite" "$HOME/.cache/qmd/gmail.sqlite"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --index gmail 2>&1) || rc=$?
assert_rc "canonical-path marker rc 10" 10 "$rc"
assert_eq_empty "canonical-path marker: qmd never invoked" "$(calls)"
rm -rf "$HOME/.cache/qmd" "$TMP_ROOT/real"

echo "TEST: the off switch stops the index refresh and its embedding"
reset_state
: >"$TMP_ROOT/qmd-off"
rc=0; out=$(QMD_DAEMON_OFF_FLAG="$TMP_ROOT/qmd-off" bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "switched off rc 10, so no caller takes it for a refresh" 10 "$rc"
assert_eq_empty "switched off: qmd never invoked" "$(calls)"

echo "TEST: a remote model in the env is refused rc 10 for gmail and salus before any qmd call"
for ix in gmail salus; do
    reset_state
    rc=0; out=$(QMD_EMBED_MODEL='OpenAI:qwen/qwen3-embedding-8b' bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --index "$ix" 2>&1) || rc=$?
    assert_rc "$ix remote env model rc 10" 10 "$rc"
    assert_eq_empty "$ix remote env model: qmd never invoked" "$(calls)"
done
rm -rf "$HOME/.cache/qmd"

echo "TEST: a collection that loses most of its documents is reported until it is accepted or back"
SHRUNK="$HOME/.cache/qmd/index.shrunk"
mkdir -p "$HOME/.cache/qmd"
sized() {
    local files="$1"; shift
    reset_state
    printf '%s\n' "$files" >"$STATE/files"
    rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" "$@" 2>&1) || rc=$?
}
sized 1195
assert_not_contains "a normal size is silent" "at the last count" "$out"
sized 4
assert_rc "a shrunken collection leaves the refresh successful" 0 "$rc"
assert_contains "1195 to 4 is reported with both numbers" '"notes" had 1195 documents and 4 at the last count' "$out"
assert_contains "the report names the accept command" "qmd-reindex.sh --accept-sizes" "$out"
assert_contains "the shrunken collection is kept for search and doctor" $'notes\t1195\t4' "$(cat "$SHRUNK" 2>/dev/null || true)"
sized 4 --no-cleanup
assert_contains "the next run still reports it" '"notes" had 1195 documents and 4 at the last count' "$out"
sized 4 --accept-sizes
assert_rc "--accept-sizes rc 0" 0 "$rc"
assert_rc "--accept-sizes only reads the counts" "status" "$(calls)"
sized 4
assert_not_contains "an accepted drop is silent" "at the last count" "$out"
sized 700
sized 100
sized 650
assert_rc "documents that are back end the report" "0:0" "$rc:$(wc -c <"$SHRUNK" 2>/dev/null | tr -d ' ')"
sized part
assert_not_contains "a count that cannot be read is not reported as zero" "at the last count" "$out"
sized none
assert_contains "a collection that is gone is reported" '"notes" had 650 documents and 0 at the last count' "$out"
sized odd --accept-sizes
assert_rc "documents without a readable collection are never accepted" 6 "$rc"
sized part --accept-sizes
assert_rc "one collection with an unreadable count: nothing is accepted" 6 "$rc"
sized part
assert_contains "a warning stands while the count cannot be read" '"notes" had 650 documents and 0 at the last count' "$out"
sized none
assert_contains "it is still reported by the next run" '"notes" had 650 documents and 0 at the last count' "$out"
sized none --accept-sizes
sized none
assert_not_contains "a collection let go on purpose is silent" "at the last count" "$out"
reset_state; : >"$STATE/fail-status"
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --accept-sizes 2>&1) || rc=$?
assert_rc "unreadable counts are never accepted" 6 "$rc"
rm -rf "$HOME/.cache/qmd"

echo "TEST: the daily refresh replaces stale skill entries before updating and tolerates a failed rebuild"
skills="$TMP_ROOT/skill list"
plugin="$HOME/.claude/plugins/cache/fixture/plug"
commands="$plugin/2/commands"
mkdir -p "$HOME/.config/qmd" "$plugin/1/commands" "$commands" "$skills"
twin="$HOME/.claude/plugins/cache/fixture/twin/1"
mkdir -p "$twin/commands"
printf 'twin command\n' >"$twin/commands/new.md"
installed() { printf '{"version":2,"plugins":{"plug@fixture":[{"installPath":"%s"},{"installPath":"%s"}],"twin@fixture":[{"installPath":"%s"}]}}\n' "$plugin/$1" "$plugin/$1" "$twin" >"$HOME/.claude/plugins/installed_plugins.json"; }
installed 1
printf 'collections:\n  skills:\n    path: "%s"\n    pattern: "**/*.md"\n' "$skills" >"$HOME/.config/qmd/index.yml"
printf 'old command\n' >"$plugin/1/commands/old.md"
assert_contains "an install path the registry repeats is read once" "would scan + write 2 items" \
    "$(cd "$TMP_ROOT" && bash "$SCRIPT_DIR/../skill-index/build-skill-index.sh" --dry-run)"
printf 'keep this note\n' >"$skills/note.md"
(cd "$TMP_ROOT" && bash "$SCRIPT_DIR/../skill-index/build-skill-index.sh" --out "$skills" >/dev/null)
installed 2
printf 'new command\n' >"$commands/new.md"

reset_state
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" --no-cleanup 2>&1) || rc=$?
assert_rc "incremental refresh rc" 0 "$rc"
if [ -f "$skills/plug_old.md" ] && [ ! -e "$skills/plug_new.md" ]; then
    pass "incremental refresh skips the skills rebuild"
else
    fail "incremental refresh skips the skills rebuild"
fi

reset_state
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "daily refresh rc" 0 "$rc"
case "$out" in
    *"build-skill-index: wrote "*"qmd-reindex: [1/3] qmd update"*) pass "skills rebuilt before qmd update" ;;
    *) fail "skills rebuilt before qmd update" ;;
esac
assert_contains "new command in the configured skill list, under its plugin's name" "name: plug:new" "$(cat "$skills/plug_new.md" 2>/dev/null || true)"
assert_contains "a plugin of the same marketplace keeps its own command of that name" "twin command" "$(cat "$skills/twin_new.md" 2>/dev/null || true)"
if [ -e "$skills/plug_old.md" ]; then fail "stale command removed"; else pass "stale command removed"; fi
assert_contains "unrelated note kept" "keep this note" "$(cat "$skills/note.md" 2>/dev/null || true)"

printf 'unrelated text\n' >"$skills/plug_blocked.md"
printf 'another command\n' >"$commands/blocked.md"
reset_state
rc=0; out=$(bash "$SCRIPT" --qmd-bin "$FAKE_QMD" 2>&1) || rc=$?
assert_rc "failed skills rebuild leaves the reindex successful" 0 "$rc"
assert_contains "failed skills rebuild warns" "WARN qmd-reindex: skill index rebuild failed" "$out"
assert_contains "qmd still updated" "update" "$(calls)"
assert_contains "the conflicting file was kept" "unrelated text" "$(cat "$skills/plug_blocked.md")"

rm -f "$skills/plug_blocked.md" "$commands/blocked.md"
printf 'changed command\n' >"$commands/new.md"
mkdir -p "$TMP_ROOT/no-mv"
printf '#!/bin/sh\nexit 1\n' >"$TMP_ROOT/no-mv/mv"
chmod +x "$TMP_ROOT/no-mv/mv"
(cd "$TMP_ROOT" && PATH="$TMP_ROOT/no-mv:$PATH" bash "$SCRIPT_DIR/../skill-index/build-skill-index.sh" --out "$skills" >/dev/null 2>&1) || true
assert_contains "an interrupted write leaves the old entry whole" "new command" "$(cat "$skills/plug_new.md")"

summary
