#!/usr/bin/env bash
# Test for scripts/ci/check-docs-decision-records.sh.
#
# The fixture rows run the gate on explicit files. The gate rows build an
# isolated temp git repo (global and system git config off, origin/main at the
# base commit), plant one change and run the gate in its no-argument mode.
#
# Usage: bash scripts/ci/test-check-docs-decision-records.sh
set -uo pipefail

unset GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE GIT_CEILING_DIRECTORIES
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

HERE="$(cd "$(dirname "$0")" && pwd)"
GUARD="$HERE/check-docs-decision-records.sh"
FIX="$HERE/test-check-docs-decision-records-fixtures"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

expect() {
  local want="$1" label="$2"; shift 2
  bash "$GUARD" "$@" >/dev/null 2>&1; local rc=$?
  if [ "$rc" -eq "$want" ]; then pass "$label -> exit $want"; else fail "$label -> expected $want got $rc"; fi
}

echo "== flagged shapes =="
expect 1 "heading 'Why not'" "$FIX/by-heading.md"
expect 1 "research-comparison filename" "$FIX/foo-research-comparison.md"
expect 1 "verdict table with Rejected row" "$FIX/verdict-table.md"

expect 1 "HTML heading 'Why not'" "$FIX/html-heading.html"
expect 1 "verdict in the first table column" "$FIX/first-column.md"

echo "== clean reference doc =="
expect 0 "clean-reference.md" "$FIX/clean-reference.md"

echo "== no files =="
expect 0 "nonexistent path" "$FIX/does-not-exist.md"

echo "== output names the file =="
out=$(bash "$GUARD" "$FIX/by-heading.md" 2>&1)
case "$out" in *by-heading.md*) pass "output names by-heading.md" ;; *) fail "output does not name the file: $out" ;; esac

T=""; U=""; K=""; N=""
trap 'if [ -n "$T" ] && [ -d "$T/.git" ]; then chmod -R u+rw "$T"; rm -rf -- "$T"; fi
  if [ -n "$U" ] && [ -d "$U/.git" ]; then rm -rf -- "$U"; fi
  if [ -n "$K" ] && [ -d "$K/scripts/ci" ]; then rm -rf -- "$K"; fi
  if [ -n "$N" ] && [ -e "$N/.ddr-test" ]; then rm -rf -- "$N"; fi' EXIT

mkt() { local d; d=$(mktemp -d "${TMPDIR:-/tmp}/ddr-test.XXXXXX") || return 1; (cd "$d" && pwd -P); }

conf() {
  git -C "$1" init -q
  git -C "$1" config user.name tester
  git -C "$1" config user.email tester@example.com
  git -C "$1" config commit.gpgsign false
  git -C "$1" config tag.gpgsign false
  git -C "$1" config core.autocrlf false
  git -C "$1" config core.quotePath true
  git -C "$1" config core.excludesFile /dev/null
}

put() { local f="$1"; case "$f" in */*) mkdir -p "$T/${f%/*}" ;; esac; printf '%b' "$2" > "$T/$f"; }
app() { printf '%b' "$2" >> "$T/$1"; }

T=$(mkt) || exit 2
conf "$T"
[ -d "$T/.git" ] || exit 2

put docs/guide.md '# Guide\n\n## Install\n\nRun it.\n'
put docs/legacy.md '# Legacy\n\n## Decision records\n\nOld.\n\n## Results (2026-10-01)\n\nOld.\n'
put docs/hr.md 'Findings\n\n---\n'
put docs/table.md '| tool | verdict |\n| --- | --- |\n| x | Rejected |\n'
put docs/decisions/README.md '# Decisions\n\n- none yet\n'
put scripts/bar/README.md '# bar\n\n| tool | use |\n| --- | --- |\n| a | b |\n'
put notes/rec.md '## First run (2026-10-26)\n'
put notes/clean.md '# Clean\n'
mkdir -p "$T/scripts/ci" "$T/scripts/lint"
cp "$GUARD" "$T/scripts/ci/check-docs-decision-records.sh"
cp "$HERE/../lint/ticket-ref-allow.tsv" "$T/scripts/lint/ticket-ref-allow.tsv"
ln -s ../notes/clean.md "$T/docs/link.md"
git -C "$T" add -A
git -C "$T" commit -q -m base
BASE=$(git -C "$T" rev-parse HEAD)
git -C "$T" update-ref refs/remotes/origin/main HEAD

case_reset() {
  [ -d "$T/.git" ] || exit 2
  chmod -R u+rw "$T/docs"
  git -C "$T" reset -q --hard "$BASE"
  git -C "$T" clean -qfdx
  git -C "$T" config --unset color.diff
  local rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 5 ]; then exit 2; fi
}

OUT=""; RC=0
gate() {
  git -C "$T" add -A
  OUT=$(cd "$T" && bash "$GUARD" "$@" 2>&1); RC=$?
}
verdict() { if [ "$RC" -eq "$1" ]; then pass "$2"; else fail "$2"; fi; }
row() { case_reset; }
run() { gate; verdict "$1" "$2"; }

REC='# Decision record: use X\n\n## Context\n\nWe need X.\n\n## Decision\n\nWe use X.\n\n## Consequences\n\nX it is.\n'
FORM='# Use X\n\n## Context\n\nWe need X.\n\n## Decision\n\nWe use X.\n\n## Consequences\n\nX it is.\n'
k="SAL""US-7"
CHECK=$'\xe2\x9c\x85'
CROSS=$'\xe2\x9d\x8c'
BT=$'\x60\x60\x60'

echo "== decision records =="
row; put docs/decisions/0001-use-x.md "$REC"; run 0 decisions-record-accepted
row; put docs/use-x.md "$FORM"; run 1 decision-form-outside-refused
row; put docs/decisions/0002-use-y.md '# Use Y\n\n## Context\n\nWe need Y.\n\n## Decision\n\nWe use Y.\n'; run 1 decisions-missing-section-refused
row; put docs/decisions/0003-z.html '<h1>Z</h1>\n'; run 1 decisions-not-md-refused
row; put docs/decisions/notes.txt 'notes\n'; run 1 decisions-txt-refused
row; put docs/decisions/sub/0004-w.md "${FORM/Use X/Use W}"; run 1 decisions-subfolder-refused
row; app docs/decisions/README.md '\n## Rejected options\n'; run 1 decisions-readme-rejected-refused
row; put docs/decisions/0009-decision-record-format.md "${FORM/Use X/Use F}"; run 0 decisions-record-name-accepted
row; put docs/decisions/sub/README.md '# S\n'; run 1 decisions-subfolder-readme-refused
row; put docs/decisions/not-a-readme.md '# X\n\n## Context\n'; run 1 decisions-not-readme-form-refused
row; put docs/decisions/0001-use-x.md "$REC"; git -C "$T" add -A
OUT=$(cd "$T" && bash "$GUARD" "$T/docs/decisions/0001-use-x.md" 2>&1); RC=$?; verdict 0 explicit-absolute-path-in-decisions-accepted
row; put docs/use-x.md "$REC"; run 1 decision-record-title-outside-refused
row; put docs/opts.md '## Alternatives considered\n'; run 1 rejected-options-outside-refused
row; put docs/decisions/0001-use-x.md "$REC"; app docs/decisions/0001-use-x.md '\n## Rejected options\n'; run 1 rejected-options-in-decisions-refused
row; put docs/howto.md '# How to\n\n## Steps\n'; run 0 user-page-accepted
row; app docs/decisions/README.md '- another\n'; run 0 decisions-readme-accepted
row; put docs/decisions/0005-use-e.md '# Use E\n\n## **Context**\n\nA.\n\n## Decision\n\nB.\n\n## Consequences\n\nC.\n'; run 0 decisions-emphasis-sections-accepted
row; put docs/decisions/0007-x.md '# Use V\n\n## Context\n\nA.\n\n## Decision\n\nB.\n\n## Consequences\n\nC.\n'; mv "$T/docs/decisions/0007-x.md" "$T/docs/decisions/ADR-0007-use-v.md"; run 0 decisions-adr-name-accepted
row; put docs/n.md '# Use N\n\n## 2. Decision\n\nWe use N.\n'; run 1 numbered-decision-outside-refused

echo "== changed pages =="
row; app docs/guide.md '\n## Results (2026-12-01)\n\nA line.\n'; run 1 changed-page-dated-result-refused
row; app docs/guide.md '\n## Findings\n'; gate
verdict 1 changed-page-findings-refused
if printf '%s\n' "$OUT" | grep -Eq 'docs/guide\.md:[0-9]+: result-heading:'; then pass gate-output-line; else fail gate-output-line; fi
row; app docs/guide.md '\n## Decision record: use Z\n'; run 1 changed-page-decision-heading-refused
row; app docs/legacy.md '\nPlain line.\n'; run 0 preexisting-line-not-refused
row; put .gitattributes 'docs/legacy.md -diff\n'; app docs/legacy.md '\nPlain line.\n'; run 0 gitattributes-diff-plain-line-accepted
row; git -C "$T" config color.diff always; app docs/legacy.md '\nPlain line.\n'; run 0 color-diff-plain-line-accepted
row; put .gitattributes 'docs/guide.md -diff\n'; app docs/guide.md '\n## Findings\n'; run 1 gitattributes-diff-refused
row; git -C "$T" config color.diff always; app docs/guide.md '\n## Findings\n'; run 1 color-diff-config-refused
row; put docs/hr.md 'Findings\n---\n'; run 1 deletion-exposes-heading-refused
row; put docs/table.md '| tool   | verdict  |\n| ------ | -------- |\n| x      | Rejected |\n| y      | Adopted  |\n'; run 0 row-repad-not-refused
row; git -C "$T" rm -q docs/legacy.md; run 0 deleted-file-skipped
row; run 0 clean-tree-accepted
row; mv "$T/notes/rec.md" "$T/docs/rec.md"; run 1 moved-in-file-refused
row; rm "$T/docs/link.md"; put docs/link.md '## Findings\n'; run 1 typechange-refused
row; ln -s guide.md "$T/docs/s.md"; run 1 symlink-in-scope-refused
row; ln -s ../notes "$T/docs/sub"; run 1 dir-symlink-refused

echo "== script readmes =="
row; put scripts/foo/README.md '# foo\n\n## First run (2026-10-26)\n'; run 1 script-readme-new-refused
row; put scripts/README.md '# scripts\n\n## Findings\n'; run 1 script-readme-top-level-refused
row; put scripts/baz/readme.md '## Findings\n'; run 1 readme-lowercase-refused
row; app scripts/bar/README.md '| tool-x | Rejected |\n'; run 1 script-readme-changed-row-refused
row; put scripts/q/README.MD '## Findings\n'; run 1 readme-uppercase-ext-refused
row; put src/notes.md '## Why not X\n'; put lib/README.md '## Findings\n'; run 0 out-of-scope-accepted

echo "== names and markers =="
row; put docs/notes.md '---\nspec_sha256: abc\n---\n# Notes\n'; run 1 spec-frontmatter-refused
row; put "docs/$k-notes.md" '# Notes\n'; run 1 ticket-key-name-refused
row; put docs/howto2.md '## Results (newest at the bottom)\n'; run 1 template-heading-elsewhere-refused
row; put "docs/r"$'\xc3\xa9'"sum"$'\xc3\xa9'".md" '## Rejected options\n'; run 1 nonascii-name-refused
row; put docs/x.markdown '## Rejected options\n'; run 1 markdown-ext-refused
row; put docs/notes.rst 'Notes\n'; run 1 prose-format-refused
row; put docs/assets/research-notes.json '{}\n'; run 1 name-rule-any-extension-refused
row; put docs/utf-8-notes.md '# UTF-8 notes\n'; run 0 utf8-name-accepted
row; put docs/e2.md 'Estimate record: x\n'; run 1 estimate-record-line-refused
row; put docs/e3.md '## Critic rounds\n'; run 1 spec-heading-marker-refused
row; put docs/e4.md '---\ntickets: X\n---\n# E\n'; run 1 frontmatter-tickets-refused
row; put docs/api-spec.md '# T\n'; run 1 spec-name-refused
row; put docs/mcp.md '## Tasks (protocol 2026-07-28)\n'; run 0 protocol-date-accepted
row; put docs/handover/x-template.md '## Results (newest at the bottom)\n'; run 0 allow-listed-template-accepted
row; put docs/handover/sub/x-template.md '## Results (newest at the bottom)\n'; run 1 allow-list-one-level-refused

echo "== heading shapes =="
row; put docs/i.md '   ## Rejected options\n'; run 1 indented-atx-refused
row; put docs/s2.md 'Rejected options\n----------------\n'; run 1 setext-heading-refused
row; put docs/h.md '## Findings ##\n'; run 1 closing-hashes-refused
row; put docs/c.md '## Findings\r\n'; run 1 crlf-heading-refused
row; put docs/h2.md '<h2>Findings</h2>\n'; run 1 html-h2-in-md-refused
row; put docs/m.html '<h2>\nRejected options\n</h2>\n'; run 1 multiline-html-heading-refused
row; put docs/p.md 'tool | verdict\n--- | ---\ntool-x | Rejected\n'; run 1 pipe-less-row-refused
row; put docs/t.html '<td class="v">Not adopted</td>\n'; run 1 html-row-refused
row; put docs/b.md '**Rejected options:**\n'; run 1 bold-pseudo-heading-refused
row; put docs/fence.md "$BT\n## Results (2026-01-01)\n$BT\n"; run 1 fenced-dated-heading-refused
row; put docs/fm.md '---\ntitle: x\n\n## Findings\n'; run 1 unclosed-front-matter-refused
row; put docs/q.md '> ## Findings\n'; run 1 blockquote-heading-refused
row; put docs/l.md '- ## Findings\n'; run 1 list-item-heading-refused
row; put docs/e.md '## **Results**\n'; run 1 emphasis-heading-refused
row; put docs/emo.md "## $CHECK Findings\\n"; run 1 emoji-heading-refused
row; put docs/ent.md '## Rej&#101;cted options\n'; run 1 entity-heading-refused
row; put docs/si.md 'Why\n    not X\n---\n'; run 1 setext-indented-continuation-refused
row; put docs/st.md '<b>Rejected options</b>\n---\n'; run 1 setext-inline-tag-refused
row; put docs/hu.md '<h6 hidden>x\n\n## Findings\n'; run 1 html-unclosed-heading-refused
row; put docs/e1.md '# E\n\n<h2>Findings'; run 1 html-heading-eof-refused
row; put docs/nl.md '- a\n    - ## Rejected options\n'; run 1 nested-list-heading-refused
row; put docs/tl.md '- a\n  - b\n    - ## Results\n'; run 1 third-level-heading-refused
row; put docs/wm.md '10. Step\n\n    ## Results\n'; run 1 wide-marker-continuation-refused
row; put docs/ls.md '- a\n\n    Results\n    -------\n'; run 1 list-setext-refused
row; put docs/sf.md "$BT\ncode\n$BT\nResults\n-------\n"; run 1 setext-after-fence-refused
row; put docs/sq.md 'Intro\n> Results\n> ---\n'; run 1 setext-after-quote-refused
row; put docs/two.html '<h2>Intro</h2><h2>Results</h2>\n'; run 1 html-two-headings-one-line-refused
row; put docs/cc.html '<h2>Results</H2 >\n<p>x</p>\n'; run 1 html-closer-case-refused
row; put docs/lk.md '## [Results](#results)\n'; run 1 link-heading-refused
row; put docs/te.md "## Results $CHECK\\n"; run 1 trailing-emoji-heading-refused
row; put docs/ne.md '## Why&ensp;not X\n'; run 1 named-entity-heading-refused
row; put docs/us.md "## Why"$'\xc2\xa0'"not X\\n"; run 1 unicode-space-heading-refused
row; put docs/ec.md "| tool | verdict |\\n| --- | --- |\\n| B | $CROSS Rejected |\\n"; run 1 emoji-cell-refused
row; put docs/sc.md '| B | ~~Rejected~~ |\n'; run 1 strike-cell-refused

echo "== fences, none hides a line =="
row; put docs/f.md "$BT\n~~~\n$BT\n## Rejected options\n"; run 1 mismatched-fence-refused
row; put docs/f2.md "    $BT\n## Rejected options\n    $BT\n"; run 1 indented-fence-refused
row; put docs/f3.md "- item\n  $BT\n## Rejected options\n"; run 1 list-item-fence-refused
row; put docs/f4.md "- item\n  $BT\n  code\n    $BT\n## Rejected options\n"; run 1 list-item-indented-closer-refused
row; put docs/f5.md "<div>\n$BT\n</div>\n\n## Rejected options\n"; run 1 html-block-fence-refused

echo "== modes and exit codes =="
row; gate --all
if [ "$RC" -eq 1 ] && printf '%s\n' "$OUT" | grep -q 'docs/legacy\.md:.*decision-record' \
  && printf '%s\n' "$OUT" | grep -q 'docs/legacy\.md:.*dated-heading' \
  && printf '%s\n' "$OUT" | grep -q 'docs/link\.md:0: symlink'; then pass all-mode-lists-preexisting; else fail all-mode-lists-preexisting; fi

N=$(mkt) || exit 2
touch "$N/.ddr-test"
(cd "$N" && GIT_CEILING_DIRECTORIES="$(dirname "$N")" bash "$GUARD" --all >/dev/null 2>&1); RC=$?
verdict 2 all-outside-worktree-exit-2

row
(cd "$T" && bash "$GUARD" --base no-such-ref >/dev/null 2>&1); rc1=$?
(cd "$T" && bash "$GUARD" --base -x >/dev/null 2>&1); rc2=$?
if [ "$rc1" -eq 2 ] && [ "$rc2" -eq 2 ]; then pass bad-base-exit-2; else fail bad-base-exit-2; fi

K=$(mkt) || exit 2
mkdir -p "$K/scripts/ci"
cp "$GUARD" "$K/scripts/ci/check-docs-decision-records.sh"
row; put docs/howto.md '# How to\n'; git -C "$T" add -A
(cd "$T" && bash "$K/scripts/ci/check-docs-decision-records.sh" >/dev/null 2>&1); RC=$?
verdict 2 key-row-missing-exit-2

row
awk -F'\t' -v OFS='\t' '$1 == "key" { $3 = "zzzq" } { print }' "$T/scripts/lint/ticket-ref-allow.tsv" > "$T/scripts/lint/ticket-ref-allow.new"
mv "$T/scripts/lint/ticket-ref-allow.new" "$T/scripts/lint/ticket-ref-allow.tsv"
put "docs/$k-notes.md" '# Notes\n'; git -C "$T" add -A
OUT=$(cd "$T" && bash "$T/scripts/ci/check-docs-decision-records.sh" 2>&1); RC=$?
verdict 1 key-row-read-from-base-refused

row
if [ "$(id -u)" -eq 0 ]; then
  echo "  SKIP  unreadable-file-exit-2 (root reads everything)"
else
  put docs/u.md '# U\n'; git -C "$T" add -A; chmod 000 "$T/docs/u.md"
  (cd "$T" && bash "$GUARD" >/dev/null 2>&1); RC=$?
  verdict 2 unreadable-file-exit-2
fi

U=$(mkt) || exit 2
conf "$U"
mkdir -p "$U/docs"
printf '## Findings\n' > "$U/docs/x.md"
git -C "$U" add -A
(cd "$U" && bash "$GUARD" >/dev/null 2>&1); RC=$?
verdict 1 unborn-head-judged-as-new

echo "== hook files filter =="
if python3 -I - "$HERE/../../.pre-commit-config.yaml" <<'PY'
import re, sys, yaml
cfg = yaml.safe_load(open(sys.argv[1]))
pat = None
for repo in cfg["repos"]:
    for hook in repo.get("hooks", []):
        if hook.get("id") == "docs-decision-records":
            pat = hook["files"]
yes = ["docs/a.md", "docs/a.html", "docs/decisions/x.txt", "scripts/README.md", "scripts/x/y/readme.md",
       "scripts/x/README.markdown", "scripts/x/README.MD", "scripts/x/Readme.Markdown"]
no = ["scripts/x/notes.md", "src/README.md"]
ok = pat is not None and all(re.search(pat, p) for p in yes) and not any(re.search(pat, p) for p in no)
sys.exit(0 if ok else 1)
PY
then pass hook-files-filter; else fail hook-files-filter; fi

echo
if [ "$failures" -eq 0 ]; then echo "ALL PASS"; exit 0; else echo "$failures FAILURE(S)"; exit 1; fi
