#!/usr/bin/env bash
# evidence: Both graph passes take their files from one shared step, and it gives the files below.
# verify: fix
# not-shown: a run with a model, which needs a provider (https://github.com/Graphify-Labs/graphify).
# mutate: scripts/graphify/semantic-merge.py::path = folded(path)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
step="${EVIDENCE_REPO:-$PWD}/scripts/graphify/semantic-merge.py"
[ -r "$step" ] || exit 2
w="$(mktemp -d "${HOME:?}/ev-14275.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/user"
unset CLAUDE_GLM_CONFIG_DIR
lists="$HOME/.config/claude-glm"
mkdir -p "$lists" "$w/out" "$w/C/one" "$w/C/two" "$w/C/three" || exit 2
for f in one two three; do echo x >"$w/C/$f/a.md"; done
: >"$w/C/one/.salus"
echo "$w/C/TWO" >"$lists/phi-roots"

n=0
check() {
    n=$((n + 1))
    [ "$1" = "$2" ] || fail "case $n: $2 (want $1)"
    echo "case $n: $2"
}

plan() {
    local rc
    rm -f "$w/plan.json"
    python3 "$step" plan --root "$w/C" --out "$w/out" --max-files 9 --plan "$w/plan.json" >/dev/null 2>&1
    rc=$?
    echo "exit $rc files $(python3 -c 'import json, sys; print(" ".join(json.load(open(sys.argv[1]))["batch"]))' "$w/plan.json" 2>/dev/null || echo none)"
}

check "exit 0 files three/a.md" "$(plan)"
got="$(set -o pipefail; printf './%s/a.md\0' one two three | python3 "$step" noncontent-filter --root "$w/C" 2>/dev/null | tr '\0' ' ')"
rc=$?
check "exit 0 kept ./three/a.md " "exit $rc kept $got"
rm "$lists/phi-roots" && mkdir "$lists/phi-roots" || exit 2
check "exit 2 files none" "$(plan)"

echo "EVIDENCE-CLAIM holds"
