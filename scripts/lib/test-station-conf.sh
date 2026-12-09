#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016
# Promise: a Python reader that ignores himmel.conf, or caches a failed read, breaks here
# test-station-conf.sh - station_conf.station_value gives the shell's answer for a station key, env first.
# HOME and the config dir live under a temp dir; no real conf is read.
set -uo pipefail

W=$(cd "$(dirname "$0")/../.." && pwd) || exit 1
LIB="$W/scripts/lib"
KIT="$W/scripts/handover/chief-kit"

fails=0
pass() { echo "ok - $1"; }
fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails+1)); }
die() { echo "FAIL: $1" >&2; exit 1; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "got [$2] want [$3]"; fi; }

py="$(command -v python3)" || die "python3 required"
work=$(mktemp -d -t station-conf.XXXXXX) || die "mktemp"
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
unset HIMMEL_CONFIG_DIR HIMMEL_PROFILE HANDOVER_DIR LUNA_VAULT_PATH USER_SLUG HIMMEL_REPO BASH_ENV

owned="$work/owned-empty"; mkdir -p "$owned"
PYLIB="$LIB"

mkpy() {
  { printf 'import os, sys, time\nsys.path.append(sys.argv[1])\nfrom station_conf import station_value\n'; cat; } > "$work/$1.py"
}
run() {
  local p="$1" h="$2" f="$3"; shift 3
  ( cd "$work" && env -i PATH="$p" HOME="$h" "$@" "$py" -I "$work/$f.py" "$PYLIB" 2>"$work/err" )
}
stderr_lines() { grep -c "^station_conf: could not read $1 from himmel.conf (" "$work/err" 2>/dev/null; true; }
mkhome() { h="$work/$1"; mkdir -p "$h/.himmel"; }

mkpy one <<'EOF'
print(station_value('HANDOVER_DIR'))
EOF

mkhome home1
printf 'HANDOVER_DIR=/srv/conf   # note\nUSER_SLUG=op\n' > "$h/.himmel/himmel.conf"
eq "conf only: the shell's rules cut a trailing note" "$(run "$PATH" "$h" one)" "/srv/conf"
eq "env wins over the conf" "$(run "$PATH" "$h" one HANDOVER_DIR=/srv/env)" "/srv/env"
eq "an empty env value falls through to the conf" "$(run "$PATH" "$h" one HANDOVER_DIR=)" "/srv/conf"
mkhome home0
eq "neither set gives the empty string" "$(run "$PATH" "$h" one)" ""

stub="$work/stub"; mkdir -p "$stub"
cp "$LIB/station_conf.py" "$stub/station_conf.py" 2>/dev/null
stubload() { printf '%s\n' "$1" > "$stub/load-dotenv.sh"; }
counting='load_dotenv() { printf x >> "$STUB_LOG"; printf -v "$2" %s "${STUB_VALUE-}"; }'

mkpy stubenv <<'EOF'
print(station_value('HANDOVER_DIR'))
EOF
stubload "$counting"; : > "$work/log-env"
PYLIB="$stub"
eq "env wins without running the loader" "$(run "$PATH" "$work/home0" stubenv HANDOVER_DIR=/srv/env STUB_LOG="$work/log-env" STUB_VALUE=v)" "/srv/env"
eq "env wins: the counting loader was never called" "$(wc -c < "$work/log-env" | tr -d ' ')" "0"

mkpy cache <<'EOF'
a = station_value('HANDOVER_DIR')
os.environ['STUB_VALUE'] = 'changed'
b = station_value('HANDOVER_DIR')
print(repr(a), repr(b))
EOF
: > "$work/log-nonempty"
eq "cache: a non-empty answer comes back unchanged" "$(run "$PATH" "$work/home0" cache STUB_LOG="$work/log-nonempty" STUB_VALUE=v)" "'v' 'v'"
eq "cache: one loader call for two reads" "$(wc -c < "$work/log-nonempty" | tr -d ' ')" "1"
: > "$work/log-empty"
eq "cache: an empty zero-exit answer is cached too" "$(run "$PATH" "$work/home0" cache STUB_LOG="$work/log-empty" STUB_VALUE=)" "'' ''"
eq "cache: one loader call for an empty answer" "$(wc -c < "$work/log-empty" | tr -d ' ')" "1"
PYLIB="$LIB"
mkpy confedit <<'EOF'
a = station_value('HANDOVER_DIR')
open(os.environ['CONF_PATH'], 'w').write('HANDOVER_DIR=/srv/new\n')
b = station_value('HANDOVER_DIR')
print(a, b)
EOF
mkhome home2
printf 'HANDOVER_DIR=/srv/old\n' > "$h/.himmel/himmel.conf"
eq "cache: a conf edit in the same process is not seen" "$(run "$PATH" "$h" confedit CONF_PATH="$h/.himmel/himmel.conf")" "/srv/old /srv/old"

mkpy twice <<'EOF'
a = station_value('HANDOVER_DIR')
b = station_value('HANDOVER_DIR')
print(repr(a), repr(b))
EOF
mkhome homef
printf 'HANDOVER_DIR=/srv/conf\n' > "$h/.himmel/himmel.conf"
eq "failure: a PATH without bash gives ''" "$(run "$owned" "$h" twice)" "'' ''"
eq "failure: a PATH without bash writes the line on each call (not cached)" "$(stderr_lines HANDOVER_DIR)" "2"
nonexec="$work/nonexec"; mkdir -p "$nonexec"; printf '#!/bin/sh\nexit 0\n' > "$nonexec/bash"; chmod 644 "$nonexec/bash"
eq "failure: a bash that is not executable gives ''" "$(run "$nonexec" "$h" twice)" "'' ''"
eq "failure: a bash that is not executable writes the line on each call" "$(stderr_lines HANDOVER_DIR)" "2"
PYLIB="$stub"
stubload 'exit 1'
eq "failure: a loader whose source exits 1 gives ''" "$(run "$PATH" "$h" twice)" "'' ''"
eq "failure: a loader whose source exits 1 writes the line on each call" "$(stderr_lines HANDOVER_DIR)" "2"
PYLIB="$LIB"
mkpy retry_path <<'EOF'
a = station_value('HANDOVER_DIR')
os.environ['PATH'] = os.environ['GOODPATH']
b = station_value('HANDOVER_DIR')
print(repr(a), repr(b))
EOF
eq "failure: a failed read is retried, and the retry answers" "$(run "$owned" "$h" retry_path GOODPATH="$PATH")" "'' '/srv/conf'"
PYLIB="$stub"
mkpy retry_src <<'EOF'
a = station_value('HANDOVER_DIR')
open(os.path.join(sys.argv[1], 'load-dotenv.sh'), 'w').write('load_dotenv() { printf -v "$2" %s fixed; }\n')
b = station_value('HANDOVER_DIR')
print(repr(a), repr(b))
EOF
stubload 'exit 1'
eq "failure: a loader that starts working is read on the next call" "$(run "$PATH" "$h" retry_src)" "'' 'fixed'"
PYLIB="$LIB"
run "$owned" "$h" one >/dev/null
eq "failure: the stderr line names the key and the reason" "$(sed -n 1p "$work/err" | sed 's/(.*)/(R)/')" "station_conf: could not read HANDOVER_DIR from himmel.conf (R)"

mkpy bytes <<'EOF'
print(station_value('HANDOVER_DIR').encode('utf-8', 'surrogateescape').hex())
EOF
mkhome homeb
printf 'HANDOVER_DIR=/srv/\377x\n' > "$h/.himmel/himmel.conf"
eq "bytes: a value with byte 0xff comes back unchanged" "$(run "$PATH" "$h" bytes)" "2f7372762fff78"

mkpy keys_dir <<'EOF'
os.environ['HIMMEL_CONFIG_DIR'] = os.environ['CD_A']
a = station_value('HANDOVER_DIR')
os.environ['HIMMEL_CONFIG_DIR'] = os.environ['CD_B']
b = station_value('HANDOVER_DIR')
print(a, b)
EOF
mkdir -p "$work/cdA" "$work/cdB"
printf 'HANDOVER_DIR=/srv/a\n' > "$work/cdA/himmel.conf"
printf 'HANDOVER_DIR=/srv/b\n' > "$work/cdB/himmel.conf"
eq "keys: a change of HIMMEL_CONFIG_DIR gives the new answer" "$(run "$PATH" "$work/home0" keys_dir CD_A="$work/cdA" CD_B="$work/cdB")" "/srv/a /srv/b"
mkpy keys_rel <<'EOF'
os.chdir(os.environ['DIR_1'])
a = station_value('HANDOVER_DIR')
os.chdir(os.environ['DIR_2'])
b = station_value('HANDOVER_DIR')
print(a, b)
EOF
mkdir -p "$work/rel1/cfg" "$work/rel2/cfg"
printf 'HANDOVER_DIR=/srv/r1\n' > "$work/rel1/cfg/himmel.conf"
printf 'HANDOVER_DIR=/srv/r2\n' > "$work/rel2/cfg/himmel.conf"
eq "keys: a relative HIMMEL_CONFIG_DIR follows the working directory" "$(run "$PATH" "$work/home0" keys_rel HIMMEL_CONFIG_DIR=cfg DIR_1="$work/rel1" DIR_2="$work/rel2")" "/srv/r1 /srv/r2"
mkpy keys_rel2 <<'EOF'
os.chdir(os.environ['DIR_1'])
a = station_value('HANDOVER_DIR')
os.environ['HIMMEL_CONFIG_DIR'] = os.path.join(os.environ['DIR_1'], 'cfg')
b = station_value('HANDOVER_DIR')
print(a, b)
EOF
eq "keys: one directory spelled relative, then absolute, reads the same value" "$(run "$PATH" "$work/home0" keys_rel2 HIMMEL_CONFIG_DIR=cfg DIR_1="$work/rel1")" "/srv/r1 /srv/r1"
mkpy keys_profile <<'EOF'
os.environ['HIMMEL_PROFILE'] = 'a'
a = station_value('HANDOVER_DIR')
os.environ['HIMMEL_PROFILE'] = 'b'
b = station_value('HANDOVER_DIR')
print(a, b)
EOF
mkhome homep; mkdir -p "$work/pconf/profiles"
printf 'HANDOVER_DIR=/srv/conf\n' > "$work/pconf/DEFAULT.conf"
printf 'HANDOVER_DIR=/srv/pa\n' > "$work/pconf/profiles/a.conf"
printf 'HANDOVER_DIR=/srv/pb\n' > "$work/pconf/profiles/b.conf"
ln -s "$work/pconf/DEFAULT.conf" "$h/.himmel/himmel.conf"
eq "keys: a change of HIMMEL_PROFILE gives the new answer" "$(run "$PATH" "$h" keys_profile)" "/srv/pa /srv/pb"
mkpy keys_home <<'EOF'
os.environ['HOME'] = os.environ['HOME_A']
a = station_value('HANDOVER_DIR')
os.environ['HOME'] = os.environ['HOME_B']
b = station_value('HANDOVER_DIR')
print(a, b)
EOF
mkhome homeA; printf 'HANDOVER_DIR=/srv/ha\n' > "$h/.himmel/himmel.conf"
mkhome homeB; printf 'HANDOVER_DIR=/srv/hb\n' > "$h/.himmel/himmel.conf"
eq "keys: a change of HOME gives the new answer" "$(run "$PATH" "$work/home0" keys_home HOME_A="$work/homeA" HOME_B="$work/homeB")" "/srv/ha /srv/hb"

mkpy timeout <<'EOF'
t = time.time()
v = station_value('HANDOVER_DIR', timeout=1)
print(repr(v), time.time() - t < 3)
EOF
PYLIB="$stub"
stubload 'load_dotenv() { exec sleep 5; }'
eq "timeout: a loader that sleeps past timeout=1 gives '' within 3 s" "$(run "$PATH" "$work/home0" timeout)" "'' True"
eq "timeout: the stderr line is written" "$(stderr_lines HANDOVER_DIR)" "1"
PYLIB="$LIB"

delegates() { grep -q 'station_value' "$1" && ! grep -qF 'himmel.conf' "$1"; }
for r in "$KIT/gen-briefs.py" "$KIT/gen-judge-brief.py" "$W/scripts/eval/friction/friction.py" \
         "$W/scripts/eval/worker-digest/worker_ledger.py" "$W/scripts/luna/clip-relevance-collect.py"; do
  if delegates "$r"; then pass "readers-delegate: $(basename "$r") names station_value and parses no conf"; else fail "readers-delegate: $(basename "$r")"; fi
done
printf 'from station_conf import station_value\nopen(os.path.expanduser("~/.himmel/himmel.conf"))\n' > "$work/fixture-reader.py"
if delegates "$work/fixture-reader.py"; then fail "readers-delegate: negative control passed a reader that names the conf"; else pass "readers-delegate: negative control, a reader that names the conf fails the row"; fi

anchors=("$KIT/holds.py" "$W/scripts/luna/enrich-chat-notes.py" "$W/marketplace/plugins/obsidian-triage/tools/second-opinion.py")
for a in "${anchors[@]}"; do
  if grep -qE 'station_conf|station_value' "$a"; then fail "trust-anchors: $(basename "$a") names the helper"; else pass "trust-anchors: $(basename "$a") names no helper"; fi
done
mkhome homeT
mkdir -p "$work/t-vault" "$work/t-root" "$work/t-repo"
printf 'HANDOVER_DIR=%s\nLUNA_VAULT_PATH=%s\nHIMMEL_REPO=%s\n' "$work/t-root" "$work/t-vault" "$work/t-repo" > "$h/.himmel/himmel.conf"
cat > "$work/anchors.py" <<'EOF'
import importlib.util, os, sys
from pathlib import Path
w = sys.argv[1]
def load(name, rel):
    s = importlib.util.spec_from_file_location(name, os.path.join(w, rel))
    m = importlib.util.module_from_spec(s); s.loader.exec_module(m); return m
holds = load('holds_anchor', 'scripts/handover/chief-kit/holds.py')
enrich = load('enrich_anchor', 'scripts/luna/enrich-chat-notes.py')
second = load('second_anchor', 'marketplace/plugins/obsidian-triage/tools/second-opinion.py')
root = holds.handover_root()
print('holds', 'conf-root' if root == os.environ['T_ROOT'] else 'ok')
print('enrich', 'luna-personal' if enrich.classify_vault(Path(os.environ['T_VAULT']))[0] == 'luna-personal' else 'ok')
dp = second.dispatch_path()
print('second', 'conf-repo' if dp and dp.startswith(os.environ['T_REPO']) else 'ok')
EOF
got=$( cd "$work" && env -i PATH="$PATH" HOME="$h" T_ROOT="$work/t-root" T_VAULT="$work/t-vault" T_REPO="$work/t-repo" "$py" -I "$work/anchors.py" "$W" 2>&1 )
eq "trust-anchors: with the keys only in the conf, none of the three reads it" "$got" $'holds ok\nenrich ok\nsecond ok'

echo
[ "$fails" -eq 0 ] && echo "all ok" || { echo "$fails check(s) failed"; exit 1; }
