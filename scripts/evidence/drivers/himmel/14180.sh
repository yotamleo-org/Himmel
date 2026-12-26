#!/usr/bin/env bash
# verify: feature
# evidence: merge-list.sh merges signed pull requests in the given order, stops at the first refusal and starts none after it.
# mutate: scripts/handover/merge-list.sh::stopped=$rc
set -u
# not-shown: the real merge-on-green.sh, the argument refusals and GitHub, whose pull request head (https://docs.github.com/en/rest/pulls/pulls#get-a-pull-request) a stand-in answers.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="${EVIDENCE_REPO:-$(pwd)}"
[ -f "$ROOT/scripts/handover/merge-list.sh" ] || fail "there is no command that merges a list"
w="$(mktemp -d "${TMPDIR:?}/ev-14180.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w" STUB="$w" HANDOVER_DIR="$w/handover"
go="$HANDOVER_DIR/.locks/go"
mkdir -p "$w/tree/scripts/handover" "$w/bin" "$go" || fail "no fixture tree"
cp -R "$ROOT/scripts/lib" "$w/tree/scripts/lib" || fail "cannot copy the libraries"
rm -f "$w/tree/scripts/lib/gh-read.sh"
cp "$ROOT/scripts/handover/merge-list.sh" "$w/tree/scripts/handover/" || fail "cannot copy the command"
cat > "$w/tree/scripts/handover/merge-on-green.sh" <<'EOF'
#!/usr/bin/env bash
echo "stand-in merge of PR $1"
printf '%s\n' "$1" >> "$STUB/calls"
[ "$1" != 12 ] || exit 18
EOF
# shellcheck disable=SC2016  # the stub's $3 expands when the stub runs
printf '%s\n' '#!/usr/bin/env bash' 'printf "%040d\n" "$3"' > "$w/bin/gh"
chmod +x "$w/bin/gh"
{ [ ! -e "$w/tree/scripts/lib/gh-read.sh" ] && [ "$(PATH="$w/bin:$PATH" command -v gh)" = "$w/bin/gh" ]; } || fail "the stand-in gh is not in place"
for pr in 11 12 13; do
    head="$(printf '%040d' "$pr")"
    printf 'head=%s\ncontract=no\n' "$head" > "$go/$pr.$head"
done

PATH="$w/bin:$PATH" bash "$w/tree/scripts/handover/merge-list.sh" 11 12 13 > "$w/out" 2>&1
rc=$?
cat "$w/out"
[ "$rc" = 18 ] || fail "the refusal code was not passed on (rc=$rc)"
[ "$(cat "$w/calls")" = $'11\n12' ] || fail "the calls were not 11 then 12 only"
grep -qxF 'PR #13: not started' "$w/out" || fail "the third number was not reported as not started"
echo "EVIDENCE-CLAIM holds"
exit 0
