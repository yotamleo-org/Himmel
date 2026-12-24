#!/usr/bin/env bash
# evidence: the temp path lint accepts the one line that names the scratch folder inside the replay sandbox, and still refuses any other temp path in that file
# verify: fix
# mutate: scripts/lint/no-tmp-literal-allow.tsv::^scripts/qa/qa-replay-side
# not-shown: the sandbox change this row is for, which lands in its own PR (https://github.com/yotamleo-org/Himmel)
set -u

no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

src="${EVIDENCE_REPO:-$PWD}"
w="$(mktemp -d "${TMPDIR:?}/ev-13215.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
t="/""tmp"
r="$w/repo"
mkdir -p "$w/home" "$r/scripts/lint" "$r/scripts/qa" || setup "no repository"
cp "$src/scripts/lint/check-no-tmp-literal.sh" "$src/scripts/lint/no-tmp-literal-allow.tsv" "$r/scripts/lint/" || setup "no copy of the lint"
g() { env -i PATH="$PATH" HOME="$w/home" git -C "$r" "$@"; }
save() { { g add scripts && g commit -qm "$1"; } || setup "no $1 commit"; }
{ g init -q && g config user.name fixture && g config user.email fixture; } || setup "no repository"
save base
lint() { (cd "$r" && env -i PATH="$PATH" HOME="$w/home" TMPDIR="$w" bash scripts/lint/check-no-tmp-literal.sh --range HEAD~1 > "$w/out" 2>&1); }

file="$r/scripts/qa/qa-replay-side.mjs"
printf "export const SCRATCH = '%s';\n" "$t" > "$file"
save intended
lint || no "the intended line is refused"
echo "ok   the intended line is accepted"

n=0
while IFS= read -r line; do
    n=$((n + 1))
    printf '%s\n' "$line" > "$file"
    save "other-$n"
    lint
    rc=$?
    [ "$rc" -eq 1 ] || no "another temp path got through (line $n, exit $rc)"
done <<LINES
export const OTHER = '$t';
export const SCRATCH = '$t/shared';
export const SCRATCH = '$t'; writeFileSync('$t/x', '');
  const SCRATCH = '$t';
LINES
echo "ok   $n other lines in the same file are refused"
printf "export const SCRATCH = '%s';\n" "$t" > "$r/scripts/qa/other.mjs"
save elsewhere
lint
rc=$?
[ "$rc" -eq 1 ] || no "the line got through in another file (exit $rc)"
echo "ok   the same line in another file is refused"
echo "EVIDENCE-CLAIM holds"
