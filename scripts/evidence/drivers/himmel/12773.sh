#!/usr/bin/env bash
# evidence: the staged docs gate accepts current charts on a CRLF-converting host, its suite passes under mandatory commit signing, and the act matrix lists no removed fail-fast job
# not-shown: a real CRLF-default host, a real signing key, and the hosted CI jobs
# not-shown: a grep error in the cancellation check (scripts/ci/test-ci-pr-fail-fast.sh asserts it)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
w="$(mktemp -d "${HOME:?}/ev-12773.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
git_id=(-c user.email=ev@example.invalid -c user.name=ev)
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

mkdir "$w/repo" || fail "fixture folder"
tar -cf - scripts/docs scripts/lib scripts/hooks/check-tooling-catalog-drift.sh \
    scripts/hooks/test-check-tooling-catalog-drift.sh scripts/lanes/plugin-profiles.mjs \
    scripts/lanes/plugin-profiles.json scripts/lanes/routing-table.json scripts/t3/antigravity-profiles.json \
    docs/setup/profiles docs/commands-catalog.md docs/profiles-catalog.md docs/assets/*.svg \
    .claude/commands .claude/agents marketplace/plugins/*/agents | tar -xf - -C "$w/repo" || fail "fixture copy"
git -C "$w/repo" init -q || fail "fixture init"
git -C "$w/repo" add -A -f || fail "fixture add"
git -C "$w/repo" "${git_id[@]}" commit -qm base || fail "fixture commit"
bad=()

echo "1. gate run with core.autocrlf=true and a staged renderer edit"
printf '\n' >> "$w/repo/scripts/docs/render-readme-charts.py"
git -C "$w/repo" add scripts/docs/render-readme-charts.py || fail "stage the edit"
if (cd "$w/repo" && GIT_CONFIG_PARAMETERS="'core.autocrlf=true'" bash scripts/hooks/check-tooling-catalog-drift.sh) > "$w/gate" 2>&1; then
    echo "   the gate accepted the current charts"
else
    grep -v '^ ' "$w/gate" | tail -n 3 # tail-pipe-ok: prints the refusal only, the verdict is already taken
    bad+=("the gate refused current charts")
fi
git -C "$w/repo" reset -q || fail "unstage"
git -C "$w/repo" checkout -q -- scripts/docs/render-readme-charts.py || fail "restore"

echo "2. the gate's suite under commit.gpgsign=true with no usable signer"
if (cd "$w/repo" && GIT_CONFIG_PARAMETERS="'commit.gpgsign=true' 'gpg.program=false'" bash scripts/hooks/test-check-tooling-catalog-drift.sh) > "$w/suite" 2>&1; then
    echo "   the suite passed"
else
    grep -E 'FAIL|error|gpg' "$w/suite" | sed "s|$w|<scratch>|g" | tail -n 3 # tail-pipe-ok: prints the failure only, the verdict is already taken
    bad+=("the suite failed under mandatory signing")
fi

echo "3. removed fail-fast rows left in the act matrix"
rows="$(grep -c '"ci:fail-fast-' scripts/ci-orchestrator/act-matrix.json)"
case $? in 0|1) ;; *) fail "could not read the act matrix" ;; esac
echo "   rows: $rows"
[ "$rows" = 0 ] || bad+=("the act matrix still lists $rows fail-fast rows")

[ "${#bad[@]}" -eq 0 ] || fail "$(printf '%s; ' "${bad[@]}")"
echo "EVIDENCE-CLAIM holds"
exit 0
