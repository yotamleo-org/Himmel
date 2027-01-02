#!/usr/bin/env bash
# test-t3-notes-cadence.sh — every T3 Code thread that finished a turn leaves one note in the vault, whichever agent did the work.
# Promise: a turn of any agent, in T3 Code or in a terminal, leaves one scanned note however short it was, and a private folder, a sub-agent or an unconnected project leaves none.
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
unset CLAUDE_CODE_ENTRYPOINT CLAUDE_PROJECT_DIR LUNA_VAULT_PATH CLAUDE_END_SESSION_WIKI HIMMEL_CONFIG_DIR CODEX_HOME GROK_HOME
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
run; [ -n "$(note_with "Ten seconds of work.")" ]; check "d: ten seconds of work leave a note"
[ -n "$(note_with "A hundred seconds of work.")" ] \
    && grep -q '^duration_minutes: 2$' "$(note_with "A hundred seconds of work.")"; check "d: the length of a session ends with its last turn, not when the job runs"
echo '{"min_duration_seconds":60}' > "$TMP/game/.claude/end-session-wiki.json"
STARTED="$(ago 300)" UPDATED="$(ago 290)" thread game t-short-2 run-1 completed codex "Ten more seconds of work."
run; [ -z "$(note_with "Ten more seconds of work.")" ]; check "d: a shortest length that the project sets still counts"
rm "$TMP/game/.claude/end-session-wiki.json"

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

says() { jq -nc --arg t "$1" --arg at "$(ago "$2")" '{timestamp:$at,type:"response_item",payload:{type:"message",role:"assistant",content:[{type:"output_text",text:$t}]}}'; }
codex_session() {
    mkdir -p "$HOME/.codex/sessions/2027/01/02"
    { jq -nc --arg id "$1" --arg cwd "$2" --arg at "$(ago 20)" --argjson more "$4" '{timestamp:$at,type:"session_meta",payload:({id:$id,cwd:$cwd,originator:"codex-tui",source:"cli",thread_source:"user"} + $more)}'; says "$3" 10; } \
        > "$HOME/.codex/sessions/2027/01/02/rollout-$1.jsonl"
}
gemini_session() {
    local home="$HOME/.gemini/antigravity-cli"
    mkdir -p "$home/brain/$1/.system_generated/logs"
    jq -nc --arg t "$3" --arg at "$(ago 10)" '{step_index:0,type:"USER_INPUT",source:"USER_EXPLICIT",created_at:$at,content:"please do it"}, {step_index:1,type:"PLANNER_RESPONSE",source:"MODEL",status:"DONE",created_at:$at,content:$t}' > "$home/brain/$1/.system_generated/logs/transcript.jsonl"
    python3 -I - "$home/conversation_summaries.db" "$1" "file://$2" "$4" "${5:-0}" "${6:+file://$6}" <<'E'
import json, sqlite3, sys
with sqlite3.connect(sys.argv[1]) as known:
    known.execute("CREATE TABLE IF NOT EXISTS conversation_summaries (conversation_id, workspace_uris, parent_conversation_id, non_top_level)")
    known.execute("INSERT INTO conversation_summaries VALUES (?, ?, ?, ?)", (sys.argv[2], json.dumps([name.replace(" ", "%20") for name in (sys.argv[3], sys.argv[6]) if name]), sys.argv[4], int(sys.argv[5])))
E
}
grok_session() {
    local home="$HOME/.grok/sessions/folder/$1"
    mkdir -p "$home"
    jq -n --arg id "$1" --arg cwd "$2" --arg from "$(ago 20)" --arg to "$(ago 10)" --argjson more "$4" '{info:{id:$id,cwd:$cwd},created_at:$from,updated_at:$to} + $more' > "$home/summary.json"
    jq -nc --arg t "$3" '{type:"system",content:"rules"}, {type:"user",content:[{type:"text",text:"please do it"}]}, {type:"assistant",content:$t}' > "$home/chat_history.jsonl"
}
project "a game" "$V"; set_up "a game"
mkdir -p "$TMP/game/part"
codex_session c-hand "$TMP/game" "Codex by hand." '{}'
codex_session c-t3 "$TMP/game" "Codex from T3 Code." '{"originator":"T3 Code"}'
codex_session c-script "$TMP/game" "Codex in a script." '{"source":"exec"}'
codex_session c-sub "$TMP/game" "Codex as a helper." '{"source":{"subagent":"x"},"thread_source":"subagent"}'
codex_session c-secret "$TMP/secret" "Codex in a private folder." '{}'
codex_session c-plain "$TMP/plain" "Codex without a vault." '{}'
codex_session c-else "$TMP/outer" "Codex in a folder without Himmel." '{}'
codex_session c-side "$TMP/side" "Codex in a worktree." '{}'
gemini_session g-hand "$TMP/a game" "Gemini by hand." ""
gemini_session g-sub "$TMP/game" "Gemini as a helper." g-hand
gemini_session g-script "$TMP/game" "Gemini in a script." "" 1
gemini_session .. "$TMP/game" "Gemini from outside its folder." ""
gemini_session g-beside "$TMP/game" "Gemini beside a private folder." "" 0 "$TMP/secret"
project game/inside "" && set_up game/inside
mkdir -p "$TMP/planted" && echo "gitdir: $TMP/game/.git" > "$TMP/planted/.git"
codex_session c-planted "$TMP/planted" "Codex in a folder that only claims to be a worktree." '{}'
codex_session c-linked "$TMP/game" "Codex through a link." '{}'
mv "$HOME/.codex/sessions/2027/01/02/rollout-c-linked.jsonl" "$TMP/linked.jsonl" && ln -s "$TMP/linked.jsonl" "$HOME/.codex/sessions/2027/01/02/rollout-c-linked.jsonl"
codex_session c-inside "$TMP/game/inside" "Codex in a project without a vault inside one with a vault." '{}'
grok_session k-hand "$TMP/game/part" "Grok by hand." '{"request_id":"1b2c"}'
grok_session k-t3 "$TMP/game" "Grok from T3 Code." '{"request_id":"t3-xai-prompt-1"}'
grok_session k-script "$TMP/game" "Grok in a script." '{"session_kind":"headless"}'
codex_session c-old "$TMP/game" "Codex from before the job." '{}'
touch -t 202001010000 "$HOME/.codex/sessions/2027/01/02/rollout-c-old.jsonl"
: > "$TMP/closed"
run; [ "$RC" -eq 0 ]; check "i: terminal sessions are read without T3 Code${OUT:+ ($OUT)}"
for who in "Codex by hand." "Codex in a worktree." "Gemini by hand." "Grok by hand."; do
    [ "$(note_with "$who" | wc -l)" -eq 1 ]; check "i: one note: $who"
done
for who in "Codex from T3 Code." "Codex in a script." "Codex as a helper." "Codex in a private folder." "Codex without a vault." "Codex in a folder without Himmel." \
    "Codex from before the job." "Gemini as a helper." "Grok from T3 Code." "Grok in a script." "Gemini in a script." "Gemini beside a private folder." "Codex in a project without a vault inside one with a vault." "Codex in a folder that only claims to be a worktree." "Codex through a link." "Gemini from outside its folder."; do
    [ -z "$(note_with "$who")" ]; check "i: no note: $who"
done
[ -f "$STATE/threads/$(python3 -I -c 'import hashlib, sys; sys.stdout.write(hashlib.sha256(sys.argv[1].encode()).hexdigest()[:20])' "$HOME/.codex/sessions/2027/01/02/rollout-c-else.jsonl")" ]; check "i: a session that gets no note is looked at once, not every five minutes"
says "Codex goes on." 5 >> "$HOME/.codex/sessions/2027/01/02/rollout-c-hand.jsonl"
echo broken > "$HOME/.codex/sessions/2027/01/02/rollout-broken.jsonl"
echo '{"type":"session_meta","payload":null}' > "$HOME/.codex/sessions/2027/01/02/rollout-empty.jsonl"
grok_session k-linked "$TMP/game" "Grok with a linked summary." '{}'
mv "$HOME/.grok/sessions/folder/k-linked/summary.json" "$TMP/summary.json" && ln -s "$TMP/summary.json" "$HOME/.grok/sessions/folder/k-linked/summary.json"
codex_session c-nameless "$TMP/game" "Codex without a name." '{"id":""}'
run; [ "$(grep -rl '^session_id: c-hand$' "$V/sessions" | wc -l)" -eq 1 ] && [ -n "$(note_with "Codex goes on.")" ]; check "i: the next turn updates the same note"
[ "$RC" -eq 1 ] && case "$OUT" in *rollout-broken.jsonl*rollout-empty.jsonl* | *rollout-empty.jsonl*rollout-broken.jsonl*) [ -z "$(note_with "Codex without a name.")$(note_with "Grok with a linked summary.")" ] ;; *) false ;; esac; check "i: a file that cannot be read is named and stops no other"
rm "$TMP/closed" "$HOME/.codex/sessions/2027/01/02/rollout-"{broken,empty,c-nameless}.jsonl "$HOME/.grok/sessions/folder/k-linked/"*
jq 'del(.hooks)' "$TMP/given.json" > "$TMP/game/.claude/settings.local.json"
codex_session c-unwired "$TMP/game" "Codex in a vault without session notes." '{}'
run; [ -z "$(note_with "Codex in a vault without session notes.")" ]; check "i: no note in a terminal either for a vault connected without session notes"
cp "$TMP/given.json" "$TMP/game/.claude/settings.local.json"

bash "$SUT" disarm >/dev/null && ! grep -q HIMMEL-T3Notes "$TMP/cron.tab"; check "h: switched off"
CLAUDE_CODE_ENTRYPOINT=t3-code hook after-off '{}'; [ -n "$(note_with "own hook after-off")" ]; check "h: then the agent's own hook writes again"

[ "$FAILED" -eq 0 ] && echo "test-t3-notes-cadence: PASS"
exit "$FAILED"
