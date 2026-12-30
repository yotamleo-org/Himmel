#!/usr/bin/env bash
# evidence: pr-check-prepublish.sh check --tests github works out the list of affected tests once: the check that judges the list also writes it, and the certificate counts that list. Before, the list was worked out twice.
# verify: fix
# mutate: scripts/cr/impacted-suites.sh::writing the judged list
# not-shown: a change to protected files with a judge's yes, where --plan and a second check still work the list out again; test-pr-check-prepublish-b.sh covers that road (https://github.com/yotamleo-org/Himmel)
# not-shown: the range checks, the two scanners, the signed-spec gate for core files, the evidence decision and the review, which are stand-ins that pass here; test-pr-check-prepublish.sh covers them (https://github.com/yotamleo-org/Himmel)
# not-shown: which suites the check refuses to leave to GitHub, which this change leaves as it is; the rows OL of test-impacted-suites.sh cover it (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14169.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
export HIMMEL_TMP_ROOT=$case_dir/tmp HOME=$case_dir/home

home=$case_dir/himmel
repo=$case_dir/repo
cert=$repo/.git/cr-prepublish/topic
suite=scripts/test-sample.sh
export LISTINGS=$case_dir/listings
mkdir -p "$home/scripts/ci" "$HOME" || fail setup-folders
cp -R scripts/cr scripts/guardrails scripts/lib scripts/lanes scripts/handover scripts/hooks scripts/judge-dir.sh scripts/chokepoints.json "$home/scripts/" || fail setup-programs
echo 'core_spec_default() { echo "SKIP stand-in"; }' >> "$home/scripts/lib/core-spec-gate.sh"
printf '\n' > "$home/scripts/ci/tree-invariant-suites.txt"
cat >> "$home/scripts/lib/ticket-status.sh" <<'KEYS'
ticket_keys_from_title() { echo sample > "$tmp/proofs"; }
KEYS
echo 'exit 0' > "$home/scripts/cr/clear-review-marker.sh"
cat > "$home/scripts/lib/cgroup-run.sh" <<'RUN'
shift 3
exec "$@"
RUN
mv "$home/scripts/cr/impacted-suites.sh" "$home/scripts/cr/impacted-suites.real.sh" || fail setup-counter
cat > "$home/scripts/cr/impacted-suites.sh" <<'COUNT'
for a in "$@"; do case "$a" in *..*) echo "$*" >> "$LISTINGS"; break ;; esac; done
exec bash "${BASH_SOURCE[0]%.sh}.real.sh" "$@"
COUNT

{ git init -q "$home" && git -C "$home" remote add origin https://github.com/acme/himmel.git; } || fail setup-home
{ git init -q --bare -b main "$case_dir/origin" && git clone -q "$case_dir/origin" "$repo" 2> /dev/null; } || fail setup-repo
for f in ci/check-{pr-body-local,test-ratchet,host-file-read-sinks,commit-range,hooks-on-pr-range,hardcoded-env-values}.sh ci/{shellcheck-pr-range.sh,hardcoded-env-values-allow.txt} \
    hooks/check-unchecked-mktemp.sh docs/check-version-timing-words.sh lint/check-{history-comments,new-ticket-ids,new-comments,platform-dropped,no-tmp-literal,no-npx-test-tools}.sh \
    lint/{ticket-refs.awk,ticket-ref-allow.tsv,comment-count.awk,platform-dropped-allow.json,no-tmp-literal-allow.tsv} handover/chief-kit/{platform-dropped.re,bucket-gitleaks.sh} \
    guardrails/leak-classes.sh lib/sample.sh; do
    { mkdir -p "$repo/scripts/${f%/*}" && echo 'exit 0 # accepts --touched' > "$repo/scripts/$f"; } || fail setup-stand-ins
done
mkdir -p "$repo/scripts/qa" "$repo/docs" || fail setup-folders
cp scripts/ci/run-shell-tests.sh "$repo/scripts/ci/" || fail setup-copies
cp scripts/handover/suite-coverage.sh "$repo/scripts/handover/" || fail setup-copies
for f in ci-trust-paths ci-trust-paths-core core-paths; do echo '^scripts/listed/' > "$repo/scripts/ci/$f.txt"; done
echo '{"models":[{"id":"m","synced":{"blobs":[{"path":"scripts/none"}]}}]}' > "$repo/scripts/qa/model-registry.json"
printf '%s\tpr\tfixture\n' "$suite" > "$repo/scripts/ci/suite-tiers.tsv"
echo 'title = "sample"' > "$repo/.gitleaks.toml"
: > "$repo/.leak-classes-ignore"
echo 'exit 0' > "$repo/$suite"
{ git -C "$repo" add -A && git -C "$repo" commit -qm "chore: base" && git -C "$repo" push -q origin HEAD:main 2> /dev/null && git -C "$repo" fetch -q origin; } || fail setup-commit
{ git -C "$repo" checkout -q -B topic origin/main && echo 'exit 0 # changed' >> "$repo/$suite" && git -C "$repo" commit -qam "fix: sample"; } || fail setup-change
echo 'fix: sample' > "$case_dir/title"
echo 'sample' > "$case_dir/body"

out=$(cd "$repo" && HIMMEL_REPO=$home bash "$home/scripts/cr/pr-check-prepublish.sh" check --title-file "$case_dir/title" --body-file "$case_dir/body" --tests github 2>&1)
rc=$?
given=no
[ ! -s "$cert" ] || given=yes
echo "the last check with --tests github: exit $rc, certificate $given"
[ "$rc:$given" = 0:yes ] || { tail -n 8 <<< "$out"; fail change-not-certified; }
count=$(awk 'END {print NR}' "$LISTINGS") || fail no-listing-seen
echo "times the list of affected tests was worked out: $count"
counted=$(grep '^step suites github ' "$cert")
echo "the certificate says: $counted"
[ "$counted" = 'step suites github 1' ] || fail certificate-does-not-count-the-judged-list
grep -Fxq "ran github $suite" "$cert" || fail suite-not-named-in-the-certificate
[ "$count" = 1 ] || fail "list-worked-out-$count-times"

echo "EVIDENCE-CLAIM holds"
