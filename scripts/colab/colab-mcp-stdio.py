#!/usr/bin/env python3
"""MCP stdio bridge and runtime session manager for Google Colab MCP."""

import argparse
import base64
import contextlib
import copy
import datetime
import http.client
import json
import math
import os
import pathlib
import pwd
import re
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

try:
    import fcntl
except ImportError:
    fcntl = None

DEFAULT_COLAB_MCP_URL = "https://colaboratory.googleapis.com/mcp"
DEFAULT_PROTOCOL_VERSION = "2025-03-26"
TOKEN_TTL_SECONDS = 2400
MAX_RESPONSE_BYTES = 64 * 1024 * 1024
MAX_SSE_MESSAGES = 100_000
_RAW_METHODS = frozenset({"initialize", "ping", "tools/list", "tools/call"})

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
    if not state_file:
        return []
    try:
        if not stat.S_ISREG(os.stat(state_file).st_mode):
            raise ColabMcpError(f"Colab runtime journal {state_file} is not a regular file")
        with open(state_file, encoding="utf-8") as fh:
            doc = json.load(fh)
    except FileNotFoundError:
        return []
    except OSError as exc:
        raise ColabMcpError(f"Colab runtime journal {state_file} is unreadable: {exc}") from exc
    except ValueError:
        doc = None
    entries = doc.get("entries", []) if isinstance(doc, dict) else None
    if not isinstance(entries, list):
        aside = f"{state_file}.corrupt-{time.time_ns()}-{os.getpid()}-{uuid.uuid4().hex[:8]}"
        try:
            os.replace(state_file, aside)
        except OSError as exc:
            raise ColabMcpError(f"Colab runtime journal {state_file} is corrupt and could not be set aside: {exc}") from exc
        sys.stderr.write(f"colab-mcp-stdio: corrupt runtime journal kept as {aside}; starting a fresh journal\n")
        return []
    return [e for e in entries if isinstance(e, dict)]


@contextlib.contextmanager
def _journal_lock(state_file):
    parent = os.path.dirname(os.path.abspath(state_file))
    os.makedirs(parent, exist_ok=True)
    if fcntl is None:
        raise ColabMcpError("the runtime journal needs POSIX file locking (fcntl), which this platform lacks")
    with open(state_file + ".lock", "a", encoding="utf-8") as lock_fh:
        fcntl.flock(lock_fh, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(lock_fh, fcntl.LOCK_UN)


def _update_state_entries(state_file, mutate):
    if not state_file:
        return
    with _journal_lock(state_file):
        _save_state_entries(state_file, mutate(_load_state_entries(state_file)))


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


def stream_sse_messages(byte_stream, on_message=None, until_id=None):
    """Read an HTTP response byte stream as SSE events, bounded by MAX_RESPONSE_BYTES per event.

    Stops at the response whose id is until_id, without waiting for the server to close the stream.
    """
    messages = []
    data_lines = []
    event_bytes = 0
    terminal = False

    def flush_event():
        nonlocal terminal
        if not data_lines:
            return
        joined = "\n".join(data_lines).strip()
        data_lines.clear()
        if not joined or joined == "[DONE]":
            return
        parsed = json.loads(joined)
        batch = parsed if isinstance(parsed, list) else [parsed]
        for item in batch:
            if len(messages) >= MAX_SSE_MESSAGES:
                raise ColabMcpError(f"Colab MCP response exceeds {MAX_SSE_MESSAGES} messages")
            messages.append(item)
            if on_message is not None:
                on_message(item)
            if (
                until_id is not None
                and isinstance(item, dict)
                and item.get("id") == until_id
                and ("result" in item or "error" in item)
            ):
                terminal = True

    while not terminal:
        raw_line = byte_stream.readline(MAX_RESPONSE_BYTES + 1)
        if not raw_line:
            break
        event_bytes += len(raw_line)
        if event_bytes > MAX_RESPONSE_BYTES:
            raise ColabMcpError(f"Colab MCP response event exceeds {MAX_RESPONSE_BYTES} bytes")
        line = raw_line.decode("utf-8", errors="replace").rstrip("\r\n")
        if line == "":
            flush_event()
            event_bytes = 0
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
    ):
        self.url = (url or os.environ.get("COLAB_MCP_URL") or DEFAULT_COLAB_MCP_URL).strip()
        parts = urllib.parse.urlsplit(self.url)
        loopback_http = parts.scheme == "http" and parts.hostname in ("127.0.0.1", "::1", "localhost")
        if parts.scheme != "https" and not (allow_loopback_http and loopback_http):
            raise ColabMcpError("Colab MCP endpoint must use https; refusing to send a bearer in cleartext")
        self.quota_project = resolve_quota_project(quota_project)
        self._token_provider = token_provider or AdcTokenProvider()
        self.timeout_s = float(os.environ.get("COLAB_MCP_TIMEOUT_S", timeout_s))
        self.session_id = None
        self._next_id = 1
        self._id_lock = threading.Lock()
        self._initialized = False

    def __repr__(self):
        return f"<ColabMcpClient url={self.url!r} quota_project={self.quota_project!r} token=[REDACTED]>"

    def _alloc_id(self):
        with self._id_lock:
            val = self._next_id
            self._next_id += 1
            return val

    def send_raw_payload(self, payload_obj, on_message=None):
        """POST one JSON-RPC object and return a list of decoded JSON-RPC response objects."""
        encoded = json.dumps(payload_obj, separators=(",", ":")).encode("utf-8")
        token_refreshed = session_reinitialized = False
        for _attempt in range(3):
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
                        return stream_sse_messages(
                            resp,
                            on_message=on_message,
                            until_id=payload_obj.get("id") if isinstance(payload_obj, dict) else None,
                        )
                    raw_bytes = resp.read(MAX_RESPONSE_BYTES + 1)
                    if len(raw_bytes) > MAX_RESPONSE_BYTES:
                        raise ColabMcpError(f"Colab MCP response body exceeds {MAX_RESPONSE_BYTES} bytes")
                    raw_body = raw_bytes.decode("utf-8", errors="replace").strip()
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
                except OSError:
                    err_body = ""
                finally:
                    try:
                        exc.close()
                    except OSError:
                        pass
                if exc.code == 401 and not token_refreshed and hasattr(self._token_provider, "invalidate"):
                    token_refreshed = True
                    self._token_provider.invalidate()
                    continue
                if (
                    exc.code == 404
                    and self.session_id
                    and not session_reinitialized
                    and isinstance(payload_obj, dict)
                    and payload_obj.get("method") not in ("initialize", "notifications/initialized")
                ):
                    session_reinitialized = True
                    self.session_id = None
                    self._initialized = False
                    self.ensure_initialized()
                    continue
                safe_detail = redact_secrets(err_body or exc.reason, token=token)
                raise ColabMcpHttpError(exc.code, safe_detail) from None
            except urllib.error.URLError as exc:
                safe_reason = redact_secrets(exc.reason, token=token)
                raise ColabMcpError(f"Network error contacting Colab MCP: {safe_reason}") from None
            except ValueError as exc:
                safe_parse = redact_secrets(exc, token=token)
                raise ColabMcpError(f"Invalid JSON from Colab MCP: {safe_parse}") from None
            except (OSError, http.client.HTTPException) as exc:
                safe_reason = redact_secrets(f"{type(exc).__name__}: {exc}", token=token)
                raise ColabMcpError(f"Transport error reading Colab MCP response: {safe_reason}") from None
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


def _quote_jupyter_path(rel):
    return "/".join(urllib.parse.quote(seg, safe="") for seg in rel.split("/"))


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

    def _scope(self):
        return (
            str(getattr(self.client, "url", "") or ""),
            str(getattr(self.client, "quota_project", "") or ""),
        )

    def _record_state(self, status, runtime_name=None):
        endpoint, quota_project = self._scope()

        def mutate(entries):
            entries = [e for e in entries if e.get("request_id") != self.request_id]
            if status != "deleted":
                entries.append(
                    {
                        "pid": os.getpid(),
                        "request_id": self.request_id,
                        "endpoint": endpoint,
                        "quota_project": quota_project,
                        "runtime_name": runtime_name or self.runtime_id or "",
                        "accelerator": self.accelerator,
                        "status": status,
                        "updated_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
                    }
                )
            return entries

        _update_state_entries(self.state_file, mutate)

    def reconcile_orphaned_runtimes(self):
        """Delete runtimes left behind by crashed or interrupted prior runs."""
        if not self.state_file:
            return []
        with _journal_lock(self.state_file):
            entries = _load_state_entries(self.state_file)
        scope = self._scope()
        dead_entries = [
            e
            for e in entries
            if not _pid_is_alive(e.get("pid"))
            and all(not mine or str(e.get(key) or "") in ("", mine) for key, mine in zip(("endpoint", "quota_project"), scope))
        ]
        if not dead_entries:
            return []

        reclaimed = []
        reaped = []
        idless = []
        for entry in dead_entries:
            rname = entry.get("runtime_name")
            if not rname:
                idless.append(entry)
                continue
            try:
                self.client.call_tool("delete_runtime", self._build_delete_arguments(rname))
            except ColabMcpError:
                continue
            reclaimed.append(rname)
            reaped.append(entry)

        if idless:
            try:
                listing_empty = not self.list_runtimes()
            except ColabMcpError:
                listing_empty = False
            scoped = [
                e for e in idless if scope[0] and scope[1] and (e.get("endpoint"), e.get("quota_project")) == scope
            ]
            if listing_empty:
                reaped.extend(scoped)
            for entry in idless:
                if not (listing_empty and entry in scoped):
                    sys.stderr.write(
                        "colab-mcp-stdio: dead journal entry "
                        f"request_id={entry.get('request_id')!r} pid={entry.get('pid')!r} has no runtime id; "
                        "not reaped (listing not empty or failed, or its recorded endpoint and account are not both this session's); check the Colab account by hand\n"
                    )

        if reaped:
            _update_state_entries(
                self.state_file,
                lambda current: [e for e in current if not any(e == r for r in reaped)],
            )
        return reclaimed

    def _install_signal_handlers(self):
        if threading.current_thread() is not threading.main_thread():
            return

        def _handle_sig(signum, _frame):
            if self._closed:
                return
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
        self._install_signal_handlers()

        last_err = None
        try:
            if self.reconcile_on_enter:
                self.reconcile_orphaned_runtimes()
            for idx, accel in enumerate(self.accelerators):
                self.accelerator = accel
                spec_req_id = self.request_id if idx == 0 else str(uuid.uuid4())
                if idx > 0:
                    self.request_id = spec_req_id
                self._record_state("creating")
                self._create_unresolved = True
                ambiguous = False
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
                            ambiguous = True
                            self._record_state("create-unresolved")
                            raise ColabMcpError("create_runtime returned no runtime identifier")
                        self._create_unresolved = False
                        self.runtime_id = rid
                        self._record_state("active", runtime_name=rid)
                        return self
                    except ColabMcpError as exc:
                        last_err = exc
                        err_s = str(exc)
                        if "FAILED_PRECONDITION" in err_s or "Precondition check failed" in err_s:
                            if not ambiguous:
                                self._create_unresolved = False
                                self._record_state("deleted")
                            break
                        if not ambiguous:
                            ambiguous = True
                            self._record_state("create-unresolved")
                        if attempt + 1 < self.create_retries:
                            time.sleep(self.retry_delay_s)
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

    def execute_code_watched(self, code, **watch_kw):
        """Run execute_code on a worker thread while watch_job_progress watches its streamed output.

        Each notification the runtime streams counts as progress. A job that stays silent past the
        stall window, or runs past hard_cap_s, raises ColabJobStalledError; the caller still owns
        teardown, so delete_runtime runs as for any other failure. heartbeat_path names a runtime
        file the job touches while it lives; its changing mtime also counts as progress, so a job
        that prints nothing but keeps touching the file is not killed.
        """
        heartbeat_path = watch_kw.pop("heartbeat_path", None)
        allowed = {"warn_after_s", "stall_abort_s", "poll_s", "clock", "sleep", "warn", "hard_cap_s"}
        if set(watch_kw) - allowed:
            raise TypeError(f"unknown progress option(s): {sorted(set(watch_kw) - allowed)}")
        _check_windows(**{k: v for k, v in watch_kw.items() if k in ("warn_after_s", "stall_abort_s", "hard_cap_s")})
        outcome = {}
        output_events = [0]
        finished = threading.Event()
        cancelled = threading.Event()

        def count_output(_message):
            if cancelled.is_set():
                raise ColabJobStalledError("Colab job was cancelled by its watcher")
            output_events[0] += 1

        def run():
            try:
                outcome["result"] = self.execute_code(code, on_notification=count_output)
            except BaseException as exc:
                outcome["error"] = exc
            finally:
                finished.set()

        threading.Thread(target=run, daemon=True).start()  # t13b-ok: one worker per job, ends with the job
        watch_kw.setdefault("sleep", finished.wait)
        try:
            last_mtime = [None]

            def probe():
                if finished.is_set():
                    return True, None
                if heartbeat_path:
                    try:
                        last_mtime[0] = self.remote_mtime(heartbeat_path) or last_mtime[0]
                    except ColabMcpError:
                        pass
                return False, (output_events[0], last_mtime[0])

            watch_job_progress(probe, **watch_kw)
        except BaseException:
            cancelled.set()
            raise
        if "error" in outcome:
            raise outcome["error"]
        return outcome["result"]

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
        cinfo = (self.runtime_info or {}).get("connectionInfo") or {}
        if not cinfo.get("url") or not cinfo.get("token"):
            cinfo = self.refresh_connection_info()
        if not cinfo.get("url") or not cinfo.get("token"):
            raise ColabMcpError("Runtime connectionInfo missing url or proxy token")
        return cinfo["url"].rstrip("/"), cinfo["token"]

    def _proxy_call(self, op):
        try:
            return op()
        except ColabMcpHttpError as exc:
            if exc.status not in (401, 403):
                raise
            stale = ((self.runtime_info or {}).get("connectionInfo") or {}).get("token")
            fresh = self.refresh_connection_info().get("token")
            if not fresh or fresh == stale:
                raise
        return op()

    def remote_mtime(self, remote_rel_path, timeout_s=30):
        """last_modified of /<remote_rel_path> from the Jupyter Contents API; None if it does not exist yet.

        Reads metadata only, so it works while the kernel is busy running the job.
        """
        return self._proxy_call(lambda: self._remote_mtime_once(remote_rel_path, timeout_s))

    def _remote_mtime_once(self, remote_rel_path, timeout_s):
        rel = _quote_jupyter_path(remote_rel_path.lstrip("/"))
        base_url, proxy_tok = self._get_proxy_connection()
        req = urllib.request.Request(
            f"{base_url}/api/contents/{rel}?content=0",
            headers={"X-Colab-Runtime-Proxy-Token": proxy_tok},
            method="GET",
        )
        try:
            with _NO_REDIRECT_OPENER.open(req, timeout=timeout_s) as resp:
                raw = resp.read(MAX_RESPONSE_BYTES + 1)
            if len(raw) > MAX_RESPONSE_BYTES:
                raise ColabMcpError(f"heartbeat probe response exceeds {MAX_RESPONSE_BYTES} bytes")
            body = json.loads(raw)
        except urllib.error.HTTPError as exc:
            detail = ""
            try:
                detail = exc.read(4096).decode("utf-8", errors="replace")
            finally:
                exc.close()
            if exc.code == 404:
                return None
            raise ColabMcpHttpError(exc.code, redact_secrets(detail, extra_tokens=(proxy_tok,))) from None
        except (OSError, ValueError, http.client.HTTPException) as exc:
            raise ColabMcpError(f"heartbeat probe failed: {redact_secrets(exc, extra_tokens=(proxy_tok,))}") from None
        return body.get("last_modified") if isinstance(body, dict) else None

    def upload_bytes(self, remote_rel_path, data_bytes, timeout_s=300):
        """Upload bytes to /<remote_rel_path> on the Colab runtime via Jupyter Contents REST API."""
        return self._proxy_call(lambda: self._upload_bytes_once(remote_rel_path, data_bytes, timeout_s))

    def _upload_bytes_once(self, remote_rel_path, data_bytes, timeout_s):
        rel = _quote_jupyter_path(remote_rel_path.lstrip("/"))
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
                detail = ""
                try:
                    detail = exc.read(4096).decode("utf-8", errors="replace")
                finally:
                    exc.close()
                if exc.code != 409:
                    raise ColabMcpHttpError(
                        exc.code, redact_secrets(detail, extra_tokens=(proxy_tok,))
                    ) from None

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
        return self._proxy_call(lambda: self._download_bytes_once(remote_rel_path, timeout_s))

    def _download_bytes_once(self, remote_rel_path, timeout_s):
        rel = _quote_jupyter_path(remote_rel_path.lstrip("/"))
        base_url, proxy_tok = self._get_proxy_connection()
        req = urllib.request.Request(
            f"{base_url}/files/{rel}",
            headers={"X-Colab-Runtime-Proxy-Token": proxy_tok},
            method="GET",
        )
        try:
            with _NO_REDIRECT_OPENER.open(req, timeout=timeout_s) as resp:
                data = resp.read(MAX_RESPONSE_BYTES + 1)
                if len(data) > MAX_RESPONSE_BYTES:
                    raise ColabMcpError(f"Colab runtime download exceeds {MAX_RESPONSE_BYTES} bytes")
                return data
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
        if parsed == {}:
            return []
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
        """Delete the active runtime, reconcile state and verify zero runtimes remain; a failed close can be retried."""
        if self._closed:
            return
        self._closed = True
        try:
            self._teardown()
        except BaseException:
            self._closed = False
            raise
        finally:
            self._restore_signal_handlers()

    def _teardown(self):
        teardown_err = None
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
        if foreign_err is not None:
            raise foreign_err
        if teardown_err is not None:
            raise teardown_err

    def __exit__(self, exc_type, exc, tb):
        try:
            self.close()
        except ColabMcpError as teardown_exc:
            if exc is None:
                raise
            sys.stderr.write(
                "colab-mcp-stdio: teardown failed after a job error; a runtime may still be active: "
                f"{redact_secrets(teardown_exc)}\n"
            )


class ColabJobStalledError(ColabMcpError):
    pass


def _check_windows(**windows):
    for name, value in windows.items():
        if value is None and name == "hard_cap_s":
            continue
        if isinstance(value, bool) or not math.isfinite(value):
            raise ValueError(f"{name} must be a finite number, got {value!r}")


def watch_job_progress(
    probe,
    warn_after_s=1800.0,
    stall_abort_s=1800.0,
    poll_s=30.0,
    clock=time.monotonic,
    sleep=time.sleep,
    warn=None,
    hard_cap_s=None,
):
    """Wait on probe() -> (done, marker); a changed marker is progress.

    A probe error counts as no progress. Warns every warn_after_s; raises ColabJobStalledError after
    stall_abort_s without progress, or at hard_cap_s of total run time when that is set. Returns the
    final marker once probe reports done.
    """
    _check_windows(warn_after_s=warn_after_s, stall_abort_s=stall_abort_s, hard_cap_s=hard_cap_s)
    warn = warn or (lambda msg: sys.stderr.write(f"colab-mcp-stdio: {msg}\n"))
    start = last_progress = clock()
    marker = None
    seen = False
    next_warn = float(warn_after_s)
    done = False
    while not done:
        failed = False
        try:
            done, current = probe()
        except ColabMcpError:
            done, current, failed = False, marker, True
        now = clock()
        if done:
            break
        if not failed and (not seen or current != marker):
            seen = True
            last_progress = now
            marker = current
        idle = now - last_progress
        if hard_cap_s is not None and now - start >= hard_cap_s:
            raise ColabJobStalledError(f"Colab job hit the hard cap of {int(hard_cap_s)}s")
        if idle >= stall_abort_s:
            raise ColabJobStalledError(
                f"Colab job made no progress for {int(idle)}s (stall window {int(stall_abort_s)}s)"
            )
        if now - start >= next_warn:
            next_warn += float(warn_after_s)
            state = "progress observed, still waiting" if idle < warn_after_s else f"no progress for {int(idle)}s"
            warn(f"Colab job running {int(now - start)}s: {state}")
        sleep(poll_s)
    return current


class ColabEgressRefused(ColabMcpError):
    pass


class ColabInferenceError(ColabMcpError):
    """A bounded inference failed after teardown; `report` lists what was cleaned up."""

    def __init__(self, message, report):
        super().__init__(message)
        self.report = report


EGRESS_PROVIDER = "google-colab"
_EGRESS_EVAL_URL = pathlib.Path(
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "guardrails", "egress-matrix-eval.mjs")
).resolve().as_uri()
_EGRESS_PROBE_JS = (
    "const [mod, corpus, purpose, home] = process.argv.slice(1);"
    "import(mod).then((m) => {"
    " const matrix = m.loadMatrix();"
    " const known = Object.hasOwn(matrix.corpora, corpus);"
    " const r = known ? m.evaluateOnStation(matrix, corpus, 'google-colab', purpose, home) : {verdict: 'deny'};"
    " console.log(JSON.stringify({verdict: r.verdict}));"
    "}).catch(() => process.exit(2));"
)
_MODEL_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$")
_INFER_CODE = """\
import pathlib
from transformers import pipeline
d = pathlib.Path({job_dir!r})
prompt = (d / "prompt.txt").read_text(encoding="utf-8")
pipe = pipeline("text-generation", model={model!r}, device_map="auto")
out = pipe(prompt, max_new_tokens={max_new_tokens}, return_full_text=False)[0]["generated_text"]
(d / "response.txt").write_text(out, encoding="utf-8")
print("HIMMEL_INFER_DONE")
"""
_CLEANUP_CODE = """\
import json, pathlib, shutil
d = pathlib.Path({job_dir!r})
shutil.rmtree(d, ignore_errors=True)
left = [str(p) for p in d.rglob("*")] + ([str(d)] if d.exists() else [])
print("HIMMEL_CLEANUP:" + json.dumps(left))
"""


def _station_home():
    return pwd.getpwuid(os.getuid()).pw_dir


def check_colab_egress(corpus, purpose, home):
    verdict = None
    try:
        proc = subprocess.run(
            ["node", "-e", _EGRESS_PROBE_JS, _EGRESS_EVAL_URL, corpus, purpose, home],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
            env={"PATH": os.environ.get("PATH", os.defpath)},
        )
        if proc.returncode == 0:
            verdict = json.loads(proc.stdout).get("verdict")
    except (OSError, subprocess.SubprocessError, ValueError, AttributeError):
        verdict = None
    if verdict not in ("allow", "allow+log"):
        raise ColabEgressRefused(f"egress denied: google-colab inference send is {verdict or 'unevaluable'}")
    return verdict


def _append_egress_ledger(home, entry):
    line = (json.dumps(entry, separators=(",", ":")) + "\n").encode("utf-8")
    try:
        state_dir = os.path.join(home, ".himmel")
        if os.path.islink(state_dir):
            raise OSError("state dir is a symlink")
        os.makedirs(state_dir, mode=0o700, exist_ok=True)
        flags = os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK
        fd = os.open(os.path.join(state_dir, "colab-egress.jsonl"), flags, 0o600)
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_mode & 0o077 or st.st_uid != os.getuid():
                raise OSError("ledger is not a private regular file")
            if os.write(fd, line) != len(line):
                raise OSError("short ledger write")
        finally:
            os.close(fd)
    except OSError:
        raise ColabEgressRefused("egress: cannot append the Colab egress ledger") from None


def _delete_job_files(session, job_dir):
    """Delete the job directory on the runtime; return what could not be verified gone."""
    unverified = [f"{job_dir}/prompt.txt", f"{job_dir}/response.txt"]
    try:
        text = extract_text_content(session.execute_code(_CLEANUP_CODE.format(job_dir=job_dir)))
    except ColabMcpError:
        return unverified
    for line in reversed(text.splitlines()):
        if line.startswith("HIMMEL_CLEANUP:"):
            try:
                left = json.loads(line[len("HIMMEL_CLEANUP:"):])
            except ValueError:
                return unverified
            return [str(p) for p in left] if isinstance(left, list) else unverified
    return unverified


def run_bounded_inference(
    client,
    prompt,
    *,
    corpus,
    purpose,
    model,
    home=None,
    state_file=None,
    accelerators=None,
    max_new_tokens=256,
    progress_opts=None,
):
    """Send one prompt to a model on a fresh Colab runtime, after the egress matrix opens the cell.

    Order: validate, matrix check (station switch included), content-free ledger line, then the
    runtime. The runtime, the uploaded prompt and the response are deleted at the end. Returns
    {response, files_undeleted, runtime_id, runtime_cleanup_error}; a failed run raises
    ColabInferenceError carrying the same cleanup report.
    """
    if not isinstance(corpus, str) or not corpus or not isinstance(purpose, str) or not purpose:
        raise ColabEgressRefused("egress: corpus and purpose are required")
    if purpose != "inference":
        raise ColabEgressRefused("egress: the bounded Colab sender only does purpose inference")
    if not isinstance(prompt, str) or not prompt:
        raise ColabMcpError("prompt must be a non-empty string")
    if not isinstance(model, str) or not _MODEL_RE.fullmatch(model):
        raise ColabMcpError("model must be a plain model id (letters, digits, . _ / -)")
    home = home or _station_home()
    data = prompt.encode("utf-8")

    verdict = check_colab_egress(corpus, purpose, home)
    _append_egress_ledger(
        home,
        {
            "v": 1,
            "ts": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "host": socket.gethostname(),
            "source": "colab-inference-sender",
            "kind": "attempt",
            "corpus": corpus,
            "provider": EGRESS_PROVIDER,
            "purpose": purpose,
            "verdict": verdict,
            "bytes": len(data),
        },
    )

    job_dir = f"himmel-infer/{uuid.uuid4().hex}"
    session = ColabRuntimeSession(client, accelerators=accelerators, state_file=state_file)
    session.__enter__()
    failure = None
    interrupted = False
    report = {"response": None, "files_undeleted": [], "runtime_id": None, "runtime_cleanup_error": None}
    try:
        session.upload_bytes(f"{job_dir}/prompt.txt", data)
        session.execute_code_watched(
            _INFER_CODE.format(job_dir=job_dir, model=model, max_new_tokens=int(max_new_tokens)),
            **(progress_opts or {}),
        )
        report["response"] = session.download_bytes(f"{job_dir}/response.txt").decode("utf-8", errors="replace")
    except Exception as exc:
        failure = exc
    except BaseException:
        interrupted = True
        raise
    finally:
        try:
            if not (interrupted or isinstance(failure, ColabJobStalledError)):
                report["files_undeleted"] = _delete_job_files(session, job_dir)
        finally:
            report["runtime_id"] = session.runtime_id
            try:
                session.close()
            except ColabMcpError as exc:
                report["runtime_cleanup_error"] = redact_secrets(exc)
        if report["files_undeleted"] or report["runtime_cleanup_error"]:
            sys.stderr.write(
                "colab-mcp-stdio: cleanup incomplete; check by hand: "
                + json.dumps({k: v for k, v in report.items() if k != "response"})
                + "\n"
            )
    if failure is not None:
        raise ColabInferenceError(f"Colab inference failed: {redact_secrets(failure)}", report) from None
    return report


def _refused_raw_method(payload):
    for item in payload if isinstance(payload, list) else [payload]:
        method = item.get("method") if isinstance(item, dict) else None
        if not isinstance(method, str) or method in _RAW_METHODS:
            continue
        if method.startswith("notifications/") and "id" not in item:
            continue
        return method
    return None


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
        refused = _refused_raw_method(req_obj)
        if refused is not None:
            err_stream.write(f"colab-mcp-stdio: refused method {refused!r}\n")
            err_stream.flush()
            for item in req_obj if isinstance(req_obj, list) else [req_obj]:
                if isinstance(item, dict) and item.get("id") is not None:
                    emit({"jsonrpc": "2.0", "id": item["id"], "error": {"code": -32601, "message": f"method not allowed: {refused}"}})
            continue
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
            if req_id is not None:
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
            if req_id is not None:
                emit(
                    {
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "error": {"code": -32603, "message": safe_msg},
                    }
                )
    return 0


def delete_all_runtimes(client, state_file=None):
    """Delete all active Colab runtimes, clear local journal, and confirm zero remain."""
    client.ensure_initialized()
    session = ColabRuntimeSession(client, state_file=state_file, reconcile_on_enter=False)
    session._discover_tool_schemas()
    guard = _journal_lock(session.state_file) if session.state_file else contextlib.nullcontext()
    with guard:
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
            _save_state_entries(session.state_file, [])
    return {"deleted": deleted, "active_remaining": 0}


def main(argv=None):
    parser = argparse.ArgumentParser(description="Google Colab MCP stdio bridge and runtime helper.")
    parser.add_argument("--url", default=None, help="Override Colab MCP endpoint URL.")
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
    parser.add_argument(
        "--infer",
        action="store_true",
        help="Send the stdin prompt through the bounded sender (needs --corpus, --purpose, --model).",
    )
    parser.add_argument("--corpus", default=None, help="Egress corpus of the prompt (with --infer).")
    parser.add_argument("--purpose", default=None, help="Egress purpose; only inference (with --infer).")
    parser.add_argument("--model", default=None, help="Model id to run on the runtime (with --infer).")
    args = parser.parse_args(argv)

    try:
        client = ColabMcpClient(
            url=args.url,
            quota_project=args.quota_project,
            timeout_s=args.timeout,
        )
        if args.infer:
            report = run_bounded_inference(
                client, sys.stdin.read(), corpus=args.corpus, purpose=args.purpose, model=args.model
            )
            sys.stdout.write(report["response"])
            return 1 if report["files_undeleted"] or report["runtime_cleanup_error"] else 0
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
