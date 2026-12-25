#!/usr/bin/env bash
# evidence: The track check names an open ticket of a version that no fill-order track covers and exits 1.
# verify: fix
# mutate: scripts/handover/chief-kit/fill_order.py::print('no track:
# not-shown: the live record and Jira mirror, or a scheduled caller of the check (https://www.atlassian.com/software/jira)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
kit=scripts/handover/chief-kit
[ -f "$kit/fill_order.py" ] || exit 2
if ! python3 -I - "$kit" <<'PY'
import json, os, pathlib, subprocess, sys, tempfile
sys.path.insert(0, sys.argv[1])
import fill_order
record = dict(plan={'buckets': []}, overlay=None, tracks=[
    dict(id='cost', title='Cost', kind='parallel', labels=['cost'])])
record.update(rev=1, prev='', at='2026-12-21', by='fixture', words='place all', yes='yes',
              decision=1, confirm=fill_order.confirm_code(0, record))
with tempfile.TemporaryDirectory() as tmp:
    tmp = pathlib.Path(tmp)
    path = tmp / 'record'
    path.write_text(json.dumps(record) + '\n')
    for key, label in (('ACME-1', 'cost'), ('ACME-2', 'other')):
        (tmp / (key + '.md')).write_text(
            '---\nstatusCategory: "To Do"\nfixVersions: ["v1"]\nlabels: ["%s"]\n---\n' % label)
    result = subprocess.run([sys.executable, '-I', fill_order.__file__, 'check-tracks', '--path', path,
                             '--version', 'v1'], capture_output=True, text=True,
                            env=dict(os.environ, HOLDS_MIRROR=str(tmp)))
    print(result.returncode, result.stdout.strip())
    assert result.returncode == 1
    assert result.stdout.startswith('no track: ACME-2\n')
PY
then
    echo 'EVIDENCE-CLAIM fails: the check did not report the ticket with no track'
    exit 1
fi
echo 'EVIDENCE-CLAIM holds'
