#!/usr/bin/env bash
# upgrade-rtk.sh — upgrade the installed rtk binary to the latest GitHub release.
set -uo pipefail

# shellcheck source=../lib/prim.sh
. "$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/prim.sh" || { echo "upgrade-rtk: cannot load scripts/lib/prim.sh" >&2; exit 2; }

VERSION_RE='[0-9]+\.[0-9]+\.[0-9]+[0-9A-Za-z.-]*'

DRY_RUN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help)
      cat <<'USAGE'
upgrade-rtk.sh - upgrade the installed rtk binary (rtk-ai/rtk) to the latest
GitHub release (drift-fix cadence; the "upgrade.command" on the
"rtk" entry in scripts/upstreams.json points here).

A release is taken only once it is 72 hours old. Before that the script
names the time it becomes eligible, changes nothing and exits 5.

WHY this exists: a fresh machine gets the version pinned in
scripts/machine-setup/installer-pins.sh, but rtk drift is measured with
`rtk --version` on the machine that has it installed (kind=tag_release/
mode=probe). "Repairing" rtk drift therefore means upgrading the actual
installed binary, not editing a file, and there is no `rtk self-update`
verb. himmel installs rtk only as a side effect of full machine
provisioning (scripts/machine-setup/ubuntu.sh, "Install RTK"
step) — this script reuses those exact artifact sources (the GitHub
release .deb) instead of upstream's `curl | sh` one-liner, which
himmel does not run unattended.

On Linux, install method is selected by who owns RTK_BIN_PATH:
a dpkg-owned binary (Debian/Ubuntu) still takes the deb + `sudo apt` path
above, verified the same way; a NON-package-owned binary (e.g. the ~/.local/bin/rtk static-pie
musl build machine-setup's non-apt path leaves behind, or any other
machine with no apt at all) is replaced directly from the release's
`<arch>-unknown-linux-*` tarball, verified against that release's own
`checksums.txt` -- no `sudo`, since the path is already user-writable.

This is an UPGRADER, not an installer: a machine with no rtk installed is
rc=2, not a fresh install. Safety is the whole point:
  1. record the current version (rtk --version)
  2. back up the current binary before touching anything
  3. replace it (deb+apt, or tarball+checksum -- a checksum mismatch is
     fail-closed: the live binary is never written)
  4. smoke-test the replacement — --version must parse strictly newer, PLUS
     one trivial functional probe (`rtk ls <tmpdir>`, verified by hand
     against the real 0.43.0 install before this script was written)
  5. ANY smoke-test failure restores the backup and exits 4 — a machine
     must never be left with a broken rtk.

Usage:
  bash scripts/machine-setup/upgrade-rtk.sh [--dry-run]

Test seams (env vars; all unset in production — see test-upgrade-rtk.sh):
  RTK_UPGRADE_PLATFORM  force linux|macos instead of deriving from
                        OSTYPE. Lets the Linux backup/smoke/rollback logic
                        run hermetically on any host OS, and lets
                        the "unsupported platform" path be exercised
                        without an actual Mac.
  RTK_BIN               command name resolved via `command -v` for
                        --version / the functional probe (default: rtk).
  RTK_LATEST_TAG         skip the GitHub releases/latest API call and use
                        this tag directly (e.g. v0.44.0), without the 72 hour
                        wait unless RTK_LATEST_PUBLISHED_AT is set too.
  RTK_LATEST_PUBLISHED_AT  the release time that goes with RTK_LATEST_TAG
                        (e.g. 2027-01-01T00:00:00Z).
  RTK_INSTALL_DIR        scratch dir for the downloaded .deb (or tarball +
                        checksums.txt) + the pre-upgrade backup (default: a
                        fresh temporary directory).
  RTK_DOWNLOAD_CMD       replace the entire fetch+install step with this
                        shell command (env RTK_TARGET_VERSION,
                        RTK_TARGET_TAG, RTK_BIN_PATH, RTK_INSTALL_DIR are
                        exported to it), taking precedence over BOTH the
                        deb+apt and tarball+checksum paths.
                        Unset in production: does the real deb+apt or
                        tarball+checksum flow, chosen by RTK_BIN_OWNER.
  RTK_BIN_OWNER          force dpkg|other instead of auto-detecting via
                        `dpkg -S "$RTK_BIN_PATH"` -- selects the deb+apt
                        install (dpkg) or the tarball+checksum install
                        (other, or any host with no dpkg at all).
  RTK_UPGRADE_ARCH       force x86_64|aarch64 instead of deriving from
                        `uname -m`, for the tarball asset name (only
                        consulted on the "other" RTK_BIN_OWNER branch).

Exit codes:
  0  upgraded or already current
  2  environment unusable — no rtk installed, unsupported platform, no
     curl/jq/tar/sha256sum, an unsupported CPU arch for the tarball
     branch, or the release tag is malformed / the release has no readable
     date / asset could not be resolved
  3  another upgrade already holds the concurrency lock — refused, never
     queued (a stacked nightly cadence run must fail fast, not wait)
  4  the downloaded file failed its checksum (the live binary was never
     touched), or the upgrade was attempted and FAILED and the pre-upgrade
     backup was restored (announced explicitly)
  5  the release is under 72 hours old -- nothing changed
USAGE
      exit 0
      ;;
    *) echo "upgrade-rtk: unknown argument: $1" >&2; exit 2 ;;
  esac
done

is_newer() {
  [ "$1" = "$2" ] && return 1
  local c="" b=""
  [[ "$1" =~ ^[0-9]+(\.[0-9]+)* ]] && c="${BASH_REMATCH[0]}"
  [[ "$2" =~ ^[0-9]+(\.[0-9]+)* ]] && b="${BASH_REMATCH[0]}"
  if [ -z "$c" ] || [ -z "$b" ]; then return 1; fi
  local ca cb i n cv bv
  IFS=. read -r -a ca <<< "$c"
  IFS=. read -r -a cb <<< "$b"
  n=${#ca[@]}
  [ "${#cb[@]}" -gt "$n" ] && n=${#cb[@]}
  i=0
  while [ "$i" -lt "$n" ]; do
    cv=${ca[$i]:-0}
    bv=${cb[$i]:-0}
    if [ "$cv" -ne "$bv" ]; then
      [ "$cv" -gt "$bv" ]
      return $?
    fi
    i=$((i + 1))
  done
  return 1
}

_platform() {
  if [ -n "${RTK_UPGRADE_PLATFORM:-}" ]; then
    printf '%s\n' "$RTK_UPGRADE_PLATFORM"
    return
  fi
  case "${OSTYPE:-$(uname -s 2>/dev/null || echo unknown)}" in
    linux*|Linux*) echo linux ;;
    darwin*|Darwin*) echo macos ;;
    *) echo unknown ;;
  esac
}

PLATFORM="$(_platform)"

case "$PLATFORM" in
  linux) : ;;
  *)
    echo "upgrade-rtk: unsupported on this platform ($PLATFORM) -- upgrade rtk manually (see rtk-ai/rtk releases)." >&2
    exit 2
    ;;
esac

RTK_BIN="${RTK_BIN:-rtk}"
RTK_BIN_PATH="$(command -v "$RTK_BIN" 2>/dev/null || true)"
if [ -z "$RTK_BIN_PATH" ]; then
  echo "upgrade-rtk: '$RTK_BIN' is not installed -- this is an upgrader, not an installer. Run the machine-setup provisioning first." >&2
  exit 2
fi

if [ "$DRY_RUN" -eq 0 ]; then
  RTK_LOCK="${HIMMEL_STATE_DIR:-$HOME/.himmel/state}/rtk-upgrade.lock"
  # shellcheck source=../lib/flock.sh
  . "$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../lib/flock.sh" || exit 2
  type himmel_flock >/dev/null 2>&1 || { echo "upgrade-rtk: neither flock nor perl found, so two upgrades could not be kept apart -- install perl or util-linux." >&2; exit 2; }
  if ! mkdir -p "${RTK_LOCK%/*}" || ! : >> "$RTK_LOCK"; then
    echo "upgrade-rtk: cannot write the lock file $RTK_LOCK" >&2
    exit 2
  fi
  exec 9>> "$RTK_LOCK"
  if ! himmel_flock -n 9; then
    echo "upgrade-rtk: another upgrade is running and holds the lock $RTK_LOCK" >&2
    echo "    refusing to queue -- the nightly cadence never stacks concurrent upgrades. Re-run once it finishes." >&2
    exit 3
  fi
fi

CURRENT_RAW="$("$RTK_BIN_PATH" --version 2>&1)" || {
  echo "upgrade-rtk: '$RTK_BIN_PATH --version' failed to run -- can't establish a baseline, refusing to upgrade." >&2
  exit 2
}
CURRENT_VERSION="$(printf '%s\n' "$CURRENT_RAW" | grep -oE "$VERSION_RE" | head -1)"
if [ -z "$CURRENT_VERSION" ]; then
  echo "upgrade-rtk: could not parse a version from: $CURRENT_RAW" >&2
  exit 2
fi

if [ -n "${RTK_BIN_OWNER:-}" ]; then
  BIN_OWNER="$RTK_BIN_OWNER"
elif command -v dpkg >/dev/null 2>&1 && dpkg -S "$RTK_BIN_PATH" >/dev/null 2>&1; then
  BIN_OWNER="dpkg"
else
  BIN_OWNER="other"
fi

TARBALL_ASSET=""
if [ "$BIN_OWNER" != "dpkg" ]; then
  ARCH="${RTK_UPGRADE_ARCH:-$(uname -m 2>/dev/null || echo unknown)}"
  case "$ARCH" in
    x86_64|amd64) TARBALL_ASSET="rtk-x86_64-unknown-linux-musl.tar.gz" ;;
    aarch64|arm64) TARBALL_ASSET="rtk-aarch64-unknown-linux-gnu.tar.gz" ;;
    *)
      echo "upgrade-rtk: unsupported CPU architecture '$ARCH' -- no rtk release tarball for this arch (see rtk-ai/rtk releases)." >&2
      exit 2
      ;;
  esac
fi

if [ -n "${RTK_LATEST_TAG:-}" ]; then
  TARGET_TAG="$RTK_LATEST_TAG"
  PUBLISHED_AT="${RTK_LATEST_PUBLISHED_AT:-}"
else
  command -v curl >/dev/null 2>&1 || { echo "upgrade-rtk: curl required to resolve the latest rtk release" >&2; exit 2; }
  command -v jq >/dev/null 2>&1 || { echo "upgrade-rtk: jq required to resolve the latest rtk release" >&2; exit 2; }
  RELEASE_JSON="$(curl -s --max-time 30 https://api.github.com/repos/rtk-ai/rtk/releases/latest)"
  TARGET_TAG="$(jq -r .tag_name <<< "$RELEASE_JSON")"
  PUBLISHED_AT="$(jq -r .published_at <<< "$RELEASE_JSON")"
  if [ -z "$TARGET_TAG" ] || [ "$TARGET_TAG" = "null" ]; then
    echo "upgrade-rtk: could not resolve the latest rtk release tag from the GitHub API" >&2
    exit 2
  fi
fi
TARGET_VERSION="${TARGET_TAG#v}"
if ! [[ "$TARGET_VERSION" =~ ^${VERSION_RE}$ ]]; then
  echo "upgrade-rtk: invalid release tag '$TARGET_TAG' -- expected a version like v0.44.0." >&2
  exit 2
fi

if ! is_newer "$TARGET_VERSION" "$CURRENT_VERSION"; then
  echo "upgrade-rtk: already current (installed $CURRENT_VERSION, latest $TARGET_VERSION) -- nothing to do."
  exit 0
fi

if [ -z "${RTK_LATEST_TAG:-}" ] || [ -n "$PUBLISHED_AT" ]; then
  ELIGIBLE_AT="$(jq -rn --arg at "$PUBLISHED_AT" '($at | fromdateiso8601) + 72 * 3600 | if . > now then todateiso8601 else "" end')" || { echo "upgrade-rtk: release $TARGET_TAG has no readable release date, so its age is unknown -- refusing to upgrade." >&2; exit 2; }
  if [ -n "$ELIGIBLE_AT" ]; then
    echo "upgrade-rtk: release $TARGET_TAG is under 72 hours old -- eligible at $ELIGIBLE_AT, nothing changed."
    exit 5
  fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
  echo "DRY upgrade-rtk: $RTK_BIN_PATH  $CURRENT_VERSION -> $TARGET_VERSION (tag $TARGET_TAG)"
  if [ "$BIN_OWNER" = "dpkg" ]; then
    echo "DRY would back up $RTK_BIN_PATH, install rtk_${TARGET_VERSION}-1_amd64.deb, smoke-test, and roll back on any failure."
  else
    echo "DRY would back up $RTK_BIN_PATH, download+verify $TARBALL_ASSET against checksums.txt, replace it in place, smoke-test, and roll back on any failure."
  fi
  exit 0
fi

INSTALL_DIR="${RTK_INSTALL_DIR:-$(tmpdir)}"
mkdir -p "$INSTALL_DIR"
BACKUP="$INSTALL_DIR/rtk.pre-upgrade.bak"
if ! cp -p "$RTK_BIN_PATH" "$BACKUP" 2>/dev/null && ! cp "$RTK_BIN_PATH" "$BACKUP"; then
  echo "upgrade-rtk: could not back up $RTK_BIN_PATH to $BACKUP -- refusing to upgrade without a backup." >&2
  exit 2
fi

restore_backup() {
  if cp -p "$BACKUP" "$RTK_BIN_PATH" 2>/dev/null || cp "$BACKUP" "$RTK_BIN_PATH" 2>/dev/null; then
    return 0
  fi
  if command -v sudo >/dev/null 2>&1 \
     && sudo -n cp -p "$BACKUP" "$RTK_BIN_PATH" 2>/dev/null; then
    return 0
  fi
  return 1
}

announce_rollback() {
  if restore_backup; then
    echo "upgrade-rtk: ROLLED BACK -- $RTK_BIN_PATH restored to $CURRENT_VERSION." >&2
    return 0
  fi
  echo "upgrade-rtk: ROLLBACK FAILED -- could NOT restore $RTK_BIN_PATH from $BACKUP." >&2
  echo "    The installed rtk may be broken or absent. Restore it by hand:" >&2
  echo "        sudo cp -p '$BACKUP' '$RTK_BIN_PATH'" >&2
  return 1
}

if [ -n "${RTK_DOWNLOAD_CMD:-}" ]; then
  if ! env RTK_TARGET_VERSION="$TARGET_VERSION" RTK_TARGET_TAG="$TARGET_TAG" \
        RTK_BIN_PATH="$RTK_BIN_PATH" RTK_INSTALL_DIR="$INSTALL_DIR" \
        sh -c "$RTK_DOWNLOAD_CMD"; then
    echo "upgrade-rtk: install step (RTK_DOWNLOAD_CMD) failed -- restoring the pre-upgrade backup." >&2
    announce_rollback
    exit 4
  fi
elif [ "$BIN_OWNER" = "dpkg" ]; then
  DEB_ASSET="rtk_${TARGET_VERSION}-1_amd64.deb"
  command -v sha256sum >/dev/null 2>&1 || { echo "upgrade-rtk: sha256sum required to verify $DEB_ASSET" >&2; exit 2; }
  DEB="$INSTALL_DIR/$DEB_ASSET"
  CHECKSUMS_FILE="$INSTALL_DIR/checksums.txt"
  if ! curl -fL --max-time 60 "https://github.com/rtk-ai/rtk/releases/download/${TARGET_TAG}/checksums.txt" -o "$CHECKSUMS_FILE"; then
    echo "upgrade-rtk: download of checksums.txt ($TARGET_TAG) failed -- $RTK_BIN_PATH was never touched." >&2
    exit 2
  fi
  if ! curl -fL --max-time 120 "https://github.com/rtk-ai/rtk/releases/download/${TARGET_TAG}/${DEB_ASSET}" -o "$DEB"; then
    echo "upgrade-rtk: download of $DEB_ASSET ($TARGET_TAG) failed -- $RTK_BIN_PATH was never touched." >&2
    exit 2
  fi
  EXPECTED_SUM="$(awk -v f="$DEB_ASSET" '$2==f{print $1; exit}' "$CHECKSUMS_FILE")"
  ACTUAL_SUM="$(sha256sum "$DEB" 2>/dev/null | awk '{print $1}')"
  if [ -z "$EXPECTED_SUM" ] || [ "$ACTUAL_SUM" != "$EXPECTED_SUM" ]; then
    echo "upgrade-rtk: $DEB_ASSET does not match checksums.txt ($TARGET_TAG) -- expected ${EXPECTED_SUM:-<no entry>}, got ${ACTUAL_SUM:-<none>}. Refusing to install; $RTK_BIN_PATH was never touched." >&2
    exit 4
  fi
  if ! (sudo -n apt install -y "$DEB"; exit "$?"); then
    echo "upgrade-rtk: 'sudo apt install' of the new rtk failed (or sudo needs a password -- NOPASSWD is not configured for this user) -- restoring the pre-upgrade backup." >&2
    announce_rollback
    exit 4
  fi
else
  command -v tar >/dev/null 2>&1 || { echo "upgrade-rtk: tar required to install the rtk release tarball" >&2; exit 2; }
  command -v sha256sum >/dev/null 2>&1 || { echo "upgrade-rtk: sha256sum required to verify the rtk release tarball" >&2; exit 2; }

  CHECKSUMS_FILE="$INSTALL_DIR/checksums.txt"
  TARBALL_FILE="$INSTALL_DIR/$TARBALL_ASSET"
  if ! curl -fL --max-time 60 "https://github.com/rtk-ai/rtk/releases/download/${TARGET_TAG}/checksums.txt" -o "$CHECKSUMS_FILE"; then
    echo "upgrade-rtk: download of checksums.txt ($TARGET_TAG) failed -- $RTK_BIN_PATH was never touched." >&2
    exit 2
  fi
  if ! curl -fL --max-time 120 "https://github.com/rtk-ai/rtk/releases/download/${TARGET_TAG}/${TARBALL_ASSET}" -o "$TARBALL_FILE"; then
    echo "upgrade-rtk: download of $TARBALL_ASSET ($TARGET_TAG) failed -- $RTK_BIN_PATH was never touched." >&2
    exit 2
  fi

  EXPECTED_SUM="$(awk -v f="$TARBALL_ASSET" '$2==f{print $1; exit}' "$CHECKSUMS_FILE" 2>/dev/null)"
  if [ -z "$EXPECTED_SUM" ]; then
    echo "upgrade-rtk: no checksum entry for $TARBALL_ASSET in checksums.txt ($TARGET_TAG) -- refusing to install an unverifiable binary. $RTK_BIN_PATH was never touched." >&2
    exit 4
  fi
  ACTUAL_SUM="$(sha256sum "$TARBALL_FILE" 2>/dev/null | awk '{print $1}')"
  if [ -z "$ACTUAL_SUM" ] || [ "$ACTUAL_SUM" != "$EXPECTED_SUM" ]; then
    echo "upgrade-rtk: checksum mismatch for $TARBALL_ASSET -- expected $EXPECTED_SUM, got ${ACTUAL_SUM:-<none>}. Refusing to install; $RTK_BIN_PATH was never touched." >&2
    exit 4
  fi

  EXTRACT_DIR="$INSTALL_DIR/extract"
  mkdir -p "$EXTRACT_DIR"
  if ! tar -xzf "$TARBALL_FILE" -C "$EXTRACT_DIR" rtk 2>/dev/null || [ ! -f "$EXTRACT_DIR/rtk" ]; then
    echo "upgrade-rtk: could not extract an 'rtk' binary from $TARBALL_ASSET -- $RTK_BIN_PATH was never touched." >&2
    exit 2
  fi
  chmod +x "$EXTRACT_DIR/rtk"

  RTK_BIN_DIR="$(dirname "$RTK_BIN_PATH")"
  REPLACE_TMP="$RTK_BIN_DIR/.rtk.upgrade.$$"
  if ! cp "$EXTRACT_DIR/rtk" "$REPLACE_TMP" 2>/dev/null; then
    echo "upgrade-rtk: could not stage the new binary in $RTK_BIN_DIR -- $RTK_BIN_PATH was never touched." >&2
    rm -f "$REPLACE_TMP" 2>/dev/null
    exit 2
  fi
  chmod +x "$REPLACE_TMP"
  # prim-ok: the staged binary is already chmod +x before the rename; atomic_write publishes mktemp's 0600, which would break the live path
  if ! mv -f "$REPLACE_TMP" "$RTK_BIN_PATH" 2>/dev/null; then
    echo "upgrade-rtk: atomic replace of $RTK_BIN_PATH failed -- restoring the pre-upgrade backup." >&2
    rm -f "$REPLACE_TMP" 2>/dev/null
    announce_rollback
    exit 4
  fi
fi

NEW_RAW="$("$RTK_BIN_PATH" --version 2>&1)"
NEW_RC=$?
NEW_VERSION="$(printf '%s\n' "$NEW_RAW" | grep -oE "$VERSION_RE" | head -1)"
if [ "$NEW_RC" -ne 0 ] || [ -z "$NEW_VERSION" ] || ! is_newer "$NEW_VERSION" "$CURRENT_VERSION"; then
  echo "upgrade-rtk: smoke test FAILED ('$RTK_BIN_PATH --version' -> rc=$NEW_RC, parsed='$NEW_VERSION', expected > $CURRENT_VERSION) -- restoring the pre-upgrade backup." >&2
  announce_rollback
  exit 4
fi

PROBE_DIR="$(tmpdir)"
: > "$PROBE_DIR/probe.txt"
if ! "$RTK_BIN_PATH" ls "$PROBE_DIR" >/dev/null 2>&1; then
  echo "upgrade-rtk: functional smoke test FAILED ('$RTK_BIN_PATH ls <tmpdir>' did not exit 0) -- restoring the pre-upgrade backup." >&2
  rm -rf "$PROBE_DIR"
  announce_rollback
  exit 4
fi
rm -rf "$PROBE_DIR"

echo "upgrade-rtk: OK -- $RTK_BIN_PATH  $CURRENT_VERSION -> $NEW_VERSION"
exit 0
