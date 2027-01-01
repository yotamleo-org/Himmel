#!/usr/bin/env bash
# Usage: shellcheck-away.sh open <new folder> | close <folder>, from the top of a checkout.
# open copies the tracked shell files of the checkout to the first other machine in ~/.himmel/machines.json and puts a `shellcheck`
# into <folder> that runs there, with the version GitHub is pinned to. It prints the machine. close removes the copy.
# Exit: 0 ready, 1 that machine gave no answer (the reason is the last line on stderr), 2 usage, 3 no other machine is set.
set -uo pipefail
verb=${1:-} folder=${2:-}
case "$verb:$folder" in open:/* | close:/*) ;; *) echo "usage: shellcheck-away.sh open|close </absolute/folder>" >&2; exit 2 ;; esac
sock=$HOME/.himmel/state/shellcheck.$$
[ "$verb" = open ] || sock=$(cat "$folder/sock" 2> /dev/null) || exit 0
link=(ssh -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ControlPath="$sock")
if [ "$verb" = close ]; then
    host=$(cat "$folder/host") && there=$(cat "$folder/there") || exit 1
    "${link[@]}" "$host" "bash '$there/away/there.sh' close '$there'" < /dev/null
    "${link[@]}" -O exit "$host" 2> /dev/null
    rm -f "$folder/sock"
    exit 0
fi
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) && root=$(git rev-parse --show-toplevel) || exit 2
registry=${HIMMEL_MACHINES_CONFIG:-$HOME/.himmel/machines.json}
[ -f "$registry" ] || exit 3
host=$(jq -r '[.machines[] | select(.enabled and ((.sshAlias // "localhost") != "localhost") and ((.capabilities // []) | index("shell"))) | .sshAlias][0] // empty' "$registry") ||
    { echo "$registry cannot be read" >&2; exit 1; }
[ -n "$host" ] || exit 3
[[ "$host" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || { echo "the machine name in $registry is not a plain ssh name" >&2; exit 1; }
skip=()
for end in md json jsonl ts tsx js mjs cjs py go yml yaml toml tsv csv txt svg png jpg gif webp ico css html sql lock log sum mod webm mp4 pdf ttf woff2 tla patch diff gz map out; do skip+=(":(exclude)*.$end"); done
if ! { mkdir -p "$folder/away" "${sock%/*}" && cp "$here/shellcheck-away-there.sh" "$folder/away/there.sh" && cp "$here/../ci/pinned-shellcheck.sh" "$folder/away/pinned.sh" &&
        cp "$here/../../.github/ci-image/requirements-shellcheck.txt" "$folder/away/requirements.txt" &&
        git -C "$root" ls-files -z -- "${skip[@]}" > "$folder/files"; }; then
    echo "the shell files cannot be listed" >&2
    exit 1
fi
none() { echo "$host gives no ShellCheck: $(grep . "$folder/said" | tail -n 1 | cut -c1-200)" >&2; exit 1; }
there=$(tar -cf - -C "$folder" away | "${link[@]}" -o ControlMaster=auto -o ControlPersist=900 "$host" "d=\$(mktemp -d \"\$HOME/.himmel-shellcheck.XXXXXX\") && tar -xf - -C \"\$d\" && echo \"\$d\"" 2> "$folder/said") &&
    [[ "$there" =~ ^/[A-Za-z0-9._/-]+$ ]] || none
printf '%s\n' "$sock" > "$folder/sock" && printf '%s\n' "$host" > "$folder/host" && printf '%s\n' "$there" > "$folder/there" && printf '%s\n' "$root" > "$folder/root" || exit 1
if ! tar -czf - -C "$root" --null -T "$folder/files" 2> "$folder/said" | "${link[@]}" "$host" "tar -xzf - -C '$there' && bash '$there/away/there.sh' open '$there'" 2>> "$folder/said"; then
    bash "${BASH_SOURCE[0]}" close "$folder"
    none
fi
cat > "$folder/shellcheck" <<'SHIM'
#!/usr/bin/env bash
set -uo pipefail
folder=$(cd "$(dirname "$0")" && pwd) && root=$(cat "$folder/root") && there=$(cat "$folder/there") || exit 2
said=$(for one; do printf '%s\0' "${one#"$root"/}"; done | ssh -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ControlPath="$(cat "$folder/sock")" "$(cat "$folder/host")" "bash '$there/away/there.sh' run '$there'")
rc=$?
[ "$rc" -gt 1 ] || jq -c --arg root "$root/" 'map(.file = $root + .file)' <<< "$said" || exit 2
exit "$rc"
SHIM
chmod +x "$folder/shellcheck" && printf '%s\n' "$host"
