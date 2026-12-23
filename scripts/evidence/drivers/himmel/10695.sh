#!/usr/bin/env bash
# evidence: The bypass daemon's go code is drawn from bounded /dev/urandom input, so go-code generation finishes with 6 characters of [A-Z2-9] even when SIGPIPE is ignored and tr reads its stdin to EOF, as BSD tr on macOS does.
# not-shown: a real macOS BSD tr run, which the Mac Mini suite run covers; this driver uses a stand-in tr that drains stdin to EOF
# mutate: scripts/station-ops/bypass-launchd.sh::code=$(head -c 1024 /dev/urandom
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src=scripts/station-ops/bypass-launchd.sh
[ -f "$src" ] || { echo "setup: $src absent"; exit 2; }
# shellcheck source=scripts/lib/portable-timeout.sh
. scripts/lib/portable-timeout.sh

w=$(mktemp -d "${TMPDIR:?}/ev-10695.XXXXXX") || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private stub dir
trap 'rm -rf "$w"' EXIT
cat > "$w/tr" <<'STUB'
#!/bin/bash
/usr/bin/tr "$@" 2>/dev/null
cat >/dev/null
STUB
chmod +x "$w/tr"

# shellcheck disable=SC2016 # the pattern is literal text
line=$(grep -F 'code=$(' "$src" | grep -F /dev/urandom | head -n 1)
[ -n "$line" ] || fail "no go-code generation line found in $src"
echo "  line: $line"
out=$(PATH="$w:$PATH" GEN_LINE="$line" timeout 8 /bin/bash -c "trap '' PIPE; eval \"\$GEN_LINE\"; printf '%s' \"\$code\"" 2>/dev/null) # gnu-ok: portable-timeout.sh above supplies a timeout on macOS
echo "  code: '$out'"
grep -qE '^[A-Z2-9]{6}$' <<<"$out" || fail "go-code generation hung or gave '$out' instead of 6 chars of [A-Z2-9] under ignored SIGPIPE"
echo "EVIDENCE-CLAIM holds"
