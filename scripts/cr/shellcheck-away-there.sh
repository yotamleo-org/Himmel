#!/usr/bin/env bash
# Usage: shellcheck-away-there.sh open|close <copy> | run <copy> <places> <seconds> : the far half of shellcheck-away.sh; at most <places> ShellChecks run there at once, and a file waits <seconds> at most.
set -uo pipefail
verb=$1 copy=$2
at=$HOME/$copy
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
case "$verb" in
    open)
        find "$HOME" -maxdepth 1 -name '.himmel-shellcheck.*' -mtime +0 -exec rm -rf {} +
        find "${XDG_CACHE_HOME:-$HOME/.cache}/himmel/"shellcheck-{clean,answers} -type f -mtime +14 -delete 2> /dev/null
        bash "$at/away/scripts/cr/pinned-shellcheck.sh" "$at/away/requirements-shellcheck.txt" > "$at/away/bin" ;;
    close) case "$copy" in .himmel-shellcheck.*) rm -rf "$at" ;; esac ;;
    run)
        places=$3 seconds=$4
        shift 4
        cd "$at/tree" && bin=$(cat ../away/bin) || exit 2
        while IFS= read -r -d '' one; do set -- "$@" "$one"; done
        exec python3 -I ../away/scripts/cr/shellcheck-away-run.py "$places" "$seconds" "$bin/shellcheck" "$@" < /dev/null ;;
esac
