#!/usr/bin/env bash
# Promise: the production-repo refusal or the local seed/reset behavior of repo-harness.sh regresses unnoticed.
# Suite for scripts/testing/repo-harness.sh: local disposable repo and the production-repo hard refusal.
# shellcheck disable=SC2015
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TR="$HERE/repo-harness.sh"
pass=0; fail=0
ok() { pass=$((pass + 1)); printf '  PASS  %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }

WORK=$(mktemp -d "${TMPDIR:?}/test-test-repo.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
export HIMMEL_TEST_REPOS_JSON="$WORK/none.json"
unset HIMMEL_TEST_GITHUB_REPO HIMMEL_TEST_LOCAL_REPO

gitq() { git -c user.name=t -c user.email=t@example.invalid "$@"; }

echo "== local disposable repo"
BARE="$WORK/bare.git"
out=$(bash "$TR" init-local "$BARE" 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "init-local exits 0" || bad "init-local exit $rc: $out"
[ -f "$BARE/.himmel-test-repo" ] && ok "sentinel written" || bad "sentinel missing"
[ "$(git -C "$BARE" rev-parse --is-bare-repository 2>/dev/null)" = "true" ] && ok "bare repo" || bad "not a bare repo"
SEED=$(git -C "$BARE" rev-parse main 2>/dev/null)
[ -n "$SEED" ] && ok "main has a seed commit" || bad "no main"

git clone -q "$BARE" "$WORK/clone" 2>/dev/null && ok "scratch clone works" || bad "clone failed"
(
  cd "$WORK/clone" || exit 1
  gitq checkout -q -b feature/x && echo x > x.txt && gitq add x.txt && gitq commit -q -m x \
    && gitq push -q origin feature/x \
    && gitq checkout -q main && echo y > y.txt && gitq add y.txt && gitq commit -q -m y && gitq push -q origin main
) && ok "builder-style branch and main pushes succeed" || bad "pushes failed"
[ "$(git -C "$BARE" rev-parse main)" != "$SEED" ] && ok "main advanced" || bad "main did not advance"
git -C "$BARE" rev-parse -q --verify refs/heads/feature/x >/dev/null && ok "feature branch present" || bad "feature branch missing"

out=$(bash "$TR" reset-local "$BARE" 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "reset-local exits 0" || bad "reset-local exit $rc: $out"
[ "$(git -C "$BARE" rev-parse main)" = "$SEED" ] && ok "main back at seed" || bad "main not reset"
git -C "$BARE" rev-parse -q --verify refs/heads/feature/x >/dev/null && bad "feature branch survived reset" || ok "feature branch gone"
[ -f "$BARE/.himmel-test-repo" ] && ok "sentinel kept after reset" || bad "sentinel lost"

PLAIN="$WORK/plain"; mkdir -p "$PLAIN"; echo keep > "$PLAIN/keep.txt"
bash "$TR" reset-local "$PLAIN" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && [ -f "$PLAIN/keep.txt" ] && ok "reset-local refuses a dir without the sentinel (exit 2, content kept)" || bad "reset on unmarked dir: exit $rc"
bash "$TR" init-local "$PLAIN" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && [ -f "$PLAIN/keep.txt" ] && ok "init-local refuses a non-empty unmarked dir" || bad "init on unmarked dir: exit $rc"
bash "$TR" reset-local "$WORK/missing" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && ok "reset-local refuses a missing dir" || bad "reset missing: exit $rc"
PRIMARY=$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
PRIMARY=$(cd "$PRIMARY/.." 2>/dev/null && pwd -P)
if [ -n "$PRIMARY" ]; then
  (cd "$HERE" && bash "$TR" init-local "$PRIMARY/.test-repo-probe" >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 2 ] && [ ! -e "$PRIMARY/.test-repo-probe" ] && ok "init-local refuses a dir inside the primary checkout" || bad "init under primary: exit $rc"
fi

echo "== production repository hard refusal"
refuse_case() {
  local v="$1" err rc
  err=$(bash "$TR" validate-target "$v" 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 2 ] && grep -q 'REFUSED' <<< "$err"; then ok "refused: [$v]"; else bad "not refused (exit $rc): [$v]"; fi
}
for v in \
  "yotamleo-org/Himmel" "yotamleo-org/himmel" "YOTAMLEO-ORG/HIMMEL" "YotamLeo-Org/Himmel" \
  "yotamleo-org/Himmel/" "yotamleo-org/Himmel//" "yotamleo-org/Himmel.git" "yotamleo-org/Himmel.git/" \
  "yotamleo/Himmel" "yotamleo/himmel" "Yotamleo/HIMMEL" \
  "https://github.com/yotamleo-org/Himmel" "https://github.com/yotamleo-org/Himmel.git" \
  "https://github.com/yotamleo-org/Himmel/" "HTTPS://GITHUB.COM/YOTAMLEO-ORG/HIMMEL.GIT" \
  "https://token:x-oauth@github.com/yotamleo-org/Himmel.git" "https://user@github.com/yotamleo/Himmel" \
  "https://github.com/yotamleo-org/Himmel?tab=readme" "https://github.com/yotamleo-org/Himmel.git#main" \
  "git@github.com:yotamleo-org/Himmel.git" "git@github.com:yotamleo/Himmel" "ssh://git@github.com/yotamleo-org/Himmel.git" \
  "github.com/yotamleo-org/Himmel" " yotamleo-org/Himmel " "HIMMEL" "himmel" "someone/himmel" "$HERE/../.."; do
  refuse_case "$v"
done
for v in "" " " "nonsense" "a/b/c-test" "/" "owner/" "/repo-test" "owner/repo test" "owner/repo;test" "owner/.test" "yotamleo-org/plain-name/"; do
  bash "$TR" validate-target "$v" >/dev/null 2>&1; rc=$?
  [ "$rc" -eq 2 ] && ok "malformed or non-test refused: [$v]" || bad "accepted (exit $rc): [$v]"
done
bash "$TR" validate-target "other-org/plain-name" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && ok "a non-test-named repo off the allowlist is refused" || bad "plain name accepted: exit $rc"

echo "== valid test targets"
for v in "yotamleo-org/himmel-test-sandbox" "https://github.com/yotamleo-org/himmel-test-sandbox.git" "git@github.com:yotamleo-org/Himmel-Test-Sandbox.git" "someone/test-repo"; do
  out=$(bash "$TR" validate-target "$v" 2>&1); rc=$?
  [ "$rc" -eq 0 ] && ok "accepted: [$v] -> $out" || bad "refused valid (exit $rc): [$v] $out"
done
[ "$(bash "$TR" validate-target "https://github.com/YotamLeo-Org/Himmel-Test-Sandbox.git")" = "yotamleo-org/himmel-test-sandbox" ] && ok "slug normalised" || bad "slug not normalised"

echo "== configuration sources"
out=$(HIMMEL_TEST_GITHUB_REPO="yotamleo-org/Himmel" bash "$TR" validate-target 2>&1); rc=$?
[ "$rc" -eq 2 ] && ok "env pointing at production is refused" || bad "env production: exit $rc"
out=$(HIMMEL_TEST_GITHUB_REPO="yotamleo-org/himmel-test-sandbox" bash "$TR" validate-target 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "env test repo accepted" || bad "env test repo: exit $rc"
bash "$TR" validate-target >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && ok "nothing configured is refused (fail closed)" || bad "unconfigured: exit $rc"

CFG="$WORK/cfg.json"
printf '{"github_repo":"yotamleo-org/Himmel"}\n' > "$CFG"
HIMMEL_TEST_REPOS_JSON="$CFG" bash "$TR" validate-target >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && ok "json pointing at production is refused" || bad "json production: exit $rc"
printf '{"github_repo":"acme/ci-fixtures","allowlist":["acme/ci-fixtures"],"local_repo":"%s"}\n' "$BARE" > "$CFG"
out=$(HIMMEL_TEST_REPOS_JSON="$CFG" bash "$TR" status 2>&1); rc=$?
[ "$rc" -eq 0 ] && grep -q 'acme/ci-fixtures' <<< "$out" && grep -q "$BARE" <<< "$out" && ok "status prints github and local targets (allowlisted name)" || bad "status: exit $rc: $out"
printf '{"github_repo":"acme/ci-fixtures","allowlist":["acme/other"]}\n' > "$CFG"
HIMMEL_TEST_REPOS_JSON="$CFG" bash "$TR" status >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && ok "status fails closed when the target is not allowlisted" || bad "status not allowlisted: exit $rc"
printf '{"github_repo":"yotamleo-org/Himmel","allowlist":["yotamleo-org/Himmel"]}\n' > "$CFG"
HIMMEL_TEST_REPOS_JSON="$CFG" bash "$TR" status >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && ok "allowlisting production does not lift the refusal" || bad "allowlisted production: exit $rc"

echo "== review regressions"
HK="$WORK/hook-repo"; git init -q "$HK" 2>/dev/null; touch "$HK/f"; git -C "$HK" add f
HKI="$WORK/hook-out.git"
(GIT_DIR="$HK/.git" GIT_INDEX_FILE="$HK/.git/index" GIT_WORK_TREE="$HK" bash "$TR" init-local "$HKI" >/dev/null 2>&1); rc=$?
[ "$rc" -eq 0 ] && [ -f "$HKI/.himmel-test-repo" ] && ! git -C "$HK" rev-parse -q --verify refs/tags/himmel-test-seed >/dev/null && ! git -C "$HK" rev-parse -q --verify HEAD >/dev/null && ok "init-local ignores inherited GIT_DIR, GIT_INDEX_FILE and GIT_WORK_TREE" || bad "inherited git env leaked into the seed: exit $rc"
for v in "u:SEKRET@github.com/yotamleo/Himmel" "https://u:SEK#RET@github.com/yotamleo/Himmel" "https://u:SEK?RET@github.com/acme/test-repo" "u:SEKRET@example.com/acme/test-repo"; do
  err=$(bash "$TR" validate-target "$v" 2>&1 >/dev/null); rc=$?
  case "$err" in *SEK*|*sek*) bad "credential echoed for [$v]" ;; *) [ "$rc" -eq 2 ] && ok "credential shape refused without echo [${v%%@*}@]" || bad "credential shape not refused: exit $rc" ;; esac
done
if [ -n "$PRIMARY" ]; then
  (cd "$WORK" && bash "$TR" init-local "$PRIMARY/.probe-outside" >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 2 ] && [ ! -e "$PRIMARY/.probe-outside" ] && ok "init-local run from outside the checkout still refuses a path inside it" || bad "outside-cwd init under primary: exit $rc"
fi
SG="$WORK/signed.git"
(GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=tag.gpgsign GIT_CONFIG_VALUE_0=true GIT_CONFIG_KEY_1=commit.gpgsign GIT_CONFIG_VALUE_1=true bash "$TR" init-local "$SG" >/dev/null 2>&1); rc=$?
[ "$rc" -eq 0 ] && git -C "$SG" rev-parse -q --verify refs/tags/himmel-test-seed >/dev/null && ok "init-local seeds despite tag.gpgsign and commit.gpgsign" || bad "signing config broke seeding: exit $rc"
out=$(bash "$TR" reset-local "$WORK/plain" 2>&1); case "$out" in *" 2") bad "die printed its exit code in the message" ;; *) ok "die message carries no exit code" ;; esac
SIB="$WORK/sib"; mkdir -p "$SIB/a"
(cd "$SIB/a" && bash "$TR" init-local ../scratch.git >/dev/null 2>&1); rc=$?
[ "$rc" -eq 0 ] && [ -f "$SIB/scratch.git/.himmel-test-repo" ] && ok "init-local accepts a sibling-relative path outside the checkout" || bad "sibling init: exit $rc"
WT="$WORK/wtgit"; mkdir -p "$WT/objects"; : > "$WT/HEAD"; printf 'himmel-test-repo\n' > "$WT/.himmel-test-repo"
git config --file "$WT/config" core.bare false
bash "$TR" reset-local "$WT" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && [ -f "$WT/HEAD" ] && ok "reset-local refuses a marked git dir that is not bare" || bad "non-bare git dir reset: exit $rc"
CL="$WORK/wc"; git clone -q "$BARE" "$CL" 2>/dev/null; echo mine > "$CL/work.txt"
[ -f "$CL/.himmel-test-repo" ] && ok "a working clone carries the sentinel" || bad "clone lacks the sentinel"
bash "$TR" reset-local "$CL" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && [ -f "$CL/work.txt" ] && [ -d "$CL/.git" ] && ok "reset-local refuses a working clone that carries the sentinel" || bad "reset on a clone: exit $rc"
bash "$TR" init-local "$CL" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && [ -f "$CL/work.txt" ] && ok "init-local refuses a working clone that carries the sentinel" || bad "init on a clone: exit $rc"
bash "$TR" init-local "$WORK/missing-dir/../escaped.git" >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && [ ! -e "$WORK/escaped.git" ] && ok "init-local refuses a path with .." || bad "dotdot init: exit $rc"
if [ -n "$PRIMARY" ]; then
  (cd "$HERE" && bash "$TR" init-local "$PRIMARY/.probe-a/.probe-b" >/dev/null 2>&1); rc=$?
  [ "$rc" -eq 2 ] && [ ! -e "$PRIMARY/.probe-a" ] && ok "init-local refuses a nested new dir inside the primary checkout" || bad "nested init under primary: exit $rc"
fi
err=$(bash "$TR" validate-target "https://tok:s3cretpass@github.com/yotamleo-org/Himmel" 2>&1 >/dev/null); rc=$?
[ "$rc" -eq 2 ] || bad "credential URL not refused: exit $rc"
case "$err" in *s3cretpass*|*tok:*) bad "refusal echoed the credential" ;; *) ok "refusal does not echo URL credentials" ;; esac
for v in " git@example.com:acme/test-repo.git" "file:///fixtures/test-repo" "https://example.com/acme/test-repo" "git@example.com:acme/test-repo.git"; do
  bash "$TR" validate-target "$v" >/dev/null 2>&1; rc=$?
  [ "$rc" -eq 2 ] && ok "refused non-github target [$v]" || bad "non-github target accepted: [$v] exit $rc"
done
[ "$(bash "$TR" validate-target "https://github.com/acme/test-repo.git" 2>/dev/null)" = "acme/test-repo" ] && ok "github test URL accepted" || bad "github test URL refused"
LK="$WORK/locked.git"; bash "$TR" init-local "$LK" >/dev/null 2>&1
bash "$TR" reset-local "$LK" >/dev/null 2>&1 & p1=$!
bash "$TR" reset-local "$LK" >/dev/null 2>&1 & p2=$!
wait "$p1"; r1=$?; wait "$p2"; r2=$?
[ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] && [ "$(git -C "$LK" rev-parse main 2>/dev/null)" = "$SEED" ] && ok "two concurrent resets both finish at the seed" || bad "concurrent resets: exit $r1 $r2"

bash "$TR" bogus >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && ok "unknown subcommand is a usage error" || bad "bogus: exit $rc"

echo "test-repo: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
