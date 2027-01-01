#!/usr/bin/env bash
# =============================================================================
# validate-ai-first.sh - Enforce the AI-first vault rule on Write/Edit
# =============================================================================
# Ported into obsidian-triage from eugeniughelbur/obsidian-second-brain
# (hooks/validate-ai-first.sh, v0.18.1) when that plugin was removed from
# himmel. The body below is upstream's, plus two lines that load lib/hook-jq.sh.
#
# MIT License
#
# Copyright (c) 2026 Eugeniu Ghelbur
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
# =============================================================================
# Fires as a Claude Code PostToolUse hook after Write/Edit (terminal) or
# create_file (VS Code extension). Inspects the written file and warns if it
# does not follow the AI-first rule defined in references/ai-first-rules.md.
#
# This is the write-time enforcement primitive: the vault stays AI-first
# because every write is checked, not because future agent remembers all
# seven rules every time.
#
# Validation (warnings, non-blocking):
#   1. Frontmatter delimiters (--- ... ---) are well-formed
#   2. No tabs inside frontmatter (YAML requires spaces)
#   3. Required AI-first fields present: date, type, tags, ai-first: true
#   4. `## For future agent` preamble exists in the body
#   5. No banned non-ASCII substitution characters (em/en-dashes, curly
#      quotes, smart apostrophes, Unicode math). Reports codepoint +
#      suggested ASCII replacement. Explicit ban list; anything not in
#      the list passes. Dashes, quotes and the ellipsis are skipped on a
#      line containing CJK text, where they are that language's correct
#      punctuation and not a substitution at all (#271); Unicode math and
#      the non-breaking space stay banned in every language.
#   6. No secret material (API keys, private key blocks, quoted passwords)
#   7. Every tag is valid Obsidian tag syntax. Obsidian renders a bad tag
#      struck through with no error anywhere, so an agent never learns it
#      wrote one (#221). Rules: letters, digits, `_`, `-`, `/` only; no
#      spaces or dots; at least one character that is not a digit.
#
# Scope:
#   - Only inspects files inside OBSIDIAN_VAULT_PATH (env var)
#   - Skips raw/, templates/, _export/, .obsidian/, .claude/ (slash-command
#     copies and settings, not notes - #249), boards/ (kanban exception:
#     an H2 preamble renders as a phantom column), vault-surface files
#     (_CLAUDE.md, Home.md, index.md, log.md, catchup.md, per-day Logs/ -
#     operating surfaces, not knowledge notes), and any path containing
#     /.git/ - those are system/template paths, not first-class notes
#   - Skips any file not ending in .md
#   - AI_FIRST_SKIP_CHECKS (env or the toolkit .env) turns individual checks
#     off for a vault, comma-separated: AI_FIRST_SKIP_CHECKS=5
#
# Exit codes:
#   0 = pass (silent), or warn via JSON on stdout (write is NOT reverted)
# =============================================================================

case "${BASH_SOURCE[0]}" in */*) hook_dir=${BASH_SOURCE[0]%/*} ;; *) hook_dir=. ;; esac
if ! { [ -r "$hook_dir/lib/hook-jq.sh" ] && . "$hook_dir/lib/hook-jq.sh"; } 2>/dev/null; then echo "validate-ai-first.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi

# Warn via Claude Code hook JSON (systemMessage + additionalContext). stderr
# is mirrored for logs; exit 0 so the host parses stdout.
emit_ai_first_warning() {
  local msg="$1"
  printf '%s\n' "$msg" >&2
  jq -n --arg msg "$msg" '{
    systemMessage: $msg,
    decision: "block",
    reason: $msg,
    hookSpecificOutput: {
      hookEventName: "PostToolUse",
      additionalContext: $msg
    }
  }'
  exit 0
}

check_enabled() {
  [[ "$SKIP_CHECKS" != *",$1,"* ]]
}

osb_python() {
  local candidate
  for candidate in python3 python "py -3"; do
    if $candidate -c "import sys" >/dev/null 2>&1; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  if uv run --no-project python -c "import sys" >/dev/null 2>&1; then
    printf '%s' "uv run --no-project python"
    return 0
  fi
  return 1
}

normalize_path() {
  local p="$1"
  case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*)
      if [[ "$p" =~ ^/cygdrive/([A-Za-z])(/.*)?$ ]]; then
        p="${BASH_REMATCH[1]}:${BASH_REMATCH[2]:-/}"
      elif [[ "$p" =~ ^/([A-Za-z])(/.*)?$ ]]; then
        p="${BASH_REMATCH[1]}:${BASH_REMATCH[2]:-/}"
      fi
      local mixed
      if mixed=$(cygpath -m -- "$p" 2>/dev/null) && [[ -n "$mixed" ]]; then p="$mixed"; fi
      p="${p//\\//}"
      local drive
      if [[ "$p" =~ ^([A-Za-z]):(.*)$ ]]; then
        drive=$(printf '%s' "${BASH_REMATCH[1]}" | tr '[:upper:]' '[:lower:]')
        p="${drive}:${BASH_REMATCH[2]}"
      fi ;;
  esac
  printf '%s' "$p"
}

path_key() {
  case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) printf '%s' "$1" | tr '[:upper:]' '[:lower:]' ;;
    *) printf '%s' "$1" ;;
  esac
}

INPUT=$(cat)

FILE=$(printf '%s' "$INPUT" | jq -r '
  .tool_input.file_path
  // .tool_input.filePath
  // .tool_input.notebook_path
  // .tool_input.notebookPath
  // .args.file_path
  // .args.filePath
  // ""
' 2>/dev/null)

if [[ -z "$FILE" ]]; then
  TOOL=$(printf '%s' "$INPUT" | jq -r '.tool_name // ""' 2>/dev/null)
  [[ -z "$TOOL" ]] && exit 0
  KEYS=$(printf '%s' "$INPUT" | jq -r '[.tool_input, .args, (del(.tool_name) | to_entries | map(select(.value | type != "object")) | from_entries)] | map(select(type == "object")) | add // {} | keys | join(", ")' 2>/dev/null)
  printf 'AI-first hook: fired on %s but found no file path to check (payload keys: %s). The write was NOT validated.\n' "$TOOL" "${KEYS:-none}" >&2
  exit 1
fi
FILE=$(normalize_path "$FILE")
FILE_KEY=$(path_key "$FILE")
[[ "$FILE_KEY" == *.md ]] || exit 0
[[ -f "$FILE" ]] || exit 0

case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*)
    OSB_WIN=1
    OSB_HOME="${USERPROFILE:-$HOME}"
    OSB_HOME="$(cygpath -u "$OSB_HOME" 2>/dev/null || printf '%s' "${OSB_HOME//\\//}")" ;;
  *) OSB_WIN=0; OSB_HOME="$HOME" ;;
esac
ENV_FILE="${OBSIDIAN_ENV_FILE:-$OSB_HOME/.config/obsidian-second-brain/.env}"
if [[ "$OSB_WIN" = 1 ]]; then ENV_FILE="${ENV_FILE//\\//}"; fi

env_value() {
  [[ -r "$ENV_FILE" ]] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" "$ENV_FILE" \
    | tail -n 1 | tr -d '\r' | sed -e 's/^"//' -e 's/"$//' -e "s/^'//" -e "s/'$//"
}

VAULT="${OBSIDIAN_VAULT_PATH:-}"
[[ -z "$VAULT" ]] && VAULT=$(env_value OBSIDIAN_VAULT_PATH)
[[ -z "$VAULT" ]] && exit 0

SKIP_RAW="${AI_FIRST_SKIP_CHECKS:-}"
[[ -z "$SKIP_RAW" ]] && SKIP_RAW=$(env_value AI_FIRST_SKIP_CHECKS)
SKIP_CHECKS=",$(printf '%s' "$SKIP_RAW" | tr -d '[:space:]'),"
VAULT=$(normalize_path "$VAULT")
VAULT="${VAULT%/}"
VAULT_KEY=$(path_key "$VAULT")
case "$FILE_KEY" in
  "$VAULT_KEY"/*) ;;
  *) exit 0 ;;
esac

case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) shopt -s nocasematch ;; esac
case "$FILE_KEY" in
  */raw/*|*/templates/*|*/_export/*|"$VAULT_KEY"/.obsidian/*|*/.git/*|*/.trash/*|*/.claude/*|*/.claude-memory/*|*/boards/*|*/Boards/*|*/Logs/*|*/_CLAUDE.md|*/Home.md|*/index.md|*/log.md|*/catchup.md)
    exit 0 ;;
esac
shopt -u nocasematch

BASENAME=$(basename "$FILE")
WARNINGS=()

PYTHON=$(osb_python) || PYTHON=""
if [[ -z "$PYTHON" ]]; then
  printf 'AI-first hook: no working Python found (tried python3, python, py -3, uv run), so checks 5-7 (substitution characters, secrets, tag syntax) did NOT run on %s.\n' "$BASENAME" >&2
fi

READ_FILE="$FILE"
HAS_BOM=0
[[ "$(head -c 3 "$FILE" 2>/dev/null | od -An -tx1 | tr -d ' \n')" == "efbbbf" ]] && HAS_BOM=1
if [[ "$HAS_BOM" == 1 ]] || grep -q $'\r' "$FILE" 2>/dev/null; then
  CR_FREE=$(mktemp "${TMPDIR:-/tmp}/ai-first.XXXXXX" 2>/dev/null) || exit 0
  trap 'rm -f "$CR_FREE"' EXIT
  if [[ "$HAS_BOM" == 1 ]]; then
    tail -c +4 "$FILE" | tr -d '\r' > "$CR_FREE" || exit 0
  else
    tr -d '\r' < "$FILE" > "$CR_FREE" || exit 0
  fi
  READ_FILE="$CR_FREE"
fi

FIRST_LINE=$(head -1 "$READ_FILE")
if check_enabled 1 && [[ "$FIRST_LINE" != "---" ]]; then
  emit_ai_first_warning "AI-first warning: $BASENAME has no frontmatter (expected --- on the first line). AI-first notes need date/type/tags/ai-first metadata."
fi

DELIMITER_COUNT=$(grep -c '^---$' "$READ_FILE")
if check_enabled 1 && [[ "$DELIMITER_COUNT" -lt 2 ]]; then
  WARNINGS+=("$BASENAME frontmatter is missing the closing --- delimiter.")
fi

FRONTMATTER=$(awk '/^---$/{c++; if (c==1) next; if (c==2) exit} c==1' "$READ_FILE")

TAB_CHAR=$'\t'
if check_enabled 2 && printf '%s' "$FRONTMATTER" | grep -q "$TAB_CHAR"; then
  WARNINGS+=("$BASENAME frontmatter contains tab characters. YAML requires spaces only.")
fi

has_field() {
  local key="$1"
  printf '%s\n' "$FRONTMATTER" | grep -qE "^${key}:"
}

if check_enabled 3; then
  has_field "date"  || WARNINGS+=("$BASENAME missing 'date:' in frontmatter.")
  has_field "type"  || WARNINGS+=("$BASENAME missing 'type:' in frontmatter.")
  has_field "tags"  || WARNINGS+=("$BASENAME missing 'tags:' in frontmatter.")

  if ! printf '%s\n' "$FRONTMATTER" | grep -qE '^ai-first:[[:space:]]*true[[:space:]]*$'; then
    WARNINGS+=("$BASENAME missing 'ai-first: true' in frontmatter.")
  fi
fi

BODY=$(awk '/^---$/{c++; if (c<2) next; next} c>=2' "$READ_FILE")
PREAMBLE_RE='^(##[[:space:]]+|>[[:space:]]*\[![A-Za-z][A-Za-z0-9_-]*\][-+]?[[:space:]]+)For future (agent|AI|Claude|Codex)[[:space:]]*$'
if check_enabled 4 && ! printf '%s\n' "$BODY" | grep -qE "$PREAMBLE_RE" ; then
  WARNINGS+=("$BASENAME missing '## For future agent' preamble (or its callout form '> [!info]- For future agent'; required by ai-first-rules.md rule #2).")
fi

if check_enabled 5 && [[ -n "$PYTHON" ]]; then
  NON_ASCII_HITS=$($PYTHON - "$FILE" <<'PYEOF'
import re
import sys

# The ban exists because LLM output substitutes these for ASCII in ENGLISH
# prose: an em-dash where a hyphen belongs, curly quotes where straight ones
# do. Chinese, Japanese and Korean use the same codepoints as their ordinary
# punctuation - U+201C/U+201D are the standard Simplified Chinese quotation
# marks, a doubled U+2014 the standard dash, a doubled U+2026 the standard
# ellipsis - and rewriting those to ASCII is a typography error, not a fix
# (#271). So this set is skipped on a line whose own language decides it.
ASCII_CONTEXT = {
    '—': ('U+2014 em-dash',            ' - '),
    '–': ('U+2013 en-dash',            ' - '),
    '“': ('U+201C left double quote',  '"'),
    '”': ('U+201D right double quote', '"'),
    '‘': ('U+2018 left single quote',  "'"),
    '’': ('U+2019 right single quote', "'"),
    '…': ('U+2026 ellipsis',           '...'),
    # The math signs are ordinary running text in CJK prose, where `>=` would
    # be the worse rewrite (#296). In English prose they are still substitutions.
    '≥': ('U+2265 >=',                 '>='),
    '≤': ('U+2264 <=',                 '<='),
    '≠': ('U+2260 !=',                 '!='),
}

# Substitutions in every language: a non-breaking space is invisible damage
# wherever it lands.
ALWAYS = {
    ' ': ('U+00A0 non-breaking space', ' '),
}

# Han, kana, Hangul, and the CJK punctuation and fullwidth blocks. One of these
# on a line means the line's punctuation belongs to its own language, not to an
# English default. Line-level on purpose: a false negative on a mixed line
# costs one stray em-dash, a false positive costs the hook its credibility.
CJK_RE = re.compile(
    '[\u1100-\u11ff\u3000-\u303f\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff'
    '\ua960-\ua97f\uac00-\ud7af\uf900-\ufaff\uff00-\uffef]'
    '|[\U00020000-\U0002fa1f]'
)

# A wikilink target is a filename, so rewriting its dash breaks the link. Only
# a link that closes with ]] counts; its alias stays prose, and NBSP is flagged.
WIKILINK_TARGET_RE = re.compile(
    r'\[\[(?:(?!\[\[|\]\])[^|\n])*(?=(?:\|(?:(?!\[\[|\]\]).)*)?\]\])'
)

path = sys.argv[1]
seen = set()
try:
    with open(path, encoding='utf-8', errors='replace') as fh:
        for lineno, line in enumerate(fh, 1):
            prose = WIKILINK_TARGET_RE.sub('[[', line)
            banned = ALWAYS if CJK_RE.search(line) else {**ALWAYS, **ASCII_CONTEXT}
            for ch in line:
                if ch not in banned:
                    continue
                if ch not in ALWAYS and ch not in prose:
                    continue
                key = (lineno, ch)
                if key in seen:
                    continue
                seen.add(key)
                name, suggest = banned[ch]
                print(f"    line {lineno}: {name} -- try {suggest!r}")
except OSError:
    pass
PYEOF
  )
  if [[ -n "$NON_ASCII_HITS" ]]; then
    WARNINGS+=("$BASENAME contains banned non-ASCII substitution characters:")
    while IFS= read -r hit; do
      [[ -n "$hit" ]] && WARNINGS+=("$hit")
    done <<< "$NON_ASCII_HITS"
  fi
fi

if check_enabled 6 && [[ -n "$PYTHON" ]]; then
  SECRET_HITS=$($PYTHON - "$FILE" <<'PYEOF'
import re
import sys

PATTERNS = [
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"), "private key block"),
    (re.compile(r"\bAKIA[0-9A-Z]{16}\b"), "AWS access key id"),
    (re.compile(r"\bsk-[A-Za-z0-9_-]{24,}\b"), "sk- API key"),
    (re.compile(r"\bghp_[A-Za-z0-9]{36}\b"), "GitHub personal token"),
    (re.compile(r"\bgithub_pat_[A-Za-z0-9_]{22,}\b"), "GitHub fine-grained token"),
    (re.compile(r"\bxox[bpars]-[A-Za-z0-9-]{10,}\b"), "Slack token"),
    (re.compile(r"\bAIza[0-9A-Za-z_-]{35}\b"), "Google API key"),
    (re.compile(r"(?i)\b(?:password|passwd)\s*[:=]\s*['\"][^'\"\s]{8,}['\"]"), "quoted password assignment"),
]

path = sys.argv[1]
try:
    with open(path, encoding="utf-8", errors="replace") as fh:
        for lineno, line in enumerate(fh, 1):
            for pat, label in PATTERNS:
                if pat.search(line):
                    print(f"    line {lineno}: looks like a {label} - secrets never belong in vault notes; keep them in the toolkit's config file (OBSIDIAN_ENV_FILE, or the platform default the README documents) or a password manager and reference them by NAME only")
                    break
except OSError:
    pass
PYEOF
  )
  if [[ -n "$SECRET_HITS" ]]; then
    WARNINGS+=("$BASENAME appears to contain secret material:")
    while IFS= read -r hit; do
      [[ -n "$hit" ]] && WARNINGS+=("$hit")
    done <<< "$SECRET_HITS"
  fi
fi

if check_enabled 7 && [[ -n "$PYTHON" ]]; then
  TAG_HITS=$(AI_FIRST_FRONTMATTER="$FRONTMATTER" $PYTHON - <<'PYEOF'
import os
import re

ALLOWED = re.compile(r"^[\w/-]+$")   # \w is Unicode-aware: letters, digits, underscore
HAS_NON_DIGIT = re.compile(r"[^\d/]")


def tags_from(frontmatter: str):
    lines = frontmatter.splitlines()
    for i, line in enumerate(lines):
        m = re.match(r"^tags:\s*(.*)$", line)
        if not m:
            continue
        rest = m.group(1).strip()
        if rest.startswith("["):
            inner = rest.strip("[]")
            for t in inner.split(","):
                t = t.strip().strip("'\"")
                if t:
                    yield t
        elif rest:
            yield rest.strip("'\"")
        else:
            for nxt in lines[i + 1:]:
                lm = re.match(r"^\s+-\s*(.+?)\s*$", nxt)
                if not lm:
                    break
                yield lm.group(1).strip().strip("'\"")
        return


def problem(tag: str):
    t = tag.lstrip("#")
    if not t:
        return "empty tag"
    if " " in t or "\t" in t:
        return "contains whitespace (Obsidian cannot render it) - use `-` between words"
    if "." in t:
        return "contains `.` (Obsidian cannot render it) - use `-` or spell it out"
    if not ALLOWED.match(t):
        return "contains characters outside letters/digits/_/-// (Obsidian cannot render it)"
    if not HAS_NON_DIGIT.search(t):
        return "is digits only (Obsidian renders it struck through) - prefix a word, e.g. `store-" + t + "`"
    return None


for tag in tags_from(os.environ.get("AI_FIRST_FRONTMATTER", "")):
    why = problem(tag)
    if why:
        print(f"    tag `{tag}` {why}")
PYEOF
  )
  if [[ -n "$TAG_HITS" ]]; then
    WARNINGS+=("$BASENAME has tags Obsidian will render broken (no error is ever shown for these):")
    while IFS= read -r hit; do
      [[ -n "$hit" ]] && WARNINGS+=("$hit")
    done <<< "$TAG_HITS"
  fi
fi

if [[ ${#WARNINGS[@]} -gt 0 ]]; then
  MSG="AI-first warnings on ${BASENAME}:"$'\n'
  for w in "${WARNINGS[@]}"; do
    MSG+="  - ${w}"$'\n'
  done
  MSG+=$'\n'"See references/ai-first-rules.md for the full spec."
  emit_ai_first_warning "$MSG"
fi

exit 0
