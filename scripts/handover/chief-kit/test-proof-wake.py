#!/usr/bin/env python3
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))


def load(name, filename):
    spec = importlib.util.spec_from_file_location(name, HERE / filename)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class NeedsForRow(unittest.TestCase):
    def test_needs_for_row_negatives(self):
        staging = load('proof_staging', 'proof_staging.py')
        names = lambda text, line='': [n for n, _, _ in staging.needs_for_row(text, line)]
        self.assertEqual(names('run it on a fresh test VM'), ['vm'])
        self.assertEqual(names('Run the proof on this station, not on a fresh test VM'), [])
        self.assertEqual(names('do not use a test VM for this proof'), ['vm'], 'only the not-on forms are negations')
        self.assertEqual(staging.needs_for_row('run it on the test VM', '')[0][:2], ('vm', 'vm'))
        self.assertEqual(names('there is no VM for this, run it on the station'), [])
        self.assertEqual(names('macOS is out of scope for this proof'), [])
        self.assertEqual(names('run the macOS run on the Mac station'), ['mac'])
        self.assertEqual(staging.needs_for_row('ask Goomal to run it', '')[0][:2], ('mac', 'operator'))
        self.assertEqual(names('a plain station proof'), [])

    def test_needs_for_row_reads_only_its_row_and_the_staging_line(self):
        staging = load('proof_staging', 'proof_staging.py')
        self.assertEqual([n for n, _, _ in staging.needs_for_row('run it on the station', 'gh-token, vm')], ['gh-token', 'vm'])
        self.assertEqual([n for n, _, _ in staging.needs_for_row('run it on the station', 'none')], [])
        self.assertEqual([n for n, _, _ in staging.needs_for_row('use a GO file', 'sudoedit the config')], ['operator-step', 'go-file'])


class Fixture(unittest.TestCase):
    NOW = 1796126400

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        t = Path(os.path.realpath(self.tmp.name))
        self.t = t
        self.root = t / 'handovers'
        self.bucket = self.root / 'u' / 'b'
        self.bucket.mkdir(parents=True)
        self.spool = t / 'state' / 'owe-spool.jsonl'
        gh = t / 'gh'
        gh.write_text('#!/bin/sh\necho "gh $*" >> "$STUB_DIR/gh.log"\n'
                      '[ ! -e "$STUB_DIR/fail-$3" ] || exit 1\n'
                      '[ ! -e "$STUB_DIR/hang-$3" ] || sleep 60\n'
                      'cat "$STUB_DIR/body-$3" 2>/dev/null\nexit 0\n')
        gh.chmod(0o755)
        jira = t / 'jira'
        jira.write_text('#!/bin/sh\ncase "$1" in\n comment) printf "%s\\n" "$3" >> "$STUB_DIR/c.$2" ;;\n comments) cat "$STUB_DIR/c.$2" 2>/dev/null; exit 0 ;;\nesac\n')
        jira.chmod(0o755)
        self.env = {**os.environ, 'HANDOVER_DIR': str(self.root), 'PROOF_WAKE_GH': str(gh), 'STUB_DIR': str(t),
                    'OWE_JIRA_CLI': str(jira), 'OWE_NOW_EPOCH': str(self.NOW), 'PROOF_WAKE_GH_TIMEOUT': '2'}

    def owe(self, *args, check=True, stdin=None):
        r = subprocess.run(['bash', str(HERE / 'owe.sh'), *args, '--bucket', str(self.bucket)], input=stdin, text=True,
                           capture_output=True, env=self.env)
        if check:
            self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip() if check else r

    def ledger(self):
        return json.loads(self.owe('list', '--all', '--json'))

    def spool_put(self, key, pr, lines):
        r = subprocess.run(['python3', '-I', str(HERE / 'owed-events.py'), 'spool', '--spool', str(self.spool), '--key', key,
                            '--pr', str(pr), '--repo', 'owner/repo'], input=''.join(l + '\n' for l in lines), text=True,
                           capture_output=True, env=self.env)
        self.assertEqual(r.returncode, 0, r.stderr)

    def wake(self, *args, env=None):
        return subprocess.run(['python3', str(HERE / 'proof_wake.py'), *args], text=True, capture_output=True,
                              env={**self.env, **(env or {})})

    def body(self, pr, text):
        (self.t / ('body-%s' % pr)).write_text(text)


OWED = 'proof\t2026-12-05\tthe live proof\tthe live proof: owed → proof by 2026-12-05'


class Pull(Fixture):
    def pull(self, key='ACME-9101', pr=9001, label='N1', spool=None, extra=(), env=None):
        return self.wake('pull', '--bucket', str(self.bucket), '--key', key, '--pr', str(pr), '--label', label,
                         '--spool', str(self.spool if spool is None else spool), *extra, env=env)

    def test_pull_labels_only_own_pr(self):
        self.spool_put('ACME-9101', 9001, [OWED])
        self.spool_put('ACME-9101', 9002, ['proof\t2026-12-06\tother\tother: owed → proof by 2026-12-06'])
        self.spool_put('ACME-9102', 9003, [OWED])
        r = self.pull(pr=9002, label='N7')
        self.assertEqual(r.returncode, 0, r.stderr)
        rows = [x for x in self.ledger() if x['kind'] == 'step']
        self.assertEqual([(x['key'], x['source_pr'], x['source_label']) for x in rows], [('ACME-9101', 9002, 'N7')])
        self.assertEqual(r.stdout.split(), [rows[0]['id']])
        self.assertEqual(self.pull(pr=9002, label='N7').stdout.split(), [])

    def test_pull_missing_input_13(self):
        self.spool_put('ACME-9101', 9001, [OWED])
        self.assertEqual(self.pull(spool='').returncode, 13)
        self.assertEqual(self.pull(key='NOKEY').returncode, 13)
        self.assertEqual(self.pull(env={'HANDOVER_DIR': str(self.t / 'absent')}).returncode, 13)
        (self.t / 'other').mkdir()
        self.assertEqual(self.pull(env={'HANDOVER_DIR': str(self.t / 'other')}).returncode, 13, 'a bucket outside the root')
        self.assertEqual(self.pull(label='').returncode, 13)
        self.assertEqual([x for x in self.ledger() if x['kind'] == 'step'], [])

    def test_pull_rebuild_from_body(self):
        self.body(9001, '## Ticket coverage\n- run the live proof: owed → proof by 2026-12-05\n- sign: owed → chief by 2026-12-06\n')
        r = self.pull(extra=('--rebuild-from-body', '--repo', 'owner/repo'))
        self.assertEqual(r.returncode, 0, r.stderr)
        rows = [x for x in self.ledger() if x['kind'] == 'step']
        self.assertEqual([(x['actor'], x['source_pr'], x['source_label']) for x in rows], [('proof', 9001, 'N1')])
        self.assertIn('run the live proof', rows[0]['text'])
        self.assertEqual(r.stdout.split(), [rows[0]['id']])
        again = self.pull(extra=('--rebuild-from-body', '--repo', 'owner/repo'))
        self.assertEqual((again.returncode, again.stdout.split()), (0, []))
        self.assertEqual(len([x for x in self.ledger() if x['kind'] == 'step']), 1)

    def test_pull_rebuild_gh_unreadable_13(self):
        (self.t / 'fail-9001').write_text('')
        self.assertEqual(self.pull(extra=('--rebuild-from-body', '--repo', 'owner/repo')).returncode, 13)
        (self.t / 'fail-9001').unlink()
        (self.t / 'hang-9001').write_text('')
        self.assertEqual(self.pull(extra=('--rebuild-from-body', '--repo', 'owner/repo')).returncode, 13)


SHA = 'd' * 40
TS = '2026-12-01T10:00:00Z'


class Predicate(unittest.TestCase):
    def test_predicate_table(self):
        pw = load('proof_wake', 'proof_wake.py')
        table = [
            ({'kind': 'proof'}, True),
            ({'kind': 'proof', 'actor': 'chief'}, True),
            ({'kind': 'proof', 'actor': 'chief', 'action': 'validate-proof'}, False),
            ({'kind': 'step', 'actor': 'proof'}, True),
            ({'kind': 'step', 'actor': 'proof', 'action': 'next-step'}, True),
            ({'kind': 'step', 'actor': 'chief'}, False),
            ({'kind': 'step', 'actor': 'worker'}, False),
            ({'kind': 'step'}, False),
            ({'kind': 'ticket'}, False),
            ({'kind': 'ruling', 'actor': 'proof'}, False),
        ]
        for row, want in table:
            with self.subTest(row=row):
                self.assertEqual(pw.is_proof_row(row), want)
                r = subprocess.run(['python3', str(HERE / 'proof_wake.py'), 'is-proof-row'], input=json.dumps(row), text=True, capture_output=True)
                self.assertEqual(r.returncode, 0 if want else 1)

    def test_owned_by_source_pr(self):
        pw = load('proof_wake', 'proof_wake.py')
        rows = [{'id': 'o1', 'kind': 'step', 'actor': 'proof', 'source_pr': 9001, 'closed': False},
                {'id': 'o2', 'kind': 'step', 'actor': 'proof', 'source_pr': 9002, 'closed': False},
                {'id': 'o3', 'kind': 'step', 'actor': 'chief', 'source_pr': 9001, 'closed': False},
                {'id': 'o4', 'kind': 'step', 'actor': 'proof', 'source_pr': 9001, 'closed': True}]
        self.assertEqual([r['id'] for r in pw.owned(rows, 9001)], ['o1', 'o4'])

    def test_owned_by_legacy_wake_text(self):
        pw = load('proof_wake', 'proof_wake.py')
        rows = [{'id': 'o1', 'kind': 'step', 'actor': 'proof', 'wake': 'complete the accepted PR #9001 remainder', 'closed': False},
                {'id': 'o2', 'kind': 'step', 'actor': 'proof', 'wake': 'complete the accepted PR #9002 remainder', 'source_label': 'N1', 'closed': False},
                {'id': 'o3', 'kind': 'step', 'actor': 'proof', 'source_label': 'N1', 'closed': False},
                {'id': 'o4', 'kind': 'step', 'actor': 'proof', 'source_pr': 9002, 'source_label': 'N1', 'closed': False}]
        self.assertEqual([r['id'] for r in pw.owned(rows, 9001, 'N1')], ['o1', 'o3'], 'explicit PR evidence beats the label')

    def test_superseded_row_not_double(self):
        pw = load('proof_wake', 'proof_wake.py')
        rows = [{'id': 'o1', 'kind': 'step', 'actor': 'proof', 'source_pr': 9001, 'closed': True},
                {'id': 'o2', 'kind': 'step', 'actor': 'proof', 'source_pr': 9001, 'rewake_of': 'o1', 'proof_wake': {'kind': 'now'}, 'closed': False}]
        self.assertEqual([r['id'] for r in pw.owned(rows, 9001)], ['o2'])

    def test_a_rewoken_successor_of_a_superseding_row_stays_owned(self):
        pw = load('proof_wake', 'proof_wake.py')
        rows = [{'id': 'o1', 'kind': 'step', 'actor': 'proof', 'source_pr': 9001, 'closed': True, 'superseded_by': 'o2'},
                {'id': 'o2', 'kind': 'step', 'actor': 'proof', 'closed': True},
                {'id': 'o3', 'kind': 'step', 'actor': 'proof', 'rewake_of': 'o2', 'proof_wake': {'kind': 'now'}, 'closed': False}]
        self.assertIn('o3', [r['id'] for r in pw.owned(rows, 9001)])

    def test_a_rewake_of_without_a_proof_wake_does_not_pull_in_another_prs_row(self):
        pw = load('proof_wake', 'proof_wake.py')
        rows = [{'id': 'o1', 'kind': 'step', 'actor': 'proof', 'source_pr': 9001, 'closed': True, 'superseded_by': 'o2'},
                {'id': 'o2', 'kind': 'step', 'actor': 'proof', 'closed': True},
                {'id': 'o3', 'kind': 'step', 'actor': 'proof', 'source_pr': 9002, 'rewake_of': 'o2', 'closed': False}]
        self.assertNotIn('o3', [r['id'] for r in pw.owned(rows, 9001)])

    def test_owned_ignores_a_forged_rewake_of(self):
        pw = load('proof_wake', 'proof_wake.py')
        rows = [{'id': 'o1', 'kind': 'step', 'actor': 'proof', 'source_pr': 9001, 'closed': False},
                {'id': 'o2', 'kind': 'step', 'actor': 'chief', 'rewake_of': 'o1', 'closed': False},
                {'id': 'o3', 'kind': 'step', 'actor': 'proof', 'source_pr': 9001, 'rewake_of': 'o1', 'closed': False}]
        self.assertEqual([r['id'] for r in pw.owned(rows, 9001)], ['o1', 'o3'], 'only a row carrying a proof_wake replaces another')

    def test_validation_hold_row_level(self):
        pw = load('proof_wake', 'proof_wake.py')
        rows = [{'id': 'o1', 'kind': 'step', 'actor': 'proof', 'closed': False},
                {'id': 'o2', 'kind': 'step', 'actor': 'proof', 'closed': False},
                {'id': 'o3', 'kind': 'proof', 'action': 'validate-proof', 'owed_refs': ['o1'], 'closed': False},
                {'id': 'o4', 'kind': 'proof', 'action': 'validate-proof', 'owed_refs': ['o2'], 'closed': True}]
        self.assertEqual(pw.validation_hold(rows), {'o1'})


class Check(Fixture):
    DOC = 'ACME-9101-N19101-fixture-2026-12-01.md'

    def setUp(self):
        super().setUp()
        self.env['PROOF_WAKE_NOW'] = str(self.NOW)
        self.doc = self.bucket / self.DOC
        self.doc.write_text('---\nresume_cwd: /nowhere\n---\n> your chief is **`HIMMEL-nextleg-chief`**\n## Results\n- 10:00 LIVE x\n')

    def row(self, text='run the live proof', pr=9001, due='2026-12-05', extra=None):
        meta = {'actor': 'proof', 'due': due, 'action': 'next-step', 'source_pr': pr, **(extra or {})}
        return self.owe('add', '--chief', 'c', '--kind', 'step', '--key', 'ACME-9101', '--text', text, '--metadata', json.dumps(meta))

    def raw(self, **fields):
        path = self.bucket / 'owed.jsonl'
        n = sum(1 for l in path.read_text().splitlines() if '"op":"add"' in l) if path.exists() else 0
        row = {'op': 'add', 'id': 'o%d' % (n + 1), 'ts': '2026-12-01T12:00:00Z', 'epoch': self.NOW, 'chief': 'c', 'kind': 'step',
               'key': 'ACME-9101', 'text': 'raw proof', 'actor': 'proof', 'due': '2026-12-05', 'source_pr': 9001, **fields}
        with open(path, 'a') as f:
            f.write(json.dumps(row) + '\n')
        return row['id']

    def close_pass(self, rid):
        self.owe('close', '--id', rid, '--key', 'ACME-9101', '--proof-result', 'PASS', '--proof-artifact', 'doc:1')

    def rewake(self, rid, wake, reason='waits on the nightly run', env=None, since=True):
        args = ['rewake', '--id', rid, '--wake', wake, '--reason', reason] + (['--since-sha', SHA, '--since-ts', TS] if since else [])
        r = subprocess.run(['bash', str(HERE / 'owe.sh'), *args, '--bucket', str(self.bucket)], text=True, capture_output=True,
                           env={**self.env, **(env or {})})
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def check(self, prs=(9001,), bullet=None, pull=False, backstop=False, doc=None, env=None, nopr=False):
        args = ['check', '--bucket', str(self.bucket), '--doc', str(doc or self.doc), '--spool', str(self.spool), '--repo', 'owner/repo']
        if not nopr:
            for pr in prs:
                args += ['--pr', str(pr), '--merge-sha', SHA, '--merge-ts', TS]
        if bullet is not None:
            f = self.t / 'bullet.txt'
            f.write_text(bullet)
            args += ['--bullet-text', str(f)]
        if pull:
            args += ['--pull', '--label', 'N19101']
        if backstop:
            args += ['--backstop']
        return self.wake(*args, env=env)

    def test_a_superseding_row_inherits_the_ownership_of_the_row_it_replaces(self):
        self.row()
        self.owe('add', '--chief', 'c', '--kind', 'step', '--key', 'ACME-9101', '--text', 'a bare replacement', '--metadata',
                 json.dumps({'actor': 'proof', 'action': 'next-step', 'due': '2026-12-05'}))
        self.owe('close', '--id', 'o1', '--superseded-by', 'o2')
        r = self.check()
        self.assertEqual(r.returncode, 12)
        self.assertIn('BLOCKING o2', r.stderr)

    def test_a_rewake_of_cycle_is_unreadable_and_does_not_hang(self):
        self.owe('add', '--chief', 'c', '--kind', 'step', '--key', 'ACME-9101', '--text', 'loops', '--metadata',
                 json.dumps({'actor': 'proof', 'due': '2026-12-05', 'source_pr': 9001, 'rewake_of': 'o1'}))
        r = self.check()
        self.assertEqual(r.returncode, 13)
        self.assertIn('loops back', r.stderr)

    def test_a_malformed_spool_record_is_unreadable(self):
        self.row()
        self.spool.parent.mkdir(parents=True, exist_ok=True)
        self.spool.write_text('not json\n')
        self.assertEqual(self.check().returncode, 13)

    def test_a_forged_rewake_of_row_does_not_hide_an_open_proof(self):
        self.row()
        self.owe('add', '--chief', 'c', '--kind', 'step', '--key', 'ACME-9101', '--text', 'forged', '--metadata',
                 json.dumps({'actor': 'chief', 'rewake_of': 'o1'}))
        self.assertEqual(self.check().returncode, 12)

    def test_a_body_line_that_only_ends_like_a_row_text_is_not_in_the_ledger(self):
        self.body(9001, '## Ticket coverage\n- run the live proof: owed \u2192 proof by 2026-12-05\n')
        rid = self.row(text='ACME-9101 PR #9001: rerun the live proof: owed \u2192 proof by 2026-12-05')
        self.close_pass(rid)
        r = self.check()
        self.assertEqual(r.returncode, 12)
        self.assertIn('owed line not in the ledger: run the live proof', r.stderr)

    def test_a_body_line_with_a_negating_prefix_is_not_the_row(self):
        self.body(9001, '## Ticket coverage\n- run the live proof: owed \u2192 proof by 2026-12-05\n')
        rid = self.row(text='ACME-9101 PR #9001: do not run the live proof: owed \u2192 proof by 2026-12-05')
        self.close_pass(rid)
        self.assertEqual(self.check().returncode, 12)

    def test_is_proof_row_prints_its_answer_beside_the_exit_code(self):
        for row, word, rc in (({'kind': 'proof'}, 'proof', 0), ({'kind': 'ticket'}, 'not-proof', 1)):
            r = subprocess.run(['python3', str(HERE / 'proof_wake.py'), 'is-proof-row'], input=json.dumps(row), text=True, capture_output=True)
            self.assertEqual((r.returncode, r.stdout.strip()), (rc, word))

    def test_check_passes_with_no_rows(self):
        self.body(9001, '')
        self.assertEqual(self.check().returncode, 0)

    def test_pass_closed(self):
        rid = self.row()
        self.assertEqual(self.check().returncode, 12)
        self.close_pass(rid)
        self.assertEqual(self.check().returncode, 0)

    def test_pass_closed_pass_with_body_line(self):
        self.body(9001, '## Ticket coverage\n- run the live proof: owed \u2192 proof by 2026-12-05\n')
        rid = self.row(text='ACME-9101 PR #9001: run the live proof: owed \u2192 proof by 2026-12-05')
        self.close_pass(rid)
        r = self.check()
        self.assertEqual((r.returncode, r.stderr), (0, ''))

    def test_pass_woken_date(self):
        rid = self.row()
        self.rewake(rid, 'date:2026-12-05')
        self.assertEqual(self.check().returncode, 0)

    def test_merges_blocks_in_s1(self):
        wake = {'kind': 'merges', 'arg': '20', 'reason': 'r', 'attempt': 1, 'origin_ts': TS, 'expires': '2026-12-14', 'since': {'sha': SHA, 'ts': TS}}
        self.raw(proof_wake=wake)
        r = self.check()
        self.assertEqual(r.returncode, 12)
        self.assertIn('BLOCKING o1 ACME-9101', r.stderr)

    def test_now_blocks(self):
        rid = self.row()
        self.rewake(rid, 'now', 'run it')
        self.assertEqual(self.check().returncode, 12)

    def test_expired_blocks(self):
        rid = self.row()
        self.rewake(rid, 'date:2026-11-20', env={'OWE_NOW_EPOCH': str(self.NOW - 20 * 86400)}, since=True)
        r = self.check(env={'PROOF_WAKE_NOW': str(self.NOW + 30 * 86400)})
        self.assertEqual(r.returncode, 12)

    def test_attempt_4_blocks(self):
        wake = {'kind': 'date', 'arg': '2026-12-05', 'reason': 'r', 'attempt': 4, 'origin_ts': TS, 'expires': '2026-12-14', 'since': {'sha': SHA, 'ts': TS}}
        self.raw(proof_wake=wake)
        self.assertEqual(self.check().returncode, 12)

    def test_staged_vm_passes_and_no_vm_blocks(self):
        self.row(text='run it on a fresh test VM')
        self.assertEqual(self.check().returncode, 0)
        self.row(text='there is no VM for this')
        r = self.check()
        self.assertEqual(r.returncode, 12)
        self.assertIn('BLOCKING o2', r.stderr)

    def test_backstop_escaped_now_passes(self):
        rid = self.row()
        self.rewake(rid, 'now', 'escaped the wrap gate (N19101)', since=False)
        self.assertEqual(self.check().returncode, 12)
        self.assertEqual(self.check(backstop=True).returncode, 0)

    def test_not_owned_also_open(self):
        self.row(pr=9002, text='another merge owes this')
        r = self.check()
        self.assertEqual(r.returncode, 0)
        self.assertIn('ALSO-OPEN o1 ACME-9101', r.stderr)

    def test_prose_unowned_id_blocks(self):
        rid = self.row()
        self.close_pass(rid)
        for bullet in ('WRAPPED merged; owed \u2192 proof by 2026-12-05', 'WRAPPED merged; owed \u2192 proof o999', 'WRAPPED; owed -> operator'):
            with self.subTest(bullet=bullet):
                r = self.check(bullet=bullet)
                self.assertEqual(r.returncode, 12)
                self.assertIn('write the owed proof as a ledger row', r.stderr)
        self.assertEqual(self.check(bullet='WRAPPED merged; owed \u2192 proof o1 (closed PASS)').returncode, 0)

    def test_benign_oid_mention_not_judged(self):
        rid = self.row()
        self.close_pass(rid)
        self.assertEqual(self.check(bullet='WRAPPED; o148 met earlier, o999 is another wrap').returncode, 0)

    def test_body_line_without_row_blocks(self):
        self.body(9001, '## Ticket coverage\n- run the live proof: owed \u2192 proof by 2026-12-05\n')
        r = self.check()
        self.assertEqual(r.returncode, 12)
        self.assertIn('owed line not in the ledger: run the live proof', r.stderr)

    def test_completing_merge_checked(self):
        self.body(9001, '## Ticket coverage\n- the code: done\n- run the live proof: owed \u2192 proof by 2026-12-05\n')
        self.assertEqual(self.check().returncode, 12)

    def test_body_line_rebuilt_then_blocks_until_run(self):
        self.body(9001, '## Ticket coverage\n- run the live proof: owed \u2192 proof by 2026-12-05\n')
        r = self.check(pull=True)
        self.assertEqual(r.returncode, 12)
        self.assertNotIn('not in the ledger', r.stderr)
        self.assertIn('BLOCKING o1 ACME-9101', r.stderr)
        self.close_pass('o1')
        self.assertEqual(self.check(pull=True).returncode, 0)

    def test_body_unreadable_13(self):
        (self.t / 'fail-9001').write_text('')
        self.assertEqual(self.check().returncode, 13)

    def test_body_read_hangs_13(self):
        (self.t / 'hang-9001').write_text('')
        self.assertEqual(self.check().returncode, 13)

    def test_remedy_prints_since_ts(self):
        self.row()
        r = self.check()
        self.assertEqual(r.returncode, 12)
        self.assertIn('run it: owe.sh close', r.stderr)
        line = next(l for l in r.stderr.splitlines() if l.strip().startswith('or name what it waits on: '))
        self.assertIn('--since-sha ' + SHA + ' --since-ts ' + TS, line)
        cmd = line.split('or name what it waits on: ', 1)[1].replace('owe.sh', str(HERE / 'owe.sh'), 1)
        done = subprocess.run(['bash', '-c', cmd], text=True, capture_output=True, env=self.env)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.check().returncode, 0)

    def test_two_prs_one_run(self):
        woken = self.row(pr=9001)
        self.row(pr=9002, text='second merge proof')
        self.rewake(woken, 'date:2026-12-05')
        r = self.check(prs=(9001, 9002))
        self.assertEqual(r.returncode, 12)
        self.assertIn('BLOCKING o2', r.stderr)
        self.assertNotIn('BLOCKING o3', r.stderr)

    def test_worker_identity_resume_and_leg(self):
        self.row()
        for name in ('ACME-9101-N19101-fixture-2026-12-01-RESUME.md', 'ACME-9101-leg7-2026-12-01.md'):
            with self.subTest(name=name):
                doc = self.bucket / name
                doc.write_text('## Results\n')
                self.assertEqual(self.check(doc=doc).returncode, 12)

    def test_chief_doc_not_worker(self):
        self.row()
        doc = self.bucket / 'HIMMEL-nextleg-2026-12-01HC-chief.md'
        doc.write_text('## Results\n')
        self.assertEqual(self.check(doc=doc).returncode, 0)

    def test_no_merge_sha_passes(self):
        self.row()
        self.assertEqual(self.check(nopr=True).returncode, 0)

    def test_unreadable_13(self):
        (self.bucket / 'owed.jsonl').write_text('not json\n')
        self.assertEqual(self.check().returncode, 13)
        self.assertEqual(self.wake('check', '--bucket', str(self.bucket), '--doc', str(self.doc)).returncode, 2, 'a missing --spool is a usage error')

    def test_check_no_pull_writes_nothing(self):
        self.spool_put('ACME-9101', 9001, [OWED])
        r = self.check()
        self.assertEqual(r.returncode, 12)
        self.assertIn('BLOCKING spool:', r.stderr)
        self.assertFalse((self.bucket / 'owed.jsonl').exists())
        spool_before = self.spool.read_bytes()
        self.check()
        self.assertEqual(self.spool.read_bytes(), spool_before)
        pulled = self.check(pull=True)
        self.assertEqual(pulled.returncode, 12)
        self.assertIn('BLOCKING o1 ACME-9101', pulled.stderr)


class OneRule(unittest.TestCase):
    def test_one_rule_grep(self):
        kit, handover = HERE, HERE.parent
        forbidden = {
            handover / 'wrap-subtree-check.sh': ['def dated:', 'has("actor") | not'],
            kit / 'owed-events.py': ["'actor' not in row", "row.get('actor') == 'proof'"],
            kit / 'owe.sh': ['pkind', '"$pkind" = proof'],
            kit / 'proof-validate.py': ["old.get('actor') == 'proof'", "r.get('actor') == 'proof'"],
        }
        for path, patterns in forbidden.items():
            text = path.read_text()
            for pattern in patterns:
                self.assertNotIn(pattern, text, '%s carries its own proof-row predicate: %s' % (path.name, pattern))
        for path in (kit / 'owed-events.py', kit / 'proof-validate.py'):
            self.assertIn('is_proof_row', path.read_text(), path.name)
        self.assertIn('proof_wake.py" is-proof-row', (kit / 'owe.sh').read_text())
        self.assertIn('proof_wake.py" check', (handover / 'wrap-subtree-check.sh').read_text())
        self.assertIn('proof_wake.py" check', (kit / 'append-results.sh').read_text())


if __name__ == '__main__':
    unittest.main()
