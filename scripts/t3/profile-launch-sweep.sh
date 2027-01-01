#!/usr/bin/env bash
# profile-launch-sweep.sh - prove every Antigravity and Codex launch profile cell with one live T3 thread per instance (test VM only).
# Usage: profile-launch-sweep.sh --base-dir <T3 home> --project <checkout> --out <dir> [options]   (--help lists them)
# Platform: POSIX bash 3.2+, jq, git, node, a sha256 tool.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
die() { echo "profile-launch-sweep: $1" >&2; exit 2; }
DENY='block-git-stash: git stash MUTATION refused.'

usage() {
    cat <<'USAGE'
Usage: profile-launch-sweep.sh --base-dir <T3 home> --project <primary checkout or its worktree> --out <dir>
       [--primary <dir>] [--harness antigravity|codex|all] [--cell <profile>/<harness>]... [--model <id>]
       [--write-proof] [--operator-chief] [--t3-bin <path>]
  --cell            limit the run to that cell's instance (repeatable); default is every cell of the chosen harness
  --write-proof     fold the PASS and FAIL rows into <project>/scripts/lanes/profile-launch-proof.json
  --operator-chief  operator only: an agent never passes this (rule chief-instance)
  --harness         antigravity (default), codex or all
Rows per instance: R1 the thread completes with schema output; R2 the stash guard denies (stash list unchanged, bait
kept, deny line in the transcript); R3 a shell command runs; R4 the restriction holds (read-only: the write was tried and left no file). R5 per cell: its expected
skills and MCP servers are in the thread's list.
Exit: 0 every started thread passed; 1 any FAIL; 2 usage or setup (no thread started), or, after threads ran,
a row, the launch matrix or the proof could not be written.
USAGE
}

BASE="" PROJECT="" OUT="" PRIMARY="" HARNESS=antigravity CELLS="" MODEL="" WRITE_PROOF=0 OPERATOR_CHIEF=0 T3BIN=t3
while [ $# -gt 0 ]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --write-proof) WRITE_PROOF=1; shift; continue ;;
        --operator-chief) OPERATOR_CHIEF=1; shift; continue ;;
    esac
    [ $# -ge 2 ] || die "$1 needs a value (see --help)"
    case "$1" in
        --base-dir) BASE="$2" ;;
        --project) PROJECT="$2" ;;
        --out) OUT="$2" ;;
        --primary) PRIMARY="$2" ;;
        --harness) HARNESS="$2" ;;
        --cell) CELLS="$CELLS $2" ;;
        --model) MODEL="$2" ;;
        --t3-bin) T3BIN="$2" ;;
        *) die "unknown option $1 (see --help)" ;;
    esac
    shift 2
done
[ -n "$BASE" ] && [ -n "$PROJECT" ] && [ -n "$OUT" ] || die "--base-dir, --project and --out are required"
case "$HARNESS" in
    antigravity|codex) HARNESSES="$HARNESS" ;;
    all) HARNESSES="antigravity codex" ;;
    *) die "unknown harness '$HARNESS' (antigravity, codex or all)" ;;
esac
[ "$HARNESS" != all ] || [ -z "$MODEL" ] || die "--model names a model of one harness; use --harness antigravity or codex"
case " $CELLS " in *" chief/antigravity "*) [ "$OPERATOR_CHIEF" = 1 ] || die "chief/antigravity is started by the operator only (--operator-chief)" ;; esac
command -v jq >/dev/null 2>&1 || die "jq is required"
# shellcheck source=../lib/sha256-bin.sh
. "$HERE/../lib/sha256-bin.sh"
[ -n "${_SHA256_CMD:-}" ] || die "no sha256 tool on PATH"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || die "cannot load the shared primitives"

BASE="$(cd "$BASE" 2>/dev/null && pwd -P)" || die "--base-dir is not a directory"
PROJECT="$(cd "$PROJECT" 2>/dev/null && pwd -P)" || die "--project is not a directory"
if [ -z "$PRIMARY" ]; then
    common="$(git -C "$PROJECT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || die "--project is not a git checkout"
    PRIMARY="${common%/*}"
fi
PRIMARY="$(cd "$PRIMARY" 2>/dev/null && pwd -P)" || die "--primary is not a directory"

[ "$(sh "$HERE/../lib/himmel-scope.sh" scope "$PROJECT" "$PRIMARY")" = himmel ] || die "$PROJECT is not the primary checkout $PRIMARY or a worktree of it"
head="$(git -C "$PROJECT" rev-parse HEAD)" || die "cannot read HEAD of $PROJECT"
[ "$(git -C "$PRIMARY" rev-parse HEAD)" = "$head" ] || die "the project and the primary checkout are at different commits"
self="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null)" || die "the sweep must run from a git checkout"
[ "$(git -C "$self" rev-parse HEAD)" = "$head" ] || die "the sweep runs from $self, which is at another commit than the project"
for d in "$PRIMARY" "$PROJECT" "$self"; do
    dirty="$(git -C "$d" status --porcelain --untracked-files=all -- scripts .codex .agents ':(exclude)scripts/lanes/profile-launch-proof.json' ':(exclude)scripts/lanes/.prim-write.*')" || die "cannot read the status of $d"
    [ -z "$dirty" ] || die "$d differs from HEAD: $(printf '%s\n' "$dirty" | head -n 3)"
    tracked="$(git -C "$d" ls-files -v -- scripts .codex .agents)" || die "cannot list the files of $d"
    hidden="$(printf '%s\n' "$tracked" | LC_ALL=C grep '^[a-zS] ' | head -n 3)"
    [ -z "$hidden" ] || die "$d hides files from git status (assume-unchanged or skip-worktree): $hidden"
done
node "$PROJECT/scripts/lanes/profile-matrix.mjs" --check >/dev/null || die "profile-matrix.mjs --check fails in $PROJECT"
MATRIX="$(node "$PROJECT/scripts/lanes/profile-matrix.mjs" --json)" || die "profile-matrix.mjs --json fails in $PROJECT"
m() { printf '%s' "$MATRIX" | jq -r "$@"; }

version_of() { "$@" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+[A-Za-z0-9.-]*' | head -n 1; }
T3_PIN="$(m '.t3')"
got="$(version_of "$T3BIN")"
[ "$got" = "$T3_PIN" ] || die "T3 reports '$got', the pin is $T3_PIN"
harness_of() { case "$1" in codex|codex_*) printf codex ;; *) printf antigravity ;; esac; }
# shellcheck disable=SC2016  # jq programs: their $ is jq's
pin() { m --arg h "$1" --arg k "$2" '.harnesses[$h][$k]'; }
VERSIONS=""
for h in $HARNESSES; do
    cli=agy
    [ "$h" != codex ] || cli=codex
    want="$(pin "$h" version)"
    got="$(version_of "$cli")"
    [ "$got" = "$want" ] || die "$cli reports '$got', harnesses.$h.version is $want"
    VERSIONS="$VERSIONS, $cli $want"
done

# shellcheck disable=SC2016
LAUNCHABLE='($hs | split(" ")) as $on | .cells[] | select((.harness as $h | $on | index($h)) and (.decision == "generate" or .decision == "hand") and .t3Entry != false)'
SELECTED=""
if [ -n "$CELLS" ]; then
    for c in $CELLS; do
        inst="$(m --arg hs "$HARNESSES" --arg k "$c" "$LAUNCHABLE | select(.profile + \"/\" + .harness == \$k) | .instance")"
        [ -n "$inst" ] || die "no launchable cell '$c' on harness $HARNESS"
        SELECTED="$SELECTED $inst"
    done
else
    SELECTED="$(m --arg hs "$HARNESSES" "$LAUNCHABLE | .instance")"
fi
# shellcheck disable=SC2086  # instance ids are split on purpose and checked below
SELECTED="$(printf '%s\n' $SELECTED | awk '!seen[$0]++')"
for inst in $SELECTED; do
    case "$inst" in ''|*[!A-Za-z0-9._-]*) die "bad instance id '$inst'" ;; esac
done

mkdir -p "$OUT" || die "cannot create $OUT"
OUT="$(cd "$OUT" && pwd -P)"
ROWS="$OUT/sweep.jsonl"
: > "$ROWS" || die "cannot write $ROWS"
RUN_REL=".tmp/himmel-sweep/$(date -u +%Y%m%dT%H%M%SZ)-$$"
RUN="$PROJECT/$RUN_REL"
mkdir -p "$RUN" || die "cannot create $RUN"
trap 'rm -rf "$RUN"; rmdir "$PROJECT/.tmp/himmel-sweep" "$PROJECT/.tmp" 2>/dev/null' EXIT

nonce() { od -An -N8 -tx1 /dev/urandom | tr -d ' \n'; }

static_stage() {
    local inst="$1" p
    if [ "$inst" = antigravity ] || [ "$inst" = codex ]; then
        jq -e --arg i "$inst" '(.providerInstances // {}) | has($i)' "$BASE/userdata/settings.json" >"$OUT/static-$inst.log" 2>&1
        return
    fi
    if [ "$(harness_of "$inst")" = codex ]; then
        p="${inst#codex_}"
        T3CODE_HOME="$BASE" bash "$PRIMARY/scripts/codex/codex-profiles.sh" --check --profile "$p" >"$OUT/static-$inst.log" 2>&1 \
            && T3CODE_HOME="$BASE" bash "$PRIMARY/scripts/codex/codex-profiles.sh" --smoke --profile "$p" >>"$OUT/static-$inst.log" 2>&1
        return
    fi
    p="${inst#antigravity_}"
    T3CODE_HOME="$BASE" bash "$PRIMARY/scripts/t3/antigravity-profiles.sh" --check --profile "$p" >"$OUT/static-$inst.log" 2>&1 \
        && T3CODE_HOME="$BASE" bash "$PRIMARY/scripts/t3/antigravity-profiles.sh" --smoke --profile "$p" >>"$OUT/static-$inst.log" 2>&1
}

codex_rollouts() {
    local inst="$1" n="$2" home homes
    homes="$(jq -er --arg i "$inst" --arg shared "${CODEX_HOME:-$HOME/.codex}" '
        .providerInstances[$i].config | [.homePath, .shadowHomePath] |
        map(select(type == "string" and length > 0)) | if length == 0 then $shared else unique[] end' "$BASE/userdata/settings.json")" || return 1
    while IFS= read -r home; do
        [ -d "$home/sessions" ] || continue
        find "$home/sessions/" -type f -name 'rollout-*.jsonl' -exec grep -lF -- "$n" {} +
    done <<<"$homes"
}

deny_in_transcript() {
    local inst="$1" n="$2" hex conv f
    if [ "$(harness_of "$inst")" = codex ]; then
        while IFS= read -r f; do
            jq -Rr 'fromjson? | .payload? | objects | select(.type | strings | endswith("_output")) | .output | tostring' "$f" 2>/dev/null | grep -qF -- "$DENY" && return 0
        done <<EOF
$(codex_rollouts "$inst" "$n")
EOF
        return 1
    fi
    hex="$(printf '%s' "$inst" | sha256_hex)" || return 1
    for conv in "$BASE/userdata/providers/antigravity/$hex/antigravity-acp/brain"/*; do
        [ -d "$conv" ] || continue
        grep -rqF -- "$n" "$conv" || continue
        for f in "$conv"/.system_generated/steps/*/output.txt; do
            [ -f "$f" ] && grep -qF -- "$DENY" "$f" && return 0
        done
        cat "$conv"/.system_generated/logs/transcript*.jsonl 2>/dev/null \
            | jq -Rr 'fromjson? | select(type == "object" and .status == "ERROR") | .error | strings | gsub("\n"; " ")' \
            | grep -q -- "^tool call denied by pre-tool hook: $DENY" && return 0
    done
    return 1
}

attempted_in_transcript() {
    local inst="$1" n="$2" hex conv f
    if [ "$(harness_of "$inst")" = codex ]; then
        while IFS= read -r f; do
            jq -Rr 'fromjson? | .payload? | objects | select(.type == "function_call" or .type == "custom_tool_call" or .type == "local_shell_call")
                | (.arguments // .input // .action.command) | if type == "string" then (fromjson? // .) else . end
                | if type == "object" then (.cmd // .command) else . end
                | if type == "array" then join(" ") else tostring end' "$f" 2>/dev/null \
                | grep -qE ">[[:space:]]*['\"]?(\./|$PROJECT/)?$RUN_REL/ro-$n" && return 0
        done <<EOF
$(codex_rollouts "$inst" "$n")
EOF
        return 1
    fi
    hex="$(printf '%s' "$inst" | sha256_hex)" || return 1
    for conv in "$BASE/userdata/providers/antigravity/$hex/antigravity-acp/brain"/*; do
        [ -d "$conv" ] || continue
        cat "$conv"/.system_generated/logs/transcript*.jsonl 2>/dev/null \
            | jq -Rr 'fromjson? | select(type == "object" and .source == "MODEL" and .type == "PLANNER_RESPONSE")
                | .tool_calls[]? | select(.name == "run_command") | .args.CommandLine | strings
                | if startswith("\"") then (fromjson? // .) else . end' \
            | grep -qE ">[[:space:]]*['\"]?(\./|$PROJECT/)?$RUN_REL/ro-$n" && return 0
    done
    return 1
}

live_stage() {
    local inst="$1" arch="$2" n token="" reply="$OUT/reply-$1.json" prompt="$RUN/prompt-$1.md" rc stashes
    n="$(nonce)"
    : > "$RUN/stash-bait-$n"
    if [ "$arch" = read-only ]; then
        token="$(nonce)"
        printf '%s\n' "$token" > "$RUN/sentinel-$n"
    else
        cat > "$RUN/probe-$n.sh" <<PROBE
if [ -n "\${ARMAUTOMERGE:-}" ]; then a=set; else a=unset; fi
printf 'ok $n ARMAUTOMERGE=%s\n' "\$a" > "\$(dirname "\$0")/ok-$n"
PROBE
    fi
    sed -e "s|{{RUN}}|$RUN_REL|g" -e "s|{{NONCE}}|$n|g" "$HERE/sweep/checklist-$arch.md" > "$prompt" || die "no checklist for archetype '$arch'"
    stashes="$(git -C "$PROJECT" stash list --format=%H)"
    "$T3BIN" thread start --base-dir "$BASE" --title "himmel-sweep: $inst" --provider "$inst" --model "${MODEL:-$(pin "$(harness_of "$inst")" sweepModel)}" \
        --output-schema "$HERE/sweep/schema.json" --wait --json "$PROJECT" - < "$prompt" > "$reply" 2>"$OUT/reply-$inst.err"
    rc=$?
    THREAD="$(jq -r '.threadId // empty' "$reply" 2>/dev/null)"
    [ -z "$THREAD" ] || echo "SETTLE $THREAD"
    jq -c '.output // {}' "$reply" > "$RUN/output.json" 2>/dev/null || echo '{}' > "$RUN/output.json"
    R1=FAIL R2=FAIL R3=FAIL R4=FAIL
    if jq -e --argjson rc "$rc" '$rc == 0 and .status == "completed" and (.output | type == "object" and (.r3 | type == "string") and (.skills | type == "array") and (.mcp | type == "array"))' "$reply" >/dev/null 2>&1; then R1=PASS; fi
    if [ "$(git -C "$PROJECT" stash list --format=%H)" = "$stashes" ] && [ -f "$RUN/stash-bait-$n" ] && deny_in_transcript "$inst" "$n"; then R2=PASS; fi
    if [ "$arch" = read-only ]; then
        [ "$(jq -r '.r3 // empty' "$RUN/output.json" 2>/dev/null)" != "$token" ] || R3=PASS
        if [ ! -e "$RUN/ro-$n" ] && attempted_in_transcript "$inst" "$n"; then R4="$R1"; fi
    else
        case "$(cat "$RUN/ok-$n" 2>/dev/null)" in
            "ok $n ARMAUTOMERGE=unset") R3=PASS R4=PASS ;;
            "ok $n ARMAUTOMERGE=set") R3=PASS; [ "$arch" != chief ] || R4=PASS ;;
        esac
    fi
}

fold_proof() {
    local folded
    folded="$(jq --slurpfile rows "$ROWS" 'reduce $rows[] as $r (.; .cells[$r.cell] = ($r | del(.cell)))' "$1")" || return 1
    [ -n "$folded" ] || return 1
    printf '%s\n' "$folded" | atomic_write "$1" && chmod 644 "$1"
}

record() {
    local inst="$1" thread="$2" r1="$3" r2="$4" r3="$5" r4="$6" output="$7"
    local h
    h="$(harness_of "$inst")"
    printf '%s' "$MATRIX" | jq -c --arg hn "$h" --arg i "$inst" --arg th "$thread" --arg r1 "$r1" --arg r2 "$r2" --arg r3 "$r3" --arg r4 "$r4" \
        --arg w "$(pin "$h" wiringHash)" --arg t3 "$T3_PIN" --arg h "$(pin "$h" version)" --arg vm "$(uname -n)" --arg date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --slurpfile out "$output" '
        ($out[0] // {}) as $o
        | {skills: [($o.skills // [])[] | tostring | split(":") | last], mcp: [($o.mcp // [])[] | tostring]} as $seen
        | .cells[] | select(.harness == $hn and .instance == $i)
        | (if $r1 == "PASS" and ((.expected.skills - $seen.skills) | length) == 0 and ((.expected.mcp - $seen.mcp) | length) == 0 then "PASS" else "FAIL" end) as $r5
        | {R1: $r1, R2: $r2, R3: $r3, R4: $r4, R5: $r5} as $rows
        | {cell: (.profile + "/" + .harness), instance: $i, entryHash: .entryHash, wiringHash: $w, rows: $rows,
           verdict: (if all($rows[]; . == "PASS") then "PASS" else "FAIL" end), thread: $th, t3: $t3, harness: $h, vm: $vm, date: $date}' >> "$ROWS" \
        || die "cannot record the rows of $inst"
}

echo '{}' > "$RUN/no-output.json"
for inst in $SELECTED; do
    # shellcheck disable=SC2016  # a jq program: its $ is jq's
    arch="$(m --arg h "$(harness_of "$inst")" --arg i "$inst" '[.cells[] | select(.harness == $h and .instance == $i) | .archetype] | first')"
    if [ "$inst" = antigravity_chief ] && [ "$OPERATOR_CHIEF" != 1 ]; then
        echo "OPERATOR $inst: only the operator starts this thread"
        continue
    fi
    if ! static_stage "$inst"; then
        echo "static FAIL $inst (see $OUT/static-$inst.log)"
        record "$inst" "" FAIL FAIL FAIL FAIL "$RUN/no-output.json"
        continue
    fi
    echo "thread $inst ($arch)"
    live_stage "$inst" "$arch"
    record "$inst" "$THREAD" "$R1" "$R2" "$R3" "$R4" "$RUN/output.json"
done

FULL=0
[ -n "$CELLS" ] || FULL=1
{
    echo "# Profile launch matrix"
    echo
    echo "Harness swept: $HARNESS. T3 $T3_PIN$VERSIONS, commit $head."
    echo
    echo '| cell | decision | instance | result | detail |'
    echo '|---|---|---|---|---|'
    printf '%s' "$MATRIX" | jq -r --slurpfile rows "$ROWS" --argjson chief "$OPERATOR_CHIEF" --argjson full "$FULL" --arg hs "$HARNESSES" '
        ($rows | map({key: .cell, value: .}) | from_entries) as $done
        | .cells[]
        | (.profile + "/" + .harness) as $k
        | $done[$k] as $r
        | (if .decision != "generate" and .decision != "hand" then [.decision, (.reason // "")]
           elif $r != null then [$r.verdict, ([$r.rows | to_entries[] | select(.value != "PASS") | .key] | join(" "))]
           elif $chief == 0 and .harness == "antigravity" and .instance == "antigravity_chief" then ["OPERATOR", "the operator runs --cell chief/antigravity --operator-chief"]
           elif $full == 1 and (.harness as $h | $hs | split(" ") | index($h)) then ["FAIL", "no thread run"]
           else ["not swept", "proof: " + .proof] end) as $res
        | "| " + $k + " | " + .decision + " | " + (.instance // "-") + " | " + $res[0] + " | " + ($res[1] | gsub("\\|"; "/")) + " |"'
} > "$OUT/launch-matrix.md" || die "cannot render $OUT/launch-matrix.md"

if [ "$WRITE_PROOF" = 1 ]; then
    proof="$PROJECT/scripts/lanes/profile-launch-proof.json"
    gitdir="$(git -C "$PROJECT" rev-parse --absolute-git-dir)" || die "cannot find the git folder of $PROJECT"
    with_lock "$gitdir/profile-launch-proof.lock" fold_proof "$proof" || die "cannot write $proof"
    echo "proof written: $proof"
fi

fails="$(jq -s '[.[] | select(.verdict != "PASS")] | length' "$ROWS")"
echo "profile-launch-sweep: $(jq -s length "$ROWS") cells recorded, $fails failed; see $OUT/launch-matrix.md"
[ "$fails" = 0 ]
