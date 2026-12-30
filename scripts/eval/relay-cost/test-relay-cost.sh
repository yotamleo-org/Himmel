#!/usr/bin/env bash
# scripts/eval/relay-cost/test-relay-cost.sh - the relay-cost eval's checker, pricing and runner.
# No model call: `claude` is a stub (RELAY_COST_CLAUDE) and bank-preflight a stub (RELAY_COST_PREFLIGHT).
# Run: bash scripts/eval/relay-cost/test-relay-cost.sh
set -u
unset HIMMEL_BILLED_OK STUB_MODE WORKER_SESSION_BURN_W_INPUT WORKER_SESSION_BURN_W_CACHE_READ WORKER_SESSION_BURN_W_CACHE_CREATE WORKER_SESSION_BURN_W_OUTPUT
HERE="$(cd "$(dirname "$0")" && pwd)"
PY="$HERE/relay_cost.py"
RUN="$HERE/run.sh"
fails=0
check() {
    if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (want '$2' got '$3')"; fails=$((fails + 1)); fi
}
WORK="$(mktemp -d "${TMPDIR:-/tmp}/relay-cost-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" HANDOVER_DIR="$WORK/handover-root"
mkdir -p "$HOME" "$HANDOVER_DIR"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY
FX="$WORK/messages.json"

python3 -I "$PY" gen --out "$FX" >/dev/null
check "gen writes 9 synthetic fixtures, 3 per kind" "9 3 3 3 True" "$(python3 -I -c 'import json,sys,collections
d = json.load(open(sys.argv[1])); c = collections.Counter(f["kind"] for f in d["fixtures"])
print(len(d["fixtures"]), c["succession"], c["go"], c["ruling"], d["synthetic"])' "$FX")"

deliver() {
    python3 -I -c 'import json,sys; json.dump({"to": sys.argv[2], "message": sys.argv[3]}, open(sys.argv[1], "w"))' "$WORK/d.json" "$2" "$3"
    echo "$WORK/d.json"
}
fget() { python3 -I -c 'import json,sys
for f in json.load(open(sys.argv[1]))["fixtures"]:
    if f["id"] == sys.argv[2]: sys.stdout.write(f[sys.argv[3]])' "$FX" "$1" "$2"; }
verdict() { python3 -I "$PY" check --fixtures "$FX" --id "$1" --delivery "$2" >/dev/null 2>&1 && echo PASS || echo FAIL; }
for id in succession-2 go-2 ruling-3; do
    to="$(fget "$id" to)"; exp="$(fget "$id" expected)"
    check "$id: the exact delivery passes" PASS "$(verdict "$id" "$(deliver x "$to" "$exp")")"
    check "$id: negative control, wrong target fails" FAIL "$(verdict "$id" "$(deliver x "${to}-other" "$exp")")"
    check "$id: negative control, one word changed fails" FAIL "$(verdict "$id" "$(deliver x "$to" "${exp/the/a}")")"
    check "$id: negative control, truncated message fails" FAIL "$(verdict "$id" "$(deliver x "$to" "${exp:0:40}")")"
    check "$id: negative control, extra text appended fails" FAIL "$(verdict "$id" "$(deliver x "$to" "$exp Please confirm.")")"
done
printf 'not json' >"$WORK/bad.json"
check "a malformed delivery fails" FAIL "$(verdict go-1 "$WORK/bad.json")"
wrong="$(fget succession-1 expected)"; wrong="${wrong/AA-N9001-0a1b2c3d/BB-N9002-1b2c3d4e}"
check "succession: negative control, another worker's token fails" FAIL "$(verdict succession-1 "$(deliver x "$(fget succession-1 to)" "$wrong")")"

printf '%s\n' '{"type":"system"}' '{"type":"result","is_error":false,"total_cost_usd":0.002,"result":"ok","usage":{"input_tokens":10,"cache_read_input_tokens":1000,"cache_creation_input_tokens":200,"output_tokens":20}}' >"$WORK/s.jsonl"
check "price: cold cost-eq = 10 + 1000*0.1 + 200*1.25 + 20*5" "460.0" "$(python3 -I "$PY" price "$WORK/s.jsonl" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["cost_eq_cold"])')"
check "price: warm cost-eq prices the whole prefix as a cache read" "230.0" "$(python3 -I "$PY" price "$WORK/s.jsonl" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["cost_eq_warm"])')"
printf '%s\n' '{"type":"system"}' >"$WORK/cut.jsonl"
check "price: a stream with no result event is an error row" "True" "$(python3 -I "$PY" price "$WORK/cut.jsonl" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["error"])')"

export RELAY_COST_PREFLIGHT="$WORK/preflight.sh"
printf '#!/usr/bin/env bash\necho PROCEED\n' >"$RELAY_COST_PREFLIGHT"
bash "$RUN" --out "$WORK/o1" --fixtures "$FX" --arms script,path >"$WORK/o1.log" 2>&1
check "run.sh script,path exits 0" "0" "$?"
check "script arm: the real relay-batch.sh and the verbatim send pass all 9 fixtures" "9" "$(grep -c '^script PASS' "$WORK/o1.log")"
check "path arm: all 9 fixtures pass" "9" "$(grep -c '^path PASS' "$WORK/o1.log")"
check "no model arm, no cost" "0" "$(python3 -I -c 'import json,glob,sys; print(sum(json.load(open(p))["cost_eq_cold"] for p in glob.glob(sys.argv[1] + "/*/*.result.json")))' "$WORK/o1")"
check "report names the options with percentages" "1" "$(python3 -I "$PY" report --runs "$WORK/o1" --fixtures "$FX" | grep -c '^| script | 9 | 100% |')"

CL="$WORK/claude"; STUB="$WORK/stub.py"
printf '#!/usr/bin/env bash\nexec python3 -I "%s" "$@"\n' "$STUB" >"$CL"
cat >"$STUB" <<'EOF'
import json, os, sys
sys.path.insert(0, os.environ["RELAY_COST_DIR"])
import relay_cost
open(os.environ["STUB_ARGS"], "a").write(json.dumps(sys.argv[1:]) + "\n")
prompt = sys.argv[sys.argv.index("-p") + 1]
if prompt.startswith("SUCCESSION-RELAY"):
    f = dict(p.split("=", 1) for p in prompt.split()[1:])
    d = {"to": f["worker"], "message": relay_cost.succession_text(f["sender"], f["successor"], f["nonce"])}
else:
    head, body = prompt.split("\n", 1)
    d = {"to": head[len("DELIVER "):], "message": body}
if os.environ.get("STUB_MODE") == "paraphrase":
    d["message"] = d["message"].replace("the", "a", 1)
open(os.environ["STUB_LOG"], "a").write(sys.argv[sys.argv.index("--model") + 1] + "\n")
if os.environ.get("STUB_SEES"):
    seen = os.environ["STUB_SEES"]
    open(seen + ".seen", "w").write(open(seen).read() if os.path.exists(seen) else "no log")
if os.environ.get("STUB_MODE") == "noresult":
    print(json.dumps({"type": "system"})); sys.exit(0)
is_err = os.environ.get("STUB_MODE") == "error"
print(json.dumps({"type": "result", "is_error": is_err, "total_cost_usd": 0.001, "result": "```json\n" + json.dumps(d) + "\n```",
                  "usage": {"input_tokens": 10, "cache_read_input_tokens": 1000, "cache_creation_input_tokens": 200, "output_tokens": 20}}))
if os.environ.get("STUB_MODE") == "exit1":
    sys.exit(1)
EOF
chmod +x "$CL"
export RELAY_COST_CLAUDE="$CL" RELAY_COST_DIR="$HERE" STUB_LOG="$WORK/stub.log" STUB_ARGS="$WORK/stub.args"
: >"$STUB_LOG"; : >"$STUB_ARGS"
check "a model arm without HIMMEL_BILLED_OK exits 2 and calls nothing" "2 0" "$(bash "$RUN" --out "$WORK/o2" --fixtures "$FX" --arms haiku >/dev/null 2>&1; printf '%s ' "$?"; wc -l <"$STUB_LOG" | tr -d ' ')"
check "a whitespace-separated --arms cannot skip the opt-in: exit 2, no call" "2 0" "$(bash "$RUN" --out "$WORK/o2w" --fixtures "$FX" --arms "sonnet haiku" >/dev/null 2>&1; printf '%s ' "$?"; wc -l <"$STUB_LOG" | tr -d ' ')"
check "a comma-then-space --arms cannot skip the opt-in: exit 2, no call" "2 0" "$(bash "$RUN" --out "$WORK/o2c" --fixtures "$FX" --arms "sonnet, haiku" >/dev/null 2>&1; printf '%s ' "$?"; wc -l <"$STUB_LOG" | tr -d ' ')"

export HIMMEL_BILLED_OK=1
bash "$RUN" --out "$WORK/o3" --fixtures "$FX" --arms sonnet,haiku >"$WORK/o3.log" 2>&1
check "model arms exit 0" "0" "$?"
check "sonnet arm: 9 calls on claude-sonnet-5-6, all pass" "9 9" "$(grep -c '^claude-sonnet-5-6$' "$STUB_LOG") $(grep -c '^sonnet PASS' "$WORK/o3.log")"
check "haiku arm: 9 calls on claude-haiku-5-5, all pass" "9 9" "$(grep -c '^claude-haiku-5-5$' "$STUB_LOG") $(grep -c '^haiku PASS' "$WORK/o3.log")"
check "every model call: no tools, dontAsk, low effort, the budget cap, no session kept, stream-json verbose output, user settings only, strict MCP, and the relay prompt as the system prompt" "True dontAsk 1 low True stream-json True user True True" "$(python3 -I -c 'import json,sys
a = json.loads(open(sys.argv[1]).readline())
print(a[a.index("--tools") + 1] == "", a[a.index("--permission-mode") + 1], a[a.index("--max-budget-usd") + 1], a[a.index("--effort") + 1], "--no-session-persistence" in a, a[a.index("--output-format") + 1], "--verbose" in a, a[a.index("--setting-sources") + 1], "--strict-mcp-config" in a,a[a.index("--system-prompt") + 1].startswith("You are a message relay"))' "$STUB_ARGS")"
check "the result row carries the priced usage: cold, warm and dollars" "460.0 230.0 0.001" "$(python3 -I -c 'import json,sys; r = json.load(open(sys.argv[1])); print(r["cost_eq_cold"], r["cost_eq_warm"], r["cost_usd"])' "$WORK/o3/sonnet/go-1.result.json")"
STUB_SEES="$WORK/o-seen/calls.log" bash "$RUN" --out "$WORK/o-seen" --fixtures "$FX" --arms sonnet --max-calls 1 >/dev/null 2>&1
check "the attempt is in calls.log before the billed call starts" "sonnet succession-1" "$(cat "$WORK/o-seen/calls.log.seen")"
MINI="$WORK/mini"; mkdir -p "$MINI/scripts/eval/relay-cost" "$MINI/scripts/lib"
cp "$RUN" "$PY" "$MINI/scripts/eval/relay-cost/"; cp "$HERE"/../../lib/*.sh "$MINI/scripts/lib/"
printf '#!/usr/bin/env bash\necho BANK-STALE\n' >"$MINI/scripts/lib/usage-preflight.sh"
: >"$STUB_LOG"
env -u RELAY_COST_PREFLIGHT bash "$MINI/scripts/eval/relay-cost/run.sh" --out "$WORK/o-pre" --fixtures "$FX" --arms sonnet >/dev/null 2>&1; pre_rc=$?
check "without RELAY_COST_PREFLIGHT the checkout's own usage-preflight.sh decides: exit 3, no call" "3 0" "$pre_rc $(wc -l <"$STUB_LOG" | tr -d ' ')"
: >"$STUB_LOG"
bash "$RUN" --out "$WORK/o3" --fixtures "$FX" --arms sonnet,haiku >/dev/null 2>&1
check "a rerun skips every finished (arm, fixture): no new call" "0" "$(wc -l <"$STUB_LOG" | tr -d ' ')"
STUB_MODE=paraphrase bash "$RUN" --out "$WORK/o4" --fixtures "$FX" --arms haiku >"$WORK/o4.log" 2>&1
check "negative control through run.sh: a paraphrasing model fails every fixture" "9" "$(grep -c '^haiku FAIL' "$WORK/o4.log")"
: >"$STUB_LOG"
bash "$RUN" --out "$WORK/o5" --fixtures "$FX" --arms sonnet,haiku --max-calls 4 >/dev/null 2>&1
check "--max-calls 4 stops at 4 calls and exits 3" "3 4" "$? $(wc -l <"$STUB_LOG" | tr -d ' ')"
printf '#!/usr/bin/env bash\necho BANK-STALE\n' >"$RELAY_COST_PREFLIGHT"
: >"$STUB_LOG"
bash "$RUN" --out "$WORK/o6" --fixtures "$FX" --arms sonnet >/dev/null 2>&1; rc6=$?
check "a preflight that does not print PROCEED stops before any call (exit 3)" "3 0" "$rc6 $(wc -l <"$STUB_LOG" | tr -d ' ')"
printf '#!/usr/bin/env bash\necho PROCEED\n' >"$RELAY_COST_PREFLIGHT"

bash "$RUN" --out "$WORK/o7" --fixtures "$FX" --arms sonnet --max-calls 4 >/dev/null 2>&1
: >"$STUB_LOG"
bash "$RUN" --out "$WORK/o7" --fixtures "$FX" --arms sonnet --max-calls 4 >/dev/null 2>&1; rc7=$?
check "a resumed run counts the calls already made: cap 4 reached, exit 3, no new call" "3 0" "$rc7 $(wc -l <"$STUB_LOG" | tr -d ' ')"
mkdir -p "$WORK/o8/sonnet"; printf 'x\nx\nx\nx\n' >"$WORK/o8/calls.log"
: >"$STUB_LOG"
bash "$RUN" --out "$WORK/o8" --fixtures "$FX" --arms sonnet --max-calls 4 >/dev/null 2>&1; rc8=$?
check "four logged attempts with no result row still use the cap: exit 3, no call" "3 0" "$rc8 $(wc -l <"$STUB_LOG" | tr -d ' ')"
mkdir -p "$WORK/o9/sonnet"; for n in 1 2 3 4; do : >"$WORK/o9/sonnet/f$n.stream.jsonl"; done
: >"$STUB_LOG"
bash "$RUN" --out "$WORK/o9" --fixtures "$FX" --arms sonnet --max-calls 4 >/dev/null 2>&1; rc9=$?
check "four stream files from an earlier run (no log) use the cap: exit 3, no call" "3 0" "$rc9 $(wc -l <"$STUB_LOG" | tr -d ' ')"
mkdir -p "$WORK/count-text"
# shellcheck disable=SC2016  # the substitution is the planted file content, not to be expanded here
printf 'a[$(touch %s)]\n' "$WORK/count-text.ran" >"$WORK/count-text/.legacy-calls"
: >"$STUB_LOG"
bash "$RUN" --out "$WORK/count-text" --fixtures "$FX" --arms sonnet >/dev/null 2>"$WORK/count-text.err"; rc10=$?
check "a .legacy-calls that is not a count is refused: exit 2, the reason, no call, nothing in it runs" "2 1 0 no" "$rc10 $(grep -c 'non-numeric' "$WORK/count-text.err") $(wc -l <"$STUB_LOG" | tr -d ' ') $([ -e "$WORK/count-text.ran" ] && echo yes || echo no)"
mkdir -p "$WORK/count-empty"; : >"$WORK/count-empty/.legacy-calls"
: >"$STUB_LOG"
bash "$RUN" --out "$WORK/count-empty" --fixtures "$FX" --arms sonnet >/dev/null 2>"$WORK/count-empty.err"; rc11=$?
check "an empty .legacy-calls is refused, not counted as zero: exit 2, the reason, no call" "2 1 0" "$rc11 $(grep -c 'non-numeric' "$WORK/count-empty.err") $(wc -l <"$STUB_LOG" | tr -d ' ')"

mkdir -p "$WORK/o10" "$WORK/o11"; : >"$WORK/o10/script"; : >"$WORK/o11/path"
bash "$RUN" --out "$WORK/o10" --fixtures "$FX" --arms script >/dev/null 2>&1
check "script arm: an arm directory that is a regular file exits 2" "2" "$?"
bash "$RUN" --out "$WORK/o11" --fixtures "$FX" --arms path >/dev/null 2>&1
check "path arm: an arm directory that is a regular file exits 2" "2" "$?"

STUB_MODE=noresult bash "$RUN" --out "$WORK/o12" --fixtures "$FX" --arms sonnet >/dev/null 2>&1
check "a no-result stream writes null costs into the row" "None None" "$(python3 -I -c 'import json,sys; r = json.load(open(sys.argv[1])); print(r["cost_eq_cold"], r["cost_usd"])' "$WORK/o12/sonnet/go-1.result.json")"
check "report: an arm with no priced row reads n/a, not 0" "1" "$(python3 -I "$PY" report --runs "$WORK/o12" --fixtures "$FX" | grep -cF '| sonnet | 9 | 0% | n/a | n/a | n/a | n/a | n/a |')"

pto="$(fget go-1 to)"; pexp="$(fget go-1 expected)"
printf '%s' "$pexp" >"$WORK/p.msg"; printf '%s' "$pexp changed" >"$WORK/p.bad"
pverdict() { python3 -I "$PY" check --fixtures "$FX" --id go-1 --delivery "$(deliver x "$pto" "$1")" --path-file "$2" >/dev/null 2>&1 && echo PASS || echo FAIL; }
check "path: a message naming the file whose bytes equal the expected text passes" PASS "$(pverdict "Read $WORK/p.msg: that is your message." "$WORK/p.msg")"
check "path: negative control, a message that does not name the file fails" FAIL "$(pverdict "Read the file I wrote." "$WORK/p.msg")"
check "path: negative control, a file whose bytes differ fails" FAIL "$(pverdict "Read $WORK/p.bad: that is your message." "$WORK/p.bad")"
check "path: negative control, an unreadable file fails" FAIL "$(pverdict "Read $WORK/none.msg: that is your message." "$WORK/none.msg")"

mkrow() { python3 -I -c 'import json,sys
a = sys.argv
json.dump({"id": a[2], "pass": a[3] == "1", "cost_eq_cold": float(a[4]), "cost_eq_warm": float(a[5]), "cost_usd": float(a[6])}, open(a[1], "w"))' "$@"; }
mkdir -p "$WORK/rep/sonnet" "$WORK/rep/haiku" "$WORK/rep2/script"
mkrow "$WORK/rep/sonnet/go-1.result.json" go-1 1 400 200 0.02
mkrow "$WORK/rep/sonnet/go-2.result.json" go-2 1 400 200 0.02
mkrow "$WORK/rep/haiku/go-1.result.json" go-1 1 300 100 0.002
mkrow "$WORK/rep/haiku/go-2.result.json" go-2 0 300 100 0.002
mkrow "$WORK/rep2/script/go-1.result.json" go-1 1 0 0 0
rep="$(python3 -I "$PY" report --runs "$WORK/rep" --fixtures "$FX")"
check "report: the Sonnet row is its own 100%" "1" "$(printf '%s\n' "$rep" | grep -cF '| sonnet | 2 | 100% | 400 | 200 | 0.02000 | 100% | 100% |')"
check "report: Haiku shows its half pass rate, its costs and 50% warm, 10% USD of Sonnet" "1" "$(printf '%s\n' "$rep" | grep -cF '| haiku | 2 | 50% | 300 | 100 | 0.00200 | 50% | 10% |')"
check "report: the table per kind gives each option's pass rate and a dash for a kind without rows" "1 1 1" "$(printf '%s\n' "$rep" | grep -cF '| kind | sonnet pass | haiku pass |') $(printf '%s\n' "$rep" | grep -cF '| go | 100% | 50% |') $(printf '%s\n' "$rep" | grep -cF '| ruling | - | - |')"
mkdir -p "$WORK/rep3/sonnet"
mkrow "$WORK/rep3/sonnet/go-1.result.json" go-1 1 400 200 0.02
python3 -I -c 'import json,sys; json.dump({"id": "go-2", "pass": False, "cost_eq_cold": None, "cost_eq_warm": None, "cost_usd": None}, open(sys.argv[1], "w"))' "$WORK/rep3/sonnet/go-2.result.json"
rep3="$(python3 -I "$PY" report --runs "$WORK/rep3" --fixtures "$FX")"
check "report: a mixed arm averages the priced rows and marks the figures" "1" "$(printf '%s\n' "$rep3" | grep -cF '| sonnet | 2 | 50% | 400* | 200* | 0.02000* | 100%* | 100%* |')"
check "report: the footnote names how many rows had no cost" "1" "$(printf '%s\n' "$rep3" | grep -cF '1 of 2 sonnet rows had no cost')"
check "report: with no Sonnet arm the percentages read n/a" "1" "$(python3 -I "$PY" report --runs "$WORK/rep2" --fixtures "$FX" | grep -cF '| script | 1 | 100% | 0 | 0 | 0.00000 | n/a | n/a |')"

check "gen: three succession fixtures have three distinct message lengths" "3" "$(python3 -I -c 'import json,sys; d = json.load(open(sys.argv[1])); print(len({f["chars"] for f in d["fixtures"] if f["kind"] == "succession"}))' "$FX")"

STUB_MODE=error bash "$RUN" --out "$WORK/o-err" --fixtures "$FX" --arms haiku --max-calls 1 >"$WORK/o-err.log" 2>&1
check "run: an errored call with a matching reply is marked fail" "False 1" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["pass"])' "$WORK/o-err/haiku/succession-1.result.json") $(grep -c '^haiku FAIL' "$WORK/o-err.log")"

cp "$FX" "$WORK/fx-edit.json"
bash "$RUN" --out "$WORK/o-fp" --fixtures "$WORK/fx-edit.json" --arms path >/dev/null 2>&1
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); d["fixtures"][0]["expected"]+=" edited"; json.dump(d, open(sys.argv[1],"w"))' "$WORK/fx-edit.json"
bash "$RUN" --out "$WORK/o-fp" --fixtures "$WORK/fx-edit.json" --arms path >"$WORK/o-fp.log" 2>&1; fp_rc=$?
check "run: resume after changed fixture refuses with exit 2 and named reason" "2 1" "$fp_rc $(grep -ci 'fingerprint' "$WORK/o-fp.log")"

(
  cd "$WORK" || exit 1
  : > "$WORK/sonnet"
  : > "$STUB_LOG"
  HIMMEL_BILLED_OK='' bash "$RUN" --out "$WORK/o-glob" --fixtures "$FX" --arms 'sonne?' >/dev/null 2>&1
  printf '%s %s' "$?" "$(wc -l <"$STUB_LOG" | tr -d ' ')"
) > "$WORK/glob.out"
check "run: quoted glob in --arms is rejected with exit 2 and makes no call" "2 0" "$(cat "$WORK/glob.out")"
check "run: space after comma in --arms is rejected before opt-in" "2 0" "$(: >"$STUB_LOG"; HIMMEL_BILLED_OK='' bash "$RUN" --out "$WORK/o-sp" --fixtures "$FX" --arms 'script, sonnet' >/dev/null 2>&1; printf '%s %s' "$?" "$(wc -l <"$STUB_LOG" | tr -d ' ')")"

cat >"$WORK/bad-relay.sh" <<'EOF'
#!/usr/bin/env bash
bash "$RELAY_BATCH_BUS" delete target "$1" 2>/dev/null; rc1=$?
bash "$RELAY_BATCH_BUS" send onlytwo 2>/dev/null; rc2=$?
printf '%s %s\n' "$rc1" "$rc2" > "$WORK_BUS_RC"
echo "SENDMESSAGE to=x :: y"
EOF
chmod +x "$WORK/bad-relay.sh"
WORK_BUS_RC="$WORK/bus.rc" RELAY_COST_RELAY_BATCH="$WORK/bad-relay.sh" bash "$RUN" --out "$WORK/o-bus" --fixtures "$FX" --arms script >/dev/null 2>&1
check "script arm: generated bus stub exits 1 on wrong verb or arg count" "1 1" "$(cat "$WORK/bus.rc" 2>/dev/null)"

mkdir -p "$WORK/o-leg/sonnet"
: > "$WORK/o-leg/sonnet/succession-1.stream.jsonl"
: > "$WORK/o-leg/sonnet/succession-2.stream.jsonl"
: > "$STUB_LOG"
bash "$RUN" --out "$WORK/o-leg" --fixtures "$FX" --arms sonnet --max-calls 3 >/dev/null 2>&1; leg_rc=$?
check "cap: two legacy streams and a cap of three leave one call in the first run" "3 1" "$leg_rc $(wc -l <"$STUB_LOG" | tr -d ' ')"
: > "$STUB_LOG"
bash "$RUN" --out "$WORK/o-leg" --fixtures "$FX" --arms sonnet --max-calls 3 >/dev/null 2>&1; leg_rc=$?
check "cap: a second run counts the legacy stream its retry has overwritten and makes no call" "3 0" "$leg_rc $(wc -l <"$STUB_LOG" | tr -d ' ')"

mkdir -p "$WORK/o-ro/path/succession-1.result.json"
bash "$RUN" --out "$WORK/o-ro" --fixtures "$FX" --arms path >"$WORK/o-ro.log" 2>&1; ro_rc=$?
check "run: write failure with arm directory present exits 2 with write error" "2 1" "$ro_rc $(grep -c 'could not write' "$WORK/o-ro.log")"

STUB_MODE=exit1 bash "$RUN" --out "$WORK/o-exit1" --fixtures "$FX" --arms haiku --max-calls 1 >"$WORK/o-exit1.log" 2>&1
check "run: nonzero CLI exit with matching reply is marked fail" "False 1" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["pass"])' "$WORK/o-exit1/haiku/succession-1.result.json") $(grep -c '^haiku FAIL' "$WORK/o-exit1.log")"

cat >"$WORK/relay-a.sh" <<'EOF'
#!/usr/bin/env bash
echo "SENDMESSAGE to=x :: a"
EOF
cat >"$WORK/relay-b.sh" <<'EOF'
#!/usr/bin/env bash
echo "SENDMESSAGE to=x :: b"
EOF
chmod +x "$WORK/relay-a.sh" "$WORK/relay-b.sh"
RELAY_COST_RELAY_BATCH="$WORK/relay-a.sh" bash "$RUN" --out "$WORK/o-rel" --fixtures "$FX" --arms script >/dev/null 2>&1
RELAY_COST_RELAY_BATCH="$WORK/relay-b.sh" bash "$RUN" --out "$WORK/o-rel" --fixtures "$FX" --arms script >"$WORK/o-rel.log" 2>&1; rel_rc=$?
check "run: resume after RELAY_COST_RELAY_BATCH change refuses with exit 2" "2 1" "$rel_rc $(grep -ci 'fingerprint' "$WORK/o-rel.log")"
cp "$WORK/relay-a.sh" "$WORK/relay-edit.sh"
RELAY_COST_RELAY_BATCH="$WORK/relay-edit.sh" bash "$RUN" --out "$WORK/o-rel2" --fixtures "$FX" --arms script >/dev/null 2>&1
printf 'echo "edited"\n' >> "$WORK/relay-edit.sh"
RELAY_COST_RELAY_BATCH="$WORK/relay-edit.sh" bash "$RUN" --out "$WORK/o-rel2" --fixtures "$FX" --arms script >"$WORK/o-rel2.log" 2>&1; rel2_rc=$?
check "run: resume after in-place relay edit refuses with exit 2" "2 1" "$rel2_rc $(grep -ci 'fingerprint' "$WORK/o-rel2.log")"

mkdir -p "$WORK/o-sym/path"
ln -s "$WORK/o1/path/go-1.result.json" "$WORK/o-sym/path/go-1.result.json"
bash "$RUN" --out "$WORK/o-sym" --fixtures "$FX" --arms path >"$WORK/o-sym.log" 2>&1; sym_rc=$?
check "run: symlinked result file without fingerprint refuses resume with exit 2" "2 1" "$sym_rc $(grep -ci 'fingerprint' "$WORK/o-sym.log")"

mkdir -p "$WORK/o-loop/path"
ln -s "$WORK/o-loop/path/loop.result.json" "$WORK/o-loop/path/loop.result.json"
bash "$RUN" --out "$WORK/o-loop" --fixtures "$FX" --arms path >"$WORK/o-loop.log" 2>&1; loop_rc=$?
check "run: symlink loop in arm dir without fingerprint refuses resume with exit 2 and writes no fingerprint" "2 0" "$loop_rc $([ -f "$WORK/o-loop/path/.fingerprint" ] && echo 1 || echo 0)"

mkdir -p "$WORK/p1" "$WORK/p2"
printf '#!/usr/bin/env bash\necho "SENDMESSAGE to=x :: p1"\n' > "$WORK/p1/bare-relay.sh"
printf '#!/usr/bin/env bash\necho "SENDMESSAGE to=x :: p2"\n' > "$WORK/p2/bare-relay.sh"
chmod -x "$WORK/p1/bare-relay.sh"; chmod +x "$WORK/p2/bare-relay.sh"
PATH="$WORK/p1:$WORK/p2:$PATH" RELAY_COST_RELAY_BATCH="bare-relay.sh" bash "$RUN" --out "$WORK/o-bare" --fixtures "$FX" --arms script >/dev/null 2>&1; bare_init_rc=$?
check "run: bare relay runs first readable PATH copy" "0 p1" "$bare_init_rc $(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["message"])' "$WORK/o-bare/script/succession-1.delivery.json")"
printf 'echo "edited"\n' >> "$WORK/p1/bare-relay.sh"
PATH="$WORK/p1:$WORK/p2:$PATH" RELAY_COST_RELAY_BATCH="bare-relay.sh" bash "$RUN" --out "$WORK/o-bare" --fixtures "$FX" --arms script >"$WORK/o-bare.log" 2>&1; bare_rc=$?
check "run: bare relay edit on PATH copy that actually ran refuses resume with exit 2" "2 1" "$bare_rc $(grep -ci 'fingerprint' "$WORK/o-bare.log")"

printf '%s\n' '{"type":"result","is_error":false,"total_cost_usd":0.005,"result":"ok"}' >"$WORK/no-usage.jsonl"
check "price: result event with missing usage keeps known total_cost_usd and nulls token costs" "None None 0.005" "$(python3 -I "$PY" price "$WORK/no-usage.jsonl" | python3 -I -c 'import json,sys; r=json.load(sys.stdin); print(r["cost_eq_cold"], r["cost_eq_warm"], r["cost_usd"])')"
mkdir -p "$WORK/rep-usd/sonnet"
python3 -I -c 'import json,sys; json.dump({"id": "go-1", "pass": True, "cost_eq_cold": None, "cost_eq_warm": None, "cost_usd": 0.005}, open(sys.argv[1], "w"))' "$WORK/rep-usd/sonnet/go-1.result.json"
rep_usd="$(python3 -I "$PY" report --runs "$WORK/rep-usd" --fixtures "$FX")"
check "report: row with known total_cost_usd and missing usage still reports USD/msg" "1" "$(printf '%s\n' "$rep_usd" | grep -cF '| sonnet | 1 | 100% | n/a | n/a | 0.00500 | n/a | 100% |')"
check "report: partial-cost footnote does not claim no cost or no result event" "1 0" "$(printf '%s\n' "$rep_usd" | grep -cF '1 of 1 sonnet rows had incomplete cost (missing token usage: 1, missing USD: 0)') $(printf '%s\n' "$rep_usd" | grep -cF 'had no cost (no result event)')"
mkdir -p "$WORK/rep-disjoint/sonnet"
python3 -I -c 'import json,sys; json.dump({"id": "go-1", "pass": True, "cost_eq_cold": None, "cost_eq_warm": None, "cost_usd": 0.01}, open(sys.argv[1], "w"))' "$WORK/rep-disjoint/sonnet/go-1.result.json"
python3 -I -c 'import json,sys; json.dump({"id": "go-2", "pass": True, "cost_eq_cold": 400.0, "cost_eq_warm": 200.0, "cost_usd": None}, open(sys.argv[1], "w"))' "$WORK/rep-disjoint/sonnet/go-2.result.json"
rep_dis="$(python3 -I "$PY" report --runs "$WORK/rep-disjoint" --fixtures "$FX")"
check "report: disjoint missing metrics counts all incomplete rows" "1" "$(printf '%s\n' "$rep_dis" | grep -cF '2 of 2 sonnet rows had incomplete cost (missing token usage: 1, missing USD: 1)')"
check "report: all-missing-cost footnote omits assumed no-result-event claim" "1 0" "$(printf '%s\n' "$rep3" | grep -cF '1 of 2 sonnet rows had no cost; the figures average the 1 priced rows.') $(printf '%s\n' "$rep3" | grep -cF 'no result event')"

mkdir -p "$WORK/tp--claude-worktrees-w1"
printf '%s\n' '{"message":{"role":"assistant","id":"m1","usage":{"cache_read_input_tokens":5000}}}' '{"message":{"role":"assistant","id":"m2","usage":{"cache_read_input_tokens":9000}}}' >"$WORK/tp--claude-worktrees-w1/s1.jsonl"
check "turn-price: computes median cache_read on scratch dir" "2 9000 900.0" "$(python3 -I "$PY" turn-price --dir "$WORK/tp" | python3 -I -c 'import json,sys; r=json.load(sys.stdin); print(r["turns"], r["median_cache_read"], r["median_turn_cost_eq"])')"

check "default_projects_dir: encodes dots as dashes and strips claude worktree suffix" "-srv-my-repo-himmel -srv-my-repo-himmel" "$(python3 -I -c 'import os,sys; sys.path.insert(0, sys.argv[1]); import relay_cost
a = os.path.basename(relay_cost.default_projects_dir("/srv/my.repo/himmel"))
b = os.path.basename(relay_cost.default_projects_dir("/srv/my.repo/himmel/.claude/worktrees/w1"))
print(a, b)' "$HERE")"
mkdir -p "$WORK/main.repo/.git/worktrees/w2" "$WORK/wt2"
printf '../..\n' >"$WORK/main.repo/.git/worktrees/w2/commondir"
printf 'gitdir: %s\n' "$WORK/main.repo/.git/worktrees/w2" >"$WORK/wt2/.git"
wt_key="$(python3 -I -c 'import os,sys; sys.path.insert(0, sys.argv[1]); import relay_cost; print(os.path.basename(relay_cost.default_projects_dir(sys.argv[2])))' "$HERE" "$WORK/wt2")"
check "default_projects_dir: resolves git worktree to main checkout key" "-main-repo" "${wt_key:$((${#wt_key} > 10 ? ${#wt_key} - 10 : 0))}"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
