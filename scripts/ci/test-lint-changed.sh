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

repo=$t/repo
mkdir -p "$repo/scripts/handover/chief-kit" "$repo/scripts/ci" "$repo/scripts/x" "$repo/docs" "$repo/marketplace/plugins/x/skills/y" "$repo/.github/workflows"
cp -R "$root/scripts/lint" "$root/scripts/lib" "$root/scripts/hooks" "$repo/scripts/"
cp "$root/.pre-commit-config.yaml" "$repo/" && cp "$root/scripts/handover/chief-kit/platform-dropped.re" "$repo/scripts/handover/chief-kit/"
cp "$root/scripts/ci/lint-changed.sh" "$root/scripts/ci/check-test-ratchet.sh" "$root/scripts/ci/check-hardcoded-env-values.sh" "$root/scripts/ci/hardcoded-env-values-allow.txt" "$repo/scripts/ci/"
for stub in hooks/check-oxlint-complexity hooks/check-oxlint-hardening lint/check-test-honesty; do
    cat > "$repo/scripts/$stub.sh" <<'EOF'
#!/usr/bin/env bash
echo "asked: $*"
case " $* " in *" scripts/x/new.mjs "*) exit 1 ;; esac
EOF
done
cat > "$repo/scripts/lint/honesty-surface.mjs" <<'EOF'
console.log('never/this');
EOF
printf '#!/usr/bin/env bash\necho a\n' > "$repo/scripts/x/a.sh"
printf 'package p\n' > "$repo/scripts/x/p.go"
printf 'text\n' > "$repo/docs/x.md"
cd "$repo" && git init -q && git add -f -A && git commit -qm base || exit 2

bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; sed 's/^/    /' "$t/out"; bad=1; fi; }
lints() { bash scripts/ci/lint-changed.sh "$t/scratch" "$@" > "$t/out" 2>&1; }
red() { grep -q "^FAIL $1 (exit 1):" "$t/out"; }

git checkout -q -b clean && echo 'echo b' >> scripts/x/a.sh && echo more >> docs/x.md && git commit -qam clean || exit 2
lints main && [ "$(grep -c '^PASS ' "$t/out")" = 18 ]; say $? "a clean change passes the 18 lints"

git checkout -q -b faults main || exit 2
key=HIMMEL
{
    printf '#!/usr/bin/env bash\n# Exit: 0 fine.\nset -e\n'
    printf '# %s-1234 added this\n' "$key"
    printf 'cat /%s/x\n' tmp
    printf "n=\$(cat y || echo 0)\nexit 7\n"
} > scripts/x/faults.sh
printf 'package p\n\nfunc N() {\n\t// narrate\n}\n' > scripts/x/new.go
printf "const u = 'https://%s.github.io/Repo/';\n" someone > scripts/x/new.mjs
printf 'new.%s\n' exe > scripts/x/list.txt
printf 'npx %s\n\nbash scripts/x/a.sh --no-such-flag\n' vitest > docs/x.md
{ printf -- '---\nname: y\ndescription: Use when y.\n---\n'; head -c 30000 /dev/zero | tr '\0' 'a' | fold -w 80; } > marketplace/plugins/x/skills/y/SKILL.md
printf 'left-pad==1.0\n' > docs/requirements-x.txt
printf '#!/usr/bin/env bash\necho a\n' > scripts/x/test-new.sh
git add -A && git commit -qm faults || exit 2
lints main; [ "$?" = 1 ]; say $? "a change with faults is red"
for name in history-comments new-ticket-ids new-comments go-comments env-values platform-dropped no-tmp-literal no-npx-test-tools \
    skill-size oxlint-complexity oxlint-hardening test-honesty shell-lint flag-parity exit-parity pip-hashes test-ratchet swallowed-errors; do
    if [ "$name" = go-comments ] && ! command -v go > /dev/null; then
        grep -q '^FAIL go-comments (exit 2):' "$t/out" && grep -q 'no go toolchain' "$t/out"
        say $? "go-comments is red without Go and says so; its own fault can only show where Go is"
        continue
    fi
    red "$name"; say $? "$name reports its fault next to the others"
done

git checkout -q -b weaker main && printf 'new.%s\n' exe > scripts/x/list.txt && printf '#!/usr/bin/env bash\nexit 0\n' > scripts/lint/check-platform-dropped.sh &&
    printf '#!/usr/bin/env bash\nexit 0\n' > scripts/ci/lint-changed.sh && git add -A && git commit -qm weaker && git checkout -q main && git merge -q --no-ff -m merge weaker || exit 2
awk '/^      - name: lints of the changed lines/ { f = 1; next } f && /run: \|/ { g = 1; next } g && NF && !/^          / { exit } g { sub(/^          /, ""); print }' "$root/.github/workflows/pr.yml" > "$t/step.sh"
mkdir -p "$t/bin" "$t/runner" && printf '#!/bin/sh\necho "version: 0.11.0"\n' > "$t/bin/shellcheck" && chmod +x "$t/bin/shellcheck" || exit 2
step() { PATH="$t/bin:$PATH" RUNNER_TEMP="$t/runner" bash -e "$t/step.sh" > "$t/out" 2>&1; }
! step && red platform-dropped; say $? "GitHub judges with the main copy, also when the change weakens the lint and this program"
git checkout -q -b half-moved 'weaker^' && git mv scripts/handover/chief-kit/platform-dropped.re scripts/handover/ && git commit -qm half || exit 2
lints 'weaker^' 'weaker^' platform-dropped; say $? "the dropped-platform pattern can move to the shared handover folder unchanged"
! lints half-moved half-moved platform-dropped && grep -q '^FAIL platform-dropped (exit 2)' "$t/out"; say $? "a pattern left in the scratch folder by an earlier run never stands in for a missing one"
git checkout -q -b moved &&
    sed 's|handover/chief-kit/platform-dropped|handover/platform-dropped|' scripts/lint/check-platform-dropped.sh > "$t/check" && cat "$t/check" > scripts/lint/check-platform-dropped.sh && git commit -qam moved || exit 2
git checkout -q -b after-move && printf 'new.%s\n' exe > scripts/x/list.txt && git add -A && git commit -qm exe || exit 2
! lints moved moved platform-dropped && red platform-dropped; say $? "the dropped-platform lint reads its pattern from the shared handover folder once main has it there"
git checkout -q clean
! step && grep -q 'not a merge commit' "$t/out"; say $? "GitHub's step refuses a checkout that is not a merge"
! lints no-such-commit && grep -q 'missing or unreachable' "$t/out"; say $? "an unreadable base is red"
exit "$bad"
