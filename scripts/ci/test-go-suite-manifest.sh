#!/usr/bin/env bash
# Promise: a Go test file that did not run is never listed as run, and a cut report reads as partial.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
writer="$here/go-suite-manifest.py"
keeps_list() {
  local wf="$1" want yml="$here/../../.github/workflows/$1.yml"
  shift
  for want in "$@" '  schedule:'; do
    grep -qF -- "$want" "$yml" || { echo "FAIL - $wf.yml keeps no nightly Go list: missing '$want'" >&2; exit 1; }
  done
}
# shellcheck disable=SC2016
keeps_list core 'go test -race -count=1 -json "${packages[@]}"' 'go list -race -json "${packages[@]}"' \
  'manifest-go-core-${{ matrix.part }}.txt' 'name: go-suite-manifest-core-${{ matrix.part }}'
keeps_list controlplane 'go test -race -count=1 -json ./...' 'go list -race -json ./...' \
  manifest-go-controlplane.txt 'name: go-suite-manifest-controlplane'
echo "ok - core and controlplane keep their Go lists and run at night"
# shellcheck source=../lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$here/../lib/himmel-tmp.sh" || exit 1
scratch=$(himmel_tmp_mkdir go-suite-manifest) || exit 1
[ -d "$scratch" ] || exit 1
trap 'rm -rf "$scratch"' EXIT
unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_PREFIX GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
cd "$scratch" || exit 1
git init -q || exit 1
mkdir -p mod/{ok,skipped,failed,other} || exit 1
echo 'module example.org/mod' > mod/go.mod
echo 'go 1.20' >> mod/go.mod
make_test() {
  printf 'package %s\nimport "testing"\nfunc %s(t *testing.T) { %s }\n' "$2" "$4" "$3" > "mod/$1" || exit 1
}
make_test ok/a_test.go ok '' TestCase
make_test ok/b_test.go ok_test '' TestOutside
make_test ok/c_test.go ok 't.Skip()' TestAllSkipped
make_test skipped/s_test.go skipped 't.Skip()' TestCase
make_test failed/f_test.go failed 't.Fail()' TestCase
make_test other/o_test.go other '' TestCase
printf '//go:build excluded\n\npackage ok\n' > mod/ok/excluded_test.go || exit 1
printf 'package ok\nimport "testing"\nfunc BenchmarkCase(b *testing.B) {}\n' > mod/ok/d_test.go || exit 1
git add mod || exit 1

cat > expected <<'EOF'
ran 1 mod/failed/f_test.go
ran 0 mod/ok/a_test.go
ran 0 mod/ok/b_test.go
skip mod/ok/c_test.go
skip mod/ok/d_test.go
skip mod/skipped/s_test.go
EOF
check_manifest() {
  python3 "$writer" --packages packages.json --report events.jsonl --out results/manifest.txt || exit 1
  diff -u expected results/manifest.txt || exit 1
}

cat > packages.json <<EOF
{"Dir":"$PWD/mod/ok","ImportPath":"example.org/mod/ok","TestGoFiles":["a_test.go","c_test.go","d_test.go"],
 "XTestGoFiles":["b_test.go"],"IgnoredGoFiles":["excluded_test.go"]}
{"Dir":"$PWD/mod/skipped","ImportPath":"example.org/mod/skipped","TestGoFiles":["s_test.go"]}
{"Dir":"$PWD/mod/failed","ImportPath":"example.org/mod/failed","TestGoFiles":["f_test.go"]}
{"Dir":"$PWD/mod/other","ImportPath":"example.org/mod/other","TestGoFiles":["o_test.go"]}
EOF
cat > events.jsonl <<'EOF'
{"Package":"example.org/mod/other","Action":"skip"}
{"Package":"example.org/mod/ok","Test":"TestAllSkipped","Action":"run"}
{"Package":"example.org/mod/ok","Test":"TestAllSkipped","Action":"skip"}
{"Package":"example.org/mod/ok","Test":"TestOutside","Action":"run"}
{"Package":"example.org/mod/ok","Test":"TestOutside","Action":"pass"}
{"Package":"example.org/mod/ok","Test":"TestCase","Action":"run"}
{"Package":"example.org/mod/skipped","Test":"TestCase","Action":"run"}
{"Package":"example.org/mod/skipped","Test":"TestCase","Action":"skip"}
{"Package":"example.org/mod/skipped","Action":"pass"}
{"Package":"example.org/mod/failed","Test":"TestCase","Action":"run"}
{"Package":"example.org/mod/failed","Test":"TestCase","Action":"pass"}
{"Package":"example.org/mod/failed","Action":"fail"}
{"Package":"example.org/mod/ok","Test":"TestCase","Action":"pass"}
{"Package":"example.org/mod/ok","Action":"pass"}
EOF
check_manifest
sed -i.bak '/mod\/other/d' events.jsonl || exit 1
echo partial >> expected
check_manifest
echo "ok - interleaved results, skips, failures, absent files and a report cut between packages"

if command -v go >/dev/null; then
  sed -i.bak '$d' expected
  (
    cd mod || exit 1
    export GOWORK=off GOFLAGS=
    go list -json ./ok ./skipped ./failed > ../packages.json || exit 1
    rc=0
    go test -count=1 -json ./ok ./skipped ./failed > ../events.jsonl || rc=$?
    [ "$rc" = 1 ]
  ) || exit 1
  check_manifest
  echo "ok - real Go run excludes the build-tagged file and the unselected package"
else
  echo "SKIP - Go unavailable for the live fixture"
fi

mkdir -p mod/crashed || exit 1
make_test crashed/x_test.go crashed '' TestHung
git add mod/crashed || exit 1
cat > packages.json <<EOF
{"Dir":"$PWD/mod/crashed","ImportPath":"example.org/mod/crashed","TestGoFiles":["x_test.go"]}
EOF
cat > events.jsonl <<'EOF'
{"Package":"example.org/mod/crashed","Test":"TestHung","Action":"run"}
{"Package":"example.org/mod/crashed","Action":"fail"}
EOF
printf '%s\n' 'ran 1 mod/crashed/x_test.go' partial > expected
check_manifest
echo "ok - a test that never finished reads red and leaves the list partial"

cat > events.jsonl <<'EOF'
{"Package":"example.org/mod/crashed","Action":"fail"}
EOF
echo partial > expected
check_manifest
echo "ok - a failed package that started no test leaves the list partial"

cat > events.jsonl <<'EOF'
[]
{"Package":"example.org/mod/crashed","Test":"TestHung","Action":"run"}
{"Package":"example.org/mod/crashed","Test":"TestHung","Action":"pass"}
{"Package":"example.org/mod/crashed","Action":"pass"}
EOF
printf '%s\n' 'ran 0 mod/crashed/x_test.go' partial > expected
check_manifest
echo "ok - a line that is no event reads as a damaged report"
