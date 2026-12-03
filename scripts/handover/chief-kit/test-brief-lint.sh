#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # A && B || C is intentional in the ok/bad reporting lines, as in test-headed-arm-worker.sh; section 15's hook commands are literal text
# scripts/handover/chief-kit/test-brief-lint.sh - suite for brief-lint.sh
# the arming-time check that a worker or judge brief carries a
# filled `> **Prior art:**` line, plus the headed-arm-worker.sh call site that
# refuses an arming with a failing brief unless --no-prior-art-check is passed.
#
# Asserts:
#   1. A brief with no Prior art line, an empty one, a bare `none` (any case or
#      trailing punctuation), an unfilled `<placeholder>`, or `none found` with
#      no query all FAIL (exit 1, reason on stderr).
#   2. A filled line, `none found (<query>)`, and a multi-line filled field PASS.
#   3. Usage errors exit 2 (no arg, unreadable file).
#   4. headed-arm-worker.sh refuses a template-shaped brief (carries a `> **Contract:**`
#      or `> **Completion condition:**` line) that fails the lint, naming
#      --no-prior-art-check; the flag lets it through; a filled brief passes;
#      a relay or consult launch is not gated; a brief with neither
#      field is gated too (4e).
#   5. a fresh brief with no front-matter `description:` (or the
#      template placeholder) FAILS, naming the field; a doc whose Results already
#      holds a bullet (a resume) passes without one. headed-arm-worker.sh refuses a
#      fresh template-shaped launch with no description, --no-prior-art-check
#      or not, and still resumes a doc that has run.
#   14. a worker brief (a Contract line, not --judge, fresh or resumed) whose resume_cwd is inside a primary checkout
#      (its .git a directory, no .single-writer) is refused, exit 3 in two lines, with and without --core-only; a
#      classifier crash refuses too; worktrees, plain directories and .single-writer repos pass; the lint agrees with
#      the guard's main_checkout_verdict on a tracked file at the directory's top.
set -u
export JIRA_PROJECTS=HIMMEL,QQQ,ZZZ JIRA_PROJECT_KEY=HIMMEL
export UNGUARDED_LAUNCH_OK=1
unset BRIEF_LINT_TEST_ENVLOG
unset CLAUDE_GLM_CONFIG_DIR  # the classifier reads it for its claude-glm lists: an inherited one would redirect every row
HERE="$(cd "$(dirname "$0")" && pwd)"
LINT="$HERE/brief-lint.sh"
WORKER="$HERE/headed-arm-worker.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/brief-lint.XXXXXX")" || exit 1; trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }
expect_rc() { # label want-rc doc
    local rc=0 err
    err="$(bash "$LINT" "$3" 2>&1 >/dev/null)" || rc=$?
    if [ "$rc" -eq "$2" ]; then ok "$1"; else bad "$1 (rc=$rc want $2): $err"; fi
}
mk_raw() { # name lines...
    local f="$tmp/$1.md"; shift
    printf '%s\n' "$@" > "$f"
}
mk_wt() { # dir: a linked worktree, on branch wt, of a scratch base repo <dir>.base holding one committed file `tracked`
    git init -q "$1.base" && printf 'x\n' > "$1.base/tracked" && git -C "$1.base" add tracked \
        && git -C "$1.base" -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m base \
        && git -C "$1.base" worktree add -q -b wt "$1" >/dev/null 2>&1
}
tmp_in_repo=0; git -C "$tmp" rev-parse --git-dir >/dev/null 2>&1 && tmp_in_repo=1
# A template brief opens with front matter carrying its description and the absolute directory its worker starts in.
CW_HIM="$tmp/cwd-himmel"; mk_wt "$CW_HIM" || exit 1; mkdir -p "$CW_HIM/scripts/handover/chief-kit"; : > "$CW_HIM/scripts/handover/chief-kit/headed-arm-worker.sh"
mk() { # name lines...
    local n="$1"; shift
    mk_raw "$n" '---' 'description: Check the lint on a test brief' "resume_cwd: $CW_HIM" '---' "$@"
}

# A worker brief (a `> **Contract:**` line) carries the search directive as a continuation of its Prior art field.
# shellcheck disable=SC2016  # the backticks are literal brief text, not command substitution
DIR_LINE='> Before you design, run `bash /x/scripts/lib/qmd-bounded.sh query -c jira-himmel "lint"` (tickets and PRs) and `bash /x/scripts/lib/qmd-bounded.sh query -c luna "lint"` (specs, audits and decisions), and `bash scripts/graphify/worker-graph.sh explain "brief-lint"`, and cite what each returned. Your Results carry a `graph-qmd: <what each returned and whether used>` bullet, or `graph-qmd: n/a, shipping` on a resume that only ships.'

mk none '# brief' '> **Why:** x' '> **Contract:** y'
mk empty '# brief' '> **Prior art:**' '' '> **Contract:** y'
mk empty_sp '# brief' '> **Prior art:**    ' '' '> **Contract:** y'
mk bare_none '# brief' '> **Prior art:** none' '' '> **Contract:** y'
mk bare_None '# brief' '> **Prior art:** None.' '' '> **Contract:** y'
mk bare_NONE '# brief' '> **Prior art:**   NONE  ' '' '> **Contract:** y'
mk placeholder '# brief' '> **Prior art:** <related tickets, prior fixes, graph neighbours, with source>' '' '> **Contract:** y'
mk nf_noq '# brief' '> **Prior art:** none found' '' '> **Contract:** y'
mk nf_emptyq '# brief' '> **Prior art:** none found ()' '' '> **Contract:** y'
mk next_field '# brief' '> **Prior art:**' '> **Contract:** y'
mk empty_then_quote '# brief' '> **Prior art:**' '> ' '> unrelated quoted line' '' '> **Contract:** y'
mk nonepad_then_quote '# brief' '> **Prior art:** none' '>   ' '> unrelated quoted line' '' '> **Contract:** y'
mk filled '# brief' '> **Prior art:** HIMMEL-2581 (graphify non-adoption); fixed in #1500 (qmd jira-himmel)' "$DIR_LINE" '' '> **Contract:** y'
mk nf_q '# brief' '> **Prior art:** none found (qmd -c jira-himmel "prior art field")' "$DIR_LINE" '' '> **Contract:** y'
mk titled '# brief' '> **Prior art (required, HIMMEL-4573):** HIMMEL-2581 (graphify non-adoption)' "$DIR_LINE" '' '> **Contract:** y'
mk titled_bare '# brief' '> **Prior art (required, HIMMEL-4573):** none' '' '> **Contract:** y'
mk nf_ph '# brief' '> **Prior art:** none found (<query>)' '' '> **Contract:** y'
mk multi '# brief' '> **Prior art:**' '> HIMMEL-2581 graphify non-adoption (qmd jira-himmel)' '> #1500 prior fix' "$DIR_LINE" '' '> **Contract:** y'
mk first_none_then_more '# brief' '> **Prior art:** none' '> HIMMEL-1 is related' "$DIR_LINE" '' '> **Contract:** y'

expect_rc "1a no field fails" 1 "$tmp/none.md"
expect_rc "1b empty fails" 1 "$tmp/empty.md"
expect_rc "1c whitespace-only fails" 1 "$tmp/empty_sp.md"
expect_rc "1d bare none fails" 1 "$tmp/bare_none.md"
expect_rc "1e bare None. fails" 1 "$tmp/bare_None.md"
expect_rc "1f bare NONE fails" 1 "$tmp/bare_NONE.md"
expect_rc "1g unfilled placeholder fails" 1 "$tmp/placeholder.md"
expect_rc "1h none found without a query fails" 1 "$tmp/nf_noq.md"
expect_rc "1i none found () fails" 1 "$tmp/nf_emptyq.md"
expect_rc "1j empty line followed directly by the next field fails" 1 "$tmp/next_field.md"
expect_rc "1k none found (<query>) placeholder fails" 1 "$tmp/nf_ph.md"
expect_rc "1l titled field with a bare none fails" 1 "$tmp/titled_bare.md"
expect_rc "1m whitespace-only quote line ends the field, so an empty field fails" 1 "$tmp/empty_then_quote.md"
expect_rc "1n bare none then a whitespace-only quote line then unrelated text fails" 1 "$tmp/nonepad_then_quote.md"
expect_rc "2e template-titled field (required, ticket) passes" 0 "$tmp/titled.md"
expect_rc "2a filled passes" 0 "$tmp/filled.md"
expect_rc "2b none found (query) passes" 0 "$tmp/nf_q.md"
expect_rc "2c multi-line filled passes" 0 "$tmp/multi.md"
expect_rc "2d none then a continuation line passes (field is non-empty)" 0 "$tmp/first_none_then_more.md"

rc=0; bash "$LINT" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] && ok "3a no arg exits 2" || bad "3a no arg exits 2 (rc=$rc)"
rc=0; bash "$LINT" "$tmp/does-not-exist.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] && ok "3b unreadable file exits 2" || bad "3b unreadable file exits 2 (rc=$rc)"

# 4. Launcher call site. --dry-run exits before any launch, so no stubs needed;
# the gate must run before the dry-run exit. A fixed preflight stub keeps the
# bank state out of it.
printf '#!/usr/bin/env bash\necho PROCEED\n' > "$tmp/preflight.sh"; chmod +x "$tmp/preflight.sh"
mk tmpl_bad '# brief' '> **Why:** x' '> **Contract:** y' '## Results'
mk tmpl_bad_judge '# brief' '> **Completion condition:** z' '## Results'
mk tmpl_ok '# brief' '> **Prior art:** none found (qmd -c jira-himmel "x")' "$DIR_LINE" '> **Contract:** y' '## Results'
mk_raw fixture_plain '# fixture brief' '## Results'
mk_raw fixture_plain_ok '---' 'description: a plain fixture brief' '---' '# fixture brief' '> **Prior art:** none found (qmd -c jira-himmel "x")' '## Results'
run_worker() { # doc args...
    local doc="$1"; shift
    HEADED_ARM_WORKER_PREFLIGHT="$tmp/preflight.sh" WORKER_SESSION_REPO="$tmp" \
        bash "$WORKER" --dry-run "$@" "HIMMEL-9999-x" "$doc" "$tmp/signal" 9999999999 "$tmp/log" claude-sonnet-5-5 2>&1
}
rc=0; out="$(run_worker "$tmp/tmpl_bad.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q -- '--no-prior-art-check'; } \
    && ok "4a failing template brief is refused, flag named" || bad "4a failing template brief is refused (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/tmpl_bad_judge.md" --judge)" || rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q -- '--no-prior-art-check'; } \
    && ok "4b failing judge brief is refused" || bad "4b failing judge brief is refused (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/tmpl_bad.md" --profile worker-impl --no-prior-art-check)" || rc=$?
[ "$rc" -eq 0 ] && ok "4c --no-prior-art-check lets it through" || bad "4c --no-prior-art-check (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/tmpl_ok.md" --profile worker-impl)" || rc=$?
[ "$rc" -eq 0 ] && ok "4d filled template brief passes" || bad "4d filled template brief (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/fixture_plain.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -ne 0 ] && printf '%s' "$out" | grep -q -- '--no-prior-art-check'; } \
    && ok "4e a brief with no Contract/Completion field and no Prior art is refused" || bad "4e field-less brief is refused (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/fixture_plain.md" --profile worker-impl --no-prior-art-check)" || rc=$?
[ "$rc" -eq 0 ] && ok "4e2 --no-prior-art-check lets a field-less brief through" || bad "4e2 field-less brief with the flag (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/fixture_plain_ok.md" --profile worker-impl)" || rc=$?
[ "$rc" -eq 0 ] && ok "4e3 a field-less brief with a Prior art line and description arms (control)" || bad "4e3 field-less brief with Prior art (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/tmpl_bad.md" --relay)" || rc=$?
{ [ "$rc" -eq 0 ] && ! printf '%s' "$out" | grep -q -- 'no-prior-art-check'; } && ok "4f relay launch is not gated" || bad "4f relay launch is not gated (rc=$rc): $out"

# 5. description field.
PA='> **Prior art:** none found (qmd -c jira-himmel "x")'$'\n'"$DIR_LINE"
mk_raw desc_none '# brief' "$PA" '> **Contract:** y' '## Results (newest at the bottom)'
mk_raw desc_ph '---' 'description: <one plain-language line: what this worker is doing and why>' '---' '# brief' "$PA" '> **Contract:** y' '## Results (newest at the bottom)'
mk_raw desc_resumed '# brief' "$PA" '> **Contract:** y' '## Results (newest at the bottom)' '- 10:00 LIVE — started'
expect_rc "5a fresh brief with no description fails" 1 "$tmp/desc_none.md"
err="$(bash "$LINT" "$tmp/desc_none.md" 2>&1 >/dev/null)"
grep -q 'description:' <<< "$err" && ok "5b the failure names the description: field" || bad "5b the failure names the description: field: $err"
grep -q 'first line' <<< "$err" && ok "5b2 the failure says the '---' must be the first line" || bad "5b2 the failure does not name the first-line rule: $err"
expect_rc "5c placeholder description fails" 1 "$tmp/desc_ph.md"
expect_rc "5d a resumed doc (Results bullet) passes without a description" 0 "$tmp/desc_resumed.md"
rc=0; out="$(run_worker "$tmp/desc_none.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -q 'description:' <<< "$out"; } \
    && ok "5e launcher refuses a fresh brief with no description" || bad "5e launcher refuses a fresh brief with no description (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/desc_none.md" --profile worker-impl --no-prior-art-check)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -q 'description:' <<< "$out"; } \
    && ok "5f --no-prior-art-check does not bypass the description refusal" || bad "5f --no-prior-art-check bypassed the description refusal (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/desc_resumed.md" --profile worker-impl)" || rc=$?
[ "$rc" -eq 0 ] && ok "5g launcher resumes a doc that has run without a description" || bad "5g launcher resume of a pre-description doc (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/desc_none.md" --relay)" || rc=$?
[ "$rc" -eq 0 ] && ok "5h relay launch is not gated on a description" || bad "5h relay launch gated on a description (rc=$rc): $out"

# 6. Every brief template the launcher gates, filled the way a chief fills it
#    (each `<placeholder>` replaced), launches: a template that lacks a field the
#    gates require would refuse every brief written from it.
DOCS="$HERE/../../../docs/handover"
fill_template() { # template out
    awk '/^```markdown$/ { inb = 1; next } inb && /^```$/ { exit } inb' "$1" \
        | sed -E 's/<[^>]*>/filled/g; s/<[^>]*$/filled/; s/^> \*\*Writes:\*\*.*/> **Writes:** scripts\/fixture.sh/; s|^resume_cwd: filled$|resume_cwd: '"$CW_HIM"'|' > "$2"
}
fill_template "$DOCS/worker-brief-template.md" "$tmp/filled_worker.md"
fill_template "$DOCS/judge-brief-template.md" "$tmp/filled_judge.md"
grep -Eq '^> \*\*(Contract|Completion condition):\*\*' "$tmp/filled_worker.md" \
    && grep -Eq '^> \*\*(Contract|Completion condition):\*\*' "$tmp/filled_judge.md" \
    && ok "6a both filled templates are template-shaped (gated)" || bad "6a a filled template is not gate-shaped"
mkdir -p "$tmp/b6"; cp "$tmp/filled_worker.md" "$tmp/b6/filled_worker.md"
{ bash "$HERE/fleet-manifest.sh" control init "$tmp/b6/chief.fleet.json" --target 4 \
    && bash "$HERE/fleet-manifest.sh" control set "$tmp/b6/chief.fleet.json" --mode active --expect-gen 1 \
    && bash "$HERE/fleet-manifest.sh" add "$tmp/b6/chief.fleet.json" "$tmp/b6/filled_worker.md" --lane native --pending; } >/dev/null \
    || bad "6b fixture: the chief manifest for the filled worker brief could not be built"
rc=0; out="$(unset HIMMEL_CONSOLE_NAME; run_worker "$tmp/b6/filled_worker.md" --profile worker-impl --fleet "$tmp/b6/chief.fleet.json")" || rc=$?
[ "$rc" -eq 0 ] && ok "6b a filled worker-brief-template launches from the chief's manifest" || bad "6b filled worker-brief-template refused (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/filled_judge.md" --judge)" || rc=$?
[ "$rc" -eq 0 ] && ok "6c a filled judge-brief-template launches" || bad "6c filled judge-brief-template refused (rc=$rc): $out"
# 6b and 6c pass whether or not the placeholder is quoted: put `a: b` inside its quotes and parse the line.
tmpl_desc_parsed() { # template: the description line with `a: b` in the placeholder's place, parsed as YAML
    grep -m1 '^description:' "$1" | sed -E 's/^(description: ")[^"]*(")$/\1a: b\2/' \
        | python3 -I -c 'import sys,yaml; print(yaml.safe_load(sys.stdin.read())["description"],end="")' 2>/dev/null || printf 'PARSE-ERROR'
}
[ "$(tmpl_desc_parsed "$DOCS/worker-brief-template.md")" = "a: b" ] && ok "6d the worker template's description placeholder is quoted" || bad "6d worker template description placeholder is not double-quoted: $(tmpl_desc_parsed "$DOCS/worker-brief-template.md")"
[ "$(tmpl_desc_parsed "$DOCS/judge-brief-template.md")" = "a: b" ] && ok "6e the judge template's description placeholder is quoted" || bad "6e judge template description placeholder is not double-quoted: $(tmpl_desc_parsed "$DOCS/judge-brief-template.md")"

# 7. Writes is a path list; prose belongs on Writes note.
mk writes_paren "$PA" '> **Writes:** scripts/x/a.sh (no scripts/lib file until the chief rules)'
mk writes_word "$PA" '> **Writes:** scripts/x/a.sh and scripts/x/b.sh'
mk writes_wrapped_word "$PA" '> **Writes:** scripts/x/a.sh' '> no scripts/lib/'
mk writes_paths "$PA" "> **Writes:** \`scripts/x/a.sh\`, scripts/x/ README.md .gitignore new-file.sh"
mk writes_note "$PA" '> **Writes:** scripts/x/a.sh' '> **Writes note:** no scripts/lib file until the chief rules (read only)'
mk writes_none "$PA" '> **Writes:** none named' '> **Writes note:** scripts/lib/ is not a write'
mk writes_empty "$PA" '> **Writes:**' '> **Writes note:** scripts/lib/ is not a write'
expect_rc "7i an empty Writes is refused until the chief fills it" 1 "$tmp/writes_empty.md"
err="$(bash "$LINT" "$tmp/writes_empty.md" 2>&1 >/dev/null)"
grep -q 'chief' <<< "$err" && ok "7j an empty Writes refusal tells the chief to fill it" || bad "7j empty Writes refusal lacks chief hint: $err"
expect_rc "7a a parenthetical on Writes is refused" 1 "$tmp/writes_paren.md"
expect_rc "7b a non-path word on Writes is refused" 1 "$tmp/writes_word.md"
expect_rc "7c prose on a Writes continuation is refused" 1 "$tmp/writes_wrapped_word.md"
expect_rc "7d a path-only Writes line passes" 0 "$tmp/writes_paths.md"
expect_rc "7e prose on Writes note passes" 0 "$tmp/writes_note.md"
expect_rc "7f explicit none named passes" 0 "$tmp/writes_none.md"
for unsafe_path in 'scripts/lib/../config-ui/panel.ts' 'scripts/./x/a.sh' "$tmp/outside.sh"; do
    mk writes_unsafe "$PA" "> **Writes:** $unsafe_path"
    expect_rc "7k non-canonical Writes path is refused: $unsafe_path" 1 "$tmp/writes_unsafe.md"
done
mk writes_dotted "$PA" '> **Writes:** .github/workflows/check.yml scripts/.hidden/file.sh'
expect_rc "7l dotted names without dot segments still pass" 0 "$tmp/writes_dotted.md"
mkdir -p "$tmp/state"
mk writes_state "$PA" "> **Writes:** $tmp/state/specs/design.md"
HANDOVER_DIR="$tmp/state" expect_rc "7m normalized absolute state path passes" 0 "$tmp/writes_state.md"
mkdir -p "$tmp/outside"
ln -s "$tmp/outside" "$tmp/state/link"
mk writes_state_symlink "$PA" "> **Writes:** $tmp/state/link/spec.md"
HANDOVER_DIR="$tmp/state" expect_rc "7r absolute state symlink escaping the root is refused" 1 "$tmp/writes_state_symlink.md"
rc=0; out="$(HANDOVER_DIR="$tmp/state" run_worker "$tmp/writes_state.md" --profile worker-impl)" || rc=$?
[ "$rc" -eq 0 ] && ok "7s launcher preserves the configured state root for absolute Writes" || bad "7s launcher lost the configured state root (rc=$rc): $out"
mkdir -p "$tmp/dotenv-repo" || exit 1
git init -q "$tmp/dotenv-repo" || exit 1
printf 'HANDOVER_DIR=%s\n' "$tmp/state" > "$tmp/dotenv-repo/.env" || exit 1
rc=0; out="$(cd "$tmp/dotenv-repo" && env -u HANDOVER_DIR HOME="$tmp/dotenv-repo" HIMMEL_CONFIG_DIR="$tmp/dotenv-repo/no-config" HIMMELCTL_CACHE_DIR="$tmp/dotenv-repo/no-cache" bash "$LINT" "$tmp/writes_state.md" 2>&1)" || rc=$?
[ "$rc" -eq 0 ] && ok "7t absolute state Writes uses the dotenv-only root" || bad "7t dotenv-only root was not loaded (rc=$rc): $out"
HANDOVER_DIR="$tmp/missing-state" expect_rc "7o relative Writes needs no state root" 0 "$tmp/writes_paths.md"
HANDOVER_DIR="$tmp/missing-state" expect_rc "7p older brief needs no state root" 0 "$tmp/filled.md"
HANDOVER_DIR="$tmp/missing-state" expect_rc "7q absolute Writes without a resolvable state root is refused" 1 "$tmp/writes_state.md"
for unsafe_state_path in "$tmp/state-other/specs/design.md" "$tmp/state/../outside.md" "$tmp/state//specs/design.md"; do
    mk writes_state_unsafe "$PA" "> **Writes:** $unsafe_state_path"
    HANDOVER_DIR="$tmp/state" expect_rc "7n noncanonical or outside state path is refused: $unsafe_state_path" 1 "$tmp/writes_state_unsafe.md"
done
err="$(bash "$LINT" "$tmp/writes_paren.md" 2>&1 >/dev/null)"
grep -Fq '> **Writes note:**' <<< "$err" && ok "7g refusal names Writes note as the replacement" || bad "7g refusal lacks Writes note hint: $err"
rc=0; out="$(run_worker "$tmp/writes_word.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -ne 0 ] && grep -Fq '> **Writes note:**' <<< "$out"; } && ok "7h launcher refuses prose Writes with the fix hint" || bad "7h launcher accepted prose Writes (rc=$rc): $out"

# 8. The core gate's brief-lint half: every brief whose title names ticket keys is checked, whatever its shape, whether or
# not it has run. A key core-check answers NOT-CORE or BYPASS for passes; UNKNOWN refuses; CORE passes only when
# spec-check answers SPEC ok for it. A line the brief writes itself (Spec:, Core gate:) passes nothing. The CLI is a
# fixture stand-in over a fixture mirror (the real dist/ is untracked, absent in CI); the rows run in CI.
mkdir -p "$tmp/cg-mirror" "$tmp/cg-stub" "$tmp/cg-signed" "$tmp/no-dist"
printf '{"lastSync":"2026-11-01T00:00:00Z"}\n' > "$tmp/cg-mirror/.cursor.json"
cg_ticket() { # <KEY> <type> <priority>
    printf -- '---\nkey: "%s"\nstatus: "To Do"\ntype: "%s"\npriority: "%s"\nlabels: []\n---\n# %s: t\n' "$1" "$2" "$3" "$1" > "$tmp/cg-mirror/$1.md"
}
cg_ticket HIMMEL-9411 Task Medium   # core Writes, no spec
cg_ticket HIMMEL-9412 Task Medium   # core Writes, no spec (second key of a pair)
cg_ticket HIMMEL-9413 Task Medium   # core Writes, signed
cg_ticket HIMMEL-9414 Bug Medium    # a Bug: core-check answers BYPASS
cg_ticket HIMMEL-9640 Task Medium
printf -- '---\nkey: "HIMMEL-9415"\nstatus: "To Do"\ntype: "Task"\npriority: "Medium"\nlabels: ["core"]\n---\n# HIMMEL-9415: t\n' > "$tmp/cg-mirror/HIMMEL-9415.md"   # core by its label
printf -- '---\nkey: "HIMMEL-9416"\nstatus: "To Do"\ntype: "Task"\npriority: "Medium"\nlabels: []\n---\n# HIMMEL-9416: t\n\nEdit scripts/handover/chief-kit/go.sh to change the GO path.\n' > "$tmp/cg-mirror/HIMMEL-9416.md"   # core by the path its own body names
cg_ticket HIMMEL-9417 Task Medium   # names no path
printf -- '---\nkey: "HIMMEL-9418"\nstatus: "To Do"\ntype: "Task"\npriority: "Medium"\nlabels: ["core"]\n---\n# HIMMEL-9418: t\n\nWrite the design in docs/x.md only.\n' > "$tmp/cg-mirror/HIMMEL-9418.md"   # core by label, its body names only a docs path
printf '/state/specs/spec.md O-R1-9413\n' > "$tmp/cg-signed/HIMMEL-9413"
cat > "$tmp/cg-stub/index.js" <<'STUBEOF'
const fs = require('fs');
const a = process.argv.slice(2);
const opt = (n) => { const i = a.indexOf(n); return i < 0 ? null : a[i + 1]; };
const mirror = opt('--mirror');
const ticket = (k) => {
  let t;
  try { t = fs.readFileSync(mirror + '/' + k + '.md', 'utf8'); } catch (e) { return null; }
  const f = (n) => ((t.match(new RegExp('^' + n + ': (.*)$', 'm')) || [])[1] || '').replace(/"/g, '');
  return { type: f('type'), labels: f('labels') };
};
if (a[0] === 'release' && a[1] === 'core-check') {
  if (process.env.BRIEF_LINT_TEST_ENVLOG) fs.appendFileSync(process.env.BRIEF_LINT_TEST_ENVLOG, 'JIRA_PROJECTS=' + (process.env.JIRA_PROJECTS || '') + ' JIRA_PROJECT_KEY=' + (process.env.JIRA_PROJECT_KEY || '') + '\n');
  const paths = (opt('--paths') || '').split(',').filter(Boolean);
  const abs = paths.find((p) => p.startsWith('/'));
  if (abs) { console.error('release core-check: --paths takes repository-relative paths; ' + abs + ' is absolute'); process.exit(1); }
  const hit = paths.find((p) => /^(scripts\/handover\/|marketplace\/plugins\/himmel-bus\/)/.test(p));
  const design = a.includes('--docs-only') && paths.length > 0 && paths.every((p) => p.startsWith('docs/') || p.endsWith('.md'));
  for (const k of a.slice(a.indexOf('--key') + 1)) {
    const t = ticket(k);
    if (!t) console.log('UNKNOWN ' + k);
    else if (fs.existsSync((process.env.BRIEF_LINT_TEST_NEEDS || '/nonexistent') + '/' + k)) process.stdout.write(fs.readFileSync(process.env.BRIEF_LINT_TEST_GOLDEN, 'utf8'));
    else if (t.type === 'Bug') console.log('BYPASS ' + k + ' bug a Bug is not gated');
    else if (hit) console.log('CORE ' + k + ' ' + hit);
    else if (t.labels.includes('core')) console.log(design ? 'BYPASS ' + k + ' design core by label only, docs-only leg' : 'CORE ' + k + ' label core');
    else console.log('NOT-CORE ' + k);
  }
} else if (a[0] === 'release' && a[1] === 'spec-check') {
  let missing = 0;
  for (const k of a.slice(a.indexOf('--mirror') + 2)) {
    const sl = (process.env.BRIEF_LINT_TEST_SPECLINE || '/nonexistent') + '/' + k;
    if (fs.existsSync(sl)) {
      const l = fs.readFileSync(sl, 'utf8').replace(/\n$/, '');
      console.log(l);
      if (!l.startsWith('SPEC ok ')) missing = 1;
      continue;
    }
    let r = '';
    try { r = fs.readFileSync(process.env.BRIEF_LINT_TEST_SIGNED + '/' + k, 'utf8').trim(); } catch (e) { missing = 1; }
    console.log(r ? 'SPEC ok ' + k + ' ' + r : 'NO-SPEC ' + k);
  }
  process.exit(missing);
} else if (a[0] === 'release' && a[1] === 'bucket-check') {
  if (process.env.BRIEF_LINT_TEST_LOG) fs.appendFileSync(process.env.BRIEF_LINT_TEST_LOG, a.join(' ') + '\n');
  for (const k of a.slice(a.indexOf('--mirror') + 2)) {
    let v = '';
    try { v = fs.readFileSync((process.env.BRIEF_LINT_TEST_BUCKET || '') + '/' + k, 'utf8').trim(); } catch (e) { v = ''; }
    if (v === 'EXIT1') { console.error('stub jira: bucket-check failed'); process.exit(1); }
    if (v === 'NOLINE') continue;
    if (v === 'SLEEP') { setTimeout(() => console.log('IN ' + k), 8000); continue; }
    console.log(v || 'IN ' + k + ' current=v1.1.3 via=mirror');
  }
} else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
STUBEOF
export BRIEF_LINT_MIRROR="$tmp/cg-mirror" BRIEF_LINT_JIRA_CLI="$tmp/cg-stub/index.js" BRIEF_LINT_TEST_SIGNED="$tmp/cg-signed"
CORE_W='> **Writes:** scripts/handover/chief-kit/next-dispatchable.sh'
mk core_none '# HIMMEL-9411 — a core fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
mk core_signed '# HIMMEL-9413 — a core fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
mk core_self_gate '# HIMMEL-9411 — a core fix' "$PA" '> **Contract:** y' "$CORE_W" '> **Core gate:** HIMMEL-9411 bypass=design — written by the brief itself' '## Results (newest at the bottom)'
mk core_self_spec '# HIMMEL-9411 — a core fix' "$PA" '> **Contract:** y' "$CORE_W" '> **Spec:** HIMMEL-9411 /state/specs/spec.md (O-R1-9411)' '## Results (newest at the bottom)'
mk core_docs '# HIMMEL-9411 — a docs fix' "$PA" '> **Contract:** y' '> **Writes:** docs/internals/x.md' '## Results (newest at the bottom)'
mk core_ran '# HIMMEL-9411 — a core fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)' '- 10:00 LIVE — started'
mk bug_ran '# HIMMEL-9414 — a bug fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)' '- 10:00 LIVE — started'
mk core_judge '# HIMMEL-9411 — a core review' "$PA" '> **Completion condition:** z' "$CORE_W" '## Results (newest at the bottom)'
mk core_nocontract '# HIMMEL-9411 — a core fix' "$PA" "$CORE_W" '## Results (newest at the bottom)'
mk core_unknown '# HIMMEL-9499 — a core fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
mk core_pair '# HIMMEL-9413 + HIMMEL-9412 — a core pair' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
expect_rc "8a a core build brief with no signed spec is refused (exit 3)" 3 "$tmp/core_none.md"
err="$(bash "$LINT" "$tmp/core_none.md" 2>&1 >/dev/null)"
grep -Fq 'core brief HIMMEL-9411 is core' <<< "$err" && grep -Fq 'no signed minerva spec' <<< "$err" \
    && ok "8a2 the refusal names the key and the missing spec" || bad "8a2 refusal text: $err"
! grep -Eq 'Spec:|Core gate|bypass=' <<< "$err" && ok "8a3 the refusal names no line that would make it pass" || bad "8a3 refusal names a passing line: $err"
expect_rc "8b a core brief whose key spec-check answers SPEC ok passes" 0 "$tmp/core_signed.md"
mk core_gpt '# HIMMEL-9413 — adopt the GPT-6.2 models' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
expect_rc "8x1 a model version in the title is not read as a key of an unlisted project" 0 "$tmp/core_gpt.md"
mk core_gpt_unknown '# HIMMEL-9499 — adopt the GPT-6.2 models' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
rc=0; err="$(bash "$LINT" "$tmp/core_gpt_unknown.md" 2>&1 >/dev/null)" || rc=$?
{ [ "$rc" -eq 3 ] && grep -Fq 'core brief HIMMEL-9499 is not in the Jira mirror' <<< "$err"; } \
    && ok "8x3 an unknown key of a configured project is still refused" || bad "8x3 rc=$rc: $err"
git init -q "$tmp/fb-home" || exit 1; mkdir -p "$tmp/fb-home/no-config" "$tmp/fb-home/.himmel"
fb_lint() {
    local a=(); while [ "$1" != -- ]; do a+=("$1"); shift; done; shift
    rc=0; err="$(cd "$tmp/fb-home" && env -u HIMMEL_PROFILE "${a[@]}" HOME="$tmp/fb-home" HIMMEL_CONFIG_DIR="$tmp/fb-home/no-config" HIMMELCTL_CACHE_DIR="$tmp/fb-home/no-cache" bash "$LINT" "$@" 2>&1 >/dev/null)" || rc=$?
}
fb_gpt6() { [ "$rc" -eq 3 ] && grep -Fq 'core brief GPT-6 is not in the Jira mirror' <<< "$err"; }
fb_unleaked() { local g=0; [ -s "$1" ] || return 1; grep -Fvxq 'JIRA_PROJECTS= JIRA_PROJECT_KEY=' "$1" || g=$?; [ "$g" -eq 1 ]; }
fb_lint -u JIRA_PROJECTS -u JIRA_PROJECT_KEY -- "$tmp/core_gpt.md"
fb_gpt6 && ok "8x4 with no configured project any prefix is still read" || bad "8x4 rc=$rc: $err"
: > "$tmp/fb-home/README"
fb_lint -u JIRA_PROJECT_KEY 'JIRA_PROJECTS=*' -- "$tmp/core_gpt.md"
fb_gpt6 && ok "8x4b only malformed entries fall back to any prefix and nothing is globbed" || bad "8x4b rc=$rc: $err"
fb_lint -u JIRA_PROJECT_KEY 'JIRA_PROJECTS=HIMMEL LUNA' -- "$tmp/core_gpt.md"
fb_gpt6 && ok "8x4c a space-separated list is malformed and falls back to any prefix" || bad "8x4c rc=$rc: $err"
mk core_mixed '# HIMMEL-9499 + QQQ-9999 — adopt the GPT-6.2 models' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
fb_lint -u JIRA_PROJECT_KEY 'JIRA_PROJECTS=HIMMEL LUNA,QQQ' -- "$tmp/core_mixed.md"
{ [ "$rc" -eq 3 ] && grep -Fq 'core brief QQQ-9999 is not in the Jira mirror' <<< "$err" && ! grep -Eq 'core brief (HIMMEL-9499|GPT-6) ' <<< "$err"; } \
    && ok "8x4d a malformed entry is dropped and only the valid one beside it is read" || bad "8x4d rc=$rc: $err"
fb_lint -u JIRA_PROJECTS JIRA_PROJECT_KEY=HIMMEL -- "$tmp/core_gpt.md"
[ "$rc" -eq 0 ] && ok "8x5 the default project alone is a configured prefix" || bad "8x5 rc=$rc: $err"
fb_lint -u JIRA_PROJECT_KEY 'JIRA_PROJECTS= himmel , ' -- "$tmp/core_gpt.md"
[ "$rc" -eq 0 ] && ok "8x6 padded lower-case entries are normalised" || bad "8x6 rc=$rc: $err"
fb_lint -u JIRA_PROJECT_KEY 'JIRA_PROJECTS="HIMMEL"' -- "$tmp/core_gpt.md"
[ "$rc" -eq 0 ] && ok "8x6b a quoted value loses its quotes" || bad "8x6b rc=$rc: $err"
printf 'JIRA_PROJECTS=HIMMEL\n' > "$tmp/fb-home/no-config/himmel.conf"
fb_lint -u JIRA_PROJECTS -u JIRA_PROJECT_KEY BRIEF_LINT_TEST_ENVLOG="$tmp/fb-envlog" -- "$tmp/core_gpt.md"
{ [ "$rc" -eq 0 ] && fb_unleaked "$tmp/fb-envlog"; } \
    && ok "8x7 the prefixes come from himmel.conf and the CLI is handed neither key" || bad "8x7 rc=$rc envlog=$(cat "$tmp/fb-envlog" 2>&1): $err"  # read-sink-ok: this row's own scratch log
fb_lint -u JIRA_PROJECTS -u JIRA_PROJECT_KEY BRIEF_LINT_TEST_ENVLOG="$tmp/fb-envlog-s" -- --skip-bucket "$tmp/core_gpt.md"
{ [ "$rc" -eq 0 ] && fb_unleaked "$tmp/fb-envlog-s"; } \
    && ok "8x7s the same holds on the generator's --skip-bucket lint" || bad "8x7s rc=$rc envlog=$(cat "$tmp/fb-envlog-s" 2>&1): $err"  # read-sink-ok: this row's own scratch log
printf 'JIRA_PROJECTS=ZZZ\nJIRA_PROJECT_KEY=ZZZ\n' > "$tmp/fb-home/.himmel/project.conf"
fb_lint -u JIRA_PROJECTS -u JIRA_PROJECT_KEY -- "$tmp/core_gpt_unknown.md"
[ "$rc" -eq 0 ] && ok "8x8 the cwd repo's project.conf decides before himmel.conf" || bad "8x8 rc=$rc: $err"
rm -f "$tmp/fb-home/no-config/himmel.conf" "$tmp/fb-home/.himmel/project.conf"
expect_rc "8c a self-written Core gate: bypass= line passes nothing" 3 "$tmp/core_self_gate.md"
expect_rc "8d a self-written Spec: line passes nothing when spec-check says NO-SPEC" 3 "$tmp/core_self_spec.md"
expect_rc "8e a non-core brief (docs-only Writes) passes" 0 "$tmp/core_docs.md"
# the path list is holds.py's parser (a parenthetical is not a write there); the shape lint stays raw, so the prose is still refused
mk core_paren '# HIMMEL-9411 — a core fix' "$PA" '> **Contract:** y' '> **Writes:** scripts/handover/chief-kit/next-dispatchable.sh (see the ticket)' '## Results (newest at the bottom)'
expect_rc "8e2 a prose token on a Writes line is still refused, whatever path list holds.py reads" 1 "$tmp/core_paren.md"
# a broken holds.py must not fail the core check: the path list falls back to the raw split of the Writes text
KIT8="$tmp/kit8/scripts/handover"; mkdir -p "$KIT8"; cp -r "$HERE" "$KIT8/chief-kit"; ln -s "$HERE/../../lib" "$tmp/kit8/scripts/lib"
printf 'raise RuntimeError("broken")\n' > "$KIT8/chief-kit/holds.py"
rc=0; bash "$KIT8/chief-kit/brief-lint.sh" "$tmp/core_docs.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] && ok "8e3 a broken holds.py: a docs-only brief still passes the core check" || bad "8e3 broken holds.py docs brief rc=$rc want 0"
rc=0; bash "$KIT8/chief-kit/brief-lint.sh" "$tmp/core_none.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] && ok "8e4 a broken holds.py: a core brief with no spec is still refused as core (exit 3)" || bad "8e4 broken holds.py core brief rc=$rc want 3"
expect_rc "8f a Results bullet does not exempt a core key" 3 "$tmp/core_ran.md"
expect_rc "8f2 a doc that has run passes when core-check answers BYPASS for its key" 0 "$tmp/bug_ran.md"
expect_rc "8g a judge brief naming a core key is gated too" 3 "$tmp/core_judge.md"
expect_rc "8g2 a keyed brief with no Contract line is gated too" 3 "$tmp/core_nocontract.md"
expect_rc "8h a key the mirror lacks is refused, never passed" 3 "$tmp/core_unknown.md"
expect_rc "8h2 every title key is checked: a signed first key does not carry an unsigned second" 3 "$tmp/core_pair.md"
err="$(bash "$LINT" "$tmp/core_pair.md" 2>&1 >/dev/null)"
grep -Fq 'HIMMEL-9412' <<< "$err" && ! grep -Fq 'brief HIMMEL-9413 is core' <<< "$err" \
    && ok "8h3 the refusal names only the unsigned key" || bad "8h3 refusal text: $err"
rc=0; bash "$LINT" --core-only "$tmp/core_none.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] && ok "8h4 --core-only runs the core rule" || bad "8h4 --core-only on a core brief (rc=$rc)"
rc=0; bash "$LINT" --core-only "$tmp/none.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] && ok "8h5 --core-only skips the prior-art check" || bad "8h5 --core-only on a keyless no-prior-art brief (rc=$rc)"
# a brief with no usable Writes path is classified by the paths its ticket names in the mirror, never as no path at all
mk nw_label '# HIMMEL-9415 — core by label' "$PA" '> **Contract:** y' '## Results (newest at the bottom)'
mk nw_ticket '# HIMMEL-9416 — core by its own body' "$PA" '> **Contract:** y' '## Results (newest at the bottom)'
mk nw_none '# HIMMEL-9416 — core by its own body' "$PA" '> **Contract:** y' '> **Writes:** none named' '## Results (newest at the bottom)'
mk nw_prose '# HIMMEL-9416 — core by its own body' "$PA" '> **Contract:** y' '> **Writes:** see the ticket' '## Results (newest at the bottom)'
mk nw_dot '# HIMMEL-9416 — core by its own body' "$PA" '> **Contract:** y' '> **Writes:** see ticket. v1.2' '## Results (newest at the bottom)'
mk nw_clean '# HIMMEL-9417 — names no path' "$PA" '> **Contract:** y' '## Results (newest at the bottom)'
mk nw_two '# HIMMEL-9411 — a second Writes line holds the core path' "$PA" '> **Contract:** y' '> **Writes:** docs/handover/running-a-chief.md' '> **Writes:** scripts/handover/chief-kit/next-dispatchable.sh' '## Results (newest at the bottom)'
expect_rc "8h6 a core-labelled key with no Writes line is a core refusal" 3 "$tmp/nw_label.md"
expect_rc "8h7 a key core by its ticket's own paths, no Writes line, is a core refusal" 3 "$tmp/nw_ticket.md"
expect_rc "8h8 a 'none named' Writes line falls back to the ticket's paths" 3 "$tmp/nw_none.md"
rc=0; bash "$LINT" --core-only "$tmp/nw_prose.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] && ok "8h9 --core-only: a prose Writes line falls back to the ticket's paths" || bad "8h9 --core-only prose Writes (rc=$rc)"
expect_rc "8h10 a key that names no core path passes without a Writes line" 0 "$tmp/nw_clean.md"
expect_rc "8h11 every Writes line is read, not the first" 3 "$tmp/nw_two.md"
rc=0; bash "$LINT" --core-only "$tmp/nw_dot.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] && ok "8h14 prose with a dot ('ticket.', 'v1.2') is no path and falls back to the ticket's paths" || bad "8h14 dotted prose Writes (rc=$rc)"
rc=0; bash "$LINT" --core-only "$tmp/nw_ticket.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] && ok "8h12 --core-only resolves the same paths" || bad "8h12 --core-only no Writes (rc=$rc)"
# an absolute handover-root Writes path is a non-core Writes path, never an argument to the CLI (core.ts refuses absolute --paths)
mk abs_plain '# HIMMEL-9417 — absolute state Writes' "$PA" '> **Contract:** y' "> **Writes:** $tmp/state/specs/design.md" '## Results (newest at the bottom)'
mk abs_design '# HIMMEL-9415 — a design leg by label' "$PA" '> **Contract:** y' "> **Writes:** $tmp/state/specs/design.md" '## Results (newest at the bottom)'
mk abs_core '# HIMMEL-9411 — absolute state plus a core path' "$PA" '> **Contract:** y' "> **Writes:** $tmp/state/specs/design.md scripts/handover/chief-kit/next-dispatchable.sh" '## Results (newest at the bottom)'
mk abs_outside '# HIMMEL-9416 — an absolute path outside the root is no path' "$PA" '> **Contract:** y' '> **Writes:** /etc/passwd' '## Results (newest at the bottom)'
HANDOVER_DIR="$tmp/state" expect_rc "8m1 a keyed brief with an absolute handover-root Writes path passes on an unlabelled ticket" 0 "$tmp/abs_plain.md"
HANDOVER_DIR="$tmp/state" expect_rc "8m2 an absolute .md under the root on a core-labelled ticket is a design leg (rc 0)" 0 "$tmp/abs_design.md"
err="$(HANDOVER_DIR="$tmp/state" bash "$LINT" "$tmp/abs_design.md" 2>&1 >/dev/null)"
grep -Fq 'bypass=design' <<< "$err" && ok "8m3 the design bypass is printed" || bad "8m3 design bypass: $err"
HANDOVER_DIR="$tmp/state" expect_rc "8m4 an absolute path beside a core repo path gives a core refusal" 3 "$tmp/abs_core.md"
err="$(HANDOVER_DIR="$tmp/state" bash "$LINT" "$tmp/abs_core.md" 2>&1 >/dev/null)"
{ grep -Fq 'is core' <<< "$err" && ! grep -Fq 'CORE-CHECK-FAILED' <<< "$err"; } && ok "8m5 the refusal says core, not CORE-CHECK-FAILED" || bad "8m5 refusal text: $err"
rc=0; HANDOVER_DIR="$tmp/state" bash "$LINT" --core-only "$tmp/abs_outside.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] && ok "8m6 --core-only: an absolute path outside the root is no path, the ticket's own paths decide (core)" || bad "8m6 outside absolute (rc=$rc)"
rc=0; HANDOVER_DIR="$tmp/state" bash "$LINT" --core-only "$tmp/abs_design.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] && ok "8m7 --core-only resolves the handover root too" || bad "8m7 --core-only absolute Writes (rc=$rc)"
# docs_only comes from the brief's raw Writes tokens only: never from a filtered or ticket-derived path list
mk dn_ticket '# HIMMEL-9418 — core by label, no Writes line, body names only docs/x.md' "$PA" '> **Contract:** y' '## Results (newest at the bottom)'
mk dn_unknown '# HIMMEL-9415 — core by label, a code file beside a docs path' "$PA" '> **Contract:** y' '> **Writes:** docs/a.md setup.py' '## Results (newest at the bottom)'
mk dn_docs '# HIMMEL-9415 — core by label, a docs-only leg' "$PA" '> **Contract:** y' '> **Writes:** docs/a.md' '## Results (newest at the bottom)'
expect_rc "8n1 no Writes line on a core-labelled ticket naming only docs/x.md is not a design leg" 3 "$tmp/dn_ticket.md"
expect_rc "8n2 'docs/a.md setup.py' on a core-labelled ticket is not a design leg" 3 "$tmp/dn_unknown.md"
expect_rc "8n3 a docs-only Writes line on a core-labelled ticket is a design leg (control)" 0 "$tmp/dn_docs.md"
# a minerva design leg: the `> **Design leg:** minerva` line plus Writes confined to state-repo specs/ files launches on a
# core NO-SPEC key; the fixture ticket is core both by its label and by the core path its own body names
printf -- '---\nkey: "HIMMEL-9419"\nstatus: "To Do"\ntype: "Task"\npriority: "Medium"\nlabels: ["core"]\n---\n# HIMMEL-9419: t\n\nEdit scripts/handover/chief-kit/go.sh to add a guard.\n' > "$tmp/cg-mirror/HIMMEL-9419.md"
DL='> **Design leg:** minerva'
mk dl_specs '# HIMMEL-9419 — minerva spec + plan' "$PA" '> **Contract:** y' "$DL" '> **Writes:** specs/design/HIMMEL-9419-x.md specs/plans/HIMMEL-9419-x.md' '## Results (newest at the bottom)'
mk dl_build '# HIMMEL-9419 — the build' "$PA" '> **Contract:** y' '> **Writes:** scripts/handover/chief-kit/go.sh' '## Results (newest at the bottom)'
mk dl_core '# HIMMEL-9419 — marker on a core build' "$PA" '> **Contract:** y' "$DL" '> **Writes:** specs/design/HIMMEL-9419-x.md scripts/handover/chief-kit/go.sh' '## Results (newest at the bottom)'
mk dl_code '# HIMMEL-9419 — marker on a code write' "$PA" '> **Contract:** y' "$DL" '> **Writes:** specs/design/HIMMEL-9419-x.md setup.py' '## Results (newest at the bottom)'
mk dl_nomark '# HIMMEL-9419 — specs Writes, no marker' "$PA" '> **Contract:** y' '> **Writes:** specs/design/HIMMEL-9419-x.md specs/plans/HIMMEL-9419-x.md' '## Results (newest at the bottom)'
mk dl_abs '# HIMMEL-9419 — absolute bucket specs' "$PA" '> **Contract:** y' "$DL" "> **Writes:** $tmp/state/u/r/specs/design/HIMMEL-9419-x.md" '## Results (newest at the bottom)'
expect_rc "8q1 a minerva design leg writing only state-repo specs/ files launches on a core NO-SPEC key" 0 "$tmp/dl_specs.md"
err="$(bash "$LINT" "$tmp/dl_specs.md" 2>&1 >/dev/null)"
grep -Fq 'HIMMEL-9419 bypass=design' <<< "$err" && ok "8q1b the design leg is shown and logged as bypass=design" || bad "8q1b design-leg bypass line: $err"
expect_rc "8q2 a build brief on the same key is still refused NO-SPEC (control)" 3 "$tmp/dl_build.md"
expect_rc "8q3 the marker on a brief that also writes a core repo path is refused" 3 "$tmp/dl_core.md"
err="$(bash "$LINT" "$tmp/dl_code.md" 2>&1 >/dev/null)"; rc=$?
{ [ "$rc" -eq 3 ] && grep -Fq 'design leg' <<< "$err" && grep -Fq 'setup.py' <<< "$err"; } \
    && ok "8q4 the marker on a brief that writes any repo file is refused, naming the file" || bad "8q4 marker plus repo code (rc=$rc): $err"
expect_rc "8q5 specs/ Writes without the marker are no design leg: the ticket's own paths decide (core)" 3 "$tmp/dl_nomark.md"
HANDOVER_DIR="$tmp/state" expect_rc "8q6 the marker with an absolute specs/ path under the handover root launches" 0 "$tmp/dl_abs.md"
# each row isolates one clause of the state-repo specs/ test: a .md token that fails only that clause is refused by name
dl_refused() { # label doc token [--core-only]
    local err rc=0
    err="$(bash "$LINT" ${4:+"$4"} "$2" 2>&1 >/dev/null)" || rc=$?
    { [ "$rc" -eq 3 ] && grep -Fq 'design leg' <<< "$err" && grep -Fq -- "$3" <<< "$err"; } && ok "$1" || bad "$1 (rc=$rc): $err"
}
mk dl_repomd '# HIMMEL-9419 — marker on a repo .md' "$PA" '> **Contract:** y' "$DL" '> **Writes:** specs/design/HIMMEL-9419-x.md marketplace/plugins/himmel-bus/SKILL.md' '## Results (newest at the bottom)'
mk dl_dotdot '# HIMMEL-9419 — marker on a specs/ traversal' "$PA" '> **Contract:** y' "$DL" '> **Writes:** specs/../scripts/HIMMEL-9419-x.md' '## Results (newest at the bottom)'
mk dl_dot '# HIMMEL-9419 — marker on a specs/ dot segment' "$PA" '> **Contract:** y' "$DL" '> **Writes:** specs/./HIMMEL-9419-x.md' '## Results (newest at the bottom)'
mk dl_empty '# HIMMEL-9419 — marker on a specs/ empty segment' "$PA" '> **Contract:** y' "$DL" '> **Writes:** specs//HIMMEL-9419-x.md' '## Results (newest at the bottom)'
mk dl_absout '# HIMMEL-9419 — absolute bucket file outside specs/' "$PA" '> **Contract:** y' "$DL" "> **Writes:** $tmp/state/u/r/HIMMEL-9419-x.md" '## Results (newest at the bottom)'
dl_refused "8q7 the marker beside a repo .md file outside specs/ is refused, naming it" "$tmp/dl_repomd.md" 'marketplace/plugins/himmel-bus/SKILL.md'
# the full lint refuses a . or .. segment first; --core-only (a launch with --no-prior-art-check) reaches the core rule alone
dl_refused "8q8 --core-only: the marker on a specs/ path with a .. segment is refused" "$tmp/dl_dotdot.md" 'specs/../scripts/HIMMEL-9419-x.md' --core-only
dl_refused "8q9 --core-only: the marker on a specs/ path with a . segment is refused" "$tmp/dl_dot.md" 'specs/./HIMMEL-9419-x.md' --core-only
dl_refused "8q10 the marker on a specs/ path with an empty segment is refused" "$tmp/dl_empty.md" 'specs//HIMMEL-9419-x.md'
HANDOVER_DIR="$tmp/state" dl_refused "8q11 the marker on an absolute bucket .md outside specs/ is refused" "$tmp/dl_absout.md" "$tmp/state/u/r/HIMMEL-9419-x.md"
MSD="$tmp/state/specs/designs"; mkdir -p "$MSD" "$tmp/outside-l"; : > "$tmp/outside-l/real.json"
ln -s "$tmp/outside-l/real.json" "$MSD/HIMMEL-9415-sym.estimate.json"
MSX='## Results (newest at the bottom)'
mk l1_ok '# HIMMEL-9415 — a design leg naming its spec, estimate and page' "$PA" '> **Contract:** y' "> **Writes:** $MSD/HIMMEL-9415-x.md $MSD/HIMMEL-9415-x.estimate.json $MSD/HIMMEL-9415-x.html" "$MSX"
mk l1_tick '# HIMMEL-9415 — the same names in backticks' "$PA" '> **Contract:** y' "> **Writes:** \`$MSD/HIMMEL-9415-x.md\` \`$MSD/HIMMEL-9415-x.estimate.json\` \`$MSD/HIMMEL-9415-x.html\`" "$MSX"
mk l1_data '# HIMMEL-9415 — a .json that is no sibling of the spec' "$PA" '> **Contract:** y' "> **Writes:** $MSD/HIMMEL-9415-x.md $MSD/HIMMEL-9415-data.json" "$MSX"
mk l1_sym '# HIMMEL-9415 — an estimate that is a symlink out of the root' "$PA" '> **Contract:** y' "> **Writes:** $MSD/HIMMEL-9415-sym.md $MSD/HIMMEL-9415-sym.estimate.json" "$MSX"
mk l1_out '# HIMMEL-9415 — a spec and estimate outside the root' "$PA" '> **Contract:** y' "> **Writes:** $tmp/outside-l/specs/designs/HIMMEL-9415-x.md $tmp/outside-l/specs/designs/HIMMEL-9415-x.estimate.json" "$MSX"
HANDOVER_DIR="$tmp/state" expect_rc "L1 a core-labelled design leg naming its spec, estimate and page passes" 0 "$tmp/l1_ok.md"
HANDOVER_DIR="$tmp/state" expect_rc "L1 the same names in backticks pass" 0 "$tmp/l1_tick.md"
HANDOVER_DIR="$tmp/state" expect_rc "L1 control: a .json that is no sibling of the spec is refused" 3 "$tmp/l1_data.md"
HANDOVER_DIR="$tmp/state" expect_rc "L1 control: an estimate that is a symlink out of the root is refused (rc 1: the Writes validation)" 1 "$tmp/l1_sym.md"
HANDOVER_DIR="$tmp/state" expect_rc "L1 control: a spec and estimate outside the root are refused (rc 1: the Writes validation)" 1 "$tmp/l1_out.md"
mk l2_ok '# HIMMEL-9415 — a minerva design leg naming its spec, estimate and page' "$PA" '> **Contract:** y' "$DL" "> **Writes:** $MSD/HIMMEL-9415-x.md $MSD/HIMMEL-9415-x.estimate.json $MSD/HIMMEL-9415-x.html" "$MSX"
mk l2_data '# HIMMEL-9415 — the marker beside a .json that is no sibling' "$PA" '> **Contract:** y' "$DL" "> **Writes:** $MSD/HIMMEL-9415-x.md $MSD/HIMMEL-9415-data.json" "$MSX"
HANDOVER_DIR="$tmp/state" expect_rc "L2 the marker brief naming its spec, estimate and page passes" 0 "$tmp/l2_ok.md"
HANDOVER_DIR="$tmp/state" dl_refused "L2 control: the marker beside a .json that is no sibling is refused, naming it" "$tmp/l2_data.md" "$MSD/HIMMEL-9415-data.json"
# a relative token is a path only when it reads as a repo file: n/a and and/or name nothing
mk na '# HIMMEL-9416 — core by its own body' "$PA" '> **Contract:** y' '> **Writes:** n/a' '## Results (newest at the bottom)'
mk andor '# HIMMEL-9416 — core by its own body' "$PA" '> **Contract:** y' '> **Writes:** and/or' '## Results (newest at the bottom)'
expect_rc "8o1 'Writes: n/a' falls back to the ticket's paths (core)" 3 "$tmp/na.md"
expect_rc "8o2 'Writes: and/or' falls back to the ticket's paths (core)" 3 "$tmp/andor.md"
# a BYPASS that cannot be recorded is a refusal, and the launcher shows the bypass it passes
mkdir -p "$tmp/unwritable"
mk unwritable '# HIMMEL-9414 — a bug fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
cp "$tmp/unwritable.md" "$tmp/unwritable/unwritable.md"; mkdir -p "$tmp/unwritable/core-gate.jsonl"
expect_rc "8p1 a bypass row that cannot be written is a refusal (rc 3)" 3 "$tmp/unwritable/unwritable.md"
rc=0; out="$(run_worker "$tmp/unwritable/unwritable.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -Fq 'not written' <<< "$out"; } && ok "8p2 the launcher refuses a bypass it cannot record" || bad "8p2 launcher unwritable log (rc=$rc): $out"
mk byp_l '# HIMMEL-9414 — a bug fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
rc=0; out="$(run_worker "$tmp/byp_l.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -eq 0 ] && grep -Fq 'bypass=bug' <<< "$out"; } && ok "8p3 the launcher shows the bypass= line at rc 0" || bad "8p3 launcher bypass echo (rc=$rc): $out"
# a BYPASS is printed and logged beside the brief, once
mk byp '# HIMMEL-9414 — a bug fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
rm -f "$tmp/core-gate.jsonl"
err="$(bash "$LINT" "$tmp/byp.md" 2>&1 >/dev/null)"; bash "$LINT" "$tmp/byp.md" >/dev/null 2>&1
{ grep -Fq 'bypass=bug' <<< "$err" && [ "$(grep -c '"outcome": "bypass"' "$tmp/core-gate.jsonl")" -eq 1 ] && grep -Fq '"key": "HIMMEL-9414"' "$tmp/core-gate.jsonl"; } \
    && ok "8h13 a BYPASS prints bypass=<class> and logs one core-gate.jsonl row" || bad "8h13 bypass log: $err"
# the launcher: --no-prior-art-check skips only the prior-art check; the core refusal stands and does not suggest the flag
rc=0; out="$(run_worker "$tmp/core_none.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -Fq 'core brief HIMMEL-9411 is core' <<< "$out" && ! grep -Fq 'no-prior-art-check' <<< "$out"; } \
    && ok "8i the launcher refuses a core brief without suggesting --no-prior-art-check" || bad "8i launcher core refusal (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/core_none.md" --profile worker-impl --no-prior-art-check)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -Fq 'core brief HIMMEL-9411 is core' <<< "$out" && ! grep -Fq 'no-prior-art-check' <<< "$out"; } \
    && ok "8i2 --no-prior-art-check does not skip the core gate" || bad "8i2 --no-prior-art-check skipped the core gate (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/core_signed.md" --profile worker-impl --no-prior-art-check)" || rc=$?
[ "$rc" -eq 0 ] && ok "8i3 --no-prior-art-check still launches a signed core brief" || bad "8i3 signed core brief with the flag (rc=$rc): $out"
rc=0; bash "$LINT" --judge "$tmp/core_none.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] && ok "8i6 brief-lint --judge skips the core rule" || bad "8i6 --judge on a core brief (rc=$rc)"
rc=0; out="$(run_worker "$tmp/core_none.md" --judge)" || rc=$?
{ [ "$rc" -eq 0 ] && ! grep -Fq 'is core' <<< "$out"; } \
    && ok "8i7 the launcher's --judge launches a judge brief naming a core key" || bad "8i7 launcher --judge on a core key (rc=$rc): $out"
mk core_emptywrites '# HIMMEL-9417 — names no path' "$PA" '> **Contract:** y' '> **Writes:**' '## Results (newest at the bottom)'
rc=0; out="$(run_worker "$tmp/core_emptywrites.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -Fq 'Writes' <<< "$out" && ! grep -Fq 'no-prior-art-check' <<< "$out"; } \
    && ok "8i4 an empty Writes line refusal does not offer --no-prior-art-check" || bad "8i4 empty Writes hint (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/core_emptywrites.md" --profile worker-impl --no-prior-art-check)" || rc=$?
[ "$rc" -eq 0 ] && ok "8i5 --no-prior-art-check launches a keyed brief whose ticket names no core path" || bad "8i5 empty Writes with the flag (rc=$rc): $out"
export BRIEF_LINT_JIRA_CLI="$tmp/no-dist/index.js"
expect_rc "8j an absent dist/ is CORE-CHECK-FAILED, not a pass" 3 "$tmp/core_none.md"
err="$(bash "$LINT" "$tmp/core_none.md" 2>&1 >/dev/null)"
grep -Fq 'CORE-CHECK-FAILED: build the jira CLI (npm --prefix' <<< "$err" \
    && ok "8j2 the refusal names the build command" || bad "8j2 refusal text: $err"
printf '// valid JavaScript that exits 0 and prints no verdict line\n' > "$tmp/junk.js"
BRIEF_LINT_JIRA_CLI="$tmp/junk.js" expect_rc "8k a core-check that prints no verdict line is CORE-CHECK-FAILED" 3 "$tmp/core_none.md"
printf "const a = process.argv.slice(2);\nif (a[1] === 'core-check') console.log('CORE ' + a[a.indexOf('--key') + 1] + ' x'); else console.log('junk');\n" > "$tmp/junk-spec.js"
BRIEF_LINT_JIRA_CLI="$tmp/junk-spec.js" expect_rc "8k2 a spec-check that prints no verdict line is CORE-CHECK-FAILED" 3 "$tmp/core_none.md"
mk bnsp '# HIMMEL-9640 — a core fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
NEEDS="$tmp/cg-needs"; mkdir -p "$NEEDS"; touch "$NEEDS/HIMMEL-9640"
export BRIEF_LINT_TEST_NEEDS="$NEEDS" BRIEF_LINT_TEST_GOLDEN="$HERE/../../jira/src/release/fixtures/bypass-needs-spec.line"
rc=0; err="$(BRIEF_LINT_JIRA_CLI="$tmp/cg-stub/index.js" bash "$LINT" "$tmp/bnsp.md" 2>&1 >/dev/null)" || rc=$?
{ [ "$rc" -eq 3 ] && grep -Fq 'no spec-review record' <<< "$err"; } && ok "8s1 a BYPASS-NEEDS-SPEC key refuses with the missing record" || bad "8s1 BYPASS-NEEDS-SPEC (rc=$rc want 3): $err"
grep -Fq 'waives the signature, never the spec' <<< "$err" && ok "8s1b the refusal says the bypass waives the signature, never the spec" || bad "8s1b refusal text: $err"
rc=0; err2="$(BRIEF_LINT_JIRA_CLI="$tmp/cg-stub/index.js" bash "$LINT" --core-only "$tmp/bnsp.md" 2>&1 >/dev/null)" || rc=$?
{ [ "$rc" -eq 3 ] && grep -Fq 'no spec-review record' <<< "$err2"; } && ok "8s2 --core-only refuses a BYPASS-NEEDS-SPEC key the same way" || bad "8s2 --core-only BYPASS-NEEDS-SPEC (rc=$rc want 3): $err2"
export BRIEF_LINT_TEST_SPECS="$tmp/specs-9640"; mkdir -p "$BRIEF_LINT_TEST_SPECS"
for f in HIMMEL-9640-spec.md HIMMEL-9640-plan.md HIMMEL-9640-critic-spec-r1.md; do printf '# fixture\n' > "$BRIEF_LINT_TEST_SPECS/$f"; done
rc_with=0; err_with="$(BRIEF_LINT_JIRA_CLI="$tmp/cg-stub/index.js" bash "$LINT" "$tmp/bnsp.md" 2>&1 >/dev/null)" || rc_with=$?
rm -f "$BRIEF_LINT_TEST_SPECS/"*
rc_without=0; err_without="$(BRIEF_LINT_JIRA_CLI="$tmp/cg-stub/index.js" bash "$LINT" "$tmp/bnsp.md" 2>&1 >/dev/null)" || rc_without=$?
{ [ "$rc_with" -eq "$rc_without" ] && [ "$err_with" = "$err_without" ] && [ "$rc_with" -eq 3 ]; } && ok "8s3 brief-lint answers the same with the fixture specs removed" || bad "8s3 specs changed the answer: rc $rc_with vs $rc_without: [$err_with] vs [$err_without]"
RL="$tmp/rl"; mkdir -p "$RL/ghbin"
rl_kit() {
    mkdir -p "$1/scripts/handover" || return 1
    cp -r "$HERE" "$1/scripts/handover/chief-kit" && cp -r "$HERE/../../lib" "$1/scripts/lib" || return 1
    git init -q "$1" && git -C "$1" remote add origin "${2:-git@github.com:o/r.git}"
}
RL_KIT="$RL/kit"; rl_kit "$RL_KIT" || exit 1
RL_GH="$RL/gh-stub"
cat > "$RL_GH" <<'STUBEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG.argv"
printf '%s\n' "$$" >> "$STUB_LOG.pid"
[ "${STUB_MODE:-ok}" != sleep ] || { sleep 30 & wait; }
printf '%s' "$STUB_JSON"
[ "${STUB_MODE:-ok}" != fail ] || exit 1
exit 0
STUBEOF
chmod +x "$RL_GH"; cp "$RL_GH" "$RL/ghbin/gh"
RL_OPEN='[{"number":5901,"title":"fix: [HIMMEL-9640] x","state":"OPEN"}]'
RL_WRAP=(); RL_SEAM=1
rl_doc() {
    mkdir -p "$(dirname "$1")"
    { printf '%s\n' '---' 'description: Check the lint on a test brief' "resume_cwd: $CW_HIM" '---' "# ${4:-HIMMEL-9640}${3:+ + $3} — a core fix" "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
      if [ "$2" = 1 ]; then printf '%s\n' '- 10:00 LIVE — started'; fi; } > "$1"
}
rl_run() {
    local kit="$1" log="$2" doc="$3" seam=(BRIEF_LINT_GH="$RL_GH"); shift 3
    [ "$RL_SEAM" -eq 1 ] || seam=(PATH="$RL/ghbin:$PATH")
    rl_rc=0
    rl_err="$("${RL_WRAP[@]+"${RL_WRAP[@]}"}" env -u BRIEF_LINT_GH BRIEF_LINT_JIRA_CLI="$tmp/cg-stub/index.js" "${seam[@]}" STUB_LOG="$log" STUB_MODE="${STUB_MODE:-ok}" STUB_JSON="${STUB_JSON-$RL_OPEN}" \
        bash "$kit/scripts/handover/chief-kit/brief-lint.sh" "$@" "$doc" 2>&1 >/dev/null)" || rl_rc=$?
}
rl_calls() { local n=0; [ ! -f "$1.argv" ] || n="$(wc -l < "$1.argv" | tr -d ' ')"; printf '%s' "$n"; }
rl_rows() { local n; n="$(grep -c '"outcome": "relaunch-exempt"' "$1/core-gate.jsonl" 2>/dev/null)"; printf '%s' "${n:-0}"; }
rl_check() {
    local label="$1" want="$2" calls="$3" log="$4" s good=1; shift 4
    [ "$rl_rc" -eq "$want" ] || good=0
    [ "$(rl_calls "$log")" -eq "$calls" ] || good=0
    for s in "$@"; do
        case "$s" in
            '!'*) ! grep -Fq -- "${s#!}" <<< "$rl_err" || good=0 ;;
            *) grep -Fq -- "$s" <<< "$rl_err" || good=0 ;;
        esac
    done
    if [ "$good" -eq 1 ]; then ok "$label"; else bad "$label (rc=$rl_rc want $want, calls=$(rl_calls "$log") want $calls): $rl_err"; fi
}
rl_argv() {
    if grep -Fq -- "$3" "$2.argv" 2>/dev/null; then ok "$1"; else bad "$1: stub argv lacks '$3': $(cat "$2.argv" 2>/dev/null)"; fi
}
rl_group_gone() {
    local pid n=0; pid="$(head -n 1 "$1.pid" 2>/dev/null)"
    [ -n "$pid" ] || return 1
    while kill -0 -- "-$pid" 2>/dev/null; do n=$((n + 1)); [ "$n" -le 20 ] || return 1; sleep 0.1; done
    return 0
}
rl_doc "$RL/r1/HIMMEL-9640-N1-x-2026-11-26.md" 1; L1="$RL/r1/log"
rl_run "$RL_KIT" "$L1" "$RL/r1/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "R1 a ran doc with an open PR naming its BYPASS-NEEDS-SPEC key is exempt (rc 0, bypass= and relaunch-exempt shown)" 0 1 "$L1" 'bypass=' 'relaunch-exempt'
{ [ "$(rl_rows "$RL/r1")" -eq 1 ] && grep -Fq '"prs": [5901]' "$RL/r1/core-gate.jsonl"; } && ok "R1 one relaunch-exempt row with prs [5901]" || bad "R1 jsonl: $(cat "$RL/r1/core-gate.jsonl" 2>/dev/null)"
rl_argv "R1 the read asks for open PRs" "$L1" '--state open'
rl_argv "R1 the read is pinned to the origin's repository" "$L1" '-R o/r'
git -C "$RL_KIT" remote set-url origin https://github.com/o/r || exit 1
rl_doc "$RL/r1h/HIMMEL-9640-N1-x-2026-11-26.md" 1; L1H="$RL/r1h/log"
rl_run "$RL_KIT" "$L1H" "$RL/r1h/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "R1 an https origin is exempt too" 0 1 "$L1H" 'bypass=' 'relaunch-exempt'
rl_argv "R1 the https origin gives -R o/r" "$L1H" '-R o/r'
git -C "$RL_KIT" remote set-url origin git@github.com:o/r.git || exit 1
rl_run "$RL_KIT" "$L1" "$RL/r1/HIMMEL-9640-N1-x-2026-11-26.md"
[ "$rl_rc" -eq 0 ] && [ "$(rl_rows "$RL/r1")" -eq 1 ] && ok "R2 a second relaunch leaves one relaunch-exempt row" || bad "R2 rc=$rl_rc rows=$(rl_rows "$RL/r1")"
rl_doc "$RL/r3/HIMMEL-9640-N1-x-2026-11-26.md" 1; L3="$RL/r3/log"
rl_run "$RL_KIT" "$L3" "$RL/r3/HIMMEL-9640-N1-x-2026-11-26.md" --core-only
rl_check "R3 --core-only exempts the same relaunch" 0 1 "$L3" 'relaunch-exempt'
rl_doc "$RL/r4/HIMMEL-9640-N1-x-2026-11-26.md" 1
printf '%s\n' '# a sidecar' '- not a worker doc' > "$RL/r4/HIMMEL-9640-N1-x-2026-11-26-PR-BODY.md"
rl_doc "$RL/r4/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0; L4="$RL/r4/log"
rl_run "$RL_KIT" "$L4" "$RL/r4/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "R4 a fresh RESUME doc whose one predecessor has run is exempt" 0 1 "$L4" 'relaunch-exempt'
rl_doc "$RL/r4a/HIMMEL-9640-N1a-x-2026-11-26.md" 1
rl_doc "$RL/r4a/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0; L4A="$RL/r4a/log"
rl_run "$RL_KIT" "$L4A" "$RL/r4a/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "R4a a b-token RESUME doc counts an a-token predecessor" 0 1 "$L4A" 'relaunch-exempt'
rl_doc "$RL/n1/HIMMEL-9640-N1-x-2026-11-26.md" 0; LN1="$RL/n1/log"
rl_run "$RL_KIT" "$LN1" "$RL/n1/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N1 a fresh brief for the same key is still refused, no gh read" 3 0 "$LN1" 'no spec-review record'
rl_doc "$RL/n1b/HIMMEL-9640-N1-x-2026-11-26.md" 0
rl_doc "$RL/n1b/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0; LN1B="$RL/n1b/log"
rl_run "$RL_KIT" "$LN1B" "$RL/n1b/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "N1b a RESUME doc whose predecessor has not run is refused, no gh read" 3 0 "$LN1B" 'no spec-review record'
rl_doc "$RL/n1c/HIMMEL-9640-N1-x-2026-11-26.md" 1
rl_doc "$RL/n1c/HIMMEL-9640-N1a-x-2026-11-26.md" 1
rl_doc "$RL/n1c/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0; LN1C="$RL/n1c/log"
rl_run "$RL_KIT" "$LN1C" "$RL/n1c/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "N1c a RESUME doc with two ran predecessors is refused, no gh read" 3 0 "$LN1C" 'no spec-review record'
rl_doc "$RL/n1d/HIMMEL-9640-N1-x-2026-11-26.md" 1
rl_doc "$RL/n1d/HIMMEL-9640-N1c-x-2026-11-26-RESUME.md" 0; LN1D="$RL/n1d/log"
rl_run "$RL_KIT" "$LN1D" "$RL/n1d/HIMMEL-9640-N1c-x-2026-11-26-RESUME.md"
rl_check "N1d a RESUME doc that skipped a letter is refused, no gh read" 3 0 "$LN1D" 'no spec-review record'
rl_doc "$RL/n1e/HIMMEL-9640-N2-x-N1-y-2026-11-26.md" 1
rl_doc "$RL/n1e/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0; LN1E="$RL/n1e/log"
rl_run "$RL_KIT" "$LN1E" "$RL/n1e/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "N1e a doc of another worker that only carries the predecessor token in its slug is no predecessor, no gh read" 3 0 "$LN1E" 'no spec-review record'
rl_doc "$RL/n1f/HIMMEL-9640-N1-x-2026-11-26.md" 1
rl_doc "$RL/n1f/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0 HIMMEL-9411; LN1F="$RL/n1f/log"
rl_run "$RL_KIT" "$LN1F" "$RL/n1f/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "N1f a RESUME doc naming a key its predecessor does not name is refused, no gh read" 3 0 "$LN1F" 'no spec-review record'
rl_doc "$RL/n1g/HIMMEL-9640-N1-x-2026-11-26.md" 1 HIMMEL-94110
rl_doc "$RL/n1g/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0 HIMMEL-9411; LN1G="$RL/n1g/log"
rl_run "$RL_KIT" "$LN1G" "$RL/n1g/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "N1g a predecessor naming only a longer key (a key it merely contains) does not cover the RESUME doc's key, no gh read" 3 0 "$LN1G" 'no spec-review record'
rl_doc "$RL/n1h/HIMMEL-9640-N1-x-2026-11-26.md" 1 '' HIMMEL-9640suffix || exit 1
rl_doc "$RL/n1h/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0 || exit 1; LN1H="$RL/n1h/log"
rl_run "$RL_KIT" "$LN1H" "$RL/n1h/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "N1h a predecessor naming the key only as a prefix of a longer word does not cover the RESUME doc's key, no gh read" 3 0 "$LN1H" 'no spec-review record'
rl_doc "$RL/n1i/HIMMEL-9640-N1-x-2026-11-26.md" 1 '' HIMMEL-9640é || exit 1
rl_doc "$RL/n1i/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0 || exit 1; LN1I="$RL/n1i/log"
LC_ALL=C rl_run "$RL_KIT" "$LN1I" "$RL/n1i/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "N1i a predecessor naming the key followed by a non-ASCII letter is refused under the C locale too, no gh read" 3 0 "$LN1I" 'no spec-review record'
rl_doc "$RL/r4b/HIMMEL-9640-N1-x-2026-11-26.md" 1 '' HIMMEL-9640—fix || exit 1
rl_doc "$RL/r4b/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0 || exit 1; L4B="$RL/r4b/log"
LC_ALL=C rl_run "$RL_KIT" "$L4B" "$RL/r4b/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "R4b a predecessor naming the key directly before an em dash covers the RESUME doc's key" 0 1 "$L4B" 'relaunch-exempt'
rl_doc "$RL/r4c/HIMMEL-9640-N1-x-2026-11-26.md" 1 '' 'Follow-up—HIMMEL-9640' || exit 1
rl_doc "$RL/r4c/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0 || exit 1; L4C="$RL/r4c/log"
LC_ALL=C rl_run "$RL_KIT" "$L4C" "$RL/r4c/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"
rl_check "R4c a predecessor naming the key directly after an em dash covers the RESUME doc's key" 0 1 "$L4C" 'relaunch-exempt'
rl_doc "$RL/n2/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN2="$RL/n2/log"
STUB_JSON='[]' rl_run "$RL_KIT" "$LN2" "$RL/n2/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N2 no open PR is refused with today's text and no read-failed clause" 3 1 "$LN2" 'no spec-review record' '!open-PR read failed'
rl_argv "N2 the read was pinned to o/r" "$LN2" '-R o/r'
for n3 in 96401 X9640 lower suffix; do
    case "$n3" in 96401) t='fix: [HIMMEL-96401] x' ;; X9640) t='fix: [XHIMMEL-9640] x' ;; lower) t='fix: [xHIMMEL-9640] x' ;; *) t='fix: [HIMMEL-9640suffix] x' ;; esac
    rl_doc "$RL/n3-$n3/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN3="$RL/n3-$n3/log"
    STUB_JSON="[{\"number\":5902,\"title\":\"$t\",\"state\":\"OPEN\"}]" rl_run "$RL_KIT" "$LN3" "$RL/n3-$n3/HIMMEL-9640-N1-x-2026-11-26.md"
    rl_check "N3 a PR titled '$t' does not name the key (refused)" 3 1 "$LN3" 'no spec-review record'
    rl_argv "N3 the read was pinned to o/r ($n3)" "$LN3" '-R o/r'
done
rl_doc "$RL/n6/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN6="$RL/n6/log"
STUB_JSON='[{"number":5901,"title":"fix: [HIMMEL-9640] x","state":"MERGED"}]' rl_run "$RL_KIT" "$LN6" "$RL/n6/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N6 a MERGED PR does not exempt" 3 1 "$LN6" 'no spec-review record'
rl_argv "N6 the read was pinned to o/r" "$LN6" '-R o/r'
n4i=0
for n4 in 'fail|exit 1|[{"number":5901,"title":"fix: [HIMMEL-9640] x","state":"OPEN"}]' 'ok|unparseable reply|not json' 'ok|unparseable reply|{}' 'ok|unparseable reply|[{"number":"5901","title":"fix: [HIMMEL-9640] x","state":"OPEN"}]' 'sleep|timed out after 1 s|[{"number":5901,"title":"fix: [HIMMEL-9640] x","state":"OPEN"}]'; do
    n4i=$((n4i + 1)); n4mode="${n4%%|*}"; n4rest="${n4#*|}"; n4why="${n4rest%%|*}"; n4json="${n4rest#*|}"
    rl_doc "$RL/n4-$n4i/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN4="$RL/n4-$n4i/log"
    STUB_MODE="$n4mode" STUB_JSON="$n4json" BRIEF_LINT_GH_TIMEOUT=1 rl_run "$RL_KIT" "$LN4" "$RL/n4-$n4i/HIMMEL-9640-N1-x-2026-11-26.md"
    rl_check "N4.$n4i a failed read ($n4why) refuses with the read-failed clause" 3 1 "$LN4" 'open-PR read failed' 'confirming by hand' "$n4why" '!relaunch-exempt'
    rl_argv "N4.$n4i the read was pinned to o/r" "$LN4" '-R o/r'
    if [ "$n4mode" = sleep ]; then rl_group_gone "$LN4" && ok "N4.$n4i no process of the timed-out read's group is left" || bad "N4.$n4i the timed-out read's group is alive"; fi
done
. "$HERE/../../lib/qmd-bounded.sh"
rl_doc "$RL/n4-6/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md" 0; rl_doc "$RL/n4-6/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN46="$RL/n4-6/log"
RL_WRAP=(qmd_bounded 2); QMD_KILL_GRACE_SECS=1 STUB_MODE=sleep BRIEF_LINT_GH_TIMEOUT=30 rl_run "$RL_KIT" "$LN46" "$RL/n4-6/HIMMEL-9640-N1b-x-2026-11-26-RESUME.md"; RL_WRAP=()
rl_check "N4.6 a TERM from the bounded hand-off call: qmd_bounded gives 124, the read had started, nothing exempted" 124 1 "$LN46" '!relaunch-exempt'
[ "$(rl_rows "$RL/n4-6")" -eq 0 ] && ok "N4.6 no relaunch-exempt row" || bad "N4.6 a row was written"
rl_group_gone "$LN46" && ok "N4.6 no process of the killed read's group is left" || bad "N4.6 the read's group outlived brief-lint"
git -C "$RL_KIT" remote set-url origin https://example.com/x || exit 1
rl_doc "$RL/n5/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN5="$RL/n5/log"
rl_run "$RL_KIT" "$LN5" "$RL/n5/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N5 an origin that is not a GitHub remote refuses with no read" 3 0 "$LN5" 'origin not a GitHub remote' 'confirming by hand'
git -C "$RL_KIT" remote set-url origin https://user:s3cretvalue@example.com/x || exit 1
rl_doc "$RL/n11/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN11="$RL/n11/log"
rl_run "$RL_KIT" "$LN11" "$RL/n11/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N11 a refused origin is printed without its credentials" 3 0 "$LN11" 'origin not a GitHub remote' '!s3cretvalue'
git -C "$RL_KIT" remote set-url origin https://example.com/tok3npath/x?t=q || exit 1
rl_doc "$RL/n11b/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN11B="$RL/n11b/log"
rl_run "$RL_KIT" "$LN11B" "$RL/n11b/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N11b a refused origin is printed without its path or query" 3 0 "$LN11B" 'origin not a GitHub remote' '!tok3npath' '!t=q'
git -C "$RL_KIT" remote set-url origin https://t0kenvalue@/repo || exit 1
rl_doc "$RL/n11c/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN11C="$RL/n11c/log"
rl_run "$RL_KIT" "$LN11C" "$RL/n11c/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N11c a malformed origin with userinfo and no host is printed without the userinfo" 3 0 "$LN11C" 'origin not a GitHub remote' '!t0kenvalue'
git -C "$RL_KIT" remote set-url origin https://t0kuser:t0kpass@/repo || exit 1
rl_doc "$RL/n11d/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN11D="$RL/n11d/log"
rl_run "$RL_KIT" "$LN11D" "$RL/n11d/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N11d a malformed origin with a user and a password and no host is printed without either" 3 0 "$LN11D" 'origin not a GitHub remote' '!t0kuser' '!t0kpass'
git -C "$RL_KIT" remote set-url origin 'https://T0KENX:p4ssx#frag@example.com/repo' || exit 1
rl_doc "$RL/n11e/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN11E="$RL/n11e/log"
rl_run "$RL_KIT" "$LN11E" "$RL/n11e/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N11e a userinfo holding a fragment mark is printed without the userinfo" 3 0 "$LN11E" 'origin not a GitHub remote' '!T0KENX' '!p4ssx'
git -C "$RL_KIT" remote set-url origin 'https://T0KENZ:pa/ss@example.com/repo' || exit 1
rl_doc "$RL/n11f/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN11F="$RL/n11f/log"
rl_run "$RL_KIT" "$LN11F" "$RL/n11f/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N11f a userinfo holding a slash is printed without the userinfo" 3 0 "$LN11F" 'origin not a GitHub remote' '!T0KENZ'
git -C "$RL_KIT" remote set-url origin 'https://T0KENQ:p4sswd#/repo' || exit 1
rl_doc "$RL/n11g/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN11G="$RL/n11g/log"
rl_run "$RL_KIT" "$LN11G" "$RL/n11g/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N11g a credential pair with no at sign is printed without its first half" 3 0 "$LN11G" 'origin not a GitHub remote' '!T0KENQ'
git -C "$RL_KIT" remote set-url origin 'https://example.com:8080/x' || exit 1
rl_doc "$RL/n11h/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN11H="$RL/n11h/log"
rl_run "$RL_KIT" "$LN11H" "$RL/n11h/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N11h a plain host and port is still named in the refusal" 3 0 "$LN11H" 'origin not a GitHub remote (example.com)'
git -C "$RL_KIT" remote set-url origin 'https://T0KENR:123/partgit@example.com/repo' || exit 1
rl_doc "$RL/n11i/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN11I="$RL/n11i/log"
rl_run "$RL_KIT" "$LN11I" "$RL/n11i/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N11i a git at sign inside the path does not stand in for the user of the URL" 3 0 "$LN11I" 'origin not a GitHub remote' '!T0KENR'
git -C "$RL_KIT" remote set-url origin 'ssh://git@host.example/o/r' || exit 1
rl_doc "$RL/n11j/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN11J="$RL/n11j/log"
rl_run "$RL_KIT" "$LN11J" "$RL/n11j/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N11j the git user form still names its host" 3 0 "$LN11J" 'origin not a GitHub remote (host.example)'
git -C "$RL_KIT" remote set-url origin git@github.com:o/r.git || exit 1
mk_raw n7 '---' 'description: Check the lint on a test brief' "resume_cwd: $CW_HIM" '---' '# HIMMEL-9411 — a core fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)' '- 10:00 LIVE — started'
mkdir -p "$RL/n7"; cp "$tmp/n7.md" "$RL/n7/HIMMEL-9411-N1-x-2026-11-26.md"; LN7="$RL/n7/log"
rl_run "$RL_KIT" "$LN7" "$RL/n7/HIMMEL-9411-N1-x-2026-11-26.md"
rl_check "N7 a CORE key with no spec is refused and never reads gh" 3 0 "$LN7" 'core brief HIMMEL-9411 is core'
rl_doc "$RL/n8/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN8="$RL/n8/log"; mkdir -p "$RL/n8/core-gate.jsonl"
rl_run "$RL_KIT" "$LN8" "$RL/n8/HIMMEL-9640-N1-x-2026-11-26.md"
rl_check "N8 a relaunch exemption that cannot be recorded is refused" 3 1 "$LN8" 'was not recorded' '!relaunch-exempt from'
for n9 in rm dir; do
    rl_kit "$RL/kit-n9$n9" || exit 1
    case "$n9" in rm) rm -f "$RL/kit-n9$n9/scripts/lib/gh-read.sh" ;; *) rm -f "$RL/kit-n9$n9/scripts/lib/gh-read.sh"; mkdir "$RL/kit-n9$n9/scripts/lib/gh-read.sh" ;; esac
    rl_doc "$RL/n9$n9/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN9="$RL/n9$n9/log"
    RL_SEAM=0 rl_run "$RL/kit-n9$n9" "$LN9" "$RL/n9$n9/HIMMEL-9640-N1-x-2026-11-26.md"
    rl_check "N9 gh-read.sh $n9: refused, read-failed clause, no gh call" 3 0 "$LN9" 'open-PR read failed (gh-read.sh missing or unreadable' 'confirming by hand' '!relaunch-exempt'
done
[ -f "$HERE/../../lib/gh-read.sh" ] && [ ! -d "$HERE/../../lib/gh-read.sh" ] && ok "N9 control: the checkout's own gh-read.sh is untouched" || bad "N9 control: the checkout's gh-read.sh changed"
git init -q "$RL/evil" && git -C "$RL/evil" remote add origin https://github.com/evil/x
rl_doc "$RL/n10/HIMMEL-9640-N1-x-2026-11-26.md" 1; LN10="$RL/n10/log"
GIT_DIR="$RL/evil/.git" rl_run "$RL_KIT" "$LN10" "$RL/n10/HIMMEL-9640-N1-x-2026-11-26.md"
rl_argv "N10 a poisoned GIT_DIR still reads o/r" "$LN10" '-R o/r'
! grep -Fq 'evil' "$LN10.argv" 2>/dev/null && ok "N10 the read never names the poisoned origin" || bad "N10 the poisoned origin reached the read"
LZ="$RL/z-log"
rl_run "$RL_KIT" "$LZ" "$tmp/bug_ran.md"
rl_check "Z a ran doc whose key is a plain BYPASS reads no gh" 0 0 "$LZ" '!relaunch-exempt'
rl_doc "$RL/l/HIMMEL-9640-N1-x-2026-11-26.md" 1; LL="$RL/l/log"
rc=0; out="$(BRIEF_LINT_GH="$RL_GH" STUB_LOG="$LL" STUB_MODE=ok STUB_JSON="$RL_OPEN" BRIEF_LINT_JIRA_CLI="$tmp/cg-stub/index.js" HEADED_ARM_WORKER_PREFLIGHT="$tmp/preflight.sh" WORKER_SESSION_REPO="$tmp" \
    bash "$RL_KIT/scripts/handover/chief-kit/headed-arm-worker.sh" --dry-run --profile worker-impl "HIMMEL-9999-x" "$RL/l/HIMMEL-9640-N1-x-2026-11-26.md" "$tmp/signal" 9999999999 "$tmp/log" claude-sonnet-5-5 2>&1)" || rc=$?
{ grep -Fq 'bypass=' <<< "$out" && grep -Fq 'relaunch-exempt' <<< "$out"; } && ok "L the launcher shows the relaunch-exempt line" || bad "L launcher output (rc=$rc): $out"
rm -f "$NEEDS/HIMMEL-9640"; unset BRIEF_LINT_TEST_NEEDS BRIEF_LINT_TEST_GOLDEN BRIEF_LINT_TEST_SPECS
SPECLINE="$tmp/cg-specline"; mkdir -p "$SPECLINE"
cg_ticket HIMMEL-9477 Task Medium
mk sl_core '# HIMMEL-9477 — a core fix' "$PA" '> **Contract:** y' "$CORE_W" '## Results (newest at the bottom)'
SL_CORE='core brief HIMMEL-9477 is core (scripts/handover/chief-kit/next-dispatchable.sh)'
sl_run() {
    printf '%s\n' "$1" > "$SPECLINE/HIMMEL-9477"
    sl_rc=0; sl_err="$(BRIEF_LINT_JIRA_CLI="$tmp/cg-stub/index.js" BRIEF_LINT_TEST_SPECLINE="$SPECLINE" bash "$LINT" "$tmp/sl_core.md" 2>&1 >/dev/null)" || sl_rc=$?
}
sl_run 'SPEC-NEEDS-OPERATOR HIMMEL-9477 /state/specs/HIMMEL-9477-spec.md C-R1-9477 O-M1-9477'
{ [ "$sl_rc" -eq 3 ] && grep -Fq "$SL_CORE and needs the operator's own signature (O-M1-9477): the chief's signature C-R1-9477 does not count; see jira release signer-check HIMMEL-9477, then the operator signs it (jira release operator spec <release> ... --signer operator --supersedes C-R1-9477)" <<< "$sl_err"; } \
    && ok "8t1 SPEC-NEEDS-OPERATOR refuses the core brief, exit 3, naming the governing record" || bad "8t1 SPEC-NEEDS-OPERATOR (rc=$sl_rc want 3): $sl_err"
sl_run 'SPEC-SIGNER-UNKNOWN HIMMEL-9477 C-R1-9477 release v1.1.3 chain unreadable'
{ [ "$sl_rc" -eq 3 ] && grep -Fq "$SL_CORE and its chief signature C-R1-9477 cannot be checked: signer records unreadable: release v1.1.3 chain unreadable; repair the release named, then re-run" <<< "$sl_err" \
    && ! grep -Fqi 'minerva' <<< "$sl_err"; } \
    && ok "8t2 SPEC-SIGNER-UNKNOWN refuses naming the why and never says run minerva" || bad "8t2 SPEC-SIGNER-UNKNOWN (rc=$sl_rc want 3): $sl_err"
sl_run 'SPEC ok HIMMEL-9477 /state/specs/HIMMEL-9477-spec.md C-R1-9477'
[ "$sl_rc" -eq 0 ] && ok "8t3 R1 twin: a chief-signed SPEC ok passes" || bad "8t3 chief-signed SPEC ok (rc=$sl_rc want 0): $sl_err"
sl_run 'SPEC ok HIMMEL-9477 /state/specs/HIMMEL-9477-spec.md O-R1-9477'
[ "$sl_rc" -eq 0 ] && ok "8t4 R3 twin: an operator-signed SPEC ok passes" || bad "8t4 operator-signed SPEC ok (rc=$sl_rc want 0): $sl_err"
n=0
while IFS=$'\t' read -r want line; do
    n=$((n + 1)); sl_run "$line"; erc=3
    case "$want" in
        none) exp='CORE-CHECK-FAILED: build the jira CLI' ;;
        'SPEC ok '*) exp=''; erc=0 ;;
        SPEC-STALE\ *|NO-SPEC\ *) exp="$SL_CORE and has no signed minerva spec: $line;" ;;
        SPEC-NEEDS-OPERATOR\ *) sig="${want#* sig=}"; sig="${sig%% *}"
            exp="$SL_CORE and needs the operator's own signature (${want#* governing=}): the chief's signature $sig does not count;" ;;
        SPEC-SIGNER-UNKNOWN\ *) sig="${want#* sig=}"; sig="${sig%% *}"
            exp="$SL_CORE and its chief signature $sig cannot be checked: signer records unreadable: ${want#* why=};" ;;
        *) exp="no such answer: $want" ;;
    esac
    { [ "$sl_rc" -eq "$erc" ] && { [ -z "$exp" ] || grep -Fq -- "$exp" <<< "$sl_err"; }; } \
        && ok "8t5.$n fixture line parses to its answer: $want" || bad "8t5.$n fixture [$line] want [$want] (rc=$sl_rc want $erc): $sl_err"
done < "$HERE/fixtures/spec-check-lines.txt"
[ "$n" -ge 11 ] && ok "8t5 every line of fixtures/spec-check-lines.txt parses to its expected answer, the spaced path included; a cut line is no answer ($n lines)" \
    || bad "8t5 the fixture held $n lines, want at least 11"
rm -f "$SPECLINE/HIMMEL-9477"
BRIEF_LINT_JIRA_CLI="$tmp/no-dist/index.js" expect_rc "8l a brief with no ticket key in its title never asks the CLI" 0 "$tmp/tmpl_ok.md"

BK="$tmp/bk"; BKLOG="$tmp/bk-argv.log"; mkdir -p "$BK"
export BRIEF_LINT_MIRROR="$tmp/cg-mirror" BRIEF_LINT_JIRA_CLI="$tmp/cg-stub/index.js" BRIEF_LINT_TEST_BUCKET="$BK" BRIEF_LINT_TEST_LOG="$BKLOG"
bk_set() { printf '%s\n' "$2" > "$BK/$1"; }
bk_lint() { rc=0; : > "$BKLOG"; err="$(env "$@" 2>&1 >/dev/null)" || rc=$?; }
bk_calls() { grep -c 'bucket-check' "$BKLOG" || true; }  # swallow-ok: grep -c exits 1 on a count of 0
in_order() { local s="$1" p; shift; for p in "$@"; do case "$s" in *"$p"*) s="${s#*"$p"}" ;; *) return 1 ;; esac; done; }
RES0='## Results (newest at the bottom)'
for k in 9421 9422 9423 9424 9425 9426 9427 9428 9429 9430 9431 9432 9433 9434 9435 9436 9437 9438 9439; do cg_ticket "HIMMEL-$k" Task Medium; done
cg_ticket ZZZ-1 Task Medium
mk bk_out '# HIMMEL-9421 — a later-version build' "$PA" '> **Contract:** y' "$RES0"
bk_set HIMMEL-9421 'OUTSIDE HIMMEL-9421 v1.1.4 current=v1.1.3 open=57'
bk_lint bash "$LINT" "$tmp/bk_out.md"
[ "$rc" -eq 3 ] && ok "8r1 a v1.1.4 ticket with v1.1.3 open is refused (exit 3)" || bad "8r1 outside key rc=$rc want 3: $err"
{ grep -Fq 'HIMMEL-9421' <<< "$err" && grep -Fq 'v1.1.4' <<< "$err" && grep -Fq 'v1.1.3' <<< "$err" && grep -Fq '57 open' <<< "$err"; } \
    && ok "8r2 the refusal names the key, its version, current and the open count" || bad "8r2 OUTSIDE fields: $err"
in_order "$err" 'out-of-version' 'release request' 'parallel work' 'At 0 open' 'releases it in Jira' \
    && ok "8r3 the refusal text holds its clauses in order, the 0-open clause beside the Jira release" || bad "8r3 refusal text order: $err"
grep -Fq 'the door places it' <<< "$err" && ok "8r3a S4: a next-version ticket is refused with 'the door places it'" || bad "8r3a S4: refusal does not say the door places it: $err"
! grep -Fq 'VERSION_GATE_OK' <<< "$err" && ok "8r3b the refusal names no off switch (decision 855)" || bad "8r3b refusal names VERSION_GATE_OK: $err"
rc=0; err="$(VERSION_GATE_OK=1 bash "$LINT" "$tmp/bk_out.md" 2>&1 >/dev/null)" || rc=$?
{ [ "$rc" -eq 3 ] && [ ! -e "$tmp/version-gate.jsonl" ]; } && ok "8r4 VERSION_GATE_OK=1 passes nothing and logs no row (decision 855)" || bad "8r4 VERSION_GATE_OK rc=$rc want 3, row written=$([ -e "$tmp/version-gate.jsonl" ] && echo yes || echo no): $err"
bk_set HIMMEL-9421 'OUTSIDE HIMMEL-9421 none current=v1.1.3 open=57'
bk_lint bash "$LINT" "$tmp/bk_out.md"
[ "$rc" -eq 3 ] && ok "8r5 a versionless ticket is refused" || bad "8r5 versionless rc=$rc want 3: $err"
bk_set HIMMEL-9421 'IN HIMMEL-9421 current=v1.1.3 via=mirror'
bk_lint bash "$LINT" "$tmp/bk_out.md"
[ "$rc" -eq 0 ] && ok "8r6 a ticket in the current version passes" || bad "8r6 IN rc=$rc want 0: $err"
mk bk_filed '# HIMMEL-9439 — a ticket create filed into current by the rules' "$PA" '> **Contract:** y' "$RES0"
bk_set HIMMEL-9439 'IN HIMMEL-9439 current=v1.1.3 via=mirror'
bk_lint bash "$LINT" "$tmp/bk_filed.md"
[ "$rc" -eq 0 ] && ok "8r6b a key create filed into v1.1.3 with no ruling passes the bucket check (R19, guard)" || bad "8r6b filed key rc=$rc want 0: $err"
bk_set HIMMEL-9421 'OUTSIDE HIMMEL-9421 v1.1.4 current=v1.1.3 open=0'
bk_lint bash "$LINT" --core-only "$tmp/bk_out.md"
[ "$rc" -eq 3 ] && ok "8r7 --core-only cannot skip the bucket rule on an outside key" || bad "8r7 --core-only outside rc=$rc want 3: $err"
bk_lint bash "$LINT" --judge "$tmp/bk_out.md"
{ [ "$rc" -eq 0 ] && [ "$(bk_calls)" -eq 0 ]; } && ok "8r8 --judge skips the bucket rule and asks nothing" || bad "8r8 judge rc=$rc calls=$(bk_calls): $err"
mk bk_judge '# HIMMEL-9421 — a later-version review' "$PA" '> **Completion condition:** z' "$RES0"
bk_lint bash "$LINT" --judge "$tmp/bk_judge.md"
{ [ "$rc" -eq 0 ] && [ "$(bk_calls)" -eq 0 ]; } && ok "8r8b a judge brief on an outside key passes with no bucket-check call" || bad "8r8b judge brief rc=$rc calls=$(bk_calls): $err"
bk_lint bash "$LINT" --skip-bucket "$tmp/bk_out.md"
{ [ "$rc" -eq 0 ] && [ "$(bk_calls)" -eq 0 ]; } && ok "8r8c --skip-bucket (the generator's flag) skips the rule and asks nothing" || bad "8r8c --skip-bucket rc=$rc calls=$(bk_calls): $err"
mk bk_none '# HIMMEL-9422 — an adopter build' "$PA" '> **Contract:** y' "$RES0"
bk_set HIMMEL-9422 'NONE HIMMEL-9422 /m/ADOPT'
bk_lint bash "$LINT" "$tmp/bk_none.md"
{ [ "$rc" -eq 0 ] && grep -Fq 'HIMMEL-9422 bypass=' <<< "$err"; } && ok "8r9 NONE passes and prints a bypass= line with the key" || bad "8r9 NONE rc=$rc: $err"
mk bk_appr '# HIMMEL-9423 — an approved build' "$PA" '> **Contract:** y' "$RES0"
bk_set HIMMEL-9423 'APPROVED HIMMEL-9423 decision=901 record=O-R1-ov-901'
bk_lint bash "$LINT" "$tmp/bk_appr.md"
{ [ "$rc" -eq 0 ] && grep -Fq 'HIMMEL-9423 bypass=' <<< "$err" && grep -Fq 'decision=901' <<< "$err"; } && ok "8r10 APPROVED passes and prints a bypass= line with the decision" || bad "8r10 APPROVED rc=$rc: $err"
mk bk_done '# HIMMEL-9424 — a closed ticket' "$PA" '> **Contract:** y' "$RES0"
mk bk_done_ran '# HIMMEL-9424 — a closed ticket' "$PA" '> **Contract:** y' "$RES0" '- 10:00 LIVE — started'
bk_set HIMMEL-9424 'DONE HIMMEL-9424'
bk_lint bash "$LINT" "$tmp/bk_done.md"
{ [ "$rc" -eq 3 ] && grep -Fq 'new ticket' <<< "$err" && grep -Fq 'reopen' <<< "$err"; } && ok "8r11 a Done ticket on a new doc is refused, naming a new ticket or a reopen" || bad "8r11 DONE new doc rc=$rc: $err"
bk_lint bash "$LINT" "$tmp/bk_done_ran.md"
{ [ "$rc" -eq 0 ] && grep -Fq 'HIMMEL-9424 bypass=' <<< "$err"; } && ok "8r12 a Done ticket on a doc that has run passes with a bypass= line" || bad "8r12 DONE run doc rc=$rc: $err"
bk_lint bash "$LINT" --core-only "$tmp/bk_done_ran.md"
{ [ "$rc" -eq 0 ] && grep -Fq 'HIMMEL-9424 bypass=' <<< "$err"; } && ok "8r13 --core-only: the run doc passes too, on a shell that loaded no worker-identity.sh" || bad "8r13 DONE run doc --core-only rc=$rc: $err"
mk bk_fail '# HIMMEL-9425 — a build' "$PA" '> **Contract:** y' "$RES0"
bk_set HIMMEL-9425 'FAILED HIMMEL-9425 no readable mirror at /m/HIMMEL'
bk_lint bash "$LINT" "$tmp/bk_fail.md"
{ [ "$rc" -eq 3 ] && grep -Fq 'FAILED' <<< "$err" && grep -Fq 'HIMMEL-9425' <<< "$err" && grep -Fq 'no readable mirror' <<< "$err"; } && ok "8r14 FAILED refuses by name, with the verdict's reason" || bad "8r14 FAILED rc=$rc: $err"
mk bk_exit1 '# HIMMEL-9426 — a build' "$PA" '> **Contract:** y' "$RES0"
bk_set HIMMEL-9426 EXIT1
bk_lint bash "$LINT" "$tmp/bk_exit1.md"
{ [ "$rc" -eq 3 ] && grep -Fq 'bucket-check' <<< "$err" && grep -Fq 'exited 1' <<< "$err"; } && ok "8r15 a CLI exiting 1 refuses by name" || bad "8r15 CLI exit 1 rc=$rc: $err"
mk bk_sleep '# HIMMEL-9427 — a build' "$PA" '> **Contract:** y' "$RES0"
bk_set HIMMEL-9427 SLEEP
bk_lint BRIEF_LINT_VERDICT_TIMEOUT=1 bash "$LINT" "$tmp/bk_sleep.md"
{ [ "$rc" -eq 3 ] && grep -Fq 'bucket-check' <<< "$err" && grep -Fq 'timed out' <<< "$err"; } && ok "8r16 a CLI sleeping past BRIEF_LINT_VERDICT_TIMEOUT refuses by name" || bad "8r16 sleeping CLI rc=$rc: $err"
mk bk_noline '# HIMMEL-9428 — a build' "$PA" '> **Contract:** y' "$RES0"
bk_set HIMMEL-9428 NOLINE
bk_lint bash "$LINT" "$tmp/bk_noline.md"
{ [ "$rc" -eq 3 ] && grep -Fq 'no parseable' <<< "$err" && grep -Fq 'HIMMEL-9428' <<< "$err"; } && ok "8r17 a CLI printing no verdict line refuses, naming the key" || bad "8r17 no verdict line rc=$rc: $err"
bk_set HIMMEL-9428 'MAYBE HIMMEL-9428 current=v1.1.3'
bk_lint bash "$LINT" "$tmp/bk_noline.md"
[ "$rc" -eq 3 ] && ok "8r17b a verdict word the lint does not know is no answer" || bad "8r17b unknown verdict rc=$rc: $err"
bk_lint BRIEF_LINT_JIRA_CLI="$tmp/no-dist/index.js" bash "$LINT" "$tmp/bk_noline.md"
[ "$rc" -eq 3 ] && ok "8r18 no built CLI refuses (the core rule says so first)" || bad "8r18 no CLI rc=$rc: $err"
bk_set HIMMEL-9428 'IN HIMMEL-9428 current=v1.1.3 via=mirror'
bk_lint BRIEF_LINT_VERDICT_TIMEOUT=abc bash "$LINT" "$tmp/bk_noline.md"
{ [ "$rc" -eq 3 ] && grep -Fq 'BRIEF_LINT_VERDICT_TIMEOUT' <<< "$err"; } && ok "8r19 a non-numeric BRIEF_LINT_VERDICT_TIMEOUT refuses by name" || bad "8r19 bad timeout rc=$rc: $err"
bk_lint BRIEF_LINT_VERDICT_TIMEOUT=9999 bash "$LINT" "$tmp/bk_noline.md"
[ "$rc" -eq 0 ] && ok "8r20 a BRIEF_LINT_VERDICT_TIMEOUT above 120 is clamped, not refused" || bad "8r20 clamp rc=$rc: $err"
mkdir -p "$tmp/bkd"
printf -- '---\ndescription: Check the lint on a test brief\nresume_cwd: %s\n---\n# a title with no key\n%s\n> **Contract:** y\n%s\n' "$CW_HIM" "$PA" "$RES0" > "$tmp/bkd/HIMMEL-9429-x.md"
bk_set HIMMEL-9429 'OUTSIDE HIMMEL-9429 v1.1.4 current=v1.1.3 open=3'
bk_lint bash "$LINT" "$tmp/bkd/HIMMEL-9429-x.md"
{ [ "$rc" -eq 3 ] && grep -Fq 'HIMMEL-9429' <<< "$err"; } && ok "8r21 a keyless title on a keyed doc name is asked, and refused for an outside key" || bad "8r21 doc-name key rc=$rc: $err"
bk_lint bash "$LINT" --core-only "$tmp/bkd/HIMMEL-9429-x.md"
[ "$rc" -eq 3 ] && ok "8r21b --core-only reads the doc name's key too" || bad "8r21b --core-only doc name rc=$rc: $err"
mk bk_gpt '# HIMMEL-9432 — adopt the GPT-6.2 models' "$PA" '> **Contract:** y' "$RES0"
bk_lint bash "$LINT" "$tmp/bk_gpt.md"
{ [ "$rc" -eq 0 ] && grep -Fq 'HIMMEL-9432' "$BKLOG" && ! grep -Fq 'GPT-6' "$BKLOG"; } && ok "8x2 the bucket rule asks for the real key only" || bad "8x2 rc=$rc: $(cat "$BKLOG") $err"  # read-sink-ok: BKLOG is this suite's own scratch log under its mktemp dir
mk bk_pair '# HIMMEL-9430 + HIMMEL-9431 — a pair' "$PA" '> **Contract:** y' "$RES0"
bk_set HIMMEL-9431 'OUTSIDE HIMMEL-9431 v1.1.4 current=v1.1.3 open=2'
bk_lint bash "$LINT" "$tmp/bk_pair.md"
{ [ "$rc" -eq 3 ] && grep -Fq 'HIMMEL-9431' <<< "$err" && ! grep -Fq 'HIMMEL-9430 is' <<< "$err"; } && ok "8r22 a two-key title: the second, outside key is refused by name and the first is not" || bad "8r22 pair rc=$rc: $err"
bk_lint bash "$LINT" "$tmp/tmpl_ok.md"
{ [ "$rc" -eq 0 ] && [ "$(bk_calls)" -eq 0 ]; } && ok "8r23 a brief with no key in its title or doc name makes no bucket-check call" || bad "8r23 keyless rc=$rc calls=$(bk_calls): $err"
mkdir -p "$tmp/bkhome/.himmel/state/jira-mirror"; ln -s "$tmp/cg-mirror" "$tmp/bkhome/.himmel/state/jira-mirror/ZZZ"
mk bk_zzz '# ZZZ-1 — another project' "$PA" '> **Contract:** y' "$RES0"
bk_lint -u BRIEF_LINT_MIRROR HOME="$tmp/bkhome" bash "$LINT" --core-only "$tmp/bk_zzz.md"
{ [ "$rc" -eq 0 ] && grep -Fq -- "--mirror $tmp/bkhome/.himmel/state/jira-mirror/ZZZ" "$BKLOG"; } && ok "8r24 the --mirror argument is the key's own project" || bad "8r24 mirror argument rc=$rc: $(cat "$BKLOG") $err"  # read-sink-ok: BKLOG is this suite's own scratch log under its mktemp dir
unset BRIEF_LINT_MIRROR BRIEF_LINT_JIRA_CLI BRIEF_LINT_TEST_SIGNED BRIEF_LINT_TEST_BUCKET BRIEF_LINT_TEST_LOG

HL="$tmp/heal"; mkdir -p "$HL/stub"
cat > "$HL/stub/index.js" <<'STUBEOF'
const fs = require('fs');
const cp = require('child_process');
const a = process.argv.slice(2);
const opt = (n) => { const i = a.indexOf(n); return i < 0 ? null : a[i + 1]; };
const log = (s) => { if (process.env.BRIEF_LINT_TEST_LOG) fs.appendFileSync(process.env.BRIEF_LINT_TEST_LOG, s + '\n'); };
const readCur = (root) => { try { return JSON.parse(fs.readFileSync(root + '/.cursor.json', 'utf8')); } catch (e) { return null; } };
const state = (root, project) => {
  const c = readCur(root);
  if (!c) return { complete: 'none', repair: null, lastSync: null, project: null, next: 'full', repairable: false };
  const complete = c.complete === undefined ? 'yes' : 'no';
  const repair = complete === 'yes' ? null : (c.repair === 'full' ? 'full' : 'incremental');
  const other = project && c.project && c.project !== project;
  const next = (other || repair === 'full') ? 'full' : 'incremental';
  return { complete, repair, lastSync: c.lastSync, project: c.project || null, next, repairable: complete === 'no' && next === 'incremental' };
};
const heal = (root) => {
  const c = readCur(root);
  fs.writeFileSync(root + '/.cursor.json', JSON.stringify({ lastSync: c ? c.lastSync : '2026-11-26T17:00:00.000Z', total: 1, project: c ? c.project : 'QQQ' }) + '\n');
  const w = process.env.BRIEF_LINT_TEST_HEAL_WRITE;
  if (w) fs.copyFileSync(w, root + '/' + w.split('/').pop());
};
if (a[0] === 'mirror') {
  const root = opt('--root');
  if (a.includes('--status')) {
    log('mirror --status --json ' + root);
    console.log(JSON.stringify({ root, files: 1, age_minutes: 5, ...state(root, process.env.JIRA_PROJECT_KEY) }));
  } else if (a.includes('--repair')) {
    log('mirror --repair ' + root);
    const mode = process.env.BRIEF_LINT_TEST_HEAL || '';
    if (mode === 'fail') process.exit(1);
    if (mode === 'hang') {
      const kid = cp.spawn('sleep', ['300'], { stdio: 'ignore' });
      fs.writeFileSync(process.env.BRIEF_LINT_TEST_PIDS, process.pid + ' ' + kid.pid + '\n');
      setTimeout(() => process.exit(0), 30000);
    } else if (mode === 'slow') {
      setTimeout(() => { heal(root); process.exit(0); }, 12000);
    } else { heal(root); }
  } else { console.error('stub jira: unknown mirror flags'); process.exit(2); }
} else if (a[0] === 'release' && a[1] === 'core-check') {
  log('core-check');
  const mirror = opt('--mirror');
  for (const k of a.slice(a.indexOf('--key') + 1)) console.log((fs.existsSync(mirror + '/' + k + '.md') ? 'NOT-CORE ' : 'UNKNOWN ') + k);
} else if (a[0] === 'release' && a[1] === 'bucket-check') {
  log('bucket-check');
  const root = opt('--mirror');
  const st = state(root, null);
  for (const k of a.slice(a.indexOf('--mirror') + 2)) {
    if (st.complete === 'no') console.log('FAILED ' + k + ' mirror sync incomplete since ' + st.lastSync + ' at ' + root + ' (cursor complete: false, repair: ' + st.repair + '); heal: JIRA_PROJECT_KEY=' + k.split('-')[0] + ' node ' + process.argv[1] + ' mirror --root ' + root);
    else if (st.complete === 'none') console.log('FAILED ' + k + ' no readable mirror at ' + root);
    else console.log('IN ' + k + ' current=v1.1.3 via=mirror');
  }
} else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
STUBEOF
cat > "$HL/holder.py" <<'HOLDEOF'
import fcntl, sys, time
lock, ready, cursor = sys.argv[1], sys.argv[2], sys.argv[3]
f = open(lock, 'a')
fcntl.flock(f, fcntl.LOCK_EX)
open(ready, 'w').write('1')
if cursor != '-':
    time.sleep(2)
    open(cursor, 'w').write('{"lastSync":"2026-11-26T16:33:57.000Z","total":1,"project":"QQQ"}\n')
time.sleep(60)
HOLDEOF
HLLOG="$HL/log"
HL_INC='{"lastSync":"2026-11-26T16:33:57.000Z","total":1,"project":"QQQ","complete":false,"repair":"incremental"}'
HL_FULL='{"lastSync":"2026-11-26T16:33:57.000Z","total":1,"project":"QQQ","complete":false,"repair":"full"}'
HL_DONE='{"lastSync":"2026-11-26T16:33:57.000Z","total":1,"project":"QQQ"}'
hl_mirror() {
    local n="$1" c="$2" k; shift 2; [ "$#" -gt 0 ] || set -- QQQ-9441
    mkdir -p "$HL/$n"; [ "$c" = - ] || printf '%s\n' "$c" > "$HL/$n/.cursor.json"
    for k in "$@"; do printf -- '---\nkey: "%s"\nstatus: "To Do"\ntype: "Task"\npriority: "Medium"\nlabels: []\n---\n# %s: t\n' "$k" "$k" > "$HL/$n/$k.md"; done
}
hl_lint() {
    local n="$1"; shift; rc=0; : > "$HLLOG"
    err="$(env BRIEF_LINT_MIRROR="$HL/$n" BRIEF_LINT_JIRA_CLI="$HL/stub/index.js" BRIEF_LINT_TEST_LOG="$HLLOG" "$@" 2>&1 >/dev/null)" || rc=$?
}
hl_n() { grep -c "$1" "$HLLOG" || true; }  # swallow-ok: grep -c exits 1 on a count of 0
hl_alive() {
    local s; s="$(ps -o stat= -p "$1" 2>/dev/null)" || { kill -0 "$1" 2>/dev/null; return; }
    case "$s" in ""|Z*) return 1 ;; esac
    return 0
}
hl_first() { grep -n "$1" "$HLLOG" | head -1 | cut -d: -f1; }
mk hl_brief '# QQQ-9441 — a heal row' "$PA" '> **Contract:** y' "$RES0"

hl_mirror m1 "$HL_INC"
hl_lint m1 bash "$LINT" "$tmp/hl_brief.md"
{ [ "$rc" -eq 0 ] && [ "$(hl_n 'mirror --repair')" -eq 1 ] && [ "$(hl_first 'mirror --repair')" -lt "$(hl_first 'core-check')" ] && grep -Fq 'heal ran (rc 0), now complete=yes' <<< "$err"; } \
    && ok "BL1 an incomplete mirror is repaired once before core-check and the launch passes" || bad "BL1 rc=$rc log=$(cat "$HLLOG") err=$err"  # read-sink-ok: HLLOG is this suite's own scratch log
hl_mirror m1c "$HL_DONE"
hl_lint m1c bash "$LINT" "$tmp/hl_brief.md"
{ [ "$rc" -eq 0 ] && [ "$(hl_n 'mirror --repair')" -eq 0 ]; } && ok "BL1c a complete mirror is not repaired" || bad "BL1c rc=$rc: $err"
hl_mirror m1d "$HL_INC"
hl_lint m1d BRIEF_LINT_HEAL_BUDGET=abc bash "$LINT" "$tmp/hl_brief.md"
grep -Fq 'BRIEF_LINT_HEAL_BUDGET abc is not a whole number of seconds; using 90' <<< "$err" && ok "BL1d a bad budget prints its line and uses 90" || bad "BL1d bad budget: $err"
b_unset="$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import mirror_heal; print(mirror_heal.budget({}))' "$HERE" 2>&1)"
b_cap="$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import mirror_heal; print(mirror_heal.budget({"BRIEF_LINT_HEAL_BUDGET": "500"}))' "$HERE" 2>&1)"
{ [ "$b_unset" = 90 ] && [ "$b_cap" = 120 ]; } && ok "BL1d the budget defaults to 90 and is capped at 120" || bad "BL1d budget unset=$b_unset 500=$b_cap"

hl_mirror m2 "$HL_INC"
hl_lint m2 BRIEF_LINT_TEST_HEAL=fail bash "$LINT" "$tmp/hl_brief.md"
{ [ "$rc" -eq 3 ] && [ "$(hl_n 'mirror --repair')" -eq 1 ] && grep -Fq 'mirror sync incomplete since' <<< "$err" && grep -Fq 'heal:' <<< "$err" && grep -Fq 'heal ran (rc 1), now complete=no' <<< "$err"; } \
    && ok "BL2 a failed repair is not retried and the refusal names the cause and the heal command" || bad "BL2 rc=$rc: $err"

hl_mirror m3 "$HL_INC"
python3 -I "$HL/holder.py" "$HL/m3.lock" "$HL/m3.ready" - & hold3=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$HL/m3.ready" ] && break; sleep 0.5; done
hl_lint m3 BRIEF_LINT_HEAL_BUDGET=3 bash "$LINT" "$tmp/hl_brief.md"
kill "$hold3" 2>/dev/null; wait "$hold3" 2>/dev/null
{ [ "$rc" -eq 3 ] && [ "$(hl_n 'mirror --repair')" -eq 0 ] && grep -Fq 'its lock is held; no heal' <<< "$err"; } \
    && ok "BL3 a held lock means no repair" || bad "BL3 rc=$rc: $err"

mkdir -p "$HL/m4"; printf -- '---\nkey: "QQQ-9441"\nstatus: "To Do"\ntype: "Task"\npriority: "Medium"\nlabels: []\n---\n# QQQ-9441: t\n' > "$HL/m4/QQQ-9441.md"
hl_lint m4 bash "$LINT" "$tmp/hl_brief.md"
{ [ "$rc" -eq 3 ] && [ "$(hl_n 'mirror --repair')" -eq 0 ]; } && ok "BL4 a root with no cursor is not repaired" || bad "BL4 rc=$rc: $err"

hl_mirror m5 "$HL_INC"
hl_lint m5 bash "$LINT" --judge "$tmp/hl_brief.md"
{ [ "$(hl_n 'mirror')" -eq 0 ]; } && ok "BL5 --judge makes no mirror call" || bad "BL5 --judge: $(cat "$HLLOG")"  # read-sink-ok: HLLOG is this suite's own scratch log
hl_lint m5 bash "$LINT" --skip-bucket "$tmp/hl_brief.md"
{ [ "$(hl_n 'mirror')" -eq 0 ]; } && ok "BL5 --skip-bucket makes no mirror call" || bad "BL5 --skip-bucket: $(cat "$HLLOG")"  # read-sink-ok: HLLOG is this suite's own scratch log

hl_mirror m6 "$HL_INC"
t0=$SECONDS
hl_lint m6 BRIEF_LINT_TEST_HEAL=hang BRIEF_LINT_TEST_PIDS="$HL/m6.pids" BRIEF_LINT_HEAL_BUDGET=2 bash "$LINT" "$tmp/hl_brief.md"
took=$((SECONDS - t0)); alive=1
for _ in 1 2 3 4 5 6 7 8 9 10; do
    alive=0; p1=""; p2=""; [ ! -r "$HL/m6.pids" ] || read -r p1 p2 < "$HL/m6.pids"  # read-sink-ok: the stub's own pid file
    for p in $p1 $p2; do hl_alive "$p" && alive=1; done
    [ "$alive" -eq 0 ] && break; sleep 0.5
done
lock_ok="$(python3 -I -c 'import fcntl,sys; f=open(sys.argv[1],"a"); fcntl.flock(f, fcntl.LOCK_EX|fcntl.LOCK_NB); print("free")' "$HL/m6.lock" 2>&1)"
{ [ "$rc" -eq 3 ] && [ "$took" -lt 10 ] && grep -Fq 'heal timed out after' <<< "$err" && [ -n "$p1" ] && [ -n "$p2" ] && [ "$alive" -eq 0 ] && [ "$lock_ok" = free ]; } \
    && ok "BL6 a hung repair is killed with its group at the budget and its lock is freed" || bad "BL6 rc=$rc took=$took alive=$alive lock=$lock_ok: $err"

hl_mirror m16 "$HL_INC"
env BRIEF_LINT_MIRROR="$HL/m16" BRIEF_LINT_TEST_HEAL=hang BRIEF_LINT_TEST_PIDS="$HL/m16.pids" python3 -I "$HERE/mirror_heal.py" "$tmp/hl_brief.md" "$HL/stub/index.js" 2>/dev/null & h16=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$HL/m16.pids" ] && break; sleep 0.5; done
kill -TERM "$h16" 2>/dev/null; wait "$h16" 2>/dev/null
alive=1; p1=""; p2=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
    alive=0; p1=""; p2=""; [ ! -r "$HL/m16.pids" ] || read -r p1 p2 < "$HL/m16.pids"  # read-sink-ok: the stub's own pid file
    for p in $p1 $p2; do hl_alive "$p" && alive=1; done
    [ "$alive" -eq 0 ] && break; sleep 0.5
done
lock_ok="$(python3 -I -c 'import fcntl,sys; f=open(sys.argv[1],"a"); fcntl.flock(f, fcntl.LOCK_EX|fcntl.LOCK_NB); print("free")' "$HL/m16.lock" 2>&1)"
{ [ -n "$p1" ] && [ -n "$p2" ] && [ "$alive" -eq 0 ] && [ "$lock_ok" = free ]; } \
    && ok "BL16 a helper that is terminated kills its repair group and frees the lock" || bad "BL16 pids=$p1 $p2 alive=$alive lock=$lock_ok"

hl_mirror m7 "$HL_FULL"
hl_lint m7 bash "$LINT" "$tmp/hl_brief.md"
{ [ "$rc" -eq 3 ] && [ "$(hl_n 'mirror --repair')" -eq 0 ] && grep -Fq 'needs a full backfill; no heal at launch' <<< "$err" && grep -Fq 'repair: full' <<< "$err"; } \
    && ok "BL7 a repair-full cursor is never repaired at launch" || bad "BL7 rc=$rc: $err"

hl_mirror m8 "$HL_INC"
mkdir -p "$HL/bl8"
printf -- '---\ndescription: Check the lint on a test brief\nresume_cwd: %s\n---\n# a title with no key\n%s\n> **Contract:** y\n%s\n' "$CW_HIM" "$PA" "$RES0" > "$HL/bl8/QQQ-9441-x.md"
hl_lint m8 bash "$LINT" "$HL/bl8/QQQ-9441-x.md"
{ [ "$rc" -eq 0 ] && [ "$(hl_n 'mirror --repair')" -eq 1 ]; } && ok "BL8 a key only in the doc name is healed" || bad "BL8 rc=$rc: $err"

hl_mirror m9 '{"lastSync":"2026-11-26T16:33:57.000Z","total":1,"project":"OTHER","complete":false}'
hl_lint m9 bash "$LINT" "$tmp/hl_brief.md"
[ "$(hl_n 'mirror --repair')" -eq 0 ] && ok "BL9 a cursor of another project is not repaired" || bad "BL9 rc=$rc: $err"

hl_mirror m10 "$HL_INC"
: > "$HLLOG"
( BRIEF_LINT_MIRROR="$HL/m10" BRIEF_LINT_JIRA_CLI="$HL/stub/index.js" BRIEF_LINT_TEST_LOG="$HLLOG" BRIEF_LINT_TEST_HEAL=slow BRIEF_LINT_HEAL_BUDGET=30 bash "$LINT" "$tmp/hl_brief.md" >/dev/null 2>"$HL/m10.a"; echo $? > "$HL/m10.a.rc" ) & pa=$!
( BRIEF_LINT_MIRROR="$HL/m10" BRIEF_LINT_JIRA_CLI="$HL/stub/index.js" BRIEF_LINT_TEST_LOG="$HLLOG" BRIEF_LINT_TEST_HEAL=slow BRIEF_LINT_HEAL_BUDGET=30 bash "$LINT" "$tmp/hl_brief.md" >/dev/null 2>"$HL/m10.b"; echo $? > "$HL/m10.b.rc" ) & pb=$!
wait "$pa" "$pb"
both="$(cat "$HL/m10.a" "$HL/m10.b")"  # read-sink-ok: this row's own scratch stderr
{ [ "$(hl_n 'mirror --repair')" -eq 1 ] && [ "$(cat "$HL/m10.a.rc")" = 0 ] && [ "$(cat "$HL/m10.b.rc")" = 0 ] && grep -Fq 'heal ran' <<< "$both" && grep -Fq 'was healed by another run' <<< "$both"; } \
    && ok "BL10 two launches at once end with one repair" || bad "BL10 repairs=$(hl_n 'mirror --repair') rcs=$(cat "$HL/m10.a.rc" "$HL/m10.b.rc" | tr '\n' ' '): $both"  # read-sink-ok: this row's own scratch files

hl_mirror m11 "$HL_INC" QQQ-9441
printf -- '---\nkey: "QQQ-9442"\nstatus: "To Do"\ntype: "Task"\npriority: "Medium"\nlabels: []\n---\n# QQQ-9442: t\n' > "$HL/QQQ-9442.md"
mk hl_brief2 '# QQQ-9442 — a key the half-sync missed' "$PA" '> **Contract:** y' "$RES0"
hl_lint m11 BRIEF_LINT_TEST_HEAL_WRITE="$HL/QQQ-9442.md" bash "$LINT" "$tmp/hl_brief2.md"
{ [ "$rc" -eq 0 ] && [ "$(hl_n 'mirror --repair')" -eq 1 ] && [ "$(hl_first 'mirror --repair')" -lt "$(hl_first 'core-check')" ]; } \
    && ok "BL11 a key the half-sync missed is healed before core-check refuses it" || bad "BL11 rc=$rc: $err"

hl_mirror m12 "$HL_INC"; mkdir -p "$HL/m12.lock"
hl_lint m12 bash "$LINT" "$tmp/hl_brief.md"
{ [ "$rc" -eq 3 ] && [ "$(hl_n 'mirror --repair')" -eq 0 ] && grep -Fq 'heal skipped (' <<< "$err" && grep -Fq 'mirror sync incomplete since' <<< "$err"; } \
    && ok "BL12 a lock that cannot be opened skips the heal and the refusal names the cause" || bad "BL12 rc=$rc: $err"

mkdir -p "$HL/h13"
HL13="$HL/h13/.himmel/state/jira-mirror"
mkdir -p "$HL13/QQQ" "$HL13/ZZZ"
printf '%s\n' "$HL_INC" > "$HL13/QQQ/.cursor.json"
printf '%s\n' '{"lastSync":"2026-11-26T16:33:57.000Z","total":1,"project":"ZZZ","complete":false}' > "$HL13/ZZZ/.cursor.json"
printf -- '---\nkey: "QQQ-9441"\n---\n' > "$HL13/QQQ/QQQ-9441.md"; printf -- '---\nkey: "ZZZ-2"\n---\n' > "$HL13/ZZZ/ZZZ-2.md"
mk hl_two '# QQQ-9441 + ZZZ-2 — two roots' "$PA" '> **Contract:** y' "$RES0"
: > "$HLLOG"; t0=$SECONDS; rc=0
err="$(env -u BRIEF_LINT_MIRROR HOME="$HL/h13" BRIEF_LINT_JIRA_CLI="$HL/stub/index.js" BRIEF_LINT_TEST_LOG="$HLLOG" BRIEF_LINT_TEST_HEAL=hang BRIEF_LINT_TEST_PIDS="$HL/m13.pids" BRIEF_LINT_HEAL_BUDGET=3 bash "$LINT" "$tmp/hl_two.md" 2>&1 >/dev/null)" || rc=$?
took=$((SECONDS - t0))
{ [ "$took" -lt 10 ] && [ "$(hl_n 'mirror --repair')" -eq 1 ] && ! grep -q 'mirror --repair .*ZZZ' "$HLLOG" && grep -Fq 'heal timed out after' <<< "$err"; } \
    && ok "BL13 a hung first root spends the budget and the second root gets no repair" || bad "BL13 rc=$rc took=$took: $err $(cat "$HLLOG")"  # read-sink-ok: HLLOG is this suite's own scratch log
p1=""; p2=""; [ ! -r "$HL/m13.pids" ] || read -r p1 p2 < "$HL/m13.pids"  # read-sink-ok: the stub's own pid file
for p in $p1 $p2; do kill -9 "$p" 2>/dev/null; done

hl_mirror m14 "$HL_INC" QQQ-9441 ZZZ-2
mk hl_mixed '# QQQ-9441 + ZZZ-2 — two projects, one root' "$PA" '> **Contract:** y' "$RES0"
hl_lint m14 bash "$LINT" "$tmp/hl_mixed.md"
{ grep -Fq 'holds keys of two projects; no heal' <<< "$err" && [ "$(hl_n 'mirror --repair')" -eq 0 ]; } \
    && ok "BL14 two prefixes on one root are not healed" || bad "BL14 rc=$rc: $err"

hl_mirror m15 "$HL_INC"
python3 -I "$HL/holder.py" "$HL/m15.lock" "$HL/m15.ready" "$HL/m15/.cursor.json" & hold15=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$HL/m15.ready" ] && break; sleep 0.5; done
t0=$SECONDS
hl_lint m15 BRIEF_LINT_HEAL_BUDGET=10 bash "$LINT" "$tmp/hl_brief.md"
took=$((SECONDS - t0))
kill "$hold15" 2>/dev/null; wait "$hold15" 2>/dev/null
{ [ "$rc" -eq 0 ] && [ "$took" -lt 8 ] && [ "$(hl_n 'mirror --repair')" -eq 0 ] && grep -Fq 'was healed by another run' <<< "$err"; } \
    && ok "BL15 a launch during a focus-refresh-shaped sync waits for it and passes" || bad "BL15 rc=$rc took=$took: $err"

hl_mirror m17 "$HL_INC"
mk hl_gpt '# QQQ-9441 — adopt the GPT-6.2 models' "$PA" '> **Contract:** y' "$RES0"
hl_lint m17 bash "$LINT" "$tmp/hl_gpt.md"
{ [ "$rc" -eq 0 ] && [ "$(hl_n 'mirror --repair')" -eq 1 ] && ! grep -Fq 'holds keys of two projects' <<< "$err"; } \
    && ok "8x9 a model version in the title does not block the heal of the brief's own root" || bad "8x9 rc=$rc: $err"

# 9. A worker brief (a Contract line) carries the search directive, the notes query over BOTH collections and the graph
# symbol named, whatever its Prior art line cites. A ticket key or #PR does not replace it.
VAGUE='> **Prior art:** related work exists, see the ticket'
KEYED='> **Prior art:** HIMMEL-8707 counts graph and qmd use; fixed in #4534'
RES='## Results (newest at the bottom)'
mk s_vague '# brief' "$VAGUE" '' '> **Contract:** y' "$RES"
mk s_vague_dir '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
mk s_key '# brief' "$KEYED" '' '> **Contract:** y' "$RES"
mk s_nf '# brief' '> **Prior art:** none found (qmd -c jira-himmel "x")' '' '> **Contract:** y' "$RES"
mk s_vague_ran '# brief' "$VAGUE" '' '> **Contract:** y' "$RES" '- 10:00 LIVE — started'
mk s_judge '# brief' "$VAGUE" '' '> **Completion condition:** z' "$RES"
mk s_nocontract '# brief' "$KEYED" '' '> **Why:** x' "$RES"
# the same directive with one piece removed, or left as a placeholder
mk s_nograph '# brief' "$VAGUE" "${DIR_LINE//worker-graph.sh/graph.sh}" '' '> **Contract:** y' "$RES"
mk s_nonotes '# brief' "$VAGUE" "${DIR_LINE//qmd-bounded.sh/qmd.sh}" '' '> **Contract:** y' "$RES"
mk s_noresults '# brief' "$VAGUE" "${DIR_LINE//graph-qmd:/results:}" '' '> **Contract:** y' "$RES"
mk s_noluna '# brief' "$VAGUE" "${DIR_LINE//-c luna/-c vault}" '' '> **Contract:** y' "$RES"
mk s_nojira '# brief' "$VAGUE" "${DIR_LINE//-c jira-himmel/-c tickets}" '' '> **Contract:** y' "$RES"
mk s_topic '# brief' "$VAGUE" "${DIR_LINE//\"lint\"/\"<topic>\"}" '' '> **Contract:** y' "$RES"
mk s_symbol '# brief' "$VAGUE" "${DIR_LINE//\"brief-lint\"/\"<symbol>\"}" '' '> **Contract:** y' "$RES"
mk s_emptyq '# brief' "$VAGUE" "${DIR_LINE//\"lint\"/\"\"}" '' '> **Contract:** y' "$RES"
mk s_emptysym '# brief' "$VAGUE" "${DIR_LINE//\"brief-lint\"/\"\"}" '' '> **Contract:** y' "$RES"
mk s_blankq '# brief' "$VAGUE" "${DIR_LINE//\"lint\"/\"  \"}" '' '> **Contract:** y' "$RES"
mk s_blanksym '# brief' "$VAGUE" "${DIR_LINE//\"brief-lint\"/\"  \"}" '' '> **Contract:** y' "$RES"
mk s_noarg '# brief' "$VAGUE" "${DIR_LINE//explain \"brief-lint\"/explain}" '' '> **Contract:** y' "$RES"
# a leg that writes no code names no symbol, and an adopter repo has no Jira mirror and no himmel graph: each says so
# shellcheck disable=SC2016  # the backticks are literal brief text, not command substitution
NOGRAPH_LINE='> Before you design, run `bash /x/scripts/lib/qmd-bounded.sh query -c jira-himmel "lint"` (tickets and PRs) and `bash /x/scripts/lib/qmd-bounded.sh query -c luna "lint"` (specs, audits and decisions), and cite what each returned. This leg has no graph lookup (it names no code path). Your Results carry a `graph-qmd: <what the notes search returned and whether used>` bullet saying so.'
# shellcheck disable=SC2016  # literal backticks again
ADAPTER_LINE='> Before you design, run `bash /x/scripts/lib/qmd-bounded.sh query -c luna "lint"` (specs, audits and decisions; this repo has no Jira mirror, so no ticket search), and cite what each returned. This leg has no graph lookup (an adopter repo has no himmel graph). Your Results carry a `graph-qmd: <what the notes search returned and whether used>` bullet saying so.'
# The three "no ..." phrases count only where true, judged from resume_cwd and the Writes line.
CW_ADP="$tmp/cwd-adapter"; mk_wt "$CW_ADP" || exit 1
CW_SAL="$tmp/cwd-salus"; mk_wt "$CW_SAL" || exit 1; : > "$CW_SAL/.salus"
mkc() { # name cwd lines...
    local n="$1" cw="$2"; shift 2
    mk_raw "$n" '---' 'description: Check the lint on a test brief' "resume_cwd: $cw" '---' "$@"
}
mkc s_nogl "$CW_HIM" '# brief' "$VAGUE" "$NOGRAPH_LINE" '' '> **Writes:** none named' '> **Contract:** y' "$RES"
mkc s_nogl_false "$CW_HIM" '# brief' "$VAGUE" "$NOGRAPH_LINE" '' '> **Writes:** scripts/x.sh' '> **Contract:** y' "$RES"
mkc s_adapter "$CW_ADP" '# brief' "$VAGUE" "$ADAPTER_LINE" '' '> **Contract:** y' "$RES"
mkc s_adapter_false "$CW_HIM" '# brief' "$VAGUE" "$ADAPTER_LINE" '' '> **Contract:** y' "$RES"
mkc s_adapter_noluna "$CW_ADP" '# brief' "$VAGUE" "${ADAPTER_LINE//-c luna/-c vault}" '' '> **Contract:** y' "$RES"
# shellcheck disable=SC2016  # literal backticks again
SALUS_LINE='> This repo is salus-marked (PHI): no notes search and no graph lookup, because a query would send text off this machine. Your Results carry a `graph-qmd: n/a, salus-marked repo` bullet saying so.'
mkc s_salus "$CW_SAL" '# brief' "$VAGUE" "$SALUS_LINE" '' '> **Contract:** y' "$RES"
mkc s_salus_false "$CW_HIM" '# brief' "$VAGUE" "$SALUS_LINE" '' '> **Contract:** y' "$RES"
mkc s_primary "$CW_HIM" '# brief' "$VAGUE" "${DIR_LINE//bash \/x/bash <primary checkout>}" '' '> **Contract:** y' "$RES"
mkc s_query_ph "$CW_HIM" '# brief' "$VAGUE" "${DIR_LINE//\"lint\"/\"<query>\"}" '' '> **Contract:** y' "$RES"
mkc s_expand "$CW_HIM" '# brief' "$VAGUE" "${DIR_LINE//\"lint\"/\"\$(touch /tmp/x)\"}" '' '> **Contract:** y' "$RES"
mkc s_tick "$CW_HIM" '# brief' "$VAGUE" "${DIR_LINE//\"brief-lint\"/\"a\`b\"}" '' '> **Contract:** y' "$RES"
expect_rc "9a a worker brief with no directive is refused" 1 "$tmp/s_vague.md"
err="$(bash "$LINT" "$tmp/s_vague.md" 2>&1 >/dev/null)"
{ grep -Fq 'qmd-bounded.sh' <<< "$err" && grep -Fq 'worker-graph.sh' <<< "$err" && grep -Fq 'graph-qmd:' <<< "$err" && grep -Fq -- '-c luna' <<< "$err"; } \
    && ok "9b the refusal names both search scripts, both collections and the graph-qmd: Results bullet" || bad "9b refusal text: $err"
expect_rc "9c the directive in the Prior art field passes a line that cites nothing" 0 "$tmp/s_vague_dir.md"
expect_rc "9d a cited ticket key and #PR do not replace the directive" 1 "$tmp/s_key.md"
expect_rc "9d2 none found (query) does not replace the directive" 1 "$tmp/s_nf.md"
expect_rc "9e a resume (Results already holds a bullet) is not made to fail" 0 "$tmp/s_vague_ran.md"
rc=0; bash "$LINT" --judge "$tmp/s_judge.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] && ok "9h a judge brief is not held to the worker directive" || bad "9h --judge on a brief with no directive (rc=$rc)"
expect_rc "9h2 a brief with no Contract line (a fixture, the lane canary) is not held to it" 0 "$tmp/s_nocontract.md"
expect_rc "9k a directive without the graph lookup is refused" 1 "$tmp/s_nograph.md"
expect_rc "9l a directive without the notes search is refused" 1 "$tmp/s_nonotes.md"
expect_rc "9m a directive without the graph-qmd: Results bullet is refused" 1 "$tmp/s_noresults.md"
expect_rc "9n a directive that searches only jira-himmel is refused" 1 "$tmp/s_noluna.md"
expect_rc "9n2 a directive that searches only luna is refused" 1 "$tmp/s_nojira.md"
expect_rc "9o a directive that still says <topic> is refused" 1 "$tmp/s_topic.md"
expect_rc "9p a directive that still says <symbol> is refused" 1 "$tmp/s_symbol.md"
expect_rc "9s a leg with no code path says it has no graph lookup in place of the command" 0 "$tmp/s_nogl.md"
expect_rc "9t an adopter-repo directive (luna only, no Jira mirror, no graph lookup) passes" 0 "$tmp/s_adapter.md"
expect_rc "9t2 an adopter-repo directive still has to search luna" 1 "$tmp/s_adapter_noluna.md"
expect_rc "9u 'no graph lookup' is refused when the leg names a code path" 1 "$tmp/s_nogl_false.md"
expect_rc "9u2 'no Jira mirror' is refused when resume_cwd is a himmel checkout" 1 "$tmp/s_adapter_false.md"
expect_rc "9v a salus-marked resume_cwd may say it searches nothing" 0 "$tmp/s_salus.md"
expect_rc "9v2 'no notes search' is refused when resume_cwd is not salus-marked" 1 "$tmp/s_salus_false.md"
expect_rc "9w the template's <primary checkout> placeholder is refused" 1 "$tmp/s_primary.md"
expect_rc "9w2 any angle-bracket placeholder, not just <topic>, is refused" 1 "$tmp/s_query_ph.md"
expect_rc "9x a quoted query with \$(...) is refused" 1 "$tmp/s_expand.md"
expect_rc "9x2 a quoted symbol with a backtick is refused" 1 "$tmp/s_tick.md"
# An unreadable guard list fails closed (marked); a missing one reads as not marked.
H_BAD="$tmp/home-bad"; mkdir -p "$H_BAD/.config/claude-glm/phi-roots"; H_NONE="$tmp/home-none"; mkdir -p "$H_NONE"
HOME="$H_BAD" python3 -I "$HERE/salus_marked.py" salus "$CW_HIM"; rc=$?
[ "$rc" = 0 ] && ok "9y an unreadable phi-roots list reads as salus-marked" || bad "9y unreadable phi-roots rc=$rc"
HOME="$H_NONE" python3 -I "$HERE/salus_marked.py" salus "$CW_HIM"; rc=$?
[ "$rc" = 10 ] && ok "9y2 an absent list reads as not marked (exit 10, a code a crash cannot produce)" || bad "9y2 absent list rc=$rc"

# The classifier answers yes (0) or no (10); anything else is a crash and the lint refuses.
sal_rc() { # label want-rc home cwd [env assignments...]
    local label="$1" want="$2" home="$3" cwd="$4" rc=0; shift 4
    env HOME="$home" "$@" python3 -I "$HERE/salus_marked.py" salus "$cwd" || rc=$?
    if [ "$rc" = "$want" ]; then ok "$label"; else bad "$label (rc=$rc want $want)"; fi
}
unset CLAUDE_GLM_CONFIG_DIR
H_BADB="$tmp/home-badbytes"; mkdir -p "$H_BADB/.config/claude-codex"; printf '\377\376\000bad\n' > "$H_BADB/.config/claude-codex/phi-roots"
sal_rc "10a a phi-roots list with bad bytes reads as salus-marked, not as a crash" 0 "$H_BADB" "$CW_HIM"
KIT="$tmp/kit"; mkdir -p "$KIT/scripts/handover/chief-kit" "$KIT/scripts/lib"
cp "$LINT" "$HERE/minerva_siblings.py" "$HERE/mirror_heal.py" "$KIT/scripts/handover/chief-kit/"; cp "$HERE/../../lib/"*.sh "$KIT/scripts/lib/"
mkc s_kit_ok "$CW_HIM" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
KLINT="$KIT/scripts/handover/chief-kit/brief-lint.sh"
rc=0; bash "$KLINT" "$tmp/s_kit_ok.md" >/dev/null 2>&1 || rc=$?
[ "$rc" = 3 ] && ok "10b the lint copy with no classifier beside it is refused" || bad "10b missing classifier gave rc=$rc"
for code in 1 7 127; do
    printf 'import sys\nsys.exit(%s)\n' "$code" > "$KIT/scripts/handover/chief-kit/salus_marked.py"
    rc=0; bash "$KLINT" "$tmp/s_kit_ok.md" >/dev/null 2>&1 || rc=$?
    [ "$rc" = 3 ] && ok "10c a classifier that exits $code is refused, not read as not-marked" || bad "10c classifier exit $code gave rc=$rc"
done
printf 'raise RuntimeError("boom")\n' > "$KIT/scripts/handover/chief-kit/salus_marked.py"
rc=0; bash "$KLINT" "$tmp/s_kit_ok.md" >/dev/null 2>&1 || rc=$?
[ "$rc" = 3 ] && ok "10d a classifier that raises is refused" || bad "10d raising classifier gave rc=$rc"
printf 'import sys\nsys.exit(10)\n' > "$KIT/scripts/handover/chief-kit/salus_marked.py"
rc=0; bash "$KLINT" "$tmp/s_kit_ok.md" >/dev/null 2>&1 || rc=$?
[ "$rc" = 0 ] && ok "10e a classifier that answers no (10) passes a brief that carries the directive" || bad "10e answer-no classifier gave rc=$rc"

# A salus-marked brief names none of the search, anywhere, and says it searches nothing.
mkc s_salus_dir "$CW_SAL" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
mkc s_salus_both "$CW_SAL" '# brief' "$VAGUE" "$SALUS_LINE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
mkc s_salus_nowords "$CW_SAL" '# brief' "$VAGUE" '' '> **Contract:** y' "$RES"
mkc s_salus_nocontract "$CW_SAL" '# brief' "$VAGUE" "$SALUS_LINE" "$DIR_LINE" '' '> **Why:** x'
mkc s_salus_ran "$CW_SAL" '# brief' "$VAGUE" "$SALUS_LINE" "$DIR_LINE" '' '> **Contract:** y' "$RES" '- 10:00 LIVE — started'
mkc s_salus_graphify "$CW_SAL" '# brief' "$VAGUE" "$SALUS_LINE" 'Then run graphify query "x".' '' '> **Contract:** y' "$RES"
mkc s_salus_cflag "$CW_SAL" '# brief' "$VAGUE" "$SALUS_LINE" 'Try qmd query -c luna later.' '' '> **Contract:** y' "$RES"
expect_rc "10f a salus-marked brief that names the whole directive is refused" 3 "$tmp/s_salus_dir.md"
expect_rc "10g the words plus the commands are refused too" 3 "$tmp/s_salus_both.md"
expect_rc "10h a salus-marked brief without the words is refused" 1 "$tmp/s_salus_nowords.md"
expect_rc "10i a salus-marked doc with no Contract line is held to it too" 3 "$tmp/s_salus_nocontract.md"
expect_rc "10j a salus-marked doc that has run is held to it too" 3 "$tmp/s_salus_ran.md"
expect_rc "10k a graphify command in a salus-marked brief is refused" 3 "$tmp/s_salus_graphify.md"
expect_rc "10l a '-c luna' command in a salus-marked brief is refused" 3 "$tmp/s_salus_cflag.md"
err="$(bash "$LINT" "$tmp/s_salus_both.md" 2>&1 >/dev/null)"
{ grep -Fq 'salus-marked' <<< "$err" && ! grep -Fq 'worker-graph.sh' <<< "$err" && ! grep -Fq 'qmd-bounded.sh' <<< "$err"; } \
    && ok "10m the salus refusal states only the salus rule" || bad "10m salus refusal text: $err"

# --no-prior-art-check (the lint's --core-only) cannot clear the salus refusal or a classifier crash, and the launcher's
# refusal for either offers no flag. A python3 stand-in that fails only for salus_marked.py makes the classifier crash.
FAKEBIN="$tmp/fakebin"; mkdir -p "$FAKEBIN"; REAL_PY="$(command -v python3)"
printf '#!/bin/sh\ncase "$*" in *salus_marked.py*) exit 7 ;; esac\nexec %s "$@"\n' "$REAL_PY" > "$FAKEBIN/python3"; chmod +x "$FAKEBIN/python3"
rc=0; bash "$LINT" --core-only "$tmp/s_salus_both.md" >/dev/null 2>&1 || rc=$?
[ "$rc" = 3 ] && ok "10m2 --core-only still refuses a salus-marked brief that names a search" || bad "10m2 --core-only on a salus brief with the search rc=$rc"
rc=0; PATH="$FAKEBIN:$PATH" bash "$LINT" --core-only "$tmp/s_kit_ok.md" >/dev/null 2>&1 || rc=$?
[ "$rc" = 3 ] && ok "10m3 --core-only refuses when the classifier crashes" || bad "10m3 --core-only with a crashing classifier rc=$rc"
rc=0; out="$(run_worker "$tmp/s_salus_both.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -Fq 'salus-marked' <<< "$out" && ! grep -Fq 'no-prior-art-check' <<< "$out"; } \
    && ok "10m4 the launcher refuses a salus-marked brief with a search and names no flag" || bad "10m4 launcher salus refusal (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/s_salus_both.md" --profile worker-impl --no-prior-art-check)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -Fq 'salus-marked' <<< "$out" && ! grep -Fq 'no-prior-art-check' <<< "$out"; } \
    && ok "10m5 --no-prior-art-check does not clear the salus refusal" || bad "10m5 launcher salus refusal with the flag (rc=$rc): $out"
rc=0; out="$(PATH="$FAKEBIN:$PATH" run_worker "$tmp/s_kit_ok.md" --profile worker-impl --no-prior-art-check)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -Fq 'cannot classify' <<< "$out" && ! grep -Fq 'no-prior-art-check' <<< "$out"; } \
    && ok "10m6 a crashing classifier is refused by the launcher with the flag, and names no flag" || bad "10m6 launcher with a crashing classifier (rc=$rc): $out"

# A relative resume_cwd is resolved by the launcher against its own directory, so the salus check runs on it as written.
mkc s_rel_salus "." '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
mkc s_rel_salus_nc "." '# brief' "$VAGUE" "$DIR_LINE" '' '> **Why:** x'
rc=0; (cd "$CW_SAL" && bash "$LINT" --core-only "$tmp/s_rel_salus.md") >/dev/null 2>&1 || rc=$?
[ "$rc" = 3 ] && ok "10m7 --core-only refuses a relative resume_cwd that resolves into a salus-marked directory" || bad "10m7 --core-only relative salus rc=$rc"
rc=0; (cd "$CW_SAL" && bash "$LINT" --core-only "$tmp/s_rel_salus_nc.md") >/dev/null 2>&1 || rc=$?
[ "$rc" = 3 ] && ok "10m8 the same for a doc with no Contract line" || bad "10m8 relative salus, no Contract line, rc=$rc"
rc=0; out="$(cd "$CW_SAL" && run_worker "$tmp/s_rel_salus.md" --profile worker-impl --no-prior-art-check)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -Fq 'salus-marked' <<< "$out" && ! grep -Fq 'no-prior-art-check' <<< "$out"; } \
    && ok "10m9 the launcher with the flag refuses a relative salus resume_cwd and names no flag" || bad "10m9 launcher, relative salus, flag (rc=$rc): $out"
rc=0; out="$(cd "$CW_SAL" && run_worker "$tmp/s_rel_salus_nc.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -Fq 'salus-marked' <<< "$out" && ! grep -Fq 'no-prior-art-check' <<< "$out"; } \
    && ok "10m10 the launcher refuses a relative salus resume_cwd on a doc with no Contract line" || bad "10m10 launcher, relative salus, no Contract (rc=$rc): $out"
rc=0; (cd "$CW_HIM" && bash "$LINT" --core-only "$tmp/s_rel_salus.md") >/dev/null 2>&1 || rc=$?
[ "$rc" = 0 ] && ok "10m11 a relative resume_cwd that resolves outside any salus-marked directory still passes --core-only" || bad "10m11 relative non-salus --core-only rc=$rc"

# The lint reads resume_cwd with a copy of the launcher's parse: pin the two blocks together.
# shellcheck disable=SC2016  # the sed patterns match literal $ in the two scripts' text
parse_block() { # file lint|launcher: the resume_cwd parse, the launcher's names mapped to the lint's
    case "$2" in
        lint) sed -n '/^cwd="\$(awk/,/^case "\$cwd" in/p' "$1" ;;
        launcher) sed -n '/^_worker_rcwd="\$(awk/,/^case "\$_worker_rcwd" in/p' "$1" | sed 's/_worker_rcwd/cwd/g; s/"\$DOC"/"$doc"/' ;;
    esac
}
PB_LINT="$(parse_block "$LINT" lint)"; PB_LAUNCH="$(parse_block "$WORKER" launcher)"
{ [ "$(wc -l <<< "$PB_LINT")" -ge 8 ] && [ "$PB_LINT" = "$PB_LAUNCH" ]; } \
    && ok "10z the lint's resume_cwd parse is the launcher's, line for line" || bad "10z the two resume_cwd parses differ (lint $(wc -l <<< "$PB_LINT") lines, launcher $(wc -l <<< "$PB_LAUNCH")): $(diff <(echo "$PB_LINT") <(echo "$PB_LAUNCH") | head -5)"
sed 's/fm == 1 \&\&/fm >= 1 \&\&/' "$WORKER" > "$tmp/worker-mut1.sh"
sed 's/\\~|\\~\/\*/\\~/' "$WORKER" > "$tmp/worker-mut2.sh"
sed 's/_worker_rcwd#\\"/_worker_rcwd#x/' "$WORKER" > "$tmp/worker-mut3.sh"
for m in 1 2 3; do
    [ "$(parse_block "$tmp/worker-mut$m.sh" launcher)" != "$PB_LINT" ] && ok "10z$m a changed launcher parse (mutation $m) no longer matches the lint's" || bad "10z$m mutation $m of the launcher parse went unnoticed"
done

# A list line that is a comment, relative, or ~-based is read as such, and a git that is not on PATH reads a repo as marked.
H_C="$tmp/home-comment"; mkdir -p "$H_C/.config/claude-codex"; printf '# phi roots\nrelative/phi\n\n' > "$H_C/.config/claude-codex/phi-roots"
rc=0; (cd "$CW_HIM" && env HOME="$H_C" python3 -I "$HERE/salus_marked.py" salus "$CW_HIM") || rc=$?
[ "$rc" = 10 ] && ok "11a a comment or relative list line marks nothing" || bad "11a comment/relative list line rc=$rc (want 10)"
H_TL="$tmp/home-tilde-list"; mkdir -p "$H_TL/.config/claude-codex" "$H_TL/phi"
# shellcheck disable=SC2088  # the literal ~ is the list line under test
printf '~/phi\n' > "$H_TL/.config/claude-codex/phi-roots"
sal_rc "11b a ~/ list line is expanded against HOME" 0 "$H_TL" "$H_TL/phi"
NOGIT="$tmp/nogit-bin"; mkdir -p "$NOGIT"; ln -s "$REAL_PY" "$NOGIT/python3"
sal_rc "11c with no git on PATH a repo reads as marked" 0 "$H_NONE" "$CW_HIM" PATH="$NOGIT"
sal_rc "11d with no git on PATH a directory outside any repo is still not marked" 10 "$H_NONE" "$tmp/not-a-repo-at-all" PATH="$NOGIT"

# resume_cwd is read the way the launcher reads it, and a fresh worker brief must carry an absolute one.
mk_raw s_nocwd '---' 'description: Check the lint on a test brief' '---' '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
mk_raw s_relcwd '---' 'description: Check the lint on a test brief' 'resume_cwd: some/where' '---' '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
mk_raw s_bodycwd '---' 'description: Check the lint on a test brief' '---' '# brief' "$VAGUE" "$DIR_LINE" "resume_cwd: $CW_HIM" '' '> **Contract:** y' "$RES"
mk_raw s_nocwd_ran '---' 'description: Check the lint on a test brief' '---' '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES" '- 10:00 LIVE — started'
mk_raw s_quotedcwd '---' 'description: Check the lint on a test brief' "resume_cwd: \"$CW_SAL\"  " '---' '# brief' "$VAGUE" "$SALUS_LINE" '' '> **Contract:** y' "$RES"
mk_raw s_squotedcwd '---' 'description: Check the lint on a test brief' "resume_cwd: '$CW_SAL'" '---' '# brief' "$VAGUE" "$SALUS_LINE" '' '> **Contract:** y' "$RES"
H_T="$tmp/home-tilde"; mkdir -p "$H_T/proj"; : > "$H_T/proj/.salus"
mk_raw s_tildecwd '---' 'description: Check the lint on a test brief' 'resume_cwd: ~/proj' '---' '# brief' "$VAGUE" "$SALUS_LINE" '' '> **Contract:** y' "$RES"
expect_rc "10n a fresh worker brief with no resume_cwd is refused" 1 "$tmp/s_nocwd.md"
expect_rc "10o a relative resume_cwd is refused" 1 "$tmp/s_relcwd.md"
expect_rc "10p a resume_cwd line outside the front matter is not read" 1 "$tmp/s_bodycwd.md"
expect_rc "10q a doc that has run is not made to fail for a missing resume_cwd" 0 "$tmp/s_nocwd_ran.md"
expect_rc "10r a double-quoted resume_cwd with trailing spaces is read as the launcher reads it" 0 "$tmp/s_quotedcwd.md"
expect_rc "10s a single-quoted resume_cwd is read as the launcher reads it" 0 "$tmp/s_squotedcwd.md"
if [ "$tmp_in_repo" -eq 1 ]; then
    printf 'SKIP 10t (the suite tmp %s is inside a git repo, so ~/proj is not a directory in no repo)\n' "$tmp"
else
    rc=0; HOME="$H_T" bash "$LINT" "$tmp/s_tildecwd.md" >/dev/null 2>&1 || rc=$?
    [ "$rc" = 0 ] && ok "10t a ~/ resume_cwd is expanded against HOME" || bad "10t tilde resume_cwd rc=$rc"
fi

# A linked worktree outside a marked primary, a repo that holds a listed root, GIT_* in the env, a failing git.
GP="$tmp/primary-marked"; git init -q "$GP"; : > "$GP/.salus"
git -C "$GP" -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q --allow-empty -m init
git -C "$GP" worktree add -q "$tmp/outside-wt" -b outside-wt; mkdir -p "$tmp/outside-wt/sub"
sal_rc "10u a linked worktree outside a salus-marked primary reads as marked" 0 "$H_NONE" "$tmp/outside-wt"
sal_rc "10u2 a subdirectory of that worktree reads as marked" 0 "$H_NONE" "$tmp/outside-wt/sub"
sal_rc "10u3 a stray GIT_DIR in the environment does not hide the primary" 0 "$H_NONE" "$tmp/outside-wt" GIT_DIR="$CW_HIM/.git"
sal_rc "10u4 an unmarked repo in a GIT_DIR environment is still not marked" 10 "$H_NONE" "$CW_HIM" GIT_DIR="$GP/.git"
GB="$tmp/badgit"; mkdir -p "$GB/sub"; printf 'gitdir: /nonexistent/gitdir\n' > "$GB/.git"
sal_rc "10v a directory whose .git git cannot read reads as marked" 0 "$H_NONE" "$GB"
sal_rc "10v2 a subdirectory of it reads as marked" 0 "$H_NONE" "$GB/sub"
sal_rc "10v3 a directory with no .git at all is not marked" 10 "$H_NONE" "$tmp/not-a-repo-at-all"
sal_rc "10v4 a directory not made yet inside an unmarked repo is not marked" 10 "$H_NONE" "$CW_HIM/not/made/yet"
# The walk up the parent chain, with no git in play (a plain directory tree), and the same rows against a walk that stops at the directory itself.
MP="$tmp/marked-plain"; mkdir -p "$MP/a/b" "$tmp/marked-profile/a"; : > "$MP/.salus"; : > "$tmp/marked-profile/.salus-profile"
sal_rc "10v5 a .salus two levels up marks a directory below it" 0 "$H_NONE" "$MP/a/b"
sal_rc "10v6 a .salus-profile one level up marks a directory below it" 0 "$H_NONE" "$tmp/marked-profile/a"
mkdir -p "$tmp/walk-mut"; sed 's/^    return \[d\] + .*/    return [d]/' "$HERE/salus_marked.py" > "$tmp/walk-mut/salus_marked.py"
{ ! cmp -s "$HERE/salus_marked.py" "$tmp/walk-mut/salus_marked.py"; } && ok "10v7 the walk mutant differs from the classifier" || bad "10v7 the walk mutant did not apply"
rc=0; env HOME="$H_NONE" python3 -I "$tmp/walk-mut/salus_marked.py" salus "$MP/a/b" || rc=$?
[ "$rc" = 10 ] && ok "10v8 a walk that stops at the directory misses the marker two levels up (10v5 goes RED)" || bad "10v8 walk mutant rc=$rc (want 10)"
rc=0; env HOME="$H_NONE" python3 -I "$tmp/walk-mut/salus_marked.py" salus "$GB/sub" || rc=$?
[ "$rc" = 10 ] && ok "10v9 a walk that stops at the directory misses the .git one level up (10v2 goes RED)" || bad "10v9 walk mutant on .git rc=$rc (want 10)"
GR="$tmp/repo-with-root"; git init -q "$GR"; mkdir -p "$GR/src" "$GR/vault"
git -C "$GR" -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q --allow-empty -m init
git -C "$GR" worktree add -q "$tmp/gr-wt" -b gr-wt; mkdir -p "$tmp/gr-wt/src"
H_R="$tmp/home-holds-root"; mkdir -p "$H_R/.config/claude-codex"; printf '%s\n' "$GR/vault" > "$H_R/.config/claude-codex/phi-roots"
sal_rc "10w a repo that holds a listed root is marked from a directory beside the root" 0 "$H_R" "$GR/src"
mkc s_holds_dir "$tmp/gr-wt/src" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
mkc s_holds_words "$tmp/gr-wt/src" '# brief' "$VAGUE" "$SALUS_LINE" '' '> **Contract:** y' "$RES"
rc=0; HOME="$H_R" bash "$LINT" "$tmp/s_holds_dir.md" >/dev/null 2>&1 || rc=$?
[ "$rc" = 3 ] && ok "10w2 the lint refuses the directive there" || bad "10w2 lint on a repo holding a listed root rc=$rc"
rc=0; HOME="$H_R" bash "$LINT" "$tmp/s_holds_words.md" >/dev/null 2>&1 || rc=$?
[ "$rc" = 0 ] && ok "10w3 the lint accepts the salus words there" || bad "10w3 lint on a repo holding a listed root rc=$rc"

# Every list the lanes read: claude-codex's egress-denylist, and claude-glm's directory from CLAUDE_GLM_CONFIG_DIR.
H_D="$tmp/home-codex-deny"; mkdir -p "$H_D/.config/claude-codex"; printf '%s\n' "$CW_HIM" > "$H_D/.config/claude-codex/egress-denylist"
sal_rc "10x a claude-codex egress-denylist root reads as marked" 0 "$H_D" "$CW_HIM"
G_D="$tmp/glm-dir"; mkdir -p "$G_D"; printf '%s\n' "$CW_HIM" > "$G_D/phi-roots"
sal_rc "10y CLAUDE_GLM_CONFIG_DIR is read for phi-roots" 0 "$H_NONE" "$CW_HIM" CLAUDE_GLM_CONFIG_DIR="$G_D"
G_E="$tmp/glm-dir-empty"; mkdir -p "$G_E"
H_G="$tmp/home-glm-default"; mkdir -p "$H_G/.config/claude-glm"; printf '%s\n' "$CW_HIM" > "$H_G/.config/claude-glm/phi-roots"
sal_rc "10y2 CLAUDE_GLM_CONFIG_DIR replaces the default claude-glm directory" 10 "$H_G" "$CW_HIM" CLAUDE_GLM_CONFIG_DIR="$G_E"
sal_rc "10y3 with it unset the default claude-glm directory is read" 0 "$H_G" "$CW_HIM"
expect_rc "9q a directive with an empty quoted query is refused" 1 "$tmp/s_emptyq.md"
expect_rc "9r a directive with an empty quoted symbol is refused" 1 "$tmp/s_emptysym.md"
expect_rc "9q2 a directive with a blank (whitespace-only) quoted query is refused" 1 "$tmp/s_blankq.md"
expect_rc "9r2 a directive with a blank (whitespace-only) quoted symbol is refused" 1 "$tmp/s_blanksym.md"
expect_rc "9r3 a graph lookup with no quoted argument at all is refused" 1 "$tmp/s_noarg.md"
err="$(bash "$LINT" "$tmp/s_topic.md" 2>&1 >/dev/null)"
grep -Fq 'placeholder' <<< "$err" && ok "9o2 the placeholder refusal says placeholder" || bad "9o2 refusal text: $err"
rc=0; out="$(run_worker "$tmp/s_vague.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -ne 0 ] && grep -Fq 'graph-qmd:' <<< "$out"; } && ok "9i the launcher refuses it too" || bad "9i launcher on a brief with no directive (rc=$rc): $out"
for t in qmd-bounded.sh worker-graph.sh 'graph-qmd:' '-c jira-himmel' '-c luna'; do
    grep -Fq -- "$t" "$tmp/filled_worker.md" && ok "9j the worker brief template carries $t" || bad "9j the worker brief template lacks $t"
done

# bash 3.2 (macOS) finds the end of a $( ... ) by counting raw quotes and parentheses and knows nothing of a heredoc
# or a comment, so one apostrophe in a comment inside the core-gate python heredoc ran the substitution on past its real end.
# Emulate that count and require it to end where the block does, on the line that starts with the closing parenthesis.
# The heredoc is a statement of its own, not inside a $( ... ), for the same reason.
rc=0; python3 -I - "$LINT" > "$tmp/m32.out" 2>&1 <<'PY' || rc=$?
import sys
lines = open(sys.argv[1], encoding='utf-8').read().split('\n')
start = next(n for n, l in enumerate(lines, 1) if l.startswith('    core_err="$(python3'))
real = next(n for n in range(start + 1, len(lines) + 1) if lines[n - 1].startswith(')"'))
i = lines[start - 1].index('$(') + 2
depth, quote, ln = 1, None, start
while True:
    s = lines[ln - 1]
    while i < len(s):
        c = s[i]
        if quote:
            if quote == '"' and c == '\\':
                i += 1
            elif c == quote:
                quote = None
        elif c == '\\':
            i += 1
        elif c in '\'"`':
            quote = c
        elif c == '(':
            depth += 1
        elif c == ')':
            depth -= 1
            if depth == 0:
                print('line %d (real end line %d)' % (ln, real))
                sys.exit(0 if ln == real else 1)
        i += 1
    i, ln = 0, ln + 1
PY
out="$(cat "$tmp/m32.out")"
[ "$rc" = 0 ] && ok "11a the core-gate command substitution ends where bash 3.2 counts it to end ($out)" || bad "11a bash 3.2 would end the core-gate command substitution early: $out"

# 12. The front matter must parse as YAML: a fresh brief whose block does not parse, repeats a key or wraps a quoted
#     value is refused (exit 3, with and without --core-only), two last lines name the fault and the fix, and every
#     refusal counts itself in front-matter-refusals.jsonl beside the brief. A doc that has run, a lone session_ids:
#     line, and a missing PyYAML never refuse.
mkfm() { # name front-matter-lines...: a fresh brief that passes every other check
    local n="$1"; shift
    mk_raw "$n" '---' "$@" '---' '# brief' '> **Prior art:** none found (qmd -c jira-himmel "x")' "$DIR_LINE" '' '> **Contract:** y' '## Results (newest at the bottom)'
}
fm_tail() { # lint args... : the lint's last two stderr lines
    bash "$LINT" "$@" 2>&1 >/dev/null | tail -n 2
}
fm_rows() { # doc: how many refusal rows sit beside it
    local f; f="$(dirname "$1")/front-matter-refusals.jsonl"
    if [ -f "$f" ]; then wc -l < "$f" | tr -d ' '; else echo 0; fi
}
RC="resume_cwd: $CW_HIM"
SID='session_ids:,11111111-1111-4111-8111-111111111111'
mkfm fm_colon "$RC" 'description: a: b' 'template_version: 3'
rm -f "$tmp/front-matter-refusals.jsonl"
rc=0; t2="$(fm_tail "$tmp/fm_colon.md")"; bash "$LINT" "$tmp/fm_colon.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] && ok "12a an unquoted colon in the description is exit 3" || bad "12a unquoted colon description (rc=$rc)"
[ "$(sed -n 1p <<< "$t2" | cut -d: -f1-2)" = "$tmp/fm_colon.md:3" ] && ok "12b line one of the refusal names the doc and the line" || bad "12b refusal line one: $(sed -n 1p <<< "$t2")"
[ "$(sed -n 2p <<< "$t2")" = 'replace lines 3-3 with: description: "a: b"' ] && ok "12c line two is the replacement line" || bad "12c refusal line two: $(sed -n 2p <<< "$t2")"
[ "$(fm_rows "$tmp/fm_colon.md")" = 2 ] && ok "12d each refusal appends one row beside the brief" || bad "12d refusal rows: $(fm_rows "$tmp/fm_colon.md")"
rc=0; bash "$LINT" --core-only "$tmp/fm_colon.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] && ok "12e --core-only does not clear the refusal" || bad "12e --core-only (rc=$rc)"
mkfm fm_dupstatus "$RC" 'description: ok' 'status: a' 'status: b'
t2="$(fm_tail "$tmp/fm_dupstatus.md")"; rc=0; bash "$LINT" "$tmp/fm_dupstatus.md" >/dev/null 2>&1 || rc=$?
{ [ "$rc" -eq 3 ] && grep -q ':5:.*status' <<< "$t2" && ! grep -q 'replace lines' <<< "$t2"; } && ok "12f a repeated key is exit 3, names line and key, no replacement" || bad "12f repeated status (rc=$rc): $t2"
mkfm fm_dupdesc "$RC" 'description: one' 'description: two'
t2="$(fm_tail "$tmp/fm_dupdesc.md")"; rc=0; bash "$LINT" "$tmp/fm_dupdesc.md" >/dev/null 2>&1 || rc=$?
{ [ "$rc" -eq 3 ] && ! grep -q 'replace lines' <<< "$t2" && grep -q 'double-quote' <<< "$t2"; } && ok "12g two description lines are exit 3 with the generic fix" || bad "12g repeated description (rc=$rc): $t2"
mkfm fm_wrap0 "$RC" 'description: "Fix this' 'thing now"'
t2="$(fm_tail "$tmp/fm_wrap0.md")"; rc=0; bash "$LINT" "$tmp/fm_wrap0.md" >/dev/null 2>&1 || rc=$?
{ [ "$rc" -eq 3 ] && [ "$(sed -n 2p <<< "$t2")" = 'replace lines 3-4 with: description: "Fix this thing now"' ]; } && ok "12h a quoted value wrapped at column 0 is exit 3 and folds" || bad "12h column-0 wrap (rc=$rc): $t2"
mkfm fm_wrapind "$RC" 'description: "Fix this' '  thing now"'
t2="$(fm_tail "$tmp/fm_wrapind.md")"; rc=0; bash "$LINT" "$tmp/fm_wrapind.md" >/dev/null 2>&1 || rc=$?
{ [ "$rc" -eq 3 ] && [ "$(sed -n 2p <<< "$t2")" = 'replace lines 3-4 with: description: "Fix this thing now"' ]; } && ok "12i an indented wrapped quoted value is exit 3 and folds" || bad "12i indented wrap (rc=$rc): $t2"
mkfm fm_wrapkey "$RC" 'description: "Fix: a' 'second: line"' 'template_version: 3'
t2="$(fm_tail "$tmp/fm_wrapkey.md")"; fix="$(sed -n 2p <<< "$t2")"
printf '%s\n' "$(sed -n 1,2p "$tmp/fm_wrapkey.md")" "${fix#*with: }" "$(sed -n '5,$p' "$tmp/fm_wrapkey.md")" > "$tmp/fm_wrapkey_fixed.md"
keys="$(python3 -I -c 'import sys,yaml; t=open(sys.argv[1]).read().split("\n---\n")[0].lstrip("-\n"); print(" ".join(sorted(yaml.safe_load(t))))' "$tmp/fm_wrapkey_fixed.md" 2>&1)"
{ [ "$(sed -n 2p <<< "$t2" | cut -c1-23)" = 'replace lines 3-4 with:' ] && [ "$keys" = 'description resume_cwd template_version' ]; } && ok "12j a wrapped value holding a key shape gets a range over both lines, and pasting it leaves no second key" || bad "12j wrapped key shape: $t2 keys=[$keys]"
mkfm fm_sid_bad "$RC" 'description: a: b' "$SID"
rc=0; bash "$LINT" "$tmp/fm_sid_bad.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 3 ] && ok "12k a bad description beside session_ids:,<uuid> is exit 3" || bad "12k bad description beside the id (rc=$rc)"
# controls: each of these must pass
mkfm fm_good "$RC" 'description: "a plain description"' 'template_version: 3'
expect_rc "12l a valid brief passes" 0 "$tmp/fm_good.md"
mk_raw fm_colon_run '---' "$RC" 'description: a: b' '---' '# brief' '> **Prior art:** none found (qmd -c jira-himmel "x")' '## Results (newest at the bottom)' '- 10:00 LIVE — started'
expect_rc "12m the bad brief with a Results bullet passes (it has run)" 0 "$tmp/fm_colon_run.md"
mkfm fm_sid_only "$RC" 'description: "valid"' "$SID"
expect_rc "12n session_ids:,<uuid> with a valid description and no bullet passes (the writer heals it)" 0 "$tmp/fm_sid_only.md"
mkfm fm_oneline "$RC" 'description: "a: b"'
expect_rc "12o a one-line quoted a: b passes" 0 "$tmp/fm_oneline.md"
mkfm fm_merge "$RC" 'description: "merge keys"' 'base: &b' '  x: 1' 'child:' '  <<: *b' '  y: 2'
expect_rc "12p a merge key passes" 0 "$tmp/fm_merge.md"
mkfm fm_alias "$RC" 'description: "recursive alias"' 'a: &a' '  b: *a'
expect_rc "12q a recursive alias ends and passes" 0 "$tmp/fm_alias.md"
sed 's/$/\r/' "$tmp/fm_good.md" > "$tmp/fm_crlf.md"
expect_rc "12r a valid brief with CRLF line endings passes" 0 "$tmp/fm_crlf.md"
mk_raw fm_noclose '---' "$RC" 'description: a: b' '# brief' '> **Prior art:** none found (qmd -c jira-himmel "x")'
rc=0; bash "$LINT" "$tmp/fm_noclose.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 3 ] && ok "12s an opening --- with no close has no block, so it is not refused for its front matter" || bad "12s unclosed front matter was refused (rc=$rc)"
# no PyYAML: a python3 on PATH that runs with -S has no site-packages
mkdir -p "$tmp/nopy"; printf '#!/bin/sh\nexec %s -S "$@"\n' "$(command -v python3)" > "$tmp/nopy/python3"; chmod +x "$tmp/nopy/python3"
rc=0; out="$(PATH="$tmp/nopy:$PATH" bash "$LINT" "$tmp/fm_colon.md" 2>&1)" || rc=$?
{ [ "$rc" -eq 0 ] && grep -q "brief-lint: bypass=no-pyyaml $tmp/fm_colon.md" <<< "$out"; } && ok "12t without PyYAML the lint passes and prints bypass=no-pyyaml" || bad "12t no PyYAML (rc=$rc): $out"
# a refusal count that cannot be written is still a refusal with the same two lines
mkdir -p "$tmp/unw/front-matter-refusals.jsonl"; cp "$tmp/fm_colon.md" "$tmp/unw/fm_colon.md"
rc=0; t2="$(fm_tail "$tmp/unw/fm_colon.md")"; bash "$LINT" "$tmp/unw/fm_colon.md" >/dev/null 2>&1 || rc=$?
{ [ "$rc" -eq 3 ] && [ "$(sed -n 2p <<< "$t2")" = 'replace lines 3-3 with: description: "a: b"' ]; } && ok "12u an unwritable refusal count still refuses with the same two lines" || bad "12u unwritable count (rc=$rc): $t2"
# launcher: the refusal reaches the operator without the Prior art advice, and the flag does not clear it
rc=0; out="$(run_worker "$tmp/fm_colon.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -q 'replace lines 3-3' <<< "$out" && ! grep -q 'fill the Prior art line' <<< "$out"; } && ok "12v the launcher refuses a bad front matter without the Prior art advice" || bad "12v launcher refusal (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/fm_colon.md" --profile worker-impl --no-prior-art-check)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -q 'replace lines 3-3' <<< "$out"; } && ok "12w --no-prior-art-check does not clear the front-matter refusal" || bad "12w launcher with the flag (rc=$rc): $out"
rc=0; out="$(PATH="$tmp/nopy:$PATH" run_worker "$tmp/fm_colon.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -eq 0 ] && grep -q 'bypass=no-pyyaml' <<< "$out"; } && ok "12x bypass=no-pyyaml reaches the launcher's output" || bad "12x launcher without PyYAML (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/fm_good.md" --profile worker-impl)" || rc=$?
[ "$rc" -eq 0 ] && ok "12y a valid brief launches" || bad "12y valid brief (rc=$rc): $out"
rc=0; out="$(run_worker "$tmp/fm_good.md" --profile worker-impl --no-prior-art-check)" || rc=$?
[ "$rc" -eq 0 ] && ok "12z a valid brief launches with --no-prior-art-check" || bad "12z valid brief with the flag (rc=$rc): $out"

# shellcheck disable=SC2016  # the backticks are literal brief text
SHIP_Y='> 4. Ship: completes-ticket: yes; merge only on GO with `bash scripts/handover/merge-on-green.sh --jira-transition` (typed exactly so).'
# shellcheck disable=SC2016  # the backticks are literal brief text
SHIP_N='> 4. Ship: completes-ticket: no (leave the ticket In Progress after the merge); merge only on GO with `bash scripts/handover/merge-on-green.sh` (bare, without the Jira-transition flag).'
# shellcheck disable=SC2016  # the backticks are literal brief text
SHIP_NY='> 4. Ship: completes-ticket: no; merge only on GO with `bash scripts/handover/merge-on-green.sh --jira-transition` (typed exactly so).'
mkct() {
    local n="$1" h="$2" s="$3" extra=()
    [ "$h" = none ] || extra+=("> **Completes ticket:** $h")
    extra+=('> **Contract:**')
    [ "$s" = none ] || extra+=("$s")
    mk "$n" '# brief' '> **Prior art:** none found (qmd -c jira-himmel "ct")' "$DIR_LINE" '' "${extra[@]}"
}
mkct ct_hy_sy yes "$SHIP_Y"; expect_rc "13a header yes with a yes Ship step passes" 0 "$tmp/ct_hy_sy.md"
mkct ct_hn_sn no "$SHIP_N"; expect_rc "13b header no with a no Ship step passes" 0 "$tmp/ct_hn_sn.md"
mkct ct_hn_sy no "$SHIP_Y"; expect_rc "13c header no with a yes Ship step fails" 1 "$tmp/ct_hn_sy.md"
mkct ct_hy_sn yes "$SHIP_N"; expect_rc "13d header yes with a no Ship step fails" 1 "$tmp/ct_hy_sn.md"
mkct ct_hn_sny no "$SHIP_NY"; expect_rc "13e a no brief whose Ship step names --jira-transition fails" 1 "$tmp/ct_hn_sny.md"
mkct ct_hy_snospace yes '> 4. Ship: completes-ticket:no (leave the ticket In Progress after the merge); merge bare.'; expect_rc "13j a no Ship step written with no space after the colon still disagrees with a yes header" 1 "$tmp/ct_hy_snospace.md"
mkctd() {
    mk_raw "$1" '---' "description: \"$2\"" "resume_cwd: $CW_HIM" '---' '# brief' '> **Prior art:** none found (qmd -c jira-himmel "ct")' "$DIR_LINE" '' "> **Completes ticket:** $3" '> **Contract:**' "$4"
}
mkctd ct_dn_hy_sy 'Fix the thing. Completes ticket: no' yes "$SHIP_Y"; expect_rc "13k a description ending Completes ticket: no against a yes header and Ship step fails" 1 "$tmp/ct_dn_hy_sy.md"
mkctd ct_dn_hn_sn 'Fix the thing. Completes ticket: no' no "$SHIP_N"; expect_rc "13l a description, header and Ship step that all say no pass" 0 "$tmp/ct_dn_hn_sn.md"
mkctd ct_dy_hy_sy 'Fix the thing. Completes ticket: yes' yes "$SHIP_Y"; expect_rc "13m a description, header and Ship step that all say yes pass" 0 "$tmp/ct_dy_hy_sy.md"
mkctd ct_dn2_hy_sy 'Fix the thing. Completes ticket: no (the chief closes it)' yes "$SHIP_Y"; expect_rc "13n a description saying no with trailing prose against a yes header fails" 1 "$tmp/ct_dn2_hy_sy.md"
mkct ct_hn_only no none; expect_rc "13f a header with no Ship step passes" 0 "$tmp/ct_hn_only.md"
mkct ct_none_sn none "$SHIP_N"; expect_rc "13g a Ship step with no header passes" 0 "$tmp/ct_none_sn.md"
rc=0; err="$(bash "$LINT" "$tmp/ct_hn_sy.md" 2>&1 >/dev/null)" || rc=$?
case "$err" in *completes*) ok "13h the refusal names completes" ;; *) bad "13h the refusal does not name completes: $err" ;; esac
mkct ct_hy_sn_judge yes "$SHIP_N"
rc=0; bash "$LINT" --judge "$tmp/ct_hy_sn_judge.md" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] && ok "13i a judge brief is not held to the completes rule" || bad "13i judge brief rc=$rc"

# 14. A worker brief whose resume_cwd is inside a primary checkout is refused (exit 3, which no flag clears).
mk_prim() { # dir: a primary checkout on main holding one committed file `tracked`
    git init -q -b main "$1" && printf 'x\n' > "$1/tracked" && git -C "$1" add tracked \
        && git -C "$1" -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m base
}
CW_PRIM="$tmp/cwd-primary"; mk_prim "$CW_PRIM" || exit 1
mkdir -p "$CW_PRIM/scripts/handover/chief-kit"; : > "$CW_PRIM/scripts/handover/chief-kit/headed-arm-worker.sh"
CW_PRIM_P="$(cd -P "$CW_PRIM" && pwd -P)"
CW_APRIM="$tmp/cwd-adopted-primary"; git init -q "$CW_APRIM"
CW_SW="$tmp/cwd-single-writer"; mk_prim "$CW_SW" || exit 1; : > "$CW_SW/.single-writer"
mkdir -p "$tmp/plain"; printf 'x\n' > "$tmp/plain/tracked"
PRIM_L1="resume_cwd '$CW_PRIM' is inside the primary checkout $CW_PRIM_P (its .git is a directory and it has no .single-writer file)"
lint_run() { # args...: run the lint; its stderr lands in err, its rc in lint_rc
    lint_rc=0; err="$(bash "$LINT" "$@" 2>&1 >/dev/null)" || lint_rc=$?
}
mkc p_prim "$CW_PRIM" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
lint_run "$tmp/p_prim.md"
{ [ "$lint_rc" -eq 3 ] && [ "$(wc -l <<< "$err")" -eq 2 ] && grep -Fq "$PRIM_L1" <<< "$(sed -n 1p <<< "$err")" \
    && [ "$(sed -n 2p <<< "$err" | cut -c1-33)" = 'fix: give every worker a worktree' ] && grep -Fq 'worktree.sh new <type>/<slug> --no-prune' <<< "$(sed -n 2p <<< "$err")"; } \
    && ok "14a a worker brief whose resume_cwd is a primary checkout is refused, exit 3, in two lines" || bad "14a primary resume_cwd (rc=$lint_rc): $err"
lint_run --core-only "$tmp/p_prim.md"
{ [ "$lint_rc" -eq 3 ] && grep -Fq "$PRIM_L1" <<< "$err"; } && ok "14b --core-only does not clear it" || bad "14b --core-only on a primary resume_cwd (rc=$lint_rc): $err"
rc=0; out="$(run_worker "$tmp/p_prim.md" --profile worker-impl --no-prior-art-check)" || rc=$?
{ [ "$rc" -eq 2 ] && grep -Fq 'primary checkout' <<< "$out" && ! grep -Fq 'no-prior-art-check' <<< "$out"; } \
    && ok "14c the launcher with --no-prior-art-check refuses it and names no flag" || bad "14c launcher on a primary resume_cwd (rc=$rc): $out"
mkc p_prim_sub "$CW_PRIM/scripts" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
lint_run "$tmp/p_prim_sub.md"
{ [ "$lint_rc" -eq 3 ] && grep -Fq "is inside the primary checkout $CW_PRIM_P (" <<< "$err"; } && ok "14d a subdirectory of a primary checkout is refused, naming the root" || bad "14d primary subdirectory (rc=$lint_rc): $err"
ln -s "$CW_PRIM" "$tmp/prim-link"
mkc p_prim_link "$tmp/prim-link" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
lint_run "$tmp/p_prim_link.md"
{ [ "$lint_rc" -eq 3 ] && grep -Fq "is inside the primary checkout $CW_PRIM_P (" <<< "$err"; } && ok "14e a symlink to a primary checkout is refused, naming the real root" || bad "14e symlinked primary (rc=$lint_rc): $err"
mkc p_prim_rel "." '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
rc=0; (cd "$CW_PRIM" && bash "$LINT" --core-only "$tmp/p_prim_rel.md") >/dev/null 2>&1 || rc=$?
[ "$rc" = 3 ] && ok "14f a relative resume_cwd that resolves into a primary checkout is refused under --core-only" || bad "14f relative primary resume_cwd rc=$rc"
mkc p_prim_ran "$CW_PRIM" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES" '- 10:00 LIVE — started'
expect_rc "14g a resumed worker doc in a primary checkout is refused too" 3 "$tmp/p_prim_ran.md"
mkc p_aprim "$CW_APRIM" '# brief' "$VAGUE" "$ADAPTER_LINE" '' '> **Contract:** y' "$RES"
expect_rc "14h an adopted repo's primary checkout is refused" 3 "$tmp/p_aprim.md"
i_skip=""; s_root="$(cd -P "$tmp" && pwd -P)/"; h_root="$(cd -P "$HOME" 2>/dev/null && pwd -P)"
case "$s_root" in */claude-"$(id -u)"/*/*/scratchpad/*|"$h_root"/.himmel/scratch/*) i_skip="the suite tmp $tmp sits where the guard exempts a scratch clone" ;; esac
[ "$tmp_in_repo" -eq 1 ] && i_skip="the suite tmp $tmp is inside a git repo"
if [ -n "$i_skip" ]; then
    printf 'SKIP 14i (%s)\n' "$i_skip"
else
    i_bad=""; n=0
    for D in "$CW_PRIM" "$CW_HIM" "$tmp/plain" "$CW_SW"; do
        n=$((n + 1)); mkc "p_agree$n" "$D" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
        l_rc=0; bash "$LINT" "$tmp/p_agree$n.md" >/dev/null 2>&1 || l_rc=$?
        g_rc=0; (unset EDIT_ON_MAIN_OK; . "$HERE/../../guardrails/lib.sh"; main_checkout_verdict "$(cd -P "$D" && pwd -P)/tracked" >/dev/null) || g_rc=$?
        g_deny=0; { [ "$g_rc" -eq 1 ] || [ "$g_rc" -eq 2 ]; } && g_deny=1
        l_deny=0; [ "$l_rc" -eq 3 ] && l_deny=1
        [ "$g_deny" -eq "$l_deny" ] || i_bad="$i_bad $D(lint=$l_rc guard=$g_rc)"
    done
    [ -z "$i_bad" ] && ok "14i the lint refuses exactly where main_checkout_verdict refuses a write to the tracked file" || bad "14i lint and guard disagree:$i_bad"
fi
mkdir -p "$CW_PRIM/.claude/worktrees/fix+gone"
mkc p_gone "$CW_PRIM/.claude/worktrees/fix+gone" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
lint_run "$tmp/p_gone.md"
{ [ "$lint_rc" -eq 3 ] && grep -Fq "is inside the primary checkout $CW_PRIM_P (" <<< "$err"; } && ok "14j a leftover worktree directory that is no longer a worktree is refused as the primary" || bad "14j leftover worktree directory (rc=$lint_rc): $err"
if [ "$(id -u)" -eq 0 ]; then
    printf 'SKIP 14k (root ignores the directory mode)\n'
elif [ "$tmp_in_repo" -eq 1 ]; then
    printf 'SKIP 14k (the suite tmp %s is inside a git repo, so the salus refusal fires first)\n' "$tmp"
else
    NX="$tmp/noexec"; mkdir -p "$NX"
    mkc p_noexec "$NX" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
    chmod a-x "$NX"; lint_run "$tmp/p_noexec.md"; chmod u+x "$NX"
    { [ "$lint_rc" -eq 3 ] && grep -Fq 'salus_marked.py primary exited 1' <<< "$err"; } && ok "14k a resume_cwd without search permission cannot be classified and is refused" || bad "14k no-search directory (rc=$lint_rc): $err"
fi
{ [ -f "$CW_HIM/.git" ] && bash "$LINT" "$tmp/filled.md" >/dev/null 2>&1; } && ok "14N1 the 2a brief passes with its resume_cwd a linked worktree" || bad "14N1 the 2a brief on a linked worktree"
CW_SALP="$tmp/cwd-salus-primary"; git init -q "$CW_SALP"; : > "$CW_SALP/.salus"
mkc p_salp "$CW_SALP" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
lint_run "$tmp/p_salp.md"
{ [ "$lint_rc" -eq 3 ] && grep -Fq 'is salus-marked' <<< "$err" && ! grep -Fq 'primary checkout' <<< "$err"; } && ok "14N2 a salus-marked primary that names a search gets the salus refusal, not the primary one" || bad "14N2 salus primary (rc=$lint_rc): $err"
if [ "$tmp_in_repo" -eq 1 ]; then
    printf 'SKIP 14N3 (the suite tmp %s is inside a git repo)\n' "$tmp"
else
    mkc p_plain "$tmp/plain" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
    expect_rc "14N3 a plain directory in no repo passes" 0 "$tmp/p_plain.md"
fi
mkc p_unmade "$CW_PRIM/.claude/worktrees/fix+x" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
expect_rc "14N4 a worktree path not made yet under a primary passes (the launcher's shape check owns it)" 0 "$tmp/p_unmade.md"
mkc p_sw "$CW_SW" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Contract:** y' "$RES"
expect_rc "14N5 a primary holding a .single-writer file passes" 0 "$tmp/p_sw.md"
rc=0; bash "$LINT" --judge "$tmp/p_prim.md" >/dev/null 2>&1 || rc=$?
[ "$rc" = 0 ] && ok "14N6a a judge brief is not held to it" || bad "14N6a --judge on a primary resume_cwd rc=$rc"
mkc p_prim_nc "$CW_PRIM" '# brief' "$VAGUE" "$DIR_LINE" '' '> **Why:** x'
expect_rc "14N6b a doc with no Contract line (the lane canary) is not held to it" 0 "$tmp/p_prim_nc.md"
{ [ -f "$CW_ADP/.git" ] && bash "$LINT" "$tmp/s_adapter.md" >/dev/null 2>&1; } && ok "14N7 the 9t adopter brief passes with its resume_cwd a linked worktree" || bad "14N7 the 9t adopter brief on a linked worktree"
git init -q --separate-git-dir "$tmp/sep.git" "$tmp/sepwt"
mkc p_sep "$tmp/sepwt" '# brief' "$VAGUE" "$ADAPTER_LINE" '' '> **Contract:** y' "$RES"
expect_rc "14N8 a separate-git-dir checkout (its .git a file) passes" 0 "$tmp/p_sep.md"
FAKEBIN_P="$tmp/fakebin-primary"; mkdir -p "$FAKEBIN_P"
printf '#!/bin/sh\ncase "$*" in *"salus_marked.py primary"*) exit 7 ;; esac\nexec %s "$@"\n' "$REAL_PY" > "$FAKEBIN_P/python3"; chmod +x "$FAKEBIN_P/python3"
lint_rc=0; err="$(PATH="$FAKEBIN_P:$PATH" bash "$LINT" "$tmp/p_prim.md" 2>&1 >/dev/null)" || lint_rc=$?
{ [ "$lint_rc" -eq 3 ] && grep -Fq 'salus_marked.py primary exited 7' <<< "$err"; } && ok "14N9 a primary classifier that crashes is refused, naming it" || bad "14N9 crashing primary classifier (rc=$lint_rc): $err"

KITROOT="$(cd "$HERE/../../.." && pwd)"
gw_cmd() {
    python3 -I -c 'import json,sys
l="\"$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js\""
m=sys.argv[1]
print(json.dumps("if [ -f \"$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh\" ]; then command -p sh \"$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh\" %s %s; else node %s %s; fi" % (l, m, l, m)))' "$1"
}
gw_settings() {
    printf '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":%s}]}],"SessionStart":[{"hooks":[{"type":"command","command":%s}]}]}}\n' \
        "$2" "$(gw_cmd '"$CLAUDE_PROJECT_DIR/scripts/hooks/start-s.sh"')" > "$1/.claude/settings.json"
}
mk_gw() {
    mk_wt "$1" || return 1
    mkdir -p "$1/.claude" "$1/scripts/hooks" "$1/scripts/lib" "$1/scripts/handover/chief-kit"
    : > "$1/scripts/handover/chief-kit/headed-arm-worker.sh"
    printf '. "$(dirname "$0")/../lib/g-lib.sh"\n' > "$1/scripts/hooks/guard-g.sh"
    printf '. "$(dirname "$0")/../lib/s-lib.sh"\n' > "$1/scripts/hooks/start-s.sh"
    local l; for l in g-lib s-lib other; do printf '# %s\n' "$l" > "$1/scripts/lib/$l.sh"; done
    gw_settings "$1" "$(gw_cmd '"$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"
}
mk_g() {
    mkc "$1" "${3:-$CW_G}" '# brief' "$VAGUE" "$DIR_LINE" '' "> **Writes:** $2" '> **Contract:** y' "$RES"
}
G_LINT="$LINT"
lint_g() {
    local b="$1"; shift
    lint_rc=0; err="$(HIMMEL_HOOK_INTEGRITY_BYPASS_OK="$b" HANDOVER_DIR="$tmp" bash "$G_LINT" "$@" 2>&1 >/dev/null)" || lint_rc=$?
}
g_line1() { grep -F 'launch with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1' <<< "$err" | head -n 1; }
g_refused() {
    local label="$1" doc="$2" l1 n; shift 2
    l1="$(g_line1)"
    if [ "$lint_rc" -eq 3 ] && [[ "$l1" == "brief-lint: $doc: launch with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1"* ]] \
        && grep -q '^fix: ' <<< "$(grep -F -A1 'launch with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1' <<< "$err" | tail -n 1)"; then
        for n in "$@"; do [[ "$l1" == *"$n"* ]] || { bad "$label (line 1 lacks '$n'): $l1"; return; }; done
        ok "$label"
    else bad "$label (rc=$lint_rc): $err"; fi
}
g_passed() {
    if [ "$lint_rc" -eq 0 ] && ! grep -Fq 'guard-lib' <<< "$err"; then ok "$1"; else bad "$1 (rc=$lint_rc): $err"; fi
}
g_err3() {
    if [ "$lint_rc" -eq 3 ] && grep -Fq -- "$2" <<< "$err"; then ok "$1"; else bad "$1 (rc=$lint_rc): $err"; fi
}
CW_G="$tmp/cwd-guard"; mk_gw "$CW_G" || exit 1
mk_g g_ctl 'docs/x.md'; lint_g '' "$tmp/g_ctl.md"; g_passed "15.0 control: the fixture brief with a docs Writes line passes"
mk_g g1 'scripts/lib/g-lib.sh'
lint_g '' "$tmp/g1.md"; g_refused "G1 a sourced lib with no bypass is refused, naming the lib and its guard" "$tmp/g1.md" 'scripts/lib/g-lib.sh (run by scripts/hooks/guard-g.sh)'
lint_g 1 "$tmp/g1.md"; [ "$lint_rc" -eq 0 ] && ok "G2 the bypass 1 passes" || bad "G2 bypass 1 (rc=$lint_rc): $err"
grep -Fq 'guard-lib bypass=hook-integrity' <<< "$err" && ok "G2h the pass says guard-lib bypass=hook-integrity" || bad "G2h no bypass line: $err"
lint_g true "$tmp/g1.md"; g_refused "G2b the value true is not 1" "$tmp/g1.md" 'scripts/lib/g-lib.sh'
mk_g g3 'scripts/lib/other.sh'; lint_g '' "$tmp/g3.md"; g_passed "G3 a lib no guard sources passes"
mk_g g4 'scripts/hooks/guard-g.sh'
lint_g '' "$tmp/g4.md"; g_refused "G4a a member script with no bypass is refused" "$tmp/g4.md" 'scripts/hooks/guard-g.sh'
lint_g 1 "$tmp/g4.md"; [ "$lint_rc" -eq 0 ] && ok "G4b and passes with the bypass" || bad "G4b (rc=$lint_rc): $err"
mk_g g5 'scripts/lib/'; lint_g '' "$tmp/g5.md"; g_refused "G5 a tree holding a closure file is refused" "$tmp/g5.md" 'scripts/lib/g-lib.sh'
mkdir -p "$CW_G/scripts/other"; mk_g g6 'scripts/other/'; lint_g '' "$tmp/g6.md"; g_passed "G6 a tree with no closure file passes"
lint_g '' --core-only "$tmp/g1.md"; g_refused "G7 --core-only does not clear it" "$tmp/g1.md" 'scripts/lib/g-lib.sh'
lint_g 1 --core-only "$tmp/g1.md"; [ "$lint_rc" -eq 0 ] && ok "G7.ctl --core-only with the bypass passes" || bad "G7.ctl (rc=$lint_rc): $err"
lint_g '' --judge "$tmp/g1.md"; g_passed "G8 a judge brief is not held to it"

CW_REAL="$tmp/cwd-real"; mk_wt "$CW_REAL" || exit 1
mkdir -p "$CW_REAL/.claude" "$CW_REAL/scripts/handover/chief-kit" "$CW_REAL/marketplace/plugins/himmel-ops"
: > "$CW_REAL/scripts/handover/chief-kit/headed-arm-worker.sh"
cp "$KITROOT/.claude/settings.json" "$CW_REAL/.claude/settings.json"
cp -R "$KITROOT/scripts/hooks" "$KITROOT/scripts/lib" "$KITROOT/scripts/guardrails" "$CW_REAL/scripts/"
cp -R "$KITROOT/marketplace/plugins/himmel-ops/hooks" "$CW_REAL/marketplace/plugins/himmel-ops/hooks"
mk_g g9 'scripts/lib/worker-tail-status.sh scripts/lib/canon-path.sh scripts/hooks/block-worker-write-fence.sh' "$CW_REAL"
lint_g '' "$tmp/g9.md"; g_refused "G9a the real wiring yields both sampled libs and a plugin-wired member" "$tmp/g9.md" 'scripts/lib/worker-tail-status.sh' 'scripts/lib/canon-path.sh' 'scripts/hooks/block-worker-write-fence.sh'
lint_g 1 "$tmp/g9.md"; [ "$lint_rc" -eq 0 ] && ok "G9b and passes with the bypass" || bad "G9b (rc=$lint_rc): $err"
mk_g g9c 'scripts/lib/no-such-lib.sh' "$CW_REAL"; lint_g '' "$tmp/g9c.md"; g_passed "G9.ctl a lib nothing sources passes on the same copy"
mk_g g21 'scripts/lib/session-lane.sh' "$CW_REAL"; lint_g '' "$tmp/g21.md"; g_passed "G21 a lib reached only through the single-mode watchdog passes"

mk_kit() {
    mkdir -p "$1/scripts/handover" "$1/scripts/hooks" "$1/marketplace/plugins/himmel-ops/hooks"
    cp -R "$HERE" "$1/scripts/handover/chief-kit"; cp -R "$HERE/../../lib" "$1/scripts/lib"; cp -R "$HERE/../../guardrails" "$1/scripts/guardrails"
    cp "$KITROOT/marketplace/plugins/himmel-ops/hooks/hooks.json" "$1/marketplace/plugins/himmel-ops/hooks/hooks.json"
    [ "$2" != resolver ] || cp "$KITROOT/scripts/hooks/hook-integrity.js" "$1/scripts/hooks/hook-integrity.js"
}
mk_kit "$tmp/kit15f" resolver
python3 -I - "$tmp/kit15f/marketplace/plugins/himmel-ops/hooks/hooks.json" <<'PY'
import json, sys
f = sys.argv[1]
d = json.load(open(f))
for groups in d['hooks'].values():
    for g in groups:
        g['hooks'] = [h for h in g.get('hooks', []) if 'block-worker-write-fence.sh' not in h.get('command', '')]
json.dump(d, open(f, 'w'))
PY
G_LINT="$tmp/kit15f/scripts/handover/chief-kit/brief-lint.sh"
lint_g '' "$tmp/g9.md"
{ [ "$lint_rc" -eq 3 ] && grep -Fq 'canon-path.sh' <<< "$err" && ! grep -Fq 'block-worker-write-fence.sh' <<< "$err"; } \
    && ok "G9.ctl2 without the plugin command the write fence is no longer named" || bad "G9.ctl2 (rc=$lint_rc): $err"
G_LINT="$LINT"

CW_G10="$tmp/cwd-g10"; mk_gw "$CW_G10" || exit 1; printf '{\n' > "$CW_G10/.claude/settings.json"
mk_g g10 'scripts/lib/g-lib.sh' "$CW_G10"; lint_g '' "$tmp/g10.md"; g_err3 "G10 unparsable settings.json refuses" 'cannot work out which files the pinned guards run'

CW_G11="$tmp/cwd-g11"; mk_gw "$CW_G11" || exit 1
printf "require('fs').writeFileSync(%s, 'ran');\nmodule.exports = {PIN_DIRS: [], sourcedClosure: () => ({libs: [], unresolved: []}), isWatchdogMember: () => false};\n" \
    "$(python3 -I -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$tmp/g11-ran")" > "$CW_G11/scripts/hooks/hook-integrity.js"
mk_g g11 'scripts/lib/g-lib.sh' "$CW_G11"; lint_g '' "$tmp/g11.md"; g_refused "G11 the refusal stands with a hostile worktree resolver" "$tmp/g11.md" 'scripts/lib/g-lib.sh'
[ ! -e "$tmp/g11-ran" ] && ok "G11b the worktree's hook-integrity.js never ran" || bad "G11b the worktree's resolver ran"

mkdir -p "$tmp/g12-root"
rc=0; out="$(HIMMEL_HOOK_INTEGRITY_BYPASS_OK='' HANDOVER_DIR="$tmp/g12-root" run_worker "$tmp/g1.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -ne 0 ] && grep -Fq 'launch with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1' <<< "$out"; } && ok "G12a the launcher refuses without the bypass" || bad "G12a (rc=$rc): $out"
rc=0; out="$(HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 HANDOVER_DIR="$tmp/g12-root" run_worker "$tmp/g1.md" --profile worker-impl)" || rc=$?
{ [ "$rc" -eq 0 ] && ! grep -Fq 'launch with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1' <<< "$out"; } && ok "G12b and does not with it" || bad "G12b (rc=$rc): $out"

mk_g g14a "$CW_G/scripts/lib/g-lib.sh"; lint_g '' "$tmp/g14a.md"; g_refused "G14a an absolute path under the worktree is refused" "$tmp/g14a.md" 'scripts/lib/g-lib.sh'
ln -s "$CW_G" "$tmp/g-link"
mk_g g14b "$tmp/g-link/scripts/lib/g-lib.sh" "$tmp/g-link"; lint_g '' "$tmp/g14b.md"; g_refused "G14b through a symlinked root and resume_cwd" "$tmp/g14b.md" 'scripts/lib/g-lib.sh'
mk_g g14c "$CW_G/scripts/lib/"; lint_g '' "$tmp/g14c.md"; g_refused "G14c an absolute tree under the worktree is refused" "$tmp/g14c.md" 'scripts/lib/g-lib.sh'

LONG="$tmp/$(printf 'a%.0s' {1..90})/$(printf 'b%.0s' {1..90})/$(printf 'c%.0s' {1..40})"; mkdir -p "$LONG"
mk_g g15 'scripts/lib/' "$CW_REAL"; mv "$tmp/g15.md" "$LONG/g15.md"
lint_g '' "$LONG/g15.md"; l1="$(g_line1)"
{ [ "$lint_rc" -eq 3 ] && [ "${#l1}" -gt 600 ] && [[ "${l1:0:600}" == *"else drop them from Writes"* ]] && [[ "$l1" =~ and\ [0-9]+\ more$ ]]; } \
    && ok "G15 the fix survives the 600-character cut and the list ends with 'and <n> more'" || bad "G15 (rc=$lint_rc len=${#l1}): $err"
lint_g 1 "$LONG/g15.md"; [ "$lint_rc" -eq 0 ] && ok "G15.ctl the same brief with the bypass passes" || bad "G15.ctl (rc=$lint_rc): $err"

cat > "$tmp/g16.py" <<'PY'
import re, sys
launcher, lint = open(sys.argv[1]).read(), open(sys.argv[2]).read()
m = re.search(r'NON_GATING_EVENTS = new Set\(\[([^\]]*)\]\)', launcher)
n = re.search(r'^\s*(?:local )?NON_LOCKOUT_EVENTS="([^"]*)"$', lint, re.M)
if not m or not n:
    sys.exit('no literal (launcher=%s lint=%s)' % (bool(m), bool(n)))
gating = set(re.findall(r"'([^']+)'", m.group(1)))
stderr_only = {'PostToolUse', 'PostToolUseFailure', 'SessionStart', 'SessionEnd', 'Notification', 'PermissionDenied'}
got = n.group(1).split()
if sorted(got) != sorted(gating | stderr_only):
    sys.exit('mismatch: %s' % sorted(set(got) ^ (gating | stderr_only)))
PY
g16_check() { python3 -I "$tmp/g16.py" "$1" "$HERE/brief-lint.sh" 2>&1; }
out="$(g16_check "$KITROOT/scripts/hooks/run-hook-with-bash.js")" && ok "G16 the lint's non-lockout events are the launcher's five plus the six stderr-only names" || bad "G16 $out"
sed "s/'PreCompact'\]);/'PreCompact', 'Extra']);/" "$KITROOT/scripts/hooks/run-hook-with-bash.js" > "$tmp/g16-add.js"
sed "s/'Stop', 'SubagentStop'/'SubagentStop'/" "$KITROOT/scripts/hooks/run-hook-with-bash.js" > "$tmp/g16-del.js"
g16_check "$tmp/g16-add.js" >/dev/null && bad "G16.ctl1 an added launcher name passed" || ok "G16.ctl1 an added launcher name fails the check"
g16_check "$tmp/g16-del.js" >/dev/null && bad "G16.ctl2 a removed launcher name passed" || ok "G16.ctl2 a removed launcher name fails the check"

mk_kit "$tmp/kit17" none; G_LINT="$tmp/kit17/scripts/handover/chief-kit/brief-lint.sh"
lint_g '' "$tmp/g1.md"; [ "$lint_rc" -eq 0 ] && ok "G17 a kit copy with no resolver passes" || bad "G17 (rc=$lint_rc): $err"
grep -Fq 'guard-lib skipped=no-resolver' <<< "$err" && ok "G17h and says guard-lib skipped=no-resolver" || bad "G17h no skip line: $err"
mk_kit "$tmp/kit18" resolver; printf 'raise RuntimeError("broken holds")\n' > "$tmp/kit18/scripts/handover/chief-kit/holds.py"
G_LINT="$tmp/kit18/scripts/handover/chief-kit/brief-lint.sh"
lint_g '' "$tmp/g1.md"; g_refused "G18 a broken holds.py falls back to the raw split" "$tmp/g1.md" 'scripts/lib/g-lib.sh'
lint_g '' "$tmp/g14a.md"; g_refused "G18b the fallback relativizes an absolute token" "$tmp/g14a.md" 'scripts/lib/g-lib.sh'
lint_g '' "$tmp/g3.md"; g_passed "G18.ctl the fallback passes an unrelated lib"
mk_kit "$tmp/kit23" none; printf 'throw new Error("boom");\n' > "$tmp/kit23/scripts/hooks/hook-integrity.js"
G_LINT="$tmp/kit23/scripts/handover/chief-kit/brief-lint.sh"
lint_g '' "$tmp/g1.md"; g_err3 "G23 a resolver that throws refuses" 'cannot work out which files the pinned guards run'
G_LINT="$LINT"

CW_G19="$tmp/cwd-g19"; mk_gw "$CW_G19" || exit 1
gw_settings "$CW_G19" "$(gw_cmd '"$CLAUDE_PROJECT_DIR"/scripts/hooks/guard-g.sh')"
mk_g g19 'scripts/lib/g-lib.sh' "$CW_G19"; lint_g '' "$tmp/g19.md"; g_err3 "G19 a quote closing before the slash is refused, not dropped" 'cannot read hook command'
mk_g g20 'scripts/lib/s-lib.sh'; lint_g '' "$tmp/g20.md"; g_passed "G20 a lib reached only from a SessionStart member passes"

g22() {
    local d="$tmp/cwd-$1"
    mk_gw "$d" || exit 1; gw_settings "$d" "$2"
    mk_g "$1" 'scripts/lib/g-lib.sh' "$d"; lint_g '' "$tmp/$1.md"
}
g22 g22a "$(gw_cmd 'scripts/hooks/guard-g.sh')"; g_err3 "G22a a relative member is refused" 'cannot read hook command'
g22 g22b "$(python3 -I -c 'import json; print(json.dumps("L=\"$CLAUDE_PROJECT_DIR/scripts/hooks/run-hook-with-bash.js\"; node \"$L\" \"$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh\""))')"
g_err3 "G22b a launcher path held in a variable (empty segment) is refused" 'cannot read hook command'
g22 g22c "$(gw_cmd '--lifecycle "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22c a lone --lifecycle is refused" 'cannot read hook command'
g22 g22e "$(gw_cmd '--bogus "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22e an unknown flag is refused" 'cannot read hook command'
g22 g22f "$(gw_cmd '--optional --fail-closed-when X "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22f --fail-closed-when without NAME=VALUE is refused" 'cannot read hook command'
g22 g22g "$(gw_cmd '--fail-closed-when A=1 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22g --fail-closed-when without --optional is refused" 'cannot read hook command'
g22 g22h "$(gw_cmd '--chain --optional "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22h --chain with --optional is refused" 'cannot read hook command'
g22 g22i "$(gw_cmd '--optional --fail-closed-when "A=1" "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_refused "G22i.ctl the plugin's quoted flag value is read, and the member after it" "$tmp/g22i.md" 'scripts/lib/g-lib.sh (run by scripts/hooks/guard-g.sh)'
g22 g22d "$(gw_cmd '"$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh" startup')"; g_refused "G22d an argument word after a single member is an argument" "$tmp/g22d.md" 'scripts/lib/g-lib.sh (run by scripts/hooks/guard-g.sh)'
g22 g22j "$(gw_cmd '--chain --entry-timeout-s=180 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_refused "G22j --chain --entry-timeout-s=180 is read, and the member after it" "$tmp/g22j.md" 'scripts/lib/g-lib.sh (run by scripts/hooks/guard-g.sh)'
g22 g22k "$(gw_cmd '--chain --entry-timeout-s=61 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_refused "G22k the declared ceiling's low bound 61 is read" "$tmp/g22k.md" 'scripts/lib/g-lib.sh (run by scripts/hooks/guard-g.sh)'
g22 g22l "$(gw_cmd '--chain --entry-timeout-s=600 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_refused "G22l the declared ceiling's high bound 600 is read" "$tmp/g22l.md" 'scripts/lib/g-lib.sh (run by scripts/hooks/guard-g.sh)'
g22 g22m "$(gw_cmd '--chain --entry-timeout-s=60 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22m a ceiling under 61 is refused" 'cannot read hook command'
g22 g22n "$(gw_cmd '--chain --entry-timeout-s=601 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22n a ceiling over 600 is refused" 'cannot read hook command'
g22 g22o "$(gw_cmd '--chain --entry-timeout-s=0180 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22o a leading-zero ceiling is refused" 'cannot read hook command'
g22 g22p "$(gw_cmd '--chain --entry-timeout-s=1e2 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22p a non-digit ceiling is refused" 'cannot read hook command'
g22 g22q "$(gw_cmd '--chain --entry-timeout-s 180 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22q a ceiling in a separate word is refused" 'cannot read hook command'
g22 g22r "$(gw_cmd '--chain --entry-timeout-s=180 --entry-timeout-s=180 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22r a repeated ceiling is refused" 'cannot read hook command'
g22 g22s "$(gw_cmd '--entry-timeout-s=180 --chain "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22s a ceiling before --chain is refused" 'cannot read hook command'
g22 g22t "$(gw_cmd '--entry-timeout-s=180 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22t a ceiling on a lone hook is refused" 'cannot read hook command'
g22 g22u "$(gw_cmd '--chain --lifecycle --entry-timeout-s=180 "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22u a ceiling after --lifecycle is refused" 'cannot read hook command'
g22 g22v "$(gw_cmd '--chain --entry-timeout-s=180 --lifecycle "$CLAUDE_PROJECT_DIR/scripts/hooks/guard-g.sh"')"; g_err3 "G22v a ceiling together with --lifecycle is refused" 'cannot read hook command'

CW_G26="$tmp/cwd-g26"; mk_gw "$CW_G26" || exit 1
rm -f "$CW_G26/scripts/hooks/guard-g.sh"; ln -s guard-g.sh "$CW_G26/scripts/hooks/guard-g.sh"
mk_g g26 'scripts/lib/g-lib.sh' "$CW_G26"; lint_g '' "$tmp/g26.md"; g_err3 "G26 a member that cannot be statted (a symlink loop) refuses, never read as missing" 'ELOOP'
grep -F 'ELOOP' <<< "$err" | grep -Fq 'guard-g.sh' && ok "G26b and names the looping member" || bad "G26b the refusal does not name guard-g.sh: $err"

NONODE="$tmp/nonode-bin"; mkdir -p "$NONODE"
for t in bash sh python3 git dirname basename awk tr sed grep cat wc head tail sort mktemp rm mkdir env readlink uname date cut find id; do
    p="$(command -v "$t")" && ln -sf "$p" "$NONODE/$t"
done
lint_rc=0; err="$(PATH="$NONODE" HIMMEL_HOOK_INTEGRITY_BYPASS_OK='' HANDOVER_DIR="$tmp" bash "$LINT" "$tmp/g1.md" 2>&1 >/dev/null)" || lint_rc=$?
g_err3 "G25 with no node on PATH the rule refuses" 'cannot work out which files the pinned guards run'
lint_rc=0; err="$(PATH="$NONODE" HIMMEL_HOOK_INTEGRITY_BYPASS_OK='' HANDOVER_DIR="$tmp" bash "$LINT" "$tmp/g_ctl.md" 2>&1 >/dev/null)" || lint_rc=$?
g_passed "G25.ctl on the same PATH a docs-only Writes line starts no node and passes"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
