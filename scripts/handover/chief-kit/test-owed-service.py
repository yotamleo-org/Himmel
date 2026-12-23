"""Promise: open proof debt wakes the stream in ledger order without becoming delivery receipts."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent


class ProofService(unittest.TestCase):
    def test_workflow_wake_sets_per_read_timeout_default(self):
        with tempfile.TemporaryDirectory() as tmp:
            bucket = Path(tmp)
            doc = bucket / 'chief.md'
            doc.touch()
            gh = bucket / 'gh'
            gh.write_text('#!/bin/sh\ntest "$PROOF_WAKE_GH_TIMEOUT" = 2 || exit 1\n'
                          'test -z "$PROOF_WAKE_BUDGET" || exit 1\n'
                          'echo \'[{"headSha":"' + 'b' * 40 + '"}]\'\n')
            gh.chmod(0o700)
            ts = '2000-01-01T00:00:00Z'
            wake = dict(kind='run', arg='checks.yml', reason='retry', attempt=1, origin_ts=ts,
                        since=dict(sha='a' * 40, ts=ts), expires='2000-01-15')
            row = dict(op='add', id='o1', kind='proof', key='ACME-1', text='workflow', proof_wake=wake)
            (bucket / 'owed.jsonl').write_text(json.dumps(row) + '\n')
            env = dict(os.environ, PROOF_WAKE_NOW='946944000', PROOF_WAKE_GH=str(gh), PROOF_WAKE_GIT='true')
            env.pop('PROOF_WAKE_GH_TIMEOUT', None)
            env.pop('PROOF_WAKE_BUDGET', None)
            out = subprocess.check_output(['python3', '-I', str(HERE / 'owed-service.py'), '--doc', str(doc),
                                           '--inbox', str(bucket / 'inbox'), '--chief', 'c'], text=True, env=env)
            self.assertEqual(out.splitlines()[2:], ['o1 proof-pending workflow'])

    def test_open_proofs_ignore_legacy_dates_and_remain_open(self):
        with tempfile.TemporaryDirectory() as tmp:
            bucket = Path(tmp)
            doc = bucket / 'chief.md'
            doc.touch()
            ledger = bucket / 'owed.jsonl'
            rows = [dict(op='add', id='o1', kind='proof', key='ACME-1', text='future', due='2099-12-31'),
                    dict(op='add', id='o2', kind='step', actor='proof', key='ACME-2', text='undated'),
                    dict(op='add', id='o3', kind='proof', key='ACME-3', text='closed', due='2000-01-01'),
                    dict(op='close', ref='o3', key='validated:o4')]
            ts = '2000-01-01T00:00:00Z'
            for i, day in enumerate(('2000-01-02', '2000-01-07', '2000-01-03'), 4):
                wake = dict(kind='date', arg=day, reason='retry', attempt=1, origin_ts=ts,
                            since=dict(sha='a' * 40, ts=ts), expires='2000-01-15')
                rows.append(dict(op='add', id=f'o{i}', kind='proof', key=f'ACME-{i}', text=day, proof_wake=wake))
            rows.append(dict(op='add', id='o7', kind='step', action='validate-proof', validation='pending',
                             owed_refs=['o6'], text='check'))
            original = ''.join(json.dumps(row) + '\n' for row in rows)
            ledger.write_text(original)
            cmd = ['python3', '-I', str(HERE / 'owed-service.py'), '--doc', str(doc),
                   '--inbox', str(bucket / 'inbox'), '--chief', 'c']
            env = dict(os.environ, PROOF_WAKE_NOW='946944000')
            wake = subprocess.check_output(cmd, text=True, env=env)
            self.assertIn('chief-notify=none', wake)
            self.assertEqual(wake.splitlines()[2:], ['o1 proof-pending future', 'o2 proof-pending undated',
                                                   'o4 proof-pending 2000-01-02', 'o7 proof-validation-pending check'])
            self.assertEqual(subprocess.run(cmd, env=env).returncode, 1)
            self.assertEqual(ledger.read_text(), original)

    def test_staged_proof_is_not_pending(self):
        with tempfile.TemporaryDirectory() as tmp:
            bucket = Path(tmp)
            doc = bucket / 'chief.md'
            doc.touch()
            rows = [dict(op='add', id='o1', kind='proof', key='ACME-1', text='run it on a fresh test VM'),
                    dict(op='add', id='o2', kind='proof', key='ACME-2', text='plain')]
            (bucket / 'owed.jsonl').write_text(''.join(json.dumps(row) + '\n' for row in rows))
            out = subprocess.check_output(['python3', '-I', str(HERE / 'owed-service.py'), '--doc', str(doc),
                                           '--inbox', str(bucket / 'inbox'), '--chief', 'c'], text=True,
                                          env=dict(os.environ, PROOF_WAKE_NOW='946944000'))
            self.assertEqual(out.splitlines()[2:], ['o2 proof-pending plain'])


if __name__ == '__main__':
    unittest.main()
