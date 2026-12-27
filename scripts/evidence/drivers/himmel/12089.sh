#!/usr/bin/env bash
# evidence: check 22 of ready-check never says that Claude built a branch when nothing says so, owes the lane verdict for a T3 Codex launch line, and names a signed Google lineage beside a native launch line; the merge script asks for a signed GO when the pull request is Himmel's, or may be.
# not-shown: a whole ready-check run on a real pull request, a live T3 Codex or Antigravity thread, macOS
# verify: fix
# mutate: scripts/cr/lane-classify.sh::claudex|codex|codex-t3|codex-t3-*)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }
root="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12089.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" USER_SLUG=tester HANDOVER_DIR="$w/handover" HIMMELCTL_CACHE_DIR="$w/cache" GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR CR_LEDGER
branch='feat/x-100-thing'

mkdir -p "$w/handover" "$HOME/.config/himmel" || setup "no fixture directories"
chmod 700 "$HOME/.config/himmel"
(umask 077 && printf 'ab%.0s' {1..32} > "$HOME/.config/himmel/go-hmac.key") || setup "no fixture key"

{
    printf 'set -uo pipefail\nRESULT=0\nmark_fail() { RESULT=1; }\n'
    printf 'SELF_DIR=%q\nanchor_primary() { printf %%s %q; }\n' "$root/scripts/handover/chief-kit" "$w/repo"
    printf 'PR=777 SHA=%s\n' "$(printf 'a%.0s' {1..40})"
    printf 'snapshot=%q\n' "[{\"headRefName\":\"$branch\"}]"
    sed -n "/^C22_LINES='{/,/^check_lane_gate\$/p" "$root/scripts/handover/chief-kit/ready-check.sh"
    printf 'exit "%s"\n' "\$RESULT"
} > "$w/gate.sh"
grep -q '^check_lane_gate$' "$w/gate.sh" || setup "check 22 was not found in ready-check.sh"

fresh() {
    rm -rf "$w/repo" "$w/cache"
    mkdir -p "$w/cache/launch-logs"
    git init -q -b main "$w/repo" || setup "no repository"
    git -C "$w/repo" -c user.name=fixture -c user.email=fixture commit -q --allow-empty -m x || setup "no commit"
    git -C "$w/repo" checkout -q -b "$branch" || setup "no branch"
}
launched() {
    echo "headed-arm-worker: profile=p lane=$1 model=m role=worker session=w branch=$branch repo=repo launched=t" >> "$w/cache/launch-logs/w.log"
}
signed() {
    (cd "$w/repo" && bash "$root/scripts/cr/set-impl-family.sh" --model "$1" --source "t3:$1" --actor sweep --worktree "$w/repo") > /dev/null 2>&1 \
        || setup "no signed lineage for $1"
}
gate() {
    out="$(cd "$w/repo" && bash "$w/gate.sh" 2>&1)"
    rc=$?
    out="${out%%$'\n'*}"
    out="${out%% and no verdict under *}"
}

fresh
gate
[ "$rc" = 0 ] || fail "a branch without any record did not pass check 22 (exit $rc)"
case "$out" in *Claude*) fail "without any record check 22 names Claude: $out" ;; esac
case "$out" in *"names who built branch $branch"*) ;; *) fail "check 22 does not say that nothing names the builder: $out" ;; esac
echo "nothing recorded: $out, so none is owed"

fresh
launched codex-t3
gate
[ "$rc" = 1 ] || fail "a codex-t3 launch line owes no verdict (exit $rc): $out"
case "$out" in *"Codex-built (lane=codex-t3 in w.log)"*) ;; *) fail "the codex-t3 line is not named: $out" ;; esac
echo "a codex-t3 launch line: $out"

fresh
launched native
signed gemini-4-carbon
gate
[ "$rc" = 0 ] || fail "a native line with a Google lineage did not pass (exit $rc): $out"
case "$out" in *"lane(s) native"*"family google"*) ;; *) fail "the Google lineage is not named beside the native line: $out" ;; esac
echo "a native launch line and a signed Google lineage: $out"

fresh
launched claudex
gate
[ "$rc" = 1 ] || fail "the older Codex marker owes no verdict (exit $rc): $out"
case "$out" in *"Codex-built (lane=claudex in w.log)"*) ;; *) fail "the older Codex marker is not named: $out" ;; esac
echo "control, the older Codex marker: $out"

m="$root/scripts/handover/merge-on-green.sh"
eval "$(sed -n '/^_anchor_origin_github() {/,/^}/p; /^himmel_target_why() {/,/^}/p' "$m")"
if ! declare -F himmel_target_why >/dev/null || ! declare -F _anchor_origin_github >/dev/null; then
    fail "the merge script has no rule for the target repository"
fi
mkdir -p "$w/anchor/scripts/handover/chief-kit" "$w/other" || setup "no merge fixture"
: > "$w/anchor/scripts/handover/chief-kit/go.sh"
git init -q "$w/anchor" || setup "no anchor repository"
git -C "$w/anchor" remote add origin https://github.com/acme/harness.git || setup "no anchor origin"
public=acme/public
export HIMMEL_PUBLIC_ORIGIN_NWO="$public"
ask() {
    export pr_repo_root="$1" himmel_repo="$2" nwo="$3"
    himmel_target_why > /dev/null
    [ "$?" != 1 ]
}
ask "$w/other" "$w/other" Acme/Public || fail "the target under Himmel's own name was not taken for Himmel"
ask "$w/anchor" "$w/other" acme/x || fail "a checkout with the GO writer was not taken for Himmel"
ask "$w/other" "$w/anchor" acme/Harness || fail "the anchor's own repository was not taken for Himmel"
if ask "$w/other" "$w/anchor" acme/widgets; then fail "another repository was taken for Himmel"; fi
git -C "$w/anchor" remote remove origin || setup "no origin to remove"
ask "$w/other" "$w/anchor" acme/widgets || fail "a target that cannot be told was let through"
grep -q '\[ -z "[$]GO_FLAG" \] && \[ "[$]target_himmel" -eq 1 \]; then$' "$m" || fail "the approval check does not use the rule"
echo "merge: a Himmel target, or one that cannot be told, asks every caller for the approval; another repository does not"

echo "EVIDENCE-CLAIM holds"
