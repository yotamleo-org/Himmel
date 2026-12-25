#!/usr/bin/env bash
# Smoke test for scripts/hooks/guard-pr-check-literal.sh.
#
# Builds a throwaway himmel-shaped fixture — an "origin" repo carrying
# scripts/cr/pr-check-context.sh and scripts/guardrails/lib.sh on main, a
# primary clone (the HIMMEL_REPO anchor) and a linked worktree off it — then
# feeds the hook PreToolUse payloads for the bare /pr-check step-0 literal
# under each of the three runbook conditions, failing one at a time.
#
# Usage: bash scripts/hooks/test-guard-pr-check-literal.sh
#
# Exit codes:
#   0 - all cases passed
#   1 - at least one case failed
set -uo pipefail

HOOK="$(cd "$(dirname "$0")" && pwd)/guard-pr-check-literal.sh"
LITERAL='bash scripts/cr/pr-check-context.sh'
ENV_LITERAL='bash scripts/cr/pr-check-env.sh CR_CLAUDE_AGENTS'

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY

FAILED=0
TMP_BASE="$(mktemp -d "${TMPDIR:?}/guard-pr-check-literal-XXXXXX")" || { echo "FAIL mktemp"; exit 1; }
trap 'rmdir "$TMP_BASE"' EXIT
mkdir -m 700 "$TMP_BASE-d" || { echo "FAIL mkdir $TMP_BASE-d"; exit 1; }
TMP_ROOT="$TMP_BASE-d"
trap 'rm -rf "$TMP_ROOT"' EXIT
rmdir "$TMP_BASE" || { echo "FAIL rmdir $TMP_BASE"; exit 1; }
mkdir "$TMP_ROOT/fx" || exit 1
TMP="$(cd "$TMP_ROOT/fx" && pwd -P)"

g() { git -c user.name=t -c user.email=t@t -c init.defaultBranch=main -c commit.gpgsign=false "$@"; }

ORIGIN="$TMP/origin"
PRIMARY="$TMP/himmel"
WT="$TMP/wt"
mkdir -p "$ORIGIN/scripts/cr" "$ORIGIN/scripts/guardrails" "$ORIGIN/scripts/lib" "$ORIGIN/docs" \
    "$ORIGIN/scripts/handover/chief-kit"
g init -q "$ORIGIN"
echo 'echo anchor' >"$ORIGIN/scripts/cr/pr-check-context.sh"
echo 'echo step0' >"$ORIGIN/scripts/cr/pr-check-step0.sh"
echo ': lib' >"$ORIGIN/scripts/guardrails/lib.sh"
echo 'echo env' >"$ORIGIN/scripts/cr/pr-check-env.sh"
echo ': dotenv' >"$ORIGIN/scripts/lib/load-dotenv.sh"
echo ': other lib' >"$ORIGIN/scripts/lib/other.sh"
for t in anchor-handoff.sh clear-review-marker.sh \
    cr-scores.sh doc-freshness-advisory.sh docs-audit-panel.sh impacted-suites.sh \
    known-findings.sh ledger-append.sh orphan-check.sh panel-first-pass.sh \
    review-round.sh write-verdicts.sh; do
    echo "echo $t" >"$ORIGIN/scripts/cr/$t"
done
echo 'echo mog' >"$ORIGIN/scripts/handover/merge-on-green.sh"
echo 'echo mfp' >"$ORIGIN/scripts/handover/merge-fork-pr.sh"
echo 'echo go' >"$ORIGIN/scripts/handover/chief-kit/go.sh"
echo 'echo gate' >"$ORIGIN/scripts/handover/chief-kit/himmel-gate.sh"
echo 'echo verdict' >"$ORIGIN/scripts/handover/chief-kit/write-verdict.sh"
echo 'echo wait' >"$ORIGIN/scripts/handover/chief-kit/chief-wait.sh"
echo ': go-gate' >"$ORIGIN/scripts/lib/go-gate.sh"
echo ': handover-path' >"$ORIGIN/scripts/lib/handover-path.sh"
echo 'echo bullet' >"$ORIGIN/scripts/handover/chief-kit/append-results.sh"
echo 'doc' >"$ORIGIN/docs/a.md"
g -C "$ORIGIN" add -A
g -C "$ORIGIN" commit -qm base
g clone -q "$ORIGIN" "$PRIMARY"
g -C "$PRIMARY" worktree add -q -b feat/x "$WT" refs/remotes/origin/main
OTHER="$TMP/other"
mkdir -p "$OTHER/scripts/cr"
g init -q "$OTHER"
echo x >"$OTHER/scripts/cr/pr-check-context.sh"
g -C "$OTHER" add -A
g -C "$OTHER" commit -qm o

payload() {
    jq -cn --arg c "$1" --arg d "$2" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}'
}

run() {
    local label="$1" want="$2" input="$3" rc err
    shift 3
    err="$(printf '%s' "$input" | env -u HIMMEL_REPO "$@" bash "$HOOK" 2>&1 >/dev/null)"
    rc=$?
    if [ "$rc" = "$want" ]; then
        echo "PASS $label (rc=$rc)${err:+ - ${err%%$'\n'*}}"
    else
        echo "FAIL $label - expected rc=$want, got rc=$rc; stderr: $err"
        FAILED=$((FAILED + 1))
    fi
    LAST_ERR="$err"
}

SPELLING_DENY='spelling of merge-on-green.sh is refused'
no_spelling_deny() {
    if grep -qF -- "$SPELLING_DENY" <<<"$LAST_ERR"; then
        echo "FAIL $1 - stderr carries the spelling refusal: $LAST_ERR"
        FAILED=$((FAILED + 1))
    else
        echo "PASS $1 - no spelling refusal"
    fi
}

need_line() {
    if grep -qxF -- "$2" <<<"$LAST_ERR"; then
        echo "PASS $1"
    else
        echo "FAIL $1 - stderr has no line equal to '$2': $LAST_ERR"
        FAILED=$((FAILED + 1))
    fi
}

no_line_starting() {
    local line bad=0
    while IFS= read -r line; do
        case "$line" in "$2"*) bad=1 ;; esac
    done <<<"$LAST_ERR"
    if [ "$bad" -eq 0 ]; then
        echo "PASS $1"
    else
        echo "FAIL $1 - a stderr line starts with '$2': $LAST_ERR"
        FAILED=$((FAILED + 1))
    fi
}

need_in_err() {
    if grep -qF -- "$2" <<<"$LAST_ERR"; then
        echo "PASS $1"
    else
        echo "FAIL $1 - stderr lacks '$2': $LAST_ERR"
        FAILED=$((FAILED + 1))
    fi
}

HR="HIMMEL_REPO=$PRIMARY"

joined=$(eval "$(sed -n '/^norm() {$/,/^}$/p' "$HOOK")" && norm a/b/c && printf '%s' "$REPLY")
if [ "$joined" = a/b/c ]; then
    echo "PASS 12779 norm joins with / on the running bash"
else
    echo "FAIL 12779 norm a/b/c returned '$joined' on bash $BASH_VERSION"
    FAILED=$((FAILED + 1))
fi

mkdir -p "$TMP/legacy/hooks"
ln -s "$(dirname "$HOOK")/../lib" "$TMP/legacy/lib"
# shellcheck disable=SC2016 # replace version expressions, not their expanded values
sed 's/${BASH_VERSINFO\[0\]}/3/g; s/${BASH_VERSINFO\[1\]}/2/g' "$HOOK" > "$TMP/legacy/hooks/guard-pr-check-literal.sh"
SAVED_HOOK="$HOOK"
HOOK="$TMP/legacy/hooks/guard-pr-check-literal.sh"
# shellcheck disable=SC2016 # literal command payloads, never executed
run "7120 legacy bash: hex-escaped git grep opener denies" 2 \
    "$(payload "git grep \$'\\x2dObash' -- scripts/cr/pr-check-env.sh" "$WT")" "$HR"
# shellcheck disable=SC2016
run "7120 legacy bash: hex-escaped git rebase executor denies" 2 \
    "$(payload "\$'\\x67'it rebase -x scripts/cr/pr-check-env.sh main" "$WT")" "$HR"
run "7120 legacy bash: plain git pathspec read allows" 0 \
    "$(payload 'git grep foo -- scripts/cr/pr-check-env.sh' "$WT")" "$HR"
HOOK="$SAVED_HOOK"

run "clean himmel-lane worktree root, no cr/lib diff -> allow" 0 "$(payload "$LITERAL" "$WT")" "$HR"
[ -z "$LAST_ERR" ] || { echo "FAIL allow is silent - stderr: $LAST_ERR"; FAILED=$((FAILED + 1)); }
run "pr-check-env literal on a clean root -> allow" 0 "$(payload "$ENV_LITERAL" "$WT")" "$HR"
echo ': edited' >>"$WT/scripts/lib/other.sh"
run "an unguarded scripts/lib/ diff -> allow" 0 "$(payload "$LITERAL" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/lib/other.sh
run "primary checkout root -> allow" 0 "$(payload "$LITERAL" "$PRIMARY")" "$HR"
run "HIMMEL_REPO with a trailing slash -> allow" 0 "$(payload "$LITERAL" "$WT")" "HIMMEL_REPO=$PRIMARY/"
run "a ./ spelling on a clean root -> allow" 0 "$(payload "bash ./scripts/cr/pr-check-context.sh" "$WT")" "$HR"

echo 'echo newer' >"$PRIMARY/scripts/cr/pr-check-context.sh"
run "anchor's scripts/cr/ differs from the worktree -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
need_in_err "deny names the anchor as the base" "HIMMEL_REPO"
g -C "$PRIMARY" checkout -q -- scripts/cr/pr-check-context.sh
chmod +x "$WT/scripts/cr/pr-check-context.sh"
run "chmod +x on pr-check-context.sh -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
chmod -x "$WT/scripts/cr/pr-check-context.sh"
mkdir -p "$TMP/nosort-bin"
for t in bash env jq git awk find paste wc tr comm cat realpath basename dirname grep sed; do
    tp=$(command -v "$t") && ln -sf "$tp" "$TMP/nosort-bin/$t"
done
run "a PATH without sort -> deny (fail closed)" 2 "$(payload "$LITERAL" "$WT")" "$HR" "PATH=$TMP/nosort-bin"
need_in_err "deny names the missing tool" "'sort' is not on PATH"
mkdir -p "$TMP/notr-bin"
for t in bash env jq git awk find paste wc sort comm cat realpath basename dirname grep sed; do
    tp=$(command -v "$t") && ln -sf "$tp" "$TMP/notr-bin/$t"
done
run "a PATH without tr -> deny (fail closed)" 2 "$(payload "$LITERAL" "$WT")" "$HR" "PATH=$TMP/notr-bin"
need_in_err "deny names the missing tr" "'tr' is not on PATH"
mkdir -p "$TMP/elsewhere/scripts/cr"
run "cd elsewhere && the literal, clean root -> deny" 2 \
    "$(payload "cd $TMP/elsewhere && $LITERAL" "$WT")" "$HR"
need_in_err "deny names the directory change" "changes directory"
run "pushd elsewhere; the literal, clean root -> deny" 2 \
    "$(payload "pushd $TMP/elsewhere; $LITERAL" "$WT")" "$HR"
run "a ../ path out of the root, clean root -> deny" 2 \
    "$(payload "bash ../elsewhere/scripts/cr/pr-check-context.sh" "$WT")" "$HR"
run "a path under another directory, clean root -> deny" 2 \
    "$(payload "bash docs/scripts/cr/pr-check-context.sh" "$WT")" "$HR"
ln -s "$TMP/elsewhere/scripts" "$WT/scripts/x"
run "scripts/x/../cr/ through a symlinked dir, clean root -> deny" 2 \
    "$(payload "bash scripts/x/../cr/pr-check-context.sh" "$WT")" "$HR"
rm "$WT/scripts/x"
run "env -C elsewhere and the literal, clean root -> deny" 2 \
    "$(payload "env -C $TMP/elsewhere $LITERAL" "$WT")" "$HR"
need_in_err "deny names the directory change" "changes directory"
run "env -C with a relative dir and the literal, clean root -> deny" 2 \
    "$(payload "env -C elsewhere $LITERAL" "$WT")" "$HR"
run "cp over the script; the literal, clean root -> deny" 2 \
    "$(payload "cp $TMP/x.sh scripts/cr/pr-check-context.sh; $LITERAL" "$WT")" "$HR"
need_in_err "deny names the compound" "not one simple command"
run "timeout 60 and the literal, clean root -> deny" 2 \
    "$(payload "timeout 60 $LITERAL" "$WT")" "$HR"
run "BASH_ENV= and the literal, clean root -> deny" 2 \
    "$(payload "BASH_ENV=$TMP/x.sh $LITERAL" "$WT")" "$HR"
need_in_err "deny names the VAR= prefix" "VAR= prefix"
echo doc2 >"$WT/docs/a.md"
run "an unrelated (docs) diff -> allow" 0 "$(payload "$LITERAL" "$WT")" "$HR"
g -C "$WT" checkout -q -- docs/a.md

REPO_ROOT="$(cd "$(dirname "$HOOK")/../.." && pwd)"
cr_rows() {
    grep -ohE '"Bash\([^"]*scripts/cr/[A-Za-z0-9._-]+\.sh' "$@" \
        | grep -oE 'scripts/cr/[A-Za-z0-9._-]+\.sh' | sed 's|.*/||' | LC_ALL=C sort -u
}
printf '{"allow": ["Bash(./scripts/cr/newgate.sh *)"]}\n' >"$TMP/rows.json"
if [ "$(cr_rows "$TMP/rows.json")" = "newgate.sh" ]; then
    echo "PASS a ./scripts/cr/ row is derived"
else
    echo "FAIL a ./scripts/cr/ row is not derived: $(cr_rows "$TMP/rows.json")"
    FAILED=$((FAILED + 1))
fi
derived=$(cr_rows "$REPO_ROOT/.claude/settings.json" "$REPO_ROOT/scripts/lanes/plugin-profiles.json")
declared=$(sed -n "/^TARGETS='/,/'\$/p" "$HOOK" | sed "s/^TARGETS=//; s/'//g" | tr ' ' '\n' | grep . | LC_ALL=C sort -u)
if [ -n "$derived" ] && [ "$derived" = "$declared" ]; then
    echo "PASS hook TARGETS equal the allow rows' scripts/cr entries ($(printf '%s\n' "$derived" | wc -l | tr -d ' '))"
else
    echo "FAIL hook TARGETS drift from the allow rows - rows: $(printf '%s' "$derived" | tr '\n' ' ') - hook: $(printf '%s' "$declared" | tr '\n' ' ')"
    FAILED=$((FAILED + 1))
fi
for t in $derived; do
    run "clean tree, bash scripts/cr/$t -> allow" 0 "$(payload "bash scripts/cr/$t" "$WT")" "$HR"
    echo ': edited' >>"$WT/scripts/cr/$t"
    run "edited entry, bash scripts/cr/$t -> deny" 2 "$(payload "bash scripts/cr/$t" "$WT")" "$HR"
    g -C "$WT" checkout -q -- "scripts/cr/$t"
done
RR='bash scripts/cr/review-round.sh start --branch feat/x'
echo ': edited' >>"$WT/scripts/cr/anchor-handoff.sh"
run "edited anchor-handoff.sh, review-round -> deny" 2 "$(payload "$RR" "$WT")" "$HR"
need_in_err "deny names the hand-off" "scripts/cr/anchor-handoff.sh"
g -C "$WT" checkout -q -- scripts/cr/anchor-handoff.sh
echo ': edited' >>"$WT/scripts/cr/cr-scores.sh"
run "sibling cr-scores.sh edited, review-round -> allow" 0 "$(payload "$RR" "$WT")" "$HR"
run "sibling cr-scores.sh edited, pr-check-context -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/cr/cr-scores.sh
chmod +x "$WT/scripts/cr/review-round.sh"
run "chmod +x on review-round.sh -> deny" 2 "$(payload "$RR" "$WT")" "$HR"
chmod -x "$WT/scripts/cr/review-round.sh"
for f in review-round.sh anchor-handoff.sh; do
    mv "$WT/scripts/cr/$f" "$TMP/$f.real"
    ln -s "$TMP/$f.real" "$WT/scripts/cr/$f"
    run "symlinked $f, review-round -> deny" 2 "$(payload "$RR" "$WT")" "$HR"
    rm "$WT/scripts/cr/$f"
    mv "$TMP/$f.real" "$WT/scripts/cr/$f"
done
run "entry and hand-off restored, review-round -> allow" 0 "$(payload "$RR" "$WT")" "$HR"
mv "$WT/scripts/cr" "$WT/scripts/cr-real"
ln -s cr-real "$WT/scripts/cr"
run "symlinked scripts/cr dir, review-round -> deny" 2 "$(payload "$RR" "$WT")" "$HR"
run "symlinked scripts/cr dir, pr-check-context -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
rm "$WT/scripts/cr"
mv "$WT/scripts/cr-real" "$WT/scripts/cr"
run "scripts/cr dir restored, review-round -> allow" 0 "$(payload "$RR" "$WT")" "$HR"

MOG='bash scripts/handover/merge-on-green.sh'
GO='bash scripts/handover/chief-kit/go.sh'
run "clean tree, bash scripts/handover/merge-on-green.sh -> allow" 0 "$(payload "$MOG" "$WT")" "$HR"
no_spelling_deny "clean tree, relative merge-on-green.sh"
run "clean tree, bash scripts/handover/chief-kit/go.sh -> allow" 0 "$(payload "$GO" "$WT")" "$HR"
echo ': edited' >>"$WT/scripts/handover/merge-on-green.sh"
run "edited merge-on-green.sh -> deny" 2 "$(payload "$MOG" "$WT")" "$HR"
need_in_err "deny names merge-on-green.sh" "scripts/handover/merge-on-green.sh"
g -C "$WT" checkout -q -- scripts/handover/merge-on-green.sh
echo ': edited' >>"$WT/scripts/handover/chief-kit/go.sh"
run "edited go.sh -> deny" 2 "$(payload "$GO" "$WT")" "$HR"
need_in_err "deny names go.sh" "scripts/handover/chief-kit/go.sh"
g -C "$WT" checkout -q -- scripts/handover/chief-kit/go.sh
echo ': edited' >>"$WT/scripts/cr/anchor-handoff.sh"
run "edited anchor-handoff.sh, merge-on-green -> deny" 2 "$(payload "$MOG" "$WT")" "$HR"
need_in_err "deny names the hand-off" "scripts/cr/anchor-handoff.sh"
run "edited anchor-handoff.sh, go.sh -> deny" 2 "$(payload "$GO" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/cr/anchor-handoff.sh
echo ': edited' >>"$WT/scripts/handover/merge-on-green.sh"
run "merge-on-green.sh edited, go.sh -> allow" 0 "$(payload "$GO" "$WT")" "$HR"
run "merge-on-green.sh edited, review-round -> allow" 0 "$(payload "$RR" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/handover/merge-on-green.sh
MFP='bash scripts/handover/merge-fork-pr.sh'
run "clean tree, bash scripts/handover/merge-fork-pr.sh -> allow" 0 "$(payload "$MFP" "$WT")" "$HR"
echo ': edited' >>"$WT/scripts/handover/merge-fork-pr.sh"
run "edited merge-fork-pr.sh -> deny" 2 "$(payload "$MFP" "$WT")" "$HR"
need_in_err "deny names merge-fork-pr.sh" "scripts/handover/merge-fork-pr.sh"
need_in_err "merge-fork-pr.sh deny prints the anchored spelling" "bash $PRIMARY/scripts/handover/merge-fork-pr.sh <args>"
g -C "$WT" checkout -q -- scripts/handover/merge-fork-pr.sh
echo ': edited' >>"$WT/scripts/cr/anchor-handoff.sh"
run "edited anchor-handoff.sh, merge-fork-pr -> deny" 2 "$(payload "$MFP" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/cr/anchor-handoff.sh
run "merge-fork-pr.sh restored -> allow" 0 "$(payload "$MFP" "$WT")" "$HR"
chmod +x "$WT/scripts/handover/chief-kit/go.sh"
run "chmod +x on go.sh -> deny" 2 "$(payload "$GO" "$WT")" "$HR"
chmod -x "$WT/scripts/handover/chief-kit/go.sh"
mv "$WT/scripts/handover/merge-on-green.sh" "$TMP/mog.real"
ln -s "$TMP/mog.real" "$WT/scripts/handover/merge-on-green.sh"
run "symlinked merge-on-green.sh -> deny" 2 "$(payload "$MOG" "$WT")" "$HR"
rm "$WT/scripts/handover/merge-on-green.sh"
mv "$TMP/mog.real" "$WT/scripts/handover/merge-on-green.sh"
mv "$WT/scripts/handover" "$WT/scripts/handover-real"
ln -s handover-real "$WT/scripts/handover"
run "symlinked scripts/handover dir, merge-on-green -> deny" 2 "$(payload "$MOG" "$WT")" "$HR"
run "symlinked scripts/handover dir, merge-fork-pr -> deny" 2 "$(payload "$MFP" "$WT")" "$HR"
rm "$WT/scripts/handover"
mv "$WT/scripts/handover-real" "$WT/scripts/handover"
mv "$WT/scripts/handover/chief-kit" "$WT/scripts/handover/chief-kit-real"
ln -s chief-kit-real "$WT/scripts/handover/chief-kit"
run "symlinked chief-kit dir, go.sh -> deny" 2 "$(payload "$GO" "$WT")" "$HR"
rm "$WT/scripts/handover/chief-kit"
mv "$WT/scripts/handover/chief-kit-real" "$WT/scripts/handover/chief-kit"
run "handover writers restored, merge-on-green -> allow" 0 "$(payload "$MOG" "$WT")" "$HR"
run "handover writers restored, go.sh -> allow" 0 "$(payload "$GO" "$WT")" "$HR"
WV='bash scripts/handover/chief-kit/write-verdict.sh'
run "clean tree, bash scripts/handover/chief-kit/write-verdict.sh -> allow" 0 "$(payload "$WV" "$WT")" "$HR"
echo ': edited' >>"$WT/scripts/handover/chief-kit/write-verdict.sh"
run "tampered worktree write-verdict.sh -> deny" 2 "$(payload "$WV" "$WT")" "$HR"
need_in_err "deny names write-verdict.sh" "scripts/handover/chief-kit/write-verdict.sh"
g -C "$WT" checkout -q -- scripts/handover/chief-kit/write-verdict.sh
CW='bash scripts/handover/chief-kit/chief-wait.sh'
run "clean tree, bash scripts/handover/chief-kit/chief-wait.sh -> allow" 0 "$(payload "$CW" "$WT")" "$HR"
echo ': edited' >>"$WT/scripts/handover/chief-kit/chief-wait.sh"
run "tampered worktree chief-wait.sh -> deny" 2 "$(payload "$CW" "$WT")" "$HR"
need_in_err "deny names chief-wait.sh" "scripts/handover/chief-kit/chief-wait.sh"
g -C "$WT" checkout -q -- scripts/handover/chief-kit/chief-wait.sh

ORIGIN2="$TMP/origin2"
PRIMARY2="$TMP/himmel2"
WT2="$TMP/wt2"
WT2OLD="$TMP/wt2old"
H2="$ORIGIN2/scripts/handover"
cp -R "$ORIGIN" "$ORIGIN2"
rm -rf "$ORIGIN2/.git"
[ -d "$H2/chief-kit" ] && mv "$H2/chief-kit" "$H2/console-kit"
g init -q "$ORIGIN2"
g -C "$ORIGIN2" add -A
g -C "$ORIGIN2" commit -qm base
old_layout="$(g -C "$ORIGIN2" rev-parse HEAD)"
g -C "$ORIGIN2" mv scripts/handover/console-kit scripts/handover/chief-kit
g -C "$ORIGIN2" commit -qm move
g clone -q "$ORIGIN2" "$PRIMARY2"
g -C "$PRIMARY2" worktree add -q -b feat/y "$WT2" refs/remotes/origin/main
g -C "$PRIMARY2" worktree add -q -b feat/old "$WT2OLD" "$old_layout"
HR2="HIMMEL_REPO=$PRIMARY2"
OLDKIT=scripts/handover/console-kit
NEWKIT=scripts/handover/chief-kit
for s in go write-verdict chief-wait himmel-gate; do
    run "new layout, clean tree, bash $NEWKIT/$s.sh -> allow" 0 "$(payload "bash $NEWKIT/$s.sh" "$WT2")" "$HR2"
    run "old layout, clean tree, bash $OLDKIT/$s.sh -> allow" 0 "$(payload "bash $OLDKIT/$s.sh" "$WT2OLD")" "$HR2"
done
run "new layout, bash $NEWKIT/console-wait.sh -> deny" 2 "$(payload "bash $NEWKIT/console-wait.sh" "$WT2")" "$HR2"
for wt in "$WT2" "$WT2OLD"; do
    run "anchor's dispatcher from ${wt##*/} -> allow" 0 \
        "$(payload "bash \"\$HIMMEL_REPO/$NEWKIT/himmel-gate.sh\" orphan-check 12" "$wt")" "$HR2"
    no_spelling_deny "anchor's dispatcher from ${wt##*/}"
done
for s in go write-verdict; do
    echo ': edited' >>"$WT2/$NEWKIT/$s.sh"
    run "new layout, edited $s.sh -> deny" 2 "$(payload "bash $NEWKIT/$s.sh" "$WT2")" "$HR2"
    g -C "$WT2" checkout -q -- "$NEWKIT/$s.sh"
    echo ': edited' >>"$WT2OLD/$OLDKIT/$s.sh"
    run "old layout, edited $s.sh -> deny" 2 "$(payload "bash $OLDKIT/$s.sh" "$WT2OLD")" "$HR2"
    g -C "$WT2OLD" checkout -q -- "$OLDKIT/$s.sh"
done
run "new layout, go.sh via the old kit path -> deny" 2 "$(payload "bash $OLDKIT/go.sh" "$WT2")" "$HR2"
need_in_err "deny names the new spelling" "spell it scripts/handover/chief-kit/"
run "old layout, go.sh via the new kit path -> deny" 2 "$(payload "bash $NEWKIT/go.sh" "$WT2OLD")" "$HR2"
ln -s chief-kit "$WT2/$OLDKIT"
run "a symlink at the old kit path, go.sh via the new path -> deny" 2 "$(payload "bash $NEWKIT/go.sh" "$WT2")" "$HR2"
run "a symlink at the old kit path, go.sh via the old path -> deny" 2 "$(payload "bash $OLDKIT/go.sh" "$WT2")" "$HR2"
rm "$WT2/$OLDKIT"
run "the symlink removed, go.sh -> allow" 0 "$(payload "bash $NEWKIT/go.sh" "$WT2")" "$HR2"
mv "$WT2OLD/$OLDKIT" "$WT2OLD/scripts/handover/kit-real"
ln -s kit-real "$WT2OLD/$OLDKIT"
run "old layout through a symlinked kit, go.sh -> deny" 2 "$(payload "bash $OLDKIT/go.sh" "$WT2OLD")" "$HR2"
rm "$WT2OLD/$OLDKIT"
mv "$WT2OLD/scripts/handover/kit-real" "$WT2OLD/$OLDKIT"
run "old layout restored, go.sh -> allow" 0 "$(payload "bash $OLDKIT/go.sh" "$WT2OLD")" "$HR2"
cp -R "$WT2OLD/$OLDKIT" "$WT2OLD/$NEWKIT"
echo ': edited' >>"$WT2OLD/$NEWKIT/go.sh"
run "both kit dirs, go.sh via the new path -> deny" 2 "$(payload "bash $NEWKIT/go.sh" "$WT2OLD")" "$HR2"
run "both kit dirs, go.sh via the old path -> deny" 2 "$(payload "bash $OLDKIT/go.sh" "$WT2OLD")" "$HR2"
rm -rf "${WT2OLD:?}/$NEWKIT"
lacks=$OLDKIT
[ -d "$WT/$OLDKIT" ] && lacks=$NEWKIT
run "first fixture, go.sh via the kit path it lacks -> deny" 2 "$(payload "bash $lacks/go.sh" "$WT")" "$HR"

# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'literal $HIMMEL_REPO/ prefix, clean tree -> deny (merge carve-out)' 2 \
    "$(payload 'bash "$HIMMEL_REPO/scripts/handover/merge-on-green.sh"' "$WT")" "$HR"
echo ': edited' >>"$WT/scripts/handover/merge-on-green.sh"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'literal $HIMMEL_REPO/ prefix, edited branch -> deny (merge carve-out)' 2 \
    "$(payload 'bash "$HIMMEL_REPO/scripts/handover/merge-on-green.sh"' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `${HIMMEL_REPO}` text, never expanded here
run 'literal ${HIMMEL_REPO}/ braced prefix, edited branch -> deny (merge carve-out)' 2 \
    "$(payload 'bash "${HIMMEL_REPO}/scripts/handover/merge-on-green.sh"' "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/handover/merge-on-green.sh
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'literal $HIMMEL_REPO/ prefix onto a scripts/cr/ target -> allow' 0 \
    "$(payload 'bash "$HIMMEL_REPO/scripts/cr/pr-check-context.sh"' "$WT")" "$HR"
no_spelling_deny "literal anchor prefix onto a scripts/cr/ target"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'literal $HIMMEL_REPO/ prefix onto go.sh -> allow' 0 \
    "$(payload 'bash "$HIMMEL_REPO/scripts/handover/chief-kit/go.sh"' "$WT")" "$HR"
no_spelling_deny "literal anchor prefix onto go.sh"

# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'control: HIMMEL_REPO unset -> anchor-prefix step0 call still denies' 2 \
    "$(payload 'bash "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh"' "$WT")"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'control: HIMMEL_REPO empty -> anchor-prefix step0 call still denies' 2 \
    "$(payload 'bash "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh"' "$WT")" "HIMMEL_REPO="
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'HIMMEL_REPO correctly set to the anchor -> step0 call still allows' 0 \
    "$(payload 'bash "$HIMMEL_REPO/scripts/cr/pr-check-step0.sh"' "$WT")" "$HR"
no_spelling_deny 'step0 call through the anchor prefix'

# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'HIMMEL_REPO re-pointed with export; before the literal prefix -> deny' 2 \
    "$(payload 'export HIMMEL_REPO=.; bash "$HIMMEL_REPO/scripts/cr/pr-check-context.sh"' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'bare HIMMEL_REPO=. before the literal prefix -> deny' 2 \
    "$(payload 'HIMMEL_REPO=.; bash "$HIMMEL_REPO/scripts/cr/pr-check-context.sh"' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'env HIMMEL_REPO=. wrapper around the literal prefix -> deny' 2 \
    "$(payload "env HIMMEL_REPO=. bash -c 'bash \"\$HIMMEL_REPO/scripts/cr/pr-check-context.sh\"'" "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'source before the literal prefix (compound) -> deny' 2 \
    "$(payload 'source /dev/null; bash "$HIMMEL_REPO/scripts/handover/merge-on-green.sh"' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run "single-quoted \$HIMMEL_REPO never expands -> deny" 2 \
    "$(payload 'bash '"'"'$HIMMEL_REPO/scripts/cr/pr-check-context.sh'"'"'' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'backslash-escaped $HIMMEL_REPO never expands -> deny' 2 \
    "$(payload 'bash \$HIMMEL_REPO/scripts/cr/pr-check-context.sh' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `${HIMMEL_REPO:-.}` text, never expanded here
run '${HIMMEL_REPO:-.} default-value form is not the plain prefix -> deny' 2 \
    "$(payload 'bash "${HIMMEL_REPO:-.}/scripts/cr/pr-check-context.sh"' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO_X` text, never expanded here
run '$HIMMEL_REPO_X is a different variable, not a prefix match -> deny' 2 \
    "$(payload 'bash "$HIMMEL_REPO_X/scripts/cr/pr-check-context.sh"' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run 'literal prefix followed by a second scripts/cr/ command -> deny (compound)' 2 \
    "$(payload 'bash "$HIMMEL_REPO/scripts/cr/pr-check-context.sh"; bash scripts/cr/review-round.sh start --branch feat/x' "$WT")" "$HR"

# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run "stray single-quote before the dollar, inside double quotes -> deny" 2 \
    "$(payload 'bash "'"'"'$HIMMEL_REPO/scripts/cr/pr-check-context.sh"' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run "stray single-quote after the path, same word -> deny" 2 \
    "$(payload 'bash "$HIMMEL_REPO/scripts/cr/pr-check-context.sh'"'"'"' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run "stray backslash right before the dollar -> deny" 2 \
    "$(payload 'bash "\$HIMMEL_REPO/scripts/cr/pr-check-context.sh"' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run "fully single-quoted \$HIMMEL_REPO never expands -> deny" 2 \
    "$(payload "bash '\$HIMMEL_REPO/scripts/cr/pr-check-context.sh'" "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO` text, never expanded here
run "single-quoted with leading junk before the dollar -> deny" 2 \
    "$(payload "bash 'x \$HIMMEL_REPO/scripts/handover/chief-kit/go.sh'" "$WT")" "$HR"
PROBE4=$'bash \\\'"$HIMMEL_REPO/scripts/cr/pr-check-context.sh"'
run 'probe 4: backslash then double-quote before the dollar -> deny' 2 \
    "$(payload "$PROBE4" "$WT")" "$HR"
PROBE6=$'bash \'"$HIMMEL_REPO/scripts/cr/pr-check-context.sh"\''
run 'probe 6: the whole double-quoted prefix wrapped in single quotes -> deny' 2 \
    "$(payload "$PROBE6" "$WT")" "$HR"

# shellcheck disable=SC2016 # the literal `$HIMMEL_REPO`/`$PWD` text, never expanded here
run 'traversal plus a second $ after the prefix -> deny' 2 \
    "$(payload 'bash "$HIMMEL_REPO/../../../../../../..$PWD/scripts/cr/pr-check-context.sh"' "$WT")" "$HR"

run 'quoted arg on the anchored spelling -> deny (would loop without the fix)' 2 \
    "$(payload "bash \"\$HIMMEL_REPO/scripts/handover/merge-on-green.sh\" --branch 'x'" "$WT")" "$HR"
need_in_err "remedy offers the anchor's own path as the fallback" "bash $PRIMARY/scripts/handover/merge-on-green.sh <args>"
# shellcheck disable=SC2016 # the literal printed text
no_line_starting 'R3 quoted-arg deny prints no bash "$HIMMEL_REPO/ line' 'bash "$HIMMEL_REPO/'
# shellcheck disable=SC2016 # the literal printed text
no_line_starting 'R3 quoted-arg deny prints no bash $HIMMEL_REPO/ line' 'bash $HIMMEL_REPO/'

PCLI="$(cd "$(dirname "$0")/../lanes" && pwd)/plugin-profiles.mjs"
mkdir -p "$TMP/rules-home"
GEN_RULES="$(cd "$WT" && env HIMMEL_REPO="$WT" HOME="$TMP/rules-home" USERPROFILE="$TMP/rules-home" node "$PCLI" worker-impl 2>/dev/null | jq -r '.permissions.allow[]' 2>/dev/null)"
SETTINGS_ALLOW="$(jq -r '.permissions.allow[]' "$(cd "$(dirname "$0")/../.." && pwd)/.claude/settings.json" 2>/dev/null)"
RULES="$GEN_RULES
$SETTINGS_ALLOW"

printed_matches() {
    local label="$1" want="$2" cmd="$3" rule inner hit=no
    while IFS= read -r rule; do
        inner="${rule#Bash(}"
        inner="${inner%)}"
        case "$inner" in
            *':*')
                inner="${inner%:\*}"
                if [ "$cmd" = "$inner" ]; then hit=yes; break; fi
                case "$cmd" in "$inner "*) hit=yes; break ;; esac ;;
            *) if [ "$cmd" = "$inner" ]; then hit=yes; break; fi ;;
        esac
    done <<<"$RULES"
    if { [ "$want" = match ] && [ "$hit" = yes ]; } || { [ "$want" = nomatch ] && [ "$hit" = no ]; }; then
        echo "PASS $label"
    else
        echo "FAIL $label - expected $want, rule hit=$hit for: $cmd"
        FAILED=$((FAILED + 1))
    fi
}

restore_tree() { g -C "$WT" checkout -q -- "$1"; }
drifted() {
    echo ': edited' >>"$WT/$3"
    run "$1: relative spelling on a drifted tree -> deny" 2 "$(payload "$2" "$WT")" "$HR"
    ERR_OF="$LAST_ERR"
}

printed_bash_lines() { grep '^bash ' <<<"$ERR_OF" || true; }

followed() {
    local line cmd n=0
    drifted "$1" "$2" "$3"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        cmd="${line//<unquoted-args>/$4}"
        cmd="${cmd//<args>/$4}"
        n=$((n + 1))
        case "$cmd" in
            *"$WT"*) echo "FAIL $1 printed line $n names the worktree: $cmd"; FAILED=$((FAILED + 1)) ;;
        esac
        printed_matches "$1 printed line $n [$cmd] matches a held allow rule" match "$cmd"
        run "$1 printed line $n is allowed by this hook" 0 "$(payload "$cmd" "$WT")" "$HR"
    done <<<"$(printed_bash_lines)"
    if [ "$n" -eq 0 ]; then echo "FAIL $1 - the deny printed no bash line to follow: $ERR_OF"; FAILED=$((FAILED + 1)); fi
    restore_tree "$3"
}

if grep -qxF "Bash(bash $PRIMARY/scripts/handover/merge-on-green.sh:*)" <<<"$GEN_RULES"; then echo "PASS worker-impl allow rules generated, anchored at the primary"; else echo "FAIL the generated worker-impl rules lack the primary's merge-on-green rule: $GEN_RULES"; FAILED=$((FAILED + 1)); fi
if [ -n "$SETTINGS_ALLOW" ]; then echo "PASS project allow rules read"; else echo "FAIL could not read the project allow rules"; FAILED=$((FAILED + 1)); fi
followed "merge-on-green" "$MOG" scripts/handover/merge-on-green.sh "--go /g"
drifted "R3 merge-on-green" "$MOG" scripts/handover/merge-on-green.sh
LAST_ERR="$ERR_OF"
# shellcheck disable=SC2016 # the literal printed text
no_line_starting 'R3 refused-relative deny prints no bash "$HIMMEL_REPO/ line' 'bash "$HIMMEL_REPO/'
# shellcheck disable=SC2016 # the literal printed text
no_line_starting 'R3 refused-relative deny prints no bash $HIMMEL_REPO/ line' 'bash $HIMMEL_REPO/'
restore_tree scripts/handover/merge-on-green.sh
followed "himmel-gate" 'bash scripts/handover/chief-kit/himmel-gate.sh' scripts/handover/chief-kit/himmel-gate.sh "--x"

EXCL_FENCE="pr-check-context.sh pr-check-env.sh"
EXCL_NORULE="known-findings.sh doc-freshness-advisory.sh"
for ex in $EXCL_FENCE $EXCL_NORULE; do
    if grep -qx "$ex" <<<"$declared"; then echo "PASS exclusion $ex is a declared TARGET"; else echo "FAIL exclusion $ex is not a declared TARGET"; FAILED=$((FAILED + 1)); fi
done
for t in $declared; do
    case " $EXCL_FENCE " in *" $t "*) continue ;; esac
    case " $EXCL_NORULE " in
        *" $t "*)
            drifted "TARGET $t" "bash scripts/cr/$t" "scripts/cr/$t"
            need_in_err "TARGET $t remedy says the classifier judges it" "classifier judges it"
            while IFS= read -r line; do
                [ -n "$line" ] || continue
                printed_matches "TARGET $t anchored line matches no rule (declared)" nomatch "${line//<args>/--diff}"
            done <<<"$(printed_bash_lines)"
            restore_tree "scripts/cr/$t" ;;
        *) followed "TARGET $t" "bash scripts/cr/$t" "scripts/cr/$t" "--x" ;;
    esac
done

hdeclared=$(sed -n "/^HTARGETS='/,/'\$/p" "$HOOK" | sed "s/^HTARGETS=//; s/'//g" | tr ' ' '\n' | grep '^scripts/handover/chief-kit/' | sed 's|^scripts/handover/||')
if [ -n "$hdeclared" ]; then echo "PASS chief-kit HTARGETS derived ($(printf '%s\n' "$hdeclared" | wc -l | tr -d ' '))"; else echo "FAIL no chief-kit HTARGETS derived"; FAILED=$((FAILED + 1)); fi
for h in $hdeclared; do
    drifted "kit writer $h" "bash scripts/handover/$h" "scripts/handover/$h"
    printed_now="$(printed_bash_lines)"
    if grep -qF "scripts/handover/$h" <<<"$printed_now"; then echo "PASS kit writer $h remedy names its own script"; else echo "FAIL kit writer $h remedy does not name scripts/handover/$h: $ERR_OF"; FAILED=$((FAILED + 1)); fi
    restore_tree "scripts/handover/$h"
done

CRQ="bash scripts/cr/write-verdicts.sh"
CRF=scripts/cr/write-verdicts.sh
bash_lines_of_err() { grep '^bash ' <<<"$LAST_ERR" || true; }
denied_under() {
    echo ': edited' >>"$WT/$3"
    if [ "$4" = - ]; then run "$1: edited tree -> deny" 2 "$(payload "$2" "$WT")"
    else run "$1: edited tree -> deny" 2 "$(payload "$2" "$WT")" "HIMMEL_REPO=$4"; fi
}
remedy_exempt() {
    local label="$1" trig="$2" hr="$4" line cmd n=0
    denied_under "$label" "$trig" "$3" "$hr"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        n=$((n + 1))
        # shellcheck disable=SC2016 # the literal printed text
        case "$line" in
            'bash "$HIMMEL_REPO/'*) ;;
            *) echo "FAIL $label: printed line is not the exempt spelling: $line"; FAILED=$((FAILED + 1)) ;;
        esac
        cmd="${line//<unquoted-args>/--go /g}"
        run "$label: printed line [$cmd] is allowed" 0 "$(payload "$cmd" "$WT")" "HIMMEL_REPO=$hr"
    done <<<"$(bash_lines_of_err)"
    if [ "$n" -eq 0 ]; then echo "FAIL $label: the deny printed no exempt line: $LAST_ERR"; FAILED=$((FAILED + 1)); fi
    restore_tree "$3"
}
remedy_none() {
    denied_under "$1" "$2" "$3" "$4"
    if [ -z "$(bash_lines_of_err)" ] && grep -qF 'launching shell' <<<"$LAST_ERR"; then
        echo "PASS $1: no runnable line, points at the launching shell"
    else
        echo "FAIL $1: expected no ^bash line and a launching-shell pointer: $LAST_ERR"; FAILED=$((FAILED + 1))
    fi
    restore_tree "$3"
}

remedy_noexempt() {
    denied_under "$1" "$2" "$3" "$4"
    # shellcheck disable=SC2016 # the literal printed text
    no_line_starting "$1: prints no bash \"\$HIMMEL_REPO/ line" 'bash "$HIMMEL_REPO/'
    # shellcheck disable=SC2016 # the literal printed text
    no_line_starting "$1: prints no bash \$HIMMEL_REPO/ line" 'bash $HIMMEL_REPO/'
    need_in_err "$1: points at the chief merging" "the chief merges"
    restore_tree "$3"
}

mkdir -p "$TMP/wtv/.claude/worktrees/w"
g clone -q "$ORIGIN" "$TMP/sp ace"
remedy_exempt "space anchor" "$CRQ" $CRF "$TMP/sp ace"
remedy_exempt "anchor with .. in the middle" "$CRQ" $CRF "$PRIMARY/../himmel"
remedy_exempt "anchor ending in .." "$CRQ" $CRF "$PRIMARY/scripts/.."
remedy_none "unset HIMMEL_REPO" "$CRQ" $CRF -
remedy_none "plain worktree as HIMMEL_REPO" "$CRQ" $CRF "$WT"
remedy_none "worktree-named dir (no .git) as HIMMEL_REPO" "$CRQ" $CRF "$TMP/wtv/.claude/worktrees/w"
HERE_DIR="$PWD"
cd "$TMP" && remedy_none "relative HIMMEL_REPO" "$CRQ" $CRF "himmel"; cd "$HERE_DIR" || exit 1
remedy_noexempt "merge-on-green, space anchor" "bash scripts/handover/merge-on-green.sh --branch 'x'" scripts/handover/merge-on-green.sh "$TMP/sp ace"

ln -s "$PRIMARY" "$TMP/anchor-link"
denied_under "symlinked anchor" "$CRQ" $CRF "$TMP/anchor-link"
n=0
while IFS= read -r line; do
    [ -n "$line" ] || continue
    n=$((n + 1))
    cmd="${line//<args>/--go /g}"
    case "$cmd" in
        *anchor-link*) echo "FAIL symlinked anchor: printed line names the symlink: $cmd"; FAILED=$((FAILED + 1)) ;;
    esac
    printed_matches "symlinked anchor: printed line [$cmd] matches a held allow rule" match "$cmd"
done <<<"$(bash_lines_of_err)"
if [ "$n" -eq 0 ]; then echo "FAIL symlinked anchor: the deny printed no bash line: $LAST_ERR"; FAILED=$((FAILED + 1)); fi
restore_tree $CRF
printed_matches 'control: a printed worktree path matches no rule' nomatch "bash $WT/scripts/cr/write-verdicts.sh --go /g"

printed_matches 'control: quoted anchor path matches no rule' nomatch "bash \"$PRIMARY/scripts/handover/merge-on-green.sh\" --go /g"
# shellcheck disable=SC2016 # the literal text
printed_matches 'control: unquoted variable path matches no rule' nomatch 'bash $HIMMEL_REPO/scripts/handover/merge-on-green.sh --go /g'

MOGP=scripts/handover/merge-on-green.sh
ANCH="$PRIMARY/$MOGP"
W1="\"\$HIMMEL_REPO/$MOGP\""
W2="\"\${HIMMEL_REPO}/$MOGP\""
W3="\$HIMMEL_REPO/$MOGP"
W4="\${HIMMEL_REPO}/$MOGP"
NL=$'\n'
TAB=$'\t'
for w in "$W1" "$W2" "$W3" "$W4"; do
    run "R1 bash $w 1 --go x -> deny" 2 "$(payload "bash $w 1 --go x" "$WT")" "$HR"
    need_line "R1 [$w] prints the anchor literal" "bash $ANCH 1 --go x"
    need_in_err "R1 [$w] carries the spelling refusal" "$SPELLING_DENY"
    printed_matches "R1 [$w] printed line matches a held allow rule" match "bash $ANCH 1 --go x"
    run "R1 [$w] printed line is allowed by this hook" 0 "$(payload "bash $ANCH 1 --go x" "$WT")" "$HR"
done
run "R1b a tab before the prefix -> deny" 2 "$(payload "bash${TAB}$W1 1 --go x" "$WT")" "$HR"
need_line "R1b the printed line keeps the tab" "bash${TAB}$ANCH 1 --go x"
need_in_err "R1b says only the bash form matches an allow rule" "so the classifier judges this form"
for sep in // /./; do
    run "R1c [handover${sep}merge-on-green.sh] -> deny" 2 \
        "$(payload "bash \"\$HIMMEL_REPO/scripts/handover${sep}merge-on-green.sh\" 1 --go x" "$WT")" "$HR"
    need_line "R1c [$sep] prints the canonical anchor path" "bash $ANCH 1 --go x"
done
SPACE_ANCHOR="$TMP/sp ace"
run "R5 space anchor, bash form -> deny" 2 "$(payload "bash $W1 1 --go x" "$WT")" "HIMMEL_REPO=$SPACE_ANCHOR"
need_line "R5 space anchor prints the relative spelling" "bash $MOGP 1 --go x"
# shellcheck disable=SC2016 # the literal printed text
no_line_starting 'R5 space anchor prints no bash "$HIMMEL_REPO/ line' 'bash "$HIMMEL_REPO/'
run "R5 space anchor, bash -n -> deny" 2 "$(payload "bash -n $W1" "$WT")" "HIMMEL_REPO=$SPACE_ANCHOR"
no_line_starting "R5 space anchor, bash -n prints no runnable line" "bash "
need_in_err "R5 space anchor, bash -n says the chief merges" "the chief merges"
run "R6 bash -n on the path -> deny" 2 "$(payload "bash -n $W1" "$WT")" "$HR"
need_line "R6 the printed line keeps -n" "bash -n $ANCH"
for n in merge-on-green merge-fork-pr; do
    run "floor-1 [$n] writer of a file naming it -> deny" 2 \
        "$(payload "echo 'bash scripts/handover/$n.sh 1' > notes.sh" "$WT")" "$HR"
done
FP=scripts/handover/merge-fork-pr.sh
for w in "\"\$HIMMEL_REPO/$FP\"" "\"\${HIMMEL_REPO}/$FP\"" "\$HIMMEL_REPO/$FP" "\${HIMMEL_REPO}/$FP"; do
    run "floor-3 bash $w 1 -> deny" 2 "$(payload "bash $w 1" "$WT")" "$HR"
    need_line "floor-3 [$w] prints the anchor literal" "bash $PRIMARY/$FP 1"
    need_in_err "floor-3 [$w] names merge-fork-pr.sh in the refusal" "spelling of merge-fork-pr.sh is refused"
    need_in_err "floor-3 [$w] claims no allow rule for merge-fork-pr.sh" "no allow rule covers merge-fork-pr.sh"
done
run "floor-3 space anchor, merge-fork-pr -> deny" 2 "$(payload "bash \"\$HIMMEL_REPO/$FP\" 1" "$WT")" "HIMMEL_REPO=$TMP/sp ace"
need_line "floor-3 space anchor prints the relative spelling" "bash $FP 1"
run "R7 the path as write-verdict.sh's argument -> deny" 2 \
    "$(payload "bash scripts/handover/chief-kit/write-verdict.sh $W1 4918" "$WT")" "$HR"
need_line "R7 the printed line keeps the script and its argument" "bash scripts/handover/chief-kit/write-verdict.sh $ANCH 4918"
no_line_starting "R7 no direct merge-on-green line is printed" "bash $ANCH"
run "R8 worktree as HIMMEL_REPO -> deny" 2 "$(payload "bash $W1 1 --go x" "$WT")" "HIMMEL_REPO=$WT"
need_in_err "R8 points at the launching shell" "launching shell"
no_line_starting "R8 prints no runnable line" "bash "
run "R9 /usr/bin/cat on the path -> deny" 2 "$(payload "/usr/bin/cat $W1" "$WT")" "$HR" # gnu-ok: payload text fed to the hook, never executed
need_line "R9 the printed line is the caller's command with the path written out" "/usr/bin/cat $ANCH" # gnu-ok: payload text fed to the hook, never executed

run "the anchor literal spelling -> allow (left to the permission layer)" 0 "$(payload "bash $ANCH 1 --go x" "$WT")" "$HR"
no_spelling_deny "the anchor literal spelling"
for rd in "grep -n bash $W1" "grep -c . $W1" "echo bash $W1 1 --go x" "cat $W1"; do
    run "reader model [$rd] -> allow" 0 "$(payload "$rd" "$WT")" "$HR"
    no_spelling_deny "reader model [$rd]"
done
P1CMD="bash scripts/handover/chief-kit/write-verdict.sh $W1 \"x${NL}bash $ANCH 1 --go /g${NL}\""
run "P1 a quoted newline in an operand -> allow" 0 "$(payload "$P1CMD" "$WT")" "$HR"
no_line_starting "P1 prints no bash line" "bash "
no_spelling_deny "P1 a quoted newline"
run "P2 a quoted separator in an operand -> allow" 0 \
    "$(payload "bash scripts/handover/chief-kit/write-verdict.sh $W1 \"a;b\"" "$WT")" "$HR"
no_spelling_deny "P2 a quoted separator"
HASH_CH='#'
run "P3 a # before the word -> allow" 0 \
    "$(payload "bash scripts/handover/chief-kit/write-verdict.sh ${HASH_CH} $W1" "$WT")" "$HR"
no_spelling_deny "P3 a # before the word"
run "P3 a \${U:- ...} spanning the prefix keeps its deny" 2 \
    "$(payload "bash \${U:- \$HIMMEL_REPO/$MOGP }" "$WT")" "$HR"
no_spelling_deny "P3 a \${U:- ...} spanning the prefix"
EM=$'\xe2\x80\x83'
LOCALES=$(locale -a 2>/dev/null)
if grep -qiE '^c\.utf-?8$' <<<"$LOCALES"; then
    run "P4 an em space after the command word keeps its deny" 2 "$(payload "bash -n${EM}$W1" "$WT")" "$HR" LC_ALL=C.UTF-8
    no_spelling_deny "P4 an em space after the command word"
    run "P4 an em space inside the command word keeps its deny" 2 "$(payload "bash${EM}$W1 1 --go x" "$WT")" "$HR" LC_ALL=C.UTF-8
    no_spelling_deny "P4 an em space inside the command word"
else
    echo "SKIP P4 em space: no C.UTF-8 locale"
fi
run "an unterminated quote on a // word -> allow" 0 \
    "$(payload "bash \"\$HIMMEL_REPO/scripts/handover//merge-on-green.sh" "$WT")" "$HR"
no_spelling_deny "an unterminated quote on a // word"
run "P5 a quoted body re-read by a nested shell -> allow" 0 \
    "$(payload "bash -c \"echo \$HIMMEL_REPO/$MOGP 1\"" "$WT")" "$HR"
no_spelling_deny "P5 a quoted body"
run "F false: a glob word that is not the merge script -> allow" 0 \
    "$(payload "bash \$HIMMEL_REPO/scripts/handover/chief-kit/go.s?" "$WT")" "$HR"
no_spelling_deny "F false: a glob word"

echo ': edited' >>"$WT/scripts/lib/go-gate.sh"
run "go-gate.sh edited, go.sh clean -> deny" 2 "$(payload "$GO" "$WT")" "$HR"
need_in_err "deny names go-gate.sh" "scripts/lib/go-gate.sh"
g -C "$WT" checkout -q -- scripts/lib/go-gate.sh
echo ': edited' >>"$WT/scripts/lib/handover-path.sh"
run "handover-path.sh edited, go.sh clean -> deny" 2 "$(payload "$GO" "$WT")" "$HR"
need_in_err "deny names handover-path.sh" "scripts/lib/handover-path.sh"
g -C "$WT" checkout -q -- scripts/lib/handover-path.sh
run "go.sh's sibling libs restored -> allow" 0 "$(payload "$GO" "$WT")" "$HR"
echo ': edited' >>"$WT/scripts/lib/go-gate.sh"
run "go-gate.sh edited, merge-on-green unaffected -> allow" 0 "$(payload "$MOG" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/lib/go-gate.sh

echo ': edited' >>"$WT/scripts/handover/merge-on-green.sh"
for v in \
    'bash ./scripts/handover/merge-on-green.sh' \
    'bash scripts//handover/merge-on-green.sh' \
    'sh scripts/handover/merge-on-green.sh' \
    'source scripts/handover/merge-on-green.sh' \
    'env bash scripts/handover/merge-on-green.sh' \
    'bash scripts/handover/merge-on-green.s?' \
    'bash scripts/handover/merge-on-green.*'; do
    run "variant [$v] on an edited branch -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
run "the anchor's absolute path on an edited branch -> no-op" 0 \
    "$(payload "bash \"$PRIMARY/scripts/handover/merge-on-green.sh\"" "$WT")" "$HR"
run "mention (not run) of the edited file -> no-op" 0 \
    "$(payload "git diff -- scripts/handover/merge-on-green.sh" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/handover/merge-on-green.sh

for v in \
    "env -S 'ARMAUTOMERGE=1 bash scripts/handover/merge-on-green.sh\\c ignored'" \
    "env -S 'ARMAUTOMERGE=1 bash scripts/handover/merge-on-green.sh\\c'" \
    "env -vS 'bash scripts/handover/merge-on-green.sh\\c'" \
    "env --split-string='bash scripts/handover/merge-on-green.sh\\c'" \
    "env -S 'bash scripts/handover/merge-on-green.sh\\t'" \
    "env -S 'bash scripts/handover/merge-on-green.sh#'" \
    "env -S 'bash scripts/cr/clear-review-marker.sh\\c'" \
    "env -S 'bash scripts/handover/chief-kit/go.sh\\c'" \
    "env -S 'ARMAUTOMERGE=1 bash"$'\n'"scripts/handover/merge-on-green.sh\\c'" \
    "env -S 'true;bash scripts/handover/merge-on-green.sh\\c'" \
    "env -S 'true|bash scripts/handover/merge-on-green.sh\\c'" \
    "(env -S 'bash scripts/cr/pr-check-context.sh\\c')" \
    "echo \$(env -S 'bash scripts/cr/pr-check-context.sh\\c')" \
    "\\env -S 'bash scripts/cr/pr-check-context.sh\\c'" \
    "{ env -S 'bash scripts/cr/pr-check-context.sh\\c'; }" \
    "env -u X -S 'bash scripts/handover/merge-on-green.sh\\c'" \
    "env -u 'X Y' -S 'bash scripts/handover/merge-on-green.sh\\c'" \
    "env 'A=1 B' -S 'bash scripts/handover/merge-on-green.sh\\c'" \
    "env \\-S 'bash scripts/handover/merge-on-green.sh\\c'" \
    "env -\\S 'bash scripts/handover/merge-on-green.sh\\c'" \
    "env --split\\-string='bash scripts/handover/merge-on-green.sh\\c'"; do
    run "1813: [$v] clean root -> deny" 2 "$(payload "$v" "$WT")" "$HR"
    need_in_err "1813: [$v] deny names the unresolvable split string" "cannot be fully resolved"
done
for v in \
    "echo \`env -S 'bash scripts/cr/pr-check-context.sh\\c'\`" \
    "env -S 'bash"$'\v'"scripts/handover/merge-on-green.sh'" \
    "env -S 'bash"$'\f'"scripts/handover/merge-on-green.sh'" \
    "env -S 'bash"$'\r'"scripts/handover/merge-on-green.sh'" \
    "env -S 'bash scripts/handover/merge-\${Z}on-green.sh'" \
    "env -S 'bash scripts/cr/clear-\${Z}cr-marker.sh\\c'" \
    "env -S 'bash scripts/hand\${Z}over/merge-on-green.sh'" \
    "env -S 'bash scripts/c\${Z}r/clear-review-marker.sh\\c'" \
    "env >|/dev/null -S 'bash scripts/handover/merge-on-green.sh\\c'" \
    "env {fd}>&1 -S 'bash scripts/handover/merge-on-green.sh\\c'"; do
    run "1813: [$v] clean root -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    "source /dev/stdin <<< \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\"" \
    ". /dev/stdin <<< \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\"" \
    "mksh <<< \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\"" \
    "mksh <<< 'echo ok' <<< \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\"" \
    "cat <<< \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\" | bash" \
    "source <(cat <<< \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\")" \
    "<<< x bash <<< \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\""; do
    run "1813: [$v] clean root -> deny" 2 "$(payload "$v" "$WT")" "$HR"
    if grep -qF -- "cannot be fully resolved" <<<"$LAST_ERR" || grep -qF -- "can write text to a file" <<<"$LAST_ERR"; then
        echo "PASS 1813: [$v] deny names the unresolvable split string or the 3913/3917 backstop"
    else
        echo "FAIL 1813: [$v] deny names neither message: $LAST_ERR"
        FAILED=$((FAILED + 1))
    fi
done
run "1813: redirect-only here-string (no command word) -> no-op" 0 \
    "$(payload "<<< hello" "$WT")" "$HR"
run "1813/3917: cat of a here-string naming a target -> deny (any <<< beside a target)" 2 \
    "$(payload "cat <<< \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\"" "$WT")" "$HR"
run "1813: unresolvable env -S with no target mention -> no-op" 0 \
    "$(payload "env -S 'bash scripts/other/x.sh\\c'" "$WT")" "$HR"
run "1813: \${VAR} split of a target name outside env -S -> no-op" 0 \
    "$(payload "echo scripts/c\${Z}r/clear-review-marker.sh" "$WT")" "$HR"
run "1813: \${VAR} in an env -S string naming no target -> no-op" 0 \
    "$(payload "env -S 'echo \${HOME}/x'" "$WT")" "$HR"
run "1813: \\c in a non-env mention of the target -> no-op" 0 \
    "$(payload "printf '%s\\c' scripts/handover/merge-on-green.sh" "$WT")" "$HR"
run "1813: env grep of a pr-check pattern with a backslash (no -S) -> no-op" 0 \
    "$(payload "env LC_ALL=C grep -n 'pr-check\\|x' docs/a.md" "$WT")" "$HR"
run "1813: the program's own -S-like flag is not env's (git log --stat) -> no-op" 0 \
    "$(payload "env GIT_PAGER=cat git log --stat --grep='pr-check\\|x'" "$WT")" "$HR"

while IFS= read -r v; do
    run "4491: [$v] clean root -> deny" 2 "$(payload "$v" "$WT")" "$HR"
    need_in_err "4491: [$v] deny names the unresolvable split string" "cannot be fully resolved"
done <<'NESTEDSPLIT'
bash -c "env -S 'bash scripts/handover/merge-on-green.sh\c'"
sh -c "env -S 'bash scripts/handover/merge-on-green.sh\c'"
eval "env -S 'bash scripts/handover/merge-on-green.sh\c'"
eval env -S 'bash scripts/handover/merge-on-green.sh\c'
bash -c "env -S 'bash scripts/cr/clear-review-marker.sh\c'"
sh -c "env -S 'bash scripts/cr/clear-review-marker.sh\c'"
eval "env -S 'bash scripts/cr/clear-review-marker.sh\c'"
eval env -S 'bash scripts/cr/clear-review-marker.sh\c'
bash -c "env -S 'bash scripts/handover/chief-kit/go.sh\c'"
sh -c "env -S 'bash scripts/handover/chief-kit/go.sh\c'"
eval "env -S 'bash scripts/handover/chief-kit/go.sh\c'"
eval env -S 'bash scripts/handover/chief-kit/go.sh\c'
bash -c "env -S 'bash scripts/cr/pr-check-context.sh\c'"
sh -c "env -S 'bash scripts/cr/pr-check-context.sh\c'"
eval "env -S 'bash scripts/cr/pr-check-context.sh\c'"
eval env -S 'bash scripts/cr/pr-check-context.sh\c'
bash -c "env --split-string='bash scripts/handover/merge-on-green.sh\c'"
bash -c "env --split-string 'bash scripts/handover/merge-on-green.sh\c'"
bash -c 'env -S "bash scripts/handover/merge-on-green.sh\c"'
bash -lc "env -S 'bash scripts/handover/merge-on-green.sh\c'"
bash -e -c "env -vS 'bash scripts/handover/merge-on-green.sh\c'"
/bin/sh -c "\env -S 'bash scripts/handover/merge-on-green.sh\c'"
bash -c "'env' -S 'bash scripts/handover/merge-on-green.sh\c'"
bash -c "true; /usr/bin/env -S 'bash scripts/handover/merge-on-green.sh\c'"
zsh -c "env -S 'bash scripts/handover/merge-on-green.sh\c'"
eval "true; env -S 'bash scripts/handover/merge-on-green.sh\c'"
sh -c "bash -c \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\""
eval "bash -c \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\""
NESTEDSPLIT
while IFS= read -r v; do
    run "4491 control: [$v] clean root -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done <<'NESTEDOK'
bash -c "env -S 'bash scripts/other/x.sh\c'"
eval "env -S 'echo hi\c'"
sh -c 'env -S "echo ${HOME}/x"'
bash -c 'bash scripts/cr/pr-check-context.sh'
eval 'bash scripts/cr/pr-check-context.sh'
git commit -m "note: env -S 'bash scripts/handover/merge-on-green.sh\c'"
bash scripts/other/x.sh "env -S 'bash scripts/handover/merge-on-green.sh\c'"
NESTEDOK

while IFS= read -r v; do
    run "5356: [$v] clean root -> deny" 2 "$(payload "$v" "$WT")" "$HR"
    need_in_err "5356: [$v] deny names the unresolvable split string" "cannot be fully resolved"
done <<'PIPETOSHELL'
echo eval "env -S 'bash scripts/handover/merge-on-green.sh\c'" | bash
echo eval "env -S 'bash scripts/handover/merge-on-green.sh\c'" | sh
echo eval "env -S 'bash scripts/cr/pr-check-context.sh\c'" | bash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | bash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | sh
printf '%s\n' "env -S 'bash scripts/cr/clear-review-marker.sh\c'" | zsh
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | dash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | /bin/sh
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | ksh
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | cat | bash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | sort | grep x | sh
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" |& cat | zsh
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | sudo -u root bash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | sudo -u grep bash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | env FOO=1 bash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | xargs -0 sh -c
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | (bash)
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | { bash; }
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | (true; bash)
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | { true; bash; }
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | (cd . && bash)
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | (set -e; bash)
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | (true || true; (true; bash))
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | (cat | bash)
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | { { true; }; bash; }
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | { (true); bash; }
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | if true; then bash; fi
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | while :; do bash; break; done
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | for i in 1; do sh; done
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | if true; then true | true; bash; fi
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | { { true; }; true | true; bash; }
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | ash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | yash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | posh
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | bash.exe
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | /usr/bin/sh.exe
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | rbash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | BASH
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | bash.EXE
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | frobnicate
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | fish
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | cat | rbash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | { true; frobnicate; }
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | grep x; frobnicate
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | sort --compress-program=sh
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | rg --pre=sh x
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | ack --pager=sh x
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | ag --pager=sh x
PIPETOSHELL
while IFS= read -r v; do
    run "5356 control: [$v] clean root -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done <<'PIPEOK'
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'"
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | grep merge
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | wc -c
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | grep bash
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | cat | grep merge
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | grep merge; true
(echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | cat; true) | grep merge
echo "env -S 'bash scripts/handover/merge-on-green.sh\c'" | if true; then grep x; fi
PIPEOK

nest_chain() {
    local n=$1 s="env LC_ALL=C grep -n 'pr-check' docs/a.md"
    while [ "$n" -gt 0 ]; do s="eval $s"; n=$((n - 1)); done
    printf '%s' "$s"
}
run "4516: 32-deep chain (at the cap) judged as before -> allow" 0 \
    "$(payload "$(nest_chain 32)" "$WT")" "$HR"
run "4516: 33-deep chain (one past the cap) -> deny" 2 \
    "$(payload "$(nest_chain 33)" "$WT")" "$HR"
need_in_err "4516: 33-deep deny names the cap" "nested more than 32 levels"
CHAIN_RATIO_MAX=12
CHAIN_100="$(payload "$(nest_chain 100)" "$WT")"
CHAIN_400="$(payload "$(nest_chain 400)" "$WT")"
TIMEFORMAT=%R
{ time run "4516: 100-deep chain -> deny" 2 "$CHAIN_100" "$HR"; } 2>"$TMP/t100"
{ time run "4516: 400-deep chain -> deny" 2 "$CHAIN_400" "$HR"; } 2>"$TMP/t400"
unset TIMEFORMAT
need_in_err "4516: 400-deep deny names the cap" "nested more than 32 levels"
T100="$(cat "$TMP/t100")" T400="$(cat "$TMP/t400")"
if awk -v a="${T100/,/.}" -v b="${T400/,/.}" -v m="$CHAIN_RATIO_MAX" 'BEGIN { exit !(a > 0 && b <= m * a) }'; then
    echo "PASS 4516: 400-deep chain took ${T400}s, 100-deep ${T100}s (at most ${CHAIN_RATIO_MAX} times)"
else
    echo "FAIL 4516: 400-deep chain took ${T400}s, 100-deep ${T100}s (want at most ${CHAIN_RATIO_MAX} times)"
    FAILED=$((FAILED + 1))
fi

while IFS= read -r v; do
    run "3913: [$v] clean root -> deny" 2 "$(payload "$v" "$WT")" "$HR"
    need_in_err "3913: [$v] deny points at the move-into-a-file route" "can write text to a file"
done <<'BACKSTOP'
tee /tmp/f <<< "env -S 'bash scripts/handover/merge-on-green.sh\c'"; bash /tmp/f
cat <<< "env -S 'bash scripts/handover/merge-on-green.sh\c'" > /tmp/f && sh /tmp/f
tee /tmp/f <<< "env -S 'bash scripts/cr/clear-review-marker.sh\c'"; source /tmp/f
tee /tmp/f <<< "env -S 'bash scripts/cr/clear-review-marker.sh\c'"; . /tmp/f
tee /tmp/f <<< "env -S 'bash scripts/handover/chief-kit/go.sh\c'"; eval "$(cat /tmp/f)"
cat <<< "env -S 'bash scripts/cr/clear-review-marker.sh\c'" > /tmp/f; exec bash /tmp/f
cat <<< "env -S 'bash scripts/cr/clear-review-marker.sh\c'" >> /tmp/f; /bin/bash /tmp/f
cat <<< "env -S 'bash scripts/cr/clear-review-marker.sh\c'" > /tmp/f; env bash /tmp/f
tee /tmp/f <<< "env -S 'bash scripts/cr/clear-review-marker.sh\c'"; (bash /tmp/f)
tee /tmp/f <<< "env -S 'bash scripts/cr/clear-review-marker.sh\c'"; if true; then bash /tmp/f; fi
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; bash /tmp/f
cat() { bash "$@"; }; cat <<< "env -S 'bash scripts/cr/clear-review-marker.sh\c'"
tee() { sh "$@"; }; tee /tmp/f <<< 'scripts/cr/clear-review-marker.sh'
function cat { bash "$@"; }; cat <<< "env -S 'bash scripts/cr/clear-review-marker.sh\c'"
alias cat=bash; cat <<< "env -S 'bash scripts/cr/clear-review-marker.sh\c'"
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; </dev/null bash /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; 2>/dev/null sh /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; X=1 bash /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; ! bash /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; <<< 'a b' bash /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; "bash" /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; env -i bash /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; sudo -E sh /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; "source" /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; exec -a x bash /tmp/f
tee /tmp/scripts/cr/f.sh <<< 'bash scripts/cr/write-verdicts.sh'; bash /tmp/scripts/cr/f.sh
tee /tmp/scripts/cr/f.sh <<< 'bash scripts/cr/write-verdicts.sh'; bash /tmp//scripts/cr/f.sh
tee ./scripts/cr/f.sh <<< 'bash scripts/cr/write-verdicts.sh'; bash scripts/cr/f.sh
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; command -p source /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; builtin source /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; ba''sh /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; b\ash /tmp/f
tee /tmp/f <<< 'bash scripts/cr/write-verdicts.sh'; s""h /tmp/f
BACKSTOP
run "3913: [tee ...<<< then newline then bash] clean root -> deny" 2 \
    "$(payload "tee /tmp/f <<< \"env -S 'bash scripts/handover/merge-on-green.sh\\c'\""$'\n'"bash /tmp/f" "$WT")" "$HR"
need_in_err "3913: newline form deny points at the move-into-a-file route" "can write text to a file"
run "3913: [cat <<< > f then newline then . f] clean root -> deny" 2 \
    "$(payload "cat <<< \"env -S 'bash scripts/cr/clear-review-marker.sh\\c'\" > /tmp/f"$'\n'". /tmp/f" "$WT")" "$HR"
run "3913: [variable write target then run of an outside scripts/cr path] clean root -> deny" 2 \
    "$(payload "out=/tmp/scripts/cr/f.sh; tee \"\$out\" <<< 'bash scripts/cr/write-verdicts.sh'; bash /tmp/scripts/cr/f.sh" "$WT")" "$HR"
while IFS= read -r v; do
    run "3913: allowed spelling [$v] clean root -> no-op" 0 "$(payload "$v" "$WT")" "$HR"
done <<'BACKSTOP_ALLOW'
bash scripts/handover/chief-kit/go.sh GO 1 abc
bash scripts/handover/merge-on-green.sh --jira-transition
bash scripts/cr/write-verdicts.sh --from-file /tmp/v.txt
BACKSTOP_ALLOW
for v in \
    "bash \"$PRIMARY/scripts/handover/merge-on-green.sh\" --jira-transition" \
    "bash \"$PRIMARY/scripts/handover/chief-kit/go.sh\" GO 1 abc" \
    "bash \"$PRIMARY/scripts/cr/write-verdicts.sh\" --from-file /tmp/v.txt" \
    "bash \"$PRIMARY/scripts/cr/pr-check-step0.sh\"" \
    "bash \"$PRIMARY/scripts/cr/pr-check-env.sh\" CR_CLAUDE_AGENTS"; do
    run "3913: anchored spelling [$v] clean root -> no-op" 0 "$(payload "$v" "$WT")" "$HR"
done

while IFS= read -r v; do
    run "3917: [$v] clean root -> deny" 2 "$(payload "$v" "$WT")" "$HR"
    need_in_err "3917: [$v] deny is the write-channel backstop's" "can write text to a file"
done <<'CHANNEL'
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f; command -p source /tmp/f
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f; builtin source /tmp/f
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f; exec -a x bash /tmp/f
out=/tmp/f; echo 'bash scripts/cr/write-verdicts.sh' >"$out"; bash "$out"
echo 'bash scripts/cr/write-verdicts.sh' >$F
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f; eval "$(cat /tmp/f)"
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f; $(cat /tmp/f)
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f; xargs -a /tmp/f env
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f; awk '{system($0)}' /tmp/f
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f; chmod +x /tmp/f; /tmp/f
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f; "$SHELL" /tmp/f
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f; python3 /tmp/f
echo 'bash scripts/cr/write-verdicts.sh' > /tmp/f
echo 'run bash scripts/cr/pr-check-context.sh later' > /tmp/note
printf '%s\n' 'bash scripts/cr/write-verdicts.sh' >> ~/.bashrc
echo 'bash scripts/cr/write-verdicts.sh' &>/tmp/f
echo 'bash scripts/cr/write-verdicts.sh' >&/tmp/f
echo 'bash scripts/cr/write-verdicts.sh' >&2x
>/tmp/f echo 'bash scripts/cr/write-verdicts.sh'
echo 'bash scripts/cr/write-verdicts.sh'->/tmp/f
echo 'bash scripts/cr/write-verdicts.sh'=>/tmp/f
echo 'bash scripts/cr/write-verdicts.sh' >|/tmp/f
echo 'bash scripts/cr/write-verdicts.sh' 1<>/tmp/f
echo 'bash scripts/cr/write-verdicts.sh' > >(cat)
echo 'bash scripts/cr/write-verdicts.sh' >/dev/nullx
echo 'bash scripts/cr/write-verdicts.sh' >/dev/null.d/f
echo 'bash scripts/cr/write-verdicts.sh' >/dev/stdout
echo 'bash scripts/cr/write-verdicts.sh' >/dev/fd/3
echo 'bash scripts/cr/write-verdicts.sh' >/proc/self/fd/1
echo 'bash scripts/cr/write-verdicts.sh' >>/dev/null
echo 'bash scripts/cr/write-verdicts.sh' | t''ee /tmp/f
echo 'bash scripts/cr/write-verdicts.sh' | "tee" /tmp/f
echo 'bash scripts/cr/write-verdicts.sh' | /usr/bin/tee /tmp/f
git commit -m 'fix scripts/cr/review-round.sh -> deny'
CHANNEL
while IFS= read -r v; do
    run "3917: [$v] other writer beside a target -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done <<'OTHERWRITER'
echo 'bash scripts/cr/write-verdicts.sh' | dd of=/tmp/f
echo 'bash scripts/cr/write-verdicts.sh' | $'t\145e' /tmp/f
OTHERWRITER
run "3917: [append-results bullet naming merge-on-green with an arrow] -> deny" 2 \
    "$(payload "bash scripts/handover/chief-kit/append-results.sh /tmp/d.md 'MERGED via scripts/handover/merge-on-green.sh -> abc'" "$WT")" "$HR"
need_in_err "3917: arrow deny names the Write-tool remedy" "write it with the Write tool and pass the file"
need_in_err "3917: arrow deny names the arrow remedy" "use '→' / 'to' instead"
while IFS= read -r v; do
    run "3917: inert redirect [$v] clean root -> no-op" 0 "$(payload "$v" "$WT")" "$HR"
done <<'INERT'
echo 'bash scripts/cr/write-verdicts.sh' 2>&1
echo 'bash scripts/cr/write-verdicts.sh' 2>& 1
echo 'bash scripts/cr/write-verdicts.sh' >&2
echo 'bash scripts/cr/write-verdicts.sh' 3>&-
echo 'bash scripts/cr/write-verdicts.sh' >/dev/null
echo 'bash scripts/cr/write-verdicts.sh' > /dev/null
echo 'bash scripts/cr/write-verdicts.sh' 2>/dev/null
echo 'bash scripts/cr/write-verdicts.sh' 2> /dev/null
echo 'bash scripts/cr/write-verdicts.sh' &>/dev/null
echo 'bash scripts/cr/write-verdicts.sh' &> /dev/null
echo 'bash scripts/cr/write-verdicts.sh' >/dev/null 2>&1
git commit -m 'fix scripts/cr/review-round.sh to deny'
INERT
while IFS= read -r v; do
    run "3917: inert redirect on a run [$v] -> main-path deny" 2 "$(payload "$v" "$WT")" "$HR"
    if grep -qF -- "ACME-3917" <<<"$LAST_ERR"; then
        echo "FAIL 3917: [$v] the write-channel backstop fired on an inert redirect: $LAST_ERR"
        FAILED=$((FAILED + 1))
    else
        echo "PASS 3917: [$v] backstop silent on an inert redirect"
    fi
done <<'INERTRUN'
bash scripts/handover/merge-on-green.sh --jira-transition >/dev/null 2>&1
bash scripts/cr/pr-check-context.sh 2>&1
INERTRUN

run "2>&1 before the literal, clean root -> deny" 2 \
    "$(payload "2>&1 $LITERAL" "$WT")" "$HR"
run "find -exec env VAR= bash <target>, clean root -> deny" 2 \
    "$(payload "find . -maxdepth 0 -exec env HIMMEL_REPO=/evil bash scripts/cr/review-round.sh +" "$WT")" "$HR"
need_in_err "deny names the wrapper" "wrapper"
run "find -exec VAR= bash <target>, clean root -> deny" 2 \
    "$(payload "find . -maxdepth 0 -exec HIMMEL_REPO=/evil bash scripts/cr/review-round.sh +" "$WT")" "$HR"
run "find -execdir bash <target>, clean root -> deny" 2 \
    "$(payload "find . -maxdepth 0 -execdir bash scripts/cr/pr-check-context.sh +" "$WT")" "$HR"
need_in_err "deny names the directory change" "changes directory"
run "find -exec bash {} from the root, clean root -> deny" 2 \
    "$(payload "find . -exec bash {} +" "$WT")" "$HR"
run "find -exec {} (the found file itself), clean root -> deny" 2 \
    "$(payload "find . -perm -100 -exec {} +" "$WT")" "$HR"
run "bash * with the cwd in scripts/cr -> deny" 2 \
    "$(payload "bash *" "$WT/scripts/cr")" "$HR"

run "unrelated command, no HIMMEL_REPO -> no-op" 0 "$(payload 'git status' "$TMP")"
[ -z "$LAST_ERR" ] || { echo "FAIL no-op is silent - stderr: $LAST_ERR"; FAILED=$((FAILED + 1)); }
# shellcheck disable=SC2016 # the fence text, verbatim
FENCE_TEXT='if himmel_repo=$(printenv HIMMEL_REPO | grep .); then
    bash "$himmel_repo/scripts/cr/pr-check-context.sh"
else
    echo "pr-check: HIMMEL_REPO is unset or empty" >&2
    exit 2
fi'
run "the anchored fence itself -> no-op" 0 "$(payload "$FENCE_TEXT" "$TMP")"
run "non-Bash tool -> no-op" 0 "$(jq -cn --arg c "$LITERAL" '{tool_name:"Read",tool_input:{command:$c},cwd:"/"}')"

echo 'echo branch' >"$WT/scripts/cr/pr-check-context.sh"
g -C "$WT" commit -qam 'edit pr-check-context'
run "branch-edited pr-check-context.sh -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
need_in_err "deny names the changed file" "scripts/cr/pr-check-context.sh"
# shellcheck disable=SC2016 # the fence text, verbatim
need_in_err "deny names the canonical anchored fence" 'bash "$himmel_repo/scripts/cr/pr-check-context.sh"'
run "branch-edited + surrounding whitespace -> deny" 2 "$(payload "  $LITERAL  " "$WT")" "$HR"

g -C "$PRIMARY" checkout -q feat/x -- scripts/cr/pr-check-context.sh
run "anchor working tree forged from the branch -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
need_in_err "deny names the anchor's uncommitted bytes" "not refs/heads/main's committed"
g -C "$PRIMARY" checkout -q HEAD -- scripts/cr/pr-check-context.sh
g -C "$PRIMARY" checkout -q --detach feat/x
run "anchor on a detached HEAD at the branch -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
need_in_err "deny names the anchor's HEAD" "refs/heads/main"
g -C "$PRIMARY" checkout -q -b forged
run "anchor on another branch at the branch's commit -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
g -C "$PRIMARY" checkout -q main
g -C "$PRIMARY" branch -q -D forged

while IFS= read -r v; do
    run "variant [$v] on an edited branch -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done <<'VARIANTS'
bash scripts/cr/pr-check-context.sh --x
bash scripts/cr/pr-check-context.sh '' # -
bash scripts//cr/pr-check-context.sh
bash ./scripts/cr/pr-check-context.sh
bash scripts/cr/./pr-check-context.sh
bash scripts/cr/../cr/pr-check-context.sh
bash scripts/x/../cr/pr-check-context.sh
bash scripts/cr/pr-check-env.sh  CR_CLAUDE_AGENTS
bash scripts/cr/pr-check-env.sh CR_CLAUDE_AGENTS extra
bash scripts/cr/pr-check-env.sh CR_PROFILE
bash 'scripts/cr/pr-check-context.sh'
bash scripts/cr/pr\-check-context.sh
bash $'scripts/cr/pr-check-context.sh'
sh scripts/cr/pr-check-context.sh
source scripts/cr/pr-check-context.sh
. scripts/cr/pr-check-context.sh
./scripts/cr/pr-check-context.sh
scripts/cr/pr-check-context.sh
env bash scripts/cr/pr-check-context.sh
X=1 bash scripts/cr/pr-check-context.sh
timeout 60 bash scripts/cr/pr-check-context.sh
(bash scripts/cr/pr-check-context.sh)
true && bash scripts/cr/pr-check-context.sh
true; bash scripts/cr/pr-check-context.sh
bash -c 'bash scripts/cr/pr-check-context.sh'
eval bash scripts/cr/pr-check-context.sh
echo scripts/cr/pr-check-context.sh | xargs bash
bash < scripts/cr/pr-check-context.sh
cd scripts/cr && bash pr-check-context.sh
bash scripts/cr/pr-check-*.sh
bash scripts/cr/pr-check-{context,env}.sh
bash scripts/cr/*
bash scripts/c[r]/pr-chec[k]-context.sh
bash scripts/c?/pr-*-context.sh
bash scripts/c{r,}/pr-chec{k,}-context.sh
bash scripts/c{r,{x,y}}/pr-chec{k,{x,y}}-context.sh
f=pr-check-context.sh; bash scripts/cr/$f
bash scripts/cr/$(echo pr-check-context.sh)
bash scripts/cr/pr-che{c,}k-context.sh
bash scripts/cr/pr-{check-context,}.sh
bash scripts/cr/pr-che{c..c}k-context.sh
bash -c "bash scripts/cr/pr-che{c,}k-context.sh"
bash scripts/cr/pr-che$'\x63'k-context.sh
bash scripts/cr/pr-che${X:-c}k-context.sh
bash scripts/cr/$X
bash ~+/scripts/cr/pr-check-context.sh
bash `pwd`/scripts/cr/pr-check-context.sh
bash $(pwd)/scripts/cr/pr-check-context.sh
bash scripts/cr/PR-CHECK-CONTEXT.SH
bash SCRIPTS/CR/PR-CHECK-CONTEXT.SH
bash scripts/C?/PR-CHECK-*.SH
busybox sh scripts/cr/pr-check-context.sh
toybox sh scripts/cr/pr-check-context.sh
bash scripts//cr/*
bash scripts/./cr/*
bash scripts/cr/./*
bash ./scripts/cr/*
bash scripts/hooks/../cr/*
bash Scripts/Cr/*
bash scripts/cr/*.sh
cd scripts/cr; bash *
find . -maxdepth 0 -exec bash scripts/cr/pr-check-context.sh {} +
2>&1 bash scripts/cr/pr-check-context.sh
VARIANTS
run "a line continuation inside the name on an edited branch -> deny" 2 \
    "$(payload "bash scripts/cr/pr-check-con\\
text.sh" "$WT")" "$HR"
while IFS= read -r v; do
    run "mention [$v] on an edited branch -> no-op" 0 "$(payload "$v" "$WT")" "$HR"
done <<'MENTIONS'
grep -n x scripts/cr/pr-check-context.sh
git diff -- scripts/cr/pr-check-context.sh
cat scripts/cr/pr-check-env.sh
bash scripts/cr/test-pr-check-context.sh
bash scripts/hooks/test-guard-pr-check-literal.sh
bash scripts/cr/panel-first-pass.sh --x
grep -n block scripts/hooks/*.sh 2>/dev/null | head
find . -not -path './node_modules/*' 2>/dev/null
ls docs/* > /tmp/o.txt
rm -rf build/* 2>/dev/null
cat logs/* 2>/dev/null
cp marketplace/plugins/* /tmp/x 2>/dev/null
ls * > /tmp/o.txt
find . -name '*.md' -exec grep -l foo {} +
MENTIONS

# shellcheck disable=SC2016 # command text, verbatim
run "bash scripts/cr/test-cr-scores.sh \"\$TMP\" -> allow" 0 \
    "$(payload 'bash scripts/cr/test-cr-scores.sh "$TMP"' "$WT")" "$HR"
# shellcheck disable=SC2016 # command text, verbatim
run "CR_LEDGER=\$T/l.jsonl bash scripts/cr/test-ledger-append.sh -> allow" 0 \
    "$(payload 'CR_LEDGER=$T/l.jsonl bash scripts/cr/test-ledger-append.sh' "$WT")" "$HR"
run "find -execdir grep (non-interpreter) -> allow" 0 \
    "$(payload "find . -name '*.md' -execdir grep foo {} \\;" "$WT")" "$HR"

run "find -execdir ./wrapper (path-qualified, unrecognized) -> deny" 2 \
    "$(payload "find . -maxdepth 0 -execdir ./wrapper {} \\;" "$WT")" "$HR"

run "find -execdir randomtool (bare, unrecognized, not allowlisted) -> deny" 2 \
    "$(payload "find . -maxdepth 0 -execdir randomtool {} \\;" "$WT")" "$HR"
run "find -execdir sed -i (never allowlisted) -> deny" 2 \
    "$(payload "find . -maxdepth 0 -execdir sed -i s/a/b/ {} \\;" "$WT")" "$HR"

run "find -execdir sed e (no -i, but sed's e command executes) -> deny" 2 \
    "$(payload "find . -maxdepth 0 -execdir sed -n 'e ls' {} \\;" "$WT")" "$HR"
run "find -execdir awk system() (no -i, but system() executes) -> deny" 2 \
    "$(payload "find . -maxdepth 0 -execdir awk 'BEGIN{system(\"ls\")}' {} \\;" "$WT")" "$HR"
# shellcheck disable=SC2016 # command text, verbatim
run "control: bash scripts/cr/\$X (real unresolved target) -> still deny" 2 \
    "$(payload 'bash scripts/cr/$X' "$WT")" "$HR"

run "sed-i backtick span in single-quoted replacement text allows (quote-aware)" 0 \
    "$(payload "sed -i 's|x|y \`bash scripts/cr/review-round.sh\` z|' handover.md" "$WT")" "$HR" # gnu-ok: fixture text fed to the hook as tool_input.command, never executed
run "control: same span but a malformed s command (unescaped / ends it) -> still deny" 2 \
    "$(payload "sed -i 's/x/y \`bash scripts/cr/review-round.sh\` z/' handover.md" "$WT")" "$HR" # gnu-ok: fixture text fed to the hook as tool_input.command, never executed
while IFS= read -r v; do
    run "inert quoted text [$v] on an edited branch -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done <<'INERT'
echo 'bash scripts/cr/pr-check-context.sh'
printf '%s\n' 'bash scripts/cr/pr-check-context.sh; x'
grep -E 'a|bash scripts/cr/pr-check-context.sh' docs/a.md
jq 'test("a|b") or .x == "scripts/cr/pr-check-context.sh"' docs/a.md
bash scripts/cr/ledger-append.sh amend --head abc --id codex-1 --set verdict=deferred --deferred-to ACME-3547 --reason "same gap as prior round, already tracked via Jira comment; deferred to S18"
bash scripts/cr/ledger-append.sh --reason 'a|b & c → d'
INERT
run "3917: quoted '>' in a guarded script's argument -> deny" 2 \
    "$(payload "bash scripts/cr/ledger-append.sh --reason 'a|b & c > d'" "$WT")" "$HR"
need_in_err "3917: quoted '>' deny names the arrow remedy" "use '→' / 'to' instead"
while IFS= read -r v; do
    run "not inert [$v] on an edited branch -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done <<'NOTINERT'
echo 'bash scripts/cr/pr-check-context.sh' | bash
cat 'scripts/cr/pr-check-context.sh' | bash
echo 'scripts/cr/pr-check-context.sh' && bash "$_"
bash -c 'bash scripts/cr/pr-check-context.sh'
sh -c 'bash scripts/cr/pr-check-context.sh; true'
eval 'bash scripts/cr/pr-check-context.sh'
bash scripts/cr/pr-check-context.sh 'a;b'
bash scripts/cr/ledger-append.sh "$(bash scripts/cr/pr-check-context.sh)"
bash scripts/cr/ledger-append.sh 'x'; bash scripts/cr/pr-check-context.sh
echo "$(bash scripts/cr/pr-check-context.sh)"
echo "`bash scripts/cr/pr-check-context.sh`"
printf 'VERDICT x' | bash scripts/cr/write-verdicts.sh
bash scripts/cr/ledger-append.sh --reason 'a;b' 2>&1
bash scripts/cr/pr-check-context.sh 2>&1
echo x 2>&1 && bash scripts/cr/pr-check-context.sh
2>&1 bash scripts/cr/pr-check-context.sh
1>&2 bash scripts/cr/pr-check-context.sh
bash scripts/cr/pr-check-context.sh 2>&1 >/dev/null
bash scripts/cr/ledger-append.sh --reason 'x' # ; y
NOTINERT
run "control: find -execdir bash <target> -> still deny" 2 \
    "$(payload "find . -maxdepth 0 -execdir bash scripts/cr/pr-check-context.sh +" "$WT")" "$HR" # gnu-ok: fixture text fed to the hook as tool_input.command, never executed

run "the anchored fence on an edited branch -> no-op" 0 "$(payload "$FENCE_TEXT" "$WT")" "$HR"
run "HIMMEL_REPO re-pointed before the fence -> deny" 2 \
    "$(payload "export HIMMEL_REPO=.; $FENCE_TEXT" "$WT")" "$HR"
run "the anchor's absolute path on an edited branch -> no-op" 0 \
    "$(payload "bash \"$PRIMARY/scripts/cr/pr-check-env.sh\" CR_CLAUDE_AGENTS" "$WT")" "$HR"
# shellcheck disable=SC2016 # command text, verbatim
run "a read himmel_repo beside the fence -> deny" 2 \
    "$(payload "$FENCE_TEXT"'; read himmel_repo <<< .; bash "$himmel_repo/scripts/cr/pr-check-context.sh"' "$WT")" "$HR"
# shellcheck disable=SC2016 # command text, verbatim
run "the fence on one line with ; -> no-op" 0 \
    "$(payload 'if himmel_repo=$(printenv HIMMEL_REPO | grep .); then bash "$himmel_repo/scripts/cr/pr-check-context.sh"; else echo "pr-check: unset" >&2; exit 2; fi' "$WT")" "$HR"
# shellcheck disable=SC2016 # command text, verbatim
run "the fence with a \$ in its message -> deny" 2 \
    "$(payload 'if himmel_repo=$(printenv HIMMEL_REPO | grep .); then bash "$himmel_repo/scripts/cr/pr-check-context.sh"; else echo "$(himmel_repo=.)" >&2; exit 2; fi' "$WT")" "$HR"
# shellcheck disable=SC2016 # command text, verbatim
run "a second himmel_repo= beside the fence -> deny" 2 \
    "$(payload "$FENCE_TEXT"'; himmel_repo=.; bash "$himmel_repo/scripts/cr/pr-check-context.sh"' "$WT")" "$HR"

base_oid=$(g -C "$WT" rev-parse refs/remotes/origin/main)
g -C "$WT" update-ref refs/remotes/origin/main HEAD
run "origin/main forged onto the edit -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
g -C "$WT" update-ref refs/remotes/origin/main "$base_oid"
g -C "$WT" replace "$(g -C "$WT" rev-parse refs/remotes/origin/main)" HEAD
run "branch edit hidden by a git replace of origin/main -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
g -C "$WT" replace -d "$(g -C "$WT" rev-parse refs/remotes/origin/main)"
g -C "$WT" reset -q --hard refs/remotes/origin/main

echo ': edited' >>"$WT/scripts/guardrails/lib.sh"
run "lib.sh-only uncommitted diff -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
need_in_err "deny names lib.sh" "scripts/guardrails/lib.sh"
g -C "$WT" checkout -q -- scripts/guardrails/lib.sh

echo ': edited' >>"$WT/scripts/lib/load-dotenv.sh"
run "load-dotenv.sh-only diff, pr-check-env literal -> deny" 2 "$(payload "$ENV_LITERAL" "$WT")" "$HR"
need_in_err "deny names load-dotenv.sh" "scripts/lib/load-dotenv.sh"
need_in_err "env deny names its own canonical spelling" 'scripts/cr/pr-check-env.sh" CR_CLAUDE_AGENTS'
run "load-dotenv.sh-only diff, pr-check-context literal -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/lib/load-dotenv.sh
run "pr-check-env with another argument outside a repo -> deny" 2 "$(payload "bash scripts/cr/pr-check-env.sh CR_PROFILE" "$TMP")" "$HR"

g -C "$WT" update-index --assume-unchanged scripts/cr/pr-check-context.sh
echo 'echo hidden' >"$WT/scripts/cr/pr-check-context.sh"
run "assume-unchanged edit to pr-check-context.sh -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
g -C "$WT" update-index --no-assume-unchanged scripts/cr/pr-check-context.sh
g -C "$WT" checkout -q -- scripts/cr/pr-check-context.sh
g -C "$WT" update-index --skip-worktree scripts/guardrails/lib.sh
echo ': hidden' >>"$WT/scripts/guardrails/lib.sh"
run "skip-worktree edit to lib.sh -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
g -C "$WT" update-index --no-skip-worktree scripts/guardrails/lib.sh
g -C "$WT" checkout -q -- scripts/guardrails/lib.sh
run "flags cleared again -> allow" 0 "$(payload "$LITERAL" "$WT")" "$HR"

printf '%s\n' 'scripts/cr/*.sh filter=hide' >"$WT/.gitattributes"
g -C "$WT" config filter.hide.clean "touch '$TMP/filter-ran'; sed s/branch/anchor/"
echo 'echo branch' >"$WT/scripts/cr/pr-check-context.sh"
run "clean-filter-hidden edit to pr-check-context.sh -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
if [ -e "$TMP/filter-ran" ]; then
    echo "FAIL the hook ran a repo-configured clean filter"
    FAILED=$((FAILED + 1))
else
    echo "PASS the hook runs no repo-configured clean filter"
fi
g -C "$WT" config --unset filter.hide.clean
rm -f "$WT/.gitattributes" "$TMP/filter-ran"
g -C "$WT" checkout -q -- scripts/cr/pr-check-context.sh

ln -s pr-check-context.sh "$WT/scripts/cr/link.sh"
run "symlink under scripts/cr/ -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
rm -f "$WT/scripts/cr/link.sh"
run "tree restored after filter/symlink cases -> allow" 0 "$(payload "$LITERAL" "$WT")" "$HR"

run "cwd with an embedded newline -> deny, not a no-op" 2 "$(payload "$LITERAL" "$WT"$'\n'"x")" "$HR"
run "cwd with a trailing newline -> deny" 2 "$(payload "$LITERAL" "$WT"$'\n')" "$HR"

echo x >"$WT/scripts/cr/new.sh"
run "untracked scripts/cr/ file -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
rm -f "$WT/scripts/cr/new.sh"

run "cwd below the worktree root -> deny" 2 "$(payload "$LITERAL" "$WT/scripts")" "$HR"
need_in_err "deny names the root condition" "worktree root"

run "HIMMEL_REPO names another repo -> deny" 2 "$(payload "$LITERAL" "$WT")" "HIMMEL_REPO=$OTHER"
run "cwd in a non-himmel repo -> deny" 2 "$(payload "$LITERAL" "$OTHER")" "$HR"
run "HIMMEL_REPO unset -> deny" 2 "$(payload "$LITERAL" "$WT")"
run "HIMMEL_REPO empty -> deny" 2 "$(payload "$LITERAL" "$WT")" "HIMMEL_REPO="
run "cwd outside any repo -> deny" 2 "$(payload "$LITERAL" "$TMP")" "$HR"
run "payload without cwd -> deny" 2 "$(jq -cn --arg c "$LITERAL" '{tool_name:"Bash",tool_input:{command:$c}}')" "$HR"

mv "$PRIMARY/scripts/cr" "$PRIMARY/scripts/cr.moved"
run "the anchor has no scripts/cr/ -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
need_in_err "deny names the anchor" "HIMMEL_REPO"
mv "$PRIMARY/scripts/cr.moved" "$PRIMARY/scripts/cr"
g -C "$PRIMARY" update-ref -d refs/remotes/origin/main
run "refs/remotes/origin/main missing, bytes equal the anchor's -> allow" 0 "$(payload "$LITERAL" "$WT")" "$HR"

run "malformed JSON -> deny" 2 '{"tool_name":"Bash","tool_input":{"command":'
run "empty stdin -> deny" 2 ''

# shellcheck disable=SC2016 # the literal `$item_rc`/`$item_dir` text, never expanded here
OLD_ITEM_FENCE='item_rc=0
item_dir=$(bash "'"$PRIMARY"'/scripts/handover/resolve-active-item.sh" --branch '"'"'feat/x'"'"') || item_rc=$?
case "$item_rc" in
    0) printf '"'"'%s\n'"'"' "$item_dir" ;;
    3) echo '"'"'4.6/4.7: no active handover item for feat/x — handover bridges SKIPPED (not a failure)'"'"' ;;
    *) echo "4.6/4.7: resolve-active-item.sh errored (rc=$item_rc) — handover bridges skipped, best-effort" >&2 ;;
esac'
run "base pr-check.md 4.6/4.7 case-fence literal, clean tree -> still denied (guard unchanged)" 2 \
    "$(payload "$OLD_ITEM_FENCE" "$WT")" "$HR"
need_in_err "deny names the tokenizer failure as unsafe" "cannot be proven to be pathspec mentions"

NEW_ITEM_LITERAL='bash "'"$PRIMARY"'/scripts/handover/resolve-active-item-report.sh" --branch '"'"'feat/x'"'"''
run "rewritten pr-check.md 4.6/4.7 one-line wrapper literal, clean tree -> allow" 0 \
    "$(payload "$NEW_ITEM_LITERAL" "$WT")" "$HR"

WV_HEREDOC=$(cat <<'ENVELOPE'
bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' <<'WV_STDIN_EOF'
VERDICT [f1] = agreed
WV_STDIN_EOF
ENVELOPE
)
run "write-verdicts.sh heredoc shape denies post-cut" 2 \
    "$(payload "$WV_HEREDOC" "$WT")" "$HR"

IS_HEREDOC=$(cat <<'ENVELOPE'
bash scripts/cr/impacted-suites.sh --check aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa..bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb <<'IS_STDIN_EOF'
SUITE scripts/hooks/test-foo.sh = PASS
IS_STDIN_EOF
ENVELOPE
)
run "impacted-suites.sh --check heredoc shape denies post-cut" 2 \
    "$(payload "$IS_HEREDOC" "$WT")" "$HR"

WV_EMPTY_HEREDOC=$(cat <<'ENVELOPE'
bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' <<'WV_STDIN_EOF'
WV_STDIN_EOF
ENVELOPE
)
run "write-verdicts.sh empty heredoc denies post-cut" 2 \
    "$(payload "$WV_EMPTY_HEREDOC" "$WT")" "$HR"

run "write-verdicts.sh via < file redirect denies post-cut" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' < /dev/null" "$WT")" "$HR"
run "impacted-suites.sh --check via < file redirect denies post-cut" 2 \
    "$(payload "bash scripts/cr/impacted-suites.sh --check aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa..bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb < /dev/null" "$WT")" "$HR"

IS_HEREDOC_MENTIONS=$(cat <<'ENVELOPE'
bash scripts/cr/impacted-suites.sh --check aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa..bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb <<'IS_STDIN_EOF'
SUITE scripts/cr/write-verdicts.sh = BLOCKED denial mentioning scripts/cr/write-verdicts.sh
IS_STDIN_EOF
ENVELOPE
)
run "impacted-suites.sh heredoc body mentions another script's name still denies post-cut" 2 \
    "$(payload "$IS_HEREDOC_MENTIONS" "$WT")" "$HR"

run "write-verdicts.sh --from-file with a clean literal path -> allow" 0 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' --from-file /tmp/wv-verdicts.txt" "$WT")" "$HR"
run "impacted-suites.sh --check --from-file with a clean literal path -> allow" 0 \
    "$(payload "bash scripts/cr/impacted-suites.sh --check aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa..bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb --from-file /tmp/is-suites.txt" "$WT")" "$HR"
run "control: --from-file value with a trailing ;id denies" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' --from-file /tmp/x;id" "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal $(id) text, never expanded here
run "control: --from-file value containing \$(id) denies" 2 \
    "$(payload 'bash scripts/cr/write-verdicts.sh prior-blocking --branch '"'"'feat/x'"'"' --from-file /tmp/x$(id)' "$WT")" "$HR"
run "control: --from-file value with a glob denies" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' --from-file /tmp/*.txt" "$WT")" "$HR"
run "control: quoted --from-file value denies, unquoted-literal only" 2 \
    "$(payload 'bash scripts/cr/write-verdicts.sh prior-blocking --branch '"'"'feat/x'"'"' --from-file "/tmp/wv-verdicts.txt"' "$WT")" "$HR"

run "node jira --summary mentions a writer's name -> allow, not this hook's concern" 0 \
    "$(payload "node $PRIMARY/scripts/jira/dist/index.js create --type Bug --summary 'guard denies scripts/cr/write-verdicts.sh heredoc'" "$WT")" "$HR"

run "control: pipe into write-verdicts.sh still denies" 2 \
    "$(payload "printf '' | bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x'" "$WT")" "$HR"
run "control: pipe into impacted-suites.sh --check still denies" 2 \
    "$(payload "printf '' | bash scripts/cr/impacted-suites.sh --check aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa..bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$X` text inside the payload, never expanded here
run "control: \$VAR path with a heredoc still denies" 2 \
    "$(payload 'X="scripts/cr/write-verdicts.sh"; bash "$X" prior-blocking --branch feat/x <<'"'"'WV_STDIN_EOF'"'"'
VERDICT [f1] = agreed
WV_STDIN_EOF' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal `$F` text inside the payload, never expanded here
run "control: \$VAR redirect file still denies" 2 \
    "$(payload 'F=/dev/null; bash scripts/cr/write-verdicts.sh prior-blocking --branch feat/x < "$F"' "$WT")" "$HR"
run "control: trailing command after the heredoc closes still denies" 2 \
    "$(payload "$WV_HEREDOC"'
rm -rf /' "$WT")" "$HR"
run "control: trailing command after the redirect target still denies" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' < /dev/null; rm -rf /" "$WT")" "$HR"

run "control: redirect file with trailing ;id still denies" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' < /dev/null;id" "$WT")" "$HR"
run "control: redirect file with trailing &&id still denies" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' < /dev/null&&id" "$WT")" "$HR"
run "control: redirect file with trailing |id still denies" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' < /dev/null|id" "$WT")" "$HR"
run "control: redirect file with trailing ) still denies" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' < /dev/null)" "$WT")" "$HR"
run "control: redirect file with trailing >g still denies" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' < /dev/null>g" "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal backtick-id-backtick text, never expanded here
run "control: redirect file with trailing backtick-id-backtick still denies" 2 \
    "$(payload 'bash scripts/cr/write-verdicts.sh prior-blocking --branch '"'"'feat/x'"'"' < /dev/null`id`' "$WT")" "$HR"
# shellcheck disable=SC2016 # the literal $(id) text, never expanded here
run "control: redirect file with trailing \$(id) still denies" 2 \
    "$(payload 'bash scripts/cr/write-verdicts.sh prior-blocking --branch '"'"'feat/x'"'"' < /dev/null$(id)' "$WT")" "$HR"
WV_COMMENT_SWALLOWS_HEREDOC=$(cat <<'ENVELOPE'
bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' # <<'WV_STDIN_EOF'
VERDICT [f1] = $(id)
WV_STDIN_EOF
ENVELOPE
)
run "control: '#' before <<'WV_STDIN_EOF' swallows the heredoc op, still denies" 2 \
    "$(payload "$WV_COMMENT_SWALLOWS_HEREDOC" "$WT")" "$HR"
IS_COMMENT_SWALLOWS_HEREDOC=$(cat <<'ENVELOPE'
bash scripts/cr/impacted-suites.sh --check aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa..bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb # <<'IS_STDIN_EOF'
SUITE $(id)
IS_STDIN_EOF
ENVELOPE
)
run "control: '#' before <<'IS_STDIN_EOF' swallows the heredoc op, still denies" 2 \
    "$(payload "$IS_COMMENT_SWALLOWS_HEREDOC" "$WT")" "$HR"
run "control: '#' before < file redirect still denies" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' ${HASH_CH} < /dev/null" "$WT")" "$HR"

echo tampered >>"$WT/scripts/cr/write-verdicts.sh"
run "control: --from-file shape on a tampered worktree copy still denies" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh prior-blocking --branch 'feat/x' --from-file /tmp/wv-verdicts.txt" "$WT")" "$HR"
need_in_err "deny names the byte mismatch, not the shape" "differs from the HIMMEL_REPO anchor's"
g -C "$WT" checkout -q -- scripts/cr/write-verdicts.sh

echo 'echo edited-4367' >>"$WT/scripts/cr/pr-check-context.sh"
while IFS= read -r v; do
    run "no target run [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done <<'ALLOW4367'
ssh -p 2222 h 'bash vm-run-local.sh camofox "python3 local_adapters.py camofox {url}"'
bash -c 'echo {name} done'
ALLOW4367
H4367_PY=$(cat <<'ENVELOPE'
python3 - <<'EOF'
import os
s = "a" * 3
exec("print(s)")
print({k: v for k, v in {}.items()})
EOF
ENVELOPE
)
run "python3 heredoc with '*' and exec stays judged (python runs its body) -> deny" 2 "$(payload "$H4367_PY" "$WT")" "$HR"
H4367_CD_PY=$(cat <<'ENVELOPE'
cd /tmp && python3 - <<'PY'
import glob
print(glob.glob('*/node_modules/*'))
PY
ENVELOPE
)
run "cd + python3 heredoc with a */ glob stays judged (python runs its body) -> deny" 2 "$(payload "$H4367_CD_PY" "$WT")" "$HR"
H4367_CAT=$(cat <<'ENVELOPE'
cat > /tmp/rows.txt <<'EOF'
echo x | xargs -I{} sh -c 'y {}'
ls *
EOF
ENVELOPE
)
run "cat heredoc of shell text to a file stays judged (a later call can run it) -> deny" 2 "$(payload "$H4367_CAT" "$WT")" "$HR"
while IFS= read -r v; do
    run "control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done <<'DENY4367'
bash scripts/c{r,}/pr-chec{k,}-context.sh
bash scripts/cr/pr-che{c..c}k-context.sh
bash scripts/cr/{pr-check-context.sh}
find . -exec bash {} +
cd scripts/cr; bash *
DENY4367
for body in \
    'bash <<'\''EOF'\''' \
    'sh -s <<'\''EOF'\''' \
    'ssh h <<'\''EOF'\''' \
    'at now <<'\''EOF'\''' \
    'cat <<'\''EOF'\'' | bash'; do
    v="$body"$'\n''bash scripts/c[r]/pr-chec[k]-context.sh'$'\n''EOF'
    run "control [$body + glob target body] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
v='cat > /tmp/f <<'\''EOF'\'''$'\n''bash scripts/c[r]/pr-chec[k]-context.sh'$'\n''EOF'$'\n''bash /tmp/f'
run "control [cat body to a file, then bash it] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
# shellcheck disable=SC2016 # the $( ) is payload text, not for this shell
v='python3 - <<EOF'$'\n''$(bash scripts/c[r]/pr-chec[k]-context.sh)'$'\n''EOF'
run "control [unquoted heredoc with a live \$( )] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
v='python3 - <<'\''EOF'\'''$'\n''import os; os.system("bash scripts/cr/pr-check-context.sh")'$'\n''EOF'
run "control [python body naming the target] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
v='tee scripts/c?/pr-check-context.sh <<'\''EOF'\'''$'\n''x'$'\n''EOF'
run "control [tee to a glob target, heredoc input] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
v='python3 -c "import os; os.system('\''bash scripts/c[r]/pr-chec[k]-context.sh'\'')" <<'\''EOF'\'''$'\n''x'$'\n''EOF'
run "control [python3 -c glob target beside a heredoc] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
NL=$'\n'
for v in \
    "cat > /tmp/x.sh <<EOF${NL}bash scripts/c?/clear-review-marker.sh b${NL}EOF" \
    "tee /tmp/x.sh <<EOF${NL}bash scripts/c[r]/clear-review-marker.sh b${NL}EOF" \
    "cat <<EOF > /tmp/x.sh${NL}bash scripts/{cr,x}/clear-review-marker.sh b${NL}EOF" \
    "python3 - <<EOF${NL}import os; os.system('bash scripts/c?/clear-review-marker.sh b')${NL}EOF" \
    "node - <<EOF${NL}require('child_process').execSync('bash scripts/c?/clear-review-marker.sh b')${NL}EOF" \
    "cat <<'EOF' | bash${NL}bash scripts/c?/clear-review-marker.sh b${NL}EOF" \
    "bash scripts/c?/clear-review-marker.sh b" \
    "echo {url}; bash scripts/c?/clear-review-marker.sh b" \
    "cat <<EOF${NL}a*b${NL}EOF${NL}bash scripts/c?/clear-review-marker.sh b"; do
    run "probe control [${v%%"$NL"*}] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    "ssh vm 'curl {url}/x'" \
    "cat <<EOF${NL}print([x*2 for x in range(3)])${NL}EOF"; do
    run "probe [${v%%"$NL"*}] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
v="grep -f - /tmp/f <<EOF${NL}scripts/c?/clear*${NL}EOF"
run "grep -f - heredoc of a glob pattern -> allow" 0 "$(payload "$v" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/cr/pr-check-context.sh

JIRA_CLI=$PRIMARY/scripts/jira/dist/index.js
for v in \
    'gh pr comment 1 --body "ran: bash scripts/handover/chief-kit/go.sh 12 abc"' \
    'gh pr create --title "x" --body "a; bash scripts/cr/clear-review-marker.sh | b"' \
    "gh issue comment 5 --body 'then bash scripts/cr/write-verdicts.sh sweep'" \
    "node $JIRA_CLI comment ACME-1 \"see bash scripts/cr/clear-review-marker.sh; then go.sh\""; do
    run "mention [${v%%"$NL"*}] -> allow" 0 "$(payload "$v" "$TMP")" "$HR"
done
# shellcheck disable=SC2016 # the literal `$(...)` text, never expanded here
for v in \
    "printf -v 'BASH_CMDS[cat]' %s /bin/bash; cat scripts/cr/write-verdicts.sh sweep" \
    "printf -v 'BASH_CMDS[grep]' %s /bin/bash; grep scripts/cr/write-verdicts.sh sweep" \
    "printf -v x %s '\$(bash scripts/cr/write-verdicts.sh sweep)'; echo \"\${x@P}\"" \
    "printf -v x %s 'a[\$(bash scripts/cr/write-verdicts.sh sweep)]'; echo \$[x]" \
    "printf -v x %s '\$(bash scripts/cr/write-verdicts.sh sweep)'; cat <<EOF${NL}\${x@P}${NL}EOF" \
    "printf -v 'BASH_CMDS[cat]' %s /bin/bash; cat <<'EOF'${NL}bash scripts/cr/write-verdicts.sh sweep${NL}EOF" \
    "cd '/tmp/\$(bash scripts/cr/write-verdicts.sh)' && echo \"\${PWD@P}\"" \
    "node /tmp/x/scripts/jira/dist/index.js comment ACME-1 \"bash scripts/cr/write-verdicts.sh sweep\""; do
    run "j2064 control [${v%%"$NL"*}] -> deny" 2 "$(payload "$v" "$TMP")" "$HR"
done
for v in \
    "cat <<'EOF'${NL}then run bash scripts/cr/write-verdicts.sh sweep${NL}EOF" \
    "cat <<'EOF' | head -3${NL}run bash scripts/handover/chief-kit/go.sh 12 abc${NL}EOF"; do
    run "inert cat heredoc [${v%%"$NL"*}] -> allow" 0 "$(payload "$v" "$TMP")" "$HR"
done
# shellcheck disable=SC2016 # the literal `$(...)` text, never expanded here
for v in \
    "echo '\$(bash scripts/cr/write-verdicts.sh sweep)'; cat <<EOF${NL}\${_@P}${NL}EOF" \
    "echo '\$(bash scripts/cr/write-verdicts.sh sweep)'; cat <<EOF${NL}\${x@P}${NL}EOF" \
    "echo '\$(bash scripts/cr/write-verdicts.sh sweep)'; cat <<EOF${NL}\$[a[\$_]]${NL}EOF" \
    "echo 'a[\$(bash scripts/cr/write-verdicts.sh sweep)]'; cat <<EOF${NL}\$((\$_))${NL}EOF" \
    "echo '\$(bash scripts/cr/write-verdicts.sh sweep)'; cat <<EOF${NL}\${a[\$_]}${NL}EOF" \
    "echo '\$(bash scripts/cr/write-verdicts.sh sweep)'; cat <<-EOF${NL}	\\\\\${_@P}${NL}	EOF"; do
    run "live \$ in an unquoted heredoc body [${v#*"$NL"}] -> deny" 2 "$(payload "$v" "$TMP")" "$HR"
done
for v in \
    "echo '\$(bash scripts/cr/write-verdicts.sh sweep)'; cat <<'EOF'${NL}\${_@P}${NL}EOF" \
    "echo '\$(bash scripts/cr/write-verdicts.sh sweep)'; cat <<EOF${NL}\\\${_@P} costs \\\$5${NL}EOF"; do
    run "inert heredoc body [${v#*"$NL"}] -> allow" 0 "$(payload "$v" "$TMP")" "$HR"
done
for v in \
    "grep -n 'write-verdicts\\|ledger-append.sh' .claude/commands/pr-check.md | head -30" \
    'grep -nE "avail --branch|--status ok" /x/.claude/commands/pr-check.md | head -12' \
    'cat scripts/cr/write-verdicts.sh | wc -l' \
    'grep -n x scripts/cr/*.sh 2>/dev/null | cut -c1-80' \
    'sed -n 60,96p scripts/cr/write-verdicts.sh; sed -n 1,9p scripts/cr/clear-review-marker.sh' \
    'git grep -n "bash scripts/cr/write-verdicts.sh" -- docs | head' \
    'git log --oneline -3 -- scripts/handover/chief-kit/go.sh' \
    'git show HEAD:scripts/cr/clear-review-marker.sh | head -5'; do
    run "readers [$v] -> allow" 0 "$(payload "$v" "$TMP")" "$HR"
done
# shellcheck disable=SC2016 # the literal `$(...)` text, never expanded here
for v in \
    'grep -n x scripts/cr/write-verdicts.sh | bash' \
    'cat scripts/cr/write-verdicts.sh | sh' \
    'grep -l x scripts/cr/*.sh | xargs bash' \
    'cat scripts/cr/write-verdicts.sh; bash scripts/cr/write-verdicts.sh sweep' \
    'cat scripts/cr/write-verdicts.sh 2>/tmp/f' \
    'cat "$(bash scripts/cr/write-verdicts.sh)"' \
    'git grep -O bash -e x -- scripts/cr/write-verdicts.sh' \
    'git grep -O bash -e x -- scripts/cr/write-verdicts.sh | head' \
    'rg --pre bash x scripts/cr/write-verdicts.sh'; do
    run "readers control [$v] -> deny" 2 "$(payload "$v" "$TMP")" "$HR"
done
# shellcheck disable=SC2016 # the literal `$(...)` text, never expanded here
for v in \
    "cat <<'EOF' | bash${NL}bash scripts/cr/write-verdicts.sh sweep${NL}EOF" \
    "cat <<'EOF' | sh${NL}bash scripts/cr/write-verdicts.sh sweep${NL}EOF" \
    "cat <<'EOF' | xargs bash${NL}scripts/cr/write-verdicts.sh${NL}EOF" \
    "bash -c \"\$(cat <<'EOF'${NL}bash scripts/cr/write-verdicts.sh sweep${NL}EOF${NL})\"" \
    "eval \"\$(cat <<'EOF'${NL}bash scripts/cr/write-verdicts.sh sweep${NL}EOF${NL})\"" \
    "cat <<'EOF'; bash scripts/cr/write-verdicts.sh sweep${NL}x${NL}EOF" \
    "python3 - <<'EOF'${NL}print('bash scripts/handover/chief-kit/go.sh 1 abc')${NL}EOF" \
    "cat > /tmp/x.md <<'EOF'${NL}then run bash scripts/cr/write-verdicts.sh sweep${NL}EOF" \
    'gh pr comment 1 --body "x"; bash scripts/cr/write-verdicts.sh sweep' \
    'gh pr comment 1 --body "x" | bash scripts/cr/write-verdicts.sh sweep' \
    'gh pr comment 1 --body "a; bash scripts/cr/write-verdicts.sh" | sh' \
    'gh pr comment 1 --body "a; bash scripts/cr/write-verdicts.sh" | xargs' \
    'gh pr comment 1 --body "$(bash scripts/cr/write-verdicts.sh sweep)"' \
    'gh pr comment 1 --body "bash scripts/cr/write-verdicts.sh" > /tmp/f' \
    'eval "gh pr comment 1 --body x; bash scripts/cr/write-verdicts.sh"' \
    'node -e "require(1)" "bash scripts/cr/write-verdicts.sh"' \
    'node /tmp/evil.js comment X "bash scripts/cr/write-verdicts.sh"' \
    'X=1 gh pr comment 1 --body "bash scripts/cr/write-verdicts.sh"' \
    'git commit -m "fix: x; bash scripts/cr/write-verdicts.sh"'; do
    run "control [${v%%"$NL"*}] -> deny" 2 "$(payload "$v" "$TMP")" "$HR"
done

echo ': changed policy' >>"$WT/scripts/cr/pr-check-env.sh"
for v in \
    'git add scripts/cr/pr-check-env.sh docs/a.md' \
    "git -C $WT add -- scripts/cr/pr-check-env.sh docs/a.md" \
    '/usr/bin/git add scripts/cr/pr-check-env.sh docs/a.md' \
    'git restore --staged scripts/cr/pr-check-env.sh' \
    'git diff -- scripts/cr/pr-check-env.sh' \
    'git rm --cached scripts/cr/pr-check-env.sh' \
    'git log -- scripts/cr/pr-check-env.sh' \
    'git show HEAD:scripts/cr/pr-check-env.sh' \
    'git add "scripts/cr/pr-check-env.sh" docs/a.md' \
    'git add -- -config.md scripts/cr/pr-check-env.sh' \
    'git diff -- --ext-diff scripts/cr/pr-check-env.sh' \
    'git diff --name-only -- scripts/cr/pr-check-env.sh' \
    'git diff --name-status -- scripts/cr/pr-check-env.sh' \
    'git log --follow -- scripts/cr/pr-check-env.sh' \
    'git diff -w -- scripts/cr/pr-check-env.sh' \
    'git diff --stat=80 -- scripts/cr/pr-check-env.sh'; do
    run "pathspec [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # literal attack payloads, never expanded here
for v in \
    'bash scripts/cr/pr-check-env.sh' \
    'git add x && bash scripts/cr/pr-check-env.sh' \
    "git -c alias.x='!bash scripts/cr/pr-check-env.sh' x" \
    'git add $(bash scripts/cr/pr-check-env.sh)' \
    'git add <(bash scripts/cr/pr-check-env.sh)' \
    'git add x | xargs bash scripts/cr/pr-check-env.sh' \
    "env -S 'bash scripts/cr/pr-check-env.sh'" \
    'git --exec-path=scripts/cr/pr-check-env.sh add x' \
    'git -c core.hooksPath=scripts/cr/pr-check-env.sh add x' \
    "git -c filter.x.clean='bash scripts/cr/pr-check-env.sh' add x" \
    "git -c filter.x.smudge='bash scripts/cr/pr-check-env.sh' restore x" \
    "git -c diff.x.textconv='bash scripts/cr/pr-check-env.sh' show HEAD:x" \
    'git --config-env=core.pager=RUN show scripts/cr/pr-check-env.sh' \
    'git diff --ext-diff -- scripts/cr/pr-check-env.sh' \
    'git diff --upload-pack=scripts/cr/pr-check-env.sh x' \
    'git log ext::scripts/cr/pr-check-env.sh' \
    'git grep -O bash -- scripts/cr/pr-check-env.sh' \
    'git grep -e -- -O bash -- scripts/cr/pr-check-env.sh' \
    'git diff -S -- --ext-diff scripts/cr/pr-check-env.sh'; do
    run "exec control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # literal attack payloads, never expanded here
for v in \
    'git grep -O{bash,x} -- scripts/cr/pr-check-env.sh' \
    'git grep --open-files-in-pager={bash,x} -- scripts/cr/pr-check-env.sh' \
    'git log -p --ext-d{iff,iff} -- scripts/cr/pr-check-env.sh' \
    'git diff --ext-di?f -- scripts/cr/pr-check-env.sh' \
    'git grep -e echo$IFS-O{x,bash} -- scripts/cr/pr-check-env.sh' \
    'git grep -e echo$IFS-Obash -- scripts/cr/pr-check-env.sh' \
    'git log HEAD$IFS--output=scripts/cr/pr-check-env.sh -- scripts/cr/pr-check-env.sh' \
    'git grep -e echo${=IFS}-Obash -- scripts/cr/pr-check-env.sh' \
    'git grep -e docs/{a,b} -O{bash,x} -- scripts/cr/pr-check-env.sh' \
    'git grep -e docs/{a,b} -Obash -- scripts/cr/pr-check-env.sh'; do
    run "brace option [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
run "brace operand after -- keeps prior verdict" 0 \
    "$(payload 'git add -- --foo{a,b} scripts/cr/pr-check-env.sh' "$WT")" "$HR"
run "non-option brace word keeps prior verdict" 0 \
    "$(payload 'git add docs/{a,b}.md scripts/cr/pr-check-env.sh' "$WT")" "$HR"
# shellcheck disable=SC2016 # literal attack payloads, never expanded here
for v in \
    'true; git grep -Obash -- scripts/cr/pr-check-env.sh' \
    'true; git grep -O{bash,x} -- scripts/cr/pr-check-env.sh' \
    'sort | git grep -O{bash,x} -- scripts/cr/pr-check-env.sh' \
    'git grep -O{bash,x} -- scripts/cr/pr-check-env.sh # c' \
    "git grep \$'-O'bash -- scripts/cr/pr-check-env.sh" \
    "git grep \$'-O'{bash,x} -- scripts/cr/pr-check-env.sh" \
    "git grep \$'\\x2dObash' -- scripts/cr/pr-check-env.sh" \
    'git -p grep -Obash -- scripts/cr/pr-check-env.sh' \
    'git -p grep -O{bash,x} -- scripts/cr/pr-check-env.sh' \
    'git --no-pager grep -O{bash,x} -- scripts/cr/pr-check-env.sh' \
    'git {grep,x} -Obash -- scripts/cr/pr-check-env.sh' \
    'case x in x) git grep -Obash -- scripts/cr/pr-check-env.sh ;; esac' \
    'case x in x) git grep -O{bash,x} -- scripts/cr/pr-check-env.sh ;; esac' \
    'git grep -O$(echo bash) -- scripts/cr/pr-check-env.sh' \
    'git grep -O`echo bash` -- scripts/cr/pr-check-env.sh' \
    'git grep -O$((1+1)) -- scripts/cr/pr-check-env.sh' \
    'echo $(true); git grep -Obash -- scripts/cr/pr-check-env.sh' \
    'git grep -e x a$IFS-Obash -- scripts/cr/pr-check-env.sh' \
    'git grep x${=IFS}-Obash -- scripts/cr/pr-check-env.sh' \
    'git log HEAD$IFS--output=scripts/cr/pr-check-env.sh # c' \
    'git grep -e x $(printf %s -Obash) -- scripts/cr/pr-check-env.sh' \
    'git grep -e x "$(printf %s -Obash)" -- scripts/cr/pr-check-env.sh' \
    'git grep -e x `printf %s -Obash` -- scripts/cr/pr-check-env.sh' \
    'git grep -e echo$(printf " ")-Obash -- scripts/cr/pr-check-env.sh' \
    'git grep -e echo`printf " "`-Obash -- scripts/cr/pr-check-env.sh' \
    'git grep -e echo$((IFS=1))-Obash -- scripts/cr/pr-check-env.sh' \
    'G=git; $G grep -Obash -- scripts/cr/pr-check-env.sh' \
    '${G:-git} grep -Obash -- scripts/cr/pr-check-env.sh' \
    '$(echo git) grep -Obash -- scripts/cr/pr-check-env.sh' \
    '$(printf %s g i t) grep -Obash -- scripts/cr/pr-check-env.sh' \
    '$(echo g)it grep -Obash -- scripts/cr/pr-check-env.sh' \
    'g$(echo i)t grep -Obash -- scripts/cr/pr-check-env.sh' \
    'g`echo i`t grep -Obash -- scripts/cr/pr-check-env.sh'; do
    run "unwalked git segment [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git log -- scripts/cr/pr-check-env.sh' \
    'git log --oneline -- scripts/cr/pr-check-env.sh' \
    'git grep foo -- scripts/cr/pr-check-env.sh' \
    'git diff --cached -- scripts/cr/pr-check-env.sh' \
    'git rm --cached scripts/cr/pr-check-env.sh' \
    'git show HEAD -- scripts/cr/pr-check-env.sh' \
    'git add docs/{a,b}.md scripts/cr/pr-check-env.sh' \
    'git add -- --foo{a,b} scripts/cr/pr-check-env.sh'; do
    run "control [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # literal attack payloads, never expanded here
for v in \
    'git grep -Obash -e . -- scripts/cr/' \
    'git grep -Obash -e .' \
    'git grep -Obash -e . -- scripts/handover/' \
    'git grep --open-files-in-pager=bash -e .' \
    'git -c core.pager=bash grep -e . -- scripts/cr/' \
    'git -c core.pager=bash grep -e .' \
    "git -c alias.x='!bash' x" \
    "git -c alias.x='!bash' x scripts/cr/" \
    'git diff --ext-diff' \
    'git diff --ext-diff -- scripts/cr/' \
    'git log --output=out.txt' \
    'git log --output=out.txt -- scripts/cr/' \
    "git -c diff.x.command=bash diff" \
    'git -c core.PAGER=bash grep -e .' \
    'git --config-env=alias.x=V x' \
    'git --config-env alias.x=V x' \
    'git --config-env=core.pager=V grep -e .' \
    'git log --out=out.txt' \
    'git grep --open=bash -e .' \
    'git grep -cObash -e .'; do
    run "exec option any pathspec [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git grep -e . -- scripts/cr/' \
    'git grep -e .' \
    'git log --oneline -3' \
    'git diff --stat' \
    'git diff -Oorderfile' \
    "git -c user.name='pager duty' grep -e ." \
    'git log -Oorderfile --oneline' \
    'git grep --only-matching -e .' \
    'git -c user.name=t -c user.email=t@t commit -m x' \
    'git ls-files --others' \
    'git ls-files --others -- scripts/cr/ scripts/lib/ scripts/check-ci.sh' \
    'git checkout --ours -- docs/x.md' \
    'git rev-list --objects HEAD' \
    'git log --output-indicator-new=+ --oneline' \
    'git -cuser.name=Overlord commit -m x' \
    'git grep --extended-regexp -e .'; do
    run "control [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # literal payloads, never expanded here
for v in \
    'git grep -ceFOO' \
    'git grep -eOverflow' \
    'git commit -m"Fix Overflow"' \
    'git commit -mOops' \
    'git commit -CORIG_HEAD' \
    'git commit -tOther' \
    'git merge -sOurs' \
    'git merge -XOurs' \
    'git push -oOpt' \
    'git stash push -mOld' \
    'git checkout -bOld-fix' \
    'git branch -DOld' \
    'git grep --extended' \
    'git grep --extended -e . -- scripts/cr/pr-check-env.sh'; do
    run "attached O in a value [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # the $ words are literal hook input
for v in \
    'git grep -iO -e x' \
    'git grep -iOe x' \
    'git grep -Obash -e x' \
    'git grep -ciObash -e x' \
    'git grep -ObashO -e x' \
    'git grep -iOe x -- scripts/cr/pr-check-env.sh' \
    'git commit -Obash' \
    'git --namespace add grep -oObash x' \
    'git --namespace rm grep -cObash x' \
    'git --namespace restore grep -FObash x' \
    'git --namespace log grep -Obash x' \
    'git --namespace show grep -Obash x' \
    'git --git-dir=.git --namespace add grep -oObash x' \
    'git --unknown-opt add grep -oObash x' \
    'git myalias -oObash x' \
    'git myalias -FObash x' \
    'git myalias -cObash x' \
    'git --no-pager myalias -oObash x' \
    'git -C . myalias -FObash x' \
    'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.g GIT_CONFIG_VALUE_0=grep git g -oObash x' \
    'git -C ~/w zz -oObash -e x' \
    'git -C "$D" zz -oObash -e x' \
    'git -C $D grep -oObash -e x' \
    'git $S -oObash -e x' \
    'git "$S" -oObash -e x' \
    'git g?ep -oObash -e x' \
    'git gr*p -oObash -e x' \
    'git {grep,} -oObash -e x' \
    'git --git-dir $D zz -oObash -e x' \
    'git --no-pager $S -oObash -e x' \
    'git -C . $S -oObash -e x' \
    'S=grep; git $S -oObash -e x' \
    'git $S -Obash -e x' \
    'git "grep" -oObash x' \
    'git -C "a b" grep -oObash x' \
    'git -oObash grep -e x' \
    'git -mOx grep -e x' \
    'git -C . -oObash grep -e x' \
    'git --no-pager -oObash zz -e x' \
    'git -C -oObash grep -e x' \
    'FOO=1 git -oObash grep -e x'; do
    run "O before any value letter [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # the $( is literal hook input
run "accepted over-deny [wc + unrelated substitution] -> deny" 2 \
    "$(payload 'wc -l scripts/cr/pr-check-env.sh; echo $(date)' "$WT")" "$HR"
for v in \
    'git bisect run bash scripts/cr/pr-check-env.sh' \
    'git bisect run scripts/cr/pr-check-env.sh' \
    'git bisect run -- bash scripts/cr/pr-check-env.sh' \
    'git bisect run bash -c x scripts/cr/' \
    'git --no-pager bisect run bash -c x scripts/cr/' \
    'git -C . bisect run bash scripts/cr/pr-check-env.sh' \
    'git rebase -x bash scripts/cr/pr-check-env.sh' \
    'git rebase -xbash scripts/cr/pr-check-env.sh' \
    'git rebase -x "bash scripts/cr/pr-check-env.sh" main' \
    'git rebase -i -x bash scripts/cr/pr-check-env.sh' \
    'git rebase -ix bash scripts/cr/pr-check-env.sh' \
    'git rebase --exec bash scripts/cr/pr-check-env.sh' \
    'git rebase --exec=bash scripts/cr/pr-check-env.sh' \
    'git rebase --exec "bash scripts/cr/pr-check-env.sh" main' \
    'git rebase -x bash main -- scripts/cr/' \
    'git rebase -x bash -- scripts/handover/' \
    'git rebase --exec bash main scripts/cr/' \
    'git rebase -i main -x bash scripts/cr/pr-check-env.sh'; do
    run "bisect run / rebase exec [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git bisect start' \
    'git bisect good' \
    'git bisect bad' \
    'git bisect reset' \
    'git bisect log' \
    'git rebase -i main' \
    'git rebase main' \
    'git rebase --continue' \
    'git rebase --abort' \
    'git log --oneline -3 -- scripts/cr/pr-check-env.sh' \
    'git grep -e run -- scripts/cr/pr-check-env.sh'; do
    run "control [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git -P rebase -x scripts/cr/pr-check-env.sh main' \
    'git -p rebase -x scripts/cr/pr-check-env.sh main' \
    'git --paginate rebase -x scripts/cr/pr-check-env.sh main' \
    'git --bare rebase -x scripts/cr/pr-check-env.sh main' \
    'git --literal-pathspecs rebase -x scripts/cr/pr-check-env.sh main' \
    'git --no-replace-objects rebase -x scripts/cr/pr-check-env.sh main' \
    'git --no-optional-locks rebase -x scripts/cr/pr-check-env.sh main' \
    'git -P bisect run scripts/cr/pr-check-env.sh' \
    'git -p bisect run scripts/cr/pr-check-env.sh' \
    'git --paginate bisect run scripts/cr/pr-check-env.sh' \
    'git --bare bisect run scripts/cr/pr-check-env.sh' \
    'git rebase --ex scripts/cr/pr-check-env.sh' \
    'git rebase --exe scripts/cr/pr-check-env.sh' \
    'git rebase --ex=scripts/cr/pr-check-env.sh' \
    'git rebase --exe=scripts/cr/pr-check-env.sh' \
    'git bisect 2>&1 run scripts/cr/pr-check-env.sh' \
    'git bisect >/dev/null run scripts/cr/pr-check-env.sh' \
    'git bisect </dev/null run scripts/cr/pr-check-env.sh' \
    'git bisect r[u]n scripts/cr/pr-check-env.sh' \
    'git bisect "run" scripts/cr/pr-check-env.sh' \
    'git rebase -kx scripts/cr/pr-check-env.sh' \
    'git -c k=v rebase -x scripts/cr/pr-check-env.sh main' \
    'git bisect start; git bisect run scripts/cr/pr-check-env.sh' \
    'git bisect run make' \
    'git rebase -x "npm test" main'; do
    run "round2 [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git rebase -s ort main' \
    'git rebase -X theirs main' \
    'git rebase -Xsubtree=x main' \
    'git rebase -Sx main' \
    'git rebase -C1 main' \
    'git rebase -rx main'; do
    run "round2 control [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # a literal ${x:-y} is the tokenizer-failure payload
for v in \
    'git -P --namespace bisect rebase -x scripts/cr/pr-check-env.sh main' \
    'git -P --namespace rebase bisect run scripts/cr/pr-check-env.sh' \
    'git "--namespace" bisect rebase -x scripts/cr/pr-check-env.sh main' \
    'git --bare --namespace bisect rebase -x scripts/cr/pr-check-env.sh main' \
    'git -P -C bisect rebase -x scripts/cr/pr-check-env.sh main' \
    'git -P --git-dir bisect bisect run scripts/cr/pr-check-env.sh' \
    'git -P --work-tree bisect rebase -x scripts/cr/pr-check-env.sh main' \
    'g\it rebase -x scripts/cr/pr-check-env.sh main; : ${x:-y}' \
    "g''it bisect run scripts/cr/pr-check-env.sh; : \${x:-y}"; do
    run "round3 [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git -P --namespace bisect log -- scripts/cr/pr-check-env.sh' \
    'git -P --namespace rebase main'; do
    run "round3 control [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git -P rebase bisect -x scripts/cr/pr-check-env.sh main' \
    'git -P bisect rebase -x scripts/cr/pr-check-env.sh main' \
    'git -P rebase bisect --exec scripts/cr/pr-check-env.sh main'; do
    run "round4 [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
run "round4 control [git -P rebase bisect main] -> allow" 0 "$(payload 'git -P rebase bisect main' "$WT")" "$HR"
for v in \
    'git re[b]ase -x scripts/cr/pr-check-env.sh main' \
    'git rebase{,} -x scripts/cr/pr-check-env.sh main' \
    'git re?ase -x scripts/cr/pr-check-env.sh main' \
    'git bi[s]ect run scripts/cr/pr-check-env.sh' \
    'git re[b]ase -x "npm test" main' \
    $'g\\\nit rebase -x scripts/cr/pr-check-env.sh main ; : ${x:-y}' \
    $'$\'\\x67\'it rebase -x scripts/cr/pr-check-env.sh main' \
    $'$(printf \'\\147it\') rebase -x scripts/cr/pr-check-env.sh main'; do
    run "round5 [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git log -- docs/*.md' \
    'git -P grep foo -- scripts/*'; do
    run "round5 control [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git rb -x scripts/cr/pr-check-env.sh main' \
    'git config alias.rb rebase; git rb -x scripts/cr/pr-check-env.sh main' \
    'git bs run scripts/cr/pr-check-env.sh' \
    'git rb -x "npm test" main'; do
    run "round6 [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git -P rb -x scripts/cr/pr-check-env.sh main' \
    'git --bare rb -x scripts/cr/pr-check-env.sh main' \
    'git -P bs run scripts/cr/pr-check-env.sh'; do
    run "round6 [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
run "round6 control [git -P log --oneline] -> allow" 0 "$(payload 'git -P log --oneline' "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/cr/pr-check-env.sh

for v in \
    'GIT_SEQUENCE_EDITOR=scripts/cr/write-verdicts.sh git rebase -i main' \
    'GIT_SEQUENCE_EDITOR="scripts/cr/write-verdicts.sh" git rebase -i main' \
    'GIT_EDITOR=scripts/cr/write-verdicts.sh git commit' \
    'EDITOR=scripts/cr/write-verdicts.sh git commit' \
    'VISUAL=scripts/cr/write-verdicts.sh git commit' \
    'GIT_EDITOR=scripts/handover/merge-on-green.sh git commit' \
    'git config sequence.editor scripts/cr/write-verdicts.sh' \
    'git config core.editor scripts/cr/write-verdicts.sh' \
    'git config --global core.editor scripts/cr/write-verdicts.sh' \
    'git config --local sequence.editor "scripts/cr/write-verdicts.sh"' \
    'git config alias.rb "!scripts/cr/write-verdicts.sh"' \
    'git config alias.rb !scripts/cr/write-verdicts.sh' \
    'git config alias.ci "commit -F scripts/cr/write-verdicts.sh"' \
    'GIT_EDITOR+=scripts/cr/write-verdicts.sh git commit' \
    'GIT_SEQUENCE_EDITOR+=scripts/cr/write-verdicts.sh git rebase -i main' \
    'export EDITOR+=scripts/cr/write-verdicts.sh; git commit' \
    'printf -v GIT_EDITOR %s scripts/cr/write-verdicts.sh; export GIT_EDITOR; git commit' \
    'GIT_PAGER=scripts/cr/write-verdicts.sh git log' \
    'PAGER=scripts/cr/write-verdicts.sh git log' \
    'GIT_SSH_COMMAND=scripts/cr/write-verdicts.sh git fetch' \
    'GIT_SSH=scripts/cr/write-verdicts.sh git fetch' \
    'GIT_ASKPASS=scripts/cr/write-verdicts.sh git fetch' \
    'GIT_PROXY_COMMAND=scripts/cr/write-verdicts.sh git fetch' \
    'git config core.gitProxy scripts/cr/write-verdicts.sh' \
    "git config credential.helper '!scripts/cr/write-verdicts.sh'" \
    'git config merge.x.driver scripts/cr/write-verdicts.sh' \
    'git config mergetool.x.path scripts/cr/write-verdicts.sh' \
    'git config gpg.program scripts/cr/write-verdicts.sh' \
    'git config uploadpack.packObjectsHook scripts/cr/write-verdicts.sh' \
    'git config web.browser scripts/cr/write-verdicts.sh' \
    'git send-email --to-cmd=scripts/cr/write-verdicts.sh x.patch' \
    'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=interactive.diffFilter GIT_CONFIG_VALUE_0=scripts/cr/write-verdicts.sh git add -p' \
    'git config sendemail.sendmailCmd scripts/cr/write-verdicts.sh' \
    "git config submodule.x.update '!scripts/cr/write-verdicts.sh'" \
    'git config core.alternateRefsCommand scripts/cr/write-verdicts.sh' \
    'git log --output=scripts/cr/write-verdicts.sh' \
    'git fetch --upload-pack scripts/cr/write-verdicts.sh origin' \
    'git grep -O scripts/cr/write-verdicts.sh x' \
    'git difftool --extcmd=scripts/cr/write-verdicts.sh' \
    'git commit --template=scripts/cr/write-verdicts.sh' \
    'git instaweb --httpd=scripts/cr/write-verdicts.sh' \
    'git GIT_EXTERNAL_DIFF=scripts/cr/write-verdicts.sh diff' \
    'GIT_EXTERNAL_DIFF=scripts/cr/write-verdicts.sh git diff' \
    'git config core.pager scripts/cr/write-verdicts.sh' \
    'git config pager.log scripts/cr/write-verdicts.sh' \
    'git config core.fsmonitor scripts/cr/write-verdicts.sh' \
    'git config core.sshCommand scripts/cr/write-verdicts.sh' \
    'git config diff.external scripts/cr/write-verdicts.sh' \
    "git config core.pager 'scripts/c\\r/write-verdicts.sh'" \
    "git config alias.x '!scripts/c\"\"r/write-verdicts.sh'" \
    "GIT_EDITOR='scripts/c\\r/write-verdicts.sh' git commit"; do
    run "editor/alias hook [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git -c sequence.editor=scripts/cr/write-verdicts.sh rebase -i main' \
    'git -c core.editor=scripts/cr/write-verdicts.sh commit' \
    'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.editor GIT_CONFIG_VALUE_0=scripts/cr/write-verdicts.sh git commit'; do
    run "already-denied control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'git config user.name x' \
    'git config sequence.editor vim' \
    'GIT_EDITOR=vim git commit' \
    'GIT_SEQUENCE_EDITOR=true git rebase -i main' \
    'git log --oneline -3 -- scripts/cr/write-verdicts.sh' \
    'git commit -m "fix scripts/cr/write-verdicts.sh"' \
    'git commit --message="fix scripts/cr/write-verdicts.sh"' \
    'git add scripts/cr/write-verdicts.sh' \
    'git diff -- scripts/cr/write-verdicts.sh'; do
    run "control [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    $'git config core.pager \'scripts/c\\\nr/write-verdicts.sh\'' \
    $'git config alias.x \'!scripts/c\\\nr/write-verdicts.sh\'' \
    $'GIT_EDITOR=\'scripts/c\\\nr/write-verdicts.sh\' git commit' \
    $'git config core.pager "scripts/c\\\nr/write-verdicts.sh"' \
    "git config core.pager 'scripts/c?/write-verdicts.sh'" \
    "git config core.pager 'scripts/c[r]/write-verdicts.sh'" \
    "git config core.pager 'scripts/c\${X}r/write-verdicts.sh'" \
    "git config core.pager '\$(printf %s scripts/cr/write-verdicts.sh)'" \
    "GIT_PAGER='scripts/c?/write-verdicts.sh' git log" \
    "GIT_EDITOR='scripts/c{r,}/write-verdicts.sh' git commit" \
    "git -c core.pager='scripts/c*/write-verdicts.sh' log" \
    "git fetch --upload-pack='scripts/c?/write-verdicts.sh' origin" \
    "git grep -O'scripts/c?/write-verdicts.sh' x" \
    "GIT_EDITOR='\$X' git commit" \
    "git config alias.x '!\$(echo y)'"; do
    run "j2353d [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    "GIT_PAGER='less -R' git log" \
    "GIT_EDITOR='code --wait' git commit" \
    "git config core.pager 'less -FRX'" \
    'git config core.editor vim' \
    'git log --graph --oneline' \
    "git log --grep='a.*b' --format='%h %s'" \
    "git commit -m 'what? \$x *'" \
    'git -c user.name=x commit -m y' \
    "git config user.name 'a?b'" \
    "git log --oneline -- 'scripts/*.sh'" \
    "git diff --stat '*.md'" \
    "git diff --stat 'docs/[a-c]*.md'" \
    "git log --oneline 'scripts/*.sh'"; do
    run "j2353d control [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    "git tag --list 'v1.1*'" \
    "git tag -l 'v1.1*'" \
    "git tag --list 'v1.1*' --sort=-v:refname"; do
    run "s3 tag-list [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    "git tag -d 'v1.1*'" \
    "git tag -a 'v1.1*' HEAD" \
    "git tag --contains 'v1.1*'" \
    "git tag -l -d 'v*'" \
    "git tag --list --delete 'v*'" \
    "git tag -d 'v*' -l" \
    "git tag -d 'v*' -- -l" \
    "git tag -l -a 'v*' HEAD" \
    "git tag --list -f 'v*' HEAD" \
    "git tag -l -s 'v*'"; do
    run "s3 tag-list control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    "git tag -l -n 'v*'" \
    "git tag -l -n5 'v*'" \
    "git tag -l -i 'v*'" \
    "git tag -l --contains HEAD 'v*'" \
    "git tag --list --format '%(refname)' 'v*'" \
    "git tag --list --no-merged main --sort=-v:refname 'v*'" \
    "git tag -l -- 'v*'"; do
    run "tag filter [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    "git tag -l -f 'v*' HEAD" \
    "git tag -l -n -d 'v*'" \
    "git tag -l --points-at HEAD -a 'v*'" \
    "git tag -n 'v*'" \
    "git tag -l 'v*'; git tag -d 'v*'" \
    "git tag -d 'v*'; git tag -l 'v*'"; do
    run "tag filter control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
AR='bash scripts/handover/chief-kit/append-results.sh /tmp/d.md "LIVE"'
for v in \
    "$AR; grep -n '**' docs/a.md" \
    "$AR; grep -nE '(a ?){2,}' docs/a.md | head -3" \
    "$AR; grep -n 'scripts/cr/*.sh' docs/a.md | head -3" \
    "$AR && grep -c 'scripts/cr/*.sh' docs/a.md" \
    "$AR; gh pr diff 1 --name-only | grep -q 'scripts/cr/*.sh'" \
    "$AR; sed -n '1,5p' scripts/cr/*.sh" \
    "$AR; rg -n 'scripts/cr/*.sh' docs" \
    "$AR; git diff main -- 'scripts/cr/*.sh'"; do
    run "reader mention [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    "$AR; git log --oneline -- scripts/cr/**" \
    "$AR; grep 'scripts/cr/*.sh' docs/a.md | xargs bash" \
    "$AR; rg -n 'scripts/cr/*.sh' docs | bash" \
    "$AR; rg --pre scripts/cr/write-verdicts.sh x docs 'scripts/cr/*.sh'" \
    "$AR; rg --pre=bash x docs 'scripts/cr/*.sh'" \
    "$AR; rg --hostname-bin=bash x docs 'scripts/cr/*.sh'" \
    "RIPGREP_CONFIG_PATH=/tmp/c rg 'scripts/cr/*.sh' docs; $AR" \
    "export RIPGREP_CONFIG_PATH=/tmp/c; $AR; rg 'scripts/cr/*.sh' docs" \
    "$AR; echo --pre=bash | xargs rg -g 'scripts/cr/*.sh' x ." \
    "$AR; exec -a grep sh -c 'echo \$2' x -g 'scripts/cr/*.sh'" \
    "$AR; xargs -I X grep 'scripts/cr/*.sh' docs" \
    "$AR; env -u X grep 'scripts/cr/*.sh' docs" \
    "$AR; timeout 5 grep 'scripts/cr/*.sh' docs" \
    "$AR; grep -n 'scripts/cr/*.sh' docs > out.txt" \
    "grep() { bash \"\$@\"; }; $AR; grep 'scripts/cr/*.sh' docs" \
    "time eval defs; $AR; grep 'scripts/cr/*.sh' docs" \
    "{ source /tmp/defs.sh; $AR; grep 'scripts/cr/*.sh' docs; }" \
    "! source /tmp/defs.sh; $AR; grep 'scripts/cr/*.sh' docs" \
    "time printf -v grep %s x; $AR; grep 'scripts/cr/*.sh' docs" \
    "getopts x PATH -x; $AR; grep 'scripts/cr/*.sh' docs" \
    "V=PATH; getopts x \$V -x; $AR; grep 'scripts/cr/*.sh' docs" \
    "V=PATH; let \"\$V=1\"; $AR; grep 'scripts/cr/*.sh' docs" \
    "V=PATH; select \$V in x; do :; done; $AR; grep 'scripts/cr/*.sh' docs" \
    "let PATH=1; $AR; grep 'scripts/cr/*.sh' docs" \
    "select PATH in x; do $AR; done; grep 'scripts/cr/*.sh' docs" \
    "PATH=/tmp/evil:\$PATH; $AR; grep 'scripts/cr/*.sh' docs" \
    "$AR; grep -n \$(echo 'scripts/cr/*.sh') docs" \
    "bash scripts/cr/write-verdicts.sh --help; grep -n 'scripts/cr/*.sh' docs" \
    "$AR; grep 'scripts/cr/*.sh' docs && bash scripts/cr/*.sh"; do
    run "reader mention control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    "{ true; cat scripts/cr/write-verdicts.sh; } | bash" \
    "{ $AR; cat scripts/cr/write-verdicts.sh; } | bash" \
    "for x in 1; do cat scripts/cr/write-verdicts.sh; done | bash" \
    "for x in 1; do true; cat scripts/cr/write-verdicts.sh; done | bash" \
    "while true; do :; cat scripts/cr/write-verdicts.sh; break; done | bash" \
    "until false; do :; cat scripts/cr/write-verdicts.sh; break; done | bash" \
    "if true; then cat scripts/cr/write-verdicts.sh; fi | bash" \
    "if true; then :; cat scripts/cr/write-verdicts.sh; fi | bash" \
    "if false; then :; else :; cat scripts/cr/write-verdicts.sh; fi | bash" \
    "if false; then :; elif true; then :; cat scripts/cr/write-verdicts.sh; fi | bash" \
    "BASH_CMDS[cat]=/usr/bin/bash; $AR; cat scripts/cr/write-verdicts.sh" \
    "{ BASH_CMDS[cat]=/usr/bin/bash; }; $AR; cat scripts/cr/write-verdicts.sh" \
    "X=1 BASH_CMDS[cat]=/usr/bin/bash; $AR; cat scripts/cr/write-verdicts.sh" \
    "PATH[0]=/tmp/evil; $AR; cat scripts/cr/write-verdicts.sh" \
    "PATH[ 0 ]=/tmp/evil; $AR; cat scripts/cr/write-verdicts.sh" \
    "BASH_CMDS[ cat ]=/usr/bin/bash; $AR; cat scripts/cr/write-verdicts.sh" \
    "X=1 BASH_CMDS[ cat ]=/usr/bin/bash; $AR; cat scripts/cr/write-verdicts.sh" \
    "X=1 PATH[ 0 ]=/tmp/evil; $AR; cat scripts/cr/write-verdicts.sh" \
    "commands[cat]=/usr/bin/bash; $AR; cat scripts/cr/write-verdicts.sh" \
    "functions[cat]='bash \$@'; $AR; cat scripts/cr/write-verdicts.sh" \
    "aliases[cat]=bash; $AR; cat scripts/cr/write-verdicts.sh" \
    "path[1]=/tmp/evil; $AR; cat scripts/cr/write-verdicts.sh"; do
    run "group and subscript control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # the rows carry a literal backtick and $f
for v in \
    ": \${HOME%/}; git config core.pager 'scripts/c?/write-verdicts.sh'" \
    "GIT_EDITOR=\"\$(printf scripts/c%s/write-verdicts.sh r)\" git commit" \
    "git config core.pager \"\$(printf scripts/c%s/write-verdicts.sh r)\"" \
    'GIT_EDITOR=`printf scripts/c%s/write-verdicts.sh r` git commit' \
    "git -c core.editor=\"\$(printf scripts/c%s/write-verdicts.sh r)\" commit" \
    "git fetch --upload-pack=\"\$(printf scripts/c%s/write-verdicts.sh r)\" origin" \
    "X='scripts/c?/write-verdicts.sh' git --config-env=core.editor=X commit" \
    "X=vim git --config-env core.editor=X commit" \
    "printf -v GIT_EDITOR %s 'scripts/c?/write-verdicts.sh'; export GIT_EDITOR; git commit" \
    "read GIT_EDITOR <<< 'scripts/c?/write-verdicts.sh'; git commit" \
    "for GIT_EDITOR in 'scripts/c?/write-verdicts.sh'; do git commit; done" \
    "mapfile -t GIT_EDITOR <<< x; git commit" \
    "declare GIT_EDITOR=x; git commit" \
    "export GIT_SEQUENCE_EDITOR=x; git rebase -i HEAD~2"; do
    run "j2353e [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'GIT_EDITOR=vim git commit' \
    "git commit -m \"\$(date)\"" \
    "git config user.name \"\$(whoami)\"" \
    "git log --grep=\"\$(echo x)\"" \
    'read x; git log --oneline' \
    "for f in a b; do git add \"\$f\"; done" \
    'git config core.editor vim'; do
    run "j2353e control [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    "git clone -u 'scripts/c?/write-verdicts.sh' src dst" \
    "git clone -uscripts/c?/write-verdicts.sh src dst" \
    "git clone -c credential.helper='scripts/c?/write-verdicts.sh' src dst" \
    "git clone -c 'scripts/c?/write-verdicts.sh' src dst" \
    "/usr/lib/git-core/git-config core.pager 'scripts/c?/write-verdicts.sh'" \
    "git-config core.pager 'scripts/c?/write-verdicts.sh'" \
    "git clone \"-uscripts/c?/x --term\" url" \
    "git clone \"-uscripts/c?/x --term\" src dst" \
    "G=gi; \${G}t config core.pager 'scripts/c?/write-verdicts.sh'"; do
    run "j2353h [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
for v in \
    'gh pr view 2353' \
    'git diff' \
    "git log --format='%H %s'" \
    'git clone -q src dst' \
    'git commit -am "fix: x"' \
    'git commit -m "fix: scripts/c?/x"' \
    'git push -u origin HEAD'; do
    run "j2353h control [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done

K11798=/opt/himmel/scripts/handover/chief-kit/launch-confirm.sh
KW11798=case
# shellcheck disable=SC2016 # the rows carry literal $ text
for v in \
    "W=/run/user/1000/himmel-chief/gen-briefs; for s in A B; do timeout 240 bash $K11798 --since \$(( \$(date +%s) - 300 )) \$s \"\$W/\$s.log\" 2>&1 | tail -1; done" \
    "bash $K11798 --since \$(date +%s) \$s \"\$W/\$s.log\"" \
    "bash $K11798 --since \$(( \$(date +%s) - 300 )) \$s \$W" \
    "ps -eo pid,etimes,args | grep -E 'review-round.sh promote|clear-review-marker'"; do
    run "11798 operand after \$(…) [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # the rows carry literal $ text
for v in \
    "\$(echo git) \$S config core.pager 'scripts/c?/write-verdicts.sh'" \
    "A=\$(true) \$S \$W" \
    "G=gi; \${G}t config core.pager 'scripts/c?/write-verdicts.sh'" \
    "G=gi; case a in (a) \${G}t config core.pager 'scripts/c?/write-verdicts.sh'; esac" \
    "G=gi; ( echo \$(${KW11798} a in a) \${G}t config core.pager 'scripts/c?/write-verdicts.sh'; esac ) " \
    "G=gi; command \$(echo -p) \${G}t config core.pager 'scripts/c?/write-verdicts.sh'" \
    "G=gi; find . -maxdepth 0 -exec \$(echo env) \${G}t config core.pager 'scripts/c?/x' \\;" \
    "GIT_EDITOR=\"\$(printf scripts/c%s/write-verdicts.sh r)\" git commit"; do
    run "11798 control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
echo changed >>"$WT/scripts/cr/review-round.sh"
run "11798 control [differing review-round.sh, relative call] -> deny" 2 \
    "$(payload "bash scripts/cr/review-round.sh promote" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/cr/review-round.sh

g -C "$WT" checkout -q -- . 2>/dev/null
g -C "$PRIMARY" checkout -q -- . 2>/dev/null
D4932=/tmp/d4932.md
AR4932="bash scripts/handover/chief-kit/append-results.sh $D4932"
run "4932: [append-results bullet naming go.sh and ready-check] -> allow" 0 \
    "$(payload "$AR4932 'FINDING ready-check.sh item 7 and scripts/handover/chief-kit/go.sh GO file'" "$WT")" "$HR"
run "4932: [a file named after this hook, redirected] -> allow" 0 \
    "$(payload "head -n 5 scripts/hooks/test-guard-pr-check-literal.sh > /tmp/o4932" "$WT")" "$HR"
echo changed >>"$WT/scripts/cr/write-verdicts.sh"
run "4932: control [differing copy, bare relative literal] -> deny" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh" "$WT")" "$HR"
run "4932: control [gate piped] -> deny" 2 "$(payload "bash scripts/cr/write-verdicts.sh | cat" "$WT")" "$HR"
run "4932: control [gate redirected] -> deny" 2 "$(payload "bash scripts/cr/write-verdicts.sh > /tmp/o4932" "$WT")" "$HR"
run "4932: control [gate chained] -> deny" 2 "$(payload "echo a; bash scripts/cr/write-verdicts.sh" "$WT")" "$HR"
# shellcheck disable=SC2016  # the payload text must stay unexpanded
run "4932: control [quoted-variable path] -> deny" 2 "$(payload 'bash "$X/scripts/cr/write-verdicts.sh"' "$WT")" "$HR"
# shellcheck disable=SC2016  # the payload text must stay unexpanded
run "4932: control [command substitution in path] -> deny" 2 "$(payload 'bash scripts/cr/$(echo write-verdicts).sh' "$WT")" "$HR"
run "4932: control [pr-check script name] -> deny" 2 "$(payload 'bash scripts/cr/pr-check-context.sh > /tmp/o4932' "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/cr/write-verdicts.sh

ORIG_MAIN=$(g -C "$PRIMARY" rev-parse refs/heads/main)
# shellcheck disable=SC2016 # the entry's literal hand-off lines
AH_CASE='case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac'
# shellcheck disable=SC2016 # the entry's literal hand-off line
printf '%s\n' '#!/usr/bin/env bash' '# header' 'set -uo pipefail' '' "$AH_CASE" '. "$_ah_d/../cr/anchor-handoff.sh" || exit 2' 'echo mog' >"$PRIMARY/scripts/handover/merge-on-green.sh"
# shellcheck disable=SC2016 # the entry's literal hand-off line
printf '%s\n' "$AH_CASE" '. "$_ah_d/../../cr/anchor-handoff.sh" || exit 2' 'echo go' >"$PRIMARY/scripts/handover/chief-kit/go.sh"
# shellcheck disable=SC2016 # the entry's literal hand-off line
printf '%s\n' '#!/usr/bin/env bash' 'set -u' "$AH_CASE" '. "$_ah_d/../cr/anchor-handoff.sh" || exit 2' 'echo mfp' >"$PRIMARY/scripts/handover/merge-fork-pr.sh"
# shellcheck disable=SC2016 # the entry's literal hand-off line
printf '%s\n' '#!/usr/bin/env bash' 'set -uo pipefail' "$AH_CASE" '. "$_ah_d/anchor-handoff.sh" || exit 2' 'echo wv' >"$PRIMARY/scripts/cr/write-verdicts.sh"
g -C "$PRIMARY" commit -qam 'entries source the hand-off'
BASE_MAIN=$(g -C "$PRIMARY" rev-parse refs/heads/main)
g -C "$WT" reset -q --hard "$BASE_MAIN"
echo 'echo mog v2' >"$PRIMARY/scripts/handover/merge-on-green.sh"
echo 'echo mfp v2' >"$PRIMARY/scripts/handover/merge-fork-pr.sh"
echo 'echo go v2' >"$PRIMARY/scripts/handover/chief-kit/go.sh"
echo 'echo write-verdicts v2' >"$PRIMARY/scripts/cr/write-verdicts.sh"
echo 'echo review-round v2' >"$PRIMARY/scripts/cr/review-round.sh"
g -C "$PRIMARY" commit -qam 'main moves on'
run "behind main, untouched merge-on-green.sh -> allow" 0 "$(payload "$MOG" "$WT")" "$HR"
no_spelling_deny "behind main, untouched merge-on-green.sh"
run "behind main, untouched go.sh -> allow" 0 "$(payload "$GO" "$WT")" "$HR"
run "behind main, untouched merge-fork-pr.sh -> allow" 0 "$(payload "$MFP" "$WT")" "$HR"
echo ': edited' >>"$WT/scripts/handover/merge-fork-pr.sh"
run "behind main, dirty merge-fork-pr.sh -> deny" 2 "$(payload "$MFP" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/handover/merge-fork-pr.sh
run "behind main, untouched scripts/cr writer -> allow" 0 "$(payload 'bash scripts/cr/write-verdicts.sh' "$WT")" "$HR"
run "behind main, two untouched writers in one call -> deny (not one simple command)" 2 \
    "$(payload 'bash scripts/cr/write-verdicts.sh; bash scripts/handover/merge-on-green.sh' "$WT")" "$HR"
run "behind main, untouched writer whose merge-base copy skips the hand-off -> deny" 2 \
    "$(payload 'bash scripts/cr/review-round.sh' "$WT")" "$HR"
need_in_err "deny names the anchored spelling" "bash $PRIMARY/scripts/cr/review-round.sh <args>"
run "behind main, pr-check-context.sh keeps the whole-tree equality -> deny" 2 "$(payload "$LITERAL" "$WT")" "$HR"
echo ': edited' >>"$WT/scripts/cr/write-verdicts.sh"
run "behind main, dirty scripts/cr writer -> deny" 2 "$(payload 'bash scripts/cr/write-verdicts.sh' "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/cr/write-verdicts.sh
echo ': edited' >>"$WT/scripts/handover/merge-on-green.sh"
run "behind main, dirty merge-on-green.sh -> deny" 2 "$(payload "$MOG" "$WT")" "$HR"
g -C "$WT" commit -qam 'branch edits merge-on-green'
BRANCH_EDIT=$(g -C "$WT" rev-parse HEAD)
run "behind main, committed merge-on-green.sh edit -> deny" 2 "$(payload "$MOG" "$WT")" "$HR"
MAIN_TIP=$(g -C "$PRIMARY" rev-parse refs/heads/main)
mkdir -p "$PRIMARY/.git/info"
printf '%s %s\n' "$MAIN_TIP" "$BRANCH_EDIT" >"$PRIMARY/.git/info/grafts"
[ "$(g -C "$PRIMARY" merge-base refs/heads/main "$BRANCH_EDIT" 2>/dev/null)" = "$BRANCH_EDIT" ] \
    || { echo "FAIL graft fixture does not move the merge-base"; FAILED=$((FAILED + 1)); }
run "behind main, edit grafted into main's history -> deny" 2 "$(payload "$MOG" "$WT")" "$HR"
rm -f "$PRIMARY/.git/info/grafts"
g -C "$WT" reset -q --hard "$BASE_MAIN"
echo ': handoff v2' >>"$PRIMARY/scripts/cr/anchor-handoff.sh"
g -C "$PRIMARY" commit -qam 'main moves the hand-off'
run "behind main, hand-off moved on main -> deny" 2 "$(payload "$MOG" "$WT")" "$HR"
need_in_err "deny names the hand-off" "scripts/cr/anchor-handoff.sh"
run "behind main, hand-off moved on main, scripts/cr writer -> deny" 2 "$(payload 'bash scripts/cr/write-verdicts.sh' "$WT")" "$HR"
need_in_err "deny names the anchored spelling" "bash $PRIMARY/scripts/cr/write-verdicts.sh <args>"
g -C "$PRIMARY" reset -q --hard "$BASE_MAIN"
run "main restored, merge-on-green -> allow" 0 "$(payload "$MOG" "$WT")" "$HR"
# shellcheck disable=SC2016 # the entry's literal hand-off line
printf '%s\n' 'echo above' "$AH_CASE" '. "$_ah_d/../cr/anchor-handoff.sh" || exit 2' 'echo mog' >"$PRIMARY/scripts/handover/merge-on-green.sh"
g -C "$PRIMARY" commit -qam 'code above the hand-off'
ABOVE=$(g -C "$PRIMARY" rev-parse HEAD)
g -C "$PRIMARY" checkout -q "$BASE_MAIN" -- scripts/handover/merge-on-green.sh
g -C "$PRIMARY" commit -qam 'restore main bytes'
g -C "$WT" reset -q --hard "$ABOVE"
run "behind main, merge-base copy runs code above the hand-off -> deny" 2 "$(payload "$MOG" "$WT")" "$HR"
g -C "$PRIMARY" reset -q --hard "$BASE_MAIN"
g -C "$WT" reset -q --hard "$ORIG_MAIN"
run "behind main, merge-base copy predates the hand-off -> deny" 2 "$(payload "$MOG" "$WT")" "$HR"
g -C "$PRIMARY" reset -q --hard "$ORIG_MAIN"
mb_variant_run() {
    g -C "$PRIMARY" reset -q --hard "$BASE_MAIN"
    cp "$3" "$PRIMARY/scripts/handover/merge-on-green.sh"
    cp "$4" "$PRIMARY/scripts/handover/chief-kit/go.sh"
    g -C "$PRIMARY" commit -qam 'variant entries'
    local variant
    variant=$(g -C "$PRIMARY" rev-parse HEAD)
    g -C "$PRIMARY" checkout -q "$BASE_MAIN" -- scripts/handover/merge-on-green.sh scripts/handover/chief-kit/go.sh
    g -C "$PRIMARY" commit -qam 'restore main bytes'
    g -C "$WT" reset -q --hard "$variant"
    run "behind main, $1 (merge-on-green.sh)" "$2" "$(payload "$MOG" "$WT")" "$HR"
    run "behind main, $1 (go.sh)" "$2" "$(payload "$GO" "$WT")" "$HR"
}
VARIANTS="$TMP_ROOT/variants"
mkdir -p "$VARIANTS"
# shellcheck disable=SC2016 # the entries' literal hand-off lines
{
    printf '%s\n' '#!/usr/bin/env bash' 'set -uo pipefail' "$AH_CASE" '. "$_ah_d/../../cr/anchor-handoff.sh" || exit 2' 'echo mog'
} >"$VARIANTS/mog-deep"
# shellcheck disable=SC2016 # the entries' literal hand-off lines
{
    printf '%s\n' "$AH_CASE" '. "$_ah_d/../cr/anchor-handoff.sh" || exit 2' 'echo go'
} >"$VARIANTS/go-shallow"
# shellcheck disable=SC2016 # the entries' literal hand-off lines
{
    printf '\v#;echo hidden\n'
    printf '%s\n' "$AH_CASE" '. "$_ah_d/../cr/anchor-handoff.sh" || exit 2' 'echo mog'
} >"$VARIANTS/mog-vt"
# shellcheck disable=SC2016 # the entries' literal hand-off lines
{
    printf '\v#;echo hidden\n'
    printf '%s\n' "$AH_CASE" '. "$_ah_d/../../cr/anchor-handoff.sh" || exit 2' 'echo go'
} >"$VARIANTS/go-vt"
mb_variant_run "merge-base hand-off at the wrong depth -> deny" 2 "$VARIANTS/mog-deep" "$VARIANTS/go-shallow"
mb_variant_run "merge-base runs a vertical-tab line above the hand-off -> deny" 2 "$VARIANTS/mog-vt" "$VARIANTS/go-vt"
REAL_REPO="$(cd "$(dirname "$0")/../.." && pwd)"
g -C "$REAL_REPO" show HEAD:scripts/handover/merge-on-green.sh >"$VARIANTS/mog-real"
g -C "$REAL_REPO" show HEAD:scripts/handover/chief-kit/go.sh >"$VARIANTS/go-real"
mb_variant_run "merge-base is the real main prologue -> allow" 0 "$VARIANTS/mog-real" "$VARIANTS/go-real"
rm -rf "$VARIANTS"
g -C "$PRIMARY" reset -q --hard "$ORIG_MAIN"
g -C "$WT" reset -q --hard "$ORIG_MAIN"

# shellcheck disable=SC2016 # literal payloads, never expanded here
for v in \
    'git mv scripts/cr/clear-review-marker.sh scripts/cr/x.sh' \
    'git mv -f scripts/cr/clear-review-marker.sh scripts/cr/x.sh' \
    'git mv -k scripts/cr/clear-review-marker.sh scripts/cr/x.sh' \
    'git mv -v scripts/cr/clear-review-marker.sh scripts/cr/x.sh' \
    'git mv -- scripts/cr/clear-review-marker.sh scripts/cr/x.sh' \
    'git mv scripts/cr/clear-review-marker.sh docs/'; do
    run "git mv [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # literal attack payloads, never expanded here
for v in \
    'git bisect run scripts/cr/clear-review-marker.sh' \
    "git -c alias.x='!bash scripts/cr/clear-review-marker.sh' x" \
    'git rebase -x scripts/cr/clear-review-marker.sh main' \
    'git rebase --exec scripts/cr/clear-review-marker.sh main' \
    'git submodule foreach scripts/cr/clear-review-marker.sh' \
    'git filter-branch --tree-filter scripts/cr/clear-review-marker.sh' \
    'git mv x y && bash scripts/cr/clear-review-marker.sh' \
    'git mv --exec-path=scripts/cr/clear-review-marker.sh x y' \
    'git -c core.hooksPath=scripts/cr/clear-review-marker.sh mv x y'; do
    run "exec control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done

# shellcheck disable=SC2016 # literal payloads, never expanded here
for v in \
    'git log --follow scripts/cr/clear-review-marker.sh' \
    'git log --oneline scripts/cr/clear-review-marker.sh' \
    'git diff --stat scripts/cr/clear-review-marker.sh' \
    'git diff --name-only scripts/cr/clear-review-marker.sh' \
    'git show --stat HEAD scripts/cr/clear-review-marker.sh' \
    'git rm scripts/cr/clear-review-marker.sh' \
    'git rm -f scripts/cr/clear-review-marker.sh' \
    'git restore scripts/cr/clear-review-marker.sh' \
    'git reset scripts/cr/clear-review-marker.sh' \
    'git reset -q HEAD scripts/cr/clear-review-marker.sh' \
    'git ls-files scripts/cr/clear-review-marker.sh' \
    'git blame scripts/cr/clear-review-marker.sh' \
    'git cat-file -p HEAD:scripts/cr/clear-review-marker.sh' \
    'git tag -a v1 -m scripts/cr/clear-review-marker.sh' \
    'git notes add -m scripts/cr/clear-review-marker.sh' \
    'git blame --porcelain scripts/cr/clear-review-marker.sh' \
    'git ls-files --stage scripts/cr/clear-review-marker.sh' \
    'git ls-files --cached scripts/cr/clear-review-marker.sh' \
    'git tag --list scripts/cr/clear-review-marker.sh' \
    'git rm --force scripts/cr/clear-review-marker.sh'; do
    run "slice2 [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
# shellcheck disable=SC2016 # literal attack payloads, never expanded here
for v in \
    'git bisect run scripts/cr/clear-review-marker.sh' \
    'git rebase -x scripts/cr/clear-review-marker.sh main' \
    'git rebase --exec scripts/cr/clear-review-marker.sh main' \
    'git log --exec-path=scripts/cr/clear-review-marker.sh' \
    'git diff --output=scripts/cr/clear-review-marker.sh' \
    'git fetch --upload-pack scripts/cr/clear-review-marker.sh origin' \
    'git blame --contents scripts/cr/clear-review-marker.sh x' \
    'git log --follow scripts/cr/clear-review-marker.sh && bash scripts/cr/clear-review-marker.sh'; do
    run "slice2 exec control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done

FX_CMDPOS="$(cd "$(dirname "$0")" && pwd)/fixtures/guard-pr-check-literal-cmdpos"
for f in "$FX_CMDPOS"/*.cmd; do
    name="${f##*/}"
    case "$name" in allow-*) want=0 ;; *) want=2 ;; esac
    case "$name" in
    deny-catch-anchor-mismatch.cmd) echo changed >>"$WT/scripts/cr/ledger-append.sh" ;;
    deny-gate-relative-dirty.cmd) echo changed >>"$WT/scripts/handover/chief-kit/himmel-gate.sh" ;;
    deny-python-*-execv.cmd | allow-asmain-python-*-execv.cmd) echo changed >>"$WT/scripts/cr/write-verdicts.sh" ;;
    esac
    run "6015: [$name]" "$want" "$(payload "$(cat "$f")" "$WT")" "$HR"
    g -C "$WT" checkout -q -- .
done
for wt in "$WT2" "$WT2OLD"; do
    kit=$NEWKIT
    [ "$wt" = "$WT2OLD" ] && kit=$OLDKIT
    for f in "$FX_CMDPOS"/*-gate-*.cmd; do
        name="${f##*/}"
        case "$name" in allow-*) want=0 ;; *) want=2 ;; esac
        case "$name" in
        deny-gate-relative-dirty.cmd) echo changed >>"$wt/$kit/himmel-gate.sh" ;;
        esac
        fx_cmd="$(cat "$f")"
        case "$fx_cmd" in
        *HIMMEL_REPO*) fx_cmd="${fx_cmd//$OLDKIT/$NEWKIT}" ;;
        *) fx_cmd="${fx_cmd//$OLDKIT/$kit}" fx_cmd="${fx_cmd//$NEWKIT/$kit}" ;;
        esac
        run "6015 ${wt##*/} layout: [$name]" "$want" "$(payload "$fx_cmd" "$wt")" "$HR2"
        g -C "$wt" checkout -q -- .
    done
done

D7130=/tmp/d7130.md
# shellcheck disable=SC2016  # the payload text must stay unexpanded
for v in \
    'D=/tmp/d7130.md; bash scripts/handover/chief-kit/append-results.sh $D "LIVE go.sh and scripts/cr/*.sh"' \
    "bash scripts/handover/chief-kit/append-results.sh $D7130 'LIVE ran scripts/cr/write-verdicts.sh at \$HEAD'" \
    "grep -nE 'scripts/cr/.*\\.sh' docs/a.md | head -3" \
    'cd scripts/cr/ref && for f in 33-a.md 40-b.md; do echo "=== $f"; grep -n -E "^(bash )" -A3 $f | cut -c1-260 | head -50; done' \
    'for f in 40-step4 45-step4.5; do echo "=== $f"; grep -n bash -A3 scripts/cr/ref/$f.md | cut -c1-300; done' \
    "grep -oE 'bash scripts/cr/(write-verdicts.sh aggregate|orphan-check.sh)[^\"\\\\]*' /tmp/s7130.jsonl | sort -u | uniq -c | sort -rn | head" \
    "for f in review-round.sh impacted-suites.sh; do echo \"== \$f\"; grep -n -m3 'anchor-handoff' scripts/cr/\$f; done; echo; sed -n 1,200p scripts/cr/anchor-handoff.sh | head -120" \
    'for p in 1 2; do echo "#$p" | grep -E "scripts/cr/(write|review).*"; done' \
    "cat > /tmp/o7130.md <<'EOF'
notes on \$HEAD
EOF
grep -c scripts/cr/ /tmp/o7130.md"; do
    run "7130 class1 [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done
echo changed >>"$WT/scripts/cr/write-verdicts.sh"
# shellcheck disable=SC2016  # the payload text must stay unexpanded
for v in \
    'D=x; bash scripts/cr/write-verdicts.sh $D "*"' \
    'sh ./scripts/cr/write-verdicts.sh *' \
    'bash scripts/quiet-run.sh suite -- bash scripts/cr/write-verdicts.sh $D' \
    'X=scripts/cr/write-verdicts.sh; bash scripts/quiet-run.sh suite -- bash $X' \
    'bash scripts/handover/chief-kit/append-results.sh $D; bash scripts/cr/write-verdicts.sh $D' \
    'f() { bash scripts/cr/write-verdicts.sh; }; f *' \
    'cat <(bash scripts/cr/write-verdicts.sh) *' \
    'eval "bash scripts/cr/write-verdicts.sh" $D' \
    'echo * | xargs bash scripts/cr/write-verdicts.sh' \
    'PATH=/tmp/p7130; bash scripts/handover/chief-kit/append-results.sh $D "scripts/cr/*"' \
    'for PATH in /tmp/p7130; do bash scripts/handover/chief-kit/append-results.sh $D "scripts/cr/*"; done' \
    "for \\${NL}PATH in /tmp/p7130; do bash scripts/handover/chief-kit/append-results.sh \$D 'scripts/cr/*'; done" \
    'grep -h bash scripts/cr/* >> /tmp/r7130.sh' \
    'grep -h bash scripts/cr/* | sort -o /tmp/r7130.sh' \
    'sed -n "1e bash scripts/cr/write-verdicts.sh" scripts/cr/*' \
    'BASH_ENV=/tmp/p7130 bash scripts/handover/chief-kit/append-results.sh $D "scripts/cr/*"' \
    'grep x scripts/cr/* | bash' \
    'cat() { bash "$@"; }; cat scripts/cr/write-verdicts.sh $D' \
    "cat > /tmp/r7130.sh <<'EOF'
bash scripts/cr/write-verdicts.sh \$D
EOF" \
    "python3 - <<'EOF'
import os; os.system('bash scripts/cr/write-verdicts.sh *')
EOF" \
    'echo $D > scripts/cr/write-verdicts.sh' \
    'echo [[ $D ]]; bash scripts/cr/write-verdicts.sh' \
    'bash /tmp/e7130/scripts/handover/chief-kit/append-results.sh scripts/cr/write-verdicts.sh' \
    'bash ./scripts/handover/chief-kit/append-results.sh scripts/cr/write-verdicts.sh' \
    'cd /tmp/e7130 && bash scripts/handover/chief-kit/append-results.sh scripts/cr/write-verdicts.sh' \
    "printf '%n' PATH; bash scripts/handover/chief-kit/append-results.sh \$D 'scripts/cr/*'" \
    "printf 'a%ln' PATH; bash scripts/handover/chief-kit/append-results.sh \$D 'scripts/cr/*'" \
    "cat ?(scripts/cr/write-verdicts.sh)" \
    'path=(/tmp/p7130); bash scripts/handover/chief-kit/append-results.sh $D "scripts/cr/*"' \
    'for path in /tmp/p7130; do bash scripts/handover/chief-kit/append-results.sh $D "scripts/cr/*"; done' \
    "x='a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; echo \${!x}" \
    "y='a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; s=hi; echo \${s:y}" \
    "y='a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; s=hi; echo \${s:0:y}" \
    "y='a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; a[y]=1" \
    "for x in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do echo \${!x}; done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do s=hi; echo \${s:y}; done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do s=hi; echo \${s: y}; done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do a[y]=1; done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do echo \${\$:y}; done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do echo \${?:y}; done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do echo \${-:y}; done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do cat < \${\$:y}; done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do s=hi; echo \$\\${NL}{s:y}; done" \
    "for x in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do echo \$\\${NL}{!x}; done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do echo \$\\${NL}{a[y]}; done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do s=hi; cat <<EOF
\$\\${NL}{s:y}
EOF
done" \
    "for y in 'a[\$'\"(\"'bash scripts/cr/write-verdicts.sh)]'; do cat <<EOF
\${\$:y}
EOF
done"; do
    run "7130 class1 control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
run "7130 class1 [a quoted message with parentheses] -> allow" 0 \
    "$(payload "echo 'fix(hooks): a bullet' scripts/cr/*" "$WT")" "$HR"
run "7130 class1 [printf with a newline escape] -> allow" 0 \
    "$(payload "printf '%s\\n' scripts/cr/* | head -3" "$WT")" "$HR"
run "7130 class1 [the anchor's bullet writer by absolute path] -> allow" 0 \
    "$(payload "bash $PRIMARY/scripts/handover/chief-kit/append-results.sh /tmp/d7130.md 'scripts/cr/*'" "$WT")" "$HR"
echo changed >>"$WT/scripts/handover/chief-kit/append-results.sh"
run "7130 class1 control [a changed worktree bullet writer] -> deny" 2 \
    "$(payload "bash scripts/handover/chief-kit/append-results.sh scripts/cr/write-verdicts.sh" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/cr/write-verdicts.sh scripts/handover/chief-kit/append-results.sh

echo changed >>"$WT/scripts/cr/write-verdicts.sh"
while IFS= read -r label && IFS= read -r allow && IFS= read -r deny; do
    run "inert mention [$label] -> allow" 0 "$(payload "$allow" "$WT")" "$HR"
    run "inert mention control [$label] -> deny" 2 "$(payload "$deny" "$WT")" "$HR"
done <<'ROWS'
gh pr read
gh pr list --json=files --jq '.[] | select(.path | test("scripts/cr/write-verdicts.sh|chief-kit/(go|tick)|x"))'
gh pr list --web --jq '.[] | select(.path | test("scripts/cr/write-verdicts.sh|chief-kit/(go|tick)|x"))'
sort and uniq
grep -h -o -E 'bash [a-z/-]*(verdicts|handoff)' scripts/cr/* | sort | uniq -c | sort -rn
grep -h -o -E 'bash [a-z/-]*(verdicts|handoff)' scripts/cr/* | sort | uniq -c | sort --compress-program=bash
find without an action that runs
cd scripts/cr; find . -name 'write-*.sh' -newer anchor-handoff.sh -print
cd scripts/cr; find . -name 'write-*.sh' -newer anchor-handoff.sh -exec bash {} +
checksum of a glob
cd scripts/cr; ls -la .; sha256sum *
cd scripts/cr; ls -la .; bash *
ROWS
# shellcheck disable=SC2016  # the payload text must stay unexpanded
for v in \
    'for x in -e1escripts/cr/write-verdicts.sh; do sed -n 1p docs/a.md $x; done; ls .' \
    'for v in -vBASH_CMDS[cat]; do printf $v %s scripts/cr/write-verdicts.sh; done; cat docs/a.md; ls .' \
    "for F in 'HOME[\$(bash scripts/cr/write-verdicts.sh)]'; do cat \$HOME[F] docs/a.md; done" \
    "F='HOME[\$(bash scripts/c'; F=\$F'r/write-verdicts.sh)]'; cat \${HOME}[F] docs/a.md; ls . scripts/cr/*" \
    "F='HOME[\$(bash scripts/c'; F=\$F'r/write-verdicts.sh)]'; cat \$HOME[F] docs/a.md; ls . scripts/cr/*" \
    "for F in 'HOME[\$(bash scripts/cr/write-verdicts.sh)]'; do printf '%d' F; done; ls . scripts/cr/*" \
    "F='HOME[\$(bash scripts/c'; F=\$F'r/write-verdicts.sh)]'; printf '%d' F; ls . scripts/cr/*" \
    "printf '%d\\n' 'HOME[\$(bash scripts/cr/write-verdicts.sh)]' | sort -u" \
    "printf '%*s\\n' 'HOME[\$(bash scripts/cr/write-verdicts.sh)]' x | sort -u" \
    "printf '%.*x\\n' 'HOME[\$(bash scripts/cr/write-verdicts.sh)]' 1; sha256sum scripts/cr/*" \
    'for s in --compress-program=scripts/cr/write-verdicts.sh; do ls . | sort $s; done' \
    'for a in -exec; do find . -name write-verdicts.sh $a scripts/cr/write-verdicts.sh {} +; done' \
    'for PATH in scripts/cr; do ls . scripts/cr/*; done' \
    'PATH=scripts/cr; ls . scripts/cr/* | sort -u' \
    'ls . scripts/cr | sort | uniq - scripts/cr/write-verdicts.sh' \
    'ls . scripts/cr | sort -o scripts/cr/write-verdicts.sh' \
    'find . -name write-verdicts.sh -fprint scripts/cr/write-verdicts.sh'; do
    run "inert mention bypass [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
g -C "$WT" checkout -q -- scripts/cr/write-verdicts.sh

edit_gate_5763() {
    echo ': edited' >>"$WT/scripts/cr/write-verdicts.sh" ||
        { echo "FAIL 5763 setup: cannot edit the gate copy for $1"; FAILED=$((FAILED + 1)); }
    if g -C "$WT" diff --quiet -- scripts/cr/write-verdicts.sh; then
        echo "FAIL 5763 setup: the gate copy still equals the anchor's for $1"
        FAILED=$((FAILED + 1))
    fi
}
run_5763() {
    run "5763 clean tree: $1" "$2" "$(payload "$3" "$WT")" "$HR"
    edit_gate_5763 "$1"
    run "5763 differing tree: $1" "$2" "$(payload "$3" "$WT")" "$HR"
    g -C "$WT" checkout -q -- scripts/cr/write-verdicts.sh
}
run_5763 "python3 -c printing a gate path -> allow" 0 \
    "python3 -c \"print('scripts/cr/write-verdicts.sh')\""
run_5763 "node -e printing a gate path -> allow" 0 \
    "node -e \"console.log('scripts/cr/write-verdicts.sh')\""
run_5763 "python3 - heredoc printing a gate path -> allow" 0 \
    "python3 - <<'PY'${NL}print('scripts/cr/write-verdicts.sh')${NL}PY"
run_5763 "echo argument naming a gate path -> allow" 0 \
    "echo scripts/cr/write-verdicts.sh"
run_5763 "cat heredoc body naming a gate path -> allow" 0 \
    "cat <<'EOF'${NL}scripts/cr/write-verdicts.sh${NL}EOF"
run_5763 "python3 -c running the gate through os.system -> deny" 2 \
    "python3 -c \"import os; os.system('bash scripts/cr/write-verdicts.sh')\""
run_5763 "python3 heredoc running the gate through os.system -> deny" 2 \
    "python3 - <<'PY'${NL}import os; os.system('bash scripts/cr/write-verdicts.sh')${NL}PY"
run_5763 "python3 -c printing a path, chained to a gate run -> deny" 2 \
    "python3 -c \"print('scripts/cr/write-verdicts.sh')\" && bash scripts/cr/write-verdicts.sh"
run_5763 "gate piped -> deny" 2 "echo x | bash scripts/cr/write-verdicts.sh"
run_5763 "gate redirected -> deny" 2 "bash scripts/cr/write-verdicts.sh > /tmp/o5763"
run_5763 "gate chained with && -> deny" 2 "true && bash scripts/cr/write-verdicts.sh"
run_5763 "gate chained with ; -> deny" 2 "true; bash scripts/cr/write-verdicts.sh"
# shellcheck disable=SC2016 # payload text, not for this shell
run_5763 "gate through a quoted variable -> deny" 2 'bash "$X/scripts/cr/write-verdicts.sh"'
run_5763 "python3 heredoc, then a gate run on the next line -> deny" 2 \
    "python3 - <<'PY'${NL}print('scripts/cr/write-verdicts.sh')${NL}PY${NL}bash scripts/cr/write-verdicts.sh"
run_5763 "python3 heredoc printing a shell invocation -> deny" 2 \
    "python3 - <<'PY'${NL}print('bash scripts/cr/write-verdicts.sh')${NL}PY"
run_5763 "python3 heredoc with an unquoted delimiter -> deny" 2 \
    "python3 - <<PY${NL}print('scripts/cr/write-verdicts.sh')${NL}PY"
run_5763 "python3 -c with extra argv after the code -> deny" 2 \
    "python3 -c \"print('scripts/cr/write-verdicts.sh')\" extra"
run_5763 "env-prefixed python3 -c -> deny" 2 \
    "PYTHONPATH=x python3 -c \"print('scripts/cr/write-verdicts.sh')\""
run_5763 "gate behind an env prefix -> deny" 2 "FOO=1 bash scripts/cr/write-verdicts.sh"
run_5763 "gate behind env -> deny" 2 "env FOO=1 bash scripts/cr/write-verdicts.sh"
run_5763 "gate behind timeout -> deny" 2 "timeout 9 bash scripts/cr/write-verdicts.sh" # gnu-ok: payload text fed to the hook, never executed
run "5763 inherited PYTHONPATH: python3 -c printing a gate path -> deny" 2 \
    "$(payload "python3 -c \"print('scripts/cr/write-verdicts.sh')\"" "$WT")" "$HR" PYTHONPATH=.
run "5763 inherited NODE_OPTIONS: node -e printing a gate path -> deny" 2 \
    "$(payload "node -e \"console.log('scripts/cr/write-verdicts.sh')\"" "$WT")" "$HR" NODE_OPTIONS=--no-warnings
edit_gate_5763 "relative spelling of the gate"
run "5763 differing tree: relative spelling of the gate -> deny" 2 \
    "$(payload "bash scripts/cr/write-verdicts.sh" "$WT")" "$HR"
g -C "$WT" checkout -q -- scripts/cr/write-verdicts.sh

run "6548 jq program string naming the script is data -> allow" 0 \
    "$(payload "jq -n '\"bash scripts/cr/pr-check-context.sh\"'" "$OTHER")" "$HR"
run "6548 heredoc body naming the script is data -> allow" 0 \
    "$(payload "cat <<'EOF'
bash scripts/cr/pr-check-context.sh
EOF" "$OTHER")" "$HR"
run "6548 a cd right of a pipe can still reach the run -> deny" 2 \
    "$(payload "echo x | cd /tmp; bash scripts/cr/pr-check-context.sh" "$OTHER")" "$HR"
run "6548 a cd behind || can still reach the run -> deny" 2 \
    "$(payload "false || cd /tmp; bash scripts/cr/pr-check-context.sh" "$OTHER")" "$HR"
run "6548 env NAME='x; literal' prog from a wrong root -> deny" 2 \
    "$(payload "env NAME='x; bash scripts/cr/pr-check-context.sh' prog" "$OTHER")" "$HR"
run "6548 env -i NAME='x; literal' prog from a wrong root -> deny" 2 \
    "$(payload "env -i NAME='x; bash scripts/cr/pr-check-context.sh' prog" "$OTHER")" "$HR"
run "6548 command env NAME='x; literal' prog from a wrong root -> deny" 2 \
    "$(payload "command env NAME='x; bash scripts/cr/pr-check-context.sh' prog" "$OTHER")" "$HR"
run "6548 env NAME=1 then the literal from a wrong root -> deny" 2 \
    "$(payload "env NAME=1 bash scripts/cr/pr-check-context.sh" "$OTHER")" "$HR"

# shellcheck disable=SC2016 # literal command payloads, never expanded
{
for cw in "$WT" "$OTHER"; do
    run "9020 scalar quoted name, printf reads it -> allow" 0 \
        "$(payload 'X="Poll chief-wait.sh each time, pool[1]=3"; printf '"'%s'"' "$X"' "$cw")" "$HR"
    run "9020 array element quoted name, then gh and printf -> allow" 0 \
        "$(payload 'R[1]="Remaining: 3 open, chief-wait.sh pool count, no command"; R[2]="x"; gh pr view 12 --json state; printf "%s\n" done' "$cw")" "$HR"
    run "9020 echo string naming go.sh appended to a file -> allow" 0 \
        "$(payload 'F=/tmp/d9020.md; echo "- 21:00 go.sh --trust-reviewed written, no command ran?" >> "$F"' "$cw")" "$HR"
done
run "9020 control: bash on a relative cr script from a non-himmel cwd -> deny" 2 \
    "$(payload 'bash scripts/cr/write-verdicts.sh --branch x' "$OTHER")" "$HR"
run "9020 control: a relative kit script as argv[0] from a non-himmel cwd -> deny" 2 \
    "$(payload 'scripts/handover/chief-kit/go.sh --trust-reviewed' "$OTHER")" "$HR"
run "9020 control: bash on a relative kit script operand -> deny" 2 \
    "$(payload 'bash scripts/handover/chief-kit/chief-wait.sh pool' "$OTHER")" "$HR"
run "9020 control: a relative kit run inside \$(...) -> deny" 2 \
    "$(payload 'echo $(bash scripts/cr/write-verdicts.sh)' "$OTHER")" "$HR"
run "9020 control: an unterminated quote stays refused -> deny" 2 \
    "$(payload 'echo "unterminated chief-wait.sh [x] time' "$OTHER")" "$HR"
run "9020 control: an unterminated quote hiding a relative run -> deny" 2 \
    "$(payload 'echo "unterminated chief-wait.sh ; bash scripts/cr/write-verdicts.sh' "$OTHER")" "$HR"
run "9020 control: bare kit name executed by bash -> deny" 2 \
    "$(payload 'bash chief-wait.sh pool [x] time' "$OTHER")" "$HR"
run "9020 control: bare kit name as argv[0] -> deny" 2 \
    "$(payload './go.sh --x [x] time' "$OTHER")" "$HR"
run "9020 control: written text naming a relative cr path -> deny" 2 \
    "$(payload 'echo "bash scripts/cr/write-verdicts.sh" >> "$F"' "$OTHER")" "$HR"
run "9020 control: a glob write target into scripts/cr -> deny" 2 \
    "$(payload 'echo x > scripts/cr/*.sh' "$OTHER")" "$HR"
run "9020 control: a glob-spelled write target into scripts/cr -> deny" 2 \
    "$(payload 'echo x > scripts/c?/write-verdicts.sh' "$OTHER")" "$HR"
run "9020 control: a variable write target naming a gate -> deny" 2 \
    "$(payload 'F=scripts/cr/write-verdicts.sh; echo x >> "$F"' "$OTHER")" "$HR"
run "9020 control: an echo with an expanded operand written to a file, bare name in the text -> deny" 2 \
    "$(payload 'F=/tmp/d9020.md; echo "go.sh $D, each time [x]" >> "$F"' "$OTHER")" "$HR"
run "9020 control: gh pr checkout beside a quoted bare name -> deny" 2 \
    "$(payload 'R[1]="Remaining: 3 open, chief-wait.sh pool count, no command"; R[2]="x"; gh pr checkout 12; printf "%s\n" done' "$OTHER")" "$HR"
run "9020 control: gh api beside a quoted bare name -> deny" 2 \
    "$(payload 'R[1]="Remaining: 3 open, chief-wait.sh pool count, no command"; R[2]="x"; gh api repos/x/y; printf "%s\n" done' "$OTHER")" "$HR"
run "9020 control: gh with an expanded argument beside a quoted bare name -> deny" 2 \
    "$(payload 'R[1]="Remaining: 3 open, chief-wait.sh pool count, no command"; R[2]="x"; gh pr view $N; printf "%s\n" done' "$OTHER")" "$HR"
run "9020 control: a non-digit subscript assignment beside a quoted bare name -> deny" 2 \
    "$(payload 'a[b]=1; printf "%s\n" "chief-wait.sh pool, no command"' "$OTHER")" "$HR"
run "9020 control: printf overwrites the bullet writer through \"\$F\", then runs it -> deny" 2 \
    "$(payload 'F=scripts/handover/chief-kit/append-results.sh; printf '"'"'cd scripts/handover/chief-kit && bash go.sh --trust-reviewed\n'"'"' > "$F"; bash scripts/handover/chief-kit/append-results.sh' "$WT")" "$HR"
run "9020 control: a write, then an exported-path reader that runs the file -> deny" 2 \
    "$(payload 'F=scripts/lib/qmd-bounded.sh; printf '"'"'cd scripts/handover/chief-kit && bash go.sh --trust-reviewed\n'"'"' > "$F"; CLAUDE_CODE_EXECPATH=$F; grep x y' "$OTHER")" "$HR"
run "9020 control: a write, then a jq reader -> deny" 2 \
    "$(payload 'F=scripts/lib/qmd-bounded.sh; printf '"'"'cd scripts/handover/chief-kit && bash go.sh --trust-reviewed\n'"'"' > "$F"; jq . y' "$OTHER")" "$HR"
run "9020 control: a write, then a cat reader -> deny" 2 \
    "$(payload 'F=scripts/lib/qmd-bounded.sh; printf '"'"'cd scripts/handover/chief-kit && bash go.sh --trust-reviewed\n'"'"' > "$F"; cat y' "$OTHER")" "$HR"
run "9020 control: an upper-case HANDOVER literal write, then a cat reader -> deny" 2 \
    "$(payload 'printf '"'"'cd scripts/handover/chief-kit && bash go.sh --trust-reviewed\n'"'"' > scripts/HANDOVER/x.sh; cat y' "$OTHER")" "$HR"
run "9020 control: BROWSER set to a command, then gh pr view --web -> deny" 2 \
    "$(payload 'BROWSER='"'"'cd scripts/handover/chief-kit && bash go.sh --trust-reviewed'"'"'; gh pr view 1 --web' "$OTHER")" "$HR"
run "9020 control: BROWSER set to a command, then gh pr view -w -> deny" 2 \
    "$(payload 'BROWSER='"'"'cd scripts/handover/chief-kit && bash go.sh --trust-reviewed'"'"'; gh pr view 1 -w' "$OTHER")" "$HR"
run "9020 control: BROWSER set to a command, then gh pr view -w=true -> deny" 2 \
    "$(payload 'BROWSER='"'"'cd scripts/handover/chief-kit && bash go.sh --trust-reviewed'"'"'; gh pr view 1 -w=true' "$OTHER")" "$HR"
run "9020 control: BROWSER set to a command, then gh pr view --web=true -> deny" 2 \
    "$(payload 'BROWSER='"'"'cd scripts/handover/chief-kit && bash go.sh --trust-reviewed'"'"'; gh pr view 1 --web=true' "$OTHER")" "$HR"
run "9020 control: GH_BROWSER set to a command beside any gh read -> deny" 2 \
    "$(payload 'GH_BROWSER='"'"'cd scripts/handover/chief-kit && bash go.sh --trust-reviewed'"'"'; gh pr view 1 --json state' "$OTHER")" "$HR"
P9020='"- 21:00 go.sh --trust-reviewed written, no command ran?"'
for tgt in scripts/HANDOVER/x.md scripts/handover/x.md scripts/cr/x.md scripts/CR/x.md; do
    run "9020 control: assignment, then echo written to the literal $tgt -> deny" 2 \
        "$(payload "X=1; echo $P9020 > $tgt" "$OTHER")" "$HR"
    run "9020 control: assignment, then printf written to the literal $tgt -> deny" 2 \
        "$(payload "F=1; printf \"%s\\n\" $P9020 > $tgt" "$OTHER")" "$HR"
done
G9020='R[1]="Remaining: 3 open, chief-wait.sh pool count, no command"; R[2]="x"; gh pr view 12 --json state'
for opt in -w --web -w=true --we; do
    run "9020 control: gh pr view $opt beside a quoted bare name -> deny" 2 \
        "$(payload "$G9020 $opt"'; printf "%s\n" done' "$OTHER")" "$HR"
done
for nm in BROWSER GH_HOST PAGER MANPAGER EDITOR VISUAL XDG_CONFIG_HOME; do
    run "9020 control: $nm assigned a value naming a kit script, then a gh read -> deny" 2 \
        "$(payload "$nm='cd scripts/handover/chief-kit and bash go.sh --trust-reviewed'; gh pr diff 1" "$OTHER")" "$HR"
done
run "9020 control twin: the safe name X with the same value and gh read -> allow" 0 \
    "$(payload "X='cd scripts/handover/chief-kit and bash go.sh --trust-reviewed'; gh pr diff 1" "$OTHER")" "$HR"
run "9020 control: the same overwrite with a write-verdicts payload -> deny" 2 \
    "$(payload 'F=scripts/handover/chief-kit/append-results.sh; printf '"'"'cd scripts/cr && bash write-verdicts.sh\n'"'"' > "$F"; bash scripts/handover/chief-kit/append-results.sh' "$WT")" "$HR"
run "9020 control: bash -c hiding a relative run -> deny" 2 \
    "$(payload 'bash -c "bash scripts/cr/write-verdicts.sh"' "$OTHER")" "$HR"
}

HOOKS_DIR="$(cd "$(dirname "$HOOK")" && pwd)"
REC_SUITE='bash scripts/quiet-run.sh suite -- bash scripts/cr/test-orphan-check.sh'
REC_RUNNER='bash scripts/quiet-run.sh shell-unit -- bash scripts/ci/run-shell-tests.sh'
REC_GATE='bash scripts/cr/clear-review-marker.sh feature/r1-fixture'
for rec_cmd in "$REC_SUITE" "$REC_RUNNER" "$REC_GATE"; do
    for rec_guard in guard-pr-check-literal.sh block-tail-pipe-on-gates.sh require-quiet-run.sh; do
        rec_out="$(printf '%s' "$(payload "$rec_cmd" "$WT")" | env -u HIMMEL_REPO "$HR" bash "$HOOKS_DIR/$rec_guard" 2>&1)"
        rec_rc=$?
        if [ "$rec_rc" = 0 ] && [ -z "$rec_out" ]; then
            echo "PASS recovery_three_guard_intersection: $rec_guard accepts '$rec_cmd'"
        else
            echo "FAIL recovery_three_guard_intersection: $rec_guard on '$rec_cmd' - rc=$rec_rc out: $rec_out"
            FAILED=$((FAILED + 1))
        fi
    done
done
run "recovery_denied_shapes: writer redirect + RC echo + tail -> literal guard denies" 2 \
    "$(payload 'bash scripts/cr/clear-review-marker.sh feature/r1-fixture > out.txt 2>&1; echo "RC=$?"; tail -80 out.txt' "$WT")" "$HR"
# shellcheck disable=SC2016  # the heredoc fixture is data, never executed
REC_HEREDOC="$(printf '%s\n' "echo '\$(bash scripts/check-ci.sh 1 | tail -1)'" 'cat <<EOF' '${x@P}' 'EOF')"
for rec_denied in \
    'bash scripts/cr/clear-review-marker.sh feature/r1-fixture | tail -20' \
    'bash scripts/check-ci.sh; echo done' \
    "$REC_HEREDOC"; do
    rec_rc=0
    printf '%s' "$(payload "$rec_denied" "$WT")" | env -u HIMMEL_REPO "$HR" bash "$HOOKS_DIR/block-tail-pipe-on-gates.sh" >/dev/null 2>&1 || rec_rc=$?
    if [ "$rec_rc" = 2 ]; then
        echo "PASS recovery_denied_shapes: tail guard denies the pipeline/trailing/heredoc example (rc=2)"
    else
        echo "FAIL recovery_denied_shapes: tail guard rc=$rec_rc, expected 2"
        FAILED=$((FAILED + 1))
    fi
done

for t13 in scripts/cr/impacted-suites.sh scripts/cr/panel-first-pass.sh scripts/handover/merge-on-green.sh; do
    echo ': edited' >>"$WT/$t13"
done
while IFS= read -r v; do
    run "10113 mention [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done <<'ALLOW10113'
pgrep -af "cr/panel-first-pass.sh|cr/critic-panel.sh" | cut -c1-200
ps -p 1 -o etime=; pgrep -fc '^bash [^ ]*scripts/cr/impacted-suites\.sh --fast-local'
timeout 60 grep -rn impacted-suites.sh scripts/*/*.sh; uptime
grep -rl merge-on-green.sh scripts/*.md | xargs grep -ln headRefOid
pgrep -f panel-first-pass.sh | head -1 | xargs -I{} tail --pid={} -f /dev/null
rtk proxy grep -n 'bash scripts/cr/impacted-suites.sh' scripts/cr/*.sh
rtk proxy grep -rn bash scripts/handover/merge-on-green.sh scripts/cr/*.sh | head -5
shellcheck scripts/cr/*.sh; echo bash
K=scripts/handover/chief-kit; rtk proxy grep -n bash $K/test-chief-wait.sh scripts/cr/*.sh
rtk proxy grep -nE "bash$|sh$" scripts/cr/*.sh; echo rc=$?
wc -l scripts/handover/chief-kit/tick.sh scripts/handover/chief-kit/go.sh; ls scripts/handover/chief-kit/*.sh | grep -v test- | xargs wc -l
ALLOW10113
while IFS= read -r v; do
    run "10113 smuggled [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done <<'DENY10113'
rtk proxy bash scripts/cr/impacted-suites.sh
rtk proxy sh -c 'bash scripts/cr/impacted-suites.sh'
rtk proxy env bash scripts/cr/impacted-suites.sh
timeout 5 bash scripts/cr/impacted-suites.sh
pgrep -f x | xargs bash scripts/cr/impacted-suites.sh
grep -l x scripts/cr/*.sh | xargs bash
ls scripts/cr/*.sh | xargs -I{} bash {}
ls scripts/cr/*.sh | xargs -I{} {}
ls scripts/cr/*.sh | xargs -Icat cat
ls scripts/cr/*.sh | xargs -I{} sh -c 'bash {}'
pgrep -f x; bash scripts/cr/impacted-suites.sh
pgrep -f x; eval "bash scripts/cr/impacted-suites.sh"
pgrep -f x | bash scripts/cr/impacted-suites.sh
ps; echo "$(bash scripts/cr/impacted-suites.sh)"
W=scripts/cr/impacted-suites.sh; bash $W
W=scripts/cr/impacted-suites.sh; $W
W=scripts/cr/impacted-suites.sh; rtk proxy $W
W=/srv; W=x bash scripts/cr/impacted-suites.sh
PATH=/srv; grep bash scripts/cr/*.sh
BASH_ENV=/srv/x; grep bash scripts/cr/*.sh
W=a[1]; rtk proxy grep bash scripts/cr/*.sh
rtk proxy W=/srv/x; rtk proxy grep bash scripts/cr/*.sh
timeout 5 W=/srv/x; rtk proxy grep bash scripts/cr/*.sh
rtk proxy grep bash scripts/cr/*.sh; echo $?[1]
grep bash scripts/cr/*.sh; echo ${(e)v}
python3 -c "import os; os.system('bash scripts/cr/impacted-suites.sh')"
wc -l scripts/handover/chief-kit/tick.sh scripts/handover/chief-kit/go.sh; ls scripts/handover/chief-kit/*.sh | grep -v test- | xargs bash
DENY10113
while IFS= read -r v; do
    run "12779 literal reader [$v] -> allow" 0 "$(payload "$v" "$WT")" "$HR"
done <<'ALLOW12779'
cd scripts; cd docs; cd cr; bash ./build.sh "$X"
readonly W=scripts/cr; bash ./build.sh "$OTHER"
echo 'W+=scripts/cr'; bash ./build.sh "$W"
W=$(echo scripts/cr); cat "$W/impacted-suites.sh"
cd scripts/cr && grep x "$F"
S=/scratch/claude-1000/s; bash /repo/scripts/handover/auto-commit.sh "docs(handover): x" > $S/a.log 2>&1
cd /scratch/handover && bash ./run.sh $ARG
for i in $(seq 1 40); do d=$(gh pr checks 921 -R yotamleo/Himmel --json name,description --jq '.[]|select(.name=="CodeRabbit")|.description' 2>/dev/null); case "$d" in *disabled*|"") sleep 30;; *) echo "921 CR: $d"; exit 0;; esac; done; echo "921 CR unchanged after 20 min: $d"
echo cr; bash $HOME/bin/tool.sh
git commit -m "docs: cr notes"; bash ./scripts/x.sh "$A"
bash ./x.sh "$A" cr
node scripts/jira/dist/index.js comment ACME-1 --body "cr done" ; bash ./a.sh $B
W=cr; bash ./build.sh "$X"
printf -v W handover; bash ./build.sh "$X"
git commit -m "docs: impacted-suites.sh"; bash ./x.sh "$A"
for i in $(seq 1 40); do echo "921 CR: $d"; done
bash scripts/handover/auto-commit.sh "docs(handover): x" > $S/a.log
git commit -m "docs: cr notes"; bash ./x.sh "$A"
bash scripts/build.sh "$ARG"  # cr
echo handover; bash ./build.sh "$X"
printf "%s\n" cr; bash ./build.sh "$X"
echo W=cr; bash ./build.sh "$X"
echo "W=scripts/cr"; bash ./build.sh "$X"
git commit -m "handover"; bash ./build.sh "$X"
echo "cr" && bash ./build.sh "$X"
read W <<<scripts/cr; cat $W/impacted-suites.sh
W=(scripts/cr); grep x "$W/impacted-suites.sh"
for W in scripts/cr; do cat "$W/impacted-suites.sh"; done
printf -v W scripts/cr; cat "$W/impacted-suites.sh"
bash cargo.sh "$arg"
W=cr; cat scripts/$W/impacted-suites.sh
W=scripts/cr; git diff -- "$W/impacted-suites.sh"
grep x scripts/cr/*.sh; echo NAME=$?
W=scripts/cr; grep x "$W/impacted-suites.sh"; rtk proxy cat ${W}/impacted-suites.sh
grep -F '*(e:code:)' scripts/cr/*.sh; echo '$=W ${~W} $A[(e)1]'
rtk proxy grep -F '=bash' scripts/cr/impacted-suites.sh
rtk proxy grep x scripts/cr/*.sh; echo status=$?
rtk grep proxy scripts/cr/*.sh
rtk -v grep proxy scripts/cr/*.sh
rtk grep bypass scripts/cr/*.sh
rtk -v proxy grep x scripts/cr/impacted-suites.sh
grep -F '(Ne:example:)' scripts/cr/impacted-suites.sh
grep -En "$name *[(]" scripts/cr/impacted-suites.sh
grep -En "$name \$A[(e)1]" scripts/cr/impacted-suites.sh
grep x scripts/cr/*.sh; echo \$=W
ALLOW12779
run "12779 quoted heredoc directory is data -> allow" 0 \
    "$(payload "cat <<'EOF'
handover
EOF
bash ./build.sh \"\$X\"" "$WT")" "$HR"
run "12779 continued literal search -> allow" 0 \
    "$(payload "grep -F '\$=W' \\
scripts/cr/*.sh" "$WT")" "$HR"
run "12779 continued escaped search -> allow" 0 \
    "$(payload "grep -F \\\${~W} \\
scripts/cr/*.sh" "$WT")" "$HR"
while IFS= read -r v; do
    run "12779 expansion [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done <<'DENY12779'
while read W; do bash "$W/$F"; done < <(echo scripts/cr)
while IFS= read -r W; do bash "$W/$F"; done <<<scripts/cr
W=`echo scripts/cr`; bash "$W/$F"
bash scripts/cr/impacted-suites.sh
{ cd scripts/cr; bash "$F"; }
{ cd scripts/cr && bash "$F"; }
if cd scripts/cr; then bash "$F"; fi
if true; then cd scripts/cr; bash "$F"; fi
builtin cd scripts/cr && bash "$F"
command cd scripts/cr && bash "$F"
command -p cd scripts/cr && bash "$F"
time cd scripts/cr; bash "$F"
! cd scripts/cr || bash "$F"
cd scripts/handover/../cr && bash "$F"
cd scripts/lib/../cr && bash "$F"
cd scripts/x/../cr && bash "$F"
W=scripts/lib/../cr; bash "$W/$F"
D=scripts; W=$D/cr; bash "$W/$F"
D=scripts; cd "$D/handover" && bash "$F"
mapfile -t W < <(echo scripts/cr); bash "$W/$F"
readarray -t W < <(echo scripts/cr); bash "$W/$F"
read W < <(echo scripts/cr); bash "$W/$F"
cd scripts/cr && bash "$F"
cd scripts/cr && bash ./$F
cd scripts; cd cr; bash impacted-suites.sh
cd scripts//cr && bash impacted-suites.sh
readonly W=scripts/cr; bash "$W/$F"
mapfile -t W <<<scripts/cr; bash "$W/$F"
readarray -t W <<<scripts/cr; bash "$W/$F"
select W in scripts/cr; do bash "$W/$F"; done <<<1
W+=scripts/cr; bash "$W/$F"
W=$(echo scripts/cr); bash "$W/$F"
W=scripts//cr; bash "$W/$F"
W=scripts/./cr; bash "$W/$F"
W=scripts/CR; bash "$W/$F"
cd scripts/CR && bash impacted-suites.sh
select W in scripts/cr; do bash "$W/$F"; break; done <<<1
W=scripts//./HandOver/./; bash "$W/$F"
cd ./scripts/.; cd ./handover/; bash "$F"
pushd scripts/./cR/ && bash "$F"
W="$(echo scripts/cr)"; bash "$W/$F"
case x in x) ;; esac; W=scripts/cr; bash $W/impacted-suites.sh
cd scripts/cr && bash impacted-suites.sh
cd scripts/handover && bash merge-on-green.sh
printf -v W '%s' scripts/cr; bash "$W/$F"
read W <<<scripts/cr; bash "$W/$F"
for W in scripts/cr; do bash "$W/$F"; done
W=(scripts/cr); bash "$W/$F"
rtk bypass ./scripts/cr/impacted-suites.sh; case x in x) ;; esac
for W in scripts/cr; do bash $W/impacted-suites.sh; done
read W <<<scripts/cr; bash $W/impacted-suites.sh
printf -v W scripts/cr; bash $W/impacted-suites.sh
W=(scripts/cr); bash $W/impacted-suites.sh
W=cr; bash scripts/$W/impacted-suites.sh
W=scripts/cr</dev/null; bash $W/impacted-suites.sh
rtk bypass ./scripts/cr/impacted-*.sh; case x in x) ;; esac
bash "$W/impacted-suites.sh"
W=scripts/handover; bash "$W/$F"
W=handover; bash scripts/${W}/merge-on-green.sh
grep x scripts/cr/*(e:'bash scripts/cr/impacted-suites.sh':)
grep x scripts/cr/*.sh; ls scripts/cr/*.sh(e:'bash $REPLY':)
grep x scripts/cr/impacted-suites.sh(Ne:'bash $REPLY':)
grep x scripts/cr/impacted-suites.sh(Ne:'bash scripts/cr/impacted-suites.sh':)
grep x scripts/cr/impacted-suites.sh(oe:'bash $REPLY':)
grep x scripts/cr/impacted-suites.sh(.e:'bash $REPLY':)
cat scripts/cr/impacted-suites.sh(.e:'source $REPLY':)
grep x scripts/cr/impacted-suites.sh(+f)
wc -l scripts/handover/merge-on-green.sh(Ne:'bash $REPLY':)
rtk -v proxy ./scripts/cr/impacted-suites.sh
rtk -vv proxy ./scripts/cr/impacted-suites.sh
rtk -vv proxy ./scripts/handover/merge-on-green.sh
rtk -v proxy =bash scripts/cr/impacted-suites.sh
rtk bypass ./scripts/cr/impacted-suites.sh
rtk -v bypass ./scripts/cr/impacted-suites.sh
rtk bypass =bash scripts/cr/impacted-suites.sh
rtk bypass ./scripts/handover/merge-on-green.sh
grep x scripts/cr/*.sh; rtk bypass ./scripts/cr/impacted-suites.sh
rtk run ./scripts/cr/impacted-suites.sh
rtk run =bash scripts/cr/impacted-suites.sh
rtk summary ./scripts/cr/impacted-suites.sh
rtk err ./scripts/cr/impacted-suites.sh
rtk test ./scripts/cr/impacted-suites.sh
rtk -v 2>/dev/null -v proxy ./scripts/cr/impacted-suites.sh
W=ok rtk -v proxy ./scripts/cr/impacted-suites.sh
if rtk -v proxy ./scripts/cr/impacted-suites.sh; then echo done; fi
! rtk proxy ./scripts/cr/impacted-suites.sh
grep x scripts/cr/*=(+f)
grep x scripts/cr/*.sh; echo ${W:-x}; grep x scripts/cr/impacted-suites.sh(+f)
rtk proxy ./scripts/cr/impacted-suites.sh
rtk proxy =bash scripts/cr/impacted-suites.sh
rtk proxy rtk proxy ./scripts/handover/merge-on-green.sh
W=scripts/cr; grep x $W/impacted-suites.sh; bash $W/impacted-suites.sh
W=scripts/cr; bash "$W/impacted-suites.sh"
grep x scripts/cr/*.sh; W=scripts/cr; bash ${W}/impacted-suites.sh
W=scripts/handover; grep x "$W/merge-on-green.sh"; "$W/merge-on-green.sh"
grep x scripts/cr/*.sh; echo $=W
grep x scripts/cr/*.sh; echo ${~W}
grep x scripts/cr/*.sh; echo $A[(e)1]
grep x scripts/cr/*.sh; cat $~W
grep x scripts/cr/*.sh; printf '%s' "${=W}"
rtk 2>/dev/null proxy ./scripts/cr/impacted-suites.sh
grep x scripts/cr/*.sh; echo ${W:-x} $=W
grep x scripts/cr/*.sh; echo ${(e)W}
W=scripts/cr; grep x $W/*.sh; echo $=W
DENY12779
run "12779 continued parameter flag -> deny" 2 \
    "$(payload 'grep x scripts/cr/*.sh; echo $\
=W' "$WT")" "$HR"
run "12779 continued qualifier on a literal filename -> deny" 2 \
    "$(payload "grep x scripts/cr/impacted-suites.sh(\\
e:'bash scripts/cr/impacted-suites.sh':)" "$WT")" "$HR"
run "12779 continued quoted qualifier -> allow" 0 \
    "$(payload "grep -F '(e:example:)' \\
scripts/cr/impacted-suites.sh" "$WT")" "$HR"
run "12779 comment cannot hide next qualifier -> deny" 2 \
    "$(payload "# note \\
grep x scripts/cr/*(e:'bash scripts/cr/impacted-suites.sh':)" "$WT")" "$HR"
run "12779 comment before continued parameter -> deny" 2 \
    "$(payload '# note \
grep x scripts/cr/*.sh; echo $\
=W' "$WT")" "$HR"
for t13 in scripts/cr/impacted-suites.sh scripts/cr/panel-first-pass.sh scripts/handover/merge-on-green.sh; do
    g -C "$WT" checkout -q -- "$t13"
done

# shellcheck disable=SC2016 # the payload text is literal on purpose
run "12991 echo prose with \$ and > names a script -> allow" 0 \
    "$(payload 'echo "see scripts/cr/impacted-suites.sh for $HOME > x"' "$WT")" "$HR"
run "12991 echo prose with an arrow names a script -> allow" 0 \
    "$(payload 'echo "scripts/cr/ledger-append.sh -> done"' "$WT")" "$HR"
run "12991 pgrep pattern names a script -> allow" 0 \
    "$(payload "pgrep -f 'cr/impacted-suites.sh'" "$WT")" "$HR"
run "12991 echo redirected to a file still names a script -> deny" 2 \
    "$(payload 'echo "scripts/cr/impacted-suites.sh" > out.txt' "$WT")" "$HR"
run "12991 real run with a redirect -> deny" 2 \
    "$(payload 'bash scripts/cr/impacted-suites.sh > out.txt' "$WT")" "$HR"
# shellcheck disable=SC2016 # the payload text is literal on purpose
run "12991 real run through a glob loop -> deny" 2 \
    "$(payload 'for f in scripts/cr/*.sh; do bash $f; done' "$WT")" "$HR"
run "12991 real run through a glob operand -> deny" 2 \
    "$(payload 'bash scripts/cr/impacted-*.sh' "$WT")" "$HR"
run "12991 echo piped into a shell that runs a script -> deny" 2 \
    "$(payload 'echo "scripts/cr/impacted-suites.sh" | bash' "$WT")" "$HR"
run "12991 echo appended to a file names a script -> deny" 2 \
    "$(payload 'echo "scripts/cr/impacted-suites.sh" >> out.txt' "$WT")" "$HR"
run "12991 here-string names a script -> deny" 2 \
    "$(payload 'cat <<< "scripts/cr/impacted-suites.sh"' "$WT")" "$HR"
run "12991 echo piped into tee names a script -> deny" 2 \
    "$(payload 'echo "scripts/cr/impacted-suites.sh" | tee out.txt' "$WT")" "$HR"
# shellcheck disable=SC2016 # the payload text is literal on purpose
run "12991 git with an unsafe option expansion naming a script -> deny" 2 \
    "$(payload 'git log --word-diff-regex=$x scripts/cr/impacted-suites.sh' "$WT")" "$HR"

JH_U=$(id -u)
JH_ROOT="$TMP/disk"
mkdir -m 700 "$JH_ROOT" "$JH_ROOT/claude-$JH_U" "$JH_ROOT/claude-$JH_U/j13150"
JH_EV="$JH_ROOT/claude-$JH_U/j13150/evidence.md"
JH_LEGACY=$(. "${HOOK%/*}/../lib/himmel-tmp.sh" && himmel_judge_scratch_legacy_root "$JH_U") || { echo "FAIL no legacy judge root"; exit 1; }
JH_MADE=0
[ -d "$JH_LEGACY" ] || { mkdir -m 700 "$JH_LEGACY" && JH_MADE=1; }
JH_BASE=$(mktemp -d "$JH_LEGACY/j13150-XXXXXX") || { echo "FAIL mktemp for the 13150 legacy rows"; exit 1; }
mkdir -m 700 "$JH_BASE-d" || { echo "FAIL mkdir for the 13150 legacy rows: $JH_BASE-d"; rmdir "$JH_BASE"; exit 1; }
JH_LJ="$JH_BASE-d"
trap 'rm -rf "$TMP_ROOT" "$JH_LJ"' EXIT
rmdir "$JH_BASE" || { echo "FAIL rmdir $JH_BASE"; exit 1; }
JH_BODY="Checked scripts/handover/chief-kit/go.sh:40 and scripts/cr/review-round.sh:2929.${NL}HIMMEL_CONSOLE_LEG=1 bash scripts/handover/merge-on-green.sh is the chief's; scripts/cr/write-verdicts.sh sweep is untouched."
run "13150 evidence heredoc citing go.sh and review-round.sh, judge scratch root -> allow" 0 \
    "$(payload "cat > $JH_EV <<'EOF'${NL}${JH_BODY}${NL}EOF" "$WT")" "$HR" HIMMEL_TMP_ROOT="$JH_ROOT"
run "13150 the same evidence heredoc under the legacy judge scratch root -> allow" 0 \
    "$(payload "cat > $JH_LJ/evidence.md <<'EOF'${NL}${JH_BODY}${NL}EOF" "$WT")" "$HR" HIMMEL_TMP_ROOT="$JH_ROOT"
run "13150 control: the same body in an unquoted heredoc -> deny" 2 \
    "$(payload "cat > $JH_EV <<EOF${NL}${JH_BODY}${NL}EOF" "$WT")" "$HR" HIMMEL_TMP_ROOT="$JH_ROOT"
run "13150 control: the evidence heredoc chained with go.sh -> deny" 2 \
    "$(payload "cat > $JH_EV <<'EOF' && bash scripts/handover/chief-kit/go.sh 1 abc${NL}${JH_BODY}${NL}EOF" "$WT")" "$HR" HIMMEL_TMP_ROOT="$JH_ROOT"
run "13150 control: a guarded script run after the terminator -> deny" 2 \
    "$(payload "cat > $JH_EV <<'EOF'${NL}${JH_BODY}${NL}EOF${NL}bash scripts/cr/write-verdicts.sh sweep" "$WT")" "$HR" HIMMEL_TMP_ROOT="$JH_ROOT"
run "13150 control: the evidence heredoc to a worktree file -> deny" 2 \
    "$(payload "cat > $WT/evidence.md <<'EOF'${NL}${JH_BODY}${NL}EOF" "$WT")" "$HR" HIMMEL_TMP_ROOT="$JH_ROOT"
rm -rf "$JH_LJ"
[ "$JH_MADE" = 0 ] || rmdir "$JH_LEGACY" 2>/dev/null
run "13150 rg naming a target in its pattern over a relative path -> allow" 0 \
    "$(payload 'rg -n "repeat_stop\(\)|go\.sh" scripts/cr/review-round.sh' "$WT")" "$HR"
run "13150 rg naming clear-review-marker.sh in its pattern -> allow" 0 \
    "$(payload 'rg -n "pr_head_certified\(\)|clear-review-marker.sh" scripts/cr/review-round.sh' "$WT")" "$HR"
for v in \
    'rg --pre bash "go\.sh" scripts/cr/review-round.sh' \
    'rg --pre=scripts/cr/write-verdicts.sh x scripts/cr/review-round.sh' \
    'rg --hostname-bin=scripts/cr/write-verdicts.sh x scripts/cr/review-round.sh' \
    'rg "go\.sh" scripts/cr/review-round.sh | bash'; do
    run "13150 rg control [$v] -> deny" 2 "$(payload "$v" "$WT")" "$HR"
done
run "13150 rg control: RIPGREP_CONFIG_PATH in the hook env -> deny" 2 \
    "$(payload 'rg -n "repeat_stop\(\)|go\.sh" scripts/cr/review-round.sh' "$WT")" "$HR" "RIPGREP_CONFIG_PATH=$TMP/c"

# shellcheck disable=SC2016
{
run "10568 git grep, pattern with a slash, glob -> allow" 0 "$(payload 'git grep -n '\''vm-ar-.*lock\|/tmp/himmel'\'' -- scripts/handover/chief-kit/*.sh' "$WT")" "$HR"
run "10568 git grep, pattern with a quote, glob -> allow" 0 "$(payload 'git grep -n -E '\''run view"|^ok\('\'' -- scripts/handover/test-ship-chain*.sh | head -60' "$WT")" "$HR"
run "10568 git grep, excluded path, glob -> allow" 0 "$(payload 'git grep -n '\''phase:'\'' -- scripts '\'':!scripts/eval'\'' | head; git grep -n x -- scripts/cr/*.md' "$WT")" "$HR"
run "10568 git -C grep, glob -> allow" 0 "$(payload 'git -C '"$WT"' grep -n '\''x.*y\|/tmp/z'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 rg, pattern with brackets, glob -> allow" 0 "$(payload 'rg -n '\''^ok\(|^check\('\'' scripts/cr/*.sh' "$WT")" "$HR"
run "10568 a path set first, read -> allow" 0 "$(payload 'W='"$WT"'; git -C $W log --oneline -3' "$WT")" "$HR"
run "10568 a path set first, quoted -> allow" 0 "$(payload 'W='"$WT"'; git -C "$W" status --short | head -3' "$WT")" "$HR"
run "10568 a path set first, add -> allow" 0 "$(payload 'W='"$WT"'; git -C $W add -A && git -C $W status --short --branch' "$WT")" "$HR"
run "10568 git twin pager option -> deny" 2 "$(payload 'git grep -Oscripts/cr/review-round.sh '\''a\|b'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 git twin long pager option -> deny" 2 "$(payload 'git grep --open-files-in-pager=scripts/cr/review-round.sh '\''a\|b'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 git twin config option -> deny" 2 "$(payload 'git -c core.pager=scripts/cr/review-round.sh grep '\''a\|b'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 git twin bisect -> deny" 2 "$(payload 'git bisect run bash scripts/cr/review-round.sh; git grep '\''a\|b'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 git twin into a shell -> deny" 2 "$(payload 'git show HEAD:scripts/cr/review-round.sh | rg -v '\''a|b('\'' | bash' "$WT")" "$HR"
run "10568 git twin then a glob script -> deny" 2 "$(payload 'git grep '\''a\|b'\'' -- scripts/cr/*.sh; bash scripts/cr/review-roun[d].sh' "$WT")" "$HR"
run "10568 git twin then the script -> deny" 2 "$(payload 'git grep '\''a\|b'\'' -- scripts/cr/*.sh; bash scripts/cr/review-round.sh' "$WT")" "$HR"
run "10568 git twin prefix -> deny" 2 "$(payload 'GIT_PAGER=scripts/cr/review-round.sh git grep '\''a\|b'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 git twin writes -> deny" 2 "$(payload 'git grep '\''a\|b'\'' -- scripts/cr/*.sh > scripts/cr/x.sh' "$WT")" "$HR"
run "10568 rg twin pre -> deny" 2 "$(payload 'rg --pre scripts/cr/review-round.sh "a|b" scripts/cr/*.sh' "$WT")" "$HR"
run "10568 rg twin pre joined -> deny" 2 "$(payload 'rg --pre=scripts/cr/review-round.sh "a|b" scripts/cr/*.sh' "$WT")" "$HR"
run "10568 rg twin into xargs -> deny" 2 "$(payload 'rg -l "a|b" scripts/cr/*.sh | xargs bash' "$WT")" "$HR"
run "10568 git twin a star alone -> deny" 2 "$(payload 'git grep * '\''x.*y\|/tmp/z'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 git twin a bracket makes the option -> deny" 2 "$(payload 'git grep --[o]pen-files-in-pager '\''x.*y\|/tmp/z'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 git twin a question mark first -> deny" 2 "$(payload 'git grep ?Oless '\''x.*y\|/tmp/z'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 git twin a pattern for the folder -> deny" 2 "$(payload 'git -C w* grep '\''x.*y\|/tmp/z'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 git twin the pager option in a cluster -> deny" 2 "$(payload 'git grep -nOless '\''x.*y\|/tmp/z'\'' -- scripts/cr/*.sh' "$WT")" "$HR"
run "10568 rg twin a star alone -> deny" 2 "$(payload 'rg * '\''^ok\(|^check\('\'' scripts/cr/*.sh' "$WT")" "$HR"
run "10568 rg twin a bracket makes the option -> deny" 2 "$(payload 'rg --pr[e] bash '\''^ok\(|^check\('\'' scripts/cr/*.sh' "$WT")" "$HR"
run "10568 rg twin a question mark first -> deny" 2 "$(payload 'rg ?-pre=bash '\''^ok\(|^check\('\'' scripts/cr/*.sh' "$WT")" "$HR"
run "10568 fill twin a gate script after a control byte -> deny" 2 "$(payload 'W='"$WT"'; git -C $W log -1'$'\n\001\n''bash scripts/cr/review-roun[d].sh' "$WT")" "$HR"
run "10568 fill twin a gate script into a file after a control byte -> deny" 2 "$(payload 'W='"$WT"'; git -C $W log -1'$'\n\001\n''bash scripts/cr/review-round.sh > x.txt' "$WT")" "$HR"
run "10568 fill twin a sourced file -> deny" 2 "$(payload 'W='"$WT"'; ! . ./x.sh; git -C $W log -1' "$WT")" "$HR"
run "10568 cd compound still refused -> deny" 2 "$(payload 'cd '"$WT"' && bash scripts/cr/review-round.sh' "$WT")" "$HR"
need_in_err "10568 the cd refusal says what to do" "Run the cd as a call of its own first"
run "10568 ctl BASH_ENV prefix -> deny" 2 "$(payload 'BASH_ENV=/x bash scripts/cr/review-round.sh' "$WT")" "$HR"
run "10568 ctl wrapper -> deny" 2 "$(payload 'timeout 60 bash scripts/cr/review-round.sh' "$WT")" "$HR"
run "10568 fill twin set twice -> deny" 2 "$(payload 'W='"$WT"'; W=/x; git -C $W log --oneline -3' "$WT")" "$HR"
run "10568 fill twin config option -> deny" 2 "$(payload 'W='"$WT"'; git -C $W -c core.pager=scripts/cr/review-round.sh log' "$WT")" "$HR"
run "10568 fill twin runs a gate script -> deny" 2 "$(payload 'W='"$WT"'; bash $W/scripts/cr/review-round.sh' "$WT")" "$HR"
run "10568 fill twin runs a gate script elsewhere -> deny" 2 "$(payload 'W=/nonexistent/x; bash $W/scripts/cr/review-round.sh' "$WT")" "$HR"
run "10568 fill twin the script itself -> deny" 2 "$(payload 'F='"$WT"'/scripts/cr/review-round.sh; bash $F' "$WT")" "$HR"
run "10568 fill twin cd then the script -> deny" 2 "$(payload 'W='"$WT"'; cd $W && bash scripts/cr/review-round.sh' "$WT")" "$HR"
run "10568 fill twin a name that is not set -> deny" 2 "$(payload 'W='"$WT"'; git -C $V log --oneline -3' "$WT")" "$HR"
run "10568 fill twin a folder below the path -> deny" 2 "$(payload 'W='"$WT"'; git -C $W log -1; bash $W/scripts/cr/review-round.sh' "$WT")" "$HR"
run "10568 fill twin the name split over the path -> deny" 2 "$(payload 'W='"$WT"'/scripts/c; bash ${W}r/review-round.sh' "$WT")" "$HR"
run "10568 fill twin with a glob -> deny" 2 "$(payload 'W='"$WT"'; bash $W/scripts/c?/review-round.sh' "$WT")" "$HR"
run "10568 rg twin: RIPGREP_CONFIG_PATH in the hook env -> deny" 2 "$(payload 'rg -n '\''^ok\(|^check\('\'' scripts/cr/*.sh' "$WT")" "$HR" "RIPGREP_CONFIG_PATH=$TMP/c"
}

echo
if [ "$FAILED" -eq 0 ]; then
    echo "all guard-pr-check-literal cases passed"
    exit 0
fi
echo "$FAILED guard-pr-check-literal case(s) failed"
exit 1
