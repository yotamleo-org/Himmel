#!/usr/bin/env bash
# evidence: A critic run deletes only files it created: with _cx_base naming a folder and ctx_snap a file in the caller's environment, both survive a --print-prompt run, and the run leaves no temp file of its own.
# verify: fix
# mutate: scripts/cr/critic-first-pass.sh::ctx_snap=""
# not-shown: a stop signal and a live model call; the run here prints the prompt and exits (https://man7.org/linux/man-pages/man7/signal.7.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/cr/critic-first-pass.sh ] || fail "no critic script at this ref"

. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/own" "$w/dir" "$w/home"
export HOME="$w/home" HIMMEL_POLICY_FOLLOWS_HOME=1
echo keep > "$w/dir/f"
echo keep > "$w/file"
printf '%s\n' 'diff --git a/foo.sh b/foo.sh' '--- a/foo.sh' '+++ b/foo.sh' '@@ -1,1 +1,2 @@' ' line' '+more' |
    env TMPDIR="$w/own" _cx_base="$w/dir" ctx_snap="$w/file" \
        bash scripts/cr/critic-first-pass.sh --model fixture-model --slug fixture --print-prompt >/dev/null 2>&1
rc=$?
dir=DELETED; [ -e "$w/dir/f" ] && dir=kept
file=DELETED; [ -e "$w/file" ] && file=kept
find "$w/own" -mindepth 1 > "$w/left" || fail "cannot list the run's temp folder"
left="$(wc -l < "$w/left" | tr -d ' ')"
echo "critic-first-pass.sh --print-prompt: exit $rc, inherited folder $dir, inherited file $file, own temp files left $left"

[ "$rc" -eq 0 ] || fail "the run did not exit 0"
[ "$dir:$file" = kept:kept ] || fail "an inherited path was deleted"
[ "$left" = 0 ] || fail "the run left its own temp files"
echo "EVIDENCE-CLAIM holds"
