#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains() and the summary line, as in test-append-results.sh
# Promise: a fault report writes one redacted JSONL row per closed kind (no secret, no path), refuses an unknown kind, dedupes within 60s, and never touches the real state file.
# Hermetic: temp dir only, HIMMEL_AGENT_FAULTS_FILE seam. Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
SCRIPT="$REPO_ROOT/scripts/handover/report-fault.sh"
OLD_SCRIPT="$HERE/report-fault.sh"

tmp="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/report-fault-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] lacks [$3]"; fails=$((fails+1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] has [$3]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }

unset HIMMEL_TICKET HIMMEL_LANE HIMMEL_MODEL HIMMEL_BUS_NAME
export HIMMEL_AGENT_FAULTS_FILE="$tmp/state/agent-faults.jsonl"
export HIMMEL_FAULT_NOW=1800000000
F="$HIMMEL_AGENT_FAULTS_FILE"
tk=HIMMEL

i=0
for k in env credential tool-silent guard-fp safety-refusal; do
    i=$((i+1))
    out=$(bash "$SCRIPT" --kind "$k" --surface "surf$i" --summary "broke $i" --ticket "$tk-1" --lane codex --model m1 --session s1 2>&1); rc=$?
    check "kind $k rc" "$rc" 0
    contains "kind $k reported" "$out" "reported $k surf$i"
done
check "five rows" "$(wc -l < "$F" | tr -d ' ')" 5
row=$(head -n 1 "$F")
for f in '"ts":1800000000' '"lane":"codex"' '"model":"m1"' '"session":"s1"' "\"ticket\":\"$tk-1\"" '"kind":"env"' '"surface":"surf1"'; do
    contains "row has $f" "$row" "$f"
done

before=$(wc -l < "$F" | tr -d ' ')
bash "$SCRIPT" --kind bogus --surface x --summary y >/dev/null 2>&1; check "unknown kind rc" "$?" 2
bash "$SCRIPT" --kind env --surface /etc/passwd --summary y >/dev/null 2>&1; check "path surface rc" "$?" 2
bash "$SCRIPT" --kind env --surface x >/dev/null 2>&1; check "missing summary rc" "$?" 2
bash "$SCRIPT" --kind env --surface x --summary y --lane /etc/x >/dev/null 2>&1; check "path lane rc" "$?" 2
bash "$SCRIPT" --kind env --surface x --summary y --model /etc/x >/dev/null 2>&1; check "absolute model rc" "$?" 2
bash "$SCRIPT" --kind env --surface x --summary y --session a/b >/dev/null 2>&1; check "slash session rc" "$?" 2
bash "$SCRIPT" --kind "env credential" --surface x --summary y >/dev/null 2>&1; check "joined kinds rc" "$?" 2
bash "$SCRIPT" --kind env --count >/dev/null 2>&1; check "count with kind rc" "$?" 2
bash "$SCRIPT" --kind env --surface x --summary y --ticket nope >/dev/null 2>&1; check "bad ticket rc" "$?" 2
bash "$SCRIPT" --kind env --surface x --summary y --bogus >/dev/null 2>&1; check "unknown flag rc" "$?" 2
check "refusals write nothing" "$(wc -l < "$F" | tr -d ' ')" "$before"

export HIMMEL_FAULT_NOW=1800000100
bash "$SCRIPT" --kind credential --surface gh-cli --summary "token ghp_abcdefghijklmnopqrstuvwx failed reading /home/u/salus/key.txt" >/dev/null
last=$(tail -n 1 "$F")
lacks "secret removed" "$last" "ghp_abcdefghijklmnopqrstuvwx"
lacks "path removed" "$last" "/home/u/salus"
contains "path marker" "$last" "[path]"

bash "$SCRIPT" --kind env --surface unicode --summary "caf$(printf '\303\251') done" --model vendor/model-1 >/dev/null
last=$(tail -n 1 "$F")
contains "non-ascii dropped" "$last" '"summary":"caf done"'
contains "slash model kept" "$last" '"model":"vendor/model-1"'

bash "$SCRIPT" --kind credential --surface ctl-split --summary "token ghp_abcdefghijkl$(printf '\001')mnopqrstuvwx failed" >/dev/null
last=$(tail -n 1 "$F")
lacks "secret split by a control byte removed" "$last" "ghp_abcdefghijkl"

bash "$SCRIPT" --kind credential --surface tab-flag --summary "mysql$(printf '\t')-phunter2 failed" >/dev/null
last=$(tail -n 1 "$F")
lacks "tab-separated password flag removed" "$last" "hunter2"

bash "$SCRIPT" --kind credential --surface lf-flag --summary "cli$(printf '\n')--password$(printf '\t')hunter2 failed" >/dev/null
last=$(tail -n 1 "$F")
lacks "newline and tab separated password flag removed" "$last" "hunter2"

bash "$SCRIPT" --kind tool-silent --surface quoter --summary 'said "hi" \ there' >/dev/null
last=$(tail -n 1 "$F")
contains "quote escaped" "$last" 'said \"hi\" \\ there'

export HIMMEL_FAULT_NOW=1800000130
before=$(wc -l < "$F" | tr -d ' ')
out=$(bash "$SCRIPT" --kind credential --surface gh-cli --summary again)
check "dedupe message" "$out" deduped
check "dedupe writes nothing" "$(wc -l < "$F" | tr -d ' ')" "$before"
export HIMMEL_FAULT_NOW=1800000200
out=$(bash "$SCRIPT" --kind credential --surface gh-cli --summary again)
contains "after 60s writes" "$out" "reported credential gh-cli"

export HIMMEL_FAULT_NOW=1800000300
cnt=$(bash "$SCRIPT" --count)
check "count env" "$(printf '%s\n' "$cnt" | grep -x 'env=[0-9]*')" "env=2"
check "count credential" "$(printf '%s\n' "$cnt" | grep -x 'credential=[0-9]*')" "credential=6"
export HIMMEL_FAULT_NOW=1800200000
cnt=$(bash "$SCRIPT" --count)
contains "old rows age out" "$cnt" "env=0"

mkdir -p "$tmp/home"
export HOME="$tmp/home"
unset HIMMEL_AGENT_FAULTS_FILE
HIMMEL_FAULT_NOW=1800000000 bash "$SCRIPT" --kind env --surface s --summary t >/dev/null
check "default path under HOME" "$([ -f "$tmp/home/.himmel/state/agent-faults.jsonl" ] && echo yes || echo no)" yes

export HIMMEL_AGENT_FAULTS_FILE="$tmp/state/fwd-faults.jsonl"
export HIMMEL_FAULT_NOW=1800000500
fwd_e2e_out=$(bash "$OLD_SCRIPT" --kind credential --surface fwd-s --summary "secret ghp_abcdefghijklmnopqrstuvwx at /home/u/key.txt" 2>&1); fwd_e2e_rc=$?
check "old chief-kit/report-fault.sh forwarder e2e rc" "$fwd_e2e_rc" 0
contains "old chief-kit/report-fault.sh forwarder e2e reported" "$fwd_e2e_out" "reported credential fwd-s"
fwd_row=$(tail -n 1 "$HIMMEL_AGENT_FAULTS_FILE")
lacks "old chief-kit/report-fault.sh forwarder redacts secret" "$fwd_row" "ghp_abcdefghijklmnopqrstuvwx"
contains "old chief-kit/report-fault.sh forwarder redacts path" "$fwd_row" "[path]"
fwd_cnt=$(bash "$OLD_SCRIPT" --count 2>&1); fwd_cnt_rc=$?
check "old chief-kit/report-fault.sh forwarder --count rc" "$fwd_cnt_rc" 0
contains "old chief-kit/report-fault.sh forwarder --count value" "$fwd_cnt" "credential=1"

mkdir -p "$tmp/fwd/chief-kit"
cp "$OLD_SCRIPT" "$tmp/fwd/chief-kit/report-fault.sh"
cat > "$tmp/fwd/report-fault.sh" <<'EOF'
#!/usr/bin/env bash
IFS='|'; printf 'forwarded:%s\n' "$*"
exit 42
EOF
chmod +x "$tmp/fwd/report-fault.sh"
fwd_rc=0
fwd_out=$(bash "$tmp/fwd/chief-kit/report-fault.sh" --kind env --surface s --summary "hello world" 2>&1) || fwd_rc=$?
check "old chief-kit/report-fault.sh delegates args and exit to ../report-fault.sh" "$fwd_rc:$fwd_out" "42:forwarded:--kind|env|--surface|s|--summary|hello world"
ln -s "$tmp/fwd/chief-kit" "$tmp/fwd-link"
sym_rc=0
sym_out=$(bash "$tmp/fwd-link/report-fault.sh" --count 2>&1) || sym_rc=$?
check "old chief-kit/report-fault.sh resolves symlinked dir via cd -P" "$sym_rc:$sym_out" "42:forwarded:--count"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
