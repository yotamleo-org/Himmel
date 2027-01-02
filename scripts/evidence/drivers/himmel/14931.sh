#!/usr/bin/env bash
# evidence: Himmel's GitHub plugin asks gh alone, also in a project whose address is on bitbucket.org, and names no Bitbucket key; Luna keeps a bitbucket.org link as an ordinary page, calls that source GitHub, still refuses a GitHub link when it is switched off, and no text or program of the two plugins names Bitbucket
# verify: fix
# mutate: marketplace/plugins/obsidian-triage/tools/lib/clip-settings.mjs::["repos", ["github.com"]],
# mutate-with: ["repos", ["github.com", "bitbucket.org"]],
# not-shown: a real sign-in with gh, a reply or resolve on a real pull request, and a whole nightly run over saved links
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="$PWD"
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

gh_plugin() { (cd "$box/project" && PATH="$box/bin:$PATH" XDG_CACHE_HOME="$box/cache" HOME="$box" node "$root/plugins/himmel-gh/lib/$1" 2>&1); }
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
echo "EVIDENCE-CLAIM holds"
