#!/usr/bin/env bash
set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$here/fixture-tempdir.sh" || exit 1
sut="$here/pr_user_summary.py"
work=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$work"' EXIT

pass=0
fail=0
ok() { echo "  PASS: $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL: $1"; [ $# -lt 2 ] || printf '    %s\n' "$2"; fail=$((fail + 1)); }

key="ACME-$((0 + 1))"
plain=$'Operators can read what this change does for them.\n'
template_hint='  <who notices this change and what is different for them, in plain words; no file paths>'
no_section="no '## User summary' section"
first_heading="'## User summary' must be the first heading of the body"
placeholder='the user summary is still a placeholder'
floor='the user summary needs at least 5 plain words (paths, code, SHAs, ticket keys and identifiers do not count)'

accept() {
    local name=$1 body=$2 out rc=0
    printf '%s' "$body" > "$work/body"
    out=$(python3 -I "$sut" "$work/body" 2>&1) || rc=$?
    if [ "$rc" -eq 0 ] && [ -z "$out" ]; then ok "$name"; else bad "$name" "rc=$rc out=$out"; fi
}

refuse() {
    local name=$1 reason=$2 body=$3 out rc=0
    printf '%s' "$body" > "$work/body"
    out=$(python3 -I "$sut" "$work/body" 2>&1) || rc=$?
    if [ "$rc" -ne 1 ]; then bad "$name" "rc=$rc out=$out"; return; fi
    if [ "$(printf '%s\n' "$out" | sed -n 1p)" != "user-summary: $reason" ]; then
        bad "$name" "reason line: $(printf '%s\n' "$out" | sed -n 1p)"
        return
    fi
    if ! printf '%s\n' "$out" | grep -qxF '  ## User summary' || ! printf '%s\n' "$out" | grep -qxF "$template_hint"; then
        bad "$name" "template missing: $out"
        return
    fi
    ok "$name"
}

echo "TEST: bodies the helper accepts"
accept 'p1 a line before the heading' $'completes-ticket: no\n\n## User summary\n'"$plain"
accept 'p2 heading case is ignored' $'## user Summary\n'"$plain"
accept 'p3 five words' $'## User summary\nInternal refactor; no user-visible change.\n'
accept 'p4 numbers count' $'## User summary\nStartup takes 2 seconds instead of 30.\n'
accept 'p5 a list adds up over the section' $'## User summary\n- Faster startup.\n- Fewer crashes.\n- Clearer errors.\n'
accept 'p6 a path, a key and a sha beside plain words' $'## User summary\nOperators see clearer errors in scripts/a.sh, '"$key"$' and d01b28a9a today.\n'
accept 'p7 an all-letter hex word counts' $'## User summary\nVisitors saw a defaced page\n'
accept 'p8 html tags with attributes are not hints' $'## User summary\nReaders now get a much clearer page, see <a href="x">link text</a> for details.<br />\n'
accept 'p9 CRLF line endings' $'## User summary\r\nOperators can read what this change does for them.\r\n\r\n## Ticket coverage\r\n'
printf '%s' $'## User summary\nOperators can read what this change does for them.\n' | python3 -I "$sut" - > "$work/out" 2>&1
rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$work/out" ]; then ok 'p10 the body from stdin'; else bad 'p10 the body from stdin' "rc=$rc out=$(cat "$work/out")"; fi
accept 'p11 indent, trailing spaces and a closing run' $'  ## User summary  ##  \n'"$plain"

echo "TEST: no section, or one in the wrong place"
refuse 'r1 no headings' "$no_section" $'Operators can read what this change does for them.\n'
refuse 'r2 a later user summary' "$first_heading" $'## Summary\nOperators can read what this change does for them.\n\n## User summary\n'"$plain"
refuse 'r3 inside a backtick fence' "$no_section" $'```\n## User summary\n'"$plain"$'```\n'
refuse 'r4 inside a tilde fence' "$no_section" $'~~~\n## User summary\n'"$plain"$'~~~\n'
refuse 'r5 inside an indented block' "$no_section" $'    ## User summary\n    '"$plain"
refuse 'r6 inside an unclosed comment' "$no_section" $'<!--\n## User summary\n'"$plain"
refuse 'r18 the wrong heading level' "$no_section" $'### User summary\n'"$plain"

echo "TEST: placeholders"
refuse 'r7 the angle hint' "$placeholder" $'## User summary\n<who notices this change and what is different for them, in plain words; no file paths>\n'
refuse 'r8 braces' "$placeholder" $'## User summary\n{{SUMMARY}}\n'
refuse 'r9 TBC' "$placeholder" $'## User summary\nTBC\n'
refuse 'r10 tbd in lower case' "$placeholder" $'## User summary\ntbd later\n'
refuse 'r11 N/A' "$placeholder" $'## User summary\nN/A\n'
refuse 'r12 none' "$placeholder" $'## User summary\nnone\n'
refuse 'r13 an ellipsis' "$placeholder" $'## User summary\n…\n'

echo "TEST: the prose floor"
refuse 'r14 four plain words' "$floor" $'## User summary\nFewer crashes happen now.\n'
refuse 'r15 a path and sha dump' "$floor" $'## User summary\n- `scripts/a.sh` d01b28a9a\n- scripts/b/c.py '"$key"$' #12\n'
refuse 'r16 identifiers only' "$floor" $'## User summary\nreadyCheck pr_user_summary Node.js GitHub v2\n'
refuse 'r17 words only in a link target' "$floor" $'## User summary\n[docs](plain words are only in the target here)\n'

echo "TEST: usage and unreadable input"
rc=0
python3 -I "$sut" > "$work/out" 2>&1 || rc=$?
if [ "$rc" -eq 2 ] && grep -qF 'Usage: pr_user_summary.py' "$work/out"; then ok 'e1 no argument'; else bad 'e1 no argument' "rc=$rc out=$(cat "$work/out")"; fi
rc=0
python3 -I "$sut" "$work/missing" > "$work/out" 2>&1 || rc=$?
if [ "$rc" -eq 2 ] && grep -qF 'cannot read the body' "$work/out"; then ok 'e2 an unreadable file'; else bad 'e2 an unreadable file' "rc=$rc out=$(cat "$work/out")"; fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
