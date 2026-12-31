#!/usr/bin/env bash
# Tests for scripts/lib/suite-bwrap.sh, the one place a local suite run decides between bwrap and a direct run.
# Promise: only the library's own constants and a read-only marker file can make a suite run direct; no environment variable or test-file header can.
# shellcheck disable=SC1090,SC2016,SC2030,SC2031,SC2034,SC2329  # rows redefine the library's probes in subshells and re-source it
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LIB="$REPO_ROOT/scripts/lib/suite-bwrap.sh"

for _v in SUITE_SANDBOX GITHUB_ACTIONS HIMMEL_TEST_FIXTURE HIMMEL_CANARY_HOME SUITE_DIRECT SUITE_NET_HOST HIMMEL_SUITE_SANDBOXED; do
  unset "$_v"
done

PASSED=0
FAILED=0
SKIPPED=0
TMP_ROOT="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
mkdir -p "$TMP_ROOT"
SCRATCH="$(mktemp -d "$TMP_ROOT/test-suite-bwrap.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
# shellcheck disable=SC2329,SC2317  # invoked via trap
cleanup() { rm -rf "$SCRATCH"; }
trap cleanup EXIT

pass() { PASSED=$((PASSED + 1)); echo "  PASS: $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  FAIL: $1${2:+ — $2}"; }
skip() { SKIPPED=$((SKIPPED + 1)); echo "  SKIP: $1"; }
eq() {
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "got [$2] want [$3]"; fi
}
has() {
  case "$2" in *"$3"*) pass "$1" ;; *) fail "$1" "[$3] not in [$2]" ;; esac
}
lacks() {
  case "$2" in *"$3"*) fail "$1" "[$3] found in [$2]" ;; *) pass "$1" ;; esac
}

echo "== library loads"
if [ ! -f "$LIB" ]; then
  fail "library-present" "scripts/lib/suite-bwrap.sh does not exist"
  echo "suite-bwrap: $PASSED passed, $FAILED failed, $SKIPPED skipped"
  exit 1
fi
# shellcheck source=suite-bwrap.sh
# shellcheck disable=SC1091
. "$LIB"
pass "library-present"

# shellcheck disable=SC2329  # the library calls these probes
facts_linux() {
  _sb_uname() { echo Linux; }
  _sb_probe() { return 0; }
  _sb_net_probe() { return 0; }
  _sb_marker_ok() { return 1; }
  _sb_home_bad() { return 1; }
  _sb_rented() { return 1; }
}
facts_linux

decide() { suite_bwrap_decide "$@"; }

echo "== default decision"
eq "linux-default-bwrap" "$(decide scripts/x/test-plain.sh)" "bwrap"

echo "== direct-reason-tags"
eq "tag-env-off" "$(SUITE_SANDBOX=off decide scripts/x/test-plain.sh)" "direct env SUITE_SANDBOX=off"
eq "tag-env-ci" "$(GITHUB_ACTIONS=true decide scripts/x/test-plain.sh)" "direct env CI runner"
eq "tag-env-home" "$(_sb_home_bad() { return 0; }; decide scripts/x/test-plain.sh)" "direct env HOME cannot be made private"
eq "tag-arg-scan" "$(decide --arg "scan root outside this runner's tree" scripts/x/test-plain.sh)" "direct arg scan root outside this runner's tree"
eq "tag-arg-list" "$(decide --arg "--list" scripts/x/test-plain.sh)" "direct arg --list"
eq "tag-setup" "$(decide --setup "linked worktree's primary checkout cannot be discovered" scripts/x/test-plain.sh)" "direct setup linked worktree's primary checkout cannot be discovered"
eq "tag-platform-notlinux" "$(_sb_uname() { echo Darwin; }; decide scripts/x/test-plain.sh)" "direct platform not Linux"
eq "tag-platform-nobwrap" "$(_sb_probe() { return 1; }; decide scripts/x/test-plain.sh)" "direct platform bwrap missing or cannot create a namespace"
eq "tag-nested" "$(_sb_marker_ok() { return 0; }; decide scripts/x/test-plain.sh)" "direct nested already sandboxed"
eq "tag-allowlist-afk" "$(decide scripts/lib/test-afk-sudo.sh)" "direct allowlist checks real root ownership and file groups, which a user namespace does not map"
for _s in scripts/lib/test-suite-bwrap.sh scripts/evidence/test-record.sh scripts/evidence/test-verify.sh; do
  eq "tag-allowlist-nested-ns $_s" "$(decide "$_s")" "direct allowlist needs-nested-namespace-or-systemd-run"
done
eq "ci-direct" "$(GITHUB_ACTIONS=true decide scripts/x/test-plain.sh | cut -d' ' -f1-2)" "direct env"
eq "darwin-direct" "$(_sb_uname() { echo Darwin; }; decide scripts/x/test-plain.sh | cut -d' ' -f1-2)" "direct platform"
eq "deleted-fixture-reason" "$(HIMMEL_TEST_FIXTURE=1 decide scripts/x/test-plain.sh)" "bwrap"
eq "deleted-home-canary-reason" "$(HIMMEL_CANARY_HOME=$SCRATCH decide scripts/x/test-plain.sh)" "bwrap"
eq "invalid-mode-rc2" "$(SUITE_SANDBOX=bogus decide scripts/x/test-plain.sh >/dev/null 2>&1; echo $?)" "2"
eq "forced-bwrap-without-probe-rc2" "$(_sb_probe() { return 1; }; SUITE_SANDBOX=bwrap decide scripts/x/test-plain.sh >/dev/null 2>&1; echo $?)" "2"

echo "== darwin-direct with a uname shim on PATH"
mkdir -p "$SCRATCH/shim"
printf '#!/bin/sh\necho Darwin\n' > "$SCRATCH/shim/uname"
chmod +x "$SCRATCH/shim/uname"
. "$LIB"
eq "darwin-uname-shim" "$(PATH="$SCRATCH/shim:$PATH" decide scripts/x/test-plain.sh)" "direct platform not Linux"
facts_linux

echo "== bwrap-not-from-path"
mkdir -p "$SCRATCH/pathbin"
printf '#!/bin/sh\nexit 0\n' > "$SCRATCH/pathbin/bwrap"
chmod +x "$SCRATCH/pathbin/bwrap"
got=$(PATH="$SCRATCH/pathbin:$PATH" _sb_bwrap_bin 2>/dev/null || true)
case "$got" in "$SCRATCH"/*) fail "bwrap-bin-ignores-path" "resolved $got" ;; *) pass "bwrap-bin-ignores-path" ;; esac
case "$got" in ''|/usr/bin/bwrap|/bin/bwrap) pass "bwrap-bin-fixed-dirs" ;; *) fail "bwrap-bin-fixed-dirs" "got $got" ;; esac
eq "path-without-bwrap-still-bwrap" "$(PATH=/nonexistent decide scripts/x/test-plain.sh)" "bwrap"

echo "== readonly constants and ignored environment"
{
  printf '. "%s"\n' "$LIB"
  printf '_sb_uname() { echo Linux; }; _sb_probe() { return 0; }; _sb_net_probe() { return 0; }; _sb_marker_ok() { return 1; }; _sb_home_bad() { return 1; }; _sb_rented() { return 1; }\n'
  printf '"$@"\n'
} > "$SCRATCH/probe.sh"
eq "env-suite-direct-ignored" "$(env SUITE_DIRECT='*/test-plain.sh needs the host' bash "$SCRATCH/probe.sh" suite_bwrap_decide scripts/x/test-plain.sh)" "bwrap"
eq "env-net-host-ignored" "$(env SUITE_NET_HOST='*/test-plain.sh needs the host' bash "$SCRATCH/probe.sh" _sb_net_host_reason scripts/x/test-plain.sh >/dev/null 2>&1; echo $?)" "1"
eq "env-cannot-fake-nesting" "$(HIMMEL_SUITE_SANDBOXED=1 decide scripts/x/test-plain.sh)" "bwrap"
eq "env-test-fixture-ignored" "$(HIMMEL_TEST_FIXTURE=1 decide scripts/x/test-plain.sh)" "bwrap"
eq "suite-direct-readonly" "$( (SUITE_DIRECT=x) 2>&1 >/dev/null | grep -c readonly)" "1"
eq "suite-net-host-readonly" "$( (SUITE_NET_HOST=x) 2>&1 >/dev/null | grep -c readonly)" "1"
eq "marker-readonly" "$( (SUITE_SANDBOX_MARKER=x) 2>&1 >/dev/null | grep -c readonly)" "1"
eq "marker-line" "$SUITE_SANDBOX_MARKER" "himmel-suite-sandbox v1"
eq "re-source-keeps-constants" "$(before=$SUITE_DIRECT; . "$LIB"; [ "$before" = "$SUITE_DIRECT" ] && echo ok)" "ok"
printf '#!/usr/bin/env bash\n# suite-sandbox: direct\n# suite-sandbox: net-host\n# suite-sandbox: git-overlay-not\n' > "$SCRATCH/test-hdr.sh"
eq "direct-header-ignored" "$(decide "$SCRATCH/test-hdr.sh")" "bwrap"

echo "== marker file check, pure"
. "$LIB"
# shellcheck disable=SC2329  # the library calls these probes
_sb_uname() { echo Linux; }
# shellcheck disable=SC2329
_sb_probe() { return 0; }
# shellcheck disable=SC2329
_sb_home_bad() { return 1; }
# shellcheck disable=SC2329
_sb_net_probe() { return 0; }
MK="$SCRATCH/marker"
_sb_marker_path() { printf '%s' "$MK"; }
printf '%s\n' "$SUITE_SANDBOX_MARKER" > "$MK"
chmod 444 "$MK"
if [ "$(id -u)" -eq 0 ]; then
  skip "nested-marker-direct (root can write every file)"
else
  eq "nested-marker-direct" "$(decide scripts/x/test-plain.sh)" "direct nested already sandboxed"
  chmod 644 "$MK"
  eq "marker-writable-sandboxed" "$(decide scripts/x/test-plain.sh)" "bwrap"
fi
chmod 644 "$MK"
printf 'himmel-suite-sandbox v2\n' > "$MK"; chmod 444 "$MK"
eq "marker-wrong-content-sandboxed" "$(decide scripts/x/test-plain.sh)" "bwrap"
chmod 644 "$MK"
printf '%s\nextra\n' "$SUITE_SANDBOX_MARKER" > "$MK"; chmod 444 "$MK"
eq "marker-extra-content-sandboxed" "$(decide scripts/x/test-plain.sh)" "bwrap"
rm -f "$MK"
printf '%s\n' "$SUITE_SANDBOX_MARKER" > "$SCRATCH/marker-target"; chmod 444 "$SCRATCH/marker-target"
ln -s "$SCRATCH/marker-target" "$MK"
eq "marker-symlink-sandboxed" "$(decide scripts/x/test-plain.sh)" "bwrap"
rm -f "$MK"
eq "marker-absent-sandboxed" "$(decide scripts/x/test-plain.sh)" "bwrap"
. "$LIB"
echo "== rented machine: only a mark that somebody else owns opens the network"
RM="$SCRATCH/rented"
_sb_rented_path() { printf '%s' "$RM"; }
eq "rented-mark-absent-cut" "$(_sb_net_host_reason x/test-plain.sh; echo rc=$?)" "rc=1"
: > "$RM"; chmod 444 "$RM"
eq "rented-mark-of-the-test-user-cut" "$(_sb_net_host_reason x/test-plain.sh; echo rc=$?)" "rc=1"
rm -f "$RM"; ln -s /etc/passwd "$RM"
eq "rented-mark-link-cut" "$(_sb_net_host_reason x/test-plain.sh; echo rc=$?)" "rc=1"
rm -f "$RM"
if [ "$(id -u)" -eq 0 ]; then
  skip "rented-mark-of-the-administrator-open (root owns every mark)"
else
  eq "rented-mark-of-the-administrator-open" "$(RM=/etc/passwd; _sb_net_host_reason x/test-plain.sh; echo " rc=$?")" "rented machine rc=0"
fi
. "$LIB"
eq "rented-default-path" "$(_sb_rented_path)" "/etc/himmel-rented-machine"
eq "marker-default-path" "$(_sb_marker_path)" "/run/.himmel-suite-sandbox"
lib_src=$(cat "$LIB")
lacks "no-device-number-test" "$lib_src" "stat -c %d" # gnu-ok: a string the library must not contain, not a command run here
lacks "no-device-number-test-bsd" "$lib_src" "stat -f %d"
facts_linux

echo "== argv rows (pure): git, net, vitest cache, marker"
FAKE="$SCRATCH/repo"
mkdir -p "$FAKE/.git" "$FAKE/node_modules/.vite" "$FAKE/node_modules/.vitest" "$FAKE/sub/node_modules"
printf '#!/usr/bin/env bash\necho plain\n' > "$FAKE/test-plain.sh"
printf '#!/usr/bin/env bash\n# suite-sandbox: git-overlay\necho plain\n' > "$FAKE/test-overlay.sh"
printf '#!/usr/bin/env bash\n# suite-sandbox: net-host\necho plain\n' > "$FAKE/test-nethdr.sh"
# shellcheck disable=SC2329  # the library calls these probes
_sb_bwrap_bin() { echo /usr/bin/bwrap; }
# shellcheck disable=SC2329
_sb_overlay_ok() { return 0; }
argv() {
  local s="$1"; shift
  ( REPO_ROOT="$FAKE"; cd "$FAKE" && _suite_bwrap_build "$@" "$s" >/dev/null 2>&1 && printf '%s\n' "${SUITE_BWRAP_ARGV[@]}" )
}
A=$(argv "$FAKE/test-plain.sh")
has "argv-built" "$A" "--die-with-parent"
has "git-ro-default" "$A" "--ro-bind
$FAKE/.git
$FAKE/.git"
lacks "git-ro-default-no-overlay" "$A" "--tmp-overlay"
has "net-unshared-default" "$A" "--unshare-net"
has "marker-run-tmpfs" "$A" "--tmpfs
/run"
has "marker-ro-bind-data" "$A" "--ro-bind-data
3
/run/.himmel-suite-sandbox"
has "vitest-cache-on-tmpfs-vite" "$A" "--tmpfs
$FAKE/node_modules/.vite"
has "vitest-cache-on-tmpfs-vitest" "$A" "--tmpfs
$FAKE/node_modules/.vitest"
has "node-modules-ro" "$A" "--ro-bind
$FAKE/node_modules
$FAKE/node_modules"
has "node-modules-nested-ro" "$A" "--ro-bind
$FAKE/sub/node_modules
$FAKE/sub/node_modules"
O=$(argv "$FAKE/test-overlay.sh")
has "git-overlay-header" "$O" "--tmp-overlay
$FAKE/.git"
has "git-overlay-header-net-unshared" "$O" "--unshare-net"
said() { ( REPO_ROOT="$FAKE"; cd "$FAKE" && { _suite_bwrap_build "$1" >/dev/null; } 2>&1 ); }
NO=$(_sb_overlay_ok() { return 1; }; argv "$FAKE/test-overlay.sh")
has "git-overlay-refused-stays-ro" "$NO" "--ro-bind
$FAKE/.git
$FAKE/.git"
lacks "git-overlay-refused-no-overlay" "$NO" "--tmp-overlay"
printf '#!/usr/bin/env bash\n[ "$*" = --version ] && echo "bubblewrap 0.9.0"\n' > "$SCRATCH/bwrap-old" && chmod +x "$SCRATCH/bwrap-old"
eq "git-overlay-refused-says-why" "$(_sb_bwrap_bin() { echo "$SCRATCH/bwrap-old"; }; _sb_overlay_ok() { return 1; }; said "$FAKE/test-overlay.sh" | grep -c 'cannot mount a writable git copy.*(installed: bubblewrap 0\.9\.0)')" "1"
lacks "git-overlay-refused-silent-without-header" "$(_sb_overlay_ok() { return 1; }; said "$FAKE/test-plain.sh")" "writable git copy"
lacks "git-overlay-mounted-silent" "$(said "$FAKE/test-overlay.sh")" "writable git copy"
N=$(argv "$FAKE/test-nethdr.sh")
has "net-host-header-ignored" "$N" "--unshare-net"
HR=$(argv "$FAKE/test-plain.sh" --home-rw "$SCRATCH/canary")
has "home-canary-rw-bind" "$HR" "--bind
$SCRATCH/canary
$HOME"
eq "net-host-allowlist-only" "$(_sb_glob_reason $'*/test-hostly.sh  needs the host thing\n' scripts/x/test-hostly.sh)" "needs the host thing"
eq "net-host-allowlist-miss" "$(_sb_glob_reason $'*/test-hostly.sh  needs the host thing\n' scripts/x/test-other.sh; echo rc=$?)" "rc=1"
eq "net-host-default-empty" "$(_sb_net_host_reason scripts/x/test-plain.sh >/dev/null 2>&1; echo $?)" "1"
printf '# a\n' > "$SCRATCH/h1"
eq "overlay-header-absent" "$(_sb_has_overlay_header "$SCRATCH/h1"; echo $?)" "1"
eq "overlay-header-found" "$(_sb_has_overlay_header "$FAKE/test-overlay.sh"; echo $?)" "0"

echo "== settings file rows (pure): a hidden settings file is an empty file, not a device"
lacks "no-settings-file-no-mask" "$A" "$FAKE/.env"
lacks "no-settings-file-no-wrapper" "$A" "/bin/sh"
printf 'MADE_UP=hidden-13634\n' > "$FAKE/.env"
E=$(argv "$FAKE/test-plain.sh")
has "settings-file-masked-by-data" "$E" "--ro-bind-data
5
$FAKE/.env"
lacks "settings-file-not-a-device" "$E" "/dev/null
$FAKE/.env"
rm -f "$FAKE/.env"

echo "== hardening rows (pure): resolver socket, credentials, .git pointer, TMPDIR, net-only denial"
lacks "no-resolver-bind-when-net-unshared" "$A" "/run/systemd/resolve"
lacks "no-networkmanager-bind-when-net-unshared" "$A" "/run/NetworkManager"
NH=$( _sb_net_host_reason() { echo needs the host; return 0; }; argv "$FAKE/test-plain.sh" )
has "resolver-bound-only-for-net-host-allowlist" "$NH" "--ro-bind-try
/run/systemd/resolve"
lacks "net-host-allowlist-shares-network" "$NH" "--unshare-net"
C=$(DOCKER_AUTH_CONFIG=x GH_TOKEN=x GITHUB_TOKEN=x ANTHROPIC_API_KEY=x OPENAI_API_KEY=x JIRA_API_TOKEN=x AWS_SECRET_ACCESS_KEY=x MY_SERVICE_PASSWORD=x SSH_AUTH_SOCK=/s argv "$FAKE/test-plain.sh")
for _c in DOCKER_AUTH_CONFIG GH_TOKEN GITHUB_TOKEN ANTHROPIC_API_KEY OPENAI_API_KEY JIRA_API_TOKEN AWS_SECRET_ACCESS_KEY MY_SERVICE_PASSWORD SSH_AUTH_SOCK; do
  has "cred-scrubbed-$_c" "$C" "--unsetenv
$_c"
done
C2=$(INNOCENT_SETTING=x HOME_LIKE=y argv "$FAKE/test-plain.sh")
lacks "plain-env-kept-INNOCENT_SETTING" "$C2" "--unsetenv
INNOCENT_SETTING"
lacks "plain-env-kept-HOME_LIKE" "$C2" "--unsetenv
HOME_LIKE"
eq "cred-name-token-suffix" "$(_sb_cred_name FOO_TOKEN; echo $?)" "0"
eq "cred-name-plain" "$(_sb_cred_name PATH; echo $?)" "1"
eq "cred-name-docker-auth-config" "$(_sb_cred_name DOCKER_AUTH_CONFIG; echo $?)" "0"
WT="$SCRATCH/wtrepo"
mkdir -p "$WT"
printf 'gitdir: %s/nowhere\n' "$SCRATCH" > "$WT/.git"
printf '#!/usr/bin/env bash\necho plain\n' > "$WT/test-plain.sh"
W=$( REPO_ROOT="$WT"; cd "$WT" && _suite_bwrap_build "$WT/test-plain.sh" >/dev/null 2>&1 && printf '%s\n' "${SUITE_BWRAP_ARGV[@]}" )
has "linked-worktree-git-pointer-ro" "$W" "--ro-bind
$WT/.git
$WT/.git"
W2=$( REPO_ROOT="$WT"; cd "$WT" && _suite_bwrap_build --bind "$SCRATCH" "$WT/test-plain.sh" >/dev/null 2>&1 && printf '%s\n' "${SUITE_BWRAP_ARGV[@]}" )
has "ancestor-extra-bind-present" "$W2" "--bind
$SCRATCH
$SCRATCH"
W2_AFTER=${W2#*"--bind
$SCRATCH
$SCRATCH"}
has "git-pointer-ro-after-ancestor-extra-bind" "$W2_AFTER" "--ro-bind
$WT/.git
$WT/.git"
mkdir -p "$SCRATCH/homes/plain/alice" "$SCRATCH/homes/plain/.hidden" "$SCRATCH/homes/plain/..twodots" "$SCRATCH/homes/links" "$SCRATCH/homes/dotlinks" "$SCRATCH/homes/elsewhere"
ln -s "$SCRATCH/homes/elsewhere" "$SCRATCH/homes/links/alice"
ln -s "$SCRATCH/homes/elsewhere" "$SCRATCH/homes/dotlinks/..snapshots"
ln -s "$SCRATCH/homes/plain" "$SCRATCH/homes/linked"
root_args() { (_sb_sysdir() { if [ "$1" = home ]; then printf '%s' "$SCRATCH/homes/$HOMES"; else printf '/%s' "$1"; fi; }; _sb_user_owned_root_args; printf '%s\n' "${_SB_ROOT_ARGS[@]}"); }
P=$(HOMES=plain root_args)
lacks "plain-home-does-not-bind-the-host-root" "$P" "--ro-bind
/
/"
has "plain-home-keeps-a-hidden-entry" "$P" "--ro-bind-try
$SCRATCH/homes/plain/.hidden"
has "plain-home-keeps-an-entry-that-starts-with-two-dots" "$P" "--ro-bind-try
$SCRATCH/homes/plain/..twodots"
has "plain-home-binds-a-host-folder" "$P" "--ro-bind-try
/usr
/usr"
eq "every-host-entry-is-bound-read-only" "$(awk '
  left > 0 { left--; next }
  $0 == "--ro-bind-try" || $0 == "--symlink" { left = 2; next }
  $0 == "--dir" { left = 1; next }
  { opt = $0; getline; print opt " " $0; left = 1 }
  END { print "walked" }' <<<"$P")" "walked"
eq "symlinked-user-home-keeps-the-bound-host-root" "$(HOMES=links root_args | tr '\n' ' ')" "--ro-bind / / "
eq "symlink-that-starts-with-two-dots-keeps-the-bound-host-root" "$(HOMES=dotlinks root_args | tr '\n' ' ')" "--ro-bind / / "
eq "symlinked-home-folder-keeps-the-bound-host-root" "$(HOMES=linked root_args | tr '\n' ' ')" "--ro-bind / / "
mkdir -p "$SCRATCH/linktmp" "$SCRATCH/shared"
chmod 775 "$SCRATCH/shared"
ln -s "$SCRATCH/shared" "$SCRATCH/linktmp/.home"
rc=0; suite_bwrap_prepare_tmp "$SCRATCH/linktmp" || rc=$?
eq "a-linked-private-home-is-refused" "$rc" "1"
eq "a-linked-private-home-keeps-its-target-mode" "$(find "$SCRATCH/shared" -maxdepth 0 -perm 775)" "$SCRATCH/shared"
T=$(TMPDIR=/host/only/tmp argv "$FAKE/test-plain.sh" --tmp "$SCRATCH/sbtmp")
has "tmpdir-mapped-into-scratch" "$T" "--setenv
TMPDIR
$SCRATCH/sbtmp"
T2=$(TMPDIR="$SCRATCH/sbtmp/inner" argv "$FAKE/test-plain.sh" --tmp "$SCRATCH/sbtmp")
lacks "tmpdir-inside-scratch-kept" "$T2" "--setenv
TMPDIR"
T3=$(unset TMPDIR TMP TEMP; argv "$FAKE/test-plain.sh" --tmp "$SCRATCH/sbtmp")
lacks "tmpdir-unset-stays-unset" "$T3" "--setenv
TMPDIR"
X=$(argv "$FAKE/test-plain.sh" --bind "$SCRATCH/extra")
has "extra-bind-rw" "$X" "--bind
$SCRATCH/extra
$SCRATCH/extra"
eq "net-only-denied-refuses-rc2" "$(_sb_net_probe() { return 1; }; decide scripts/x/test-plain.sh >/dev/null 2>&1; echo $?)" "2"
eq "net-only-denied-prints-no-direct" "$(_sb_net_probe() { return 1; }; decide scripts/x/test-plain.sh 2>/dev/null)" ""
eq "net-only-denied-forced-bwrap-rc2" "$(_sb_net_probe() { return 1; }; SUITE_SANDBOX=bwrap decide scripts/x/test-plain.sh >/dev/null 2>&1; echo $?)" "2"
eq "net-only-denied-message" "$(_sb_net_probe() { return 1; }; decide scripts/x/test-plain.sh 2>&1 | grep -c 'cannot unshare the network namespace')" "1"
eq "net-only-denied-allowlisted-direct-still-direct" "$(_sb_net_probe() { return 1; }; decide scripts/lib/test-afk-sudo.sh | cut -d' ' -f1-2)" "direct allowlist"
eq "net-only-denied-net-host-allowlist-bwrap" "$(_sb_net_probe() { return 1; }; _sb_net_host_reason() { return 0; }; decide scripts/x/test-plain.sh)" "bwrap"

echo "== real namespace rows (Linux with a working /usr/bin/bwrap only)"
if [ -x /usr/bin/bwrap ] && /usr/bin/bwrap --unshare-pid --unshare-net --ro-bind / / true >/dev/null 2>&1; then
  unset -f _sb_uname _sb_probe _sb_marker_ok _sb_home_bad _sb_bwrap_bin _sb_overlay_ok
  # shellcheck disable=SC1091
  . "$LIB"
  _sb_rented() { return 1; }
  RR="$SCRATCH/realrepo"
  mkdir -p "$RR"
  git -C "$RR" init -q . >/dev/null 2>&1
  printf '#!/usr/bin/env bash\necho hi\n' > "$RR/test-probe.sh"
  cp "$LIB" "$RR/suite-bwrap.sh"
  out=$(cd "$RR" && REPO_ROOT="$RR" suite_bwrap_exec "$RR/test-probe.sh" -- bash -c 'echo inside; touch "$0/.git/probe" 2>&1; echo rc=$?' "$RR" 2>&1)
  has "exec-runs-inside-bwrap" "$out" "inside"
  has "git-ro-default-erofs" "$out" "Read-only file system"
  nested=$(cd "$RR" && REPO_ROOT="$RR" suite_bwrap_exec "$RR/test-probe.sh" -- bash -c ". '$RR/suite-bwrap.sh'; suite_bwrap_decide x/test-plain.sh" 2>/dev/null)
  eq "nested-marker-direct-real" "$nested" "direct nested already sandboxed"
  net=$(cd "$RR" && REPO_ROOT="$RR" suite_bwrap_exec "$RR/test-probe.sh" -- bash -c 'wc -l < /proc/net/dev' 2>/dev/null | tr -d ' ')
  eq "no-outside-network-lo-only" "$net" "3"
  net=$(_sb_rented() { return 0; }; cd "$RR" && REPO_ROOT="$RR" suite_bwrap_exec "$RR/test-probe.sh" -- bash -c 'readlink /proc/self/ns/net; [ -w / ] || echo closed' 2>/dev/null)
  eq "rented-machine-network-kept-box-kept" "$net" "$(readlink /proc/self/ns/net)
closed"
  cred=$(cd "$RR" && GH_TOKEN=leak ANTHROPIC_API_KEY=leak REPO_ROOT="$RR" suite_bwrap_exec "$RR/test-probe.sh" -- bash -c 'echo "gh=${GH_TOKEN-unset} an=${ANTHROPIC_API_KEY-unset}"' 2>/dev/null)
  eq "credentials-scrubbed-real" "$cred" "gh=unset an=unset"
  pid1=$(cd "$RR" && GH_TOKEN=leak DOCKER_AUTH_CONFIG=leak REPO_ROOT="$RR" suite_bwrap_exec "$RR/test-probe.sh" -- bash -c 'e=$(tr "\0" "\n" < /proc/1/environ) || exit 3; [ -n "$e" ] || { echo unreadable; exit 3; }; n=$(printf "%s\n" "$e" | grep -c -E "^(GH_TOKEN|DOCKER_AUTH_CONFIG)="); [ "$?" -le 1 ] || exit 3; echo "$n"' 2>/dev/null)
  eq "credentials-absent-from-pid1-environ-real" "$pid1" "0"
  tmpd=$(cd "$RR" && TMPDIR=/host/only/tmp REPO_ROOT="$RR" suite_bwrap_exec "$RR/test-probe.sh" -- bash -c '[ -d "$TMPDIR" ] && echo present || echo missing' 2>/dev/null)
  eq "tmpdir-exists-inside-real" "$tmpd" "present"
  chief_check=$(sed -n '/^_console_dir_component_unsafe() {/,/^}/p; /^_console_ancestor_unsafe() {/,/^}/p' "$REPO_ROOT/scripts/handover/chief/chief.sh")
  pw_home=$(getent passwd "$(id -u)" | cut -d: -f6)
  own=$(cd "$RR" && umask 002 && HOME="$pw_home" REPO_ROOT="$RR" suite_bwrap_exec "$RR/test-probe.sh" -- bash -c "$chief_check"'
    if _console_ancestor_unsafe "$HOME"; then echo refused; else echo "accepted rc=$?"; fi' 2>/dev/null)
  if [ -L /home ] || [ -n "$(find /home -maxdepth 1 -type l)" ]; then
    skip "/home holds a symlink, so the sandbox keeps the old layout"
  else
    eq "chief-accepts-the-sandbox-home-real" "$own" "accepted rc=1"
  fi
  wr=$(cd "$RR" && HOME="$pw_home" REPO_ROOT="$RR" suite_bwrap_exec "$RR/test-probe.sh" -- bash -c 'for d in / /home /home/* /usr /etc /opt /var /mnt /srv /sys; do [ "$d" = "$HOME" ] || [ ! -w "$d" ] || echo "$d"; done; [ -w "$HOME" ] && echo home-writable' 2>/dev/null)
  eq "host-folders-and-the-new-root-read-only-real" "$wr" "home-writable"
  new=$(cd "$RR" && REPO_ROOT="$RR" suite_bwrap_exec "$RR/test-probe.sh" -- bash -c 'ls -A / /home' 2>/dev/null | LC_ALL=C sort -u)
  has "root-still-shows-usr-real" "$new" "usr"
  # shellcheck disable=SC2012  # top-level names only, compared as text
  eq "root-shows-only-what-the-host-has-real" "$(comm -23 <(printf '%s\n' "$new") <(ls -A / /home | LC_ALL=C sort -u))" ""
  inside() { local d="$1"; shift; (cd "$d" && REPO_ROOT="$d" suite_bwrap_exec "$d/test-probe.sh" -- bash -c "$@" 2>&1 | grep -v '^suite-sandbox: '); }
  eq "missing-settings-file-stays-missing-real" "$(inside "$RR" '[ -e .env ] && echo there || echo missing')" "missing"
  mkdir -p "$RR/conf"
  printf 'MADE_UP=hidden-13634\n' > "$RR/.env"
  eq "settings-file-opens-and-is-empty-real" "$(inside "$RR" 'cat .env && echo "rc=0 bytes=$(wc -c < .env | tr -d " ")"')" "rc=0 bytes=0"
  eq "settings-file-is-a-plain-file-real" "$(inside "$RR" '[ -f .env ] && [ -r .env ] && echo plain')" "plain"
  ln -s ../.env "$RR/conf/link"
  eq "settings-text-hidden-everywhere-in-the-checkout-real" "$(inside "$RR" 'grep -rl hidden-13634 . /proc/1/root"$PWD"; cat conf/link; echo done')" "done"
  eq "settings-file-refuses-every-write-real" "$(inside "$RR" 'for c in "echo x > .env" "echo x >> conf/link" "chmod 600 .env" "rm -f .env" "mv .env gone" "mv conf/link .env" "truncate -s 5 .env"; do bash -c "$c" 2>/dev/null && echo "worked: $c"; done; wc -c < .env | tr -d " "')" "0"
  eq "empty-file-has-no-other-path-real" "$(inside "$RR" 'awk -v p="$PWD/.env" "\$5 == p { print (\$4 ~ /deleted\$/ ? \"no path\" : \$4) }" /proc/self/mountinfo')" "no path"
  eq "settings-file-untouched-on-the-host-real" "$(cat "$RR/.env")" "MADE_UP=hidden-13634"
  mv "$RR/.env" "$RR/conf/settings"; ln -s conf/settings "$RR/.env"
  eq "linked-settings-file-hidden-at-both-paths-real" "$(inside "$RR" 'cat .env conf/settings && grep -rl hidden-13634 .; echo done')" "done"
  rm "$RR/.env"; mv "$RR/conf/settings" "$RR/.env"
  git -C "$RR" add test-probe.sh
  git -C "$RR" -c user.name=fixture -c user.email=fixture -c commit.gpgsign=false commit -qm base
  git -C "$RR" worktree add -q "$SCRATCH/realwt"
  eq "main-checkout-settings-file-opens-and-is-empty-real" "$(inside "$SCRATCH/realwt" 'cat "$0/.env" && echo "bytes=$(wc -c < "$0/.env" | tr -d " ")"; grep -rl hidden-13634 "$0"; [ -e .env ] || echo none-here' "$RR")" "bytes=0
none-here"
  printf 'MADE_UP=hidden-13634\n' > "$SCRATCH/realwt/.env"
  eq "both-settings-files-hidden-at-once-real" "$(inside "$SCRATCH/realwt" 'cat .env "$0/.env" && echo read; grep -rl hidden-13634 . "$0"; echo done' "$RR")" "read
done"
else
  skip "bwrap cannot create a namespace here"
fi

echo "suite-bwrap: $PASSED passed, $FAILED failed, $SKIPPED skipped"
[ "$FAILED" -eq 0 ]
