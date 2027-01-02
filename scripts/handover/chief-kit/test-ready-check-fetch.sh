#!/usr/bin/env bash
# Promise: ready-check fetches main and an absent PR head itself, tries again, never waits past its limit, and says in git's own words why a fetch failed, without a password.
# shellcheck disable=SC2015,SC2034,SC2153,SC2154
KP=HIMMEL
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

PW_ORIGIN="$tmp/pw-origin.git"
PW_SEED="$tmp/pw-seed"
PW_N=0
PW_HEAD=""
PW_RUN=""
git init -q --bare "$PW_ORIGIN"
git -C "$PW_ORIGIN" symbolic-ref HEAD refs/heads/main
git init -q -b main "$PW_SEED"
git -C "$PW_SEED" config user.email t@example.com
git -C "$PW_SEED" config user.name tester
git -C "$PW_SEED" remote add origin "$PW_ORIGIN"
pw_w() { mkdir -p "$(dirname "$PW_SEED/$1")"; printf '%b' "$2" > "$PW_SEED/$1"; }
pw_w README.md 'readme\n'
git -C "$PW_SEED" add -A
git -C "$PW_SEED" commit -q -m "chore: base"
PW_BASE=$(git -C "$PW_SEED" rev-parse HEAD)
git -C "$PW_SEED" push -q origin HEAD:refs/heads/main

pw_clone() {
    PW_N=$((PW_N + 1))
    PW_RUN="$tmp/pw-run-$PW_N"
    git clone -q --no-local "$PW_ORIGIN" "$PW_RUN"
}
pw_pr() {
    git -C "$PW_SEED" add -A
    git -C "$PW_SEED" commit -q -m "feat(x): [$KP-100] change $PW_N"
    PW_HEAD=$(git -C "$PW_SEED" rev-parse HEAD)
    [ "${1:-}" = nopublish ] || git -C "$PW_SEED" push -q -f origin "HEAD:refs/pull/$PR/head"
    git -C "$PW_SEED" reset -q --hard "$PW_BASE"
    pw_clone
}
pw_absent() { git -C "$PW_RUN" cat-file -e "$PW_HEAD^{commit}" 2>/dev/null && echo present || echo absent; }
pw_run() {
    local keep_repo="$REPO" keep_sha="$SHA"
    REPO="$PW_RUN"; SHA="$PW_HEAD"; STUB_HEAD="$PW_HEAD"
    : > "$GH_LOG"
    rc=0
    out=$(run) || rc=$?
    REPO="$keep_repo"; SHA="$keep_sha"; unset STUB_HEAD
}
PW_REAL_GIT=$(command -v git)

COV='## Ticket coverage\n- ask one: done\n'
RUN_FLAGS="--observe --contract no"
pw_plain() { pw_w README.md 'more\n'; }

pw_plain; pw_pr
check "the head is absent locally" "$(pw_absent)" absent
STUB_BODY="$COV" pw_run
contains "an absent head is fetched and judged" "$out" "[PASS] 20."
check "the check fetched the head itself" "$(pw_absent)" present

pw_w README.md 'never published\n'; pw_pr nopublish
STUB_BODY="$COV" pw_run
contains "a fetch that works without the head says so" "$out" "fetched, but the pull request head does not hold it"
notcontains "an unfetchable head never passes" "$out" "[PASS] 20."

if [ -n "${_TIMEOUT_BIN:-$(command -v timeout || command -v gtimeout)}" ]; then
    pw_real_sleep=$(command -v sleep)
    mkdir -p "$tmp/fetchshim" "$tmp/hangshim"
    pw_real_timeout=$(command -v timeout || command -v gtimeout)
    mkdir -p "$tmp/boundshim" "$tmp/slowshim" "$tmp/credshim" "$tmp/lateshim"
    printf '#!/usr/bin/env bash\ncase " $* " in *"refs/heads/main:"*) exec %s 600 ;; esac\nexec %s "$@"\n' "$pw_real_sleep" "$PW_REAL_GIT" > "$tmp/hangshim/git"
    printf '#!/usr/bin/env bash\ncase " $* " in *" fetch "*"refs/heads/main:"*) %s 1 ;; *" fetch "*"refs/pull/"*) exec %s 600 ;; esac\nexec %s "$@"\n' "$pw_real_sleep" "$pw_real_sleep" "$PW_REAL_GIT" > "$tmp/slowshim/git"
    printf '#!/usr/bin/env bash\ncase " $* " in *" fetch "*) [ -e %q ] || { : > %q; echo "fatal: first fault" >&2; exit 128; }; echo "fatal: unable to access https://u:pw@hidden/tail@h.invalid/x" >&2; exit 128 ;; esac\nexec %s "$@"\n' "$tmp/credshim.seen" "$tmp/credshim.seen" "$PW_REAL_GIT" > "$tmp/credshim/git"
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %s "$@"\n' "$tmp/bounds.log" "$pw_real_timeout" > "$tmp/boundshim/timeout"
    printf '#!/usr/bin/env bash\ncase "$*" in *ready-check-fetch*) %s 1.1 ;; esac\nexec %s "$@"\n' "$pw_real_sleep" "$(command -v mktemp)" > "$tmp/lateshim/mktemp"
    printf '#!/usr/bin/env bash\n' > "$tmp/fetchshim/sleep"
    chmod +x "$tmp/fetchshim/sleep" "$tmp/hangshim/git" "$tmp/slowshim/git" "$tmp/credshim/git" "$tmp/boundshim/timeout" "$tmp/lateshim/mktemp"
    pw_lock() {
        pw_plain; pw_pr
        git -C "$PW_SEED" commit -q --allow-empty -m "chore: main moves"
        PW_BASE=$(git -C "$PW_SEED" rev-parse HEAD)
        git -C "$PW_SEED" push -q origin HEAD:refs/heads/main
        PW_LOCK="$PW_RUN/.git/refs/remotes/origin/main.lock"
        mkdir -p "${PW_LOCK%/*}"
        : > "$PW_LOCK"
    }
    pw_lock
    printf '#!/usr/bin/env bash\n[ ! /dev/stdout -ef /dev/null ] || exec %q "$@"\nrm -f %q\n' "$pw_real_sleep" "$PW_LOCK" > "$tmp/fetchshim/sleep"
    PATH="$tmp/fetchshim:$PATH" STUB_BODY="$COV" pw_run
    contains "13745 a lock released after the first try: the fetch is tried again and passes" "$out" "[PASS] 20."
    notcontains "13745 a released lock leaves no fetch failure" "$out" "cannot fetch"
    pw_lock
    printf "#!/usr/bin/env bash\n[ ! /dev/stdout -ef /dev/null ] || exec %q \"\$@\"\ncase \"\$1\" in 1|2) echo \"\$1\" >> %q ;; *) exec %q \"\$@\" ;; esac\n" "$pw_real_sleep" "$tmp/pauses.log" "$pw_real_sleep" > "$tmp/fetchshim/sleep"
    : > "$tmp/pauses.log"
    PATH="$tmp/fetchshim:$PATH" STUB_BODY="$COV" pw_run
    contains "13745 a lock held for good is refused with git's own words" "$out" "[WARN] 20. conflicts unknown (cannot fetch origin/main: error: cannot lock ref"
    notcontains "13745 a lock held for good never passes item 20" "$out" "[PASS] 20."
    check "13745 a lock held for good is tried three times, with two pauses" "$(tr '\n' ' ' < "$tmp/pauses.log")" "1 2 "
    pw_plain; pw_pr
    PATH="$tmp/hangshim:$PATH" READY_CHECK_FETCH_LIMIT=1 STUB_BODY="$COV" pw_run
    contains "13745 a fetch that never ends is stopped and the row says so" "$out" "cannot fetch origin/main: timed out, limit 1 s"
    pw_plain; pw_pr
    : > "$tmp/bounds.log"
    PATH="$tmp/boundshim:$tmp/lateshim:$PATH" STUB_BODY="$COV" pw_run
    check "13745 the first try of the first fetch gets the whole 25 s" "$(grep -m1 ' git fetch ' "$tmp/bounds.log" | cut -d' ' -f1-3)" "-k 5 25"
    pw_plain; pw_pr
    : > "$tmp/bounds.log"
    PATH="$tmp/boundshim:$tmp/slowshim:$PATH" READY_CHECK_FETCH_LIMIT=8 STUB_BODY="$COV" pw_run
    contains "13745 a head that never answers after a slow main is refused as timed out" "$out" "cannot fetch PR head $PW_HEAD: timed out, limit 8 s"
    check "13745 the head's fetch gets only what main left" "$(grep ' git fetch .*refs/pull/' "$tmp/bounds.log" | head -n1 | cut -d' ' -f3 | grep -cx '[1-7]')" "1"
    pw_plain; pw_pr
    : > "$tmp/bounds.log"
    PATH="$tmp/boundshim:$tmp/lateshim:$tmp/credshim:$tmp/fetchshim:$PATH" READY_CHECK_FETCH_LIMIT=99 STUB_BODY="$COV" pw_run
    contains "13745 a password in an address is left out" "$out" "https://h.invalid/x"
    notcontains "13745 no part of that password is printed" "$out" "hidden"
    contains "13745 two different failures are both shown" "$out" "first try: fatal: first fault"
    check "13745 the test setting cannot raise the limit" "$(grep -m1 ' git fetch ' "$tmp/bounds.log" | cut -d' ' -f1-3)" "-k 5 25"
else
    echo "SKIP - 13745 fetch rows: no timeout binary"
fi

if [ "$fails" -eq 0 ]; then
    echo "all passed"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
