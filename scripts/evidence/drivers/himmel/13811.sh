#!/usr/bin/env bash
# evidence: CI gives the text of every tracked file to the secret scanner, names file and line of a find, counts the files with a NUL byte and those it does not read, and fails when a stream was not read to its end
# verify: fix
# mutate: scripts/ci/check-packed-files.py::streams[-1].append((path, data))
set -u
# not-shown: the real scanner's rules, which need the pinned https://github.com/gitleaks/gitleaks release and run in scripts/ci/test-check-packed-files.sh; a stand-in reads the streams here

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY STOPS_EARLY
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo=$PWD
check="$repo/scripts/ci/check-packed-files.py"
w=$(mktemp -d "${TMPDIR:-$HOME}/evidence-13811.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export MARK="mark-$((40 + 2))-here"

cat > "$w/scanner" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
lines = sys.stdin.buffer.read().split(b"\n")[:-1]
finds = [{"StartLine": n, "RuleID": "made-up"} for n, line in enumerate(lines, 1) if os.environ["MARK"].encode() in line]
if "STOPS_EARLY" not in os.environ:
    finds.append({"StartLine": len(lines), "RuleID": "end"})
print(json.dumps(finds))
sys.exit(3)
EOF
chmod +x "$w/scanner" || fail "no stand-in"

echo "1. a mark in a plain file, in a packed text and beside a NUL byte is named, the file with that byte is counted"
git init -q "$w/r" || fail "no scratch repository"
printf 'plain words\n%s\n' "$MARK" > "$w/r/one"
printf 'plain words\nmore words\n%s\n' "$MARK" | gzip -n > "$w/r/two.gz"
printf 'a\0b\n%s\n' "$MARK" > "$w/r/three.bin"
git -C "$w/r" add one two.gz three.bin || fail "no fixture"
out=$(cd "$w/r" && python3 -I "$check" --read-text "$w/scanner"); rc=$?
echo "$out"
[ "$rc" = 1 ] || fail "three marks give rc $rc"
case "$out" in *"FOUND 'one' line 2: made-up"*) ;; *) fail "the plain file is not read" ;; esac
case "$out" in *"FOUND 'two.gz' line 3: made-up"*) ;; *) fail "the packed text is not read" ;; esac
case "$out" in *"FOUND 'three.bin' line 2: made-up"*) ;; *) fail "the file with a NUL byte is not read" ;; esac
case "$out" in *"with a NUL byte, read: 1 .bin"*) ;; *) fail "the file with a NUL byte is not counted" ;; esac

echo "2. a stream that is not read to its end is no pass"
(cd "$w/r" && STOPS_EARLY=1 python3 -I "$check" --read-text "$w/scanner"); rc=$?
[ "$rc" = 2 ] || fail "a stream read in part gives rc $rc"

echo "3. every tracked file of this tree is read or counted"
if [ ! -e .git ]; then
  git init -q --bare "$w/tree.git" || fail "no scratch repository"
  export GIT_DIR="$w/tree.git" GIT_WORK_TREE="$repo"
  git add -Af . || fail "this tree cannot be listed"
fi
tracked=$(git ls-files -s | wc -l)
out=$(python3 -I "$check" --read-text "$w/scanner") || fail "this tree does not pass"
echo "$out"
read_or_counted=$(echo "$out" | sed -n 's/^check-packed-files: \([0-9]*\) text files read.*/\1/p; s/^with a NUL byte, read: //p; s/^not text, not read: //p' | awk '{ n += $1; while (match($0, /, [0-9]+ /)) { $0 = substr($0, RSTART + 2); n += $1 } } END { print n + 0 }')
echo "   tracked: $((tracked)), read or counted: $read_or_counted"
[ "$read_or_counted" -eq "$tracked" ] || fail "a tracked file is neither read nor counted"

echo "4. the step is in CI"
grep -qE '^ *run: python3 -I scripts/ci/check-packed-files\.py --read-text ' "$repo/.github/workflows/ci.yml" || fail "CI does not give the text to the scanner"

echo "EVIDENCE-CLAIM holds"
