#!/usr/bin/env bash
# Regenerates the fixture /proc trees and cases.tsv beside this file.
# Each case is a chain of hop kinds, caller first, pid 1 last; pids are 100, 101, ...
# Usage: bash gen.sh   (rewrites every case directory)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CHIEF=1a5045050284d6c5bb3f3e1d80827a0b8b7183357b6a28544549bb59804fdbae
OTHER=ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32
CLAUDE_EXE=/home/u/.local/share/claude/versions/2.1.337
AGY_EXE=/home/u/.local/bin/agy
T3_EXE=/tmp/.mount_T3-x/t3code
find "$HERE" -mindepth 1 -maxdepth 1 -type d -exec rm -rf {} +
printf 'case\tstart\trole\tnearest\n' > "$HERE/cases.tsv"

put() {
    printf '%b' "$3" > "$1/$2"
}

mkhop() {
    local root="$1" pid="$2" ppid="$3" kind="$4" d comm exe argv env="" status=1 envfile=1
    d="$root/$pid"; mkdir -p "$d"
    case "$kind" in
        bash) comm=bash; exe=/usr/bin/bash; argv=bash ;;
        sys) comm=systemd; exe=/usr/lib/systemd/systemd; argv=/sbin/init ;;
        t3code) comm=t3code; exe=$T3_EXE; argv=$T3_EXE ;;
        t3codedel) comm=t3code; exe="$T3_EXE (deleted)"; argv=$T3_EXE ;;
        claude) comm=claude; exe=$CLAUDE_EXE; argv=/home/u/.local/bin/claude ;;
        claudeleg) comm=claude; exe=$CLAUDE_EXE; argv=/home/u/.local/bin/claude; env='HIMMEL_CONSOLE_LEG=1\0' ;;
        claudeexe) comm=claude; exe=/home/u/bin/claude; argv=/home/u/bin/claude ;;
        claudenode) comm=claude; exe=/usr/bin/node; argv=node ;;
        claudedel) comm=claude; exe="$CLAUDE_EXE (deleted)"; argv=/home/u/.local/bin/claude ;;
        agy) comm=agy; exe=$AGY_EXE; argv="$AGY_EXE\\0acp\\0--gemini-dir\\0/h/$CHIEF\\0--app-data-dir\\0x"; env='HIMMEL_CONSOLE=1\0' ;;
        agyleg) comm=agy; exe=$AGY_EXE; argv="$AGY_EXE\\0acp\\0--gemini-dir\\0/h/$CHIEF\\0--app-data-dir\\0x"; env='HIMMEL_CONSOLE=1\0HIMMEL_CONSOLE_LEG=1\0' ;;
        agynoenv) comm=agy; exe=$AGY_EXE; argv="$AGY_EXE\\0acp\\0--gemini-dir\\0/h/$CHIEF\\0--app-data-dir\\0x" ;;
        agyworker) comm=agy; exe=$AGY_EXE; argv="$AGY_EXE\\0acp\\0--gemini-dir\\0/h/$OTHER\\0--app-data-dir\\0x"; env='HIMMEL_CONSOLE=1\0' ;;
        agydel) comm=agy; exe="$AGY_EXE (deleted)"; argv="$AGY_EXE\\0acp\\0--gemini-dir\\0/h/$CHIEF\\0--app-data-dir\\0x"; env='HIMMEL_CONSOLE=1\0' ;;
        agydelworker) comm=agy; exe="$AGY_EXE (deleted)"; argv="$AGY_EXE\\0acp\\0--gemini-dir\\0/h/$OTHER\\0--app-data-dir\\0x"; env='HIMMEL_CONSOLE=1\0' ;;
        exeagycommbash) comm=bash; exe=$AGY_EXE; argv="$AGY_EXE\\0acp\\0--gemini-dir\\0/h/$OTHER" ;;
        commagyexebash) comm=agy; exe=/usr/bin/bash; argv=bash ;;
        noexecommagy) comm=agy; exe=""; argv="$AGY_EXE\\0acp\\0--gemini-dir\\0/h/$OTHER" ;;
        agynoenviron) comm=agy; exe=$AGY_EXE; argv="$AGY_EXE\\0acp\\0--gemini-dir\\0/h/$CHIEF"; envfile=0 ;;
        agynocmdline) comm=agy; exe=$AGY_EXE; argv=""; env='HIMMEL_CONSOLE=1\0' ;;
        nostatus) comm=bash; exe=/usr/bin/bash; argv=bash; status=0 ;;
        *) echo "unknown hop $kind" >&2; exit 1 ;;
    esac
    if [ "$status" = 1 ]; then
        put "$d" status "Name:\t$comm\nUid:\t1000\t1000\t1000\t1000\nPPid:\t$ppid\nNSpid:\t$pid\n"
    fi
    put "$d" stat "$pid ($comm) S $ppid 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 $((1000 + pid)) 0 0\n"
    put "$d" comm "$comm\n"
    if [ "$envfile" = 1 ]; then put "$d" environ "$env"; fi
    if [ -n "$argv" ]; then put "$d" cmdline "$argv\\0"; else : > "$d/cmdline"; fi
    if [ -n "$exe" ]; then ln -s "$exe" "$d/exe"; fi
}

mkcase() {
    local name="$1" role="$2" nearest="$3" root pid=100 ppid i=0 kind n
    shift 3
    root="$HERE/$name"; mkdir -p "$root"
    n=$#
    for kind in "$@"; do
        i=$((i + 1))
        if [ "$i" -eq "$n" ]; then
            mkhop "$root" 1 0 "$kind"
        else
            ppid=$((pid + 1))
            if [ "$i" -eq $((n - 1)) ]; then ppid=1; fi
            mkhop "$root" "$pid" "$ppid" "$kind"
            pid=$((pid + 1))
        fi
    done
    ln -s 100 "$root/self"
    printf '%s\t100\t%s\t%s\n' "$name" "$role" "$nearest" >> "$HERE/cases.tsv"
}

deep() {
    local n="$1" i
    for i in $(seq 2 "$n"); do printf 'bash '; done
    printf 'sys\n'
}

mkcase no-agent none null bash sys
mkcase claude-only none claude bash claude sys
mkcase agy-chief chief agy bash agy t3code sys
mkcase claude-under-agy-chief chief agy bash claude agy t3code sys
mkcase claude-leg-under-agy-chief worker claude bash claudeleg agy t3code sys
mkcase agy-chief-leg worker null bash agyleg t3code sys
mkcase agy-chief-home-no-env worker null bash agynoenv t3code sys
mkcase agy-other-home-env worker null bash agyworker t3code sys
mkcase agy-chief-parent-bash worker null bash agy bash sys
mkcase claude-under-agy-worker worker null bash claude agyworker t3code sys
mkcase claude-leg-under-agy-worker worker null bash claudeleg agyworker t3code sys
mkcase fake-chief-under-worker worker null bash agy t3code bash agyworker t3code sys
mkcase fake-chief-under-claude worker null bash agy t3code claude sys
mkcase exe-agy-comm-bash worker null bash exeagycommbash t3code sys
mkcase comm-agy-exe-bash none null bash commagyexebash sys
mkcase no-exe-comm-agy worker null bash noexecommagy t3code sys
mkcase agy-no-environ worker null bash agynoenviron t3code sys
mkcase agy-no-cmdline worker null bash agynocmdline t3code sys
mkcase hop-no-status worker null bash nostatus sys
mkcase claude-exe-named none claude bash claudeexe sys
mkcase claude-node-comm none claude bash claudenode sys
mkcase fake-chief-under-claude-node worker null bash agy t3code claudenode sys
mkcase agy-exe-deleted-worker worker null bash agydelworker t3code sys
mkcase agy-exe-deleted-chief chief agy bash agydel t3code sys
mkcase t3code-exe-deleted chief agy bash agy t3codedel sys
mkcase claude-exe-deleted none claude bash claudedel sys
# shellcheck disable=SC2046
mkcase deep-63 none null $(deep 63)
# shellcheck disable=SC2046
mkcase deep-64 none null $(deep 64)
# shellcheck disable=SC2046
mkcase deep-65 worker null $(deep 65)
