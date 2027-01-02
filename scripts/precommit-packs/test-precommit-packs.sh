#!/usr/bin/env bash
# test-precommit-packs.sh — hermetic suite for scripts/precommit-packs/run.sh and its adopt.sh wiring.
# Pack scenarios use throwaway repos and a fake HOME; the adopt scenarios source the shared adopt fixture.

# shellcheck disable=SC2154,SC2016 # the adopt fixture, sourced below, assigns work, adopt, pchome and the rest; printf bodies are literal scripts
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
run_sh="$here/run.sh"
tmp="$(mktemp -d -t "himmel-packs-test.XXXXXX")" || exit 1
fakehome="$tmp/home"; mkdir -p "$fakehome"
trap 'rm -rf "$tmp"' EXIT
passed=0
ok() { passed=$((passed + 1)); echo "ok: $1"; }
fail() { echo "FAIL: $1" >&2; exit 1; }

have_shellcheck=0
command -v shellcheck >/dev/null 2>&1 && have_shellcheck=1
gl_real="$(PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin" command -v gitleaks || true)"
have_gitleaks=0
if [ -n "$gl_real" ] && [ -x "$gl_real" ]; then
  have_gitleaks=1
  mkdir -p "$fakehome/.local/bin"
  ln -sf "$gl_real" "$fakehome/.local/bin/gitleaks"
  gl_real="$fakehome/.local/bin/gitleaks"
fi

sandbox="$tmp/sandbox-bin"; mkdir -p "$sandbox"
for t in bash git sed grep tr head tail awk cat mktemp rm uname dirname cut sort uniq wc env basename mkdir cp mv chmod printf find ls; do
  src="$(command -v "$t" 2>/dev/null || true)"
  [ -n "$src" ] && [ -x "$src" ] && ln -sf "$src" "$sandbox/$t"
done
python_flag="$tmp/python3-ran"
printf '#!/bin/sh\n: > "%s"\nexit 99\n' "$python_flag" > "$sandbox/python3"
printf '#!/bin/sh\n: > "%s.stat"\nexit 99\n' "$python_flag" > "$sandbox/stat"
chmod +x "$sandbox/python3" "$sandbox/stat"

mkrepo() {
  local r="$tmp/$1"
  mkdir -p "$r"
  HOME="$fakehome" git -C "$r" init -q -b feat/work
  HOME="$fakehome" git -C "$r" config user.email t@example.invalid
  HOME="$fakehome" git -C "$r" config user.name T
  printf '%s\n' "$r"
}

run_pack() {
  local repo="$1"; shift
  ( cd "$repo" && HOME="$fakehome" PATH="/usr/bin:/bin:/usr/sbin:/sbin" bash "$run_sh" "$@" ) 2>&1
}

aws_key() { printf '%s%s' 'AKIA' 'QYLPMN5HHFOSR3UK'; }

if [ "$have_gitleaks" -eq 1 ]; then
  r="$(mkrepo secret)"
  printf 'aws = "%s"\n' "$(aws_key)" > "$r/creds.txt"
  git -C "$r" add creds.txt
  out="$(run_pack "$r" --stage pre-commit --pack core)"; rc=$?
  [ "$rc" -ne 0 ] || fail "core: a staged AWS key was not refused ($out)"
  case "$out" in *"$(aws_key)"*) fail "core: the secret appeared unredacted in the output" ;; esac
  case "$out" in *REDACTED*) ;; *) fail "core: gitleaks output was not redacted" ;; esac
  ok "core refuses a staged secret and redacts it"

  r="$(mkrepo sha)"
  sha40="$(printf 'a%.0s' $(seq 1 8))0123456789abcdef0123456789abcdef"
  sha64="${sha40}${sha40:0:24}"
  printf 'secret_key = "%s"\napi_key = "%s"\n' "${sha40:0:40}" "${sha64:0:64}" > "$r/pins.txt"
  git -C "$r" add pins.txt
  out="$(run_pack "$r" --stage pre-commit --pack core)"; rc=$?
  [ "$rc" -eq 0 ] || fail "core: a bare 40/64-hex git SHA was refused ($out)"
  ok "core passes 40/64-hex SHAs through the anchored allowlist"
else
  echo "skip: gitleaks not installed — secret, SHA, conflict-marker, Markdown and clone scenarios not run"
fi

r="$(mkrepo conflict)"
printf 'a\n<<<<<<< HEAD\nb\n=======\nc\n>>>>>>> other\n' > "$r/f.txt"
git -C "$r" add f.txt
if [ "$have_gitleaks" -eq 1 ]; then
  out="$(run_pack "$r" --stage pre-commit --pack core)"; rc=$?
  [ "$rc" -ne 0 ] || fail "core: staged conflict markers were not refused"
  case "$out" in *"conflict markers"*) ;; *) fail "core: refusal did not name conflict markers ($out)" ;; esac
  ok "core refuses staged conflict markers"
  out="$(cd "$r" && env HOME="$fakehome" PATH="/usr/bin:/bin:/usr/sbin:/sbin" LC_ALL=xx_NONE "$BASH" "$run_sh" --stage pre-commit --pack core 2>&1)"; lang_rc=$?
  [ "$lang_rc" -eq "$rc" ] || fail "core: with a missing language the pack ended with $lang_rc, not $rc ($out)"
  case "$out" in *"conflict markers"*) ;; *) fail "core: with a missing language the refusal did not name conflict markers ($out)" ;; esac
  ! grep -q 'run.sh: .*setlocale' <<< "$out" || fail "core: the pack switches the language of bash itself ($out)"
  ok "core never switches the language of bash itself"
  r="$(mkrepo markdown)"
  printf 'line one  \nline two  \n\ttabbed\n' > "$r/doc.md"
  git -C "$r" add doc.md
  out="$(run_pack "$r" --stage pre-commit --pack core)"; rc=$?
  [ "$rc" -eq 0 ] || fail "core: a Markdown two-space hard break was refused ($out)"
  ok "core passes Markdown hard line breaks"
fi

r="$(mkrepo push)"
zero=0000000000000000000000000000000000000000
sha1="$(printf '1%.0s' $(seq 1 40))"
push_stdin() { printf 'refs/heads/%s %s refs/heads/%s %s\n' "$1" "$sha1" "$2" "$zero"; }
out="$(push_stdin feat/work main | run_pack "$r" --stage pre-push --pack core -- origin url)"; rc=$?
[ "$rc" -ne 0 ] || fail "pre-push: a raw-stdin push to main was allowed"
case "$out" in *"protected branch 'main'"*) ;; *) fail "pre-push: refusal text missing ($out)" ;; esac
out="$(push_stdin feat/work release/v1 | run_pack "$r" --stage pre-push --pack core -- origin url)"; rc=$?
[ "$rc" -eq 0 ] || fail "pre-push: release/v1 was refused ($out)"
out="$(push_stdin feat/work dependabot/npm/x | run_pack "$r" --stage pre-push --pack core -- origin url)"; rc=$?
[ "$rc" -eq 0 ] || fail "pre-push: dependabot/* was refused ($out)"
out="$(printf 'refs/heads/x %s refs/heads/master %s\n' "$zero" "$sha1" | run_pack "$r" --stage pre-push --pack core -- origin url)"; rc=$?
[ "$rc" -ne 0 ] || fail "pre-push: deleting master was allowed"
case "$out" in *deletion*) ;; *) fail "pre-push: deletion not named ($out)" ;; esac
ok "pre-push (raw stdin) refuses main/master, allows release/* and dependabot/*"

out="$( cd "$r" && HOME="$fakehome" PATH="/usr/bin:/bin" PRE_COMMIT=1 PRE_COMMIT_REMOTE_BRANCH=refs/heads/main PRE_COMMIT_TO_REF="$sha1" PRE_COMMIT_FROM_REF="$zero" PRE_COMMIT_REMOTE_NAME=origin PRE_COMMIT_REMOTE_URL=u bash "$run_sh" --stage pre-push --pack core < /dev/null 2>&1 )"; rc=$?
[ "$rc" -ne 0 ] || fail "pre-push: a pre-commit-framework push to main was allowed"
out="$( cd "$r" && HOME="$fakehome" PATH="/usr/bin:/bin" PRE_COMMIT=1 PRE_COMMIT_REMOTE_BRANCH=refs/heads/release/v1 PRE_COMMIT_TO_REF="$sha1" PRE_COMMIT_FROM_REF="$zero" bash "$run_sh" --stage pre-push --pack core < /dev/null 2>&1 )"; rc=$?
[ "$rc" -eq 0 ] || fail "pre-push: a pre-commit-framework push to release/v1 was refused ($out)"
ok "pre-push honours the PRE_COMMIT_* environment of the pre-commit framework"

out="$( cd "$r" && HOME="$fakehome" PATH="/usr/bin:/bin" PRE_COMMIT=1 PRE_COMMIT_REMOTE_BRANCH='' bash "$run_sh" --stage pre-push --pack core < /dev/null 2>&1 )"; rc=$?
[ "$rc" -ne 0 ] || fail "pre-push: a framework push that names no remote branch was allowed ($out)"
case "$out" in *"without PRE_COMMIT_REMOTE_BRANCH"*) ;; *) fail "pre-push: the unknown branch was not named ($out)" ;; esac
ok "pre-push refuses a framework run that names no remote branch"

out="$(push_stdin feat/work topic | PRE_COMMIT=1 PRE_COMMIT_REMOTE_BRANCH='' run_pack "$r" --stage pre-push --pack core)"; rc=$?
[ "$rc" -eq 0 ] || fail "pre-push: a raw-stdin push was refused because PRE_COMMIT=1 was inherited ($out)"
ok "pre-push judges the stdin ref lines when PRE_COMMIT=1 is inherited"

out="$(push_stdin feat/work trunk | HIMMEL_PROTECTED_BRANCHES=trunk run_pack "$r" --stage pre-push --pack core -- origin url)"; rc=$?
[ "$rc" -ne 0 ] || fail "pre-push: configured protectedBranches=trunk not honoured"
ok "pre-push honours configured protectedBranches"

r="$(mkrepo msg)"
printf 'feat(x): add the thing\n\nbody\n' > "$tmp/m1"
printf 'did stuff\n' > "$tmp/m2"
printf 'feat: ACME-12 add\n' > "$tmp/m3"
printf '# comment first\nfix: ok\n' > "$tmp/m4"
run_pack "$r" --stage commit-msg --pack core -- "$tmp/m1" >/dev/null || fail "commit-msg: a conventional message was refused"
out="$(run_pack "$r" --stage commit-msg --pack core -- "$tmp/m2")"; rc=$?
[ "$rc" -ne 0 ] || fail "commit-msg: a non-conventional message was accepted"
CONVENTIONAL_COMMITS=pull-requests run_pack "$r" --stage commit-msg --pack core -- "$tmp/m2" >/dev/null || fail "commit-msg: a free title was refused although only pull requests are checked"
run_pack "$r" --stage commit-msg --pack core -- "$tmp/m1" >/dev/null || fail "commit-msg: ticket must be optional by default"
out="$(HIMMEL_TICKET_REQUIRED=true run_pack "$r" --stage commit-msg --pack core -- "$tmp/m1")"; rc=$?
[ "$rc" -ne 0 ] || fail "commit-msg: ticketRequired=true did not require a ticket"
HIMMEL_TICKET_REQUIRED=true run_pack "$r" --stage commit-msg --pack core -- "$tmp/m3" >/dev/null || fail "commit-msg: a ticketed message was refused"
run_pack "$r" --stage commit-msg --pack core -- "$tmp/m4" >/dev/null || fail "commit-msg: comment lines must be skipped"
mkdir -p "$r/.himmel"
printf '{ "ticketRequired": true, "ticketPattern": "ACME-[0-9]+" }\n' > "$r/.himmel/config.json"
out="$(run_pack "$r" --stage commit-msg --pack core -- "$tmp/m1")"; rc=$?
[ "$rc" -ne 0 ] || fail "commit-msg: ticketRequired from the repo config was not applied"
ok "commit-msg: conventional by default, ticket only when configured"
for kind in fixup squash amend; do
  printf '%s! feat: x\n' "$kind" > "$tmp/m5"
  printf '%s! feat: x ACME-12\n' "$kind" > "$tmp/m6"
  run_pack "$r" --stage commit-msg --pack core -- "$tmp/m5" >/dev/null && fail "commit-msg: ticketRequired=true let '$kind! feat: x' through without a ticket"
  run_pack "$r" --stage commit-msg --pack core -- "$tmp/m6" >/dev/null || fail "commit-msg: '$kind! feat: x ACME-12' was refused"
done
ok "commit-msg: fixup!, squash! and amend! subjects still need the ticket"

printf 'fix: ACME-x add\n' > "$tmp/m5"
out="$(run_pack "$r" --stage commit-msg --pack core -- "$tmp/m5")"; rc=$?
[ "$rc" -ne 0 ] || fail "config.json: ticketPattern 'ACME-[0-9]+' lost its character class (ACME-x accepted)"
case "$out" in *"matching ACME-[0-9]+"*) ;; *) fail "config.json: ticketPattern character class corrupted ($out)" ;; esac
run_pack "$r" --stage commit-msg --pack core -- "$tmp/m3" >/dev/null || fail "config.json: ticketPattern 'ACME-[0-9]+' refused a matching id"
zero=0000000000000000000000000000000000000000
printf '{ "protectedBranches": [ "rel[0-9]*", "trunk" ] }\n' > "$r/.himmel/config.json"
out="$(printf 'refs/heads/feat/work %s refs/heads/rel5 %s\n' "$(printf '1%.0s' $(seq 1 40))" "$zero" | run_pack "$r" --stage pre-push --pack core -- origin url)"; rc=$?
[ "$rc" -ne 0 ] || fail "config.json: protectedBranches glob 'rel[0-9]*' lost its character class (rel5 allowed)"
case "$out" in *"protected: rel[0-9]*,trunk"*) ;; *) fail "config.json: array value corrupted ($out)" ;; esac
ok "config.json: bracket character classes survive in string and array values"

r="$(mkrepo globcwd)"
mkdir -p "$r/release" "$r/.himmel"
printf 'x\n' > "$r/release/v1"
printf '{ "protectedBranches": [ "release/*" ] }\n' > "$r/.himmel/config.json"
out="$(printf 'refs/heads/feat/work %s refs/heads/release/v2 %s\n' "$(printf '1%.0s' $(seq 1 40))" "$zero" | run_pack "$r" --stage pre-push --pack core -- origin url)"; rc=$?
[ "$rc" -ne 0 ] || fail "pre-push: protectedBranches 'release/*' was expanded against files in the work tree (release/v2 allowed)"
ok "pre-push: a protectedBranches glob is not expanded against the work tree"

if [ "$have_gitleaks" -eq 1 ]; then
  rm -f "$python_flag" "$python_flag.stat"
  r="$(mkrepo nopython)"
  printf 'hello\n' > "$r/ok.txt"
  git -C "$r" add ok.txt
  gl_dir="$(dirname "$gl_real")"
  out="$( cd "$r" && HOME="$fakehome" PATH="$sandbox" HIMMEL_PACK_PATH_EXTRA="$gl_dir" "$sandbox/bash" "$run_sh" --stage pre-commit --pack core 2>&1 )"; rc=$?
  [ "$rc" -eq 0 ] || fail "core: failed under a minimal PATH with a python3 trap ($out)"
  [ ! -e "$python_flag" ] || fail "core: invoked python3"
  ok "core runs on a macOS-GUI-style PATH and never calls python3"
  out="$(run_pack "$r" --stage pre-commit --pack core)"; rc=$?
  [ "$rc" -eq 0 ] || fail "core: failed under PATH=/usr/bin:/bin:/usr/sbin:/sbin ($out)"
  ok "core finds Homebrew gitleaks from PATH=/usr/bin:/bin:/usr/sbin:/sbin"
fi

r="$(mkrepo nogl)"
printf 'hello\n' > "$r/ok.txt"
git -C "$r" add ok.txt
out="$( cd "$r" && HOME="$fakehome" PATH="$sandbox" HIMMEL_PACK_PATH_EXTRA="" "$sandbox/bash" "$run_sh" --stage pre-commit --pack core 2>&1 )"; rc=$?
[ "$rc" -ne 0 ] || fail "core: allowed a commit with gitleaks absent"
case "$out" in *"gitleaks not found"*"Install it:"*) ;; *) fail "core: no install hint with gitleaks absent ($out)" ;; esac
case "$(uname -s)" in Darwin) case "$out" in *"brew install gitleaks"*) ;; *) fail "core: macOS hint missing" ;; esac ;; esac
ok "core fails closed with an install hint when gitleaks is absent"

r="$(mkrepo hygiene)"
dd if=/dev/zero bs=1024 count=1100 2>/dev/null | tr '\0' 'x' > "$r/big.bin"
printf 'small\n' > "$r/small.txt"
git -C "$r" add big.bin small.txt
rm -f "$r/big.bin"
rm -f "$python_flag.stat"
out="$( cd "$r" && HOME="$fakehome" PATH="$sandbox" HIMMEL_PACK_PATH_EXTRA="" "$sandbox/bash" "$run_sh" --stage pre-commit --pack hygiene 2>&1 )"; rc=$?
[ "$rc" -ne 0 ] || fail "hygiene: a 1.1 MiB staged blob was allowed"
case "$out" in *"large staged file: big.bin"*) ;; *) fail "hygiene: refusal did not name big.bin ($out)" ;; esac
case "$out" in *small.txt*) fail "hygiene: small.txt was flagged" ;; esac
[ ! -e "$python_flag.stat" ] || fail "hygiene: called stat"
out="$(HIMMEL_HYGIENE_MAX_KIB=2048 run_pack "$r" --stage pre-commit --pack hygiene)"; rc=$?
[ "$rc" -eq 0 ] || fail "hygiene: a raised hygieneMaxKiB did not admit the blob ($out)"
ok "hygiene reads staged blob sizes from the object database, no stat"

r="$(mkrepo ws)"
printf 'trailing   \n' > "$r/w.txt"
git -C "$r" add w.txt
out="$(run_pack "$r" --stage pre-commit --pack hygiene)"; rc=$?
[ "$rc" -ne 0 ] || fail "hygiene: trailing whitespace was allowed"
case "$out" in *"w.txt:1:"*) ;; *) fail "hygiene: the whitespace line was not located ($out)" ;; esac
case "$out" in *"+trailing"*) fail "hygiene: printed the staged line ($out)" ;; esac
ok "hygiene refuses trailing whitespace without printing the line"

r="$(mkrepo typo)"
out="$(run_pack "$r" --stage pre-commit --pack cores)"; rc=$?
[ "$rc" -ne 0 ] || fail "packs: a misspelt pack name turned every check off"
case "$out" in *"unknown pack 'cores'"*) ;; *) fail "packs: the refusal did not name the unknown pack ($out)" ;; esac
ok "an unknown pack name is refused"

r="$(mkrepo rawfail)"
printf 'small\n' > "$r/small.txt"
git -C "$r" add small.txt
stub="$tmp/git-raw-fails"; mkdir -p "$stub"
printf '#!/bin/sh\ncase " $* " in *" --raw "*) exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$stub/git"
chmod +x "$stub/git"
out="$( cd "$r" && HOME="$fakehome" PATH="$stub:$sandbox" HIMMEL_PACK_PATH_EXTRA="" "$sandbox/bash" "$run_sh" --stage pre-commit --pack hygiene 2>&1 )"; rc=$?
[ "$rc" -ne 0 ] || fail "hygiene: passed although git could not list the staged files ($out)"
ok "hygiene refuses when git cannot list the staged files"
stub="$tmp/git-size-fails"; mkdir -p "$stub"
printf '#!/bin/sh\ncase " $* " in *" --batch-check="*) exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$stub/git"
chmod +x "$stub/git"
out="$( cd "$r" && HOME="$fakehome" PATH="$stub:$sandbox" HIMMEL_PACK_PATH_EXTRA="" "$sandbox/bash" "$run_sh" --stage pre-commit --pack hygiene 2>&1 )"; rc=$?
[ "$rc" -ne 0 ] || fail "hygiene: passed although git could not size the staged files ($out)"
case "$out" in *"could not size the staged files"*) ;; *) fail "hygiene: the size failure was not named ($out)" ;; esac
ok "hygiene refuses when git cannot size the staged files"

r="$(mkrepo tilde)"
mkdir -p "$fakehome/myhooks"
printf '[core]\n\thooksPath = ~/myhooks\n' >> "$r/.git/config"
out="$(run_pack "$r" --stage pre-commit --pack core)"
case "$out" in *"does not exist"*) fail "core: a ~ in core.hooksPath was read literally ($out)" ;; esac
case "$out" in *"resolves outside this repository"*"/myhooks)"*) ;; *) fail "core: the expanded ~ path was not judged ($out)" ;; esac
ok "core reads core.hooksPath the way git does"

r="$(mkrepo spaced)"
out="$(push_stdin topic main | run_pack "$r" --stage pre-push --pack "core shell")"; rc=$?
[ "$rc" -ne 0 ] || fail "packs: a space-separated list turned every check off ($out)"
case "$out" in *"protected branch 'main'"*) ;; *) fail "packs: 'core shell' ran no branch check ($out)" ;; esac
out="$(run_pack "$r" --stage pre-commit --pack "  ")"; rc=$?
[ "$rc" -ne 0 ] || fail "packs: a list that names no pack passed"
case "$out" in *"no pack named"*) ;; *) fail "packs: the empty list was refused for another reason ($out)" ;; esac
if [ "$have_gitleaks" -eq 1 ]; then
  printf 'aws = "%s"\n' "$(aws_key)" > "$r/creds.txt"
  git -C "$r" add creds.txt
  out="$(run_pack "$r" --stage pre-commit --pack "core shell")"
  case "$out" in *REDACTED*) ;; *) fail "packs: 'core shell' ran no secret scan ($out)" ;; esac
fi
ok "a space-separated pack list runs its checks and an empty one is refused"

r="$(mkrepo spacedbranches)"
out="$(push_stdin topic master | HIMMEL_PROTECTED_BRANCHES="main master" run_pack "$r" --stage pre-push --pack core)"; rc=$?
[ "$rc" -ne 0 ] || fail "pre-push: a space-separated protectedBranches protected nothing ($out)"
out="$(push_stdin topic topic | HIMMEL_PROTECTED_BRANCHES=" , " run_pack "$r" --stage pre-push --pack core)"; rc=$?
[ "$rc" -ne 0 ] || fail "pre-push: a protectedBranches that names no branch was accepted"
ok "protectedBranches takes commas or spaces and an empty list is refused"

r="$(mkrepo merge)"
HOME="$fakehome" git -C "$r" commit -q --allow-empty -m "chore: base"
HOME="$fakehome" git -C "$r" checkout -q -b side
HOME="$fakehome" git -C "$r" commit -q --allow-empty -m "chore: theirs"
HOME="$fakehome" git -C "$r" checkout -q feat/work
HOME="$fakehome" git -C "$r" commit -q --allow-empty -m "chore: ours"
HOME="$fakehome" git -C "$r" merge -q --no-ff --no-commit side >/dev/null 2>&1 || fail "merge fixture"
printf 'Integrate release\n' > "$tmp/merge-msg"
out="$(run_pack "$r" --stage commit-msg --pack core -- "$tmp/merge-msg")"; rc=$?
[ "$rc" -eq 0 ] || fail "commit-msg: a merge commit's own message was refused ($out)"
ok "commit-msg lets a merge commit keep its own message"

r="$(mkrepo nomerge)"
HOME="$fakehome" git -C "$r" commit -q --allow-empty -m "chore: base"
printf "Merge branch 'side'\n" > "$tmp/not-merge-msg"
out="$(run_pack "$r" --stage commit-msg --pack core -- "$tmp/not-merge-msg")"; rc=$?
[ "$rc" -ne 0 ] || fail "commit-msg: a merge subject was taken outside a merge"
ok "commit-msg takes a merge subject only in a merge"

printf 'Revert "chore: base"\n' > "$tmp/not-revert-msg"
out="$(run_pack "$r" --stage commit-msg --pack core -- "$tmp/not-revert-msg")"; rc=$?
[ "$rc" -ne 0 ] || fail "commit-msg: a revert subject naming no reverted commit was taken"
base_sha="$(git -C "$r" rev-parse HEAD)"
printf 'Revert "something else"\n\nThis reverts commit %s.\n' "$base_sha" > "$tmp/other-revert-msg"
out="$(run_pack "$r" --stage commit-msg --pack core -- "$tmp/other-revert-msg")"; rc=$?
[ "$rc" -ne 0 ] || fail "commit-msg: a revert subject that does not quote the named commit was taken"
printf 'Revert "chore: base"\n\nThis reverts commit %s.\n' "$(printf 'b%.0s' $(seq 1 40))" > "$tmp/absent-revert-msg"
out="$(run_pack "$r" --stage commit-msg --pack core -- "$tmp/absent-revert-msg")"; rc=$?
[ "$rc" -ne 0 ] || fail "commit-msg: a revert naming a commit that does not exist was taken"
HOME="$fakehome" git -C "$r" checkout -q -b side
printf 'b\n' > "$r/side.txt"; git -C "$r" add side.txt
HOME="$fakehome" git -C "$r" commit -q -m "chore: theirs"
HOME="$fakehome" git -C "$r" checkout -q feat/work
printf 'c\n' > "$r/ours.txt"; git -C "$r" add ours.txt
HOME="$fakehome" git -C "$r" commit -q -m "chore: ours"
HOME="$fakehome" git -C "$r" merge -q --no-ff --no-edit side || fail "merge fixture for the revert rows"
for merge_parent in "-m 1" ""; do
  # shellcheck disable=SC2086
  HOME="$fakehome" git -C "$r" revert --no-edit $merge_parent HEAD >/dev/null || fail "revert fixture"
  git -C "$r" log -1 --format=%B > "$tmp/revert-msg"
  out="$(run_pack "$r" --stage commit-msg --pack core -- "$tmp/revert-msg")"; rc=$?
  [ "$rc" -eq 0 ] || fail "commit-msg: git's revert message was refused ($out)"
  HOME="$fakehome" git -C "$r" checkout -q -b "after${merge_parent:+-merge}"
  [ -z "$merge_parent" ] || { printf 'd\n' > "$r/plain.txt"; git -C "$r" add plain.txt; HOME="$fakehome" git -C "$r" commit -q -m "chore: plain"; }
done
ok "commit-msg takes a revert subject only when it names the reverted commit"

r="$(mkrepo jsonesc)"
mkdir -p "$r/.himmel"
printf '%s\n' '{"ticketRequired": true, "ticketPattern": "ACME\\.[0-9]+"}' > "$r/.himmel/config.json"
printf 'feat: add a thing ACME.12\n' > "$tmp/json-msg"
out="$(run_pack "$r" --stage commit-msg --pack core -- "$tmp/json-msg")"; rc=$?
[ "$rc" -eq 0 ] || fail "config.json: an escaped ticketPattern was not unescaped ($out)"
ok "config.json: string values are unescaped"

r="$(mkrepo gitlink)"
git -C "$r" update-index --add --cacheinfo "160000,1234567$(printf '0%.0s' $(seq 1 33)),vendored.sh"
out="$(run_pack "$r" --stage pre-commit --pack hygiene)"; rc=$?
[ "$rc" -eq 0 ] || fail "hygiene: a staged submodule was read as a large file ($out)"
if command -v shellcheck >/dev/null 2>&1; then
  out="$(run_pack "$r" --stage pre-commit --pack shell)"; rc=$?
  [ "$rc" -eq 0 ] || fail "shell: a staged submodule named like a script was refused ($out)"
fi
ok "a staged submodule is not read as a file"

if command -v shellcheck >/dev/null 2>&1; then
  r="$(mkrepo shellfail)"
  printf '#!/bin/sh\necho ok\n' > "$r/a.sh"
  git -C "$r" add a.sh
  for word in --name-only show; do
    stub="$tmp/git-fails$word"; mkdir -p "$stub"
    printf '#!/bin/sh\ncase " $* " in *" %s "*) exit 128 ;; esac\nexec "%s" "$@"\n' "$word" "$(command -v git)" > "$stub/git"
    chmod +x "$stub/git"
    out="$( cd "$r" && HOME="$fakehome" PATH="$stub:/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v shellcheck)")" bash "$run_sh" --stage pre-commit --pack shell 2>&1 )"; rc=$?
    [ "$rc" -ne 0 ] || fail "shell: passed although git $word failed ($out)"
    case "$word" in show) want="cannot read the staged a.sh" ;; *) want="could not list the staged files" ;; esac
    case "$out" in *"$want"*) ;; *) fail "shell: git $word failed but the refusal says something else ($out)" ;; esac
  done
  ok "shell pack refuses when git cannot list or read the staged scripts"

  r="$(mkrepo shelllink)"
  ln -s 'no such (target' "$r/link.sh"
  git -C "$r" add link.sh
  out="$( cd "$r" && HOME="$fakehome" PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v shellcheck)")" bash "$run_sh" --stage pre-commit --pack shell 2>&1 )"; rc=$?
  [ "$rc" -eq 0 ] || fail "shell: a staged symlink named like a script was linted as one ($out)"
  ok "shell pack leaves a staged symlink alone"

  r="$(mkrepo typechange)"
  ln -s nowhere "$r/t.sh"
  git -C "$r" add t.sh
  HOME="$fakehome" git -C "$r" commit -q -m "chore: link"
  rm "$r/t.sh"
  printf '#!/bin/sh\necho $1\n' > "$r/t.sh"
  git -C "$r" add t.sh
  out="$( cd "$r" && HOME="$fakehome" PATH="/usr/bin:/bin:/usr/sbin:/sbin:$(dirname "$(command -v shellcheck)")" bash "$run_sh" --stage pre-commit --pack shell 2>&1 )"; rc=$?
  [ "$rc" -ne 0 ] || fail "shell: a symlink turned into a broken script was not linted ($out)"
  case "$out" in *t.sh*) ;; *) fail "shell: the typechanged script was not named ($out)" ;; esac
  out="$(HIMMEL_HYGIENE_MAX_KIB=0 run_pack "$r" --stage pre-commit --pack hygiene)"; rc=$?
  [ "$rc" -ne 0 ] || fail "hygiene: a symlink turned into a file was not sized ($out)"
  case "$out" in *"large staged file: t.sh"*) ;; *) fail "hygiene: the typechanged file was not named ($out)" ;; esac
  ok "a staged typechange is sized and linted"
fi

if [ "$have_gitleaks" -eq 1 ]; then
  r="$(mkrepo attr)"
  printf '*.txt whitespace=blank-at-eol\n' > "$r/.gitattributes"
  printf 'trailing   \n' > "$r/w.txt"
  git -C "$r" add .gitattributes w.txt
  out="$(run_pack "$r" --stage pre-commit --pack core)"; rc=$?
  [ "$rc" -eq 0 ] || fail "core: trailing space was refused as a conflict marker ($out)"
  ok "core looks for conflict markers only, whatever .gitattributes says"
fi

if command -v shellcheck >/dev/null 2>&1; then
  r="$(mkrepo shellrc)"
  mkdir -p "$r/sub"
  printf 'disable=SC2086\n' > "$r/.shellcheckrc"
  printf '#!/bin/sh\necho $1\n' > "$r/sub/a.sh"
  git -C "$r" add .shellcheckrc sub/a.sh
  out="$(run_pack "$r" --stage pre-commit --pack shell)"; rc=$?
  [ "$rc" -eq 0 ] || fail "shell: the project's .shellcheckrc was not read ($out)"
  ok "shell pack reads the project's .shellcheckrc"
fi

if command -v shellcheck >/dev/null 2>&1; then
  r="$(mkrepo shell)"
  printf '#!/bin/sh\necho $1\n' > "$r/bad.sh"
  printf '#!/bin/sh\necho "$1"\n' > "$r/good.sh"
  git -C "$r" add bad.sh good.sh
  out="$(run_pack "$r" --stage pre-commit --pack shell)"; rc=$?
  [ "$rc" -ne 0 ] || fail "shell: an unquoted \$1 was allowed"
  case "$out" in *"bad.sh"*) ;; *) fail "shell: output did not name bad.sh ($out)" ;; esac
  git -C "$r" reset -q bad.sh
  out="$(run_pack "$r" --stage pre-commit --pack shell)"; rc=$?
  [ "$rc" -eq 0 ] || fail "shell: a clean script was refused ($out)"
  ok "shell pack runs shellcheck on staged scripts"
fi

if [ "$have_gitleaks" -eq 1 ]; then
  r="$(mkrepo realcommit)"
  mkdir -p "$r/.git/hooks"
  printf '#!/bin/sh\nexec bash "%s" --stage pre-commit --pack core -- "$@"\n' "$run_sh" > "$r/.git/hooks/pre-commit"
  printf '#!/bin/sh\nexec bash "%s" --stage commit-msg --pack core -- "$@"\n' "$run_sh" > "$r/.git/hooks/commit-msg"
  chmod +x "$r/.git/hooks/pre-commit" "$r/.git/hooks/commit-msg"
  printf 'seed\n' > "$r/seed.txt"
  git -C "$r" add seed.txt
  HOME="$fakehome" PATH="/usr/bin:/bin:/usr/sbin:/sbin" git -C "$r" -c commit.gpgsign=false commit -q -m "feat: seed" || fail "real commit: seed commit refused"
  printf 'aws = "%s"\n' "$(aws_key)" > "$r/seed.txt"
  out="$(HOME="$fakehome" PATH="/usr/bin:/bin:/usr/sbin:/sbin" git -C "$r" -c commit.gpgsign=false commit -q -m "feat: path-limited" -- seed.txt 2>&1)"; rc=$?
  [ "$rc" -ne 0 ] || fail "real commit: 'git commit <file>' skipped the scan (GIT_INDEX_FILE not preserved)"
  case "$out" in *REDACTED*) ;; *) fail "real commit: 'git commit <file>' was refused for another reason ($out)" ;; esac
  out="$(HOME="$fakehome" PATH="/usr/bin:/bin:/usr/sbin:/sbin" git -C "$r" -c commit.gpgsign=false commit -q -a -m "feat: all" 2>&1)"; rc=$?
  [ "$rc" -ne 0 ] || fail "real commit: 'git commit -a' skipped the scan"
  case "$out" in *REDACTED*) ;; *) fail "real commit: 'git commit -a' was refused for another reason ($out)" ;; esac
  git -C "$r" checkout -q -- seed.txt || fail "real commit: failed to restore the fixture"
  out="$(HOME="$fakehome" PATH="/usr/bin:/bin:/usr/sbin:/sbin" git -C "$r" -c commit.gpgsign=false commit -q --allow-empty -m "bad message" 2>&1)"; rc=$?
  [ "$rc" -ne 0 ] || fail "real commit: commit-msg did not receive the message file"
  case "$out" in *"conventional commit"*) ;; *) fail "real commit: the bad message was refused for another reason ($out)" ;; esac
  ok "real git commit paths: <file>, -a and commit-msg all reach the pack"

  r="$(mkrepo cdpath)"
  mkdir -p "$r/.git/hooks/pk"
  cp "$run_sh" "${run_sh%/*}/canon.sh" "${run_sh%/*}/gitleaks-default.toml" "$r/.git/hooks/pk/"
  printf '#!/bin/sh\nexec bash "${0%%/*}/pk/run.sh" --stage pre-commit --pack core -- "$@"\n' > "$r/.git/hooks/pre-commit"
  chmod +x "$r/.git/hooks/pre-commit"
  printf 'seed\n' > "$r/seed.txt"
  git -C "$r" add seed.txt
  out="$(CDPATH=. HOME="$fakehome" PATH="/usr/bin:/bin:/usr/sbin:/sbin" git -C "$r" -c commit.gpgsign=false commit -q -m "feat: seed" 2>&1)" \
    || fail "CDPATH: a clean commit through the installed hook was refused ($out)"
  printf 'aws = "%s"\n' "$(aws_key)" > "$r/seed.txt"
  out="$(CDPATH=. HOME="$fakehome" PATH="/usr/bin:/bin:/usr/sbin:/sbin" git -C "$r" -c commit.gpgsign=false commit -q -a -m "feat: key" 2>&1)"; rc=$?
  [ "$rc" -ne 0 ] || fail "CDPATH: a staged key passed the installed hook"
  case "$out" in *REDACTED*) ;; *) fail "CDPATH: the key was refused for another reason ($out)" ;; esac
  ok "a commit through an installed hook with CDPATH exported is scanned"
fi

echo "pack scenarios passed: $passed"

# shellcheck source=scripts/lib/adopt-test-fixture.sh
# shellcheck disable=SC1091,SC2154
. "$here/../lib/adopt-test-fixture.sh"

adopt_target() {
  local name="$1" hookspath="${2:-}" t="$work/pk-$1" b="$work/pk-bin-$1"
  mkdir -p "$t" "$b"
  HOME="$pchome" git -C "$t" init -q
  HOME="$pchome" git -C "$t" config user.email t@example.invalid
  HOME="$pchome" git -C "$t" config user.name T
  [ -z "$hookspath" ] || HOME="$pchome" git -C "$t" config core.hooksPath "$hookspath"
  PATH="$b:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" --profile core --scope project --target "$t" 2>&1 \
    || fail "adopt $name failed"
}

for case_name in default hookspath; do
  hp=""; [ "$case_name" = default ] || hp="native hooks"
  out="$(adopt_target "$case_name" "$hp")"; adopt_rc=$?
  [ "$adopt_rc" -eq 0 ] || fail "adopt $case_name exited $adopt_rc ($out)"
  t="$work/pk-$case_name"
  hooks="$t/.git/hooks"; payload="$hooks/himmel-payload"
  if [ "$case_name" != default ]; then
    hooks="$t/$hp"; payload="$t/.git/himmel-payload"
    [ ! -e "$hooks/himmel-payload" ] || fail "$case_name: himmel-payload landed inside the tracked core.hooksPath directory"
    untracked="$(HOME="$pchome" git -C "$t" status --porcelain --untracked-files=all)" || fail "$case_name: git status failed"
    ! grep -q himmel-payload <<< "$untracked" \
      || fail "$case_name: himmel-payload shows up as untracked in the work tree"
  fi
  [ -x "$payload/packs/run.sh" ] || fail "$case_name: packs/run.sh not staged under $payload"
  [ -f "$payload/packs/gitleaks-default.toml" ] || fail "$case_name: default gitleaks config not staged"
  [ -f "$payload/packs/canon.sh" ] || fail "$case_name: canon.sh not staged"
  [ "$case_name" != default ] || [ -x "$payload/scripts/hooks/check-commit-msg.sh" ] || fail "$case_name: gate payload not staged"
  grep -qx "packs=$(tr -d ' \r\n' < "$here/VERSION")" "$payload/VERSION" || fail "$case_name: VERSION lacks the pack version"
  grep -q '^source=' "$payload/VERSION" || fail "$case_name: VERSION lacks the source commit"
  for hook in pre-commit commit-msg pre-push; do
    grep -q 'himmel-payload/packs/run.sh' "$hooks/$hook" || fail "$case_name: $hook does not invoke the pack"
  done
  printf 'bad message\n' > "$t/msg"
  ( cd "$t" && HOME="$pchome" bash "$hooks/commit-msg" "$t/msg" ) >/dev/null 2>&1; rc=$?
  [ "$rc" -ne 0 ] || fail "$case_name: the installed commit-msg hook accepted a non-conventional message"
  adopt_target "$case_name" "$hp" >/dev/null || fail "$case_name: second adopt failed"
  [ -x "$payload/packs/run.sh" ] || fail "$case_name: second adopt run broke the payload"
  [ "$case_name" = default ] || [ ! -e "$hooks/himmel-payload" ] || fail "$case_name: second adopt run wrote himmel-payload into the tracked hooks directory"
  echo "ok: adopt installs the pack and VERSION ($case_name)"
  passed=$((passed + 1))
done

for case_name in default hookspath; do
  t="$work/pk-$case_name"
  [ "$case_name" != default ] || payload="$t/.git/hooks/himmel-payload"
  [ "$case_name" != hookspath ] || payload="$t/.git/himmel-payload"
  [ -f "$payload/scripts/guardrails/leak-classes.sh" ] || fail "$case_name: leak-classes.sh not staged under $payload"
  [ -f "$payload/scripts/lib/staged-net-diff.sh" ] || fail "$case_name: staged-net-diff.sh not staged under $payload"
  HOME="$pchome" git -C "$t" checkout -q -b feat/privacy
  if [ "$have_gitleaks" = 1 ]; then
    printf 'aws = "%s"\n' "$(aws_key)" > "$t/fixture.txt"
    HOME="$pchome" git -C "$t" add fixture.txt
    lout="$(HOME="$pchome" PATH="$work/bin:$native_free_path" git -C "$t" -c commit.gpgsign=false commit -q -m "chore: add fixture #1" 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ] || ! grepq "$lout" REDACTED; then
      fail "$case_name: installed hook did not block and redact the staged fixture"
    fi
    HOME="$pchome" git -C "$t" rm -q --cached fixture.txt || fail "unstage fixture"
    echo "ok: git commit after repeat adoption refused a synthetic key ($case_name)"
  fi
  mkdir -p "$t/.himmel"
  printf 'packs = %s\n' "$([ "$have_gitleaks" = 1 ] && echo core,privacy || echo privacy)" > "$t/.himmel/packs.conf"
  leak_a=/hom; leak_b=e/someperson/data
  printf 'path=%s%s\n' "$leak_a" "$leak_b" > "$t/leak.txt"
  HOME="$pchome" git -C "$t" add leak.txt
  lout="$(HOME="$pchome" PATH="$work/bin:$native_free_path" git -C "$t" -c commit.gpgsign=false commit -q -m "chore: add leak" 2>&1)"; rc=$?
  [ "$rc" -ne 0 ] || fail "$case_name: the adopted privacy pack let a home-path leak through"
  grepq "$lout" 'leak-classes.sh not found' && fail "$case_name: the adopted privacy pack cannot find leak-classes.sh"
  grepq "$lout" 'home-path' || fail "$case_name: privacy pack did not report the home-path leak: $lout"
  HOME="$pchome" git -C "$t" rm -q -f --cached leak.txt
  printf 'clean\n' > "$t/clean.txt"
  HOME="$pchome" git -C "$t" add clean.txt
  lout="$(HOME="$pchome" PATH="$work/bin:$native_free_path" git -C "$t" -c commit.gpgsign=false commit -q -m "chore: add clean file #1" 2>&1)" \
    || fail "$case_name: the adopted privacy pack refused a clean commit: $lout"
  echo "ok: adopted privacy pack finds leak-classes.sh, blocks a leak, allows a clean commit ($case_name)"
  passed=$((passed + 1))
done

out="$(adopt_target team "native hooks")" || fail "adopt team failed ($out)"
t="$work/pk-team"; mate="$work/pk-mate"
HOME="$pchome" git -C "$t" checkout -q -b feat/team
HOME="$pchome" git -C "$t" add -A
HOME="$pchome" git -C "$t" -c commit.gpgsign=false commit -q --no-verify -m "chore: adopt" || fail "team: cannot commit the adopted tree"
HOME="$pchome" git clone -q "$t" "$mate" || fail "team: cannot clone"
HOME="$pchome" git -C "$mate" config user.email m@example.invalid
HOME="$pchome" git -C "$mate" config user.name M
HOME="$pchome" git -C "$mate" config core.hooksPath "native hooks"
if [ "$have_gitleaks" = 1 ]; then
  printf 'clean\n' > "$mate/clean.txt"
  HOME="$pchome" git -C "$mate" add clean.txt
  lout="$(HOME="$pchome" PATH="$work/bin:$native_free_path" git -C "$mate" -c commit.gpgsign=false commit -q -m "chore: a teammate's commit #1" 2>&1)" \
    || fail "team: a clone with the committed hooks could not commit: $lout"
  printf 'aws = "%s"\n' "$(aws_key)" > "$mate/fixture.txt"
  HOME="$pchome" git -C "$mate" add fixture.txt
  lout="$(HOME="$pchome" PATH="$work/bin:$native_free_path" git -C "$mate" -c commit.gpgsign=false commit -q -m "chore: add fixture #1" 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] || ! grepq "$lout" REDACTED; then
    fail "team: the clone's hooks did not block and redact a key: $lout"
  fi
  echo "ok: a clone with the committed hooks commits, and refuses a synthetic key"
  passed=$((passed + 1))
fi

if [ "$have_gitleaks" = 1 ]; then
  t="$work/pk-default"
  printf 'ticket\n' > "$t/ticket.txt"
  HOME="$pchome" git -C "$t" add ticket.txt
  HOME="$pchome" PATH="$work/bin:$native_free_path" git -C "$t" -c commit.gpgsign=false commit -q -m "feat: add a thing" >/dev/null 2>&1 \
    || fail "native install: with no ticket system chosen a message without a ticket was refused"
  printf 'more\n' >> "$t/ticket.txt"
  HOME="$pchome" git -C "$t" add ticket.txt
  TRACKER=local HOME="$pchome" PATH="$work/bin:$native_free_path" git -C "$t" -c commit.gpgsign=false commit -q -m "feat: add a thing" >/dev/null 2>&1; rc=$?
  [ "$rc" -ne 0 ] || fail "native install: a message with no ticket id landed although a ticket system is chosen"
  lout="$(TRACKER=local TICKET_ID_REQUIRED=0 HOME="$pchome" PATH="$work/bin:$native_free_path" git -C "$t" -c commit.gpgsign=false commit -q -m "feat: add a thing" 2>&1)" \
    || fail "native install: the README's switch did not turn the ticket question off: $lout"
  grep -q 'TICKET_ID_REQUIRED=0' "$here/README.md" || fail "README does not name the switch for the ticket question"
  ! grep -q 'himmel\.conf' "$here/README.md" || fail "README names a file a native hooks-only install does not read"
  echo "ok: the README's switch for the ticket question works in a native install"
  passed=$((passed + 1))
fi

if [ "$have_gitleaks" = 1 ]; then
  t="$work/pk-onlyhooks"; mkdir -p "$t"
  HOME="$pchome" git -C "$t" init -q
  HOME="$pchome" git -C "$t" config user.email t@example.invalid
  HOME="$pchome" git -C "$t" config user.name T
  HOME="$pchome" git -C "$t" config core.hooksPath "native hooks"
  lout="$(PATH="$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" --only-hooks --target "$t" 2>&1)" \
    || fail "only-hooks with core.hooksPath: adopt failed: $lout"
  HOME="$pchome" git -C "$t" checkout -q -b feat/only
  printf 'clean\n' > "$t/clean.txt"
  HOME="$pchome" git -C "$t" add clean.txt
  lout="$(HOME="$pchome" PATH="$work/bin:$native_free_path" git -C "$t" -c commit.gpgsign=false commit -q -m "chore: add a clean file #1" 2>&1)" \
    || fail "only-hooks with core.hooksPath: a good commit was refused: $lout"
  lout="$(HOME="$pchome" PATH="$work/bin:$native_free_path" git -C "$t" -c commit.gpgsign=false commit -q --allow-empty -m "bad message" 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ] || ! grep -qi 'conventional' <<< "$lout"; then
    fail "only-hooks with core.hooksPath: the message gate did not refuse a bad message: $lout"
  fi
  echo "ok: --only-hooks with core.hooksPath commits, and refuses a bad message"
  passed=$((passed + 1))
  installed="$(find "$t" -path '*/packs/run.sh' -print -quit)"
  [ -s "$installed" ] || fail "copy failure: no installed run.sh to start from"
  cp "$installed" "$work/run.sh.before"
  mkdir -p "$work/failcp"
  cat > "$work/failcp/cp" <<SHIM
#!/bin/sh
last=
for a in "\$@"; do last=\$a; done
for a in "\$@"; do
  case "\$a" in
    */precommit-packs/run.sh)
      [ ! -d "\$last" ] || last=\$last/run.sh
      : > "\$last"
      exit 1 ;;
  esac
done
exec "$(command -v cp)" "\$@"
SHIM
  chmod +x "$work/failcp/cp"
  lout="$(PATH="$work/failcp:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" --only-hooks --target "$t" 2>&1)"
  grepq "$lout" FAILED || fail "copy failure: adopt did not report it: $lout"
  cmp -s "$installed" "$work/run.sh.before" || fail "copy failure: the installed run.sh was not left whole"
  echo "ok: a copy that fails leaves the old run.sh whole"
  passed=$((passed + 1))
fi

dry_t="$work/pk-dry"; mkdir -p "$dry_t"
HOME="$pchome" git -C "$dry_t" init -q
PATH="$work/pk-bin-default:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" --profile core --scope project --target "$dry_t" --dry-run >/dev/null 2>&1 || fail "dry-run adopt failed"
[ ! -e "$dry_t/.git/hooks/himmel-payload" ] || fail "dry-run wrote the payload"
echo "ok: adopt --dry-run writes no pack payload"
passed=$((passed + 1))

doc="$repo_root/scripts/himmel-doctor.sh"
[ -f "$doc" ] || fail "doctor not in fixture"
t="$work/pk-default"
printf 'packs=0.0.1\nsource=abc\n' > "$t/.git/hooks/himmel-payload/VERSION"
printf '#!/bin/sh\nexit 1\n' > "$work/gh-stub"; chmod +x "$work/gh-stub"
dout="$(unset CI DOCTOR_C65_SKIP; CLAUDE_DIR="$work/doc-claude" HOME="$pchome" HIMMEL_DOCTOR_GH="$work/gh-stub" bash "$doc" --no-color --root "$t" --only C65 2>&1 || true)"
grepq "$dout" 'C65-pack-version' || fail "doctor: a stale pack VERSION raised no advisory"
echo "ok: doctor warns when the adopted pack trails"
passed=$((passed + 1))

t="$work/pk-hookspath"
printf 'packs=0.0.1\nsource=abc\n' > "$t/.git/himmel-payload/VERSION"
dout="$(unset CI DOCTOR_C65_SKIP; CLAUDE_DIR="$work/doc-claude" HOME="$pchome" HIMMEL_DOCTOR_GH="$work/gh-stub" bash "$doc" --no-color --root "$t" --only C65 2>&1 || true)"
grepq "$dout" 'C65-pack-version' || fail "doctor: a stale pack VERSION in the git dir (core.hooksPath repo) raised no advisory"
echo "ok: doctor warns on a stale pack VERSION in the git dir of a core.hooksPath repo"
passed=$((passed + 1))

not_run=""
[ "$have_gitleaks" -eq 1 ] || not_run=" secret scan (no gitleaks)"
[ "$have_shellcheck" -eq 1 ] || not_run="$not_run shell pack (no shellcheck)"
echo "PASS: precommit-packs suite ($passed scenarios)${not_run:+; NOT RUN:$not_run}"
