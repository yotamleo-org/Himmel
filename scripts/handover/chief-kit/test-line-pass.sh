#!/usr/bin/env bash
# verify: feature
# mutate: scripts/handover/row.sh::go_step_record_title "$title" "$pr" "$head" ready
# Promise: a finished builder's READY is one row and one wake of the chief, never lost silently and never repeated.
# shellcheck disable=SC2015,SC2016,SC2034
set -u

HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$HERE/../../.." && pwd -P)"
W="$(mktemp -d "${TMPDIR:?}/line-pass.XXXXXX")" || { echo "test-line-pass: mktemp failed" >&2; exit 1; }
W="$(cd "$W" && pwd -P)"
trap 'rm -rf "$W"' EXIT

PASS=0; FAIL=0
ok() { if eval "$2"; then PASS=$((PASS + 1)); echo "PASS $1"; else FAIL=$((FAIL + 1)); echo "FAIL $1"; fi; }

unset HIMMEL_GO_STEP_OFF HIMMEL_STATE_NOW HIMMEL_STATE_MONO GIT_DIR GIT_WORK_TREE
export HOME="$W/home" HIMMEL_TMP_ROOT="$W" HIMMEL_STATE_DB_DIR="$W/db" ROW_GH="$W/gh" LINE_PASS_SEND="$W/send"
mkdir -p "$HOME"
cat > "$W/gh" <<EOF
echo "\$*" >> "$W/gh.calls"
cat "$W/pr.json"
EOF
cat > "$W/send" <<EOF
printf '%s | %s\n' "\$*" "\$(cat)" >> "$W/sends"
exit "\${STUB_SEND_RC:-0}"
EOF

git init -q "$W/repo"
commit() { git -C "$W/repo" -c user.email=t@example.com -c user.name=t commit -q --allow-empty -m "$1" && git -C "$W/repo" rev-parse HEAD; }
H1="$(commit one)"

fx() { node --no-warnings "$HERE/fixtures/test-line-db.mjs" "$@"; }
pr_json() {
    local c="[{\"status\":\"COMPLETED\",\"conclusion\":\"${2:-SUCCESS}\"}]"
    case "${2:-}" in running) c='[{"status":"IN_PROGRESS"}]' ;; none) c='[]' ;; esac
    printf '{"state":"OPEN","isDraft":%s,"headRefOid":"%s","title":"feat: [DEMO-7] x","statusCheckRollup":%s}\n' "${3:-false}" "$1" "$c" > "$W/pr.json"
}
ready() { (cd "$W/repo" && bash "${ROW:-$HERE/row.sh}" ready 7) > "$W/out" 2>&1; rc=$?; }
LINE_PASS="$ROOT/scripts/handover/line-pass.sh"
pass_run() { bash "$LINE_PASS" "$@" > "$W/out" 2>&1; rc=$?; }
sends() { if [ -f "$W/sends" ]; then grep -c . "$W/sends"; else echo 0; fi; }
at() { HIMMEL_STATE_NOW="$(node -e 'console.log(new Date(Date.now()+Number(process.argv[1])*60000).toISOString())' "$1")" pass_run; }

fx init && fx pr 7 "$H1" || { echo "FAIL the fixture database did not build"; exit 1; }
bash "$HERE/row.sh" chief chief-1 > /dev/null

echo "# L3 refused: nothing written"
for row in "draft:SUCCESS:true" "running:running:false" "red:FAILURE:false" "nochecks:none:false"; do
    IFS=: read -r name check draft <<<"$row"
    pr_json "$H1" "$check" "$draft"; ready
    ok "L3 $name refused with a reason, no row" '[ "$rc" = 3 ] && grep -q "refused, nothing written: " "$W/out" && [ "$(fx count)" = 0 ]'
done
pr_json 1111111111111111111111111111111111111111; ready
ok "L3 moved head refused, no row" '[ "$rc" = 3 ] && grep -q "the head moved" "$W/out" && [ "$(fx count)" = 0 ]'

echo "# C1 control: without the recorder call a green PR leaves no row"
mkdir -p "$W/broken/scripts/handover/chief-kit" && cp -R "$ROOT/scripts/lib" "$ROOT/scripts/state" "$W/broken/scripts/"
cp "$HERE/line-rows.mjs" "$W/broken/scripts/handover/chief-kit/"
grep -v 'go_step_record_title "\$title"' "$HERE/../row.sh" > "$W/broken/scripts/handover/row.sh"
pr_json "$H1"
ROW="$W/broken/scripts/handover/row.sh" ready
ok "C1 the copy without the recorder exits 9 and writes nothing" '[ "$rc" = 9 ] && [ "$(fx count)" = 0 ]'

echo "# L9 the read-back fails"
HIMMEL_GO_STEP_OFF=1 ready
ok "L9 exit 9, send READY as a message" '[ "$rc" = 9 ] && grep -q "send READY as a message" "$W/out" && [ "$(fx count)" = 0 ]'

echo "# L1 a green PR"
fx run run-first "$H1" && fx run run-red "$H1" DEMO-7 red && fx run other "$H1" DEMO-8 &&
    fx run old 1111111111111111111111111111111111111111 && fx run dirty "$H1" DEMO-7 dirty &&
    fx run unverified "$H1" DEMO-7 claim || exit 1
ready
ok "L1 one ready row, the builder sends no message" '[ "$rc" = 0 ] && grep -q "send no message" "$W/out" && [ "$(fx count)" = 1 ]'
recorded_ids() {
    node --no-warnings "$ROOT/scripts/state/himmel-state.mjs" go-step get DEMO-7 7 | jq -r '.note | fromjson | .run_ids | sort | join(",")'
}
ok "READY names only clean runs of this ticket and head, including failures" '[ "$(recorded_ids)" = run-first,run-red ]'
fx run run-later "$H1" || exit 1
mv "$HOME/.himmel/state/line/chief-thread" "$W/chief-thread"
pass_run
ok "L8 no chief file: no send, said in the log" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && grep -q "no chief thread" "$W/out"'
mv "$W/chief-thread" "$HOME/.himmel/state/line/chief-thread"
pass_run --dry-run
ok "L8 a dry run sends and marks nothing" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && grep -q "would send: LINE 1 READY" "$W/out" && [ ! -e "$HOME/.himmel/state/line/mark" ]'
STUB_SEND_RC=1 pass_run
ok "L1 a failed send is not marked" '[ "$rc" = 1 ] && [ ! -e "$HOME/.himmel/state/line/mark" ]'
rm -f "$W/sends"

echo "# L11 a pass changes only the mark file"
sums() { find "$W/home" "$W/db" -type f ! -name '*-shm' -exec cksum {} \; | sort -k 3; }
sums > "$W/before"
pass_run
sums > "$W/after"
ok "L11 only the mark file differs" '[ "$(diff "$W/before" "$W/after" | grep "^[<>]" | awk "{print \$NF}" | sort -u)" = "$HOME/.himmel/state/line/mark" ]'
ok "L1 one wake naming the PR, keyed by its event" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && grep -q "^--idempotency-key line-wake-[0-9]* chief-1 - | LINE 1 READY unsigned: #7, oldest 0 min$" "$W/sends" && grep -q "rows=1 waiting=1 sends=1" "$W/out"'

echo "# L2 the same again"
ready
ok "a later import does not rewrite the READY snapshot" '[ "$(recorded_ids)" = run-first,run-red ]'
pass_run
ok "L2 no second row and no second send" '[ "$(fx count)" = 1 ] && [ "$(sends)" = 1 ]'

echo "# L10 sixteen minutes later"
at 16
ok "L10 a READY that still waits is not told again" '[ "$rc" = 0 ] && [ "$(sends)" = 1 ] && grep -q "waiting=1" "$W/out"'

echo "# L12 merge-hold"
mkdir -p "$HOME/.himmel/state/cp"
printf '{"v":1,"chiefs":{"c":{"nwo":"example/repo","mode":"t3","state":"active","primary":true,"doc":"%s"}}}\n' "$W/doc.md" > "$HOME/.himmel/state/cp/chief-target.json"
for hold in 7 "#8, 7" DEMO-7 all; do
    printf '# chief\n\n## Live state\n- merge-hold: %s\n\n## Results\n' "$hold" > "$W/doc.md"
    pass_run
    ok "L12 merge-hold: $hold is no row" '[ "$rc" = 0 ] && grep -q "waiting=0" "$W/out"'
done
printf '# chief\n\n## Live state\nmerge-hold: 70\n\n## Results\nmerge-hold: 7\n' > "$W/doc.md"
pass_run --dry-run
ok "L12 another PR's hold, or one outside Live state, holds nothing" 'grep -q "waiting=1" "$W/out"'
printf '# chief\n\n## Live state\nmerge-hold: all\n' > "$W/doc.md"
sed -i.bak 's|example/repo|example/other|' "$HOME/.himmel/state/cp/chief-target.json"
pass_run --dry-run
ok "L12 the hold of another repository's chief holds nothing" 'grep -q "waiting=1" "$W/out"'
rm -f "$HOME/.himmel/state/cp/chief-target.json"

echo "# L4 a new head on the same PR"
H2="$(commit two)"; fx pr 7 "$H2"
rm -f "$W/sends"
pass_run
ok "L4 the old ready no longer counts" '[ "$(sends)" = 0 ] && grep -q "waiting=0" "$W/out"'
pr_json "$H2"; ready; pass_run
ok "L4 a new row and a new wake" '[ "$rc" = 0 ] && [ "$(fx count)" = 2 ] && [ "$(sends)" = 1 ]'
ok "a head with no matching run records an empty run list" 'node --no-warnings "$ROOT/scripts/state/himmel-state.mjs" go-step get DEMO-7 7 | jq -e ".note | fromjson | .run_ids == []" >/dev/null'

echo "# L5 a signed head"
fx step 7 "$H2" go-signed
rm -f "$W/sends"
pass_run
ok "L5 a signed head is not waiting" '[ "$(sends)" = 0 ] && grep -q "waiting=0" "$W/out"'

echo "# L13 merged at a later head than the one the database holds"
H13="$(commit thirteen)"; fx pr 7 "$H13"; fx step 7 "$H13" ready
pass_run --dry-run
ok "L13 it waits before the merge" 'grep -q "waiting=1" "$W/out"'
fx pr 70 "$H13"; fx step 70 "$H13" merged
pass_run --dry-run
ok "L13 the merge of another PR changes nothing" 'grep -q "waiting=1" "$W/out"'
fx pr 9 "$H13"; fx step 9 "$H13" ready
pass_run --dry-run
ok "L13 a second PR waits before its merge" 'grep -q "waiting=2" "$W/out"'
fx step 9 2222222222222222222222222222222222222222 merged
pass_run --dry-run
ok "L13 a merged PR is no row" 'grep -q "waiting=1" "$W/out"'
fx step 7 "$H13" go-signed

echo "# L5 the signed step carries another ticket than the branch"
H5="$(commit five)"; fx pr 7 "$H5"; fx step 7 "$H5" ready
pass_run
ok "L5 the unsigned head waits first" '[ "$rc" = 0 ] && grep -q "waiting=1" "$W/out"'
fx step 7 "$H5" go-signed OTHER-99
rm -f "$W/sends"
pass_run
ok "L5 signed under another ticket is not waiting" '[ "$rc" = 0 ] && [ "$(sends)" = 0 ] && grep -q "waiting=0" "$W/out"'

echo "# many imports keep complete ids and disclose omissions"
H6="$(commit six)"; fx pr 7 "$H6"; pr_json "$H6"
for n in 1 2 3 4 5 6 7 8 9; do
    fx run "$(printf 'run-%0124d' "$n")" "$H6" || exit 1
done
ready
overflow="$(node --no-warnings "$ROOT/scripts/state/himmel-state.mjs" go-step get DEMO-7 7)"
ok "the note stays valid JSON with full ids and an overflow flag" 'jq -e ".note | fromjson | .more and (.run_ids | length > 0) and all(.run_ids[]; length == 128)" <<<"$overflow" >/dev/null'

echo "# L6 the off file"
mkdir -p "$HOME/.himmel/state/cp" && : > "$HOME/.himmel/state/cp/off.line-pass"
HIMMEL_STATE_DB_DIR=relative pass_run
ok "L6 nothing read, nothing sent" '[ "$rc" = 0 ] && [ "$(cat "$W/out")" = "line-pass: off" ] && [ "$(sends)" = 0 ]'
rm -f "$HOME/.himmel/state/cp/off.line-pass"

echo "# L7 database disabled or missing"
H3="$(commit three)"; fx pr 7 "$H3"; pr_json "$H3"
for state in disabled missing; do
    if [ "$state" = disabled ]; then
        node --no-warnings -e 'const {DatabaseSync}=require("node:sqlite");new DatabaseSync(process.argv[1]).prepare("UPDATE meta SET value=? WHERE key=?").run("0","enabled")' "$W"/db/*.db
    else
        rm -rf "$W/db"; mkdir -m 700 "$W/db"
    fi
    ready
    ok "L7 $state: row.sh ready exits 9" '[ "$rc" = 9 ] && grep -q "send READY as a message" "$W/out"'
    pass_run
    ok "L7 $state: the pass exits 0 with one line" '[ "$rc" = 0 ] && [ "$(grep -c . "$W/out")" = 1 ] && grep -q "nothing read" "$W/out" && [ "$(sends)" = 0 ]'
done

echo "# old chief-kit/line-pass.sh forwards to scripts/handover/line-pass.sh"
bash "$HERE/line-pass.sh" --dry-run > "$W/out" 2>&1; rc=$?
ok "old path dry run succeeds through forwarder" '[ "$rc" = 0 ] && grep -q "^line-pass: " "$W/out"'
mkdir -p "$W/fwd/chief-kit"
cp "$HERE/line-pass.sh" "$W/fwd/chief-kit/line-pass.sh"
printf '%s\n' 'printf "here=%s|forwarded:%s" "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" "$#"; printf "|%s" "$@"; exit 7' > "$W/fwd/line-pass.sh"
fwd_real="$(cd -P "$W/fwd" && pwd -P)"
fwd_out="$(bash "$W/fwd/chief-kit/line-pass.sh" a 'b c' 2>&1)"; fwd_rc=$?
ok "chief-kit/line-pass.sh forwards arguments and exit to ../line-pass.sh" '[ "$fwd_rc" = 7 ] && [ "$fwd_out" = "here=$fwd_real|forwarded:2|a|b c" ]'
ln -s "$W/fwd/chief-kit" "$W/kit-link"
fwd_out="$(bash "$W/kit-link/line-pass.sh" a 'b c' 2>&1)"; fwd_rc=$?
ok "chief-kit/line-pass.sh resolves ../line-pass.sh physically through a symlinked chief-kit" '[ "$fwd_rc" = 7 ] && [ "$fwd_out" = "here=$fwd_real|forwarded:2|a|b c" ]'

echo "test-line-pass: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
