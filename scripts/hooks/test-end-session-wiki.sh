#!/usr/bin/env bash
# Smoke test for scripts/hooks/end-session-wiki.sh.
#
# Usage: bash scripts/hooks/test-end-session-wiki.sh
#
# Contract under test:
#   * The hook ALWAYS exits 0 (failure policy #27 — never block session end).
#   * Default vault root is $HOME/Documents/luna (NOT the historical
#     .../luna/luna double-segment, which was the bug that made every
#     SessionEnd fail to find the Obsidian REST API key).
#   * When no REST API key is available, the hook falls back to a direct
#     on-disk write into <vault>/sessions/YYYY/MM/ instead of giving up.
#   * Dry-run config renders to the log and writes no note file.
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/end-session-wiki.sh"
[ -r "$HOOK" ] || { echo "FAIL: hook not found at $HOOK"; exit 1; }

STUB="$(cd "$(dirname "$0")" && pwd)/testdata/bin/claude-stub.sh"
chmod +x "$STUB" 2>/dev/null || true
export CRYSTALLIZE_CLAUDE_BIN="$STUB"
export HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A
export STUB_MODE="noop"
CRYSTALLIZE_PID_DIR="$(mktemp -d)"
export CRYSTALLIZE_PID_DIR

if ! command -v setsid >/dev/null 2>&1; then
    SETSID_SHIM_DIR="$(mktemp -d "${TMPDIR:-/tmp}/esw-setsid-shim.XXXXXX")" || { echo "test-end-session-wiki: mktemp -d failed" >&2; exit 1; }
    cat > "$SETSID_SHIM_DIR/setsid" <<'SETSIDSHIM'
#!/bin/sh
exec perl -e 'use POSIX qw(setsid); setsid(); exec @ARGV or die "setsid shim: $ARGV[0]: $!\n"' -- "$@"
SETSIDSHIM
    chmod +x "$SETSID_SHIM_DIR/setsid"
    trap 'rm -rf "$SETSID_SHIM_DIR"' EXIT
    export PATH="$SETSID_SHIM_DIR:$PATH"
fi

FAILED=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; FAILED=1; }

esw_slug() { printf '%s' "$1" | sed 's/[\/\\:]/-/g'; }
log_path_for() { printf '%s/.claude/logs/end-session-wiki/%s.log' "$1" "$(esw_slug "$2")"; }
marker_path_for() { printf '%s/.claude/logs/end-session-wiki/%s.degraded' "$1" "$(esw_slug "$2")"; }

make_sandbox() {
    local sb; sb="$(mktemp -d)"
    mkdir -p "$sb/vault" "$sb/proj" "$sb/home"
    printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"line one\nline two"}]}}' > "$sb/transcript.jsonl"
    printf '%s' "$sb"
}

run_hook() {
    local sb="$1"
    local payload
    payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other","hook_event_name":"%s"}' \
        "$sb/transcript.jsonl" "$sb/proj" "${2:-SessionEnd}")
    printf '%s' "$payload" | \
        env OSTYPE="linux-gnu" OS="" HOME="$sb/home" \
            LUNA_VAULT_PATH="$sb/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$sb/proj" \
        bash "$HOOK"
    echo "$?"
}

test_harness_fixture() {
    local name="$1" fixture="$2" event="$3" reply="$4" sb note log
    sb="$(make_sandbox)"
    { printf '\npartial record\n'; cat "$(dirname "$HOOK")/testdata/transcripts/$fixture"; } > "$sb/transcript.jsonl"
    if (
        . "$(dirname "$HOOK")/../lib/session-transcript.sh"
        parse_session_transcript "$sb/transcript.jsonl"
        [ "$LAST_ASSISTANT" = "$reply" ] && [ "$COMMANDS" = "git status --short" ] &&
            [ "$FIRST_TS" = "2026-06-17T00:00:00Z" ] &&
            [ "$TRANSCRIPT_READABLE" -eq 1 ] && [ "$HAS_CONTENT" -eq 1 ]
    ); then
        pass "$name parser returns assistant text, shell command, and start time"
    else
        fail "$name parser did not return assistant text, shell command, and start time"
    fi
    run_hook "$sb" "$event" >/dev/null
    note="$(find "$sb/vault" -name '*.md' -print)"
    if [ -f "$note" ] && grep -Fq "$reply" "$note" && grep -Fxq 'git status --short' "$note"; then
        pass "$name transcript reaches the vault note"
    else
        log="$(log_path_for "$sb/home" "$sb/proj")"
        fail "$name transcript did not reach the vault note"
        grep -F 'skipped: husk (no content)' "$log" || true
    fi
    rm -rf "$sb"
}

if (
    . "$(dirname "$HOOK")/../lib/session-transcript.sh"
    parse_session_transcript "$(dirname "$HOOK")/testdata/transcripts/thinking-tool-only.jsonl"
    [ -z "$LAST_ASSISTANT" ] && [ "$COMMANDS" = "git status" ] && [ "$HAS_CONTENT" -eq 1 ]
); then
    pass "Claude control still captures tool-only content"
else
    fail "Claude control lost tool-only content"
fi

test_harness_fixture Codex codex-rollout.jsonl Stop 'Codex fixture reply.'
test_harness_fixture Antigravity antigravity-steps.jsonl Stop 'Antigravity fixture reply.'

SB="$(make_sandbox)"
cp "$(dirname "$HOOK")/testdata/transcripts/codex-rollout.jsonl" "$SB/transcript.jsonl"
run_hook "$SB" Stop >/dev/null
NOTE="$(find "$SB/vault" -name '*.md' -print)"
printf '%s\n' '{"timestamp":"2026-06-17T00:00:03Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Second turn fixture reply."}],"phase":"final_answer"}}' >> "$SB/transcript.jsonl"
run_hook "$SB" Stop >/dev/null
if [ -f "$NOTE" ] && [ "$(find "$SB/vault" -name '*.md' -print)" = "$NOTE" ] &&
    grep -Fq 'Second turn fixture reply.' "$NOTE"; then
    pass "two Codex Stop events update one note in place"
else
    fail "second Codex Stop did not update the first note in place"
    grep -F 'skipped: session t already captured' "$(log_path_for "$SB/home" "$SB/proj")" || true
fi
if [ -f "$NOTE" ]; then
    STOP_PATH_RECORD="$(find "$SB/home/.claude/logs/end-session-wiki/updating" -name '*.path' -print)"
    if [ "$(id -u)" -eq 0 ]; then
        printf '%s\n' 'SKIP: unreadable saved note check requires a non-root user'
    else
        saved_path="$(cat "$STOP_PATH_RECORD")"
        chmod 000 "$NOTE"
        run_hook "$SB" Stop >/dev/null
        chmod 600 "$NOTE"
        if [ "$(find "$SB/vault" -name '*.md' -print)" = "$NOTE" ] &&
            [ "$(cat "$STOP_PATH_RECORD")" = "$saved_path" ] &&
            grep -Fq 'ERROR: could not read saved note for session t' "$(log_path_for "$SB/home" "$SB/proj")"; then
            pass "Stop preserves its path when the saved note cannot be read"
        else
            fail "Stop did not preserve its path on a saved note read failure"
        fi
    fi
    printf '%s' 'damaged fixture path' > "$STOP_PATH_RECORD"
    printf '%s\n' '{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Reply after damage."}]}}' >> "$SB/transcript.jsonl"
    run_hook "$SB" Stop >/dev/null
    if [ "$(find "$SB/vault" -name '*.md' -print)" = "$NOTE" ] && grep -Fq 'Reply after damage.' "$NOTE"; then
        pass "Stop recovers its existing note from a malformed saved path"
    else
        fail "Stop failed to recover its existing note from a malformed saved path"
    fi
    printf '%s\n' '---' 'session_id: other-session' '---' 'Other session content.' > "$NOTE"
    run_hook "$SB" Stop >/dev/null
    other_count="$(find "$SB/vault" -name '*.md' -print | wc -l | tr -d ' ')"
    if [ "$other_count" = 2 ] && grep -Fxq 'Other session content.' "$NOTE"; then
        pass "Stop allocates a different path when its saved path belongs to another session"
    else
        fail "Stop reused another session's note at its saved path"
    fi
fi
rm -rf "$SB"

SB="$(make_sandbox)"
if python3 -B - "$HOOK" "$SB" <<'PY'
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys

hook, sandbox = sys.argv[1], Path(sys.argv[2])
home, vault = sandbox / "home", sandbox / "vault"
transcript = sandbox / "transcript.jsonl"
project = sandbox / "proj"
env = dict(os.environ, HOME=str(home), LUNA_VAULT_PATH=str(vault),
           OBSIDIAN_API_KEY="", CLAUDE_PROJECT_DIR=str(project))
sid = "overlap"
checksum = subprocess.check_output(["cksum"], input=sid.encode()).split()[0].decode()
lock = home / ".claude/logs/end-session-wiki/updating" / f"{sid}-{checksum}.lock"
lock.parent.mkdir(parents=True)
payload = json.dumps(dict(hook_event_name="Stop", cwd=str(project), session_id=sid,
                          transcript_path=str(transcript))).encode()
captures = []
try:
    with lock.open("a") as owner:
        fcntl.flock(owner, fcntl.LOCK_EX)
        for _ in range(2):
            capture = subprocess.Popen(["bash", hook], stdin=subprocess.PIPE, env=env)
            captures.append(capture)
            capture.stdin.write(payload)
            capture.stdin.close()
        try:
            captures[0].wait(timeout=2)
        except subprocess.TimeoutExpired:
            pass
        else:
            raise AssertionError("Stop exited while the session lock was held")
        with transcript.open("a") as out:
            out.write('{"role":"assistant","content":"Latest reply after overlap."}\n')
    for capture in captures:
        assert capture.wait(timeout=15) == 0
    notes = list(vault.rglob("*.md"))
    assert len(notes) == 1 and "Latest reply after overlap." in notes[0].read_text()
finally:
    for capture in captures:
        if capture.poll() is None:
            capture.kill()
            capture.wait()
PY
then
    pass "overlapping Stops wait and capture the latest reply in one note"
else
    fail "overlapping Stops failed to capture the latest reply in one note"
fi
rm -rf "$SB"

run_hook_putfail() {
    local sb="$1"
    local payload
    payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' \
        "$sb/transcript.jsonl" "$sb/proj")
    printf '%s' "$payload" | \
        env OSTYPE="linux-gnu" OS="" HOME="$sb/home" \
            LUNA_VAULT_PATH="$sb/vault" OBSIDIAN_API_KEY="dummy-key" \
            OBSIDIAN_API_URL="https://127.0.0.1:1" CLAUDE_PROJECT_DIR="$sb/proj" \
        bash "$HOOK"
    echo "$?"
}

if grep -q 'Documents/luna/luna' "$HOOK"; then
    fail "default vault root still contains the double-luna bug (Documents/luna/luna)"
else
    pass "default vault root no longer uses Documents/luna/luna"
fi
SB="$(make_sandbox)"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
RC="$(printf '%s' "$payload" | env -u LUNA_VAULT_PATH -u USERPROFILE OSTYPE="linux-gnu" OS="" HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"; echo $?)"
if [ ! -d "$SB/home/Documents/luna/sessions" ]; then
    pass "F7: no configured luna vault -> hook skips, no phantom vault created"
else
    fail "F7: hook materialized a phantom vault with no .obsidian marker (rc: $RC)"
fi
rm -rf "$SB"
SB="$(make_sandbox)"
mkdir -p "$SB/home/Documents/luna/.obsidian"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
RC="$(printf '%s' "$payload" | env -u LUNA_VAULT_PATH -u USERPROFILE OSTYPE="linux-gnu" OS="" HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"; echo $?)"
if [ -n "$(find "$SB/home/Documents/luna/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "default vault root resolves to \$HOME/Documents/luna (real vault)"
else
    fail "default did not write under \$HOME/Documents/luna (last rc line: $RC)"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude" "$SB/cfgvault" "$SB/envvault"
printf '{"vault_path":"%s"}\n' "$SB/cfgvault" > "$SB/proj/.claude/end-session-wiki.json"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env OSTYPE="linux-gnu" OS="" HOME="$SB/home" LUNA_VAULT_PATH="$SB/envvault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"
if [ -n "$(find "$SB/cfgvault/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "config.vault_path wins over LUNA_VAULT_PATH env"
else
    fail "config.vault_path did not take precedence (no note under cfgvault)"
fi
if [ -z "$(find "$SB/envvault/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "env-vault NOT written when config.vault_path is set"
else
    fail "note wrongly written to the env vault despite config.vault_path"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude" "$SB/home"
printf '{"vault_path":"~/myvault"}\n' > "$SB/proj/.claude/end-session-wiki.json"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env -u LUNA_VAULT_PATH OSTYPE="linux-gnu" OS="" HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"
if [ -n "$(find "$SB/home/myvault/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "config.vault_path leading ~/ expands to \$HOME/myvault"
else
    fail "config.vault_path ~/ did not expand under \$HOME/myvault"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
RC="$(run_hook "$SB")"
if [ "$RC" = "0" ]; then pass "hook exits 0 (no-key fallback)"; else fail "hook exit was $RC, expected 0"; fi
NOTE="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE" ]; then
    pass "FS fallback wrote a note ($(basename "$NOTE"))"
else
    fail "FS fallback wrote no note under $SB/vault/sessions"
fi
if grep -q 'local fs' "$(log_path_for "$SB/home" "$SB/proj")" 2>/dev/null; then
    pass "log records the local-fs fallback"
else
    fail "log does not mention local-fs fallback"
fi
if [ -n "$NOTE" ] && grep -q 'type: session' "$NOTE"; then
    pass "note carries the session frontmatter"
else
    fail "note missing 'type: session' frontmatter"
fi
if [ -n "$NOTE" ] && grep -q '^session_id:' "$NOTE"; then
    pass "note carries session_id field"
else
    fail "note missing 'session_id' frontmatter field"
fi
if [ -n "$NOTE" ] && grep -q '^source: live$' "$NOTE"; then
    pass "note carries source: live"
else
    fail "note missing 'source: live' frontmatter field"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
RC="$(run_hook_putfail "$SB")"
if [ "$RC" = "0" ]; then pass "hook exits 0 (PUT-failure fallback)"; else fail "PUT-failure exit was $RC, expected 0"; fi
NOTE="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE" ]; then
    pass "PUT-failure fallback wrote a note ($(basename "$NOTE"))"
else
    fail "PUT-failure fallback wrote no note under $SB/vault/sessions"
fi
if grep -q 'local fs fallback' "$(log_path_for "$SB/home" "$SB/proj")" 2>/dev/null; then
    pass "log records the PUT-failure local-fs fallback"
else
    fail "log does not mention the PUT-failure local-fs fallback"
fi
rm -rf "$SB"

run_hook_curlshim() {
    local sb="$1" payload
    mkdir -p "$sb/shim"
    printf '#!/bin/sh\necho called >> "%s/curl.log"\nprintf 204\n' "$sb" > "$sb/shim/curl"
    chmod +x "$sb/shim/curl"
    payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' \
        "$sb/transcript.jsonl" "$sb/proj")
    printf '%s' "$payload" | \
        env OSTYPE="linux-gnu" OS="" HOME="$sb/home" PATH="$sb/shim:$PATH" \
            LUNA_VAULT_PATH="$sb/vault" OBSIDIAN_API_KEY="dummy-key" CLAUDE_PROJECT_DIR="$sb/proj" \
        bash "$HOOK"
    echo "$?"
}
SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude" "$SB/home/.claude/logs/end-session-wiki"
printf '%s\n' '{"write_order":"disk-first"}' > "$SB/proj/.claude/end-session-wiki.json"
printf 'stale\n' > "$(marker_path_for "$SB/home" "$SB/proj")"
RC="$(run_hook_curlshim "$SB")"
if [ "$RC" = "0" ]; then pass "hook exits 0 (write_order disk-first)"; else fail "disk-first exit was $RC, expected 0"; fi
if [ -n "$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "disk-first wrote the note to disk with an API key present"
else
    fail "disk-first wrote no note under $SB/vault/sessions"
fi
if [ ! -e "$SB/curl.log" ]; then pass "disk-first made no REST call"; else fail "disk-first called curl"; fi
if grep -q 'wrote (local fs, disk-first)' "$(log_path_for "$SB/home" "$SB/proj")" 2>/dev/null \
    && ! grep -q 'DEGRADED' "$(log_path_for "$SB/home" "$SB/proj")" 2>/dev/null; then
    pass "disk-first logs its write and no DEGRADED line"
else
    fail "disk-first log is missing the write line or carries DEGRADED"
fi
if [ ! -e "$(marker_path_for "$SB/home" "$SB/proj")" ]; then pass "disk-first clears a stale degraded marker"; else fail "disk-first left the degraded marker"; fi
rm -rf "$SB"

SB="$(make_sandbox)"
RC="$(run_hook_curlshim "$SB")"
if [ "$RC" = "0" ] && [ -e "$SB/curl.log" ]; then pass "default write_order calls the REST API first"; else fail "default write_order made no REST call (rc $RC)"; fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude"
printf '%s\n' '{"write_order":"sideways"}' > "$SB/proj/.claude/end-session-wiki.json"
RC="$(run_hook_curlshim "$SB")"
if [ "$RC" = "0" ] && [ -e "$SB/curl.log" ] \
    && grep -q "unknown write_order 'sideways' (using rest-first)" "$(log_path_for "$SB/home" "$SB/proj")" 2>/dev/null; then
    pass "an unknown write_order is logged and behaves as rest-first"
else
    fail "unknown write_order was not logged or did not fall back to rest-first"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude"
printf '%s\n' '{"enabled":true,"dry_run":true,"min_duration_seconds":60}' > "$SB/proj/.claude/end-session-wiki.json"
RC="$(run_hook "$SB")"
if [ "$RC" = "0" ]; then pass "hook exits 0 (dry-run)"; else fail "dry-run exit was $RC, expected 0"; fi
if [ -z "$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "dry-run wrote no note file"
else
    fail "dry-run unexpectedly wrote a note file"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude" "$SB/home/Documents/medic/.obsidian"
printf '%s\n' '{"vault":"medic"}' > "$SB/proj/.claude/end-session-wiki.json"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env -u LUNA_VAULT_PATH -u USERPROFILE OSTYPE="linux-gnu" OS="" HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"
if [ -n "$(find "$SB/home/Documents/medic/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "vault NAME routes to ~/Documents/medic via convention"
else
    fail "vault NAME did not route to the convention vault"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude" "$SB/home"
printf '%s\n' '{"vault":"../evil"}' > "$SB/proj/.claude/end-session-wiki.json"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
RC="$(printf '%s' "$payload" | env -u LUNA_VAULT_PATH -u USERPROFILE OSTYPE="linux-gnu" OS="" HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"; echo $?)"
if [ "$RC" = "0" ]; then pass "invalid vault name still exits 0"; else fail "invalid vault name exit was $RC, expected 0"; fi
if [ -z "$(find "$SB/home" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "invalid vault name wrote no note anywhere"
else
    fail "invalid vault name unexpectedly wrote a note"
fi
LOG5="$(log_path_for "$SB/home" "$SB/proj")"
if grep -q 'skipped: vault' "$LOG5" 2>/dev/null; then
    pass "log records the fail-closed skip"
else
    fail "log does not record the vault skip"
fi
if grep -q 'FAILED' "$LOG5" 2>/dev/null; then
    fail "skip path logged a phantom FAILED line (HOOK_OK not set)"
else
    pass "skip path leaves no phantom FAILED log line"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"hi"}}' > "$SB/transcript.jsonl"
RC="$(run_hook "$SB")"
if [ "$RC" = "0" ]; then pass "husk: hook exits 0"; else fail "husk: exit was $RC, expected 0"; fi
if [ -z "$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "husk: no note written for a contentless transcript"
else
    fail "husk: a note was written for a contentless transcript"
fi
if grep -q 'skipped: husk (no content)' "$(log_path_for "$SB/home" "$SB/proj")" 2>/dev/null; then
    pass "husk: log records the skip"
else
    fail "husk: log does not record the husk skip"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
printf '%s\n' \
  '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"go"}}' \
  '{"timestamp":"2026-06-17T00:00:05Z","type":"assistant","message":{"role":"assistant","content":[{"type":"thinking","thinking":"x"},{"type":"tool_use","name":"Bash","input":{"command":"git status"}}]}}' > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
NOTE="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE" ]; then pass "tool-only: note written (not a husk)"; else fail "tool-only: no note written"; fi
if [ -n "$NOTE" ] && grep -q 'Tool-only session' "$NOTE"; then
    pass "tool-only: Summary surfaces command activity (not 'Transcript unavailable')"
else
    fail "tool-only: Summary did not surface command activity"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
MARK="$SB/marker.txt"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env OSTYPE="linux-gnu" OS="" HOME="$SB/home" LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="success" CRYSTALLIZE_MARKER="$MARK" CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if [ -s "$MARK" ]; then pass "crystallizer spawned for a non-husk note"; else fail "crystallizer was not spawned"; fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude"
MARK="$SB/marker.txt"
printf '%s\n' '{"enabled":true,"crystallize":false}' > "$SB/proj/.claude/end-session-wiki.json"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env OSTYPE="linux-gnu" OS="" HOME="$SB/home" LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="success" CRYSTALLIZE_MARKER="$MARK" CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
sleep 0.5
if [ ! -s "$MARK" ]; then pass "crystallize:false suppresses the spawn"; else fail "crystallize:false still spawned the crystallizer"; fi
rm -rf "$SB"

lane_sandbox() {
    SB="$(make_sandbox)"; MARK="$SB/marker.txt"
    WRAP="$SB/wrap.sh"
    # shellcheck disable=SC2016  # the stub body is written literally; it expands when the stub runs
    printf '#!/usr/bin/env bash\nprintf "HIMMEL_API_LANE=%%s\\nHIMMEL_API_ACCOUNT=%%s\\nHIMMEL_API_KIND=%%s\\n" "${HIMMEL_API_LANE-<unset>}" "${HIMMEL_API_ACCOUNT-<unset>}" "${HIMMEL_API_KIND-<unset>}" > "$LANE_DUMP"\nexec "%s" "$@"\n' "$STUB" > "$WRAP"
    chmod +x "$WRAP"
    LOGF="$(log_path_for "$SB/home" "$SB/proj")"
}
lane_run() {
    local payload
    payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
    printf '%s' "$payload" | env "$@" OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
        LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
        CRYSTALLIZE_PID_DIR="$SB/pids" STUB_MODE="success" \
        CRYSTALLIZE_MARKER="$MARK" bash "$HOOK"
}

skip_line() {
    printf 'crystallizer skipped: API lane not ready (llm_backend_api_ready) with HIMMEL_API_LANE=%s, HIMMEL_API_ACCOUNT=%s; accepted values: scripts/lib/llm-backend.sh; set them in the launching shell before claude starts' "$1" "$2"
}

lane_sandbox
lane_run -u HIMMEL_API_LANE -u HIMMEL_API_ACCOUNT CRYSTALLIZE_CLAUDE_BIN="$STUB"
sleep 0.3
if [ "$(grep -cF "$(skip_line '<unset>' '<unset>')" "$LOGF" 2>/dev/null)" = "1" ]; then
    pass "lane-env: no lane variables -> one skip line in the hook log naming both lane variables and where to set them"
else
    fail "lane-env: no lane variables -> skip line missing, duplicated or unclear in the hook log"
fi
NOTE9B="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ ! -s "$MARK" ] && [ -n "$NOTE9B" ] && grep -q '^crystallized: false$' "$NOTE9B"; then
    pass "lane-env: CRYSTALLIZE_CLAUDE_BIN with the lane off is no bypass (stub never called, note stays mechanical)"
else
    fail "lane-env: CRYSTALLIZE_CLAUDE_BIN bypassed the lane gate"
fi
rm -rf "$SB"

for ACC in A B C; do
    lane_sandbox
    LANE_DUMP="$SB/lane.txt"
    lane_run HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT="$ACC" LANE_DUMP="$LANE_DUMP" CRYSTALLIZE_CLAUDE_BIN="$WRAP"
    i=0; while [ ! -s "$LANE_DUMP" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
    if grep -qxF 'HIMMEL_API_LANE=on' "$LANE_DUMP" 2>/dev/null && grep -qxF "HIMMEL_API_ACCOUNT=$ACC" "$LANE_DUMP" 2>/dev/null; then
        pass "lane-env: lane variables (account $ACC) reach the spawned crystallizer unchanged"
    else
        fail "lane-env: lane variables (account $ACC) did not reach the crystallizer"
    fi
    rm -rf "$SB"
done

lane_sandbox
lane_run HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=auto CRYSTALLIZE_CLAUDE_BIN="$STUB"
sleep 0.3
if [ "$(grep -cF "$(skip_line on auto)" "$LOGF" 2>/dev/null)" = "1" ]; then
    pass "lane-env: account auto -> one skip line in the hook log"
else
    fail "lane-env: account auto -> no skip line in the hook log"
fi
if grep -q 'crystallize-note: refusing' "$LOGF" 2>/dev/null; then
    fail "lane-env: account auto -> the crystallizer started and refused"
else
    pass "lane-env: account auto -> no refusal in the hook log"
fi
rm -rf "$SB"

lane_sandbox
lane_run -u HIMMEL_API_LANE HIMMEL_API_ACCOUNT=auto CRYSTALLIZE_CLAUDE_BIN="$STUB"
sleep 0.3
if [ "$(grep -cF "$(skip_line '<unset>' auto)" "$LOGF" 2>/dev/null)" = "1" ] && [ ! -s "$MARK" ]; then
    pass "lane-env: account auto with the lane off -> one skip line, stub never called"
else
    fail "lane-env: account auto with the lane off -> skip line missing or stub called"
fi
rm -rf "$SB"

lane_sandbox
ESW_SCRIPTS="$(cd "$(dirname "$HOOK")/.." && pwd)"
mkdir -p "$SB/tree/hooks" "$SB/tree/luna"
cp "$HOOK" "$SB/tree/hooks/"
cp -R "$ESW_SCRIPTS/lib" "$SB/tree/lib"
rm -f "$SB/tree/lib/llm-backend.sh"
cp "$ESW_SCRIPTS/luna/crystallize-note.sh" "$SB/tree/luna/"
HOOK="$SB/tree/hooks/end-session-wiki.sh" lane_run HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A CRYSTALLIZE_CLAUDE_BIN="$STUB"
ESW_RC=$?
if [ "$ESW_RC" = "0" ] && [ "$(grep -c 'crystallizer skipped: llm-backend.sh not loadable' "$LOGF" 2>/dev/null)" = "1" ] \
    && [ -n "$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "lane-env: an unloadable llm-backend.sh -> one skip line, exit 0, and the note is written"
else
    fail "lane-env: an unloadable llm-backend.sh -> rc $ESW_RC, skip line or note missing"
fi
rm -rf "$SB"

lane_sandbox
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$SB/preflight.sh"
chmod +x "$SB/preflight.sh"
lane_run HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=auto CRYSTALLIZE_BACKEND=claude-cli CRYSTALLIZE_PREFLIGHT_CMD="$SB/preflight.sh" CRYSTALLIZE_CLAUDE_BIN="$STUB"
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if [ ! -s "$MARK" ]; then
    pass "lane-env: lane on, auto, explicit claude-cli -> stub never called"
else
    fail "lane-env: lane on, auto, explicit claude-cli -> stub called"
fi
if [ "$(grep -cF "$(skip_line on auto)" "$LOGF" 2>/dev/null)" = "1" ]; then
    pass "lane-env: lane on, auto, explicit claude-cli -> one skip line"
else
    fail "lane-env: lane on, auto, explicit claude-cli -> no skip line"
fi
rm -rf "$SB"

lane_sandbox
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$SB/preflight.sh"
chmod +x "$SB/preflight.sh"
lane_run HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=C CRYSTALLIZE_BACKEND=claude-cli CRYSTALLIZE_PREFLIGHT_CMD="$SB/preflight.sh" CRYSTALLIZE_CLAUDE_BIN="$STUB"
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if [ -s "$MARK" ]; then
    pass "lane-env: lane on, C, explicit claude-cli -> the crystallizer runs"
else
    fail "lane-env: lane on, C, explicit claude-cli -> the crystallizer did not run"
fi
rm -rf "$SB"

lane_sandbox
LANE_DUMP="$SB/lane.txt"
lane_run -u CRYSTALLIZE_BACKEND HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A LANE_DUMP="$LANE_DUMP" CRYSTALLIZE_CLAUDE_BIN="$WRAP"
i=0; while [ ! -s "$LANE_DUMP" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if grep -qxF 'HIMMEL_API_KIND=bulk' "$LANE_DUMP" 2>/dev/null; then pass "lane-env: a lane-on session keeps the API path at session end (backend rule)"; else fail "lane-env: a lane-on session did not use the API path"; fi
rm -rf "$SB"

lane_sandbox
mkdir -p "$LOGF"
lane_run HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A CRYSTALLIZE_CLAUDE_BIN="$STUB"
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if [ -s "$MARK" ]; then pass "lane-env: an unwritable hook log does not stop the crystallizer"; else fail "lane-env: an unwritable hook log stopped the crystallizer"; fi
chmod 755 "$LOGF" 2>/dev/null
rm -rf "$SB"

SB="$(make_sandbox)"
SHIMDIR="$SB/bin"; mkdir -p "$SHIMDIR"
REAL_DATE="$(command -v date)"
cat > "$SHIMDIR/date" <<EOF
#!/usr/bin/env bash
case "\$*" in
    *%3N*) printf '%sN\n' "\$('$REAL_DATE' +%s)"; exit 0 ;;
esac
exec '$REAL_DATE' "\$@"
EOF
chmod +x "$SHIMDIR/date"
cat > "$SHIMDIR/curl" <<'EOF'
#!/usr/bin/env bash
printf '200'
EOF
chmod +x "$SHIMDIR/curl"
MARK="$SB/marker.txt"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
RC="$(printf '%s' "$payload" | env OSTYPE="linux-gnu" OS="" HOME="$SB/home" PATH="$SHIMDIR:$PATH" \
        LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="dummy-key" \
        STUB_MODE="success" CRYSTALLIZE_MARKER="$MARK" CRYSTALLIZE_PID_DIR="$SB/pids" \
        CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"; echo $?)"
if [ "$RC" = "0" ]; then pass "GH#202: BSD-shaped %3N — hook still exits 0"; else fail "GH#202: exit was $RC, expected 0"; fi
LOG10="$(log_path_for "$SB/home" "$SB/proj")"
if grep -q 'wrote ' "$LOG10" 2>/dev/null \
   && ! grep -Eq 'unbound variable|FAILED' "$LOG10" 2>/dev/null; then
    pass "GH#202: REST-success log line survives a non-numeric %3N (no unbound-var crash)"
else
    fail "GH#202: non-numeric %3N crashed the success path before the 'wrote' log"
fi
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if [ -s "$MARK" ]; then
    pass "GH#202: crystallizer still spawns after a non-numeric %3N"
else
    fail "GH#202: %3N crash pre-empted the crystallizer spawn"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude" "$SB/home"
printf '%s\n' '{"enabled":true,"crystallize_rules":"~/missing-rules.md"}' > "$SB/proj/.claude/end-session-wiki.json"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="noop" CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
LOG11="$(log_path_for "$SB/home" "$SB/proj")"
if grep -q 'crystallize_rules not readable' "$LOG11" 2>/dev/null; then
    pass "rules(hook): unreadable crystallize_rules logged"
else
    fail "rules(hook): unreadable crystallize_rules NOT logged"
fi
if grep -qF "$SB/home/missing-rules.md" "$LOG11" 2>/dev/null; then
    pass "rules(hook): log carries the tilde-EXPANDED path"
else
    fail "rules(hook): log missing the expanded path"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude" "$SB/home"
printf 'HOOK_RULES_MARKER\n' > "$SB/home/rules-marker.md"
printf '%s\n' '{"enabled":true,"crystallize_rules":"~/rules-marker.md"}' > "$SB/proj/.claude/end-session-wiki.json"
ENVD12="$SB/envdump.txt"; ARGVD12="$SB/argv.txt"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="success" CRYSTALLIZE_ENV_DUMP="$ENVD12" CRYSTALLIZE_ARGV_DUMP="$ARGVD12" \
    CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
i=0; while [ ! -s "$ENVD12" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if grep -qF "CRYSTALLIZE_RULES_FILE=$SB/home/rules-marker.md" "$ENVD12" 2>/dev/null; then
    pass "rules(hook): stub saw CRYSTALLIZE_RULES_FILE at the expanded absolute path"
else
    fail "rules(hook): CRYSTALLIZE_RULES_FILE did not reach the spawned crystallizer expanded"
fi
if grep -qF 'HOOK_RULES_MARKER' "$ARGVD12" 2>/dev/null; then
    pass "rules(hook): rules content reached the claude prompt across the detach boundary"
else
    fail "rules(hook): rules content missing from the spawned prompt"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude"
printf '%s\n' '{"enabled":true,"crystallize_model":"cfg-pin-model"}' > "$SB/proj/.claude/end-session-wiki.json"
ARGVD13="$SB/argv.txt"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env -u CRYSTALLIZE_MODEL OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="success" CRYSTALLIZE_ARGV_DUMP="$ARGVD13" \
    CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
i=0; while [ ! -s "$ARGVD13" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if grep -qxF 'arg=cfg-pin-model' "$ARGVD13" 2>/dev/null; then
    pass "model(hook): config crystallize_model reaches claude argv when env is unset"
else
    fail "model(hook): config crystallize_model did NOT reach claude argv"
fi
rm -rf "$SB"
SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude"
printf '%s\n' '{"enabled":true,"crystallize_model":"cfg-pin-model"}' > "$SB/proj/.claude/end-session-wiki.json"
ARGVD13="$SB/argv.txt"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env CRYSTALLIZE_MODEL="env-switch-model" OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="success" CRYSTALLIZE_ARGV_DUMP="$ARGVD13" \
    CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
i=0; while [ ! -s "$ARGVD13" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if grep -qxF 'arg=env-switch-model' "$ARGVD13" 2>/dev/null; then
    pass "model(hook): launching-shell CRYSTALLIZE_MODEL wins over config"
else
    fail "model(hook): env CRYSTALLIZE_MODEL did not override the config model"
fi
if grep -qxF 'arg=cfg-pin-model' "$ARGVD13" 2>/dev/null; then
    fail "model(hook): config model leaked into argv despite env override"
else
    pass "model(hook): config model correctly absent when env override is set"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/home/Documents/vaultA/.obsidian/plugins/obsidian-local-rest-api" \
         "$SB/home/Documents/vaultB/.obsidian/plugins/obsidian-local-rest-api"
printf '{"apiKey":"primary-key-A"}\n' > "$SB/home/Documents/vaultA/.obsidian/plugins/obsidian-local-rest-api/data.json"
printf '{"apiKey":"sibling-key-B"}\n' > "$SB/home/Documents/vaultB/.obsidian/plugins/obsidian-local-rest-api/data.json"
SHIMDIR="$SB/bin"; mkdir -p "$SHIMDIR"
cat > "$SHIMDIR/curl" <<'EOF'
#!/usr/bin/env bash
key=""; prev=""
for a in "$@"; do
    if [ "$prev" = "-H" ]; then
        case "$a" in "Authorization: Bearer "*) key="${a#Authorization: Bearer }" ;; esac
    fi
    prev="$a"
done
if [ "$key" = "$ESW_STUB_OK_KEY" ]; then printf '200'; else printf '401'; fi
EOF
chmod +x "$SHIMDIR/curl"
MARKER14="$(marker_path_for "$SB/home" "$SB/proj")"
mkdir -p "$(dirname "$MARKER14")"; printf 'stale DEGRADED marker from a prior session\n' > "$MARKER14"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
RC="$(printf '%s' "$payload" | env -u USERPROFILE OSTYPE="linux-gnu" OS="" PATH="$SHIMDIR:$PATH" \
        HOME="$SB/home" LUNA_VAULT_PATH="$SB/home/Documents/vaultA" OBSIDIAN_API_KEY="" \
        ESW_STUB_OK_KEY="sibling-key-B" STUB_MODE="noop" CRYSTALLIZE_PID_DIR="$SB/pids" \
        CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"; echo $?)"
LOG14="$(log_path_for "$SB/home" "$SB/proj")"
if [ "$RC" = "0" ]; then pass "401-retry: hook exits 0"; else fail "401-retry: exit was $RC, expected 0"; fi
if grep -q 'recovered with a sibling vault key' "$LOG14" 2>/dev/null; then
    pass "401-retry: recovered via a sibling vault key"
else
    fail "401-retry: did not recover via a sibling key"
fi
if grep -q 'wrote sessions/' "$LOG14" 2>/dev/null && ! grep -q 'local fs fallback' "$LOG14" 2>/dev/null; then
    pass "401-retry: took the REST success path (no disk fallback)"
else
    fail "401-retry: fell back to disk instead of recovering"
fi
if [ ! -f "$MARKER14" ]; then
    pass "401-retry: healthy recovery PUT cleared the stale degradation marker"
else
    fail "401-retry: stale degradation marker survived a healthy recovery PUT"
fi
if grep -q 'sibling-key-B\|primary-key-A' "$LOG14" 2>/dev/null; then
    fail "401-retry: an apiKey value leaked into the log"
else
    pass "401-retry: no apiKey value in the log (redaction holds)"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/home/Documents/vaultA/.obsidian/plugins/obsidian-local-rest-api"
printf '{"apiKey":"primary-key-A"}\n' > "$SB/home/Documents/vaultA/.obsidian/plugins/obsidian-local-rest-api/data.json"
SHIMDIR="$SB/bin"; mkdir -p "$SHIMDIR"
cat > "$SHIMDIR/curl" <<'EOF'
#!/usr/bin/env bash
printf '401'
EOF
chmod +x "$SHIMDIR/curl"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env -u USERPROFILE OSTYPE="linux-gnu" OS="" PATH="$SHIMDIR:$PATH" \
    HOME="$SB/home" LUNA_VAULT_PATH="$SB/home/Documents/vaultA" OBSIDIAN_API_KEY="" \
    STUB_MODE="noop" CRYSTALLIZE_PID_DIR="$SB/pids" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"
LOG14B="$(log_path_for "$SB/home" "$SB/proj")"
NOTE="$(find "$SB/home/Documents/vaultA/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if grep -q 'local fs fallback' "$LOG14B" 2>/dev/null && [ -n "$NOTE" ]; then
    pass "401-retry: all keys 401 -> on-disk fallback preserved"
else
    fail "401-retry: all-keys-401 did not fall back to disk"
fi
MARKER14B="$(marker_path_for "$SB/home" "$SB/proj")"
if [ -f "$MARKER14B" ] && grep -q 'DEGRADED' "$MARKER14B" 2>/dev/null; then
    pass "401-retry: degradation marker persisted on disk-only fallback"
else
    fail "401-retry: no degradation marker written on disk-only fallback"
fi
if grep -q 'primary-key-A' "$LOG14B" "$MARKER14B" 2>/dev/null; then
    fail "401-retry: an apiKey value leaked into the log/marker on fallback"
else
    pass "401-retry: no apiKey value in the log or marker (redaction holds)"
fi
rm -rf "$SB"

TOK_GQL="PRRT_k""wDOS8W""KNM6UP""mnU"
TOK_KEY="api-Live_8""JxQ2mN7pR4""vT9yW6cK1h""F5dG0zB3uE"
TOK_B64="AbCdEfGhIj""KlMnOpQrSt""UvWxYz0123""456789+/=="
SB="$(make_sandbox)"
printf '%s\n' \
  '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"go"}}' \
  '{"timestamp":"2026-06-17T00:00:05Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"resolved the thread"},{"type":"tool_use","name":"Bash","input":{"command":"gh api graphql -F threadId=\"'"$TOK_GQL"'\" -F body=@\"C:/Users/op/note.md\""}},{"type":"tool_use","name":"Bash","input":{"command":"client --api-key '"$TOK_KEY"'"}},{"type":"tool_use","name":"Bash","input":{"command":"client --blob='"$TOK_B64"'"}},{"type":"tool_use","name":"Bash","input":{"command":"git status"}}]}}' \
  > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
NOTE15="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE15" ] && grep -q '<elided>' "$NOTE15"; then
    pass "high-entropy operand elided"
else
    fail "high-entropy operand was NOT elided"
fi
if [ -n "$NOTE15" ] && ! grep -qF "$TOK_GQL" "$NOTE15"; then
    pass "the raw high-entropy token does not appear in the note"
else
    fail "the raw high-entropy token leaked into the note"
fi
if [ -n "$NOTE15" ] && grep -qF 'gh api graphql -F threadId="<elided>"' "$NOTE15"; then
    pass "program/subcommand/flag text survives around the elision"
else
    fail "surrounding command text did not survive the scrub"
fi
if [ -n "$NOTE15" ] && grep -qF 'client --api-key <elided>' "$NOTE15" && ! grep -qF "$TOK_KEY" "$NOTE15"; then
    pass "API key containing a hyphen is elided"
else
    fail "API key containing a hyphen leaked or lost surrounding text"
fi
if [ -n "$NOTE15" ] && grep -qF 'client --blob=<elided>' "$NOTE15" && ! grep -qF "$TOK_B64" "$NOTE15"; then
    pass "base64 blob containing +, /, and = padding is elided"
else
    fail "base64 blob containing +, /, and = padding leaked or lost surrounding text"
fi
if [ -n "$NOTE15" ] && grep -q 'git status' "$NOTE15"; then
    pass "an unrelated ordinary command in the same session is untouched"
else
    fail "an ordinary command in the same session was altered"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
printf '%s\n' \
  '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"go"}}' \
  '{"timestamp":"2026-06-17T00:00:05Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"checked history"},{"type":"tool_use","name":"Bash","input":{"command":"git   log --oneline"}},{"type":"tool_use","name":"Bash","input":{"command":"git commit -m \"a  b\""}},{"type":"tool_use","name":"Bash","input":{"command":"deploy --dry-run --date 2026-07-29 /tmp/releases/2026-07-29/artifact https://example.com/releases/2026-07-29"}}]}}' \
  > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
NOTE16="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE16" ] && ! grep -q '<elided>' "$NOTE16"; then
    pass "ordinary commands pass through with no elision"
else
    fail "an ordinary command was unexpectedly elided"
fi
if [ -n "$NOTE16" ] && grep -qF 'git   log --oneline' "$NOTE16" && grep -qF 'git commit -m "a  b"' "$NOTE16" && grep -qF 'deploy --dry-run --date 2026-07-29 /tmp/releases/2026-07-29/artifact https://example.com/releases/2026-07-29' "$NOTE16"; then
    pass "ordinary commands are byte-for-byte unchanged (spacing, dates, paths, URLs, and flags survive)"
else
    fail "an ordinary command's text was altered"
fi
rm -rf "$SB"

TOK_HEX_LOWER="f3a9c81b4e""72d0f6a1c8""9b3e5d7a02""c4f81b6e93"
TOK_SCREAM_UPPER="API_TOKEN_""9XQ2M7B4RT""6PLW3ZN8H5""JC1FYD"
SB="$(make_sandbox)"
printf '%s\n' \
  '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"go"}}' \
  '{"timestamp":"2026-06-17T00:00:05Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"checked hashes"},{"type":"tool_use","name":"Bash","input":{"command":"client --sha '"$TOK_HEX_LOWER"'"}},{"type":"tool_use","name":"Bash","input":{"command":"client --env '"$TOK_SCREAM_UPPER"'"}}]}}' \
  > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
NOTE17="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE17" ] && grep -qF "client --sha $TOK_HEX_LOWER" "$NOTE17"; then
    pass "all-lowercase high-entropy token (hex-SHA shape) is NOT elided"
else
    fail "all-lowercase high-entropy token was elided or altered"
fi
if [ -n "$NOTE17" ] && grep -qF "client --env $TOK_SCREAM_UPPER" "$NOTE17"; then
    pass "ALL-UPPERCASE/SCREAMING_SNAKE high-entropy token is NOT elided"
else
    fail "ALL-UPPERCASE/SCREAMING_SNAKE high-entropy token was elided or altered"
fi
rm -rf "$SB"

TOK_B64_STANDALONE="QwErTyUiOp""AsDfGhJkLz""XcVbNm2468""013579+/=="
SB="$(make_sandbox)"
printf '%s\n' \
  '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"go"}}' \
  '{"timestamp":"2026-06-17T00:00:05Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"pushed the blob"},{"type":"tool_use","name":"Bash","input":{"command":"client push '"$TOK_B64_STANDALONE"'"}},{"type":"tool_use","name":"Bash","input":{"command":"git config env=prod"}}]}}' \
  > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
NOTE18="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE18" ] && grep -qF 'client push <elided>' "$NOTE18" && ! grep -qF "$TOK_B64_STANDALONE" "$NOTE18"; then
    pass "standalone padded base64 operand (no key= prefix) is elided"
else
    fail "standalone padded base64 operand leaked verbatim"
fi
if [ -n "$NOTE18" ] && grep -qF 'git config env=prod' "$NOTE18"; then
    pass "an ordinary short key=value word is untouched"
else
    fail "an ordinary short key=value word was altered"
fi
rm -rf "$SB"

TOK_MIXED_PREFIX="AbCdEfGhIj""KlMnOpQrSt""UvWxYz"
TOK_POC="${TOK_MIXED_PREFIX}=tail"
SB="$(make_sandbox)"
printf '%s\n' \
  '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"go"}}' \
  '{"timestamp":"2026-06-17T00:00:05Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"synced"},{"type":"tool_use","name":"Bash","input":{"command":"client sync '"$TOK_POC"'"}}]}}' \
  > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
NOTE19="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE19" ] && grep -qF 'client sync <elided>' "$NOTE19" && ! grep -qF '<elided>=tail' "$NOTE19" && ! grep -qF "$TOK_POC" "$NOTE19" && ! grep -qF "$TOK_MIXED_PREFIX" "$NOTE19"; then
    pass "mixed-case opaque prefix before a non-padding = is elided whole"
else
    fail "mixed-case opaque prefix before a non-padding = leaked verbatim"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
CURL_MARKER="$SB/curl-started"
CURL_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/esw-curl-stub.XXXXXX") || { echo "test-end-session-wiki: mktemp -d failed" >&2; exit 1; }
cat > "$CURL_STUB_DIR/curl" <<'CURLSTUB'
#!/usr/bin/env bash
: > "$CURL_MARKER_FILE"
sleep 2
printf '000'
CURLSTUB
chmod +x "$CURL_STUB_DIR/curl"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"sigtest","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" > "$SB/payload.json"
env OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="dummy-key" \
    CLAUDE_PROJECT_DIR="$SB/proj" CURL_MARKER_FILE="$CURL_MARKER" \
    PATH="$CURL_STUB_DIR:$PATH" \
    setsid bash "$HOOK" < "$SB/payload.json" &
HOOK_PID=$!
i=0
while [ ! -e "$CURL_MARKER" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
done
if [ ! -e "$CURL_MARKER" ]; then
    fail "curl stub never started (test setup broken, not a hook bug)"
    kill -TERM -- -"$HOOK_PID" 2>/dev/null
    wait "$HOOK_PID" 2>/dev/null
else
    kill -TERM -- -"$HOOK_PID" 2>/dev/null
    wait "$HOOK_PID" 2>/dev/null
    LOGP="$(log_path_for "$SB/home" "$SB/proj")"
    if [ -r "$LOGP" ] && grep -q 'cancelled by signal 15 (session sigtest)' "$LOGP"; then
        pass "SIGTERM mid-run logs cancelled-by-signal, not the generic FAILED line"
    else
        fail "SIGTERM mid-run did not log cancelled-by-signal ($([ -r "$LOGP" ] && tail -3 "$LOGP" | tr '\n' '|' || echo '<no log>'))"
    fi
fi
rm -rf "$SB" "$CURL_STUB_DIR"

SB="$(make_sandbox)"
PORT_FILE="$SB/listener-port"
setsid python3 - "$PORT_FILE" > /dev/null 2>&1 <<'PYEOF' &
import socket, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('127.0.0.1', 0))
s.listen(1)
with open(sys.argv[1], 'w') as f:
    f.write(str(s.getsockname()[1]))
conn, _ = s.accept()
time.sleep(120)
PYEOF
LISTENER_PID=$!
i=0
while [ ! -s "$PORT_FILE" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
done
if [ ! -s "$PORT_FILE" ]; then
    fail "stub listener never reported its port (test setup broken, not a hook bug)"
    kill "$LISTENER_PID" 2>/dev/null
    wait "$LISTENER_PID" 2>/dev/null
else
    PORT="$(cat "$PORT_FILE")"
    payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"silentep","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
    printf '%s' "$payload" > "$SB/payload.json"
    START=$(date +%s)
    setsid env OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
        LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="dummy-key" \
        OBSIDIAN_API_URL="http://127.0.0.1:$PORT" CLAUDE_PROJECT_DIR="$SB/proj" \
        bash "$HOOK" < "$SB/payload.json" > /dev/null 2>&1 &
    HOOK_PID=$!
    j=0
    while kill -0 "$HOOK_PID" 2>/dev/null && [ "$j" -lt 450 ]; do
        sleep 0.1
        j=$((j + 1))
    done
    if kill -0 "$HOOK_PID" 2>/dev/null; then
        BOUNDED=0
        kill -TERM -- -"$HOOK_PID" 2>/dev/null
    else
        BOUNDED=1
    fi
    wait "$HOOK_PID" 2>/dev/null
    HOOK_RC=$?
    END=$(date +%s)
    ELAPSED=$((END - START))
    kill -TERM -- -"$LISTENER_PID" 2>/dev/null
    wait "$LISTENER_PID" 2>/dev/null
    LOGP="$(log_path_for "$SB/home" "$SB/proj")"
    if [ "$BOUNDED" -eq 1 ] && [ "$HOOK_RC" -eq 0 ] && [ "$ELAPSED" -lt 45 ] && [ -r "$LOGP" ] && grep -q 'local fs fallback' "$LOGP"; then
        pass "silent (connects, never answers) endpoint bounded to ${ELAPSED}s via curl timeout, took the local-fs fallback"
    else
        fail "silent endpoint not bounded (bounded=$BOUNDED rc=$HOOK_RC elapsed=${ELAPSED}s log=$([ -r "$LOGP" ] && tail -3 "$LOGP" | tr '\n' '|' || echo '<no log>'))"
    fi
fi
rm -rf "$SB"

SB="$(make_sandbox)"
run_hook "$SB" >/dev/null
run_hook "$SB" >/dev/null
NOTE_COUNT="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$NOTE_COUNT" = "1" ]; then
    pass "two hook runs for the same session_id write exactly one note"
else
    fail "two hook runs for the same session_id wrote $NOTE_COUNT notes (want 1)"
fi
rm -rf "$SB"

extract_fn() {
    awk -v fn="$1" '$0 ~ "^"fn"\\(\\) \\{" { p=1 } p { print } p && /^}/ { exit }' "$2"
}
RACE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/esw-race.XXXXXX") || { echo "test-end-session-wiki: mktemp -d failed" >&2; exit 1; }
# shellcheck disable=SC2034  # read by claim_capture/release_capture, extracted verbatim via eval below
CAPTURED_DIR="$RACE_DIR/captured"
eval "$(extract_fn _esw_sid_slug "$HOOK")"
eval "$(extract_fn claim_capture "$HOOK")"
eval "$(extract_fn release_capture "$HOOK")"
RESULT_DIR="$RACE_DIR/results"
mkdir -p "$RESULT_DIR"
N=20
for i in $(seq 1 "$N"); do
    ( if claim_capture "race-sid"; then echo win > "$RESULT_DIR/$i"; else echo lose > "$RESULT_DIR/$i"; fi ) &
done
wait
WINS="$(grep -l win "$RESULT_DIR"/* 2>/dev/null | wc -l | tr -d ' ')"
if [ "$WINS" = "1" ]; then
    pass "$N concurrent claim_capture callers for one session_id — exactly 1 won"
else
    fail "$N concurrent claim_capture callers for one session_id — $WINS won (want 1)"
fi
rm -rf "$RACE_DIR"

SB="$(make_sandbox)"
printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"hi"}}' > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
NOTE_COUNT23_RUN1="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$NOTE_COUNT23_RUN1" = "0" ]; then
    pass "run 1 (husk) writes no note"
else
    fail "run 1 (husk) was expected to write 0 notes, wrote $NOTE_COUNT23_RUN1 (run 1 was not a husk — this case is vacuous)"
fi
printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"line one\nline two"}]}}' > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
NOTE_COUNT23="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$NOTE_COUNT23" = "1" ]; then
    pass "a husk-skip claim releases, so a same-session_id retry with real content still writes"
else
    fail "a husk-skip claim wrongly stuck — retry wrote $NOTE_COUNT23 notes (want 1)"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
CURL_MARKER="$SB/curl-started"
CURL_STUB_DIR=$(mktemp -d "${TMPDIR:-/tmp}/esw-curl-stub24.XXXXXX") || { echo "test-end-session-wiki: mktemp -d failed" >&2; exit 1; }
cat > "$CURL_STUB_DIR/curl" <<'CURLSTUB'
#!/usr/bin/env bash
: > "$CURL_MARKER_FILE"
sleep 2
printf '000'
CURLSTUB
chmod +x "$CURL_STUB_DIR/curl"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"f1test","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" > "$SB/payload.json"
env OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="dummy-key" \
    CLAUDE_PROJECT_DIR="$SB/proj" CURL_MARKER_FILE="$CURL_MARKER" \
    PATH="$CURL_STUB_DIR:$PATH" \
    setsid bash "$HOOK" < "$SB/payload.json" &
HOOK_PID=$!
i=0
while [ ! -e "$CURL_MARKER" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
done
if [ ! -e "$CURL_MARKER" ]; then
    fail "F1: curl stub never started (test setup broken, not a hook bug)"
    kill -TERM -- -"$HOOK_PID" 2>/dev/null
    wait "$HOOK_PID" 2>/dev/null
else
    kill -TERM -- -"$HOOK_PID" 2>/dev/null
    wait "$HOOK_PID" 2>/dev/null
    payload2=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"f1test","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
    printf '%s' "$payload2" | \
        env OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
            LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
        bash "$HOOK" >/dev/null
    NOTE_COUNT24="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
    if [ "$NOTE_COUNT24" = "1" ]; then
        pass "F1: TERM mid-run releases the claim; retry for the same session_id writes 1 note"
    else
        fail "F1: TERM mid-run then retry wrote $NOTE_COUNT24 notes (want 1 — claim was not released)"
    fi
fi
rm -rf "$SB" "$CURL_STUB_DIR"

SB="$(make_sandbox)"
mkdir -p "$SB/home/.claude"
: > "$SB/home/.claude/logs"
run_hook "$SB" >/dev/null
NOTE_COUNT25="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$NOTE_COUNT25" = "1" ]; then
    pass "F2: an uncreatable log dir still writes 1 note"
else
    fail "F2: an uncreatable log dir wrote $NOTE_COUNT25 notes (want 1 — claim_capture wrongly treated a non-existing-claim mkdir failure as already-captured)"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/home/.claude/logs/end-session-wiki"
eval "$(extract_fn _esw_sid_slug "$HOOK")"
SLUG26="$(_esw_sid_slug "codex1test")"
CLAIM_DIR26="$SB/home/.claude/logs/end-session-wiki/captured"
mkdir -p "$CLAIM_DIR26/$SLUG26"
payload26=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"codex1test","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload26" | \
    env OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
        LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    bash "$HOOK" >/dev/null
if [ -d "$CLAIM_DIR26/$SLUG26" ]; then
    pass "codex-1: a duplicate caller (already-captured) does not release the winner's claim"
else
    fail "codex-1: a duplicate caller's own exit released a claim it never won"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/home/.claude/logs/end-session-wiki"
eval "$(extract_fn _esw_sid_slug "$HOOK")"
SLUG27="$(_esw_sid_slug "codex2test")"
CLAIM_DIR27="$SB/home/.claude/logs/end-session-wiki/captured"
mkdir -p "$CLAIM_DIR27"
: > "$CLAIM_DIR27/$SLUG27"
payload27=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"codex2test","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload27" | \
    env OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
        LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    bash "$HOOK" >/dev/null
NOTE_COUNT27="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$NOTE_COUNT27" = "0" ]; then
    pass "codex-2: a pre-upgrade FILE marker is honored as already-captured"
else
    fail "codex-2: a pre-upgrade FILE marker was NOT honored — wrote $NOTE_COUNT27 notes (want 0)"
fi
rm -rf "$SB"

RACE_DIR28=$(mktemp -d "${TMPDIR:-/tmp}/esw-race28.XXXXXX") || { echo "test-end-session-wiki: mktemp -d failed" >&2; exit 1; }
# shellcheck disable=SC2034  # read by claim_capture/release_capture, extracted verbatim via eval below
CAPTURED_DIR="$RACE_DIR28/captured"
eval "$(extract_fn _esw_sid_slug "$HOOK")"
eval "$(extract_fn claim_capture "$HOOK")"
eval "$(extract_fn release_capture "$HOOK")"
eval "$(extract_fn _esw_release_early "$HOOK")"
CLAIMED=0
WROTE=0
claim_capture "sid28"
CLAIMED=1
_esw_release_early "sid28"
claim_capture "sid28"
[ "$CLAIMED" -eq 1 ] && [ "$WROTE" -eq 0 ] && release_capture "sid28"
SLUG28="$(_esw_sid_slug "sid28")"
if [ -d "$CAPTURED_DIR/$SLUG28" ]; then
    pass "codex-1 (round 4): explicit early release resets CLAIMED, so a retry's claim survives the exit trap"
else
    fail "codex-1 (round 4): explicit early release left CLAIMED set — the stale exit-trap guard deleted a retry's live claim"
fi
rm -rf "$RACE_DIR28"

RACE_DIR29=$(mktemp -d "${TMPDIR:-/tmp}/esw-race29.XXXXXX") || { echo "test-end-session-wiki: mktemp -d failed" >&2; exit 1; }
# shellcheck disable=SC2034  # read by claim_capture/release_capture/log_msg, extracted verbatim via eval below
CAPTURED_DIR="$RACE_DIR29/captured"
LOG_DIR="$RACE_DIR29/logs"
# shellcheck disable=SC2034  # read by log_msg (via __on_signal), extracted verbatim via eval below
LOG_PATH="$LOG_DIR/end-session-wiki.log"
# shellcheck disable=SC2034  # read by log_msg (via __on_signal), extracted verbatim via eval below
LOG_OLD_PATH="$LOG_DIR/end-session-wiki.log.old"
eval "$(extract_fn _esw_sid_slug "$HOOK")"
eval "$(extract_fn claim_capture "$HOOK")"
eval "$(extract_fn release_capture "$HOOK")"
eval "$(extract_fn _esw_release_early "$HOOK")"
eval "$(extract_fn log_msg "$HOOK")"
eval "$(extract_fn __on_signal "$HOOK")"
# shellcheck disable=SC2317,SC2329  # invoked indirectly, via the extracted __on_signal calling `exit 0`
exit() { return 0; }
CLAIMED=0
WROTE=0
SESSION_ID="sid29"
claim_capture "$SESSION_ID"
CLAIMED=1
__on_signal 15
unset -f exit
claim_capture "$SESSION_ID"
[ "$CLAIMED" -eq 1 ] && [ "$WROTE" -eq 0 ] && release_capture "$SESSION_ID"
SLUG29="$(_esw_sid_slug "$SESSION_ID")"
if [ -d "$CAPTURED_DIR/$SLUG29" ]; then
    pass "codex-1 (this round): __on_signal resets CLAIMED, so a retry's claim survives the __on_exit trap guard"
else
    fail "codex-1 (this round): __on_signal left CLAIMED set -- the stale __on_exit guard deleted a retry's live claim"
fi
rm -rf "$RACE_DIR29"

note_section() { awk -v h="## $2" '$0==h{f=1;next} f&&/^## /{exit} f&&NF{print}' "$1"; }

make_repo_sandbox() {
    local sb; sb="$(mktemp -d -t esw12844.XXXXXX)" || return 1
    mkdir -p "$sb/vault" "$sb/home" "$sb/proj"
    (
        cd "$sb/proj" && git init -q . &&
            printf 'a0\n' > a.txt && printf 'u0\n' > unrelated.txt && printf 'old\n' > old.txt &&
            git add . &&
            GIT_AUTHOR_DATE=2026-01-01T00:00:00Z GIT_COMMITTER_DATE=2026-01-01T00:00:00Z \
                git -c user.name=t -c user.email=t@example.invalid commit -q -m "chore: before the session"
    ) || return 1
    printf '%s' "$sb"
}

SB="$(make_sandbox)"
{
    printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"start"}}'
    printf '%s\n' '{"timestamp":"2026-06-17T00:01:00Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"First turn boilerplate: I will look at the code."}]}}'
    printf '%s\n' '{"timestamp":"2026-06-17T00:02:00Z","type":"user","message":{"role":"user","content":"go on"}}'
    printf '%s\n' '{"timestamp":"2026-06-17T00:03:00Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Mid-session: full suite passes so far."},{"type":"tool_use","name":"Bash","input":{"command":"git status"}}]}}'
    printf '%s\n' '{"timestamp":"2026-06-17T00:03:30Z","type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"x","content":"ok"}]}}'
    printf '%s\n' '{"timestamp":"2026-06-17T00:04:00Z","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Final result: blocked on the vault lock.\nNothing was merged."}]}}'
} > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
NOTE="$(find "$SB/vault" -name '*.md' -print)"
SUMMARY="$([ -f "$NOTE" ] && note_section "$NOTE" Summary)"
if [ "$SUMMARY" = "$(printf 'Final result: blocked on the vault lock.\nNothing was merged.')" ]; then
    pass "Summary is the start of the final assistant turn"
else
    fail "Summary is not the final turn (got: $SUMMARY)"
fi
rm -rf "$SB"

SB="$(make_repo_sandbox)"
(cd "$SB/proj" && git checkout -q -b side && printf 's\n' > side.txt && git add side.txt &&
    git -c user.name=t -c user.email=t@example.invalid commit -q -m "feat: side only" &&
    git checkout -q - && git -c user.name=t -c user.email=t@example.invalid merge -q --no-ff side -m "merge: side")
printf 'a1\n' > "$SB/proj/a.txt"
printf 'b1\n' > "$SB/proj/b.txt"
(cd "$SB/proj" && git add a.txt b.txt && git -c user.name=t -c user.email=t@example.invalid commit -q -m 'feat: the session commit ![x](http://example.invalid/p.png)')
printf 'u1\n' > "$SB/proj/unrelated.txt"
printf 'o1\n' > "$SB/proj/old.txt"
{
    printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"start"}}'
    printf '%s\n' 'partial record'
    printf '{"timestamp":"2026-06-17T00:00:30Z","type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"a.txt","old_string":"a0","new_string":"a1"}}]}}\n'
    printf '{"timestamp":"2026-06-17T00:01:00Z","type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"%s/a.txt","old_string":"a0","new_string":"a1"}}]}}\n' "$SB/proj"
    printf '{"timestamp":"2026-06-17T00:02:00Z","type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Write","input":{"file_path":"%s/b.txt","content":"b1"}},{"type":"tool_use","name":"Read","input":{"file_path":"%s/old.txt"}}]}}\n' "$SB/proj" "$SB/proj"
    printf '{"timestamp":"2026-06-17T00:03:00Z","type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Edit","input":{"file_path":"%s/a.txt","old_string":"a1","new_string":"a1"}},{"type":"text","text":"Committed both files."}]}}\n' "$SB/proj"
} > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
NOTE="$(find "$SB/vault" -name '*.md' -print)"
FILES_SEC="$([ -f "$NOTE" ] && note_section "$NOTE" "Files Touched")"
if [ -f "$NOTE" ] && printf '%s\n' "$FILES_SEC" | grep -Fxq -- "- \`a.txt\`" &&
    printf '%s\n' "$FILES_SEC" | grep -Fxq -- "- \`b.txt\`" &&
    printf '%s\n' "$FILES_SEC" | grep -Fq -- "- commit \`" &&
    printf '%s\n' "$FILES_SEC" | grep -Fq -- "\`feat: the session commit ![x](http://example.invalid/p.png)\`" &&
    ! printf '%s\n' "$FILES_SEC" | grep -Eq 'unrelated|old\.txt|before the session|side only' &&
    grep -Fxq 'files_touched: 2' "$NOTE"; then
    pass "Files Touched lists the two edited files and the session commit, not the unrelated dirty files"
else
    fail "Files Touched wrong (got: $FILES_SEC)"
fi
rm -rf "$SB"

SB="$(make_repo_sandbox)"
printf 'u1\n' > "$SB/proj/unrelated.txt"
printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","type":"user","message":{"role":"user","content":"start"}}' > "$SB/transcript.jsonl"
run_hook "$SB" >/dev/null
if [ -z "$(find "$SB/vault" -name '*.md' -print 2>/dev/null)" ] &&
    grep -Fq 'skipped: husk (no content)' "$(log_path_for "$SB/home" "$SB/proj")"; then
    pass "no assistant content on a dirty checkout writes no note"
else
    fail "a dirty checkout with no assistant content still wrote a note"
fi
rm -rf "$SB"

SB="$(make_repo_sandbox)"
printf 'u1\n' > "$SB/proj/unrelated.txt"
run_hook "$SB" >/dev/null
if [ -z "$(find "$SB/vault" -name '*.md' -print 2>/dev/null)" ] &&
    grep -Fq 'skipped: husk (no content)' "$(log_path_for "$SB/home" "$SB/proj")"; then
    pass "a missing transcript on a dirty checkout writes no note"
else
    fail "a missing transcript on a dirty checkout still wrote a note"
fi
rm -rf "$SB"

for pair in "codex-rollout.jsonl:Codex" "antigravity-steps.jsonl:Antigravity"; do
    SB="$(make_repo_sandbox)"
    printf 'u1\n' > "$SB/proj/unrelated.txt"
    cp "$(dirname "$HOOK")/testdata/transcripts/${pair%%:*}" "$SB/transcript.jsonl"
    run_hook "$SB" Stop >/dev/null
    NOTE="$(find "$SB/vault" -name '*.md' -print)"
    if [ -f "$NOTE" ] && note_section "$NOTE" "Files Touched" | grep -Fxq -- "- \`unrelated.txt\`"; then
        pass "${pair##*:} keeps the working-tree diff for Files Touched"
    else
        fail "${pair##*:} lost the working-tree diff for Files Touched"
    fi
    rm -rf "$SB"
done

if (
    . "$(dirname "$HOOK")/../lib/session-transcript.sh"
    for pair in "codex-rollout.jsonl:Codex fixture reply." "antigravity-steps.jsonl:Antigravity fixture reply."; do
        parse_session_transcript "$(dirname "$HOOK")/testdata/transcripts/${pair%%:*}"
        [ "${FINAL_TURN:-}" = "${pair#*:}" ] || exit 1
    done
); then
    pass "Codex and Antigravity parsers return their final turn"
else
    fail "Codex or Antigravity parser lost the final turn"
fi

mode_notes() { find "$1/vault" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' '; }
run_mode() {
    local sb="$1" mode="$2" cfg="$3" payload
    mkdir -p "$sb/proj/.claude"
    if [ "$cfg" != "-" ]; then printf '%s\n' "$cfg" > "$sb/proj/.claude/end-session-wiki.json"; fi
    payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other","hook_event_name":"SessionEnd"}' "$sb/transcript.jsonl" "$sb/proj")
    if [ "$mode" = "-" ]; then
        printf '%s' "$payload" | env -u CLAUDE_END_SESSION_WIKI OSTYPE="linux-gnu" OS="" HOME="$sb/home" LUNA_VAULT_PATH="$sb/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$sb/proj" bash "$HOOK"
    else
        printf '%s' "$payload" | env CLAUDE_END_SESSION_WIKI="$mode" OSTYPE="linux-gnu" OS="" HOME="$sb/home" LUNA_VAULT_PATH="$sb/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$sb/proj" bash "$HOOK"
    fi
}
check_mode() {
    local label="$1" sb got
    sb="$(make_sandbox)"
    run_mode "$sb" "$2" "$3" >/dev/null
    got="$(mode_notes "$sb")"
    if [ "$got" = "$4" ]; then
        if [ -n "${5:-}" ] && ! grep -Fq -- "$5" "$(log_path_for "$sb/home" "$sb/proj")" 2>/dev/null; then
            fail "$label: log lacks '$5'"
        else
            pass "$label"
        fi
    else
        fail "$label: expected $4 note(s), got $got"
    fi
    rm -rf "$sb"
}
check_mode "mode unset, no config: captured" - - 1
check_mode "mode unset, enabled:false: not captured" - '{"enabled":false}' 0
check_mode "mode 0, enabled:true: not captured everywhere" 0 '{"enabled":true}' 0 "env opt-out"
check_mode "mode false, no config: not captured" false - 0 "env opt-out"
check_mode "mode opt-in, no config file: not captured" opt-in - 0 "skipped: opt-in mode, repo not opted in"
check_mode "mode opt-in, config without enabled key: not captured" opt-in '{"dry_run":false}' 0 "skipped: opt-in mode, repo not opted in"
check_mode "mode opt-in, enabled:false: not captured" opt-in '{"enabled":false}' 0
check_mode "mode opt-in, enabled as the string \"true\": not captured" opt-in '{"enabled":"true"}' 0 "skipped: opt-in mode, repo not opted in"
check_mode "mode opt-in, invalid config JSON: not captured" opt-in '{not json' 0 "skipped: opt-in mode, repo not opted in"
check_mode "mode opt-in, enabled:true: captured" opt-in '{"enabled":true}' 1
check_mode "mode OPT-IN (any case), enabled:true: captured" OPT-IN '{"enabled":true}' 1
for spelling in optin opt_in "Opt In"; do
    check_mode "mode $spelling means opt-in: no config, not captured" "$spelling" - 0 "skipped: opt-in mode, repo not opted in"
done
OPT_IN_MODE=1 check_mode "a stray OPT_IN_MODE in the environment changes nothing: captured" - - 1

SB="$(make_sandbox)"
mkdir -p "$SB/other"
run_mode "$SB" opt-in "{\"enabled\":true,\"vault_path\":\"$SB/other\"}" >/dev/null
if [ -n "$(find "$SB/other/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ] && [ "$(mode_notes "$SB")" = "0" ]; then
    pass "mode opt-in, enabled:true: captured into the repo's configured vault"
else
    fail "mode opt-in did not capture into the configured vault_path"
fi
rm -rf "$SB"

if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "SOME FAILED"
exit 1
