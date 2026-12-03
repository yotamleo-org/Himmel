# shellcheck shell=bash

# shellcheck source=scripts/lib/result.sh
. "$HERE/../../lib/result.sh" || return 1

grep_matches() {
    local rc=0
    grep "$@" || rc=$?
    [ "$rc" -le 1 ] || return "$rc"
}

hold_file_count() {
    python3 -I - "$1" "$2" <<'PY'
import os
import subprocess
import sys

directory, needle = sys.argv[1:]
try:
    os.lstat(directory)
except FileNotFoundError:
    print(0)
else:
    result = subprocess.run(["grep", "-rlF", "--", needle, directory], stdout=subprocess.PIPE)
    if result.returncode not in (0, 1):
        print(f"cannot scan {directory}: grep returned {result.returncode}", file=sys.stderr)
        sys.exit(result.returncode if result.returncode > 0 else 128 - result.returncode)
    print(result.stdout.count(b"\n"))
PY
}

pass() { printf 'PASS: %s\n' "$1"; }

fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }

has() {
    case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac
}

lacks() {
    case "$2" in *"$3"*) fail "$1 (found '$3' in: $2)" ;; *) pass "$1" ;; esac
}

check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

seed() {
    local d="$3"; shift 3
    case "$d" in "$WORK"/*) printf '> **Writes:** %s\n' "$*" >> "$d" ;; esac
}

mk() {
    local tail='\n\nDoD\n- the row is green\n\nProof\n- a RED row that fails before the change\n'
    [ "${MK_BARE:-0}" = 1 ] && tail=''
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "x"\npriority: "%s"\nlabels: %s\nfixVersions: %s\nparent: null\nlinks:\n  blocks: []\n  blocked_by: %s\n  relates: []\n---\n\n# %s: %s\n\n## Description\n\n%s'"$tail"'\n' \
        "$1" "$2" "$3" "$4" "$5" "$6" "$1" "$7" "$8" > "$M/$1.md"
}

retype() {
    sed "s/^type: \"Task\"/type: \"$2\"/" "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

ago() {
    python3 -I -c 'import os, sys, time
t = time.time() - float(sys.argv[2]) * 3600
os.utime(sys.argv[1], (t, t))' "$1" "$2" || fail "could not backdate $1"
}

newmir() {
    M="$WORK/s-$1/HIMMEL"; mkdir -p "$M"
    printf 'v1.0.1\tfalse\t\nv1.0.2\tfalse\t\n' > "$WORK/s-$1/HIMMEL.versions.tsv"
}

runs() {
    local mir="$1" flag="$2"; shift 2
    HIMMEL_FLAG_STACKED_SERIES="$flag" NEXT_DISPATCH_MIRROR="$mir" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-s" bash "$SUT" "$@" 2>/dev/null
}

mkdoc() {
    {
        printf '# live\n'
        if [ "$2" -gt 0 ]; then
            printf '> **Series:**\n'
            local k=1
            while [ "$k" -le "$2" ]; do printf '> %d. HIMMEL-79%d branch=feat/x-s%d base=main completes-ticket=no\n' "$k" "$k" "$k"; k=$((k + 1)); done
        fi
        printf '> **Writes:** scripts/config-ui/app.js %s\n' "$3"
    } > "$1"
}

mkfleet() {
    local f="$1" first=1; shift
    printf '{"schema":1,"legs":[' > "$f"
    for p in "$@"; do [ "$first" = 1 ] || printf ',' >> "$f"; first=0; printf '{"doc":"%s","label":"%s"}' "${p#*:}" "${p%%:*}" >> "$f"; done
    printf ']}\n' >> "$f"
}

reparent() { sed "s/^parent: null/parent: \"$2\"/" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }

runcg() {
    runcg_with_cli "$WORK/cg-stub/index.js" "$@"
}

runcg_with_cli() {
    local cli="$1" mir="$2"; shift 2
    NEXT_DISPATCH_JIRA_CLI="$cli" NEXT_DISPATCH_MIRROR="$mir" NEXT_DISPATCH_GH_CMD="$WORK/gh" NEXT_DISPATCH_CLASSIFY_CMD="$WORK/classify-s" bash "$SUT" "$@" 2>/dev/null
}
