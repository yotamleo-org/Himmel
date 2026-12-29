#!/usr/bin/env bash
# selector: tree-scan
# Promise: CI's secret scan and the commit check open gz files with one shared depth, and check-packed-files.py
# refuses every other packed form it knows. The scan commands are read from ci.yml and .pre-commit-config.yaml.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)" || exit 1
check="$root/scripts/ci/check-packed-files.py"
ci="$root/.github/workflows/ci.yml"
hooks="$root/.pre-commit-config.yaml"

fails=0
ok() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fails=$((fails + 1)); }

tmp=$(mktemp -d -t packed-files.XXXXXX) || exit 1
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/pack.py" <<'PY'
import gzip, io, sys, tarfile, zipfile


def tar_gz(members):
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w", format=tarfile.PAX_FORMAT) as t:
        for name, pax, data in members:
            member = tarfile.TarInfo(name)
            member.size, member.pax_headers = len(data), pax
            t.addfile(member, io.BytesIO(data))
    return gzip.compress(out.getvalue())


def zipped(*names):
    def step(data):
        out = io.BytesIO()
        with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
            for name in names:
                z.writestr(name, data)
        return out.getvalue()
    return step


def damaged_signature(data):
    raw = bytearray(zipped("a.txt", "b.txt")(data))
    second = raw.index(b"PK\3\4", 4)
    raw[second:second + 2] = b"XX"
    return bytes(raw)


def with_name(data):
    packed = gzip.compress(data)
    return packed[:3] + b"\x08" + packed[4:10] + b"a.txt\0" + packed[10:]


def tar_of(magic):
    def step(data):
        head = bytearray(512)
        for at, field in ((0, b"a.txt"), (100, b"0000644\0"), (108, b"0000000\0"), (116, b"0000000\0"), (124, b"%011o\0" % len(data)),
                          (136, b"00000000000\0"), (148, b" " * 8), (156, b"0"), (257, magic)):
            head[at:at + len(field)] = field
        head[148:156] = b"%06o\0 " % sum(head)
        out = bytes(head) + data + bytes(-len(data) % 512) + bytes(1024)
        with tarfile.open(fileobj=io.BytesIO(out)) as t:
            if t.extractfile("a.txt").read() != data:
                raise SystemExit("this is no tar")
        return out
    return step


STEPS = {"tar-old": tar_of(b""), "tar-ustar": tar_of(b"ustar\x0000"), "gz": gzip.compress, "zip": zipped("a.txt"), "tar-gz": lambda d: tar_gz([("a.txt", {}, d)]),
         "named-gz": with_name, "cut": lambda d: d[:-9], "tail": lambda d: d + b"more", "zeros": lambda d: bytes(65 * 1024 * 1024),
         "nul": lambda d: d + b"\0", "latin1": lambda d: d + b"\xe9", "mark-at-128": lambda d: b" " * 128 + b"DICM" + d,
         "mark-at-32769": lambda d: b" " * 32769 + b"CD001" + d, "damaged-signature": damaged_signature,
         "line-fits": lambda d: b"x" * 24999 + b"\n" + d, "line-too-long": lambda d: b"x" * 25000 + b"\n" + d,
         "nul-name": lambda d: zipped("a.txt")(d).replace(b"a.txt", b"a\0.gz"),
         "nul-path": lambda d: tar_gz([("a.txt", {"path": "a.txt\0x"}, d), ("b.txt", {}, d)])}
path, text, steps = sys.argv[1], sys.argv[2], sys.argv[3:]
data = (text + "\n").encode()
for step in steps:
    data = bytes.fromhex(step[6:]) + data if step.startswith("start-") else STEPS[step](data)
with open(path, "wb") as f:
    f.write(data)
PY

made_up="ghp_HIMMELFIXTURE$(printf 'a1b2c3d4e5%.0s' 1 2 3 | cut -c1-23)"

new_repo() {
  d=$1
  mkdir "$d" && git -C "$d" init -q && cp "$root/.gitleaks.toml" "$d/" || exit 1
}

n=0
fixture() {
  local name=$1
  shift
  n=$((n + 1))
  new_repo "$tmp/r$n"
  python3 -I "$tmp/pack.py" "$d/$name" "$@" || exit 1
  git -C "$d" add -A || exit 1
}

echo "-- one depth in the commit check and both CI scans --"
scans=$(sed -n 's/^ *\([^ ]*\/\)\{0,1\}\(gitleaks dir .*\)$/\2/p' "$ci")
hook_args=$(sed -n '/^ *- id: gitleaks$/{n;s/^ *args: \[\(.*\)\]$/\1/p;}' "$hooks" | tr ',' ' ')
depth_of() { case "$1" in *--max-archive-depth=*) set -- "${1##*--max-archive-depth=}"; echo "${1%% *}" ;; *) echo none ;; esac; }
depths=$(while IFS= read -r line; do depth_of "$line"; done <<< "$scans"
  depth_of "$hook_args")
if [ "$(wc -l <<< "$depths" | tr -d ' ')" = 3 ] && [ "$(sort -u <<< "$depths" | grep -c '^[1-9][0-9]*$')" = 1 ] && [ "$(sort -u <<< "$depths" | wc -l | tr -d ' ')" = 1 ]; then
  ok "the three places carry one depth"
else
  bad "the depths of scan, scan, hook are: $(tr '\n' ' ' <<< "$depths")"
fi
if grep -qE '^ *run: python3 -I scripts/ci/check-packed-files\.py$' "$ci"; then ok "CI runs the check"; else bad "CI does not run the check"; fi
if ! awk '/run: python3 -I scripts\/ci\/check-packed-files\.py/ { checked=1 }
           /gitleaks dir / && !checked { exit 1 }' "$ci"; then bad "CI must validate packed files before scanning"; fi

dir_scan() {
  local cmd
  read -r -a cmd <<< "$1"
  (cd "$d" && "${cmd[@]}") > "$tmp/out" 2>&1
}
hook_scan() {
  local extra
  read -r -a extra <<< "$hook_args"
  (cd "$d" && gitleaks git --pre-commit --redact --staged --verbose ${extra[@]+"${extra[@]}"}) > "$tmp/out" 2>&1
}
as_reported() { if [ "$1" = 0 ]; then grep -q 'no leaks found' "$tmp/out"; else grep -qE 'leaks found: 1([^0-9]|$)' "$tmp/out"; fi; }
scans_say() {
  local want=$1 label=$2 line rc which=0
  while IFS= read -r line; do
    which=$((which + 1))
    dir_scan "$line"; rc=$?
    if [ "$rc" = "$want" ] && as_reported "$want"; then ok "CI scan $which, rc $want: $label"; else bad "CI scan $which, wanted rc $want, got rc $rc: $label"; tail -n 3 "$tmp/out"; fi
  done <<< "$scans"
  hook_scan; rc=$?
  if [ "$rc" = "$want" ] && as_reported "$want"; then ok "commit check, rc $want: $label"; else bad "commit check, wanted rc $want, got rc $rc: $label"; tail -n 3 "$tmp/out"; fi
}
check_says() {
  local want=$1 label=$2 text=${3:-} rc
  (cd "$d" && python3 -I "$check") > "$tmp/out" 2>&1; rc=$?
  if [ "$rc" = "$want" ] && grep -qF -- "$text" "$tmp/out"; then
    ok "name check, rc $want: $label"
  else
    bad "name check gives rc $rc, not $want: $label"; sed 's/^/    /' "$tmp/out"
  fi
}

have_scanner=1
if ! command -v gitleaks > /dev/null 2>&1; then
  have_scanner=""
  if [ "${GITHUB_ACTIONS:-}" = true ] && [ "$(uname -s)" = Linux ]; then
    bad "gitleaks is not on PATH in CI"
  else
    echo "SKIP: the scan rows, no gitleaks on this host"
  fi
fi

echo "-- a gz file is opened --"
while read -r name steps; do
  # shellcheck disable=SC2086
  fixture "$name" "value $made_up" $steps
  check_says 0 "$name"
  [ -z "$have_scanner" ] || scans_say 1 "$name with a made-up value"
  # shellcheck disable=SC2086
  fixture "$name" "value none" $steps
  [ -z "$have_scanner" ] || scans_say 0 "$name without one"
done <<'ROWS'
data.gz gz
data.sh.ref.gz gz
long-line.gz line-fits gz
ROWS

echo "-- every other packed form is refused --"
while IFS='|' read -r name steps want; do
  # shellcheck disable=SC2086
  fixture "$name" "plain words" $steps
  check_says 1 "$name ($steps)" "$want"
done <<'ROWS'
notes.7z||its name says 7z, only gz is accepted
notes.br||its name says br, only gz is accepted
notes.bz2||its name says bz2, only gz is accepted
notes.lz||its name says lz, only gz is accepted
notes.lz4||its name says lz4, only gz is accepted
notes.mz||its name says mz, only gz is accepted
notes.rar||its name says rar, only gz is accepted
notes.s2||its name says sz, only gz is accepted
notes.sz||its name says sz, only gz is accepted
notes.tar||its name says tar, only gz is accepted
notes.xz||its name says xz, only gz is accepted
notes.zip||its name says zip, only gz is accepted
notes.zst||its name says zst, only gz is accepted
notes.zz||its name says zz, only gz is accepted
notes.browser.ts||its name says br, only gz is accepted
data.tar.gz|tar-gz|its name says gz + tar, only gz is accepted
data.zip|damaged-signature|its name says zip, only gz is accepted
data.zip|nul-name|its name says zip, only gz is accepted
data.tar.gz|nul-path|its name says gz + tar, only gz is accepted
data.bin|tar-ustar|its contents are packed (tar)
data.bin|tar-old|its contents are packed (tar)
data.bin|gz|its contents are packed (gz)
data.bin|start-425a68|its contents are packed (bz2)
data.bin|start-fd377a585a00|its contents are packed (xz)
data.bin|zip|its contents are packed (zip)
data.bin|start-504b0506|its contents are packed (zip)
data.bin|start-504b0304|its contents are packed (zip)
data.bin|start-504b0306|its contents are packed (zip)
data.bin|start-504b0308|its contents are packed (zip)
data.bin|start-504b0504|its contents are packed (zip)
data.bin|start-504b0508|its contents are packed (zip)
data.bin|start-504b0704|its contents are packed (zip)
data.bin|start-504b0706|its contents are packed (zip)
data.bin|start-504b0708|its contents are packed (zip)
data.bin|start-377abcaf271c|its contents are packed (7z)
data.bin|start-526172211a07|its contents are packed (rar)
data.bin|start-28b52ffd|its contents are packed (zst)
data.bin|start-04224d18|its contents are packed (lz4)
data.bin|start-4c5a4950|its contents are packed (lz)
data.bin|start-ff060000734e61507059|its contents are packed (sz)
data.bin|start-ff0600004d696e4c7a|its contents are packed (mz)
data.bin|start-213c617263683e|its contents are packed (ar)
data.bin|start-4d534346|its contents are packed (cab)
data.bin|start-49536328|its contents are packed (cab)
data.bin|start-43723234|its contents are packed (crx)
data.bin|start-edabeedb|its contents are packed (rpm)
data.bin|start-1f9d|its contents are packed (Z)
data.bin|start-1fa0|its contents are packed (Z)
ROWS

echo "-- a gz is one bare stream of plain text --"
while IFS='|' read -r name steps want; do
  # shellcheck disable=SC2086
  fixture "$name" "plain words" $steps
  check_says 1 "$name ($steps)" "$want"
done <<'ROWS'
notes.gz||its name says gz, its contents are not
notes.GZ||its name says gz, its contents are not
data.gz|zip|its name says gz, its contents are not
data.gz|named-gz|pack it with gzip -n
data.gz|start-1f8b0800|it does not unpack
data.gz|gz cut|it is cut off
data.gz|gz tail|has more data after its end
data.gz|zeros gz|holds over 67108864 bytes
data.gz|gz gz|its contents are packed again (gz)
data.gz|tar-gz|its contents are packed again (tar)
data.gz|zip gz|its contents are packed again (zip)
data.gz|start-504b0306 gz|its contents are packed again (zip)
data.gz|line-too-long gz|over 25000 bytes long
data.gz|nul gz|its contents are not plain text
data.gz|latin1 gz|its contents are not plain text
data.gz|start-25504446 gz|its contents are not plain text
data.gz|start-4d5a gz|its contents are not plain text
data.gz|start-435753 gz|its contents are not plain text
data.gz|start-465753 gz|its contents are not plain text
data.gz|start-7b5c727466 gz|its contents are not plain text
data.gz|start-2521 gz|its contents are not plain text
data.gz|start-53514c69 gz|its contents are not plain text
data.gz|start-4e45531a gz|its contents are not plain text
data.gz|start-7f454c46 gz|its contents are not plain text
data.gz|start-6465780a gz|its contents are not plain text
data.gz|start-6465790a gz|its contents are not plain text
data.gz|mark-at-128 gz|its contents are not plain text
data.gz|mark-at-32769 gz|its contents are not plain text
ROWS

echo "-- every tracked file is read by the scan or named by it --"
if grep -qE '^ *run: python3 -I scripts/ci/check-packed-files\.py --read-text "[$]SCANNER"$' "$ci"; then ok "CI reads the text"; else bad "CI does not read the text"; fi
cat > "$tmp/plain.py" <<'PY'
import os, sys

folder, value = sys.argv[1], sys.argv[2].encode()
STARTS = ["255044462d", "4d5a", "435753", "465753", "7b5c727466", "2521", "53514c69", "4e45531a", "7f454c46"]
FORMS = [("notes.txt", b"words\n")]
FORMS += [("notes.txt", bytes.fromhex(s) + b" words\n") for s in STARTS]
FORMS += [("notes.txt", b" " * 128 + b"DICM\n"), ("notes.txt", b" " * 32769 + b"CD001\n"),
          ("notes.txt", b"x" * 125000 + b"MZ" * 60000 + b"\n")]
FORMS += [(name, b"words\n") for name in ("a.svg", "a.pdf", "a.bin", "package-lock.json", "go.sum", "go.mod", "gitleaks.toml",
          "vendor/bundle/a.txt", "node_modules/a.txt", "templates/luna-second-brain/.obsidian/plugins/a.js")]
for i, (name, start) in enumerate(FORMS):
    path = os.path.join(folder, str(i), name)
    if name.startswith("templates/"):
        path = os.path.join(folder, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(start + b"value " + value + b"\n")
    print(i, os.path.relpath(path, folder))
PY
text_check() {
  local want=$1 label=$2 text=$3 with=${4:-gitleaks} rc
  (cd "$d" && python3 -I "$check" --read-text "$with") > "$tmp/out" 2>&1; rc=$?
  if [ "$rc" = "$want" ] && grep -qF -- "$text" "$tmp/out" && ! grep -qF -- "$made_up" "$tmp/out"; then
    ok "text check, rc $want: $label"
  else
    bad "text check gives rc $rc, not $want: $label"; grep -vF -- "$made_up" "$tmp/out" | head -n 40 | sed 's/^/    /'
  fi
}
fake() { printf '#!/bin/sh\ncat > /dev/null\n%s\n' "$2" > "$tmp/$1" && chmod +x "$tmp/$1" || exit 1; }

fixture notes.md "plain words"
text_check 2 "no scanner" "the text was not read" "$tmp/nowhere"
fake unknown 'echo "[]"; exit 1'
text_check 2 "the scanner ends with another code" "the scanner ended with 1" "$tmp/unknown"
fake quiet 'echo "[]"; exit 0'
text_check 2 "the scanner says all is well" "the scanner ended with 0" "$tmp/quiet"
fake short 'echo "[]"; exit 3'
text_check 2 "the scanner stops early" "did not read a stream to its end" "$tmp/short"
fake words 'echo "no report"; exit 3'
text_check 2 "the scanner gives no report" "the text was not read" "$tmp/words"
fake shape 'echo null; exit 3'
text_check 2 "the scanner gives a report of another shape" "the text was not read" "$tmp/shape"

if [ -n "$have_scanner" ]; then
  new_repo "$tmp/forms"
  python3 -I "$tmp/plain.py" "$d" "$made_up" > "$tmp/forms.list" || exit 1
  git -C "$d" add -Af . || exit 1
  (cd "$d" && python3 -I "$check" --read-text gitleaks) > "$tmp/forms.out" 2>&1; rc=$?
  line=$(head -n 1 <<< "$scans")
  dir_scan "$line --verbose --no-color"
  while read -r i path; do
    grep -qE "^File: +$path\$" "$tmp/out"; alone=$?
    if [ "$i" = 0 ] && [ "$alone" != 0 ]; then bad "the scan alone does not read an ordinary file"; fi
    if [ "$i" != 0 ] && [ "$alone" = 0 ]; then bad "form $i: the scan alone reads it, the row shows nothing"; fi
    if [ "$rc" = 1 ] && grep -qF "FOUND '$path' line 2: " "$tmp/forms.out"; then ok "form $i is read"; else bad "form $i is not read"; fi
  done < "$tmp/forms.list"
  python3 -I "$tmp/plain.py" "$d" none > /dev/null || exit 1
  text_check 0 "the same forms without a value" ", 0 finds"

  new_repo "$tmp/places"
  printf 'one\ntwo\nvalue %s\n' "$made_up" > "$d/a-first.txt"
  printf 'one\nvalue %s\nthree\n' "$made_up" > "$d/m-middle.txt"
  printf 'words\n' > "$d/n.txt"
  printf 'one\ntwo\nthree\nvalue %s' "$made_up" > "$d/z-last.txt"
  git -C "$d" add -A || exit 1
  text_check 1 "first file of a stream" "FOUND 'a-first.txt' line 3: "
  text_check 1 "middle file" "FOUND 'm-middle.txt' line 2: "
  text_check 1 "last file, no line end" "FOUND 'z-last.txt' line 4: "
  text_check 1 "nothing else" ", 3 finds"
  python3 -I -c 'open("'"$d"'/k.txt", "w").write("words\n" * 2000000)' && git -C "$d" add -A || exit 1
  text_check 1 "two streams, before the cut" "FOUND 'a-first.txt' line 3: "
  text_check 1 "two streams, after the cut" "FOUND 'z-last.txt' line 4: "
  text_check 1 "two streams and the long file" "in 3 streams, 3 finds"

  new_repo "$tmp/dense"
  awk -v v="$made_up" 'BEGIN { for (i = 0; i < 20000; i++) print "value " v }' > "$d/a.txt"
  git -C "$d" add -A || exit 1
  text_check 1 "no value is cut in two" "streams, 20000 finds"
  half="$(python3 -I -c 'import random
random.seed(13811)
print("".join(random.choice("BCDFGHJKLMNPQRSTVWXZ") + random.choice("23456789") for _ in range(18)))')"
  awk -v v="$half" 'BEGIN { for (i = 0; i < 5000; i++) printf "api_key =\n    %s\n", v }' > "$d/a.txt"
  text_check 1 "no pair of lines is cut in two" "streams, 5000 finds"
  python3 -I -c 'import base64, random
random.seed(13811)
name = "PRIVATE KEY-----"
for _ in range(40):
    print("-----BEGIN " + name, base64.encodebytes(random.getrandbits(56000).to_bytes(7000, "big")).decode() + "-----END " + name, sep="\n")' > "$d/a.txt"
  text_check 1 "no block of 9,500 bytes is cut in two" "streams, 40 finds"
  python3 -I -c 'import base64, random
random.seed(13811)
name = "PRIVATE KEY-----"
print("words\n" * 3000 + "-----BEGIN " + name, base64.encodebytes(random.getrandbits(112000).to_bytes(14000, "big")).decode() + "-----END " + name, sep="\n")' > "$d/a.txt"
  text_check 1 "a block longer than the overlap is a find" "FOUND 'a.txt' line 3001: private-key-longer-than-the-overlap"

  new_repo "$tmp/gap"
  printf 'api_key =\n' > "$d/a.txt"
  printf '%s\n' "$half" > "$d/b.txt"
  git -C "$d" add -A || exit 1
  text_check 0 "nothing is found across two files" ", 0 finds"

  new_repo "$tmp/utf16"
  python3 -I -c 'import sys
for name, form in (("le.txt", "utf-16-le"), ("be.txt", "utf-16-be")):
    open(sys.argv[1] + "/" + name, "wb").write(("\ufeffvalue " + sys.argv[2] + "\n").encode(form))' "$d" "$made_up" || exit 1
  git -C "$d" add -A || exit 1
  text_check 1 "UTF-16 text, little endian" "FOUND 'le.txt' line 1: "
  text_check 1 "UTF-16 text, big endian" "FOUND 'be.txt' line 1: "

  new_repo "$tmp/packed"
  for path in node_modules/a.gz vendor/bundle/a.gz; do
    mkdir -p "$d/${path%/*}"
    python3 -I "$tmp/pack.py" "$d/$path" "value $made_up" line-fits gz || exit 1
  done
  python3 -I "$tmp/pack.py" "$d/b.zip" "plain words" zip || exit 1
  git -C "$d" add -Af . || exit 1
  text_check 1 "a gz the scan alone leaves out, 1" "FOUND 'node_modules/a.gz' line 2: "
  text_check 1 "a gz the scan alone leaves out, 2" "FOUND 'vendor/bundle/a.gz' line 2: "
  text_check 1 "a refused packed file is counted" "not text, not read: 1 .zip"

  sum="$(python3 -I -c 'import random, string
random.seed(13811)
print("".join(random.choice(string.ascii_letters + string.digits) for _ in range(43)) + "=")')"
  new_repo "$tmp/sums"
  mkdir "$d/m"
  printf 'a.org/token v1.0.0 h1:%s\n' "$sum" > "$d/m/go.sum"
  git -C "$d" add -A || exit 1
  text_check 0 "a go.sum line with its checksum" ", 0 finds"
  printf 'token x h1:%s\n' "$sum" > "$d/m/go.sum"
  text_check 1 "a line that is no module row keeps its value" "FOUND 'm/go.sum' line 1: "
  {
    printf 'a.org/%s v1.0.0 h1:%s\n' "$made_up" "$sum"
    printf 'a.org/a v1.0.0 h1:%s %s\n' "$sum" "$made_up"
    printf 'a.org/a v1.0.0 h1:%s%s\n' "$sum" "$made_up"
  } > "$d/m/go.sum"
  for at in 1 2 3; do text_check 1 "a value beside a checksum, $at" "FOUND 'm/go.sum' line $at: "; done

  new_repo "$tmp/other"
  printf 'a\0b' > "$d/a.png"; printf 'a\0b' > "$d/b.png"; printf 'a\0b' > "$d/c"; ln -s c "$d/link"
  git -C "$d" add -A || exit 1
  text_check 0 "files with a NUL byte are counted" "with a NUL byte, read: 2 .png, 1 no ending"
  text_check 0 "a link is counted" "not text, not read: 1 link"
  mkdir -p "$d/vendor/bundle"
  printf 'a\0b\n\0\nvalue %s\n' "$made_up" > "$d/vendor/bundle/a.txt"
  printf 'a\0value %s\0b' "$made_up" > "$d/z.bin"
  git -C "$d" add -Af . || exit 1
  text_check 1 "a text with NUL bytes is read" "FOUND 'vendor/bundle/a.txt' line 3: "
  text_check 1 "a value between two NUL bytes is read" "FOUND 'z.bin' line 1: "
  new_repo "$tmp/ending"
  printf 'a\0b' > "$d/x.a"$'\n'"::error::b"
  git -C "$d" add -A || exit 1
  text_check 0 "a line break in an ending stays on its line" '1 .a\n::error::b'
  rm "$d/x.a"$'\n'"::error::b"
  text_check 2 "a tracked file is missing" "the text was not read: "
  d="$root"
  text_check 0 "every tracked file" ", 0 finds"
  tail -n 3 "$tmp/out"
fi

echo "-- names and contents that fit stay green --"
for name in notes.md archive.lzma.md gzip.txt x.lz.md zip; do
  fixture "$name" "a .gz and a .zip in the text"
  check_says 0 "$name" " 0 packed, 0 refused"
done
d="$tmp/none"
mkdir "$d" && git -C "$d" init -q || exit 1
check_says 2 "an empty file list is no pass" "cannot list the tracked files"

echo "-- this tree --"
d="$root"
check_says 0 "every tracked file" ", 0 refused"
tail -n 1 "$tmp/out"
new_repo "$tmp/tree"
git -C "$root" ls-files > "$tmp/files" || exit 1
packed=0
while IFS= read -r file; do
  packed=$((packed + 1))
  cp "$root/$file" "$d/$packed-${file##*/}" || exit 1
done < <(grep -iE '\.(gz|bz2|xz|zip|tar)$' "$tmp/files")
git -C "$d" add -A || exit 1
[ -z "$have_scanner" ] || scans_say 0 "the $packed packed files of this tree"

echo
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
