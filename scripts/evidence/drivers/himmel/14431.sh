#!/usr/bin/env bash
# evidence: A suite that is red before the change is reverted no longer ends the knockout gate: another suite that fails still gives "can-fail", a test that asserts nothing gets "cannot-fail", and beside a red suite it gets no verdict.
# verify: fix
# mutate: scripts/ci/knockout-gate.sh::set_aside "baseline-red
# not-shown: the GitHub job with zsh and gitleaks installed; the weekly count against GitHub
# not-shown: macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
tmp="$(mktemp -d "${TMPDIR:?}/gate-14431.XXXXXX")" || fail "no temp folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=none GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=none
nothing="/dev/null"
export GIT_CONFIG_GLOBAL="$nothing"
export GIT_CONFIG_SYSTEM="$nothing"

bad=""
run() {
    local name="$1" want_rc="$2" want="$3" rc=0 r="$tmp/$1"
    shift 3
    git init -q "$r" || fail "fixture repo"
    mkdir -p "$r/scripts/cr" "$r/.github/workflows" || fail "fixture folders"
    cp "$repo/scripts/cr/impacted-suites.sh" "$repo/scripts/cr/anchor-handoff.sh" "$r/scripts/cr/" || fail "selector copy"
    cp "$repo/.github/workflows/ci.yml" "$r/.github/workflows/ci.yml" || fail "workflow copy"
    printf 'broken\n' >"$r/value.txt"
    git -C "$r" add -A || fail "base add"
    git -C "$r" commit -qm base || fail "base commit"
    printf 'fixed\n' >"$r/value.txt"
    while [ $# -gt 1 ]; do
        printf '%s\n' "$2" >"$r/$1"
        shift 2
    done
    git -C "$r" add -A || fail "change add"
    git -C "$r" commit -qm change || fail "change commit"
    (cd "$r" && bash "$repo/scripts/ci/knockout-gate.sh" HEAD~1..HEAD) >"$tmp/$name.log" 2>&1 || rc=$?
    echo "$name: exit $rc, $(tail -n 1 "$tmp/$name.log")"
    [ "$rc" = "$want_rc" ] && grep -q "^knockout-gate: verdict $want\$" "$tmp/$name.log" || bad="$bad [$name]"
}

red='exit 1 # value.txt'
empty='exit 0 # value.txt'
real="[ \"\$(cat value.txt)\" = fixed ]"
run red-beside-a-real-test 0 can-fail test-a-red.sh "$red" test-b-real.sh "$real"
run test-that-asserts-nothing 1 cannot-fail test-empty.sh "$empty"
run red-beside-an-empty-test 4 none test-a-red.sh "$red" test-b-empty.sh "$empty"

mkdir "$tmp/bin" || fail "stub folder"
printf '#!/usr/bin/env bash\n' >"$tmp/bin/gh" || fail "gh stub"
chmod +x "$tmp/bin/gh" || fail "gh stub mode"
PATH="$tmp/bin:$PATH" bash "$repo/scripts/measurements/knockout-share.sh" >"$tmp/share.log" 2>&1
tail -n 3 "$tmp/share.log"
grep -q '0 of 0 changes that changed a test got a verdict' "$tmp/share.log" || bad="$bad [weekly-count]"

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
