#!/usr/bin/env bash
# evidence: A confirmed fill-order revision exports a parallel cost ticket and an unmatched ticket on its default ordered track.
# verify: fix
# mutate: scripts/handover/chief-kit/fill_order.py:344
# not-shown: live Jira coverage or status page rendering (https://www.atlassian.com/software/jira)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
kit=scripts/handover/chief-kit
[ -f "$kit/fill_order.py" ] || exit 2
if ! python3 -I - "$kit" <<'PY'
import json, pathlib, subprocess, sys, tempfile
sys.path.insert(0, sys.argv[1])
import fill_order
record = dict(plan={'buckets': []}, overlay=None, tracks=[
    dict(id='main', title='Main', kind='ordered', default=True),
    dict(id='cost', title='Cost', kind='parallel', labels=['cost'])])
record.update(rev=1, prev='', at='2026-12-21', by='fixture', words='place all', yes='yes',
              decision=1, confirm=fill_order.confirm_code(0, record))
with tempfile.TemporaryDirectory() as tmp:
    path = pathlib.Path(tmp) / 'record'
    path.write_text(json.dumps(record) + '\n')
    tickets = pathlib.Path(tmp) / 'tickets'
    tickets.write_text('[{"key":"ACME-1","labels":["cost"]},{"key":"ACME-2"}]')
    result = subprocess.run([sys.executable, '-I', fill_order.__file__, 'export-json',
                                      '--path', path, '--tickets-json', tickets], capture_output=True)
    if result.returncode:
        print("export-json exited", result.returncode)
        sys.exit(1)
    data = json.loads(result.stdout)
    print(data)
    assert data['placements'] == {'ACME-1': 'cost', 'ACME-2': 'main'}
PY
then
    echo 'EVIDENCE-CLAIM fails: export did not place both tickets'
    exit 1
fi
echo 'EVIDENCE-CLAIM holds'
