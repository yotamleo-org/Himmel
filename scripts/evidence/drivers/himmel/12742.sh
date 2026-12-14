#!/usr/bin/env bash
# evidence: Operator config changes a workflow guard and a feature while a hard guard stays enforced and a symlink cannot turn the feature on.
# not-shown: Live harness dispatch and operator CLI writes.
# mutate: scripts/lib/policy.mjs:132
set -uo pipefail
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
lib=scripts/lib/policy.sh
[ -f "$lib" ] || fail "policy reader missing"
work=$(mktemp -d "${TMPDIR:?}/policy.XXXXXX") || exit 2 # prim-ok: isolated evidence sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work" HIMMEL_POLICY_FOLLOWS_HOME=1
. scripts/lib/load-dotenv.sh || exit 2
dir=$(_himmel_policy_dir) || exit 2
case "$dir" in "$work"/*) ;; *) exit 2 ;; esac
mkdir "$dir" || exit 2
cfg="$dir/config.json"
check() {
    local got
    got=$(bash "$lib" "$1" "$2") || exit 2
    printf '%s %s -> %s\n' "$1" "$2" "$got"
    [ "$got" = "$3" ] || fail "$2 expected $3"
}
check feature preview false
printf '%s\n' '{"policy":{"guards":{"require-quiet-run":"warn","block-read-secrets":"off"}},"features":{"preview":true}}' > "$cfg" || exit 2
check guard require-quiet-run warn
check guard block-read-secrets enforce
check feature preview true
mv "$cfg" "$work/planted" && ln -s "$work/planted" "$cfg" || exit 2
check feature preview false
echo 'EVIDENCE-CLAIM holds'
