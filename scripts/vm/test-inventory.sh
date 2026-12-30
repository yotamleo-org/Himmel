#!/usr/bin/env bash
# test-inventory.sh — hermetic coverage for scripts/vm/lib/inventory.sh and
# scripts/vm/lib/invdiff.py (copied from the earlier
# round-trip harness). Runs the guest-side inventory against a FIXTURE $HOME
# on this host: one changed byte in one file must move exactly one line of
# home.sha, and invdiff.py must name that path. No VM, no network; `sudo` is a
# no-op shim so /etc is never read.
#
# Platform guard (linux-only): the inventory runs on an Ubuntu guest (GNU find
# -printf, sha256sum).
#
# Usage: bash scripts/vm/test-inventory.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
INV="$REPO_ROOT/scripts/vm/lib/inventory.sh"
DIFF="$REPO_ROOT/scripts/vm/lib/invdiff.py"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-inventory.XXXXXX") || exit 1
LA="t$$-a"; LB="t$$-b"; LC="t$$-c"; LD="t$$-d"; LE="t$$-e"
trap 'rm -rf "$WORK" "/tmp/inv-$LA" "/tmp/inv-$LB" "/tmp/inv-$LC" "/tmp/inv-$LD" "/tmp/inv-$LE" "${CAN:-}"' EXIT

FAILED=0
pass() { echo "PASS $1"; }
fail_case() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

for f in "$INV" "$DIFF"; do
    if [ ! -f "$f" ]; then
        fail_case "T1 inventory + invdiff — $f does not exist"
        echo "RESULT: $FAILED failure(s)"; exit 1
    fi
done

FIXHOME="$WORK/home"; mkdir -p "$FIXHOME/sub" "$WORK/bin"
printf 'alpha\n' > "$FIXHOME/a.txt"
printf 'bravo\n' > "$FIXHOME/sub/b.txt"
printf 'charlie\n' > "$FIXHOME/c.txt"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/sudo"; chmod +x "$WORK/bin/sudo"
before=$(cd "$FIXHOME" && find . | sort)

run_inv() { HOME="$FIXHOME" PATH="$WORK/bin:$PATH" bash "$INV" "$1" >"$WORK/inv-$1.out" 2>&1; }

run_inv "$LA"; rc_a=$?
printf 'brave\n' > "$FIXHOME/sub/b.txt"
run_inv "$LB"; rc_b=$?

HAVE_FIND_PRINTF=1
find "$WORK" -maxdepth 0 -printf '' >/dev/null 2>&1 || HAVE_FIND_PRINTF=0

if [ "$HAVE_FIND_PRINTF" = 0 ]; then
    echo "SKIP T1: find lacks -printf on this platform (inventory.sh runs on a GNU guest)"
elif [ "$rc_a" -eq 0 ] && [ "$rc_b" -eq 0 ] \
   && [ -s "/tmp/inv-$LA/MANIFEST" ] && [ -s "/tmp/inv-$LA/home.sha" ] && [ -s "/tmp/inv-$LA/home.meta" ]; then
    pass "T1 inventory exits 0 and writes home.meta, home.sha and a MANIFEST under /tmp/inv-<label>"
else
    # shellcheck disable=SC2012  # diagnostic listing only
    fail_case "T1 inventory rc=$rc_a/$rc_b, outputs: $(ls "/tmp/inv-$LA" 2>&1 | tr '\n' ' ')"; fi

shadiff=$(diff "/tmp/inv-$LA/home.sha" "/tmp/inv-$LB/home.sha")
gone=$(grep -c '^<' <<< "$shadiff")
came=$(grep -c '^>' <<< "$shadiff")
if [ "$gone" -eq 1 ] && [ "$came" -eq 1 ] && grep -q "sub/b.txt" <<< "$shadiff"; then
    pass "T2 changing one byte of one file changes exactly one line of home.sha"
else fail_case "T2 home.sha differs by -$gone/+$came line(s): $shadiff"; fi

out=$(INVDIFF_BASE=/tmp python3 "$DIFF" "$LA" "$LB" 2>&1); rc=$?
changed=$(sed -n '/CONTENT-CHANGED/,/^$/p' <<< "$out")
if [ "$rc" -eq 0 ] && grep -q 'added=0 removed=0 content-changed=1' <<< "$out" \
   && grep -qF "$FIXHOME/sub/b.txt" <<< "$changed" \
   && ! grep -qE 'a\.txt|c\.txt' <<< "$changed"; then
    pass "T3 invdiff.py names that one path (and only it) as content-changed"
else fail_case "T3 invdiff rc=$rc output: $out"; fi

after=$(cd "$FIXHOME" && find . | sort)
if [ "$before" = "$after" ]; then pass "T4 the inventory left the fixture \$HOME untouched (read-only)"
else fail_case "T4 \$HOME changed: $(diff <(echo "$before") <(echo "$after"))"; fi

out=$(env -u INVDIFF_BASE python3 "$DIFF" "$LA" "$LB" 2>&1); rc=$?
if [ "$rc" -ne 0 ] && grep -qF "scripts/vm/lib/inv/inv-$LA" <<< "$out"; then
    pass "T5 with INVDIFF_BASE unset invdiff.py reads <script dir>/inv (the 3324 default)"
else fail_case "T5 default base rc=$rc: $out"; fi

CAN=$(mktemp -d /tmp/test-inv-canary.XXXXXX) || exit 1; printf 'keep\n' > "$CAN/keep"
out=$(HOME="$FIXHOME" PATH="$WORK/bin:$PATH" bash "$INV" "$LA/../$(basename "$CAN")" 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 2 ] && [ -f "$CAN/keep" ] && grep -q 'invalid label' <<< "$out"; then
    pass "T6a a traversal label is refused (rc 2) and the canary outside /tmp/inv-* survives"
else fail_case "T6a rc=$rc canary=$([ -f "$CAN/keep" ] && echo kept || echo DELETED): $out"; fi
# shellcheck disable=SC2016  # 'x$(id)' is a literal label; it must NOT expand
for bad in 'a b' 'a;b' 'x$(id)' 'a/b' '.*/x'; do
    out=$(HOME="$FIXHOME" PATH="$WORK/bin:$PATH" bash "$INV" "$bad" 2>&1 >/dev/null); rc=$?
    if [ "$rc" -eq 2 ] && grep -q 'invalid label' <<< "$out" && [ ! -e "/tmp/inv-$bad" ]; then
        pass "T6b label '$bad' refused with rc 2 and no /tmp/inv-<label> created"
    else fail_case "T6b label '$bad' rc=$rc: $out"; rm -rf "/tmp/inv-$bad"; fi
done
out=$(HOME="$FIXHOME" PATH="$WORK/bin:$PATH" bash "$INV" 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 2 ] && grep -q 'invalid label' <<< "$out"; then pass "T6c a missing label is refused with rc 2"
else fail_case "T6c missing label rc=$rc: $out"; fi
out=$(HOME="$FIXHOME" PATH="$WORK/bin:$PATH" bash "$INV" '' 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 2 ] && grep -q 'invalid label' <<< "$out" && [ ! -e /tmp/inv- ]; then pass "T6c an empty label is refused with rc 2 and /tmp/inv- is not created"
else fail_case "T6c empty label rc=$rc: $out"; fi

mkdir -p "$WORK/bin-badsha" "$WORK/bin-badsudo" "$WORK/bin-badprobe"
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin-badsha/sha256sum"; chmod +x "$WORK/bin-badsha/sha256sum"
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin-badsudo/sudo";     chmod +x "$WORK/bin-badsudo/sudo"
for t in du df ps; do printf '#!/bin/sh\nexit 1\n' > "$WORK/bin-badprobe/$t"; chmod +x "$WORK/bin-badprobe/$t"; done
out=$(HOME="$FIXHOME" PATH="$WORK/bin-badsha:$WORK/bin:$PATH" bash "$INV" "$LC" 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && grep -q 'required collection failed: home.sha' <<< "$out"; then
    pass "T7a a failing sha256sum fails the inventory and names home.sha"
else fail_case "T7a rc=$rc: $out"; fi
out=$(HOME="$FIXHOME" PATH="$WORK/bin-badsudo:$WORK/bin:$PATH" bash "$INV" "$LD" 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && grep -q 'required collection failed: etc.sha' <<< "$out"; then
    pass "T7b a failing sudo fails the inventory and names etc.sha"
else fail_case "T7b rc=$rc: $out"; fi
out=$(HOME="$FIXHOME" PATH="$WORK/bin-badprobe:$WORK/bin:$PATH" bash "$INV" "$LE" 2>&1 >/dev/null); rc=$?
if [ "$HAVE_FIND_PRINTF" = 0 ]; then
    echo "SKIP T7c: find lacks -printf on this platform (inventory.sh runs on a GNU guest)"
elif [ "$rc" -eq 0 ] && ! grep -q 'required collection failed' <<< "$out"; then
    pass "T7c failing optional probes (du, df, ps) stay fail-open: rc 0"
else fail_case "T7c rc=$rc: $out"; fi

mkdir -p "$WORK/tools" "$WORK/pm/none"
for t in bash rm mkdir find sort xargs sha256sum ls cat id du df ps grep wc sed; do
    p=$(type -P "$t") && ln -s "$p" "$WORK/tools/$t"
done
stub() {
    local dir="$WORK/pm/$1" tool="$2"
    shift 2
    mkdir -p "$dir"
    { echo '#!/bin/sh'; [ "$#" -eq 0 ] || printf "echo '%s'\n" "$@"; } >"$dir/$tool"
    chmod +x "$dir/$tool"
}
PMOUT="$WORK/pm-out"
pm_inv() { INV_BASE="$PMOUT" HOME="$FIXHOME" PATH="$WORK/pm/$1:$WORK/bin:$WORK/tools" bash "$INV" "$2" >"$WORK/inv-$2.out" 2>&1; }
pm_diff() { INVDIFF_BASE="$PMOUT" python3 "$DIFF" "$1" "$2" 2>&1; }

for pm in dpkg-query pacman; do
    p=""
    [ "$pm" != dpkg-query ] || p="installed "
    same=("${p}bash 5.2-1" "${p}libc6 2.39" "${p}lib 1.0" "${p}libc6 2.39")
    [ "$pm" != dpkg-query ] || same+=("config-files gone 0.9")
    stub "$pm-base" "$pm" "${p}bash 5.2-1" "${p}libc6 2.39" "${p}lib 1.0"
    stub "$pm-same" "$pm" "${same[@]}"
    stub "$pm-extra" "$pm" "${p}bash 5.2-1" "${p}libc6 2.39" "${p}lib 1.0" "${p}extra 2.0"
    stub "$pm-newer" "$pm" "${p}bash 5.2-1" "${p}libc6 2.39" "${p}lib 1.1"
    stub "$pm-empty" "$pm"
    mkdir -p "$WORK/pm/$pm-fail"
    printf '#!/bin/sh\nexit 1\n' >"$WORK/pm/$pm-fail/$pm"; chmod +x "$WORK/pm/$pm-fail/$pm"
    for v in base same extra newer; do pm_inv "$pm-$v" "t$$-p-$pm-$v"; done

    out=$(pm_diff "t$$-p-$pm-base" "t$$-p-$pm-extra"); rc=$?
    if [ "$rc" -eq 0 ] && grep -qF "== packages: added=['extra 2.0'] removed=[] changed=[]" <<< "$out"; then
        pass "T10 $pm: a package present only in the second inventory is named as added"
    else fail_case "T10 $pm rc=$rc: $out"; fi
    out=$(pm_diff "t$$-p-$pm-base" "t$$-p-$pm-same"); rc=$?
    if [ "$rc" -eq 0 ] && ! grep -qE 'bash 5|libc6|lib 1|gone' <<< "$out"; then
        pass "T11 $pm: an unchanged package list names no package (control)"
    else fail_case "T11 $pm rc=$rc: $out"; fi
    out=$(pm_diff "t$$-p-$pm-base" "t$$-p-$pm-newer"); rc=$?
    if [ "$rc" -eq 0 ] && grep -qF "== packages: added=[] removed=[] changed=['lib 1.0 => 1.1']" <<< "$out"; then
        pass "T12 $pm: a changed version is named as changed"
    else fail_case "T12 $pm rc=$rc: $out"; fi
    pm_inv "$pm-empty" "t$$-p-$pm-empty"; rc=$?
    out=$(cat "$WORK/inv-t$$-p-$pm-empty.out")
    if [ "$rc" -ne 0 ] && grep -q 'required collection failed: packages' <<< "$out"; then
        pass "T13 $pm: an empty package list fails the inventory"
    else fail_case "T13 $pm rc=$rc: $out"; fi
    pm_inv "$pm-fail" "t$$-p-$pm-fail"; rc=$?
    out=$(cat "$WORK/inv-t$$-p-$pm-fail.out")
    if [ "$rc" -ne 0 ] && grep -q 'required collection failed: packages' <<< "$out"; then
        pass "T7d $pm: a failing package list fails the inventory"
    else fail_case "T7d $pm rc=$rc: $out"; fi
done
if [ "$HAVE_FIND_PRINTF" = 0 ]; then echo "SKIP T14, T16, T17, T19: find lacks -printf on this platform (inventory.sh runs on a GNU guest)"
else
pm_inv none "t$$-p-none"; rc=$?
out=$(cat "$WORK/inv-t$$-p-none.out")
if [ "$rc" -eq 0 ] && ! grep -q 'required collection failed: packages' <<< "$out"; then
    pass "T14 with neither dpkg-query nor pacman the package list stays optional (control)"
else fail_case "T14 rc=$rc: $out"; fi

stub arch-both pacman "bash 5.2-1"
stub arch-both dpkg-query
pm_inv arch-both "t$$-p-arch"; rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'bash 5.2-1' "$PMOUT/inv-t$$-p-arch/pkgs.txt"; then
    pass "T16 an empty dpkg database beside pacman does not fail the inventory"
else fail_case "T16 rc=$rc: $(cat "$WORK/inv-t$$-p-arch.out")"; fi
stub two pacman "tool 1.0"
stub two dpkg-query "installed bash 5.2-1"
pm_inv two "t$$-p-two"; rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'bash 5.2-1' "$PMOUT/inv-t$$-p-two/pkgs.txt" && grep -qx 'tool 1.0' "$PMOUT/inv-t$$-p-two/pkgs.txt"; then
    pass "T19 where both tools list packages, both lists are recorded"
else fail_case "T19 rc=$rc: $(cat "$WORK/inv-t$$-p-two.out")"; fi
stub game dpkg-query "installed bash 5.2-1"
printf '#!/bin/sh\nexit 1\n' >"$WORK/pm/game/pacman"; chmod +x "$WORK/pm/game/pacman"
pm_inv game "t$$-p-game"; rc=$?
if [ "$rc" -eq 0 ] && grep -qx 'bash 5.2-1' "$PMOUT/inv-t$$-p-game/pkgs.txt"; then
    pass "T17 a pacman that lists nothing does not displace dpkg-query"
else fail_case "T17 rc=$rc: $(cat "$WORK/inv-t$$-p-game.out")"; fi
fi
arch_stub() {
    mkdir -p "$WORK/pm/$1"
    {
        echo '#!/bin/sh'
        echo 'case "$*" in *binary:Package*) s=":" ;; *) s="" ;; esac'
        shift
        for a in "$@"; do echo "echo \"installed libc6\${s:+:$a} 2.39\""; done
    } >"$WORK/pm/${WHICH}/dpkg-query"
    chmod +x "$WORK/pm/${WHICH}/dpkg-query"
}
for WHICH in multi-both multi-one; do
    case $WHICH in multi-both) arch_stub "$WHICH" amd64 i386 ;; *) arch_stub "$WHICH" amd64 ;; esac
    pm_inv "$WHICH" "t$$-p-$WHICH"
done
out=$(pm_diff "t$$-p-multi-both" "t$$-p-multi-one"); rc=$?
if [ "$rc" -eq 0 ] && grep -qF "removed=['libc6:i386 2.39']" <<< "$out"; then
    pass "T18 removing one of two architectures of a package is named"
else fail_case "T18 rc=$rc: $out"; fi

mkfix() {
    mkdir -p "$WORK/invs/inv-$1"; : > "$WORK/invs/inv-$1/etc.sha"; : > "$WORK/invs/inv-$1/sys.meta"
    : > "$WORK/invs/inv-$1/tmp.meta"; : > "$WORK/invs/inv-$1/home.sha"
}
m() { printf '%s\t%s\t%s\t%s\t%s\n' "$@"; }
mkfix ma; mkfix mb
{ m d 755 4096 /h/dir ''; m f 644 3 /h/perm ''; m l 777 4 /h/link /old; m f 644 3 /h/typed ''; m f 644 3 /h/same ''; } > "$WORK/invs/inv-ma/home.meta"
{ m d 755 4096 /h/dir ''; m f 600 3 /h/perm ''; m l 777 4 /h/link /new; m d 755 4096 /h/typed ''; m f 644 3 /h/same ''; } > "$WORK/invs/inv-mb/home.meta"
m f 755 9 /usr/local/x '' > "$WORK/invs/inv-ma/sys.meta"
m f 700 9 /usr/local/x '' > "$WORK/invs/inv-mb/sys.meta"
out=$(INVDIFF_BASE="$WORK/invs" python3 "$DIFF" ma mb 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grep -q 'meta-changed=3' <<< "$out" \
   && grep -qF '/h/perm: f 644 => f 600' <<< "$out" \
   && grep -qF '/h/link: l 777 -> /old => l 777 -> /new' <<< "$out" \
   && grep -qF '/h/typed: f 644 => d 755' <<< "$out" \
   && ! grep -qF '/h/same' <<< "$out" && ! grep -qF '/h/dir' <<< "$out" \
   && grep -qF "meta-changed=['/usr/local/x']" <<< "$out"; then
    pass "T8 invdiff reports a chmod, a symlink retarget and a file->dir replacement (and only those)"
else fail_case "T8 rc=$rc: $out"; fi

mkfix ea; mkfix eb
: > "$WORK/invs/inv-ea/home.meta"; : > "$WORK/invs/inv-eb/home.meta"
printf '%s\n' '\h1  /h/we\\ird' '\h1  /h/nl\nname' '\h1  /h/lit\\nx' 'h1  /h/plain' > "$WORK/invs/inv-ea/home.sha"
printf '%s\n' '\h2  /h/we\\ird' '\h2  /h/nl\nname' '\h2  /h/lit\\nx' 'h2  /h/plain' > "$WORK/invs/inv-eb/home.sha"
out=$(INVDIFF_BASE="$WORK/invs" python3 "$DIFF" ea eb 2>&1); rc=$?
if [ "$rc" -eq 0 ] && grep -q 'content-changed=4' <<< "$out" \
   && grep -qF '/h/we\ird' <<< "$out" && ! grep -qF '/h/we\\ird' <<< "$out" \
   && grep -qF '/h/lit\nx' <<< "$out" && ! grep -qF '/h/lit\\nx' <<< "$out" \
   && grep -qFx '   /h/nl' <<< "$out" && grep -qFx 'name' <<< "$out"; then
    pass "T9 invdiff decodes escaped sha256sum records (backslash, newline, leading backslash)"
else fail_case "T9 rc=$rc: $out"; fi

mkfix vanilla; mkfix uninstalled
: > "$WORK/invs/inv-vanilla/home.meta"; : > "$WORK/invs/inv-uninstalled/home.meta"
printf '%s\n' '## global node_modules' 'bash 5.2-1' > "$WORK/invs/inv-vanilla/pkgs.txt"
printf '%s\n' '## global node_modules' 'bash 5.2-1' > "$WORK/invs/inv-uninstalled/pkgs.txt"
out=$(INVDIFF_BASE="$WORK/invs" python3 "$DIFF" vanilla uninstalled 2>&1); rc=$?
err=$(python3 -I "$REPO_ROOT/scripts/verify/t3-inv-offenders.py" "$WORK/invs" "" "" <<< "$out" 2>&1 >/dev/null); orc=$?
if [ "$rc" -eq 0 ] && [ "$orc" -eq 4 ] && grep -q 'no package section in vanilla, uninstalled' <<< "$err"; then
    pass "T15 an inventory without a package section ends the verdict with exit 4 and says so"
else fail_case "T15 invdiff rc=$rc offenders rc=$orc: $err"; fi

echo
if [ "$FAILED" -eq 0 ]; then echo "RESULT: all passed"; exit 0; fi
echo "RESULT: $FAILED failure(s)"; exit 1
