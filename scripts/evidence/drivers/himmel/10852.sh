#!/usr/bin/env bash
# evidence: a dropped exception no longer hides a doc that names a flag its script lacks, while a kept exception still passes
# verify: data
# not-shown: the real docs and scripts; the two docs and two scripts here are made up (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1" >&2; exit 2; }

cd "${EVIDENCE_REPO:-.}" || setup "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-10852.XXXXXX")" || setup "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
r="$w/repo"
mkdir -p "$r/docs/internals" "$r/scripts/lint" "$r/scripts/lib" "$r/scripts/handover/chief-kit" || setup "no scratch folders"
cp scripts/lint/flag-parity.sh scripts/lint/flag-parity-baseline.tsv "$r/scripts/lint/" || setup "cannot copy the check"
cp scripts/lib/prim.sh scripts/lib/canon-path.sh "$r/scripts/lib/" || setup "cannot copy its library"
printf '#!/usr/bin/env bash\n:\n' >"$r/scripts/check-ci.sh" || setup "cannot write a script"
printf '#!/usr/bin/env bash\n:\n' >"$r/scripts/handover/chief-kit/go.sh" || setup "cannot write a script"
printf 'Run %s.\n' "scripts/handover/chief-kit/go.sh --judge" >"$r/docs/internals/enforcement.md" || setup "cannot write a doc"
printf 'Run %s.\n' "scripts/check-ci.sh --match-head-commit" >"$r/docs/configuration.md" || setup "cannot write a doc"
git init -q "$r" || setup "no scratch repository"
git -C "$r" add -A || setup "cannot index it"

rc=0
out="$(cd "$r" && bash scripts/lint/flag-parity.sh --baseline scripts/lint/flag-parity-baseline.tsv 2>&1)" || rc=$?
printf '%s\n' "$out"
echo "exit $rc"
[ "$rc" -eq 1 ] || fail "the new mistake is not reported"
grep -qF 'docs/internals/enforcement.md: names --judge' <<<"$out" || fail "the report does not name the new mistake"
if grep -qF 'docs/configuration.md:' <<<"$out"; then
    fail "a kept exception is reported"
else
    [ "$?" -eq 1 ] || fail "cannot read the report"
fi

echo "EVIDENCE-CLAIM holds"
