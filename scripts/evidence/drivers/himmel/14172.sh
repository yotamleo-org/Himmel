#!/usr/bin/env bash
# evidence: today's policy script reads a guard list of the wrong form in config.json as a broken file, as the Go program does, and the program verifies a helper a check starts through a second folder variable.
# not-shown: that the program runs no check of a chain unless every one verifies, and its deadline on an open input, stubbed out here because the sandbox has no module cache; those Go tests run in the Core CI workflow. A live session, because no hook table calls the program yet, and macOS. Requires Go from core/go.mod and Node. (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/lib/policy.mjs::objects.some(value
# billed-exempt: local node and go test with the standard library only
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/policy.mjs ] || fail "no policy script at this ref"
[ -d core/internal/integrity ] || fail "no core/internal/integrity at this ref"
for tool in go node; do
    command -v "$tool" >/dev/null 2>&1 || { echo "setup: $tool is required" >&2; exit 2; }
done
w="$(mktemp -d "${TMPDIR:?}/ev-14172.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home/.himmel" || fail "no scratch home"
bad=""

echo "== a guard list of the wrong form"
signer() {
    local label=$1 text=$2 want=$3 got
    printf '%s' "$text" > "$w/home/.himmel/config.json" || fail "cannot write the config"
    got="$(HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1 node scripts/lib/policy.mjs signer)" || fail "policy.mjs ended non-zero"
    case "$got" in
        *"$want"*) echo "   $label: as expected" ;;
        *) echo "   $label: not as expected"; bad="$bad $label" ;;
    esac
}
signer "guards-list" '{"policy":{"guards":[]}}' 'invalid policy'
signer "workflow-list" '{"policy":{"workflowGuards":"x"}}' 'invalid policy'
signer "null-lists" '{"policy":{"guards":null,"workflowGuards":null}}' '"layer":"default"'

echo "== helpers behind a second folder variable"
out="$(cd core && GOTOOLCHAIN=local GOPROXY=off go test -gcflags=runtime=-dwarf=false -count=1 -v -run '^TestHelperSecondVar$' ./internal/integrity 2>&1)"
rc=$?
case "$out" in *"--- SKIP"*) fail "the test was skipped" ;; esac
case "$out" in
    *"--- PASS: TestHelperSecondVar "*) echo "   integrity: 1 of 1 pass" ;;
    *) echo "   integrity: 0 of 1 pass"; bad="$bad integrity" ;;
esac
[ "$rc" -eq 0 ] || bad="$bad integrity-rc$rc"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
