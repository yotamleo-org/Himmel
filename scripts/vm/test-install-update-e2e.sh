#!/usr/bin/env bash
# Promise: install-update-e2e.sh starts nothing without a place, refuses a used machine, and is red when a stage fails; no machine is reached.
# Usage: bash scripts/vm/test-install-update-e2e.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
mkdir -p "$ROOT" || exit 1
WORK="$(mktemp -d "$ROOT/install-update-e2e-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" TMPDIR="$WORK" GIT_CONFIG_NOSYSTEM=1
unset GIT_CONFIG_GLOBAL
mkdir -p "$HOME" "$WORK/bin"
printf '[user]\n\tname = t\n\temail = t@example.invalid\n[init]\n\tdefaultBranch = main\n' >"$HOME/.gitconfig"

fails=0 passes=0
row() {
    local text="$1"; shift
    if "$@"; then echo "PASS $text"; passes=$((passes + 1)); else echo "FAIL $text"; printf '%s\n' "${out:-}" | sed 's/^/    /'; fails=$((fails + 1)); fi
}
has() { grep -qF -- "$1" <<<"$out"; }
lacks() { ! has "$1"; }

SRC="$WORK/src"
git init -q "$SRC"
mkdir -p "$SRC/scripts/himmelctl"
echo one >"$SRC/scripts/himmelctl/bin.js"
git -C "$SRC" add -A
git -C "$SRC" commit -qm one
git -C "$SRC" tag v1.0.0
git -C "$SRC" commit -qm two --allow-empty
git -C "$SRC" update-ref refs/remotes/origin/main HEAD

cat >"$WORK/bin/ssh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$TMPDIR/ssh.calls"
case "$*" in *tar\ -xf*) cat >"$TMPDIR/sent.tar" ;; *) cat >/dev/null ;; esac
case "$*" in *guest.sh*) exit "${SSH_GUEST_RC:-0}" ;; esac
STUB
cat >"$WORK/places.sh" <<'STUB'
#!/usr/bin/env bash
[ -z "${PLACES_RC:-}" ] || exit "$PLACES_RC"
echo '{"kind":"ssh","ssh":"u@h","port":2200}'
STUB
chmod +x "$WORK/bin/ssh"
git -C "$SRC" remote add origin "$SRC"

host() {
    rm -f "$WORK/ssh.calls"
    out="$(cd "$SRC" && PATH="$WORK/bin:$PATH" INSTALL_UPDATE_E2E_PLACES="$WORK/places.sh" bash "$HERE/install-update-e2e.sh" "$@" 2>&1)"
    rc=$?
}

PLACES_RC=3 host
row "no place set: exit 2" test "$rc" -eq 2
row "no place set: it says what to set" has 'Add {"kind":"ssh"'
row "no place set: nothing is started" test ! -e "$WORK/ssh.calls"

host
row "a green guest is green" test "$rc" -eq 0
row "nothing is removed on the machine before the guest's own check" test "$(grep -c 'rm ' "$WORK/ssh.calls")" -eq 0
row "the guest gets the commit and the old release" grep -qF "guest.sh $(git -C "$SRC" rev-parse HEAD) $(git -C "$SRC" rev-parse v1.0.0)" "$WORK/ssh.calls"
row "the port of the entry is used" grep -qF -- "-p 2200" "$WORK/ssh.calls"
SSH_GUEST_RC=1 host
row "a failing stage is red" test "$rc" -eq 1
SSH_GUEST_RC=255 host
row "a lost machine is no verdict" test "$rc" -eq 3
host --from HEAD v1.0.0
row "an old ref that is not behind the commit is refused" test "$rc" -eq 2
host --from HEAD HEAD
row "an old ref equal to the commit is refused" test "$rc" -eq 2

STUBS="$WORK/stubs"
mkdir -p "$STUBS"
cat >"$STUBS/node" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *" $STUB_FAILS"*) exit 1 ;;
    *"install --scope project"*)
        mkdir -p .git/hooks; printf '#!/bin/sh\necho "%s"\nexit 1\n' "$STUB_REFUSAL" >.git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
        printf '#!/bin/sh\nexit 0\n' >"$HOME/.local/bin/himmel"; chmod +x "$HOME/.local/bin/himmel" ;;
    *uninstall*) [ "$STUB_FAILS" = leftover ] || rm -f "$HOME/.local/bin/himmel" ;;
esac
STUB
for tool in claude jq python3 gitleaks shfmt; do printf '#!/bin/sh\nexit 0\n' >"$STUBS/$tool"; done
chmod +x "$STUBS/"*

guest() {
    local g="$WORK/machine"
    rm -rf "$g" && mkdir -p "$g/.local/bin" "$g/himmel-e2e"
    cp "$STUBS/"* "$g/.local/bin/"
    cp "$HERE/install-update-e2e-guest.sh" "$g/himmel-e2e/guest.sh"
    printf '[user]\n\tname = t\n\temail = t@example.invalid\n' >"$g/.gitconfig"
    [ -z "${USED:-}" ] || mkdir -p "$g/$USED"
    out="$(HOME="$g" PATH=/usr/bin:/bin CLAUDE_CONFIG_DIR="${CONFIG_DIR:-}" STUB_REFUSAL="${STUB_REFUSAL-ERROR: Committing directly on 'main' is not allowed.}" STUB_FAILS="${1:-nothing}" bash "$g/himmel-e2e/guest.sh" "$(git -C "$SRC" rev-parse HEAD)" "$(git -C "$SRC" rev-parse v1.0.0)" "$SRC" 2>&1)"
    rc=$?
}

USED=.himmel guest
row "a machine with Himmel on it is refused" test "$rc" -eq 2
row "a refused machine runs no stage" lacks "=== STAGE"

CONFIG_DIR=/elsewhere guest
row "a machine with CLAUDE_CONFIG_DIR set is refused" test "$rc" -eq 2

guest
row "a guest where every step works is green" test "$rc" -eq 0

STUB_REFUSAL="hook crashed" guest
row "a commit refused for another reason is red" has "CHECK FAIL fresh: a commit on main is refused"

guest "status"
row "a failing status is red" test "$rc" -eq 1
row "it names the failed check" has "CHECK FAIL fresh: status"
row "the update stage still runs" has "CHECK ok   update: himmel update"
row "the home folder is listed" has "--- home folder, old version -> updated"
row "the updated install is uninstalled" has "CHECK ok   update: uninstall after the update"

guest leftover
row "an uninstall that leaves the command is red" test "$rc" -eq 1
row "it names what was left" has "CHECK FAIL update: no himmel command is left"

echo "test-install-update-e2e: $passes passed, $fails failed"
[ "$fails" -eq 0 ]
