#!/usr/bin/env bash
# The far half of shellcheck-away.sh: open, run or close the copy in <folder>. At most four ShellChecks run there at once.
set -uo pipefail
verb=$1 at=$2
shift 2
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
case "$verb" in
    open) bash "$at/away/pinned.sh" "$at/away/requirements.txt" > "$at/away/bin" ;;
    close) case "$at" in "$HOME"/.himmel-shellcheck.??????) rm -rf "$at" ;; esac ;;
    run)
        cd "$at" && bin=$(cat away/bin) || exit 2
        while IFS= read -r -d '' one; do set -- "$@" "$one"; done
        slot="${XDG_CACHE_HOME:-$HOME/.cache}/himmel/shellcheck-slot.$((RANDOM % 4))"
        if command -v lockf > /dev/null; then exec lockf -k -t 600 "$slot" "$bin/shellcheck" "$@" < /dev/null; fi
        exec flock -w 600 "$slot" "$bin/shellcheck" "$@" < /dev/null ;;
esac
