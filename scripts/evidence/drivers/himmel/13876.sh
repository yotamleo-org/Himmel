#!/usr/bin/env bash
# verify: fix
# mutate: scripts/lib/afk-sudo/never_remote.py::ws = ws | {w.replace(
# evidence: The check that decides what a remote request may never name refuses these commands and lets the ordinary ones through (https://github.com/yotamleo-org/Himmel).
# not-shown: the installed root copy, which is refreshed at the station (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/afk-sudo/never_remote.py ] || fail "no check at this ref"

python3 -I - "$PWD/scripts/lib/afk-sudo" <<'EOF' || fail "the counts are not full"
import sys

sys.path.insert(0, sys.argv[1])
import never_remote

refused = [
    (["mkfs.ext4", "/dev/vdb"], []),
    (["dd", "if=/dev/zero", "of=/dev/nvme0n1"], []),
    (["rm", "-rf", "/usr"], []),
    (["bash", "-c", "cd /repo/.claude && truncate -s 0 settings.json"], []),
    (["xargs", "rm", "-rf"], ["\\/\n"]),
]
ordinary = [
    (["rm", "-rf", "/srv/build/x"], []),
    (["ls", "/dev", "/dev/null"], []),
    (["dd", "if=/dev/zero", "of=/srv/img"], []),
]


def ask(argv, texts):
    return never_remote.check(argv, texts, "/work", "/srv/op")


no = sum(1 for argv, texts in refused if ask(argv, texts))
yes = sum(1 for argv, texts in ordinary if not ask(argv, texts))
print("the check refuses %d of %d commands of the list" % (no, len(refused)))
print("it lets %d of %d ordinary commands through" % (yes, len(ordinary)))
sys.exit(0 if no == len(refused) and yes == len(ordinary) else 1)
EOF

echo "EVIDENCE-CLAIM holds"
