#!/usr/bin/env bash
# evidence: write-verdict.sh signs a ruled skip into a judge's GO only with a line of evidence for that test; with that GO for exactly this commit and a line in the pull request's text, pr-check-prepublish.sh check --tests github certifies a change whose list holds a test no machine runs, the opt-in live Jira test included, calls the test a ruled skip in the certificate, and verify accepts it; it refuses and names the test when the GO lacks the line, when the text lacks it, or when the change touches the test, and verify refuses once the GO is gone.
# verify: feature
# mutate: scripts/lib/tests-github.sh::elif said=$(tests_github_lacks "$header" "$lines"); then
# not-shown: a left-out test that goes to a test machine, two judges at one version, a recorded failure, and lists that cannot be read, which test-pr-check-prepublish-b.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: the range checks, the secret and leak scanners, the signed-spec gate for core files, the evidence decision and the review, which are stand-ins that pass here (https://github.com/yotamleo-org/Himmel)
# not-shown: a judge in a real T3 thread; the thread's record and GitHub's answer about the open pull request are stand-ins here (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14197.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
export HIMMEL_TMP_ROOT=$case_dir/tmp HOME=$case_dir/home

home=$case_dir/himmel
repo=$case_dir/repo
cert=$repo/.git/cr-prepublish/topic
hop=scripts/test-install-symmetry-vm.sh
sample=scripts/test-sample.sh
mkdir -p "$home/scripts" "$HOME" "$case_dir/bin" || fail setup-folders
cp -R scripts/cr scripts/guardrails scripts/lib scripts/lanes scripts/handover scripts/hooks scripts/judge-dir.sh scripts/chokepoints.json "$home/scripts/" || fail setup-programs
echo 'core_spec_default() { echo "SKIP stand-in"; }' >> "$home/scripts/lib/core-spec-gate.sh"
cat >> "$home/scripts/lib/ticket-status.sh" <<'KEYS'
ticket_keys_from_title() { echo sample > "$tmp/proofs"; }
KEYS
echo 'exit 0' > "$home/scripts/cr/clear-review-marker.sh"
cat > "$home/scripts/lib/cgroup-run.sh" <<'RUN'
shift 3
exec "$@"
RUN
# shellcheck disable=SC2016
printf '%s\n' '#!/usr/bin/env bash' "origin='$case_dir/origin' git='$(command -v git)'" \
    'case " $* " in *" fetch "* | *" push "*) set -- -c "url.$origin.insteadOf=https://github.com/acme/himmel.git" "$@" ;; esac' 'exec "$git" "$@"' > "$case_dir/bin/git"
chmod +x "$case_dir/bin/git" || fail setup-stand-ins
export PATH="$case_dir/bin:$PATH"

{ git init -q --bare -b main "$case_dir/origin" && git init -q -b main "$repo" && git -C "$repo" remote add origin https://github.com/acme/himmel.git &&
    git init -q "$home" && git -C "$home" remote add origin https://github.com/acme/himmel.git; } || fail setup-repo
for f in ci/check-{pr-body-local,test-ratchet,host-file-read-sinks,commit-range,hooks-on-pr-range,hardcoded-env-values}.sh ci/{shellcheck-pr-range.sh,hardcoded-env-values-allow.txt} \
    hooks/check-unchecked-mktemp.sh docs/check-version-timing-words.sh lint/check-{history-comments,new-ticket-ids,new-comments,platform-dropped,no-tmp-literal,no-npx-test-tools}.sh \
    lint/{ticket-refs.awk,ticket-ref-allow.tsv,comment-count.awk,platform-dropped-allow.json,no-tmp-literal-allow.tsv} handover/chief-kit/{platform-dropped.re,bucket-gitleaks.sh} \
    guardrails/leak-classes.sh lib/sample.sh ./test-sample.sh handover/hop.sh; do
    { mkdir -p "$repo/scripts/${f%/*}" && echo 'exit 0 # accepts --touched' > "$repo/scripts/$f"; } || fail setup-stand-ins
done
echo 'bash scripts/handover/hop.sh' > "$repo/$hop"
cp scripts/ci/run-shell-tests.sh "$repo/scripts/ci/" || fail setup-copies
cp scripts/handover/suite-coverage.sh "$repo/scripts/handover/" || fail setup-copies
mkdir -p "$repo/scripts/qa" "$repo/docs" || fail setup-folders
for f in ci-trust-paths ci-trust-paths-core core-paths; do echo '^scripts/listed/' > "$repo/scripts/ci/$f.txt"; done
echo '{"models":[{"id":"m","synced":{"blobs":[{"path":"scripts/none"}]}}]}' > "$repo/scripts/qa/model-registry.json"
printf '%s\tpr\tfixture\n' "$sample" "$hop" > "$repo/scripts/ci/suite-tiers.tsv"
printf 'skip\t%s\tneeds a live program\n' "$hop" > "$repo/scripts/ci/suite-reasons.tsv"
echo 'title = "sample"' > "$repo/.gitleaks.toml"
: > "$repo/.leak-classes-ignore"
live=scripts/jira/live/jira-live.test.ts
subject=scripts/lib/live-subject.sh
{ mkdir -p "$repo/scripts/jira/live" && echo "const subject = 'live-subject.sh';" > "$repo/$live" && echo 'exit 0' > "$repo/$subject"; } || fail setup-live-test
{ git -C "$repo" add -A && git -C "$repo" commit -qm "chore: base" && git -C "$repo" push -q origin main 2> /dev/null && git -C "$repo" fetch -q origin; } || fail setup-commit
echo 'fix: sample' > "$case_dir/title"
printf 'sample\n\nRuled skip: %s\n' "$hop" > "$case_dir/body"
echo sample > "$case_dir/body-without"

change() {
    local f
    git -C "$repo" checkout -q -B topic origin/main || fail setup-branch
    for f in "$sample" scripts/handover/hop.sh "$@"; do echo 'exit 0 # changed' >> "$repo/$f"; done
    n=$((n + 1))
    { git -C "$repo" commit -qam "fix: change $n" && head=$(git -C "$repo" rev-parse HEAD); } || fail setup-change
}
n=0
change

# shellcheck source=scripts/lib/signed-yes-fixture.sh
. scripts/lib/signed-yes-fixture.sh || fail setup-judge
{ sy_setup "$home" "$repo" "$HOME" && sy_author; } || fail setup-judge
out=$(SY_OPTION=--tests-by-github SY_SKIP=$hop SY_NO_NOTE=1 sy_sign early GO "$head" topic - 2>&1)
rc=$?
echo "a judge's GO with --suite-skip and no line of evidence for the test: exit $rc"
[ "$rc" = 2 ] || { tail -n 5 <<< "$out"; fail "writer-without-evidence-exit-$rc"; }
grep -Fq -- "--suite-skip $hop needs a line in the evidence" <<< "$out" || { tail -n 5 <<< "$out"; fail writer-does-not-ask-for-the-evidence; }
[ -z "$(sy_file early)" ] || fail writer-without-evidence-wrote-a-go

last_check() {
    out=$(sy_x env HIMMEL_REPO="$home" bash "$home/scripts/cr/pr-check-prepublish.sh" "$@" --title-file "$case_dir/title" 2>&1)
    rc=$?
}
ask() {
    last_check check --body-file "$case_dir/${1:-body}" --tests github
    given=no
    [ ! -s "$cert" ] || given=yes
}
refused() {
    local label=$1 why=$2
    shift 2
    ask "$@"
    echo "$label: exit $rc, certificate $given"
    if [ "$rc" = 0 ] || [ "$given" = yes ]; then fail "$why-certified"; fi
    grep -Fq "$hop" <<< "$out" || { tail -n 5 <<< "$out"; fail "$why-test-not-named"; }
}

SY_OPTION=--tests-by-github sy_sign plain GO "$head" topic - || fail setup-plain-go
refused "a judge's GO without the line" go-without-line
grep -Fq "does not say in its header: suite-skip: $hop" <<< "$out" || { tail -n 5 <<< "$out"; fail go-without-line-reason-not-named; }
SY_OPTION=--tests-by-github SY_SKIP=$hop sy_sign ruled GO "$head" topic - || fail go-with-the-line-not-written
grep -Fxq "suite-skip: $hop" "$(sy_file ruled)" || fail line-not-signed
refused "a GO with the line, the text without it" text-without-line body-without
ask
echo "a GO with the line, and a line in the text: exit $rc, certificate $given"
[ "$rc:$given" = 0:yes ] || { tail -n 5 <<< "$out"; fail ruled-skip-not-certified; }
sed -n '/^step suites /p; /^ran .*test-/p' "$cert"
grep -Fxq "ran skip $hop ruled skip, decision 2595, ruled/judge" "$cert" || fail skip-not-in-the-certificate
grep -Fxq "ran github $sample" "$cert" || fail other-test-not-left-to-github
last_check verify --branch topic --tip "$head" --body-file "$case_dir/body"
echo "verify of that certificate: exit $rc"
[ "$rc" = 0 ] || { tail -n 5 <<< "$out"; fail "verify-exit-$rc"; }
sy_drop ruled
last_check verify --branch topic --tip "$head" --body-file "$case_dir/body"
echo "verify once the GO is gone: exit $rc"
[ "$rc" != 0 ] || fail verify-without-the-go
grep -Fq "$hop has no ruled skip" <<< "$out" || { tail -n 5 <<< "$out"; fail verify-test-not-named; }
rm -f "$cert"
change "$hop"
SY_OPTION=--tests-by-github SY_SKIP=$hop sy_sign touched GO "$head" topic - || fail setup-touched-go
refused "the change touches the test" touched-test
grep -Fq "the change touches $hop" <<< "$out" || { tail -n 5 <<< "$out"; fail touched-test-reason-not-named; }

git -C "$repo" checkout -q -B topic origin/main || fail setup-live-branch
{ echo 'exit 0 # changed' >> "$repo/$subject" && git -C "$repo" commit -qam "fix: live subject" && head=$(git -C "$repo" rev-parse HEAD); } || fail setup-live-change
printf 'sample\n\nRuled skip: %s\n' "$live" > "$case_dir/body"
SY_OPTION=--tests-by-github SY_SKIP=$live sy_sign live GO "$head" topic - 2> "$case_dir/live-writer" || fail live-go-with-the-line-not-written
ask
echo "the opt-in live Jira test, a GO with the line and a line in the text: exit $rc, certificate $given"
[ "$rc:$given" = 0:yes ] || { tail -n 5 <<< "$out"; fail live-test-skip-not-certified; }
grep -Fxq "ran skip $live ruled skip, decision 2912, live/judge" "$cert" || fail live-skip-not-in-the-certificate

echo "EVIDENCE-CLAIM holds"
