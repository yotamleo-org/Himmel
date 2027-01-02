#!/usr/bin/env bash
# Promise: every lint of the changed lines notices its own fault, all findings show at once, and a change is judged by the main copy of the rules.
# Usage: bash scripts/ci/test-lint-changed.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1 SHELL_LINT_SKIP_SHELLCHECK=1
git config --global user.name tester && git config --global user.email tester@example.com && git config --global init.defaultBranch main || exit 2
if ! command -v ruff > /dev/null; then
    mkdir "$t/tools" || exit 2
    cat > "$t/tools/ruff" <<'EOF'
#!/usr/bin/env bash
sep=
printf '['
for f in "$@"; do
    case "$f" in *.py) grep -qx 'import unused' "$f" || continue ;; *) continue ;; esac
    printf '%s{"filename":"%s/%s","code":"F401","message":"unused","location":{"row":1}}' "$sep" "$PWD" "$f"
    sep=,
done
printf ']'
EOF
    chmod +x "$t/tools/ruff" || exit 2
    PATH=$t/tools:$PATH
fi

repo=$t/repo
mkdir -p "$repo/scripts/handover" "$repo/scripts/ci" "$repo/scripts/x" "$repo/scripts/guardrails" "$repo/scripts/docs" "$repo/docs" "$repo/marketplace/plugins/x/skills/y" "$repo/.github/workflows"
cp -R "$root/scripts/lint" "$root/scripts/lib" "$root/scripts/hooks" "$repo/scripts/"
cp "$root/.pre-commit-config.yaml" "$repo/" && cp "$root/scripts/handover/platform-dropped.re" "$repo/scripts/handover/"
cp "$root/scripts/ci/lint-changed.sh" "$root/scripts/ci/check-test-ratchet.sh" "$root/scripts/ci/check-hardcoded-env-values.sh" "$root/scripts/ci/hardcoded-env-values-allow.txt" "$root/scripts/ci/suite-tiers.tsv" "$repo/scripts/ci/"
cp "$root/scripts/guardrails/check-git-env-scrub.sh" "$repo/scripts/guardrails/"
cp "$root/scripts/docs/pages-for-change.py" "$repo/scripts/docs/"
cat > "$repo/scripts/lint/check-test-honesty.sh" <<'EOF'
#!/usr/bin/env bash
echo "asked: $*"
case " $* " in *" scripts/x/new.mjs "*) exit 1 ;; esac
EOF
cat > "$repo/scripts/lint/check-oxlint.mjs" <<'EOF'
import { execFileSync } from "node:child_process";
const [mode, base] = process.argv.slice(2);
process.exitCode = mode === "--base" && execFileSync("git", ["diff", "--name-only", base, "HEAD"]).includes("scripts/x/new.mjs") ? 1 : 0;
EOF
cat > "$repo/scripts/lint/honesty-surface.mjs" <<'EOF'
console.log('never/this');
EOF
printf '#!/usr/bin/env bash\necho a\n' > "$repo/scripts/x/a.sh"
printf 'package p\n' > "$repo/scripts/x/p.go"
printf 'text\n' > "$repo/docs/x.md"
cd "$repo" && git init -q && git add -f -A || exit 2
bash scripts/guardrails/check-git-env-scrub.sh --emit-baseline > "$t/baseline" && cp "$t/baseline" scripts/guardrails/git-env-baseline.txt && git add -A && git commit -qm base || exit 2

bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; sed 's/^/    /' "$t/out"; bad=1; fi; }
lints() { bash scripts/ci/lint-changed.sh "$t/scratch" "$@" > "$t/out" 2>&1; }
red() { grep -q "^FAIL $1 (exit 1):" "$t/out"; }

git checkout -q -b clean && echo 'echo b' >> scripts/x/a.sh && echo more >> docs/x.md || exit 2
cat > scripts/handover/scrubbed.sh <<'EOF'
#!/usr/bin/env bash
. "$(dirname "$0")/../lib/git-clean.sh" || exit 2
git_env_scrub
git status
EOF
git add -A && git commit -qm clean || exit 2
lints main && [ "$(grep -c '^PASS ' "$t/out")" = 20 ]; say $? "a clean change passes the 20 lints"

git checkout -q -b pages main && cp scripts/x/a.sh scripts/uninstall.sh && git add -A && git commit -qm pages || exit 2
lints main && grep -qF 'docs/setup/uninstall.md: describes scripts/uninstall.sh' "$t/out"; say $? "a change gets the names of the user pages to read, and stays green"

git checkout -q -b faults main || exit 2
key=HIMMEL
{
    printf '#!/usr/bin/env bash\n# Exit: 0 fine.\nset -e\n'
    printf '# %s-1234 added this\n' "$key"
    printf 'cat /%s/x\n' tmp
    printf "n=\$(cat y || echo 0)\nif [ \"\$n\" -gt 0 ]; then echo more; fi\nexit 7\n"
} > scripts/x/faults.sh
printf 'package p\n\nfunc N() {\n\t// narrate\n}\n' > scripts/x/new.go
printf "const u = 'https://%s.github.io/Repo/';\n" someone > scripts/x/new.mjs
printf 'new.%s\n' exe > scripts/x/list.txt
printf 'npx %s\n\nbash scripts/x/a.sh --no-such-flag\n' vitest > docs/x.md
{ printf -- '---\nname: y\ndescription: Use when y.\n---\n'; head -c 30000 /dev/zero | tr '\0' 'a' | fold -w 80; } > marketplace/plugins/x/skills/y/SKILL.md
printf 'left-pad==1.0\n' > docs/requirements-x.txt
cat > scripts/x/test-new.sh <<'EOF'
#!/usr/bin/env bash
SECONDS=0
sleep 1
[ "$SECONDS" -lt 5 ]
EOF
printf '#!/usr/bin/env bash\nset -o pipefail\nls | grep -q a\n' > scripts/x/pipe.sh
printf '#!/usr/bin/env bash\ngit status\n' > scripts/handover/unscrubbed.sh
printf 'import unused\n' > scripts/x/faults.py
git add -A && git commit -qm faults || exit 2
lints main; [ "$?" = 1 ]; say $? "a change with faults is red"
for name in history-comments new-ticket-ids new-comments go-comments env-values platform-dropped no-tmp-literal no-npx-test-tools \
    skill-size oxlint test-honesty shell-lint flag-parity exit-parity pip-hashes test-ratchet git-env-scrub swallowed-errors timed-test-row ruff; do
    if [ "$name" = go-comments ] && ! command -v go > /dev/null; then
        grep -q '^FAIL go-comments (exit 2):' "$t/out" && grep -q 'no go toolchain' "$t/out"
        say $? "go-comments is red without Go and says so; its own fault can only show where Go is"
        continue
    fi
    red "$name"; say $? "$name reports its fault next to the others"
done

git checkout -q -b asked main && printf '#!/usr/bin/env bash\necho "asked: $*"\nexit 1\n' > scripts/lint/shell-lint.sh && git commit -qam asked || exit 2
! lints main main shell-lint && grep -q 'asked: --changed main[.][.]HEAD .*--with-sources$' "$t/out"; say $? "shell-lint is asked to read the sources too"

git checkout -q -b own-judge main && echo 'process.exitCode = 0;' > scripts/lint/check-oxlint.mjs && echo '{}' > scripts/lint/oxlintrc.json && echo 'x' > scripts/x/new.mjs && git add -A && git commit -qm own-judge || exit 2
! lints main main oxlint && red oxlint; say $? "a change that makes the OXLint check always pass is still judged by the one on main"

git checkout -q -b own-python-judge main && echo 'process.exitCode = 0;' > scripts/lint/check-ruff.mjs && echo > scripts/lint/ruff.toml && echo 'import unused' > scripts/x/new.py && git add -A && git commit -qm own-python-judge || exit 2
! lints main main ruff && red ruff; say $? "a change that makes the ruff check always pass is still judged by the one on main"

scrub_lint() { lints "$1" "$1" git-env-scrub; }
git checkout -q -b old-fault main && mkdir -p scripts/lanes && echo 'export const gitClean = 1;' > scripts/lanes/git-clean.mjs &&
    printf '#!/usr/bin/env bash\ngit status\n' > scripts/handover/old.sh && git add -A && git commit -qm old-fault || exit 2
git checkout -q -b beside old-fault && echo more >> docs/x.md && git commit -qam beside || exit 2
scrub_lint old-fault; say $? "git-env-scrub leaves a fault alone that the change does not touch"
n=0
for f in scripts/guardrails/check-git-env-scrub.sh scripts/guardrails/git-env-baseline.txt scripts/lib/git-clean.sh scripts/lanes/git-clean.mjs scripts/ci/lint-changed.sh; do
    n=$((n + 1))
    git checkout -q -b "whole-$n" old-fault && echo >> "$f" && git commit -qam whole || exit 2
    ! scrub_lint old-fault && red git-env-scrub && grep -q 'scripts/handover/old.sh:2:' "$t/out"
    say $? "a change to $f shows the fault in a file it does not touch"
done
row=SHELL:scripts/handover/new.sh
git checkout -q -b quieted main && printf '#!/usr/bin/env bash\ngit status\n' > scripts/handover/new.sh && echo "$row" >> scripts/guardrails/git-env-baseline.txt && git add -A && git commit -qm quieted || exit 2
! scrub_lint main && red git-env-scrub && grep -q "^ *$row\$" "$t/out"; say $? "an unscrubbed call stays red when the same change adds its baseline row"
unread() { grep -q '^FAIL git-env-scrub (exit 2):' "$t/out" && grep -q 'cannot read the git-env baseline' "$t/out"; }
mkdir -p "$t/nosort" && printf '#!/bin/sh\nexit 1\n' > "$t/nosort/sort" && chmod +x "$t/nosort/sort" || exit 2
! PATH="$t/nosort:$PATH" scrub_lint main && unread; say $? "a baseline that cannot be sorted stops the lint, so the added row does not slip through"
git checkout -q -b gone main && git rm -q scripts/guardrails/git-env-baseline.txt && git commit -qm gone || exit 2
! scrub_lint main && unread; say $? "a change without the baseline file stops the lint"
git checkout -q -b back gone && git show main:scripts/guardrails/git-env-baseline.txt > scripts/guardrails/git-env-baseline.txt && git add -A && git commit -qm back || exit 2
! scrub_lint gone && unread; say $? "a base without the baseline file stops the lint"
git checkout -q -b kept quieted && echo 'echo more' >> scripts/handover/new.sh && git commit -qam kept || exit 2
scrub_lint quieted; say $? "a row that main already has stays valid"
git checkout -q -b repaired quieted && git show clean:scripts/handover/scrubbed.sh > scripts/handover/new.sh && cp "$t/baseline" scripts/guardrails/git-env-baseline.txt && git commit -qam repaired || exit 2
scrub_lint quieted; say $? "a change may scrub the call and take its row out"

git checkout -q -b weaker main && printf 'new.%s\n' exe > scripts/x/list.txt && printf '#!/usr/bin/env bash\nexit 0\n' > scripts/lint/check-platform-dropped.sh &&
    printf '#!/usr/bin/env bash\nexit 0\n' > scripts/guardrails/check-git-env-scrub.sh && printf '#!/usr/bin/env bash\ngit status\n' > scripts/handover/unscrubbed.sh &&
    printf '#!/usr/bin/env bash\nexit 0\n' > scripts/ci/lint-changed.sh && git add -A && git commit -qm weaker && git checkout -q main && git merge -q --no-ff -m merge weaker || exit 2
awk '/^      - name: lints of the changed lines/ { f = 1; next } f && /run: \|/ { g = 1; next } g && NF && !/^          / { exit } g { sub(/^          /, ""); print }' "$root/.github/workflows/pr.yml" > "$t/step.sh"
mkdir -p "$t/bin" "$t/runner" && printf '#!/bin/sh\necho "version: 0.12.0"\n' > "$t/bin/shellcheck" && chmod +x "$t/bin/shellcheck" || exit 2
step() { PATH="$t/bin:$PATH" RUNNER_TEMP="$t/runner" bash -e "$t/step.sh" > "$t/out" 2>&1; }
! step && red platform-dropped && red git-env-scrub; say $? "GitHub judges with the main copy, also when the change weakens the lint and this program"
git checkout -q -b pr-clean main~1 && git merge -q --no-ff -m merge clean || exit 2
step; rc=$?
if command -v go > /dev/null; then [ "$rc" = 0 ]; else grep -q '^PASS git-env-scrub' "$t/out"; fi
say $? "GitHub's step passes a clean pull request"
git checkout -q -b half-moved 'weaker^' && mkdir scripts/handover/chief-kit && git mv scripts/handover/platform-dropped.re scripts/handover/chief-kit/ && git commit -qm half || exit 2
! lints half-moved half-moved platform-dropped && grep -q '^FAIL platform-dropped (exit 2)' "$t/out"; say $? "a pattern left in the scratch folder by an earlier run never stands in for a missing one"
git checkout -q clean
! step && grep -q 'not a merge commit' "$t/out"; say $? "GitHub's step refuses a checkout that is not a merge"
! lints no-such-commit && grep -q 'missing or unreachable' "$t/out"; say $? "an unreadable base is red"
exit "$bad"
