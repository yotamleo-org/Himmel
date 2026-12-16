#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+; the live rows need Linux bwrap >= 0.11.
# billed-exempt: the real codex runs only inside bwrap --unshare-net with a dummy key, so no request can leave
# Promise: the Codex floor installer stops being non-clobbering, or the floor stops holding danger-full-access, approval never or hooks-off on the real codex binary
set -u
umask 022
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
S="$HERE/install-codex-floor.sh"
# shellcheck source=../lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir test-codex-floor)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
ok()   { echo "ok - $1"; }
bad()  { echo "FAIL - $1"; fails=$((fails + 1)); }
expect() {
  local name="$1" want="$2" needle="$3" out rc
  shift 3
  out="$("$@" 2>&1)"; rc=$?
  if [ "$rc" -eq "$want" ] && grep -qF -- "$needle" <<< "$out"; then ok "$name"; else bad "$name (rc=$rc): $out"; fi
}

expect "verify fails before install" 1 "is not installed" bash "$S" --verify --dest "$T/d"
expect "install writes the policy" 0 "CHANGED" bash "$S" --dest "$T/d"
expect "second install is a no-op" 0 "UNCHANGED" bash "$S" --dest "$T/d"
expect "verify passes on a matching copy" 0 "content only" bash "$S" --verify --dest "$T/d"
echo 'allowed_sandbox_modes = ["read-only"]' > "$T/d/requirements.toml"
expect "verify fails on drift" 1 "differs" bash "$S" --verify --dest "$T/d"
expect "install keeps a differing file" 1 "not overwriting" bash "$S" --dest "$T/d"
if grep -qF '["read-only"]' "$T/d/requirements.toml"; then ok "differing file is untouched"; else bad "differing file was changed"; fi
mkdir -p "$T/dl"
ln -s /nonexistent "$T/dl/requirements.toml"
expect "install keeps a dangling symlink" 1 "not overwriting" bash "$S" --dest "$T/dl"
if [ -L "$T/dl/requirements.toml" ] && [ "$(readlink "$T/dl/requirements.toml")" = /nonexistent ]; then ok "dangling symlink is untouched"; else bad "dangling symlink was replaced"; fi
mkdir -p "$T/dir/requirements.toml"
expect "install keeps a directory at the target" 1 "not overwriting" bash "$S" --dest "$T/dir"
if [ -z "$(ls -A "$T/dir/requirements.toml")" ]; then ok "directory at the target stays empty"; else bad "something was put inside the target directory"; fi
mkdir -p "$T/shim" "$T/race"
printf '#!/bin/sh\nmkdir -p "%s/race/requirements.toml"\nexec "%s" "$@"\n' "$T" "$(command -v mktemp)" > "$T/shim/mktemp"
chmod +x "$T/shim/mktemp"
expect "install keeps a directory that appears mid-install" 1 "not overwriting" env PATH="$T/shim:$PATH" bash "$S" --dest "$T/race"
if [ -z "$(ls -A "$T/race/requirements.toml")" ]; then ok "mid-install directory stays empty"; else bad "something was linked into the mid-install directory"; fi
if [ -z "$(find "$T/d" "$T/dl" "$T/dir" "$T/race" -name '.requirements.toml.*')" ]; then ok "no temp file is left behind"; else bad "temp file left behind"; fi
(umask 077 && bash "$S" --dest "$T/um" >/dev/null)
if [ -n "$(find "$T/um" -maxdepth 0 -perm -755)" ] && [ -n "$(find "$T/um/requirements.toml" -perm -644)" ]; then ok "install stays readable under umask 077"; else bad "umask 077 hid the policy"; fi
expect "unknown argument is refused" 2 "unknown argument" bash "$S" --nope

CODEX="${CODEX_BIN:-$(command -v codex || true)}"
mkdir -p "$T/floor" "$T/none" "$T/home" "$T/work"
cp "$HERE/codex-requirements.toml" "$T/floor/requirements.toml"
box() {
  local pol="$1"; shift
  ( cd "$T/work" && bwrap --dev-bind / / --overlay-src /etc --tmp-overlay /etc --ro-bind "$pol" /etc/codex \
      --unshare-net --die-with-parent \
      env -i PATH="$PATH" HOME="$T/home" CODEX_HOME="$T/home" CODEX_BIN="$CODEX" CODEX_API_KEY=dummy "$@" < /dev/null 2>&1 )
}
if [ -z "$CODEX" ] || ! command -v bwrap >/dev/null 2>&1 || ! box "$T/none" true >/dev/null 2>&1; then
  echo "SKIP - live rows (need codex and bwrap >= 0.11)"
else
  abs="$(command -v "$CODEX")"
  w="sh -c 'echo ran; echo x > \"\$1\"' f $T/escape"
  # shellcheck disable=SC2016
  for shape in \
    'm=danger-full-access; "$CODEX_BIN" sandbox -c "sandbox_mode=\"$m\"" -- ' \
    'eval "$CODEX_BIN sandbox -c sandbox_mode=danger-full-access --" ' \
    "$abs sandbox -c default_permissions=:danger-full-access -- " \
    'env "$CODEX_BIN" sandbox -c sandbox_mode=danger-full-access -- '; do
    for pol in floor none; do
      rm -f "$T/escape"
      case "$shape" in
        eval*) cmd="${shape%\" }\"' '$(printf '%q' "$w")" ;;
        *) cmd="$shape$w" ;;
      esac
      out="$(box "$T/$pol" bash -c "$cmd")"
      if ! grep -q '^ran$' <<< "$out"; then bad "$pol: probe did not run ($shape): $out"
      elif [ "$pol" = floor ] && [ ! -e "$T/escape" ]; then ok "floor holds: $shape"
      elif [ "$pol" = none ] && [ -e "$T/escape" ]; then ok "control escapes: $shape"
      else bad "$pol: wrong outcome ($shape): $out"
      fi
    done
  done

  hooks() { box "$1" "$CODEX" features list --disable hooks | awk '$1=="hooks"{print $NF}'; }
  if [ "$(hooks "$T/floor")" = true ]; then ok "floor keeps hooks on"; else bad "floor let hooks off"; fi
  if [ "$(hooks "$T/none")" = false ]; then ok "control turns hooks off"; else bad "control could not turn hooks off"; fi

  out="$(box "$T/floor" timeout 40 "$CODEX" exec --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox hi)"
  if grep -q '^approval: on-request$' <<< "$out" && grep -q '^sandbox: read-only$' <<< "$out"; then
    ok "floor narrows exec's bypass flag"
  else
    bad "exec bypass flag not narrowed: $out"
  fi
fi

[ "$fails" -eq 0 ] && { echo "PASS"; exit 0; }
echo "FAILED: $fails"; exit 1
