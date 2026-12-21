"""Promise: open proof debt wakes the stream in ledger order without becoming delivery receipts."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent


class ProofService(unittest.TestCase):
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
            original = ''.join(json.dumps(row) + '\n' for row in rows)
            ledger.write_text(original)
            cmd = ['python3', '-I', str(HERE / 'owed-service.py'), '--doc', str(doc),
                   '--inbox', str(bucket / 'inbox'), '--chief', 'c']
            wake = subprocess.check_output(cmd, text=True)
            self.assertIn('chief-notify=none', wake)
            self.assertEqual(wake.splitlines()[2:], ['o1 proof-pending future', 'o2 proof-pending undated'])
            self.assertEqual(subprocess.run(cmd).returncode, 1)
            self.assertEqual(ledger.read_text(), original)


if __name__ == '__main__':
    unittest.main()
