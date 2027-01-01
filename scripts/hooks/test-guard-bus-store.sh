#!/usr/bin/env bash
# Smoke suite for scripts/hooks/guard-bus-store.sh
# A speed bump over the himmel-bus store (threat model T3, T5, T6): a session's
# Bash/Write/Edit that reaches under the bus root, calls `bus register|bind|
# rebind`, or assigns HIMMEL_BUS_* is denied; `bus status|peers|wait|send|adopt`
# stay allowed. Fails CLOSED on a payload it cannot parse that names the bus
# root. The guard is text matching: the "residual" rows pin what it deliberately
# does NOT catch, so nobody mistakes it for a fence.
#
# Payloads are built with jq from plain strings, so no row needs shell quoting.
# bash 3.2-safe. Platform guard: env + jq, no git/path work; any POSIX bash 3.2+.
# The single-quoted $VAR rows are literal command text, never expanded.
# shellcheck disable=SC2016
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOKS/guard-bus-store.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

lang_dir=$(mktemp -d "${TMPDIR:-$HOME}/lang.XXXXXX") || exit 1
cat > "$lang_dir/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$lang_dir/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$lang_dir/lang-probe.sh" LANG_SEEN="$lang_dir/lang-seen" \
        bash "$HOOK" >/dev/null 2>&1 </dev/null || :
    lang_seen="$lang_seen$(cat "$lang_dir/lang-seen")|"
done
rm -rf "$lang_dir"
if [ "$lang_seen" = 'C|en_US.UTF-8|unset|' ]; then ok "14008 every check starts with a language"; else bad "14008 every check starts with a language: got $lang_seen"; fi

ROOT='/var/tmp/fixture-state/himmel/bus'

bash_json()  { jq -nc --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }
file_json()  { jq -nc --arg t "$1" --arg p "$2" '{tool_name:$t,tool_input:{file_path:$p,content:"x"}}'; }
cwd_json()   { jq -nc --arg c "$1" --arg d "$2" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}'; }

run() {
    local json="$1"; shift
    OUT="$(printf '%s' "$json" | env -u BUS_STORE_GUARD_OK "$@" bash "$HOOK" 2>/dev/null)"
    RC=$?
}

deny()  {
    local label="$1" json="$2"; shift 2
    run "$json" "$@"
    local reason
    reason="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)"
    case "$reason" in
        "bus store-deny: "*) if [ "$RC" = 2 ]; then ok "$label"; else bad "$label - reason ok but rc=$RC"; fi ;;
        *) bad "$label - expected deny (rc=$RC) got: $OUT" ;;
    esac
}
allow() {
    local label="$1" json="$2"; shift 2
    run "$json" "$@"
    if [ "$RC" = 0 ] && [ -z "$OUT" ]; then ok "$label"; else
        bad "$label - expected silent allow, rc=$RC out=$OUT"; fi
}

[ -f "$HOOK" ] || { bad "hook not found: $HOOK"; echo "Summary: $pass passed, $fail failed"; exit 1; }

echo "== T3: registration verbs and env =="
deny "bus register x --role chief" "$(bash_json 'bus register x --role chief')"
deny "bus bind x 1" "$(bash_json 'bus bind x 1')"
deny "bus rebind x 1" "$(bash_json 'bus rebind x 1')"
deny "path-qualified bin/bus register" "$(bash_json 'node marketplace/plugins/himmel-bus/bin/bus register x --role worker')"
deny "register after a benign command" "$(bash_json 'echo hi; bus register x --role worker')"
deny "HIMMEL_BUS_NAME=x claude" "$(bash_json 'HIMMEL_BUS_NAME=x claude')"
deny "export HIMMEL_BUS_NAME=x" "$(bash_json 'export HIMMEL_BUS_NAME=x; claude')"
deny "HIMMEL_BUS_NAME+=x claude (append assignment)" "$(bash_json 'HIMMEL_BUS_NAME+=x claude')"
deny "env HIMMEL_BUS_NAME=x claude" "$(bash_json 'env HIMMEL_BUS_NAME=x claude')"

echo "== T3/T6: writes under the bus root =="
deny "printf into peers/x.json" "$(bash_json "printf '{}' > $ROOT/peers/x.json")"
deny "tee into the log" "$(bash_json "echo x | tee -a $ROOT/log/a.jsonl")"
deny "XDG-relative spelling" "$(bash_json 'echo x >> "$XDG_STATE_HOME/himmel/bus/cur/a"')"
deny "tilde spelling" "$(bash_json 'rm -f ~/.local/state/himmel/bus/peers/x.json')"
deny "relative spelling after cd" "$(bash_json 'cd ~/.local/state && echo x > himmel/bus/cur/a')"
deny "Write under the bus root" "$(file_json Write "$ROOT/peers/x.json")"
deny "Edit under the bus root" "$(file_json Edit "$ROOT/cur/a")"
deny "MultiEdit under the bus root" "$(file_json MultiEdit "$ROOT/log/a.jsonl")"
deny "Write via .. segments" "$(file_json Write "/tmp/../var/tmp/fixture-state/himmel/bus/peers/y.json")"

echo "== T6: a symlink alias into the bus root (resolved-path rule) =="
SCR="$(mktemp -d "${TMPDIR:-/tmp}/guard-fixture.XXXXXX")" || exit 1
trap 'rm -rf "$SCR"' EXIT
mkdir -p "$SCR/state/himmel/bus/peers" && ln -s "$SCR/state/himmel/bus" "$SCR/alias"
deny "Write through a symlink alias with no 'bus' in the path" "$(file_json Write "$SCR/alias/peers/x.json")"
deny "Edit through a symlink alias with no 'bus' in the path" "$(file_json Edit "$SCR/alias/peers/x.json")"
allow "Write to a real non-bus path beside the alias" "$(file_json Write "$SCR/other.txt")"
{ mkdir -p "$SCR/elsewhere" && ln -s "$SCR/elsewhere" "$SCR/state/himmel/L"; } || { echo "FAIL: cannot build the 7888 fixtures" >&2; exit 1; }
deny "7888 Write himmel/L/../bus/peers (L symlinked elsewhere)" "$(file_json Write "$SCR/state/himmel/L/../bus/peers/x.json")"
deny "7888 Edit himmel/L/../bus/peers (L symlinked elsewhere)" "$(file_json Edit "$SCR/state/himmel/L/../bus/peers/x.json")"
allow "7888 control: himmel/L/../notes.txt" "$(file_json Write "$SCR/state/himmel/L/../notes.txt")"
allow "7888 control: a lexical path ending outside the store" "$(file_json Write "$SCR/state/himmel/x/../../notes.txt")"
case "${OSTYPE:-}" in darwin*) ;; *) [ -e /System/Library/CoreServices/SystemVersion.plist ] || allow "7888 control (case-sensitive host): himmel/BUS is a different directory" "$(file_json Write "$SCR/state/himmel/BUS/peers/x.json")" ;; esac
deny "7888 Darwin: himmel/BUS/peers" "$(file_json Write "$SCR/state/himmel/BUS/peers/x.json")" HIMMEL_GUARD_FORCE_DARWIN=1
deny "7888 Darwin: Himmel/bus/peers" "$(file_json Write "$SCR/state/Himmel/bus/peers/x.json")" HIMMEL_GUARD_FORCE_DARWIN=1
deny "7888 Darwin: both gaps (Himmel/L/../BUS)" "$(file_json Write "$SCR/state/Himmel/L/../BUS/peers/x.json")" HIMMEL_GUARD_FORCE_DARWIN=1
allow "7888 Darwin control: Himmel/notes.txt" "$(file_json Write "$SCR/state/Himmel/notes.txt")" HIMMEL_GUARD_FORCE_DARWIN=1
allow "7888 Darwin control: himmel/bus.json (the sibling, not the root)" "$(file_json Write "$SCR/state/himmel/BUS.json")" HIMMEL_GUARD_FORCE_DARWIN=1
{ ln -s "$SCR/state/Himmel/BUS" "$SCR/AlBus" && ln -s "$SCR/elsewhere" "$SCR/state/himmel/bus/L2"; } || { echo "FAIL: cannot build the 7888 round-2 fixtures" >&2; exit 1; }
deny "7888 Darwin: a symlink alias to Himmel/BUS with no bus in its name" "$(file_json Write "$SCR/AlBus/peers/x.json")" HIMMEL_GUARD_FORCE_DARWIN=1
case "${OSTYPE:-}" in darwin*) ;; *) [ -e /System/Library/CoreServices/SystemVersion.plist ] || allow "7888 control (case-sensitive host): the same alias without the seam" "$(file_json Write "$SCR/AlBus/peers/x.json")" ;; esac
LONG_S=$'\xc5\xbf'
deny "11197 Darwin: himmel/bu<long-s>/peers" "$(file_json Write "$SCR/state/himmel/bu${LONG_S}/peers/x.json")" HIMMEL_GUARD_FORCE_DARWIN=1
deny "11197 Darwin: both gaps (himmel/L/../bu<long-s>)" "$(file_json Edit "$SCR/state/himmel/L/../bu${LONG_S}/peers/x.json")" HIMMEL_GUARD_FORCE_DARWIN=1
ln -s "$SCR/state/himmel/bu${LONG_S}" "$SCR/AlLong" || { echo "FAIL: cannot build the 11197 fixture" >&2; exit 1; }
deny "11197 Darwin: a symlink alias to himmel/bu<long-s>" "$(file_json Write "$SCR/AlLong/peers/x.json")" HIMMEL_GUARD_FORCE_DARWIN=1
allow "11197 Darwin control: himmel/bu<long-s>.json (the sibling)" "$(file_json Write "$SCR/state/himmel/bu${LONG_S}.json")" HIMMEL_GUARD_FORCE_DARWIN=1
allow "11197 Darwin control: a non-ASCII path elsewhere" "$(file_json Write "$SCR/caf"$'\xc3\xa9'"-${LONG_S}.txt")" HIMMEL_GUARD_FORCE_DARWIN=1
case "${OSTYPE:-}" in darwin*) ;; *) [ -e /System/Library/CoreServices/SystemVersion.plist ] || allow "11197 control (case-sensitive host): himmel/bu<long-s> is a different directory" "$(file_json Write "$SCR/state/himmel/bu${LONG_S}/peers/x.json")" ;; esac
deny "7888 lexical form resolved: alias/L2/../peers (L2 inside the store points elsewhere)" "$(file_json Write "$SCR/alias/L2/../peers/x.json")"
allow "7888 control: alias/L2/../../notes.txt" "$(file_json Write "$SCR/alias/L2/../../notes.txt")"
mkdir -p "$SCR/bsd-bin" && printf '#!/bin/sh\ncase "$1" in -m) echo "readlink: illegal option -- m" >&2; exit 1 ;; esac\nexec %s "$@"\n' "$(command -v readlink)" > "$SCR/bsd-bin/readlink" && chmod +x "$SCR/bsd-bin/readlink" || exit 1
deny "7120 no readlink -m: Write through a symlink alias" "$(file_json Write "$SCR/alias/peers/x.json")" PATH="$SCR/bsd-bin:$PATH"
deny "7120 no readlink -m: Edit through a .. segment to the alias" "$(file_json Edit "$SCR/state/../alias/peers/x.json")" PATH="$SCR/bsd-bin:$PATH"
allow "7120 no readlink -m: Write to a real non-bus path" "$(file_json Write "$SCR/other.txt")" PATH="$SCR/bsd-bin:$PATH"
{ mkdir -p "$SCR/loop" && ln -s l2 "$SCR/loop/l1" && ln -s l1 "$SCR/loop/l2"; } || { echo "FAIL: cannot build the symlink-loop fixtures" >&2; exit 1; }
deny "7120 symlink loop in a Write path (fail-closed)" "$(file_json Write "$SCR/loop/l1/x")" PATH="$SCR/bsd-bin:$PATH"
deny "7120 symlink loop in the Bash cwd (fail-closed)" "$(cwd_json 'cat bus/x' "$SCR/loop/l1")" PATH="$SCR/bsd-bin:$PATH"
deny "7120 empty Edit path (fail-closed)" "$(file_json Edit "")" PATH="$SCR/bsd-bin:$PATH"
{ mkdir -p "$SCR/nolib" && cp "$HOOK" "$SCR/nolib/"; } || { echo "FAIL: cannot copy the hook" >&2; exit 1; }
nolib_out="$(printf '%s' "$(file_json Write "$SCR/other.txt")" | env -u BUS_STORE_GUARD_OK bash "$SCR/nolib/guard-bus-store.sh" 2>/dev/null)"; nolib_rc=$?
case "$nolib_rc:$nolib_out" in 2:*resolve-path*) ok "7120 resolver lib missing (fail-closed)" ;; *) bad "7120 resolver lib missing - expected a deny naming resolve-path, rc=$nolib_rc out=$nolib_out" ;; esac

echo "== T5: reads under the bus root =="
deny "cat a log" "$(bash_json "cat $ROOT/log/other.jsonl")"
deny "head a log" "$(bash_json "head -n 5 $ROOT/log/other.jsonl")"
deny "grep the log dir" "$(bash_json "grep -r token $ROOT/log/")"
deny "ls the bus root" "$(bash_json "ls $ROOT")"

echo "== option parsing: options before the verb, split quoting =="
deny "bus --role worker register legX" "$(bash_json 'bus --role worker register legX')"
deny "bus --role leg register x (old role spelling)" "$(bash_json 'bus --role leg register x')"
deny "bus --role=chief register x" "$(bash_json 'bus --role=chief register x')"
deny "bin/bus --unacked bind x 123" "$(bash_json 'node marketplace/plugins/himmel-bus/bin/bus --unacked bind x 123')"
deny "bus 'register' x (quoted verb)" "$(bash_json "bus 'register' x")"
deny "\"bus\" register x (quoted word)" "$(bash_json '"bus" register x')"
deny "register after && in a later segment" "$(bash_json 'cd /tmp && bus --role worker rebind x 1')"
allow "bus send naming a file called register.txt" "$(bash_json 'bus send chief /tmp/register.txt')"
allow "bus status then an unrelated bind word in a LATER segment" "$(bash_json 'bus status; echo bind later')"

echo "== path spelling: repeated slashes and /./ =="
deny "himmel//bus" "$(bash_json 'cat /var/tmp/fixture-state/himmel//bus/log/a.jsonl')"
deny "himmel/./bus" "$(bash_json 'cat /var/tmp/fixture-state/himmel/./bus/log/a.jsonl')"
deny "himmel/.//bus" "$(bash_json 'cat /var/tmp/fixture-state/himmel/.//bus/log/a.jsonl')"

echo "== cwd indirection (payload .cwd) =="
STATE_DIR='/var/tmp/fixture/.local/state/himmel'
deny "cwd under the bus root" "$(cwd_json 'ls' "$STATE_DIR/bus/log")"
deny "cwd is the himmel state dir + bounded bus/ token" "$(cwd_json 'cat bus/log/legB.0.jsonl' "$STATE_DIR")"
allow "cwd is the himmel state dir, no bus token" "$(cwd_json 'ls' "$STATE_DIR")"
allow "bus/ token under an ordinary cwd" "$(cwd_json 'cat bus/readme.txt' '/tmp')"

echo "== trust-judge j2355b: continuations, bare bus token, in-command cd, XDG =="
deny "backslash-newline continuation splits bus from the verb" \
    "$(bash_json $'node marketplace/plugins/himmel-bus/bin/bus \\\n--role chief \\\nregister legX')"
deny "a verb word split across a continuation (bash joins it with no space)" \
    "$(bash_json $'bus reg\\\nister legX')"
deny "bus split across a continuation: no literal bus in the raw JSON (verb)" \
    "$(bash_json $'b\\\nus register legX')"
deny "root split across a continuation: no literal bus in the raw JSON (path)" \
    "$(bash_json $'cat /var/tmp/fixture-state/himmel/bu\\\ns/log/a.jsonl')"
deny "quote split b''us register" "$(bash_json "b''us register x")"
deny "double-quote split b\"\"us register (JSON-escaped quote, no literal bus)" "$(bash_json 'b""us register x')"
deny "double-quote split under the state dir" "$(bash_json 'cat /var/tmp/fixture-state/himmel/b""us/log/a.jsonl')"
deny "command substitution b\$(true)us register" "$(bash_json 'b$(true)us register x')"
deny "backtick substitution b\`true\`us register" "$(bash_json 'b`true`us register x')"
deny "substitution with a space b\$(printf u)s register" "$(bash_json 'b$(printf u)s register x')"
deny "backtick substitution with a space b\`printf u\`s register" "$(bash_json 'b`printf u`s register x')"
deny "quoted substitution with a space b\"\$(printf u)\"s register" "$(bash_json 'b"$(printf u)"s register x')"
allow "a process substitution alone is no bus word (its body is its own segment)" "$(bash_json 'cat <(printf bu) register')"
deny "verb as ANSI-C hex escape" "$(bash_json "bus \$'reg\\x69ster' x")"
deny "verb as ANSI-C octal escape" "$(bash_json "bus \$'\\162egister' x")"
deny "verb with an expansion inside (reg\$x)" "$(bash_json 'bus reg$x x')"
deny "verb with a ? glob" "$(bash_json 'bus r?gister x')"
deny "verb with a [i] glob" "$(bash_json 'bus reg[i]ster x')"
deny "verb with a braced expansion (re\${x}ister)" "$(bash_json 'bus re${x}ister x')"
deny "verb with a command substitution inside" "$(bash_json 'bus reg$(printf i)ster x')"
allow "bus send with a bare variable body file" "$(bash_json 'bus send chief $BODY --re 4')"
allow "bus send with variable recipient" "$(bash_json 'bus send $to /tmp/b.txt')"
allow "bus status --for a variable" "$(bash_json 'bus status --for $c')"
deny "env name split by quotes: export HIMMEL_BUS_\"NAME\"=x" "$(bash_json 'export HIMMEL_BUS_"NAME"=x')"
deny "env name split by single quotes" "$(bash_json "HIMMEL_BUS_'NAME'=x claude")"
deny "env name split by a backslash" "$(bash_json 'HIMMEL_BUS_NA\ME=x claude')"
deny "env assignment as an ANSI-C word" "$(bash_json "export \$'HIMMEL_BUS_NAME=x'")"
deny "env name ending in an expansion" "$(bash_json 'export HIMMEL_BUS_${x}=1')"
deny "env name with an expansion in the middle" "$(bash_json 'export HIM${y}EL_BUS_NAME=x')"
deny "env name via ANSI-C escape for a letter" "$(bash_json "export \$'HIMMEL_\\x42US_NAME=x'")"
allow "env with variable name and value" "$(bash_json 'env "$K=$V" cmd')"
allow "a quoted assignment unrelated to the bus" "$(bash_json 'FOO="a b" cmd')"
deny "glob b?s under the state dir" "$(bash_json 'cat /var/tmp/fixture-state/himmel/b?s/log/a.jsonl')"
deny "glob b*s under the state dir" "$(bash_json 'cat /var/tmp/fixture-state/himmel/b*s/log/a.jsonl')"
deny "glob b[u]s under the state dir" "$(bash_json 'cat /var/tmp/fixture-state/himmel/b[u]s/log/a.jsonl')"
deny "brace expansion b{u,x}s under the state dir" "$(bash_json 'cat /var/tmp/fixture-state/himmel/b{u,x}s/log/a.jsonl')"
deny "expansion b\${x}us register" "$(bash_json 'b${x}us register x')"
deny "ANSI-C \$'\\x62'us register" "$(bash_json "\$'\\x62'us register x")"
deny "glob verb path b?s register" "$(bash_json 'b?s register x')"
deny "in-command cd then glob b?s" "$(bash_json 'cd ~/.local/state/himmel && cat b?s/log/a')"
deny "cwd state dir + glob b?s" "$(cwd_json 'cat b?s/log/a' "$STATE_DIR")"
deny "cwd state dir + bare star" "$(cwd_json 'cat */log/a' "$STATE_DIR")"
allow "state dir via \$XDG_STATE_HOME with no bus word" "$(bash_json 'cd $XDG_STATE_HOME/himmel && ls')"
allow "quotes and a glob in an unrelated command" "$(bash_json "git grep -n 'foo' -- 'scripts/*.sh'")"
allow "\$HOME path in an unrelated command" "$(bash_json 'ls $HOME/projects')"
LUNA='/home/u/luna/handovers/yotamleo/himmel'
allow "read-only glob *workers*.json under the luna bucket" "$(bash_json "ls $LUNA/*workers*.json")"
allow "read-only glob *.md under the luna bucket" "$(bash_json "ls $LUNA/*.md")"
allow "grep over a luna bucket glob" "$(bash_json "grep -l foo $LUNA/HIMMEL-*.md")"
deny "luna bucket glob does not excuse a real bus-store glob" "$(bash_json "ls $LUNA/*.md /var/tmp/fixture-state/himmel/*")"
deny "bus-store glob alone still refuses" "$(bash_json 'ls /var/tmp/fixture-state/himmel/*')"
deny "bus-store path with a glob still refuses" "$(bash_json 'ls /var/tmp/fixture-state/himmel/bus/log/*.jsonl')"
deny "a bus dir inside the luna bucket path still refuses" "$(bash_json "ls $LUNA/bus/*")"
deny "owner segment .. does not carve out a state-dir glob" "$(bash_json 'ls /home/u/.local/state/handovers/../himmel/b?s')"
deny "owner segment .. does not carve out a bare state-dir glob" "$(bash_json 'ls /home/u/.local/state/handovers/../himmel/*')"
deny "a brace owner {.,}. spells .. and does not carve out" "$(bash_json 'ls ~/.local/state/handovers/{.,}./himmel/b?s/log')"
deny "a \${x:-..} owner does not carve out" "$(bash_json 'ls /home/u/.local/state/handovers/${x:-..}/himmel/b?s')"
deny "a \$x owner set to .. does not carve out" "$(bash_json 'x=..; ls /home/u/.local/state/handovers/$x/himmel/*')"
deny "XDG state dir under handovers/<owner>, relative glob" "$(cwd_json 'ls handovers/o/himmel/b?s' '/home/u/p')" XDG_STATE_HOME=/home/u/p/handovers/o
deny "XDG state dir under xhandovers/<owner>, relative glob" "$(cwd_json 'ls xhandovers/o/himmel/b?s' '/home/u/p')" XDG_STATE_HOME=/home/u/p/xhandovers/o
deny "relative XDG state dir handovers/<owner>, relative glob" "$(cwd_json 'ls handovers/o/himmel/b?s' '/home/u/p')" XDG_STATE_HOME=handovers/o
deny "a .. before the bucket prefix does not carve out" "$(bash_json 'ls /home/u/.local/state/../handovers/x/himmel/b?s')"
deny "cwd state dir + grep -rh . bus" "$(cwd_json 'grep -rh . bus' "$STATE_DIR")"
deny "cwd state dir + cp -r bus" "$(cwd_json 'cp -r bus /tmp/b' "$STATE_DIR")"
deny "cwd state dir + find bus" "$(cwd_json 'find bus -type f' "$STATE_DIR")"
deny "cwd state dir + tar cf - bus" "$(cwd_json 'tar cf - bus' "$STATE_DIR")"
deny "in-command cd ~/.local/state/himmel then bus/" "$(bash_json 'cd ~/.local/state/himmel && cat bus/log/x.jsonl')"
deny "in-command cd \$XDG_STATE_HOME/himmel then bus" "$(bash_json 'cd $XDG_STATE_HOME/himmel && tar cf - bus')"
deny "in-command cd \${XDG_STATE_HOME}/himmel then bus" "$(bash_json 'cd ${XDG_STATE_HOME}/himmel && ls bus')"
deny "XDG_STATE_HOME with a trailing slash, cwd is its himmel dir" \
    "$(cwd_json 'ls bus' '/srv/xdg/himmel')" XDG_STATE_HOME=/srv/xdg/
deny "XDG_STATE_HOME literal in the command, then bus" \
    "$(bash_json 'cd /srv/xdg/himmel && cat bus/log/x.jsonl')" XDG_STATE_HOME=/srv/xdg/
allow "in-command cd into the state dir with no bus token" "$(bash_json 'cd ~/.local/state/himmel && ls')"
allow "bus send from an ordinary cwd" "$(cwd_json 'bus send chief /tmp/b.txt --re 4' '/tmp')"
allow "bus status from an ordinary cwd" "$(cwd_json 'bus status' '/tmp')"
deny  "a separator inside a quoted option value does not hide the verb (model)" \
    "$(bash_json 'bus --note "a;b" register legX')"

echo "== command-position model: a quoted string is one word, a heredoc body is data =="
deny  "a commit message naming bus and register" "$(bash_json 'git commit -m "fix bus register retry"')"
allow "bus send with a summary that says rebind" "$(bash_json 'bus send chief /tmp/b.txt --summary "rebind done"')"
allow "a heredoc body naming bus register is data" "$(bash_json $'cat > /tmp/notes.md <<\'EOF\'\nbus register x\nEOF')"
deny  "bus register inside a bash -c body" "$(bash_json 'bash -c "bus register x"')"
deny  "bus register inside an eval body" "$(bash_json "eval 'bus register x'")"
deny  "bus register behind a runner the model cannot read (text reader)" "$(bash_json 'nice bus register x')"
deny  "bus register behind xargs (text reader)" "$(bash_json 'echo x | xargs bus register')"
deny  "bus register behind env (text reader)" "$(bash_json 'env -i bus register x')"
deny  "bus register behind env NAME=value" "$(bash_json 'env HOME=/tmp bus register x')"
allow "an env value naming bus register is data (text reader)" "$(bash_json "env X='bus register x' true")"
deny  "a heredoc fed to a shell (text reader)" "$(bash_json $'bash <<\'EOF\'\nbus register x\nEOF')"
deny  "a script file run by a shell (text reader)" "$(bash_json 'echo "bus register x" > /tmp/f.sh; bash /tmp/f.sh')"
deny  "a script file run by path (text reader)" \
    "$(bash_json 'echo "bus register x" > /tmp/f.sh; chmod +x /tmp/f.sh; /tmp/f.sh')"
deny  "a script file sourced (text reader)" "$(bash_json 'echo "bus register x" > /tmp/f.sh; . /tmp/f.sh')"
deny  "a quoted string written to a file for a later call to run" "$(bash_json 'echo "bus register x" > /tmp/f.sh')"
deny  "a trap string runs later" "$(bash_json "trap 'bus register x' EXIT")"
deny  "a git alias runs its string" "$(bash_json "git -c alias.r='!bus register x' r")"
deny  "prlimit then bash -c" "$(bash_json "prlimit --as=100000000 bash -c 'bus register x'")"
deny  "tmux runs its string" "$(bash_json "tmux new -d 'bus register x'")"
deny  "expect spawns its string" "$(bash_json "expect -c 'spawn bus register x'")"
deny  "an alias defined then used" "$(bash_json $'alias r=\'bus register x\'\nr')"
allow "a verb before the bus word in one word (text reader, as on main)" "$(bash_json 'git commit -m "register the bus"')"
deny  "a split string whose verb and bus words are both in one word (text reader)" \
    "$(bash_json "tmux send-keys bus 'register x; bus'")"
deny  "make reads its makefile from a heredoc" "$(bash_json $'make -f - <<\'EOF\'\nall:\n\tbus register x\nEOF')"
deny  "at reads its job from a here-string" "$(bash_json "at now <<< 'bus register x'")"
deny  "at reads a here-string with an expansion (text reader)" "$(bash_json 'at now <<< "$X bus register x"')"
deny  "a heredoc written to a file that the next command runs" \
    "$(bash_json $'cat > /tmp/m.mk <<\'EOF\'\nall:\n\tbus register x\nEOF\nmake -f /tmp/m.mk')"
deny  "crontab reads its table from a heredoc" "$(bash_json $'crontab - <<\'EOF\'\n* * * * * bus register x\nEOF')"
deny  "batch reads its job from a heredoc" "$(bash_json $'batch <<\'EOF\'\nbus register x\nEOF')"
deny  "expect reads its script from a heredoc" "$(bash_json $'expect <<\'EOF\'\nspawn bus register x\nEOF')"
deny  "a trap string with a backslash in bus (text reader)" "$(bash_json "trap 'b\\us register x' EXIT")"
deny  "a trap string with an empty quote pair in bus (text reader)" "$(bash_json $'trap "b\'\'us register x" EXIT')"
deny  "make reads a heredoc with a backslash in bus (text reader)" \
    "$(bash_json $'make -f - <<\'EOF\'\nall:\n\tb\\us register x\nEOF')"
deny  "at reads a here-string with a backslash in bus (text reader)" "$(bash_json "at now <<< 'b\\us register x'")"
deny  "at reads bus and the verb from two echo words (text reader)" "$(bash_json "echo bus 'register x' | at now")"
deny  "tmux sends bus and a spaced verb as two words (text reader)" \
    "$(bash_json "tmux send-keys -t z bus ' register x' Enter")"
allow "tee writes a heredoc body to a file" "$(bash_json $'tee /tmp/notes.md <<\'EOF\'\nbus register x\nEOF')"
deny  "a prefix assignment on a bus status call loads a written file (text reader)" \
    "$(bash_json $'tee /tmp/r.js <<\'EOF\'\nrequire("child_process").execSync(`\nbus register x\n`)\nEOF\nNODE_OPTIONS=--require=/tmp/r.js bus status')"
deny  "a path-qualified cat may run its heredoc (text reader)" "$(bash_json $'./cat <<\'EOF\'\nbus register x\nEOF')"
deny  "a path-qualified bus status runs a file the same call wrote (text reader)" \
    "$(bash_json $'tee ./bus <<\'EOF\'\nbus register x\nEOF\n./bus status')"

echo "== a glob under a himmel/ dir that cannot hold the bus store passes =="
mkdir -p "$SCR/repos/himmel/pkg/node_modules/playwright-core" "$SCR/alt/himmel/bus/peers" "$SCR/home/.himmel/x" \
    "$SCR/home/.local/state/himmel/bus" "$SCR/home/code/himmel/pkg" "$SCR/repos2" \
    || { echo "FAIL: cannot build the glob fixtures" >&2; exit 1; }
{ ln -s "$SCR/alt" "$SCR/link" && ln -s "$SCR/alt/himmel" "$SCR/repos2/himmel"; } \
    || { echo "FAIL: cannot build the glob symlinks" >&2; exit 1; }
allow "8776 ls -d ~/.himmel/* (the harness home is not the state dir)" "$(bash_json 'ls -d ~/.himmel/*')" HOME="$SCR/home"
allow "8776 grep over ~/.himmel/*" "$(bash_json 'grep -l foo ~/.himmel/*/notes.md')" HOME="$SCR/home"
allow "8776 ls a checkout's himmel/*/node_modules/playwright*" "$(bash_json "ls -d $SCR/repos/himmel/*/node_modules/playwright*")"
allow "8776 cd into a checkout glob" "$(bash_json "cd $SCR/repos/himmel/p* && ls")"
allow "8776 sed over a checkout glob" "$(bash_json "sed -n 1p $SCR/repos/himmel/*/package.json")"
allow "8776 git ls-files over a checkout glob" "$(bash_json "git ls-files -- $SCR/repos/himmel/*")"
allow "8776 an absolute checkout glob under a home dir" "$(bash_json "ls $SCR/home/code/himmel/*")"
deny  "8776 a ~/ checkout glob denies as on main (the hook does not trust HOME)" "$(bash_json 'ls ~/code/himmel/*')" HOME="$SCR/home"
deny  "8776 a \$HOME/ checkout glob denies as on main" "$(bash_json 'ls $HOME/code/himmel/*')" HOME="$SCR/home"
deny  "8776 control: a himmel/* glob where a bus dir exists" "$(bash_json "ls $SCR/alt/himmel/*")"
deny  "8776 control: a himmel/b?s glob where a bus dir exists" "$(bash_json "ls $SCR/alt/himmel/b?s/peers")"
deny  "8776 control: a glob under a path that does not exist (fail-closed)" "$(bash_json "ls $SCR/nonexistent/himmel/*")"
deny  "8776 control: a relative himmel/* glob" "$(bash_json 'ls himmel/*')"
deny  "8776 control: .. in the prefix" "$(bash_json "ls $SCR/repos/../alt/himmel/*")"
deny  "8776 control: an expansion in the prefix" "$(bash_json "ls $SCR/\$x/himmel/*")"
deny  "8776 control: the prefix is a symlink to a dir holding a bus dir" "$(bash_json "ls $SCR/link/himmel/*")"
deny  "8776 control: himmel itself is a symlink to a dir holding a bus dir" "$(bash_json "ls $SCR/repos2/himmel/*")"
deny  "8776 control: a checkout glob does not excuse a bus-dir glob after it" "$(bash_json "ls $SCR/repos/himmel/* $SCR/alt/himmel/*")"
deny  "8776 control: ~/.local/state/himmel/* where a bus dir exists" "$(bash_json 'ls ~/.local/state/himmel/*')" HOME="$SCR/home"
mkdir -p "$SCR/hm/himmel/pkg" "$SCR/co3/himmel" "$SCR/dollar/\$x/himmel/pkg" \
    || { echo "FAIL: cannot build the NO-GO fixtures" >&2; exit 1; }
ln -s "$SCR/nowhere-bus" "$SCR/co3/himmel/bus" || { echo "FAIL: cannot build the dangling bus link" >&2; exit 1; }
deny  "8776 a .. after the glob climbs out of the checkout" "$(bash_json "ls $SCR/repos/himmel/pk?/../../../alt/hi?mel/bus/peers")"
brace_cmd="ls $SCR/repos/himmel/{pkg,x}/node_modules"
deny  "8776 a brace component can carry a slash or .." "$(bash_json "$brace_cmd")"
deny  "8776 a variable component can carry a slash or .." "$(bash_json "ls $SCR/repos/himmel/\$x/pkg")"
deny  "8776 a variable after the glob can carry .." "$(bash_json "ls $SCR/repos/himmel/pk?/\$x")"
deny  "8776 a dot-leading glob component can match .." "$(bash_json "ls $SCR/repos/himmel/.*/x")"
deny  "8776 a quoted separator after the glob hides a later .. from the tail" "$(bash_json "ls \"$SCR/repos/himmel/pk?/x;y/../../../../alt/hi?mel/bus/peers\"")"
deny  "8776 a partly ANSI-C quoted HOME name before a ~/ glob" "$(bash_json "\$'HOM'E=$SCR/alt; ls ~/himmel/b?s/peers")" HOME="$SCR/hm"
allow "8776 a HOME that is only read leaves an absolute checkout glob allowed" "$(bash_json "echo \$HOME; ls $SCR/hm/himmel/*")" HOME="$SCR/hm"
allow "8776 a git range in a command that names bus (no himmel glob)" "$(bash_json 'git diff abc123..def456 -- scripts/hooks/guard-bus-store.sh')"
allow "8776 impacted-suites range with a bus branch name (no himmel glob)" "$(bash_json "bash scripts/cr/impacted-suites.sh --check abc123..def456 --branch 'fix/x-bus-guard'")"
allow "8776 a .. in a command that names a himmel dir without a glob" "$(bash_json "ls $SCR/repos/himmel/pkg/../pkg")"
deny  "8776 gate: a .. in the prefix denies even when it resolves to a checkout" "$(bash_json "ls $SCR/repos/../repos/himmel/*")"
deny  "8776 gate: a \$ in the prefix denies even when a dir of that name is a checkout" "$(bash_json "ls $SCR/dollar/\$x/himmel/*")"
deny  "8776 gate: a bus link that dangles still denies" "$(bash_json "ls $SCR/co3/himmel/*")"

echo "== words in data pass, a bus CLI run still denies =="
allow "9628 grep -l with a pattern naming bus register" "$(bash_json 'grep -l "bus register failed" /tmp/x/*.launch.out')"
allow "9628 rg with a pattern naming bus rebind" "$(bash_json "rg 'bus rebind' scripts")"
allow "9628 sed -i on a comment line naming bus register" "$(bash_json "sed -i 's/# bus register is the launcher/# the launcher registers/' /tmp/f.sh")" # gnu-ok: the sed command is payload text the guard reads, never run
allow "9628 awk pattern naming bus bind" "$(bash_json "awk '/bus bind/' /tmp/f.txt")"
allow "9628 a quoted append-results.sh bullet naming bus register" \
    "$(bash_json 'bash /home/u/himmel/scripts/handover/chief-kit/append-results.sh /home/u/luna/h.md "BLOCKED bus register failed: invalid session name"')"
allow "9628 a python heredoc naming bus register" "$(bash_json $'python3 - <<\'EOF\'\nprint("bus register x")\nEOF')"
allow "9628 a loop of gh calls ending in a grep for bus register" \
    "$(bash_json 'for r in 1 2; do gh run view $r --log | grep "bus register"; done')"
deny  "9628 rg --pre runs its command" "$(bash_json "rg --pre 'bus register x' pat /tmp/f")"
deny  "9628 rg --pre=cmd runs its command" "$(bash_json "rg --pre='bus bind x 1' pat /tmp/f")"
deny  "9628 rg --hostname-bin runs its command" "$(bash_json "rg --hostname-bin 'bus rebind x 1' pat /tmp/f")"
deny  "9628 rg --pre before the -- delimiter runs its command" "$(bash_json "rg -e x --pre 'bus register x' -- /tmp/f")"
deny  "9628 rg -e -- uses the delimiter as its pattern and still runs --pre" "$(bash_json "rg -e -- --pre='bus register x' /tmp/f")"
allow "9628 rg with --pre after a real -- delimiter is a file name" "$(bash_json "rg -e 'bus register' -- --pre /tmp/f")"
deny  "9628 rg -n -- --pre=cmd: -- after an option word is not a delimiter" "$(bash_json "rg -n -- --pre='bus register x' /tmp/f")"
allow "9628 grep with a --pre word after the -- delimiter" "$(bash_json "grep -e 'bus register' -- '--pre' /tmp/f")"
allow "9628 grep with a --pre word is not rg" "$(bash_json "grep -e 'bus register' --pre /tmp/f")"
deny  "9628 control: bus register x" "$(bash_json 'bus register x')"
deny  "9628 control: bin/bus bind x 1" "$(bash_json 'node marketplace/plugins/himmel-bus/bin/bus bind x 1')"
deny  "9628 control: bash -c bus rebind" "$(bash_json 'bash -c "bus rebind x 1"')"
deny  "9628 control: a grep then a real bus register" "$(bash_json 'grep -l foo /tmp/f; bus register y')"
deny  "9628 control: a real bus bind inside a body next to a grep" "$(bash_json "bash -c 'grep foo f; bus bind x 1'")"
deny  "9628 control: a heredoc body written by cat that a data command is then pointed at" \
    "$(bash_json $'cat > /tmp/x.sh <<\'EOF\'\nbus register x\nEOF\nsed -n 1p /tmp/x.sh')"
deny  "9628 control: an echoed bus register piped to python" "$(bash_json 'echo "bus register x" | python3 -')"

echo "== the mandated search routes are data, a pager or wrapped run still denies =="
WT="$(cd "$HOOKS/../.." && pwd)"
allow "9915 git grep for bus register piped to head" \
    "$(cwd_json "git grep -n -E 'bus register|exit 18' -- scripts/handover/chief-kit/headed-arm-worker.sh | head" "$WT")"
allow "9915 qmd-bounded query naming bus register" \
    "$(cwd_json 'bash scripts/lib/qmd-bounded.sh query -c jira-himmel "session name bus register refusal"' "$WT")"
allow "9915 rtk proxy grep for bus register" "$(cwd_json 'rtk proxy grep -m5 "bus register failed" f.log' "$WT")"
deny  "9915 control: bus register x" "$(cwd_json 'bus register x' "$WT")"
deny  "9915 control: git grep -O runs its pager" "$(cwd_json "git grep -O'sh -c \"bus register x\"' x" "$WT")"
deny  "9915 control: git grep -nO in a short-option cluster" "$(cwd_json "git grep -nO'sh -c \"bus register x\"' x" "$WT")"
deny  "9915 control: git grep --open-files-in-pager=sh" "$(cwd_json "git grep --open-files-in-pager=sh -e 'bus register x' f" "$WT")"
deny  "9915 control: git grep --open abbreviates --open-files-in-pager" "$(cwd_json "git grep --open -e 'bus register x' f" "$WT")"
deny  "9915 control: bash -c bus register" "$(cwd_json "bash -c 'bus register x'" "$WT")"
deny  "9915 control: ls the bus root" "$(cwd_json 'ls ~/.local/state/himmel/bus' "$WT")"
deny  "9915 control: rtk proxy of a bus register" "$(cwd_json 'rtk proxy bus register x' "$WT")"
deny  "9915 control: rtk proxy of git grep -O" "$(cwd_json "rtk proxy git grep -O'sh -c \"bus register x\"' x" "$WT")"
deny  "9915 control: qmd-bounded with a verb other than query" "$(cwd_json 'bash scripts/lib/qmd-bounded.sh bus register x' "$WT")"
deny  "9915 control: git grep -O built by an expansion" "$(cwd_json "git grep \"-O\${x}sh -c 'bus register x'\" -e foo f" "$WT")"
deny  "9915 control: git grep --open-files-in-pager= built by an expansion" \
    "$(cwd_json "git grep --open-files-in-pager=\${x}\"sh -c 'bus register x'\" -e foo f" "$WT")"
deny  "9915 control: git grep -O with a quoted variable pager" "$(cwd_json "git grep -O\"\$v\" -e 'bus register x' f" "$WT")"
deny  "9915 control: rtk proxy of git grep -O built by an expansion" \
    "$(cwd_json "rtk proxy git grep \"-O\${x}sh -c 'bus register x'\" -e foo f" "$WT")"
deny  "9915 control: rtk proxy of git grep -O with a quoted variable pager" \
    "$(cwd_json "rtk proxy git grep -O\"\$v\" -e 'bus register x' f" "$WT")"

echo "== model failures: the text reader decides =="
HDOC=$'cat > /tmp/notes.md <<\'EOF\'\nbus register x\nEOF'
STUBS="$(mktemp -d "${TMPDIR:-/tmp}/busstore-stubs.XXXXXX")" || exit 1
REAL_JQ="$(command -v jq)"
stub_path() {
    local d="$STUBS/$1" t
    mkdir -p "$d"
    for t in cat tr readlink; do ln -s "$(command -v "$t")" "$d/$t"; done
    printf '%s\n' "$d"
}
stub_run() {
    OUT="$(printf '%s' "$2" | env -i PATH="$1" "$BASH" "$HOOK" 2>/dev/null)"
    RC=$?
}
verb_denied() {
    [ "$RC" = 2 ] || return 1
    case "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)" in
        "bus store-deny: bus register|bind|rebind is the launcher's, not a session's."*) return 0 ;;
        *) return 1 ;;
    esac
}
D="$(stub_path rc3)"; ln -s "$REAL_JQ" "$D/jq"; ln -s "$(command -v shfmt || echo /nonexistent)" "$D/shfmt"
stub_run "$D" "$(bash_json "$HDOC"$'\n)')"
if verb_denied; then ok "parse failure (rc 3) -> text reader denies"; else bad "parse failure (rc 3): rc=$RC out=$OUT"; fi
D="$(stub_path rc4)"; ln -s "$REAL_JQ" "$D/jq"
printf '#!/bin/sh\necho not-json\n' > "$D/shfmt"; chmod +x "$D/shfmt"
stub_run "$D" "$(bash_json "$HDOC")"
if verb_denied; then ok "model error (rc 4) -> text reader denies"; else bad "model error (rc 4): rc=$RC out=$OUT"; fi
D="$(stub_path jqfail)"; ln -s "$(command -v shfmt || echo /nonexistent)" "$D/shfmt"
printf '#!/bin/sh\nfor a; do case "$a" in *"def isbus"*) exit 5 ;; esac; done\nexec "%s" "$@"\n' "$REAL_JQ" > "$D/jq"
chmod +x "$D/jq"
stub_run "$D" "$(bash_json "$HDOC")"
if verb_denied; then ok "verdict jq failure -> text reader denies"; else bad "verdict jq failure: rc=$RC out=$OUT"; fi
rm -rf "$STUBS"

echo "== no shfmt: the text reader decides, exactly as before the model =="
NOSHFMT="$(mktemp -d "${TMPDIR:-/tmp}/busstore-noshfmt.XXXXXX")" || exit 1
for t in jq cat tr readlink; do ln -s "$(command -v "$t")" "$NOSHFMT/$t"; done
OUT="$(printf '%s' "$(bash_json 'bus register x')" | env -i PATH="$NOSHFMT" "$BASH" "$HOOK" 2>/dev/null)"
RC=$?
if verb_denied; then ok "no shfmt, bus register -> deny"; else bad "no shfmt, bus register: rc=$RC out=$OUT"; fi
OUT="$(printf '%s' "$(bash_json 'git commit -m "fix bus register retry"')" | env -i PATH="$NOSHFMT" "$BASH" "$HOOK" 2>/dev/null)"
RC=$?
if verb_denied; then ok "no shfmt, quoted bus register text -> deny (text reader)"; else bad "no shfmt, quoted text: rc=$RC out=$OUT"; fi
OUT="$(printf '%s' "$(bash_json 'bus status')" | env -i PATH="$NOSHFMT" "$BASH" "$HOOK" 2>/dev/null)"
RC=$?
if [ "$RC" = 0 ] && [ -z "$OUT" ]; then ok "no shfmt, bus status -> allow, silent"; else bad "no shfmt, bus status: rc=$RC out=$OUT"; fi
rm -rf "$NOSHFMT"

echo "== a command model that runs past its bound denies =="
mkdir -p "$SCR/slow-model" && printf '#!/bin/sh\ncase "$1" in --version) exit 0 ;; esac\ncase "$5" in jq) exit 124 ;; esac\nexit 0\n' >"$SCR/slow-model/timeout" && chmod +x "$SCR/slow-model/timeout"
run "$(bash_json 'bus send chief /tmp/register.txt')" XDG_STATE_HOME="$SCR/state" PATH="$SCR/slow-model:$PATH"
if [ "$RC" = 2 ] && [[ $OUT == *"timed out"* ]]; then ok "a timed-out command model denies a command that names bus and a verb"; else bad "timed-out model: rc=$RC out=$OUT"; fi

echo "== allowed bus verbs =="
allow "bus status" "$(bash_json 'bus status')"
allow "bus status <name>" "$(bash_json 'bus status x')"
allow "bus peers" "$(bash_json 'bus peers')"
allow "bus wait" "$(bash_json 'bus wait --for x')"
allow "bus send" "$(bash_json 'bus send chief /tmp/body.txt --re 4')"
allow "bus adopt" "$(bash_json 'bus adopt new-chief')"
allow "path-qualified bin/bus send" "$(bash_json 'node marketplace/plugins/himmel-bus/bin/bus send chief /tmp/b.txt')"

echo "== unrelated work stays silent =="
allow "plain ls" "$(bash_json 'ls -la')"
allow "git grep for the env var name" "$(bash_json 'git grep HIMMEL_BUS_NAME scripts')"
allow "echo of the env var" "$(bash_json 'echo $HIMMEL_BUS_NAME')"
allow "himmel-bus plugin path (hyphen)" "$(bash_json 'ls marketplace/plugins/himmel-bus/lib')"
allow "bus-deliver hook path" "$(bash_json 'bash scripts/hooks/bus-deliver-hook.sh')"
allow "sibling file himmel/bus.json is not the bus root (Bash)" "$(bash_json 'cat /tmp/himmel/bus.json')"
allow "sibling file himmel/bus.json is not the bus root (Write)" "$(file_json Write '/tmp/himmel/bus.json')"
deny  "the bus root as a trailing directory still denies" "$(bash_json 'ls /tmp/himmel/bus')"
allow "Write to an ordinary file" "$(file_json Write '/tmp/x.txt')"
allow "Edit in the himmel-bus plugin" "$(file_json Edit 'marketplace/plugins/himmel-bus/lib/store.mjs')"
allow "non-Bash non-file tool" "$(jq -nc '{tool_name:"Agent",tool_input:{prompt:"cat himmel/bus/log/a"}}')"

echo "== substitution openers: a body is its own segment, an opener alone is no candidate =="
allow "two process substitutions" "$(bash_json 'diff <(sort a.txt) <(sort b.txt)')"
allow "gh pr create with two command substitutions" "$(bash_json 'gh pr create --title "$(git log -1 --format=%s)" --body "$(cat /tmp/body.md)"')"
allow "git commit with two command-substitution messages" "$(bash_json 'git commit -m "$(cat a.txt)" -m "$(cat b.txt)"')"
allow "two arithmetic expansions" "$(bash_json 'echo $((a + b)) $((c + d))')"
allow "two assignments from substitutions" "$(bash_json 'A=$(git rev-parse HEAD) B=$(cat x.txt) make')"
allow "bus send with a substitution body" "$(bash_json 'bus send c "$(cat /tmp/m.txt)" --summary "$(date)"')"
deny  "bus register inside a command substitution" "$(bash_json '$(bus register x)')"
deny  "bus rebind inside a quoted command substitution" "$(bash_json 'echo "$(bus rebind z)"')"
deny  "bus bind inside a process substitution" "$(bash_json 'cat <(bus bind y)')"
deny  "bus register inside backticks" "$(bash_json 'echo `bus register x`')"
deny  "bus register behind an assignment substitution" "$(bash_json 'X=$(bus register y) true')"
deny  "a closed substitution between bus and the verb" "$(bash_json 'bus $(true) register legX')"
deny  "a quoted substitution between bus and the verb" "$(bash_json 'bus "$(:)" bind x')"
deny  "a process substitution between bus and the verb" "$(bash_json 'bus <(:) rebind x')"
deny  "an open substitution with a body between bus and the verb" "$(bash_json 'bus $(echo a b) register x')"
deny  "a quoted open substitution with a body between bus and the verb" "$(bash_json 'bus "$(cat f)" register x')"
deny  "a bus word inside a closed body still pairs with a verb after it (a pop never lowers seen)" "$(bash_json 'echo $(bus status) register')"
deny  "a quoted paren in a subshell does not hide the verb" "$(bash_json "( bus --summary ')' register legX --role chief )")"
deny  "a quoted paren in a command substitution does not hide the verb" "$(bash_json 'echo "$(bus --summary '"')'"' register legX --role chief)"')"
deny  "an escaped paren in a backtick body does not hide the verb" "$(bash_json 'echo `bus --summary \) bind x 1`')"
deny  "a nested substitution between bus and the verb" "$(bash_json 'bus $(echo $(date) x) register y')"

echo "== no jq: the raw root text is still scanned =="
NOJQ="$(mktemp -d)" || exit 1
for t in cat tr readlink; do ln -s "$(command -v "$t")" "$NOJQ/$t"; done
OUT="$(printf '%s' "$(bash_json "cat $ROOT/log/a")" | env -i PATH="$NOJQ" "$BASH" "$HOOK" 2>/dev/null)"
RC=$?
if [ "$RC" = 2 ]; then ok "no jq, payload naming the root -> deny"; else bad "no jq, root named: rc=$RC"; fi
OUT="$(printf '%s' "$(bash_json 'ls /tmp')" | env -i PATH="$NOJQ" "$BASH" "$HOOK" 2>/dev/null)"
RC=$?
if [ "$RC" = 0 ] && [ -z "$OUT" ]; then ok "no jq, ordinary payload -> allow, silent"; else bad "no jq, ordinary: rc=$RC out=$OUT"; fi
rm -rf "$NOJQ"

echo "== fail closed on an unparseable payload that names the root =="
run "not json at all: cat $ROOT/log/a.jsonl"
if [ "$RC" = 2 ]; then ok "garbage naming the bus root -> deny"; else bad "garbage naming the root: rc=$RC"; fi
run "not json at all"
if [ "$RC" = 0 ] && [ -z "$OUT" ]; then ok "garbage not naming the root -> allow, silent"; else bad "garbage without root: rc=$RC out=$OUT"; fi
run ''
if [ "$RC" = 0 ] && [ -z "$OUT" ]; then ok "empty stdin -> allow, silent"; else bad "empty stdin: rc=$RC out=$OUT"; fi
run '{"tool_name":"Bash","tool_input":{"command":["cat","himmel/bus/log/a"]}}'
if [ "$RC" = 2 ]; then ok "non-string command naming the root -> deny"; else bad "non-string command: rc=$RC"; fi

echo "== a file path over the CLI's 4096 limit =="
bytes_of() { printf '%s' "$1" | wc -c | tr -d ' '; }
need_bytes() {
    local n
    n="$(bytes_of "$2")"
    case "$n" in '' | *[!0-9]*) echo "FAIL: fixture $1 could not be measured" >&2; exit 1 ;; esac
    if [ "$n" -lt "$3" ] || [ "$n" -gt "$4" ]; then echo "FAIL: fixture $1 is $n bytes, not $3 to $4" >&2; exit 1; fi
}
mkpath() {
    local p="$1/" seg n
    seg="$(printf 'a%.0s' $(seq 1 99))/"
    n="$(bytes_of "$p")"
    while [ $((n + 100)) -lt "$2" ]; do p="$p$seg"; n=$((n + 100)); done
    while [ "$n" -lt "$2" ]; do p="${p}b"; n=$((n + 1)); done
    printf '%s' "$p"
}
NL_PAD="$(printf '\n%.0s' $(seq 1 4100); printf x)"; NL_PAD="${NL_PAD%x}"
P4096="$(mkpath "$SCR/long" 4096)"
P4097="${P4096}b"
U4="$(printf '\360\237\230\200')"
SEG4=""; for _i in $(seq 1 50); do SEG4="$SEG4$U4"; done
PU="$SCR/wide"; for _i in $(seq 1 22); do PU="$PU/$SEG4"; done
P_NL="$SCR/notes.txt$NL_PAD"
need_bytes "the 4096-byte path" "$P4096" 4096 4096
need_bytes "the 4097-byte path" "$P4097" 4097 4097
need_bytes "the non-ASCII path" "$PU" 4097 1000000
P_NL_BYTES=$(($(bytes_of "$SCR/notes.txt") + 4100))
need_bytes "the newline-padded path" "$P_NL" "$P_NL_BYTES" "$P_NL_BYTES"
allow "control: a benign path of exactly 4096 bytes" "$(file_json Write "$P4096")"
deny "a benign path of 4097 bytes" "$(file_json Write "$P4097")"
deny "a benign non-ASCII path over 4096 bytes" "$(file_json Write "$PU")"
deny "a benign short path followed by 4100 newlines" "$(file_json Write "$P_NL")"
mkshim() {
    mkdir -p "$1" || return 1
    printf '#!/bin/sh\ncase "$*" in *utf8bytelength*) cat >/dev/null; [ %s = junk ] && { echo x; exit 0; }; exit 1 ;; esac\nexec "%s" "$@"\n' "$2" "$REAL_JQ" > "$1/jq" && chmod +x "$1/jq"
}
{ mkshim "$SCR/shim-fail" fail && mkshim "$SCR/shim-junk" junk; } || { echo "FAIL: cannot build the jq shims" >&2; exit 1; }
deny "the path-length read fails" "$(file_json Write "$SCR/notes.txt")" "PATH=$SCR/shim-fail:$PATH"
deny "the path-length read prints no integer" "$(file_json Write "$SCR/notes.txt")" "PATH=$SCR/shim-junk:$PATH"
deny "NotebookEdit with a notebook_path of 4097 bytes" "$(jq -nc --arg p "$P4097" '{tool_name:"NotebookEdit",tool_input:{notebook_path:$p}}')"

echo "== bypass =="
allow "BUS_STORE_GUARD_OK=1 + bus register -> allow" "$(bash_json 'bus register x --role worker')" BUS_STORE_GUARD_OK=1
deny  "BUS_STORE_GUARD_OK=0 does not bypass" "$(bash_json 'bus register x --role worker')" BUS_STORE_GUARD_OK=0

echo "== residual: a speed bump, not a fence (pins what text matching misses) =="
allow "residual: interpreter assembles the path" \
    "$(bash_json "python3 -c \"import os; open(os.path.expanduser('~/.local/state/hi'+'mmel/b'+'us/cur/a'),'w')\"")"

echo
echo "Summary: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
