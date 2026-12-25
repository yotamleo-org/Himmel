#!/usr/bin/env bash
# evidence: the temp path lint accepts the one keeper line that names the folders the keeper clears, and still refuses that line with anything added behind it, the same line in another file, and another line of the keeper
# verify: fix
# mutate: scripts/lint/no-tmp-literal-allow.tsv::^scripts/cr/pr-check-offbox-keeper
# not-shown: the keeper this row is for, which lands in its own PR (https://github.com/yotamleo-org/Himmel)
set -u

no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

src="${EVIDENCE_REPO:-$PWD}"
w="$(mktemp -d "${TMPDIR:?}/ev-13538.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
r="$w/repo"
mkdir -p "$w/home" "$r/scripts/lint" "$r/scripts/cr" || setup "no repository"
cp "$src/scripts/lint/check-no-tmp-literal.sh" "$src/scripts/lint/no-tmp-literal-allow.tsv" "$r/scripts/lint/" || setup "no copy of the lint"
g() { env -i PATH="$PATH" HOME="$w/home" git -C "$r" "$@"; }
{ g init -q && g config user.name fixture && g config user.email fixture; } || setup "no repository"
{ g add scripts && g commit -qm base; } || setup "no base commit"

n=0
check() {
    local expected="$1" file="$2" line="$3" rc
    n=$((n + 1))
    printf '%s\n' "$line" > "$r/$file" || setup "cannot write $file"
    { g add scripts && g commit -qm "line $n"; } || setup "no commit for line $n"
    (cd "$r" && env -i PATH="$PATH" HOME="$w/home" TMPDIR="$w" bash scripts/lint/check-no-tmp-literal.sh --range HEAD~1 > "$w/out" 2>&1)
    rc=$?
    [ "$rc" -eq "$expected" ] || no "lint exit $rc, expected $expected, for $file: $line"
    echo "ok   exit $rc  $file: $line"
}
keeper="scripts/cr/pr-check-offbox-keeper.sh"
t="/""tmp"
shm="/dev/""shm"
line="for folder in $t /var$t $shm /run/""lock /var/""crash /var/spool/""cron; do [ ! -d \"\$folder\" ] || shared+=(\"\$folder\"); done"

check 0 "$keeper" "$line"
check 1 "$keeper" "$line > $t/kept"
check 1 "$keeper" "$line; : > $shm/kept"
check 1 "$keeper" "scratch=$shm/kept"
check 1 scripts/cr/other.sh "$line"
echo "EVIDENCE-CLAIM holds"
