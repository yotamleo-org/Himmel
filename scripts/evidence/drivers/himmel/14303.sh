#!/usr/bin/env bash
# evidence: on a Mac the hook runner starts every check with LC_ALL=C, in each of its four forms, and on Linux it leaves an unset LC_ALL alone
# verify: fix
# mutate: scripts/hooks/run-hook-with-bash.js::if (process.platform === 'darwin' || Object.prototype.hasOwnProperty.call(env, 'LC_ALL')) env.LC_ALL = 'C';
# not-shown: the checks themselves on a real Mac (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v node >/dev/null 2>&1 || fail "node is missing"
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
. scripts/lib/prim.sh || fail "no prim.sh"
fx="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$fx"' EXIT
mkdir "$fx/integrity" || fail "no scratch directory"
export HIMMEL_HOOK_INTEGRITY_DIR="$fx/integrity" SEEN="$fx/seen"
unset LC_ALL

# shellcheck disable=SC2016
printf '%s\n' 'cat >/dev/null' 'printf %s "${LC_ALL-unset}" > "$SEEN"' > "$fx/hook.sh" || fail "no scratch file"
for os in darwin linux; do
    printf "Object.defineProperty(process, 'platform', { value: '%s' });\n" "$os" > "$fx/$os.cjs" || fail "no scratch file"
done

n=0
red=0
starts() {
    rm -f "$SEEN"
    printf '{}' | node --require "$fx/$1.cjs" scripts/hooks/run-hook-with-bash.js "${@:3}" "$fx/hook.sh" >/dev/null 2>&1
    rc=$?
    got="$(cat "$SEEN" 2>/dev/null)"
    n=$((n + 1))
    echo "case $n: exit $rc, LC_ALL ${got:-no answer} (want 0, $2)"
    [ "$rc:$got" = "0:$2" ] || red=1
}

for pair in darwin:C linux:unset; do
    starts "${pair%:*}" "${pair#*:}"
    starts "${pair%:*}" "${pair#*:}" --chain
    starts "${pair%:*}" "${pair#*:}" --chain --lifecycle
    starts "${pair%:*}" "${pair#*:}" --chain --entry-timeout-s=120 --each
done

[ "$red" = 0 ] || fail "a check starts with another setting than wanted (cases above)"
echo "EVIDENCE-CLAIM holds"
