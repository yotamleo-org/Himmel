#!/usr/bin/env python3
"""MCP stdio bridge and runtime session manager for Google Colab MCP."""

import argparse
import base64
import copy
import datetime
import http.client
import json
import os
import re
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from contextlib import contextmanager
from pathlib import Path

try:
    import fcntl
except ImportError:
    fcntl = None

DEFAULT_COLAB_MCP_URL = "https://colaboratory.googleapis.com/mcp"
DEFAULT_PROTOCOL_VERSION = "2025-03-26"
TOKEN_TTL_SECONDS = 2400
MAX_RESPONSE_BYTES = 16 * 1024 * 1024

_OAUTH_TOKEN_RE = re.compile(r"ya29\.[A-Za-z0-9._-]+")
_BEARER_HEADER_RE = re.compile(r"(Authorization\s*:\s*Bearer\s+)\S+", re.IGNORECASE)
_PROXY_HEADER_RE = re.compile(
    r"(X-Colab-Runtime-Proxy-Token\s*:\s*)[A-Za-z0-9._~+/=-]+",
    re.IGNORECASE,
)


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Refuse redirects so the ADC bearer header never follows to another origin."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


_NO_REDIRECT_OPENER = urllib.request.build_opener(_NoRedirect)

_TEXT_TOKEN_RE = re.compile(r'(\\*"token\\*"\s*:\s*\\*")[^"\\]+')


class ColabMcpError(RuntimeError):
    """Base error for Colab MCP transport, protocol, or tool failures."""


class ColabMcpHttpError(ColabMcpError):
    """HTTP-level error returned by the Colab MCP endpoint."""

    def __init__(self, status, message):
        super().__init__(f"HTTP {status}: {message}")
        self.status = status
        self.detail = message


class ColabRuntimeLeakError(ColabMcpError):
    """Raised when runtime teardown cannot confirm zero remaining runtimes."""


class ColabAllocationRejected(ColabMcpError):
    pass


def redact_secrets(text, token=None, extra_tokens=()):
    """Remove OAuth and Colab runtime proxy tokens from error strings and diagnostics."""
    if text is None:
        return ""
    cleaned = str(text)
    if token:
        cleaned = cleaned.replace(str(token), "[REDACTED_TOKEN]")
    for extra in extra_tokens or ():
        if extra:
            cleaned = cleaned.replace(str(extra), "[REDACTED_TOKEN]")
    cleaned = _BEARER_HEADER_RE.sub(r"\1[REDACTED_TOKEN]", cleaned)
    cleaned = _PROXY_HEADER_RE.sub(r"\1[REDACTED_TOKEN]", cleaned)
    cleaned = _OAUTH_TOKEN_RE.sub("[REDACTED_TOKEN]", cleaned)
    cleaned = _TEXT_TOKEN_RE.sub(r"\1[REDACTED_TOKEN]", cleaned)
    return cleaned


def sanitize_runtime_payload(obj):
    """Return a deep copy of runtime metadata with connectionInfo tokens redacted."""
    cloned = copy.deepcopy(obj)

    def _walk(node):
        if isinstance(node, dict):
            cinfo = node.get("connectionInfo")
            if isinstance(cinfo, dict) and "token" in cinfo:
                cinfo["token"] = "[REDACTED_TOKEN]"
            for key, val in node.items():
                if isinstance(val, str):
                    node[key] = _TEXT_TOKEN_RE.sub(r"\1[REDACTED_TOKEN]", val)
                else:
                    _walk(val)
        elif isinstance(node, list):
            for idx, item in enumerate(node):
                if isinstance(item, str):
                    node[idx] = _TEXT_TOKEN_RE.sub(r"\1[REDACTED_TOKEN]", item)
                else:
                    _walk(item)

    _walk(cloned)
    return cloned


def default_state_file():
    """Return path to the local journal tracking active Colab runtimes across runs."""
    override = (os.environ.get("COLAB_RUNTIME_STATE_FILE") or "").strip()
    if override:
        return override
    home = os.path.expanduser("~")
    return os.path.join(home, ".himmel", "state", "colab-active-runtimes.json")

def default_egress_ledger():
    return os.path.join(os.path.expanduser("~"), ".himmel", "state", "colab-egress.jsonl")


def check_egress(corpus, purpose):
    if (corpus, purpose) != ("himmel-code", "inference"):
        raise ColabMcpError("Colab egress refused: public himmel-code inference must be declared")
    evaluator = Path(__file__).resolve().parent.parent / "guardrails" / "egress-matrix-eval.mjs"
    try:
        proc = subprocess.run(
            ["node", "--input-type=module", "-e",
             "const m = await import(process.argv[1]); "
             "console.log(m.evaluateOnStation(m.loadMatrix(), process.argv[2], 'google-colab', process.argv[3]).verdict);",
             evaluator.as_uri(), corpus, purpose],
            capture_output=True, text=True, timeout=10, check=True,
        )
        if proc.stdout.strip() not in ("allow", "allow+log"):
            raise ColabMcpError("Colab egress refused by matrix")
        path = default_egress_ledger()
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        row = {"v": 1, "ts": datetime.datetime.now(datetime.timezone.utc).isoformat(),
               "host": socket.gethostname(), "source": "colab-mcp-stdio", "kind": "egress",
               "corpus": corpus, "provider": "google-colab", "purpose": purpose,
               "tool": "colab-mcp-stdio"}
        fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        with os.fdopen(fd, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(row) + "\n")
    except (OSError, subprocess.SubprocessError):
        raise ColabMcpError("Colab egress refused: matrix or ledger unavailable") from None


@contextmanager
def _journal_lock(state_file):
    if not state_file:
        yield
        return
    if fcntl is None:
        raise ColabMcpError("Managed Colab journal locking is unavailable on this platform")
    os.makedirs(os.path.dirname(os.path.abspath(state_file)), exist_ok=True)
    with open(state_file + ".lock", "a", encoding="utf-8") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def _pid_is_alive(pid):
    if not isinstance(pid, int) or pid <= 0:
        return False
    if pid == os.getpid():
        return True
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


def _load_state_entries(state_file):
    if not state_file or not os.path.isfile(state_file):
        return []
    try:
        with open(state_file, encoding="utf-8") as fh:
            doc = json.load(fh)
        entries = doc.get("entries") if isinstance(doc, dict) else None
        return [e for e in (entries or []) if isinstance(e, dict)]
    except (OSError, ValueError):
        return []


def _save_state_entries(state_file, entries):
    if not state_file:
        return
    parent = os.path.dirname(os.path.abspath(state_file))
    os.makedirs(parent, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix=".colab-rt-", dir=parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump({"entries": entries}, fh, indent=2)
        os.replace(tmp_path, state_file)
    except BaseException:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def resolve_quota_project(explicit_project=None):
    """Resolve GCP quota project from explicit arg, env var, or gcloud config."""
    candidate = (explicit_project or os.environ.get("COLAB_QUOTA_PROJECT") or "").strip()
    if candidate and candidate != "(unset)":
        return candidate
    try:
        proc = subprocess.run(
            ["gcloud", "config", "get-value", "project"],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
    except OSError as exc:
        raise ColabMcpError(f"Unable to execute gcloud to resolve project: {exc}") from exc
    project = (proc.stdout or "").strip()
    if proc.returncode != 0 or not project or project == "(unset)":
        raise ColabMcpError(
            "No GCP quota project configured; set COLAB_QUOTA_PROJECT or gcloud config project"
        )
    return project


class AdcTokenProvider:
    """In-memory short-lived ADC access token provider via gcloud CLI."""

    def __init__(self, ttl_seconds=TOKEN_TTL_SECONDS):
        self._ttl_seconds = ttl_seconds
        self._token = None
        self._expires_at = 0.0
        self._lock = threading.Lock()

    def __repr__(self):
        return "<AdcTokenProvider token=[REDACTED]>"

    def invalidate(self):
        with self._lock:
            self._token = None
            self._expires_at = 0.0

    def __call__(self):
        now = time.monotonic()
        with self._lock:
            if self._token and now < self._expires_at:
                return self._token
            try:
                proc = subprocess.run(
                    ["gcloud", "auth", "application-default", "print-access-token"],
                    capture_output=True,
                    text=True,
                    timeout=20,
                    check=False,
                )
            except OSError as exc:
                raise ColabMcpError(f"Failed to invoke gcloud ADC token helper: {exc}") from exc
            if proc.returncode != 0:
                stderr_safe = redact_secrets((proc.stderr or "").strip())
                raise ColabMcpError(
                    f"gcloud ADC token refresh failed (rc={proc.returncode}): {stderr_safe}"
                )
            tok = (proc.stdout or "").strip()
            if not tok:
                raise ColabMcpError("gcloud ADC token helper returned an empty token")
            self._token = tok
            self._expires_at = now + self._ttl_seconds
            return tok


def parse_sse_messages(raw_text):
    """Parse JSON-RPC messages from an SSE text/event-stream payload."""
    messages = []
    data_lines = []

    def flush_event():
        if not data_lines:
            return
        joined = "\n".join(data_lines).strip()
        data_lines.clear()
        if not joined or joined == "[DONE]":
            return
        parsed = json.loads(joined)
        if isinstance(parsed, list):
            messages.extend(parsed)
        else:
            messages.append(parsed)

    for line in raw_text.splitlines():
        if line == "":
            flush_event()
            continue
        if line.startswith(":"):
            continue
        if line.startswith("data:"):
            val = line[5:]
            if val.startswith(" "):
                val = val[1:]
            data_lines.append(val)
    flush_event()
    return messages


def stream_sse_messages(byte_stream, on_message=None, pending_ids=()):
    """Read an HTTP response byte stream line-by-line as SSE events."""
    messages = []
    data_lines = []
    pending = list(pending_ids)
    stop_on_response = bool(pending)
    received_bytes = 0

    def flush_event():
        if not data_lines:
            return
        joined = "\n".join(data_lines).strip()
        data_lines.clear()
        if not joined or joined == "[DONE]":
            return
        parsed = json.loads(joined)
        batch = parsed if isinstance(parsed, list) else [parsed]
        for item in batch:
            messages.append(item)
            if on_message is not None:
                on_message(item)
            if isinstance(item, dict) and "method" not in item and ("result" in item or "error" in item):
                pending[:] = [rid for rid in pending if rid != item.get("id")]

    while True:
        raw_line = byte_stream.readline(MAX_RESPONSE_BYTES - received_bytes + 1)
        if not raw_line:
            break
        received_bytes += len(raw_line)
        if received_bytes > MAX_RESPONSE_BYTES:
            raise ColabMcpError("Colab SSE response exceeds byte limit")
        line = raw_line.decode("utf-8", errors="replace").rstrip("\r\n")
        if line == "":
            flush_event()
            if stop_on_response and not pending:
                return messages
            continue
        if line.startswith(":"):
            continue
        if line.startswith("data:"):
            val = line[5:]
            if val.startswith(" "):
                val = val[1:]
            data_lines.append(val)
    flush_event()
    return messages


class ColabMcpClient:
    """JSON-RPC 2.0 Streamable HTTP client for Google Colab MCP."""

    def __init__(
        self,
        url=None,
        quota_project=None,
        token_provider=None,
        timeout_s=900,
        allow_loopback_http=False,
        corpus=None,
        purpose=None,
    ):
        self.url = (url or os.environ.get("COLAB_MCP_URL") or DEFAULT_COLAB_MCP_URL).strip()
        try:
            parts = urllib.parse.urlsplit(self.url)
            port = parts.port
        except ValueError:
            raise ColabMcpError("Invalid Colab MCP endpoint URL") from None
        loopback_http = (parts.scheme == "http" and parts.hostname in ("127.0.0.1", "::1", "localhost")
                         and token_provider is not None)
        if parts.scheme != "https" and not (allow_loopback_http and loopback_http):
            raise ColabMcpError("Colab MCP endpoint must use https; refusing to send a bearer in cleartext")
        if parts.username or parts.password or parts.query or parts.fragment:
            raise ColabMcpError("Colab MCP endpoint must not include credentials, query or fragment")
        if not (allow_loopback_http and loopback_http) and (parts.hostname != "colaboratory.googleapis.com" or port not in (None, 443)):
            raise ColabMcpError("Colab MCP endpoint must use the Google Colab origin")
        self.quota_project = resolve_quota_project(quota_project)
        self._token_provider = token_provider or AdcTokenProvider()
        self.timeout_s = float(os.environ.get("COLAB_MCP_TIMEOUT_S", timeout_s))
        self.session_id = None
        self._next_id = 1
        self._id_lock = threading.Lock()
        self._initialized = False
        self.corpus = corpus
        self.purpose = purpose

    def __repr__(self):
        return f"<ColabMcpClient url={self.url!r} quota_project={self.quota_project!r} token=[REDACTED]>"

    def _alloc_id(self):
        with self._id_lock:
            val = self._next_id
            self._next_id += 1
            return val

    def send_raw_payload(self, payload_obj, on_message=None):
        """POST one JSON-RPC object and return a list of decoded JSON-RPC response objects."""
        check_egress(self.corpus, self.purpose)
        encoded = json.dumps(payload_obj, separators=(",", ":")).encode("utf-8")
        for attempt in range(2):
            token = self._token_provider()
            headers = {
                "Authorization": f"Bearer {token}",
                "X-Goog-User-Project": self.quota_project,
                "Content-Type": "application/json",
                "Accept": "application/json, text/event-stream",
            }
            if self.session_id:
                headers["Mcp-Session-Id"] = self.session_id
            req = urllib.request.Request(self.url, data=encoded, headers=headers, method="POST")
            try:
                with _NO_REDIRECT_OPENER.open(req, timeout=self.timeout_s) as resp:
                    sid = resp.headers.get("Mcp-Session-Id") or resp.headers.get("mcp-session-id")
                    if sid:
                        self.session_id = sid.strip()
                    ctype = (resp.headers.get("Content-Type") or "").lower()
                    if "text/event-stream" in ctype:
                        requests = payload_obj if isinstance(payload_obj, list) else [payload_obj]
                        ids = [r["id"] for r in requests if isinstance(r, dict) and "id" in r]
                        return stream_sse_messages(resp, on_message=on_message, pending_ids=ids)
                    raw = resp.read(MAX_RESPONSE_BYTES + 1)
                    if len(raw) > MAX_RESPONSE_BYTES:
                        raise ColabMcpError("Colab JSON response exceeds byte limit")
                    raw_body = raw.decode("utf-8", errors="replace").strip()
                    if not raw_body:
                        return []
                    parsed = json.loads(raw_body)
                    msgs = parsed if isinstance(parsed, list) else [parsed]
                    if on_message is not None:
                        for item in msgs:
                            on_message(item)
                    return msgs
            except urllib.error.HTTPError as exc:
                err_body = ""
                try:
                    err_body = exc.read(16384).decode("utf-8", errors="replace")
                except (OSError, http.client.HTTPException):
                    err_body = ""
                finally:
                    try:
                        exc.close()
                    except OSError:
                        pass
                if exc.code == 401 and attempt == 0 and hasattr(self._token_provider, "invalidate"):
                    self._token_provider.invalidate()
                    continue
                if exc.code == 404 and self.session_id:
                    self.session_id = None
                    self._initialized = False
                safe_detail = redact_secrets(err_body or exc.reason, token=token)
                raise ColabMcpHttpError(exc.code, safe_detail) from None
            except urllib.error.URLError as exc:
                safe_reason = redact_secrets(exc.reason, token=token)
                raise ColabMcpError(f"Network error contacting Colab MCP: {safe_reason}") from None
            except (OSError, http.client.HTTPException):
                raise ColabMcpError("UNAVAILABLE: Colab MCP transport interrupted") from None
            except ValueError as exc:
                safe_parse = redact_secrets(exc, token=token)
                raise ColabMcpError(f"Invalid JSON from Colab MCP: {safe_parse}") from None
        raise ColabMcpError("Authentication retry exhausted")

    def request(self, method, params=None, req_id=None, on_notification=None):
        """Send a JSON-RPC request and return the matching response dict."""
        actual_id = self._alloc_id() if req_id is None else req_id
        payload = {"jsonrpc": "2.0", "id": actual_id, "method": method}
        if params is not None:
            payload["params"] = params

        def handle_msg(msg):
            if on_notification is not None and isinstance(msg, dict) and "id" not in msg:
                on_notification(msg)

        msgs = self.send_raw_payload(payload, on_message=handle_msg)
        chosen = None
        for msg in msgs:
            if isinstance(msg, dict) and msg.get("id") == actual_id:
                chosen = msg
        if chosen is None:
            raise ColabMcpError(
                f"DEADLINE_EXCEEDED: stream closed without terminal JSON-RPC response for {method!r}"
            )
        if "error" in chosen:
            err_str = redact_secrets(json.dumps(chosen["error"]))
            raise ColabMcpError(f"RPC error in {method}: {err_str}")
        return chosen

    def notify(self, method, params=None):
        """Send a JSON-RPC notification without an id."""
        payload = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            payload["params"] = params
        self.send_raw_payload(payload)

    def ensure_initialized(self):
        """Perform the MCP initialize handshake once per client."""
        if self._initialized:
            return
        self.request(
            "initialize",
            {
                "protocolVersion": DEFAULT_PROTOCOL_VERSION,
                "capabilities": {},
                "clientInfo": {"name": "colab-mcp-stdio", "version": "1.0.0"},
            },
        )
        self.notify("notifications/initialized")
        self._initialized = True

    def list_tools(self):
        """Return the list of tool definitions exposed by the Colab MCP server."""
        self.ensure_initialized()
        resp = self.request("tools/list", {})
        return (resp.get("result") or {}).get("tools") or []

    def call_tool(self, name, arguments=None, on_notification=None):
        """Invoke an MCP tool by name and return its result dictionary."""
        self.ensure_initialized()
        resp = self.request(
            "tools/call",
            {"name": name, "arguments": arguments or {}},
            on_notification=on_notification,
        )
        res = resp.get("result") or {}
        if res.get("isError"):
            structured = res.get("structuredContent")
            if (name == "create_runtime" and res["isError"] is True
                    and isinstance(structured, dict) and structured.get("status") == "FAILED_PRECONDITION"):
                raise ColabAllocationRejected("Colab create_runtime definitively rejected the allocation")
            err_txt = extract_text_content(res)
            raise ColabMcpError(f"Tool {name} reported error: {redact_secrets(err_txt)}")
        return res


def extract_text_content(tool_result):
    """Extract concatenated text blocks from an MCP tools/call result."""
    if not isinstance(tool_result, dict):
        return str(tool_result)
    parts = []
    for item in tool_result.get("content") or []:
        if isinstance(item, dict) and item.get("type") == "text":
            parts.append(str(item.get("text") or ""))
    if parts:
        return "\n".join(parts)
    if "structuredContent" in tool_result:
        return json.dumps(tool_result["structuredContent"])
    return json.dumps(tool_result)


def extract_json_content(tool_result):
    """Parse structured JSON returned inside an MCP tool result."""
    if isinstance(tool_result, dict):
        for sc_key in ("structuredContent", "structured_content"):
            if isinstance(tool_result.get(sc_key), dict):
                return tool_result[sc_key]
    txt = extract_text_content(tool_result).strip()
    if not txt:
        return {}
    try:
        return json.loads(txt)
    except ValueError:
        return {"raw_text": txt}


def extract_runtime_records(parsed_obj):
    """Normalize list_runtimes responses into a list of runtime dicts."""
    if isinstance(parsed_obj, list):
        return [r for r in parsed_obj if isinstance(r, dict)]
    if not isinstance(parsed_obj, dict):
        return []
    for key in ("runtimes", "items", "instances", "sessions", "endpoints"):
        val = parsed_obj.get(key)
        if isinstance(val, list):
            return [r for r in val if isinstance(r, dict)]
    if any(k in parsed_obj for k in ("name", "runtimeId", "runtime_id", "endpoint", "id")):
        return [parsed_obj]
    return []


def extract_runtime_identifier(record):
    """Extract the primary identifier from a runtime record dictionary."""
    if not isinstance(record, dict):
        return None
    for key in ("name", "runtimeId", "runtime_id", "endpoint", "id"):
        val = record.get(key)
        if isinstance(val, str) and val.strip():
            return val.strip()
    return None


def _normalize_variant(variant, accelerator):
    if not variant:
        return "VARIANT_CPU" if (accelerator or "").upper() in ("", "NONE", "CPU") else "VARIANT_GPU"
    up = str(variant).upper()
    if up.startswith("VARIANT_"):
        return up
    return f"VARIANT_{up}"


def _normalize_shape(shape):
    if not shape:
        return "SHAPE_STANDARD"
    up = str(shape).upper()
    if up.startswith("SHAPE_"):
        return up
    return f"SHAPE_{up}"


def _normalize_runtime_resource_name(rid):
    if not rid:
        return rid
    s = str(rid).strip()
    if s.startswith("runtimes/"):
        return s
    return f"runtimes/{s}"


class ColabRuntimeSession:
    """Context manager that provisions a Colab runtime, reconciles orphans, and guarantees teardown."""

    def __init__(
        self,
        client,
        accelerator="T4",
        accelerators=None,
        variant="VARIANT_GPU",
        shape="SHAPE_STANDARD",
        request_id=None,
        create_args=None,
        id_param_name=None,
        create_retries=2,
        retry_delay_s=2.0,
        verify_zero_active=True,
        state_file=None,
        reconcile_on_enter=True,
    ):
        self.client = client
        if accelerators:
            self.accelerators = [str(a) for a in accelerators]
        else:
            self.accelerators = [str(accelerator or "T4")]
        self.accelerator = self.accelerators[0]
        self.variant = variant
        self.shape = shape
        self.request_id = request_id or str(uuid.uuid4())
        self.extra_create_args = dict(create_args or {})
        self.id_param_name = id_param_name
        self.create_retries = max(1, int(create_retries))
        self.retry_delay_s = float(retry_delay_s)
        self.verify_zero_active = bool(verify_zero_active)
        self.state_file = default_state_file() if state_file is None else state_file
        if self.state_file and fcntl is None:
            raise ColabMcpError("Managed Colab journal locking is unavailable on this platform")
        self.reconcile_on_enter = bool(reconcile_on_enter)
        self.runtime_id = None
        self.runtime_info = None
        self.kernel_session = None
        self._closed = False
        self._create_unresolved = False
        self._prev_signals = {}
        self._tool_schemas = {}

    def _discover_tool_schemas(self):
        try:
            tools = self.client.list_tools()
        except ColabMcpError:
            tools = []
        for tool in tools:
            if isinstance(tool, dict) and tool.get("name"):
                self._tool_schemas[tool["name"]] = (
                    (tool.get("inputSchema") or {}).get("properties") or {}
                )

    def _build_create_arguments(self, accel, req_id):
        props = self._tool_schemas.get("create_runtime") or {}
        if "runtime" in props or not props:
            args = {
                "requestId": req_id,
                "runtime": {
                    "runtimeSpec": {
                        "variant": _normalize_variant(self.variant, accel),
                        "accelerator": accel,
                        "shape": _normalize_shape(self.shape),
                    }
                },
            }
        else:
            args = {"requestId": req_id, "accelerator": accel}
        args.update(self.extra_create_args)
        args["requestId"] = req_id
        return args

    def _build_delete_arguments(self, runtime_id):
        props = self._tool_schemas.get("delete_runtime") or {}
        if self.id_param_name:
            return {self.id_param_name: runtime_id}
        if "name" in props or not props:
            args = {"name": _normalize_runtime_resource_name(runtime_id)}
            if "allowMissing" in props or not props:
                args["allowMissing"] = True
            return args
        for candidate in ("runtimeId", "runtime_id", "endpoint", "id"):
            if candidate in props:
                return {candidate: runtime_id}
        return {"name": _normalize_runtime_resource_name(runtime_id), "allowMissing": True}

    def _record_state(self, status, runtime_name=None):
        if not self.state_file:
            return
        with _journal_lock(self.state_file):
            self._record_state_locked(status, runtime_name)

    def _record_state_locked(self, status, runtime_name):
        scope = self._journal_scope()
        entries = [
            e
            for e in _load_state_entries(self.state_file)
            if not (
                e.get("request_id") == self.request_id
                and all(e.get(key) == scope.get(key) for key in ("endpoint", "quota_project"))
            )
        ]
        if status != "deleted":
            entries.append(
                {
                    "pid": os.getpid(),
                    "request_id": self.request_id,
                    "runtime_name": runtime_name or self.runtime_id or "",
                    "accelerator": self.accelerator,
                    "status": status,
                    **scope,
                    "updated_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                }
            )
        _save_state_entries(self.state_file, entries)

    def _journal_scope(self):
        if isinstance(self.client, ColabMcpClient):
            return {"endpoint": self.client.url, "quota_project": self.client.quota_project}
        return {}

    def reconcile_orphaned_runtimes(self):
        """Delete runtimes left behind by crashed or interrupted prior runs."""
        if not self.state_file:
            return []
        with _journal_lock(self.state_file):
            return self._reconcile_locked()

    def _reconcile_locked(self):
        entries = _load_state_entries(self.state_file)
        if not entries:
            return []
        still_live = []
        dead_entries = []
        for entry in entries:
            if _pid_is_alive(entry.get("pid")):
                still_live.append(entry)
            else:
                dead_entries.append(entry)
        if not dead_entries:
            return []

        reclaimed = []
        kept = list(still_live)
        scope = self._journal_scope()
        for entry in dead_entries:
            if any(entry.get(key) and entry[key] != value for key, value in scope.items()):
                kept.append(entry)
                continue
            rname = entry.get("runtime_name")
            if rname and any(not entry.get(key) for key in scope):
                kept.append(entry)
                sys.stderr.write("colab-mcp-stdio: named orphan lacks endpoint/project scope; kept for manual recovery\n")
                continue
            if not rname:
                sys.stderr.write(
                    "colab-mcp-stdio: dead journal entry "
                    f"request_id={entry.get('request_id')!r} pid={entry.get('pid')!r} has no runtime id; "
                    "not reaped, check the Colab account by hand\n"
                )
                kept.append(entry)
                continue
            try:
                self.client.call_tool("delete_runtime", self._build_delete_arguments(rname))
                remaining = self.list_runtimes()
                if any(_normalize_runtime_resource_name(extract_runtime_identifier(r)) ==
                       _normalize_runtime_resource_name(rname) for r in remaining):
                    kept.append(entry)
                else:
                    reclaimed.append(rname)
            except ColabMcpError:
                kept.append(entry)

        _save_state_entries(self.state_file, kept)
        return reclaimed

    def _install_signal_handlers(self):
        if threading.current_thread() is not threading.main_thread():
            return

        def _handle_sig(signum, _frame):
            if not self._closed:
                raise SystemExit(128 + signum)

        for sig in (signal.SIGINT, signal.SIGTERM):
            try:
                self._prev_signals[sig] = signal.getsignal(sig)
                signal.signal(sig, _handle_sig)
            except (OSError, ValueError):
                continue

    def _restore_signal_handlers(self):
        for sig, prev in self._prev_signals.items():
            try:
                signal.signal(sig, prev)
            except (OSError, ValueError):
                continue
        self._prev_signals.clear()

    def __enter__(self):
        self.client.ensure_initialized()
        self._discover_tool_schemas()
        last_err = None
        try:
            self._install_signal_handlers()
            if self.reconcile_on_enter:
                self.reconcile_orphaned_runtimes()
            for idx, accel in enumerate(self.accelerators):
                self.accelerator = accel
                spec_req_id = self.request_id if idx == 0 else str(uuid.uuid4())
                if idx > 0:
                    self.request_id = spec_req_id
                self._record_state("creating")
                self._create_unresolved = True
                ambiguous_attempt = False
                create_args = self._build_create_arguments(accel, spec_req_id)
                for attempt in range(self.create_retries):
                    try:
                        res = self.client.call_tool("create_runtime", create_args)
                        info = extract_json_content(res)
                        self.runtime_info = info
                        rid = extract_runtime_identifier(info)
                        if not rid:
                            recs = extract_runtime_records(info)
                            if recs:
                                rid = extract_runtime_identifier(recs[0])
                        if not rid:
                            self._create_unresolved = True
                            self._record_state("create-unresolved")
                            raise ColabMcpError("create_runtime returned no runtime identifier")
                        self.runtime_id = rid
                        self._create_unresolved = False
                        self._record_state("active", runtime_name=rid)
                        return self
                    except ColabMcpError as exc:
                        last_err = exc
                        if isinstance(exc, ColabAllocationRejected):
                            if not ambiguous_attempt:
                                self._record_state("deleted")
                                self._create_unresolved = False
                            else:
                                raise
                            break
                        ambiguous_attempt = True
                        self._create_unresolved = True
                        self._record_state("create-unresolved")
                        if attempt + 1 < self.create_retries:
                            time.sleep(self.retry_delay_s)
                if self._create_unresolved:
                    raise last_err
            raise last_err
        except BaseException:
            self.close()
            raise

    def ensure_kernel_session(self, session_id="main"):
        """Open or reuse a stateful Jupyter kernel session on the active runtime."""
        if self.kernel_session:
            return self.kernel_session
        if not self.runtime_id:
            raise ColabMcpError("Cannot create_session without an active runtime_id")
        rname = _normalize_runtime_resource_name(self.runtime_id)
        if "create_session" in self._tool_schemas:
            res = self.client.call_tool(
                "create_session",
                {"parent": rname, "sessionId": session_id},
            )
            info = extract_json_content(res)
            sname = info.get("name")
            if sname:
                self.kernel_session = sname
                return self.kernel_session
        return None

    def execute_code(self, code, execution_id=None, reattach_retries=3, on_notification=None):
        """Execute Python code in the runtime's kernel session with automatic DEADLINE_EXCEEDED reattach."""
        if not self.runtime_id:
            raise ColabMcpError("Cannot execute_code without an active runtime_id")
        props = self._tool_schemas.get("execute_code") or {}
        exec_uuid = execution_id or str(uuid.uuid4())
        args = {"code": code}
        if "session" in props or "runtime" in props:
            sname = self.ensure_kernel_session()
            if sname:
                args["session"] = sname
                args["executionId"] = exec_uuid
            else:
                args["runtime"] = _normalize_runtime_resource_name(self.runtime_id)
        else:
            args["runtimeId"] = self.runtime_id

        for attempt in range(max(1, int(reattach_retries))):
            try:
                res = self.client.call_tool("execute_code", args, on_notification=on_notification)
                parsed = extract_json_content(res)
                if isinstance(parsed, dict) and parsed.get("session") and not self.kernel_session:
                    self.kernel_session = parsed["session"]
                return res
            except ColabMcpError as exc:
                msg = str(exc)
                transient_http = isinstance(exc, ColabMcpHttpError) and exc.status in (502, 503, 504)
                if (
                    (transient_http or "DEADLINE_EXCEEDED" in msg or "UNAVAILABLE" in msg)
                    and "session" in args
                    and attempt + 1 < reattach_retries
                ):
                    time.sleep(2.0 if transient_http else 1.0)
                    continue
                raise
        raise ColabMcpError("execute_code retries exhausted")

    def refresh_connection_info(self):
        """Fetch fresh runtime connectionInfo (proxy URL and token) in memory."""
        if not self.runtime_id:
            raise ColabMcpError("No active runtime_id for get_runtime")
        res = self.client.call_tool(
            "get_runtime",
            {"name": _normalize_runtime_resource_name(self.runtime_id)},
        )
        self.runtime_info = extract_json_content(res)
        return self.runtime_info.get("connectionInfo") or {}

    def _get_proxy_connection(self):
        check_egress(self.client.corpus, self.client.purpose)
        cinfo = (self.runtime_info or {}).get("connectionInfo") or {}
        expires = cinfo.get("expireTime")
        expiring = False
        if expires:
            try:
                expiring = datetime.datetime.fromisoformat(expires.replace("Z", "+00:00")) <= (
                    datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=60))
            except (ValueError, TypeError, AttributeError):
                expiring = True
        if not cinfo.get("url") or not cinfo.get("token") or expiring:
            cinfo = self.refresh_connection_info()
        if not cinfo.get("url") or not cinfo.get("token"):
            raise ColabMcpError("Runtime connectionInfo missing url or proxy token")
        if urllib.parse.urlsplit(cinfo["url"]).scheme != "https":
            raise ColabMcpError("Runtime proxy must use https")
        return cinfo["url"].rstrip("/"), cinfo["token"]

    def upload_bytes(self, remote_rel_path, data_bytes, timeout_s=300):
        """Upload bytes to /<remote_rel_path> on the Colab runtime via Jupyter Contents REST API."""
        rel = urllib.parse.quote(remote_rel_path.lstrip("/"), safe="/")
        base_url, proxy_tok = self._get_proxy_connection()
        parts = rel.split("/")
        for depth in range(1, len(parts)):
            dir_rel = "/".join(parts[:depth])
            dir_req = urllib.request.Request(
                f"{base_url}/api/contents/{dir_rel}",
                data=json.dumps({"type": "directory"}).encode("utf-8"),
                headers={
                    "X-Colab-Runtime-Proxy-Token": proxy_tok,
                    "Content-Type": "application/json",
                },
                method="PUT",
            )
            try:
                with _NO_REDIRECT_OPENER.open(dir_req, timeout=60) as resp:
                    resp.read()
            except urllib.error.HTTPError as exc:
                exc.close()

        chunk_size = 20 * 1024 * 1024
        if len(data_bytes) <= chunk_size:
            body = {
                "type": "file",
                "format": "base64",
                "content": base64.b64encode(data_bytes).decode("ascii"),
            }
            req = urllib.request.Request(
                f"{base_url}/api/contents/{rel}",
                data=json.dumps(body).encode("utf-8"),
                headers={
                    "X-Colab-Runtime-Proxy-Token": proxy_tok,
                    "Content-Type": "application/json",
                },
                method="PUT",
            )
            try:
                with _NO_REDIRECT_OPENER.open(req, timeout=timeout_s) as resp:
                    resp.read()
            except urllib.error.HTTPError as exc:
                detail = ""
                try:
                    detail = exc.read(4096).decode("utf-8", errors="replace")
                finally:
                    exc.close()
                raise ColabMcpHttpError(
                    exc.code, redact_secrets(detail, extra_tokens=(proxy_tok,))
                ) from None
            return

        total_chunks = (len(data_bytes) + chunk_size - 1) // chunk_size
        for idx in range(total_chunks):
            piece = data_bytes[idx * chunk_size : (idx + 1) * chunk_size]
            chunk_num = -1 if (idx + 1 == total_chunks) else (idx + 1)
            body = {
                "type": "file",
                "format": "base64",
                "chunk": chunk_num,
                "content": base64.b64encode(piece).decode("ascii"),
            }
            req = urllib.request.Request(
                f"{base_url}/api/contents/{rel}",
                data=json.dumps(body).encode("utf-8"),
                headers={
                    "X-Colab-Runtime-Proxy-Token": proxy_tok,
                    "Content-Type": "application/json",
                },
                method="PUT",
            )
            try:
                with _NO_REDIRECT_OPENER.open(req, timeout=timeout_s) as resp:
                    resp.read()
            except urllib.error.HTTPError as exc:
                detail = ""
                try:
                    detail = exc.read(4096).decode("utf-8", errors="replace")
                finally:
                    exc.close()
                raise ColabMcpHttpError(
                    exc.code, redact_secrets(detail, extra_tokens=(proxy_tok,))
                ) from None

    def download_bytes(self, remote_rel_path, timeout_s=600):
        """Download raw bytes from /<remote_rel_path> on the Colab runtime."""
        rel = urllib.parse.quote(remote_rel_path.lstrip("/"), safe="/")
        base_url, proxy_tok = self._get_proxy_connection()
        req = urllib.request.Request(
            f"{base_url}/files/{rel}",
            headers={"X-Colab-Runtime-Proxy-Token": proxy_tok},
            method="GET",
        )
        try:
            with _NO_REDIRECT_OPENER.open(req, timeout=timeout_s) as resp:
                return b"".join(iter(lambda: resp.read(1024 * 1024), b""))
        except urllib.error.HTTPError as exc:
            detail = ""
            try:
                detail = exc.read(4096).decode("utf-8", errors="replace")
            finally:
                exc.close()
            raise ColabMcpHttpError(
                exc.code, redact_secrets(detail, extra_tokens=(proxy_tok,))
            ) from None

    def list_runtimes(self):
        """Return active runtime records reported by list_runtimes."""
        res = self.client.call_tool("list_runtimes", {})
        parsed = extract_json_content(res)
        if isinstance(parsed, dict):
            for key in ("runtimes", "items", "instances", "sessions", "endpoints"):
                if key in parsed:
                    parsed = parsed[key]
                    break
        if not isinstance(parsed, list):
            raise ColabMcpError("list_runtimes returned an unrecognized inventory payload")
        records = extract_runtime_records(parsed)
        if len(records) != len(parsed) or any(not extract_runtime_identifier(r) for r in records):
            raise ColabMcpError("list_runtimes returned a runtime record without an identifier")
        return records

    def close(self):
        """Idempotently delete the active runtime, reconcile state, and verify zero runtimes remain."""
        if self._closed:
            return
        self._closed = True
        own_verified = False
        teardown_err = None
        try:
            targets = [self.runtime_id] if self.runtime_id else []

            for rid in targets:
                del_args = self._build_delete_arguments(rid)
                for attempt in range(2):
                    try:
                        self.client.call_tool("delete_runtime", del_args)
                        break
                    except ColabMcpError as exc:
                        if attempt == 1:
                            teardown_err = exc
                        else:
                            time.sleep(max(0.01, min(1.0, self.retry_delay_s)))

            foreign_err = None
            if targets:
                remaining = self.list_runtimes()
                remaining_ids = [x for x in (extract_runtime_identifier(r) for r in remaining) if x]
                own_name = _normalize_runtime_resource_name(self.runtime_id)
                if any(_normalize_runtime_resource_name(x) == own_name for x in remaining_ids):
                    raise ColabRuntimeLeakError(
                        f"Colab runtime {self.runtime_id} still active after delete_runtime"
                    )
                if self.verify_zero_active and remaining_ids:
                    foreign_err = ColabRuntimeLeakError(
                        "Colab runtimes this lane did not create remain active and were NOT deleted: "
                        + ", ".join(remaining_ids)
                    )
            if not self._create_unresolved:
                self._record_state("deleted")
            own_verified = True
            if foreign_err is not None:
                raise foreign_err
            if teardown_err is not None:
                raise teardown_err
        finally:
            self._closed = own_verified
            self._restore_signal_handlers()

    def __exit__(self, exc_type, exc, tb):
        try:
            self.close()
        except ColabMcpError as cleanup_error:
            if exc is None:
                raise
            sys.stderr.write("colab-mcp-stdio: runtime cleanup incomplete: "
                             + redact_secrets(cleanup_error) + "\n")


def run_stdio_loop(client, stdin=None, stdout=None, stderr=None):
    """Bridge newline-delimited MCP JSON-RPC stdio traffic to Colab HTTP/SSE MCP."""
    in_stream = stdin if stdin is not None else sys.stdin
    out_stream = stdout if stdout is not None else sys.stdout
    err_stream = stderr if stderr is not None else sys.stderr

    def emit(obj):
        out_stream.write(json.dumps(sanitize_runtime_payload(obj), separators=(",", ":")) + "\n")
        out_stream.flush()

    for raw_line in in_stream:
        line = raw_line.strip()
        if not line:
            continue
        try:
            req_obj = json.loads(line)
        except ValueError as exc:
            err_stream.write(f"colab-mcp-stdio: malformed JSON input: {redact_secrets(exc)}\n")
            err_stream.flush()
            continue

        req_id = req_obj.get("id") if isinstance(req_obj, dict) else None
        answered = []

        def emit_tracked(obj, _rid=req_id, _answered=answered):
            if isinstance(obj, dict) and _rid is not None and obj.get("id") == _rid and "method" not in obj:
                if "result" not in obj and "error" not in obj:
                    return
                _answered.append(True)
            emit(obj)

        try:
            client.send_raw_payload(req_obj, on_message=emit_tracked)
            if req_id is not None and not answered:
                emit(
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32603, "message": "stream ended without a response for this request"},
                    }
                )
        except ColabMcpHttpError as exc:
            safe_msg = redact_secrets(exc)
            err_stream.write(f"colab-mcp-stdio: {safe_msg}\n")
            err_stream.flush()
            if req_id is not None and not answered:
                emit(
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32000, "message": safe_msg},
                    }
                )
        except ColabMcpError as exc:
            safe_msg = redact_secrets(exc)
            err_stream.write(f"colab-mcp-stdio: {safe_msg}\n")
            err_stream.flush()
            if req_id is not None and not answered:
                emit(
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32603, "message": safe_msg},
                    }
                )
    return 0


def delete_all_runtimes(client, state_file=None):
    """Delete all active account runtimes and clear matching scoped journal entries."""
    session = ColabRuntimeSession(client, state_file=state_file, reconcile_on_enter=False)
    client.ensure_initialized()
    session._discover_tool_schemas()
    active = session.list_runtimes()
    deleted = []
    for rec in active:
        rid = extract_runtime_identifier(rec)
        if rid:
            client.call_tool("delete_runtime", session._build_delete_arguments(rid))
            deleted.append(rid)
    remaining = session.list_runtimes()
    if remaining:
        raise ColabRuntimeLeakError(f"Failed to clear all runtimes; {len(remaining)} still active")
    if session.state_file:
        with _journal_lock(session.state_file):
            entries = _load_state_entries(session.state_file)
            scope = session._journal_scope()
            deleted_names = {_normalize_runtime_resource_name(rid) for rid in deleted}
            _save_state_entries(session.state_file, [
                e for e in entries if not (
                    scope and all(e.get(key) == value for key, value in scope.items())
                    and e.get("runtime_name")
                    and _normalize_runtime_resource_name(e["runtime_name"]) in deleted_names
                )
            ])
    return {"deleted": deleted, "active_remaining": 0}


def main(argv=None):
    parser = argparse.ArgumentParser(description="Google Colab MCP stdio bridge and runtime helper.")
    parser.add_argument("--url", default=None, help="Override HTTPS path on the Google Colab MCP origin.")
    parser.add_argument("--corpus", required=True, help="Declared data corpus (public himmel-code only).")
    parser.add_argument("--purpose", required=True, help="Declared egress purpose (inference only).")
    parser.add_argument("--quota-project", default=None, help="Override GCP quota project ID.")
    parser.add_argument("--timeout", type=float, default=900.0, help="HTTP request timeout in seconds.")
    parser.add_argument("--stdio", action="store_true", help="Run JSON-RPC stdio bridge (default mode).")
    parser.add_argument("--list-tools", action="store_true", help="Print remote MCP tools as JSON and exit.")
    parser.add_argument("--list-specs", action="store_true", help="Print eligible Colab runtime specs as JSON.")
    parser.add_argument("--list-runtimes", action="store_true", help="Print active Colab runtimes as JSON and exit.")
    parser.add_argument(
        "--delete-all-runtimes",
        action="store_true",
        help="Delete every active Colab runtime and verify zero remain.",
    )
    args = parser.parse_args(argv)

    try:
        client = ColabMcpClient(
            url=args.url,
            quota_project=args.quota_project,
            timeout_s=args.timeout,
            corpus=args.corpus,
            purpose=args.purpose,
        )
        if args.list_tools:
            print(json.dumps(client.list_tools(), indent=2))
            return 0
        if args.list_specs:
            client.ensure_initialized()
            res = client.call_tool("list_runtime_specs", {})
            print(json.dumps(sanitize_runtime_payload(extract_json_content(res)), indent=2))
            return 0
        if args.list_runtimes:
            client.ensure_initialized()
            res = client.call_tool("list_runtimes", {})
            print(json.dumps(sanitize_runtime_payload(extract_json_content(res)), indent=2))
            return 0
        if args.delete_all_runtimes:
            print(json.dumps(delete_all_runtimes(client), indent=2))
            return 0
        return run_stdio_loop(client)
    except ColabMcpError as exc:
        sys.stderr.write(f"colab-mcp-stdio: {redact_secrets(exc)}\n")
        return 1


if __name__ == "__main__":
    sys.exit(main())
