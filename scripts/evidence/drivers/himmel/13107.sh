#!/usr/bin/env bash
# evidence: with jq missing from PATH the merge guard refuses a gh pr merge instead of allowing it, and still lets a plain git command through
# verify: fix
# mutate: scripts/hooks/block-unresolved-cr-merge.sh::_raw=${payload//\\[nrt]/ }
set -u
# not-shown: a failed gh API read for CI checks or review threads (covered by the hook suite with a stubbed gh), macOS and a real PR (https://cli.github.com/manual/gh_pr_merge)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
hook="$tree/scripts/hooks/block-unresolved-cr-merge.sh"
[ -f "$hook" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-13107.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" || fail "fixture folders"

for tool in sed tr grep cat dirname mktemp rm head sleep git awk; do
    p=$(type -P "$tool") && ln -s "$p" "$w/bin/$tool"
done
cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
chmod +x "$w/bin/gh" || fail "fixture stub"
if PATH="$w/bin" command -v jq >/dev/null 2>&1; then fail "jq is still on the fixture PATH"; fi

run() {
    printf '{"tool_name":"Bash","tool_input":{"command":"%s"},"cwd":"%s"}' "$1" "$w" \
        | PATH="$w/bin" "$BASH" "$hook" >/dev/null 2>"$w/err"
}

rc=0; run "gh pr merge 42 --squash" || rc=$?
echo "gh pr merge without jq: exit $rc"
cp "$w/err" "$w/err-merge"; sed -n "1p" "$w/err-merge" | cut -c1-140
rc2=0; run "git status" || rc2=$?
echo "git status without jq: exit $rc2"

[ "$rc2" = 0 ] || fail "a plain git command was refused"
[ "$rc" = 2 ] || fail "gh pr merge was allowed with jq missing (exit $rc)"
grep -q "jq" "$w/err-merge" || fail "the refusal does not name jq"
echo "EVIDENCE-CLAIM holds"
