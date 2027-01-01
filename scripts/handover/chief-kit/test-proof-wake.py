#!/usr/bin/env python3
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
MOVED_STAGING = REPO / 'scripts/handover/proof_staging.py'
OLD_STAGING = HERE / 'proof_staging.py'
sys.path.insert(0, str(HERE))


def load(name, filename):
    path = Path(filename) if Path(filename).is_absolute() else HERE / filename
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class NeedsForRow(unittest.TestCase):
    def test_needs_for_row_negatives(self):
        staging = load('proof_staging', MOVED_STAGING)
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
        staging = load('proof_staging', MOVED_STAGING)
        self.assertEqual([n for n, _, _ in staging.needs_for_row('run it on the station', 'gh-token, vm')], ['gh-token', 'vm'])
        self.assertEqual([n for n, _, _ in staging.needs_for_row('run it on the station', 'none')], [])
        self.assertEqual([n for n, _, _ in staging.needs_for_row('use a GO file', 'sudoedit the config')], ['operator-step', 'go-file'])

    def test_moved_proof_staging_paths_resolve_and_run_at_new_depth(self):
        staging = load('proof_staging_depth', MOVED_STAGING)
        self.assertTrue(Path(staging.DEFAULT_CLI).is_file(), staging.DEFAULT_CLI)
        self.assertTrue(Path(staging.READER).is_file(), staging.READER)
        mirror = '## Description\n\n### DoD\n- run on the station\n\n### Proof\n- run it on a fresh test VM\n'
        got = staging.needs(mirror)
        self.assertEqual([(n, w) for n, w, _ in got], [('vm', 'vm')])

    def test_old_proof_staging_path_forwards_import_spec_cli_and_refuses_escape(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        t = Path(tmp.name)
        handover = t / 'scripts' / 'handover'
        kit = handover / 'chief-kit'
        kit.mkdir(parents=True)
        moved = handover / 'proof_staging.py'
        old = kit / 'proof_staging.py'
        old.write_bytes(OLD_STAGING.read_bytes())
        moved.write_text(
            'import json, sys\n'
            'MARKER = "from-moved-staging"\n'
            'def leaf(): return "base"\n'
            'def needs_for_row(text, line=""):\n'
            '    return [(leaf(), "operator", text)]\n'
            'if __name__ == "__main__":\n'
            '    print(json.dumps(sys.argv[1:]))\n'
            '    sys.exit(37)\n',
            encoding='utf-8',
        )
        r_imp = subprocess.run(
            ['python3', '-c', 'import proof_staging; print(proof_staging.MARKER)'],
            capture_output=True, text=True, timeout=15,
            env={**os.environ, 'PYTHONPATH': str(kit)},
        )
        self.assertEqual(r_imp.returncode, 0, r_imp.stderr)
        self.assertEqual(r_imp.stdout.strip(), 'from-moved-staging')
        mod = load('proof_staging_fwd', old)
        self.assertEqual(mod.MARKER, 'from-moved-staging')
        self.assertEqual(os.path.realpath(mod.__file__), os.path.realpath(moved))
        mod.leaf = lambda: 'patched'
        self.assertEqual(mod.needs_for_row('x'), [('patched', 'operator', 'x')])
        r_cli = subprocess.run(['python3', str(old), '--probe', 'arg'], capture_output=True, text=True, timeout=15)
        self.assertEqual(r_cli.returncode, 37, r_cli.stderr)
        self.assertEqual(json.loads(r_cli.stdout), ['--probe', 'arg'])
        link_kit = t / 'link-kit'
        link_kit.symlink_to(kit)
        mod_link = load('proof_staging_link', link_kit / 'proof_staging.py')
        self.assertEqual(mod_link.MARKER, 'from-moved-staging')
        real_old = load('proof_staging_real_old', OLD_STAGING)
        self.assertEqual(os.path.realpath(real_old.__file__), os.path.realpath(MOVED_STAGING))
        self.assertEqual([n for n, _, _ in real_old.needs_for_row('run it on a fresh test VM')], ['vm'])
        moved.unlink()
        with self.assertRaises(FileNotFoundError):
            load('proof_staging_missing', old)
        r_miss = subprocess.run(['python3', str(old)], capture_output=True, text=True, timeout=15)
        self.assertNotEqual(r_miss.returncode, 0)
        self.assertIn('not a file beside chief-kit', r_miss.stderr)
        outside = t / 'escape.py'
        outside.write_text('raise AssertionError("escaped")\n', encoding='utf-8')
        moved.symlink_to(outside)
        with self.assertRaises(FileNotFoundError):
            load('proof_staging_escape', old)
        r_esc = subprocess.run(['python3', str(old)], capture_output=True, text=True, timeout=15)
        self.assertNotEqual(r_esc.returncode, 0)
        self.assertIn('not a file beside chief-kit', r_esc.stderr)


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
        n = sum(1 for l in path.read_text().splitlines() if l.strip() and json.loads(l).get('op') == 'add') if path.exists() else 0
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

    def test_merges_woken_passes(self):
        wake = {'kind': 'merges', 'arg': '20', 'reason': 'r', 'attempt': 1, 'origin_ts': TS, 'expires': '2026-12-14', 'since': {'sha': SHA, 'ts': TS}}
        self.raw(proof_wake=wake)
        self.assertEqual(self.check().returncode, 0)
        self.assertEqual(sorted(load('proof_wake', 'proof_wake.py').WAKE_KINDS), ['date', 'load', 'merged', 'merges', 'run'])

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

    def notice(self, event, source, text):
        meta = {'actor': 'chief', 'action': 'notify', 'event': event, 'source_id': source,
                'capability': 'notification delivery', 'wake': 'acknowledge delivery with owe close'}
        return self.owe('add', '--chief', 'chief', '--kind', 'ruling', '--text', text, '--identity', hashlib.sha256(('notice-%s-%s' % (event, source)).encode()).hexdigest(),
                        '--metadata-stdin', stdin=json.dumps(meta))

    def test_backstop_exhausted_with_notice_passes(self):
        woken = self.rewake(self.row(text='expired window'), 'date:2026-12-05')
        late = {'PROOF_WAKE_NOW': str(self.NOW + 30 * 86400)}
        r = self.check(backstop=True, env=late)
        self.assertEqual((r.returncode, 'BLOCKING %s' % woken in r.stderr), (12, True), 'no notice yet: the backstop still blocks')
        self.notice('proof-wake-expired', woken, 'ACME-9101: the date wake ran out')
        self.assertEqual(self.check(backstop=True, env=late).returncode, 0, 'an expired wake with its notice passes')
        self.assertEqual(self.check(env=late).returncode, 12, 'only --backstop passes a noticed row')
        spent = {'kind': 'now', 'reason': 'run it', 'attempt': 3, 'origin_ts': TS}
        a, b = self.raw(proof_wake=spent, text='spent one'), self.raw(proof_wake=spent, text='spent two')
        r = self.check(backstop=True, env=late)
        self.assertEqual((r.returncode, 'BLOCKING %s' % a in r.stderr, 'BLOCKING %s' % b in r.stderr), (12, True, True))
        self.notice('proof-launch-failed', a, 'ACME-9101: the proof launch for %s %s failed 3 times (last: boom); no further attempt' % (a, b))
        self.assertEqual(self.check(backstop=True, env=late).returncode, 0, 'a launch that failed 3 times passes through its one notice')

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


class Readers(Fixture):
    """fired / expired / staged and the tick counts, over a real fixture repo and the real owe.sh ledger."""

    def setUp(self):
        super().setUp()
        self.repo = self.t / 'repo'
        self.repo.mkdir()
        self.env['PROOF_WAKE_NOW'] = str(self.NOW)
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'user.email', 't@example.com')
        self.git('config', 'user.name', 't')
        self.since = self.commit('feat: the merge the wake waits after (#9001)')

    def git(self, *args):
        # git-env-ok: the fixture repository's git calls run with every GIT_* name dropped
        r = subprocess.run(['git', '-C', str(self.repo), *args], text=True, capture_output=True,
                           env={k: v for k, v in os.environ.items() if not k.startswith('GIT_')})
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def commit(self, subject):
        self.git('commit', '-q', '--allow-empty', '-m', subject)
        sha = self.git('rev-parse', 'HEAD')
        self.git('update-ref', 'refs/remotes/origin/main', sha)
        return sha

    def row(self, text='run the live proof', extra=None, due='2026-12-30'):
        meta = {'actor': 'proof', 'due': due, 'action': 'next-step', 'source_pr': 9001, **(extra or {})}
        return self.owe('add', '--chief', 'c', '--kind', 'step', '--key', 'ACME-9150', '--text', text, '--metadata', json.dumps(meta))

    def rewake(self, rid, wake, reason='waits for the event'):
        r = subprocess.run(['bash', str(HERE / 'owe.sh'), 'rewake', '--id', rid, '--wake', wake, '--reason', reason,
                            '--since-sha', self.since, '--since-ts', '2026-12-01T10:00:00Z', '--bucket', str(self.bucket)],
                           text=True, capture_output=True, env=self.env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def wake_row(self, wake, **kw):
        return self.rewake(self.row(**kw), wake)

    def fired(self, env=None, now=None):
        args = ['fired', '--bucket', str(self.bucket), '--repo', str(self.repo)] + (['--now', str(now)] if now else [])
        r = self.wake(*args, env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout), r.stderr

    def ids(self, groups):
        return [row['id'] for g in groups for row in g['rows']]

    def test_fire_now(self):
        rid = self.wake_row('now')
        groups, _ = self.fired()
        self.assertEqual(self.ids(groups), [rid])
        self.assertEqual((groups[0]['key'], groups[0]['kind'], groups[0]['rows'][0]['staged']), ('ACME-9150', 'now', False))

    def test_fire_date_fake_clock(self):
        rid = self.wake_row('date:2026-12-05')
        day = 1796428800
        self.assertEqual(self.ids(self.fired(now=self.NOW)[0]), [])
        self.assertEqual(self.ids(self.fired(now=day - 1)[0]), [])
        self.assertEqual(self.ids(self.fired(now=day)[0]), [rid])
        self.assertEqual(self.ids(self.fired(env={'PROOF_WAKE_NOW': str(day)})[0]), [rid])

    def test_fire_merged_after_since_only(self):
        self.git('reset', '-q', '--hard', 'HEAD')
        before = self.commit('fix: [ACME-9150] a merge before the wake was written')
        self.since = before
        rid = self.wake_row('merged:ACME-9150')
        self.assertEqual(self.ids(self.fired()[0]), [], 'a commit at or before since.sha does not fire it')
        self.commit('chore: [ACME-9151] another ticket')
        self.assertEqual(self.ids(self.fired()[0]), [])
        self.commit('fix: [ACME-9150] the named ticket merges (#9100)')
        self.assertEqual(self.ids(self.fired()[0]), [rid])

    def test_fire_merges_counts_pr_subjects(self):
        rid = self.wake_row('merges:3')
        self.commit('feat: one (#9101)')
        self.commit('chore: no pr number here')
        self.commit('feat: two (#9102)')
        self.assertEqual(self.ids(self.fired()[0]), [], 'two PR subjects of three')
        self.commit('feat: three (#9103)')
        self.assertEqual(self.ids(self.fired()[0]), [rid])

    def test_fire_run_descendant_only(self):
        rid = self.wake_row('run:nightly.yml')
        self.git('checkout', '-q', '--orphan', 'unrelated')
        unrelated = self.commit('chore: a history that does not descend from the since sha')
        self.git('checkout', '-q', 'main')
        after = self.commit('feat: later (#9104)')
        gh = self.t / 'gh-run'
        gh.write_text('#!/bin/sh\necho "gh $*" >> "$STUB_DIR/gh-run.log"\ncat "$STUB_DIR/runs.json"\n')
        gh.chmod(0o755)
        env = {'PROOF_WAKE_GH': str(gh)}
        runs = lambda head: (self.t / 'runs.json').write_text(json.dumps([{'createdAt': '2026-12-02T01:00:00Z', 'headSha': head, 'conclusion': 'success'}]))
        runs('a' * 40)
        self.assertEqual(self.ids(self.fired(env=env)[0]), [], 'a run of an unknown sha is no descendant of since.sha')
        runs(unrelated)
        self.assertEqual(self.ids(self.fired(env=env)[0]), [], 'nor is a run of an unrelated history')
        runs(after)
        self.assertEqual(self.ids(self.fired(env=env)[0]), [rid])
        self.assertIn('run list --workflow nightly.yml --branch main --status completed --created >=2026-12-01T10:00:00Z',
                      (self.t / 'gh-run.log').read_text())

    def test_fire_run_read_failure_not_fired(self):
        rid = self.wake_row('run:nightly.yml')
        self.commit('feat: later (#9104)')
        gh = self.t / 'gh-run-fail'
        gh.write_text('#!/bin/sh\nexit 1\n')
        gh.chmod(0o755)
        groups, err = self.fired(env={'PROOF_WAKE_GH': str(gh)})
        self.assertEqual(self.ids(groups), [])
        self.assertIn('read-failed %s' % rid, err)

    def test_fire_run_ancestry_failure_isolated(self):
        rid = self.wake_row('run:nightly.yml')
        other = self.wake_row('now')
        after = self.commit('feat: later (#9104)')
        gh = self.t / 'gh-run-ok'
        gh.write_text('#!/bin/sh\necho \'[{"createdAt": "2026-12-02T01:00:00Z", "headSha": "%s", "conclusion": "success"}]\'\n' % after)
        gh.chmod(0o755)
        groups, err = self.fired(env={'PROOF_WAKE_GH': str(gh), 'PROOF_WAKE_GIT': str(self.t / 'no-such-git')})
        self.assertEqual(self.ids(groups), [other], 'an unreadable ancestry check leaves the other rows alone')
        self.assertIn('read-failed %s' % rid, err)

    def test_invalid_calendar_due_isolated(self):
        bad = self.row(text='a due that is no calendar day')
        ledger = self.bucket / 'owed.jsonl'
        row = json.loads(ledger.read_text())
        row['due'] = '2026-02-30'
        ledger.write_text(json.dumps(row) + '\n')
        good = self.wake_row('now')
        groups, err = self.fired()
        self.assertEqual(self.ids(groups), [bad, good])
        self.assertNotIn('read-failed', err)

    def test_read_budget_bounds_a_pass(self):
        rids = [self.wake_row('run:nightly.yml') for _ in range(3)]
        self.commit('feat: later (#9104)')
        gh = self.t / 'gh-slow'
        gh.write_text('#!/bin/sh\nsleep 5\n')
        gh.chmod(0o755)
        began = time.monotonic()
        groups, err = self.fired(env={'PROOF_WAKE_GH': str(gh), 'PROOF_WAKE_BUDGET': '1'})
        self.assertLess(time.monotonic() - began, 4, 'three stalled reads share one second of budget')
        self.assertEqual(self.ids(groups), [])
        for rid in rids:
            self.assertIn('read-failed %s' % rid, err)
        self.assertIn('budget', err)

    def test_fire_load_stub(self):
        rid = self.wake_row('load:17')
        self.assertEqual(self.ids(self.fired(env={'PROOF_WAKE_LOADAVG': '3.5'})[0]), [])
        self.assertEqual(self.ids(self.fired(env={'PROOF_WAKE_LOADAVG': '17.2'})[0]), [rid])

    def test_legacy_due_notifies_only(self):
        self.owe('add', '--chief', 'c', '--kind', 'step', '--key', 'ACME-9150', '--text', 'a legacy row',
                 '--metadata', json.dumps({'actor': 'proof', 'due': '2026-11-20', 'action': 'next-step'}))
        ledger = self.bucket / 'owed.jsonl'
        row = json.loads(ledger.read_text())
        row.pop('proof_wake')
        row['due'] = '2099-12-31'
        ledger.write_text(json.dumps(row) + '\n')
        self.assertEqual(self.ids(self.fired()[0]), [])

    def test_keep_next_step_fires_in_queue_order(self):
        past = self.row(text='a KEEP step', due='2026-12-01')
        future = self.row(text='a later KEEP step', due='2026-12-20')
        self.assertEqual(self.ids(self.fired()[0]), [past, future])

    def test_a_staged_row_is_flagged_and_listed(self):
        rid = self.wake_row('now', text='run it on a fresh test VM')
        groups, _ = self.fired()
        self.assertEqual([(r['id'], r['staged']) for g in groups for r in g['rows']], [(rid, True)])
        pw = load('proof_wake', 'proof_wake.py')
        rows = json.loads(self.owe('list', '--all', '--json'))
        self.assertEqual([(r['id'], need, who) for r, need, who in pw.staged(rows)], [(rid, 'vm', 'vm')])

    def test_expiry_notice_once_a_late_event_still_fires(self):
        pw = load('proof_wake', 'proof_wake.py')
        rid = self.wake_row('merged:ACME-9150')
        rows = json.loads(self.owe('list', '--all', '--json'))
        self.assertEqual([r['id'] for r in pw.expired(rows, self.NOW)], [])
        late = self.NOW + 20 * 86400
        self.assertEqual([r['id'] for r in pw.expired(rows, late)], [rid])
        self.commit('fix: [ACME-9150] it merged late (#9110)')
        groups, _ = self.fired(now=late)
        self.assertEqual(self.ids(groups), [rid], 'a late event still fires')
        self.assertEqual([r['id'] for r in pw.expired(rows, late, fired_ids={rid})], [], 'once fired it is not an expiry')

    def test_expiry_utc_boundary(self):
        pw = load('proof_wake', 'proof_wake.py')
        self.wake_row('merged:ACME-9150')
        rows = json.loads(self.owe('list', '--all', '--json'))
        self.assertEqual(rows[-1]['proof_wake']['expires'], '2026-12-15')
        end = 1797292800
        self.assertEqual([r['id'] for r in pw.expired(rows, end - 1)], [])
        self.assertEqual([r['id'] for r in pw.expired(rows, end + 86399)], [])
        self.assertEqual(len(pw.expired(rows, end + 86400)), 1)

    def test_kinds_all_in_s3(self):
        pw = load('proof_wake', 'proof_wake.py')
        self.assertEqual(sorted(pw.WAKE_KINDS), ['date', 'load', 'merged', 'merges', 'run'])

    def count(self, verb, now=None):
        r = self.wake(verb, '--bucket', str(self.bucket), *(['--now', str(now)] if now else []))
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def test_unwoken_counts_only_source_pr(self):
        self.owe('add', '--chief', 'c', '--kind', 'step', '--key', 'ACME-9150', '--text', 'a legacy row with a due',
                 '--metadata', json.dumps({'actor': 'proof', 'due': '2026-12-30', 'action': 'next-step'}))
        self.row(text='a made-by-this-build row')
        self.row(text='run it on a fresh test VM')
        self.wake_row('date:2026-12-10', text='already woken')
        self.assertEqual(self.count('unwoken', now=self.NOW), '0', 'nothing is older than 24 h yet')
        self.assertEqual(self.count('unwoken', now=self.NOW + 25 * 3600), '1', 'the legacy, staged and woken rows do not count')

    def test_escaped_counts_24h(self):
        self.rewake(self.row(text='one'), 'now', 'escaped the wrap gate (N1)')
        self.rewake(self.row(text='two'), 'now', 'run it now')
        self.assertEqual(self.count('escaped', now=self.NOW), '1')
        self.assertEqual(self.count('escaped', now=self.NOW + 25 * 3600), '0')

    def test_dated_ratio(self):
        a, b, c = self.row(text='one'), self.row(text='two'), self.row(text='three')
        self.rewake(a, 'date:2026-12-05')
        self.rewake(b, 'now')
        self.owe('close', '--id', c, '--key', 'ACME-9150', '--proof-result', 'PASS', '--proof-artifact', 'doc:1')
        self.assertEqual(self.count('dated', now=self.NOW), '1/3')
        self.assertEqual(self.count('dated', now=self.NOW + 25 * 3600), '0/0')


class Sweep(Fixture):
    COLS = ('id', 'key', 'disposition', 'arg', 'reason', 'text-sha')

    def setUp(self):
        super().setUp()
        self.env['PROOF_WAKE_NOW'] = str(self.NOW)
        self.repo = self.t / 'repo'
        git = lambda *a: subprocess.run(['git', '-C', str(self.repo), *a], check=True, capture_output=True, text=True,
                                        env={k: v for k, v in self.env.items() if not k.startswith('GIT_')}).stdout.strip()
        self.repo.mkdir()
        git('init', '-q')
        git('-c', 'user.name=t', '-c', 'user.email=t@example.test', 'commit', '-q', '--allow-empty', '-m', 'one')
        self.head = git('rev-parse', 'HEAD')
        git('update-ref', 'refs/remotes/origin/main', self.head)

    def add(self, text, key='ACME-9101', **extra):
        path = self.bucket / 'owed.jsonl'
        n = sum(1 for l in path.read_text().splitlines() if l.strip() and json.loads(l).get('op') == 'add') if path.exists() else 0
        row = {'op': 'add', 'id': 'o%d' % (n + 1), 'ts': '2026-11-20T12:00:00Z', 'epoch': self.NOW - 86400 * 10, 'chief': 'c',
               'kind': 'proof', 'text': text, **extra}
        if key:
            row['key'] = key
        with open(path, 'a') as f:
            f.write(json.dumps(row) + '\n')
        return row['id']

    def eight(self):
        return [self.add('the live proof: himmel-update installs the pin', due='2026-12-05'),
                self.add('the next 20 merges show no MERGE-BLOCKED'),
                self.add('one-week measurement of tick leaks, by 2026-12-08', kind='step', actor='proof', due='2026-12-08'),
                self.add('the nightly run stays green, three consecutive runs by 2026-12-10'),
                self.add('run it on a fresh test VM'),
                self.add('needs a gh-token from the operator'),
                self.add('the live proof with no ticket', key=''),
                self.add('the nightly run shows the fix')]

    def sweep(self, *args, repo=None):
        return self.wake('sweep', '--bucket', str(self.bucket), '--repo', str(repo or self.repo), *args)

    def rows(self):
        r = self.sweep('--dry-run')
        self.assertEqual(r.returncode, 0, r.stderr)
        return [dict(zip(self.COLS, l.split('\t'))) for l in r.stdout.split('\n') if l]

    def tsv(self, rows, name='sweep.tsv'):
        path = self.t / name
        path.write_text(''.join('\t'.join(r[c] for c in self.COLS if c in r) + '\n' for r in rows))
        return str(path)

    def raw_ledger(self):
        return (self.bucket / 'owed.jsonl').read_bytes()

    def test_sweep_dispositions(self):
        ids = self.eight()
        self.add('a settled proof')
        self.add('the validation', action='validate-proof')
        self.add('a ruling', kind='ruling')
        self.owe('close', '--id', 'o9', '--key', 'ACME-9101', '--proof-result', 'PASS', '--proof-artifact', 'doc:1')
        before = self.raw_ledger()
        rows = self.rows()
        self.assertEqual(self.raw_ledger(), before, 'a dry run writes nothing')
        text = {r['id']: r['text'] for r in self.ledger()}
        sha = lambda i: hashlib.sha256(text[i].encode()).hexdigest()
        self.assertEqual([(r['id'], r['key'], r['disposition'], r['arg'], r['text-sha']) for r in rows],
                         [('o1', 'ACME-9101', 'now', '', sha('o1')), ('o2', 'ACME-9101', 'now', '', sha('o2')),
                          ('o3', 'ACME-9101', 'wake', 'date:2026-12-08', sha('o3')), ('o4', 'ACME-9101', 'wake', 'date:2026-12-10', sha('o4')),
                          ('o5', 'ACME-9101', 'staged', 'vm', sha('o5')), ('o6', 'ACME-9101', 'staged', 'gh-token', sha('o6')),
                          ('o7', '', 'unparsed', '', sha('o7')), ('o8', 'ACME-9101', 'unparsed', '', sha('o8'))])
        self.assertTrue(all(r['reason'].strip() and '\t' not in r['reason'] for r in rows))
        self.assertFalse([r for r in rows if r['arg'].split(':')[0] in ('merged', 'merges', 'run', 'load')], 'a legacy row never gets an event wake')
        listed = subprocess.run(['python3', str(HERE / 'proof_wake.py'), 'proof-row-ids'], input=self.owe('list', '--json'), text=True,
                                capture_output=True).stdout.split()
        self.assertEqual([r['id'] for r in rows], listed, 'one TSV row per open proof row')
        self.assertEqual(ids, listed)

    def test_sweep_window_rules(self):
        self.add('the nightly run stays green by 2026-12-01', due='2026-12-01')
        self.add('the nightly run stays green by 2026-12-30', due='2026-12-30')
        self.add('the nightly run stays green by 2026-12-15', due='2026-12-15')
        self.add('proof dated far out but runnable now', due='2026-12-30')
        self.add('after the next merge of ACME-9150 the chief sees it')
        self.add('verify the pin after 2026-12-10')
        self.add('verify the pin after 2026-11-30')
        self.add('The nightly run stays green By 2026-12-12')
        self.add('Not before 2026-12-10, verify the next nightly run by 2026-12-12')
        self.add('verify the pin after  2026-12-11')
        got = [(r['disposition'], r['arg']) for r in self.rows()]
        self.assertEqual(got, [('now', ''), ('unparsed', ''), ('wake', 'date:2026-12-15'), ('now', ''), ('now', ''),
                               ('wake', 'date:2026-12-10'), ('now', ''), ('wake', 'date:2026-12-12'),
                               ('unparsed', ''), ('wake', 'date:2026-12-11')])

    def test_sweep_apply_skips_changed_row(self):
        self.eight()
        rows = self.rows()
        lines = (self.bucket / 'owed.jsonl').read_text().splitlines()
        edited = json.loads(lines[0])
        edited['text'] += ' (edited after the tsv)'
        lines[0] = json.dumps(edited)
        (self.bucket / 'owed.jsonl').write_text('\n'.join(lines) + '\n')
        self.owe('close', '--id', 'o4', '--key', 'ACME-9101', '--proof-result', 'FAIL', '--proof-artifact', 'doc:1')
        r = self.sweep('--apply', self.tsv(rows))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('skipped o1', r.stdout)
        self.assertIn('skipped o4', r.stdout)
        ledger = self.ledger()
        succ = {x['rewake_of']: x for x in ledger if x.get('rewake_of')}
        self.assertEqual(sorted(succ), ['o2', 'o3'], 'only the unchanged now and wake rows are rewoken')
        self.assertEqual(succ['o2']['proof_wake']['kind'], 'now')
        self.assertNotIn('since', succ['o2']['proof_wake'])
        self.assertEqual((succ['o3']['proof_wake']['kind'], succ['o3']['proof_wake']['arg']), ('date', '2026-12-08'))
        self.assertEqual(succ['o3']['proof_wake']['since'], {'sha': self.head, 'ts': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(self.NOW))})
        for untouched in ('o1', 'o5', 'o6', 'o7', 'o8'):
            self.assertFalse(next(x for x in ledger if x['id'] == untouched).get('closed'), untouched)
            self.assertNotIn(untouched, succ)
        before = self.raw_ledger()
        again = self.sweep('--apply', self.tsv(rows))
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertEqual(self.raw_ledger(), before, 'a second apply of the same tsv rewakes nothing')

    def test_sweep_apply_survives_a_refused_row(self):
        self.eight()
        rows = self.rows()
        rows[2]['arg'] = 'date:2026-12-01'
        r = self.sweep('--apply', self.tsv(rows))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('skipped o3', r.stdout)
        self.assertEqual(sorted(x['rewake_of'] for x in self.ledger() if x.get('rewake_of')), ['o1', 'o2', 'o4'])

    def test_sweep_apply_malformed_tsv_changes_nothing(self):
        self.eight()
        rows = self.rows()
        before = self.raw_ledger()
        for name, mutate in (('short', lambda r: r.pop('reason')), ('verb', lambda r: r.update(disposition='launch')),
                             ('wakearg', lambda r: r.update(arg='merged:ACME-1')), ('sha', lambda r: r.update({'text-sha': 'abc'})),
                             ('nowarg', lambda r: r.update(disposition='now', arg='date:2026-12-08'))):
            bad = [dict(r) for r in rows]
            mutate(bad[2])
            r = self.sweep('--apply', self.tsv(bad, name + '.tsv'))
            self.assertEqual(r.returncode, 2, (name, r.stderr))
            self.assertEqual(self.raw_ledger(), before, name)
        r = self.sweep('--apply', str(self.t / 'missing.tsv'))
        self.assertEqual(r.returncode, 13, r.stderr)

    def test_sweep_empty_bucket(self):
        r = self.sweep('--dry-run')
        self.assertEqual((r.returncode, r.stdout), (0, ''), r.stderr)
        (self.bucket / 'owed.jsonl').write_text('')
        r = self.sweep('--dry-run')
        self.assertEqual((r.returncode, r.stdout), (0, ''), r.stderr)
        self.assertEqual(self.sweep('--apply', self.tsv([])).returncode, 0)

    def test_sweep_unreadable_origin_main_applies_nothing(self):
        self.eight()
        tsv = self.tsv(self.rows())
        before = self.raw_ledger()
        for repo in (self.t / 'nowhere', self.t / 'gh'):
            r = self.sweep('--apply', tsv, repo=repo)
            self.assertEqual(r.returncode, 13, r.stderr)
            self.assertEqual(self.raw_ledger(), before)

    def test_sweep_several_dates_without_due_are_unparsed(self):
        self.add('the next nightly run after 2026-12-10 or 2026-12-12')
        self.add('verify the next nightly run between 2026-12-08 and 2026-12-10')
        self.add('verify the next nightly run between 2026-12-08 and 2026-12-10', due='2026-12-09')
        got = [(r['disposition'], r['arg']) for r in self.rows()]
        self.assertEqual(got, [('unparsed', ''), ('unparsed', ''), ('unparsed', '')])

    def test_sweep_row_holding_a_wake_is_unparsed(self):
        self.add('the live proof')
        self.owe('rewake', '--id', 'o1', '--wake', 'now', '--reason', 'swept earlier')
        rows = self.rows()
        self.assertEqual([(r['id'], r['disposition']) for r in rows], [('o2', 'unparsed')])
        self.assertIn('already holds a wake', rows[0]['reason'])

    def test_sweep_apply_rejects_an_impossible_calendar_date(self):
        self.eight()
        rows = self.rows()
        before = self.raw_ledger()
        rows[2]['arg'] = 'date:2026-02-30'
        r = self.sweep('--apply', self.tsv(rows))
        self.assertEqual(r.returncode, 2, r.stderr)
        self.assertIn('calendar day', r.stderr)
        self.assertEqual(self.raw_ledger(), before)
        rows[2]['arg'] = 'date:2026-11-30'
        r = self.sweep('--apply', self.tsv(rows))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('skipped o3', r.stdout)

    def test_sweep_apply_exits_13_when_a_rewake_fails(self):
        self.eight()
        tsv = self.tsv(self.rows())
        with open(self.bucket / 'owed.jsonl', 'a') as f:
            f.write('{not json\n')
        r = self.sweep('--apply', tsv)
        self.assertEqual(r.returncode, 13, r.stderr)
        self.assertIn('failed o1 rc=4', r.stdout)
        self.assertIn('failed=4', r.stdout)

    def test_sweep_needs_exactly_one_mode(self):
        self.assertEqual(self.sweep().returncode, 2)
        self.assertEqual(self.sweep('--dry-run', '--apply', str(self.t / 'x.tsv')).returncode, 2)

    def test_sweep_unreadable_ledger_13(self):
        (self.bucket / 'owed.jsonl').write_text('{not json\n')
        self.assertEqual(self.sweep('--dry-run').returncode, 13)


class OneRule(unittest.TestCase):
    def test_one_rule_grep(self):
        kit, handover = HERE, HERE.parent
        forbidden = {
            handover / 'wrap-subtree-check.sh': ['def dated:', 'has("actor") | not'],
            kit / 'owed-events.py': ["'actor' not in row", "row.get('actor') == 'proof'"],
            kit / 'owe.sh': ['pkind', '"$pkind" = proof'],
            handover / 'proof-validate.py': ["old.get('actor') == 'proof'", "r.get('actor') == 'proof'"],
        }
        for path, patterns in forbidden.items():
            text = path.read_text()
            for pattern in patterns:
                self.assertNotIn(pattern, text, '%s carries its own proof-row predicate: %s' % (path.name, pattern))
        for path in (kit / 'owed-events.py', handover / 'proof-validate.py'):
            self.assertIn('is_proof_row', path.read_text(), path.name)
        self.assertIn('proof_wake.py" is-proof-row', (kit / 'owe.sh').read_text())
        self.assertIn('proof_wake.py" check', (handover / 'wrap-subtree-check.sh').read_text())
        self.assertIn('proof_wake.py" check', (kit / 'append-results.sh').read_text())


if __name__ == '__main__':
    unittest.main()
