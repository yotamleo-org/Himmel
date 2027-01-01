#!/usr/bin/env python3
# Promise: what is typed to a chief is stored once and word for word, and is never done without a place to look.
import json
import fcntl
import functools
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

ROOT = pathlib.Path(__file__).resolve().parents[3]
HANDOVER = pathlib.Path("scripts/handover")
KIT = HANDOVER / "chief-kit"
WIRED = pathlib.Path("scripts/hooks/remarks-hook.sh")
PARTS = (HANDOVER / "remarks.py", KIT / "remarks.py", WIRED, *(pathlib.Path("scripts/lib") / name for name in (
    "git-clean.sh", "handover-layout.tsv", "handover-path.sh", "load-dotenv.sh", "redact.sh")))
LONG = "please make the made-up lamp turn blue when the made-up kettle is warm, and tell me once it does that"
LAUNCHED = "mcp:launch:0a1b2c"
DELEGATED = "thread:delegated-task:command%3Amcp%3Ademo-1.x_y"


class OldLimit(sqlite3.Connection):
    def execute(self, sql, values=()):
        if len(values) > 999:
            raise sqlite3.OperationalError("too many SQL variables")
        return super().execute(sql, values)


def git(path, *args):
    subprocess.run(["bash", "-c", '. "$1" && shift && git_clean "$@"', "bash", str(ROOT / "scripts/lib/git-clean.sh"),
                    "-C", str(path), *args], check=True, capture_output=True)


def repository(path, origin):
    path.mkdir(parents=True, exist_ok=True)
    git(path, "init", "-q")
    git(path, "remote", "add", "origin", f"https://example.invalid/{origin}.git")
    return path


def checkout(path):
    repository(path, "own/tool")
    for part in PARTS:
        (path / part).parent.mkdir(parents=True, exist_ok=True)
        (path / part).write_bytes((ROOT / part).read_bytes())
    git(path, "add", ".")
    git(path, "-c", "user.name=n", "-c", "user.email=n@example.invalid", "commit", "-qm", "made up")
    return path / HANDOVER / "remarks.py"


class Remarks(unittest.TestCase):
    def setUp(self):
        self.work = pathlib.Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, self.work)
        self.home = self.work / "home"
        self.home.mkdir()
        repository(self.work, "someone/state")
        self.tool = checkout(self.work / "main")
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
        return self.run_tool_at(self.work, *args)

    def run_tool_at(self, bucket, *args, tool=None, **env):
        return subprocess.run([sys.executable, str(tool or self.tool), *args, "--bucket", str(bucket)],
                              capture_output=True, text=True,
                              env={**os.environ, "HOME": str(self.home), "T3_USERDATA": str(self.work), **env})

    def stored(self, bucket=None):
        lines = ((bucket or self.work) / "remarks" / "messages.jsonl").read_bytes().split(b"\n")
        return [json.loads(line) for line in lines if line]

    def sessions(self):
        self.store.execute("create table orchestration_v2_projection_provider_threads(thread_id, payload_json)")
        for thread, session in (("t1", "chief-session"), ("t2", "judge-session")):
            self.store.execute("insert into orchestration_v2_projection_provider_threads values(?,?)",
                               (thread, json.dumps({"nativeThreadRef": {"nativeId": session}})))
        self.store.commit()

    def start(self, session, **env):
        return subprocess.run(
            ["bash", str(self.work / "main" / WIRED)], input=json.dumps({"session_id": session}), capture_output=True,
            text=True, timeout=60, env={**os.environ, "HOME": str(self.home), "T3_USERDATA": str(self.work),
                                        "HANDOVER_DIR": str(self.work), **env})

    def loaded(self):
        spec = importlib.util.spec_from_file_location("remarks", self.tool)
        tool = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(tool)
        return tool

    def other_titles(self, *threads):
        self.sessions()
        for thread in threads:
            self.store.execute("insert into orchestration_v2_projection_threads values(?,'Chief epoch 20 handover')", (thread,))
            self.store.execute("insert into orchestration_v2_projection_provider_threads values(?,?)",
                               (thread, json.dumps({"nativeThreadRef": {"nativeId": f"session of {thread}"}})))
        self.store.commit()
        records = self.home / ".himmel" / "state" / "thread-docs"
        records.mkdir(parents=True)
        bucket = self.work / "someone" / "project"
        bucket.mkdir(parents=True)
        return records, bucket

    def silent_git(self):
        folder = self.work / "bin"
        folder.mkdir()
        stub = pathlib.Path(f"{folder}/git")
        stub.write_text("#!/bin/sh\nexit 1\n")
        stub.chmod(0o755)
        return f"{folder}{os.pathsep}{os.environ['PATH']}"

    def test_a_thread_with_a_record_is_a_chief(self):
        records, bucket = self.other_titles(LAUNCHED, DELEGATED)
        for thread in (LAUNCHED, DELEGATED):
            (records / thread).write_text("/made-up/state.md\n")
        self.say("a", "made-up remark", thread=LAUNCHED)
        self.say("b", "typed under the old title", at="2030-01-02T11:00:00Z")
        self.say("c", "another made-up remark", thread=DELEGATED, at="2030-01-02T12:00:00Z")
        done = self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([(m["id"], m["thread"]) for m in self.stored(bucket)], [("a", LAUNCHED), ("b", "t1"), ("c", DELEGATED)])
        for number, thread in enumerate((LAUNCHED, DELEGATED), 4):
            with self.subTest(thread):
                self.say(f"d{number}", f"later made-up remark {number}", thread=thread, at=f"2030-01-02T1{number}:00:00Z")
                started = self.start(f"session of {thread}")
                self.assertIn(f"{number} not handled", started.stdout, started.stderr)
                self.assertIn(f"later made-up remark {number}", started.stdout)

    def test_more_records_than_one_question_takes(self):
        threads = [f"mcp:launch:{number:04}" for number in range(1200)]
        records, bucket = self.other_titles(*threads)
        for thread in threads:
            (records / thread).write_text("/made-up/state.md\n")
        self.say("a", "typed last, in the first group", thread=threads[0], at="2030-01-02T12:00:00Z")
        self.say("b", "typed under the old title", at="2030-01-02T11:00:00Z")
        self.say("c", "typed first, in the last group", thread=threads[-1])
        tool = self.loaded()
        with mock.patch.dict(os.environ, {"HOME": str(self.home), "T3_USERDATA": str(self.work)}), \
                mock.patch.object(tool.sqlite3, "connect", functools.partial(sqlite3.connect, factory=OldLimit)):
            _, new, _ = tool.collect(bucket, "2030-01-01T00:00")
        self.assertEqual([(m["id"], m["thread"]) for m in new], [("c", threads[-1]), ("b", "t1"), ("a", threads[0])])

    def test_records_that_cannot_be_read_are_none(self):
        records, _ = self.other_titles(LAUNCHED)
        (records / LAUNCHED).write_text("/made-up/state.md\n")
        self.say("a", "made-up remark")
        self.say("x", "typed into the thread on record", thread=LAUNCHED, at="2030-01-02T11:00:00Z")
        closed = (("not listed", records, 0), ("listed only", records, 0o400), ("not reached", records.parent, 0))
        for name, folder, mode in closed if os.geteuid() else ():
            with self.subTest(name):
                bucket = self.work / name
                bucket.mkdir()
                folder.chmod(mode)
                done = self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00")
                folder.chmod(0o700)
                self.assertEqual(done.returncode, 0, done.stderr)
                self.assertEqual([m["id"] for m in self.stored(bucket)], ["a"])
        tool = self.loaded()
        for error in (PermissionError, FileNotFoundError):
            with self.subTest(error.__name__), \
                    mock.patch.dict(os.environ, {"HOME": str(self.home), "T3_USERDATA": str(self.work)}), \
                    mock.patch.object(tool.os, "listdir", side_effect=error):
                self.assertEqual([message["id"] for _, message in tool.typed("2030-01-01T00:00")], ["a"])

    def test_a_thread_without_a_title_is_no_chief(self):
        self.other_titles(LAUNCHED)
        self.store.execute("insert into orchestration_v2_projection_threads values('t9', null)")
        self.store.execute("insert into orchestration_v2_projection_provider_threads values('t9', ?)",
                           (json.dumps({"nativeThreadRef": {"nativeId": "session of t9"}}),))
        self.store.commit()
        with mock.patch.dict(os.environ, {"HOME": str(self.home), "T3_USERDATA": str(self.work)}):
            self.assertFalse(self.loaded().chief_session("session of t9"))

    def test_control_the_same_thread_without_a_record_is_none(self):
        records, bucket = self.other_titles(DELEGATED)
        self.say("a", "made-up remark", thread=DELEGATED)
        for name in ("an empty folder", "no folder"):
            with self.subTest(name):
                done = self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00")
                self.assertEqual(done.returncode, 0, done.stderr)
                self.assertIn("0 new; 0 remarks", done.stdout)
                started = self.start(f"session of {DELEGATED}")
                self.assertEqual((started.returncode, started.stdout), (0, ""))
            if records.exists():
                records.rmdir()
        self.say("b", "typed under the old title")
        done = self.run_tool_at(bucket, "collect")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([(m["id"], m["thread"]) for m in self.stored(bucket)], [("b", "t1")])

    def test_an_agent_in_a_thread_with_a_record_is_not_stored(self):
        records, bucket = self.other_titles(LAUNCHED)
        (records / LAUNCHED).write_text("/made-up/state.md\n")
        self.say("a", "made-up remark", thread=LAUNCHED)
        self.say("b", "from an agent", thread=LAUNCHED, by="agent")
        self.say("c", "relayed", thread=LAUNCHED, sender="t2")
        self.say("d", "a launch brief", thread=LAUNCHED, source="server")
        self.say("e", "a scheduled prompt", thread=LAUNCHED, scheduledTaskId="s1")
        done = self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([m["id"] for m in self.stored(bucket)], ["a"], done.stdout)

    def test_a_record_the_restore_would_refuse_is_ignored(self):
        refused = ("linked", ".hidden", "a space", "x" * 201)
        records, bucket = self.other_titles(DELEGATED, *refused)
        for thread in (DELEGATED, *refused[1:]):
            (records / thread).write_text("/made-up/state.md\n")
        (records / "linked").symlink_to(records / DELEGATED)
        for number, thread in enumerate((DELEGATED, *refused)):
            self.say(f"a{number}", f"made-up remark {number}", thread=thread)
        done = self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([m["thread"] for m in self.stored(bucket)], [DELEGATED], done.stdout)
        for thread in refused:
            with self.subTest(thread[:10]):
                started = self.start(f"session of {thread}")
                self.assertEqual((started.returncode, started.stdout), (0, ""))

    def test_no_answer_from_git_stores_nothing(self):
        self.sessions()
        self.say("a", "made-up remark")
        tree = self.work / "tree"
        git(self.work / "main", "worktree", "add", "-q", str(tree))
        plain = pathlib.Path(tempfile.mkdtemp()).resolve()
        self.addCleanup(shutil.rmtree, plain)
        nameless = self.work / "nameless"
        nameless.mkdir()
        git(nameless, "init", "-q")
        helpless = checkout(self.work / "helpless")
        (self.work / "helpless/scripts/lib/git-clean.sh").unlink()
        silent = self.silent_git()
        for name, bucket, tool, env in (("a failing git", tree, None, {"PATH": silent}), ("no helper", tree, helpless, {}),
                                        ("no repository", plain, None, {}), ("no origin", nameless, None, {})):
            with self.subTest(name):
                refused = self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00", tool=tool, **env)
                self.assertFalse((bucket / "remarks").exists(), refused.stdout)
                self.assertIn("no answer from git:", refused.stderr)
                self.assertNotEqual(refused.returncode, 0)
        kept = tree / "someone" / "project" / "remarks"
        kept.mkdir(parents=True)
        (kept / "since").write_text("2030-01-01T00:00\n")
        started = self.start("chief-session", HANDOVER_DIR=str(tree), PATH=silent)
        self.assertEqual([p.name for p in kept.iterdir()], ["since"], started.stdout)
        self.assertIn("no answer from git:", started.stdout)

    def test_a_link_in_the_bucket_is_refused(self):
        self.sessions()
        self.say("a", "made-up remark")
        elsewhere = repository(self.work / "elsewhere", "someone/other")
        for number, (name, how) in enumerate((("notes", os.symlink), ("messages.jsonl", os.symlink), ("rows.jsonl", os.link),
                                              (".lock", os.symlink))):
            for command in (("list",), ("collect", "--since", "2030-01-01T00:00"), ("hook",)):
                with self.subTest(name=name, command=command[0]):
                    victim = elsewhere / f"{number}{command[0]}"
                    victim.write_text("")
                    victim.chmod(0o644)
                    root = self.work / f"root{number}{command[0]}"
                    bucket = root / "someone" / "project"
                    (bucket / "remarks").mkdir(parents=True)
                    (bucket / "remarks" / "since").write_text("2030-01-01T00:00\n")
                    how(victim, bucket / "remarks" / name)
                    if command[0] == "hook":
                        said = self.start("chief-session", HANDOVER_DIR=str(root)).stdout
                    else:
                        refused = self.run_tool_at(bucket, *command)
                        self.assertNotEqual(refused.returncode, 0)
                        said = refused.stderr
                    self.assertEqual((victim.stat().st_mode & 0o777, victim.read_text()), (0o644, ""))
                    self.assertIn(f"{name} in the bucket is a link", said)
        for name, target in (("whole", elsewhere), ("nowhere", elsewhere / "nowhere")):
            with self.subTest(name):
                bucket = self.work / name
                bucket.mkdir()
                (bucket / "remarks").symlink_to(target)
                refused = self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00")
                self.assertFalse((target / "messages.jsonl").exists())
                self.assertIn("remarks in the bucket is a link", refused.stderr)

    def test_the_start_sets_the_rights_first(self):
        self.sessions()
        self.say("a", "made-up remark")
        bucket = self.work / "someone" / "project"
        bucket.mkdir(parents=True)
        self.assertEqual(self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00").returncode, 0)
        self.say("b", "a later made-up remark", at="2030-01-02T11:00:00Z")
        kept = bucket / "remarks"
        for path in kept.iterdir():
            path.chmod(0o644)
        kept.chmod(0o755)
        started = self.start("chief-session")
        self.assertIn("a later made-up remark", started.stdout)
        self.assertEqual([p.name for p in (kept, *kept.iterdir()) if p.stat().st_mode & 0o077], [])

    def test_two_copies_are_stored_once(self):
        together, apart = self.work / "together", self.work / "apart"
        since = ("collect", "--since", "2030-01-01T00:00")
        for bucket in (together, apart):
            bucket.mkdir()
        files = [{"name": "made-up.png"}]
        self.say("a", "made-up remark")
        self.say("b", "with a file", at="2030-01-02T11:00:00Z", attachments=files)
        self.assertEqual(self.run_tool_at(apart, *since).returncode, 0)
        self.say("a2", "made-up remark", thread="t4")
        self.say("b2", "with a file", thread="t4", at="2030-01-02T11:00:00Z", attachments=files)
        for bucket in (together, apart):
            with self.subTest(bucket.name):
                self.assertEqual(self.run_tool_at(bucket, *since).returncode, 0)
                self.assertEqual([m["id"] for m in self.stored(bucket)], ["a", "b"])

    def test_done_needs_a_place_that_is_there(self):
        self.say("a", "made-up remark")
        self.run_tool("collect", "--since", "2030-01-01T00:00")
        self.assertEqual(self.run_tool("row", "--msg", "m1", "--ask", "lamp", "--state", "open").stdout, "i1\n")
        self.assertEqual(self.run_tool("row", "--msg", "m1", "--ask", "kettle", "--state", "replaced", "--where", "i1").stdout, "i2\n")
        for where in ("i1", "i2", "i9", "docs/made-up/none.md", "specs/none.md", "himmel/none.md", "/made-up/none.md"):
            with self.subTest(where):
                refused = self.run_tool("row", "--item", "i1", "--state", "done", "--where", where)
                self.assertNotEqual(refused.returncode, 0, refused.stdout)
                self.assertIn("needs --where", refused.stderr)
        for where in ("scripts/lib/redact.sh:3", "himmel/scripts/lib/redact.sh", str(self.tool)):
            with self.subTest(where):
                self.assertEqual(self.run_tool("row", "--item", "i1", "--state", "done", "--where", where).stdout, "i1\n")

    def test_a_corrected_text_is_not_a_repeat(self):
        block = "for lamp in made_up_lamps:\n    lamp.turn(blue)\n    kettle.warm(lamp)\nprint(made_up_lamps, made_up_kettle)"
        corrected = block.replace("    kettle", "kettle")
        for hour, text in enumerate((block, corrected, "    " + block, block + "\n", corrected)):
            self.say(f"a{hour}", text, at=f"2030-01-02T1{hour}:00:00Z")
        self.run_tool("collect", "--since", "2030-01-01T00:00")
        self.assertEqual([m.get("repeat_of") for m in self.stored()], [None, None, None, "m1", "m2"])
        self.assertIn("NOT HANDLED m2", self.run_tool("list").stdout)

    def test_a_repeat_of_the_longer_text(self):
        for hour, text in enumerate((LONG, LONG + "\nand dim it at night", LONG + "\nand dim it at night")):
            self.say(f"a{hour}", text, at=f"2030-01-02T1{hour}:00:00Z")
        self.run_tool("collect", "--since", "2030-01-01T00:00")
        self.assertEqual([m.get("repeat_of") for m in self.stored()], [None, None, "m2"])

    def test_a_row_follows_its_message(self):
        self.say("a", "made-up lamp")
        self.say("b", "made-up kettle", at="2030-01-02T11:00:00Z")
        self.run_tool("collect", "--since", "2030-01-01T00:00")
        self.run_tool("row", "--msg", "m1", "--ask", "lamp", "--state", "open")
        kept = self.stored()[1]
        (self.work / "remarks" / "messages.jsonl").write_text(json.dumps({**kept, "n": "m1"}) + "\n")
        listed = self.run_tool("list").stdout
        self.assertIn("NOT HANDLED m1", listed)
        self.assertIn("(message lost) lamp", listed)
        self.run_tool("collect")
        listed = self.run_tool("list").stdout
        self.assertIn("(m2) lamp", listed)
        self.assertNotIn("NOT HANDLED m2", listed)

    def test_an_earlier_since_keeps_the_newest_in_view(self):
        self.sessions()
        bucket = self.work / "someone" / "project"
        bucket.mkdir(parents=True)
        for day, word in ((1, "old"), (2, "new")):
            for number in range(8):
                self.say(f"{word}{number}", f"{word} ask {number}", at=f"2030-01-0{day}T10:0{number}:00Z")
        self.run_tool_at(bucket, "collect", "--since", "2030-01-02T00:00")
        self.assertIn("8 new", self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00").stdout)
        shown = self.start("chief-session").stdout
        self.assertIn("kept up to 2030-01-02T10:07:00Z", shown)
        self.assertIn("new ask 7", shown)
        self.assertNotIn("old ask", shown)

    def test_the_boundary_is_never_half_written(self):
        self.say("a", "made-up remark")
        self.run_tool("collect", "--since", "2030-01-02T00:00")
        since = self.work / "remarks" / "since"
        before = since.stat()
        self.assertEqual(self.run_tool("collect").returncode, 0)
        self.assertEqual((since.stat().st_ino, since.stat().st_mtime_ns), (before.st_ino, before.st_mtime_ns))
        with since.open() as reader:
            self.run_tool("collect", "--since", "2030-01-01T00:00")
            self.assertEqual(reader.read(), "2030-01-02T00:00\n")
        self.assertEqual(since.read_text(), "2030-01-01T00:00\n")

    def test_one_broken_message_does_not_stop_the_rest(self):
        self.say("a", "made-up lamp")
        for ident, payload in (("broken", "{"), ("list", "[]"), ("bare", "{}")):
            self.store.execute("insert into orchestration_v2_projection_messages values(?,'t1','user','2030-01-02T11:00:00Z',?)",
                               (ident, payload))
        self.say("z", "made-up kettle", at="2030-01-02T12:00:00Z")
        done = self.run_tool("collect", "--since", "2030-01-01T00:00")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([m["id"] for m in self.stored()], ["a", "z"])
        self.assertIn("message broken in the T3 store cannot be read", done.stderr)
        self.assertIn("3 in the T3 store cannot be read", done.stdout)

    def test_a_nul_is_kept_and_hides_no_secret(self):
        token = "ghp_HIMMELFIXTURE" + "a" * 23
        self.say("a", "one\0two\n")
        self.say("b", token[:12] + "\0" + token[12:], at="2030-01-02T11:00:00Z")
        self.run_tool("collect", "--since", "2030-01-01T00:00")
        self.assertEqual([m["text"] for m in self.stored()], ["one\0two\n", "[REDACTED]"])

    def test_a_file_without_words_is_named(self):
        self.say("a", "", attachments=[{"name": "made-up.png"}])
        self.run_tool("collect", "--since", "2030-01-01T00:00")
        self.assertIn("[attached: made-up.png]", self.run_tool("list").stdout)

    def test_a_number_for_a_name_stops_nothing(self):
        self.say("a", "made-up lamp", attachments=[{"name": 7}, {"id": 8}])
        self.say("b", "made-up kettle", at="2030-01-02T11:00:00Z")
        done = self.run_tool("collect", "--since", "2030-01-01T00:00")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([(m["id"], m.get("attachments")) for m in self.stored()], [("a", ["7", "8"]), ("b", None)])

    def test_a_file_gone_meanwhile_is_passed_over(self):
        spec = importlib.util.spec_from_file_location("remarks", self.tool)
        tool = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(tool)
        folder = self.work / "kept"
        folder.mkdir()
        with mock.patch.object(tool.pathlib.Path, "iterdir", return_value=iter([folder / "since.new"])):
            tool.owner_only(folder)
        (folder / "since.new").write_text("")
        look = tool.no_link

        def then_gone(path):
            mode = look(path)
            if path.name == "since.new":
                path.unlink()
            return mode

        with mock.patch.object(tool, "no_link", then_gone):
            tool.owner_only(folder)
        self.assertEqual(list(folder.iterdir()), [])

    def test_an_empty_option_empties_the_field(self):
        self.say("a", "made-up remark")
        self.run_tool("collect", "--since", "2030-01-01T00:00")
        self.run_tool("row", "--msg", "m1", "--ask", "lamp", "--state", "given", "--where", "ACME-4", "--to", "worker1")
        refused = self.run_tool("row", "--item", "i1", "--ask", "")
        self.assertIn("--ask needs", refused.stderr)
        emptied = self.run_tool("row", "--item", "i1", "--state", "open", "--where", "", "--to", "")
        self.assertEqual(emptied.returncode, 0, emptied.stderr)
        self.assertEqual(self.run_tool("list").stdout, "open i1 (m1) lamp\n")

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
            self.assertIn("needs --where", refused.stderr)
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
        for msg, ask, item in (("m1", "first", "i1"), ("m2", "third", "i2")):
            self.assertEqual(self.run_tool("row", "--msg", msg, "--ask", ask, "--state", "open").stdout, item + "\n")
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
        token = "ghp_HIMMELFIXTURE" + "a" * 23
        body = "abc1" * 4
        key = "-----BEGIN PRIVATE KEY-----\n" + body + "\n-----END PRIVATE KEY-----"
        word = "hunt" * 4
        self.say("a", "use " + token + " for the made-up lamp\n" + key + "\npassword=" + word,
                 attachments=[{"name": token + ".txt"}])
        before = (self.work / "statev2.sqlite").read_bytes()
        spec = importlib.util.spec_from_file_location("remarks", self.tool)
        tool = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(tool)
        with mock.patch.dict(os.environ, {"HOME": str(self.home), "T3_USERDATA": str(self.work)}), \
                mock.patch.object(tool.sqlite3, "connect", wraps=sqlite3.connect) as connect:
            list(tool.typed("2030-01-01T00:00"))
        self.assertIn("mode=ro", connect.call_args.args[0])
        self.assertEqual(self.run_tool("collect", "--since", "2030-01-01T00:00").returncode, 0)
        kept = json.dumps(self.stored()[0])
        for secret in (token, body, word):
            self.assertNotIn(secret, kept)
        self.assertEqual((self.work / "statev2.sqlite").read_bytes(), before)
        inside = self.run_tool_at(self.tool.parent, "list")
        self.assertIn("must not be inside a checkout", inside.stderr)
        self.assertNotEqual(inside.returncode, 0)
        self.assertFalse((self.tool.parent / "remarks").exists())
        spec_origin = tool.origin_of
        with mock.patch.object(tool.subprocess, "run") as run:
            found = []
            for url in ("https://example.invalid/own/repo.git", "git@example.invalid:own/repo"):
                run.return_value = mock.Mock(returncode=0, stdout=url)
                found.append(spec_origin(self.work)[1])
        self.assertEqual(found, ["own/repo", "own/repo"])
        main, tree = self.work / "main", self.work / "tree"
        git(main, "worktree", "add", "-q", str(tree))
        (main / "inbox").mkdir()
        across = self.run_tool_at(main / "inbox", "list", tool=tree / HANDOVER / "remarks.py")
        self.assertIn("must not be inside a checkout", across.stderr)
        alone = checkout(self.work / "copy")
        (self.work / "copy" / "scripts" / "lib" / "redact.sh").unlink()
        bucket = self.work / "bucket"
        bucket.mkdir()
        unchecked = self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00", tool=alone)
        self.assertIn("secret shapes could not be checked", unchecked.stderr)
        self.assertFalse((bucket / "remarks" / "messages.jsonl").exists())

    def test_start_print(self):
        self.sessions()
        for number in range(20):
            self.say(f"a{number:02}", f"made-up ask {number}", at=f"2030-01-02T10:{number:02}:00Z")
        bucket = self.work / "someone" / "project"
        bucket.mkdir(parents=True)
        start = self.start
        unready = start("chief-session")
        self.assertEqual((unready.returncode, len(unready.stdout.splitlines())), (0, 1), unready.stdout)
        collected = self.run_tool_at(bucket, "collect", "--since", "2030-01-01T00:00")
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
        unnamed = subprocess.run([sys.executable, str(self.tool), "hook"], input="{}", capture_output=True, text=True, timeout=60,
                                 env={**os.environ, "HOME": str(self.home), "T3_USERDATA": str(self.work)})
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

    def test_old_chief_kit_path_forwards(self):
        old_tool = self.work / "main" / KIT / "remarks.py"
        self.say("a", "made-up remark via old path")
        collected = subprocess.run(
            [sys.executable, "-I", str(old_tool), "collect", "--since", "2030-01-01T00:00", "--bucket", str(self.work)],
            capture_output=True, text=True,
            env={**os.environ, "HOME": str(self.home), "T3_USERDATA": str(self.work)},
        )
        self.assertEqual(collected.returncode, 0, collected.stderr)
        self.assertIn("1 new; 1 remarks, 1 not handled", collected.stdout)
        listed = subprocess.run(
            [sys.executable, "-I", str(old_tool), "list", "--bucket", str(self.work)],
            capture_output=True, text=True,
            env={**os.environ, "HOME": str(self.home), "T3_USERDATA": str(self.work)},
        )
        self.assertEqual(listed.returncode, 0, listed.stderr)
        self.assertIn("made-up remark via old path", listed.stdout)

        fw = self.work / "fw"
        (fw / "chief-kit").mkdir(parents=True)
        shutil.copy2(ROOT / KIT / "remarks.py", fw / "chief-kit" / "remarks.py")
        (fw / "remarks.py").write_text(
            "import json, sys\nprint(json.dumps(sys.argv[1:]))\nsys.exit(42)\n"
        )
        sent = ["collect", "--since", "2030-01-01T00:00", "--bucket", "my dir"]
        fwd = subprocess.run([sys.executable, "-I", str(fw / "chief-kit" / "remarks.py"), *sent],
                             capture_output=True, text=True)
        self.assertEqual(fwd.returncode, 42, fwd.stderr)
        self.assertEqual(json.loads(fwd.stdout), sent)

        esc = self.work / "esc"
        outside = self.work / "elsewhere"
        (esc / "chief-kit").mkdir(parents=True)
        outside.mkdir()
        marker = outside / "ran"
        (outside / "target.py").write_text(f"import pathlib\npathlib.Path({str(marker)!r}).write_text('ran')\n")
        shutil.copy2(ROOT / KIT / "remarks.py", esc / "chief-kit" / "remarks.py")
        (esc / "remarks.py").symlink_to(outside / "target.py")
        escaped = subprocess.run([sys.executable, "-I", str(esc / "chief-kit" / "remarks.py"), "list"],
                                 capture_output=True, text=True)
        self.assertNotEqual(escaped.returncode, 0)
        self.assertIn("not a file beside chief-kit", escaped.stderr)
        self.assertFalse(marker.exists())

        miss = self.work / "miss"
        (miss / "chief-kit").mkdir(parents=True)
        shutil.copy2(ROOT / KIT / "remarks.py", miss / "chief-kit" / "remarks.py")
        missing = subprocess.run([sys.executable, "-I", str(miss / "chief-kit" / "remarks.py"), "list"],
                                 capture_output=True, text=True)
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn("not a file beside chief-kit", missing.stderr)


if __name__ == "__main__":
    unittest.main()
