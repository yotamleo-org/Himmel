#!/usr/bin/env bash
# evidence: a Go test that imports cleangit starts with none of the variables Git calls local to a repository, so the repository it makes is its own, also when it is started from a Git hook.
# verify: fix
# mutate: core/internal/cleangit/cleangit.go::"GIT_CONFIG_PARAMETERS",
# billed-exempt: local Go tests with the standard library only
# not-shown: the other Go tests that import the helper, which run in Core CI; a Git other than the one on the recording machine; macOS. Requires Go from core/go.mod and Git.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f core/internal/cleangit/cleangit.go ] || fail "no core/internal/cleangit at this ref"
for tool in go git; do
    command -v "$tool" >/dev/null 2>&1 || { echo "setup: $tool is required" >&2; exit 2; }
done
w="$(mktemp -d "${TMPDIR:?}/ev-14484.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
cp -R core "$w/core" || fail "cannot copy core"
module="$(sed -n 's/^module //p' core/go.mod)"
names="$(git rev-parse --local-env-vars) GIT_INTERNAL_SUPER_PREFIX" || fail "git lists no local variables"
mkdir "$w/core/internal/evprobe" || fail "no probe directory"
cat >"$w/core/internal/evprobe/probe_test.go" <<GO
package evprobe

import (
	"os"
	"os/exec"
	"strings"
	"testing"

	_ "$module/internal/cleangit"
)

func TestProbe(t *testing.T) {
	left := 0
	for _, name := range strings.Fields(os.Getenv("PROBE_NAMES")) {
		if _, set := os.LookupEnv(name); set {
			left++
			t.Errorf("still set: %s", strings.ReplaceAll(strings.ToLower(name), "_", " "))
		}
	}
	t.Logf("variables still set: %d", left)
	dir := t.TempDir()
	if exec.Command("git", "-C", dir, "init", "-q").Run() != nil {
		t.Fatal("the test could not make its own repository")
	}
	out, err := exec.Command("git", "-C", dir, "rev-parse", "--is-bare-repository").Output()
	if err != nil || strings.TrimSpace(string(out)) != "false" {
		t.Fatal("the test's own repository took a setting of the caller: it is bare")
	}
	t.Log("the test's own repository is its own")
}
GO

gotest() {
    (cd "$w/core" && GOTOOLCHAIN=local GOPROXY=off go test -gcflags=runtime=-dwarf=false -count=1 -v "$@" 2>&1)
}

gotest -run '^$' ./internal/evprobe ./internal/cleangit >/dev/null || { echo "setup: the Go tests do not compile" >&2; exit 2; }

echo "== a test started with the variables of another repository"
hook=(PROBE_NAMES="$names")
for name in $names; do hook+=("$name=/another/repository"); done
hook+=(GIT_CONFIG_COUNT=0 "GIT_CONFIG_PARAMETERS='core.bare=true'")
out="$(export "${hook[@]}"; gotest -run '^TestProbe$' ./internal/evprobe)"
rc=$?
printf '%s\n' "$out" | sed -n 's/^ *probe_test\.go:[0-9]*: /   /p'
[ "$rc" -eq 0 ] || fail "the test kept variables of the caller's repository"
case "$out" in *"--- PASS: TestProbe "*) ;; *) fail "the probe did not run" ;; esac

echo "== the package's own tests"
tests=(TestNamesCoverGitLocalEnvironment TestInheritedNamesAreGone TestInheritedChildFlagStillStartsChild)
out="$(gotest ./internal/cleangit)"
rc=$?
[ "$rc" -eq 0 ] || fail "go test cleangit ended with $rc"
for name in "${tests[@]}"; do
    case "$out" in *"--- PASS: $name "*) ;; *) fail "no pass line for $name" ;; esac
done
case "$out" in *"--- SKIP"*) fail "a test was skipped" ;; esac
echo "passed: ${#tests[@]} tests, cleangit"

echo "EVIDENCE-CLAIM holds"
