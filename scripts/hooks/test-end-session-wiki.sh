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

# Crystallizer test seam: point the backgrounded crystallizer at the
# claude STUB (no-op by default) so these tests NEVER spawn a real `claude` /
# bill the Max plan. Exported -> inherited by every `env ... bash "$HOOK"` run.
STUB="$(cd "$(dirname "$0")" && pwd)/testdata/bin/claude-stub.sh"
chmod +x "$STUB" 2>/dev/null || true
export CRYSTALLIZE_CLAUDE_BIN="$STUB"
export HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A
export STUB_MODE="noop"
CRYSTALLIZE_PID_DIR="$(mktemp -d)"
export CRYSTALLIZE_PID_DIR

# Stock macOS has no setsid(1); the signal/timeout cases below launch the hook
# under it. Where it is absent, put a stand-in first on PATH that
# calls setsid(2) then execs in place, so the pid stays the new process-group
# leader exactly as with the real tool. Where the real setsid exists nothing is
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

# Log/marker relocated per-machine, OUTSIDE any repo: mirrors the
# hook's own PROJECT_SLUG derivation exactly (path separators/colon -> "-") so
# tests can compute the expected log/marker path for a given (HOME, proj) pair.
esw_slug() { printf '%s' "$1" | sed 's/[\/\\:]/-/g'; }
log_path_for() { printf '%s/.claude/logs/end-session-wiki/%s.log' "$1" "$(esw_slug "$2")"; }
marker_path_for() { printf '%s/.claude/logs/end-session-wiki/%s.degraded' "$1" "$(esw_slug "$2")"; }

# Build a throwaway vault + project + transcript, run the hook, echo nothing.
# Caller inspects the returned sandbox dir.
make_sandbox() {
    local sb; sb="$(mktemp -d)"
    mkdir -p "$sb/vault" "$sb/proj" "$sb/home"
    # Old timestamp so the >=60s min-duration gate passes.
    printf '%s\n' '{"timestamp":"2026-06-17T00:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"line one\nline two"}]}}' > "$sb/transcript.jsonl"
    printf '%s' "$sb"
}

run_hook() {
    local sb="$1"
    local payload
    payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other","hook_event_name":"%s"}' \
        "$sb/transcript.jsonl" "$sb/proj" "${2:-SessionEnd}")
    # OSTYPE/OS are forced to a non-Windows value so the .sh platform guard
    # (which makes this script a deliberate no-op under a Windows shell)
    # doesn't short-circuit the logic we're exercising. On a
    # Linux/macOS CI this is a no-op; on Windows Git Bash it lets the test run.
    # HOME is sandboxed so the relocated per-machine log never
    # touches the real ~/.claude/logs/end-session-wiki on the dev machine.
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
    # Like run_hook, but a key IS present so the hook attempts the REST PUT,
    # while OBSIDIAN_API_URL points at a closed loopback port so curl fails —
    # exercising the *PUT-failure* fallback branch (the common real-world case
    # where Obsidian is installed but not running), distinct from the no-key one.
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

# --- Case 1: default vault root is .../Documents/luna (regression guard) ------
if grep -q 'Documents/luna/luna' "$HOOK"; then
    fail "default vault root still contains the double-luna bug (Documents/luna/luna)"
else
    pass "default vault root no longer uses Documents/luna/luna"
fi
# Behavioural: the bare ~/Documents/luna default now requires a
# REAL vault (.obsidian marker). With NO such vault the hook must SKIP and not
# materialize a phantom vault; with the marker present it resolves + writes.
# F7a — no marker -> skip, no phantom vault dir created.
SB="$(make_sandbox)"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
RC="$(printf '%s' "$payload" | env -u LUNA_VAULT_PATH -u USERPROFILE OSTYPE="linux-gnu" OS="" HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"; echo $?)"
if [ ! -d "$SB/home/Documents/luna/sessions" ]; then
    pass "F7: no configured luna vault -> hook skips, no phantom vault created"
else
    fail "F7: hook materialized a phantom vault with no .obsidian marker (rc: $RC)"
fi
rm -rf "$SB"
# F7b — with the .obsidian marker, the default resolves to $HOME/Documents/luna
# and writes, exercising the default-resolution line (not just its source text).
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

# --- Case 1c: config.vault_path overrides the LUNA_VAULT_PATH env (precedence) -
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

# --- Case 1d: a leading ~/ in config.vault_path expands to $HOME --------------
# A JSON config value can't rely on shell tilde expansion, so the hook expands a
# leading "~/" itself. HOME is pinned to a sandbox so the note must land under it.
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

# --- Case 2: FS fallback writes a note when no API key is available ----------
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

# --- Case 2b: REST PUT failure falls back to an on-disk write ----------------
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

# --- Case 3: dry-run writes no note file ------------------------------------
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

# --- Case 4: per-repo `vault` NAME routes via the ~/Documents/<name> convention
# A real vault needs an .obsidian/ marker; FS fallback then writes.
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

# --- Case 5: an invalid `vault` NAME is fail-closed — skip, no write anywhere --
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
# I1 regression guard: the skip must NOT trip the EXIT trap's phantom FAILED line.
if grep -q 'FAILED' "$LOG5" 2>/dev/null; then
    fail "skip path logged a phantom FAILED line (HOOK_OK not set)"
else
    pass "skip path leaves no phantom FAILED log line"
fi
rm -rf "$SB"

# --- Case 6: husk-skip — a contentless transcript writes NO note -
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

# --- Case 7: a thinking/tool-only session IS captured (not a husk) -----------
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

# --- Case 8: hook spawns the crystallizer for a non-husk note ----
SB="$(make_sandbox)"
MARK="$SB/marker.txt"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env OSTYPE="linux-gnu" OS="" HOME="$SB/home" LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="success" CRYSTALLIZE_MARKER="$MARK" CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
# Poll up to ~3s for the detached crystallizer to touch the marker.
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if [ -s "$MARK" ]; then pass "crystallizer spawned for a non-husk note"; else fail "crystallizer was not spawned"; fi
rm -rf "$SB"

# --- Case 9: crystallize:false suppresses the spawn --------------------------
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

# --- Case 9b: lane env ------------------------------------------------------------
# The hook never sets the lane itself: a crystallizer it spawns sees exactly the
# launching shell's HIMMEL_API_LANE / HIMMEL_API_ACCOUNT. Without them the hook does
# not spawn and appends ONE skip line (naming both variables and where to set them) to
# the hook log. CRYSTALLIZE_CLAUDE_BIN is a stub in every row.
lane_sandbox() { # sets SB, MARK, WRAP, LOGF
    SB="$(make_sandbox)"; MARK="$SB/marker.txt"
    WRAP="$SB/wrap.sh"
    # shellcheck disable=SC2016  # the stub body is written literally; it expands when the stub runs
    printf '#!/usr/bin/env bash\nprintf "HIMMEL_API_LANE=%%s\\nHIMMEL_API_ACCOUNT=%%s\\nHIMMEL_API_KIND=%%s\\n" "${HIMMEL_API_LANE-<unset>}" "${HIMMEL_API_ACCOUNT-<unset>}" "${HIMMEL_API_KIND-<unset>}" > "$LANE_DUMP"\nexec "%s" "$@"\n' "$STUB" > "$WRAP"
    chmod +x "$WRAP"
    LOGF="$(log_path_for "$SB/home" "$SB/proj")"
}
lane_run() { # <env-assignments...> ; the hook runs inside the sandbox from lane_sandbox
    local payload
    payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
    printf '%s' "$payload" | env "$@" OSTYPE="linux-gnu" OS="" HOME="$SB/home" \
        LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
        CRYSTALLIZE_PID_DIR="$SB/pids" STUB_MODE="success" \
        CRYSTALLIZE_MARKER="$MARK" bash "$HOOK"
}

skip_line() { # <lane> <account> -> the whole skip line the gate writes
    printf 'crystallizer skipped: API lane not ready (llm_backend_api_ready) with HIMMEL_API_LANE=%s, HIMMEL_API_ACCOUNT=%s; accepted values: scripts/lib/llm-backend.sh; set them in the launching shell before claude starts' "$1" "$2"
}

# 9b-1 (RED on main, where the refusal goes to /dev/null): no lane env -> exactly one
# skip line in the hook log naming both lane variables and where to set them.
lane_sandbox
lane_run -u HIMMEL_API_LANE -u HIMMEL_API_ACCOUNT CRYSTALLIZE_CLAUDE_BIN="$STUB"
sleep 0.3
if [ "$(grep -cF "$(skip_line '<unset>' '<unset>')" "$LOGF" 2>/dev/null)" = "1" ]; then
    pass "lane-env: no lane variables -> one skip line in the hook log naming both lane variables and where to set them"
else
    fail "lane-env: no lane variables -> skip line missing, duplicated or unclear in the hook log"
fi
# 9b-1b (regression-only, also passes on main): CRYSTALLIZE_CLAUDE_BIN is set and is no
# bypass: the stub is never called and the note stays mechanical.
NOTE9B="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ ! -s "$MARK" ] && [ -n "$NOTE9B" ] && grep -q '^crystallized: false$' "$NOTE9B"; then
    pass "lane-env: CRYSTALLIZE_CLAUDE_BIN with the lane off is no bypass (stub never called, note stays mechanical)"
else
    fail "lane-env: CRYSTALLIZE_CLAUDE_BIN bypassed the lane gate"
fi
rm -rf "$SB"

# 9b-2: lane env set -> the spawned crystallizer receives both variables unchanged. A and B
# are regression-only; C is RED on main, where the hook's own list leaves it out.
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

# 9b-2a: today's limit. llm_backend_api_ready refuses auto, so the hook skips and says so,
# instead of passing and failing later in the crystallizer.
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

# 9b-2c: auto does not turn the lane on. Lane unset with account auto -> one skip line.
lane_sandbox
lane_run -u HIMMEL_API_LANE HIMMEL_API_ACCOUNT=auto CRYSTALLIZE_CLAUDE_BIN="$STUB"
sleep 0.3
if [ "$(grep -cF "$(skip_line '<unset>' auto)" "$LOGF" 2>/dev/null)" = "1" ] && [ ! -s "$MARK" ]; then
    pass "lane-env: account auto with the lane off -> one skip line, stub never called"
else
    fail "lane-env: account auto with the lane off -> skip line missing or stub called"
fi
rm -rf "$SB"

# 9b-2d: the library cannot be loaded -> its own skip line, exit 0, no crystallizer.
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

# 9b-2e: the gate asks llm_backend_api_ready and nothing about the backend. Lane on, account
# auto and an explicit CRYSTALLIZE_BACKEND=claude-cli skip, although the crystallizer would run
# on the subscription: a chosen outcome, for the signer, until a later change lifts the gate.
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

# 9b-2f: the other direction. Lane on, account C and an explicit CRYSTALLIZE_BACKEND=claude-cli
# reach the crystallizer. RED on main, where the hook's own list leaves C out.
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

# 9b-2b: the backend a lane-on session uses. With the lane on and no explicit
# CRYSTALLIZE_BACKEND the spawned crystallizer keeps the API path (the launcher sees
# HIMMEL_API_KIND=bulk, which only that path sets), so session end never moves a lane-on
# session to the subscription silently; an explicit CRYSTALLIZE_BACKEND=claude-cli wins.
lane_sandbox
LANE_DUMP="$SB/lane.txt"
lane_run -u CRYSTALLIZE_BACKEND HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A LANE_DUMP="$LANE_DUMP" CRYSTALLIZE_CLAUDE_BIN="$WRAP"
i=0; while [ ! -s "$LANE_DUMP" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if grep -qxF 'HIMMEL_API_KIND=bulk' "$LANE_DUMP" 2>/dev/null; then pass "lane-env: a lane-on session keeps the API path at session end (backend rule)"; else fail "lane-env: a lane-on session did not use the API path"; fi
rm -rf "$SB"

# 9b-3 (regression-only: guards the stderr redirect against a naive version of it, passes on
# main): a hook log that cannot be opened for append must not stop the crystallizer.
lane_sandbox
mkdir -p "$LOGF"  # a directory cannot be appended to, and the hook's own log_msg chmod cannot make it writable
lane_run HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A CRYSTALLIZE_CLAUDE_BIN="$STUB"
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if [ -s "$MARK" ]; then pass "lane-env: an unwritable hook log does not stop the crystallizer"; else fail "lane-env: an unwritable hook log stopped the crystallizer"; fi
chmod 755 "$LOGF" 2>/dev/null
rm -rf "$SB"

# --- Case 10: BSD/macOS `date +%s%3N` must not crash the REST-success path (GH#202)
# `%N` is a GNU extension. On BSD date, `+%s%3N` is NOT an error (exit 0, so the
# hook's `|| echo 0` guard never fires) — it yields a non-numeric string like
# `17514160003N`. Under `set +e` the failed `$((END_MS - START_MS))` leaves
# ELAPSED UNSET; the success-path log line `wrote ... (${ELAPSED}ms)` then
# referenced it under `set -u` -> "unbound variable" -> the hook aborted BEFORE
# its success log + crystallizer spawn. Note delivered by the PUT,
# but crystallization silently never fired on macOS. On a GNU box `%3N` works,
# so reaching this needs a `date` shim emitting the BSD-shaped value for `%3N`
# (real date otherwise) — the GNU-host technique from test-compute-duration.sh
# — plus a `curl` shim forcing HTTP 200 so the REST-success
# branch (the only ELAPSED reader) is actually exercised.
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
# Stub curl to report HTTP 200 for the vault PUT (the hook's only curl call),
# so the hook takes the success path that reads ELAPSED.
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
# The crystallizer spawn is line 457 — reached only if line 456's ELAPSED
# reference didn't abort. Poll for the marker the same way as Case 8.
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 30 ]; do sleep 0.1; i=$((i + 1)); done
if [ -s "$MARK" ]; then
    pass "GH#202: crystallizer still spawns after a non-numeric %3N"
else
    fail "GH#202: %3N crash pre-empted the crystallizer spawn"
fi
rm -rf "$SB"

# --- Case 11: unreadable crystallize_rules logs a warning --------
# Fail-open but not invisible: the spawn still happens, but the hook logs the
# expanded path so the operator can see the misconfiguration.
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

# --- Case 12: crystallize_rules plumbs through to the spawned crystallizer -----
# Proves the whole chain: jq field-6 parse -> ~/ expansion -> export -> across
# the detach boundary -> the crystallizer reads the file and injects its content
# into the claude prompt (argv). Same stubbing pattern as Case 8.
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
# Poll up to ~3s for the detached crystallizer to dump its env (like Case 8).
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

# --- Case 13: crystallize_model precedence ------------------------
# Config supplies the DEFAULT model; a CRYSTALLIZE_MODEL already set in the
# launching shell must WIN over the config (per-session operator switch).
# 13a — config only (env unset) -> the config model reaches claude's argv.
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
# 13b — env set in the launching shell -> env wins over the config model.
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

# --- Case 14: a 401 from the target key retries with a sibling vault's key -----
# Multi-vault: when a DIFFERENT vault owns port 27124, the target
# key gets 401. The hook must discover the operator's other vault keys and retry;
# the sibling whose server is bound accepts its own key. `curl` is PATH-shimmed to
# emit 200 ONLY for the OK key (else 401) — no real network, no real Obsidian.
# HOME is sandboxed so only the two fake vaults are discovered.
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
# Seed a STALE degradation marker: a healthy recovery PUT must clear it (the
# self-healing half of the loud flag — an unbroken clear prevents a permanent
# false "DEGRADED" banner after a single bad session).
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
# Redaction (hard requirement): no apiKey value may reach the log.
if grep -q 'sibling-key-B\|primary-key-A' "$LOG14" 2>/dev/null; then
    fail "401-retry: an apiKey value leaked into the log"
else
    pass "401-retry: no apiKey value in the log (redaction holds)"
fi
rm -rf "$SB"

# --- Case 14b: every candidate vault key 401s -> on-disk fallback preserved ----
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
# The loud degradation flag: a persisted marker must be written so a
# SessionStart / where-are-we surface can pick up the silent-disk fallback.
MARKER14B="$(marker_path_for "$SB/home" "$SB/proj")"
if [ -f "$MARKER14B" ] && grep -q 'DEGRADED' "$MARKER14B" 2>/dev/null; then
    pass "401-retry: degradation marker persisted on disk-only fallback"
else
    fail "401-retry: no degradation marker written on disk-only fallback"
fi
# Redaction (hard requirement): no apiKey value in the log OR the marker.
if grep -q 'primary-key-A' "$LOG14B" "$MARKER14B" 2>/dev/null; then
    fail "401-retry: an apiKey value leaked into the log/marker on fallback"
else
    pass "401-retry: no apiKey value in the log or marker (redaction holds)"
fi
rm -rf "$SB"

# --- Case 15: a high-entropy operand is elided; surrounding text survives ----
# The exact real-world shape that wedged the vault autosync: a
# GitHub GraphQL global node ID copied verbatim into a session note tripped
# gitleaks' generic-api-key rule. Command/subcommand/flags/paths must remain
# readable; only the opaque threadId value is replaced.
#
# The three secret-shaped fixture values below are assembled from concatenated
# chunks at runtime, rather than written as single contiguous literals, so no
# realistic-looking secret sits in tracked source (this repo's own gitleaks
# pre-commit gate already passes on these fixtures as plain literals — this is
# hygiene/futureproofing against EXTERNAL scanners, e.g. GitHub push
# protection or a downstream/adopter gitleaks config, not a fix for a live
# leak). The same variables are reused in the negative assertions below so the
# fixture and the assertion can never drift apart.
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

# --- Case 16: an ordinary command with no high-entropy operand is unchanged --
# Negative case: proves the scrubber is not over-aggressive (a scrubber that
# elides everything would still pass Case 15 alone). Uses a command with
# REPEATED internal spaces and a spacing-sensitive quoted argument — a
# scrubber that unconditionally splits-on-whitespace-and-rejoins-with-a-
# single-space (rather than only rewriting a line that actually had a token
# elided) would silently collapse both, passing this case vacuously.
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

# --- Case 17: single-case high-entropy tokens are NOT elided (mixed-case gate)
# Negative coverage for the mixed-case requirement inside is_opaque(): a
# token can clear length (>=20), charset ([A-Za-z0-9_./+=-]), and entropy
# (>=3.8) and STILL survive if it is single-case. Two shapes, excluded for
# different stated reasons:
#   - all-lowercase (the hex-SHA shape) — hex SHAs must stay readable.
#   - ALL-UPPERCASE / SCREAMING_SNAKE — env-var/identifier-style tokens must
#     stay readable.
# Each fixture below was verified offline against the awk is_opaque() gate
# to fail ONLY the mixed-case check (length/charset/entropy all pass) — so
# the ONLY reason either survives is the mixed-case rule; a fixture that
# failed some other gate too would prove nothing.
# This is the regression guard for the PS1 twin's `-notmatch` -> `-cnotmatch`
# fix: case-insensitive `-notmatch` never enforced mixed case at all, and no
# suite had a negative case here to catch it shipping, or to catch it
# regressing back.
#
# Built from concatenated chunks at runtime (see Case 15's TOK_GQL/TOK_KEY/
# TOK_B64 above) so no secret-shaped literal sits in tracked source. The
# SAME variables are reused in the fixture and the assertion so they cannot
# drift apart.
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

# --- Case 18: a STANDALONE padded base64 operand (no key= prefix) is elided --
# Regression guard for the scrub_word() key=value mis-split bug: the function
# used to find the FIRST "=" in a token and treat everything before it as a
# "key=" prefix, testing ONLY the suffix for opacity. A standalone padded
# base64 token's first "=" is its own PADDING, so the tested suffix collapsed
# to "="/"==" — too short to ever clear the length gate — and the secret
# leaked verbatim. Every pre-existing fixture (TOK_B64 above) carries a
# genuine "--blob=" prefix, which hid this. This case has NO key= prefix at
# all: the token appears bare as a positional argument.
#
# Built from concatenated chunks (twin pattern of TOK_GQL/TOK_KEY/TOK_B64
# above) so no secret-shaped literal sits in tracked source.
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

# --- Case 19: a MIXED-CASE opaque prefix before a non-padding "=" is elided
# whole. Case 18's charset-only
# keypart gate is not enough on its own: it accepts ANY alphanumeric prefix,
# so a standalone opaque token whose "=" sits partway through on a
# non-padding boundary — e.g. "AbCdEfGhIjKlMnOpQrStUvWxYz=tail" — is misread
# as key="AbCdEfGhIjKlMnOpQrStUvWxYz" value="tail"; the short suffix again
# never clears the length gate and the whole secret leaks. The fix reuses
# is_opaque() on the keypart itself: a real key/flag/field name is always too
# short to independently clear its own length gate (even a camelCase one
# like the GraphQL "threadId" field, preserved by the existing Case 15
# fixture), so only a keypart that is itself opaque — like this mixed-case,
# high-entropy one — is rejected as a key, and the WHOLE token is tested for
# opacity instead.
#
# Built from concatenated chunks (twin pattern of TOK_GQL/TOK_KEY/TOK_B64
# above) so no secret-shaped literal sits in tracked source.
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

# --- Case 20: SIGTERM mid-run logs "cancelled by signal", not the generic
# unhandled-FAILED line. A PATH-stubbed curl blocks
# so the hook is guaranteed to still be inside the REST PUT when the signal
# arrives; the stub writes a marker file the instant it starts so the test
# waits for real mid-run state instead of guessing a sleep duration. setsid is
# NOT forked here (no enclosing subshell/pipe): $! is the setsid'd bash's own
# pid, which is also the new process-group leader, so `kill -TERM -- -$!`
# reaches both the hook and its blocked curl child directly (the direct
# delivery is what makes bash dispatch the trap immediately instead of
# deferring it until the blocked curl finishes).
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

# --- Case 21b: a silent endpoint (accepts the TCP connection, never answers —
# the production symptom: Obsidian's REST port open but wedged)
# must not hang SessionEnd. A real listener (not a PATH-stubbed curl, so the
# real curl binary's --connect-timeout/--max-time are what's on trial) accepts
# one connection and then never writes a response. Poll for the hook's own
# exit rather than a fixed sleep; if it is still running past the bound, force
# -kill the whole process group (setsid'd, so curl dies with it) so the RED
# run against the unfixed hook terminates instead of hanging the suite.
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

# --- Case 21: dedup guard — two hook runs for the SAME session_id write
# exactly one note (the "must not double-write" clause:
# a pre-signal capture from close-wrapped-worker.sh and the hook's own normal
# SessionEnd run can both fire for the same session). Without the guard the
# second run's ABS_PATH collision handling (-2, -3, ...) means it takes a
# DIFFERENT filename rather than silently overwriting — so an undeduped
# double-write shows up as two note files, not one file written twice.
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

# --- Case 22: claim_capture is atomic under real concurrency ----
# The old already_captured()/mark_captured() pair was check-then-mark: two
# concurrent hook runs for the same session_id could both pass the check
# before either marked, and both write. Extract the ACTUAL functions verbatim
# from the hook (not a reimplementation) and race N parallel callers for the
# same session_id on a scratch CAPTURED_DIR: mkdir is atomic, so exactly one
# must win regardless of scheduling.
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

# --- Case 23: a claim that produced NO note does not block a legitimate retry
# (release_capture: claim_capture now runs up front, before any
# skip check, so an early-exit path that leaves the claim in place would wrongly
# stick "captured" on a session that was never written). First run is a husk
# (no content, no files touched) -> claims, then must skip AND release. Second
# run for the SAME session_id has real content -> must still be free to write.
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

# --- Case 24: SIGTERM mid-run releases the claim, so a retry for the SAME
# session_id still writes a note. A claim taken up front
# that is then cancelled before any note is written must not
# wedge that session_id forever. Blocks curl the same way case 20 does so the
# hook is guaranteed to be inside the REST PUT (claimed, not yet written) when
# TERM arrives, then reruns the SAME session_id (a plain fs-fallback retry,
# no API key) and expects the claim to be free.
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
    fail "HIMMEL-3638/F1: curl stub never started (test setup broken, not a hook bug)"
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
        pass "HIMMEL-3638/F1: TERM mid-run releases the claim; retry for the same session_id writes 1 note"
    else
        fail "HIMMEL-3638/F1: TERM mid-run then retry wrote $NOTE_COUNT24 notes (want 1 — claim was not released)"
    fi
fi
rm -rf "$SB" "$CURL_STUB_DIR"

# --- Case 25: an uncreatable log dir must not block capture --
# claim_capture must treat only an EXISTING claim as already-captured. When
# CAPTURED_DIR itself cannot be created (here: a plain file squats
# ~/.claude/logs, so mkdir -p fails with ENOTDIR), the run must still proceed
# and write the note, best-effort, matching main's prior behaviour.
SB="$(make_sandbox)"
mkdir -p "$SB/home/.claude"
: > "$SB/home/.claude/logs"
run_hook "$SB" >/dev/null
NOTE_COUNT25="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
if [ "$NOTE_COUNT25" = "1" ]; then
    pass "HIMMEL-3638/F2: an uncreatable log dir still writes 1 note"
else
    fail "HIMMEL-3638/F2: an uncreatable log dir wrote $NOTE_COUNT25 notes (want 1 — claim_capture wrongly treated a non-existing-claim mkdir failure as already-captured)"
fi
rm -rf "$SB"

# --- Case 26: codex-1 -- a duplicate caller (claim_capture fails because
# another run already holds the claim) must NOT release that claim on its own
# exit. Pre-claim the slot as if a real winning run is still in flight, then
# run the hook for the SAME session_id (a duplicate loser) and confirm the
# pre-existing claim survives the duplicate's own EXIT trap — otherwise a
# third caller could re-claim and double-write.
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

# --- Case 27: codex-2 -- a pre-upgrade FILE marker (main wrote a plain file,
# not a directory) at the capture slot must still be honored as
# "already captured": claim_capture must not treat a non-directory occupant
# as "no genuine claim" and let the note be written again.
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

# --- Case 28: codex-1 -- an explicit early-exit release must reset
# CLAIMED so the __on_exit/__on_signal trap guard does not redundantly
# release a second time. Reproduce the exact trap guard
# (`[ "$CLAIMED" -eq 1 ] && [ "$WROTE" -eq 0 ] && release_capture`) after an
# explicit _esw_release_early call: without the CLAIMED reset, a retry that
# claims the freed slot in the gap has its claim deleted by the stale guard.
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

# --- Case 29: codex-1 (this round) -- __on_signal releases the claim but
# must ALSO reset CLAIMED, the same discipline _esw_release_early already
# enforces (case 28). Without it, __on_signal's own `exit 0` re-triggers the
# EXIT trap in the SAME process, whose guard sees CLAIMED still 1 and
# releases AGAIN -- deleting a retry's freshly-won claim taken in the gap
# between the two releases.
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
# Shadow the builtin so __on_signal's own `exit 0` returns to us instead of
# killing this test script; CLAIMED must persist as a real variable change
# (not a subshell copy), matching how the real process behaves.
# shellcheck disable=SC2317,SC2329  # invoked indirectly, via the extracted __on_signal calling `exit 0`
exit() { return 0; }
CLAIMED=0
WROTE=0
SESSION_ID="sid29"
claim_capture "$SESSION_ID"
CLAIMED=1
__on_signal 15
unset -f exit
# Simulate a RETRY process re-claiming the same session in the gap between
# __on_signal's release and __on_exit's trap guard -- exactly what happens
# when the signalled process's own __on_exit fires next in the SAME process.
claim_capture "$SESSION_ID"
[ "$CLAIMED" -eq 1 ] && [ "$WROTE" -eq 0 ] && release_capture "$SESSION_ID"
SLUG29="$(_esw_sid_slug "$SESSION_ID")"
if [ -d "$CAPTURED_DIR/$SLUG29" ]; then
    pass "codex-1 (this round): __on_signal resets CLAIMED, so a retry's claim survives the __on_exit trap guard"
else
    fail "codex-1 (this round): __on_signal left CLAIMED set -- the stale __on_exit guard deleted a retry's live claim"
fi
rm -rf "$RACE_DIR29"

if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "SOME FAILED"
exit 1
