#!/usr/bin/env bash
# Usage: shellcheck-away.sh open <new folder> [<worktree>] | close <folder>, from the top of a checkout; exit 3: no other machine is named, 1: none gave an answer.
set -uo pipefail
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
verb=${1:-} folder=${2:-} worktree=${3:-}
case "$verb:$folder" in
    open:/* | close:/*) ;;
    *)
        echo "usage: shellcheck-away.sh open|close </absolute/folder> [<worktree>]
open copies the committed shell files of the checkout to another machine, puts a shellcheck into the folder that runs there in the version
the checkout is pinned to, and prints the machine. With a worktree it takes the InstaBox machine that all checks share, when the change in
that worktree may go to a rented machine; else the first other machine in ~/.himmel/machines.json, which reads only the files the change touches. close removes the copy." >&2
        exit 2 ;;
esac
far=away/scripts/cr/shellcheck-away-there.sh
there() {
    if [ "$(cat "$folder/kind")" = ssh ]; then
        ssh -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ControlMaster=auto -o ControlPersist=900 -o ControlPath="$(cat "$folder/sock")" "$(cat "$folder/host")" "$1"
    else
        set -- "$1" env -i HOME="$HOME" PATH="$PATH" LANG=C INSTABOX_NO_UPDATE_CHECK=1 INSTABOX_NO_TELEMETRY=1 timeout -k 2
        "${@:2}" 60 instabox delete-after "$(cat "$folder/host")" 12m --yes < /dev/null > /dev/null 2>&1 &
        "${@:2}" 620 instabox exec "$(cat "$folder/host")" --stdin --timeout 600 -- "$1"
    fi
}
if [ "$verb" = close ]; then
    [ -s "$folder/copy" ] || exit 0
    copy=$(cat "$folder/copy")
    there "bash '$copy/$far' close '$copy'" < /dev/null > /dev/null 2>&1
    [ "$(cat "$folder/kind")" != ssh ] || ssh -o ControlPath="$(cat "$folder/sock")" -O exit "$(cat "$folder/host")" 2> /dev/null
    rm -f "$folder/copy"
    exit 0
fi
anchor=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd) || exit 2
# shellcheck source=scripts/lib/git-clean.sh
. "$anchor/scripts/lib/git-clean.sh" || exit 2
git_env_scrub
root=$(git rev-parse --show-toplevel) && cd "$root" && read -r packed _ joined _ <<< "$(git log -1 --format='%H %P')" && [ -n "$packed" ] || exit 2
skip=()
for end in md json jsonl ts tsx js mjs cjs py go yml yaml toml tsv csv txt svg png jpg gif webp ico css html sql lock log sum mod webm mp4 pdf ttf woff2 tla patch diff gz map out; do skip+=(":(exclude)*.$end"); done
shell_files() {
    git ls-files -z -- '*.sh' '*.bash' .shellcheckrc '**/.shellcheckrc' && git grep -lzIE '^#!.*sh|^# shellcheck ' "$packed" -- . "${skip[@]}"
}
files=()
if ! { mkdir -p "$folder/send/away/scripts/cr" "$folder/send/away/scripts/lib" "$HOME/.himmel/state" && printf '%s\n' "$root" > "$folder/root" &&
    cp "$anchor/scripts/cr/shellcheck-away-there.sh" "$anchor/scripts/cr/shellcheck-away-run.py" "$anchor/scripts/cr/pinned-shellcheck.sh" "$folder/send/away/scripts/cr/" && cp "$anchor/scripts/lib/prim.sh" "$folder/send/away/scripts/lib/" &&
    git show "$packed:.github/ci-image/requirements-shellcheck.txt" > "$folder/send/away/requirements-shellcheck.txt" &&
    shell_files > "$folder/files" && while IFS= read -r -d '' one; do files+=("${one#"$packed":}"); done < "$folder/files" &&
    GIT_LITERAL_PATHSPECS=1 git archive --format=tar.gz -o "$folder/send/tree.tgz" "$packed" -- "${files[@]}" && tar -cf "$folder/send.tar" -C "$folder/send" away tree.tgz; }; then
    echo "the shell files cannot be packed" >&2
    exit 1
fi
copy_to() {
    local copy=.himmel-shellcheck.$$.$RANDOM$RANDOM
    printf '%s\n' "$1" > "$folder/kind" && printf '%s\n' "$2" > "$folder/host" && printf '%s\n' "$3" > "$folder/places" && printf '%s\n' "$HOME/.himmel/state/shellcheck.$$" > "$folder/sock" && printf '%s\n' "$copy" > "$folder/copy" || return 1
    there "cd && umask 077 && mkdir -p $copy/tree && tar -xf - -C $copy && tar -xzf $copy/tree.tgz -C $copy/tree && bash $copy/$far open $copy" < "$folder/send.tar" > "$folder/said" 2>&1 && return
    echo "$2 gives no ShellCheck: $(grep . "$folder/said" | tail -n 1 | cut -c1-200)" >&2
    bash "${BASH_SOURCE[0]}" close "$folder"
    return 1
}
named_machine() {
    local registry=${HIMMEL_MACHINES_CONFIG:-$HOME/.himmel/machines.json} host
    [ -f "$registry" ] || return 3
    host=$(jq -r '[.machines[] | select(.enabled and ((.sshAlias // "localhost") != "localhost") and ((.capabilities // []) | index("shell"))) | .sshAlias][0] // empty' "$registry") ||
        { echo "$registry cannot be read" >&2; return 1; }
    [ -n "$host" ] || return 3
    [[ "$host" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || { echo "the machine name in $registry is not a plain ssh name" >&2; return 1; }
    if [ -n "$joined" ]; then git diff -z --name-only --no-renames "$packed^1" "$packed" | tr '\0' '\n' > "$folder/touched" || return 1; fi
    copy_to ssh "$host" 2
}
rented_machine() {
    local id approved
    [ -n "$worktree" ] || return 1
    bash "$HIMMEL_REPO/scripts/vm/boat/boat-pool.sh" lint-machine --billed --worktree "$worktree" > "$folder/rented" && read -r id approved < "$folder/rented" || return 1
    case "$approved" in
        "$packed" | "${joined:-none}") copy_to instabox "$id" 8 ;;
        *) echo "the worktree moved on, its files do not go to a rented machine" >&2; return 1 ;;
    esac
}
rented_machine || named_machine || exit "$?"
cat > "$folder/shellcheck" <<SHIM
#!/usr/bin/env bash
set -uo pipefail
folder=\$(cd "\$(dirname "\$0")" && pwd) && root=\$(cat "\$folder/root") && copy=\$(cat "\$folder/copy") && places=\$(cat "\$folder/places") || exit 2
if [ -s "\$folder/touched" ]; then
    touched=""
    for one; do ! grep -qxF -- "\${one#"\$root"/}" "\$folder/touched" || touched=1; done
    if [ -z "\$touched" ]; then echo left >> "\$folder/left"; echo '[]'; exit 0; fi
fi
seconds=560; [ "\$(cat "\$folder/kind")" != ssh ] || seconds=1800
$(declare -f there)
for try in 1 2; do
    said=\$(for one; do printf '%s\\0' "\${one#"\$root"/}"; done | there "bash '\$copy/$far' run '\$copy' \$places \$seconds" 2> >(exec > /dev/null; while IFS= read -r one; do
        if [[ "\$one" = "ShellCheck waits "* ]]; then echo "\$one" >> "\$folder/waits"; else echo "\$one" >&2; fi
    done))
    rc=\$?
    if [ "\$rc" -le 1 ] && HOME=/dev/null jq -ce --arg root "\$root/" --argjson rc "\$rc" 'if type == "array" and (length > 0) == (\$rc == 1) then map(.file = \$root + .file) else error("the result and the exit do not agree") end' <<< "\$said"; then
        exit "\$rc"
    fi
    [ "\$rc" != 75 ] || break
    sleep "\$try"
done
[ "\$rc" -gt 1 ] || rc=2
exit "\$rc"
SHIM
chmod +x "$folder/shellcheck" && cat "$folder/host"
