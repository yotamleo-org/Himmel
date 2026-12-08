#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016,SC2181 # compact status assertions; SC2016: raw-shape command strings are intentionally single-quoted literals.
# Tests for block-jira-compound-write.sh.
set -uo pipefail
unset CDPATH
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="$SCRIPT_DIR/block-jira-compound-write.sh"
unset JIRA_COMPOUND_WRITE_OK JIRA_CLI
JIRA="/c/Users/x/himmel/scripts/jira/dist/index.js"

fails=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; fails=$((fails + 1)); }

ERR="$(mktemp)"
trap 'rm -f "$ERR"' EXIT

json_str() {
  printf '%s' "$1" | node -e 'let d="";process.stdin.on("data",c=>d+=c).on("end",()=>process.stdout.write(JSON.stringify(d)))'
}

run_hook() {
  printf '{"tool_name":"%s","tool_input":{"command":%s}}' "$1" "$(json_str "$2")" \
    | bash "$HOOK" >/dev/null 2>"$ERR"
  RC=$?
}

run_hook Bash "JIRA_PROJECT_KEY=HIMMEL node $JIRA create --type Task --title \"a\" --desc \"\$(cat /tmp/a.md)\" ; node $JIRA create --type Task --title \"b\" --desc \"\$(cat /tmp/b.md)\""
[ "$RC" -eq 2 ] && pass "incident compound create bounced" || fail "incident shape not bounced (rc=$RC)"
grep -q -- "--desc-file" "$ERR" || fail "bounce message omits the --desc-file guidance"
grep -q "Write tool" "$ERR" || fail "bounce message omits the Write-tool guidance"

run_hook Bash 'echo hello && ls -la /tmp | head -5'
[ "$RC" -eq 0 ] && pass "compound without jira allowed" || fail "non-jira compound bounced (rc=$RC)"

run_hook Bash "node $JIRA create --type Task --title \"x\" --desc-file /tmp/b.md"
[ "$RC" -eq 0 ] && pass "literal jira create allowed" || fail "literal create bounced (rc=$RC)"

run_hook Bash "node $JIRA comment ACME-1 --comment-file /tmp/c.md"
[ "$RC" -eq 0 ] && pass "literal jira comment allowed" || fail "literal comment bounced (rc=$RC)"

run_hook Bash "node $JIRA transition ACME-1 Done"
[ "$RC" -eq 0 ] && pass "literal jira transition allowed" || fail "literal transition bounced (rc=$RC)"

run_hook Bash "cd /c/Users/x/himmel && node $JIRA create --type Task --title \"x\" --desc-file /tmp/b.md"
[ "$RC" -eq 0 ] && pass "cd-prefixed literal create allowed" || fail "cd-prefixed create bounced (rc=$RC)"

run_hook Bash "cat > /tmp/b.md <<'EOF'
body line
EOF
node $JIRA create --type Task --title \"x\" --desc-file /tmp/b.md"
[ "$RC" -eq 2 ] && pass "heredoc-embedded create bounced" || fail "heredoc shape not bounced (rc=$RC)"

run_hook Bash "cat > /tmp/doc.md <<'EOF'
Run this to file a ticket:
node $JIRA create --type Task --title x
EOF"
[ "$RC" -eq 0 ] && pass "CLI text inside a heredoc body allowed" || fail "heredoc doc-body falsely bounced (rc=$RC)"

run_hook Bash "sudo apt install q ; echo ok  # node $JIRA create --title x"
[ "$RC" -eq 0 ] && pass "CLI text inside a comment allowed" || fail "comment falsely bounced (rc=$RC)"

crlf_cmd=$(printf 'cat > /tmp/b.md <<%sEOF%s\r\nbody\r\nEOF\r\nnode %s create --type Task --title x --desc-file /tmp/b.md' "'" "'" "$JIRA")
run_hook Bash "$crlf_cmd"
[ "$RC" -eq 2 ] && pass "CRLF heredoc + trailing write bounced" || fail "CRLF heredoc swallowed the write (rc=$RC)"

tab_cmd=$(printf 'cat > /tmp/doc.md <<\t%sEOF%s\nnode %s create --type Task --title x\nEOF' "'" "'" "$JIRA")
run_hook Bash "$tab_cmd"
[ "$RC" -eq 0 ] && pass "tab-separated heredoc delimiter parsed (body is data)" || fail "tab-delimited heredoc body scanned as code (rc=$RC)"

run_hook Bash "cat <<EOF
\$(node $JIRA create --type Task --title x)
EOF"
[ "$RC" -eq 2 ] && pass "write in an UNQUOTED heredoc body bounced" || fail "unquoted-heredoc write missed (rc=$RC)"

run_hook Bash "cat <<'EOF'
\$(node $JIRA create --type Task --title x)
EOF"
[ "$RC" -eq 0 ] && pass "same text in a QUOTED heredoc body allowed" || fail "quoted-heredoc doc text bounced (rc=$RC)"

for op in ';' '|'; do
  run_hook Bash "echo ok${op}node $JIRA create --desc \"\$(cat /tmp/a.md)\""
  [ "$RC" -eq 2 ] || fail "write after a space-less '${op}' missed (rc=$RC)"
done
pass "writes adjacent to ; and | bounced without cosmetic spaces"

run_hook Bash "grep -q x /tmp/f || node $JIRA create --desc \"\$(cat /tmp/a.md)\""
[ "$RC" -eq 0 ] && pass "|| fallback write left alone" || fail "|| fallback write bounced (rc=$RC)"

run_hook Bash "test -f body && node $JIRA create --desc \"\$(cat body)\""
[ "$RC" -eq 0 ] && pass "&& prerequisite-gated write left alone" || fail "&& gated write bounced (rc=$RC)"

run_hook Bash "node $JIRA get ACME-1 || node $JIRA create --desc \"\$(cat body)\""
[ "$RC" -eq 0 ] && pass "get-or-create fallback left alone" || fail "get||create bounced (rc=$RC)"

run_hook Bash "false && { echo skipped; node $JIRA create --desc \"\$(cat b)\"; }"
[ "$RC" -eq 0 ] && pass "grouped conditional RHS left alone" || fail "grouped conditional write bounced (rc=$RC)"

run_hook Bash "true || ( echo fallback; node $JIRA create --desc \"\$(cat b)\" )"
[ "$RC" -eq 0 ] && pass "grouped || fallback left alone" || fail "grouped || fallback bounced (rc=$RC)"

run_hook Bash "python setup.py; exit; node $JIRA create --type Task --title x --desc \"\$(cat body)\""
[ "$RC" -eq 0 ] && pass "write after unconditional exit (unreachable) left alone" || fail "unreachable-after-exit write bounced (rc=$RC)"

run_hook Bash "node $JIRA create --type Task --title x --desc \"\$(cat body)\"; exit"
[ "$RC" -eq 2 ] && pass "reachable write before exit still bounced" || fail "write before exit missed (rc=$RC)"

for term in "exit>/dev/null" "command exit" "builtin exit"; do
  run_hook Bash "$term; node $JIRA create --type Task --title x --desc \"\$(cat body)\""
  [ "$RC" -eq 0 ] || fail "write after '$term' (unreachable) bounced (rc=$RC)"
done
pass "wrapped/redirected unconditional exit truncates scanning"

for term in \
  "exec node build.js" \
  "exec /usr/bin/node build.js" \
  "exec node build.js >out" \
  "FOO=1 exit" \
  "FOO=1 BAR=2 exit" \
  "FOO=1 exec node build.js" \
  "command exec node build.js" \
  ; do
  run_hook Bash "$term; node $JIRA create --type Task --title x --desc \"\$(cat body)\""
  [ "$RC" -eq 0 ] || fail "write after '$term' (unreachable) bounced (rc=$RC)"
done
pass "exec-with-command / assignment-prefixed terminators truncate scanning"

for redir in "exec >/tmp/f" "exec 2>&1" "exec >/tmp/f 2>&1" "exec>>/tmp/f" "exec 2</tmp/f" \
             "exec > /tmp/f" "exec > /var/log/out.log 2>&1" "exec >> /tmp/f" "exec 2> /tmp/f" "exec < /tmp/f"; do
  run_hook Bash "$redir; node $JIRA create --type Task --title x --desc \"\$(cat body)\""
  [ "$RC" -eq 2 ] || fail "write after '$redir' NOT bounced (exec-redirect misread as terminator) (rc=$RC)"
done
pass "exec-redirect-only does NOT truncate scanning (glued + space-separated targets)"

run_hook Bash "exec > /tmp/f node build.js; node $JIRA create --type Task --title x --desc \"\$(cat body)\""
[ "$RC" -eq 0 ] && pass "exec <redirect> <command> still terminates (target not misread as the command)" || fail "exec-redirect-then-command not treated as terminator (rc=$RC)"

run_hook Bash "exec; node $JIRA create --type Task --title x --desc \"\$(cat body)\""
[ "$RC" -eq 2 ] && pass "bare 'exec' (no-op) does not truncate scanning" || fail "bare 'exec' masked a real write (rc=$RC)"

run_hook Bash "node $JIRA create --type Task --title x --desc \"\$(cat body)\"; exec node build.js"
[ "$RC" -eq 2 ] && pass "write before exec-with-command still bounced" || fail "write before exec missed (rc=$RC)"

run_hook Bash "cd /some/other/checkout && node scripts/jira/dist/index.js create --type Task --title x --desc \"\$(cat body)\""
[ "$RC" -eq 0 ] && pass "cd + relative-canonical CLI fails open (ambiguous cwd)" || fail "cd+relative-CLI resolved to primary (rc=$RC)"

run_hook Bash "node scripts/jira/dist/index.js create --type Task --title x --desc \"\$(cat body)\""
[ "$RC" -eq 2 ] && pass "relative-canonical CLI (no cd) still bounced" || fail "relative CLI no-cd not bounced (rc=$RC)"

run_hook Bash "node $JIRA create --desc \"\$(cat /tmp/a.md)\" || echo failed"
[ "$RC" -eq 2 ] && pass "write BEFORE a || still bounced" || fail "pre-|| write missed (rc=$RC)"

run_hook Bash "node $JIRA create --desc \"\$(cat /tmp/a.md)\" || { echo failed; exit 1; }"
[ "$RC" -eq 2 ] && pass "write before a GROUPED || RHS still bounced" || fail "pre-|| write with grouped RHS missed (rc=$RC)"

run_hook Bash "cat > /tmp/doc.md <<\\EOF
node $JIRA create --type Task --title x
EOF"
[ "$RC" -eq 0 ] && pass "backslash-escaped delimiter body is inert" || fail "<<\\EOF body scanned as code (rc=$RC)"

run_hook Bash "cat > /tmp/doc.md <<-'EOF'
	node $JIRA create --type Task --title x
	EOF"
[ "$RC" -eq 0 ] && pass "<<- closes on a tab-indented delimiter" || fail "<<- tab-indented close not recognised (rc=$RC)"

run_hook Bash "cat > /tmp/doc.md <<'EOF'
body
  EOF
node $JIRA create --type Task --title x
EOF"
[ "$RC" -eq 0 ] && pass "space-indented delimiter does not close the body early" || fail "premature heredoc close (rc=$RC)"

run_hook Bash "key=\"\$( (node $JIRA create --type Task --title x) )\" ; echo \$key"
[ "$RC" -eq 2 ] && pass "write inside \$( (…) ) bounced" || fail "nested-paren substitution write missed (rc=$RC)"

GW_TMP="$(mktemp -d)"
cp "$SCRIPT_DIR/block-jira-compound-write.sh" "$GW_TMP/"
printf '#!/usr/bin/env bash\ntouch "%s/called"\nexit 3\n' "$GW_TMP" > "$GW_TMP/auto-approve-safe-bash.sh"
printf '{"tool_name":"Bash","tool_input":{"command":"node %s create --desc \\"$(cat a)\\" ; echo x"}}' "$JIRA" \
  | bash "$GW_TMP/block-jira-compound-write.sh" >/dev/null 2>&1
gw_rc=$?
[ -f "$GW_TMP/called" ] || fail "broken-gateway case never reached the gateway (vacuous)"
[ "$gw_rc" -eq 0 ] && pass "broken gateway -> fail open" || fail "broken gateway caused a bounce (rc=$gw_rc)"
rm -rf "$GW_TMP"

trail_cmd=$(printf 'cat > /tmp/doc.md <<%sEOF%s\nbody\nEOF \nnode %s create --type Task --title x\nEOF\n' "'" "'" "$JIRA")
run_hook Bash "$trail_cmd"
[ "$RC" -eq 0 ] && pass "trailing-space delimiter does not close the body" || fail "trailing-space delimiter closed early (rc=$RC)"

run_hook Bash "printf x >node $JIRA create"
[ "$RC" -eq 0 ] && pass "redirect to a file named 'node' not treated as a write" || fail "redirect target 'node' classified as a jira write (rc=$RC)"

run_hook Bash "sudo apt install q ; cat > /tmp/f node $JIRA create"
[ "$RC" -eq 0 ] && pass "redirect target + CLI args not treated as a write" || fail "redirect target classified as a jira write (rc=$RC)"

run_hook Bash "sudo apt install q ; >/tmp/out node $JIRA create --desc \"\$(cat a)\""
[ "$RC" -eq 2 ] && pass "leading redirect before a real write still bounced" || fail "leading-redirect write missed (rc=$RC)"

run_hook Bash "sudo apt install q ; node /tmp/myjira/dist/index.js create --title x --desc \"\$(cat b)\""
[ "$RC" -eq 0 ] && pass "near-suffix non-himmel CLI path untouched" || fail "unrelated myjira CLI bounced (rc=$RC)"

run_hook Bash "node $JIRA create --title x --desc \"\$(cat a)\">/tmp/out"
[ "$RC" -eq 2 ] && pass "space-less redirect after a write still bounced" || fail "create>out missed (rc=$RC)"

run_hook Bash "cat <<'A' <<B
node $JIRA create --title x
A
body
B"
[ "$RC" -eq 0 ] && pass "multi-heredoc command fails open (no wrong block)" || fail "multi-heredoc produced a bounce (rc=$RC)"

run_hook Bash "sudo apt install q ; args=(node $JIRA create --title x)"
[ "$RC" -eq 0 ] && pass "array assignment not treated as a write" || fail "array assignment bounced (rc=$RC)"

run_hook Bash "if test -f body; then node $JIRA create --desc \"\$(cat body)\"; fi"
[ "$RC" -eq 0 ] && pass "conditional write left alone (guidance cannot keep the condition)" || fail "conditional write bounced (rc=$RC)"

run_hook Bash "if node $JIRA create --desc \"\$(cat b)\"; then echo ok; fi"
[ "$RC" -eq 0 ] && pass "'if <write>' left alone" || fail "if-prefixed write bounced (rc=$RC)"

run_hook Bash "if test -f body; then
  node $JIRA create --desc \"\$(cat body)\"
fi"
[ "$RC" -eq 0 ] && pass "multiline 'if' body write left alone" || fail "multiline if body bounced (rc=$RC)"

run_hook Bash "for f in a b; do
  node $JIRA create --desc \"\$(cat \$f)\"
done"
[ "$RC" -eq 2 ] && pass "multiline loop body write bounced with the loop recipe" || fail "loop body not bounced (rc=$RC)"

run_hook Bash "case \$x in
  a) node $JIRA create --desc \"\$(cat b)\" ;;
esac"
[ "$RC" -eq 0 ] && pass "case-branch write left alone" || fail "case branch bounced (rc=$RC)"

run_hook Bash "deploy() {
  node $JIRA create --desc \"\$(cat b)\"
}"
[ "$RC" -eq 0 ] && pass "function definition not treated as a write" || fail "function definition bounced (rc=$RC)"

run_hook Bash "function deploy {
  node $JIRA create --desc \"\$(cat b)\"
}"
[ "$RC" -eq 0 ] && pass "'function name { }' definition not treated as a write" || fail "function-keyword definition bounced (rc=$RC)"

run_hook Bash "node $JIRA create --title \"fix function foo\" --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "'function' inside a quoted title still bounces" || fail "quoted 'function' disarmed the guard (rc=$RC)"

run_hook Bash "test -f b && (node $JIRA create --desc \"\$(cat b)\")"
[ "$RC" -eq 0 ] && pass "grouped write after && left alone" || fail "&&-grouped write bounced (rc=$RC)"

run_hook Bash "{ case x in y) echo skipped; node $JIRA create --desc \"\$(cat b)\" ;; esac; }"
[ "$RC" -eq 0 ] && pass "grouped 'case' branch left alone" || fail "grouped case branch bounced (rc=$RC)"

run_hook Bash "{ function f { node $JIRA create --desc \"\$(cat b)\"; }; }"
[ "$RC" -eq 0 ] && pass "grouped 'function' definition left alone" || fail "grouped function definition bounced (rc=$RC)"

run_hook Bash "{ node $JIRA create --desc \"\$(cat b)\"; }"
[ "$RC" -eq 2 ] && pass "write inside a brace group bounced" || fail "brace-group write missed (rc=$RC)"

run_hook Bash "! node $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "write behind '!' bounced" || fail "'!'-prefixed write missed (rc=$RC)"

run_hook Bash "command node $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "write behind 'command' bounced" || fail "command-wrapped write missed (rc=$RC)"

run_hook Bash "env JIRA_PROJECT_KEY=HIMMEL node $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "write behind 'env K=V' bounced" || fail "env-wrapped write missed (rc=$RC)"

for w in command nohup exec; do
  run_hook Bash "$w JIRA_PROJECT_KEY=HIMMEL node $JIRA create --desc \"\$(cat b)\""
  [ "$RC" -eq 0 ] || fail "'$w VAR=v node …' bounced though node never runs (rc=$RC)"
done
pass "assignment after command/nohup/exec is not an env prefix"

run_hook Bash "nohup node $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "write behind bare 'nohup' bounced" || fail "nohup-wrapped write missed (rc=$RC)"

run_hook Bash "foo-bar=1 node $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 0 ] && pass "invalid assignment prefix is not skipped" || fail "foo-bar=1 prefix bounced (rc=$RC)"

run_hook Bash "JIRA_PROJECT_KEY=HIMMEL node $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "valid assignment prefix still resolves to node" || fail "valid assignment prefix missed (rc=$RC)"

run_hook Bash "args=(a \$(node $JIRA create --title x) b) ; echo \${args[0]}"
[ "$RC" -eq 2 ] && pass "write in a substitution inside an array bounced" || fail "array-substitution write missed (rc=$RC)"

esc_cmd=$(printf 'cat > /tmp/doc.md <<END\\ MARK\nnode %s create --title x\nEND MARK\n' "$JIRA")
run_hook Bash "$esc_cmd"
[ "$RC" -eq 0 ] && pass "escaped-space delimiter body is inert" || fail "escaped-space delimiter bounced (rc=$RC)"

empty_delim=$(printf "cat > /tmp/doc.md <<''\nnode %s create --type Task --title x\n\necho done\n" "$JIRA")
run_hook Bash "$empty_delim"
[ "$RC" -eq 0 ] && pass "empty quoted delimiter body is inert" || fail "<<'' body scanned as code (rc=$RC)"

run_hook Bash "false && printf x | node $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 0 ] && pass "conditional pipeline left alone" || fail "conditional pipeline bounced (rc=$RC)"

run_hook Bash "printf x | node $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "unconditional pipeline write bounced" || fail "unconditional pipeline missed (rc=$RC)"

esc2=$(printf 'cat > /tmp/doc.md <<END\\;X\nnode %s create --title x\nEND;X\n' "$JIRA")
run_hook Bash "$esc2"
[ "$RC" -eq 0 ] && pass "escaped-terminator delimiter body is inert" || fail "<<END\\;X body scanned as code (rc=$RC)"

run_hook Bash "node --require /tmp/hook.js $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "write behind 'node --require v' bounced" || fail "--require value read as script (rc=$RC)"

OTHER="/c/Users/x/other-repo/scripts/jira/dist/index.js"
run_hook Bash "node $OTHER create --title x --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "other-checkout CLI still bounced" || fail "other-checkout CLI missed (rc=$RC)"
grep -qF "node $OTHER create" "$ERR" && pass "retry names the invoked CLI, not ours" || fail "retry redirected to a different checkout's CLI"

INJ='/tmp/$(id)/scripts/jira/dist/index.js'
run_hook Bash "node $INJ create --title x --desc \"\$(cat b)\""
[ "$RC" -eq 0 ] && pass "shell-active CLI path fails open (no injected guidance)" || fail "shell-active CLI path bounced (rc=$RC)"
GLOBP='/tmp/x*/scripts/jira/dist/index.js'
run_hook Bash "node $GLOBP create --title x --desc \"\$(cat b)\""
[ "$RC" -eq 0 ] && pass "glob-metachar CLI path fails open" || fail "glob CLI path bounced (rc=$RC)"

mw=$(printf "cat > /tmp/doc.md <<'END MARK'\nnode %s create --title x\nEND\nEND MARK\n" "$JIRA")
run_hook Bash "$mw"
[ "$RC" -eq 0 ] && pass "quoted multi-word delimiter body is inert" || fail "<<'END MARK' body scanned as code (rc=$RC)"

run_hook Bash "sudo apt install q ; x=\$((node $JIRA create))"
[ "$RC" -eq 0 ] && pass "CLI text inside \$((…)) not treated as a write" || fail "arithmetic expansion bounced (rc=$RC)"

run_hook Bash "sudo apt install q ; ((node $JIRA create))"
[ "$RC" -eq 0 ] && pass "CLI text inside ((…)) not treated as a write" || fail "arithmetic command bounced (rc=$RC)"

run_hook Bash "x=\$((1+2)) ; node $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "write after arithmetic still bounced" || fail "arithmetic masked a real write (rc=$RC)"

run_hook Bash "key=\"\$( (node $JIRA create --title x) )\""
[ "$RC" -eq 2 ] && pass "\$( (…) ) subshell write still bounced" || fail "subshell write missed (rc=$RC)"

run_hook Bash "sudo apt install q ; x=\"\$((node $JIRA create))\""
[ "$RC" -eq 0 ] && pass "arithmetic inside double quotes not treated as a write" || fail "quoted arithmetic bounced (rc=$RC)"

run_hook Bash "cat <<EOF
\$((node $JIRA create))
EOF"
[ "$RC" -eq 0 ] && pass "arithmetic inside a heredoc body not treated as a write" || fail "heredoc arithmetic bounced (rc=$RC)"

run_hook Bash "x=\"\$(node $JIRA create --title y)\""
[ "$RC" -eq 2 ] && pass "substitution inside double quotes still bounced" || fail "quoted substitution write missed (rc=$RC)"

run_hook Bash "x=\$(( \$(node $JIRA create --title y) + 1 ))"
[ "$RC" -eq 2 ] && pass "write in a substitution inside arithmetic bounced" || fail "arithmetic-substitution write missed (rc=$RC)"

run_hook Bash "node $JIRA create --title 'Fix parse()' --desc \"\$(cat body)\""
[ "$RC" -eq 2 ] && pass "'()' in a quoted title does not disarm the guard" || fail "quoted '()' disabled the guard (rc=$RC)"

run_hook Bash "echo \"\$(node $JIRA create --title y)\""
[ "$RC" -eq 2 ] && pass "write inside \$(…) as an ARGUMENT bounced" || fail "substitution-argument write missed (rc=$RC)"

run_hook Bash "echo \"\`node $JIRA create --title y\`\""
[ "$RC" -eq 2 ] && pass "write inside backticks as an argument bounced" || fail "backtick-argument write missed (rc=$RC)"

run_hook Bash "FOO=\$(date) node $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "write after an assignment-value substitution bounced" || fail "FOO=\$(…) node … create missed (rc=$RC)"

run_hook Bash "read k < <(node $JIRA create --title x)"
[ "$RC" -eq 2 ] && pass "write inside <(…) process substitution bounced" || fail "process-substitution write missed (rc=$RC)"

run_hook Bash "echo \"\$(date)\" node $JIRA create --title x"
[ "$RC" -eq 0 ] && pass "outer args after a substitution stay arguments" || fail "outer args read as a command (rc=$RC)"

ansi=$(printf "cat > /tmp/doc.md <<\$'EOF'\nnode %s create --title x\nEOF\n" "$JIRA")
run_hook Bash "$ansi"
[ "$RC" -eq 0 ] && pass "ANSI-C quoted delimiter fails open" || fail "<<\$'EOF' bounced (rc=$RC)"

run_hook Bash "sudo apt install q ; echo \${x:-a; node $JIRA create --title y}"
[ "$RC" -eq 0 ] && pass "\${…} expansion text not treated as a write" || fail "parameter expansion bounced (rc=$RC)"

run_hook Bash "printf x &>/tmp/log node $JIRA create --desc-file /tmp/b.md"
[ "$RC" -eq 0 ] && pass "&> redirect target not treated as a command" || fail "&> redirect bounced (rc=$RC)"

run_hook Bash "printf x &>>/tmp/log node $JIRA create --desc-file /tmp/b.md"
[ "$RC" -eq 0 ] && pass "&>> redirect target not treated as a command" || fail "&>> redirect bounced (rc=$RC)"

run_hook Bash "node $JIRA create --desc \"\$(cat b)\" 2>&1"
[ "$RC" -eq 2 ] && pass "write with 2>&1 still bounced" || fail "fd-dup masked a real write (rc=$RC)"

for pre in "2>/tmp/x" "1>/tmp/x" ">/tmp/x" "2>&1"; do
  run_hook Bash "$pre node $JIRA create --type Task --title t --desc \"\$(cat /tmp/a.md)\""
  [ "$RC" -eq 2 ] || fail "leading redirect '$pre' let a real write slip past (rc=$RC)"
done
pass "leading fd-descriptor redirect does not mask a real interpolated write"
run_hook Bash "2 node $JIRA create --title t --desc-file /tmp/b.md"
[ "$RC" -eq 0 ] && pass "bare integer command (no redirect) left alone" || fail "bare '2' misread as fd redirect (rc=$RC)"

run_hook Bash "printf x >|/tmp/log node $JIRA create --desc-file /tmp/b.md"
[ "$RC" -eq 0 ] && pass ">| redirect target not treated as a command" || fail ">| redirect bounced (rc=$RC)"
run_hook Bash "printf x <&3 node $JIRA create --desc-file /tmp/b.md"
[ "$RC" -eq 0 ] && pass "<& redirect target not treated as a command" || fail "<& redirect bounced (rc=$RC)"
run_hook Bash "node $JIRA create --desc \"\$(cat b)\" >|/tmp/log"
[ "$RC" -eq 2 ] && pass "write with >| redirect still bounced" || fail ">| masked a real write (rc=$RC)"

run_hook Bash "node $JIRA create --project CUSTOMER --desc \"\$(cat body)\""
[ "$RC" -eq 2 ] && pass "create with --project override bounced" || fail "--project create missed (rc=$RC)"
grep -q "do not pass --project" "$ERR" && fail "guidance tells the retry to drop --project"
grep -q "keep everything else you already had" "$ERR" && pass "guidance preserves targeting options" || fail "guidance omits keep-your-arguments"

run_hook Bash "JIRA_PROJECT_KEY=OTHER node $JIRA create --desc \"\$(cat body)\""
[ "$RC" -eq 2 ] && pass "env-prefixed create bounced" || fail "env-prefixed create missed (rc=$RC)"
grep -q "JIRA_PROJECT_KEY" "$ERR" && pass "guidance preserves a VAR=value prefix" || fail "guidance drops the env prefix"

run_hook Bash "JIRA_PROJECT_KEY=HIMMEL node $JIRA comment ACME-1 --comment-file f.md"
[ "$RC" -eq 0 ] && pass "JIRA_PROJECT_KEY-prefixed literal comment allowed" || fail "JIRA_PROJECT_KEY-prefixed literal comment bounced (rc=$RC)"
run_hook Bash "JIRA_PROJECT_KEY=HIMMEL node $JIRA create --type Task --title x --desc-file f.md"
[ "$RC" -eq 0 ] && pass "JIRA_PROJECT_KEY-prefixed literal create allowed" || fail "JIRA_PROJECT_KEY-prefixed literal create bounced (rc=$RC)"
shape_has() {
    local reason
    reason=$(tr '\n' ' ' < "$ERR" | sed -n 's/.*of its shape: \(.*\)That makes the permission.*/\1/p')
    case "$reason" in *"$1"*) return 0 ;; esac
    return 1
}
run_hook Bash "cat > b.md <<'EOF'
x
EOF
node $JIRA comment ACME-1 --comment-file b.md"
shape_has "a heredoc" && pass "deny names the heredoc" || fail "deny omits the heredoc"
run_hook Bash "FOO=1 node $JIRA comment ACME-1 --comment-file f.md"
[ "$RC" -eq 2 ] && pass "other env prefix on a literal write bounced" || fail "FOO= prefixed write not bounced (rc=$RC)"
shape_has "FOO=" && pass "deny names the refused FOO= prefix" || fail "deny does not name the FOO= prefix"
grep -q "any VAR=value prefix" "$ERR" && fail "deny still says to keep any VAR=value prefix"
shape_has "command substitution" && fail "deny blames command substitution on a prefix-only command"
shape_has "heredoc" && fail "deny blames a heredoc on a prefix-only command"
run_hook Bash "JIRA_PROJECT_KEY=\$K node $JIRA create --type Task --title x --desc-file f.md"
[ "$RC" -eq 2 ] && pass "non-literal JIRA_PROJECT_KEY prefix bounced" || fail "non-literal JIRA_PROJECT_KEY prefix not bounced (rc=$RC)"
shape_has "JIRA_PROJECT_KEY=" && pass "deny names the non-literal key prefix" || fail "deny does not name the non-literal key prefix"
case "$(tr '\n' ' ' < "$ERR")" in
    *"is NOT dropped: rewrite it as the literal"*) pass "retry keeps the project key as a literal" ;;
    *) fail "retry step would drop a non-literal project key" ;;
esac
run_hook Bash "node $JIRA comment ACME-1 --body \"\$(cat c.md)\""
shape_has "command substitution" && pass "deny names command substitution" || fail "deny omits command substitution"
shape_has "heredoc" && fail "deny blames a heredoc on a substitution-only command"
shape_has "chained" && fail "deny blames a chain on a substitution-only command"
run_hook Bash "node $JIRA comment ACME-1 --comment-file c.md
rm -f c.md"
shape_has "chained" && pass "deny names a newline chain" || fail "deny omits a newline chain"
run_hook Bash "node $JIRA comment ACME-1 --comment-file c.md; rm -f c.md"
[ "$RC" -eq 2 ] && pass "chained literal write bounced" || fail "chained write not bounced (rc=$RC)"
shape_has "chained" && pass "deny names the chain" || fail "deny omits the chain"
shape_has "command substitution" && fail "deny blames command substitution on a chain-only command"
run_hook Bash "LANG=C node $JIRA comment ACME-1 --body 'a \$(b)'; rm -f c.md"
[ "$RC" -eq 2 ] && pass "chained write with a quoted \$( bounced" || fail "chained write with a quoted \$( not bounced (rc=$RC)"
shape_has "command substitution" && fail "deny blames command substitution on a single-quoted \$(" || pass "single-quoted \$( not named as substitution"
shape_has "LANG=" && fail "deny names the approvable LANG= prefix" || pass "deny does not name LANG="
run_hook Bash "cat > b.md <<'EOF'
a \$(b)
EOF
node $JIRA comment ACME-1 --comment-file b.md"
shape_has "command substitution" && fail "deny blames command substitution on a quoted heredoc body" || pass "quoted heredoc body \$( not named as substitution"
run_hook Bash "cat > b.md <<EOF
a \$(b)
EOF
node $JIRA comment ACME-1 --comment-file b.md"
shape_has "command substitution" && pass "unquoted heredoc body \$( named as substitution" || fail "deny omits substitution in an unquoted heredoc body"

for mode in --check --version --help; do
  run_hook Bash "node $mode $JIRA create --desc \"\$(cat b)\""
  [ "$RC" -eq 0 ] || fail "'node $mode <cli> create' bounced though node runs nothing (rc=$RC)"
done
pass "node --check/--version/--help are not writes"

run_hook Bash "node bogus/scripts/jira/dist/index.js create --desc \"\$(cat body)\""
[ "$RC" -eq 0 ] && pass "non-canonical relative CLI path fails open" || fail "typo'd relative path bounced (rc=$RC)"

run_hook Bash "node scripts/jira/dist/index.js create --desc \"\$(cat body)\""
[ "$RC" -eq 2 ] && pass "canonical relative CLI path bounced" || fail "canonical relative path missed (rc=$RC)"
grep -qE "^    node (/|[A-Za-z]:|<primary-checkout>)" "$ERR" && pass "relative path resolved to an absolute retry" || fail "relative retry not resolved"

run_hook Bash "node $JIRA get ACME-1 | head -5"
[ "$RC" -eq 0 ] && pass "compound jira read allowed" || fail "jira read bounced (rc=$RC)"

run_hook Bash "node $JIRA list --jql \"project = HIMMEL\" > /tmp/out.txt"
[ "$RC" -eq 0 ] && pass "redirected jira read allowed" || fail "jira read with redirect bounced (rc=$RC)"

run_hook Bash "grep -rn 'jira/dist/index.js create' scripts/ && echo done"
[ "$RC" -eq 0 ] && pass "write verb inside a grep pattern allowed" || fail "quoted verb false-positive (rc=$RC)"

run_hook Bash "node $JIRA get ACME-1 && echo create"
[ "$RC" -eq 0 ] && pass "write verb as a later unrelated arg allowed" || fail "non-verb 'create' bounced (rc=$RC)"

run_hook Bash "sudo apt install q ; cp $JIRA create"
[ "$RC" -eq 0 ] && pass "CLI path as a bare argument allowed" || fail "non-node command falsely bounced (rc=$RC)"

run_hook Bash "sudo apt install q ; node -e \"require('fs')\" $JIRA create"
[ "$RC" -eq 0 ] && pass "node -e with CLI path as later arg allowed" || fail "node -e false-positive (rc=$RC)"

run_hook Bash "node --eval='require(1)' $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 0 ] && pass "node --eval=<code> with CLI path as arg allowed" || fail "--eval= form false-positive (rc=$RC)"
run_hook Bash "node --print='1+1' $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 0 ] && pass "node --print=<code> with CLI path as arg allowed" || fail "--print= form false-positive (rc=$RC)"

run_hook Bash "node --run build $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 0 ] && pass "node --run <script> with CLI path as arg allowed" || fail "--run form false-positive (rc=$RC)"
run_hook Bash "node --run=build $JIRA create --desc \"\$(cat b)\""
[ "$RC" -eq 0 ] && pass "node --run=<script> with CLI path as arg allowed" || fail "--run= form false-positive (rc=$RC)"

run_hook Bash "node $JIRA --invalid create --title x --desc \"\$(cat b)\""
[ "$RC" -eq 0 ] && pass "pre-verb option fails open (uncertain invocation)" || fail "pre-verb option bounced (rc=$RC)"
run_hook Bash "node $JIRA create --title x --desc \"\$(cat b)\""
[ "$RC" -eq 2 ] && pass "no pre-verb option still bounces" || fail "plain create not bounced (rc=$RC)"

run_hook Bash "sudo apt install q ; echo node $JIRA create --title x"
[ "$RC" -eq 0 ] && pass "'node …' as echo ARGUMENTS allowed" || fail "non-command-position node bounced (rc=$RC)"

run_hook Bash "git status && node $JIRA transition ACME-1 Done"
[ "$RC" -eq 0 ] && pass "gateway-safe chain allowed" || fail "gateway-safe chain bounced (rc=$RC)"

run_hook Bash "sudo apt install q && node $JIRA transition ACME-1 Done"
[ "$RC" -eq 0 ] && pass "&&-gated write after an unvettable command left alone" || fail "&&-gated chain bounced (rc=$RC)"

run_hook Bash "sudo apt install q ; node $JIRA transition ACME-1 \"\$(cat /tmp/s)\""
[ "$RC" -eq 2 ] && pass "unconditional ;-chained write bounced" || fail "unconditional chain not bounced (rc=$RC)"

JIRA_COMPOUND_WRITE_OK=1 run_hook Bash "node $JIRA create --title \"a\" --desc \"\$(cat /tmp/a.md)\" ; echo done"
[ "$RC" -eq 0 ] && pass "JIRA_COMPOUND_WRITE_OK bypass" || fail "bypass ignored (rc=$RC)"

run_hook PowerShell "node $JIRA create --title a --desc \"\$(cat x)\" ; echo hi"
[ "$RC" -eq 0 ] && pass "PowerShell input ignored" || fail "PowerShell input bounced (rc=$RC)"

run_hook Bash "node $JIRA create --type Task --title \"x\" --desc \"\$(cat /tmp/a.md)\""
[ "$RC" -eq 2 ] && pass "single command with \$(…) bounced" || fail "command-substitution write not bounced (rc=$RC)"
[ "$(grep -c '^    node ' "$ERR")" -eq 1 ] && pass "bounce names exactly one retry shape" || fail "bounce names $(grep -c '^    node ' "$ERR") retry shapes (want 1)"

for verb in transition assign edit move watch unwatch link attach project-create sprint; do
  run_hook Bash "node $JIRA $verb ACME-1 --x \"\$(cat /tmp/a.md)\""
  grep -q "^    node .* $verb " "$ERR" || fail "retry example for '$verb' does not name that verb"
  grep -q "^    node .* create " "$ERR" && fail "retry example for '$verb' suggests 'create'"
done
pass "retry example names the detected verb, never substitutes create"

run_hook Bash "node $JIRA worklog add ACME-1 --x \"\$(cat /tmp/a.md)\""
grep -q "^    node .* worklog add " "$ERR" && pass "retry example names 'worklog add'" || fail "retry example drops 'worklog add'"
grep -q "^    node .* create " "$ERR" && fail "retry example for 'worklog add' suggests 'create'"

run_hook Bash "node $JIRA comment ACME-1 \"\$(cat /tmp/a.md)\""
grep -q -- "--comment-file" "$ERR" && pass "comment bounce names --comment-file" || fail "comment bounce lacks --comment-file"

for verb in create comment transition edit link assign move watch unwatch attach project-create sprint; do
  run_hook Bash "node $JIRA $verb ACME-1 --desc \"\$(cat /tmp/a.md)\""
  [ "$RC" -eq 2 ] || fail "write verb '$verb' not bounced (rc=$RC)"
done
pass "all write verbs bounced in a fall-through shape"

run_hook Bash "node $JIRA worklog add ACME-1 --time \"\$(cat /tmp/t)\""
[ "$RC" -eq 2 ] && pass "nested 'worklog add' bounced" || fail "worklog add not bounced (rc=$RC)"

for verb in get list transitions transition_typo projects attachments watchers boards sprints; do
  run_hook Bash "node $JIRA $verb ACME-1 --x \"\$(cat /tmp/a.md)\""
  [ "$RC" -eq 0 ] || fail "read verb '$verb' bounced (rc=$RC)"
done
run_hook Bash "node $JIRA worklog list ACME-1 --x \"\$(cat /tmp/a.md)\""
[ "$RC" -eq 0 ] && pass "read verbs (incl. 'worklog list') left alone" || fail "worklog list bounced (rc=$RC)"

FAKE_ROOT="$(mktemp -d)"
mkdir -p "$FAKE_ROOT/scripts/jira/dist"
: > "$FAKE_ROOT/scripts/jira/dist/index.js"
JIRA_CLI="$FAKE_ROOT/scripts/jira/dist/index.js" \
  run_hook Bash "node $JIRA create --title \"x\" --desc \"\$(cat /tmp/a.md)\""
[ "$RC" -eq 2 ] && pass "bounce still fires with a resolved CLI" || fail "resolved-CLI bounce missing (rc=$RC)"
grep -qF "node $FAKE_ROOT/scripts/jira/dist/index.js create" "$ERR" \
  && pass "retry shape names the resolved absolute CLI path" \
  || fail "retry shape does not name the resolved absolute path"
rm -rf "$FAKE_ROOT"

run_hook Bash "node $JIRA create --title \"x\" --desc \"\$(cat /tmp/a.md)\""
suggested=$(grep -o 'node [^ ]*jira/dist/index.js create' "$ERR" | head -1 | awk '{print $2}')
case "$suggested" in
  /*|[A-Za-z]:[/\\]*|'<primary-checkout>'*) pass "suggested CLI path is absolute (${suggested})" ;;
  *) fail "suggested CLI path is relative: '${suggested}'" ;;
esac

run_hook Bash "key=\"\$(node $JIRA create --type Task --title \"x\" --desc-file /tmp/b.md)\" ; echo \$key"
[ "$RC" -eq 2 ] && pass "write inside \$(…) in double quotes bounced" || fail "substitution-nested write missed (rc=$RC)"

run_hook Bash "key=\"\`node $JIRA create --type Task --title x --desc-file /tmp/b.md\`\" ; echo \$key"
[ "$RC" -eq 2 ] && pass "write inside backticks in double quotes bounced" || fail "backtick-nested write missed (rc=$RC)"

run_hook Bash "hits=\"\$(grep -rn 'jira/dist/index.js create' scripts/)\" ; echo \$hits"
[ "$RC" -eq 0 ] && pass "quoted data inside a substitution allowed" || fail "data-in-substitution false-positive (rc=$RC)"

run_hook Bash "node \"/c/Users/John Smith/himmel/scripts/jira/dist/index.js\" create --desc \"\$(cat /tmp/a.md)\" ; echo x"  # leak-allow: home-path test fixture
[ "$RC" -eq 0 ] && pass "quoted CLI path stays silent (documented gap)" || fail "quoted CLI path bounced with unactionable guidance (rc=$RC)"

loop_text() { tr '\n' ' ' < "$ERR"; }
run_hook Bash "J=$JIRA; for k in 4801 4802; do node \$J fix-version HIMMEL-\$k --add v1.0.2c; done"
[ "$RC" -eq 2 ] && pass "incident loop over \$J fix-version bounced" || fail "incident loop shape not bounced (rc=$RC)"
case "$(loop_text)" in *"a loop"*) pass "deny names the loop" ;; *) fail "deny does not name the loop" ;; esac
case "$(loop_text)" in *"N writes = N literal commands"*) pass "deny gives the N-literal recipe" ;; *) fail "deny lacks the N-literal recipe" ;; esac
case "$(loop_text)" in *"in its body and around it"*) pass "loop recipe covers enclosing conditions" ;; *) fail "loop recipe ignores enclosing conditions" ;; esac
case "$(loop_text)" in *"in the original order"*) pass "loop recipe keeps the write order" ;; *) fail "loop recipe does not keep the write order" ;; esac
grep -q "^    node $JIRA fix-version " "$ERR" && pass "retry names the resolved CLI path and the verb" || fail "retry does not name '$JIRA fix-version'"
grep -q '^    node \$J' "$ERR"; [ "$?" -eq 1 ] && pass "retry example drops the \$J variable" || fail "retry example still uses the \$J variable (or grep errored)"
case "$(loop_text)" in *"classifier denial of a loop"*) pass "deny says a classifier loop denial is a shape denial" ;; *) fail "deny omits the classifier-loop line" ;; esac

run_hook Bash "for k in ACME-1 ACME-2; do node $JIRA transition \$k Done; done"
[ "$RC" -eq 0 ] && pass "gateway-approved literal-path loop left alone" || fail "approved literal loop bounced (rc=$RC)"
run_hook Bash "for k in ACME-1 ACME-2; do node $JIRA comment \$k --body \"\$(cat \$k.md)\"; done"
[ "$RC" -eq 2 ] && pass "for loop with a substituted body bounced" || fail "for loop with \$(…) body not bounced (rc=$RC)"
run_hook Bash "for k in 1 2; do echo \$k; done; node $JIRA create --project HIMMEL --summary \"\$(cat s.md)\""
[ "$RC" -eq 0 ] && pass "write after a finished loop left to the flat scanner (base behaviour)" || fail "write after done bounced as a loop write (rc=$RC)"
run_hook Bash "if false; then for k in 1; do echo \$k; done; node $JIRA create --project HIMMEL --summary \"\$(cat s.md)\"; fi"
[ "$RC" -eq 0 ] && pass "conditional write after a finished loop left to the flat scanner" || fail "conditional write after done bounced as a loop (rc=$RC)"
run_hook Bash "for a in 1; do for b in 2; do echo; done; node $JIRA comment HIMMEL-\$a --body \"\$(cat b.md)\"; done"
[ "$RC" -eq 2 ] && pass "write after an inner done is still in the outer loop" || fail "write in the outer loop after an inner done not bounced (rc=$RC)"

run_hook Bash "J=$JIRA; while read k; do node \$J comment \$k --comment-file c.md; done < keys.txt"
[ "$RC" -eq 2 ] && pass "while-read loop over \$J bounced" || fail "while loop not bounced (rc=$RC)"

run_hook Bash "until false; do node $JIRA create --title x --desc-file b.md; break; done"
[ "$RC" -eq 2 ] && pass "until loop bounced" || fail "until loop not bounced (rc=$RC)"

run_hook Bash "for k in 1 2; do if test -f \$k; then node $JIRA comment HIMMEL-\$k --body \"\$(cat \$k)\"; fi; done"
[ "$RC" -eq 2 ] && pass "loop with a conditional body bounced" || fail "conditional loop body not bounced (rc=$RC)"
case "$(loop_text)" in *"evaluate"*"condition"*) pass "loop recipe keeps the condition" ;; *) fail "loop recipe would drop the condition" ;; esac

run_hook Bash "J=$JIRA; node \${J} transition ACME-1 Done"
[ "$RC" -eq 2 ] && pass "\${J} binary bounced" || fail "\${J} binary not bounced (rc=$RC)"
case "$(loop_text)" in *"variable CLI path"*) pass "deny names the variable CLI path" ;; *) fail "deny does not name the variable CLI path" ;; esac
grep -q "^    node $JIRA transition " "$ERR" && pass "\${J} retry writes the path out" || fail "\${J} retry does not write the path out"

run_hook Bash "export J=\"$JIRA\"; node \"\$J\" create --title x --desc-file b.md"
[ "$RC" -eq 2 ] && pass "quoted \"\$J\" binary bounced" || fail "quoted \"\$J\" binary not bounced (rc=$RC)"

run_hook Bash "printf 'ACME-1\nACME-2\n' | xargs -I{} node $JIRA fix-version {} --add v1"
[ "$RC" -eq 2 ] && pass "xargs -I write bounced" || fail "xargs -I write not bounced (rc=$RC)"
case "$(loop_text)" in *"xargs"*) pass "deny names xargs" ;; *) fail "deny does not name xargs" ;; esac

run_hook Bash "cat keys | xargs -n 1 -P 4 node $JIRA transition Done"
[ "$RC" -eq 2 ] && pass "xargs -n/-P write bounced" || fail "xargs -n write not bounced (rc=$RC)"

run_hook Bash "for k in 1 2; do node $JIRA get HIMMEL-\$k; done"
[ "$RC" -eq 0 ] && pass "read-only loop left alone" || fail "read-only loop bounced (rc=$RC)"

run_hook Bash "X=/tmp/other/dist/index.js; for k in 1 2; do node \$X create --title \$k; done"
[ "$RC" -eq 0 ] && pass "loop over a non-jira variable binary left alone" || fail "non-jira variable binary bounced (rc=$RC)"

run_hook Bash "for k in 1 2; do node \$J fix-version HIMMEL-\$k --add v1; done"
[ "$RC" -eq 0 ] && pass "unresolvable \$J left alone" || fail "unresolvable \$J bounced (rc=$RC)"

run_hook Bash "cat keys | xargs -n1 node $JIRA get"
[ "$RC" -eq 0 ] && pass "xargs over a read verb left alone" || fail "xargs read bounced (rc=$RC)"

run_hook Bash "echo 'for k in a b; do node $JIRA create --title x; done' > notes.md"
[ "$RC" -eq 0 ] && pass "loop text inside quotes left alone" || fail "quoted loop text bounced (rc=$RC)"

run_hook Bash "deploy() { for k in 1 2; do node $JIRA create --title \$k; done; }"
[ "$RC" -eq 0 ] && pass "loop inside a function definition left alone" || fail "function-defined loop bounced (rc=$RC)"

run_hook Bash "echo \"J=/other/scripts/jira/dist/index.js\"; node \$J comment ACME-1 --comment-file c.md"
[ "$RC" -eq 0 ] && pass "quoted J= data does not bind \$J" || fail "quoted J= data bound \$J (rc=$RC)"
run_hook Bash "echo J=/other/scripts/jira/dist/index.js; node \$J comment ACME-1 --comment-file c.md"
[ "$RC" -eq 0 ] && pass "J= as an echo argument does not bind \$J" || fail "echo-argument J= bound \$J (rc=$RC)"
run_hook Bash "echo 'x; J=/other/scripts/jira/dist/index.js'; node \$J comment ACME-1 --comment-file c.md"
[ "$RC" -eq 0 ] && pass "J= after a quoted separator does not bind \$J" || fail "quoted-separator J= bound \$J (rc=$RC)"
run_hook Bash "J=/other/scripts/jira/dist/index.js node \$J comment ACME-1 --comment-file c.md"
[ "$RC" -eq 0 ] && pass "prefix J= on the same command does not bind \$J" || fail "prefix J= bound \$J (rc=$RC)"
run_hook Bash "J=/other/scripts/jira/dist/index.js K=1; node \$J comment ACME-1 --comment-file c.md"
[ "$RC" -eq 2 ] && pass "statement J= followed by another assignment still binds" || fail "statement J= K=1 did not bind (rc=$RC)"
run_hook Bash "J=/other/scripts/jira/dist/index.js; unset J; node \$J comment ACME-1 --comment-file c.md"
[ "$RC" -eq 0 ] && pass "an unset J leaves \$J unbound" || fail "unset J still bound \$J (rc=$RC)"

run_hook Bash "node $JIRA fix-version ACME-4801 --add v1.0.2c"
[ "$RC" -eq 0 ] && pass "literal fix-version allowed" || fail "literal fix-version bounced (rc=$RC)"

for verb in fix-version affects-version rank unlink resolution version-create version-edit version-release version-archive version-move; do
  run_hook Bash "node $JIRA $verb ACME-1 --x \"\$(cat /tmp/a.md)\""
  [ "$RC" -eq 2 ] || fail "write verb '$verb' not bounced (rc=$RC)"
  grep -q "^    node .* $verb " "$ERR" || fail "retry example for '$verb' does not name that verb"
done
pass "fix-version / affects-version / rank / unlink / resolution / version-* bounced"
for sub in set sync-sprints; do
  run_hook Bash "node $JIRA roadmap $sub ACME-1 --x \"\$(cat /tmp/a.md)\""
  [ "$RC" -eq 2 ] || fail "'roadmap $sub' not bounced (rc=$RC)"
  grep -q "^    node .* roadmap $sub" "$ERR" || fail "retry example for 'roadmap $sub' drops the subcommand"
done
pass "roadmap set / sync-sprints bounced with the full verb"
for sub in get export; do
  run_hook Bash "node $JIRA roadmap $sub --x \"\$(cat /tmp/a.md)\""
  [ "$RC" -eq 0 ] || fail "read 'roadmap $sub' bounced (rc=$RC)"
done
pass "roadmap get / export left alone"
run_hook Bash "node $JIRA edit-batch --file edits.json --x \"\$(cat /tmp/a.md)\""
[ "$RC" -eq 2 ] || fail "write verb 'edit-batch' not bounced (rc=$RC)"
grep -q "^    node .* edit-batch " "$ERR" || fail "retry example for 'edit-batch' does not name that verb"
pass "edit-batch bounced with the verb in the retry example"
for flags in "" "--dry-run"; do
  run_hook Bash "node $JIRA sector setup $flags --x \"\$(cat /tmp/a.md)\""
  [ "$RC" -eq 2 ] || fail "'sector setup $flags' not bounced (rc=$RC)"
  grep -q "^    node .* sector setup" "$ERR" || fail "retry example for 'sector setup $flags' drops the subcommand"
done
pass "sector setup bounced with the full verb, --dry-run included"
run_hook Bash "node $JIRA sector --help --x \"\$(cat /tmp/a.md)\""
[ "$RC" -eq 0 ] && pass "sector without setup left alone" || fail "sector --help bounced (rc=$RC)"

for pv in JIRA_BASE_URL=https://other.example JIRA_SEVERITY_FIELD=customfield_1; do
  run_hook Bash "$pv node $JIRA create --title x --desc-file f.md"
  [ "$RC" -eq 2 ] || fail "'${pv%%=*}' prefixed write not bounced (rc=$RC)"
  case "$(loop_text)" in
      *"${pv%%=*}"*"do NOT drop it"*"stop and ask"*) ;;
      *) fail "deny for '${pv%%=*}' does not say stop-and-ask" ;;
  esac
done
pass "JIRA_BASE_URL / JIRA_SEVERITY_FIELD prefix: stop and ask, never drop"
run_hook Bash "JIRA_BOARD_ID=7 node $JIRA sprint ACME-1 --sprint 3"
[ "$RC" -eq 2 ] && pass "JIRA_BOARD_ID prefixed write bounced" || fail "JIRA_BOARD_ID prefix not bounced (rc=$RC)"
case "$(loop_text)" in *"--board"*) pass "JIRA_BOARD_ID recipe names --board" ;; *) fail "JIRA_BOARD_ID recipe lacks --board" ;; esac
run_hook Bash "FOO=1 node $JIRA comment ACME-1 --comment-file f.md"
case "$(loop_text)" in *"do NOT drop it"*) fail "FOO= prefix wrongly told to stop and ask" ;; *) pass "non-JIRA prefix keeps the drop recipe" ;; esac

HELP_TAIL="| sed -n 40,90p; node $JIRA versions | grep -v true | head"
help_case() {
  run_hook Bash "$2"
  case "$1" in
    ok) [ "$RC" -eq 0 ] && pass "help form is not a write: $2" || fail "help form bounced: $2 (rc=$RC)" ;;
    bounce) [ "$RC" -eq 2 ] && pass "still a write: $2" || fail "write not bounced: $2 (rc=$RC)" ;;
  esac
}
help_case ok "node $JIRA create --help 2>&1 $HELP_TAIL"
help_case ok "node $JIRA create -h 2>&1 $HELP_TAIL"
help_case ok "node $JIRA create --help 2>/dev/null $HELP_TAIL"
help_case ok "node $JIRA create --help >/dev/null 2>&1 $HELP_TAIL"
help_case ok "node $JIRA issue list --help 2>&1 $HELP_TAIL"
help_case ok "node $JIRA worklog add --help 2>&1 $HELP_TAIL"
help_case ok "node $JIRA create --help && node $JIRA versions"
help_case ok "node $JIRA create --help 2>&1 | sed -n 40,90p; node $JIRA versions | grep -v true | head"
help_case bounce "node $JIRA create --summary --help 2>&1 $HELP_TAIL"
help_case bounce "node $JIRA create --help > f $HELP_TAIL"
help_case bounce "node $JIRA create --help >> f $HELP_TAIL"
help_case bounce "node $JIRA create --help < f $HELP_TAIL"
help_case bounce "node $JIRA create --help 2>&1 --type Task --summary x $HELP_TAIL"
help_case bounce "node $JIRA create --type Task --summary x 2>&1 $HELP_TAIL"
help_case bounce "node $JIRA create --help foo 2>&1 $HELP_TAIL"
help_case bounce "node $JIRA create sub other --help 2>&1 $HELP_TAIL"
help_case bounce "node $JIRA create --help 2>&1 | node $JIRA create --type Task --summary x $HELP_TAIL"
help_case bounce "node scripts/jira/dist/index.js create --type Task --summary x && node scripts/jira/dist/index.js versions | head; echo \"\$(date)\""
help_case bounce "node $JIRA edit 'ACME-1' '--title' --help 2>&1 $HELP_TAIL"
help_case bounce "node $JIRA edit \"ACME-1\" \"--title\" --help 2>&1 $HELP_TAIL"
help_case bounce "node $JIRA comment 'ACME-1' '--' --help 2>&1 $HELP_TAIL"
help_case bounce "node $JIRA comment \"ACME-1\" \"--\" --help 2>&1 $HELP_TAIL"
help_case bounce "K=ACME-1 F=--title; node $JIRA edit \$K \$F --help 2>&1 $HELP_TAIL"
help_case bounce "K=ACME-1; node $JIRA edit \${K} --help 2>&1 $HELP_TAIL"
help_case bounce "node $JIRA edit ACME-1 -- --help 2>&1 $HELP_TAIL"
help_case bounce "node $JIRA edit 'ACME-1' '--title' --help>/dev/null $HELP_TAIL"
help_case bounce "node $JIRA edit 'ACME-1' '--title' -h>/dev/null $HELP_TAIL"
help_case bounce "node $JIRA edit 'ACME-1' '--title' --help>&2 $HELP_TAIL"
HELP_LEAD="node $JIRA create --help 2>&1 | head; node $JIRA edit 'ACME-1'"
help_case bounce "$HELP_LEAD '--description' 'a; b' '--title' --help 2>&1 $HELP_TAIL"
help_case bounce "$HELP_LEAD '--description' 'x; node $JIRA -h' '--title' --help 2>&1 $HELP_TAIL"
help_case bounce "$HELP_LEAD '--description' 'a | b' '--title' --help 2>&1 $HELP_TAIL"
help_case bounce "$HELP_LEAD '--description' 'a"$'\n'"b' '--title' --help 2>&1 $HELP_TAIL"
help_case bounce "$HELP_LEAD \"--description\" \"a && b\" \"--title\" --help 2>&1 $HELP_TAIL"
help_case bounce "node $JIRA create --help 2>&1 | sed -n 40,90p; node $JIRA versions | grep -v 'true' | head"
help_case ok "node $JIRA create --help>/dev/null $HELP_TAIL"
help_case ok "node $JIRA comment --help 2>&1 $HELP_TAIL"

BASH_ABS="$(command -v bash)"
EMPTY_PATH_DIR="$(mktemp -d)" || exit 1
printf '{"tool_name":"Bash","tool_input":{"command":"node %s create --desc \\"$(cat a)\\" ; echo x"}}' "$JIRA" \
  | PATH="$EMPTY_PATH_DIR" "$BASH_ABS" "$HOOK" >/dev/null 2>&1
deps_rc=$?
[ "$deps_rc" -eq 0 ] && pass "no deps at all -> fail open" || fail "missing deps bricked the write (rc=$deps_rc)"

JQ_SHADOW="$(mktemp -d)"
printf '#!/usr/bin/env bash\nexit 127\n' > "$JQ_SHADOW/jq"
chmod +x "$JQ_SHADOW/jq" 2>/dev/null
printf '{"tool_name":"Bash","tool_input":{"command":"node %s create --desc \\"$(cat a)\\" ; echo x"}}' "$JIRA" \
  | PATH="$JQ_SHADOW:$PATH" "$BASH_ABS" "$HOOK" >/dev/null 2>&1
jq_rc=$?
[ "$jq_rc" -eq 0 ] && pass "broken jq -> fail open" || fail "broken jq bricked the write (rc=$jq_rc)"
rm -rf "$JQ_SHADOW"
rmdir "$EMPTY_PATH_DIR" 2>/dev/null || rm -rf "$EMPTY_PATH_DIR"

ESC_DIR="$SCRIPT_DIR/fixtures/jira-compound-write-escape"
esc_n=0
for esc_f in "$ESC_DIR"/deny-*.cmd "$ESC_DIR"/allow-*.cmd; do
  [ -f "$esc_f" ] || continue
  esc_n=$((esc_n + 1))
  esc_cmd="$(cat "$esc_f")"
  run_hook Bash "$esc_cmd"
  case "$(basename "$esc_f")" in
    deny-*)  [ "$RC" -eq 2 ] && pass "escape shape bounced: $(basename "$esc_f")" || fail "escape shape allowed: $(basename "$esc_f") (rc=$RC)" ;;
    allow-*) [ "$RC" -eq 0 ] && pass "near-miss allowed: $(basename "$esc_f")" || fail "near-miss bounced: $(basename "$esc_f") (rc=$RC)" ;;
  esac
done
[ "$esc_n" -ge 20 ] && pass "escape-shape fixtures found ($esc_n)" || fail "escape-shape fixtures missing (found $esc_n)"

echo
if [ "$fails" -gt 0 ]; then echo "$fails failure(s)" >&2; exit 1; fi
echo "all tests passed"
