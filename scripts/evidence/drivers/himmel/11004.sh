#!/usr/bin/env bash
# verify: feature
# evidence: a question survives a conflicting claim and secret refusal, an answer goes to its asker once, and importing a runner file twice leaves one run that survives export and rebuild
# mutate: scripts/state/import-runs.mjs::runs.push({ state, owner: owner || null, fields, line });
# not-shown: live station, scheduled feed or real T3 network. Delivery uses a local sink. The secret refusal needs gitleaks (https://github.com/gitleaks/gitleaks)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v gitleaks >/dev/null 2>&1 || { echo "setup: no gitleaks"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || { echo "setup: no scratch directory"; exit 2; }
mkdir "$w/home" || { echo "setup: no scratch home"; exit 2; }

state() { HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state" node scripts/state/himmel-state.mjs "$@"; }
step() {
    local label="$1"; shift
    out="$(state "$@" 2>&1)"; rc=$?
    printf '  %s: rc=%s %s\n' "$label" "$rc" "$(printf '%s' "$out" | sed -E "s|$w/||g; s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z/TIME/g")"
}

echo "ask, claim and answer one question on a scratch database"
step "enable" enable
ask='{"type":"question","actor":"asker-thread","role":"worker","level":1,"data":{"text":"which port?"}}'
step "ask" row open "$ask"
first="$out"
[ "$rc" = 0 ] || fail "there is no row to hold a question"
step "ask again" row open "$ask"
id="${first#*\"id\":\"}"; id="${id%%\"*}"
[ "$out" = "{\"id\":\"$id\",\"existing\":true}" ] || fail "the same question asked twice made a second row"
step "claim" row claim "{\"id\":\"$id\",\"actor\":\"first-thread\",\"role\":\"worker\"}"
[ "$rc" = 0 ] || fail "the first claim was refused"
step "second claim" row claim "{\"id\":\"$id\",\"actor\":\"second-thread\",\"role\":\"worker\"}"
[ "$rc" = 4 ] || fail "a second claim was not refused"
case "$out" in *"held by first-thread"*) ;; *) fail "the refusal does not name the holder" ;; esac
step "answer" row answer "{\"id\":\"$id\",\"actor\":\"first-thread\",\"role\":\"worker\",\"data\":{\"answer\":\"keep it\"}}"
[ "$rc" = 0 ] || fail "the answer was not stored"
token="ghp_$(printf 'a1B2c3D4e5F6%.0s' 1 2 3)"
step "secret" row open "{\"type\":\"question\",\"actor\":\"asker-thread\",\"role\":\"worker\",\"level\":1,\"data\":{\"text\":\"token $token\"}}"
[ "$rc" = 1 ] || fail "a secret was accepted"
case "$out" in *"looks like it holds a secret"*) ;; *) fail "the token was not refused as a secret" ;; esac
rows="$(state row list '{"type":"question"}' 2>&1)"
printf '%s' "$rows" | node -e 'for (const r of JSON.parse(require("fs").readFileSync(0, "utf8"))) console.log("  row", r.id, r.state, "asker", r.body.asker, "answer", JSON.stringify(r.body.answer), "by", r.body.answered_by)'|| fail "the rows could not be listed"
case "$rows" in *"$token"*) fail "the refused secret is in a row" ;; esac
case "$rows" in *'"answer":"keep it","answered_by":"first-thread"'*) ;; *) fail "the row does not keep the answer and who gave it" ;; esac
export HOME="$w/home" HIMMEL_TMP_ROOT="$w" HIMMEL_STATE_DB_DIR="$w/state"
export LINE_PASS_SEND="$w/send"
cat > "$LINE_PASS_SEND" <<'SINK'
cat >> "$HOME/notices"
echo "$*" >> "$HOME/notices"
SINK
kit="$PWD/scripts/handover/chief-kit"
for i in 1 2; do
    bash "$kit/line-pass.sh" --answers || fail "answer pass $i failed"
done
[ "$(grep -c "^ANSWER $id from thread first-thread" "$HOME/notices")" = 1 ] || fail "expected one answer notice"
grep -Fq "ans-$id asker-thread -" "$HOME/notices" || fail "wrong target"
mine="$(T3_THREAD_ID="asker-thread" bash "$kit/row.sh" mine)" || fail "cannot read the asker's rows"
case "$mine" in *'"state":"delivered"'*) ;; *) fail "answer not delivered" ;; esac
echo "one notice for the asker, row delivered"

cat > "$w/rows.jsonl" <<'RUN'
{"id":"run-1","ev":"start","at":1700000000,"ticket":"DEMO-7","owner":"builder","suites":"test-a.sh","dirty":"no"}
{"id":"run-1","ev":"end","at":1700000010,"place":"boat","state":"red","rc":"1","results":"test-a.sh\tFAIL"}
RUN
node scripts/state/import-runs.mjs "$w" || fail "import failed"
out="$(node scripts/state/import-runs.mjs "$w")" || fail "repeat import failed"
echo "repeat: $out"
case "$out" in *"1 read, 0 written"*) ;; *) fail "repeat changed history" ;; esac
result="$(state row list '{"type":"run","ticket":"DEMO-7"}')" || fail "list failed"
case "$result" in *'"state":"red"'*'"test-a.sh":"FAIL"'*) ;; *) fail "missing suite verdict" ;; esac
state export "$w/ledger" >/dev/null || fail "export failed"
rebuilt="$(state rebuild "$w/ledger")" || fail "rebuild failed"
printf '%s\n' "$rebuilt" | grep '^rows: 2 rows, 0 differences' || fail "rebuild lost the question or run"

printf '%s\n' '{"order":"order.md"}' > "$w/work-import.json"
cat > "$w/order.md" <<'ORDER'
## In front: today
| # | What | Owner |
|---|---|---|
| 1 | Bind | desk |
## Behind: tomorrow
| # | What | Owner |
|---|---|---|
| 2 | Print | desk |
ORDER
node scripts/state/lines.mjs cutover "$w" --by first --owner desk >/dev/null || fail "the ranked tables were not taken"
case "$(node scripts/state/lines.mjs show)" in *Bind*Print*) ;; *) fail "the ranked work cannot be read" ;; esac
node scripts/state/import-work.mjs "$w" || fail "the feed failed beside the ranked work"
echo "The same change keeps the ranked work beside the question and the run."
echo "EVIDENCE-CLAIM holds"
exit 0
