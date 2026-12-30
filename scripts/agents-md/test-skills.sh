#!/usr/bin/env bash
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"
MJS="$SCRIPT_DIR/skills.mjs"
WRAP="$SCRIPT_DIR/check-skills-fresh.sh"
STUB_TPL="$SCRIPT_DIR/skill-stub.md"

. "$REPO/scripts/lib/himmel-tmp.sh"
TMP_ROOT="$(himmel_tmp_root)" || exit 1
mkdir -p "$TMP_ROOT"
TMP="$(mktemp -d "$TMP_ROOT/test-skills.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
F="$TMP/fx"
RC=0

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; }

g() {
    if [ ! -f "$MJS" ]; then
        printf 'scripts/agents-md/skills.mjs does not exist\n' >"$TMP/err"
        : >"$TMP/out"
        RC=127
        return 0
    fi
    node "$MJS" --root "$F" "$@" >"$TMP/out" 2>"$TMP/err"
    RC=$?
    return 0
}

rc_is() {
    if [ "$RC" -eq "$1" ]; then ok "$2 (rc=$RC)"; else bad "$2 (rc=$RC, want $1): $(head -c 300 "$TMP/err" | tr '\n' ' ')"; fi
}
err_has() {
    if grep -qF -- "$1" "$TMP/err" "$TMP/out"; then ok "$2"; else bad "$2 (no '$1' in output: $(head -c 300 "$TMP/err" | tr '\n' ' '))"; fi
}
file_has() {
    if [ -f "$1" ] && grep -qF -- "$2" "$1"; then ok "$3"; else bad "$3"; fi
}
file_lacks() {
    if [ -f "$1" ] && ! grep -qF -- "$2" "$1"; then ok "$3"; else bad "$3"; fi
}
exists() { if [ -e "$1" ]; then ok "$2"; else bad "$2"; fi; }
absent() { if [ ! -e "$1" ]; then ok "$2"; else bad "$2"; fi; }
same() { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 ($1 != $2)"; fi; }

put() { mkdir -p "$(dirname "$F/$1")"; cat >"$F/$1"; }

jedit() {
    node -e 'const fs=require("fs");const f=process.argv[1];const m=JSON.parse(fs.readFileSync(f,"utf8"));eval(process.argv[2]);fs.writeFileSync(f,JSON.stringify(m,null,1)+"\n")' "$F/scripts/agents-md/skills-manifest.json" "$1"
}

gethash() { git -C "$F" hash-object "$F/$1"; }

fresh() {
    rm -rf "$F"
    mkdir -p "$F"
    git -C "$F" init -q
    put .claude/commands/plain.md <<'EOF'
---
description: Plain one
---
Do the plain thing.
EOF
    put .claude/commands/manual.md <<'EOF'
---
description: Manual one
disable-model-invocation: true
---
Do the manual thing.
EOF
    put .claude/commands/args.md <<'EOF'
---
description: Args one
---
Do the thing with $ARGUMENTS.
EOF
    put .claude/commands/pr-check.md <<'EOF'
---
description: Claude review
---
Review it.
EOF
    put .claude/commands/cc.md <<'EOF'
---
description: Session only
---
Acts on the session.
EOF
    put .claude/skills/sk/SKILL.md <<'EOF'
---
name: sk
description: A project skill
---
Body.
EOF
    put marketplace/plugins/p/skills/s/SKILL.md <<'EOF'
---
name: s
description: A plugin skill
---
Body.
EOF
    put .agents/skills/pr-check/SKILL.md <<'EOF'
---
name: pr-check
description: Codex review runbook
---
Hand written.
EOF
    put scripts/agents-md/skills-manifest.json <<'EOF'
{
  "schema": 1,
  "codexListMax": 4000,
  "rows": [
    { "name": "plain", "source": ".claude/commands/plain.md", "share": "generated", "antigravity": true },
    { "name": "manual", "source": ".claude/commands/manual.md", "share": "generated", "antigravity": false, "why": "an operator job" },
    { "name": "args", "source": ".claude/commands/args.md", "share": "generated", "antigravity": true },
    { "name": "sk", "source": ".claude/skills/sk/SKILL.md", "share": "generated", "antigravity": true },
    { "name": "pl", "source": "marketplace/plugins/p/skills/s/SKILL.md", "share": "generated", "antigravity": false, "why": "listing room" },
    { "name": "pr-check", "source": ".agents/skills/pr-check/SKILL.md", "covers": ".claude/commands/pr-check.md", "share": "authored", "antigravity": false, "why": "kept excluded" },
    { "name": "cc", "source": ".claude/commands/cc.md", "share": "claude-only", "reason": "claude-session", "why": "acts on a session" }
  ]
}
EOF
    cp "$STUB_TPL" "$F/scripts/agents-md/skill-stub.md"
    put .agents/skills.json <<'EOF'
{
  "exclude": [
    "manual",
    "pl",
    "pr-check"
  ]
}
EOF
    put docs/internals/harness-compat.md <<'EOF'
# Doc

### 4. Skills

<!-- agents-skills:start -->
<!-- agents-skills:end -->

tail
EOF
    mkdir -p "$F/scripts/t3"
    cp "$REPO/scripts/t3/test-antigravity-design-manifest.sh" "$F/scripts/t3/test-antigravity-design-manifest.sh"
    git -C "$F" add -A
}

set_limit() {
    awk -v v="$1" '{ if ($0 ~ /^WORKSPACE_SKILLS=/) print "WORKSPACE_SKILLS=" v; else print }' "$F/scripts/t3/test-antigravity-design-manifest.sh" >"$TMP/lim" &&
        mv "$TMP/lim" "$F/scripts/t3/test-antigravity-design-manifest.sh"
}

printf 'skills.mjs and check-skills-fresh.sh\n'

if [ ! -f "$MJS" ]; then
    bad "scripts/agents-md/skills.mjs does not exist; every generator case below fails for that reason"
fi

printf '\nT1 the real tree\n'
if [ ! -f "$MJS" ]; then
    RC=127
    printf 'scripts/agents-md/skills.mjs does not exist\n' >"$TMP/err"
else
    node "$MJS" --check >"$TMP/out" 2>"$TMP/err"
    RC=$?
fi
rc_is 0 "T1 --check on the real tree"

printf '\nT2 fresh, then a planted source edit\n'
fresh
g --write
rc_is 0 "T2 --write on a fresh fixture"
g --check
rc_is 0 "T2 --check after --write"
file_has "$F/.agents/skills/plain/SKILL.md" "name: plain" "T2 stub carries the row name"
file_has "$F/.agents/skills/plain/SKILL.md" "description: Plain one" "T2 stub carries the source description line"
file_has "$F/.agents/skills/plain/SKILL.md" "generated by scripts/agents-md/skills.mjs from .claude/commands/plain.md (sha256 " "T2 stub carries the generated comment and the source path"
file_has "$F/.agents/skills/plain/SKILL.md" "steps are in \`.claude/commands/plain.md\`" "T2 stub names its source in the template"
printf 'more\n' >>"$F/.claude/commands/plain.md"
g --check
rc_is 1 "T2 a source edit with its stub left alone is stale"
err_has ".agents/skills/plain/SKILL.md" "T2 the stale stub is named"

printf '\nT3 a hand edit to a stub\n'
fresh
g --write
printf 'x\n' >>"$F/.agents/skills/plain/SKILL.md"
g --check
rc_is 1 "T3 a hand-edited stub is stale"

printf '\nT4 a source no row names\n'
fresh
g --write
put .claude/commands/x.md <<'EOF'
---
description: X
---
x
EOF
git -C "$F" add -A
g --check
rc_is 1 "T4 an unnamed command"
err_has ".claude/commands/x.md" "T4 the unnamed command is named"
rm -f "$F/.claude/commands/x.md"
put .claude/skills/y/SKILL.md <<'EOF'
---
name: y
description: Y
---
y
EOF
g --check
rc_is 1 "T4 an unnamed skill"
err_has ".claude/skills/y/SKILL.md" "T4 the unnamed skill is named"

printf '\nT4b the authored row\n'
fresh
g --write
jedit "delete m.rows.find(r=>r.name==='pr-check').covers"
g --check
rc_is 2 "T4b an authored row without covers"
jedit "m.rows.find(r=>r.name==='pr-check').covers='.claude/commands/pr-check.md'"
g --check
rc_is 0 "T4b covers restored"
jedit "const r=m.rows.find(r=>r.name==='pr-check');delete r.covers;r.standalone=true"
rm -f "$F/.claude/commands/pr-check.md"
git -C "$F" add -A
g --check
rc_is 0 "T4b a standalone authored row needs no covers"
jedit "const r=m.rows.find(r=>r.name==='pr-check');r.covers='.claude/commands/nope.md';delete r.standalone"
g --check
rc_is 2 "T4b covers naming a missing command"

printf '\nT4c one file named twice\n'
fresh
g --write
jedit "m.rows.push({name:'plain2',source:'.claude/commands/plain.md',share:'generated',antigravity:true})"
g --check
rc_is 2 "T4c a second row with the same source"
fresh
g --write
jedit "m.rows.find(r=>r.name==='pr-check').covers='.claude/commands/plain.md'"
g --check
rc_is 2 "T4c covers naming a generated row's source"

printf '\nT5 unknown folders\n'
fresh
g --write
mkdir -p "$F/.agents/skills/stray"
printf 'x\n' >"$F/.agents/skills/stray/SKILL.md"
git -C "$F" add -A
g --check
rc_is 1 "T5 an unknown folder"
err_has ".agents/skills/stray" "T5 the unknown folder is named"
g --write
rc_is 1 "T5 --write still exits 1"
exists "$F/.agents/skills/stray/SKILL.md" "T5 --write leaves the unknown folder"
mkdir -p "$F/.agents/skills/source-command-ext"
printf 'x\n' >"$F/.agents/skills/source-command-ext/SKILL.md"
rm -rf "$F/.agents/skills/stray"
git -C "$F" add -A
git -C "$F" rm -q --cached -r .agents/skills/source-command-ext
g --check
rc_is 0 "T5 an untracked source-command-* folder is skipped on disk"

printf '\nT5b an extra file in a generated folder\n'
fresh
g --write
printf 'keep\n' >"$F/.agents/skills/plain/notes.txt"
g --write
rc_is 1 "T5b --write exits 1 for the extra file"
err_has ".agents/skills/plain/notes.txt" "T5b the extra file is named"
exists "$F/.agents/skills/plain/notes.txt" "T5b the extra file survives --write"

printf '\nT5c a hand-written stub is overwritten\n'
fresh
mkdir -p "$F/.agents/skills/plain"
printf -- '---\nname: plain\ndescription: old\n---\nhand written\n' >"$F/.agents/skills/plain/SKILL.md"
g --write
rc_is 0 "T5c --write replaces the hand-written file"
file_has "$F/.agents/skills/plain/SKILL.md" "generated by scripts/agents-md/skills.mjs" "T5c the file now carries the generated comment"

printf '\nT5d a claude-only row with a copy\n'
fresh
g --write
mkdir -p "$F/.agents/skills/cc/agents"
printf -- '---\nname: cc\ndescription: old\n---\nx\n' >"$F/.agents/skills/cc/SKILL.md"
printf 'policy:\n  allow_implicit_invocation: false\n' >"$F/.agents/skills/cc/agents/openai.yaml"
git -C "$F" add -A
g --check
rc_is 1 "T5d --check on a claude-only copy"
err_has ".agents/skills/cc" "T5d the copy is named"
g --check --index
rc_is 1 "T5d --check --index on a claude-only copy"
g --write
rc_is 1 "T5d --write exits 1 until the emptied folder is gone"
absent "$F/.agents/skills/cc/SKILL.md" "T5d --write deletes the copy"
absent "$F/.agents/skills/cc/agents/openai.yaml" "T5d --write deletes the policy file"
rmdir "$F/.agents/skills/cc/agents" "$F/.agents/skills/cc"
g --check
rc_is 0 "T5d clean once the folder is removed"

printf '\nT5e a description over the cap\n'
fresh
LONGDESC=$(printf 'x%.0s' $(seq 1 130))
put .claude/commands/plain.md <<EOF
---
description: $LONGDESC
---
Do the plain thing.
EOF
g --write
rc_is 2 "T5e --write refuses a 130-character description"
err_has "plain" "T5e the row is named"
err_has "shorter \"description\"" "T5e the fix is named"
jedit 'm.rows.find((r) => r.name === "plain").description = "Short override"'
g --write
rc_is 0 "T5e --write accepts a manifest description"
file_has "$F/.agents/skills/plain/SKILL.md" 'description: "Short override"' "T5e the stub carries the override"
g --check
rc_is 0 "T5e --check is clean with the override"
jedit 'm.rows.find((r) => r.name === "plain").description = "a\nb"'
g --check
rc_is 2 "T5e a two-line override is refused"
jedit 'm.rows.find((r) => r.name === "plain").description = "Short override"; m.rows.find((r) => r.name === "pr-check").description = "No"'
g --check
rc_is 2 "T5e an override on a non-generated row is refused"

printf '\nT6 the manual-only policy file\n'
fresh
g --write
want_policy="$(printf 'policy:\n  allow_implicit_invocation: false\n')"
have_policy="$(cat "$F/.agents/skills/manual/agents/openai.yaml" 2>/dev/null)"
same "$have_policy" "$want_policy" "T6 a manual-only source gets the policy file"
file_has "$F/.agents/skills/manual/SKILL.md" "disable-model-invocation: true" "T6 the stub carries the manual-only key"
absent "$F/.agents/skills/plain/agents/openai.yaml" "T6 a plain source gets no policy file"
rm -f "$F/.agents/skills/manual/agents/openai.yaml"
g --check
rc_is 1 "T6 a deleted policy file"
g --write
rc_is 0 "T6 --write restores it"
printf -- '---\ndescription: Manual one\n---\nDo the manual thing.\n' >"$F/.claude/commands/manual.md"
g --write
rc_is 0 "T6 --write after the source dropped its key"
absent "$F/.agents/skills/manual/agents/openai.yaml" "T6 the policy file is deleted"
file_lacks "$F/.agents/skills/manual/SKILL.md" "disable-model-invocation" "T6 the stub drops the key"

printf '\nT6b a manual-only key that is not exactly true or false\n'
fresh
printf -- '---\ndescription: Manual one\ndisable-model-invocation: true # operator only\n---\nDo the manual thing.\n' >"$F/.claude/commands/manual.md"
g --write
rc_is 2 "T6b a trailing comment on the key is refused, not read as false"
err_has "disable-model-invocation must be exactly true or false" "T6b the refusal names the rule"
printf -- '---\ndescription: Manual one\ndisable-model-invocation: "true"\n---\nDo the manual thing.\n' >"$F/.claude/commands/manual.md"
g --write
rc_is 0 "T6b a quoted true is read as manual-only"
exists "$F/.agents/skills/manual/agents/openai.yaml" "T6b the quoted true still gets the policy file"
printf -- '---\ndescription: Manual one\ndisable-model-invocation: "true'"'"'\n---\nDo the manual thing.\n' >"$F/.claude/commands/manual.md"
g --write
rc_is 2 "T6b mismatched quotes are refused"
printf -- '---\ndescription: Manual one\ndisable-model-invocation: false\ndisable-model-invocation: true\n---\nDo the manual thing.\n' >"$F/.claude/commands/manual.md"
g --write
rc_is 2 "T6b a key declared twice is refused"
err_has "declared 2 times" "T6b the refusal counts the declarations"

printf '\nT7 nothing authored or sourced is written\n'
fresh
before="$(gethash .agents/skills/pr-check/SKILL.md) $(gethash .claude/commands/plain.md) $(gethash .claude/commands/manual.md) $(gethash .claude/skills/sk/SKILL.md) $(gethash marketplace/plugins/p/skills/s/SKILL.md) $(gethash .claude/commands/pr-check.md)"
g --write
after="$(gethash .agents/skills/pr-check/SKILL.md) $(gethash .claude/commands/plain.md) $(gethash .claude/commands/manual.md) $(gethash .claude/skills/sk/SKILL.md) $(gethash marketplace/plugins/p/skills/s/SKILL.md) $(gethash .claude/commands/pr-check.md)"
same "$before" "$after" "T7 every source and the authored file keep their hash across --write"
rm -f "$F/.agents/skills/pr-check/SKILL.md"
g --check
rc_is 2 "T7 a missing authored file"
fresh
printf -- '---\ndescription: Manual review\ndisable-model-invocation: true\n---\nx\n' >"$F/.claude/commands/pr-check.md"
g --check
rc_is 2 "T7 an authored row covering a manual-only command"

printf '\nT8 the table\n'
fresh
g --write
file_has "$F/docs/internals/harness-compat.md" "| plain |" "T8 the table lists a generated row"
file_has "$F/docs/internals/harness-compat.md" "| cc |" "T8 the table lists a claude-only row"
file_has "$F/docs/internals/harness-compat.md" "manual-only" "T8 the table marks a manual-only row"
awk '{ print } /agents-skills:start/ { print "junk" }' "$F/docs/internals/harness-compat.md" >"$TMP/hc" && mv "$TMP/hc" "$F/docs/internals/harness-compat.md"
g --check
rc_is 1 "T8 table drift"
err_has "docs/internals/harness-compat.md" "T8 the table is named"
g --write
rc_is 0 "T8 --write fixes the table"
file_has "$F/docs/internals/harness-compat.md" "tail" "T8 text outside the markers survives"
grep -v 'agents-skills:end' "$F/docs/internals/harness-compat.md" >"$TMP/hc" && mv "$TMP/hc" "$F/docs/internals/harness-compat.md"
g --check
rc_is 2 "T8 a missing marker"

printf '\nT9 .agents/skills.json is checked, never written\n'
fresh
g --write
printf '{"exclude":[]}\n' >"$F/.agents/skills.json"
h0="$(gethash .agents/skills.json)"
g --check
rc_is 1 "T9 a skills.json mismatch"
err_has '"pl"' "T9 the wanted file is printed"
g --write
rc_is 1 "T9 --write exits 1 while it differs"
same "$h0" "$(gethash .agents/skills.json)" "T9 --write leaves the file's hash unchanged"

printf '\nT10 the Antigravity limit\n'
fresh
g --write
g --check
rc_is 0 "T10 the real design-manifest copy reads as a limit"
set_limit 2
g --check
rc_is 1 "T10 three Antigravity rows over a limit of two"
fresh
g --write
set_limit 2
git -C "$F" add -A
g --check --index
rc_is 1 "T10 a lowered limit, staged, fails --check --index"
fresh
g --write
printf 'export WORKSPACE_SKILLS=21\n' >>"$F/scripts/t3/test-antigravity-design-manifest.sh"
g --check
rc_is 2 "T10 a second WORKSPACE_SKILLS line"
fresh
g --write
awk '{ if ($0 ~ /^WORKSPACE_SKILLS=/) print "  WORKSPACE_SKILLS=20"; else print }' "$F/scripts/t3/test-antigravity-design-manifest.sh" >"$TMP/lim" && mv "$TMP/lim" "$F/scripts/t3/test-antigravity-design-manifest.sh"
g --check
rc_is 2 "T10 an indented WORKSPACE_SKILLS line"

printf '\nT11 --index reads the staged blobs\n'
fresh
g --write
git -C "$F" add -A
printf 'more\n' >>"$F/.claude/commands/plain.md"
g --write
git -C "$F" add .claude/commands/plain.md
g --check
rc_is 0 "T11 the disk is fresh"
g --check --index
rc_is 1 "T11 the index has the source staged and its stub not"
git -C "$F" add -A
g --check --index
rc_is 0 "T11 everything staged"

printf '\nT12 a malformed manifest\n'
fresh
jedit "delete m.rows.find(r=>r.name==='cc').reason"
g --check
rc_is 2 "T12 claude-only without a reason"
fresh
jedit "m.rows.find(r=>r.name==='cc').reason='because'"
g --check
rc_is 2 "T12 an unknown reason"
fresh
jedit "m.rows[0].share='weird'"
g --check
rc_is 2 "T12 an unknown share"
fresh
jedit "delete m.rows[0].name"
g --check
rc_is 2 "T12 a row without a name"
fresh
jedit "m.rows[0].name='Bad_Name'"
g --check
rc_is 2 "T12 a bad name"
fresh
jedit "m.rows[1].name=m.rows[0].name"
g --check
rc_is 2 "T12 a duplicate name"
fresh
jedit "m.rows[0].source='docs/x.md'"
g --check
rc_is 2 "T12 a generated source outside the four roots"
fresh
jedit "delete m.rows.find(r=>r.name==='manual').why"
g --check
rc_is 2 "T12 an excluded row without a why"
fresh
jedit "m.rows.find(r=>r.name==='pr-check').source='.agents/skills/other/SKILL.md'"
g --check
rc_is 2 "T12 an authored source away from its own folder"
fresh
rm -f "$F/.claude/commands/plain.md"
git -C "$F" add -A
g --check
rc_is 2 "T12 a missing source"

printf '\nT13 a two-line description\n'
fresh
printf -- '---\ndescription: First line\n  second line\n---\nbody\n' >"$F/.claude/commands/plain.md"
g --check
rc_is 2 "T13 a description that spans two lines"

printf '\nT14 no stub holds the arguments token\n'
fresh
g --write
exists "$F/.agents/skills/args/SKILL.md" "T14a the stub for the arguments source was written"
if grep -rqF -- '$ARGUMENTS' "$F/.agents/skills/args" "$F/.agents/skills/plain" "$F/.agents/skills/manual"; then
    bad "T14a a stub holds \$ARGUMENTS"
else
    ok "T14a a source body with \$ARGUMENTS gives a stub without it"
fi
if [ -f "$REPO/scripts/agents-md/skills-manifest.json" ]; then
    authored="$(node -e 'const m=require(process.argv[1]);console.log(m.rows.filter(r=>r.share==="authored").map(r=>r.name).join(" "))' "$REPO/scripts/agents-md/skills-manifest.json")"
else
    authored="pr-check"
fi
missing_comment=""
holds_token=""
for sk in "$REPO"/.agents/skills/*/SKILL.md; do
    n="$(basename "$(dirname "$sk")")"
    case "$n" in source-command-*) continue ;; esac
    case " $authored " in *" $n "*) ;; *) grep -qF 'generated by scripts/agents-md/skills.mjs from ' "$sk" || missing_comment="$missing_comment $n" ;; esac
    case "$n" in pr-check) ;; *) grep -qF -- '$ARGUMENTS' "$sk" && holds_token="$holds_token $n" ;; esac
done
if [ -z "$missing_comment" ]; then ok "T14b every generated copy on the real tree carries the generated comment"; else bad "T14b copies without the generated comment:$missing_comment"; fi
if [ -z "$holds_token" ]; then ok "T14b no real copy holds the arguments token"; else bad "T14b copies holding the arguments token:$holds_token"; fi

printf '\nT15 the freshness wrapper\n'
fresh
g --write
mkdir -p "$F/scripts/guardrails"
cp "$REPO/scripts/guardrails/lib.sh" "$F/scripts/guardrails/lib.sh"
if [ -f "$WRAP" ] && [ -f "$MJS" ]; then
    cp "$WRAP" "$F/scripts/agents-md/check-skills-fresh.sh"
    cp "$MJS" "$F/scripts/agents-md/skills.mjs"
fi
git -C "$F" add -A
mkdir -p "$TMP/shim"
REAL_NODE="$(command -v node)"
printf '#!/bin/sh\necho started >>"%s/node.log"\nexec "%s" "$@"\n' "$TMP" "$REAL_NODE" >"$TMP/shim/node"
chmod +x "$TMP/shim/node"
wrap() {
    rm -f "$TMP/node.log"
    (cd "$1" && PATH="$TMP/shim:$PATH" bash scripts/agents-md/check-skills-fresh.sh >"$TMP/out" 2>"$TMP/err")
    RC=$?
}
printf 'more\n' >>"$F/.claude/commands/plain.md"
git -C "$F" add .claude/commands/plain.md
wrap "$F"
rc_is 0 "T15 no .himmel-dev marker"
err_has "skipped" "T15 the skip line is printed"
if [ ! -e "$TMP/node.log" ]; then ok "T15 node is never started without the marker"; else bad "T15 node started without the marker"; fi
touch "$F/.himmel-dev"
wrap "$F"
rc_is 1 "T15 the marker and a stale staged input"
err_has ".agents/skills/plain/SKILL.md" "T15 the stale stub is named"
if [ -e "$TMP/node.log" ]; then ok "T15 node runs the check"; else bad "T15 node did not run"; fi
g --write
git -C "$F" add -A
wrap "$F"
rc_is 0 "T15 fresh and staged"
git -C "$F" -c user.name=t -c user.email=t@t commit -q -m fx
printf 'doc\n' >"$F/README.md"
git -C "$F" add README.md
wrap "$F"
rc_is 0 "T15 a commit that stages no input"
if [ ! -e "$TMP/node.log" ]; then ok "T15 node is never started for an unrelated commit"; else bad "T15 node started for an unrelated commit"; fi
mkdir -p "$F/notes"
git -C "$F" mv .claude/commands/plain.md notes/plain.md
wrap "$F"
rc_is 2 "T15 a source renamed out of the monitored folders"
err_has ".claude/commands/plain.md" "T15 the missing source is named"
git -C "$F" mv notes/plain.md .claude/commands/plain.md
rm -rf "$TMP/nogit"
mkdir -p "$TMP/nogit/scripts/agents-md" "$TMP/nogit/scripts/guardrails"
cp "$REPO/scripts/guardrails/lib.sh" "$TMP/nogit/scripts/guardrails/lib.sh"
[ -f "$WRAP" ] && cp "$WRAP" "$TMP/nogit/scripts/agents-md/check-skills-fresh.sh"
wrap "$TMP/nogit"
rc_is 2 "T15 outside any git repo"
if [ ! -e "$TMP/node.log" ]; then ok "T15 node is never started outside a repo"; else bad "T15 node started outside a repo"; fi

printf '\nT16 the pre-commit entry\n'
block="$(awk '/^      - id: agents-skills-fresh$/ { on = 1; print; next } on && /^      - id: / { exit } on { print }' "$REPO/.pre-commit-config.yaml")"
if [ -z "$block" ]; then
    bad "T16 no agents-skills-fresh entry in .pre-commit-config.yaml"
else
    case "$block" in *"entry: bash scripts/agents-md/check-skills-fresh.sh"*) ok "T16 the entry runs the wrapper" ;; *) bad "T16 the entry does not run the wrapper" ;; esac
    case "$block" in *"always_run: true"*) ok "T16 always_run: true" ;; *) bad "T16 no always_run: true" ;; esac
    case "$block" in *"pass_filenames: false"*) ok "T16 pass_filenames: false" ;; *) bad "T16 no pass_filenames: false" ;; esac
    case "$block" in *"language: system"*) ok "T16 language: system" ;; *) bad "T16 no language: system" ;; esac
fi
if [ "$(grep -c 'id: agents-skills-fresh' "$REPO/.pre-commit-config.yaml")" -eq 1 ]; then ok "T16 exactly one entry"; else bad "T16 not exactly one entry"; fi

printf '\nT17 the Codex list size\n'
fresh
g --write
jedit "m.codexListMax=10"
g --check
rc_is 1 "T17 names and descriptions over codexListMax"

printf '\nT17b the list size counts a manifest description\n'
fresh
LD=$(printf 'y%.0s' $(seq 1 110))
printf -- '---\ndescription: %s\n---\nDo the plain thing.\n' "$LD" >"$F/.claude/commands/plain.md"
g --write
jedit "m.codexListMax=10"
g --check
rc_is 1 "T17b the budget check fails before the override"
n1=$(sed -n 's/.*descriptions total \([0-9]*\) characters.*/\1/p' "$TMP/err" | head -1)
jedit 'm.rows.find((r) => r.name === "plain").description = "s"'
g --write
g --check
rc_is 1 "T17b the budget check still fails after the override"
n2=$(sed -n 's/.*descriptions total \([0-9]*\) characters.*/\1/p' "$TMP/err" | head -1)
if [ -n "$n1" ] && [ -n "$n2" ]; then same "$((n1 - n2))" 109 "T17b a 1-character override shrinks the total by 109"; else bad "T17b no total read (n1='$n1' n2='$n2')"; fi

printf '\nT18 the plugin root line\n'
fresh
g --write
file_has "$F/.agents/skills/pl/SKILL.md" '`${CLAUDE_PLUGIN_ROOT}` is `marketplace/plugins/p`' "T18 a plugin row names its plugin folder"
file_lacks "$F/.agents/skills/plain/SKILL.md" 'CLAUDE_PLUGIN_ROOT}` is' "T18 a project row has no plugin line"

printf '\nT19 the stub names Antigravity tools\n'
file_has "$F/.agents/skills/plain/SKILL.md" '`read_file`/`edit_file`/`write_file`/`run_command`' "T19 the stub maps the file and shell tools"
file_has "$F/.agents/skills/plain/SKILL.md" 'a worker asks its chief, never the user' "T19 a worker's question goes to its chief"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
if [ "$fail" -eq 0 ]; then
    echo ok
    exit 0
fi
exit 1
