#!/usr/bin/env bash
# evidence: with the folder above the PHI root list locked, the qmd gate, the headless claude lane and the chief-kit classifier refuse a listed root, the qmd gate also refuses a config folder that is a dangling link, and a truly absent list is still a miss.
# verify: fix
# mutate: scripts/qmd/qmd-jina-gate.mjs::if (!dirProvable(cfgDir)) throw
# not-shown: a real outbound request to Jina or OpenRouter; only the local refusal is run (https://jina.ai/embeddings, https://openrouter.ai/docs)
# billed-exempt: runs only local refusal checks; the claude lane line calls the egress check, never a model
set -u

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
repo="$PWD"
[ "$(id -u)" -ne 0 ] || { echo "setup: root ignores mode 000"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-8950.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
w="$(cd "$w" && pwd -P)"
trap 'chmod -R u+rwX "$w" 2>/dev/null; rm -rf "$w"' EXIT

mkdir -p "$w/root" "$w/hand" "$w/qmdcfg" "$w/absent/.config" "$w/locked/.config/claude-glm"
printf '%s\n' "$w/root" >"$w/locked/.config/claude-glm/phi-roots"
printf 'collections:\n  himmel:\n    path: %s\n    pattern: "**/*.md"\nmodels:\n  embed: openai:jina-embeddings-v3\n  openai_base_url: https://api.jina.ai/v1\n' "$w/root" >"$w/index.yml"
chmod 000 "$w/locked/.config"
mkdir -p "$w/dangling/.config"
ln -s "$w/nowhere" "$w/dangling/.config/claude-glm"

bad=""
run() {
    env -u CLAUDE_GLM_CONFIG_DIR -u LUNA_VAULT -u LUNA_VAULT_PATH -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL -u QMD_OPENAI_BASE_URL \
        HOME="$1" HANDOVER_DIR="$w/hand" QMD_CONFIG_DIR="$w/qmdcfg" "${@:2}" >"$w/out" 2>&1
}
check() {
    local label="$1" want="$2" got="$3"
    echo "   $label: $got (want $want)"
    [ "$got" = "$want" ] || bad="$bad [$label]"
}
for home in locked absent; do
    echo "$home: the config folder's parent is $([ "$home" = locked ] && echo 'at mode 000, the root listed' || echo 'open, no list')"
    rc=0; run "$w/$home" node "$repo/scripts/qmd/qmd-jina-gate.mjs" "$w/index.yml" || rc=$?
    check "$home qmd gate exit" "$([ "$home" = locked ] && echo 3 || echo 0)" "$rc"
    rc=0; run "$w/$home" python3 -I "$repo/scripts/handover/chief-kit/salus_marked.py" salus "$w/root" || rc=$?
    check "$home classifier exit" "$([ "$home" = locked ] && echo 0 || echo 10)" "$rc"
    # shellcheck disable=SC2016 # expands in the child shell
    run "$w/$home" env HIMMEL_CLAUDE_LANE=openrouter bash -c '. "$1" && claude_lane_egress "$2"' _ "$repo/scripts/lib/claude-lane.sh" "$w/root"
    if grep -q 'guard config' "$w/out"; then got=guard; elif grep -q 'no known corpus' "$w/out"; then got=miss; else got=other; fi
    check "$home claude lane" "$([ "$home" = locked ] && echo guard || echo miss)" "$got"
done

echo "dangling: the config folder is a link to nowhere"
rc=0; run "$w/dangling" node "$repo/scripts/qmd/qmd-jina-gate.mjs" "$w/index.yml" || rc=$?
check "dangling qmd gate exit" 3 "$rc"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong result for$bad"
exit 1
