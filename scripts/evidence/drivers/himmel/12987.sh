#!/usr/bin/env bash
# evidence: the macOS cadence matrix and concurrency suites pass when the python3 they run cannot import yaml, as on a stock Mac
# verify: fix
# mutate: scripts/lib/testlib-yaml-to-json.sh::file="$1"
set -u
# not-shown: a real Mac mini (a PATH shim hides the yaml module from python3 instead) and the Ruby reader on a host with no ruby (the yaml-to-json helper test covers that path) (https://docs.python.org/3/library/sys.html#sys.modules)

ROOT="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}" || exit 2
bad=0
real_py="$(command -v python3)" || { echo "EVIDENCE-CLAIM fails: no python3 on PATH"; exit 1; }
tmpd=$(mktemp -d "${TMPDIR:?}/nopyyaml.XXXXXX") || exit 2 # prim-ok: private shim dir in the recorder sandbox
trap 'rm -rf "$tmpd"' EXIT

make_shim() {
  local dir="$1" forms="$2"
  mkdir -p "$dir"
  cat > "$dir/python3" <<SH
#!/bin/sh
case "\$1 \$2" in
  $forms)
    flag=\$2; shift 2
    if [ "\$flag" = -c ]; then prog=\$1; shift; else prog="exec(compile(sys.stdin.read(), '<stdin>', 'exec'))"; fi
    exec "$real_py" -I -c "import sys; sys.modules['yaml'] = None
\$prog" "\$@" ;;
esac
exec "$real_py" "\$@"
SH
  chmod +x "$dir/python3"
}

run_suites() {
  local label="$1" dir="$2" s
  printf '%s\n' scripts/ci/test-macos-cadence-matrix.sh scripts/ci/test-macos-cadence-concurrency.sh > "$tmpd/only"
  (cd "$ROOT" && PATH="$dir:$PATH" SUITE_TIER_MODE=pr SUITE_SANDBOX=off HIMMEL_TMP_ROOT="$tmpd/runner" \
    bash scripts/ci/run-shell-tests.sh --only-list "$tmpd/only" scripts) > "$tmpd/out" 2>&1
  for s in scripts/ci/test-macos-cadence-matrix.sh scripts/ci/test-macos-cadence-concurrency.sh; do
    if grep -q "^\[PASS\] $s " "$tmpd/out"; then
      echo "$label: $s PASS"
    else
      bad=$((bad + 1))
      echo "$label: $s not passed"
    fi
  done
  grep -m 1 -o 'ModuleNotFoundError: .*' "$tmpd/out" | sed 's/^/    /'
}

probe() {
  local got
  got="$(PATH="$1:$PATH" python3 -I - <<'PY' 2>&1
try:
    import yaml
    print("imports yaml")
except ImportError:
    print("cannot import yaml")
PY
)"
  echo "probe: suite python3 $got"
  [ "$got" = "cannot import yaml" ] || { echo "driver setup failed: the shim did not hide yaml"; exit 2; }
}

make_shim "$tmpd/suites-no-yaml" "'-I -'"
probe "$tmpd/suites-no-yaml"
run_suites "suite python3 without yaml" "$tmpd/suites-no-yaml"

if command -v ruby >/dev/null 2>&1; then
  make_shim "$tmpd/no-yaml" "'-I -'|'-I -c'"
  probe "$tmpd/no-yaml"
  if PATH="$tmpd/no-yaml:$PATH" python3 -I -c 'import yaml' 2>/dev/null; then
    echo "driver setup failed: python3 -c still imports yaml"; exit 2
  fi
  run_suites "no python3 imports yaml (stock Mac)" "$tmpd/no-yaml"
else
  echo "no ruby on this host: the every-python3-without-yaml run is skipped"
fi

if [ "$bad" -eq 0 ]; then
  echo "EVIDENCE-CLAIM holds"
  exit 0
fi
echo "EVIDENCE-CLAIM fails: $bad cadence suite run(s) went red without PyYAML"
exit 1
