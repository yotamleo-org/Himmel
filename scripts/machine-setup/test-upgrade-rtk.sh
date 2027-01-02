#!/usr/bin/env bash
# test-upgrade-rtk.sh — hermetic suite for upgrade-rtk.sh.
# A fake rtk binary plus the RTK_UPGRADE_PLATFORM and RTK_DOWNLOAD_CMD seams replace the real binary, host OS and installer. Offline.
# bash 3.2-safe (macOS ships 3.2): no mapfile, no associative arrays.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UPGRADE="$SCRIPT_DIR/upgrade-rtk.sh"

PASS=0
FAIL=0
pass() { echo "  PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "  FAIL: $1"; [ $# -ge 2 ] && printf '    %s\n' "$2"; FAIL=$((FAIL + 1)); }

assert_rc() {
  local label="$1" want="$2" got="$3"
  if [ "$got" = "$want" ]; then
    pass "$label (rc=$got)"
  else
    fail "$label" "expected rc=$want, got rc=$got"
  fi
}

assert_contains() {
  local label="$1" needle="$2" haystack="$3"
  case "$haystack" in
    *"$needle"*) pass "$label" ;;
    *) fail "$label" "missing: $needle" ;;
  esac
}

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/upgrade-rtk-test.XXXXXX")"
cleanup() { rm -rf "$TMP_ROOT" 2>/dev/null || true; }
trap cleanup EXIT
export HIMMEL_STATE_DIR="$TMP_ROOT/state"

BIN_DIR="$TMP_ROOT/bin"
mkdir -p "$BIN_DIR"
RTK_FIXTURE="$BIN_DIR/rtk"
INSTALL_DIR="$TMP_ROOT/install-scratch"
FIX_DIR="$TMP_ROOT/installers"
mkdir -p "$FIX_DIR"

write_fake_rtk() {
  local version="$1" ls_ok="$2"
  cat > "$RTK_FIXTURE" <<EOF
#!/usr/bin/env bash
case "\$1" in
  --version) echo "rtk $version"; exit 0 ;;
  ls)
    if [ "$ls_ok" = "1" ]; then command ls "\$2" >/dev/null 2>&1; exit 0; fi
    exit 1
    ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$RTK_FIXTURE"
}

cat > "$FIX_DIR/install-ok.sh" <<'EOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/invoked-ok"
cat > "$RTK_BIN_PATH" <<'INNER'
#!/usr/bin/env bash
case "$1" in
  --version) echo "rtk 0.44.0"; exit 0 ;;
  ls) command ls "$2" >/dev/null 2>&1; exit 0 ;;
  *) exit 1 ;;
esac
INNER
chmod +x "$RTK_BIN_PATH"
EOF
chmod +x "$FIX_DIR/install-ok.sh"

cat > "$FIX_DIR/install-smoke-fail-ls.sh" <<'EOF'
#!/usr/bin/env bash
cat > "$RTK_BIN_PATH" <<'INNER'
#!/usr/bin/env bash
case "$1" in
  --version) echo "rtk 0.44.0"; exit 0 ;;
  ls) exit 1 ;;
  *) exit 1 ;;
esac
INNER
chmod +x "$RTK_BIN_PATH"
EOF
chmod +x "$FIX_DIR/install-smoke-fail-ls.sh"

cat > "$FIX_DIR/install-cmd-fail.sh" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$FIX_DIR/install-cmd-fail.sh"

reset_fixture() {
  rm -rf "$INSTALL_DIR"
  rm -f "$FIX_DIR/invoked-ok"
  write_fake_rtk "0.43.0" "1"
}

echo "[test-upgrade-rtk] --dry-run changes nothing"
reset_fixture
before="$(cat "$RTK_FIXTURE")"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_INSTALL_DIR="$INSTALL_DIR" \
      RTK_LATEST_TAG=v0.44.0 bash "$UPGRADE" --dry-run 2>&1); rc=$?
assert_rc "dry-run exits 0" 0 "$rc"
assert_contains "dry-run reports current version" "0.43.0" "$out"
assert_contains "dry-run reports target version" "0.44.0" "$out"
after="$(cat "$RTK_FIXTURE")"
if [ "$before" = "$after" ]; then pass "dry-run left the fixture byte-identical"; else fail "dry-run modified the fixture"; fi
if [ -e "$INSTALL_DIR/rtk.pre-upgrade.bak" ]; then fail "dry-run created a backup file"; else pass "dry-run created no backup file"; fi

echo "[test-upgrade-rtk] unknown flag is a usage error (rc=2), nothing touched"
reset_fixture
before="$(cat "$RTK_FIXTURE")"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux bash "$UPGRADE" --bogus 2>&1); rc=$?
assert_rc "unknown flag -> rc 2" 2 "$rc"
after="$(cat "$RTK_FIXTURE")"
if [ "$before" = "$after" ]; then pass "unknown flag left the fixture untouched"; else fail "unknown flag modified the fixture"; fi

echo "[test-upgrade-rtk] missing rtk -> rc 2 (upgrader, not an installer)"
reset_fixture
out=$(env RTK_UPGRADE_PLATFORM=linux RTK_BIN=rtk-does-not-exist-xyz bash "$UPGRADE" 2>&1); rc=$?
assert_rc "no rtk installed -> rc 2" 2 "$rc"
assert_contains "message names 'not installed'" "is not installed" "$out"
assert_contains "message says upgrader-not-installer" "upgrader, not an installer" "$out"

echo "[test-upgrade-rtk] unsupported platform -> rc 2"
reset_fixture
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=macos bash "$UPGRADE" 2>&1); rc=$?
assert_rc "macos -> rc 2" 2 "$rc"
assert_contains "macos message says unsupported" "unsupported" "$out"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=some-other-os bash "$UPGRADE" 2>&1); rc=$?
assert_rc "unrecognized platform -> rc 2" 2 "$rc"

echo "[test-upgrade-rtk] already current -- no download attempted, rc 0"
reset_fixture
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_INSTALL_DIR="$INSTALL_DIR" \
      RTK_LATEST_TAG=v0.43.0 RTK_DOWNLOAD_CMD="bash '$FIX_DIR/install-ok.sh'" \
      bash "$UPGRADE" 2>&1); rc=$?
assert_rc "same version -> rc 0" 0 "$rc"
assert_contains "already-current message" "already current" "$out"
if [ -e "$FIX_DIR/invoked-ok" ]; then
  fail "install step ran despite already being current"
else
  pass "install step never invoked when already current"
fi
bash "$FIX_DIR/install-ok.sh" >/dev/null 2>&1 || true
if [ -e "$FIX_DIR/invoked-ok" ]; then
  pass "invoked-ok marker lands where the assertion looks (assertion is live)"
else
  fail "invoked-ok marker path mismatch — the 'never invoked' assertion is vacuous"
fi
rm -f "$FIX_DIR/invoked-ok"

echo "[test-upgrade-rtk] malformed release tag -> rc 2, no install attempted"
reset_fixture
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_INSTALL_DIR="$INSTALL_DIR" \
      RTK_LATEST_TAG=latest RTK_DOWNLOAD_CMD="bash '$FIX_DIR/install-ok.sh'" \
      bash "$UPGRADE" 2>&1); rc=$?
assert_rc "malformed target tag -> rc 2" 2 "$rc"
assert_contains "malformed target tag is rejected explicitly" "invalid release tag" "$out"
if [ -e "$FIX_DIR/invoked-ok" ]; then
  fail "install step ran for a malformed target tag"
else
  pass "install step never invoked for a malformed target tag"
fi

echo "[test-upgrade-rtk] curl calls to GitHub carry a timeout (CR: an unattended cadence must fail fast, not hang)"
SRC="$(cat "$UPGRADE")"
case "$SRC" in
  *'curl -s --max-time '*'https://api.github.com/repos/rtk-ai/rtk/releases/latest'*) pass "release-tag lookup passes --max-time" ;;
  *) fail "release-tag lookup curl call is missing --max-time" ;;
esac
case "$SRC" in
  *'curl -fL --max-time '*'/releases/download/'*) pass "the .deb download passes --max-time" ;;
  *) fail "the .deb download curl call is missing --max-time" ;;
esac

echo "[test-upgrade-rtk] one upgrade at a time: a second run refuses fast (rc=3) and touches nothing"
RUNS="$TMP_ROOT/runs"; mkdir -p "$RUNS" "$HIMMEL_STATE_DIR"
LOCK="$HIMMEL_STATE_DIR/rtk-upgrade.lock"
upgrade_with() {
  env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_LATEST_TAG=v0.44.0 RTK_DOWNLOAD_CMD="$1" bash "$UPGRADE"
}
cat > "$RUNS/slow.sh" <<EOF
: > "$RUNS/in"
i=0; while [ \$i -lt 200 ] && [ ! -e "$RUNS/go" ]; do sleep 0.1; i=\$((i + 1)); done
exit 1
EOF
reset_fixture
upgrade_with "sh '$RUNS/slow.sh'" > /dev/null 2>&1 &
slow=$!
i=0; while [ "$i" -lt 100 ] && [ ! -e "$RUNS/in" ]; do sleep 0.1; i=$((i + 1)); done
if [ -e "$RUNS/in" ]; then pass "the first run is inside its install step"; else fail "fixture: the first run never reached its install step"; fi
touch -t 202001010000 "$LOCK"
before="$(cat "$RTK_FIXTURE")"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_INSTALL_DIR="$INSTALL_DIR" \
      RTK_LATEST_TAG=v0.44.0 RTK_DOWNLOAD_CMD="bash '$FIX_DIR/install-ok.sh'" \
      bash "$UPGRADE" 2>&1); rc=$?
assert_rc "a running upgrade keeps its lock, however old the lock file is -> rc 3" 3 "$rc"
assert_contains "the message names the lock path" "$LOCK" "$out"
if [ "$before" = "$(cat "$RTK_FIXTURE")" ]; then pass "the second run left the live binary untouched"; else fail "the second run overwrote the live binary"; fi
if [ -e "$INSTALL_DIR/rtk.pre-upgrade.bak" ]; then fail "the second run wrote a backup"; else pass "the second run left no backup file"; fi
if [ -e "$FIX_DIR/invoked-ok" ]; then fail "the second run ran the install step"; else pass "the second run never invoked the install step"; fi
printf '#!/bin/sh\n: > "%s/version-read"\nexec "%s" "$@"\n' "$RUNS" "$RTK_FIXTURE" > "$RUNS/rtk-spy"; chmod +x "$RUNS/rtk-spy"
RTK_BIN="$RUNS/rtk-spy" upgrade_with false > /dev/null 2>&1; rc=$?
if [ "$rc" = 3 ] && [ ! -e "$RUNS/version-read" ]; then pass "a run without the lock does not read the installed version"; else fail "a run without the lock read the installed version (rc=$rc)"; fi
: > "$RUNS/go"; wait "$slow"
RTK_BIN="$RUNS/rtk-spy" upgrade_with false > /dev/null 2>&1
if [ -e "$RUNS/version-read" ]; then pass "control: the run with the lock reads it"; else fail "control: the run with the lock did not read the installed version"; fi
cat > "$RUNS/orphan.sh" <<EOF
( i=0; while [ \$i -lt 300 ] && [ ! -e "$RUNS/orphan-go" ]; do sleep 0.1; i=\$((i + 1)); done ) > /dev/null 2>&1 &
exit 1
EOF
upgrade_with "sh '$RUNS/orphan.sh'" > /dev/null 2>&1
upgrade_with false > /dev/null 2>&1; rc=$?
assert_rc "an install that outlives its run keeps the next run away -> rc 3" 3 "$rc"
: > "$RUNS/orphan-go"
i=0; while [ "$i" -lt 50 ]; do upgrade_with false > /dev/null 2>&1; rc=$?; [ "$rc" = 3 ] || break; sleep 0.2; i=$((i + 1)); done
assert_rc "and once it ends the lock is free -> rc 4" 4 "$rc"

together=0 none=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  rm -rf "${RUNS:?}"/*; reset_fixture
  echo "left behind by a run that is gone" > "$LOCK"; touch -t 202001010000 "$LOCK"
  cat > "$RUNS/race.sh" <<EOF
echo x >> "$RUNS/entered"
i=0; while [ \$i -lt 1200 ] && [ ! -e "$RUNS/done" ] && [ "\$(grep -c x "$RUNS/entered")" -lt 2 ]; do sleep 0.05; i=\$((i + 1)); done
exit 1
EOF
  for _ in a b; do { upgrade_with "sh '$RUNS/race.sh'" > /dev/null 2>&1; : > "$RUNS/done"; } & done
  wait
  case "$(grep -c x "$RUNS/entered" 2>/dev/null)" in 1) ;; 2) together=$((together + 1)) ;; *) none=$((none + 1)) ;; esac
done
if [ "$together.$none" = 0.0 ]; then pass "20 of 20 times one of two runs started together went ahead, past a left-over lock file"; else fail "of 20 tries both runs went ahead $together times, neither $none times"; fi

echo "[test-upgrade-rtk] is_newer ignores a suffix (CR: was sort -V, which BSD sort lacks)"
reset_fixture
write_fake_rtk "0.44.0" "1"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_INSTALL_DIR="$INSTALL_DIR" \
      RTK_LATEST_TAG=v0.44.0-rc1 RTK_DOWNLOAD_CMD="bash '$FIX_DIR/install-ok.sh'" \
      bash "$UPGRADE" 2>&1); rc=$?
assert_rc "suffixed target vs same plain installed version -> rc 0 (no upgrade)" 0 "$rc"
assert_contains "treats 0.44.0-rc1 and 0.44.0 as the same leading version" "already current" "$out"
if [ -e "$FIX_DIR/invoked-ok" ]; then
  fail "install step ran even though the leading dotted-numeric run was unchanged"
else
  pass "install step never invoked for a suffix-only difference"
fi
rm -f "$FIX_DIR/invoked-ok"

echo "[test-upgrade-rtk] simulated failed smoke test -> rc 4, backup restored byte-identical"
reset_fixture
original="$(cat "$RTK_FIXTURE")"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_INSTALL_DIR="$INSTALL_DIR" \
      RTK_LATEST_TAG=v0.44.0 RTK_DOWNLOAD_CMD="bash '$FIX_DIR/install-smoke-fail-ls.sh'" \
      bash "$UPGRADE" 2>&1); rc=$?
assert_rc "failed functional probe -> rc 4" 4 "$rc"
assert_contains "output announces rollback" "ROLLED BACK" "$out"
restored="$(cat "$RTK_FIXTURE")"
if [ "$restored" = "$original" ]; then
  pass "fixture restored byte-identical to the pre-upgrade original"
else
  fail "fixture NOT byte-identical after rollback"
fi
if [ -e "$INSTALL_DIR/rtk.pre-upgrade.bak" ]; then
  pass "backup file left in the install scratch dir"
else
  fail "no backup file found in the install scratch dir"
fi
post_version=$("$RTK_FIXTURE" --version 2>&1)
assert_contains "restored fixture reports the original version again" "0.43.0" "$post_version"
upgrade_with false > /dev/null 2>&1; rc=$?
assert_rc "the lock is free again after a failed (rolled-back) run" 4 "$rc"

echo "[test-upgrade-rtk] install step itself failing -> rc 4, fixture untouched (never replaced)"
reset_fixture
original="$(cat "$RTK_FIXTURE")"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_INSTALL_DIR="$INSTALL_DIR" \
      RTK_LATEST_TAG=v0.44.0 RTK_DOWNLOAD_CMD="bash '$FIX_DIR/install-cmd-fail.sh'" \
      bash "$UPGRADE" 2>&1); rc=$?
assert_rc "install command failure -> rc 4" 4 "$rc"
restored="$(cat "$RTK_FIXTURE")"
if [ "$restored" = "$original" ]; then
  pass "fixture unchanged when the install step itself failed"
else
  fail "fixture was modified despite the install step failing"
fi

echo "[test-upgrade-rtk] happy path -- rc 0, version bumped, backup left behind"
reset_fixture
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_INSTALL_DIR="$INSTALL_DIR" \
      RTK_LATEST_TAG=v0.44.0 RTK_DOWNLOAD_CMD="bash '$FIX_DIR/install-ok.sh'" \
      bash "$UPGRADE" 2>&1); rc=$?
assert_rc "happy path -> rc 0" 0 "$rc"
assert_contains "success line reports the version bump" "0.43.0 -> 0.44.0" "$out"
new_version=$("$RTK_FIXTURE" --version 2>&1)
assert_contains "fixture now reports the new version" "0.44.0" "$new_version"

echo "[test-upgrade-rtk] a release waits 72 hours"
cat > "$BIN_DIR/curl" <<EOF
#!/usr/bin/env bash
case " \$* " in *" https://api.github.com/repos/rtk-ai/rtk/releases/latest "*) cat "$TMP_ROOT/release.json" ;; *) exit 22 ;; esac
EOF
chmod +x "$BIN_DIR/curl"
from_github() {
  env -u RTK_LATEST_TAG -u RTK_LATEST_PUBLISHED_AT PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux \
    RTK_INSTALL_DIR="$INSTALL_DIR" RTK_DOWNLOAD_CMD="bash '$FIX_DIR/install-ok.sh'" bash "$UPGRADE" 2>&1
}
untouched() {
  if [ -e "$FIX_DIR/invoked-ok" ]; then fail "$1: the install step ran"; else pass "$1: the install step never ran"; fi
  assert_contains "$1: the installed program is unchanged" "0.43.0" "$("$RTK_FIXTURE" --version 2>&1)"
}
reset_fixture
jq -n '{tag_name: "v0.44.0", published_at: (now - 3600 | floor | todateiso8601)}' > "$TMP_ROOT/release.json"
out=$(from_github); rc=$?
assert_rc "one hour old -> rc 5" 5 "$rc"
assert_contains "one hour old: the output names the release" "v0.44.0" "$out"
assert_contains "one hour old: the output names the eligible time" \
  "eligible at $(jq -r '(.published_at | fromdateiso8601) + 259200 | todateiso8601' "$TMP_ROOT/release.json")" "$out"
untouched "one hour old"
reset_fixture
jq -n '{tag_name: "v0.44.0", published_at: (now - 73 * 3600 | floor | todateiso8601)}' > "$TMP_ROOT/release.json"
out=$(from_github); rc=$?
assert_rc "73 hours old -> rc 0" 0 "$rc"
assert_contains "73 hours old: upgraded" "0.43.0 -> 0.44.0" "$out"
reset_fixture
echo '{"tag_name": "v0.44.0"}' > "$TMP_ROOT/release.json"
out=$(from_github); rc=$?
assert_rc "no release date -> rc 2" 2 "$rc"
assert_contains "no release date: the reason is named" "no readable release date" "$out"
untouched "no release date"
rm -f "$BIN_DIR/curl"

echo "[test-upgrade-rtk] dpkg-owned RTK_BIN_PATH still takes the deb+apt flow, unchanged"
reset_fixture
TARBALL_DIR="$TMP_ROOT/tarball-assets"
rm -rf "$TARBALL_DIR"; mkdir -p "$TARBALL_DIR"
cat > "$BIN_DIR/curl" <<'EOF'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    http*) url="$1"; shift ;;
    *) shift ;;
  esac
done
case "$url" in
  */checksums.txt)
    sum="${DEB_SUM:-$(echo "fake deb payload" | sha256sum | awk '{print $1}')}"
    printf '%s  rtk_0.44.0-1_amd64.deb\n' "$sum" > "$out" ;;
  */rtk_amd64.deb) exit 22 ;;
  *) echo "fake deb payload" > "$out" ;;
esac
EOF
chmod +x "$BIN_DIR/curl"
cat > "$BIN_DIR/sudo" <<'EOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/../sudo-invoked"
[ "$1" = "-n" ] && shift
[ "$1" = "apt" ] || exit 1
cat > "$RTK_APT_TARGET" <<'INNER'
#!/usr/bin/env bash
case "$1" in
  --version) echo "rtk 0.44.0"; exit 0 ;;
  ls) command ls "$2" >/dev/null 2>&1; exit 0 ;;
  *) exit 1 ;;
esac
INNER
chmod +x "$RTK_APT_TARGET"
EOF
chmod +x "$BIN_DIR/sudo"
rm -f "$TMP_ROOT/sudo-invoked"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_BIN_OWNER=dpkg RTK_APT_TARGET="$RTK_FIXTURE" \
      RTK_INSTALL_DIR="$INSTALL_DIR" RTK_LATEST_TAG=v0.44.0 DEB_SUM= \
      bash "$UPGRADE" 2>&1); rc=$?
assert_rc "dpkg-owned binary -> rc 0" 0 "$rc"
if [ -e "$INSTALL_DIR/rtk_0.44.0-1_amd64.deb" ]; then
  pass "dpkg branch downloaded the .deb of that version (deb+apt flow taken)"
else
  fail "dpkg branch did not download the .deb of that version -- deb+apt flow was NOT taken" "$out"
fi
if [ -e "$TMP_ROOT/sudo-invoked" ]; then
  pass "dpkg branch invoked sudo apt (unchanged behavior)"
else
  fail "dpkg branch never invoked sudo -- deb+apt flow was NOT taken" "$out"
fi
reset_fixture
rm -f "$TMP_ROOT/sudo-invoked"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_BIN_OWNER=dpkg RTK_APT_TARGET="$RTK_FIXTURE" \
      RTK_INSTALL_DIR="$INSTALL_DIR" RTK_LATEST_TAG=v0.44.0 DEB_SUM="$(printf '%064d' 0)" \
      bash "$UPGRADE" 2>&1); rc=$?
assert_rc "dpkg branch, .deb not matching checksums.txt -> rc 4" 4 "$rc"
if [ ! -e "$TMP_ROOT/sudo-invoked" ]; then
  pass "a mismatching .deb never reaches sudo"
else
  fail "a mismatching .deb was installed through sudo" "$out"
fi
cat > "$BIN_DIR/sudo" <<EOF
#!/usr/bin/env bash
exec 9>&-
: > "$RUNS/apt-in"
i=0; while [ \$i -lt 300 ] && [ ! -e "$RUNS/apt-go" ]; do sleep 0.1; i=\$((i + 1)); done
exit 1
EOF
reset_fixture
env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_BIN_OWNER=dpkg RTK_INSTALL_DIR="$INSTALL_DIR" \
    RTK_LATEST_TAG=v0.44.0 DEB_SUM= bash "$UPGRADE" > /dev/null 2>&1 &
killed=$!
i=0; while [ "$i" -lt 100 ] && [ ! -e "$RUNS/apt-in" ]; do sleep 0.1; i=$((i + 1)); done
if [ -e "$RUNS/apt-in" ]; then pass "the package install is running"; else fail "fixture: the package install never started"; fi
kill -KILL "$killed"; wait "$killed" 2>/dev/null
upgrade_with false > /dev/null 2>&1; rc=$?
assert_rc "a package install whose run was killed keeps the next run away, although sudo closes the lock -> rc 3" 3 "$rc"
: > "$RUNS/apt-go"
i=0; while [ "$i" -lt 50 ]; do upgrade_with false > /dev/null 2>&1; rc=$?; [ "$rc" = 3 ] || break; sleep 0.2; i=$((i + 1)); done
assert_rc "and once it ends the lock is free again -> rc 4" 4 "$rc"
rm -f "$BIN_DIR/sudo" "$BIN_DIR/curl" "$TMP_ROOT/sudo-invoked"

echo "[test-upgrade-rtk] non-dpkg tarball happy path -- replaced, version bumped, no sudo"
reset_fixture
rm -rf "$TARBALL_DIR"; mkdir -p "$TARBALL_DIR"
TARBALL_STAGE="$TMP_ROOT/tarball-stage"
rm -rf "$TARBALL_STAGE"; mkdir -p "$TARBALL_STAGE"
cat > "$TARBALL_STAGE/rtk" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  --version) echo "rtk 0.44.0"; exit 0 ;;
  ls) command ls "$2" >/dev/null 2>&1; exit 0 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$TARBALL_STAGE/rtk"
tar czf "$TARBALL_DIR/rtk-x86_64-unknown-linux-musl.tar.gz" -C "$TARBALL_STAGE" rtk
GOOD_SUM=$(sha256sum "$TARBALL_DIR/rtk-x86_64-unknown-linux-musl.tar.gz" | awk '{print $1}')
printf '%s  rtk-x86_64-unknown-linux-musl.tar.gz\n' "$GOOD_SUM" > "$TARBALL_DIR/checksums.txt"
cat > "$BIN_DIR/curl" <<EOF
#!/usr/bin/env bash
url=""; out=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -o) out="\$2"; shift 2 ;;
    -f|-L|-s) shift ;;
    --max-time) shift 2 ;;
    http*) url="\$1"; shift ;;
    *) shift ;;
  esac
done
name="\${url##*/}"
src="$TARBALL_DIR/\$name"
if [ -f "\$src" ]; then cp "\$src" "\$out"; exit 0; fi
exit 22
EOF
chmod +x "$BIN_DIR/curl"
cat > "$BIN_DIR/sudo" <<'EOF'
#!/usr/bin/env bash
touch "$(dirname "$0")/../sudo-invoked"
exit 1
EOF
chmod +x "$BIN_DIR/sudo"
rm -f "$TMP_ROOT/sudo-invoked"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_BIN_OWNER=other RTK_UPGRADE_ARCH=x86_64 \
      RTK_INSTALL_DIR="$INSTALL_DIR" RTK_LATEST_TAG=v0.44.0 \
      bash "$UPGRADE" 2>&1); rc=$?
assert_rc "tarball happy path -> rc 0" 0 "$rc"
assert_contains "success line reports the version bump" "0.43.0 -> 0.44.0" "$out"
new_version=$("$RTK_FIXTURE" --version 2>&1)
assert_contains "fixture now reports the new version" "0.44.0" "$new_version"
if [ -e "$TMP_ROOT/sudo-invoked" ]; then
  fail "tarball branch invoked sudo -- must never sudo on an already-user-writable path"
else
  pass "tarball branch never invoked sudo"
fi
if ls "$BIN_DIR"/.rtk.upgrade.* >/dev/null 2>&1; then
  fail "tarball branch left a stray .rtk.upgrade.* staging file behind"
else
  pass "tarball branch left no stray staging file behind"
fi
rm -f "$BIN_DIR/curl" "$BIN_DIR/sudo" "$TMP_ROOT/sudo-invoked"

echo "[test-upgrade-rtk] RED->GREEN: checksum mismatch fails closed -- binary byte-identical, rc!=0, no partial write"
reset_fixture
rm -rf "$TARBALL_DIR"; mkdir -p "$TARBALL_DIR"
rm -rf "$TARBALL_STAGE"; mkdir -p "$TARBALL_STAGE"
cat > "$TARBALL_STAGE/rtk" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  --version) echo "rtk 0.44.0"; exit 0 ;;
  ls) command ls "$2" >/dev/null 2>&1; exit 0 ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$TARBALL_STAGE/rtk"
tar czf "$TARBALL_DIR/rtk-x86_64-unknown-linux-musl.tar.gz" -C "$TARBALL_STAGE" rtk
printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef  rtk-x86_64-unknown-linux-musl.tar.gz\n' > "$TARBALL_DIR/checksums.txt"
cat > "$BIN_DIR/curl" <<EOF
#!/usr/bin/env bash
url=""; out=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -o) out="\$2"; shift 2 ;;
    -f|-L|-s) shift ;;
    --max-time) shift 2 ;;
    http*) url="\$1"; shift ;;
    *) shift ;;
  esac
done
name="\${url##*/}"
src="$TARBALL_DIR/\$name"
if [ -f "\$src" ]; then cp "\$src" "\$out"; exit 0; fi
exit 22
EOF
chmod +x "$BIN_DIR/curl"
if ! command -v sha256sum >/dev/null 2>&1; then
  fail "checksum-mismatch precondition: sha256sum not on PATH -- this control cannot run"
elif [ ! -s "$TARBALL_DIR/rtk-x86_64-unknown-linux-musl.tar.gz" ] || [ ! -s "$TARBALL_DIR/checksums.txt" ]; then
  fail "checksum-mismatch precondition: fixture tarball/checksums.txt missing -- this control cannot run"
else
  pass "checksum-mismatch precondition: sha256sum available and fixture assets present"
fi
original="$(cat "$RTK_FIXTURE")"
out=$(env PATH="$BIN_DIR:$PATH" RTK_UPGRADE_PLATFORM=linux RTK_BIN_OWNER=other RTK_UPGRADE_ARCH=x86_64 \
      RTK_INSTALL_DIR="$INSTALL_DIR" RTK_LATEST_TAG=v0.44.0 \
      bash "$UPGRADE" 2>&1); rc=$?
if [ "$rc" != "0" ]; then pass "checksum mismatch -> non-zero exit (rc=$rc)"; else fail "checksum mismatch -> rc 0, should have refused"; fi
assert_contains "output names the checksum mismatch" "checksum mismatch" "$out"
restored="$(cat "$RTK_FIXTURE")"
if [ "$restored" = "$original" ]; then
  pass "binary is byte-identical to the pre-upgrade original after a checksum mismatch"
else
  fail "binary bytes CHANGED despite a checksum mismatch -- fail-closed guarantee broken"
fi
post_version=$("$RTK_FIXTURE" --version 2>&1)
assert_contains "fixture still reports the original version (never replaced)" "0.43.0" "$post_version"
if ls "$BIN_DIR"/.rtk.upgrade.* >/dev/null 2>&1; then
  fail "checksum mismatch left a partial-write staging file (.rtk.upgrade.*) behind"
else
  pass "checksum mismatch left no partial-write staging file behind"
fi
rm -f "$BIN_DIR/curl"

echo ""
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1 || exit 0
