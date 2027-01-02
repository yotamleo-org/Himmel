#!/usr/bin/env bash
# evidence: The suite sandbox starts from its own root folder and its own /home instead of a bind of the host's root, binds every host folder in it read-only, unless /home or an entry of it is a symlink, and makes the new root read-only at the end; where bwrap works and the home folder is under /home, the owner check of chief.sh accepts the home folder inside the sandbox, and no host folder is writable there.
# verify: fix
# mutate: scripts/lib/suite-bwrap.sh::_sbx+=(--remount-ro /)
set -u
# not-shown: The whole test-chief.sh suite in the sandbox, which scripts/ci/run-shell-tests.sh runs on a Linux host with https://github.com/containers/bubblewrap

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo=$PWD
tmp_root="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
mkdir -p "$tmp_root"
export HIMMEL_TMP_ROOT="$tmp_root"
scratch=$(mktemp -d "$tmp_root/evidence-13314.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$scratch"' EXIT

REPO_ROOT="$scratch/repo"
mkdir -p "$REPO_ROOT/.git"
printf '#!/usr/bin/env bash\n:\n' > "$REPO_ROOT/test-plain.sh"
unset SUITE_SANDBOX GITHUB_ACTIONS HIMMEL_TEST_FIXTURE
# shellcheck disable=SC1091
. scripts/lib/suite-bwrap.sh || fail "the library does not load"

echo "1. the sandbox arguments, with a /home of plain folders"
mkdir -p "$scratch/homes/user" || fail "no scratch home"
# shellcheck disable=SC2329  # the library calls it
args=$(_sb_bwrap_bin() { echo /usr/bin/bwrap; }; _sb_sysdir() { if [ "$1" = home ]; then echo "$scratch/homes"; else echo "/$1"; fi; }; cd "$REPO_ROOT" && _suite_bwrap_build "$REPO_ROOT/test-plain.sh" >/dev/null 2>&1 && printf '%s ' "${SUITE_BWRAP_ARGV[@]}")
[ -n "$args" ] || fail "the library built no arguments"
case "$args" in *"--ro-bind / / "*) fail "the host's root is still bound as the sandbox root" ;; esac
case "$args" in *"--ro-bind-try /usr /usr "*) echo "   /usr is bound read-only" ;; *) fail "/usr is not bound read-only" ;; esac
case "$args" in *"--remount-ro / bash -c "*) echo "   the new root becomes read-only last" ;; *) fail "the new root stays writable" ;; esac

echo "2. inside a real sandbox"
if ! _sb_probe || ! _sb_net_probe || _sb_marker_ok; then
  echo "   not run: bwrap cannot create a sandbox here"
elif [ -L /home ] || [ -n "$(find /home -maxdepth 1 -type l)" ]; then
  echo "   not run: /home holds a symlink, so the sandbox keeps the old layout"
elif [[ "$HOME/" != /home/* ]]; then
  echo "   not run: the home folder is not under /home, so its parents keep their owner"
else
  check=$(sed -n '/^_console_dir_component_unsafe() {/,/^}/p; /^_console_ancestor_unsafe() {/,/^}/p' "$repo/scripts/handover/chief/chief.sh")
  [ -n "$check" ] || fail "chief.sh has no owner check to run"
  # shellcheck disable=SC2016 # expands in the sandbox
  got=$(cd "$REPO_ROOT" && suite_bwrap_exec "$REPO_ROOT/test-plain.sh" -- bash -c "$check"'
    if _console_ancestor_unsafe "$HOME"; then echo refused; else echo "accepted $?"; fi
    for d in / /home /usr /etc /var; do [ ! -w "$d" ] || echo "writable $d"; done' 2>/dev/null)
  echo "   chief.sh's owner check: $got"
  [ "$got" = "accepted 1" ] || fail "inside the sandbox: [$got]"
fi

echo "EVIDENCE-CLAIM holds"
