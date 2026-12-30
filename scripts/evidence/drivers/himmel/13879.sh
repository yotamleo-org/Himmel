#!/usr/bin/env bash
# evidence: after a merge moved its ticket, the merge script's starter returns at once and the done check it starts posts one comment on that ticket with four lines, none of which reads passed without a run row.
# verify: feature
# mutate: scripts/handover/done-check.sh::jira comment "$key" "$body"
# not-shown: a real merge, Jira and GitHub (stand-ins, the sandbox has no network; https://github.com/yotamleo-org/Himmel), the chart replay (a stand-in), a real systemd scope, and macOS
set -u

. scripts/lib/prim.sh
d="$(tmpdir)" || exit 1
trap 'rm -rf "$d"' EXIT
w="$d/repo"
mkdir -p "$w/scripts/handover" "$w/scripts/lib" "$w/scripts/jira/dist" "$w/graphify-out" "$d/bin" "$d/home" "$d/state"
cp scripts/lib/timeout-bin.sh scripts/lib/git-clean.sh scripts/lib/himmel-tmp.sh "$w/scripts/lib/"
cp scripts/handover/done-check.sh "$w/scripts/handover/" 2>/dev/null
git -C "$w" init -q
printf '{"built_at_commit":"abc","nodes":[],"links":[]}' > "$w/graphify-out/graph.json"
export S="$d/state"
cat > "$d/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "pr view" ] && printf '1111111111111111111111111111111111111111\ndocs/a.md\n'
exit 0
EOF
cat > "$d/bin/node" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *qa-model-replay.mjs*) printf '{"models":[]}\n' ;;
  *" get "*) printf 'BETA-1: a ticket\n' ;;
  *" comment "*) printf '%s\n' "${@: -1}" > "$S/comment" ;;
esac
EOF
chmod +x "$d/bin/gh" "$d/bin/node"

eval "$(sed -n '/^_done_check() {/,/^}/p' scripts/handover/merge-on-green.sh)"
if ! declare -F _done_check >/dev/null; then
    echo "EVIDENCE-CLAIM fails: the merge script starts no done check"
    exit 1
fi
started=$SECONDS
# shellcheck disable=SC2034
(
    export PATH="$d/bin:$PATH" HOME="$d/home" HIMMEL_TMP_ROOT="$d/scratch"
    unset MOG_DONE_CHECK
    himmel_repo="$w"
    eval "$(grep '^HIMMEL_PUBLIC_ORIGIN_NWO=' scripts/handover/merge-on-green.sh)"
    nwo="$HIMMEL_PUBLIC_ORIGIN_NWO"
    _done_check BETA-1 7
)
echo "the merge's starter returned after $((SECONDS - started)) s"
i=0
while [ ! -s "$d/state/comment" ] && [ "$i" -lt 100 ]; do i=$((i + 1)); sleep 0.3; done
if [ ! -s "$d/state/comment" ]; then
    find "$d/home" -name done-check.out -exec cat {} + # read-sink-ok: the log of the fixture check
    echo "EVIDENCE-CLAIM fails: no comment was posted"
    exit 1
fi
cat "$d/state/comment" # read-sink-ok: the comment the stand-in Jira received
if [ "$(grep -cE '^[1-4]\. ' "$d/state/comment")" -ne 4 ] || grep -q passed "$d/state/comment"; then
    echo "EVIDENCE-CLAIM fails: not four lines, or a line reads passed"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
