#!/usr/bin/env bash
# evidence: On the OpenRouter lane an Opus or Sonnet 5.6 tier gets adaptive thinking and a caller body 5.6 rejects is refused before launch, an all-5.5 tier set keeps the budget body, and the slim host proxy refuses a 5.6 pin before any request.
# verify: fix
# mutate: scripts/verify/openrouter-host-proxy.mjs::if (adaptiveOnly(m)) die(2,
# not-shown: a live OpenRouter call; what the 5.6 models accept is taken from https://platform.claude.com/docs/en/about-claude/models/migration-guide
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}" || fail "no checkout"
T="$(mktemp -d "${TMPDIR:?}/ev-13156.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
unset CLAUDE_CODE_EXTRA_BODY OPENROUTER_MODEL OPENROUTER_HAIKU OPENROUTER_SONNET OPENROUTER_OPUS
STUB_PID=""
trap '[ -z "$STUB_PID" ] || kill "$STUB_PID" 2>/dev/null; rm -rf "$T"' EXIT

mkdir "$T/bin"
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
for last in "$@"; do :; done
case "$last" in */key) echo '{"data":{"limit":null,"limit_remaining":null}}' ;; *) echo '{"data":{"total_credits":20,"total_usage":1}}' ;; esac
STUB
printf '#!/usr/bin/env bash\necho launched > "%s/launched"\n' "$T" > "$T/bin/claude"
chmod +x "$T/bin/curl" "$T/bin/claude"
printf '{"providers":{"openrouter":{"region":"US","note":"fixture"}},"rules":[{"corpus":"*","provider":"openrouter","purpose":"*","verdict":"allow","why":"fixture"}],"default":"deny"}\n' > "$T/matrix.json"
printf %s '{"models":[{ "provider_slugs": { "openrouter": "anthropic/claude-sonnet-5.6" }, "status": "current" },{ "provider_slugs": { "openrouter": "anthropic/claude-haiku-5.5" }, "status": "current" },{ "provider_slugs": { "openrouter": "anthropic/claude-sonnet-5.5" }, "status": "current" },{ "provider_slugs": { "openrouter": "anthropic/claude-opus-5.6" }, "status": "current" }]}' > "$T/catalog.json"

lane() {
    env HOME="$T" PATH="$T/bin:$PATH" OPENROUTER_API_KEY="ev-key" OPENROUTER_NO_SEED=1 \
        CLAUDE_OPENROUTER_EGRESS_MATRIX="$T/matrix.json" "$@" 2> "$T/err"
}

bad=""
body_is() {
    local label="$1" want="$2" got
    shift 2
    got="$(lane "$@" bash scripts/claude-openrouter --print-env | sed -n 's/^CLAUDE_CODE_EXTRA_BODY=//p')"
    echo "   $label: $got"
    [ "$got" = "$want" ] || bad="$bad $label"
}

echo "1. The thinking body the lane sends"
adaptive='{"thinking":{"type":"adaptive"}}'
claude=anthropic/claude
body_is "lane-default" "$adaptive"
body_is "sonnet-5.6-main" "$adaptive" OPENROUTER_MODEL="$claude-sonnet-5.6" OPENROUTER_OPUS="$claude-opus-5.5" CLAUDE_OPENROUTER_CATALOG="$T/catalog.json"
body_is "all-5.5-tiers" '{"thinking":{"type":"enabled","budget_tokens":2048}}' \
    OPENROUTER_MODEL="$claude-sonnet-5.5" OPENROUTER_OPUS="$claude-opus-5.5" OPENROUTER_SONNET="$claude-sonnet-5.5"

echo "2. Caller bodies that 5.6 rejects"
for body in '{"thinking":{"type":"disabled"}}' '{"thinking":{"type":"enabled","budget_tokens":4096}}' '{"temperature":0}' '{"tool_choice":{"type":"any"}}'; do
    rm -f "$T/launched"
    lane CLAUDE_CODE_EXTRA_BODY="$body" bash scripts/claude-openrouter -p hi > /dev/null
    rc=$?
    ran=no; [ ! -e "$T/launched" ] || ran=yes
    echo "   $body: exit $rc, claude started: $ran"
    { [ "$rc" -eq 2 ] && [ "$ran" = no ] && grep -q 'CLAUDE_CODE_EXTRA_BODY sets' "$T/err"; } || bad="$bad caller-body"
done

echo "3. The slim host proxy with a 5.6 pin"
: > "$T/requests"
node -e '
const fs = require("fs");
const s = require("http").createServer((q, r) => { fs.appendFileSync(process.argv[1], q.url + "\n"); r.statusCode = 500; r.end("{}"); });
s.listen(0, "127.0.0.1", () => fs.writeFileSync(process.argv[2], String(s.address().port)));
' "$T/requests" "$T/port" &
STUB_PID=$!
i=0; while [ ! -s "$T/port" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$T/port" ] || { echo "setup: the stub upstream did not start"; exit 2; }
for pin in anthropic/claude-opus-5.6 anthropic/claude-sonnet-5.6; do
    HOME="$T" OPENROUTER_TEST_API_KEY="ev-key" node scripts/verify/openrouter-host-proxy.mjs \
        --matrix scripts/guardrails/egress-matrix.json --dataset scripts/verify/datasets/slim-llm-cases.jsonl \
        --port-file "$T/proxy.json" --ttl 5 --pin "$pin=Anthropic" --upstream "http://127.0.0.1:$(cat "$T/port")" > /dev/null 2> "$T/err"
    rc=$?
    sent="$(wc -l < "$T/requests" | tr -d ' ')"
    echo "   $pin: exit $rc, requests sent: $sent"
    { [ "$rc" -eq 2 ] && [ "$sent" -eq 0 ] && grep -q 'forced tool choice' "$T/err"; } || bad="$bad proxy-pin"
done

[ -z "$bad" ] || fail "wrong result for:$bad"
echo "EVIDENCE-CLAIM holds"
