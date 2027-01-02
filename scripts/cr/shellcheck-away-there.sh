#!/usr/bin/env bash
# Usage: shellcheck-away-there.sh open|close <copy> | run <copy> <places> : the far half of shellcheck-away.sh; at most <places> ShellChecks run there at once.
set -uo pipefail
verb=$1 copy=$2
at=$HOME/$copy
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
case "$verb" in
    open)
        find "$HOME" -maxdepth 1 -name '.himmel-shellcheck.*' -mtime +0 -exec rm -rf {} +
        bash "$at/away/scripts/cr/pinned-shellcheck.sh" "$at/away/requirements-shellcheck.txt" > "$at/away/bin" ;;
    close) case "$copy" in .himmel-shellcheck.*) rm -rf "$at" ;; esac ;;
    run)
        places=$3
        shift 3
        cd "$at/tree" && bin=$(cat ../away/bin) || exit 2
        while IFS= read -r -d '' one; do set -- "$@" "$one"; done
        exec python3 -I -c '
import fcntl, os, shutil, subprocess, sys, time
places, slot, *run = sys.argv[1:]
def room():
    return not shutil.which("free") or int(subprocess.check_output(["free", "-g"]).split()[12]) >= 4
start = time.monotonic()
while time.monotonic() < start + 570:
    for n in range(int(places)):
        f = os.open(f"{slot}.{n}", os.O_CREAT | os.O_WRONLY, 0o600)
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            os.close(f)
            continue
        if n == 0 or room():
            os.set_inheritable(f, True)
            os.execv(run[0], run)
        os.close(f)
    time.sleep(0.5 if time.monotonic() < start + 30 else 0.05)
sys.exit(75)
' "$places" "${XDG_CACHE_HOME:-$HOME/.cache}/himmel/shellcheck-slot" "$bin/shellcheck" "$@" < /dev/null ;;
esac
