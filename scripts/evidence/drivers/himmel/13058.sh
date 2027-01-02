#!/usr/bin/env bash
# evidence: An X media page fetch no longer waits for network idle (x.com never reaches it): it waits for the tweet's article and a bounded settle. A nightly run does not start a second clip it has no time to fetch, and a clip the run budget cuts off records no download failure.
# verify: fix
# mutate: marketplace/plugins/obsidian-triage/tools/x-scrapling-media.py::url, headless=True, network_idle=False, timeout=TIMEOUT_MS,
set -u
# not-shown: a live https://x.com fetch and the real Scrapling browser; the fetcher here is a stub.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
tools="$PWD/marketplace/plugins/obsidian-triage/tools"
[ -f "$tools/x-media-fetch.py" ] || fail "no x-media-fetch at this ref"

. scripts/lib/prim.sh || fail "no prim.sh"
tmp="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/stub/scrapling" "$tmp/bin" "$tmp/home"
export HOME="$tmp/home"
unset HARVEST_SCRAPE_DENY

: >"$tmp/stub/scrapling/__init__.py"
cat >"$tmp/stub/scrapling/fetchers.py" <<'PY'
import os


class _Page:
    def __init__(self):
        self.context = self

    def route(self, *a, **k):
        pass

    route_web_socket = on = send = wait_for_selector = wait_for_load_state = route

    def new_cdp_session(self, page):
        return self


class _Result:
    url = "https://x.com/u/status/42"
    status = 200
    html_content = '<article><a href="/u/status/42">t</a><img src="https://pbs.twimg.com/media/Stub1.jpg"></article>'


class StealthyFetcher:
    @staticmethod
    def fetch(url, **kw):
        page = _Page()
        kw["page_setup"](page)
        if kw.get("page_action"):
            kw["page_action"](page)
        with open(os.environ["STUB_SEEN"], "w") as f:
            f.write("waits for network idle: %s; has a page action: %s" % (kw["network_idle"], bool(kw.get("page_action"))))
        return _Result()
PY

echo "1. one page fetch through x-scrapling-media.py (stub fetcher)"
PYTHONPATH="$tmp/stub" STUB_SEEN="$tmp/seen" python3 "$tools/x-scrapling-media.py" \
  --url https://x.com/u/status/42 --status-id 42 >/dev/null || fail "the stubbed fetch failed"
cat "$tmp/seen"; echo
[ "$(cat "$tmp/seen")" = "waits for network idle: False; has a page action: True" ] || fail "the fetch still waits for network idle"

cat >"$tmp/helper" <<'STUB'
#!/usr/bin/env bash
sid=""
while [ $# -gt 0 ]; do [ "$1" = "--status-id" ] && sid="$2"; shift; done
case "$sid" in *1) ;; *) sleep "${STUB_SLEEP:-0}" ;; esac
echo '{"status": "removed"}'; exit 5
STUB
printf '#!/usr/bin/env bash\nexit 0\n' >"$tmp/bin/ffmpeg"
chmod +x "$tmp/helper" "$tmp/bin/ffmpeg"

make_vault() {
  mkdir -p "$1/Clippings"
  for n in 1 2; do
    printf -- '---\ntitle: "c%s"\nsource: "https://x.com/u/status/90%s"\ntype: tweet\n---\n# c%s\n![Image](https://pbs.twimg.com/media/A%s?format=jpg)\n' \
      "$n" "$n" "$n" "$n" >"$1/Clippings/c$n.md"
  done
}
run() {
  PATH="$tmp/bin:$PATH" X_SCRAPLING_PYTHON="$tmp/helper" X_MEDIA_NO_SLEEP=1 \
    X_MEDIA_ARTICLE_WAIT_MS=1 X_MEDIA_SETTLE_MS=1 python3 "$tools/x-media-fetch.py" "$1" 2>&1
}

echo "2. two clips, 5 s budget (too little for a second fetch)"
make_vault "$tmp/low"
X_MEDIA_BUDGET_S=5 run "$tmp/low"
grep -q '^media_' "$tmp/low/Clippings/c2.md" && fail "a clip was started without time to fetch it"

echo "3. two clips, 14 s budget, the second fetch outlives it"
make_vault "$tmp/cut"
STUB_SLEEP=30 X_MEDIA_BUDGET_S=14 run "$tmp/cut"
grep -q 'download_timeout' "$tmp/cut/Clippings/c2.md" && fail "the budget cut was recorded as a download failure"
grep '^media_' "$tmp/cut/Clippings/c2.md" | grep -qv '^media_attempted_at:' && fail "the cut clip was written"

echo "EVIDENCE-CLAIM holds"
