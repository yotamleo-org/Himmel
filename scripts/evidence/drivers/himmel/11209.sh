#!/usr/bin/env bash
# evidence: when reads from GitHub are paused, the CI merge check refuses and names the pause, and the review-body read reports it as a pause.
# verify: fix
# mutate: scripts/lib/ci-green-gate.sh::GitHub reads are paused to save quota
# not-shown: the reader itself running out of quota; a stub returns its exit 75, the temporary-failure status of https://man.freebsd.org/cgi/man.cgi?sysexits
# shellcheck disable=SC2016  # fixture bodies stay literal
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD/scripts"
work=$(mktemp -d "${TMPDIR:?}/ev-11209.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" || fail "no fixture folder"
printf '%s\n' '#!/usr/bin/env bash' 'case "$1 $2" in' \
    '"pr view") echo "{\"number\":42,\"headRefOid\":\"abc123\",\"url\":\"https://github.com/o/r/pull/42\"}" ;;' \
    '*) echo "QUOTA-PAUSE github core nothing-was-judged" >&2; exit 75 ;;' 'esac' > "$work/bin/gh" || fail "no gh stub"
chmod +x "$work/bin/gh" || fail "cannot arm the gh stub"

export PATH="$work/bin:$PATH"
unset GH_CMD CI_MERGE_GATE_OK
. "$src/lib/ci-green-gate.sh" || fail "cannot load the CI gate"
. "$src/lib/coderabbit-body-findings.sh" || fail "cannot load the review-body reader"

bad=""
rc=0
out=$(ci_green_gate 42 o/r 2>/dev/null) || rc=$?
echo "-- CI gate"
printf '%s\n' "${out:-(no output)}" | sed 's/^/   /'
[ "$rc" -eq 2 ] || bad="$bad ci-gate"
grep -qF 'paused to save quota' <<< "$out" || bad="$bad ci-gate-words"

rc=0
cr_body_findings o r 42 abc123 >/dev/null 2>&1 || rc=$?
echo "-- review-body read"
[ "$rc" -eq 75 ] || bad="$bad body-read"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
