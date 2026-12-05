import itertools
import json
import os
import queue
import secrets
import socket
import stat
import struct
import subprocess
import sys
import threading
import time
from concurrent.futures import ThreadPoolExecutor

MAX_FRAME = 64 * 1024


class BrokerRefused(Exception):
    def __init__(self, reason):
        super().__init__(reason)
        self.reason = reason


class FrameInvalid(Exception):
    pass


class ResolverError(Exception):
    pass


class ResolverClient:
    def __init__(self, cmd, env=None):
        self._proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
        self._ids = itertools.count(1)
        self._write_lock = threading.Lock()
        self._waiters = {}
        self._waiters_lock = threading.Lock()
        self._closed = False
        self._reader = threading.Thread(target=self._read_loop, daemon=True)  # t13b-ok: in-process helper thread that ends with the broker process
        self._reader.start()

    def _read_loop(self):
        for line in self._proc.stdout:
            try:
                message = json.loads(line)
            except ValueError:
                continue
            with self._waiters_lock:
                waiter = self._waiters.pop(message.get("id"), None)
            if waiter is not None:
                waiter["answer"] = message.get("answer")
                waiter["event"].set()
        self._closed = True
        with self._waiters_lock:
            waiters = list(self._waiters.values())
            self._waiters.clear()
        for waiter in waiters:
            waiter["event"].set()

    def request(self, verb, timeout=30, **fields):
        if self._closed:
            raise ResolverError("resolver closed")
        request_id = next(self._ids)
        waiter = {"event": threading.Event(), "answer": None}
        with self._waiters_lock:
            self._waiters[request_id] = waiter
        line = json.dumps({"id": request_id, "verb": verb, **fields}) + "\n"
        try:
            with self._write_lock:
                self._proc.stdin.write(line.encode())
                self._proc.stdin.flush()
        except (OSError, ValueError) as error:
            raise ResolverError(str(error)) from error
        if not waiter["event"].wait(timeout) or waiter["answer"] is None:
            with self._waiters_lock:
                self._waiters.pop(request_id, None)
            raise ResolverError("no answer")
        return waiter["answer"]

    def close(self):
        self._closed = True
        try:
            self._proc.stdin.close()
        except OSError:
            pass
        try:
            self._proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self._proc.kill()
            self._proc.wait()
        self._reader.join(timeout=5)
        if not self._reader.is_alive():
            try:
                self._proc.stdout.close()
            except OSError:
                pass


class Broker:
    def __init__(
        self,
        resolver_cmd,
        proc_root="/proc",
        runtime_dir=None,
        wrapper_path=None,
        frame_timeout_s=5,
        resolver_env=None,
        readers=16,
        pool_size=16,
        uid=None,
        platform=None,
    ):
        self.resolver_cmd = resolver_cmd
        self.resolver_env = resolver_env
        self.proc_root = proc_root
        self.wrapper_path = wrapper_path
        self.frame_timeout_s = frame_timeout_s
        self.uid = os.getuid() if uid is None else uid
        self.platform = sys.platform if platform is None else platform
        self._runtime_override = runtime_dir
        self.records = {}
        self.call_count = 0
        self._lock = threading.Lock()
        self._readers = ThreadPoolExecutor(max_workers=readers)
        self._calls = ThreadPoolExecutor(max_workers=pool_size)
        self._attests = ThreadPoolExecutor(max_workers=pool_size)
        self._proposals = queue.Queue()
        self._resolver = None
        self._server = None
        self._stop = threading.Event()

    @staticmethod
    def peer_credentials(conn):
        pid, uid, gid = struct.unpack("3i", conn.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i")))
        return pid, uid, gid

    def proc_start(self, pid):
        try:
            with open(os.path.join(self.proc_root, str(pid), "stat")) as handle:
                text = handle.read()
            fields = text[text.rindex(")") + 2 :].split()
            return fields[19]
        except (OSError, ValueError, IndexError):
            return None

    def start(self):
        if self._resolver is None:
            self._resolver = ResolverClient(self.resolver_cmd, self.resolver_env)
            threading.Thread(target=self._apply_loop, daemon=True).start()  # t13b-ok: in-process helper thread that ends with the broker process
        return self

    def resolver(self):
        return self.start()._resolver

    def runtime_dir(self):
        if self._runtime_override is not None:
            return self._runtime_override
        answer = self.resolver().request("paths")
        if "refuse" in answer:
            raise BrokerRefused(answer["refuse"])
        return answer["runtimeDir"]

    def socket_path(self):
        return os.path.join(self.runtime_dir(), "broker.sock")

    def _prepare_runtime_dir(self):
        directory = self.runtime_dir()
        os.makedirs(directory, mode=0o700, exist_ok=True)
        info = os.lstat(directory)
        if stat.S_ISLNK(info.st_mode) or info.st_uid != self.uid or stat.S_IMODE(info.st_mode) & 0o077:
            raise BrokerRefused("runtime-dir-unsafe")
        path = os.path.join(directory, "broker.sock")
        try:
            existing = os.lstat(path)
        except FileNotFoundError:
            return path
        if not stat.S_ISSOCK(existing.st_mode) or existing.st_uid != self.uid:
            raise BrokerRefused("runtime-dir-unsafe")
        os.unlink(path)
        return path

    def startup(self):
        try:
            answer = self.resolver().request("reattest")
        except ResolverError as error:
            raise BrokerRefused("reattest-unavailable") from error
        pairs = answer.get("pairs") if isinstance(answer, dict) and "refuse" not in answer else None
        if not isinstance(pairs, list):
            raise BrokerRefused("reattest-unavailable")
        with self._lock:
            for pair in pairs:
                self.records[(pair["pid"], str(pair["procStart"]))] = {
                    "nonce": secrets.token_hex(16),
                    "threadId": pair.get("threadId"),
                    "reattested": True,
                }

    def serve_forever(self):
        if not self.platform.startswith("linux"):
            raise BrokerRefused("unsupported-platform")
        path = self._prepare_runtime_dir()
        self.startup()
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind(path)
        os.chmod(path, 0o600)
        server.listen(64)
        server.settimeout(0.25)
        self._server = server
        while not self._stop.is_set():
            try:
                conn, _ = server.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            self._readers.submit(self._read_frame, conn)

    def shutdown(self):
        self._stop.set()
        if self._server is not None:
            try:
                self._server.close()
            except OSError:
                pass
        for pool in (self._readers, self._calls, self._attests):
            pool.shutdown(wait=False, cancel_futures=True)
        if self._resolver is not None:
            self._resolver.close()

    def _recv_exact(self, conn, count, deadline):
        data = b""
        while len(data) < count:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise socket.timeout("frame deadline")
            conn.settimeout(remaining)
            chunk = conn.recv(count - len(data))
            if not chunk:
                raise FrameInvalid("short frame")
            data += chunk
        return data

    def _recv_frame(self, conn):
        deadline = time.monotonic() + self.frame_timeout_s
        try:
            (length,) = struct.unpack(">I", self._recv_exact(conn, 4, deadline))
            if length > MAX_FRAME:
                raise FrameInvalid("oversized")
            frame = json.loads(self._recv_exact(conn, length, deadline))
        except (socket.timeout, OSError, ValueError, struct.error) as error:
            raise FrameInvalid(str(error)) from error
        if not isinstance(frame, dict):
            raise FrameInvalid("not an object")
        conn.setblocking(False)
        try:
            extra = conn.recv(1, socket.MSG_PEEK)
        except (BlockingIOError, InterruptedError):
            extra = b""
        finally:
            conn.settimeout(self.frame_timeout_s)
        if extra:
            raise FrameInvalid("second frame")
        return frame

    def _answer(self, conn, payload):
        body = json.dumps(payload).encode()
        try:
            conn.sendall(struct.pack(">I", len(body)) + body)
        except OSError:
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def _read_frame(self, conn):
        try:
            conn.settimeout(self.frame_timeout_s)
            pid, uid, gid = self.peer_credentials(conn)
            started = self.proc_start(pid)
            frame = self._recv_frame(conn)
            after = self.proc_start(pid)
        except (FrameInvalid, OSError):
            self._answer(conn, {"refuse": True, "reason": "frame-invalid"})
            return
        kind = frame.get("type")
        if kind == "call":
            self._calls.submit(self._handle_call, conn, pid, uid, gid, started, after)
        elif kind in ("attest", "start"):
            self._attests.submit(self._handle_attest_or_start, conn, kind, frame, pid, uid, started, after)
        else:
            self._answer(conn, {"refuse": True, "reason": "frame-invalid"})

    def _handle_call(self, conn, pid, uid, gid, started, after):
        with self._lock:
            self.call_count += 1
        evidence = {"pid": pid, "uid": uid, "gid": gid, "procStart": started, "procStartAfter": after}
        try:
            answer = self.resolver().request("resolve", evidence=evidence)
        except ResolverError:
            answer = {"refuse": True, "reason": "unavailable"}
        self._answer(conn, answer)
        if isinstance(answer, dict) and answer.get("proposal"):
            self._proposals.put(answer["proposal"])

    def attest_answer(self, uid, frame):
        pid, started = frame.get("pid"), frame.get("procStart")
        if uid != self.uid or not isinstance(pid, int) or not isinstance(started, str):
            return {"refuse": True, "reason": "frame-invalid"}
        with self._lock:
            record = self.records.get((pid, started))
        return {"held": record is not None, "threadId": record["threadId"] if record else None}

    def start_answer(self, frame, pid, uid, started, after):
        if started is None or started != after:
            return {"refuse": True, "reason": "process-changed"}
        key = (pid, started)
        with self._lock:
            if key in self.records:
                return {"refuse": True, "reason": "record-exists"}
        try:
            verdict = self.resolver().request("admit", pid=pid, uid=uid, procStart=started, wrapper=self.wrapper_path)
        except ResolverError:
            return {"refuse": True, "reason": "unavailable"}
        if not isinstance(verdict, dict) or verdict.get("ok") is not True or "refuse" in verdict:
            reason = verdict.get("reason") if isinstance(verdict, dict) and verdict.get("refuse") is True else None
            return {"refuse": True, "reason": reason if isinstance(reason, str) else "unavailable"}
        thread_id = frame.get("threadId")
        with self._lock:
            if key in self.records:
                return {"refuse": True, "reason": "record-exists"}
            self.records[key] = {
                "nonce": secrets.token_hex(16),
                "threadId": thread_id if isinstance(thread_id, str) else None,
                "reattested": False,
            }
        return {"recorded": True}

    def _handle_attest_or_start(self, conn, kind, frame, pid, uid, started, after):
        if kind == "attest":
            self._answer(conn, self.attest_answer(uid, frame))
        else:
            self._answer(conn, self.start_answer(frame, pid, uid, started, after))

    def _apply_loop(self):
        while not self._stop.is_set():
            try:
                proposal = self._proposals.get(timeout=0.2)
            except queue.Empty:
                continue
            try:
                self._resolver.request("apply", proposal=proposal)
            except ResolverError as error:
                sys.stderr.write("himmel-pa: apply failed: %s\n" % error)
