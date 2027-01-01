#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2059 # A && B || C is the sibling suites' check() idiom; the backticks in fixtures are literal fence text; a case's printf format IS its fixture
set -u
here="$(cd "$(dirname "$0")" && pwd)"
uw="$here/unwire-user-claude-md.sh"
fails=0
ok()   { echo "ok - $1"; }
bad()  { echo "FAIL - $1"; fails=$((fails+1)); }
check(){ [ "$2" = "$3" ] && ok "$1" || bad "$1: [$2]!=[$3]"; }
same() { cmp -s "$2" "$3" && ok "$1" || { bad "$1: bytes differ"; diff "$2" "$3" | head -20; }; }
gone() { [ ! -e "$2" ] && [ ! -L "$2" ] && ok "$1" || bad "$1: still present: $2"; }
there(){ [ -e "$2" ] && ok "$1" || bad "$1: missing: $2"; }
has()  { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1: output lacks [$2]"; printf '%s\n' "$3" | head -5 ;; esac; }
td="$(mktemp -d "${TMPDIR:-/tmp}/unwire-ucm-suite.XXXXXX")" || { echo "cannot create a scratch dir -- not running against /" >&2; exit 1; }
trap 'chmod -R u+rw "$td" 2>/dev/null; rm -rf "$td"' EXIT
export TMPDIR="$td/tmp"; mkdir -p "$TMPDIR"

B='<!-- BEGIN HIMMEL:working-principles -->'
E='<!-- END HIMMEL:working-principles -->'
BLOCK="$(printf '%s\n## Working principles\n- think first\n%s' "$B" "$E")"
run(){ out="$(bash "$uw" "$@" 2>&1)"; rc=$?; }
strip(){
  local n="$1" f="$td/$1.md"
  printf -- "$2" "$BLOCK" > "$f"; cp "$f" "$td/$n.before"; printf -- "$3" > "$td/$n.expect"
  run "$f"
  check "$n: rc 0" "$rc" 0
  same  "$n: surrounding bytes identical" "$f" "$td/$n.expect"
  same  "$n: backup is the file as found" "$f.himmel-uninstall-backup" "$td/$n.before"
}
noop(){
  local n="$1" f="$td/$1.md"
  printf -- "$2" > "$f"; cp "$f" "$td/$n.before"
  run "$f"
  check "$n: rc 0" "$rc" 0
  has   "$n: says nothing to strip" "nothing to strip" "$out"
  same  "$n: file left byte-identical" "$f" "$td/$n.before"
  gone  "$n: no backup written" "$f.himmel-uninstall-backup"
}

noop  empty        ''
noop  whitespace   '\n\n  \n\t\n'
noop  no-marker    '# mine\nsimplicity first\n'
noop  prose        'notes about <!-- BEGIN HIMMEL:working-principles --> in prose\n'
there "empty: a 0-byte file with no block is kept" "$td/empty.md"

f="$td/block-only.md"; printf '%s\n' "$BLOCK" > "$f"; run "$f"
check "block-only: rc 0" "$rc" 0
gone  "block-only: install-created file removed" "$f"
gone  "block-only: no backup for a file that held nothing of the operator's" "$f.himmel-uninstall-backup"
has   "block-only: says why it was removed" "install created it" "$out"
f="$td/was-empty.md"; printf '\n%s\n' "$BLOCK" > "$f"; cp "$f" "$td/was-empty.before"; run "$f"
check "was-empty: rc 0" "$rc" 0
there "was-empty: the operator's file is kept" "$f"
check "was-empty: and is empty again" "$(wc -c < "$f" | tr -d " ")" 0
same  "was-empty: backup is the file as found" "$f.himmel-uninstall-backup" "$td/was-empty.before"
has   "was-empty: says it was empty before install" "empty again" "$out"
strip was-newline '\n\n%s\n' '\n'

f="$td/fc-yes.md"; printf '\n%s\n' "$BLOCK" > "$f"
run --file-created yes "$f"
check "fc-yes: rc 0" "$rc" 0
check "fc-yes: a blank line above the block is the user's, as install writes none into a file it creates" "$(wc -c < "$f" | tr -d " ")" 1
f="$td/fc-yes-only.md"; printf '%s\n' "$BLOCK" > "$f"
run --file-created yes "$f"
check "fc-yes-only: rc 0" "$rc" 0
gone "fc-yes-only: deleted" "$f"
gone "fc-yes-only: no backup for a file install created" "$f.himmel-uninstall-backup"
has  "fc-yes-only: says why it was removed" "install created it" "$out"

f="$td/fc-no.md"; printf '%s\n' "$BLOCK" > "$f"
run --file-created no "$f"
check "fc-no: rc 0" "$rc" 0
there "fc-no: file kept, never deleted" "$f"
check "fc-no: and is empty" "$(wc -c < "$f" | tr -d " ")" 0
there "fc-no: backup taken" "$f.himmel-uninstall-backup"
has  "fc-no: says empty again" "empty again" "$out"

mkdir -p "$td/fc-dots"; printf '%s\n' "$BLOCK" > "$td/fc-dots/CLAUDE.md"
ln -s "$td/fc-dots/CLAUDE.md" "$td/fc-symlink.md"
run --file-created yes "$td/fc-symlink.md"
check "fc-symlink-yes: rc 0" "$rc" 0
[ -L "$td/fc-symlink.md" ] && ok "fc-symlink-yes: link preserved" || bad "fc-symlink-yes: link deleted"
check "fc-symlink-yes: target emptied" "$(wc -c < "$td/fc-dots/CLAUDE.md" | tr -d " ")" 0

run --file-created bogus "$td/fc-invalid-target.md"
check "fc-invalid: rc 2" "$rc" 2

roundtrip(){ local n="$1" created="$2" line_end="$3" f="$td/$1.md"
  printf -- "$4" "$BLOCK" > "$f"; printf -- "$5" > "$td/$n.expect"
  run --file-created "$created" --line-end-added "$line_end" "$f"
  check "$n: rc 0" "$rc" 0; same "$n: exactly the user's bytes" "$f" "$td/$n.expect"; }
roundtrip line-end          no  yes 'top\n%s\n'           'top'
roundtrip line-end-blank    no  yes 'top\n\n%s\n'         'top\n'
roundtrip line-end-after    no  yes 'top\n%s\nbottom\n'   'top\nbottom\n'
roundtrip line-end-crlf     no  yes 'top\r\n%s\n'         'top\r\n'
roundtrip line-end-after-cr no  after-cr 'top\r\n%s\n'   'top\r'
roundtrip created-above     yes no  'top\n\n%s\n'         'top\n\n'
roundtrip created-below     yes no  '\n%s\nbottom\n'      '\nbottom\n'
run --line-end-added maybe "$td/line-end.md"; check "line-end-added: a value that is not yes or no: rc 2" "$rc" 2

f="$td/only.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"; cp "$f" "$td/only.before"
run --only-block "$B
another text
$E" "$f"
check "only-block: another block than the one checked: rc 1" "$rc" 1
same "only-block: file left byte-identical" "$f" "$td/only.before"
has "only-block: says why" "changed since it was checked" "$out"
run --only-block "$BLOCK" "$f"
check "only-block: the block that was checked goes: rc 0" "$rc" 0; check "only-block: stripped" "$(cat "$f")" top

mkdir -p "$td/latebin"
for late in appended created; do
  f="$td/late-$late.md"; created=no; before='top\n\n'
  if [ "$late" = created ]; then created=yes; before=''; fi
  printf "$before"'%s\n' "$BLOCK" > "$f"; cp "$f" "$td/late-$late.expect"; echo "typed meanwhile" >> "$td/late-$late.expect"
  printf '%s\n' '#!/bin/sh' "\"$(command -v tail)\" \"\$@\"; rc=\$?" "echo 'typed meanwhile' >> \"$f\"" 'exit $rc' > "$td/latebin/tail"; chmod +x "$td/latebin/tail"
  out="$(PATH="$td/latebin:$PATH" bash "$uw" --file-created "$created" "$f" 2>&1)"; rc=$?
  same "late-$late: a line written while the block is removed stays" "$f" "$td/late-$late.expect"
  check "late-$late: rc 1" "$rc" 1
  has "late-$late: says what happened" "was changed while" "$out"
  rm -f "$td/latebin/tail"; run --file-created "$created" "$f"
  check "late-$late: the next run removes the block: rc 0" "$rc" 0
  check "late-$late: and keeps the line" "$(tail -n 1 "$f")" "typed meanwhile"
done

f="$td/late-nul.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"
printf '%s\n' '#!/bin/sh' "\"$(command -v tail)\" \"\$@\"; rc=\$?" "printf '\\000' >> \"$f\"" 'exit $rc' > "$td/latebin/tail"; chmod +x "$td/latebin/tail"
PATH="$td/latebin:$PATH" bash "$uw" "$f" >/dev/null 2>&1; check "late-nul: a NUL byte written meanwhile is noticed: rc 1" "$?" 1
rm -f "$td/latebin/tail"
f="$td/late-nul-to-one.md"; printf 'a\000b\n\n%s\n' "$BLOCK" > "$f"; tr '\000' '\001' < "$f" > "$td/nul-to-one.expect"
printf '%s\n' '#!/bin/sh' "\"$(command -v tail)\" \"\$@\"; rc=\$?" "cat \"$td/nul-to-one.expect\" > \"$f\"" 'exit $rc' > "$td/latebin/tail"; chmod +x "$td/latebin/tail"
PATH="$td/latebin:$PATH" bash "$uw" "$f" >/dev/null 2>&1; check "late-nul-to-one: a NUL byte replaced by a 0x01 byte is noticed: rc 1" "$?" 1
same "late-nul-to-one: the edit stays" "$f" "$td/nul-to-one.expect"
rm -f "$td/latebin/tail"
f="$td/block-nul.md"; printf 'top\n\n%s\n## Working principles\n- think\000 first\n%s\n' "$B" "$E" > "$f"; cp "$f" "$td/block-nul.before"
run --only-block "$BLOCK" "$f"
check "block-nul: a NUL byte inside the block makes it another block: rc 1" "$rc" 1
same "block-nul: file left byte-identical" "$f" "$td/block-nul.before"
for created in yes no; do
  f="$td/late-mv-$created.md"; before='top\n\n'; [ "$created" = no ] || before=''
  printf "$before"'%s\n' "$BLOCK" > "$f"; cp "$f" "$td/late-mv.expect"; echo "typed at the last moment" >> "$td/late-mv.expect"
  printf 'older backup\n' > "$f.himmel-uninstall-backup"
  printf '%s\n' '#!/bin/sh' "[ -e \"$f.done\" ] || { : > \"$f.done\"; echo 'typed at the last moment' >> \"$f\"; }" "exec \"$(command -v mv)\" \"\$@\"" > "$td/latebin/mv"; chmod +x "$td/latebin/mv"
  PATH="$td/latebin:$PATH" bash "$uw" --file-created "$created" "$f" >/dev/null 2>&1; check "late-mv-$created: a line written right before the file moves: rc 1" "$?" 1
  same "late-mv-$created: the file is back with the line" "$f" "$td/late-mv.expect"
  check "late-mv-$created: an older backup is not replaced" "$(cat "$f.himmel-uninstall-backup")" "older backup"
  check "late-mv-$created: nothing is left beside it" "$(find "$td" -name "late-mv-$created.md.himmel-removing*" -o -name "late-mv-$created.md.himmel-new*" | wc -l | tr -d " ")" 0
done
f="$td/late-new.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"; cp "$f" "$td/late-new.before"
printf '%s\n' '#!/bin/sh' "case \"\$*\" in *himmel-uninstall-backup) echo 'saved anew' > \"$f\" ;; esac" "exec \"$(command -v mv)\" \"\$@\"" > "$td/latebin/mv"
PATH="$td/latebin:$PATH" bash "$uw" "$f" >/dev/null 2>&1; check "late-new: a file saved anew while the old one is set aside: rc 1" "$?" 1
check "late-new: the new save stays" "$(cat "$f")" "saved anew"
same "late-new: the version before it is the backup" "$f.himmel-uninstall-backup" "$td/late-new.before"
for how in before-the-move at-the-move link-to-a-folder; do
  f="$td/late-dir-$how.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"; cp "$f" "$td/late-dir.before"; mkdir -p "$td/late-dir-there"
  case "$how" in before*) at='*himmel-uninstall-backup'; make="mkdir \"$f\"" ;; at*) at="*himmel-new*\" $f\""; make="mkdir \"$f\"" ;; *) at="*himmel-new*\" $f\""; make="ln -s \"$td/late-dir-there\" \"$f\"" ;; esac
  if [ "$how" = before-the-move ]; then printf '%s\n' '#!/bin/sh' "\"$(command -v mv)\" \"\$@\" || exit 1" "case \"\$*\" in $at) $make ;; esac" > "$td/latebin/mv"
  else printf '%s\n' '#!/bin/sh' "case \"\$*\" in $at) $make ;; esac" "exec \"$(command -v mv)\" \"\$@\"" > "$td/latebin/mv"; fi
  PATH="$td/latebin:$PATH" bash "$uw" "$f" >/dev/null 2>&1; check "late-dir $how: a folder in the file's place is not reported as done: rc 1" "$?" 1
  check "late-dir $how: nothing is put into it" "$(find "$f/" | wc -l | tr -d " ")" 1
  same "late-dir $how: the version before it is the backup" "$f.himmel-uninstall-backup" "$td/late-dir.before"
done
f="$td/late-link.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"; printf 'another file of the user\n' > "$td/late-link.other"
printf '%s\n' '#!/bin/sh' "case \"\$*\" in *himmel-new*) rm -f \"$f\"; ln -s \"$td/late-link.other\" \"$f\" ;; esac" "exec \"$(command -v cp)\" \"\$@\"" > "$td/latebin/cp"; chmod +x "$td/latebin/cp"
PATH="$td/latebin:$PATH" bash "$uw" "$f" >/dev/null 2>&1; check "late-link: a link put in the file's place meanwhile: rc 1" "$?" 1
check "late-link: the file it points to is untouched" "$(cat "$td/late-link.other")" "another file of the user"
check "late-link: the link stays, with nothing beside it" "$([ -L "$f" ] && find "$td" -name 'late-link.md*' | wc -l | tr -d " ")" 1
rm -f "$td/latebin/cp"
f="$td/late-bk-dir.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"; cp "$f" "$td/late-bk-dir.before"
printf '%s\n' '#!/bin/sh' "case \"\$*\" in *himmel-uninstall-backup) mkdir \"$f.himmel-uninstall-backup\" ;; esac" "exec \"$(command -v mv)\" \"\$@\"" > "$td/latebin/mv"
PATH="$td/latebin:$PATH" bash "$uw" "$f" >/dev/null 2>&1; check "late-bk-dir: a folder in the backup's place: rc 1" "$?" 1
same "late-bk-dir: the file is back" "$f" "$td/late-bk-dir.before"
check "late-bk-dir: nothing is put into the folder" "$(find "$f.himmel-uninstall-backup" | wc -l | tr -d " ")" 1
rm -f "$td/latebin/mv"
f="$td/bk-locked.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"; cp "$f" "$td/bk-locked.before"; printf 'locked backup\n' > "$f.himmel-uninstall-backup"; chmod 444 "$f.himmel-uninstall-backup"
if [ -w "$f.himmel-uninstall-backup" ]; then echo "SKIP - bk-locked: a read-only file is still writable here (root)"
else
  run "$f"; check "bk-locked: a read-only backup is not replaced: rc 1" "$rc" 1
  check "bk-locked: the backup stays" "$(cat "$f.himmel-uninstall-backup")" "locked backup"; same "bk-locked: file left byte-identical" "$f" "$td/bk-locked.before"
fi
mkdir -p "$td/shut"; f="$td/shut/CLAUDE.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"; cp "$f" "$td/shut.before"; : > "$f.himmel-uninstall-backup"; chmod 555 "$td/shut"
if [ -w "$td/shut" ]; then echo "SKIP - shut: a read-only folder is still writable here (root)"
else
  run "$f"; check "shut: a file in a read-only folder is stripped in place: rc 0" "$rc" 0
  check "shut: stripped" "$(cat "$f")" top; same "shut: backup is the file as found" "$f.himmel-uninstall-backup" "$td/shut.before"
fi
chmod 755 "$td/shut"
f="$td/attr.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"
if python3 -c 'import os,sys; os.setxattr(sys.argv[1], "user.mine", b"1")' "$f" 2>/dev/null; then
  run "$f"; check "attr: an extended attribute stays on the file" "$(python3 -c 'import os,sys; print(os.listxattr(sys.argv[1]))' "$f")" "['user.mine']"
else echo "SKIP - attr: no extended attributes here"; fi
f="$td/open-writer.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"; chmod 640 "$f"
exec 7>> "$f"; run "$f"; echo "typed into the open file" >&7; exec 7>&-
check "open-writer: rc 0" "$rc" 0
check "open-writer: a line from a program that still holds the old file is kept" "$(cat "$f" "$f.himmel-uninstall-backup" | grep -c 'typed into the open file')" 1
check "open-writer: the file keeps its mode" "$(find "$f" -perm 640 | wc -l | tr -d " ")" 1
f="$td/twin.md"; printf 'top\n\n%s\n' "$BLOCK" > "$f"; ln "$f" "$td/twin-2.md"; run "$f"
check "twin: a file with a second name is stripped under both" "$(cat "$f" "$td/twin-2.md")" $'top\ntop'
f="$td/stale-aside.md"; printf '%s\n' "$BLOCK" > "$f"
bash -c 'echo "from a broken-off run" > "$2.himmel-removing.$$"; exec bash "$1" --file-created yes "$2"' _ "$uw" "$f" >/dev/null 2>&1
check "stale-aside: a file set aside by an earlier run is not overwritten" "$(cat "$f".himmel-removing.* 2>/dev/null)" "from a broken-off run"

strip before        'top\n\n%s\n'          'top\n'
strip before-noblank 'top\n%s\n'           'top\n'
strip after         '%s\nbottom\n'         'bottom\n'
strip both          'top\n\n%s\nbottom\n'  'top\nbottom\n'
strip both-multi    '# a\n\nb  \n\n%s\n\n## c\nd\n' '# a\n\nb  \n\n## c\nd\n'
strip after-nonl    'top\n\n%s\nbottom'    'top\nbottom'
strip end-nonl      'top\n\n%s'            'top\n'
printf 'top\n\n%s\n```\n%s\n```\n%s\n' "$B" "$B" "$E" > "$td/inner-fence-2.md"
run "$td/inner-fence-2.md"; check "inner-fence-2: a quoted marker inside our block is part of the block" "$rc" 0
check "inner-fence-2: only top remains" "$(cat "$td/inner-fence-2.md")" "top"

refuse2(){ local n="$1" dry; shift; local f="$td/$n.md"; printf '%s\n' "$@" > "$f"; cp "$f" "$td/$n.before"
  for dry in 1 0; do run "$f" "$dry"; check "$n (dry=$dry): rc 1" "$rc" 1; same "$n (dry=$dry): byte-identical" "$f" "$td/$n.before"
    has "$n (dry=$dry): names the file" "$f" "$out"; has "$n (dry=$dry): says by hand" "by hand" "$out"; done
  gone "$n: no backup" "$f.himmel-uninstall-backup"; }
refuse2 begin-no-end-2 top "$B" body bottom;            has "begin-no-end-2: counts" '1 BEGIN and 0 END' "$out"
refuse2 end-no-begin-2 top body "$E" bottom;            has "end-no-begin-2: counts" '0 BEGIN and 1 END' "$out"
refuse2 two-begins-2   top "$B" x "$B" y "$E" bottom;   has "two-begins-2: counts"   '2 BEGIN and 1 END' "$out"
refuse2 two-blocks-2   top "$B" x "$E" mid "$B" y "$E"; has "two-blocks-2: counts"   '2 BEGIN and 2 END' "$out"
refuse2 inverted-2     top "$E" body "$B" bottom;       has "inverted-2: says inverted" 'END above BEGIN' "$out"
refuse2 open-fence-2   top '```' 'never closed' "$B" body "$E" bottom; has "open-fence-2: names the fence" 'never closes' "$out"
printf 'top\r\n\r\n%s\r\nbody\r\n%s\r\nbottom\r\n' "$B" "$E" > "$td/crlf-2.md"; cp "$td/crlf-2.md" "$td/crlf-2.before"
run "$td/crlf-2.md"; check "crlf-2: rc 1" "$rc" 1; same "crlf-2: byte-identical" "$td/crlf-2.md" "$td/crlf-2.before"; has "crlf-2: says CRLF" CRLF "$out"
bash "$uw" --probe "$td/crlf-2.md" >/dev/null 2>&1; check "crlf-2: probe reports a marker present" "$?" 3

printf '# notes\n\nthe installer appends:\n\n```markdown\n%s\n## Working principles\n- think first\n%s\n```\n\nthat is all.\n' "$B" "$E" > "$td/fenced.md"
cp "$td/fenced.md" "$td/fenced.before"; run "$td/fenced.md"
check "fenced-only: rc 0" "$rc" 0
same  "fenced-only: a file about himmel is left byte-identical" "$td/fenced.md" "$td/fenced.before"
has   "fenced-only: reads as not wired" "nothing to strip" "$out"
gone  "fenced-only: no backup" "$td/fenced.md.himmel-uninstall-backup"
bash "$uw" --probe "$td/fenced.md" >/dev/null 2>&1; check "fenced-only: probe agrees (0)" "$?" 0
printf 'a\n  ~~~\n%s\n%s\n  ~~~~\nb\n' "$B" "$E" > "$td/fenced-tilde.md"; cp "$td/fenced-tilde.md" "$td/fenced-tilde.before"
run "$td/fenced-tilde.md"; check "fenced-tilde: rc 0" "$rc" 0; same "fenced-tilde: byte-identical" "$td/fenced-tilde.md" "$td/fenced-tilde.before"
printf 'a\n~~~\n```\n%s\n%s\n~~~\nb\n' "$B" "$E" > "$td/fenced-mixed.md"; cp "$td/fenced-mixed.md" "$td/fenced-mixed.before"
run "$td/fenced-mixed.md"; check "fenced-mixed: rc 0" "$rc" 0; same "fenced-mixed: byte-identical" "$td/fenced-mixed.md" "$td/fenced-mixed.before"
printf 'see ```x``` here\n\n%s\n' "$BLOCK" > "$td/inline-code.md"; run "$td/inline-code.md"
check "inline-code: rc 0" "$rc" 0; check "inline-code: block stripped, prose kept" "$(cat "$td/inline-code.md")" 'see ```x``` here'
printf 'docs:\n\n```\n%s\n%s\n```\n\n%s\nafter\n' "$B" "$E" "$BLOCK" > "$td/fenced-plus-real.md"
printf 'docs:\n\n```\n%s\n%s\n```\nafter\n' "$B" "$E" > "$td/fenced-plus-real.expect"
run "$td/fenced-plus-real.md"; check "fenced-plus-real: rc 0" "$rc" 0
same "fenced-plus-real: quoted copy intact, real block gone" "$td/fenced-plus-real.md" "$td/fenced-plus-real.expect"
bash "$uw" --probe "$td/fenced-plus-real.md" >/dev/null 2>&1; check "fenced-plus-real: probe reads the result as clean" "$?" 0
printf 'mine\n\n%s\n\n```sh\nnever closed\n' "$BLOCK" > "$td/valid-block-then-open.md"
cp "$td/valid-block-then-open.md" "$td/valid-block-then-open.before"
printf 'mine\n\n```sh\nnever closed\n' > "$td/valid-block-then-open.expect"
run "$td/valid-block-then-open.md"; check "valid-block-then-open: rc 0" "$rc" 0
same "valid-block-then-open: block stripped, open fence kept" "$td/valid-block-then-open.md" "$td/valid-block-then-open.expect"
same "valid-block-then-open: backup is the file as found" "$td/valid-block-then-open.md.himmel-uninstall-backup" "$td/valid-block-then-open.before"
bash "$uw" --probe "$td/valid-block-then-open.md" >/dev/null 2>&1; check "valid-block-then-open: probe 0 after" "$?" 0
printf 'docs:\n\n```\n%s\n%s\n```\n\n```sh\necho never closed\n' "$B" "$E" > "$td/fenced-then-open.md"
cp "$td/fenced-then-open.md" "$td/fenced-then-open.before"
run "$td/fenced-then-open.md"; check "fenced-then-open: rc 0" "$rc" 0
has "fenced-then-open: nothing to strip" "nothing to strip" "$out"
same "fenced-then-open: byte-identical" "$td/fenced-then-open.md" "$td/fenced-then-open.before"
gone "fenced-then-open: no backup" "$td/fenced-then-open.md.himmel-uninstall-backup"
bash "$uw" --probe "$td/fenced-then-open.md" >/dev/null 2>&1; check "fenced-then-open: probe 0" "$?" 0

run "$td/absent/CLAUDE.md"; check "absent: rc 0" "$rc" 0; has "absent: says so" "nothing to strip" "$out"
gone "absent: nothing created" "$td/absent"
bash "$uw" --probe "$td/absent/CLAUDE.md"; check "absent: probe 0" "$?" 0
printf 'mine\n\n%s\n' "$BLOCK" > "$td/unreadable.md"; cp "$td/unreadable.md" "$td/unreadable.before"; chmod 000 "$td/unreadable.md"
if [ -r "$td/unreadable.md" ]; then echo "SKIP - unreadable: chmod 000 is still readable here (root); case not exercised"
else
  for dry in 0 1; do run "$td/unreadable.md" "$dry"; check "unreadable (dry=$dry): rc 1" "$rc" 1; has "unreadable (dry=$dry): says cannot read" "cannot read" "$out"; done
  bash "$uw" --probe "$td/unreadable.md" 2>/dev/null; check "unreadable: probe 1" "$?" 1
  chmod 644 "$td/unreadable.md"; same "unreadable: byte-identical" "$td/unreadable.md" "$td/unreadable.before"
  gone "unreadable: no backup" "$td/unreadable.md.himmel-uninstall-backup"
fi
chmod 644 "$td/unreadable.md"
mkdir -p "$td/rel"
printf 'mine\n\n%s\nafter\n' "$BLOCK" > "$td/rel/rules=notes.md"; cp "$td/rel/rules=notes.md" "$td/rel/rules=notes.before"; printf 'mine\nafter\n' > "$td/rel/rules=notes.expect"
( cd "$td/rel" && bash "$uw" --probe "rules=notes.md" </dev/null >/dev/null 2>&1 ); check "assignment-shaped name: probe 3 before" "$?" 3
out="$( cd "$td/rel" && bash "$uw" "rules=notes.md" </dev/null 2>&1 )"; rc=$?
check "assignment-shaped name: rc 0" "$rc" 0
same  "assignment-shaped name: block stripped, surrounding bytes identical" "$td/rel/rules=notes.md" "$td/rel/rules=notes.expect"
same  "assignment-shaped name: backup is the file as found" "$td/rel/rules=notes.md.himmel-uninstall-backup" "$td/rel/rules=notes.before"
( cd "$td/rel" && bash "$uw" --probe "rules=notes.md" </dev/null >/dev/null 2>&1 ); check "assignment-shaped name: probe 0 after" "$?" 0
printf 'mine\n\n%s\n' "$BLOCK" > "$td/rel/rules=locked.md"; chmod 000 "$td/rel/rules=locked.md"
if [ -r "$td/rel/rules=locked.md" ]; then echo "SKIP - assignment-shaped unreadable: chmod 000 is still readable here (root); case not exercised"
else
  out="$( cd "$td/rel" && bash "$uw" "rules=locked.md" </dev/null 2>&1 )"; rc=$?
  check "assignment-shaped unreadable: rc 1" "$rc" 1; has "assignment-shaped unreadable: says cannot read" "cannot read" "$out"
  ( cd "$td/rel" && bash "$uw" --probe "rules=locked.md" </dev/null >/dev/null 2>&1 ); check "assignment-shaped unreadable: probe 1" "$?" 1
fi
chmod 644 "$td/rel/rules=locked.md"
mkdir -p "$td/dots"; printf 'mine\n\n%s\n' "$BLOCK" > "$td/dots/CLAUDE.md"; cp "$td/dots/CLAUDE.md" "$td/symlink.before"
ln -s "$td/dots/CLAUDE.md" "$td/symlink.md"; run "$td/symlink.md"
check "symlink: rc 0" "$rc" 0
[ -L "$td/symlink.md" ] && ok "symlink: link preserved" || bad "symlink: link replaced by a file"
check "symlink: target stripped exactly" "$(cat "$td/dots/CLAUDE.md")" mine
same  "symlink: backup beside the link is the file as found" "$td/symlink.md.himmel-uninstall-backup" "$td/symlink.before"
printf 'mine\n\n%s\n' "$BLOCK" > "$td/bk-symlink.md"; cp "$td/bk-symlink.md" "$td/bk-symlink.before"
printf 'unrelated sentinel\n' > "$td/bk-sentinel"; ln -s "$td/bk-sentinel" "$td/bk-symlink.md.himmel-uninstall-backup"
run "$td/bk-symlink.md"
check "backup-symlink: rc 1" "$rc" 1
has   "backup-symlink: names the backup path" "bk-symlink.md.himmel-uninstall-backup" "$out"
has   "backup-symlink: says untouched" "left untouched" "$out"
same  "backup-symlink: file byte-identical" "$td/bk-symlink.md" "$td/bk-symlink.before"
check "backup-symlink: symlink target untouched" "$(cat "$td/bk-sentinel")" "unrelated sentinel"
[ -L "$td/bk-symlink.md.himmel-uninstall-backup" ] && ok "backup-symlink: the planted link is kept" || bad "backup-symlink: link removed or replaced"
printf 'mine\n\n%s\n' "$BLOCK" > "$td/bk-dir.md"; cp "$td/bk-dir.md" "$td/bk-dir.before"; mkdir "$td/bk-dir.md.himmel-uninstall-backup"
run "$td/bk-dir.md"
check "backup-dir: rc 1" "$rc" 1
same  "backup-dir: file byte-identical" "$td/bk-dir.md" "$td/bk-dir.before"
[ -d "$td/bk-dir.md.himmel-uninstall-backup" ] && ok "backup-dir: directory kept" || bad "backup-dir: directory gone"
printf 'mine\n\n%s\n' "$BLOCK" > "$td/bk-hardlink.md"; cp "$td/bk-hardlink.md" "$td/bk-hardlink.before"
printf 'twin sentinel\n' > "$td/bk-twin"; ln "$td/bk-twin" "$td/bk-hardlink.md.himmel-uninstall-backup"
run "$td/bk-hardlink.md"
check "backup-hardlink: rc 1" "$rc" 1
has   "backup-hardlink: names the backup path" "bk-hardlink.md.himmel-uninstall-backup" "$out"
has   "backup-hardlink: says hard link" "hard link" "$out"
has   "backup-hardlink: says untouched" "left untouched" "$out"
same  "backup-hardlink: file byte-identical" "$td/bk-hardlink.md" "$td/bk-hardlink.before"
check "backup-hardlink: twin untouched" "$(cat "$td/bk-twin")" "twin sentinel"
check "backup-hardlink: planted link still the twin" "$(cat "$td/bk-hardlink.md.himmel-uninstall-backup")" "twin sentinel"
[ "$td/bk-twin" -ef "$td/bk-hardlink.md.himmel-uninstall-backup" ] && ok "backup-hardlink: link count intact (same inode)" || bad "backup-hardlink: link broken or replaced"
bash "$uw" --probe "$td/bk-hardlink.md" >/dev/null 2>&1; check "backup-hardlink: probe 3 (still wired)" "$?" 3
mkdir -p "$td/fakebin"; printf '#!/bin/sh\nexit 1\n' > "$td/fakebin/find"; chmod +x "$td/fakebin/find"
printf 'mine\n\n%s\n' "$BLOCK" > "$td/bk-findfail.md"; cp "$td/bk-findfail.md" "$td/bk-findfail.before"
printf 'older backup\n' > "$td/bk-findfail.md.himmel-uninstall-backup"
out=$(PATH="$td/fakebin:$PATH" bash "$uw" "$td/bk-findfail.md" 2>&1); rc=$?
check "backup-findfail: rc 1" "$rc" 1
has   "backup-findfail: says the inspection failed" "could not check" "$out"
has   "backup-findfail: says untouched" "left untouched" "$out"
same  "backup-findfail: file byte-identical" "$td/bk-findfail.md" "$td/bk-findfail.before"
check "backup-findfail: older backup not replaced" "$(cat "$td/bk-findfail.md.himmel-uninstall-backup")" "older backup"
printf 'mine\n\n%s\n' "$BLOCK" > "$td/bk-file.md"; cp "$td/bk-file.md" "$td/bk-file.before"; printf 'older backup\n' > "$td/bk-file.md.himmel-uninstall-backup"
run "$td/bk-file.md"
check "backup-file: rc 0" "$rc" 0
same  "backup-file: backup is now the file as found" "$td/bk-file.md.himmel-uninstall-backup" "$td/bk-file.before"
check "backup-file: stripped" "$(cat "$td/bk-file.md")" mine
printf '%s\n' "$BLOCK" > "$td/dots/AGENTS.md"; ln -s "$td/dots/AGENTS.md" "$td/symlink-only.md"; run "$td/symlink-only.md"
check "symlink-only: rc 0" "$rc" 0
[ -L "$td/symlink-only.md" ] && ok "symlink-only: link never deleted" || bad "symlink-only: link gone"
check "symlink-only: target emptied" "$(wc -c < "$td/dots/AGENTS.md" | tr -d " ")" 0

mkdir -p "$td/bsdbin"
printf '%s\n' '#!/bin/sh' 'if [ "$1" = "-n" ] && [ "$2" = "0" ]; then echo "head: illegal line count -- 0" >&2; exit 1; fi' "exec $(command -v head) \"\$@\"" > "$td/bsdbin/head"
chmod +x "$td/bsdbin/head"
f="$td/bsd-head.md"; printf '%s\nafter\n' "$BLOCK" > "$f"; printf 'after\n' > "$td/bsd-head.expect"
out="$(PATH="$td/bsdbin:$PATH" bash "$uw" "$f" 2>&1)"; rc=$?
check "bsd-head: block at line 1 strips without head -n 0: rc 0" "$rc" 0
same  "bsd-head: block at line 1 strips without head -n 0: bytes" "$f" "$td/bsd-head.expect"

f="$td/twice.md"; printf 'top\n\n%s\nbottom\n' "$BLOCK" > "$f"; cp "$f" "$td/twice.before"
run "$f"; check "twice: first run rc 0" "$rc" 0
cp "$f" "$td/twice.after1"
run "$f"; check "twice: second run rc 0" "$rc" 0; has "twice: second run is a no-op" "nothing to strip" "$out"
same "twice: file unchanged by the second run" "$f" "$td/twice.after1"
same "twice: backup still the ORIGINAL (not re-taken from the stripped file)" "$f.himmel-uninstall-backup" "$td/twice.before"
f="$td/dry.md"; printf 'top\n\n%s\nbottom\n' "$BLOCK" > "$f"; cp "$f" "$td/dry.before"
run "$f" 1; check "dry: rc 0" "$rc" 0; has "dry: previews" "DRY: would strip himmel working-principles block from $f" "$out"
has "dry: names the backup" "$f.himmel-uninstall-backup" "$out"
same "dry: file untouched" "$f" "$td/dry.before"; gone "dry: no backup written" "$f.himmel-uninstall-backup"

printf 'top\n\n%s\nbottom\n' "$BLOCK" > "$td/probe.md"
bash "$uw" --probe "$td/probe.md"; check "probe: intact block -> 3" "$?" 3
printf 'top\n%s\n' "$E" > "$td/probe-frag.md"
bash "$uw" --probe "$td/probe-frag.md"; check "probe: lone END fragment -> 3" "$?" 3
printf 'top\n' > "$td/probe-none.md"
bash "$uw" --probe "$td/probe-none.md"; check "probe: no marker -> 0" "$?" 0
bash "$uw" --probe >/dev/null 2>&1; check "probe: missing path -> usage 2" "$?" 2
bash "$uw" >/dev/null 2>&1; check "no args -> usage 2" "$?" 2

printf 'top\n\n%s\nbottom\n' "$BLOCK" > "$td/ext.md"; cp "$td/ext.md" "$td/ext.before"
out="$(bash "$uw" --extract "$td/ext.md")"; rc=$?
check "extract: intact block -> rc 0" "$rc" 0
check "extract: prints exactly the BEGIN..END lines" "$out" "$BLOCK"
same  "extract: file untouched" "$td/ext.md" "$td/ext.before"
gone  "extract: no backup written" "$td/ext.md.himmel-uninstall-backup"
printf 'top\n' > "$td/ext-none.md"
bash "$uw" --extract "$td/ext-none.md" >/dev/null 2>&1; check "extract: no marker -> 3" "$?" 3
bash "$uw" --extract "$td/ext-missing.md" >/dev/null 2>&1; check "extract: missing file -> 3" "$?" 3
printf 'top\n%s\nbody\n' "$B" > "$td/ext-noend.md"
out="$(bash "$uw" --extract "$td/ext-noend.md" 2>/dev/null)"; rc=$?
check "extract: BEGIN with no END -> 1" "$rc" 1; check "extract: torn block prints nothing" "$out" ""
printf 'top\nbody\n%s\n' "$E" > "$td/ext-nobegin.md"
bash "$uw" --extract "$td/ext-nobegin.md" >/dev/null 2>&1; check "extract: END with no BEGIN -> 1" "$?" 1
printf '%s\nbottom\n%s\n' "$BLOCK" "$BLOCK" > "$td/ext-dup.md"
out="$(bash "$uw" --extract "$td/ext-dup.md" 2>/dev/null)"; rc=$?
check "extract: duplicated block -> 1" "$rc" 1; check "extract: duplicated block prints nothing" "$out" ""
printf 'top\n%s\r\nx\n%s\n' "$B" "$E" > "$td/ext-crlf.md"
bash "$uw" --extract "$td/ext-crlf.md" >/dev/null 2>&1; check "extract: CRLF marker -> 1" "$?" 1
bash "$uw" --extract >/dev/null 2>&1; check "extract: missing path -> usage 2" "$?" 2

check "hermetic: no temp files left by the helper" "$(find "$TMPDIR" -type f | wc -l | tr -d " ")" 0

echo
if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILURE(S)"; exit 1; fi
