#!/usr/bin/env bash
# evidence: a resolved CodeRabbit review thread with no reply is refused by the thread gate, and a resolved thread that carries a reply passes.
# not-shown: a live pull request on GitHub, which the PR's own check-ci and ready-check runs cover
# not-shown: the exit-code wiring of check-ci.sh and the 3b line of ready-check.sh, which their shell suites cover
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12689.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME"

cat > "$w/reply.json" <<'JSON'
{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[
 {"id":"PRRT_silent","isResolved":true,"path":"scripts/state/db.sh","line":88,"originalLine":88,
  "comments":{"nodes":[{"author":{"login":"coderabbitai"},"createdAt":"2026-12-11T10:00:00Z"}]},
  "lastComments":{"nodes":[{"author":{"login":"coderabbitai"}}]}},
 {"id":"PRRT_replied","isResolved":true,"path":"scripts/state/db.sh","line":120,"originalLine":120,
  "comments":{"nodes":[{"author":{"login":"coderabbitai"},"createdAt":"2026-12-11T10:00:00Z"}]},
  "lastComments":{"nodes":[{"author":{"login":"coderabbitai"}},{"author":{"login":"dev"}}]}}
]}}}}}
JSON

# shellcheck disable=SC2329  # called by name through the gh command words of silent_resolved_threads
fixture_gh() {
    local q="" prev="" a
    for a in "$@"; do [ "$prev" = --jq ] && q="$a"; prev="$a"; done
    jq -r "$q" "$w/reply.json"
}

echo "== 1. the thread gate reads one pull request with two resolved CodeRabbit threads"
echo "   PRRT_silent  scripts/state/db.sh:88   resolved, CodeRabbit comment only"
echo "   PRRT_replied scripts/state/db.sh:120  resolved, CodeRabbit comment plus a reply from dev"

echo
echo "== 2. check-ci reads the resolved threads that carry no reply"
# shellcheck disable=SC1091
. "$src/scripts/lib/open-review-threads.sh" || fail "setup: open-review-threads.sh"
if declare -F silent_resolved_threads >/dev/null; then
    out="$(silent_resolved_threads octo demo 7350 fixture_gh)"
    rc=$?
else
    out="0"; rc=0
    echo "   no silent-resolve read exists here"
fi
count="${out%%$'\n'*}"
echo "   read rc=$rc, threads with no reply: $count"
case "$out" in *$'\n'*) printf '%s' "${out#*$'\n'}" | sed '/^$/d; s/$/ |/' ;; esac

echo
echo "== 3. ready-check judges the same threads from its PR snapshot"
snap="$(jq -c '.data.repository.pullRequest' "$w/reply.json")"
if [ -n "${RT_SILENT_JQ:-}" ]; then
    rows="$(printf '%s' "$snap" | jq -r ".reviewThreads.nodes[] | select($RT_SILENT_JQ) | \"   \(.path):\(.line) thread \(.id) |\"")"
else
    rows=""
    echo "   no silent-resolve predicate exists here"
fi
if [ -n "$rows" ]; then echo "   [FAIL] 3b. resolved CodeRabbit thread(s) with no reply"; printf '%s\n' "$rows"; else echo "   [PASS] threads"; fi

bad=""
case "$out" in *PRRT_silent*) ;; *) bad="$bad zero-reply-thread-not-refused-by-check-ci" ;; esac
case "$out" in *PRRT_replied*) bad="$bad replied-thread-refused-by-check-ci" ;; esac
case "$rows" in *PRRT_silent*) ;; *) bad="$bad zero-reply-thread-not-refused-by-ready-check" ;; esac
case "$rows" in *PRRT_replied*) bad="$bad replied-thread-refused-by-ready-check" ;; esac

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
