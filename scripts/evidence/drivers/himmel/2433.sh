#!/usr/bin/env bash
# evidence: upstream-watch.sh resolves the handover registry bucket and writes the delta report on a node-free PATH using jq and stat
# verify: fix
# mutate: scripts/upstreams/upstream-watch.sh::target_norm="$HIMMEL_ROOT_FOR_BUCKET"
# not-shown: live GitHub API (https://cli.github.com/manual/gh_api) and Telegram bridge; gh, curl, bun and secret-tool are local stubs and PATH excludes node
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD/scripts"
[ -f "$src/upstreams/upstream-watch.sh" ] || fail "upstream-watch.sh missing"

w=$(mktemp -d "${TMPDIR:?}/ev-2433.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/upstreams" "$w/lib" "$w/root" "$w/handover" "$w/home/.himmel" "$w/bin" || fail "no fixture dirs"
cp "$src/upstreams/upstream-watch.sh" "$w/upstreams/upstream-watch.sh" || fail "copy script"
for lib in "$src"/lib/*.sh; do
  [ "${lib##*/}" != gh-read.sh ] || continue
  ln -s "$lib" "$w/lib/${lib##*/}" || fail "link lib"
done
printf '. %q\n' "$src/lib/gh-read.sh" > "$w/lib/gh-read.sh"
printf '_ghr_fetch() {\n  printf "end"\n}\n' >> "$w/lib/gh-read.sh"

real_bash=$(command -v bash) || fail "no bash"
for tool in bash sh jq tr dirname git stat awk date mkdir rm cat cp mv mktemp head tail chmod basename grep cut sed sort uniq wc env touch uname id ls find sleep; do
  tpath=$(command -v "$tool" 2>/dev/null) || fail "missing tool $tool"
  printf '#!%s\nexec "%s" "$@"\n' "$real_bash" "$tpath" > "$w/bin/$tool"
  chmod +x "$w/bin/$tool"
done
for opt in flock perl timeout gtimeout; do  # prim-ok: wraps host binaries onto node-free PATH
  if tpath=$(command -v "$opt" 2>/dev/null); then
    printf '#!%s\nexec "%s" "$@"\n' "$real_bash" "$tpath" > "$w/bin/$opt"
    chmod +x "$w/bin/$opt"
  fi
done
printf '#!/bin/sh\nexit 0\n' > "$w/bin/curl"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/bun"
printf '#!/bin/sh\nexit 1\n' > "$w/bin/secret-tool"
chmod +x "$w/bin/curl" "$w/bin/bun" "$w/bin/secret-tool"

cat > "$w/bin/gh" <<'FAKE'
#!/bin/sh
if [ "$1" = api ] && [ "$2" = -i ]; then
  printf 'HTTP/2 200\nx-ratelimit-remaining: 5000\nx-ratelimit-limit: 5000\nx-ratelimit-reset: 1999999999\n\n{}\n'
  exit 0
fi
if [ "$1" = api ] && [ "$2" = user ]; then echo me; exit 0; fi
if [ "$1" = api ]; then
  case "$2" in
    search/issues\?*is%3Apr*)
      printf 'HTTP/2 200\n\n{"items":[{"repository_url":"https://api.github.com/repos/acme/widget","number":12,"title":"fix thing","html_url":"https://github.com/acme/widget/pull/12","updated_at":"2026-08-01T00:00:00Z","state":"open"}],"incomplete_results":false}\n'
      exit 0 ;;
    search/issues\?*)
      printf 'HTTP/2 200\n\n{"items":[],"incomplete_results":false}\n'
      exit 0 ;;
    *) exit 0 ;;
  esac
fi
if [ "$1" = pr ] && [ "$2" = view ]; then
  printf '{"headRefOid":"deadbeef","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","state":"OPEN","updatedAt":"2026-08-01T00:00:00Z","title":"fix thing","url":"https://github.com/acme/widget/pull/12","comments":[],"reviews":[]}\n'
  exit 0
fi
exit 0
FAKE
chmod +x "$w/bin/gh"

jq -n --arg path "$w/root" '{repos:{himmel:{path:$path,user:"testuser",bucket_name:"himmel"}}}' > "$w/registry.json"

rc=0
out=$(UPSTREAM_WATCH_GH="$w/bin/gh" UPSTREAM_WATCH_STATE_DIR="$w/state" UPSTREAM_WATCH_HIMMEL_ROOT="$w/root" \
  HANDOVER_DIR="$w/handover" HANDOVER_REGISTRY="$w/registry.json" HOME="$w/home" HIMMEL_CONFIG_DIR="$w/home/.himmel" \
  HIMMEL_QUOTA_DIR="$w/quota" UPSTREAM_WATCH_SLEEP="$w/bin/sleep" GH_TOKEN=fixture_main GITHUB_TOKEN=fixture_main \
  CREDENTIALS_DIRECTORY="" PATH="$w/bin" "$real_bash" "$w/upstreams/upstream-watch.sh" 2>&1) || rc=$?
echo "rc=$rc"
[ -z "$out" ] || printf '%s\n' "$out"
[ "$rc" -eq 10 ] || fail "expected exit 10 on node-free PATH, got $rc"
rep=$(find "$w/handover/testuser/himmel/specs/reports" -maxdepth 1 -name 'upstream-watch-*.md' 2>/dev/null | head -n 1)
[ -f "$rep" ] || fail "report file was not written"
echo "EVIDENCE-CLAIM holds"
