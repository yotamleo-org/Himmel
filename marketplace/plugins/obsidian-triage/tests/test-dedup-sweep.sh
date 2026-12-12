#!/usr/bin/env bash
# Smoke tests for dedup-sweep.mjs and url-canonical.mjs.

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_DIR="$(cd "$SCRIPT_DIR/../tools" && pwd)"

bash "$TOOLS_DIR/ensure-deps.sh" || { echo "ensure-deps.sh failed; cannot run" >&2; exit 1; }
SCRIPT="$TOOLS_DIR/dedup-sweep.mjs"
LIB="$TOOLS_DIR/lib/url-canonical.mjs"

export DEDUP_MIN_CONTENT_BYTES=10

pass=0
fail=0

assert() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS  $desc"
        pass=$((pass+1))
    else
        echo "  FAIL  $desc"
        echo "         expected: $expected"
        echo "         actual:   $actual"
        fail=$((fail+1))
    fi
}

echo "Test 1: scripts parse"
if [ ! -r "$SCRIPT" ]; then
    assert "dedup-sweep.mjs exists" "yes" "no"
else
    assert "dedup-sweep.mjs exists" "yes" "yes"
    if node --check "$SCRIPT" 2>/dev/null; then s1=ok; else s1=fail; fi
    assert "dedup-sweep.mjs parses" "ok" "$s1"
fi
if [ ! -r "$LIB" ]; then
    assert "lib/url-canonical.mjs exists" "yes" "no"
else
    assert "lib/url-canonical.mjs exists" "yes" "yes"
    if node --check "$LIB" 2>/dev/null; then s2=ok; else s2=fail; fi
    assert "lib/url-canonical.mjs parses" "ok" "$s2"
fi

echo "Test 2: tools/package.json declares js-yaml"
pkg="$TOOLS_DIR/package.json"
if grep -q '"js-yaml"' "$pkg"; then has_yaml=yes; else has_yaml=no; fi
assert "package.json declares js-yaml" "yes" "$has_yaml"

echo "Test 3: canonicalize() per-domain rules"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

lib_url="$(node -e 'console.log(require("url").pathToFileURL(process.argv[1]).href)' "$LIB")"
cat >"$tmpdir/canon-test.mjs" <<EOF
import { canonicalize } from "$lib_url";

const cases = [
  ["https://twitter.com/jack/status/20?s=09",        "https://x.com/jack/status/20"],
  ["https://mobile.twitter.com/jack/status/20",      "https://x.com/jack/status/20"],
  ["https://x.com/jack/status/20",                   "https://x.com/jack/status/20"],
  ["https://www.x.com/jack/status/20",               "https://x.com/jack/status/20"],
  ["https://youtu.be/dQw4w9WgXcQ?t=10",              "https://youtube.com/watch?v=dQw4w9WgXcQ"],
  ["https://www.youtube.com/watch?v=ABCD&feature=x", "https://youtube.com/watch?v=ABCD"],
  ["https://github.com/Foo/Bar/tree/main/sub",       "https://github.com/foo/bar"],
  // /blob/ is a distinct FILE, not a view of the repo root.
  ["https://github.com/Foo/Bar/blob/main/x.md",      "https://github.com/foo/bar/blob/main/x.md"],
  ["https://github.com/Foo/Bar/",                    "https://github.com/foo/bar"],
  ["https://medium.com/path?source=tw",              "https://medium.com/path"],
  ["https://example.com/x?utm_source=tw&keep=1",     "https://example.com/x?keep=1"],
  ["https://example.com/x?fbclid=abc",               "https://example.com/x"],
  ["not a url at all",                                null],
];
let ok = 0, bad = 0;
for (const [input, expected] of cases) {
  const got = canonicalize(input);
  if (got === expected) {
    ok++;
  } else {
    bad++;
    console.log("MISMATCH input=" + JSON.stringify(input) + " expected=" + JSON.stringify(expected) + " got=" + JSON.stringify(got));
  }
}
console.log("CANON_OK=" + ok);
console.log("CANON_BAD=" + bad);
EOF
canon_out="$(node "$tmpdir/canon-test.mjs" 2>&1)"
canon_bad="$(echo "$canon_out" | grep -oE 'CANON_BAD=[0-9]+' | cut -d= -f2)"
assert "canonicalize: 13/13 cases match" "0" "${canon_bad:-99}"

echo "Test 4: normaliseBodyForHash"
script_url="$(node -e 'console.log(require("url").pathToFileURL(process.argv[1]).href)' "$SCRIPT")"
cat >"$tmpdir/norm-test.mjs" <<EOF
import { normaliseBodyForHash } from "$script_url";

const a = \`# Title

## The Idea
Hello   world.

![image](https://x.com/foo.jpg)
[[ ]]

## Source
extra
\`;
const b = \`# Title

## Highlights
Hello world.

[[]]

## Comments
extra
\`;
const c = "completely different";
const ha = normaliseBodyForHash(a);
const hb = normaliseBodyForHash(b);
const hc = normaliseBodyForHash(c);
console.log("A_EQ_B=" + (ha === hb ? "yes" : "no"));
console.log("A_NEQ_C=" + (ha === hc ? "no" : "yes"));
console.log("A=" + JSON.stringify(ha));
console.log("B=" + JSON.stringify(hb));
EOF
norm_out="$(node "$tmpdir/norm-test.mjs" 2>&1)"
grep -q 'A_EQ_B=yes' <<<"$norm_out" && r_eq=yes || r_eq=no
grep -q 'A_NEQ_C=yes' <<<"$norm_out" && r_neq=yes || r_neq=no
assert "norm: equivalent-scaffold bodies hash-equal" "yes" "$r_eq"
assert "norm: different bodies hash-unequal"        "yes" "$r_neq"
if [ "$r_eq" != "yes" ]; then
    while IFS= read -r line; do echo "    $line"; done <<< "$norm_out"
fi

echo "Test 5: 4-clip fixture sweep"
vault="$tmpdir/vault"
mkdir -p "$vault/Clippings" "$vault/60-Maps"

cat >"$vault/Clippings/url-dupe-A.md" <<'EOF'
---
title: "Post A"
source: "https://twitter.com/jack/status/12345?s=09"
date_clipped: 2026-05-20
harvest_url_canonical: "https://x.com/jack/status/12345"
harvest_status: ok
processed: true
---
Body of A.
EOF
cat >"$vault/Clippings/url-dupe-B.md" <<'EOF'
---
title: "Post B"
source: "https://x.com/jack/status/12345"
date_clipped: 2026-05-25
harvest_url_canonical: "https://x.com/jack/status/12345"
harvest_status: ok
processed: true
---
Body of B.
EOF

cat >"$vault/Clippings/content-dupe-A.md" <<'EOF'
---
title: "Content A"
source: "https://example.com/a"
date_clipped: 2026-05-21
harvest_url_canonical: "https://example.com/a"
harvest_status: ok
processed: true
---
## The Idea
Same body content.

![image](x.png)
EOF
cat >"$vault/Clippings/content-dupe-B.md" <<'EOF'
---
title: "Content B"
source: "https://example.com/b"
date_clipped: 2026-05-26
harvest_url_canonical: "https://example.com/b"
harvest_status: ok
processed: true
---
## Highlights
Same body content.

![image](y.png)
EOF

before_a="$(sha256sum "$vault/Clippings/url-dupe-A.md" | cut -d' ' -f1)"

out_dry="$(node "$SCRIPT" --vault "$vault" --dry-run 2>&1)"
dry_rc=$?
after_a="$(sha256sum "$vault/Clippings/url-dupe-A.md" | cut -d' ' -f1)"
assert "5a: --dry-run exit 0"                "0" "$dry_rc"
assert "5a: --dry-run leaves clip identical" "$before_a" "$after_a"
grep -q '1 clusters' <<<"$out_dry" && r=yes || r=no
assert "5a: --dry-run reports 1 url cluster"  "yes" "$r"

node "$SCRIPT" --vault "$vault" >/dev/null 2>&1
real_rc=$?
assert "5b: real run exit 0" "0" "$real_rc"

if grep -q 'harvest_dedup_target: "\[\[Clippings/url-dupe-A\]\]"' "$vault/Clippings/url-dupe-B.md"; then
    r=yes; else r=no; fi
assert "5b: url-dupe-B marked with harvest_dedup_target → url-dupe-A" "yes" "$r"

if grep -q 'harvest_status: dedup' "$vault/Clippings/url-dupe-B.md"; then r=yes; else r=no; fi
assert "5b: url-dupe-B harvest_status: dedup" "yes" "$r"

if grep -q "dedup_detected_at:" "$vault/Clippings/url-dupe-B.md"; then r=yes; else r=no; fi
assert "5b: url-dupe-B has dedup_detected_at" "yes" "$r"

if grep -q '^re_clipped_by:' "$vault/Clippings/url-dupe-A.md"; then r=yes; else r=no; fi
assert "5b: canonical (url-dupe-A) has re_clipped_by" "yes" "$r"
if grep -q '"\[\[Clippings/url-dupe-B\]\]"' "$vault/Clippings/url-dupe-A.md"; then r=yes; else r=no; fi
assert "5b: canonical re_clipped_by lists url-dupe-B" "yes" "$r"

if grep -q 'content_dedup_target: "\[\[Clippings/content-dupe-A\]\]"' "$vault/Clippings/content-dupe-B.md"; then
    r=yes; else r=no; fi
assert "5b: content-dupe-B marked with content_dedup_target" "yes" "$r"

if grep -q 'harvest_status: content_dedup' "$vault/Clippings/content-dupe-B.md"; then r=yes; else r=no; fi
assert "5b: content-dupe-B harvest_status: content_dedup" "yes" "$r"

cluster_count=$(find "$vault/60-Maps" -maxdepth 1 -name 'dedup-clusters-*.md' -type f 2>/dev/null | wc -l)
if [ "$cluster_count" -ge 1 ]; then r=yes; else r=no; fi
assert "5b: cluster report written to 60-Maps/" "yes" "$r"

body_b="$(awk 'BEGIN{p=0} /^---$/{c++; if(c==2){p=1; next}} p{print}' "$vault/Clippings/url-dupe-B.md")"
expected_body="Body of B."
got_body="$(echo "$body_b" | head -1)"
assert "5b: G-3 body identity post-write" "$expected_body" "$got_body"

before_b_sha="$(sha256sum "$vault/Clippings/url-dupe-B.md" | cut -d' ' -f1)"
before_canonical_sha="$(sha256sum "$vault/Clippings/url-dupe-A.md" | cut -d' ' -f1)"
out_rerun="$(node "$SCRIPT" --vault "$vault" 2>&1)"
rerun_rc=$?
assert "5c: re-run exit 0" "0" "$rerun_rc"
after_b_sha="$(sha256sum "$vault/Clippings/url-dupe-B.md" | cut -d' ' -f1)"
after_canonical_sha="$(sha256sum "$vault/Clippings/url-dupe-A.md" | cut -d' ' -f1)"
assert "5c: re-run leaves dupe identical"      "$before_b_sha" "$after_b_sha"
assert "5c: re-run leaves canonical identical" "$before_canonical_sha" "$after_canonical_sha"
grep -qE '0 writes' <<<"$out_rerun" && r=yes || r=no
assert "5c: re-run summary reports 0 writes" "yes" "$r"

echo "Test 6: --report-only mode"
vault2="$tmpdir/vault2"
mkdir -p "$vault2/Clippings" "$vault2/60-Maps"
cp "$vault/Clippings/url-dupe-A.md.bak" "$vault2/Clippings/" 2>/dev/null || true
cat >"$vault2/Clippings/clip-A.md" <<'EOF'
---
source: "https://x.com/jack/status/99"
date_clipped: 2026-05-20
processed: true
---
Body.
EOF
cat >"$vault2/Clippings/clip-B.md" <<'EOF'
---
source: "https://x.com/jack/status/99"
date_clipped: 2026-05-21
processed: true
---
Body.
EOF
before_a2="$(sha256sum "$vault2/Clippings/clip-A.md" | cut -d' ' -f1)"
node "$SCRIPT" --vault "$vault2" --report-only >/dev/null 2>&1
after_a2="$(sha256sum "$vault2/Clippings/clip-A.md" | cut -d' ' -f1)"
assert "6: --report-only leaves clips identical" "$before_a2" "$after_a2"
cluster_count2=$(find "$vault2/60-Maps" -maxdepth 1 -name 'dedup-clusters-*.md' -type f 2>/dev/null | wc -l)
if [ "$cluster_count2" -ge 1 ]; then r=yes; else r=no; fi
assert "6: --report-only writes 60-Maps report" "yes" "$r"

echo "Test 6b: min-content guard (DEDUP_MIN_CONTENT_BYTES)"
vault3="$tmpdir/vault3"
mkdir -p "$vault3/Clippings" "$vault3/60-Maps"
cat >"$vault3/Clippings/empty-A.md" <<'EOF'
---
source: "https://example.com/a"
processed: true
---
## The Idea

EOF
cat >"$vault3/Clippings/empty-B.md" <<'EOF'
---
source: "https://example.com/b"
processed: true
---
## Highlights

EOF
DEDUP_MIN_CONTENT_BYTES=200 node "$SCRIPT" --vault "$vault3" --phase content --dry-run 2>&1 | tee "$tmpdir/min-out.log" >/dev/null
if grep -q "content phase: 0 clusters" "$tmpdir/min-out.log"; then r=yes; else r=no; fi
assert "6b: min-content guard blocks tiny-body clusters" "yes" "$r"

echo "Test 6c: a .transcript.md artifact is not a clip (it shares its clip's source URL)"
vault4="$tmpdir/vault4"
mkdir -p "$vault4/Clippings/_evidence"
cat >"$vault4/Clippings/_evidence/plain.md" <<'EOF'
---
source: "https://example.com/a"
processed: true
---
## Body

some content here long enough
EOF
cp "$vault4/Clippings/_evidence/plain.md" "$vault4/Clippings/_evidence/plain.transcript.md"
node "$SCRIPT" --vault "$vault4" --dry-run >"$tmpdir/transcript-out.log" 2>&1
if grep -q "indexed 1 clips with frontmatter" "$tmpdir/transcript-out.log"; then r=yes; else r=no; fi
assert "6c: the artifact is not indexed" "yes" "$r"
if grep -q "url phase: 0 clusters, 0 dupes" "$tmpdir/transcript-out.log"; then r=yes; else r=no; fi
assert "6c: it does not form a duplicate cluster with its own clip" "yes" "$r"

echo "Test 7: G-3 invariant in script"
if grep -q 'G-3' "$SCRIPT" && grep -q 'reverted' "$SCRIPT"; then has_g3=yes; else has_g3=no; fi
assert "G-3 + revert paths in script" "yes" "$has_g3"

total=$((pass + fail))
echo ""
echo "Results: $pass / $total passed, $fail failed."
[ "$fail" -eq 0 ]
