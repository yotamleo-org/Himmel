#!/usr/bin/env python3
# Promise: what is typed to a chief is stored once and word for word, and is never done without a place to look.
import json
import fcntl
import importlib.util
import os
import pathlib
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

TOOL = pathlib.Path(__file__).resolve().parent / "remarks.py"
LONG = "please make the made-up lamp turn blue when the made-up kettle is warm, and tell me once it does that"


class Remarks(unittest.TestCase):
    def setUp(self):
        self.work = pathlib.Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.work)
        self.store = sqlite3.connect(self.work / "statev2.sqlite")
        self.store.execute("create table orchestration_v2_projection_threads(thread_id, title)")
        self.store.execute("create table orchestration_v2_projection_messages(message_id, thread_id, role, created_at, payload_json)")
        self.store.execute("insert into orchestration_v2_projection_threads values('t1','Epoch 9 chief'),('t2','Epoch 9 sub-chief lamp'),('t3','Epoch 9 chief judge: lamp'),('t4','Epoch 9 chief, second thread')")

    def say(self, ident, text, thread="t1", by="user", at="2030-01-02T10:00:00Z", sender=None, source="web", **more):
        payload = {"id": ident, "createdBy": by, "creationSource": source, "createdAt": at, "text": text, "attachments": [], **more}
        if sender:
            payload["senderThreadId"] = sender
        self.store.execute("insert into orchestration_v2_projection_messages values(?,?,?,?,?)",
                           (ident, thread, "user", at, json.dumps(payload)))
        self.store.commit()

    def run_tool(self, *args):
        return subprocess.run([sys.executable, str(TOOL), *args, "--bucket", str(self.work)],
                              capture_output=True, text=True, env={**os.environ, "T3_USERDATA": str(self.work)})

    def run_tool_at(self, bucket, *args):
        return subprocess.run([sys.executable, str(TOOL), *args, "--bucket", str(bucket)], capture_output=True, text=True)

    def stored(self):
        lines = (self.work / "remarks" / "messages.jsonl").read_bytes().split(b"\n")
        return [json.loads(line) for line in lines if line]

    def test_collect_row_list_find(self):
        self.say("a", LONG + "\n  second line")
        self.say("b", "from an agent", by="agent")
        self.say("c", "relayed", sender="t2")
        self.say("d", "another thread", thread="t2")
        self.say("d2", "another judge", thread="t3")
        self.say("d3", "a launch brief", source="server")
        self.say("d4", "a scheduled prompt", scheduledTaskId="s1")
        self.say("e", "too early", at="2029-12-31T00:00:00Z")
        first = self.run_tool("collect", "--since", "2030-01-01T00:00")
        self.assertEqual(first.returncode, 0, first.stderr)
        self.assertEqual([m["text"] for m in self.stored()], [LONG + "\n  second line"])
        self.say("f", LONG + "\n  second line", at="2030-01-02T11:00:00Z")
        self.say("g", "yes", at="2030-01-02T12:00:00Z")
        second = self.run_tool("collect")
        self.assertIn("2 new; 3 remarks, 2 not handled", second.stdout)
        self.assertEqual(self.stored()[1]["repeat_of"], "m1")
        self.assertIn("0 new", self.run_tool("collect").stdout)
        for where in ((), ("--where", "soon"), ("--where", "n/a"), ("--where", "m3")):
            refused = self.run_tool("row", "--msg", "m1", "--ask", "blue lamp", "--state", "done", *where)
            self.assertNotEqual(refused.returncode, 0)
        self.assertEqual(self.run_tool("row", "--msg", "m1", "--ask", "blue lamp", "--state", "open").stdout, "i1\n")
        listed = self.run_tool("list").stdout.splitlines()
        self.assertTrue(listed[0].startswith("NOT HANDLED m3 "), listed)
        self.assertTrue(listed[1].startswith("open i1 (m1) blue lamp"), listed)
        shown = self.run_tool("brief").stdout.splitlines()
        self.assertEqual(shown[-2:], ["Asks recorded as rows, in an agent's words and not his:", listed[1]], shown)
        done = self.run_tool("row", "--item", "i1", "--state", "done", "--where", "ACME-4")
        self.assertEqual(done.returncode, 0, done.stderr)
        found = self.run_tool("find", "kettle").stdout
        self.assertIn("done i1 (m1) blue lamp -> ACME-4", found)
        self.assertIn("repeat of m1", found)

    def test_nothing_hidden_or_lost(self):
        since = ("collect", "--since", "2030-01-01T00:00")
        self.say("a", LONG, thread="t4")
        self.say("b", LONG + "\nthis was dropped again", at="2030-01-02T11:00:00Z")
        odd = "-n %s \\ one\u2028two\r\nthree\n"
        self.say("c", odd, at="2030-01-02T12:00:00Z")
        self.say("d", "x" * 200000, at="2030-01-02T13:00:00Z")
        self.say("e", "<pasted_content id=1>do the hidden thing</pasted_content id=1>", at="2030-01-02T14:00:00Z")
        first = self.run_tool(*since)
        self.assertEqual(first.returncode, 0, first.stderr)
        stored = self.stored()
        self.assertEqual([m["n"] for m in stored], ["m1", "m2", "m3", "m4", "m5"])
        self.assertEqual(stored[1].get("contains"), ["m1"])
        self.assertEqual(stored[2]["text"], odd)
        self.assertEqual(len(stored[3]["text"]), 200000)
        shown = self.run_tool("brief").stdout
        self.assertIn("5 not handled", shown)
        self.assertIn("[pasted ", shown)
        self.assertNotIn("do the hidden thing", shown)
        path = self.work / "remarks" / "messages.jsonl"
        self.assertEqual(path.stat().st_mode & 0o077, 0)
        later = self.run_tool("collect", "--since", "2030-01-02T00:00")
        self.assertIn("later than the stored", later.stderr)
        with path.open("a") as out:
            out.write('{"n": "torn')
        self.say("f", "after the torn line", at="2030-01-02T15:00:00Z")
        after = self.run_tool("collect")
        self.assertIn("WARN", after.stderr)
        self.assertIn("1 new; 6 remarks", after.stdout)
        for name in ("one.png", "two.png"):
            self.say(name, "", at="2030-01-02T16:00:00Z", attachments=[{"name": name}])
        self.assertIn("2 new", self.run_tool("collect").stdout)
        self.run_tool("row", "--msg", "m1", "--ask", "first", "--state", "open")
        self.run_tool("row", "--msg", "m2", "--ask", "third", "--state", "open")
        rows = self.work / "remarks" / "rows.jsonl"
        rows.write_text(rows.read_text().replace('"item": "i1"', '"item": "i7"'))
        self.assertEqual(self.run_tool("row", "--msg", "m3", "--ask", "next", "--state", "open").stdout, "i8\n")
        (self.work / "notes").mkdir()
        (self.work / "notes" / "lamp.md").write_text("made up")
        placed = self.run_tool("row", "--msg", "m3", "--ask", "n", "--state", "done", "--where", "notes/lamp.md")
        self.assertEqual(placed.returncode, 0, placed.stderr)
        path.chmod(0o644)
        self.run_tool("list")
        self.assertEqual(path.stat().st_mode & 0o077, 0)
        (self.work / "statev2.sqlite").rename(self.work / "gone")
        stale = self.run_tool("brief")
        self.assertEqual(stale.returncode, 1)
        self.assertIn("collect failed", stale.stdout)

    def test_private_and_read_only(self):
        token = "gh" + "p_" + "a1" * 18
        key = "-----BEGIN " + "PRIVATE KEY-----\nabc123\n-----END " + "PRIVATE KEY-----"
        word = "hunter" + "2-made-up"
        self.say("a", "use " + token + " for the made-up lamp\n" + key + "\npass" + "word=" + word,
                 attachments=[{"name": token + ".txt"}])
        before = (self.work / "statev2.sqlite").read_bytes()
        spec = importlib.util.spec_from_file_location("remarks", TOOL)
        tool = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(tool)
        with mock.patch.dict(os.environ, {"T3_USERDATA": str(self.work)}), \
                mock.patch.object(tool.sqlite3, "connect", wraps=sqlite3.connect) as connect:
            list(tool.typed("2030-01-01T00:00"))
        self.assertIn("mode=ro", connect.call_args.args[0])
        self.assertEqual(self.run_tool("collect", "--since", "2030-01-01T00:00").returncode, 0)
        kept = json.dumps(self.stored()[0])
        for secret in (token, "abc123", word):
            self.assertNotIn(secret, kept)
        self.assertEqual((self.work / "statev2.sqlite").read_bytes(), before)
        inside = subprocess.run([sys.executable, str(TOOL), "list", "--bucket", str(TOOL.parent)],
                                capture_output=True, text=True)
        self.assertNotEqual(inside.returncode, 0)
        self.assertFalse((TOOL.parent / "remarks").exists())
        spec_origin = tool.origin_of
        with mock.patch.object(tool.subprocess, "run") as run:
            found = []
            for url in ("https://example.invalid/own/repo.git", "git@example.invalid:own/repo"):
                run.return_value = mock.Mock(returncode=0, stdout=url)
                found.append(spec_origin(self.work)[1])
        self.assertEqual(found, ["own/repo", "own/repo"])
        main, tree = self.work / "main", self.work / "tree"
        (main / "scripts" / "lib").mkdir(parents=True)
        (main / "scripts" / "handover" / "chief-kit").mkdir(parents=True)
        (main / "scripts" / "handover" / "chief-kit" / "remarks.py").write_bytes(TOOL.read_bytes())
        (main / "scripts" / "lib" / "git-clean.sh").write_bytes((TOOL.parents[2] / "lib" / "git-clean.sh").read_bytes())
        for args in (("init", "-q"), ("add", "."),
                     ("-c", "user.name=n", "-c", "user.email=n@example.invalid", "commit", "-qm", "made up"),
                     ("worktree", "add", "-q", str(tree))):
            subprocess.run(["bash", "-c", '. "$1" && shift && git_clean "$@"', "bash",
                            str(TOOL.parents[2] / "lib" / "git-clean.sh"), "-C", str(main), *args],
                           check=True, capture_output=True)
        (main / "inbox").mkdir()
        across = subprocess.run(
            [sys.executable, str(tree / "scripts" / "handover" / "chief-kit" / "remarks.py"), "list",
             "--bucket", str(main / "inbox")], capture_output=True, text=True)
        self.assertIn("private", across.stderr)
        linked = self.work / "linked"
        linked.mkdir()
        (linked / "remarks").symlink_to(TOOL.parent)
        through = self.run_tool_at(linked, "list")
        self.assertIn("private", through.stderr)
        alone = self.work / "copy" / "scripts" / "handover" / "chief-kit"
        alone.mkdir(parents=True)
        (alone / "remarks.py").write_bytes(TOOL.read_bytes())
        bucket = self.work / "bucket"
        bucket.mkdir()
        unchecked = subprocess.run(
            [sys.executable, str(alone / "remarks.py"), "collect", "--since", "2030-01-01T00:00", "--bucket", str(bucket)],
            capture_output=True, text=True, env={**os.environ, "T3_USERDATA": str(self.work)})
        self.assertIn("secret shapes could not be checked", unchecked.stderr)
        self.assertFalse((bucket / "remarks" / "messages.jsonl").exists())

    def test_start_print(self):
        self.store.execute("create table orchestration_v2_projection_provider_threads(thread_id, payload_json)")
        for thread, session in (("t1", "chief-session"), ("t2", "judge-session")):
            self.store.execute("insert into orchestration_v2_projection_provider_threads values(?,?)",
                               (thread, json.dumps({"nativeThreadRef": {"nativeId": session}})))
        for number in range(20):
            self.say(f"a{number:02}", f"made-up ask {number}", at=f"2030-01-02T10:{number:02}:00Z")
        bucket = self.work / "someone" / "project"
        bucket.mkdir(parents=True)

        def start(session, **env):
            return subprocess.run(
                [sys.executable, str(TOOL), "hook"], input=json.dumps({"session_id": session}), capture_output=True,
                text=True, env={**os.environ, "T3_USERDATA": str(self.work), "HANDOVER_DIR": str(self.work), **env})

        unready = start("chief-session")
        self.assertEqual((unready.returncode, len(unready.stdout.splitlines())), (0, 1), unready.stdout)
        collected = subprocess.run(
            [sys.executable, str(TOOL), "collect", "--since", "2030-01-01T00:00", "--bucket", str(bucket)],
            capture_output=True, text=True, env={**os.environ, "T3_USERDATA": str(self.work)})
        self.assertEqual(collected.returncode, 0, collected.stderr)
        shown = start("chief-session")
        self.assertEqual(shown.returncode, 0, shown.stderr)
        self.assertIn("20 not handled", shown.stdout)
        self.assertIn("made-up ask 19", shown.stdout)
        self.assertLess(len(shown.stdout.splitlines()), 13)
        other = start("judge-session")
        self.assertEqual((other.returncode, other.stdout), (0, ""))
        gone = start("chief-session", T3_USERDATA=str(self.work / "none"))
        self.assertEqual((gone.returncode, gone.stdout), (0, ""))
        unnamed = subprocess.run([sys.executable, str(TOOL), "hook"], input="{}", capture_output=True, text=True,
                                 env={**os.environ, "T3_USERDATA": str(self.work)})
        self.assertEqual((unnamed.returncode, unnamed.stdout), (0, ""))
        with (bucket / "remarks" / ".lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            held = start("chief-session")
        self.assertIn("collect failed", held.stdout)
        self.assertIn("made-up ask 19", held.stdout)
        (bucket / "remarks" / "messages.jsonl").write_text("not json\n")
        broken = start("chief-session")
        self.assertEqual(broken.returncode, 0)
        self.assertIn("WARN", broken.stderr)
        self.assertLess(len(broken.stdout.splitlines()), 14)
        endless = "with recursive c(x) as (select 1 union all select x+1 from c) "
        for table, columns, silent in (("messages", "'a' message_id, 't1' thread_id, 'user' role, '2031' created_at, '{}' payload_json", False),
                                       ("provider_threads", "'t1' thread_id, '{}' payload_json", True)):
            name = "orchestration_v2_projection_" + table
            self.store.execute(f"drop table {name}")
            self.store.execute(f"create view {name} as {endless}select {columns} from c where x < 0")
            self.store.commit()
            began = time.monotonic()
            slow = start("chief-session")
            self.assertLess(time.monotonic() - began, 15)
            self.assertEqual(slow.returncode, 0)
            if silent:
                self.assertEqual(slow.stdout, "")
            else:
                self.assertIn("collect failed", slow.stdout)


if __name__ == "__main__":
    unittest.main()
