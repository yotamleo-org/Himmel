#!/usr/bin/env bash
# Suite for scripts/docs/check-doc-terms.sh.
# Platform guard (posix-bash): pure POSIX bash 3.2+ plus git/mktemp.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/check-doc-terms.sh"

# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"

FIXTURE_LIST=$(mktemp "${TMPDIR:-/tmp}/himmel-fixture-list.XXXXXX") || exit 1
_d=''
trap 'while IFS= read -r _d; do [ -n "$_d" ] && rm -rf "$_d"; done <"$FIXTURE_LIST"; rm -f "$FIXTURE_LIST"' EXIT
tracked_fixture_dir() {
    local d
    d=$(fixture_mktemp_dir) || return 1
    printf '%s\n' "$d" >>"$FIXTURE_LIST"
    printf '%s\n' "$d"
}

pass=0
fail=0
TK=HIMMEL

ok() { pass=$((pass + 1)); }
bad() { echo "FAIL: $*" >&2; fail=$((fail + 1)); }

setup_repo() {
  R=$(tracked_fixture_dir) || return 1
  git -C "$R" init -q
  git -C "$R" config user.email t@t
  git -C "$R" config user.name t
  mkdir -p "$R/scripts/hooks" "$R/docs/setup/profiles"
  echo '#!/usr/bin/env bash' > "$R/scripts/hooks/check-commit-msg.sh"
  echo 'TICKET_ID_PATTERN=HIMMEL-[0-9]+' > "$R/scripts/hooks/env-defaults.sh"
  echo 'preset' > "$R/docs/setup/profiles/README.md"
  git -C "$R" add scripts docs
  git -C "$R" commit -q -m init
}

write_doc() {
  mkdir -p "$(dirname "$R/$1")"
  cat > "$R/$1"
}

run_check() {
  RC=0
  OUT=$(CLAUDE_PROJECT_DIR="$R" bash "$SCRIPT" "$@" 2>&1) || RC=$?
}

run_check_from() {
  _dir=$1
  shift
  RC=0
  OUT=$(cd "$_dir" && CLAUDE_PROJECT_DIR="$R" bash "$SCRIPT" "$@" 2>&1) || RC=$?
}

expect() {
  if [ "$RC" -eq "$1" ]; then
    ok
  else
    bad "$2: expected rc=$1, got rc=$RC"
    printf '%s\n' "$OUT" | sed 's/^/    /' >&2
  fi
}

expect_says() {
  case "$OUT" in
    *"$1"*) ok ;;
    *)
      bad "$2: output does not mention '$1'"
      printf '%s\n' "$OUT" | sed 's/^/    /' >&2
      ;;
  esac
}

expect_silent_about() {
  case "$OUT" in
    *"$1"*)
      bad "$2: output should not mention '$1'"
      printf '%s\n' "$OUT" | sed 's/^/    /' >&2
      ;;
    *) ok ;;
  esac
}

setup_repo || exit 1
write_doc doc.md <<'DOC'
Pick an install profile at install time. The plugin profile is a different
axis, and a saved install-profile file is a preset of wizard answers.
DOC
run_check doc.md
expect 0 "green: every occurrence carries one of the three qualifiers"

setup_repo || exit 1
write_doc doc.md <<'DOC'
Pick a profile at install time.
DOC
run_check doc.md
expect 1 "RED profile: a bare qualifier-less occurrence in prose"
expect_says 'unqualified "profile" in prose' "RED profile: names the rule"

setup_repo || exit 1
write_doc doc.md <<'DOC'
one
two
three
a bare profile here
DOC
run_check doc.md
expect_says "line 4:" "RED profile: reports the line number of the original file"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The lean and full sets are selected by the plugin
profile, which is unrelated to the install profile.
DOC
run_check doc.md
expect 0 "profile: a hard-wrapped 'plugin\\nprofile' is qualified, not a violation"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The lean and full sets are selected by the plugin profile
and nothing on this line mentions the word at all.
DOC
run_check doc.md
expect 0 "profile: a qualified end-of-line occurrence is not re-reported on the next line"

setup_repo || exit 1
write_doc doc.md <<'DOC'
Run `himmelctl profile --profile lean` to switch the plugin profile.
DOC
run_check doc.md
expect 0 "profile: code spans are exempt"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The install profile is chosen once:

```bash
himmelctl profile
# profile switching, a bare word inside a fence
```
DOC
run_check doc.md
expect 0 "profile: fenced blocks are exempt"

setup_repo || exit 1
write_doc doc.md <<'DOC'
See [docs/setup/profiles/README.md](docs/setup/profiles/README.md).
DOC
run_check doc.md
expect 0 "profile: path-shaped link text is dropped whole"

setup_repo || exit 1
write_doc doc.md <<'DOC'
See [the profile page](docs/setup/profiles/README.md).
DOC
run_check doc.md
expect 1 "profile: prose link text is NOT exempt"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The saved install-profile files live beside the manifest.
DOC
run_check doc.md
expect 0 "profile: a hyphenated install-profile token is already qualified"

setup_repo || exit 1
write_doc doc.md <<'DOC'
There are three profiles to choose from.
DOC
run_check doc.md
expect 1 "RED profile: the plural is caught as well"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The plugin profile hook is `scripts/hooks/check-commit-msg.sh` and the knob is
`TICKET_ID_PATTERN`; the presets live under `docs/setup/profiles/`.
DOC
run_check doc.md
expect 0 "green: every named path and env var exists in the tree"

setup_repo || exit 1
write_doc doc.md <<'DOC'
Run the install profile hook `scripts/hooks/check-commit-msg-renamed.sh`.
DOC
run_check doc.md
expect 1 "RED reference: a renamed script path that no longer exists"
expect_says "which does not exist in the tree" "RED reference: names the dead path"

setup_repo || exit 1
write_doc doc.md <<'DOC'
Set the install profile knob `TICKET_ID_REQUIRED_RENAMED` to opt out.
DOC
run_check doc.md
expect 1 "RED reference: an env var that appears nowhere in the tree"
expect_says "appears nowhere else in the tree" "RED reference: names the invented knob"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The install profile is written under `HOME`, on your `PATH`.
DOC
run_check doc.md
expect 0 "reference: generic platform env vars are exempt"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The install profile is `NEVER` written by hand.
DOC
run_check doc.md
expect 0 "reference: a single-segment caps word is not treated as a knob"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The install profile knob is `TICKET_ID_PATTERN`.
DOC
run_check doc.md
expect 0 "reference: an env var defined elsewhere in the tree resolves"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The install profile knob is `TICKET_ID_INVENTED_HERE`.
DOC
git -C "$R" add doc.md
git -C "$R" commit -q -m doc
run_check doc.md
expect 1 "RED reference: a tracked document cannot validate its own invented knob"
expect_says "appears nowhere else in the tree" "RED reference: names the self-referential knob"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The install profile knob is `TICKET_ID_PATTER`.
DOC
run_check doc.md
expect 1 "RED reference: a misspelled prefix of a real knob is not evidence of itself"
expect_says "appears nowhere else in the tree" "RED reference: names the misspelled knob"

setup_repo || exit 1
write_doc doc.md <<'DOC'
The install profile presets live in `docs/setup/profiles/`.
DOC
run_check doc.md
expect 0 "reference: a trailing slash is stripped before the existence test"

setup_repo || exit 1
# shellcheck disable=SC2016  # single-quoted on purpose: this is fixture source
echo ': "${TICKET_ID_REQUIRED:=1}"' >> "$R/scripts/hooks/env-defaults.sh"
git -C "$R" add scripts/hooks/env-defaults.sh
git -C "$R" commit -q -m knob-default
write_doc doc.md <<'DOC'
Set the install profile knob `TICKET_ID_REQUIRED=0` to opt out.
DOC
run_check doc.md
expect 0 "KNOB=value is split at '=' before the existence test"

setup_repo || exit 1
mkdir -p "$R/docs/setup"
echo x > "$R/docs/setup/alpha.md"
echo y > "$R/docs/setup/beta.md"
git -C "$R" add docs/setup/alpha.md docs/setup/beta.md
git -C "$R" commit -q -m setup-mds
write_doc doc.md <<'DOC'
Any file under `docs/setup/*.md` documents one release channel.
DOC
run_check_from "$R" doc.md
expect 1 "glob code span judged as literal even when cwd matches it"
expect_says "does not exist in the tree" "glob is not silently expanded into real files"

run_check_from "$HERE" doc.md
expect 1 "glob code span judged as literal when cwd does not match it"
expect_says "does not exist in the tree" "same verdict regardless of cwd"

setup_repo || exit 1
write_doc a.md <<'DOC'
The install profile is fine here.
DOC
write_doc b.md <<'DOC'
But this profile is not.
DOC
run_check a.md b.md
expect 1 "multi-doc: a violation in the second document still fails the run"
expect_says "b.md:" "multi-doc: the report names the offending document"
expect_silent_about "a.md: unqualified" "multi-doc: the clean document is not blamed"

setup_repo || exit 1
write_doc a.md <<'DOC'
The install profile is fine here.
DOC
run_check a.md nope.md
expect 1 "misuse: a missing document is an error, not a silent skip"
expect_says "no such document: nope.md" "misuse: names the missing document"

setup_repo || exit 1
write_doc doc.md <<'DOC'
A bare profile, plus `scripts/hooks/gone.sh`.
DOC
run_check doc.md
expect 1 "reporting: both invariants violated in one document"
expect_says 'unqualified "profile" in prose' "reporting: the profile violation printed"
expect_says "which does not exist in the tree" "reporting: the reference violation printed too"

setup_repo || exit 1
write_doc page.md <<'DOC'
Run `himmelctl status`. You should see `ok` on every line.
The doctor warns when the newest report is over 36 hours old.
Version 5.C and the Cache or CI words are not check codes.
DOC
run_check --plain page.md
expect 0 "plain: a clean user page passes"
expect_says "plain language in: page.md" "plain: the OK line names the page"

for planted in \
  "See ${TK}-1 for the history." \
  "The doctor check C65 reports it." \
  "The row C55-project-mode shows it." \
  "Beware the npm-9 trap on old Node." \
  "Linux is supported; macOS is not build-verified." \
  "Scripts stay bash 3.2-safe." \
  "This was run on a clean VM." \
  "The Windows path is not tried here." \
  "Not tried here." \
  "Tested on a clean VM." \
  "Checked on a clean VM twice." \
  "The build was verified on a clean VM." \
  "We tested on a clean VM." \
  "Last week we have verified on a clean VM." \
  "### Doctor check C65"; do
  setup_repo || exit 1
  printf '%s\n' "$planted" > "$R/page.md"
  run_check --plain page.md
  expect 1 "RED plain: $planted"
  expect_says "internal wording on a user-facing page" "RED plain: names the rule for: $planted"
  expect_says "line 1:" "RED plain: reports the line for: $planted"
done

setup_repo || exit 1
write_doc page.md <<DOC
Clean line.
Second line with ${TK}-9 inside.
DOC
run_check --plain page.md
expect_says "line 2:" "RED plain: reports the offending line number"

setup_repo || exit 1
write_doc page.md <<'DOC'
Clean page.
DOC
write_doc doc.md <<'DOC'
Pick an install profile at install time.
DOC
run_check doc.md --plain page.md
expect 0 "plain: adopter docs before --plain and a clean page both pass"

run_check --plain
expect 2 "plain: --plain with no page is a usage error"

setup_repo || exit 1
write_doc page.md <<'DOC'
The signature is verified on every update.
DOC
run_check --plain page.md
expect 0 "plain: ordinary current-behaviour wording is not history"

setup_repo || exit 1
write_doc page.md <<'DOC'
Start with a clean VM.
DOC
run_check --plain page.md
expect 0 "plain: an instruction to use a clean VM is not history"

setup_repo || exit 1
write_doc page.md <<'DOC'
The rollback must be tested on a clean VM before rollout.
Run the update on a clean VM first.
DOC
run_check --plain page.md
expect 0 "plain: an instruction to test on a clean VM is not history"

run_check --plain nope.md
expect 1 "plain: a missing plain-language page is an error"
expect_says "no such plain-language page: nope.md" "plain: names the missing page"

setup_repo || exit 1
mkdir -p "$R/scripts/docs"
write_doc page.md <<DOC
Tracked in ${TK}-1.
DOC
write_doc clean.md <<'DOC'
Fine.
DOC
printf 'clean.md\n' > "$R/scripts/docs/plain-language-pages.txt"
run_check clean.md
expect 0 "plain: the list file is read when no --plain is given"
printf 'clean.md\npage.md\n' > "$R/scripts/docs/plain-language-pages.txt"
run_check clean.md
expect 1 "RED plain: a page in the list file with a ticket key fails"

setup_repo || exit 1
mkdir -p "$R/scripts/docs"
write_doc page.md <<'DOC'
Fine.
DOC
mkdir "$R/scripts/docs/plain-language-pages.txt"
run_check page.md
expect 1 "plain: an unreadable page list is an error, not a silent OK"
expect_says "cannot read plain-language page list" "plain: names the unreadable list"
rmdir "$R/scripts/docs/plain-language-pages.txt"
mkfifo "$R/scripts/docs/plain-language-pages.txt"
run_check page.md
expect 1 "plain: a page list that is not a regular file is an error, not a hang"
rm "$R/scripts/docs/plain-language-pages.txt"
ln -s missing-list.txt "$R/scripts/docs/plain-language-pages.txt"
run_check page.md
expect 1 "plain: a dangling page-list link is an error, not a skipped scan"
rm "$R/scripts/docs/plain-language-pages.txt"
printf '\n\n' > "$R/scripts/docs/plain-language-pages.txt"
run_check page.md
expect 0 "plain: an all-blank page list is no pages, not an error"

echo "test-check-doc-terms: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
