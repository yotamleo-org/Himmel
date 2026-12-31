#!/usr/bin/env bash
# evidence: on a host without flock, test-librarian-cadence.sh goes red when the librarian dies early in its two isolation fires, and stays green when the librarian runs.
# verify: fix
# mutate: scripts/handover/test-librarian-cadence.sh::check_fired "exported test variables"
# not-shown: a host where flock is present and the bucket pass moves files (https://man7.org/); the PATH is rebuilt without it
set -uo pipefail

broken() { echo "driver setup failure: $1 (no claim)"; exit 2; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd -P)" || broken "EVIDENCE_REPO unreadable"
scratch="${TMPDIR:?}"
[ "$(uname -s)" != Darwin ] || scratch="${EVIDENCE_REPO:-$scratch}"
w="$(mktemp -d "$scratch/ev-13188.XXXXXX")" || broken "mktemp" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/home" "$w/tmp" || broken "mkdir"
for t in awk basename bash cat chmod cksum cmp cp cut date dirname env find git grep head hostname id jq ln ls mkdir mktemp mv node perl ps python3 readlink rm rmdir sed sh shasum sha256sum sleep sort stat tail tee touch tr uname uniq wc xargs; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$w/bin/$t"
done
[ ! -e "$w/bin/flock" ] || { echo "driver setup failure: flock leaked into the scratch PATH (no claim)"; exit 2; }

for tree in clean early-failure; do
    mkdir -p "$w/$tree/scripts" || broken "mkdir $tree"
    for d in handover lib luna; do cp -R "$src/scripts/$d" "$w/$tree/scripts/" || broken "copy $d"; done
    cp "$src/scripts/cadence-cron.sh" "$w/$tree/scripts/cadence-cron.sh" || broken "copy cadence-cron.sh"
done
# shellcheck disable=SC2016
die_early='case "${HANDOVER_DIR:-}" in */handovers4|*/handovers5) echo "injected early failure"; exit 7 ;; esac'
{
    printf '#!/usr/bin/env bash\n%s\n' "$die_early"
    cat "$src/scripts/handover/librarian.sh"
} > "$w/early-failure/scripts/handover/librarian.sh" || broken "inject"

suite() { env -i LANG=C.UTF-8 HOME="$w/home" TMPDIR="$w/tmp" PATH="$w/bin" bash "$w/$1/scripts/handover/test-librarian-cadence.sh" > "$w/$1.out" 2>&1; }
suite clean & clean_pid=$!
suite early-failure & failure_pid=$!
wait "$clean_pid"; clean_rc=$?
wait "$failure_pid"; failure_rc=$?

show() { grep -E '^(FAIL|pass=)' "$w/$1.out" | sed "s#$w#scratch#g"; }
echo '== test-librarian-cadence.sh, no flock, the librarian runs'
show clean; echo "exit $clean_rc"
[ "$clean_rc" -eq 0 ] || broken "the suite is red with nothing injected"
echo '== test-librarian-cadence.sh, no flock, the librarian dies early in both isolation fires'
show early-failure; echo "exit $failure_rc"
grep -q '^pass=' "$w/early-failure.out" || broken "the early-failure run never reached its summary"

bad=""
[ "$failure_rc" -ne 0 ] || bad="$bad suite-green-on-an-early-failure"
grep -q '^FAIL - exported test variables: ' "$w/early-failure.out" || bad="$bad exported-fire-not-caught"
grep -q '^FAIL - test variables in ' "$w/early-failure.out" || bad="$bad dotenv-fire-not-caught"
[ -z "$bad" ] || { echo "EVIDENCE-CLAIM fails:$bad"; exit 1; }
echo 'EVIDENCE-CLAIM holds'
exit 0
