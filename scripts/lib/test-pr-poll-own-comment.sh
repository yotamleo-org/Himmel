#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
H="$HERE/pr-poll-own-comment.sh"
POLL="$HERE/../t3/pr-transition-poll.mjs"
T="$(mktemp -d -t pr-poll-own-comment-test.XXXXXX)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
export PR_POLL_STATE_DIR="$T/pp"
L="$PR_POLL_STATE_DIR/own-comments.tsv"
col0() { [ -f "$L" ] && cut -f1 "$L" | tr '\n' ' ' || true; }
fresh() { rm -rf "$T/pp"; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

fresh
bash "$H" record "https://github.com/o/r/pull/1#issuecomment-111" src 1 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(col0)" = "111 " ] && ok "issuecomment url" || bad "issuecomment url: $(col0)"

fresh
bash "$H" record "https://github.com/o/r/pull/1#pullrequestreview-222" 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(col0)" = "222 " ] && ok "pullrequestreview url" || bad "pullrequestreview url: $(col0)"

fresh
bash "$H" record "https://github.com/o/r/pull/1#discussion_r333" 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(col0)" = "333 " ] && ok "discussion url" || bad "discussion url: $(col0)"

fresh
bash "$H" record "https://api.github.com/repos/o/r/issues/comments/444" 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(col0)" = "444 " ] && ok "issues/comments api url" || bad "issues/comments api url: $(col0)"

fresh
bash "$H" record "https://api.github.com/repos/o/r/pulls/comments/555" 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(col0)" = "555 " ] && ok "pulls/comments api url" || bad "pulls/comments api url: $(col0)"

fresh
bash "$H" record "$(printf 'noise line\nhttps://github.com/o/r/pull/9#issuecomment-666\n')" 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(col0)" = "666 " ] && ok "multi-line stdout" || bad "multi-line stdout: $(col0)"

fresh
bash "$H" record '{"id":777,"node_id":"PRR_kwDOAbc123","body":"x"}' 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(col0)" = "777 PRR_kwDOAbc123 " ] && ok "json id + node_id" || bad "json id + node_id: $(col0)"

fresh
bash "$H" record --json '{"id":778}' 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(col0)" = "778 " ] && ok "--json flag" || bad "--json flag: $(col0)"

fresh
bash "$H" record 888 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(col0)" = "888 " ] && ok "raw numeric id" || bad "raw numeric id: $(col0)"

fresh
bash "$H" record IC_kwDOAbcdef 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(col0)" = "IC_kwDOAbcdef " ] && ok "raw graphql node id" || bad "raw graphql node id: $(col0)"

for garbage in "" "   " "hello world" "no id here" "{" '{"foo":1}' "https://github.com/o/r/pull/1"; do
  fresh
  bash "$H" record "$garbage" >/dev/null 2>&1; rc=$?
  { [ "$rc" -ne 0 ] && [ ! -s "$L" ]; } && ok "rejects garbage '$garbage'" || bad "rejects garbage '$garbage' rc=$rc ledger=$(col0)"
done

fresh
bash "$H" record 901 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
{ [ "$(mode "$PR_POLL_STATE_DIR")" = 700 ] && [ "$(mode "$L")" = 600 ]; } && ok "modes 0700 dir 0600 ledger" || bad "modes $(mode "$PR_POLL_STATE_DIR") $(mode "$L")"

fresh
bash "$H" record 902 "$(printf 'a\tb\nc')" "$(printf '1\t2\r\n3')" 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
[ "$(wc -l < "$L" | tr -d " ")" = 1 ] && [ "$(awk -F'\t' '{print NF" "$3" "$4}' "$L")" = "4 abc 123" ] && ok "metadata sanitized" || bad "metadata sanitized: $(cat "$L")"

fresh
mkdir -p "$T/real"
ln -s "$T/real" "$T/pp"
bash "$H" record 903 >/dev/null 2>&1; rc=$?
{ [ "$rc" -ne 0 ] && [ -z "$(ls -A "$T/real")" ]; } && ok "refuses symlinked dir" || bad "symlinked dir rc=$rc"

fresh
mkdir -p "$T/pp"
: > "$T/target"
ln -s "$T/target" "$L"
bash "$H" record 904 >/dev/null 2>&1; rc=$?
{ [ "$rc" -ne 0 ] && [ ! -s "$T/target" ]; } && ok "refuses symlinked ledger" || bad "symlinked ledger rc=$rc"

fresh
bash "$H" record MDE3OlB1bGxSZXF1ZXN0UmV2aWV3ODA= 2>/dev/null; rc=$?
{ [ "$rc" -eq 0 ] && [ "$(col0)" = "MDE3OlB1bGxSZXF1ZXN0UmV2aWV3ODA= " ]; } && ok "raw legacy review node id" || bad "legacy node id rc=$rc: $(col0)"

fresh
mkdir -p "$T/pp"; chmod 755 "$T/pp"
: > "$L"; chmod 644 "$L"
bash "$H" record 907 >/dev/null 2>&1; rc=$?
{ [ "$rc" -eq 0 ] && [ "$(mode "$PR_POLL_STATE_DIR")" = 700 ] && [ "$(mode "$L")" = 600 ] && [ "$(col0)" = "907 " ]; } \
  && ok "tightens existing 0755 dir and 0644 ledger" || bad "existing modes rc=$rc $(mode "$PR_POLL_STATE_DIR") $(mode "$L")"

fresh
(
  # shellcheck source=/dev/null
  . "$H"
  pr_poll_record_own_comment "https://x/pull/1#issuecomment-905" sourced 5
) 2>/dev/null; rc=$?
{ [ "$rc" -eq 0 ] && [ "$(col0)" = "905 " ]; } && ok "sourced function" || bad "sourced function: $(col0)"

fresh
for i in 1 2 3 4 5 6 7 8; do bash "$H" record "$((1000 + i))" >/dev/null 2>&1 & done
wait
[ "$(wc -l < "$L" | tr -d " ")" = 8 ] && [ "$(awk -F'\t' 'NF==4' "$L" | wc -l | tr -d " ")" = 8 ] && ok "concurrent appends intact" || bad "concurrent appends: $(wc -l < "$L") lines"

fresh
env -u PR_POLL_STATE_DIR -u HOME bash "$H" record 906 >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && ok "fails without state dir or HOME" || bad "no state dir or HOME rc=$rc"

fresh
bash "$H" record 4242 poll-int 7 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
bash "$H" record '{"id":5151,"node_id":"IC_kwDOnode01"}' poll-int 7 2>/dev/null
rc=$?; [ "$rc" -eq 0 ] || bad "exit status $rc"
integ=$(LEDGER="$L" POLL="$POLL" node --input-type=module -e '
import { readFileSync } from "node:fs";
const { config, snapshotOf, evaluate } = await import(process.env.POLL);
const cfg = config({ HOME: "/nonexistent", PR_POLL_STATE_DIR: "/nonexistent" });
const ledger = new Set(readFileSync(process.env.LEDGER, "utf8").split("\n").filter(Boolean).map((l) => l.split("\t")[0]));
const op = { login: "yotamleo" };
const mk = (nodes) => ({ id: "PR_x", headRefOid: "h", headRefName: "b", title: "t", mergeable: "MERGEABLE", comments: { totalCount: nodes.length, nodes }, reviews: { totalCount: 0, nodes: [] }, reviewThreads: { nodes: [] } });
const base = snapshotOf(mk([]), cfg, ledger);
const prev = evaluate(null, base, true);
const cur = snapshotOf(mk([
  { id: "IC_a", databaseId: 4242, author: op, body: "ledgered by database id" },
  { id: "IC_kwDOnode01", databaseId: 9, author: op, body: "ledgered by node id" },
  { id: "IC_c", databaseId: 777, author: op, body: "operator unledgered" },
]), cfg, ledger);
const res = evaluate({ ...prev, thread_set: [], comment_totals: [0, 0] }, cur, false);
const flags = cur.comments.map((c) => c.ledgered).join(",");
const humans = res.out.filter((e) => e.kind === "NEW_HUMAN_COMMENT").map((e) => e.fact).join(",");
console.log(`${flags}|${humans}`);
' 2>&1)
[ "$integ" = "true,true,false|IC_c" ] && ok "poller drops ledgered ids, still emits unledgered NEW_HUMAN_COMMENT" || bad "poller integration: $integ"

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
