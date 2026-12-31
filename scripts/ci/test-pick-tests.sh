#!/usr/bin/env bash
# selector: tree-scan
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../.." && pwd)
pick="$here/pick-tests.sh"
fx=$(mktemp -d -t pick-tests.XXXXXX) || exit 1
trap 'rm -rf "$fx"' EXIT
failures=0
unset PICK_TREE PICK_TABLE
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }
mk() { mkdir -p "$fx/$(dirname "$1")"; : > "$fx/$1"; }

git -C "$fx" init -q
for f in scripts/a/run.sh scripts/a/test-run.sh scripts/a/tests/test-run-extra.sh scripts/a/test-runner.sh \
    scripts/b/test-run.sh scripts/pkg/package.json scripts/pkg/src/x.ts scripts/pkg/src/x.test.ts \
    core/go.mod core/main.go root.sh test-root.sh sync.v2.sh test-sync-v2.sh test-café.sh scripts/lib/shared.sh scripts/h/test-shared-user.sh docs/note.md; do mk "$f"; done
printf '^scripts/lib/shared\\.sh$\tscripts/h/test-shared*.sh\n' > "$fx/table.tsv"
git -C "$fx" add -A

run() { ( cd "$fx" && PICK_TABLE="$fx/table.tsv" bash "$pick" "$@" 2>"$fx/err" | cut -f 1 | LC_ALL=C sort | tr '\n' ' ' ); }
is() {
    local label="$1" want="$2" got
    shift 2
    if got=$(run "$@") && [ "$got" = "$want" ]; then pass "$label"; else fail "$label: want '$want' got '$got'"; fi
}

is "a script picks the tests that hold its name, in its folder and tests/" \
    "scripts/a/test-run.sh scripts/a/tests/test-run-extra.sh " scripts/a/run.sh
is "a script at the root picks the test beside it" "test-root.sh " root.sh
is "a dot in a script name is no wildcard" "" sync.v2.sh
is "a test with a non-ASCII name picks itself" "test-café.sh " test-café.sh
is "a changed test picks itself" "scripts/a/test-runner.sh " scripts/a/test-runner.sh
is "a deleted test picks nothing" "" scripts/a/test-gone.sh
is "a package file picks the package once, its JS test not apart" \
    "package:scripts/pkg " scripts/pkg/src/x.ts scripts/pkg/src/x.test.ts
is "go code picks go test for its module" "go:core " core/main.go
is "the table reaches what a name does not" "scripts/h/test-shared-user.sh " scripts/lib/shared.sh
mk scripts/ui/public/app.js; mk scripts/ui/tests/x.test.ts; mk scripts/ui/README.md; git -C "$fx" add -A
printf '^scripts/ui/\tbun:scripts/ui\n' >> "$fx/table.tsv"
is "a program in a folder of Bun tests picks the folder" "bun:scripts/ui " scripts/ui/public/app.js
is "a changed test there picks itself alone" "scripts/ui/tests/x.test.ts " scripts/ui/tests/x.test.ts
is "both together pick the folder and the test, which the check before the upload runs alone" "bun:scripts/ui scripts/ui/tests/x.test.ts " scripts/ui/tests/x.test.ts scripts/ui/public/app.js
is "a README there starts nothing" "" scripts/ui/README.md
is "a file no rule reaches picks nothing" "" docs/note.md
if grep -qxF 'no test of its own: docs/note.md' "$fx/err"; then pass "and is named"; else fail "unreached file not named"; fi

mk scripts/a/fixtures/test-made-up.mjs; mkdir -p "$fx/scripts/ci"; git -C "$fx" add -A
is "a file named like a test is picked" "scripts/a/fixtures/test-made-up.mjs " scripts/a/fixtures/test-made-up.mjs
printf 'scripts/a/fixtures/test-made-up.mjs\tfixture\nscripts/a/test-run.sh\thelper\n' > "$fx/scripts/ci/non-test-files.txt"
git -C "$fx" add -A
is "a name on the list of non-tests is never picked" "" scripts/a/fixtures/test-made-up.mjs
is "not beside a changed script either" "scripts/a/tests/test-run-extra.sh " scripts/a/run.sh
tree=$(git -C "$fx" write-tree)
if got=$(cd "$fx" && PICK_TREE="$tree" PICK_TABLE="$fx/table.tsv" bash "$pick" scripts/a/fixtures/test-made-up.mjs 2>/dev/null) && [ -z "$got" ]; then pass "nor in a named tree"; else fail "a named tree picked '$got'"; fi

printf '^scripts/.*\\.sh$\tscripts/h/test-shared-user.sh\twide\n^scripts/pkg$\tno-test-command\n' > "$fx/table.tsv"
is "a wide row still adds its suite" "scripts/h/test-shared-user.sh " scripts/lib/shared.sh
if grep -qxF 'no test of its own: scripts/lib/shared.sh' "$fx/err"; then pass "and does not count as a test of the file"; else fail "a wide row hid an unreached file"; fi
is "a package without a test command is no package" "scripts/h/test-shared-user.sh scripts/pkg/src/x.test.ts " scripts/pkg/src/x.sh scripts/pkg/src/x.ts

( cd "$repo/scripts" && bash "$pick" scripts/lib/zz-no-such-program.sh > /dev/null 2> "$fx/err" )
if grep -qxF 'no test of its own: scripts/lib/zz-no-such-program.sh' "$fx/err"; then pass "the shipped table names a script with no test, from a subfolder too"; else fail "shipped table hides an unreached script"; fi
( cd "$repo/scripts" && bash "$pick" scripts/ci/run-shell-tests.sh 2> "$fx/err" ) > "$fx/out"
if grep -q '^scripts/ci/test-run-shell-tests\.sh' "$fx/out"; then pass "picks from a subfolder"; else fail "nothing picked from a subfolder"; fi

printf '^docs/note\\.md$\tscripts/h/test-gone.sh\n' > "$fx/table.tsv"
is "a row whose suite is gone picks nothing" "" docs/note.md
if grep -qxF 'no test of its own: docs/note.md' "$fx/err"; then pass "and the file is named"; else fail "a row with no suite hid an unreached file"; fi

( cd "$repo" && bash "$pick" scripts/hooks/zz-new-hook.sh 2>"$fx/err" ) | cut -f 1 > "$fx/out"
if grep -qxF scripts/hooks/test-crlf-boundary.sh "$fx/out"; then pass "a new hook: test-crlf-boundary.sh"; else fail "a new hook: test-crlf-boundary.sh not picked"; fi
if grep -qxF scripts/hooks/bench-hook-stack.test.mjs "$fx/out"; then pass "a new hook: bench-hook-stack.test.mjs"; else fail "a new hook: bench-hook-stack.test.mjs not picked"; fi
if grep -qxF scripts/hooks/test-hook-jq-no-user-library.sh "$fx/out"; then pass "a new hook: test-hook-jq-no-user-library.sh"; else fail "a new hook: test-hook-jq-no-user-library.sh not picked"; fi
( cd "$repo" && bash "$pick" marketplace/plugins/himmel-ops/hooks/zz-new-hook.sh 2>"$fx/err" ) | cut -f 1 > "$fx/out"
if grep -qxF scripts/hooks/test-crlf-boundary.sh "$fx/out"; then pass "a new hook: test-crlf-boundary.sh"; else fail "a new hook: test-crlf-boundary.sh not picked"; fi
if grep -qxF scripts/hooks/bench-hook-stack.test.mjs "$fx/out"; then pass "a new hook: bench-hook-stack.test.mjs"; else fail "a new hook: bench-hook-stack.test.mjs not picked"; fi
if grep -qxF scripts/hooks/test-hook-jq-no-user-library.sh "$fx/out"; then pass "a new hook: test-hook-jq-no-user-library.sh"; else fail "a new hook: test-hook-jq-no-user-library.sh not picked"; fi
( cd "$repo" && bash "$pick" .claude/settings.json 2>"$fx/err" ) | cut -f 1 > "$fx/out"
if grep -qxF scripts/hooks/test-crlf-boundary.sh "$fx/out"; then pass "a changed hook timeout: test-crlf-boundary.sh"; else fail "a changed hook timeout: test-crlf-boundary.sh not picked"; fi
if grep -qxF scripts/hooks/bench-hook-stack.test.mjs "$fx/out"; then pass "a changed hook timeout: bench-hook-stack.test.mjs"; else fail "a changed hook timeout: bench-hook-stack.test.mjs not picked"; fi
if grep -qxF scripts/hooks/test-hook-jq-no-user-library.sh "$fx/out"; then pass "a changed hook timeout: test-hook-jq-no-user-library.sh"; else fail "a changed hook timeout: test-hook-jq-no-user-library.sh not picked"; fi
( cd "$repo" && bash "$pick" .codex/hooks.json 2>"$fx/err" ) | cut -f 1 > "$fx/out"
if grep -qxF scripts/hooks/test-crlf-boundary.sh "$fx/out"; then pass "a changed hook list: test-crlf-boundary.sh"; else fail "a changed hook list: test-crlf-boundary.sh not picked"; fi
if grep -qxF scripts/hooks/bench-hook-stack.test.mjs "$fx/out"; then pass "a changed hook list: bench-hook-stack.test.mjs"; else fail "a changed hook list: bench-hook-stack.test.mjs not picked"; fi
if grep -qxF scripts/hooks/test-hook-jq-no-user-library.sh "$fx/out"; then pass "a changed hook list: test-hook-jq-no-user-library.sh"; else fail "a changed hook list: test-hook-jq-no-user-library.sh not picked"; fi
( cd "$repo" && bash "$pick" docs/setup/settings-template.json 2>"$fx/err" ) | cut -f 1 > "$fx/out"
if grep -qxF scripts/hooks/test-crlf-boundary.sh "$fx/out"; then pass "a changed hook list: test-crlf-boundary.sh"; else fail "a changed hook list: test-crlf-boundary.sh not picked"; fi
if grep -qxF scripts/hooks/bench-hook-stack.test.mjs "$fx/out"; then pass "a changed hook list: bench-hook-stack.test.mjs"; else fail "a changed hook list: bench-hook-stack.test.mjs not picked"; fi
if grep -qxF scripts/hooks/test-hook-jq-no-user-library.sh "$fx/out"; then pass "a changed hook list: test-hook-jq-no-user-library.sh"; else fail "a changed hook list: test-hook-jq-no-user-library.sh not picked"; fi
( cd "$repo" && bash "$pick" scripts/lib/wire-pretooluse-hooks.sh 2>"$fx/err" ) | cut -f 1 > "$fx/out"
if grep -qxF scripts/hooks/test-crlf-boundary.sh "$fx/out"; then pass "a changed hook list: test-crlf-boundary.sh"; else fail "a changed hook list: test-crlf-boundary.sh not picked"; fi
if grep -qxF scripts/hooks/bench-hook-stack.test.mjs "$fx/out"; then pass "a changed hook list: bench-hook-stack.test.mjs"; else fail "a changed hook list: bench-hook-stack.test.mjs not picked"; fi
if grep -qxF scripts/hooks/test-hook-jq-no-user-library.sh "$fx/out"; then pass "a changed hook list: test-hook-jq-no-user-library.sh"; else fail "a changed hook list: test-hook-jq-no-user-library.sh not picked"; fi
( cd "$repo" && bash "$pick" scripts/luna/pipeline-cadence.sh 2>"$fx/err" ) | cut -f 1 > "$fx/out"
if grep -qxF scripts/hooks/test-crlf-boundary.sh "$fx/out"; then pass "a changed hook list: test-crlf-boundary.sh"; else fail "a changed hook list: test-crlf-boundary.sh not picked"; fi
if grep -qxF scripts/hooks/bench-hook-stack.test.mjs "$fx/out"; then pass "a changed hook list: bench-hook-stack.test.mjs"; else fail "a changed hook list: bench-hook-stack.test.mjs not picked"; fi
if grep -qxF scripts/hooks/test-hook-jq-no-user-library.sh "$fx/out"; then pass "a changed hook list: test-hook-jq-no-user-library.sh"; else fail "a changed hook list: test-hook-jq-no-user-library.sh not picked"; fi

missing=""
tree=$'\n'$(git -C "$repo" ls-files)$'\n'
while IFS=$'\t' read -r pattern targets _; do
    case "$pattern" in '' | '#'*) continue ;; esac
    read -r -a want <<< "$targets"
    for t in "${want[@]}"; do
        case "$t" in
            no-test-command | package:* | go:* | *'*'*) continue ;;
            bun:*)
                grep -qF -- "run-bun-tests.sh ${t#bun:} ${t#bun:} " "$repo/.github/workflows/ci.yml" || missing="$missing $t(the full run does not start it so)"
                case "$tree" in *$'\n'"${t#bun:}/"*.test.ts$'\n'* | *$'\n'"${t#bun:}/"*.test.mjs$'\n'*) ;; *) missing="$missing $t" ;; esac
                continue ;;
        esac
        case "$tree" in *$'\n'"$t"$'\n'*) ;; *) missing="$missing $t" ;; esac
    done
done < "$here/pick-tests.tsv"
while read -r program folder; do
    if (cd "$repo" && bash "$pick" "$program" 2> /dev/null) | cut -f1 | grep -xF "bun:$folder" > /dev/null; then pass "$program starts the Bun tests of its folder"; else fail "$program starts no Bun test"; fi
done << 'ROWS'
scripts/config-ui/public/app.js scripts/config-ui
scripts/config-ui/agui-web/src/poll.ts scripts/config-ui
scripts/telegram/run.ts scripts/telegram
scripts/telegram/run-prompt.md scripts/telegram
ROWS
if [ -z "$missing" ]; then pass "every suite the table names exists"; else fail "table names missing suites:$missing"; fi

wrong=""
while IFS= read -r manifest; do
    case "$(cd "$repo" && bash "$pick" "$manifest" 2> /dev/null)" in *package:*) ;; *) continue ;; esac
    folder=${manifest%/package.json}
    command=$(jq -r '.scripts.test // ""' "$repo/$manifest")
    if [ -f "$repo/$folder/bun.lock" ]; then
        case "$command" in '' | 'bun test'*) ;; *) wrong="$wrong $folder($command)" ;; esac
        case "$tree" in *$'\n'"$folder/"*.test.ts$'\n'*) ;; *) wrong="$wrong $folder(no tests)" ;; esac
    elif [ -z "$command" ]; then
        wrong="$wrong $folder(no test command)"
    fi
done < <(git -C "$repo" ls-files -- '*package.json' ':!*/fixtures/*')
if [ -z "$wrong" ]; then pass "every package the pick names has tests that bun test or npm test runs"; else fail "the pick names packages it cannot test:$wrong"; fi

mkdir -p "$fx/bin" "$fx/marketplace/plugins/obsidian-triage/tools"
awk '/^      - name: Run them$/ { on = 1; next } on && /^(      - |  [a-z])/ { exit } on && body { print } on && /^        run: \|$/ { body = 1 }' "$repo/.github/workflows/pr.yml" | sed 's/^          //' > "$fx/step"
cat > "$fx/bin/bun" << 'STUB'
#!/usr/bin/env bash
echo "${0##*/} $*" >> "$CALLS"
STUB
cp "$fx/bin/bun" "$fx/bin/node"
chmod +x "$fx/bin/bun" "$fx/bin/node"
cat > "$fx/marketplace/plugins/obsidian-triage/tools/ensure-deps.sh" << 'STUB'
echo deps >> "$CALLS"
STUB
echo 'import { test } from "bun:test";' > "$fx/b.test.mjs"; echo "import { test } from 'bun:test';" > "$fx/c.test.mjs"; echo 'import test from "node:test";' > "$fx/n.test.mjs"
starts() {
    local label="$1" expected="$2" got
    shift 2
    printf '%s\n' "$@" > "$fx/picked"; : > "$fx/calls"
    if ( cd "$fx" && PART=others CALLS="$fx/calls" RUNNER_TEMP="$fx" PATH="$fx/bin:$PATH" bash -eo pipefail "$fx/step" ) > "$fx/log" 2>&1 && got=$(tr '\n' '|' < "$fx/calls") && [ "$got" = "$expected" ]; then pass "$label"; else fail "$label: started '$(cat "$fx/calls")', $(tail -n 1 "$fx/log")"; fi
}
starts "a .mjs test written for bun starts with bun, the others with node" 'bun test ./b.test.mjs|bun test ./c.test.mjs|node --test n.test.mjs|' b.test.mjs c.test.mjs n.test.mjs
cat > "$fx/scripts/ci/run-bun-tests.sh" << 'STUB'
echo "folder $1 $2" >> "$CALLS"
STUB
starts "a folder of Bun tests starts with the program of the full run" 'folder scripts/ui scripts/ui|' bun:scripts/ui
starts "the notes plugin gets its packages before a .mjs test too" 'deps|node --test marketplace/plugins/obsidian-triage/tests/test-x.mjs|' marketplace/plugins/obsidian-triage/tests/test-x.mjs

if awk '/^  [a-z-]+:$/ { job = $1 } job != "go:" && /go test/ { found = 1 } END { exit !found }' "$repo/.github/workflows/pr.yml"; then
    fail "pr.yml runs Go tests in the CI image, which has no en_US.UTF-8"
else
    pass "pr.yml keeps the Go tests out of the CI image"
fi
cheap=$(awk '/^      - name: cheap checks of the whole tree$/ { on = 1; next } on && /^(      - |  [a-z])/ { exit } on' "$repo/.github/workflows/pr.yml")
cat > "$fx/condition" << 'TEXT'
${{ !cancelled() }}
TEXT
if [ "$(sed -n 's/^        if: //p' <<< "$cheap")" = "$(cat "$fx/condition")" ]; then pass "the short checks of the whole tree run on every pull request"; else fail "the short checks have another condition, or are gone"; fi
sed '1,/^        run: |$/d; s/^          //' <<< "$cheap" > "$fx/cheap"
mkdir -p "$fx/stubs" "$fx/temp"
cat > "$fx/stubs/bash" << 'STUB'
#!/bin/sh
case "${0##*/} $*" in
    *"$BREAK"*) echo broken; exit 1 ;;
    *version-write-lists*) echo '[]' ;;
esac
STUB
cp "$fx/stubs/bash" "$fx/stubs/node"; cp "$fx/stubs/bash" "$fx/stubs/bun"; chmod +x "$fx/stubs/"*
name=$(sed -n "s/.*--test-name-pattern '\([^']*\)' .*/\1/p" "$fx/cheap")
if [ -n "$name" ] && grep -F "test('$name" "$repo/scripts/hooks/run-hook-with-bash.test.mjs" > /dev/null; then pass "the case picked by its name exists"; else fail "no test case is named '$name'"; fi
printf 'scripts/a/test-run.sh\trun\t1\n' > "$fx/scripts/ci/final-check-scans.txt"
shell=$(command -v bash)
cheap_run() { ( cd "$fx" && BREAK="$1" RUNNER_TEMP="$fx/temp" PATH="$fx/stubs:$PATH" "$shell" -e "$fx/cheap" ) > "$fx/log" 2>&1; }
if cheap_run nothing-breaks && [ "$(cat "$fx/temp/scans")" = scripts/a/test-run.sh ]; then pass "they are green when each of them is, and take the scans of the list"; else fail "the short checks are red without a reason: $(tail -n 3 "$fx/log")"; fi
for broken in run-shell-tests.sh gen-commands-catalog.mjs gen-secrets-doc.mjs gen-tooling-catalog.sh gen-profiles-catalog.sh skill-listing.test.mjs run-hook-with-bash.test.mjs check-test-honesty.sh rows-are-sound test-minerva-brainstorming-anchors.sh version-write-lists.ts; do
    named=$broken; [ "$broken" != version-write-lists.ts ] || named=writers_are_listed
    if cheap_run "$broken"; then fail "the short checks are green although $broken is red"
    elif [ "$(grep -c '^FAIL ' "$fx/log")" = 1 ] && grep '^FAIL ' "$fx/log" | grep -F "$named" > /dev/null; then pass "red when $broken is, and only for it"
    else fail "red, but not for $broken alone: $(grep '^FAIL ' "$fx/log")"; fi
done
for module in core controlplane; do
    if awk '/^[a-z]/ { on = 0 } /^on:/ { on = 1 } on && /^  [a-z_]+:/ { pr = ($1 == "pull_request:") } on && pr && $0 == "      - \047" m "/**\047" { found = 1 } END { exit !found }' m="$module" "$repo/.github/workflows/$module.yml" \
        && grep -q 'go test' "$repo/.github/workflows/$module.yml"; then
        pass "$module.yml runs go test for a pull request that changes $module/"
    else
        fail "nothing runs go test for a pull request that changes $module/"
    fi
done

[ "$failures" -eq 0 ] || { echo "FAIL: $failures case(s) failed"; exit 1; }
