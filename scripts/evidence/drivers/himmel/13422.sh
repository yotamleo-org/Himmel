#!/usr/bin/env bash
# evidence: a judge's signed NO-GO of 300 KB is imported for its PR like a short one, and a record with no ruling or one that cannot be opened is still refused.
# not-shown: the chance failure of a short record on a busy machine; the long record is larger than a pipe holds (https://man7.org/linux/man-pages/man7/pipe.7.html) and forces the same broken pipe every time
# verify: fix
# mutate: scripts/lib/go-gate.sh::p && NF { print; d = 1 }
set -u

setup() { echo "setup: $1"; exit 2; }
[ -f scripts/lib/go-gate.sh ] || setup "go-gate.sh is absent"
# shellcheck source=scripts/lib/go-gate.sh
. scripts/lib/go-gate.sh || setup "cannot load go-gate.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-13422.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home"
mkdir -p "$HOME/.config/himmel" "$w/v/q" || setup "no fixture folders"
printf '%064d\n' 1 > "$(go_key_file)" || setup "no fixture key"

head="$(printf '%040d' 1)"
long="$(awk 'BEGIN { for (i = 0; i < 4000; i++) printf "Evidence line %04d, long enough to make the record far larger than any pipe holds.\n", i }')"
[ "${#long}" -gt 300000 ] || setup "the long text is too short"
record() {
    local text mac
    text="$(printf '## Verdict\n\n%s\n\nbranch: feat/%s\n\n%s' "$2" "$1" "$3")"
    mac="$(printf '%s\n' "$text" | go_verdict_mac scope q "$1")" && [ -n "$mac" ] || setup "cannot sign $1"
    printf '%s\nmac: %s\n' "$text" "$mac" > "$w/v/q/$1.md" || setup "cannot write $1"
}
record short "**NO-GO** for head \`$head\`." "Evidence."
record long "**NO-GO** for head \`$head\`." "$long"
record unruled "No ruling yet." "$long"

bad=""
row() {
    local want="$1" name="$2" rc=0 file=no got
    go_import_branch_nogos "$w/v" 7 "feat/$name" scope "" "$w/v/q/$name.md" 2>/dev/null || rc=$?
    [ ! -e "$w/v/q/import-pr7-$name.md" ] || file=yes
    case "$rc $file" in
        "0 yes") got=imported ;;
        [1-9]*" no") got=refused ;;
        *) got="neither (code $rc, file $file)" ;;
    esac
    echo "   $name: $got"
    [ "$got" = "$want" ] || bad="$bad $name"
}
echo "== import one branch NO-GO at a time for PR 7"
row imported short
row imported long
echo "== records that must stay refused"
row refused unruled
row refused absent

if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: wrong answer for:$bad"
exit 1
