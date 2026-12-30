#!/usr/bin/env bash
# Promise: on a pair head the panel runs two cross-family reviewers over one pinned input, writes the pair row last, and leaves single, off and legacy runs byte-identical.
set -uo pipefail
unset HIMMEL_REPO CRITICS_JSON CRITICS_BASE_JSON CRITICS_LOCAL_JSON HIMMELCTL_CACHE_DIR BASH_ENV CR_LEDGER CRITIC_LEDGER_APPEND \
    CRITIC_FIRST_PASS CR_PROFILE CRITIC_PANEL_TIERS CRITIC_PARALLEL CRITIC_TIMEOUT_SECS CRITIC_PANEL_TOTAL_TIMEOUT_SECS \
    CRITIC_PANEL_STARTED_AT CR_TRIVIALITY_OVERRIDE CR_CLAUDE_CRITIC_EFFORT HIMMEL_API_LANE CFP_GEMINI_API_LAUNCHER \
    FM_BEHAV FM_VMODE FM_MUTATE FM_JUMP
HERE="$(cd "$(dirname "$0")" && pwd)"
PANEL_SRC="${PAIR_PANEL_SRC:-$HERE/critic-panel.sh}"
W="$(mktemp -d -t critic-panel-pair.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home" HIMMEL_POLICY_FOLLOWS_HOME=1 TMPDIR="$W/tmp"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
export GIT_AUTHOR_DATE=2021-06-01T00:00:00Z GIT_COMMITTER_DATE=2021-06-01T00:00:00Z
export GIT_CONFIG_GLOBAL="$W/gitconfig"
mkdir -p "$HOME/.himmel" "$HOME/.config/himmel" "$TMPDIR" "$W/out" "$W/bin"
printf '%064d\n' 7 > "$HOME/.config/himmel/go-hmac.key"
git config --global init.defaultBranch main
git config --global commit.gpgsign false
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: got [$2] want [$3]"; fails=$((fails + 1)); fi; }
has() { if grep -qF -- "$3" <<< "$2"; then echo "ok - $1"; else echo "FAIL - $1: [$2] lacks [$3]"; fails=$((fails + 1)); fi; }
policy_on() { printf '{"policy":{"CR_IMPL_FAMILY_SINCE":"2020-01-01"}}\n' > "$HOME/.himmel/config.json"; }
policy_off() { printf '{"policy":{}}\n' > "$HOME/.himmel/config.json"; }
policy_on

T="$W/tree"
mkdir -p "$T/scripts/cr" "$T/scripts/lib" "$T/scripts/guardrails"
for f in "$HERE"/*.sh "$HERE"/*.js "$HERE"/*.cjs "$HERE"/*.json; do
    case "$f" in */test-*) continue ;; esac
    [ -f "$f" ] && cp "$f" "$T/scripts/cr/"
done
cp -R "$HERE/perspectives" "$T/scripts/cr/perspectives"
for f in "$HERE"/../lib/*.sh "$HERE"/../lib/*.cjs "$HERE"/../lib/*.mjs; do
    case "$f" in */test-*) continue ;; esac
    [ -f "$f" ] && cp "$f" "$T/scripts/lib/"
done
cp "$HERE/../guardrails/lib.sh" "$T/scripts/guardrails/lib.sh"
cp "$PANEL_SRC" "$T/scripts/cr/critic-panel.sh"
BASE_PANEL="$W/base-panel.sh"
BASE_OK=1
if ! git -C "$HERE" rev-parse --verify -q origin/main >/dev/null 2>&1; then
    BASE_OK=0
elif git -C "$HERE" show origin/main:scripts/cr/critic-panel.sh > "$BASE_PANEL" 2>/dev/null; then
    ! grep -q 'critic-pair.cjs' "$BASE_PANEL" || BASE_OK=0
else
    BASE_OK=0
    echo "FAIL - baseline: git could not read scripts/cr/critic-panel.sh from origin/main"
    fails=$((fails + 1))
fi
[ "$BASE_OK" = 1 ] || cp "$PANEL_SRC" "$BASE_PANEL"
mkdir -p "$W/basetree" && cp -R "$T/." "$W/basetree/" && cp "$BASE_PANEL" "$W/basetree/scripts/cr/critic-panel.sh"
REAL_DATE="$(command -v date)"
cat > "$W/bin/date" <<EOS
#!/usr/bin/env bash
if [ "\${1:-}" = "+%s" ]; then [ -z "\${FM_TICK:-}" ] || sleep 1.1; echo \$(( \$("$REAL_DATE" +%s) + \$(cat "$W/offset" 2>/dev/null || echo 0) )); else exec "$REAL_DATE" "\$@"; fi
EOS
chmod +x "$W/bin/date"

cat > "$W/cfp.sh" <<'EOS'
#!/usr/bin/env bash
slug=""; model=""; attempt="-"; disp="-"; verify="-"; ctx="-"; prov="-"
while [ $# -gt 0 ]; do
    case "$1" in
        --slug) slug="$2"; shift 2 ;;
        --model) model="$2"; shift 2 ;;
        --attempt) attempt="$2"; shift 2 ;;
        --dispatch-file) disp="$2"; shift 2 ;;
        --verify-file) verify="$2"; shift 2 ;;
        --context-file) ctx="$2"; shift 2 ;;
        --provider) prov="$2"; shift 2 ;;
        *) shift ;;
    esac
done
n=$(( $(cat "$FM_SEEN/n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FM_SEEN/n"
kind=review; [ "$verify" = - ] || kind=verify
[ "$kind" = verify ] || cat > "$FM_SEEN/stdin-$slug-$n"
printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$slug" "$model" "$attempt" "$kind" "$prov" "$([ "$ctx" = - ] && echo noctx || echo ctx)" >> "$FM_CAP"
[ "$ctx" = - ] || cp "$ctx" "$FM_SEEN/ctx-$slug-$n"
[ "$verify" = - ] || cp "$verify" "$FM_SEEN/verify-$slug-$n.json"
[ "$disp" = - ] || cp "$disp" "$FM_SEEN/disp-$slug-$n.json"
[ "${FM_MUTATE:-}" != "$slug" ] || [ "$ctx" = - ] || echo mutated >> "$ctx"
[ "${FM_JUMP:-}" != "$slug:$model" ] || echo 5000 > "$FM_OFFSET"
mode=ok
for kv in ${FM_BEHAV:-}; do
    case "${kv%%=*}" in "$slug"|"$slug@$model"|"$slug:$kind") mode="${kv#*=}" ;; esac
done
case "$mode" in
    quota5) echo "Error: Usage limit reached for the past 5 hours" >&2; exit 1 ;;
    exhaust) echo "Error: You exceeded your current quota" >&2; exit 1 ;;
    longq) echo "critic-first-pass.sh: gemini-api launcher refused: insufficient balance" >&2; exit 1 ;;
    reserve) echo "critic-first-pass.sh: pair-reserve: the Gemini standby reserve refused this pair call" >&2; exit 12 ;;
    timeout) exit 124 ;;
    slow) sleep 3; exit 124 ;;
    auth) echo "Error: 401 Unauthorized: not logged in" >&2; exit 1 ;;
    http4) echo "Error: 400 bad request" >&2; exit 1 ;;
    skip) echo "critic skipped" >&2; exit 5 ;;
    fail) echo "boom" >&2; exit 1 ;;
esac
if [ "$kind" = verify ]; then
    node -e '
      const j = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")), mode = process.argv[2] || "confirm";
      for (const f of j.findings) {
        const line = f.excerpt.split("\n")[f.line - f.excerpt_start].trim();
        const loc = f.file + ":" + f.line;
        if (mode === "confirm") console.log("CONFIRM " + f.id);
        else if (mode === "refute") console.log("REFUTE " + f.id + " " + loc + " \"" + line + "\" — the code calls guard_check_fn directly at this line so the missing check claimed about guard_check_fn does not exist");
        else if (mode === "noquote") console.log("REFUTE " + f.id + " " + loc + " \"this text is nowhere in the file\" — the code calls guard_check_fn directly at this line so the claim about guard_check_fn is wrong");
        else if (mode === "generic") console.log("REFUTE " + f.id + " " + loc + " \"" + line + "\" — wholly irrelevant remark concerning weather patterns today");
        else if (mode === "dup") { console.log("CONFIRM " + f.id); console.log("REFUTE " + f.id + " " + loc + " \"" + line + "\" — the code calls guard_check_fn directly at this line so the claim about guard_check_fn is wrong"); }
      }' "$verify" "${FM_VMODE:-confirm}"
    exit 0
fi
if [ -f "$FM_OUT/$slug.txt" ]; then cat "$FM_OUT/$slug.txt"; exit 0; fi
printf '# %s First-Pass Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n' "$slug"
EOS
chmod +x "$W/cfp.sh"
cat > "$W/la-wrap.sh" <<'EOS'
#!/usr/bin/env bash
if [ "$1" = "${LA_FAIL:-none}" ]; then echo "la-wrap: injected $1 failure" >&2; exit 1; fi
exec bash "$LA_REAL" "$@"
EOS
chmod +x "$W/la-wrap.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$W/alert.sh"
chmod +x "$W/alert.sh"
printf '{"range": ["scripts/hooks/guard.sh", 1, 3]}\n\ncontext text for the whole change\n' > "$W/ctx.txt"

FLOOR='"claude_floor":{"slug":"claude","model":"claude-opus-5-5","provider":"claude-subscription","effort":"medium","when":"codex-exhausted"},'
CODEX='{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","route_provider":"openai-codex","tier":"paid","effort":"high","mode":"hard","required":true}'
RABBIT='{"slug":"coderabbit","provider":"github-app","mode":"best-effort"}'
gem_row() {
    printf '{"slug":"gemini-api","model":"gemini-4-neon","provider":"gemini-api","route_provider":"gemini-api","max_budget_usd":1,"origin_nwo":"%s","standby_reserve_usd":25,"roles":%s%s}' "${1:-yotamleo-org/himmel}" "${2:-[\"standby\",\"pair\"]}" "${3:-}"
}
GEM="$(gem_row)"
GEMPAIR="$(gem_row yotamleo-org/himmel '["pair"]')"
GEMOTHER="$(gem_row acme/widgets)"
GEMSTAND='{"slug":"gemini-api","model":"gemini-4-neon","provider":"gemini-api","route_provider":"gemini-api","max_budget_usd":1,"origin_nwo":"yotamleo-org/himmel"}'
GEMCHAIN="$(gem_row yotamleo-org/himmel '["standby","pair"]' ',"fallback_models":["gemini-4-flash","gemini-4-lite"],"fallback_provider":"gemini-api","fallback_trigger":"any"')"
GEMFB="$(gem_row yotamleo-org/himmel '["standby","pair"]' ',"fallback_models":["gpt-6.2-mini"],"fallback_provider":"openai-codex"')"
GEMFB1="$(gem_row yotamleo-org/himmel '["pair"]' ',"fallback_models":["gemini-4-flash"],"fallback_provider":"gemini-api","fallback_trigger":"any"')"
GEMTIGHT="$(gem_row yotamleo-org/himmel '["standby","pair"]' ',"fallback_models":["gemini-4-flash","gemini-4-lite"],"fallback_provider":"gemini-api","fallback_trigger":"any","timeout_secs":1')"
CPAIR='{"slug":"claude-pair","model":"claude-opus-5-5","provider":"claude-subscription","route_provider":"claude-subscription","effort":"medium","roles":["pair"]}'
GROK='{"slug":"grok-x","model":"grok-4","provider":"hermes","route_provider":"openrouter","effort":"low","roles":["pair"]}'
CODEXFB='{"slug":"codex","model":"gpt-6.2-sol","provider":"openai-codex","route_provider":"openai-codex","tier":"paid","effort":"high","mode":"hard","required":true,"fallback_models":["gemini-4-flash"],"fallback_provider":"gemini-api","fallback_trigger":"any","standby_reserve_usd":25,"origin_nwo":"yotamleo-org/himmel","max_budget_usd":1}'
ADV='{"slug":"adv-x","model":"deepseek-v4","provider":"test","tier":"paid","mode":"advisory"}'
reg() {
    local scope=""
    [ "$2" = none ] || scope="\"pair_scope\":\"$2\","
    printf '{%s%s"panel":[%s],"standby":[%s]}\n' "$FLOOR" "$scope" "$3" "$4" > "$W/reg-$1.json"
}
reg off none "$CODEX,$RABBIT" "$GEM"
reg both blast "$CODEX,$RABBIT" "$GEM"
reg gempair blast "$CODEX,$RABBIT" "$GEMPAIR"
reg nopair blast "$CODEX,$RABBIT" "$GEMSTAND"
reg three blast "$CODEX,$RABBIT" "$GEMFB,$GROK"
reg other blast "$CODEX,$RABBIT" "$GEMOTHER"
reg both2 blast "$CODEX,$RABBIT" "$GEM,$CPAIR"
reg cpairstd blast "$CODEX,$RABBIT" "$GEMSTAND,$CPAIR"
reg cpairstd2 blast "$CODEX,$RABBIT" "$GEMSTAND,$CPAIR"
reg chain blast "$CODEX,$RABBIT" "$GEMCHAIN"
reg tight blast "$CODEX,$RABBIT" "$GEMTIGHT"
reg fbcodex blast "$CODEXFB,$RABBIT" "$GEM"
reg codexfb2 blast "$CODEXFB,$RABBIT" "$GEMPAIR,$GROK"
reg gemfb1 blast "$CODEX,$RABBIT" "$GEMFB1"
reg adv blast "$CODEX,$ADV,$RABBIT" "$GEM,$CPAIR"

n=0
new_repo() {
    n=$((n + 1)); R="$W/r$n"
    mkdir -p "$R/scripts/hooks" "$R/docs"
    git -C "$R" init -q
    git -C "$R" remote add origin https://github.com/yotamleo-org/himmel.git
    awk 'BEGIN { for (i = 1; i <= 100; i++) { if (i == 50) print "readonly GUARD_TOKEN=abcdef12345"; else printf "guard_step_%d() { return 0; }\n", i } }' > "$R/scripts/hooks/guard.sh"
    printf 'doc\n' > "$R/docs/a.md"
    git -C "$R" add -A
    git -C "$R" commit -q -m init
    git -C "$R" update-ref refs/remotes/origin/main HEAD
    git -C "$R" checkout -q -b feat/x
    if [ "$1" = docs ]; then
        printf 'doc two\n' > "$R/docs/a.md"
        git -C "$R" commit -q -am docs
    else
        awk 'NR == 3 { print "guard_step_3() { return 1; }"; next } { print }' "$R/scripts/hooks/guard.sh" > "$R/g.tmp" && mv "$R/g.tmp" "$R/scripts/hooks/guard.sh"
        git -C "$R" commit -q -am early
        awk 'NR == 90 { print "guard_step_90() { return 1; }"; next } { print }' "$R/scripts/hooks/guard.sh" > "$R/g.tmp" && mv "$R/g.tmp" "$R/scripts/hooks/guard.sh"
        git -C "$R" commit -q -am later
    fi
    H="$(git -C "$R" rev-parse HEAD)"
    B="$(git -C "$R" rev-parse origin/main)"
    DIFF="$(git -C "$R" diff HEAD~1 HEAD)"
    LEDGER="$R/.git/cr-critic-scores.jsonl"
    rm -f "$W/out/"* "$W/offset"
    OVERLAY=""
}
LAREAL="$T/scripts/cr/ledger-append.sh"
stamp() {
    local fam
    fam="$(node "$T/scripts/lib/model-family.cjs" family "$1")"
    CR_LEDGER="$LEDGER" bash "$LAREAL" lineage --branch feat/x --kind-of model --family "$fam" --model "$1" --source t3:fixture --actor launcher >/dev/null 2>&1 \
        || { echo "FAIL - fixture lineage"; fails=$((fails + 1)); }
}
run() {
    local name="$1" regname="$2"; shift 2
    local envs=() pargs=()
    while [ $# -gt 0 ]; do
        case "$1" in --) shift; pargs=("$@"); break ;; *) envs[${#envs[@]}]="$1"; shift ;; esac
    done
    : > "$W/cap-$name"; rm -rf "$W/seen-$name"; mkdir -p "$W/seen-$name"
    ( cd "$R" && env -u HIMMEL_API_LANE -u CR_LEDGER HOME="$HOME" HIMMEL_POLICY_FOLLOWS_HOME=1 PATH="$W/bin:$PATH" \
        CRITIC_PANEL_TIERS=paid CR_TRIVIALITY_OVERRIDE=full CR_TARGET_PR=4242 \
        CRITIC_FIRST_PASS="${CFP_USE:-$W/cfp.sh}" CRITIC_LEDGER_APPEND="${LA_USE:-$LAREAL}" LA_REAL="$LAREAL" \
        FM_CAP="$W/cap-$name" FM_SEEN="$W/seen-$name" FM_OUT="$W/out" FM_OFFSET="$W/offset" CR_CRITIC_ALERT_CMD="$W/alert.sh" \
        CRITICS_BASE_JSON="$W/reg-$regname.json" CRITICS_LOCAL_JSON="${OVERLAY:-$W/no-overlay.json}" \
        BRIDGE_ROOT="$W/bridge" HIMMEL_CONSOLE_NAME=pair-test ${envs[@]+"${envs[@]}"} \
        bash "${PANEL_USE:-$T/scripts/cr/critic-panel.sh}" ${pargs[@]+"${pargs[@]}"} <<< "$DIFF" > "$W/out-$name" 2> "$W/err-$name" )
    rc=$?
}
qj() {
    PH="$H" PB="$B" PRUN="${RUNID:-}" node -e '
      const H = process.env.PH, B = process.env.PB, RUN = process.env.PRUN;
      const r = require("fs").readFileSync(process.argv[1], "utf8").split("\n").filter(Boolean).map(JSON.parse);
      const pair = r.filter((o) => o.kind === "pair" && o.head === H).pop();
      const v = eval(process.argv[2]);
      console.log(typeof v === "string" ? v : JSON.stringify(v));' "$LEDGER" "$1" 2>&1
}
caplist() { awk -F '\t' '{print $1}' "$W/cap-$1" | tr '\n' ' '; }
capcount() { if [ -s "$W/cap-$1" ]; then awk -F '\t' -v s="$2" '$1 == s' "$W/cap-$1" | grep -c .; else echo 0; fi; }
ctx_for() {
    ( export CRITICS_BASE_JSON="$W/reg-$1.json" CRITICS_LOCAL_JSON="$W/no-overlay.json"
      bash -c '. "$1" && critics_config_resolve "$2"' _ "$T/scripts/lib/critics-config.sh" "$T/scripts/cr" > "$W/slot-$1.json"
      node "$T/scripts/cr/critic-pair.cjs" context --root "$R" --branch feat/x --head "$H" --slot-json "$W/slot-$1.json" --families "$2" \
          --origin https://github.com/yotamleo-org/himmel.git --anchor "$T" > "$W/ctx-$1.json" )
}
state_of() {
    CR_LEDGER="$LEDGER" node "$T/scripts/cr/critic-pair.cjs" state --context "$W/ctx-$1.json" --scope "pair blast base=$B scripts/hooks/guard.sh" \
        | node -e 'const j = JSON.parse(require("fs").readFileSync(0, "utf8")); process.stdout.write(j.state + (j.why ? ":" + j.why : ""))'
}
review_file() { printf '# %s First-Pass Review\n\n%s\n' "$1" "$2" > "$W/out/$1.txt"; }
first_of() { local f; for f in "$@"; do if [ -e "$f" ]; then printf '%s' "$f"; return 0; fi; done; return 0; }
count_of() { local f c=0; for f in "$@"; do [ ! -e "$f" ] || c=$((c + 1)); done; printf '%s' "$c"; }
sha_of() { sha256sum "$1" | awk '{print $1}'; }
CRIT40='## Critical Issues (1 found)
- [x-1]: lone crit about guard_check_fn missing null check [scripts/hooks/guard.sh:40]

## Important Issues (0 found)

## Suggestions (0 found)'
IMP60='## Critical Issues (0 found)

## Important Issues (1 found)
- [x-1]: imp about guard_check_fn off by one [scripts/hooks/guard.sh:60]

## Suggestions (0 found)'

cp "$HERE/critics.json" "$W/reg-shipped.json"
shipped() {
    local name="$1" shape="$2" author="$3"; shift 3
    new_repo "$shape"; stamp "$author"
    run "$name" shipped "$@"
}
pr() { qj '[(pair || {}).result, (pair || {}).reason || "", ((pair || {}).first || {}).slug || "", ((pair || {}).second || {}).slug || ""]'; }
shipped s1 docs claude-opus-5-5
check "QC6: a docs head keeps one reviewer and no pair row" "$(caplist s1)|$(qj 'pair === undefined')" "codex |true"
shipped s2 scope claude-opus-5-5
check "QC6: a guard head is reviewed by two families" "$(caplist s2)|$(pr)" 'codex gemini-api |["met","","codex","gemini-api"]'
shipped s3 scope claude-opus-5-5 FM_BEHAV=codex=quota5
check "QC7: codex out of quota: the record says degraded, never met" "$(pr)" '["degraded","members-failed","gemini-api",""]'
has "QC7: the run names the missing family" "$(cat "$W/err-s3")" "codex unavailable"
shipped s4 scope claude-opus-5-5 FM_BEHAV=codex=timeout
check "QC7: a codex timeout certifies nothing" "$(qj '[pair.result, pair.reason]')" '["incomplete","unfinished"]'
has "QC7: the timeout run says incomplete" "$(cat "$W/err-s4")" "k=2 pair incomplete"
shipped s5 scope gpt-6.2-sol "FM_BEHAV=gemini-api=longq"
check "QC8: an openai author with Gemini out: claude-pair reviews alone, recorded degraded" "$(pr)|$rc" '["degraded","members-failed","claude-pair",""]|0'
shipped s6 docs gpt-6.2-sol "FM_BEHAV=gemini-api=longq"
check "QC8: the same outage on a docs head still holds (exit 9)" "$rc|$(capcount s6 claude-pair)" "9|0"

new_repo docs; stamp claude-opus-5-5
run n1 both
check "QN1: on a single head one member runs" "$(caplist n1)" "codex "
has "QN1: the others are standby-skipped" "$(cat "$W/err-n1")" "gemini-api unavailable (not started) reason=standby-skipped"
check "QN1: no pair row is written" "$(qj 'pair === undefined')" "true"

sug_review='## Critical Issues (0 found)

## Important Issues (1 found)
- [x-1]: imp about guard_check_fn off by one [scripts/hooks/guard.sh:60]

## Suggestions (1 found)
- [x-2]: sug tidy the helper name [scripts/hooks/guard.sh:70]'
norm_led() { sed -E 's/"ts":"[^"]*",?//; s/"(duration_secs|hour_utc)":("[^"]*"|[0-9.]+),?//g; s/"lineage_id":"[0-9a-f]*"/"lineage_id":"-"/; s/"lineage_mac":"[0-9a-f]*"/"lineage_mac":"-"/' "$LEDGER" | sort; }
compare_base() {
    local name="$1" regname="$2" a b
    new_repo scope; stamp claude-opus-5-5; review_file codex "$sug_review"
    run "$name" "$regname"; a="$(cat "$W/out-$name")|$(sed 's/START pid=[0-9]*/START/' "$W/err-$name")|$(norm_led)|$rc"
    new_repo scope; stamp claude-opus-5-5; review_file codex "$sug_review"
    PANEL_USE="$W/basetree/scripts/cr/critic-panel.sh" run "${name}b" "$regname"; b="$(cat "$W/out-${name}b")|$(sed 's/START pid=[0-9]*/START/' "$W/err-${name}b")|$(norm_led)|$rc"
    CMP_A="$a"; CMP_B="$b"
}
if [ "$BASE_OK" = 1 ]; then
    compare_base n2 off
    check "QN2: with pair_scope absent, stdout, stderr and ledger rows equal C's base panel" "$CMP_A" "$CMP_B"
    has "QN2: the run really reviewed (findings on the ledger)" "$CMP_A" '"kind":"finding"'
    policy_off
    compare_base n3 both
    check "QN3: with CR_IMPL_FAMILY_SINCE unset, a guard-scope head runs as at base" "$CMP_A" "$CMP_B"
    policy_on
else
    echo "skip - QN2, QN3: origin/main holds no pre-pair panel to compare against"
fi

new_repo scope; stamp claude-opus-5-5
run n4 both
check "QN4: exit 0" "$rc" "0"
check "QN4: both members were called" "$(caplist n4)" "codex gemini-api "
check "QN4: both avail rows are ok" "$(qj 'r.filter((o) => o.kind === "avail" && o.head === H && o.status === "ok").map((o) => o.model).sort()')" '["codex","gemini-api"]'
check "QN4: the pair row is met" "$(qj '(pair || {}).result')" "met"
check "QN4: its families are openai and google" "$(qj '[pair.first.family, pair.second.family]')" '["openai","google"]'
ctx_for both anthropic
check "QN4: slot_sha256 is the recomputed one" "$(qj '(pair || {}).slot_sha256')" "$(node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).slot_sha256)' "$W/ctx-both.json")"
check "QN4: base is the fixture's merge base" "$(qj '(pair || {}).base === B')" "true"
check "QN4: diff_sha256 is the digest of the pinned diff" "$(qj '(pair || {}).diff_sha256')" "$(git -C "$R" diff --no-color --no-ext-diff --no-textconv --no-renames --full-index "$B" "$H" | sha256sum | awk '{print $1}')"
check "QN4: context_sha256 is the digest of the empty context" "$(qj '(pair || {}).context_sha256')" "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
check "QN4: scope and hit are the classifier's" "$(qj '[pair.scope, pair.hit]')" '["blast","scripts/hooks/guard.sh"]'

new_repo docs; stamp gpt-6.2-sol
run n5 cpairstd FM_BEHAV="gemini-api=quota5"
check "QN5: the claude-pair stub is never called" "$(capcount n5 claude-pair)" "0"
check "QN5: claude-pair has no avail row" "$(qj 'r.filter((o) => o.kind === "avail" && o.model === "claude-pair").length')" "0"
check "QN5: gemini-api was the only standby run" "$(caplist n5)" "gemini-api "

new_repo scope; stamp claude-opus-5-5
run n6 three "FM_BEHAV=gemini-api@gemini-4-neon=exhaust"
check "QN6: exit 0" "$rc" "0"
check "QN6: codex, gemini-api (twice, fallback) and grok-x ran" "$(caplist n6)" "codex gemini-api gemini-api grok-x "
check "QN6: gemini-api is queued not-accepted with the family" "$(qj 'r.filter((o) => o.kind === "avail" && o.model === "gemini-api" && o.head === H).pop().detail')" "excluded-family:openai"
check "QN6: the pair is codex and grok-x" "$(qj '[pair.result, pair.first.slug, pair.second.slug]')" '["met","codex","grok-x"]'

new_repo scope; stamp claude-opus-5-5
review_file codex "$CRIT40"
run n7 both "FM_VMODE=confirm" -- --context-file "$W/ctx.txt"
check "QN7: codex review stdin holds the earlier commit's hunk the round's delta lacks" "$(grep -c 'guard_step_3() { return 1; }' "$W"/seen-n7/stdin-codex-* | head -1)" "1"
check "QN7: the given delta lacks that hunk" "$(grep -c 'guard_step_3() { return 1; }' <<< "$DIFF")" "0"
check "QN7: the gemini-api review stdin holds it too" "$(grep -c 'guard_step_3() { return 1; }' "$W"/seen-n7/stdin-gemini-api-* | head -1)" "1"
check "QN7: every call gets the context bytes" "$(for f in "$W"/seen-n7/ctx-*; do cmp -s "$f" "$W/ctx.txt" && printf y; done 2>/dev/null)" "yyy"
vf="$(first_of "$W"/seen-n7/verify-gemini-api-*.json)"
check "QN7: the verifier file holds the line window of the head" "$(node -e 'const j = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); const f = j.findings[0]; process.stdout.write([f.excerpt_start, f.excerpt.split("\n").length, f.excerpt.includes("guard_step_40")].join(","))' "${vf:-/dev/null}" 2>&1)" "1,80,true"
check "QN7: the verifier call had no stdin diff" "$(count_of "$W"/seen-n7/stdin-gemini-api-*)" "1"
check "QN7: the pair row's verify entry holds the verify file digest" "$(qj '(pair || {}).verify[0].input_sha256')" "$(sha_of "${vf:-/dev/null}")"

new_repo scope; stamp claude-opus-5-5
review_file codex "$IMP60"
run n7b fbcodex "FM_BEHAV=codex@gpt-6.2-sol=exhaust" "FM_VMODE=confirm"
check "QN7: a fallback model also reviews the snapshot" "$(grep -c 'guard_step_3() { return 1; }' "$W"/seen-n7b/stdin-codex-* | awk -F: '{s += $NF} END {print s}')" "2"

new_repo scope; stamp claude-opus-5-5
review_file codex "$IMP60"
run n8 both "FM_VMODE=refute"
check "QN8: findings, avail, attempts, amends, then the pair row last" "$(qj '(() => { const k = r.map((o) => o.kind); const last = (x) => k.lastIndexOf(x), first = (x) => k.indexOf(x); return last("finding") < first("avail") && last("avail") < first("attempt") && last("attempt") < first("amend") && last("amend") < k.lastIndexOf("pair") && k.lastIndexOf("pair") === k.length - 1; })()')" "true"

failcase() {
    local label="$1" kind="$2"
    new_repo scope; stamp claude-opus-5-5; review_file codex "$CRIT40"
    run "n9$kind" both "LA_FAIL=$kind" "CRITIC_LEDGER_APPEND=$W/la-wrap.sh"
    check "QN9 ($label): exit 5" "$rc" "5"
    check "QN9 ($label): no pair row" "$(qj 'pair === undefined')" "true"
}
failcase "findings batch" finding
check "QN9 (findings batch): the avail rows land as record-failed" "$(qj 'r.filter((o) => o.kind === "avail" && o.reason === "record-failed").length > 0')" "true"
failcase "avail append" avail
failcase "attempt append" attempt
new_repo scope; stamp claude-opus-5-5; review_file codex "$CRIT40"
run n9p both "LA_FAIL=pair" "CRITIC_LEDGER_APPEND=$W/la-wrap.sh"
check "QN9 (pair append): exit 5" "$rc" "5"
check "QN9 (pair append): no pair row" "$(qj 'pair === undefined')" "true"

new_repo scope; stamp claude-opus-5-5
review_file codex "$IMP60"
run n10 both "FM_VMODE=refute"
RUNID="$(qj '(pair || {}).run')"
check "QN10: exactly one disproved amend" "$(qj 'r.filter((o) => o.kind === "amend" && o.set && o.set.verdict === "disproved").length')" "1"
check "QN10: it names the finding, head and run" "$(qj '(() => { const a = r.find((o) => o.kind === "amend"); return [a.finding_id, a.target_head === H, a.reason.includes("run=" + RUN)]; })()')" '["codex-1",true,true]'
check "QN10: it names the verifier, model, file, line and quote digest" "$(qj '(() => { const a = r.find((o) => o.kind === "amend"); return /gemini-api \(gemini-4-neon\): scripts\/hooks\/guard\.sh:60 sha256=[0-9a-f]{64}: /.test(a.reason); })()')" "true"
check "QN10: the amend is signed and survives the gate reader's filter" "$(PH="$H" node -e '
  const A = require(process.argv[1] + "/ledger-amend-auth.js");
  const rows = require("fs").readFileSync(process.argv[2], "utf8").split("\n").filter(Boolean).map(JSON.parse);
  const am = rows.find((o) => o.kind === "amend");
  process.stdout.write([typeof am.amend_mac === "string", A.filterRows(rows).some((o) => o.kind === "amend")].join(","));' "$T/scripts/cr" "$LEDGER")" "true,true"
check "QN10: the verify entry counts one refutation" "$(qj '[pair.verify[0].sent, pair.verify[0].refuted, pair.verify[0].kept, pair.verify[0].amend_failed]')" "[1,1,0,0]"

vcase() {
    local label="$1"; shift
    new_repo scope; stamp claude-opus-5-5; review_file codex "$IMP60"
    run "n11$label" both "$@"
    check "QN11 ($label): sent 1, refuted 0, kept 1" "$(qj '(pair || {verify: [{}]}).verify.map((v) => [v.sent, v.refuted, v.kept])')" "[[1,0,1]]"
    check "QN11 ($label): no amend row" "$(qj 'r.filter((o) => o.kind === "amend").length')" "0"
}
vcase confirm FM_VMODE=confirm
vcase noquote FM_VMODE=noquote
vcase generic FM_VMODE=generic
vcase dup FM_VMODE=dup
vcase timeout FM_VMODE=refute "FM_BEHAV=gemini-api:verify=timeout"
vcase deadline FM_VMODE=refute "FM_JUMP=gemini-api:gemini-4-neon"

new_repo scope; stamp claude-opus-5-5
review_file codex '## Critical Issues (2 found)
- [x-1]: lone crit about guard_check_fn missing null check [scripts/hooks/guard.sh:20]
- [x-2]: symbol crit about guard_check_fn [scripts/hooks/guard.sh#guard_step_9]

## Important Issues (1 found)
- [x-3]: agreed imp about guard_check_fn off by one [scripts/hooks/guard.sh:60]

## Suggestions (0 found)'
review_file gemini-api '## Critical Issues (0 found)

## Important Issues (1 found)
- [x-1]: agreed imp from the other side about guard_check_fn [scripts/hooks/guard.sh:62]

## Suggestions (0 found)'
run n12 both "FM_VMODE=confirm"
vf="$(first_of "$W"/seen-n12/verify-gemini-api-*.json)"
check "QN12: the verifier input holds the lone crit and nothing else" "$(node -e 'const j = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.stdout.write(j.findings.map((f) => f.line).join(","))' "${vf:-/dev/null}" 2>&1)" "20"
check "QN12: the symbol-cited crit keeps its ledger row with an empty verdict" "$(qj 'r.filter((o) => o.kind === "finding" && o.head === H && o.model === "codex" && o.verdict === "" && o.line === "").length')" "1"
check "QN12: the verify entry counts it as kept" "$(qj '[pair.verify[0].sent, pair.verify[0].kept]')" "[1,2]"
check "QN12: both agreed imps stay on the ledger" "$(qj 'r.filter((o) => o.kind === "finding" && o.head === H && o.severity === "imp" && o.verdict === "").length')" "2"

new_repo scope; stamp claude-opus-5-5
CR_LEDGER="$LEDGER" bash "$LAREAL" finding --branch feat/old --head "$(printf 'b%.0s' $(seq 1 40))" --model codex --id codex-9 --severity sug --file scripts/hooks/guard.sh --line 95 \
    --text "- [codex-9]: sug about the escape guard_check_fn helper [scripts/hooks/guard.sh:95]" >/dev/null 2>&1
CR_LEDGER="$LEDGER" bash "$LAREAL" amend --branch feat/old --head "$(printf 'b%.0s' $(seq 1 40))" --id codex-9 --set fu_class=escape --reason "escaped before" >/dev/null 2>&1
review_file codex '## Critical Issues (1 found)
- [x-1]: lone crit about guard_check_fn missing null check [scripts/hooks/guard.sh:20]

## Important Issues (1 found)
- [x-2]: agreed imp about guard_check_fn off by one [scripts/hooks/guard.sh:60]

## Suggestions (3 found)
- [x-3]: sug lone about the naming [scripts/hooks/guard.sh:70]
- [x-4]: sug agreed about the spacing [scripts/hooks/guard.sh:80]
- [x-5]: sug about the escape guard_check_fn helper [scripts/hooks/guard.sh:95]'
review_file gemini-api '## Critical Issues (0 found)

## Important Issues (1 found)
- [x-1]: agreed imp from the other side about guard_check_fn [scripts/hooks/guard.sh:62]

## Suggestions (1 found)
- [x-2]: sug agreed from the other side about the spacing [scripts/hooks/guard.sh:82]'
run n13 both "FM_VMODE=confirm"
SIDE="$R/.git/cr-advisory/feat/x.jsonl"
check "QN13: three suggestions are in the side file with id, run, key and head" "$(node -e '
  const rows = require("fs").readFileSync(process.argv[1], "utf8").split("\n").filter(Boolean).map(JSON.parse);
  process.stdout.write(rows.length + ":" + rows.every((o) => o.id && o.run && o.key && o.head && o.finding_id));' "$SIDE" 2>&1)" "3:true"
check "QN13: no ledger finding row for a withheld suggestion" "$(qj 'r.filter((o) => o.kind === "finding" && o.head === H && o.severity === "sug").map((o) => o.text.replace(/^- \[[^\]]*\]: /, "").slice(0, 24))')" '["sug about the escape gua"]'
check "QN13: the lone crit and the agreed imps have ledger rows with empty verdicts" "$(qj 'r.filter((o) => o.kind === "finding" && o.head === H && o.verdict === "" && o.severity !== "sug").map((o) => o.severity).sort()')" '["crit","imp","imp"]'
has "QN13: stdout prints the retained suggestion count" "$(cat "$W/out-n13")" "## Suggestions (1 found)"
has "QN13: stdout prints the withheld line" "$(cat "$W/out-n13")" "3 suggestions withheld until the review clears (advisory)"

new_repo scope; stamp claude-opus-5-5
printf 'x' > "$R/.git/cr-advisory"
review_file codex '## Critical Issues (0 found)

## Important Issues (0 found)

## Suggestions (1 found)
- [x-1]: sug lone about the naming [scripts/hooks/guard.sh:70]'
run n14 both
check "QN14: the withheld suggestion is a ledger finding" "$(qj 'r.filter((o) => o.kind === "finding" && o.severity === "sug").length')" "1"
has "QN14: stderr says the side file could not be written" "$(cat "$W/err-n14")" "advisory side file could not be written"
check "QN14: the pair row is still met" "$(qj '(pair || {}).result')" "met"

new_repo scope; stamp claude-opus-5-5
review_file codex '## Critical Issues (0 found)

## Important Issues (0 found)

## Suggestions (1 found)
- [x-1]: sug lone about the naming [scripts/hooks/guard.sh:70]'
run n15 nopair
check "QN15: degraded one-family, never incomplete config-error" "$(qj '[pair.result, pair.reason]')" '["degraded","one-family"]'
check "QN15: the suggestion goes to the ledger as at base" "$(qj 'r.filter((o) => o.kind === "finding" && o.severity === "sug").length')" "1"

qn16() {
    new_repo scope; stamp claude-opus-5-5
    run "n16$1" both "FM_BEHAV=gemini-api=$1"
    check "QN16 ($1): exit 0" "$rc" "0"
    check "QN16 ($1): $2" "$(qj '[pair.result, pair.reason]')" "$3"
}
qn16 longq "degraded members-failed naming the candidate" '["degraded","members-failed"]'
check "QN16 (longq): the candidate is listed" "$(qj '(pair.candidates || []).map((c) => c.slug + ":" + c.outcome)')" '["gemini-api:lasting"]'
qn16 timeout "incomplete" '["incomplete","unfinished"]'
has "QN16 (timeout): stderr says incomplete" "$(cat "$W/err-n16timeout")" "k=2 pair incomplete"
qn16 fail "incomplete" '["incomplete","unfinished"]'
qn16 skip "incomplete" '["incomplete","unfinished"]'

new_repo scope; stamp claude-opus-5-5
run n17a gempair "FM_BEHAV=codex=quota5 gemini-api=longq"
check "QN17: both lasting with the floor answering is degraded floor-only" "$(qj '[pair.result, pair.reason, pair.floor.slug]')" '["degraded","floor-only","claude"]'
check "QN17: both candidates are lasting" "$(qj 'pair.candidates.map((c) => c.slug + ":" + c.outcome)')" '["codex:lasting","gemini-api:lasting"]'
check "QN17: codex was dispatched once (its slot attempt carries the digest)" "$(capcount n17a codex)" "1"
check "QN17: codex's one error attempt carries the record digest" "$(qj 'r.filter((o) => o.kind === "attempt" && o.model === "codex" && o.status === "error" && o.dispatch).length')" "1"
new_repo scope; stamp claude-opus-5-5
run n17b gempair "FM_BEHAV=codex=quota5 gemini-api=timeout"
check "QN17: a timeout candidate is incomplete unfinished" "$(qj '[pair.result, pair.reason]')" '["incomplete","unfinished"]'
new_repo scope; stamp claude-opus-5-5
run n17c gempair "FM_BEHAV=codex=quota5"
check "QN17: gemini-api ok after the floor ran is degraded members-failed" "$(qj '[pair.result, pair.reason, pair.first.slug, pair.floor === undefined]')" '["degraded","members-failed","gemini-api",true]'
check "QN17: codex is listed lasting from its slot attempt, not dispatched twice" "$(qj 'pair.candidates.map((c) => c.slug + ":" + c.outcome)')" '["codex:lasting"]'
check "QN17: codex was called once" "$(capcount n17c codex)" "1"
new_repo scope; stamp gpt-6.2-sol
run n17d nopair "FM_BEHAV=gemini-api=longq"
check "QN17: an openai author gets no floor run" "$(capcount n17d claude)" "0"
check "QN17: it is incomplete none-accepted" "$(qj '[pair.result, pair.reason]')" '["incomplete","none-accepted"]'
check "QN17: exit 9 as at base" "$rc" "9"

new_repo scope; stamp claude-opus-5-5
run n18 other
check "QN18: the other-repo row is never called" "$(capcount n18 gemini-api)" "0"
check "QN18: the result is degraded one-family with no candidates" "$(qj '[pair.result, pair.reason, pair.candidates.length]')" '["degraded","one-family",0]'

anchor_case() {
    local label="$1"; shift
    new_repo docs; stamp claude-opus-5-5
    run "n19$label" both "$@"
    check "QN19 ($label): a docs-only head runs a second member" "$(caplist "n19$label")" "codex gemini-api "
    check "QN19 ($label): the pair row is incomplete no-base with scope refused" "$(qj '[pair.result, pair.reason, pair.scope, pair.base === undefined, pair.first === undefined, pair.diff_sha256 === undefined]')" '["incomplete","no-base","refused",true,true,true]'
    new_repo docs; stamp claude-opus-5-5
    run "n19${label}q" both "FM_BEHAV=gemini-api=longq" "$@"
    check "QN19 ($label): a quota-long candidate never degrades" "$(qj '[pair.result, pair.reason]')" '["incomplete","no-base"]'
}
anchor_case relative HIMMEL_REPO=relative/path
mkdir -p "$W/emptyanchor"
anchor_case missing "HIMMEL_REPO=$W/emptyanchor"
mkdir -p "$W/badanchor" && cp -R "$T/." "$W/badanchor/"
printf '#!/usr/bin/env bash\necho garbage\n' > "$W/badanchor/scripts/lib/pair-scope.sh"
anchor_case garbage "HIMMEL_REPO=$W/badanchor"
printf '#!/usr/bin/env bash\necho "single off"\necho "single off"\n' > "$W/badanchor/scripts/lib/pair-scope.sh"
anchor_case twolines "HIMMEL_REPO=$W/badanchor"
printf '#!/usr/bin/env bash\nexit 3\n' > "$W/badanchor/scripts/lib/pair-scope.sh"
anchor_case exit3 "HIMMEL_REPO=$W/badanchor"
cp -R "$T" "$W/tree2"
rm -f "$W/tree2/scripts/lib/pair-scope.sh"
PANEL_USE="$W/tree2/scripts/cr/critic-panel.sh" anchor_case nocopy
unset PANEL_USE
new_repo scope; stamp claude-opus-5-5
git -C "$R" checkout -q --orphan orphan
git -C "$R" rm -rfq --cached . >/dev/null 2>&1
printf 'orphan\n' > "$R/scripts/hooks/orphan.sh"
git -C "$R" add scripts/hooks/orphan.sh
git -C "$R" commit -q -m orphan
H="$(git -C "$R" rev-parse HEAD)"; DIFF="$(git -C "$R" show HEAD)"
CR_LEDGER="$LEDGER" bash "$LAREAL" lineage --branch orphan --kind-of model --family anthropic --model claude-opus-5-5 --source t3:fixture --actor launcher >/dev/null 2>&1
run n19o both
check "QN19: an orphan head writes incomplete no-base through the real writer" "$(qj '[pair.result, pair.reason, pair.scope, pair.base === undefined, pair.diff_sha256 === undefined]')" '["incomplete","no-base","refused",true,true]'

new_repo scope; stamp claude-opus-5-5
run n20 both
check "QN20: the gemini-api call reached the stub with the record and attempt 1" "$(awk -F '\t' '$1 == "gemini-api" {print $3}' "$W/cap-n20")" "1"
check "QN20: the record's keep_usd is the row's standby_reserve_usd and attempt 1 is the base model and budget" "$(node -e '
  const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
  process.stdout.write([r.keep_usd, r.attempts[0].model, r.attempts[0].max_budget_usd].join(","));' "$(first_of "$W"/seen-n20/disp-gemini-api-*.json)")" "25,gemini-4-neon,1"
new_repo scope; stamp claude-opus-5-5
run n20r both "FM_BEHAV=gemini-api=reserve"
check "QN20: the refusal is an error attempt with reason pair-reserve" "$(qj 'r.filter((o) => o.kind === "attempt" && o.model === "gemini-api").map((o) => o.status + ":" + o.reason)')" '["error:pair-reserve"]'
check "QN20: the avail row carries the same reason" "$(qj 'r.filter((o) => o.kind === "avail" && o.model === "gemini-api" && o.head === H).pop().reason')" "pair-reserve"
check "QN20: the run is incomplete unfinished" "$(qj '[pair.result, pair.reason]')" '["incomplete","unfinished"]'
check "QN20: paid_calls counts the refusal" "$(qj '(pair.paid_calls || {})["gemini-api"]')" '{"review":1,"verify":0,"refusals":1}'

new_repo scope; stamp claude-opus-5-5
review_file codex "$CRIT40"
run n21 both FM_MUTATE=codex -- --context-file "$W/ctx.txt"
check "QN21: the second member is never dispatched" "$(capcount n21 gemini-api)" "0"
check "QN21: the run is incomplete inputs-changed" "$(qj '[pair.result, pair.reason]')" '["incomplete","inputs-changed"]'
check "QN21: the record keeps the base and the original digests" "$(qj '[pair.base === B, pair.context_sha256]')" "[true,\"$(sha_of "$W/ctx.txt")\"]"

met_run1() {
    new_repo scope; stamp claude-opus-5-5
    run n23a "$1"
    RUN1="$(qj '(pair || {}).run')"
    ctx_for "$1" anthropic
}
met_run1 both
check "QN23: run 1 is met" "$(state_of both)" "met"
review_file codex "$CRIT40"
run n23b both "LA_FAIL=pair" "CRITIC_LEDGER_APPEND=$W/la-wrap.sh"
check "QN23: a failed pair append leaves run 1's row the latest" "$(qj '(pair || {}).run === "'"$RUN1"'"')" "true"
check "QN23: the state stays met" "$(state_of both)" "met"
check "QN23: run 2's new crit finding is on the ledger with an empty verdict" "$(qj 'r.filter((o) => o.kind === "finding" && o.severity === "crit" && o.verdict === "").length')" "1"
met_run1 both
review_file codex "$CRIT40"
run n23c both "LA_FAIL=finding" "CRITIC_LEDGER_APPEND=$W/la-wrap.sh"
check "QN23: a failed findings append leaves record-failed rows and an incomplete state" "$(qj 'r.filter((o) => o.kind === "avail" && o.reason === "record-failed").length > 0'):$(state_of both)" "true:incomplete:first-avail-not-ok"
met_run1 chain
run n23d chain "FM_BEHAV=gemini-api@gemini-4-neon=exhaust" "LA_FAIL=pair" "CRITIC_LEDGER_APPEND=$W/la-wrap.sh"
check "QN23: a fallback model answering with a failed pair append keeps state met on run 1's rows" "$(state_of chain)" "met"
check "QN23: run 2's attempt row with the new model carries run 2's id" "$(qj 'r.filter((o) => o.kind === "attempt" && o.model === "gemini-api" && o.responding_model === "gemini-4-flash").map((o) => o.run !== "'"$RUN1"'")')" "[true]"
met_run1 chain
run n23e chain "FM_BEHAV=gemini-api@gemini-4-neon=exhaust"
check "QN23: the latest pair row names the fallback model and state is met on run 2's rows" "$(qj '[pair.run !== "'"$RUN1"'", pair.second.responding_model]'):$(state_of chain)" '[true,"gemini-4-flash"]:met'

new_repo scope; stamp claude-opus-5-5
review_file codex '## Critical Issues (0 found)

## Important Issues (1 found)
- [x-1]: imp about the dash portability of guard_check_fn [scripts/hooks/guard.sh:60]

## Suggestions (0 found)'
run n24 both "FM_VMODE=refute"
check "QN24: the amend writer refuses it and the finding stays open" "$(qj 'r.filter((o) => o.kind === "amend").length'):$(qj 'r.filter((o) => o.kind === "finding" && o.severity === "imp" && o.verdict === "").length')" "0:1"
check "QN24: the verify entry has amend_failed 1" "$(qj '[pair.verify[0].refuted, pair.verify[0].amend_failed, pair.verify[0].kept]')" "[1,1,1]"

new_repo scope; stamp claude-opus-5-5
run n25a chain "FM_BEHAV=gemini-api@gemini-4-neon=exhaust" "FM_JUMP=gemini-api:gemini-4-neon"
check "QN25: a deadline stop leaves an error quota-5h and a stopped panel-deadline attempt" "$(qj 'r.filter((o) => o.kind === "attempt" && o.model === "gemini-api").map((o) => o.status + ":" + o.reason + ":" + (o.run === pair.run) + ":" + Boolean(o.dispatch))')" '["error:quota-5h:true:true","stopped:panel-deadline:true:true"]'
check "QN25: the avail row still reads fallback-chain exhausted" "$(qj 'r.filter((o) => o.kind === "avail" && o.model === "gemini-api" && o.head === H).pop().detail.startsWith("fallback-chain exhausted")')" "true"
check "QN25: the result is incomplete unfinished, never members-failed" "$(qj '[pair.result, pair.reason]')" '["incomplete","unfinished"]'
new_repo scope; stamp claude-opus-5-5
run n25b tight "FM_BEHAV=gemini-api@gemini-4-neon=exhaust gemini-api@gemini-4-flash=slow"
check "QN25: a budget stop leaves a stopped fallback-budget attempt" "$(qj 'r.filter((o) => o.kind === "attempt" && o.model === "gemini-api").map((o) => o.status + ":" + o.reason)')" '["error:quota-5h","timeout:timeout","stopped:fallback-budget"]'
check "QN25: the result is incomplete unfinished" "$(qj '[pair.result, pair.reason]')" '["incomplete","unfinished"]'
new_repo scope; stamp claude-opus-5-5
run n25e tight FM_TICK=1 "FM_BEHAV=gemini-api@gemini-4-neon=exhaust gemini-api@gemini-4-flash=slow"
check "QN25: a second passing before the first fallback does not skip it" "$(qj 'r.filter((o) => o.kind === "attempt" && o.model === "gemini-api").map((o) => o.status + ":" + o.reason)')" '["error:quota-5h","timeout:timeout","stopped:fallback-budget"]'
new_repo scope; stamp claude-opus-5-5
run n25c chain "FM_BEHAV=gemini-api@gemini-4-neon=quota5 gemini-api@gemini-4-flash=auth gemini-api@gemini-4-lite=longq"
check "QN25: three error attempts each carry their own reason" "$(qj 'r.filter((o) => o.kind === "attempt" && o.model === "gemini-api").map((o) => o.status + ":" + o.reason)')" '["error:quota-5h","error:auth","error:quota-long"]'
check "QN25: the result is degraded members-failed" "$(qj '[pair.result, pair.reason]')" '["degraded","members-failed"]'
new_repo scope; stamp claude-opus-5-5
run n25d chain "FM_BEHAV=gemini-api@gemini-4-neon=quota5 gemini-api@gemini-4-flash=http4 gemini-api@gemini-4-lite=http4"
check "QN25: quota-5h then http-4xx is incomplete unfinished" "$(qj '[pair.result, pair.reason]')" '["incomplete","unfinished"]'

new_repo scope; stamp gpt-6.2-sol
review_file claude-pair "$CRIT40"
run n26 cpairstd FM_VMODE=confirm
check "QN26: standby-only gemini-api seeds first and claude-pair answers in the loop" "$(qj '[pair.result, pair.first.slug, pair.second.slug]')" '["met","gemini-api","claude-pair"]'
check "QN26: the lazy dispatch of the verifier fails, so no verifier call is made" "$(awk -F '\t' '$4 == "verify"' "$W/cap-n26" | grep -c .)" "0"
check "QN26: the verify entry records sent 0 and no-dispatch" "$(qj '[pair.verify[0].sent, pair.verify[0].reason, pair.verify[0].kept]')" '[0,"no-dispatch",1]'
check "QN26: the finding stays on the ledger with an empty verdict" "$(qj 'r.filter((o) => o.kind === "finding" && o.severity === "crit" && o.verdict === "").length')" "1"

new_repo scope; stamp claude-opus-5-5
run n27a codexfb2 "FM_BEHAV=codex@gpt-6.2-sol=exhaust"
check "QN27: a codex fallback substituted to google is accepted and codex is not dispatched again" "$(qj '[pair.first.slug, pair.first.family, pair.second.slug]')" '["codex","google","grok-x"]'
check "QN27: gemini-api is never a candidate" "$(capcount n27a gemini-api)" "0"
new_repo scope; stamp gpt-6.2-sol
run n27b both2 "FM_BEHAV=gemini-api=longq"
check "QN27: with no slot member accepted the loop dispatches claude-pair" "$(qj '[pair.result, pair.reason, pair.first.slug]')" '["degraded","members-failed","claude-pair"]'
new_repo docs; stamp gpt-6.2-sol
run n27c both2 "FM_BEHAV=gemini-api=longq"
check "QN27: claude-pair is never dispatched on a single head" "$(capcount n27c claude-pair)" "0"

new_repo scope; stamp claude-opus-5-5
printf '{"panel":[{"slug":"local-x","model":"grok-4","provider":"test","tier":"paid","mode":"hard"}]}\n' > "$W/overlay-a.json"
OVERLAY="$W/overlay-a.json"
run n28a both "FM_BEHAV=codex=quota5 local-x=quota5"
check "QN28: the overlay-only row runs once, in the slot loop" "$(capcount n28a local-x)" "1"
check "QN28: it is never a pair candidate" "$(qj '(pair.candidates || []).map((c) => c.slug).indexOf("local-x")')" "-1"
check "QN28: the pair is formed from base rows" "$(qj '[pair.result, pair.first.slug]')" '["degraded","gemini-api"]'

new_repo docs; stamp gpt-6.2-sol
new_repo scope; stamp gpt-6.2-sol
printf '{"standby":[{"slug":"gemini-api","max_budget_usd":2}]}\n' > "$W/overlay-b.json"
OVERLAY="$W/overlay-b.json"
run n28b both "FM_BEHAV=gemini-api=longq"
check "QN28: an overlay-changed slot failure has no dispatch field" "$(qj 'r.filter((o) => o.kind === "attempt" && o.model === "gemini-api").map((o) => Boolean(o.dispatch))')" "[false,true]"
check "QN28: gemini-api is called again under the record" "$(capcount n28b gemini-api)" "2"
new_repo scope; stamp gpt-6.2-sol
run n28c both "FM_BEHAV=gemini-api=longq"
check "QN28: without the overlay the slot failure carries the digest and is not repeated" "$(qj 'r.filter((o) => o.kind === "attempt" && o.model === "gemini-api").map((o) => Boolean(o.dispatch))'):$(capcount n28c gemini-api)" "[true]:1"

new_repo scope; stamp gpt-6.2-sol
printf '{"panel":[{"slug":"local-x","model":"claude-sonnet-5-5","provider":"test","tier":"paid","mode":"hard"}]}\n' > "$W/overlay-c.json"
OVERLAY="$W/overlay-c.json"
review_file local-x "$CRIT40"
run n28d both2 FM_VMODE=confirm
check "QN28: an overlay-only slot member keeps its avail row and findings" "$(qj 'r.filter((o) => o.kind === "avail" && o.model === "local-x" && o.status === "ok").length'):$(qj 'r.filter((o) => o.kind === "finding" && o.model === "local-x").length')" "1:1"
check "QN28: the pair is met from two base slugs, neither local-x" "$(qj '[pair.result, pair.first.slug, pair.second.slug]')" '["met","gemini-api","claude-pair"]'
check "QN28: no verifier call goes to local-x" "$(awk -F '\t' '$1 == "local-x" && $4 == "verify"' "$W/cap-n28d" | grep -c .)" "0"

new_repo scope; stamp gpt-6.2-sol
printf '{"standby":[{"slug":"gemini-api","max_budget_usd":2}]}\n' > "$W/overlay-d.json"
OVERLAY="$W/overlay-d.json"
review_file claude-pair "$CRIT40"
run n28e both2 FM_VMODE=confirm
check "QN28: an overlay-changed base slug that answers in the slot loop is first" "$(qj '[pair.result, pair.first.slug, pair.second.slug]')" '["met","gemini-api","claude-pair"]'
check "QN28: its verifier call carries the base record" "$(node -e '
  const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
  process.stdout.write(String(r.attempts[0].max_budget_usd));' "$(first_of "$W"/seen-n28e/disp-gemini-api-*.json)")" "1"

new_repo scope; stamp gpt-6.2-sol
printf '{"panel":[{"slug":"coderabbit","mode":"hard"},{"slug":"adv-x","mode":"hard"}]}\n' > "$W/overlay-e.json"
OVERLAY="$W/overlay-e.json"
run n28f adv
check "QN28: a promoted advisory row answers but is neither first nor a candidate" "$(qj '(pair.candidates || []).map((c) => c.slug).indexOf("adv-x")'):$(qj 'pair.first.slug')" "-1:gemini-api"
check "QN28: it is never a second member either" "$(qj 'pair.second.slug')" "claude-pair"
OVERLAY=""

new_repo docs; stamp claude-opus-5-5
run n29a tight "FM_BEHAV=codex=fail gemini-api@gemini-4-neon=exhaust gemini-api@gemini-4-flash=slow"
has "QN29: the chain really stopped on its budget" "$(cat "$W/err-n29a")" "fallback-chain budget exhausted"
check "QN29: a single-head chain stop writes no stopped attempt row" "$(qj 'r.filter((o) => o.kind === "attempt" && o.status === "stopped").length')" "0"
check "QN29: the single-head chain stop reaches the same end as at base (no pair row)" "$(qj 'pair === undefined')" "true"

new_repo scope; stamp claude-opus-5-5
: > "$W/empty.txt"
run n29b both -- --context-file "$W/empty.txt"
check "QN29: an empty context file reaches no member by path" "$(awk -F '\t' '{print $6}' "$W/cap-n29b" | sort -u | tr '\n' ' ')" "noctx "
check "QN29: the empty context digest is recorded" "$(qj '(pair || {}).context_sha256')" "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
new_repo scope; stamp claude-opus-5-5
run n29c both -- --context-file "$W/nonexistent.txt"
check "QN29: an unreadable context file is refused at parse, before any dispatch" "$rc:$(capcount n29c codex)" "2:0"

mkdir -p "$W/cpfail" "$W/shafail"
REAL_CP="$(command -v cp)"
REAL_SHA="$(command -v sha256sum)"
cat > "$W/cpfail/cp" <<EOS
#!/usr/bin/env bash
case "\${*: -1}" in */input.context) echo partial > "\${*: -1}"; echo "cp: injected failure" >&2; exit 1 ;; esac
exec "$REAL_CP" "\$@"
EOS
cat > "$W/shafail/sha256sum" <<EOS
#!/usr/bin/env bash
case "\$*" in *input.context*) exit 1 ;; esac
exec "$REAL_SHA" "\$@"
EOS
cp "$W/shafail/sha256sum" "$W/shafail/shasum"
chmod +x "$W/cpfail/cp" "$W/shafail/sha256sum" "$W/shafail/shasum"

new_repo scope; stamp claude-opus-5-5
run n29d both "PATH=$W/cpfail:$W/bin:$PATH" -- --context-file "$W/ctx.txt"
has "QN29: the copy failure names its own cause" "$(cat "$W/err-n29d")" "the context file could not be copied"
check "QN29: a failed context copy leaves no snapshot path with any reviewer" "$(awk -F '\t' '{print $6}' "$W/cap-n29d" | sort -u | tr '\n' ' ')" "noctx "
check "QN29: a failed context copy is an incomplete config-error row with no digests" "$(qj '[pair.result, pair.reason, pair.diff_sha256 === undefined, pair.context_sha256 === undefined]')" '["incomplete","config-error",true,true]'

new_repo scope; stamp claude-opus-5-5
run n29e both "PATH=$W/shafail:$W/bin:$PATH" -- --context-file "$W/ctx.txt"
has "QN29: the digest failure names its own cause" "$(cat "$W/err-n29e")" "the review input digest could not be computed"
check "QN29: a failed digest is an incomplete config-error row with no digests" "$(qj '[pair.result, pair.reason, pair.diff_sha256 === undefined, pair.context_sha256 === undefined]')" '["incomplete","config-error",true,true]'

{ mkdir -p "$W/anchor" && cp -R "$T/." "$W/anchor/"; } || { echo "QN30: cannot copy anchor" >&2; exit 1; }
new_repo docs; stamp claude-opus-5-5
run n30a both HIMMEL_REPO="$W/anchor"
check "QN30: with a readable base registry the panel picks as before" "$rc|$(caplist n30a)" "0|codex "
printf 'critics_config_resolve() { return 1; }\n' >> "$W/anchor/scripts/lib/critics-config.sh"
new_repo docs; stamp claude-opus-5-5
run n30b both HIMMEL_REPO="$W/anchor"
check "QN30: with an unreadable base registry no reviewer runs" "$rc|$(caplist n30b)" "9|"
has "QN30: the stop names the registry" "$(cat "$W/err-n30b")" "reason=registry-unreadable"
has "QN30: the stop says what is wrong" "$(cat "$W/err-n30b")" "the base registry cannot be resolved"
reg badroles blast "$CODEX,$RABBIT" "$(gem_row yotamleo-org/himmel '"pair"')"
new_repo docs; stamp claude-opus-5-5
run n30c badroles
check "QN30: with a malformed roles field no reviewer runs" "$rc|$(caplist n30c)" "9|"
has "QN30: the stop names the malformed row" "$(cat "$W/err-n30c")" "roles of gemini-api must be a non-empty subset of standby, pair"
printf '{"standby":{}}\n' > "$W/bad-standby.json"
printf 'critics_config_resolve() { echo '\''{"files":{"base":"%s"}}'\''; }\n' "$W/bad-standby.json" >> "$W/anchor/scripts/lib/critics-config.sh"
new_repo docs; stamp claude-opus-5-5
run n30d both HIMMEL_REPO="$W/anchor"
check "QN30: with a malformed standby list no reviewer runs" "$rc|$(caplist n30d)" "9|"
has "QN30: the stop names the malformed list" "$(cat "$W/err-n30d")" "standby must be an array"

new_repo scope; stamp claude-opus-5-5
review_file codex "$CRIT40"
run n31a both "FM_VMODE=confirm" CR_REVIEW_ROUND=1
id31="$(qj 'r.filter((o) => o.kind === "finding" && o.head === H && o.model === "codex").pop().finding_id')"
CR_LEDGER="$LEDGER" bash "$LAREAL" amend --branch feat/x --head "$H" --id "$id31" --set verdict=agreed --reason 'checked: the check is missing' >/dev/null 2>&1 \
    || { echo "FAIL - QN31 fixture answer"; fails=$((fails + 1)); }
run n31b both "FM_VMODE=refute" CR_REVIEW_ROUND=1
check "QN31: the same round read again records cleanly" "$rc" "0"
check "QN31: an answered point is not sent to the verifier" "$(qj '(pair.verify || []).reduce((n, v) => n + v.sent, 0)')" "0"
check "QN31: the booked answer is not written over" "$(qj 'r.filter((o) => o.kind === "amend" && o.set && o.set.verdict).map((o) => o.set.verdict)')" '["agreed"]'

if [ "$fails" -gt 0 ]; then echo "$fails failure(s)"; exit 1; fi
echo "all rows passed"
