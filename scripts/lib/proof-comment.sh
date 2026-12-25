#!/usr/bin/env bash
# scripts/lib/proof-comment.sh - put one live proof result on its ticket as the
# machine-readable line a gate reads by owed row id:
#   PROOF <row-id> PASS|FAIL <YYYY-MM-DD> <artifact>  (or OVERTAKEN <YYYY-MM-DD> ruled-by=<who>: <ruling>)
#
# Usage: proof-comment.sh <KEY> <row-id> PASS|FAIL <YYYY-MM-DD> <artifact>  (or OVERTAKEN <YYYY-MM-DD> <who> <ruling>)
#
# <row-id> is an owed row id (o1, o2, ...); <artifact> is one word (a path or doc:line, letters,
# digits and . _ / : # @ = + , % ~ -). The comment is read back from the ticket before the call
# succeeds, and a line already there is not posted twice, so a retry never duplicates it.
# OWE_JIRA_CLI replaces the Jira CLI (tests); by default it is the anchor checkout's
# scripts/jira/dist/index.js.
#
# Exit codes: 0 the line is on the ticket, 2 usage or a refused value, 5 the comment could not
# be read, posted or found again.
#
# Platform guard: POSIX bash 3.2+.
set -u

want=5
[ "${3:-}" != OVERTAKEN ] || want=6
if [ "$#" -ne "$want" ]; then
    echo "usage: proof-comment.sh <KEY> <row-id> PASS|FAIL <YYYY-MM-DD> <artifact> | <KEY> <row-id> OVERTAKEN <YYYY-MM-DD> <who> <ruling>" >&2
    exit 2
fi
KEY="$1"; ROW="$2"; RESULT="$3"; DAY="$4"; ART="$5"
[[ $KEY =~ ^[A-Za-z][A-Za-z0-9]*-[0-9]+$ ]] || { echo "proof-comment: '$KEY' is not a ticket key" >&2; exit 2; }
[[ $ROW =~ ^o[1-9][0-9]*$ ]] || { echo "proof-comment: '$ROW' is not an owed row id (o1, o2, ...)" >&2; exit 2; }
case "$RESULT" in PASS|FAIL|OVERTAKEN) ;; *) echo "proof-comment: the result is PASS, FAIL or OVERTAKEN, not '$RESULT'" >&2; exit 2 ;; esac
[[ $DAY =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "proof-comment: '$DAY' is not a YYYY-MM-DD date" >&2; exit 2; }
if [ "$RESULT" = OVERTAKEN ]; then
    case "$5$6" in *[[:cntrl:]]*) echo "proof-comment: who ruled and the ruling are one line with no control character" >&2; exit 2 ;; esac
    [[ $5 =~ [^[:space:]] && $6 =~ [^[:space:]] ]] || { echo "proof-comment: OVERTAKEN needs who ruled and the ruling text" >&2; exit 2; }
    LINE="PROOF $ROW $RESULT $DAY ruled-by=$5: $6"
else
    [[ $ART =~ ^[A-Za-z0-9._/:#@=+,%~-]+$ ]] || { echo "proof-comment: the artifact is one word (a path or doc:line), not '$ART'" >&2; exit 2; }
    LINE="PROOF $ROW $RESULT $DAY $ART"
fi

# shellcheck source=scripts/lib/jira-cli-path.sh
. "$(dirname "${BASH_SOURCE[0]}")/jira-cli-path.sh"
jira_cli_path >/dev/null || { echo "proof-comment: no Jira CLI to post $LINE on $KEY" >&2; exit 5; }
jira() { jira_cli_run "$KEY" "$@"; }

pattern="(^|[[:space:]])$(printf '%s' "$LINE" | sed 's/[][\.*^$+?(){}|/]/\\&/g')([[:space:]]|\$)"
present() {
    local seen
    if ! seen="$(jira comments "$KEY")"; then return 2; fi
    if [ "$RESULT" = OVERTAKEN ]; then grep -Fxq -- "$LINE" <<< "$seen"; return; fi
    seen="$(sed '/^PROOF o[0-9]* OVERTAKEN /d' <<< "$seen")" || return 2
    grep -Eq -- "$pattern" <<< "$seen"
}
post() {
    local dir rc
    [ "$RESULT" = OVERTAKEN ] || { jira comment "$KEY" "$LINE"; return; }
    # shellcheck source=scripts/lib/prim.sh
    . "$(dirname "${BASH_SOURCE[0]}")/prim.sh" || return 1
    dir="$(tmpdir)" || return 1
    jq -n --arg t "$LINE" '{type: "doc", version: 1, content: [{type: "paragraph", content: [{type: "text", text: $t}]}]}' > "$dir/adf.json" \
        && jira comment "$KEY" --adf-file "$dir/adf.json"
    rc=$?
    rm -rf "$dir"
    return "$rc"
}

present; rc=$?
[ "$rc" -ne 2 ] || { echo "proof-comment: cannot read the comments of $KEY" >&2; exit 5; }
if [ "$rc" -ne 0 ]; then
    post >/dev/null 2>&1 || { echo "proof-comment: the comment on $KEY was refused: $LINE" >&2; exit 5; }
    present || { echo "proof-comment: $LINE is not on $KEY after the post" >&2; exit 5; }
fi
echo "proof-comment: $KEY carries: $LINE"
