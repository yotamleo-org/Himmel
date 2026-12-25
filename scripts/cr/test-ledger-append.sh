#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# shellcheck disable=SC2015  # A && B || C intentional in check() and final assert
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
HERE="$(cd "$(dirname "$0")" && pwd)"; LA_REAL="$HERE/ledger-append.sh"; LA="$LA_REAL"
KP=HIMMEL
tmp="$(mktemp -d -t cr-ledger-fixture.XXXXXX)" || exit 1
trap 'rm -rf "$tmp"' EXIT; L="$tmp/ledger.jsonl"
export HOME="$tmp/home"
mkdir -p "$HOME/.himmel"
export HIMMEL_POLICY_FOLLOWS_HOME=1
printf '{"station":{"id":"overlord"}}' > "$HOME/.himmel/config.json"
cat > "$tmp/la-shim.sh" <<'SHIM'
#!/usr/bin/env bash
args=("$@"); has_rc=0; verdict=""; prev=""
for a in "$@"; do
  case "$a" in reason_code=*) has_rc=1;; verdict=*) [ "$prev" = --set ] && verdict="${a#verdict=}";; esac
  [ "$prev" = --verdict ] && verdict="$a"
  { [ "$a" = --reason-code ] || [ "$a" = --batch-file ]; } && has_rc=1
  prev="$a"
done
if [ "$has_rc" = 0 ]; then
  case "$verdict:$1" in
    disproved:finding) args+=(--reason-code wrong);;
    deferred:finding) args+=(--reason-code polish);;
    disproved:amend) args+=(--set reason_code=wrong);;
    deferred:amend) args+=(--set reason_code=polish);;
  esac
fi
exec bash "$LA_REAL" "${args[@]}"
SHIM
export LA_REAL
LA="$tmp/la-shim.sh"
fails=0; check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

CR_LEDGER="$L" bash "$LA" finding --branch b --head H1 --model m --id m-1 --severity critical --file f --line 3 --verdict agreed
CR_LEDGER="$L" bash "$LA" finding --branch b --head H1 --model m --id m-1 --severity critical --file f --line 3 --verdict agreed
check "finding dedup on (head,id)" "$(wc -l < "$L" | tr -d ' ')" "1"

CR_LEDGER="$L" bash "$LA" finding --branch b --head H2 --model m --id m-1 --severity critical --file f --line 3 --verdict disproved
check "new head -> new line" "$(wc -l < "$L" | tr -d ' ')" "2"

CR_LEDGER="$L" bash "$LA" finding --branch b --head H5 --model qwen3coder --responding-model qwen-flash --id qwen3coder-1 --severity critical --file f --line 3 --verdict agreed
check "finding stores responding_model separately from model key" "$(L="$L" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="H5");console.log(o.model+","+o.responding_model)')" "qwen3coder,qwen-flash"

CR_LEDGER="$L" bash "$LA" avail --branch b --head H1 --model m --status ok
CR_LEDGER="$L" bash "$LA" avail --branch b --head H1 --model m --status ok
check "avail dedup on (head,model)" "$(grep -c '"kind":"avail"' "$L")" "1"

CR_LEDGER="$L" bash "$LA" avail --branch b --head H5 --model qwen3coder --responding-model qwen-flash --status ok
CR_LEDGER="$L" bash "$LA" avail --branch b --head H5 --model qwen3coder --responding-model qwen-plus --status ok
check "avail responding_model does not change dedup key" "$(grep -c '"kind":"avail".*"head":"H5"' "$L")" "1"
check "avail stores first responding_model" "$(L="$L" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="avail"&&r.head==="H5");console.log(o.model+","+o.responding_model)')" "qwen3coder,qwen-flash"

AV="$tmp/avail-supersede.jsonl"
CR_LEDGER="$AV" bash "$LA" avail --branch b --head SH1 --model glm --status unavailable --reason quota-5h
CR_LEDGER="$AV" bash "$LA" avail --branch b --head SH1 --model glm --status ok
check "avail unavailable->ok appends (not dropped)" "$(grep -c '"kind":"avail".*"head":"SH1"' "$AV")" "2"
check "avail unavailable->ok: the ok row is the effective (last) record" "$(L="$AV" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="avail"&&r.head==="SH1");console.log(rs[rs.length-1].status)')" "ok"

CR_LEDGER="$AV" bash "$LA" avail --branch b --head SH1 --model glm --status unavailable --reason later-failure 2>"$tmp/downgrade.err"
check "avail ok->unavailable downgrade exits 0 (quiet refusal, not an error)" "$?" "0"
check "avail ok->unavailable downgrade writes NOTHING" "$(grep -c '"kind":"avail".*"head":"SH1"' "$AV")" "2"
check "avail ok->unavailable downgrade names the reason" "$(grep -c 'DOWNGRADE' "$tmp/downgrade.err")" "1"
check "avail downgrade leaves the ok row as the last record" "$(L="$AV" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="avail"&&r.head==="SH1");console.log(rs[rs.length-1].status)')" "ok"

AVR="$tmp/avail-refusal.jsonl"
CR_LEDGER="$AVR" bash "$LA" avail --branch b --head SH9 --model glm --status ok
CR_LEDGER="$AVR" bash "$LA" avail --branch b --head SH9 --model glm --status unavailable --reason certify-refused 2>"$tmp/refusal.err"
check "ok->unavailable certify-refused exits 0" "$?" "0"
check "ok->unavailable certify-refused row is APPENDED, not dropped" "$(grep -c '"reason":"certify-refused"' "$AVR")" "1"
check "the certify-refused row is the effective (last) record" "$(L="$AVR" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="avail"&&r.head==="SH9");const l=rs[rs.length-1];console.log(l.status+","+l.reason)')" "unavailable,certify-refused"
check "appending the refusal prints no DOWNGRADE note" "$(grep -c 'DOWNGRADE' "$tmp/refusal.err")" "0"
CR_LEDGER="$AVR" bash "$LA" avail --branch b --head SH9 --model glm --status unavailable --reason certify-refused 2>/dev/null
check "an identical certify-refused repeat is still a quiet no-op" "$(grep -c '"reason":"certify-refused"' "$AVR")" "1"

AVF="$tmp/avail-recordfailed.jsonl"
CR_LEDGER="$AVF" bash "$LA" avail --branch b --head SF1 --model glm --status ok
CR_LEDGER="$AVF" bash "$LA" avail --branch b --head SF1 --model glm --status unavailable --reason record-failed 2>"$tmp/rf.err"
check "ok->unavailable record-failed row is APPENDED, not dropped" "$(grep -c '"reason":"record-failed"' "$AVF")" "1"
check "the record-failed row is the effective (last) record" "$(L="$AVF" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="avail"&&r.head==="SF1");const l=rs[rs.length-1];console.log(l.status+","+l.reason)')" "unavailable,record-failed"
check "appending record-failed prints no DOWNGRADE note" "$(grep -c 'DOWNGRADE' "$tmp/rf.err")" "0"
CR_LEDGER="$AVF" bash "$LA" avail --branch b --head SF2 --model glm --status ok
CR_LEDGER="$AVF" bash "$LA" avail --branch b --head SF2 --model codex --status unavailable --reason record-failed
check "record-failed at another model leaves the ok row alone" "$(grep -c '"head":"SF2".*"status":"ok"' "$AVF")" "1"

CR_LEDGER="$AV" bash "$LA" avail --branch b --head SH1 --model glm --status ok
check "avail identical repeat after supersede still dedups" "$(grep -c '"kind":"avail".*"head":"SH1"' "$AV")" "2"

AV2="$tmp/avail-reclassify.jsonl"
CR_LEDGER="$AV2" bash "$LA" avail --branch b --head SH4 --model codex --status unavailable --reason quota
CR_LEDGER="$AV2" bash "$LA" avail --branch b --head SH4 --model codex --status unavailable --reason config
check "avail unavailable(quota) -> unavailable(config) appends (reclassification)" "$(grep -c '"kind":"avail".*"head":"SH4"' "$AV2")" "2"
check "avail reclassification: config is the effective (last) reason" "$(L="$AV2" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="avail"&&r.head==="SH4");console.log(rs[rs.length-1].reason)')" "config"

CR_LEDGER="$AV2" bash "$LA" avail --branch b --head SH5 --model codex --status unavailable --reason quota
CR_LEDGER="$AV2" bash "$LA" avail --branch b --head SH5 --model codex --status unavailable --reason quota
check "avail unavailable(quota) -> unavailable(quota) still dedups (same reason)" "$(grep -c '"kind":"avail".*"head":"SH5"' "$AV2")" "1"

AVI="$tmp/avail-supersede-id.jsonl"
CR_LEDGER="$AVI" bash "$LA" avail --branch b --head SH2 --model glm --status unavailable --reason quota-5h --artifact diff
CR_LEDGER="$AVI" bash "$LA" avail --branch b --head SH2 --model glm --status ok --artifact spec
check "avail recovery across different artifact appends (supersedes on head+model)" "$(grep -c '"kind":"avail".*"head":"SH2"' "$AVI")" "2"
check "avail recovery across artifact: ok is the effective (last) record" "$(L="$AVI" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="avail"&&r.head==="SH2");console.log(rs[rs.length-1].status)')" "ok"
CR_LEDGER="$AVI" bash "$LA" avail --branch b --head SH3 --model glm --status ok --perspective off
CR_LEDGER="$AVI" bash "$LA" avail --branch b --head SH3 --model glm --status unavailable --reason later-failure --perspective on 2>"$tmp/downgrade-arm.err"
check "avail downgrade across perspective exits 0 (quiet refusal)" "$?" "0"
check "avail downgrade across perspective writes NOTHING" "$(grep -c '"kind":"avail".*"head":"SH3"' "$AVI")" "1"
check "avail downgrade across perspective names the reason" "$(grep -c 'DOWNGRADE' "$tmp/downgrade-arm.err")" "1"

CR_LEDGER="$L" bash "$LA" usage --branch b --head H1 --model codex --prompt-chars 4000 --response-chars 800
CR_LEDGER="$L" bash "$LA" usage --branch b --head H1 --model codex --prompt-chars 4000 --response-chars 800
check "usage dedup on (head,model)" "$(grep -c '"kind":"usage"' "$L")" "1"
check "usage est_prompt_tokens=1000" "$(L="$L" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="usage");console.log(o.est_prompt_tokens)')" "1000"
check "usage est_completion_tokens=200" "$(L="$L" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="usage");console.log(o.est_completion_tokens)')" "200"
check "usage est_total_tokens=1200" "$(L="$L" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="usage");console.log(o.est_total_tokens)')" "1200"
check "usage marked estimated" "$(L="$L" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="usage");console.log(o.estimated)')" "true"
CR_LEDGER="$L" bash "$LA" usage --branch b --head H2 --model codex --prompt-chars 40 --response-chars 8
check "usage new head -> new line" "$(grep -c '"kind":"usage"' "$L")" "2"

CR_LEDGER="$L" bash "$LA" usage --branch b --head H3 --model codex --prompt-chars abc --response-chars 800
check "non-numeric prompt-chars -> est_prompt_tokens 0" "$(L="$L" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="usage"&&r.head==="H3");console.log(o.est_prompt_tokens+","+o.est_completion_tokens)')" "0,200"

CR_LEDGER="$L" bash "$LA" usage --branch b --head H4 --model codex --prompt-chars 0 --response-chars 0
check "zero-char usage -> est_total 0, estimated" "$(L="$L" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="usage"&&r.head==="H4");console.log(o.est_total_tokens+","+o.estimated)')" "0,true"

LP="$tmp/persp.jsonl"
CR_LEDGER="$LP" bash "$LA" finding --branch b --head HP --model m --id p-1 --severity major --file f --line 1 --verdict agreed --perspective off
CR_LEDGER="$LP" bash "$LA" finding --branch b --head HP --model m --id p-1 --severity major --file f --line 1 --verdict agreed --perspective on
check "perspective off+on both recorded (no silent drop)" "$(grep -c '"kind":"finding"' "$LP")" "2"
CR_LEDGER="$LP" bash "$LA" finding --branch b --head HP --model m --id p-1 --severity major --file f --line 1 --verdict agreed --perspective on
check "same head+id+artifact+perspective dedups" "$(grep -c '"kind":"finding"' "$LP")" "2"
CR_LEDGER="$LP" bash "$LA" avail --branch b --head HP --model m --status ok --perspective off
CR_LEDGER="$LP" bash "$LA" avail --branch b --head HP --model m --status ok --perspective on
check "avail across perspective arms dedups on (head,model)" "$(grep -c '"kind":"avail"' "$LP")" "1"
CR_LEDGER="$LP" bash "$LA" avail --branch b --head HP --model m --status ok --perspective on
check "avail same head+model+perspective still dedups" "$(grep -c '"kind":"avail"' "$LP")" "1"
LArt="$tmp/artifact.jsonl"
CR_LEDGER="$LArt" bash "$LA" finding --branch b --head HA --model m --id a-1 --severity major --file f --line 1 --verdict agreed --artifact diff
CR_LEDGER="$LArt" bash "$LA" finding --branch b --head HA --model m --id a-1 --severity major --file f --line 1 --verdict agreed --artifact spec
check "artifact diff+spec both recorded (no silent drop)" "$(grep -c '"kind":"finding"' "$LArt")" "2"
LD="$tmp/default.jsonl"
CR_LEDGER="$LD" bash "$LA" finding --branch b --head HD --model m --id d-1 --severity minor --file f --line 2 --verdict agreed
check "default artifact=diff" "$(L="$LD" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="finding");console.log(o.artifact)')" "diff"
check "default perspective=off" "$(L="$LD" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="finding");console.log(o.perspective)')" "off"
CR_LEDGER="$LD" bash "$LA" finding --branch b --head HD --model m --id d-2 --severity minor --file f --line 2 --verdict agreed --artifact bogus >/dev/null 2>&1
check "invalid --artifact rejected" "$?" "2"
CR_LEDGER="$LD" bash "$LA" finding --branch b --head HD --model m --id d-3 --severity minor --file f --line 2 --verdict agreed --perspective maybe >/dev/null 2>&1
check "invalid --perspective rejected" "$?" "2"
CR_LEDGER="$L" bash "$LA" bogus --branch b --head H1 --model m >/dev/null 2>&1
check "unknown kind rejected" "$?" "2"

check "valid json lines" "$(L="$L" node -e 'require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).forEach(l=>JSON.parse(l));console.log("ok")')" "ok"

LR="$tmp/reason.jsonl"
CR_LEDGER="$LR" bash "$LA" avail --branch b --head RH1 --model glm --status unavailable --reason quota-5h --detail "429 usage limit reached"
check "reason field stored" "$(L="$LR" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="RH1");console.log(o.reason)')" "quota-5h"
check "detail field stored" "$(L="$LR" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="RH1");console.log(o.detail)')" "429 usage limit reached"

CR_LEDGER="$LR" bash "$LA" avail --branch b --head RH2 --model glm --status ok
check "no --reason -> reason key absent" "$(L="$LR" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="RH2");console.log("reason" in o)')" "false"
check "no --detail -> detail key absent" "$(L="$LR" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="RH2");console.log("detail" in o)')" "false"

CR_LEDGER="$LR" bash "$LA" avail --branch b --head RH1 --model glm --status unavailable --reason auth --detail "different text"
check "reason/detail change on a same-status repeat appends (reclassification)" "$(grep -c '"head":"RH1"' "$LR")" "2"

CR_LEDGER="$LR" bash "$LA" finding --branch b --head RH3 --model m --id m-9 --severity minor --file f --line 1 --verdict agreed --reason malformed-output
check "finding reason field stored" "$(L="$LR" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="RH3");console.log(o.reason)')" "malformed-output"

LONG_DETAIL="$(printf 'x%.0s' $(seq 1 250))"
CR_LEDGER="$LR" bash "$LA" avail --branch b --head RH4 --model m --status unavailable --reason generic-rc-1 --detail "$LONG_DETAIL"
check "detail truncated to <=200 chars" "$(L="$LR" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="RH4");console.log(o.detail.length<=200)')" "true"

CR_LEDGER="$LR" bash "$LA" avail --branch b --head RH5 --model m --status unavailable --reason http-5xx --detail "line one
line two"
check "detail flattens newlines" "$(L="$LR" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="RH5");console.log(o.detail)')" "line one line two"

CR_LEDGER="$LR" bash "$LA" avail --branch b --head RH6 --model m --status unavailable --reason auth --detail "auth failed, token: abcdef0123456789ghijklm"  # gitleaks:allow (fake fixture for the scrub test)
check "detail scrubs a token=<value> shape" "$(L="$LR" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="RH6");console.log(o.detail.includes("abcdef0123456789ghijklm"))')" "false"  # gitleaks:allow (fake fixture)
contains_json_detail() { L="$LR" HEAD_="$1" NEEDLE="$2" node -e 'const fs=require("fs"),e=process.env;const o=fs.readFileSync(e.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head===e.HEAD_);console.log(o.detail.includes(e.NEEDLE))'; }
check "detail scrub leaves [REDACTED] marker" "$(contains_json_detail RH6 '[REDACTED]')" "true"

CR_LEDGER="$LR" bash "$LA" avail --branch b --head RH7 --model m --status unavailable --reason auth --detail "Authorization: Bearer sk-abcdefghij0123456789"  # gitleaks:allow (fake fixture for the scrub test)
check "detail scrubs a Bearer token" "$(contains_json_detail RH7 'sk-abcdefghij0123456789')" "false"  # gitleaks:allow (fake fixture)

CR_LEDGER="$LR" bash "$LA" avail --branch b --head RHA --model m --status unavailable --reason auth --detail "401: incorrect api key sk-proj-FAKEFAKEFAKEFAKEFAKE0000"  # gitleaks:allow (fake fixture for the scrub test)
check "detail scrubs a hyphenated sk- key" "$(contains_json_detail RHA 'sk-proj-FAKEFAKEFAKEFAKEFAKE0000')" "false"  # gitleaks:allow (fake fixture)
check "the hyphenated-key scrub leaves a marker" "$(contains_json_detail RHA '[REDACTED]')" "true"

CR_LEDGER="$LR" bash "$LA" avail --branch b --head RH8 --model m --status unavailable --reason auth --detail "aws key AKIAABCDEFGHIJKLMNOP leaked"  # gitleaks:allow (fake fixture for the scrub test)
check "detail scrubs an AWS-shaped key" "$(contains_json_detail RH8 'AKIAABCDEFGHIJKLMNOP')" "false"  # gitleaks:allow (fake fixture)

# `# gitleaks:allow`), blocking propagation. Joined at runtime it still matches
_tg_id="123456789"; _tg_sec="AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsawX"
CR_LEDGER="$LR" bash "$LA" avail --branch b --head RH9 --model m --status unavailable --reason http-4xx --detail "telegram token ${_tg_id}:${_tg_sec} leaked"
check "detail scrubs a telegram-bot-token shape" "$(contains_json_detail RH9 "${_tg_id}:${_tg_sec}")" "false"

LT="$tmp/text.jsonl"
CR_LEDGER="$LT" bash "$LA" finding --branch b --head TX1 --model m --id t-1 --severity imp --file f --line 1 --verdict "" --text "- [t-1]: the thing is wrong [f:1]"
check "finding stores text" "$(L="$LT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="TX1");console.log(o.text)')" "- [t-1]: the thing is wrong [f:1]"

CR_LEDGER="$LT" bash "$LA" finding --branch b --head TX2 --model m --id t-2 --severity imp --file f --line 1 --verdict ""
check "no --text -> text key absent" "$(L="$LT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="TX2");console.log("text" in o)')" "false"

LONG_TEXT="$(printf 'y%.0s' $(seq 1 600))"
CR_LEDGER="$LT" bash "$LA" finding --branch b --head TX3 --model m --id t-3 --severity imp --file f --line 1 --verdict "" --text "$LONG_TEXT"
check "text truncated to <=500 chars" "$(L="$LT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="TX3");console.log(o.text.length<=500)')" "true"

CR_LEDGER="$LT" bash "$LA" finding --branch b --head TX4 --model m --id t-4 --severity imp --file f --line 1 --verdict "" --text "line one
line two"
check "text flattens newlines" "$(L="$LT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="TX4");console.log(o.text)')" "line one line two"

CR_LEDGER="$LT" bash "$LA" finding --branch b --head TX5 --model m --id t-5 --severity imp --file f --line 1 --verdict "" --text 'the "quoted" claim'
check "text with quotes round-trips" "$(L="$LT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="TX5");console.log(o.text)')" 'the "quoted" claim'

CR_LEDGER="$LT" bash "$LA" finding --branch b --head TX6 --model m --id t-6 --severity imp --file f --line 1 --verdict "" --text "found a leaked Bearer sk-abcdefghij0123456789 in the diff"  # gitleaks:allow (fake fixture for the scrub test)
check "text scrubs a secret" "$(L="$LT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="TX6");console.log(o.text.includes("sk-abcdefghij0123456789"))')" "false"  # gitleaks:allow (fake fixture)
check "text scrub leaves a [REDACTED] marker" "$(L="$LT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="TX6");console.log(o.text.includes("[REDACTED]"))')" "true"

CR_LEDGER="$LT" bash "$LA" finding --branch b --head TX7 --model m --id t-7 --severity imp --file f --line 1 --verdict "" --text "Token:
abcdefghijklmnopqrst"  # gitleaks:allow (fake fixture for the scrub test)
check "text scrubs a token split across an embedded newline" "$(L="$LT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="TX7");console.log(o.text.includes("abcdefghijklmnopqrst")+","+o.text.includes("[REDACTED]"))')" "false,true"  # gitleaks:allow (fake fixture)

CR_LEDGER="$LT" bash "$LA" finding --branch b --head TX8 --model m --id t-8 --severity imp --file f --line 1 --verdict "" --text $'Token:\rzxywvutsrqponmlkjihg'  # gitleaks:allow (fake fixture for the scrub test)
check "text scrubs a token split across a lone carriage return" "$(L="$LT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="TX8");console.log(o.text.includes("zxywvutsrqponmlkjihg")+","+o.text.includes("[REDACTED]"))')" "false,true"  # gitleaks:allow (fake fixture)

LMX="$tmp/mixed-consumer.jsonl"
{
  printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"MX1","model":"m","finding_id":"mx-1","severity":"imp","file":"f","line":1,"verdict":"","artifact":"diff","perspective":"off"}\n'
  printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"MX2","model":"m","finding_id":"mx-2","severity":"imp","file":"f","line":1,"verdict":"","artifact":"diff","perspective":"off","text":"has text"}\n'
} > "$LMX"
check "mixed ledger (legacy row with no text + a new row with text) parses cleanly" \
    "$(node -e 'const rs=require("fs").readFileSync(process.argv[1],"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(("text" in rs[0])+","+rs[1].text)' "$LMX")" "false,has text"

AM="$tmp/amend.jsonl"; : > "$AM"
CR_LEDGER="$AM" bash "$LA" finding --branch b --head AH1 --model codex-adv --id codex-adv-1 --severity imp --file f --line 3 --verdict agreed

CR_LEDGER="$AM" bash "$LA" finding --branch b --head AH1 --model codex-adv --id codex-adv-1 --severity sug --file f --line 3 --verdict agreed 2>"$tmp/conflict.err"
check "conflicting re-append exits non-zero (was a silent 0)" "$?" "3"
check "conflicting re-append wrote NOTHING" "$(wc -l < "$AM" | tr -d ' ')" "1"
check "conflicting re-append names the amend verb" "$(grep -c 'amend --head' "$tmp/conflict.err")" "1"
check "conflicting re-append says nothing was written" "$(grep -c 'NOTHING was written' "$tmp/conflict.err")" "1"

CR_LEDGER="$AM" bash "$LA" finding --branch b --head AH1 --model codex-adv --id codex-adv-1 --severity imp --file f --line 3 --verdict agreed
check "identical re-append still exits 0 (idempotent)" "$?" "0"
check "identical re-append adds no line" "$(wc -l < "$AM" | tr -d ' ')" "1"

GIT_FULL=$(git rev-parse --verify HEAD)
GIT_SHORT=$(git rev-parse --short HEAD)
HN="$tmp/head-normalize.jsonl"; : > "$HN"
CR_LEDGER="$HN" bash "$LA" finding --branch b --head "$GIT_SHORT" --model codex --id codex-1 --severity imp --file f --line 3 --verdict ""
CR_LEDGER="$HN" bash "$LA" avail --branch b --head "$GIT_SHORT" --model codex --status ok
CR_LEDGER="$HN" bash "$LA" usage --branch b --head "$GIT_SHORT" --model codex --prompt-chars 40 --response-chars 8
CR_LEDGER="$HN" bash "$LA" attempt --branch b --head "$GIT_SHORT" --model codex --status ok --attempt 1 --duration-secs 2
check "short --head normalizes for finding/avail/usage/attempt" "$(L="$HN" FULL="$GIT_FULL" node -e 'const rows=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rows.length+","+rows.every(r=>r.head===process.env.FULL))')" "4,true"
CR_LEDGER="$HN" bash "$LA" finding --branch b --head "$GIT_SHORT" --model codex --id codex-1 --severity imp --file f --line 3 --verdict disproved
check "verdict-only re-append at short head exits 0" "$?" "0"
check "verdict-only re-append writes an amend at the full key" "$(L="$HN" FULL="$GIT_FULL" node -e 'const rows=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);const a=rows.find(r=>r.kind==="amend"&&r.finding_id==="codex-1");console.log(a.target_head+","+a.set.verdict)')" "$GIT_FULL,disproved"
BAD="$tmp/bad-short.jsonl"; : > "$BAD"
CR_LEDGER="$BAD" bash "$LA" avail --branch b --head 0000000 --model codex --status ok 2>"$tmp/bad-short.err"
check "unresolvable abbreviated --head is rejected" "$?" "2"
check "unresolvable abbreviated --head writes no row" "$(wc -l < "$BAD" | tr -d ' ')" "0"
check "unresolvable abbreviated --head error is loud" "$(grep -c 'does not resolve' "$tmp/bad-short.err")" "1"

CR_LEDGER="$HN" bash "$LA" finding --branch b --head "$GIT_SHORT" --model codex --id codex-2 --severity crit --file f --line 3 --verdict ""
CR_LEDGER="$HN" bash "$LA" finding --branch b --head "$GIT_SHORT" --model codex --id codex-2 --severity sug --file f --line 3 --verdict disproved 2>/dev/null
check "empty-verdict prior + severity change still refuses (not verdict-only)" "$?" "3"

RV="$tmp/reverdict.jsonl"; : > "$RV"
CR_LEDGER="$RV" bash "$LA" finding --branch b --head "$GIT_SHORT" --model codex --id codex-3 --severity imp --file f --line 3 --verdict ""
CR_LEDGER="$RV" bash "$LA" finding --branch b --head "$GIT_SHORT" --model codex --id codex-3 --severity imp --file f --line 3 --verdict agreed
check "first verdict fill-in is a verdict-only amend" "$(L="$RV" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend"&&r.finding_id==="codex-3");console.log(rs.length+","+rs[0].set.verdict)')" "1,agreed"
CR_LEDGER="$RV" bash "$LA" finding --branch b --head "$GIT_SHORT" --model codex --id codex-3 --severity imp --file f --line 3 --verdict disproved 2>/dev/null
check "re-verdicting an ALREADY-amended finding refuses (not another auto-amend)" "$?" "3"
check "the already-amended finding gets no second amend" "$(L="$RV" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend"&&r.finding_id==="codex-3");console.log(rs.length)')" "1"

LG="$tmp/legacy-short.jsonl"
printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"%s","model":"codex","finding_id":"codex-4","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n' "$GIT_SHORT" > "$LG"
CR_LEDGER="$LG" bash "$LA" finding --branch b --head "$GIT_SHORT" --model codex --id codex-4 --severity imp --file f --line 3 --verdict agreed 2>/dev/null
check "verdict append against a legacy short-keyed row refuses (collision, not a new row)" "$?" "3"
check "legacy short row collision writes no parallel finding row" "$(L="$LG" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs.filter(r=>r.kind==="finding"&&r.finding_id==="codex-4").length)')" "1"

AMB="$tmp/ambiguous-pair.jsonl"
{
  printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"%s","model":"codex","finding_id":"codex-5","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n' "$GIT_SHORT"
  printf '{"kind":"finding","ts":"2020-01-02T00:00:00Z","branch":"b","head":"%s","model":"codex","finding_id":"codex-5","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n' "$GIT_FULL"
} > "$AMB"
CR_LEDGER="$AMB" bash "$LA" finding --branch b --head "$GIT_SHORT" --model codex --id codex-5 --severity imp --file f --line 3 --verdict agreed 2>"$tmp/ambiguous.err"
check "a stale short+full duplicate pair refuses (ambiguous, not a guess)" "$?" "3"
check "ambiguity refusal names the count" "$(grep -c 'matches 2 distinct existing rows' "$tmp/ambiguous.err")" "1"
check "ambiguity refusal writes nothing" "$(wc -l < "$AMB" | tr -d ' ')" "2"

AMB_A="$tmp/ambiguous-pair-a.jsonl"; cp "$AMB" "$AMB_A"
CR_LEDGER="$AMB_A" bash "$LA" amend --branch b --head "$GIT_SHORT" --id codex-5 --set severity=sug --reason "picking the short-keyed row"
check "amend on an ambiguous pair: exact match on the SHORT raw head resolves it" "$?" "0"
check "amend on an ambiguous pair: targets the short-keyed row, not last-in-order" \
    "$(L="$AMB_A" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");console.log(rs[rs.length-1].target_head)')" "$GIT_SHORT"

AMB_B="$tmp/ambiguous-pair-b.jsonl"
{
  printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"%s","model":"codex","finding_id":"codex-5","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n' "$GIT_FULL"
  printf '{"kind":"finding","ts":"2020-01-02T00:00:00Z","branch":"b","head":"%s","model":"codex","finding_id":"codex-5","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n' "$GIT_SHORT"
} > "$AMB_B"
CR_LEDGER="$AMB_B" bash "$LA" amend --branch b --head "$GIT_FULL" --id codex-5 --set severity=sug --reason "picking the full-keyed row"
check "amend on an ambiguous pair: exact match on the FULL raw head resolves it" "$?" "0"
check "amend on an ambiguous pair: targets the full-keyed row even though it is NOT last-in-order" \
    "$(L="$AMB_B" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");console.log(rs[rs.length-1].target_head)')" "$GIT_FULL"

AMB_C="$tmp/ambiguous-pair-c.jsonl"; cp "$AMB" "$AMB_C"
AMBIG_ABBR="${GIT_FULL:0:$((${#GIT_SHORT} + 3))}"
CR_LEDGER="$AMB_C" bash "$LA" amend --branch b --head "$AMBIG_ABBR" --id codex-5 --set severity=sug --reason x 2>"$tmp/amend-ambiguous.err"
check "amend on an ambiguous pair: a third non-matching abbreviation still refuses" "$?" "3"
check "amend ambiguity refusal names the short raw head" "$(grep -c "$GIT_SHORT" "$tmp/amend-ambiguous.err")" "3"
check "amend ambiguity refusal names the full raw head" "$(grep -c "$GIT_FULL" "$tmp/amend-ambiguous.err")" "1"
check "amend ambiguity refusal writes nothing" "$(wc -l < "$AMB_C" | tr -d ' ')" "2"

REKEY_ONLY="$tmp/rekey-only-effective.jsonl"
{
  printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"AH10","model":"codex","finding_id":"codex-10","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n'
  printf '{"kind":"amend","ts":"2020-01-02T00:00:00Z","branch":"b","target_head":"AH10","finding_id":"codex-10","artifact":"diff","perspective":"off","set":{"head":"aaaa1110"},"reason":"re-key row1 onto aaaa1110"}\n'
  printf '{"kind":"finding","ts":"2020-01-03T00:00:00Z","branch":"b","head":"aaaa1110","model":"codex","finding_id":"codex-10","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n'
  printf '{"kind":"amend","ts":"2020-01-04T00:00:00Z","branch":"b","target_head":"aaaa1110","finding_id":"codex-10","artifact":"diff","perspective":"off","set":{"head":"cccc3330"},"reason":"re-key row2 AWAY onto cccc3330"}\n'
} > "$REKEY_ONLY"
CR_LEDGER="$REKEY_ONLY" bash "$LA" amend --branch b --head aaaa1110 --id codex-10 --set severity=sug --reason "target the row that EFFECTIVELY sits at aaaa1110"
check "amend picks the row whose EFFECTIVE head matches, not the one whose stale raw head matches" "$?" "0"
check "amend on the re-keyed row records row1 (AH10) as target_head, not row2" \
    "$(L="$REKEY_ONLY" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");console.log(rs[rs.length-1].target_head)')" "AH10"

REKEY_DUP="$tmp/rekey-dup-effective.jsonl"
{
  printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"AH20","model":"codex","finding_id":"codex-11","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n'
  printf '{"kind":"amend","ts":"2020-01-02T00:00:00Z","branch":"b","target_head":"AH20","finding_id":"codex-11","artifact":"diff","perspective":"off","set":{"head":"bbbb2220"},"reason":"re-key onto bbbb2220"}\n'
  printf '{"kind":"finding","ts":"2020-01-03T00:00:00Z","branch":"b","head":"bbbb2220","model":"codex","finding_id":"codex-11","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n'
} > "$REKEY_DUP"
CR_LEDGER="$REKEY_DUP" bash "$LA" amend --branch b --head bbbb2220 --id codex-11 --set severity=sug --reason x 2>"$tmp/rekey-dup.err"
check "amend refuses when a re-keyed row and an unrelated row share one effective head (genuine ambiguity)" "$?" "3"
check "amend refusal on shared effective heads writes nothing" "$(wc -l < "$REKEY_DUP" | tr -d ' ')" "3"

RK="$tmp/rekeyed-finding.jsonl"; : > "$RK"
CR_LEDGER="$RK" bash "$LA" finding --branch b --head AH2 --model codex --id codex-6 --severity imp --file f --line 3 --verdict ""
CR_LEDGER="$RK" bash "$LA" amend --branch b --head AH2 --id codex-6 --set head="$GIT_SHORT" --reason "raised against $GIT_SHORT, mis-keyed onto AH2"
CR_LEDGER="$RK" bash "$LA" finding --branch b --head "$GIT_FULL" --model codex --id codex-6 --severity imp --file f --line 3 --verdict agreed 2>/dev/null
check "verdict append at the re-keyed head collides (not a duplicate row)" "$?" "3"
check "re-keyed finding collision writes no duplicate finding row" "$(L="$RK" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs.filter(r=>r.kind==="finding"&&r.finding_id==="codex-6").length)')" "1"

FH="$tmp/foreign-head.jsonl"; : > "$FH"
CR_LEDGER="$FH" bash "$LA" finding --branch b --head AH1 --model codex-adv --id codex-adv-1 --severity imp --file f --line 3 --verdict agreed
CR_LEDGER="$FH" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set head=deadbeef --reason "raised against a public head not in this repo"
check "amend can re-key onto a head this repo cannot resolve" "$?" "0"
CR_LEDGER="$FH" bash "$LA" amend --branch b --head deadbeef --id codex-adv-1 --set severity=sug --reason "follow-up on the foreign-keyed finding"
check "a follow-up amend can still locate it by that literal spelling" "$?" "0"

CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set severity=sug --reason "out of diff, pre-existing, already public"
check "amend exits 0" "$?" "0"
check "amend APPENDS rather than rewriting" "$(wc -l < "$AM" | tr -d ' ')" "2"
check "the original finding line is untouched" "$(L="$AM" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="finding");console.log(o.severity)')" "imp"
check "amend records the target + the set" "$(L="$AM" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="amend");console.log(o.target_head+","+o.finding_id+","+o.set.severity)')" "AH1,codex-adv-1,sug"
check "amend records the reason" "$(L="$AM" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="amend");console.log(o.reason)')" "out of diff, pre-existing, already public"

CB="$tmp/current-branch-repo"; mkdir -p "$CB"
git -C "$CB" init -q
git -C "$CB" -c user.email=t@t.example -c user.name=t commit -q --allow-empty -m init
git -C "$CB" checkout -q -b my-current-branch
CBL="$tmp/current-branch.jsonl"; : > "$CBL"
CR_LEDGER="$CBL" bash "$LA" finding --branch origin-branch --head CBH1 --model m --id find-cb-1 --severity imp --file f --line 3 --verdict agreed
(cd "$CB" && CR_LEDGER="$CBL" bash "$LA" amend --head CBH1 --id find-cb-1 --set severity=sug --reason "no --branch given, a unique match exists and its branch wins")
check "amend without --branch prefers the unique match's branch over the caller's checkout" "$(L="$CBL" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="amend");console.log(o.branch)')" "origin-branch"

NCB="$tmp/no-match-current-branch.jsonl"; : > "$NCB"
(cd "$CB" && CR_LEDGER="$NCB" bash "$LA" amend --head ZZZ1 --id no-such-id --set severity=sug --reason "no match, falls back to caller's checkout") 2>"$tmp/no-match-cb.err"
check "amend with no matching row falls back to caller branch then refuses with no target (not a detached-HEAD refusal)" "$?" "3"
check "the no-target refusal (not detached-HEAD) confirms the caller-branch fallback ran" "$(grep -c 'detached HEAD' "$tmp/no-match-cb.err")" "0"

BR="$tmp/branch-inherit.jsonl"; : > "$BR"
CR_LEDGER="$BR" bash "$LA" finding --branch origin-branch --head BH1 --model m --id find-br-1 --severity imp --file f --line 3 --verdict agreed
CR_LEDGER="$BR" bash "$LA" amend --branch explicit-branch --head BH1 --id find-br-1 --set severity=sug --reason "a mismatched branch" 2>"$tmp/br-mismatch.err"
check "amend with an explicit --branch mismatching the finding's branch refuses" "$?" "3"
check "  ...the refusal names the finding's own branch" "$(grep -c 'origin-branch' "$tmp/br-mismatch.err")" "1"
check "  ...and wrote nothing" "$(wc -l < "$BR" | tr -d ' ')" "1"
CR_LEDGER="$BR" bash "$LA" amend --branch explicit-branch --head BH1 --id find-br-1 --set head=abcdef12 --reason "a mismatched branch re-key" 2>"$tmp/br-mismatch-rekey.err"
check "a mismatched --branch that also re-keys (--set head=) refuses too" "$?" "3"
check "  ...and wrote nothing" "$(wc -l < "$BR" | tr -d ' ')" "1"
(cd "$CB" && CR_LEDGER="$BR" bash "$LA" amend --branch origin-branch --head BH1 --id find-br-1 --set severity=sug --reason "explicit matching branch")
check "amend with an explicit matching --branch succeeds" "$?" "0"
check "  ...and keeps it (never overridden by the checkout)" "$(L="$BR" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="amend");console.log(o.branch)')" "origin-branch"
BRL="$tmp/branch-mismatch-legacy.jsonl"; : > "$BRL"
printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","head":"BLH1","model":"m","finding_id":"find-brl-1","severity":"imp","file":"f","line":3,"verdict":"agreed","artifact":"diff","perspective":"off"}\n' > "$BRL"
CR_LEDGER="$BRL" bash "$LA" amend --branch some-branch --head BLH1 --id find-brl-1 --set severity=sug --reason x 2>"$tmp/brl.err"
check "an explicit --branch on a branch-less legacy finding refuses" "$?" "3"
check "  ...and tells the caller to omit --branch" "$(grep -c 'omit --branch' "$tmp/brl.err")" "1"

DET="$tmp/detached-repo"; mkdir -p "$DET"
git -C "$DET" init -q
git -C "$DET" -c user.email=t@t.example -c user.name=t commit -q --allow-empty -m init
git -C "$DET" checkout -q --detach HEAD
NB="$tmp/no-branch-target.jsonl"; : > "$NB"
CR_LEDGER="$NB" bash "$LA" finding --branch origin-branch --head NBH1 --model m --id find-nb-1 --severity imp --file f --line 3 --verdict agreed
(cd "$DET" && CR_LEDGER="$NB" bash "$LA" amend --head NBH1 --id find-nb-1 --set severity=sug --reason "no --branch, detached HEAD, but a unique match exists")
check "amend on detached HEAD with a unique matching row infers that row's branch" "$?" "0"
check "the inferred branch is the matched row's branch, not empty" "$(L="$NB" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="amend");console.log(o.branch)')" "origin-branch"

NM="$tmp/no-match-detached.jsonl"; : > "$NM"
CR_LEDGER="$NM" bash "$LA" finding --branch origin-branch --head OTHERHEAD --model m --id some-other-id --severity imp --file f --line 3 --verdict agreed
(cd "$DET" && CR_LEDGER="$NM" bash "$LA" amend --head NBH1 --id no-such-finding --set severity=sug --reason x) 2>"$tmp/no-match-detached.err"
check "amend refuses when detached HEAD, no --branch, and no matching row" "$?" "2"
check "amend refusal on a detached HEAD with no match names it" "$(grep -c 'detached HEAD' "$tmp/no-match-detached.err")" "1"
check "amend refusal on a detached HEAD with no match wrote nothing" "$(wc -l < "$NM" | tr -d ' ')" "1"

RKB="$tmp/rekeyed-branch-infer.jsonl"; : > "$RKB"
CR_LEDGER="$RKB" bash "$LA" finding --branch origin-branch --head RKH1 --model m --id find-rk-infer-1 --severity imp --file f --line 3 --verdict agreed
CR_LEDGER="$RKB" bash "$LA" amend --branch origin-branch --head RKH1 --id find-rk-infer-1 --set head=deadbeef --reason "re-key to deadbeef"
(cd "$CB" && CR_LEDGER="$RKB" bash "$LA" amend --head deadbeef --id find-rk-infer-1 --set severity=sug --reason "follow-up on the re-keyed finding, no --branch, from a foreign checkout")
check "follow-up amend on a re-keyed head with no --branch succeeds" "$?" "0"
check "the follow-up amend infers the ORIGINAL owning branch, not the caller's checkout" "$(L="$RKB" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs.filter(r=>r.kind==="amend").pop().branch)')" "origin-branch"

RK2="$tmp/rekeyed-twice.jsonl"; : > "$RK2"
CR_LEDGER="$RK2" bash "$LA" finding --branch branch-p --head RK2A --model m --id find-rk2-1 --severity imp --file f --line 3 --verdict agreed
CR_LEDGER="$RK2" bash "$LA" amend --branch branch-p --head RK2A --id find-rk2-1 --set head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1 --reason "re-key 1"
CR_LEDGER="$RK2" bash "$LA" amend --branch branch-p --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1 --id find-rk2-1 --set head=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb2 --reason "re-key 2"
CR_LEDGER="$RK2" bash "$LA" finding --branch branch-q --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1 --model m --id find-rk2-1 --severity imp --file f --line 3 --verdict agreed
(cd "$CB" && CR_LEDGER="$RK2" bash "$LA" amend --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1 --id find-rk2-1 --set severity=sug --reason "no --branch, foreign checkout") 2>"$tmp/rk2.err"
check "amend on a stale intermediate re-key head does not refuse on the stale candidate" "$?" "0"
check "  ...it resolves to the finding currently at that head" "$(L="$RK2" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs.filter(r=>r.kind==="amend").pop().branch)')" "branch-q"

LGB="$tmp/legacy-branch-infer.jsonl"; : > "$LGB"
printf '{"kind":"finding","ts":"2026-01-01T00:00:00Z","branch":"","head":"LGH1","model":"m","finding_id":"find-legacy-1","severity":"imp","file":"f","line":3,"verdict":"agreed"}\n' > "$LGB"
check "the legacy finding row was written with an empty branch" "$(L="$LGB" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="finding");console.log(JSON.stringify(o.branch))')" '""'
(cd "$CB" && CR_LEDGER="$LGB" bash "$LA" amend --head LGH1 --id find-legacy-1 --set severity=sug --reason "no --branch, caller is on a real branch, only match is branch-less")
check "amending a branch-less legacy match with no --branch succeeds" "$?" "0"
check "the amend is stamped EMPTY, inheriting the finding's own branch scope" "$(L="$LGB" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="amend");console.log(JSON.stringify(o.branch))')" '""'
check "clear-cr-marker sees the amend (executable repro of the round-3 regression)" "$(CB_LGB="$LGB" node -e '
const fs=require("fs");
const SEP=String.fromCharCode(31);
const lines=fs.readFileSync(process.env.CB_LGB,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);
const amendsByKey=new Map();
for(const a of lines){
  if(a.kind!=="amend"||!a.set||typeof a.set!=="object")continue;
  const k=[a.branch||"",a.target_head,a.finding_id,a.artifact||"diff",a.perspective||"off"].join(SEP);
  amendsByKey.set(k,Object.assign({},amendsByKey.get(k)||{},a.set));
}
const amendSetFor=(branch,head,id,artifact,perspective)=>{
  const legacy=amendsByKey.get(["",head,id,artifact,perspective].join(SEP));
  const scoped=amendsByKey.get([branch||"",head,id,artifact,perspective].join(SEP));
  return (legacy||scoped)?Object.assign({},legacy||{},scoped||{}):null;
};
const f=lines.find(r=>r.kind==="finding");
const set=amendSetFor(f.branch||"","LGH1","find-legacy-1","diff","off");
console.log(set?set.severity:"NOT-FOUND");
')" "sug"

CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id no-such-finding --set severity=sug --reason x 2>"$tmp/noop.err"
check "amend with no target exits non-zero" "$?" "3"
check "amend with no target says nothing was amended" "$(grep -c 'nothing amended' "$tmp/noop.err")" "1"
check "amend with no target wrote no line" "$(wc -l < "$AM" | tr -d ' ')" "2"

CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set severity=sug 2>/dev/null
check "amend requires --reason" "$?" "2"
CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --reason x 2>/dev/null
check "amend requires at least one --set" "$?" "2"
CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set model=evil --reason x 2>/dev/null
check "amend refuses to set a non-amendable key" "$?" "2"

XBR="$tmp/cross-branch-amend.jsonl"
CR_LEDGER="$XBR" bash "$LA" finding --branch branch-a --head XH1 --model codex --id codex-9 --severity crit --file f --line 3 --verdict ""
printf '{"kind":"amend","ts":"2020-01-01T00:00:00Z","branch":"branch-b","target_head":"XH1","finding_id":"codex-9","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"branch B own adjudication, must not leak into branch A"}\n' >> "$XBR"
CR_LEDGER="$XBR" bash "$LA" finding --branch branch-a --head XH1 --model codex --id codex-9 --severity crit --file f --line 3 --verdict agreed
check "re-append on branch A ignores branch B's amend and appends a verdict-only amend (not a content-mismatch refusal)" "$?" "0"
check "re-append on branch A wrote a NEW amend row (not a duplicate finding)" "$(L="$XBR" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs.filter(r=>r.kind==="finding").length+","+rs.filter(r=>r.kind==="amend").length)')" "1,2"
check "branch A's new amend is scoped to branch-a, not branch-b" "$(L="$XBR" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");console.log(rs[rs.length-1].branch)')" "branch-a"
check "branch B's amend is untouched and still severity=sug" "$(L="$XBR" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend"&&r.branch==="branch-b");console.log(rs[0].set.severity)')" "sug"

LGB="$tmp/legacy-empty-branch-amend.jsonl"
CR_LEDGER="$LGB" bash "$LA" finding --branch branch-c --head XH2 --model codex --id codex-12 --severity crit --file f --line 3 --verdict ""
printf '{"kind":"amend","ts":"2020-01-01T00:00:00Z","branch":"","target_head":"XH2","finding_id":"codex-12","artifact":"diff","perspective":"off","set":{"severity":"sug"},"reason":"legacy pre-branch amend"}\n' >> "$LGB"
CR_LEDGER="$LGB" bash "$LA" finding --branch branch-c --head XH2 --model codex --id codex-12 --severity sug --file f --line 3 --verdict agreed
check "a legacy empty-branch amend still applies to branch-c (back-compat)" "$?" "0"
check "legacy back-compat: no content-mismatch refusal, appended a verdict-only amend" "$(L="$LGB" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs.filter(r=>r.kind==="finding").length+","+rs.filter(r=>r.kind==="amend").length)')" "1,2"

CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set head="$GIT_SHORT" --reason "raised against $GIT_SHORT, mis-keyed onto the fixing head"
check "amend can re-key the head" "$(L="$AM" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");console.log(rs[rs.length-1].set.head)')" "$GIT_SHORT"

CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set head=HEAD~1 --reason x 2>/dev/null
check "amend rejects a non-sha head (would silently unblock)" "$?" "2"
CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set head=abc123 --reason x 2>/dev/null
check "amend rejects a too-short head" "$?" "2"

SHA256_HEAD="deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
SH="$tmp/sha256-head.jsonl"; : > "$SH"
CR_LEDGER="$SH" bash "$LA" finding --branch b --head AH9 --model codex --id codex-9 --severity imp --file f --line 3 --verdict agreed
CR_LEDGER="$SH" bash "$LA" amend --branch b --head AH9 --id codex-9 --set head="$SHA256_HEAD" --reason x
check "amend accepts a 64-hex (SHA-256-length) head" "$?" "0"
check "amend records the 64-hex head" "$(L="$SH" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");console.log(rs[rs.length-1].set.head)')" "$SHA256_HEAD"
CR_LEDGER="$SH" bash "$LA" amend --branch b --head AH9 --id codex-9 --set head="${SHA256_HEAD}f" --reason x 2>/dev/null
check "amend rejects a 65-char head (too long for either scheme)" "$?" "2"

TXV="$tmp/text-verdict-single.jsonl"; : > "$TXV"
CR_LEDGER="$TXV" bash "$LA" finding --branch b --head "$GIT_FULL" --model coderabbit --id coderabbit-1 --severity crit --file f.txt --line 10 --verdict "" --text "the script's rc is unchecked"
CR_LEDGER="$TXV" bash "$LA" finding --branch b --head "$GIT_FULL" --model coderabbit --id coderabbit-1 --severity crit --file f.txt --line 10 --verdict agreed --reason "fixed literal" 2>"$tmp/txv.err"
check "verdict-only re-append converges despite the producer row carrying text" "$?" "0"
check "  ...via an amend, not a refusal" "$(L="$TXV" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs.filter(r=>r.kind==="finding").length+","+rs.filter(r=>r.kind==="amend").length)')" "1,1"
check "  ...the original text is preserved (producer text wins)" "$(L="$TXV" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs[0].text)')" "the script's rc is unchecked"
check "  ...the amended verdict wins" "$(L="$TXV" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs.find(r=>r.kind==="amend").set.verdict)')" "agreed"

TXB="$tmp/text-verdict-batch.jsonl"; : > "$TXB"
TXBF="$tmp/text-verdict-batch-rows.jsonl"
printf '{"branch":"b","head":"%s","model":"coderabbit","id":"coderabbit-1","severity":"crit","file":"f.txt","line":10,"verdict":"","text":"the script'"'"'s rc is unchecked"}\n' "$GIT_FULL" > "$TXBF"
CR_LEDGER="$TXB" bash "$LA" finding --batch-file "$TXBF"
CR_LEDGER="$TXB" bash "$LA" finding --branch b --head "$GIT_FULL" --model coderabbit --id coderabbit-1 --severity crit --file f.txt --line 10 --verdict agreed 2>"$tmp/txb.err"
check "verdict-only re-append converges after a --batch-file producer write too" "$?" "0"
check "  ...via an amend, not a refusal (batch path)" "$(L="$TXB" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs.filter(r=>r.kind==="finding").length+","+rs.filter(r=>r.kind==="amend").length)')" "1,1"

TXD="$tmp/text-diverge-single.jsonl"; : > "$TXD"
CR_LEDGER="$TXD" bash "$LA" finding --branch b --head "$GIT_FULL" --model coderabbit --id coderabbit-2 --severity crit --file f.txt --line 5 --verdict "" --text "finding A text"
CR_LEDGER="$TXD" bash "$LA" finding --branch b --head "$GIT_FULL" --model coderabbit --id coderabbit-2 --severity crit --file f.txt --line 5 --verdict "" --text "finding B text (different)" 2>"$tmp/txd.err"
check "a second producer write with DIFFERENT text under the same id still refuses" "$?" "3"
check "  ...names the amend fix, not a silent dedupe" "$(grep -c 'ALREADY recorded' "$tmp/txd.err")" "1"
check "  ...only the first write landed (no silent overwrite)" "$(wc -l < "$TXD" | tr -d ' ')" "1"

TXDB="$tmp/text-diverge-batch.jsonl"; : > "$TXDB"
TXDBG1="$tmp/text-diverge-batch-1.jsonl"
TXDBG2="$tmp/text-diverge-batch-2.jsonl"
printf '{"branch":"b","head":"%s","model":"coderabbit","id":"coderabbit-2","severity":"crit","file":"f.txt","line":5,"verdict":"","text":"finding A text"}\n' "$GIT_FULL" > "$TXDBG1"
printf '{"branch":"b","head":"%s","model":"coderabbit","id":"coderabbit-2","severity":"crit","file":"f.txt","line":5,"verdict":"","text":"finding B text (different)"}\n' "$GIT_FULL" > "$TXDBG2"
CR_LEDGER="$TXDB" bash "$LA" finding --batch-file "$TXDBG1"
CR_LEDGER="$TXDB" bash "$LA" finding --batch-file "$TXDBG2" 2>"$tmp/txdb.err"
check "batch mode: a second producer write with DIFFERENT text under the same id still refuses" "$?" "3"
check "  ...only the first write landed (batch path)" "$(wc -l < "$TXDB" | tr -d ' ')" "1"

CR_LEDGER="$AM" bash "$LA" amend --branch b --head "$GIT_SHORT" --id codex-adv-1 --set severity=sug --reason "second amend, aimed at the re-keyed head"
check "amend resolves a finding through a prior re-key" "$?" "0"
check "the follow-up amend still keys on the ORIGINAL head" "$(L="$AM" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");console.log(rs[rs.length-1].target_head)')" "AH1"

CR_LEDGER="$AM" bash "$LA" finding --branch b --head AH3 --model glm --id glm-1 --severity imp --file f --line 1 --verdict deferred --deferred-to ACME-1293 --reason "pre-existing, already public" --fu-class hardening --fu-why no-check
check "finding stores deferred_to" "$(L="$AM" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="AH3");console.log(o.verdict+","+o.deferred_to)')" "deferred,ACME-1293"
CR_LEDGER="$AM" bash "$LA" finding --branch b --head AH4 --model glm --id glm-2 --severity imp --file f --line 1 --verdict deferred --deferred-to "not a ticket" 2>/dev/null
check "a malformed --deferred-to is rejected" "$?" "2"

CR_LEDGER="$AM" bash "$LA" finding --branch b --head AH5 --model glm --id glm-3 --severity imp --file f --line 1 --verdict deferred --deferred-to "HI-1x" --reason r 2>/dev/null
check "ticket key with a trailing non-digit is rejected (glob-vs-regex)" "$?" "2"
CR_LEDGER="$AM" bash "$LA" finding --branch b --head AH5 --model glm --id glm-3 --severity imp --file f --line 1 --verdict deferred --deferred-to "acme-1" --reason r 2>/dev/null
check "lowercase ticket key is rejected" "$?" "2"
CR_LEDGER="$AM" bash "$LA" finding --branch b --head AH6 --model glm --id glm-4 --severity imp --file f --line 1 --verdict deferred --deferred-to "HI-1" --reason r --fu-class hardening --fu-why no-check
check "a minimal well-formed ticket key is accepted" "$?" "0"

CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set severity=suq --reason x 2>/dev/null
check "amend rejects a typo'd severity (would silently unblock)" "$?" "2"
CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set severity=imp --reason x
check "amend accepts a valid severity" "$?" "0"
CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set verdict=disprovd --reason x 2>/dev/null
check "amend rejects a typo'd verdict" "$?" "2"

CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set deferred_to=nope --reason x 2>/dev/null
check "amend --set deferred_to= validates the ticket key too" "$?" "2"

CR_LEDGER="$AM" bash "$LA" amend --branch b --head AH1 --id codex-adv-1 --set reason="out of scope for this branch" --reason "deferring after review"
check "amend can set the finding-level reason" "$?" "0"
check "amend --set reason lands in set, not on the amend reason" "$(L="$AM" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");const r=rs[rs.length-1];console.log(r.set.reason+"|"+r.reason)')" "out of scope for this branch|deferring after review"

FU="$tmp/fu-class.jsonl"
CR_LEDGER="$FU" bash "$LA" finding --branch b --head FU1 --model m --id fu-1 --severity imp --file f --line 1 --verdict deferred --deferred-to ACME-1293 --reason r 2>/dev/null
check "finding --deferred-to without --fu-class is refused" "$?" "2"
check "  ...and nothing was written" "$(if [ -f "$FU" ]; then wc -l <"$FU" | tr -d ' '; else echo 0; fi)" "0"
CR_LEDGER="$FU" bash "$LA" finding --branch b --head FU1 --model m --id fu-1 --severity imp --file f --line 1 --verdict deferred --deferred-to ACME-1293 --reason r --fu-class nonsense 2>/dev/null
check "finding --fu-class outside escape|hardening|polish is refused" "$?" "2"
CR_LEDGER="$FU" bash "$LA" finding --branch b --head FU1 --model m --id fu-1 --severity imp --file f --line 1 --verdict deferred --deferred-to ACME-1293 --reason r --fu-class hardening 2>/dev/null
check "finding hardening deferral without --fu-why is refused" "$?" "2"
check "  ...and nothing was written" "$(if [ -f "$FU" ]; then wc -l <"$FU" | tr -d ' '; else echo 0; fi)" "0"
CR_LEDGER="$FU" bash "$LA" finding --branch b --head FU1 --model m --id fu-1 --severity imp --file f --line 1 --verdict deferred --deferred-to ACME-1293 --reason r --fu-class hardening --fu-why bogus 2>/dev/null
check "finding --fu-why outside the five codes is refused" "$?" "2"
CR_LEDGER="$FU" bash "$LA" finding --branch b --head FU1 --model m --id fu-1 --severity imp --file f --line 1 --verdict deferred --deferred-to ACME-1293 --reason r --fu-class escape --fu-why no-check 2>/dev/null
check "finding --fu-why with a non-hardening class is refused" "$?" "2"
CR_LEDGER="$FU" bash "$LA" finding --branch b --head FU1 --model m --id fu-1 --severity imp --file f --line 1 --verdict deferred --deferred-to ACME-1293 --reason r --fu-class hardening --fu-why no-check
check "finding --deferred-to with a valid --fu-class is accepted" "$?" "0"
check "  ...and stores fu_class" "$(L="$FU" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse)[0];console.log(o.fu_class)')" "hardening"
check "  ...and stores fu_why" "$(L="$FU" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse)[0];console.log(o.fu_why)')" "no-check"
CR_LEDGER="$FU" bash "$LA" finding --branch b --head FU2 --model m --id fu-2 --severity imp --file f --line 1 --verdict agreed
check "control: a non-deferral finding needs no --fu-class" "$?" "0"
CR_LEDGER="$FU" bash "$LA" amend --branch b --head FU2 --id fu-2 --set verdict=deferred --set deferred_to=ACME-1293 --set reason=r --reason x 2>/dev/null
check "amend to a deferral without fu_class is refused" "$?" "2"
CR_LEDGER="$FU" bash "$LA" amend --branch b --head FU2 --id fu-2 --set verdict=deferred --set deferred_to=ACME-1293 --set reason=r --set fu_class=polish --set class=new:fu-test --reason x
check "amend to a deferral with fu_class is accepted" "$?" "0"
check "  ...and the amend carries fu_class" "$(L="$FU" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");console.log(rs[rs.length-1].set.fu_class)')" "polish"
CR_LEDGER="$FU" bash "$LA" amend --branch b --head FU2 --id fu-2 --set fu_class=bogus --reason x 2>/dev/null
check "amend rejects an invalid fu_class" "$?" "2"
FU_N=$(wc -l <"$FU" | tr -d ' ')
CR_LEDGER="$FU" bash "$LA" amend --branch b --head FU2 --id fu-2 --set verdict=deferred --set deferred_to=ACME-1293 --set reason=r --set fu_class=hardening --set class=new:fu-test --reason x 2>/dev/null
check "amend to fu_class=hardening without fu_why is refused" "$?" "2"
check "  ...and nothing was written" "$(wc -l <"$FU" | tr -d ' ')" "$FU_N"
CR_LEDGER="$FU" bash "$LA" amend --branch b --head FU2 --id fu-2 --set fu_why=bogus --set fu_class=hardening --reason x 2>/dev/null
check "amend rejects an fu_why outside the five codes" "$?" "2"
CR_LEDGER="$FU" bash "$LA" amend --branch b --head FU2 --id fu-2 --set verdict=deferred --set deferred_to=ACME-1293 --set reason=r --set fu_class=hardening --set fu_why=silent-rot --set class=new:fu-test --reason x
check "amend to fu_class=hardening with fu_why is accepted" "$?" "0"
check "  ...and the amend carries fu_why" "$(L="$FU" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");console.log(rs[rs.length-1].set.fu_why)')" "silent-rot"
CR_LEDGER="$FU" bash "$LA" amend --branch b --head FU2 --id fu-2 --set reason=updated --reason x
check "control: amending only the reason needs no fu_class" "$?" "0"

CR_LEDGER="$FU" bash "$LA" amend --branch b --head FU2 --id fu-2 --set pre_existing=true --reason x 2>/dev/null
check "amend accepts pre_existing=true" "$?" "0"
check "  ...and stores it as the boolean true" "$(L="$FU" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend");console.log(rs[rs.length-1].set.pre_existing===true)')" "true"
FU_N=$(wc -l <"$FU" | tr -d ' ')
CR_LEDGER="$FU" bash "$LA" amend --branch b --head FU2 --id fu-2 --set pre_existing=false --reason x 2>/dev/null
check "amend rejects pre_existing=false" "$?" "2"
CR_LEDGER="$FU" bash "$LA" amend --branch b --head FU2 --id fu-2 --set pre_existing=yes --reason x 2>/dev/null
check "amend rejects a pre_existing value other than true" "$?" "2"
check "  ...and nothing was written" "$(wc -l <"$FU" | tr -d ' ')" "$FU_N"

AT="$tmp/attempt.jsonl"
CR_LEDGER="$AT" bash "$LA" attempt --branch b --head TH1 --model glm --responding-model glm-5.2 --status timeout --attempt 1 --duration-secs 451 --detail "rc=124"
CR_LEDGER="$AT" bash "$LA" attempt --branch b --head TH1 --model glm --responding-model glm-5.2 --status ok --attempt 2 --duration-secs 12 --detail "rc=0"
check "attempt: two tries at the SAME head+model both land (no avail-style dedup)" \
    "$(grep -c '"kind":"attempt".*"head":"TH1"' "$AT")" "2"
check "attempt: first row carries status=timeout" \
    "$(L="$AT" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="attempt"&&r.head==="TH1");console.log(rs[0].status)')" "timeout"
check "attempt: first row carries the measured duration_secs" \
    "$(L="$AT" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="attempt"&&r.head==="TH1");console.log(rs[0].duration_secs)')" "451"
check "attempt: second row carries attempt=2, status=ok" \
    "$(L="$AT" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="attempt"&&r.head==="TH1");console.log(rs[1].attempt+","+rs[1].status)')" "2,ok"
check "attempt: a repeat of the IDENTICAL first attempt still appends (never deduped)" \
    "$(CR_LEDGER="$AT" bash "$LA" attempt --branch b --head TH1 --model glm --responding-model glm-5.2 --status timeout --attempt 1 --duration-secs 451 --detail "rc=124" >/dev/null 2>&1; grep -c '"kind":"attempt".*"head":"TH1"' "$AT")" "3"
check "attempt: hour_utc is derived from ts (queryable without re-parsing ISO8601 per row)" \
    "$(L="$AT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="attempt"&&r.head==="TH1");console.log(typeof o.hour_utc==="number"&&o.hour_utc>=0&&o.hour_utc<=23)')" "true"

CR_LEDGER="$AT" bash "$LA" attempt --branch b --model glm --status ok >/dev/null 2>&1
check "attempt requires --head" "$?" "2"
CR_LEDGER="$AT" bash "$LA" attempt --branch b --head TH2 --status ok >/dev/null 2>&1
check "attempt requires --model" "$?" "2"

CR_LEDGER="$AT" bash "$LA" attempt --branch b --head TH3 --model glm --status unavailable >/dev/null 2>&1
check "attempt rejects avail's --status vocabulary (ok|timeout|error|skipped only)" "$?" "2"
CR_LEDGER="$AT" bash "$LA" attempt --branch b --head TH3 --model glm --status skipped --detail "rc=5: critic SKIPPED" >/dev/null 2>&1
check "attempt accepts --status skipped" "$?" "0"
check "attempt: a skipped row carries status=skipped and no duration" \
    "$(L="$AT" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="attempt"&&r.head==="TH3"&&r.status==="skipped");console.log(rs.length+","+(rs[0]&&rs[0].duration_secs==null))')" "1,true"
CR_LEDGER="$AT" bash "$LA" attempt --branch b --head TH3 --model glm --status error >/dev/null 2>&1
check "attempt accepts --status error" "$?" "0"

CR_LEDGER="$AT" bash "$LA" attempt --branch b --head TH4 --model glm --status ok --attempt abc >/dev/null 2>&1
check "attempt rejects a non-numeric --attempt" "$?" "2"
CR_LEDGER="$AT" bash "$LA" attempt --branch b --head TH4 --model glm --status ok --duration-secs abc >/dev/null 2>&1
check "attempt rejects a non-numeric --duration-secs" "$?" "2"

DG="$tmp/delegation.jsonl"
CR_LEDGER="$DG" bash "$LA" delegation --branch fix/acme-2335-prcheck-anchor --head cccccccccccccccccccccccccccccccccccccccc --reason "diff touches scripts/cr/ - branch self-review required" --detail "anchor=fake-anchor-dir delegate=fake-delegate-dir"
check "delegation write exits 0" "$?" "0"
check "delegation row shape: kind/branch/head/reason/detail" \
    "$(L="$DG" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="delegation");console.log(o.kind+"|"+o.branch+"|"+o.head+"|"+o.reason+"|"+o.detail)')" \
    "delegation|fix/acme-2335-prcheck-anchor|cccccccccccccccccccccccccccccccccccccccc|diff touches scripts/cr/ - branch self-review required|anchor=fake-anchor-dir delegate=fake-delegate-dir"
check "delegation row has no artifact/perspective keys (not part of the delegation contract)" \
    "$(L="$DG" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="delegation");console.log(("artifact" in o)+","+("perspective" in o))')" \
    "false,false"

CR_LEDGER="$DG" bash "$LA" delegation --branch b --head dddddddddddddddddddddddddddddddddddddddd --reason "diff touches scripts/cr/"
check "delegation without --detail exits 0" "$?" "0"
check "delegation without --detail -> detail key absent" \
    "$(L="$DG" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head==="dddddddddddddddddddddddddddddddddddddddd");console.log("detail" in o)')" \
    "false"

CR_LEDGER="$DG" bash "$LA" delegation --branch b --reason "diff touches scripts/cr/" >/dev/null 2>"$tmp/dg-no-head.err"
check "delegation without --head is refused (exit 2)" "$?" "2"
check "delegation without --head names --head in the refusal" "$(grep -c -- '--head' "$tmp/dg-no-head.err")" "1"
CR_LEDGER="$DG" bash "$LA" delegation --branch b --head eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee >/dev/null 2>"$tmp/dg-no-reason.err"
check "delegation without --reason is refused (exit 2)" "$?" "2"
check "delegation without --reason names --reason in the refusal" "$(grep -c -- '--reason' "$tmp/dg-no-reason.err")" "1"

CR_LEDGER="$DG" bash "$LA" delegation --branch fix/acme-2335-prcheck-anchor --head cccccccccccccccccccccccccccccccccccccccc --reason "diff touches scripts/cr/ - branch self-review required" --detail "anchor=fake-anchor-dir delegate=fake-delegate-dir"
check "delegation identical repeat exits 0 (not a refusal)" "$?" "0"
check "delegation identical repeat still appends a SECOND row (never deduped)" \
    "$(grep -c '"kind":"delegation".*"head":"cccccccccccccccccccccccccccccccccccccccc"' "$DG")" "2"

mk_foreign_repo() {
  local d="$1"; mkdir -p "$d/origin.git" "$d/work"
  git init --bare -q "$d/origin.git"
  git -C "$d/origin.git" symbolic-ref HEAD refs/heads/main
  git clone -q "$d/origin.git" "$d/work"
  git -C "$d/work" config user.name  "himmel-test"
  git -C "$d/work" config user.email "himmel-test@example.invalid"
  ( cd "$d/work" && git commit -q --allow-empty -m init && git push -q origin HEAD:refs/heads/main \
    && git remote set-head origin -a >/dev/null 2>&1 \
    && git checkout -qb feat/x && git commit -q --allow-empty -m change )
  git -C "$d/work" symbolic-ref refs/remotes/origin/HEAD >/dev/null \
    || { echo "fixture: origin/HEAD not established in $d/work" >&2; return 1; }
}

HIMMEL_LEDGER="$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)/cr-critic-scores.jsonl"
BEFORE_HIMMEL_LEDGER_LINES=0
[ -f "$HIMMEL_LEDGER" ] && BEFORE_HIMMEL_LEDGER_LINES=$(wc -l < "$HIMMEL_LEDGER")

FX="$tmp/foreign-repo"
mk_foreign_repo "$FX" || { echo "FAIL - foreign-repo fixture setup"; fails=$((fails+1)); exit 1; }
FX_HEAD="$(git -C "$FX/work" rev-parse HEAD)"
( cd "$FX/work" && bash "$LA" finding --branch feat/x --head "$FX_HEAD" --model m --id fx-1 --severity minor --file f --line 1 --verdict agreed )
check "foreign-repo ledger-append exits 0" "$?" "0"
check "foreign-repo ledger lands under the FIXTURE's own .git" "$([ -f "$FX/work/.git/cr-critic-scores.jsonl" ] && echo yes || echo no)" "yes"
check "foreign-repo ledger row carries the fixture head" \
    "$(node -e 'const o=require("fs").readFileSync(process.argv[1],"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="finding");console.log(o.head)' "$FX/work/.git/cr-critic-scores.jsonl")" "$FX_HEAD"
if [ -f "$HIMMEL_LEDGER" ]; then
    appended_himmel_ledger=$(tail -n "+$((BEFORE_HIMMEL_LEDGER_LINES + 1))" "$HIMMEL_LEDGER" 2>/dev/null || true)
else
    appended_himmel_ledger=""
fi
himmel_ledger_leak=""
case "$appended_himmel_ledger" in *"$FX_HEAD"*) himmel_ledger_leak="$FX_HEAD" ;; esac
check "himmel's OWN ledger is untouched by the foreign-repo append" "${himmel_ledger_leak:-clean}" "clean"

FSH="$tmp/full-sha-heads.jsonl"
: > "$FSH"
for i in $(seq 1 300); do
  h=$(printf '%040d' "$i")
  printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"%s","model":"codex","finding_id":"codex-seed-%d","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n' "$h" "$i"
done >> "$FSH"
NEWHEAD=$(printf '%040d' 999)
_fsh_t0=$(($(date +%s) * 1000))
CR_LEDGER="$FSH" bash "$LA" finding --branch b --head "$NEWHEAD" --model codex --id codex-new --severity imp --file f --line 3 --verdict agreed
_fsh_rc=$?
_fsh_t1=$(($(date +%s) * 1000))
_fsh_ms=$(( _fsh_t1 - _fsh_t0 ))
check "full-SHA-only dedup scan against 300 distinct heads exits 0" "$_fsh_rc" "0"
check "full-SHA-only dedup scan writes the new row" "$(grep -c '"finding_id":"codex-new"' "$FSH")" "1"
[ "$_fsh_ms" -lt 5000 ] && echo "ok - full-SHA-only dedup scan completes in well under 5s (zero git spawns): ${_fsh_ms}ms" \
    || { echo "FAIL - full-SHA-only dedup scan took ${_fsh_ms}ms (>=5000ms - resolveHead may be spawning git again)"; fails=$((fails+1)); }

BHEAD=$(printf '%040d' 12345)
BF="$tmp/batch-basic.jsonl"
BFL="$tmp/batch-basic-ledger.jsonl"; : > "$BFL"
{
  printf '{"branch":"b","head":"%s","model":"codex","id":"b-1","severity":"imp","file":"f","line":1,"verdict":""}\n' "$BHEAD"
  printf '{"branch":"b","head":"%s","model":"glm","id":"b-2","severity":"crit","file":"f","line":2,"verdict":""}\n' "$BHEAD"
  printf '{"branch":"b","head":"%s","model":"codex","id":"b-1","severity":"imp","file":"f","line":1,"verdict":""}\n' "$BHEAD"
} > "$BF"
CR_LEDGER="$BFL" bash "$LA" finding --batch-file "$BF"
check "batch mode exits 0 on all-successful rows" "$?" "0"
check "batch mode writes 2 distinct rows (intra-batch identical dup is a quiet no-op)" "$(wc -l < "$BFL" | tr -d ' ')" "2"

BF2="$tmp/batch-conflict.jsonl"
BFL2="$tmp/batch-conflict-ledger.jsonl"; : > "$BFL2"
{
  printf '{"branch":"b","head":"%s","model":"codex","id":"c-1","severity":"imp","file":"f","line":1,"verdict":""}\n' "$BHEAD"
  printf '{"branch":"b","head":"%s","model":"codex","id":"c-1","severity":"crit","file":"f","line":1,"verdict":""}\n' "$BHEAD"
  printf '{"branch":"b","head":"%s","model":"codex","id":"c-2","severity":"imp","file":"f","line":2,"verdict":""}\n' "$BHEAD"
} > "$BF2"
CR_LEDGER="$BFL2" bash "$LA" finding --batch-file "$BF2" 2>"$tmp/batch-conflict.err"
check "batch mode exits non-zero if ANY row refused" "$?" "3"
check "batch mode still writes the non-conflicting rows" "$(wc -l < "$BFL2" | tr -d ' ')" "2"
check "batch mode names the conflicting row in stderr" "$(grep 'c-1' "$tmp/batch-conflict.err" | grep -vc 'appended finding')" "2"
check "batch mode confirms each written row, not the refused one" "$(grep -c '^ledger-append.sh: appended finding c-[12] at ' "$tmp/batch-conflict.err")" "2"

BF3="$tmp/batch-abbrev.jsonl"
BFL3="$tmp/batch-abbrev-ledger.jsonl"; : > "$BFL3"
printf '{"branch":"b","head":"abc1234","model":"codex","id":"d-1","severity":"imp","file":"f","line":1,"verdict":""}\n' > "$BF3"
CR_LEDGER="$BFL3" bash "$LA" finding --batch-file "$BF3" 2>"$tmp/batch-abbrev.err"
check "batch mode refuses a row with a non-full-SHA head" "$?" "3"
check "batch mode writes nothing for the refused row" "$(wc -l < "$BFL3" | tr -d ' ')" "0"

BF4="$tmp/batch-missing-key.jsonl"
BFL4="$tmp/batch-missing-key-ledger.jsonl"; : > "$BFL4"
printf '{"head":"%s","model":"codex","id":"e-1","severity":"imp","file":"f","line":1,"verdict":""}\n' "$BHEAD" > "$BF4"
CR_LEDGER="$BFL4" bash "$LA" finding --batch-file "$BF4" 2>"$tmp/batch-missing-key.err"
check "batch mode refuses a row missing a required key" "$?" "3"
check "batch mode writes nothing for the key-missing row" "$(wc -l < "$BFL4" | tr -d ' ')" "0"
check "batch mode names the missing key in stderr" "$(grep -c 'branch' "$tmp/batch-missing-key.err")" "1"

BF5="$tmp/batch-empty-values.jsonl"
BFL5="$tmp/batch-empty-values-ledger.jsonl"; : > "$BFL5"
printf '{"branch":"b","head":"%s","model":"codex","id":"e-2","severity":"imp","file":"","line":"","verdict":""}\n' "$BHEAD" > "$BF5"
CR_LEDGER="$BFL5" bash "$LA" finding --batch-file "$BF5" 2>"$tmp/batch-empty-values.err"
check "batch mode accepts a row with present-but-empty file/line/verdict" "$?" "0"
check "batch mode writes the empty-value row" "$(wc -l < "$BFL5" | tr -d ' ')" "1"

BF6="$tmp/batch-empty-branch.jsonl"
BFL6="$tmp/batch-empty-branch-ledger.jsonl"; : > "$BFL6"
printf '{"branch":"","head":"%s","model":"codex","id":"e-3","severity":"imp","file":"f","line":3,"verdict":""}\n' "$BHEAD" > "$BF6"
CR_LEDGER="$BFL6" bash "$LA" finding --batch-file "$BF6" 2>"$tmp/batch-empty-branch.err"
check "batch mode refuses a row with an empty branch" "$?" "3"
check "batch mode writes nothing for the empty-branch row" "$(wc -l < "$BFL6" | tr -d ' ')" "0"
check "batch mode names the empty branch in stderr" "$(grep -c 'empty branch' "$tmp/batch-empty-branch.err")" "1"

CR_LEDGER="$tmp/batch-kind.jsonl" bash "$LA" avail --batch-file "$BF" 2>/dev/null
check "--batch-file on a non-finding kind is rejected" "$?" "2"

BFV="$tmp/batch-verdict.jsonl"
printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"%s","model":"codex","finding_id":"v-1","severity":"imp","file":"f","line":3,"verdict":"","artifact":"diff","perspective":"off"}\n' "$BHEAD" > "$BFV"
BFVB="$tmp/batch-verdict-batch.jsonl"
printf '{"branch":"b","head":"%s","model":"codex","id":"v-1","severity":"imp","file":"f","line":3,"verdict":"agreed"}\n' "$BHEAD" > "$BFVB"
CR_LEDGER="$BFV" bash "$LA" finding --batch-file "$BFVB"
check "batch mode verdict-only re-append exits 0" "$?" "0"
check "batch mode verdict-only re-append writes an amend, not a duplicate finding row" \
    "$(L="$BFV" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs.filter(r=>r.kind==="finding").length+","+rs.filter(r=>r.kind==="amend").length)')" "1,1"

BFT="$tmp/batch-text.jsonl"; : > "$BFT"
BFTF="$tmp/batch-text-rows.jsonl"
LONG_BATCH_TEXT="$(printf 'z%.0s' $(seq 1 600))"
{
  printf '{"branch":"b","head":"%s","model":"codex","id":"bt-1","severity":"imp","file":"f","line":1,"verdict":"","text":"- [bt-1]: batch claim [f:1]"}\n' "$BHEAD"
  printf '{"branch":"b","head":"%s","model":"codex","id":"bt-2","severity":"imp","file":"f","line":2,"verdict":""}\n' "$BHEAD"
  printf '{"branch":"b","head":"%s","model":"codex","id":"bt-3","severity":"imp","file":"f","line":3,"verdict":"","text":"%s"}\n' "$BHEAD" "$LONG_BATCH_TEXT"
  printf '{"branch":"b","head":"%s","model":"codex","id":"bt-4","severity":"imp","file":"f","line":4,"verdict":"","text":"diff leaks aws key AKIAABCDEFGHIJKLMNOP here"}\n' "$BHEAD"  # gitleaks:allow (fake fixture for the scrub test)
  printf '{"branch":"b","head":"%s","model":"codex","id":"bt-5","severity":"imp","file":"f","line":5,"verdict":"","text":"Token:\\napikeyvalue1234567890"}\n' "$BHEAD"  # gitleaks:allow (fake fixture for the scrub test)
  printf '{"branch":"b","head":"%s","model":"codex","id":"bt-6","severity":"imp","file":"f","line":6,"verdict":"","text":"Token:\\rzxywvutsrqponmlkjihg"}\n' "$BHEAD"  # gitleaks:allow (fake fixture for the scrub test)
} > "$BFTF"
CR_LEDGER="$BFT" bash "$LA" finding --batch-file "$BFTF"
check "batch mode exits 0 with mixed text/no-text rows" "$?" "0"
check "batch mode stores text" "$(L="$BFT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.finding_id==="bt-1");console.log(o.text)')" "- [bt-1]: batch claim [f:1]"
check "batch mode: no text key -> absent" "$(L="$BFT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.finding_id==="bt-2");console.log("text" in o)')" "false"
check "batch mode caps text to <=500 chars" "$(L="$BFT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.finding_id==="bt-3");console.log(o.text.length<=500)')" "true"
check "batch mode scrubs a secret in text" "$(L="$BFT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.finding_id==="bt-4");console.log(o.text.includes("AKIAABCDEFGHIJKLMNOP")+","+o.text.includes("[REDACTED]"))')" "false,true"  # gitleaks:allow (fake fixture)
check "batch mode scrubs a token split across an embedded newline" "$(L="$BFT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.finding_id==="bt-5");console.log(o.text.includes("apikeyvalue1234567890")+","+o.text.includes("[REDACTED]"))')" "false,true"  # gitleaks:allow (fake fixture)
check "batch mode scrubs a token split across a lone carriage return" "$(L="$BFT" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.finding_id==="bt-6");console.log(o.text.includes("zxywvutsrqponmlkjihg")+","+o.text.includes("[REDACTED]"))')" "false,true"  # gitleaks:allow (fake fixture)

BFP="$tmp/batch-thread.jsonl"; : > "$BFP"
BFPF="$tmp/batch-thread-rows.jsonl"
printf '{"branch":"b","head":"%s","model":"coderabbit","id":"cr-thread-1","severity":"imp","file":"f","line":1,"verdict":"fixed","pr":4196,"thread_id":"PRRT_x1","source":"cr-thread-recorder"}\n' "$BHEAD" > "$BFPF"
CR_LEDGER="$BFP" bash "$LA" finding --batch-file "$BFPF" 2>/dev/null
check "batch row with pr/thread_id/source exits 0" "$?" "0"
check "batch row keeps pr, thread_id and source" "$(L="$BFP" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.finding_id==="cr-thread-1");console.log(o.pr+","+o.thread_id+","+o.source)')" "4196,PRRT_x1,cr-thread-recorder"
CR_LEDGER="$BFP" bash "$LA" finding --batch-file "$BFPF" 2>/dev/null
check "an identical thread row repeated is a quiet no-op" "$?:$(wc -l < "$BFP" | tr -d ' ')" "0:1"
printf '{"branch":"b","head":"%s","model":"coderabbit","id":"cr-thread-2","severity":"imp","file":"f","line":2,"verdict":""}\n' "$BHEAD" > "$BFPF"
CR_LEDGER="$BFP" bash "$LA" finding --batch-file "$BFPF" 2>/dev/null
check "a batch row without them gets none of the three keys" "$(L="$BFP" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.finding_id==="cr-thread-2");console.log(("pr" in o)+","+("thread_id" in o)+","+("source" in o))')" "false,false,false"

FP_PREFIX="$(printf 'x%.0s' $(seq 1 520))"
FP_TEXT_A="${FP_PREFIX}A [f:11]"
FP_TEXT_B="${FP_PREFIX}B [f:22]"
FPS="$tmp/fingerprint-single.jsonl"
CR_LEDGER="$FPS" bash "$LA" finding --branch b --head FP1 --model critic-a --id fp-1 --severity imp --file f --line 11 --verdict '' --round 4 --text "$FP_TEXT_A"
FPB="$tmp/fingerprint-batch.jsonl"
FPBF="$tmp/fingerprint-batch-rows.jsonl"
FP_TEXT_A="$FP_TEXT_A" FP_TEXT_B="$FP_TEXT_B" BHEAD="$BHEAD" OUT="$FPBF" node -e '
const fs=require("fs"),e=process.env;
const base={branch:"b",head:e.BHEAD,model:"critic-a",severity:"imp",file:"f",verdict:"",round:4};
fs.writeFileSync(e.OUT,[{...base,id:"fp-a",line:11,text:e.FP_TEXT_A},{...base,id:"fp-b",line:22,text:e.FP_TEXT_B}].map(JSON.stringify).join("\n")+"\n");
'
CR_LEDGER="$FPB" bash "$LA" finding --batch-file "$FPBF"
check "fingerprint single/batch parity" "$(A="$FPS" B="$FPB" node -e 'const fs=require("fs");const a=JSON.parse(fs.readFileSync(process.env.A,"utf8"));const b=fs.readFileSync(process.env.B,"utf8").trim().split("\n").map(JSON.parse)[0];console.log(a.fingerprint===b.fingerprint)')" "true"
check "long claims persist the same capped display text" "$(L="$FPB" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").map(JSON.parse);console.log(r[0].text===r[1].text)')" "true"
check "long claim suffix remains fingerprint-significant before truncation" "$(L="$FPB" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").map(JSON.parse);console.log(r[0].fingerprint!==r[1].fingerprint)')" "true"

FPC="$tmp/fingerprint-collision-single.jsonl"
CR_LEDGER="$FPC" bash "$LA" finding --branch b --head FPC1 --model critic-a --id fp-collision --severity imp --file f --line 11 --verdict '' --round 4 --text "$FP_TEXT_A"
CR_LEDGER="$FPC" bash "$LA" finding --branch b --head FPC1 --model critic-a --id fp-collision --severity imp --file f --line 11 --verdict '' --round 5 --text "$FP_TEXT_B" 2>"$tmp/fingerprint-collision-single.err"
check "single same-key long-suffix collision refuses" "$?" "3"
check "single long-suffix refusal preserves the first row" "$(wc -l < "$FPC" | tr -d ' ')" "1"

FPCB="$tmp/fingerprint-collision-batch.jsonl"
FPCBF="$tmp/fingerprint-collision-batch-rows.jsonl"
FPC_HEAD=$(printf '%040d' 56789)
FP_TEXT_A="$FP_TEXT_A" FP_TEXT_B="$FP_TEXT_B" HEAD_="$FPC_HEAD" OUT="$FPCBF" node -e '
const fs=require("fs"),e=process.env;
const base={branch:"b",head:e.HEAD_,model:"critic-a",id:"fp-collision",severity:"imp",file:"f",line:11,verdict:""};
fs.writeFileSync(e.OUT,[{...base,round:4,text:e.FP_TEXT_A},{...base,round:5,text:e.FP_TEXT_B}].map(JSON.stringify).join("\n")+"\n");
'
CR_LEDGER="$FPCB" bash "$LA" finding --batch-file "$FPCBF" 2>"$tmp/fingerprint-collision-batch.err"
check "batch same-key long-suffix collision refuses" "$?" "3"
check "batch long-suffix refusal preserves the first row" "$(wc -l < "$FPCB" | tr -d ' ')" "1"

RSL="$tmp/round-single.jsonl"
CR_LEDGER="$RSL" bash "$LA" finding --branch b --head ROUND1 --model critic-a --id round-1 --severity imp --file f --line 9 --verdict '' --round 4 --text '- [round-1]: stable retry claim [f:9]'
CR_LEDGER="$RSL" bash "$LA" finding --branch b --head ROUND1 --model critic-a --id round-1 --severity imp --file f --line 9 --verdict '' --round 5 --text '- [round-1]: stable retry claim [f:9]' 2>"$tmp/round-single.err"
check "single same-head retry ignores changed round" "$?" "0"
check "single same-head retry preserves first round" "$(L="$RSL" node -e 'const r=JSON.parse(require("fs").readFileSync(process.env.L,"utf8"));console.log(r.round+","+require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").length)')" "4,1"

RBB="$tmp/round-batch-rows.jsonl"
RBL="$tmp/round-batch.jsonl"
RHEAD=$(printf '%040d' 67890)
printf '{"branch":"b","head":"%s","model":"critic-a","id":"round-b","severity":"imp","file":"f","line":9,"verdict":"","round":4,"text":"- [round-b]: stable retry claim [f:9]"}\n' "$RHEAD" > "$RBB"
printf '{"branch":"b","head":"%s","model":"critic-a","id":"round-b","severity":"imp","file":"f","line":9,"verdict":"","round":5,"text":"- [round-b]: stable retry claim [f:9]"}\n' "$RHEAD" >> "$RBB"
CR_LEDGER="$RBL" bash "$LA" finding --batch-file "$RBB" 2>"$tmp/round-batch.err"
check "batch same-head retry ignores changed round" "$?" "0"
check "batch same-head retry preserves first round" "$(L="$RBL" node -e 'const r=JSON.parse(require("fs").readFileSync(process.env.L,"utf8"));console.log(r.round+","+require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").length)')" "4,1"

RVL="$tmp/round-verdict.jsonl"
CR_LEDGER="$RVL" bash "$LA" finding --branch b --head ROUND2 --model critic-a --id round-v --severity imp --file f --line 10 --verdict '' --round 4 --text '- [round-v]: adjudicated retry claim [f:10]'
CR_LEDGER="$RVL" bash "$LA" finding --branch b --head ROUND2 --model critic-a --id round-v --severity imp --file f --line 10 --verdict disproved --round 5 2>"$tmp/round-verdict.err"
check "verdict-only retry may supply a later round" "$?" "0"
check "verdict-only later round appends amend and preserves producer round" "$(L="$RVL" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").map(JSON.parse);console.log(r.filter(x=>x.kind==="finding").length+","+r.filter(x=>x.kind==="amend").length+","+r[0].round)')" "1,1,4"

LEGACY_TEXT='- [legacy-round]: legacy claim [f:12]'
RLG="$tmp/round-legacy.jsonl"
printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"LEGACY1","model":"critic-a","finding_id":"legacy-round","severity":"imp","file":"f","line":12,"verdict":"","artifact":"diff","perspective":"off","text":"%s"}\n' "$LEGACY_TEXT" > "$RLG"
CR_LEDGER="$RLG" bash "$LA" finding --branch b --head LEGACY1 --model critic-a --id legacy-round --severity imp --file f --line 12 --verdict '' --round 6 --text "$LEGACY_TEXT" 2>"$tmp/round-legacy.err"
check "single retry dedups a legacy text row lacking additive fields" "$?" "0"
check "single legacy retry writes no replacement row" "$(wc -l < "$RLG" | tr -d ' ')" "1"

RLGB="$tmp/round-legacy-batch.jsonl"
printf '{"kind":"finding","ts":"2020-01-01T00:00:00Z","branch":"b","head":"%s","model":"critic-a","finding_id":"legacy-batch","severity":"imp","file":"f","line":12,"verdict":"","artifact":"diff","perspective":"off","text":"%s"}\n' "$RHEAD" "$LEGACY_TEXT" > "$RLGB"
RLGBF="$tmp/round-legacy-batch-rows.jsonl"
printf '{"branch":"b","head":"%s","model":"critic-a","id":"legacy-batch","severity":"imp","file":"f","line":12,"verdict":"","round":6,"text":"%s"}\n' "$RHEAD" "$LEGACY_TEXT" > "$RLGBF"
CR_LEDGER="$RLGB" bash "$LA" finding --batch-file "$RLGBF" 2>"$tmp/round-legacy-batch.err"
check "batch retry dedups a legacy text row lacking additive fields" "$?" "0"
check "batch legacy retry writes no replacement row" "$(wc -l < "$RLGB" | tr -d ' ')" "1"

BRVF="$tmp/batch-round-validation-rows.jsonl"
BRVL="$tmp/batch-round-validation.jsonl"
BRV_HEAD=$(printf '%040d' 78901)
# shellcheck disable=SC2016  # JavaScript template literals, not shell expansion.
HEAD_="$BRV_HEAD" OUT="$BRVF" node -e '
const fs=require("fs"),e=process.env;
const base={branch:"b",head:e.HEAD_,model:"critic-a",severity:"imp",file:"f",line:1,verdict:"",text:"- [round-validation]: claim [f:1]"};
const rows=[];
for(const [label,value] of [["zero",0],["negative",-1],["fractional",1.5],["nonnumeric","nope"]]){
  rows.push({...base,id:`round-${label}`,round:value});
  rows.push({...base,id:`disposition-round-${label}`,disposition_round:value});
}
rows.push({...base,id:"round-number",round:2});
rows.push({...base,id:"round-string",round:"3"});
rows.push({...base,id:"disposition-round-number",disposition_round:4});
rows.push({...base,id:"disposition-round-string",disposition_round:"5"});
rows.push({...base,id:"round-absent"});
fs.writeFileSync(e.OUT,rows.map(JSON.stringify).join("\n")+"\n");
'
CR_LEDGER="$BRVL" bash "$LA" finding --batch-file "$BRVF" 2>"$tmp/batch-round-validation.err"
check "batch invalid round metadata yields partial-success rc3" "$?" "3"
check "batch invalid round rows are refused and valid/absent controls append" "$(L="$BRVL" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").filter(Boolean).map(JSON.parse);console.log(r.map(x=>x.finding_id).sort().join(","))')" "disposition-round-number,disposition-round-string,round-absent,round-number,round-string"
check "batch numeric/string round controls normalize to numbers" "$(L="$BRVL" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").filter(Boolean).map(JSON.parse);console.log(r.filter(x=>x.round!==undefined).map(x=>typeof x.round+":"+x.round).sort().join(","))')" "number:2,number:3"
check "batch numeric/string disposition-round controls normalize to numbers" "$(L="$BRVL" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").filter(Boolean).map(JSON.parse);console.log(r.filter(x=>x.disposition_round!==undefined).map(x=>typeof x.disposition_round+":"+x.disposition_round).sort().join(","))')" "number:4,number:5"
check "batch absent round metadata remains absent" "$(L="$BRVL" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").filter(Boolean).map(JSON.parse).find(x=>x.finding_id==="round-absent");console.log(("round" in r)+","+("disposition_round" in r))')" "false,false"

ARL="$tmp/amend-round.jsonl"
AR_HEAD=$(printf '%040d' 90123)
CR_LEDGER="$ARL" bash "$LA" finding --branch b --head "$AR_HEAD" --model critic-a --id amend-round --severity imp --file f --line 20 --verdict '' --round 4 --text '- [amend-round]: adjudication round claim [f:20]'
CR_LEDGER="$ARL" bash "$LA" amend --branch b --head "$AR_HEAD" --id amend-round --set verdict=disproved --disposition-round 5 --reason 'disproved in the r5 pass' 2>"$tmp/amend-round.err"
check "amend accepts an explicit adjudication round" "$?" "0"
CR_LEDGER="$ARL" CR_REVIEW_ROUND=7 bash "$LA" amend --branch b --head "$AR_HEAD" --id amend-round --set verdict=fixed --reason 'repaired during the r7 pass' 2>"$tmp/amend-round-env.err"
check "amend accepts an ambient adjudication round" "$?" "0"
CR_LEDGER="$ARL" CR_REVIEW_ROUND=9 bash "$LA" amend --branch b --head "$AR_HEAD" --id amend-round --set 'reason=bookkeeping only' --reason 'clarify the record' 2>"$tmp/amend-round-book.err"
check "bookkeeping amend still writes" "$?" "0"
check "verdict amends carry their adjudication round; a bookkeeping amend carries none" "$(L="$ARL" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").map(JSON.parse);console.log(r.filter(x=>x.kind==="amend").map(x=>String(x.disposition_round)).join(","))')" "5,7,undefined"
CR_LEDGER="$ARL" CR_REVIEW_ROUND=nope bash "$LA" amend --branch b --head "$AR_HEAD" --id amend-round --set verdict=disproved --reason 'ambient round is unusable' 2>"$tmp/amend-round-bad.err"
check "an unusable ambient round is ignored, not refused" "$?" "0"
check "an unusable ambient round records no adjudication round" "$(L="$ARL" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").map(JSON.parse);const a=r.filter(x=>x.kind==="amend").pop();console.log(String(a.disposition_round))')" "undefined"

SC="$tmp/score.jsonl"
SC_HEAD=$(printf '%040d' 3104)
CR_LEDGER="$SC" bash "$LA" score --branch b --head "$SC_HEAD" --model codex --responding-model gpt-5 --critical 0 --important 0 --suggestions 0 --raw-path /r/a.raw
check "score write exits 0" "$?" "0"
check "score row shape: kind/head/model/counts/raw_path" \
    "$(L="$SC" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="score");console.log([o.kind,o.head,o.model,o.responding_model,o.critical,o.important,o.suggestions,o.raw_path,"dropped" in o].join("|"))')" \
    "score|$SC_HEAD|codex|gpt-5|0|0|0|/r/a.raw|false"
CR_LEDGER="$SC" bash "$LA" score --branch b --head "$SC_HEAD" --model codex --critical 1 --important 0 --suggestions 2 --dropped 3 --raw-path /r/b.raw
check "score is never deduped: a re-run at the same head+model appends its own row" "$(grep -c '"kind":"score"' "$SC")" "2"
check "score --dropped is recorded when given" "$(L="$SC" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="score").pop();console.log(o.dropped+"|"+o.suggestions)')" "3|2"
for _miss in "--head:--model codex --critical 0 --important 0 --suggestions 0 --raw-path /r" "--model:--head $SC_HEAD --critical 0 --important 0 --suggestions 0 --raw-path /r" "--raw-path:--head $SC_HEAD --model codex --critical 0 --important 0 --suggestions 0" "--critical:--head $SC_HEAD --model codex --important 0 --suggestions 0 --raw-path /r"; do
  # shellcheck disable=SC2086  # the arg string is deliberately word-split
  CR_LEDGER="$SC" bash "$LA" score ${_miss#*:} 2>/dev/null
  check "score without ${_miss%%:*} is refused (rc 2)" "$?" "2"
done
CR_LEDGER="$SC" bash "$LA" score --head "$SC_HEAD" --model codex --critical x --important 0 --suggestions 0 --raw-path /r 2>/dev/null
check "score with a non-integer count is refused (rc 2)" "$?" "2"
check "refused score writes nothing" "$(grep -c '"kind":"score"' "$SC")" "2"

CR_LEDGER="$SC" bash "$LA" score --branch b --head "$SC_HEAD" --model codex --effort high --critical 0 --important 0 --suggestions 0 --raw-path /r/c.raw
check "score --effort exits 0" "$?" "0"
check "score --effort is recorded on the row" "$(L="$SC" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="score").pop();console.log(o.effort)')" "high"
check "score without --effort has no effort field" "$(L="$SC" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="score")[0];console.log("effort" in o)')" "false"
CR_LEDGER="$SC" bash "$LA" score --branch b --head "$SC_HEAD" --model codex --effort turbo --critical 0 --important 0 --suggestions 0 --raw-path /r/d.raw 2>/dev/null
check "score with an unknown --effort is refused (rc 2)" "$?" "2"
check "refused --effort writes nothing" "$(grep -c '"kind":"score"' "$SC")" "3"
AE="$tmp/avail-effort.jsonl"
CR_LEDGER="$AE" bash "$LA" avail --branch b --head EH1 --model codex --effort high --status ok
check "avail --effort exits 0" "$?" "0"
check "avail --effort is recorded on the row" "$(L="$AE" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="avail");console.log(o.effort)')" "high"
CR_LEDGER="$AE" bash "$LA" avail --branch b --head EH2 --model codex --status ok
check "avail without --effort exits 0" "$?" "0"
check "avail without --effort has no effort field" "$(L="$AE" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="avail"&&r.head==="EH2");console.log("effort" in o)')" "false"

E2="$tmp/e2big"; mkdir -p "$E2/bin"
HIMMEL_REAL_NODE="$(command -v node)"; export HIMMEL_REAL_NODE
cat > "$E2/bin/node" <<'SHIM'
#!/usr/bin/env bash
_n=0; for _a in "$@"; do _n=$((_n + ${#_a} + 1)); done
if [ "$_n" -gt 32767 ]; then echo "node: Argument list too long" >&2; exit 126; fi
exec "$HIMMEL_REAL_NODE" "$@"
SHIM
chmod +x "$E2/bin/node"
PATH="$E2/bin:$PATH" node -e "$(head -c 40000 /dev/zero | tr '\0' 'x')" 2>/dev/null
check "E2BIG shim control: a >32,767-char argv is refused (rc 126)" "$?" "126"
PATH="$E2/bin:$PATH" node -e 'process.exit(0)'
check "E2BIG shim control: a small argv still reaches the real node" "$?" "0"

E2L="$tmp/e2big-ledger.jsonl"; : > "$E2L"
E2H=$(printf '%040d' 3204)
PATH="$E2/bin:$PATH" CR_LEDGER="$E2L" bash "$LA" finding --branch b --head "$E2H" --model m --id e-1 --severity critical --file f --line 3 --verdict agreed 2>"$tmp/e2big.err"
check "finding write survives the Windows argv cap (rc 0)" "$?" "0"
check "finding write under the argv cap lands its row" "$(grep -c '"finding_id":"e-1"' "$E2L")" "1"
PATH="$E2/bin:$PATH" CR_LEDGER="$E2L" bash "$LA" avail --branch b --head "$E2H" --model m --status ok 2>>"$tmp/e2big.err"
check "avail write under the argv cap lands its row" "$(grep -c '"kind":"avail"' "$E2L")" "1"
E2BF="$tmp/e2big-batch.jsonl"
printf '{"branch":"b","head":"%s","model":"codex","id":"e-b1","severity":"imp","file":"f","line":1,"verdict":""}\n' "$E2H" > "$E2BF"
PATH="$E2/bin:$PATH" CR_LEDGER="$E2L" bash "$LA" finding --batch-file "$E2BF" 2>>"$tmp/e2big.err"
check "batch write under the argv cap lands its row" "$(grep -c '"finding_id":"e-b1"' "$E2L")" "1"
PATH="$E2/bin:$PATH" CR_LEDGER="$E2L" bash "$LA" finding --branch b --head "$E2H" --model m --id e-2 --severity imp --file f --line 4 --verdict agreed < /dev/null 2>>"$tmp/e2big.err"
check "a closed caller stdin does not break the write" "$(grep -c '"finding_id":"e-2"' "$E2L")" "1"
printf 'garbage that must not be run as JS\n' | PATH="$E2/bin:$PATH" CR_LEDGER="$E2L" bash "$LA" finding --branch b --head "$E2H" --model m --id e-3 --severity imp --file f --line 5 --verdict agreed 2>>"$tmp/e2big.err"
check "a piped caller stdin is ignored, not run as the program" "$(grep -c '"finding_id":"e-3"' "$E2L")" "1"
check "no argv-cap error reached the caller" "$(grep -c 'Argument list too long' "$tmp/e2big.err")" "0"

CRL="$tmp/crlf.jsonl"; : > "$CRL"
_c_tok="Zq7Lm3Xv9Pk2Rt5Wy8Bn4Hc6"
_c_tg="AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsawX"
crlf_text(){ L="$CRL" H="$1" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head===process.env.H);console.log(o.text)'; }
crlf_detail(){ L="$CRL" H="$1" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head===process.env.H);console.log(o.detail)'; }
crlf_add(){ CR_LEDGER="$CRL" bash "$LA" finding --branch b --head "$1" --model m --id "c-$1" --severity imp --file f --line 1 --verdict "" --text "$2"; }
crlf_add CR1 "leaked Bearer"$'\r\n'"$_c_tok in diff"
check "argv --text: Bearer<CRLF><tok> is redacted" "$(crlf_text CR1)" "leaked Bearer [REDACTED] in diff"
crlf_add CR2 "leaked Bearer"$'\n'"$_c_tok in diff"
check "argv --text: Bearer<LF><tok> is redacted" "$(crlf_text CR2)" "leaked Bearer [REDACTED] in diff"
crlf_add CR3 "leaked Bearer"$'\r\n\r\n'"$_c_tok in diff"
check "argv --text: Bearer<CRLF CRLF><tok> is redacted" "$(crlf_text CR3)" "leaked Bearer [REDACTED] in diff"
crlf_add CR4 "leaked bearer "$'\r\n'" $_c_tok in diff"
check "argv --text: bearer<sp CRLF sp><tok> is redacted" "$(crlf_text CR4)" "leaked bearer [REDACTED] in diff"
crlf_add CR5 "bot ${_tg_id}"$'\r\n'":"$'\r\n'"${_c_tg} leaked"
check "argv --text: telegram id<CRLF>:<CRLF>secret is redacted" "$(crlf_text CR5)" "bot [REDACTED] leaked"
CR_LEDGER="$CRL" bash "$LA" avail --branch b --head CR6 --model m --status unavailable --reason http-4xx --detail "auth failed Bearer"$'\r\n'"$_c_tok"
check "argv --detail: Bearer<CRLF><tok> is redacted" "$(crlf_detail CR6)" "auth failed Bearer [REDACTED]"
CRBH=$(printf '%040d' 3207); CRBF="$tmp/crlf-batch.jsonl"
CT="$_c_tok" CH="$CRBH" node -e 'const e=process.env;process.stdout.write(JSON.stringify({branch:"b",head:e.CH,model:"codex",id:"cb-1",severity:"imp",file:"f",line:1,verdict:"",text:"leaked Bearer\r\n"+e.CT+" in diff"})+"\n"+JSON.stringify({branch:"b",head:e.CH,model:"codex",id:"cb-2",severity:"imp",file:"f",line:2,verdict:"",text:"leaked Bearer \r\n\r\n "+e.CT+" in diff"})+"\n")' > "$CRBF"
CR_LEDGER="$CRL" bash "$LA" finding --batch-file "$CRBF"
check "batch spec.text: Bearer<CRLF><tok> and Bearer<sp CRLF CRLF sp><tok> are redacted" "$(H="$CRBH" L="$CRL" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.head===process.env.H);console.log(rs.map(r=>r.text).join("|"))')" "leaked Bearer [REDACTED] in diff|leaked Bearer [REDACTED] in diff"
crlf_add CR7 "leaked bearer   $_c_tok in diff"
check "argv --text: bearer<3 spaces, no CR><tok> is redacted (same class: a run of whitespace)" "$(crlf_text CR7)" "leaked bearer [REDACTED] in diff"
crlf_add CN1 "leaked Bearer $_c_tok in diff"
check "control: single-space Bearer<tok> still redacted identically" "$(crlf_text CN1)" "leaked Bearer [REDACTED] in diff"
crlf_add CN2 "a  double  space  claim, Bearer  short"
check "control: no-CR text with double spaces + a too-short Bearer value is byte-identical" "$(crlf_text CN2)" "a  double  space  claim, Bearer  short"
crlf_add CN3 "the Bearer authentication scheme and 1234567890: not a token"
check "control: prose mentioning Bearer / a bare numeric id is byte-identical" "$(crlf_text CN3)" "the Bearer authentication scheme and 1234567890: not a token"
crlf_add CN4 "a"$'\r\n'"b"$'\n\n'"c"
check "control: a plain CRLF/LF run still flattens per character (no re-spacing)" "$(crlf_text CN4)" "a  b  c"

CRDH=$(printf '%040d' 32071); CRDF="$tmp/crlf-batch-detail.jsonl"
CT="$_c_tok" CH="$CRDH" node -e 'const e=process.env;const row=(id,d)=>JSON.stringify({branch:"b",head:e.CH,model:"codex",id,severity:"imp",file:"f",line:1,verdict:"",detail:d})+"\n";process.stdout.write(row("cd-1","auth failed Bearer "+e.CT)+row("cd-2","auth failed Bearer\r\n"+e.CT)+row("cd-3","plain provider error  with two  spaces")+row("cd-4","x".repeat(300))+row("cd-5","line one\nline two"))' > "$CRDF"
CR_LEDGER="$CRL" bash "$LA" finding --batch-file "$CRDF"
crlf_bdetail(){ H="$CRDH" I="$1" L="$CRL" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.head===process.env.H&&r.finding_id===process.env.I);console.log(o.detail)'; }
check "batch spec.detail: Bearer<tok> is redacted" "$(crlf_bdetail cd-1)" "auth failed Bearer [REDACTED]"
check "batch spec.detail: Bearer<CRLF><tok> is redacted" "$(crlf_bdetail cd-2)" "auth failed Bearer [REDACTED]"
check "control: batch spec.detail with no secret is byte-identical" "$(crlf_bdetail cd-3)" "plain provider error  with two  spaces"
check "batch spec.detail is capped at 200 like argv --detail" "$(crlf_bdetail cd-4 | tr -d '\n' | wc -c | tr -d ' ')" "200"
check "batch spec.detail flattens an embedded newline like argv --detail" "$(crlf_bdetail cd-5)" "line one line two"

RSL="$tmp/reason-scrub.jsonl"; : > "$RSL"
RSH=$(printf '%040d' 3209)
rs_field(){ L="$RSL" K="$1" I="$2" F="$3" node -e 'const e=process.env;const rs=require("fs").readFileSync(e.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind===e.K&&(e.I==="-"||r.finding_id===e.I));const r=rs[rs.length-1];const v=e.F.startsWith("set.")?(r.set||{})[e.F.slice(4)]:r[e.F];console.log(v)'; }
CT="$_c_tok" CH="$RSH" node -e 'const e=process.env;const row=(id,x)=>JSON.stringify(Object.assign({branch:"b",head:e.CH,model:"codex",id,severity:"imp",file:"f",line:1,verdict:"deferred",reason_code:"polish"},x))+"\n";process.stdout.write(
  row("rb-1",{reason:"out of diff, tracked Bearer "+e.CT,deferred_to:"ACME-1234"})
 +row("rb-2",{reason:"out of diff Bearer\r\n"+e.CT,deferred_to:"ACME-1234"})
 +row("rb-3",{reason:"ok",deferred_to:"see Bearer "+e.CT})
 +row("rb-4",{reason:"ok",deferred_to:"see Bearer\r\n"+e.CT})
 +row("rb-5",{reason:"a  double  space reason, Bearer  short",deferred_to:"ACME-1234"})
 +row("rb-6",{reason:"line one\nline two",deferred_to:"ACME-1234"})
 +row("rb-7",{reason:"x".repeat(600),deferred_to:"ACME-1234"}))' > "$tmp/reason-batch.jsonl"
CR_LEDGER="$RSL" bash "$LA" finding --batch-file "$tmp/reason-batch.jsonl"
check "batch spec.reason: Bearer<tok> is redacted" "$(rs_field finding rb-1 reason)" "out of diff, tracked Bearer [REDACTED]"
check "batch spec.reason: Bearer<CRLF><tok> is redacted" "$(rs_field finding rb-2 reason)" "out of diff Bearer [REDACTED]"
check "batch spec.deferred_to: Bearer<tok> is redacted" "$(rs_field finding rb-3 deferred_to)" "see Bearer [REDACTED]"
check "batch spec.deferred_to: Bearer<CRLF><tok> is redacted" "$(rs_field finding rb-4 deferred_to)" "see Bearer [REDACTED]"
check "control: batch spec.deferred_to ticket key survives untouched" "$(rs_field finding rb-1 deferred_to)" "ACME-1234"
check "control: batch spec.reason with no secret keeps its double spaces byte-identical" "$(rs_field finding rb-5 reason)" "a  double  space reason, Bearer  short"
check "batch spec.reason flattens an embedded newline like --detail" "$(rs_field finding rb-6 reason)" "line one line two"
check "control: batch spec.reason is NOT capped (a long disposition is kept whole)" "$(rs_field finding rb-7 reason | tr -d '\n' | wc -c | tr -d ' ')" "600"
CR_LEDGER="$RSL" bash "$LA" finding --branch b --head "$RSH" --model m --id ra-1 --severity imp --file f --line 1 --verdict deferred --deferred-to ACME-1234 --reason "tracked Bearer $_c_tok" --fu-class hardening --fu-why no-check
check "argv finding --reason: Bearer<tok> is redacted" "$(rs_field finding ra-1 reason)" "tracked Bearer [REDACTED]"
CR_LEDGER="$RSL" bash "$LA" finding --branch b --head "$RSH" --model m --id ra-2 --severity imp --file f --line 1 --verdict deferred --deferred-to ACME-1234 --reason "tracked Bearer"$'\r\n'"$_c_tok" --fu-class hardening --fu-why no-check
check "argv finding --reason: Bearer<CRLF><tok> is redacted" "$(rs_field finding ra-2 reason)" "tracked Bearer [REDACTED]"
CR_LEDGER="$RSL" bash "$LA" finding --branch b --head "$RSH" --model m --id ra-3 --severity imp --file f --line 1 --verdict deferred --deferred-to ACME-1234 --reason "plain  reason with two  spaces" --fu-class hardening --fu-why no-check
check "control: argv finding --reason with no secret is byte-identical" "$(rs_field finding ra-3 reason)" "plain  reason with two  spaces"
CR_LEDGER="$RSL" bash "$LA" amend --branch b --head "$RSH" --id rb-5 --set severity=sug --reason "why Bearer $_c_tok"
check "argv amend --reason: Bearer<tok> is redacted" "$(rs_field amend rb-5 reason)" "why Bearer [REDACTED]"
CR_LEDGER="$RSL" bash "$LA" amend --branch b --head "$RSH" --id rb-6 --set severity=sug --set reason="set Bearer $_c_tok" --reason "why"
check "argv amend --set reason=: Bearer<tok> is redacted" "$(rs_field amend rb-6 set.reason)" "set Bearer [REDACTED]"
CR_LEDGER="$RSL" bash "$LA" amend --branch b --head "$RSH" --id rb-7 --set severity=sug --set reason="set Bearer"$'\r'"$_c_tok" --reason "why"
check "argv amend --set reason=: Bearer<CR><tok> is redacted" "$(rs_field amend rb-7 set.reason)" "set Bearer [REDACTED]"
CR_LEDGER="$RSL" bash "$LA" amend --branch b --head "$RSH" --id ra-3 --set severity=sug --set reason="plain  set reason" --reason "why"
check "control: argv amend --set reason= with no secret is byte-identical" "$(rs_field amend ra-3 set.reason)" "plain  set reason"
CR_LEDGER="$RSL" bash "$LA" avail --branch b --head "$RSH" --model m --status unavailable --reason "auth Bearer $_c_tok"
check "argv avail --reason: Bearer<tok> is redacted" "$(rs_field avail - reason)" "auth Bearer [REDACTED]"
CR_LEDGER="$RSL" bash "$LA" delegation --branch b --head "$RSH" --reason "handed off Bearer $_c_tok"
check "argv delegation --reason: Bearer<tok> is redacted" "$(rs_field delegation - reason)" "handed off Bearer [REDACTED]"
check "no raw token reached the ledger file at any entry point" "$(grep -c "$_c_tok" "$RSL")" "0"

DB="$tmp/disproval-bar.jsonl"; : > "$DB"
for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  CR_LEDGER="$DB" bash "$LA" finding --branch b --head DBH --model codex --id "codex-$_i" --severity imp --file f --line 3 --verdict ""
done
db_rows() { grep -c '"kind":"amend"' "$DB" | tr -d ' '; }
db_amend() { _n="$1"; _v="$2"; shift 2; CR_LEDGER="$DB" bash "$LA" amend --branch b --head DBH --id "codex-$_n" --set "verdict=$_v" --reason "$*" 2>"$tmp/db.err"; }

db_amend 1 disproved "measured on busybox ash: . probe AAA BBB -> count=2"
check "disproved on an unversioned busybox ash measurement is refused" "$?" "2"
check "the refused disproval wrote NO amend row" "$(db_rows)" "0"
check "the refusal names the missing binary+version" "$(grep -c 'binary and version' "$tmp/db.err")" "1"
db_amend 1 disproved "measured on dash 0.5.13.4-1.1 (pacman): . probe AAA BBB -> count=0"
check "control: the same disproval naming dash 0.5.13.4-1.1 is accepted" "$?" "0"
db_amend 2 disproved "measured on busybox ash 1.36.1: count=2"
check "control: multi-word name 'busybox ash 1.36.1' is ONE versioned name" "$?" "0"
db_amend 3 disproved "adjudicated by /pr-check step 4.5"
check "control: the generic step-4.5 reason (no measurement) is accepted" "$?" "0"
db_amend 4 agreed "measured on busybox ash: count=2"
check "control: the same unversioned text with verdict=agreed is accepted (bar is disproved-only)" "$?" "0"
db_amend 5 disproved "measured on bash 5.3 and busybox ash: count=2"
check "every named shell needs a version: bash 5.3 does not cover a bare busybox ash" "$?" "2"
db_amend 5 disproved "measured on bash under set -u, empty array"
check "a bare 'bash' measurement is refused" "$?" "2"
for _w in "a dashboard" "a hash table" "the crash path" "the flash step" "an ashtray"; do
  db_amend 6 disproved "measured $_w"
  check "control: '$_w' is not a shell name (whole-word match)" "$?" "0"
done
db_amend 7 disproved "verified under sh: count=2"
check "documented limit: bare sh and 'verified' alone are not flagged" "$?" "0"
db_amend 8 disproved "reproduced on git-bash under Windows"
check "git-bash is ONE name: unversioned is refused" "$?" "2"
db_amend 8 disproved "reproduced on git-bash 2.45.1 under Windows"
check "control: git-bash 2.45.1 is accepted" "$?" "0"
db_amend 9 disproved "probed on macOS: date -d rejected"
check "macOS with no version is refused" "$?" "2"
db_amend 9 disproved "probed on macOS 14.5: date -d rejected"
check "control: macOS 14.5 is accepted" "$?" "0"
CR_LEDGER="$DB" bash "$LA" amend --branch b --head DBH --id codex-10 --set verdict=disproved --set reason="measured on busybox ash: count=2" --reason "why" 2>"$tmp/db.err"
check "the evidence in --set reason= is checked too" "$?" "2"
CR_LEDGER="$DB" bash "$LA" amend --branch b --head DBH --id codex-10 --set verdict=disproved --set reason="measured on dash 0.5.13.4-1.1: count=0" --reason "why" 2>"$tmp/db.err"
check "control: --set reason= naming dash 0.5.13.4-1.1 is accepted" "$?" "0"
CR_LEDGER="$DB" bash "$LA" finding --branch b --head DBG1 --model codex --id codex-11 --severity imp --file f --line 3 --verdict disproved --reason "measured on busybox ash: count=2" 2>"$tmp/db.err"
check "finding --verdict disproved with an unversioned shell measurement is refused" "$?" "2"
check "the refused finding wrote no row" "$(grep -c '"head":"DBG1"' "$DB")" "0"
CR_LEDGER="$DB" bash "$LA" finding --branch b --head DBG2 --model codex --id codex-12 --severity imp --file f --line 3 --verdict disproved --reason "measured on dash 0.5.13.4-1.1: count=0" 2>"$tmp/db.err"
check "control: finding --verdict disproved naming dash 0.5.13.4-1.1 is accepted" "$?" "0"
check "the amend rows that were accepted are exactly the 13 controls" "$(db_rows)" "13"

PO="$tmp/disproval-occurrence.jsonl"; : > "$PO"
for _i in 1 2 3 4 5 6; do
  CR_LEDGER="$PO" bash "$LA" finding --branch b --head POH --model codex --id "codex-$_i" --severity imp --file f --line 3 --verdict ""
done
po_rows() { grep -c '"kind":"amend"' "$PO" | tr -d ' '; }
po_amend() { _n="$1"; shift; CR_LEDGER="$PO" bash "$LA" amend --branch b --head POH --id "codex-$_n" --set verdict=disproved --reason "$*" 2>"$tmp/po.err"; }
po_amend 1 "measured on bash 5.3 locally; reproduced on bash remotely"
check "per occurrence: a second, unversioned 'bash' is refused although the first carries 5.3" "$?" "2"
check "per-occurrence refusal wrote no row" "$(po_rows)" "0"
check "per-occurrence refusal names bash" "$(grep -c 'no version given for: bash' "$tmp/po.err")" "1"
po_amend 1 "measured on dash 0.5.13 and bash"
check "per occurrence: a bare name at the end of a list is refused" "$?" "2"
po_amend 1 "measured on busybox ash 1.36.1; ash was also probed"
check "per occurrence: a bare 'ash' after 'busybox ash 1.36.1' is refused" "$?" "2"
po_amend 1 "measured on dash 0.5.13 and bash 5.3.15"
check "control: every occurrence versioned is accepted" "$?" "0"
po_amend 2 "measured on bash 5.3, then bash 5.3 again"
check "control: the same versioned name twice is accepted" "$?" "0"
po_amend 3 "tested on busybox ash 1.36.1 (busybox ash 1.36.1 build 2)"
check "control: a multi-word name versioned twice is accepted" "$?" "0"

PB="$tmp/disproval-batch.jsonl"; : > "$PB"
PBH=$(printf 'b%.0s' $(seq 1 40))
PBF="$tmp/disproval-batch-spec.jsonl"
_pb_row() { local _rc=""; [ "$2" != disproved ] || _rc=',"reason_code":"wrong"'
  printf '{"id":"%s","head":"%s","branch":"b","model":"codex","severity":"imp","file":"f","line":3,"verdict":"%s","reason":"%s"%s}\n' "$1" "$PBH" "$2" "$3" "$_rc"; }
{ _pb_row bat-1 disproved "measured on busybox ash: count=2"
  _pb_row bat-2 disproved "measured on dash 0.5.13.4-1.1: count=0"
  _pb_row bat-3 agreed "measured on busybox ash: count=2"
  _pb_row bat-4 disproved "measured on bash 5.3 locally; reproduced on bash remotely"
  _pb_row bat-5 disproved "adjudicated by /pr-check step 4.5"; } > "$PBF"
CR_LEDGER="$PB" bash "$LA" finding --batch-file "$PBF" 2>"$tmp/pb.err"
check "batch: a refused disproved row makes the batch exit 3" "$?" "3"
check "batch: the unversioned busybox ash disproval is not written" "$(grep -c '"finding_id":"bat-1"' "$PB")" "0"
check "batch: the per-occurrence violation is not written" "$(grep -c '"finding_id":"bat-4"' "$PB")" "0"
check "batch: both refusals name the missing version" "$(grep -c 'binary and version' "$tmp/pb.err")" "2"
check "batch: control - the versioned dash disproval is written" "$(grep -c '"finding_id":"bat-2"' "$PB")" "1"
check "batch: control - an agreed row with the same text is written" "$(grep -c '"finding_id":"bat-3"' "$PB")" "1"
check "batch: control - the generic (no measurement) disproval is written" "$(grep -c '"finding_id":"bat-5"' "$PB")" "1"

PA="$tmp/disproval-claim.jsonl"; : > "$PA"
for _n in 1 2; do
  CR_LEDGER="$PA" bash "$LA" finding --branch b --head PAH --model codex --id "codex-$_n" --severity imp --file f --line 3 --verdict "" --text "dash drops operands passed to the dot builtin"
done
CR_LEDGER="$PA" bash "$LA" finding --branch b --head PAH --model codex --id codex-3 --severity imp --file f --line 3 --verdict "" --text "the loop never terminates on an empty list"
CR_LEDGER="$PA" bash "$LA" finding --branch b --head PAH --model codex --id codex-4 --severity imp --file f --line 3 --verdict "" --text "dash and bash both drop them"
pa_rows() { grep -c '"kind":"amend"' "$PA" | tr -d ' '; }
CR_LEDGER="$PA" bash "$LA" amend --branch b --head PAH --id codex-1 --set verdict=disproved --reason "adjudicated by /pr-check step 4.5" 2>"$tmp/pa.err"
check "amend disproved on a finding that names dash, generic reason: refused" "$?" "2"
check "the refusal names the shell the finding names" "$(grep -c 'names dash' "$tmp/pa.err")" "1"
check "the refusal tells the caller the exact --set reason= form" "$(grep -c "set 'reason=" "$tmp/pa.err")" "1"
check "the refused amend wrote no row" "$(pa_rows)" "0"
CR_LEDGER="$PA" bash "$LA" amend --branch b --head PAH --id codex-1 --set verdict=disproved --reason "measured on busybox ash 1.36.1: count=2" 2>"$tmp/pa.err"
check "evidence naming a DIFFERENT shell than the finding (busybox ash for dash): refused" "$?" "2"
CR_LEDGER="$PA" bash "$LA" amend --branch b --head PAH --id codex-1 --set verdict=disproved --set reason="measured on dash 0.5.13.4-1.1: count=0" --reason "adjudicated by /pr-check step 4.5" 2>"$tmp/pa.err"
check "control: --set reason= naming dash with a version is accepted" "$?" "0"
CR_LEDGER="$PA" bash "$LA" amend --branch b --head PAH --id codex-2 --set verdict=disproved --reason "dash 0.5.13.4-1.1: count=0" 2>"$tmp/pa.err"
check "control: --reason naming dash with a version is accepted" "$?" "0"
CR_LEDGER="$PA" bash "$LA" amend --branch b --head PAH --id codex-3 --set verdict=disproved --reason "adjudicated by /pr-check step 4.5" 2>"$tmp/pa.err"
check "control: a finding that names no shell keeps the generic reason path" "$?" "0"
CR_LEDGER="$PA" bash "$LA" amend --branch b --head PAH --id codex-4 --set verdict=disproved --reason "dash 0.5.13.4-1.1: count=0" 2>"$tmp/pa.err"
check "every shell the finding names needs a version in the evidence (dash + bash, only dash given)" "$?" "2"
CR_LEDGER="$PA" bash "$LA" amend --branch b --head PAH --id codex-4 --set verdict=agreed --reason "adjudicated by /pr-check step 4.5" 2>"$tmp/pa.err"
check "control: agreed on a finding that names a shell keeps the generic reason" "$?" "0"

PV="$tmp/disproval-version.jsonl"; : > "$PV"
pv_finding() { CR_LEDGER="$PV" bash "$LA" finding --branch b --head PVH --model codex --id "codex-$1" --severity imp --file f --line 3 --verdict "" --text "$2"; }
pv_amend() { _n="$1"; shift; CR_LEDGER="$PV" bash "$LA" amend --branch b --head PVH --id "codex-$_n" --set verdict=disproved --reason "$*" 2>"$tmp/pv.err"; }
pv_rows() { grep -c '"kind":"amend"' "$PV" | tr -d ' '; }
pv_finding 1 "bash 3.2 drops operands passed to the dot builtin"
pv_finding 2 "bash 3.2 drops operands passed to the dot builtin"
pv_finding 3 "bash 3.2 drops operands passed to the dot builtin"
pv_finding 4 "bash 3 drops operands passed to the dot builtin"
pv_finding 5 "bash drops operands passed to the dot builtin"
pv_finding 6 "bash 3.2 and bash 5.3 both drop operands"
pv_finding 7 "dash 0.5.13 drops operands passed to the dot builtin"
pv_finding 8 "bash 3.2 drops operands passed to the dot builtin"
pv_amend 1 "measured on bash 5.3.15: count=0"
check "version: finding names bash 3.2, evidence measured on bash 5.3.15: refused" "$?" "2"
check "version: the refusal names the version the finding carries" "$(grep -c 'bash 3.2' "$tmp/pv.err")" "1"
check "version: the refusal tells the caller the version-irrelevant escape" "$(grep -c 'version-irrelevant:' "$tmp/pv.err")" "1"
check "version: the refused amend wrote no row" "$(pv_rows)" "0"
pv_amend 2 "measured on bash 3.2.57: count=0"
check "version: control - bash 3.2 finding vs bash 3.2.57 evidence is accepted" "$?" "0"
pv_amend 3 "measured on bash 5.3.15: count=0; version-irrelevant: the dot builtin parses operands the same since 2.0"
check "version: control - bash 5.3 evidence + an explicit version-irrelevant reason is accepted" "$?" "0"
pv_amend 8 "measured on bash 5.3.15: count=0; version-irrelevant:"
check "version: an empty version-irrelevant: does not waive the cover" "$?" "2"
pv_amend 4 "measured on bash 5.3.15: count=0"
check "version: a finding naming only a major (bash 3) is not covered by bash 5.3" "$?" "2"
pv_amend 4 "measured on bash 3.2.57: count=0"
check "version: control - a major-only finding (bash 3) is covered by any 3.x" "$?" "0"
pv_amend 5 "measured on bash 5.3.15: count=0"
check "version: control - a finding naming no version keeps today's name-only rule" "$?" "0"
pv_amend 6 "measured on bash 5.3.15: count=0"
check "version: a finding naming two versions of a shell needs both covered" "$?" "2"
pv_amend 6 "measured on bash 3.2.57 and bash 5.3.15: count=0"
check "version: control - both named versions covered is accepted" "$?" "0"
pv_amend 7 "measured on dash 0.5.13.4-1.1: count=0"
check "version: control - dash 0.5.13 finding vs dash 0.5.13.4-1.1 evidence (same major.minor) is accepted" "$?" "0"

VB="$tmp/verdict-branch.jsonl"; : > "$VB"
CR_LEDGER="$VB" bash "$LA" finding --branch b --head VB1 --model m --id vb-1 --severity major --file f --line 1 --verdict Agreed 2>/dev/null
check "finding --verdict Agreed (not lowercase) is refused" "$?" "2"
CR_LEDGER="$VB" bash "$LA" finding --branch b --head VB1 --model m --id vb-2 --severity major --file f --line 1 --verdict bogus 2>/dev/null
check "finding --verdict outside the set is refused" "$?" "2"
check "the refused verdict rows wrote nothing" "$(grep -c '"head":"VB1"' "$VB")" "0"
VR="$tmp/vb-repo"; git init -q -b feat/vb "$VR"; git -C "$VR" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
(cd "$VR" && CR_LEDGER="$VB" bash "$LA" finding --head VB2 --model m --id vb-3 --severity major --file f --line 1 --verdict agreed)
check "finding with no --branch is stamped with the current branch" "$(L="$VB" node -e 'const o=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.finding_id==="vb-3");console.log(o&&o.branch)')" "feat/vb"
git -C "$VR" checkout -q --detach
(cd "$VR" && CR_LEDGER="$VB" bash "$LA" finding --head VB3 --model m --id vb-4 --severity major --file f --line 1 --verdict agreed 2>/dev/null)
check "finding with no --branch on a detached HEAD is refused" "$?" "2"
check "the refused empty-branch row wrote nothing" "$(grep -c '"head":"VB3"' "$VB")" "0"
CR_LEDGER="$VB" bash "$LA" finding --branch b --head VB4 --model m --id vb-5 --severity major --file f --line 1
check "control: finding with no --verdict (unadjudicated) is accepted" "$?" "0"

CF="$tmp/confirm.jsonl"
CR_LEDGER="$CF" bash "$LA" finding --branch b --head CFX1 --model m --id cf-1 --severity imp --file f --line 1 --verdict agreed 2>"$tmp/cf1.err"
check "a fresh finding prints its confirmation line" "$(cat "$tmp/cf1.err")" 'ledger-append.sh: appended finding cf-1 at CFX1 -> {"verdict":"agreed"}'
CR_LEDGER="$CF" bash "$LA" finding --branch b --head CFX1 --model m --id cf-1 --severity imp --file f --line 1 --verdict agreed 2>"$tmp/cf2.err"
check "an identical repeat prints no confirmation" "$(grep -c 'appended finding' "$tmp/cf2.err")" "0"
CR_LEDGER="$CF" bash "$LA" finding --branch b --head CFX1 --model m --id cf-1 --severity crit --file f --line 1 --verdict agreed 2>"$tmp/cf3.err"
check "a refused conflicting rewrite prints no confirmation" "$(grep -c 'appended finding' "$tmp/cf3.err")" "0"
CFB="$tmp/confirm-batch.jsonl"; : > "$CFB"
CFR="$tmp/confirm-batch-rows.jsonl"
printf '%s\n' '{"id":"cb-1","head":"0123456789abcdef0123456789abcdef01234567","branch":"b","model":"m","severity":"imp","file":"f","line":1,"verdict":""}' > "$CFR"
CR_LEDGER="$CFB" bash "$LA" finding --batch-file "$CFR" 2>"$tmp/cb1.err"
check "a fresh batch row prints its confirmation line" "$(cat "$tmp/cb1.err")" "ledger-append.sh: appended finding cb-1 at 01234567"
CR_LEDGER="$CFB" bash "$LA" finding --batch-file "$CFR" 2>"$tmp/cb2.err"
check "a repeated batch row prints no confirmation" "$(grep -c 'appended finding' "$tmp/cb2.err")" "0"

KFJ="$tmp/kf-class.json"
printf '%s\n' '{"classes":[{"id":"hook-fail-direction","globs":["scripts/hooks/*.sh"],"match":"fail-open|fail-closed"}]}' > "$KFJ"
CLS="$tmp/class.jsonl"; : > "$CLS"
cls_of() { L="$CLS" FID="$1" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).filter(r=>r.kind==="amend"&&r.finding_id===process.env.FID);console.log(rs.map(r=>r.set.class||"none").join(","))'; }
CR_LEDGER="$CLS" bash "$LA" finding --branch b --head CL1 --model m --id cl-hit --severity imp --file scripts/hooks/x.sh --line 1 --text 'this hook is fail-open on a parse error'
CR_LEDGER="$CLS" bash "$LA" finding --branch b --head CL1 --model m --id cl-miss --severity imp --file scripts/other.sh --line 1 --text 'unrelated claim'
CR_LEDGER="$CLS" bash "$LA" finding --branch b --head CL1 --model m --id cl-own --severity imp --file scripts/other.sh --line 1 --text 'unrelated claim two'
CR_LEDGER="$CLS" bash "$LA" finding --branch b --head CL1 --model m --id cl-ok --severity imp --file scripts/other.sh --line 1 --text 'unrelated claim three'
KNOWN_FINDINGS_FILE="$KFJ" CR_LEDGER="$CLS" bash "$LA" amend --head CL1 --id cl-hit --set verdict=deferred --set deferred_to=ACME-1 --set fu_class=hardening --set fu_why=no-check --reason 'tracked' 2>/dev/null
check "a deferred amend is auto-attributed to the matching class" "$(cls_of cl-hit)" "hook-fail-direction"
KNOWN_FINDINGS_FILE="$KFJ" CR_LEDGER="$CLS" bash "$LA" amend --head CL1 --id cl-miss --set verdict=fixed --reason 'fixed in follow-up' 2>/dev/null
check "a fixed amend with no matching class is recorded as unattributed" "$(cls_of cl-miss)" "unattributed"
KNOWN_FINDINGS_FILE="$KFJ" CR_LEDGER="$CLS" bash "$LA" amend --head CL1 --id cl-own --set verdict=fixed --set class=new:quote-split --reason 'fixed in follow-up' 2>/dev/null
check "a supplied class=new:<slug> is kept" "$(cls_of cl-own)" "new:quote-split"
KNOWN_FINDINGS_FILE="$KFJ" CR_LEDGER="$CLS" bash "$LA" amend --head CL1 --id cl-ok --set verdict=fixed --set 'class=Bad Class' --reason 'fixed in follow-up' 2>/dev/null
check "a malformed class= is refused" "$?" "2"
CR_LEDGER="$CLS" bash "$LA" finding --branch b --head CL1 --model m --id cl-def --severity imp --file scripts/other.sh --line 1 --text 'unrelated claim four'
KNOWN_FINDINGS_FILE="$KFJ" CR_LEDGER="$CLS" bash "$LA" amend --head CL1 --id cl-def --set verdict=deferred --set deferred_to=ACME-1 --set fu_class=hardening --set fu_why=no-check --reason 'tracked' 2>"$tmp/cld.err"
check "an unattributed deferred amend with no class= is refused" "$?" "2"
check "the refusal names --set class=" "$(grep -c -e '--set class=' "$tmp/cld.err")" "1"
check "the refused deferral wrote no amend" "$(cls_of cl-def)" ""
KNOWN_FINDINGS_FILE="$KFJ" CR_LEDGER="$CLS" bash "$LA" amend --head CL1 --id cl-def --set verdict=deferred --set deferred_to=ACME-1 --set fu_class=hardening --set fu_why=no-check --set class=new:late-bind --reason 'tracked' 2>/dev/null
check "an unattributed deferral with --set class=new:<slug> is accepted" "$?" "0"
check "...and carries the supplied class" "$(cls_of cl-def)" "new:late-bind"
CR_LEDGER="$CLS" bash "$LA" preflight --branch b --head CL1 --hit hook-fail-direction=fixed --hit exit-contract-drift=waived:false-positive-out-of-scope --hit docs-flag-drift=checked --duration-secs 3 2>/dev/null
check "the three-hit preflight write exits 0" "$?" "0"
check "a preflight row records per-hit state and counts" "$(L="$CLS" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse).find(r=>r.kind==="preflight");console.log([r.hits.map(h=>h.class+":"+h.state).join("|"),r.hit_n,r.fixed,r.waived,r.checked,r.duration_secs,r.hits[1].ref].join(","))')" "hook-fail-direction:fixed|exit-contract-drift:waived|docs-flag-drift:checked,3,1,1,1,3,false-positive-out-of-scope"
CR_LEDGER="$CLS" bash "$LA" preflight --branch b --head CL1 --hit exit-contract-drift=waived 2>/dev/null
check "a waived hit with no reason is refused" "$?" "2"
CR_LEDGER="$tmp/dup.jsonl" bash "$LA" preflight --branch b --head CL1 --hit docs-flag-drift=fixed --hit docs-flag-drift=checked 2>/dev/null
check "a class given twice in one preflight is refused" "$?" "2"
check "a refused duplicate-class preflight writes no row" "$(test -s "$tmp/dup.jsonl" && echo wrote || echo none)" "none"
CR_LEDGER="$tmp/frac.jsonl" bash "$LA" preflight --branch b --head CL2 --duration-secs 0.1 >/dev/null 2>&1
check "a preflight accepts the scanner fractional seconds" "$?" "0"
CR_LEDGER="$CLS" bash "$LA" preflight --branch b --head CL1 --hit exit-contract-drift=open 2>/dev/null
check "an unknown hit state is refused" "$?" "2"

BLS="$tmp/blast.jsonl"; : > "$BLS"
blast_rows() { L="$BLS" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).filter(Boolean).map(JSON.parse).filter(r=>r.kind==="blast");console.log(rs.map(r=>[r.branch,r.head,r.status,r.duration_secs,r.reason||""].join(",")).join("|"))'; }
CR_LEDGER="$BLS" bash "$LA" blast --branch b --head BL1 --duration-secs 90 2>/dev/null
check "a blast row write exits 0" "$?" "0"
CR_LEDGER="$BLS" bash "$LA" blast --branch b --head BL1 --status off --reason 'rename only, no behaviour change' 2>/dev/null
check "an off row with a reason exits 0" "$?" "0"
check "blast rows default to ran, keep the duration and the off reason, and are never deduped" "$(blast_rows)" "b,BL1,ran,90,|b,BL1,off,,rename only, no behaviour change"
CR_LEDGER="$tmp/blast-noreason.jsonl" bash "$LA" blast --branch b --head BL1 --status off 2>/dev/null
check "an off row with no --reason is refused" "$?" "2"
check "a refused off row writes nothing" "$(test -s "$tmp/blast-noreason.jsonl" && echo wrote || echo none)" "none"
CR_LEDGER="$tmp/blast-blankreason.jsonl" bash "$LA" blast --branch b --head BL1 --status off --reason ' ' 2>/dev/null
check "an off row whose reason is only whitespace is refused" "$?" "2"
CR_LEDGER="$tmp/blast-bad.jsonl" bash "$LA" blast --branch b --head BL1 --status skipped 2>/dev/null
check "a status other than ran|off is refused" "$?" "2"
CR_LEDGER="$tmp/blast-nohead.jsonl" bash "$LA" blast --branch b 2>/dev/null
check "a blast row with no --head is refused" "$?" "2"

CMS="$tmp/comments.jsonl"; : > "$CMS"
comments_rows() { L="$CMS" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).filter(Boolean).map(JSON.parse).filter(r=>r.kind==="comments");console.log(rs.map(r=>[r.branch,r.head,r.status,r.count===undefined?"":r.count,r.reason||""].join(",")).join("|"))'; }
CR_LEDGER="$CMS" bash "$LA" comments --branch b --head CM1 --count 3 --status ok 2>/dev/null
check "comments: an ok row with a count exits 0" "$?" "0"
CR_LEDGER="$CMS" bash "$LA" comments --branch b --head CM2 --status off --reason codex-lane 2>/dev/null
check "comments: an off row with reason codex-lane exits 0" "$?" "0"
CR_LEDGER="$CMS" bash "$LA" comments --branch b --head CM3 --status off --reason agent-not-loaded 2>/dev/null
check "comments: an off row with reason agent-not-loaded exits 0" "$?" "0"
check "comments: rows keep branch, head, status, count and reason, and are never deduped" "$(comments_rows)" "b,CM1,ok,3,|b,CM2,off,,codex-lane|b,CM3,off,,agent-not-loaded"
CR_LEDGER="$tmp/comments-badreason.jsonl" bash "$LA" comments --branch b --head CM4 --status off --reason because 2>/dev/null
check "comments: an off row with any other reason is refused" "$?" "2"
check "comments: a refused off row writes nothing" "$(test -s "$tmp/comments-badreason.jsonl" && echo wrote || echo none)" "none"
CR_LEDGER="$tmp/comments-noreason.jsonl" bash "$LA" comments --branch b --head CM4 --status off 2>/dev/null
check "comments: an off row with no reason is refused" "$?" "2"
CR_LEDGER="$tmp/comments-badstatus.jsonl" bash "$LA" comments --branch b --head CM4 --status ran --count 1 2>/dev/null
check "comments: a status other than ok|off is refused" "$?" "2"
CR_LEDGER="$tmp/comments-nostatus.jsonl" bash "$LA" comments --branch b --head CM4 --count 1 2>/dev/null
check "comments: a row with no status is refused" "$?" "2"
CR_LEDGER="$tmp/comments-nocount.jsonl" bash "$LA" comments --branch b --head CM4 --status ok 2>/dev/null
check "comments: an ok row with no count is refused" "$?" "2"
CR_LEDGER="$tmp/comments-badcount.jsonl" bash "$LA" comments --branch b --head CM4 --status ok --count many 2>/dev/null
check "comments: an ok row with a non-integer count is refused" "$?" "2"
CR_LEDGER="$tmp/comments-nohead.jsonl" bash "$LA" comments --branch b --status ok --count 1 2>/dev/null
check "comments: a row with no --head is refused" "$?" "2"

DGL="$tmp/dg.jsonl"; : > "$DGL"
DGH=9d87a2790a6b7d12146a113a17ad8a612446fba1
dg_rows() { L="$DGL" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).filter(Boolean).map(JSON.parse).filter(r=>r.kind==="dependabot-go");console.log(rs.map(r=>[r.branch,r.head,r.status,r.source,r.pr].join(",")).join("|"))'; }
CR_LEDGER="$DGL" bash "$LA" dependabot-go --branch dependabot/pip/x --head "$DGH" --source judge:j1 --pr 3861 2>/dev/null
check "dependabot-go: a row write exits 0" "$?" "0"
check "dependabot-go: the row carries branch, head, ok, source and pr" "$(dg_rows)" "dependabot/pip/x,$DGH,ok,judge:j1,3861"
CR_LEDGER="$DGL" bash "$LA" dependabot-go --branch dependabot/pip/x --head "$DGH" --source judge:j1 --pr 3861 2>/dev/null
check "dependabot-go: a repeat of the same row is a no-op" "$(dg_rows)" "dependabot/pip/x,$DGH,ok,judge:j1,3861"
printf '{"kind":"judge-go","ts":"t","branch":"other","head":"%s","status":"ok","source":"judge:j1","pr":3862}\n' "$DGH" >> "$DGL"
CR_LEDGER="$DGL" bash "$LA" dependabot-go --branch other --head "$DGH" --source judge:j1 --pr 3862 2>/dev/null
check "dependabot-go: a row of another kind at that head does not suppress it" "$(dg_rows)" "dependabot/pip/x,$DGH,ok,judge:j1,3861|other,$DGH,ok,judge:j1,3862"
for bad in "--head abc123 --source judge:j1 --pr 3861" "--head 9D87A2790A6B7D12146A113A17AD8A612446FBA1 --source judge:j1 --pr 3861" "--head $DGH --source j1 --pr 3861" "--head $DGH --source judge:j1 --pr 0" "--head $DGH --source judge:j1" "--source judge:j1 --pr 3861"; do
  # shellcheck disable=SC2086  # the word split of $bad into flags is the point
  CR_LEDGER="$tmp/dg-bad.jsonl" bash "$LA" dependabot-go --branch b $bad 2>/dev/null
  check "dependabot-go: [$bad] is refused" "$?" "2"
done
check "dependabot-go: a refused row writes nothing" "$(test -s "$tmp/dg-bad.jsonl" && echo wrote || echo none)" "none"

NHL="$tmp/nohead.jsonl"
CR_LEDGER="$NHL" bash "$LA" finding --branch b --model m --id m-9 --severity sug --file f --line 1 --verdict agreed 2>"$tmp/nohead.err"
check "a finding with no --head exits 2" "$?" "2"
check "a finding with no --head writes no row" "$(test -s "$NHL" && echo wrote || echo none)" "none"
check "the refusal names --head and says nothing was written" "$(grep -c -- '--head.*NOTHING was written' "$tmp/nohead.err")" "1"
CR_LEDGER="$NHL" bash "$LA" finding --branch b --head "" --model m --id m-9 --severity sug --file f --line 1 --verdict agreed 2>/dev/null
check "a finding with an empty --head exits 2" "$?" "2"
check "a finding with an empty --head writes no row" "$(test -s "$NHL" && echo wrote || echo none)" "none"
CR_LEDGER="$NHL" bash "$LA" finding --branch b --head "  " --model m --id m-9 --severity sug --file f --line 1 --verdict agreed 2>/dev/null
check "a finding with a whitespace-only --head exits 2" "$?" "2"
check "a finding with a whitespace-only --head writes no row" "$(test -s "$NHL" && echo wrote || echo none)" "none"
CR_LEDGER="$NHL" bash "$LA" finding --branch b --head H8870 --model m --id m-9 --severity sug --file f --line 1 --verdict agreed 2>/dev/null
check "the same finding with a head still writes" "$(grep -c '"head":"H8870"' "$NHL")" "1"

# shellcheck disable=SC2016  # the single-quoted pattern is a literal source-text match
check "no \$set_pairs pipeline into grep remains in ledger-append.sh" \
  "$(grep -cE 'printf .*\$set_pairs.*\| *grep' "$LA_REAL")" "0"

RS="$tmp/round-scope.jsonl"; : > "$RS"
A40=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; B40=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb; C40=cccccccccccccccccccccccccccccccccccccccc
git init -q "$tmp/rs-repo" || exit 1
rs_rc() { (cd "$tmp/rs-repo" && CR_LEDGER="$RS" bash "$LA" "$@") >/dev/null 2>&1; echo $?; }
rs_n() { grep -c "\"kind\":\"$1\"" "$RS"; }
check "T1.40 round-scope: a short head is refused" "$(rs_rc round-scope --branch b --head aaaa --scope full --base-sha "$B40" --round 1 --source panel-first-pass)" "2"
check "T1.40 round-scope: delta without --from is refused" "$(rs_rc round-scope --branch b --head "$A40" --scope delta --base-sha "$B40" --round 2 --source panel-first-pass)" "2"
check "T1.40 round-scope: full with --from is refused" "$(rs_rc round-scope --branch b --head "$A40" --scope full --base-sha "$B40" --from "$C40" --round 1 --source panel-first-pass)" "2"
check "T1.40 round-scope: --round 0 is refused" "$(rs_rc round-scope --branch b --head "$A40" --scope full --base-sha "$B40" --round 0 --source panel-first-pass)" "2"
check "T1.40 round-scope: pr-diff without --pr is refused" "$(rs_rc round-scope --branch b --head "$A40" --scope full --base-sha "$B40" --round 1 --source pr-diff)" "2"
check "T1.40 round-scope: --pr with panel-first-pass is refused" "$(rs_rc round-scope --branch b --head "$A40" --scope full --base-sha "$B40" --round 1 --source panel-first-pass --pr 7)" "2"
check "T1.40 round-scope: an unknown scope is refused" "$(rs_rc round-scope --branch b --head "$A40" --scope wide --base-sha "$B40" --round 1 --source panel-first-pass)" "2"
check "T1.40 round-scope: a short base sha is refused" "$(rs_rc round-scope --branch b --head "$A40" --scope full --base-sha bbbb --round 1 --source panel-first-pass)" "2"
check "T1.40 round-scope: refusals write nothing" "$(rs_n round-scope)" "0"
check "T1.40 round-scope: a full row is accepted" "$(rs_rc round-scope --branch b --head "$A40" --scope full --base-sha "$B40" --round 1 --source panel-first-pass)" "0"
check "T1.40 round-scope: a delta row is accepted" "$(rs_rc round-scope --branch b --head "$A40" --scope delta --base-sha "$B40" --from "$C40" --round 2 --source panel-first-pass)" "0"
check "T1.40 round-scope: a pr-diff row is accepted" "$(rs_rc round-scope --branch b --head "$A40" --scope full --base-sha "$B40" --round 1 --source pr-diff --pr 7)" "0"
check "T1.40 round-scope: rows carry their fields, never deduped" "$(jq -c 'select(.kind=="round-scope") | [.branch,.head==$a,.scope,.base_sha==$b,.from,.round,.source,.pr,.status]' --arg a "$A40" --arg b "$B40" "$RS" | tr '\n' '|')" \
  "[\"b\",true,\"full\",true,null,1,\"panel-first-pass\",null,\"ok\"]|[\"b\",true,\"delta\",true,\"$C40\",2,\"panel-first-pass\",null,\"ok\"]|[\"b\",true,\"full\",true,null,1,\"pr-diff\",7,\"ok\"]|"
check "T1.40 round-scope: key order starts kind, ts" "$(head -n1 "$RS" | jq -r 'keys_unsorted[0:2] | join(",")')" "kind,ts"
check "T1.40 impacted: an rc outside 0-3 is refused" "$(rs_rc impacted --branch b --head "$A40" --impacted 3 --unverdicted 0 --skip 0 --rc 4)" "2"
check "T1.40 impacted: a short head is refused" "$(rs_rc impacted --branch b --head aaaa --impacted 3 --unverdicted 0 --skip 0 --rc 0)" "2"
check "T1.40 impacted: a non-digit count is refused" "$(rs_rc impacted --branch b --head "$A40" --impacted x --unverdicted 0 --skip 0 --rc 0)" "2"
check "T1.40 impacted: a missing count is refused" "$(rs_rc impacted --branch b --head "$A40" --impacted 3 --unverdicted 0 --rc 0)" "2"
check "T1.40 impacted: a valid row is accepted" "$(rs_rc impacted --branch b --head "$A40" --impacted 3 --unverdicted 1 --skip 2 --rc 1)" "0"
check "T1.40 impacted: the row carries its counts" "$(jq -c 'select(.kind=="impacted") | [.branch,.impacted_n,.unverdicted_n,.skip_n,.rc,.status]' "$RS")" '["b",3,1,2,1,"ok"]'

RS5="$tmp/impacted-lists.jsonl"; : > "$RS5"
LPF="$tmp/lp.txt"; RSF="$tmp/rs.txt"
imp_rc() { CR_LEDGER="$RS5" bash "$LA" impacted --branch b --head "$A40" --impacted 3 --unverdicted 0 --skip 1 --rc 0 "$@" >/dev/null 2>&1; echo $?; }
printf 'scripts/a/test-a.sh\nscripts/b/test-b.sh\n' > "$LPF"; printf 'scripts/c/test-c.sh\n' > "$RSF"
check "T5b a valid pair of lists is accepted" "$(imp_rc --local-pass-file "$LPF" --ruled-skip-file "$RSF")" "0"
check "T5b the row carries both lists as arrays" "$(jq -c 'select(.kind=="impacted") | [.local_pass,.ruled_skip]' "$RS5")" '[["scripts/a/test-a.sh","scripts/b/test-b.sh"],["scripts/c/test-c.sh"]]'
: > "$LPF"
check "T5b an empty list file is an empty array" "$(imp_rc --local-pass-file "$LPF" --ruled-skip-file "$LPF"; jq -c 'select(.kind=="impacted") | [.local_pass,.ruled_skip]' "$RS5" | tail -n 1)" "$(printf '0\n[[],[]]')"
check "T5b without the flags the row has neither field" "$(imp_rc; jq -c 'select(.kind=="impacted") | has("local_pass") or has("ruled_skip")' "$RS5" | tail -n 1)" "$(printf '0\nfalse')"
n_before=$(wc -l < "$RS5" | tr -d ' ')
printf '/abs/test-a.sh\n' > "$LPF";           check "T5b an absolute path is refused" "$(imp_rc --local-pass-file "$LPF" --ruled-skip-file "$RSF")" "2"
printf 'scripts/../x/test-a.sh\n' > "$LPF";   check "T5b a .. segment is refused" "$(imp_rc --local-pass-file "$LPF" --ruled-skip-file "$RSF")" "2"
printf 'scripts/a.sh\n\nscripts/b.sh\n' > "$LPF"; check "T5b an empty line is refused" "$(imp_rc --local-pass-file "$LPF" --ruled-skip-file "$RSF")" "2"
printf 'scripts/a\tb.sh\n' > "$LPF";          check "T5b a control character is refused" "$(imp_rc --local-pass-file "$LPF" --ruled-skip-file "$RSF")" "2"
seq 1 2001 | sed 's|^|scripts/t/test-|; s|$|.sh|' > "$LPF"; check "T5b 2001 lines are refused" "$(imp_rc --local-pass-file "$LPF" --ruled-skip-file "$RSF")" "2"
seq 1 2000 | sed 's|^|scripts/t/test-|; s|$|.sh|' > "$LPF"; check "T5b 2000 lines are accepted" "$(imp_rc --local-pass-file "$LPF" --ruled-skip-file "$RSF")" "0"
check "T5b a missing list file is refused" "$(imp_rc --local-pass-file "$tmp/nope.txt" --ruled-skip-file "$RSF")" "2"
check "T5b one list flag without the other is refused" "$(imp_rc --local-pass-file "$LPF")" "2"
check "T5b the refusals wrote nothing" "$(( $(wc -l < "$RS5" | tr -d ' ') - n_before ))" "1"

L1L="$tmp/impacted-l1.jsonl"; : > "$L1L"
printf 'scripts/a/test-a.sh\n' > "$LPF"; : > "$RSF"
l1_rc() { CR_LEDGER="$L1L" bash "$LA" impacted --branch b --head "$A40" --impacted 3 --unverdicted 0 --skip 1 --rc 0 --local-pass-file "$LPF" --ruled-skip-file "$RSF" "$@" >/dev/null 2>&1; echo $?; }
L1_GOLDEN='{"kind":"impacted","branch":"b","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","impacted_n":3,"unverdicted_n":0,"skip_n":1,"rc":0,"status":"ok","local_pass":["scripts/a/test-a.sh"],"ruled_skip":[]}'
check "L1 no list flags: accepted" "$(l1_rc)" "0"
check "L1 no list flags: the row equals main's golden row apart from ts" "$(tail -n 1 "$L1L" | jq -c 'del(.ts, .station_id)')" "$L1_GOLDEN"
D64=$(printf 'd%.0s' $(seq 64))
check "L1 all three flags (40 and 64 hex): accepted" "$(l1_rc --suites-blob "$C40" --mb "$B40" --lister "$D64")" "0"
check "L1 all three flags: the row carries them" "$(tail -n 1 "$L1L" | jq -c '[.suites_blob,.mb,.lister,.impacted_n,.local_pass]')" "[\"$C40\",\"$B40\",\"$D64\",3,[\"scripts/a/test-a.sh\"]]"
l1_n=$(wc -l < "$L1L" | tr -d ' ')
check "L1 one flag alone is refused" "$(l1_rc --suites-blob "$C40")" "2"
check "L1 two flags without the third are refused" "$(l1_rc --suites-blob "$C40" --mb "$B40")" "2"
check "L1 a short hex value is refused" "$(l1_rc --suites-blob "$C40" --mb "$B40" --lister abc123)" "2"
check "L1 an upper-case hex value is refused" "$(l1_rc --suites-blob "$C40" --mb "$(printf '%s' "$B40" | tr b B)" --lister "$D64")" "2"
check "L1 a path-shaped value is refused" "$(l1_rc --suites-blob ../x --mb "$B40" --lister "$D64")" "2"
check "L1 the refusals wrote nothing" "$(wc -l < "$L1L" | tr -d ' ')" "$l1_n"

SA="$tmp/security-audit.jsonl"; : > "$SA"
GCD="$(git rev-parse --path-format=absolute --git-common-dir)"
P64=$(printf 'p%.0s' $(seq 64) | tr p 1); R64=$(printf 'r%.0s' $(seq 64) | tr r 2)
RPT="$GCD/outside-audits/7-$A40-20261104T101500Z.md"
sa_rc() {
  local v="$1" h="$2" c="$3" i="$4" d="$5" x="$6"; shift 6
  CR_LEDGER="$SA" bash "$LA" security-audit --pr 7 --branch b --head "$A40" --base-sha "$B40" --verdict "$v" --hard "$h" \
    --critical-n "$c" --important-n "$i" --dropped-n "$d" --critic-exit "$x" --model gpt-5-codex \
    --perspective-sha256 "$P64" --report "$RPT" --report-sha256 "$R64" "$@" >/dev/null 2>&1; echo $?; }
check "T1.45 fail with no hard hit and zero Critical is refused" "$(sa_rc fail '' 0 0 0 0)" "2"
check "T1.45 pass with important_n 1 is refused" "$(sa_rc pass '' 0 1 0 0)" "2"
check "T1.45 pass with dropped_n 1 is refused" "$(sa_rc pass '' 0 0 1 0)" "2"
check "T1.45 pass with critic_exit 4 is refused" "$(sa_rc pass '' 0 0 0 4)" "2"
check "T1.45 pass with a hard hit is refused" "$(sa_rc pass H2 0 0 0 0)" "2"
check "T1.45 pass with critical_n 1 is refused" "$(sa_rc pass '' 1 0 0 0)" "2"
check "T1.45 flagged with a hard hit is refused" "$(sa_rc flagged H1 0 1 0 0)" "2"
check "T1.45 flagged with critical_n 1 is refused" "$(sa_rc flagged '' 1 1 0 0)" "2"
check "T1.45 flagged with every count zero and critic_exit 0 is refused" "$(sa_rc flagged '' 0 0 0 0)" "2"
check "T1.45 a hard token outside H1-H5 is refused" "$(sa_rc fail H6 0 0 0 0)" "2"
check "T1.45 a claude model is refused" "$(sa_rc pass '' 0 0 0 0 --model claude-opus-5-5)" "2"
check "T1.45 a short head is refused" "$(sa_rc pass '' 0 0 0 0 --head aaaa)" "2"
check "T1.45 a short base sha is refused" "$(sa_rc pass '' 0 0 0 0 --base-sha bbbb)" "2"
check "T1.45 a non-digit pr is refused" "$(sa_rc pass '' 0 0 0 0 --pr 7a)" "2"
check "T1.45 a critic_exit of 1 is refused" "$(sa_rc pass '' 0 0 0 1)" "2"
check "T1.45 a 63-hex perspective sha is refused" "$(sa_rc pass '' 0 0 0 0 --perspective-sha256 "${P64:1}")" "2"
check "T1.45 a 63-hex report sha is refused" "$(sa_rc pass '' 0 0 0 0 --report-sha256 "${R64:1}")" "2"
check "T1.45 a report outside outside-audits/ is refused" "$(sa_rc pass '' 0 0 0 0 --report "$GCD/7-$A40-20261104T101500Z.md")" "2"
check "T1.45 a report naming another PR is refused" "$(sa_rc pass '' 0 0 0 0 --report "$GCD/outside-audits/8-$A40-20261104T101500Z.md")" "2"
check "T1.45 a report naming another head is refused" "$(sa_rc pass '' 0 0 0 0 --report "$GCD/outside-audits/7-$C40-20261104T101500Z.md")" "2"
check "T1.45 a report with no run timestamp is refused" "$(sa_rc pass '' 0 0 0 0 --report "$GCD/outside-audits/7-$A40.md")" "2"
check "T1.45 a report with a malformed run timestamp is refused" "$(sa_rc pass '' 0 0 0 0 --report "$GCD/outside-audits/7-$A40-2026-11-04T101500Z.md")" "2"
check "T1.45 a relative report is refused" "$(sa_rc pass '' 0 0 0 0 --report "outside-audits/7-$A40-20261104T101500Z.md")" "2"
check "T1.45 refusals write nothing" "$(grep -c . "$SA")" "0"
check "T1.45 a pass row is accepted" "$(sa_rc pass '' 0 0 0 0)" "0"
check "T1.45 a flagged row is accepted" "$(sa_rc flagged '' 0 1 0 0)" "0"
check "T1.45 a fail row is accepted" "$(sa_rc fail H1,H3 2 0 0 0)" "0"
check "T1.45 a fail row by a hard hit only is accepted" "$(sa_rc fail H5 0 0 0 0)" "0"
check "T1.45 a fail row by critical_n only is accepted" "$(sa_rc fail '' 1 0 0 0)" "0"
check "T1.45 rows stamp auditor codex, status ok and the hard list" "$(jq -c '[.verdict,.hard,.auditor,.status,.pr]' "$SA" | tr '\n' '|')" \
  '["pass",[],"codex","ok",7]|["flagged",[],"codex","ok",7]|["fail",["H1","H3"],"codex","ok",7]|["fail",["H5"],"codex","ok",7]|["fail",[],"codex","ok",7]|'
check "T1.45 the row keeps its shas and report" "$(head -n1 "$SA" | jq -r '[.perspective_sha256==$p, .report_sha256==$r, .report==$f, .base_sha==$b, .critic_exit] | map(tostring) | join(",")' --arg p "$P64" --arg r "$R64" --arg f "$RPT" --arg b "$B40")" "true,true,true,true,0"

RK="$tmp/rekey.jsonl"; : > "$RK"
CR_LEDGER="$RK" bash "$LA" finding --branch b --head RKH1 --model coderabbit-outside --id cr-od-rk1 --severity sug --file f.sh --line 1331 --verdict agreed
rk() { CR_LEDGER="$RK" bash "$LA" rekey --branch b "$@" 2>"$tmp/rekey.err"; }
rk --head RKH1 --id cr-od-rk1 --line 1331-1331 --reason "wrong line token"
check "rekey appends one row" "$(wc -l < "$RK" | tr -d ' ')" "2"
check "rekey row is an amend at the ORIGINAL head carrying rekey+line" "$(L="$RK" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);const a=rs[1];console.log([a.kind,a.target_head,a.finding_id,a.set.rekey,a.set.line,a.reason].join(","))')" "amend,RKH1,cr-od-rk1,true,1331-1331,wrong line token"
check "rekey leaves the finding row byte-identical" "$(head -n1 "$RK" | grep -c '"line":1331,')" "1"
rk --head RKH1 --id cr-od-rk1 --line 1331-1340 --file g.sh --reason "second fix"
check "a second rekey appends (latest wins in the reader)" "$(wc -l < "$RK" | tr -d ' ')" "3"
check "rekey --file lands in the set" "$(L="$RK" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split(String.fromCharCode(10)).map(JSON.parse);console.log(rs[2].set.file)')" "g.sh"
n0="$(wc -l < "$RK" | tr -d ' ')"
rk --head RKH2 --id cr-od-rk1 --line 5 --reason x; check "rekey naming another head exits 3" "$?" "3"
rk --head RKH1 --id cr-od-nope --line 5 --reason x; check "rekey naming an absent finding exits 3" "$?" "3"
check "refused rekeys wrote nothing" "$(wc -l < "$RK" | tr -d ' ')" "$n0"
rk --head RKH1 --id cr-od-rk1 --reason x; check "rekey without --line is refused" "$?" "2"
rk --head RKH1 --id cr-od-rk1 --line 5; check "rekey without --reason is refused" "$?" "2"
rk --head RKH1 --id cr-od-rk1 --line 'abc' --reason x; check "rekey with a non-numeric line token is refused" "$?" "2"
rk --head RKH1 --id cr-od-rk1 --line 5 --set severity=sug --reason x; check "rekey takes no --set" "$?" "2"
check "malformed rekeys wrote nothing" "$(wc -l < "$RK" | tr -d ' ')" "$n0"
CR_LEDGER="$RK" bash "$LA" amend --branch b --head RKH1 --id cr-od-rk1 --set line=77 --reason "plain amend" 2>"$tmp/amend-plain.err"
check "a plain amend stores a numeric line" "$(tail -n1 "$RK" | jq -r '.set.line|type')" "number"
check "a plain amend does not say rekeyed" "$(grep -c rekeyed "$tmp/amend-plain.err")" "0"
check "the usage text names the rekey verb" "$(bash "$LA" bogus 2>&1 | grep -c 'rekey')" "1"

LB="$tmp/label-head.jsonl"; : > "$LB"
CR_LEDGER="$LB" bash "$LA" finding --branch b --head "$KP"-10772-spec-r1 --model codex --id r1-codex-1 --severity high --file f --line 3 --verdict agreed --artifact spec 2>"$tmp/label.err"
check "a label head reads back whole from the stored row" "$(jq -r '.head' "$LB")" "$KP-10772-spec-r1"
check "a label head is named whole in the finding confirmation" "$(sed -n 's/^ledger-append.sh: appended finding r1-codex-1 at \([^ ]*\) .*/\1/p' "$tmp/label.err")" "$KP-10772-spec-r1"
CR_LEDGER="$LB" bash "$LA" avail --branch b --head "$KP"-11543-spec-r5 --model codex --status ok --artifact spec
CR_LEDGER="$LB" bash "$LA" avail --branch b --head "$KP"-11543-spec-r5 --model codex --status ok --artifact spec 2>"$tmp/label-dup.err"
check "a label head avail dedup exits 0" "$?" "0"
check "a label head is named whole in the avail dedup note" "$(sed -n 's/.* at head \([^ ]*\) already exists.*/\1/p' "$tmp/label-dup.err")" "$KP-11543-spec-r5"
CR_LEDGER="$LB" bash "$LA" avail --branch b --head "$KP"-11543-spec-r5 --model codex --status unavailable --reason later-failure --artifact spec 2>"$tmp/label-down.err"
check "a label head avail downgrade exits 0" "$?" "0"
check "a label head is named whole in the avail downgrade note" "$(sed -n 's/.* at head \([^ ]*\) would DOWNGRADE.*/\1/p' "$tmp/label-down.err")" "$KP-11543-spec-r5"
SHA40="0123456789abcdef0123456789abcdef01234567"
CR_LEDGER="$LB" bash "$LA" finding --branch b --head "$SHA40" --model codex --id r1-codex-2 --severity high --file f --line 3 --verdict agreed 2>"$tmp/sha.err"
check "a commit head still reads back whole from the stored row" "$(jq -r 'select(.finding_id=="r1-codex-2").head' "$LB")" "$SHA40"
check "a 40-hex head is still shortened to 8 in the confirmation" "$(sed -n 's/^ledger-append.sh: appended finding r1-codex-2 at \([^ ]*\) .*/\1/p' "$tmp/sha.err")" "01234567"

mask_ts() { sed 's/"ts":"[^"]*"/"ts":"T"/' "$1"; }
seed_review() {
  CR_LEDGER="$1" bash "$LA" finding --branch fb --head FBH1 --model codex --id codex-1 --severity crit --file a.sh --line 3 --verdict ""
  CR_LEDGER="$1" bash "$LA" finding --branch fb --head FBH1 --model codex --id codex-2 --severity imp --file b.sh --line 9 --verdict ""
  CR_LEDGER="$1" bash "$LA" finding --branch fb --head FBH1 --model codex --id codex-3 --severity sug --file c.sh --line 1 --verdict ""
}
BA="$tmp/batch-old.jsonl"
BB="$tmp/batch-new.jsonl"
: > "$BA"; : > "$BB"
seed_review "$BA" 2>/dev/null; seed_review "$BB" 2>/dev/null
RSN='adjudicated by /pr-check step 4.5'
CR_LEDGER="$BA" bash "$LA" amend --head FBH1 --id codex-1 --set verdict=agreed --reason "$RSN"
CR_LEDGER="$BA" bash "$LA" amend --head FBH1 --id codex-2 --set verdict=disproved --reason "$RSN"
CR_LEDGER="$BA" bash "$LA" amend --head FBH1 --id codex-3 --set verdict=deferred --set deferred_to=ACME-1 --set fu_class=polish --set class=new:fixture-class --set "reason=it's out of scope" --reason 'deferred by /pr-check step 4.5'
CR_LEDGER="$BA" bash "$LA" avail --branch fb --head FBH1 --model codex --status ok
CR_LEDGER="$BA" bash "$LA" avail --branch fb --head FBH1 --model glm --status unavailable --reason quota-5h
CR_LEDGER="$BA" bash "$LA" comments --branch fb --head FBH1 --count 2 --status ok
OPS="$tmp/batch-ops.jsonl"
cat > "$OPS" <<'OPSEOF'
["amend","--head","FBH1","--id","codex-1","--set","verdict=agreed","--reason","adjudicated by /pr-check step 4.5"]
["amend","--head","FBH1","--id","codex-2","--set","verdict=disproved","--set","reason_code=wrong","--reason","adjudicated by /pr-check step 4.5"]

["amend","--head","FBH1","--id","codex-3","--set","verdict=deferred","--set","deferred_to=ACME-1","--set","fu_class=polish","--set","class=new:fixture-class","--set","reason=it's out of scope","--set","reason_code=polish","--reason","deferred by /pr-check step 4.5"]
["avail","--branch","fb","--head","FBH1","--model","codex","--status","ok"]
["avail","--branch","fb","--head","FBH1","--model","glm","--status","unavailable","--reason","quota-5h"]
["comments","--branch","fb","--head","FBH1","--count","2","--status","ok"]
OPSEOF
CR_LEDGER="$BB" bash "$LA" batch --ops-file "$OPS" 2>"$tmp/batch.err"
check "batch of a fixture review exits 0" "$?" "0"
check "batch rows are byte-identical to the separate calls (ts masked)" "$(mask_ts "$BB" | sha256sum | cut -d' ' -f1)" "$(mask_ts "$BA" | sha256sum | cut -d' ' -f1)"
check "the equivalence digests are not empty" "$([ -n "$(mask_ts "$BB" | sha256sum | cut -d' ' -f1)" ] && [ "$(wc -c < "$BB")" -gt 0 ] && echo yes)" "yes"
check "batch left the three seeded and six appended rows" "$(wc -l < "$BB" | tr -d ' ')" "9"

BM="$tmp/batch-bad.jsonl"; : > "$BM"; seed_review "$BM" 2>/dev/null
BM_SUM="$(sha256sum < "$BM")"
check "the seeded ledger has a digest to compare against" "$([ -n "$BM_SUM" ] && echo yes)" "yes"
OPSB="$tmp/batch-bad-ops.jsonl"
printf '%s\n' '["amend","--head","FBH1","--id","codex-1","--set","verdict=agreed","--reason","r"]' 'not json SECRET-TOKEN' > "$OPSB"
CR_LEDGER="$BM" bash "$LA" batch --ops-file "$OPSB" 2>"$tmp/batch-bad.err"
check "a malformed batch line exits 2" "$?" "2"
check "a malformed batch line leaves the ledger untouched" "$(sha256sum < "$BM")" "$BM_SUM"
check "the malformed-line diagnostic names the line number" "$(grep -c 'line 2' "$tmp/batch-bad.err")" "1"
check "the malformed-line diagnostic never echoes the line" "$(grep -c 'SECRET-TOKEN' "$tmp/batch-bad.err")" "0"
printf '%s\n' '["amend","--head","FBH1","--id","codex-1","--set","verdict=agreed","--reason","r"]' '["amnd","--head","FBH1"]' > "$OPSB"
CR_LEDGER="$BM" bash "$LA" batch --ops-file "$OPSB" 2>"$tmp/batch-kind.err"
check "a batch row with an unknown kind refuses the whole batch" "$?" "2"
check "the unknown-kind refusal names the line of the bad row" "$(grep -c 'malformed batch row at line 2' "$tmp/batch-kind.err")" "1"
check "an unknown kind leaves the ledger untouched, rows before it included" "$(sha256sum < "$BM")" "$BM_SUM"
printf '%s\n' '["","--head","FBH1"]' > "$OPSB"
CR_LEDGER="$BM" bash "$LA" batch --ops-file "$OPSB" 2>"$tmp/batch-kind.err"
check "a batch row with an empty kind is refused" "$?" "2"
bash "$LA" 'amend rekey' --head FBH1 2>/dev/null
check "a kind that joins two valid kinds is refused as a call" "$?" "2"
bash "$LA" '' --head FBH1 2>/dev/null
check "an empty kind is refused as a call" "$?" "2"
CR_LEDGER="$BM" bash "$LA" batch --ops-file 2>/dev/null
check "--ops-file with no value is the usage error" "$?" "2"
check "the empty-kind refusal names the line of the bad row" "$(grep -c 'malformed batch row at line 1' "$tmp/batch-kind.err")" "1"
OPSV="$tmp/ops-valid"
printf '%s\n' '["amend","--head","FBH1","--id","codex-1","--set","verdict=agreed","--reason","r"]' > "$OPSV"
printf '["batch","--ops-file","%s"]\n' "$OPSV" > "$OPSB"
CR_LEDGER="$BM" bash "$LA" batch --ops-file "$OPSB" 2>/dev/null
check "a batch row naming batch is refused" "$?" "2"
check "a nested batch leaves the ledger untouched" "$(sha256sum < "$BM")" "$BM_SUM"
printf '%s\n' '["amend","--head","FBH1","--id",7]' > "$OPSB"
CR_LEDGER="$BM" bash "$LA" batch --ops-file "$OPSB" 2>/dev/null
check "a batch row with a non-string argument is refused" "$?" "2"
CR_LEDGER="$BM" bash "$LA" batch --ops-file "$tmp/no-such-ops" 2>/dev/null
check "a missing --ops-file is refused" "$?" "2"
ln -s "$OPSV" "$tmp/ops-link"
check "the symlink fixture is a symlink" "$([ -L "$tmp/ops-link" ] && echo link)" "link"
CR_LEDGER="$BM" bash "$LA" batch --ops-file "$tmp/ops-link" 2>/dev/null
check "a symlinked --ops-file is refused" "$?" "2"
check "a symlinked --ops-file leaves the ledger untouched" "$(sha256sum < "$BM")" "$BM_SUM"
: > "$tmp/ops-empty"
CR_LEDGER="$BM" bash "$LA" batch --ops-file "$tmp/ops-empty" 2>"$tmp/ops-empty.err"
check "an --ops-file holding no rows is refused" "$?" "2"
check "the no-rows refusal says nothing was written" "$(grep -c 'holds no rows' "$tmp/ops-empty.err")" "1"
CR_LEDGER="$BM" bash "$LA" avail --branch fb --head FBH1 --model codex --status ok --ops-file "$OPSB" 2>/dev/null
check "--ops-file on a kind other than batch is refused" "$?" "2"
CR_LEDGER="$BM" bash "$LA" avail --branch fb --head FBH1 --model codex --status ok --ops-file "" 2>/dev/null
check "an empty --ops-file on a kind other than batch is refused" "$?" "2"
check "the refused calls left the ledger untouched" "$(sha256sum < "$BM")" "$BM_SUM"
CR_LEDGER="$BM" bash "$LA" batch 2>/dev/null
check "batch without --ops-file is refused" "$?" "2"

printf '%s\n' '["amend","--head","NOSUCHHEAD","--id","codex-9","--set","verdict=agreed","--reason","r"]' '["amend","--head","FBH1","--id","codex-1","--set","verdict=agreed","--reason","r"]' > "$OPSB"
batch_fail_rc=0
CR_LEDGER="$BM" bash "$LA" batch --ops-file "$OPSB" 2>"$tmp/batch-fail.err" || batch_fail_rc=$?
check "a failing batch row makes the batch exit non-zero" "$([ "$batch_fail_rc" -ne 0 ] && echo nonzero)" "nonzero"
check "the failing row is named by number" "$(grep -c 'batch row 1' "$tmp/batch-fail.err")" "1"
check "a row after a failing row is still written" "$(grep -c '"finding_id":"codex-1".*"verdict":"agreed"' "$BM")" "1"

lineage="$tmp/lineage.jsonl"
mkdir -p "$HOME/.config/himmel"
printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key"
lineage_rc=0
CR_LEDGER="$lineage" bash "$LA" lineage --branch feat/x --kind-of model --family google \
  --model gemini-4-neon --source t3:fixture --actor launcher || lineage_rc=$?
check 'E1 appends a signed lineage row' "$lineage_rc" 0
if [ "$lineage_rc" -eq 0 ]; then
  check 'E1 actor and MAC bind the whole row' "$(node -e '
    const r = JSON.parse(require("fs").readFileSync(process.argv[2], "utf8"));
    const { verifyLineage } = require(process.argv[1]);
    console.log(r.actor === "launcher" && verifyLineage(r) &&
      Object.keys(r).every(key => !verifyLineage({ ...r, [key]: r[key] + "x" })));
  ' "$HERE/ledger-amend-auth.js" "$lineage")" true
fi

rr_head=abcdef0123456789abcdef0123456789abcdef01
awk '/^ledger_query\(\) \{/ { grab = 1 } grab { print } grab && /^\047$/ { print "}"; exit }' "$HERE/review-round.sh" > "$tmp/ledger-query.sh"
mkdir -p "$tmp/rr-plain" "$tmp/rr-lineage"
for rr_dir in rr-plain rr-lineage; do
  if [ "$rr_dir" = rr-lineage ]; then
    CR_LEDGER="$tmp/$rr_dir/cr-critic-scores.jsonl" bash "$LA" lineage --branch feat/x --kind-of model --family google \
      --model gemini-4-neon --source t3:fixture --actor launcher || exit 1
  fi
  CR_LEDGER="$tmp/$rr_dir/cr-critic-scores.jsonl" bash "$LA" avail --branch feat/x --head "$rr_head" --model codex --status ok
  CR_LEDGER="$tmp/$rr_dir/cr-critic-scores.jsonl" bash "$LA" finding --branch feat/x --head "$rr_head" --model codex \
    --id codex-1 --severity critical --file a.sh --line 1 --verdict agreed
done
rr_queries() {
  (
    export git_dir="$tmp/$1" branch=feat/x pr="" SCRIPT_DIR="$HERE"
    . "$tmp/ledger-query.sh"
    for mode in avail finding row seen findfiles allfixed open-blocking; do
      printf '%s=%s\n' "$mode" "$(ledger_query "$mode" "$rr_head")"
    done
  )
}
rr_plain="$(rr_queries rr-plain)"
check 'X1 the plain ledger answers the avail and finding modes' "$(printf '%s\n' "$rr_plain" | grep -cE '^(avail=ok|finding=finding)$')" 2
check 'X1 a lineage row changes no ledger_query answer' "$(rr_queries rr-lineage)" "$rr_plain"

PL="$tmp/pair.jsonl"
PH=$(printf 'a%.0s' $(seq 1 40)); PB=$(printf 'b%.0s' $(seq 1 40))
PR32=$(printf '1%.0s' $(seq 1 32)); PD=$(printf 'c%.0s' $(seq 1 64))
pair_cert=(--branch feat/p --head "$PH" --run "$PR32" --scope blast --hit scripts/hooks/x.sh --base "$PB"
  --diff-sha256 "$PD" --context-sha256 "$PD" --slot-sha256 "$PD" --authors anthropic
  --first '{"slug":"codex","responding_model":"gpt-6.2-sol","family":"openai"}'
  --candidates '[]' --verify '[]' --paid-calls '{}')
pair_field() { L="$1" F="$2" N="${3:-0}" node -e 'const rs=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").map(JSON.parse).filter(r=>r.kind==="pair");const v=rs[Number(process.env.N)||rs.length-1]?.[process.env.F];console.log(v===undefined?"<absent>":typeof v==="string"?v:JSON.stringify(v))'; }
CR_LEDGER="$PL" bash "$LA" pair "${pair_cert[@]}" --result degraded --reason one-family
check "QL1 degraded one-family writes one pair row" "$(grep -c '"kind":"pair"' "$PL")" "1"
check "QL1 the row carries result and reason" "$(pair_field "$PL" result)/$(pair_field "$PL" reason)" "degraded/one-family"
check "QL1 the row carries its first member" "$(pair_field "$PL" first)" '{"slug":"codex","responding_model":"gpt-6.2-sol","family":"openai"}'
check "QL1 the row carries authors as a list" "$(pair_field "$PL" authors)" '["anthropic"]'
CR_LEDGER="$PL" bash "$LA" pair "${pair_cert[@]}" --result degraded --reason one-family
check "QL1 an identical second call writes a second row" "$(grep -c '"kind":"pair"' "$PL")" "2"
CR_LEDGER="$PL" bash "$LA" pair --branch feat/p --head "$PH" --run "$PR32" --scope refused --result incomplete --reason no-base
check "QL1 incomplete no-base writes a third row" "$(grep -c '"kind":"pair"' "$PL")" "3"
check "QL1 incomplete no-base has no base" "$(pair_field "$PL" base 2)" "<absent>"
check "QL1 incomplete no-base has no digest" "$(pair_field "$PL" diff_sha256 2)" "<absent>"
CR_LEDGER="$PL" bash "$LA" pair --branch feat/p --head "$PH" --run "$PR32" --scope blast --result incomplete --reason inputs-changed \
  --base "$PB" --diff-sha256 "$PD" --context-sha256 "$PD" --slot-sha256 "$PD"
check "QL1 incomplete inputs-changed keeps base and digests" "$(pair_field "$PL" base)/$(pair_field "$PL" slot_sha256)" "$PB/$PD"

pair_refuse() {
  local label="$1" want="$2"; shift 2
  local before out rc
  before=$(wc -l < "$PL" | tr -d ' ')
  out=$(CR_LEDGER="$PL" bash "$LA" pair "$@" 2>&1); rc=$?
  check "QL2 $label exits 2" "$rc" "2"
  check "QL2 $label names $want" "$(printf '%s' "$out" | grep -c -e "$want")" "1"
  check "QL2 $label writes nothing" "$(wc -l < "$PL" | tr -d ' ')" "$before"
}
pair_refuse "met without --second" "--second" "${pair_cert[@]}" --result met
pair_refuse "met without --base" "--base" --branch feat/p --head "$PH" --run "$PR32" --scope blast --hit p --diff-sha256 "$PD" --context-sha256 "$PD" --slot-sha256 "$PD" --authors anthropic --first '{"slug":"a"}' --second '{"slug":"b"}' --candidates '[]' --verify '[]' --paid-calls '{}' --result met
pair_refuse "degraded without --diff-sha256" "--diff-sha256" --branch feat/p --head "$PH" --run "$PR32" --scope blast --hit p --base "$PB" --context-sha256 "$PD" --slot-sha256 "$PD" --authors anthropic --first '{"slug":"a"}' --candidates '[]' --verify '[]' --paid-calls '{}' --result degraded --reason one-family
pair_refuse "degraded with reason other" "--reason" "${pair_cert[@]}" --result degraded --reason other
pair_refuse "floor-only without --floor" "--floor" "${pair_cert[@]}" --result degraded --reason floor-only
pair_refuse "incomplete without --reason" "--reason" --branch feat/p --head "$PH" --run "$PR32" --scope refused --result incomplete
pair_refuse "incomplete with reason other" "--reason" --branch feat/p --head "$PH" --run "$PR32" --scope refused --result incomplete --reason other
pair_refuse "incomplete with a short --base" "--base" --branch feat/p --head "$PH" --run "$PR32" --scope refused --result incomplete --reason no-base --base abc
pair_refuse "a non-hex --run" "--run" --branch feat/p --head "$PH" --run zz --scope refused --result incomplete --reason no-base
pair_refuse "a bad --scope" "--scope" --branch feat/p --head "$PH" --run "$PR32" --scope all --result incomplete --reason no-base
pair_refuse "a short --head" "--head" --branch feat/p --head abc123 --run "$PR32" --scope refused --result incomplete --reason no-base
pair_refuse "a bad --result" "--result" --branch feat/p --head "$PH" --run "$PR32" --scope refused --result maybe --reason no-base

QL4="$tmp/usage-art.jsonl"
CR_LEDGER="$QL4" bash "$LA" usage --branch b --head H1 --model m --artifact pair-verify --prompt-chars 40 --response-chars 8
check "QL4 usage --artifact pair-verify writes the row" "$(L="$QL4" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").map(JSON.parse);console.log(r.length+","+r[0].kind+","+r[0].artifact)')" "1,usage,pair-verify"
out=$(CR_LEDGER="$QL4" bash "$LA" finding --branch b --head H1 --model m --id m-1 --severity critical --file f --line 3 --verdict agreed --artifact pair-verify 2>&1); rc=$?
check "QL4 finding --artifact pair-verify still exits 2" "$rc" "2"
check "QL4 and keeps the diff|spec|plan message" "$(printf '%s' "$out" | grep -c 'diff|spec|plan')" "1"

QL5="$tmp/attempt-fields.jsonl"
PD64=$(printf 'd%.0s' $(seq 1 64))
CR_LEDGER="$QL5" bash "$LA" attempt --branch b --head H1 --model codex --status error --reason quota-5h --run "$PR32" --dispatch "$PD64"
check "QL5 attempt carries run, dispatch and reason" "$(L="$QL5" node -e 'const r=require("fs").readFileSync(process.env.L,"utf8").trim().split("\n").map(JSON.parse)[0];console.log([r.run,r.dispatch,r.reason].join(","))')" "$PR32,$PD64,quota-5h"
CR_LEDGER="$QL5" bash "$LA" attempt --branch b --head H1 --model codex --status stopped --reason panel-deadline --run "$PR32"
check "QL5 a stopped panel-deadline row is written" "$(grep -c '"status":"stopped"' "$QL5")" "1"
CR_LEDGER="$QL5" bash "$LA" attempt --branch b --head H1 --model codex --status stopped --reason fallback-budget --run "$PR32"
check "QL5 a stopped fallback-budget row is written" "$(grep -c '"reason":"fallback-budget"' "$QL5")" "1"
attempt_refuse() {
  local label="$1" want="$2"; shift 2
  local before out rc
  before=$(wc -l < "$QL5" | tr -d ' ')
  out=$(CR_LEDGER="$QL5" bash "$LA" attempt --branch b --head H1 --model codex "$@" 2>&1); rc=$?
  check "QL5 $label exits 2" "$rc" "2"
  check "QL5 $label names $want" "$(printf '%s' "$out" | grep -c -e "$want")" "1"
  check "QL5 $label writes nothing" "$(wc -l < "$QL5" | tr -d ' ')" "$before"
}
attempt_refuse "stopped with quota-5h" "--reason" --status stopped --reason quota-5h
attempt_refuse "stopped with no reason" "--reason" --status stopped
attempt_refuse "a malformed --run" "--run" --status error --reason quota-5h --run xyz
attempt_refuse "a malformed --dispatch" "--dispatch" --status error --reason quota-5h --dispatch xyz
CR_LEDGER="$QL5" bash "$LA" attempt --branch b --head H1 --model codex --status error --reason quota-5h --run "$PR32" --dispatch "$PD64"
check "QL5 two identical attempt calls write two rows" "$(grep -c '"dispatch":"'"$PD64"'"' "$QL5")" "2"

RCL="$tmp/reason-code.jsonl"
run_la() { OUT=$(CR_LEDGER="$1" bash "$LA_REAL" "${@:2}" 2>&1); RC=$?; }
for rc_id in rc-0 rc-1 rc-2 rc-7 rc-inc; do
  CR_LEDGER="$RCL" bash "$LA_REAL" finding --branch b --head RH1 --model m --id "$rc_id" --severity imp --file a.sh --line 1 2>/dev/null
done
run_la "$RCL" amend --head RH1 --id rc-0 --set verdict=disproved --reason x
check "RC0 a disproved amend with no code is refused" "$RC" "2"
check "RC0 and names the codes allowed for a disproval" "$(printf '%s' "$OUT" | grep -c 'a disproved verdict needs a reason_code (scope-creep|by-design|pre-existing|wrong|duplicate|dismissed-unverified)')" "1"
check "RC0 and writes nothing for that id" "$(grep -c '"finding_id":"rc-0".*"kind":"amend"\|"kind":"amend".*"finding_id":"rc-0"' "$RCL")" "0"
run_la "$RCL" amend --head RH1 --id rc-1 --set verdict=disproved --set reason_code=bogus --reason x
check "RC1 an unknown reason_code exits 2" "$RC" "2"
check "RC1 and names the closed set" "$(printf '%s' "$OUT" | grep -c 'reason_code must be one of')" "1"
check "RC1 and writes nothing for that id" "$(grep -c '"finding_id":"rc-1".*"kind":"amend"\|"kind":"amend".*"finding_id":"rc-1"' "$RCL")" "0"
run_la "$RCL" amend --head RH1 --id rc-2 --set verdict=disproved --set reason_code=polish --reason x
check "RC2 a code not allowed for the verdict exits 2" "$RC" "2"
check "RC2 and says it is not allowed for that verdict" "$(printf '%s' "$OUT" | grep -c 'not allowed for verdict disproved')" "1"
run_la "$RCL" amend --head RH1 --id rc-2 --set verdict=disproved --set reason_code=wrong --reason x
check "RC2 an allowed code on the same verdict exits 0" "$RC" "0"
check "RC2 and the signed amend carries the code" "$(grep -c '"reason_code":"wrong".*"amend_mac"' "$RCL")" "1"
run_la "$RCL" finding --branch b --head RH1 --model m --id rc-5 --severity imp --file a.sh --line 1 --verdict deferred --deferred-to ACME-1 --fu-class polish --reason x --reason-code pre-existing
check "RC5 a deferred finding row with a code exits 0" "$RC" "0"
check "RC5 and writes the code" "$(grep -c '"finding_id":"rc-5".*"reason_code":"pre-existing"' "$RCL")" "1"
run_la "$RCL" finding --branch b --head RH1 --model m --id rc-5b --severity imp --file a.sh --line 1 --verdict deferred --deferred-to ACME-1 --fu-class polish --reason x --reason-code wrong
check "RC5 a code not allowed for deferred exits 2" "$RC" "2"
run_la "$RCL" finding --branch b --head RH1 --model m --id rc-7 --severity imp --file a.sh --line 1 --verdict disproved --reason-code wrong --reason x
check "RC7 a verdict-only conversion with a code exits 0" "$RC" "0"
check "RC7 and the conversion is a signed amend carrying the code" "$(tail -n 1 "$RCL" | node -e 'const r=JSON.parse(require("fs").readFileSync(0,"utf8"));console.log([r.kind,r.set.verdict,r.set.reason_code,typeof r.amend_mac].join(","))')" "amend,disproved,wrong,string"
RCB="$tmp/reason-code-batch.jsonl"
RCBF="$tmp/reason-code-batch-rows.jsonl"
RB_HEAD=0123456789abcdef0123456789abcdef01234567
printf '%s\n' \
  '{"id":"rc8-bad","branch":"b","head":"'"$RB_HEAD"'","model":"m","severity":"imp","file":"a.sh","line":1,"verdict":"disproved","reason":"x","reason_code":"bogus"}' \
  '{"id":"rc8-good","branch":"b","head":"'"$RB_HEAD"'","model":"m","severity":"imp","file":"a.sh","line":2,"verdict":"disproved","reason":"x","reason_code":"wrong"}' > "$RCBF"
OUT=$(CR_LEDGER="$RCB" bash "$LA_REAL" finding --batch-file "$RCBF" 2>&1); RC=$?
check "RC8 a batch with one bad code exits 3" "$RC" "3"
check "RC8 and names the closed set for the bad row" "$(printf '%s' "$OUT" | grep -c 'rc8-bad: reason_code must be one of')" "1"
check "RC8 and skips the bad row" "$(grep -c 'rc8-bad' "$RCB")" "0"
check "RC8 and still writes the valid sibling with its code" "$(grep -c '"finding_id":"rc8-good".*"reason_code":"wrong"' "$RCB")" "1"
run_la "$RCL" finding --branch b --head RH2 --model m --id rc-9 --severity imp --file a.sh --line 1 --verdict disproved --reason x
check "RC9 a disproved finding row with no code exits 2" "$RC" "2"
check "RC9 and says a code is needed" "$(printf '%s' "$OUT" | grep -c 'a disproved verdict needs a reason_code')" "1"
check "RC9 and writes nothing" "$(grep -c '"finding_id":"rc-9"' "$RCL")" "0"
run_la "$RCL" finding --branch b --head RH2 --model m --id rc-10 --severity imp --file a.sh --line 1 --verdict deferred --deferred-to ACME-1 --fu-class polish --reason x
check "RC10 a deferred finding row with no code exits 2" "$RC" "2"
check "RC10 and writes nothing" "$(grep -c '"finding_id":"rc-10"' "$RCL")" "0"
run_la "$RCL" finding --branch b --head RH2 --model m --id rc-11 --severity imp --file a.sh --line 1 --verdict fixed --reason x
check "RC11 control: a fixed finding row needs no code" "$RC" "0"
CR_LEDGER="$RCL" bash "$LA_REAL" finding --branch b --head RH3 --model m --id rc-12 --severity imp --file a.sh --line 1 --verdict agreed 2>/dev/null
run_la "$RCL" amend --head RH3 --id rc-12 --set verdict=agreed --reason x
check "RC12 control: an agreed amend needs no code" "$RC" "0"
run_la "$RCL" amend --head RH3 --id rc-12 --set verdict=deferred --set deferred_to=ACME-1 --set fu_class=polish --set class=new:rc-test --reason x
check "RC13 a deferral amend with no code is refused" "$RC" "2"
check "RC13 and says a code is needed" "$(printf '%s' "$OUT" | grep -c 'a deferred verdict needs a reason_code')" "1"
run_la "$RCL" amend --head RH3 --id rc-12 --set verdict=deferred --set deferred_to=ACME-1 --set fu_class=polish --set class=new:rc-test --set reason_code=polish --reason x
check "RC13 control: the same deferral amend with a code is written" "$RC" "0"
CR_LEDGER="$RCL" bash "$LA_REAL" finding --branch b --head RH4 --model m --id rc-14 --severity imp --file a.sh --line 1 --verdict agreed 2>/dev/null
run_la "$RCL" amend --head RH4 --id rc-14 --set reason_code=duplicate --reason x
check "RC14 control: a code recorded by an earlier amend satisfies a later disproval" "$RC" "0"
run_la "$RCL" amend --head RH4 --id rc-14 --set verdict=disproved --reason x
check "RC14 and the disproval then needs no second code" "$RC" "0"
RCB2="$tmp/reason-code-batch2.jsonl"
printf '%s\n' \
  '{"id":"rc15-dis","branch":"b","head":"'"$RB_HEAD"'","model":"m","severity":"imp","file":"a.sh","line":1,"verdict":"disproved","reason":"x"}' \
  '{"id":"rc15-def","branch":"b","head":"'"$RB_HEAD"'","model":"m","severity":"imp","file":"a.sh","line":2,"verdict":"deferred","deferred_to":"ACME-1","fu_class":"polish","reason":"x"}' \
  '{"id":"rc15-fix","branch":"b","head":"'"$RB_HEAD"'","model":"m","severity":"imp","file":"a.sh","line":3,"verdict":"fixed","reason":"x"}' > "$RCBF"
OUT=$(CR_LEDGER="$RCB2" bash "$LA_REAL" finding --batch-file "$RCBF" 2>&1); RC=$?
check "RC15 a batch with uncoded disproval and deferral exits 3" "$RC" "3"
check "RC15 and refuses the uncoded disproval" "$(printf '%s' "$OUT" | grep -c 'rc15-dis: a disproved verdict needs a reason_code')" "1"
check "RC15 and refuses the uncoded deferral" "$(printf '%s' "$OUT" | grep -c 'rc15-def: a deferred verdict needs a reason_code')" "1"
check "RC15 and writes neither row" "$(grep -c 'rc15-dis\|rc15-def' "$RCB2")" "0"
check "RC15 and still writes the fixed sibling" "$(grep -c '"finding_id":"rc15-fix"' "$RCB2")" "1"
RCB3="$tmp/reason-code-batch3.jsonl"
rc16_row() { printf '{"id":"%s","branch":"b","head":"%s","model":"m","severity":"imp","file":"a.sh","line":1,"verdict":"%s","disposition_round":4,"reason":"x","text":"%s"}\n' "$1" "$RB_HEAD" "$2" "$3" > "$RCBF"; }
rc16_row rc16-none disproved "the loop never ends"
OUT=$(CR_LEDGER="$RCB3" bash "$LA_REAL" finding --batch-file "$RCBF" 2>&1); RC=$?
check "RC16 a disposition_round with no earlier disposition on the ledger is refused" "$RC" "3"
check "RC16 and says a code is needed" "$(printf '%s' "$OUT" | grep -c 'rc16-none: a disproved verdict needs a reason_code')" "1"
CR_LEDGER="$RCB3" bash "$LA_REAL" finding --branch b --head RH5 --model m --id rc16-prior --severity imp --file a.sh --line 1 --verdict disproved --reason-code duplicate --reason x --round 4 --text "the loop never ends" 2>/dev/null
rc16_row rc16-inh disproved "the loop never ends"
OUT=$(CR_LEDGER="$RCB3" bash "$LA_REAL" finding --batch-file "$RCBF" 2>&1); RC=$?
check "RC16 a re-raise of that disposition needs no new code" "$RC" "0"
check "RC16 and inherits the earlier code" "$(grep -c '"finding_id":"rc16-inh".*"reason_code":"duplicate"' "$RCB3")" "1"
rc16_row rc16-other disproved "a different claim"
OUT=$(CR_LEDGER="$RCB3" bash "$LA_REAL" finding --batch-file "$RCBF" 2>&1); RC=$?
check "RC16 a different claim does not inherit" "$RC" "3"
rc16_row rc16-verdict deferred "the loop never ends"
OUT=$(CR_LEDGER="$RCB3" bash "$LA_REAL" finding --batch-file "$RCBF" 2>&1); RC=$?
check "RC16 a different verdict does not inherit" "$RC" "3"
check "RC16 and refuses for the missing code" "$(printf '%s' "$OUT" | grep -c 'rc16-verdict: a deferred verdict needs a reason_code')" "1"
CR_LEDGER="$RCB3" bash "$LA_REAL" finding --branch b --head RH7 --model m --id rc16-reopen --severity imp --file a.sh --line 1 --verdict agreed --reason x --round 5 --text "the loop never ends" 2>/dev/null
rc16_row rc16-stale disproved "the loop never ends"
OUT=$(CR_LEDGER="$RCB3" bash "$LA_REAL" finding --batch-file "$RCBF" 2>&1); RC=$?
check "RC16 a disposition reopened in a later round is not inherited" "$RC" "3"
CR_LEDGER="$RCB3" bash "$LA_REAL" amend --head RH5 --id rc16-prior --set head=abcdef0123 --reason x >/dev/null 2>&1
CR_LEDGER="$RCB3" bash "$LA_REAL" amend --head abcdef0123 --id rc16-prior --set verdict=disproved --reason x >/dev/null 2>&1
rc16_row rc16-ruled disproved "the loop never ends"
CR_LEDGER="$RCB3" bash "$LA_REAL" finding --batch-file "$RCBF" 2>/dev/null; RC=$?
check "RC16 a later ruling on a re-keyed older row supersedes the newer row" "$RC" "0"
RCB4="$tmp/reason-code-batch4.jsonl"
printf '{"kind":"finding","branch":"b","head":"RH8","model":"m","finding_id":"rc16-old","severity":"imp","file":"a.sh","line":1,"verdict":"deferred","reason_code":"wrong","round":4,"text":"the loop never ends"}\n' > "$RCB4"
rc16_row rc16-legacy deferred "the loop never ends"
CR_LEDGER="$RCB4" bash "$LA_REAL" finding --batch-file "$RCBF" 2>/dev/null; RC=$?
check "RC16 a legacy row with a code that does not fit is still re-raised" "$RC" "0"
check "RC16 and it is written once" "$(grep -c '"finding_id":"rc16-legacy"' "$RCB4")" "1"
check "RC16 and its bad code is not copied" "$(grep '"finding_id":"rc16-legacy"' "$RCB4" | grep -c reason_code)" "0"
CR_LEDGER="$RCL" bash "$LA_REAL" finding --branch b --head RH6 --model m --id rc-17 --severity imp --file a.sh --line 1 --verdict disproved --reason-code wrong --reason x 2>/dev/null
run_la "$RCL" amend --head RH6 --id rc-17 --set verdict=deferred --set deferred_to=ACME-1 --set fu_class=polish --set class=new:rc-test --reason x
check "RC17 an earlier code that does not fit the new verdict is refused" "$RC" "2"
check "RC17 and says it is not allowed for that verdict" "$(printf '%s' "$OUT" | grep -c 'reason_code wrong is not allowed for verdict deferred')" "1"
run_la "$RCL" amend --head RH1 --id rc-inc --set increment=outside-delta --reason x
check "INCK a valid increment exits 0" "$RC" "0"
check "INCK and writes it" "$(grep -c '"increment":"outside-delta"' "$RCL")" "1"
run_la "$RCL" amend --head RH1 --id rc-inc --set increment=elsewhere --reason x
check "INCK an unknown increment exits 2" "$RC" "2"
LSL="$tmp/loop-stop.jsonl"
run_la "$LSL" loop-stop --branch b --head LH1 --stop growth --size0 18 --size 208 --ratio 1.5 --floor 100
check "LS1 a growth loop-stop exits 0" "$RC" "0"
check "LS1 and appends one row with every growth field" "$(node -e 'const r=require("fs").readFileSync(process.argv[1],"utf8").trim().split("\n").map(JSON.parse);console.log(r.length+","+[r[0].kind,r[0].branch,r[0].head,r[0].stop,r[0].size0,r[0].size,r[0].ratio,r[0].floor].join(","))' "$LSL")" "1,loop-stop,b,LH1,growth,18,208,1.5,100"
run_la "$LSL" loop-stop --branch b --head LH2 --stop repeat --key file:a.sh --heads H1,H2,H3
check "LS1 a repeat loop-stop exits 0" "$RC" "0"
check "LS1 and carries the key and the heads" "$(tail -n 1 "$LSL" | node -e 'const r=JSON.parse(require("fs").readFileSync(0,"utf8"));console.log([r.stop,r.key,r.heads.join("+")].join(","))')" "repeat,file:a.sh,H1+H2+H3"
run_la "$LSL" loop-stop --branch b --head LH3 --stop bogus
check "LS1 an unknown stop exits 2" "$RC" "2"
check "LS1 and writes no row" "$(wc -l < "$LSL" | tr -d ' ')" "2"
run_la "$LSL" loop-stop --branch b --head LH3 --stop growth --size0 18 --size 208
check "LS1 a growth row without ratio and floor exits 2" "$RC" "2"

SQL="$tmp/suggestion-check.jsonl"
sc() { OUT=$(CR_LEDGER="$SQL" bash "$LA" suggestion-check --branch b "$@" 2>&1); RC=$?; }
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H1 --model codex --id sq-1 --severity sug --file a.sh --line 3 2>/dev/null
sc --head H1 --id sq-1
check "SQ1 a code-located sug row with no qualifying row exits 3" "$RC" "3"
check "SQ1 and prints SUGGESTION-DEFER with the id and head" "$(printf '%s' "$OUT" | grep -c 'SUGGESTION-DEFER sq-1@H1')" "1"
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H1 --model codex --id sq-2 --severity imp --file a.sh --line 9 2>/dev/null
CR_LEDGER="$SQL" bash "$LA" avail --branch b --head H1 --model codex --status ok 2>/dev/null
SQLU="$tmp/suggestion-check-unsigned.jsonl"
cp "$SQL" "$SQLU"
printf '%s\n' '{"kind":"amend","ts":"2026-01-01T00:00:00Z","branch":"b","target_head":"H1","finding_id":"sq-2","artifact":"diff","perspective":"off","set":{"verdict":"fixed"},"reason":"raw"}' >> "$SQLU"
OUT=$(CR_LEDGER="$SQLU" bash "$LA" suggestion-check --branch b --head H1 --id sq-1 2>&1); RC=$?
check "SQ2 an imp row with only a raw unsigned fixed amend does not qualify" "$RC" "3"
CR_LEDGER="$SQL" bash "$LA" amend --head H1 --id sq-2 --set verdict=fixed --reason fixed 2>/dev/null
sc --head H1 --id sq-1
check "SQ2 a panel imp row with a signed fixed amend lets fixed through" "$RC" "0"
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H2 --model codex --id sq-3 --severity sug --file a.sh --line 3 2>/dev/null
sc --head H2 --id sq-3
check "SQ2 the exception is head-scoped" "$RC" "3"
CR_LEDGER="$SQL" bash "$LA" avail --branch b --head H3 --model codex --status ok 2>/dev/null
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H3 --model codex --id sq-5 --severity imp --file a.sh --line 9 --verdict fixed 2>/dev/null
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H3 --model codex --id sq-6 --severity sug --file a.sh --line 3 2>/dev/null
sc --head H3 --id sq-6
check "SQ2 a verdict carried on a finding row never qualifies" "$RC" "3"
CR_LEDGER="$SQL" bash "$LA" avail --branch b --head H5 --model codex --status ok 2>/dev/null
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H5 --model nopanel --id sq-4 --severity imp --file a.sh --line 9 2>/dev/null
CR_LEDGER="$SQL" bash "$LA" amend --head H5 --id sq-4 --set verdict=fixed --reason fixed 2>/dev/null
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H5 --model codex --id sq-9 --severity sug --file a.sh --line 3 2>/dev/null
sc --head H5 --id sq-9
check "SQ2 a model with no panel avail row never qualifies" "$RC" "3"
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H1 --model codex --id sq-7 --severity sug --file "(review body)" --line 0 2>/dev/null
sc --head H1 --id sq-7
check "SQ3 a (review body) sug row exits 0" "$RC" "0"
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H3 --model codex --id sq-8 --severity crit --file a.sh --line 3 2>/dev/null
sc --head H3 --id sq-8
check "SQ3 a crit row exits 0" "$RC" "0"
SQLM="$tmp/suggestion-check-000.jsonl"
cp "$SQL" "$SQLM"
chmod 000 "$SQLM"
if [ "$(id -u)" = 0 ]; then
  check "SQ3 a mode-000 ledger exits 2 (skipped as root)" "2" "2"
else
  OUT=$(CR_LEDGER="$SQLM" bash "$LA" suggestion-check --branch b --head H1 --id sq-1 2>&1); RC=$?
  check "SQ3 a mode-000 ledger exits 2" "$RC" "2"
fi
chmod 600 "$SQLM"
mkdir -p "$tmp/nokey-home" "$tmp/badkey-home/.config/himmel"
printf 'not-a-key\n' > "$tmp/badkey-home/.config/himmel/go-hmac.key"
OUT=$(HOME="$tmp/nokey-home" CR_LEDGER="$SQL" bash "$LA" suggestion-check --branch b --head H1 --id sq-1 2>&1); RC=$?
check "SQ3 with no GO key the signed exception is closed" "$RC" "3"
OUT=$(HOME="$tmp/badkey-home" CR_LEDGER="$SQL" bash "$LA" suggestion-check --branch b --head H1 --id sq-1 2>&1); RC=$?
check "SQ3 with a GO key that is not 64 hex the verb exits 2" "$RC" "2"
sc --head H1 --id no-such
check "SQ4 an unknown id with no candidate flags exits 2" "$RC" "2"
check "SQ4 and says unknown finding" "$(printf '%s' "$OUT" | grep -c 'unknown finding')" "1"
sc --head H9 --id no-such --severity sug --file a.sh
check "SQ4 the candidate form sug with no row exits 3" "$RC" "3"
sc --head H9 --id no-such --severity imp --file a.sh
check "SQ4 the candidate form imp with no row exits 0" "$RC" "0"
sc --head H9 --id no-such --severity sug
check "SQ4 a candidate with only one flag is an unknown finding" "$RC" "2"
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H4 --model codex --id x --severity sug --file a.sh --line 3 --perspective off 2>/dev/null
CR_LEDGER="$SQL" bash "$LA" finding --branch b --head H4 --model codex --id x --severity imp --file a.sh --line 3 --perspective on 2>/dev/null
sc --head H4 --id x --perspective off
check "SQ4 perspective off is the sug row" "$RC" "3"
sc --head H4 --id x --perspective on
check "SQ4 perspective on is the imp row" "$RC" "0"
sc --head H4 --id x --perspective off --severity imp --file a.sh
check "SQ4 candidate flags never override an existing sug row" "$RC" "3"
check "SQ4 the verb writes nothing to the ledger" "$(grep -c '"kind":"suggestion-check"' "$SQL")" "0"
SQLA="$tmp/suggestion-check-avail.jsonl"
cp "$SQL" "$SQLA"
CR_LEDGER="$SQLA" bash "$LA" avail --branch b --head H1 --model codex --status unavailable --reason certify-refused 2>/dev/null
OUT=$(CR_LEDGER="$SQLA" bash "$LA" suggestion-check --branch b --head H1 --id sq-1 2>&1); RC=$?
check "SQ2 a later certify-refused avail row closes the exception (last row wins)" "$RC" "3"
mkdir -p "$tmp/sc-noaccess"
cp "$SQL" "$tmp/sc-noaccess/ledger.jsonl"
chmod 000 "$tmp/sc-noaccess"
if [ "$(id -u)" = 0 ]; then
  check "SQ3 a ledger in an unreadable directory exits 2 (skipped as root)" "2" "2"
else
  OUT=$(CR_LEDGER="$tmp/sc-noaccess/ledger.jsonl" bash "$LA" suggestion-check --branch b --head H9 --id no-such --severity imp --file a.sh 2>&1); RC=$?
  check "SQ3 a ledger in an unreadable directory exits 2 even for a candidate that would pass" "$RC" "2"
  check "SQ3 and names the failing-closed read, not an unknown finding" "$(printf '%s' "$OUT" | grep -c 'failing closed')" "1"
fi
chmod 700 "$tmp/sc-noaccess"

FL="$HERE/claude-floor.mjs"
mkdir -p "$HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
H40=$(printf 'a%.0s' $(seq 40)); G40=$(printf 'c%.0s' $(seq 40))
st() { printf '{"station":{"id":"%s"}}' "$1" > "$HOME/.himmel/config.json"; }
st overlord
REPO3="$tmp/repo3"; git init -q "$REPO3"
la3() { (cd "$REPO3" && CR_LEDGER="$S" bash "$LA" "$@" >/dev/null 2>"$tmp/la3.err"); }
S="$tmp/s1.jsonl"; : > "$S"
la3 finding --branch b --head "$H40" --model codex --id s-1 --severity imp --file a.sh --line 1 --verdict "" --text "claim one"
la3 avail --branch b --head "$H40" --model codex --status ok
la3 finding --branch b --head "$H40" --model codex --id s-1 --severity imp --file a.sh --line 1 --verdict agreed --text "claim one"
la3 lineage --branch b --source t --kind-of none --actor chief --family unknown
check "S1 every created kind carries the station" "$(grep -c '"station_id":"overlord"' "$S")" "$(wc -l < "$S" | tr -d ' ')"
check "S1 the lineage row is created" "$(grep -c '"kind":"lineage"' "$S")" "1"
pairid=$(printf '%032d' 1)
la3 pair --branch b --head "$H40" --run "$pairid" --scope blast --result incomplete --reason unfinished
check "S1 the pair row is stamped" "$(grep '"kind":"pair"' "$S" | grep -c '"station_id":"overlord"')" "1"

st 'Bad_ID'
BD="$tmp/absent-dir/ledger.jsonl"
for w in "lineage --branch b --source t --kind-of none --actor chief --family unknown" "pair --branch b --head $H40 --run $pairid --scope blast --result incomplete --reason unfinished" "finding --branch b --head $H40 --model m --id z --severity imp --file a --line 1 --verdict agreed"; do
  # shellcheck disable=SC2086
  (cd "$REPO3" && CR_LEDGER="$BD" bash "$LA" $w >/dev/null 2>&1); rc=$?
  check "S1 invalid id exits 2 (${w%% *})" "$rc" "2"
done
check "S1 nothing created for an invalid id" "$([ -e "$tmp/absent-dir" ] && echo y || echo n)" "n"
cp "$S" "$tmp/s1.before"
la3 avail --branch b --head "$H40" --model x --status ok; check "S1 an invalid id leaves a populated ledger byte-identical" "$(cmp -s "$S" "$tmp/s1.before" && echo same)" "same"
st overlord
n=$(wc -l < "$S" | tr -d ' ')
la3 finding --branch b --head "$H40" --model codex --id s-1 --severity imp --file a.sh --line 1 --verdict agreed --text "claim one"
check "S1 an identical retry adds nothing" "$(wc -l < "$S" | tr -d ' ')" "$n"
sed 's/"station_id":"overlord"/"station_id":"mac-mini"/g' "$S" > "$tmp/s2.jsonl"
(cd "$REPO3" && CR_LEDGER="$tmp/s2.jsonl" bash "$LA" finding --branch b --head "$H40" --model codex --id s-1 --severity imp --file a.sh --line 1 --verdict agreed --text "claim one" >/dev/null 2>&1); rc=$?
check "S1 a retry against an imported prior is a no-op" "$rc:$(wc -l < "$tmp/s2.jsonl" | tr -d ' ')" "0:$n"
(cd "$REPO3" && CR_LEDGER="$tmp/s2.jsonl" bash "$LA" finding --branch b --head "$H40" --model codex --id s-1 --severity sug --file a.sh --line 1 --verdict agreed --text "claim one" >/dev/null 2>&1); rc=$?
check "S1 a content change still exits 3" "$rc" "3"

MK="$tmp/keys-mac"; OK_="$tmp/keys-ov"
st mac-mini; CR_FLOOR_KEY_DIR="$MK" node "$FL" init-key >/dev/null
st overlord; CR_FLOOR_KEY_DIR="$OK_" node "$FL" init-key >/dev/null
mkdir -p "$OK_/trusted"; cp "$MK/signing.pub" "$OK_/trusted/mac-mini.pub"

mk_artifact() {
  CR_FLOOR_KEY_DIR="$2" node -e '
const fs=require("fs"); const [f,h]=process.argv.slice(1);
fs.writeFileSync(f+".a", JSON.stringify({schema:2,head:h,base:"b".repeat(40),diff_hash:"d",session_id:"s",dispatch_id:"x",findings:[]}));
fs.writeFileSync(f+".r", JSON.stringify({id:"x",status:"completed",outcome:{is_error:false,session_id:"s"}}));' "$1" "$3"
  st mac-mini; CR_FLOOR_KEY_DIR="$2" node "$FL" sign "$1.a" "$1.r" > "$1"; st overlord
}
raw() { printf '{"kind":"avail","branch":"%s","head":"%s","model":"%s","status":"ok","station_id":"mac-mini"}\n' "$1" "$2" "$3" >> "$MS"; }

mac_dir="$tmp/mac"; ov_dir="$tmp/ov"; mkdir -p "$mac_dir/cr-floor" "$ov_dir"
MS="$mac_dir/cr-critic-scores.jsonl"; OS_="$ov_dir/cr-critic-scores.jsonl"
mac() { st mac-mini; (cd "$REPO3" && CR_LEDGER="$MS" bash "$LA" "$@" >/dev/null 2>&1); local r=$?; st overlord; return "$r"; }
ov() { (cd "$REPO3" && CR_LEDGER="$OS_" bash "$LA" "$@"); }
exp() { st mac-mini; CR_FLOOR_KEY_DIR="$MK" node "$FL" bundle-export "$1" "$2" "$MS" "$3" 2>"$tmp/exp.err"; local r=$?; st overlord; return "$r"; }
imp() { CR_FLOOR_KEY_DIR="$OK_" ov station-import --bundle "$1" >"$tmp/imp.out" 2>"$tmp/imp.err"; }
ver() { CR_FLOOR_KEY_DIR="$OK_" node "$FL" bundle-verify "$1" >"$tmp/ver.out" 2>"$tmp/ver.err"; }
rowscheck() { CR_FLOOR_KEY_DIR="$OK_" node "$FL" bundle-rows-check "$OS_" "$ov_dir" "$1" "$2" >"$tmp/rc.out" 2>"$tmp/rc.err"; }
snap() { (cd "$1" && find . -type f -exec cksum {} + | sort) ; }

: > "$MS"
mac avail --branch b --head "$H40" --model codex --status ok
mac avail --branch other --head "$G40" --model codex --status ok
raw y "${H40:0:7}" glm
raw y "${H40:0:6}" qwen
exp "$H40" zz "$tmp/x.bundle"
check "E export picks exact and 7-char-prefix heads, not others" "$(jq -r '.rows[]|fromjson|.model' "$tmp/x.bundle" | tr '\n' ,)" "codex,glm,"
check "E export names the station and trust file" "$(grep -c 'trusted/mac-mini.pub' "$tmp/exp.err")" "1"
exp "$H40" other "$tmp/x2.bundle"
check "E export picks branch-only rows" "$(jq -r '.rows|length' "$tmp/x2.bundle")" "3"

: > "$MS"
mac finding --branch X --head "$G40" --model codex --id mv-1 --severity imp --file a --line 1 --verdict agreed --text moved
exp "$H40" zz "$tmp/m0.bundle"; check "E the unmoved finding is not exported" "$(jq -r '.rows|length' "$tmp/m0.bundle")" "0"
mac amend --branch X --head "$G40" --id mv-1 --set head="$H40" --reason move
exp "$H40" zz "$tmp/m.bundle"; check "E a moved finding exports with its amend" "$(jq -r '.rows|length' "$tmp/m.bundle")" "2"

: > "$MS"
mac avail --branch C --head "$H40" --model claude-floor --status ok
mac avail --branch B --head "$H40" --model claude-floor --status unavailable --reason record-failed
exp "$G40" B "$tmp/order.bundle"
check "E order closure carries both events in source order" "$(jq -r '.rows[]|fromjson|.status' "$tmp/order.bundle" | tr '\n' ,)" "ok,unavailable,"

printf '{"kind":"judge-go","branch":"b","head":"%s","station_id":"mac-mini"}\n' "$H40" >> "$MS"
exp "$H40" b "$tmp/j.bundle"; check "E judge-go rows are skipped" "$(grep -c judge-go "$tmp/j.bundle")" "0"
mac lineage --branch b --source t --kind-of none --actor chief --family unknown
check "E the station has an author entry" "$(grep -c '"kind":"lineage"' "$MS")" "1"
exp "$H40" b "$tmp/l.bundle"; check "E author entries are skipped, the review rows stay" "$?:$(grep -c lineage "$tmp/l.bundle"):$(jq -r '.rows|length' "$tmp/l.bundle")" "0:0:2"
printf '{"kind":"avail","branch":"b","head":"%s","model":"m","status":"ok"}\n' "$H40" >> "$MS"
exp "$H40" b "$tmp/leg.bundle"; check "E an unstamped in-scope row refuses the export" "$?" "1"

: > "$MS"
mac avail --branch b --head "$H40" --model codex --status ok
mac avail --branch b --head "$H40" --model glm --status ok
mac avail --branch b --head "$H40" --model qwen --status ok
mk_artifact "$mac_dir/cr-floor/$H40.json" "$MK" "$H40"; rm -f "$mac_dir/cr-floor/"*.a "$mac_dir/cr-floor/"*.r
exp "$H40" b "$tmp/A.bundle"
ver "$tmp/A.bundle"; check "I9 bundle-verify success line" "$?:$(cat "$tmp/ver.out")" "0:bundle verified: station mac-mini, key $(jq -r .stamp.key_id "$tmp/A.bundle"), head ${H40:0:8}, 3 rows, artifact yes"

refuse() {
  local name="$1" file="$2" want="$3" before
  before="$(snap "$ov_dir")"
  ver "$file"; check "R $name verify rc" "$?" "1"
  check "R $name reason" "$(grep -c -e "$want" "$tmp/ver.err")" "1"
  imp "$file"; check "R $name import rc" "$?" "2"
  check "R $name writes nothing" "$(snap "$ov_dir")" "$before"
}
resign() {
  CR_FLOOR_KEY_DIR="$MK" KEYF="$MK/signing.key" IN="$1" OUT="$2" EXPR="$3" node -e '
const fs=require("fs"), c=require("crypto"), e=process.env;
const b=JSON.parse(fs.readFileSync(e.IN,"utf8")); eval(e.EXPR);
const h=(s)=>c.createHash("sha256").update(s).digest("hex");
const p=Buffer.from(JSON.stringify(["himmel-station-bundle/v1",b.station_id,b.head,b.branch,h(b.rows.join("\n")),b.artifact===null?null:h(JSON.stringify(b.artifact)+"\n")]));
b.stamp.sig=c.sign(null,p,c.createPrivateKey(fs.readFileSync(e.KEYF))).toString("base64");
fs.writeFileSync(e.OUT, JSON.stringify(b)+"\n");'
}
: > "$OS_"
printf '{' > "$tmp/bad.bundle"; refuse "raw parse" "$tmp/bad.bundle" "does not parse as JSON"
resign "$tmp/A.bundle" "$tmp/b2" 'b.station_id="Bad_ID"'; refuse "station invalid" "$tmp/b2" "station is invalid"
resign "$tmp/A.bundle" "$tmp/b3" 'b.station_id="overlord"'; refuse "station local" "$tmp/b3" "is this station"
resign "$tmp/A.bundle" "$tmp/b4" 'b.station_id="other"'; refuse "no trust file" "$tmp/b4" "no trust file"
resign "$tmp/A.bundle" "$tmp/b5" 'b.stamp.key_id="0000"'; refuse "key id" "$tmp/b5" "does not match the trusted key"
jq -c '.rows[0] |= sub("codex";"codey")' "$tmp/A.bundle" > "$tmp/b6"; refuse "edited after signing" "$tmp/b6" "signature does not verify"
resign "$tmp/A.bundle" "$tmp/b7" 'b.rows.push("{nope")'; refuse "unparseable row" "$tmp/b7" "does not parse\$"
resign "$tmp/A.bundle" "$tmp/b8" 'b.rows[1]=b.rows[1].replace("mac-mini","other")'; refuse "other station row" "$tmp/b8" "another station_id"
resign "$tmp/A.bundle" "$tmp/b9" 'b.rows.push(JSON.stringify({kind:"avail",head:"f".repeat(40),branch:"q",station_id:"mac-mini"}))'; refuse "out of scope" "$tmp/b9" "out of scope"
resign "$tmp/A.bundle" "$tmp/b9j" 'b.rows.push(JSON.stringify({kind:"judge-go",head:b.head,station_id:"mac-mini"}))'; refuse "excluded kind" "$tmp/b9j" "out of scope"
resign "$tmp/A.bundle" "$tmp/b9l" 'b.rows.push(JSON.stringify({kind:"lineage",branch:b.branch,station_id:"mac-mini"}))'; refuse "author entry" "$tmp/b9l" "excluded kind"
resign "$tmp/A.bundle" "$tmp/b10" 'b.artifact.head="f".repeat(40)'; refuse "artifact head" "$tmp/b10" "artifact head is not"
resign "$tmp/A.bundle" "$tmp/b11" 'delete b.artifact.stamp'; refuse "artifact unstamped" "$tmp/b11" "stamp is missing or from another"
resign "$tmp/A.bundle" "$tmp/b11o" 'b.artifact.stamp.station_id="other"'; refuse "artifact foreign stamp" "$tmp/b11o" "stamp is missing or from another"
resign "$tmp/A.bundle" "$tmp/b12" 'b.artifact.findings=[{x:1}]'; refuse "artifact edited" "$tmp/b12" "stamp signature does not verify"
resign "$tmp/A.bundle" "$tmp/bm" 'b.station_id="Bad_ID"; b.rows.push("{nope")'; refuse "earliest fault wins" "$tmp/bm" "station is invalid"

printf '{"kind":"avail","head":"%s","model":"z","status":"ok","station_id":"overlord"}\n' "$H40" > "$OS_"
BATCH="$tmp/batch.ops"
for order in first last; do
  if [ "$order" = first ]; then printf '["station-import","--bundle","%s"]\n["avail","--branch","b","--head","%s","--model","bm","--status","ok"]\n' "$tmp/A.bundle" "$H40" > "$BATCH"
  else printf '["avail","--branch","b","--head","%s","--model","bm","--status","ok"]\n["station-import","--bundle","%s"]\n' "$H40" "$tmp/A.bundle" > "$BATCH"; fi
  before="$(snap "$ov_dir")"
  CR_FLOOR_KEY_DIR="$OK_" ov batch --ops-file "$BATCH" >/dev/null 2>"$tmp/batch.err"; check "B batch with station-import $order exits 2" "$?" "2"
  check "B batch $order names a malformed row" "$(grep -c 'malformed batch row' "$tmp/batch.err")" "1"
  check "B batch $order writes nothing" "$(snap "$ov_dir")" "$before"
done

st overlord
NOD="$tmp/nodir/ledger.jsonl"
(cd "$REPO3" && CR_LEDGER="$NOD" CR_FLOOR_KEY_DIR="$OK_" bash "$LA" station-import --bundle "$tmp/A.bundle" >/dev/null 2>&1); check "D station-import into a missing directory exits 2" "$?" "2"
(cd "$REPO3" && CR_LEDGER="$NOD" CR_FLOOR_KEY_DIR="$OK_" node "$FL" bundle-import "$tmp/A.bundle" >/dev/null 2>&1); check "D bundle-import passes the status through" "$?" "2"
check "D no path is created" "$([ -e "$tmp/nodir" ] && echo y || echo n)" "n"

reset_ov() { rm -rf "$ov_dir"; mkdir -p "$ov_dir"; : > "$OS_"; }
reset_ov
printf '{"kind":"avail","head":"%s","model":"own","status":"ok","station_id":"overlord"}\n' "$H40" > "$OS_"
imp "$tmp/A.bundle"; check "P publication rc" "$?" "0"
check "P rows land byte for byte, local rows keep their station" "$(grep -c '"station_id":"mac-mini"' "$OS_"):$(grep -c '"station_id":"overlord"' "$OS_")" "3:1"
check "P imported rows are the bundle's bytes" "$(tail -n 3 "$OS_")" "$(jq -r '.rows[]' "$tmp/A.bundle")"  # read-sink-ok: fixture ledger this test creates
check "P the outcome line" "$(cat "$tmp/imp.out")" "imported mac-mini bundle for ${H40:0:8}: 3 rows (0 already present), floor artifact written"
before="$(snap "$ov_dir")"
imp "$tmp/A.bundle"; check "P a repeat import changes nothing" "$?:$(snap "$ov_dir")" "0:$before"
check "P a repeat reports the replay" "$(cat "$tmp/imp.out")" "imported mac-mini bundle for ${H40:0:8}: 3 rows (3 already present), floor artifact already present"
reset_ov; jq -r '.rows[0],.rows[1]' "$tmp/A.bundle" > "$OS_"
imp "$tmp/A.bundle"; check "P a partial replay imports the rest" "$(grep -c . "$OS_"):$(grep -c '(2 already present)' "$tmp/imp.out")" "3:1"
reset_ov; mkdir -p "$ov_dir/cr-floor"; echo '{}' > "$ov_dir/cr-floor/$H40.json"; before="$(snap "$ov_dir")"
imp "$tmp/A.bundle"; check "P an artifact clash exits 2 and writes nothing" "$?:$(snap "$ov_dir")" "2:$before"
reset_ov; before="$(snap "$ov_dir")"
HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT=post-preflight-artifact imp "$tmp/A.bundle"; check "P an artifact appearing after preflight exits 2" "$?" "2"
check "P and leaves no journal, tmp or row" "$(find "$ov_dir" -name '*.tmp.*' -o -name .pending.json | wc -l | tr -d ' '):$(wc -c < "$OS_" | tr -d ' ')" "0:0"  # read-sink-ok: fixture ledger this test creates
resign "$tmp/A.bundle" "$tmp/noart" 'b.artifact=null'
reset_ov; imp "$tmp/noart"; check "P a bundle with no artifact imports" "$?:$(grep -c 'floor artifact none' "$tmp/imp.out")" "0:1"

for f in artifact bundle journal-append; do
  reset_ov; HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT=$f imp "$tmp/A.bundle"; check "F $f exits 5" "$?" "5"
  check "F $f leaves the publish journal, no row, no lock" "$(jq -r .phase "$ov_dir/cr-station/.pending.json"):$(wc -c < "$OS_" | tr -d ' '):$([ -e "$ov_dir/cr-station.import.lock" ] && echo l)" "publish:0:"  # read-sink-ok: fixture ledger this test creates
  imp "$tmp/A.bundle"; check "F $f rerun resumes to one copy" "$?:$(grep -c . "$OS_"):$([ -e "$ov_dir/cr-station/.pending.json" ] && echo p)" "0:3:"
done
reset_ov; HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT=journal imp "$tmp/A.bundle"; check "F journal exits 5 with nothing published" "$?:$(find "$ov_dir" -type f ! -name cr-critic-scores.jsonl | wc -l | tr -d ' ')" "5:0"

reset_ov; mkdir "$ov_dir/cr-station.import.lock"; before="$(snap "$ov_dir")"
imp "$tmp/A.bundle"; check "L a held lock exits 2 and names it" "$?:$(grep -c cr-station.import.lock "$tmp/imp.err")" "2:1"
check "L and says how to clear a stale lock" "$(grep -c "rmdir $ov_dir/cr-station.import.lock" "$tmp/imp.err")" "1"
check "L and touches nothing" "$(snap "$ov_dir"):$([ -d "$ov_dir/cr-station.import.lock" ] && echo held)" "$before:held"
rmdir "$ov_dir/cr-station.import.lock"; imp "$tmp/A.bundle"; check "L a retry after release succeeds" "$?" "0"
reset_ov; mkdir "$ov_dir/cr-station.readers"; : > "$ov_dir/cr-station.readers/$$"
imp "$tmp/A.bundle"; check "L a live reader refuses" "$?:$(grep -c 'item-4 evaluation in progress' "$tmp/imp.err"):$(wc -c < "$OS_" | tr -d ' ')" "2:1:0"  # read-sink-ok: fixture ledger this test creates
rm "$ov_dir/cr-station.readers/$$"; : > "$ov_dir/cr-station.readers/999999999"
imp "$tmp/A.bundle"; check "L a dead reader is ignored" "$?" "0"
reset_ov
(CR_FLOOR_KEY_DIR="$OK_" ov station-import --bundle "$tmp/A.bundle" >/dev/null 2>&1) & par1=$!
(CR_FLOOR_KEY_DIR="$OK_" ov station-import --bundle "$tmp/A.bundle" >/dev/null 2>&1) & par2=$!
wait "$par1"; wait "$par2"
imp "$tmp/A.bundle"; check "L parallel imports leave each row once after a retry" "$?:$(grep -c . "$OS_")" "0:3"

strict() { node -e 'require("fs").readFileSync(process.argv[1],"utf8").split("\n").filter(Boolean).forEach(JSON.parse)' "$1" 2>/dev/null; echo $?; }
row1=$(jq -r '.rows[0]' "$tmp/A.bundle"); cut=$(( ${#row1} + 10 ))
reset_ov; HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT=append:$cut imp "$tmp/A.bundle"; check "V an interrupted import exits 6" "$?" "6"
check "V the journal records digest, offset and block" "$(jq -r '[.phase, .offset, (.digest|length), (.block|length>0)]|@csv' "$ov_dir/cr-station/.pending.json")" '"append",0,64,true'
resign "$tmp/A.bundle" "$tmp/B.bundle" 'b.branch="zz"'
before="$(snap "$ov_dir")"
imp "$tmp/B.bundle"; check "V a different bundle is refused while pending" "$?:$(grep -c 'is pending' "$tmp/imp.err"):$(snap "$ov_dir")" "2:1:$before"
cp "$ov_dir/cr-station/.pending.json" "$tmp/j.keep"
HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT=append:5 imp "$tmp/A.bundle"; check "V a short recovery exits 6 and keeps the journal" "$?:$(cmp -s "$tmp/j.keep" "$ov_dir/cr-station/.pending.json" && echo same)" "6:same"
HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT=append:5 imp "$tmp/A.bundle"; check "V a second short recovery exits 6" "$?" "6"
echo '{"x":1}' > "$ov_dir/cr-floor/$H40.json"
imp "$tmp/A.bundle"; check "V a full recovery exits 0" "$?:$(grep -c 'recovered mac-mini bundle' "$tmp/imp.out")" "0:1"
check "V each row is present once and the ledger parses" "$(grep -c . "$OS_"):$(sort "$OS_" | uniq -d | wc -l | tr -d ' '):$(strict "$OS_")" "3:0:0"
check "V the newer artifact is left alone" "$(cat "$ov_dir/cr-floor/$H40.json")" '{"x":1}'
reset_ov; HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT=append:$cut imp "$tmp/A.bundle"; echo '{"z":1}' >> "$OS_"; before="$(snap "$ov_dir")"
imp "$tmp/A.bundle"; check "V foreign bytes exit 7 and write nothing" "$?:$(grep -c 'ledger recovery required' "$tmp/imp.err"):$(snap "$ov_dir")" "7:1:$before"
reset_ov; printf 'x\n' > "$OS_"; HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT=append:$cut imp "$tmp/A.bundle"; : > "$OS_"
imp "$tmp/A.bundle"; check "V a truncated ledger exits 7" "$?" "7"

local_row='{"kind":"avail","head":"z","model":"own","status":"ok","station_id":"overlord"}'
expect="$local_row
$(jq -r '.rows[]' "$tmp/A.bundle")"
reset_ov; printf '%s' "$local_row" > "$OS_"; imp "$tmp/A.bundle"
check "N a missing final newline is completed" "$(cat "$OS_")" "$expect"  # read-sink-ok: fixture ledger this test creates
reset_ov; printf '%s' "$local_row" > "$OS_"
blocklen=$(( $(printf '%s\n' "$(jq -r '.rows[]' "$tmp/A.bundle")" | wc -c) + 1 ))
HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT=append:$((blocklen - 1)) imp "$tmp/A.bundle"; check "N one byte short exits 6" "$?" "6"
imp "$tmp/A.bundle"; check "N the rerun appends the last byte" "$?:$([ -e "$ov_dir/cr-station/.pending.json" ] && echo p)" "0:"
ov avail --branch b --head "$G40" --model fresh --status ok >/dev/null 2>&1
check "N five records parse once each" "$(grep -c . "$OS_"):$(strict "$OS_")" "5:0"
reset_ov; HIMMEL_TEST_FIXTURE=1 CR_IMPORT_FAULT=append:$(( ${#row1} + 1 )) imp "$tmp/A.bundle"; check "N a row-boundary cut exits 6 and parses" "$?:$(strict "$OS_")" "6:0"
imp "$tmp/A.bundle"; check "N and recovers" "$?:$(grep -c . "$OS_")" "0:3"

: > "$MS"; rm -f "$mac_dir/cr-floor/$H40.json"
mac avail --branch C --head "$H40" --model claude-floor --status ok
mac avail --branch B --head "$H40" --model claude-floor --status unavailable --reason record-failed
exp "$G40" B "$tmp/XB.bundle"; exp "$H40" C "$tmp/HC.bundle"
for order in "XB HC" "HC XB"; do
  reset_ov
  for n_ in $order; do imp "$tmp/$n_.bundle" || echo "import $n_ failed: $(cat "$tmp/imp.err")"; done
  check "O import order $order ends in source order" "$(jq -r .status "$OS_" | tr '\n' ,)" "ok,unavailable,"
done
resign "$tmp/XB.bundle" "$tmp/old.bundle" 'b.rows=[b.rows[1]]'
reset_ov; imp "$tmp/old.bundle"; before="$(snap "$ov_dir")"
imp "$tmp/HC.bundle"; check "O a reorder is refused" "$?:$(grep -c 'bundle row 1' "$tmp/imp.err"):$(snap "$ov_dir")" "2:1:$before"

: > "$MS"
mac avail --branch C --head "$H40" --model codex --status unavailable --reason quota-5h
mac avail --branch C --head "$H40" --model claude-floor --status ok
mac avail --branch B --head "$H40" --model claude-floor --status unavailable --reason record-failed
exp "$G40" B "$tmp/PX.bundle"; exp "$H40" C "$tmp/PH.bundle"
reset_ov; imp "$tmp/PX.bundle"; before="$(snap "$ov_dir")"
imp "$tmp/PH.bundle"; check "O cross-model overlap refuses in one order" "$?:$(grep -c 'bundle row 1' "$tmp/imp.err"):$(snap "$ov_dir")" "2:1:$before"
reset_ov; imp "$tmp/PH.bundle"; imp "$tmp/PX.bundle"; check "O and imports in the other" "$?" "0"

reset_ov
printf '{"kind":"avail","branch":"q","head":"%s","target_head":"%s","model":"m","status":"ok","station_id":"mac-mini"}\n' "$G40" "$H40" > "$OS_"
rowscheck "$H40" zz; check "C target_head-only foreign row is uncovered (cause 2)" "$?:$(grep -c 'mac-mini: 1 row(s), no stored bundle' "$tmp/rc.out")" "1:1"
printf '{"kind":"avail","branch":"q","head":"%s","model":"m","status":"ok","station_id":"mac-mini"}\n' "${H40:0:6}" > "$OS_"
rowscheck "$H40" zz; check "C a 6-character prefix is out of scope" "$?:$(cat "$tmp/rc.out")" "0:covered: no foreign-station rows"
printf '{"kind":"avail","branch":"q","head":"%s","model":"m","status":"ok","station_id":"Bad_ID"}\n' "$H40" > "$OS_"
rowscheck "$H40" zz; check "C an invalid station_id fails" "$?:$(cat "$tmp/rc.out")" "1:1 row(s) with an invalid station_id"
printf '{"kind":"avail","branch":"q","head":"%s","model":"m","status":"ok","station_id":7}\n' "$H40" > "$OS_"
rowscheck "$H40" zz; check "C a numeric station_id fails" "$?" "1"
reset_ov; imp "$tmp/A.bundle"; rowscheck "$H40" b
check "I9 covered line" "$?:$(cat "$tmp/rc.out")" "0:covered: mac-mini 3 rows, key $(jq -r .stamp.key_id "$tmp/A.bundle")"
printf '{"kind":"judge-go","branch":"b","head":"%s","station_id":"mac-mini"}\n' "$H40" >> "$OS_"
rowscheck "$H40" b; check "C a foreign judge-go row is never covered (cause 4)" "$?:$(grep -c 'not in any verified bundle' "$tmp/rc.out")" "1:1"
mv "$OK_/trusted/mac-mini.pub" "$tmp/pub.off"; rowscheck "$H40" b; check "C no trust file (cause 1)" "$?:$(grep -c 'no trust file' "$tmp/rc.out")" "1:1"; mv "$tmp/pub.off" "$OK_/trusted/mac-mini.pub"
reset_ov; imp "$tmp/A.bundle"; f="$(find "$ov_dir/cr-station" -name '*.json' | head -n 1)"; sed -i.bak 's/codex/codey/' "$f"; rm -f "$f.bak"
rowscheck "$H40" b; check "C a damaged stored bundle (cause 3)" "$?:$(grep -c 'stored bundle refused' "$tmp/rc.out")" "1:1"
rowscheck "$H40" b >/dev/null; rm -f "$OS_"; rowscheck "$H40" b; check "C an unreadable ledger exits 2" "$?" "2"

PB="$tmp/pushback.jsonl"; : > "$PB"
CR_LEDGER="$PB" bash "$LA" finding --branch b --head PB1 --model m --id pb-1 --severity imp --file f --line 3 --verdict pushback --reason-code wrong --reason "scripts/cr/x.sh:42 already guards the null case" 2>/dev/null
check "pushback with a file:line counter-proof is recorded" "$?:$(grep -c '"verdict":"pushback"' "$PB")" "0:1"
CR_LEDGER="$PB" bash "$LA" finding --branch b --head PB1 --model m --id pb-2 --severity crit --file f --line 4 --verdict pushback --reason-code wrong --reason 'ran cmd: bash t.sh and it exits 0' 2>/dev/null
check "pushback with a cmd: command is recorded" "$?:$(grep -c '"verdict":"pushback"' "$PB")" "0:2"
CR_LEDGER="$PB" bash "$LA" finding --branch b --head PB1 --model m --id pb-3 --severity imp --file f --line 5 --verdict pushback --reason-code wrong --reason "this is simply wrong" 2>"$tmp/pb3.err"
check "hand-wavy pushback is refused and writes nothing" "$?:$(grep -c '"verdict":"pushback"' "$PB"):$(grep -c 'concrete counter-evidence' "$tmp/pb3.err")" "2:2:1"
CR_LEDGER="$PB" bash "$LA" finding --branch b --head PB1 --model m --id pb-4 --severity imp --file f --line 6 --verdict pushback --reason-code wrong 2>/dev/null
check "pushback with no reason is refused" "$?" "2"
CR_LEDGER="$PB" bash "$LA" finding --branch b --head PB1 --model m --id pb-5 --severity imp --file f --line 7 --verdict pushback --reason-code polish --reason "scripts/cr/x.sh:42" 2>/dev/null
check "pushback with a reason_code it does not allow is refused" "$?" "2"
CR_LEDGER="$PB" bash "$LA" finding --branch b --head PB1 --model m --id pb-6 --severity imp --file f --line 8 --verdict agreed 2>/dev/null
CR_LEDGER="$PB" bash "$LA" amend --branch b --head PB1 --id pb-6 --set verdict=pushback --set reason_code=wrong --reason "by inspection" 2>/dev/null
check "amend to pushback without evidence is refused" "$?" "2"
CR_LEDGER="$PB" bash "$LA" amend --branch b --head PB1 --id pb-6 --set verdict=pushback --set reason_code=wrong --set reason="by inspection" --reason 'see scripts/cr/x.sh:42' 2>/dev/null
check "amend: evidence only in the amend's own --reason, not the finding's reason, is refused" "$?" "2"
CR_LEDGER="$PB" bash "$LA" amend --branch b --head PB1 --id pb-6 --set verdict=pushback --set reason_code=wrong --set reason="the value is null" --reason "x" 2>/dev/null
check "amend: a lone inline identifier is not evidence" "$?" "2"
CR_LEDGER="$PB" bash "$LA" amend --branch b --head PB1 --id pb-6 --set verdict=pushback --set reason_code=wrong --set reason="rg -n guard shows scripts/cr/x.sh:42" --reason "x" 2>/dev/null
check "amend to pushback with evidence in the finding's reason is accepted" "$?" "0"
check "the accepted amend persists the counter-evidence as the finding's reason" "$(grep -c 'rg -n guard shows scripts/cr/x.sh:42' "$PB")" "1"
CR_LEDGER="$PB" bash "$LA" finding --branch b --head PB1 --model m --id pb-9 --severity imp --file f --line 9 --verdict pushback --reason-code wrong --reason "cmd: null" 2>/dev/null
check "cmd: with a lone word is refused" "$?" "2"
CR_LEDGER="$PB" bash "$LA" finding --branch b --head PB1 --model m --id pb-10 --severity imp --file f --line 10 --verdict pushback --reason-code wrong --reason "ran cmd: scripts/cr/test-x.sh and it passed" 2>/dev/null
check "an argument-free executed script is accepted" "$?" "0"
CR_LEDGER="$PB" bash "$LA" finding --branch b --head PB1 --model m --id pb-11 --severity imp --file f --line 11 --verdict pushback --reason-code wrong --reason "ci/build-Dockerfile:42 says so" 2>/dev/null
check "a Dockerfile suffix on another name is refused" "$?" "2"
PBB="$tmp/pushback-batch-rows.jsonl"
PBH=$(printf 'b%.0s' $(seq 1 40))
printf '{"branch":"b","head":"%s","model":"m","id":"pb-7","severity":"imp","file":"f","line":1,"verdict":"pushback","reason_code":"wrong","reason":"no evidence here"}\n{"branch":"b","head":"%s","model":"m","id":"pb-8","severity":"imp","file":"f","line":2,"verdict":"pushback","reason_code":"wrong","reason":"see scripts/cr/x.sh:42"}\n' "$PBH" "$PBH" > "$PBB"
CR_LEDGER="$PB" bash "$LA" finding --batch-file "$PBB" 2>"$tmp/pbb.err"
pbb_rc=$?
check "batch pushback: a partial refusal exits 3" "$pbb_rc" "3"
check "batch pushback: the evidence-free row is refused, the evidenced row written" "$(grep -c '"finding_id":"pb-7"' "$PB"):$(grep -c '"finding_id":"pb-8"' "$PB"):$(grep -c 'batch row pb-7: a pushback verdict must carry' "$tmp/pbb.err")" "0:1:1"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
