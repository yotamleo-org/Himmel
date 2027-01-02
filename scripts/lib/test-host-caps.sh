#!/usr/bin/env bash
# Tests for scripts/lib/host-caps.sh.
# Platform guard: POSIX bash 3.2+.
set -uo pipefail

LIB_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=host-caps.sh
# shellcheck disable=SC1091
. "$LIB_DIR/host-caps.sh"

FAILED=0
assert_rc() {
    local label="$1" expected="$2"; shift 2
    "$@"; local rc=$?
    if [ "$rc" -eq "$expected" ]; then
        echo "PASS $label"
    else
        echo "FAIL $label — expected rc=$expected, got rc=$rc"
        FAILED=$((FAILED + 1))
    fi
}
assert_eq() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 — expected '$2', got '$3'"; FAILED=$((FAILED + 1)); fi
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/host-caps-test.XXXXXX") || { echo "FAIL could not create temp dir"; exit 1; }
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
REAL_PATH="$PATH"
SCRATCH="$TMP/scratch"; mkdir -p "$SCRATCH"; export TMPDIR="$SCRATCH"

f="$TMP/f"; : > "$f"; chmod 640 "$f"
assert_rc "T1 modes stick" 0 host_modes_stick
assert_rc "T2 symlinks are real" 0 host_symlinks_real
if [ "$(id -u)" -eq 0 ]; then
    want_deny=1
else
    want_deny=0
fi
assert_rc "T3 read denial matches the uid" "$want_deny" host_can_deny_read
assert_rc "T4 write denial matches the uid" "$want_deny" host_can_deny_write
assert_eq "T5 host_mode_of reads the octal mode" "640" "$(host_mode_of "$f")"
assert_rc "T6 host_mode_of on a missing path fails" 1 host_mode_of "$TMP/absent"
assert_rc "T7 host_mode_of with no argument fails" 1 host_mode_of

assert_eq "T8 host_skip prints the one stdout SKIP line" \
    "SKIP no flock here" "$(host_skip no flock here)"

STUBS="$TMP/stubs-noop"; mkdir -p "$STUBS"
printf '#!/bin/sh\nexit 0\n' > "$STUBS/chmod"
# shellcheck disable=SC2016 # the stub's own $1/$2 must stay literal
printf '#!/bin/sh\n# ln -s copies its source\nshift\nexec cp -R "$1" "$2"\n' > "$STUBS/ln"
chmod +x "$STUBS/chmod" "$STUBS/ln"
hash -r
assert_eq "T9 the chmod stub is the one PATH resolves" "$STUBS/chmod" "$(PATH="$STUBS:$REAL_PATH" command -v chmod)"

PATH="$STUBS:$REAL_PATH"
assert_rc "T10 no-op chmod: modes do NOT stick" 1 host_modes_stick
assert_rc "T11 no-op chmod: read is NOT deniable" 1 host_can_deny_read
assert_rc "T12 no-op chmod: write is NOT deniable" 1 host_can_deny_write
assert_rc "T13 copying ln: symlinks are NOT real" 1 host_symlinks_real
PATH="$REAL_PATH"

MK="$TMP/stubs-mkdir"; mkdir -p "$MK"
cat > "$MK/mkdir" <<'STUB'
#!/bin/sh
# re-securing an existing dir with -m fails; everything else is the real mkdir
for last; do :; done
case " $* " in *" -m "*) [ -d "$last" ] && { echo "mkdir: cannot change permissions of '$last': Permission denied" >&2; exit 1; } ;; esac
exec "$REAL_MKDIR" "$@"
STUB
chmod +x "$MK/mkdir"
REAL_MKDIR=$(command -v mkdir); export REAL_MKDIR
PATH="$MK:$REAL_PATH"
assert_rc "T19 mkdir -m refused on an existing dir: modes do NOT stick" 1 host_modes_stick
assert_rc "T20 the same stub still lets plain mkdir + a real chmod work" 0 mkdir -p "$TMP/plain/x"
PATH="$REAL_PATH"

assert_rc "T21 a dir can be named with a newline" 0 host_newline_paths
NL="$TMP/stubs-nl"; mkdir -p "$NL"
cat > "$NL/mkdir" <<'STUB'
#!/bin/sh
for a; do case "$a" in *'
'*) echo "mkdir: cannot create directory: Invalid argument" >&2; exit 1 ;; esac; done
exec "$REAL_MKDIR" "$@"
STUB
chmod +x "$NL/mkdir"
PATH="$NL:$REAL_PATH"
assert_rc "T22 newline-refusing mkdir: newline paths are NOT nameable" 1 host_newline_paths
assert_rc "T23 the same stub still lets an ordinary mkdir work" 0 mkdir -p "$TMP/plain2/x"
PATH="$REAL_PATH"

BSD="$TMP/stubs-bsd"; mkdir -p "$BSD"
cat > "$BSD/stat" <<'STUB'
#!/bin/sh
[ "$1" = "-f" ] || { echo "stat: illegal option -- $1" >&2; exit 1; }
"$REAL_STAT" -c '%a' "$3" 2>/dev/null || exec "$REAL_STAT" -f '%Lp' "$3"
STUB
chmod +x "$BSD/stat"
REAL_STAT=$(command -v stat); export REAL_STAT
want_mode=$(host_mode_of "$f")
PATH="$BSD:$REAL_PATH"
assert_eq "T14 BSD stat: host_mode_of falls back to -f %Lp" "$want_mode" "$(host_mode_of "$f")"
assert_rc "T15 BSD stat: modes still stick" 0 host_modes_stick
PATH="$REAL_PATH"

assert_rc "T19 an isolated bash boots" 0 host_isolated_bash_boots
DEADBASH="$TMP/stubs-deadbash"; mkdir -p "$DEADBASH"
cat > "$DEADBASH/ln" <<'STUB'
#!/bin/sh
# usage: ln -s <src> <dest>: leave a "copy" of bash that cannot start
printf '#!/bin/sh\nexit 127\n' > "$3"
chmod +x "$3"
STUB
chmod +x "$DEADBASH/ln"
PATH="$DEADBASH:$REAL_PATH"
assert_rc "T20 a copied bash that cannot load its runtime: NOT bootable" 1 host_isolated_bash_boots
PATH="$REAL_PATH"

assert_rc "T16 no scratch dir: modes_stick reports incapable" 1 env TMPDIR="$TMP/no/such/dir" bash -c ". '$LIB_DIR/host-caps.sh'; host_modes_stick"
assert_rc "T17 no scratch dir: symlinks_real reports incapable" 1 env TMPDIR="$TMP/no/such/dir" bash -c ". '$LIB_DIR/host-caps.sh'; host_symlinks_real"
assert_rc "T21 no scratch dir: isolated_bash_boots reports incapable" 1 env TMPDIR="$TMP/no/such/dir" bash -c ". '$LIB_DIR/host-caps.sh'; host_isolated_bash_boots"
leftover=0
for p in "$SCRATCH"/*; do [ -e "$p" ] && leftover=$((leftover + 1)); done
assert_eq "T18 probes leave no scratch dir behind" "0" "$leftover"

if [ "$FAILED" -ne 0 ]; then echo "SOME FAILED ($FAILED)"; exit 1; fi
echo "ALL PASSED"
