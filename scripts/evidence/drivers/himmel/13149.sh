#!/usr/bin/env bash
# evidence: A drifted hook pin recovers in-session through the anchor line and one literal git command, on a chain and a lone hook, and tampered or chained input is still refused.
# verify: fix
# mutate: scripts/hooks/hook-integrity.js::if (post === actual && firstActual < 0) firstActual = row;
# not-shown: a live Claude Code session (https://docs.claude.com/en/docs/claude-code/hooks), the plugin cache, and a fetch from a second process.
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[[ $PWD == "${EVIDENCE_REPO:-}" && ! -e .git ]] || exit 2
tree=$PWD
work=$(mktemp -d "${TMPDIR:?}/repair.XXXXXX") || exit 2 # prim-ok: private fixture sandbox
trap 'rm -rf "$work"' EXIT
unset GIT_CONFIG_GLOBAL
export GIT_CONFIG_NOSYSTEM=1 HOME="$work/home"
mkdir -p "$HOME" "$work/out" || exit 2

g() { git -C "$1" -c user.name=example -c user.email=example@local "${@:2}"; }

hook() {
    # shellcheck disable=SC2016  # the hook expands $PROBE, not this shell
    printf '#!/usr/bin/env bash\n[ -z "${PROBE:-}" ] || touch "$PROBE/%s"\nexit 0\n# %s\n' "$3" "$2" >"$1" && chmod +x "$1"
}

pins_of() {
    g "$1" ls-tree -r HEAD scripts/hooks |
        jq -Rn '[inputs | split("\t") | {key: .[1], value: (.[0] | split(" ")[2])}] | from_entries'
}

write_record() {
    jq -n --arg sid "$1" --arg anchor "$2" --arg gd "$3" --argjson pins "$4" \
        '{session_id: $sid, recorded_at: "2026-12-22T00:00:00Z", anchor_ref: "refs/remotes/origin/main",
          anchor: $anchor, git_dir: $gd, pins: $pins, start_branch: "feat"}' >"$work/out/$1.json" || exit 2
}

launch() {
    local proj=$1 sid=$2 cwd=$3 cmd=$4
    shift 4
    rm -rf "$work/probe" && mkdir -p "$work/probe" || exit 2
    jq -nc --arg sid "$sid" --arg cmd "$cmd" --arg cwd "$cwd" \
        '{session_id: $sid, hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $cmd}, cwd: $cwd}' |
        (cd "$cwd" && CLAUDE_PROJECT_DIR="$proj" HIMMEL_HOOK_INTEGRITY_DIR="$work/out" PROBE="$work/probe" \
            node "$proj/scripts/hooks/run-hook-with-bash.js" "$@" >"$work/launch.log" 2>&1)
}

stage_launcher() {
    mkdir -p "$1/scripts/hooks/lib" || exit 2
    cp "$tree/scripts/hooks/run-hook-with-bash.js" "$tree/scripts/hooks/hook-integrity.js" "$1/scripts/hooks/" || exit 2
    cp "$tree/scripts/hooks/lib/harness-tool-translate.js" "$tree/scripts/hooks/lib/harness-tool-map.json" "$1/scripts/hooks/lib/" || exit 2
}

audit_count() { jq -c 'select(.via == "repair-literal")' "$audit" 2>/dev/null | wc -l | tr -d ' '; }

race="$work/race"
mkdir -p "$race/scripts/hooks" && g "$work" init -q --bare -b main race-origin.git && g "$race" init -q -b main || exit 2
g "$race" remote add origin "$work/race-origin.git" || exit 2
stage_launcher "$race"
for v in A B C; do
    hook "$race/scripts/hooks/g.sh" "$v" g
    g "$race" add -A && g "$race" commit -qm "$v" || exit 2
    [ "$v" != A ] || { pin_a=$(pins_of "$race"); anchor_a=$(g "$race" rev-parse HEAD); }
done
g "$race" push -q origin main && g "$race" fetch -q origin || exit 2
hook "$race/scripts/hooks/g.sh" B g
blob_b=$(g "$race" hash-object scripts/hooks/g.sh)
write_record race "$anchor_a" "$(g "$race" rev-parse --absolute-git-dir)" "$pin_a"
launch "$race" race "$race" 'printf harmless' "$race/scripts/hooks/g.sh"
rc=$?
pin=$(jq -r '.pins["scripts/hooks/g.sh"]' "$work/out/race.json")
[ "$rc" -eq 0 ] && [ "$pin" = "$blob_b" ] || fail "race: disk B under tip C was refused (exit $rc, pin $pin): $(head -c 300 "$work/launch.log")"
echo "claim 1: race - disk B, tip C, pin A is allowed and re-pinned to B"

prim="$work/prim"
mkdir -p "$prim/scripts/hooks" && g "$work" init -q --bare -b main wt-origin.git && g "$prim" init -q -b main || exit 2
g "$prim" remote add origin "$work/wt-origin.git" || exit 2
stage_launcher "$prim"
hook "$prim/scripts/hooks/probe.sh" P probe
hook "$prim/scripts/hooks/g.sh" A g
g "$prim" add -A && g "$prim" commit -qm A || exit 2
old=$(g "$prim" rev-parse HEAD)
hook "$prim/scripts/hooks/g.sh" B g
g "$prim" commit -qam B && g "$prim" push -q origin main && g "$prim" fetch -q origin || exit 2
wt="$work/wt"
g "$prim" worktree add -q -b feat "$wt" main || exit 2
gitdir=$(cd "$prim/.git" && pwd -P) || exit 2
write_record wt "$(g "$prim" rev-parse main)" "$gitdir" "$(pins_of "$wt")"
g "$wt" checkout -q -b old "$old" || exit 2
audit="$gitdir/hook-integrity-bypass.jsonl"
literal='git merge --no-edit origin/main'

run_path() {
    if [ "$1" = chain ]; then
        launch "$wt" wt "$wt" "$2" --chain "$wt/scripts/hooks/g.sh" "$wt/scripts/hooks/probe.sh"
    else
        launch "$wt" wt "$wt" "$2" "$wt/scripts/hooks/g.sh"
    fi
}

for path in chain lone; do
    run_path "$path" 'printf harmless'
    rc=$?
    [ "$rc" -eq 2 ] || fail "downgrade, $path: an ordinary command was not refused (exit $rc)"
done
echo "claim 2: downgrade in a linked worktree - printf harmless is refused with exit 2 on the chain and the lone hook"

for path in chain lone; do
    before=$(audit_count)
    run_path "$path" "$literal"
    rc=$?
    after=$(audit_count)
    [ "$rc" -eq 0 ] && [ "$after" -eq $((before + 1)) ] && [ ! -e "$work/probe/g" ] ||
        fail "literal, $path: exit $rc, audit lines $before -> $after: $(head -c 300 "$work/launch.log")"
done
echo "claim 3: '$literal' is allowed with exit 0 on the chain and the lone hook, each with one repair-literal audit line"

run_path chain "$literal && true"
rc=$?
[ "$rc" -eq 2 ] || fail "chained literal was not refused (exit $rc)"
echo "claim 5: '$literal && true' is refused with exit 2"

hook "$wt/scripts/hooks/g.sh" TAMPERED g
run_path chain "$literal"
rc=$?
[ "$rc" -eq 0 ] || fail "the literal was refused over tampered bytes (exit $rc)"
run_path chain 'printf harmless'
rc=$?
[ "$rc" -eq 2 ] || fail "tampered bytes were allowed after the literal (exit $rc)"
echo "claim 6: tampered uncommitted bytes are still refused after the literal"

g "$wt" checkout -q -- scripts/hooks/g.sh && g "$wt" merge -q --no-edit origin/main >/dev/null 2>&1 || exit 2
for path in chain lone; do
    run_path "$path" 'printf harmless'
    rc=$?
    [ "$rc" -eq 0 ] || fail "after the real merge, $path refused an ordinary command (exit $rc)"
done
echo "claim 4: after the real merge, printf harmless is allowed on the chain and the lone hook"

echo 'EVIDENCE-CLAIM holds'
