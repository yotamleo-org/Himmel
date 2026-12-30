#!/usr/bin/env bash
# evidence: A local suite run decides sandboxed unless its own library says otherwise: a net-host header in a test file is ignored, HIMMEL_SUITE_SANDBOXED=1 does not mean nested, a marker file with the wrong content does not mean nested, a git-overlay header is honoured, a host that denies only network namespaces is refused rather than run direct, and the sandbox argv unsets exported login variables and leaves no resolver socket, all decided by the library with no bwrap in the guest.
# verify: feature
# mutate: scripts/lib/suite-bwrap.sh::|| _sb_net_probe ||
set -u
# not-shown: The real bwrap namespace, which scripts/lib/test-suite-bwrap.sh proves on a Linux host with https://github.com/containers/bubblewrap

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/suite-bwrap.sh ] || fail "no suite-bwrap library at this ref"

tmp_root="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
mkdir -p "$tmp_root"
scratch=$(mktemp -d "$tmp_root/evidence-12927.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$scratch"' EXIT

REPO_ROOT="$scratch/repo"
mkdir -p "$REPO_ROOT/.git"
printf '#!/usr/bin/env bash\n# suite-sandbox: net-host\n# suite-sandbox: direct\n:\n' > "$REPO_ROOT/test-nethost.sh"
printf '#!/usr/bin/env bash\n# suite-sandbox: git-overlay\n:\n' > "$REPO_ROOT/test-overlay.sh"

unset SUITE_SANDBOX GITHUB_ACTIONS HIMMEL_TEST_FIXTURE SUITE_DIRECT SUITE_NET_HOST
# shellcheck disable=SC1091
. scripts/lib/suite-bwrap.sh || fail "the library does not load"

_sb_uname() { echo Linux; }
_sb_probe() { return 0; }
net_probe_rc=0
_sb_net_probe() { return "$net_probe_rc"; }
_sb_home_bad() { return 1; }
_sb_rented() { return 1; }
_sb_bwrap_bin() { echo /usr/bin/bwrap; }
_sb_overlay_ok() { return 0; }
marker="$scratch/marker"
_sb_marker_path() { printf '%s' "$marker"; }

argv_of() {
  ( cd "$REPO_ROOT" && _suite_bwrap_build "$1" >/dev/null 2>&1 && printf '%s\n' "${SUITE_BWRAP_ARGV[@]}" )
}

echo "1. a net-host or direct header in a test file changes nothing"
d=$(suite_bwrap_decide "$REPO_ROOT/test-nethost.sh")
echo "   decision: $d"
[ "$d" = bwrap ] || fail "a test-file header changed the decision to [$d]"
argv_of "$REPO_ROOT/test-nethost.sh" | grep -qx -- '--unshare-net' || fail "a net-host header left the network shared"

echo "2. HIMMEL_SUITE_SANDBOXED=1 is not nesting"
d=$(HIMMEL_SUITE_SANDBOXED=1 suite_bwrap_decide "$REPO_ROOT/test-nethost.sh")
echo "   decision: $d"
[ "$d" = bwrap ] || fail "the environment faked nesting: [$d]"

echo "3. a marker file with the wrong content is not nesting"
printf 'himmel-suite-sandbox v0\n' > "$marker"
chmod 444 "$marker"
d=$(suite_bwrap_decide "$REPO_ROOT/test-nethost.sh")
echo "   decision: $d"
[ "$d" = bwrap ] || fail "a wrong-content marker was accepted: [$d]"

echo "4. a git-overlay header is honoured, and the default keeps .git read-only"
argv_of "$REPO_ROOT/test-overlay.sh" | grep -qx -- '--tmp-overlay' || fail "the git-overlay header was not honoured"
if argv_of "$REPO_ROOT/test-nethost.sh" | grep -qx -- '--tmp-overlay'; then fail "the default run got a writable .git overlay"; fi

echo "5. a host that denies only network namespaces is refused, never run direct"
d=$(net_probe_rc=1 suite_bwrap_decide "$REPO_ROOT/test-nethost.sh" 2>/dev/null); rc=$?
echo "   decision: [$d] rc=$rc"
[ "$rc" -eq 2 ] && [ -z "$d" ] || fail "a net-only denial gave [$d] rc=$rc instead of a refusal"

echo "6. exported login variables are unset and no resolver socket is bound under an unshared network"
v1=GH_TOKEN
v2=ANTHROPIC_API_KEY
a=$(export "$v1=on" "$v2=on"; argv_of "$REPO_ROOT/test-nethost.sh")
printf '%s\n' "$a" | grep -qx -- "$v1" || fail "$v1 was not unset in the sandbox argv"
printf '%s\n' "$a" | grep -qx -- "$v2" || fail "$v2 was not unset in the sandbox argv"
if printf '%s\n' "$a" | grep -qx -- '/run/systemd/resolve'; then fail "the resolver socket directory is bound under an unshared network"; fi

echo "EVIDENCE-CLAIM holds"
