#!/usr/bin/env bash
# test-llm-backend.sh — Hermetic: pins the shared api|cli backend resolver (scripts/lib/llm-backend.sh).
set -uo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
LIB="$REPO/scripts/lib/llm-backend.sh"
PASS=0; FAIL=0
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok - $1";
  else FAIL=$((FAIL+1)); echo "FAIL - $1: expected '$2' got '$3'"; fi; }

[ -r "$LIB" ] || { echo "FAIL - $LIB missing"; echo "pass=0 fail=1"; exit 1; }
# shellcheck source=llm-backend.sh
# shellcheck disable=SC1091
. "$LIB"

res() { local out rc=0; out="$(llm_backend_resolve "$1" 2>/dev/null)" || rc=$?; echo "$rc|$out"; }
check "claude-cli passes through" "0|claude-cli" "$(res claude-cli)"
check "claude-api passes through" "0|claude-api" "$(res claude-api)"
check "ollama passes through" "0|ollama" "$(res ollama)"
check "cli alias" "0|claude-cli" "$(res cli)"
check "api alias" "0|claude-api" "$(res api)"
check "openai-api passes through" "0|openai-api" "$(res openai-api)"
check "gemini-api passes through" "0|gemini-api" "$(res gemini-api)"
check "openai has no alias" "1|" "$(res openai)"
check "gemini has no alias" "1|" "$(res gemini)"
check "an unknown provider refuses" "1|" "$(res grok-api)"
check "unknown refuses" "1|" "$(res bogus)"
check "empty refuses" "1|" "$(res "")"
check "case matters (API refuses)" "1|" "$(res API)"

ready() { ( HIMMEL_API_LANE="$1"; HIMMEL_API_ACCOUNT="$2"; export HIMMEL_API_LANE HIMMEL_API_ACCOUNT; llm_backend_api_ready >/dev/null 2>&1; echo $? ); }
check "api ready: lane on + account" "0" "$(ready on A)"
check "api not ready: lane off" "1" "$(ready off A)"
check "api not ready: no account" "1" "$(ready on "")"
check "api not ready: account auto (decision 525)" "1" "$(ready on auto)"
check "api ready: account C" "0" "$(ready on C)"
check "api ready: account D" "0" "$(ready on D)"
check "api not ready: account E" "1" "$(ready on E)"

ready_graph() { ( HIMMEL_API_LANE="$1"; HIMMEL_API_ACCOUNT="$2"; export HIMMEL_API_LANE HIMMEL_API_ACCOUNT; llm_backend_api_ready_graph >/dev/null 2>&1; echo $? ); }
check "graph ready: account auto" "0" "$(ready_graph on auto)"
check "graph ready: account B" "0" "$(ready_graph on B)"
check "graph not ready: lane off" "1" "$(ready_graph off auto)"
check "graph not ready: no account" "1" "$(ready_graph on "")"
check "graph ready: account D" "0" "$(ready_graph on D)"
check "graph not ready: account E" "1" "$(ready_graph on E)"

mjs_accounts="$(node -e "import('$REPO/scripts/lib/api-credit-state.mjs').then((m) => console.log([...m.ACCOUNTS].sort().join(',')))" 2>/dev/null)"
bash_accounts=""
for a in A B C D E auto a "" ; do
    if llm_backend_api_account_ok "$a" 2>/dev/null; then bash_accounts="${bash_accounts:+$bash_accounts,}$a"; fi
done
check "account set equals ACCOUNTS of api-credit-state.mjs" "$mjs_accounts" "$bash_accounts"

check "the account list" "A B C D" "${LLM_API_ACCOUNTS:-}"
check "the account letter class" "[ABCD]" "${LLM_API_ACCOUNT_CLASS:-}"
check "the readable account list" "A, B, C or D" "${LLM_API_ACCOUNTS_TEXT:-}"
check "the org admin key unset arguments" "-u ANTHROPIC_ORG_A_KEY -u ANTHROPIC_ORG_B_KEY -u ANTHROPIC_ORG_C_KEY -u ANTHROPIC_ORG_D_KEY" \
    "$(printf '%s ' ${LLM_API_ORG_KEY_UNSET[@]+"${LLM_API_ORG_KEY_UNSET[@]}"} | sed 's/ $//')"
list_ok() { if llm_backend_api_account_list_ok "$1" 2>/dev/null; then echo 0; else echo 1; fi; }
check "an account list with D is a walk" "0" "$(list_ok A,D)"
check "a single D is a walk" "0" "$(list_ok D)"
check "an account list with E is not a walk" "1" "$(list_ok A,E)"
check "an empty account list is not a walk" "1" "$(list_ok "")"
check "a trailing comma is not a walk" "1" "$(list_ok A,)"
pick_line='{"verdict":"PROCEED","account":"D","source":"x"}'
check "the pick extract reads D" "D" "$(printf '%s' "$pick_line" | llm_backend_pick_account 2>/dev/null)"
check "the pick extract reads nothing for E" "" "$(printf '%s' '{"verdict":"PROCEED","account":"E"}' | llm_backend_pick_account 2>/dev/null)"

fam() { local out rc=0; out="$(llm_backend_model_provider "$1" 2>/dev/null)" || rc=$?; echo "$rc|$out"; }
check "claude id is anthropic" "0|anthropic" "$(fam claude-opus-5-5)"
check "opus alias is anthropic" "0|anthropic" "$(fam opus)"
check "haiku alias is anthropic" "0|anthropic" "$(fam haiku)"
check "gpt id is openai" "0|openai" "$(fam gpt-6.2-sol)"
check "gemini id is gemini" "0|gemini" "$(fam gemini-4-carbon)"
check "an unknown family refuses" "1|" "$(fam grok-4)"
check "a bare family word refuses" "1|" "$(fam gpt)"
check "an empty model refuses" "1|" "$(fam "")"
check "the prefix is case sensitive" "1|" "$(fam GPT-6.2-sol)"

SCRATCH_ROOT="$(mktemp -d -t test-llm-backend.XXXXXX)" || { echo "FAIL - mktemp"; exit 1; }
trap 'rm -rf "$SCRATCH_ROOT"' EXIT
KEYVAL="sk-test-dummy-readiness-0000000000"
mkroster() {
    local d="$SCRATCH_ROOT/$1"
    mkdir -p "$d"
    printf '{"version":1,"ledger_path":"%s/ledger.json","accounts":{"A":{}}}\n' "$d" >"$d/config.json"
    if [ "$2" != none ]; then printf 'OPENAI_API_KEY=%s\n' "$KEYVAL" >"$d/key-A.env"; chmod "$2" "$d/key-A.env"; fi
    printf '%s\n' "$d/config.json"
}
pready() {
    ( HIMMEL_API_LANE="$2"; HIMMEL_OPENAI_ACCOUNT="$3"; HIMMEL_GEMINI_ACCOUNT="$3"
      HIMMEL_OPENAI_CREDIT_CONFIG="$4"; HIMMEL_GEMINI_CREDIT_CONFIG="$4"
      HIMMEL_DOTENV_FILE="${HIMMEL_DOTENV_FILE:-$SCRATCH_ROOT/absent.env}"; OPEN_AI_API_ACCOUNT_A="${OPEN_AI_API_ACCOUNT_A:-}"
      export HIMMEL_DOTENV_FILE OPEN_AI_API_ACCOUNT_A HIMMEL_API_LANE HIMMEL_OPENAI_ACCOUNT HIMMEL_GEMINI_ACCOUNT HIMMEL_OPENAI_CREDIT_CONFIG HIMMEL_GEMINI_CREDIT_CONFIG
      out="$(llm_backend_provider_ready "$1" 2>&1)"; rc=$?; echo "$rc|$out" ); }
cfg_ok="$(mkroster ok 600)"; cfg_open="$(mkroster open 644)"; cfg_nokey="$(mkroster nokey none)"
check "openai ready: lane on, account, key mode 600" "0|" "$(pready openai on A "$cfg_ok")"
check "gemini ready: its own roster and account" "0|" "$(pready gemini on A "$cfg_ok")"
check "provider not ready: lane off" "1|" "$(pready openai off A "$cfg_ok")"
check "provider not ready: no account" "1|" "$(pready openai on "" "$cfg_ok")"
check "provider not ready: account auto" "1|" "$(pready openai on auto "$cfg_ok")"
check "provider not ready: account E" "1|" "$(pready openai on E "$cfg_ok")"
check "provider not ready: key mode 644" "1|" "$(pready openai on A "$cfg_open")"
check "provider not ready: no key file" "1|" "$(pready openai on A "$cfg_nokey")"
check "gemini not ready: no key file" "1|" "$(pready gemini on A "$cfg_nokey")"
NAMED_ENV="$SCRATCH_ROOT/named.env"
printf 'OPEN_AI_API_ACCOUNT_A=%s\n' "$KEYVAL" >"$NAMED_ENV"
printf 'OPEN_AI_API_ACCOUNT_A=\n' >"$SCRATCH_ROOT/empty.env"
nready() { ( HIMMEL_DOTENV_FILE="$1"; export HIMMEL_DOTENV_FILE; pready "$2" on A "$cfg_nokey" ); }
check "openai ready: no key file but the key is named in the dotenv" "0|" "$(nready "$NAMED_ENV" openai)"
check "openai not ready: the named key is empty" "1|" "$(nready "$SCRATCH_ROOT/empty.env" openai)"
check "gemini ignores the named OpenAI key" "1|" "$(nready "$NAMED_ENV" gemini)"
check "openai ready: no key file but the key is named in the environment" "0|" "$( ( OPEN_AI_API_ACCOUNT_A="$KEYVAL"; HIMMEL_DOTENV_FILE="$SCRATCH_ROOT/none.env"; export OPEN_AI_API_ACCOUNT_A HIMMEL_DOTENV_FILE; pready openai on A "$cfg_nokey" ) )"
named_out="$(nready "$NAMED_ENV" openai)"
check "the named-key readiness never prints the key" "0" "$(printf '%s' "$named_out" | grep -cF -- "$KEYVAL")"
check "provider not ready: no roster" "1|" "$(pready openai on A "$SCRATCH_ROOT/none/config.json")"
cfg_noacct="$(mkroster noacct 600)"
printf '{"version":1,"ledger_path":"%s/ledger.json","accounts":{"B":{}}}\n' "$SCRATCH_ROOT/noacct" >"$cfg_noacct"
check "provider not ready: the account is not in the roster" "1|" "$(pready openai on A "$cfg_noacct")"
check "an unknown provider is not ready" "1|" "$(pready grok on A "$cfg_ok")"
check "the claude provider is not ready here" "1|" "$(pready anthropic on A "$cfg_ok")"
case "$(pready openai on A "$cfg_ok")$(pready openai on A "$cfg_open")" in
    *"$KEYVAL"*) check "the readiness check never prints the key" "no key" "key shown" ;;
    *) check "the readiness check never prints the key" "no key" "no key" ;;
esac

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
