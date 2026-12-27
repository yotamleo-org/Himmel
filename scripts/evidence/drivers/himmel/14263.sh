#!/usr/bin/env bash
# evidence: the page check asks for no picture when the stylesheet of the vault template's optional GitHub Sync plugin is deleted, and still asks for one when that file is changed or moved, or when another stylesheet or a web page is deleted, also in the same change.
# verify: fix
# mutate: scripts/evidence/verify.py::if path == DELETED_STYLESHEET::+2
# not-shown: the proof run and the judge's signature that follow this decision on a real pull request (https://github.com/yotamleo-org/Himmel)
set -uo pipefail
root="${EVIDENCE_REPO:-$PWD}"
got="$(python3 -I -B - "$root" <<'PY'
import contextlib
import importlib.util
import io
import os
import sys
import tempfile

root = sys.argv[1]
spec = importlib.util.spec_from_file_location('verify', os.path.join(root, 'scripts/evidence/verify.py'))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
seen = []


class DecisionOnly(mod.Verifier):
    def verify_key(self, key, ctx):
        seen.append(ctx['ui_path'])
        return dict(key=key, verdict='pass', reasons=[])


mod.Verifier = DecisionOnly
mod.git = lambda *words: 'tree'
folder = 'templates/luna-second-brain/optional/plugins/github-sync/'
sheet = folder + 'styles.css'
rows = [
    ('deleted', ['D', sheet]),
    ('changed', ['M', sheet]),
    ('moved', ['R100', sheet, folder + 'style.css']),
    ('neighbour deleted', ['D', folder + 'other.css']),
    ('same name elsewhere deleted', ['D', 'x/' + sheet]),
    ('page deleted', ['D', 'site/src/pages/index.html']),
    ('deleted with a neighbour', ['D', sheet, 'D', folder + 'other.css']),
]
for label, names in rows:
    with tempfile.NamedTemporaryFile('w') as f:
        f.write(''.join(n + '\0' for n in names))
        f.flush()
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            mod.main(['--head', 'a' * 40, '--base', 'b' * 40, '--keys', 'TEST-1', '--names', f.name,
                      '--profile', 'rehearsal', '--anchor', root])
    print('%s: %s' % (label, 'picture' if seen.pop() else 'none'))
PY
)" || { echo "setup: the verifier gave no answer"; exit 2; }
printf '%s\n' "$got"
want='deleted: none
changed: picture
moved: picture
neighbour deleted: picture
same name elsewhere deleted: picture
page deleted: picture
deleted with a neighbour: picture'
if [ "$got" = "$want" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: the wrong files ask for a picture"
exit 1
