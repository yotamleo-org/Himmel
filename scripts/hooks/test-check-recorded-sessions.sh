#!/usr/bin/env bash
# Real commits and pushes in a throwaway repository, with the checks that .pre-commit-config.yaml names.
# Promise: without this check a recorded session gets into a commit, a push or a pull request unseen.
# Every session here is made up. Platform guard: bash 3.2+, git, python3.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/fixture-tempdir.sh"
T="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1: $(tr '\n' ' ' <"$T/out" | cut -c1-400)"; fails=$((fails + 1)); }

entry() { sed -n "/^ *- id: $1\$/,/^ *stages:/s/^ *entry: //p" "$ROOT/.pre-commit-config.yaml"; }
LIST=scripts/hooks/recorded-sessions-allowed.tsv
SESSION='{"type":"user","sessionId":"made-up","uuid":"u1","message":{"role":"user","content":"hello"}}'

R="$T/repo"
mkdir -p "$R/scripts/hooks" "$R/scripts/vm/boat/lib" "$T/hooks"
git init -q -b main "$R"
git init -q --bare "$T/remote.git"
cd "$R" || exit 1
git config user.name fixture
git config user.email fixture
git remote add origin "$T/remote.git"
cp "$ROOT/scripts/hooks/check-recorded-sessions.py" "$ROOT/$LIST" scripts/hooks/ 2>/dev/null
cp "$ROOT/scripts/vm/boat/lib/session-shape.py" scripts/vm/boat/lib/
mkdir fixtures
printf '%s\n' "$SESSION" >fixtures/old.jsonl
git add . && git commit -qm base && git push -q origin main
printf '#!/bin/sh\n%s\n' "$(entry recorded-sessions)" >"$T/hooks/pre-commit"
cat >"$T/hooks/pre-push" <<EOF
#!/bin/sh
read -r _ tip _ _ || exit 0
export PRE_COMMIT_TO_REF="\$tip" PRE_COMMIT_REMOTE_NAME="\$1"
$(entry recorded-sessions-push)
EOF
chmod +x "$T/hooks/pre-commit" "$T/hooks/pre-push"
git config core.hooksPath "$T/hooks"

goes() {
    local name="$1"
    shift
    if "$@" >"$T/out" 2>&1; then ok "$name"; else bad "$name"; fi
}
refused() {
    local name="$1" word="$2"
    shift 2
    if "$@" >"$T/out" 2>&1; then bad "$name (it went through)"; return; fi
    if grep -qF -- "$word" "$T/out"; then ok "$name"; else bad "$name (no '$word')"; fi
}
clean() { git reset -q --hard && git clean -qfd; }
branch() { clean && git checkout -q -b "$1" main; }
past() { git -c core.hooksPath=/dev/null commit -qm "$1"; }

branch commits
echo one >plain.txt; git add plain.txt
goes "a commit without a session goes through" git commit -m plain
goes "an empty commit goes through" git commit --allow-empty -m empty
printf '%s\n' "$SESSION" >notes.txt; git add notes.txt
refused "a commit with a session under a harmless name is refused and named" notes.txt git commit -m session
echo harmless >notes.txt
refused "the staged text counts, not the one in the folder" notes.txt git commit -m session
git add notes.txt; printf '%s\n' "$SESSION" >notes.txt
goes "a session that is not staged does not stop the commit" git commit -m harmless
clean
printf '%s\n' "$SESSION" >"ä b.jsonl"; git add .
refused "a name with a blank and an umlaut is shown" "ä b.jsonl" git commit -m session
clean
echo 'not staged' >other.txt; printf '%s\n' "$SESSION" >part.jsonl; git add .
refused "a commit of one named file is looked at too" part.jsonl git commit -m part part.jsonl
goes "only the named file counts" git commit -m other other.txt
clean
printf '%s\n' "$SESSION" | gzip >packed.gz; git add .
refused "a packed session is found" packed.gz git commit -m packed
clean
mkdir a z
python3 -c 'import sqlite3; db = sqlite3.connect("a/state.sqlite"); db.execute("create table notes (x)"); db.commit()'
cp a/state.sqlite z/plain.db; git add .
refused "a session store is found beside a copy with a harmless name" a/state.sqlite git commit -m store
grep -qF z/plain.db "$T/out" && bad "the harmless name is named too"
clean
git mv fixtures/old.jsonl fixtures/moved.jsonl
goes "a made-up session that only moves goes through" git commit -m moved
printf '%s\n' "$SESSION" >>fixtures/moved.jsonl; git add .
goes "a made-up session that is there already may change" git commit -m changed

branch listed
printf '%s\n' "$SESSION" >fixtures/new.jsonl; git add .
refused "a new made-up session without a line is refused" "$LIST" git commit -m new
printf 'fixtures/new.jsonl\ta test reads it\n' >>"$LIST"
refused "a line that is not staged does not count" fixtures/new.jsonl git commit -m new
git add .
goes "a new made-up session with a line goes through" git commit -m new
goes "and can be pushed" git push -q origin listed
printf 'fixtures/other.jsonl\n' >>"$LIST"; git add .
refused "a line without a reason is refused" "needs a path, a tab and a reason" git commit -m list

branch pushes
echo 1 >1.txt; git add .; past one
printf '%s\n' "$SESSION" >middle.jsonl; git add .; past two
at=$(git rev-parse --short=12 HEAD)
git rm -q middle.jsonl; past three
refused "a push names the session of a commit in the middle" middle.jsonl git push origin pushes
refused "and the commit" "$at" git push origin pushes
git -C "$T/remote.git" rev-parse -q --verify pushes >/dev/null && bad "the refused branch is on the other side"

git checkout -q main
printf '%s\n' "$SESSION" >fixtures/main.jsonl; git add .; past main
git -c core.hooksPath=/dev/null push -q origin main
git checkout -q -b joins main~1
echo 1 >1.txt; git add .; past one
goes "a join of main brings its made-up sessions" git merge -q --no-edit main
git reset -q --hard HEAD~1
git merge -q --no-commit --no-ff main
goes "also when the join is committed by hand" git commit -m join
goes "a push after a join of main goes through" git push -q origin joins

git init -q --bare "$T/fork.git"
git remote add fork "$T/fork.git"
refused "a first push to a new remote names the session of a new commit" middle.jsonl git push fork pushes
goes "and does not ask about what another remote has" git push -q fork joins

check() { python3 -I scripts/hooks/check-recorded-sessions.py "$@"; }
refused "a push that names only its branch is asked about that branch" middle.jsonl \
    env PRE_COMMIT_LOCAL_BRANCH=refs/heads/pushes PRE_COMMIT_REMOTE_NAME=origin python3 -I scripts/hooks/check-recorded-sessions.py --push
refused "the pull request check is red for a session" middle.jsonl check --range main~1 pushes~1
goes "and green without one" check --range main joins
refused "a state that cannot be read lets nothing through" "could not look" check --range main nowhere
goes "the pull request's checks ask it" grep -F 'check-recorded-sessions.py --range HEAD^1 HEAD' "$ROOT/.github/workflows/pr.yml"

[ "$fails" -eq 0 ] || { echo "test-check-recorded-sessions: $fails failed"; exit 1; }
echo "test-check-recorded-sessions: all passed"
