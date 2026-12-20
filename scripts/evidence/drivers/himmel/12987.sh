#!/usr/bin/env bash
# evidence: the macOS cadence matrix and concurrency suites pass when the python3 they run cannot import yaml, as on a stock Mac
# verify: fix
# mutate: scripts/lib/testlib-yaml-to-json.sh:11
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
  local label="$1" dir="$2" s rc
  for s in "$ROOT/scripts/ci/test-macos-cadence-matrix.sh" "$ROOT/scripts/ci/test-macos-cadence-concurrency.sh"; do
    PATH="$dir:$PATH" bash "$s" > "$tmpd/out" 2>&1
    rc=$?
    echo "$label: ${s#"$ROOT"/} rc=$rc"
    if [ "$rc" -ne 0 ]; then
      bad=$((bad + 1))
      grep -m 3 -E 'FAIL|Error' "$tmpd/out" | sed "s|$ROOT/||g; s|$tmpd|<tmp>|g; s/^/    /"
    fi
  done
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
