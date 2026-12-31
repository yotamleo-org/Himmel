#!/usr/bin/env bash
# evidence: after a compaction, a chief in a T3 thread with an ordinary title is told the path of the state file it put on record and the lines of its live state, and so is a thread that was resumed or started fresh; a terminal chief with a 13 KB live state still gets a restore under Claude Code's 10 KB limit that names the lines of its doc
# verify: fix
# mutate: scripts/hooks/chief-compact-reinject.sh::its Live state starts at line
set -u
# not-shown: that the chief really reads the lines it is told to read, or a real restart of T3 Code (https://docs.claude.com/en/docs/claude-code/hooks)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="${EVIDENCE_REPO:-$PWD}"
hook="$repo/scripts/hooks/chief-compact-reinject.sh"
[ -f "$hook" ] || fail "no restore hook at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev13305.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
doc="$w/demo-chief.md"
printf 'claude\0-n\0demo-chief\0' > "$w/cmdline"
{
    printf '# Demo\n\n## Live state\n\nworkers: N1\n'
    awk 'BEGIN { for (i = 1; i <= 200; i++) printf "queue-note-%03d: a line that only fills the section up to its size.\n", i }'
    printf 'last GO: none\n\n## Results\n\n- LIVE 09:00\n'
} > "$doc"

out="$(env CLAUDE_PID=1 SESSION_NAME_CMDLINE_FILE="$w/cmdline" HIMMEL_CONSOLE_DOC="$doc" bash "$hook")" || fail "the hook failed"
size="$(printf '%s' "$out" | wc -c | tr -d ' ')"
echo "restore output: $size bytes"
[ "$size" -lt 10000 ] || fail "the restore is over the limit, so the chief gets a 2 KB preview"

range="$(printf '%s\n' "$out" | sed -n 's/.*: offset \([0-9]*\), limit \([0-9]*\) (## Live state, .*/\1 \2/p')"
[ -n "$range" ] || fail "the restore does not name the lines of the Live state"
first="${range% *}" count="${range#* }"
echo "named lines: $first, $count lines"
named="$(sed -n "${first},$((first + count - 1))p" "$doc")"
[ "$named" = "$(sed -n '/^## Live state$/,/^last GO:/p' "$doc")" ] || fail "the named lines are not the whole Live state"

thread="mcp:launch:demo-1"
home="$w/home"
state="$w/relaunch note.md"
mkdir -p "$home" "$w/cwd" "$w/handover"
printf '# Relaunch\n\nnotes\n\n## Live state\n\nworkers: N1\nlast GO: none\n' > "$state"
printf 'claude\0--output-format\0stream-json\0' > "$w/t3-cmdline"
printf '777 (claude) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 4242 20\n' > "$w/stat"
printf '%s\n' '{"pid":777,"sessionId":"demo-session","procStart":"4242","entrypoint":"t3-code","name":"Release priorities"}' > "$w/registry.json"
printf '%s\n' '{"hook_event_name":"SessionStart","source":"compact","session_id":"demo-session"}' > "$w/input.json"
python3 -I - "$w/t3.sqlite" "$thread" <<'PY' || fail "the T3 fixture could not be made"
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, active_provider_thread_id TEXT, "
            "archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.execute("CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT)")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, 'pt-1', NULL, NULL, ?)",
            (sys.argv[2], json.dumps({"modelSelection": {"instanceId": "claudeAgent_claude_chief"}})))
con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES ('pt-1', ?, ?)",
            (sys.argv[2], json.dumps({"nativeThreadRef": {"nativeId": "demo-session"}})))
con.commit()
PY

t3_restore() {
    (cd "$w/cwd" && env -u HIMMEL_CONSOLE_DOC -u CLAUDE_CONFIG_DIR -u T3CODE_HOME HOME="$home" HANDOVER_DIR="$w/handover" \
        HANDOVER_REGISTRY="$w/no-registry.json" CLAUDE_PID=777 SESSION_NAME_CMDLINE_FILE="$w/t3-cmdline" \
        SESSION_NAME_REGISTRY_FILE="$w/registry.json" SESSION_NAME_PROC_STAT_FILE="$w/stat" \
        CHIEF_REINJECT_T3_DB="$w/t3.sqlite" bash "$hook" < "$w/input.json")
}
out="$(t3_restore)" || fail "the hook failed in the T3 thread"
echo "T3 thread, nothing on record: ${out:-(silent)}"
case "$out" in *"no state file on record"*) ;; *) fail "a chief thread without a record is not told so" ;; esac

put="$(HOME="$home" bash "$repo/scripts/handover/chief-kit/thread-doc.sh" set --thread "$thread" --doc "$state" 2>&1)"; rc=$?
[ "$rc" = 0 ] || fail "the thread cannot put its state file on record, thread-doc.sh exit $rc: ${put//"$w"/<scratch>}"
out="$(t3_restore)" || fail "the hook failed in the T3 thread"
out_shown="${out//"$w"/<scratch>}"
echo "T3 thread, with a record: ${out_shown:-(silent)}"
case "$out" in *"$state"*"starts at line 5 and has 4 lines"*) ;; *) fail "the restore does not name the state file and its Live state" ;; esac

wired="$(jq -r '.hooks.SessionStart[] | select(any(.hooks[]; .command | contains("/chief-compact-reinject.sh"))) | .matcher' "$repo/.claude/settings.json")"
echo "the hook runs on: $wired"
[ "$wired" = "startup|resume|compact" ] || fail "the settings run the hook on '$wired' and not on 'startup|resume|compact', so a thread that was resumed or started fresh is not told its state file"

for again in resume startup; do
    printf '{"hook_event_name":"SessionStart","source":"%s","session_id":"demo-session"}\n' "$again" > "$w/input.json"
    out="$(t3_restore)" || fail "the hook failed after a $again"
    out_shown="${out//"$w"/<scratch>}"
    echo "T3 thread, $again: ${out_shown:-(silent)}"
    case "$out" in *"$state"*"starts at line 5 and has 4 lines"*) ;; *) fail "after a $again the hook does not name the state file and its Live state" ;; esac
    case "$out" in "This session was started again."*) ;; *) fail "after a $again the hook names the state file but does not say that the session was started again" ;; esac
done

echo "EVIDENCE-CLAIM holds"
