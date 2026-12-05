import json
import os
import pwd
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
PKG = os.path.dirname(HERE)
SRC = os.environ.get("HIMMEL_PA_SRC", os.path.join(PKG, "src")) .rstrip("/")
sys.path.insert(0, SRC)

import broker as broker_module  # noqa: E402

HARNESS = os.path.join(HERE, "resolver-harness.mjs")
WRAPPER = "/opt/himmel/t3-claude-wrapper.sh"
UID = os.getuid()
HOME = pwd.getpwuid(UID).pw_dir
REAL_ROOTS = [os.path.join(HOME, ".local", "state"), "/run/user/%d" % UID, os.path.join(HOME, ".claude"), os.path.join(HOME, ".t3")]
SERVER_PID, SERVER_START = 100, 1000


def wait_for(predicate, seconds=5.0):
    end = time.time() + seconds
    while time.time() < end:
        if predicate():
            return True
        time.sleep(0.02)
    return False


def make_run(run_id, **overrides):
    run = {
        "runId": run_id,
        "role": "chief",
        "logicalName": run_id + "-chief",
        "generation": 1,
        "predecessorRunId": None,
        "parentRunId": None,
        "t3": {"hostId": "host-1", "projectId": "project-1", "threadId": "thread-" + run_id},
        "provider": {"kind": "claude", "instanceId": "claudeAgent_fixture", "conversationId": "conv-" + run_id},
        "lastProcess": {"pid": 1, "procStart": "1", "pidDomain": None, "seenAt": "2026-11-24T21:00:00Z"},
        "state": "registered",
        "stateReason": None,
        "registeredAt": "2026-11-24T20:58:00Z",
        "updatedAt": "2026-11-24T21:00:00Z",
    }
    run.update(overrides)
    return run


class World:
    def __init__(self):
        base = os.environ.get("TMPDIR") or tempfile.gettempdir()
        self.root = tempfile.mkdtemp(prefix="himmel-pa-py-", dir=base)
        real = os.path.realpath(self.root)
        for root in REAL_ROOTS:
            if real == root or real.startswith(root + os.sep):
                raise RuntimeError("fixture under a real directory: " + real)
        self.registry_dir = os.path.join(self.root, "managed-runs")
        self.registry = os.path.join(self.registry_dir, "registry.json")
        self.sessions = os.path.join(self.root, "sessions")
        self.proc = os.path.join(self.root, "proc")
        self.t3 = os.path.join(self.root, "t3", "userdata")
        self.runtime = os.path.join(self.root, "run", "pa-broker")
        os.makedirs(self.registry_dir, mode=0o700)
        os.makedirs(self.sessions)
        os.makedirs(os.path.join(self.proc, "sys", "kernel", "random"))
        os.makedirs(os.path.join(self.t3, "provider-processes"))
        os.makedirs(self.runtime, mode=0o700)
        with open(os.path.join(self.proc, "sys", "kernel", "random", "boot_id"), "w") as handle:
            handle.write("boot-1\n")
        self.add_proc(SERVER_PID, 1, SERVER_START, ["/usr/bin/t3", "serve"])
        with open(os.path.join(self.t3, "provider-processes", "owner.json"), "w") as handle:
            json.dump({"version": 1, "hostname": "host-1", "owner": {"pid": SERVER_PID, "startTime": "boot-1:%d" % SERVER_START}, "processes": []}, handle)
        self.runs = {}

    def cleanup(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def add_proc(self, pid, ppid, start, cmdline=()):
        directory = os.path.join(self.proc, str(pid))
        os.makedirs(directory, exist_ok=True)
        with open(os.path.join(directory, "stat"), "w") as handle:
            handle.write("%d (proc) S %d %s\n" % (pid, ppid, " ".join(["0"] * 17 + [str(start)])))
        with open(os.path.join(directory, "status"), "w") as handle:
            handle.write("Name:\tproc\nUid:\t%d\t%d\t%d\t%d\n" % (UID, UID, UID, UID))
        with open(os.path.join(directory, "cmdline"), "wb") as handle:
            handle.write(b"".join(part.encode() + b"\0" for part in cmdline))

    def add_session(self, pid, session_id, start, entrypoint="t3-code"):
        with open(os.path.join(self.sessions, "%d.json" % pid), "w") as handle:
            json.dump({"pid": pid, "sessionId": session_id, "procStart": str(start), "entrypoint": entrypoint, "pidDomain": "linux:fixture:pid:[1]"}, handle)

    def add_provider(self, pid, conv, start=None, ppid=SERVER_PID, cmd=None):
        start = pid * 10 if start is None else start
        self.add_proc(pid, ppid, start, cmd or ["/usr/bin/claude", "--resume", conv])
        self.add_session(pid, conv, start)
        return start

    def set_registry(self, runs):
        self.runs = runs
        with open(self.registry, "w") as handle:
            json.dump({"schema": 1, "revision": 7, "runs": runs}, handle)
        os.chmod(self.registry, 0o600)

    def read_registry(self):
        with open(self.registry) as handle:
            return json.load(handle)

    def harness_cmd(self, hold_dir=None, hold_ms=4000, with_paths=True):
        cmd = ["node", HARNESS]
        if with_paths:
            cmd += ["--registry", self.registry, "--sessions", self.sessions, "--proc-root", self.proc, "--t3-userdata", self.t3, "--runtime-dir", self.runtime]
        if hold_dir:
            cmd += ["--hold-dir", hold_dir, "--hold-ms", str(hold_ms)]
        return cmd

    def make_broker(self, hold_dir=None, **kwargs):
        options = dict(runtime_dir=self.runtime, wrapper_path=WRAPPER, proc_root=self.proc)
        options.update(kwargs)
        return broker_module.Broker(self.harness_cmd(hold_dir), **options)


def serve_in_thread(broker):
    thread = threading.Thread(target=broker.serve_forever, daemon=True)  # t13b-ok: test harness thread that ends with the test process
    thread.start()
    path = os.path.join(broker.runtime_dir(), "broker.sock")
    if not wait_for(lambda: os.path.exists(path)):
        raise RuntimeError("broker did not bind")
    time.sleep(0.2)
    return thread, path


def frame_bytes(payload):
    body = json.dumps(payload).encode()
    return struct.pack(">I", len(body)) + body


def read_answer(conn):
    data = b""
    while len(data) < 4:
        chunk = conn.recv(4 - len(data))
        if not chunk:
            return None
        data += chunk
    (length,) = struct.unpack(">I", data)
    body = b""
    while len(body) < length:
        chunk = conn.recv(length - len(body))
        if not chunk:
            break
        body += chunk
    return json.loads(body)


def exchange(path, raw, timeout=5):
    conn = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    conn.settimeout(timeout)
    conn.connect(path)
    try:
        conn.sendall(raw)
        return read_answer(conn)
    finally:
        conn.close()


def send(path, payload, timeout=5):
    return exchange(path, frame_bytes(payload), timeout)


CLIENT = r"""
import json, os, socket, struct, sys, time
path, go, frame = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
conn = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
if len(sys.argv) > 4:
    conn.connect(path)
while not os.path.exists(go):
    time.sleep(0.01)
if len(sys.argv) <= 4:
    conn.connect(path)
body = json.dumps(frame).encode()
conn.sendall(struct.pack('>I', len(body)) + body)
head = conn.recv(4)
(length,) = struct.unpack('>I', head)
data = b''
while len(data) < length:
    data += conn.recv(length - len(data))
print(data.decode())
"""


def spawn_client(world, path, go, provider_pid, frame=None, start=None):
    child = subprocess.Popen([sys.executable, "-I", "-c", CLIENT, path, go, json.dumps(frame or {"type": "call"})], stdout=subprocess.PIPE, text=True)
    world.add_proc(child.pid, provider_pid, 5000000 + child.pid if start is None else start, ["node", "shim.mjs"])
    return child


def read_bytes(path):
    with open(path, "rb") as handle:
        return handle.read()


def collect(child):
    out, _ = child.communicate(timeout=15)
    return json.loads(out.strip().splitlines()[-1])


class BrokerCase(unittest.TestCase):
    def setUp(self):
        self.world = World()
        self.brokers = []
        self.children = []

    def tearDown(self):
        for child in self.children:
            if child.poll() is None:
                child.kill()
            child.wait()
            for stream in (child.stdin, child.stdout, child.stderr):
                if stream is not None:
                    stream.close()
        for broker in self.brokers:
            broker.shutdown()
        self.world.cleanup()

    def serve(self, **kwargs):
        broker = self.world.make_broker(**kwargs)
        self.brokers.append(broker)
        _, path = serve_in_thread(broker)
        return broker, path

    def call_from(self, path, provider_pid, frame=None):
        go = os.path.join(self.world.root, "go-%d" % len(self.children))
        child = spawn_client(self.world, path, go, provider_pid, frame)
        self.children.append(child)
        open(go, "w").close()
        return collect(child)

    def standard(self, conv="conv-run-1", runs=None):
        self.world.add_provider(200, conv)
        self.world.set_registry(runs or {"run-1": make_run("run-1")})


class FrameTests(BrokerCase):
    def test_g3_peer_credentials_over_a_socketpair(self):
        left, right = socket.socketpair()
        try:
            self.assertEqual(broker_module.Broker.peer_credentials(left)[0], os.getpid())
        finally:
            left.close()
            right.close()

    def test_r13_oversized_slow_and_second_frames_are_frame_invalid(self):
        broker, path = self.serve(frame_timeout_s=0.5)
        oversized = struct.pack(">I", 70000) + b"x" * 100
        self.assertEqual(exchange(path, oversized), {"refuse": True, "reason": "frame-invalid"})
        self.assertEqual(exchange(path, b"\x00\x00"), {"refuse": True, "reason": "frame-invalid"})
        two = frame_bytes({"type": "attest", "pid": 1, "procStart": "1"}) * 2
        self.assertEqual(exchange(path, two), {"refuse": True, "reason": "frame-invalid"})
        self.assertEqual(send(path, {"type": "bogus"}), {"refuse": True, "reason": "frame-invalid"})

    def test_r13_a_trickled_frame_hits_the_whole_frame_deadline(self):
        broker, path = self.serve(frame_timeout_s=0.6)
        conn = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        conn.settimeout(5)
        conn.connect(path)
        started = time.time()
        try:
            for byte in frame_bytes({"type": "attest", "pid": 1, "procStart": "1"}):
                conn.sendall(bytes([byte]))
                time.sleep(0.2)
                conn.setblocking(False)
                try:
                    if conn.recv(1, socket.MSG_PEEK):
                        break
                except BlockingIOError:
                    pass
                conn.settimeout(5)
        except OSError:
            pass
        conn.settimeout(5)
        self.assertEqual(read_answer(conn), {"refuse": True, "reason": "frame-invalid"})
        self.assertLess(time.time() - started, 3)
        conn.close()

    def test_shutdown_stops_the_accept_loop(self):
        broker = self.world.make_broker()
        self.brokers.append(broker)
        thread, _ = serve_in_thread(broker)
        broker.shutdown()
        thread.join(timeout=3)
        self.assertFalse(thread.is_alive())

    def test_r49_attest_answers_one_bit_and_a_thread_and_never_a_nonce(self):
        broker, path = self.serve()
        start = self.world.add_provider(210, "conv-x")
        broker.startup()
        held = send(path, {"type": "attest", "pid": 210, "procStart": str(start)})
        self.assertEqual(held, {"held": True, "threadId": None})
        self.assertEqual(send(path, {"type": "attest", "pid": 210, "procStart": "1"}), {"held": False, "threadId": None})
        self.assertEqual(send(path, {"type": "attest", "pid": 999, "procStart": str(start)}), {"held": False, "threadId": None})
        self.assertEqual(broker.attest_answer(UID + 1, {"type": "attest", "pid": 210, "procStart": str(start)}), {"refuse": True, "reason": "frame-invalid"})

    def test_r49_the_applier_refuses_when_the_broker_is_unreachable(self):
        self.standard()
        self.world.set_registry({"run-1": make_run("run-1", state="fenced", stateReason="two-resumers")})
        before = read_bytes(self.world.registry)
        broker = self.world.make_broker()
        self.brokers.append(broker)
        answer = broker.resolver().request("apply", proposal={"kind": "unfence", "runId": "run-1"})
        self.assertEqual(answer.get("reason"), "broker-unavailable")
        self.assertEqual(read_bytes(self.world.registry), before)


class RuntimeDirTests(BrokerCase):
    def refused(self, broker):
        with self.assertRaises(broker_module.BrokerRefused) as caught:
            broker.serve_forever()
        return caught.exception.reason

    def test_r14_platform_and_runtime_dir_refusals(self):
        self.assertEqual(self.refused(self.world.make_broker(platform="darwin")), "unsupported-platform")
        os.chmod(self.world.runtime, 0o755)
        self.assertEqual(self.refused(self.world.make_broker()), "runtime-dir-unsafe")
        os.chmod(self.world.runtime, 0o700)
        link = os.path.join(self.world.root, "linked")
        os.symlink(self.world.runtime, link)
        self.assertEqual(self.refused(self.world.make_broker(runtime_dir=link)), "runtime-dir-unsafe")
        env = {k: v for k, v in os.environ.items() if k != "XDG_RUNTIME_DIR"}
        unset = broker_module.Broker(self.world.harness_cmd(with_paths=False), proc_root=self.world.proc, resolver_env=env)
        self.brokers.append(unset)
        self.assertEqual(self.refused(unset), "runtime-dir-unsafe")

    def test_r53_a_stale_object_at_the_socket_path_is_refused(self):
        path = os.path.join(self.world.runtime, "broker.sock")
        open(path, "w").close()
        self.assertEqual(self.refused(self.world.make_broker()), "runtime-dir-unsafe")
        os.unlink(path)
        self.assertEqual(self.refused(self.world.make_broker(uid=UID + 1)), "runtime-dir-unsafe")

    def test_r52_the_broker_asks_paths_for_its_runtime_dir(self):
        runtime = "/run/user/%d" % UID
        cases = [
            ({"XDG_RUNTIME_DIR": runtime}, runtime + "/himmel/pa-broker"),
            ({}, "runtime-dir-unsafe"),
            ({"XDG_RUNTIME_DIR": "/elsewhere"}, "runtime-dir-unsafe"),
            ({"XDG_RUNTIME_DIR": runtime, "XDG_STATE_HOME": "/elsewhere"}, "state-dir-nondefault"),
            ({"XDG_RUNTIME_DIR": runtime, "HOME": "/elsewhere"}, runtime + "/himmel/pa-broker"),
        ]
        for extra, expected in cases:
            env = {k: v for k, v in os.environ.items() if k not in ("XDG_RUNTIME_DIR", "XDG_STATE_HOME", "HOME")}
            env.update(extra)
            broker = broker_module.Broker(self.world.harness_cmd(with_paths=False), resolver_env=env)
            self.brokers.append(broker)
            try:
                actual = broker.runtime_dir()
            except broker_module.BrokerRefused as refused:
                actual = refused.reason
            self.assertEqual(actual, expected, extra)
            shim = subprocess.run(
                ["node", "--input-type=module", "-e", "import { defaultSocketPath } from '%s/shim.mjs'; console.log(defaultSocketPath(process.env));" % SRC],
                env=env, capture_output=True, text=True,
            ).stdout.strip()
            self.assertEqual(shim, expected + "/broker.sock" if expected.startswith("/") else "null", extra)


class RecordTests(BrokerCase):
    def start_peer(self, broker_path, cmdline, ppid=SERVER_PID, thread=None):
        self.world.add_proc(os.getpid(), ppid, 777, cmdline)
        frame = {"type": "start"}
        if thread:
            frame["threadId"] = thread
        return send(broker_path, frame)

    def test_r33_startup_reattest_admits_only_exact_t3_claude_children(self):
        self.world.add_provider(210, "conv-a")
        self.world.add_proc(250, 1, 2500, ["/bin/zsh"])
        self.world.add_provider(220, "conv-b", ppid=250)
        self.world.add_provider(230, "conv-c", cmd=["/usr/bin/vim"])
        broker = self.world.make_broker()
        self.brokers.append(broker)
        broker.startup()
        self.assertEqual(sorted(broker.records), [(210, "2100")])
        self.assertTrue(broker.records[(210, "2100")]["reattested"])

    def test_r8_no_record_no_call_and_a_non_t3_start_frame_gets_none(self):
        self.standard()
        self.world.add_session(200, "conv-run-1", 2000, entrypoint="cli")
        broker, path = self.serve()
        answer = self.call_from(path, 200)
        self.assertEqual(answer["reason"], "nonce-missing")
        broker.records[(299, "1")] = {"nonce": "n", "threadId": None, "reattested": False}
        self.assertEqual(self.call_from(path, 200)["reason"], "nonce-missing")
        self.world.add_proc(250, 1, 2500, ["/bin/zsh"])
        refused = self.start_peer(path, [WRAPPER, "claude"], ppid=250)
        self.assertEqual(refused["reason"], "parent-not-t3")
        self.assertNotIn((os.getpid(), "777"), broker.records)

    def test_admission_needs_an_affirmative_answer(self):
        class Stub:
            def __init__(self, answer):
                self.answer = answer

            def request(self, verb, **fields):
                return self.answer

            def close(self):
                pass

        broker = self.world.make_broker()
        self.brokers.append(broker)
        for answer in [{}, {"ok": False}, {"ok": 1}, {"ok": "yes"}, ["ok"], "ok", {"refuse": True}, {"refuse": True, "reason": 7}, {"ok": True, "refuse": True}, {"ok": True, "refuse": False}]:
            broker._resolver = Stub(answer)
            self.assertEqual(
                broker.start_answer({"threadId": "t"}, 4242, UID, "9", "9"),
                {"refuse": True, "reason": "unavailable"},
                answer,
            )
        broker._resolver = Stub({"refuse": True, "reason": "wrapper-mismatch"})
        self.assertEqual(broker.start_answer({}, 4242, UID, "9", "9"), {"refuse": True, "reason": "wrapper-mismatch"})
        self.assertEqual(broker.records, {})
        broker._resolver = Stub({"ok": True})
        self.assertEqual(broker.start_answer({"threadId": "t"}, 4242, UID, "9", "9"), {"recorded": True})
        self.assertIn((4242, "9"), broker.records)
        broker._resolver = None

    def test_resolver_close_reaps_the_child_and_closes_its_streams(self):
        client = broker_module.ResolverClient(self.world.harness_cmd())
        self.assertIsInstance(client.request("paths"), dict)
        proc, reader = client._proc, client._reader
        client.close()
        self.assertIsNotNone(proc.poll())
        self.assertTrue(proc.stdin.closed)
        self.assertTrue(proc.stdout.closed)
        self.assertFalse(reader.is_alive())

    def test_a_failed_reattestation_stops_startup(self):
        class Stub:
            def __init__(self, answer):
                self.answer = answer

            def request(self, verb, **fields):
                if isinstance(self.answer, Exception):
                    raise self.answer
                return self.answer

            def close(self):
                pass

        broker = self.world.make_broker()
        self.brokers.append(broker)
        for answer in [{"refuse": True, "reason": "unavailable"}, {}, {"pairs": "x"}, {"pairs": [], "refuse": True}, broker_module.ResolverError("no answer")]:
            broker._resolver = Stub(answer)
            with self.assertRaises(broker_module.BrokerRefused) as caught:
                broker.startup()
            self.assertEqual(str(caught.exception), "reattest-unavailable")
        self.assertEqual(broker.records, {})
        broker._resolver = Stub({"pairs": []})
        broker.startup()
        broker._resolver = Stub({"pairs": [{"pid": 7, "procStart": 8, "threadId": "t"}]})
        broker.startup()
        self.assertIn((7, "8"), broker.records)

    def test_r53_start_frame_gates(self):
        broker, path = self.serve()
        self.assertEqual(self.start_peer(path, ["/usr/bin/other", "claude"])["reason"], "wrapper-mismatch")
        self.assertNotIn((os.getpid(), "777"), broker.records)
        recorded = self.start_peer(path, [WRAPPER, "claude"], thread="thread-run-1")
        self.assertEqual(recorded, {"recorded": True})
        self.assertEqual(self.start_peer(path, [WRAPPER, "claude"])["reason"], "record-exists")
        self.assertEqual(len([k for k in broker.records if k[0] == os.getpid()]), 1)
        self.world.add_proc(os.getpid(), SERVER_PID, 778, ["/bin/bash", WRAPPER, "claude"])
        self.assertEqual(send(path, {"type": "start"}), {"recorded": True})

    def test_r53_a_forged_owner_record_in_the_brokers_env_admits_nobody(self):
        forged = os.path.join(self.world.root, "forged", "provider-processes")
        os.makedirs(forged)
        self.world.add_proc(260, 1, 2600, ["/bin/zsh"])
        with open(os.path.join(forged, "owner.json"), "w") as handle:
            json.dump({"owner": {"pid": 260, "startTime": "boot-1:2600"}}, handle)
        previous = {k: os.environ.get(k) for k in ("HOME", "T3_USERDATA")}
        os.environ["HOME"] = os.path.join(self.world.root, "forged")
        os.environ["T3_USERDATA"] = os.path.dirname(forged)
        try:
            broker, path = self.serve()
            self.world.add_proc(os.getpid(), 260, 777, [WRAPPER, "claude"])
            self.assertEqual(send(path, {"type": "start"})["reason"], "parent-not-t3")
            self.assertNotIn((os.getpid(), "777"), broker.records)
        finally:
            for key, value in previous.items():
                if value is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = value

    def test_r34_a_record_alone_never_grants_a_call(self):
        self.world.set_registry({"run-1": make_run("run-1")})
        broker, path = self.serve()
        self.world.add_proc(os.getpid(), SERVER_PID, 777, [WRAPPER, "claude"])
        self.assertEqual(send(path, {"type": "start", "threadId": "thread-other"}), {"recorded": True})
        self.world.add_proc(os.getpid(), SERVER_PID, 777, ["/usr/bin/claude", "--resume", "conv-other"])
        self.world.add_session(os.getpid(), "conv-other", 777)
        answer = self.call_from(path, os.getpid())
        self.assertTrue(answer["refuse"])
        self.assertEqual(answer["reason"], "not-registered")

    def test_r10_a_start_time_that_moves_during_the_frame_is_process_changed(self):
        self.standard()
        broker, path = self.serve()
        go = os.path.join(self.world.root, "slow-go")
        child = subprocess.Popen([sys.executable, "-I", "-c", CLIENT, path, go, '{"type": "call"}', "slow"], stdout=subprocess.PIPE, text=True)
        self.children.append(child)
        self.world.add_proc(child.pid, 200, 5000001, ["node", "shim.mjs"])
        time.sleep(0.5)
        self.world.add_proc(child.pid, 200, 5000002, ["node", "shim.mjs"])
        open(go, "w").close()
        answer = collect(child)
        self.assertEqual(answer["reason"], "process-changed")


class ThroughTheResolver(BrokerCase):
    def test_g2_the_call_answer_holds_only_a_reason_and_a_proposal(self):
        self.standard()
        self.world.add_provider(200, "conv-new")
        broker, path = self.serve()
        broker.records[(200, "2000")]["threadId"] = "thread-run-1"
        answer = self.call_from(path, 200)
        self.assertEqual(sorted(answer), ["proposal", "reason", "refuse"])
        self.assertNotIn("nonce", json.dumps(answer))

    def test_g1_a_clean_call_is_accepted_and_the_answer_has_no_nonce(self):
        self.standard()
        broker, path = self.serve()
        answer = self.call_from(path, 200, {"type": "call", "pid": 12345, "runId": "run-9", "role": "worker"})
        self.assertEqual(answer, {"accept": True, "run": {"runId": "run-1", "role": "chief", "logicalName": "run-1-chief", "generation": 1}})
        self.assertEqual(broker.call_count, 1)
        for record in broker.records.values():
            self.assertNotIn(record["nonce"], json.dumps(answer))

    def test_i9_the_start_answer_holds_no_nonce(self):
        broker, path = self.serve()
        self.world.add_proc(os.getpid(), SERVER_PID, 777, [WRAPPER, "claude"])
        answer = send(path, {"type": "start"})
        self.assertEqual(answer, {"recorded": True})

    def test_r56_the_applier_attest_start_frames_and_ids_hold_under_16_calls(self):
        runs = {"run-0": make_run("run-0", state="fenced", stateReason="two-resumers")}
        for index in range(1, 17):
            runs["run-%d" % index] = make_run("run-%d" % index)
        for index in range(17):
            self.world.add_provider(1000 + index, "conv-run-%d" % index)
        self.world.set_registry(runs)
        hold = os.path.join(self.world.root, "hold")
        os.makedirs(hold)
        broker, path = self.serve(hold_dir=hold)
        go = os.path.join(self.world.root, "go-all")
        clients = [spawn_client(self.world, path, go, 1000 + index) for index in range(17)]
        self.children.extend(clients)
        open(go, "w").close()
        self.assertTrue(wait_for(lambda: len([n for n in os.listdir(hold) if n.startswith("held-")]) >= 16, 10))
        started = time.time()
        self.assertEqual(send(path, {"type": "attest", "pid": 1001, "procStart": "10010"}, 1)["held"], True)
        self.world.add_proc(os.getpid(), SERVER_PID, 777, [WRAPPER, "claude"])
        self.assertEqual(send(path, {"type": "start"}, 1), {"recorded": True})
        self.assertLess(time.time() - started, 1.0)
        held = sorted(int(n.split("-")[1]) for n in os.listdir(hold) if n.startswith("held-"))
        chief = clients[0]
        for request_id in reversed(held):
            open(os.path.join(hold, "release-%d" % request_id), "w").close()
            time.sleep(0.02)
        answers = []
        for index, child in enumerate(clients):
            answers.append((index, collect(child)))
        for index, answer in answers:
            if index == 0:
                self.assertEqual(answer["reason"], "fenced")
            else:
                self.assertEqual(answer["run"]["runId"], "run-%d" % index)
        for pending in range(1, 40):
            open(os.path.join(hold, "release-%d" % pending), "w").close()
        self.assertTrue(wait_for(lambda: self.world.read_registry()["runs"]["run-0"]["state"] == "registered", 10))
        self.assertEqual(chief.returncode, 0)

    def test_r56_a_held_apply_delays_no_resolve(self):
        runs = {"run-0": make_run("run-0", state="fenced", stateReason="two-resumers"), "run-1": make_run("run-1")}
        for index in range(2):
            self.world.add_provider(1000 + index, "conv-run-%d" % index)
        self.world.set_registry(runs)
        broker, path = self.serve()
        lock_path = os.path.join(self.world.registry_dir, ".lock")
        holder = subprocess.Popen(["/usr/bin/flock", "-F", lock_path, "sleep", "30"])
        self.children.append(holder)
        time.sleep(0.4)
        self.assertEqual(self.call_from(path, 1000)["reason"], "fenced")
        time.sleep(0.4)
        started = time.time()
        answer = self.call_from(path, 1001)
        self.assertEqual(answer["run"]["runId"], "run-1")
        self.assertLess(time.time() - started, 1.0)
        holder.kill()

    def test_g1_once_through_the_shim_sends_exactly_one_call_frame(self):
        self.standard()
        broker, path = self.serve()
        shim = subprocess.Popen(
            ["node", "--input-type=module", "-e", "import { serveShim } from '%s/shim.mjs'; await serveShim(process.stdin, process.stdout, { socketPath: process.argv[1] });" % SRC, path],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
        )
        self.children.append(shim)
        self.world.add_proc(shim.pid, 200, 5000000 + shim.pid, ["node", "shim.mjs"])
        shim.stdin.write("null\n")
        shim.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}}) + "\n")
        shim.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "whoami", "arguments": {"type": "attest", "pid": 1, "procStart": "1", "runId": "run-9"}}}) + "\n")
        shim.stdin.flush()
        shim.stdin.close()
        lines = [json.loads(line) for line in shim.stdout.read().splitlines()]
        self.assertEqual(lines[0]["error"]["code"], -32600)
        result = next(line["result"] for line in lines if line["id"] == 2)
        answer = json.loads(result["content"][0]["text"])
        self.assertEqual(answer["run"]["runId"], "run-1")
        self.assertFalse(result["isError"])
        self.assertEqual(broker.call_count, 1)


if __name__ == "__main__":
    unittest.main()
