#!/usr/bin/env bash
# Promise: a file pattern read after a cd: proven harmless with the folder's written-out
# value, still refused where a secret file could match or the folder is unknown.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 1
SCRATCH=$(tmpdir) || exit 1
trap 'rm -rf "$SCRATCH"' EXIT
unset READ_SECRETS_OK CDPATH
export HOME="$SCRATCH/home"
mkdir -p "$HOME/plain" "$SCRATCH/plain" "$SCRATCH/secret"
touch "$HOME/plain/a.sh" "$SCRATCH/plain/a.sh" "$SCRATCH/plain/b.md" "$SCRATCH/plain/c.json" "$SCRATCH/secret/a.sh" "$SCRATCH/secret/.env"
P=$SCRATCH/plain S=$SCRATCH/secret
FAILED=0
ROWS=0

if ! command -v shfmt >/dev/null 2>&1; then
    echo "SKIP: shfmt is not installed, so the guard proves nothing"
    exit 0
fi

row() {
    local want=$1 rc
    ROWS=$((ROWS + 1))
    jq -cn --arg c "$2" '{tool_name:"Bash",tool_input:{command:$c}}' >"$SCRATCH/call.json"
    (cd "$SCRATCH" && bash "$HERE/block-read-secrets.sh" <"$SCRATCH/call.json" >/dev/null 2>"$SCRATCH/err")
    rc=$?
    if [ "$rc" = "$want" ]; then
        echo "PASS rc=$rc: $2"
    else
        echo "FAIL wanted $want, got $rc: $2 - $(head -n 1 "$SCRATCH/err")"
        FAILED=$((FAILED + 1))
    fi
}

row 0 "Q=$P; cd \$Q && grep -n word *.sh"
row 0 "Q=$P"$'\ncd "$Q"\nhead -3 *'
row 0 "Q=$P && cd \${Q} && cat *"
row 0 "D=$SCRATCH; W=\$D/plain; cd \$W; cat *"
row 0 "Q=~/plain; cd \$Q; cat *"
row 0 "cd $P && head *.{md,json}"
row 0 "cd $P && grep -rn --include=*.sh word ."
row 0 "cd $P && grep -rn --include=*.sh word *"
row 0 "cd $P && cat *; echo \"rc=\$?\""
row 0 "cd $P; for f in a b; do echo \"== \$f\"; done; grep x *"
row 0 "cd $P; n=\$(ls); cat \$n; cat *"

row 2 "Q=$S; cd \$Q && cat *"
row 2 "Q=$S; cd \$Q && cat .e*"
row 2 "D=$SCRATCH; W=\$D/secret; cd \$W; cat *"
row 2 "cd \$X; cat *"
row 2 "cd \$Q && cat *; Q=$P"
row 2 "Q=$P; Q=$S; cd \$Q && cat *"
row 2 "Q=$P; Q+=/../secret; cd \$Q; cat *"
row 2 "Q=$P; read Q; cd \$Q && cat *"
row 2 "Q=$P; unset Q; cd \$Q; cat *"
row 2 "REPLY=$P; read; cd \$REPLY; cat *"
row 2 "OPTARG=$P; getopts a: o; cd \$OPTARG; cat *"
row 2 "Q=$P; export Q=$S; cd \$Q; cat *"
row 2 "Q=$P; printf -v Q %s $S; cd \$Q; cat *"
row 2 "Q=$P; eval \"Q=$S\"; cd \$Q; cat *"
row 2 "Q=$P; : \${Q:=$S}; cd \$Q; cat *"
row 2 "Q=$P; cd \${Q:-$S}; cat *"
row 2 "Q=$P; for Q in $S; do cd \$Q; cat *; done"
row 2 "f() { Q=$S; }; Q=$P; f; cd \$Q; cat *"
row 2 "true || Q=$P; cd \$Q; cat *"
row 2 "(Q=$P); cd \$Q; cat *"
row 2 "Q=$P true; cd \$Q; cat *"
row 2 "Q=$P & cd \$Q; cat *"
row 2 "HOME=$S; Q=~/x; cd \$Q; cat *"
row 2 "Q=$P; cd \$Q\$X; cat *"
row 2 "Q=$P; cd \$Q; cat ../secret/*"
row 2 "Q=$P; bash -c 'cd \$Q; cat *'"
row 2 "cd $P; cat \$X/*"
row 2 "n=\$(printf a.sh); cd $P && cat \"\$n\" *"
row 2 "cd $P; cat * \${X:-.e*}"
row 2 "cd $P; cat * < \$X*"
row 2 "cd $P; cat * \$(cat $S/*)"
row 2 "cd $P; echo \$(cat $S/*)"
row 2 "cd $S; head *.{env,sh} .{env,sh}"
row 2 "cd $S; grep -h x --include=*.sh .e*"

jq -cn --arg c "cd $S && cat *" '{tool_name:"Bash",tool_input:{command:$c}}' >"$SCRATCH/call.json"
ROWS=$((ROWS + 1))
(cd "$SCRATCH" && bash "$HERE/block-read-secrets.sh" <"$SCRATCH/call.json" >/dev/null 2>"$SCRATCH/err")
if grep -q 'Accepted: no cd, and the full path' "$SCRATCH/err"; then
    echo "PASS the refusal names the accepted form"
else
    echo "FAIL the refusal does not name the accepted form"
    FAILED=$((FAILED + 1))
fi

if [ "$FAILED" -ne 0 ]; then
    echo "FAILED: $FAILED of $ROWS rows"
    exit 1
fi
echo "all $ROWS rows passed"
