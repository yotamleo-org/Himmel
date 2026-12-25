#!/usr/bin/env bash
# evidence: generating the tool profiles keeps a key file the user wrote, under another variable or the same one, and still updates and removes the files it wrote itself
# verify: fix
# mutate: scripts/mcp/build-mcp-profiles.mjs::mine.add(n);
# not-shown: a list file with damaged content, which the suite of the generator covers (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="${EVIDENCE_REPO:-$PWD}"
w="$(mktemp -d "${TMPDIR:?}/ev-mcp.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
node_dir="$(dirname "$(command -v node)")" || fail "no node"
home="$w/home"
dir="$home/.config/himmel/mcp-secrets/obsidian-vault"
mkdir -p "$dir" "$w/out" || fail "no made-up home"

ours() { printf '{"mcpServers":{"obsidian-vault":{"type":"stdio","command":"node","args":["-e","0"],"env":{%s}},"onepassword":{"type":"stdio","command":"node"},"graphify":{"type":"stdio","command":"node"}}}\n' "$1" >"$home/.claude.json"; }
gen() { env -i PATH="$node_dir:/usr/bin:/bin" HOME="$home" HIMMEL_MCP_PROFILES_OUT="$w/out" node "$src/scripts/mcp/build-mcp-profiles.mjs" >"$w/gen.log" 2>&1; }
holds() { [ "$(cat "$dir/$1" 2>/dev/null)" = "$2" ]; }

printf 'theirs' >"$dir/USER_OWN_TOKEN"
printf 'theirs' >"$dir/OBSIDIAN_API_KEY"
ours '"OBSIDIAN_API_KEY":"first","OLD_TOKEN":"first"'
gen || fail "the first run fails"
holds USER_OWN_TOKEN theirs || fail "the user's key under another variable is gone"
echo "ok   the user's key under another variable is kept"
holds OBSIDIAN_API_KEY theirs || fail "the user's key under our variable was replaced"
grep -q 'kept the existing key file.*OBSIDIAN_API_KEY' "$w/gen.log" || fail "the run does not say that it kept the file"
echo "ok   the user's key under our variable is kept and the run says so"

holds OLD_TOKEN first || fail "our own key file was not written"
ours '"OLD_TOKEN":"second"'
gen || fail "the second run fails"
holds OLD_TOKEN second || fail "a key file the generator wrote is not updated"
echo "ok   a key file the generator wrote is updated"
ours '"OBSIDIAN_HOST":"127.0.0.1"'
gen || fail "the third run fails"
[ ! -e "$dir/OLD_TOKEN" ] || fail "a key file the generator wrote is not removed"
holds OBSIDIAN_API_KEY theirs || fail "the user's key was removed with ours"
echo "ok   only the generator's own key file is removed"
echo "EVIDENCE-CLAIM holds"
