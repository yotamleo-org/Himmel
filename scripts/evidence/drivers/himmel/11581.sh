#!/usr/bin/env bash
# evidence: the temp path lint accepts the lines with which the doctor's disk check and its tests name the folder they measure, and still refuses a scratch file at a fixed temp path in the same files
# verify: fix
# mutate: scripts/lint/no-tmp-literal-allow.tsv::^scripts/himmel-doctor
# not-shown: the doctor change these rows are for, which lands in its own PR (https://github.com/yotamleo-org/Himmel)
set -u

no() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

src="${EVIDENCE_REPO:-$PWD}"
w="$(mktemp -d "${TMPDIR:?}/ev-11581.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
t="/""tmp"
r="$w/repo"
mkdir -p "$w/home" "$r/scripts/lint" "$r/scripts/evidence/drivers/himmel" || setup "no repository"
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
doctor="scripts/himmel-doctor.sh"
suite="scripts/test-himmel-doctor.sh"
driver="scripts/evidence/drivers/himmel/11581.sh"

type_line="type=\"\$(\"\$stat_bin\" -f -c %T $t 2>/dev/null)\" || type=\"\""
ok_line="emit OK C48-tmp-usage \"$t is \${pct}% full \$limit\""
title_line="echo \"== C48: a RAM-disk $t warns above 50% ==\""
dir_line="t=\"\$(mktemp -d \"\${TMPDIR:-$t}/himmel-doctor-c48.XXXXXX\")\" || { echo \"FAIL: mktemp -d failed\"; exit 1; }" # prim-ok: text the lint under test reads, never run
row_line="c48_row \"disk at 60% is OK\" 60 btrfs \"OK   C48-tmp-usage: $t is 60% full (warn at 80%)\""
df_line="echo \"x 100 0 0 \${PCT}% $t\""

check 0 "$doctor" "    $type_line"
check 0 "$doctor" "    $ok_line"
check 0 "$suite" "$title_line"
check 0 "$suite" "$dir_line"
check 0 "$suite" "$row_line"
check 0 "$driver" "# evidence: the doctor warns once a RAM-disk $t is above 50% full"
check 0 "$driver" "$df_line"

check 1 "$doctor" "out=\"$t/doctor.out\""
check 1 "$doctor" "    $ok_line >> $t/doctor.out"
check 1 "$suite" "echo C48 > $t/c48.log"
check 1 "$suite" "out=\"$t/himmel-doctor-c48.log\""
check 1 "$suite" "$row_line > $t/c48.log"
check 1 "$driver" "$df_line > $t/pct"
check 1 scripts/other.sh "$ok_line"
echo "EVIDENCE-CLAIM holds"
