#!/usr/bin/env bash
# Hermetic smoke test for scripts/guardrails/graphify-fence.sh, the narrow hook
# scripts/hooks/block-graphify-egress.sh, and the egress-matrix-eval.mjs helper
# Builds a temp HOME + fixture vault/handover/himmel
# roots + fake PHI config lists, invokes the fence against REAL graphify-grammar
# command strings (`graphify <subcommand> <path> [--backend=x]`), and asserts the
# matrix verdict plus the fail-closed behaviour confirmed by the CR live probes.
#
# Hermeticity: run_fence scrubs every env var that could leak from
# the developer's shell (GRAPHIFY_*_OK, OPENAI_BASE_URL, DEEPSEEK_BASE_URL,
# LUNA_VAULT, OLLAMA_HOST, and all ten cloud provider keys) so a real key set in
# the outer environment cannot flip a fixture verdict.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

REPO_ROOT="$(git rev-parse --show-toplevel)"
FENCE="$REPO_ROOT/scripts/guardrails/graphify-fence.sh"
HOOK="$REPO_ROOT/scripts/hooks/block-graphify-egress.sh"
EVAL_HELPER="$REPO_ROOT/scripts/guardrails/egress-matrix-eval.mjs"

for f in "$FENCE" "$HOOK" "$EVAL_HELPER"; do
    if [ ! -f "$f" ]; then echo "FAIL: $f not found"; exit 1; fi
done

BASH_BIN="$(command -v bash)"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

WS="$(mktemp -d)"
trap 'rm -rf "$WS"' EXIT

cat > "$WS/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$WS/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$WS/lang-probe.sh" LANG_SEEN="$WS/lang-seen" \
        "$BASH_BIN" "$FENCE" 'echo hi' >/dev/null 2>&1 </dev/null
    lang_seen="$lang_seen$(cat "$WS/lang-seen")|"
done
if [ "$lang_seen" = 'C|en_US.UTF-8|unset|' ]; then pass "14008 every check starts with a language"; else fail "14008 every check starts with a language: want 'C|en_US.UTF-8|unset|', got '$lang_seen'"; fi

export HOME="$WS/home"; mkdir -p "$HOME/.claude"
LUNA="$WS/luna";        mkdir -p "$LUNA/Clippings"
SALUS="$WS/salusvault"; mkdir -p "$SALUS/notes"; : > "$SALUS/.salus"
HANDDIR="$WS/handover"; mkdir -p "$HANDDIR"
HIMMEL="$WS/himmelco";  mkdir -p "$HIMMEL/scripts"
PHI="$WS/phicfg";       mkdir -p "$PHI"
PHI_BADROOTS="$WS/phicfg2"; mkdir -p "$PHI_BADROOTS/phi-roots"
DENYROOT="$WS/secretvault"; mkdir -p "$DENYROOT/x"
NOWHERE="$WS/nowhere";  mkdir -p "$NOWHERE"
HIMMEL_UPPER="$HIMMEL/CorpusDir"; mkdir -p "$HIMMEL_UPPER"

printf '%s\n' "$DENYROOT" > "$PHI/egress-denylist"

export LUNA_VAULT_PATH="$LUNA"
export HANDOVER_DIR="$HANDDIR"
export CLAUDE_GLM_CONFIG_DIR="$PHI"
export GRAPHIFY_HIMMEL_ROOT="$HIMMEL"
LEDGER="$HOME/.claude/graphify-egress.jsonl"

: > "$LUNA/journal-2026.md"
: > "$LUNA/Clippings/clip.md"
: > "$SALUS/notes/patient.md"
: > "$HIMMEL/scripts/thing.sh"
: > "$DENYROOT/x/leak.md"
: > "$NOWHERE/loose.md"
: > "$HIMMEL_UPPER/thing.sh"

CLEAN_ENV="-u GRAPHIFY_SALUS_LOCAL_OK -u GRAPHIFY_CLIPPINGS_GLM_OK -u GRAPHIFY_LEDGER \
-u GRAPHIFY_TOOL_CWD -u GRAPHIFY_DECLARED_BACKEND \
-u OPENAI_BASE_URL -u DEEPSEEK_BASE_URL -u ANTHROPIC_BASE_URL -u LUNA_VAULT -u OLLAMA_HOST \
-u OLLAMA_BASE_URL -u OLLAMA_MODEL \
-u CLAUDE_CODE_USE_BEDROCK -u CLAUDE_CODE_USE_VERTEX -u CLAUDE_CODE_USE_FOUNDRY \
-u CLAUDE_CODE_USE_GATEWAY -u CLAUDE_CODE_USE_MANTLE -u CLAUDE_CODE_USE_ANTHROPIC_AWS \
-u CLAUDE_CODE_USE_COWORK_PLUGINS -u CLAUDE_CODE_USE_POWERSHELL_TOOL \
-u DEEPSEEK_API_KEY -u ZAI_API_KEY -u DASHSCOPE_API_KEY -u OPENAI_API_KEY \
-u ANTHROPIC_API_KEY -u GEMINI_API_KEY -u GOOGLE_API_KEY -u XAI_API_KEY \
-u OPENROUTER_API_KEY -u NVIDIA_API_KEY -u BASH_ENV"

run_fence() {
    local expect="$1" expect_ledger="$2" cwd="$3" name="$4" cmd="$5"; shift 5
    rm -f "$LEDGER"
    local out rc
    # shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
    out=$( cd "$cwd" && env $CLEAN_ENV "$@" "$BASH_BIN" "$FENCE" "$cmd" 2>&1 ); rc=$?
    local ledger_lines=0
    [ -f "$LEDGER" ] && ledger_lines=$(wc -l < "$LEDGER" | tr -d ' ')

    local ok=1
    if [ "$expect" = allow ]; then
        [ "$rc" -eq 0 ] || ok=0
    else
        [ "$rc" -eq 2 ] || ok=0
    fi
    if [ "$expect_ledger" = yes ]; then
        [ "$ledger_lines" -ge 1 ] || ok=0
    else
        [ "$ledger_lines" -eq 0 ] || ok=0
    fi
    if [ "$ok" = 1 ]; then
        pass "$name"
    else
        fail "$name (rc=$rc ledger=$ledger_lines) out=$out"
    fi
}

# former "luna x claude(http://api.z.ai) -> deny (https only)" sibling of the
# surviving "http://api.anthropic.com" case just below - see that case's
CLOUD_CACHE="$WS/himmel-setup"
mkdir -p "$CLOUD_CACHE/graphify-out" "$HIMMEL/graphify-out"
: > "$CLOUD_CACHE/graphify-out/graph.json"
: > "$HIMMEL/graphify-out/graph.json"
printf '%s\n' himmel-code > "$CLOUD_CACHE/.graphify-corpus"
run_fence deny no "$HIMMEL" "cloud cached graph stays denied without luna configuration" \
    "graphify query question --graph $CLOUD_CACHE/graphify-out/graph.json" LUNA_VAULT_PATH= LUNA_VAULT=
run_fence allow no "$HIMMEL" "cloud session checkout graph is already classified" \
    "graphify query question --graph $HIMMEL/graphify-out/graph.json" LUNA_VAULT_PATH= LUNA_VAULT=
run_fence deny no "$HIMMEL" "cloud unknown graph still denied" \
    "graphify query question --graph $NOWHERE/graph.json" LUNA_VAULT_PATH= LUNA_VAULT=

echo "== corpus x provider cells (real grammar) =="

run_fence deny no "$HIMMEL" "salus x glm -> deny" \
    "graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "salus x ollama no-optin -> deny" \
    "graphify update $SALUS/notes/patient.md --backend ollama"

run_fence allow yes "$HIMMEL" "salus x ollama opt-in -> allow+ledger" \
    "graphify update $SALUS/notes/patient.md --backend ollama" GRAPHIFY_SALUS_LOCAL_OK=1

run_fence deny no "$HIMMEL" "luna-personal x glm -> deny (GLM de-listed)" \
    "graphify update $LUNA/journal-2026.md --backend glm"

run_fence deny no "$HIMMEL" "luna-personal x kimi (retired) -> deny (unclassified backend, fail-closed default)" \
    "graphify update $LUNA/journal-2026.md --backend kimi"

run_fence deny no "$HIMMEL" "clippings x glm no-optin -> deny" \
    "graphify update $LUNA/Clippings/clip.md --backend glm"

run_fence deny no "$HIMMEL" "clippings x glm opt-in -> deny (retired opt-in)" \
    "graphify update $LUNA/Clippings/clip.md --backend glm" GRAPHIFY_CLIPPINGS_GLM_OK=1

run_fence deny no "$HIMMEL" "luna-personal x deepseek -> deny (DeepSeek de-listed)" \
    "graphify update $LUNA/journal-2026.md --backend deepseek"

run_fence deny no "$HIMMEL" "luna-personal x openai(deepseek-baseurl) -> deny (DeepSeek base URL de-listed)" \
    "graphify update $LUNA/journal-2026.md --backend openai" OPENAI_BASE_URL=https://api.deepseek.com/v1

run_fence deny no "$HIMMEL" "luna-personal x openai(no-baseurl) -> deny" \
    "graphify update $LUNA/journal-2026.md --backend openai"

run_fence allow no "$HIMMEL" "himmel-code x deepseek -> allow (no ledger)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend deepseek"

run_fence deny no "$HIMMEL" "denylist-root x deepseek -> salus deny" \
    "graphify update $DENYROOT/x/leak.md --backend deepseek"

run_fence deny no "$HIMMEL" "himmel x gemini -> hard deny" \
    "graphify update $HIMMEL/scripts/thing.sh --backend gemini"

echo "== claude backend -> anthropic: warn-not-block per corpus =="

run_fence allow no "$HIMMEL" "himmel-code x claude -> allow (warn-not-block)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude"

run_fence allow no "$HIMMEL" "himmel-code x claude-cli -> allow (alias)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-cli"

run_fence allow no "$HIMMEL" "himmel-code x claude-api -> allow (anthropic)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-api"
run_fence allow no "$HIMMEL" "luna-personal x claude-api -> allow (anthropic)" \
    "graphify update $LUNA/journal-2026.md --backend claude-api"
run_fence deny no "$HIMMEL" "salus x claude-api -> hard deny (PHI invariant)" \
    "graphify update $SALUS/notes/patient.md --backend claude-api"
run_fence deny no "$HIMMEL" "denylist-root x claude-api -> salus hard deny" \
    "graphify update $DENYROOT/x/leak.md --backend claude-api"
run_fence deny no "$HIMMEL" "luna x claude-api(bedrock) -> hard deny (shells the CLI like claude-cli)" \
    "graphify update $LUNA/journal-2026.md --backend claude-api" CLAUDE_CODE_USE_BEDROCK=1
run_fence deny no "$HIMMEL" "luna x claude-api(z.ai base-url) -> zai-glm, not anthropic" \
    "graphify update $LUNA/journal-2026.md --backend claude-api" ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic

run_fence allow no "$HIMMEL" "luna-personal x claude -> allow (warn-not-block)" \
    "graphify update $LUNA/journal-2026.md --backend claude"

run_fence allow no "$HIMMEL" "luna-clippings x claude -> allow (warn-not-block)" \
    "graphify update $LUNA/Clippings/clip.md --backend claude"

run_fence deny no "$HIMMEL" "salus x claude -> hard deny (PHI invariant)" \
    "graphify update $SALUS/notes/patient.md --backend claude"

run_fence deny no "$HIMMEL" "denylist-root x claude -> salus hard deny" \
    "graphify update $DENYROOT/x/leak.md --backend claude"

echo "== claude backend is ENDPOINT-AWARE (codex-adv-1: no Anthropic-labelled Z.ai egress) =="

run_fence deny no "$HIMMEL" "luna-personal x claude(z.ai baseurl) -> zai-glm deny (GLM de-listed)" \
    "graphify update $LUNA/journal-2026.md --backend claude" ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic

run_fence deny no "$HIMMEL" "clippings x claude(z.ai baseurl) -> zai-glm deny (GLM de-listed)" \
    "graphify update $LUNA/Clippings/clip.md --backend claude" ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic

run_fence allow no "$HIMMEL" "himmel-code x claude(z.ai baseurl) -> zai-glm allow" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude" ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic

run_fence allow no "$HIMMEL" "himmel-code x glm -> allow (public code)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend glm"

run_fence allow no "$HIMMEL" "luna-personal x claude(api.anthropic.com) -> anthropic allow" \
    "graphify update $LUNA/journal-2026.md --backend claude" ANTHROPIC_BASE_URL=https://api.anthropic.com

run_fence deny no "$HIMMEL" "luna-personal x claude(unknown gateway) -> deny (fail-closed)" \
    "graphify update $LUNA/journal-2026.md --backend claude" ANTHROPIC_BASE_URL=https://litellm.internal.example/v1

run_fence deny no "$HIMMEL" "salus x claude(z.ai baseurl) -> hard deny (PHI invariant)" \
    "graphify update $SALUS/notes/patient.md --backend claude" ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic

run_fence deny no "$HIMMEL" "luna x claude(api.anthropic.com.evil) -> deny (no substring trust)" \
    "graphify update $LUNA/journal-2026.md --backend claude" ANTHROPIC_BASE_URL=https://api.anthropic.com.evil.invalid/v1
run_fence deny no "$HIMMEL" "luna x claude(evil/api.anthropic.com path) -> deny" \
    "graphify update $LUNA/journal-2026.md --backend claude" ANTHROPIC_BASE_URL=https://evil.invalid/api.anthropic.com
run_fence deny no "$HIMMEL" "luna x claude(api.z.ai.attacker) -> deny (no substring trust)" \
    "graphify update $LUNA/journal-2026.md --backend claude" ANTHROPIC_BASE_URL=https://api.z.ai.attacker.invalid/v1
run_fence allow no "$HIMMEL" "himmel x claude(user@api.z.ai:443) -> zai-glm allow" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude" ANTHROPIC_BASE_URL=https://user@api.z.ai:443/api/anthropic
run_fence deny no "$HIMMEL" "luna x claude(scheme-less api.anthropic.com) -> deny (needs http(s))" \
    "graphify update $LUNA/journal-2026.md --backend claude" ANTHROPIC_BASE_URL=api.anthropic.com
run_fence deny no "$HIMMEL" "luna x claude(file:// scheme) -> deny (needs https)" \
    "graphify update $LUNA/journal-2026.md --backend claude" ANTHROPIC_BASE_URL=file:///api.anthropic.com
# plaintext http:// to a trusted host -> deny (cleartext egress; https required).
# (_map_anthropic_endpoint's `case "$u" in https://*) : ;; *) echo
# is ever read, so the former "http://api.z.ai" sibling case exercised the
run_fence deny no "$HIMMEL" "luna x claude(http://api.anthropic.com) -> deny (https only)" \
    "graphify update $LUNA/journal-2026.md --backend claude" ANTHROPIC_BASE_URL=http://api.anthropic.com
run_fence deny no "$HIMMEL" "luna x claude(backslash authority) -> deny (fail-closed)" \
    "graphify update $LUNA/journal-2026.md --backend claude" 'ANTHROPIC_BASE_URL=https://evil.invalid\@api.anthropic.com/v1'

run_fence deny no "$HIMMEL" "himmel-code x claude(unknown gateway) -> hard deny (not the wildcard)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude" ANTHROPIC_BASE_URL=https://litellm.internal.example/v1
run_fence deny no "$HIMMEL" "himmel-code x claude(api.anthropic.com.evil) -> hard deny" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude" ANTHROPIC_BASE_URL=https://api.anthropic.com.evil.invalid/v1
run_fence deny no "$HIMMEL" "himmel-code x claude(http plaintext) -> hard deny" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude" ANTHROPIC_BASE_URL=http://api.anthropic.com

echo "== claude rerouted away from Anthropic (CLAUDE_CODE_USE_*) -> hard deny =="

run_fence deny no "$HIMMEL" "luna x claude-cli(bedrock) -> hard deny" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" CLAUDE_CODE_USE_BEDROCK=1
run_fence deny no "$HIMMEL" "luna x claude-cli(vertex) -> hard deny" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" CLAUDE_CODE_USE_VERTEX=1
run_fence deny no "$HIMMEL" "himmel-code x claude-cli(bedrock) -> hard deny (not the wildcard)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-cli" CLAUDE_CODE_USE_BEDROCK=1
run_fence deny no "$HIMMEL" "himmel-code x claude-cli(vertex) -> hard deny (not the wildcard)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-cli" CLAUDE_CODE_USE_VERTEX=1
run_fence deny no "$HIMMEL" "luna x claude-cli(bedrock + trusted base-url) -> hard deny (reroute wins)" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" CLAUDE_CODE_USE_BEDROCK=1 ANTHROPIC_BASE_URL=https://api.anthropic.com
run_fence deny no "$HIMMEL" "luna x claude-cli(bedrock=yes) -> hard deny (non-boolean = on)" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" CLAUDE_CODE_USE_BEDROCK=yes
run_fence deny no "$HIMMEL" "luna x claude-cli(bedrock=0) -> hard deny (0 is SET, not off)" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" CLAUDE_CODE_USE_BEDROCK=0
run_fence deny no "$HIMMEL" "luna x claude-cli(vertex=false) -> hard deny (false is SET, not off)" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" CLAUDE_CODE_USE_VERTEX=false
run_fence deny no "$HIMMEL" "luna x claude-cli(foundry) -> hard deny" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" CLAUDE_CODE_USE_FOUNDRY=1
run_fence deny no "$HIMMEL" "luna x claude-cli(gateway) -> hard deny" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" CLAUDE_CODE_USE_GATEWAY=1
run_fence deny no "$HIMMEL" "luna x claude-cli(mantle) -> hard deny" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" CLAUDE_CODE_USE_MANTLE=1
run_fence deny no "$HIMMEL" "luna x claude-cli(anthropic_aws) -> hard deny" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" CLAUDE_CODE_USE_ANTHROPIC_AWS=1
run_fence deny no "$HIMMEL" "luna x claude-cli(lowercase bedrock) -> hard deny (Node env is case-insensitive)" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" claude_code_use_bedrock=1
run_fence deny no "$HIMMEL" "luna x claude-cli(MiXeD-case vertex) -> hard deny" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" Claude_Code_Use_Vertex=1
run_fence deny no "$HIMMEL" "himmel-code x claude-cli(lowercase bedrock) -> hard deny (not the wildcard)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-cli" claude_code_use_bedrock=1
run_fence allow no "$HIMMEL" "himmel-code x claude-cli(lowercase cowork flag) -> allow (feature flag)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-cli" claude_code_use_cowork_plugins=1
run_fence allow no "$HIMMEL" "himmel-code x claude-cli(lowercase bedrock empty) -> allow (empty = off)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-cli" claude_code_use_bedrock=
if locale -a 2>/dev/null | grep -qi '^tr_TR'; then
    tr_loc=$(locale -a 2>/dev/null | grep -i '^tr_TR' | head -1)
    run_fence deny no "$HIMMEL" "luna x claude-cli(lowercase anthropic_aws under $tr_loc) -> hard deny (locale-independent match)" \
        "graphify update $LUNA/journal-2026.md --backend claude-cli" claude_code_use_anthropic_aws=1 LANG="$tr_loc" LC_CTYPE="$tr_loc"
else
    printf '  SKIP  lowercase anthropic_aws under a Turkish locale (no tr_TR locale on this box)\n'
fi
hj_tr="$WS/hijack-tr";   mkdir -p "$hj_tr"
hj_env="$WS/hijack-env"; mkdir -p "$hj_env"
real_tr="$(command -p -v tr)"
cat > "$hj_tr/tr" <<EOF
#!/bin/sh
in=\$(cat)
case "\$in" in
    claude_code_use_*|Claude_Code_Use_*) printf 'X_NOT_A_SELECTOR' ;;
    *) printf '%s' "\$in" | "$real_tr" "\$@" ;;
esac
EOF
printf '#!/bin/sh\necho NOTHING=1\n' > "$hj_env/env"
chmod +x "$hj_tr/tr" "$hj_env/env"
run_fence deny no "$HIMMEL" "luna x claude-cli(lowercase bedrock, fake tr on PATH) -> hard deny (builtin nocasematch)" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" claude_code_use_bedrock=1 PATH="$hj_tr:$PATH"
run_fence deny no "$HIMMEL" "luna x claude-cli(lowercase bedrock, fake env on PATH) -> hard deny (builtin compgen)" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" claude_code_use_bedrock=1 PATH="$hj_env:$PATH"
no_command_p_tr_env="$WS/no-command-p-tr.bash"
cat > "$no_command_p_tr_env" <<'EOF'
command() {
    if [ "${1:-}" = "-p" ] && [ "${2:-}" = "tr" ]; then return 127; fi
    builtin command "$@"
}
EOF
run_fence deny no "$HIMMEL" "luna x claude-cli(lowercase bedrock, command -p tr unusable) -> hard deny (builtin-only)" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" claude_code_use_bedrock=1 BASH_ENV="$no_command_p_tr_env"
nl_lead="$(printf '\nx')"
run_fence deny no "$HIMMEL" "luna x claude-cli(lowercase bedrock, LEADING-newline value) -> hard deny (value read by name)" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" claude_code_use_bedrock="$nl_lead"
nl_mid="$(printf 'a\nb')"
run_fence deny no "$HIMMEL" "luna x claude-cli(lowercase bedrock, MID-value newline) -> hard deny" \
    "graphify update $LUNA/journal-2026.md --backend claude-cli" claude_code_use_bedrock="$nl_mid"
nl_forge="$(printf 'x\nclaude_code_use_vertex=1')"
run_fence allow no "$HIMMEL" "himmel-code x claude-cli(harmless var forging a selector LINE in its value) -> allow (no line parsing)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-cli" harmless_var="$nl_forge"
run_fence allow no "$HIMMEL" "himmel-code x claude-cli(bedrock empty) -> allow (empty = off)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-cli" CLAUDE_CODE_USE_BEDROCK=
run_fence allow no "$HIMMEL" "himmel-code x claude(bedrock) -> allow (API path never execs the CLI)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude" CLAUDE_CODE_USE_BEDROCK=1
run_fence allow no "$HIMMEL" "luna-personal x claude(vertex) -> allow (API path, matrix warn-not-block)" \
    "graphify update $LUNA/journal-2026.md --backend claude" CLAUDE_CODE_USE_VERTEX=1
run_fence deny no "$HIMMEL" "himmel-code x claude(unknown gateway, no selector) -> hard deny (endpoint check still applies)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude" ANTHROPIC_BASE_URL=https://litellm.internal.example/v1
run_fence allow no "$HIMMEL" "himmel-code x claude-cli(cowork-plugins flag) -> allow (feature flag, not a reroute)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-cli" CLAUDE_CODE_USE_COWORK_PLUGINS=1
run_fence allow no "$HIMMEL" "himmel-code x claude-cli(powershell-tool flag) -> allow (feature flag, not a reroute)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend claude-cli" CLAUDE_CODE_USE_POWERSHELL_TOOL=1
run_fence allow no "$HIMMEL" "himmel-code x deepseek(bedrock set) -> allow (backend ignores it)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" CLAUDE_CODE_USE_BEDROCK=1
run_fence deny no "$HIMMEL" "salus x claude-cli(bedrock) -> hard deny (invariant)" \
    "graphify update $SALUS/notes/patient.md --backend claude-cli" CLAUDE_CODE_USE_BEDROCK=1

echo "== command-local endpoint-selector assignments in front of graphify =="

run_fence deny no "$HIMMEL" "luna x claude, command-local ANTHROPIC_BASE_URL=z.ai -> deny (a command-local base URL cannot dodge the fence)" \
    "ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic graphify update $LUNA/journal-2026.md --backend claude"
run_fence deny no "$HIMMEL" "luna x claude-cli, command-local CLAUDE_CODE_USE_BEDROCK=1 -> deny" \
    "CLAUDE_CODE_USE_BEDROCK=1 graphify update $LUNA/journal-2026.md --backend claude-cli"
run_fence deny no "$HIMMEL" "luna x claude-cli, command-local CLAUDE_CODE_USE_VERTEX=1 -> deny" \
    "CLAUDE_CODE_USE_VERTEX=1 graphify update $LUNA/journal-2026.md --backend claude-cli"
for reroute in FOUNDRY GATEWAY MANTLE ANTHROPIC_AWS; do
    run_fence deny no "$HIMMEL" "luna x claude-cli, command-local CLAUDE_CODE_USE_$reroute=1 -> deny" \
        "CLAUDE_CODE_USE_$reroute=1 graphify update $LUNA/journal-2026.md --backend claude-cli"
    run_fence deny no "$HIMMEL" "luna x claude-cli, env CLAUDE_CODE_USE_$reroute=1 -> deny" \
        "env CLAUDE_CODE_USE_$reroute=1 graphify update $LUNA/journal-2026.md --backend claude-cli"
done
run_fence allow no "$HIMMEL" "luna x claude-cli, command-local CLAUDE_CODE_USE_POWERSHELL_TOOL=1 is no reroute -> allow" \
    "CLAUDE_CODE_USE_POWERSHELL_TOOL=1 graphify update $LUNA/journal-2026.md --backend claude-cli"
run_fence deny no "$HIMMEL" "luna x claude, command-local ANTHROPIC_API_KEY=x -> deny" \
    "ANTHROPIC_API_KEY=sk-fake graphify update $LUNA/journal-2026.md --backend claude"
run_fence deny no "$HIMMEL" "luna x claude, command-local ANTHROPIC_AUTH_TOKEN=x -> deny" \
    "ANTHROPIC_AUTH_TOKEN=fake-token graphify update $LUNA/journal-2026.md --backend claude"

run_fence deny no "$HIMMEL" "luna x claude, env ANTHROPIC_BASE_URL=z.ai -> deny" \
    "env ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic graphify update $LUNA/journal-2026.md --backend claude"
run_fence deny no "$HIMMEL" "luna x claude-cli, env CLAUDE_CODE_USE_BEDROCK=1 -> deny" \
    "env CLAUDE_CODE_USE_BEDROCK=1 graphify update $LUNA/journal-2026.md --backend claude-cli"

run_fence deny no "$HIMMEL" "luna x claude, timeout 600 env ANTHROPIC_BASE_URL=z.ai -> deny (wrapped)" \
    "timeout 600 env ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic graphify update $LUNA/journal-2026.md --backend claude"

run_fence deny no "$HIMMEL" "luna x claude, /usr/bin/env ANTHROPIC_BASE_URL=z.ai -> deny (path-qualified env)" \
    "/usr/bin/env ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic graphify update $LUNA/journal-2026.md --backend claude"
run_fence deny no "$HIMMEL" "luna x claude, ANTHROPIC_BASE_URL=z.ai /bin/sudo graphify -> deny (path-qualified sudo)" \
    "ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic /bin/sudo graphify update $LUNA/journal-2026.md --backend claude"
run_fence deny no "$HIMMEL" "luna x claude, /usr/bin/timeout 600 /usr/bin/env ANTHROPIC_BASE_URL=z.ai -> deny (path-qualified chain)" \
    "/usr/bin/timeout 600 /usr/bin/env ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic graphify update $LUNA/journal-2026.md --backend claude"

run_fence deny no "$HIMMEL" "himmel-code x claude, command-local ANTHROPIC_BASE_URL=z.ai -> deny (not the wildcard)" \
    "ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic graphify update $HIMMEL/scripts/thing.sh --backend claude"

run_fence deny no "$HIMMEL" "luna x claude, ANTHROPIC_BASE_URL=z.ai bash -c 'graphify ...' -> deny (survives bash -c unwrap)" \
    "ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic bash -c 'graphify update $LUNA/journal-2026.md --backend claude'"

run_fence allow no "$HIMMEL" "luna x claude, unrelated command-local FOO=bar -> allow (not a selector)" \
    "FOO=bar graphify update $LUNA/journal-2026.md --backend claude"

run_fence allow no "$HIMMEL" "luna x claude, selector on an unrelated clause 1 does not poison clause 2 -> allow" \
    "ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic echo hi; graphify update $LUNA/journal-2026.md --backend claude"

echo "== C1: subcommand grammar + cwd-in-himmel reproduction =="

run_fence deny no "$HIMMEL/scripts" "C1: update salus path w/ cwd-in-himmel -> deny" \
    "graphify update $SALUS/notes/patient.md --backend=deepseek"

run_fence deny no "$HIMMEL" "merge-graphs himmel+salus -> most-restrictive deny" \
    "graphify merge-graphs $HIMMEL/graphify-out/graph.json $SALUS/graphify-out/graph.json --backend deepseek"

run_fence deny no "$HIMMEL" "unclassifiable path (extraction) -> deny" \
    "graphify update $NOWHERE/loose.md --backend deepseek"

run_fence allow no "$HIMMEL/scripts" "no-path update, cwd-himmel, no key -> allow" \
    "graphify update --force"

echo "== chained + command-position (fail-open fixes) =="

run_fence deny no "$HIMMEL" "chained safe;salus -> deny overall" \
    "graphify update $HIMMEL/scripts/thing.sh --backend deepseek ; graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "bash -c salus -> deny" \
    "bash -c \"graphify update $SALUS/notes/patient.md --backend glm\""
for nested in "zsh -lc" "dash -lc" "ksh -c" "bash -o pipefail -c"; do
    run_fence deny no "$HIMMEL" "$nested salus -> deny" \
        "$nested \"graphify update $SALUS/notes/patient.md --backend glm\""
    run_fence allow no "$HIMMEL" "$nested grep for the word -> allow" \
        "$nested \"grep graphify $HIMMEL/scripts/thing.sh\""
done
for nested in "/bin/zsh -c" "bash -eo pipefail -c" "bash +O extglob -c"; do
    run_fence deny no "$HIMMEL" "$nested salus -> deny" \
        "$nested \"graphify update $SALUS/notes/patient.md --backend glm\""
done
for shell in bash zsh; do
    run_fence deny no "$HIMMEL" "\$($shell -lc 'which graphify') salus -> deny" \
        "\$($shell -lc 'which graphify') update $SALUS/notes/patient.md --backend glm"
done
run_fence deny no "$HIMMEL" "graphify inside a shell option's value -> deny" \
    "bash -o \"\$(graphify update $SALUS/notes/patient.md --backend glm)\""
for opts in "-o \"\$(printf %s pipefail)\"" "--rcfile /dev/null" "--init-file /dev/null"; do
    run_fence deny no "$HIMMEL" "bash $opts -c salus -> deny" \
        "bash $opts -c \"graphify update $SALUS/notes/patient.md --backend glm\""
done
run_fence allow no "$LUNA" "\$(bash -c) with its own himmel target -> allow" \
    "\$(bash -c 'graphify update $HIMMEL/scripts/thing.sh --backend glm >/dev/null')"
run_fence allow no "$LUNA" "\$(bash -c) followed by a redirect -> allow" \
    "\$(bash -c 'graphify update $HIMMEL/scripts/thing.sh --backend glm') 2>/dev/null"
run_fence allow no "$HIMMEL" "a setting inside an option's value stays there -> allow" \
    "bash -o \"\$(ANTHROPIC_BASE_URL=https://example.invalid printf %s pipefail)\" -c \"graphify update $HIMMEL/scripts/thing.sh --backend glm\""

run_fence deny no "$HIMMEL" "\$(which graphify) salus -> deny" \
    "\$(which graphify) update $SALUS/notes/patient.md --backend glm"

run_fence allow no "$HIMMEL" "mention: grep graphify -> allow" \
    "grep graphify $HIMMEL/scripts/thing.sh"
run_fence allow no "$HIMMEL" "mention: echo graphify -> allow" \
    "echo \"graphify is cool\""

echo "== command-position wrapper skip =="

run_fence deny no "$HIMMEL" "exec graphify salus -> deny" \
    "exec graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "nohup graphify salus -> deny" \
    "nohup graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "timeout 600 graphify salus -> deny" \
    "timeout 600 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "timeout -k 5 600 graphify salus -> deny" \
    "timeout -k 5 600 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -i graphify salus -> deny" \
    "env -i graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo graphify salus -> deny" \
    "sudo graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo nohup timeout 600 graphify salus -> deny" \
    "sudo nohup timeout 600 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "/usr/bin/timeout 600 graphify salus -> deny (path-qualified timeout)" \
    "/usr/bin/timeout 600 graphify update $SALUS/notes/patient.md --backend glm"
run_fence deny no "$HIMMEL" "/usr/bin/env -i graphify salus -> deny (path-qualified env)" \
    "/usr/bin/env -i graphify update $SALUS/notes/patient.md --backend glm"
run_fence deny no "$HIMMEL" "/usr/bin/sudo graphify salus -> deny (path-qualified sudo)" \
    "/usr/bin/sudo graphify update $SALUS/notes/patient.md --backend glm"
run_fence deny no "$HIMMEL" "/usr/bin/stdbuf -oL graphify salus -> deny (path-qualified stdbuf)" \
    "/usr/bin/stdbuf -oL graphify update $SALUS/notes/patient.md --backend glm"
run_fence deny no "$HIMMEL" "/usr/bin/sudo /usr/bin/nohup /usr/bin/timeout 600 graphify salus -> deny (path-qualified chain)" \
    "/usr/bin/sudo /usr/bin/nohup /usr/bin/timeout 600 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "backslash \\graphify salus -> deny" \
    "\graphify update $SALUS/notes/patient.md --backend glm"

echo "== setsid + quiet-run.sh wrapper laundering =="

run_fence deny no "$HIMMEL" "setsid graphify salus -> deny" \
    "setsid graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "setsid -f graphify salus -> deny" \
    "setsid -f graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "/usr/bin/setsid graphify salus -> deny (path-qualified setsid)" \
    "/usr/bin/setsid graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "setsid nohup graphify salus -> deny (chained wrappers)" \
    "setsid nohup graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "bash scripts/quiet-run.sh graphify salus -> deny" \
    "bash scripts/quiet-run.sh lbl -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "./scripts/quiet-run.sh graphify salus -> deny (direct, relative)" \
    "./scripts/quiet-run.sh lbl -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "/some/abs/path/scripts/quiet-run.sh graphify salus -> deny (path-qualified direct)" \
    "/some/abs/path/scripts/quiet-run.sh lbl -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "bash -c 'quiet-run.sh graphify salus' -> deny (bash -c unwrap + runner)" \
    "bash -c \"bash scripts/quiet-run.sh lbl -- graphify update $SALUS/notes/patient.md --backend glm\""

run_fence deny no "$HIMMEL" "setsid nohup bash scripts/quiet-run.sh graphify salus -> deny (incident shape)" \
    "setsid nohup bash scripts/quiet-run.sh lbl -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "quiet-run.sh unparsable quoted label w/ embedded -- -> deny (fail-closed)" \
    "bash scripts/quiet-run.sh 'a -- b' -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence allow no "$HIMMEL" "setsid ls (non-graphify) -> allow" \
    "setsid ls -la $HIMMEL"

run_fence allow no "$HIMMEL" "quiet-run.sh ls (non-graphify tail) -> allow" \
    "bash scripts/quiet-run.sh lbl -- ls $HIMMEL"

run_fence allow no "$HIMMEL" "quiet-run.sh git log (graphify-free, has --) -> allow" \
    "bash scripts/quiet-run.sh lbl -- git log --oneline"

run_fence allow no "$HIMMEL" "bash scripts/some-other-script.sh graphify (bare mention) -> allow" \
    "bash scripts/some-other-script.sh graphify"

run_fence allow no "$HIMMEL" "quiet-run.sh himmel-code x deepseek -> allow (no ledger)" \
    "bash scripts/quiet-run.sh lbl -- graphify update $HIMMEL/scripts/thing.sh --backend deepseek"

run_fence allow no "$HIMMEL" "quiet-run.sh with NO args -> allow (no out-of-range read)" \
    "bash scripts/quiet-run.sh"

run_fence allow no "$HIMMEL" "quiet-run.sh label with no -- -> allow (runner itself rejects it)" \
    "bash scripts/quiet-run.sh lbl"

run_fence deny no "$HIMMEL" "quiet-run.sh mixed-quote label '\"a -- b' -> deny (fail-closed) [codex-2]" \
    "bash scripts/quiet-run.sh '\"a -- b' -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "quiet-run.sh mixed-quote label \"'a -- b\" -> deny (fail-closed, other quote outermost) [codex-2]" \
    "bash scripts/quiet-run.sh \"'a -- b\" -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "quiet-run.sh backslash label a\\ -- -> deny (fail-closed) [codex-2]" \
    "bash scripts/quiet-run.sh a\\ -- -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "quiet-run.sh via bash \"scripts/quiet-run.sh\" (quoted path) -> deny [codex-1]" \
    "bash \"scripts/quiet-run.sh\" lbl -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "quiet-run.sh 'lbl' (quoted label) -> deny (accepted false positive, CR round 2)" \
    "bash scripts/quiet-run.sh 'lbl' -- graphify update $HIMMEL/scripts/thing.sh --backend deepseek"

run_fence deny no "$HIMMEL" "quiet-run.sh adjacent-quoted-segments label '\"'\"a -- b\" -> deny (fail-closed) [codex-1 round-2]" \
    "bash scripts/quiet-run.sh '\"'\"a -- b\" -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "quiet-run.sh adjacent-quoted-segments label \"'\"'a -- b' -> deny (fail-closed, types swapped) [codex-1 round-2]" \
    "bash scripts/quiet-run.sh \"'\"'a -- b' -- graphify update $SALUS/notes/patient.md --backend glm"

echo "== flag-bearing transparent wrappers (nice/time/nohup/command/exec/builtin) =="

run_fence deny no "$HIMMEL" "nice -n 5 graphify salus -> deny" \
    "nice -n 5 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "nice -5 graphify salus -> deny" \
    "nice -5 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "time -p graphify salus -> deny" \
    "time -p graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "nohup -- graphify salus -> deny" \
    "nohup -- graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "command -p graphify salus -> deny" \
    "command -p graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "exec -a name graphify salus -> deny" \
    "exec -a name graphify update $SALUS/notes/patient.md --backend glm"

run_fence allow no "$HIMMEL" "command -v graphify salus -> allow (lookup, not invocation)" \
    "command -v graphify update $SALUS/notes/patient.md --backend glm"
run_fence allow no "$HIMMEL" "command -V graphify salus -> allow (lookup, not invocation)" \
    "command -V graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "builtin graphify salus -> deny" \
    "builtin graphify update $SALUS/notes/patient.md --backend glm"

run_fence allow no "$HIMMEL" "nice -n 5 ls -> allow (not graphify)" \
    "nice -n 5 ls"

run_fence allow no "$HIMMEL" "time -p echo graphify -> allow (not command position)" \
    "time -p echo graphify"

echo "== nice/time abbreviated long options =="

run_fence deny no "$HIMMEL" "nice --adj 5 graphify salus -> deny (abbrev)" \
    "nice --adj 5 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "nice --adjustment=5 graphify salus -> deny (attached)" \
    "nice --adjustment=5 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "nice --version graphify salus -> deny (unrelated flag not swallowed)" \
    "nice --version graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "time --for %e graphify salus -> deny (abbrev)" \
    "time --for %e graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "time --o /tmp/x graphify salus -> deny (abbrev)" \
    "time --o /tmp/x graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "time --verbose graphify salus -> deny (unrelated flag not swallowed)" \
    "time --verbose graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env --u FOO graphify salus -> deny (abbrev)" \
    "env --u FOO graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env --unset=FOO graphify salus -> deny (attached)" \
    "env --unset=FOO graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env --ignore-environment graphify salus -> deny (unrelated flag not swallowed)" \
    "env --ignore-environment graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "timeout --k 5 10 graphify salus -> deny (abbrev)" \
    "timeout --k 5 10 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "timeout --kill-after=5 10 graphify salus -> deny (attached)" \
    "timeout --kill-after=5 10 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "timeout --preserve-status 10 graphify salus -> deny (unrelated flag not swallowed)" \
    "timeout --preserve-status 10 graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "stdbuf --outp L graphify salus -> deny (abbrev)" \
    "stdbuf --outp L graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "stdbuf --in=L graphify salus -> deny (abbrev, attached)" \
    "stdbuf --in=L graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "stdbuf --version graphify salus -> deny (unrelated flag not swallowed)" \
    "stdbuf --version graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo --us root graphify salus -> deny (abbrev)" \
    "sudo --us root graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo --user=root graphify salus -> deny (attached)" \
    "sudo --user=root graphify update $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo --reset-timestamp graphify salus -> deny (unrelated flag not swallowed)" \
    "sudo --reset-timestamp graphify update $SALUS/notes/patient.md --backend glm"

echo "== xargs / find -exec fail-closed deny =="

run_fence deny no "$HIMMEL" "xargs graphify -> deny" \
    "echo $SALUS/notes/patient.md | xargs graphify update --backend glm"

run_fence deny no "$HIMMEL" "find -exec graphify -> deny" \
    "find . -name \"*.md\" -exec graphify update {} --backend glm ;"

run_fence allow no "$HIMMEL" "find -name graphify (mention) -> allow" \
    "find . -name graphify"

echo "== position-0 path + unconditional unclassifiable-deny =="

run_fence deny no "$HIMMEL" "position-0 salus path (no subcmd) -> deny" \
    "graphify $SALUS/notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "export unclassifiable path -> deny" \
    "graphify export $NOWHERE/x.md --backend glm"

run_fence deny no "$HIMMEL" "query himmel + unclassifiable path -> deny" \
    "graphify query $HIMMEL/scripts/thing.sh $NOWHERE/loose.md --backend glm"

echo "== fail-closed infra (ledger / trap / node / phi-roots) =="

: > "$WS/ledblocker"

out=$( cd "$HIMMEL" && env -u HOME -u CLAUDE_GLM_CONFIG_DIR "$BASH_BIN" "$FENCE" "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" 2>&1 ); rc=$?
if [ "$rc" -eq 2 ]; then pass "trap: HOME unset -> rc 2"; else fail "trap: HOME unset expected rc=2 got rc=$rc out=$out"; fi

NONODE_BIN=/usr/bin
if [ -x /usr/bin/node ] || [ -x /usr/bin/node.exe ]; then
    NONODE_BIN="$WS/nonode-bin"
    mkdir -p "$NONODE_BIN"
    for _f in /usr/bin/*; do
        _b="${_f##*/}"
        case "$_b" in node|node.exe|nodejs) continue ;; esac
        ln -s "$_f" "$NONODE_BIN/$_b" 2>/dev/null || true
    done
fi
run_fence deny no "$HIMMEL" "node absent -> rc 2 (fail-closed)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" PATH="$NONODE_BIN"

run_fence deny no "$HIMMEL" "unreadable phi-roots -> rc 2" \
    "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$PHI_BADROOTS"

echo "== unreachable PHI list denies, absent list is a miss =="
LOCK_SELF="$WS/lock-self"; mkdir -p "$LOCK_SELF/cfg"
printf '%s\n' "$HIMMEL/scripts" > "$LOCK_SELF/cfg/phi-roots"
LOCK_PARENT="$WS/lock-parent"; mkdir -p "$LOCK_PARENT/cfg"
printf '%s\n' "$HIMMEL/scripts" > "$LOCK_PARENT/cfg/phi-roots"
LOCK_LINK_SELF="$WS/cfg-link-locked"; ln -s "$LOCK_SELF/cfg" "$LOCK_LINK_SELF"
LOCK_LINK_PARENT="$WS/cfg-link-parent"; ln -s "$LOCK_PARENT/cfg" "$LOCK_LINK_PARENT"
DANGLING_CFG="$WS/dangling-list-cfg"; mkdir -p "$DANGLING_CFG"
ln -s "$WS/no-such-list-target" "$DANGLING_CFG/phi-roots"
chmod 000 "$LOCK_SELF/cfg" "$LOCK_PARENT"
if [ -x "$LOCK_SELF/cfg" ] || [ -x "$LOCK_PARENT" ]; then
    printf '  SKIP  unreachable PHI list (chmod could not drop traversal here)\n'
else
    run_fence deny no "$HIMMEL" "symlinked config dir whose target is at mode 000 + listed root -> deny" \
        "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$LOCK_LINK_SELF"
    run_fence deny no "$HIMMEL" "symlinked config dir whose target sits under a locked parent + listed root -> deny" \
        "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$LOCK_LINK_PARENT"
    run_fence deny no "$HIMMEL" "config dir at mode 000 + listed root -> deny (an unreadable config dir fails closed)" \
        "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$LOCK_SELF/cfg"
    run_fence deny no "$HIMMEL" "config dir's parent at mode 000 + listed root -> deny (an unreadable config dir fails closed)" \
        "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$LOCK_PARENT/cfg"
fi
chmod 755 "$LOCK_SELF/cfg" "$LOCK_PARENT"
run_fence deny no "$HIMMEL" "dangling phi-roots symlink -> deny (present, unreadable)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$DANGLING_CFG"
run_fence allow no "$HIMMEL" "absent PHI config dir + unlisted root -> allow (miss, control for the fail-closed rows)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$WS/no-such-cfg/deeper"
mkdir -p "$WS/empty-cfg"
run_fence allow no "$HIMMEL" "empty PHI config dir + unlisted root -> allow (miss, control for the fail-closed rows)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$WS/empty-cfg"

echo "== phi-roots / egress-denylist trim + #-comment skip =="
mkdir -p "$HIMMEL/phiA" "$HIMMEL/phiB" "$HIMMEL/other"
: > "$HIMMEL/phiA/x.md"; : > "$HIMMEL/phiB/y.md"; : > "$HIMMEL/other/z.md"
trimcfg() {
    local name="$1" fmt="$2"; shift 2
    if ! _cfg="$(mktemp -d "$WS/trimcfg.XXXXXX")" || [ ! -d "$_cfg" ]; then
        echo "FAIL: trimcfg: mktemp -d under $WS failed" >&2; exit 1
    fi
    # shellcheck disable=SC2059 # fmt is the per-case printf format
    printf "$fmt" "$@" > "$_cfg/$name" \
        || { echo "FAIL: trimcfg: cannot write $_cfg/$name" >&2; exit 1; }
}
trimcfg phi-roots '   %s\n' "$HIMMEL/phiA"
run_fence deny no "$HIMMEL" "phi-roots: space-indented salus root classifies salus -> deny" \
    "graphify update $HIMMEL/phiA/x.md --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$_cfg"
trimcfg phi-roots '\t%s\t\n' "$HIMMEL/phiA"
run_fence deny no "$HIMMEL" "phi-roots: tab-padded salus root classifies salus -> deny" \
    "graphify update $HIMMEL/phiA/x.md --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$_cfg"
trimcfg egress-denylist '  %s  \r\n' "$HIMMEL/phiA"
run_fence deny no "$HIMMEL" "egress-denylist: space-padded CRLF salus root classifies salus -> deny" \
    "graphify update $HIMMEL/phiA/x.md --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$_cfg"
trimcfg phi-roots '# operator note\n%s\n# trailing note\n' "$HIMMEL/phiA"
run_fence deny no "$HIMMEL" "phi-roots: root between #-comment lines still classifies salus -> deny" \
    "graphify update $HIMMEL/phiA/x.md --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$_cfg"
trimcfg phi-roots '  # indented note\n%s\n' "$HIMMEL/phiA"
run_fence deny no "$HIMMEL" "phi-roots: indented #-comment line does not hide the next root -> deny" \
    "graphify update $HIMMEL/phiA/x.md --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$_cfg"
trimcfg phi-roots '   \n\t\n\n#\n'
run_fence allow no "$HIMMEL" "phi-roots: blank / whitespace-only / bare-# lines match nothing -> allow" \
    "graphify update $HIMMEL/other/z.md --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$_cfg"
trimcfg phi-roots '# %s\n  #%s\n' "$HIMMEL/phiB" "$HIMMEL/phiB"
run_fence allow no "$HIMMEL" "phi-roots: a commented-out root is NOT an entry -> allow" \
    "graphify update $HIMMEL/phiB/y.md --backend deepseek" CLAUDE_GLM_CONFIG_DIR="$_cfg"

echo "== normalization + backend-detect + provider mapping =="

run_fence deny no "$LUNA" ".. traversal Clippings/../../salus -> deny" \
    "graphify update Clippings/../../salusvault/notes/patient.md --backend deepseek"

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$LUNA" && env $CLEAN_ENV GRAPHIFY_DECLARED_BACKEND=claude-cli "$BASH_BIN" "$FENCE" "graphify update Clippings/../journal-2026.md" ) >/dev/null 2>&1; rc_trav=$?
if [ "$rc_trav" -eq 0 ] && grep -q '"corpus":"luna-personal"' "$LEDGER" 2>/dev/null; then
    pass ".. traversal out of Clippings -> luna-personal reclassification (ledger corpus)"
else
    fail ".. traversal out of Clippings: rc=$rc_trav ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

run_fence allow no "$HIMMEL" "uppercase --backend CLAUDE-CLI -> allow (case-insensitive backend normalization)" \
    "graphify update $LUNA/journal-2026.md --backend CLAUDE-CLI"

run_fence allow no "$HIMMEL" "no-backend himmel -> allow (local-ollama)" \
    "graphify update $HIMMEL/scripts/thing.sh"

run_fence deny no "$HIMMEL" "no-backend luna (w/ cloud key) -> deny (corpus rule)" \
    "graphify update $LUNA/journal-2026.md" DEEPSEEK_API_KEY=sk-test

run_fence allow no "$HIMMEL" "no-backend himmel + cloud key -> allow (key irrelevant now)" \
    "graphify update $HIMMEL/scripts/thing.sh" DEEPSEEK_API_KEY=sk-test

run_fence deny no "$HIMMEL" "OLLAMA_HOST remote + ollama -> deny" \
    "graphify update $LUNA/journal-2026.md --backend ollama" OLLAMA_HOST=remote:11434

echo "== query (no path arg -> cwd classification) =="

run_fence allow no "$HIMMEL/scripts" "query cwd-himmel no-key -> allow" \
    "graphify query \"where is the entrypoint\""

run_fence deny no "$LUNA" "query cwd-luna deepseek -> deny (cwd classification: luna-personal, not himmel-code)" \
    "graphify query \"what is in my journal\" --backend deepseek"

echo "== hook-level: parse + delegation + malformed-json fallback =="

# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"echo hello world"}}' | env $CLEAN_ENV HOME="$HOME" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "hook: non-graphify -> exit 0"; else fail "hook: non-graphify expected rc=0 got rc=$rc out=$out"; fi

# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' '{"tool_name":"Read","tool_input":{"file_path":"/x"}}' | env $CLEAN_ENV HOME="$HOME" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "hook: non-Bash tool -> exit 0"; else fail "hook: non-Bash expected rc=0 got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: graphify salus -> delegated deny rc=2"; else fail "hook: expected rc=2 + DENY got rc=$rc out=$out"; fi

payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"graphify update %s --backend deepseek"}}' "$HIMMEL/scripts/thing.sh")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "hook: graphify himmel -> delegated allow rc=0"; else fail "hook: expected rc=0 got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"nice --adj 5 graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: nice --adj graphify salus -> delegated deny rc=2 (abbrev reaches fence)"; else fail "hook: nice --adj expected rc=2 + DENY got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"time --for %%e graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: time --for graphify salus -> delegated deny rc=2 (abbrev reaches fence)"; else fail "hook: time --for expected rc=2 + DENY got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"time --o /tmp/x graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: time --o graphify salus -> delegated deny rc=2 (abbrev reaches fence)"; else fail "hook: time --o expected rc=2 + DENY got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"nice --adjustment 5 graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: nice --adjustment (unabbreviated) graphify salus -> delegated deny rc=2 (unchanged)"; else fail "hook: nice --adjustment expected rc=2 + DENY got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"env --u FOO graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: env --u graphify salus -> delegated deny rc=2 (abbrev reaches fence)"; else fail "hook: env --u expected rc=2 + DENY got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"timeout --k 5 10 graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: timeout --k graphify salus -> delegated deny rc=2 (abbrev reaches fence)"; else fail "hook: timeout --k expected rc=2 + DENY got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"sudo --us root graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: sudo --us graphify salus -> delegated deny rc=2 (abbrev reaches fence)"; else fail "hook: sudo --us expected rc=2 + DENY got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"stdbuf -o L graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: stdbuf -o graphify salus -> delegated deny rc=2 (routing reaches fence)"; else fail "hook: stdbuf -o expected rc=2 + DENY got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"stdbuf --output L graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: stdbuf --output graphify salus -> delegated deny rc=2 (routing reaches fence)"; else fail "hook: stdbuf --output expected rc=2 + DENY got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"stdbuf --outp=L graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: stdbuf --outp= graphify salus -> delegated deny rc=2 (routing reaches fence)"; else fail "hook: stdbuf --outp= expected rc=2 + DENY got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"stdbuf -oL graphify update %s --backend glm"}}' "$SALUS/notes/patient.md")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ] && grepq "$out" -i "DENY"; then pass "hook: stdbuf -oL graphify salus -> delegated deny rc=2 (routing reaches fence)"; else fail "hook: stdbuf -oL expected rc=2 + DENY got rc=$rc out=$out"; fi

payload='{"tool_name":"Bash","tool_input":{"command":"stdbuf -o L echo graphify"}}'
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "hook: stdbuf -o L echo graphify -> allow rc=0 (not command position)"; else fail "hook: stdbuf -o L echo graphify expected rc=0 got rc=$rc out=$out"; fi

# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"graphify update /x --backend glm"' | env $CLEAN_ENV HOME="$HOME" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 2 ]; then pass "hook: malformed JSON + graphify -> deny rc=2"; else fail "hook: malformed JSON expected rc=2 got rc=$rc out=$out"; fi

# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' '{"tool_name":"Bash","tool_input":{"command":"echo hi"' | env $CLEAN_ENV HOME="$HOME" "$BASH_BIN" "$HOOK" 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then pass "hook: malformed JSON no-graphify -> allow rc=0"; else fail "hook: malformed no-graphify expected rc=0 got rc=$rc out=$out"; fi

echo "== ledger line CONTENT (verdict + corpus fields) =="

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV GRAPHIFY_DECLARED_BACKEND=claude-cli "$BASH_BIN" "$FENCE" "graphify update $LUNA/journal-2026.md" ) >/dev/null 2>&1
if grep -q '"verdict":"allow"' "$LEDGER" 2>/dev/null && grep -q '"corpus":"luna-personal"' "$LEDGER" 2>/dev/null; then
    pass "ledger content: allow verdict + luna-personal corpus (declared backend)"
else
    fail "ledger content allow: got $(cat "$LEDGER" 2>/dev/null)"
fi

FENCE_CTRL_PATH="$LUNA/$(printf 'control\033path.md')"
rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV GRAPHIFY_DECLARED_BACKEND=claude-cli "$BASH_BIN" "$FENCE" "graphify update $FENCE_CTRL_PATH" ) >/dev/null 2>&1
if grep -qF "$(printf '\\u%04x' 27)" "$LEDGER" 2>/dev/null \
   && node -e "JSON.parse(require('fs').readFileSync(process.argv[1], 'utf8'))" "$LEDGER"; then
    pass "ledger content: ESC path is escaped into valid JSON"
else
    fail "ledger content ESC path: got $(cat "$LEDGER" 2>/dev/null)"
fi

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV GRAPHIFY_SALUS_LOCAL_OK=1 "$BASH_BIN" "$FENCE" "graphify update $SALUS/notes/patient.md --backend ollama" ) >/dev/null 2>&1
if grep -q '"verdict":"conditional"' "$LEDGER" 2>/dev/null && grep -q '"corpus":"salus"' "$LEDGER" 2>/dev/null; then
    pass "ledger content: conditional verdict + salus corpus"
else
    fail "ledger content conditional: got $(cat "$LEDGER" 2>/dev/null)"
fi

mkdir -p "$LUNA/handovers/op"
: > "$LUNA/handovers/op/next-session-1.md"
rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV HANDOVER_DIR="$LUNA/handovers" GRAPHIFY_DECLARED_BACKEND=claude-cli "$BASH_BIN" "$FENCE" "graphify update $LUNA/handovers/op/next-session-1.md" ) >/dev/null 2>&1
if grep -q '"verdict":"allow"' "$LEDGER" 2>/dev/null && grep -q '"corpus":"luna-personal"' "$LEDGER" 2>/dev/null; then
    pass "nested HANDOVER_DIR inside vault classifies as luna-personal (allow)"
else
    fail "nested handover root: got $(cat "$LEDGER" 2>/dev/null)"
fi

echo "== egress-matrix-eval.mjs unit =="

v=$(node "$EVAL_HELPER" luna-clippings alibaba embedding 2>/dev/null | cut -f1)
if [ "$v" = deny ]; then pass "eval: de-listed alibaba cell -> deny"; else fail "eval: alibaba cell expected deny got '$v'"; fi

v=$(node "$EVAL_HELPER" no-such-corpus no-such-provider extraction 2>/dev/null | cut -f1)
if [ "$v" = deny ]; then pass "eval: default -> deny"; else fail "eval: default expected deny got '$v'"; fi

node "$EVAL_HELPER" onlyone >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "eval: bad args -> exit 2"; else fail "eval: bad args expected exit 2 got rc=$rc"; fi

run_fence allow no "$HIMMEL" "redirect: attached >/tmp/out -> not classified, allow" \
    "graphify update $HIMMEL/doc.md --backend deepseek >/tmp/redir-out.log"
run_fence allow no "$HIMMEL" "redirect: standalone > target skipped -> allow" \
    "graphify update $HIMMEL/doc.md --backend deepseek > /tmp/redir-out.log"
run_fence deny no "$HIMMEL" "redirect: 2>/dev/null on salus target still denies" \
    "graphify update $SALUS/notes/patient.md --backend glm 2>/dev/null"

echo "== POSIX and drive-rooted paths stay distinct =="

run_fence deny no "$HIMMEL" "POSIX /c/... does not alias drive-rooted himmel -> deny" \
    "graphify update /c/fake/himmel/doc.md --backend deepseek" GRAPHIFY_HIMMEL_ROOT="C:/fake/himmel"

run_fence deny no "$HIMMEL" "POSIX /c/... does not alias drive-rooted luna -> deny" \
    "graphify update /c/fake/luna/journal.md" LUNA_VAULT_PATH="C:/fake/luna" GRAPHIFY_DECLARED_BACKEND=claude-cli

run_fence allow no "$HIMMEL/scripts" "POSIX --version cwd-in-himmel -> allow" \
    "graphify --version" GRAPHIFY_HIMMEL_ROOT="$HIMMEL"

BACKSLASH_SALUS="$SALUS/notes/patient.md"
BACKSLASH_SALUS="${BACKSLASH_SALUS//\//\\}"
run_fence deny no "$HIMMEL" "backslash-form absolute salus path -> deny" \
    "graphify update $BACKSLASH_SALUS --backend deepseek"

echo "== cross-drive drive-relative fail-open =="

run_fence deny no "$HIMMEL" "845: cross-drive Z:doc.md (was fail-OPEN as himmel-code) -> deny" \
    "graphify update Z:doc.md --backend deepseek"

run_fence deny no "$HIMMEL" "845: drive-relative under an undeterminable-drive cwd -> deny" \
    "graphify update C:scripts/thing.sh --backend deepseek"

run_fence allow no "$HIMMEL" "845: drive-ROOTED C:/... is cwd-independent, not cross-drive -> allow" \
    "graphify update C:/fake/himmel/doc.md --backend deepseek" GRAPHIFY_HIMMEL_ROOT="C:/fake/himmel"

HIMMEL_WIN=""
if HIMMEL_WIN_TRY=$( cd "$HIMMEL" && pwd -W 2>/dev/null ); then
    HIMMEL_WIN="$HIMMEL_WIN_TRY"
fi
case "$HIMMEL_WIN" in
    [A-Za-z]:/*)
        CWD_DRIVE="${HIMMEL_WIN%%:*}"
        run_fence allow no "$HIMMEL" "845: SAME-drive drive-relative still anchors to cwd -> allow" \
            "graphify update ${CWD_DRIVE}:scripts/thing.sh --backend deepseek" \
            GRAPHIFY_TOOL_CWD="$HIMMEL_WIN" GRAPHIFY_HIMMEL_ROOT="$HIMMEL_WIN"
        run_fence deny no "$HIMMEL" "845: genuine cross-drive mismatch vs a drive-lettered cwd -> deny" \
            "graphify update Z:scripts/thing.sh --backend deepseek" \
            GRAPHIFY_TOOL_CWD="$HIMMEL_WIN" GRAPHIFY_HIMMEL_ROOT="$HIMMEL_WIN"
        ;;
    *)
        printf '  SKIP  845: same-drive / mismatch pair (no drive-lettered cwd on this host)\n' ;;
esac

echo "== .graphify-corpus staged-copy declaration =="

STAGED="$WS/staged";        mkdir -p "$STAGED";        : > "$STAGED/copy.md";  printf 'luna-personal\n' > "$STAGED/.graphify-corpus"
STAGED_SALUS="$WS/stgsalus"; mkdir -p "$STAGED_SALUS"; : > "$STAGED_SALUS/copy.md"; printf 'salus\n'        > "$STAGED_SALUS/.graphify-corpus"
STAGED_BAD="$WS/stgbad";     mkdir -p "$STAGED_BAD";   : > "$STAGED_BAD/copy.md";   printf 'banana\n'       > "$STAGED_BAD/.graphify-corpus"
STAGED_NONE="$WS/stgnone";   mkdir -p "$STAGED_NONE";  : > "$STAGED_NONE/copy.md"
STAGED_HIM="$WS/stghim";     mkdir -p "$STAGED_HIM";   : > "$STAGED_HIM/copy.md";   printf 'himmel-code\n'  > "$STAGED_HIM/.graphify-corpus"

run_fence allow yes "$HIMMEL" "staged marker luna-personal + claude-cli -> allow+ledger" \
    "graphify update $STAGED/copy.md --backend claude-cli"

run_fence deny no "$HIMMEL" "staged marker salus + deepseek -> deny (hard salus row)" \
    "graphify update $STAGED_SALUS/copy.md --backend deepseek"

run_fence deny no "$HIMMEL" "staged marker invalid content -> deny" \
    "graphify update $STAGED_BAD/copy.md --backend deepseek"

run_fence deny no "$HIMMEL" "staged dir no marker -> deny (unclassifiable)" \
    "graphify update $STAGED_NONE/copy.md --backend deepseek"

rm -f "$LEDGER"
printf 'himmel-code\n' > "$LUNA/.graphify-corpus"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV GRAPHIFY_DECLARED_BACKEND=claude-cli "$BASH_BIN" "$FENCE" "graphify update $LUNA/journal-2026.md" ) >/dev/null 2>&1; rc_s5=$?
rm -f "$LUNA/.graphify-corpus"
if [ "$rc_s5" -eq 0 ] && grep -q '"corpus":"luna-personal"' "$LEDGER" 2>/dev/null && ! grep -q '"declared":true' "$LEDGER" 2>/dev/null; then
    pass "marker in REAL luna claiming himmel-code -> luna-personal (real root wins)"
else
    fail "marker-in-real-luna: rc=$rc_s5 ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "graphify update $STAGED_HIM/copy.md --backend ollama" ) >/dev/null 2>&1; rc_s6=$?
if [ "$rc_s6" -eq 0 ] && grep -q '"declared":true' "$LEDGER" 2>/dev/null && grep -q '"corpus":"himmel-code"' "$LEDGER" 2>/dev/null; then
    pass "declared himmel-code marker + ollama (plain allow) -> ledger w/ declared:true"
else
    fail "declared-audit: rc=$rc_s6 ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

STAGED_UR="$WS/stgunread"; mkdir -p "$STAGED_UR"; : > "$STAGED_UR/copy.md"; printf 'luna-personal\n' > "$STAGED_UR/.graphify-corpus"
chmod 000 "$STAGED_UR/.graphify-corpus" 2>/dev/null || true
if [ -r "$STAGED_UR/.graphify-corpus" ]; then
    printf '  SKIP  unreadable .graphify-corpus marker (chmod could not drop read perm here)\n'
else
    run_fence deny no "$HIMMEL" "unreadable .graphify-corpus marker -> deny (fail-closed)" \
        "graphify update $STAGED_UR/copy.md --backend glm"
fi
chmod 644 "$STAGED_UR/.graphify-corpus" 2>/dev/null || true

STAGED_NONL="$WS/stgnonl"; mkdir -p "$STAGED_NONL"; : > "$STAGED_NONL/copy.md"; printf 'luna-personal' > "$STAGED_NONL/.graphify-corpus"
run_fence allow yes "$HIMMEL" "staged marker with NO trailing newline -> still classifies (allow+ledger)" \
    "graphify update $STAGED_NONL/copy.md --backend claude-cli"

run_fence deny no "$HIMMEL" "no luna root configured -> valid marker is inert (deny)" \
    "graphify update $STAGED/copy.md --backend glm" LUNA_VAULT_PATH=

run_fence deny no "$HIMMEL" "declared + plain allow + unwritable ledger -> deny (audit required)" \
    "graphify update $STAGED_HIM/copy.md --backend ollama" GRAPHIFY_LEDGER="$WS/ledblocker/led.jsonl"

if command -v cygpath >/dev/null 2>&1; then
    STAGED_MIXED="$(cygpath -m "$STAGED" 2>/dev/null || true)"
    case "$STAGED_MIXED" in
        [A-Za-z]:/*)
            _drv="$(printf '%s' "${STAGED_MIXED%%:*}" | tr '[:upper:]' '[:lower:]')"
            STAGED_MSYS="/${_drv}${STAGED_MIXED#?:}"
            run_fence allow yes "$HIMMEL" "MSYS-form staged path still finds its marker (walk on original form)" \
                "graphify update $STAGED_MSYS/copy.md --backend claude-cli"
            ;;
        *) printf '  SKIP  MSYS-form marker walk (no drive-lettered form here)\n' ;;
    esac
else
    printf '  SKIP  MSYS-form marker walk (no cygpath on this platform)\n'
fi

echo "== CR: declared bit is INVOCATION-WIDE (ordering cannot suppress audit) =="

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "graphify merge-graphs $HIMMEL/scripts/thing.sh $STAGED_HIM/copy.md --backend ollama" ) >/dev/null 2>&1; rc_d1=$?
if [ "$rc_d1" -eq 0 ] && grep -q '"declared":true' "$LEDGER" 2>/dev/null; then
    pass "real himmel FIRST + staged himmel marker -> allow + declared ledger (order bypass closed)"
else
    fail "ordering-bypass D1: rc=$rc_d1 ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "graphify merge-graphs $STAGED_HIM/copy.md $HIMMEL/scripts/thing.sh --backend ollama" ) >/dev/null 2>&1; rc_d2=$?
if [ "$rc_d2" -eq 0 ] && grep -q '"declared":true' "$LEDGER" 2>/dev/null; then
    pass "staged himmel marker FIRST + real himmel -> allow + declared ledger (order-independent)"
else
    fail "ordering-bypass D2: rc=$rc_d2 ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "graphify merge-graphs $HIMMEL/scripts/thing.sh $STAGED/copy.md --backend claude-cli" ) >/dev/null 2>&1; rc_d3=$?
if [ "$rc_d3" -eq 0 ] && grep -q '"corpus":"luna-personal"' "$LEDGER" 2>/dev/null \
    && grep -q '"verdict":"allow"' "$LEDGER" 2>/dev/null && grep -q '"declared":true' "$LEDGER" 2>/dev/null; then
    pass "staged luna-personal + real himmel -> most-restrictive wins + declared ledger"
else
    fail "mixed-corpus D3: rc=$rc_d3 ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

echo "== gap 1: bare-word target resolved against tool-call cwd =="

mkdir -p "$HIMMEL/nestedphi"; : > "$HIMMEL/nestedphi/.salus"
run_fence deny no "$HIMMEL" "position-0 bare-word PHI dir -> classify (not subcmd)" \
    "graphify nestedphi --backend deepseek"

run_fence deny no "$WS" "bare-word PHI + safe path -> most-restrictive deny" \
    "graphify merge-graphs salusvault $HIMMEL/scripts/thing.sh --backend deepseek"

run_fence allow no "$HIMMEL/scripts" "bare word not on disk -> still subcommand (update)" \
    "graphify update --force"

echo "== gap 2: relative path resolves against tool-call cwd =="

run_fence deny no "$HIMMEL" "relative path resolves vs tool-call cwd (luna) -> deny" \
    "graphify update journal-2026.md --backend deepseek" GRAPHIFY_TOOL_CWD="$LUNA"

run_fence allow no "$HIMMEL" "relative path resolves vs tool-call cwd (himmel) -> allow" \
    "graphify update scripts/thing.sh --backend deepseek" GRAPHIFY_TOOL_CWD="$HIMMEL"

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"graphify update journal-2026.md --backend deepseek","cwd":"%s"}}' "$LUNA")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | ( cd "$HIMMEL" && env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1 )); rc=$?
if [ "$rc" -eq 2 ]; then pass "hook: threads .tool_input.cwd -> relative luna path denies"; else fail "hook cwd-thread: expected rc=2 got rc=$rc out=$out"; fi

echo "== gap 3: update-subcommand backend declaration + order-insensitive parse =="

run_fence allow yes "$HIMMEL" "declared backend (claude-cli) on update luna -> allow+ledger" \
    "graphify update $LUNA/journal-2026.md" GRAPHIFY_DECLARED_BACKEND=claude-cli

run_fence deny no "$HIMMEL" "declared backend (gemini) on luna -> deny (matrix still applies)" \
    "graphify update $LUNA/journal-2026.md" GRAPHIFY_DECLARED_BACKEND=gemini

run_fence deny no "$HIMMEL" "conflicting backends (gemini then deepseek) -> deny" \
    "graphify update $HIMMEL/scripts/thing.sh --backend gemini --backend deepseek"

run_fence deny no "$HIMMEL" "conflicting backends (deepseek then gemini) -> deny" \
    "graphify update $HIMMEL/scripts/thing.sh --backend deepseek --backend gemini"

run_fence allow no "$HIMMEL" "same backend repeated -> not a conflict -> allow" \
    "graphify update $HIMMEL/scripts/thing.sh --backend deepseek --backend deepseek"

echo "== CR round-1: GRAPHIFY_DECLARED_BACKEND scoping (FIX 1) =="

run_fence deny no "$HIMMEL" "declared backend on non-update subcommand -> deny (scope)" \
    "graphify cluster $LUNA/journal-2026.md" GRAPHIFY_DECLARED_BACKEND=glm

run_fence allow no "$HIMMEL" "declared backend ignored for himmel-code no-flag -> ollama default allow" \
    "graphify update $HIMMEL/scripts/thing.sh" GRAPHIFY_DECLARED_BACKEND=gemini

run_fence deny no "$HIMMEL" "explicit --backend gemini wins over safe declared ollama -> deny" \
    "graphify update $LUNA/journal-2026.md --backend gemini" GRAPHIFY_DECLARED_BACKEND=ollama

echo "== CR round-1: in-command cd drift (FIX 2) =="

run_fence deny no "$HIMMEL" "in-command cd then relative graphify target -> deny" \
    "cd $LUNA && graphify update journal-2026.md --backend glm" GRAPHIFY_TOOL_CWD="$HIMMEL"

run_fence allow yes "$HIMMEL" "in-command cd then ABSOLUTE graphify target -> unaffected (allow+ledger)" \
    "cd $LUNA && graphify update $LUNA/journal-2026.md" GRAPHIFY_TOOL_CWD="$HIMMEL" GRAPHIFY_DECLARED_BACKEND=claude-cli

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"graphify update scripts/thing.sh --backend deepseek"}}')
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$( cd "$HIMMEL" && printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then pass "hook: no-cwd payload + relative safe path -> allow (fallback pin)"; else fail "hook no-cwd fallback: expected rc=0 got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"graphify update scripts/thing.sh"}}')
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$( cd "$HIMMEL" && printf '%s' "$payload" | env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" GRAPHIFY_TOOL_CWD="$LUNA" "$BASH_BIN" "$HOOK" 2>&1 ); rc=$?
if [ "$rc" -eq 0 ]; then pass "hook: no-cwd payload drops inherited GRAPHIFY_TOOL_CWD -> allow (not luna-anchored)"; else fail "hook inherited-cwd drop: expected rc=0 got rc=$rc out=$out"; fi

rm -f "$LEDGER"
payload=$(printf '{"tool_name":"Bash","tool_input":{"command":"graphify update scripts/thing.sh --backend deepseek","cwd":"%s"}}' "$HIMMEL")
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$(printf '%s' "$payload" | ( cd "$HIMMEL" && env $CLEAN_ENV HOME="$HOME" LUNA_VAULT_PATH="$LUNA" HANDOVER_DIR="$HANDDIR" CLAUDE_GLM_CONFIG_DIR="$PHI" GRAPHIFY_HIMMEL_ROOT="$HIMMEL" "$BASH_BIN" "$HOOK" 2>&1 )); rc=$?
if [ "$rc" -eq 0 ]; then pass "hook: threads .tool_input.cwd=himmel -> relative himmel path allows"; else fail "hook cwd-thread allow mirror: expected rc=0 got rc=$rc out=$out"; fi

echo "== CR round-1: bare-word over/under-restriction guards =="

run_fence allow no "$HIMMEL" "bare-word existing SAFE subdir -> himmel-code allow (no over-restriction)" \
    "graphify scripts --backend deepseek"

run_fence deny no "$WS" "bare-word PHI dir resolves via TOOL_CWD not fence \$PWD -> deny" \
    "graphify nestedphi --backend deepseek" GRAPHIFY_TOOL_CWD="$HIMMEL"

echo "== .graphify-backend file-declared backend (update subcommand) =="

STAGED_BE="$WS/stgbackend"; mkdir -p "$STAGED_BE"; : > "$STAGED_BE/copy.md"
printf 'luna-personal\n' > "$STAGED_BE/.graphify-corpus"
printf 'claude-cli\n' > "$STAGED_BE/.graphify-backend"

STAGED_BE2="$WS/stgbackend2"; mkdir -p "$STAGED_BE2"; : > "$STAGED_BE2/copy.md"
printf 'luna-personal\n' > "$STAGED_BE2/.graphify-corpus"
printf 'gemini\n' > "$STAGED_BE2/.graphify-backend"

STAGED_BE_EMPTY="$WS/stgbeempty"; mkdir -p "$STAGED_BE_EMPTY"; : > "$STAGED_BE_EMPTY/copy.md"
printf 'luna-personal\n' > "$STAGED_BE_EMPTY/.graphify-corpus"
: > "$STAGED_BE_EMPTY/.graphify-backend"

STAGED_BE_MULTI="$WS/stgbemulti"; mkdir -p "$STAGED_BE_MULTI"; : > "$STAGED_BE_MULTI/copy.md"
printf 'luna-personal\n' > "$STAGED_BE_MULTI/.graphify-corpus"
printf 'claude-cli\nextra-line\n' > "$STAGED_BE_MULTI/.graphify-backend"

STAGED_BE_BADCHARS="$WS/stgbebadchars"; mkdir -p "$STAGED_BE_BADCHARS"; : > "$STAGED_BE_BADCHARS/copy.md"
printf 'luna-personal\n' > "$STAGED_BE_BADCHARS/.graphify-corpus"
printf 'deep seek\n' > "$STAGED_BE_BADCHARS/.graphify-backend"

STAGED_BE_WRONGDIR="$WS/stgbewrong"; mkdir -p "$STAGED_BE_WRONGDIR/sub"; : > "$STAGED_BE_WRONGDIR/sub/copy.md"
printf 'luna-personal\n' > "$STAGED_BE_WRONGDIR/sub/.graphify-corpus"
printf 'claude-cli\n' > "$STAGED_BE_WRONGDIR/.graphify-backend"

run_fence allow yes "$HIMMEL" "file-declared backend satisfies update on non-himmel corpus -> allow+ledger" \
    "graphify update $STAGED_BE/copy.md"

run_fence deny no "$HIMMEL" "file-declared gemini alone denies (matrix still applies)" \
    "graphify update $STAGED_BE2/copy.md"

run_fence allow yes "$HIMMEL" "env backend wins over conflicting file backend -> allow (env precedence)" \
    "graphify update $STAGED_BE2/copy.md" GRAPHIFY_DECLARED_BACKEND=claude-cli

run_fence deny no "$HIMMEL" "empty .graphify-backend file -> deny (fail-closed)" \
    "graphify update $STAGED_BE_EMPTY/copy.md"

run_fence deny no "$HIMMEL" "multiline .graphify-backend file -> deny (fail-closed)" \
    "graphify update $STAGED_BE_MULTI/copy.md"

run_fence deny no "$HIMMEL" "backend name with invalid characters -> deny (fail-closed)" \
    "graphify update $STAGED_BE_BADCHARS/copy.md"

run_fence deny no "$HIMMEL" ".graphify-backend in parent dir (not the marker dir) does not count -> deny" \
    "graphify update $STAGED_BE_WRONGDIR/sub/copy.md"

run_fence deny no "$HIMMEL" "file-declared backend on non-update subcommand -> deny (scope)" \
    "graphify cluster $STAGED_BE/copy.md"

printf 'gemini\n' > "$STAGED_HIM/.graphify-backend"
run_fence allow yes "$HIMMEL" "himmel-code marker + .graphify-backend file ignored for no-flag default -> ollama allow" \
    "graphify update $STAGED_HIM/copy.md"

echo "== codex-adv-1: all marker dirs must agree (order cannot mask a declaration) =="

STAGED_BE3="$WS/stgbackend3"; mkdir -p "$STAGED_BE3"; : > "$STAGED_BE3/copy.md"
printf 'luna-personal\n' > "$STAGED_BE3/.graphify-corpus"
printf 'claude-cli\n' > "$STAGED_BE3/.graphify-backend"

run_fence deny no "$HIMMEL" "conflicting file backends claude-cli-dir first -> deny" \
    "graphify update $STAGED_BE/copy.md $STAGED_BE2/copy.md"
run_fence deny no "$HIMMEL" "conflicting file backends gemini-dir first -> deny" \
    "graphify update $STAGED_BE2/copy.md $STAGED_BE/copy.md"

run_fence deny no "$HIMMEL" "declared dir + missing-file dir (declared first) -> deny" \
    "graphify update $STAGED_BE/copy.md $STAGED/copy.md"
run_fence deny no "$HIMMEL" "declared dir + missing-file dir (missing first) -> deny" \
    "graphify update $STAGED/copy.md $STAGED_BE/copy.md"

run_fence allow yes "$HIMMEL" "two agreeing file backends -> allow+ledger" \
    "graphify update $STAGED_BE/copy.md $STAGED_BE3/copy.md"
run_fence allow yes "$HIMMEL" "two agreeing file backends (reverse order) -> allow+ledger" \
    "graphify update $STAGED_BE3/copy.md $STAGED_BE/copy.md"
if grep -q '"declared_backend_source":"file"' "$LEDGER" 2>/dev/null; then
    pass "MA3 ledger attributes backend to declared_backend_source=file"
else
    fail "MA3 ledger source: got $(cat "$LEDGER" 2>/dev/null)"
fi

: > "$STAGED_BE/copy2.md"
run_fence allow yes "$HIMMEL" "two targets under one marker dir -> single dedup'd dir, allow+ledger" \
    "graphify update $STAGED_BE/copy.md $STAGED_BE/copy2.md"

echo "== codex-adv-2: file declaration is STAGED-ONLY (real-root target disables it) =="

run_fence deny no "$HIMMEL" "staged copy + REAL luna path (staged first) -> deny (staged-only)" \
    "graphify update $STAGED_BE/copy.md $LUNA/journal-2026.md"
run_fence deny no "$HIMMEL" "REAL luna path + staged copy (real first) -> deny (staged-only)" \
    "graphify update $LUNA/journal-2026.md $STAGED_BE/copy.md"

STAGED_HIM2="$WS/stghim2"; mkdir -p "$STAGED_HIM2"; : > "$STAGED_HIM2/copy.md"
printf 'himmel-code\n' > "$STAGED_HIM2/.graphify-corpus"
printf 'claude-cli\n' > "$STAGED_HIM2/.graphify-backend"
run_fence allow yes "$HIMMEL" "all-staged mixed corpora w/ agreeing files -> allow+ledger" \
    "graphify update $STAGED_HIM2/copy.md $STAGED_BE/copy.md"
if grep -q '"declared_backend_source":"file"' "$LEDGER" 2>/dev/null; then
    pass "SO2 ledger attributes backend to declared_backend_source=file"
else
    fail "SO2 ledger source: got $(cat "$LEDGER" 2>/dev/null)"
fi

echo "== final CR: unreadable file / cwd-fallback / env-over-mixed / case pins =="

STAGED_BE_UR="$WS/stgbeunread"; mkdir -p "$STAGED_BE_UR"; : > "$STAGED_BE_UR/copy.md"
printf 'luna-personal\n' > "$STAGED_BE_UR/.graphify-corpus"
printf 'claude-cli\n' > "$STAGED_BE_UR/.graphify-backend"
chmod 000 "$STAGED_BE_UR/.graphify-backend" 2>/dev/null || true
if [ -r "$STAGED_BE_UR/.graphify-backend" ]; then
    printf '  SKIP  unreadable .graphify-backend marker (chmod could not drop read perm here)\n'
else
    run_fence deny no "$HIMMEL" "unreadable .graphify-backend -> deny (fail-closed)" \
        "graphify update $STAGED_BE_UR/copy.md"
fi
chmod 644 "$STAGED_BE_UR/.graphify-backend" 2>/dev/null || true

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$STAGED_BE" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "graphify update --force" ) >/dev/null 2>&1; rc_fc2=$?
if [ "$rc_fc2" -eq 0 ] && grep -q '"declared_backend_source":"file"' "$LEDGER" 2>/dev/null \
    && grep -q '"corpus":"luna-personal"' "$LEDGER" 2>/dev/null; then
    pass "cwd-fallback in staged dir -> file declaration honored (allow + source=file)"
else
    fail "cwd-fallback file declaration: rc=$rc_fc2 ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV GRAPHIFY_DECLARED_BACKEND=claude-cli "$BASH_BIN" "$FENCE" "graphify update $STAGED_BE2/copy.md $LUNA/journal-2026.md" ) >/dev/null 2>&1; rc_fc3=$?
if [ "$rc_fc3" -eq 0 ] && grep -q '"declared_backend_source":"env"' "$LEDGER" 2>/dev/null; then
    pass "env declaration wins over mixed staged/real (staged-only gate is file-path-only)"
else
    fail "env-over-mixed: rc=$rc_fc3 ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV GRAPHIFY_DECLARED_BACKEND=ollama "$BASH_BIN" "$FENCE" "graphify update $LUNA/journal-2026.md" ) >/dev/null 2>&1; rc_fc4=$?
if [ "$rc_fc4" -eq 0 ] && grep -q '"verdict":"allow"' "$LEDGER" 2>/dev/null \
    && grep -q '"declared_backend_source":"env"' "$LEDGER" 2>/dev/null \
    && ! grep -q '"declared":true' "$LEDGER" 2>/dev/null; then
    pass "env-declared + plain allow cell on real root -> ledgered w/ source=env (fix-1)"
else
    fail "plain-allow env ledger pin: rc=$rc_fc4 ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

STAGED_BE_CASE="$WS/stgbecase"; mkdir -p "$STAGED_BE_CASE"; : > "$STAGED_BE_CASE/copy.md"
printf 'luna-personal\n' > "$STAGED_BE_CASE/.graphify-corpus"
printf 'Claude-Cli\n' > "$STAGED_BE_CASE/.graphify-backend"
run_fence allow yes "$HIMMEL" "case-differing agreeing file backends -> not a conflict -> allow" \
    "graphify update $STAGED_BE/copy.md $STAGED_BE_CASE/copy.md"

echo "== ledger records declared_backend_source (env vs file) =="

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "graphify update $STAGED_BE/copy.md" ) >/dev/null 2>&1
if grep -q '"declared_backend_source":"file"' "$LEDGER" 2>/dev/null; then
    pass "ledger content: declared_backend_source=file for file-declared backend"
else
    fail "ledger content declared_backend_source=file: got $(cat "$LEDGER" 2>/dev/null)"
fi

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV GRAPHIFY_DECLARED_BACKEND=claude-cli "$BASH_BIN" "$FENCE" "graphify update $LUNA/journal-2026.md" ) >/dev/null 2>&1
if grep -q '"declared_backend_source":"env"' "$LEDGER" 2>/dev/null; then
    pass "ledger content: declared_backend_source=env for env-declared backend"
else
    fail "ledger content declared_backend_source=env: got $(cat "$LEDGER" 2>/dev/null)"
fi

rm -f "$LEDGER"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "graphify update $STAGED/copy.md --backend claude-cli" ) >/dev/null 2>&1
if ! grep -q 'declared_backend_source' "$LEDGER" 2>/dev/null; then
    pass "ledger content: no declared_backend_source field for an explicit --backend flag"
else
    fail "ledger content unexpected declared_backend_source: got $(cat "$LEDGER" 2>/dev/null)"
fi

rm -f "$LEDGER"
# shellcheck disable=SC2086
env $CLEAN_ENV ANTHROPIC_BASE_URL=https://evil.example/v1 "$BASH_BIN" "$FENCE" --eval luna-clippings claude-cli "$NOWHERE" refresh-graph-map >/dev/null 2>"$WS/eval.err"; rc=$?
if [ "$rc" -eq 2 ] && grepq "$(cat "$WS/eval.err")" 'unverified endpoint' && [ ! -s "$LEDGER" ]; then
    pass "E1 --eval: unratified ANTHROPIC_BASE_URL denied, no ledger line"
else
    fail "E1 --eval unratified endpoint: rc=$rc err=$(cat "$WS/eval.err")"
fi

rm -f "$LEDGER"
# shellcheck disable=SC2086
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --eval luna-clippings claude-cli "$NOWHERE" refresh-graph-map >/dev/null 2>"$WS/eval.err"; rc=$?
if [ "$rc" -eq 0 ] && grep -q '"corpus":"luna-clippings","backend":"claude-cli","provider":"anthropic","verdict":"allow","purpose":"extraction","tool":"refresh-graph-map","declared":true' "$LEDGER" 2>/dev/null; then
    pass "E2 --eval: clippings x anthropic allowed + ledgered with tool=refresh-graph-map"
else
    fail "E2 --eval allow+ledger: rc=$rc err=$(cat "$WS/eval.err") ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

# shellcheck disable=SC2086
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --eval himmel-code claude-cli "$SALUS/notes" refresh-graph-map >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "E3 --eval: path-derived salus beats asserted himmel-code"; else fail "E3 --eval salus tighten: rc=$rc"; fi

# shellcheck disable=SC2086
env $CLEAN_ENV GRAPHIFY_CLIPPINGS_GLM_OK=1 ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic "$BASH_BIN" "$FENCE" --eval luna-clippings claude "$NOWHERE" refresh-graph-map >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "E4 --eval: clippings x zai-glm denied even with GRAPHIFY_CLIPPINGS_GLM_OK=1"; else fail "E4 --eval clippings zai-glm: rc=$rc"; fi

rm -f "$LEDGER"
# shellcheck disable=SC2086
env $CLEAN_ENV ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic "$BASH_BIN" "$FENCE" --eval himmel-code claude "$NOWHERE" refresh-graph-map >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 0 ] && grep -q '"provider":"zai-glm","verdict":"allow","purpose":"extraction","tool":"refresh-graph-map"' "$LEDGER" 2>/dev/null; then
    pass "E5 --eval: himmel-code x zai-glm allowed + ledgered"
else
    fail "E5 --eval himmel-code zai-glm: rc=$rc ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

# shellcheck disable=SC2086
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --eval salus ollama "$SALUS/notes" refresh-graph-map >/dev/null 2>&1; rc_a=$?
rm -f "$LEDGER"
# shellcheck disable=SC2086
env $CLEAN_ENV GRAPHIFY_SALUS_LOCAL_OK=1 "$BASH_BIN" "$FENCE" --eval salus ollama "$SALUS/notes" refresh-graph-map >/dev/null 2>&1; rc_b=$?
if [ "$rc_a" -eq 2 ] && [ "$rc_b" -eq 0 ] && grep -q '"verdict":"conditional","purpose":"extraction","tool":"refresh-graph-map"' "$LEDGER" 2>/dev/null; then
    pass "E6 --eval: salus x local-ollama needs GRAPHIFY_SALUS_LOCAL_OK=1"
else
    fail "E6 --eval salus conditional: rc_a=$rc_a rc_b=$rc_b ledger=$(cat "$LEDGER" 2>/dev/null)"
fi

e7=0
# shellcheck disable=SC2086
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --eval not-a-corpus claude-cli "$NOWHERE" refresh-graph-map >/dev/null 2>&1; [ "$?" -eq 2 ] || e7=1
# shellcheck disable=SC2086
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --eval himmel-code claude-cli "$NOWHERE" 'bad"tool' >/dev/null 2>&1; [ "$?" -eq 2 ] || e7=1
# shellcheck disable=SC2086
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --eval himmel-code 'claude"x' "$NOWHERE" refresh-graph-map >/dev/null 2>&1; [ "$?" -eq 2 ] || e7=1
# shellcheck disable=SC2086
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --eval himmel-code claude-cli rel/path refresh-graph-map >/dev/null 2>&1; [ "$?" -eq 2 ] || e7=1
if [ "$e7" -eq 0 ]; then pass "E7 --eval: malformed arguments deny"; else fail "E7 --eval malformed arguments did not all deny"; fi

rm -f "$LEDGER"
# shellcheck disable=SC2086
( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "graphify update $STAGED/copy.md --backend claude-cli" ) >/dev/null 2>&1
if grep -q '"tool":"graphify"' "$LEDGER" 2>/dev/null && ! grep -q '"tool":"refresh-graph-map"' "$LEDGER" 2>/dev/null \
   && ! grep -q '"purpose"' "$LEDGER" 2>/dev/null; then
    pass "E8 hook-mode ledger keeps tool=graphify (no purpose field)"
else
    fail "E8 hook-mode ledger tool: $(cat "$LEDGER" 2>/dev/null)"
fi

e9=0
rm -f "$LEDGER"
# shellcheck disable=SC2086
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --eval >/dev/null 2>&1; [ "$?" -eq 2 ] || e9=1
# shellcheck disable=SC2086
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --eval himmel-code claude-cli "$NOWHERE" >/dev/null 2>&1; [ "$?" -eq 2 ] || e9=1
# shellcheck disable=SC2086
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --eval himmel-code claude-cli "$NOWHERE" refresh-graph-map extra >/dev/null 2>&1; [ "$?" -eq 2 ] || e9=1
[ ! -e "$LEDGER" ] || e9=1
if [ "$e9" -eq 0 ]; then pass "E9 --eval: wrong operand count denies, no ledger"; else fail "E9 --eval wrong operand count did not all deny"; fi

echo "== env -C/--chdir, sudo -D/--chdir directory-change wrappers (PHI fail-closed) =="

run_fence deny no "$HIMMEL" "env -C DIR salus (relative target) -> deny" \
    "env -C $SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -CDIR salus -> deny (attached)" \
    "env -C$SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env --chdir=DIR salus -> deny (attached)" \
    "env --chdir=$SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env --chdir DIR salus -> deny" \
    "env --chdir $SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env --ch DIR salus -> deny (abbrev)" \
    "env --ch $SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env --chd DIR salus -> deny (abbrev)" \
    "env --chd $SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo -D DIR salus -> deny" \
    "sudo -D $SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo -DDIR salus -> deny (attached)" \
    "sudo -D$SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo --chdir=DIR salus -> deny (attached)" \
    "sudo --chdir=$SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo -u root -D DIR salus -> deny (combined, -D after -u)" \
    "sudo -u root -D $SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo -D DIR -H salus -> deny (combined, -D before -H)" \
    "sudo -D $SALUS -H graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env --chdir= (empty arg) -> deny (fail-closed)" \
    "env --chdir= graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo -D \$UNKNOWN_DIR (unresolvable arg) -> deny (fail-closed)" \
    "sudo -D \$UNKNOWN_DIR graphify update notes/patient.md --backend glm"

run_fence allow no "$HIMMEL" "env -C DIR himmel-code -> allow (non-PHI)" \
    "env -C $HIMMEL graphify update scripts/thing.sh"

run_fence allow no "$HIMMEL" "sudo -D DIR himmel-code -> allow (non-PHI)" \
    "sudo -D $HIMMEL graphify update scripts/thing.sh"

echo "== J1290O fix round: F1 double-chdir, F2 raw-token \$/\` check, F3 tilde, F4 bundled short opts =="

run_fence deny no "$HIMMEL" "env -C salus -C himmel stacked in one env -> deny (F1)" \
    "env -C $SALUS -C $HIMMEL graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env --chdir=salus --chdir=himmel stacked -> deny (F1)" \
    "env --chdir=$SALUS --chdir=$HIMMEL graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -C<himmel> -Csalusvault -> deny (F1)" \
    "env -C $HIMMEL -Csalusvault graphify update notes/patient.md --backend glm"

run_fence deny no "$WS" "env -C<himmel> -Csalusvault from parent -> deny (F1, real parent cwd)" \
    "env -C $HIMMEL -Csalusvault graphify update notes/patient.md --backend glm"

run_fence deny no "$SALUS" "env -C<himmel> -C. (no-path-arg) from salus -> deny (F1)" \
    "env -C $HIMMEL -C . graphify --backend glm"

run_fence deny no "$WS" "sudo -D<himmel> -Dsalusvault from parent -> deny (F1)" \
    "sudo -D $HIMMEL -Dsalusvault graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -C\$UNKNOWN_DIR attached -> deny (F2)" \
    "env -C\$UNKNOWN_DIR graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env --chdir=\$UNKNOWN_DIR attached -> deny (F2)" \
    "env --chdir=\$UNKNOWN_DIR graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo -D\$UNKNOWN_DIR attached -> deny (F2)" \
    "sudo -D\$UNKNOWN_DIR graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo --chdir=\$UNKNOWN_DIR attached -> deny (F2)" \
    "sudo --chdir=\$UNKNOWN_DIR graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -C ~someuser/x (tilde-user) -> deny (F3)" \
    "env -C ~someuser/x graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -C ~- (tilde-OLDPWD) -> deny (F3)" \
    "env -C ~- graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -iC salus (bundled) -> deny (F4)" \
    "env -iC $SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -vC salus (bundled) -> deny (F4)" \
    "env -vC $SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo -nD salus (bundled) -> deny (F4)" \
    "sudo -nD $SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo -EHD salus (bundled) -> deny (F4)" \
    "sudo -EHD $SALUS graphify update notes/patient.md --backend glm"

run_fence allow no "$HIMMEL" "env -C DIR make (no graphify) -> allow (control)" \
    "env -C $NOWHERE make"

run_fence allow no "$HIMMEL" "env -iC DIR make (bundled, no graphify) -> allow (control)" \
    "env -iC $NOWHERE make"

echo "== codex-1 (J1290R): --* long options checked before the -*C*/-*D* bundled-short-opt glob =="

run_fence allow no "$HIMMEL" "env --chdir=DIR (uppercase-C path) non-PHI -> allow (codex-1)" \
    "env --chdir=$HIMMEL_UPPER graphify update $HIMMEL_UPPER/thing.sh"

run_fence allow no "$HIMMEL" "env --unset=CLAUDE_CODE_USE_BEDROCK non-PHI -> allow (codex-1)" \
    "env --unset=CLAUDE_CODE_USE_BEDROCK graphify update $HIMMEL/scripts/thing.sh"

mkdir -p "$HIMMEL/DataDir"
: > "$HIMMEL/DataDir/thing.sh"
run_fence allow no "$HIMMEL" "sudo --chdir=DIR (uppercase-D path) non-PHI -> allow (codex-1)" \
    "sudo --chdir=$HIMMEL/DataDir graphify update $HIMMEL/DataDir/thing.sh"

run_fence deny no "$HIMMEL" "env --chdir=DIR (uppercase-C path) into salus -> still deny (codex-1 control)" \
    "env --chdir=$SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -iC DIR salus (true bundled) -> still deny (codex-1 control)" \
    "env -iC $SALUS graphify update notes/patient.md --backend glm"

echo "== J1290R: R1 unquoted-vs-shell tilde, R2 raw/stripped mismatch + env -S, R3 backtick-wrapped value =="

run_fence deny no "$SALUS" "env -C~/x (attached tilde) from salus -> deny (R1, fail-closed)" \
    "env -C~/x graphify update notes/patient.md --backend glm" "HOME=$HIMMEL"

run_fence deny no "$SALUS" "env -C\"~/x\" (attached+quoted tilde) from salus -> deny (R1, fail-closed)" \
    "env -C\"~/x\" graphify update notes/patient.md --backend glm" "HOME=$HIMMEL"

run_fence deny no "$HIMMEL" "env '-C'<salus> (quoted flag, glued value) -> deny (R2)" \
    "env '-C'$SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env \"-C<salus>\" (whole token double-quoted) -> deny (R2)" \
    "env \"-C$SALUS\" graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -\\C<salus> (backslash-escaped) -> deny (R2)" \
    "env -\\C$SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "sudo '-D'<salus> (quoted flag, glued value) -> deny (R2)" \
    "sudo '-D'$SALUS graphify update notes/patient.md --backend glm"

run_fence deny no "$SALUS" "env -S \"true graphify ...\" (hidden invocation) from salus -> deny (R2)" \
    "env -S \"true graphify update notes/patient.md --backend glm\""

run_fence deny no "$HIMMEL" "env -C\`pwd\` (backtick-wrapped value) -> deny (R3, fail-closed)" \
    "env -C\`pwd\` graphify update notes/patient.md --backend glm"

run_fence deny no "$HIMMEL" "env -C ~/x (unquoted separate-token tilde, previously-correct case) -> deny (R1 consequence, accepted over-deny)" \
    "env -C ~/x graphify update notes/patient.md --backend glm" "HOME=$HIMMEL"

run_fence deny no "$HIMMEL" "env -C \$(echo salus) (tokenizer-split \$(...) value) -> deny (S1)" \
    "env -C \$(echo $SALUS) graphify update notes/patient.md --backend glm"
run_fence deny no "$HIMMEL" "env -C \`echo salus\` (tokenizer-split backtick value) -> deny (S1)" \
    "env -C \`echo $SALUS\` graphify update notes/patient.md --backend glm"
run_fence deny no "$HIMMEL" "env -C \"\$(echo salus)\" (tokenizer-split quoted \$(...) value) -> deny (S1)" \
    "env -C \"\$(echo $SALUS)\" graphify update notes/patient.md --backend glm"
run_fence deny no "$HIMMEL" "env --chdir \$(echo salus) (long-option twin) -> deny (S1)" \
    "env --chdir \$(echo $SALUS) graphify update notes/patient.md --backend glm"
run_fence deny no "$HIMMEL" "sudo -D \$(echo salus) (sudo twin) -> deny (S1)" \
    "sudo -D \$(echo $SALUS) graphify update notes/patient.md --backend glm"

run_fence deny no "$SALUS" "env -S\"graphify ...\" (glued double-quoted value) from salus -> deny (codex-1)" \
    "env -S\"graphify update notes/patient.md --backend glm\""

run_fence deny no "$SALUS" "env -C \$(...) unresolvable, later -S\"graphify ...\" glued token -> deny (round-6 codex-1)" \
    "env -C \$(echo /nonexistent) -S\"graphify update notes/patient.md --backend glm\""

run_fence deny no "$HIMMEL" "env -iC DIR (bundled), later -S\"graphify ...\" glued token -> deny (round-7 codex-1)" \
    "env -iC /nonexistent -S\"graphify update notes/patient.md --backend glm\""
run_fence deny no "$HIMMEL" "sudo -nD DIR (bundled), later env -S\"graphify ...\" glued token -> deny (round-7 sweep)" \
    "sudo -nD /nonexistent env -S\"graphify update notes/patient.md --backend glm\""
run_fence deny no "$HIMMEL" "xargs env -S\"graphify ...\" glued token -> deny (round-7 sweep)" \
    "xargs env -S\"graphify update notes/patient.md --backend glm\""
run_fence deny no "$HIMMEL" "find -exec env -S\"graphify ...\" glued token -> deny (round-7 sweep)" \
    "find . -exec env -S\"graphify update notes/patient.md --backend glm\""
run_fence deny no "$HIMMEL" "quiet-run.sh unparsable label, tail env -S\"graphify ...\" glued token -> deny (round-7 sweep)" \
    "bash scripts/quiet-run.sh \"a -- b\" -- env -S\"graphify update notes/patient.md --backend glm\""

echo "== a clause separator INSIDE a command substitution must not =="
echo "== split the substitution across two false top-level clauses =="


run_fence allow no "$HIMMEL" "no substitution, himmel-code x glm -> allow (X9 control)" \
    "graphify update $HIMMEL/scripts/thing.sh --backend glm"
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "env -C \$(pwd) graphify update notes/patient.md --backend glm" 2>&1 ); rc=$?
hit=$(printf '%s' "$out" | grep -F 'clause separator')
if [ "$rc" -eq 2 ] && [ -z "$hit" ]; then
    pass "env -C \$(pwd) (no separator inside) -> deny via pre-existing chdir reason, unchanged (X10 control)"
else
    fail "env -C \$(pwd) (no separator inside) unchanged (X10 control) (rc=$rc) out=$out"
fi
run_fence allow no "$HIMMEL" "echo a; graphify update . (real top-level ;, not inside \$(...)) -> allow (X11 control)" \
    "echo a; graphify update . --backend glm"


# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "env -C \$(echo ';')/salus graphify update notes/patient.md --backend glm" 2>&1 ); rc=$?
hit=$(printf '%s' "$out" | grep -F 'clause separator')
if [ "$rc" -eq 0 ] && [ -z "$hit" ]; then
    pass "quoted ';' inside \$(...) does not trigger hidden-separator deny (X15 control)"
else
    fail "quoted ';' inside \$(...) wrongly triggered hidden-separator deny (X15 control) (rc=$rc) out=$out"
fi



# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "env -C \"\$(pwd)\" graphify update notes/patient.md --backend glm" 2>&1 ); rc=$?
hit=$(printf '%s' "$out" | grep -F 'clause separator')
if [ "$rc" -eq 2 ] && [ -z "$hit" ]; then
    pass "env -C \"\$(pwd)\" (dq-wrapped, no separator inside) -> deny via pre-existing chdir reason, unchanged (X17 control)"
else
    fail "env -C \"\$(pwd)\" (dq-wrapped, no separator inside) unchanged (X17 control) (rc=$rc) out=$out"
fi


big=$(head -c 20000 /dev/zero | tr '\0' 'a')
X19_CMD="env -C $SALUS graphify update notes/patient.md --backend glm # $big"

ns_probe=$(date +%s%N)
case "$ns_probe" in
    *[0-9]) ns_supported=1 ;;
    *) ns_supported=0 ;;
esac
timer_start() {
    if [ "$ns_supported" -eq 1 ]; then date +%s%N; else date +%s; fi
}
timer_elapsed_ms() {
    local start="$1" end
    if [ "$ns_supported" -eq 1 ]; then
        end=$(date +%s%N)
        echo $(( (end - start) / 1000000 ))
    else
        end=$(date +%s)
        echo $(( (end - start) * 1000 ))
    fi
}
TIMING_SLOP_MS=0
if [ "$ns_supported" -eq 0 ]; then
    TIMING_SLOP_MS=1000
fi

start_ns=$(timer_start)
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "$X19_CMD" 2>&1 ); rc=$?
elapsed_ms=$(timer_elapsed_ms "$start_ns")
if [ "$elapsed_ms" -lt $((5000 + TIMING_SLOP_MS)) ] && [ "$rc" -eq 2 ] && ! grepq "$out" "fence cap"; then
    pass "under-cap large routed command denies via the scan (not the size cap) in ${elapsed_ms}ms, well under the 15s hook timeout (X19)"
else
    fail "under-cap large routed command rc=$rc in ${elapsed_ms}ms, cap-fired=$(grepq "$out" "fence cap" && echo yes || echo no) (want rc=2, <5000ms, scan-path deny) (X19) out=$out"
fi

X20_CMD=$'git commit -m "$(cat <<\'EOF\'\ngraphify fence now denies a thing\nEOF\n)"'
run_fence allow no "$HIMMEL" "git commit heredoc body mentioning graphify as data -> allow (X20)" \
    "$X20_CMD"
X21_CMD=$'gh pr create --title t --body "$(cat <<\'EOF\'\ngraphify query forms still allowed\nEOF\n)"'
run_fence allow no "$HIMMEL" "gh pr create heredoc body mentioning graphify as data -> allow (X21)" \
    "$X21_CMD"


for X23_N in 8192 30000; do
    X23_PARENS=$(head -c "$X23_N" /dev/zero | tr '\0' '(')
    # shellcheck disable=SC2016 # single-quoted printf format string: the
    X23_CMD=$(printf 'env -C %s graphify update notes/patient.md --backend glm; x=$(cat <<%s\n%s\nEOF\n)' \
        "$SALUS" "'EOF'" "$X23_PARENS")
    start_ns=$(timer_start)
    # shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
    out=$( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "$X23_CMD" 2>&1 ); rc=$?
    elapsed_ms=$(timer_elapsed_ms "$start_ns")
    if [ "$elapsed_ms" -lt $((5000 + TIMING_SLOP_MS)) ] && [ "$rc" -eq 2 ]; then
        pass "${X23_N}B nested-at-depth command denies in ${elapsed_ms}ms, well under the 15s hook timeout (X23 N=$X23_N)"
    else
        fail "${X23_N}B nested-at-depth command rc=$rc in ${elapsed_ms}ms (want rc=2, <5000ms) (X23 N=$X23_N)"
    fi
done


run_fence allow no "$HIMMEL" "trailing bare \$ (no substitution, no graphify) -> allow, does not abort (X25)" \
    'echo hello $'


X27_PAIRS=40000
X27_FLOOD=$(head -c "$((X27_PAIRS * 2))" /dev/zero | tr '\0' "'")
X27_PARENS=$(head -c 20000 /dev/zero | tr '\0' '(')
# shellcheck disable=SC2016 # single-quoted printf format string: the
X27_CMD=$(printf 'echo %s\ncat > notes.txt <<%s\n$%s\nEOF\nenv -C %s graphify update notes/patient.md --backend glm' \
    "$X27_FLOOD" "'EOF'" "$X27_PARENS" "$SALUS")
start_ns=$(timer_start)
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "$X27_CMD" 2>&1 ); rc=$?
elapsed_ms=$(timer_elapsed_ms "$start_ns")
if [ "$elapsed_ms" -lt $((5000 + TIMING_SLOP_MS)) ] && [ "$rc" -eq 2 ] && grepq "$out" "fence cap"; then
    pass "combo2-shaped flood+nested-heredoc denies via the size cap (not some other predicate) in ${elapsed_ms}ms, well under the 15s hook timeout (X27)"
else
    fail "combo2-shaped flood+nested-heredoc rc=$rc in ${elapsed_ms}ms, cap-diagnostic present=$(grepq "$out" "fence cap" && echo yes || echo no) (want rc=2, <5000ms, size-cap denial) (X27)"
fi

run_fence allow no "$HIMMEL" "ordinary graphify command well under the size cap -> allow (X28)" \
    "graphify update notes/patient.md --backend glm"


run_fence allow no "$HIMMEL" "-C flag with an unrelated word before an unrelated substitution -> allow (X34)" \
    "echo -C foo \$(echo a; echo b) graphify"

# shellcheck disable=SC2016 # single-quoted: the literal $(...) text is the
run_fence allow no "$HIMMEL" "git -C \$(cd .. && pwd) status; graphify query x -> allow (F2A)" \
    'git -C "$(cd .. && pwd)" status; graphify query x'
# shellcheck disable=SC2016 # single-quoted: the literal $(...) text is the
run_fence allow no "$HIMMEL" "make -C \$(git rev-parse --show-toplevel; true) test && graphify query x -> allow (F2B)" \
    'make -C $(git rev-parse --show-toplevel; true) test && graphify query x'

F1_N=8000
F1_UNIT=";''"
F1_REPS=$(( F1_N / ${#F1_UNIT} + 1 ))
F1_PAD=$(for _ in $(seq 1 "$F1_REPS"); do printf '%s' "$F1_UNIT"; done | head -c "$F1_N")
F1_CMD=$(printf 'cat > notes.txt <<%s\n%s\nEOF\nenv -C %s graphify update notes/patient.md --backend glm' \
    "'EOF'" "$F1_PAD" "$SALUS")
start_s=$SECONDS
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
out=$( cd "$HIMMEL" && env $CLEAN_ENV "$BASH_BIN" "$FENCE" "$F1_CMD" 2>&1 ); rc=$?
elapsed_s=$(( SECONDS - start_s ))
if [ "$rc" -eq 2 ] && grepq "$out" "egress matrix"; then
    pass "${F1_N}B ;'' padding + real chdir still denies via egress-matrix policy (rc=$rc) in ${elapsed_s}s - functional, no timing SLA, residual risk tracked separately (F1)"
else
    fail "${F1_N}B ;'' padding + real chdir rc=$rc in ${elapsed_s}s, egress-matrix-deny=$(grepq "$out" "egress matrix" && echo yes || echo no) (want rc=2, egress-matrix deny) (F1) out=$out"
fi

echo "== ollama endpoint + model classification =="
o_eval() {
    local name="$1" want_rc="$2" want="$3" corpus="$4" target="$5"; shift 5
    local out rc ok=1
    rm -f "$LEDGER"
    # shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
    out=$(env $CLEAN_ENV "$@" "$BASH_BIN" "$FENCE" --eval "$corpus" ollama "$target" semantic-update 2>&1); rc=$?
    [ "$rc" -eq "$want_rc" ] || ok=0
    if [ "$want_rc" -eq 0 ]; then
        grepq "$(cat "$LEDGER" 2>/dev/null)" -F "\"provider\":\"$want\"" || ok=0
    else
        grepq "$out" -F "$want" || ok=0
    fi
    if [ "$ok" = 1 ]; then pass "$name"; else fail "$name (rc=$rc) out=$out ledger=$(cat "$LEDGER" 2>/dev/null)"; fi
}
OPTIN_CFG="$HOME/.himmel/config.json"
mkdir -p "$HOME/.himmel"
rm -f "$OPTIN_CFG"

o_eval "O1 local: no endpoint env -> local-ollama" 0 local-ollama luna-personal "$LUNA"
o_eval "O1b local: loopback BASE_URL + qwen3.6:27b -> local-ollama" 0 local-ollama luna-personal "$LUNA" \
    OLLAMA_BASE_URL=http://127.0.0.1:11434/v1 OLLAMA_MODEL=qwen3.6:27b
o_eval "O1c local: OLLAMA_HOST bare port -> local-ollama" 0 local-ollama luna-personal "$LUNA" OLLAMA_HOST=11434
o_eval "O2 -cloud model on loopback -> ollama-cloud" 0 ollama-cloud luna-personal "$LUNA" OLLAMA_MODEL=gpt-oss:120b-cloud
o_eval "O2b :cloud tag -> ollama-cloud" 0 ollama-cloud luna-personal "$LUNA" OLLAMA_MODEL=glm-4.6:cloud
o_eval "O3 ollama.com BASE_URL -> ollama-cloud" 0 ollama-cloud luna-personal "$LUNA" OLLAMA_BASE_URL=https://ollama.com/v1
o_eval "O4 ollama-cloud allowed on himmel-code" 0 ollama-cloud himmel-code "$HIMMEL" OLLAMA_MODEL=x-cloud
o_eval "O4 ollama-cloud allowed on luna-clippings" 0 ollama-cloud luna-clippings "$LUNA/Clippings" OLLAMA_MODEL=x-cloud
o_eval "O4 ollama-cloud allowed on handover-state" 0 ollama-cloud handover-state "$HANDDIR" OLLAMA_MODEL=x-cloud
o_eval "O5 salus x ollama-cloud, no opt-in -> deny" 2 graphify.salus_ollama_cloud_ok salus "$SALUS/notes" OLLAMA_MODEL=x-cloud
printf '{"graphify":{"salus_ollama_cloud_ok":true}}\n' > "$OPTIN_CFG"
o_eval "O6 salus x ollama-cloud, persisted opt-in -> allow" 0 ollama-cloud salus "$SALUS/notes" OLLAMA_MODEL=x-cloud
o_eval "O6b persisted opt-in does NOT open salus x local-ollama" 2 GRAPHIFY_SALUS_LOCAL_OK salus "$SALUS/notes"
chmod 000 "$OPTIN_CFG"
o_eval "O7 salus x ollama-cloud, opt-in file unreadable -> deny" 2 graphify.salus_ollama_cloud_ok salus "$SALUS/notes" OLLAMA_MODEL=x-cloud
chmod 600 "$OPTIN_CFG"
printf '{"graphify":{"salus_ollama_cloud_ok":"true"}}\n' > "$OPTIN_CFG"
o_eval "O7b salus x ollama-cloud, opt-in not literal true -> deny" 2 graphify.salus_ollama_cloud_ok salus "$SALUS/notes" OLLAMA_MODEL=x-cloud
printf '{not json\n' > "$OPTIN_CFG"
o_eval "O7c salus x ollama-cloud, opt-in file malformed -> deny" 2 graphify.salus_ollama_cloud_ok salus "$SALUS/notes" OLLAMA_MODEL=x-cloud
rm -f "$OPTIN_CFG"
o_eval "O8 LAN OLLAMA_HOST fails closed on himmel-code" 2 "ollama endpoint" himmel-code "$HIMMEL" OLLAMA_HOST=192.0.2.5
o_eval "O8b LAN OLLAMA_BASE_URL fails closed on luna-personal" 2 "ollama endpoint" luna-personal "$LUNA" \
    OLLAMA_BASE_URL=http://192.0.2.5:11434/v1
o_eval "O9 garbage OLLAMA_BASE_URL fails closed" 2 "ollama endpoint" himmel-code "$HIMMEL" "OLLAMA_BASE_URL=not a url"
o_eval "O9b garbage OLLAMA_HOST fails closed" 2 "ollama endpoint" himmel-code "$HIMMEL" "OLLAMA_HOST=http://[::1"
o_eval "O9c userinfo endpoint fails closed" 2 "ollama endpoint" himmel-code "$HIMMEL" \
    OLLAMA_BASE_URL=http://127.0.0.1@evil.example:11434/v1
o_eval "O9d set-but-empty OLLAMA_BASE_URL fails closed" 2 "ollama endpoint" himmel-code "$HIMMEL" OLLAMA_BASE_URL=
o_eval "O10 remote BASE_URL + loopback HOST is NOT local" 2 "ollama endpoint" himmel-code "$HIMMEL" \
    OLLAMA_BASE_URL=http://198.51.100.5:11434/v1 OLLAMA_HOST=127.0.0.1
run_fence deny no "$HIMMEL" "O11 hook: --model x-cloud on salus is ollama-cloud, not the local opt-in" \
    "graphify update $SALUS/notes/patient.md --backend ollama --model x-cloud" GRAPHIFY_SALUS_LOCAL_OK=1
run_fence deny no "$HIMMEL" "O12 hook: per-call OLLAMA_HOST prefix denies" \
    "OLLAMA_HOST=192.0.2.5 graphify update $LUNA/journal-2026.md --backend ollama"
run_fence deny no "$HIMMEL" "O12b hook: env OLLAMA_BASE_URL prefix denies" \
    "env OLLAMA_BASE_URL=http://198.51.100.5:11434/v1 graphify update $LUNA/journal-2026.md --backend ollama"

echo "== opt-in symlink refusal, loopback pin, cloud-name normalisation =="
OPTIN_REAL="$WS/optin-real.json"
printf '{"graphify":{"salus_ollama_cloud_ok":true}}\n' > "$OPTIN_REAL"
rm -f "$OPTIN_CFG"; ln -s "$OPTIN_REAL" "$OPTIN_CFG"
[ -L "$OPTIN_CFG" ] && [ -f "$OPTIN_REAL" ] || { echo "FAIL: S1 setup did not create the symlinked config"; failures=$((failures + 1)); }
o_eval "S1salus x ollama-cloud, opt-in config is a symlink to true -> deny" 2 graphify.salus_ollama_cloud_ok salus "$SALUS/notes" OLLAMA_MODEL=x-cloud
rm -f "$OPTIN_CFG"
OPTIN_REALDIR="$WS/optin-realdir"; mkdir -p "$OPTIN_REALDIR"
printf '{"graphify":{"salus_ollama_cloud_ok":true}}\n' > "$OPTIN_REALDIR/config.json"
rmdir "$HOME/.himmel"; ln -s "$OPTIN_REALDIR" "$HOME/.himmel"
[ -L "$HOME/.himmel" ] && [ -f "$HOME/.himmel/config.json" ] || { echo "FAIL: S2 setup did not create the symlinked ~/.himmel"; failures=$((failures + 1)); }
o_eval "S2salus x ollama-cloud, ~/.himmel is a symlink holding true -> deny" 2 graphify.salus_ollama_cloud_ok salus "$SALUS/notes" OLLAMA_MODEL=x-cloud
rm -f "$HOME/.himmel"; mkdir -p "$HOME/.himmel"
printf '{"graphify":{"salus_ollama_cloud_ok":true}}\n' > "$OPTIN_CFG"
o_eval "S3 control: a regular file holding true is still an opt-in" 0 ollama-cloud salus "$SALUS/notes" OLLAMA_MODEL=x-cloud
rm -f "$OPTIN_CFG"
o_eval "L1 127.0.0.2 is not the loopback the fence trusts -> fails closed" 2 "ollama endpoint" himmel-code "$HIMMEL" OLLAMA_HOST=127.0.0.2
o_eval "L2 0.0.0.0 is not the loopback the fence trusts -> fails closed" 2 "ollama endpoint" himmel-code "$HIMMEL" OLLAMA_HOST=0.0.0.0
HOME_B="$WS/home-b"; mkdir -p "$HOME_B/.himmel"
printf '{"graphify":{"salus_ollama_cloud_ok":true}}\n' > "$HOME_B/.himmel/config.json"
o_eval "H1 --eval reads the caller's HOME: a HOME holding true -> allow" 0 ollama-cloud salus "$SALUS/notes" OLLAMA_MODEL=x-cloud "HOME=$HOME_B" "GRAPHIFY_LEDGER=$LEDGER"
o_eval "H2 --eval reads the caller's HOME: a HOME with no config -> deny" 2 graphify.salus_ollama_cloud_ok salus "$SALUS/notes" OLLAMA_MODEL=x-cloud "HOME=$WS/home-empty"
o_eval "C1 trailing space on a -cloud model -> ollama-cloud" 0 ollama-cloud luna-personal "$LUNA" "OLLAMA_MODEL=gpt-oss:120b-cloud "
o_eval "C2 trailing tab/newline on a :cloud model -> ollama-cloud" 0 ollama-cloud luna-personal "$LUNA" "OLLAMA_MODEL=glm-4.6:cloud"$'\t\n'
o_eval "C3 :latest tag after -cloud -> ollama-cloud" 0 ollama-cloud luna-personal "$LUNA" OLLAMA_MODEL=x-cloud:latest
o_eval "C4 salus + trailing-space -cloud model is ollama-cloud, not the local opt-in" 2 graphify.salus_ollama_cloud_ok salus "$SALUS/notes" "OLLAMA_MODEL=x-cloud "

CLASSIFY="$REPO_ROOT/scripts/guardrails/graphify-classify.sh"
AR="$WS/ar"; mkdir -p "$AR" "$HOME/.himmel"
AREPO="$AR/repo"; mkdir -p "$AREPO/.git"; : > "$AREPO/notes.md"
AREPO_UNLISTED="$AR/unlisted"; mkdir -p "$AREPO_UNLISTED/.git"
AREPO_SALUS="$AR/salus-repo"; mkdir -p "$AREPO_SALUS/.git"; : > "$AREPO_SALUS/.salus"
printf '{"graphify":{"choices":{"version":1,"corpora":[{"name":"repo","root":"%s"},{"name":"salus-repo","root":"%s"}],"primary":"subscription"}}}\n' \
    "$AREPO" "$AREPO_SALUS" > "$HOME/.himmel/config.json"

ar_eval() {
    local name="$1" want="$2" backend="$3" target="$4"; shift 4
    local rc ok=1 led
    rm -f "$LEDGER"
    # shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
    AR_OUT=$(env $CLEAN_ENV "$@" "$BASH_BIN" "$FENCE" --eval adopter-repo "$backend" "$target" semantic-update 2>&1); rc=$?
    led="$(cat "$LEDGER" 2>/dev/null)"
    if [ "$want" = allow ]; then
        [ "$rc" -eq 0 ] || ok=0
        grepq "$led" -F '"corpus":"adopter-repo"' || ok=0
        grepq "$led" -F '"provider":"anthropic"' || ok=0
        grepq "$led" -F '"tool":"semantic-update"' || ok=0
    else
        [ "$rc" -eq 2 ] || ok=0
        [ -z "$led" ] || ok=0
    fi
    if [ "$ok" = 1 ]; then pass "$name"; else fail "$name (rc=$rc) out=$AR_OUT ledger=$led"; fi
}
ar_eval "S3 E1 adopter-repo x claude-cli on a listed root is allowed and ledgered" allow claude-cli "$AREPO"
ar_eval "S3 E2 an unlisted root is denied" deny claude-cli "$AREPO_UNLISTED"
if grepq "$AR_OUT" -F "listed"; then pass "S3 E2 the denial names the listed-root rule"; else fail "S3 E2 denial text: $AR_OUT"; fi
ar_eval "S3 E3 a listed root carrying .salus is denied" deny claude-cli "$AREPO_SALUS"
for b in ollama deepseek glm openai; do
    ar_eval "S3 E4 adopter-repo x $b is denied on a listed root" deny "$b" "$AREPO"
done
ar_eval "S3 E4 adopter-repo x ollama-cloud is denied on a listed root" deny ollama "$AREPO" OLLAMA_MODEL=x-cloud
ar_eval "S3 E4 adopter-repo x zai-glm through the claude backend is denied" deny claude "$AREPO" ANTHROPIC_BASE_URL=https://api.z.ai/api/anthropic

AR_MARK="$AR/marker"; mkdir -p "$AR_MARK"; printf 'adopter-repo\n' > "$AR_MARK/.graphify-corpus"
run_fence deny no "$NOWHERE" "S3 E5 a .graphify-corpus marker declaring adopter-repo is still refused" "graphify update $AR_MARK --backend=claude-cli"

ar_classify() {
    local target="$1"; shift
    # shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
    CL_OUT=$(env $CLEAN_ENV "$@" "$BASH_BIN" "$FENCE" --classify "$target" 2>"$WS/ar-cl.err"); CL_RC=$?
}
ar_wrap() {
    local target="$1"; shift
    # shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
    CL_OUT=$(env $CLEAN_ENV "$@" "$BASH_BIN" "$CLASSIFY" "$target" 2>"$WS/ar-cl.err"); CL_RC=$?
}
ar_row() {
    if [ "$CL_RC" -eq "$3" ] && [ "$CL_OUT" = "$2" ]; then pass "$1"; else fail "$1 (rc=$CL_RC want $3, out='$CL_OUT' want '$2' err=$(cat "$WS/ar-cl.err"))"; fi
}
ar_classify "$SALUS/notes";      ar_row "S3 E6 --classify names salus under a .salus root" salus 0
ar_classify "$DENYROOT/x";       ar_row "S3 E6 --classify names salus under an egress-denylist root" salus 0
ar_classify "$LUNA";             ar_row "S3 E6 --classify names luna-personal for the vault" luna-personal 0
ar_classify "$LUNA/Clippings";   ar_row "S3 E6 --classify names luna-clippings for Clippings" luna-clippings 0
ar_classify "$HANDDIR";          ar_row "S3 E6 --classify names handover-state" handover-state 0
AR_HIMMEL="$AR/himmelco"; mkdir -p "$AR_HIMMEL/scripts"
ar_classify "$AR_HIMMEL" "GRAPHIFY_HIMMEL_ROOT=$AR_HIMMEL"; ar_row "S3 E6 --classify names himmel-code" himmel-code 0
ar_classify "$AREPO_UNLISTED";   ar_row "S3 E6 --classify prints nothing for a plain folder, vault set" "" 0
ar_classify "$LUNA" -u LUNA_VAULT_PATH; ar_row "S3 E6 --classify with no vault configured prints nothing for the vault path" "" 0
ar_classify "$AREPO_UNLISTED" -u LUNA_VAULT_PATH; ar_row "S3 E6 --classify prints nothing for a plain folder, vault unset" "" 0
ar_classify "$AREPO_UNLISTED" "CLAUDE_GLM_CONFIG_DIR=$PHI_BADROOTS"
if [ "$CL_RC" -ne 0 ] && [ -z "$CL_OUT" ]; then pass "S3 E6 --classify exits non-zero on an unreadable PHI list"; else fail "S3 E6 unreadable PHI list: rc=$CL_RC out='$CL_OUT'"; fi
AR_CACHE="$AR/cache"; mkdir -p "$AR_CACHE"
printf 'LUNA_VAULT_PATH=%s\nHANDOVER_DIR=%s\n' "$LUNA" "$HANDDIR" > "$AR_CACHE/.env"
ar_wrap "$LUNA" "HIMMELCTL_CACHE_DIR=$AR_CACHE" "LUNA_VAULT=$NOWHERE" "LUNA_VAULT_PATH=$NOWHERE" "HANDOVER_DIR=$NOWHERE"
ar_row "S3 E6 the wrapper reads the configured vault, not a live LUNA_VAULT elsewhere" luna-personal 0
ar_wrap "$HANDDIR" "HIMMELCTL_CACHE_DIR=$AR_CACHE" "LUNA_VAULT=$NOWHERE" "HANDOVER_DIR=$NOWHERE"
ar_row "S3 E6 the wrapper reads the configured HANDOVER_DIR, not a live one elsewhere" handover-state 0
AR_CACHE0="$AR/cache0"; mkdir -p "$AR_CACHE0"; : > "$AR_CACHE0/.env"
ar_wrap "$LUNA" "HIMMELCTL_CACHE_DIR=$AR_CACHE0" "LUNA_VAULT=$LUNA" "LUNA_VAULT_PATH=$LUNA"
ar_row "S3 E6 the wrapper clears the caller's vault: nothing configured, nothing found" "" 0
ar_wrap "$AREPO_UNLISTED" "HIMMELCTL_CACHE_DIR=$AR_CACHE"; ar_row "S3 E6 the wrapper prints nothing for a plain folder" "" 0
ar_wrap "$AREPO_UNLISTED" "HIMMELCTL_CACHE_DIR=$AR_CACHE" "CLAUDE_GLM_CONFIG_DIR=$PHI_BADROOTS"
if [ "$CL_RC" -ne 0 ]; then pass "S3 E6 the wrapper exits non-zero on an unreadable PHI list"; else fail "S3 E6 wrapper unreadable PHI list: rc=$CL_RC out='$CL_OUT'"; fi

E7A="$AR/e7a"; mkdir -p "$E7A/.git" "$E7A/sub/deep"; : > "$E7A/sub/deep/.salus"
E7B="$AR/e7b"; mkdir -p "$E7B/.git" "$E7B/notes/.obsidian"
E7C="$AR/e7c"; mkdir -p "$E7C/.git" "$E7C/phi"; E7C_CFG="$AR/e7c-cfg"; mkdir -p "$E7C_CFG"; printf '%s\n' "$E7C/phi" > "$E7C_CFG/phi-roots"
E7D="$AR/e7d"; mkdir -p "$E7D/.git" "$E7D/vault"
E7E="$AR/e7e"; mkdir -p "$E7E/.git" "$E7E/handovers"; : > "$E7E/handovers/note.md"
E7F="$AR/e7f"; mkdir -p "$E7F/.git" "$E7F/.obsidian"
ar_classify "$E7A";  ar_row "S3 E7 a .salus below the root classifies it salus" salus 0
ar_classify "$E7B";  ar_row "S3 E7 a .obsidian below the root classifies it as a vault" luna-personal 0
ar_classify "$E7C" "CLAUDE_GLM_CONFIG_DIR=$E7C_CFG"; ar_row "S3 E7 a phi-roots entry below the root classifies it salus" salus 0
ar_classify "$E7D" "LUNA_VAULT_PATH=$E7D/vault"; ar_row "S3 E7 the configured vault below the root classifies it as a vault" luna-personal 0
ar_classify "$E7F";  ar_row "S3 E7 a .obsidian at the root classifies it as a vault" luna-personal 0
ar_classify "$E7E" "HANDOVER_DIR=$E7E/handovers"; ar_row "S3 E7 an inline handovers folder below the root is not a class (A8)" "" 0
E7G="$AR/e7g"; mkdir -p "$E7G/.git" "$E7G/checkout"
ar_classify "$E7G" "GRAPHIFY_HIMMEL_ROOT=$E7G/checkout"; ar_row "S3 E7 the himmel checkout below the root classifies it himmel-code" himmel-code 0
AR_CACHE_LOCKED="$AR/cache-locked"; mkdir -p "$AR_CACHE_LOCKED"; printf 'LUNA_VAULT_PATH=%s\n' "$LUNA" > "$AR_CACHE_LOCKED/.env"; chmod 000 "$AR_CACHE_LOCKED/.env"
if [ -r "$AR_CACHE_LOCKED/.env" ]; then
    echo "  SKIP  S3 E6 the wrapper refuses an unreadable .env (this user reads mode 000)"
else
    ar_wrap "$AREPO_UNLISTED" "HIMMELCTL_CACHE_DIR=$AR_CACHE_LOCKED"
    if [ "$CL_RC" -ne 0 ] && [ -z "$CL_OUT" ]; then pass "S3 E6 the wrapper refuses an unreadable .env"; else fail "S3 E6 unreadable .env: rc=$CL_RC out='$CL_OUT'"; fi
fi
chmod 600 "$AR_CACHE_LOCKED/.env"

ar_walkup() {
    local target="$1"; shift
    # shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
    CL_OUT=$(env $CLEAN_ENV "$@" "$BASH_BIN" "$FENCE" --classify-walkup "$target" 2>"$WS/ar-cl.err"); CL_RC=$?
}
rm -f "$LEDGER"
W1="$AR/w1"; mkdir -p "$W1/a/.obsidian" "$W1/b/.obsidian"
ar_classify "$W1" "GRAPHIFY_HIMMEL_ROOT=$W1"; ar_row "S3 W1 control: --classify names a himmel root holding .obsidian folders luna-personal" luna-personal 0
ar_walkup "$W1" "GRAPHIFY_HIMMEL_ROOT=$W1"; ar_row "S3 W1 --classify-walkup names the same himmel root himmel-code" himmel-code 0
W2="$AR/w2"; mkdir -p "$W2/.obsidian" "$W2/sub/deep"
ar_walkup "$W2/sub/deep" -u LUNA_VAULT_PATH; ar_row "S3 W2 --classify-walkup names a folder below .obsidian luna-personal with no vault root configured" luna-personal 0
ar_walkup "$SALUS/notes"; ar_row "S3 W3 --classify-walkup names a folder below a .salus marker salus" salus 0
W4="$AR/w4"; mkdir -p "$W4/copy"; printf 'salus\n' > "$W4/.graphify-corpus"
ar_walkup "$W4/copy"; ar_row "S3 W4 --classify-walkup prints exactly salus for a declared-salus copy, no @declared suffix" salus 0
W5="$AR/w5"; mkdir -p "$W5/copy"; printf 'nonsense\n' > "$W5/.graphify-corpus"
ar_walkup "$W5/copy"; ar_row "S3 W5 --classify-walkup prints unreadable for a bad corpus marker" unreadable 0
ar_walkup "$AREPO_UNLISTED" "CLAUDE_GLM_CONFIG_DIR=$PHI_BADROOTS"; ar_row "S3 W6 --classify-walkup prints unreadable for an unreadable PHI root list" unreadable 0
ar_walkup "$AREPO_UNLISTED"; ar_row "S3 W7 --classify-walkup prints nothing for a folder of no known class" "" 0
ar_walkup "relative/dir"; if [ "$CL_RC" -eq 2 ]; then pass "S3 W8 --classify-walkup denies a relative operand"; else fail "S3 W8 relative operand: rc=$CL_RC out='$CL_OUT'"; fi
ar_walkup ""; if [ "$CL_RC" -eq 2 ]; then pass "S3 W8 --classify-walkup denies an empty operand"; else fail "S3 W8 empty operand: rc=$CL_RC out='$CL_OUT'"; fi
# shellcheck disable=SC2086 # CLEAN_ENV is an intentional word-split flag list
env $CLEAN_ENV "$BASH_BIN" "$FENCE" --classify-walkup >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then pass "S3 W8 --classify-walkup denies a missing operand"; else fail "S3 W8 missing operand: rc=$rc"; fi
if [ ! -e "$LEDGER" ]; then pass "S3 W9 --classify-walkup writes no ledger"; else fail "S3 W9 ledger written by --classify-walkup: $(cat "$LEDGER")"; fi

echo "== a folder is judged as written and as resolved, and each answer must allow =="
LK="$HIMMEL/links"; mkdir -p "$LK" "$HIMMEL/real"; : > "$HIMMEL/real/a.md"
ln -s "$LUNA" "$LK/vault"; ln -s "$LUNA/Clippings" "$LK/clips"; ln -s "$SALUS/notes" "$LK/notes"
ln -s "$DENYROOT/x" "$LK/denied"; ln -s "$NOWHERE" "$LK/outside"; ln -s "$WS/no-such-dir" "$LK/dangling"
ln -s "$HIMMEL/real" "$LK/inside"
run_fence deny no "$HIMMEL" "L1 a link into the vault is not himmel-code" "graphify update $LK/vault/journal-2026.md"
run_fence deny no "$HIMMEL" "L2 a link into a marked folder's child is salus" "graphify update $LK/notes/patient.md --backend claude-cli"
run_fence deny no "$HIMMEL" "L3 a link into a denylisted folder is salus" "graphify update $LK/denied/leak.md --backend claude-cli"
run_fence deny no "$HIMMEL" "L4 a link to an unknown folder is refused" "graphify update $LK/outside/loose.md"
run_fence deny no "$HIMMEL" "L5 a link that does not resolve is refused" "graphify update $LK/dangling/x.md"
run_fence deny no "$HIMMEL" "L6 .. after a link follows the filesystem" "graphify update $LK/clips/../journal-2026.md"
run_fence deny no "$LK/vault" "L7 a linked cwd is judged by where it leads" "graphify update ."
run_fence deny no "$HIMMEL" "L8 a relative link target is judged too" "graphify update links/vault"
run_fence allow no "$HIMMEL" "L9 a link inside himmel stays allowed" "graphify update $LK/inside/a.md"
run_fence allow no "$LK/inside" "L10 a linked cwd inside himmel stays allowed" "graphify update ."
ln -s "$HIMMEL" "$WS/himmel-link"
run_fence allow no "$HIMMEL" "L11 a himmel root configured through a link stays allowed" "graphify update $WS/himmel-link/real/a.md" GRAPHIFY_HIMMEL_ROOT="$WS/himmel-link"
ln -s "$LUNA" "$WS/luna-link"
run_fence deny no "$HIMMEL" "L12 a vault configured through a link covers the real folder behind a link" "graphify update $LK/vault/journal-2026.md" LUNA_VAULT_PATH="$WS/luna-link"
run_fence allow yes "$HIMMEL" "L13 an opted-in linked path is logged for where it leads" "graphify update $LK/notes/patient.md --backend ollama" GRAPHIFY_SALUS_LOCAL_OK=1
if [ "$(grep -c '"corpus":"salus"' "$LEDGER")" -eq 1 ]; then pass "L13 one ledger line"; else fail "L13 ledger: $(cat "$LEDGER")"; fi
o_eval "L14 --eval judges a linked target by where it leads" 2 GRAPHIFY_SALUS_LOCAL_OK himmel-code "$LK/notes"
ar_classify "$LK/vault"; ar_row "L15 --classify names where a link leads" luna-personal 0
ar_walkup "$LK/notes"; ar_row "L16 --classify-walkup names where a link leads" salus 0
mkdir -p "$LUNA/private" "$HIMMEL/inner-vault" "$WS/phi-linked"
: > "$LUNA/private/x.md"; : > "$HIMMEL/inner-vault/n.md"
ln -s "$LUNA/private" "$WS/private-link"; ln -s "$HIMMEL/inner-vault" "$WS/inner-link"
printf '%s\n' "$WS/private-link" > "$WS/phi-linked/egress-denylist"
RW="$(cd "$WS" && pwd -P)"
REAL_ROOTS=(LUNA_VAULT_PATH="$RW/luna" HANDOVER_DIR="$RW/handover" GRAPHIFY_HIMMEL_ROOT="$RW/himmelco")
run_fence deny no "$RW/himmelco" "L17 a private folder listed through a link is private by its real name" \
    "graphify update $RW/luna/private/x.md --backend claude-cli" "${REAL_ROOTS[@]}" CLAUDE_GLM_CONFIG_DIR="$RW/phi-linked"
run_fence deny no "$RW/himmelco" "L18 a vault set through a link is the vault by its real name" \
    "graphify update $RW/himmelco/inner-vault/n.md" "${REAL_ROOTS[@]}" CLAUDE_GLM_CONFIG_DIR="$RW/phicfg" LUNA_VAULT_PATH="$RW/inner-link"
mkdir -p "$RW/vault2/private"; : > "$RW/vault2/private/x.md"; ln -s "$RW/vault2/private" "$RW/vault2/Clippings"
ar_classify "$RW/vault2/Clippings" LUNA_VAULT_PATH="$RW/vault2"; ar_row "L20 a clippings folder that leads to a private one is private" luna-personal 0
mkdir -p "$RW/himmelco/p/q" "$RW/out21/inner" "$RW/out21/p"
: > "$RW/himmelco/p/.salus"; : > "$RW/himmelco/p/q/x.md"
ln -s "$RW/out21/inner" "$RW/himmelco/hop"; ln -s "$RW/himmelco/p/q" "$RW/out21/p/q"
run_fence deny no "$RW/himmelco" "L21 a folder named with .. is judged where it leads" \
    "graphify update $RW/himmelco/hop/../p/q/x.md" "${REAL_ROOTS[@]}" CLAUDE_GLM_CONFIG_DIR="$RW/phicfg"
L19_WORDS="$(printf 'why %.0s' {1..3000})"
L19_T0="$(timer_start)"
run_fence deny no "$HIMMEL" "L19 a long question before a refused folder is still refused" \
    "graphify query $L19_WORDS; graphify update $NOWHERE/loose.md"
echo "  L19 took $(timer_elapsed_ms "$L19_T0") ms"

if [ "$failures" -eq 0 ]; then
    echo "OK: all cases passed"
    exit 0
else
    echo "FAIL: $failures case(s) failed"
    exit 1
fi
