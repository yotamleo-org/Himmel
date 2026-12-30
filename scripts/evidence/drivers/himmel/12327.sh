#!/usr/bin/env bash
# evidence: go.sh --contract yes writes the GO and says, on the screen and in the file, that the worker brief says the ticket is not complete.
# verify: feature
# mutate: scripts/handover/chief-kit/go.sh::BRIEF_STATE="says-no"
# not-shown: a real GitHub merge after the note (https://cli.github.com/manual/gh_pr_merge), the not-compared note, and the three callers that pass the brief on
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "$PWD/ev-go.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/tree/marketplace/plugins" || fail "cannot make the fixture tree"
cp -R scripts "$w/tree/scripts" || fail "cannot copy the scripts tree"
cp -R marketplace/plugins/himmel-ops "$w/tree/marketplace/plugins/himmel-ops" || fail "cannot copy the ticket policy plugin"
git init -q "$w/tree" || fail "cannot make the fixture checkout"
git -C "$w/tree" remote add origin https://example.invalid/o/r.git || fail "cannot add the fixture remote"

cat > "$w/run.sh" <<'RUN'
set -uo pipefail
KP=ACME
. "$1/scripts/handover/chief-kit/testlib-go.sh"
R="$GO_TMP/ev-root"
mkdir -p "$R"
printf '> **Completes ticket:** no\n\n## Results\n\n- 10:00 READY 77 x GREEN\n' > "$R/worker.md"
printf '# chief\n' > "$R/chief.md"
jq -n --arg d "$R/worker.md" '{workers:[{label:"w1",doc:$d,lane:"native"}]}' > "$R/chief.fleet.json"
echo 'the listed worker brief of PR 77 says: Completes ticket: no'
echo '$ go.sh --no-deliver --doc <chief doc> --contract yes 77 <head>'
rc=0
out="$(HANDOVER_DIR="$R" bash "$SCRIPT" --no-deliver --doc "$R/chief.md" --contract yes 77 "$SHA" 2>&1)" || rc=$?
note="$(printf '%s\n' "$out" | grep '^go: brief')"
shown="${note//"$R"/<root>}"
shown="${shown//"$SHA"/<head>}"
printf '%s\n' "${shown:-(go.sh printed no brief note)}"
line="$(grep '^brief=' "$R/.locks/go/77.$SHA" 2>/dev/null)"
echo "exit $rc, GO file line: \"${line:-none}\""
bad=""
[ "$rc" = 0 ] || bad="$bad exit=$rc"
case "$note" in *"$R/worker.md says Completes ticket: no"*) ;; *) bad="$bad note-does-not-name-the-brief" ;; esac
[ "$line" = brief=says-no ] || bad="$bad file=${line:-none}"
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
RUN

HIMMEL_TMP_ROOT="$w/tmp" bash "$w/run.sh" "$w/tree"
