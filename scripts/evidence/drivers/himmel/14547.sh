#!/usr/bin/env bash
# evidence: the upload check sends a skipped test that asks for a model key to the key machine only when main's table of reasons holds a key-may row for it.
# verify: feature
# mutate: scripts/ci/suite-reasons.tsv::key-may
# not-shown: the key machine, the key itself and what the service answers
# not-shown: the refusals of the client and of the guest on the key path, and the naming of the machine in the result
# not-shown: the read of the branch's own table out of git, which this driver replaces with a file
# not-shown: the list of what GitHub runs and the model replay job, which this driver replaces with stand-ins
set -u

check=scripts/cr/pr-check-prepublish.sh
table=scripts/ci/suite-reasons.tsv
listed=scripts/statusline/test-usage-fetch-scheduled.sh
unlisted=scripts/testing/test-fakekey-claude-startup.sh

fail() {
    echo "EVIDENCE-CLAIM fails: $1"
    exit 1
}
{ [ -f "$check" ] && [ -f "$table" ]; } || fail "the upload check or the table is absent"
body="$(sed -n '/^away_jobs() {$/,/^}$/p' "$check")"
[ -n "$body" ] || fail "the upload check has no job list"
eval "$body"

tmp="$(mktemp -d "${TMPDIR:?}/ev-key.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT

git() { cat "$tmp/branch-table"; }
github_runs() { return 1; }
replay_job() { return 0; }
export HIMMEL_REPO="$PWD"
export tip=head tests_github=0 fast_place=none docs_status=none trial=0

printf '%s\n' "$listed" "$unlisted" > "$tmp/impacted"
cp "$tmp/impacted" "$tmp/local"
: > "$tmp/passed"
: > "$tmp/left"

place() {
    case "$(awk -F '\t' -v s="$1" '$2 == s {print $1}' "$tmp/jobs")" in
        key) echo "key machine" ;;
        shell) echo "ordinary machine" ;;
        *) echo "no job" ;;
    esac
}
bad=""
expect() {
    away_jobs || fail "the job list could not be built"
    got="listed test: $(place "$listed"); unlisted test: $(place "$unlisted")"
    echo "$1"
    echo "   $got"
    [ "$got" = "listed test: $2; unlisted test: $3" ] || bad="$bad $4"
}

: > "$tmp/branch-table"
expect "1. the branch asks for no key" "ordinary machine" "ordinary machine" no-row

printf 'key\t%s\tneeds a model key\n' "$listed" > "$tmp/branch-table"
expect "2. the branch asks a key for the test main's table allows" "key machine" "ordinary machine" allowed

printf 'key\t%s\tneeds a model key\nkey-may\t%s\twritten by the branch\n' "$unlisted" "$unlisted" > "$tmp/branch-table"
expect "3. the branch asks a key for another test and allows it itself" "ordinary machine" "ordinary machine" own-row

mkdir -p "$tmp/main/scripts/ci" || fail "no scratch directory"
awk -F '\t' -v s="$listed" '!($1 == "skip" && $2 == s)' "$table" > "$tmp/main/$table"
printf 'key\t%s\tneeds a model key\n' "$listed" > "$tmp/branch-table"
HIMMEL_REPO="$tmp/main"
expect "4. main no longer skips the test the branch asks a key for" "ordinary machine" "ordinary machine" no-skip

[ -z "$bad" ] || fail "wrong machine in:$bad"
echo "EVIDENCE-CLAIM holds"
