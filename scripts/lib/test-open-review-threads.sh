#!/usr/bin/env bash
# scripts/lib/test-open-review-threads.sh - suite for open-review-threads.sh
# the count and the names come from every page, the cursor is
# sent, a stuck or failed read is rc 1, and gh's {owner}/{repo} placeholders go
# through -F. Hermetic: a stub gh script runs the caller's own --jq on fixture
# JSON; no network. bash 3.2-safe.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/lib/open-review-threads.sh
. "$HERE/open-review-threads.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/open-review-threads-test.XXXXXX")" || { echo "FAIL: mktemp -d"; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails + 1)); fi; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] lacks [$3]"; fails=$((fails + 1)) ;; esac; }

th_node() { printf '{"isResolved":%s,"path":"%s","line":%s,"originalLine":%s,"comments":{"nodes":[{"author":{"login":"%s"},"createdAt":"%s"}]}}' "$@"; }
p1="" i=0
while [ "$i" -lt 100 ]; do
    p1="$p1${p1:+,}$(th_node true "docs/f$i.md" "$i" "$i" human 2026-11-09T04:00:00Z)"
    i=$((i + 1))
done
printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":true,"endCursor":"c1"},"nodes":[%s]}}}}}' "$p1" > "$tmp/page1.json"
printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":"c2"},"nodes":[%s,%s]}}}}}' \
    "$(th_node true README.md 1 1 human 2026-11-09T04:10:00Z)" \
    "$(th_node false scripts/jira/src/policy.ts null 88 coderabbitai 2026-11-09T05:07:51Z)" > "$tmp/page2.json"

cat > "$tmp/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/args.log"
q="" prev="" page=page1
for a in "$@"; do
    [ "$prev" = --jq ] && q=$a
    [ "$a" = c=c1 ] && page=page2
    prev=$a
done
case "${STUB_MODE:-ok}" in
    fail) echo "graphql boom" >&2; exit 1 ;;
    stuck) page=page1 ;;
    garbage) echo "not a page"; exit 0 ;;
esac
jq -r "$q" "$STUB_DIR/$page.json"
STUB
chmod +x "$tmp/gh"
export STUB_DIR="$tmp"

rc=0; out=$(open_review_threads octo demo 5053 "$tmp/gh") || rc=$?
check "a two-page read is rc 0" "$rc" 0
check "the count is summed over both pages (the open thread is on page 2)" "${out%%$'\n'*}" 1
contains "the page-2 thread is named, its line read from originalLine" "$out" "scripts/jira/src/policy.ts:88 by coderabbitai at 2026-11-09T05:07:51Z"
case "$out" in *README.md*|*docs/f*) check "no resolved thread is named" named none ;; *) check "no resolved thread is named" none none ;; esac
check "two pages were read" "$(wc -l < "$tmp/args.log" | tr -d ' ')" 2
contains "the second read sent page 1's cursor" "$(sed -n 2p "$tmp/args.log")" "c=c1"
contains "a plain owner goes through -f" "$(sed -n 1p "$tmp/args.log")" "-f o=octo"

: > "$tmp/args.log"
rc=0; open_review_threads '{owner}' '{repo}' 5053 "$tmp/gh" >/dev/null || rc=$?
check "placeholder owner/repo read rc 0" "$rc" 0
contains "gh's {owner} placeholder goes through -F" "$(sed -n 1p "$tmp/args.log")" "-F o={owner} -F r={repo}"

rc=0; STUB_MODE=stuck open_review_threads octo demo 5053 "$tmp/gh" >/dev/null || rc=$?
check "a cursor that does not advance is rc 1" "$rc" 1
rc=0; STUB_MODE=fail open_review_threads octo demo 5053 "$tmp/gh" >/dev/null || rc=$?
check "a failed query is rc 1" "$rc" 1
rc=0; STUB_MODE=garbage open_review_threads octo demo 5053 "$tmp/gh" >/dev/null || rc=$?
check "a malformed page is rc 1" "$rc" 1
rc=0; open_review_threads octo demo 05053 "$tmp/gh" >/dev/null || rc=$?
check "a PR number with a leading zero is rc 1" "$rc" 1

sil_node() {
    printf '{"id":"%s","isResolved":%s,"path":"%s","line":%s,"originalLine":%s,"comments":{"nodes":[{"author":{"login":"%s"},"createdAt":"2026-12-11T00:00:00Z"}]},"lastComments":{"nodes":[%s]}}' "$@"
}
auth() { printf '{"author":{"login":"%s"}}' "$1"; }
bot_auth() { printf '{"author":{"__typename":"Bot","login":"%s"}}' "$1"; }
ghost_auth() { printf '{"author":null}'; }
printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":"s"},"nodes":[%s,%s,%s,%s,%s,%s,%s,%s,%s]}}}}}' \
    "$(sil_node PRRT_silent true src/a.sh 10 10 coderabbitai "$(auth coderabbitai)")" \
    "$(sil_node PRRT_replied true src/b.sh 20 20 coderabbitai "$(auth coderabbitai),$(auth dev)")" \
    "$(sil_node PRRT_botchat true src/c.sh 30 30 coderabbitai "$(auth coderabbitai),$(auth coderabbitai),$(auth 'github-actions[bot]')")" \
    "$(sil_node PRRT_open false src/d.sh 40 40 coderabbitai "$(auth coderabbitai)")" \
    "$(sil_node PRRT_human true src/e.sh 50 50 dev "$(auth dev)")" \
    "$(sil_node PRRT_oldline true src/f.sh null 60 coderabbitai[bot] "$(auth 'coderabbitai[bot]')")" \
    "$(sil_node PRRT_ghost true src/g.sh 70 70 coderabbitai "$(auth coderabbitai),$(ghost_auth)")" \
    "$(sil_node PRRT_app true src/h.sh 80 80 coderabbitai "$(auth coderabbitai),$(bot_auth some-app)")" \
    "$(sil_node PRRT_window true src/i.sh 90 90 coderabbitai "$(auth 'github-actions[bot]')" | jq -c '.lastComments.totalCount = 9')" > "$tmp/silent.json"
cat > "$tmp/gh-silent" <<'STUB'
#!/usr/bin/env bash
q=""; prev=""
for a in "$@"; do [ "$prev" = --jq ] && q=$a; prev=$a; done
case "$*" in *"author{__typename login}"*) ;; *) exit 1 ;; esac
jq -r "$q" "$STUB_DIR/silent.json"
STUB
chmod +x "$tmp/gh-silent"

rc=0; out=$(silent_resolved_threads octo demo 7350 "$tmp/gh-silent") || rc=$?
check "silent read is rc 0" "$rc" 0
check "silent count is 6: resolved CR threads with no non-bot reply" "${out%%$'\n'*}" 6
contains "a window that shows 1 of 9 comments and no human reply fails closed and says so" "$out" "src/i.sh:90 thread PRRT_window (the last 1 of 9 comments show no reply)"
case "$out" in *"PRRT_silent ("*) check "a complete window carries no window note" noted none ;; *) check "a complete window carries no window note" none none ;; esac
contains "a reply from a deleted account is not an identifiable reply" "$out" "src/g.sh:70 thread PRRT_ghost"
contains "a Bot actor whose login has no [bot] suffix is not a reply" "$out" "src/h.sh:80 thread PRRT_app"
contains "a zero-reply resolved CR thread is named with path, line and id" "$out" "src/a.sh:10 thread PRRT_silent"
contains "bot-only chatter is not a reply" "$out" "src/c.sh:30 thread PRRT_botchat"
contains "a [bot] CR login with a null line reads originalLine" "$out" "src/f.sh:60 thread PRRT_oldline"
case "$out" in *PRRT_replied*) check "a thread with a human reply is not named" named none ;; *) check "a thread with a human reply is not named" none none ;; esac
case "$out" in *PRRT_open*|*PRRT_human*) check "an open thread and a human-authored thread are not named" named none ;; *) check "an open thread and a human-authored thread are not named" none none ;; esac
rc=0; STUB_MODE=fail silent_resolved_threads octo demo 7350 "$tmp/gh" >/dev/null || rc=$?
check "a failed silent read is rc 1" "$rc" 1

[ "$fails" -eq 0 ] && { echo "PASS: test-open-review-threads.sh"; exit 0; }
echo "FAIL: $fails case(s)"
exit 1
