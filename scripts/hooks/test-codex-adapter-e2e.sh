#!/usr/bin/env bash
set -uo pipefail
unset HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC GH_REPO GH_HOST

HOOKS="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HOOKS/../.." && pwd)"
ADAPTER="$REPO/.codex/codex-hook-adapter.sh"
[ -f "$ADAPTER" ] || { echo "adapter not found: $ADAPTER" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

unset CODEX_EXTERNAL_WRITES_OK 2>/dev/null || true

TMP="$(mktemp -d "${TMPDIR:-/tmp}/codex-adapter-e2e.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home/.himmel" "$TMP/home/.t3/userdata" "$TMP/bin"
chmod 700 "$TMP/home/.himmel"
export HOME="$TMP/home" XDG_CONFIG_HOME="$TMP/home/.config" GIT_CONFIG_NOSYSTEM=1 HIMMEL_POLICY_FOLLOWS_HOME=1
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM GIT_DIR GIT_WORK_TREE 2>/dev/null || true
export T3CODE_HOME="$TMP/home/.t3"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '{"state":"%s","mergeStateStatus":"BLOCKED","reviewDecision":""}\n' "${GH_STUB_STATE:-OPEN}"
EOF
chmod +x "$TMP/bin/gh"

run() {
    local script="$1" json="$2"
    CLAUDE_PROJECT_DIR="$REPO" bash "$ADAPTER" "$script" <<EOF
$json
EOF
}

echo "== (a) secret-read through block-read-secrets.sh =="
out="$(run block-read-secrets.sh '{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"/x/.env"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "adapter exits 0 (decision is in the JSON)"; else bad "adapter exits 0 (got $rc)"; fi
case "$out" in
  *'"permissionDecision":"deny"'*) ok "secret read -> JSON deny";;
  *) bad "secret read -> JSON deny ($out)";;
esac
ln -s store "$TMP/.env" && ln -s .env "$TMP/start" || exit 1
case "$(run block-read-secrets.sh "$(jq -cn --arg p "$TMP/start" '{hook_event_name:"PreToolUse",tool_name:"Read",tool_input:{file_path:$p}}')")" in
  *'"permissionDecision":"deny"'*) ok "a link that passes a secret name -> JSON deny";;
  *) bad "a link that passes a secret name -> JSON deny";;
esac
case "$out" in
  *'"hookEventName":"PreToolUse"'*) ok "secret read -> hookEventName PreToolUse";;
  *) bad "secret read -> hookEventName PreToolUse ($out)";;
esac

echo "== (b) external-write through block-terminal-write-fence.sh =="
out="$(run block-terminal-write-fence.sh '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git push origin main"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "adapter exits 0 (decision is in the JSON)"; else bad "adapter exits 0 (got $rc)"; fi
case "$out" in
  *'"permissionDecision":"deny"'*) ok "git push -> JSON deny";;
  *) bad "git push -> JSON deny ($out)";;
esac
case "$out" in
  *"external-write"*) ok "git push -> reason names the external-write class";;
  *) bad "git push -> reason names the external-write class ($out)";;
esac

echo "== (b') benign command through block-terminal-write-fence.sh -> ALLOW =="
out="$(run block-terminal-write-fence.sh '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"git status"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "benign command -> adapter exits 0"; else bad "benign command -> adapter exits 0 (got $rc)"; fi
case "$out" in
  *permissionDecision*) bad "benign command -> must NOT emit a deny ($out)";;
  *) ok "benign command -> no permissionDecision (passthrough allow)";;
esac

echo "== (c) destructive command through block-destructive-commands.sh =="
out="$(run block-destructive-commands.sh '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"rm -rf /tmp/x"}}')"; rc=$?
if [ "$rc" -eq 0 ]; then ok "adapter exits 0 for destructive deny"; else bad "adapter exits 0 for destructive deny (got $rc)"; fi
case "$out" in
  *'"permissionDecision":"deny"'*) ok "rm -rf -> JSON deny";;
  *) bad "rm -rf -> JSON deny ($out)";;
esac
case "$out" in
  *"block-destructive-commands"*) ok "rm -rf -> reason names destructive guard";;
  *) bad "rm -rf -> reason names destructive guard ($out)";;
esac

echo "== (g) lane grants through the adapter =="
FIX="$(cd "$TMP" && pwd -P)/fix"; FIXWT="$FIX-wt"
mkdir -p "$FIX/scripts"
cp -R "$REPO/.codex" "$FIX/.codex"
cp -R "$REPO/scripts/hooks" "$REPO/scripts/guardrails" "$REPO/scripts/lib" "$REPO/scripts/harnesses" "$FIX/scripts/"
git init -q -b main "$FIX"
git -C "$FIX" add -A >/dev/null 2>&1
git -C "$FIX" -c user.name=t -c user.email=t@example.invalid commit -q --no-verify -m fixture
git -C "$FIX" remote add origin 'https://github.com/acme/fixture.git'
git -C "$FIX" worktree add -q -b feat/x "$FIXWT"
PR_FIXTURE_GIT=$(command -v git) || exit 1
export PR_FIXTURE_GIT
export PR_FIXTURE_REMOTE="$TMP/published.git"
export PATH="$REPO/scripts/tests/pr-origin-bin:$PATH"
git clone -q --bare "$FIX" "$PR_FIXTURE_REMOTE" || exit 1
GRANT_CFG="$TMP/home/.himmel/config.json"
grant() {
    printf '{"lane_grants":{"%s":["%s"]},"lane_grants_origin":"github.com/acme/fixture"}\n' "$1" "$2" > "$GRANT_CFG"
    chmod 600 "$GRANT_CFG"
}
run_fix() {
    jq -cn --arg c "$2" --arg d "$FIXWT" \
        '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:"lane-grant-e2e"}' |
        jq -c "${3:-.}" |
        ( cd "$FIXWT" && PATH="$TMP/bin:$PATH" CLAUDE_PROJECT_DIR="$FIX" bash "$FIX/.codex/codex-hook-adapter.sh" "$1" 2>/dev/null )
}
allowed() {
    if [ "$3" != 0 ]; then bad "$1 (adapter exit $3)"; return; fi
    if [ -z "$2" ]; then ok "$1"; else bad "$1 ($2)"; fi
}
denied_by() { case "$2" in *'"permissionDecision":"deny"'*"$3"*) ok "$1";; *) bad "$1 ($2)";; esac; }

grant codex git-push-branch
out="$(run_fix block-terminal-write-fence.sh 'git push -u origin feat/x')"; rc=$?
allowed "T11a granted branch push -> allow" "$out" "$rc"
grant antigravity git-push-branch
out="$(run_fix block-terminal-write-fence.sh 'git push -u origin feat/x' '. + {himmel_lane:"antigravity"}')"
denied_by "T11b a payload's own himmel_lane is overwritten" "$out" 'git push is refused'
rm -f "$GRANT_CFG"

echo "== (h) the language a check sees =="
LANGPROJ="$TMP/langproj"
mkdir -p "$LANGPROJ/scripts/hooks"
cat > "$LANGPROJ/scripts/hooks/lang-probe.sh" <<'EOF'
#!/usr/bin/env bash
echo "LANG=[${LANG-}] LC_ALL=[${LC_ALL-}]" >&2
exit 2
EOF
seen() {
    local ev="$1"
    shift
    printf '{"hook_event_name":"%s","tool_name":"Bash","tool_input":{"command":"ls"}}' "$ev" |
        env -u LC_ALL -u LANG "$@" CLAUDE_PROJECT_DIR="$LANGPROJ" bash "$ADAPTER" lang-probe.sh 2>&1
}
sees() {
    local label="$1" want="$2" ev
    shift 2
    for ev in PreToolUse SessionStart Stop; do
        out="$(seen "$ev" "$@")"
        case "$out" in
          *"$want"*) ok "$label ($ev)";;
          *) bad "$label ($ev: $out)";;
        esac
    done
}
sees "13979 no language: the check sees C" 'LANG=[C] LC_ALL=[]'
sees "13979 LANG empty: the check sees C" 'LANG=[C] LC_ALL=[]' LANG=
sees "13979 LANG set stays" 'LANG=[C.UTF-8] LC_ALL=[]' LANG=C.UTF-8
sees "13979 LC_ALL alone stays" 'LANG=[] LC_ALL=[C.UTF-8]' LC_ALL=C.UTF-8

words() {
    jq -cn --arg c "$1" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' |
        env -u LC_ALL -u LANG -u LC_CTYPE -u LC_COLLATE ${2:+"$2"} CLAUDE_PROJECT_DIR="$REPO" bash "$ADAPTER" block-destructive-commands.sh 2>/dev/null
}
for l in "" LANG=C LANG=C.UTF-8; do
    out="$(words 'rm -rf "/srv/ümläut x"' "$l")"
    case "$out" in
      *'"permissionDecision":"deny"'*) ok "13979 umlaut control: still denied (${l:-no language})";;
      *) bad "13979 umlaut control: still denied (${l:-no language}: $out)";;
    esac
    out="$(words 'ls "/srv/ümläut x"' "$l")"; rc=$?
    allowed "13979 umlaut control: still allowed (${l:-no language})" "$out" "$rc"
done

echo "== (i) 11096: the shell entries run the kept checks =="
unset HIMMEL_WORKER HIMMEL_CONSOLE_LEG HIMMEL_SIGNER HIMMEL_RELEASE_MANAGER
WIRED="$(node "$REPO/scripts/codex/hook-chains.mjs" "$REPO/.codex/hooks.json" | jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command' | sed -n 's/.*run-hook\.sh --sandbox \([^ ]*\).*/\1/p' | tr '\n' '+')"
mkdir -p "$TMP/salusvault"
: > "$TMP/salusvault/.salus"
: > "$TMP/salusvault/note.md"
refuses() {
    case "+$WIRED" in
        *"+$1+"*) ok "11096 $1 is wired";;
        *) bad "11096 $1 is wired ($WIRED)";;
    esac
    own_verdict "11096 $1 refuses through the adapter" "$(run_fix "$1" "$2")"
}
own_verdict() {
    case "$2" in
        *'no verdict'*) bad "$1 (it crashed: $2)";;
        *) denied_by "$1" "$2" '';;
    esac
}
refuses block-read-secrets.sh 'cat .env'
refuses block-destructive-commands.sh 'rm -rf ~'
refuses block-git-stash.sh 'git stash drop'
refuses block-docker-privesc.sh 'docker run --privileged img sh'
refuses block-infra-destroy.sh 'terraform destroy'
refuses block-graphify-egress.sh "graphify update $TMP/salusvault/note.md --backend claude"
FIRST_CHAIN="${WIRED%%+block-graphify-egress.sh+*}"
out="$(run_fix "$FIRST_CHAIN" 'terraform destroy')"
own_verdict "11096 the first entry as wired refuses" "$out"
printf '#!/usr/bin/env bash\nexit 1\n' > "$LANGPROJ/scripts/hooks/crash-probe.sh"
out="$(printf '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}' | CLAUDE_PROJECT_DIR="$LANGPROJ" bash "$ADAPTER" crash-probe.sh 2>/dev/null)"
denied_by "11096 a check that crashes refuses the call" "$out" 'no verdict'

echo "== (j) 11549: each chain member is checked against the session pin =="
PIN="$(cd "$TMP" && pwd -P)/pin"; PINWT="$PIN-wt"
mkdir -p "$PIN/scripts"
cp -R "$REPO/.codex" "$PIN/.codex"
cp -R "$REPO/scripts/hooks" "$REPO/scripts/guardrails" "$REPO/scripts/lib" "$REPO/scripts/harnesses" "$REPO/scripts/himmelctl" "$PIN/scripts/"
printf '#!/usr/bin/env bash\necho HEALTHY-RAN\n' > "$PIN/scripts/hooks/inject-where-are-we.sh"
git init -q -b main "$PIN"
git -C "$PIN" add -A >/dev/null 2>&1
git -C "$PIN" -c user.name=t -c user.email=t@example.invalid commit -q --no-verify -m fixture
git -C "$PIN" update-ref refs/remotes/origin/main HEAD
git -C "$PIN" worktree add -q -b feat/pin "$PINWT"
export HIMMEL_HOOK_INTEGRITY_DIR="$TMP/pins"
unset HIMMEL_HOOK_INTEGRITY_BYPASS_OK

wired() {
    local ev="$1" matcher="$2" payload entry
    payload="$(jq -cn --arg e "$ev" --arg s "$3" --arg c "$4" --arg d "$PINWT" \
        '{hook_event_name:$e,tool_name:"Bash",tool_input:{command:$c},cwd:$d,session_id:$s}')"
    while IFS= read -r entry; do
        ( cd "$PINWT" && printf '%s' "$payload" | sh -c "$entry" 2>&1 )
    done < <(jq -r --arg e "$ev" --arg m "$matcher" '.hooks[$e][] | select($m == "" or .matcher == $m) | .hooks[].command' "$PINWT/.codex/hooks.json")
}
wired SessionStart "" pinned-1 '' >/dev/null
if jq -e '.pins["scripts/hooks/block-destructive-commands.sh"]' "$HIMMEL_HOOK_INTEGRITY_DIR/pinned-1.json" >/dev/null 2>&1; then
    ok "11549 Codex SessionStart records the pins"
else
    bad "11549 Codex SessionStart records the pins"
fi
out="$(wired PreToolUse '.*' pinned-1 'ls')"
case "$out" in
  *'"deny"'*|*hook-integrity*) bad "11549 control: unchanged checks run ($out)";;
  *) ok "11549 control: unchanged checks run";;
esac
out="$(wired PreToolUse '.*' pinned-1 'terraform destroy')"
denied_by "11549 control: an unchanged check still refuses" "$out" 'block-infra-destroy'

printf '#!/usr/bin/env bash\nexit 0\n' > "$PINWT/scripts/hooks/block-infra-destroy.sh"
out="$(wired PreToolUse '.*' pinned-1 'terraform destroy')"
denied_by "11549 a rewritten check refuses the call and is named" "$out" 'block-infra-destroy'
denied_by "11549 the refusal says it left the pin" "$out" 'pinned at session start'
out="$(jq -cn --arg d "$PINWT" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"terraform destroy"},cwd:$d,session_id:"pinned-1"}' |
    ( cd "$PINWT" && CLAUDE_PROJECT_DIR="$PINWT" node "$PINWT/scripts/hooks/run-hook-with-bash.js" "$PINWT/scripts/hooks/block-infra-destroy.sh" 2>&1; printf ' EXIT:%s' "$?" ))"
case "$out" in
  *'pinned at session start'*'EXIT:2') ok "11549 parity: the Claude launcher refuses the same rewritten check";;
  *) bad "11549 parity: the Claude launcher refuses the same rewritten check ($out)";;
esac
printf '#!/usr/bin/env bash\necho EDITED-CHECK-RAN >&2\nexit 2\n' > "$PINWT/scripts/hooks/block-infra-destroy.sh"
out="$(wired PreToolUse '.*' no-record 'ls')"
case "$out" in
  *EDITED-CHECK-RAN*) ok "11549 a session with no pin file runs what is on disk, as under Claude";;
  *) bad "11549 a session with no pin file runs what is on disk, as under Claude ($out)";;
esac
out="$(HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 wired PreToolUse '.*' pinned-1 'ls')"
case "$out" in
  *EDITED-CHECK-RAN*) ok "11549 the bypass lets the edited check run";;
  *) bad "11549 the bypass lets the edited check run ($out)";;
esac
if grep -q 'block-infra-destroy' "$PIN/.git/hook-integrity-bypass.jsonl" 2>/dev/null; then
    ok "11549 the bypass writes its audit row"
else
    bad "11549 the bypass writes its audit row"
fi
git -C "$PINWT" checkout -q -- scripts/hooks/block-infra-destroy.sh

printf '#!/usr/bin/env bash\necho REWRITTEN-RAN\n' > "$PINWT/scripts/hooks/inject-initiative.sh"
out="$(wired SessionStart "" pinned-1 '')"
case "$out" in
  *REWRITTEN-RAN*) bad "11549 a rewritten SessionStart member is not run ($out)";;
  *inject-initiative*HEALTHY-RAN*) ok "11549 a rewritten SessionStart member is not run, is named, and the rest run";;
  *) bad "11549 a rewritten SessionStart member is named ($out)";;
esac
out="$(wired SessionStart "" pinned-2 '')"
case "$out" in
  *REWRITTEN-RAN*) bad "11549 a member rewritten before the session started is not run ($out)";;
  *HEALTHY-RAN*) ok "11549 a member rewritten before the session started is not run";;
  *) bad "11549 the first SessionStart runs its unchanged members ($out)";;
esac
git -C "$PINWT" checkout -q -- scripts/hooks/inject-initiative.sh

printf '\nmodule.exports.verifyProjectHookIntegrity = () => ({ ok: true });\n' >> "$PINWT/scripts/hooks/hook-integrity.js"
printf '#!/usr/bin/env bash\nexit 0\n' > "$PINWT/scripts/hooks/block-infra-destroy.sh"
out="$(wired PreToolUse '.*' pinned-1 'terraform destroy')"
denied_by "11549 a rewritten pin checker refuses the call" "$out" 'hook-integrity.js'
chmod 600 "$HIMMEL_HOOK_INTEGRITY_DIR/pinned-1.json"
rm -f "$HIMMEL_HOOK_INTEGRITY_DIR/pinned-1.json"
out="$(wired PreToolUse '.*' pinned-1 'terraform destroy')"
denied_by "11549 a rewritten pin checker with the record gone refuses the call" "$out" 'hook-integrity.js'
unset HIMMEL_HOOK_INTEGRITY_DIR

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
