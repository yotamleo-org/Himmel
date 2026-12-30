#!/usr/bin/env bash
# evidence: generating the tool profiles keeps a value the user wrote into a key file the generator had written, whether the server entry changed or stopped naming it, and says so without a value
# verify: fix
# mutate: scripts/mcp/build-mcp-profiles.mjs::digests.set(n, digest)
# not-shown: a list from before the change and a damaged list, which the suite of the generator covers
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="${EVIDENCE_REPO:-$PWD}"
w="$(mktemp -d "${TMPDIR:?}/ev-mcp.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
node_dir="$(dirname "$(command -v node)")" || fail "no node"
home="$w/home"
dir="$home/.config/himmel/mcp-secrets/onepassword"
mkdir -p "$home" "$w/out" || fail "no made-up home"

ours() { printf '{"mcpServers":{"onepassword":{"type":"stdio","command":"node","args":["-e","0"],"env":{%s}},"graphify":{"type":"stdio","command":"node"}}}\n' "$1" >"$home/.claude.json"; }
gen() { env -i PATH="$node_dir:/usr/bin:/bin" HOME="$home" HIMMEL_MCP_PROFILES_OUT="$w/out" node "$src/scripts/mcp/build-mcp-profiles.mjs" >"$w/gen.log" 2>&1; }
holds() { [ "$(cat "$dir/$1" 2>/dev/null)" = "$2" ]; }
named() { grep -q "kept the existing key file.*$1" "$w/gen.log" && ! grep -qE 'theirs|first|second' "$w/gen.log"; }

ours '"EDITED_TOKEN":"first","DROPPED_TOKEN":"first","OWN_TOKEN":"first"'
gen || fail "the first run fails"
printf 'theirs' >"$dir/EDITED_TOKEN"
printf 'theirs' >"$dir/DROPPED_TOKEN"
ours '"EDITED_TOKEN":"second","OWN_TOKEN":"second"'
gen || fail "the second run fails"
holds EDITED_TOKEN theirs || fail "the user's value was replaced after the entry changed"
named EDITED_TOKEN || fail "the run does not name the edited file, or prints a value"
echo "ok   the user's value is kept when the entry changes, and the run names the file"
holds DROPPED_TOKEN theirs || fail "the user's value was removed with the dropped variable"
named DROPPED_TOKEN || fail "the run does not name the dropped file, or prints a value"
echo "ok   the user's value is kept when the entry drops the variable, and the run names the file"
holds OWN_TOKEN second || fail "a key file the generator wrote is not updated"
ours '"OP_HOST":"127.0.0.1"'
gen || fail "the third run fails"
[ ! -e "$dir/OWN_TOKEN" ] || fail "a key file the generator wrote is not removed"
echo "ok   the generator's own key file is still updated and removed"
echo "EVIDENCE-CLAIM holds"
