#!/usr/bin/env bash
# Tests for scripts/memory/memory-snapshot.sh (take | verify | restore --expect).
#
# Synthetic fixtures only, in a sandbox store; nothing here reads or writes a
# real memory dir. Every run of the script under test sees a PATH WITHOUT
# sha256sum plus a `shasum -a 256` shim (the stock-macOS shape), so the suite
# also proves the hashing goes through scripts/lib/sha256-bin.sh.
#
# Roles in restore: B = the before-snapshot, C = the checkpoint (--expect),
# L = the live store.
set -uo pipefail

SNAPSHOT="$(cd "$(dirname "$0")" && pwd)/memory-snapshot.sh"

FAILED=0; SB="$(mktemp -d "${TMPDIR:-/tmp}/memsnap.XXXXXX")" || exit 2
[ -d "$SB" ] || exit 2
trap 'rm -rf "$SB"' EXIT
MEM="$SB/mem"; SNAPS="$SB/snaps"; BIN="$SB/bin"
mkdir -p "$BIN"

ok() { if "${@:2}"; then echo "PASS $1"; else echo "FAIL $1"; FAILED=1; fi; }
assert_rc() { if [ "$3" = "$2" ]; then echo "PASS $1 (rc=$3)"; else echo "FAIL $1 (want $2, got $3)"; FAILED=1; fi; }
has() { grep -qF -- "$2" <<< "$1"; }
lacks() { ! grep -qF -- "$2" <<< "$1"; }
body() { [ "$(cat "$MEM/$1" 2>/dev/null; echo x)" = "$2"$'\n'x ]; }

for t in awk sed grep sort comm find cp mv mkdir rmdir date cat rm ls dirname basename \
         cmp chmod git tr head tail wc uniq env mktemp touch diff cut readlink stat uname sleep; do
    p="$(command -v "$t" 2>/dev/null || true)"
    case "$p" in /*) ln -s "$p" "$BIN/$t" ;; esac
done
REAL_SHA="$(command -v sha256sum || true)"; REAL_ARGS=""
if [ -z "$REAL_SHA" ]; then REAL_SHA="$(command -v shasum)"; REAL_ARGS="-a 256"; fi
# shellcheck disable=SC2016  # the shim body is literal text, expanded when the shim runs
printf '#!/bin/sh\necho "$*" >> "%s/shasum.log"\n[ "$1" = "-a" ] && shift 2\nexec "%s" %s "$@"\n' "$SB" "$REAL_SHA" "$REAL_ARGS" > "$BIN/shasum"
chmod +x "$BIN/shasum"

snap() { PATH="$BIN" MEMDIR="$MEM" "$BASH" "$SNAPSHOT" "$@"; }
w() { printf '%s\n' "$2" > "$MEM/$1"; }

fresh() {
    rm -rf "$MEM" "$SNAPS"; mkdir -p "$MEM" "$SNAPS"
    w MEMORY.md '- [hub](hub.md) — h'
    w hub.md hub
    w a.md alpha
    w b.md bravo
    w c.md charlie
    printf '{"n":1}\n' > "$MEM/.capture-log.jsonl"
}
pass() {
    snap take "$SNAPS/A" >/dev/null
    w a.md alpha-pass; w MEMORY.md '- [hub](hub.md) — h2'; rm -f "$MEM/b.md"; w sub.md sub
    snap take "$SNAPS/B" >/dev/null
}
removed_dir() { find "$SNAPS" -maxdepth 1 -type d -name 'A.removed-*' | head -1; }

fresh; pass
out="$(snap restore "$SNAPS/A" --expect "$SNAPS/B" 2>&1)"; rc=$?
assert_rc "S1 restore round trip" 0 "$rc"
snap verify "$SNAPS/A" >/dev/null 2>&1; assert_rc "S1 verify A after restore" 0 "$?"
RD="$(removed_dir)"
ok "S1 added file moved to .removed- dir" test -n "$RD" -a -f "$RD/sub.md"
ok "S1 added file gone from the store" test ! -e "$MEM/sub.md"
ok "S1 restore lists the moved file" has "$out" "sub.md"

fresh; snap take "$SNAPS/A" >/dev/null
snap verify "$SNAPS/A" >/dev/null 2>&1; assert_rc "S2 verify equal" 0 "$?"
printf '%s\n' alphA > "$MEM/a.md"
out="$(snap verify "$SNAPS/A" 2>&1)"; rc=$?
assert_rc "S2 verify one changed byte" 1 "$rc"
ok "S2 verify names the changed file" has "$out" "a.md"
ok "S2 verify names only that file" lacks "$out" "b.md"
w a.md alpha; w new.md n; rm -f "$MEM/c.md"
out="$(snap verify "$SNAPS/A" 2>&1)"; rc=$?
assert_rc "S2 verify added and deleted" 1 "$rc"
ok "S2 verify lists the added file" has "$out" "new.md"
ok "S2 verify lists the deleted file" has "$out" "c.md"

fresh; pass
w a.md other-writer
out="$(snap restore "$SNAPS/A" --expect "$SNAPS/B" 2>&1)"; rc=$?
assert_rc "S3 conflict exits 1" 1 "$rc"
ok "S3 other writer's bytes kept" body a.md other-writer
ok "S3 conflict names the file" has "$out" "a.md"
ok "S3 clean file still restored" body MEMORY.md '- [hub](hub.md) — h'

fresh; pass
w late.md late
out="$(snap restore "$SNAPS/A" --expect "$SNAPS/B" 2>&1)"; rc=$?
assert_rc "S4 added since checkpoint exits 0" 0 "$rc"
ok "S4 the file survives" body late.md late
ok "S4 listed as added since the checkpoint" has "$out" "added since the checkpoint"
ok "S4 listing names the file" has "$out" "late.md"

fresh; pass
rm -f "$MEM/a.md"
out="$(snap restore "$SNAPS/A" --expect "$SNAPS/B" 2>&1)"; rc=$?
assert_rc "S5 conflict exits 1" 1 "$rc"
ok "S5 not recreated" test ! -e "$MEM/a.md"
ok "S5 conflict names the file" has "$out" "a.md"

fresh; pass
snap restore "$SNAPS/A" --expect "$SNAPS/B" >/dev/null 2>&1; assert_rc "S6 restore" 0 "$?"
ok "S6 deleted file recreated" body b.md bravo

fresh; pass
printf '{"n":2}\n{"n":3}\n' >> "$MEM/.capture-log.jsonl"
before="$(cat "$MEM/.capture-log.jsonl")"
snap restore "$SNAPS/A" --expect "$SNAPS/B" >/dev/null 2>&1; assert_rc "S7 restore" 0 "$?"
ok "S7 capture log byte-identical" test "$(cat "$MEM/.capture-log.jsonl")" = "$before"
ok "S7 capture log not in the snapshot" test ! -e "$SNAPS/A/.capture-log.jsonl"
snap verify "$SNAPS/A" >/dev/null 2>&1; assert_rc "S7 verify ignores the capture log" 0 "$?"

fresh; pass
out="$(snap restore "$SNAPS/A" 2>&1)"; rc=$?
assert_rc "S8 no --expect" 2 "$rc"
ok "S8 store untouched" body a.md alpha-pass

fresh; pass
w sub.md sub-other
out="$(snap restore "$SNAPS/A" --expect "$SNAPS/B" 2>&1)"; rc=$?
assert_rc "S9 conflict exits 1" 1 "$rc"
ok "S9 file stays in the store" body sub.md sub-other
ok "S9 nothing moved" test -z "$(removed_dir)"
ok "S9 conflict names the file" has "$out" "sub.md"

fresh; pass
w c.md c-other-writer
out="$(snap restore "$SNAPS/A" --expect "$SNAPS/B" 2>&1)"; rc=$?
assert_rc "S10 skip exits 0" 0 "$rc"
ok "S10 other writer's bytes stay" body c.md c-other-writer

BIN2="$SB/bin2"; mkdir -p "$BIN2"; cp -P "$BIN"/* "$BIN2"/; rm -f "$BIN2/shasum"
printf '#!/bin/sh\nexit 1\n' > "$BIN2/shasum"; chmod +x "$BIN2/shasum"
fresh
out="$(PATH="$BIN2" MEMDIR="$MEM" "$BASH" "$SNAPSHOT" take "$SNAPS/A" 2>&1)"; rc=$?
assert_rc "S11 take with a failing hasher" 2 "$rc"
ok "S11 manifest holds no empty digest" test -z "$(awk -F'\t' '$1 == ""' "$SNAPS/A/.snapshot-manifest" 2>/dev/null)"

BIN3="$SB/bin3"; mkdir -p "$BIN3"; cp -P "$BIN"/* "$BIN3"/; rm -f "$BIN3/shasum"
# shellcheck disable=SC2016  # the shim body is literal text, expanded when the shim runs
printf '#!/bin/sh\ncase "$*" in *"%s/mem/"*) exit 1 ;; esac\n[ "$1" = "-a" ] && shift 2\nexec "%s" %s "$@"\n' "$SB" "$REAL_SHA" "$REAL_ARGS" > "$BIN3/shasum"
chmod +x "$BIN3/shasum"
fresh; pass
w b.md other-writer
out="$(PATH="$BIN3" MEMDIR="$MEM" "$BASH" "$SNAPSHOT" restore "$SNAPS/A" --expect "$SNAPS/B" 2>&1)"; rc=$?
assert_rc "S12 unhashable live file exits 1" 1 "$rc"
ok "S12 the live bytes stay" body b.md other-writer
ok "S12 conflict names the file" has "$out" "b.md"

fresh; pass
mkdir "$MEM/b.md"
out="$(snap restore "$SNAPS/A" --expect "$SNAPS/B" 2>&1)"; rc=$?
assert_rc "S13 directory in place of a file exits 1" 1 "$rc"
ok "S13 nothing copied into the directory" test -z "$(ls -A "$MEM/b.md")"

fresh; rm -f "$MEM"/*.md
out="$(snap take "$SNAPS/E" 2>&1)"; rc=$?
assert_rc "S14 empty store take" 0 "$rc"

gitfresh() {
    fresh; git -C "$MEM" init -q . && git -C "$MEM" config user.email t@example.invalid && git -C "$MEM" config user.name t
    mkdir -p "$MEM/.git/info" && printf '.capture-log.jsonl\n' > "$MEM/.git/info/exclude"
    git -C "$MEM" add -A && git -C "$MEM" commit -q -m seed
}
gitfresh; w a.md alpha-dirty; w new.md n; rm -f "$MEM/b.md"
out="$(snap take "$SNAPS/A" --pre-pass slim 2>&1)"; rc=$?
assert_rc "G1 take --pre-pass on a dirty store" 0 "$rc"
ok "G1 HEAD subject is pre-pass <key>" test "$(git -C "$MEM" log -1 --format=%s)" = "pre-pass slim"
ok "G1 the commit holds the dirty a.md" test "$(git -C "$MEM" show HEAD:a.md)" = alpha-dirty
ok "G1 the commit holds the added file" test "$(git -C "$MEM" show HEAD:new.md)" = n
ok "G1 the commit drops the deleted file" test -z "$(git -C "$MEM" ls-tree --name-only HEAD b.md)"
ok "G1 the working tree is untouched" body a.md alpha-dirty
ok "G1 the capture log is not committed" test -z "$(git -C "$MEM" ls-tree --name-only HEAD .capture-log.jsonl)"
ok "G1 the snapshot dir is still written" test -f "$SNAPS/A/a.md"
ok "G1 output names the commit" has "$out" "$(git -C "$MEM" rev-parse HEAD)"

gitfresh
n0="$(git -C "$MEM" rev-list --count HEAD)"
snap take "$SNAPS/A" >/dev/null 2>&1; assert_rc "G2 plain take on a git store" 0 "$?"
ok "G2 plain take adds no commit" test "$(git -C "$MEM" rev-list --count HEAD)" = "$n0"

fresh
out="$(snap take "$SNAPS/A" --pre-pass slim 2>&1)"; rc=$?
assert_rc "G3 non-git store refuses" 2 "$rc"
ok "G3 refusal names git" has "$out" "git"
ok "G3 no snapshot dir written" test ! -e "$SNAPS/A"

fresh; mkdir -p "$SB/outer" && git -C "$SB/outer" init -q . && rm -rf "$SB/outer/mem" && mv "$MEM" "$SB/outer/mem" && MEM="$SB/outer/mem"
out="$(snap take "$SNAPS/A" --pre-pass slim 2>&1)"; rc=$?
assert_rc "G4 store inside another repo refuses" 2 "$rc"
ok "G4 the outer repo got no commit" test -z "$(git -C "$SB/outer" log --format=%s 2>/dev/null)"
MEM="$SB/mem"

gitfresh; printf '*.md\n' > "$MEM/.gitignore"; w ign.md ignored-body
snap take "$SNAPS/A" --pre-pass slim >/dev/null 2>&1; assert_rc "G6 take --pre-pass, topic files ignored by git" 0 "$?"
ok "G6 an ignored topic file is in the commit" test "$(git -C "$MEM" show HEAD:ign.md)" = ignored-body
gitfresh; printf '*.md\n*.tmp\n' > "$MEM/.gitignore"; mkdir "$MEM/sub"; printf 'deep\n' > "$MEM/sub/deep.md"; printf 'x\n' > "$MEM/ign.tmp"
snap take "$SNAPS/A" --pre-pass slim >/dev/null 2>&1; assert_rc "G8 take --pre-pass, ignored files below the top level" 0 "$?"
ok "G8 an ignored file in a subdirectory is not forced in" test -z "$(git -C "$MEM" ls-tree -r --name-only HEAD sub)"
ok "G8 an ignored top-level file is forced in, as the snapshot copies it" test "$(git -C "$MEM" show HEAD:ign.tmp)" = x

gitfresh; mkdir -p "$SNAPS/A"; : > "$SNAPS/A/x"; n0="$(git -C "$MEM" rev-list --count HEAD)"; w a.md alpha-dirty
snap take "$SNAPS/A" --pre-pass slim >/dev/null 2>&1; assert_rc "G7 non-empty snapshot dir refuses" 2 "$?"
ok "G7 no commit was made" test "$(git -C "$MEM" rev-list --count HEAD)" = "$n0"

gitfresh; git -C "$MEM" config --unset user.email; w a.md alpha-dirty
GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null snap take "$SNAPS/A" --pre-pass slim >/dev/null 2>&1; assert_rc "G9 take --pre-pass with no git identity configured" 0 "$?"
ok "G9 the commit is authored by the fallback identity" test "$(git -C "$MEM" log -1 --format=%an)" = himmel-memory

gitfresh; rm -f "$MEM/.git/info/exclude"; rmdir "$MEM/.git/info"; w a.md alpha-dirty
snap take "$SNAPS/A" --pre-pass slim >/dev/null 2>&1; assert_rc "G5 take --pre-pass, capture log not ignored" 0 "$?"
ok "G5 the capture log still stays out of the commit" test -z "$(git -C "$MEM" ls-tree --name-only HEAD .capture-log.jsonl)"
ok "G5 the dirty file is in the commit" test "$(git -C "$MEM" show HEAD:a.md)" = alpha-dirty

OTHER="$SB/other"
otherfresh() {
    rm -rf "$OTHER"; mkdir -p "$OTHER"
    git -C "$OTHER" init -q . && git -C "$OTHER" config user.email t@example.invalid && git -C "$OTHER" config user.name t
    printf 'other\n' > "$OTHER/o.md"; git -C "$OTHER" add -A && git -C "$OTHER" commit -q -m other-seed
}
for gv in GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE; do
    case "$gv" in
        GIT_DIR) gval="$OTHER/.git" ;;
        GIT_WORK_TREE) gval="$OTHER" ;;
        GIT_INDEX_FILE) gval="$OTHER/.git/index" ;;
    esac
    gitfresh; otherfresh; w a.md alpha-dirty
    n0="$(git -C "$MEM" rev-list --count HEAD)"; o0="$(git -C "$OTHER" rev-parse HEAD)"; oi0="$(git -C "$OTHER" ls-files --stage)"
    env "$gv=$gval" PATH="$BIN" MEMDIR="$MEM" "$BASH" "$SNAPSHOT" take "$SNAPS/A" --pre-pass slim >/dev/null 2>&1; rc=$?
    assert_rc "E1 take --pre-pass with $gv exported at another repo" 0 "$rc"
    ok "E1 $gv: the store got the pre-pass commit" test "$(git -C "$MEM" log -1 --format=%s)" = "pre-pass slim"
    ok "E1 $gv: the commit holds the dirty file" test "$(git -C "$MEM" show HEAD:a.md)" = alpha-dirty
    ok "E1 $gv: the store gained exactly one commit" test "$(git -C "$MEM" rev-list --count HEAD)" = "$((n0 + 1))"
    ok "E1 $gv: the other repo's HEAD is unmoved" test "$(git -C "$OTHER" rev-parse HEAD)" = "$o0"
    ok "E1 $gv: the other repo's index is untouched" test "$(git -C "$OTHER" ls-files --stage)" = "$oi0"
    ok "E1 $gv: the other repo's tree is clean" test "$(git -C "$OTHER" status --porcelain 2>&1; echo rc=$?)" = "rc=0"
done

ok "P1 sha256sum hidden from the script's PATH" test -z "$(PATH="$BIN"; command -v sha256sum)"
ok "P1 the shasum shim was used" test -s "$SB/shasum.log"
cpw=c; cpw="${cpw}p"
ok "P2 no command line here names $cpw on the memory path" \
    test -z "$(grep -nE "(^|[;&|[:space:]])${cpw}[[:space:]][^#]*MEM" "$0")"

if [ "$FAILED" -eq 0 ]; then echo "ALL PASS"; else echo "SOME FAILED"; exit 1; fi
