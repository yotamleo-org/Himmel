#!/usr/bin/env bash
# Usage: shellcheck-away.sh open <new folder> | close <folder>, from the top of a checkout; exit 3: ~/.himmel/machines.json names no other machine, 1: it gave no answer.
set -uo pipefail
verb=${1:-} folder=${2:-}
case "$verb:$folder" in
    open:/* | close:/*) ;;
    *)
        echo "usage: shellcheck-away.sh open|close </absolute/folder>
open copies the shell files of the checkout to the first other machine in ~/.himmel/machines.json, puts a shellcheck into the folder
that runs there in the version GitHub is pinned to, and prints the machine. close removes the copy." >&2
        exit 2 ;;
esac
sock=$HOME/.himmel/state/shellcheck.$$
[ "$verb" = open ] || sock=$(cat "$folder/sock" 2> /dev/null) || exit 0
link=(ssh -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ControlPath="$sock")
far=away/scripts/cr/shellcheck-away-there.sh
if [ "$verb" = close ]; then
    host=$(cat "$folder/host") && there=$(cat "$folder/there") || exit 1
    "${link[@]}" "$host" "bash '$there/$far' close '$there'" < /dev/null
    "${link[@]}" -O exit "$host" 2> /dev/null
    rm -f "$folder/sock"
    exit 0
fi
anchor=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd) || exit 2
# shellcheck source=scripts/lib/git-clean.sh
. "$anchor/scripts/lib/git-clean.sh" || exit 2
git_env_scrub
root=$(git rev-parse --show-toplevel) || exit 2
registry=${HIMMEL_MACHINES_CONFIG:-$HOME/.himmel/machines.json}
[ -f "$registry" ] || exit 3
if ! host=$(jq -r '[.machines[] | select(.enabled and ((.sshAlias // "localhost") != "localhost") and ((.capabilities // []) | index("shell"))) | .sshAlias][0] // empty' "$registry"); then
    echo "$registry cannot be read" >&2
    exit 1
fi
[ -n "$host" ] || exit 3
[[ "$host" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || { echo "the machine name in $registry is not a plain ssh name" >&2; exit 1; }
skip=()
for end in md json jsonl ts tsx js mjs cjs py go yml yaml toml tsv csv txt svg png jpg gif webp ico css html sql lock log sum mod webm mp4 pdf ttf woff2 tla patch diff gz map out; do skip+=(":(exclude)*.$end"); done
if ! { mkdir -p "$folder" "${sock%/*}" && git -C "$root" ls-files -z -- "${skip[@]}" > "$folder/files"; }; then
    echo "the shell files cannot be listed" >&2
    exit 1
fi
none() { echo "$host gives no ShellCheck: $(grep . "$folder/said" | tail -n 1 | cut -c1-200)" >&2; exit 1; }
name=.himmel-shellcheck.$$.$RANDOM$RANDOM
there=$(tar -cf - -C "$anchor" "${far#away/}" scripts/cr/pinned-shellcheck.sh scripts/lib/prim.sh .github/ci-image/requirements-shellcheck.txt |
    "${link[@]}" -o ControlMaster=auto -o ControlPersist=900 "$host" "cd && umask 077 && mkdir -p $name/away $name/tree && tar -xf - -C $name/away && cd $name && pwd" 2> "$folder/said") || none
[[ "$there" =~ ^/[A-Za-z0-9._/-]+$ ]] || none
printf '%s\n' "$sock" > "$folder/sock" && printf '%s\n' "$host" > "$folder/host" && printf '%s\n' "$there" > "$folder/there" && printf '%s\n' "$root" > "$folder/root" || exit 1
if ! tar -czf - -C "$root" --null -T "$folder/files" 2> "$folder/said" | "${link[@]}" "$host" "tar -xzf - -C '$there/tree' && bash '$there/$far' open '$there'" 2>> "$folder/said"; then
    bash "${BASH_SOURCE[0]}" close "$folder"
    none
fi
cat > "$folder/shellcheck" <<'SHIM'
#!/usr/bin/env bash
set -uo pipefail
folder=$(cd "$(dirname "$0")" && pwd) && root=$(cat "$folder/root") && there=$(cat "$folder/there") || exit 2
said=$(for one; do printf '%s\0' "${one#"$root"/}"; done |
    ssh -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ControlPath="$(cat "$folder/sock")" "$(cat "$folder/host")" "bash '$there/away/scripts/cr/shellcheck-away-there.sh' run '$there'")
rc=$?
[ "$rc" -gt 1 ] || jq -ce --arg root "$root/" 'map(.file = $root + .file)' <<< "$said" || exit 2
exit "$rc"
SHIM
chmod +x "$folder/shellcheck" && printf '%s\n' "$host"
