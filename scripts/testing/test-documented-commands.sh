#!/usr/bin/env bash
# Documented commands pass the real wired hook chain.
#
# Why: the guards each test their own allow rows alone, so a command the
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
SRC="$(cd "${DOCCMD_SRC_ROOT:-$ROOT}" && pwd -P)"
MANIFEST="${DOCCMD_MANIFEST:-$HERE/documented-commands.tsv}"
ONLY="${DOCCMD_ONLY:-}"
SETTINGS="$SRC/.claude/settings.json"
ROW_TIMEOUT="${DOCCMD_ROW_TIMEOUT:-120}"
ROW_MEMBER_TIMEOUT_MS="${DOCCMD_MEMBER_TIMEOUT_MS:-45000}"
MEMBER_TIMEOUT_MS=$ROW_MEMBER_TIMEOUT_MS
SLOW_LOAD_RATIO=''

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY

# shellcheck source=../lib/timeout-bin.sh
. "$ROOT/scripts/lib/timeout-bin.sh"

FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

command -v jq >/dev/null 2>&1 || { echo "FAIL fixture: jq not found"; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL fixture: node not found"; exit 1; }
[ "${1:-}" = "--keys" ] || [ -f "$MANIFEST" ] || { echo "FAIL fixture: no manifest at $MANIFEST"; exit 1; }

LINT_DOCS=(
    docs/handover/worker-preface.md
    docs/handover/worker-preface-native.md
    docs/handover/worker-preface-claudex.md
    docs/handover/worker-preface-openrouter.md
    .claude/commands/pr-check.md
    docs/handover/chief-template.md
    docs/internals/enforcement.md
)
while IFS= read -r f; do LINT_DOCS+=("${f#"$SRC/"}"); done < <(ls "$SRC"/scripts/cr/pr-check-ref/*.md 2>/dev/null)

fence_keys() {
    awk '
        /^[ \t]*```/ {
            if (inf) { inf = 0; if (shell && first != "") print first "\t" body; next }
            info = $0; sub(/^[ \t]*```[ \t]*/, "", info); inf = 1; first = ""; body = ""
            shell = (info == "bash" || info == "sh" || info == "shell" || info == "zsh")
            next
        }
        inf && shell {
            line = $0
            if (line ~ /^[ \t]*(#|$)/) next
            gsub(/^[ \t]+|[ \t]+$/, "", line); gsub(/[ \t]+/, " ", line)
            body = body line "\001"
            if (first == "") { first = line; sub(/ ?\\$/, "", first) }
        }
    ' "$1" | while IFS=$'\t' read -r first body; do
        printf '%s #%s\n' "$first" "$(printf '%s' "${body//$'\001'/$'\n'}" | cksum | cut -d' ' -f1)"
    done
}

if [ "${1:-}" = "--keys" ]; then
    for doc in "${LINT_DOCS[@]}"; do
        [ -f "$SRC/$doc" ] || continue
        fence_keys "$SRC/$doc" | while IFS= read -r k; do printf '%s\t%s\n' "$doc" "$k"; done
    done
    exit 0
fi


CHAIN_CMD="$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(contains("--chain"))]
    | if length == 1 then .[0] else error("\(length) Bash --chain commands") end' "$SETTINGS")" \
    || { echo "FAIL fixture: expected exactly one Bash --chain command in $SETTINGS"; exit 1; }

SB="$(mktemp -d "${TMPDIR:-/tmp}/doccmd.XXXXXX")" || { echo "FAIL fixture: mktemp"; exit 1; }
trap 'rm -rf "$SB"' EXIT
SB="$(cd "$SB" && pwd -P)"

g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main -c commit.gpgsign=false -c gc.auto=0 -c maintenance.auto=false "$@"; }
ORIGIN="$SB/fx/origin"
ANCHOR="$SB/fx/himmel"
WT="$SB/fx/wt"
mkdir -p "$ORIGIN" "$SB/home" "$SB/run"
g init -q "$ORIGIN" || { echo "FAIL fixture: git init"; exit 1; }
if g -C "$SRC" rev-parse --is-inside-work-tree >/dev/null 2>&1 && [ "$(g -C "$SRC" rev-parse --show-toplevel)" = "$SRC" ]; then
    ( cd "$SRC" && g ls-files -z -- scripts .claude | tar --null -T - -cf - ) | tar -xf - -C "$ORIGIN" \
        || { echo "FAIL fixture: copying the tracked tree"; exit 1; }
else
    ( cd "$SRC" && tar -cf - scripts .claude ) | tar -xf - -C "$ORIGIN" \
        || { echo "FAIL fixture: copying the tree"; exit 1; }
fi
g -C "$ORIGIN" add -A
g -C "$ORIGIN" commit -qm base || { echo "FAIL fixture: commit"; exit 1; }
g clone -q "$ORIGIN" "$ANCHOR" || { echo "FAIL fixture: clone"; exit 1; }
g -C "$ANCHOR" worktree add -q -b feat/x "$WT" refs/remotes/origin/main || { echo "FAIL fixture: worktree add"; exit 1; }
HEAD_SHA="$(g -C "$WT" rev-parse HEAD)"
BRANCH=feat/x
SCRATCH="$SB/scratch.txt"
printf 'VERDICT [codex-1] = disproved\n' > "$SCRATCH"
mkdir -p "$WT/scripts/cr"

chain_verdict() {
    local cwd=$1 cmd=$2 rc dec
    jq -n --arg c "$cmd" --arg cwd "$cwd" \
        '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}, cwd: $cwd, session_id: "documented-commands"}' > "$SB/payload.json"
    ( cd "$cwd" && env -i PATH="$PATH" HOME="$SB/home" TMPDIR="$SB" XDG_RUNTIME_DIR="$SB/run" \
        LANG=C.UTF-8 LC_ALL=C.UTF-8 CLAUDE_PROJECT_DIR="$WT" HIMMEL_REPO="$ANCHOR" HIMMEL_CONSOLE_LEG=1 \
        RUN_HOOK_CHAIN_MEMBER_TIMEOUT_MS="$MEMBER_TIMEOUT_MS" RUN_HOOK_CHAIN_SLOW_LOAD_RATIO="$SLOW_LOAD_RATIO" \
        ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" "$ROW_TIMEOUT"} sh -c "$CHAIN_CMD" \
        < "$SB/payload.json" > "$SB/out" 2> "$SB/err" )
    rc=$?
    dec=""
    if [ -s "$SB/out" ] && ! dec=$(jq -r '.hookSpecificOutput.permissionDecision // empty' "$SB/out" 2>/dev/null); then
        dec="?"
    fi
    case $dec in '' | allow | deny | ask) ;; *) rc=99 ;; esac
    if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then
        printf 'launcher rc=%s or unreadable decision: %s' "$rc" "$(head -c 500 "$SB/err")" > "$SB/reason"
        echo ERROR
    elif [ "$rc" -eq 2 ] || [ "$dec" = deny ]; then
        { head -c 1000 "$SB/err"; jq -r '.hookSpecificOutput.permissionDecisionReason // empty' "$SB/out" 2>/dev/null; } | head -c 1000 > "$SB/reason"
        echo DENY
    elif [ "$dec" = allow ]; then
        echo ALLOW
    else
        echo ask
    fi
}

cwd_for() {
    case $1 in
        wt) echo "$WT" ;;
        anchor) echo "$ANCHOR" ;;
        sub) mkdir -p "$WT/scripts/hooks"; echo "$WT/scripts/hooks" ;;
        *) return 1 ;;
    esac
}

subst() {
    local t=$1
    t=${t//@ANCHOR@/$ANCHOR}
    t=${t//@WT@/$WT}
    t=${t//@HEAD@/$HEAD_SHA}
    t=${t//@BRANCH@/$BRANCH}
    t=${t//@SCRATCH@/$SCRATCH}
    t=${t//@SB@/$SB}
    printf '%s' "${t//⏎/$'\n'}"
}

got=$(chain_verdict "$WT" 'git stash drop')
[ "$got" = DENY ] || { echo "FAIL the Bash hook did not run: the settings command returned $got for 'git stash drop', expected DENY: $(head -c 500 "$SB/err" | tr '\n' ' ')"; exit 1; }

if [ "$MANIFEST" = "$SRC/scripts/testing/documented-commands.tsv" ]; then
    for id in PP1 PP2 PP3; do
        grep -q "^$id"$'\t' "$MANIFEST" || fail "missing prepublish command $id"
    done
fi
ROWS=0
RAN=0
declare -a ROW_IDS=()
while IFS=$'\t' read -r id doc cwdk verdict key cmd; do
    case $id in '' | '#'*) continue ;; esac
    ROW_IDS+=("$id")
    ROWS=$((ROWS + 1))
    if [ -z "$cmd" ] || [ -z "$key" ]; then fail "$id: malformed manifest row (6 non-empty tab-separated fields)"; continue; fi
    case $verdict in
        skip:*) continue ;;
        ALLOW | ask | xfail) ;;
        *) fail "$id: unknown verdict '$verdict'"; continue ;;
    esac
    [ -n "$ONLY" ] && ! [[ $id =~ $ONLY ]] && continue
    cwd=$(cwd_for "$cwdk") || { fail "$id: unknown cwd kind '$cwdk'"; continue; }
    got=$(chain_verdict "$cwd" "$(subst "$cmd")")
    RAN=$((RAN + 1))
    if [ "$got" = ERROR ]; then
        fail "$id: the chain did not run to a verdict: $(tr '\n' ' ' < "$SB/reason")"
        continue
    fi
    case $verdict in
        xfail)
            if [ "$got" = DENY ]; then
                pass "$id: denied as recorded [$doc]"
            else
                fail "$id: recorded as denied but the chain now returns $got; drop the xfail"
            fi ;;
        *)
            if [ "$got" = DENY ]; then
                fail "$id: documented in $doc, expected $verdict, chain DENIED: $(tr '\n' ' ' < "$SB/reason")"
            elif [ "$verdict" = ALLOW ] && [ "$got" != ALLOW ]; then
                fail "$id: documented in $doc, expected ALLOW, chain returned $got"
            else
                pass "$id: $got [$doc]"
            fi ;;
    esac
done < "$MANIFEST"
[ "$ROWS" -gt 0 ] || fail "manifest has no rows"
[ -z "$ONLY" ] || [ "$RAN" -gt 0 ] || fail "DOCCMD_ONLY=$ONLY matched no row that runs"

if [ -n "$ONLY" ]; then
    [ "$FAILED" -eq 0 ] && { echo "OK documented commands: rows matching $ONLY pass (lint skipped)"; exit 0; }
    echo "FAILED: $FAILED"
    exit 1
fi
KEYS_FILE="$SB/keys.tsv"
: > "$KEYS_FILE"
while IFS=$'\t' read -r id doc cwdk verdict key cmd; do
    case $id in '' | '#'*) continue ;; esac
    [ "$key" = "-" ] && continue
    printf '%s\t%s\n' "$doc" "$key" >> "$KEYS_FILE"
done < "$MANIFEST"

FENCES=0
for doc in "${LINT_DOCS[@]}"; do
    [ -f "$SRC/$doc" ] || continue
    while IFS= read -r k; do
        [ -n "$k" ] || continue
        FENCES=$((FENCES + 1))
        if ! grep -F -x -q -- "$(printf '%s\t%s' "$doc" "$k")" "$KEYS_FILE"; then
            fail "lint: a fenced step in $doc has no row: $k"
        fi
    done < <(fence_keys "$SRC/$doc")
done
pass "lint: $FENCES fenced shell steps checked against $ROWS rows"

while IFS=$'\t' read -r doc key; do
    [ -f "$SRC/$doc" ] || { fail "lint: a row names $doc, which does not exist"; continue; }
    doc_keys=$(fence_keys "$SRC/$doc")
    grep -F -x -q -- "$key" <<< "$doc_keys" || fail "lint: a row's fence is gone from $doc: $key"
done < "$KEYS_FILE"

if grep -q '^F08	' "$MANIFEST"; then
    f08_cwd=$(cwd_for wt)
    f08_cmd=$(subst "$(awk -F'\t' '$1 == "F08" { print $6 }' "$MANIFEST")")
    for _ in 1 2; do f08_cmd="$f08_cmd"$'\n'"$f08_cmd"; done
    all_cmd=$CHAIN_CMD
    # shellcheck disable=SC2016
    CHAIN_CMD=$(sed -E -e 's#(block-write-into-main-checkout)\.sh"#\1.keep"#g' \
        -e 's# "\$CLAUDE_PROJECT_DIR/scripts/hooks/[A-Za-z0-9_-]+\.sh"##g' \
        -e 's#\.keep"#.sh"#g' <<< "$all_cmd")
    left=$(grep -o -E 'scripts/hooks/[A-Za-z0-9_-]+\.sh' <<< "$CHAIN_CMD" | sort -u | wc -l)
    [ "$left" -eq 1 ] || { echo "FAIL slow chain: the cut hook command holds $((left)) guards, expected exactly one; the wording of the settings line changed"; exit 1; }
    MEMBER_TIMEOUT_MS=1
    SLOW_LOAD_RATIO=1000
    got=$(chain_verdict "$f08_cwd" "$f08_cmd")
    MEMBER_TIMEOUT_MS=$ROW_MEMBER_TIMEOUT_MS
    SLOW_LOAD_RATIO=''
    CHAIN_CMD=$all_cmd
    if [ "$got" = DENY ] && grep -qF 'block-write-into-main-checkout.sh (budget=500ms' "$SB/reason"; then
        pass "slow chain: a must-run member over its window still fails closed"
    else
        fail "slow chain: four copies of F08 under a 500 ms window returned $got, expected DENY (budget=500ms): $(tr '\n' ' ' < "$SB/reason")"
    fi
fi

if [ "$FAILED" -eq 0 ]; then
    echo "OK documented commands: $ROWS rows, every row passes the chain"
    exit 0
fi
echo "FAILED: $FAILED"
exit 1
