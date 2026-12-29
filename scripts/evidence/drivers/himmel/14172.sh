#!/usr/bin/env bash
# evidence: the Go program runs no check of a chain unless every one of them verifies, ends a call whose input stays open within the entry's deadline, verifies a helper a check starts through a second folder variable, and reads a guard list of the wrong form as a broken config.json, as today's policy script now does.
# verify: fix
# mutate: core/internal/dispatch/dispatch.go::found = true
# billed-exempt: local Go tests with the standard library only
# not-shown: a live session, because no hook table calls the program yet (https://docs.anthropic.com/en/docs/claude-code/hooks); and macOS. Requires Go from core/go.mod, Node and Git.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -d core/internal/dispatch ] || fail "no core/internal/dispatch at this ref"
for tool in go node git; do
    command -v "$tool" >/dev/null 2>&1 || { echo "setup: $tool is required" >&2; exit 2; }
done
w="$(mktemp -d "${TMPDIR:?}/ev-14172.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
sandbox="$w/core-ev"
mkdir "$sandbox" || fail "no sandbox"
cp -R core scripts "$sandbox/" || fail "cannot copy core and scripts"
git -C "$sandbox" init -q || fail "git init"
git -C "$sandbox" add core scripts || fail "git add"
bad=""

gotests() {
    local pkg=$1 out rc name n=0 got=0
    shift
    out=$(cd "$sandbox/core" && GOTOOLCHAIN=local GOPROXY=off go test -gcflags=runtime=-dwarf=false -count=1 -v \
        -run "^($(IFS='|'; echo "$*"))\$" "$pkg" 2>&1)
    rc=$?
    for name in "$@"; do
        n=$((n + 1))
        case "$out" in
            *"--- PASS: $name "*) got=$((got + 1)) ;;
            *) echo "   missing: test $n of ${pkg##*/}"; bad="$bad ${pkg##*/}-$n" ;;
        esac
    done
    [ "$rc" -eq 0 ] || { echo "   go test ${pkg##*/} ended with $rc"; bad="$bad ${pkg##*/}-rc$rc"; }
    echo "   ${pkg##*/}: $got of $n pass"
    case "$out" in *"--- SKIP"*) fail "a test was skipped" ;; esac
}

echo "== no check of a chain that does not verify"
gotests ./internal/dispatch TestBadChainRunsNothing TestBadGroupStopsAll TestUntriggeredRefuses \
    TestChangedWatchdogOk TestLateChangeRefuses TestSecondVarRefuses
echo "== helpers behind a second folder variable"
gotests ./internal/integrity TestHelperSecondVar
echo "== the reported run, an open input, and the guard lists"
gotests ./internal/cli TestReportBadChain TestHookOpenInputEnds TestPolicyFileAsToday

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
