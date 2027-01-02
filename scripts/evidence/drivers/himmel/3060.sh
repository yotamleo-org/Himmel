#!/usr/bin/env bash
# verify: feature
# evidence: harvest-clip-body-batch.py --extract-body-repos finds missing and renamed GitHub repositories in clip bodies, stamps a CRLF clip preserving its bytes and line endings, and changes nothing on a second run.
# mutate: marketplace/plugins/obsidian-triage/tools/lib/clip_body_repos.py::found.add(slug)
# not-shown: the live GitHub API (a stand-in gh on PATH answers fixed JSON), a real vault, and any host other than Linux (https://github.com/yotamleo-org/Himmel)
set -u
export HARVEST_PAGE_LOOK=off
unset GH_BIN

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout."
repo="$(pwd)"
tool="$repo/marketplace/plugins/obsidian-triage/tools/harvest-clip-body-batch.py"
[ -f "$tool" ] || fail "no harvest-clip-body-batch.py at this ref."
command -v python3 >/dev/null 2>&1 || fail "python3 is missing."

w="$(mktemp -d "${TMPDIR:?}/ev-clips.XXXXXX")" || fail "no scratch folder." # prim-ok: standalone driver in sandbox
trap 'rm -rf "$w"' EXIT

vault="$w/vault"
mkdir -p "$vault/Clippings" "$vault/Tech" "$w/bin" || fail "cannot build fixture folders."

cat > "$vault/Tech/aa.md" <<'EOF'
---
source: https://github.com/newer/aa
---
# aa
EOF

cat > "$vault/Clippings/lf-post.md" <<'EOF'
---
source: https://x.com/a/1
author: alice
harvested_at: 2026-12-01
---
Check https://github.com/aa/hot and https://github.com/old/aa here.
EOF

python3 -I - "$vault/Clippings/crlf-post.md" "$w/crlf-body.orig" <<'PY' || fail "cannot write CRLF fixture."
import sys
from pathlib import Path

front = (
    b"---\r\n"
    b"source: https://x.com/b/2\r\n"
    b"author: bob\r\n"
    b"harvested_at: 2026-12-02\r\n"
    b"---\r\n"
)
body = (
    b"Carriage-return line one with https://github.com/aa/hot and https://github.com/bb/win.\r\n"
    b"Carriage-return line two with utf8 \xc3\xa9 and trailing spaces  \r\n"
)
Path(sys.argv[1]).write_bytes(front + body)
Path(sys.argv[2]).write_bytes(body)
PY

cat > "$w/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "$2" in
  repos/old/aa) echo '{"full_name":"newer/aa","stars":45000}'; exit 0 ;;
  repos/aa/hot) echo '{"full_name":"aa/hot","stars":1200}'; exit 0 ;;
  repos/bb/win) echo '{"full_name":"bb/win","stars":80}'; exit 0 ;;
  *)            echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
esac
EOF
chmod +x "$w/bin/gh"

echo "1. Scratch vault has 1 LF clip, 1 CRLF clip, 1 existing Tech note, and a stand-in gh on PATH."

out1="$(PATH="$w/bin:$PATH" python3 -I "$tool" "$vault" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 10 2>"$w/run1.err")"
rc1=$?
if [ "$rc1" -ne 0 ]; then
  echo "2. First run exited $rc1."
  fail "first run exited $rc1."
fi

r1_summary="$(printf '%s' "$out1" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
miss_rows = d.get("missing", [])
ren_rows = d.get("renamed", [])
miss = ", ".join(r["repo"] for r in miss_rows)
ren = ", ".join(r["mentioned"] + " -> " + r["canonical"] for r in ren_rows)
vals = [len(miss_rows), miss, len(ren_rows), ren, d.get("stamped_clips", 0), len(d.get("stamp_errors", []))]
print("|".join(str(v) for v in vals))
')" || fail "cannot parse first run JSON."
IFS='|' read -r m1_n m1_list r1_n r1_list s1_n e1_n <<< "$r1_summary"
echo "2. First run found $m1_n missing repos ($m1_list), $r1_n renamed ($r1_list), stamped $s1_n clips with $e1_n errors."

if [ "$m1_n" != 2 ] || [ "$m1_list" != "aa/hot, bb/win" ] || [ "$r1_n" != 1 ] || [ "$s1_n" != 2 ] || [ "$e1_n" != 0 ]; then
  fail "expected 2 missing repos and 2 stamped clips, got $m1_n missing and $s1_n stamped with $e1_n errors."
fi

crlf_state="$(python3 -I - "$vault/Clippings/crlf-post.md" "$w/crlf-body.orig" <<'PY'
import sys
from pathlib import Path

raw = Path(sys.argv[1]).read_bytes()
orig_body = Path(sys.argv[2]).read_bytes()
crlf = raw.count(b"\r\n")
lf = raw.count(b"\n")
cr = raw.count(b"\r")
all_crlf = crlf >= 7 and crlf == lf == cr
sep = b"\r\n---\r\n"
close = raw.find(sep, 5)
fm = raw[:close + 2] if close > 0 else b""
stamped = b"body_repos_extracted: true\r\n" in fm and b"  - aa/hot\r\n" in fm and b"  - bb/win\r\n" in fm
body_same = close > 0 and raw[close + len(sep):] == orig_body
print(f"{all_crlf}|{stamped}|{body_same}|{crlf}|{lf - crlf}")
PY
)" || fail "cannot inspect CRLF clip."
IFS='|' read -r c_crlf c_stamp c_body c_lines c_lone <<< "$crlf_state"
echo "3. CRLF clip has $c_lines CRLF endings, $c_lone bare LF endings, stamped=$c_stamp, body byte-identical=$c_body."
if [ "$c_crlf" != True ] || [ "$c_stamp" != True ] || [ "$c_body" != True ]; then
  fail "CRLF clip was not preserved cleanly after stamping."
fi

cp "$vault/Clippings/lf-post.md" "$w/lf.after1" || fail "cannot snapshot LF clip."
cp "$vault/Clippings/crlf-post.md" "$w/crlf.after1" || fail "cannot snapshot CRLF clip."

out2="$(PATH="$w/bin:$PATH" python3 -I "$tool" "$vault" --extract-body-repos --resolve-redirects --api-budget 20 --limit 10 --stamp-limit 10 2>"$w/run2.err")"
rc2=$?
[ "$rc2" -eq 0 ] || fail "second run exited $rc2."
r2_summary="$(printf '%s' "$out2" | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
vals = [d.get("stamped_clips", 0), d.get("skipped_already_extracted", 0), d.get("api_calls_used", 0), len(d.get("missing", []))]
print("|".join(str(v) for v in vals))
')" || fail "cannot parse second run JSON."
IFS='|' read -r s2_n sk2_n api2_n m2_n <<< "$r2_summary"
same_lf=yes
cmp -s "$vault/Clippings/lf-post.md" "$w/lf.after1" || same_lf=no
same_crlf=yes
cmp -s "$vault/Clippings/crlf-post.md" "$w/crlf.after1" || same_crlf=no
echo "4. Second run stamped $s2_n clips, skipped $sk2_n extracted clips, made $api2_n API calls, and left both files unchanged ($same_lf, $same_crlf)."

if [ "$s2_n" != 0 ] || [ "$sk2_n" != 2 ] || [ "$api2_n" != 0 ] || [ "$m2_n" != 0 ] || [ "$same_lf" != yes ] || [ "$same_crlf" != yes ]; then
  fail "second run changed state ($s2_n stamped, $api2_n API calls, unchanged $same_lf/$same_crlf)."
fi
echo "EVIDENCE-CLAIM holds"
