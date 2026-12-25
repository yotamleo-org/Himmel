#!/usr/bin/env bash
# evidence: the Go core runs a check that matches its pinned version, refuses one that changed, finds the same helper files for every shell script as today's runner, and its validator refuses a guard of an unknown tier or an unknown mode.
# verify: feature
# mutate: core/internal/dispatch/schema/registry.json::"items":{"enum":["off","warn","enforce"]},
# billed-exempt: local Go tests, no network
# not-shown: the dispatcher, telemetry and other platforms, which run in Core CI. Requires Go from core/go.mod with its modules already cached, Node and Git. (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -d core/internal/integrity ] || fail "no core/internal/integrity at this ref"
for tool in go node git; do
    command -v "$tool" >/dev/null 2>&1 || { echo "setup: $tool is required" >&2; exit 2; }
done
sandbox=$(mktemp -d "${TMPDIR:-.}/core-ev.XXXXXX") || fail "no sandbox"  # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$sandbox"' EXIT

cp -R core scripts "$sandbox/" || fail "cannot copy core and scripts"
(cd "$sandbox/core" && GOTOOLCHAIN=local GOPROXY=off go mod download) >/dev/null 2>&1 ||
    { echo "setup: the Go toolchain or modules of core/go.mod are not available offline" >&2; exit 2; }
git -C "$sandbox" init -q || fail "git init"
git -C "$sandbox" add core scripts || fail "git add"

gotests() {
    local pkg=$1 out rc name
    shift
    out=$(cd "$sandbox/core" && GOTOOLCHAIN=local GOPROXY=off go test -gcflags=runtime=-dwarf=false -count=1 -v \
        -run "^($(IFS='|'; echo "$*"))\$" "$pkg" 2>&1)
    rc=$?
    [ "$rc" -eq 0 ] || { printf '%s\n' "$out"; fail "go test $pkg ended with $rc"; }
    for name in "$@"; do
        case "$out" in *"--- PASS: $name "*) echo "passed: $name" ;; *) printf '%s\n' "$out"; fail "no pass line for $name" ;; esac
    done
    case "$out" in *"--- SKIP"*) fail "a test was skipped" ;; esac
}

gotests ./internal/integrity TestCleanMemberPasses TestTamperedGuardDenies TestTamperedSourcedLibDenies TestClosureParityWithNode
gotests ./internal/dispatch TestValidateRefusesUnknownTierAndMode

echo "EVIDENCE-CLAIM holds"
