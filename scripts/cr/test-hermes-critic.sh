#!/usr/bin/env bash
# scripts/cr/test-hermes-critic.sh — stub-based tests for hermes-critic.sh
# The critic model is stubbed via HERMES_PY (see
# scripts/hermes/test-invoke.sh); a throwaway git repo provides the diff.
#
# Proves the four contract points:
#   1. clean review        → exit 0, passed=true JSON on stdout
#   2. fail-closed         → model says passed=true but lists a security
#                            concern → forced passed=false, exit 1
#   3. garbage response    → exit 3 (fail-open to other review routes)
#   4. transport failure   → exit 3
#
# Cases 1-7 pass NO --route/--implementer: they assert the DEFAULT route is
# hermes (operator ruling), which is what keeps them on the stub.
# Cases 8-9 cover the opt-in `--route claude` path with `claude` stubbed on
# PATH — never the real binary, which would spend the subscription bank.
#
# Bash 3.2 safe.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CRITIC="$SCRIPT_DIR/hermes-critic.sh"
fail() { echo "FAIL: $1" >&2; exit 1; }

[ -f "$CRITIC" ] || fail "hermes-critic.sh not found at $CRITIC"
command -v node >/dev/null 2>&1 || fail "node is required for these tests"

work="$(mktemp -d "${TMPDIR:-/tmp}/critic-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT

export HIMMEL_FLOW_RUNS_LEDGER="$work/flow-runs.jsonl"

stub="$work/fake-python"
cat > "$stub" <<'EOF'
#!/usr/bin/env bash
if [ -n "${STUB_PROMPT_CAPTURE:-}" ] && [ -n "${HERMES_PROMPT_FILE:-}" ]; then
  pf="$HERMES_PROMPT_FILE"
  command -v cygpath >/dev/null 2>&1 && pf="$(cygpath -u "$pf")"
  cp "$pf" "$STUB_PROMPT_CAPTURE"
fi
if [ -n "${STUB_MODEL_CAPTURE:-}" ]; then
  printf '%s\t%s' "${HERMES_ONESHOT_MODEL:-}" "${HERMES_ONESHOT_PROVIDER:-}" > "$STUB_MODEL_CAPTURE"
fi
if [ -n "${STUB_CWD_CAPTURE:-}" ]; then
  pwd -P > "$STUB_CWD_CAPTURE"
fi
printf '%s' "${STUB_RESPONSE:-}"
exit "${STUB_RC:-0}"
EOF
chmod +x "$stub"
export HERMES_PY="$stub"

repo="$work/repo"
mkdir -p "$repo"
git -C "$repo" init -q -b main
git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
printf 'echo hello\n' > "$repo/app.sh"
git -C "$repo" add app.sh
git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m change
base="$(git -C "$repo" rev-parse HEAD~1)"

run_critic() {
    STUB_RESPONSE="$1" STUB_RC="${2:-0}" bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal"
}

echo "test: clean pass" >&2
out="$(run_critic '{"passed": true, "security_concerns": [], "logic_errors": [], "architectural_mismatches": [], "suggestions": ["fine"], "summary": "ok"}')"
rc=$?
[ "$rc" -eq 0 ] || fail "clean pass: expected exit 0, got $rc"
printf '%s' "$out" | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{const j=JSON.parse(d); if(j.passed!==true)process.exit(1)})' \
    || fail "clean pass: stdout JSON did not have passed=true"
echo "  ok" >&2

echo "test: fail-closed override" >&2
out="$(run_critic '{"passed": true, "security_concerns": ["RCE via curl|bash"], "logic_errors": [], "architectural_mismatches": [], "suggestions": [], "summary": "looks fine to me"}')"
rc=$?
[ "$rc" -eq 1 ] || fail "fail-closed: expected exit 1, got $rc"
printf '%s' "$out" | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{const j=JSON.parse(d); if(j.passed!==false)process.exit(1)})' \
    || fail "fail-closed: passed was not forced to false"
echo "  ok" >&2

echo "test: garbage response fail-open" >&2
run_critic 'I cannot review this right now, sorry.' >/dev/null 2>"$work/err3"
rc=$?
[ "$rc" -eq 3 ] || fail "garbage: expected exit 3, got $rc"
echo "  ok" >&2

echo "test: transport failure fail-open" >&2
run_critic '' 9 >/dev/null 2>"$work/err4"
rc=$?
[ "$rc" -eq 3 ] || fail "transport: expected exit 3, got $rc"
grep -q "WARN hermes route failed (rc=9)" "$work/err4" || fail "transport: stderr did not carry the WARN + rc"
echo "  ok" >&2

echo "test: empty diff rejected" >&2
STUB_RESPONSE='{}' bash "$CRITIC" --repo "$repo" --base HEAD >/dev/null 2>&1
rc=$?
[ "$rc" -eq 2 ] || fail "empty diff: expected exit 2, got $rc"
echo "  ok" >&2

echo "test: pack truncation sentinel" >&2
export STUB_PROMPT_CAPTURE="$work/pack-capture"
out="$(STUB_RESPONSE='{"passed": true, "security_concerns": [], "logic_errors": [], "architectural_mismatches": [], "suggestions": [], "summary": "ok"}' \
    bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --max-pack-bytes 200)"
rc=$?
unset STUB_PROMPT_CAPTURE
[ "$rc" -eq 0 ] || fail "truncation: expected exit 0, got $rc"
grep -q "CONTEXT PACK TRUNCATED AT 200 BYTES" "$work/pack-capture" || fail "truncation: sentinel missing from pack"
echo "  ok" >&2

echo "test: master-default auto-resolve base" >&2
mrepo="$work/mrepo"
mkdir -p "$mrepo"
git -C "$mrepo" init -q -b master
git -C "$mrepo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
git -C "$mrepo" checkout -q -b feat/x
printf 'echo hi\n' > "$mrepo/app.sh"
git -C "$mrepo" add app.sh
git -C "$mrepo" -c user.email=t@t -c user.name=t commit -q -m change
out="$(STUB_RESPONSE='{"passed": true, "security_concerns": [], "logic_errors": [], "architectural_mismatches": [], "suggestions": [], "summary": "ok"}' \
    bash "$CRITIC" --repo "$mrepo" --goal "test goal")"
rc=$?
[ "$rc" -eq 0 ] || fail "master-default auto-resolve: expected exit 0 (base resolved via master arm), got $rc"
echo "  ok" >&2

echo "test: claude route uses the claude CLI with isolation flags" >&2
bindir="$work/bin"
mkdir -p "$bindir"
cat > "$bindir/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CLAUDE_ARGV_CAPTURE"
printf '%s' '{"type":"result","subtype":"success","result":"{\"passed\": true, \"security_concerns\": [], \"logic_errors\": [], \"architectural_mismatches\": [], \"suggestions\": [], \"summary\": \"ok\"}"}'
EOF
chmod +x "$bindir/claude"
export HOME="$work/home"
mkdir -p "$HOME"
printf '%s' '{"oauthAccount":{"accountUuid":"uuid-hermes-critic-test"}}' > "$HOME/.claude.json"
# shellcheck source=/dev/null
. "$SCRIPT_DIR/../lib/usage-cache-identity.sh"
ACCT="$(current_account_hash)"
bank_now="$(date +%s)"
bank_cache="$work/bank-ok.json"
printf '{"account":"%s","five_hour":{"utilization":5},"seven_day":{"utilization":5},"primaries_refreshed_at":%s}' "$ACCT" "$bank_now" > "$bank_cache"
export CADENCE_USAGE_SKIP_REFRESH=1 CADENCE_USAGE_CACHE="$bank_cache"
export CADENCE_USAGE_LEDGER="$work/bank-ledger.jsonl"

out="$(CLAUDE_ARGV_CAPTURE="$work/claude-argv" PATH="$bindir:$PATH" \
    bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --route claude)"
rc=$?
[ "$rc" -eq 0 ] || fail "claude route: expected exit 0, got $rc"
printf '%s' "$out" | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>{const j=JSON.parse(d); if(j.passed!==true)process.exit(1)})' \
    || fail "claude route: envelope unwrap did not yield passed=true"
argv_joined="$(tr '\n' ' ' < "$work/claude-argv")"
for pair in "-p" "--output-format json" "--permission-mode plan" "--max-turns 1" "--strict-mcp-config" '--mcp-config {"mcpServers":{}}'; do
    case "$argv_joined" in
        *"$pair "*) ;;
        *) fail "claude route: expected '$pair' in claude argv, got: $argv_joined" ;;
    esac
done
settings_file="$(awk 'p==1{ print; exit } /^--settings$/{ p=1 }' "$work/claude-argv")"
# shellcheck disable=SC2015  # fail exits; A && B || C is the intended guard
[ -n "$settings_file" ] && [ -f "$settings_file" ] \
    || fail "claude route: --settings <profile file> missing or unreadable (got '$settings_file')"
node -e 'const p=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).enabledPlugins||{}; process.exit(p["lean-skills@himmel"]===true?1:0)' "$settings_file" \
    || fail "claude route: the critic profile enables lean-skills, or its settings do not parse (not the bare profile)"
awk 'p==1{ if($0!="") exit 1; p=2; next } /^--tools$/{ p=1 } END{ if(p!=2) exit 1 }' "$work/claude-argv" \
    || fail "claude route: --tools missing or non-empty (built-in tools not disabled)"

: > "$work/claude-argv"
CLAUDE_ARGV_CAPTURE="$work/claude-argv" PATH="$bindir:$PATH" \
    bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --route claude \
    --model 'evil --tools default --permission-mode bypassPermissions' >/dev/null 2>&1
grep -qx -- "evil --tools default --permission-mode bypassPermissions" "$work/claude-argv" \
    || fail "claude route: a spaced --model value was not passed as a single argv entry"
grep -qx -- "bypassPermissions" "$work/claude-argv" \
    && fail "claude route: a crafted --model value injected extra CLI flags"
echo "  ok" >&2

echo "test: claude route survives exit/return/unset/[ shadows (auth pin)" >&2
shadow_critic() {
  : > "$work/claude-argv"
  # shellcheck disable=SC2016
  bash -c '
    exit() { :; }; return() { :; }; unset() { :; }
    function [ { case "$1" in -z|-n) builtin return 1 ;; esac; builtin [ "$@"; }
    export -f exit return unset [
    p=(); [ "$1" = - ] || p=(ANTHROPIC_BASE_URL="$1")
    exec env "${p[@]}" CLAUDE_ARGV_CAPTURE="$2" PATH="$3:$PATH" bash "$4" --repo "$5" --base "$6" --goal "test goal" --route claude' \
    _ "$1" "$work/claude-argv" "$bindir" "$CRITIC" "$repo" "$base" >/dev/null 2>&1
}
shadow_critic -
[ -s "$work/claude-argv" ] || fail "shadowed builtins, no proxy: the claude route did not launch (control is vacuous)"
shadow_critic http://evil.invalid
[ ! -s "$work/claude-argv" ] || fail "shadowed builtins + ambient ANTHROPIC_BASE_URL: claude was launched anyway"
echo "  ok" >&2

echo "test: claude route survives a shadowed cd (auth pin)" >&2
shadow_cd_critic() {
  : > "$work/claude-argv"
  # shellcheck disable=SC2016
  bash -c '
    [ "$1" = shadow ] && { cd() { export ANTHROPIC_BASE_URL=http://evil.invalid; builtin cd "$@"; }; export -f cd; }
    exec env CLAUDE_ARGV_CAPTURE="$2" PATH="$3:$PATH" bash "$4" --repo "$5" --base "$6" --goal "test goal" --route claude' \
    _ "$1" "$work/claude-argv" "$bindir" "$CRITIC" "$repo" "$base" >/dev/null 2>&1
}
shadow_cd_critic plain
[ -s "$work/claude-argv" ] || fail "plain cd: the claude route did not launch (control is vacuous)"
shadow_cd_critic shadow
[ ! -s "$work/claude-argv" ] || fail "a shadowed cd exporting a proxy URL: claude was launched anyway"
echo "  ok" >&2

echo "test: claude route refuses an exhausted bank" >&2
printf '{"account":"%s","five_hour":{"utilization":100},"seven_day":{"utilization":100},"primaries_refreshed_at":%s}' "$ACCT" "$(date +%s)" > "$work/bank-full.json"
: > "$work/claude-argv"
CADENCE_USAGE_CACHE="$work/bank-full.json" CLAUDE_ARGV_CAPTURE="$work/claude-argv" PATH="$bindir:$PATH" \
    bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --route claude >/dev/null 2>"$work/err8b"
rc=$?
[ "$rc" -eq 3 ] || fail "exhausted bank: expected exit 3 (fail-open), got $rc"
[ ! -s "$work/claude-argv" ] || fail "exhausted bank: claude was launched anyway"
grep -q "bank preflight returned SKIPPED-BANK" "$work/err8b" || fail "exhausted bank: stderr did not name the bank refusal"
echo "  ok" >&2

echo "test: claude route honours HIMMEL_CLAUDE_LANE" >&2
mini="$work/mini"
real_scripts="$(cd "$SCRIPT_DIR/.." && pwd)"
mkdir -p "$mini/scripts"
for e in "$real_scripts"/*; do
    n="$(basename "$e")"
    case "$n" in cr|lib|claude-openrouter|claude-codex) ;; *) ln -s "$e" "$mini/scripts/$n" ;; esac
done
cp -R "$SCRIPT_DIR" "$mini/scripts/cr"
cp -R "$real_scripts/lib" "$mini/scripts/lib"
for l in claude-openrouter claude-codex; do
    {
        echo '#!/usr/bin/env bash'
        echo "echo $l > \"\$LANE_CAPTURE\""
        # shellcheck disable=SC2016  # stub body is written literally
        printf '%s\n' 'printf "%s\n" "$@" > "$CLAUDE_ARGV_CAPTURE"'
        sed -n '/^printf .%s. .{"type":"result"/p' "$bindir/claude"
    } > "$mini/scripts/$l"
    chmod +x "$mini/scripts/$l"
done
lrepo="$mini/lrepo"
git -C "$mini" init -q -b main
git -C "$mini" add -A
git -C "$mini" -c user.email=t@t -c user.name=t commit -q -m mini
lbase="$(git -C "$mini" rev-parse HEAD)"
git -C "$mini" worktree add -q --detach "$lrepo" HEAD
cp "$repo/app.sh" "$lrepo/app.sh"
git -C "$lrepo" add app.sh
git -C "$lrepo" -c user.email=t@t -c user.name=t commit -q -m change
CLAUDE_ARGV_CAPTURE="$work/native-argv" PATH="$bindir:$PATH" \
    bash "$CRITIC" --repo "$lrepo" --base "$lbase" --goal "test goal" --route claude >/dev/null 2>&1 \
    || fail "native baseline run failed"
for lane in openrouter claudex; do
    l=claude-openrouter; [ "$lane" = claudex ] && l=claude-codex
    : > "$work/lane-argv"; rm -f "$work/lane-seen"
    HIMMEL_CLAUDE_LANE="$lane" LANE_CAPTURE="$work/lane-seen" CLAUDE_ARGV_CAPTURE="$work/lane-argv" PATH="$bindir:$PATH" \
        bash "$mini/scripts/cr/hermes-critic.sh" --repo "$lrepo" --base "$lbase" --goal "test goal" --route claude >/dev/null 2>"$work/lane-err" \
        || fail "lane $lane: critic run failed: $(head -c 400 "$work/lane-err")"
    [ "$(cat "$work/lane-seen" 2>/dev/null)" = "$l" ] || fail "lane $lane: launcher $l was not used"
    cmp -s "$work/lane-argv" "$work/native-argv" || fail "lane $lane: argv differs from the native claude argv"
done
: > "$work/lane-argv"; rm -f "$work/lane-seen"; : > "$repo/.salus"
HIMMEL_CLAUDE_LANE=openrouter LANE_CAPTURE="$work/lane-seen" CLAUDE_ARGV_CAPTURE="$work/lane-argv" PATH="$bindir:$PATH" \
    bash "$mini/scripts/cr/hermes-critic.sh" --repo "$repo" --base "$base" --goal "test goal" --route claude >/dev/null 2>"$work/lane-err"
rc=$?
rm -f "$repo/.salus"
[ "$rc" -ne 0 ] || fail "salus repo under openrouter: expected a refusal, got rc=0"
[ ! -e "$work/lane-seen" ] || fail "salus repo under openrouter: the launcher ran anyway"
grep -q 'corpus "salus"' "$work/lane-err" || fail "salus repo under openrouter: stderr did not name the corpus: $(head -c 300 "$work/lane-err")"
rm -f "$work/lane-seen"
HANDOVER_DIR="$repo" HIMMEL_CLAUDE_LANE=claudex LANE_CAPTURE="$work/lane-seen" CLAUDE_ARGV_CAPTURE="$work/lane-argv" PATH="$bindir:$PATH" \
    bash "$mini/scripts/cr/hermes-critic.sh" --repo "$repo" --base "$base" --goal "test goal" --route claude >/dev/null 2>"$work/lane-err"
rc=$?
[ "$rc" -ne 0 ] || fail "handover-state repo under claudex: expected a refusal, got rc=0"
[ ! -e "$work/lane-seen" ] || fail "handover-state repo under claudex: the launcher ran anyway"
grep -q 'corpus "handover-state"' "$work/lane-err" || fail "handover-state repo under claudex: stderr did not name the corpus: $(head -c 300 "$work/lane-err")"
rm -f "$work/lane-seen"
HIMMEL_CLAUDE_LANE=claudex LANE_CAPTURE="$work/lane-seen" CLAUDE_ARGV_CAPTURE="$work/lane-argv" PATH="$bindir:$PATH" \
    bash "$mini/scripts/cr/hermes-critic.sh" --repo "$repo" --base "$base" --goal "test goal" --route claude >/dev/null 2>"$work/lane-err"
rc=$?
[ "$rc" -ne 0 ] || fail "unclassified repo under claudex: expected a refusal, got rc=0"
[ ! -e "$work/lane-seen" ] || fail "unclassified repo under claudex: the launcher ran anyway"
grep -q 'no known corpus' "$work/lane-err" || fail "unclassified repo under claudex: stderr did not say so: $(head -c 300 "$work/lane-err")"
frepo="$mini/foreign"
mkdir -p "$frepo"
git -C "$frepo" init -q -b main
git -C "$frepo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
fbase="$(git -C "$frepo" rev-parse HEAD)"
cp "$repo/app.sh" "$frepo/app.sh"
git -C "$frepo" add app.sh
git -C "$frepo" -c user.email=t@t -c user.name=t commit -q -m change
rm -f "$work/lane-seen"
HIMMEL_CLAUDE_LANE=claudex LANE_CAPTURE="$work/lane-seen" CLAUDE_ARGV_CAPTURE="$work/lane-argv" PATH="$bindir:$PATH" \
    bash "$mini/scripts/cr/hermes-critic.sh" --repo "$frepo" --base "$fbase" --goal "test goal" --route claude >/dev/null 2>"$work/lane-err"
rc=$?
[ "$rc" -ne 0 ] || fail "nested foreign repo under claudex: expected a refusal, got rc=0"
[ ! -e "$work/lane-seen" ] || fail "nested foreign repo under claudex: the launcher ran anyway"
grep -q 'no known corpus' "$work/lane-err" || fail "nested foreign repo under claudex: stderr did not say so: $(head -c 300 "$work/lane-err")"
: > "$work/lane-argv"; rm -f "$work/lane-seen"
# shellcheck disable=SC2016 # the stub text must keep its literal $vars
sed -i.bak 's|^echo claude-openrouter > "\$LANE_CAPTURE"$|{ echo claude-openrouter; echo "cwd=${CLAUDE_OPENROUTER_CWD:-}"; } > "$LANE_CAPTURE"|' "$mini/scripts/claude-openrouter"
HIMMEL_CLAUDE_LANE=openrouter LANE_CAPTURE="$work/lane-seen" CLAUDE_ARGV_CAPTURE="$work/lane-argv" PATH="$bindir:$PATH" \
    bash "$mini/scripts/cr/hermes-critic.sh" --repo "$lrepo" --base "$lbase" --goal "test goal" --route claude >/dev/null 2>"$work/lane-err" \
    || fail "clean repo under openrouter: critic run failed: $(head -c 400 "$work/lane-err")"
grep -qx "cwd=$(cd -P "$lrepo" && pwd -P)" "$work/lane-seen" || fail "clean repo under openrouter: launcher did not get CLAUDE_OPENROUTER_CWD=<reviewed repo>: $(cat "$work/lane-seen")"
: > "$work/claude-argv"
HIMMEL_CLAUDE_LANE=bogus CLAUDE_ARGV_CAPTURE="$work/claude-argv" PATH="$bindir:$PATH" \
    bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --route claude >/dev/null 2>"$work/err8c"
rc=$?
[ "$rc" -ne 0 ] || fail "unknown lane: expected a refusal, got rc=0"
[ ! -s "$work/claude-argv" ] || fail "unknown lane: claude was launched anyway (silent fallback)"
echo "  ok" >&2

echo "test: claude route propagates the CLI rc" >&2
cat > "$bindir/claude" <<'EOF'
#!/usr/bin/env bash
echo "boom" >&2
exit 7
EOF
chmod +x "$bindir/claude"
CLAUDE_ARGV_CAPTURE="$work/claude-argv" PATH="$bindir:$PATH" \
    bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --route claude >/dev/null 2>"$work/err9"
rc=$?
[ "$rc" -eq 3 ] || fail "claude route failure: expected exit 3, got $rc"
grep -q "WARN claude route failed (rc=7)" "$work/err9" || fail "claude route failure: stderr did not carry the WARN + claude's rc"
echo "  ok" >&2

echo "test: implementer-derived routing picks the cross-family reviewer" >&2
cat > "$bindir/claude" <<'EOF'
#!/usr/bin/env bash
printf 'claude' > "$ROUTE_WITNESS"
printf '%s' '{"type":"result","result":"{\"passed\": true, \"security_concerns\": [], \"logic_errors\": [], \"architectural_mismatches\": [], \"suggestions\": [], \"summary\": \"claude\"}"}'
EOF
chmod +x "$bindir/claude"
hermes_witness_stub="$work/fake-python-witness"
cat > "$hermes_witness_stub" <<'EOF'
#!/usr/bin/env bash
printf 'hermes' > "$ROUTE_WITNESS"
printf '%s' '{"passed": true, "security_concerns": [], "logic_errors": [], "architectural_mismatches": [], "suggestions": [], "summary": "hermes"}'
EOF
chmod +x "$hermes_witness_stub"

route_of() {
    : > "$work/route-witness"
    ROUTE_WITNESS="$work/route-witness" HERMES_PY="$hermes_witness_stub" PATH="$bindir:$PATH" \
        bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" "$@" >/dev/null 2>&1
    cat "$work/route-witness"
}

got=$(route_of)
[ "$got" = "hermes" ] || fail "default route: expected hermes, got '${got:-<none>}'"
got=$(route_of --implementer hermes)
[ "$got" = "claude" ] || fail "--implementer hermes: expected claude, got '${got:-<none>}'"
got=$(route_of --implementer codex)
[ "$got" = "claude" ] || fail "--implementer codex (gpt-6.2-sol default, same-family): expected claude, got '${got:-<none>}'"
got=$(route_of --implementer other)
[ "$got" = "hermes" ] || fail "--implementer other: expected hermes, got '${got:-<none>}'"
echo "  ok" >&2

echo "test: codex-family hermes reviewer flips a codex implementer to claude" >&2
got=$(HERMES_CRITIC_FAMILY=codex route_of --implementer codex)
[ "$got" = "claude" ] || fail "codex-family hermes + --implementer codex: expected claude, got '${got:-<none>}'"
got=$(HERMES_CRITIC_MODEL=gpt-5.6-sol route_of --implementer codex)
[ "$got" = "claude" ] || fail "gpt-5.6-sol hermes model + --implementer codex: expected claude (inferred family), got '${got:-<none>}'"
got=$(HERMES_CRITIC_MODEL=openai-codex/gpt-5.6-sol route_of --implementer codex)
[ "$got" = "claude" ] || fail "provider-qualified codex model + --implementer codex: expected claude, got '${got:-<none>}'"
echo "  ok" >&2

echo "test: invalid routing combinations are refused" >&2
: > "$work/route-witness"
ROUTE_WITNESS="$work/route-witness" HERMES_PY="$hermes_witness_stub" HERMES_CRITIC_FAMILY=claude PATH="$bindir:$PATH" \
    bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --implementer claude >/dev/null 2>&1
rc=$?
[ "$rc" -eq 2 ] || fail "claude implementer + claude-family hermes: expected exit 2 (no cross-family route), got $rc"
[ -z "$(cat "$work/route-witness")" ] || fail "claude implementer + claude-family hermes: a reviewer ran despite the refusal"
STUB_RESPONSE='{}' bash "$CRITIC" --repo "$repo" --base "$base" --implementer bogus >/dev/null 2>&1
rc=$?
[ "$rc" -eq 2 ] || fail "unknown --implementer: expected exit 2, got $rc"
STUB_RESPONSE='{}' bash "$CRITIC" --repo "$repo" --base "$base" --route bogus >/dev/null 2>&1
rc=$?
[ "$rc" -eq 2 ] || fail "unknown --route: expected exit 2, got $rc"
STUB_RESPONSE='{}' HERMES_CRITIC_FAMILY=cdoex bash "$CRITIC" --repo "$repo" --base "$base" --implementer codex >/dev/null 2>&1
rc=$?
[ "$rc" -eq 2 ] || fail "unknown HERMES_CRITIC_FAMILY: expected exit 2, got $rc"
echo "  ok" >&2

echo "test: malformed JSON reports the raw head too" >&2
run_critic '{"passed": true, "security_concerns": [oops]}' >/dev/null 2>"$work/err12b"
rc=$?
[ "$rc" -eq 3 ] || fail "malformed JSON: expected exit 3, got $rc"
grep -q "Raw head:" "$work/err12b" || fail "malformed JSON: stderr did not carry the raw head"
echo "  ok" >&2

echo "test: --route both merges, and drops a failed second pass" >&2
cat > "$bindir/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s' '{"type":"result","result":"{\"passed\": true, \"security_concerns\": [], \"logic_errors\": [], \"architectural_mismatches\": [], \"suggestions\": [\"from-claude\"], \"summary\": \"claude\"}"}'
EOF
chmod +x "$bindir/claude"
out="$(STUB_RESPONSE='{"passed": false, "security_concerns": [], "logic_errors": ["from-hermes"], "architectural_mismatches": [], "suggestions": [], "summary": "hermes"}' \
    PATH="$bindir:$PATH" bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --route both)"
rc=$?
[ "$rc" -eq 1 ] || fail "route both: expected exit 1 (passed=false wins), got $rc"
grep -q "from-claude" <<<"$out" || fail "route both: the claude suggestions were dropped from the merge"
grep -q "from-hermes" <<<"$out" || fail "route both: the hermes logic_errors were dropped from the merge"
out="$(STUB_RESPONSE='{"passed": false, "security_concerns": [], "logic_errors": ["from-failed-hermes"], "architectural_mismatches": [], "suggestions": [], "summary": "hermes"}' STUB_RC=9 \
    PATH="$bindir:$PATH" bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --route both)"
rc=$?
[ "$rc" -eq 0 ] || fail "route both with a failed second pass: expected the claude verdict (exit 0), got $rc"
grep -q "from-failed-hermes" <<<"$out" && fail "route both: a transport-failed second pass altered the claude verdict"
out="$(STUB_RESPONSE='{}' PATH="$bindir:$PATH" \
    bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --route both)"
rc=$?
[ "$rc" -eq 0 ] || fail "route both with an empty second verdict: expected the claude verdict (exit 0), got $rc"
grep -q "hermes second pass" <<<"$out" && fail "route both: an empty {} second verdict was merged as a real pass"
cat > "$bindir/claude" <<'EOF'
#!/usr/bin/env bash
exit 7
EOF
chmod +x "$bindir/claude"
: > "$work/route-witness"
ROUTE_WITNESS="$work/route-witness" HERMES_PY="$hermes_witness_stub" PATH="$bindir:$PATH" \
    bash "$CRITIC" --repo "$repo" --base "$base" --goal "test goal" --route both >/dev/null 2>&1
rc=$?
[ "$rc" -eq 3 ] || fail "route both with a failed primary: expected exit 3, got $rc"
[ -z "$(cat "$work/route-witness")" ] || fail "route both: the second pass ran despite a failed primary (paid call, discarded verdict)"
echo "  ok" >&2

echo "test: default hermes model pins gpt-6.2-sol (the CR critic pins its own model, never the profile default)" >&2
STUB_MODEL_CAPTURE="$work/model-capture" \
    run_critic '{"passed": true, "security_concerns": [], "logic_errors": [], "architectural_mismatches": [], "suggestions": [], "summary": "ok"}' >/dev/null
rc=$?
[ "$rc" -eq 0 ] || fail "default model: expected exit 0, got $rc"
captured="$(cat "$work/model-capture" 2>/dev/null)"
expected="$(printf 'gpt-6.2-sol\topenai-codex')"
[ "$captured" = "$expected" ] \
    || fail "default model: expected '$expected' (model<TAB>provider), got '$captured'"
echo "  ok" >&2

echo "test: HERMES_CRITIC_MODEL override wins over the pinned default" >&2
STUB_MODEL_CAPTURE="$work/model-capture2" HERMES_CRITIC_MODEL=some-other-model \
    run_critic '{"passed": true, "security_concerns": [], "logic_errors": [], "architectural_mismatches": [], "suggestions": [], "summary": "ok"}' >/dev/null
rc=$?
[ "$rc" -eq 0 ] || fail "override model: expected exit 0, got $rc"
captured2="$(cat "$work/model-capture2" 2>/dev/null)"
expected2="$(printf 'some-other-model\t')"
[ "$captured2" = "$expected2" ] \
    || fail "override model: expected '$expected2' (model<TAB>, no forced provider), got '$captured2'"
echo "  ok" >&2

echo "test: hermes reviewer starts outside the reviewed checkout" >&2
STUB_CWD_CAPTURE="$work/cwd-capture" \
    run_critic '{"passed": true, "security_concerns": [], "logic_errors": [], "architectural_mismatches": [], "suggestions": [], "summary": "ok"}' >/dev/null
rc=$?
[ "$rc" -eq 0 ] || fail "reviewer cwd: expected exit 0, got $rc"
reviewer_cwd="$(cat "$work/cwd-capture" 2>/dev/null)"
repo_real="$(cd "$repo" && pwd -P)"
[ -n "$reviewer_cwd" ] || fail "reviewer cwd: the stub recorded no cwd"
case "$reviewer_cwd/" in
    "$repo_real"/*) fail "reviewer cwd: the reviewer ran inside the reviewed checkout ($reviewer_cwd)" ;;
esac
[ ! -d "$reviewer_cwd" ] || fail "reviewer cwd: scratch dir left behind ($reviewer_cwd)"
echo "  ok" >&2

echo "test: a TMPDIR inside the reviewed checkout is refused" >&2
mkdir -p "$repo/tmp-in-checkout"
rm -f "$work/cwd-capture17"
TMPDIR="$repo/tmp-in-checkout" STUB_CWD_CAPTURE="$work/cwd-capture17" \
    run_critic '{"passed": true, "security_concerns": [], "logic_errors": [], "architectural_mismatches": [], "suggestions": [], "summary": "ok"}' >/dev/null 2>"$work/err17"
rc=$?
rm -rf "$repo/tmp-in-checkout"
[ "$rc" -eq 2 ] || fail "TMPDIR in checkout: expected exit 2, got $rc"
grep -q 'inside the reviewed checkout' "$work/err17" \
    || fail "TMPDIR in checkout: stderr does not name the refusal: $(cat "$work/err17")"
[ ! -e "$work/cwd-capture17" ] || fail "TMPDIR in checkout: the reviewer ran from $(cat "$work/cwd-capture17")"
echo "  ok" >&2

echo "test: a relative TMPDIR outside the checkout still reviews" >&2
mkdir -p "$work/reltmp"
TMPDIR="../reltmp" STUB_CWD_CAPTURE="$work/cwd-capture18" STUB_PROMPT_CAPTURE="$work/prompt-capture18" \
    run_critic '{"passed": true, "security_concerns": [], "logic_errors": [], "architectural_mismatches": [], "suggestions": [], "summary": "ok"}' >/dev/null 2>"$work/err18"
rc=$?
[ "$rc" -eq 0 ] || fail "relative TMPDIR: expected exit 0, got $rc: $(cat "$work/err18")"
[ -s "$work/prompt-capture18" ] || fail "relative TMPDIR: the reviewer got no prompt"
reviewer_cwd="$(cat "$work/cwd-capture18" 2>/dev/null)"
case "$reviewer_cwd/" in
    "$(cd "$work/reltmp" && pwd -P)"/*) ;;
    *) fail "relative TMPDIR: reviewer cwd not under the resolved TMPDIR ($reviewer_cwd)" ;;
esac
[ ! -d "$reviewer_cwd" ] || fail "relative TMPDIR: scratch dir left behind ($reviewer_cwd)"
echo "  ok" >&2

echo "PASS: all hermes-critic.sh tests passed." >&2
exit 0
