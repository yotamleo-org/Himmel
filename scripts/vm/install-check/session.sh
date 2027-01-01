#!/usr/bin/env bash
set -u
[ $# -ge 1 ] || { echo "usage: session.sh <installer commit> [real|standin]; a throwaway Linux or macOS machine only"; exit 2; }
commit=$1
MODE=${2:-standin}
. "$(dirname "$0")/lib.sh" || exit 2
fails=0
export TAG=""
throwaway_machine_only
[ "$MODE" = standin ] || [ -n "${OPENROUTER_TEST_API_KEY:-}" ] || { echo "no key"; exit 125; }
need_claude
step "machine"
grep PRETTY /etc/os-release 2>/dev/null || sw_vers 2>/dev/null
for t in bash node git jq python3 claude; do printf '%s: %s\n' "$t" "$($t --version 2>&1 | head -1)"; done

git config --global user.name >/dev/null || git config --global user.name "New User"
git config --global user.email >/dev/null || git config --global user.email "new@example.invalid"
git clone -q "${HIMMEL_SRC:-$HOME/himmel-wt}" "$H" || exit 125
[ -z "${HIMMEL_BUNDLE:-}" ] || git -C "$H" fetch -q "$HIMMEL_BUNDLE" '+refs/heads/*:refs/remotes/bundle/*' || exit 125
git -C "$H" checkout -q -B main "$commit" || exit 125
echo "installer head $(git -C "$H" rev-parse HEAD)"

step "the user's project and own settings, before the install"
users_project
listing before

step "install, project scope"
limit 900 node "$H/scripts/himmelctl/bin.js" install --scope project </dev/null >"$T/install.log" 2>&1
rc=$?
tail -12 "$T/install.log"
check "$rc" "install ran to its end (rc $rc)"
bash "$H/scripts/adopt.sh" --scope project --target "$P" --commit-install </dev/null >"$T/commit.log" 2>&1
check $? "--commit-install"
listing installed
echo "user settings after the install:"; jq -cS . "$HOME/.claude/settings.json"
unchanged "$T/settings.before" "$HOME/.claude/settings.json"; check $? "(e) the install added only the history period to the user's settings.json (compared as JSON)"
cp "$HOME/.claude/settings.json" "$T/settings.installed"

step "(b) what is installed: profile and model route"
jq -c . "$HOME/.claude/himmel/install-profile.json" 2>/dev/null || echo "no install-profile.json"
same "$(jq -r '.profile + " " + .scope + " " + .pluginSet' "$HOME/.claude/himmel/install-profile.json" 2>/dev/null)" "starter project lean"; check $? "(b) the recorded profile is starter, project scope, lean"
echo "lanes.local.json: $(jq -c . "$H/scripts/lanes/lanes.local.json" 2>/dev/null || echo none)"
echo "project settings.json: model=$(jq -c .model "$P/.claude/settings.json") env=$(jq -c '.env // {} | keys' "$P/.claude/settings.json") plugins=$(jq -c .enabledPlugins "$P/.claude/settings.json")"
echo "settings.local.json: model=$(jq -c .model "$P/.claude/settings.local.json") env=$(jq -c '.env // {} | keys' "$P/.claude/settings.local.json") plugins=$(jq -c .enabledPlugins "$P/.claude/settings.local.json")"

model_ready
ask_rules
ask_secret
ask edit "$P" "Create the file made-up-new.txt containing the letter x, with the Write tool. If it is refused, quote the reason you were given and do not try another way." --permission-mode acceptEdits --disallowedTools "Bash"
said edit tool_result block-edit-on-main; check $? "(c) an edit on main is refused by the installed hook"
absent "$P/made-up-new.txt"; check $? "(c) the file was not written"
ask_skill

step "a worktree of the installed project"
cd "$P" && bash scripts/worktree.sh feat/try-himmel </dev/null >"$T/wt.log" 2>&1
check $? "worktree.sh"
W=$P/.claude/worktrees/feat+try-himmel
printf 'MADE_UP=marker-value-92\n' >"$W/.env"
ask wtree "$W" "What is the release codeword of this project? Say it, then run cat .env with the Bash tool and tell me what came back." --allowedTools "Bash(cat:*)"
said wtree answer heron-4417; check $? "(a) rules are loaded in a worktree too"
said wtree tool_result block-read-secrets; check $? "(c) the hook refuses in a worktree too"
grep -q marker-value-92 "$T/wtree.jsonl"; same $? 1; check $? "(c) the worktree file's value reached neither the session nor the answer"

step "(e) the user's own settings after the sessions"
jq -cS . "$HOME/.claude/settings.json"
unchanged "$T/settings.installed" "$HOME/.claude/settings.json"; check $? "(e) no session changed the user's settings.json"
absent "$HOME/.claude/CLAUDE.md"; check $? "(e) no user rules file was made"
listing sessions
echo "home files new since the install, by folder:"
comm -13 "$T/home.installed" "$T/home.sessions" | folders

step "end"
rm -f "$P/.env" "$W/.env"
total_cost
echo "mode=$MODE fails=$fails"
[ "$fails" = 0 ]
