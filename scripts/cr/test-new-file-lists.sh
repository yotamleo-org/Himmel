#!/usr/bin/env bash
# Promise: a builder sees both missing entries for a staged sender before making a commit.
# shellcheck disable=SC2016  # Markdown rows and sender source must stay literal
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)" || exit 1
# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$root/scripts/lib/prim.sh" || exit 1
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$root/scripts/lib/fixture-tempdir.sh" || exit 1
scratch="$(tmpdir)" || exit 1
trap 'rm -rf "$scratch"' EXIT
fixture_enter_git_init_dir "$scratch" || exit 1
git init -q || exit 1
git config user.name Fixture || exit 1
git config user.email fixture@example.invalid || exit 1
mkdir -p scripts/telegram scripts/lint docs/internals docs/guide/archive site || exit 1
table=scripts/telegram/message-classes.json
bridge=docs/internals/telegram-bridge.md
allow=scripts/lint/no-tmp-literal-allow.tsv
version=scripts/jira/src/release/version-write-lists.ts
writers=scripts/jira/src/release/version-writes.ts
telegram=scripts/telegram/test-message-classes.sh
review=scripts/cr/test-pr-check-run.sh
for list in "$version" "$writers" "$telegram" "$review"; do
    mkdir -p "${list%/*}" || exit 1
    cp "$root/$list" "$list" || exit 1
done
printf '%s\n' '{"cap":400,"kinds":[]}' > "$table" || exit 1
printf '%s\n' '| Kind | Class | Sender | Message |' > "$bridge" || exit 1
cp "$root/$allow" "$allow" || exit 1
printf '%s\n' '# Archive' > docs/guide/archive/README.md || exit 1
printf '%s\n' "export default [{slug: 'guide/notes'}, {slug: 'guide/archive'}]" > site/astro.config.mjs || exit 1
printf '%s\n' 'README.md' 'guide/archive/README.md' > site/allowlist.txt || exit 1
git add . || exit 1
git commit -qm base || exit 1

fail() { printf 'FAIL - %s\n%s\n' "$1" "$out" >&2; exit 1; }
has() { grep -Fq -- "$1" <<< "$out" || fail "missing $1"; }
report() {
    local want="$1" rc=0
    shift
    out="$(node "$root/scripts/new-file-lists.mjs" "$@" 2>&1)" || rc=$?
    [ "$rc" -eq "$want" ] || fail "expected status $want, got $rc"
}
clean() {
    report 0
    [ "$out" = 'No missing list entries.' ] || fail "expected one clean line"
}

sender='scripts/notify user.sh'
printf '%s\n' 'bash scripts/telegram/chief-route.ts reply --kind build-ready operator ready' > "$sender" || exit 1
git add "$sender" || exit 1
printf '%s\n' true > "$sender" || exit 1
before="$(git write-tree)" || exit 1
report 1
has "$table [protected"
has '"kind":"build-ready","class":"escalate","group":"needs-you","sender":"scripts/notify user.sh"'
has "$bridge"
has '| `build-ready` | escalate | `scripts/notify user.sh` |'
[ "$(git write-tree)" = "$before" ] || fail "the report changed the index"
git diff --quiet -- "$table" "$bridge" || fail "the report changed a list"
[ "$(cat "$sender")" = true ] || fail "the report changed the working copy"
staged="$out"
printf '%s\n' 'bash scripts/telegram/chief-route.ts reply --kind build-ready operator ready' > scripts/second.sh || exit 1
git add scripts/second.sh || exit 1
report 1
[ "$(grep -c '"kind":"build-ready"' <<< "$out")" -eq 1 ] || fail 'one new kind, one registry row'
[ "$(grep -c '| `build-ready` |' <<< "$out")" -eq 1 ] || fail 'one new kind, one documentation row'
git rm -qf scripts/second.sh || exit 1
git commit -qm sender || exit 1
report 1 --range HEAD~1 --tip HEAD
[ "$out" = "$staged" ] || fail "a committed change and the same index disagree"
echo 'ok - one staged sender, two entries, unchanged data and the same result on a range'

sender_commit="$(git rev-parse HEAD)" || exit 1
git reset -q --soft HEAD~1 || exit 1
printf '%s\n' '{"cap":400,"kinds":[{"kind":"build-ready","class":"silent","sender":"scripts/notify user.sh"}]}' > "$table" || exit 1
git add "$table" || exit 1
report 1
has '| `build-ready` | silent | `scripts/notify user.sh` |'
printf '%s\n' '| `build-ready` | silent | `scripts/notify user.sh` | handled locally |' >> "$bridge" || exit 1
printf '%s\n' 'true' > scripts/neutral.sh || exit 1
printf '\000fixVersions\n' > scripts/sample.bin || exit 1
git add "$bridge" scripts/neutral.sh scripts/sample.bin || exit 1
printf '%s\n' '{}' > "$table" || exit 1
clean
git reset -q --soft "$sender_commit" || exit 1
echo 'ok - the staged class decides the row even when the working table differs'

mkdir -p docs/guide/notes scripts/lib || exit 1
printf '%s\n' '# Notes' > docs/guide/notes/README.md || exit 1
printf '%s\n' '# Archive' > docs/guide/archive.md || exit 1
printf '%s\n' 'const versions = issue.fields.fixVersions;' > scripts/reader.ts || exit 1
printf '%s\n' 'await setFixVersion(key, op, version);' > scripts/writer.ts || exit 1
printf '%s\n' 'echo entry >> "$CR_LEDGER"' > scripts/record.sh || exit 1
cp scripts/record.sh scripts/lib/test-reporter.sh || exit 1
ram="$(sed -n 's/^PATH_RE=.*)(\(\/[a-z]*\)|.*/\1/p' "$root/scripts/lint/check-no-tmp-literal.sh")"
[ -n "$ram" ] || fail 'the path pattern of the lint cannot be read'
printf 'scratch=%s/job\n' "$ram" > scripts/scratch.sh || exit 1
printf 'scratch=%s/dos\r\n' "$ram" > scripts/dos.sh || exit 1
ln -s "$ram/target" scripts/link.sh || exit 1
git add docs/guide scripts/lib/test-reporter.sh scripts/reader.ts scripts/writer.ts scripts/record.sh scripts/scratch.sh scripts/dos.sh scripts/link.sh || exit 1
report 1
has 'site/allowlist.txt'
has 'guide/notes/README.md'
if grep -Fq 'docs/guide/archive.md' <<< "$out"; then fail 'the allowlisted README already builds this slug'; fi
echo 'ok - a new page sharing an existing sidebar slug needs no duplicate entry'
git rm -q --cached docs/guide/archive/README.md || exit 1
report 1
has 'guide/archive.md'
git reset -q HEAD -- docs/guide/archive/README.md || exit 1
report 1
echo 'ok - an entry whose page is gone builds no slug'
has 'scripts/jira/src/release/version-write-lists.ts [protected'
has "'scripts/reader.ts',"
has 'scripts/jira/src/release/version-writes.ts [protected'
has "{ site: 'scripts/writer.ts', mechanism: 'hand', machine: false },"
has 'scripts/cr/test-pr-check-run.sh'
has 'scripts/record.sh'
has "'scripts/lib/test-reporter.sh') return 0 ;;"
if grep -Fq "'scripts/record.sh') return 0 ;;" <<< "$out"; then fail 'production exemption'; fi
has 'bash scripts/cr/ledger-append.sh batch --ops-file "$ops"'
has "$allow"
has '^scripts/scratch\.sh$'
has '^scripts/dos\.sh$'
has '^scripts/link\.sh$'
echo 'ok - the page, both version classifications, review writer and scratch line are collected'

git rm -q --cached "$allow" || exit 1
report 2
has 'cannot run'
has "$allow"
has "'scripts/reader.ts',"
echo 'ok - an unavailable list is named alongside the other results'

sed 's|scripts/lib/test-outside-contributors\.sh|scripts/lib/test-reporter.sh|g' "$root/$review" > "$review" || exit 1
git add "$allow" "$review" || exit 1
git commit -qm 'review exemptions' || exit 1
report 2 --range HEAD~1
has "cannot run $review — list differs from tip in $review"
has "'scripts/reader.ts',"
report 1 --range HEAD~2 --tip HEAD~1
[ "$out" = "$staged" ] || fail 'the requested tip has matching lists'
echo 'ok - a different review list leaves the version results and an earlier matching tip usable'

cp "$root/$review" "$review" || exit 1
sed "s|^export const READ_ONLY = \[|export const READ_ONLY = ['scripts/reader.ts',|" "$root/$version" > "$version" || exit 1
sed 's|scripts/jira/src/commands/edit\.ts|scripts/writer.ts|g' "$root/$writers" > "$writers" || exit 1
sed 's|^VARIABLE_SITES = {|VARIABLE_SITES = {"scripts/record.sh": [],|' "$root/$telegram" > "$telegram" || exit 1
git add "$version" "$writers" "$telegram" "$review" || exit 1
git commit -qm 'version and message lists' || exit 1
report 2 --range HEAD~2 --tip HEAD
has "cannot run $version — list differs from tip in $version, $writers"
has "cannot run $telegram — list differs from tip in $telegram"
has "'scripts/lib/test-reporter.sh') return 0 ;;"
has 'guide/notes/README.md'
has '^scripts/scratch\.sh$'
echo 'ok - different version and message lists leave the review, sidebar and scratch results usable'
report 2
has "cannot run $telegram — list differs from the index in $telegram"
echo 'ok - a staged report from another checkout refuses lists that differ from its index'

git reset -q --hard || exit 1
mkdir -p scripts/lanes scripts/ci || exit 1
for file in scripts/new-file-lists.mjs scripts/lanes/cloud-route.mjs scripts/lanes/git-clean.mjs \
    scripts/ci/ci-trust-paths.txt scripts/ci/core-paths.txt; do
    cp "$root/$file" "$file" || exit 1
done
git rm -q --cached "$telegram" || exit 1
rc=0
out="$(node scripts/new-file-lists.mjs 2>&1)" || rc=$?
[ "$rc" -eq 2 ] || fail "expected status 2, got $rc"
has "cannot run $telegram — unstaged list changes in $telegram"
echo 'ok - a list removed from the index but still on disk is not run'
