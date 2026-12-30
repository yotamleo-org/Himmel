#!/usr/bin/env bash
# evidence: the Go core builds as a static binary named himmel, and the version contract check rejects a binary that still calls itself himmel-core.
# not-shown: the shell parser and the debug, hook and config commands, stubbed here because the sandbox has no module cache; go test, the release job and darwin signing run in the Core CI workflow. Requires Go from core/go.mod and jq. (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/himmel/test-core-version.sh::contains "no command: usage on stderr"
# billed-exempt: local go build with the standard library only, and a shell check on shell stubs
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -d core/cmd/himmel ] || fail "no core/cmd/himmel at this ref"
[ ! -e core/cmd/himmel-core ] || fail "core/cmd/himmel-core is still here"
command -v go >/dev/null 2>&1 || { echo "setup: Go is required" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq is required" >&2; exit 2; }
sandbox=$(mktemp -d "${TMPDIR:-.}/core-ev.XXXXXX") || fail "no sandbox"  # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$sandbox"' EXIT

echo "1. go build ./cmd/himmel (packages with module dependencies stubbed)"
cp -R core "$sandbox/core" || fail "cannot copy core"
mkdir -p "$sandbox/sh/syntax" || fail "cannot make the parser stub"
printf 'module mvdan.cc/sh/v3\n\ngo 1.27\n' > "$sandbox/sh/go.mod"
printf 'package syntax\n' > "$sandbox/sh/syntax/syntax.go"
printf 'package main\n\nimport "io"\n\nfunc debugShell([]string, io.Reader, io.Writer) error { return nil }\n' > "$sandbox/core/cmd/himmel/debug.go"
cli="$sandbox/core/internal/cli"
find "$cli" -type f ! -name version.go -delete || fail "cannot trim the cli package"
printf 'package cli\n\nimport (\n\t"io"\n\t"time"\n)\n\ntype HookIO struct {\n\tStdin io.Reader\n\tStdout, Stderr io.Writer\n\tEnv []string\n\tStart time.Time\n\tEnding *Ending\n}\n\ntype Ending struct{}\n\nfunc EndOnSignal() *Ending { return nil }\n\nfunc RunHook([]string, HookIO) int { return 2 }\n\nfunc RunConfig([]string, io.Writer) error { return nil }\n\nfunc RunState([]string, []string, io.Writer) error { return nil }\n' > "$cli/stub.go"
rm -rf "$sandbox/core/internal/dispatch"
mkdir -p "$sandbox/core/internal/dispatch" || fail "cannot make the dispatch stub"
printf 'package dispatch\n\nvar IndexFormats []int\n\nfunc SchemaVersions() map[string]int { return nil }\n' > "$sandbox/core/internal/dispatch/stub.go"
printf 'module himmel/core\n\ngo 1.27\n\nrequire mvdan.cc/sh/v3 v3.0.0\n\nreplace mvdan.cc/sh/v3 => ../sh\n' > "$sandbox/core/go.mod"
rm -f "$sandbox/core/go.sum"
(cd "$sandbox/core" && GOTOOLCHAIN=local GOPROXY=off CGO_ENABLED=0 \
    go build -gcflags=runtime=-dwarf=false -ldflags='-s -w' -o "$sandbox/himmel" ./cmd/himmel) || fail "go build"
out=$("$sandbox/himmel" version) || fail "version did not run"
echo "   $out"
case "$out" in "himmel "*) ;; *) fail "version does not start with himmel" ;; esac
go version -m "$sandbox/himmel" | grep -F 'CGO_ENABLED=0' || fail "not built with CGO_ENABLED=0"

echo "2. the signing identifier in core.yml"
grep -E -- '--binary-identifier himmel([[:space:]]|$)' .github/workflows/core.yml >/dev/null || fail "core.yml does not sign as himmel"
echo "   --binary-identifier himmel"

sh_ver=$(awk '{ for (i = 1; i < NF; i++) if ($i == "mvdan.cc/sh/v3") { print $(i + 1); exit } }' core/go.mod)
stub() {
    local path=$1 name=$2
    cat > "$path" <<STUB
#!/bin/bash
case "\$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) os=unknown ;; esac
case "\$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) arch=unknown ;; esac
case "\$*" in
    "version --json") printf '{"triple":"%s","mvdan_sh":"$sh_ver","schemas":{},"index_formats":[],"go":"go1.0"}\n' "\$os-\$arch" ;;
    version) printf '$name %s mvdan.cc/sh/v3 $sh_ver\n' "\$os-\$arch" ;;
    "") echo "usage: $name <command>" >&2; exit 2 ;;
    *) echo "unknown command \"\$1\"" >&2; exit 2 ;;
esac
STUB
    chmod +x "$path"
}
stub "$sandbox/new" himmel
stub "$sandbox/old" himmel-core

echo "3. the version check on a stub named himmel"
HIMMEL_CORE_BIN="$sandbox/new" bash scripts/himmel/test-core-version.sh > "$sandbox/new.log" 2>&1 || fail "the check rejected a himmel build"
tail -n 1 "$sandbox/new.log"

echo "4. the version check on a stub named himmel-core"
if HIMMEL_CORE_BIN="$sandbox/old" bash scripts/himmel/test-core-version.sh > "$sandbox/old.log" 2>&1; then
    fail "the check accepted a himmel-core build"
fi
tail -n 1 "$sandbox/old.log"

echo "EVIDENCE-CLAIM holds"
