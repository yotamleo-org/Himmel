#!/usr/bin/env bash
# Suite for the Troubleshooting page, docs/troubleshooting.md.
# Platform guard (posix-bash): POSIX bash 3.2+ plus git and grep/sed.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
PAGE="$ROOT/docs/troubleshooting.md"

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

row_keys() {
  # shellcheck disable=SC2016  # the backticks are Markdown, not a substitution
  sed -n 's/^| `\([^`]*\)`.*/\1/p' "$1"
}

unkeyed_rows() {
  # shellcheck disable=SC2016  # the backticks are Markdown, not a substitution
  grep '^|' "$1" | grep -v '^| What you see |' | grep -vE '^\|[ |:-]+$' | grep -v '^| `'
}

key_parts() {
  printf '%s\n' "$1" | awk '{ gsub(/<[A-Za-z_-]+>/, "\n"); print }' | grep '[[:alnum:]]'
}

key_in_code() {
  local first part file
  first=$(key_parts "$1" | head -n 1)
  while IFS= read -r file; do
    while IFS= read -r part; do
      grep -qF -- "$part" "$ROOT/$file" || continue 2
    done < <(key_parts "$1")
    return 0
  done < <(git -C "$ROOT" grep -lF -e "$first" -- scripts marketplace \
             ':!*.md' ':(exclude,glob)**/test-*' ':(exclude,glob)**/tests/**' ':(exclude,glob)**/fixtures/**')
  return 1
}

guardrail_page() {
  local slug
  slug=$(sed -n "s/.*label: 'When a guardrail stops you', slug: '\([^']*\)'.*/\1/p" "$ROOT/site/astro.config.mjs")
  [ -n "$slug" ] && printf '%s/docs/%s.md\n' "$ROOT" "$slug"
}

missing_keys() {
  local key
  while IFS= read -r key; do
    key_in_code "$key" || printf '%s\n' "$key"
  done < <(row_keys "$1")
}

repeated_keys() {
  local key part
  while IFS= read -r key; do
    while IFS= read -r part; do
      if grep -qF -- "$part" "$2"; then printf '%s\n' "$key"; break; fi
    done < <(key_parts "$key")
  done < <(row_keys "$1")
}

if [ -f "$PAGE" ] && [ -n "$(row_keys "$PAGE")" ]; then
  ok "ROWS: docs/troubleshooting.md has keyed rows ($(row_keys "$PAGE" | wc -l | tr -d ' '))"
else
  bad "ROWS: docs/troubleshooting.md has keyed rows" "no page, or no row whose first cell starts with a code span"
fi
if [ -f "$PAGE" ]; then
  loose=$(unkeyed_rows "$PAGE")
  if [ -z "$loose" ]; then ok "ROWS: every table row is keyed on its message"
  else bad "ROWS: every table row is keyed on its message" "unkeyed: $(printf '%s' "$loose" | cut -c1-80 | tr '\n' ';')"; fi
fi

if [ -f "$PAGE" ]; then
  gone=$(missing_keys "$PAGE")
  if [ -z "$gone" ]; then ok "DRIFT: every row's message exists in the code"
  else bad "DRIFT: every row's message exists in the code" "not found: $(printf '%s' "$gone" | tr '\n' ';')"; fi
fi

absent=""
while IFS= read -r want; do
  grep -qF -e "$want" "$PAGE" 2>/dev/null || absent="$absent$want;"
done <<'WANTED'
run `himmelctl status`
`himmelctl ensure` repairs
| `ERROR: Committing directly on 'main' is not allowed.`
| `ERROR: Direct push to 'main' is not allowed.`
| `COMMIT REJECTED: no ticket reference matched:`
| `COMMIT REJECTED: message does not match conventional commit format.`
| `gitleaks not found on PATH`
| `block-edit-on-main: refusing to edit`
| `block-read-secrets: refusing`
WANTED
if [ -z "$absent" ]; then ok "FIRST: the page has the repair steps and the refusals a new user meets first"
else bad "FIRST: the page has the repair steps and the refusals a new user meets first" "not on the page: $absent"; fi

GPAGE=$(guardrail_page)
if [ -z "$GPAGE" ] || [ ! -f "$GPAGE" ]; then
  bad "NOREPEAT: the guardrail page resolves from site/astro.config.mjs" "got: '${GPAGE}'"
elif [ -f "$PAGE" ]; then
  dup=$(repeated_keys "$PAGE" "$GPAGE")
  if [ -z "$dup" ]; then ok "NOREPEAT: no row repeats a message from ${GPAGE#"$ROOT"/}"
  else bad "NOREPEAT: no row repeats a message from ${GPAGE#"$ROOT"/}" "repeated: $(printf '%s' "$dup" | tr '\n' ';')"; fi
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/troubleshooting.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
# shellcheck disable=SC2016  # the backticks are Markdown, not a substitution
printf '| `troubleshooting-control: a message no code prints` | x | y |\n' > "$tmp/drift.md"
if [ -n "$(missing_keys "$tmp/drift.md")" ]; then ok "CONTROL: a made-up message fails DRIFT"
else bad "CONTROL: a made-up message fails DRIFT"; fi
printf '| an unkeyed message | x | y |\n' > "$tmp/unkeyed.md"
if [ -n "$(unkeyed_rows "$tmp/unkeyed.md")" ]; then ok "CONTROL: an unkeyed row fails ROWS"
else bad "CONTROL: an unkeyed row fails ROWS"; fi
if [ -n "$GPAGE" ] && [ -f "$GPAGE" ]; then
  # shellcheck disable=SC2016  # the backticks are Markdown, not a substitution
  printf '| `check-main-ref-transaction: refusing to update <ref>` | x | y |\n' > "$tmp/repeat.md"
  if [ -n "$(repeated_keys "$tmp/repeat.md" "$GPAGE")" ]; then ok "CONTROL: a guardrail-page message fails NOREPEAT"
  else bad "CONTROL: a guardrail-page message fails NOREPEAT"; fi
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
