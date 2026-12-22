#!/usr/bin/env bash
# evidence: With a vendor listed in egress.openrouter_salus_blocked, scripts/claude-openrouter refuses that vendor for salus content in each of its four model slots before any request reaches a stub endpoint, also when the egress matrix is opened for salus, while an allowed vendor for salus and the blocked vendor for other content both reach the stub, and a malformed list refuses salus.
# verify: feature
# mutate: scripts/lib/salus-model-blocklist.mjs::if (hit) out.push(
# not-shown: a live OpenRouter request, an inference request (the controls show the account probe and that claude starts), the qmd and Hermes gates (their test suites cover them), and the shipped matrix, which still denies salus on OpenRouter (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
launcher="$root/scripts/claude-openrouter"
[ -f "$launcher" ] || fail "no launcher at this ref"

w="$(mktemp -d "${TMPDIR:?}/ev-13174.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
stub_pid=""
trap '[ -z "$stub_pid" ] || kill "$stub_pid" 2>/dev/null; rm -rf "$w"' EXIT
export HOME="$w/h" HIMMEL_POLICY_FOLLOWS_HOME=1
. "$root/scripts/lib/load-dotenv.sh" || { echo "setup: load-dotenv"; exit 2; }
cfg_dir="$(_himmel_policy_dir)" || { echo "setup: policy dir"; exit 2; }
case "$cfg_dir" in "$w"/*) ;; *) echo "setup: the policy dir is not in scratch"; exit 2 ;; esac
mkdir -p "$cfg_dir" "$w/h/.claude" "$w/bin" "$w/run" "$w/chart" "$w/code"
: > "$w/chart/.salus"
printf '{}' > "$w/h/.claude/settings.json"
printf '#!/bin/sh\necho started > "%s/started"\n' "$w" > "$w/bin/claude"
chmod +x "$w/bin/claude"
printf '{"providers":{"openrouter":{}},"rules":[{"corpus":"*","provider":"openrouter","purpose":"*","verdict":"allow"}],"default":"deny"}' > "$w/matrix.json"

: > "$w/requests"
node -e '
const [log, portFile] = process.argv.slice(1), fs = require("fs");
require("http").createServer((q, r) => { fs.appendFileSync(log, q.method + " " + q.url + "\n");
  r.end(JSON.stringify({ data: q.url.endsWith("/key") ? { limit: null } : { total_credits: 21, total_usage: 1 } })); })
  .listen(0, "127.0.0.1", function () { fs.writeFileSync(portFile, String(this.address().port)); });
' "$w/requests" "$w/port" &
stub_pid=$!
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do [ -s "$w/port" ] && break; sleep 0.2; done
[ -s "$w/port" ] || { echo "setup: the stub endpoint did not start"; exit 2; }
port="$(cat "$w/port")"

blocklist() {
    printf '{"openrouter":{"models":[{"slug":"deepseek/ds-1","context_window":128000}]},"egress":{"openrouter_salus_blocked":%s}}' "$1" > "$cfg_dir/config.json"
}
bad=""
launch() {
    local label="$1" want="$2" content="$3" rc seen=refused
    shift 3
    rm -f "$w/started"; : > "$w/requests"
    ( cd "$w/run" && env -i PATH="$w/bin:$PATH" HOME="$w/h" TMPDIR="$w" HIMMEL_POLICY_FOLLOWS_HOME=1 \
        OPENROUTER_API_KEY="x" OPENROUTER_API_BASE="http://127.0.0.1:$port/api/v1" \
        CLAUDE_OPENROUTER_EGRESS_MATRIX="$w/matrix.json" CLAUDE_OPENROUTER_CWD="$content" "$@" \
        bash "$launcher" -p hi > "$w/out" 2>&1 )
    rc=$?
    if [ -s "$w/requests" ]; then seen=sent; fi
    echo "   $label: exit $rc, $seen (want $want)"
    if [ "$want" = sent ]; then
        [ "$rc" -eq 0 ] && [ "$seen" = sent ] && [ -e "$w/started" ] && return 0
    else
        [ "$rc" -eq 3 ] && [ "$seen" = refused ] && [ ! -e "$w/started" ] && grep -q "$want" "$w/out" && return 0
    fi
    bad="$bad $label"
}

blocked=deepseek/ds-1
echo "1. deepseek is blocked for salus: every slot refuses before a request"
blocklist '["deepseek"]'
for slot in OPENROUTER_MODEL OPENROUTER_HAIKU OPENROUTER_SONNET OPENROUTER_OPUS; do
    launch "salus-$slot" "is blocked for salus" "$w/chart" "$slot=$blocked"
done
echo "2. Controls that must reach the stub (the allowed vendor is the default, anthropic)"
launch "salus-allowed-vendor" sent "$w/chart"
launch "other-content-blocked-vendor" sent "$w/code" OPENROUTER_MODEL="$blocked"
echo "3. A malformed list refuses, an empty list blocks nothing"
blocklist '"deepseek"'
launch "salus-malformed-list" "blocklist cannot be read" "$w/chart"
blocklist '[]'
launch "salus-empty-list" sent "$w/chart" OPENROUTER_MODEL="$blocked"

[ -z "$bad" ] || fail "wrong result for:$bad"
echo "EVIDENCE-CLAIM holds"
