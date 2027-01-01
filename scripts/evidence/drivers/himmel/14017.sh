#!/usr/bin/env bash
# evidence: the two shipped review critics that run on Claude, claude-pair and claude_floor, name claude-opus-5-6 when read through the panel's own registry reader.
# verify: fix
# not-shown: a paid review run on Opus 5.6 (https://platform.claude.com/docs/en/about-claude/models/overview; the changed values are model names handed to paid calls, which need a sign-in and a network)
# mutate: scripts/handover/critics.json::"claude_floor": { "slug": "claude"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
. scripts/lib/prim.sh || fail "no prim.sh"
work="$(tmpdir)" || fail "no work directory"
trap 'rm -rf "$work"' EXIT
export HOME="$work" HIMMEL_POLICY_FOLLOWS_HOME=1

unset CRITICS_JSON
rows="$(CRITICS_BASE_JSON="$PWD/scripts/handover/critics.json" node -e '
const reg = require("./scripts/handover/critic-pair.cjs").baseRegistry(process.cwd());
const pair = (reg.standby || []).find((r) => r.slug === "claude-pair");
console.log(((pair && pair.model) || "none") + " " + ((reg.claude_floor && reg.claude_floor.model) || "none"));
')" || fail "the registry reader did not answer"
read -r pair floor <<< "$rows"
echo "claude-pair names $pair, claude_floor names $floor, as the reader answers"
[ "$pair $floor" = "claude-opus-5-6 claude-opus-5-6" ] || fail "the critics name $pair and $floor, not Opus 5.6"

echo "EVIDENCE-CLAIM holds"
