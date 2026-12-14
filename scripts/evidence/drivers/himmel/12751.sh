#!/usr/bin/env bash
# evidence: the daily fetch-health run sends no jina-reader request and skips backends with nothing configured, while a configured Firecrawl key is checked by its free credit-usage call only.
# not-shown: live endpoints, how stored keys are loaded, and the Scrapling venv check, which the unit tests cover with a stub python
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-12751.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

if python3 -B - "$w" <<'PY'
import importlib.util
import sys
from pathlib import Path
from urllib.parse import urlparse

work = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("fetch_health", Path("scripts/luna/fetch-health.py").resolve())
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
module.load_repo_env = lambda env, root: dict(env)


def run(extra):
    urls = []

    def http(url, **kwargs):
        urls.append(url)
        return module.HttpResult(200, b"")

    def command(args, **kwargs):
        raise OSError("no command in this driver")

    env = {"HOME": str(work), "PATH": "", "HIMMEL_FIRECRAWL_LEDGER": str(work / "ledger.jsonl"), **extra}
    results = module.run_probes(env, http=http, command=command, repo_root=work)
    print(f"  configured: {', '.join(sorted(extra)) or 'nothing'};")
    print(f"  probed: {', '.join(sorted(results))};")
    for url in urls:
        print(f"  request to: {urlparse(url).hostname};")
    return set(results), urls


keyless = {"reddit", "x-fxtwitter", "instagram-embed", "harvest-article-fetch"}
sources, urls = run({})
keyless_hosts = {urlparse(url).hostname for url in urls}
if any("r.jina.ai" in url for url in urls) or "jina-reader" in sources:
    sys.exit("jina-reader is still probed")
if sources != keyless:
    sys.exit("an unconfigured backend is still probed")

sources, urls = run({"FIRECRAWL_API_KEY": "x"})
added = [url for url in urls if urlparse(url).hostname not in keyless_hosts]
if sources != keyless | {"firecrawl"} or added != ["https://api.firecrawl.dev/v2/team/credit-usage"]:
    sys.exit("a configured Firecrawl key is not checked by credit-usage alone")
PY
then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: see the run above"
exit 1
