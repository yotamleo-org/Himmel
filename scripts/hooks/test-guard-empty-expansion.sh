#!/usr/bin/env bash
# test-guard-empty-expansion.sh — block-read-secrets.sh denies its protected
# command behind a variable expansion that expands to nothing, and keeps
# allowing read-only look-alikes that name no protected target.
# block-git-stash.sh no longer calls the expansion lib; its literal rows stay
# below.
#
# Nothing is executed: each command is only piped to a hook as JSON, with a
# scratch HOME. Platform guard: bash 3.2-safe; needs jq (SKIP without).
# shellcheck disable=SC2016  # commands are literal text with $ expansions, never expanded here
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }
T=$(mktemp -d "${TMPDIR:-/tmp}/gee.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/cwd"

pass=0; fail=0

verdict() {
  local json rc
  json=$(jq -cn --arg c "$2" --arg d "$T/cwd" \
    '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')
  (cd "$T/cwd" && printf '%s' "$json" | env -i HOME="$T/home" PATH="$PATH" TMPDIR="$T" \
    bash "$HERE/$1" >/dev/null 2>&1)
  rc=$?
  case "$rc" in 2) V=deny ;; 0) V=allow ;; *) V="rc=$rc" ;; esac
}

check() {
  verdict "$2" "$3"
  if [ "$V" = "$1" ]; then
    pass=$((pass+1))
  else
    fail=$((fail+1)); echo "FAIL $2: want $1, got $V: $3"
  fi
}

deny_shapes() {
  local h=$1 p=$2 a=$3
  # shellcheck disable=SC2016  # the commands are literal text with $ expansions
  {
    check deny "$h" "$p $a"
    check deny "$h" "\${V:-}$p $a"
    check deny "$h" "\${V%x}$p $a"
    check deny "$h" "R=Q; \${!R}$p $a"
    check deny "$h" "\$V\${Z}$p $a"
    check deny "$h" "\$V $p $a"
    check deny "$h" "V=/; \$V:t$p $a"
    check deny "$h" "V=ab; \${V[1,-3]}$p $a"
    check deny "$h" "V=Q; \${(P)V}$p $a"
    check deny "$h" "echo hi; \${V:-}$p $a"
    check deny "$h" "\${V+'{}'}$p $a"
    check deny "$h" "\${V+'}'}$p $a"
    check deny "$h" "\${V+\"{\"}$p $a"
    check deny "$h" "\${V:-\\}}$p $a"
    check deny "$h" "\${V#{}$p $a"
    check deny "$h" "\${V:-\${Z}}$p $a"
    check deny "$h" "\${V:-\$(true })}$p $a"
    check deny "$h" "\${V:-\`true }\`}$p $a"
    check deny "$h" "\${V:-\$(echo ')}')}$p $a"
    check deny "$h" "\${V:-\$(printf \"\" \")\"; true })}$p $a"
    check deny "$h" "\${V:-\$(echo \"\$(true })\")}$p $a"
    check deny "$h" "\${V:-\$( (true) ; true })}$p $a"
    check deny "$h" "\${V:-\$(echo \"}$p $a"
    check deny "$h" "\${V:-\`echo \"}$p $a"
    check deny "$h" "\${V+\"\${Z:-\"}\"}\"}$p $a"
    check deny "$h" "\${V+\$'\\'}'}$p $a"
    check deny "$h" "\${V+\$[}]}$p $a"
    check deny "$h" "\${V:-\$((1))}$p $a"
  }
}

check deny block-git-stash.sh 'git stash'
deny_shapes block-read-secrets.sh 'cat' '.env'
check deny block-read-secrets.sh 'cat ${V:-} .env'

for op in ':-' '-' ':=' '=' ':+' '+'; do
  check deny block-read-secrets.sh "\${V${op}cat} .env"
done
check deny block-read-secrets.sh '${A:-cat} ${B:-x} .env'
check deny block-read-secrets.sh '${A:-cat} ${B:-x} ${C:-y} .env'
check deny block-read-secrets.sh '${B:-x} ${A:-cat} .env'
check allow block-read-secrets.sh '${A:-cat} ${B:-x} README.md'
for n in 6 63 64 70; do
  tail=$(i=0; while [ "$i" -lt "$n" ]; do printf ' ${Z:-}'; i=$((i+1)); done)
  check deny block-read-secrets.sh '${V:-cat} .env'"$tail"
done
check deny block-read-secrets.sh '${V:-${Z:-cat}} .env'
check allow block-git-stash.sh '${A:-git} ${B:-x} stash list'
check allow block-git-stash.sh '${V} stash drop'
check allow block-git-stash.sh '${V:-git} stash list'
check allow block-git-stash.sh '${V:-echo} stash drop'

check allow block-git-stash.sh 'echo ${V:-x}'
for h in block-git-stash.sh block-read-secrets.sh; do
  check allow "$h" 'echo "${X:-$(date)}"'
  check allow "$h" 'ls "${D:-$(pwd)}"'
  check allow "$h" 'git log "${R:-$(cat f)}"'
done
check allow block-git-stash.sh 'ls $D'
check allow block-git-stash.sh 'git stash list'
check allow block-git-stash.sh '${V:-}git stash list'
check allow block-git-stash.sh 'git ${V:-} stash show'
check allow block-git-stash.sh 'git ${V:-} status'
check allow block-git-stash.sh 'grep -rn "git stash" $DIR'
check allow block-read-secrets.sh 'echo ${V:-x}'
check allow block-read-secrets.sh 'ls $D'
check allow block-read-secrets.sh 'cat $F'
check allow block-read-secrets.sh 'cat ${V:-} README.md'
check allow block-read-secrets.sh '${V:-}cat README.md'
check allow block-read-secrets.sh 'grep -n foo "$DIR/notes.md"'

check allow block-read-secrets.sh 'grep -n "a\|b\$s" f'
check allow block-read-secrets.sh 'bash -c true; grep -n "wire \"\$a\" x" f'
check allow block-read-secrets.sh 'bash -c true; grep -n "\$a\$b\" \"\$c\"" f'
check allow block-read-secrets.sh 'bash -c true; ls > $O; wc -l < $O | cat; (sort < $O) > $P && ls'
check deny block-read-secrets.sh 'ls > $O; cat $V.env'
check deny block-read-secrets.sh 'cat < $V .env'
check deny block-read-secrets.sh 'cat < $V.env'
check deny block-read-secrets.sh 'eval "cat \"\$V\".env"'
check deny block-read-secrets.sh 'eval "cat \$V\$W.env"'
check allow block-read-secrets.sh 'grep -n "\"\$CLAUDE" f'
check allow block-read-secrets.sh 'grep -n "st.json\|has_seen\|\.cur\|\$sgn" scripts/usage/usage-compute.sh'
check allow block-read-secrets.sh 'grep -n "x\\\${V}y" f'
check deny block-read-secrets.sh 'cat \\$V.env'
check deny block-read-secrets.sh 'cat "\\$V.env"'
check deny block-read-secrets.sh 'cat \\${V}.env'
check deny block-read-secrets.sh 'cat \\\\$V.env'
check deny block-read-secrets.sh 'echo \$(cat .env)'
check deny block-read-secrets.sh 'echo \$V; ${V:-}cat .env'
check deny block-read-secrets.sh 'echo \${V}$(cat .env)'
check deny block-read-secrets.sh 'grep -n "^| `pair-" f'
check deny block-read-secrets.sh 'eval \${V:-}cat .env'
check deny block-read-secrets.sh 'eval \$V cat .env'
check deny block-read-secrets.sh 'bash -c "\${V:-}cat .env"'
check deny block-read-secrets.sh 'sh -c "\$V cat .env"'
check deny block-read-secrets.sh 'echo `\${V:-}cat .env`'
check deny block-read-secrets.sh 'eval \$x"; cat .env; "'
check deny block-read-secrets.sh 'echo $\$c{ ; ${V}cat .env'
check deny block-read-secrets.sh 'echo $$c\$d{ ; ${V}cat .env'
check deny block-read-secrets.sh 'echo $\${Z}" ; ${V}cat .env"'

row() {
  if [ "$2" = "$3" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $1: want $2, got $3"; fi
}
unset SLOW ONCE NEST
cat > "$T/stub.sh" <<'EOF'
c=$(jq -r .tool_input.command)
echo "$c" >> "$LOG/seen"
: > "$LOG/run.$$"
set -- "$LOG"/run.*
echo "$#" >> "$LOG/side"
sleep 0.2
rm -f "$LOG/run.$$"
[ "$c" != "$KILL" ] || [ -z "${GUARD_EXPANSION_ALONE:-}" ] || kill -9 $$
if [ "$c" = "${SLOW:-}" ]; then : > "$LOG/slow-began"; sleep 4; : > "$LOG/slow-done"; fi
if [ "$c" = "${ONCE:-}" ] && [ -n "${GUARD_EXPANSION_ALONE:-}" ]; then exit 2; fi
if [ "$c" = "$DENY" ]; then
  n=0
  while [ -n "${SLOW:-}" ] && [ ! -e "$LOG/slow-began" ] && [ "$n" -lt 100 ]; do n=$((n+1)); sleep 0.1; done
  echo "stub says no" >&2; exit 2
fi
if [ -n "${NEST:-}" ] && [ "$GUARD_EXPANSION_DEPTH" = 1 ]; then
  . "$NEST"
  c='y ${A:-a} ${B:-b} ${C:-c}'
  guard_expansion_recheck "$0" "$(jq -cn --arg c "$c" '{tool_input:{command:$c}}')" "$c" || exit 2
fi
EOF
recheck() {
  rm -rf "$T/log"; mkdir "$T/log"
  (
    export LOG="$T/log" DENY="$1" KILL="$2"
    [ -z "$3" ] || export GUARD_EXPANSION_ALONE=1
    # shellcheck source=../lib/guard-empty-expansion.sh
    . "$HERE/../lib/guard-empty-expansion.sh"
    c='x ${A:-a} ${B:-b} ${C:-c} ${D:-d} ${E:-e}'
    guard_expansion_recheck "$T/stub.sh" "$(jq -cn --arg c "$c" '{tool_input:{command:$c}}')" "$c"
    echo $? > "$T/log/rc"
  ) 2>&1 | cat > "$T/log/err"
  cat "$T/log/rc"
}
most() { sort -n "$T/log/side" | tail -1; }
row 'five default words, all combinations allowed' 0 "$(recheck none none '')"
row 'every combination is read once' '32 32' "$(sort -u "$T/log/seen" | wc -l | tr -d ' ') $(wc -l < "$T/log/seen" | tr -d ' ')"
row 'up to four combinations are read side by side' yes "$(n=$(most); if [ "$n" -gt 1 ] && [ "$n" -le 4 ]; then echo yes; else echo "$n"; fi)"
row 'with further readings below them, allowed' 0 "$(NEST="$HERE/../lib/guard-empty-expansion.sh" recheck none none '')"
row 'and all of them are read' 288 "$(wc -l < "$T/log/seen" | tr -d ' ')"
row 'and never more than four at once' yes "$(n=$(most); if [ "$n" -gt 1 ] && [ "$n" -le 4 ]; then echo yes; else echo "$n"; fi)"
row 'a refusal below such a reading refuses' 2 "$(NEST="$HERE/../lib/guard-empty-expansion.sh" recheck 'y  b ' none '')"
row 'inside such a reading they run one by one' 0 "$(recheck none none 1)"
row 'and never two at once' 1 "$(most)"
for w in 'x a    ' 'x  b c  ' 'x a b c d ' 'x     e' 'x a  c  ' 'x a b c d e' 'x     '; do
  row "a refused combination refuses ($w)" 2 "$(recheck "$w" none '')"
  row "and says why once ($w)" 1 "$(grep -c 'stub says no' "$T/log/err")"
done
row 'a reading that is killed refuses' 2 "$(recheck none 'x  b c  ' '')"
row 'a refusal below a reading side by side refuses' 2 "$(NEST="$HERE/../lib/guard-empty-expansion.sh" ONCE='y  b ' recheck none none '')"
row 'a refused reading is not read again' 2 "$(ONCE='x  b c  ' recheck none none '')"
row 'and its own answer is shown' '1 1' "$(grep -cx 'x  b c  ' "$T/log/seen") $(grep -c 'rc=2)' "$T/log/err")"
row 'a refusal refuses while a later slow reading still runs' 2 "$(SLOW='x a b   ' recheck 'x  b   ' none '')"
row 'and does not wait for its end' 'began' "$(cd "$T/log" && echo slow-* | sed 's/slow-//g')"

echo "guard-empty-expansion: $pass passed, $fail failed"
[ "$fail" = 0 ]
