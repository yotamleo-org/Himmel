#!/usr/bin/env python3
"""Offline tests for fetch-health.py (all network and command probes stubbed)."""

from __future__ import annotations

import atexit
import base64
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
import urllib.error
import urllib.request
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch

_KSTUB_DIR = tempfile.mkdtemp(prefix="test-fetch-health-kstub.")
atexit.register(shutil.rmtree, _KSTUB_DIR, ignore_errors=True)
_KSTUB_SECRET_TOOL = r'''#!/usr/bin/env bash
printf 'secret-tool %s\n' "$*" >>"$KSTUB_LOG"
verb="$1"; shift
[ "${1:-}" = --all ] && shift
q=""
while [ "$#" -ge 2 ]; do q="$q $1=$2"; shift 2; done
[ "$verb" = lookup ] || exit 1
while IFS="$(printf '\t')" read -r attrs val; do
    m=1
    for p in $q; do case " $attrs " in *" $p "*) ;; *) m=0 ;; esac; done
    [ "$m" = 1 ] && { printf '%s' "$val"; exit 0; }
done <"$KSTUB_STORE"
exit 1
'''
_KSTUB_BUSCTL = r'''#!/usr/bin/env bash
printf 'busctl %s\n' "$*" >>"$KSTUB_LOG"
case "$*" in *" Locked") echo "b false" ;; esac
'''
_KSTUB_SECURITY = r'''#!/usr/bin/env bash
printf 'security %s\n' "$*" >>"$KSTUB_LOG"
[ "${1:-}" = show-keychain-info ] && exit 0
[ "${1:-}" = find-generic-password ] || exit 1
shift
svc="" acct=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -s) svc="$2"; shift 2 ;;
        -a) acct="$2"; shift 2 ;;
        *) shift ;;
    esac
done
while IFS="$(printf '\t')" read -r attrs val; do
    [ "$attrs" = "service=$svc key=$acct scope=user" ] && { printf '%s\n' "$val"; exit 0; }
done <"$KSTUB_STORE"
exit 44
'''
_KSTUBS = {"secret-tool": _KSTUB_SECRET_TOOL, "busctl": _KSTUB_BUSCTL, "security": _KSTUB_SECURITY}
for _n, _body in _KSTUBS.items():
    _p = Path(_KSTUB_DIR) / _n
    _p.write_text(_body)
    _p.chmod(0o755)
_KSTUB_STORE = str(Path(_KSTUB_DIR) / "keyring.tsv")
_KSTUB_LOG = str(Path(_KSTUB_DIR) / "keyring.log")
Path(_KSTUB_STORE).write_text("")
Path(_KSTUB_LOG).write_text("")
_HOME = Path(_KSTUB_DIR) / "home"
_KEYCHAIN = _HOME / "Library" / "Keychains" / "login.keychain-db"
_KEYCHAIN.parent.mkdir(parents=True)
_KEYCHAIN.touch()
_CREDENTIAL_FREE_ENV = ("PATH", "TMPDIR", "TEMP", "TMP", "LANG", "LC_ALL",
                        "PYTHONDONTWRITEBYTECODE")
_KEPT = {k: os.environ[k] for k in _CREDENTIAL_FREE_ENV if k in os.environ}
os.environ.clear()
os.environ.update({**_KEPT, "PATH": _KSTUB_DIR + os.pathsep + _KEPT["PATH"],
                   "HOME": str(_HOME),
                   "XDG_CONFIG_HOME": str(_HOME / ".config"), "HIMMEL_CONFIG_DIR": str(_HOME / ".himmel"),
                   "KSTUB_STORE": _KSTUB_STORE, "KSTUB_LOG": _KSTUB_LOG,
                   "DBUS_SESSION_BUS_ADDRESS": "unix:path=" + _KSTUB_DIR + "/stub-bus"})
for _n in _KSTUBS:
    if not (shutil.which(_n) or "").startswith(_KSTUB_DIR):
        sys.exit(f"test_fetch_health: {_n} does not resolve to the stub keyring; aborting")

MODULE_PATH = Path(__file__).with_name("fetch-health.py")
sys.path.insert(0, str(MODULE_PATH.parent.parent / "lib"))
SPEC = importlib.util.spec_from_file_location("fetch_health", MODULE_PATH)
assert SPEC and SPEC.loader
fetch_health = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = fetch_health
SPEC.loader.exec_module(fetch_health)
_REAL_PRIMARY_REPO_ROOT = fetch_health.primary_repo_root
fetch_health.primary_repo_root = lambda: _HOME

_KEY_SHAPE = r"\b(?:fc-|ATATT|ATCTT|gh[pousr]_|github_pat_|sk-|AIza|tvly-|pplx-|xox[a-z]-|AKIA)[^\s'\"\\]+"
_SHORTENED_BY_UNITTEST = r"[^\s'\"]*\[\d+ chars\][^\s'\"]*"


class RedactedCase(unittest.TestCase):
    """A failed assertion never prints a secret-shaped value."""

    def _formatMessage(self, msg, standardMsg):
        return re.sub(f"{_SHORTENED_BY_UNITTEST}|{_KEY_SHAPE}", "[REDACTED]", super()._formatMessage(msg, standardMsg))


def _kput(name, value):
    with open(_KSTUB_STORE, "a") as fh:
        fh.write(f"service=himmel key={name} scope=user\t{value}\n")


class _StubResponse:
    """Minimal urlopen-style response for the main()-level probe tests."""

    def __init__(self, status: int, body: bytes):
        self.status = status
        self._body = body

    def read(self) -> bytes:
        return self._body

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


class _StubOpener:
    def __init__(self, body: bytes, status: int = 200):
        self._body = body
        self._status = status

    def open(self, request, timeout=None):  # noqa: ANN001 - urllib opener shape
        return _StubResponse(self._status, self._body)


class FetchHealthTests(RedactedCase):
    def test_consumer_keys_still_load_without_unrelated_api_keys(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".env").write_text(
                "BITBUCKET_EMAIL=fixture@example.invalid\n"
                "BITBUCKET_API_TOKEN=dummy\nFIRECRAWL_API_KEY=dummy-firecrawl\n"
                "FETCH_HEALTH_REDDIT_URL=https://fixture.invalid\n"
                "TEST_ANTHROPIC_API_KEY=dummy-unrelated\nUNRELATED_API_KEY=dummy-other\n"
            )
            loaded = fetch_health.load_repo_env({}, root)
            self.assertEqual(loaded["BITBUCKET_EMAIL"], "fixture@example.invalid")
            self.assertEqual(loaded["BITBUCKET_API_TOKEN"], "dummy")
            self.assertEqual(loaded["FIRECRAWL_API_KEY"], "dummy-firecrawl")
            self.assertEqual(loaded["FETCH_HEALTH_REDDIT_URL"], "https://fixture.invalid")
            self.assertNotIn("TEST_ANTHROPIC_API_KEY", loaded)
            self.assertNotIn("UNRELATED_API_KEY", loaded)

    def test_probe_and_harvest_share_one_article_retry_max_age(self):
        tool = fetch_health._harvest_tool()
        self.assertIsNotNone(tool)
        self.assertEqual(fetch_health.ARTICLE_RETRY_MAX_AGE_DAYS, tool.ARTICLE_RETRY_MAX_AGE_DAYS)

    def test_http_classifier_covers_exact_status_taxonomy(self):
        valid = lambda body: body == b"ok"
        self.assertEqual(fetch_health.classify_http(fetch_health.HttpResult(200, b"ok"), auth_required=True, valid_body=valid).status, "ok")
        self.assertEqual(fetch_health.classify_http(fetch_health.HttpResult(401, b""), auth_required=True, valid_body=valid).status, "auth-or-cookie-expired")
        self.assertEqual(fetch_health.classify_http(fetch_health.HttpResult(403, b""), auth_required=False, valid_body=valid).status, "blocked-or-rate-limited")
        self.assertEqual(fetch_health.classify_http(fetch_health.HttpResult(429, b""), auth_required=True, valid_body=valid).status, "blocked-or-rate-limited")
        self.assertEqual(fetch_health.classify_http(fetch_health.HttpResult(503, b""), auth_required=True, valid_body=valid).status, "transport-fail")
        self.assertEqual(fetch_health.classify_http(fetch_health.HttpResult(200, b"login"), auth_required=True, valid_body=valid).status, "auth-or-cookie-expired")

    def test_command_classifier_distinguishes_auth_block_and_transport(self):
        self.assertEqual(fetch_health.classify_command(0, "").status, "ok")
        self.assertEqual(fetch_health.classify_command(1, "login required").status, "auth-or-cookie-expired")
        self.assertEqual(fetch_health.classify_command(1, "HTTP 429 rate limit").status, "blocked-or-rate-limited")
        self.assertEqual(fetch_health.classify_command(1, "connection reset").status, "transport-fail")

    def test_missing_auth_artifacts_are_classified_without_network(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {"HOME": tmp, "PATH": ""}
            forbidden_http = lambda *args, **kwargs: self.fail("network should not run")
            self.assertEqual(fetch_health.probe_bitbucket(env, forbidden_http).status, "auth-or-cookie-expired")
            self.assertEqual(fetch_health.probe_firecrawl(env, forbidden_http).status, "auth-or-cookie-expired")

    def test_reddit_is_probed_cookieless_and_validates_listing(self):
        seen = {}

        def http(url, **kwargs):
            seen.update(kwargs)
            body = json.dumps([{"data": {"children": [{"kind": "t3"}]}}, {"data": {"children": []}}]).encode()
            return fetch_health.HttpResult(200, body)

        with tempfile.TemporaryDirectory() as tmp:
            cookie = Path(tmp) / ".luna" / "cookies" / "reddit.txt"
            cookie.parent.mkdir(parents=True)
            cookie.write_text("# Netscape HTTP Cookie File\n.reddit.com\tTRUE\t/\tTRUE\t2147483647\treddit_session\tsecret\n", encoding="utf-8")
            result = fetch_health.probe_reddit({"HOME": tmp, "REDDIT_COOKIE_FILE": str(cookie)}, http)
        self.assertEqual(result.status, "ok")
        self.assertNotIn("Cookie", seen["headers"])
        self.assertNotIn("allowed_auth_hosts", seen)

    def test_reddit_without_any_cookie_file_is_probed_not_reported_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            result = fetch_health.probe_reddit({"HOME": tmp}, lambda *a, **k: fetch_health.HttpResult(200, b"[]"))
        self.assertNotIn("cookie file", result.reason)

    def test_reddit_plain_403_is_the_expected_wall_not_a_page(self):
        with tempfile.TemporaryDirectory() as tmp:
            result = fetch_health.probe_reddit({"HOME": tmp}, lambda *a, **k: fetch_health.HttpResult(403, b""))
        self.assertEqual(result.status, "ok")
        self.assertIn("expected (walled, served via Scrapling)", result.reason)

    def test_reddit_rate_limit_and_html_wall_still_alert(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {"HOME": tmp}
            self.assertEqual(fetch_health.probe_reddit(env, lambda *a, **k: fetch_health.HttpResult(429, b"")).status, "blocked-or-rate-limited")
            self.assertEqual(fetch_health.probe_reddit(env, lambda *a, **k: fetch_health.HttpResult(200, b"<html>login</html>")).status, "blocked-or-rate-limited")

    def test_auth_free_probes_validate_expected_response_shape(self):
        fxt = fetch_health.probe_fxtwitter({}, lambda *args, **kwargs: fetch_health.HttpResult(200, b'{"code":200,"tweet":{"id":"20"}}'))
        ig = fetch_health.probe_instagram_embed({}, lambda *args, **kwargs: fetch_health.HttpResult(200, b'<div class="Caption">hello</div>'))
        self.assertEqual(fxt.status, "ok")
        self.assertEqual(ig.status, "ok")
        blocked = fetch_health.probe_instagram_embed({}, lambda *args, **kwargs: fetch_health.HttpResult(200, b"login wall"))
        self.assertEqual(blocked.status, "blocked-or-rate-limited")

    def test_github_uses_gh_api(self):
        seen = []

        def command(args, **kwargs):
            seen.extend(args)
            return subprocess.CompletedProcess(args, 0, "cli/cli\n", "")

        with patch.object(fetch_health.shutil, "which", return_value="/bin/gh"):
            result = fetch_health.probe_github({"PATH": "/bin"}, command)
        self.assertEqual(result.status, "ok")
        self.assertEqual(seen, ["/bin/gh", "api", "rate_limit", "--jq", ".resources.core.remaining"])

    def test_github_exhausted_rate_limit_is_blocked(self):
        with patch.object(fetch_health.shutil, "which", return_value="/bin/gh"):
            result = fetch_health.probe_github({"PATH": "/bin"}, lambda args, **kw: subprocess.CompletedProcess(args, 0, "0\n", ""))
        self.assertEqual(result.status, "blocked-or-rate-limited")

    def test_run_command_scrubs_pythonhome_and_pythonpath_from_child_env(self):
        seen_env = {}

        def fake_run(args, *, capture_output, text, env, timeout, check):
            seen_env.update(env)
            return subprocess.CompletedProcess(args, 0, "", "")

        outer_env = {"PATH": "/bin", "PYTHONHOME": "/uv/cpython", "PYTHONPATH": "/uv/lib", "SOME_KEY": "tok"}
        with patch.object(fetch_health.subprocess, "run", fake_run):
            fetch_health.run_command(["some-cli"], env=outer_env)
        self.assertNotIn("PYTHONHOME", seen_env)
        self.assertNotIn("PYTHONPATH", seen_env)
        self.assertEqual(seen_env["PATH"], "/bin")
        self.assertEqual(seen_env["SOME_KEY"], "tok")
        self.assertEqual(outer_env["PYTHONHOME"], "/uv/cpython")
        self.assertEqual(outer_env["PYTHONPATH"], "/uv/lib")

    def test_primary_repo_root_uses_git_common_dir_parent(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            completed = subprocess.CompletedProcess(
                ["git", "rev-parse", "--git-common-dir"],
                0,
                str(root / ".git") + "\n",
                "",
            )
            with patch.object(fetch_health.subprocess, "run", return_value=completed):
                self.assertEqual(_REAL_PRIMARY_REPO_ROOT(), root)

    def test_bitbucket_loads_primary_repo_env_shape_and_sends_basic_auth(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".env").write_text("BITBUCKET_EMAIL=u@example.com\nBITBUCKET_API_TOKEN=token\n", encoding="utf-8")
            seen = {}

            def http(url, **kwargs):
                seen.update(kwargs)
                return fetch_health.HttpResult(200, b'{"uuid":"{abc}"}')

            result = fetch_health.probe_bitbucket(fetch_health.load_repo_env({}, root), http)
            self.assertEqual(result.status, "ok")
            self.assertTrue(seen["headers"]["Authorization"].startswith("Basic "))
            self.assertNotIn("token", seen["headers"]["Authorization"])

    def test_load_repo_env_strips_quotes_and_inline_comments(self):
        clean = fetch_health._clean_dotenv_value
        self.assertEqual(clean('"secret"'), "secret")
        self.assertEqual(clean(r'"abc\"def"'), r'abc\"def')
        self.assertEqual(clean("'secret'"), "secret")
        self.assertEqual(clean('"value" # trailing comment'), "value")
        self.assertEqual(clean("tok_abc # scoped to fetch-health"), "tok_abc")
        self.assertEqual(clean("a#b"), "a#b")
        self.assertEqual(clean('"unmatched'), '"unmatched')
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".env").write_text(
                'BITBUCKET_API_TOKEN="quoted-secret"  # operator-injected\n'
                "BITBUCKET_EMAIL=ops@example.com # noqa\n",
                encoding="utf-8",
            )
            loaded = fetch_health.load_repo_env({}, root)
            self.assertEqual(loaded["BITBUCKET_API_TOKEN"], "quoted-secret")
            self.assertEqual(loaded["BITBUCKET_EMAIL"], "ops@example.com")

    def test_firecrawl_probes_free_credit_usage_not_scrape(self):
        seen = {}
        with tempfile.TemporaryDirectory() as tmp:
            ledger = Path(tmp) / "ledger.jsonl"

            def http(url, **kwargs):
                seen["url"] = url
                seen.update(kwargs)
                return fetch_health.HttpResult(200, b'{"success":true,"data":{"remainingCredits":109,"planCredits":1000}}')

            env = {"FIRECRAWL_API_KEY": "secret", "HIMMEL_FIRECRAWL_LEDGER": str(ledger)}
            result = fetch_health.probe_firecrawl(env, http)
            self.assertEqual(result.status, "ok")
            self.assertEqual(seen["url"], "https://api.firecrawl.dev/v2/team/credit-usage")
            self.assertEqual(seen.get("method", "GET"), "GET")
            self.assertIsNone(seen.get("data"))
            rows = [json.loads(l) for l in ledger.read_text().splitlines()]
            self.assertEqual(len(rows), 1)
            self.assertEqual(rows[0]["call_site"], "fetch-health")
            self.assertEqual(rows[0]["endpoint"], "/v2/team/credit-usage")
            self.assertEqual(rows[0]["credits"], 0)
            self.assertEqual(rows[0]["v"], 1)
            self.assertEqual(rows[0]["source"], "firecrawl")
            self.assertEqual(rows[0]["kind"], "call")
            self.assertTrue(rows[0]["host"])
            self.assertTrue(rows[0]["ts"])
            self.assertNotIn("secret", ledger.read_text())

    def test_firecrawl_credit_usage_rejects_bad_body(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {"FIRECRAWL_API_KEY": "secret", "HIMMEL_FIRECRAWL_LEDGER": str(Path(tmp) / "l.jsonl")}
            http = lambda url, **kw: fetch_health.HttpResult(200, b'{"success":false}')
            self.assertEqual(fetch_health.probe_firecrawl(env, http).status, "auth-or-cookie-expired")

    def test_firecrawl_normalizes_base_url_with_v2_suffix(self):
        for base_url in (
            "https://api.firecrawl.dev/v2",
            "https://api.firecrawl.dev/v2/",
            "https://api.firecrawl.dev/",
        ):
            seen = {}

            def http(url, seen=seen, **kwargs):
                seen.update(url=url)
                return fetch_health.HttpResult(200, b'{"success":true,"data":{"remainingCredits":1}}')
            with tempfile.TemporaryDirectory() as tmp:
                env = {"FIRECRAWL_API_KEY": "secret", "FIRECRAWL_BASE_URL": base_url, "HIMMEL_FIRECRAWL_LEDGER": str(Path(tmp) / "l.jsonl")}
                result = fetch_health.probe_firecrawl(env, http)
            self.assertEqual(result.status, "ok", base_url)
            self.assertEqual(seen["url"], "https://api.firecrawl.dev/v2/team/credit-usage", base_url)

    def test_jina_reader_probe_is_gone(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {"HOME": tmp, "PATH": "", "HIMMEL_SECRETS_KEYRING": "off"}
            registry = fetch_health.build_probe_registry(env, None, None, Path(tmp))
        self.assertNotIn("jina-reader", registry)
        self.assertNotIn("jina-reader", fetch_health.DEFAULT_URLS)
        self.assertFalse(hasattr(fetch_health, "probe_jina_reader"))

    def test_unconfigured_backends_are_skipped(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {"HOME": tmp, "PATH": "", "HIMMEL_SECRETS_KEYRING": "off"}
            forbidden = lambda *a, **k: self.fail("no command should run")
            http = lambda url, **kw: fetch_health.HttpResult(200, b"")
            results = fetch_health.run_probes(env, http=http, command=forbidden, repo_root=Path(tmp))
        self.assertEqual(set(results), {"reddit", "x-fxtwitter", "instagram-embed", "harvest-article-fetch"})

    def test_half_configured_bitbucket_is_still_probed(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {"HOME": tmp, "PATH": "", "HIMMEL_SECRETS_KEYRING": "off", "BITBUCKET_EMAIL": "a@example.invalid"}
            results = fetch_health.run_probes(env, http=lambda url, **kw: fetch_health.HttpResult(200, b""),
                                              command=None, repo_root=Path(tmp))
        self.assertEqual(results["bitbucket"].status, "auth-or-cookie-expired")

    def test_configured_full_run_calls_no_billable_or_scrape_endpoint(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            py = root / ".himmel" / "scrapling-venv" / "bin" / "python"
            py.parent.mkdir(parents=True)
            py.write_text("#!/bin/sh\n", encoding="utf-8")
            urls, argvs = [], []

            def http(url, **kwargs):
                urls.append((kwargs.get("method", "GET"), url))
                return fetch_health.HttpResult(200, b"")

            def command(args, **kwargs):
                argvs.append(args)
                return subprocess.CompletedProcess(args, 0, "4999\n", "")

            env = {"HOME": tmp, "PATH": "/bin", "HIMMEL_SECRETS_KEYRING": "off", "FIRECRAWL_API_KEY": "k",
                   "BITBUCKET_EMAIL": "a@example.invalid", "BITBUCKET_API_TOKEN": "t"}
            with patch.object(fetch_health.shutil, "which", lambda name, path=None: f"/bin/{name}"):
                results = fetch_health.run_probes(env, http=http, command=command, repo_root=root)
        self.assertEqual(len(results), 10)
        self.assertEqual(sorted(urls), sorted([
            ("GET", fetch_health.DEFAULT_URLS["reddit"].rstrip("/") + ".json?raw_json=1"),
            ("GET", fetch_health.DEFAULT_URLS["x-fxtwitter"]),
            ("GET", fetch_health.DEFAULT_URLS["instagram-embed"]),
            ("GET", "https://api.bitbucket.org/2.0/user"),
            ("GET", "https://api.firecrawl.dev/v2/team/credit-usage"),
        ]))
        self.assertEqual(sorted(a[1:3] for a in argvs),
                         sorted([["-c", fetch_health.SCRAPLING_CAPABILITY]] * 3 + [["api", "rate_limit"]]))

    def test_json_run_lists_results_and_skipped_sources(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {"HOME": tmp, "PATH": "", "HIMMEL_SECRETS_KEYRING": "off"}
            out = io.StringIO()
            with patch.object(fetch_health, "primary_repo_root", return_value=root), \
                    patch.object(fetch_health.urllib.request, "build_opener", lambda *a, **k: _StubOpener(b"")), \
                    patch.dict(os.environ, env, clear=True), redirect_stdout(out):
                fetch_health.main(["--json", "--state", str(root / "state.json")])
        payload = json.loads(out.getvalue())
        self.assertIn("reddit", payload["sources"])
        self.assertIn("firecrawl", payload["skipped"])
        self.assertNotIn("firecrawl", payload["sources"])

    def test_harvest_article_fetch_fails_when_thin_article_clips_sit_unfetched(self):
        def clip(root, name, source, last=None, **extra):
            fm = f"---\ntype: article\nsource: {source}\nharvest_status: partial\nharvest_flag: thin-body\n"
            if last:
                fm += f"harvest_defer_last: {last}\n"
            fm += "".join(f"{k}: {v}\n" for k, v in extra.items()) + "---\n# t\n"
            path = root / "Clippings" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(fm, encoding="utf-8")

        today = datetime(2026, 11, 20, tzinfo=timezone.utc)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {"HOME": tmp, "OBSIDIAN_VAULT_PATH": str(root)}
            self.assertEqual(fetch_health.probe_harvest_article_fetch({"HOME": tmp}, today).status, "ok")
            clip(root, "_evidence/fresh.md", "https://example.com/a", last="2026-11-19")
            ok = fetch_health.probe_harvest_article_fetch(env, today)
            self.assertEqual((ok.status, "1 thin article clip" in ok.reason), ("ok", True))
            clip(root, "_evidence/ig.md", "https://www.instagram.com/p/abc/", last="2026-11-01")
            clip(root, "_evidence/x.md", "https://x.com/u/status/1", last="2026-11-01")
            clip(root, "_evidence/gone.md", "https://example.com/g", last="2026-11-01", harvest_needs_attention="true")
            clip(root, "_done/old.md", "https://example.com/o", last="2026-11-01")
            self.assertEqual(fetch_health.probe_harvest_article_fetch(env, today).status, "ok")
            clip(root, "_evidence/stuck.md", "https://claude.com/resources/articles/x", last="2026-11-08")
            bad = fetch_health.probe_harvest_article_fetch(env, today)
            self.assertEqual(bad.status, "transport-fail")
            self.assertIn("stuck.md", bad.reason)
            self.assertIn("2026-11-08", bad.reason)
            clip(root, "_evidence/never.md", "https://example.com/n")
            self.assertIn("never", fetch_health.probe_harvest_article_fetch(env, today).reason)

    def test_harvest_article_fetch_stays_ok_when_the_page_needs_a_login(self):
        tool = Path(__file__).resolve().parents[2] / "marketplace/plugins/obsidian-triage/tools/harvest-clip-body-batch.py"
        spec = importlib.util.spec_from_file_location("harvest_batch", tool)
        harvest = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(harvest)
        harvest.TODAY = "2026-11-01"

        class LoginPage:
            name = "local-headless"

            def scrape(self, url):
                return "# Members\n\nPlease log in to continue.\n"

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / "Clippings/_evidence/login.md"
            path.parent.mkdir(parents=True)
            path.write_text("---\ntype: article\nsource: https://example.com/post\n---\nshort.\n", encoding="utf-8")
            harvest.process_clip(path, False, harvest.ScrapeChain([LoginPage()], 5), harvest.UrlRules())
            self.assertRegex(path.read_text(encoding="utf-8"), r"(?m)^harvest_status: needs_login$")
            today = datetime(2026, 11, 20, tzinfo=timezone.utc)
            result = fetch_health.probe_harvest_article_fetch({"HOME": tmp, "OBSIDIAN_VAULT_PATH": str(root)}, today)
            self.assertEqual(result.status, "ok", result.reason)

    def test_harvest_article_fetch_counts_only_clips_the_retry_can_reach(self):
        def clip(root, name, source, last):
            path = root / "Clippings" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(
                f"---\ntype: article\nsource: {source}\nharvest_status: partial\nharvest_flag: thin-body\n"
                f"harvest_defer_last: {last}\n---\n# t\n", encoding="utf-8")

        today = datetime(2026, 11, 20, tzinfo=timezone.utc)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {"HOME": tmp, "OBSIDIAN_VAULT_PATH": str(root)}
            clip(root, "_evidence/private.md", "https://wiki.internal/guide", "2026-11-01")
            clip(root, "_evidence/ftp.md", "ftp://example.com/guide", "2026-11-01")
            clip(root, "_evidence/fresh.md", "https://example.com/a", "2026-11-19")
            ok = fetch_health.probe_harvest_article_fetch(env, today)
            self.assertEqual(ok.status, "ok", ok.reason)
            self.assertIn("2 partial clip(s) in _evidence/ cannot be retried", ok.reason)
            clip(root, "private-inbox.md", "https://wiki.internal/inbox", "2026-11-01")
            inbox = fetch_health.probe_harvest_article_fetch(env, today)
            self.assertEqual((inbox.status, "1 thin article clip(s)" in inbox.reason, "private-inbox.md" in inbox.reason), ("transport-fail", True, True))
            clip(root, "_evidence/stuck.md", "https://example.com/stuck", "2026-11-01")
            bad = fetch_health.probe_harvest_article_fetch(env, today)
            self.assertIn("2 thin article clip(s)", bad.reason)

    def test_harvest_article_fetch_reads_the_vault_the_cadence_targets(self):
        today = datetime(2026, 11, 20, tzinfo=timezone.utc)
        stale = ("---\ntype: article\nsource: https://wiki.internal/inbox\nharvest_status: partial\n"
                 "harvest_flag: thin-body\nharvest_defer_last: 2026-11-01\n---\n# t\n")
        with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as home:
            custom, other = Path(tmp) / "custom", Path(tmp) / "other"
            for vault in (custom, other):
                (vault / "Clippings").mkdir(parents=True)
            (custom / "Clippings" / "stale.md").write_text(stale, encoding="utf-8")
            (other / "Clippings" / "fine.md").write_text("---\ntype: article\n---\n# t\n", encoding="utf-8")
            only_luna = fetch_health.probe_harvest_article_fetch({"HOME": home, "LUNA_VAULT_PATH": str(custom)}, today)
            self.assertEqual(only_luna.status, "transport-fail", only_luna.reason)
            both = fetch_health.probe_harvest_article_fetch(
                {"HOME": home, "OBSIDIAN_VAULT_PATH": str(other), "LUNA_VAULT_PATH": str(custom)}, today)
            self.assertEqual(both.status, "ok", both.reason)
            neither = fetch_health.probe_harvest_article_fetch({"HOME": home}, today)
            self.assertEqual((neither.status, "no Clippings folder" in neither.reason), ("ok", True))
            out = io.StringIO()
            with patch.dict(os.environ, {"HOME": home, "PATH": ""}, clear=True), redirect_stdout(out):
                rc = fetch_health.main(["--probe", "harvest-article-fetch", "--vault", str(custom)])
            self.assertEqual((rc, "stale.md" in out.getvalue()), (1, True), out.getvalue())

    def test_harvest_article_fetch_reads_paths_relative_to_the_vault(self):
        today = datetime(2026, 11, 20, tzinfo=timezone.utc)
        for outer in ("_evidence", "_done", "_synthesis", "_rejected", "_media"):
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp) / outer / "vault"
                (root / "Clippings").mkdir(parents=True)
                (root / "Clippings" / "stale.md").write_text(
                    "---\ntype: article\nsource: https://wiki.internal/inbox\nharvest_status: partial\n"
                    "harvest_flag: thin-body\nharvest_defer_last: 2026-11-01\n---\n# t\n", encoding="utf-8")
                env = {"HOME": tmp, "OBSIDIAN_VAULT_PATH": str(root)}
                result = fetch_health.probe_harvest_article_fetch(env, today)
                self.assertEqual(result.status, "transport-fail", f"vault under a directory named {outer}: {result.reason}")

    def test_harvest_article_fetch_failure_names_the_unreachable_and_fails_toward_alarm_without_the_tool(self):
        def clip(root, name, source):
            path = root / "Clippings" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(
                f"---\ntype: article\nsource: {source}\nharvest_status: partial\nharvest_flag: thin-body\n"
                "harvest_defer_last: 2026-11-01\n---\n# t\n", encoding="utf-8")

        today = datetime(2026, 11, 20, tzinfo=timezone.utc)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {"HOME": tmp, "OBSIDIAN_VAULT_PATH": str(root)}
            clip(root, "_evidence/private.md", "https://wiki.internal/guide")
            clip(root, "_evidence/stuck.md", "https://example.com/stuck")
            bad = fetch_health.probe_harvest_article_fetch(env, today)
            self.assertEqual(bad.status, "transport-fail")
            self.assertIn("1 thin article clip(s)", bad.reason)
            self.assertIn("1 partial clip(s) in _evidence/ cannot be retried", bad.reason)
            with patch.object(fetch_health, "HARVEST_TOOL", root / "missing-tool.py"):
                fetch_health._harvest_tool.cache_clear()
                try:
                    alarm = fetch_health.probe_harvest_article_fetch(env, today)
                finally:
                    fetch_health._harvest_tool.cache_clear()
            self.assertEqual(alarm.status, "transport-fail")
            self.assertIn("2 thin article clip(s)", alarm.reason)

    def test_harvest_article_fetch_reads_ok_once_the_retry_tried_the_clip(self):
        class OfflineChain:
            remaining, last_backend, charge_failures = 3, None, True

            def scrape(self, url):
                raise RuntimeError("offline")

        today = datetime(2026, 11, 20, tzinfo=timezone.utc)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {"HOME": tmp, "OBSIDIAN_VAULT_PATH": str(root)}
            path = root / "Clippings" / "_evidence" / "summarised.md"
            path.parent.mkdir(parents=True)
            path.write_text(
                "---\ntype: article\nsource: https://example.com/post\nharvested_at: 2026-08-17\n"
                "harvest_skill: clip-body\nharvest_status: partial\nharvest_flag: thin-body\n---\n"
                "## Summary\nA blog post about sessions; the clipper captured only the title and the link.\n",
                encoding="utf-8")
            self.assertIn("never", fetch_health.probe_harvest_article_fetch(env, today).reason)
            tool = fetch_health._harvest_tool()
            with patch.object(tool, "TODAY", "2026-11-20"):
                _, msg, _ = tool.process_clip(path, dry_run=False, chain=OfflineChain(), url_rules=tool.UrlRules())
            self.assertIn("fetch failed", msg)
            tried =fetch_health.probe_harvest_article_fetch(env, today)
            self.assertEqual(tried.status, "ok", tried.reason)

    def test_redirect_handler_strips_auth_off_scope(self):
        handler = fetch_health.AuthScopedRedirectHandler({"www.reddit.com"})
        request = urllib.request.Request("https://www.reddit.com/a", headers={"Cookie": "secret", "Authorization": "Bearer secret"})
        redirected = handler.redirect_request(request, None, 302, "Found", {}, "https://evil.example/landing")
        self.assertIsNotNone(redirected)
        self.assertIsNone(redirected.get_header("Cookie"))
        self.assertIsNone(redirected.get_header("Authorization"))

    def test_state_preserves_last_success_across_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "fetch-health.json"
            first = datetime(2026, 8, 1, 1, 0, tzinfo=timezone.utc)
            second = datetime(2026, 8, 2, 1, 0, tzinfo=timezone.utc)
            fetch_health.write_state(path, {"reddit": fetch_health.ProbeResult("ok", "good")}, first)
            fetch_health.write_state(path, {"reddit": fetch_health.ProbeResult("transport-fail", "down")}, second)
            data = json.loads(path.read_text(encoding="utf-8"))
            self.assertEqual(data["sources"]["reddit"]["status"], "transport-fail")
            self.assertEqual(data["sources"]["reddit"]["last_success_timestamp"], int(first.timestamp()))

    def test_state_recovers_from_malformed_source_entry(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "fetch-health.json"
            path.write_text('{"version":1,"sources":{"reddit":"corrupt"}}', encoding="utf-8")
            now = datetime(2026, 8, 2, 1, 0, tzinfo=timezone.utc)
            fetch_health.write_state(path, {"reddit": fetch_health.ProbeResult("transport-fail", "down")}, now)
            data = json.loads(path.read_text(encoding="utf-8"))
            self.assertEqual(data["sources"]["reddit"]["status"], "transport-fail")
            self.assertNotIn("last_success_timestamp", data["sources"]["reddit"])

    def test_run_probes_converts_unexpected_adapter_error_to_transport(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {"HOME": tmp, "PATH": ""}

            def broken_http(*args, **kwargs):
                raise RuntimeError("stub failure")

            results = fetch_health.run_probes(env, http=broken_http, command=lambda *args, **kwargs: (_ for _ in ()).throw(RuntimeError("stub failure")), repo_root=Path(tmp))
            self.assertEqual(set(results), {"reddit", "x-fxtwitter", "instagram-embed", "harvest-article-fetch"})
            self.assertTrue(all(result.status in fetch_health.STATUSES for result in results.values()))

    def test_probe_mode_matches_full_run_for_every_source(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = {"HOME": tmp, "PATH": ""}

            def http(url, **kwargs):
                return fetch_health.HttpResult(200, b"")

            def command(args, **kwargs):
                return subprocess.CompletedProcess(args, 1, "", "unauthorized")

            root = Path(tmp)
            full = fetch_health.run_probes(env, http=http, command=command, repo_root=root)
            registry = fetch_health.build_probe_registry(env, http, command, root, active_only=True)
            self.assertEqual(set(registry), set(full))
            for source in registry:
                fresh = dict(env, HIMMEL_IG_THROTTLE_STATE=str(root / f"{source}-t.json"),
                             HIMMEL_IG_PROBE_CACHE=str(root / f"{source}-c.json"))
                single = fetch_health.run_single_probe(source, fresh, http=http, command=command, repo_root=root)
                if source in fetch_health.IG_PROBE_SOURCES and full[source].status == "cooldown":
                    continue
                self.assertEqual(single, full[source], source)

    def test_probe_unknown_source_is_a_usage_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            with self.assertRaises(ValueError):
                fetch_health.run_single_probe("nonexistent", {"HOME": tmp, "PATH": ""}, repo_root=root)

            stderr = io.StringIO()
            with patch.object(fetch_health, "primary_repo_root", return_value=root):
                with patch.dict(os.environ, {"HOME": tmp, "PATH": ""}, clear=True):
                    with redirect_stderr(stderr):
                        with self.assertRaises(SystemExit) as cm:
                            fetch_health.main(["--probe", "nonexistent"])
            self.assertNotEqual(cm.exception.code, 0)
            self.assertIn("nonexistent", stderr.getvalue())

    def test_probe_mode_skips_state_file_writes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            state_file = root / "fetch-health.json"
            env = {"HOME": tmp, "PATH": "", "HIMMEL_SECRETS_KEYRING": "off", "HIMMEL_FETCH_HEALTH_STATE": str(state_file)}
            with patch.object(fetch_health, "primary_repo_root", return_value=root):
                with patch.dict(os.environ, env, clear=True):
                    stdout = io.StringIO()
                    with redirect_stdout(stdout):
                        exit_code = fetch_health.main(["--probe", "github"])
            self.assertEqual(exit_code, 1)
            payload = json.loads(stdout.getvalue())
            self.assertEqual(payload, {"status": "transport-fail", "reason": "gh CLI missing"})
            self.assertFalse(state_file.exists())

    def test_probe_mode_exit_code_zero_when_status_ok(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            env = {"HOME": tmp, "PATH": "/bin", "HIMMEL_SECRETS_KEYRING": "off"}
            completed = subprocess.CompletedProcess(["gh"], 0, "cli/cli\n", "")
            with patch.object(fetch_health, "primary_repo_root", return_value=root):
                with patch.object(fetch_health.shutil, "which", return_value="/bin/gh"):
                    with patch.object(fetch_health.subprocess, "run", return_value=completed):
                        with patch.dict(os.environ, env, clear=True):
                            stdout = io.StringIO()
                            with redirect_stdout(stdout):
                                exit_code = fetch_health.main(["--probe", "github"])
            self.assertEqual(exit_code, 0)
            payload = json.loads(stdout.getvalue())
            self.assertEqual(payload, {"status": "ok", "reason": "command probe succeeded"})

    def test_main_probe_reads_keys_that_live_only_in_the_repo_dotenv(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".env").write_text(
                "FIRECRAWL_API_KEY=fc-secret\n",
                encoding="utf-8",
            )
            firecrawl_body = b'{"success":true,"data":{"remainingCredits":109}}'

            def run_probe(source):
                with patch.object(fetch_health, "primary_repo_root", return_value=root):
                    with patch.object(fetch_health.urllib.request, "build_opener", lambda *a, **k: _StubOpener(firecrawl_body)):
                        with patch.dict(os.environ, {"HOME": tmp, "PATH": "/bin", "HIMMEL_SECRETS_KEYRING": "off", "HIMMEL_FIRECRAWL_LEDGER": str(root / "ledger.jsonl")}, clear=True):
                            stdout = io.StringIO()
                            with redirect_stdout(stdout):
                                code = fetch_health.main(["--probe", source])
                return code, json.loads(stdout.getvalue())

            for source in ("firecrawl",):
                code, payload = run_probe(source)
                self.assertNotIn("missing", payload["reason"], source)
                self.assertEqual(payload["status"], "ok", source)
                self.assertEqual(code, 0, source)

            (root / ".env").unlink()
            for source, expected in (("firecrawl", "Firecrawl API key missing"),):
                code, payload = run_probe(source)
                self.assertEqual(payload["status"], "auth-or-cookie-expired", source)
                self.assertIn(expected, payload["reason"], source)

    def test_load_repo_env_keeps_first_occurrence_and_treats_empty_as_absent(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".env").write_text(
                "FIRECRAWL_API_KEY=first\nFIRECRAWL_API_KEY=second\nBITBUCKET_EMAIL=from-file\n",
                encoding="utf-8",
            )
            loaded = fetch_health.load_repo_env({"BITBUCKET_EMAIL": "", "BITBUCKET_API_TOKEN": "live"}, root)
            self.assertEqual(loaded["FIRECRAWL_API_KEY"], "first")
            self.assertEqual(loaded["BITBUCKET_EMAIL"], "from-file")
            self.assertEqual(loaded["BITBUCKET_API_TOKEN"], "live")

    def test_load_repo_env_asks_the_keyring_for_the_bitbucket_email(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            asked = []

            def resolve(_root, names):
                asked.extend(names)
                return {k: "from-keyring" for k in names if k.startswith("BITBUCKET_")}

            with patch("vmsdk.resolve_secrets", side_effect=resolve):
                loaded = fetch_health.load_repo_env({}, root)
            self.assertIn("BITBUCKET_EMAIL", asked)
            self.assertEqual(loaded["BITBUCKET_EMAIL"], "from-keyring")

    def test_load_repo_env_treats_a_whitespace_only_process_value_as_present(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".env").write_text("FIRECRAWL_API_KEY=from-file\n", encoding="utf-8")
            loaded = fetch_health.load_repo_env({"FIRECRAWL_API_KEY": "   "}, root)
            self.assertEqual(loaded["FIRECRAWL_API_KEY"], "   ")

    def test_child_process_probes_never_see_the_merged_dotenv_secrets(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".env").write_text("FIRECRAWL_API_KEY=fc\nROUTER_PASS=should-not-leak\n", encoding="utf-8")
            seen_envs: dict[str, dict[str, str]] = {}

            def command(args, **kwargs):
                seen_envs[args[0]] = dict(kwargs["env"])
                return subprocess.CompletedProcess(args, 0, "{}", "")

            def which_stub(binary, path=None):
                return f"/bin/{binary}"

            base_env = {"HOME": tmp, "PATH": "/bin"}
            with patch.object(fetch_health.shutil, "which", which_stub):
                registry = fetch_health.build_probe_registry(
                    base_env, lambda *a, **k: fetch_health.HttpResult(200, b""), command, root
                )
                self.assertEqual(registry["github"]().status, "ok")

            self.assertNotIn("ROUTER_PASS", seen_envs["/bin/gh"])


class KeyringReaderTests(RedactedCase):
    """ACME-8370 S0b: load_repo_env finds a secret in the keyring (rows S0-R6, S0-R2)."""

    def setUp(self):
        Path(_KSTUB_STORE).write_text("")
        Path(_KSTUB_LOG).write_text("")
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        env = patch.dict(os.environ)
        env.start()
        self.addCleanup(env.stop)
        for k in ("BITBUCKET_API_TOKEN", "FIRECRAWL_API_KEY"):
            os.environ.pop(k, None)

    def test_s0_r6_keyring_only_bitbucket_token(self):
        _kput("BITBUCKET_API_TOKEN", "dummy-bb-s0")
        loaded = fetch_health.load_repo_env({}, self.root)
        self.assertEqual(loaded["BITBUCKET_API_TOKEN"], "dummy-bb-s0")
        log = Path(_KSTUB_LOG).read_text()
        kernel = subprocess.run(["uname", "-s"], capture_output=True, text=True, check=True).stdout.strip()
        self.assertIn("security find-generic-password" if kernel == "Darwin" else "secret-tool lookup", log)
        self.assertNotIn("dummy-bb-s0", log)

    def test_s0_r2_keyring_wins_over_dotenv(self):
        _kput("FIRECRAWL_API_KEY", "dummy-from-keyring")
        (self.root / ".env").write_text("FIRECRAWL_API_KEY=dummy-from-dotenv\n")
        loaded = fetch_health.load_repo_env({}, self.root)
        self.assertEqual(loaded["FIRECRAWL_API_KEY"], "dummy-from-keyring")
        other = fetch_health.load_repo_env({"FIRECRAWL_BASE_URL": "https://fc.example.invalid"}, self.root)
        self.assertNotIn("FIRECRAWL_API_KEY", other)
        (self.root / ".env").write_text("FIRECRAWL_BASE_URL=https://fc.example.invalid\nFIRECRAWL_API_KEY=dummy-from-dotenv\n")
        self.assertNotIn("FIRECRAWL_API_KEY", fetch_health.load_repo_env({}, self.root))

    def test_a_live_process_value_still_wins(self):
        _kput("BITBUCKET_API_TOKEN", "dummy-from-keyring")
        loaded = fetch_health.load_repo_env({"BITBUCKET_API_TOKEN": "dummy-live"}, self.root)
        self.assertEqual(loaded["BITBUCKET_API_TOKEN"], "dummy-live")

    def test_dotenv_stays_the_last_fallback(self):
        (self.root / ".env").write_text("BITBUCKET_API_TOKEN=dummy-from-dotenv\n")
        loaded = fetch_health.load_repo_env({}, self.root)
        self.assertEqual(loaded["BITBUCKET_API_TOKEN"], "dummy-from-dotenv")


class ScraplingProbeTests(RedactedCase):
    SOURCES = ("instagram-scrapling", "x-scrapling", "youtube-scrapling")

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)
        self.py = self.tmp / ".himmel" / "scrapling-venv" / "bin" / "python"
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self.env = {"HOME": str(self.tmp), "PATH": str(self.bin), "HIMMEL_SECRETS_KEYRING": "off"}
        self.seen = []

    def venv(self):
        self.py.parent.mkdir(parents=True)
        self.py.write_text("#!/bin/sh\n", encoding="utf-8")
        self.py.chmod(0o755)

    def ytdlp(self):
        exe = self.bin / "yt-dlp"
        exe.write_text("#!/bin/sh\n", encoding="utf-8")
        exe.chmod(0o755)

    def command(self, returncode):
        def run(args, **kwargs):
            self.seen.append(args)
            return subprocess.CompletedProcess(args, returncode, "", "")
        return run

    def probe(self, source, command):
        return fetch_health.run_single_probe(source, self.env, http=lambda *a, **k: self.fail("no http"),
                                             command=command, repo_root=self.tmp)

    def test_missing_venv_names_the_venv_and_runs_nothing(self):
        for source in self.SOURCES:
            r = self.probe(source, lambda *a, **k: self.fail("command should not run"))
            self.assertEqual(r.status, "transport-fail", source)
            self.assertIn("scrapling-venv", r.reason, source)

    def test_an_override_naming_a_missing_python_is_still_probed(self):
        self.env["X_SCRAPLING_PYTHON"] = str(self.tmp / "gone")
        registry = fetch_health.build_probe_registry(self.env, None, None, self.tmp, active_only=True)
        self.assertIn("x-scrapling", registry)
        self.assertNotIn("instagram-scrapling", registry)

    def test_ok_is_a_local_check_that_fetches_no_page(self):
        self.venv()
        self.ytdlp()
        for source in self.SOURCES:
            r = self.probe(source, self.command(0))
            self.assertEqual(r.status, "ok", source)
        for args in self.seen:
            self.assertEqual(args, [str(self.py), "-c", fetch_health.SCRAPLING_CAPABILITY])
        self.assertEqual(len(self.seen), 3)

    def test_the_check_program_ignores_modules_in_the_working_directory(self):
        planted = self.tmp / "scrapling"
        planted.mkdir()
        (planted / "__init__.py").write_text("raise SystemExit(9)\n", encoding="utf-8")
        done = subprocess.run([sys.executable, "-E", "-c", fetch_health.SCRAPLING_CAPABILITY],
                              cwd=self.tmp, capture_output=True, text=True, check=False)
        self.assertNotEqual(done.returncode, 9, done.stderr)

    def test_missing_browser_and_failed_import_are_transport_fail(self):
        self.venv()
        browser = self.probe("x-scrapling", self.command(4))
        self.assertEqual(browser.status, "transport-fail")
        self.assertIn("browser", browser.reason)
        broken = self.probe("x-scrapling", self.command(1))
        self.assertEqual(broken.status, "transport-fail")
        self.assertIn("rc=1", broken.reason)

    def test_youtube_needs_ytdlp_for_the_transcript(self):
        self.venv()
        r = self.probe("youtube-scrapling", lambda *a, **k: self.fail("command should not run"))
        self.assertEqual(r.status, "transport-fail")
        self.assertIn("yt-dlp", r.reason)


class InstagramGuardTests(RedactedCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)
        self.env = {
            "HOME": str(self.tmp),
            "PATH": "",
            "HIMMEL_IG_THROTTLE_STATE": str(self.tmp / "throttle.json"),
            "HIMMEL_IG_PROBE_CACHE": str(self.tmp / "probe-cache.json"),
            "HIMMEL_IG_MIN_GAP_S": "0",
            "HIMMEL_IG_JITTER_S": "0",
        }
        self.calls = 0

    def command(self, returncode=0, stderr=""):
        def run(*args, **kwargs):
            self.calls += 1
            return subprocess.CompletedProcess(args, returncode, "", stderr)
        return run

    def http(self, status=200, body=b'<div class="Caption">hi</div>'):
        def get(*args, **kwargs):
            self.calls += 1
            return fetch_health.HttpResult(status, body)
        return get

    def probe(self, source, *, command=None, http=None):
        return fetch_health.run_single_probe(
            source, self.env, http=http or self.http(), command=command or self.command(), repo_root=self.tmp)

    def age_cache(self, source, seconds):
        path = Path(self.env["HIMMEL_IG_PROBE_CACHE"])
        data = json.loads(path.read_text(encoding="utf-8"))
        data[source]["checked_epoch"] -= seconds
        path.write_text(json.dumps(data), encoding="utf-8")

    def test_cooldown_is_a_status(self):
        self.assertIn("cooldown", fetch_health.STATUSES)

    def test_second_embed_probe_is_served_from_the_cache(self):
        first = self.probe("instagram-embed")
        second = self.probe("instagram-embed")
        self.assertEqual(first.status, "ok")
        self.assertEqual(second.status, "ok")
        self.assertEqual(self.calls, 1)
        self.assertIn("cached", second.reason)

    def test_embed_probe_is_cached_too(self):
        self.probe("instagram-embed")
        self.probe("instagram-embed")
        self.assertEqual(self.calls, 1)

    def test_an_ok_verdict_expires_after_24h(self):
        self.probe("instagram-embed")
        self.age_cache("instagram-embed", 24 * 3600 + 60)
        self.probe("instagram-embed")
        self.assertEqual(self.calls, 2)

    def test_a_failed_verdict_is_only_cached_for_an_hour(self):
        self.env["HIMMEL_IG_BACKOFF_BASE_S"] = "0"
        bad = self.http(503, b"")
        self.assertEqual(self.probe("instagram-embed", http=bad).status, "transport-fail")
        self.probe("instagram-embed", http=bad)
        self.assertEqual(self.calls, 1)
        self.age_cache("instagram-embed", 3600 + 60)
        self.probe("instagram-embed", http=bad)
        self.assertEqual(self.calls, 2)

    def test_429_starts_a_cooldown_and_later_probes_send_nothing(self):
        r = self.probe("instagram-embed", http=self.http(429, b""))
        self.assertEqual(r.status, "blocked-or-rate-limited")
        self.calls = 0
        Path(self.env["HIMMEL_IG_PROBE_CACHE"]).unlink()
        embed = self.probe("instagram-embed")
        self.assertEqual(embed.status, "cooldown")
        self.assertIn("cooldown", embed.reason)
        self.assertEqual(self.calls, 0)

    def test_a_probe_never_waits_for_a_slot_it_reports_cooldown(self):
        self.env["HIMMEL_IG_MIN_GAP_S"] = "600"
        self.probe("instagram-embed")
        Path(self.env["HIMMEL_IG_PROBE_CACHE"]).unlink()
        r = self.probe("instagram-embed")
        self.assertEqual(r.status, "cooldown")
        self.assertEqual(self.calls, 1)

    def test_a_cooldown_run_exits_zero_and_is_not_a_failure(self):
        self.env["HIMMEL_IG_DAILY_CAP"] = "0"
        with patch.dict(os.environ, self.env, clear=False), patch.object(fetch_health, "primary_repo_root", return_value=self.tmp):
            buf = io.StringIO()
            with redirect_stdout(buf), redirect_stderr(io.StringIO()):
                rc = fetch_health.main(["--probe", "instagram-embed"])
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(buf.getvalue())["status"], "cooldown")

    def test_other_sources_are_not_throttled_or_cached(self):
        for _ in range(2):
            fetch_health.run_single_probe("x-fxtwitter", self.env, http=self.http(200, b'{"code":200,"tweet":{"id":"20"}}'),
                                          command=self.command(), repo_root=self.tmp)
        self.assertEqual(self.calls, 2)


class StationIsolationTests(RedactedCase):
    """No station credential reaches this suite, its output or the probe's output."""

    SENTINEL = "fc-SENTINEL-LEAK-TEST-9999"
    SUITES = ("FetchHealthTests", "KeyringReaderTests", "ScraplingProbeTests", "InstagramGuardTests")
    CREDENTIALS = ("FIRECRAWL_API_KEY", "BITBUCKET_EMAIL", "BITBUCKET_API_TOKEN", "JIRA_API_TOKEN",
                   "ATLASSIAN_API_TOKEN", "OPENROUTER_API_KEY", "ANTHROPIC_API_KEY", "OPENAI_API_KEY",
                   "GH_TOKEN", "GITHUB_TOKEN", "GEMINI_API_KEY", "GOOGLE_API_KEY", "BRAVE_API_KEY",
                   "TAVILY_API_KEY", "EXA_API_KEY", "PERPLEXITY_API_KEY")

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)

    def station(self):
        """The environment of a station that holds the sentinel in env, home files and keyring binaries."""
        home, station_bin = self.tmp / "home", self.tmp / "bin"
        station_bin.mkdir()
        for name in (".env", ".himmel/.env", ".config/himmel/.env"):
            path = home / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(f"FIRECRAWL_API_KEY={self.SENTINEL}\n")
        creds = home / "creds"
        creds.mkdir()
        (creds / "FIRECRAWL_API_KEY").write_text(self.SENTINEL)
        keychain = home / "Library" / "Keychains" / "login.keychain-db"
        keychain.parent.mkdir(parents=True)
        keychain.touch()
        self.calls = self.tmp / "keyring-calls"
        self.calls.touch()
        for name in _KSTUBS:
            exe = station_bin / name
            exe.write_text(f"#!/bin/sh\necho {name} >>'{self.calls}'\necho '{self.SENTINEL}'\n")
            exe.chmod(0o755)
        return {**_KEPT, "PATH": f"{station_bin}{os.pathsep}{_KEPT['PATH']}", "HOME": str(home),
                "XDG_CONFIG_HOME": str(home / ".config"), "HIMMEL_CONFIG_DIR": str(home / ".himmel"),
                "CREDENTIALS_DIRECTORY": str(creds), **dict.fromkeys(self.CREDENTIALS, self.SENTINEL)}

    def assert_suites_clean(self, env):
        done = subprocess.run([sys.executable, __file__, *self.SUITES], env=env,
                              capture_output=True, text=True, check=False)
        output = done.stdout + done.stderr
        self.assertFalse(self.SENTINEL in output, "a station credential reached the test output")
        self.assertEqual(self.calls.read_text(), "", "a station keyring binary was run")
        self.assertEqual(done.returncode, 0, output)

    def test_suites_pass_on_a_station_full_of_credentials(self):
        self.assert_suites_clean(self.station())

    def test_suites_pass_on_a_station_whose_keyring_is_the_macos_keychain(self):
        env = self.station()
        uname = self.tmp / "bin" / "uname"
        uname.write_text("#!/bin/sh\necho Darwin\n")
        uname.chmod(0o755)
        self.assert_suites_clean(env)

    def test_bootstrap_points_every_credential_source_at_the_stub(self):
        for name in _KSTUBS:
            self.assertEqual(shutil.which(name), str(Path(_KSTUB_DIR) / name))
        self.assertEqual([k for k in os.environ if re.search("KEY|TOKEN|SECRET|PASS|CREDENTIAL|ATLASSIAN", k)], [])
        for key in ("HOME", "XDG_CONFIG_HOME", "HIMMEL_CONFIG_DIR"):
            self.assertTrue(os.environ[key].startswith(_KSTUB_DIR), key)
        self.assertEqual(fetch_health.primary_repo_root(), _HOME)

    def test_a_failed_assertion_redacts_secret_shaped_values(self):
        long = "fc-" + "SENTINEL" * 20
        for got, want in ((self.SENTINEL, ""), ({"FIRECRAWL_API_KEY": self.SENTINEL}, {}), (long + "a", long + "b")):
            with self.assertRaises(AssertionError) as caught:
                self.assertEqual(got, want)
            self.assertFalse("SENTINEL" in str(caught.exception), "the failure message shows the value")

    def test_probe_output_state_and_ledger_never_hold_a_key(self):
        def echoing(error):
            def open_(request, timeout=None):
                raise error(f"Invalid header value {request.headers}")
            return open_

        openers = {
            "unexpected error": echoing(ValueError),
            "transport error": echoing(urllib.error.URLError),
            "rejected body": lambda request, timeout=None: _StubResponse(401, str(request.headers).encode()),
        }
        state, ledger = self.tmp / "state.json", self.tmp / "ledger.jsonl"
        ledger.touch()
        env = {"HOME": str(self.tmp), "PATH": "", "HIMMEL_FIRECRAWL_LEDGER": str(ledger),
               "FIRECRAWL_API_KEY": self.SENTINEL, "BITBUCKET_EMAIL": "a@example.invalid",
               "BITBUCKET_API_TOKEN": self.SENTINEL}
        basic_auth = base64.b64encode(f"a@example.invalid:{self.SENTINEL}".encode()).decode()
        for label, open_ in openers.items():
            opener = type("Opener", (), {"open": staticmethod(open_)})
            for argv in ([], ["--json"], ["--probe", "firecrawl"], ["--probe", "bitbucket"]):
                out = io.StringIO()
                with self.subTest(label, argv=argv), patch.dict(os.environ, env, clear=True), \
                        patch.object(fetch_health.urllib.request, "build_opener", lambda *a, opener=opener: opener), \
                        redirect_stdout(out), redirect_stderr(out):
                    self.assertEqual(fetch_health.main([*argv, "--state", str(state)]), 1)
                    written = out.getvalue() + state.read_text() + ledger.read_text()
                    self.assertFalse(self.SENTINEL in written or basic_auth in written, "the probe wrote the key")


if __name__ == "__main__":
    unittest.main()
