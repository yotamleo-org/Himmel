#!/usr/bin/env bash
# feature: install
# evidence: the doctor warns once a RAM-disk /tmp is above 50% full and says those files use memory, and keeps the 80% limit for a disk or a type it cannot read
# verify: fix
# mutate: scripts/himmel-doctor.sh::tmpfs|ramfs) over=51
# not-shown: a real RAM disk (https://docs.kernel.org/filesystems/tmpfs.html) and macOS; stand-ins answer df and stat
set -uo pipefail

[ -f scripts/himmel-doctor.sh ] || { echo "setup: no doctor"; exit 2; }
t="$(mktemp -d -t ev-11581.XXXXXX)" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$t"' EXIT

cat > "$t/df" <<'STUB'
#!/bin/sh
echo "Filesystem 1024-blocks Used Available Capacity Mounted"
echo "x 100 0 0 ${PCT}% /tmp"
STUB
cat > "$t/stat" <<'STUB'
#!/bin/sh
echo "$TYPE"
[ -n "$TYPE" ]
STUB
chmod +x "$t/df" "$t/stat"

bad=""
row() {
    local out
    out="$(PCT="$1" TYPE="$2" HIMMEL_DOCTOR_TMP_DF="$t/df" HIMMEL_DOCTOR_TMP_STAT="$t/stat" bash scripts/himmel-doctor.sh --root "$PWD" --only C48 --no-color 2>&1 | grep C48)"
    printf '%s%% %s: %s\n' "$1" "${2:-unreadable}" "$out"
    case "$out" in "$3"*"$4"*) ;; *) bad="$bad $1%/${2:-unreadable}" ;; esac
}
row 60 tmpfs "WARN C48" "so these files use memory"
row 40 tmpfs "OK   C48" "so these files use memory"
row 60 btrfs "OK   C48" "(warn at 80%)"
row 85 btrfs "WARN C48" "(warn at 80%)"
row 60 "" "OK   C48" "(warn at 80%)"
row 85 "" "WARN C48" "(warn at 80%)"

tp="/""tmp"
r="$t/repo"
mkdir -p "$t/home" "$r/scripts/lint" "$r/scripts/evidence/drivers/himmel" || { echo "setup: no repository"; exit 2; }
cp scripts/lint/check-no-tmp-literal.sh scripts/lint/no-tmp-literal-allow.tsv "$r/scripts/lint/" || { echo "setup: no copy of the lint"; exit 2; }
g() { env -i PATH="$PATH" HOME="$t/home" git -C "$r" "$@"; }
{ g init -q && g config user.name fixture && g config user.email fixture && g add scripts && g commit -qm base; } || { echo "setup: no base commit"; exit 2; }

n=0
check() {
    local expected="$1" file="$2" line="$3" rc
    n=$((n + 1))
    printf '%s\n' "$line" > "$r/$file" || { echo "setup: cannot write $file"; exit 2; }
    { g add scripts && g commit -qm "line $n"; } || { echo "setup: no commit for line $n"; exit 2; }
    (cd "$r" && env -i PATH="$PATH" HOME="$t/home" TMPDIR="$t" bash scripts/lint/check-no-tmp-literal.sh --range HEAD~1 > "$t/lint" 2>&1)
    rc=$?
    printf 'lint exit %s  %s: %s\n' "$rc" "$file" "$line"
    [ "$rc" -eq "$expected" ] || bad="$bad lint-line-$n"
}
doctor="scripts/himmel-doctor.sh"
suite="scripts/test-himmel-doctor.sh"
driver="scripts/evidence/drivers/himmel/11581.sh"

type_line="type=\"\$(\"\$stat_bin\" -f -c %T $tp 2>/dev/null)\" || type=\"\""
ok_line="emit OK C48-tmp-usage \"$tp is \${pct}% full \$limit\""
title_line="echo \"== C48: a RAM-disk $tp warns above 50% ==\""
dir_line="t=\"\$(mktemp -d \"\${TMPDIR:-$tp}/himmel-doctor-c48.XXXXXX\")\" || { echo \"FAIL: mktemp -d failed\"; exit 1; }" # prim-ok: text the lint under test reads, never run
row_line="c48_row \"disk at 60% is OK\" 60 btrfs \"OK   C48-tmp-usage: $tp is 60% full (warn at 80%)\""
df_line="echo \"x 100 0 0 \${PCT}% $tp\""

check 0 "$doctor" "    $type_line"
check 0 "$doctor" "    $ok_line"
check 0 "$suite" "$title_line"
check 0 "$suite" "$dir_line"
check 0 "$suite" "$row_line"
check 0 "$driver" "# evidence: the doctor warns once a RAM-disk $tp is above 50% full"
check 0 "$driver" "$df_line"

check 1 "$doctor" "out=\"$tp/doctor.out\""
check 1 "$doctor" "    $ok_line >> $tp/doctor.out"
check 1 "$suite" "echo C48 > $tp/c48.log"
check 1 "$suite" "out=\"$tp/himmel-doctor-c48.log\""
check 1 "$suite" "$row_line > $tp/c48.log"
check 1 "$driver" "$df_line > $tp/pct"
check 1 scripts/other.sh "$ok_line"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong verdict, limit or lint answer for$bad"
exit 1
