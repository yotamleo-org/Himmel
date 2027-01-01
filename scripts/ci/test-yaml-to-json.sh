#!/usr/bin/env bash
# scripts/ci/test-yaml-to-json.sh -- scripts/lib/testlib-yaml-to-json.sh on its PyYAML
# path, its Ruby path (PyYAML hidden) and with no YAML reader. No network.
# Promise: a stock Mac python3 without PyYAML would turn the macOS cadence suites red again.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HELPER="$ROOT/scripts/lib/testlib-yaml-to-json.sh"
WF="$ROOT/.github/workflows/proofs-nightly.yml"
fails=0
ran=0
ok()   { echo "ok - $1"; }
bad()  { echo "FAIL - $1" >&2; fails=$((fails + 1)); }
skip() { echo "skip - $1"; }

tmpd="$(mktemp -d -t yaml-to-json.XXXXXX)" || exit 1
trap 'rm -rf "$tmpd"' EXIT

fix="$tmpd/fixture.yml"
cat > "$fix" <<'YML'
on:
  workflow_dispatch:
    inputs:
      suites: {type: string, default: ''}
defaults: &d
  shell: bash
  retries: 3
job:
  <<: *d
  name: "example / suite"
  run: |
    echo one
    echo "two"
  flags: [true, false, null, 1.5, -2]
  label: café ✓
YML
want='{"true":{"workflow_dispatch":{"inputs":{"suites":{"type":"string","default":""}}}},"defaults":{"shell":"bash","retries":3},"job":{"shell":"bash","retries":3,"name":"example / suite","run":"echo one\necho \"two\"\n","flags":[true,false,null,1.5,-2],"label":"café ✓"}}'

shim() {
  printf '#!/bin/sh\n: > "%s.ran"\nexec "%s" "$@"\n' "$1" "$2" > "$1"
  chmod +x "$1"
}

hide_pyyaml_shim() {
  cat > "$1" <<SH
#!/bin/sh
if [ "\$1" = -I ] && [ "\$2" = -c ]; then
  prog=\$3; shift 3
  exec "$2" -I -c "import sys; sys.modules['yaml'] = None
\$prog" "\$@"
fi
exec "$2" "\$@"
SH
  chmod +x "$1"
}

run_helper() {
  PATH="$1" "$BASH" "$HELPER" "$2" > "$tmpd/out" 2> "$tmpd/err"
}

real_py="$(command -v python3 || true)"
real_rb="$(command -v ruby || true)"
py_has_yaml=0
[ -n "$real_py" ] && "$real_py" -I -c 'import yaml' >/dev/null 2>&1 && py_has_yaml=1
rb_has_yaml=0
[ -n "$real_rb" ] && RUBYOPT='' RUBYLIB='' "$real_rb" --disable-gems -ryaml -rjson -e '' >/dev/null 2>&1 && rb_has_yaml=1

mkdir -p "$tmpd/py" "$tmpd/rb" "$tmpd/none" "$tmpd/empty"
if [ "$py_has_yaml" = 1 ]; then
  ran=$((ran + 1))
  shim "$tmpd/py/python3" "$real_py"
  if run_helper "$tmpd/py" "$fix" && [ "$(cat "$tmpd/out")" = "$want" ]; then
    ok "PyYAML path prints the fixture as the expected compact JSON"
  else bad "PyYAML path: rc/out/err: $(cat "$tmpd/out" "$tmpd/err")"; fi
  if run_helper "$tmpd/py" "$WF" && cp "$tmpd/out" "$tmpd/wf-py.json" \
     && "$real_py" -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if "guard-corpus-full" in d["jobs"] else 1)' "$tmpd/wf-py.json"; then
    ok "PyYAML path reads proofs-nightly.yml"
  else bad "PyYAML path cannot read proofs-nightly.yml: $(cat "$tmpd/err")"; fi
else
  skip "PyYAML path: no python3 on PATH imports yaml"
fi

if [ "$rb_has_yaml" = 1 ]; then
  ran=$((ran + 1))
  shim "$tmpd/rb/ruby" "$real_rb"
  [ -n "$real_py" ] && hide_pyyaml_shim "$tmpd/rb/python3" "$real_py"
  if run_helper "$tmpd/rb" "$fix" && [ "$(cat "$tmpd/out")" = "$want" ] && [ -f "$tmpd/rb/ruby.ran" ]; then
    ok "Ruby path (PyYAML hidden) prints the same compact JSON for the fixture"
  else bad "Ruby path: out/err: $(cat "$tmpd/out" "$tmpd/err")"; fi
  if run_helper "$tmpd/rb" "$WF"; then
    cp "$tmpd/out" "$tmpd/wf-rb.json"
    if [ -f "$tmpd/wf-py.json" ]; then
      if cmp -s "$tmpd/wf-py.json" "$tmpd/wf-rb.json"; then ok "PyYAML and Ruby paths print identical JSON for proofs-nightly.yml"
      else bad "PyYAML and Ruby JSON differ for proofs-nightly.yml"; fi
    else ok "Ruby path reads proofs-nightly.yml"; fi
  else bad "Ruby path cannot read proofs-nightly.yml: $(cat "$tmpd/err")"; fi
  printf 'a: [\n' > "$tmpd/broken.yml"
  run_helper "$tmpd/rb" "$tmpd/broken.yml"; rc=$?
  if [ "$rc" = 1 ] && [ ! -s "$tmpd/out" ]; then ok "unparseable YAML exits 1 with no JSON"
  else bad "unparseable YAML exited $rc (want 1) with stdout: $(cat "$tmpd/out")"; fi
else
  skip "Ruby path: no ruby with its YAML library on PATH"
fi

[ "$ran" -gt 0 ] || bad "neither YAML reader exists here, so no reader path was exercised"

[ -n "$real_py" ] && hide_pyyaml_shim "$tmpd/none/python3" "$real_py"
for d in none empty; do
  run_helper "$tmpd/$d" "$fix"; rc=$?
  if [ "$rc" = 3 ] && [ ! -s "$tmpd/out" ] && grep -q 'no YAML reader' "$tmpd/err"; then
    ok "no YAML reader ($d PATH) refuses with exit 3, a message and no JSON"
  else bad "no YAML reader ($d PATH): exit $rc, stdout '$(cat "$tmpd/out")', stderr '$(cat "$tmpd/err")'"; fi
done

"$BASH" "$HELPER" > /dev/null 2>&1; rc=$?
if [ "$rc" = 2 ]; then ok "no FILE argument is a usage error (exit 2)"; else bad "no FILE argument exited $rc"; fi
"$BASH" "$HELPER" "$tmpd/missing.yml" > /dev/null 2>&1; rc=$?
if [ "$rc" = 2 ]; then ok "a missing file exits 2"; else bad "a missing file exited $rc"; fi

[ "$fails" -eq 0 ] || { echo "$fails failed" >&2; exit 1; }
echo "all passed"
