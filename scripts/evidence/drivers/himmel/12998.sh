#!/usr/bin/env bash
# evidence: himmel's version contract check accepts a build that keeps the contract and rejects one that exits 42 on an unknown verb.
# not-shown: the Go core itself. This station has no host go, so the check runs against shell stubs; go build and go test run in the Core CI workflow (.github/workflows/core.yml). Also the darwin-arm64 binary on a Mac and the release job's signing.
# mutate: scripts/himmel/test-core-version.sh::[ "$fails" -eq 0 ]
# billed-exempt: hermetic Check 25 driver; runs a local shell check on shell stubs, makes no billed call
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
check=scripts/himmel/test-core-version.sh
[ -f "$check" ] && [ -f core/go.mod ] || fail "no core version check at this ref"
command -v jq >/dev/null 2>&1 || fail "no jq"
sandbox=$(mktemp -d "${TMPDIR:?}/core-ev.XXXXXX") || fail "no sandbox"  # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$sandbox"' EXIT

sh_ver=$(awk '{ for (i = 1; i < NF; i++) if ($i == "mvdan.cc/sh/v3") { print $(i + 1); exit } }' core/go.mod)

stub() {
    local path=$1 unknown_status=$2
    cat > "$path" <<STUB
#!/bin/bash
case "\$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) os=unknown ;; esac
case "\$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) arch=unknown ;; esac
case "\$*" in
    "version --json") printf '{"triple":"%s","mvdan_sh":"$sh_ver","schemas":{},"index_formats":[],"go":"go1.0"}\n' "\$os-\$arch" ;;
    version) printf 'himmel %s mvdan.cc/sh/v3 $sh_ver\n' "\$os-\$arch" ;;
    "") echo "usage: himmel version" >&2; exit 2 ;;
    *) echo "unknown command \"\$1\"" >&2; exit $unknown_status ;;
esac
STUB
    chmod +x "$path"
}
stub "$sandbox/good" 2
stub "$sandbox/bad" 42

echo "1. the check on a stub that keeps the contract"
HIMMEL_CORE_BIN="$sandbox/good" bash "$check"
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the check rejected a conforming build"

echo "2. the check on a stub that exits 42 on an unknown verb"
HIMMEL_CORE_BIN="$sandbox/bad" bash "$check"
rc=$?
echo "   exit $rc"
[ "$rc" -ne 0 ] || fail "the check accepted a build that exits 42"

echo "EVIDENCE-CLAIM holds"
