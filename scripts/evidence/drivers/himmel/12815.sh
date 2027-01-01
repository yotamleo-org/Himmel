#!/usr/bin/env bash
# evidence: himmelctl config list lanes prints each set lane switch with its value and its provenance file, instead of one placeholder row.
# verify: fix
# mutate: scripts/himmelctl/bin.js::path.basename(lanesLocalPath()));
# not-shown: a lane switch written through config set lane (the overlay file is written by hand; https://github.com/yotamleo-org/Himmel/blob/main/docs/configuration.md), and a real operator machine's lane registry
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="${EVIDENCE_REPO:-$(git rev-parse --show-toplevel)}"
w="$(mktemp -d "${TMPDIR:?}/ev-12815.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
command -v node >/dev/null 2>&1 || fail "node is missing"

mkdir -p "$w/home" "$w/repo/scripts/lanes"
for d in guardrails lib; do ln -s "$repo/scripts/$d" "$w/repo/scripts/$d"; done
printf '{"lanes":[{"id":"codex-exec","probe":{"kind":"always"}},{"id":"gemini","probe":{"kind":"never"}}]}\n' > "$w/repo/scripts/lanes/lanes.local.json"

out="$(HOME="$w/home" HIMMEL_LUNA_CONFIG_PATH="$w/config.json" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/home/no-lane-policy.json" HIMMELCTL_REPO_ROOT="$w/repo" node "$repo/scripts/himmelctl/bin.js" config list lanes 2>/dev/null)"
echo "1. two lane switches set in lanes.local.json, then: himmelctl config list lanes"
printf '%s\n' "$out" | sed 's/^/   /'

case "$out" in *"lanes.codex-exec: on (layer: lanes.local.json)"*) ;; *) fail "codex-exec is not listed as on with its source" ;; esac
case "$out" in *"lanes.gemini: off (layer: lanes.local.json)"*) ;; *) fail "gemini is not listed as off with its source" ;; esac
echo "EVIDENCE-CLAIM holds"
exit 0
