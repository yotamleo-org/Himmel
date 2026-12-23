#!/usr/bin/env bash
# evidence: A brief-lint run over a brief that only names hook paths is not refused by the never-remote floor, while a linted text that changes a hook file still is.
# verify: fix
# mutate: scripts/lib/afk-sudo/never_remote.py::argv = argv[len(launcher):]
# not-shown: a phone approval through the installed root helper, which needs a re-install at the operator's station (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/afk-sudo/never_remote.py ] || fail "no floor module at this ref"

python3 -I - <<'PY' || fail "the floor verdicts differ from the claim"
import hashlib
import inspect
import os
import sys

sys.path.insert(0, "scripts/lib/afk-sudo")
import never_remote as n

pin = hashlib.sha256(open("scripts/handover/chief-kit/brief-lint.sh", "rb").read()).hexdigest()
kw = {"trust": (os.path.realpath("."), pin)} if "trust" in inspect.signature(n.check).parameters else {}

root = os.path.realpath(".")
argv = ["bash", root + "/scripts/handover/chief-kit/brief-lint.sh", "b.md"]
ok = True
for label, text, want in (
    ("a brief that names hook paths", "> **Writes:** `scripts/hooks/guard.sh`\n", None),
    ("a text that removes a hook", "rm scripts/hooks/guard.sh\n", "guards-off"),
    ("a text that enters the hooks and removes one", "cd scripts/hooks\nrm guard.sh\n", "guards-off"),
):
    got = n.check(argv, [text], "/work", "/nonexistent", **kw)
    print(f"{label}: {got or 'allowed'}")
    ok = ok and got == want
sys.exit(0 if ok else 1)
PY
echo "EVIDENCE-CLAIM holds"
