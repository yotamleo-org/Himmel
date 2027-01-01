#!/usr/bin/env bash
# test-block-whole-disk-search.sh: the guard refuses a search or size walk of the whole disk, the home folder or a huge
# tree in it, passes bounded forms, and lets only the registered chief's T3 session through.
# Promise: a walk of /, home or a huge tree is no longer refused, a bounded one is, or a worker passes like the chief.
# shellcheck disable=SC2015,SC2016 # ok || bad rows; payloads hold literal ~ and $HOME
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_SIGNER GUARD_UNWRAP_DEPTH
. scripts/lib/prim.sh || exit 2
. scripts/lib/testlib-stand-in-program.sh || exit 2
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq missing"; exit 0; }

w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

GUARD="$PWD/scripts/hooks/block-whole-disk-search.sh"
[ -f "$GUARD" ] || { echo "FAIL the guard scripts/hooks/block-whole-disk-search.sh does not exist"; exit 1; }
export HOME="$w/h"
mkdir -p "$HOME/Documents" "$HOME/himmel_tmp/ticket-1" "$HOME/.claude"

run() {
    local cwd=$1 cmd=$2
    jq -cn --arg c "$cmd" --arg d "$cwd" '{tool_name: "Bash", cwd: $d, tool_input: {command: $c}}' \
        | bash "$GUARD" >/dev/null 2>"$w/err"
}
refused() {
    local cwd=${3:-$HOME/Documents}
    run "$cwd" "$1"; local rc=$?
    if [ "$rc" = 2 ] && grep -qF 'block-whole-disk-search: refused' "$w/err" && grep -qF 'asks its chief' "$w/err"; then ok "refused: $2"; else bad "not refused (rc $rc): $2"; fi
}
allowed() {
    local cwd=${3:-$HOME/Documents}
    run "$cwd" "$1"; local rc=$?
    if [ "$rc" = 0 ]; then ok "allowed: $2"; else bad "not allowed (rc $rc, $(head -c 160 "$w/err")): $2"; fi
}

refused 'find ~/.himmel ~/.claude ~/.local/state ~/Documents/luna/handovers ~/.cache ~/himmel_tmp -xdev -type f -mmin -12 -size +4M' 'the 1 January command'
refused 'find / -name core' 'find over /'
refused "find ${HOME%/*} -name x" 'find over the folder above home'
refused 'bfs ~/.cache -type f' 'bfs over ~/.cache'
refused 'fd notes ~' 'fd over home'
refused 'fdfind -e md . ~/.t3' 'fdfind over ~/.t3'
refused 'rg -n token ~/.claude' 'rg over ~/.claude'
refused 'rg --files "$HOME/.local/share"' 'rg --files over $HOME/.local/share'
refused 'grep -rn needle ~/himmel_tmp' 'grep -rn over the scratch tree'
refused 'ugrep -R needle ~/.local/state' 'ugrep -R over ~/.local/state'
refused 'du -sh ~/*' 'du over every folder of home'
refused 'du -d 1 ~' 'du with a depth still walks all of home'
refused 'ls -laR ~' 'ls -R over home'
refused 'tree ~/.t3' 'tree over ~/.t3'
refused 'find ~/himmel_tmp/* -name x' 'a glob over every worktree'
refused 'find ~ -maxdepth 3 -type f' 'a depth above 2'
refused 'sudo nice find / -type f' 'find behind wrappers'
refused "bash -c 'find ~ -type f'" 'find in a nested shell'
refused 'cd /usr && rtk grep -r x ~' 'grep behind the rtk prefix'
refused 'find . -type f' 'find of the working folder when it is home' "$HOME"
refused 'rg needle' 'rg with no root when the working folder is home' "$HOME"
refused 'find .. -name x' 'a relative root that climbs to home' "$HOME/Documents"
refused "bash -c 'find . -type f'" 'a nested shell keeps the working folder, here home' "$HOME"
refused 'grep --rec needle ~' 'grep with --recursive shortened to --rec'
refused 'ls --recursi ~' 'ls with --recursive shortened'
refused 'find ~ -type f -exec grep -maxdepth 1 x {} \;' 'a -maxdepth inside -exec does not bound the walk'
refused 'find -- ~ -name x' 'find with -- before its root'
refused 'fd -C ~ notes' 'fd with home as its base folder'
refused $'bash <<EOF\nfind ~ -type f\nEOF' 'find in a heredoc fed to bash'
refused $'cd /usr && sh -s <<-\'END\'\n\tdu -sh ~/*\n\tEND' 'du in a quoted, tab-stripped heredoc fed to sh'
refused "bash <<< 'rg token ~/.claude'" 'rg in a here-string fed to bash'
refused $'cd ~/.claude && bash <<EOF\nfind . -name x\nEOF' 'a relative root in a heredoc after cd into a huge tree'
refused $'bash 0<<EOF\nfind ~ -type f\nEOF' 'a heredoc fed to bash on a named stdin'
refused "bash - 0<<< 'du -sh ~'" 'a here-string fed to bash - on a named stdin'
refused $'cat <<EOF\nplain text\nEOF\nbash <<EOF\nfind ~ -type f\nEOF' 'a heredoc fed to bash after one given to cat'
refused '(cd ~/.claude && find . -type f)' 'a relative root after cd inside the same subshell'
refused "cd ~/.claude && bash -c 'find . -type f'" 'a nested shell after cd into a huge tree'
refused 'cd ~/.cache && find . -type f' 'a relative root after cd into a huge tree'
refused 'find ~ -type f -exec grep x + -maxdepth 1 {} +' 'a + that does not follow {} does not end -exec'

allowed 'find ~/.claude -maxdepth 2 -name settings.json' 'find with -maxdepth 2'
allowed 'find / -maxdepth 1 -type d' 'find over / with -maxdepth 1'
allowed 'fd -d 2 notes ~' 'fd with a depth of 2'
allowed 'rg --max-depth 1 token ~' 'rg with --max-depth 1'
allowed 'tree -L 2 ~' 'tree -L 2'
allowed 'find ~/himmel_tmp/ticket-1 -type f' 'one worktree'
allowed 'rg needle ~/Documents/github/himmel' 'a repo checkout'
allowed 'du -sh ~/himmel_tmp/ticket-1' 'du of one worktree'
allowed 'grep needle ~/notes.txt' 'a grep that does not recurse'
allowed 'ls -la ~' 'ls of home without -R'
allowed 'git grep -n needle' 'git grep'
allowed 'bash scripts/lib/qmd-bounded.sh query -c himmel "where is it"' 'qmd'
allowed 'echo find / -type f' 'a search that is only printed'
allowed 'find /usr/share/doc -name x' 'a system folder outside the listed trees'
allowed 'find . -type f' 'find of a working folder deeper than the trees' "$HOME/himmel_tmp/ticket-1"
allowed 'fd -C ~/himmel_tmp/ticket-1 notes .' 'fd with one worktree as its base folder'
allowed 'printf x | rg needle' 'rg that reads a pipe, in home' "$HOME"
allowed 'du -sh "$HOME/[drafts]"' 'a quoted bracket is a folder name, not a glob'
allowed $'cat <<EOF\nfind ~ -type f\nEOF' 'a heredoc given to cat is only text'
allowed $'bash <<EOF\nfind ~/Documents -name x\nEOF' 'a bounded search in a heredoc fed to bash'
allowed 'rg needle < notes.txt' 'rg that reads a redirected file, in home' "$HOME"
allowed 'cd ~/himmel_tmp/ticket-1 && find . -type f' 'a relative root after cd into one worktree'
allowed $'cd ~/himmel_tmp/ticket-1 && bash <<EOF\nfind . -type f\nEOF' 'a relative root in a heredoc after cd into one worktree'
allowed $'cat <<\'EOF\'\nbash <<X\nfind ~ -type f\nX\nEOF' 'a shell heredoc written inside a heredoc given to cat is only text'
allowed '(cd ~/.claude); find . -type f' 'a cd inside a subshell does not move the caller'
allowed "cd ~/himmel_tmp/ticket-1 && bash -c 'find . -type f'" 'a nested shell after cd into one worktree'
allowed $'cd ~/Documents && bash <<EOF\nfind . -name x\nEOF' 'a heredoc after cd from home into a narrow folder' "$HOME"
allowed "cd ~/Documents && bash -c 'find . -name x'" 'a nested shell after cd from home into a narrow folder' "$HOME"
refused "bash -c 'find . -name x'; cd ~/Documents" 'a nested shell before a cd still runs in home' "$HOME"
refused $'cat <<A; bash <<B\ntext\nA\nfind ~ -type f\nB' 'a shell heredoc opened on the same line after one given to cat'
refused "cd ~/.claude && bash -c \"bash -c 'find . -type f'\"" 'a relative root two shells deep after cd into a huge tree'
allowed $'printf \'%s\\n\' "bash <<EOF\nfind ~ -type f\nEOF"' 'a heredoc written inside a quoted argument is only text'
allowed "cd ~/himmel_tmp/ticket-1 && bash -c \"bash -c 'find . -type f'\"" 'a relative root two shells deep after cd into one worktree'
allowed $'bash 3<<\'EOF\'\nfind ~ -type f\nEOF' 'a heredoc on another file descriptor is not shell input'
allowed "bash 3<<< 'du -sh ~'" 'a here-string on another file descriptor is not shell input'
allowed $'bash <<EOF 0<&-\nfind ~ -type f\nEOF' 'a later 0<&- closes the heredoc on standard input'
refused $'bash <<EOF 0<&0\nfind ~ -type f\nEOF' 'a later 0<&0 leaves the heredoc on standard input'
refused $'bash --rcfile /dev/null -s <<EOF\nfind ~ -type f\nEOF' 'a shell with --rcfile and -s reads its script from the heredoc'
allowed $'bash -c cat <<EOF\nfind ~ -type f\nEOF' 'a heredoc given to bash -c is data'
allowed $'bash script.sh <<EOF\nfind ~ -type f\nEOF' 'a heredoc given to a shell script is data'
allowed $'bash <<EOF </dev/null\nfind ~ -type f\nEOF' 'a later redirect replaces the heredoc on standard input'
refused $'bash </dev/null <<EOF\nfind ~ -type f\nEOF' 'the last redirect of standard input is the heredoc'
allowed "env -C$HOME/Documents bash -c 'find . -name x'" 'a joined env -C moves a nested shell out of home' "$HOME"

if grep -q 'go-gate\|t3-maintainer-lib' scripts/hooks/block-whole-disk-search.sh; then bad "the guard itself reads the files of the chief question"; else ok "only the helper reads the files of the chief question"; fi

c="$w/widget/scripts"
mkdir -p "$c/hooks" "$c/lib" "$HOME/.himmel/state/cp" "$HOME/.t3/userdata" || exit 2
cp scripts/hooks/block-whole-disk-search.sh scripts/hooks/t3-maintainer-lib.sh "$c/hooks/" && cp -R scripts/hooks/lib "$c/hooks/lib" && cp scripts/lib/go-gate.sh "$c/lib/" || exit 2
printf "_t3m_account_home() { printf '%%s' '%s'; }\n" "$HOME" >> "$c/hooks/t3-maintainer-lib.sh"
git init -q "$w/widget" && git -C "$w/widget" config remote.origin.url https://github.com/acme/widget.git || exit 2
jq -n '{providerInstances: {claudeAgent: {driver: "claudeAgent", enabled: true}}}' > "$HOME/.t3/userdata/settings.json"
jq -n '{v: 1, chiefs: {
    now: {mode: "t3", state: "active", nwo: "acme/widget", threadId: "T-chief"},
    old: {mode: "t3", state: "retired", nwo: "acme/widget", threadId: "T-retired"}
}}' > "$HOME/.himmel/state/cp/chief-target.json"
python3 -I - "$HOME/.t3/userdata/statev2.sqlite" <<'EOF' || exit 2
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT, active_provider_thread_id TEXT)")
con.execute("CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, payload_json TEXT)")
for name in ("chief", "worker", "retired"):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?)", ("T-" + name, "claudeAgent", "{}", "P-" + name))
    con.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?)", ("P-" + name, json.dumps({"nativeThreadRef": {"nativeId": "S-" + name}})))
con.commit()
EOF

if ! command -v setsid >/dev/null 2>&1 || [ ! -r /proc/self/status ]; then # gnu-ok: the chief proof reads /proc, so these rows run on Linux only
    echo "SKIP chief rows: they need Linux /proc and setsid"
else
    stand_in_program "$(command -v bash)" "$w/t3code" && stand_in_program "$(command -v bash)" "$w/claude" || exit 2
    printf '%s\n' "bash '$c/hooks/block-whole-disk-search.sh' < '$w/in' > /dev/null 2> '$w/cerr'; echo \$? > '$w/rc'" > "$w/hook.sh"
    printf '%s\n' "'$w/claude' '$w/hook.sh'; :" > "$w/chain.sh"
    as_session() {
        local sid=$1 extra=$2 how=${3:-t3} n=0
        jq -cn --arg s "$sid" --arg d "$HOME/Documents" --argjson x "$extra" \
            '{tool_name: "Bash", session_id: $s, cwd: $d, tool_input: {command: "find ~/.claude ~/himmel_tmp -type f -size +4M"}} + $x' > "$w/in"
        rm -f "$w/rc"
        if [ "$how" = t3 ]; then
            setsid -f "$w/t3code" "$w/chain.sh" </dev/null >/dev/null 2>&1
        else
            setsid -f "$w/claude" "$w/hook.sh" </dev/null >/dev/null 2>&1
        fi
        while [ ! -s "$w/rc" ] && [ "$n" -lt 300 ]; do sleep 0.1; n=$((n + 1)); done
        cat "$w/rc" 2>/dev/null
    }
    rc=$(as_session S-chief '{}')
    [ "$rc" = 0 ] && ok "the registered chief runs the walk" || bad "the registered chief is refused (rc $rc, $(head -c 200 "$w/cerr"))"
    rc=$(as_session S-worker '{}')
    [ "$rc" = 2 ] && grep -qF 'asks its chief' "$w/cerr" && ok "a worker is refused" || bad "a worker is not refused (rc $rc)"
    rc=$(as_session S-retired '{}')
    [ "$rc" = 2 ] && ok "a retired chief is refused" || bad "a retired chief is not refused (rc $rc)"
    mv "$c/hooks/lib/is-registered-chief.sh" "$w/helper.away"
    rc=$(as_session S-chief '{}')
    [ "$rc" = 2 ] && ok "without the helper the chief is refused" || bad "without the helper the walk passes (rc $rc)"
    mv "$w/helper.away" "$c/hooks/lib/is-registered-chief.sh"
    rc=$(as_session S-chief '{"agent_id": "sub-1"}')
    [ "$rc" = 2 ] && ok "a subagent of the chief is refused" || bad "a subagent of the chief is not refused (rc $rc)"
    rc=$(as_session S-chief '{}' direct)
    [ "$rc" = 2 ] && ok "the chief's session id in a claude that T3 Code did not start is refused" || bad "the chief's session id outside T3 Code is not refused (rc $rc)"
    export HIMMEL_CONSOLE_LEG=1
    rc=$(as_session S-chief '{}')
    unset HIMMEL_CONSOLE_LEG
    [ "$rc" = 2 ] && ok "a chief worker marker is refused even with the chief's session id" || bad "a chief worker marker passes (rc $rc)"
fi

echo "block-whole-disk-search: $pass passed, $fail failed"
[ "$fail" = 0 ]
