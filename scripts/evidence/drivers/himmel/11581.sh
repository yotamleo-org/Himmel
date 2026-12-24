#!/usr/bin/env bash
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

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: wrong verdict or limit for$bad"
exit 1
