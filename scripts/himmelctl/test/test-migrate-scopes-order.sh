#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2015,SC2016

fresh() {
  reset_station
  write_conf
}

(
. "$(dirname "$0")/_migrate-scopes-fixture.sh" || exit 1

edit_local() {
  jq "$2" "$1/.claude/settings.local.json" > "$work/t" && mv "$work/t" "$1/.claude/settings.local.json" || fail "cannot edit $1"
}

fresh
make_project "$work/b1"
passes "b0: a complete listed project passes"
cp "$work/b1/.claude/settings.local.json" "$work/b1.local"
edit_local "$work/b1" 'del(.statusLine)'
refused "b1: no local statusLine refuses" "no himmel statusLine in the local file"
cp "$work/b1.local" "$work/b1/.claude/settings.local.json"
edit_local "$work/b1" 'del(.extraKnownMarketplaces)'
refused "b2: no local marketplace entry refuses" "no himmel marketplace entry"
cp "$work/b1.local" "$work/b1/.claude/settings.local.json"
edit_local "$work/b1" ".extraKnownMarketplaces.himmel.source.path = \"$work/no-such-marketplace\""
refused "b4: a local marketplace entry pointing at a missing folder refuses" "points to a missing folder"
: > "$work/a-file"
edit_local "$work/b1" ".extraKnownMarketplaces.himmel.source.path = \"$work/a-file\""
refused "b5: a local marketplace entry pointing at a file refuses" "points to a missing folder"
cp "$work/b1.local" "$work/b1/.claude/settings.local.json"
edit_local "$work/b1" '.env.LUNA_VAULT_PATH = "/stale"'
refused "b3: a stale env copy refuses" "LUNA_VAULT_PATH differs from himmel.conf"

fresh
make_repo "$work/c1"
write_shared "$work/c1"
add_scripts "$work/c1"
write_local "$work/c1"
list_project "$work/c1"
refused "c1: an adopt change that is not on the default branch refuses" "default branch of $work/c1"
publish "$work/c1" adopt
jq '.permissions.allow = ["Bash(ls *)"]' "$work/c1/.claude/settings.json" > "$work/t" && mv "$work/t" "$work/c1/.claude/settings.json"
publish "$work/c1" permission
git -C "$work/c1" checkout -q -b feature || fail "c: cannot branch"
passes "c2: a merged adopt passes with the primary on a feature branch and an unrelated permission edit"

fresh
make_repo "$work/c3"
write_shared "$work/c3"
publish "$work/c3" "chain without scripts"
add_scripts "$work/c3"
write_local "$work/c3"
list_project "$work/c3"
refused "c3: a default branch with the hook commands and no scripts refuses" "the committed tree lacks scripts/hooks/"

fresh
make_project "$work/c4"
git -C "$work/c4" checkout -q -b fixed || fail "c4: cannot branch"
git clone -q "$work/c4.git" "$work/c4-other" || fail "c4: clone failed"
rm "$work/c4-other/scripts/hooks/block-read-secrets.sh"
ln -s gone.sh "$work/c4-other/scripts/hooks/block-read-secrets.sh" || fail "c4: cannot link"
git -C "$work/c4-other" commit -q -am "hook becomes a dangling link" || fail "c4: commit failed"
git -C "$work/c4-other" push -q origin HEAD:main || fail "c4: push failed"
refused "c4: a default branch whose hook script is a symlink refuses" "the committed tree lacks scripts/hooks/block-read-secrets.sh"

fresh
make_project "$work/c5"
git -C "$work/c5" rm -q --cached scripts/hooks/lib/project-check.sh || fail "c5: cannot leave the starter out"
git -C "$work/c5" commit -q -m "without the starter" && git -C "$work/c5" push -q origin HEAD:main && git -C "$work/c5" fetch -q origin || fail "c5: publish failed"
refused "c5: a default branch without the file that starts the checks refuses" "the committed tree lacks scripts/hooks/lib/project-check.sh"

fresh
make_repo "$work/d1"
git -C "$work/d1" branch before-adopt || fail "d: cannot branch"
write_shared "$work/d1"
add_scripts "$work/d1"
publish "$work/d1" adopt
write_local "$work/d1"
list_project "$work/d1"
git -C "$work/d1" worktree add -q "$work/d1-wt" before-adopt || fail "d: worktree add failed"
bash "$anchor/scripts/lib/seed-worktree-local.sh" "$work/d1" "$work/d1-wt" 2>/dev/null || fail "d: seed failed"
refused "d1: a worktree cut before the adopt merged refuses" "worktree $work/d1-wt"
run_ctl migrate-scopes --dry-run
grep -qF "worktree $work/d1-wt" <<< "$out" || fail "d2: --dry-run does not name the worktree: $out"
ok "d2: --dry-run names the worktree"
git -C "$work/d1-wt" rebase -q origin/main || fail "d: rebase failed"
passes "d3: after the rebase it passes"
jq '.permissions.allow = ["Bash(ls *)"]' "$work/d1-wt/.claude/settings.json" > "$work/t" && mv "$work/t" "$work/d1-wt/.claude/settings.json"
git -C "$work/d1-wt" commit -q -am "non-himmel keys" || fail "d: commit failed"
passes "d4: a worktree branch editing non-himmel keys passes"

fresh
make_project "$work/e1"
ln -s "$work/e1" "$work/e1-link" || fail "e: cannot link"
register_repo "$work/e1-link"
run_ctl migrate-scopes --dry-run
[ "$rc" -eq 0 ] || fail "e: --dry-run exited $rc: $out"
grep -q 'Unlisted project' <<< "$out" && fail "e: a symlinked registry entry is treated as unlisted: $out"
passes "e: a registry entry through a symlink to a listed project is treated as listed"
rm "$HOME/.claude/handover/registry.json"

fresh
printf 'HIMMEL_REPO=%s\nHANDOVER_DIR=%s\n' "$anchor" "$work/handovers" > "$HOME/.himmel/himmel.conf"
jq 'del(.env.LUNA_VAULT_PATH)' "$user_file" > "$work/t" && mv "$work/t" "$user_file"
make_project "$work/f1"
passes "f: LUNA_VAULT_PATH unset in both the user env and himmel.conf passes"

fresh
make_repo "$work/g1"
write_shared "$work/g1"
jq --arg a "$anchor" '.env.HIMMEL_REPO = $a
  | .statusLine = { type: "command", command: ("node " + $a + "/marketplace/plugins/claude-hud/dist/index.js") }' \
  "$work/g1/.claude/settings.json" > "$work/t" && mv "$work/t" "$work/g1/.claude/settings.json"
publish "$work/g1" "old adopt"
register_repo "$work/g1"
refused "g1: an unlisted project with main's adopt output refuses" "unlisted project $work/g1"
run_ctl migrate-scopes --dry-run
grep -qF "Unlisted project with station items: $work/g1" <<< "$out" || fail "g2: --dry-run does not name it: $out"
grep -qF "himmelctl projects remove $work/g1" <<< "$out" || fail "g2: no fixing command: $out"
ok "g2: --dry-run names it with its fixing commands"
run_ctl projects remove "$work/g1"
[ "$rc" -eq 0 ] || fail "g3: projects remove failed: $out"
refused "g3: after projects remove the default branch still refuses" "origin/main:.claude/settings.json"
jq 'del(.env)' "$work/g1/.claude/settings.json" > "$work/t" && mv "$work/t" "$work/g1/.claude/settings.json"
publish "$work/g1" removal
passes "g4: after the removal is committed to the default branch it passes"
rm "$HOME/.claude/handover/registry.json"
) &
projects_pid=$!

(
. "$(dirname "$0")/_migrate-scopes-fixture.sh" || exit 1

fresh
make_project "$work/a1"
make_project "$work/a2"
add_worktree "$work/a2" "$work/a2-wt"
jq 'del(.statusLine)' "$work/a2-wt/.claude/settings.local.json" > "$work/t" && mv "$work/t" "$work/a2-wt/.claude/settings.local.json"
refused "a: a second project's worktree missing the statusLine replacement refuses" "worktree $work/a2-wt: no himmel statusLine"

fresh
make_repo "$work/h1"
write_shared "$work/h1"
add_scripts "$work/h1"
publish "$work/h1" "teammate adopt"
register_repo "$work/h1"
run_ctl migrate-scopes --dry-run
grep -qF "INFO $work/h1 carries only himmel's committed hook chain" <<< "$out" || fail "h: no INFO line: $out"
passes "h: an unlisted project with only the chain and floor ids passes"
rm "$HOME/.claude/handover/registry.json"

fresh
make_project "$work/i1"
git clone -q "$work/i1.git" "$work/i1-other" || fail "i: clone failed"
jq --arg a "$anchor" '.statusLine = { type: "command", command: ("node " + $a + "/marketplace/plugins/claude-hud/dist/index.js") }' \
  "$work/i1-other/.claude/settings.json" > "$work/t" && mv "$work/t" "$work/i1-other/.claude/settings.json"
git -C "$work/i1-other" commit -q -am "station item" || fail "i: commit failed"
git -C "$work/i1-other" push -q origin HEAD:main || fail "i: push failed"
refused "i1: a local default branch behind its remote is judged at origin" "default branch of $work/i1: old station item: statusLine"
mv "$work/i1.git" "$work/i1.git.gone" || fail "i: cannot hide the origin"
refused "i2: a failing fetch refuses with the named message" "cannot read origin/main for $work/i1: fetch and re-run"

fresh
make_project "$work/j1"
: > "$HOME/.himmel/himmel.conf"
refused "j1: station keys set in the user env and empty in himmel.conf refuse" "HIMMEL_REPO is set in the user env"
run_ctl migrate-scopes --dry-run
cmds=$(sed -n 's/^Set in the user env, empty in himmel.conf: himmelctl //p' <<< "$out")
[ "$(grep -c . <<< "$cmds")" = 3 ] || fail "j2: want three commands: $out"
while IFS= read -r cmd; do
  eval "ctl $cmd" >/dev/null 2>&1 || fail "j2: the printed command failed: $cmd"
done <<< "$cmds"
got=$(bash -c '. "$1"; load_dotenv --no-env HIMMEL_REPO LUNA_VAULT_PATH HANDOVER_DIR; echo "$HIMMEL_REPO|$LUNA_VAULT_PATH|$HANDOVER_DIR"' \
  _ "$anchor/scripts/lib/load-dotenv.sh")
[ "$got" = "$anchor|$work/vault|$work/handovers" ] || fail "j2: --no-env resolves $got"
ok "j2: the printed commands make --no-env resolve each key"
passes "j3: --remove proceeds afterwards"

fresh
for mode in --remove --undo; do
  u=$(sha "$user_file")
  out=$(CLAUDECODE=1 node "$anchor/scripts/himmelctl/bin.js" migrate-scopes "$mode" 2>&1) && fail "k: $mode ran inside a Claude session"
  grep -q 'operator-only' <<< "$out" || fail "k: $mode: $out"
  [ "$(sha "$user_file")" = "$u" ] || fail "k: $mode wrote the user file"
done
ok "k: --remove and --undo refuse with CLAUDECODE=1"

wire_hook() {
  node -e '
const fs=require("fs");const [f,n]=process.argv.slice(1);const s=JSON.parse(fs.readFileSync(f,"utf8"));
const P="$CLAUDE_PROJECT_DIR/scripts/hooks/";
const R="\"$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js\"";
const CH=/--chain (--entry-timeout-s=[1-9][0-9]* )?"/g;
const chain=s.hooks.PreToolUse.flatMap((g)=>g.hooks).find((h)=>/--chain (--entry-timeout-s=[1-9][0-9]* )?"/.test(String(h.command)));
chain.command=chain.command.replace(CH,(m,o)=>`--chain ${o||""}"${P}${n}" "`);
s.hooks.PreToolUse.push({matcher:"Bash",hooks:[{type:"command",command:`if [ -f "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" ]; then command -p sh "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" ${R} "${P}${n}"; else node ${R} "${P}${n}"; fi`}]});
fs.writeFileSync(f,JSON.stringify(s,null,2)+"\n");' "$1/.claude/settings.json" "$2" || fail "cannot wire $2 in $1"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$1/scripts/hooks/$2"
  chmod 755 "$1/scripts/hooks/$2"
}

fresh
list_project "$anchor"
write_local "$anchor"
add_worktree "$anchor" "$work/l-floor"
passes "l1: the anchor tree and a worktree carrying the floor ids pass"

add_worktree "$anchor" "$work/l-addhook"
wire_hook "$work/l-addhook" new-guard.sh
git -C "$work/l-addhook" add -A || fail "l: add failed"
git -C "$work/l-addhook" commit -q -m "add a hook" || fail "l: commit failed"
passes "l2: a worktree whose branch adds a hook passes"

add_worktree "$anchor" "$work/l-before"
wire_hook "$anchor" later-guard.sh
publish "$anchor" "later main hook"
passes "l3: a worktree cut before a later main hook addition passes"

cp "$anchor/.claude/settings.json" "$work/l.shared"
jq 'del(.enabledPlugins)' "$work/l.shared" > "$anchor/.claude/settings.json"
publish "$anchor" "before the floor"
add_worktree "$anchor" "$work/l-old"
cp "$work/l.shared" "$anchor/.claude/settings.json"
publish "$anchor" "floor again"
refused "l4: a himmel worktree predating the floor is named and refuses" "worktree $work/l-old: the committed file does not enable"
git -C "$work/l-old" merge -q origin/main || fail "l: merge failed"
passes "l5: after it merges main it passes"

cat > "$anchor/scripts/adopt.sh" <<'EOF'
#!/usr/bin/env bash
echo "$@" >> "$HOME/adopt.args"
EOF
run_ctl migrate-scopes --adopt "$work/a1" "$work/a2"
[ "$rc" -eq 0 ] || fail "m: --adopt failed: $out"
want="--scope project --target $work/a1
--scope project --target $work/a2"
[ "$(cat "$HOME/adopt.args")" = "$want" ] || fail "m: adopt ran with: $(cat "$HOME/adopt.args")"
ok "m: --adopt runs the adopt path for each confirmed project"

mkdir -p "$HOME/.claude/himmel"
printf '%s\n' '{"schemaVersion":2,"profile":"operator","devOverlay":true,"scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false}' > "$HOME/.claude/himmel/install-profile.json"
rm -f "$HOME/adopt.args"
run_ctl migrate-scopes --adopt "$work/a1"
[ "$rc" -eq 0 ] || fail "m2: --adopt failed: $out"
[ "$(cat "$HOME/adopt.args")" = "--scope project --target $work/a1 --with-qmd --with-jira" ] || fail "m2: adopt ran with: $(cat "$HOME/adopt.args")"
rm -f "$HOME/.claude/himmel/install-profile.json"
ok "m2: --adopt keeps an operator install's qmd and jira opt-ins"

fresh
git init -q "$work/n1" || fail "n: init failed"
git -C "$work/n1" symbolic-ref HEAD refs/heads/-main || fail "n: cannot name the branch"
mkdir -p "$work/n1/.claude"
jq -n --arg a "$anchor" '{ extraKnownMarketplaces: { himmel: { source: { source: "directory", path: ($a + "/marketplace") } } } }' \
  > "$work/n1/.claude/settings.json"
git -C "$work/n1" add -A && git -C "$work/n1" commit -q -m "station entry" || fail "n: commit failed"
printf '{}\n' > "$work/n1/.claude/settings.json"
register_repo "$work/n1"
refused "n1: a dash-prefixed default branch is still read" "unlisted project $work/n1"
rm "$HOME/.claude/handover/registry.json"

default_off() {
  git -C "$1" checkout -q -b clean || fail "o: cannot branch in $1"
  git clone -q "$1.git" "$2" || fail "o: clone failed"
  jq '.disableAllHooks = true' "$2/.claude/settings.json" > "$work/t" && mv "$work/t" "$2/.claude/settings.json"
  git -C "$2" commit -q -am "hooks off" || fail "o: commit failed"
  git -C "$2" push -q origin HEAD:main || fail "o: push failed"
}

fresh
make_project "$work/o1"
default_off "$work/o1" "$work/o1-other"
refused "o1: a default branch with disableAllHooks refuses" "default branch of $work/o1: hooks are disabled"

fresh
list_project "$anchor"
write_local "$anchor"
default_off "$anchor" "$work/o2-other"
refused "o2: a himmel default branch with disableAllHooks refuses" "default branch of $anchor: hooks are disabled"
) &
anchor_pid=$!
failed=0
wait "$projects_pid" || failed=1
wait "$anchor_pid" || failed=1
[ "$failed" -eq 0 ] || exit 1

echo "PASS: test-migrate-scopes-order.sh"
