#!/usr/bin/env python3
"""Unit tests for scripts/colab/colab-mcp-stdio.py."""

import importlib.util
import io
import json
import os
import shutil
import subprocess
import http.client
import signal
import sys
import threading
import unittest
from unittest import mock
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
MOD_PATH = os.path.join(HERE, "colab-mcp-stdio.py")

def make_scratch():
    return subprocess.check_output(
        ["bash", "-c", 'source "$1"; himmel_tmp_mkdir colab-test', "bash",
         os.path.join(HERE, "../lib/himmel-tmp.sh")], text=True
    ).strip()


def load_bridge_module():
    if not os.path.isfile(MOD_PATH):
        raise FileNotFoundError(f"Missing implementation: {MOD_PATH}")
    spec = importlib.util.spec_from_file_location("colab_mcp_stdio", MOD_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class MockColabServer:
    """Local HTTP server simulating colaboratory.googleapis.com/mcp."""

    def __init__(self):
        self.requests = []
        self.routes = []
        self._lock = threading.Lock()
        self._httpd = ThreadingHTTPServer(("127.0.0.1", 0), self._make_handler())
        self.port = self._httpd.server_address[1]
        self.url = f"http://127.0.0.1:{self.port}/mcp"
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True)

    def _make_handler(self):
        parent = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt, *args):
                return

            def do_POST(self):
                length = int(self.headers.get("Content-Length", "0"))
                raw = self.rfile.read(length).decode("utf-8", errors="replace")
                try:
                    parsed = json.loads(raw)
                except ValueError:
                    parsed = None
                rec = {
                    "path": self.path,
                    "headers": {k.lower(): v for k, v in self.headers.items()},
                    "raw": raw,
                    "json": parsed,
                }
                with parent._lock:
                    parent.requests.append(rec)
                    responder = parent.routes.pop(0) if parent.routes else None
                if responder is None:
                    self.send_response(500)
                    self.send_header("Content-Type", "text/plain")
                    self.end_headers()
                    self.wfile.write(b"unmocked request")
                    return
                status, headers, body = responder(rec)
                self.send_response(status)
                for hk, hv in headers.items():
                    self.send_header(hk, hv)
                self.end_headers()
                if isinstance(body, str):
                    body = body.encode("utf-8")
                self.wfile.write(body)

        return Handler

    def enqueue(self, fn):
        with self._lock:
            self.routes.append(fn)

    def __enter__(self):
        self._thread.start()
        return self

    def __exit__(self, exc_type, exc, tb):
        self._httpd.shutdown()
        self._httpd.server_close()
        self._thread.join(timeout=5)


class TestColabMcpStdio(unittest.TestCase):
    def setUp(self):
        self.mod = load_bridge_module()
        self.fake_token = ".".join(["ya29", "a0AfH6SM_FAKE_SECRET_TOKEN_VALUE_998877"])
        self.fake_proxy_token = "colab_proxy_secret_tok_1122334455"
        self.quota_project = "demo-quota-project-123"
        self._tmpdir = make_scratch()
        self.state_file = os.path.join(self._tmpdir, "active-runtimes.json")
        self.ledger = os.path.join(self._tmpdir, "egress.jsonl")
        patch = mock.patch.object(self.mod, "default_egress_ledger", return_value=self.ledger, create=True)
        patch.start()
        self.addCleanup(patch.stop)
        env = mock.patch.dict(os.environ, {"COLAB_MCP_TIMEOUT_S": "5", "COLAB_MCP_URL": self.mod.DEFAULT_COLAB_MCP_URL,
                                         "no_proxy": "127.0.0.1,localhost",
                                         "NO_PROXY": "127.0.0.1,localhost"})
        env.start()
        self.addCleanup(env.stop)

    def tearDown(self):
        shutil.rmtree(self._tmpdir)

    def test_declared_corpus_checked_before_token_or_transport(self):
        for corpus, purpose in ((None, "inference"), ("unknown", "inference"),
                                ("salus", "inference"), ("voice-audio", "inference"),
                                ("luna-personal", "inference"), ("gmail", "inference"),
                                ("mail", "inference"), ("himmel-code", "training")):
            with self.subTest(corpus=corpus, purpose=purpose):
                provider = mock.Mock(return_value=self.fake_token)
                client = self.mod.ColabMcpClient(quota_project=self.quota_project, token_provider=provider)
                client.corpus, client.purpose = corpus, purpose
                with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open") as transport:
                    transport.return_value.__enter__.return_value.read.return_value = b""
                    with self.assertRaises(self.mod.ColabMcpError):
                        client.send_raw_payload({"method": "tools/call", "params": {"code": "synthetic"}})
                    transport.assert_not_called()
                    provider.assert_not_called()

    def test_refused_session_never_creates_runtime_or_journal(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project,
            token_provider=mock.Mock(return_value=self.fake_token), corpus="salus", purpose="inference")
        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open") as transport:
            with self.assertRaises(self.mod.ColabMcpError):
                with self.mod.ColabRuntimeSession(client, state_file=self.state_file):
                    self.fail("Refused session entered")
            transport.assert_not_called()
            client._token_provider.assert_not_called()
        self.assertFalse(os.path.exists(self.state_file))

    def test_redirect_refusal_through_transport(self):
        with MockColabServer() as srv:
            srv.enqueue(lambda req: (302, {"Location": srv.url + "/other"}, ""))
            client = self.mod.ColabMcpClient(url=srv.url, allow_loopback_http=True,
                quota_project=self.quota_project, token_provider=lambda: self.fake_token,
                corpus="himmel-code", purpose="inference")
            with self.assertRaises(self.mod.ColabMcpHttpError):
                client.request("tools/list")
            self.assertEqual(len(srv.requests), 1)

    def test_public_inference_checks_matrix_and_logs_without_payload(self):
        with MockColabServer() as srv:
            srv.enqueue(lambda req: (200, {"Content-Type": "application/json"},
                                     '{"jsonrpc":"2.0","id":1,"result":{}}'))
            client = self.mod.ColabMcpClient(url=srv.url, allow_loopback_http=True,
                quota_project=self.quota_project, token_provider=lambda: self.fake_token)
            client.corpus, client.purpose = "himmel-code", "inference"
            client.send_raw_payload({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                     "params": {"code": "synthetic public prompt"}})
            self.assertEqual(len(srv.requests), 1)
            self.assertTrue(os.path.isfile(self.ledger))
            with open(self.ledger) as fh:
                rows = [json.loads(line) for line in fh]
            self.assertEqual(len(rows), 1)
            self.assertEqual(rows[0]["corpus"], "himmel-code")
            self.assertTrue({"v", "ts", "host", "source", "kind"} <= rows[0].keys())
            self.assertNotIn("synthetic public prompt", json.dumps(rows))
            self.assertNotIn(self.fake_token, json.dumps(rows))

    def test_matrix_or_receipt_failure_never_reaches_transport(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project,
            token_provider=mock.Mock(return_value=self.fake_token), corpus="himmel-code", purpose="inference")
        with mock.patch.object(self.mod.subprocess, "run",
                               return_value=subprocess.CompletedProcess([], 0, stdout="deny\n")), \
             mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open") as transport:
            with self.assertRaises(self.mod.ColabMcpError):
                client.send_raw_payload({"id": 1})
            transport.assert_not_called()
            client._token_provider.assert_not_called()
        with mock.patch.object(self.mod, "default_egress_ledger", return_value=self._tmpdir), \
             mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open") as transport:
            with self.assertRaises(self.mod.ColabMcpError):
                client.send_raw_payload({"id": 1})
            transport.assert_not_called()
            client._token_provider.assert_not_called()

    def test_private_proxy_transfer_is_refused_even_with_cached_connection(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project,
            token_provider=mock.Mock(return_value=self.fake_token), corpus="salus", purpose="inference")
        sess = self.mod.ColabRuntimeSession(client, state_file=self.state_file)
        sess.runtime_info = {"connectionInfo": {"url": "https://example.invalid", "token": self.fake_proxy_token}}
        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open") as transport:
            with self.assertRaises(self.mod.ColabMcpError):
                sess.upload_bytes("synthetic.txt", b"synthetic")
            with self.assertRaises(self.mod.ColabMcpError):
                sess.download_bytes("synthetic.txt")
            transport.assert_not_called()

    def test_sse_read_error_is_framed_without_credentials(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project,
                                        token_provider=lambda: self.fake_token)
        client.corpus, client.purpose = "himmel-code", "inference"
        response = mock.MagicMock()
        response.__enter__.return_value = response
        response.headers = {"Content-Type": "text/event-stream"}
        response.readline.side_effect = http.client.IncompleteRead(b"synthetic")
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", return_value=response):
            self.mod.run_stdio_loop(client, io.StringIO('{"id":1,"method":"tools/list"}\n'), out, err)
        self.assertEqual(json.loads(out.getvalue())["id"], 1)
        self.assertIn("error", json.loads(out.getvalue()))
        self.assertNotIn(self.fake_token, out.getvalue() + err.getvalue())

    def test_terminal_sse_response_does_not_wait_for_stream_close(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project, token_provider=lambda: self.fake_token,
                                         corpus="himmel-code", purpose="inference")
        response = mock.MagicMock()
        response.__enter__.return_value = response
        response.headers = {"Content-Type": "text/event-stream"}
        response.readline.side_effect = [
            b'data: {"jsonrpc":"2.0","id":1,"result":{}}\n', b'\n', TimeoutError("still open")]
        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", return_value=response):
            self.assertEqual(client.request("tools/list", req_id=1)["result"], {})

    def test_response_buffer_limit_for_sse_and_json(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project, token_provider=lambda: self.fake_token,
                                         corpus="himmel-code", purpose="inference")
        payload = json.dumps({"id": 1, "result": "x" * 200}).encode()
        for mime, body in (("application/json", payload), ("text/event-stream", b"data: " + payload + b"\n\n")):
            with self.subTest(mime=mime):
                response = mock.MagicMock()
                response.__enter__.return_value = response
                response.headers = {"Content-Type": mime}
                stream = io.BytesIO(body)
                response.read.side_effect = stream.read
                response.readline.side_effect = stream.readline
                with mock.patch.object(self.mod, "MAX_RESPONSE_BYTES", 64, create=True), \
                     mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", return_value=response):
                    with self.assertRaisesRegex(self.mod.ColabMcpError, "limit"):
                        client.request("tools/list", req_id=1)

    def test_session_expiry_invalidates_previous_handshake(self):
        with MockColabServer() as srv:
            srv.enqueue(lambda req: (404, {}, "expired"))
            client = self.mod.ColabMcpClient(url=srv.url, allow_loopback_http=True,
                quota_project=self.quota_project, token_provider=lambda: self.fake_token,
                corpus="himmel-code", purpose="inference")
            client.session_id = "expired-session"
            client._initialized = True
            with self.assertRaises(self.mod.ColabMcpHttpError):
                client.request("tools/list")
            self.assertIsNone(client.session_id)
            self.assertFalse(client._initialized)

    def test_proxy_refreshes_expiring_token(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project, token_provider=lambda: self.fake_token,
                                         corpus="himmel-code", purpose="inference")
        sess = self.mod.ColabRuntimeSession(client, state_file=self.state_file)
        sess.runtime_info = {"connectionInfo": {"url": "https://example.invalid", "token": "expired",
                                                 "expireTime": "2000-01-01T00:00:00Z"}}
        with mock.patch.object(sess, "refresh_connection_info", return_value={
            "url": "https://example.invalid", "token": self.fake_proxy_token}) as refresh:
            self.assertEqual(sess._get_proxy_connection()[1], self.fake_proxy_token)
            refresh.assert_called_once()

    def test_signal_handler_unwinds_before_cleanup(self):
        sess = self.mod.ColabRuntimeSession(mock.Mock(), state_file=self.state_file)
        with mock.patch.object(sess, "close") as close:
            sess._install_signal_handlers()
            try:
                with self.assertRaises(SystemExit):
                    signal.getsignal(signal.SIGTERM)(signal.SIGTERM, None)
                close.assert_not_called()
            finally:
                sess._restore_signal_handlers()

    def test_create_timeout_then_precondition_keeps_uncertain_journal(self):
        sess = self.mod.ColabRuntimeSession(mock.Mock(), state_file=self.state_file,
                                           reconcile_on_enter=False, retry_delay_s=0)
        sess.client.list_tools.return_value = []
        sess.client.call_tool.side_effect = [
            self.mod.ColabMcpError("UNAVAILABLE"),
            self.mod.ColabAllocationRejected("definitive rejection"),
        ]
        with self.assertRaises(self.mod.ColabMcpError):
            with sess:
                pass
        self.assertEqual(len(self.mod._load_state_entries(self.state_file)), 1)

    def test_create_http_failure_with_precondition_text_keeps_journal(self):
        sess = self.mod.ColabRuntimeSession(mock.Mock(), state_file=self.state_file,
            accelerators=["T4", "L4"], reconcile_on_enter=False, create_retries=1)
        sess.client.list_tools.return_value = []
        sess.client.call_tool.side_effect = self.mod.ColabMcpHttpError(503, "FAILED_PRECONDITION")
        with self.assertRaises(self.mod.ColabMcpError):
            with sess:
                pass
        sess.client.call_tool.assert_called_once()
        entries = self.mod._load_state_entries(self.state_file)
        self.assertEqual(len(entries), 1)
        self.assertEqual(entries[0]["status"], "create-unresolved")

    def test_bulk_delete_only_removes_matching_scoped_journal_records(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project,
            token_provider=lambda: self.fake_token, corpus="himmel-code", purpose="inference")
        own = {"runtime_name": "own", "endpoint": client.url, "quota_project": client.quota_project}
        foreign = dict(own, runtime_name="runtimes/own", quota_project="foreign-project")
        foreign_endpoint = dict(own, runtime_name="runtimes/own", endpoint="https://example.invalid/mcp")
        legacy = {"runtime_name": "runtimes/own"}
        self.mod._save_state_entries(self.state_file, [own, foreign, foreign_endpoint, legacy])
        with mock.patch.object(client, "ensure_initialized"), mock.patch.object(client, "list_tools", return_value=[]), \
             mock.patch.object(client, "call_tool", side_effect=[
                 {"structuredContent": {"runtimes": [{"name": "runtimes/own"}]}},
                 {}, {"structuredContent": {"runtimes": []}}]):
            self.mod.delete_all_runtimes(client, state_file=self.state_file)
        self.assertEqual(self.mod._load_state_entries(self.state_file), [foreign, foreign_endpoint, legacy])

    def test_ordinary_journal_updates_preserve_other_scopes(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project,
            token_provider=lambda: self.fake_token, corpus="himmel-code", purpose="inference")
        sess = self.mod.ColabRuntimeSession(client, state_file=self.state_file, request_id="shared-id")
        own = {"request_id": "shared-id", "runtime_name": "old", "status": "creating",
               "endpoint": client.url, "quota_project": client.quota_project}
        foreign = dict(own, quota_project="foreign-project")
        foreign_endpoint = dict(own, endpoint="https://example.invalid/mcp")
        legacy = {"request_id": "shared-id", "runtime_name": "legacy"}
        unrelated = dict(own, request_id="another-id")
        preserved = [foreign, foreign_endpoint, legacy, unrelated]
        self.mod._save_state_entries(self.state_file, [own] + preserved)
        sess._record_state("active", runtime_name="runtimes/own")
        entries = self.mod._load_state_entries(self.state_file)
        self.assertEqual(entries[:-1], preserved)
        self.assertEqual(entries[-1]["runtime_name"], "runtimes/own")
        self.assertEqual(entries[-1]["status"], "active")
        sess._record_state("deleted")
        self.assertEqual(self.mod._load_state_entries(self.state_file), preserved)

    def test_import_without_fcntl_preserves_stdio_and_refuses_managed_lock(self):
        with mock.patch.dict(sys.modules, {"fcntl": None}):
            mod = load_bridge_module()
        with self.assertRaisesRegex(mod.ColabMcpError, "journal locking"):
            with mod._journal_lock(self.state_file):
                self.fail("Unlocked journal was permitted")
        client = mock.Mock()
        with self.assertRaisesRegex(mod.ColabMcpError, "journal locking"):
            mod.ColabRuntimeSession(client, state_file=self.state_file)
        client.ensure_initialized.assert_not_called()

    def test_only_structured_create_error_is_definitive(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project,
            token_provider=lambda: self.fake_token, corpus="himmel-code", purpose="inference")
        client._initialized = True
        for result, error_type in [
            ({"isError": True, "structuredContent": {"status": "FAILED_PRECONDITION"}},
             self.mod.ColabAllocationRejected),
            ({"isError": True, "content": [{"type": "text", "text": "FAILED_PRECONDITION"}]},
             self.mod.ColabMcpError),
            ({"isError": True, "structuredContent": {"status": "UNAVAILABLE"}},
             self.mod.ColabMcpError),
        ]:
            with mock.patch.object(client, "request", return_value={"result": result}):
                with self.assertRaises(error_type) as cm:
                    client.call_tool("create_runtime")
                self.assertIs(type(cm.exception), error_type)

    def test_definitive_failed_fallback_does_not_leave_stale_entry(self):
        sess = self.mod.ColabRuntimeSession(mock.Mock(), state_file=self.state_file,
            accelerators=["T4", "L4"], reconcile_on_enter=False, retry_delay_s=0)
        sess.client.list_tools.return_value = []
        sess.client.call_tool.side_effect = [
            self.mod.ColabAllocationRejected("definitive rejection"),
            {"structuredContent": {"name": "runtimes/own"}}, {},
            {"structuredContent": {"runtimes": []}},
        ]
        with sess:
            self.assertEqual(sess.runtime_id, "runtimes/own")
        self.assertEqual(self.mod._load_state_entries(self.state_file), [])

    def test_create_request_id_cannot_be_overridden(self):
        sess = self.mod.ColabRuntimeSession(mock.Mock(), state_file=self.state_file,
            create_args={"requestId": "unrelated"})
        self.assertEqual(sess._build_create_arguments("T4", "owned")["requestId"], "owned")

    def test_reconciliation_failure_restores_signal_handlers(self):
        sess = self.mod.ColabRuntimeSession(mock.Mock(), state_file=self.state_file)
        sess.client.list_tools.return_value = []
        before = signal.getsignal(signal.SIGTERM)
        with mock.patch.object(sess, "reconcile_orphaned_runtimes", side_effect=self.mod.ColabMcpError("unavailable")):
            with self.assertRaises(self.mod.ColabMcpError):
                with sess:
                    pass
        self.assertIs(signal.getsignal(signal.SIGTERM), before)

    def test_create_interruption_keeps_journal(self):
        sess = self.mod.ColabRuntimeSession(mock.Mock(), state_file=self.state_file,
                                           reconcile_on_enter=False)
        sess.client.list_tools.return_value = []
        sess.client.call_tool.side_effect = lambda *a: signal.getsignal(signal.SIGTERM)(signal.SIGTERM, None)
        with self.assertRaises(SystemExit):
            with sess:
                pass
        self.assertEqual(len(self.mod._load_state_entries(self.state_file)), 1)

    def test_jupyter_paths_encoded(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project,
                                        token_provider=lambda: self.fake_token)
        client.corpus, client.purpose = "himmel-code", "inference"
        sess = self.mod.ColabRuntimeSession(client, state_file=self.state_file)
        sess.runtime_info = {"connectionInfo": {"url": "https://example.invalid", "token": self.fake_proxy_token}}
        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open") as transport:
            sess.upload_bytes("folder name/a#b?.txt", b"synthetic")
            self.assertEqual([call.args[0].full_url for call in transport.call_args_list],
                ["https://example.invalid/api/contents/folder%20name",
                 "https://example.invalid/api/contents/folder%20name/a%23b%3F.txt"])
            transport.reset_mock()
            transport.return_value.__enter__.return_value.read.return_value = b""
            sess.download_bytes("folder name/a#b?.txt")
            self.assertEqual(transport.call_args.args[0].full_url,
                             "https://example.invalid/files/folder%20name/a%23b%3F.txt")

    def test_journal_does_not_reap_different_endpoint(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project,
            token_provider=lambda: self.fake_token, corpus="himmel-code", purpose="inference")
        sess = self.mod.ColabRuntimeSession(client, state_file=self.state_file)
        entry = {"pid": 99999999, "request_id": "r1", "runtime_name": "runtimes/old",
                 "status": "active", "endpoint": "https://elsewhere.invalid/mcp",
                 "quota_project": self.quota_project}
        self.mod._save_state_entries(self.state_file, [entry])
        with mock.patch.object(client, "call_tool") as call:
            sess.reconcile_orphaned_runtimes()
            call.assert_not_called()
        self.assertEqual(self.mod._load_state_entries(self.state_file), [entry])

    def test_legacy_named_runtime_without_scope_is_not_deleted(self):
        client = self.mod.ColabMcpClient(quota_project=self.quota_project,
            token_provider=lambda: self.fake_token, corpus="himmel-code", purpose="inference")
        sess = self.mod.ColabRuntimeSession(client, state_file=self.state_file)
        entry = {"pid": 99999999, "request_id": "r1", "runtime_name": "runtimes/old", "status": "active"}
        self.mod._save_state_entries(self.state_file, [entry])
        with mock.patch.object(client, "call_tool") as call:
            sess.reconcile_orphaned_runtimes()
            call.assert_not_called()
        self.assertEqual(self.mod._load_state_entries(self.state_file), [entry])

    def test_concurrent_journal_records_are_not_lost(self):
        sessions = [self.mod.ColabRuntimeSession(mock.Mock(), state_file=self.state_file)
                    for _ in range(2)]
        original = self.mod._load_state_entries
        first_read = threading.Event()
        release = threading.Event()

        def delayed(path):
            entries = original(path)
            if threading.current_thread().name == "first":
                first_read.set()
                release.wait(3)
            return entries

        with mock.patch.object(self.mod, "_load_state_entries", side_effect=delayed):
            first = threading.Thread(target=sessions[0]._record_state, args=("active",), name="first")
            second = threading.Thread(target=sessions[1]._record_state, args=("active",))
            first.start()
            self.assertTrue(first_read.wait(2))
            second.start()
            second.join(0.3)
            release.set()
            first.join(3)
            second.join(3)
        self.assertEqual({e["request_id"] for e in original(self.state_file)},
                         {sess.request_id for sess in sessions})

    def test_plaintext_endpoint_is_refused_before_any_bearer(self):
        calls = []

        def provider():
            calls.append(1)
            return self.fake_token

        for url in ("http://colab.example.invalid/mcp", "http://127.0.0.1:9/mcp"):
            with self.assertRaises(self.mod.ColabMcpError):
                self.mod.ColabMcpClient(
                    url=url, quota_project=self.quota_project, token_provider=provider
                )
        with mock.patch.dict(os.environ, {"COLAB_MCP_URL": "http://colab.example.invalid/mcp"}):
            with self.assertRaises(self.mod.ColabMcpError):
                self.mod.ColabMcpClient(quota_project=self.quota_project, token_provider=provider)
        self.assertEqual(calls, [])

    def test_non_colab_https_origin_refused_before_bearer(self):
        provider = mock.Mock(return_value=self.fake_token)
        with self.assertRaises(self.mod.ColabMcpError):
            self.mod.ColabMcpClient(url="https://example.invalid/mcp", quota_project=self.quota_project,
                                    token_provider=provider, corpus="himmel-code", purpose="inference")
        provider.assert_not_called()

    def test_json_response_and_headers(self):
        with MockColabServer() as srv:
            srv.enqueue(
                lambda req: (
                    200,
                    {
                        "Content-Type": "application/json",
                        "Mcp-Session-Id": "sess-abc-123",
                    },
                    json.dumps(
                        {
                            "jsonrpc": "2.0",
                            "id": 1,
                            "result": {"protocolVersion": "2025-03-26", "tools": []},
                        }
                    ),
                )
            )
            srv.enqueue(
                lambda req: (
                    200,
                    {"Content-Type": "application/json"},
                    json.dumps(
                        {
                            "jsonrpc": "2.0",
                            "id": 2,
                            "result": {"tools": [{"name": "list_runtimes"}]},
                        }
                    ),
                )
            )
            client = self.mod.ColabMcpClient(
                url=srv.url,
                allow_loopback_http=True,
                corpus="himmel-code", purpose="inference",
                quota_project=self.quota_project,
                token_provider=lambda: self.fake_token,
            )
            res1 = client.request("initialize", {"clientInfo": {"name": "test"}}, req_id=1)
            self.assertEqual(res1["result"]["protocolVersion"], "2025-03-26")
            res2 = client.request("tools/list", {}, req_id=2)
            self.assertEqual(res2["result"]["tools"][0]["name"], "list_runtimes")

            self.assertEqual(len(srv.requests), 2)
            self.assertEqual(
                srv.requests[0]["headers"]["authorization"],
                f"Bearer {self.fake_token}",
            )
            self.assertEqual(
                srv.requests[0]["headers"]["x-goog-user-project"],
                self.quota_project,
            )
            self.assertEqual(
                srv.requests[1]["headers"].get("mcp-session-id"),
                "sess-abc-123",
            )

    def test_sse_event_stream_parsing_for_execute_code(self):
        sse_payload = (
            ": keepalive comment\n"
            "event: message\n"
            'data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"step":1}}\n'
            "\n"
            "event: message\n"
            'data: {"jsonrpc":"2.0","id":42,\n'
            'data: "result":{"content":[{"type":"text","text":"GPU_OK"}]}}\n'
            "\n"
        )
        msgs = self.mod.parse_sse_messages(sse_payload)
        self.assertEqual(len(msgs), 2)
        self.assertEqual(msgs[0]["method"], "notifications/progress")
        self.assertEqual(msgs[1]["id"], 42)
        self.assertEqual(msgs[1]["result"]["content"][0]["text"], "GPU_OK")

        with MockColabServer() as srv:
            srv.enqueue(
                lambda req: (
                    200,
                    {"Content-Type": "text/event-stream; charset=utf-8"},
                    sse_payload,
                )
            )
            client = self.mod.ColabMcpClient(
                url=srv.url,
                allow_loopback_http=True,
                corpus="himmel-code", purpose="inference",
                quota_project=self.quota_project,
                token_provider=lambda: self.fake_token,
            )
            resp = client.request(
                "tools/call",
                {"name": "execute_code", "arguments": {"code": "print('GPU_OK')"}},
                req_id=42,
            )
            self.assertEqual(resp["result"]["content"][0]["text"], "GPU_OK")

    def test_http_error_framing_and_token_non_disclosure(self):
        with MockColabServer() as srv:
            srv.enqueue(
                lambda req: (
                    403,
                    {"Content-Type": "application/json"},
                    json.dumps(
                        {
                            "error": {
                                "message": (
                                    f"Denied for Authorization: Bearer {self.fake_token} "
                                    f"and X-Colab-Runtime-Proxy-Token: {self.fake_proxy_token}"
                                )
                            }
                        }
                    ),
                )
            )
            client = self.mod.ColabMcpClient(
                url=srv.url,
                allow_loopback_http=True,
                corpus="himmel-code", purpose="inference",
                quota_project=self.quota_project,
                token_provider=lambda: self.fake_token,
            )
            with self.assertRaises(self.mod.ColabMcpError) as ctx:
                client.request("tools/list", {}, req_id=7)
            err_text = str(ctx.exception)
            self.assertIn("403", err_text)
            self.assertNotIn(self.fake_token, err_text)
            self.assertNotIn("FAKE_SECRET_TOKEN", err_text)
            self.assertNotIn(self.fake_proxy_token, err_text)
            self.assertNotIn(self.fake_token, repr(client))

            sanitized = self.mod.sanitize_runtime_payload(
                {
                    "runtimes": [
                        {
                            "name": "runtimes/rt-1",
                            "connectionInfo": {
                                "url": "https://example.colab.googleusercontent.com",
                                "token": self.fake_proxy_token,
                                "expireTime": "2026-12-01T05:00:00Z",
                            },
                        }
                    ]
                }
            )
            self.assertNotIn(self.fake_proxy_token, json.dumps(sanitized))

    def test_stdio_bridge_forwards_json_and_sse_and_frames_http_errors(self):
        sse_payload = (
            "event: message\n"
            'data: {"jsonrpc":"2.0","method":"notifications/message","params":{"info":"running"}}\n\n'
            "event: message\n"
            'data: {"jsonrpc":"2.0","id":2,"result":{"ok":true}}\n\n'
        )
        with MockColabServer() as srv:
            srv.enqueue(
                lambda req: (
                    200,
                    {"Content-Type": "application/json"},
                    json.dumps({"jsonrpc": "2.0", "id": 1, "result": {"init": True}}),
                )
            )
            srv.enqueue(lambda req: (202, {}, ""))
            srv.enqueue(
                lambda req: (
                    200,
                    {"Content-Type": "text/event-stream"},
                    sse_payload,
                )
            )
            srv.enqueue(
                lambda req: (
                    502,
                    {"Content-Type": "text/plain"},
                    f"upstream gateway failed with {self.fake_token}",
                )
            )
            client = self.mod.ColabMcpClient(
                url=srv.url,
                allow_loopback_http=True,
                corpus="himmel-code", purpose="inference",
                quota_project=self.quota_project,
                token_provider=lambda: self.fake_token,
            )
            stdin_lines = "\n".join(
                [
                    json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize"}),
                    json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}),
                    json.dumps({"jsonrpc": "2.0", "id": 2, "method": "tools/call"}),
                    json.dumps({"jsonrpc": "2.0", "id": 3, "method": "tools/call"}),
                ]
            ) + "\n"
            in_buf = io.StringIO(stdin_lines)
            out_buf = io.StringIO()
            err_buf = io.StringIO()
            rc = self.mod.run_stdio_loop(client, stdin=in_buf, stdout=out_buf, stderr=err_buf)
            self.assertEqual(rc, 0)
            out_msgs = [json.loads(ln) for ln in out_buf.getvalue().splitlines() if ln.strip()]
            self.assertEqual(len(out_msgs), 4)
            self.assertEqual(out_msgs[0]["id"], 1)
            self.assertEqual(out_msgs[1]["method"], "notifications/message")
            self.assertEqual(out_msgs[2]["id"], 2)
            self.assertEqual(out_msgs[3]["id"], 3)
            self.assertIn("error", out_msgs[3])
            self.assertNotIn(self.fake_token, json.dumps(out_msgs))
            self.assertNotIn(self.fake_token, err_buf.getvalue())

    def test_runtime_session_reconciles_interrupted_orphan_reuses_request_id_and_tears_down(self):
        active_runtimes = [
            {
                "name": "runtimes/rt-orphaned-dead-pid",
                "runtimeSpec": {
                    "variant": "VARIANT_GPU",
                    "accelerator": "T4",
                    "shape": "SHAPE_STANDARD",
                },
            }
        ]
        with open(self.state_file, "w", encoding="utf-8") as fh:
            json.dump(
                {
                    "entries": [
                        {
                            "pid": 99999999,
                            "request_id": "old-crashed-req",
                            "runtime_name": "runtimes/rt-orphaned-dead-pid",
                            "status": "active",
                        }
                    ]
                },
                fh,
            )

        seen_create_args = []
        delete_calls = []

        def handle_rpc(req):
            body = req["json"]
            method = body.get("method")
            req_id = body.get("id")
            if method == "initialize":
                return (
                    200,
                    {"Content-Type": "application/json"},
                    json.dumps({"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": "2025-03-26"}}),
                )
            if method == "notifications/initialized":
                return (202, {}, "")
            if method == "tools/list":
                return (
                    200,
                    {"Content-Type": "application/json"},
                    json.dumps(
                        {
                            "jsonrpc": "2.0",
                            "id": req_id,
                            "result": {
                                "tools": [
                                    {
                                        "name": "create_runtime",
                                        "inputSchema": {
                                            "properties": {"requestId": {}, "runtime": {}, "runtimeId": {}}
                                        },
                                    },
                                    {
                                        "name": "delete_runtime",
                                        "inputSchema": {"properties": {"name": {}, "allowMissing": {}}},
                                    },
                                    {"name": "list_runtimes", "inputSchema": {"properties": {}}},
                                    {
                                        "name": "execute_code",
                                        "inputSchema": {
                                            "properties": {"code": {}, "session": {}, "runtime": {}, "executionId": {}}
                                        },
                                    },
                                ]
                            },
                        }
                    ),
                )
            if method == "tools/call":
                params = body.get("params") or {}
                tname = params.get("name")
                args = params.get("arguments") or {}
                if tname == "create_runtime":
                    seen_create_args.append(args)
                    if len(seen_create_args) == 1:
                        return (503, {"Content-Type": "text/plain"}, "DEADLINE_EXCEEDED transient")
                    rt = {
                        "name": "runtimes/rt-gpu-001",
                        "runtimeSpec": args["runtime"]["runtimeSpec"],
                        "connectionInfo": {
                            "url": "https://example.colab.googleusercontent.com",
                            "token": self.fake_proxy_token,
                            "expireTime": "2026-12-01T06:00:00Z",
                        },
                    }
                    active_runtimes.append(rt)
                    return (
                        200,
                        {"Content-Type": "application/json"},
                        json.dumps({"jsonrpc": "2.0", "id": req_id, "result": {"structuredContent": rt}}),
                    )
                if tname == "delete_runtime":
                    delete_calls.append(args)
                    target = args.get("name")
                    active_runtimes[:] = [r for r in active_runtimes if r.get("name") != target]
                    return (
                        200,
                        {"Content-Type": "application/json"},
                        json.dumps({"jsonrpc": "2.0", "id": req_id, "result": {"structuredContent": {}}}),
                    )
                if tname == "list_runtimes":
                    return (
                        200,
                        {"Content-Type": "application/json"},
                        json.dumps(
                            {
                                "jsonrpc": "2.0",
                                "id": req_id,
                                "result": {"structuredContent": {"runtimes": list(active_runtimes)}},
                            }
                        ),
                    )
            return (400, {"Content-Type": "text/plain"}, "unexpected rpc")

        with MockColabServer() as srv:
            for _ in range(16):
                srv.enqueue(handle_rpc)
            entries = self.mod._load_state_entries(self.state_file)
            entries[0].update(endpoint=srv.url, quota_project=self.quota_project)
            self.mod._save_state_entries(self.state_file, entries)
            client = self.mod.ColabMcpClient(
                url=srv.url,
                allow_loopback_http=True,
                corpus="himmel-code", purpose="inference",
                quota_project=self.quota_project,
                token_provider=lambda: self.fake_token,
            )
            with self.assertRaisesRegex(RuntimeError, "simulated training failure"):
                with self.mod.ColabRuntimeSession(
                    client,
                    accelerator="T4",
                    create_retries=2,
                    retry_delay_s=0.01,
                    state_file=self.state_file,
                ) as session:
                    self.assertEqual(session.runtime_id, "runtimes/rt-gpu-001")
                    raise RuntimeError("simulated training failure")

            self.assertEqual(len(seen_create_args), 2)
            self.assertEqual(seen_create_args[0]["requestId"], seen_create_args[1]["requestId"])
            self.assertEqual(
                seen_create_args[0]["runtime"]["runtimeSpec"],
                {"variant": "VARIANT_GPU", "accelerator": "T4", "shape": "SHAPE_STANDARD"},
            )
            deleted_names = [d.get("name") for d in delete_calls]
            self.assertIn("runtimes/rt-orphaned-dead-pid", deleted_names)
            self.assertIn("runtimes/rt-gpu-001", deleted_names)
            self.assertEqual(len(active_runtimes), 0)
            with open(self.state_file, encoding="utf-8") as fh:
                final_state = json.load(fh)
            self.assertEqual(final_state.get("entries"), [])

    def test_sse_premature_close_triggers_execute_code_reattach_with_same_execution_id(self):
        active_runtimes = []
        seen_exec_args = []

        def handle_rpc(req):
            body = req["json"]
            method = body.get("method")
            req_id = body.get("id")
            if method == "initialize":
                return (
                    200,
                    {"Content-Type": "application/json"},
                    json.dumps({"jsonrpc": "2.0", "id": req_id, "result": {"protocolVersion": "2025-03-26"}}),
                )
            if method == "notifications/initialized":
                return (202, {}, "")
            if method == "tools/list":
                return (
                    200,
                    {"Content-Type": "application/json"},
                    json.dumps(
                        {
                            "jsonrpc": "2.0",
                            "id": req_id,
                            "result": {
                                "tools": [
                                    {"name": "create_runtime", "inputSchema": {"properties": {"requestId": {}, "runtime": {}}}},
                                    {"name": "create_session", "inputSchema": {"properties": {"parent": {}, "sessionId": {}}}},
                                    {"name": "execute_code", "inputSchema": {"properties": {"code": {}, "session": {}, "executionId": {}}}},
                                    {"name": "delete_runtime", "inputSchema": {"properties": {"name": {}, "allowMissing": {}}}},
                                    {"name": "list_runtimes", "inputSchema": {"properties": {}}},
                                ]
                            },
                        }
                    ),
                )
            if method == "tools/call":
                params = body.get("params") or {}
                tname = params.get("name")
                args = params.get("arguments") or {}
                if tname == "create_runtime":
                    rt = {"name": "runtimes/rt-reattach"}
                    active_runtimes.append(rt)
                    return (
                        200,
                        {"Content-Type": "application/json"},
                        json.dumps({"jsonrpc": "2.0", "id": req_id, "result": {"structuredContent": rt}}),
                    )
                if tname == "create_session":
                    return (
                        200,
                        {"Content-Type": "application/json"},
                        json.dumps(
                            {
                                "jsonrpc": "2.0",
                                "id": req_id,
                                "result": {"structuredContent": {"name": "runtimes/rt-reattach/sessions/main"}},
                            }
                        ),
                    )
                if tname == "execute_code":
                    seen_exec_args.append(args)
                    if len(seen_exec_args) == 1:
                        truncated_sse = (
                            "event: message\n"
                            'data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"pct":50}}\n\n'
                        )
                        return (200, {"Content-Type": "text/event-stream"}, truncated_sse)
                    if len(seen_exec_args) == 2:
                        return (502, {"Content-Type": "text/html"}, "Error 502 GFE timeout")
                    done_sse = (
                        "event: message\ndata: "
                        + json.dumps(
                            {
                                "jsonrpc": "2.0",
                                "id": req_id,
                                "result": {"structuredContent": {"stdout": "REATTACH_OK\n"}},
                            }
                        )
                        + "\n\n"
                    )
                    return (200, {"Content-Type": "text/event-stream"}, done_sse)
                if tname == "delete_runtime":
                    active_runtimes.clear()
                    return (
                        200,
                        {"Content-Type": "application/json"},
                        json.dumps({"jsonrpc": "2.0", "id": req_id, "result": {"structuredContent": {}}}),
                    )
                if tname == "list_runtimes":
                    return (
                        200,
                        {"Content-Type": "application/json"},
                        json.dumps({"jsonrpc": "2.0", "id": req_id, "result": {"structuredContent": {"runtimes": list(active_runtimes)}}}),
                    )
            return (400, {"Content-Type": "text/plain"}, "unexpected")

        with MockColabServer() as srv:
            for _ in range(12):
                srv.enqueue(handle_rpc)
            client = self.mod.ColabMcpClient(
                url=srv.url,
                allow_loopback_http=True,
                corpus="himmel-code", purpose="inference",
                quota_project=self.quota_project,
                token_provider=lambda: self.fake_token,
            )
            with self.mod.ColabRuntimeSession(
                client,
                accelerator="L4",
                state_file=self.state_file,
                retry_delay_s=0.01,
            ) as session:
                res = self.mod.extract_json_content(session.execute_code("print('REATTACH_OK')", reattach_retries=3))
                self.assertEqual(res.get("stdout"), "REATTACH_OK\n")

            self.assertEqual(len(seen_exec_args), 3)
            self.assertEqual(seen_exec_args[0]["executionId"], seen_exec_args[1]["executionId"])
            self.assertEqual(seen_exec_args[1]["executionId"], seen_exec_args[2]["executionId"])
            self.assertEqual(seen_exec_args[0]["session"], "runtimes/rt-reattach/sessions/main")
            self.assertEqual(len(active_runtimes), 0)


class TestRoundOneFixes(unittest.TestCase):
    def setUp(self):
        self.bridge = load_bridge_module()

    def test_token_inside_text_block_is_redacted(self):
        inner = json.dumps({"connectionInfo": {"url": "https://x", "token": "SECRET-PROXY-TOK"}})
        payload = {"result": {"content": [{"type": "text", "text": inner}]}}
        out = json.dumps(self.bridge.sanitize_runtime_payload(payload))
        self.assertNotIn("SECRET-PROXY-TOK", out)

    def test_list_runtimes_rejects_unrecognized_payload(self):
        client = type("C", (), {"call_tool": lambda s, n, a=None: {"content": [{"type": "text", "text": "{\"oops\": 1}"}]}})()
        sess = self.bridge.ColabRuntimeSession.__new__(self.bridge.ColabRuntimeSession)
        sess.client = client
        with self.assertRaises(self.bridge.ColabMcpError):
            sess.list_runtimes()

    def _fake_session(self, inventory, state_entries, delete_noop=False, create_error=None):
        bridge = self.bridge
        deleted = []

        class FakeClient:
            def call_tool(self, name, arguments=None, on_notification=None):
                if name == "delete_runtime":
                    deleted.append(arguments["name"])
                    if not delete_noop:
                        inventory[:] = [r for r in inventory if r["name"] != arguments["name"]]
                    return {}
                if name == "create_runtime":
                    if create_error is not None:
                        raise create_error
                    return {"content": [{"type": "text", "text": "{}"}]}
                payload = {"runtimes": [dict(r) for r in inventory]}
                return {"content": [{"type": "text", "text": json.dumps(payload)}]}

            def list_tools(self):
                return []

            def ensure_initialized(self):
                return None

        tmp = make_scratch()
        self.addCleanup(shutil.rmtree, tmp)
        state_file = os.path.join(tmp, "state.json")
        with open(state_file, "w", encoding="utf-8") as fh:
            json.dump({"entries": state_entries}, fh)
        sess = bridge.ColabRuntimeSession(
            FakeClient(), state_file=state_file, reconcile_on_enter=False, retry_delay_s=0.01
        )
        return sess, deleted, state_file

    def test_teardown_deletes_only_own_runtime_and_names_unknown_ones(self):
        sess, deleted, _ = self._fake_session(
            [{"name": "runtimes/rt-own"}, {"name": "runtimes/rt-someone-else"}], []
        )
        sess.runtime_id = "runtimes/rt-own"
        with self.assertRaises(self.bridge.ColabRuntimeLeakError) as cm:
            sess.close()
        self.assertEqual(deleted, ["runtimes/rt-own"])
        self.assertIn("rt-someone-else", str(cm.exception))

    def test_teardown_without_own_runtime_deletes_nothing(self):
        sess, deleted, _ = self._fake_session([{"name": "runtimes/rt-someone-else"}], [])
        sess.close()
        self.assertEqual(deleted, [])

    def test_dead_entry_without_runtime_id_is_reported_not_reaped(self):
        entry = {"pid": 99999999, "request_id": "r1", "runtime_name": "", "status": "creating"}
        sess, deleted, state_file = self._fake_session([{"name": "runtimes/rt-someone-else"}], [entry])
        err = io.StringIO()
        real_stderr = self.bridge.sys.stderr
        self.bridge.sys.stderr = err
        try:
            sess.reconcile_orphaned_runtimes()
        finally:
            self.bridge.sys.stderr = real_stderr
        self.assertEqual(deleted, [])
        self.assertIn("no runtime id", err.getvalue())
        with open(state_file, encoding="utf-8") as fh:
            self.assertEqual(len(json.load(fh)["entries"]), 1)

    def test_dead_idless_creating_entry_retained_without_inventory_lookup(self):
        entry = {"pid": 99999999, "request_id": "r1", "runtime_name": "", "status": "creating"}
        sess, deleted, state_file = self._fake_session([], [entry])
        with mock.patch.object(sess, "list_runtimes", side_effect=self.bridge.ColabMcpError("unavailable")) as lookup:
            sess.reconcile_orphaned_runtimes()
        lookup.assert_not_called()
        self.assertEqual(deleted, [])
        self.assertEqual(self.bridge._load_state_entries(state_file), [entry])

    def test_named_orphan_inventory_failure_retains_journal(self):
        entry = {"pid": 99999999, "request_id": "r1", "runtime_name": "runtimes/old", "status": "active"}
        sess, deleted, state_file = self._fake_session([{"name": "runtimes/old"}], [entry])
        with mock.patch.object(sess, "list_runtimes", side_effect=self.bridge.ColabMcpError("unavailable")) as lookup:
            sess.reconcile_orphaned_runtimes()
        lookup.assert_called_once()
        self.assertEqual(deleted, ["runtimes/old"])
        self.assertEqual(self.bridge._load_state_entries(state_file), [entry])

    def test_empty_inventory_does_not_disprove_pending_allocation(self):
        entry = {"pid": 99999999, "request_id": "r1", "runtime_name": "", "status": "create-unresolved"}
        sess, deleted, state_file = self._fake_session([], [entry])
        sess.reconcile_orphaned_runtimes()
        self.assertEqual(deleted, [])
        self.assertEqual(self.bridge._load_state_entries(state_file), [entry])

    def test_failed_orphan_delete_retains_journal(self):
        entry = {"pid": 99999999, "request_id": "r1", "runtime_name": "runtimes/old", "status": "active"}
        sess, _, state_file = self._fake_session([{"name": "runtimes/old"}], [entry])
        with mock.patch.object(sess.client, "call_tool", side_effect=self.bridge.ColabMcpError("unavailable")):
            sess.reconcile_orphaned_runtimes()
        self.assertEqual(self.bridge._load_state_entries(state_file), [entry])

    def test_orphan_delete_without_inventory_confirmation_retains_journal(self):
        entry = {"pid": 99999999, "request_id": "r1", "runtime_name": "runtimes/old", "status": "active"}
        sess, deleted, state_file = self._fake_session([{"name": "runtimes/old"}], [entry], delete_noop=True)
        self.assertEqual(sess.reconcile_orphaned_runtimes(), [])
        self.assertEqual(deleted, ["runtimes/old"])
        self.assertEqual(self.bridge._load_state_entries(state_file), [entry])

    def test_token_in_structured_error_is_redacted(self):
        token = "synthetic-proxy-secret"
        self.assertNotIn(token, self.bridge.redact_secrets(json.dumps({"connectionInfo": {"token": token}})))

    def test_failed_teardown_can_be_retried(self):
        inventory = [{"name": "runtimes/own"}]
        sess, _, state_file = self._fake_session(inventory, [], delete_noop=True)
        sess.runtime_id = "runtimes/own"
        sess._record_state("active")
        with self.assertRaises(self.bridge.ColabRuntimeLeakError):
            sess.close()
        inventory.clear()
        sess.close()
        self.assertEqual(self.bridge._load_state_entries(state_file), [])

    def test_create_without_runtime_id_raises(self):
        sess, deleted, _ = self._fake_session([{"name": "runtimes/rt-other"}], [])
        with self.assertRaises(self.bridge.ColabMcpError):
            with sess:
                pass
        self.assertEqual(deleted, [])

    def test_inventory_rejects_null_list_and_idless_records(self):
        for payload in ({"runtimes": None}, {"runtimes": [{"state": "RUNNING"}]}):
            client = type(
                "C",
                (),
                {"call_tool": lambda s, n, a=None, _p=payload: {"content": [{"type": "text", "text": json.dumps(_p)}]}},
            )()
            sess = self.bridge.ColabRuntimeSession.__new__(self.bridge.ColabRuntimeSession)
            sess.client = client
            with self.assertRaises(self.bridge.ColabMcpError):
                sess.list_runtimes()

    def test_unresolved_create_keeps_its_journal_entry(self):
        sess, _, state_file = self._fake_session([], [])
        with self.assertRaises(self.bridge.ColabMcpError):
            with sess:
                pass
        with open(state_file, encoding="utf-8") as fh:
            entries = json.load(fh)["entries"]
        self.assertEqual([e["status"] for e in entries], ["create-unresolved"])

    def test_foreign_runtime_still_clears_own_journal_entry(self):
        sess, _, state_file = self._fake_session(
            [{"name": "runtimes/rt-own"}, {"name": "runtimes/rt-other"}],
            [{"pid": os.getpid(), "request_id": "r-own", "runtime_name": "runtimes/rt-own", "status": "active"}],
        )
        sess.request_id = "r-own"
        sess.runtime_id = "runtimes/rt-own"
        with self.assertRaises(self.bridge.ColabRuntimeLeakError):
            sess.close()
        with open(state_file, encoding="utf-8") as fh:
            self.assertEqual(json.load(fh)["entries"], [])

    def test_own_runtime_listed_under_resource_name_is_not_foreign(self):
        sess, _, state_file = self._fake_session(
            [{"name": "runtimes/rt-1"}],
            [{"pid": os.getpid(), "request_id": "r1", "runtime_name": "rt-1", "status": "active"}],
            delete_noop=True,
        )
        sess.request_id = "r1"
        sess.runtime_id = "rt-1"
        with self.assertRaises(self.bridge.ColabRuntimeLeakError) as cm:
            sess.close()
        self.assertIn("still active", str(cm.exception))
        with open(state_file, encoding="utf-8") as fh:
            self.assertEqual(len(json.load(fh)["entries"]), 1)

    def test_gateway_timeout_on_create_keeps_journal_entry(self):
        err = self.bridge.ColabMcpHttpError(504, "gateway timeout")
        sess, _, state_file = self._fake_session([], [], create_error=err)
        with self.assertRaises(self.bridge.ColabMcpError):
            with sess:
                pass
        with open(state_file, encoding="utf-8") as fh:
            entries = json.load(fh)["entries"]
        self.assertEqual([e["status"] for e in entries], ["create-unresolved"])

    def test_redirects_are_refused(self):
        import urllib.error
        import urllib.request

        req = urllib.request.Request("http://127.0.0.1/a")
        handler = self.bridge._NoRedirect()
        self.assertIsNone(handler.redirect_request(req, None, 302, "Found", {}, "http://elsewhere/"))


if __name__ == "__main__":
    unittest.main()
