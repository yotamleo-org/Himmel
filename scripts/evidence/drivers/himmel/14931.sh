#!/usr/bin/env bash
# evidence: a project still set to Bitbucket gets one plain sentence and is then found as if nothing were set, in the shell program and the JavaScript one, and the handover merge says it once; Himmel's GitHub plugin asks gh alone, also in a project whose address is on bitbucket.org, and names no Bitbucket key; Luna keeps a bitbucket.org link as an ordinary page, calls that source GitHub, still refuses a GitHub link when it is switched off, no text or program of the two plugins names Bitbucket; the installer and the settings offer no Bitbucket tool or key, and the set-up removes the build the old tool left behind; no guard knows the Bitbucket tool any more, and a direct merge through the host layer is refused as before
# verify: fix
# mutate: scripts/hooks/block-unresolved-cr-merge.sh::forge_merge_hit=$(_norm "$cmd" ';'
# mutate-with: forge_merge_hit=""
# not-shown: a real sign-in with gh, a reply or resolve on a real pull request, and a whole nightly run over saved links
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

himmel="$PWD"
. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
box="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$box"' EXIT
mkdir -p "$box/bin" "$box/project" "$box/vault/.obsidian" "$box/vault/Clippings" || fail "the scratch folder cannot be filled"
cat > "$box/bin/gh" <<'EOF'
#!/bin/sh
case "$1 $2" in
    "auth status") printf "github.com\n  Logged in to github.com account octo\n  Token scopes: 'repo', 'read:org', 'workflow'\n" ;;
    "repo view") printf '{"owner":{"login":"octo"},"name":"demo"}\n' ;;
    *) exit 9 ;;
esac
EOF
chmod +x "$box/bin/gh"
git -C "$box/project" init -q || fail "no project"
git -C "$box/project" remote add origin https://bitbucket.org/octo/demo.git || fail "no address"

gh_plugin() { (cd "$box/project" && PATH="$box/bin:$PATH" XDG_CACHE_HOME="$box/cache" HOME="$box" node "$himmel/plugins/himmel-gh/lib/$1" 2>&1); }
out="$(gh_plugin init-cli.mjs)"; rc=$?
echo "sign-in check (rc=$rc): $out"
case "$rc $out" in "0 "*octo*) ;; *) fail "the sign-in check does not answer from gh" ;; esac
out="$(gh_plugin repo-context-cli.mjs)"; rc=$?
echo "project (rc=$rc): $(printf '%s' "$out" | tr '\n' ' ')"
case "$rc $out" in "0 "*octo*demo*) ;; *) fail "the project is not read through gh" ;; esac

printf '{"sources": {"repos": false}}\n' > "$box/vault/.clip-settings.json"
send() { HOME="$box" XDG_STATE_HOME="$box/state" LUNA_STATE_DIR="$box/state" node marketplace/plugins/obsidian-triage/tools/telegram-clip.mjs --vault "$box/vault" --sender u --msg-id "$1" --ts 2027-01-02T10:00:00Z --text "$2" 2>&1; }
notes() { find "$box/vault/Clippings" -name '*.md' | wc -l | tr -d ' '; }
out="$(send 1 https://github.com/octo/demo)"; rc=$?
echo "a GitHub link, source switched off (rc=$rc): $(printf '%s\n' "$out" | sed -n 1p); notes: $(notes)"
case "$rc $(notes) $out" in "3 0 GitHub is switched off"*) ;; *) fail "the switched-off source is not called GitHub" ;; esac
out="$(send 2 https://bitbucket.org/octo/demo)"; rc=$?
echo "a bitbucket.org link (rc=$rc): notes: $(notes)"
case "$rc $(notes)" in "0 1") ;; *) fail "a bitbucket.org link is not kept as an ordinary page" ;; esac

hits="$(grep -rli bitbucket plugins/himmel-gh marketplace/plugins/obsidian-triage --include='*.md' --include='*.mjs' --include='*.py' --include='*.sh' --exclude-dir=node_modules)"
case $? in
    1) echo "the two plugins: no file names Bitbucket" ;;
    0) echo "named in: $(printf '%s\n' "$hits" | sed 's#.*/##' | sort | paste -sd' ' -)"; fail "a file of the two plugins still names Bitbucket" ;;
    *) fail "the plugins cannot be read" ;;
esac
sentence="Himmel no longer works with Bitbucket and ignores this setting. To stop this line, remove FORGE=bitbucket or run git config --unset himmel.forge (with --global if it is set for all projects)."
git -C "$box/project" config himmel.forge bitbucket || fail "no setting"
in_project() { (cd "$box/project" && HOME="$box" "$@" 2>&1); }
. scripts/lib/forge.sh || fail "the host layer does not load"
shell_says() { (cd "$box/project" && "$1" 2>&1); }
out="$(shell_says project_mode_forge)"; rc=$?
echo "the host, asked in the shell (rc=$rc): $(printf '%s' "$out" | tr '\n' ' ')"
case "$rc $out" in "0 $sentence"$'\n'local-git) ;; *) fail "the shell program does not say the sentence and go on" ;; esac
out="$(in_project node "$himmel/scripts/lib/project-mode.mjs" forge)"; rc=$?
echo "the host, asked in JavaScript (rc=$rc): $(printf '%s' "$out" | tr '\n' ' ')"
case "$rc $out" in "0 $sentence"$'\n'local-git) ;; *) fail "the JavaScript program does not say the sentence and go on" ;; esac
out="$(shell_says forge_detect)"; rc=$?
echo "the host layer (rc=$rc): $out"
case "$rc $out" in "3 forge_detect: origin (bitbucket.org) is not on github.com"*) ;; *) fail "the host layer does not take it as an unknown host" ;; esac
git -C "$box/project" -c user.name=ev -c user.email=ev -c commit.gpgsign=false commit -q --allow-empty -m init || fail "no commit"
git -C "$box/project" checkout -q -b handover/demo || fail "no branch"
out="$(in_project bash "$himmel/scripts/handover/pr-merge.sh" --dry-run)"; rc=$?
echo "the handover merge (rc=$rc): $out"
[ "$(printf '%s\n' "$out" | grep -cF "$sentence")" = 1 ] || fail "the handover merge does not say the sentence once"
[ ! -e scripts/lib/forge-bitbucket.sh ] || fail "the Bitbucket backend is still there"
[ ! -e scripts/bitbucket/package.json ] || fail "the Bitbucket tool is still there"
offers="$(node -e '
const items = require(process.argv[1]).items.map((i) => i.id);
const { secrets } = require(process.argv[2]);
console.log([...items, ...secrets.map((s) => s.name)].filter((n) => /bitbucket/i.test(n)).join(" "));
' "$himmel/scripts/install/manifest.json" "$himmel/scripts/himmelctl/lib/secrets-manifest.json")" || fail "the lists of the installer cannot be read"
echo "offered by the installer and the settings: ${offers:-nothing of Bitbucket}"
[ -z "$offers" ] || fail "the installer or the settings still offer Bitbucket"
mkdir -p "$box/checkout/scripts/bitbucket/dist" "$box/checkout/scripts/bitbucket/node_modules/dep" || fail "no made-up checkout"
: > "$box/checkout/scripts/bitbucket/dist/index.js"
sed -n '/^remove_old_bitbucket_build() {/,/^remove_old_bitbucket_build$/p' scripts/setup.sh > "$box/clean-up.sh" || fail "the set-up cannot be read"
[ -s "$box/clean-up.sh" ] || fail "the set-up has no clean-up"
REPO_ROOT="$box/checkout" bash "$box/clean-up.sh" || fail "the clean-up fails"
[ ! -e "$box/checkout/scripts/bitbucket" ] && [ -d "$box/checkout/scripts" ] || fail "the clean-up leaves the old build"
echo "the old build: removed"
merge_guard() { jq -cn --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}' | (cd "$box/project" && HOME="$box" bash "$himmel/scripts/hooks/block-unresolved-cr-merge.sh" 2>&1); }
out="$(merge_guard "bitbucket pr merge 7")"; rc=$?
echo "the merge guard, asked about the old tool (rc=$rc): $out"
[ "$rc" = 0 ] || fail "the merge guard still has a rule for the Bitbucket tool"
out="$(merge_guard "forge_pr_merge 7")"; rc=$?
echo "the merge guard, asked about a direct merge through the host layer (rc=$rc): $out"
case "$rc $out" in "2 "*scripts/handover/pr-merge.sh*) ;; *) fail "the merge guard no longer refuses a direct merge through the host layer" ;; esac
hits="$(grep -rli bitbucket scripts/hooks scripts/backends.json scripts/guardrails/guards.json scripts/himmelctl/lib/bypass-flags.json scripts/lib/override-env.sh --exclude-dir=node_modules)"
case $? in
    1) echo "the guards and their lists: none names Bitbucket" ;;
    0) fail "a guard or its list still names Bitbucket: $(printf '%s\n' "$hits" | sed 's#.*/##' | sort | paste -sd' ' -)" ;;
    *) fail "the guards cannot be read" ;;
esac
echo "EVIDENCE-CLAIM holds"
