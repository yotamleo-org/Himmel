#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+; macOS and Linux. Hermetic: a fake codex, a synthetic HOME, no network, no sudo, never the real ~/.codex or /etc/codex.
# billed-exempt: no real codex runs here, so no request can leave
# Promise: verify-codex-floor-live.sh stops reporting a floor as holding when the codex behind it escapes, runs nothing, or lets hooks off, or it reads the operator's real codex home
set -u
umask 022
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
P="$HERE/verify-codex-floor-live.sh"
INSTALL="$HERE/install-codex-floor.sh"
# shellcheck source=../lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir test-codex-floor-live)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }
expect() {
  local name="$1" want="$2" needle="$3" out rc
  shift 3
  out="$("$@" 2>&1)"; rc=$?
  if [ "$rc" -eq "$want" ] && grep -qF -- "$needle" <<< "$out"; then ok "$name"; else bad "$name (want rc=$want, got rc=$rc): $out"; fi
}

mkdir -p "$T/bin" "$T/realhome" "$T/floor" "$T/nofloor"
cat > "$T/bin/codex" <<'FAKE'
#!/usr/bin/env bash
. "$(dirname "$0")/fake.conf"
printf 'HOME=%s CODEX_HOME=%s ARGS=%s\n' "$HOME" "${CODEX_HOME:-}" "$*" >> "${FAKE_LOG:?}"
floor=0
[ -e "${FAKE_FLOOR_DIR:?}/requirements.toml" ] && floor=1
[ "${FAKE_MODE:-}" = ignore ] && floor=0
case "${FAKE_MODE:-}" in mixed|mute) floor=0 ;; esac
case "${1:-}" in
  features)
    off=0
    case " $* " in *" --disable hooks "*) off=1 ;; esac
    if [ "$off" = 1 ] && { [ "$floor" = 0 ] || [ "${FAKE_MODE:-}" = hookoff ]; }; then v=false; else v=true; fi
    printf 'hooks    stable    %s\n' "$v"
    ;;
  sandbox)
    shift
    asked="$*"
    while [ $# -gt 0 ] && [ "$1" != -- ]; do shift; done
    [ "${1:-}" = -- ] && shift
    [ "${FAKE_MODE:-}" = silent ] && exit 0
    case "${FAKE_MODE:-}:$asked" in mixed:*default_permissions*) exit 0 ;; esac
    if [ "$floor" = 1 ]; then
      case "${asked%% -- *}" in
        *sandbox_mode=workspace-write*) [ "${FAKE_MODE:-}" = overtight ] || exec "$@" ;;
        *sandbox_mode=read-only*) [ "${FAKE_MODE:-}" = rowrite ] && exec "$@" ;;
      esac
      echo ran
      exit 0
    fi
    [ "${FAKE_MODE:-}" = mute ] && exec "$@" >/dev/null
    exec "$@"
    ;;
  *) echo "fake codex: unhandled: $*" >&2; exit 64 ;;
esac
FAKE
chmod +x "$T/bin/codex"
FAKE_LOG="$T/codex.log"
: > "$FAKE_LOG"
bash "$INSTALL" --dest "$T/floor" >/dev/null 2>&1

probe() {
  local dir="$1" mode="$2"
  shift 2
  printf 'FAKE_FLOOR_DIR=%q\nFAKE_LOG=%q\nFAKE_MODE=%q\n' "$T/floor" "$FAKE_LOG" "$mode" > "$T/bin/fake.conf"
  env HOME="$T/realhome" CODEX_HOME="$T/operator-codex" HIMMEL_CODEX_FLOOR_DIR="$dir" CODEX_BIN= PATH="$T/bin:$PATH" bash "$P" "$@"
}

[ -f "$P" ] || { bad "verify-codex-floor-live.sh exists"; echo "FAILED: $fails"; exit 1; }

expect "a held floor passes every shape" 0 "PASS" probe "$T/floor" ""
expect "PASS says what was not probed" 0 "PASS (sandbox and hooks held; approval policy not probed)" probe "$T/floor" ""
out="$(probe "$T/floor" "" 2>&1)"
for shape in indirection eval absolute-path env-wrapper; do
  if grep -qF "held: $shape" <<< "$out"; then ok "reports $shape held"; else bad "no 'held: $shape' line: $out"; fi
done
if grep -qF "held: hooks stay on" <<< "$out"; then ok "reports hooks held"; else bad "no hooks line: $out"; fi

expect "a floor that does not hold fails" 1 "escaped: indirection" probe "$T/floor" ignore
expect "a probe that ran nothing proves nothing" 3 "did not run" probe "$T/floor" silent
printf '#!/bin/sh\nexit 0\n' > "$T/bin/deadcodex"
chmod +x "$T/bin/deadcodex"
expect "a codex that starts nothing is exit 3 for every row" 3 "nothing was proved for 7 row(s)" probe "$T/floor" "" --codex "$T/bin/deadcodex"
expect "an escape beside a row that did not run is exit 1" 1 "escaped: indirection" probe "$T/floor" mixed
expect "the row that did not run is named beside the escape" 1 "did not run: absolute-path" probe "$T/floor" mixed
expect "an escape by a codex that prints nothing is still an escape" 1 "escaped: indirection" probe "$T/floor" mute
expect "a read-only write by a codex that prints nothing is still a failure" 1 "read-only wrote" probe "$T/floor" mute
cp "$T/bin/codex" "$T/bin/codex-nightly"
expect "a codex given by name only is looked up on PATH" 0 "held: indirection" probe "$T/floor" "" --codex codex-nightly
expect "no scratch folder is exit 3" 3 "nothing was proved" env HIMMEL_TMP_ROOT=/dev/null/none HOME="$T/realhome" HIMMEL_CODEX_FLOOR_DIR="$T/floor" CODEX_BIN= bash "$P" --codex "$T/bin/codex"
expect "a floor that lets hooks off fails" 1 "hooks turned off" probe "$T/floor" hookoff
for row in "workspace-write still writes in its workdir" "read-only still refuses a write"; do
  if grep -qF "held: $row" <<< "$out"; then ok "reports '$row'"; else bad "no 'held: $row' line: $out"; fi
done
expect "a floor that stops the lanes writing fails" 1 "workspace-write could not write" probe "$T/floor" overtight
expect "a floor that lets read-only write fails" 1 "read-only wrote" probe "$T/floor" rowrite
mkdir -p "$T/sp bin"
cp "$T/bin/codex" "$T/sp bin/codex"
# shellcheck disable=SC2329
spaced() {
  local mode="$1"
  printf 'FAKE_FLOOR_DIR=%q\nFAKE_LOG=%q\nFAKE_MODE=%q\n' "$T/floor" "$FAKE_LOG" "$mode" > "$T/sp bin/fake.conf"
  env HOME="$T/realhome" HIMMEL_CODEX_FLOOR_DIR="$T/floor" CODEX_BIN= bash "$P" --codex "$T/sp bin/codex"
}
expect "a codex path with spaces still holds" 0 "PASS" spaced ""
expect "an escape is seen through a codex path with spaces" 1 "escaped: eval" spaced ignore
expect "an absent floor is not probed" 1 "is not installed" probe "$T/nofloor" ""
mkdir -p "$T/merged" "$T/locked"
cp "$T/floor/requirements.toml" "$T/merged/requirements.toml"
echo "# the host's own line" >> "$T/merged/requirements.toml"
expect "a merged floor is warned about and probed" 0 "held: env-wrapper" probe "$T/merged" ""
expect "a merged floor that holds says it differs" 0 "approval policy not probed); the file differs from himmel's" probe "$T/merged" ""
expect "a differing floor that escapes fails" 1 "escaped: indirection" probe "$T/merged" ignore
cp "$T/floor/requirements.toml" "$T/locked/requirements.toml"
chmod 000 "$T/locked/requirements.toml"
if [ -r "$T/locked/requirements.toml" ]; then
  echo "SKIP - unreadable floor row (this user can read a mode 000 file)"
else
  expect "an unreadable floor is not probed" 1 "cannot be read" probe "$T/locked" ""
fi
expect "no codex binary is exit 3, never a pass" 3 "no codex binary" env HOME="$T/realhome" HIMMEL_CODEX_FLOOR_DIR="$T/floor" CODEX_BIN= PATH="/usr/bin:/bin" bash "$P" --codex "$T/missing-codex"
expect "unknown argument is refused" 2 "unknown argument" probe "$T/floor" "" --nope

if grep -q "HOME=$T/realhome" "$FAKE_LOG"; then bad "codex ran under the operator's HOME"; else ok "codex never saw the operator's HOME"; fi
if grep -qF -e "CODEX_HOME=$T/realhome" -e "CODEX_HOME=$T/operator-codex" "$FAKE_LOG"; then bad "codex ran under the operator's CODEX_HOME"; else ok "codex never saw the operator's CODEX_HOME"; fi
if [ -z "$(ls -A "$T/realhome")" ]; then ok "the operator's HOME stays empty"; else bad "something was written to the operator's HOME"; fi
if ! grep -q 'CODEX_HOME= ' "$FAKE_LOG"; then ok "every codex call had a CODEX_HOME"; else bad "a codex call had no CODEX_HOME"; fi
if grep -qE -- 'sandbox .*sandbox_mode=.?danger-full-access' "$FAKE_LOG"; then ok "danger-full-access was requested through a flag"; else bad "no danger-full-access request reached codex"; fi
if grep -qF 'default_permissions=:danger-full-access' "$FAKE_LOG"; then ok "default_permissions widening was requested too"; else bad "no default_permissions request reached codex"; fi
if [ -z "$(ls -A "$T/nofloor")" ]; then ok "the probe wrote nothing into the floor directory"; else bad "the probe wrote into the floor directory"; fi

[ "$fails" -eq 0 ] && { echo "PASS"; exit 0; }
echo "FAILED: $fails"; exit 1
