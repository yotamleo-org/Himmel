#!/usr/bin/env bash
# evidence: a resolved CodeRabbit thread with no reply is refused by the thread gate and one with a reply passes, and the CR ledger recorder records no disposition for a thread whose cut reply window holds only chatter, keeps a follow-up through later chatter, and says when a Fixed at reply claims a fix no commit backs.
# not-shown: a live pull request and live review-thread reads on GitHub, and the exit-code wiring of check-ci.sh and ready-check.sh, which their shell suites cover
# mutate: scripts/cr/cr-thread-recorder.sh::if (incomplete && !followup && !disposed) { verdict = ""; reason = "thread resolved with no later commit; the reply read was incomplete, so silence is not proven"; }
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
echo "== 4. the CR ledger recorder reads a merged pull request whose resolved threads carry replies"
SUT="$src/scripts/cr/cr-thread-recorder.sh"
mkdir -p "$w/fix"
LEDGER="$w/ledger.jsonl"; : > "$LEDGER"
cat > "$w/gh" <<'SHIM'
#!/usr/bin/env bash
case "$1 $2" in
  "repo view") echo "o/r"; exit 0 ;;
  "pr list") echo 5; exit 0 ;;
esac
case "$1:$2" in
  api:graphql) cat "$FIX/pr-5.json"; exit 0 ;;
  api:repos/o/r/pulls/*/reviews) echo '[]'; exit 0 ;;
esac
echo "shim: unexpected gh $*" >&2
exit 1
SHIM
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/fakesleep"
chmod +x "$w/gh" "$w/fakesleep"
rthread() {
    jq -n --arg id "$1" --arg title "$2" --argjson total "$3" --argjson rep "$4" '
      {author:{login:"coderabbitai"},createdAt:"2026-10-20T09:30:00Z",originalCommit:{oid:"2222222222222222222222222222222222222222"},
       body:("_⚠️ Potential issue_ | _🟠 Major_\n\n**"+$title+"**\n\nbecause reasons.")} as $root
      | {id:$id,isResolved:true,isOutdated:false,path:"a.sh",line:10,originalLine:10,resolvedBy:{login:"dev"},
         comments:{nodes:[$root]},lastComments:{totalCount:$total,nodes:([$root|{author,body}]+$rep)}}'
}
{
    rthread T1 'Chatter in a cut window' 40 '[{"author":{"login":"dev"},"body":"thanks, looking"}]'
    rthread T2 'Follow-up then chatter' 3 '[{"author":{"login":"dev"},"body":"Follow-up: ACME-9."},{"author":{"login":"dev"},"body":"thanks all"}]'
    rthread T3 'Follow-up then fixed claim' 3 '[{"author":{"login":"dev"},"body":"Follow-up: ACME-9."},{"author":{"login":"dev"},"body":"Fixed at abc1234."}]'
} | jq -s 'map(.id = "5:" + .id)' > "$w/fix/nodes.json"
jq -n --slurpfile nodes "$w/fix/nodes.json" '{data:{rateLimit:{cost:1,remaining:4000,resetAt:"2030-01-01T00:00:00Z"},
  repository:{pullRequest:{number:5,state:"MERGED",mergedAt:"2026-10-20T10:00:00Z",headRefName:"feat/x",
    headRefOid:"1111111111111111111111111111111111111111",commits:{nodes:[{commit:{committedDate:"2026-10-20T09:00:00Z"}}]},
    reviewThreads:{pageInfo:{hasNextPage:false,endCursor:null},nodes:$nodes[0]}}}}}' > "$w/fix/pr-5.json"
FIX="$w/fix" GH_CMD="$w/gh" CR_LEDGER="$LEDGER" CR_RECORDER_REPO="o/r" CR_RECORDER_SLEEP_CMD="$w/fakesleep" \
    bash "$SUT" 5 >"$w/rec.out" 2>&1
echo "   recorder rc=$?"
row() { grep "\"thread_id\":\"5:$1\"" "$LEDGER" | head -1; }
echo "   a cut window with only chatter: $(row T1 | jq -r '"verdict=[" + .verdict + "] " + (.reason // "")')"
echo "   a follow-up then chatter:       $(row T2 | jq -r '"verdict=[" + .verdict + "] " + (.deferred_to // "")')"
echo "   a follow-up then Fixed at:      $(row T3 | jq -r '"verdict=[" + .verdict + "] " + (.reason // "")')"
[ -n "$(row T1)" ] && [ "$(row T1 | jq -r '.verdict')" = "" ] || bad="$bad cut-window-chatter-recorded-a-verdict"
[ "$(row T2 | jq -r '[.verdict,.deferred_to]|join(" ")')" = "deferred ACME-9" ] || bad="$bad chatter-cleared-the-follow-up"
[ "$(row T3 | jq -r '.reason | test("claims a fix")')" = "true" ] || bad="$bad fixed-claim-not-in-reason"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
