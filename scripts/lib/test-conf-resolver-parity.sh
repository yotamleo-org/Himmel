#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-conf-resolver-parity.sh - given scopes, slice S3: the shell reader (load_dotenv --no-env) and
# the config UI's reader (conf-layers.ts, through behaviour-config.js) give the same answer for the
# same himmel.conf layers. HOME and the config dir live under a temp dir.
set -uo pipefail

W=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
LD="$W/scripts/lib/load-dotenv.sh"
CL="$W/scripts/config-ui/conf-layers.ts"

fails=0
pass() { echo "ok - $1"; }
fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails+1)); }
die() { echo "FAIL: $1" >&2; exit 1; }
command -v bun >/dev/null 2>&1 || die "bun required"

work=$(mktemp -d -t conf-parity.XXXXXX) || die "mktemp"
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
unset HIMMEL_CONFIG_DIR HIMMEL_PROFILE
KEYS="HIMMEL_REPO LUNA_VAULT_PATH HANDOVER_DIR USER_SLUG TRACKER HIMMEL_INITIATIVE JIRA_BASE_URL"

shell_answer() {
  local h="$1"; shift
  # shellcheck disable=SC2016,SC2086 # expanded by the inner bash; KEYS is one word per key
  ( cd "$work" && env -i PATH="$PATH" HOME="$h" "$@" bash -c '. "$1"; shift; load_dotenv --no-env "$@"; for k in "$@"; do [ -n "${!k:-}" ] && printf "%s=%s\n" "$k" "${!k}"; done' _ "$LD" $KEYS ) 2>/dev/null | sort
}
js_answer() {
  local h="$1"; shift
  # shellcheck disable=SC2016 # a JS program, not shell
  ( cd "$work" && env -i PATH="$PATH" HOME="$h" "$@" bun -e '
    const { readConfLayers } = await import(process.argv[1]);
    const got = readConfLayers(process.env);
    for (const k of process.argv[2].split(" ")) if (got[k]) console.log(`${k}=${got[k]}`);' "$CL" "$KEYS" ) 2>&1 | sort
}
same() {
  local label="$1" h="$2"; shift 2
  local s j
  s=$(shell_answer "$h" "$@"); j=$(js_answer "$h" "$@")
  if [ -n "$s" ] && [ "$s" = "$j" ]; then pass "$label"; else fail "$label" "shell [$s] js [$j]"; fi
}

BC="$W/scripts/himmelctl/lib/behaviour-config.js"
same_any() {
  local label="$1" h="$2"; shift 2
  local s j
  s=$(shell_answer "$h" "$@"); j=$(js_answer "$h" "$@")
  if [ "$s" = "$j" ]; then pass "$label"; else fail "$label" "shell [$s] js [$j]"; fi
}
differ() {
  local label="$1" h="$2" want_s="$3" want_j="$4"; shift 4
  local s j
  s=$(shell_answer "$h" "$@"); j=$(js_answer "$h" "$@")
  if [ "$s" = "$want_s" ] && [ "$j" = "$want_j" ]; then pass "$label"; else fail "$label" "shell [$s] want [$want_s]; js [$j] want [$want_j]"; fi
}
js_only() {
  local label="$1" h="$2" prog="$3" want="$4"; shift 4
  local got
  got=$( cd "$work" && env -i PATH="$PATH" HOME="$h" "$@" bun -e "$prog" "$BC" 2>"$work/js.err" ) || got="exit $?: $got"
  if [ "$got" = "$want" ]; then pass "$label"; else fail "$label" "got [$got] want [$want] stderr [$(cat "$work/js.err")]"; fi
}

py_answer() {
  local h="$1"; shift
  # shellcheck disable=SC2016 # a Python program, not shell
  ( cd "$work" && env -i PATH="$PATH" HOME="$h" "$@" python3 -I -c '
import sys
sys.path.append(sys.argv[1])
from station_conf import station_value
for k in sys.argv[2].split():
    v = station_value(k)
    if v:
        print("%s=%s" % (k, v))' "$W/scripts/lib" "${KEYS/ TRACKER/}" || echo PYTHON-FAILED ) 2>/dev/null | sort
}
shell_nonproject() { shell_answer "$@" | grep -v '^TRACKER='; }
py_same() {
  local label="$1" h="$2"; shift 2
  local s p
  s=$(shell_nonproject "$h" "$@"); p=$(py_answer "$h" "$@")
  if [ -n "$s" ] && [ "$s" = "$p" ]; then pass "$label"; else fail "$label" "shell [$s] python [$p]"; fi
}
py_same_any() {
  local label="$1" h="$2"; shift 2
  local s p
  s=$(shell_nonproject "$h" "$@"); p=$(py_answer "$h" "$@")
  if [ "$s" = "$p" ]; then pass "$label"; else fail "$label" "shell [$s] python [$p]"; fi
}

h1="$work/h1"; mkdir -p "$h1/.himmel"
printf 'HIMMEL_REPO=/srv/himmel\nLUNA_VAULT_PATH=/srv/vault\nHANDOVER_DIR=/srv/vault/handovers\nUSER_SLUG=op\nTRACKER=jira\n' > "$h1/.himmel/himmel.conf"
same "himmel.conf alone" "$h1"

h2="$work/h2"; mkdir -p "$h2/.himmel"
printf 'HANDOVER_DIR=/srv/a\nUSER_SLUG=op\nHIMMEL_INITIATIVE=execute,pr\n' > "$h2/.himmel/himmel.conf"
printf 'HANDOVER_DIR=/srv/local\nUSER_SLUG=\n' > "$h2/.himmel/himmel.conf.local"
same "himmel.conf.local wins, and its empty value falls through to himmel.conf" "$h2"

h4="$work/h4"; mkdir -p "$h4/.himmel" "$work/vault-conf/profiles"
printf 'JIRA_BASE_URL=https://default.example.invalid\nHANDOVER_DIR=/srv/p\n' > "$work/vault-conf/DEFAULT.conf"
printf 'JIRA_BASE_URL=https://profile.example.invalid\n' > "$work/vault-conf/profiles/st.conf"
ln -s "$work/vault-conf/DEFAULT.conf" "$h4/.himmel/himmel.conf"
printf 'HIMMEL_PROFILE=st\n' > "$h4/.himmel/himmel.conf.local"
same "a station profile sets JIRA_BASE_URL for both readers" "$h4"

h5="$work/h5"; mkdir -p "$h5/.himmel"
printf '# a comment\nUSER_SLUG=op\n  HANDOVER_DIR = /srv/spaced  \n' > "$h5/.himmel/himmel.conf"
same "a comment line and spaces round a key and value read the same" "$h5"

mkhome() { h="$work/$1"; mkdir -p "$h/.himmel"; }
profile_home() {
  mkhome "$1"; mkdir -p "$work/$1-conf/profiles"
  ln -s "$work/$1-conf/DEFAULT.conf" "$h/.himmel/himmel.conf"
}

mkhome r1
printf 'HANDOVER_DIR=/srv/a   # note\n' > "$h/.himmel/himmel.conf"
differ "row 1: a trailing # note is cut (F2 does not apply)" "$h" 'HANDOVER_DIR=/srv/a' 'HANDOVER_DIR=/srv/a'
py_same "row 1: a trailing # note is cut (F2 does not apply) (python)" "$h"

profile_home r2
printf 'USER_SLUG=def\nHANDOVER_DIR=/srv/def\n' > "$work/r2-conf/DEFAULT.conf"
printf 'USER_SLUG=prof\nHANDOVER_DIR=/srv/prof\n' > "$work/r2-conf/profiles/st.conf"
printf 'HIMMEL_PROFILE=st\n' > "$h/.himmel/himmel.conf.local"
differ "row 2: a station profile sets the non-JIRA keys USER_SLUG and HANDOVER_DIR" "$h" $'HANDOVER_DIR=/srv/prof\nUSER_SLUG=prof' $'HANDOVER_DIR=/srv/prof\nUSER_SLUG=prof'
py_same "row 2: a station profile sets the non-JIRA keys USER_SLUG and HANDOVER_DIR (python)" "$h"

mkhome r3a
printf 'HANDOVER_DIR=/srv/first\nHANDOVER_DIR=/srv/second\n' > "$h/.himmel/himmel.conf"
differ "row 3: the first occurrence of a key wins" "$h" 'HANDOVER_DIR=/srv/first' 'HANDOVER_DIR=/srv/first'
py_same "row 3: the first occurrence of a key wins (python)" "$h"
mkhome r3b
printf 'HANDOVER_DIR=\nHANDOVER_DIR=/srv/late\n' > "$h/.himmel/himmel.conf.local"
printf 'HANDOVER_DIR=/srv/conf\n' > "$h/.himmel/himmel.conf"
differ "row 3: an empty first occurrence blocks a later duplicate in the same file" "$h" 'HANDOVER_DIR=/srv/conf' 'HANDOVER_DIR=/srv/conf'
py_same "row 3: an empty first occurrence blocks a later duplicate in the same file (python)" "$h"

mkhome r4
printf 'HANDOVER_DIR=/srv/x#y\n' > "$h/.himmel/himmel.conf"
differ "row 4: a # with no blank before it is kept" "$h" 'HANDOVER_DIR=/srv/x#y' 'HANDOVER_DIR=/srv/x#y'
py_same "row 4: a # with no blank before it is kept (python)" "$h"

mkhome r5a
printf 'HANDOVER_DIR= #x\n' > "$h/.himmel/himmel.conf.local"
printf 'HANDOVER_DIR=/srv/next\n' > "$h/.himmel/himmel.conf"
differ "row 5: a value that is only a comment reads as empty and falls through" "$h" 'HANDOVER_DIR=/srv/next' 'HANDOVER_DIR=/srv/next'
py_same "row 5: a value that is only a comment reads as empty and falls through (python)" "$h"
mkhome r5b
printf 'HANDOVER_DIR= #x\n' > "$h/.himmel/himmel.conf"
same_any "row 5: a value that is only a comment is empty when no layer follows" "$h"
py_same_any "row 5: a value that is only a comment is empty when no layer follows (python)" "$h"

mkhome r6
printf 'HANDOVER_DIR="/srv/a # b"\n' > "$h/.himmel/himmel.conf"
differ "row 6 (expected difference, F2): a quoted value keeps its pair in the shell, loses it in JS" "$h" 'HANDOVER_DIR="/srv/a # b"' 'HANDOVER_DIR=/srv/a # b'
py_same "row 6 (expected difference, F2): a quoted value keeps its pair in the shell, loses it in JS (python)" "$h"

mkhome r7a
printf 'USER_SLUG=op\r\nHANDOVER_DIR=/srv/crlf\r\n' > "$h/.himmel/himmel.conf"
differ "row 7: CRLF line endings" "$h" $'HANDOVER_DIR=/srv/crlf\nUSER_SLUG=op' $'HANDOVER_DIR=/srv/crlf\nUSER_SLUG=op'
py_same "row 7: CRLF line endings (python)" "$h"
mkhome r7b
printf '  USER_SLUG   =op\n\tHANDOVER_DIR\t=\t/srv/pad\n' > "$h/.himmel/himmel.conf"
differ "row 7: a key padded with blanks" "$h" $'HANDOVER_DIR=/srv/pad\nUSER_SLUG=op' $'HANDOVER_DIR=/srv/pad\nUSER_SLUG=op'
py_same "row 7: a key padded with blanks (python)" "$h"

for bad in 'st x' '.st' '"st"'; do
  slug=$(printf '%s' "$bad" | tr -c 'A-Za-z0-9' '_')
  profile_home "r8$slug"
  printf 'HANDOVER_DIR=/srv/conf\n' > "$work/r8$slug-conf/DEFAULT.conf"
  printf 'HANDOVER_DIR=/srv/prof\n' > "$work/r8$slug-conf/profiles/st.conf"
  printf 'HANDOVER_DIR=/srv/prof\n' > "$work/r8$slug-conf/profiles/.st.conf"
  printf 'HANDOVER_DIR=/srv/prof\n' > "$work/r8$slug-conf/profiles/st x.conf"
  printf 'HIMMEL_PROFILE=%s\n' "$bad" > "$h/.himmel/himmel.conf.local"
  differ "row 8: HIMMEL_PROFILE=$bad gives no profile layer" "$h" 'HANDOVER_DIR=/srv/conf' 'HANDOVER_DIR=/srv/conf'
  py_same "row 8: HIMMEL_PROFILE=$bad gives no profile layer (python)" "$h"
done
profile_home r8env
printf 'HANDOVER_DIR=/srv/conf\n' > "$work/r8env-conf/DEFAULT.conf"
printf 'HANDOVER_DIR=/srv/pa\n' > "$work/r8env-conf/profiles/a.conf"
printf 'HANDOVER_DIR=/srv/pb\n' > "$work/r8env-conf/profiles/b.conf"
printf 'HIMMEL_PROFILE=b\n' > "$h/.himmel/himmel.conf.local"
differ "row 8: an env HIMMEL_PROFILE wins over the one in himmel.conf.local" "$h" 'HANDOVER_DIR=/srv/pa' 'HANDOVER_DIR=/srv/pa' HIMMEL_PROFILE=a
py_same "row 8: an env HIMMEL_PROFILE wins over the one in himmel.conf.local (python)" "$h" HIMMEL_PROFILE=a

mkhome r9a
mkdir -p "$work/r9a-conf/profiles"
printf 'HANDOVER_DIR=/srv/conf\n' > "$work/r9a-conf/DEFAULT.conf"
printf 'HANDOVER_DIR=/srv/prof\n' > "$work/r9a-conf/profiles/st.conf"
ln -s ../../r9a-conf/DEFAULT.conf "$h/.himmel/himmel.conf"
printf 'HIMMEL_PROFILE=st\n' > "$h/.himmel/himmel.conf.local"
differ "row 9: a relative link target finds the profile beside it" "$h" 'HANDOVER_DIR=/srv/prof' 'HANDOVER_DIR=/srv/prof'
py_same "row 9: a relative link target finds the profile beside it (python)" "$h"
mkhome r9b
mkdir -p "$h/.himmel/profiles"
printf 'HANDOVER_DIR=/srv/conf\n' > "$h/.himmel/himmel.conf"
printf 'HANDOVER_DIR=/srv/prof\n' > "$h/.himmel/profiles/st.conf"
printf 'HIMMEL_PROFILE=st\n' > "$h/.himmel/himmel.conf.local"
differ "row 9: a himmel.conf that is no link has no profile layer" "$h" 'HANDOVER_DIR=/srv/conf' 'HANDOVER_DIR=/srv/conf'
py_same "row 9: a himmel.conf that is no link has no profile layer (python)" "$h"

mkhome r10
mkdir -p "$work/cd10"
printf 'HANDOVER_DIR=/srv/home\n' > "$h/.himmel/himmel.conf"
printf 'HANDOVER_DIR=/srv/cd\n' > "$work/cd10/himmel.conf"
differ "row 10: HIMMEL_CONFIG_DIR names the directory both readers use" "$h" 'HANDOVER_DIR=/srv/cd' 'HANDOVER_DIR=/srv/cd' HIMMEL_CONFIG_DIR="$work/cd10"
py_same "row 10: HIMMEL_CONFIG_DIR names the directory both readers use (python)" "$h" HIMMEL_CONFIG_DIR="$work/cd10"

mkhome r11a
printf 'LUNA_VAULT_PATH="/srv/q v"\n' > "$h/.himmel/himmel.conf"
differ "row 11 (expected difference, F2): a quoted value with a blank" "$h" 'LUNA_VAULT_PATH="/srv/q v"' 'LUNA_VAULT_PATH=/srv/q v'
py_same "row 11 (expected difference, F2): a quoted value with a blank (python)" "$h"
mkhome r11b
printf 'HANDOVER_DIR=""\nUSER_SLUG='"''"'\n' > "$h/.himmel/himmel.conf.local"
printf 'HANDOVER_DIR=/srv/c\nUSER_SLUG=u\n' > "$h/.himmel/himmel.conf"
differ "row 11 (expected difference, F2): an empty quote pair stops the shell at the local file, JS falls through" "$h" $'HANDOVER_DIR=""\nUSER_SLUG='"''" $'HANDOVER_DIR=/srv/c\nUSER_SLUG=u'
py_same "row 11 (expected difference, F2): an empty quote pair stops the shell at the local file, JS falls through (python)" "$h"

mkhome r12a
printf 'HANDOVER_DIR="/a\\" # b"\n' > "$h/.himmel/himmel.conf"
differ "row 12 (expected difference, F2): an escaped quote does not close the double quote" "$h" 'HANDOVER_DIR="/a\" # b"' 'HANDOVER_DIR=/a\" # b'
py_same "row 12 (expected difference, F2): an escaped quote does not close the double quote (python)" "$h"
mkhome r12b
printf "HANDOVER_DIR='/a\\\\' # b'\n" > "$h/.himmel/himmel.conf"
differ "row 12 (expected difference, F2): a backslash is plain inside single quotes" "$h" "HANDOVER_DIR='/a\\'" $'HANDOVER_DIR=/a\\'
py_same "row 12 (expected difference, F2): a backslash is plain inside single quotes (python)" "$h"
mkhome r12c
printf 'HANDOVER_DIR=/a "b # c"\n' > "$h/.himmel/himmel.conf"
differ "row 12: a quote after the first character is not tracked" "$h" 'HANDOVER_DIR=/a "b' 'HANDOVER_DIR=/a "b'
py_same "row 12: a quote after the first character is not tracked (python)" "$h"
mkhome r12d
printf 'HANDOVER_DIR="/a # x\n' > "$h/.himmel/himmel.conf"
differ "row 12: an unterminated quote runs to the end of the line" "$h" 'HANDOVER_DIR="/a # x' 'HANDOVER_DIR="/a # x'
py_same "row 12: an unterminated quote runs to the end of the line (python)" "$h"

mkdir -p "$work/r13a"
same_any "row 13: a missing conf directory gives no answer" "$work/r13a"
py_same_any "row 13: a missing conf directory gives no answer (python)" "$work/r13a"
mkhome r13b
ln -s /nonexistent-12272/himmel.conf "$h/.himmel/himmel.conf"
same_any "row 13: a dangling himmel.conf link gives no answer" "$h"
py_same_any "row 13: a dangling himmel.conf link gives no answer (python)" "$h"
mkhome r13c
printf 'HANDOVER_DIR=/srv/local\n' > "$h/.himmel/himmel.conf.local"
printf 'HANDOVER_DIR=/srv/next\n' > "$h/.himmel/himmel.conf"
chmod 000 "$h/.himmel/himmel.conf.local"
if [ "$(id -u)" -eq 0 ]; then
  pass "row 13: an unreadable himmel.conf.local falls through - skipped (root)"
else
  differ "row 13: an unreadable himmel.conf.local falls through" "$h" 'HANDOVER_DIR=/srv/next' 'HANDOVER_DIR=/srv/next'
  py_same "row 13: an unreadable himmel.conf.local falls through (python)" "$h"
  js_only "row 13: writeTarget returns an unreadable himmel.conf.local" "$h" \
    'const b = require(process.argv[1]); console.log(b.writeTarget("HANDOVER_DIR"))' "$h/.himmel/himmel.conf.local"
fi
chmod 600 "$h/.himmel/himmel.conf.local"
mkhome r13d
printf 'HANDOVER_DIR=/srv/next\n' > "$h/.himmel/himmel.conf"
js_only "row 13: writeTarget returns himmel.conf when himmel.conf.local is missing" "$h" \
  'const b = require(process.argv[1]); console.log(b.writeTarget("HANDOVER_DIR"))' "$h/.himmel/himmel.conf"
mkhome r13e
ln -s /nonexistent-12272/local "$h/.himmel/himmel.conf.local"
js_only "row 13: writeTarget returns himmel.conf when himmel.conf.local is a dangling link" "$h" \
  'const b = require(process.argv[1]); console.log(b.writeTarget("HANDOVER_DIR"))' "$h/.himmel/himmel.conf"

profile_home r14
printf 'USER_SLUG=def\n' > "$work/r14-conf/DEFAULT.conf"
printf 'USER_SLUG=prof\n' > "$work/r14-conf/profiles/st.conf"
printf 'HIMMEL_PROFILE=st\n' > "$h/.himmel/himmel.conf.local"
js_only "row 14: layersSetting lists the profile file for a non-JIRA key" "$h" \
  'const b = require(process.argv[1]); console.log(b.layersSetting("USER_SLUG", null, { home: process.env.HOME, env: process.env }).join(","))' \
  "$work/r14-conf/profiles/st.conf,$h/.himmel/himmel.conf"

mkhome r15a
printf 'USER_SLUG=a\nUSER_SLUG=b # n\n' > "$h/.himmel/himmel.conf.local"
js_only "row 15: writeTarget returns himmel.conf.local when its first USER_SLUG is set" "$h" \
  'const b = require(process.argv[1]); console.log(b.writeTarget("USER_SLUG"))' "$h/.himmel/himmel.conf.local"
mkhome r15b
printf 'USER_SLUG=\nUSER_SLUG=b\n' > "$h/.himmel/himmel.conf.local"
js_only "row 15: an empty first USER_SLUG makes writeTarget return himmel.conf" "$h" \
  'const b = require(process.argv[1]); console.log(b.writeTarget("USER_SLUG"))' "$h/.himmel/himmel.conf"
mkhome r15c
printf 'USER_SLUG=c\n' > "$h/.himmel/himmel.conf"
js_only "row 15: with no profile and no local key, writeTarget returns himmel.conf" "$h" \
  'const b = require(process.argv[1]); console.log(b.writeTarget("USER_SLUG"))' "$h/.himmel/himmel.conf"

profile_home r16
printf 'USER_SLUG=def\n' > "$work/r16-conf/DEFAULT.conf"
printf 'USER_SLUG=p\n' > "$work/r16-conf/profiles/st.conf"
printf 'HIMMEL_PROFILE=st\n' > "$h/.himmel/himmel.conf.local"
js_only "row 16: a UI write goes to himmel.conf.local, which wins over the profile, and reads back" "$h" \
  'const b = require(process.argv[1]); const t = b.writeTarget("USER_SLUG"); console.log(t); b.upsertConfEntries(t, [["USER_SLUG", "w"]]); console.log(b.readConfigVar("USER_SLUG", null, { home: process.env.HOME, env: process.env }).value)' \
  "$h/.himmel/himmel.conf.local"$'\n'w
differ "row 16: the shell reads the written value too" "$h" 'USER_SLUG=w' 'USER_SLUG=w'

mkhome r17
printf 'HANDOVER_DIR =/old\n' > "$h/.himmel/himmel.conf.local"
js_only "row 17: a UI write replaces a padded key and reads back" "$h" \
  'const b = require(process.argv[1]); b.upsertConfEntries(process.env.HOME + "/.himmel/himmel.conf.local", [["HANDOVER_DIR", "/new"]]); console.log(b.readConfigVar("HANDOVER_DIR", null, { home: process.env.HOME, env: process.env }).value)' \
  '/new'
differ "row 17: the shell reads the replaced value too" "$h" 'HANDOVER_DIR=/new' 'HANDOVER_DIR=/new'

echo
[ "$fails" -eq 0 ] && echo "all ok" || { echo "$fails check(s) failed"; exit 1; }
