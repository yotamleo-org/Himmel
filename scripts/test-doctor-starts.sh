#!/usr/bin/env bash
# Promise: a check of the doctor starts as many programs for many files, notes or processes as for a few.
# selector: names himmel-doctor.sh plugin-cache-drift.sh audit-memory-capture.sh check-memory-truth.sh memory-sensitive-name.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/prim.sh
. "$here/lib/prim.sh" || exit 1
t="$(tmpdir)" || exit 1
trap 'rm -rf "$t"' EXIT
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }

mkdir "$t/bin"
for p in awk basename cat cmp cut date dirname git grep head jq node readlink sed sort tail tr wc; do
    real="$(command -v "$p")" || continue
    cat > "$t/bin/$p" <<E
#!/bin/sh
echo $p >> "\$STARTS_LOG"
exec $real "\$@"
E
done
chmod +x "$t/bin"/*
starts() {
    : > "$t/log"
    STARTS_LOG="$t/log" PATH="$t/bin:$PATH" "$@" > "$t/out" 2>&1
    wc -l < "$t/log" | tr -d ' '
}
steady() {
    local what="$1" few="$2" many="$3"
    if [ "$few" -gt 0 ] && [ "$few" = "$many" ]; then pass "$what: $few starts for few and for many"
    else fail "$what: $few starts for few, $many for many"; fi
}

for n in 2 30; do
    mkdir -p "$t/tree$n" "$t/cache$n" "$t/notes$n" "$t/proc$n/self"
    ln -s / "$t/proc$n/self/cwd"
    printf '# index\n' > "$t/notes$n/MEMORY.md"
    i=0
    while [ "$i" -lt "$n" ]; do
        i=$((i + 1))
        echo "$i" > "$t/tree$n/f$i"; echo "$i" > "$t/cache$n/f$i"
        printf -- '---\nname: n%s\nmetadata:\n  modified: 2026-12-30T10:00:00Z\n---\ntext\n' "$i" > "$t/notes$n/n$i.md"
        printf -- '- [n%s](n%s.md)\n' "$i" "$i" >> "$t/notes$n/MEMORY.md"
        mkdir "$t/proc$n/$i"; ln -s / "$t/proc$n/$i/cwd"
    done
done
drift() { bash -c '. "$1/lib/plugin-cache-drift.sh" && plugin_cache_drift "$2" "$3"' _ "$here" "$1" "$2"; }
few="$(starts drift "$t/tree2" "$t/cache2")"; many="$(starts drift "$t/tree30" "$t/cache30")"
steady 'a plugin is compared with its installed copy' "$few" "$many"
echo other > "$t/cache30/f7"; rm "$t/cache30/f9"; echo extra > "$t/cache30/g"
if [ "$(drift "$t/tree30" "$t/cache30" | sort | tr '\n' ' ')" = 'D f7 M f9 X g ' ]; then pass 'a changed, a missing and an extra file are named'; else fail "drift: $(drift "$t/tree30" "$t/cache30" | tr '\n' ' ')"; fi

mkdir "$t/vault"
notes() { MEMDIR="$1" LUNA_VAULT_PATH="$t/vault" MEMORY_AUDIT_SKIP_QMD=1 bash "$here/memory/audit-memory-capture.sh" --structure; }
few="$(starts notes "$t/notes2")"; many="$(starts notes "$t/notes30")"
steady 'the notes are checked for their structure' "$few" "$many"

mkdir -p "$t/home/.t3/worktrees"
git init -q "$t/proj"; mkdir -p "$t/home/.t3/worktrees/proj/left"
procs() { HOME="$t/home" CLAUDE_DIR="$t/home/.claude" HIMMEL_DOCTOR_PROC="$1" HIMMEL_DOCTOR_STATE_DIR="$t/state" bash "$here/himmel-doctor.sh" --root "$t/proj" --only C141 --no-color; }
few="$(starts procs "$t/proc2")"; many="$(starts procs "$t/proc30")"
steady 'the processes inside a worktree are looked up' "$few" "$many"
grep -q 'C141-unlisted-t3-worktrees: 1 folders' "$t/out" || fail "C141 gave no answer: $(tail -3 "$t/out")"

cat > "$t/ps" <<'E'
#!/bin/sh
i=0
while [ "$i" -lt "$PS_ROWS" ]; do i=$((i+1)); echo "$i 1-02:03:04 99.0 bash scripts/x.sh"; done
E
chmod +x "$t/ps"
busy() { PS_ROWS="$1" HIMMEL_DOCTOR_RUNAWAY_PS="$t/ps" HOME="$t/home" CLAUDE_DIR="$t/home/.claude" HIMMEL_DOCTOR_STATE_DIR="$t/state" bash "$here/himmel-doctor.sh" --root "$t/proj" --only C47 --json --no-color; }
few="$(starts busy 2)"; many="$(starts busy 30)"
steady 'the busy processes are listed, one answer line each' "$few" "$many"
if [ "$(grep -c '"id":"C47-runaway-procs"' "$t/out")" = 6 ] && grep '^{' "$t/out" | jq -e . >/dev/null; then pass 'the answer lines are whole JSON'; else fail "C47: $(head -3 "$t/out")"; fi

[ "$fails" -eq 0 ] || exit 1
