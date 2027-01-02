#!/usr/bin/env bash
# test-t3-notes-cadence.sh — every T3 Code thread that finished a turn leaves one note in the vault, whichever agent did the work.
# Promise: a turn of any agent in T3 Code leaves one scanned note, and a private folder, a sub-agent or an unconnected project leaves none.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$ROOT/scripts/luna/t3-notes-cadence.sh"
HOOK="$ROOT/scripts/hooks/end-session-wiki.sh"
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=1; }
check() { local rc=$?; if [ "$rc" -eq 0 ]; then pass "$1"; else fail "$1"; fi; }

command -v gitleaks >/dev/null 2>&1 || export PATH="$ROOT/scripts/hooks/testdata/scanner:$PATH"
TMP="$(mktemp -d -t t3-notes.XXXXXX)" || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home" GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid HIMMELCTL_CACHE_DIR="$TMP/cache"
export HIMMEL_CRONTAB_LOCK="$TMP/crontab.lock" T3_NOTES_CRONTAB="$TMP/bin/crontab" T3_SEND_BIN="$TMP/bin/t3"
unset CLAUDE_CODE_ENTRYPOINT CLAUDE_PROJECT_DIR LUNA_VAULT_PATH CLAUDE_END_SESSION_WIKI HIMMEL_CONFIG_DIR
: > "$GIT_CONFIG_GLOBAL"
STATE="$HOME/.himmel/state/t3-session-notes"
V="$TMP/vault"
ALL="t-antigravity t-claudeAgent t-codex t-grok t-opencode t-side "
mkdir -p "$HOME" "$TMP/bin" "$TMP/t3" "$V/.obsidian"

cat > "$TMP/bin/crontab" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -l ]; then cat "$TMP/cron.tab" 2>/dev/null || { echo "no crontab for t" >&2; exit 1; }; else cat > "$TMP/cron.tab"; fi
EOF
cat > "$TMP/bin/t3" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TMP/asked"
[ ! -e "$TMP/closed" ] || { echo "No running T3 Code server uses /x. Start T3 Code, then retry." >&2; exit 1; }
if [ "\$2" = list ]; then
    f="$TMP/t3/list-\$(printf %s "\$4" | tr / _).json"
    [ -f "\$f" ] || { echo "No T3 Code project matches '\$4'. Pass a project id or a path inside a project." >&2; exit 1; }
    cat "\$f"
else
    jq --argjson n "\$5" 'if \$n == 0 then .messages = [] else . end' "$TMP/t3/show-\$3.json"
fi
EOF
chmod +x "$TMP/bin/crontab" "$TMP/bin/t3"

project() {
    mkdir -p "$TMP/$1/.claude" && git init -q -b main "$TMP/$1" && git -C "$TMP/$1" commit -q --allow-empty -m "chore: start"
    [ -z "$2" ] || jq -n --arg v "$2" '{env:{LUNA_VAULT_PATH:$v},hooks:{SessionEnd:[{hooks:[{type:"command",command:"bash end-session-wiki.sh"}]}]}}' > "$TMP/$1/.claude/settings.local.json"
}
thread() {
    local list now
    list="$TMP/t3/list-$(printf %s "$TMP/$1" | tr / _).json"
    now="$(date -u +%Y-%m-%dT%H:%M:%S.999Z)"
    [ -f "$list" ] || echo '[]' > "$list"
    jq --arg t "$2" --arg r "$3" --arg s "$4" --arg a "$5" --arg p "id-$1" --arg now "${UPDATED:-$now}" \
        'map(select(.threadId != $t)) + [{threadId:$t,latestRunId:$r,status:$s,providerInstanceId:$a,projectId:$p,settled:false,updatedAt:$now}]' \
        "$list" > "$list.new" && mv "$list.new" "$list"
    jq -n --arg m "$6" --arg w "${7:-}" --arg now "${UPDATED:-$now}" --arg start "${STARTED:-2026-06-17T00:00:00.000Z}" \
        '{thread:{createdAt:$start,updatedAt:$now,worktreePath:(if $w == "" then null else $w end)},
          messages:[{role:"user",text:"please do it"},{role:"assistant",text:$m}]}' > "$TMP/t3/show-$2.json"
}
set_up() { node "$ROOT/scripts/himmelctl/lib/state.js" add-target "$TMP/$1" >/dev/null || fail "setup: $1 is not on the list"; }
note_with() { grep -rlF -- "$1" "$V/sessions" 2>/dev/null; }
threads() { find "$V/sessions" -type f | while IFS= read -r file; do sed -n 's/^session_id: //p' "$file"; done | sort | tr '\n' ' '; }
run() { : > "$TMP/asked"; OUT="$(bash "$SUT" run 2>&1)"; RC=$?; }

project game "$V"; project plain ""; project secret "$V"; project outer "$V"
project outer/inner "" && cp "$TMP/outer/.claude/settings.local.json" "$TMP/outer/inner/.claude/"
: > "$TMP/secret/.salus"
for p in game plain secret outer/inner; do set_up "$p"; done

bash "$SUT" arm >/dev/null; check "a: the job is switched on"
grep -q '^\*/5 \* \* \* \* .*# HIMMEL-T3Notes$' "$TMP/cron.tab"; check "a: it runs every five minutes"
case "$(bash "$SUT" status)" in ARMED*) pass "a: status says on" ;; *) fail "a: status says on" ;; esac
bash "$SUT" arm >/dev/null 2>&1; rc=$?; [ "$rc" -eq 3 ]; check "a: a second switch-on is refused"

for agent in claudeAgent codex antigravity grok opencode; do
    thread game "t-$agent" run-1 completed "$agent" "The $agent work is done."
done
UPDATED=2026-06-17T00:00:00.000Z thread game t-before run-1 completed codex "From before the job."
thread game t-busy run-1 running grok "Still at work."
git -C "$TMP/game" worktree add -q -b side "$TMP/side" && echo x > "$TMP/side/new.txt" && git -C "$TMP/side" add new.txt
git -C "$TMP/side" commit -q -m "feat: a door" && echo y > "$TMP/side/new.txt"
thread game t-side run-1 idle grok "The door is built." "$TMP/side"
mkdir -p "$TMP/hidden" && : > "$TMP/hidden/.salus"
thread game t-hidden run-1 completed codex "The blood test is fine." "$TMP/hidden"
thread plain t-plain run-1 completed codex "No vault here."
thread secret t-secret run-1 completed codex "The diagnosis is private."
thread outer t-outer run-1 completed codex "Himmel is not set up here."
cp "$TMP/t3/list-$(printf %s "$TMP/outer" | tr / _).json" "$TMP/t3/list-$(printf %s "$TMP/outer/inner" | tr / _).json"

run; [ "$RC" -eq 0 ]; check "b: the run ends well${OUT:+ ($OUT)}"
for agent in claudeAgent codex antigravity grok opencode; do
    [ "$(note_with "The $agent work is done." | wc -l)" -eq 1 ]; check "b: one note for $agent"
done
note="$(note_with "The door is built.")"
grep -qF 'feat: a door' "$note" && grep -qF 'new.txt' "$note" && grep -qF 'side' "$note"; check "b: a thread in a worktree names its branch, commit and file"
grep -q '^session_id: t-side$' "$note" && grep -Eq '^duration_minutes: [1-9]' "$note"; check "b: the note holds the thread and how long it took"
[ "$(threads)" = "$ALL" ] || { echo "found: $(threads)"; false; }; check "b: no other note: none from before, at work, private, without a vault or of a project around"
grep -q 't-hidden --messages 0 ' "$TMP/asked" && ! grep -q 't-hidden --messages 1' "$TMP/asked"; check "c: the text of a thread in a private folder is not read"
! grep -qF "$TMP/secret" "$TMP/asked" && ! grep -qF "$TMP/plain" "$TMP/asked"; check "c: a private project and one without a vault are not asked about"

run; [ "$(grep -c ' show \|^thread show' "$TMP/asked")" -eq 0 ]; check "d: a second run reads no thread again"
thread game t-grok run-2 completed grok "The second grok turn is done."
run; [ "$(note_with "The second grok turn is done." | wc -l)" -eq 1 ] && [ -z "$(note_with "The grok work is done.")" ] \
    && [ "$(threads)" = "$ALL" ]; check "d: the next turn updates the same note"

ago() { jq -rn --argjson s "$1" 'now - $s | floor | todate | sub("Z"; ".000Z")'; }
ago 400 > "$STATE/since"
STARTED="$(ago 300)" UPDATED="$(ago 290)" thread game t-short run-1 completed codex "Ten seconds of work."
STARTED="$(ago 300)" UPDATED="$(ago 200)" thread game t-long run-1 completed codex "A hundred seconds of work."
run; [ -z "$(note_with "Ten seconds of work.")" ] && [ -n "$(note_with "A hundred seconds of work.")" ] \
    && grep -q '^duration_minutes: 2$' "$(note_with "A hundred seconds of work.")"; check "d: the length of a session ends with its last turn, not when the job runs"

cp "$TMP/game/.claude/settings.local.json" "$TMP/given.json"
jq '.env.CLAUDE_END_SESSION_WIKI = "0"' "$TMP/given.json" > "$TMP/game/.claude/settings.local.json"
thread game t-off run-1 completed codex "Notes are switched off in this project."
run; [ "$RC" -eq 0 ] && [ -z "$(note_with "Notes are switched off in this project.")" ]; check "d: no note when the project's settings switch notes off"
jq 'del(.hooks)' "$TMP/given.json" > "$TMP/game/.claude/settings.local.json"
thread game t-unwired r1 completed codex "This vault is connected without session notes."
run; [ "$RC" -eq 0 ] && [ -z "$(note_with "This vault is connected without session notes.")" ]; check "d: no note for a vault connected without session notes"
cp "$TMP/given.json" "$TMP/game/.claude/settings.local.json"
CLAUDE_END_SESSION_WIKI=opt-in bash "$SUT" arm --force >/dev/null && grep -q '^export CLAUDE_END_SESSION_WIKI=opt-in$' "$HOME/.claude/t3-notes-cadence/t3-notes-cadence.sh"; check "d: the job keeps the switch of the shell it was armed in"
bash "$SUT" arm --force >/dev/null

mkdir -p "$TMP/noscan" && printf '#!/bin/sh\ncat >/dev/null\nexit 3\n' > "$TMP/noscan/gitleaks" && chmod +x "$TMP/noscan/gitleaks"
thread game t-codex run-2 completed codex "Written after the scan works."
PATH="$TMP/noscan:$PATH" run
[ "$RC" -eq 1 ] && [ -z "$(note_with "Written after the scan works.")" ]; check "e: without a working secret scan nothing is saved, and the run says so"
run; [ "$RC" -eq 0 ] && [ -n "$(note_with "Written after the scan works.")" ]; check "e: the next run saves it"

hook() {
    { printf '%s\n' "$2"; printf '{"timestamp":"2026-06-17T00:00:00Z","message":{"role":"assistant","content":[{"type":"text","text":"own hook %s"}]}}\n' "$1"; } > "$TMP/$1.jsonl"
    jq -n --arg s "$1" --arg t "$TMP/$1.jsonl" --arg c "$TMP/game" '{hook_event_name:"SessionEnd",session_id:$s,transcript_path:$t,cwd:$c}' |
        CLAUDE_PROJECT_DIR="$TMP/game" LUNA_VAULT_PATH="$V" bash "$HOOK" >/dev/null 2>&1
}
last() { tail -n 1 "$HOME"/.claude/logs/end-session-wiki/*game.log; }
CLAUDE_CODE_ENTRYPOINT=t3-code hook in-t3 '{}'; [ -z "$(note_with "own hook in-t3")" ]; check "f: Claude's own hook leaves a T3 Code session to the job"
hook codex-t3 '{"type":"session_meta","payload":{"originator":"T3 Code"}}'; case "$(last)" in *"the T3 Code job writes the note"*) pass "f: so does Codex's" ;; *) fail "f: so does Codex's: $(last)" ;; esac
CLAUDE_CODE_ENTRYPOINT=cli hook by-hand '{}'; [ -n "$(note_with "own hook by-hand")" ]; check "f: a session started by hand keeps its hook"

: > "$TMP/closed"
run; [ "$RC" -eq 0 ] && grep -qxF "$TMP/game" "$STATE/covered"; check "g: with T3 Code closed the run is quiet and keeps what it knew"
rm "$TMP/closed"

bash "$SUT" disarm >/dev/null && ! grep -q HIMMEL-T3Notes "$TMP/cron.tab"; check "h: switched off"
CLAUDE_CODE_ENTRYPOINT=t3-code hook after-off '{}'; [ -n "$(note_with "own hook after-off")" ]; check "h: then the agent's own hook writes again"

[ "$FAILED" -eq 0 ] && echo "test-t3-notes-cadence: PASS"
exit "$FAILED"
