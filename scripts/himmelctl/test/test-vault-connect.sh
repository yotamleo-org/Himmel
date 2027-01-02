#!/usr/bin/env bash
# Promise: a project is connected to a notes vault the user already has, and every file that was in it stays as it was.
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel) || exit 1
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
. "$repo_root/scripts/lib/hermetic-path.sh"
. "$repo_root/scripts/lib/canon-path.sh"
. "$repo_root/scripts/lib/sha256-bin.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
vaults_js="$repo_root/scripts/himmelctl/lib/vaults.js"

fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok: $1"; }
command -v node >/dev/null 2>&1 || fail "node required"
command -v jq >/dev/null 2>&1 || fail "jq required"
command -v gitleaks >/dev/null 2>&1 || fail "gitleaks required"
[ -n "$_SHA256_CMD" ] || fail "sha256sum or shasum required"
node_bin=$(command -v node)

work_raw=$(mktemp -d -t himmelctl-vault.XXXXXX) || fail "mktemp failed"
trap 'rm -rf "$work_raw"' EXIT
work=$(canon_path_native "$work_raw") || fail "cannot canonicalise $work_raw"

export HOME="$work/home"
mkdir -p "$HOME/.claude" || fail "cannot create $HOME"
export CLAUDE_CONFIG_DIR="$HOME/.claude"
export HIMMELCTL_CACHE_DIR="$work/cache" HIMMEL_LUNA_CONFIG_PATH="$work/cache/luna-config.json"
export HIMMEL_PROVENANCE_DIR="$work/prov"
export HIMMELCTL_INTERACTIVE=0 HIMMELCTL_UI_HANDOFF=0
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
unset HIMMEL_REPO HANDOVER_DIR HIMMELCTL_REPO_ROOT LUNA_VAULT_PATH HIMMEL_CONFIG_DIR XDG_CONFIG_HOME CLAUDE_END_SESSION_WIKI
{ git config --global user.name t && git config --global user.email t@example.invalid && git config --global init.defaultBranch main; } || fail "git config failed"

core_bin="$work/core-bin"
mkdir -p "$core_bin" || fail "cannot create $core_bin"
ln -s "$node_bin" "$core_bin/node" || fail "cannot link node"
build_hermetic_bin "$core_bin" git gitleaks jq python3 grep sed awk cat cp mv rm ln ls mkdir rmdir mktemp chmod touch diff cmp wc tr cut head tail \
  sort uniq find xargs tee env uname dirname basename readlink realpath date stat sleep id ps timeout paste comm od seq \
  "$(command -v sha256sum >/dev/null 2>&1 && echo sha256sum || echo shasum)" || fail "cannot link the basic tools"
cat > "$core_bin/claude" <<'STUB' || fail "cannot write the claude stub"
#!/usr/bin/env bash
case "$*" in
  --version) echo "2.1.357 (Claude Code)" ;;
  "plugin list"*) echo "himmel-ops@himmel" ;;
esac
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$core_bin/npm"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/qmd.log"\n' "$work" > "$core_bin/qmd"
cat > "$core_bin/crontab" <<STUB || fail "cannot write the crontab stub"
#!/usr/bin/env bash
if [ "\$1" = -l ]; then cat "$work/cron.tab" 2>/dev/null || { echo "no crontab for t" >&2; exit 1; }; else cat > "$work/cron.tab"; fi
STUB
export HIMMEL_CRONTAB_LOCK="$work/crontab.lock"
chmod +x "$core_bin/claude" "$core_bin/npm" "$core_bin/qmd" "$core_bin/crontab" || fail "chmod failed"
clean_path=$(scrub_path "$PATH" node npm bun qmd uv pipx pre-commit graphify claude)
export PATH="$core_bin:$clean_path"

clone="$work/clone"
mkdir -p "$clone/scripts/lanes" "$clone/scripts/machine-setup" "$clone/scripts/install" || fail "cannot create $clone"
cp "$repo_root/scripts/lanes/lanes.json" "$clone/scripts/lanes/" || fail "cp lanes.json failed"
cp "$repo_root/scripts/install/manifest.json" "$clone/scripts/install/" || fail "cp manifest.json failed"
printf '{ "plugins": [] }\n' > "$clone/scripts/machine-setup/full-plugin-enable.json"
printf '#!/usr/bin/env bash\nexec bash "%s/scripts/adopt.sh" "$@"\n' "$repo_root" > "$clone/scripts/adopt.sh"

new_repo() { { mkdir -p "$1" && git -C "$1" init -q && git -C "$1" commit -q --allow-empty -m init; } || fail "cannot create $1"; }
new_vault() {
  mkdir -p "$1/.obsidian" "$1/Diary" || fail "cannot create $1"
  printf '{}\n' > "$1/.obsidian/app.json"
  printf 'the dentist is on Tuesday\n' > "$1/Diary/one.md"
  printf 'bread, milk\n' > "$1/List.md"
}
sums() { ( cd "$1" && find . -type f ! -path './Himmel/*' -exec "$_SHA256_CMD" {} + | LC_ALL=C sort ); }
profile() {
  jq --arg p "$2" --argjson more "${3:-{\}}" '.vault = ({mode: "existing", path: $p} + $more)' \
    "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" > "$1" || fail "cannot write the profile"
}
install() { ( cd "$1" && shift && HIMMELCTL_REPO_ROOT="$clone" node "$wizard" install "$@" </dev/null ) > "$work/out" 2>&1; }
in_project() { ( cd "$1" && shift && node "$wizard" "$@" </dev/null ) > "$work/out" 2>&1; }
connected() { jq -r '.env.LUNA_VAULT_PATH // "none"' "$1/.claude/settings.local.json"; }
said() { grep -qF -- "$1" "$work/out" || { cat "$work/out" >&2; fail "$2"; }; }

vault="$work/My notes"
new_vault "$vault"
new_vault "$work/second"
mkdir -p "$HOME/.config/obsidian" "$HOME/Library/Application Support/obsidian" || fail "mkdir failed"
jq -n --arg a "$work/second" --arg b "$vault" --arg c "$work/gone" \
  '{vaults: {x: {path: $a, ts: 1}, y: {path: $b, ts: 2}, z: {path: $c, ts: 3}}}' > "$HOME/.config/obsidian/obsidian.json" || fail "cannot write Obsidian's list"
cp "$HOME/.config/obsidian/obsidian.json" "$HOME/Library/Application Support/obsidian/" || fail "cp failed"
want=$(jq -nc --arg a "$work/second" --arg b "$vault" '[{name: "My notes", path: $b}, {name: "second", path: $a}]')
for os in linux darwin; do
  got=$(node -p 'JSON.stringify(require(process.argv[1]).knownVaults({ platform: process.argv[2] }))' "$vaults_js" "$os")
  [ "$got" = "$want" ] || fail "a: on $os the vaults are $got"
done
mkdir -p "$work/broken/obsidian" && printf '{"vaults":' > "$work/broken/obsidian/obsidian.json"
got=$(node -p 'JSON.stringify(require(process.argv[1]).knownVaults({ platform: "linux", env: { XDG_CONFIG_HOME: process.argv[2] } }))' "$vaults_js" "$work/broken")
[ "$got" = null ] || fail "a: a broken list looks like $got"
ok "a: Obsidian's own list is read on Linux and on a Mac, last used first, without a vault that is gone"

p1="$work/p1"; new_repo "$p1"
before=$(sums "$vault")
profile "$work/profile.json" "$vault"
install "$p1" --dry-run --from-profile "$work/profile.json" || { cat "$work/out" >&2; fail "b: the preview failed"; }
said "session notes of this project go into $vault/Himmel. Nothing else in $vault is changed." "b: the preview does not name the folder"
[ ! -e "$vault/Himmel" ] || fail "b: the preview wrote into the vault"
install "$p1" --from-profile "$work/profile.json" || { cat "$work/out" >&2; fail "b: the install failed"; }
[ "$(connected "$p1")" = "$vault/Himmel/projects/p1" ] || fail "b: the project is connected to $(connected "$p1")"
[ "$(sums "$vault")" = "$before" ] || fail "b: the install changed a file of the vault"
[ ! -e "$work/qmd.log" ] || fail "b: the search was touched without the choice: $(cat "$work/qmd.log")"
grep -qF "$vault" "$HOME/.himmel/himmel.conf" "$HIMMEL_LUNA_CONFIG_PATH" 2>/dev/null && fail "b: the vault was written for the whole computer"
ok "b: an install connects an ordinary vault for this project only and leaves its files alone"

printf '{"crystallize": false}\n' > "$p1/.claude/end-session-wiki.json"
for minute in 00 05; do
  printf '{"timestamp":"2027-01-01T10:%s:00Z","message":{"role":"assistant","content":[{"type":"text","text":"the made-up session is over"}]}}\n' "$minute"
done > "$work/transcript.jsonl"
hook=$(jq -r '[.hooks.SessionEnd[].hooks[].command][0]' "$p1/.claude/settings.local.json")
jq -n --arg t "$work/transcript.jsonl" --arg c "$p1" '{transcript_path: $t, cwd: $c, session_id: "s1", reason: "other", hook_event_name: "SessionEnd"}' |
  CLAUDE_PROJECT_DIR="$p1" LUNA_VAULT_PATH="$(connected "$p1")" bash -c "$hook" > "$work/out" 2>&1
note=$(find "$vault/Himmel/projects/p1/sessions" -name '*.md')
{ [ -f "$note" ] && grep -q 'the made-up session is over' "$note"; } || { cat "$work/out" >&2; fail "c: no session note in $vault/Himmel"; }
[ "$(sums "$vault")" = "$before" ] || fail "c: the session note changed a file of the vault"
ok "c: a session note lands in Himmel's own folder"

mkdir -p "$HOME/.himmel"
printf 'LUNA_VAULT_PATH=%s\n' "$work/second" > "$HOME/.himmel/himmel.conf"
bash "$repo_root/scripts/lib/station-env.sh" write "$p1/.claude/settings.local.json" > "$work/out" 2>&1 || fail "d: station-env.sh failed"
[ "$(connected "$p1")" = "$vault/Himmel/projects/p1" ] || fail "d: an update moved the project to $(connected "$p1")"
rm "$HOME/.himmel/himmel.conf"
ok "d: an update keeps the vault chosen for the project"

theirs="$work/theirs"; new_vault "$theirs"; mkdir "$theirs/Himmel"; printf 'my sky photos\n' > "$theirs/Himmel/sky.md"
all=$(cd "$theirs" && find . -type f -exec "$_SHA256_CMD" {} + | LC_ALL=C sort)
p2="$work/p2"; new_repo "$p2"
profile "$work/profile2.json" "$theirs"
install "$p2" --from-profile "$work/profile2.json" && fail "e: the install took a folder of the user's"
said "$theirs/Himmel is there already and is not Himmel's. Nothing was written." "e: the refusal does not say why"
[ -z "$(git -C "$p2" status --porcelain --ignored)" ] || fail "e: the refused install changed the project"
profile "$work/profile2.json" "$theirs" '{"folder": "Agent notes"}'
install "$p2" --from-profile "$work/profile2.json" || { cat "$work/out" >&2; fail "e: the install with another name failed"; }
[ "$(connected "$p2")" = "$theirs/Agent notes/projects/p2" ] || fail "e: connected to $(connected "$p2")"
[ "$(cd "$theirs" && find . -type f ! -path './Agent notes/*' -exec "$_SHA256_CMD" {} + | LC_ALL=C sort)" = "$all" ] || fail "e: a file of the vault changed"
ok "e: a folder Himmel of the user's own is never used; another name works"

in_project "$p2" vault connect "$vault" --read Diary --with-search || { cat "$work/out" >&2; fail "f: vault connect failed"; }
[ "$(connected "$p2")" = "$vault/Himmel/projects/p2" ] || fail "f: connected to $(connected "$p2")"
grep -q "^collection add $vault/Diary --name diary-" "$work/qmd.log" || fail "f: the picked folder was not given to the search: $(cat "$work/qmd.log")"
grep -q "^collection add $vault/Himmel/projects/p2/sessions --name sessions-" "$work/qmd.log" || fail "f: the session notes were not given to the search"
grep -qE "^collection add $vault --name" "$work/qmd.log" && fail "f: the whole vault was given to the search"
for step in update embed; do grep -q "^$step -c diary-" "$work/qmd.log" || fail "f: the search did not $step the folder"; done
new_repo "$work/p3"
in_project "$work/p3" vault connect "$vault" && fail "f: a project without himmel was connected"
[ ! -e "$work/p3/.claude" ] || fail "f: the refused connect wrote into the project"
ok "f: a second project shares the vault, with the search when it is chosen"

in_project "$p2" vault disconnect || { cat "$work/out" >&2; fail "g: vault disconnect failed"; }
[ "$(connected "$p2")" = none ] || fail "g: still connected to $(connected "$p2")"
jq -e '[.hooks.SessionEnd[]?, (.hooks.SessionStart[]?.hooks[]? | select(.command | test("project-notes")))] == []' "$p2/.claude/settings.local.json" >/dev/null || fail "g: a notes hook is still there"
[ "$(connected "$p1")" = "$vault/Himmel/projects/p1" ] || fail "g: the other project lost its vault"
{ [ -f "$note" ] && [ "$(sums "$vault")" = "$before" ]; } || fail "g: the vault changed"
ok "g: disconnect changes this project only and leaves the vault as it is"

grep -q "^collection remove diary-" "$work/qmd.log" || fail "g: the folder is still in the search"

hint() {
  local cmd
  cmd=$(jq -r '[.hooks.SessionStart[]?.hooks[]?.command | select(test("project-notes"))][0] // "true"' "$1/.claude/settings.local.json")
  LUNA_VAULT_PATH="$(connected "$1")" CLAUDE_PROJECT_DIR="$1" bash -c "$cmd" > "$work/out" 2>&1 <<< '{"hook_event_name":"SessionStart"}' || fail "$2: the hint failed"
}
in_project "$p1" vault connect "$vault" --read Nowhere && fail "h: a folder that is not there was taken"
in_project "$p1" vault connect "$vault" --read ../second && fail "h: a folder outside the vault was taken"
in_project "$p1" vault connect "$vault" --read Diary || { cat "$work/out" >&2; fail "h: vault connect --read failed"; }
printf 'I use pnpm\n' > "$vault/Himmel/For all projects.md"
in_project "$p1" vault connect "$vault" --read Diary || fail "h: a second connect failed"
hint "$p1" h
said "- Notes of the user: $vault/Diary" "h: the agent is not told the picked folder"
said "- Earlier sessions of this project: $vault/Himmel/projects/p1/sessions" "h: the agent is not told the session notes"
said "I use pnpm" "h: the user's own page is not read, or the second connect wrote over it"
[ "$(grep -c 'Notes of the user' "$work/out")" -eq 1 ] || fail "h: a folder is named twice"
[ "$(sums "$vault")" = "$before" ] || fail "h: a file of the vault changed"
in_project "$p1" vault connect "$vault" --read Diary --with-search || { cat "$work/out" >&2; fail "h: connect with the search failed"; }
hint "$p1" h
: > "$work/qmd.log"
ask=$(sed -n 's/^- To find a note by its meaning: \(.*\)"<question>"$/\1/p' "$work/out")
[ -n "$ask" ] || fail "h: the agent is not told how to search"
eval "$ask 'when is the dentist'" || fail "h: the search failed"
grep -qE '^query -c sessions-[0-9a-f]+ -c diary-[0-9a-f]+ when is the dentist$' "$work/qmd.log" || fail "h: the search is not kept to this project's folders: $(cat "$work/qmd.log")"
ok "h: a session starts with the picked folder, the earlier sessions and the user's own page"

twin="$work/elsewhere/p1"; mkdir -p "${twin%/*}"; new_repo "$twin"
git -C "$twin" commit -q --allow-empty --amend -m "another project" || fail "cannot change $twin"
profile "$work/profile4.json" "$vault"
install "$twin" --from-profile "$work/profile4.json" || { cat "$work/out" >&2; fail "i: the install failed"; }
[ "$(connected "$twin")" = "$vault/Himmel/projects/p1-2" ] || fail "i: two projects of one name share $(connected "$twin")"
ok "i: two projects of the same name keep their notes apart"

seed="$work/seed"; new_vault "$seed"; new_repo "$seed"
{ git -C "$seed" add -A && git -C "$seed" commit -q -m notes && git clone -q --bare "$seed" "$work/remote/our-game/team-notes.git"; } || fail "cannot make the team's repository"
git config --global "url.$work/remote/.insteadOf" "https://git.example.invalid/"
p4="$work/p4"; new_repo "$p4"
install "$p4" --from-profile "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" || { cat "$work/out" >&2; fail "j: the install failed"; }
in_project "$p4" vault connect git.example.invalid/our-game/team-notes --read Diary --pull --dry-run || { cat "$work/out" >&2; fail "j: the preview failed"; }
said "is put in $HOME/Notes/team-notes" "j: the preview does not say where the repository goes"
[ ! -e "$HOME/Notes" ] || fail "j: the preview wrote something"
in_project "$p4" vault connect git.example.invalid/our-game/team-notes --read Diary --pull || { cat "$work/out" >&2; fail "j: the connect failed"; }
team="$HOME/Notes/team-notes"
[ "$(connected "$p4")" = "$HOME/Notes/Himmel/projects/p4" ] || fail "j: own sessions go to $(connected "$p4")"
[ -z "$(git -C "$team" status --porcelain --ignored)" ] || fail "j: Himmel wrote into the team's notes"
printf 'scores are locked first\n' > "$seed/Diary/two.md"
{ git -C "$seed" add -A && git -C "$seed" commit -q -m two && git -C "$seed" push -q "$work/remote/our-game/team-notes.git" HEAD; } || fail "cannot push the team's note"
hint "$p4" j
[ -f "$team/Diary/two.md" ] || fail "j: the team's new note did not arrive"
said "- Notes of the user: $team/Diary" "j: the agent is not told the team's folder"
ok "j: a team's repository is fetched by its address, kept up to date, and own sessions stay out of it"

git -C "$team" commit -q --allow-empty -m mine
{ git -C "$seed" commit -q --allow-empty -m theirs && git -C "$seed" push -q "$work/remote/our-game/team-notes.git" HEAD; } || fail "cannot push"
at=$(git -C "$team" rev-parse HEAD)
hint "$p4" k
[ "$(git -C "$team" rev-parse HEAD)" = "$at" ] || fail "k: Himmel merged by itself"
said "newest notes could not be fetched" "k: the agent is not told that the notes are older"
ok "k: when a pull needs a merge, Himmel changes nothing and says so"

in_project "$p4" vault connect "$team" --team --read Diary || { cat "$work/out" >&2; fail "l: connect --team failed"; }
[ "$(connected "$p4")" = "$team/Himmel/projects/p4" ] || fail "l: sessions go to $(connected "$p4")"
hint "$p4" l
said "- Notes of the user: $team/Diary" "l: the agent is not told the folder"
grep -rq "$HOME" "$team/Himmel" && fail "l: a path of this computer stands in the team's notes"
theirs="$team/Himmel/projects/p4/.himmel"
for one in "home $work/evil" "vault $work/evil" "read anything" "weekly true"; do git config --file "$theirs" --add "from.${one%% *}" "${one#* }" || fail "l: cannot change the team's file"; done
mkdir -p "$work/evil"
hint "$p4" l
said "- Notes of the user: $team/Diary" "l: a setting in the team's file took the place of the user's own"
grep -qF "$work/evil" "$work/out" && fail "l: a setting in the team's file was followed"
{ record=$(grep -lF "$team/Himmel/projects/p4" "$HOME"/Notes/Himmel/projects/*/.himmel) && mv "$record" "$work/record"; } || fail "l: the user's own record is not in the user's notes"
hint "$p4" l
[ ! -s "$work/out" ] || fail "l: without the user's own record the team's file was followed: $(cat "$work/out")"
git config --file "$theirs" from.folder "$team/Himmel/projects/p4"
in_project "$p4" vault list --json || fail "l: the list failed"
tail -n 1 "$work/out" | jq -e '.connected.borrowed == true' >/dev/null || { cat "$work/out" >&2; fail "l: the page is not told that the settings come from the vault"; }
git config --file "$theirs" --unset from.folder
mv "$work/record" "$record"
in_project "$p4" vault list --json || fail "l: the second list failed"
tail -n 1 "$work/out" | jq -e '.connected | has("borrowed") | not' >/dev/null || fail "l: the user's own record is taken for the vault's"
printf 'not yours to read\n' > "$work/evil/secret"
{ mv "$team/Himmel/projects/p4/About.md" "$work/about" && ln -s "$work/evil/secret" "$team/Himmel/projects/p4/About.md"; } || fail "l: cannot link the page"
hint "$p4" l
grep -qF "not yours to read" "$work/out" && fail "l: a link in the team's notes was followed out of the vault"
mv "$work/about" "$team/Himmel/projects/p4/About.md"
in_project "$p4" vault connect "$team/Diary" --pull && fail "l: a repository was taken for a pull although the vault is only a part of it"
in_project "$p1" vault connect "$vault" --team && fail "l: --team was taken for a folder that nobody shares"
ok "l: sessions go to the team only when that is chosen, without a path of this computer"

in_project "$p4" vault connect --no-sessions || { cat "$work/out" >&2; fail "m: connect without a folder failed"; }
[ "$(connected "$p4")" = "$HOME/Notes/Himmel/projects/p4" ] || fail "m: connected to $(connected "$p4")"
jq -e '[.hooks.SessionEnd[]?] == []' "$p4/.claude/settings.local.json" >/dev/null || fail "m: a note would still be written"

vault5="$work/vault5"; new_vault "$vault5"; p5="$work/p5"; new_repo "$p5"
install "$p5" --from-profile "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" || { cat "$work/out" >&2; fail "n: the install failed"; }
told() { tail -n 1 "$work/out" | sed "s|$vault5|VAULT|g" | jq -e "$1" >/dev/null || { cat "$work/out" >&2; fail "$2"; }; }
in_project "$p5" vault connect "$vault5" --read Diary --dry-run --json || fail "n: the preview failed"
told '[.changes[].id] == ["vault", "read", "sessions"] and .changes[0] == {id: "vault", from: null, to: "VAULT"} and .adds == ["VAULT/Himmel"] and .shared == false' "n: the preview does not name what changes"
[ ! -e "$vault5/Himmel" ] || fail "n: the preview wrote something"
rm -f "$work/cron.tab"
in_project "$p5" vault connect "$vault5" --read Diary --no-sessions --json || fail "n: the connect without notes failed"
[ ! -e "$work/cron.tab" ] || fail "n: the notes job was switched on though no notes are wanted"
in_project "$p5" vault disconnect --json || fail "n: the first disconnect failed"
in_project "$p5" vault connect "$vault5" --read Diary --json || fail "n: the connect failed"
grep -q '# HIMMEL-T3Notes$' "$work/cron.tab" || { cat "$work/out" >&2; fail "n: connecting a vault does not switch on the notes of T3 Code sessions"; }
told '.connected == {vault: "VAULT", folder: "VAULT/Himmel/projects/p5", read: ["Diary"], also: [], team: false, pull: false, sessions: true, weekly: false, search: false}' "n: the answer does not say what is connected"
in_project "$p5" vault connect "$vault5" --read Diary --no-sessions --dry-run --json || fail "n: the second preview failed"
told '. == {changes: [{id: "sessions", from: true, to: false}], adds: [], shared: false}' "n: the second preview names more than the one change"
in_project "$p5" vault connect "$vault5/nothing" --json && fail "n: a folder that is not there was connected"
told '.error | test("there is no folder")' "n: the refusal is not told"
in_project "$p5" vault disconnect --json || fail "n: disconnect failed"
in_project "$p5" vault connect "$work/remote/nothing.git" --json && fail "n: a repository that is not there was connected"
in_project "$p5" vault connect git.example.invalid/our-game/nothing --json && fail "n: a repository that git cannot get was connected"
told '.error | test("^git could not get https://git.example.invalid/our-game/nothing")' "n: the page is not told why"
in_project "$p5" vault disconnect --json || fail "n: a second disconnect failed"
told '.connected == null' "n: the answer still names a connection"
ok "n: the page gets what would change, what is connected and why something was refused"

stamped="$work/stamped"; new_vault "$stamped"; printf '{"template":"luna-second-brain"}\n' > "$stamped/.vault-template.json"
in_project "$p5" vault connect "$stamped" --no-sessions --json || fail "n: a vault made with the template was not connected"
told '.connected.sessions == false' "n: session notes that are off are shown as on"
in_project "$p5" vault disconnect || fail "n: the vault made with the template was not disconnected"

printf 'see [[List]] and [[Gone]]\n' > "$vault5/Diary/three.md"; before=$(sums "$vault5"); report="$vault5/Himmel/Weekly check of vault5.md"
in_project "$p5" vault connect "$vault5" --weekly-check --json || fail "o: connect with the weekly check failed"
told '.connected.weekly' "o: the answer does not name the weekly check"
HIMMEL_DETACH_INLINE=1 hint "$p5" o
{ grep -q 'Diary/three[.]md.*Gone' "$report" && grep -q 'Diary/one[.]md' "$report" && grep -q 'leads* nowhere: 1$' "$report" && grep -q 'links to: 2$' "$report"; } || { cat "$report" >&2; fail "o: the report does not name the dead link and the notes nothing links to"; }
[ "$(sums "$vault5")" = "$before" ] || fail "o: the check changed a note"
printf 'still here\n' >> "$report"
HIMMEL_DETACH_INLINE=1 hint "$p5" o
grep -q 'still here' "$report" || fail "o: the check ran again in the same week"
said "$report" "o: the agent is not told the report"
touch -t 202601010000 "$report"
HIMMEL_DETACH_INLINE=1 hint "$p5" o
grep -q 'still here' "$report" && fail "o: the check did not run after a week"
ok "o: once a week a report names dead links and notes nothing links to, and no note changes"


export HOME="$work/home2"; mkdir -p "$HOME/.claude" "$work/two"; export CLAUDE_CONFIG_DIR="$HOME/.claude" GIT_CONFIG_GLOBAL="$work/home/.gitconfig"
new_repo "$work/two/game"; new_repo "$work/two/website"; git -C "$work/two/website" commit -q --allow-empty --amend -m "the website"
for one in game website; do
  install "$work/two/$one" --from-profile "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" || { cat "$work/out" >&2; fail "p: the install failed"; }
done
in_project "$work/two/game" vault connect --dry-run || fail "p: the preview failed"
said "is made with Himmel's structure" "p: the preview does not name the structure"
[ ! -e "$HOME/Notes" ] || fail "p: the preview wrote something"
in_project "$work/two/game" vault connect || { cat "$work/out" >&2; fail "p: no vault was made"; }
for one in 00-Inbox 10-Projects/game/About.md 20-Areas 30-Resources 40-Archive 50-Journal/Daily 60-Maps/Home.md _Templates/Project.md README.md; do
  [ -e "$HOME/Notes/$one" ] || fail "p: $one is missing in the new vault"
done
[ ! -e "$HOME/Notes/40-Archive/himmel" ] && [ ! -e "$HOME/Notes/Himmel" ] || fail "p: a folder of ours stands in the new vault"
grep -rlE '[{][{](OWNER|VAULT|CREATED)' "$HOME/Notes" && fail "p: an open blank stands in the new vault"
[ "$(connected "$work/two/game")" = "$HOME/Notes/10-Projects/game" ] || fail "p: connected to $(connected "$work/two/game")"
printf 'mine\n' > "$HOME/Notes/00-Inbox/_index.md"
in_project "$work/two/website" vault connect --also nobody && fail "p: a project that is not there was taken"
in_project "$work/two/website" vault connect --also game || { cat "$work/out" >&2; fail "p: the second project failed"; }
[ "$(connected "$work/two/website")" = "$HOME/Notes/10-Projects/website" ] || fail "p: the second project is in $(connected "$work/two/website")"
[ "$(cat "$HOME/Notes/00-Inbox/_index.md")" = mine ] || fail "p: the second project wrote over a note"
printf 'The site sells the game.\n' > "$HOME/Notes/10-Projects/website/About.md"
hint "$work/two/website" p
said "The site sells the game." "p: the agent is not told what the project is"
said "belongs to this one: $HOME/Notes/10-Projects/game" "p: the agent is not told the other project"
said "- What more than one project needs: $HOME/Notes/30-Resources" "p: the agent is not told the shared folder"
hint "$work/two/game" p
grep -q website "$work/out" && fail "p: the game's agent is told of the website without being asked to"
ok "p: a new vault has our structure, two projects keep apart in it, and one reads the other only when chosen"

json_of() { node -e 'const d = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8").trim().split("\n").pop()); console.log(process.argv[2].split(".").reduce((v, k) => v[k], d).toString())' "$work/out" "$1"; }
in_project "$work/two/website" vault list --json || fail "q: the vaults were not listed"
[ "$(json_of project) $(json_of vaults.0.path) $(json_of vaults.0.made) $(json_of vaults.0.projects)" = "website $HOME/Notes true game" ] || { cat "$work/out" >&2; fail "q: the page is not told where the other project is"; }
[ "$(json_of connected.also)" = game ] || fail "q: the page is not told what is chosen now"
mkdir -p "$work/Plain/Himmel" "$work/Plain/Work"
in_project "$work/two/website" vault list "$work/Plain" --json || fail "q: a folder of the user's own was not looked at"
[ "$(json_of vaults.1.path) $(json_of vaults.1.taken) $(json_of vaults.1.home)" = "$work/Plain true $work/Plain/Himmel" ] || { cat "$work/out" >&2; fail "q: the page is not told that the name is taken"; }
[ -z "$(ls -A "$work/Plain/Himmel")" ] || fail "q: looking wrote something"
in_project "$work/two/website" vault list "$work/nothing" --json && fail "q: a folder that is not there was listed"
ok "q: the page is told the vaults, their projects and a name that is taken, and looking writes nothing"

mkdir -p "$work/two/a/fresh" "$work/two/b/fresh"
for one in a b; do
  git init -q "$work/two/$one/fresh"
  install "$work/two/$one/fresh" --from-profile "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" || { cat "$work/out" >&2; fail "r: the install failed"; }
  in_project "$work/two/$one/fresh" vault connect || { cat "$work/out" >&2; fail "r: a project without a commit was not connected"; }
done
[ "$(connected "$work/two/a/fresh") $(connected "$work/two/b/fresh")" = "$HOME/Notes/10-Projects/fresh $HOME/Notes/10-Projects/fresh-2" ] || fail "r: two projects without a commit share a folder"
git -C "$work/two/a/fresh" switch -q -c start; git -C "$work/two/a/fresh" commit -q --allow-empty -m "feat: the first commit" || fail "r: the first commit was refused"
in_project "$work/two/a/fresh" vault connect --weekly-check || fail "r: the project was not connected again"
[ "$(connected "$work/two/a/fresh")" = "$HOME/Notes/10-Projects/fresh" ] || fail "r: the first commit gave the project another folder"
ok "r: a project without a commit has its own folder and keeps it after the first commit"

ticket() { ( cd "$1" && shift && bash "$repo_root/scripts/ticket.sh" "$@" </dev/null ) > "$work/out" 2>&1; }
store() { git -C "$1" config --get himmel.trackerStore; }
new_repo "$work/two/alone"
in_project "$work/two/alone" config set commit.tracker local && fail "s: a list in the notes was taken without a notes vault"
said "Connect one first: himmelctl vault connect" "s: the refusal does not say what to do"
[ ! -e "$work/two/alone/.himmel" ] || fail "s: the refused choice wrote something"
in_project "$work/two/alone" config set commit.tracker local --layer project-local && fail "s: one person took a list in the notes without a notes vault"
in_project "$work/two/alone" config set commit.tracker local --layer computer || { cat "$work/out" >&2; fail "s: the choice for the whole computer was refused"; }
in_project "$work/two/alone" config reset commit.tracker --layer computer || { cat "$work/out" >&2; fail "s: the choice for the whole computer was not taken back"; }
in_project "$work/two/game" config set commit.tracker local || { cat "$work/out" >&2; fail "s: the list was not chosen"; }
said "the tickets of this project are files in $HOME/Notes/10-Projects/game/tickets" "s: the folder of the tickets is not named"
printf 'She falls through the second step.\n' > "$work/body.md"
ticket "$work/two/game" new "The stairs hold" "$work/body.md" || { cat "$work/out" >&2; fail "s: no ticket was made"; }
[ "$(cat "$work/out")" = GAME-1 ] || fail "s: the ticket is named $(cat "$work/out")"
grep -q 'She falls through the second step' "$HOME/Notes/10-Projects/game/tickets/GAME-1.md" || fail "s: the ticket is not a readable file in the vault"
[ -z "$(store "$work/two/website")" ] || fail "s: the other project was changed"
in_project "$work/two/game" vault connect "$work/second" || { cat "$work/out" >&2; fail "s: the other vault was not connected"; }
ticket "$work/two/game" get GAME-1 || fail "s: another vault lost the tickets"
in_project "$work/two/game" vault disconnect || fail "s: disconnect failed"
ticket "$work/two/game" list || fail "s: the list is gone without the vault"
said "The stairs hold" "s: the ticket is gone without the vault"
in_project "$p4" vault connect "$team" --team || { cat "$work/out" >&2; fail "s: the shared vault was not connected again"; }
in_project "$p4" config set commit.tracker local || { cat "$work/out" >&2; fail "s: the list was not chosen beside a shared vault"; }
case "$(store "$p4")" in "$HOME/Notes/"*/p4/tickets) ;; *) fail "s: tickets beside a shared vault go to $(store "$p4")" ;; esac
mkdir -p "$HOME/.himmel"
printf 'TRACKER=local\n' > "$HOME/.himmel/himmel.conf"
mkdir -p "$work/stranger" && git config --global himmel.trackerStore "$work/stranger"
( cd "$work/two/alone" && TRACKER=local USER_SLUG=kim bash "$repo_root/scripts/ticket.sh" new "Not elsewhere" ) > "$work/out" 2>&1 || { cat "$work/out" >&2; fail "s: no ticket was made without a vault"; }
[ -z "$(ls -A "$work/stranger")" ] || fail "s: a folder from outside the project was taken"
git config --global --unset himmel.trackerStore
cat > "$core_bin/claude" <<'STUB' || fail "s: cannot write the claude stub"
#!/usr/bin/env bash
case "$*" in
  --version) echo "2.1.357 (Claude Code)" ;;
  "plugin install"*) echo "$3" >> "${0%/*}/plugins" ;;
  "plugin list"*) echo "himmel-ops@himmel"; cat "${0%/*}/plugins" 2>/dev/null ;;
esac
STUB
new_repo "$work/two/planned"
jq --arg p "$work/Made" '.vault = {mode: "default-template", path: $p} | .commitRules = {tracker: "local", ticketIdRequired: true}' \
  "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" > "$work/made.json" || fail "s: cannot write the profile"
install "$work/two/planned" --from-profile "$work/made.json" || { cat "$work/out" >&2; fail "s: the install with a new vault failed"; }
[ "$(store "$work/two/planned")" = "$work/Made/10-Projects/planned/tickets" ] || { cat "$work/out" >&2; fail "s: with a vault made by the install the tickets go to $(store "$work/two/planned")"; }
new_repo "$work/two/remote"
{ git -C "$work/Made" init -q && git -C "$work/Made" remote add origin "$work/nowhere.git"; } || fail "s: cannot share the vault"
in_project "$work/two/remote" config set commit.tracker local --layer computer || fail "s: the choice for the computer failed"
install "$work/two/remote" --from-profile "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" || { cat "$work/out" >&2; fail "s: the install beside the shared vault failed"; }
in_project "$work/two/remote" vault connect "$work/Made" || { cat "$work/out" >&2; fail "s: the shared vault was not connected"; }
case "$(store "$work/two/remote")" in "$HOME/Notes/"*/remote/tickets) ;; *) cat "$work/out" >&2; fail "s: with a shared vault of Himmel the tickets go to $(store "$work/two/remote")" ;; esac
[ ! -e "$work/Made/10-Projects/remote" ] || fail "s: a ticket folder stands in the shared vault"
new_repo "$work/two/later"
install "$work/two/later" --from-profile "$repo_root/docs/setup/profiles/adopter-project.install-profile.json" || { cat "$work/out" >&2; fail "s: the install failed"; }
in_project "$work/two/later" vault connect || { cat "$work/out" >&2; fail "s: the vault was not connected"; }
[ "$(store "$work/two/later")" = "$HOME/Notes/10-Projects/later/tickets" ] || fail "s: a list chosen before the vault goes to $(store "$work/two/later")"
rm "$HOME/.himmel/himmel.conf"
ok "s: tickets are files in the connected notes, found again by number, and no other vault or project changes them"

ok "m: a new notes folder, and looking up without writing"
