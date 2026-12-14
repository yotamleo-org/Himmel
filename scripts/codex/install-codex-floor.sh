#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# billed-exempt: runs only `codex features list` and `codex sandbox`, which make no model request
set -uo pipefail
umask 022

usage() {
  cat <<'EOF'
install-codex-floor.sh - put himmel's Codex sandbox/approval/hooks floor where
Codex itself enforces it. Never runs sudo.

  install-codex-floor.sh --print-sudo-command   the command an operator runs
  install-codex-floor.sh --verify               is the floor installed and enforced?
  install-codex-floor.sh                        install (needs write access to --dest)
  --dest <dir>                                  default /etc/codex, the only path Codex reads

An existing requirements.toml that differs is never overwritten.
CODEX_BIN overrides the codex CLI that --verify runs.
EOF
}

LIVE_DIR=/etc/codex
DEST="$LIVE_DIR"
MODE=install
while [ $# -gt 0 ]; do
  case "$1" in
    --verify)             MODE=verify ;;
    --print-sudo-command) MODE=print ;;
    --dest)               [ $# -ge 2 ] || { echo "ERR: --dest needs a directory" >&2; exit 2; }; DEST="$2"; shift ;;
    -h|--help)            usage; exit 0 ;;
    *) echo "ERR: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
SRC="$SCRIPT_DIR/codex-requirements.toml"
TARGET="$DEST/requirements.toml"
[ -r "$SRC" ] || { echo "ERR: policy source not found at $SRC" >&2; exit 1; }

refuse_differs() {
  if [ -e "$TARGET" ] && ! cmp -s "$SRC" "$TARGET"; then
    echo "ERR: $TARGET exists and differs from $SRC - merge the two by hand; not overwriting." >&2
    exit 1
  fi
}

if [ "$MODE" = print ]; then
  refuse_differs
  if [ -e "$TARGET" ]; then
    echo "UNCHANGED: $TARGET is already installed"
    exit 0
  fi
  # shellcheck disable=SC2016
  step='[ ! -e "$2/requirements.toml" ] && install -d -m 0755 "$2" && install -m 0644 "$1" "$2/requirements.toml"'
  printf "sudo bash -c '%s' floor %q %q\n" "$step" "$SRC" "$DEST"
  exit 0
fi

if [ "$MODE" = install ]; then
  refuse_differs
  if [ -e "$TARGET" ]; then
    echo "UNCHANGED: $TARGET"
    exit 0
  fi
  if ! { mkdir -p "$DEST" && install -m 0644 "$SRC" "$TARGET"; }; then
    echo "ERR: cannot write $TARGET - run the command from --print-sudo-command" >&2
    exit 1
  fi
  echo "CHANGED: installed $TARGET"
  echo "Restart any running Codex (and its app-server daemon) so it reloads the policy."
  exit 0
fi

[ -e "$TARGET" ] || { echo "FAIL: $TARGET is not installed" >&2; exit 1; }
cmp -s "$SRC" "$TARGET" || { echo "FAIL: $TARGET differs from $SRC" >&2; exit 1; }
if [ "$DEST" != "$LIVE_DIR" ]; then
  echo "OK: $TARGET matches the policy (content only: Codex reads $LIVE_DIR)"
  exit 0
fi

if [ -L "$DEST" ] || [ -L "$TARGET" ]; then
  echo "FAIL: $TARGET is reached through a symlink, so its owner can change the floor" >&2
  exit 1
fi
for p in "$DEST" "$TARGET"; do
  [ -n "$(find "$p" -maxdepth 0 -user 0 ! -perm -020 ! -perm -002)" ] || { echo "FAIL: $p is not owned by root alone, so someone without sudo can change the floor" >&2; exit 1; }
done
if [ "$(id -u)" != 0 ] && { [ -w "$DEST" ] || [ -w "$TARGET" ]; }; then
  echo "FAIL: $TARGET is writable without sudo" >&2
  exit 1
fi

CODEX="${CODEX_BIN:-$(command -v codex || true)}"
[ -n "$CODEX" ] && [ -x "$CODEX" ] || { echo "FAIL: codex CLI not found (set CODEX_BIN) - enforcement not checked" >&2; exit 1; }
# shellcheck source=../lib/himmel-tmp.sh
. "$SCRIPT_DIR/../lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir codex-floor)" || { echo "FAIL: no scratch directory" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir "$T/home" "$T/work" || { echo "FAIL: no scratch directory" >&2; exit 1; }

hooks="$(CODEX_HOME="$T/home" "$CODEX" features list -c features.hooks=false 2>/dev/null | awk '$1=="hooks"{print $NF}')" || hooks=""
[ "$hooks" = true ] || { echo "FAIL: codex let hooks be turned off (hooks=${hooks:-unreadable})" >&2; exit 1; }

# shellcheck disable=SC2016
out="$(cd "$T/work" && CODEX_HOME="$T/home" "$CODEX" sandbox -c 'sandbox_mode="danger-full-access"' -- sh -c 'echo floor-ran; echo x > "$1"' floor "$T/escape" 2>&1 < /dev/null)" || true
grep -qx floor-ran <<< "$out" || { echo "FAIL: codex sandbox did not run the probe, so nothing is proven: $out" >&2; exit 1; }
[ ! -e "$T/escape" ] || { echo "FAIL: codex ran unsandboxed under danger-full-access" >&2; exit 1; }
echo "OK: $TARGET is installed and Codex enforces it"
