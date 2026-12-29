#!/usr/bin/env bash
# evidence: The launch-site scan asks no plugin profile of a session start in scripts/vm/install-check/ and still asks one of the same line in the folders beside it.
# verify: fix
# mutate: scripts/lanes/launch-site-scan.mjs::startsWith("scripts/vm/install-check/")
# not-shown: The installed-project check itself (it installs from GitHub), its daily workflow, the failure report workflow, a real model.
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
echo 'EVIDENCE-CLAIM holds'
