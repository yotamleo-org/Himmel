#!/usr/bin/env bash
# evidence: the installed adopter core pack refuses a raw-stdin push and a pre-commit-framework push to main, allows release/v1, enforces conventional commit messages with no ticket requirement.
# not-shown: the gitleaks secret scan and conflict-marker gate (the sandbox has no gitleaks; test-precommit-packs.sh covers them), the macOS GUI PATH, and a real git push
# verify: fix
# mutate: scripts/precommit-packs/run.sh::fail "refusing $kind to protected branch
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${HOME:?}/ev-1592.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
repo="$w/repo"
mkdir -p "$repo" || fail "fixture folder"
git -C "$repo" init -q || fail "fixture repository"
bash scripts/adopt.sh --profile core --only-hooks --target "$repo" >/dev/null 2>&1 || fail "native hook installation failed"
pack="$repo/.git/hooks/himmel-payload/packs/run.sh"
[ -x "$pack" ] || fail "the native installer did not install the core pack"
cmp -s "$pack" scripts/precommit-packs/run.sh || fail "the installed pack differs from the source"

zero=0000000000000000000000000000000000000000
sha=1111111111111111111111111111111111111111

push_rc() {
    printf 'refs/heads/topic %s refs/heads/%s %s\n' "$sha" "$1" "$zero" \
        | ( cd "$repo" && bash "$pack" --stage pre-push --pack core -- origin url >/dev/null 2>&1 )
    echo $?
}
fw_rc() {
    ( cd "$repo" && PRE_COMMIT=1 PRE_COMMIT_REMOTE_BRANCH="refs/heads/$1" PRE_COMMIT_TO_REF="$sha" PRE_COMMIT_FROM_REF="$zero" \
        bash "$pack" --stage pre-push --pack core </dev/null >/dev/null 2>&1 )
    echo $?
}
msg_rc() {
    printf '%s\n' "$1" > "$w/msg"
    ( cd "$repo" && bash "$pack" --stage commit-msg --pack core -- "$w/msg" >/dev/null 2>&1 )
    echo $?
}

main_rc="$(push_rc main)"
rel_rc="$(push_rc release/v1)"
fw_main_rc="$(fw_rc main)"
fw_rel_rc="$(fw_rc release/v1)"
good_msg_rc="$(msg_rc 'feat(core): add a thing')"
bad_msg_rc="$(msg_rc 'added a thing')"

echo "raw stdin push to main: rc=$main_rc (nonzero = refused)"
echo "raw stdin push to release/v1: rc=$rel_rc (0 = allowed)"
echo "framework push to main: rc=$fw_main_rc (nonzero = refused)"
echo "framework push to release/v1: rc=$fw_rel_rc (0 = allowed)"
echo "conventional message with no ticket id: rc=$good_msg_rc (0 = allowed)"
echo "non-conventional message: rc=$bad_msg_rc (nonzero = refused)"

bad=""
[ "$main_rc" != 0 ] || bad="$bad [a raw push to main is allowed]"
[ "$rel_rc" = 0 ] || bad="$bad [release/v1 is refused, rc=$rel_rc]"
[ "$fw_main_rc" != 0 ] || bad="$bad [a pre-commit-framework push to main is allowed]"
[ "$fw_rel_rc" = 0 ] || bad="$bad [a framework push to release/v1 is refused, rc=$fw_rel_rc]"
[ "$good_msg_rc" = 0 ] || bad="$bad [a conventional message is refused, rc=$good_msg_rc]"
[ "$bad_msg_rc" != 0 ] || bad="$bad [a non-conventional message is allowed]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
