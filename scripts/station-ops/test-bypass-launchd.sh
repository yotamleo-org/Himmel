#!/usr/bin/env bash
# Tests for scripts/station-ops/bypass-launchd.sh, the go-code launch route for allowlisted HIMMEL_*_OK flags.
# Usage: bash scripts/station-ops/test-bypass-launchd.sh
# selector: tree-scan
# shellcheck disable=SC2119,SC2120 # t3_start and t3l_body take optional arguments
set -uo pipefail
unset HIMMEL_WORKER_SESSION_TABS

REPO_ROOT="$(git rev-parse --show-toplevel)"
# shellcheck source=scripts/lib/portable-timeout.sh
. "$REPO_ROOT/scripts/lib/portable-timeout.sh"
OPERATOR=4242
PASS=0
FAIL=0
pass() { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
fail() { printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        got: %s\n' "$2"; FAIL=$((FAIL+1)); }
assert_contains() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1" "$3" ;; esac; }
assert_absent() { case "$3" in *"$2"*) fail "$1" "$3" ;; *) pass "$1" ;; esac; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "$3"; fi; }

command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

scratch="$HOME/himmel_tmp"
mkdir -p "$scratch"
tmp="$(mktemp -d "$scratch/bypass-launchd-test.XXXXXX")" || { echo "FAIL: mktemp"; exit 1; }
tmp="$(CDPATH='' cd -- "$tmp" && pwd -P)" || { echo "FAIL: resolve tmp"; exit 1; }
export HIMMEL_ROUTE_LEDGER="$tmp/route-ledger.jsonl"
DPID=""
cleanup() { [ -n "$DPID" ] && kill "$DPID" 2>/dev/null; rm -rf "$tmp"; }
trap cleanup EXIT

cat > "$tmp/send" <<'STUB'
#!/usr/bin/env bash
printf '%s|%s\n' "$2" "${1%%$'\n'*}" >> "$BYPASSD_TEST_DIR/kinds"
[ "$2" != bypass-ask ] || printf '%s' "$1" > "$BYPASSD_TEST_DIR/ask"
printf '%s\n' "$1" >> "$BYPASSD_TEST_DIR/sent"
env | sort > "$BYPASSD_TEST_DIR/send.fullenv"
STUB
cat > "$tmp/launcher" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = --dry-run ]; then
    printf '%s\n' "$@" >> "$BYPASSD_TEST_DIR/dry.args"
    [ ! -s "$BYPASSD_TEST_DIR/dry.msg" ] || cat "$BYPASSD_TEST_DIR/dry.msg" >&2
    exit "$(cat "$BYPASSD_TEST_DIR/dry.rc" 2>/dev/null || echo 0)"
fi
env | grep -E '^([A-Za-z0-9_]*_OK|WORKER_SESSION_EFFORT|WORKER_SESSION_API_LANE|WORKER_SESSION_API_ACCOUNT|SKIP_FORCE_PUSH_GATE|IMPL_GUARD_DISABLE|SECURITY_REVIEW_NO_FETCH)=' | sort > "$BYPASSD_TEST_DIR/launch.env"
printf '%s\n' "$@" > "$BYPASSD_TEST_DIR/launch.args"
env | sort > "$BYPASSD_TEST_DIR/launch.fullenv"
ps -o sid= -p $$ 2>/dev/null | tr -d ' ' > "$BYPASSD_TEST_DIR/launch.sid"
echo $$ > "$BYPASSD_TEST_DIR/launch.pid"
printf '%s\n' "$*" >> "$BYPASSD_TEST_DIR/launches.log"
if [ -e "$BYPASSD_TEST_DIR/brake.blocks" ]; then
    case " $* " in *" --brake-off "*) ;; *) exit 11 ;; esac
fi
exit "${BYPASSD_TEST_RC:-0}"
STUB
chmod +x "$tmp/send" "$tmp/launcher"
UNTIL="$(date -u -d '+3 days' +%F 2>/dev/null || date -u -v+3d +%F)"

setup() {
    D="$tmp/$1"; B="$D/bucket"; Q="$B/bypass-queue"; DAEMON=""
    mkdir -p "$Q" "$D/bridge" "$D/run"
    BRIEF="$B/ACME-1-N1-sweep-pr1.md"
    printf -- '---\ndescription: "a stub sweep brief"\n---\n# brief\n' > "$BRIEF"
    printf '{"allowFrom": ["%s"]}\n' "$OPERATOR" > "$D/access.json"
    : > "$D/bridge/inbound.jsonl"
}
start() {
    env -u CLAUDECODE -u HIMMEL_BILLED_OK -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK -u BYPASSD_RENEW_WINDOW -u BYPASSD_LEASE BYPASSD_TEST_DIR="$D" \
        BYPASSD_SEND="$tmp/send" BYPASSD_LAUNCHER="$tmp/launcher" BYPASSD_POLL=0.1 BYPASSD_SETTLE=0.5 \
        BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" XDG_RUNTIME_DIR="$D/run" \
        "$@" bash "${DAEMON:-$SUT}" --bucket "$B" --until "$UNTIL" > "$D/daemon.out" 2>&1 &
    DPID=$!
}
stop() { touch "$Q/stop"; wait "$DPID" 2>/dev/null; DPID=""; }
wait_path() { local _; for _ in $(seq 100); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }
wait_for() { local _; for _ in $(seq 100); do grep -qF -- "$2" "$1" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
ask_code() {
    local n=$1; shift
    printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief "$@" recommend=go > "$Q/$n.req"
    wait_for "$D/sent" " → launch · no " || return 1
    sed -n 's/^go \([A-Z2-9]\{6\}\) → launch · no [A-Z2-9]\{6\} → refuse$/\1/p' "$D/sent" | tail -n 1
}
last_ask() { cat "$D/ask" 2>/dev/null; }
kind_seq() { cut -d'|' -f1 "$D/kinds" 2>/dev/null | tr '\n' ' ' | sed 's/ $//'; }
reply() { printf '{"from": %s, "chat_id": %s, "text": "%s", "forwarded": %s}\n' "$1" "$2" "$3" "${4:-false}" >> "$D/bridge/inbound.jsonl"; }

TIER_REL=scripts/station-ops/bypass-flag-tiers.tsv
REG_REL=scripts/himmelctl/lib/bypass-flags.json
DAEMON_REL=scripts/station-ops/bypass-launchd.sh
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@"; }
mk_repo() {
    mkdir -p "$1/scripts/station-ops" "$1/scripts/himmelctl/lib"
    mkdir -p "$1/scripts/lanes" "$1/scripts/models"
    cp "$REPO_ROOT/scripts/models/supported-models.json" "$1/scripts/models/supported-models.json"
    cp "$REPO_ROOT/scripts/lanes/routing-table.json" "$1/scripts/lanes/routing-table.json"
    if [ "${2:-}" = shared-helpers ]; then
        mkdir -p "$1/scripts/lib"
        ln -s "$REPO_ROOT"/scripts/lib/* "$1/scripts/lib/"
        rm "$1/scripts/lib/supported-models.cjs" "$1/scripts/lib/resolve-node.sh"
        cp "$REPO_ROOT/scripts/lib/supported-models.cjs" "$REPO_ROOT/scripts/lib/resolve-node.sh" "$1/scripts/lib/"
        ln -s "$REPO_ROOT/scripts/handover" "$1/scripts/handover"
    else
        mkdir -p "$1/scripts/lib"
        cp "$REPO_ROOT/scripts/lib/portable-timeout.sh" "$1/scripts/lib/portable-timeout.sh"
        cp -R "$REPO_ROOT/scripts/lib/shims" "$1/scripts/lib/shims"
        cp "$REPO_ROOT/scripts/lib/supported-models.cjs" "$REPO_ROOT/scripts/lib/resolve-node.sh" "$1/scripts/lib/"
    fi
    cp "$REPO_ROOT/$DAEMON_REL" "$1/$DAEMON_REL"
    cp "$REPO_ROOT/$REG_REL" "$1/$REG_REL"
    [ -f "$REPO_ROOT/$TIER_REL" ] && cp "$REPO_ROOT/$TIER_REL" "$1/$TIER_REL"
    g -C "$1" init -q && g -C "$1" add -A || return 1
    if [ "${2:-}" = shared-helpers ]; then
        g -C "$1" rm -r -q --cached scripts/lib && g -C "$1" add scripts/lib/supported-models.cjs scripts/lib/resolve-node.sh || return 1
    fi
    g -C "$1" commit -q -m seed
}
setup_repo() { setup "$1"; R="$D/repo"; mk_repo "$R"; DAEMON="$R/$DAEMON_REL"; }
mk_repo "$tmp/fixture" shared-helpers || exit 1
SUT="$tmp/fixture/$DAEMON_REL"
run_repo() {
    env -u CLAUDECODE BYPASSD_TEST_DIR="$D" BYPASSD_SEND="$tmp/send" BYPASSD_LAUNCHER="$tmp/launcher" BYPASSD_POLL=0.1 \
        BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" XDG_RUNTIME_DIR="$D/run" \
        timeout 5 bash "$DAEMON" --bucket "$B" --until "$UNTIL" 2>&1 # gnu-ok: portable-timeout.sh above supplies a timeout on macOS
}
start_line() { grep -m1 'start pid=' "$Q/daemon.log" 2>/dev/null; }
launch_env_after_go() {
    local code
    code=$(ask_code r "$@"); reply "$OPERATOR" "$OPERATOR" "go $code"
    wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
}
TIER_SWITCH_RE='([A-Z][A-Z0-9_]*_)?BYPASS(_[A-Z0-9_]+)?|[A-Z][A-Z0-9_]*(_OK|_DISABLE|_NO_FETCH|_OFF)|SKIP_[A-Z0-9_]+'
tier_unrowed() {
    local root=$1 tiers=$2 files="" d s out
    for d in scripts marketplace; do
        [ -d "$root/$d" ] || continue
        out=$(cd "$root" && find "$d" -type f \( -name '*.sh' -o -name '*.bash' -o \( -path '*/hooks/*' -not -name '*.*' \) \) \
            -not -name 'test-*' -not -name '*-test.sh' -not -name '*.test.*' \
            -not -path '*/test/*' -not -path '*/tests/*' -not -path '*/fixtures/*' -not -path '*/node_modules/*') || { printf 'find-failed\t%s\n' "$d"; return 0; }
        files+=$out$'\n'
    done
    [ -n "${files//$'\n'/}" ] || return 0
    # shellcheck disable=SC2016 # the awk program is literal text
    printf '%s' "$files" | grep -v '^$' | LC_ALL=C sort | tr '\n' '\0' | (cd "$root" && xargs -0 awk -v re="$TIER_SWITCH_RE" '
        function ident(c) { return c ~ /[A-Za-z0-9_]/ }
        function note(p, ch, i) { if (!ident(ch) && !(p in first)) first[p] = rel ":" i }
        function flush(   i, s, p, ch) {
            for (i = 1; i <= n; i++) {
                s = line[i]
                if (s ~ /^[ \t]*#/) continue
                while (match(s, "[$][{]?!?(" re ")")) {
                    p = substr(s, RSTART, RLENGTH); ch = substr(s, RSTART + RLENGTH, 1)
                    s = substr(s, RSTART + RLENGTH); sub(/^.*[^A-Za-z0-9_]/, "", p); note(p, ch, i)
                }
                s = line[i]
                while (match(s, "((^|[^A-Za-z0-9_])(\\[\\[?|test|!|\\(|-a|-o)|&&|\\|\\|)[ \t]+-v[ \t]+[\"\047]?(" re ")")) {
                    p = substr(s, RSTART, RLENGTH); ch = substr(s, RSTART + RLENGTH, 1)
                    s = substr(s, RSTART + RLENGTH); sub(/^.*[^A-Za-z0-9_]/, "", p); note(p, ch, i)
                }
                if (!indirect) continue
                s = line[i]
                while (match(s, "(^|[^A-Za-z0-9_])(" re ")")) {
                    p = substr(s, RSTART, RLENGTH); ch = substr(s, RSTART + RLENGTH, 1)
                    s = substr(s, RSTART + RLENGTH)
                    if (p !~ /^[A-Z]/) p = substr(p, 2)
                    note(p, ch, i)
                }
            }
        }
        FNR == 1 { flush(); n = 0; indirect = 0; rel = FILENAME }
        { line[++n] = $0; if ($0 !~ /^[ \t]*#/ && $0 ~ /[$][{]![A-Za-z_]/) indirect = 1 }
        END { flush(); for (p in first) printf "%s\t%s\n", p, first[p] }') \
        | LC_ALL=C sort -s -u -t$'\t' -k1,1 | while IFS=$'\t' read -r d s; do
            grep -qxF -- "$d" < <(grep -v '^#' "$tiers" | cut -f1) || printf '%s\t%s\n' "$d" "$s"
        done
}
tier_problems() {
    local tiers="$REPO_ROOT/$TIER_REL" reg ovr names n t s w extra seams out=""
    [ -f "$tiers" ] || { echo "no tier file"; return; }
    reg=$(jq -r '.flags[].name' "$REPO_ROOT/$REG_REL" | sort)
    ovr=$(sed -n '/^HIMMEL_OVERRIDE_ENV_OK_VARS="/,/"$/p;/^HIMMEL_OVERRIDE_ENV_MARKERS="/,/"$/p' "$REPO_ROOT/scripts/lib/override-env.sh" \
        | sed 's/^[A-Z_]*="//; s/"$//' | tr -s ' ' '\n' | grep -v '^$' | sort -u)
    names=$(grep -v '^#' "$tiers" | cut -f1 | sort)
    out+=$(comm -23 <(printf '%s\n%s\n' "$reg" "$ovr" | sort -u) <(printf '%s\n' "$names" | sort -u) | sed 's/^/no row: /')
    out+=$(printf '%s\n' "$names" | uniq -d | sed 's/^/two rows: /')
    while IFS=$'\t' read -r n t s w extra; do
        case "$t" in grant|decision|floor|none) ;; *) out+=" $n: tier '$t'" ;; esac
        [ -z "$extra" ] || out+=" $n: more than four columns"
        [ "$w" != "-" ] || [ "$t" = grant ] || out+=" $n: only a grant row has why -"
        case "$s" in
            registry) grep -qxF -- "$n" <<<"$reg" || out+=" $n: source registry but not in the registry" ;;
            eval) [ "$n" = HIMMEL_BILLED_OK ] || out+=" $n: source eval" ;;
            *) [ -f "$REPO_ROOT/${s%%:*}" ] || out+=" $n: source path ${s%%:*} does not exist"
               case "$t" in grant|decision) out+=" $n: a $t row needs source registry or eval" ;; esac ;;
        esac
    done < <(grep -v '^#' "$tiers")
    seams=$(jq -er '."scripts/lib/usage-preflight.sh".seam_env_vars[]' "$REPO_ROOT/scripts/chokepoints.json") && [ -n "$seams" ] \
        || out+=" chokepoints.json: no seam list for scripts/lib/usage-preflight.sh"
    while IFS= read -r n; do
        t=$(awk -F'\t' -v n="$n" '$1 == n { print $2; exit }' "$tiers")
        case "$t" in grant|decision) out+=" $n: a seam of usage-preflight.sh is $t, not floor or none" ;; esac
    done < <(printf '%s\n' "$seams" | grep -xF -f <(printf '%s\n' "$reg"))
    out+=$(tier_unrowed "$REPO_ROOT" "$tiers" | sed 's/^\([^	]*\)	\(.*\)$/ \1: read at \2 with no tier row/')
    printf '%s' "$out"
}

echo "== a billed request launches only on the operator's go code =="
setup billed-go
start
CODE=$(ask_code r flags=HIMMEL_BILLED_OK decision=921 effort=high)
assert_contains "the ask names the paid run and its decision" "DECISION 921 · PAID RUN" "$(last_ask)"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_contains "RED 9922: the go code launches with the billed flag set (GRANT log line)" \
    "GRANT ACME-1-N1-sweep-pr1 env=HIMMEL_BILLED_OK=1 WORKER_SESSION_EFFORT=high decision=921 go=$CODE" "$(cat "$Q/daemon.log")"
assert_eq "the launcher runs with exactly the granted flag and effort" \
    "HIMMEL_BILLED_OK=1"$'\n'"WORKER_SESSION_EFFORT=high" "$(cat "$D/launch.env" 2>/dev/null)"
assert_contains "the request records the grant: go code and decision" "go=$CODE" "$(cat "$Q/r.req.done" 2>/dev/null)"
assert_contains "the launcher gets the brief and model" "claude-sonnet-5-5" "$(cat "$D/launch.args" 2>/dev/null)"
stop

echo "== api_account= carries a named API account into the launch =="
setup api-account
start
CODE=$(ask_code r api_account=A)
assert_contains "the ask names the API lane and the account" "API account A" "$(last_ask)"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "api_account=A launches with the lane seam on and account A" \
    "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1"$'\n'"WORKER_SESSION_API_ACCOUNT=A"$'\n'"WORKER_SESSION_API_LANE=on" "$(cat "$D/launch.env" 2>/dev/null)"
assert_contains "the GRANT log line names the seam and the account" "WORKER_SESSION_API_LANE=on WORKER_SESSION_API_ACCOUNT=A" "$(cat "$Q/daemon.log")"
stop

echo "== no api_account= leaves the API lane seam out =="
setup api-account-absent
start WORKER_SESSION_API_LANE=on WORKER_SESSION_API_ACCOUNT=B
CODE=$(ask_code r flags=HIMMEL_HOOK_INTEGRITY_BYPASS_OK)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
if wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"; then pass "the omitted-account launch ran"; else fail "the omitted-account launch ran"; fi
if [ -e "$D/launch.env" ]; then pass "the omitted-account launch wrote its env record"; else fail "the omitted-account launch wrote its env record"; fi
assert_absent "without the field the launch carries no API lane seam" "WORKER_SESSION_API" "$(cat "$D/launch.env" 2>/dev/null)"
stop

echo "== a malformed api_account= is refused =="
setup api-account-bad
start
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief 'api_account=not-a-name' recommend=go > "$Q/r.req"
wait_for "$Q/daemon.log" "REFUSED malformed: api_account $Q/r.req"
assert_contains "a non-name api_account is refused and named" "REFUSED malformed: api_account $Q/r.req" "$(cat "$Q/daemon.log" 2>/dev/null)"
assert_absent "and launches nothing" "launched" "$([ -e "$D/launch.env" ] && echo launched)"
stop

echo "== a request with no go code launches nothing =="
setup no-go
start
CODE=$(ask_code r flags=HIMMEL_BILLED_OK decision=921)
reply 9999 9999 "go $CODE"
sleep 1
assert_eq "another sender's go launches nothing" "no-launch r.req.pending" \
    "$([ -e "$D/launch.env" ] && echo launched || echo no-launch) $(cd "$Q" && ls r.req.*)"
reply "$OPERATOR" "$OPERATOR" "go $CODE" true
sleep 1
assert_eq "the operator's forwarded go launches nothing" "no-launch r.req.pending" \
    "$([ -e "$D/launch.env" ] && echo launched || echo no-launch) $(cd "$Q" && ls r.req.*)"
reply "$OPERATOR" 9999 "go $CODE"
sleep 1
assert_eq "RED 9922: the operator's go from another chat launches nothing" "no-launch r.req.pending" \
    "$([ -e "$D/launch.env" ] && echo launched || echo no-launch) $(cd "$Q" && ls r.req.*)"
reply "$OPERATOR" "$OPERATOR" "no $CODE"
wait_for "$Q/daemon.log" "no ACME-1-N1-sweep-pr1"
assert_eq "the operator's no code launches nothing" "no-launch r.req.no" \
    "$([ -e "$D/launch.env" ] && echo launched || echo no-launch) $(cd "$Q" && ls r.req.*)"
assert_absent "no GRANT line without a go code" "GRANT" "$(cat "$Q/daemon.log")"
stop

echo "== the go-grants reply group takes the operator's go =="
GG=-5194193080
setup go-grants
mkdir -p "$D/himmel"
printf '{"telegram": {"chats": {"go-grants": {"id": %s, "state": "reply"}}}}\n' "$GG" > "$D/himmel/config.json"
printf '{"allowFrom": ["%s"], "groups": {"%s": {"mode": "reply", "allowFrom": ["%s"]}}}\n' "$OPERATOR" "$GG" "$OPERATOR" > "$D/access.json"
start HIMMEL_CONFIG_DIR="$D/himmel"
CODE=$(ask_code r)
reply 1087968824 "$GG" "go $CODE"
printf '{"from": %s, "chat_id": %s, "sender_chat": %s, "text": "go %s", "forwarded": false}\n' "$OPERATOR" "$GG" "$GG" "$CODE" >> "$D/bridge/inbound.jsonl"
reply "$OPERATOR" "$GG" "go $CODE" true
sleep 1
assert_eq "an anonymous admin's, a sent-as-chat or a forwarded go in go-grants launches nothing" "no-launch r.req.pending" \
    "$([ -e "$D/launch.env" ] && echo launched || echo no-launch) $(cd "$Q" && ls r.req.*)"
reply "$OPERATOR" "$GG" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_contains "the operator's typed go CODE in go-grants launches" "LAUNCHED ACME-1-N1-sweep-pr1" "$(cat "$Q/daemon.log")"
stop
setup go-grants-unlisted
mkdir -p "$D/himmel"
printf '{"telegram": {"chats": {"go-grants": {"id": %s, "state": "reply"}}}}\n' "$GG" > "$D/himmel/config.json"
start HIMMEL_CONFIG_DIR="$D/himmel"
CODE=$(ask_code r)
reply "$OPERATOR" "$GG" "go $CODE"
sleep 1
assert_eq "a go-grants chat not listed in access.json as a reply group launches nothing" "no-launch r.req.pending" \
    "$([ -e "$D/launch.env" ] && echo launched || echo no-launch) $(cd "$Q" && ls r.req.*)"
stop

echo "== refusals before any ask =="
setup refusals
start
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief flags=HIMMEL_BILLED_OK,NOT_A_HOOK_GUARD_OK recommend=go > "$Q/a.req"
wait_for "$Q/daemon.log" "REFUSED flag NOT_A_HOOK_GUARD_OK is not in bypass-flags.json"
assert_eq "an unlisted flag is refused" "a.req.refused" "$(cd "$Q" && ls a.req.* 2>/dev/null)"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief flags=HIMMEL_BILLED_OK recommend=go > "$Q/b.req"
wait_for "$Q/daemon.log" "REFUSED HIMMEL_BILLED_OK needs decision"
assert_eq "a billed request with no decision is refused" "b.req.refused" "$(cd "$Q" && ls b.req.* 2>/dev/null)"
printf '%s\n' "brief=/etc/passwd" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief recommend=go > "$Q/c.req"
wait_for "$Q/daemon.log" "REFUSED malformed: brief-path"
assert_eq "a brief outside the bucket is refused" "c.req.refused" "$(cd "$Q" && ls c.req.* 2>/dev/null)"
ln -s "$BRIEF" "$B/ACME-1-N2-link.md"
printf '%s\n' "brief=$B/ACME-1-N2-link.md" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief recommend=go > "$Q/d.req"
wait_for "$Q/daemon.log" "REFUSED malformed: brief-path $Q/d.req"
assert_eq "RED 9922: a symlinked brief inside the bucket is refused" "d.req.refused" "$(cd "$Q" && ls d.req.* 2>/dev/null)"
assert_absent "no refusal sends an ask" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
stop

echo "== current-style worker names are accepted, N-series stays accepted =="
for name in ACME-10310-F10310h-macos-hook-ports-2026-11-21 ACME-2-U2-slug-2026-11-21 ACME-1-N1-sweep-pr1 ACME-11073-TP1073b-bypass-launcher-2026-11-26 ACME-9929-N39929-slug-2026-11-26 ACME-10862-TP0862-slug-2026-11-26; do
    setup "name-$name"
    BRIEF="$B/$name.md"
    printf -- '---\ndescription: "a stub brief"\n---\n# brief\n' > "$BRIEF"
    start
    CODE=$(ask_code r)
    assert_contains "RED 10542: $name is asked to the operator" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
    assert_eq "$name: the request is pending, not refused" "r.req.pending" "$(cd "$Q" && ls r.req.* 2>/dev/null)"
    stop
done

echo "== every refusal names the failed field and no value =="
setup field-names
start
CH=HIMMEL-nextleg-2026-11-13A-roadmap-chief
for n in ACME-3-n3-slug ACME-1-tp1-x ACME-1-T-x ACME-3-NNN3-slug; do
    printf -- '---\n---\n' > "$B/$n.md"
done
ln -s "$BRIEF" "$B/ACME-1-N2-link.md"
refuse_row() {
    local n=$1 label=$2 want=$3; shift 3
    printf '%s\n' "$@" recommend=go > "$Q/$n.req"
    wait_for "$Q/daemon.log" "REFUSED $want $Q/$n.req"
    wait_for "$D/sent" "refused $n.req: $want"
    assert_eq "$label: the request is refused" "$n.req.refused" "$(cd "$Q" && ls "$n".req.* 2>/dev/null)"
    assert_contains "$label: the log names the field" "REFUSED $want $Q/$n.req" "$(cat "$Q/daemon.log" 2>/dev/null)"
    assert_contains "$label: the Telegram line names the field" "refused $n.req: $want" "$(cat "$D/sent" 2>/dev/null)"
    assert_contains "RED 10558 $label: the refusal is bypass-refusal" "bypass-refusal|bypass-launchd refused $n.req: $want" "$(cat "$D/kinds" 2>/dev/null)"
    assert_eq "RED 11047 $label: no refusal is sent as bypass-result" 0 "$(kind_seq | tr ' ' '\n' | grep -xc bypass-result || true)"
}
refuse_row m1 "a lowercase series" "malformed: brief-name" "brief=$B/ACME-3-n3-slug.md" model=claude-sonnet-5-5 "chief=$CH"
refuse_row m2 "a lowercase two-letter label" "malformed: brief-name" "brief=$B/ACME-1-tp1-x.md" model=claude-sonnet-5-5 "chief=$CH"
refuse_row m10 "a letter with no digits" "malformed: brief-name" "brief=$B/ACME-1-T-x.md" model=claude-sonnet-5-5 "chief=$CH"
refuse_row m11 "a three-letter label" "malformed: brief-name" "brief=$B/ACME-3-NNN3-slug.md" model=claude-sonnet-5-5 "chief=$CH"
refuse_row m3 "a bad model" "malformed: model" "brief=$BRIEF" model=claude-opus-4-1 "chief=$CH"
refuse_row m4 "a bad chief" "malformed: chief" "brief=$BRIEF" model=claude-sonnet-5-5 "chief=a b"
refuse_row m5 "a bad effort" "malformed: effort" "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" effort=ultra
refuse_row m6 "a bad api_account" "malformed: api_account" "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" api_account=not-a-name
refuse_row m7 "a brief outside the bucket" "malformed: brief-path, brief-name" "brief=/etc/passwd" model=claude-sonnet-5-5 "chief=$CH"
refuse_row m8 "a symlinked brief" "malformed: brief-path" "brief=$B/ACME-1-N2-link.md" model=claude-sonnet-5-5 "chief=$CH"
refuse_row m9 "a bad model and a bad effort" "malformed: model, effort" "brief=$BRIEF" model=claude-opus-4-1 "chief=$CH" effort=ultra
assert_absent "no refusal sends an ask" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
assert_absent "no reason carries a field value" "claude-opus-4-1" "$(cat "$D/sent" "$Q/daemon.log" 2>/dev/null)"
stop

echo "== nothing else sets the flag =="
setup inherited
start HIMMEL_BILLED_OK=1 WORKER_SESSION_EFFORT=xhigh SOME_GUARD_OK=1
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "RED 9922: no *_OK in the daemon's own environment reaches a launch, only the granted flag" \
    "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1" "$(cat "$D/launch.env" 2>/dev/null)"
stop

echo "== inner whitespace in a reply collapses to one space =="
for variant in two-spaces tab padded; do
    setup "ws-$variant"
    start
    CODE=$(ask_code r)
    case "$variant" in
        two-spaces) reply "$OPERATOR" "$OPERATOR" "go  $CODE" ;;
        tab) reply "$OPERATOR" "$OPERATOR" "go\\t$CODE" ;;
        padded) reply "$OPERATOR" "$OPERATOR" "  Go $CODE  " ;;
    esac
    wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
    tag="RED 10085"; [ "$variant" = padded ] && tag="control 10085"
    assert_eq "$tag: a go code typed with $variant launches" "r.req.done" "$(cd "$Q" && ls r.req.* 2>/dev/null)"
    stop
done
setup ws-negative
start
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go ${CODE}X"
reply "$OPERATOR" "$OPERATOR" "go$CODE"
sleep 1
assert_eq "a wrong code or a code with no separator launches nothing" "no-launch r.req.pending" \
    "$([ -e "$D/launch.env" ] && echo launched || echo no-launch) $(cd "$Q" && ls r.req.*)"
reply "$OPERATOR" "$OPERATOR" "no  $CODE"
wait_for "$Q/daemon.log" "no ACME-1-N1-sweep-pr1"
assert_eq "RED 10085: a no code typed with two spaces refuses like no CODE" "no-launch r.req.no" \
    "$([ -e "$D/launch.env" ] && echo launched || echo no-launch) $(cd "$Q" && ls r.req.*)"
stop

echo "== a brief edited after the ask is refused after the go =="
setup changed
start
CODE=$(ask_code r flags=HIMMEL_BILLED_OK decision=921)
printf 'more\n' >> "$BRIEF"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "REFUSED after go"
assert_eq "the changed brief launches nothing" "no-launch r.req.refused" \
    "$([ -e "$D/launch.env" ] && echo launched || echo no-launch) $(cd "$Q" && ls r.req.*)"
wait_for "$D/kinds" "refused after your go"
assert_contains "RED 10558: a refusal after the go is bypass-refusal" "bypass-refusal|bypass launch ACME-1-N1-sweep-pr1: refused after your go" "$(cat "$D/kinds" 2>/dev/null)"
assert_eq "RED 10558: a refusal after the go sends exactly the ask then bypass-refusal" "bypass-ask bypass-refusal" "$(kind_seq)"
stop

echo "== a launcher that fails is reported as failed =="
setup failed
start BYPASSD_TEST_RC=3
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCH-FAILED"
assert_contains "LAUNCH-FAILED names the launcher's rc" "LAUNCH-FAILED ACME-1-N1-sweep-pr1 rc=3" "$(cat "$Q/daemon.log")"
wait_for "$D/sent" "FAILED (rc 3)"
assert_contains "RED 10558: the ask goes out as bypass-ask" "bypass-ask|go " "$(cat "$D/kinds" 2>/dev/null)"
assert_contains "RED 10558: the failed launch goes out as bypass-failed" "bypass-failed|bypass launch ACME-1-N1-sweep-pr1: FAILED (rc 3)" "$(cat "$D/kinds" 2>/dev/null)"
assert_eq "RED 10558: a failed launch sends exactly the ask then bypass-failed" "bypass-ask bypass-failed" "$(kind_seq)"
stop

echo "== a go whose grant marker cannot be written launches nothing =="
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP - grant-write refusal row (root appends to a mode 444 file)"
else
setup grantfail
start
CODE=$(ask_code r)
chmod 444 "$Q/r.req.pending"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "GRANT-NOT-RECORDED"
assert_eq "RED 11031 CR: nothing is launched when the grant marker is not written" no "$([ -e "$D/launch.args" ] && echo yes || echo no)"
wait_for "$D/sent" "go was not recorded"
assert_contains "RED 11031 CR: the operator is told the go was not recorded and nothing ran" "go was not recorded" "$(cat "$D/sent" 2>/dev/null)"
assert_eq "RED 11031 CR: the request is marked failed" yes "$([ -e "$Q/r.req.failed" ] && echo yes || echo no)"
stop
fi

echo "== verdict lines go out as bypass-result =="
setup kinds-go
start
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
wait_for "$D/sent" "launched with"
assert_contains "RED 10558: launched is bypass-result" "bypass-result|bypass launch ACME-1-N1-sweep-pr1: launched with" "$(cat "$D/kinds" 2>/dev/null)"
assert_eq "RED 10558: a launch sends exactly the ask then bypass-result" "bypass-ask bypass-result" "$(kind_seq)"
stop
setup kinds-no
start
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "no $CODE"
wait_for "$D/sent" "no, nothing ran"
assert_contains "RED 10558: a no is bypass-result" "bypass-result|bypass launch ACME-1-N1-sweep-pr1: no, nothing ran." "$(cat "$D/kinds" 2>/dev/null)"
assert_eq "RED 10558: a no sends exactly the ask then bypass-result" "bypass-ask bypass-result" "$(kind_seq)"
stop

echo "== start refusals =="
setup start
out=$(CLAUDECODE=1 bash "$SUT" --bucket "$B" --until "$UNTIL" 2>&1); rc=$?
assert_eq "it refuses to start inside a Claude session" "2" "$rc"
assert_contains "the refusal says why" "inside a Claude session" "$out"
out=$(env -u CLAUDECODE TELEGRAM_ACCESS_PATH="$D/access.json" bash "$SUT" --bucket "$B" --until "$(date -u -d '+30 days' +%F 2>/dev/null || date -u -v+30d +%F)" 2>&1); rc=$?
assert_eq "an --until more than 7 days ahead is refused" "2 at most 7 days ahead" "$rc ${out##*and }"
printf '{"allowFrom": []}\n' > "$D/access.json"
out=$(env -u CLAUDECODE TELEGRAM_ACCESS_PATH="$D/access.json" bash "$SUT" --bucket "$B" --until "$UNTIL" 2>&1); rc=$?
assert_eq "no operator id in access.json refuses to start" "2" "$rc"
assert_absent "a refused start writes no log" "start pid" "$(cat "$Q/daemon.log" 2>/dev/null)"

echo "== 9973 R8: every flag name has exactly one tier row =="
assert_eq "R8 the tier file covers the registry and both override-env lists, and every row is well formed" "" "$(tier_problems)"

echo "== 13074: an unrowed switch read in any shell form or non-OK shape fails the tier scan =="
scan_fix() {
    local d="$tmp/scan-$1"; shift
    rm -rf "$d"; mkdir -p "$d/scripts/lib" "$d/marketplace/plugins/p/hooks"
    printf '# flag\ttier\tsource\twhy\nROWED_OK\tnone\tscripts/lib/a.sh:1\tan internal variable\n' > "$d/tiers.tsv"
    printf '%s\n' "$@" > "$d/scripts/lib/a.sh"
    printf '%s' "$d"
}
scan_names() { tier_unrowed "$1" "$1/tiers.tsv" | cut -f1 | tr '\n' ' ' | sed 's/ $//'; }
# shellcheck disable=SC2016 # each fixture line is literal shell text
{
    assert_eq "RED 13074: \$NAME_OK is found" "NEW_OK" "$(scan_names "$(scan_fix f1 'if [ "$NEW_OK" = 1 ]; then :; fi')")"
    assert_eq "RED 13074: \${NAME_OK} is found" "NEW_OK" "$(scan_names "$(scan_fix f2 'echo "${NEW_OK}"')")"
    assert_eq "RED 13074: \${NAME_OK:=x} is found" "NEW_OK" "$(scan_names "$(scan_fix f3 ': "${NEW_OK:=0}"')")"
    assert_eq "RED 13074: \${NAME_OK:+x} is found" "NEW_OK" "$(scan_names "$(scan_fix f4 'echo "${NEW_OK:+skip}"')")"
    assert_eq "RED 13074: \${NAME_OK:?x} is found" "NEW_OK" "$(scan_names "$(scan_fix f5 ': "${NEW_OK:?set it}"')")"
    assert_eq "RED 13074: [ -v NAME_OK ] is found" "NEW_OK" "$(scan_names "$(scan_fix f6 'if [ -v NEW_OK ]; then :; fi')")"
    assert_eq "RED 13074: [[ -v NAME_OK ]] is found" "NEW_OK" "$(scan_names "$(scan_fix f7 'if [[ -v NEW_OK ]]; then :; fi')")"
    assert_eq "RED 13074: \${!name} in a file that names a switch is found" "NEW_OFF" \
        "$(scan_names "$(scan_fix f8 'for v in NEW_OFF; do [ -n "${!v:-}" ] && echo on; done')")"
    assert_eq "RED 13074: a BYPASS name is found" "QUIET_NEW_BYPASS" "$(scan_names "$(scan_fix f9 'echo "${QUIET_NEW_BYPASS:-}"')")"
    assert_eq "RED 13074: a BYPASS_ prefixed name is found" "BYPASS_NEW_GUARD" "$(scan_names "$(scan_fix f21 'echo "${BYPASS_NEW_GUARD:-}"')")"
    assert_eq "RED 13074: a _BYPASS_ middle name is found" "NEW_BYPASS_GATE" "$(scan_names "$(scan_fix f22 'echo "${NEW_BYPASS_GATE:-}"')")"
    assert_eq "RED 13074: a bare BYPASS name is found" "BYPASS" "$(scan_names "$(scan_fix f23 'echo "${BYPASS:-}"')")"
    assert_eq "RED 13074: a SKIP_ name is found" "SKIP_NEW_GATE" "$(scan_names "$(scan_fix f10 '[ -z "$SKIP_NEW_GATE" ] || exit 0')")"
    assert_eq "RED 13074: a _DISABLE name is found" "NEW_GUARD_DISABLE" "$(scan_names "$(scan_fix f11 'echo "${NEW_GUARD_DISABLE:-}"')")"
    assert_eq "RED 13074: a _NO_FETCH name is found" "NEW_NO_FETCH" "$(scan_names "$(scan_fix f12 'echo "${NEW_NO_FETCH:-}"')")"
    assert_eq "RED 13074: an _OFF name is found" "NEW_FEATURE_OFF" "$(scan_names "$(scan_fix f13 'echo "${NEW_FEATURE_OFF:-}"')")"
    d=$(scan_fix g1 'echo "${ROWED_OK:-}"')
    assert_eq "RED 13074: a rowed name is not reported" "" "$(scan_names "$d")"
    d=$(scan_fix g2 '# a comment about $NEW_OK and ${NEW_OFF}' 'awk -v NEW_OK=1 "BEGIN{}"' 'echo "${NEW_OK_FILE:-}" "${MY_OKAY:-}" "${SKIPPED:-}"' 'grep -v NEW_OFF x')
    assert_eq "RED 13074: a comment, an awk -v, a longer name and a bare word are not reported" "" "$(scan_names "$d")"
    d=$(scan_fix g3 'echo "${NEW_OK:-}"'); mv "$d/scripts/lib/a.sh" "$d/scripts/lib/test-a.sh"
    assert_eq "RED 13074: a test script's read is not reported" "" "$(scan_names "$d")"
    d=$(scan_fix g4 'echo hi'); printf '%s\n' 'echo "${HOOK_NEW_OK:-}"' > "$d/marketplace/plugins/p/hooks/guard"
    assert_eq "RED 13074: an extensionless plugin hook is scanned" "HOOK_NEW_OK" "$(scan_names "$d")"
    assert_eq "RED 13074: the first read's path and line are reported" "NEW_OK	scripts/lib/a.sh:2" \
        "$(tier_unrowed "$(scan_fix f14 'echo hi' 'echo "${NEW_OK:-}"')" "$tmp/scan-f14/tiers.tsv")"
    assert_eq "RED 13074: a -v test inside a compound [[ ]] is found" "NEW_OFF" "$(scan_names "$(scan_fix f15 '[[ -n "$t" && -v NEW_OFF ]] && echo on')")"
    assert_eq "RED 13074: a second -v test after a longer-named first is found" "NEW_OFF" "$(scan_names "$(scan_fix f17 '[[ -v NEW_OFF && -v CACHE_OK_FILE ]] && echo on')")"
    assert_eq "RED 13074: a -v test after a longer-named first one is found" "NEW_OFF" "$(scan_names "$(scan_fix f19 '[[ -v CACHE_OK_FILE && -v NEW_OFF ]] && echo on')")"
    assert_eq "RED 13074: a -v test right after && is found" "NEW_OFF" "$(scan_names "$(scan_fix f20 '[[ $ready&& -v NEW_OFF ]] && echo on')")"
    assert_eq "RED 13074: a -v test after an array subscript is found" "NEW_OFF" "$(scan_names "$(scan_fix f18 '[[ -n ${config[mode]} && -v NEW_OFF ]] && echo on')")"
    assert_eq "RED 13074: a grep -v pattern inside a test is not reported" "" "$(scan_names "$(scan_fix g5 '[[ -n "$(grep -v SKIP_LEGACY "$settings")" ]] && echo on')")"
    assert_eq "RED 13074: a quoted -v name is found" "NEW_OFF" "$(scan_names "$(scan_fix f16 '[ -v "NEW_OFF" ] && echo on')")"
    assert_eq "RED 13074: a checkout path with a space is scanned" "NEW_OK" "$(scan_names "$(scan_fix 'sp ace' 'echo "${NEW_OK:-}"')")"
    assert_eq "RED 13074: a checkout under a tests directory is scanned" "NEW_OK" "$(scan_names "$(scan_fix x/tests/h2 'echo "${NEW_OK:-}"')")"
}
echo "== 13074: the real tree has no unrowed switch read =="
assert_eq "RED 13074: every switch the tree reads has a tier row" "" "$(tier_problems)"

echo "== 9973 R1: a registered guard flag launches with it set =="
setup_repo r1
start
launch_env_after_go flags=DESTRUCTIVE_OK
assert_eq "R1 line 3 of the ask names the flag" "flag DESTRUCTIVE_OK" "$(last_ask | sed -n 3p)"
assert_eq "R1 the launch holds DESTRUCTIVE_OK and no other flag" "DESTRUCTIVE_OK=1" "$(cat "$D/launch.env" 2>/dev/null)"
stop

echo "== 9973 R3: the ask and the log name every granted flag =="
setup_repo r3
start
launch_env_after_go flags=DESTRUCTIVE_OK,GIT_STASH_OK
assert_contains "R3 line 3 of the ask names the first flag" "flags DESTRUCTIVE_OK, " "$(last_ask | sed -n 3p)"
assert_contains "R3 line 3 of the ask names the second flag" ", GIT_STASH_OK" "$(last_ask | sed -n 3p)"
assert_contains "R3 the GRANT line names both" "env=DESTRUCTIVE_OK=1 GIT_STASH_OK=1" "$(grep GRANT "$Q/daemon.log" 2>/dev/null)"
assert_eq "R3 the launch holds exactly both" "DESTRUCTIVE_OK=1"$'\n'"GIT_STASH_OK=1" "$(cat "$D/launch.env" 2>/dev/null)"
stop

echo "== 9973 R2 R4 R5 R6 R7: refusals before any ask =="
setup_repo refuse
start
refusal() {
    local label=$1 n=$2 frag=$3; shift 3
    printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief "$@" recommend=go > "$Q/$n.req"
    wait_for "$Q/daemon.log" "REFUSED $frag"
    assert_contains "$label is refused with its reason" "REFUSED $frag" "$(cat "$Q/daemon.log" 2>/dev/null)"
    assert_eq "$label ends .refused" "$n.req.refused" "$(cd "$Q" && ls "$n".req.* 2>/dev/null)"
}
refusal "R2 an invented flag" r2 "flag NOT_A_HOOK_GUARD_OK is not in bypass-flags.json" flags=NOT_A_HOOK_GUARD_OK
refusal "R4 a floor flag" r4 "flag ROGUE_SCHEDULE_OK is floor" flags=ROGUE_SCHEDULE_OK
refusal "R4 the long-path switch is floor" r4b "flag UNEXPANDED_FILE_PATH_OK is floor" flags=UNEXPANDED_FILE_PATH_OK
refusal "R5 a decision flag with no decision" r5 "SKIP_SECURITY_REVIEW needs decision=" flags=SKIP_SECURITY_REVIEW
refusal "R6 a name that is not a switch" r6 "flag BWIMC_ENGINE is not a switch" flags=BWIMC_ENGINE
refusal "R7 six flags" r7 "more than 5 flags" flags=DESTRUCTIVE_OK,GIT_STASH_OK,AGENTS_MD_OK,BRANCH_NAME_OK,CHIEF_FG_OK,DOC_GUARD_OK
assert_absent "R2 R4 R5 R6 R7 no refusal sends an ask" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
stop

echo "== 9973 R5: a decision flag with a decision says so in the ask =="
setup_repo r5
start
CODE=$(ask_code r flags=SKIP_SECURITY_REVIEW decision=948)
assert_contains "R5 the ask carries the operator decision" "DECISION 948" "$(last_ask)"
stop

echo "== 9973 R9: no inherited hatch reaches a launch =="
setup_repo r9
start SKIP_FORCE_PUSH_GATE=1 IMPL_GUARD_DISABLE=1 GH_ADMIN_MERGE_OK=1 SECURITY_REVIEW_NO_FETCH=1
launch_env_after_go
assert_eq "R9 the default launch holds only its own flag" "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1" "$(cat "$D/launch.env" 2>/dev/null)"
stop

echo "== 9973 R10: a dirty trust input refuses start =="
setup_repo r10
dirty() {
    local label=$1 rel=$2 staged=$3
    printf '\n# edit\n' >> "$R/$rel"
    [ "$staged" = yes ] && g -C "$R" add "$rel"
    out=$(run_repo); rc=$?
    assert_eq "R10 $label: start is refused with exit 2" "2" "$rc"
    assert_contains "R10 $label: the refusal says uncommitted changes" "uncommitted changes" "$out"
    assert_absent "R10 $label: no start line is logged" "start pid" "$(cat "$Q/daemon.log" 2>/dev/null)"
    g -C "$R" reset -q --hard
}
dirty "the tier file" "$TIER_REL" no
dirty "the registry" "$REG_REL" no
dirty "the daemon" "$DAEMON_REL" no
dirty "a staged tier file" "$TIER_REL" yes

echo "== 9973 R11: the daemon reads HEAD =="
setup_repo r11
start
wait_for "$Q/daemon.log" "start pid="
assert_contains "R11 the start line names the tier file blob at HEAD" "tiers=$(g -C "$R" rev-parse "HEAD:$TIER_REL" | cut -c1-12) " "$(start_line)"
assert_contains "R11 the start line names the registry blob at HEAD" "registry=$(g -C "$R" rev-parse "HEAD:$REG_REL" | cut -c1-12) " "$(start_line)"
stop

echo "== 9973 R12: an inherited git location is ignored =="
setup_repo r12
mk_repo "$D/other"
printf '# other\n' >> "$D/other/$TIER_REL"; g -C "$D/other" commit -q -am other
start GIT_DIR="$D/other/.git"
wait_for "$Q/daemon.log" "start pid="
assert_contains "R12 the start line holds this repo's tier blob, not the other's" "tiers=$(g -C "$R" rev-parse "HEAD:$TIER_REL" | cut -c1-12) " "$(start_line)"
stop

echo "== 9973 R13: a replace ref cannot forge the tier file the daemon reads =="
setup_repo r13
awk -F'\t' -v OFS='\t' '$1 == "ROGUE_SCHEDULE_OK" { $2 = "grant"; $4 = "-" } 1' "$R/$TIER_REL" > "$D/forged.tsv"
g -C "$R" replace "$(g -C "$R" rev-parse "HEAD:$TIER_REL")" "$(g -C "$R" hash-object -w "$D/forged.tsv")"
assert_contains "R13 control: an ordinary git read sees the forged tier file" $'ROGUE_SCHEDULE_OK\tgrant' "$(g -C "$R" show "HEAD:$TIER_REL")"
start
refusal "R13 a floor flag under a forged tier blob" r13 "flag ROGUE_SCHEDULE_OK is floor" flags=ROGUE_SCHEDULE_OK
assert_absent "R13 no ask is sent" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
stop

echo "== 9973 R14: a configured fsmonitor does not run inside the daemon =="
setup_repo r14
printf '#!/bin/sh\n: > "%s/fsm.ran"\nexit 0\n' "$D" > "$D/fsm.sh"; chmod +x "$D/fsm.sh"
g -C "$R" config core.fsmonitor "$D/fsm.sh"
g -C "$R" diff --quiet HEAD
assert_eq "R14 control: an ordinary git diff runs the fsmonitor command" "ran" "$([ -e "$D/fsm.ran" ] && echo ran || echo no)"
rm -f "$D/fsm.ran"
start
wait_for "$Q/daemon.log" "start pid="
assert_eq "R14 the fsmonitor command never ran" "no" "$([ -e "$D/fsm.ran" ] && echo ran || echo no)"
stop

CH=HIMMEL-nextleg-2026-11-13A-roadmap-chief
blob() { g -C "$R" rev-parse "HEAD:$1" | cut -c1-12; }
commit_tiers() { printf '# %s\n' "$1" >> "$R/$TIER_REL"; g -C "$R" commit -q -am "$1"; }
n_lines() { [ -e "$2" ] || { echo 0; return; }; grep -cF -- "$1" "$2" 2>/dev/null || true; }
has_hold() { [ -e "$Q/.hold" ] && echo yes || echo no; }

echo "== DoD 1, 2: a stale daemon holds a request only the new code accepts, and tells =="
setup_repo stale
start
wait_for "$Q/daemon.log" "start pid="
self_a=$(blob "$DAEMON_REL")
assert_contains "RED 10717: the start line names the daemon's own blob" "self=$self_a " "$(start_line)"
sed -i.bak 's/-\[A-Z\]{1,2}\[0-9\]+\[a-z\]?-/-[A-Z]{1,3}[0-9]+[a-z]?-/' "$R/$DAEMON_REL"; rm -f "$R/$DAEMON_REL.bak"
assert_contains "control: commit B widens the brief-name pattern" '-[A-Z]{1,3}[0-9]+[a-z]?-' "$(cat "$R/$DAEMON_REL")"
g -C "$R" commit -q -am "B widens brief names"
self_b=$(blob "$DAEMON_REL")
NN="$B/ACME-3-NNN3-slug.md"
printf -- '---\ndescription: "a three-letter series brief"\n---\n' > "$NN"
printf '%s\n' "brief=$NN" model=claude-sonnet-5-5 "chief=$CH" recommend=go > "$Q/r.req"
wait_for "$Q/daemon.log" "STALE hold"
wait_for "$D/sent" "bypass request r.req waits"
sleep 1
assert_absent "RED 10717 DoD1: the stale daemon refuses nothing" "REFUSED" "$(cat "$Q/daemon.log")"
assert_absent "10717 guard, also true before the change: the stale daemon asks nothing" "ASK " "$(cat "$Q/daemon.log")"
assert_eq "RED 10717 DoD1: the request is still queued" "r.req" "$(cd "$Q" && ls r.req* 2>/dev/null)"
assert_eq "RED 10717 DoD1: one STALE hold line over many passes" "1" "$(n_lines 'STALE hold' "$Q/daemon.log")"
assert_contains "RED 10717 DoD1: the hold names the changed file" "(bypass-launchd.sh changed)" "$(grep 'STALE hold' "$Q/daemon.log")"
assert_eq "RED 10717 DoD1: the hold writes .hold" "yes" "$(has_hold)"
CAUSE_CARD="bypass-failed|bypass-launchd runs older code than its checkout (bypass-launchd.sh changed). It reads no request until you restart it: touch $Q/stop, wait for \`stop file\` in daemon.log, remove stop, start it again."
assert_eq "RED 10717 DoD2: one card names the cause and the restart steps" "1" "$(n_lines "$CAUSE_CARD" "$D/kinds")"
assert_eq "RED 10717 DoD2: one card names the held request" "1" "$(n_lines 'bypass-failed|bypass request r.req waits: the daemon needs a restart' "$D/kinds")"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" recommend=go > "$Q/s.req"
wait_for "$D/sent" "bypass request s.req waits"
sleep 1
assert_eq "RED 10717 DoD2: a request queued during the hold gets one card" "1" "$(n_lines 'bypass-failed|bypass request s.req waits: the daemon needs a restart' "$D/kinds")"
assert_eq "RED 10717 DoD2: no card repeats across passes" "1 1" \
    "$(n_lines "$CAUSE_CARD" "$D/kinds") $(n_lines 'bypass request r.req waits' "$D/kinds")"
out=$(CLAUDECODE=1 bash "$DAEMON" --check --bucket "$B" 2>&1)
assert_contains "RED 10717 DoD4: --check reports the holding daemon" \
    "daemon: live pid=$(readlink "$Q/.lock.pid"), holding (bypass-launchd.sh changed)" "$out"
stop; rm -f "$Q/stop"
start
for _ in $(seq 100); do [ "$(grep -c 'start pid=' "$Q/daemon.log")" -ge 2 ] && break; sleep 0.1; done
assert_contains "RED 10717 DoD1: the restarted daemon's start line carries B's self=" "self=$self_b " "$(grep 'start pid=' "$Q/daemon.log" | sed -n 2p)"
wait_for "$Q/daemon.log" "ASK ACME-3-NNN3-slug"
assert_contains "RED 10717 DoD1: after the restart the held request is asked" "ASK ACME-3-NNN3-slug" "$(cat "$Q/daemon.log")"
assert_eq "10717 guard, also true before the change: the restart removes .hold" "no" "$(has_hold)"
stop

echo "== DoD 1: a tier-file change holds with its own cause =="
setup_repo stale-tiers
start
wait_for "$Q/daemon.log" "start pid="
commit_tiers "B changes the tiers"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" recommend=go > "$Q/r.req"
wait_for "$Q/daemon.log" "STALE hold"
sleep 0.5
assert_contains "RED 10717 DoD1: a tier change holds, naming the tier file" "(bypass-flag-tiers.tsv changed)" "$(grep 'STALE hold' "$Q/daemon.log")"
assert_absent "RED 10717 DoD1: nothing is asked on old tiers" "ASK " "$(cat "$Q/daemon.log")"
assert_eq "RED 10717 DoD1: the request stays queued" "r.req" "$(cd "$Q" && ls r.req* 2>/dev/null)"
stop

echo "== G6: the hold latches until a restart =="
setup_repo stale-latch
start
wait_for "$Q/daemon.log" "start pid="
tiers_a=$(blob "$TIER_REL")
commit_tiers "B changes the tiers"
wait_for "$Q/daemon.log" "STALE hold"
g -C "$R" checkout -q HEAD~1 -- "$TIER_REL"; g -C "$R" commit -q -m "C restores A's tiers"
assert_eq "control: commit C restores A's tier blob" "$tiers_a" "$(blob "$TIER_REL")"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" recommend=go > "$Q/r.req"
sleep 1
assert_absent "RED 10717 G6: after A's ids return nothing is asked" "ASK " "$(cat "$Q/daemon.log")"
assert_eq "RED 10717 G6: the request stays queued" "r.req" "$(cd "$Q" && ls r.req* 2>/dev/null)"
assert_eq "RED 10717 G6: .hold stays" "yes" "$(has_hold)"
assert_eq "RED 10717 G6: still one STALE hold line" "1" "$(n_lines 'STALE hold' "$Q/daemon.log")"
stop

echo "== DoD 3: a change during the wait does not launch on old rules =="
setup_repo stale-go
start
CODE=$(ask_code r)
commit_tiers "B changes the tiers during the wait"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "STALE after go"
wait_for "$D/sent" "bypass request r.req waits"
assert_eq "RED 10717 DoD3: the stub launcher never runs" "no" "$([ -e "$D/launch.args" ] && echo yes || echo no)"
assert_contains "RED 10717 DoD3: the log says the go was not used" "STALE after go $(basename "$BRIEF" .md): go not used, re-queued" "$(cat "$Q/daemon.log")"
assert_eq "RED 10717 DoD3: one bypass-refusal card says the go was not used" "1" "$(n_lines "bypass-refusal|bypass launch $(basename "$BRIEF" .md): your go was not used" "$D/kinds")"
assert_eq "RED 10717 DoD3: the request is queued again" "r.req" "$(cd "$Q" && ls r.req* 2>/dev/null)"
assert_eq "RED 10717 DoD3: the daemon then holds" "yes" "$(has_hold)"
assert_absent "RED 10717 DoD3: no GRANT line" "GRANT" "$(cat "$Q/daemon.log")"
stop

echo "== DoD 1: a change during one ask holds the next request of the same pass =="
setup_repo stale-pass
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" recommend=go > "$Q/a.req"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" recommend=go > "$Q/b.req"
start
wait_for "$D/sent" " → launch · no "
CODE=$(sed -n 's/^go \([A-Z2-9]\{6\}\) → launch.*/\1/p' "$D/sent" | tail -n 1)
commit_tiers "B changes the tiers during the first ask"
reply "$OPERATOR" "$OPERATOR" "no $CODE"
wait_for "$Q/daemon.log" "STALE hold"
sleep 0.5
assert_eq "RED 10717 DoD1: only the first request of the pass is asked" "1" "$(n_lines 'ASK ' "$Q/daemon.log")"
assert_absent "RED 10717 DoD1: the second request is not refused" "REFUSED" "$(cat "$Q/daemon.log")"
assert_eq "RED 10717 DoD1: the second request stays queued" "b.req" "$(cd "$Q" && ls b.req* 2>/dev/null)"
assert_contains "RED 10717 DoD1: the hold names the tier file" "(bypass-flag-tiers.tsv changed)" "$(grep 'STALE hold' "$Q/daemon.log")"
stop

echo "== DoD 1: a checkout that lost a loaded file holds, failing closed =="
setup_repo stale-gone
start
wait_for "$Q/daemon.log" "start pid="
g -C "$R" rm -q "$REG_REL"; g -C "$R" commit -q -m "B deletes the flag registry"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" recommend=go > "$Q/r.req"
wait_for "$Q/daemon.log" "STALE hold"
sleep 0.5
assert_contains "RED 10717 DoD1: an unreadable file holds with cannot read HEAD" "(cannot read HEAD)" "$(grep 'STALE hold' "$Q/daemon.log")"
assert_absent "RED 10717 DoD1: nothing is asked when a file cannot be read" "ASK " "$(cat "$Q/daemon.log")"
assert_eq "RED 10717 DoD1: the request stays queued when a file cannot be read" "r.req" "$(cd "$Q" && ls r.req* 2>/dev/null)"
stop

echo "== 13205: --check takes every listed Claude haiku, sonnet and opus id, nothing else =="
setup_repo models
model_check() {
    printf '%s\n' "brief=$BRIEF" "model=$1" "chief=$CH" recommend=go > "$D/m.req"
    env -u CLAUDECODE bash "$DAEMON" --check --bucket "$B" --request "$D/m.req" 2>&1 | head -n 1
}
for m in claude-sonnet-5-6 claude-opus-5-6 claude-haiku-5-5 claude-sonnet-5-5 claude-opus-5-5; do
    assert_eq "13205: $m is accepted" "accepted" "$(model_check "$m")"
done
for m in claude-sonnet-9-9 claude-fable-5-2 gpt-6.3-astra ""; do
    assert_eq "13205: model '$m' is refused" "refused: malformed: model" "$(model_check "$m")"
done
jq '.models |= map(select(.id != "claude-sonnet-5-6"))' "$REPO_ROOT/scripts/models/supported-models.json" > "$R/scripts/models/supported-models.json"
assert_eq "13205: an uncommitted list edit changes nothing, the list is read at HEAD" "accepted" "$(model_check claude-sonnet-5-6)"
jq '.models |= [{family: "sonnet"}] + .' "$REPO_ROOT/scripts/models/supported-models.json" > "$R/scripts/models/supported-models.json"
g -C "$R" commit -q -am noid
assert_eq "13205: a list the shared reader calls malformed refuses every model" "refused: malformed: model" "$(model_check claude-sonnet-5-6)"
g -C "$R" rm -q -f scripts/models/supported-models.json && g -C "$R" commit -q -m nolist
assert_eq "13205: no list at HEAD refuses every model" "refused: malformed: model" "$(model_check claude-sonnet-5-6)"
start
wait_for "$D/daemon.out" "no model list"; assert_eq "RED 13205: a start with no model list says so" 0 $?
stop

echo "== 13205: an uncommitted node resolver is refused before it runs =="
setup_repo dirty-node
printf '\n: > "%s"\n' "$D/ran" >> "$R/scripts/lib/resolve-node.sh"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-6 "chief=$CH" recommend=go > "$D/m.req"
out=$(env -u CLAUDECODE bash "$DAEMON" --check --bucket "$B" --request "$D/m.req" 2>&1); rc=$?
assert_eq "13205: the dirty resolver stops the daemon" 2 "$rc"
assert_contains "13205: the dirty resolver is named" "scripts/lib/resolve-node.sh has uncommitted changes" "$out"
assert_eq "RED 13205: the dirty resolver never ran" no "$([ -e "$D/ran" ] && echo yes || echo no)"

echo "== DoD 4: --check and blocks= =="
setup_repo check
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" recommend=go > "$D/ok.req"
printf '%s\n' "brief=$BRIEF" model=claude-opus-4-1 "chief=$CH" recommend=go > "$D/bad.req"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" "blocks=#5700 #5699" recommend=go > "$D/blocks.req"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" "blocks=5700" recommend=go > "$D/badblocks.req"
out=$(env -u CLAUDECODE bash "$DAEMON" --check --bucket "$B" --request "$D/ok.req" 2>&1); rc=$?
assert_eq "RED 10717 DoD4: --check on a valid request exits 0" "0" "$rc"
assert_contains "RED 10717 DoD4: --check prints accepted" "accepted" "$out"
assert_contains "RED 10717 DoD4: with no daemon, daemon: none" "daemon: none" "$out"
out=$(env -u CLAUDECODE bash "$DAEMON" --check --bucket "$B" --request "$D/bad.req" 2>&1); rc=$?
assert_eq "RED 10717 DoD4: a bad model exits 1" "1" "$rc"
assert_contains "RED 10717 DoD4: a bad model is refused by name" "refused: malformed: model" "$out"
out=$(env -u CLAUDECODE bash "$DAEMON" --check --bucket "$B" --request "$D/blocks.req" 2>&1); rc=$?
assert_eq "RED 10717 DoD4: blocks=#5700 #5699 is accepted" "0 accepted" "$rc $(head -n 1 <<<"$out")"
out=$(env -u CLAUDECODE bash "$DAEMON" --check --bucket "$B" --request "$D/badblocks.req" 2>&1); rc=$?
assert_eq "RED 10717 DoD4: blocks=5700 is refused malformed: blocks" "1 refused: malformed: blocks" "$rc $(head -n 1 <<<"$out")"
out=$(CLAUDECODE=1 bash "$DAEMON" --check --bucket "$B" --request "$D/ok.req" 2>&1); rc=$?
assert_eq "RED 10717 DoD4: --check runs under CLAUDECODE=1" "0 accepted" "$rc $(head -n 1 <<<"$out")"
assert_eq "10717 guard, also true before the change: --check under CLAUDECODE=1 takes no lock, logs nothing and sends nothing" "none" \
    "$( { [ -e "$Q/.lock.pid" ] || [ -L "$Q/.lock.pid" ]; } && echo lock; [ -e "$Q/daemon.log" ] && echo log; [ -e "$D/sent" ] && echo sent; [ -e "$Q/.hold" ] && echo hold; echo none)"
assert_absent "10717 guard, also true before the change: --check leaves no daemon running" "bypass-launchd.sh --bucket $B" "$(ps -eo args= 2>/dev/null)"
printf '\n# dirty\n' >> "$R/$TIER_REL"
out=$(env -u CLAUDECODE bash "$DAEMON" --check --bucket "$B" --request "$D/ok.req" 2>&1); rc=$?
assert_eq "10717 guard, also true before the change: a dirty tier file fails the start check, exit 2" "2" "$rc"
g -C "$R" reset -q --hard
start
wait_for "$Q/daemon.log" "start pid="
out=$(env -u CLAUDECODE bash "$DAEMON" --check --bucket "$B" 2>&1)
assert_contains "RED 10717 DoD4: with the daemon running, daemon: live pid=<p>" "daemon: live pid=$(readlink "$Q/.lock.pid")" "$out"
assert_absent "10717 guard, also true before the change: a fresh daemon is not holding" "holding" "$out"
cp "$D/badblocks.req" "$Q/m.req"
wait_for "$Q/daemon.log" "REFUSED malformed: blocks $Q/m.req"
assert_contains "RED 10717 DoD4: the daemon refuses blocks=5700" "REFUSED malformed: blocks $Q/m.req" "$(cat "$Q/daemon.log")"
CODE=$(ask_code r "blocks=#5700 #5699")
assert_contains "RED 10717 DoD4: the ask names the blocked PRs" "Blocks PRs: #5700 #5699" "$(cat "$D/sent" 2>/dev/null)"
stop

start_clean() {
    env -i HOME="$HOME" PATH="$PATH" TMPDIR="$tmp" BYPASSD_TEST_DIR="$D" \
        BYPASSD_SEND="$tmp/send" BYPASSD_LAUNCHER="$tmp/launcher" BYPASSD_POLL=0.1 BYPASSD_SETTLE=0.5 \
        BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" XDG_RUNTIME_DIR="$D/run" \
        bash "$SUT" --bucket "$B" --until "$UNTIL" > "$D/daemon.out" 2>&1 &
    DPID=$!
}
wait_count() { local _ n; for _ in $(seq 100); do n="$(grep -cF -- "$2" "$1" 2>/dev/null)"; [ "${n:-0}" -ge "$3" ] && return 0; sleep 0.1; done; return 1; }
nth_code() { sed -n 's/^go \([A-Z2-9]\{6\}\) → launch · no [A-Z2-9]\{6\} → refuse$/\1/p' "$D/sent" | sed -n "${1}p"; }
file_req() { printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CH" "$@" recommend=go > "$Q/$REQ_NAME.req"; }

echo "== BB1 BB2 BB3 BB7: brake=off lifts the hourly brake for exactly one launch =="
setup brake-one
start_clean
touch "$D/brake.blocks"
REQ_NAME=r file_req brake=off
wait_count "$D/sent" " → launch · no " 1
CODE=$(nth_code 1)
assert_contains "RED BB1: the ask's tags line names the lift" "HOURLY BRAKE OFF (this launch only)" "$(last_ask)"
assert_contains "RED BB1: the dry-run before the ask gets --brake-off" "--brake-off" "$(cat "$D/dry.args" 2>/dev/null)"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "RED BB2: the brake=off launch past a blocking brake ends done" "r.req.done" "$(cd "$Q" && ls r.req.* 2>/dev/null)"
assert_contains "RED BB2: the GRANT line names brake=off" "GRANT ACME-1-N1-sweep-pr1 env=HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 decision=none go=$CODE brake=off" "$(cat "$Q/daemon.log")"
assert_contains "RED BB2: the LAUNCHED line names the one-launch lift" "LAUNCHED ACME-1-N1-sweep-pr1 (hourly brake off for this launch)" "$(cat "$Q/daemon.log")"
assert_absent "RED BB2: no LAUNCH-FAILED rc=11" "LAUNCH-FAILED" "$(cat "$Q/daemon.log")"
wait_for "$D/sent" "launched with"
assert_contains "RED BB2: the result card names the lift" "hourly brake off for this launch (approved by your go code)" "$(cat "$D/sent" 2>/dev/null)"
assert_absent "BB7 (regression guard): the launch environment holds no CADENCE_USAGE_BURST_CAP" "CADENCE_USAGE_BURST_CAP" "$(cat "$D/launch.fullenv" 2>/dev/null)"
assert_absent "BB7 (regression guard): the launch environment holds no HEADED_ARM_BRAKE_OFF" "HEADED_ARM_BRAKE_OFF" "$(cat "$D/launch.fullenv" 2>/dev/null)"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
sleep 1
assert_eq "BB3: the same go code sent again launches nothing" "1" "$(grep -c . "$D/launches.log" 2>/dev/null)"
REQ_NAME=r2 file_req brake=off
wait_count "$D/sent" " → launch · no " 2
CODE2=$(nth_code 2)
assert_eq "BB3: a re-filed copy is asked with a different code" "differs" "$([ -n "$CODE2" ] && [ "$CODE2" != "$CODE" ] && echo differs || echo "same:$CODE2")"
reply "$OPERATOR" "$OPERATOR" "no $CODE2"
wait_for "$Q/daemon.log" "no ACME-1-N1-sweep-pr1"
assert_eq "BB3: no <new code> ends the re-filed copy .no" "r2.req.no" "$(cd "$Q" && ls r2.req.* 2>/dev/null)"
rm -f "$D/brake.blocks"
REQ_NAME=r3 file_req
wait_count "$D/sent" " → launch · no " 3
reply "$OPERATOR" "$OPERATOR" "go $(nth_code 3)"
wait_count "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1" 2
assert_absent "BB3: a request without brake= launches without --brake-off" "--brake-off" "$(cat "$D/launch.args" 2>/dev/null)"
assert_eq "RED BB3: over the whole row, exactly one launch carried --brake-off" "1" "$(grep -c -- '--brake-off' "$D/launches.log" 2>/dev/null)"
stop

echo "== BB5: a brake value other than off is refused before any ask =="
setup brake-bad
start_clean
for v in on 0 100 OFF; do
    REQ_NAME="b$v" file_req "brake=$v"
    wait_for "$Q/daemon.log" "REFUSED malformed: brake $Q/b$v.req"
    assert_contains "RED BB5: brake=$v is refused malformed: brake" "REFUSED malformed: brake $Q/b$v.req" "$(cat "$Q/daemon.log" 2>/dev/null)"
done
assert_absent "RED BB5: no bad brake value is asked" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
stop

echo "== BB6 (regression guard): brake=off written after the ask lifts nothing =="
setup brake-late
start_clean
REQ_NAME=r file_req
wait_count "$D/sent" " → launch · no " 1
printf 'brake=off\n' >> "$Q/r.req.pending"
reply "$OPERATOR" "$OPERATOR" "go $(nth_code 1)"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_contains "BB6 (regression guard): the unheld go launches" "LAUNCHED ACME-1-N1-sweep-pr1" "$(cat "$Q/daemon.log")"
assert_absent "BB6 (regression guard): the unheld go launches without --brake-off" "--brake-off" "$(cat "$D/launches.log" 2>/dev/null)"
stop
setup brake-late-held
start_clean
REQ_NAME=r file_req
wait_count "$D/sent" " → launch · no " 1
echo 10 > "$D/dry.rc"; echo "fleet cap 18/18" > "$D/dry.msg"
reply "$OPERATOR" "$OPERATOR" "go $(nth_code 1)"
wait_for "$Q/daemon.log" "REFUSED-PREFLIGHT after go ACME-1-N1-sweep-pr1"
sleep 1
rm -f "$D/dry.rc" "$D/dry.msg"
printf 'brake=off\n' >> "$Q/r.req.pending"
wait_for "$Q/daemon.log" "REFUSED after go ACME-1-N1-sweep-pr1 (the request changed"
assert_contains "BB6 (regression guard): a held go is refused once brake=off is written" "REFUSED after go ACME-1-N1-sweep-pr1 (the request changed since the ask)" "$(cat "$Q/daemon.log")"
assert_absent "BB6 (regression guard): nothing launched on the edited held request" "launched" "$([ -e "$D/launches.log" ] && echo launched)"
stop

echo "== BB8: the route doc names the brake field and its one-launch limit =="
ROUTE_DOC="$REPO_ROOT/docs/internals/bypass-launch-route.md"
assert_contains "RED BB8: the route doc names brake=off" "brake=off" "$(cat "$ROUTE_DOC")"
assert_contains "RED BB8: the route doc says one launch" "one launch" "$(tr '\n' ' ' < "$ROUTE_DOC")"
assert_contains "RED BB8: the route doc says the dry-run runs no usage preflight" "the dry-run runs no usage preflight" "$(tr '\n' ' ' < "$ROUTE_DOC" | tr -s ' ')"
assert_contains "RED BB8: the route doc says a direct launcher run with FLEET_CAP_OK gets exit 96" "a direct launcher run with it gets exit 96" "$(tr '\n' ' ' < "$ROUTE_DOC" | tr -s ' ')"

echo "== BB9: FLEET_CAP_OK is floor, with or without brake=off =="
setup brake-fleetcap
start_clean
REQ_NAME=f1 file_req flags=FLEET_CAP_OK decision=1
wait_for "$Q/daemon.log" "REFUSED flag FLEET_CAP_OK is floor: launch it from your own shell $Q/f1.req"
assert_contains "RED BB9: FLEET_CAP_OK decision=1 is refused as floor" "REFUSED flag FLEET_CAP_OK is floor: launch it from your own shell $Q/f1.req" "$(cat "$Q/daemon.log" 2>/dev/null)"
REQ_NAME=f2 file_req flags=FLEET_CAP_OK decision=1 brake=off
wait_for "$Q/daemon.log" "REFUSED flag FLEET_CAP_OK is floor: launch it from your own shell $Q/f2.req"
assert_contains "RED BB9: FLEET_CAP_OK beside brake=off is refused as floor" "REFUSED flag FLEET_CAP_OK is floor: launch it from your own shell $Q/f2.req" "$(cat "$Q/daemon.log" 2>/dev/null)"
assert_absent "RED BB9: neither FLEET_CAP_OK request is asked" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
stop
floor_para=$(tr '\n' ' ' < "$ROUTE_DOC" | sed -n 's/.*\*\*Floor, never granted by a go code\*\*\(.*\)\*\*Decision, needs.*/\1/p')
decision_para=$(tr '\n' ' ' < "$ROUTE_DOC" | sed -n 's/.*\*\*Decision, needs .decision=.:\*\*\(.*\)\*\*None, refused.*/\1/p')
assert_contains "RED BB9: the route doc lists FLEET_CAP_OK under floor" "FLEET_CAP_OK" "$floor_para"
assert_absent "RED BB9: the route doc no longer lists FLEET_CAP_OK under decision" "FLEET_CAP_OK" "$decision_para"

echo "== BB10: no seam of the bank preflight is grantable by a go =="
assert_absent "RED BB10: tier_problems reports no grant or decision seam of usage-preflight.sh" "a seam of usage-preflight.sh" "$(tier_problems)"

echo "== URAND1: go-code generation never reads an endless stdin =="
gen_dir="$tmp/gen-tr"; mkdir -p "$gen_dir"
cat > "$gen_dir/tr" <<'STUB'
#!/bin/bash
/usr/bin/tr "$@" 2>/dev/null
cat >/dev/null
STUB
chmod +x "$gen_dir/tr"
# shellcheck disable=SC2016 # the pattern is literal text
gen_line=$(grep -F 'code=$(' "$REPO_ROOT/scripts/station-ops/bypass-launchd.sh" | grep -F /dev/urandom | head -n 1)
gen_out=$(PATH="$gen_dir:$PATH" GEN_LINE="$gen_line" timeout 8 /bin/bash -c "trap '' PIPE; eval \"\$GEN_LINE\"; printf '%s' \"\$code\"" 2>/dev/null) # gnu-ok: portable-timeout.sh above supplies a timeout on macOS
assert_eq "URAND1: go-code generation under ignored SIGPIPE finishes with 6 chars of [A-Z2-9]" ok "$(grep -qE '^[A-Z2-9]{6}$' <<<"$gen_out" && echo ok || echo "got '$gen_out'")"

echo "== 10860: under the unit the daemon restarts itself onto changed code, between requests only =="
mkdir -p "$tmp/srbin"
cat > "$tmp/srbin/mainpid" <<'STUB'
#!/usr/bin/env bash
found=0; p=$PPID
while [ "${p:-0}" -gt 1 ]; do
    case "$(ps -p "$p" -o args= 2>/dev/null)" in *"$BYPASSD_TEST_DAEMON"*) found=$p ;; esac
    p=$(ps -p "$p" -o ppid= 2>/dev/null | tr -d ' ')
done
echo "$found"
STUB
cat > "$tmp/srbin/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$*" in *MainPID*) "$(dirname "$0")/mainpid" ;; esac
STUB
cat > "$tmp/srbin/launchctl" <<'STUB'
#!/usr/bin/env bash
case "$*" in print*) echo "	pid = $("$(dirname "$0")/mainpid")" ;; esac
STUB
cat > "$tmp/srbin/dscl" <<'STUB'
#!/usr/bin/env bash
echo "NFSHomeDirectory: $STUB_HOME"
STUB
cat > "$tmp/srbin/getent" <<'STUB'
#!/usr/bin/env bash
echo "t:x:1:1::$STUB_HOME:/bin/bash"
STUB
cat > "$tmp/srbin/systemd-notify" <<'STUB'
#!/usr/bin/env bash
[ "$1" != --ready ] || [ ! -e "$STUB_Q/.restarting" ] || : > "$STUB_Q/ready-while-restarting"
STUB
chmod +x "$tmp/srbin/"*
SR_FILES=("$DAEMON_REL" "$TIER_REL" "$REG_REL" scripts/hooks/t3-maintainer-lib.sh scripts/lib/load-dotenv.sh scripts/lib/himmel-secrets
    scripts/lib/test-run-guard scripts/lib/himmel-tmp.sh scripts/lib/portable-timeout.sh
    scripts/lib/supported-models.cjs scripts/lib/resolve-node.sh scripts/models/supported-models.json)
sr_repo() {
    local f
    setup_repo "$1"; mkdir -p "$D/home" "$R/scripts/hooks"; touch "$D/sent" "$D/kinds"
    for f in "${SR_FILES[@]}"; do cp "$REPO_ROOT/$f" "$R/$f"; done
    g -C "$R" add -A; g -C "$R" commit -q -m watched
}
sr_start() {
    rm -f "$Q/.loaded"
    env -u CLAUDECODE -u NOTIFY_SOCKET -u INVOCATION_ID -u XPC_SERVICE_NAME BYPASSD_SERVICE=1 BYPASSD_CHILD_PASS=BYPASSD_TEST_DIR BYPASSD_TEST_DIR="$D" \
        BYPASSD_TEST_DAEMON="$DAEMON" STUB_HOME="$D/home" BYPASSD_SEND="$tmp/send" BYPASSD_POLL=0.1 BYPASSD_RESTART_WAIT=0 \
        HIMMEL_TEST_FIXTURE=1 HIMMEL_ROUTE_GRANTS="$D/route-grants.log" BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" \
        XDG_RUNTIME_DIR="$D/run" PATH="$tmp/srbin:$PATH" "$@" /bin/bash -p "$DAEMON" --bucket "$B" --until forever > "$D/daemon.out" 2>&1 &
    DPID=$!
    wait_path "$Q/.loaded"
}
sr_exit() {
    local _
    for _ in $(seq 150); do kill -0 "$DPID" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$DPID" 2>/dev/null; then SR_RC=running; kill "$DPID"; wait "$DPID" 2>/dev/null; else wait "$DPID"; SR_RC=$?; fi
    DPID=""
}
sr_touch() { printf '\n' >> "$R/$1"; g -C "$R" commit -q -m "change $1" -- "$1"; }
sr_alive() { kill -0 "$DPID" 2>/dev/null && echo yes || echo no; }
sr_request() { printf '%s\n' kind=route-step ticket=ACME-10860 leg=N1 rule=W5 rung=top:medium "reason=a restart test" "chief=$CH" > "$Q/step.req"; }
sr_code() {
    local _
    for _ in $(seq 100); do [ "$(n_lines ' → grant route step · no ' "$D/sent")" -ge "$1" ] && break; sleep 0.1; done
    CODE=$(sed -n 's/^go \([A-Z2-9]\{6\}\) → grant route step · no .*$/\1/p' "$D/sent" | tail -n 1)
}

sr_repo sr-each
for f in "${SR_FILES[@]}"; do
    : > "$Q/daemon.log"
    sr_start
    sr_touch "$f"
    sr_exit
    assert_eq "RED 10860: an idle daemon exits 75 when ${f##*/} changes at HEAD" 75 "$SR_RC"
    assert_contains "RED 10860: and its log names ${f##*/}" "SELF-RESTART between requests, exit 75 (${f##*/} changed)" "$(cat "$Q/daemon.log")"
done
assert_eq "10860: a restart onto good code sends the operator nothing" "" "$(cat "$D/sent")"
sr_start
assert_eq "RED 10860: the restarted daemon records the ids --code-ids prints for the checkout" "$(CLAUDECODE=1 bash "$DAEMON" --code-ids 2>/dev/null)" "$(cat "$Q/.loaded")"
assert_eq "RED 10860: one id for each watched file" "${#SR_FILES[@]}" "$(tr '/' '\n' < "$Q/.loaded" | grep -cE '^[0-9a-f]{40}$')"
sleep 1
assert_eq "10860: with nothing changed it keeps running" yes "$(sr_alive)"
stop

sr_repo sr-mid
sr_request
sr_start
sr_code 1
sr_touch "$TIER_REL"
sleep 2
assert_eq "10860: a change while a request waits for your go does not stop the daemon" "yes step.req.pending" "$(sr_alive) $(cd "$Q" && ls step.req* 2>/dev/null)"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
sr_exit
assert_eq "RED 10860: it exits 75 once that request is settled" 75 "$SR_RC"
assert_eq "10860: the request is still queued, and no grant was made on the old code" "step.req no" "$(cd "$Q" && ls step.req* 2>/dev/null) $([ -s "$D/route-grants.log" ] && echo yes || echo no)"
sr_start
sr_code 2
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_path "$Q/step.req.done"
assert_eq "10860: the new daemon asks it again and the go is used" 1 "$(n_lines 'STEP-GRANT step ' "$D/route-grants.log")"
stop

sr_repo sr-dirty
sr_start
printf '# half an edit\n' >> "$R/$TIER_REL"
sr_touch "$DAEMON_REL"
wait_for "$Q/daemon.log" "SELF-RESTART blocked"
sleep 1
assert_eq "RED 10860: a checkout the new code would refuse to start from keeps the daemon up, with one card" "yes 1" \
    "$(sr_alive) $(n_lines 'the new code fails its start check: '"$TIER_REL"' has uncommitted changes' "$D/kinds")"
g -C "$R" checkout -q -- "$TIER_REL"
sr_exit
assert_eq "RED 10860: once the checkout is clean it exits 75" 75 "$SR_RC"
sr_start
{ head -n 1 "$DAEMON"; echo "[ \"\${1:-}\" = --watch ] || : > '$D/ran-uncommitted'"; tail -n +2 "$DAEMON"; } > "$D/edited" && mv "$D/edited" "$DAEMON" # read-sink-ok: the suite's own copy of the daemon in its scratch repo
sr_touch "$TIER_REL"
assert_eq "RED 10860: an uncommitted edit of the daemon blocks the restart" yes \
    "$(wait_for "$Q/daemon.log" "SELF-RESTART blocked: $DAEMON_REL has uncommitted changes" && echo yes || echo no)"
assert_eq "RED 10860: an uncommitted edit of the daemon is refused without being run" "yes no" "$(sr_alive) $([ -e "$D/ran-uncommitted" ] && echo yes || echo no)"
g -C "$R" checkout -q -- "$DAEMON_REL"
sr_exit
touch "$Q/.restarting"
sr_start STUB_Q="$Q" NOTIFY_SOCKET=/dev/null
wait_for "$Q/daemon.log" "start pid=$DPID "
assert_eq "RED 10860: the restart marker stays until the unit is ready, then goes" "yes no" \
    "$([ -e "$Q/ready-while-restarting" ] && echo yes || echo no) $([ -e "$Q/.restarting" ] && echo yes || echo no)"
stop

sr_repo sr-wait
sr_start BYPASSD_RESTART_WAIT=600
sr_touch "$TIER_REL"
assert_eq "10860: the daemon sees the change" yes "$(wait_for "$Q/daemon.log" "STALE hold" && echo yes || echo no)"
sleep 0.5
assert_eq "RED 10860: a daemon younger than the start-limit wait holds without a card" "yes 0" "$(sr_alive) $(n_lines '' "$D/kinds")"
touch "$Q/stop"; sr_exit; rm -f "$Q/stop"
assert_eq "10860: the stop file still ends a daemon that waits to restart, exit 0" 0 "$SR_RC"
g init -q "$D/unborn"; mkdir -p "$D/unborn/scripts/station-ops"; cp "$DAEMON" "$D/unborn/$DAEMON_REL"; g -C "$D/unborn" add -A
out=$(bash "$D/unborn/$DAEMON_REL" --code-ids 2>&1); rc=$?
assert_eq "RED 10860: --code-ids with no readable HEAD fails, it never reads the index" "2 bypass-launchd: cannot read HEAD of $D/unborn" "$rc $out"

echo "== renewal: --renew auto|tap keeps the 7-day lease and extends it before it ends =="
start_renew() {
    local mode=$1; shift
    env -u CLAUDECODE -u HIMMEL_BILLED_OK -u HIMMEL_HOOK_INTEGRITY_BYPASS_OK -u BYPASSD_RENEW_WINDOW -u BYPASSD_LEASE BYPASSD_TEST_DIR="$D" \
        BYPASSD_SEND="$tmp/send" BYPASSD_LAUNCHER="$tmp/launcher" BYPASSD_POLL=0.1 BYPASSD_SETTLE=0.5 \
        BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" XDG_RUNTIME_DIR="$D/run" \
        "$@" bash "${DAEMON:-$SUT}" --bucket "$B" --until "$UNTIL" ${mode:+--renew "$mode"} > "$D/daemon.out" 2>&1 &
    DPID=$!
}
expiry_field() { sed -n "s/^$1=//p" "$Q/.expiry" 2>/dev/null | head -n 1; }
renew_code() { sed -n 's/^go \([A-Z2-9]\{6\}\) → renew.*$/\1/p' "$D/sent" | "$@"; }
until_epoch() { date -u -d "$UNTIL 00:00:00" +%s 2>/dev/null || date -u -j -f '%Y-%m-%d %H:%M:%S' "$UNTIL 00:00:00" +%s; }
within_week() { [ "${1:-0}" -le $(($(date +%s) + WEEK)) ] && [ "${1:-0}" -ge $(($(date +%s) + WEEK - 120)) ] && echo yes || echo no; }
WEEK=604800
WIDE=400000

setup rn-none
start_renew ""
wait_for "$Q/daemon.log" "start pid="
wait_path "$Q/.expiry"
assert_eq "RN1: a daemon with no --renew still writes its expiry file: renew=none" none "$(expiry_field renew)"
assert_eq "RN1: the expiry file holds the --until deadline (00:00Z of the date)" "$(until_epoch)" "$(expiry_field expires)"
assert_eq "RN1: the expiry file holds the daemon pid" "$DPID" "$(expiry_field pid)"
assert_eq "RN1: the expiry file is private (0600)" 600 "$(stat -c %a "$Q/.expiry" 2>/dev/null || stat -f %Lp "$Q/.expiry")"
sleep 1
assert_absent "RN1: no renewal without --renew" "RENEWED" "$(cat "$Q/daemon.log" 2>/dev/null)"
stop

setup rn-bad
for bad in "x" "AUTO" ""; do
    out=$(env -u CLAUDECODE TELEGRAM_ACCESS_PATH="$D/access.json" bash "$SUT" --bucket "$B" --until "$UNTIL" --renew "$bad" 2>&1); rc=$?
    assert_eq "RN2: --renew '$bad' is refused (exit 2)" "2" "$rc"
    assert_contains "RN2: --renew '$bad' says what it takes" "--renew wants auto or tap" "$out"
done
setup rn-win
out=$(env -u CLAUDECODE TELEGRAM_ACCESS_PATH="$D/access.json" BYPASSD_RENEW_WINDOW=abc bash "$SUT" --bucket "$B" --until "$UNTIL" --renew auto 2>&1); rc=$?
assert_eq "RN2: a non-numeric window is refused (exit 2)" "2" "$rc"
out=$(env -u CLAUDECODE TELEGRAM_ACCESS_PATH="$D/access.json" BYPASSD_RENEW_WINDOW=700000 bash "$SUT" --bucket "$B" --until "$UNTIL" --renew auto 2>&1); rc=$?
assert_eq "RN2: a window not shorter than the 7-day lease is refused (exit 2)" "2" "$rc"
assert_contains "RN2: the refusal says why" "must be shorter than the lease" "$out"

setup rn-auto-early
start_renew auto
wait_for "$Q/daemon.log" "start pid="
sleep 1
assert_eq "RN3: auto outside the window renews nothing" 0 "$(n_lines RENEWED "$Q/daemon.log")"
stop

setup rn-auto
start_renew auto BYPASSD_RENEW_WINDOW=$WIDE
wait_for "$Q/daemon.log" "RENEWED auto"
exp=$(expiry_field expires)
assert_eq "RN4: auto inside the window logs a RENEWED line" 1 "$(n_lines "RENEWED auto" "$Q/daemon.log")"
assert_eq "RN4: the new deadline is later than the old one" yes "$([ "${exp:-0}" -gt "$(until_epoch)" ] && echo yes || echo no)"
assert_eq "RN4: the new deadline is 7 days from now, never more (the cap is kept)" yes "$(within_week "$exp")"
assert_eq "RN4: the expiry file names the renew form" auto "$(expiry_field renew)"
sleep 1
assert_eq "RN4: the next pass renews nothing more: the new lease is out of the window" 1 "$(n_lines "RENEWED auto" "$Q/daemon.log")"
assert_contains "RN4: the operator is told" "renewed automatically" "$(cat "$D/sent" 2>/dev/null)"
assert_contains "RN4: the notice is a bypass-result" "bypass-result|" "$(cat "$D/kinds" 2>/dev/null)"
stop

setup rn-cap
start_renew auto BYPASSD_RENEW_WINDOW=$WIDE BYPASSD_LEASE=99999999
wait_for "$Q/daemon.log" "RENEWED auto"
assert_eq "RN5: a lease seam above 7 days is capped at 7 days" yes "$(within_week "$(expiry_field expires)")"
stop

setup rn-stop
start_renew auto BYPASSD_RENEW_WINDOW=$WIDE
wait_for "$Q/daemon.log" "RENEWED auto"
touch "$Q/stop"; wait "$DPID" 2>/dev/null; rc=$?; DPID=""
assert_eq "RN6: the stop file still ends a renewing daemon (exit 0)" 0 "$rc"
assert_contains "RN6: it logs the stop" "stop file" "$(cat "$Q/daemon.log" 2>/dev/null)"

setup rn-tap
start_renew tap BYPASSD_RENEW_WINDOW=$WIDE
wait_for "$D/sent" "→ renew"
ask_text=$(cat "$D/ask" 2>/dev/null)
RCODE=$(renew_code tail -n 1)
assert_eq "RN7: tap asks with a six-character code" 6 "${#RCODE}"
assert_contains "RN7: the ask offers a refusal" "no $RCODE → " "$ask_text"
assert_contains "RN7: the ask says when the lease ends" "UTC" "$ask_text"
assert_contains "RN7: the ask says what a missing answer costs" "cannot be restarted" "$ask_text"
assert_contains "RN7: the ask is a bypass-ask" "bypass-ask|go $RCODE" "$(cat "$D/kinds")"
sleep 1
assert_eq "RN7: nothing is renewed before a go" 0 "$(n_lines RENEWED "$Q/daemon.log")"
reply 999 999 "go $RCODE"; reply "$OPERATOR" "$OPERATOR" "go $RCODE" true; reply "$OPERATOR" "$OPERATOR" "go WRONG2"
reply 999 "$OPERATOR" "go $RCODE"; reply "$OPERATOR" 999 "go $RCODE"
printf '{"from": %s, "chat_id": %s, "text": "go %s", "sender_chat": {"id": -1}}\n' "$OPERATOR" "$OPERATOR" "$RCODE" >> "$D/bridge/inbound.jsonl"
sleep 1
assert_eq "RN8: a stranger's, another chat's, a forwarded, a sender-chat and a wrong-code go renew nothing" 0 "$(n_lines RENEWED "$Q/daemon.log")"
reply "$OPERATOR" "$OPERATOR" "  GO   $(printf '%s' "$RCODE" | tr '[:upper:]' '[:lower:]') "
wait_for "$Q/daemon.log" "RENEWED tap"
assert_eq "RN9: the operator's go renews for 7 days from now, never more" yes "$(within_week "$(expiry_field expires)")"
assert_eq "RN9: the expiry file names the tap form" tap "$(expiry_field renew)"
wait_for "$D/sent" "launches renewed until"
assert_contains "RN9: the operator is told the new end" "renewed" "$(tail -n 1 "$D/sent")"
assert_absent "RN9: the go code is in no daemon log line" "$RCODE" "$(cat "$Q/daemon.log")"
assert_absent "RN9: the go code is not in the expiry file" "$RCODE" "$(cat "$Q/.expiry")"
stop

mkdir -p "$tmp/clock"
printf '#!/usr/bin/env bash\nreal=%q\n' "$(command -v date)" > "$tmp/clock/date"
cat >> "$tmp/clock/date" <<'STUB'
if [ "${1:-}" = +%s ] && [ -f "$BYPASSD_TEST_DIR/clock" ]; then echo $(($("$real" +%s) + $(cat "$BYPASSD_TEST_DIR/clock"))); else exec "$real" "$@"; fi
STUB
chmod +x "$tmp/clock/date"
PAST=345600
ended() {
    local _
    for _ in $(seq 100); do kill -0 "$DPID" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$DPID" 2>/dev/null; then END_RC=running; kill "$DPID"; wait "$DPID" 2>/dev/null; else wait "$DPID"; END_RC=$?; fi
    DPID=""
}

setup rn-end
start_renew "" PATH="$tmp/clock:$PATH"
wait_for "$Q/daemon.log" "start pid="
echo "$PAST" > "$D/clock"
ended
assert_eq "RN13: without --renew the daemon ends at --until (exit 0)" 0 "$END_RC"
assert_contains "RN13: and logs that it expired" "expired $UNTIL" "$(cat "$Q/daemon.log")"
assert_eq "RN13: nothing was renewed" 0 "$(n_lines RENEWED "$Q/daemon.log")"

setup rn-late
start_renew tap BYPASSD_RENEW_WINDOW=$WIDE PATH="$tmp/clock:$PATH"
wait_for "$D/sent" "→ renew"
RCODE=$(renew_code tail -n 1)
echo "$PAST" > "$D/clock"
reply "$OPERATOR" "$OPERATOR" "go $RCODE"
ended
assert_eq "RN14: a tap daemon ends at its end with the ask still open" 0 "$END_RC"
assert_eq "RN14: the operator's go after the end renews nothing" 0 "$(n_lines RENEWED "$Q/daemon.log")"

mkdir -p "$tmp/jqlate"
printf '#!/usr/bin/env bash\nreal=%q\n' "$(command -v jq)" > "$tmp/jqlate/jq"
cat >> "$tmp/jqlate/jq" <<'STUB'
out=$("$real" "$@"); rc=$?
case "$out" in "go "*) echo 345600 > "$BYPASSD_TEST_DIR/clock" ;; esac
[ -z "$out" ] || printf '%s\n' "$out"
exit "$rc"
STUB
chmod +x "$tmp/jqlate/jq"

setup rn-race
start_renew tap BYPASSD_RENEW_WINDOW=$WIDE PATH="$tmp/jqlate:$tmp/clock:$PATH"
wait_for "$D/sent" "→ renew"
reply "$OPERATOR" "$OPERATOR" "go $(renew_code tail -n 1)"
ended
assert_eq "RN17: the end passing while the go is being read ends the daemon" 0 "$END_RC"
assert_eq "RN17: and that go renews nothing" 0 "$(n_lines RENEWED "$Q/daemon.log")"

setup rn-zero
start_renew auto BYPASSD_RENEW_WINDOW=$WIDE BYPASSD_LEASE=0604800
wait_for "$Q/daemon.log" "RENEWED auto"
assert_eq "RN18: a zero-padded lease is read as decimal" yes "$(within_week "$(expiry_field expires)")"
stop

setup rn-link
printf 'keep\n' > "$D/victim"
start_renew ""
ln -s "$D/victim" "$Q/.expiry.$DPID"
wait_path "$Q/.expiry"
assert_eq "RN19: a planted link at the temporary expiry name is not written through" keep "$(cat "$D/victim")"
stop

setup rn-tap-stop
start_renew tap BYPASSD_RENEW_WINDOW=$WIDE
wait_for "$D/sent" "→ renew"
touch "$Q/stop"
ended
assert_eq "RN15: the stop file ends a tap daemon with an open ask (exit 0)" 0 "$END_RC"
assert_contains "RN15: it logs the stop" "stop file" "$(cat "$Q/daemon.log")"

setup rn-forever
out=$(env -u CLAUDECODE TELEGRAM_ACCESS_PATH="$D/access.json" bash "$SUT" --bucket "$B" --until forever --renew auto 2>&1); rc=$?
assert_eq "RN16: --renew with --until forever is refused, so the self-restarting service never renews" "2 yes" "$rc $(grep -qF 'needs a dated --until' <<<"$out" && echo yes || echo no)"

setup rn-tap-no
start_renew tap BYPASSD_RENEW_WINDOW=$WIDE BYPASSD_TTL=2
wait_for "$D/sent" "→ renew"
reply "$OPERATOR" "$OPERATOR" "no $(renew_code tail -n 1)"
sleep 3
assert_eq "RN10: a no renews nothing" 0 "$(n_lines RENEWED "$Q/daemon.log")"
assert_eq "RN10: a no ends the asking, even after the ask's own time" 1 "$(grep -c '→ renew' "$D/sent")"
assert_contains "RN10: a no is logged" "RENEW-DECLINED" "$(cat "$Q/daemon.log" 2>/dev/null)"
stop

setup rn-tap-reask
start_renew tap BYPASSD_RENEW_WINDOW=$WIDE BYPASSD_TTL=2
wait_for "$D/sent" "→ renew"
sleep 3
assert_eq "RN11: an unanswered ask is asked again after its own time" yes "$([ "$(grep -c '→ renew' "$D/sent")" -ge 2 ] && echo yes || echo no)"
reply "$OPERATOR" "$OPERATOR" "go $(renew_code head -n 1)"
sleep 1
assert_eq "RN11: the first code no longer renews" 0 "$(n_lines RENEWED "$Q/daemon.log")"
stop

setup rn-tap-busy
start_renew tap BYPASSD_RENEW_WINDOW=$WIDE
wait_for "$D/sent" "→ renew"
RCODE=$(renew_code tail -n 1)
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief recommend=go > "$Q/busy.req"
wait_for "$D/sent" " → launch · no "
reply "$OPERATOR" "$OPERATOR" "go $RCODE"
wait_for "$Q/daemon.log" "RENEWED tap"
assert_eq "RN12: a renewal go is taken while a launch waits for its own go" 1 "$(n_lines "RENEWED tap" "$Q/daemon.log")"
assert_eq "RN12: the renewal go launched nothing" 0 "$(n_lines LAUNCHED "$Q/daemon.log")"
stop

if [ "$(uname -s)" = Darwin ]; then
    echo "SKIP: the BSD-like shim section simulates macOS on a GNU host"
    echo
    echo "bypass-launchd: $PASS passed, $FAIL failed"
    [ "$FAIL" -eq 0 ]
    exit
fi
SHIM="$tmp/macshim"
mk_shim() {
    local d=$1 t p real_date real_sha
    mkdir -p "$d"
    for t in bash env jq git awk sed grep cut tr head tail sort mkdir mv rm cat sleep touch dirname basename id ps readlink wc nohup perl ln rmdir; do
        p=$(command -v "$t") && ln -sf "$p" "$d/$t"
    done
    ln -sf "$BASH" "$d/bash"
    real_date=$(command -v date); real_sha=$(command -v sha256sum)
    printf '#!/bin/sh\necho Darwin\n' > "$d/uname"
    # shellcheck disable=SC2016 # the shim's own source
    printf '#!/bin/sh\n[ -z "$SHIM_DATE_ALLOW_D" ] || exec %s "$@"\nu=; str=; fmt=; out=\nwhile [ $# -gt 0 ]; do\n  case $1 in\n    -d) echo "date: illegal option -- d" >&2; exit 1 ;;\n    -u) u=-u ;;\n    -j) ;;\n    -f) fmt=$2; shift ;;\n    +*) out=$1 ;;\n    *) str=$1 ;;\n  esac\n  shift\ndone\nif [ -n "$fmt" ]; then exec %s $u -d "$str" ${out:+"$out"}; fi\nexec %s $u ${out:+"$out"}\n' "$real_date" "$real_date" "$real_date" > "$d/date"
    # shellcheck disable=SC2016
    printf '#!/bin/sh\necho "stat $*" >> "%s/stat.calls"\ncase $1 in\n  -c) echo "stat: illegal option -- c" >&2; exit 1 ;;\n  -f) wc -c < "$3" | tr -d " " ;;\n  *) exit 1 ;;\nesac\n' "$d" > "$d/stat" # read-sink-ok: writes a fake BSD stat into a test temp dir; it reads only files the test made
    # shellcheck disable=SC2016
    printf '#!/bin/sh\nif [ "$1" = -a ] && [ "$2" = 256 ]; then shift 2; fi\nexec %s "$@"\n' "$real_sha" > "$d/shasum"
    chmod +x "$d/uname" "$d/date" "$d/stat" "$d/shasum"
}
mk_shim "$SHIM"
assert_eq "control: the shim has no flock, setsid or sha256sum" "none" "$(for t in flock setsid sha256sum; do [ -e "$SHIM/$t" ] && echo "$t"; done | head -n 1 | grep . || echo none)"
assert_eq "control: the shim date rejects -d like BSD date" "1" "$(PATH="$SHIM" date -d 2026-01-01 +%s >/dev/null 2>&1; echo $?)" # gnu-ok: the control proves the shim refuses the GNU flag
assert_eq "control: the shim stat rejects -c like BSD stat" "1" "$(PATH="$SHIM" stat -c %s /dev/null >/dev/null 2>&1; echo $?)" # gnu-ok: the control proves the shim refuses the GNU flag
rm -f "$SHIM/stat.calls"

echo "== B1: --until parses with BSD date =="
setup_repo b1
start PATH="$SHIM"
wait_for "$Q/daemon.log" "start pid="
assert_contains "RED B1: the daemon starts when date has no -d" "start pid=" "$(start_line)"
assert_absent "RED B1: --until is not called a non-date" "is not a date" "$(cat "$D/daemon.out")"
stop
setup_repo b1bad
env -u CLAUDECODE PATH="$SHIM" TELEGRAM_ACCESS_PATH="$D/access.json" bash "$DAEMON" --bucket "$B" --until 2026-13-45 > "$D/bad.out" 2>&1
assert_contains "B1: a real non-date is still refused" "is not a date" "$(cat "$D/bad.out")"

echo "== B2: the single-instance lock needs no flock =="
setup_repo b2
start PATH="$SHIM" SHIM_DATE_ALLOW_D=1
wait_for "$Q/daemon.log" "start pid="
assert_contains "RED B2: the daemon holds its lock and starts without flock" "start pid=" "$(start_line)"
assert_absent "RED B2: a missing flock is not reported as already running" "already running" "$(cat "$D/daemon.out")"
env -u CLAUDECODE PATH="$SHIM" SHIM_DATE_ALLOW_D=1 BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" XDG_RUNTIME_DIR="$D/run" \
    bash "$DAEMON" --bucket "$B" --until "$UNTIL" > "$D/second.out" 2>&1
second_rc=$?
assert_eq "RED B2: a second daemon on the bucket exits 3 (already running has its own code)" "3" "$second_rc"
assert_contains "RED B2: a second daemon says already running" "bypass-launchd: already running" "$(cat "$D/second.out")"
stop
assert_eq "B2: a stopped daemon leaves no lock behind" "none" "$([ -e "$Q/.lock.pid" ] || [ -L "$Q/.lock.pid" ] && echo held || echo none)"
start PATH="$SHIM" SHIM_DATE_ALLOW_D=1
for _ in $(seq 100); do [ "$(grep -c 'start pid=' "$Q/daemon.log")" -ge 2 ] && break; sleep 0.1; done
assert_eq "B2: the bucket can be started again after a stop" "2" "$(grep -c 'start pid=' "$Q/daemon.log")"
stop
setup_repo b2stale
ln -s 999999 "$Q/.lock.pid"
start PATH="$SHIM" SHIM_DATE_ALLOW_D=1
wait_for "$Q/daemon.log" "start pid="
assert_contains "B2: a lock naming a dead pid is reclaimed" "start pid=" "$(start_line)"
stop
setup_repo b2reuse
ln -s $$ "$Q/.lock.pid"
start PATH="$SHIM" SHIM_DATE_ALLOW_D=1
wait_for "$Q/daemon.log" "start pid="
assert_contains "B2: a lock naming a live pid that is not a daemon is reclaimed" "start pid=" "$(start_line)"
stop

setup_repo b2reclaim
ln -s 999999 "$Q/.lock.pid"; ln -s 999998 "$Q/.lock.pid.reclaim"
env -u CLAUDECODE PATH="$SHIM" SHIM_DATE_ALLOW_D=1 BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" XDG_RUNTIME_DIR="$D/run" \
    bash "$DAEMON" --bucket "$B" --until "$UNTIL" > "$D/reclaim.out" 2>&1
assert_eq "B2: a dead reclaim link refuses the start with exit 2" "2" "$?"
assert_contains "B2: the refusal names the reclaim link to remove" ".lock.pid.reclaim was left by a starter that died" "$(cat "$D/reclaim.out")"
assert_eq "B2: the daemon leaves the dead reclaim link for the operator" "left" "$([ -L "$Q/.lock.pid.reclaim" ] && echo left || echo gone)"
rm -f "$Q/.lock.pid.reclaim"
start PATH="$SHIM" SHIM_DATE_ALLOW_D=1
wait_for "$Q/daemon.log" "start pid="
assert_contains "B2: once the reclaim link is removed the dead lock is reclaimed" "start pid=" "$(start_line)"
assert_eq "B2: the reclaim link is gone once the lock is taken" "gone" "$([ -L "$Q/.lock.pid.reclaim" ] && echo left || echo gone)"
stop

echo "== B3: no /run/user on macOS =="
setup_repo b3
mkdir -p "$D/tmpdir"
start PATH="$SHIM" SHIM_DATE_ALLOW_D=1 XDG_RUNTIME_DIR= TMPDIR="$D/tmpdir/"
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "RED B3: with no XDG_RUNTIME_DIR the launch log lands under TMPDIR" "yes" \
    "$([ -e "$D/tmpdir/himmel-chief/gen-briefs/$(basename "$BRIEF" .md).launch.out" ] && echo yes || echo no)"
stop

echo "== B4: the journal offset needs no GNU stat =="
setup_repo b4
rm -f "$SHIM/stat.calls"
start PATH="$SHIM" SHIM_DATE_ALLOW_D=1
CODE=$(ask_code r)
assert_absent "B4: no GNU stat flag reaches the BSD-like stat" "stat -c" "$(cat "$SHIM/stat.calls" 2>/dev/null)" # gnu-ok: the assertion looks for the GNU flag among the shim calls
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_contains "B4: the go reply written after the ask is still read" "LAUNCHED ACME-1-N1-sweep-pr1" "$(cat "$Q/daemon.log")"
stop

echo "== B5: the brief hash needs no sha256sum =="
setup_repo b5
start PATH="$SHIM" SHIM_DATE_ALLOW_D=1
CODE=$(ask_code r)
assert_absent "RED B5: the request is not refused as unreadable" "brief unreadable" "$(cat "$Q/daemon.log" "$D/sent" 2>/dev/null)"
assert_contains "RED B5: the ASK line carries a 12-character brief hash" "sha=$(sha256sum "$BRIEF" | cut -c1-12)" "$(cat "$Q/daemon.log")"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_contains "B5: the re-hash after the go matches, so the worker launches" "LAUNCHED ACME-1-N1-sweep-pr1" "$(cat "$Q/daemon.log")"
stop

echo "== B6: the worker detaches without setsid =="
setup_repo b6
start PATH="$SHIM" SHIM_DATE_ALLOW_D=1
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_absent "B6: the launch does not fail for want of setsid" "LAUNCH-FAILED" "$(cat "$Q/daemon.log")"
assert_eq "B6: the launcher runs as the leader of its own session" "$(cat "$D/launch.pid" 2>/dev/null)" "$(cat "$D/launch.sid" 2>/dev/null)"
stop

echo "== every fix together under the BSD-like tools =="
setup_repo e2e
mkdir -p "$D/tmpdir"
start PATH="$SHIM" XDG_RUNTIME_DIR= TMPDIR="$D/tmpdir"
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_contains "RED 10430: one go code launches a worker with BSD-like date, stat, hash and no flock, setsid or /run/user" "LAUNCHED ACME-1-N1-sweep-pr1" "$(cat "$Q/daemon.log")"
stop

echo "== the requesting chief's manifest is the launch's explicit --fleet locator =="
if command -v flock >/dev/null 2>&1; then
    setup fleet-locator
    MF="$B/HIMMEL-nextleg-2026-11-13A-roadmap-chief.fleet.json"
    bash "$REPO_ROOT/scripts/handover/chief-kit/fleet-manifest.sh" control init "$MF" --target 4 >/dev/null 2>&1
    start
    CODE=$(ask_code r)
    reply "$OPERATOR" "$OPERATOR" "go $CODE"
    wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
    assert_contains "RED: a chief with a manifest launches with --fleet <its manifest>" "--fleet"$'\n'"$MF" "$(cat "$D/launch.args" 2>/dev/null)"
    stop
else
    echo "SKIP - fleet locator row (fleet-manifest.sh needs util-linux flock)"
fi

echo "== 10866: the row the daemon writes before a go-code launch is a pending registration the fleet admits =="
if command -v flock >/dev/null 2>&1; then
    setup fleet-admit
    MF="$B/HIMMEL-nextleg-2026-11-13A-roadmap-chief.fleet.json"
    FM="$REPO_ROOT/scripts/handover/chief-kit/fleet-manifest.sh"
    bash "$FM" control init "$MF" --target 4 >/dev/null 2>&1
    bash "$FM" control set "$MF" --mode active --expect-gen 1 >/dev/null 2>&1
    admit() { env HOME="$D" HIMMEL_FLEET_SLOTS="$D/slots" HIMMEL_POLICY_FOLLOWS_HOME=1 \
        bash "$FM" runtime admit --doc "$BRIEF" --manifest "$MF" --name "$(basename "$BRIEF" .md)" 2>&1; }
    start
    CODE=$(ask_code r)
    reply "$OPERATOR" "$OPERATOR" "go $CODE"
    wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
    stop
    assert_eq "RED 10866: the daemon's row for the brief is a pending registration" "pending" \
        "$(jq -r --arg d "$BRIEF" '.workers[] | select(.doc == $d) | .registration // "none"' "$MF" 2>/dev/null)"
    out=$(admit)
    assert_absent "RED 10866: the fleet admits the go-code launch on the daemon's own row" "unknown legacy family ownership" "$out"
    assert_contains "RED 10866: the admit for the daemon's row is managed" '"managed": true' "$out"
    LEGACY="$B/ACME-1-N2-earlier.md"
    printf -- '---\ndescription: "a live legacy worker"\n---\n# brief\n' > "$LEGACY"
    jq -n --arg d "$LEGACY" '{schema: 1, workers: [{doc: $d, label: "N2", lane: "native", added: "2026-11-01T00:00:00Z"}]}' > "$B/earlier-chief.fleet.json"
    assert_contains "10866 control: a genuine legacy owner of the same ticket still refuses the admit" "unknown legacy family ownership" "$(admit)"
else
    echo "SKIP - fleet admit rows (fleet-manifest.sh needs util-linux flock)"
fi
setup fleet-none
start
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_absent "a chief with no manifest launches without --fleet" "--fleet" "$(cat "$D/launch.args" 2>/dev/null)"
stop

echo "== 10735: an ask leads with the code and the reply, then the worker, the flag and the chief's word =="
setup short-ask
BRIEF="$B/ACME-10561-Y10561a-unwire-write-hold-2026-11-22.md"
printf -- '---\ndescription: "%s"\n---\n# brief\n' "The switched-off file-hold barrier is unwired: its hook leaves the Edit/Write chain and the two pre-commit entries go, while the one-writer hold on state-repo files stays" > "$BRIEF"
start
printf '%s\n' "brief=$BRIEF" model=claude-opus-5-5 chief=HIMMEL-nextleg-2026-11-22AY-recovery-chief \
    flags=HIMMEL_HOOK_INTEGRITY_BYPASS_OK effort=high recommend=go > "$Q/r.req"
wait_for "$Q/daemon.log" "ASK ACME-10561-Y10561a"
wait_for "$D/sent" "brief sha"
ASK=$(last_ask)
L1=$(printf '%s\n' "$ASK" | sed -n 1p)
c1="" c2=""
[[ $L1 =~ ^go\ ([A-Z2-9]{6})\ →\ launch\ ·\ no\ ([A-Z2-9]{6})\ →\ refuse$ ]] && c1=${BASH_REMATCH[1]} c2=${BASH_REMATCH[2]}
assert_eq "RED 10735: line 1 of the ask is the go and no reply with one code" "yes" "$([ -n "$c1" ] && [ "$c1" = "$c2" ] && echo yes || printf '%s' "$L1")"
assert_eq "RED 10735: line 2 names the ticket, worker, model and effort" "ACME-10561 Y10561a on opus-5-5 high" "$(printf '%s\n' "$ASK" | sed -n 2p)"
assert_eq "RED 10735: line 3 names the flag and the guard it skips" "flag HIMMEL_HOOK_INTEGRITY_BYPASS_OK (skips block-worker-write-fence)" "$(printf '%s\n' "$ASK" | sed -n 3p)"
assert_eq "RED 10735: line 4 is the chief's word" "Chief: GO" "$(printf '%s\n' "$ASK" | sed -n 4p)"
assert_eq "RED 10735: the last line is the expiry and the brief sha" "yes" "$(grep -qE '^Expires 6 h · brief sha [0-9a-f]{12}$' <<<"${ASK##*$'\n'}" && echo yes)"
n=$(printf '%s' "$ASK" | LC_ALL=C wc -c | tr -d ' ')
assert_eq "RED 10735: the ask is at most 300 bytes (it was $n)" "yes" "$([ "$n" -le 300 ] && echo yes)"
assert_absent "RED 10735: the brief description is not in the ask" "switched-off" "$ASK"
reply "$OPERATOR" "$OPERATOR" "go $c1"
wait_for "$Q/daemon.log" "GRANT ACME-10561-Y10561a"
assert_contains "10735: the code on line 1 is the code the GRANT line records" "go=$c1" "$(grep GRANT "$Q/daemon.log" 2>/dev/null)"
stop

echo "== 10735: the chief's NO reaches the ask with its reason =="
setup short-ask-no
start
CODE=$(ask_code r "recommend=no:the brief widens a guard it does not need")
assert_eq "RED 10735: recommend=no puts NO and the reason on line 4" "Chief: NO — the brief widens a guard it does not need" "$(last_ask | sed -n 4p)"
stop

echo "== 10735: a request without a valid recommend= is refused before any ask =="
setup short-ask-refuse
start
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief > "$Q/m.req"
wait_for "$Q/daemon.log" "REFUSED malformed: recommend $Q/m.req"
assert_eq "RED 10735: no recommend= refuses the request" "m.req.refused" "$(cd "$Q" && ls m.req.* 2>/dev/null)"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief recommend=maybe > "$Q/x.req"
wait_for "$Q/daemon.log" "REFUSED malformed: recommend $Q/x.req"
assert_eq "RED 10735: recommend=maybe refuses the request" "x.req.refused" "$(cd "$Q" && ls x.req.* 2>/dev/null)"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-13A-roadmap-chief "recommend=no:$(printf 'x%.0s' $(seq 61))" > "$Q/y.req"
wait_for "$Q/daemon.log" "REFUSED malformed: recommend $Q/y.req"
assert_eq "RED 10735: a NO reason over 60 characters refuses the request" "y.req.refused" "$(cd "$Q" && ls y.req.* 2>/dev/null)"
assert_absent "10735: no refused request sends an ask" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
stop

echo "== 10735: the longest ask a request can make stays under the cap of 400 =="
setup short-ask-worst
BRIEF="$B/ACME-10561-Y10561a-unwire-write-hold-2026-11-22.md"
printf -- '---\ndescription: "x"\n---\n# brief\n' > "$BRIEF"
start
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=HIMMEL-nextleg-2026-11-22AY-recovery-chief effort=xhigh \
    flags=HERMES_EXTERNAL_WRITES_OK,HIMMEL_HOOK_INTEGRITY_BYPASS_OK,SUBAGENT_PARK_GUARD_DISABLE,HIMMEL_BILLED_OK,SKIP_SECURITY_REVIEW \
    decision=12345 api_account=auto "recommend=no:$(printf 'x%.0s' $(seq 60))" > "$Q/w.req"
wait_for "$Q/daemon.log" "ASK ACME-10561-Y10561a"
wait_for "$D/sent" "brief sha"
ASK=$(last_ask)
n=$(printf '%s' "$ASK" | LC_ALL=C wc -c | tr -d ' ')
assert_eq "RED 10735: five long flags, a decision, the API lane and a 60-character NO stay at most 400 bytes (it was $n)" "yes" "$([ "$n" -le 400 ] && echo yes)"
assert_eq "RED 10735: line 1 still leads with the code" "yes" "$(grep -qE '^go [A-Z2-9]{6} → launch' <<<"${ASK%%$'\n'*}" && echo yes)"
assert_contains "10735: the flag line names all five flags" "HERMES_EXTERNAL_WRITES_OK, HIMMEL_HOOK_INTEGRITY_BYPASS_OK, SUBAGENT_PARK_GUARD_DISABLE, HIMMEL_BILLED_OK, SKIP_SECURITY_REVIEW" "$ASK"
assert_contains "10735: the tag line names the decision, the paid run and the API account" "DECISION 12345 · PAID RUN · API account auto" "$ASK"
stop

CH=HIMMEL-nextleg-2026-11-13A-roadmap-chief
echo "== 10912: a request whose dry-run refuses is never asked, the chief is told =="
setup preflight-ask
mkdir -p "$D/bridge/consoles"; printf '# console\n' > "$D/bridge/consoles/$CH.md"
echo 10 > "$D/dry.rc"; echo "headed-arm-worker: refused: unknown legacy family ownership (stale row)" > "$D/dry.msg"
start
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=$CH recommend=go > "$Q/r.req"
wait_for "$Q/daemon.log" "REFUSED-PREFLIGHT ACME-1-N1-sweep-pr1"
sleep 0.5
assert_contains "RED 10912: the log names the refusal and its reason" "REFUSED-PREFLIGHT ACME-1-N1-sweep-pr1 rc=10 headed-arm-worker: refused: unknown legacy family ownership (stale row)" "$(cat "$Q/daemon.log" 2>/dev/null)"
assert_absent "RED 10912: a refused dry-run sends no ask" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
assert_absent "10912: a refused dry-run sends the operator nothing at all" "bypass" "$(cat "$D/kinds" 2>/dev/null)"
assert_contains "RED 10912: the chief's inbox gets the refusal line" "REFUSED-PREFLIGHT ACME-1-N1-sweep-pr1 rc=10 headed-arm-worker: refused: unknown legacy family ownership (stale row)" "$(cat "$D/bridge/consoles/$CH.md")"
assert_eq "10912: the request is closed as refused, not left to be re-read" "r.req.refused" "$(cd "$Q" && ls r.req.* 2>/dev/null)"
assert_absent "10912: nothing launched" "launched" "$([ -e "$D/launch.env" ] && echo launched)"
stop

echo "== 10912: a request whose dry-run passes is asked as before, with the request's own launch shape =="
setup preflight-pass
start
CODE=$(ask_code r)
assert_contains "10912: a passing dry-run still asks" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
assert_contains "10912: the dry-run got the brief" "$BRIEF" "$(cat "$D/dry.args" 2>/dev/null)"
assert_contains "10912: the dry-run got the model" "claude-sonnet-5-5" "$(cat "$D/dry.args" 2>/dev/null)"
assert_contains "10912: the dry-run got the chief" "$CH" "$(cat "$D/dry.args" 2>/dev/null)"
assert_contains "10912: the dry-run is the worker-impl profile launch" "--profile"$'\n'"worker-impl" "$(cat "$D/dry.args" 2>/dev/null)"
stop

echo "== 10912: a grant whose dry-run refuses stays pending, the go is not spent, a touch retries it =="
setup preflight-grant
mkdir -p "$D/bridge/consoles"; printf '# console\n' > "$D/bridge/consoles/$CH.md"
start
CODE=$(ask_code r)
echo 10 > "$D/dry.rc"; echo "fleet cap 18/18" > "$D/dry.msg"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "REFUSED-PREFLIGHT after go ACME-1-N1-sweep-pr1"
sleep 0.5
assert_contains "RED 10912: the log names the reason" "REFUSED-PREFLIGHT after go ACME-1-N1-sweep-pr1 rc=10 fleet cap 18/18" "$(cat "$Q/daemon.log" 2>/dev/null)"
assert_eq "RED 10912: the request stays pending (not done, not failed, not refused)" "r.req.held r.req.pending" "$(cd "$Q" && printf '%s ' r.req.* | sed 's/ $//')"
assert_absent "RED 10912: no GRANT line, the go is not spent" "GRANT" "$(cat "$Q/daemon.log")"
assert_absent "10912: no LAUNCH-FAILED" "LAUNCH-FAILED" "$(cat "$Q/daemon.log")"
assert_absent "10912: nothing launched" "launched" "$([ -e "$D/launch.env" ] && echo launched)"
assert_contains "RED 10912: the chief's inbox gets the held-grant line" "REFUSED-PREFLIGHT after go ACME-1-N1-sweep-pr1 rc=10 fleet cap 18/18" "$(cat "$D/bridge/consoles/$CH.md")"
sleep 1
rm -f "$D/dry.rc" "$D/dry.msg"
touch "$Q/r.req.pending"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_contains "RED 10912: after the chief touches it the same go code launches" "GRANT ACME-1-N1-sweep-pr1 env=HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 decision=none go=$CODE" "$(cat "$Q/daemon.log")"
assert_eq "10912: the retried request ends done, the hold is gone" "r.req.done" "$(cd "$Q" && ls r.req.* 2>/dev/null)"
assert_eq "10912: the operator was asked once" "1" "$(grep -c ' → launch · no ' "$D/sent")"
stop

echo "== 10912: a held go launches only the request the operator was asked about =="
setup preflight-tamper
start
CODE=$(ask_code r)
echo 10 > "$D/dry.rc"; echo "fleet cap 18/18" > "$D/dry.msg"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "REFUSED-PREFLIGHT after go ACME-1-N1-sweep-pr1"
sleep 1
rm -f "$D/dry.rc" "$D/dry.msg"
printf 'flags=HIMMEL_BILLED_OK\ndecision=1\n' >> "$Q/r.req.pending"
wait_for "$Q/daemon.log" "REFUSED after go ACME-1-N1-sweep-pr1 (the request changed"
assert_contains "RED 10912: a request edited while its go is held is refused" "REFUSED after go ACME-1-N1-sweep-pr1 (the request changed since the ask)" "$(cat "$Q/daemon.log")"
assert_eq "RED 10912: the edited request ends refused and nothing is left held" "r.req.refused" "$(cd "$Q" && printf '%s ' r.req.* | sed 's/ $//')"
assert_absent "RED 10912: nothing launched on the edited request" "launched" "$([ -e "$D/launch.env" ] && echo launched)"
stop

echo "== 10912: a held file the daemon never wrote launches nothing =="
setup preflight-forged
start
printf 'probe\n' > "$Q/p.req"
wait_for "$Q/daemon.log" "REFUSED malformed"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=$CH recommend=go > "$D/f.req.prep"
printf 'go=ABCDEF\nsha=%s\nrsha=%s\nname=ACME-1-N1-sweep-pr1\n' "$(sha256sum "$BRIEF" | cut -d' ' -f1)" "$(sha256sum "$D/f.req.prep" | cut -d' ' -f1)" > "$D/f.req.held.prep"
mv "$D/f.req.prep" "$Q/f.req.pending"
mv "$D/f.req.held.prep" "$Q/f.req.held"
sleep 1
[ ! -f "$Q/f.req.pending" ] || touch "$Q/f.req.pending"
wait_for "$Q/daemon.log" "REFUSED held go not recorded in memory"
assert_contains "RED 10912: a forged held file is refused" "REFUSED held go not recorded in memory f.req" "$(cat "$Q/daemon.log")"
assert_absent "RED 10912: a forged held file launches nothing" "launched" "$([ -e "$D/launch.env" ] && echo launched)"
assert_absent "10912: a forged held file sends no GRANT" "GRANT" "$(cat "$Q/daemon.log")"
assert_eq "10912: the forged pair ends refused" "f.req.refused" "$(cd "$Q" && printf '%s ' f.req.* | sed 's/ $//')"
stop

echo "== 10912: a held go past the 6 h window launches nothing =="
setup preflight-expired
start BYPASSD_TTL=3
CODE=$(ask_code r)
echo 10 > "$D/dry.rc"; echo "fleet cap 18/18" > "$D/dry.msg"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "REFUSED-PREFLIGHT after go ACME-1-N1-sweep-pr1"
sleep 4
rm -f "$D/dry.rc" "$D/dry.msg"
touch "$Q/r.req.pending"
wait_for "$Q/daemon.log" "REFUSED after go ACME-1-N1-sweep-pr1 (the go expired"
assert_contains "RED 10912: an expired held go is refused" "REFUSED after go ACME-1-N1-sweep-pr1 (the go expired)" "$(cat "$Q/daemon.log")"
assert_absent "RED 10912: an expired held go launches nothing" "launched" "$([ -e "$D/launch.env" ] && echo launched)"
assert_eq "10912: the expired request ends expired" "r.req.expired" "$(cd "$Q" && printf '%s ' r.req.* | sed 's/ $//')"
stop

echo "== 10912: a held go does not survive a daemon restart, the request is asked again =="
setup preflight-restart
start
CODE=$(ask_code r)
echo 10 > "$D/dry.rc"; echo "fleet cap 18/18" > "$D/dry.msg"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "REFUSED-PREFLIGHT after go ACME-1-N1-sweep-pr1"
stop
rm -f "$Q/stop" "$D/dry.rc" "$D/dry.msg"
start
wait_for "$Q/daemon.log" "REQUEUE r.req"
wait_for "$D/sent" "brief sha"
sleep 1
assert_contains "RED 10912: a restart requeues the held request" "REQUEUE r.req (a held go does not survive a restart)" "$(cat "$Q/daemon.log")"
assert_eq "RED 10912: the operator is asked again after a restart" "2" "$(grep -c ' → launch · no ' "$D/sent")"
assert_absent "RED 10912: the old go launches nothing after a restart" "launched" "$([ -e "$D/launch.env" ] && echo launched)"
stop

echo "== 10912: the request is read once into memory, so a planted snapshot path changes nothing =="
setup preflight-fifo
printf 'VICTIM\n' > "$D/victim"
mkfifo "$Q/.ask-snapshot" "$Q/.retry-snapshot"
start
CODE=$(ask_code r)
assert_contains "RED 10912: with both snapshot paths planted as FIFOs the request is still asked" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
if [ -n "$CODE" ]; then
    reply "$OPERATOR" "$OPERATOR" "go $CODE"
    wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
fi
assert_eq "RED 10912: the launch fields are the asked ones with FIFOs planted" "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1" "$(cat "$D/launch.env" 2>/dev/null)"
kill "$DPID" 2>/dev/null; timeout 2 cat "$Q/.ask-snapshot" >/dev/null 2>&1; wait "$DPID" 2>/dev/null; DPID="" # gnu-ok: portable-timeout.sh above supplies a timeout on macOS
setup preflight-symlink
printf 'VICTIM\n' > "$D/victim"
ln -s "$D/victim" "$Q/.ask-snapshot"; ln -s "$D/victim" "$Q/.retry-snapshot"
start
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "RED 10912: a symlinked snapshot path is never written through" "VICTIM" "$(cat "$D/victim")"
assert_eq "RED 10912: the launch fields are the asked ones with symlinks planted" "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1" "$(cat "$D/launch.env" 2>/dev/null)"
stop

echo "== 10912: a held request swapped for a FIFO or a symlink is refused, never read =="
wait_slow() { local _; for _ in $(seq 300); do [ -e "$1" ] && return 0; sleep 0.1; done; return 1; }
swap_pending() {
    local kind=$1 gap=$2 stage="$Q/.swap-stage"
    rm -f "$stage"
    case $kind in
        fifo) mkfifo "$stage" ;;
        symlink) cp "$BRIEF" "$D/swapped" || fail "11883: the symlink swap target was copied"; ln -s "$D/swapped" "$stage" ;;
        dangling) ln -s "$D/nowhere" "$stage" ;;
    esac
    sleep "$gap"
    mv -f "$stage" "$Q/r.req.pending"
}
for spec in fifo:0 symlink:0 dangling:0 fifo:0.5 symlink:0.5 dangling:0.5; do
    kind=${spec%%:*} gap=${spec##*:}
    tag=""; [ "$gap" = 0 ] || tag=" with the swap landing $gap s after it starts"
    setup "preflight-swap-$kind-$gap"
    printf 'VICTIM\n' > "$D/victim"
    start
    CODE=$(ask_code r)
    echo 10 > "$D/dry.rc"; echo "fleet cap 18/18" > "$D/dry.msg"
    reply "$OPERATOR" "$OPERATOR" "go $CODE"
    wait_for "$Q/daemon.log" "REFUSED-PREFLIGHT after go ACME-1-N1-sweep-pr1"
    wait_path "$Q/r.req.held" || fail "11883: the daemon wrote its held marker for the $kind swap"
    swap_pending "$kind" "$gap"
    rm -f "$D/dry.rc" "$D/dry.msg"
    wait_for "$Q/daemon.log" "REFUSED after go ACME-1-N1-sweep-pr1 (the request changed"
    assert_contains "RED 10912: a held request swapped for a $kind is refused$tag" "REFUSED after go ACME-1-N1-sweep-pr1 (the request changed since the ask)" "$(cat "$Q/daemon.log")"
    assert_absent "RED 10912: a swapped $kind launches nothing$tag" "launched" "$([ -e "$D/launch.env" ] && echo launched)"
    kill "$DPID" 2>/dev/null; timeout 2 cat "$Q/r.req.pending" >/dev/null 2>&1; wait "$DPID" 2>/dev/null; DPID="" # gnu-ok: portable-timeout.sh above supplies a timeout on macOS
done

echo "== 10912: a queued request that is a FIFO is refused and the loop goes on =="
setup preflight-fifo-req
start
mkfifo "$Q/a.req"
wait_for "$Q/daemon.log" "REFUSED request unreadable"
CODE=$(ask_code r)
assert_contains "RED 10912: a FIFO request is refused as unreadable" "REFUSED request unreadable $Q/a.req" "$(cat "$Q/daemon.log")"
assert_contains "RED 10912: the next request is still asked" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
kill "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null; DPID=""

echo "== 10912: a request whose file name holds a control character is refused before it can reach the held list =="
setup preflight-ctl-name
start
CTL_NAME=$(printf 'a\037b.req')
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=$CH recommend=go > "$Q/$CTL_NAME"
wait_for "$Q/daemon.log" "REFUSED request name has a control character"
assert_contains "RED 10912: a control-character name is refused" "REFUSED request name has a control character" "$(cat "$Q/daemon.log")"
assert_absent "RED 10912: a control-character name is never asked" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
CODE=$(ask_code r)
assert_contains "10912: the daemon is alive and asks the next request" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
stop

echo "== 10912: a held go whose ask time is in the future counts as expired =="
setup preflight-clock
mkdir -p "$D/clockbin"
real_date=$(command -v date)
# shellcheck disable=SC2016 # the wrapper's own source
printf '#!/bin/sh\nif [ "$1" = +%%s ]; then o=$(cat "%s/clock.offset" 2>/dev/null || echo 0); echo $(( $(%s +%%s) + o )); else exec %s "$@"; fi\n' "$D" "$real_date" "$real_date" > "$D/clockbin/date"
chmod +x "$D/clockbin/date"
start PATH="$D/clockbin:$PATH"
CODE=$(ask_code r)
echo 10 > "$D/dry.rc"; echo "fleet cap 18/18" > "$D/dry.msg"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "REFUSED-PREFLIGHT after go ACME-1-N1-sweep-pr1"
echo -3600 > "$D/clock.offset"
sleep 1
rm -f "$D/dry.rc" "$D/dry.msg"
touch "$Q/r.req.pending"
wait_for "$Q/daemon.log" "REFUSED after go ACME-1-N1-sweep-pr1 (the go expired"
assert_contains "10912: a clock moved back makes the held go expire" "REFUSED after go ACME-1-N1-sweep-pr1 (the go expired)" "$(cat "$Q/daemon.log")"
assert_absent "10912: a go held across a backward clock launches nothing" "launched" "$([ -e "$D/launch.env" ] && echo launched)"
stop

echo "== 10912: a request the daemon cannot read is refused as unreadable, never parsed from a partial copy =="
if [ "$(id -u)" -ne 0 ]; then
    setup unreadable-request
    start
    printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 chief=$CH recommend=go > "$D/u.req.prep"
    chmod 000 "$D/u.req.prep"
    mv "$D/u.req.prep" "$Q/u.req"
    wait_for "$Q/daemon.log" "REFUSED request unreadable"
    assert_contains "RED 10912: an unreadable request is refused as unreadable" "REFUSED request unreadable $Q/u.req" "$(cat "$Q/daemon.log")"
    assert_absent "10912: an unreadable request sends no ask" " → launch · no " "$(cat "$D/sent" 2>/dev/null)"
    stop
else
    echo "SKIP - unreadable request row (root reads a mode 000 file)"
fi

if [ "$(uname -s)" != Linux ]; then
    echo "SKIP - the service-unit section runs Linux fixtures (a systemctl and loginctl stub); a Darwin fixture with a launchctl stub is a follow-up"
    echo
    echo "bypass-launchd: $PASS passed, $FAIL failed"
    [ "$FAIL" -eq 0 ]
    exit
fi
echo "== 11031: the daemon as a service unit =="
mkdir -p "$tmp/bin"
cat > "$tmp/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$BYPASSD_TEST_DIR/systemctl.calls"
case "$*" in
    *show-environment*) cat "$BYPASSD_TEST_DIR/session.env" 2>/dev/null; exit 0 ;;
    *"-p MainPID"*)
        [ -z "${STUB_MAINPID:-}" ] || { echo "$STUB_MAINPID"; exit 0; }
        found=0; p=$PPID
        while [ "${p:-0}" -gt 1 ]; do
            case "$(ps -p "$p" -o args= 2>/dev/null)" in *"$BYPASSD_TEST_DAEMON"*) found=$p ;; esac
            p=$(ps -p "$p" -o ppid= 2>/dev/null | tr -d ' ')
        done
        echo "$found" ;;
esac
exit 0
STUB
cat > "$tmp/bin/loginctl" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *show-user*) echo c1 ;;
    *show-session*) cat "$BYPASSD_TEST_DIR/logind.display" 2>/dev/null ;;
esac
exit 0
STUB
cat > "$tmp/bin/getent" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = passwd ] && [ -n "${STUB_HOME:-}" ]; then echo "tester:x:$(id -u):$(id -g)::$STUB_HOME:/bin/bash"; exit 0; fi
exec /usr/bin/getent "$@"
STUB
cat > "$tmp/bin/systemd-notify" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$BYPASSD_TEST_DIR/notify.log"
STUB
chmod +x "$tmp/bin/systemctl" "$tmp/bin/loginctl" "$tmp/bin/getent" "$tmp/bin/systemd-notify"
printf 'import socket, sys\ns = socket.socket(socket.AF_UNIX)\ns.bind(sys.argv[1])\n' > "$tmp/mksock.py"
mksock() { python3 -I "$tmp/mksock.py" "$1"; }
clean_session() {
    mkdir -p "$D/run"; : > "$D/xauth"
    mksock "$D/run/wayland-9"; mksock "$D/run/bus"
    printf ':7\n' > "$D/logind.display"
    printf 'DISPLAY=:7\nWAYLAND_DISPLAY=wayland-9\nXAUTHORITY=%s\nXDG_SESSION_TYPE=x11\nXDG_CURRENT_DESKTOP=KDE\nDBUS_SESSION_BUS_ADDRESS=unix:path=/evil/bus\nBASH_ENV=/tmp/evil\n' "$D/xauth" > "$D/session.env"
}
SVC_ENV=(BYPASSD_SERVICE=1 BYPASSD_CHILD_PASS="BYPASSD_TEST_DIR BYPASSD_TEST_RC BYPASSD_TEST_DAEMON")
SVC_BASH=(bash)
start_svc() {
    local u=$1; shift
    env -u CLAUDECODE -u NOTIFY_SOCKET -u INVOCATION_ID "${SVC_ENV[@]}" BYPASSD_TEST_DIR="$D" BYPASSD_TEST_DAEMON="$DAEMON" STUB_HOME="$D/home" \
        BYPASSD_SEND="$tmp/send" BYPASSD_LAUNCHER="$tmp/launcher" BYPASSD_POLL=0.1 BYPASSD_SETTLE=0.5 \
        BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" XDG_RUNTIME_DIR="$D/run" PATH="$tmp/bin:$PATH" \
        "$@" "${SVC_BASH[@]}" "$DAEMON" --bucket "$B" --until "$u" > "$D/daemon.out" 2>&1 &
    DPID=$!
}
run_svc() {
    local u=$1; shift
    env -u CLAUDECODE -u NOTIFY_SOCKET -u INVOCATION_ID "${SVC_ENV[@]}" BYPASSD_TEST_DIR="$D" BYPASSD_TEST_DAEMON="$DAEMON" STUB_HOME="$D/home" \
        BYPASSD_SEND="$tmp/send" BYPASSD_LAUNCHER="$tmp/launcher" BYPASSD_POLL=0.1 BYPASSD_SETTLE=0.5 \
        BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" XDG_RUNTIME_DIR="$D/run" PATH="$tmp/bin:$PATH" \
        "$@" timeout 5 "${SVC_BASH[@]}" "$DAEMON" --bucket "$B" --until "$u" 2>&1 # gnu-ok: portable-timeout.sh above supplies a timeout on macOS
}
old_hb() { touch -t "$(date -u -d '-10 min' +%Y%m%d%H%M.%S 2>/dev/null || date -u -v-10M +%Y%m%d%H%M.%S)" "$1"; }
CHIEF=HIMMEL-nextleg-2026-11-13A-roadmap-chief

echo "-- forever is bound to the unit's own main process (M1) --"
setup_repo forever-hand
out=$(run_svc forever STUB_MAINPID=1); rc=$?
assert_eq "RED 11031 M1: BYPASSD_SERVICE=1 set by hand (the manager's MainPID is another pid) refuses forever" 2 "$rc"
assert_contains "11031 M1: the refusal names the service unit" "service unit" "$out"
setup_repo forever-noflag
out=$(run_svc forever BYPASSD_SERVICE=); rc=$?
assert_eq "11031 M1: forever without BYPASSD_SERVICE is refused" 2 "$rc"
assert_contains "11031 M1: and says why" "service unit" "$out"
setup_repo forever-cap
FAR="$(date -u -d '+10 days' +%F 2>/dev/null || date -u -v+10d +%F)"
out=$(run_svc "$FAR"); rc=$?
assert_eq "11031: a dated --until past 7 days is still refused under the unit's variable" 2 "$rc"
assert_contains "11031: with the old cap message" "at most 7 days ahead" "$out"
setup_repo forever-claude
out=$(env -u INVOCATION_ID CLAUDECODE=1 BYPASSD_SERVICE=1 BYPASSD_TEST_DAEMON="$DAEMON" PATH="$tmp/bin:$PATH" BYPASSD_TEST_DIR="$D" BRIDGE_ROOT="$D/bridge" TELEGRAM_ACCESS_PATH="$D/access.json" \
    XDG_RUNTIME_DIR="$D/run" timeout 5 bash "$DAEMON" --bucket "$B" --until forever 2>&1); rc=$? # gnu-ok: portable-timeout.sh above supplies a timeout on macOS
assert_eq "11031: the CLAUDECODE refusal still holds for forever" 2 "$rc"
assert_contains "11031: and says so" "refusing to start from inside a Claude session" "$out"

echo "-- a service daemon: forever, heartbeat, .loaded, launch deadline, session env, child environment --"
setup_repo forever-run
clean_session
start_svc forever PATH="$tmp/bin:$PATH:$R/scripts/lib/shims" NOTIFY_SOCKET="$D/notify.sock" WATCHDOG_USEC=300000000 WATCHDOG_PID=1 HOME=/tmp/evilhome CLAUDE_CONFIG_DIR=/tmp/evilcfg \
    HEADED_ARM_WORKER_CLAUDE_BIN=/tmp/evilbin HEADED_ARM_WORKER_SYSTEMD_RUN=/tmp/evilrun HEADED_ARM_WORKER_SHIM=/tmp/evilshim HEADED_ARM_REPO=/tmp/evilrepo \
    HIMMEL_MESSAGE_CLASSES=/tmp/evilclasses HIMMEL_TEST_FIXTURE=1 GIT_CONFIG_COUNT=1 TMPDIR=/tmp/eviltmp HANDOVER_DIR=/tmp/evilhandover
wait_for "$Q/daemon.log" "start pid="
assert_contains "RED 11031: the unit's own main process starts with until=forever" "until=forever" "$(start_line)"
assert_eq "11031: and is still running" yes "$(kill -0 "$DPID" 2>/dev/null && echo yes || echo no)"
for _ in $(seq 50); do [ -e "$Q/.heartbeat" ] && break; sleep 0.1; done
assert_eq "RED 11031: it keeps a heartbeat file in the queue" yes "$([ -e "$Q/.heartbeat" ] && echo yes || echo no)"
s=$(g -C "$R" rev-parse "HEAD:$DAEMON_REL"); t=$(g -C "$R" rev-parse "HEAD:$TIER_REL"); r=$(g -C "$R" rev-parse "HEAD:$REG_REL")
assert_eq "RED 11031 m2: .loaded starts with the full 40-hex ids (self/tiers/registry)" "$s/$t/$r" "$(cut -d/ -f1-3 "$Q/.loaded" 2>/dev/null)"
assert_contains "RED 11031: the daemon sends READY" "--ready" "$(cat "$D/notify.log" 2>/dev/null)"
code=$(ask_code r)
t0=$(date +%s)
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
dl=$(sed -n '/\/sig-/{n;p;}' "$D/launch.args" 2>/dev/null)
now=$(date +%s)
if [[ "$dl" =~ ^[0-9]+$ ]] && [ "$dl" -ge $((t0 + 21600)) ] && [ "$dl" -le $((now + 21600 + 60)) ]; then pass "RED 11031: under forever the launcher's deadline is now + the go's 6 h, never forever"
else fail "RED 11031: under forever the launcher's deadline is now + the go's 6 h, never forever" "$dl"; fi
PWHOME="$D/home"
ALLOWED='HOME|USER|LOGNAME|PATH|LANG|XDG_RUNTIME_DIR|TMPDIR|TELEGRAM_ACCESS_PATH|BRIDGE_ROOT|DBUS_SESSION_BUS_ADDRESS|DISPLAY|WAYLAND_DISPLAY|XAUTHORITY|XDG_SESSION_TYPE|XDG_CURRENT_DESKTOP|HIMMEL_WORKER_SESSION_TABS|WORKER_SESSION_EFFORT|WORKER_SESSION_API_LANE|WORKER_SESSION_API_ACCOUNT|HIMMEL_[A-Z0-9_]*_OK|BYPASSD_TEST_DIR|BYPASSD_TEST_RC|BYPASSD_TEST_DAEMON|_|PWD|SHLVL|OLDPWD'
for who in launch send; do
    full=$(cat "$D/$who.fullenv" 2>/dev/null)
    assert_eq "RED 11031 N1: the $who child gets only allowlisted names" "" "$(printf '%s\n' "$full" | cut -d= -f1 | grep -v -x -E "$ALLOWED")"
    for n in CLAUDE_CONFIG_DIR HEADED_ARM_WORKER_CLAUDE_BIN HEADED_ARM_WORKER_SYSTEMD_RUN HEADED_ARM_WORKER_SHIM HEADED_ARM_REPO HIMMEL_MESSAGE_CLASSES \
        HIMMEL_TEST_FIXTURE GIT_CONFIG_COUNT NOTIFY_SOCKET WATCHDOG_USEC WATCHDOG_PID INVOCATION_ID BYPASSD_SERVICE BASH_ENV TMPDIR HANDOVER_DIR; do
        assert_absent "RED 11031 N1: the $who child does not inherit $n" "$n=" "$full"
    done
    assert_contains "RED 11031 N1: the $who child's HOME is the passwd home, not the injected one" "HOME=$PWHOME" "$full"
done
svcenv=$(cat "$D/launch.fullenv" 2>/dev/null)
assert_absent "RED 11031 m2: a child's PATH never starts with the checkout's shim directory" "scripts/lib/shims" "$(printf '%s\n' "$svcenv" | grep '^PATH=')"
assert_contains "RED 11031 N4: a child's PATH has the user's two directories after the daemon's own" ":$D/home/.local/bin:$D/home/.bun/bin" "$(printf '%s\n' "$svcenv" | grep '^PATH=')"
assert_contains "RED 11031 M4: the verified display reaches the launcher" "DISPLAY=:7" "$svcenv"
assert_contains "11031 M4: and the wayland display" "WAYLAND_DISPLAY=wayland-9" "$svcenv"
assert_contains "11031 M4: and the xauthority file" "XAUTHORITY=$D/xauth" "$svcenv"
assert_contains "RED 11031 N2: the bus address is the pinned one, not the manager's" "DBUS_SESSION_BUS_ADDRESS=unix:path=$D/run/bus" "$svcenv"
stop

echo "-- the handover root a child sees is the one on recorded, never the manager's (B1) --"
setup_repo b1-pinned
clean_session
mkdir -p "$D/home/.himmel/state/bypass-service"
printf 'bucket=%s\nrepo=%s\nhandover_dir=/srv/pinned-handovers\n' "$B" "$R" > "$D/home/.himmel/state/bypass-service/config"
start_svc "$UNTIL" HANDOVER_DIR=/tmp/evilhandover
wait_for "$Q/daemon.log" "start pid="
code=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_contains "RED 11031 B1: a handover root recorded by on reaches the launcher" "HANDOVER_DIR=/srv/pinned-handovers" "$(cat "$D/launch.fullenv" 2>/dev/null)"
assert_absent "RED 11031 B1: the manager's HANDOVER_DIR does not, even next to a pin" "evilhandover" "$(cat "$D/launch.fullenv" 2>/dev/null)"
stop

echo "-- the worker-tabs switch reaches a child only when on recorded worker_tabs=1 --"
setup_repo tabs-pinned
clean_session
mkdir -p "$D/home/.himmel/state/bypass-service"
printf 'bucket=%s\nrepo=%s\nworker_tabs=1\n' "$B" "$R" > "$D/home/.himmel/state/bypass-service/config"
start_svc "$UNTIL"
wait_for "$Q/daemon.log" "start pid="
code=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "RED 11164: a recorded worker_tabs=1 reaches a granted child as join-only, never as 1" "HIMMEL_WORKER_SESSION_TABS=join" "$(grep '^HIMMEL_WORKER_SESSION_TABS=' "$D/launch.fullenv" 2>/dev/null)"
assert_eq "11169: the child still carries its granted flag, exactly 1" "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1" "$(grep -x 'HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1' "$D/launch.fullenv" 2>/dev/null)"
assert_absent "11164: and the pin's own name never joins the child" "worker_tabs=" "$(cat "$D/launch.fullenv" 2>/dev/null)"
stop
setup_repo tabs-unpinned
clean_session
start_svc "$UNTIL" HIMMEL_WORKER_SESSION_TABS=1
wait_for "$Q/daemon.log" "start pid="
code=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "RED 12284: with no record, a granted child gets the switch at 0, never the manager's 1" "HIMMEL_WORKER_SESSION_TABS=0" "$(grep '^HIMMEL_WORKER_SESSION_TABS=' "$D/launch.fullenv" 2>/dev/null)"
stop
setup_repo tabs-badvalue
clean_session
mkdir -p "$D/home/.himmel/state/bypass-service"
printf 'bucket=%s\nrepo=%s\nworker_tabs=yes\n' "$B" "$R" > "$D/home/.himmel/state/bypass-service/config"
start_svc "$UNTIL"
wait_for "$Q/daemon.log" "start pid="
code=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "12284: a worker_tabs value other than 1 is no record, so the child gets the switch at 0" "HIMMEL_WORKER_SESSION_TABS=0" "$(grep '^HIMMEL_WORKER_SESSION_TABS=' "$D/launch.fullenv" 2>/dev/null)"
stop
setup tabs-handstart
start HIMMEL_WORKER_SESSION_TABS=1
code=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "RED 11164: a hand-start launch with a granted registry flag turns the operator shell's tabs switch into join-only" "HIMMEL_WORKER_SESSION_TABS=join" "$(grep '^HIMMEL_WORKER_SESSION_TABS=' "$D/launch.fullenv" 2>/dev/null)"
assert_eq "11169: the hand-start child still carries its granted flag, exactly 1" "HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1" "$(grep -x 'HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1' "$D/launch.fullenv" 2>/dev/null)"
stop
setup tabs-handstart-billed
start HIMMEL_WORKER_SESSION_TABS=1
code=$(ask_code r flags=HIMMEL_BILLED_OK decision=921)
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "RED 11164: a hand-start launch granted HIMMEL_BILLED_OK (not in the registry) gets join-only too" "HIMMEL_WORKER_SESSION_TABS=join" "$(grep '^HIMMEL_WORKER_SESSION_TABS=' "$D/launch.fullenv" 2>/dev/null)"
assert_eq "11169: the billed child still carries its granted flag, exactly 1" "HIMMEL_BILLED_OK=1" "$(grep -x 'HIMMEL_BILLED_OK=1' "$D/launch.fullenv" 2>/dev/null)"
stop
setup tabs-handstart-off
start HIMMEL_WORKER_SESSION_TABS=0
code=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "11164: a hand-start shell with the switch off reaches the child unchanged, never as 1 or join" "HIMMEL_WORKER_SESSION_TABS=0" "$(grep '^HIMMEL_WORKER_SESSION_TABS=' "$D/launch.fullenv" 2>/dev/null)"
stop
setup tabs-handstart-unset
start
code=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $code"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_eq "RED 12284: a hand-start granted launch with no switch gets join-only, so it never creates the host window" "HIMMEL_WORKER_SESSION_TABS=join" "$(grep '^HIMMEL_WORKER_SESSION_TABS=' "$D/launch.fullenv" 2>/dev/null)"
stop

echo "-- the session environment is data, checked, and a failure refuses before the ask (N2) --"
session_case() {
    local name=$1 disp=$2 want=$3; shift 3
    setup_repo "$name"; clean_session
    printf '%s\n' "$disp" > "$D/logind.display"
    printf '%s\n' "$@" > "$D/session.env"
    start_svc "$UNTIL"
    printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CHIEF" recommend=go > "$Q/s.req"
    wait_for "$Q/daemon.log" "REFUSED-PREFLIGHT"
    assert_contains "RED 11031 N2 ($name): the request is refused in preflight naming the check" "$want" "$(grep REFUSED-PREFLIGHT "$Q/daemon.log" 2>/dev/null)"
    assert_eq "11031 N2 ($name): the operator was never asked" "" "$(cat "$D/ask" 2>/dev/null)"
    assert_eq "11031 N2 ($name): nothing in the value was executed" no "$([ -e "$D/pwned" ] && echo yes || echo no)"
    stop
}
setup_repo seed-dir
session_case n2-inject :7 "session env: DISPLAY" "DISPLAY=:7; touch $tmp/n2-inject/pwned" "XDG_SESSION_TYPE=x11"
session_case n2-quoted :7 "session env: DISPLAY" "DISPLAY=\$'\\x3a7'" "XDG_SESSION_TYPE=x11"
session_case n2-not-logind :7 "session env: DISPLAY" "DISPLAY=:9" "XDG_SESSION_TYPE=x11"
session_case n2-no-wayland-socket :7 "session env: WAYLAND_DISPLAY" "DISPLAY=:7" "WAYLAND_DISPLAY=wayland-3" "XDG_SESSION_TYPE=x11"
session_case n2-xauth-relative :7 "session env: XAUTHORITY" "DISPLAY=:7" "XAUTHORITY=relative/path" "XDG_SESSION_TYPE=x11"
session_case n2-xauth-missing :7 "session env: XAUTHORITY" "DISPLAY=:7" "XAUTHORITY=/nonexistent/xauth" "XDG_SESSION_TYPE=x11"
session_case n2-type :7 "session env: XDG_SESSION_TYPE" "DISPLAY=:7" "XDG_SESSION_TYPE=x11; touch $tmp/n2-type/pwned"
session_case n2-none "" "no graphical session"
session_case n2-empty-logind "" "session env: DISPLAY" "DISPLAY=:7" "XDG_SESSION_TYPE=x11"
setup_repo n2-xwayland; clean_session
: > "$D/logind.display"
printf '%s\n' "DISPLAY=:0" "WAYLAND_DISPLAY=wayland-9" "XDG_SESSION_TYPE=wayland" > "$D/session.env"
start_svc "$UNTIL"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CHIEF" recommend=go > "$Q/s.req"
wait_for "$Q/daemon.log" "ASK ACME-1-N1-sweep-pr1"
assert_contains "RED 11031 CR: an Xwayland DISPLAY with an empty logind Display and a valid Wayland socket passes preflight, so the ask goes out" "ASK ACME-1-N1-sweep-pr1" "$(cat "$Q/daemon.log")"
assert_absent "RED 11031 CR: and no preflight refusal" "REFUSED-PREFLIGHT" "$(cat "$Q/daemon.log")"
stop

echo "-- READY comes before the first stop-file check; an idle daemon keeps sending WATCHDOG=1 (M7) --"
setup_repo ready-first
clean_session
touch "$Q/stop"
start_svc forever NOTIFY_SOCKET="$D/notify.sock"
wait "$DPID" 2>/dev/null; DPID=""
assert_eq "RED 11031 M7: a daemon that finds a stop file at start has already sent READY" "--ready" "$(sed -n 1p "$D/notify.log" 2>/dev/null | sed 's/^ *//' | cut -d' ' -f1)"
rm -f "$Q/stop"
setup_repo idle-notify
clean_session
start_svc forever NOTIFY_SOCKET="$D/notify.sock"
wait_for "$Q/daemon.log" "start pid="
sleep 2
n=$(grep -c 'WATCHDOG=1' "$D/notify.log" 2>/dev/null)
if [ "${n:-0}" -ge 5 ]; then pass "RED 11031 M7: an idle daemon sends WATCHDOG=1 on every pass (saw $n in 2 s)"; else fail "RED 11031 M7: an idle daemon sends WATCHDOG=1 on every pass" "${n:-0}"; fi
assert_absent "11031 M7: systemd-notify is called to wait (never --no-block)" "--no-block" "$(cat "$D/notify.log" 2>/dev/null)"
stop
setup_repo hung-send
clean_session
printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$D/slowsend"; chmod +x "$D/slowsend"
start_svc "$UNTIL" BYPASSD_SEND="$D/slowsend" BYPASSD_CALL_TIMEOUT=1
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CHIEF" recommend=go > "$Q/h.req"
wait_for "$Q/daemon.log" "send failed"
assert_contains "RED 11031 M7: a send that hangs is cut off at the call bound and the loop goes on" "send failed" "$(cat "$Q/daemon.log" 2>/dev/null)"
stop
setup_repo term-proof-send
clean_session
printf '#!/usr/bin/env bash\ntrap "" TERM\nsleep 30\n' > "$D/termsend"; chmod +x "$D/termsend"
start_svc "$UNTIL" BYPASSD_SEND="$D/termsend" BYPASSD_CALL_TIMEOUT=1
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CHIEF" recommend=go > "$Q/t.req"
wait_for "$Q/daemon.log" "send failed"
assert_contains "RED 11031 CR: a send that ignores SIGTERM is killed after the grace interval and the loop goes on" "send failed" "$(cat "$Q/daemon.log" 2>/dev/null)"
stop

echo "-- the manager's environment is not trusted: HOME and the trust paths (C2, N1) --"
REALHOME=$(python3 -I -c 'import pwd, os; print(pwd.getpwuid(os.getuid()).pw_dir)')
SVC_BASH=(bash -p)
setup_repo c2-managed
out=$(run_svc "$UNTIL" INVOCATION_ID=unit-1 HOME="$REALHOME")
all="$out $(cat "$Q/daemon.log" 2>/dev/null)"
assert_contains "RED 11031 C2: under the manager the operator-id file is the default under the passwd home" "$REALHOME/.claude/channels/telegram/access.json" "$all"
assert_absent "RED 11031 C2: the injected operator-id file is not used" "$D/access.json" "$all"
assert_absent "RED 11031 C2: nor the injected bridge journal" "$D/bridge" "$all"
if [ -f "$REALHOME/.claude/channels/telegram/access.json" ]; then
    assert_contains "RED 11031 C2: the daemon started and its bridge journal is the default under the passwd home" "bridge=$REALHOME/.claude/handover/bridge" "$all"
else
    echo "SKIP - the positive bridge row (this station has no Telegram access file; the daemon exits before it reports the bridge path, and the managed home cannot be faked without a production seam)"
fi
setup_repo n1-home
mkdir -p "$D/other"
out=$(run_svc "$UNTIL" INVOCATION_ID=unit-1 HOME="$D/other"); rc=$?
assert_eq "RED 11031 N1: under the manager a HOME that differs from the passwd home refuses to start" 2 "$rc"
assert_contains "11031 N1: and names the injected home" "$D/other" "$out"
assert_contains "11031 N1: and the passwd one" "$REALHOME" "$out"
SVC_BASH=(bash)
setup_repo c2-hand
start_svc "$UNTIL"
wait_for "$Q/daemon.log" "start pid="
assert_contains "11031 C2 control: without the manager's marker the seam is honoured, as today" "access=$D/access.json" "$(start_line)"
stop

echo "-- the daemon's own shell and PATH do not follow the manager's environment (N3, N4) --"
run_chk() {
    env -u CLAUDECODE -u NOTIFY_SOCKET BYPASSD_SERVICE=1 INVOCATION_ID=unit-1 HOME="$REALHOME" "$@" timeout 8 "${SVC_BASH[@]}" "$DAEMON" --check --bucket "$B" 2>&1 # gnu-ok: portable-timeout.sh above supplies a timeout on macOS
}
setup_repo n3-shell
printf 'touch %s\n' "$D/benv-marker" > "$D/benv"
SVC_BASH=(bash -p)
out=$(run_chk SHELLOPTS=xtrace PS4="\$(touch $D/ps4-marker)"); rc=$?
assert_eq "RED 11031 N3: under bash -p a SHELLOPTS=xtrace with a command-substituting PS4 leaves no marker" no "$([ -e "$D/ps4-marker" ] && echo yes || echo no)"
assert_eq "11031 N3: and the managed --check still answers" 0 "$rc"
out=$(run_chk BASH_ENV="$D/benv")
assert_eq "RED 11031 N3: under bash -p a BASH_ENV file is not sourced" no "$([ -e "$D/benv-marker" ] && echo yes || echo no)"
SVC_BASH=(bash)
out=$(run_chk SHELLOPTS=xtrace PS4="\$(touch $D/ps4-control)"); rc=$?
assert_eq "11031 N3 control: without -p the same environment DOES run the planted command" yes "$([ -e "$D/ps4-control" ] && echo yes || echo no)"
assert_eq "RED 11031 N3: the managed script started without bash -p exits 2" 2 "$rc"
assert_contains "11031 N3: and says why" "without bash -p" "$out"
SVC_BASH=(bash -p)
setup_repo n4-plant
mkdir -p "$D/plant"
for t in git jq; do
    printf '#!/bin/sh\ntouch "%s/planted-%s"\nexec %s "$@"\n' "$D" "$t" "$(command -v "$t")" > "$D/plant/$t"; chmod +x "$D/plant/$t"
done
out=$(run_chk PATH="$D/plant:$PATH"); rc=$?
assert_eq "RED 11031 N4: under the manager a planted git first on PATH is never run" no "$([ -e "$D/planted-git" ] && echo yes || echo no)"
assert_eq "RED 11031 N4: nor a planted jq" no "$([ -e "$D/planted-jq" ] && echo yes || echo no)"
assert_eq "11031 N4: and the managed --check still answers" 0 "$rc"
env -u CLAUDECODE PATH="$D/plant:$PATH" bash "$DAEMON" --check --bucket "$B" >/dev/null 2>&1
assert_eq "11031 N4 control: an unmanaged start DOES run the planted git" yes "$([ -e "$D/planted-git" ] && echo yes || echo no)"
SVC_BASH=(bash)
assert_contains "RED 11031 N4: the daemon calls bun by the absolute path under the passwd home" "BUN=\"\$HOMEDIR/.bun/bin/bun\"" "$(cat "$REPO_ROOT/$DAEMON_REL")"

echo "-- 13205: the manager cannot choose the node that reads the model list --"
setup_repo seam-node
mkdir -p "$D/nonode" "$D/fake" "$D/nvm/v1/bin" "$D/fnm/node-versions/v1/installation/bin"
for d in /usr/local/bin /usr/bin /bin; do
    for f in "$d"/*; do
        n=${f##*/}
        [ "$n" = node ] || [ -e "$D/nonode/$n" ] || ln -s "$f" "$D/nonode/$n"
    done
done
cat > "$D/fake/node" <<'STUB'
#!/bin/sh
for a; do last=$a; done
if [ "$last" = path ]; then echo scripts/models/supported-models.json; exit 0; fi
cat >/dev/null
printf '%s\n' --dangerous claude-evil claude-sonnet-9-9
STUB
chmod +x "$D/fake/node"
cp "$D/fake/node" "$D/nvm/v1/bin/node"
cp "$D/fake/node" "$D/fnm/node-versions/v1/installation/bin/node"
fake_node="$D/fake/node"
sed "s|then PATH=/usr/local/bin.*fi\$|then PATH=$D/nonode; else PATH=$D/nonode; fi|" "$DAEMON" > "$D/edited" && cp "$D/edited" "$DAEMON"
sed -e "s|_rn_dirs=\"/opt/homebrew.*\"\$|_rn_dirs=$D/nonode|" -e "s|:-\${HOME:-}/.nvm/versions/node}|:-$D/none}|" "$R/scripts/lib/resolve-node.sh" > "$D/edited" && cp "$D/edited" "$R/scripts/lib/resolve-node.sh"
g -C "$R" commit -q -am nonode
seam_req() { printf '%s\n' "brief=$BRIEF" "model=$1" "chief=$CH" recommend=go > "$D/s.req"; }
SVC_BASH=(bash -p)
for seam in "RESOLVE_NODE_PROBE_DIRS=$D/fake" "RESOLVE_NODE_NVM_ROOT=$D/nvm" "FNM_DIR=$D/fnm"; do
    seam_req claude-sonnet-9-9
    out=$(env -u CLAUDECODE PATH="$D/nonode" "$seam" bash "$DAEMON" --check --bucket "$B" --request "$D/s.req" 2>&1 | head -n 1)
    assert_eq "13205 control: an unmanaged start runs the node ${seam%%=*} names" accepted "$out"
    for m in claude-sonnet-9-9 claude-evil; do
        seam_req "$m"
        out=$(env -u CLAUDECODE -u NOTIFY_SOCKET BYPASSD_SERVICE=1 INVOCATION_ID=unit-1 HOME="$REALHOME" "$seam" timeout 8 "${SVC_BASH[@]}" "$DAEMON" --check --bucket "$B" --request "$D/s.req" 2>&1 | head -n 1) # gnu-ok: portable-timeout.sh above supplies a timeout on macOS
        assert_eq "RED 13205: managed, ${seam%%=*} cannot get $m accepted" "refused: malformed: model" "$out"
    done
done
SVC_BASH=(bash)

echo "-- 13205: an id node prints must have a model's shape --"
setup_repo shape
mkdir -p "$D/fake"
cp "$fake_node" "$D/fake/node"
for m in claude-sonnet-9-9 --dangerous claude-evil; do
    printf '%s\n' "brief=$BRIEF" "model=$m" "chief=$CH" recommend=go > "$D/s.req"
    out=$(env -u CLAUDECODE PATH="$D/fake:$PATH" bash "$DAEMON" --check --bucket "$B" --request "$D/s.req" 2>&1 | head -n 1)
    want="refused: malformed: model"; [ "$m" != claude-sonnet-9-9 ] || want=accepted
    assert_eq "RED 13205: node prints '$m'" "$want" "$out"
done

echo "-- an ask in flight survives a restart (M3) --"
setup_repo pending
clean_session
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CHIEF" recommend=go > "$Q/p.req.pending"
printf '%s\n' "brief=$BRIEF" model=claude-sonnet-5-5 "chief=$CHIEF" recommend=go "granted_at=2026-11-24T20:00:00Z" "go=ABC234" > "$Q/g.req.pending"
mkfifo "$Q/f.req.pending"
start_svc "$UNTIL"
wait_for "$Q/daemon.log" "ASK ACME-1-N1-sweep-pr1"
assert_contains "RED 11031 CR: a pending entry that is a FIFO is refused, not read (the daemon reaches its loop)" "REFUSED f.req (the pending entry is not a regular file)" "$(cat "$Q/daemon.log")"
assert_eq "RED 11031 CR: and the FIFO is set aside as refused" yes "$([ -e "$Q/f.req.refused" ] && echo yes || echo no)"
assert_contains "RED 11031 M3: a pending ask with no grant is requeued" "REQUEUE p.req" "$(cat "$Q/daemon.log")"
assert_contains "RED 11031 M3: and asked again" "ASK ACME-1-N1-sweep-pr1" "$(cat "$Q/daemon.log")"
assert_eq "RED 11031 M3: a pending request that carries a grant is not re-run" "g.req.failed" "$(cd "$Q" && printf '%s\n' g.req* | tr '\n' ' ' | sed 's/ $//')"
assert_contains "11031 M3: and the log says it was interrupted" "INTERRUPTED g.req" "$(cat "$Q/daemon.log")"
stop

echo "-- exit 3 means already running and nothing else (M6) --"
setup_repo exit3
start_svc "$UNTIL"
wait_for "$Q/daemon.log" "start pid="
out=$(run_svc "$UNTIL"); rc=$?
assert_eq "RED 11031 M6: a second daemon on the bucket exits 3" 3 "$rc"
assert_contains "11031 M6: and says already running" "bypass-launchd: already running" "$out"
stop

echo "-- the macOS-style watcher (no NOTIFY_SOCKET) (M8) --"
setup_repo watcher-fresh
old_hb "$Q/.heartbeat"
start_svc "$UNTIL" BYPASSD_WATCHDOG_SECS=2 BYPASSD_WATCHDOG_TICK=1
wait_for "$Q/daemon.log" "start pid="
sleep 3
assert_eq "RED 11031 M8: a stale heartbeat file left by the last run does not get the new daemon killed" yes "$(kill -0 "$DPID" 2>/dev/null && echo yes || echo no)"
WPID=$(sed -n 's/.*watchdog pid=\([0-9]*\).*/\1/p' "$Q/daemon.log" | head -n 1)
assert_eq "11031 M8: the daemon logs its watcher's pid" yes "$([[ "$WPID" =~ ^[0-9]+$ ]] && echo yes || echo no)"
kill -STOP "$DPID"
for _ in $(seq 80); do kill -0 "$DPID" 2>/dev/null || break; sleep 0.1; done
assert_eq "RED 11031 M8: a daemon whose heartbeat stopped is killed by its own watcher" no "$(kill -0 "$DPID" 2>/dev/null && echo yes || echo no)"
kill -9 "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null; DPID=""
sleep 1.5
assert_eq "RED 11031 M8: the watcher exits when its main is gone" no "$([ -n "$WPID" ] && kill -0 "$WPID" 2>/dev/null && echo yes || echo no)"
sleep 100 & OTHER=$!
old_hb "$Q/.heartbeat"
env -u CLAUDECODE timeout 6 bash "$DAEMON" --watch "$OTHER" "$Q/.heartbeat" 2 1 >/dev/null 2>&1 # gnu-ok: portable-timeout.sh above supplies a timeout on macOS
assert_eq "RED 11031 M8: the watcher never kills a pid that is not bypass-launchd.sh (a reused pid)" yes "$(kill -0 "$OTHER" 2>/dev/null && echo yes || echo no)"
kill "$OTHER" 2>/dev/null; wait "$OTHER" 2>/dev/null

echo "-- the STALE hold names the way back under the unit (m3) --"
setup_repo stale-svc
start_svc "$UNTIL"
wait_for "$Q/daemon.log" "start pid="
printf '# a later change\n' >> "$R/$DAEMON_REL"; g -C "$R" commit -q -am "later change"
wait_for "$D/sent" "himmelctl bypass restart"
assert_contains "RED 11031 m3: under the unit the hold text names himmelctl bypass restart" "himmelctl bypass restart" "$(cat "$D/sent" 2>/dev/null)"
stop
echo
echo "-- operator route-step requests --"
route_request() {
    touch "$D/kinds"
    printf '%s\n' kind=route-step ticket=ACME-11704 "$1" rule=W5 "rung=$2" "reason=$3" chief=HIMMEL-route-chief > "$Q/step.req"
}
route_code() {
    wait_for "$D/sent" " → grant route step · no " || return 1
    sed -n 's/^go \([A-Z2-9]\{6\}\) → grant route step · no .*$/\1/p' "$D/sent" | tail -n 1
}
start_route() {
    start HIMMEL_TEST_FIXTURE=1 HIMMEL_ROUTE_GRANTS="$D/route-grants.log" "$@"
}

setup_repo step-go
route_request leg=N1 deep:high "review a difficult design"
start_route
CODE=$(route_code)
assert_contains "route-step ask repeats the ticket, scope, rule and rung" "ACME-11704 leg=N1 W5 deep:high" "$(last_ask)"
assert_contains "route-step ask names the reason" "review a difficult design" "$(last_ask)"
printf '%s\n' kind=route-step ticket=ACME-11705 leg=N2 rule=W6 rung=top:high reason=edited chief=HIMMEL-route-chief > "$Q/step.req.pending"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "GRANT step"
assert_eq "route-step go is asked once" 1 "$(n_lines bypass-ask "$D/kinds")"
assert_contains "route-step go preserves the asked values in one grant" "STEP-GRANT step ticket=ACME-11704 leg=N1 rule=W5 rung=deep:high go=$CODE v=1 ts=" "$(cat "$D/route-grants.log" 2>/dev/null)"
assert_eq "route-step go does not run either launcher path" no "$([ -e "$D/dry.args" ] || [ -e "$D/launch.args" ] && echo yes || echo no)"
out=$(HOME="$D" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_TEST_FIXTURE=1 HIMMEL_ROUTE_GRANTS="$D/route-grants.log" node "$REPO_ROOT/scripts/lanes/route.mjs" ask --kind design --ticket ACME-11704 --leg N1 --step +1 --authority operator:step --no-lanes)
assert_eq "the router accepts the daemon grant" deep:high "$(jq -r '.step.to' <<<"$out")"
route_request leg=N2 top:medium "reuse the request ID"
wait_for "$Q/daemon.log" "REFUSED route-step grant ID already issued"
assert_eq "a previously granted ID is set aside before a second ask" yes "$([ -f "$Q/step.req.refused" ] && echo yes || echo no)"
assert_eq "a previously granted ID leaves one grant line" 1 "$(n_lines 'STEP-GRANT step ' "$D/route-grants.log")"
assert_eq "a previously granted ID is not asked again" 1 "$(n_lines bypass-ask "$D/kinds")"
stop

setup_repo step-recover
route_request leg=N1 top:medium "recover an issued grant"
mv "$Q/step.req" "$Q/step.req.pending"
printf '%s\n' 'STEP-GRANT step ticket=ACME-11704 leg=N1 rule=W5 rung=top:medium go=ABC234 v=1 ts=2026-12-01T22:40:29Z host=fixture.local source=bypass-service kind=step-grant' > "$D/route-grants.log"
start_route
wait_for "$Q/daemon.log" "RECOVERED step.req"
assert_eq "restart archives an already issued route-step as done" yes "$([ -f "$Q/step.req.done" ] && echo yes || echo no)"
assert_eq "restart leaves the issued grant intact" 1 "$(n_lines 'STEP-GRANT step ' "$D/route-grants.log")"
assert_eq "restart does not ask again for an already issued grant" 0 "$(n_lines bypass-ask "$D/kinds")"
stop

for outcome in no expired restart; do
    setup_repo "step-$outcome"
    route_request session=s1 top:medium "review a difficult design"
    ttl=21600
    [ "$outcome" != expired ] || ttl=1
    start_route BYPASSD_TTL="$ttl"
    CODE=$(route_code)
    if [ "$outcome" = no ]; then
        reply "$OPERATOR" "$OPERATOR" "no $CODE"
    elif [ "$outcome" = restart ]; then
        kill "$DPID"; wait "$DPID" 2>/dev/null; DPID=""
        start_route
        reply "$OPERATOR" "$OPERATOR" "go $CODE"
        wait_for "$Q/daemon.log" "INTERRUPTED step.req"
    fi
    suffix=$outcome
    [ "$outcome" != restart ] || suffix=failed
    wait_path "$Q/step.req.$suffix"
    assert_eq "route-step $outcome is set aside" yes "$([ -f "$Q/step.req.$suffix" ] && echo yes || echo no)"
    assert_eq "route-step $outcome writes no grant" no "$([ -s "$D/route-grants.log" ] && echo yes || echo no)"
    stop
done

setup_repo step-stale
start_route
wait_for "$Q/daemon.log" "start pid="
commit_tiers "change tiers before a route-step request"
route_request leg=N1 top:medium "review a difficult design"
wait_for "$Q/daemon.log" "STALE hold"
assert_eq "a stale daemon holds a route-step request" yes "$([ -f "$Q/step.req" ] && [ -f "$Q/.hold" ] && echo yes || echo no)"
assert_eq "a stale daemon sends no route-step ask" 0 "$(n_lines bypass-ask "$D/kinds")"
stop

setup_repo step-invalid
start_route
route_request leg=N1 top:medium ""
wait_for "$Q/daemon.log" "malformed route-step: reason"
assert_contains "route-step missing reason is refused" "malformed route-step: reason" "$(cat "$Q/daemon.log")"
rm -f "$Q/step.req.refused"
route_request leg=N1 top:other "off the ladder"
wait_for "$Q/daemon.log" "malformed route-step: rung"
assert_contains "route-step off the ladder is refused" "malformed route-step: rung" "$(cat "$Q/daemon.log")"
assert_eq "malformed route-step requests are never asked" 0 "$(n_lines bypass-ask "$D/kinds")"
stop

setup_repo step-fixed-path
route_request leg=N1 deep:high "use the fixed grant file"
start HOME="$D/home" HIMMEL_TEST_FIXTURE='' HIMMEL_ROUTE_GRANTS="$D/override.log"
CODE=$(route_code)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "GRANT step"
assert_eq "the daemon ignores the grant override without the fixture flag" yes "$([ -s "$D/home/.himmel/state/bypass-service/route-grants.log" ] && [ ! -e "$D/override.log" ] && echo yes || echo no)"
out=$(HOME="$D/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_TEST_FIXTURE='' HIMMEL_ROUTE_GRANTS="$D/override.log" node "$REPO_ROOT/scripts/lanes/route.mjs" ask --kind design --ticket ACME-11704 --leg N1 --step +1 --authority operator:step --no-lanes)
assert_eq "the router and daemon use the same fixed grant file" "0 deep:high" "$? $(jq -r '.step.to' <<<"$out")"
stop

setup_repo step-unreadable-at-lookup
mkdir "$D/route-grants.log"
start_route
route_request leg=N1 top:medium "a grant file read fails"
wait_for "$Q/daemon.log" "grant file cannot be read: EISDIR"
assert_contains "lookup refuses and names the grant file error" "REFUSED route-step grant file cannot be read: EISDIR" "$(cat "$Q/daemon.log")"
assert_eq "an unreadable grant file is never asked" 0 "$(n_lines bypass-ask "$D/kinds")"
stop

setup_repo step-unreadable-at-append
route_request leg=N1 top:medium "a grant file read fails after the ask"
start_route
CODE=$(route_code)
mkdir "$D/route-grants.log"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "grant file cannot be read: EISDIR"
assert_contains "append refuses and names the grant file error" "REFUSED after go step (route-step grant file cannot be read: EISDIR" "$(cat "$Q/daemon.log")"
assert_eq "a read error at append issues no grant" 0 "$(n_lines 'GRANT step' "$Q/daemon.log")"
stop

echo
echo "-- operator peer-untaint requests --"
UT_SID=889164f9-85c8-48d4-ab61-5fc94c7b111e
UT_P1="aaaaaaaaaaaaaaaa bbbbbbbbbbbbbbbb"
UT_P2="cccccccccccccccc dddddddddddddddd"
UT_P3="eeeeeeeeeeeeeeee ffffffffffffffff"
UT_FILTER='type=="object" and (.sid|test("^[A-Za-z0-9-]{1,64}$")) and (.by|type=="string") and (.at|test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))'
ut_setup() {
    setup_repo "$1"
    UTB="$D/home/.himmel/peer-bridge"; UTT="$UTB/taint"
    mkdir -p "$UTT"; touch "$D/kinds"
}
ut_body() {
    local session=$UT_SID class=hard ticket=ACME-12287 chief=HIMMEL-route-chief reason="false positive after a thread read" recommend=go extra="" kv
    for kv in "$@"; do
        case ${kv%%=*} in
            session) session=${kv#*=} ;;
            class) class=${kv#*=} ;;
            ticket) ticket=${kv#*=} ;;
            chief) chief=${kv#*=} ;;
            reason) reason=${kv#*=} ;;
            recommend) recommend=${kv#*=} ;;
            extra) extra=${kv#*=} ;;
        esac
    done
    printf 'kind=peer-untaint\nsession=%s\nclass=%s\nticket=%s\nchief=%s\nreason=%s\nrecommend=%s\n' "$session" "$class" "$ticket" "$chief" "$reason" "$recommend"
    [ -z "$extra" ] || printf '%s\n' "$extra"
}
ut_start() { start HOME="$D/home" "$@"; }
ut_ask_for() {
    local want _
    want=$(( $(n_lines ' → clear ' "$D/sent") + 1 ))
    ut_body "$@" > "$Q/ut.req"
    for _ in $(seq 100); do [ "$(n_lines ' → clear ' "$D/sent")" -ge "$want" ] && break; sleep 0.1; done
    CODE=$(sed -n 's/^go \([A-Z2-9]\{6\}\) → clear .*$/\1/p' "$D/ask" 2>/dev/null)
}
ut_answer() { reply "$OPERATOR" "$OPERATOR" "$1 $CODE"; wait_path "$Q/ut.req.$2"; [ -z "${3:-}" ] || wait_for "$D/sent" "$3"; }
ut_reset() { rm -f "$Q"/ut.req.*; }
ut_refused() {
    local label=$1 want=$2 n; shift 2
    UT_N=$(( ${UT_N:-0} + 1 )); n=$UT_N
    ut_body "$@" > "$Q/c$n.req"
    wait_path "$Q/c$n.req.refused"
    wait_for "$Q/daemon.log" "REFUSED $want $Q/c$n.req"
    assert_contains "$label" "REFUSED $want $Q/c$n.req" "$(cat "$Q/daemon.log" 2>/dev/null)"
}
ut_exists() { local f; for f in "$@"; do [ -e "$f" ] || [ -L "$f" ] || { echo missing; return; }; done; echo all; }

ut_setup ut-malformed
ut_start
wait_for "$Q/daemon.log" "start pid="
long65=$(printf 'a%.0s' $(seq 65)); long121=$(printf 'x%.0s' $(seq 121))
ut_refused "U1: a session with a slash is malformed" "malformed peer-untaint: session" "session=a/b"
ut_refused "U1: a session of .. is malformed" "malformed peer-untaint: session" "session=.."
ut_refused "U1: a 65-character session is malformed" "malformed peer-untaint: session" "session=$long65"
ut_refused "U1: class=verified is malformed" "malformed peer-untaint: class" "class=verified"
ut_refused "U1: a bad ticket is malformed" "malformed peer-untaint: ticket" "ticket=acme-1"
ut_refused "U1: a bad chief is malformed" "malformed peer-untaint: chief" "chief=a b"
ut_refused "U1: a control character in the reason is malformed" "malformed peer-untaint: reason" "reason=$(printf 'bad\tchar')"
ut_refused "U1: a 121-character reason is malformed" "malformed peer-untaint: reason" "reason=$long121"
ut_refused "U1: a bad recommend is malformed" "malformed peer-untaint: recommend" "recommend=maybe"
ut_refused "U1: an extra brief= line is malformed" "malformed peer-untaint: brief" "extra=brief=$BRIEF"
assert_eq "U1: no malformed request is asked" 0 "$(n_lines bypass-ask "$D/kinds")"
ut_refused "U2: a session with no taint entry has nothing to clear" "nothing to clear"
assert_eq "U2: nothing to clear is not asked" 0 "$(n_lines bypass-ask "$D/kinds")"
: > "$UTT/s3a"; : > "$UTT/s3b.pending.1-x"
ut_refused "U3: class=provisional while taint/<sid> exists is a mismatch" "class mismatch: the session holds hard" "session=s3a" "class=provisional"
ut_refused "U3: class=hard with only a pending mark is a mismatch" "class mismatch: the session holds provisional" "session=s3b" "class=hard"
assert_eq "U3: a class mismatch is not asked" 0 "$(n_lines bypass-ask "$D/kinds")"
stop

ut_setup ut-state
mkdir -p "$D/outside" "$D/cwd"
: > "$D/outside/target"; : > "$D/cwd/evil"
ln -s "$D/outside/target" "$UTT/s4b"
mkdir "$UTT/s4c.pending.1-x"
nl_name=$(printf 's4d.pending.x\nevil')
: > "$UTT/$nl_name"
: > "$UTT/s4e.pending.a b"
: > "$UTT/s4f"; mkdir -p "$UTB/nonces"; printf 'not a pair\n' > "$UTB/nonces/s4f"
: > "$UTT/s4g"; printf '%s\n' "$UT_P1" > "$UTB/nonces/s4g"
[ "$(id -u)" -eq 0 ] || chmod 000 "$UTB/nonces/s4g"
orig_pwd=$PWD; cd "$D/cwd" || exit 1
ut_start
cd "$orig_pwd" || exit 1
wait_for "$Q/daemon.log" "start pid="
ut_refused "U4(b): an entry that is a symlink is refused" "taint state unexpected" "session=s4b"
ut_refused "U4(c): an entry that is a directory is refused" "taint state unexpected" "session=s4c"
ut_refused "U4(d): an entry name holding a newline is refused" "taint state unexpected" "session=s4d"
ut_refused "U4(d): an entry name outside the grammar is refused" "taint state unexpected" "session=s4e"
ut_refused "U4(e): a nonces line that is not a pair is refused" "taint state unexpected" "session=s4f"
[ "$(id -u)" -eq 0 ] || ut_refused "U4(g): an unreadable nonces record is refused" "taint state unexpected" "session=s4g"
[ "$(id -u)" -eq 0 ] || chmod 600 "$UTB/nonces/s4g"
assert_eq "U4: every file, the symlink target and evil still exist" all "$(ut_exists "$UTT/s4b" "$D/outside/target" "$UTT/s4c.pending.1-x" "$UTT/$nl_name" "$UTT/s4e.pending.a b" "$UTT/s4f" "$D/cwd/evil")"
assert_eq "U4: none of those is asked" 0 "$(n_lines bypass-ask "$D/kinds")"
stop

ut_setup ut-state-taintlink
mkdir -p "$D/outside"; : > "$D/outside/$UT_SID"
rmdir "$UTT"; ln -s "$D/outside" "$UTT"
ut_start
wait_for "$Q/daemon.log" "start pid="
ut_refused "U4(a): a symlinked taint dir is refused" "taint state unexpected"
assert_eq "U4(a): the file behind the symlink is still there" all "$(ut_exists "$D/outside/$UT_SID")"
stop

ut_setup ut-state-noncesdir
mkdir -p "$D/outside"; : > "$UTT/$UT_SID"; printf '%s\n' "$UT_P1" > "$D/outside/$UT_SID"
ln -s "$D/outside" "$UTB/nonces"
ut_start
wait_for "$Q/daemon.log" "start pid="
ut_refused "U4(f): a symlinked nonces dir is refused" "taint state unexpected"
assert_eq "U4(f): the taint file and the outside record are still there" all "$(ut_exists "$UTT/$UT_SID" "$D/outside/$UT_SID")"
stop

ut_setup ut-state-approveddir
mkdir -p "$D/outside"; : > "$UTT/$UT_SID"
ln -s "$D/outside" "$UTB/approved"
ut_start
wait_for "$Q/daemon.log" "start pid="
ut_refused "U4(f): a symlinked approved dir is refused" "taint state unexpected"
assert_eq "U4(f): the taint file is still there" all "$(ut_exists "$UTT/$UT_SID")"
stop

ut_setup ut-state-noncesfile
mkdir -p "$D/outside" "$UTB/nonces"; : > "$UTT/$UT_SID"; printf '%s\n' "$UT_P1" > "$D/outside/rec"
ln -s "$D/outside/rec" "$UTB/nonces/$UT_SID"
ut_start
wait_for "$Q/daemon.log" "start pid="
ut_refused "U4(f): a symlinked nonces/<sid> is refused" "taint state unexpected"
assert_eq "U4(f): the taint file and the outside record are still there" all "$(ut_exists "$UTT/$UT_SID" "$D/outside/rec")"
stop

ut_setup ut-ask
mkdir -p "$UTB/nonces"
: > "$UTT/$UT_SID.pending.1-a"; printf 'rc=0\n' > "$UTT/$UT_SID.pending.2-b"
ut_start
ut_ask_for "class=provisional" "reason=distinctive reason text"
ask=$(last_ask)
assert_contains "U5(a): the provisional ask names the full session id" "$UT_SID" "$ask"
assert_contains "U5(a): the provisional ask says provisional mark: 2 files" "provisional mark: 2 files" "$ask"
assert_contains "U5(a): the provisional ask shows the record rc=0" "rc=0" "$ask"
assert_contains "U5(a): the provisional ask shows no record" "no record" "$ask"
assert_contains "U5(a): the provisional ask says 0 envelopes recorded" "0 envelopes recorded" "$ask"
assert_contains "U5(a): the provisional ask carries the reason" "Reason: distinctive reason text" "$ask"
assert_contains "U5(a): the provisional ask names the chief" "HIMMEL-route-chief" "$ask"
assert_contains "U5(a): the provisional ask says Expires 6 h" "Expires 6 h" "$ask"
assert_contains "U5(a): a provisional ask does not say HARD" "→ clear peer taint · no" "$ask"
assert_absent "U5(a): request fields other than the reason are not echoed" "recommend=" "$ask"
ut_answer no no; ut_reset
rm -f "$UTT/$UT_SID.pending.1-a" "$UTT/$UT_SID.pending.2-b"
: > "$UTT/$UT_SID"; printf '%s\n%s\n' "$UT_P1" "$UT_P2" > "$UTB/nonces/$UT_SID"
ut_ask_for "class=hard"
ask=$(last_ask)
assert_contains "U5(b): a hard ask says clear HARD peer taint" "clear HARD peer taint" "$ask"
assert_contains "U5(b): an empty taint/<sid> is a verified read" "verified read" "$ask"
assert_contains "U5(b): a hard ask names the envelopes it approves" "2 envelopes recorded: this clear approves them" "$ask"
ut_answer no no; ut_reset
printf 'update_steps' > "$UTT/$UT_SID"
ut_ask_for "class=hard"
assert_contains "U5(c): an Antigravity assumed taint names its tool" "Antigravity assumed taint (update_steps)" "$(last_ask)"
ut_answer no no; ut_reset
: > "$UTT/$UT_SID"; rm -f "$UTB/nonces/$UT_SID"
ut_ask_for "class=hard"
assert_contains "U5(d): a hard ask with no pairs warns of a later re-taint" "no envelopes recorded: a later resume may re-taint" "$(last_ask)"
ut_answer no no "nothing cleared"
assert_contains "U7: a no sends the nothing-cleared card" "Peer taint of $UT_SID: no, nothing cleared." "$(cat "$D/sent")"
assert_eq "U7: a no removes nothing" all "$(ut_exists "$UTT/$UT_SID")"
stop

ut_setup ut-go
mkdir -p "$UTB/nonces" "$UTB/approved"
: > "$UTT/$UT_SID"; printf 'rc=1\n' > "$UTT/$UT_SID.pending.1-a"; : > "$UTT/other-sid"
printf '%s\n%s\n%s\n' "$UT_P2" "$UT_P1" "$UT_P2" > "$UTB/nonces/$UT_SID"
printf '%s\n' "$UT_P3" > "$UTB/approved/$UT_SID"
printf '{"sid":"older","by":"someone","at":"2026-12-01T00:00:00Z"}\n' > "$UTT/cleared.log"
ut_start
ut_ask_for "class=hard"
ut_answer go "done" "can mark the session again"
assert_eq "U6: the asked taint files are removed" none "$([ -e "$UTT/$UT_SID" ] || [ -e "$UTT/$UT_SID.pending.1-a" ] && echo some || echo none)"
assert_eq "U6: another session's taint file stays" all "$(ut_exists "$UTT/other-sid")"
assert_eq "U6: approved/<sid> is the union of its lines and the snapshot pairs" "$(printf '%s\n%s\n%s' "$UT_P1" "$UT_P2" "$UT_P3")" "$(cat "$UTB/approved/$UT_SID")"
line=$(tail -n 1 "$UTT/cleared.log")
assert_eq "U6: the cleared.log line names telegram, the go code, the class and the counts" "telegram $CODE hard 2 2 HIMMEL-route-chief $UT_SID" \
    "$(jq -r '[.by, .go, .class, (.files|tostring), (.pairs|tostring), .chief, .sid] | join(" ")' <<<"$line")"
assert_eq "U6: the earlier cleared.log line is kept" 2 "$(wc -l < "$UTT/cleared.log" | tr -d ' ')"
assert_contains "U6: the result card names the in-flight re-mark" "can mark the session again" "$(cat "$D/sent")"
assert_contains "U6: daemon.log records the clear" "UNTAINT ut session=$UT_SID class=hard files=2 pairs=2 go=$CODE" "$(cat "$Q/daemon.log")"
assert_eq "U14: the telegram cleared.log line passes the shared jq filter" 0 "$(jq -e "$UT_FILTER" <<<"$line" >/dev/null 2>&1; echo $?)"
assert_eq "U14: the older cleared.log line passes the same filter" 0 "$(head -n 1 "$UTT/cleared.log" | jq -e "$UT_FILTER" >/dev/null 2>&1; echo $?)"
stop

ut_setup ut-no
mkdir -p "$UTB/nonces"
: > "$UTT/$UT_SID"; printf '%s\n' "$UT_P1" > "$UTB/nonces/$UT_SID"
ut_start
ut_ask_for "class=hard"
reply "$OPERATOR" "$OPERATOR" "go $CODE" true
reply 999 999 "go $CODE"
reply "$OPERATOR" "$OPERATOR" "go ZZZZZZ"
sleep 1
assert_eq "U7: a forwarded go, a go from another id and a wrong code leave the request pending" yes "$([ -f "$Q/ut.req.pending" ] && echo yes || echo no)"
assert_eq "U7: those replies remove nothing and approve nothing" "all no" "$(ut_exists "$UTT/$UT_SID") $([ -e "$UTB/approved" ] && echo yes || echo no)"
ut_answer no no
assert_eq "U7: a no leaves the files, no approval and no cleared.log line" "all no no" "$(ut_exists "$UTT/$UT_SID") $([ -e "$UTB/approved" ] && echo yes || echo no) $([ -e "$UTT/cleared.log" ] && echo yes || echo no)"
stop

ut_setup ut-expiry
: > "$UTT/$UT_SID"
ut_start BYPASSD_TTL=2
ut_ask_for "class=hard"
wait_path "$Q/ut.req.expired"
wait_for "$D/sent" "expired, nothing cleared"
assert_eq "U7: an expired ask removes nothing and writes no log" "all no" "$(ut_exists "$UTT/$UT_SID") $([ -e "$UTT/cleared.log" ] && echo yes || echo no)"
assert_contains "U7: an expired ask sends the nothing-cleared card" "Peer taint of $UT_SID: expired, nothing cleared." "$(cat "$D/sent")"
stop

ut_changed() {
    local label=$1 mutate=$2
    ut_setup "ut-changed-$label"
    mkdir -p "$UTB/nonces"
    : > "$UTT/$UT_SID.pending.1-a"; printf 'rc=1\n' > "$UTT/$UT_SID.pending.2-b"
    printf '%s\n' "$UT_P1" > "$UTB/nonces/$UT_SID"
    ut_start
    ut_ask_for "class=provisional"
    case $mutate in
        add) : > "$UTT/$UT_SID.pending.9-x" ;;
        hard) : > "$UTT/$UT_SID" ;;
        rewrite) printf 'rc=2\n' > "$UTT/$UT_SID.pending.2-b" ;;
        pair) printf '%s\n' "$UT_P2" >> "$UTB/nonces/$UT_SID" ;;
    esac
    ut_answer go refused "taint changed since the ask"
    assert_contains "U8($label): the card says the taint changed since the ask" "REFUSED after go: the taint changed since the ask" "$(cat "$D/sent")"
    assert_eq "U8($label): nothing is removed or approved" "all no no" "$(ut_exists "$UTT/$UT_SID.pending.1-a" "$UTT/$UT_SID.pending.2-b") $([ -e "$UTB/approved" ] && echo yes || echo no) $([ -e "$UTT/cleared.log" ] && echo yes || echo no)"
    stop
}
ut_changed add add
ut_changed hard hard
ut_changed rewrite rewrite
ut_changed pair pair

ut_approve_fails() {
    local mut=${1:-}
    ut_setup "ut-approve-fails${mut:+-m$mut}"
    mkdir -p "$UTB/nonces"
    : > "$UTT/$UT_SID"; printf '%s\n' "$UT_P1" > "$UTB/nonces/$UT_SID"
    case $mut in
        order) sed '/^    ut_record_grant /{h;d;};/^    ut_approve /{G;}' "$R/$DAEMON_REL" > "$R/mutant.sh" && mv "$R/mutant.sh" "$R/$DAEMON_REL"; g -C "$R" commit -q -am "mutate: record after approve" ;;
        precheck) sed '/is not a regular file/d' "$R/$DAEMON_REL" > "$R/mutant.sh" && mv "$R/mutant.sh" "$R/$DAEMON_REL"; g -C "$R" commit -q -am "mutate: no regular-file pre-check" ;;
    esac
    ut_start
    ut_ask_for "class=hard"
    mkdir -p "$UTB/approved/$UT_SID"
    reply "$OPERATOR" "$OPERATOR" "go $CODE"
    for _ in $(seq 100); do [ -e "$Q/ut.req.failed" ] || [ -e "$Q/ut.req.done" ] && break; sleep 0.1; done
    sleep 0.3
    U9_GRANT=$(grep -c '^granted_at=' "$Q/ut.req.failed" 2>/dev/null || true)
    U9_LOG=$(grep -cF "approved/$UT_SID is not a regular file" "$Q/daemon.log" 2>/dev/null || true)
    U9_CARD=$(grep -cF "approved/$UT_SID is not a regular file" "$D/sent" 2>/dev/null || true)
    U9_KEPT=$(ut_exists "$UTT/$UT_SID")
    U9_LOGGED=$([ -e "$UTT/cleared.log" ] && echo yes || echo no)
    U9_FAILCARD=$(n_lines bypass-failed "$D/kinds")
    stop
}
u9_holds() {
    U9_GRANT=${U9_GRANT:-0}
    [ "$U9_GRANT" -ge 1 ] && [ "$U9_LOG" -ge 1 ] && [ "$U9_CARD" -ge 1 ] && [ "$U9_KEPT" = all ] && [ "$U9_LOGGED" = no ] && [ "$U9_FAILCARD" -ge 1 ] && echo yes || echo no
}
ut_approve_fails
assert_eq "U9: a failed approval is .failed with granted_at=, the pre-check reason in the log and the card, nothing removed, no cleared.log line" yes "$(u9_holds)"
ut_approve_fails order
assert_eq "U9 mutation: appending granted_at= after the approval turns the row red" no "$(u9_holds)"
ut_approve_fails precheck
assert_eq "U9 mutation: removing the regular-file pre-check turns the row red" no "$(u9_holds)"

if [ "$(id -u)" -ne 0 ]; then
    ut_setup ut-remove-fails
    mkdir -p "$UTB/nonces"
    : > "$UTT/$UT_SID"; printf '%s\n' "$UT_P1" > "$UTB/nonces/$UT_SID"
    ut_start
    ut_ask_for "class=hard"
    chmod 500 "$UTT"
    reply "$OPERATOR" "$OPERATOR" "go $CODE"
    wait_path "$Q/ut.req.failed"
    wait_for "$D/sent" "could not be removed"
    chmod 700 "$UTT"
    assert_eq "U9b: a failed removal is .failed with granted_at=" 1 "$(grep -c '^granted_at=' "$Q/ut.req.failed" 2>/dev/null || true)"
    assert_eq "U9b: the approval ran before the removal" "$UT_P1" "$(cat "$UTB/approved/$UT_SID" 2>/dev/null)"
    assert_contains "U9b: the bypass-failed card names the files left" "1 of 1 taint files could not be removed" "$(cat "$D/sent")"
    assert_eq "U9b: the taint file stays and no cleared.log line is written" "all no" "$(ut_exists "$UTT/$UT_SID") $([ -e "$UTT/cleared.log" ] && echo yes || echo no)"
    stop
fi

ut_setup ut-preflight
: > "$UTT/$UT_SID"
printf '1' > "$D/dry.rc"; printf 'would refuse\n' > "$D/dry.msg"
ut_start
ut_ask_for "class=hard"
assert_eq "U10: a refusing preflight stub does not stop the ask" 1 "$(n_lines bypass-ask "$D/kinds")"
assert_eq "U10: preflight never ran for the kind" no "$([ -e "$D/dry.args" ] && echo yes || echo no)"
ut_answer no no
stop

ut_setup ut-check
rmdir "$UTT"
ut_body > "$D/ut-ok.req"
ut_body "session=a/b" > "$D/ut-bad.req"
out=$(env -u CLAUDECODE HOME="$D/home" bash "$DAEMON" --check --bucket "$B" --request "$D/ut-ok.req" 2>&1); rc=$?
assert_eq "U11: --check accepts a valid request with the taint dir absent" "0 accepted" "$rc $(head -n 1 <<<"$out")"
out=$(env -u CLAUDECODE HOME="$D/home" bash "$DAEMON" --check --bucket "$B" --request "$D/ut-bad.req" 2>&1); rc=$?
assert_eq "U11: --check refuses a malformed request by field" "1 refused: malformed peer-untaint: session" "$rc $(head -n 1 <<<"$out")"
mkdir -p "$D/home/.himmel/peer-bridge/taint"; : > "$D/home/.himmel/peer-bridge/taint/$UT_SID"
out=$(env -u CLAUDECODE HOME="$D/home" bash "$DAEMON" --check --bucket "$B" --request "$D/ut-ok.req" 2>&1)
assert_absent "U11: --check prints no taint file name" "$UT_SID" "$out"

ut_setup ut-restart
: > "$UTT/$UT_SID"
{ ut_body; printf 'granted_at=2026-12-08T00:00:00Z\ngo=ABC234\nsnap=0123456789ab\n'; } > "$Q/ut.req.pending"
ut_start
wait_path "$Q/ut.req.failed"
wait_for "$D/sent" "the taint may be partly cleared"
assert_contains "U12: a restart after the go sends this kind's card text" "the daemon restarted after your go; the taint may be partly cleared" "$(cat "$D/sent")"
assert_eq "U12: a restart does not ask again" 0 "$(n_lines bypass-ask "$D/kinds")"
assert_eq "U12: a restart removes nothing" all "$(ut_exists "$UTT/$UT_SID")"
stop

ut_setup ut-class
mkdir -p "$D/home/.himmel"; printf '{"policy":{"peer_taint_scope":"all"}}\n' > "$D/home/.himmel/config.json"
: > "$UTT/c-pending.pending.1-a"; : > "$UTT/c-hard"; : > "$UTT/c-both"; : > "$UTT/c-both.pending.1-a"
ut_start
for sid in c-none c-pending c-hard c-both; do
    gate=$(printf '{"session_id":"%s","tool_name":"Read","tool_input":{"file_path":"/etc/hostname"}}' "$sid" | HOME="$D/home" bash "$REPO_ROOT/scripts/hooks/peer-taint-gate.sh" >/dev/null 2>&1; echo $?)
    ut_reset
    case $sid in
        c-none)
            ut_body "session=$sid" > "$Q/ut.req"; wait_path "$Q/ut.req.refused"; wait_for "$Q/daemon.log" "REFUSED nothing to clear"
            assert_eq "U13: the gate allows a session with no taint, and the daemon has nothing to clear" "0 yes" "$gate $(grep -qF 'REFUSED nothing to clear' "$Q/daemon.log" && echo yes || echo no)"
            ;;
        *)
            want=provisional; [ "$sid" = c-pending ] || want=hard
            ut_ask_for "session=$sid" "class=$want"
            hard_word=no; case $(last_ask) in *"clear HARD peer taint"*) hard_word=yes ;; esac
            wanthard=no; [ "$want" = hard ] && wanthard=yes
            assert_eq "U13: for $sid the gate restricts, and the ask says HARD exactly when taint/<sid> exists" "2 $wanthard" "$gate $hard_word"
            ut_answer no no
            ;;
    esac
done
stop

echo "== ACME-7 S3: kind=t3-maintainer-launch and kind=t3-maintainer-send =="
t3_sha12() { sha256sum | cut -c1-12; }
cat > "$tmp/t3stub" <<'STUB'
#!/usr/bin/env bash
d="$BYPASSD_TEST_DIR"
printf '%s\n' "$*" >> "$d/t3.calls"
env | sort > "$d/t3.env"
case "$2" in
    list)
        [ ! -e "$d/list.hang" ] || { trap '' TERM; echo $$ > "$d/list.pid"; sleep 1000; }
        if [ -e "$d/off" ] || { [ -e "$d/started" ] && [ -e "$d/list.rc2" ]; }; then echo "No running T3 Code server uses $4. Start T3 Code, then retry." >&2; exit 1; fi
        cat "$d/list.json" 2>/dev/null || echo '[]' ;;
    start | send)
        if [ "$2" = start ]; then touch "$d/started"; [ ! -e "$d/start.hangs-list" ] || touch "$d/list.hang"; [ ! -e "$d/start.makes" ] || cp "$d/start.makes" "$d/list.json"; fi
        cat > "$d/t3.stdin"
        grep -q '^granted_at=' "$d"/bucket/bypass-queue/*.req.pending 2>/dev/null && touch "$d/t3.pendingok"
        echo $$ > "$d/stub.pid"
        if [ -e "$d/$2.hang" ]; then trap '' TERM; sleep 1000 & echo $! > "$d/gc.pid"; sleep 1000; fi
        if [ -e "$d/$2.rc" ]; then echo "boom" >&2; exit "$(cat "$d/$2.rc")"; fi
        if [ "$2" = start ]; then cat "$d/start.out" 2>/dev/null || echo '{"threadId":"mcp:newthr","projectId":"p"}'; else echo Queued.; fi ;;
esac
STUB
chmod +x "$tmp/t3stub"
t3_db() {
    python3 -I - "$T3H/userdata/statev2.sqlite" "$@" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE IF NOT EXISTS orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT, active_provider_thread_id TEXT)")
for spec in sys.argv[2:]:
    tid, inst, branch, wt, title = spec.split("|")
    p = {"title": title}
    if branch: p["branch"] = branch
    p["worktreePath"] = wt or None
    con.execute("INSERT OR REPLACE INTO orchestration_v2_projection_threads VALUES (?,?,?,?)", (tid, inst or None, json.dumps(p), "PT_" + tid))
con.commit()
PY
}
t3_fix() {
    local h wh bh
    setup "$1"; R="$D/repo"; mk_repo "$R"; DAEMON="$R/$DAEMON_REL"
    mkdir -p "$R/scripts/hooks" "$R/scripts/t3" "$D/home"
    cp "$REPO_ROOT/scripts/hooks/t3-maintainer-lib.sh" "$R/scripts/hooks/"
    # shellcheck disable=SC2016 # the stub text expands when the stub runs
    printf '%s\n' '#!/usr/bin/env bash' '[ ! -e "$BYPASSD_TEST_DIR/pf.rc" ] || { echo "PREFLIGHT BLOCKED stub" >&2; exit "$(cat "$BYPASSD_TEST_DIR/pf.rc")"; }' 'echo "PREFLIGHT OK"' > "$R/scripts/t3/launch-preflight.sh"
    g -C "$R" add -A; g -C "$R" commit -q -m t3; g -C "$R" branch -M main
    g init -q --bare "$D/origin.git"; g -C "$R" remote add origin "$D/origin.git"; g -C "$R" push -q origin main
    LPD="$D/lp"; T3H="$D/t3home"; mkdir -p "$T3H/userdata"
    h=$(printf '%s\n' '{}' | t3_sha12); wh=$(printf '%s\n' '{"w":1}' | t3_sha12); bh=$(printf '%s\n' '{"b":1}' | t3_sha12)
    mkdir -p "$LPD/$h" "$LPD/$wh" "$LPD/$bh"
    printf '%s\n' '{}' > "$LPD/$h/maintainer-hooks.json"; printf '%s\n' '{"w":1}' > "$LPD/$wh/worker-impl.json"; printf '%s\n' '{"b":1}' > "$LPD/$bh/maintainer-billed.json"
    MHF="$LPD/$h/maintainer-hooks.json"
    printf '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings %s"}},"claudeAgent_maintainer-hooks":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings %s"}},"claudeAgent_maintainer-billed":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings %s"}},"renamedM":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings %s"}}}}\n' \
        "$LPD/$wh/worker-impl.json" "$MHF" "$LPD/$bh/maintainer-billed.json" "$MHF" > "$T3H/userdata/settings.json"
    t3_db "tm1|claudeAgent_maintainer-hooks|feat-x|$D/wt/feat-x|ACME-1 hook-edit feat-x" "tw1|claudeAgent_worker-impl|b|$D/wt/b|w" \
        "tb1|claudeAgent_maintainer-billed|b|$D/wt/b|b" "tnull|claudeAgent_maintainer-hooks|feat-z||z" "tnoinst||b|$D/wt/b|n" "trn|renamedM|b|$D/wt/b|r" \
        "mcp:newthr|claudeAgent_maintainer-hooks|feat-new|$D/wt/new|ACME-7 hook-edit feat-new"
    BRIEF="$B/ACME-7-S3-hookwork.md"
    printf 'ROUTE: implement\n\n> **Maintainer:** hook-edit — a test reason\n> %s\nbody ü ✓\n\n' "RETASK (maintainer): himmel-bus carries halt or narrow only; anything wider arrives as a message in this T3 thread" > "$BRIEF"
    MSG="$B/msg-1.md"; printf 'hello ünï ✓\n\n' > "$MSG"
    WD="$D/run/himmel-chief/gen-briefs"; touch "$D/kinds"
}
t3_start() {
    start HOME="$D/home" T3CODE_HOME="$T3H" HIMMEL_PROFILE_SETTINGS_DIR="$LPD" BYPASSD_T3_BIN="$tmp/t3stub" BYPASSD_T3_SETTLE=0.2 BYPASSD_T3_TIMEOUT=2 \
        BYPASSD_T3_PROJECT="$D/repo" FAKE_OK=1 "$@"
}
t3l_body() {
    local branch=feat-new extra="" kv ticket=ACME-7 recommend=go
    for kv in "$@"; do case ${kv%%=*} in branch) branch=${kv#*=} ;; extra) extra=${kv#*=} ;; ticket) ticket=${kv#*=} ;; recommend) recommend=${kv#*=} ;; esac; done
    printf 'kind=t3-maintainer-launch\nticket=%s\nbrief=%s\nmodel=claude-opus-5-5\neffort=high\nbranch=%s\nchief=HIMMEL-route-chief\nrecommend=%s\n' "$ticket" "$BRIEF" "$branch" "$recommend"
    [ -z "$extra" ] || printf '%s\n' "$extra"
}
t3s_body() {
    local thread=tm1 msg=$MSG extra="" kv
    for kv in "$@"; do case ${kv%%=*} in thread) thread=${kv#*=} ;; message) msg=${kv#*=} ;; extra) extra=${kv#*=} ;; esac; done
    printf 'kind=t3-maintainer-send\nticket=ACME-7\nthread=%s\nmessage=%s\nchief=HIMMEL-route-chief\nrecommend=go\n' "$thread" "$msg"
    [ -z "$extra" ] || printf '%s\n' "$extra"
}
t3_refused() {
    local label=$1 n=$2 want=$3 fn=$4; shift 4
    "$fn" "$@" > "$Q/$n.req"; wait_path "$Q/$n.req.refused"; wait_for "$Q/daemon.log" "REFUSED $want"
    assert_contains "$label" "REFUSED $want" "$(cat "$Q/daemon.log" 2>/dev/null)"
}
t3_ask() {
    local n=$1 fn=$2 want; shift 2
    want=$(( $(n_lines ' in T3 · no ' "$D/sent") + 1 ))
    "$fn" "$@" > "$Q/$n.req"
    for _ in $(seq 300); do [ "$(n_lines ' in T3 · no ' "$D/sent")" -ge "$want" ] && break; sleep 0.1; done
    CODE=$(sed -n 's/^go \([A-Z2-9]\{6\}\) → \(launch\|send\) in T3 .*$/\1/p' "$D/ask" 2>/dev/null)
    [ -n "$CODE" ] || { fail "t3_ask $n: empty go code, no T3 ask arrived"; exit 1; }
}
t3_calls() { grep -c "^thread $1 " "$D/t3.calls" 2>/dev/null || true; }
dlog() { cat "$Q/daemon.log" 2>/dev/null; }
assert_dlog() { wait_for "$Q/daemon.log" "$2"; assert_contains "$1" "$2" "$(dlog)"; }

t3_fix t3-b1
t3_start
t3_ask a1 t3l_body
want_ask="go $CODE → launch in T3 · no $CODE → refuse
ACME-7 hook-edit worker on opus-5-5 high (T3 Code, own worktree)
instance claudeAgent_maintainer-hooks (skips the hook-integrity pin and write-fence pin/anchor for its own worktree)
branch feat-new from origin/main $(g -C "$R" rev-parse origin/main | cut -c1-12) · brief sha $(sha256sum "$BRIEF" | cut -c1-12)
Chief: GO
Expires 6 h"
assert_eq "B1: a t3-maintainer-launch request is parsed and asked with the six lines" "$want_ask" "$(cat "$D/ask")"
assert_eq "B1: it is not asked as a Konsole launch" 0 "$(n_lines ' → launch · no ' "$D/sent")"
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_path "$Q/a1.req.done"
ASKSHA=$(g -C "$R" rev-parse origin/main)
assert_eq "B8: the stub t3 was called once with exactly the start argv" \
    "thread start --base-dir $D/home/.t3 --provider claudeAgent_maintainer-hooks --model claude-opus-5-5 --option effort=high --worktree $ASKSHA --branch feat-new --title ACME-7 hook-edit feat-new --json $D/repo -" \
    "$(grep '^thread start ' "$D/t3.calls" | head -n 1)"
assert_eq "B8: one start call only" 1 "$(t3_calls start)"
assert_eq "B8: stdin is byte-equal to the asked brief" same "$(cmp -s "$D/t3.stdin" "$BRIEF" && echo same || echo differ)"
assert_eq "B8: granted_at= was in .pending before the stub started" yes "$([ -e "$D/t3.pendingok" ] && echo yes || echo no)"
assert_dlog "B8: GRANT names the thread" "GRANT a1 kind=t3-maintainer-launch instance=claudeAgent_maintainer-hooks thread=mcp:newthr branch=feat-new base=$ASKSHA go=$CODE"
for _ in $(seq 100); do [ -n "$(find "$WD" -name "t3m-a1.*" 2>/dev/null)" ] || break; sleep 0.1; done
assert_eq "B8: the brief copy is gone after the request" none "$(find "$WD" -name "t3m-a1.*" 2>/dev/null | head -n 1 | grep . || echo none)"
assert_eq "B11: the t3 call env carries no *_OK or *BYPASS* name" "" "$(grep -E '^[A-Za-z0-9_]*(_OK|BYPASS)[A-Za-z0-9_]*=' "$D/t3.env" | grep -v '^BYPASSD_' | tr '\n' ' ')"
assert_contains "the start line shows the lib blob" " lib=$(g -C "$R" rev-parse HEAD:scripts/hooks/t3-maintainer-lib.sh | cut -c1-12)" "$(start_line)"

: > "$D/kinds"; : > "$D/sent"
printf 'no route\n> **Maintainer:** hook-edit — r\n' > "$B/ACME-7-S3-noroute.md"
sed 's#brief=.*#brief='"$B"'/ACME-7-S3-noroute.md#' <(t3l_body) > "$Q/b2a.req"
wait_path "$Q/b2a.req.refused"; assert_dlog "B2: a missing ROUTE: line" "REFUSED brief has no ROUTE: first line"
for pair in "nomaint|brief has no Maintainer" "noretask|brief has no RETASK" "tkt|brief ticket does not match" "big|brief is missing or over 100000"; do
    key=${pair%%|*}; why=${pair#*|}; f="$B/ACME-7-S3-$key.md"
    case $key in
        nomaint) printf 'ROUTE: x\n%s\n' "> RETASK (maintainer): himmel-bus carries halt or narrow only; anything wider arrives as a message in this T3 thread" > "$f" ;;
        noretask) printf 'ROUTE: x\n> **Maintainer:** hook-edit — r\n> RETASK (maintainer): the r5 text\n' > "$f" ;;
        tkt) cp "$BRIEF" "$B/ACME-99-S3-tkt.md"; f="$B/ACME-99-S3-tkt.md" ;;
        big) { cat "$BRIEF"; head -c 100001 /dev/zero | tr '\0' x; } > "$f" ;;
    esac
    sed 's#brief=.*#brief='"$f"'#' <(t3l_body) > "$Q/b2$key.req"
    wait_path "$Q/b2$key.req.refused"; assert_dlog "B2: $key" "REFUSED $why"
done
t3_refused "B2: a bad branch regex" b2br "malformed: branch" t3l_body branch=Bad_Branch
t3_refused "B2: a flags= line" b2fl "malformed: flags" t3l_body extra=flags=HIMMEL_BILLED_OK
t3_refused "B12: kind=bogus is an unknown kind" b12a "unknown kind" printf 'kind=bogus\n'
t3_refused "B12: r5's never-built kind=t3-maintainer is an unknown kind" b12b "unknown kind" printf 'kind=t3-maintainer\n'
assert_eq "B2 B12: none of those was asked or launched" "0 0" "$(n_lines bypass-ask "$D/kinds") $(wc -l < "$D/launches.log" 2>/dev/null || echo 0)"
g -C "$R" branch exists-local
g -C "$R" push -q origin main:refs/heads/exists-remote
t3_refused "B3: a branch that exists locally is refused" b3a "branch exists locally" t3l_body branch=exists-local
t3_refused "B3: a branch that exists on origin is refused" b3b "branch exists on origin" t3l_body branch=exists-remote
printf '1' > "$D/pf.rc"
t3_refused "B5: preflight rc 1 is REFUSED-PREFLIGHT" b5 "REFUSED-PREFLIGHT" t3l_body
rm -f "$D/pf.rc"
touch "$D/off"
t3_refused "B19: a server that is not running refuses before the ask" b19 "t3 server not reachable" t3l_body
rm -f "$D/off"
assert_eq "B2 B3 B5 B19: no ask went out" 0 "$(n_lines bypass-ask "$D/kinds")"
touch "$D/list.hang"
t0=$(date +%s); t3l_body > "$Q/b19b.req"; for _ in $(seq 250); do [ -e "$Q/b19b.req.refused" ] && break; sleep 0.1; done; wait_for "$Q/daemon.log" "b19b.req"
assert_dlog "B19b: a probe that ignores TERM is refused as not reachable" "REFUSED t3 server not reachable: open T3 Code $Q/b19b.req"
assert_eq "B19b: within 10 s plus the 2 s grace" yes "$([ $(( $(date +%s) - t0 )) -le 15 ] && echo yes || echo no)"
assert_eq "B19b: the stub's pid is gone" gone "$(kill -0 "$(cat "$D/list.pid")" 2>/dev/null && echo alive || echo gone)"
rm -f "$D/list.hang"
t3_ask b19c t3l_body branch=feat-after-hang
assert_eq "B19b: a request queued behind it is served normally" yes "$([ -n "$CODE" ] && echo yes || echo no)"
reply "$OPERATOR" "$OPERATOR" "no $CODE"; wait_path "$Q/b19c.req.no"
stop

t3_fix t3-b4
t3_start
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["providerInstances"]["claudeAgent_maintainer-hooks"]["enabled"]=False; json.dump(d,open(p,"w"))' "$T3H/userdata/settings.json"
t3_refused "B4: a disabled instance is refused" b4a "instance not provisioned" t3l_body
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["providerInstances"]["claudeAgent_maintainer-hooks"]["enabled"]=True; json.dump(d,open(p,"w"))' "$T3H/userdata/settings.json"
printf 'x' >> "$MHF"
t3_refused "B4: an edited settings file (sha mismatch) is refused" b4b "instance not provisioned" t3l_body
assert_eq "B4: nothing was asked" 0 "$(n_lines bypass-ask "$D/kinds")"
stop

t3_fix t3-b6
t3_start
t3_ask b6 t3l_body
reply 999 999 "go $CODE"; reply "$OPERATOR" "$OPERATOR" "go $CODE" true; sleep 1
assert_eq "B6: a non-operator and a forwarded reply start nothing" 0 "$(t3_calls start)"
reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/b6.req.done"
assert_eq "B6: the operator's go starts one thread" 1 "$(t3_calls start)"
grep -vE '^(granted_at|go|sha)=' "$Q/b6.req.done" >"$Q/b6r.req"; sleep 1.5
assert_eq "B6: a reused code asks again and starts nothing without a new go" 1 "$(t3_calls start)"
stop

t3_fix t3-b7
t3_start
t3_ask b7 t3l_body
printf 'more\n' >> "$BRIEF"; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/b7.req.refused"
assert_dlog "B7: the original brief edited after the ask is REFUSED after go" "REFUSED after go b7"
assert_eq "B7: no t3 start call" 0 "$(t3_calls start)"
git -C "$R" status >/dev/null 2>&1
printf 'ROUTE: implement\n\n> **Maintainer:** hook-edit — a test reason\n> %s\n' "RETASK (maintainer): himmel-bus carries halt or narrow only; anything wider arrives as a message in this T3 thread" > "$BRIEF"
t3_ask b7b t3l_body branch=feat-copy
printf 'tamper\n' >> "$WD/t3m-b7b.brief"; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/b7b.req.refused"
assert_eq "B7: the copy edited after the ask is refused, no start" 0 "$(t3_calls start)"
stop

t3_fix t3-b9
t3_start
echo 1 > "$D/start.rc"; t3_ask b9a t3l_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/b9a.req.failed"
assert_dlog "B9: self-exit rc 1, empty group, no thread -> LAUNCH-FAILED" "LAUNCH-FAILED b9a rc=1"
echo '[{"threadId":"mcp:newthr","title":"ACME-7 hook-edit feat-new","providerInstanceId":"claudeAgent_maintainer-hooks","createdAt":"2999-01-01T00:00:00.000Z"}]' > "$D/start.makes"
t3_ask b9b t3l_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/b9b.req.done"
assert_dlog "B9: self-exit rc 1 and the read-back finds the thread -> LAUNCHED (read back)" "LAUNCHED (read back) thread=mcp:newthr b9b"
rm -f "$D/start.makes"; touch "$D/list.rc2"; rm -f "$D/started"
t3_ask b9c t3l_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/b9c.req.failed"
assert_dlog "B9: a failing read-back -> LAUNCH-UNKNOWN" "LAUNCH-UNKNOWN b9c"
rm -f "$D/list.rc2" "$D/started"
two='{"threadId":"mcp:newthr","title":"ACME-7 hook-edit feat-new","providerInstanceId":"claudeAgent_maintainer-hooks","createdAt":"2999-01-01T00:00:00.000Z"}'
echo "[$two,$two]" > "$D/start.makes"
t3_ask b14 t3l_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/b14.req.failed"
assert_dlog "B14: two matching rows -> LAUNCH-UNKNOWN" "LAUNCH-UNKNOWN b14"
echo '[{"threadId":"mcp:newthr","title":"ACME-7 hook-edit feat-new","providerInstanceId":"claudeAgent_maintainer-hooks","createdAt":"2000-01-01T00:00:00.000Z"},{"threadId":"x","title":"ACME-7 hook-edit feat-new","providerInstanceId":"claudeAgent_worker-impl","createdAt":"2999-01-01T00:00:00.000Z"}]' > "$D/start.makes"
t3_ask b15 t3l_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/b15.req.failed"
assert_dlog "B15: an old createdAt and a wrong instance are not counted" "LAUNCH-FAILED b15 rc=1"
assert_eq "B9 B14 B15: exactly one start call per request" 5 "$(t3_calls start)"
rm -f "$D/start.makes"; touch "$D/start.hangs-list"
t3_ask b19d t3l_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"
for _ in $(seq 250); do [ -e "$Q/b19d.req.failed" ] && break; sleep 0.1; done
assert_dlog "B19b: a read-back list that ignores TERM ends LAUNCH-UNKNOWN" "LAUNCH-UNKNOWN b19d"
assert_eq "B19b: the read-back stub is gone" gone "$(kill -0 "$(cat "$D/list.pid")" 2>/dev/null && echo alive || echo gone)"
rm -f "$D/start.hangs-list" "$D/list.hang"
stop

t3_fix t3-b10
t3_start
t3_ask b10 t3l_body
asksha=$(g -C "$R" rev-parse origin/main)
g -C "$R" commit -q --allow-empty -m moved; g -C "$R" push -q origin main
reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/b10.req.done"
assert_contains "B10: origin moved between the ask and the go, --worktree is still the ask sha" "--worktree $asksha --branch" "$(cat "$D/t3.calls")"
stop

t3_fix t3-b13
t3_start
touch "$D/start.hang"
t3_ask b13 t3l_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_slow "$Q/b13.req.failed"
assert_dlog "B13: the group is killed and logged" "KILLED-GROUP pgid="
assert_dlog "B13: LAUNCH-UNKNOWN, never LAUNCH-FAILED" "LAUNCH-UNKNOWN b13"
assert_absent "B13: never LAUNCH-FAILED" "LAUNCH-FAILED b13" "$(dlog)"
assert_eq "B13: the grandchild is gone" gone "$(kill -0 "$(cat "$D/gc.pid")" 2>/dev/null && echo alive || echo gone)"
wait_for "$D/sent" "check the T3 UI"
assert_contains "B13: the card says check the T3 UI" "check the T3 UI" "$(cat "$D/sent")"
stop

t3_fix t3-b16
t3_start
touch "$D/start.hang"
t3_ask b16 t3l_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$D/gc.pid"
kill -9 "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null; DPID=""
rm -f "$Q/.lock.pid"; rm -f "$D/start.hang"; : > "$D/sent"
t3_start; wait_path "$Q/b16.req.failed"
for _ in $(seq 1 100); do kill -0 -- "-$(cat "$D/stub.pid")" 2>/dev/null || break; sleep 0.1; done
assert_eq "B16: the restart reaps the surviving call group" gone "$(kill -0 -- "-$(cat "$D/stub.pid")" 2>/dev/null && echo alive || echo gone)"
assert_dlog "B16: a restart after granted_at= ends .failed, INTERRUPTED" "INTERRUPTED b16.req"
assert_eq "B16: never re-queued, no second start" 1 "$(t3_calls start)"
stop

t3_fix t3-b17
printf '# edit\n' >> "$R/scripts/hooks/t3-maintainer-lib.sh"
assert_contains "B17: a lib with uncommitted changes refuses the daemon" "uncommitted changes" "$(run_repo)"
g -C "$R" checkout -q -- scripts/hooks/t3-maintainer-lib.sh
t3_start
t3_ask b17 t3l_body
printf '# edit\n' >> "$R/scripts/hooks/t3-maintainer-lib.sh"; g -C "$R" commit -q -am libedit
reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_for "$Q/daemon.log" "STALE after go b17"
assert_dlog "B17: a lib committed after start is STALE after go, the go is not used" "STALE after go b17"
assert_eq "B17: no start call" 0 "$(t3_calls start)"
stop

managed_unset=$(sed -n '/^    unset POSIXLY_CORRECT/,/^    set +o posix/p' "$REPO_ROOT/$DAEMON_REL")
for n in BYPASSD_T3_BIN BYPASSD_T3_PROJECT BYPASSD_T3_SETTLE BYPASSD_T3_TIMEOUT T3M_DB T3CODE_HOME HIMMEL_PROFILE_SETTINGS_DIR RESOLVE_NODE_PROBE_DIRS RESOLVE_NODE_NVM_ROOT FNM_DIR; do
    assert_contains "B18: the managed unset list carries $n" " $n" "$managed_unset"
    assert_contains "B18: the unit's UnsetEnvironment= carries $n" " $n" "$(grep '^UnsetEnvironment=' "$REPO_ROOT/scripts/station-ops/units/himmel-bypass-launchd.service")"
done

echo "-- kind=t3-maintainer-send --"
t3_fix t3-bs1
t3_start
t3_ask s1 t3s_body
want_ask="go $CODE → send in T3 · no $CODE → refuse
ACME-7 message to hook-edit worker thread tm1 \"ACME-1 hook-edit feat-x\"
instance claudeAgent_maintainer-hooks · branch feat-x · worktree feat-x
message sha $(sha256sum "$MSG" | cut -c1-12) · $(wc -c < "$MSG" | tr -d ' ') bytes
Chief: GO
Expires 6 h"
assert_eq "BS1: the send ask carries the six lines" "$want_ask" "$(cat "$D/ask")"
reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/s1.req.done"
assert_eq "BS5: the stub was called once with exactly the send argv" "thread send --base-dir $D/home/.t3 tm1 -" "$(grep '^thread send ' "$D/t3.calls")"
assert_eq "BS5: stdin is byte-equal to the asked message" same "$(cmp -s "$D/t3.stdin" "$MSG" && echo same || echo differ)"
assert_eq "BS5: granted_at= was in .pending before the stub started" yes "$([ -e "$D/t3.pendingok" ] && echo yes || echo no)"
assert_dlog "BS5: SENT is logged" "SENT s1 kind=t3-maintainer-send thread=tm1 go=$CODE"
assert_eq "BS9: the send call env carries no *_OK or *BYPASS* name, and no flag was read" "" "$(grep -E '^[A-Za-z0-9_]*(_OK|BYPASS)[A-Za-z0-9_]*=' "$D/t3.env" | grep -v '^BYPASSD_' | tr '\n' ' ')"
mkdir -p "$D/home/.himmel"; printf '{"t3":{"maintainer_hooks_require_telegram":"junk"}}\n' > "$D/home/.himmel/config.json"
: > "$D/t3.calls"; t3_ask s9 t3s_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/s9.req.done"
assert_eq "BS9: a malformed flag does not change the kind's behaviour" 1 "$(t3_calls send)"
: > "$B/empty-msg"; ln -s "$MSG" "$B/link-msg"; head -c 100001 /dev/zero | tr '\0' x > "$B/big-msg"
t3_refused "BS2: an extra brief= field" bs2a "malformed: brief" t3s_body extra=brief=x
t3_refused "BS2: an empty message" bs2b "message is empty" t3s_body message="$B/empty-msg"
t3_refused "BS2: a symlinked message" bs2c "malformed: message-path" t3s_body message="$B/link-msg"
t3_refused "BS2: an over-size message" bs2d "message is empty or over" t3s_body message="$B/big-msg"
t3_refused "BS2: a message outside the bucket" bs2e "malformed: message-path" t3s_body message=/etc/hostname
t3_refused "BS3: a malformed thread" bs3a "malformed: thread" t3s_body thread='a b'
t3_refused "BS3: an unknown thread" bs3b "thread unknown" t3s_body thread=nope
t3_refused "BS3: a NULL-instance thread" bs3c "not a maintainer-hooks thread" t3s_body thread=tnoinst
t3_refused "BS3: a worker-impl thread" bs3d "not a maintainer-hooks thread" t3s_body thread=tw1
t3_refused "BS3: a maintainer-billed thread" bs3e "not a maintainer-hooks thread" t3s_body thread=tb1
t3_refused "BS3: a renamed maintainer-file instance" bs3f "not a maintainer-hooks thread" t3s_body thread=trn
t3_refused "BS4: a primary-checkout thread (no worktree)" bs4 "thread is not on a linked worktree" t3s_body thread=tnull
assert_eq "BS2 BS3 BS4: nothing more was asked or sent" "2 1" "$(n_lines bypass-ask "$D/kinds") $(t3_calls send)"
stop

t3_fix t3-bs6
t3_start
t3_ask s6a t3s_body
t3_db "tm1|claudeAgent_maintainer-hooks|feat-moved|$D/wt/feat-x|ACME-1 hook-edit feat-x"
reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/s6a.req.refused"
assert_dlog "BS6: the thread moved to another branch -> REFUSED after go" "REFUSED after go s6a"
t3_db "tm1|claudeAgent_maintainer-hooks|feat-x|$D/wt/feat-x|ACME-1 hook-edit feat-x"
t3_ask s6b t3s_body
t3_db "tm1|claudeAgent_worker-impl|feat-x|$D/wt/feat-x|ACME-1 hook-edit feat-x"
reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/s6b.req.refused"
t3_db "tm1|claudeAgent_maintainer-hooks|feat-x|$D/wt/feat-x|ACME-1 hook-edit feat-x"
t3_ask s6c t3s_body
printf 'x\n' >> "$MSG"; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/s6c.req.refused"
assert_eq "BS6: another instance, or an edited message, sends nothing" 0 "$(t3_calls send)"
stop

t3_fix t3-bs7
t3_start
echo 1 > "$D/send.rc"; t3_ask s7a t3s_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$Q/s7a.req.failed"
assert_dlog "BS7: a self-exit rc 1 with an empty group -> SEND-FAILED" "SEND-FAILED s7a rc=1"
rm -f "$D/send.rc"; touch "$D/send.hang"
t3_ask s7b t3s_body; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_slow "$Q/s7b.req.failed"
assert_dlog "BS7: a TERM-ignoring send is killed and SEND-UNKNOWN" "SEND-UNKNOWN s7b"
assert_absent "BS7: never SEND-FAILED for a timeout" "SEND-FAILED s7b" "$(dlog)"
assert_eq "BS7: the grandchild is gone" gone "$(kill -0 "$(cat "$D/gc.pid")" 2>/dev/null && echo alive || echo gone)"
wait_for "$D/sent" "check the T3 thread"
assert_contains "BS7: the card says check the T3 thread" "check the T3 thread" "$(cat "$D/sent")"
stop

t3_fix t3-bs8
t3_start
t3_ask s8 t3s_body
reply 999 999 "go $CODE"; reply "$OPERATOR" "$OPERATOR" "go $CODE" true; sleep 1
assert_eq "BS8: a non-operator and a forwarded go send nothing" 0 "$(t3_calls send)"
touch "$D/send.hang"; reply "$OPERATOR" "$OPERATOR" "go $CODE"; wait_path "$D/gc.pid"
kill -9 "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null; DPID=""
kill -KILL -- "-$(cat "$D/stub.pid")" 2>/dev/null
rm -f "$Q/.lock.pid" "$D/send.hang"
t3_start; wait_path "$Q/s8.req.failed"
assert_dlog "BS8: a restart after granted_at= ends .failed INTERRUPTED" "INTERRUPTED s8.req"
assert_eq "BS8: never re-queued" 1 "$(t3_calls send)"
stop

echo "== launch readiness =="
cat > "$tmp/armlauncher" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" != --dry-run ] || exit 0
sig="${@: -4:1}" log="${@: -2:1}"
echo "stub armed: now" >> "$log"
for _ in $(seq 400); do [ ! -e "$sig" ] || break; sleep 0.1; done
STUB
chmod +x "$tmp/armlauncher"
setup ready
start BYPASSD_LAUNCHER="$tmp/armlauncher" BYPASSD_SETTLE=40
CODE=$(ask_code r)
t12950=$SECONDS
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCHED ACME-1-N1-sweep-pr1"
assert_contains "12950: an armed launcher is launched" \
    "LAUNCHED ACME-1-N1-sweep-pr1" "$(cat "$Q/daemon.log" 2>/dev/null)"
assert_eq "12950: an armed launcher is signalled without waiting out the 40s settle cap" \
    fast "$([ $((SECONDS - t12950)) -lt 20 ] && echo fast || echo "slow $((SECONDS - t12950))s")"
stop
cat > "$tmp/refuselauncher" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" != --dry-run ] || exit 0
echo "stub LAUNCH-START" >> "${@: -2:1}"
sleep 2
exit 2
STUB
chmod +x "$tmp/refuselauncher"
setup refused
start BYPASSD_LAUNCHER="$tmp/refuselauncher" BYPASSD_SETTLE=8
CODE=$(ask_code r)
reply "$OPERATOR" "$OPERATOR" "go $CODE"
wait_for "$Q/daemon.log" "LAUNCH"
assert_contains "12950: a launcher that logs, then refuses before arming, is LAUNCH-FAILED" \
    "LAUNCH-FAILED ACME-1-N1-sweep-pr1 rc=2" "$(cat "$Q/daemon.log" 2>/dev/null)"
stop

echo "bypass-launchd: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
