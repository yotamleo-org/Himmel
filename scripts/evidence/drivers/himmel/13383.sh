#!/usr/bin/env bash
# evidence: the recording takes a refactoring driver that holds on both commits, and refuses one that hides its check on Before or prints other output there (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/evidence/record.sh::{ [ "$side" != mutant ] && [ "$drv_class" != refactor ]; } || side_env=after
# not-shown: the sandbox, the PR title check, the final check and the proof; the driver records unsandboxed sides of a fixture repository with a stand-in browser and encoder (https://github.com/yotamleo-org/Himmel)
# shellcheck disable=SC2015,SC2016
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-13383.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
n=/dev/null
export GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t.invalid
export EVIDENCE_RUN_DIR="$w/run" EVIDENCE_CHROMIUM="$w/bin/chromium" EVIDENCE_FFMPEG="$w/bin/ffmpeg"
mkdir -p "$w/bin" "$w/repo" || fail "no fixture directory"
printf '#!/usr/bin/env bash\nfor a; do case "$a" in --screenshot=*) printf png > "${a#--screenshot=}" ;; esac; done\n' > "$w/bin/chromium"
printf '#!/usr/bin/env bash\nfor a; do last="$a"; done\nprintf mp4 > "$last"\n' > "$w/bin/ffmpeg"
chmod +x "$w/bin/chromium" "$w/bin/ffmpeg"
for f in evidence/record.sh evidence/compose.mjs evidence/render.mjs evidence/secret-scan.mjs evidence/gate.sh evidence/mutate-resolve.awk \
    handover/chief-kit/redact.mjs handover/chief-kit/bucket-gitleaks.sh guardrails/leak-classes.sh lib/session-lane.sh lib/himmel-tmp.sh; do
    mkdir -p "$w/repo/scripts/$(dirname "$f")" && cp "$src/scripts/$f" "$w/repo/scripts/$f" || fail "cannot copy scripts/$f"
done
cp "$src/.gitleaks.toml" "$w/repo/" || fail "cannot copy the leak rules"
cd "$w/repo" || fail "no fixture repository"
git init -q -b main . && printf 'v1\n' > app.txt && git add -A && git commit -q -m base || fail "no base commit"
base="$(git rev-parse HEAD)"

commit_driver() {
    mkdir -p scripts/evidence/drivers/test
    { printf '#!/usr/bin/env bash\n# evidence: fixture\n# not-shown: nothing else\n# verify: refactor\n'; printf '%s\n' "$1"; } > scripts/evidence/drivers/test/1.sh
    printf '%s\n' "$2" > app.txt
    git add -A && git commit -q -m "$2" || fail "no fixture commit"
    head="$(git rev-parse HEAD)"
}
record() {
    local ref="$head"
    [ "$1" != before ] || ref="$base"
    out="$(bash scripts/evidence/record.sh --mode pr --ticket TEST-1 --side "$1" --ref "$ref" --driver-ref "$head" --pr 7 --slug fixture-org/fixture-repo --out "$w/$2/$1" --pin-ref HEAD --no-sandbox 2>&1)"
}

commit_driver 'echo "EVIDENCE-CLAIM holds"' v2
record before good || fail "a refactoring that holds on Before is refused: $(printf '%s' "$out" | sed -n 's/^EVIDENCE-REFUSED //p' | head -n 1)"
record after good || fail "the After side of a refactoring is refused"
echo "recorded: a refactoring that holds on both commits"

commit_driver 'if [ "$EVIDENCE_SIDE" != before ] && [ "$(cat app.txt)" = v1 ]; then echo "EVIDENCE-CLAIM fails: old"; exit 1; fi
echo "EVIDENCE-CLAIM holds"' v3
if record before hidden; then fail "a check skipped on Before is recorded"; fi
case "$out" in *"EVIDENCE-REFUSED claim-mismatch side=before exit=1"*) ;; *) fail "the skipped check is refused for another reason" ;; esac
echo "refused: a check that is skipped on Before"

commit_driver 'cat app.txt; echo "EVIDENCE-CLAIM holds"' v4
record before changed && record after changed || fail "the sides of the changed output are not recorded"
out="$(EVIDENCE_STATE_DIR="$w/state" node scripts/evidence/compose.mjs build --ticket TEST-1 --pr 7 --slug fixture-org/fixture-repo --base "$base" --head "$head" --before "$w/changed/before" --after "$w/changed/after" --pin-ref HEAD --allow-unsandboxed 2>&1)"
case "$out" in *"EVIDENCE-REFUSED transcript-mismatch"*) ;; *) fail "two different outputs are not refused as transcript-mismatch" ;; esac
echo "refused: two commits that print different output"
echo "EVIDENCE-CLAIM holds"
