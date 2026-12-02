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

work=$(mktemp -d "${TMPDIR:-/tmp}/conf-parity.XXXXXX") || die "mktemp"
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

h1="$work/h1"; mkdir -p "$h1/.himmel"
printf 'HIMMEL_REPO=/srv/himmel\nLUNA_VAULT_PATH=/srv/vault\nHANDOVER_DIR=/srv/vault/handovers\nUSER_SLUG=op\nTRACKER=jira\n' > "$h1/.himmel/himmel.conf"
same "himmel.conf alone" "$h1"

h2="$work/h2"; mkdir -p "$h2/.himmel"
printf 'HANDOVER_DIR=/srv/a\nUSER_SLUG=op\nHIMMEL_INITIATIVE=execute,pr\n' > "$h2/.himmel/himmel.conf"
printf 'HANDOVER_DIR=/srv/local\nUSER_SLUG=\n' > "$h2/.himmel/himmel.conf.local"
same "himmel.conf.local wins, and its empty value falls through to himmel.conf" "$h2"

cfg="$work/cfgdir"; mkdir -p "$cfg"
printf 'HIMMEL_REPO=/srv/moved\nLUNA_VAULT_PATH=/srv/moved-vault\n' > "$cfg/himmel.conf"
same "HIMMEL_CONFIG_DIR moves both readers" "$h1" HIMMEL_CONFIG_DIR="$cfg"

h4="$work/h4"; mkdir -p "$h4/.himmel" "$work/vault-conf/profiles"
printf 'JIRA_BASE_URL=https://default.example.invalid\nHANDOVER_DIR=/srv/p\n' > "$work/vault-conf/DEFAULT.conf"
printf 'JIRA_BASE_URL=https://profile.example.invalid\n' > "$work/vault-conf/profiles/st.conf"
ln -s "$work/vault-conf/DEFAULT.conf" "$h4/.himmel/himmel.conf"
printf 'HIMMEL_PROFILE=st\n' > "$h4/.himmel/himmel.conf.local"
same "a station profile sets JIRA_BASE_URL for both readers" "$h4"

h5="$work/h5"; mkdir -p "$h5/.himmel"
printf '# a comment\nUSER_SLUG=op\n  HANDOVER_DIR = /srv/spaced  \n' > "$h5/.himmel/himmel.conf"
same "a comment line and spaces round a key and value read the same" "$h5"

echo
[ "$fails" -eq 0 ] && echo "all ok" || { echo "$fails check(s) failed"; exit 1; }
