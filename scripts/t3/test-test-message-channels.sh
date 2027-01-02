#!/usr/bin/env bash
# Promise: the census reports only live hits, and counts and lists them per row.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SUITE="$HERE/test-message-channels.sh"
. "$HERE/../lib/git-clean.sh" && git_env_scrub || exit 1
T="$(mktemp -d -t msgch-test.XXXXXX)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }

TOKEN="peerSend"
THREAD_TOOL="mcp__t3-code__t3_thread_send"

R="$T/repo"
mkdir -p "$R/scripts/t3" "$R/docs/decisions" "$R/docs/release" "$R/docs/migration" "$R/pkg/fixtures" "$R/scripts/eval/x/results" \
    "$R/scripts/eval/prose-ablation/marks" "$R/scripts/evidence/drivers/himmel" "$R/scripts/ci" "$R/scripts/lint"
sed 's/^ACTIVE_ROWS=".*"$/ACTIVE_ROWS="M2 M5a"/' "$SUITE" > "$R/scripts/t3/test-message-channels.sh"
echo "use $TOKEN here" > "$R/live.sh"
for f in CHANGELOG.md docs/decisions/d1.md docs/release/v1-notes.md docs/migration/renamed-identifiers.md pkg/fixtures/a.txt \
    scripts/eval/x/results/r.txt scripts/eval/prose-ablation/marks/m.txt scripts/evidence/drivers/himmel/1.sh \
    x.patch x.jsonl x.golden scripts/ci/suite-durations.tsv scripts/lint/a-baseline.txt; do
    echo "history $TOKEN" > "$R/$f"
done
echo "# $TOKEN in the suite's own path" >>"$R/scripts/t3/test-message-channels.sh"
echo "x $THREAD_TOOL y" > "$R/tool.txt"
echo "a .t3_thread field" > "$R/field.txt"
git -C "$R" init -q && git -C "$R" add -A

out="$(cd "$R" && bash scripts/t3/test-message-channels.sh 2>&1)"; rc=$?
hits="$(printf '%s\n' "$out" | grep '^HIT ' | sort | tr '\n' ' ')"
if [ "$rc" = 1 ] && [ "$hits" = "HIT M2 live.sh:1 HIT M5a field.txt:1 " ]; then ok "only the live hits are reported, rc 1"; else bad "live hits (rc=$rc hits=$hits)"; fi
if grep -q 'tool.txt' <<<"$out"; then bad "a thread_send tool name must not hit M5a"; else ok "a thread_send tool name does not hit M5a"; fi

out="$(cd "$R" && bash scripts/t3/test-message-channels.sh --count)"; rc=$?
count="$(printf '%s\n' "$out" | grep -E '^(M2|M5a) ' | tr '\n' ' ')"
if [ "$rc" = 0 ] && [ "$count" = "M2 1 M5a 1 " ]; then ok "--count prints one file per live hit"; else bad "--count (rc=$rc $count)"; fi
out="$(cd "$R" && bash scripts/t3/test-message-channels.sh --list M2,M5a)"; rc=$?
list="$(printf '%s\n' "$out" | tr '\n' ' ')"
if [ "$rc" = 0 ] && [ "$list" = "field.txt live.sh " ]; then ok "--list names the live paths"; else bad "--list (rc=$rc $list)"; fi

cp "$SUITE" "$R/shipped.sh"
out="$(cd "$R" && bash shipped.sh 2>&1)"; rc=$?
if [ "$rc" = 0 ]; then ok "the shipped suite passes where no removed program is named"; else bad "shipped suite rc=$rc ($out)"; fi

echo "bash inbox-send.sh x" > "$R/old.sh"; git -C "$R" add old.sh
out="$(cd "$R" && bash shipped.sh 2>&1)"; rc=$?
if [ "$rc" = 1 ] && grep -qx 'HIT M11 old.sh:1' <<<"$out"; then ok "the shipped suite names a caller of a removed program"; else bad "shipped suite with a caller rc=$rc ($out)"; fi

(cd "$R" && bash scripts/t3/test-message-channels.sh --list M99 >/dev/null 2>&1); rc=$?
if [ "$rc" = 2 ]; then ok "--list of an unknown row exits 2"; else bad "unknown row rc=$rc"; fi

sed -e "s/^row M2 .*/row M2 '('/" -e 's/^ACTIVE_ROWS=".*"$/ACTIVE_ROWS="M2"/' "$SUITE" > "$R/broken.sh"
for mode in "" --count --list; do
    out="$(cd "$R" && bash broken.sh ${mode:+"$mode"} 2>/dev/null)"; rc=$?
    if [ "$rc" = 2 ]; then ok "a failed search is no zero count (${mode:-check})"; else bad "failed search ${mode:-check} rc=$rc ($out)"; fi
done

echo "message-channels self-test: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
