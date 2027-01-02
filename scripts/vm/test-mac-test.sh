#!/usr/bin/env bash
# Promise: a Mac test goes to a rented Mac only when a run has waited 15 minutes on the own Mac, and to the own Mac when none can be rented.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(mktemp -d "${TMPDIR:-$HOME}/mac-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/vm/boat"
cp "$HERE/mac-test.sh" "$W/vm/"
cat >"$W/bin/ssh" <<'S'
#!/usr/bin/env bash
case "$*" in
    *" --list") cat "$W/line" ;;
    *) printf '%s\n' "$*" >>"$W/calls"; exit 7 ;;
esac
S
cat >"$W/vm/boat/boat-pool.sh" <<'S'
printf 'rented %s\n' "$*" >>"$W/calls"
exit "$(cat "$W/rented-rc")"
S
chmod +x "$W/bin/ssh"
export W PATH="$W/bin:$PATH"
fails=0
row() {
    local name=$1 rented_rc=$2 want_rc=$3 want_calls=$4 rc
    cat >"$W/line"
    echo "$rented_rc" >"$W/rented-rc"
    : >"$W/calls"
    bash "$W/vm/mac-test.sh" my-mac bin/mac-run.py 'bash a b.sh' -- --billed --worktree /wt -- /bin/bash t.sh 2>"$W/err"
    rc=$?
    if [ "$rc" = "$want_rc" ] && [ "$(cat "$W/calls")" = "$want_calls" ]; then echo "PASS $name"; else echo "FAIL $name: rc $rc, calls: $(cat "$W/calls" "$W/err")"; fails=$((fails + 1)); fi
}
rented='rented run --mac --billed --worktree /wt -- /bin/bash t.sh'
own='-n my-mac /usr/bin/python3 bin/mac-run.py --auto bash\ a\ b.sh'

row "an empty line: the own Mac, and its exit code" 0 7 "$own" </dev/null
row "a wait just under 15 minutes: the own Mac" 0 7 "$own" <<<'waits      899 s  T-1  bash x'
row "a wait of 15 minutes: a rented Mac" 0 0 "$rented" <<<'waits      900 s  T-1  bash x'
row "a red test on the rented Mac stays red and runs once" 1 1 "$rented" <<<'waits      900 s  T-1  bash x'
row "no Mac to rent: the own Mac" 125 7 "$rented
$own" <<<'waits      900 s  T-1  bash x'
row "a long run is no wait" 0 7 "$own" <<<'runs      5000 s  T-1  bash x'
row "a run that waits for its own ticket does not count" 0 7 "$own" <<'L'
runs      2000 s  T-1  bash x
waits     1900 s  T-1  bash y
L

echo "mac-test: $fails failed"
[ "$fails" = 0 ]
