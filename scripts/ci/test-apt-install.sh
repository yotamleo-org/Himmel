#!/usr/bin/env bash
# scripts/ci/test-apt-install.sh -- .github/scripts/apt-install.sh survives a
# stalled Ubuntu archive mirror: cached .debs first, a bounded
# retry against an alternate mirror second.
# shellcheck disable=SC2015
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HELPER="$ROOT/.github/scripts/apt-install.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-apt-install.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/apt-get" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
case "$1" in
  update) exit 0 ;;
  install)
    if grep -Ev '^[[:space:]]*#' "$STUB_SOURCES" | grep -m1 . | grep -q "${STUB_BAD:-primary.example}"; then
      if [ "${STUB_HANG:-0}" = 1 ]; then
        sleep "${STUB_HANG_SECS:-30}"
        : > "$STUB_LOG.survived"
      fi
      [ "${STUB_PRIMARY_OK:-0}" = 1 ] || exit 100
    fi
    [ "${STUB_ALL_FAIL:-0}" = 1 ] && exit 100
    exit 0 ;;
esac
STUB
chmod +x "$TMP/apt-get"

run_case() {
  local name="$1"; shift
  local d="$TMP/$name"
  mkdir -p "$d/archives"
  local stub_src="$d/ubuntu.sources" alt="alt.example"
  if [ "${FIXTURE:-}" = real ]; then
    printf '%s\n' '## Ubuntu distribution repository' '## See http://help.ubuntu.com/community/UpgradeNotes' \
      'Types: deb' "URIs: mirror+file:$d/apt-mirrors.txt" 'Suites: noble noble-updates' \
      'Components: main universe' > "$d/ubuntu.sources"
    printf 'http://azure.example/ubuntu/\tpriority:1\nhttp://archive.ubuntu.com/ubuntu/\tpriority:2\n' > "$d/apt-mirrors.txt"
    stub_src="$d/apt-mirrors.txt"
    [ "${FIXTURE_ALT+set}" = set ] && alt="$FIXTURE_ALT"
  else
    echo "deb http://primary.example/ubuntu noble main" > "$d/ubuntu.sources"
  fi
  : > "$d/log"
  out="$(env APT_GET="$TMP/apt-get" APT_SUDO= APT_ARCHIVES="$d/archives" \
    APT_SOURCES_FILES="$d/ubuntu.sources" APT_ALT_MIRROR="$alt" \
    APT_T_CACHED=5 APT_T_PLAIN=5 APT_T_ALT=5 \
    STUB_LOG="$d/log" STUB_SOURCES="$stub_src" "$@" \
    bash "$HELPER" ffmpeg at 2>&1)"
  rc=$?
  log="$(cat "$d/log")"
  src="$(cat "$d/ubuntu.sources")"
  mirrors="$(cat "$d/apt-mirrors.txt" 2>/dev/null)"
}

if [ ! -f "$HELPER" ]; then
  bad "helper $HELPER missing"
  echo "$fails failed" >&2
  exit 1
fi

mkdir -p "$TMP/c1/archives"; touch "$TMP/c1/archives/ffmpeg_1.deb"
echo "deb http://primary.example/ubuntu noble main" > "$TMP/c1/ubuntu.sources"; : > "$TMP/c1/log"
out="$(env APT_GET="$TMP/apt-get" APT_SUDO= APT_ARCHIVES="$TMP/c1/archives" \
  APT_SOURCES_FILES="$TMP/c1/ubuntu.sources" APT_ALT_MIRROR=alt.example \
  STUB_LOG="$TMP/c1/log" STUB_SOURCES="$TMP/c1/ubuntu.sources" STUB_PRIMARY_OK=1 \
  bash "$HELPER" ffmpeg at 2>&1)"; rc=$?
[ "$rc" -eq 0 ] && grep -q -- '--no-download' "$TMP/c1/log" && [ "$(wc -l < "$TMP/c1/log")" -eq 1 ] \
  && ok "cache hit installs with --no-download in one call" || bad "cache hit (rc=$rc log=$(cat "$TMP/c1/log"))"

run_case c2 STUB_PRIMARY_OK=1
[ "$rc" -eq 0 ] && ! grep -q -- '--no-download' <<<"$log" && grep -q primary.example <<<"$src" \
  && ok "cache miss + healthy primary: plain install, mirror untouched" || bad "healthy primary (rc=$rc)"
[ ! -e "$TMP/c2/archives/partial" ] \
  && ok "partial/ is removed on exit so the cache save can read the directory" || bad "partial/ left behind"

run_case c3
[ "$rc" -eq 0 ] && grep -q alt.example <<<"$src" && grep -q '^update' <<<"$log" \
  && ok "failing primary falls back to the alternate mirror" || bad "fallback (rc=$rc src=$src)"

run_case c4 STUB_HANG=1
[ "$rc" -eq 0 ] && grep -q alt.example <<<"$src" \
  && ok "hanging primary is cut by the timeout, alternate mirror used" || bad "hang (rc=$rc)"

run_case c5 STUB_ALL_FAIL=1
n="$(grep -c 'apt-install: FAILED' <<<"$out")"
failed_line="$(grep 'apt-install: FAILED' <<<"$out")"
[ "$rc" -ne 0 ] && [ "$n" -eq 1 ] && grep -q 'alt.example' <<<"$failed_line" \
  && grep -q 'ffmpeg at' <<<"$failed_line" \
  && ok "total failure prints one line naming mirror and packages" || bad "final failure (rc=$rc n=$n out=$out)"

FIXTURE=real STUB_BAD=azure.example run_case c6a
first_mirror="$(head -n 1 <<<"$mirrors")"
[ "$rc" -eq 0 ] && grep -q 'alt.example' <<<"$first_mirror" && ! grep -q 'azure.example' <<<"$mirrors" \
  && grep -q 'help.ubuntu.com' <<<"$src" && grep -q 'azure.example' <<<"$out" && ! grep -q 'help.ubuntu.com' <<<"$out" \
  && ok "mirror+file: primary is the first listed mirror and the list is rewritten" \
  || bad "real-runner fallback (rc=$rc first=$first_mirror out=$out)"
FIXTURE=real STUB_BAD=azure.example STUB_ALL_FAIL=1 run_case c6b
failed_line="$(grep 'apt-install: FAILED' <<<"$out")"
[ "$rc" -ne 0 ] && grep -q 'mirrors=azure.example,alt.example ' <<<"$failed_line" \
  && ok "real-runner failure line names the listed mirror, not a comment URL" || bad "real-runner failure line ($failed_line)"

FIXTURE=real FIXTURE_ALT='' STUB_BAD=azure.example STUB_ALL_FAIL=1 run_case c7a
grep -q 'mirrors=azure.example,archive.ubuntu.com ' <<<"$out" \
  && ok "default alternate is archive.ubuntu.com" || bad "default alt ($out)"
printf '%s\n' 'Types: deb' "URIs: mirror+file:$TMP/c7b/apt-mirrors.txt" > "$TMP/c7b.sources"
mkdir -p "$TMP/c7b/archives"; printf 'http://archive.ubuntu.com/ubuntu/\tpriority:1\n' > "$TMP/c7b/apt-mirrors.txt"; : > "$TMP/c7b/log"
out="$(env APT_GET="$TMP/apt-get" APT_SUDO= APT_ARCHIVES="$TMP/c7b/archives" APT_SOURCES_FILES="$TMP/c7b.sources" \
  APT_T_PLAIN=5 APT_T_ALT=5 STUB_LOG="$TMP/c7b/log" STUB_SOURCES="$TMP/c7b/apt-mirrors.txt" STUB_BAD=archive.ubuntu.com STUB_ALL_FAIL=1 \
  bash "$HELPER" ffmpeg 2>&1)"
grep -q 'mirrors=archive.ubuntu.com,us.archive.ubuntu.com ' <<<"$out" \
  && ok "primary archive.ubuntu.com gets a different default alternate" || bad "distinct default alt ($out)"

SECONDS=0
run_case c8 STUB_HANG=1 STUB_HANG_SECS=8 APT_T_PLAIN=1
[ "$rc" -eq 0 ] && [ ! -e "$TMP/c8/log.survived" ] && [ "$SECONDS" -lt 6 ] \
  && ok "hung install is killed by the timeout (not waited out)" || bad "timeout (rc=$rc elapsed=${SECONDS}s survived=$([ -e "$TMP/c8/log.survived" ] && echo yes || echo no))"

mkdir -p "$TMP/bsdsed" "$TMP/c9"
REAL_SED="$(command -v sed)"
cat > "$TMP/bsdsed/sed" <<STUB
#!/bin/sh
case "\$1" in -i*) echo "sed: 1: \"\$3\": extra characters at the end of h command" >&2; exit 1 ;; esac
exec "$REAL_SED" "\$@"
STUB
chmod +x "$TMP/bsdsed/sed"
echo operator-backup > "$TMP/c9/ubuntu.sources.bak"
run_case c9 PATH="$TMP/bsdsed:$PATH"
[ "$rc" -eq 0 ] && grep -q alt.example <<<"$src" && ! grep -q 'extra characters' <<<"$out" \
  && [ "$(cat "$TMP/c9/ubuntu.sources.bak" 2>/dev/null)" = operator-backup ] \
  && ok "mirror rewrite avoids in-place sed and leaves an existing .bak untouched" || bad "BSD sed rewrite (rc=$rc src=$src out=$out)"

mkdir -p "$TMP/bsdre" "$TMP/c10"
{
  echo '#!/bin/sh'
  echo "REAL_SED='$REAL_SED'"
  cat <<'STUB'
n=$#
while [ "$n" -gt 0 ]; do
  a="$1"; shift
  case "$a" in *'\?'*) a="$(printf '%s' "$a" | "$REAL_SED" 's/\\?/?/g')" ;; esac
  set -- "$@" "$a"; n=$((n - 1))
done
exec "$REAL_SED" "$@"
STUB
} > "$TMP/bsdre/sed"
chmod +x "$TMP/bsdre/sed"
run_case c10 PATH="$TMP/bsdre:$PATH"
[ "$rc" -eq 0 ] && grep -q alt.example <<<"$src" && ! grep -q 'http://primary' <<<"$out" \
  && ok "host parse works without GNU-only sed regex (BSD literal \\?)" || bad "BSD sed regex (rc=$rc src=$src out=$out)"

mkdir -p "$TMP/c11/node_modules/.bin" "$TMP/c11/archives" "$TMP/c11/bin"
printf '#!/bin/sh\nexec "$@"\n' > "$TMP/c11/bin/sudo"; chmod +x "$TMP/c11/bin/sudo"
awk '/- name: Provision Chromium/ {f=1; next} f && /^      - / {exit}
  f && sub(/^        run: /, "") {if ($0 == "|") {r=1; next} print; exit}
  r {sub(/^          /, ""); print}' "$ROOT/.github/workflows/config-ui-e2e.yml" > "$TMP/c11/step.sh"
cat > "$TMP/c11/node_modules/.bin/playwright" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  'install --with-deps chromium') "$APT_GET" install -y --no-install-recommends fonts-unifont libnss3 ;;
  'install-deps --dry-run chromium')
    [ "${STUB_NONE_MISSING:-0}" = 0 ] || { echo 'All system dependencies are installed.'; exit 0; }
    [ "${STUB_STALE:-0}" = 0 ] || grep -q '^update' "$STUB_LOG" || { echo "'apt-get install -s' exited with code 100" >&2; exit 1; }
    printf '%s\n' 'Missing system dependencies (2):' '  fonts-unifont' '  libnss3'
    exit 1 ;;
  *) exit 64 ;;
esac
STUB
chmod +x "$TMP/c11/node_modules/.bin/playwright"
echo "deb http://primary.example/ubuntu noble main" > "$TMP/c11/ubuntu.sources"; : > "$TMP/c11/log"
provision() {
  out="$(cd "$TMP/c11" && env PATH="$TMP/c11/bin:$TMP:$PATH" GITHUB_WORKSPACE="$ROOT" APT_GET="$TMP/apt-get" APT_SUDO= APT_ARCHIVES="$TMP/c11/archives" \
    APT_SOURCES_FILES="$TMP/c11/ubuntu.sources" APT_ALT_MIRROR=alt.example APT_T_PLAIN=1 APT_T_ALT=5 \
    STUB_LOG="$TMP/c11/log" STUB_SOURCES="$TMP/c11/ubuntu.sources" STUB_HANG=1 STUB_HANG_SECS=4 "$@" \
    bash -e step.sh 2>&1)"; rc=$?
}
provision STUB_NONE_MISSING=1
[ -s "$TMP/c11/step.sh" ] && [ "$rc" -eq 0 ] && [ ! -s "$TMP/c11/log" ] \
  && ok "config-ui e2e: apt is not called when no browser package is missing" || bad "config-ui e2e nothing missing (rc=$rc out=$out)"
: > "$TMP/c11/log"
provision STUB_STALE=1 STUB_HANG=0 STUB_PRIMARY_OK=1
[ "$rc" -eq 0 ] && [ "$(sed 's/ .*//' "$TMP/c11/log" | tr '\n' ' ')" = 'update install ' ] \
  && ok "config-ui e2e: an old package index is refreshed before the packages are named" || bad "config-ui e2e old index (rc=$rc out=$out log=$(cat "$TMP/c11/log"))"
: > "$TMP/c11/log"
provision
[ "$rc" -eq 0 ] && [ ! -e "$TMP/c11/log.survived" ] && [ "$(grep -c '^install .* fonts-unifont libnss3$' "$TMP/c11/log")" -eq 2 ] \
  && ok "config-ui e2e: a slow mirror is cut and the browser packages come from the other one" || bad "config-ui e2e provision (rc=$rc out=$out log=$(cat "$TMP/c11/log"))"

limits="$(awk '/- name: Provision Chromium/ {f=1; next} f && /^      - / {exit}
  f && /timeout-minutes:/ {cap=$2 * 60} f && /APT_T_PLAIN:/ {plain=$2} f && /APT_T_ALT:/ {alt=$2}
  f && /timeout -k 10 [0-9]+ apt-get update/ {match($0, /-k 10 [0-9]+/); update=substr($0, RSTART + 6, RLENGTH - 6)}
  END {print cap + 0, plain + 0, alt + 0, update + 0}' "$ROOT/.github/workflows/config-ui-e2e.yml")"
read -r cap plain alt update <<< "$limits"
[ "$plain" -gt 0 ] && [ $((plain + 10)) -le 75 ] && [ "$alt" -gt 0 ] && [ "$update" -gt 0 ] && [ "$cap" -le 300 ] && [ $((update + plain + 2 * alt + 40)) -lt "$cap" ] \
  && ok "config-ui e2e: every try ends within the step's own limit of 5 minutes" || bad "config-ui e2e limits (cap plain alt update: $limits)"

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1
