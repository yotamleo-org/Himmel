#!/usr/bin/env bash
# evidence: a generated Antigravity role profile resolves the role plugin set and the hook adapter allows its declared MCP server
# verify: feature
# mutate: scripts/t3/lib/profile-skills.sh::if ($r.resolve // "addon") == "role" then
# not-shown: the live T3 launch on the VM, still owed (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12929.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
t="$w/tree"
mkdir -p "$t/scripts/lanes" "$t/scripts/t3" "$t/scripts/codex" "$t/scripts/docs" "$t/scripts/verify" "$t/scripts/hooks" "$t/scripts/antigravity" "$t/.codex" "$t/.agents" "$t/docs" "$t/scripts/handover/chief-kit" "$w/home" || fail "no scratch tree"
copy() { mkdir -p "$t/$(dirname "$1")"; cp "$repo/$1" "$t/$1" || fail "cannot copy $1"; }
for f in scripts/lanes/plugin-profiles.json scripts/lanes/lanes.json scripts/lanes/profile-matrix.json scripts/lanes/profile-matrix.mjs \
    scripts/lanes/profile-launch-proof.json scripts/t3/antigravity-profiles.json scripts/t3/antigravity-profiles.sh scripts/codex/codex-profiles.json \
    scripts/verify/t3code-on-vm.sh scripts/docs/gen-profiles-catalog.sh $(jq -r '.harnesses[].wiringFiles[]' "$repo"/scripts/lanes/profile-matrix.json) \
    scripts/antigravity/install-antigravity-backstop.sh scripts/chokepoints.json docs/profiles-matrix.md docs/profiles-catalog.md .agents/skills.json scripts/handover/chief-kit/salus_marked.py; do
    copy "$f"
done
for d in scripts/lib scripts/t3/agy-skills .agents/skills scripts/hooks scripts/guardrails; do
    { mkdir -p "$t/$d" && cp -R "$repo/$d/." "$t/$d"; } || fail "cannot copy $d"
done
if [ -f "$repo/scripts/t3/lib/profile-skills.sh" ]; then
    mkdir -p "$t/scripts/t3/lib" && copy scripts/t3/lib/profile-skills.sh
fi
export HOME="$w/home" T3CODE_HOME="$w/t3"
cd "$t" || fail "no scratch tree"
step() { "$@" >"$w/out" 2>"$w/err" || { sed "s|$w|scratch|g" "$w/err"; echo "(end of stderr)"; fail "$* exited non-zero"; }; }

echo "1. profile-matrix.mjs --check"
step node scripts/lanes/profile-matrix.mjs --check
cat "$w/out"
echo "2. antigravity-profiles.sh --list"
step bash scripts/t3/antigravity-profiles.sh --list
while read -r name; do echo "  profile: $name;"; done <"$w/out"
grep -qx worker-docs "$w/out" || fail "no generated Antigravity profile"

echo "3. antigravity-profiles.sh --dry-run --profile worker-docs"
step bash scripts/t3/antigravity-profiles.sh --dry-run --profile worker-docs
got="$(sed -n "s/.*skip plugin '\([^']*\)': not installed.*/\1/p" "$w/err" | LC_ALL=C sort)"
want="$(jq -r '. as $d | $d.profiles["worker-docs"] as $r | ((($d.base // []) - ($r.drop // [])) + ($r.enable // []) + ($d.floor // [])) | unique | .[]' scripts/lanes/plugin-profiles.json | LC_ALL=C sort)"
for name in $got; do echo "  plugin: $name;"; done
[ -n "$want" ] && [ "$got" = "$want" ] || fail "worker-docs does not resolve its role plugin set"

echo "4. antigravity-hook-adapter.sh, a playwright snapshot"
unset HIMMEL_CONSOLE HIMMEL_SESSION_CLASS HANDOVER_DIR
. "$t/scripts/lib/sha256-bin.sh"
adapter() {
    local art hex providers=userdata/providers/antigravity
    # shellcheck disable=SC2119
    hex="$(printf '%s' "$1" | sha256_hex)" || fail "no instance hash"
    art="$T3CODE_HOME/$providers/$hex/antigravity-acp/brain/conv-1"
    mkdir -p "$art" || fail "no artifact directory"
    jq -cn --arg cwd "$t" --arg art "$art" '{hookEventName:"PreToolUse",conversationId:"conv-1",cwd:$cwd,artifactDirectoryPath:$art,
        transcriptPath:($art + "/transcript_full.jsonl"),toolCall:{id:"call_1",name:"call_mcp_tool",args:{ServerName:"playwright",ToolName:"browser_snapshot",Arguments:{}}}}' \
        | bash "$t/scripts/hooks/antigravity-hook-adapter.sh" 2>"$w/err"
}
out="$(adapter antigravity_worker-e2e)" || fail "the adapter exited non-zero for worker-e2e"
[ -z "$out" ] || fail "the adapter does not allow playwright on the generated worker-e2e profile"
echo "  worker-e2e: allowed;"
adapter antigravity_no-such-profile | grep -q 'does not declare' || fail "the adapter allows playwright outside a declaring profile"
echo "  no profile: denied;"

echo "5. profile-launch-sweep.sh, the chief cell without --operator-chief"
bash "$repo/scripts/t3/profile-launch-sweep.sh" --base-dir "$w" --project "$t" --out "$w/sweep" --cell chief/antigravity >"$w/out" 2>"$w/err"
rc=$?
[ "$rc" -eq 2 ] || fail "the sweep does not refuse the chief cell"
grep -q 'started by the operator only' "$w/err" || fail "the sweep refuses the chief cell for another reason"
echo "  chief cell: refused;"

echo "EVIDENCE-CLAIM holds"
