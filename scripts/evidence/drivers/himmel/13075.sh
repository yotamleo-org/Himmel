#!/usr/bin/env bash
# evidence: The evidence verifier treats the two config-ui backend data modules as non-UI paths, so a pull request that changes them with a driver is judged, while a page-serving module and a real UI file stay on the unread list.
# verify: fix
# mutate: scripts/evidence/verify.py::BACKEND_UI_MODULE = re.compile(
# not-shown: the full verifier run on a real pull request, which needs nested bubblewrap (https://github.com/containers/bubblewrap) and is proven by scripts/verify/test-check26.sh
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/evidence/verify.py ] || fail "no verifier at this ref"

echo "1. which config-ui paths verify.py exempts from the UI path test"
out="$(python3 -I - <<'PY' 2>&1
import importlib.util
spec = importlib.util.spec_from_file_location('verify', 'scripts/evidence/verify.py')
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
rx = m.BACKEND_UI_MODULE
for p in ('scripts/config-ui/tool-inventory.ts', 'scripts/config-ui/layers.ts',
          'scripts/config-ui/server.ts', 'scripts/config-ui/public/app.js',
          'scripts/config-ui/agui-web/index.ts', 'scripts/config-ui/new-page.ts'):
    print('%s exempt=%s' % (p.rsplit('/', 1)[-1], bool(rx.search(p))))
PY
)"
printf '%s\n' "$out"

grep -qx 'tool-inventory.ts exempt=True' <<< "$out" || fail "tool-inventory.ts is still a UI path"
grep -qx 'layers.ts exempt=True' <<< "$out" || fail "layers.ts is still a UI path"
grep -qx 'server.ts exempt=False' <<< "$out" || fail "server.ts is no longer a UI path"
grep -qx 'app.js exempt=False' <<< "$out" || fail "public/app.js is no longer a UI path"
grep -qx 'index.ts exempt=False' <<< "$out" || fail "agui-web is no longer a UI path"
grep -qx 'new-page.ts exempt=False' <<< "$out" || fail "an unlisted module is exempt"
echo "EVIDENCE-CLAIM holds"
