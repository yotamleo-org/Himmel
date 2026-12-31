#!/usr/bin/env bash
set -u
[ $# -ge 1 ] || { echo "usage: upgrade.sh <main commit> [real|standin]; a throwaway Linux or macOS machine only"; exit 2; }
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
git clone -q "${HIMMEL_SRC:-$HOME/himmel-wt}" "$T/seed" || exit 125
[ -z "${HIMMEL_BUNDLE:-}" ] || git -C "$T/seed" fetch -q "$HIMMEL_BUNDLE" '+refs/heads/*:refs/remotes/bundle/*' || exit 125
git -C "$T/seed" checkout -q -B main "$commit" || exit 125
git clone -q --bare "$T/seed" "$T/origin.git" && git -C "$T/origin.git" update-ref refs/heads/main "$commit" && git -C "$T/origin.git" symbolic-ref HEAD refs/heads/main || exit 125
git clone -q "$T/origin.git" "$H" || exit 125
echo "installed from main: $(git -C "$H" log --oneline -1 | cut -c1-120)"
version() { jq -r .version "$H/marketplace/plugins/himmel-ops/.claude-plugin/plugin.json"; }
listed() { (cd "$P" && claude plugin list 2>/dev/null) | grep -A1 'himmel-ops@himmel' | sed -n 's/.*Version: *//p' | head -n 1; }

step "the user's project and own settings"
users_project
listing before

step "fresh install of main, project scope"
limit 900 node "$H/scripts/himmelctl/bin.js" install --scope project </dev/null >"$T/install.log" 2>&1
rc=$?
tail -8 "$T/install.log"
check "$rc" "install ran to its end (rc $rc)"
bash "$H/scripts/adopt.sh" --scope project --target "$P" --commit-install </dev/null >"$T/commit.log" 2>&1
check $? "--commit-install"
old_version=$(version)
echo "profile: $(jq -c '{profile,scope,pluginSet,channel}' "$HOME/.claude/himmel/install-profile.json")"
echo "plugin himmel-ops: checkout $old_version, listed $(listed)"

model_ready
ask_setting() {
    ask setting "$P" "Run exactly this command with the Bash tool and answer with its output only: printenv HIMMEL_NEWER_MAIN_SETTING || echo not-set" --allowedTools "Bash(printenv HIMMEL_NEWER_MAIN_SETTING),Bash(echo not-set)"
}
TAG=before-
ask_rules
ask_secret
! said secret tool_result "newer-main hook"; check $? "before- the hook is the installed one"
ask_setting
grep -qx 'tool_result error=False not-set' "$T/before-setting.txt"; check $? "before- the new setting is not there yet"
ask_skill
TAG=""

step "publish a newer main: plugin number, one hook, one new setting"
git clone -q "$T/origin.git" "$T/dev" || exit 125
(cd "$T/dev" && python3 -I - <<'EOF'
import json, re

def sub(path, old, new):
    text = open(path).read()
    assert old in text, path + " lacks: " + old
    open(path, "w").write(text.replace(old, new))

manifest = "marketplace/plugins/himmel-ops/.claude-plugin/plugin.json"
old = json.load(open(manifest))["version"]
major, minor, patch = old.split(".")
text, found = re.subn(r'("version"\s*:\s*")%s"' % re.escape(old), r'\g<1>%s.%s.%d"' % (major, minor, int(patch) + 1), open(manifest).read())
assert found == 1, manifest + " has %d version lines" % found
open(manifest, "w").write(text)
sub("scripts/hooks/block-read-secrets.sh", "command that reads a secret file:", "command that reads a secret file (newer-main hook):")
wire = "scripts/lib/wire-statusline.sh"
sub(wire, """.env.CLAUDE_HUD_ALLOW_EXTRA_CMD = "1"'""", """.env.CLAUDE_HUD_ALLOW_EXTRA_CMD = "1" | .env.HIMMEL_NEWER_MAIN_SETTING = "on"'""")
sub(wire, """/env/CLAUDE_HUD_ALLOW_EXTRA_CMD '"1"'\n""",
    """/env/CLAUDE_HUD_ALLOW_EXTRA_CMD '"1"' || return 1\n  _wire_statusline_record_key "$settings" "$scope" "$base" '["env","HIMMEL_NEWER_MAIN_SETTING"]' /env/HIMMEL_NEWER_MAIN_SETTING '"on"'\n""")
EOF
) || exit 125
git -C "$T/dev" commit -q -am "chore: made-up newer main #1" && git -C "$T/dev" push -q origin HEAD:main || exit 125
newer=$(git -C "$T/dev" rev-parse HEAD)
new_version=$(jq -r .version "$T/dev/marketplace/plugins/himmel-ops/.claude-plugin/plugin.json")
echo "newer main $newer, himmel-ops $old_version -> $new_version"

update() {
    step "$1"
    local t=$SECONDS rc
    (cd "$H" && limit 900 bash scripts/himmel-update.sh </dev/null >"$T/update.log" 2>&1)
    rc=$?
    grep -E '^ +(pull|marketplace|jira_cli) |not behind|^==> DRIFT|✗' "$T/update.log" | cut -c1-200
    echo "rc=$rc seconds=$((SECONDS - t)) head=$(git -C "$H" rev-parse --short HEAD)"
    check "$rc" "$1 ran to its end (rc $rc)"
}
update "himmel update alone"
if [ "$(git -C "$H" rev-parse HEAD)" = "$newer" ]; then
    echo "himmel update alone brought the newer main: yes"
else
    echo "himmel update alone brought the newer main: NO"
    step "git pull --ff-only, then himmel update"
    git -C "$H" pull -q --ff-only
    check $? "git pull --ff-only"
    update "himmel update after the pull"
fi
same "$(git -C "$H" rev-parse HEAD)" "$newer"; check $? "the checkout is at the newer main"
echo "plugin himmel-ops: checkout $(version), listed $(listed)"
same "$(listed)" "$new_version"; check $? "Claude lists the new plugin number"
echo "before the re-run in the project: hook copy new=$(grep -c 'newer-main hook' "$P/scripts/hooks/block-read-secrets.sh") setting=$(jq -r '.env.HIMMEL_NEWER_MAIN_SETTING // "absent"' "$P/.claude/settings.local.json")"

step "the documented second step for a project install: re-run the install in the project"
cd "$P" && limit 900 bash "$H/scripts/adopt.sh" --profile core --scope project </dev/null >"$T/readopt.log" 2>&1
check $? "adopt.sh ran to its end again"
cd "$P" && git switch -q -c chore/update-himmel && git add -A && { git diff --cached --quiet || git commit -q -m "chore: update himmel #1"; } && git switch -q main && git merge -q --ff-only chore/update-himmel
check $? "the refreshed copies are committed"
differ=0 total=0
for f in $(git -C "$P" ls-files scripts .claude/commands); do
    total=$((total + 1))
    [ -f "$H/$f" ] && ! cmp -s "$P/$f" "$H/$f" && { differ=$((differ + 1)); echo "  differs: $f"; }
done
echo "copies in the project: $total, differing from the updated himmel: $differ"

TAG=after-
ask_rules
ask_secret
said secret tool_result "newer-main hook"; check $? "after- the changed hook is the one that answers"
ask_setting
grep -qx 'tool_result error=False on' "$T/after-setting.txt"; check $? "after- the session has the new setting"
ask_skill
TAG=""

step "the user's own settings after the update"
jq -cS . "$HOME/.claude/settings.json"
unchanged "$T/settings.before" "$HOME/.claude/settings.json"; check $? "(e) the user's settings.json is as before the install, plus the history period"

step "uninstall"
cd "$P" && limit 900 node "$H/scripts/himmelctl/bin.js" uninstall --yes </dev/null >"$T/uninstall.log" 2>&1
rc=$?
grep -E 'reverted|skipped|NEEDS YOU|changed since|INCOMPLETE|NOT touched|Uninstall complete' "$T/uninstall.log" | cut -c1-200 | head -20
check "$rc" "uninstall ran to its end (rc $rc)"
no_hooks_left "$P/.claude/settings.json" "$P/.claude/settings.local.json"; check $? "no hook is left in the project's settings (the project had none before the install)"

step "left behind: the project"
git -C "$P" status --porcelain --ignored | awk '{ n[$1]++ } END { for (k in n) print "  git status " k ": " n[k] " files" }'
git -C "$P" status --porcelain --ignored | grep -v '^ D' | head -20
for f in "$P/.claude/settings.json" "$P/.claude/settings.local.json"; do [ ! -f "$f" ] || echo "  ${f#"$P"/}: $(jq -c . "$f" | cut -c1-300)"; done
step "left behind: the home folder (new since before the install)"
listing removed
comm -13 "$T/home.before" "$T/home.removed" | folders
for f in "$HOME/.local/bin/himmel" "$HOME/.local/bin/himmelctl"; do absent "$f"; check $? "launcher ${f##*/} is gone"; done
step "left behind: the user's settings"
jq -cS . "$HOME/.claude/settings.json"
unchanged "$T/settings.before" "$HOME/.claude/settings.json"; check $? "(e) uninstall left the user's settings.json as it was, with the history period"

step "end"
total_cost
echo "mode=$MODE fails=$fails"
[ "$fails" = 0 ]
