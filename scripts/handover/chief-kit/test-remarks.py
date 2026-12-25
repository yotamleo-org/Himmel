#!/usr/bin/env python3
# Promise: what is typed to a chief is stored once and word for word, and is never done without a place to look.
import json
import os
import pathlib
import sqlite3
import subprocess
import sys
import tempfile
import unittest

TOOL = pathlib.Path(__file__).resolve().parent / "remarks.py"
LONG = "please make the made-up lamp turn blue when the made-up kettle is warm, and tell me once it does that"


class Remarks(unittest.TestCase):
    def setUp(self):
        self.work = pathlib.Path(tempfile.mkdtemp())
        self.store = sqlite3.connect(self.work / "statev2.sqlite")
        self.store.execute("create table orchestration_v2_projection_threads(thread_id, title)")
        self.store.execute("create table orchestration_v2_projection_messages(message_id, thread_id, role, created_at, payload_json)")
        self.store.execute("insert into orchestration_v2_projection_threads values('t1','Epoch 9 chief'),('t2','E9 judge of the chief')")

    def say(self, ident, text, thread="t1", by="user", at="2030-01-02T10:00:00Z", sender=None):
        payload = {"id": ident, "createdBy": by, "createdAt": at, "text": text, "attachments": []}
        if sender:
            payload["senderThreadId"] = sender
        self.store.execute("insert into orchestration_v2_projection_messages values(?,?,?,?,?)",
                           (ident, thread, "user", at, json.dumps(payload)))
        self.store.commit()

    def run_tool(self, *args):
        return subprocess.run([sys.executable, str(TOOL), *args, "--bucket", str(self.work)],
                              capture_output=True, text=True, env={**os.environ, "T3_USERDATA": str(self.work)})

    def stored(self):
        return [json.loads(line) for line in (self.work / "remarks" / "messages.jsonl").read_text().splitlines()]

    def test_collect_row_list_find(self):
        self.say("a", LONG + "\n  second line")
        self.say("b", "from an agent", by="agent")
        self.say("c", "relayed", sender="t2")
        self.say("d", "another thread", thread="t2")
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
        for where in ((), ("--where", "soon")):
            refused = self.run_tool("row", "--msg", "m1", "--ask", "blue lamp", "--state", "done", *where)
            self.assertNotEqual(refused.returncode, 0)
        self.assertEqual(self.run_tool("row", "--msg", "m1", "--ask", "blue lamp", "--state", "open").stdout, "i1\n")
        listed = self.run_tool("list").stdout.splitlines()
        self.assertTrue(listed[0].startswith("NOT HANDLED m3 "), listed)
        self.assertTrue(listed[1].startswith("open i1 (m1) blue lamp"), listed)
        done = self.run_tool("row", "--item", "i1", "--state", "done", "--where", "ACME-4")
        self.assertEqual(done.returncode, 0, done.stderr)
        found = self.run_tool("find", "kettle").stdout
        self.assertIn("done i1 (m1) blue lamp -> ACME-4", found)
        self.assertIn("repeat of m1", found)

    def test_private_and_read_only(self):
        token = "gh" + "p_" + "a1" * 18
        self.say("a", "use " + token + " for the made-up lamp")
        before = (self.work / "statev2.sqlite").read_bytes()
        self.assertEqual(self.run_tool("collect", "--since", "2030-01-01T00:00").returncode, 0)
        self.assertNotIn(token, self.stored()[0]["text"])
        self.assertEqual((self.work / "statev2.sqlite").read_bytes(), before)
        inside = subprocess.run([sys.executable, str(TOOL), "list", "--bucket", str(TOOL.parent)],
                                capture_output=True, text=True)
        self.assertNotEqual(inside.returncode, 0)
        self.assertFalse((TOOL.parent / "remarks").exists())
        alone = self.work / "copy" / "scripts" / "handover" / "chief-kit"
        alone.mkdir(parents=True)
        (alone / "remarks.py").write_bytes(TOOL.read_bytes())
        bucket = self.work / "bucket"
        bucket.mkdir()
        unchecked = subprocess.run(
            [sys.executable, str(alone / "remarks.py"), "collect", "--since", "2030-01-01T00:00", "--bucket", str(bucket)],
            capture_output=True, text=True, env={**os.environ, "T3_USERDATA": str(self.work)})
        self.assertNotEqual(unchecked.returncode, 0)
        self.assertFalse((bucket / "remarks" / "messages.jsonl").exists())


if __name__ == "__main__":
    unittest.main()
