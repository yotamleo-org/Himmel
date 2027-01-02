#!/usr/bin/env bash
# Pre-push hook: cross-platform validation gate for shell/script changes.
#
# Friction this prevents: bash and node scripts in `scripts/` can ship with
# platform-specific bugs that only surface on Linux or macOS — e.g.
# `python` vs `python3`, /bin/sh shims, UTF-8 BOM mojibake, or unquoted `#`
# in YAML paths. CR catches some; many slip.
#
# Gate: if the diff vs main touches any cross-platform-sensitive path,
# require either
#   1. a commit body line `Platforms tested: <list>` in at least one
#      non-merge commit of the branch (scripts/lib/attest-trailers.sh, the
#      one reader CI commit-lint calls too), OR
#   2. an explicit push-time bypass.
# A trailer carried only by a merge commit, or written in the PR body,
# counts at no gate.
#
# The line itself is a self-attestation — we don't try to verify the
# claim. The point is forcing the operator to acknowledge the cross-
# platform surface before push, which is what catches the bugs early.
#
# Sensitive paths (basename or glob):
#   *.sh, *.bash, *.zsh, *.ps1, *.psm1, *.psd1, *.cmd, *.bat
#   scripts/**, **/bin/*
#
# Skip if changed-file set is empty after filtering.
#
# Bypass (these clear the PUSH only; CI commit-lint and ready-check ignore them):
#   PLATFORMS_TESTED_OK=1 git push ...    (env-var skip; logs WARNING)
#   `[skip platforms-check]` in any commit msg being pushed
#   git push --no-verify ...              (skip all pre-push hooks)
#
# Exit codes:
#   0 — pass (no sensitive files, attestation present, or bypass)
#   1 — block (sensitive files changed + no attestation + no bypass)
#   2 — block (cannot evaluate — fail-closed: can't source guardrails/lib.sh,
#       can't read the current branch, or no diff base resolves on the online
#       path)
set -euo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "check-platforms-tested.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../guardrails/lib.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh"; } 2>/dev/null; then
    echo "→ platforms-check: cannot source guardrails/lib.sh — refusing the push (rc=2 = cannot evaluate; bypass with git push --no-verify)" >&2
    exit 2
fi
# shellcheck source=../lib/attest-trailers.sh
# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../lib/attest-trailers.sh" ] && . "$SCRIPT_DIR/../lib/attest-trailers.sh"; } 2>/dev/null; then
    echo "→ platforms-check: cannot source scripts/lib/attest-trailers.sh — refusing the push (rc=2 = cannot evaluate; bypass with git push --no-verify)" >&2
    exit 2
fi

rc=0
branch=$(_branch) || rc=$?
if [ "$rc" -eq 2 ]; then
    echo "→ platforms-check: cannot resolve current branch (lib.sh::_branch rc=2) — refusing the push (cannot evaluate; bypass with git push --no-verify)" >&2
    exit 2
fi

if [ -z "$branch" ] || is_on_main; then
    exit 0
fi

if [ "${PLATFORMS_TESTED_OK:-0}" = "1" ]; then
    echo "→ platforms-check: PLATFORMS_TESTED_OK=1 — skipping (WARNING: verify cross-platform behaviour manually before merge)" >&2
    exit 0
fi

db=$(default_branch)
if [ "${PLATFORMS_TESTED_NO_FETCH:-0}" != "1" ]; then
    git fetch -q origin "$db" 2>/dev/null || true
fi

diff_base=""
if git rev-parse --verify --quiet "origin/$db" >/dev/null; then
    diff_base="origin/$db"
elif git rev-parse --verify --quiet "$db" >/dev/null; then
    diff_base="$db"
elif [ "${PLATFORMS_TESTED_NO_FETCH:-0}" = "1" ]; then
    echo "→ platforms-check: no 'origin/$db' or local '$db' ref and PLATFORMS_TESTED_NO_FETCH=1 — cannot compute diff; SKIPPING the gate (WARNING: cross-platform surface NOT checked — verify manually before merge)" >&2
    exit 0
else
    echo "→ platforms-check: no 'origin/$db' or local '$db' ref after fetch — refusing the push (rc=2 = cannot evaluate the gate). Set PLATFORMS_TESTED_NO_FETCH=1 for a known-offline/shallow clone, or bypass with PLATFORMS_TESTED_OK=1 / git push --no-verify." >&2
    exit 2
fi

if ! changed=$(git diff --name-only "${diff_base}...HEAD" 2>/dev/null); then
    echo "→ platforms-check: cannot compute diff vs ${diff_base} (no merge base / git error) — refusing the push (rc=2 = cannot evaluate; bypass with PLATFORMS_TESTED_OK=1 or git push --no-verify)" >&2
    exit 2
fi
[ -z "$changed" ] && exit 0

if ! sensitive=$(attest_files platforms <<<"$changed"); then
    echo "→ platforms-check: cannot classify the changed files — refusing the push (rc=2 = cannot evaluate; bypass with PLATFORMS_TESTED_OK=1 or git push --no-verify)" >&2
    exit 2
fi
if [ -z "$sensitive" ]; then
    exit 0
fi

commit_msgs=$(git log --format='%B' "${diff_base}..HEAD" 2>/dev/null || true)
if grep -qiE '^[[:space:]]*\[skip platforms-check\]' <<<"$commit_msgs"; then
    echo "→ platforms-check: [skip platforms-check] in commit msg — skipping (WARNING: verify cross-platform behaviour manually)" >&2
    exit 0
fi

att_rc=0
att_out=$(bash "$SCRIPT_DIR/../lib/attest-trailers.sh" range "$diff_base" HEAD --only platforms 2>/dev/null) || att_rc=$?  # swallow-ok: the helper exit code is mapped just below, rc 1 is a missing trailer and any other rc refuses the push
case "$att_rc" in
    0)
        line=$(printf '%s\n' "$att_out" | sed -n 's/^ATTEST platforms needed found: //p' | head -n 1)
        echo "→ platforms-check: ${line}" >&2
        exit 0 ;;
    1) ;;
    *)
        echo "→ platforms-check: cannot evaluate the trailers (the helper exited ${att_rc}) — refusing the push (rc=2 = cannot evaluate; bypass with PLATFORMS_TESTED_OK=1 or git push --no-verify)" >&2
        exit 2 ;;
esac

merge_note=""
merge_msgs=$(git log --merges --format='%B' "${diff_base}..HEAD" 2>/dev/null || true)  # swallow-ok: an unreadable merge list only drops the case (c) note, the refusal below is already decided
if grep -qiE "$ATTEST_PLATFORMS_RE" <<<"$merge_msgs"; then
    merge_note="
   A conforming 'Platforms tested:' trailer is present only in a merge commit;
   merges never attest — add one ordinary commit carrying it.
"
fi

cat >&2 <<EOF
⛔ platforms-check: this push touches cross-platform-sensitive files but
   no \`Platforms tested:\` attestation was found in any non-merge commit
   on the branch.
${merge_note}
   Sensitive files changed vs ${diff_base}:
$(printf '%s\n' "$sensitive" | sed 's/^/     /')

   Fix:
   Add one more ordinary (non-merge) commit whose body carries the line,
   then push again (for example \`git commit --allow-empty\` with a body of):
          Platforms tested: linux
   Never \`git commit --amend\`.
   The line must name at least one recognised platform token:
        linux, windows, macos, ubuntu, debian, fedora, arch, mac,
        darwin, wsl, posix, gitbash, git-bash, powershell, pwsh
   An empty value (\`Platforms tested:\`) or an unrecognised value
   (\`Platforms tested: yes\`) does NOT count.

   Why: bash and node scripts in this repo run on Linux and macOS.
   Platform-specific bugs can slip through CR (python vs python3,
   /bin/sh shims). This gate requires acknowledging the platforms tested.
EOF
exit 1
