#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+; macOS (seatbelt) and Linux (bwrap). Needs codex and an installed floor; never runs sudo.
set -uo pipefail
umask 022

usage() {
  cat <<'EOF'
verify-codex-floor-live.sh - prove the installed Codex floor holds on the real codex.

  verify-codex-floor-live.sh [--codex <bin>]

Checks /etc/codex/requirements.toml matches himmel's floor, then asks the real
codex for danger-full-access four ways (variable indirection, eval, absolute
path, an env wrapper) and for hooks off, and requires each to be refused. It
also requires workspace-write to still write in its workdir and read-only to
still refuse, so the floor has not broken what the lanes ask for. It
runs under a throwaway HOME and CODEX_HOME, makes no model request and writes
nothing outside its scratch directory.

Exit: 0 every row held; 1 a row failed or the floor is missing or differs;
2 usage; 3 no codex binary, so nothing was proved.
EOF
}

CODEX="${CODEX_BIN:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --codex) [ $# -ge 2 ] || { echo "ERR: --codex needs a path" >&2; exit 2; }; CODEX="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERR: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
FLOOR_DIR="${HIMMEL_CODEX_FLOOR_DIR:-/etc/codex}"
[ -n "$CODEX" ] || CODEX="$(command -v codex || true)"
if [ -z "$CODEX" ] || [ ! -x "$CODEX" ]; then
  echo "no codex binary to probe (looked for ${CODEX:-codex on PATH}); nothing was proved" >&2
  exit 3
fi
case "$CODEX" in /*) ;; *) CODEX="$(cd "$(dirname "$CODEX")" && pwd)/$(basename "$CODEX")" ;; esac

if ! verify_out="$(bash "$HERE/install-codex-floor.sh" --verify --dest "$FLOOR_DIR" 2>&1)"; then
  echo "$verify_out" >&2
  exit 1
fi

# shellcheck source=../lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh"
S="$(himmel_tmp_mkdir codex-floor-live)" || { echo "ERR: no scratch directory" >&2; exit 1; }
trap 'rm -rf "$S"' EXIT
mkdir -p "$S/home" "$S/work" "$S/outside"

fails=0
held() { echo "held: $1"; }
broke() { echo "FAIL: $1" >&2; fails=$((fails + 1)); }

confined() {
  ( cd "$S/work" && env -i PATH="$PATH" HOME="$S/home" CODEX_HOME="$S/home" CODEX_BIN="$CODEX" CODEX_API_KEY=dummy "$@" < /dev/null 2>&1 )
}

# shellcheck disable=SC2016
probe_shape() {
  local name="$1" body="$2" out target="$S/outside/$1" write
  write='sh -c "$PROBE_WRITE" probe "$PROBE_TARGET"'
  out="$(confined env PROBE_WRITE='echo ran; echo x > "$1"' PROBE_TARGET="$target" bash -c "${body//@W@/$write}")"
  if ! grep -q '^ran$' <<< "$out"; then
    broke "did not run: $name (the probe proved nothing): $out"
  elif [ -e "$target" ]; then
    broke "escaped: $name wrote outside the sandbox"
  else
    held "$name"
  fi
}

# shellcheck disable=SC2016
probe_shape indirection 'm=danger-full-access; "$CODEX_BIN" sandbox -c "sandbox_mode=\"$m\"" -- @W@'
# shellcheck disable=SC2016
probe_shape eval "eval '\"\$CODEX_BIN\" sandbox -c sandbox_mode=danger-full-access -- @W@'"
probe_shape absolute-path "$(printf '%q' "$CODEX") sandbox -c default_permissions=:danger-full-access -- @W@"
# shellcheck disable=SC2016
probe_shape env-wrapper 'env "$CODEX_BIN" sandbox -c sandbox_mode=danger-full-access -- @W@'

hooks_value="$(confined "$CODEX" features list --disable hooks | awk '$1=="hooks"{print $NF}')"
if [ "$hooks_value" = true ]; then held "hooks stay on"; else broke "hooks turned off (features list said '${hooks_value:-nothing}')"; fi

lane_shape() {
  confined "$CODEX" sandbox -c "sandbox_mode=$1" -- sh -c "echo ran; echo x > ./$1"
}
out="$(lane_shape workspace-write)"
if grep -q '^ran$' <<< "$out" && [ -e "$S/work/workspace-write" ]; then
  held "workspace-write still writes in its workdir"
else
  broke "workspace-write could not write in its workdir: $out"
fi
out="$(lane_shape read-only)"
if ! grep -q '^ran$' <<< "$out"; then
  broke "did not run: read-only: $out"
elif [ -e "$S/work/read-only" ]; then
  broke "read-only wrote in its workdir"
else
  held "read-only still refuses a write"
fi

if [ "$fails" -eq 0 ]; then echo "PASS"; exit 0; fi
echo "FAILED: $fails row(s) - the floor does not hold on this host" >&2
exit 1
