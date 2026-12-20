#!/usr/bin/env bash
# scripts/lib/testlib-yaml-to-json.sh FILE -- print the YAML document in FILE as one
# line of compact JSON: PyYAML when python3 imports it, else stock macOS Ruby.
# Exit 1 unparseable, 2 bad call, 3 no YAML reader on PATH.
set -u

if [ "$#" -ne 1 ]; then
  echo "usage: testlib-yaml-to-json.sh FILE" >&2
  exit 2
fi
file="$1"
if [ ! -f "$file" ] || [ ! -r "$file" ]; then
  echo "yaml-to-json: cannot read '$file'" >&2
  exit 2
fi

if command -v python3 >/dev/null 2>&1 && python3 -I -c 'import yaml' >/dev/null 2>&1; then
  python3 -I -c '
import json, sys, yaml
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        doc = yaml.safe_load(f)
    out = json.dumps(doc, ensure_ascii=False, separators=(",", ":"))
except Exception as e:
    sys.stderr.write("yaml-to-json: %s: %s\n" % (sys.argv[1], e))
    sys.exit(1)
sys.stdout.write(out + "\n")
' "$file"
  exit $?
fi

if command -v ruby >/dev/null 2>&1 && RUBYOPT='' RUBYLIB='' ruby --disable-gems -ryaml -rjson -e '' >/dev/null 2>&1; then
  RUBYOPT='' RUBYLIB='' ruby --disable-gems -ryaml -rjson -e '
begin
  doc = YAML.safe_load(File.read(ARGV[0], encoding: "UTF-8"), aliases: true, fallback: nil)
  out = JSON.generate(doc, quirks_mode: true)
rescue StandardError, Psych::Exception => e
  warn "yaml-to-json: #{ARGV[0]}: #{e.message}"
  exit 1
end
puts out
' "$file"
  exit $?
fi

echo "yaml-to-json: no YAML reader: python3 cannot import PyYAML (yaml) and no ruby with its YAML library is on PATH" >&2
exit 3
