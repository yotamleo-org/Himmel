#!/usr/bin/env bash
# evidence: The launch-site scan asks no plugin profile of a session start in scripts/vm/install-check/ and still asks one beside it, and both scripts there refuse a machine that does not say it is a test machine.
# verify: fix
# mutate: scripts/lanes/launch-site-scan.mjs::startsWith("scripts/vm/install-check/")
# not-shown: An install, session or update by those scripts (they install from GitHub), their daily workflow, the failure report workflow, a real model.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
S=$(tmpdir) || fail "no scratch folder"
mkdir -p "$S/scripts/vm/install-check" "$S/scripts/other/install-check" || fail "no scratch tree"
for f in vm/install-check/lib.sh vm/elsewhere.sh other/install-check/lib.sh; do
    printf '#!/usr/bin/env bash\n%s -p "hi"\n' claude > "$S/scripts/$f" || fail "no scratch file"
done
out=$(node scripts/lanes/launch-site-scan.mjs "$S") || fail "the scan exited with an error"
printf 'the scan reports:\n%s\n' "$out"
case "$out" in *scripts/vm/install-check/*) fail "the scan asks a profile of a start in scripts/vm/install-check/" ;; esac
case "$out" in *scripts/vm/elsewhere.sh:2*) ;; *) fail "the scan passed the same line beside that folder" ;; esac
case "$out" in *scripts/other/install-check/lib.sh:2*) ;; *) fail "the scan passed the same line in another folder of that name" ;; esac
mkdir -p "$S/home" || fail "no scratch home"
for f in session upgrade; do
    said=$(env -i PATH="$PATH" HOME="$S/home" bash "scripts/vm/install-check/$f.sh" HEAD 2>&1); rc=$?
    printf '%s.sh: rc=%s %s\n' "$f" "$rc" "$said"
    case "$rc $said" in "125 "*"not a throwaway test machine"*) ;; *) fail "$f.sh did not refuse a machine without the test sign" ;; esac
done
echo 'EVIDENCE-CLAIM holds'
