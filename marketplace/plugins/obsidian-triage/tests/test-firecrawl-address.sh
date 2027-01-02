#!/usr/bin/env bash
# Promise: the health probe and both fetch tools send the Firecrawl key to the same server: the protected setting, else FIRECRAWL_BASE_URL, else the hosted one; with a setting that cannot be read, to none
# Tests: marketplace/plugins/obsidian-triage/tools/lib/himmel-config.mjs, marketplace/plugins/obsidian-triage/tools/lib/clip_settings.py, scripts/luna/fetch-health.py
set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../../../.." && pwd)"
TOOLS="$SCRIPT_DIR/../tools"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/firecrawl-address.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_FIRECRAWL_LEDGER="$tmp/ledger.jsonl" PYTHONDONTWRITEBYTECODE=1
unset HIMMEL_LUNA_CONFIG_PATH
mkdir -p "$HOME/.himmel"

cat > "$tmp/asked.py" <<'PY'
import importlib.util
import sys


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


tools, repo, ledger, base_url = sys.argv[1:]
sys.path[:0] = [tools, tools + "/lib"]
keys = {"FIRECRAWL_API_KEY": "k", "FIRECRAWL_BASE_URL": base_url, "HIMMEL_FIRECRAWL_LEDGER": ledger}
client = load("batch", tools + "/harvest-clip-body-batch.py").FirecrawlClient.from_env(keys, 5)
print("batch", client.base_url if client else "none")
probe, asked = load("fetch_health", repo + "/scripts/luna/fetch-health.py"), []


def http(url, **kwargs):
    asked.append(url.removesuffix("/v2/team/credit-usage"))
    return probe.HttpResult(200, b'{"success":true,"data":{"remainingCredits":1}}')


result = probe.probe_firecrawl(keys, http)
print("probe", asked[0] if asked else "none")
assert (result.status == "ok") == bool(asked), result
PY
cat > "$tmp/asked.mjs" <<'JS'
const [lib, baseUrl] = process.argv.slice(2);
const { makeWebFn } = await import(lib);
let asked = "none";
globalThis.fetch = async (url) => {
  asked = String(url).replace("/v2/search", "");
  return { ok: true, json: async () => ({ success: true, creditsUsed: 1, data: { web: [] } }) };
};
const web = makeWebFn({ FIRECRAWL_API_KEY: "k", FIRECRAWL_BASE_URL: baseUrl });
if (web) await web("q");
console.log(`search ${asked}`);
JS

pass=0; fail=0
all_ask() {
  local desc="$1" base_url="$2" want="$3" got
  got="$( { python3 "$tmp/asked.py" "$TOOLS" "$REPO" "$HIMMEL_FIRECRAWL_LEDGER" "$base_url"; node "$tmp/asked.mjs" "file://$TOOLS/lib/follow-web.mjs" "$base_url"; } 2>"$tmp/err")"
  if [ "$got" = "$(printf 'batch %s\nprobe %s\nsearch %s' "$want" "$want" "$want")" ]; then
    echo "  PASS  $desc"; pass=$((pass+1))
  else
    echo "  FAIL  $desc"; echo "         expected from all three: $want"; echo "         actual: $got"
    sed 's/^/         /' "$tmp/err"; fail=$((fail+1))
  fi
}
config() { printf '%s\n' "$1" > "$HOME/.himmel/config.json"; }

all_ask "nothing set: the hosted server" "" https://api.firecrawl.dev
config '{"version": 1}'
all_ask "only FIRECRAWL_BASE_URL set: that one" http://localhost:3002 http://localhost:3002
config '{"version": 1, "egress": {"firecrawl_base_url": "https://fc.example.invalid"}}'
all_ask "only the setting: that one" "" https://fc.example.invalid
all_ask "the setting goes before FIRECRAWL_BASE_URL" https://other.example.invalid https://fc.example.invalid
config '{"version": 1, "egress": {"firecrawl_base_url": "http://fc.example.invalid"}}'
all_ask "a setting without https: nobody is asked" https://other.example.invalid none
config '{"version": 1, "egress": '
all_ask "a broken settings file: nobody is asked" https://other.example.invalid none
rm "$HOME/.himmel/config.json"; ln -s config.json "$HOME/.himmel/config.json"
all_ask "a settings file that cannot be opened: nobody is asked" https://other.example.invalid none

mkdir -p "$tmp/copy/a/b/c/d/e"
cp "$TOOLS/lib/himmel-config.mjs" "$tmp/copy/a/b/c/d/e/"
want="$(python3 -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_dir)')/.himmel/config.json"
got="$(env -u HIMMEL_REPO node --input-type=module -e 'console.log((await import(process.argv[1])).configFile())' "file://$tmp/copy/a/b/c/d/e/himmel-config.mjs")"
if [ "$got" = "$want" ]; then
  echo "  PASS  an installed copy without Himmel's folder: a changed HOME does not move the settings file"; pass=$((pass+1))
else
  echo "  FAIL  an installed copy without Himmel's folder: expected $want, actual $got"; fail=$((fail+1))
fi

echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
