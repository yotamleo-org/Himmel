#!/usr/bin/env bash
# evidence: home-canary fails a runner that reads the bait file even when another read of it landed while the canary's atime probe was running.
# verify: fix
# mutate: scripts/ci/home-canary.sh::env_atime_before=0
# not-shown: the shard runner on a CI runner, and a noatime mount (https://man7.org/linux/man-pages/man8/mount.8.html) where only the log scan applies
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
canary="$PWD/scripts/ci/home-canary.sh"
[ -f "$canary" ] || { echo "setup: home-canary.sh absent"; exit 2; }

w=""
trap '[ -z "$w" ] || rm -rf "$w"' EXIT
for base in "${TMPDIR:?}" /dev/shm; do
    d=$(mktemp -d "$base/ev-13396.XXXXXX") || continue # prim-ok: private fixture dir
    : >"$d/probe"
    TZ=UTC touch -m -t 197001010016.40 "$d/probe"
    TZ=UTC touch -a -t 197001010000.00 "$d/probe"
    cat "$d/probe" >/dev/null
    if [ "$(stat -c %X "$d/probe" 2>/dev/null || stat -f %a "$d/probe")" != 0 ]; then w=$d; break; fi
    rm -rf "$d"
done
[ -n "$w" ] || { echo "setup: no scratch filesystem here tracks access times"; exit 2; }
mkdir -p "$w/bin" "$w/tmp" || { echo "setup: no fixture dirs"; exit 2; }

real_cat=$(command -v cat)
cat >"$w/bin/cat" <<EOF
#!/usr/bin/env bash
case "\${1:-}" in
  */atime-probe) grep -rqs HIMMEL_HONEYTOKEN "\${1%/*}" &&: >"$w/fired" ;;
esac
exec "$real_cat" "\$@"
EOF
chmod +x "$w/bin/cat"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\ngrep -rqs HIMMEL_HONEYTOKEN "$HOME"\nexit 0\n' >"$w/runner.sh"

echo "== one read of the bait during the atime probe, then the runner reads it again"
out="$(PATH="$w/bin:$PATH" TMPDIR="$w/tmp" bash "$canary" --runner "$w/runner.sh" 2>&1)"
rc=$?
printf '%s\n' "$out"
echo "canary exit $rc"
[ -e "$w/fired" ] || fail "the read during the probe never happened"
[ "$rc" = 1 ] || fail "the canary exited $rc, not 1"
grep -q 'was read (access time moved)' <<<"$out" || fail "the canary did not report the read"
echo "EVIDENCE-CLAIM holds"
