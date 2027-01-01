#!/usr/bin/env bash
# Usage: shellcheck-away-there.sh open|run|close <copy> : the far half of shellcheck-away.sh; at most six ShellChecks run there at once.
set -uo pipefail
verb=$1 at=$2
shift 2
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
case "$verb" in
    open)
        find "$HOME" -maxdepth 1 -name '.himmel-shellcheck.*' -mtime +0 -exec rm -rf {} +
        bash "$at/away/scripts/cr/pinned-shellcheck.sh" "$at/away/.github/ci-image/requirements-shellcheck.txt" > "$at/away/bin" ;;
    close) case "$at" in "$HOME"/.himmel-shellcheck.*) rm -rf "$at" ;; esac ;;
    run)
        cd "$at/tree" && bin=$(cat ../away/bin) || exit 2
        while IFS= read -r -d '' one; do set -- "$@" "$one"; done
        slot="${XDG_CACHE_HOME:-$HOME/.cache}/himmel/shellcheck-slot"
        if command -v lockf > /dev/null; then
            for ((i = 0; i < 600; i++)); do
                for n in 0 1 2 3 4 5; do
                    lockf -k -s -t 0 "$slot.$n" "$bin/shellcheck" "$@" < /dev/null
                    rc=$?
                    [ "$rc" = 75 ] || exit "$rc"
                done
                sleep 1
            done
            exit 75
        fi
        # shellcheck source=scripts/lib/prim.sh
        . ../away/scripts/lib/prim.sh && with_lock "$slot.$((RANDOM % 6))" "$bin/shellcheck" "$@" < /dev/null ;;
esac
