#!/usr/bin/env bash
# Smoke test for scripts/hooks/end-session-wiki.sh.
#
# Usage: bash scripts/hooks/test-end-session-wiki.sh
#
# Contract under test:
#   * The hook ALWAYS exits 0 (failure policy #27 — never block session end).
#   * Default vault root is $HOME/Documents/luna (NOT the historical
#     .../luna/luna double-segment, which was the bug that made every
#     SessionEnd miss the vault).
#   * The note is written straight to disk under <vault>/sessions/YYYY/MM/;
#     curl is never called, whatever write_order the config saved.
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
SCANNER=1; command -v gitleaks >/dev/null 2>&1 || { SCANNER=0; export PATH="${HOOK%/*}/testdata/scanner:$PATH"; }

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

unset CLAUDE_END_SESSION_WIKI HIMMEL_CONFIG_DIR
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
        "$sb/transcript.jsonl" "${3:-$sb/proj}" "${2:-SessionEnd}")
    printf '%s' "$payload" | \
        env HOME="$sb/home" \
            LUNA_VAULT_PATH="$sb/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="${RUN_PROJECT:-$sb/proj}" \
        bash "$HOOK"
    echo "$?"
}

test_secret_scan() {
    local sb cred note
    [ "$SCANNER" = 1 ] || { echo "SKIP: no gitleaks here, so the row for the secret scan did not run"; return 0; }
    sb="$(make_sandbox)"
    cred="alice:example-$(printf 'pass%s' word)"
    printf '{"timestamp":"2026-06-17T00:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"Tried curl -u %s https://x.example now."}]}}\n' "$cred" > "$sb/transcript.jsonl"
    run_hook "$sb" >/dev/null
    note="$(find "$sb/vault" -name '*.md' -print)"
    if [ -f "$note" ] && grep -Fxq 'Tried curl -u (removed by the secret scan) https://x.example now.' "$note" && ! grep -Fq "$cred" "$note"; then
        pass "a saved note holds nothing the secret scan refuses"
    else
        fail "a saved note holds a secret the secret scan refuses, or no note was saved"
    fi
    rm -rf "$sb"
}
test_secret_scan

test_unreadable_scan_report() {
    local sb said
    sb="$(make_sandbox)"
    said="$(PATH="$(dirname "$HOOK")/testdata/scanner:$PATH" GITLEAKS_STUB_RC=1 GITLEAKS_STUB_OUT='[{"Secret":' run_hook "$sb" 2>&1)"
    if [ -z "$(find "$sb/vault" -name '*.md' -print)" ] && grep -Fq 'session note was NOT saved' <<< "$said"; then
        pass "no note is saved when the report of the secret scan cannot be read"
    else
        fail "a note was saved although the report of the secret scan cannot be read"
    fi
    said="$(cat "$(log_path_for "$sb/home" "$sb/proj")")"
    if grep -Fq 'the report of the secret scan cannot be read' <<< "$said" && ! grep -Fq 'write failed' <<< "$said"; then
        pass "the log names the secret scan and no failed write"
    else
        fail "the log does not name the secret scan, or it names a write that was never tried"
    fi
    rm -rf "$sb"
}
test_unreadable_scan_report

test_no_scan_no_note() {
    local sb said bin dir tool why dirs log
    for why in "gitleaks is not installed" "the secret scan by gitleaks failed"; do
        sb="$(make_sandbox)"
        bin="$sb/bin"
        mkdir "$bin"
        IFS=: read -ra dirs <<< "$PATH"
        for dir in "${dirs[@]}"; do
            for tool in "$dir"/*; do
                [ -x "$tool" ] && [ "${tool##*/}" != gitleaks ] && [ ! -e "$bin/${tool##*/}" ] && ln -s "$tool" "$bin/"
            done
        done
        [ "$why" = "the secret scan by gitleaks failed" ] && ln -s "$(dirname "$HOOK")/testdata/scanner/gitleaks" "$bin/"
        said="$(PATH="$bin" GITLEAKS_STUB_RC=1 GITLEAKS_STUB_ERR=$'unable to load gitleaks config: the text it was given\n' run_hook "$sb" 2>&1 >/dev/null)"
        if [ -z "$(find "$sb/vault" -name '*.md' -print)" ]; then pass "no note is saved: $why"; else fail "a note was saved unscanned: $why"; fi
        case "$said" in
            *$'\n'*) fail "more than one line is said: $said" ;;
            *"session note was NOT saved: $why"*) pass "one line says so: $why" ;;
            *) fail "the line does not name the cause '$why' (got: $said)" ;;
        esac
        [ "$why" = "gitleaks is not installed" ] || if log="$(cat "$(log_path_for "$sb/home" "$sb/proj")")"; [[ "$log" == *"gitleaks cannot load its rules file"* && "$log" != *"the text it was given"* ]]; then
            pass "the log names the rules file and holds nothing the scanner wrote"
        else
            fail "the log does not name the rules file, or it holds the scanner's own words"
        fi
        rm -rf "$sb"
    done
}
test_no_scan_no_note

test_harness_fixture() {
    local name="$1" fixture="$2" event="$3" reply="$4" sb note log wrong
    sb="$(make_sandbox)"
    { printf '\npartial record\n'; cat "$(dirname "$HOOK")/testdata/transcripts/$fixture"; } > "$sb/transcript.jsonl"
    wrong="$(
        . "$(dirname "$HOOK")/../lib/session-transcript.sh"
        parse_session_transcript "$sb/transcript.jsonl" >/dev/null
        [ "$LAST_ASSISTANT" = "$reply" ] || printf ' assistant-text'
        [ "$COMMANDS" = "git status --short" ] || printf ' shell-command'
        [ "$FIRST_TS" = "2026-06-17T00:00:00Z" ] || printf ' start-time'
        [ "$TRANSCRIPT_READABLE" -eq 1 ] || printf ' readable'
        [ "$HAS_CONTENT" -eq 1 ] || printf ' has-content'
    )" || wrong="${wrong:- parser}"
    if [ -z "$wrong" ]; then
        pass "$name parser returns assistant text, shell command, and start time"
    else
        fail "$name parser got a wrong value for:$wrong"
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
{ cat "$(dirname "$HOOK")/testdata/transcripts/codex-rollout.jsonl"; printf '{"type":"response_item","payload":"made-up text"}\n%.0s' 1 2; } > "$SB/transcript.jsonl"
PARSER_ERR="$(
    . "$(dirname "$HOOK")/../lib/session-transcript.sh"
    parse_session_transcript "$SB/transcript.jsonl" 2>&1 >/dev/null
)"
if [ "$(grep -c '^session-transcript: Codex command extraction: jq: error' <<< "$PARSER_ERR")" -eq 1 ] &&
    ! grep -Fq 'made-up text' <<< "$PARSER_ERR"; then
    pass "Codex parser says once that a command could not be read, without the record's text"
else
    fail "Codex parser hid a failed command extraction, repeated it or printed the record: $PARSER_ERR"
fi
rm -rf "$SB"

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

if grep -q 'Documents/luna/luna' "$HOOK"; then
    fail "default vault root still contains the double-luna bug (Documents/luna/luna)"
else
    pass "default vault root no longer uses Documents/luna/luna"
fi
SB="$(make_sandbox)"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
RC="$(printf '%s' "$payload" | env -u LUNA_VAULT_PATH HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"; echo $?)"
if [ ! -d "$SB/home/Documents/luna/sessions" ]; then
    pass "F7: no configured luna vault -> hook skips, no phantom vault created"
else
    fail "F7: hook materialized a phantom vault with no .obsidian marker (rc: $RC)"
fi
rm -rf "$SB"
SB="$(make_sandbox)"
mkdir -p "$SB/home/Documents/luna/.obsidian"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
RC="$(printf '%s' "$payload" | env -u LUNA_VAULT_PATH HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"; echo $?)"
if [ -n "$(find "$SB/home/Documents/luna/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "default vault root resolves to \$HOME/Documents/luna (real vault)"
else
    fail "default did not write under \$HOME/Documents/luna (last rc line: $RC)"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude" "$SB/cfgvault" "$SB/envvault" "$SB/home/.claude"
printf '{"vaults":{"cfg":"%s"}}\n' "$SB/cfgvault" > "$SB/home/.claude/luna-vaults.json"
printf '{"vault_path":"%s"}\n' "$SB/cfgvault" > "$SB/proj/.claude/end-session-wiki.json"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env HOME="$SB/home" LUNA_VAULT_PATH="$SB/envvault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"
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
mkdir -p "$SB/proj/.claude" "$SB/home/.claude"
printf '{"vaults":{"mine":"~/myvault"}}\n' > "$SB/home/.claude/luna-vaults.json"
printf '{"vault_path":"~/myvault"}\n' > "$SB/proj/.claude/end-session-wiki.json"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env -u LUNA_VAULT_PATH HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"
if [ -n "$(find "$SB/home/myvault/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
    pass "config.vault_path leading ~/ expands to \$HOME/myvault"
else
    fail "config.vault_path ~/ did not expand under \$HOME/myvault"
fi
rm -rf "$SB"

SB="$(make_sandbox)"
RC="$(run_hook "$SB")"
if [ "$RC" = "0" ]; then pass "hook exits 0 (disk write)"; else fail "hook exit was $RC, expected 0"; fi
NOTE="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)"
if [ -n "$NOTE" ]; then
    pass "disk write produced a note ($(basename "$NOTE"))"
else
    fail "disk write produced no note under $SB/vault/sessions"
fi
if grep -q 'local fs' "$(log_path_for "$SB/home" "$SB/proj")" 2>/dev/null; then
    pass "log records the local-fs write"
else
    fail "log does not mention the local-fs write"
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

run_hook_curlshim() {
    local sb="$1" payload
    mkdir -p "$sb/shim" "$sb/vault/.obsidian/plugins/obsidian-local-rest-api"
    printf '{"apiKey":"planted-key"}\n' > "$sb/vault/.obsidian/plugins/obsidian-local-rest-api/data.json"
    printf '#!/bin/sh\necho called >> "%s/curl.log"\nprintf 204\n' "$sb" > "$sb/shim/curl"
    chmod +x "$sb/shim/curl"
    payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' \
        "$sb/transcript.jsonl" "$sb/proj")
    printf '%s' "$payload" | \
        env HOME="$sb/home" PATH="$sb/shim:$PATH" \
            LUNA_VAULT_PATH="$sb/vault" OBSIDIAN_API_KEY="dummy-key" CLAUDE_PROJECT_DIR="$sb/proj" \
        bash "$HOOK"
    echo "$?"
}
for ORDER in unset disk-first rest-first sideways; do
    SB="$(make_sandbox)"
    mkdir -p "$SB/proj/.claude" "$SB/home/.claude/logs/end-session-wiki"
    [ "$ORDER" = unset ] || printf '{"write_order":"%s"}\n' "$ORDER" > "$SB/proj/.claude/end-session-wiki.json"
    printf 'stale\n' > "$(marker_path_for "$SB/home" "$SB/proj")"
    RC="$(run_hook_curlshim "$SB")"
    if [ "$RC" = "0" ] && [ -n "$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | head -1)" ]; then
        pass "write_order $ORDER: the note is written to disk"
    else
        fail "write_order $ORDER: no note on disk (rc $RC)"
    fi
    if [ ! -e "$SB/curl.log" ]; then pass "write_order $ORDER: curl is never called"; else fail "write_order $ORDER: curl was called"; fi
    if [ ! -e "$(marker_path_for "$SB/home" "$SB/proj")" ]; then pass "write_order $ORDER: a stale degraded marker is cleared"; else fail "write_order $ORDER: the degraded marker was left"; fi
    rm -rf "$SB"
done

SB="$(make_sandbox)"
: > "$SB/vault/sessions"
RC="$(run_hook "$SB" 2>"$SB/err")"
if [ "$RC" = "0" ] && grep -F 'session note was NOT saved' "$SB/err" >/dev/null; then
    pass "a failed disk write warns on stderr and still exits 0"
else
    fail "a failed disk write: rc $RC, stderr: $(cat "$SB/err")"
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
printf '%s' "$payload" | env -u LUNA_VAULT_PATH HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"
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
RC="$(printf '%s' "$payload" | env -u LUNA_VAULT_PATH HOME="$SB/home" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" bash "$HOOK"; echo $?)"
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
printf '%s' "$payload" | env HOME="$SB/home" LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="success" CRYSTALLIZE_MARKER="$MARK" CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
if [ -s "$MARK" ]; then pass "crystallizer spawned for a non-husk note"; else fail "crystallizer was not spawned"; fi
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude"
MARK="$SB/marker.txt"
printf '%s\n' '{"enabled":true,"crystallize":false}' > "$SB/proj/.claude/end-session-wiki.json"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env HOME="$SB/home" LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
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
    printf '%s' "$payload" | env "$@" HOME="$SB/home" \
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
    i=0; while [ ! -s "$LANE_DUMP" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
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
cp -R "$ESW_SCRIPTS/guardrails" "$SB/tree/guardrails"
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
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
if [ -s "$MARK" ]; then
    pass "lane-env: lane on, C, explicit claude-cli -> the crystallizer runs"
else
    fail "lane-env: lane on, C, explicit claude-cli -> the crystallizer did not run"
fi
rm -rf "$SB"

lane_sandbox
LANE_DUMP="$SB/lane.txt"
lane_run -u CRYSTALLIZE_BACKEND HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A LANE_DUMP="$LANE_DUMP" CRYSTALLIZE_CLAUDE_BIN="$WRAP"
i=0; while [ ! -s "$LANE_DUMP" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
if grep -qxF 'HIMMEL_API_KIND=bulk' "$LANE_DUMP" 2>/dev/null; then pass "lane-env: a lane-on session keeps the API path at session end (backend rule)"; else fail "lane-env: a lane-on session did not use the API path"; fi
rm -rf "$SB"

lane_sandbox
mkdir -p "$LOGF"
lane_run HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A CRYSTALLIZE_CLAUDE_BIN="$STUB"
i=0; while [ ! -s "$MARK" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
if [ -s "$MARK" ]; then pass "lane-env: an unwritable hook log does not stop the crystallizer"; else fail "lane-env: an unwritable hook log stopped the crystallizer"; fi
chmod 755 "$LOGF" 2>/dev/null
rm -rf "$SB"

SB="$(make_sandbox)"
mkdir -p "$SB/proj/.claude" "$SB/home"
printf '%s\n' '{"enabled":true,"crystallize_rules":"~/missing-rules.md"}' > "$SB/proj/.claude/end-session-wiki.json"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"t","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" | env HOME="$SB/home" \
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
printf '%s' "$payload" | env HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="success" CRYSTALLIZE_ENV_DUMP="$ENVD12" CRYSTALLIZE_ARGV_DUMP="$ARGVD12" \
    CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
i=0; while [ ! -s "$ENVD12" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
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
printf '%s' "$payload" | env -u CRYSTALLIZE_MODEL HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="success" CRYSTALLIZE_ARGV_DUMP="$ARGVD13" \
    CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
i=0; while [ ! -s "$ARGVD13" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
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
printf '%s' "$payload" | env CRYSTALLIZE_MODEL="env-switch-model" HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
    STUB_MODE="success" CRYSTALLIZE_ARGV_DUMP="$ARGVD13" \
    CRYSTALLIZE_PID_DIR="$SB/pids" bash "$HOOK"
i=0; while [ ! -s "$ARGVD13" ] && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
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

TOK_GQL="PRRT_kwDO$(printf 's8Xn5mB3%.0s' 1 2)"
TOK_KEY="api-Live_8$(printf 'JxQ2mN7pR4%.0s' 1 2 3)"
TOK_B64="$(printf 'AbCdEfGhIj01234567%.0s' 1 2)+/=="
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

TOK_HEX_LOWER="$(printf 'f3a9c81b4e72d065%.0s' 1 2 3 | cut -c1-40)"
TOK_SCREAM_UPPER="API_TOKEN_$(printf '9XQ2M7B4R6LW3%.0s' 1 2)"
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

TOK_B64_STANDALONE="$(printf 'QwErTyUiOp01357924%.0s' 1 2)+/=="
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

TOK_MIXED_PREFIX="$(printf 'AbCdEfGhIjKlMnOp%.0s' 1 2)"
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
GIT_MARKER="$SB/git-started"
GIT_STUB_DIR=$(mktemp -d -t esw-git-stub.XXXXXX) || { echo "test-end-session-wiki: mktemp -d failed" >&2; exit 1; }
cat > "$GIT_STUB_DIR/git" <<'GITSTUB'
#!/usr/bin/env bash
[ "${1:-}" = "-C" ] || exit 1
: > "$GIT_MARKER_FILE"
sleep 2
exit 1
GITSTUB
chmod +x "$GIT_STUB_DIR/git"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"sigtest","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" > "$SB/payload.json"
env HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" CLAUDE_PROJECT_DIR="$SB/proj" GIT_MARKER_FILE="$GIT_MARKER" \
    PATH="$GIT_STUB_DIR:$PATH" \
    setsid bash "$HOOK" < "$SB/payload.json" &
HOOK_PID=$!
i=0
while [ ! -e "$GIT_MARKER" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
done
if [ ! -e "$GIT_MARKER" ]; then
    fail "git stub never started (test setup broken, not a hook bug)"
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
rm -rf "$SB" "$GIT_STUB_DIR"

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
GIT_MARKER="$SB/git-started"
GIT_STUB_DIR=$(mktemp -d -t esw-git-stub24.XXXXXX) || { echo "test-end-session-wiki: mktemp -d failed" >&2; exit 1; }
cat > "$GIT_STUB_DIR/git" <<'GITSTUB'
#!/usr/bin/env bash
[ "${1:-}" = "-C" ] || exit 1
: > "$GIT_MARKER_FILE"
sleep 2
exit 1
GITSTUB
chmod +x "$GIT_STUB_DIR/git"
payload=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"f1test","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
printf '%s' "$payload" > "$SB/payload.json"
env HOME="$SB/home" \
    LUNA_VAULT_PATH="$SB/vault" CLAUDE_PROJECT_DIR="$SB/proj" GIT_MARKER_FILE="$GIT_MARKER" \
    PATH="$GIT_STUB_DIR:$PATH" \
    setsid bash "$HOOK" < "$SB/payload.json" &
HOOK_PID=$!
i=0
while [ ! -e "$GIT_MARKER" ] && [ "$i" -lt 100 ]; do
    sleep 0.1
    i=$((i + 1))
done
if [ ! -e "$GIT_MARKER" ]; then
    fail "F1: git stub never started (test setup broken, not a hook bug)"
    kill -TERM -- -"$HOOK_PID" 2>/dev/null
    wait "$HOOK_PID" 2>/dev/null
else
    kill -TERM -- -"$HOOK_PID" 2>/dev/null
    wait "$HOOK_PID" 2>/dev/null
    payload2=$(printf '{"transcript_path":"%s","cwd":"%s","session_id":"f1test","reason":"other"}' "$SB/transcript.jsonl" "$SB/proj")
    printf '%s' "$payload2" | \
        env HOME="$SB/home" \
            LUNA_VAULT_PATH="$SB/vault" OBSIDIAN_API_KEY="" CLAUDE_PROJECT_DIR="$SB/proj" \
        bash "$HOOK" >/dev/null
    NOTE_COUNT24="$(find "$SB/vault/sessions" -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' ')"
    if [ "$NOTE_COUNT24" = "1" ]; then
        pass "F1: TERM mid-run releases the claim; retry for the same session_id writes 1 note"
    else
        fail "F1: TERM mid-run then retry wrote $NOTE_COUNT24 notes (want 1 — claim was not released)"
    fi
fi
rm -rf "$SB" "$GIT_STUB_DIR"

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
    env HOME="$SB/home" \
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
    env HOME="$SB/home" \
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
    printf '{"timestamp":"2026-06-17T00:02:30Z","type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Write","input":{"file_path":"%s/listed/blood-test.md","content":"x"}},{"type":"tool_use","name":"Edit","input":{"file_path":"%s/marked/deep/diagnosis.md"}}]}}\n' "$SB" "$SB"
} > "$SB/transcript.jsonl"
mkdir -p "$SB/listed" "$SB/marked/deep" "$SB/home/.config/claude-glm"
: > "$SB/marked/.salus"
printf '%s\n' "$SB/listed" > "$SB/home/.config/claude-glm/phi-roots"
run_hook "$SB" >/dev/null
NOTE="$(find "$SB/vault" -name '*.md' -print)"
FILES_SEC="$([ -f "$NOTE" ] && note_section "$NOTE" "Files Touched")"
if [ -f "$NOTE" ] && grep -Fxq -- "- \`a.txt\`" <<< "$FILES_SEC" &&
    grep -Fxq -- "- \`b.txt\`" <<< "$FILES_SEC" &&
    grep -Fq -- "- commit \`" <<< "$FILES_SEC" &&
    grep -Fq -- "\`feat: the session commit ![x](http://example.invalid/p.png)\`" <<< "$FILES_SEC" &&
    ! grep -Eq 'unrelated|old\.txt|before the session|side only' <<< "$FILES_SEC" && ! grep -Eq 'blood-test|diagnosis' "$NOTE" &&
    grep -Fxq 'files_touched: 2' "$NOTE"; then
    pass "Files Touched lists the two edited files and the session commit, not the unrelated dirty files or files in private health folders"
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
    if [ -f "$NOTE" ] && grep -Fxq -- "- \`unrelated.txt\`" < <(note_section "$NOTE" "Files Touched"); then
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

left_out_sandbox() {
    SB="$(make_repo_sandbox)"
    mkdir -p "$SB/listed dir" "$SB/proj/marked/deep" "$SB/home/.config/claude-glm"
    : > "$SB/proj/marked/.salus"
    mkdir -p "$SB/proj/two words"
    : > "$SB/proj/two words/.salus"
    printf 'x\n' > "$SB/proj/two words/namesix.md"
    printf '%s\n' "$SB/listed dir" > "$SB/home/.config/claude-glm/phi-roots"
    printf 'x\n' > "$SB/proj/marked/deep/nameone.md"
    (cd "$SB/proj" && git add marked "two words" && git -c user.name=t -c user.email=t@example.invalid commit -q -m "add") || return 1
    printf 'y\n' > "$SB/proj/marked/deep/nameone.md"
    printf 'y\n' > "$SB/proj/two words/namesix.md"
    printf 'u1\n' > "$SB/proj/unrelated.txt"
}
left_out_transcript() {
    local agent="$1" text
    text="$(printf 'All done.\nI read %s/listed dir/namefour.md too.\nSee "marked/deep/namefive.md".\nAnd two words/nameseven.md as well.\nAnd %s/proj/two words.\nThe rest is in docs/plan.md.' "$SB" "$SB")"
    set -- "cat $SB/proj/marked/deep/nameone.md" "cp '$SB/listed dir/nametwo.md' ." \
        "cat marked/deep/namethree.md" "git status --short"
    case "$agent" in
        Claude) jq -cn --arg t "$text" '
            {timestamp:"2026-06-17T00:00:00Z",type:"user",message:{role:"user",content:"start"}},
            ($ARGS.positional[] | {timestamp:"2026-06-17T00:00:01Z",type:"assistant",message:{role:"assistant",content:[{type:"tool_use",name:"Bash",input:{command:.}}]}}),
            {timestamp:"2026-06-17T00:00:02Z",type:"assistant",message:{role:"assistant",content:[{type:"tool_use",name:"Edit",input:{file_path:"marked/deep/nameone.md"}},{type:"tool_use",name:"Edit",input:{file_path:"two words/namesix.md"}},{type:"tool_use",name:"Edit",input:{file_path:"unrelated.txt"}},{type:"text",text:$t}]}}' --args "$@" ;;
        Codex) jq -cn --arg t "$text" '
            {timestamp:"2026-06-17T00:00:00Z",type:"session_meta",payload:{id:"made-up"}},
            ($ARGS.positional[] | {timestamp:"2026-06-17T00:00:01Z",type:"response_item",payload:{type:"function_call",name:"exec_command",arguments:({cmd:.}|tojson)}}),
            {timestamp:"2026-06-17T00:00:02Z",type:"response_item",payload:{type:"message",role:"assistant",content:[{type:"output_text",text:$t}],phase:"final_answer"}}' --args "$@" ;;
        Antigravity) jq -cn --arg t "$text" '
            {created_at:"2026-06-17T00:00:00Z",type:"USER_INPUT",source:"USER_EXPLICIT",status:"DONE",step_index:0,content:"start"},
            ($ARGS.positional[] | {created_at:"2026-06-17T00:00:01Z",type:"PLANNER_RESPONSE",source:"MODEL",status:"DONE",step_index:1,tool_calls:[{name:"run_command",args:{CommandLine:.}}]}),
            {created_at:"2026-06-17T00:00:02Z",type:"PLANNER_RESPONSE",source:"MODEL",status:"DONE",step_index:2,content:$t}' --args "$@" ;;
    esac > "$SB/transcript.jsonl"
}
left_out_line="This session also worked in a private folder. Its name is left out here on purpose."
for agent in Claude Codex Antigravity; do
    left_out_sandbox || { fail "$agent: no sandbox for the left-out folders"; continue; }
    left_out_transcript "$agent"
    run_hook "$SB" Stop >/dev/null
    NOTE="$(find "$SB/vault" -name '*.md' -print)"
    if [ -f "$NOTE" ] && ! grep -Eq 'name(one|two|three|four|five|six|seven)|listed dir|two words|marked' "$NOTE"; then
        pass "$agent: no section of the note names a left-out folder"
    else
        fail "$agent: the note names a left-out folder: $(grep -En 'name(one|two|three|four|five|six|seven)|listed dir|two words|marked' "$NOTE" 2>&1)"
    fi
    if [ -f "$NOTE" ] && grep -Fxq -- "- \`unrelated.txt\`" < <(note_section "$NOTE" "Files Touched") && grep -Fxq 'files_touched: 1' "$NOTE" &&
        grep -Fxq 'git status --short' "$NOTE" && grep -Fxq '> All done.' "$NOTE" && grep -Fxq '> The rest is in docs/plan.md.' "$NOTE" &&
        grep -Fxq "worktree: $SB/proj" "$NOTE"; then
        pass "$agent: the other files, commands and lines stay"
    else
        fail "$agent: the note lost something else: $(cat "$NOTE" 2>&1)"
    fi
    if [ -f "$NOTE" ] && [ "$(grep -Fxc "$left_out_line" "$NOTE")" = 1 ]; then
        pass "$agent: the note says once that the session also worked in a private folder"
    else
        fail "$agent: the note does not say once that a private folder was left out"
    fi
    rm -rf "$SB"
done

SB="$(make_repo_sandbox)"
git -C "$SB/proj" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "start"
jq -cn '
    {timestamp:"2026-06-17T00:00:00Z",type:"user",message:{role:"user",content:"start"}},
    {timestamp:"2026-06-17T00:02:00Z",type:"assistant",message:{role:"assistant",content:[{type:"tool_use",name:"Edit",input:{file_path:"marked/a.md"}},{type:"text",text:"All done."}]}}' > "$SB/transcript.jsonl"
mkdir -p "$SB/proj/marked" && : > "$SB/proj/marked/.salus"
run_hook "$SB" Stop >/dev/null
NOTE="$(find "$SB/vault" -name '*.md' -print)"
if [ -f "$NOTE" ] && grep -Fxq "$left_out_line" "$NOTE" && grep -Fxq 'files_touched: 0' "$NOTE" && ! grep -q marked "$NOTE"; then
    pass "a private folder that stood only in the file list is mentioned without its name"
else
    fail "a private folder that stood only in the file list left no word: $(cat "$NOTE" 2>&1)"
fi
rm "$SB/proj/marked/.salus" && rm -r "$SB/vault/sessions"
run_hook "$SB" Stop >/dev/null
NOTE="$(find "$SB/vault" -name '*.md' -print)"
if [ -f "$NOTE" ] && ! grep -Fq "$left_out_line" "$NOTE" && grep -Fxq -- "- \`marked/a.md\`" "$NOTE"; then
    pass "a note without a private folder says nothing about one"
else
    fail "a note without a private folder is wrong: $(cat "$NOTE" 2>&1)"
fi
rm -rf "$SB"

SB="$(make_repo_sandbox)"
for folder in health 'R&D' 'patient(2024)' 'Smith,John' 'Befunde-Ärzte' "Mum's letters" open/deep/inner worktree lessons crystallized '📁 mine'; do
    mkdir -p "$SB/proj/$folder" && : > "$SB/proj/$folder/.salus"
done
mkdir -p "$SB/proj/open/health-check" "$SB/far/away/Listed One"
filtered() {
    HOME="$SB/home" python3 -I -B "$(dirname "$HOOK")/../lib/left_out_paths.py" "${KNOWN:-1}" "$SB/far/away/Listed One
$SB/home/at home
$SB/Gone Dir
$SB/lost/deep dir
$SB/proj/open/listed-here" "${SESSION:-$SB/proj}" "$@"
}
ln -s "$SB/proj" "$SB/link" && ln -s "$SB" "$SB/round about"
while IFS= read -r line; do
    if [ "$(printf '%s\n' "$line" | filtered)" = "(folder left out)" ]; then
        pass "left out: $line"
    else
        fail "a private folder is named: $line"
    fi
done <<EOF
wrote health/x.md
wrote **health/x.md**
wrote *health/x.md*
wrote _health/x.md_
wrote **health**/x.md
see @health/x.md
wrote $(printf '\342\200\236')health/x.md$(printf '\342\200\234')
wrote «health/x.md»
wrote …health/x.md
wrote (health)
wrote [x](health/x.md)
wrote [[health]]
--out=health/x.md
wrote HEALTH/x.md
wrote ./open/../health/x.md
wrote open//deep/inner/x.md
the folder health is done
wrote R&D/x.md
wrote R&amp;D/x.md
wrote R%26D/x.md
wrote R\\&D/x.md
wrote patient(2024)/x.md
wrote patient\\(2024\\)/x.md
wrote Smith,John/x.md
"Befunde-\\303\\204rzte/x.md"
{"text":"wrote Befunde-\\u00c4rzte/x.md"}
{"text":"done\\nhealth/x.md"}
wrote Befunde-$(printf 'A\314\210')rzte/x.md
wrote befunde–ärzte/x.md
wrote Mum’s letters/x.md
wrote Mum's\\ letters/x.md
wrote open\\deep\\inner\\x.md
wrote $SB/proj/health/x.md
wrote $SB/far/away/Listed One/x.md
wrote away/listed one
wrote hea$(printf '\342\200\213')lth/x.md
wrote 📁 mine/x.md
{"text":"wrote \\ud83d\\udcc1 mine/x.md"}
{"text":"done\\n~/at home/x.md"}
wrote ~/at%20home
wrote _~/at home/x.md_
{"path":"~\\/at home"}
wrote ../Gone Dir/x.md
wrote ../lost/./deep dir/x.md
wrote ../round about/Gone Dir/x.md
wrote $SB/link/open/listed-here/x.md
wrote lessons/x.md
EOF
while IFS= read -r line; do
    if [ "$(printf '%s\n' "$line" | filtered)" = "$line" ]; then
        pass "stays: $line"
    else
        fail "a line without a private folder is gone: $line"
    fi
done <<EOF
wrote open/x.md
wrote **open/health-check/x.md** in _one_ go
see @someone about healthy food, 50% of it
cat "open/deep/x.md" && git status --short
wrote my-health/x.md and health.md
> [!note]- Raw conversation
type: session
worktree: $SB/proj
ai-first: true
crystallized: false
duration_minutes: 12
## Lessons
open/%00 and open/\\ud83d\\ude00 and open/\\000
EOF
if [ "$(printf 'wrote listed-here/x.md\nwrote plan.md\n' | SESSION="$SB/link/open" filtered)" = "(folder left out)
wrote plan.md" ]; then
    pass "a session that came through a link still leaves the listed folder out"
else
    fail "a session that came through a link names a listed folder"
fi
mkdir -p "$SB/work/proj/work" && : > "$SB/work/proj/work/.salus" && git init -q "$SB/work/proj"
if [ "$(printf 'worktree: %s\nwrote work/x.md\n' "$SB/work/proj" | SESSION="$SB/work/proj" filtered)" = "worktree: $SB/work/proj
(folder left out)" ]; then
    pass "the folder of the session stays when a private folder in it has the name of a folder above"
else
    fail "the folder of the session is lost"
fi
while IFS= read -r line; do
    if [ "$(printf '%s\n' "$line" | KNOWN=0 filtered)" = "(folder left out)" ]; then
        pass "with unreadable lists left out: $line"
    else
        fail "with unreadable lists this path stays: $line"
    fi
done <<'EOF'
cat /_secret
cd ../_secret
cat "patient(2024)/.env"
cat 'patient 2024'/'.env'
cat "/📁 mine"
cat "a-/-b"
cat notes_.txt
EOF
if [ "$(printf 'written by the hook (epic 7 / task 26)\n' | KNOWN=0 filtered)" = "written by the hook (epic 7 / task 26)" ]; then
    pass "with unreadable lists a stroke between two words is no path"
else
    fail "with unreadable lists a stroke between two words is taken for a path"
fi
mkdir -p "$SB/wt/main/.git" "$SB/wt/tree/sub" && : > "$SB/wt/main/.salus" && ln -s "$SB/wt/tree/sub" "$SB/proj/shortcut"
for main in "$SB/wt/main" ../main; do
    printf 'gitdir: %s/.git/worktrees/x\n' "$main" > "$SB/wt/tree/.git"
    if [ "$(printf 'wrote shortcut/x.md\nfine\n' | filtered)" = "(folder left out)
fine" ]; then
        pass "a link into a worktree of a private folder is left out"
    else
        fail "a link into a worktree of a private folder is named ($main)"
    fi
done
mkdir -p "$SB/other/📁" "$SB/other/decoy" "$SB/proj/way∕📁" && : > "$SB/other/📁/.salus" && ln -s "$SB/other" "$SB/proj/way"
if [ "$(printf 'wrote way/📁/x.md\nwrote way/decoy/x.md\n' | filtered)" = "(folder left out)
wrote way/decoy/x.md" ]; then
    pass "a folder with a slash-like sign in its name does not stand in for a private one"
else
    fail "a folder with a slash-like sign in its name stands in for a private one"
fi
ln -s "$SB/proj/open" "$SB/inner"
if [ "$(printf 'wrote lessons/x.md\nwrote plan.md\n' | SESSION="$SB/inner" filtered)" = "(folder left out)
wrote plan.md" ]; then
    pass "a session that came through a link into a folder of the project finds the project"
else
    fail "a session that came through a link into a folder of the project does not find the project"
fi
mkdir -p "$SB/proj/odd/deep" "$SB/proj/loop" && ln -s . "$SB/proj/loop/a" && ln -s . "$SB/proj/loop/a$(printf '\342\200\213')"
python3 -c 'print("gitdir: /" + "a/" * 1000 + ".git/worktrees/x")' > "$SB/proj/odd/deep/.git"
if [ "$(python3 -c 'print("wrote loop/" + "a/" * 18 + "x.md\nfine")' | filtered | tail -n 1)" = fine ]; then
    pass "a git file that leads very deep and links in a circle do not stop the filter"
else
    fail "a git file that leads very deep or links in a circle stop the filter"
fi
mkdir -p "$SB/proj/odd/sub" "$SB/proj/odd/round" && ln -s "$SB/no-such-file" "$SB/proj/odd/sub/.git"
printf 'gitdir: %s/.git/worktrees/x\n' "$SB/proj/odd/round" > "$SB/proj/odd/round/.git"
if [ "$(python3 -c 'print("open/../" * 30000); print("\\" * 200000 + "x"); print("fine")' | filtered | tail -n 1)" = fine ]; then
    pass "a planted git file and very long lines do not stop the filter"
else
    fail "a planted git file or a very long line stops the filter"
fi
seconds_for() {
    local began=$SECONDS
    python3 -c "print(('open/../' * $1 + 'zz ') * $2)" | filtered > /dev/null
    echo $((SECONDS - began))
}
short="$(seconds_for 1 99000)"
long="$(seconds_for 99 1000)"
if [ "$long" -le $((short * 2 + 3)) ]; then
    pass "a line of long ways back and forth takes no longer than one of short ways"
else
    fail "a line of long ways back and forth takes $long s, one of short ways $short s"
fi
talk="$(printf '## Summary\n\nThe filter writes (folder left out).\n')"
if [ "$(printf '%s\n' "$talk" | filtered note)" = "$talk" ]; then
    pass "a note that only talks about the filter does not say that a private folder was left out"
else
    fail "a note that only talks about the filter says that a private folder was left out"
fi
if [ "$(printf 'see /usr\nwrote %s/x.md\n' "$SB/far/away/Listed One" | python3 -I -B "$(dirname "$HOOK")/../lib/left_out_paths.py" 1 "$SB/far/away/Listed One" "")" = "see /usr
(folder left out)" ]; then
    pass "without a session folder the listed folders are still left out"
else
    fail "without a session folder the filter does not work"
fi
rm -rf "$SB"

no_note_line="no session note: this session ran inside a folder marked to stay out of the notes"
for agent in Claude Codex Antigravity; do
    for place in "marked/deep:." "two words:." "../listed dir:." "sub:marked"; do
        left_out_sandbox && left_out_transcript "$agent" && mkdir -p "$SB/proj/sub"
        said="$(RUN_PROJECT="$SB/proj/${place#*:}" run_hook "$SB" Stop "$SB/proj/${place%%:*}" 2>&1)"
        if [ -z "$(find "$SB/vault" -type f -print)" ] && [ "$said" = "end-session-wiki: $no_note_line
0" ]; then
            pass "$agent: no note for a session in a left-out folder (${place%%:*}, started in ${place#*:}), and one line says why"
        else
            fail "$agent: a session in a left-out folder (${place%%:*}, started in ${place#*:}) left a note or no line: $said"
        fi
        rm -rf "$SB"
    done
done

left_out_sandbox && left_out_transcript Codex
rm -f "$SB/home/.config/claude-glm/phi-roots" && mkdir "$SB/home/.config/claude-glm/phi-roots"
run_hook "$SB" Stop >/dev/null
NOTE="$(find "$SB/vault" -name '*.md' -print)"
if [ -f "$NOTE" ] && ! grep -Eq 'name(one|two|three|four|five)|unrelated|plan\.md' "$NOTE" && grep -Fxq 'git status --short' "$NOTE"; then
    pass "with a list that cannot be read every path is left out"
else
    fail "with a list that cannot be read a path stayed in the note"
fi
rm -rf "$SB"

check_mode() {
    local label="$1" mode="$2" list="$3" config="$4" expected="$5" at="${6:-proj}" start="${7:-proj}" sb project actual
    sb="$(make_sandbox)"
    mkdir -p "$sb/home/.claude" "$sb/proj/.claude" "$sb/other" "$sb/$at" "$sb/$start"
    project="$(cd "$sb/proj" && pwd -P)"
    case "$list" in
        chosen) list="$(jq -cn --arg p "$project" '{opt_in:[$p]}')" ;;
        mixed) list="$(jq -cn --arg p "$project" '{opt_in:[$p,42]}')" ;;
        parent) list="$(jq -cn --arg p "${project%/proj}" '{opt_in:[$p]}')" ;;
        tilde)
            mv "$sb/proj" "$sb/home/proj"
            ln -s "$sb/home/proj" "$sb/proj"
            list='{"opt_in":["/elsewhere","~/proj"]}' ;;
        relative) list="$(jq -cn --arg p "$project" '{opt_in:[$p,"proj"]}')" ;;
        slash) list="$(jq -cn --arg p "$project/" '{opt_in:[$p]}')" ;;
        homebare)
            mv "$sb/proj" "$sb/home/proj"
            ln -s "$sb/home/proj" "$sb/proj"
            list='{"opt_in":["~/"]}' ;;
        noloader)
            mkdir -p "$sb/copy"
            cp -R "$(dirname "$HOOK")" "$sb/copy/hooks"
            cp -R "$(dirname "$HOOK")/../lib" "$sb/copy/lib"
            cp -R "$(dirname "$HOOK")/../guardrails" "$sb/copy/guardrails"
            rm "$sb/copy/lib/load-dotenv.sh"
            list='-' ;;
        confdir)
            mkdir -p "$sb/home/.himmel/himmel.conf"
            list='-' ;;
        danglink)
            mkdir -p "$sb/home/.himmel"
            ln -s "$sb/nowhere" "$sb/home/.himmel/himmel.conf"
            list='-' ;;
        dangdir)
            ln -s "$sb/nowhere" "$sb/home/.himmel"
            list='-' ;;
        inner)
            git -C "$sb/proj/sub" init -q
            list="$(jq -cn --arg p "$project" '{opt_in:[$p]}')" ;;
        subrepo)
            git -C "$sb/proj" init -q
            list="$(jq -cn --arg p "$project/sub" '{opt_in:[$p]}')" ;;
        conf)
            mkdir -p "$sb/home/.himmel"
            printf 'CLAUDE_END_SESSION_WIKI=opt-in\n' > "$sb/home/.himmel/himmel.conf"
            list='-' ;;
        alias)
            mv "$sb/proj" "$sb/real"
            ln -s "$sb/real" "$sb/proj"
            list="$(jq -cn --arg p "$(cd "$sb/real" && pwd -P)" '{opt_in:[$p]}')" ;;
    esac
    if [ "$config" = vault ]; then
        config="$(jq -cn --arg p "$sb/other" '{vault_path:$p}')"
        list="$(jq -c --arg p "$sb/other" '.vaults.other = $p' <<<"$list")"
    fi
    if [ "$list" != "-" ]; then printf '%s\n' "$list" > "$sb/home/.claude/luna-vaults.json"; fi
    if [ "$config" != "-" ]; then printf '%s\n' "$config" > "$sb/proj/.claude/end-session-wiki.json"; fi
    (
        if [ "$mode" = "-" ]; then unset CLAUDE_END_SESSION_WIKI; else export CLAUDE_END_SESSION_WIKI="$mode"; fi
        if [ -d "$sb/copy" ]; then HOOK="$sb/copy/hooks/end-session-wiki.sh"; fi
        RUN_PROJECT="$sb/$start" run_hook "$sb" SessionEnd "$sb/$at" >/dev/null
    )
    actual="$(cd "$sb" && find vault other -type f -name '*.md' | cut -d/ -f1)"
    if [ "$actual" = "$expected" ]; then pass "$label"; else fail "$label: expected [$expected], got [$actual]"; fi
    rm -rf "$sb"
}
check_mode "unset captures by default" - - - vault
check_mode "0 disables even a chosen project" 0 chosen '{"enabled":true}' ""
check_mode "false disables even a chosen project" false chosen - ""
check_mode "opt-in rejects a missing registry" opt-in - - ""
check_mode "opt-in rejects a checkout choosing itself" opt-in '{"opt_in":["/elsewhere"]}' '{"enabled":true}' ""
check_mode "opt-in rejects broken JSON" opt-in '{' - ""
check_mode "opt-in rejects malformed entries even with a match" opt-in mixed - ""
check_mode "opt-in respects a chosen project's veto" opt-in chosen '{"enabled":false}' ""
check_mode "opt-in captures in the configured vault" opt-in chosen vault other
check_mode "OPT-IN uses the physical project path" OPT-IN alias - vault
for mode in opt_in optin "opt in"; do
    check_mode "$mode spelling leaves an unlisted project out" "$mode" '{"opt_in":["/elsewhere"]}' - ""
    check_mode "$mode spelling captures a chosen project" "$mode" chosen - vault
done
check_mode "opt-in leaves out a session outside the chosen project" opt-in chosen - "" proj-copy
check_mode "opt-in captures a session below the chosen project" opt-in chosen - vault proj/sub
check_mode "opt-in captures a session started in a subfolder of a chosen project" opt-in chosen - vault proj/sub proj/sub
check_mode "opt-in captures a session started below a listed parent folder" opt-in parent - vault proj proj
check_mode "a veto in the project holds for a start in a subfolder" opt-in chosen '{"enabled":false}' "" proj/sub proj/sub
check_mode "a subfolder start uses the project's configured vault" opt-in chosen vault other proj/sub proj/sub
check_mode "opt-in leaves out a start in a folder with the same beginning" opt-in chosen - "" proj-copy proj-copy
check_mode "opt-in reads a ~/ line beside other lines" opt-in tilde - vault
check_mode "opt-in rejects a relative entry even with a match" opt-in relative - ""
check_mode "opt-in from himmel.conf alone leaves an unlisted project out" - conf - ""
check_mode "the process env wins over himmel.conf" 1 conf - vault
check_mode "opt-in captures a listed subfolder of a repository" opt-in subrepo - vault proj/sub proj/sub
check_mode "a veto at the repository root holds for a listed subfolder" opt-in subrepo '{"enabled":false}' "" proj/sub proj/sub
check_mode "opt-in reads a line with a closing slash" opt-in slash - vault
check_mode "opt-in selects nothing from a bare ~/ line" opt-in homebare - ""
check_mode "a config loader that is missing captures nothing" - noloader - ""
check_mode "the process env still counts without the config loader" 1 noloader - vault
check_mode "a settings file that cannot be read captures nothing" - confdir - ""
check_mode "a settings link without a target captures nothing" - danglink - ""
check_mode "a settings folder link without a target captures nothing" - dangdir - ""
check_mode "an inner repository keeps its own vault choice under a listed folder" opt-in inner vault vault proj/sub proj/sub
check_mode "a veto above an inner repository still holds" opt-in inner '{"enabled":false}' "" proj/sub proj/sub
check_mode "1 keeps the default capture" 1 - - vault
check_mode "an unknown value captures nothing" opt-inn - - ""

if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
fi
echo "SOME FAILED"
exit 1
