#!/usr/bin/env bash
# evidence: The hook-integrity recorder publishes a done record for this repository and for 3000 hooks, fresh and resumed, and a tampered hook is still refused.
# not-shown: A live Claude Code session start.
# mutate: scripts/hooks/record-hook-integrity.sh::printf '%s\n' "$pins_fresh" > "$pf_file" 2>/dev/null || exit 0
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[[ $PWD == "${EVIDENCE_REPO:-}" && ! -e .git ]] || exit 2
tree=$PWD
recorder="$tree/scripts/hooks/record-hook-integrity.sh"
launcher="$tree/scripts/hooks/run-hook-with-bash.js"
work=$(mktemp -d "${TMPDIR:?}/pins.XXXXXX") || exit 2 # prim-ok: private recorder sandbox
trap 'rm -rf "$work"' EXIT

commit_tree() {
    git -C "$1" init -q -b main &&
        git -C "$1" add -A -f &&
        git -C "$1" -c user.name=example -c user.email=example@local commit -qm tree &&
        git -C "$1" update-ref refs/remotes/origin/main HEAD
}

run_recorder() {
    printf '{"session_id":"%s"}' "$2" |
        CLAUDE_PROJECT_DIR="$1" HIMMEL_HOOK_INTEGRITY_DIR="$work/out" bash "$recorder" >"$work/rec.log" 2>&1
}

launch_guard() {
    printf '{"session_id":"%s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"printf harmless"}}' "$2" |
        CLAUDE_PROJECT_DIR="$1" HIMMEL_HOOK_INTEGRITY_DIR="$work/out" \
        node "$launcher" --optional "$3" >"$work/launch.log" 2>&1
}

check() {
    local proj=$1 sid=$2 label=$3 guard=$4 min_pins=$5 state pass pins rc
    for pass in fresh resumed; do
        run_recorder "$proj" "$sid"
        rc=$?
        state=$(cat "$work/out/$sid.recorder" 2>/dev/null)
        if [ "$rc" -ne 0 ] || [ "$state" != "done" ]; then
            grep -q 'Argument list too long' "$work/rec.log" && echo "$label: jq: Argument list too long (exit 126)"
            fail "$label $pass record: recorder marker is '$state'"
        fi
        jq -e '.recorded_at | type == "string" and . != "" and . != "stale"' "$work/out/$sid.json" >/dev/null || fail "$label $pass record was not republished"
        jq -e '(.pins | type) == "object"' "$work/out/$sid.json" >/dev/null || fail "$label $pass record has no pin map"
        pins=$(jq '.pins | length' "$work/out/$sid.json") || fail "$label: unreadable record"
        [ "$pins" -ge "$min_pins" ] || fail "$label $pass record pins $pins hooks, expected at least $min_pins"
        echo "$label $pass record: marker done, $pins hooks pinned"
        [ "$pass" = fresh ] || continue
        jq '.recorded_at = "stale"' "$work/out/$sid.json" >"$work/stale.json" &&
            mv -f "$work/stale.json" "$work/out/$sid.json" || exit 2
    done
    launch_guard "$proj" "$sid" "$guard"
    rc=$?
    if [ "$rc" -ne 0 ] || grep -q DENY "$work/launch.log"; then fail "$label: untampered hook refused (exit $rc)"; fi
    echo "$label: untampered hook allowed, exit 0"
    printf 'echo tampered\n' >>"$guard" || exit 2
    launch_guard "$proj" "$sid" "$guard"
    rc=$?
    if [ "$rc" -ne 2 ] || ! grep -q DENY "$work/launch.log"; then fail "$label: tampered hook not refused (exit $rc)"; fi
    echo "$label: tampered hook refused, exit 2"
}

commit_tree "$tree" || exit 2
guard="$tree/scripts/hooks/require-quiet-run.sh"
cp "$guard" "$work/guard.orig" || exit 2
check "$tree" repo 'this repository' "$guard" 1000
cp "$work/guard.orig" "$guard" || exit 2

big="$work/big"
mkdir -p "$big/scripts/hooks" || exit 2
i=1
while [ "$i" -le 3000 ]; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$big/scripts/hooks/fixture-hook-script-with-a-long-name-$i.sh" || exit 2
    i=$((i + 1))
done
commit_tree "$big" || exit 2
check "$big" big '3000-hook repository' "$big/scripts/hooks/fixture-hook-script-with-a-long-name-1.sh" 3000

echo 'EVIDENCE-CLAIM holds'
