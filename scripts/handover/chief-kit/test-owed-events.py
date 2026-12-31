#!/usr/bin/env python3
"""Distinct accepted due clocks and durable acknowledgements, scratch only."""
import datetime
import fcntl
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
MOVED = HERE.parent / 'owed-events.py'
OLD_TOOL = HERE / 'owed-events.py'
KP = 'HIMMEL'


class DueEvents(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.b = Path(self.tmp.name)
        self.now = 1794873600

    def owe(self, *args):
        return subprocess.check_output(['bash', str(HERE / 'owe.sh'), *args, '--bucket', str(self.b)], text=True).strip()

    def step(self, due):
        return self.owe('add', '--chief', 'old-chief', '--kind', 'step', '--key', KP + '-10210',
                        '--text', 'run the accepted action' + ((' by ' + due) if due else ''))

    def run_events(self, readiness=(), now=None):
        r = subprocess.run(['python3', str(MOVED), '--bucket', str(self.b), '--now', str(now or self.now)],
            input=json.dumps(list(readiness)), text=True, capture_output=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout)

    def rows(self):
        return json.loads(self.owe('list', '--all', '--json'))

    def ledger_lines(self):
        return (self.b / 'owed.jsonl').read_text().splitlines()

    def test_three_overdue_steps_leave_the_ledger_unchanged_and_name_the_source_rows(self):
        steps = [self.step('2026-11-14'), self.step('2026-11-15'), self.step('2026-11-16')]
        before = self.ledger_lines()
        for _ in range(3):
            event = self.run_events()
            self.assertEqual((event['pending'], event['stale_ids'], event['stale_step_ids']), (steps, steps, steps))
        self.assertEqual(self.ledger_lines(), before)

    def test_keyed_due_boundary_and_a_closed_step_goes_quiet(self):
        past = self.step('2026-11-16')
        self.step('2026-11-17')
        before = self.run_events(now=self.now - 1)
        self.assertEqual((before['stale_ids'], before['pending']), ([], []))
        event = self.run_events()
        self.assertEqual((event['stale_ids'], event['pending']), ([past], [past]))
        self.owe('close', '--id', past, '--key', KP + '-10210')
        later = self.run_events()
        self.assertEqual((later['stale_ids'], later['pending']), ([], []))
        self.assertEqual(len(self.rows()), 2)

    def test_invalid_or_missing_due_is_reconciliation_not_done(self):
        bad = self.step('2026-02-30')
        missing = self.step(None)
        event = self.run_events()
        self.assertEqual((event['invalid_ids'], event['pending'], event['stale_ids']), ([bad, missing], [bad, missing], []))
        self.assertEqual(len(self.rows()), 2)
        self.assertTrue(all(not r['closed'] for r in self.rows()))

    def test_readiness_23h_24h_intervening_and_further_interval(self):
        row = dict(version='v1', key=KP + '-10011', stamp='s1:1234567890123456', since='2026-11-16T00:00:00Z', age_s=23*3600)
        self.assertEqual(self.run_events([row])['reminders'], [])
        row['age_s'] = 24*3600
        result = self.run_events([row])
        self.assertEqual(len(result['reminders']), 1)
        self.assertEqual(len(result['operator_digest']), 1)
        for notification in self.rows():
            self.owe('close', '--id', notification['id'], '--key', 'delivered')
        row['age_s'] += 3600
        self.assertEqual(self.run_events([row])['reminders'], [])
        row['age_s'] = 48*3600
        result = self.run_events([row])
        self.assertEqual(len(result['reminders']), 1)
        self.assertEqual(result['operator_digest'], [])

    def owed_step(self, text, actor, due='2026-11-16'):
        return self.owe('add', '--chief', 'old-chief', '--kind', 'step', '--key', KP + '-10210', '--text', text,
                        '--metadata', json.dumps({'actor': actor, 'action': 'next-step', 'due': due,
                                                  'capability': actor + ' capability', 'wake': 'when due'}))

    def test_an_overdue_operator_step_still_gets_its_digest_item_once(self):
        step = self.owed_step('rotate the key', 'operator')
        first = self.run_events()
        digest = [r for r in self.rows() if r.get('event') == 'operator-digest']
        self.assertEqual((first['pending'], first['operator_digest']), ([step], [digest[0]['id']]))
        self.run_events()
        self.assertEqual(len(self.rows()), 2)

    def test_proof_wakes_independently_of_dates_in_text_and_metadata(self):
        due = '2026-11-20'
        day = 1795132800
        row = self.owed_step(KP + '-10210 PR #9: the 5-day count: owed → proof by ' + due, 'proof', due)
        self.owe('add', '--chief', 'old-chief', '--kind', 'step', '--key', KP + '-10210', '--text', 'operator taps by ' + due,
                 '--metadata', json.dumps({'actor': 'operator', 'action': 'next-step', 'due': due}))
        before = self.run_events(now=day - 1)
        self.assertEqual((before['pending'], (self.b / 'proof-wakes').exists()), ([row], False), 'open proof wakes immediately')
        result = self.run_events(now=day)
        self.assertEqual(result['pending'], [row], '11532-no-proof-brief-written: one notice on the window end date, none for the operator row')
        self.assertFalse((self.b / 'proof-wakes').exists(), '11532-no-proof-brief-written: and no brief file is written (the launcher builds it)')
        self.assertNotIn('proof_wakes', result)
        self.assertEqual(len(self.rows()), 2, 'a wake writes no ledger row')
        next_day = self.run_events(now=day + 86400)
        self.assertEqual(next_day['pending'].count(row), 1, 'past due and windowed, the row is named once')

    def test_legacy_proof_dates_neither_gate_nor_sort_pending(self):
        ledger = self.b / 'owed.jsonl'
        rows = [dict(op='add', id='o1', epoch=1, key='ACME-2', kind='step', actor='proof',
                     text='legacy step', source_pr=42, due='2099-12-31'),
                dict(op='add', id='o2', epoch=2, key='ACME-1', kind='proof', text='legacy notice', due='2000-01-01'),
                dict(op='add', id='o3', epoch=3, key='ACME-3', kind='step', actor='proof', text='undated notice')]
        ledger.write_text(''.join(json.dumps(row) + '\n' for row in rows))
        result = self.run_events()
        self.assertEqual(result['pending'], ['o1', 'o2', 'o3'])
        self.assertEqual((result['invalid_ids'], result['stale_ids']), ([], []))

    def test_only_open_proofs_wake(self):
        opened = self.owe('add', '--chief', 'old-chief', '--kind', 'proof', '--key', KP + '-10210', '--text', 'an undated proof',
                 '--metadata', '{"due":"2026-12-31"}')
        closed = self.owed_step('a proof already run', 'proof', '2026-11-16')
        validation = self.owe('add', '--chief', 'old-chief', '--kind', 'proof', '--key', KP + '-10210', '--text', 'validate it',
                              '--metadata', json.dumps({'actor': 'chief', 'action': 'validate-proof', 'validation': 'pending', 'owed_refs': [closed]}))
        self.owe('close', '--id', closed, '--key', 'validated:' + validation)
        result = self.run_events()
        self.assertEqual(result['pending'], [opened])

    def test_stale_ids_split_by_kind_and_their_union_keeps_the_order(self):
        step = self.step('2026-11-16')
        ticket = subprocess.check_output(
            ['bash', str(HERE / 'owe.sh'), 'add', '--chief', 'old-chief', '--kind', 'ticket', '--text', 'file the lost bug',
             '--bucket', str(self.b)], text=True, env={**os.environ, 'OWE_NOW_EPOCH': str(self.now - 5 * 3600)}).strip()
        event = self.run_events()
        self.assertEqual(event['stale_step_ids'], [step])
        self.assertEqual(event['stale_ticket_ids'], [ticket])
        self.assertEqual(event['stale_ids'], [step, ticket])


C1_LINE = 'chief\t2026-11-27\tProof of Part 1 on a fresh Linux test VM\tProof of Part 1 on a fresh Linux test VM: owed → chief by 2026-11-27'
C1_IDENTITY = '3f3f4ec150b23a8663fcf2697a4bc338be1d1388a434b4e144c3e27bcb616cd7'


class SpoolDrain(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        t = Path(self.tmp.name)
        self.root = t / 'handover root'
        self.a = self.root / 'chief-a'
        self.b = self.root / 'chief-b'
        for d in (self.a, self.b):
            d.mkdir(parents=True)
        self.spool = t / 'state dir' / 'owe-spool.jsonl'
        self.now = 1794873600
        self.tool = MOVED

    def owe(self, bucket, *args):
        return subprocess.check_output(['bash', str(HERE / 'owe.sh'), *args, '--bucket', str(bucket)], text=True).strip()

    def ledger(self, bucket):
        return json.loads(self.owe(bucket, 'list', '--all', '--json'))

    def steps(self, bucket):
        return [r for r in self.ledger(bucket) if r['kind'] == 'step']

    def put(self, lines, key=KP + '-10441', pr=5614, unread=False, if_absent=False, repo='owner/repo'):
        args = ['python3', '-I', str(self.tool), 'spool', '--spool', str(self.spool), '--key', key, '--pr', str(pr),
                '--repo', repo] + (['--unread'] if unread else []) + (['--if-absent'] if if_absent else [])
        return subprocess.run(args, input=''.join(line + '\n' for line in lines), text=True, capture_output=True)

    def probe(self, *extra, wait='10'):
        return subprocess.run(['python3', '-I', str(self.tool), 'spool', '--probe', '--spool', str(self.spool), *extra],
                              text=True, capture_output=True, env={**os.environ, 'OWE_SPOOL_LOCK_WAIT': wait})

    def identity(self, who, due, text, key=KP + '-10441', pr=5614):
        return hashlib.sha256(('%s\n%d\n%s\n%s\n%s\n' % (key, pr, who, due, text)).encode()).hexdigest()

    def test_10361_S1_probe_of_an_absent_spool_in_a_writable_dir_creates_nothing(self):
        r = self.probe()
        self.assertEqual((r.returncode, r.stdout), (0, ''), r.stderr)
        self.assertFalse(self.spool.parent.exists())

    def test_10361_S2_probe_refuses_a_directory_a_held_lock_and_an_unwritable_ancestor(self):
        self.spool.mkdir(parents=True)
        self.assertEqual(self.probe().returncode, 4)
        self.spool.rmdir()
        self.spool.write_text('')
        with open(self.spool) as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            r = self.probe(wait='0.2')
        self.assertEqual(r.returncode, 4, r.stderr)
        self.assertEqual(self.probe().returncode, 0)
        self.spool.unlink()
        if os.geteuid() != 0:
            self.spool.parent.chmod(0o500)
            self.addCleanup(self.spool.parent.chmod, 0o700)
            self.assertEqual(self.probe().returncode, 4)
            self.assertFalse(self.spool.exists())

    def test_10361_S3_if_absent_with_every_row_held_appends_nothing(self):
        self.assertEqual(self.put(self.two_lines()).returncode, 0)
        before = self.spool.read_bytes()
        r = self.put(self.two_lines(), if_absent=True)
        self.assertEqual((r.returncode, r.stdout), (6, ''), r.stderr)
        self.assertEqual(self.spool.read_bytes(), before)

    def test_10361_S4_if_absent_completes_a_batch_cut_mid_write_and_prints_the_count(self):
        self.assertEqual(self.put(self.two_lines()).returncode, 0)
        first, second = self.spool.read_text().splitlines()
        self.spool.write_text(first + '\n' + second[:40])
        r = self.put(self.two_lines(), if_absent=True)
        self.assertEqual((r.returncode, r.stdout.strip()), (0, '1'), r.stderr)
        rows = [json.loads(line) for line in self.spool.read_text().splitlines() if line.startswith('{"kind":"owed"') and line.endswith('}')]
        self.assertEqual([x['who'] for x in rows], ['proof', 'operator'])

    def test_10361_S5_if_absent_with_an_unread_row_held_appends_nothing(self):
        self.assertEqual(self.put([], unread=True).returncode, 0)
        r = self.put([], unread=True, if_absent=True)
        self.assertEqual(r.returncode, 6, r.stderr)
        self.assertEqual(len(self.spooled()), 1)

    def test_10361_S6_a_claim_row_alone_does_not_hold_an_owed_row(self):
        text = 'the live proof: owed → proof by 2026-11-16'
        self.spool.parent.mkdir(parents=True)
        self.claim(self.identity('proof', '2026-11-16', text), self.a)
        r = self.put(self.two_lines()[:1], if_absent=True)
        self.assertEqual((r.returncode, r.stdout.strip()), (0, '1'), r.stderr)
        self.assertEqual([x['kind'] for x in self.spooled()], ['claim', 'owed'])

    def test_10361_S7_probe_refuses_a_status_log_that_is_a_directory(self):
        log = self.spool.parent / 'status-events.jsonl'
        log.mkdir(parents=True)
        r = self.probe('--status-log', str(log))
        self.assertEqual(r.returncode, 4, r.stderr)
        log.rmdir()
        self.assertEqual(self.probe('--status-log', str(log)).returncode, 0)
        self.assertFalse(log.exists())
        log.write_text('')
        self.assertEqual(self.probe('--status-log', str(log)).returncode, 0)
        self.assertEqual(log.read_text(), '')

    def test_10361_S9_the_same_key_pr_and_text_in_two_repos_are_two_rows(self):
        self.assertEqual(self.put(self.two_lines()).returncode, 0)
        r = self.put(self.two_lines(), if_absent=True, repo='other/repo')
        self.assertEqual((r.returncode, r.stdout.strip()), (0, '2'), r.stderr)
        self.assertEqual([x['repo'] for x in self.spooled()], ['owner/repo'] * 2 + ['other/repo'] * 2)
        self.assertEqual(self.put(self.two_lines(), if_absent=True, repo='other/repo').returncode, 6)
        self.assertEqual(self.put([], unread=True).returncode, 0)
        r = self.put([], unread=True, if_absent=True, repo='other/repo')
        self.assertEqual((r.returncode, r.stdout.strip()), (0, '1'), r.stderr)

    def test_10361_S8_probe_refuses_a_status_log_that_is_a_fifo_without_blocking(self):
        log = self.spool.parent / 'status-events.jsonl'
        log.parent.mkdir(parents=True, exist_ok=True)
        os.mkfifo(log)
        r = subprocess.run(['python3', '-I', str(self.tool), 'spool', '--probe', '--spool', str(self.spool), '--status-log', str(log)],
                           text=True, capture_output=True, timeout=20)
        self.assertEqual(r.returncode, 4, r.stderr)

    def call(self, *args, lines=()):
        return subprocess.run(['python3', '-I', str(self.tool), 'spool', *args], input=''.join(line + '\n' for line in lines),
                              text=True, capture_output=True, timeout=20)

    def missing(self, *ids, repo='owner/repo'):
        return self.call('--missing', ','.join(ids), '--spool', str(self.spool), '--repo', repo)

    def test_10361_I1_identities_are_the_ones_the_write_stores_in_the_order_of_the_lines(self):
        lines = self.two_lines()
        ask = ['--identities', '--key', KP + '-10441', '--pr', '5614']
        self.assertEqual(self.put(lines).returncode, 0)
        stored = [row['identity'] for row in self.spooled()]
        self.spool.unlink()
        self.spool.parent.rmdir()
        r = self.call(*ask, lines=lines)
        self.assertEqual((r.returncode, r.stdout.split()), (0, stored), r.stderr)
        r = self.call(*ask, lines=[lines[1], lines[0], lines[1]])
        self.assertEqual((r.returncode, r.stdout.split()), (0, [stored[1], stored[0], stored[1]]), r.stderr)
        unread = self.call(*ask, '--unread')
        self.assertFalse(self.spool.parent.exists())
        self.assertEqual(self.put([], unread=True).returncode, 0)
        self.assertEqual((unread.returncode, unread.stdout.split()), (0, [self.spooled()[0]['identity']]), unread.stderr)

    def test_10361_I2_identities_refuse_a_line_they_cannot_take_and_wrong_use(self):
        keyed = ['--identities', '--key', KP + '-1', '--pr', '9']
        r = self.call(*keyed, lines=self.two_lines()[:1] + ['proof\t2026-11-16\tno text'])
        self.assertEqual((r.returncode, r.stdout), (2, ''), r.stderr)
        r = subprocess.run(['python3', '-I', str(self.tool), 'spool', *keyed], input=b'proof\t2026-11-16\task\t\xff\n', capture_output=True)
        self.assertEqual((r.returncode, r.stdout), (2, b''), r.stderr)
        for args in (keyed[:3], keyed[:1] + keyed[3:], keyed + ['--spool', str(self.spool)], keyed + ['--repo', 'o/r'], keyed + ['--if-absent'],
                     keyed + ['--probe'], keyed + ['--check'], keyed + ['--drop', '1'], keyed + ['--missing', 'a' * 64]):
            r = self.call(*args, lines=self.two_lines())
            self.assertEqual((r.returncode, r.stdout), (2, ''), args)

    def test_10361_I3_the_lines_are_read_as_utf_8_whatever_the_locale(self):
        env = {**os.environ, 'LC_ALL': 'C', 'PYTHONIOENCODING': 'latin-1'}
        args = ['python3', str(self.tool), 'spool', '--identities', '--key', KP + '-1', '--pr', '9']
        bad = subprocess.run(args, input=b'proof\t2026-11-16\task\t\xff\n', capture_output=True, env=env, timeout=20)
        self.assertEqual((bad.returncode, bad.stdout), (2, b''), bad.stderr)
        text = 'the live proof: owed \u2192 proof'
        good = subprocess.run(args, input=('proof\t2026-11-16\task\t' + text + '\n').encode(), capture_output=True, env=env, timeout=20)
        self.assertEqual((good.returncode, good.stdout.decode().split()),
                         (0, [self.identity('proof', '2026-11-16', text, key=KP + '-1', pr=9)]), good.stderr)

    def test_10361_M1_missing_prints_each_identity_no_owed_or_unread_row_of_this_repo_holds(self):
        self.assertEqual(self.put(self.two_lines()).returncode, 0)
        self.assertEqual(self.put([], unread=True).returncode, 0)
        held = [row['identity'] for row in self.spooled()]
        self.claim('c' * 64, self.a)
        with open(self.spool, 'a') as f:
            f.write(json.dumps({'kind': 'owed', 'identity': 'd' * 64, 'repo': 'owner/repo'}) + '\n')
        before = self.spool.read_bytes()
        r = self.missing(*held)
        self.assertEqual((r.returncode, r.stdout), (0, ''), r.stderr)
        r = self.missing('c' * 64, held[0], 'd' * 64, 'c' * 64)
        self.assertEqual((r.returncode, r.stdout.split()), (7, ['c' * 64, 'd' * 64, 'c' * 64]), r.stderr)
        r = self.missing(*held, repo='other/repo')
        self.assertEqual((r.returncode, r.stdout.split()), (7, held), r.stderr)
        self.assertEqual(self.spool.read_bytes(), before)

    def test_10361_M2_missing_without_a_spool_file_names_every_identity_and_creates_nothing(self):
        r = self.missing('a' * 64, 'b' * 64)
        self.assertEqual((r.returncode, r.stdout.split()), (7, ['a' * 64, 'b' * 64]), r.stderr)
        self.assertFalse(self.spool.parent.exists())

    def test_10361_M3_missing_says_4_when_the_spool_cannot_be_locked_or_read(self):
        self.spool.mkdir(parents=True)
        r = self.missing('a' * 64)
        self.assertEqual((r.returncode, r.stdout), (4, ''), r.stderr)
        self.spool.rmdir()
        os.mkfifo(self.spool)
        r = self.missing('a' * 64)
        self.assertEqual((r.returncode, r.stdout), (4, ''), r.stderr)
        self.spool.unlink()
        self.spool.write_text('')
        with open(self.spool) as held, mock.patch.dict(os.environ, OWE_SPOOL_LOCK_WAIT='0.2'):
            fcntl.flock(held, fcntl.LOCK_EX)
            r = self.missing('a' * 64)
        self.assertEqual((r.returncode, r.stdout), (4, ''), r.stderr)

    def test_10361_M4_missing_refuses_wrong_use(self):
        ids, spool, repo = ['--missing', 'a' * 64], ['--spool', str(self.spool)], ['--repo', 'owner/repo']
        for bad in ('', 'a' * 63, 'A' * 64, 'a' * 64 + ',', 'a' * 64 + '\n'):
            r = self.call('--missing', bad, *spool, *repo)
            self.assertEqual((r.returncode, r.stdout), (2, ''), repr(bad))
        for args in (ids + spool, ids + repo, ids + spool + ['--repo', ''], *(ids + spool + repo + extra for extra in (
                ['--key', KP + '-1'], ['--pr', '9'], ['--unread'], ['--if-absent'], ['--probe'], ['--drop', '1'], ['--check']))):
            r = self.call(*args)
            self.assertEqual((r.returncode, r.stdout), (2, ''), args)

    def test_10361_probe_is_a_call_of_its_own(self):
        for extra in (['--key', KP + '-1'], ['--pr', '9'], ['--repo', 'o/r'], ['--repo', ''], ['--key', ''], ['--check'], ['--if-absent'], ['--unread']):
            r = self.probe(*extra)
            self.assertEqual(r.returncode, 2, extra)
        r = subprocess.run(['python3', '-I', str(self.tool), 'spool', '--spool', str(self.spool), '--if-absent', '--check'], text=True, capture_output=True)
        self.assertEqual(r.returncode, 2)

    def drain(self, bucket=None, root=None, project='HIMMEL', chief='chief-a', now=None, tool=None, env=None):
        args = ['python3', '-I', str(tool or self.tool), '--bucket', str(bucket or self.a), '--now', str(now or self.now),
                '--spool', str(self.spool), '--project', project, '--chief', chief,
                '--handover-root', str(self.root) if root is None else str(root)]
        r = subprocess.run(args, input='[]', text=True, capture_output=True, env={**os.environ, **(env or {})})
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout)

    def spooled(self):
        return [json.loads(line) for line in self.spool.read_text().splitlines() if line.strip()]

    def claims(self, bucket=None):
        return [r for r in self.spooled() if r['kind'] == 'claim'
                and (bucket is None or r['bucket'] == os.path.realpath(bucket))]

    def claim(self, identity, bucket):
        with open(self.spool, 'a') as f:
            f.write(json.dumps(dict(kind='claim', schema=1, ts='2026-11-17T00:00:00Z', identity=identity,
                                    bucket=os.path.realpath(bucket))) + '\n')

    def past_step(self, bucket):
        return self.owe(bucket, 'add', '--chief', 'chief-a', '--kind', 'step', '--key', KP + '-10210',
                        '--text', 'run the accepted action by 2026-11-16')

    def two_lines(self):
        return ['proof\t2026-11-16\tthe live proof\tthe live proof: owed → proof by 2026-11-16',
                'operator\t2026-11-20\trotate the key\trotate the key: owed -> operator by 2026-11-20']

    def drain_fn(self, **kw):
        spec = importlib.util.spec_from_file_location('owed_events', self.tool)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        def owe(*args, metadata=None):
            r = subprocess.run(['bash', str(HERE / 'owe.sh'), *args, '--bucket', str(self.a)],
                               input=json.dumps(metadata) if metadata is not None else None, text=True, capture_output=True)
            if r.returncode:
                raise ValueError(r.stderr)
            return r.stdout.strip()
        return mod.drain(owe, str(self.a), str(self.spool), 'HIMMEL', 'chief-a', str(self.root), **kw)

    def test_11532_drain_key_pr_filter(self):
        self.put(self.two_lines(), key=KP + '-10441', pr=5614)
        self.put(self.two_lines(), key=KP + '-10441', pr=5615)
        self.put(self.two_lines(), key=KP + '-10442', pr=5700)
        self.assertEqual(self.drain_fn(key=KP + '-10441', pr=5615), [])
        self.assertEqual({(r['key'], r['source_pr']) for r in self.steps(self.a)}, {(KP + '-10441', 5615)})
        self.assertEqual(len(self.claims(self.a)), 2)
        self.assertEqual(self.drain_fn(key=KP + '-10442'), [])
        self.assertEqual({(r['key'], r['source_pr']) for r in self.steps(self.a)}, {(KP + '-10441', 5615), (KP + '-10442', 5700)})
        self.assertEqual(self.drain_fn(), [])
        self.assertEqual(len(self.steps(self.a)), 6)

    def test_11532_drain_sets_source_pr(self):
        self.put(self.two_lines())
        self.put([], unread=True, pr=5620)
        self.drain()
        self.assertEqual(sorted((r['source_pr'], r['actor']) for r in self.steps(self.a)),
                         [(5614, 'operator'), (5614, 'proof'), (5620, 'chief')])

    def test_11532_pull_then_tick_one_row(self):
        self.put(self.two_lines()[:1])
        self.assertEqual(self.drain_fn(key=KP + '-10441', pr=5614, label='N1'), [])
        self.drain()
        rows = self.steps(self.a)
        self.assertEqual(len(rows), 1)
        self.assertEqual((rows[0]['source_pr'], rows[0]['source_label']), (5614, 'N1'))
        self.assertEqual(len(self.claims(self.a)), 1)

    def test_the_drain_adds_spooled_rows_claims_them_and_projects_them_in_the_same_run(self):
        self.assertEqual(self.put(self.two_lines()).returncode, 0)
        owed = [r for r in self.spooled() if r['kind'] == 'owed']
        self.assertEqual([(r['who'], r['due'], r['schema']) for r in owed], [('proof', '2026-11-16', 1), ('operator', '2026-11-20', 1)])
        result = self.drain()
        rows = self.steps(self.a)
        self.assertEqual([r['identity'] for r in rows], [r['identity'] for r in owed])
        self.assertEqual({r['chief'] for r in rows}, {'chief-a'})
        self.assertEqual(rows[0]['text'], KP + '-10441 PR #5614: the live proof: owed → proof by 2026-11-16')
        self.assertEqual((rows[0]['actor'], 'due' in rows[0], rows[0]['action'], rows[0]['capability'], rows[0]['wake']),
                         ('proof', False, 'next-step', 'read-only proof worker', 'complete the accepted PR #5614 remainder'))
        self.assertEqual(sorted(c['identity'] for c in self.claims(self.a)), sorted(r['identity'] for r in owed))
        self.assertEqual(result['pending'], [rows[0]['id']])
        self.assertEqual(result['invalid_ids'], [])
        self.assertTrue(result['summary'].startswith('2:'), result['summary'])
        self.assertEqual(result['spool_bad'], [])

    def test_an_unread_row_drains_into_one_step_due_the_day_before_the_merge(self):
        self.assertEqual(self.put([], unread=True).returncode, 0)
        merged = datetime.datetime.now(datetime.timezone.utc).date()
        result = self.drain(now=int(time.time()))
        rows = self.steps(self.a)
        self.assertEqual(len(rows), 1)
        self.assertEqual((rows[0]['due'], rows[0]['actor']), (str(merged - datetime.timedelta(days=1)), 'chief'))
        self.assertTrue(rows[0]['text'].startswith(KP + '-10441 PR #5614: the owed lines of this partial merge could not be read'))
        self.assertEqual(result['stale_step_ids'], [rows[0]['id']])

    def test_a_second_drain_adds_nothing_and_a_closed_row_stays_closed(self):
        self.put(self.two_lines())
        self.drain()
        before = (len(self.steps(self.a)), len(self.claims()))
        self.drain()
        self.assertEqual((len(self.steps(self.a)), len(self.claims())), before)
        first = self.steps(self.a)[1]
        self.owe(self.a, 'close', '--id', first['id'], '--key', 'done-elsewhere')
        self.drain()
        rows = self.steps(self.a)
        self.assertEqual((len(rows), len(self.claims())), before)
        self.assertTrue(next(r for r in rows if r['id'] == first['id'])['closed'])

    def test_two_buckets_of_one_project_the_first_drain_keeps_the_rows(self):
        self.put(self.two_lines())
        self.drain()
        self.drain(bucket=self.b, chief='chief-b')
        self.assertEqual(len(self.steps(self.a)), 2)
        self.assertEqual((self.steps(self.b), self.claims(self.b)), ([], []))

    def test_a_claim_by_this_bucket_with_no_ledger_row_is_added_next_run_and_another_bucket_skips_it(self):
        self.put(self.two_lines()[:1])
        identity = self.spooled()[0]['identity']
        self.claim(identity, self.a)
        self.drain(bucket=self.b, chief='chief-b')
        self.assertEqual(self.steps(self.b), [])
        self.drain()
        self.assertEqual([r['identity'] for r in self.steps(self.a)], [identity])
        self.assertEqual(len(self.claims(self.a)), 1)

    def test_a_claim_by_a_deleted_bucket_is_no_claim(self):
        self.put(self.two_lines()[:1])
        gone = self.root / 'gone'
        gone.mkdir()
        self.claim(self.spooled()[0]['identity'], gone)
        gone.rmdir()
        self.drain()
        self.assertEqual(len(self.steps(self.a)), 1)

    def test_a_bucket_outside_the_handover_root_drains_nothing_and_still_projects(self):
        outside = Path(self.tmp.name) / 'elsewhere' / 'chief-x'
        outside.mkdir(parents=True)
        step = self.past_step(outside)
        self.put(self.two_lines())
        result = self.drain(bucket=outside)
        self.assertEqual([r['id'] for r in self.steps(outside)], [step])
        self.assertEqual(self.claims(), [])
        self.assertEqual(result['stale_step_ids'], [step])

    def test_a_handover_root_reached_through_a_symlink_drains_and_claims_with_the_real_path(self):
        link = Path(self.tmp.name) / 'linked root'
        link.symlink_to(self.root)
        self.put(self.two_lines()[:1])
        self.drain(bucket=link / 'chief-a', root=link)
        self.assertEqual(len(self.steps(self.a)), 1)
        self.assertEqual([c['bucket'] for c in self.claims()], [os.path.realpath(self.a)])

    def test_an_empty_handover_root_drains_nothing_and_still_projects(self):
        step = self.past_step(self.a)
        self.put(self.two_lines())
        result = self.drain(root='')
        self.assertEqual([r['id'] for r in self.steps(self.a)], [step])
        self.assertEqual(self.claims(), [])
        self.assertEqual(result['stale_step_ids'], [step])

    def test_a_row_of_another_project_is_not_drained(self):
        self.put(self.two_lines(), key='SALUS' + '-12')
        self.drain()
        self.assertEqual((self.steps(self.a), self.claims()), ([], []))

    def test_a_torn_last_line_then_a_valid_row_drains_the_valid_one_and_reports_the_torn_line(self):
        self.spool.parent.mkdir(parents=True)
        self.spool.write_text('{"kind":"owed","schema":1,"key":"HIMM')
        self.assertEqual(self.put(self.two_lines()[:1]).returncode, 0)
        self.assertEqual(self.spool.read_text().splitlines()[0], '{"kind":"owed","schema":1,"key":"HIMM')
        result = self.drain()
        rows = self.steps(self.a)
        self.assertEqual(len(rows), 1)
        self.assertEqual(result['spool_bad'], [1])
        self.assertEqual(result['pending'], [rows[0]['id']])

    def test_an_add_the_ledger_refuses_is_reported_claimed_first_and_drained_later(self):
        self.put(self.two_lines())
        refused = self.spooled()[1]['identity']
        kit = Path(self.tmp.name) / 'kit'
        kit.mkdir()
        shutil.copy(self.tool, kit / 'owed-events.py')
        for name in ('proof_wake.py', 'proof_staging.py'):
            shutil.copy(HERE / name, kit / name)
        record = Path(self.tmp.name) / 'adds.log'
        (kit / 'owe.sh').write_text(
            '#!/usr/bin/env bash\n'
            'if [ "$1" = add ]; then\n'
            '  id=""; prev=""; for a in "$@"; do [ "$prev" = --identity ] && id=$a; prev=$a; done\n'
            '  if grep -F \'"kind":"claim"\' "$STUB_SPOOL" | grep -F "\\"identity\\":\\"$id\\"" | grep -qF "$STUB_BUCKET"; then c=yes; else c=no; fi\n'
            '  printf \'%s %s\\n\' "$id" "$c" >> "$STUB_RECORD"\n'
            '  [ "$id" != "$STUB_REFUSE" ] || { echo "owe: refused" >&2; exit 2; }\n'
            'fi\n'
            'exec bash "$STUB_REAL" "$@"\n')
        env = dict(STUB_SPOOL=str(self.spool), STUB_BUCKET='"bucket":' + json.dumps(os.path.realpath(self.a)),
                   STUB_RECORD=str(record), STUB_REFUSE=refused, STUB_REAL=str(HERE / 'owe.sh'))
        result = self.drain(tool=kit / 'owed-events.py', env=env)
        self.assertEqual(result['spool_bad'], [2])
        self.assertEqual([r['identity'] for r in self.steps(self.a)], [self.spooled()[0]['identity']])
        spooled = {r['identity'] for r in self.spooled() if r['kind'] == 'owed'}
        adds = [line for line in record.read_text().splitlines() if line.split()[0] in spooled]
        self.assertEqual([line.split()[1] for line in adds], ['yes', 'yes'], adds)
        result = self.drain()
        self.assertEqual(result['spool_bad'], [])
        self.assertEqual(len(self.steps(self.a)), 2)
        self.assertEqual(sorted(c['identity'] for c in self.claims(self.a)), sorted(r['identity'] for r in self.steps(self.a)))

    def test_no_spool_file_is_an_empty_spool(self):
        step = self.past_step(self.a)
        result = self.drain()
        self.assertEqual(result['spool_bad'], [])
        self.assertFalse(self.spool.parent.exists())
        self.assertEqual(result['stale_step_ids'], [step])

    def test_a_spool_lock_held_past_the_wait_is_reported_and_the_ledger_is_still_projected(self):
        step = self.past_step(self.a)
        self.put(self.two_lines())
        with open(self.spool, 'a') as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            started = time.monotonic()
            result = self.drain(env=dict(OWE_SPOOL_LOCK_WAIT='1'))
            self.assertLess(time.monotonic() - started, 8)
        self.assertEqual(result['spool_bad'], ['file'])
        self.assertEqual(result['stale_step_ids'], [step])
        self.assertTrue(result['summary'].startswith('1:'), result['summary'])
        self.assertEqual(self.claims(), [])

    def test_an_unreadable_spool_is_reported_and_the_ledger_is_still_projected(self):
        step = self.past_step(self.a)
        self.spool.mkdir(parents=True)
        result = self.drain()
        self.assertEqual(result['spool_bad'], ['file'])
        self.assertEqual(result['stale_step_ids'], [step])

    def test_a_short_write_exits_4_and_leaves_the_spool_byte_for_byte(self):
        self.put(self.two_lines()[:1])
        before = self.spool.read_bytes()
        spec = importlib.util.spec_from_file_location('owed_events', self.tool)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        real = os.write

        def short(fd, data):
            real(fd, bytes(data)[:7])
            raise OSError(28, 'No space left on device')
        argv = ['spool', '--spool', str(self.spool), '--key', KP + '-10441', '--pr', '5615', '--repo', 'owner/repo']
        with mock.patch('os.write', short), mock.patch.object(sys, 'stdin', io.TextIOWrapper(io.BytesIO((self.two_lines()[1] + '\n').encode()))), \
                mock.patch.object(sys, 'stderr', io.StringIO()):
            rc = mod.main(argv)
        self.assertEqual(rc, 4)
        self.assertEqual(self.spool.read_bytes(), before)

    def test_check_lists_bad_lines_and_drop_removes_exactly_those(self):
        self.put(self.two_lines())
        good = self.spool.read_text().splitlines(keepends=True)
        self.spool.write_text(good[0] + 'not json\n' + good[1] + '{"kind":"owed","schema":9}\n' + good[0])
        before = self.spool.read_bytes().split(b'\n')
        check = subprocess.run(['python3', '-I', str(self.tool), 'spool', '--check', '--spool', str(self.spool)],
                               text=True, capture_output=True)
        self.assertEqual((check.returncode, check.stdout), (0, '2\n4\n'), check.stderr)
        drop = subprocess.run(['python3', '-I', str(self.tool), 'spool', '--drop', '2,4', '--spool', str(self.spool)],
                              text=True, capture_output=True)
        self.assertEqual(drop.returncode, 0, drop.stderr)
        self.assertEqual(self.spool.read_bytes(), b'\n'.join([before[0], before[2], before[4], b'']))
        self.drain()
        rows = len(self.steps(self.a))
        self.put(self.two_lines())
        self.drain()
        self.assertEqual(len(self.steps(self.a)), rows)
        self.assertEqual(len(self.claims(self.a)), 2)

    def test_a_row_with_an_unhashable_kind_or_deep_nesting_is_a_bad_line_and_the_rest_drains(self):
        self.put(self.two_lines())
        good = self.spool.read_text().splitlines(keepends=True)
        self.spool.write_text(good[0] + '{"schema":1,"kind":[]}\n' + '[' * 100000 + '\n' + good[1])
        check = subprocess.run(['python3', '-I', str(self.tool), 'spool', '--check', '--spool', str(self.spool)],
                               text=True, capture_output=True)
        self.assertEqual((check.returncode, check.stdout), (0, '2\n3\n'), check.stderr)
        self.assertEqual(self.drain()['spool_bad'], [2, 3])
        self.assertEqual(len(self.steps(self.a)), 2)

    def test_drop_replaces_the_spool_and_never_rewrites_the_file_in_place(self):
        self.put(self.two_lines())
        self.spool.write_text(self.spool.read_text() + 'not json\n')
        before = self.spool.read_bytes()
        with open(self.spool, 'rb') as old:
            drop = subprocess.run(['python3', '-I', str(self.tool), 'spool', '--drop', '3', '--spool', str(self.spool)],
                                  text=True, capture_output=True)
            self.assertEqual(drop.returncode, 0, drop.stderr)
            self.assertEqual(old.read(), before)
        self.assertEqual(self.spool.read_bytes(), before[:before.index(b'not json')])
        self.assertEqual(oct(self.spool.stat().st_mode & 0o777), '0o600')

    def test_an_append_that_waited_on_a_replaced_spool_lands_in_the_new_file(self):
        self.put(self.two_lines()[:1])
        spec = importlib.util.spec_from_file_location('owed_events', self.tool)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        real_lock, waiting, result = mod.spool_lock, threading.Event(), {}

        def lock(fd):
            waiting.set()
            real_lock(fd)
        argv = ['spool', '--spool', str(self.spool), '--key', KP + '-10441', '--pr', '5615', '--repo', 'owner/repo']
        replacement = self.spool.with_name('replacement')
        replacement.write_bytes(self.spool.read_bytes())
        with open(self.spool, 'rb') as held, mock.patch.object(mod, 'spool_lock', lock), \
                mock.patch.object(sys, 'stdin', io.TextIOWrapper(io.BytesIO((self.two_lines()[1] + '\n').encode()))):
            fcntl.flock(held, fcntl.LOCK_EX)
            worker = threading.Thread(target=lambda: result.update(rc=mod.main(argv)))
            worker.start()
            self.assertTrue(waiting.wait(10))
            os.replace(replacement, self.spool)
            fcntl.flock(held, fcntl.LOCK_UN)
            worker.join(20)
        self.assertEqual(result.get('rc'), 0)
        self.assertEqual([r['pr'] for r in self.spooled()], [5614, 5615])

    def test_a_ledger_already_holding_a_backfilled_identity_takes_only_the_claim(self):
        self.owe(self.a, 'add', '--chief', 'chief', '--kind', 'step', '--key', KP + '-10441', '--identity', C1_IDENTITY,
                 '--text', KP + '-10441 PR #5614: Proof of Part 1 on a fresh Linux test VM: owed → chief by 2026-11-27')
        self.assertEqual(self.put([C1_LINE]).returncode, 0)
        self.assertEqual(self.spooled()[0]['identity'], C1_IDENTITY)
        self.drain()
        self.assertEqual(len(self.ledger(self.a)), 1)
        self.assertEqual([c['identity'] for c in self.claims(self.a)], [C1_IDENTITY])


SINCE_SHA = 'd' * 40
SINCE_TS = '2026-11-16T10:00:00Z'


class ProofNotices(unittest.TestCase):
    """The tick's proof notices over the real ledger and the real proof_wake readers; no brief file, no launch."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.b = Path(self.tmp.name)
        self.now = 1794873600
        jira = self.b / 'jira'
        jira.write_text('#!/bin/sh\ncase "$1" in\n comment) printf "%s\\n" "$3" >> "$0.c.$2" ;;\n comments) cat "$0.c.$2" 2>/dev/null; exit 0 ;;\nesac\n')
        jira.chmod(0o755)
        self.jira = str(jira)

    def owe(self, *args, now=None):
        r = subprocess.run(['bash', str(HERE / 'owe.sh'), *args, '--bucket', str(self.b)], text=True, capture_output=True,
                           env={**os.environ, 'OWE_NOW_EPOCH': str(now or self.now), 'OWE_JIRA_CLI': self.jira})
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def proof_row(self, text, due='2026-11-30', source_pr=9001):
        meta = {'actor': 'proof', 'action': 'next-step', 'due': due, **({'source_pr': source_pr} if source_pr else {})}
        return self.owe('add', '--chief', 'c', '--kind', 'step', '--key', KP + '-10210', '--text', text, '--metadata', json.dumps(meta))

    def woken(self, wake, text='run the live proof', now=None):
        rid = self.proof_row(text)
        return self.owe('rewake', '--id', rid, '--wake', wake, '--reason', 'waits for the event', '--since-sha', SINCE_SHA,
                        '--since-ts', SINCE_TS, now=now)

    def run_events(self, now=None, repo=None):
        cmd = ['python3', str(MOVED), '--bucket', str(self.b), '--now', str(now or self.now)] + (['--repo', repo] if repo else [])
        r = subprocess.run(cmd, input='[]', text=True, capture_output=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout)

    def notices(self, event):
        return [r for r in json.loads(self.owe('list', '--all', '--json')) if r.get('event') == event]

    def test_no_proof_brief_written(self):
        rid = self.woken('now')
        legacy = self.proof_row('a legacy row', due='2026-11-16', source_pr=None)
        out = self.run_events()
        self.assertIn(rid, out['pending'])
        self.assertFalse((self.b / 'proof-wakes').exists())
        self.assertNotIn('proof_wakes', out)
        self.assertIn(legacy, out['pending'])

    def test_step_due_skips_woken(self):
        rid = self.woken('date:2026-11-20')
        later = self.now + 10 * 86400
        out = self.run_events(now=later)
        self.assertEqual((rid in out['pending'], rid in out['stale_ids'], rid in out['stale_step_ids'], rid in out['invalid_ids']),
                         (True, False, False, False), 'a woken row is a proof wake, not a stale step: expiry is its clock')
        plain = self.proof_row('a plain source_pr row', due='2026-11-17')
        self.assertNotIn(plain, self.run_events(now=later)['stale_step_ids'])

    def test_expired_notice_once(self):
        rid = self.woken('merged:' + KP + '-10210')
        late = self.now + 20 * 86400
        first = self.run_events(now=late)
        second = self.run_events(now=late + 3600)
        rows = self.notices('proof-wake-expired')
        self.assertEqual(len(rows), 1, 'exactly one chief notice, however many ticks')
        self.assertIn(rid, rows[0]['text'])
        self.assertEqual(rows[0]['id'] in first['pending'], True)
        self.assertEqual(self.run_events(now=self.now)['pending'], [], 'not expired yet: no notice')
        self.assertEqual(len(self.notices('proof-wake-expired')), 1)
        self.assertEqual(second['pending'].count(rows[0]['id']), 1)

    def close(self, rid, key='seen'):
        self.owe('close', '--id', rid, '--key', key)

    def open_notices(self, event):
        return [r for r in self.notices(event) if not r['closed']]

    def test_staged_notice_is_one_open_row_across_weeks_and_returns_a_week_after_it_was_acknowledged(self):
        vm = self.proof_row('run it on a fresh test VM')
        mac = self.proof_row('ask Goomal to run it on the Mac station')
        self.run_events()
        self.assertEqual(sorted(r['source_id'] for r in self.notices('proof-staged')), [vm, mac])
        digest = self.notices('operator-digest')
        self.assertEqual([r['source_id'] for r in digest], [mac], 'a Mac need also gets an operator-digest item, a VM need does not')
        self.assertEqual(digest[0]['text'], 'Needs you: ' + KP + '-10210 waits on a Mac: ask Goomal to run it on the Mac station.')
        self.assertEqual(self.run_events(now=self.now + 8 * 86400)['operator_digest'], [digest[0]['id']])
        self.assertEqual((len(self.notices('proof-staged')), len(self.notices('operator-digest'))), (2, 1), 'another ISO week adds no copy')
        self.close(digest[0]['id'], 'telegram-msg-7')
        for row in self.notices('proof-staged'):
            self.close(row['id'])
        self.owe('close', '--id', vm, '--key', KP + '-10210', '--proof-result', 'PASS', '--proof-artifact', 'doc:1', now=self.now)
        self.run_events(now=self.now + 16 * 86400)
        self.assertEqual([r['source_id'] for r in self.open_notices('proof-staged')], [mac], 'the chief is reminded of the open row only')
        self.assertEqual(self.open_notices('operator-digest'), [], 'a delivered ask is not sent again')

    def test_an_ask_that_is_a_question_keeps_its_own_end_mark(self):
        self.proof_row('can you run it on the Mac station?')
        self.run_events()
        self.assertTrue(self.notices('operator-digest')[0]['text'].endswith('Mac station?'))

    def test_a_question_cut_for_length_keeps_its_end_mark(self):
        self.proof_row('can you run it on the Mac station ' + 'and check the output ' * 15 + 'today?')
        self.run_events()
        self.assertTrue(self.notices('operator-digest')[0]['text'].endswith('…?'))

    def weekly(self, event, source, text, actor):
        return self.owe('add', '--chief', 'chief', '--kind', 'ruling', '--text', text, '--identity', os.urandom(32).hex(),
                        '--metadata', json.dumps(dict(actor=actor, action='notify', event=event, source_id=source)))

    def test_weekly_copies_written_before_are_folded_into_one_plain_ask(self):
        mac = self.proof_row('run it on the Mac station')
        old = [self.weekly('operator-digest', mac, 'bypass wording', 'operator') for _ in range(2)]
        staged = [self.weekly('proof-staged', mac, 'waits', 'chief') for _ in range(2)]
        out = self.run_events()
        self.assertEqual([r['id'] for r in self.open_notices('proof-staged')], staged[1:])
        asks = self.open_notices('operator-digest')
        self.assertEqual([r['id'] for r in asks], out['operator_digest'])
        self.assertEqual(len(asks), 1)
        self.assertNotIn(asks[0]['id'], old)
        self.assertTrue(asks[0]['text'].startswith('Needs you: '))

    def test_an_ask_acknowledged_under_the_old_identity_is_not_raised_again(self):
        mac = self.proof_row('run it on the Mac station')
        self.close(self.weekly('operator-digest', mac, 'old', 'operator'))
        self.assertEqual((self.run_events()['operator_digest'], self.open_notices('operator-digest')), ([], []))

    def test_closing_one_weekly_copy_does_not_drop_an_ask_still_waiting(self):
        mac = self.proof_row('run it on the Mac station')
        copies = [self.weekly('operator-digest', mac, 'old', 'operator') for _ in range(2)]
        self.close(copies[0], 'duplicate')
        self.assertEqual(len(self.run_events()['operator_digest']), 1)

    def test_a_notice_that_outlived_its_closed_source_is_closed(self):
        mac = self.proof_row('run it on the Mac station')
        self.close_proof(mac)
        stale = self.weekly('operator-digest', mac, 'stale', 'operator')
        other = self.weekly('operator-digest', KP + '-1', 'a readiness ask', 'operator')
        out = self.run_events()
        self.assertEqual([r['id'] for r in self.open_notices('operator-digest')], [other])
        self.assertNotIn(stale, out['operator_digest'])

    def test_staged_notice_closed_in_a_later_week_is_not_re_raised_within_seven_days(self):
        mac = self.proof_row('ask Goomal to run it on the Mac station')
        self.run_events()
        first = self.notices('proof-staged')[0]['id']
        w2 = self.now + 8 * 86400
        self.run_events(now=w2)
        self.owe('close', '--id', first, '--key', 'seen', now=w2)
        self.run_events(now=w2 + 3600)
        self.assertEqual(self.open_notices('proof-staged'), [], 'closing in W2 must not re-raise immediately on the next tick')
        self.run_events(now=w2 + 7 * 86400 - 1)
        self.assertEqual(self.open_notices('proof-staged'), [], 'still suppressed one second before the seven-day cutoff')
        self.run_events(now=w2 + 7 * 86400)
        self.assertEqual([r['source_id'] for r in self.open_notices('proof-staged')], [mac], 'returns once 7 days have passed since close')

    def test_staged_notice_with_changed_need_is_raised_within_seven_days(self):
        rid = self.proof_row('ask Goomal to run it on the Mac station')
        self.run_events()
        first = self.notices('proof-staged')[0]['id']
        self.owe('close', '--id', first, '--key', 'seen', now=self.now)
        ledger = self.b / 'owed.jsonl'
        lines = [json.loads(line) for line in ledger.read_text().splitlines() if line.strip()]
        for rec in lines:
            if rec.get('op') == 'add' and rec.get('id') == rid:
                rec['text'] = 'run it with a GitHub token'
        ledger.write_text(''.join(json.dumps(rec) + '\n' for rec in lines))
        self.run_events(now=self.now + 3600)
        opened = self.open_notices('proof-staged')
        self.assertEqual([r['source_id'] for r in opened], [rid], 'a changed need must raise a new notice immediately')
        self.assertIn('gh-token', opened[0]['text'])

    def close_proof(self, rid):
        self.owe('close', '--id', rid, '--key', KP + '-10210', '--proof-result', 'PASS', '--proof-artifact', 'doc:1')


class OldPathForwarder(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.t = Path(self.tmp.name)

    def test_old_path_cli_forwards_arguments_and_exit_code_to_moved_file(self):
        handover = self.t / 'scripts' / 'handover'
        kit = handover / 'chief-kit'
        kit.mkdir(parents=True)
        shutil.copy(OLD_TOOL, kit / 'owed-events.py')
        (handover / 'owed-events.py').write_text(
            'import sys\nprint("forwarded:" + "|".join(sys.argv[1:]))\nsys.exit(7)\n'
        )
        r = subprocess.run(['python3', '-I', str(kit / 'owed-events.py'), 'spool', '--key', 'ACME 1', '--pr', '9'],
                           text=True, capture_output=True)
        self.assertEqual(r.returncode, 7, r.stderr)
        self.assertEqual(r.stdout.strip(), 'forwarded:spool|--key|ACME 1|--pr|9')

    def test_old_path_module_import_forwards_to_moved_file(self):
        handover = self.t / 'scripts' / 'handover'
        kit = handover / 'chief-kit'
        kit.mkdir(parents=True)
        shutil.copy(OLD_TOOL, kit / 'owed-events.py')
        (handover / 'owed-events.py').write_text(
            'SENTINEL = "from-moved"\ndef drain(*args, **kwargs):\n    return ["moved", args, kwargs]\n'
        )
        spec = importlib.util.spec_from_file_location('owed_events_fwd_probe', kit / 'owed-events.py')
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        self.assertEqual(getattr(mod, 'SENTINEL', None), 'from-moved')
        self.assertEqual(mod.drain(1, key='ACME-1'), ['moved', (1,), {'key': 'ACME-1'}])

    def test_old_path_refuses_symlink_escape(self):
        handover = self.t / 'scripts' / 'handover'
        kit = handover / 'chief-kit'
        kit.mkdir(parents=True)
        shutil.copy(OLD_TOOL, kit / 'owed-events.py')
        outside = self.t / 'outside.py'
        outside.write_text('print("escaped")\n')
        (handover / 'owed-events.py').symlink_to(outside)
        r = subprocess.run(['python3', '-I', str(kit / 'owed-events.py'), '--help'],
                           text=True, capture_output=True)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('is not a file beside chief-kit', r.stderr)
        self.assertNotIn('escaped', r.stdout)

    def test_old_path_runs_live_cli_and_proof_wake_import(self):
        r = subprocess.run(
            ['python3', '-I', str(OLD_TOOL), 'spool', '--identities', '--key', KP + '-10441', '--pr', '5614'],
            input=C1_LINE + '\n', text=True, capture_output=True,
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), C1_IDENTITY)

        bucket = self.t / 'bucket'
        bucket.mkdir()
        r = subprocess.run(
            ['python3', '-I', str(OLD_TOOL), '--bucket', str(bucket), '--now', '1794873600'],
            input='[]', text=True, capture_output=True,
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(json.loads(r.stdout)['pending'], [])

        spec = importlib.util.spec_from_file_location('proof_wake_load_check', HERE / 'proof_wake.py')
        pw = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(pw)
        events = pw.load_events()
        self.assertTrue(callable(events.drain))
        self.assertTrue(callable(events.spool_lines))
        self.assertTrue(callable(events.spool_row))


if __name__ == '__main__':
    unittest.main()
