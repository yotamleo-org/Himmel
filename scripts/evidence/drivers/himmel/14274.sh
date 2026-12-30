#!/usr/bin/env bash
# evidence: the graph check gives one folder one answer however it is named: a run through another name of a private folder is refused, and ordinary names inside the checkout stay allowed.
# verify: fix
# mutate: scripts/guardrails/graphify-fence.sh::    for _GF_VIEW in 1 2; do _evaluate_view "$@"; done
# not-shown: the direct-eval and classify modes; the suite of the check carries rows for those
set -u

graph="$PWD/scripts/guardrails/graphify-fence.sh"
[ -f "$graph" ] || { echo "EVIDENCE-CLAIM fails: check-absent"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-14274.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/h" "$w/luna" "$w/hand" "$w/phi" "$w/code/own" || { echo "setup: no scratch tree"; exit 2; }
: >"$w/luna/note.md"
: >"$w/code/own/a.md"
ln -s "$w/luna" "$w/code/other" || { echo "setup: no link"; exit 2; }
ln -s "$w/code/own" "$w/code/again" || { echo "setup: no link"; exit 2; }
bad=""

sends() {
    (cd "$w/code" && env -u ANTHROPIC_BASE_URL -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN \
        -u OLLAMA_HOST -u OLLAMA_BASE_URL -u OLLAMA_MODEL -u GRAPHIFY_DECLARED_BACKEND \
        HOME="$w/h" LUNA_VAULT_PATH="$w/luna" HANDOVER_DIR="$w/hand" \
        CLAUDE_GLM_CONFIG_DIR="$w/phi" GRAPHIFY_HIMMEL_ROOT="$w/code" \
        bash "$graph" "$1" >/dev/null 2>&1)
    echo "$?"
}
row() {
    echo "   $1: exit $3, wanted $2"
    [ "$3" = "$2" ] || bad="$bad [$1]"
}

echo "== a graph run on private notes"
row "plain name, no backend named" 2 "$(sends "graphify update $w/luna/note.md")"
row "other name, no backend named" 2 "$(sends "graphify update $w/code/other/note.md")"

echo "== a graph run on the checkout"
row "plain name" 0 "$(sends "graphify update $w/code/own/a.md")"
row "other name" 0 "$(sends "graphify update $w/code/again/a.md")"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
