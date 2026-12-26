#!/usr/bin/env bash
# evidence: the doctor names the harness home that lost the chosen working-principles block, its printed command puts the block back, and it gives no such warning when nobody chose the block.
# verify: feature
# mutate: scripts/himmel-doctor.sh::"DRY: "*) state=lacks
# not-shown: macOS, a Gemini home (https://github.com/google-gemini/gemini-cli), and the answers for linked, read-only and unreadable files
set -u

tmp="$(mktemp -d "${TMPDIR:?}/ev-12145.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/h" T3CODE_HOME="$tmp/t3" CLAUDE_DIR="$tmp/h/.claude" HIMMEL_PROVENANCE_DIR="$tmp/prov"
export HIMMEL_STATE_DIR="$tmp/state" HIMMEL_DOCTOR_HARNESS_LINKS="$tmp/no-links.sh"
unset DRY_RUN
printf '#!/bin/sh\nexit 0\n' > "$tmp/no-links.sh"
mkdir -p "$HOME/.claude" "$HOME/.codex" "$T3CODE_HOME" "$tmp/bin"
for tool in bash sh git jq node sed awk grep sort tr wc cut head tail cat date mktemp mkdir dirname basename uname cp rm mv chmod ln readlink env id cksum dd shasum sha256sum rmdir; do
    found="$(command -v "$tool")" && ln -s "$found" "$tmp/bin/$tool"
done
PATH="$tmp/bin"
bad=""

doctor() { bash scripts/himmel-doctor.sh --only C123 --no-color --root "$PWD" 2>&1 | grep -A1 'C123-harness-sources: rules:'; }
show() { printf '%s\n' "${1:-(no line about the rules)}" | sed "s#$PWD#<himmel>#g; s/^/   /"; }

echo "1. two homes, nobody chose the block"
printf '# mine\n' > "$HOME/.codex/AGENTS.md"
out="$(doctor)"
show "$out"
case "$out" in "INFO "*"no install record says"*) ;; *) bad="$bad unchosen-not-named" ;; esac
case "$out" in *WARN*) bad="$bad unchosen-warned" ;; esac

echo "2. the installer adds the block to the Claude home, the Codex home lacks it"
bash -c '. scripts/lib/provenance.sh && . scripts/lib/user-claude-md.sh && wire_user_claude_md docs/setup/user-scope-claude-md-template.md "$HOME/.claude/CLAUDE.md"' >/dev/null 2>&1 \
    || bad="$bad setup-failed"
out="$(doctor)"
show "$out"
case "${out%%$'\n'*}" in "WARN "*"missing from ~/.codex/AGENTS.md") ;; *) bad="$bad lost-block-not-named" ;; esac

echo "3. the printed command, then the doctor again"
fix="$(printf '%s\n' "$out" | sed -n 's/^ *→ \(cd .*\)$/\1/p')"
[ -n "$fix" ] && bash -c "$fix" >/dev/null 2>&1
out="$(doctor)"
show "$out"
case "$out" in "OK "*"/.codex/AGENTS.md"*) ;; *) bad="$bad not-repaired" ;; esac
line="$(head -n 1 "$HOME/.codex/AGENTS.md")"
echo "   first line of the Codex file: $line (want # mine)"
[ "$line" = '# mine' ] || bad="$bad text-lost"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
