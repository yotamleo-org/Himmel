#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+; the live rows need Linux bwrap >= 0.11.
# billed-exempt: the real codex runs only inside bwrap --unshare-net with a dummy key, so no request can leave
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
expect "print emits the sudo command" 0 "sudo bash -c" bash "$S" --print-sudo-command --dest "$T/fresh"
printed="$(bash "$S" --print-sudo-command --dest "$T/printed dir")"
# shellcheck disable=SC2329
sudo() { "$@"; }
if eval "$printed" && cmp -s "$HERE/codex-requirements.toml" "$T/printed dir/requirements.toml"; then ok "printed command installs"; else bad "printed command failed: $printed"; fi
echo other > "$T/printed dir/requirements.toml"
if ! eval "$printed" 2>/dev/null && [ "$(cat "$T/printed dir/requirements.toml")" = other ]; then ok "printed command keeps a policy written later"; else bad "printed command clobbered a later policy"; fi
mkdir "$T/copy" && cp "$S" "$HERE/codex-requirements.toml" "$T/copy/"
printed="$(bash "$T/copy/install-codex-floor.sh" --print-sudo-command --dest "$T/gone")"
rm "$T/copy/codex-requirements.toml"
if ! eval "$printed" 2>/dev/null && [ ! -e "$T/gone/requirements.toml" ]; then ok "printed command writes nothing without its source"; else bad "printed command left a policy without a source"; fi
unset -f sudo
echo 'allowed_sandbox_modes = ["read-only"]' > "$T/d/requirements.toml"
expect "verify fails on drift" 1 "differs" bash "$S" --verify --dest "$T/d"
expect "install keeps a differing file" 1 "not overwriting" bash "$S" --dest "$T/d"
expect "print refuses over a differing file" 1 "not overwriting" bash "$S" --print-sudo-command --dest "$T/d"
if grep -qF '["read-only"]' "$T/d/requirements.toml"; then ok "differing file is untouched"; else bad "differing file was changed"; fi
(umask 077 && bash "$S" --dest "$T/um" >/dev/null)
if [ -n "$(find "$T/um" -maxdepth 0 -perm -755)" ] && [ -n "$(find "$T/um/requirements.toml" -perm -644)" ]; then ok "install stays readable under umask 077"; else bad "umask 077 hid the policy"; fi
expect "unknown argument is refused" 2 "unknown argument" bash "$S" --nope

CODEX="${CODEX_BIN:-$(command -v codex || true)}"
mkdir -p "$T/floor" "$T/none" "$T/home" "$T/work"
cp "$HERE/codex-requirements.toml" "$T/floor/requirements.toml"
box() {
  local pol="$1"; shift
  ( cd "$T/work" && bwrap --unshare-user --uid 0 --gid 0 --cap-add ALL --dev-bind / / --overlay-src /etc --tmp-overlay /etc --ro-bind "$pol" /etc/codex \
      --unshare-net --die-with-parent \
      env -i PATH="$PATH" HOME="$T/home" CODEX_HOME="$T/home" HIMMEL_TMP_ROOT="$T" CODEX_BIN="$CODEX" CODEX_API_KEY=dummy "$@" < /dev/null 2>&1 )
}
if [ -z "$CODEX" ] || ! command -v bwrap >/dev/null 2>&1 || ! box "$T/none" true >/dev/null 2>&1; then
  echo "SKIP - live rows (need codex and bwrap >= 0.11)"
else
  expect "live verify passes under the policy" 0 "Codex enforces it" box "$T/floor" bash "$S" --verify
  mkdir -p "$T/open" && cp "$HERE/codex-requirements.toml" "$T/open/requirements.toml" && chmod 666 "$T/open/requirements.toml"
  expect "live verify refuses a world-writable policy" 1 "not owned by root alone" box "$T/open" bash "$S" --verify
  if [ "$(id -u)" != 0 ]; then
    owned="$( cd "$T/work" && bwrap --dev-bind / / --overlay-src /etc --tmp-overlay /etc --ro-bind "$T/floor" /etc/codex --unshare-net --die-with-parent env CODEX_BIN="$CODEX" bash "$S" --verify 2>&1 )"
    if grep -qF "not owned by root alone" <<< "$owned"; then ok "live verify refuses a user-owned policy"; else bad "user-owned policy accepted: $owned"; fi
  fi
  mkdir -p "$T/link" && ln -sf "$T/floor/requirements.toml" "$T/link/requirements.toml"
  expect "live verify refuses a symlinked policy" 1 "symlink" box "$T/link" bash "$S" --verify
  expect "live verify fails without it" 1 "is not installed" box "$T/none" bash "$S" --verify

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
