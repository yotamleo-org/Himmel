#!/usr/bin/env bash
# Promise: critic-context-pack.sh names who calls what a diff changed and what the ticket promised, within its byte and caller budgets, never leaking a secret-like line.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/critic-context-pack.sh"
tmp="$(mktemp -d -t critic-ctx-pack-test.XXXXXX)" || exit 1
trap 'rm -rf "$tmp"' EXIT
# shellcheck source=scripts/lib/git-clean.sh
. "$HERE/../lib/git-clean.sh" || exit 1
git_env_scrub
fails=0

ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }
has() { case "$1" in *"$2"*) ok "$3" ;; *) bad "$3 (missing [$2] in: $1)" ;; esac; }
lacks() { case "$1" in *"$2"*) bad "$3 (found [$2])" ;; *) ok "$3" ;; esac; }

repo="$tmp/repo"
mkdir -p "$repo"
git -C "$repo" init -q -b main
git -C "$repo" config user.email t@example.invalid
git -C "$repo" config user.name t
git -C "$repo" config commit.gpgsign false

cat > "$repo/a.sh" <<'EOS'
compute_total() { echo 1; }
-dashfn() { echo 1; }
--bar() { echo 1; }
EOS
cat > "$repo/b.sh" <<'EOS'
. ./a.sh
compute_total
-dashfn
--bar
EOS
printf 'compute_total --token sk-abc123SECRET\n' > "$repo/c.sh"
printf 'compute_total %s\n' "ghs""_HIMMELFIXTURE_1234567_$(printf 'k%.0s' $(seq 1 45))-$(printf 'm.%.0s' $(seq 1 20))end" > "$repo/d.sh"
printf 'compute_total the ghs_ prefix\n' > "$repo/e.sh"
i=1
while [ "$i" -le 9 ]; do printf 'compute_total %s\n' "$i" > "$repo/many$i.sh"; i=$((i + 1)); done
git -C "$repo" add -A
git -C "$repo" commit -q -m base
cat > "$repo/a.sh" <<'EOS'
compute_total() { echo 2; }
-dashfn() { echo 2; }
--bar() { echo 2; }
EOS
git -C "$repo" commit -q -am head

printf 'DONE CRITERIA: compute_total returns 2 for every caller\n' > "$tmp/intent.txt"
JIRA_MARKER="$tmp/jira-called"
export JIRA_MARKER
cat > "$tmp/jira-fail" <<'EOS'
#!/usr/bin/env bash
echo called > "$JIRA_MARKER"
exit 1
EOS
cat > "$tmp/jira-ok" <<'EOS'
#!/usr/bin/env bash
echo "JIRA INTENT for $1: dashes stay literal"
EOS
chmod +x "$tmp/jira-fail" "$tmp/jira-ok"
cat > "$tmp/pr-body.md" <<'EOS'
## Summary
unrelated words
## What
PR-BODY-WHAT the callers get a pack
## DoD
PR-BODY-DOD pack is bounded
## Notes
PR-BODY-NOTES not extracted
EOS

run() { bash "$SCRIPT" --repo "$repo" --base HEAD~1 --head HEAD "$@" 2>"$tmp/err"; }

out="$(run --intent-file "$tmp/intent.txt" --jira-cmd "$tmp/jira-fail" --ticket TICKET)"
has "$out" "## Ticket Intent" "two-file fixture: the intent section is present"
has "$out" "## External Callers" "two-file fixture: the callers section is present"
has "$out" "b.sh:2: compute_total" "two-file fixture: file B's call of the changed function is cited"
lacks "$out" "- a.sh:" "two-file fixture: the diff's own file is never a caller"
has "$out" "DONE CRITERIA: compute_total returns 2" "intent-file tier: the done criteria appear"
if [ -e "$JIRA_MARKER" ]; then bad "intent-file tier: the Jira shim was called"; else ok "intent-file tier: Jira never called"; fi

out="$(run --jira-cmd "$tmp/jira-ok" --ticket TICKET --pr-body-file "$tmp/pr-body.md")"
has "$out" "JIRA INTENT for TICKET" "jira tier: the Jira text is the intent"
lacks "$out" "PR-BODY-WHAT" "jira tier: the PR body is not read"

out="$(run --jira-cmd "$tmp/jira-fail" --ticket TICKET --pr-body-file "$tmp/pr-body.md")"
if [ -e "$JIRA_MARKER" ]; then ok "pr-body tier: a failing Jira was tried"; else bad "pr-body tier: Jira not tried"; fi
has "$out" "PR-BODY-WHAT" "pr-body tier: the What section"
has "$out" "PR-BODY-DOD" "pr-body tier: the DoD section"
lacks "$out" "PR-BODY-NOTES" "pr-body tier: other sections are left out"

out="$(run)"
has "$out" "no ticket intent available" "fallback tier: the literal line"

out="$(run --intent-file "$tmp/no-such-file" --pr-body-file "$tmp/pr-body.md")"
has "$out" "PR-BODY-WHAT" "an unreadable intent file falls through to the PR body"

out="$(run --max-callers 20)"
has "$out" "### \`-dashfn\`" "dash name: -dashfn is a symbol"
has "$out" "### \`--bar\`" "dash name: --bar is a symbol"
has "$out" "b.sh:3: -dashfn" "dash name: -dashfn found as a fixed string"
has "$out" "b.sh:4: --bar" "dash name: --bar found as a fixed string"
lacks "$(cat "$tmp/err")" "unknown option" "dash name: git never took a symbol for a flag"

lacks "$out" "sk-abc123SECRET" "secret: the secret-like caller line is not printed"
has "$out" "[redacted: secret-like line]" "secret: the line is replaced"
lacks "$out" "ghs_HIMMELFIXTURE" "secret: a caller line with a long GitHub App token is not printed"
has "$out" "compute_total the ghs_ prefix" "secret: a caller line with the ghs_ prefix alone stays"

out="$(run --max-callers 3)"
n="$(printf '%s\n' "$out" | awk '/^### `compute_total`/ { f = 1; next } /^### / { f = 0 } f && /^- / { n++ } END { print n + 0 }')"
if [ "$n" -eq 3 ]; then ok "caller budget: 3 citations"; else bad "caller budget: got $n want 3"; fi

out="$(run --max-callers 20 --max-bytes 300)"
size="$(printf '%s' "$out" | wc -c | tr -d ' ')"
if [ "$size" -le 300 ]; then ok "byte budget: $size <= 300"; else bad "byte budget: $size > 300"; fi
has "$out" "[truncated at --max-bytes]" "byte budget: the cut says so"

out="$(run --format context --max-bytes 2000 --max-callers 2)"
has "$out" '{"range":["' "context format: a range header line"
size="$(printf '%s' "$out" | wc -c | tr -d ' ')"
if [ "$size" -le 2000 ]; then ok "context format: within the byte budget"; else bad "context format: $size > 2000"; fi

git -C "$repo" diff -U0 HEAD~1 HEAD > "$tmp/d.patch"
out="$(bash "$SCRIPT" --repo "$repo" --diff-files "$tmp/d.patch" --intent-file "$tmp/intent.txt")"
has "$out" "b.sh:2: compute_total" "diff-files mode: the caller is cited"

bash "$SCRIPT" --repo "$repo" --base -x --head HEAD >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then ok "a flag-shaped ref exits 2"; else bad "a flag-shaped ref exit $rc"; fi
bash "$SCRIPT" --repo "$repo" --base HEAD~1 --head "--output=$tmp/leak" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ] && [ ! -e "$tmp/leak" ]; then ok "a flag-shaped --head after a plain --base exits 2 and writes nothing"; else bad "flag-shaped --head: exit $rc, leak file $([ -e "$tmp/leak" ] && echo present || echo absent)"; fi

{ printf 'LEAKVALUE'; printf 'x%.0s' $(seq 1 300); printf ' token\n'; } > "$tmp/long-intent.txt"
out="$(run --intent-file "$tmp/long-intent.txt" --max-bytes 400)"
lacks "$out" "LEAKVALUE" "redaction runs before the byte cut: a clipped line with its marker past the cut is replaced"
has "$out" "[redacted: secret-like line]" "redaction runs before the byte cut: the replacement line is printed"

printf '## DoD\nPR-BODY-DOD-TOP\n### Tests\nPR-BODY-NESTED\n## Notes\nPR-BODY-NOTES2\n' > "$tmp/nested-body.md"
out="$(run --pr-body-file "$tmp/nested-body.md")"
has "$out" "PR-BODY-NESTED" "pr-body tier: a sub-heading under DoD stays in the section"
lacks "$out" "PR-BODY-NOTES2" "pr-body tier: a sibling heading ends the section"

printf '## What\nW-TOP\n### Scope\nW-SCOPE\n### Testing\nW-TESTING\n## Notes\nW-NOTES\n' > "$tmp/what-body.md"
out="$(run --pr-body-file "$tmp/what-body.md")"
has "$out" "W-TESTING" "pr-body tier: a keyword sub-heading under What does not end the section"
lacks "$out" "W-NOTES" "pr-body tier: the next top-level heading still ends it"

bash "$SCRIPT" --repo "$repo" >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then ok "no diff source exits 2"; else bad "no diff source exit $rc"; fi

r2="$tmp/repo2"
mkdir -p "$r2"
git -C "$r2" init -q -b main
git -C "$r2" config user.email t@example.invalid
git -C "$r2" config user.name t
git -C "$r2" config commit.gpgsign false
printf 'branch_fn() { echo 1; }\n' > "$r2/br.sh"
printf 'main_fn() { echo 1; }\n' > "$r2/mn.sh"
printf 'uni_fn() { echo 1; }\nuni_fn\n' > "$r2/é.sh"
printf 'sp_fn() { echo 1; }\nsp_fn\n' > "$r2/sp ace.sh"
printf 'branch_fn\nuni_fn\nsp_fn\nmain_fn\n' > "$r2/caller.sh"
git -C "$r2" add -A
git -C "$r2" commit -q -m base
git -C "$r2" checkout -q -b feat
printf 'branch_fn() { echo 2; }\n' > "$r2/br.sh"
printf 'uni_fn() { echo 2; }\nuni_fn\n' > "$r2/é.sh"
printf 'sp_fn() { echo 2; }\nsp_fn\n' > "$r2/sp ace.sh"
git -C "$r2" commit -q -am feat
git -C "$r2" checkout -q main
printf 'main_fn() { echo 2; }\n' > "$r2/mn.sh"
git -C "$r2" commit -q -am "main advances" || bad "fixture: the main-advances commit failed"
if [ "$(git -C "$r2" rev-parse main)" != "$(git -C "$r2" merge-base main feat)" ]; then ok "fixture: main advanced past the branch point"; else bad "fixture: main and the merge base are the same commit"; fi

out="$(bash "$SCRIPT" --repo "$r2" --base main --head feat 2>"$tmp/err")"
has "$out" "### \`branch_fn\`" "merge-base diff: the branch's own function is a symbol after main advanced"
lacks "$out" 'main_fn' "merge-base diff: a change only main made is not in the pack"
lacks "$out" '\303' "non-ASCII path: the changed file is not its own external caller"
lacks "$out" '- é.sh:' "non-ASCII path: the changed file is not listed under its unquoted name either"
lacks "$out" '- sp ace.sh:' "space path: the changed file is not its own external caller"
has "$out" 'caller.sh:2: uni_fn' "non-ASCII path: the real caller is still cited"

git -C "$r2" checkout -q feat
git -C "$r2" -c core.quotepath=true diff -U0 main...feat > "$tmp/quoted.patch"
has "$(cat "$tmp/quoted.patch")" '+++ "b/\303\251.sh"' "quoted patch: the fixture patch really C-quotes the non-ASCII path"
out="$(bash "$SCRIPT" --repo "$r2" --diff-files "$tmp/quoted.patch" 2>"$tmp/err")"
lacks "$out" '- é.sh:' "diff-files quoted patch: the non-ASCII changed file is not its own caller"
lacks "$out" '- sp ace.sh:' "diff-files quoted patch: the spaced changed file is not its own caller"
has "$out" 'caller.sh:2: uni_fn' "diff-files quoted patch: the real caller is still cited"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
