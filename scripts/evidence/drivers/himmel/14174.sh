#!/usr/bin/env bash
# evidence: pr-check-prepublish.sh check --tests github gives a branch with an ordinary merge its certificate; a branch that holds a merge of three branches at once gets none, and the check says that merges take two branches each.
# verify: fix
# mutate: scripts/cr/pr-check-prepublish.sh::a merge with more than two parents
# not-shown: the range checks, the two scanners, the signed-spec gate for core files, the evidence decision, the suite selection and the review, which are stand-ins that pass here; test-pr-check-prepublish.sh covers them, and commits that git cannot list (https://github.com/yotamleo-org/Himmel)
# not-shown: the check without --tests github, which this change leaves as it is (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14174.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
export HIMMEL_TMP_ROOT=$case_dir/tmp HOME=$case_dir/home

home=$case_dir/himmel
repo=$case_dir/repo
cert=$repo/.git/cr-prepublish/topic
mkdir -p "$home/scripts/cr" "$HOME" || fail setup-folders
cp -R scripts/lib scripts/hooks "$home/scripts/" || fail setup-programs
echo 'core_spec_default() { echo "SKIP stand-in"; }' >> "$home/scripts/lib/core-spec-gate.sh"
cp scripts/cr/pr-check-prepublish.sh "$home/scripts/cr/" || fail setup-programs
cat >> "$home/scripts/lib/ticket-status.sh" <<'KEYS'
ticket_keys_from_title() { echo sample > "$tmp/proofs"; }
KEYS
echo 'exit 0' > "$home/scripts/cr/clear-review-marker.sh"
cat > "$home/scripts/cr/impacted-suites.sh" <<'LIST'
[ "$1" = --check ] || echo scripts/test-sample.sh
LIST
cat > "$home/scripts/lib/cgroup-run.sh" <<'RUN'
shift 3
exec "$@"
RUN

{ git init -q --bare -b main "$case_dir/origin" && git clone -q "$case_dir/origin" "$repo" 2> /dev/null; } || fail setup-repo
for f in ci/check-{pr-body-local,test-ratchet,host-file-read-sinks,commit-range,hooks-on-pr-range,hardcoded-env-values}.sh ci/{shellcheck-pr-range.sh,hardcoded-env-values-allow.txt} \
    hooks/check-unchecked-mktemp.sh docs/check-version-timing-words.sh lint/check-{history-comments,new-ticket-ids,new-comments,platform-dropped,no-tmp-literal,no-npx-test-tools}.sh \
    lint/{ticket-refs.awk,ticket-ref-allow.tsv,comment-count.awk,platform-dropped-allow.json,no-tmp-literal-allow.tsv} handover/chief-kit/{platform-dropped.re,bucket-gitleaks.sh} \
    guardrails/leak-classes.sh lib/sample.sh; do
    { mkdir -p "$repo/scripts/${f%/*}" && echo 'exit 0 # accepts --touched' > "$repo/scripts/$f"; } || fail setup-stand-ins
done
mkdir -p "$repo/scripts/qa" "$repo/docs" || fail setup-folders
for f in ci-trust-paths ci-trust-paths-core core-paths; do echo '^scripts/listed/' > "$repo/scripts/ci/$f.txt"; done
echo '{"models":[{"id":"m","synced":{"blobs":[{"path":"scripts/none"}]}}]}' > "$repo/scripts/qa/model-registry.json"
echo 'title = "sample"' > "$repo/.gitleaks.toml"
: > "$repo/.leak-classes-ignore"
echo base > "$repo/docs/base"
{ git -C "$repo" add -A && git -C "$repo" commit -qm "chore: base" && git -C "$repo" push -q origin HEAD:main 2> /dev/null && git -C "$repo" fetch -q origin; } || fail setup-commit
echo 'fix: sample' > "$case_dir/title"
echo 'sample' > "$case_dir/body"

check_merge_of() {
    local b parents=$(($# + 1))
    for b in "$@"; do
        { git -C "$repo" checkout -q -B "side-$b" origin/main && echo "$b" > "$repo/docs/$b" && git -C "$repo" add docs && git -C "$repo" commit -qm "docs: $b"; } || fail setup-side-branch
    done
    { git -C "$repo" checkout -q -B topic origin/main && echo own > "$repo/docs/own" && git -C "$repo" add docs && git -C "$repo" commit -qm "docs: own"; } || fail setup-branch
    git -C "$repo" merge -q --no-edit "${@/#/side-}" > /dev/null 2>&1 || fail setup-merge
    [ "$(git -C "$repo" show -s --format=%P HEAD | wc -w)" -eq "$parents" ] || fail setup-parents
    out=$(cd "$repo" && HIMMEL_REPO=$home bash "$home/scripts/cr/pr-check-prepublish.sh" check --title-file "$case_dir/title" --body-file "$case_dir/body" --tests github 2>&1)
    rc=$?
    given=no
    [ ! -s "$cert" ] || given=yes
    echo "a merge with $parents parents: exit $rc, certificate $given"
}

check_merge_of one
[ "$rc:$given" = 0:yes ] || { tail -n 5 <<< "$out"; fail ordinary-merge-not-certified; }
check_merge_of two three
if [ "$rc" = 0 ] || [ -e "$cert" ]; then fail merge-of-three-branches-certified; fi
grep -Fq 'the branch has a merge with more than two parents' <<< "$out" || { tail -n 5 <<< "$out"; fail reason-not-named; }

echo "EVIDENCE-CLAIM holds"
