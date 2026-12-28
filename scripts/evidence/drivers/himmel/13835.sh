#!/usr/bin/env bash
# evidence: Setup's list of keys to ask for holds neither the Perplexity nor the xAI key, both names stay known to the import, and a saved install answer that names them still loads.
# verify: fix
# mutate: scripts/himmelctl/bin.js::!RETIRED_SETUP_KEYS.includes(k)
# not-shown: a real import and the terminal walk; the suites test-himmel-secrets.sh and test-wizard-secrets-step.sh run those (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13835.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/cache" "$w/proj" || fail "no scratch folders"
git init -q "$w/proj" || fail "no scratch repository"
export HIMMEL_SECRETS_KEYRING=off
export HOME="$w/home"
export USERPROFILE="$w/home"
export HIMMELCTL_CACHE_DIR="$w/cache"
export HIMMELCTL_INTERACTIVE=0
export HIMMELCTL_REPO_ROOT="$repo"
unset CLAUDECODE

echo "1. the keys setup asks for"
asked="$(node -p 'require(process.argv[1]).secrets.map((e) => e.name).join("\n")' "$repo/scripts/himmelctl/lib/secrets-manifest.json")" || fail "the list cannot be read"
grep -Fxq GEMINI_API_KEY <<<"$asked" || fail "control: the list lacks a key that setup does ask for"
if grep -Eq '^(PERPLEXITY|XAI)_API_KEY$' <<<"$asked"; then
    fail "setup still asks for one of the two keys"
else
    [ "$?" -eq 1 ] || fail "cannot check the list"
fi
echo "Gemini remains in setup, Perplexity and xAI are absent"

echo "2. the names the import knows"
known="$(bash "$repo/scripts/lib/himmel-secrets" names --class secret)" || fail "the names cannot be listed"
for k in PERPLEXITY_API_KEY XAI_API_KEY; do
    grep -Fxq "$k" <<<"$known" || fail "the import no longer knows $k"
done
echo "import recognises both names"

load() {
    printf '{"schemaVersion":2,"profile":"starter","devOverlay":false,"scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false,"channel":"stable","secrets":{%s}}\n' "$1" > "$w/saved.json" || fail "cannot write the saved profile"
    out="$(cd "$w/proj" && node "$repo/scripts/himmelctl/bin.js" install --dry-run --from-profile "$w/saved.json" 2>&1 </dev/null)"
    rc=$?
    echo "exit $rc"
}

echo "3. a saved answer that names both keys"
load '"PERPLEXITY_API_KEY":"card","XAI_API_KEY":"card"'
[ "$rc" -eq 0 ] || fail "a saved answer with both names is refused"

echo "4. a saved answer that names an unknown key"
load '"NO_SUCH_KEY":"card"'
[ "$rc" -ne 0 ] || fail "control: an unknown name is accepted"
case "$out" in *"unknown secret 'NO_SUCH_KEY'"*) ;; *) fail "control: the refusal does not name the unknown key" ;; esac

echo "EVIDENCE-CLAIM holds"
