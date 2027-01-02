#!/usr/bin/env bash
# Promise: a published security fault in a bun.lock would stay unknown, or its issue would close while the fault is still there
# shellcheck disable=SC2016
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
SCRIPT="$ROOT/scripts/ci/bun-audit-issues.sh"
. "$ROOT/scripts/lib/prim.sh" || exit 1
W="$(tmpdir)" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0
yes() { if eval "$2"; then echo "ok - $1"; else echo "FAIL - $1: rc=$rc"; cat "$W/out" "$W/writes"; fails=$((fails + 1)); fi; }

mkdir -p "$W/bin" "$W/repo/a" "$W/repo/b"
cat > "$W/bin/bun" <<'SH'
#!/usr/bin/env bash
cat report
[ "$(cat report)" = '{}' ]
SH
cat > "$W/bin/gh" <<'SH'
#!/usr/bin/env bash
if [ "$1 $2" = "issue list" ]; then case "$*" in *"--app github-actions"*) ;; *) exit 1 ;; esac; [ ! -e "$STAND/list-fails" ] || exit 1; cat "$STAND/open"; exit 0; fi
printf '%s|' "$@" >> "$STAND/writes"
echo >> "$STAND/writes"
SH
chmod +x "$W/bin/bun" "$W/bin/gh"
export STAND="$W" PATH="$W/bin:$PATH"
git -C "$W/repo" init -q
touch "$W/repo/a/bun.lock" "$W/repo/b/bun.lock"
git -C "$W/repo" add a/bun.lock b/bun.lock
audit() { : > "$W/writes"; bash "$SCRIPT" "$W/repo" > "$W/out" 2>&1; rc=$?; }
fault='{"minimist":[{"url":"https://github.com/advisories/GHSA-aaaa-bbbb-cccc","severity":"critical","vulnerable_versions":"<1.2.6"}]}'
title='critical security fault in minimist, used in a (GHSA-aaaa-bbbb-cccc)'

echo '{}' > "$W/repo/a/report"
echo '{}' > "$W/repo/b/report"
: > "$W/open"
audit
yes "without a fault nothing is written" '[ "$rc" = 0 ] && [ ! -s "$W/writes" ]'
echo "$fault" > "$W/repo/a/report"
audit
yes "a fault opens one issue that names package, folder and advisory" '[ "$rc" = 0 ] && [ "$(grep -c "^issue|create" "$W/writes")" = 1 ] && grep -Fq -- "--title|$title|" "$W/writes"'
echo '{"minimist":[{"url":"https://github.com/advisories/GHSA-aaaa-bbbb-cccc","severity":"critical","vulnerable_versions":"<1.2.6 @someone [x](http://y)"}]}' > "$W/repo/a/report"
audit
yes "text in an advisory mentions nobody and links nowhere" '[ "$rc" = 0 ] && [ "$(grep -c "^issue|create" "$W/writes")" = 1 ] && ! grep -Eq "@|\[|\(http" "$W/writes"'
r='{"url":"https://github.com/advisories/GHSA-aaaa-bbbb-cccc","severity":"critical","vulnerable_versions"'
echo "{\"minimist\":[$r:\"<1.2.6\"},$r:\"<0.9\"}]}" > "$W/repo/a/report"
audit
yes "one fault in two version ranges opens one issue" '[ "$rc" = 0 ] && [ "$(grep -c "^issue|create" "$W/writes")" = 1 ]'
echo '{"minimist":[{"url":"https://example.com/x","severity":"critical","vulnerable_versions":"<1.2.6"}]}' > "$W/repo/a/report"
audit
yes "an advisory at another address is an error and writes nothing" '[ "$rc" = 1 ] && [ ! -s "$W/writes" ]'
echo "$fault" > "$W/repo/a/report"
printf '7\t%s\n' "$title" > "$W/open"
audit
yes "a fault with an open issue opens no second one and closes nothing" '[ "$rc" = 0 ] && ! grep -q "^issue" "$W/writes"'
echo '' > "$W/repo/b/report"
echo '{}' > "$W/repo/a/report"
audit
yes "an audit without a report is an error and closes nothing" '[ "$rc" = 1 ] && [ ! -s "$W/writes" ]'
echo '{}' > "$W/repo/b/report"
touch "$W/list-fails"
audit
yes "a failed read of the issues is an error and writes nothing" '[ "$rc" = 1 ] && [ ! -s "$W/writes" ]'
rm "$W/list-fails"
audit
yes "the issue of a fault that is gone is closed" '[ "$rc" = 0 ] && grep -q "^issue|close|7|" "$W/writes"'

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "all cases passed"
