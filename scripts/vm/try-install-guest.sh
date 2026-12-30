#!/usr/bin/env bash
# try-install-guest.sh - guest half of try-install.sh: installs the himmel tree in the current folder for real, the cases side by side, each in its own HOME, no sign-in.
# Usage: try-install-guest.sh [<case>...]; a case is <account|project>-<current|old|silent>: the scope, and the Claude Code of the first run (silent gives no version). The second run has the current one.
# Exit: 0 every check held; 1 a check failed; 2 usage; 3 the machine lacks what a case needs, so no verdict on the change.
set -uo pipefail

TREE="$PWD"
TOOLS="$HOME/try-install-tools"
OLD_VERSION=2.1.263
CASES=(account-current account-old account-silent project-current project-old project-silent)

no_verdict() { echo "NO VERDICT: $1"; exit 3; }

prepare_claudes() {
    local kind spec pids=() p
    mkdir -p "$TOOLS/bin-current" "$TOOLS/bin-old" "$TOOLS/bin-silent" || no_verdict "cannot write $TOOLS"
    for kind in current old; do
        spec=stable; [ "$kind" = current ] || spec="$OLD_VERSION"
        ln -sfn "$TOOLS/$kind/node_modules/.bin/claude" "$TOOLS/bin-$kind/claude"
        [ ! -x "$TOOLS/bin-$kind/claude" ] || continue
        npm install --silent --no-audit --no-fund --prefix "$TOOLS/$kind" "@anthropic-ai/claude-code@$spec" >"$TOOLS/$kind.log" 2>&1 &
        pids+=("$!")
    done
    for p in ${pids[@]+"${pids[@]}"}; do wait "$p" || no_verdict "npm could not install a Claude Code: $(tail -n 3 "$TOOLS"/*.log)"; done
    # shellcheck disable=SC2016  # the stand-in expands its own arguments
    printf '#!/usr/bin/env bash\n[ "${1:-}" != --version ] || exit 0\nexec %q "$@"\n' "$TOOLS/bin-current/claude" >"$TOOLS/bin-silent/claude"
    chmod +x "$TOOLS/bin-silent/claude"
    for kind in current old; do
        "$TOOLS/bin-$kind/claude" --version | sed "s/^/Claude Code, $kind: /" || no_verdict "the $kind Claude Code does not start"
    done
}

shorten_plugin_list() {
    local list="$1/docs/setup/settings-template.json"
    jq '.onDemandPlugins |= with_entries(select(.key == "himmel-guard@himmel")) | .extraKnownMarketplaces |= with_entries(select(.key == "himmel"))
        | .enabledPlugins |= with_entries(select(.key | endswith("@himmel")))' "$list" >"$list.short" && mv "$list.short" "$list"
}

check() {
    local text="$1" detail="$2"
    shift 2
    if "$@"; then echo "PASS $NAME: $text"; else echo "FAIL $NAME: $text${detail:+: $detail}"; BAD=1; fi
}

with_claude() {
    env -i HOME="$CASE_HOME" PATH="$TOOLS/bin-$1:$NODE_BIN:/usr/local/bin:/usr/bin:/bin" LANG=C.UTF-8 TERM=dumb DISABLE_AUTOUPDATER=1 "${@:2}"
}

install() {
    if [ "$SCOPE" = account ]; then
        (cd "$HIMMEL" && with_claude "$1" bash scripts/adopt.sh --profile core --scope user) >"$2" 2>&1 </dev/null
    else
        (cd "$PROJECT" && with_claude "$1" bash "$HIMMEL/scripts/adopt.sh" --profile core --scope project --target "$PROJECT" --commit-install) >"$2" 2>&1 </dev/null
    fi
}

ops_state() {
    local list
    list="$(cd "$PROJECT" && with_claude current claude plugin list 2>/dev/null)"
    if grep -qF himmel-ops@himmel <<<"$list"; then echo there; else echo missing; fi
}

# shellcheck disable=SC2329  # run through check()
project_enables() {
    jq -e '.enabledPlugins["himmel-ops@himmel"] == true' "$PROJECT/.claude/settings.json" >/dev/null 2>&1
}

case_files() {
    find "$CASE_HOME" "$HIMMEL" "$PROJECT" \( -type f -o -type l \) "$@" \
        ! -path "$CASE_HOME/.claude.json*" ! -path "$CASE_HOME/.claude/backups/*" ! -path "$CASE_HOME/.npm/*" ! -path "$CASE_HOME/.cache/*"
}

written_since() { case_files -cnewer "$1" | sed "s|$WORK/$NAME/||"; }

deleted_since() { case_files | LC_ALL=C sort | LC_ALL=C comm -23 "$1" - | sed "s|$WORK/$NAME/|deleted: |"; }

first_error() { grep -m 1 -E 'ERROR|error:' "$1"; }

run_case() {
    local rc ops written gone left dir="$WORK/$1" t log failed=()
    NAME="$1" SCOPE="${1%-*}" BAD=0
    CASE_HOME="$dir/home" HIMMEL="$dir/himmel" PROJECT="$dir/project"
    { mkdir -p "$CASE_HOME" "$PROJECT" && cp -a "$TREE" "$HIMMEL" && shorten_plugin_list "$HIMMEL"; } || return 3
    printf '[user]\n\tname = try\n\temail = try@example.invalid\n[init]\n\tdefaultBranch = main\n[maintenance]\n\tauto = false\n' >"$CASE_HOME/.gitconfig"
    export HOME="$CASE_HOME"
    { git -C "$PROJECT" init -q && echo hello >"$PROJECT/README.md" && git -C "$PROJECT" add -A && git -C "$PROJECT" commit -qm first; } || return 3
    case_files | LC_ALL=C sort >"$dir/before" || return 3
    touch "$dir/start" && sleep 0.1

    t=$SECONDS
    install "${1#*-}" "$dir/run1.log"; rc=$?
    [ "$rc" -eq 0 ] || failed+=("$dir/run1.log")
    if ! written="$(written_since "$dir/start")" || ! gone="$(deleted_since "$dir/before")"; then
        echo "NO VERDICT $NAME: the files of the case could not be listed"; return 3
    fi
    ops="$(ops_state)"
    echo "INFO $NAME: first run exit $rc after $((SECONDS - t)) s, $(printf '%s\n' "$written" | grep -c .) files written, himmel-ops $ops"
    if [ "$rc" -eq 0 ]; then
        check "a first run that succeeds brings himmel-ops" "" [ "$ops" = there ]
    elif [ "${1#*-}" = current ]; then
        check "the first run succeeds" "$(first_error "$dir/run1.log")" false
    else
        left="$(printf '%s\n' "$written" "$gone" | grep . | head -n 3 | tr '\n' ' ')and himmel-ops $ops"
        check "a first run that stops has changed nothing" "$left" [ -z "$written$gone" ]
    fi

    t=$SECONDS
    install current "$dir/run2.log"; rc=$?
    [ "$rc" -eq 0 ] || failed+=("$dir/run2.log")
    echo "INFO $NAME: second run exit $rc after $((SECONDS - t)) s"
    check "the second run succeeds" "$(first_error "$dir/run2.log")" [ "$rc" -eq 0 ]
    check "himmel-ops is there after the second run" "" [ "$(ops_state)" = there ]
    if [ "$SCOPE" = project ]; then
        check "the project itself enables himmel-ops" "" project_enables
        left="$(git -C "$PROJECT" status --porcelain 2>&1)" || left="git status failed: $left"
        check "the second run leaves nothing uncommitted in the project" "$(printf '%s' "$left" | tr '\n' ' ') $(grep -m 1 -o 'already had uncommitted edits' "$dir/run2.log")" [ -z "$left" ]
    fi
    for log in ${failed[@]+"${failed[@]}"}; do
        grep -m 1 -E 'ENOSPC|No space left|ENOTFOUND|EAI_AGAIN|ECONNRE(SET|FUSED)|ETIMEDOUT|Could not resolve host|Connection (reset|timed out)' "$log"
        [ $? -eq 1 ] || { echo "NO VERDICT $NAME: the disk of the machine is full, the network failed, or a log is missing"; return 3; }
    done
    return "$BAD"
}

[ $# -gt 0 ] || set -- "${CASES[@]}"
named=" "
for c in "$@"; do
    case " ${CASES[*]} " in *" $c "*) ;; *) echo "unknown case $c; cases: ${CASES[*]}" >&2; exit 2 ;; esac
    case "$named" in *" $c "*) echo "case named twice: $c" >&2; exit 2 ;; esac
    named="$named$c "
done
[ -f "$TREE/scripts/adopt.sh" ] || no_verdict "$TREE is no himmel tree"
for t in git jq node npm python3; do command -v "$t" >/dev/null 2>&1 || no_verdict "$t is missing"; done
WORK="$(mktemp -d "$HOME/try-install.XXXXXX")" || no_verdict "cannot make a folder in $HOME" # prim-ok: the logs stay on the machine after the run
NODE_BIN="$(dirname "$(command -v node)")"
prepare_claudes
echo "The plugin list is shortened to himmel's own floor and one on-demand plugin; third-party marketplaces are not tried."
pids=()
for c in "$@"; do run_case "$c" >"$WORK/$c.out" 2>&1 & pids+=("$!"); done
worst=0 i=0
for c in "$@"; do
    wait "${pids[$i]}"; rc=$?; i=$((i + 1))
    if [ "$rc" -eq 1 ] || [ "$worst" -eq 0 ]; then worst=$rc; fi
    cat "$WORK/$c.out"
done
echo "Finished after $SECONDS s. Full logs on the machine: $WORK/<case>/run1.log and run2.log"
exit "$worst"
