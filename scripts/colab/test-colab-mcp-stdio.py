#!/usr/bin/env python3
"""Unit tests for scripts/colab/colab-mcp-stdio.py."""

import base64
import fcntl
import http.client
import importlib.util
import io
import json
import os
import signal
import sys
import tempfile
import threading
import time
import unittest
import urllib.parse
from unittest import mock
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
MOD_PATH = os.path.join(HERE, "colab-mcp-stdio.py")


def load_bridge_module():
    if not os.path.isfile(MOD_PATH):
        raise FileNotFoundError(f"Missing implementation: {MOD_PATH}")
    spec = importlib.util.spec_from_file_location("colab_mcp_stdio", MOD_PATH)
    mod = importlib.util.module_from_spec(spec)
    with mock.patch.dict(os.environ):
        _use_no_proxy_env()
        spec.loader.exec_module(mod)
    return mod


PROXY_VARS = ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "all_proxy", "ALL_PROXY")


def _use_no_proxy_env():
    for name in PROXY_VARS:
        os.environ.pop(name, None)
    os.environ["no_proxy"] = os.environ["NO_PROXY"] = "127.0.0.1,localhost,::1"


def _isolate_timeout_env(case):
    patcher = mock.patch.dict(os.environ)
    patcher.start()
    case.addCleanup(patcher.stop)
    os.environ.pop("COLAB_MCP_TIMEOUT_S", None)
    _use_no_proxy_env()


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
        _isolate_timeout_env(self)
        self.mod = load_bridge_module()
        self.fake_token = ".".join(["ya29", "a0AfH6SM_FAKE_SECRET_TOKEN_VALUE_998877"])
        self.fake_proxy_token = "colab_proxy_secret_tok_1122334455"
        self.quota_project = "demo-quota-project-123"
        self._tmpdir = tempfile.TemporaryDirectory(prefix="colab-mcp-test.")
        self.state_file = os.path.join(self._tmpdir.name, "active-runtimes.json")

    def tearDown(self):
        self._tmpdir.cleanup()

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
            client = self.mod.ColabMcpClient(
                url=srv.url,
                allow_loopback_http=True,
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

    def test_list_runtimes_empty_protobuf_json_dict_is_zero_runtimes(self):
        for text in ("{}", ""):
            client = type("C", (), {"call_tool": lambda s, n, a=None, t=text: {"content": [{"type": "text", "text": t}]}})()
            sess = self.bridge.ColabRuntimeSession.__new__(self.bridge.ColabRuntimeSession)
            sess.client = client
            self.assertEqual(sess.list_runtimes(), [])

    def test_list_runtimes_still_rejects_nonempty_unrecognized_and_scalars(self):
        for text in ('{"unexpected": 1}', '{"error": "oops"}', '{"unknown": []}', '"ok"', "42", "null"):
            client = type("C", (), {"call_tool": lambda s, n, a=None, t=text: {"content": [{"type": "text", "text": t}]}})()
            sess = self.bridge.ColabRuntimeSession.__new__(self.bridge.ColabRuntimeSession)
            sess.client = client
            with self.subTest(text=text), self.assertRaises(self.bridge.ColabMcpError):
                sess.list_runtimes()

    def test_close_with_empty_dict_inventory_after_delete_records_deleted(self):
        entry = {"pid": os.getpid(), "request_id": "r-empty", "runtime_name": "runtimes/rt-own", "status": "active"}
        deleted = []

        class FakeClient:
            def call_tool(self, name, arguments=None, on_notification=None):
                if name == "delete_runtime":
                    deleted.append(arguments["name"])
                    return {}
                return {"content": [{"type": "text", "text": "{}"}]}

            def list_tools(self):
                return []

            def ensure_initialized(self):
                return None

        state_file = os.path.join(tempfile.mkdtemp(), "state.json")
        with open(state_file, "w", encoding="utf-8") as fh:
            json.dump({"entries": [entry]}, fh)
        sess = self.bridge.ColabRuntimeSession(
            FakeClient(), state_file=state_file, reconcile_on_enter=False, retry_delay_s=0.01
        )
        sess.request_id = "r-empty"
        sess.runtime_id = "runtimes/rt-own"
        sess.close()
        self.assertEqual(deleted, ["runtimes/rt-own"])
        with open(state_file, encoding="utf-8") as fh:
            self.assertEqual(json.load(fh)["entries"], [])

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

        tmp = tempfile.mkdtemp()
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


class TestRedirectRefusal(unittest.TestCase):
    def test_a_cross_origin_redirect_is_not_followed_by_the_production_opener(self):
        import urllib.error
        import urllib.request

        bridge = load_bridge_module()
        hits = []

        class Target(BaseHTTPRequestHandler):
            def log_message(self, *_a):
                return

            def do_GET(self):
                hits.append(dict(self.headers))
                self.send_response(200)
                self.end_headers()

        target = ThreadingHTTPServer(("127.0.0.1", 0), Target)

        class Redirector(BaseHTTPRequestHandler):
            def log_message(self, *_a):
                return

            def do_GET(self):
                self.send_response(302)
                self.send_header("Location", f"http://127.0.0.1:{target.server_address[1]}/stolen")
                self.end_headers()

        origin = ThreadingHTTPServer(("127.0.0.1", 0), Redirector)
        for srv in (target, origin):
            threading.Thread(target=srv.serve_forever, daemon=True).start()
            self.addCleanup(srv.server_close)
            self.addCleanup(srv.shutdown)
        req = urllib.request.Request(
            f"http://127.0.0.1:{origin.server_address[1]}/mcp", headers={"Authorization": "Bearer secret-token"}
        )
        with self.assertRaises(urllib.error.HTTPError) as cm:
            bridge._NO_REDIRECT_OPENER.open(req, timeout=5)
        cm.exception.close()
        self.assertEqual(cm.exception.code, 302)
        self.assertEqual(hits, [])


class BrokenResponse:
    def __init__(self, content_type, exc):
        self.headers = {"Content-Type": content_type}
        self._exc = exc

    def __enter__(self):
        return self

    def __exit__(self, *_exc_info):
        return False

    def read(self, *_args):
        raise self._exc

    def readline(self, *_args):
        raise self._exc


class RecordingResponse:
    headers = {}

    def __enter__(self):
        return self

    def __exit__(self, *_exc_info):
        return False

    def read(self, *_args):
        return b""


class TestHardening(unittest.TestCase):
    def setUp(self):
        _isolate_timeout_env(self)
        self.mod = load_bridge_module()
        self.fake_token = ".".join(["ya29", "a0AfH6SM_FAKE_SECRET_TOKEN_VALUE_998877"])
        self._tmpdir = tempfile.TemporaryDirectory(prefix="colab-mcp-hardening.")
        self.state_file = os.path.join(self._tmpdir.name, "active-runtimes.json")

    def tearDown(self):
        self._tmpdir.cleanup()

    def _write_journal(self, entries):
        with open(self.state_file, "w", encoding="utf-8") as fh:
            json.dump({"entries": entries}, fh)

    def _read_journal(self):
        with open(self.state_file, encoding="utf-8") as fh:
            return json.load(fh)["entries"]

    def _client(self, **kwargs):
        return self.mod.ColabMcpClient(
            url="https://colab.example.invalid/mcp",
            quota_project="demo-quota-project-123",
            token_provider=kwargs.pop("token_provider", lambda: self.fake_token),
            **kwargs,
        )

    def test_journal_update_waits_for_the_journal_lock(self):
        sess = self.mod.ColabRuntimeSession(object(), state_file=self.state_file, reconcile_on_enter=False)
        self._assert_blocked_by_journal_lock(
            lambda: sess._record_state("active", runtime_name="runtimes/rt-1")
        )
        self.assertEqual([e["runtime_name"] for e in self._read_journal()], ["runtimes/rt-1"])

    def test_delete_all_runtimes_holds_the_journal_lock_throughout(self):
        lock_path = self.state_file + ".lock"
        held_during_calls = []
        inventory = [{"name": "runtimes/rt-old"}]

        class Client:
            def ensure_initialized(self):
                return None

            def list_tools(self):
                return []

            def call_tool(self, name, arguments=None, on_notification=None):
                with open(lock_path, "a", encoding="utf-8") as probe:
                    try:
                        fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except BlockingIOError:
                        held_during_calls.append(name)
                if name == "delete_runtime":
                    inventory.clear()
                return {"content": [{"type": "text", "text": json.dumps({"runtimes": list(inventory)})}]}

        self._write_journal([{"pid": 1, "request_id": "r-old", "runtime_name": "runtimes/rt-old"}])
        result = self.mod.delete_all_runtimes(Client(), state_file=self.state_file)
        self.assertEqual(result["deleted"], ["runtimes/rt-old"])
        self.assertEqual(held_during_calls, ["list_runtimes", "delete_runtime", "list_runtimes"])
        self.assertEqual(self._read_journal(), [])

    def _assert_blocked_by_journal_lock(self, action):
        started, done = threading.Event(), threading.Event()

        def run():
            started.set()
            action()
            done.set()

        with open(self.state_file + ".lock", "w", encoding="utf-8") as holder:
            fcntl.flock(holder, fcntl.LOCK_EX)
            worker = threading.Thread(target=run)
            worker.start()
            self.assertTrue(started.wait(5))
            self.assertFalse(done.wait(0.3))
            fcntl.flock(holder, fcntl.LOCK_UN)
        self.assertTrue(done.wait(5))
        worker.join(timeout=5)

    def test_reconcile_keeps_entries_recorded_while_it_deletes(self):
        dead = {"pid": 99999999, "request_id": "r-dead", "runtime_name": "runtimes/rt-dead", "status": "active"}
        fresh = {"pid": os.getpid(), "request_id": "r-new", "runtime_name": "runtimes/rt-new", "status": "active"}
        self._write_journal([dead])
        journal = self

        class Client:
            def call_tool(self, name, arguments=None, on_notification=None):
                journal._write_journal([dead, fresh])
                return {}

        sess = self.mod.ColabRuntimeSession(Client(), state_file=self.state_file, reconcile_on_enter=False)
        self.assertEqual(sess.reconcile_orphaned_runtimes(), ["runtimes/rt-dead"])
        self.assertEqual([e["request_id"] for e in self._read_journal()], ["r-new"])

    def test_failed_reap_keeps_its_entry_and_reaps_the_rest(self):
        entries = [
            {"pid": 99999999, "request_id": "r-a", "runtime_name": "runtimes/rt-a", "status": "active"},
            {"pid": 99999999, "request_id": "r-b", "runtime_name": "runtimes/rt-b", "status": "active"},
        ]
        self._write_journal(entries)
        bridge = self.mod

        class Client:
            def call_tool(self, name, arguments=None, on_notification=None):
                if arguments["name"] == "runtimes/rt-a":
                    raise bridge.ColabMcpError("delete failed")
                return {}

        sess = bridge.ColabRuntimeSession(Client(), state_file=self.state_file, reconcile_on_enter=False)
        self.assertEqual(sess.reconcile_orphaned_runtimes(), ["runtimes/rt-b"])
        self.assertEqual([e["request_id"] for e in self._read_journal()], ["r-a"])

    def test_transport_exceptions_during_reads_are_framed(self):
        excs = (
            ConnectionResetError(f"reset by peer {self.fake_token}"),
            TimeoutError("timed out"),
            http.client.IncompleteRead(b"partial", 10),
        )
        for exc in excs:
            for ctype in ("text/event-stream", "application/json"):
                with self.subTest(exc=type(exc).__name__, ctype=ctype):
                    resp = BrokenResponse(ctype, exc)
                    with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", return_value=resp):
                        client = self._client()
                        with self.assertRaises(self.mod.ColabMcpError) as ctx:
                            client.send_raw_payload({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
                        self.assertNotIn(self.fake_token, str(ctx.exception))
                        out, err = io.StringIO(), io.StringIO()
                        line = json.dumps({"jsonrpc": "2.0", "id": 9, "method": "tools/list"}) + "\n"
                        rc = self.mod.run_stdio_loop(client, stdin=io.StringIO(line), stdout=out, stderr=err)
                        self.assertEqual(rc, 0)
                        framed = [json.loads(ln) for ln in out.getvalue().splitlines()]
                        self.assertEqual([m["id"] for m in framed], [9])
                        self.assertIn("error", framed[0])
                        self.assertNotIn(self.fake_token, out.getvalue() + err.getvalue())

    def test_signal_handler_never_takes_the_token_lock(self):
        class GuardLock:
            def __enter__(self):
                raise AssertionError("token lock taken inside the signal handler")

            def __exit__(self, *_exc_info):
                return False

        provider = self.mod.AdcTokenProvider()
        provider._lock = GuardLock()
        client = self._client(token_provider=provider)
        client._initialized = True
        sess = self.mod.ColabRuntimeSession(client, state_file=self.state_file, reconcile_on_enter=False)
        sess.runtime_id = "runtimes/rt-1"
        sess._install_signal_handlers()
        try:
            handler = signal.getsignal(signal.SIGTERM)
            with self.assertRaises(SystemExit) as cm:
                handler(signal.SIGTERM, None)
        finally:
            sess._restore_signal_handlers()
        self.assertEqual(cm.exception.code, 128 + signal.SIGTERM)
        self.assertFalse(sess._closed)

    def test_signal_during_teardown_does_not_interrupt_it(self):
        sess = self.mod.ColabRuntimeSession(object(), state_file="", reconcile_on_enter=False)
        sess._install_signal_handlers()
        try:
            sess._closed = True
            signal.getsignal(signal.SIGINT)(signal.SIGINT, None)
        finally:
            sess._restore_signal_handlers()

    def test_jupyter_path_segments_are_percent_encoded(self):
        sess = self.mod.ColabRuntimeSession(object(), state_file="", reconcile_on_enter=False)
        sess.runtime_id = "runtimes/rt-1"
        sess.runtime_info = {"connectionInfo": {"url": "https://rt.example.invalid", "token": "proxy-tok-1"}}
        seen = []

        def fake_open(req, timeout=None):
            seen.append(req.full_url)
            return RecordingResponse()

        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", side_effect=fake_open):
            sess.upload_bytes("/dir one/a?b#c.bin", b"x")
            sess.download_bytes("/dir one/a?b#c.bin")
        base = "https://rt.example.invalid"
        self.assertEqual(
            seen,
            [
                f"{base}/api/contents/dir%20one",
                f"{base}/api/contents/dir%20one/a%3Fb%23c.bin",
                f"{base}/files/dir%20one/a%3Fb%23c.bin",
            ],
        )

    def test_cli_url_override_refuses_cleartext_before_any_token(self):
        err = io.StringIO()
        with mock.patch.object(self.mod, "AdcTokenProvider", side_effect=AssertionError("token provider built")), \
                mock.patch.object(self.mod.sys, "stderr", err):
            rc = self.mod.main(["--url", "http://127.0.0.1:9/mcp", "--list-tools"])
        self.assertEqual(rc, 1)
        self.assertIn("https", err.getvalue())

    def test_corrupt_journal_is_quarantined_not_silently_discarded(self):
        with open(self.state_file, "w", encoding="utf-8") as fh:
            fh.write("{not json")
        err = io.StringIO()
        sess = self.mod.ColabRuntimeSession(object(), state_file=self.state_file, reconcile_on_enter=False)
        with mock.patch.object(self.mod.sys, "stderr", err):
            sess._record_state("active", runtime_name="runtimes/rt-1")
        kept = [n for n in os.listdir(self._tmpdir.name) if ".corrupt" in n]
        self.assertEqual(len(kept), 1, os.listdir(self._tmpdir.name))
        with open(os.path.join(self._tmpdir.name, kept[0]), encoding="utf-8") as fh:
            self.assertEqual(fh.read(), "{not json")
        self.assertIn("corrupt", err.getvalue())
        self.assertEqual([e["runtime_name"] for e in self._read_journal()], ["runtimes/rt-1"])

    def test_falsey_malformed_entries_are_quarantined_too(self):
        for body in ('{"entries": false}', '{"entries": null}', '{"entries": {}}', "[]"):
            with self.subTest(body=body):
                with open(self.state_file, "w", encoding="utf-8") as fh:
                    fh.write(body)
                with mock.patch.object(self.mod.sys, "stderr", io.StringIO()):
                    self.assertEqual(self.mod._load_state_entries(self.state_file), [])
                self.assertFalse(os.path.exists(self.state_file))
        kept = [n for n in os.listdir(self._tmpdir.name) if ".corrupt" in n]
        self.assertEqual(len(kept), 4, kept)

    def test_an_empty_object_or_missing_file_is_an_empty_journal_not_corrupt(self):
        self.assertEqual(self.mod._load_state_entries(self.state_file), [])
        with open(self.state_file, "w", encoding="utf-8") as fh:
            fh.write("{}")
        self.assertEqual(self.mod._load_state_entries(self.state_file), [])
        self.assertTrue(os.path.exists(self.state_file))

    def test_unreadable_journal_fails_loud_and_is_not_overwritten(self):
        self._write_journal([{"pid": 1, "request_id": "r-old", "runtime_name": "runtimes/rt-old"}])
        real_open = open

        def deny(path, *args, **kwargs):
            if path == self.state_file:
                raise PermissionError("denied")
            return real_open(path, *args, **kwargs)

        with mock.patch("builtins.open", side_effect=deny):
            with self.assertRaises(self.mod.ColabMcpError):
                self.mod._load_state_entries(self.state_file)
        self.assertEqual([e["request_id"] for e in self._read_journal()], ["r-old"])

    def _upload_session(self):
        same = {"url": "https://rt.example.invalid", "token": "proxy-tok-1"}
        sess = self.mod.ColabRuntimeSession(ScriptedClient(conn_info=same), state_file="", reconcile_on_enter=False)
        sess.runtime_id = "runtimes/rt-1"
        sess.runtime_info = {"connectionInfo": {"url": "https://rt.example.invalid", "token": "proxy-tok-1"}}
        return sess

    def _http_error(self, code):
        import urllib.error

        return urllib.error.HTTPError("https://rt.example.invalid", code, "x", {}, io.BytesIO(b"detail"))

    def test_upload_ignores_only_an_existing_directory_response_during_setup(self):
        calls = []

        def fake_open(req, timeout=None):
            calls.append((req.method, req.full_url))
            if req.full_url.endswith("/api/contents/d"):
                raise self._http_error(409)
            return RecordingResponse()

        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", side_effect=fake_open):
            self._upload_session().upload_bytes("/d/f.bin", b"x")
        self.assertEqual(len(calls), 2)

    def test_upload_surfaces_a_real_directory_setup_failure(self):
        def fake_open(req, timeout=None):
            if req.full_url.endswith("/api/contents/d"):
                raise self._http_error(403)
            return RecordingResponse()

        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", side_effect=fake_open):
            with self.assertRaises(self.mod.ColabMcpHttpError) as cm:
                self._upload_session().upload_bytes("/d/f.bin", b"x")
        self.assertEqual(cm.exception.status, 403)

    def test_teardown_failure_is_reported_alongside_a_job_exception(self):
        sess = self.mod.ColabRuntimeSession(object(), state_file="", reconcile_on_enter=False)
        sess.close = mock.Mock(side_effect=self.mod.ColabMcpError("delete_runtime failed for rt-1"))
        err = io.StringIO()
        with mock.patch.object(self.mod.sys, "stderr", err):
            self.assertFalse(sess.__exit__(RuntimeError, RuntimeError("job"), None))
        self.assertIn("delete_runtime failed for rt-1", err.getvalue())
        self.assertIn("may still be active", err.getvalue())


class FakeClock:
    def __init__(self):
        self.now = 0.0

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds


class TestJobHeartbeat(unittest.TestCase):
    def setUp(self):
        self.mod = load_bridge_module()
        self.clock = FakeClock()

    def _watch(self, probe, **kwargs):
        warnings = []
        kwargs.setdefault("poll_s", 60.0)
        result = self.mod.watch_job_progress(
            probe, clock=self.clock, sleep=self.clock.sleep, warn=warnings.append, **kwargs
        )
        return result, warnings

    def test_progress_observed_warns_but_keeps_waiting_past_the_warn_and_stall_windows(self):
        steps = iter(range(1, 100))

        def probe():
            step = next(steps)
            return step >= 10, step

        result, warnings = self._watch(probe, warn_after_s=180.0, stall_abort_s=300.0)
        self.assertEqual(result, 10)
        self.assertGreaterEqual(self.clock.now, 540.0)
        self.assertEqual(len(warnings), 2)
        self.assertTrue(all("progress observed" in w for w in warnings), warnings)

    def test_no_progress_warns_then_hard_aborts_after_the_stall_window(self):
        def probe():
            return False, "step-1"

        warnings = []
        with self.assertRaises(self.mod.ColabJobStalledError) as cm:
            self.mod.watch_job_progress(
                probe, warn_after_s=120.0, stall_abort_s=300.0, poll_s=60.0,
                clock=self.clock, sleep=self.clock.sleep, warn=warnings.append,
            )
        self.assertIsInstance(cm.exception, self.mod.ColabMcpError)
        self.assertIn("300", str(cm.exception))
        self.assertLessEqual(self.clock.now, 300.0 + 60.0)
        self.assertTrue(warnings)
        self.assertTrue(all("no progress" in w for w in warnings), warnings)

    def test_non_finite_or_bool_windows_fail_closed_instead_of_waiting_forever(self):
        def probe():
            return False, "step-1"

        for name in ("stall_abort_s", "warn_after_s"):
            for bad in (float("nan"), float("inf"), float("-inf"), True):
                with self.subTest(name=name, bad=bad):
                    with self.assertRaises(ValueError):
                        self._watch(probe, **{name: bad})

    def test_probe_errors_count_as_no_progress(self):
        def probe():
            raise self.mod.ColabMcpError("probe failed")

        with self.assertRaises(self.mod.ColabJobStalledError):
            self._watch(probe, warn_after_s=120.0, stall_abort_s=300.0)

    def test_a_slow_failed_first_probe_does_not_extend_the_stall_deadline(self):
        def probe():
            self.clock.now += 130.0
            raise self.mod.ColabMcpError("probe failed")

        with self.assertRaises(self.mod.ColabJobStalledError):
            self._watch(probe, warn_after_s=1800.0, stall_abort_s=120.0)
        self.assertEqual(self.clock.now, 130.0)

    def test_a_job_that_finishes_before_the_warn_window_never_warns(self):
        calls = iter([(False, 1), (True, 2)])
        result, warnings = self._watch(lambda: next(calls), warn_after_s=1800.0, stall_abort_s=1800.0)
        self.assertEqual(result, 2)
        self.assertEqual(warnings, [])

    def test_progress_resets_the_stall_clock(self):
        markers = iter([1, 1, 1, 1, 2, 2, 2, 2, 3])

        def probe():
            m = next(markers)
            return m == 3, m

        result, _ = self._watch(probe, warn_after_s=1800.0, stall_abort_s=300.0)
        self.assertEqual(result, 3)

    def test_a_progressing_run_far_past_the_stall_window_is_never_killed(self):
        steps = iter(range(1, 1000))

        def probe():
            step = next(steps)
            return step >= 500, step

        result, warnings = self._watch(probe, warn_after_s=1800.0, stall_abort_s=300.0)
        self.assertEqual(result, 500)
        self.assertGreater(self.clock.now, 300.0 * 50)
        self.assertTrue(warnings)


class StubColabEndpoint:
    def __init__(self, stuck_files=False):
        self.calls = []
        self.files = {}
        self.deleted = []
        self.received_prompts = []
        self.stuck_files = stuck_files
        self.hang = None
        self.on_first_call = None
        self._lock = threading.Lock()
        self._httpd = ThreadingHTTPServer(("127.0.0.1", 0), self._make_handler())
        self.port = self._httpd.server_address[1]
        self.url = f"http://127.0.0.1:{self.port}/mcp"
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True)

    def _tool(self, name, args):
        proxy = f"http://127.0.0.1:{self.port}/proxy"
        if name == "create_runtime":
            return {"name": "runtimes/stub-1", "connectionInfo": {"url": proxy, "token": "stub-proxy-token"}}
        if name == "execute_code":
            return self._execute(args.get("code", ""))
        if name == "delete_runtime":
            self.deleted.append(args.get("name"))
            return {}
        if name == "list_runtimes":
            return {"runtimes": [] if self.deleted else [{"name": "runtimes/stub-1"}]}
        return {}

    def _execute(self, code):
        if "HIMMEL_CLEANUP" in code:
            if not self.stuck_files:
                self.files.clear()
            return {"text": "HIMMEL_CLEANUP:" + json.dumps(sorted(self.files))}
        if self.hang is not None:
            self.hang.wait(10)
        for rel in [k for k in self.files if k.endswith("/prompt.txt")]:
            self.received_prompts.append(self.files[rel].decode("utf-8"))
            self.files[rel[: -len("prompt.txt")] + "response.txt"] = b"STUB-REPLY"
        return {"text": "HIMMEL_INFER_DONE"}

    def _make_handler(self):
        parent = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt, *args):
                return

            def _note(self, what):
                with parent._lock:
                    first = not parent.calls
                    parent.calls.append(what)
                if first and parent.on_first_call:
                    parent.on_first_call()

            def _reply(self, status, body=b"", ctype="application/json"):
                self.send_response(status)
                self.send_header("Content-Type", ctype)
                self.end_headers()
                self.wfile.write(body)

            def do_POST(self):
                raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
                msg = json.loads(raw)
                method = msg.get("method")
                self._note(method)
                if "id" not in msg:
                    return self._reply(202)
                result = {}
                if method == "tools/list":
                    props = {
                        "create_runtime": {"runtime": {}},
                        "delete_runtime": {"name": {}, "allowMissing": {}},
                        "execute_code": {"code": {}, "runtime": {}},
                    }
                    result = {"tools": [{"name": n, "inputSchema": {"properties": p}} for n, p in props.items()]}
                elif method == "tools/call":
                    name = msg["params"]["name"]
                    self._note(name)
                    payload = parent._tool(name, msg["params"].get("arguments") or {})
                    if "text" in payload:
                        result = {"content": [{"type": "text", "text": payload["text"]}]}
                    else:
                        result = {"structuredContent": payload}
                self._reply(200, json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}).encode())

            def do_PUT(self):
                raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
                rel = urllib.parse.unquote(self.path.split("/api/contents/", 1)[1])
                body = json.loads(raw)
                self._note("PUT")
                if body.get("type") == "file":
                    parent.files[rel] = base64.b64decode(body["content"])
                self._reply(200, b"{}")

            def do_GET(self):
                rel = urllib.parse.unquote(self.path.split("/files/", 1)[1])
                self._note("GET")
                self._reply(200, parent.files.get(rel, b""), "application/octet-stream")

        return Handler

    def __enter__(self):
        self._thread.start()
        return self

    def __exit__(self, exc_type, exc, tb):
        self._httpd.shutdown()
        self._httpd.server_close()
        self._thread.join(timeout=5)


class TestBoundedInference(unittest.TestCase):
    PROMPT = "SYNTHETIC-PROMPT-7731 summarise the synthetic note"

    def setUp(self):
        _isolate_timeout_env(self)
        self.mod = load_bridge_module()
        self._tmp = tempfile.TemporaryDirectory(prefix="colab-infer-test.")
        self.addCleanup(self._tmp.cleanup)
        self.state_file = os.path.join(self._tmp.name, "active-runtimes.json")
        self.ledger = os.path.join(self._tmp.name, ".himmel", "colab-egress.jsonl")

    def _station(self, switch):
        os.makedirs(os.path.join(self._tmp.name, ".himmel"), exist_ok=True)
        if switch:
            with open(os.path.join(self._tmp.name, ".himmel", "config.json"), "w", encoding="utf-8") as fh:
                json.dump({"egress": {"google_private_corpora_ok": True}}, fh)

    def _infer(self, stub, corpus, purpose="inference"):
        client = self.mod.ColabMcpClient(
            url=stub.url, quota_project="p", token_provider=lambda: "tok", allow_loopback_http=True
        )
        return self.mod.run_bounded_inference(
            client,
            self.PROMPT,
            corpus=corpus,
            purpose=purpose,
            model="stub/model",
            home=self._tmp.name,
            state_file=self.state_file,
        )

    def _ledger_lines(self):
        if not os.path.exists(self.ledger):
            return []
        with open(self.ledger, encoding="utf-8") as fh:
            return fh.read().splitlines()

    def test_salus_without_station_switch_is_refused_before_any_runtime(self):
        self._station(switch=False)
        with StubColabEndpoint() as stub:
            with self.assertRaises(self.mod.ColabEgressRefused):
                self._infer(stub, "salus")
            self.assertEqual(stub.calls, [])
        self.assertEqual(self._ledger_lines(), [])

    def test_salus_with_station_switch_sends_once_ledgers_without_content_and_cleans_up(self):
        self._station(switch=True)
        with StubColabEndpoint() as stub:
            seen = []
            stub.on_first_call = lambda: seen.append(len(self._ledger_lines()))
            report = self._infer(stub, "salus")
            self.assertEqual(stub.received_prompts, [self.PROMPT])
            self.assertEqual(seen, [1], "ledger line must exist before the first call to Colab")
            self.assertEqual(stub.deleted, ["runtimes/stub-1"])
            self.assertEqual(stub.files, {})
        self.assertEqual(report["response"], "STUB-REPLY")
        self.assertEqual(report["files_undeleted"], [])
        self.assertIsNone(report["runtime_cleanup_error"])
        lines = self._ledger_lines()
        self.assertEqual(len(lines), 1)
        entry = json.loads(lines[0])
        self.assertEqual(
            (entry["corpus"], entry["provider"], entry["purpose"], entry["verdict"]),
            ("salus", "google-colab", "inference", "allow+log"),
        )
        self.assertEqual(entry["bytes"], len(self.PROMPT.encode("utf-8")))
        self.assertNotIn("SYNTHETIC", lines[0])
        self.assertNotIn("summarise", lines[0])

    def test_cells_the_matrix_does_not_open_are_refused_in_both_switch_states(self):
        cells = [
            ("salus", "training"),
            ("himmel-code", "fine-tuning"),
            ("luna-personal", "inference"),
            ("no-such-corpus", "inference"),
        ]
        for switch in (False, True):
            self._station(switch=switch)
            for corpus, purpose in cells:
                with self.subTest(switch=switch, corpus=corpus, purpose=purpose):
                    with StubColabEndpoint() as stub:
                        with self.assertRaises(self.mod.ColabEgressRefused):
                            self._infer(stub, corpus, purpose)
                        self.assertEqual(stub.calls, [])
            self.assertEqual(self._ledger_lines(), [])

    def test_inference_only_even_where_the_matrix_opens_another_purpose(self):
        self._station(switch=False)
        with StubColabEndpoint() as stub:
            with self.assertRaises(self.mod.ColabEgressRefused):
                self._infer(stub, "himmel-code", "training")
            self.assertEqual(stub.calls, [])

    def test_corpus_and_purpose_are_required(self):
        with StubColabEndpoint() as stub:
            for corpus, purpose in (("", "inference"), ("salus", ""), (None, "inference")):
                with self.assertRaises(self.mod.ColabEgressRefused):
                    self._infer(stub, corpus, purpose)
            self.assertEqual(stub.calls, [])

    def test_public_corpus_needs_no_switch(self):
        self._station(switch=False)
        with StubColabEndpoint() as stub:
            report = self._infer(stub, "himmel-code")
            self.assertEqual(stub.received_prompts, [self.PROMPT])
        self.assertEqual(report["response"], "STUB-REPLY")
        self.assertEqual(len(self._ledger_lines()), 1)

    def test_evaluator_failure_refuses_without_any_colab_call(self):
        self._station(switch=True)
        with StubColabEndpoint() as stub:
            with mock.patch.object(self.mod.subprocess, "run", side_effect=FileNotFoundError("node")):
                with self.assertRaises(self.mod.ColabEgressRefused):
                    self._infer(stub, "salus")
            self.assertEqual(stub.calls, [])

    def test_ledger_write_failure_refuses_without_any_colab_call(self):
        self._station(switch=True)
        with StubColabEndpoint() as stub:
            with mock.patch.object(self.mod.os, "write", return_value=1):
                with self.assertRaises(self.mod.ColabEgressRefused):
                    self._infer(stub, "salus")
            self.assertEqual(stub.calls, [])

    def test_symlinked_state_dir_refuses_the_ledger(self):
        target = tempfile.mkdtemp(dir=self._tmp.name)
        os.symlink(target, os.path.join(self._tmp.name, ".himmel"))
        with self.assertRaises(self.mod.ColabEgressRefused):
            self.mod._append_egress_ledger(self._tmp.name, {"v": 1})
        self.assertEqual(os.listdir(target), [])

    def test_model_id_with_trailing_newline_is_refused(self):
        with StubColabEndpoint() as stub:
            client = self.mod.ColabMcpClient(
                url=stub.url, quota_project="p", token_provider=lambda: "tok", allow_loopback_http=True
            )
            with self.assertRaises(self.mod.ColabMcpError):
                self.mod.run_bounded_inference(
                    client, self.PROMPT, corpus="himmel-code", purpose="inference", model="stub/model\n"
                )
            self.assertEqual(stub.calls, [])

    def test_files_that_survive_cleanup_are_reported(self):
        self._station(switch=True)
        with StubColabEndpoint(stuck_files=True) as stub, mock.patch("sys.stderr", io.StringIO()) as err:
            report = self._infer(stub, "salus")
            self.assertIn("cleanup incomplete", err.getvalue())
            self.assertEqual(stub.deleted, ["runtimes/stub-1"])
        self.assertEqual(len(report["files_undeleted"]), 2)
        self.assertTrue(all(p.endswith(("prompt.txt", "response.txt")) for p in report["files_undeleted"]))


class ScriptedClient:
    """Fake MCP client: scripted create_runtime results, one inventory, delete and proxy logs."""

    url = "https://colab.example.invalid/mcp"
    quota_project = "proj-a"

    def __init__(self, creates=(), inventory=None, list_error=None, delete_errors=(), conn_info=None):
        self.creates = list(creates)
        self.inventory = [] if inventory is None else inventory
        self.list_error = list_error
        self.delete_errors = list(delete_errors)
        self.conn_info = conn_info
        self.deleted = []
        self.calls = []

    def ensure_initialized(self):
        return None

    def list_tools(self):
        return []

    def call_tool(self, name, arguments=None, on_notification=None):
        self.calls.append(name)
        if name == "create_runtime":
            nxt = self.creates.pop(0)
            if isinstance(nxt, BaseException):
                raise nxt
            return {"content": [{"type": "text", "text": json.dumps(nxt)}]}
        if name == "delete_runtime":
            if self.delete_errors:
                raise self.delete_errors.pop(0)
            self.deleted.append(arguments["name"])
            return {}
        if name == "list_runtimes":
            if self.list_error:
                raise self.list_error
            return {"content": [{"type": "text", "text": json.dumps({"runtimes": self.inventory})}]}
        if name == "get_runtime":
            return {"content": [{"type": "text", "text": json.dumps({"connectionInfo": self.conn_info})}]}
        return {}


class JournalCase(unittest.TestCase):
    def setUp(self):
        self.mod = load_bridge_module()
        self._tmp = tempfile.TemporaryDirectory(prefix="colab-delta.")
        self.addCleanup(self._tmp.cleanup)
        self.state_file = os.path.join(self._tmp.name, "active-runtimes.json")

    def journal(self):
        if not os.path.exists(self.state_file):
            return []
        with open(self.state_file, encoding="utf-8") as fh:
            return json.load(fh)["entries"]

    def write_journal(self, entries):
        with open(self.state_file, "w", encoding="utf-8") as fh:
            json.dump({"entries": entries}, fh)

    def session(self, client, **kwargs):
        kwargs.setdefault("reconcile_on_enter", False)
        kwargs.setdefault("retry_delay_s", 0.01)
        return self.mod.ColabRuntimeSession(client, state_file=self.state_file, **kwargs)

    def enter_fails(self, sess):
        with self.assertRaises(self.mod.ColabMcpError):
            with sess:
                pass


class TestCreateAmbiguity(JournalCase):
    def test_create_timeout_then_failed_precondition_keeps_the_unresolved_row(self):
        client = ScriptedClient(
            creates=[
                self.mod.ColabMcpError("Network error contacting Colab MCP: timed out"),
                self.mod.ColabMcpError("FAILED_PRECONDITION: Precondition check failed."),
            ]
        )
        self.enter_fails(self.session(client))
        self.assertEqual([e["status"] for e in self.journal()], ["create-unresolved"])

    def test_a_clean_precondition_rejection_leaves_no_row(self):
        client = ScriptedClient(creates=[self.mod.ColabMcpError("FAILED_PRECONDITION: Precondition check failed.")])
        self.enter_fails(self.session(client))
        self.assertEqual(self.journal(), [])

    def test_a_signal_during_create_keeps_the_creating_row(self):
        client = ScriptedClient(creates=[SystemExit(143)])
        with self.assertRaises(SystemExit):
            with self.session(client):
                pass
        self.assertEqual([e["status"] for e in self.journal()], ["creating"])

    def test_a_clean_rejection_of_an_earlier_candidate_leaves_no_creating_row(self):
        client = ScriptedClient(
            creates=[self.mod.ColabMcpError("FAILED_PRECONDITION: pool empty"), {"name": "runtimes/rt-2"}],
            inventory=[],
        )
        sess = self.session(client, accelerators=["G4", "T4"])
        with sess:
            self.assertEqual([(e["status"], e["runtime_name"]) for e in self.journal()], [("active", "runtimes/rt-2")])
        self.assertEqual(self.journal(), [])

    def test_an_ambiguous_earlier_candidate_keeps_its_row_when_a_later_one_succeeds(self):
        timeout = self.mod.ColabMcpError("Network error contacting Colab MCP: timed out")
        client = ScriptedClient(creates=[timeout, timeout, {"name": "runtimes/rt-2"}])
        with self.session(client, accelerators=["G4", "T4"]):
            pass
        self.assertEqual([e["status"] for e in self.journal()], ["create-unresolved"])

    def test_create_args_cannot_replace_the_provisioning_request_id(self):
        sess = self.session(
            ScriptedClient(), request_id="req-own", create_args={"requestId": "req-evil", "extra": 1}
        )
        args = sess._build_create_arguments("T4", "req-own")
        self.assertEqual(args["requestId"], "req-own")
        self.assertEqual(args["extra"], 1)


class TestStaleJournalReap(JournalCase):
    DEAD = 99999999

    def _entry(self, pid=None, rid=""):
        return {
            "pid": self.DEAD if pid is None else pid,
            "request_id": "r1",
            "runtime_name": rid,
            "status": "creating",
            "endpoint": ScriptedClient.url,
            "quota_project": ScriptedClient.quota_project,
        }

    def _reconcile(self, client, entries):
        self.write_journal(entries)
        with mock.patch.object(self.mod.sys, "stderr", io.StringIO()):
            return self.session(client).reconcile_orphaned_runtimes()

    def test_dead_entry_without_id_is_reaped_when_the_listing_is_empty(self):
        client = ScriptedClient(inventory=[])
        self.assertEqual(self._reconcile(client, [self._entry()]), [])
        self.assertEqual(client.deleted, [])
        self.assertEqual(self.journal(), [])

    def test_dead_entry_without_id_stays_when_the_listing_is_not_empty(self):
        client = ScriptedClient(inventory=[{"name": "runtimes/rt-x"}])
        self._reconcile(client, [self._entry()])
        self.assertEqual(client.deleted, [])
        self.assertEqual(len(self.journal()), 1)

    def test_dead_entry_without_id_stays_when_the_listing_fails(self):
        client = ScriptedClient(list_error=self.mod.ColabMcpError("list failed"))
        self._reconcile(client, [self._entry()])
        self.assertEqual(len(self.journal()), 1)

    def test_a_live_entry_without_id_is_never_reaped(self):
        client = ScriptedClient(inventory=[])
        self._reconcile(client, [self._entry(pid=os.getpid())])
        self.assertEqual(len(self.journal()), 1)

    def test_a_listed_runtime_keeps_the_idless_entries(self):
        err = self.mod.ColabMcpError("x")
        client = ScriptedClient(inventory=[{"name": "runtimes/rt-a"}], delete_errors=[err] * 4)
        entries = [self._entry(rid="runtimes/rt-a"), dict(self._entry(), request_id="r2")]
        self._reconcile(client, entries)
        self.assertEqual(len(self.journal()), 2)

    def test_entries_from_another_endpoint_or_account_are_not_reaped(self):
        client = ScriptedClient(inventory=[])
        other_url = dict(
            self._entry(rid="runtimes/rt-o"), endpoint="https://other.example.invalid/mcp", quota_project="proj-a"
        )
        other_acct = dict(
            self._entry(rid="runtimes/rt-p"), request_id="r3", endpoint=client.url, quota_project="proj-b"
        )
        mine = dict(self._entry(rid="runtimes/rt-m"), request_id="r4", endpoint=client.url, quota_project="proj-a")
        legacy = {k: v for k, v in self._entry(rid="runtimes/rt-l").items() if k not in ("endpoint", "quota_project")}
        legacy["request_id"] = "r5"
        reclaimed = self._reconcile(client, [other_url, other_acct, mine, legacy])
        self.assertEqual(sorted(reclaimed), ["runtimes/rt-l", "runtimes/rt-m"])
        self.assertEqual(sorted(client.deleted), ["runtimes/rt-l", "runtimes/rt-m"])
        self.assertEqual(sorted(e["runtime_name"] for e in self.journal()), ["runtimes/rt-o", "runtimes/rt-p"])

    def test_new_rows_record_their_endpoint_and_account(self):
        client = ScriptedClient()
        self.session(client)._record_state("creating")
        row = self.journal()[0]
        self.assertEqual((row["endpoint"], row["quota_project"]), (client.url, "proj-a"))


class TestTeardownRetry(JournalCase):
    def test_a_failed_teardown_can_be_retried(self):
        err = self.mod.ColabMcpError("delete failed")
        client = ScriptedClient(inventory=[], delete_errors=[err, err])
        sess = self.session(client)
        sess.runtime_id = "runtimes/rt-1"
        sess._record_state("active", runtime_name="runtimes/rt-1")
        with self.assertRaises(self.mod.ColabMcpError):
            sess.close()
        sess.close()
        self.assertEqual(client.deleted, ["runtimes/rt-1"])
        self.assertEqual(self.journal(), [])

    def test_a_clean_close_stays_idempotent(self):
        client = ScriptedClient(inventory=[])
        sess = self.session(client)
        sess.runtime_id = "runtimes/rt-1"
        sess.close()
        sess.close()
        self.assertEqual(client.deleted, ["runtimes/rt-1"])

    def test_signal_handlers_are_restored_when_startup_reconciliation_fails(self):
        before = signal.getsignal(signal.SIGTERM)
        sess = self.session(ScriptedClient(), reconcile_on_enter=True)
        with mock.patch.object(sess, "reconcile_orphaned_runtimes", side_effect=self.mod.ColabMcpError("boom")):
            self.enter_fails(sess)
        self.assertEqual(signal.getsignal(signal.SIGTERM), before)


class TestJournalPath(JournalCase):
    def test_a_fifo_at_the_journal_path_is_refused_without_blocking(self):
        os.mkfifo(self.state_file)
        outcome = []

        def run():
            try:
                self.mod._load_state_entries(self.state_file)
                outcome.append("returned")
            except self.mod.ColabMcpError:
                outcome.append("refused")

        worker = threading.Thread(target=run, daemon=True)
        worker.start()
        worker.join(3)
        if worker.is_alive():
            fd = os.open(self.state_file, os.O_RDWR | os.O_NONBLOCK)
            worker.join(3)
            os.close(fd)
        self.assertEqual(outcome, ["refused"])

    @unittest.skipIf(os.geteuid() == 0, "root ignores directory permissions")
    def test_an_inaccessible_journal_path_is_unreadable_not_missing(self):
        sub = os.path.join(self._tmp.name, "locked")
        os.mkdir(sub)
        path = os.path.join(sub, "j.json")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write("{}")
        os.chmod(sub, 0)
        self.addCleanup(os.chmod, sub, 0o700)
        with self.assertRaises(self.mod.ColabMcpError):
            self.mod._load_state_entries(path)

    def test_two_corruptions_in_the_same_instant_keep_both_quarantine_files(self):
        with mock.patch.object(self.mod.time, "time_ns", return_value=1), mock.patch.object(
            self.mod.sys, "stderr", io.StringIO()
        ):
            for body in ("{first", "{second"):
                with open(self.state_file, "w", encoding="utf-8") as fh:
                    fh.write(body)
                self.mod._load_state_entries(self.state_file)
        kept = sorted(n for n in os.listdir(self._tmp.name) if ".corrupt" in n)
        self.assertEqual(len(kept), 2, kept)


class _Body:
    def __init__(self, ctype, body):
        self.headers = {"Content-Type": ctype}
        self._body = body

    def __enter__(self):
        return self

    def __exit__(self, *_exc_info):
        return False

    def read(self, n=-1):
        if n is None or n < 0:
            out, self._body = self._body, b""
        else:
            out, self._body = self._body[:n], self._body[n:]
        return out


class _EventStream:
    """SSE byte stream that fails the test if read past its last scripted line."""

    def __init__(self, lines):
        self.headers = {"Content-Type": "text/event-stream"}
        self._lines = list(lines)

    def __enter__(self):
        return self

    def __exit__(self, *_exc_info):
        return False

    def readline(self, *_args):
        if not self._lines:
            raise AssertionError("read past the terminal response")
        return self._lines.pop(0)


class TestTransportBounds(unittest.TestCase):
    def setUp(self):
        _isolate_timeout_env(self)
        self.mod = load_bridge_module()

    def _client(self):
        return self.mod.ColabMcpClient(
            url="https://colab.example.invalid/mcp", quota_project="p", token_provider=lambda: "tok"
        )

    def test_an_unterminated_sse_line_is_bounded(self):
        class Endless:
            def __init__(self):
                self.read = 0

            def readline(self, limit=-1):
                size = 10_000 if limit is None or limit < 0 else limit
                self.read += size
                if self.read > 10_000:
                    raise AssertionError("read past the bound")
                return b"x" * size

        stream = Endless()
        with mock.patch.object(self.mod, "MAX_RESPONSE_BYTES", 100, create=True):
            with self.assertRaises(self.mod.ColabMcpError):
                self.mod.stream_sse_messages(stream)
        self.assertLessEqual(stream.read, 101)

    def test_a_long_sse_event_is_bounded(self):
        stream = io.BytesIO(b"".join(b"data: " + b"y" * 40 + b"\n" for _ in range(10)))
        with mock.patch.object(self.mod, "MAX_RESPONSE_BYTES", 100, create=True):
            with self.assertRaises(self.mod.ColabMcpError):
                self.mod.stream_sse_messages(stream)

    def test_a_json_body_is_bounded(self):
        resp = _Body("application/json", b'{"jsonrpc":"2.0","id":1,"result":"' + b"z" * 500 + b'"}')
        with mock.patch.object(self.mod, "MAX_RESPONSE_BYTES", 100, create=True), mock.patch.object(
            self.mod._NO_REDIRECT_OPENER, "open", return_value=resp
        ):
            with self.assertRaises(self.mod.ColabMcpError):
                self._client().send_raw_payload({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})

    def test_a_post_finishes_when_its_terminal_response_arrives(self):
        done = b'data: {"jsonrpc":"2.0","id":1,"result":{}}\n'
        resp = _EventStream([b'data: {"jsonrpc":"2.0","method":"notifications/progress"}\n', b"\n", done, b"\n"])
        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", return_value=resp):
            msgs = self._client().send_raw_payload({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
        self.assertEqual([m.get("id") for m in msgs], [None, 1])

    def test_an_expired_mcp_session_is_reinitialized_once(self):
        import urllib.error

        seen = []

        def fake_open(req, timeout=None):
            msg = json.loads(req.data)
            sid = req.get_header("Mcp-session-id")
            seen.append((msg.get("method"), sid))
            if msg.get("method") == "tools/call" and sid == "old":
                raise urllib.error.HTTPError(req.full_url, 404, "gone", {}, io.BytesIO(b"session expired"))
            if msg.get("method") == "initialize":
                resp = _Body("application/json", json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {}}).encode())
                resp.headers["Mcp-Session-Id"] = "new"
                return resp
            if "id" not in msg:
                return _Body("application/json", b"")
            return _Body(
                "application/json", json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {"ok": 1}}).encode()
            )

        client = self._client()
        client.session_id, client._initialized = "old", True
        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", side_effect=fake_open):
            res = client.call_tool("list_runtimes", {})
        self.assertEqual(res, {"ok": 1})
        self.assertEqual(
            seen,
            [("tools/call", "old"), ("initialize", None), ("notifications/initialized", "new"), ("tools/call", "new")],
        )

    def test_an_expired_proxy_token_is_refreshed_once_for_download_and_upload(self):
        import urllib.error

        client = ScriptedClient(conn_info={"url": "https://rt.example.invalid", "token": "fresh"})
        sess = self.mod.ColabRuntimeSession(client, state_file="", reconcile_on_enter=False)
        sess.runtime_id = "runtimes/rt-1"
        sess.runtime_info = {"connectionInfo": {"url": "https://rt.example.invalid", "token": "stale"}}
        tokens = []

        def fake_open(req, timeout=None):
            tok = req.get_header("X-colab-runtime-proxy-token")
            tokens.append(tok)
            if tok == "stale":
                raise urllib.error.HTTPError(req.full_url, 401, "expired", {}, io.BytesIO(b"expired"))
            return _Body("application/octet-stream", b"payload")

        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", side_effect=fake_open):
            self.assertEqual(sess.download_bytes("/d/f.bin"), b"payload")
            sess.upload_bytes("/d/f.bin", b"x")
        self.assertEqual(client.calls.count("get_runtime"), 1)
        self.assertEqual(tokens[0], "stale")
        self.assertNotIn("stale", tokens[1:])


class TestJobWiring(unittest.TestCase):
    def setUp(self):
        self.mod = load_bridge_module()
        self.clock = FakeClock()
        self.release = threading.Event()
        self.addCleanup(self.release.set)
        self.started = threading.Event()
        self.notify = []
        self.warnings = []
        self.sess = self.mod.ColabRuntimeSession(ScriptedClient(), state_file="", reconcile_on_enter=False)
        self.sess.runtime_id = "runtimes/rt-1"

        def fake_execute(code, execution_id=None, reattach_retries=3, on_notification=None):
            self.notify.append(on_notification)
            self.started.set()
            self.release.wait(10)
            return {"text": "RESULT"}

        self.sess.execute_code = fake_execute

    def _watch(self, polls_with_output, finish=True, **kwargs):
        polls = iter(range(polls_with_output))

        def sleep(seconds):
            self.started.wait(5)
            self.clock.now += seconds
            if next(polls, None) is not None:
                self.notify[0]({"method": "notifications/progress"})
            elif finish:
                self.release.set()
                time.sleep(0.01)

        return self.sess.execute_code_watched(
            "job", clock=self.clock, sleep=sleep, warn=self.warnings.append, poll_s=60.0, **kwargs
        )

    def test_a_job_past_thirty_minutes_that_shows_output_is_not_killed(self):
        self.assertEqual(self._watch(45), {"text": "RESULT"})
        self.assertGreater(self.clock.now, 1800)
        self.assertTrue(any("progress observed" in w for w in self.warnings), self.warnings)

    def test_a_job_with_no_output_is_killed_after_the_stall_window(self):
        with self.assertRaises(self.mod.ColabJobStalledError):
            self._watch(0, finish=False, stall_abort_s=1800.0)
        self.assertGreaterEqual(self.clock.now, 1800)

    def test_a_hard_cap_kills_even_a_job_that_keeps_producing_output(self):
        with self.assertRaises(self.mod.ColabJobStalledError) as cm:
            self._watch(10_000, hard_cap_s=3600.0)
        self.assertIn("hard cap", str(cm.exception))
        self.assertGreaterEqual(self.clock.now, 3600)

    def test_a_job_error_is_raised_to_the_caller(self):
        def failing(code, execution_id=None, reattach_retries=3, on_notification=None):
            raise self.mod.ColabMcpError("kernel died")

        self.sess.execute_code = failing
        with self.assertRaises(self.mod.ColabMcpError) as cm:
            self.sess.execute_code_watched("job", poll_s=0.01)
        self.assertIn("kernel died", str(cm.exception))

    def test_a_non_finite_hard_cap_is_refused(self):
        for bad in (float("nan"), float("inf"), True):
            with self.subTest(cap=bad), self.assertRaises(ValueError):
                self.mod.watch_job_progress(lambda: (True, 0), hard_cap_s=bad)


class TestJobFileHeartbeat(unittest.TestCase):
    """A silent job is alive while its heartbeat file's mtime moves; real local HTTP, no stubs of the probe."""

    def setUp(self):
        _isolate_timeout_env(self)
        self.mod = load_bridge_module()
        self.mtime = {"value": 1, "exists": True}
        self.paths = []
        parent = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt, *args):
                return

            def do_GET(self):
                parent.paths.append(self.path)
                if parent.mtime.get("garbage"):
                    self.wfile.write(b"not http\r\n\r\n")
                    return
                if not parent.mtime["exists"]:
                    self.send_response(404)
                    self.end_headers()
                    return
                body = json.dumps({"last_modified": f"2026-12-11T00:00:{parent.mtime['value']:02d}Z"}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(body)

        httpd = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        self.addCleanup(lambda: (httpd.shutdown(), httpd.server_close()))
        self.release = threading.Event()
        self.addCleanup(self.release.set)
        self.sess = self.mod.ColabRuntimeSession(ScriptedClient(), state_file="", reconcile_on_enter=False)
        self.sess.runtime_id = "runtimes/rt-1"
        self.sess.runtime_info = {
            "connectionInfo": {"url": f"http://127.0.0.1:{httpd.server_address[1]}/proxy", "token": "t"}
        }
        self.sess.execute_code = lambda code, **kw: (self.release.wait(10), {"text": "RESULT"})[1]

    def _beat(self, until):
        def run():
            while not self.release.is_set() and time.time() < until:
                self.mtime["value"] += 1
                time.sleep(0.05)
            if time.time() >= until:
                self.release.set()

        threading.Thread(target=run, daemon=True).start()

    def test_a_silent_job_whose_heartbeat_file_keeps_moving_is_not_killed(self):
        self._beat(time.time() + 1.5)
        result = self.sess.execute_code_watched(
            "job", heartbeat_path="/job/alive", stall_abort_s=0.5, warn_after_s=60, poll_s=0.05
        )
        self.assertEqual(result, {"text": "RESULT"})
        self.assertTrue(self.paths and all(p == "/proxy/api/contents/job/alive?content=0" for p in self.paths))

    def test_a_silent_job_whose_heartbeat_file_stops_is_killed_within_the_stall_window(self):
        start = time.time()
        with self.assertRaises(self.mod.ColabJobStalledError):
            self.sess.execute_code_watched(
                "job", heartbeat_path="/job/alive", stall_abort_s=0.5, warn_after_s=60, poll_s=0.05
            )
        self.assertLess(time.time() - start, 3)

    def test_a_missing_heartbeat_file_counts_as_no_progress(self):
        self.mtime["exists"] = False
        with self.assertRaises(self.mod.ColabJobStalledError):
            self.sess.execute_code_watched(
                "job", heartbeat_path="/job/alive", stall_abort_s=0.3, warn_after_s=60, poll_s=0.05
            )

    def test_a_probe_that_gets_a_malformed_http_reply_is_no_progress_not_a_crash(self):
        self.mtime["garbage"] = True
        with self.assertRaises(self.mod.ColabJobStalledError):
            self.sess.execute_code_watched(
                "job", heartbeat_path="/job/alive", stall_abort_s=0.3, warn_after_s=60, poll_s=0.05
            )

    def test_streamed_output_still_counts_while_the_heartbeat_probe_fails(self):
        self.mtime["garbage"] = True
        notes = []
        self.sess.execute_code = lambda code, on_notification=None, **kw: (
            notes.append(on_notification),
            [(on_notification({"method": "notifications/progress"}), time.sleep(0.1)) for _ in range(8)],
            {"text": "RESULT"},
        )[2]
        result = self.sess.execute_code_watched(
            "job", heartbeat_path="/job/alive", stall_abort_s=0.35, warn_after_s=60, poll_s=0.05
        )
        self.assertEqual(result, {"text": "RESULT"})

    def test_an_oversized_heartbeat_reply_is_refused_before_parsing(self):
        with mock.patch.object(self.mod, "MAX_RESPONSE_BYTES", 10):
            with self.assertRaises(self.mod.ColabMcpError) as cm:
                self.sess.remote_mtime("/job/alive")
        self.assertIn("exceeds", str(cm.exception))

    def test_without_a_heartbeat_path_no_file_is_probed(self):
        with self.assertRaises(self.mod.ColabJobStalledError):
            self.sess.execute_code_watched("job", stall_abort_s=0.3, warn_after_s=60, poll_s=0.05)
        self.assertEqual(self.paths, [])


class TestBoundedInferenceStall(unittest.TestCase):
    def setUp(self):
        _isolate_timeout_env(self)
        self.mod = load_bridge_module()
        self._tmp = tempfile.TemporaryDirectory(prefix="colab-stall.")
        self.addCleanup(self._tmp.cleanup)

    def test_a_silent_job_is_killed_and_the_runtime_is_still_deleted(self):
        with StubColabEndpoint() as stub:
            stub.hang = threading.Event()
            self.addCleanup(stub.hang.set)
            client = self.mod.ColabMcpClient(
                url=stub.url, quota_project="p", token_provider=lambda: "tok", allow_loopback_http=True
            )
            with mock.patch.object(self.mod.sys, "stderr", io.StringIO()):
                with self.assertRaises(self.mod.ColabInferenceError) as cm:
                    self.mod.run_bounded_inference(
                        client,
                        "SYNTHETIC",
                        corpus="himmel-code",
                        purpose="inference",
                        model="stub/model",
                        home=self._tmp.name,
                        state_file=os.path.join(self._tmp.name, "j.json"),
                        progress_opts={"warn_after_s": 0.1, "stall_abort_s": 0.4, "poll_s": 0.05},
                    )
            self.assertIn("no progress", str(cm.exception))
            self.assertEqual(stub.deleted, ["runtimes/stub-1"])
            self.assertIsNone(cm.exception.report["runtime_cleanup_error"])


class TestRoundOneFindings(JournalCase):
    def test_a_scopeless_entry_without_a_runtime_id_is_not_reaped_by_an_empty_listing(self):
        client = ScriptedClient(inventory=[])
        legacy = {"pid": 99999999, "request_id": "r1", "runtime_name": "", "status": "creating"}
        self.write_journal([legacy])
        with mock.patch.object(self.mod.sys, "stderr", io.StringIO()):
            self.session(client).reconcile_orphaned_runtimes()
        self.assertEqual(len(self.journal()), 1)

    def test_an_expired_token_and_an_expired_mcp_session_are_both_recovered(self):
        import urllib.error

        seen = []

        class Tokens:
            def __init__(self):
                self.n = 0

            def __call__(self):
                self.n += 1
                return f"tok{self.n}"

            invalidated = 0

            def invalidate(self):
                Tokens.invalidated += 1
                self.n += 100

        def fake_open(req, timeout=None):
            msg = json.loads(req.data)
            sid = req.get_header("Mcp-session-id")
            seen.append((msg.get("method"), sid, req.get_header("Authorization")))
            if msg.get("method") == "tools/call" and len([s for s in seen if s[0] == "tools/call"]) == 1:
                raise urllib.error.HTTPError(req.full_url, 401, "expired", {}, io.BytesIO(b"x"))
            if msg.get("method") == "tools/call" and sid == "old":
                raise urllib.error.HTTPError(req.full_url, 404, "gone", {}, io.BytesIO(b"x"))
            if msg.get("method") == "initialize":
                resp = _Body("application/json", json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {}}).encode())
                resp.headers["Mcp-Session-Id"] = "new"
                return resp
            if "id" not in msg:
                return _Body("application/json", b"")
            return _Body(
                "application/json", json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {"ok": 1}}).encode()
            )

        client = self.mod.ColabMcpClient(
            url="https://colab.example.invalid/mcp", quota_project="p", token_provider=Tokens()
        )
        client.session_id, client._initialized = "old", True
        with mock.patch.object(self.mod._NO_REDIRECT_OPENER, "open", side_effect=fake_open):
            self.assertEqual(client.call_tool("list_runtimes", {}), {"ok": 1})
        self.assertEqual(Tokens.invalidated, 1)
        auth = [a for m, _, a in seen if m == "tools/call"]
        self.assertEqual(auth[0], "Bearer tok1")
        self.assertEqual(auth[1], "Bearer tok102")

    def test_a_half_scoped_entry_without_a_runtime_id_is_not_reaped(self):
        client = ScriptedClient(inventory=[])
        half = {"pid": 99999999, "request_id": "r1", "runtime_name": "", "status": "creating",
                "endpoint": client.url, "quota_project": ""}
        self.write_journal([half])
        with mock.patch.object(self.mod.sys, "stderr", io.StringIO()):
            self.session(client).reconcile_orphaned_runtimes()
        self.assertEqual(len(self.journal()), 1)

    def test_an_unknown_progress_option_starts_no_job(self):
        started = []
        sess = self.mod.ColabRuntimeSession(ScriptedClient(), state_file="", reconcile_on_enter=False)
        sess.runtime_id = "runtimes/rt-1"
        sess.execute_code = lambda *a, **k: started.append(1)
        with self.assertRaises(TypeError):
            sess.execute_code_watched("job", stall_abort_sec=5)
        time.sleep(0.05)
        self.assertEqual(started, [])

    def test_invalid_progress_options_start_no_job(self):
        started = []
        sess = self.mod.ColabRuntimeSession(ScriptedClient(), state_file="", reconcile_on_enter=False)
        sess.runtime_id = "runtimes/rt-1"
        sess.execute_code = lambda *a, **k: started.append(1)
        for bad in ({"hard_cap_s": float("nan")}, {"stall_abort_s": float("inf")}):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                sess.execute_code_watched("job", **bad)
        time.sleep(0.05)
        self.assertEqual(started, [])

    def test_an_interrupt_during_the_job_skips_file_cleanup_over_the_busy_kernel(self):
        with tempfile.TemporaryDirectory() as tmp, StubColabEndpoint() as stub:
            client = self.mod.ColabMcpClient(
                url=stub.url, quota_project="p", token_provider=lambda: "tok", allow_loopback_http=True
            )
            with mock.patch.object(
                self.mod.ColabRuntimeSession, "execute_code_watched", side_effect=KeyboardInterrupt
            ), mock.patch.object(self.mod, "_delete_job_files") as cleanup, mock.patch.object(
                self.mod.sys, "stderr", io.StringIO()
            ):
                with self.assertRaises(KeyboardInterrupt):
                    self.mod.run_bounded_inference(
                        client,
                        "SYNTHETIC",
                        corpus="himmel-code",
                        purpose="inference",
                        model="stub/model",
                        home=tmp,
                        state_file=os.path.join(tmp, "j.json"),
                    )
            cleanup.assert_not_called()
            self.assertEqual(stub.deleted, ["runtimes/stub-1"])


class TestRoundTwoHardening(unittest.TestCase):
    def setUp(self):
        _isolate_timeout_env(self)
        self.mod = load_bridge_module()

    def test_an_sse_stream_of_endless_small_events_is_bounded(self):
        event = b'data: {"jsonrpc":"2.0","method":"notifications/progress"}\n'

        class Many:
            headers = {"Content-Type": "text/event-stream"}

            def __init__(self):
                self._lines = [event, b"\n"] * 50

            def readline(self, *_args):
                if not self._lines:
                    raise AssertionError("read past the event bound")
                return self._lines.pop(0)

        with mock.patch.object(self.mod, "MAX_SSE_MESSAGES", 10, create=True):
            with self.assertRaises(self.mod.ColabMcpError):
                self.mod.stream_sse_messages(Many())

    def test_a_proxy_download_is_bounded(self):
        sess = self.mod.ColabRuntimeSession(object(), state_file="", reconcile_on_enter=False)
        sess.runtime_id = "runtimes/rt-1"
        sess.runtime_info = {"connectionInfo": {"url": "https://rt.example.invalid", "token": "t"}}
        resp = _Body("application/octet-stream", b"z" * 500)
        with mock.patch.object(self.mod, "MAX_RESPONSE_BYTES", 100, create=True), mock.patch.object(
            self.mod._NO_REDIRECT_OPENER, "open", return_value=resp
        ):
            with self.assertRaises(self.mod.ColabMcpError):
                sess.download_bytes("/d/f.bin")

    def test_a_stalled_job_worker_is_cancelled_at_its_next_notification(self):
        release = threading.Event()
        self.addCleanup(release.set)
        outcome = []
        sess = self.mod.ColabRuntimeSession(ScriptedClient(), state_file="", reconcile_on_enter=False)
        sess.runtime_id = "runtimes/rt-1"

        def fake_execute(code, execution_id=None, reattach_retries=3, on_notification=None):
            release.wait(10)
            try:
                on_notification({"method": "notifications/progress"})
            except BaseException as exc:
                outcome.append(exc)
                raise
            outcome.append("kept running")

        sess.execute_code = fake_execute
        with self.assertRaises(self.mod.ColabJobStalledError):
            sess.execute_code_watched("job", stall_abort_s=0.2, warn_after_s=0.1, poll_s=0.05)
        release.set()
        deadline = time.time() + 5
        while not outcome and time.time() < deadline:
            time.sleep(0.01)
        self.assertEqual(len(outcome), 1)
        self.assertIsInstance(outcome[0], self.mod.ColabJobStalledError)

    def test_the_bridge_loads_without_fcntl_and_the_journal_lock_says_why(self):
        with mock.patch.dict(sys.modules, {"fcntl": None}):
            mod = load_bridge_module()
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(mod.ColabMcpError):
                with mod._journal_lock(os.path.join(tmp, "j.json")):
                    pass

    def test_raw_stdio_refuses_methods_outside_the_mcp_tool_surface(self):
        class Recorder:
            def __init__(self):
                self.sent = []

            def send_raw_payload(self, payload, on_message=None):
                self.sent.append(payload)
                return []

        client = Recorder()
        msgs = (
            {"jsonrpc": "2.0", "id": 1, "method": "resources/read", "params": {"uri": "file:///x"}},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
        )
        out = io.StringIO()
        self.mod.run_stdio_loop(
            client, stdin=io.StringIO("\n".join(json.dumps(m) for m in msgs) + "\n"), stdout=out, stderr=io.StringIO()
        )
        self.assertEqual([p["method"] for p in client.sent], ["tools/list", "notifications/initialized"])
        first = json.loads(out.getvalue().splitlines()[0])
        self.assertEqual(first["id"], 1)
        self.assertEqual(first["error"]["code"], -32601)

    def test_a_refused_batch_answers_every_request_id_and_a_notification_with_an_id_is_a_request(self):
        class Recorder:
            def __init__(self):
                self.sent = []

            def send_raw_payload(self, payload, on_message=None):
                self.sent.append(payload)
                return []

        client = Recorder()
        batch = [
            {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 2, "method": "resources/read"},
        ]
        fake_notification = {"jsonrpc": "2.0", "id": 3, "method": "notifications/anything"}
        out = io.StringIO()
        stdin = io.StringIO(json.dumps(batch) + "\n" + json.dumps(fake_notification) + "\n")
        self.mod.run_stdio_loop(client, stdin=stdin, stdout=out, stderr=io.StringIO())
        self.assertEqual(client.sent, [])
        answered = sorted(json.loads(ln)["id"] for ln in out.getvalue().splitlines())
        self.assertEqual(answered, [1, 2, 3])


if __name__ == "__main__":
    unittest.main()
