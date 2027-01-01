#!/usr/bin/env bash
# Usage: shellcheck-away-there.sh open|run|close <copy> : the far half of shellcheck-away.sh; at most four ShellChecks run there at once.
set -uo pipefail
verb=$1 at=$2
shift 2
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
case "$verb" in
    open)
        find "$HOME" -maxdepth 1 -name '.himmel-shellcheck.*' -mtime +0 -exec rm -rf {} +
        bash "$at/away/scripts/ci/pinned-shellcheck.sh" "$at/away/.github/ci-image/requirements-shellcheck.txt" > "$at/away/bin" ;;
    close) case "$at" in "$HOME"/.himmel-shellcheck.*) rm -rf "$at" ;; esac ;;
    run)
        cd "$at" && bin=$(cat away/bin) || exit 2
        while IFS= read -r -d '' one; do set -- "$@" "$one"; done
        slot="${XDG_CACHE_HOME:-$HOME/.cache}/himmel/shellcheck-slot.$((RANDOM % 4))"
        if command -v lockf > /dev/null; then exec lockf -k -t 600 "$slot" "$bin/shellcheck" "$@" < /dev/null; fi
        # shellcheck source=scripts/lib/prim.sh
        . away/scripts/lib/prim.sh && with_lock "$slot" "$bin/shellcheck" "$@" < /dev/null ;;
esac
